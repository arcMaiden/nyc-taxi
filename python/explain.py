import json
import re
from pathlib import Path

from db_access import connect

ROOT = Path(__file__).resolve().parents[1]
INDEXES = {
    "idx_trips_pickup_datetime": "(pickup_datetime)",
    "idx_trips_pickup_zone_time": "(pickup_location_id, pickup_datetime)",
    "idx_trips_dropoff_location": "(dropoff_location_id)",
}


def scans(node):
    result = []
    if "Scan" in node["Node Type"]:
        result.append(node["Node Type"] + " " + node.get("Relation Name", node.get("Index Name", "")))
    for child in node.get("Plans", []):
        result.extend(scans(child))
    return ", ".join(dict.fromkeys(result))


def measure(cur, queries):
    results = []
    for query in queries:
        # Один прогрев и один замер в обоих вариантах.
        for _ in range(2):
            cur.execute("EXPLAIN (ANALYZE, BUFFERS, FORMAT JSON) " + query)
            plan = cur.fetchone()[0][0]
        results.append(plan)
    return results


def main():
    sql = (ROOT / "sql/queries.sql").read_text(encoding="utf-8")
    queries = re.findall(r"-- Q[1-7]:[^\n]*\n(.*?)-- END", sql, re.S)[:5]
    conn = connect()
    try:
        with conn.cursor() as cur:
            cur.execute("SELECT COUNT(*) FROM trips")
            count = cur.fetchone()[0]
            if not count:
                raise ValueError("Сначала загрузите поездки")
            cur.execute("ANALYZE trips")
            cur.execute("ANALYZE trip_charges")
            for name in INDEXES:
                cur.execute(f"DROP INDEX IF EXISTS {name}")
            before = measure(cur, queries)
            for name, columns in INDEXES.items():
                cur.execute(f"CREATE INDEX {name} ON trips {columns}")
            cur.execute("ANALYZE trips")
            after = measure(cur, queries)
    finally:
        # Не меняем индексы в рабочей БД навсегда.
        conn.rollback()
        conn.close()
    (ROOT / "explain_plans.json").write_text(json.dumps({"before": before, "after": after}, indent=2), encoding="utf-8")
    print("Строк в trips:", count)
    print("| Запрос | Индекс | До, ms | После, ms | Scan до / после | Read / hit до | Read / hit после |")
    print("|---|---|---:|---:|---|---|---|")
    names = [list(INDEXES)[0]] * 3 + list(INDEXES)[1:]
    for i, (a, b) in enumerate(zip(before, after), 1):
        ap, bp = a["Plan"], b["Plan"]
        buffers = lambda p: f'{p.get("Shared Read Blocks", 0)} / {p.get("Shared Hit Blocks", 0)}'
        print(f'| Q{i} | {names[i-1]} | {a["Execution Time"]} | {b["Execution Time"]} | {scans(ap)} / {scans(bp)} | {buffers(ap)} | {buffers(bp)} |')


if __name__ == "__main__":
    main()
