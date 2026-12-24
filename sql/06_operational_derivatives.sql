\set ON_ERROR_STOP on

-- Operational derivatives.  These tables never overwrite the 20 original
-- contract tables; they make the synthetic operating process auditable.

CREATE TABLE IF NOT EXISTS sim.driver_performance (
    driver_performance_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    simulation_run_id bigint NOT NULL REFERENCES sim.simulation_run(simulation_run_id) ON DELETE CASCADE,
    driver_id bigint NOT NULL REFERENCES sim.driver(driver_id) ON DELETE CASCADE,
    total_orders bigint NOT NULL CHECK (total_orders >= 0),
    completed_count bigint NOT NULL CHECK (completed_count >= 0),
    cancelled_count bigint NOT NULL CHECK (cancelled_count >= 0),
    completion_rate numeric(7,6) NOT NULL CHECK (completion_rate BETWEEN 0 AND 1),
    avg_arrival_minutes numeric(10,2) CHECK (avg_arrival_minutes IS NULL OR avg_arrival_minutes >= 0),
    total_earnings numeric(16,2) NOT NULL DEFAULT 0 CHECK (total_earnings >= 0),
    avg_earnings_per_trip numeric(14,2) CHECK (avg_earnings_per_trip IS NULL OR avg_earnings_per_trip >= 0),
    complaint_count bigint NOT NULL DEFAULT 0 CHECK (complaint_count >= 0),
    avg_complaint_severity numeric(4,2) CHECK (avg_complaint_severity IS NULL OR avg_complaint_severity BETWEEN 1 AND 5),
    performance_profile jsonb NOT NULL DEFAULT '{}'::jsonb,
    computed_at timestamptz NOT NULL DEFAULT now(),
    source_label text NOT NULL DEFAULT 'SYNTHETIC' CHECK (source_label = 'SYNTHETIC'),
    CHECK (completed_count + cancelled_count <= total_orders),
    UNIQUE(simulation_run_id, driver_id)
);

CREATE TABLE IF NOT EXISTS sim.cancellation_detail (
    cancellation_detail_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    order_id bigint NOT NULL UNIQUE REFERENCES sim.order_request(order_id) ON DELETE CASCADE,
    simulation_run_id bigint NOT NULL REFERENCES sim.simulation_run(simulation_run_id) ON DELETE CASCADE,
    passenger_id bigint NOT NULL REFERENCES sim.passenger(passenger_id),
    cancel_stage text NOT NULL CHECK (cancel_stage IN ('before_dispatch','after_accept','after_arrive')),
    cancel_reason text NOT NULL,
    time_to_cancel_seconds integer NOT NULL CHECK (time_to_cancel_seconds >= 0),
    pickup_zone_id smallint NOT NULL REFERENCES core.taxi_zone(zone_id),
    platform_id smallint NOT NULL REFERENCES core.platform(platform_id),
    requested_at timestamptz NOT NULL,
    cancelled_at timestamptz NOT NULL,
    context jsonb NOT NULL DEFAULT '{}'::jsonb,
    computed_at timestamptz NOT NULL DEFAULT now(),
    source_label text NOT NULL DEFAULT 'SYNTHETIC' CHECK (source_label = 'SYNTHETIC'),
    CHECK (cancelled_at >= requested_at)
);

CREATE TABLE IF NOT EXISTS sim.reposition_event (
    reposition_event_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    simulation_run_id bigint NOT NULL REFERENCES sim.simulation_run(simulation_run_id) ON DELETE CASCADE,
    driver_id bigint NOT NULL REFERENCES sim.driver(driver_id) ON DELETE CASCADE,
    order_id bigint REFERENCES sim.order_request(order_id) ON DELETE SET NULL,
    from_zone_id smallint NOT NULL REFERENCES core.taxi_zone(zone_id),
    to_zone_id smallint NOT NULL REFERENCES core.taxi_zone(zone_id),
    departed_at timestamptz NOT NULL,
    arrived_at timestamptz NOT NULL,
    reason text NOT NULL CHECK (reason IN ('pickup_reposition','strategy_rebalance')),
    distance_method text NOT NULL DEFAULT 'ZONE_LEVEL_ASSUMPTION' CHECK (distance_method = 'ZONE_LEVEL_ASSUMPTION'),
    metadata jsonb NOT NULL DEFAULT '{}'::jsonb,
    source_label text NOT NULL DEFAULT 'SYNTHETIC' CHECK (source_label = 'SYNTHETIC'),
    CHECK (arrived_at > departed_at),
    CHECK (from_zone_id <> to_zone_id),
    UNIQUE(driver_id, departed_at, arrived_at)
);

CREATE TABLE IF NOT EXISTS analytics.zone_hourly_supply_demand (
    zone_hourly_sd_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    simulation_run_id bigint NOT NULL REFERENCES sim.simulation_run(simulation_run_id) ON DELETE CASCADE,
    bucket_at timestamptz NOT NULL,
    pickup_zone_id smallint NOT NULL REFERENCES core.taxi_zone(zone_id),
    demand_trip_count bigint NOT NULL DEFAULT 0 CHECK (demand_trip_count >= 0),
    avg_wait_seconds numeric(12,2) CHECK (avg_wait_seconds IS NULL OR avg_wait_seconds >= 0),
    supply_driver_count bigint NOT NULL DEFAULT 0 CHECK (supply_driver_count >= 0),
    supply_demand_gap bigint NOT NULL,
    imbalance_index numeric(7,6) CHECK (imbalance_index IS NULL OR imbalance_index BETWEEN -1 AND 1),
    suggested_surge_multiplier numeric(4,2) NOT NULL DEFAULT 1.0 CHECK (suggested_surge_multiplier BETWEEN 1.0 AND 3.0),
    context jsonb NOT NULL DEFAULT '{}'::jsonb,
    computed_at timestamptz NOT NULL DEFAULT now(),
    demand_source_label text NOT NULL DEFAULT 'REAL_TLC_DERIVED' CHECK (demand_source_label = 'REAL_TLC_DERIVED'),
    supply_source_label text NOT NULL DEFAULT 'SYNTHETIC' CHECK (supply_source_label = 'SYNTHETIC'),
    source_label text NOT NULL DEFAULT 'MIXED_DERIVED' CHECK (source_label = 'MIXED_DERIVED'),
    UNIQUE(simulation_run_id, bucket_at, pickup_zone_id)
);

CREATE TABLE IF NOT EXISTS analytics.surge_event (
    surge_event_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    bucket_at timestamptz NOT NULL,
    pickup_zone_id smallint NOT NULL REFERENCES core.taxi_zone(zone_id),
    platform_id smallint NOT NULL REFERENCES core.platform(platform_id),
    observed_trip_count bigint NOT NULL CHECK (observed_trip_count >= 0),
    baseline_trip_count numeric(14,2) NOT NULL CHECK (baseline_trip_count >= 0),
    z_score numeric(12,6) NOT NULL,
    surge_multiplier numeric(4,2) NOT NULL CHECK (surge_multiplier BETWEEN 1.0 AND 3.0),
    duration_hours integer NOT NULL DEFAULT 1 CHECK (duration_hours >= 1),
    severity text NOT NULL CHECK (severity IN ('info','warning','critical')),
    explanation text NOT NULL,
    computed_at timestamptz NOT NULL DEFAULT now(),
    source_label text NOT NULL DEFAULT 'REAL_TLC_DERIVED' CHECK (source_label = 'REAL_TLC_DERIVED'),
    UNIQUE(bucket_at, pickup_zone_id, platform_id)
);

CREATE INDEX IF NOT EXISTS ix_reposition_run_time ON sim.reposition_event(simulation_run_id, departed_at);
CREATE INDEX IF NOT EXISTS ix_cancel_run_time ON sim.cancellation_detail(simulation_run_id, cancelled_at);
CREATE INDEX IF NOT EXISTS ix_supply_demand_time_zone ON analytics.zone_hourly_supply_demand(bucket_at, pickup_zone_id);
CREATE INDEX IF NOT EXISTS ix_surge_time_severity ON analytics.surge_event(bucket_at, severity);

CREATE OR REPLACE VIEW analytics.v_driver_ranking AS
SELECT dp.*, d.driver_code, d.vehicle_class, p.platform_code,
       round((dp.completion_rate * 40
         + CASE WHEN max(dp.total_earnings) OVER () > 0 THEN dp.total_earnings / max(dp.total_earnings) OVER () * 30 ELSE 0 END
         + CASE WHEN dp.complaint_count = 0 THEN 20 ELSE greatest(0, 20 - dp.complaint_count * 4) END
         + CASE WHEN dp.avg_arrival_minutes IS NULL THEN 0 ELSE greatest(0, least(10, 15 - dp.avg_arrival_minutes)) END)::numeric, 2) overall_score
FROM sim.driver_performance dp
JOIN sim.driver d USING(driver_id)
JOIN core.platform p ON p.platform_id=d.platform_id;

CREATE OR REPLACE VIEW analytics.v_cancellation_funnel AS
SELECT simulation_run_id, cancel_stage, count(*) cancelled_count,
       round(count(*)::numeric / nullif(sum(count(*)) OVER (PARTITION BY simulation_run_id),0),4) stage_ratio,
       round(avg(time_to_cancel_seconds)/60.0,1) avg_minutes_to_cancel,
       'SYNTHETIC'::text source_label
FROM sim.cancellation_detail
GROUP BY simulation_run_id,cancel_stage;

