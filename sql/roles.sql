-- Запускать администратором PostgreSQL в отдельной учебной БД.
DO $$
DECLARE
    r TEXT;
BEGIN
    FOREACH r IN ARRAY ARRAY['taxi_admin','taxi_analyst','taxi_developer','taxi_dispatcher']
    LOOP
        IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = r) THEN
            EXECUTE format('CREATE ROLE %I NOLOGIN', r);
        END IF;
    END LOOP;
    EXECUTE format('REVOKE CONNECT ON DATABASE %I FROM PUBLIC', current_database());
    EXECUTE format('GRANT CONNECT ON DATABASE %I TO taxi_admin, taxi_analyst, taxi_developer, taxi_dispatcher', current_database());
END;
$$;

REVOKE ALL ON SCHEMA public FROM PUBLIC;
REVOKE ALL ON ALL TABLES IN SCHEMA public FROM PUBLIC;
REVOKE ALL ON ALL SEQUENCES IN SCHEMA public FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION write_audit(), trip_risk(BIGINT) FROM PUBLIC;

GRANT USAGE ON SCHEMA public TO taxi_admin, taxi_analyst, taxi_developer, taxi_dispatcher;
GRANT CREATE ON SCHEMA public TO taxi_admin;
GRANT pg_monitor TO taxi_admin;

GRANT SELECT ON boroughs, service_zones, taxi_zones, vendors, rate_codes, payment_types
TO taxi_analyst, taxi_developer, taxi_dispatcher;
GRANT SELECT, INSERT ON trips TO taxi_developer;
GRANT INSERT ON trip_charges TO taxi_developer;
GRANT SELECT, INSERT, DELETE, TRUNCATE ON staging_trips TO taxi_developer;
GRANT USAGE, SELECT ON SEQUENCE trips_trip_id_seq TO taxi_developer;
GRANT SELECT ON v_trip_report TO taxi_analyst;
GRANT SELECT ON v_trips_operational TO taxi_dispatcher;
GRANT SELECT ON mv_zone_daily_summary TO taxi_analyst, taxi_developer;
GRANT SELECT ON audit_log TO taxi_admin;
GRANT EXECUTE ON FUNCTION trip_risk(BIGINT) TO taxi_admin;

-- Админ управляет основными объектами. Журнал и его функция остаются у владельца БД.
DO $$
DECLARE
    t TEXT;
BEGIN
    FOREACH t IN ARRAY ARRAY['boroughs','service_zones','taxi_zones','vendors',
        'rate_codes','payment_types','trips','trip_charges','staging_trips']
    LOOP
        EXECUTE format('ALTER TABLE %I OWNER TO taxi_admin', t);
    END LOOP;
END;
$$;
ALTER VIEW v_trip_report OWNER TO taxi_admin;
ALTER VIEW v_trips_operational OWNER TO taxi_admin;
ALTER MATERIALIZED VIEW mv_zone_daily_summary OWNER TO taxi_admin;

-- Проверяем права без изменения данных. Ожидается false, false, false, true.
SELECT has_table_privilege('taxi_developer','trip_charges','SELECT'),
       has_table_privilege('taxi_analyst','trips','UPDATE'),
       has_table_privilege('taxi_dispatcher','mv_zone_daily_summary','SELECT'),
       has_table_privilege('taxi_analyst','v_trip_report','SELECT');
