import argparse
import csv
import os

import pandas as pd
import psycopg
import pyarrow.parquet as pq

# Названия полей исходного Parquet и таблицы staging_trips.
FIELDS = {
    "vendorid": "vendor_id",
    "tpep_pickup_datetime": "pickup_datetime",
    "tpep_dropoff_datetime": "dropoff_datetime",
    "passenger_count": "passenger_count",
    "trip_distance": "trip_distance",
    "ratecodeid": "rate_code_id",
    "store_and_fwd_flag": "store_and_fwd_flag",
    "pulocationid": "pickup_location_id",
    "dolocationid": "dropoff_location_id",
    "payment_type": "payment_type_id",
    "fare_amount": "fare_amount",
    "extra": "extra",
    "mta_tax": "mta_tax",
    "tip_amount": "tip_amount",
    "tolls_amount": "tolls_amount",
    "improvement_surcharge": "improvement_surcharge",
    "congestion_surcharge": "congestion_surcharge",
    "airport_fee": "airport_fee",
    "total_amount": "total_amount",
}

TRIP_FIELDS = ["trip_id"] + list(FIELDS.values())[:10]
CHARGE_FIELDS = ["trip_id"] + list(FIELDS.values())[10:]


def connect():
    return psycopg.connect(os.environ.get("DATABASE_URL", "dbname=nyc_taxi"))


def load_zones(conn, filename):
    # Справочники загружает администратор.
    with open(filename, encoding="utf-8-sig", newline="") as file:
        rows = list(csv.DictReader(file))
    with conn.cursor() as cur:
        for row in rows:
            borough = row["Borough"].strip() or "Unknown"
            service = row["service_zone"].strip() or "Unknown"
            cur.execute("INSERT INTO boroughs (borough_name) VALUES (%s) ON CONFLICT DO NOTHING", (borough,))
            cur.execute("INSERT INTO service_zones (service_zone_name) VALUES (%s) ON CONFLICT DO NOTHING", (service,))
            cur.execute("""
                INSERT INTO taxi_zones (location_id, zone_name, borough_id, service_zone_id)
                SELECT %s, %s, b.borough_id, s.service_zone_id
                FROM boroughs b CROSS JOIN service_zones s
                WHERE b.borough_name = %s AND s.service_zone_name = %s
                ON CONFLICT DO NOTHING
            """, (int(row["LocationID"]), row["Zone"], borough, service))
    print("Зон в файле:", len(rows))


def load_trips(conn, filename):
    # Пакетная переливка: сначала staging, затем две основные таблицы.
    # Одна транзакция, поэтому при ошибке не останется половины поездки.
    source = pq.ParquetFile(filename)
    names = {name.lower(): name for name in source.schema_arrow.names}
    columns = [names[key] for key in FIELDS]
    with conn.cursor() as cur:
        cur.execute("SELECT COUNT(*) FROM trips")
        if cur.fetchone()[0]:
            raise ValueError("Для загрузки января нужна база без поездок")
        cur.execute("SELECT COUNT(*) FROM taxi_zones")
        if not cur.fetchone()[0]:
            raise ValueError("Сначала загрузите справочник зон")
        cur.execute("TRUNCATE staging_trips")
        copy_sql = "COPY staging_trips (" + ", ".join(FIELDS.values()) + ") FROM STDIN"
        with cur.copy(copy_sql) as copy:
            for batch in source.iter_batches(batch_size=50000, columns=columns):
                for row in batch.to_pylist():
                    values = []
                    for key, column in zip(FIELDS, columns):
                        value = row[column]
                        if pd.isna(value):
                            value = None
                        elif key in ("vendorid", "passenger_count", "ratecodeid",
                                     "pulocationid", "dolocationid", "payment_type"):
                            if int(value) != value:
                                raise ValueError(f"Некорректный код: {key}")
                            value = int(value)
                        values.append(value)
                    copy.write_row(values)
        source_count = source.metadata.num_rows
        # Проверяем даты, коды и допустимые значения с учетом типов из schema.sql.
        # Одинаковые строки источника не удаляем: естественного ключа у них нет.
        valid = """
            s.pickup_datetime >= '2024-01-01' AND s.pickup_datetime < '2024-02-01'
            AND s.dropoff_datetime > s.pickup_datetime
            AND s.dropoff_datetime - s.pickup_datetime <= interval '24 hours'
            AND round(s.trip_distance, 2) > 0 AND round(s.trip_distance, 2) < 10000000
            AND (s.passenger_count IS NULL OR s.passenger_count BETWEEN 0 AND 32767)
            AND (s.store_and_fwd_flag IS NULL OR s.store_and_fwd_flag IN ('Y','N'))
            AND s.vendor_id IN (SELECT vendor_id FROM vendors)
            AND (s.rate_code_id IS NULL OR s.rate_code_id IN (SELECT rate_code_id FROM rate_codes))
            AND s.payment_type_id IN (SELECT payment_type_id FROM payment_types)
            AND s.pickup_location_id IN (SELECT location_id FROM taxi_zones)
            AND s.dropoff_location_id IN (SELECT location_id FROM taxi_zones)
            AND round(s.fare_amount, 2) > 0
            AND round(s.total_amount, 2) >= round(s.fare_amount, 2)
        """
        for field in CHARGE_FIELDS[1:]:
            bounded = f"abs(round(s.{field}, 2)) < 1000000"
            if field in ("congestion_surcharge", "airport_fee"):
                bounded = f"(s.{field} IS NULL OR {bounded})"
            valid += " AND " + bounded
        trips = ", ".join(TRIP_FIELDS)
        charges = ", ".join(CHARGE_FIELDS)
        trip_select = ", ".join("s." + field for field in TRIP_FIELDS)
        charge_select = ", ".join("s." + field for field in CHARGE_FIELDS)
        cur.execute(f"""
            WITH loaded AS (
                INSERT INTO trips ({trips})
                SELECT {trip_select} FROM staging_trips s WHERE {valid}
                RETURNING trip_id
            )
            INSERT INTO trip_charges ({charges})
            SELECT {charge_select} FROM staging_trips s JOIN loaded USING (trip_id)
        """)
        loaded = cur.rowcount
    print("Строк в источнике:", source_count)
    print("Загружено:", loaded, "Отклонено:", source_count - loaded)


def quality(conn):
    with conn.cursor() as cur:
        cur.execute("SELECT COUNT(*) FROM staging_trips")
        print("Строк в staging:", cur.fetchone()[0])
        cur.execute("SELECT COUNT(*) FROM trips")
        print("Строк в trips:", cur.fetchone()[0])
        for column in FIELDS.values():
            cur.execute(f"SELECT COUNT(*) FROM staging_trips WHERE {column} IS NULL")
            print("Пропуски", column, cur.fetchone()[0])
        cur.execute("SELECT COUNT(*) - COUNT(DISTINCT trip_id) FROM trips")
        print("Дубли ключа trip_id:", cur.fetchone()[0])
        columns = ", ".join(FIELDS.values())
        cur.execute(f"SELECT COUNT(*) - COUNT(DISTINCT ({columns})) FROM staging_trips")
        print("Полные повторы строк источника:", cur.fetchone()[0])


def find_trip(conn, trip_id):
    with conn.cursor() as cur:
        cur.execute("SELECT * FROM trips WHERE trip_id = %s", (trip_id,))
        print(cur.fetchone())


def update_passengers(conn, trip_id, passengers):
    # Доступно только администратору. CHECK проверяет значение.
    with conn.cursor() as cur:
        cur.execute("UPDATE trips SET passenger_count = %s WHERE trip_id = %s", (passengers, trip_id))
        if cur.rowcount != 1:
            raise ValueError("Поездка не найдена")
    print("Поездка обновлена")


def export(conn, filename):
    with conn.cursor() as cur:
        # Во внешний CSV выдаем только агрегаты с минимум 5 поездками.
        cur.execute("SELECT * FROM mv_zone_daily_summary WHERE trip_count >= 5 ORDER BY day, location_id")
        df = pd.DataFrame(cur.fetchall(), columns=[d.name for d in cur.description])
        df.to_csv(filename, index=False)
    print("Строк в CSV:", len(df))


def main():
    parser = argparse.ArgumentParser()
    sub = parser.add_subparsers(dest="command", required=True)
    for command in ("zones", "load", "export"):
        sub.add_parser(command).add_argument("filename")
    sub.add_parser("quality")
    sub.add_parser("find").add_argument("trip_id", type=int)
    update = sub.add_parser("update")
    update.add_argument("trip_id", type=int)
    update.add_argument("passengers", type=int)
    args = parser.parse_args()
    try:
        # Контекст соединения делает COMMIT при успехе и ROLLBACK при ошибке.
        with connect() as conn:
            if args.command == "zones":
                load_zones(conn, args.filename)
            elif args.command == "load":
                load_trips(conn, args.filename)
            elif args.command == "quality":
                quality(conn)
            elif args.command == "find":
                find_trip(conn, args.trip_id)
            elif args.command == "update":
                update_passengers(conn, args.trip_id, args.passengers)
            elif args.command == "export":
                export(conn, args.filename)
    except (psycopg.Error, ValueError, OSError, KeyError) as error:
        print("Ошибка, транзакция отменена:", error)
        raise SystemExit(1)


if __name__ == "__main__":
    main()
