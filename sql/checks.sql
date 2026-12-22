-- Проверка на тестовой или реальной БД после загрузки.
BEGIN;
UPDATE trip_charges SET tip_amount = tip_amount + 1
WHERE trip_id = (SELECT min(trip_id) FROM trips);
SELECT operation, username, old_data, new_data
FROM audit_log WHERE operation = 'UPDATE' ORDER BY audit_id DESC LIMIT 1;

SELECT trip_risk(min(trip_id)) FROM trips;

DO $$
BEGIN
    BEGIN
        UPDATE trip_charges SET total_amount = fare_amount - 1
        WHERE trip_id = (SELECT min(trip_id) FROM trips);
        RAISE EXCEPTION 'Проверка не прошла';
    EXCEPTION WHEN raise_exception THEN
        IF SQLERRM <> 'Invalid fare or total amount' THEN RAISE; END IF;
        RAISE NOTICE 'Триггер запретил неверную сумму';
    END;
END;
$$;

SET ROLE taxi_analyst;
SELECT * FROM v_trip_report LIMIT 3;
DO $$
BEGIN
    BEGIN
        PERFORM * FROM trip_charges LIMIT 1;
        RAISE EXCEPTION 'Проверка прав не прошла';
    EXCEPTION WHEN insufficient_privilege THEN
        RAISE NOTICE 'Аналитику запрещено читать trip_charges';
    END;
END;
$$;
RESET ROLE;

SET ROLE taxi_developer;
DO $$
BEGIN
    BEGIN
        UPDATE trip_charges SET total_amount = 10 WHERE false;
        RAISE EXCEPTION 'Проверка прав не прошла';
    EXCEPTION WHEN insufficient_privilege THEN
        RAISE NOTICE 'Разработчику запрещено изменять стоимость';
    END;
END;
$$;
RESET ROLE;

SET ROLE taxi_dispatcher;
SELECT * FROM v_trips_operational LIMIT 3;
DO $$
BEGIN
    BEGIN
        PERFORM * FROM mv_zone_daily_summary LIMIT 1;
        RAISE EXCEPTION 'Проверка прав не прошла';
    EXCEPTION WHEN insufficient_privilege THEN
        RAISE NOTICE 'Диспетчеру запрещено читать финансовую витрину';
    END;
END;
$$;
RESET ROLE;
ROLLBACK;
