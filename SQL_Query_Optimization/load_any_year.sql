-- Appends one year from staging_flights to the existing star schema.
-- Year is derived from the data. Refuses to load a year already present.

-- =============================================================================
-- 0. SANITY CHECKS
-- =============================================================================
DO $$
BEGIN
    IF current_database() <> 'airline_ontime' THEN
        RAISE EXCEPTION 'You are connected to "%". Connect to "airline_ontime" first.',
            current_database();
    END IF;
END $$;

DO $$
DECLARE
    missing TEXT;
BEGIN
    SELECT string_agg(t, ', ') INTO missing
    FROM (SELECT t FROM (VALUES
            ('fact_flights'), ('dim_date'), ('dim_carrier'),
            ('dim_airport'), ('dim_cancellation')) AS x(t)
          WHERE NOT EXISTS (SELECT 1 FROM information_schema.tables
                            WHERE table_schema = 'public' AND table_name = x.t)) s;
    IF missing IS NOT NULL THEN
        RAISE EXCEPTION 'Missing tables: %.', missing;
    END IF;
END $$;

-- Staging must be non-empty, hold exactly one year, and that year must be new
DO $$
DECLARE
    n_stage BIGINT;
    n_years INT;
    v_year  INT;
    n_exist BIGINT;
BEGIN
    SELECT COUNT(*) INTO n_stage FROM staging_flights;
    IF n_stage = 0 THEN
        RAISE EXCEPTION 'staging_flights is empty. Import the CSV first.';
    END IF;

    SELECT COUNT(DISTINCT EXTRACT(YEAR FROM flight_date)) INTO n_years
    FROM staging_flights;
    IF n_years <> 1 THEN
        RAISE EXCEPTION
            'staging_flights holds % distinct years, expected exactly 1. Did you forget to TRUNCATE?',
            n_years;
    END IF;

    SELECT EXTRACT(YEAR FROM MIN(flight_date))::INT INTO v_year FROM staging_flights;

    SELECT COUNT(*) INTO n_exist
    FROM fact_flights f JOIN dim_date d ON d.date_key = f.date_key
    WHERE d.year = v_year;

    IF n_exist > 0 THEN
        RAISE EXCEPTION
            'Year % is already loaded (% rows in fact_flights). Aborting to avoid duplicates.',
            v_year, n_exist;
    END IF;

    RAISE NOTICE 'Staging holds year % with % rows. Proceeding.', v_year, n_stage;
END $$;

-- =============================================================================
-- 1. EXTEND DIMENSIONS (unchanged from 03 — already year-agnostic)
-- =============================================================================
ANALYZE staging_flights;

INSERT INTO dim_date (
    date_key, full_date, year, quarter, month, month_name,
    day_of_month, day_of_week, day_name, is_weekend
)
SELECT DISTINCT
    TO_CHAR(flight_date, 'YYYYMMDD')::INT,
    flight_date,
    EXTRACT(YEAR    FROM flight_date)::SMALLINT,
    EXTRACT(QUARTER FROM flight_date)::SMALLINT,
    EXTRACT(MONTH   FROM flight_date)::SMALLINT,
    TO_CHAR(flight_date, 'FMMonth'),
    EXTRACT(DAY     FROM flight_date)::SMALLINT,
    EXTRACT(ISODOW  FROM flight_date)::SMALLINT,
    TO_CHAR(flight_date, 'FMDay'),
    EXTRACT(ISODOW  FROM flight_date) IN (6, 7)
FROM staging_flights
ON CONFLICT (date_key) DO NOTHING;

INSERT INTO dim_airport (airport_id, airport_code, city_name, state, state_name, wac)
SELECT DISTINCT origin_airport_id::INT, origin, origin_city_name,
       origin_state, origin_state_name, origin_wac::SMALLINT
FROM staging_flights
UNION
SELECT DISTINCT dest_airport_id::INT, dest, dest_city_name,
       dest_state, dest_state_name, dest_wac::SMALLINT
FROM staging_flights
ON CONFLICT (airport_id) DO NOTHING;

INSERT INTO dim_carrier (carrier_code, carrier_name)
SELECT DISTINCT reporting_airline, reporting_airline
FROM staging_flights
ON CONFLICT (carrier_code) DO NOTHING;

-- =============================================================================
-- 2. APPEND FACT ROWS (unchanged from 03)
-- =============================================================================
INSERT INTO fact_flights (
    date_key, carrier_key, origin_airport_key, dest_airport_key,
    cancellation_key, tail_number, flight_number,
    crs_dep_time, crs_arr_time, crs_elapsed_time,
    dep_time, arr_time, actual_elapsed_time,
    dep_delay, arr_delay, taxi_out, taxi_in, air_time,
    distance, distance_group, cancelled, diverted,
    carrier_delay, weather_delay, nas_delay,
    security_delay, late_aircraft_delay
)
SELECT
    TO_CHAR(s.flight_date, 'YYYYMMDD')::INT,
    c.carrier_key, oa.airport_key, da.airport_key, cn.cancellation_key,
    s.tail_number, s.flight_number::INT,
    s.crs_dep_time::SMALLINT, s.crs_arr_time::SMALLINT, s.crs_elapsed_time,
    s.dep_time::SMALLINT, s.arr_time::SMALLINT, s.actual_elapsed_time,
    s.dep_delay, s.arr_delay, s.taxi_out, s.taxi_in, s.air_time,
    s.distance, s.distance_group::SMALLINT,
    (s.cancelled = 1), (s.diverted = 1),
    s.carrier_delay, s.weather_delay, s.nas_delay,
    s.security_delay, s.late_aircraft_delay
FROM staging_flights s
JOIN dim_carrier c            ON c.carrier_code       = s.reporting_airline
JOIN dim_airport oa           ON oa.airport_id        = s.origin_airport_id::INT
JOIN dim_airport da           ON da.airport_id        = s.dest_airport_id::INT
LEFT JOIN dim_cancellation cn ON cn.cancellation_code = s.cancellation_code;

-- =============================================================================
-- 3. VERIFY: every staging row must have landed in fact
-- =============================================================================
DO $$
DECLARE
    v_year   INT;
    n_stage  BIGINT;
    n_loaded BIGINT;
    n_total  BIGINT;
BEGIN
    SELECT EXTRACT(YEAR FROM MIN(flight_date))::INT, COUNT(*)
    INTO v_year, n_stage FROM staging_flights;

    SELECT COUNT(*) INTO n_loaded
    FROM fact_flights f JOIN dim_date d ON d.date_key = f.date_key
    WHERE d.year = v_year;

    SELECT COUNT(*) INTO n_total FROM fact_flights;

    IF n_loaded <> n_stage THEN
        RAISE EXCEPTION
            'Row mismatch for %: staging had %, fact received %. % rows dropped by the dimension joins.',
            v_year, n_stage, n_loaded, n_stage - n_loaded;
    END IF;

    RAISE NOTICE 'OK: year % loaded % rows. fact_flights total is now %.',
        v_year, n_loaded, n_total;
END $$;

-- =============================================================================
-- 4. EMPTY STAGING (03 omitted this — it matters for the loop)
-- =============================================================================
TRUNCATE TABLE staging_flights;