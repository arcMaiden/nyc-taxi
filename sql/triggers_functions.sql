-- Оценка поездки по начислениям за милю. Пороги выбраны для учебного примера.
CREATE FUNCTION trip_risk(p_trip_id BIGINT) RETURNS TEXT
LANGUAGE plpgsql AS $$
DECLARE
    price NUMERIC;
BEGIN
    SELECT c.total_amount / t.trip_distance INTO price
    FROM trips t JOIN trip_charges c USING (trip_id)
    WHERE t.trip_id = p_trip_id;
    IF NOT FOUND THEN RETURN 'UNKNOWN'; END IF;
    IF price > 20 OR price < 1 THEN RETURN 'HIGH'; END IF;
    IF price > 10 THEN RETURN 'MEDIUM'; END IF;
    RETURN 'LOW';
END;
$$;

-- Начисления не должны быть меньше основной стоимости.
CREATE FUNCTION check_charges() RETURNS TRIGGER
LANGUAGE plpgsql AS $$
BEGIN
    IF NEW.total_amount < NEW.fare_amount OR
       NEW.total_amount = 'NaN'::numeric OR NEW.fare_amount = 'NaN'::numeric THEN
        RAISE EXCEPTION 'Invalid fare or total amount';
    END IF;
    RETURN NEW;
END;
$$;

CREATE TRIGGER check_trip_charges
BEFORE INSERT OR UPDATE ON trip_charges
FOR EACH ROW EXECUTE FUNCTION check_charges();

CREATE TABLE audit_log (
    audit_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    username TEXT NOT NULL,
    changed_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
    table_name TEXT NOT NULL,
    operation TEXT NOT NULL,
    old_data JSONB,
    new_data JSONB
);

-- Функция пишет в журнал с правами владельца, даже если у загрузчика нет INSERT.
CREATE FUNCTION write_audit() RETURNS TRIGGER
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public AS $$
BEGIN
    INSERT INTO public.audit_log (username, table_name, operation, old_data, new_data)
    VALUES (session_user, TG_TABLE_NAME, TG_OP,
            CASE WHEN TG_OP <> 'INSERT' THEN to_jsonb(OLD) END,
            CASE WHEN TG_OP <> 'DELETE' THEN to_jsonb(NEW) END);
    RETURN NULL;
END;
$$;

CREATE TRIGGER audit_charges AFTER INSERT OR UPDATE OR DELETE ON trip_charges
FOR EACH ROW EXECUTE FUNCTION write_audit();

CREATE TRIGGER audit_trips AFTER UPDATE OR DELETE ON trips
FOR EACH ROW EXECUTE FUNCTION write_audit();
