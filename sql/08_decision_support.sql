\set ON_ERROR_STOP on

ALTER TABLE sim.assignment_event DROP CONSTRAINT IF EXISTS assignment_event_driver_id_fkey;
ALTER TABLE sim.assignment_event ADD CONSTRAINT assignment_event_driver_id_fkey
  FOREIGN KEY(driver_id) REFERENCES sim.driver(driver_id) ON DELETE SET NULL;

-- Order-level analytic snapshot. Completed rows copy the linked real TLC
-- sample; cancelled/unassigned rows are explicitly labelled synthetic estimates.
ALTER TABLE sim.order_request ADD COLUMN IF NOT EXISTS trip_miles numeric(10,3);
ALTER TABLE sim.order_request ADD COLUMN IF NOT EXISTS trip_seconds integer;
ALTER TABLE sim.order_request ADD COLUMN IF NOT EXISTS base_passenger_fare numeric(12,2);
ALTER TABLE sim.order_request ADD COLUMN IF NOT EXISTS bcf numeric(12,2);
ALTER TABLE sim.order_request ADD COLUMN IF NOT EXISTS sales_tax numeric(12,2);
ALTER TABLE sim.order_request ADD COLUMN IF NOT EXISTS trip_metric_source text;

ALTER TABLE sim.order_request DROP CONSTRAINT IF EXISTS ck_order_trip_metrics_nonnegative;
ALTER TABLE sim.order_request ADD CONSTRAINT ck_order_trip_metrics_nonnegative CHECK (
  (trip_miles IS NULL OR trip_miles>=0) AND (trip_seconds IS NULL OR trip_seconds>=0));

DO $$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname='ck_order_trip_metric_source') THEN
    ALTER TABLE sim.order_request ADD CONSTRAINT ck_order_trip_metric_source CHECK (
      trip_metric_source IS NULL OR trip_metric_source IN ('REAL_TLC_SAMPLE','SYNTHETIC_ESTIMATE'));
  END IF;
END $$;

UPDATE sim.order_request o SET
  trip_miles=t.trip_miles,trip_seconds=t.trip_seconds,base_passenger_fare=t.base_passenger_fare,
  bcf=t.bcf,sales_tax=t.sales_tax,trip_metric_source='REAL_TLC_SAMPLE'
FROM core.trip_sample t WHERE o.linked_trip_id=t.trip_id AND o.trip_metric_source IS NULL;

CREATE TABLE IF NOT EXISTS analytics.strategy_recommendation (
    recommendation_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    simulation_run_id bigint NOT NULL REFERENCES sim.simulation_run(simulation_run_id) ON DELETE CASCADE,
    bucket_at timestamptz NOT NULL,
    pickup_zone_id smallint NOT NULL REFERENCES core.taxi_zone(zone_id),
    strategy_code text NOT NULL CHECK (strategy_code IN ('reposition_supply','dispatch_radius','driver_incentive','cancel_recovery')),
    priority smallint NOT NULL CHECK (priority BETWEEN 1 AND 5),
    demand_trip_count bigint NOT NULL CHECK (demand_trip_count>=0),
    supply_driver_count bigint NOT NULL CHECK (supply_driver_count>=0),
    avg_wait_seconds numeric(12,2),
    cancellation_rate numeric(7,6) CHECK (cancellation_rate IS NULL OR cancellation_rate BETWEEN 0 AND 1),
    expected_wait_reduction_pct numeric(7,4) NOT NULL CHECK (expected_wait_reduction_pct BETWEEN 0 AND 1),
    expected_completion_uplift_pct numeric(7,4) NOT NULL CHECK (expected_completion_uplift_pct BETWEEN 0 AND 1),
    expected_extra_empty_minutes numeric(12,2) NOT NULL CHECK (expected_extra_empty_minutes>=0),
    rationale text NOT NULL,
    assumptions jsonb NOT NULL DEFAULT '{}'::jsonb,
    source_label text NOT NULL DEFAULT 'SCENARIO_INJECTED' CHECK (source_label='SCENARIO_INJECTED'),
    computed_at timestamptz NOT NULL DEFAULT now(),
    UNIQUE(simulation_run_id,bucket_at,pickup_zone_id,strategy_code)
);

CREATE TABLE IF NOT EXISTS analytics.strategy_evaluation (
    evaluation_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    simulation_run_id bigint NOT NULL REFERENCES sim.simulation_run(simulation_run_id) ON DELETE CASCADE,
    pickup_zone_id smallint REFERENCES core.taxi_zone(zone_id),
    strategy_code text NOT NULL,
    metric_code text NOT NULL,
    baseline_value numeric(20,6) NOT NULL,
    projected_value numeric(20,6) NOT NULL,
    delta_value numeric(20,6) NOT NULL,
    metric_unit text NOT NULL,
    sample_size bigint NOT NULL CHECK (sample_size>=0),
    confidence_note text NOT NULL,
    source_label text NOT NULL DEFAULT 'SCENARIO_INJECTED' CHECK (source_label='SCENARIO_INJECTED'),
    computed_at timestamptz NOT NULL DEFAULT now(),
    UNIQUE(simulation_run_id,pickup_zone_id,strategy_code,metric_code)
);

CREATE INDEX IF NOT EXISTS ix_strategy_rec_time_priority ON analytics.strategy_recommendation(bucket_at,priority DESC);
CREATE INDEX IF NOT EXISTS ix_strategy_rec_zone ON analytics.strategy_recommendation(pickup_zone_id,strategy_code);
CREATE INDEX IF NOT EXISTS ix_strategy_eval_run ON analytics.strategy_evaluation(simulation_run_id,strategy_code);

CREATE OR REPLACE VIEW sim.v_order_trip_detail AS
SELECT o.order_id,o.simulation_run_id,o.order_code,o.passenger_id,o.platform_id,p.platform_name,
       o.linked_trip_id,o.requested_at,o.pickup_zone_id,pu.zone_name pickup_zone,
       o.dropoff_zone_id,dz.zone_name dropoff_zone,o.status,o.cancel_reason,
       o.trip_miles,o.trip_seconds,o.base_passenger_fare,o.bcf,o.sales_tax,o.trip_metric_source,
       min(e.event_at) FILTER (WHERE e.event_type='accepted') accepted_at,
       min(e.event_at) FILTER (WHERE e.event_type='picked_up') picked_up_at,
       min(e.event_at) FILTER (WHERE e.event_type='completed') completed_at,
       min(e.event_at) FILTER (WHERE e.event_type='cancelled') cancelled_at,
       max(d.driver_code) driver_code,o.source_label
FROM sim.order_request o
JOIN core.platform p USING(platform_id)
JOIN core.taxi_zone pu ON pu.zone_id=o.pickup_zone_id
JOIN core.taxi_zone dz ON dz.zone_id=o.dropoff_zone_id
LEFT JOIN sim.assignment_event e ON e.order_id=o.order_id
LEFT JOIN sim.driver d ON d.driver_id=e.driver_id
GROUP BY o.order_id,p.platform_name,pu.zone_name,dz.zone_name;

