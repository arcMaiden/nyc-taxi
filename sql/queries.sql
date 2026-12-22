-- Представление для диспетчера без стоимости.
CREATE OR REPLACE VIEW v_trips_operational AS
SELECT t.trip_id, t.pickup_datetime, t.dropoff_datetime,
       p.zone_name AS pickup_zone, d.zone_name AS dropoff_zone,
       r.description AS rate, pt.description AS payment,
       t.passenger_count, t.trip_distance
FROM trips t
JOIN taxi_zones p ON p.location_id = t.pickup_location_id
JOIN taxi_zones d ON d.location_id = t.dropoff_location_id
LEFT JOIN rate_codes r USING (rate_code_id)
JOIN payment_types pt USING (payment_type_id);

-- Отчет для аналитика без номера поездки и точного времени.
CREATE OR REPLACE VIEW v_trip_report AS
SELECT date_trunc('hour', t.pickup_datetime) AS pickup_hour,
       EXTRACT(EPOCH FROM t.dropoff_datetime - t.pickup_datetime) / 60 AS duration_minutes,
       t.pickup_location_id, t.dropoff_location_id, t.trip_distance,
       t.vendor_id, t.payment_type_id, c.fare_amount, c.tip_amount, c.total_amount
FROM trips t JOIN trip_charges c USING (trip_id);

CREATE MATERIALIZED VIEW IF NOT EXISTS mv_zone_daily_summary AS
SELECT t.pickup_datetime::date AS day, z.location_id, z.zone_name,
       COUNT(*) AS trip_count, SUM(c.total_amount) AS total_amount,
       ROUND(AVG(c.tip_amount), 2) AS avg_tip
FROM trips t JOIN taxi_zones z ON t.pickup_location_id = z.location_id
JOIN trip_charges c USING (trip_id)
GROUP BY t.pickup_datetime::date, z.location_id, z.zone_name;

REFRESH MATERIALIZED VIEW mv_zone_daily_summary;

-- Q1: Топ-5 зон посадки по сумме начислений за один день (CTE и JOIN).
WITH totals AS (
    SELECT pickup_location_id, COUNT(*) AS trip_count, SUM(total_amount) AS total
    FROM trips JOIN trip_charges USING (trip_id)
    WHERE pickup_datetime >= '2024-01-15' AND pickup_datetime < '2024-01-16'
    GROUP BY pickup_location_id
)
SELECT z.zone_name, totals.trip_count, totals.total
FROM totals JOIN taxi_zones z ON z.location_id = totals.pickup_location_id
ORDER BY total DESC LIMIT 5;
-- END

-- Q2: Поездки дешевле 80% средней суммы по зоне (оконная функция).
SELECT * FROM (
    SELECT date_trunc('hour', pickup_datetime) AS pickup_hour, pickup_location_id, total_amount,
           AVG(total_amount) OVER (PARTITION BY pickup_location_id) AS avg_total
    FROM trips JOIN trip_charges USING (trip_id)
    WHERE pickup_datetime >= '2024-01-15' AND pickup_datetime < '2024-01-16'
) s
WHERE total_amount < avg_total * 0.8;
-- END

-- Q3: Число поездок по способам оплаты за выбранный день.
SELECT p.description, COUNT(*) AS trip_count
FROM trips r JOIN payment_types p USING (payment_type_id)
WHERE pickup_datetime >= '2024-01-10' AND pickup_datetime < '2024-01-11'
GROUP BY p.description ORDER BY trip_count DESC;
-- END

-- Q4: Начисления и средние чаевые по зоне посадки за неделю.
SELECT pickup_datetime::date AS day, SUM(total_amount) AS total,
       ROUND(AVG(tip_amount), 2) AS avg_tip
FROM trips JOIN trip_charges USING (trip_id)
WHERE pickup_location_id = 132 AND pickup_datetime >= '2024-01-01'
  AND pickup_datetime < '2024-01-08'
GROUP BY pickup_datetime::date ORDER BY day;
-- END

-- Q5: Популярные зоны посадки для поездок в выбранную зону высадки.
SELECT z.zone_name, COUNT(*) AS trip_count
FROM trips r JOIN taxi_zones z ON z.location_id = r.pickup_location_id
WHERE r.dropoff_location_id = 138
GROUP BY z.zone_name ORDER BY trip_count DESC LIMIT 10;
-- END

-- Q6: Спрос по часам суток.
SELECT EXTRACT(HOUR FROM pickup_hour) AS hour, COUNT(*) AS trip_count
FROM v_trip_report GROUP BY hour ORDER BY hour;
-- END

-- Q7: Самые загруженные зоны за месяц из витрины.
SELECT zone_name, SUM(trip_count) AS trips, SUM(total_amount) AS total
FROM mv_zone_daily_summary GROUP BY zone_name ORDER BY trips DESC LIMIT 10;
-- END
