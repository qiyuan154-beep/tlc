\set ON_ERROR_STOP on

CREATE OR REPLACE VIEW analytics.v_overview_daily AS
SELECT
    date_trunc('day', h.bucket_at)::date AS service_date,
    p.platform_code,
    sum(h.trip_count) AS trip_count,
    CASE WHEN sum(h.trip_count) > 0 THEN sum(h.avg_wait_seconds * h.trip_count) / sum(h.trip_count) END AS avg_wait_seconds,
    CASE WHEN sum(h.trip_count) > 0 THEN sum(h.avg_driver_pay * h.trip_count) / sum(h.trip_count) END AS avg_driver_pay,
    sum(h.total_driver_pay) AS total_driver_pay,
    'REAL_TLC_DERIVED'::text AS source_label
FROM core.hourly_zone_metric h
JOIN core.platform p USING(platform_id)
GROUP BY 1, 2;

CREATE OR REPLACE VIEW analytics.v_sim_service_funnel AS
SELECT
    simulation_run_id,
    count(*) AS requested,
    count(*) FILTER (WHERE status <> 'unassigned') AS assigned,
    count(*) FILTER (WHERE status = 'completed') AS completed,
    count(*) FILTER (WHERE status = 'cancelled') AS cancelled,
    round(count(*) FILTER (WHERE status='cancelled')::numeric / NULLIF(count(*),0), 4) AS cancel_rate,
    'SYNTHETIC'::text AS source_label
FROM sim.order_request
GROUP BY simulation_run_id;

CREATE OR REPLACE VIEW analytics.v_driver_timeline AS
SELECT d.simulation_run_id, d.driver_code, d.platform_id, e.event_at, e.event_type,
       e.zone_id, o.order_code, o.status, e.metadata, 'SYNTHETIC'::text AS source_label
FROM sim.assignment_event e
JOIN sim.driver d ON d.driver_id=e.driver_id
JOIN sim.order_request o ON o.order_id=e.order_id;

