-- Искусственные данные для проверки без скачивания Parquet.
-- Запускать вместо реальной загрузки на пустой БД.
BEGIN;
INSERT INTO boroughs (borough_name) VALUES ('Test borough');
INSERT INTO service_zones (service_zone_name) VALUES ('Test service');
INSERT INTO taxi_zones (location_id, zone_name, borough_id, service_zone_id)
SELECT n, 'Test zone ' || n, b.borough_id, s.service_zone_id
FROM generate_series(1,265) n CROSS JOIN boroughs b CROSS JOIN service_zones s;

INSERT INTO trips (vendor_id, pickup_datetime, dropoff_datetime, passenger_count,
    trip_distance, rate_code_id, store_and_fwd_flag, pickup_location_id,
    dropoff_location_id, payment_type_id)
SELECT 1, moment, moment + interval '15 minutes', 1, 3.5, 1, 'N',
       (n % 265) + 1, ((n * 17) % 265) + 1, (n % 2) + 1
FROM (
    SELECT n, timestamp '2024-01-01' + (n % 44640) * interval '1 minute' AS moment
    FROM generate_series(1,100000) n
) x;

INSERT INTO trip_charges (trip_id, fare_amount, extra, mta_tax, tip_amount,
    tolls_amount, improvement_surcharge, congestion_surcharge, airport_fee, total_amount)
SELECT trip_id, 10 + trip_id % 20, 1, 0.5, 2, 0, 1, 2.5, 0, 17 + trip_id % 20
FROM trips;
COMMIT;
