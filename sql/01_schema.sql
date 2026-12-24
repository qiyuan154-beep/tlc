\set ON_ERROR_STOP on

-- 20 张业务表。所有时间均保存为 timestamptz，TLC 原始本地时间在导入时按 America/New_York 解释。

CREATE TABLE IF NOT EXISTS raw.ingest_batch (
    batch_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    batch_key text NOT NULL UNIQUE,
    source_kind text NOT NULL CHECK (source_kind IN ('TLC_HVFHV','TLC_ZONE','SYNTHETIC')),
    status text NOT NULL DEFAULT 'created' CHECK (status IN ('created','downloading','processing','loaded','failed')),
    random_seed bigint,
    config jsonb NOT NULL DEFAULT '{}'::jsonb,
    started_at timestamptz NOT NULL DEFAULT now(),
    finished_at timestamptz,
    error_message text,
    CHECK (finished_at IS NULL OR finished_at >= started_at)
);

CREATE TABLE IF NOT EXISTS raw.source_file (
    source_file_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    batch_id bigint NOT NULL REFERENCES raw.ingest_batch(batch_id) ON DELETE RESTRICT,
    source_url text NOT NULL,
    local_path text NOT NULL,
    source_year smallint CHECK (source_year BETWEEN 2019 AND 2100),
    source_month smallint CHECK (source_month BETWEEN 1 AND 12),
    byte_size bigint CHECK (byte_size IS NULL OR byte_size >= 0),
    sha256 char(64),
    etag text,
    download_status text NOT NULL DEFAULT 'pending' CHECK (download_status IN ('pending','partial','complete','failed')),
    downloaded_at timestamptz,
    UNIQUE(source_url),
    UNIQUE(local_path)
);

CREATE TABLE IF NOT EXISTS raw.hvfhv_stage (
    stage_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    source_file_id bigint NOT NULL REFERENCES raw.source_file(source_file_id) ON DELETE RESTRICT,
    source_row_number bigint NOT NULL CHECK (source_row_number > 0),
    payload jsonb NOT NULL,
    validation_errors jsonb NOT NULL DEFAULT '[]'::jsonb,
    loaded_at timestamptz NOT NULL DEFAULT now(),
    UNIQUE(source_file_id, source_row_number)
);

CREATE TABLE IF NOT EXISTS core.taxi_zone (
    zone_id smallint PRIMARY KEY CHECK (zone_id BETWEEN 1 AND 265),
    borough text NOT NULL,
    zone_name text NOT NULL,
    service_zone text,
    centroid_lon numeric(9,6),
    centroid_lat numeric(9,6),
    source_label text NOT NULL DEFAULT 'NYC_TLC_OFFICIAL'
);

-- Official TLC lookup contains duplicate display names within a borough.
-- zone_id is the only stable unique business key; remove the legacy constraint on upgrades.
ALTER TABLE core.taxi_zone DROP CONSTRAINT IF EXISTS taxi_zone_borough_zone_name_key;

CREATE TABLE IF NOT EXISTS core.platform (
    platform_id smallint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    platform_code text NOT NULL UNIQUE,
    platform_name text NOT NULL,
    hvfhs_license_num text NOT NULL UNIQUE CHECK (hvfhs_license_num ~ '^HV[0-9]{4}$'),
    is_current boolean NOT NULL DEFAULT true
);

CREATE TABLE IF NOT EXISTS core.trip_sample (
    trip_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    source_file_id bigint NOT NULL REFERENCES raw.source_file(source_file_id) ON DELETE RESTRICT,
    source_row_number bigint NOT NULL,
    platform_id smallint NOT NULL REFERENCES core.platform(platform_id),
    dispatching_base_num text,
    originating_base_num text,
    request_at timestamptz,
    on_scene_at timestamptz,
    pickup_at timestamptz NOT NULL,
    dropoff_at timestamptz NOT NULL,
    pickup_zone_id smallint NOT NULL REFERENCES core.taxi_zone(zone_id),
    dropoff_zone_id smallint NOT NULL REFERENCES core.taxi_zone(zone_id),
    trip_miles numeric(10,3) NOT NULL CHECK (trip_miles >= 0 AND trip_miles <= 1000),
    trip_seconds integer NOT NULL CHECK (trip_seconds > 0 AND trip_seconds <= 86400),
    base_passenger_fare numeric(12,2) CHECK (base_passenger_fare >= -100),
    tolls numeric(12,2) CHECK (tolls >= 0),
    bcf numeric(12,2) CHECK (bcf >= 0),
    sales_tax numeric(12,2) CHECK (sales_tax >= 0),
    congestion_surcharge numeric(12,2) CHECK (congestion_surcharge >= 0),
    airport_fee numeric(12,2) CHECK (airport_fee >= 0),
    tips numeric(12,2) CHECK (tips >= 0),
    driver_pay numeric(12,2) CHECK (driver_pay >= 0),
    cbd_congestion_fee numeric(12,2) CHECK (cbd_congestion_fee IS NULL OR cbd_congestion_fee >= 0),
    shared_request_flag boolean,
    shared_match_flag boolean,
    wav_request_flag boolean,
    wav_match_flag boolean,
    sample_probability numeric(12,10) NOT NULL CHECK (sample_probability > 0 AND sample_probability <= 1),
    sample_weight numeric(18,6) NOT NULL CHECK (sample_weight >= 1),
    stratum_key text NOT NULL,
    sample_seed bigint NOT NULL,
    source_label text NOT NULL DEFAULT 'REAL_TLC_SAMPLE' CHECK (source_label = 'REAL_TLC_SAMPLE'),
    CHECK (dropoff_at > pickup_at),
    CHECK (request_at IS NULL OR pickup_at >= request_at),
    CHECK (NOT COALESCE(shared_match_flag,false) OR COALESCE(shared_request_flag,false)),
    UNIQUE(source_file_id, source_row_number)
);

CREATE TABLE IF NOT EXISTS core.hourly_zone_metric (
    metric_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    source_file_id bigint NOT NULL REFERENCES raw.source_file(source_file_id) ON DELETE RESTRICT,
    bucket_at timestamptz NOT NULL,
    platform_id smallint NOT NULL REFERENCES core.platform(platform_id),
    pickup_zone_id smallint NOT NULL REFERENCES core.taxi_zone(zone_id),
    trip_count bigint NOT NULL CHECK (trip_count >= 0),
    avg_wait_seconds numeric(12,2),
    avg_trip_miles numeric(12,3),
    avg_driver_pay numeric(12,2),
    total_driver_pay numeric(18,2),
    source_label text NOT NULL DEFAULT 'REAL_TLC_DERIVED' CHECK (source_label = 'REAL_TLC_DERIVED'),
    UNIQUE(source_file_id, bucket_at, platform_id, pickup_zone_id)
);

CREATE TABLE IF NOT EXISTS core.od_metric (
    od_metric_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    source_file_id bigint NOT NULL REFERENCES raw.source_file(source_file_id) ON DELETE RESTRICT,
    service_date date NOT NULL,
    pickup_zone_id smallint NOT NULL REFERENCES core.taxi_zone(zone_id),
    dropoff_zone_id smallint NOT NULL REFERENCES core.taxi_zone(zone_id),
    platform_id smallint NOT NULL REFERENCES core.platform(platform_id),
    trip_count bigint NOT NULL CHECK (trip_count >= 0),
    avg_trip_seconds numeric(12,2),
    avg_trip_miles numeric(12,3),
    source_label text NOT NULL DEFAULT 'REAL_TLC_DERIVED' CHECK (source_label = 'REAL_TLC_DERIVED'),
    UNIQUE(source_file_id, service_date, pickup_zone_id, dropoff_zone_id, platform_id)
);

CREATE TABLE IF NOT EXISTS sim.simulation_run (
    simulation_run_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    run_key text NOT NULL UNIQUE,
    base_batch_id bigint NOT NULL REFERENCES raw.ingest_batch(batch_id) ON DELETE RESTRICT,
    seed bigint NOT NULL,
    window_start timestamptz NOT NULL,
    window_end timestamptz NOT NULL,
    config jsonb NOT NULL,
    status text NOT NULL DEFAULT 'created' CHECK (status IN ('created','running','completed','failed')),
    created_at timestamptz NOT NULL DEFAULT now(),
    completed_at timestamptz,
    source_label text NOT NULL DEFAULT 'SYNTHETIC' CHECK (source_label = 'SYNTHETIC'),
    CHECK (window_end > window_start)
);

CREATE TABLE IF NOT EXISTS sim.driver (
    driver_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    simulation_run_id bigint NOT NULL REFERENCES sim.simulation_run(simulation_run_id) ON DELETE CASCADE,
    driver_code text NOT NULL,
    platform_id smallint NOT NULL REFERENCES core.platform(platform_id),
    home_zone_id smallint REFERENCES core.taxi_zone(zone_id),
    vehicle_class text NOT NULL CHECK (vehicle_class IN ('standard','xl','wav','premium')),
    synthetic_profile jsonb NOT NULL DEFAULT '{}'::jsonb,
    source_label text NOT NULL DEFAULT 'SYNTHETIC' CHECK (source_label = 'SYNTHETIC'),
    UNIQUE(simulation_run_id, driver_code)
);

CREATE TABLE IF NOT EXISTS sim.passenger (
    passenger_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    simulation_run_id bigint NOT NULL REFERENCES sim.simulation_run(simulation_run_id) ON DELETE CASCADE,
    passenger_code text NOT NULL,
    segment text NOT NULL CHECK (segment IN ('commuter','leisure','airport','occasional','frequent')),
    synthetic_profile jsonb NOT NULL DEFAULT '{}'::jsonb,
    source_label text NOT NULL DEFAULT 'SYNTHETIC' CHECK (source_label = 'SYNTHETIC'),
    UNIQUE(simulation_run_id, passenger_code)
);

CREATE TABLE IF NOT EXISTS sim.driver_shift (
    shift_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    driver_id bigint NOT NULL REFERENCES sim.driver(driver_id) ON DELETE CASCADE,
    online_at timestamptz NOT NULL,
    offline_at timestamptz NOT NULL,
    start_zone_id smallint REFERENCES core.taxi_zone(zone_id),
    end_zone_id smallint REFERENCES core.taxi_zone(zone_id),
    source_label text NOT NULL DEFAULT 'SYNTHETIC' CHECK (source_label = 'SYNTHETIC'),
    CHECK (offline_at > online_at),
    UNIQUE(driver_id, online_at)
);

CREATE TABLE IF NOT EXISTS sim.order_request (
    order_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    simulation_run_id bigint NOT NULL REFERENCES sim.simulation_run(simulation_run_id) ON DELETE CASCADE,
    order_code text NOT NULL,
    passenger_id bigint NOT NULL REFERENCES sim.passenger(passenger_id),
    platform_id smallint NOT NULL REFERENCES core.platform(platform_id),
    linked_trip_id bigint REFERENCES core.trip_sample(trip_id) ON DELETE RESTRICT,
    requested_at timestamptz NOT NULL,
    pickup_zone_id smallint NOT NULL REFERENCES core.taxi_zone(zone_id),
    dropoff_zone_id smallint NOT NULL REFERENCES core.taxi_zone(zone_id),
    status text NOT NULL CHECK (status IN ('completed','cancelled','unassigned')),
    cancel_reason text,
    source_label text NOT NULL DEFAULT 'SYNTHETIC' CHECK (source_label = 'SYNTHETIC'),
    CHECK ((status = 'cancelled' AND linked_trip_id IS NULL AND cancel_reason IS NOT NULL)
        OR (status = 'completed' AND linked_trip_id IS NOT NULL AND cancel_reason IS NULL)
        OR (status = 'unassigned' AND linked_trip_id IS NULL AND cancel_reason IS NULL)),
    UNIQUE(simulation_run_id, order_code),
    UNIQUE(simulation_run_id, linked_trip_id)
);

CREATE TABLE IF NOT EXISTS sim.assignment_event (
    assignment_event_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    order_id bigint NOT NULL REFERENCES sim.order_request(order_id) ON DELETE CASCADE,
    driver_id bigint REFERENCES sim.driver(driver_id),
    event_type text NOT NULL CHECK (event_type IN ('offered','accepted','rejected','arrived','picked_up','completed','cancelled')),
    event_at timestamptz NOT NULL,
    zone_id smallint REFERENCES core.taxi_zone(zone_id),
    metadata jsonb NOT NULL DEFAULT '{}'::jsonb,
    source_label text NOT NULL DEFAULT 'SYNTHETIC' CHECK (source_label = 'SYNTHETIC'),
    UNIQUE(order_id, event_type, event_at)
);

CREATE TABLE IF NOT EXISTS sim.complaint (
    complaint_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    order_id bigint NOT NULL UNIQUE REFERENCES sim.order_request(order_id) ON DELETE CASCADE,
    complaint_type text NOT NULL CHECK (complaint_type IN ('wait_time','driver_behavior','fare','route','vehicle','other')),
    severity smallint NOT NULL CHECK (severity BETWEEN 1 AND 5),
    filed_at timestamptz NOT NULL,
    resolved_at timestamptz,
    resolution_status text NOT NULL CHECK (resolution_status IN ('open','resolved','rejected')),
    source_label text NOT NULL DEFAULT 'SYNTHETIC' CHECK (source_label = 'SYNTHETIC'),
    CHECK (resolved_at IS NULL OR resolved_at >= filed_at)
);

CREATE TABLE IF NOT EXISTS sim.strategy_result (
    strategy_result_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    simulation_run_id bigint NOT NULL REFERENCES sim.simulation_run(simulation_run_id) ON DELETE CASCADE,
    scenario_code text NOT NULL,
    strategy_code text NOT NULL,
    metric_code text NOT NULL,
    metric_value numeric(20,6) NOT NULL,
    metric_unit text NOT NULL,
    assumptions jsonb NOT NULL DEFAULT '{}'::jsonb,
    source_label text NOT NULL DEFAULT 'SCENARIO_INJECTED' CHECK (source_label = 'SCENARIO_INJECTED'),
    UNIQUE(simulation_run_id, scenario_code, strategy_code, metric_code)
);

CREATE TABLE IF NOT EXISTS analytics.anomaly_finding (
    anomaly_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    detected_at timestamptz NOT NULL DEFAULT now(),
    metric_code text NOT NULL,
    scope_type text NOT NULL CHECK (scope_type IN ('city','borough','zone','platform')),
    scope_key text NOT NULL,
    bucket_at timestamptz NOT NULL,
    observed_value numeric(20,6) NOT NULL,
    baseline_value numeric(20,6) NOT NULL,
    z_score numeric(12,6),
    severity text NOT NULL CHECK (severity IN ('info','warning','critical')),
    explanation text NOT NULL,
    source_label text NOT NULL CHECK (source_label IN ('REAL_TLC_DERIVED','SYNTHETIC','SCENARIO_INJECTED')),
    UNIQUE(metric_code, scope_type, scope_key, bucket_at, source_label)
);

CREATE TABLE IF NOT EXISTS analytics.data_quality_result (
    quality_result_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    batch_id bigint NOT NULL REFERENCES raw.ingest_batch(batch_id) ON DELETE CASCADE,
    check_code text NOT NULL,
    check_name text NOT NULL,
    status text NOT NULL CHECK (status IN ('pass','warn','fail')),
    checked_rows bigint CHECK (checked_rows >= 0),
    failed_rows bigint CHECK (failed_rows >= 0),
    details jsonb NOT NULL DEFAULT '{}'::jsonb,
    checked_at timestamptz NOT NULL DEFAULT now(),
    UNIQUE(batch_id, check_code),
    CHECK (failed_rows IS NULL OR checked_rows IS NULL OR failed_rows <= checked_rows)
);

CREATE TABLE IF NOT EXISTS knowledge.document (
    document_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    document_key text NOT NULL UNIQUE,
    title text NOT NULL,
    body text NOT NULL,
    source_uri text,
    source_type text NOT NULL CHECK (source_type IN ('metric_definition','data_dictionary','runbook','insight')),
    metadata jsonb NOT NULL DEFAULT '{}'::jsonb,
    search_vector tsvector GENERATED ALWAYS AS (to_tsvector('simple', coalesce(title,'') || ' ' || coalesce(body,''))) STORED,
    embedding_model text,
    embedding_json jsonb,
    updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS knowledge.retrieval_evaluation (
    evaluation_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    evaluation_run_key text NOT NULL,
    query_text text NOT NULL,
    relevant_document_keys text[] NOT NULL,
    retrieved_document_keys text[] NOT NULL,
    k smallint NOT NULL CHECK (k BETWEEN 1 AND 100),
    recall_at_k numeric(8,6) NOT NULL CHECK (recall_at_k BETWEEN 0 AND 1),
    bm25_weight numeric(8,6) CHECK (bm25_weight BETWEEN 0 AND 1),
    vector_weight numeric(8,6) CHECK (vector_weight BETWEEN 0 AND 1),
    created_at timestamptz NOT NULL DEFAULT now(),
    UNIQUE(evaluation_run_key, query_text, k)
);

CREATE INDEX IF NOT EXISTS ix_trip_pickup_at ON core.trip_sample (pickup_at);
CREATE INDEX IF NOT EXISTS ix_trip_platform_pickup ON core.trip_sample (platform_id, pickup_at);
CREATE INDEX IF NOT EXISTS ix_trip_pu_time ON core.trip_sample (pickup_zone_id, pickup_at);
CREATE INDEX IF NOT EXISTS ix_trip_od ON core.trip_sample (pickup_zone_id, dropoff_zone_id);
CREATE INDEX IF NOT EXISTS ix_hourly_bucket_zone ON core.hourly_zone_metric (bucket_at, pickup_zone_id);
CREATE INDEX IF NOT EXISTS ix_od_date_pu ON core.od_metric (service_date, pickup_zone_id, trip_count DESC);
CREATE INDEX IF NOT EXISTS ix_order_run_status ON sim.order_request (simulation_run_id, status, requested_at);
CREATE INDEX IF NOT EXISTS ix_event_driver_time ON sim.assignment_event (driver_id, event_at);
CREATE INDEX IF NOT EXISTS ix_anomaly_bucket ON analytics.anomaly_finding (bucket_at, severity);
CREATE INDEX IF NOT EXISTS ix_document_fts ON knowledge.document USING gin (search_vector);

