-- queries.sql
-- NYC Yellow Taxi, январь 2024. PostgreSQL 13+.
-- Аналитические запросы и витрина данных (этап 3). Таблицы и поля: sql/schema.sql.
--
-- Как задание методички (кредитный кейс) перенесено на наш набор данных:
--   заёмщик                -> зона посадки (taxi_zones)
--   чистая прибыль         -> выручка = сумма начислений (trip_charges.total_amount)
--   непогашенные кредиты   -> начисления, по которым оплата не состоялась или спорная
--                             (payment_type_id: 3 No charge, 4 Dispute, 6 Voided trip)
--   залог < 80% от кредита -> тариф поездки < 80% от среднего тарифа по тому же маршруту
--   уровень риска          -> доля подозрительных поездок в зоне (LOW / MEDIUM / HIGH)
--
-- Подозрительной считаем поездку, если выполняется хотя бы одно условие:
--   * средняя скорость больше 80 миль/ч (ошибка таксометра или времени);
--   * fare_amount ниже 3.00 (меньше стартовой ставки).
-- Пороги условные: после загрузки данных их стоит сверить с реальным распределением.
--
-- Запросы написаны к базовым таблицам и выполняются от имени taxi_admin.
-- Аналитик (taxi_analyst) к ним доступа не имеет: он работает через v_trip_report
-- и mv_zone_daily_summary.


-- =====================================================================
-- Запрос 1 (CTE + JOIN). ТОП-5 зон посадки по выручке за последние 7 дней данных
-- с суммой неоплаченных начислений.
-- Цель: показать, какие зоны приносят больше всего денег и сколько начислений
-- по ним не подтверждено оплатой. Аналог «ТОП-5 заёмщиков с непогашенными кредитами».
-- Период берётся от последней даты в данных, а не от текущей, потому что в базе
-- один месяц.
-- =====================================================================
WITH last_week AS (
    SELECT MAX(pickup_datetime)::date - 6 AS date_from,
           MAX(pickup_datetime)::date + 1 AS date_to        -- правая граница не входит
    FROM trips
),
zone_totals AS (
    SELECT t.pickup_location_id                                        AS location_id,
           COUNT(*)                                                    AS trips_count,
           SUM(c.total_amount) FILTER (WHERE t.payment_type_id NOT IN (3, 4, 6)) AS revenue,
           SUM(c.total_amount) FILTER (WHERE t.payment_type_id IN (3, 4, 6))     AS unpaid_amount
    FROM trips t
    JOIN trip_charges c ON c.trip_id = t.trip_id
    CROSS JOIN last_week w
    WHERE t.pickup_datetime >= w.date_from
      AND t.pickup_datetime <  w.date_to
    GROUP BY t.pickup_location_id
)
SELECT z.zone_name,
       b.borough_name,
       zt.trips_count,
       ROUND(COALESCE(zt.revenue, 0), 2)       AS revenue,
       ROUND(COALESCE(zt.unpaid_amount, 0), 2) AS unpaid_amount
FROM zone_totals zt
JOIN taxi_zones z ON z.location_id = zt.location_id
JOIN boroughs   b ON b.borough_id  = z.borough_id
ORDER BY zt.revenue DESC NULLS LAST
LIMIT 5;


-- =====================================================================
-- Запрос 2 (оконная функция + подзапрос). Поездки, у которых тариф меньше 80%
-- от среднего тарифа по тому же маршруту.
-- Цель: найти подозрительно дешёвые поездки. Аналог «договоры, где залог меньше
-- 80% от суммы кредита». Сравниваем только поездки по стандартному тарифу
-- (rate_code_id = 1) и маршруты, на которых не меньше 30 поездок: иначе среднее
-- ненадёжно. LIMIT нужен, чтобы не выводить сотни тысяч строк; уберите его,
-- чтобы получить все.
-- =====================================================================
SELECT trip_id,
       pickup_location_id,
       dropoff_location_id,
       pickup_datetime,
       trip_distance,
       fare_amount,
       ROUND(route_avg_fare, 2)                    AS route_avg_fare,
       ROUND(fare_amount / route_avg_fare * 100, 1) AS fare_pct_of_avg
FROM (
    SELECT t.trip_id,
           t.pickup_location_id,
           t.dropoff_location_id,
           t.pickup_datetime,
           t.trip_distance,
           c.fare_amount,
           AVG(c.fare_amount) OVER w AS route_avg_fare,
           COUNT(*)           OVER w AS route_trips
    FROM trips t
    JOIN trip_charges c ON c.trip_id = t.trip_id
    WHERE t.rate_code_id = 1
    WINDOW w AS (PARTITION BY t.pickup_location_id, t.dropoff_location_id)
) AS r
WHERE route_trips >= 30
  AND fare_amount < 0.8 * route_avg_fare
ORDER BY fare_amount / route_avg_fare, trip_id
LIMIT 100;


-- =====================================================================
-- Запрос 3 (JOIN + GROUP BY, на выбор). Выручка и чаевые по округам и способам оплаты.
-- Цель: понять, как распределены способы оплаты по округам и сколько чаевых
-- оставляют при разной оплате. Чаевые при оплате наличными в данных не
-- фиксируются, поэтому их доля у способа Cash близка к нулю; для сравнения
-- смотрите строки Credit card.
-- =====================================================================
SELECT b.borough_name,
       p.description                                          AS payment_type,
       COUNT(*)                                               AS trips_count,
       ROUND(SUM(c.total_amount), 2)                          AS revenue,
       ROUND(AVG(c.tip_amount), 2)                            AS avg_tip,
       ROUND(100 * SUM(c.tip_amount) / NULLIF(SUM(c.fare_amount), 0), 1) AS tip_pct_of_fare
FROM trips t
JOIN trip_charges  c ON c.trip_id         = t.trip_id
JOIN payment_types p ON p.payment_type_id = t.payment_type_id
JOIN taxi_zones    z ON z.location_id     = t.pickup_location_id
JOIN boroughs      b ON b.borough_id      = z.borough_id
GROUP BY b.borough_name, p.description
ORDER BY b.borough_name, revenue DESC;


-- =====================================================================
-- Запрос 4 (CTE + JOIN + GROUP BY). Подозрительные поездки по вендорам.
-- Цель: найти оборудование, которое чаще даёт ошибочные данные (таксометры).
-- Подозрительная поездка: скорость больше 80 миль/ч или тариф ниже 3.00.
-- =====================================================================
WITH trip_check AS (
    SELECT t.trip_id,
           t.vendor_id,
           c.fare_amount,
           t.trip_distance / (EXTRACT(EPOCH FROM (t.dropoff_datetime - t.pickup_datetime)) / 3600.0)
               AS speed_mph
    FROM trips t
    JOIN trip_charges c ON c.trip_id = t.trip_id
)
SELECT v.vendor_name,
       COUNT(*)                                            AS trips_count,
       COUNT(*) FILTER (WHERE tc.speed_mph > 80)           AS too_fast,
       COUNT(*) FILTER (WHERE tc.fare_amount < 3.00)       AS too_cheap,
       COUNT(*) FILTER (WHERE tc.speed_mph > 80 OR tc.fare_amount < 3.00) AS suspicious,
       ROUND(100.0 * COUNT(*) FILTER (WHERE tc.speed_mph > 80 OR tc.fare_amount < 3.00)
             / COUNT(*), 3)                                AS suspicious_pct
FROM trip_check tc
JOIN vendors v ON v.vendor_id = tc.vendor_id
GROUP BY v.vendor_name
ORDER BY suspicious_pct DESC;


-- =====================================================================
-- Запрос 5 (оконная функция). Спрос, выручка и чаевые по часам суток.
-- Цель: понять, в какие часы растёт спрос и чаевые, чтобы направлять машины.
-- Доля часа считается оконной суммой по всем часам.
-- =====================================================================
SELECT EXTRACT(HOUR FROM t.pickup_datetime)::int           AS hour_of_day,
       COUNT(*)                                            AS trips_count,
       ROUND(100.0 * COUNT(*) / SUM(COUNT(*)) OVER (), 2)  AS trips_share_pct,
       ROUND(SUM(c.total_amount), 2)                       AS revenue,
       ROUND(AVG(c.tip_amount), 2)                         AS avg_tip
FROM trips t
JOIN trip_charges c ON c.trip_id = t.trip_id
GROUP BY EXTRACT(HOUR FROM t.pickup_datetime)
ORDER BY hour_of_day;


-- =====================================================================
-- Запрос 6 (оконная функция RANK + CTE). ТОП-3 зоны высадки для каждого округа посадки.
-- Цель: увидеть, куда чаще всего едут из каждого округа. Зоны taxi_zones
-- соединяются дважды: как место посадки и как место высадки.
-- =====================================================================
WITH flows AS (
    SELECT pz.borough_id                      AS pickup_borough_id,
           t.dropoff_location_id,
           COUNT(*)                           AS trips_count
    FROM trips t
    JOIN taxi_zones pz ON pz.location_id = t.pickup_location_id
    GROUP BY pz.borough_id, t.dropoff_location_id
),
ranked AS (
    SELECT f.*,
           RANK() OVER (PARTITION BY f.pickup_borough_id ORDER BY f.trips_count DESC) AS rnk
    FROM flows f
)
SELECT b.borough_name   AS pickup_borough,
       dz.zone_name     AS top_dropoff_zone,
       r.trips_count,
       r.rnk
FROM ranked r
JOIN boroughs   b  ON b.borough_id   = r.pickup_borough_id
JOIN taxi_zones dz ON dz.location_id = r.dropoff_location_id
WHERE r.rnk <= 3
ORDER BY b.borough_name, r.rnk, dz.zone_name;


-- =====================================================================
-- Запрос 7 (оконная функция LAG). Выручка по дням и изменение к предыдущему дню.
-- Цель: отследить динамику выручки и резкие провалы (например, праздники или
-- сбои загрузки).
-- =====================================================================
WITH daily AS (
    SELECT t.pickup_datetime::date AS trip_date,
           COUNT(*)                AS trips_count,
           SUM(c.total_amount)     AS revenue
    FROM trips t
    JOIN trip_charges c ON c.trip_id = t.trip_id
    GROUP BY t.pickup_datetime::date
)
SELECT trip_date,
       trips_count,
       ROUND(revenue, 2)                                              AS revenue,
       ROUND(revenue - LAG(revenue) OVER (ORDER BY trip_date), 2)     AS diff_to_prev_day,
       ROUND(100 * (revenue / LAG(revenue) OVER (ORDER BY trip_date) - 1), 1) AS diff_pct
FROM daily
ORDER BY trip_date;


-- =====================================================================
-- Витрина данных. Материализованное представление «день × зона посадки».
-- Объединяет зону и округ, число поездок, выручку (сумму начислений), чаевые,
-- неоплаченные начисления (аналог кредитной нагрузки) и уровень риска.
-- Уровень риска по доле подозрительных поездок в зоне за день:
--   HIGH   - 2% и больше, MEDIUM - от 0.5% до 2%, LOW - меньше 0.5%.
-- Пороги условные и меняются в одном месте (CASE ниже).
-- Витрину создаёт и обновляет taxi_admin; читают taxi_analyst и taxi_developer.
-- =====================================================================
CREATE MATERIALIZED VIEW mv_zone_daily_summary AS
WITH trip_data AS (
    SELECT t.pickup_datetime::date                 AS trip_date,
           t.pickup_location_id                    AS location_id,
           t.trip_distance,
           t.payment_type_id,
           c.fare_amount,
           c.tip_amount,
           c.total_amount,
           (t.trip_distance
                / (EXTRACT(EPOCH FROM (t.dropoff_datetime - t.pickup_datetime)) / 3600.0) > 80
            OR c.fare_amount < 3.00)               AS is_suspicious
    FROM trips t
    JOIN trip_charges c ON c.trip_id = t.trip_id
),
agg AS (
    SELECT trip_date,
           location_id,
           COUNT(*)                                                           AS trips_count,
           SUM(total_amount) FILTER (WHERE payment_type_id NOT IN (3, 4, 6))  AS revenue,
           SUM(total_amount) FILTER (WHERE payment_type_id IN (3, 4, 6))      AS unpaid_amount,
           AVG(tip_amount)                                                    AS avg_tip,
           AVG(trip_distance)                                                 AS avg_distance,
           COUNT(*) FILTER (WHERE is_suspicious)                              AS suspicious_trips
    FROM trip_data
    GROUP BY trip_date, location_id
)
SELECT a.trip_date,
       a.location_id,
       z.zone_name,
       b.borough_name,
       a.trips_count,
       ROUND(COALESCE(a.revenue, 0), 2)        AS revenue,
       ROUND(COALESCE(a.unpaid_amount, 0), 2)  AS unpaid_amount,
       ROUND(a.avg_tip, 2)                     AS avg_tip,
       ROUND(a.avg_distance, 2)                AS avg_distance,
       a.suspicious_trips,
       ROUND(100.0 * a.suspicious_trips / a.trips_count, 2) AS suspicious_pct,
       CASE
           WHEN 100.0 * a.suspicious_trips / a.trips_count >= 2   THEN 'HIGH'
           WHEN 100.0 * a.suspicious_trips / a.trips_count >= 0.5 THEN 'MEDIUM'
           ELSE 'LOW'
       END                                     AS risk_level
FROM agg a
JOIN taxi_zones z ON z.location_id = a.location_id
JOIN boroughs   b ON b.borough_id  = z.borough_id
WITH DATA;

-- Уникальный индекс нужен для REFRESH ... CONCURRENTLY и ускоряет выборки по дню и зоне.
CREATE UNIQUE INDEX idx_mv_zone_daily_summary_pk
    ON mv_zone_daily_summary (trip_date, location_id);

-- Обновление витрины после загрузки нового месяца (блокирует чтение на время пересчёта).
REFRESH MATERIALIZED VIEW mv_zone_daily_summary;

-- Обновление без блокировки чтения (работает благодаря уникальному индексу выше,
-- витрина при этом уже должна быть заполнена).
-- REFRESH MATERIALIZED VIEW CONCURRENTLY mv_zone_daily_summary;


-- =====================================================================
-- Запрос 8 (по витрине). Зоны с высоким риском за весь период.
-- Цель: показать, как аналитик работает с готовой витриной без доступа к
-- базовым таблицам: дни и зоны с высокой долей подозрительных поездок.
-- Малые зоны с единичными поездками отсекаем условием trips_count >= 50.
-- =====================================================================
SELECT trip_date,
       zone_name,
       borough_name,
       trips_count,
       suspicious_trips,
       suspicious_pct,
       revenue,
       unpaid_amount
FROM mv_zone_daily_summary
WHERE risk_level = 'HIGH'
  AND trips_count >= 50
ORDER BY suspicious_pct DESC, trips_count DESC
LIMIT 20;
