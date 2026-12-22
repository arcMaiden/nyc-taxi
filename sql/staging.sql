-- Временное хранение исходных строк перед переносом.
CREATE TABLE staging_trips (
    trip_id BIGINT PRIMARY KEY DEFAULT nextval('trips_trip_id_seq'),
    vendor_id INTEGER,
    pickup_datetime TIMESTAMP,
    dropoff_datetime TIMESTAMP,
    passenger_count INTEGER,
    trip_distance NUMERIC,
    rate_code_id INTEGER,
    store_and_fwd_flag TEXT,
    pickup_location_id INTEGER,
    dropoff_location_id INTEGER,
    payment_type_id INTEGER,
    fare_amount NUMERIC,
    extra NUMERIC,
    mta_tax NUMERIC,
    tip_amount NUMERIC,
    tolls_amount NUMERIC,
    improvement_surcharge NUMERIC,
    congestion_surcharge NUMERIC,
    airport_fee NUMERIC,
    total_amount NUMERIC
);
