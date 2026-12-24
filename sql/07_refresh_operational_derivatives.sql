\set ON_ERROR_STOP on

TRUNCATE sim.driver_performance, sim.cancellation_detail,
         analytics.zone_hourly_supply_demand, analytics.surge_event RESTART IDENTITY;

WITH per_order AS (
  SELECT d.simulation_run_id,d.driver_id,o.order_id,o.status,t.driver_pay,
         min(e.event_at) FILTER (WHERE e.event_type='accepted') accepted_at,
         min(e.event_at) FILTER (WHERE e.event_type='arrived') arrived_at
  FROM sim.driver d
  JOIN sim.assignment_event e ON e.driver_id=d.driver_id
  JOIN sim.order_request o ON o.order_id=e.order_id
  LEFT JOIN core.trip_sample t ON t.trip_id=o.linked_trip_id
  GROUP BY d.simulation_run_id,d.driver_id,o.order_id,o.status,t.driver_pay
), complaints AS (
  SELECT po.driver_id,count(c.complaint_id) complaint_count,avg(c.severity) avg_severity
  FROM per_order po LEFT JOIN sim.complaint c ON c.order_id=po.order_id GROUP BY po.driver_id
)
INSERT INTO sim.driver_performance(
  simulation_run_id,driver_id,total_orders,completed_count,cancelled_count,completion_rate,
  avg_arrival_minutes,total_earnings,avg_earnings_per_trip,complaint_count,avg_complaint_severity,performance_profile)
SELECT d.simulation_run_id,d.driver_id,count(po.order_id),
       count(*) FILTER (WHERE po.status='completed'),count(*) FILTER (WHERE po.status='cancelled'),
       coalesce(count(*) FILTER (WHERE po.status='completed')::numeric/nullif(count(po.order_id),0),0),
       avg(extract(epoch FROM (po.arrived_at-po.accepted_at))/60.0) FILTER (WHERE po.arrived_at>=po.accepted_at),
       coalesce(sum(po.driver_pay),0),avg(po.driver_pay) FILTER (WHERE po.status='completed'),
       coalesce(c.complaint_count,0),c.avg_severity,
       jsonb_build_object('vehicle_class',d.vehicle_class,'platform_id',d.platform_id,'home_zone_id',d.home_zone_id)
FROM sim.driver d
LEFT JOIN per_order po ON po.driver_id=d.driver_id
LEFT JOIN complaints c ON c.driver_id=d.driver_id
GROUP BY d.simulation_run_id,d.driver_id,d.vehicle_class,d.platform_id,d.home_zone_id,c.complaint_count,c.avg_severity;

WITH cancel_event AS (
  SELECT o.*,
         min(e.event_at) FILTER (WHERE e.event_type='cancelled') cancelled_at,
         bool_or(e.event_type='accepted') accepted,
         bool_or(e.event_type='arrived') arrived
  FROM sim.order_request o LEFT JOIN sim.assignment_event e ON e.order_id=o.order_id
  WHERE o.status='cancelled'
  GROUP BY o.order_id
)
INSERT INTO sim.cancellation_detail(order_id,simulation_run_id,passenger_id,cancel_stage,cancel_reason,
  time_to_cancel_seconds,pickup_zone_id,platform_id,requested_at,cancelled_at,context)
SELECT order_id,simulation_run_id,passenger_id,
       CASE WHEN arrived THEN 'after_arrive' WHEN accepted THEN 'after_accept' ELSE 'before_dispatch' END,
       cancel_reason,
       greatest(0,extract(epoch FROM (coalesce(cancelled_at,requested_at)-requested_at))::integer),
       pickup_zone_id,platform_id,requested_at,coalesce(cancelled_at,requested_at),
       jsonb_build_object('cancel_time_inferred',cancelled_at IS NULL)
FROM cancel_event;

WITH demand AS (
  SELECT r.simulation_run_id,h.bucket_at,h.pickup_zone_id,sum(h.trip_count) demand_trip_count,
         sum(h.avg_wait_seconds*h.trip_count)/nullif(sum(h.trip_count) FILTER (WHERE h.avg_wait_seconds IS NOT NULL),0) avg_wait_seconds
  FROM sim.simulation_run r
  JOIN core.hourly_zone_metric h ON h.bucket_at>=date_trunc('hour',r.window_start) AND h.bucket_at<r.window_end
  GROUP BY r.simulation_run_id,h.bucket_at,h.pickup_zone_id
), supply_changes AS (
  -- Each generated driver has one shift. Count its start and end once instead of
  -- expanding a two-year shift into thousands of hourly rows.
  SELECT d.simulation_run_id,s.start_zone_id pickup_zone_id,
         date_trunc('hour',s.online_at) bucket_at,1::bigint delta
  FROM sim.driver_shift s JOIN sim.driver d USING(driver_id)
  WHERE s.start_zone_id IS NOT NULL
  UNION ALL
  SELECT d.simulation_run_id,s.start_zone_id,
         date_trunc('hour',s.offline_at-interval '1 microsecond')+interval '1 hour',-1::bigint
  FROM sim.driver_shift s JOIN sim.driver d USING(driver_id)
  WHERE s.start_zone_id IS NOT NULL
), supply_timeline AS (
  SELECT simulation_run_id,pickup_zone_id,bucket_at,
         sum(delta) delta,bool_or(is_demand) is_demand
  FROM (
    SELECT simulation_run_id,pickup_zone_id,bucket_at,0::bigint delta,true is_demand FROM demand
    UNION ALL
    SELECT simulation_run_id,pickup_zone_id,bucket_at,delta,false FROM supply_changes
  ) points
  GROUP BY simulation_run_id,pickup_zone_id,bucket_at
), supply AS (
  SELECT simulation_run_id,pickup_zone_id,bucket_at,
         sum(delta) OVER (PARTITION BY simulation_run_id,pickup_zone_id
                          ORDER BY bucket_at ROWS UNBOUNDED PRECEDING) supply_driver_count,
         is_demand
  FROM supply_timeline
)
INSERT INTO analytics.zone_hourly_supply_demand(simulation_run_id,bucket_at,pickup_zone_id,demand_trip_count,
  avg_wait_seconds,supply_driver_count,supply_demand_gap,imbalance_index,suggested_surge_multiplier,context)
SELECT d.simulation_run_id,d.bucket_at,d.pickup_zone_id,d.demand_trip_count,d.avg_wait_seconds,
       coalesce(s.supply_driver_count,0),d.demand_trip_count-coalesce(s.supply_driver_count,0),
       greatest(-1,least(1,(d.demand_trip_count-coalesce(s.supply_driver_count,0))::numeric/nullif(d.demand_trip_count,0))),
       least(3,1+greatest(0,d.demand_trip_count-coalesce(s.supply_driver_count,0))::numeric/nullif(d.demand_trip_count,0)),
       jsonb_build_object('supply_location_assumption','driver shift start zone')
FROM demand d LEFT JOIN supply s ON s.simulation_run_id=d.simulation_run_id
  AND s.bucket_at=d.bucket_at AND s.pickup_zone_id=d.pickup_zone_id AND s.is_demand;

WITH observations AS (
  SELECT bucket_at,pickup_zone_id,platform_id,sum(trip_count) trip_count
  FROM core.hourly_zone_metric GROUP BY 1,2,3
), scored AS (
  SELECT *,avg(trip_count) OVER cohort baseline,stddev_pop(trip_count) OVER cohort deviation
  FROM observations
  WINDOW cohort AS (PARTITION BY pickup_zone_id,platform_id,extract(isodow FROM bucket_at),extract(hour FROM bucket_at))
)
INSERT INTO analytics.surge_event(bucket_at,pickup_zone_id,platform_id,observed_trip_count,baseline_trip_count,
  z_score,surge_multiplier,severity,explanation)
SELECT bucket_at,pickup_zone_id,platform_id,trip_count,baseline,(trip_count-baseline)/deviation,
       least(3,1+greatest(0,(trip_count-baseline)/deviation-2)*0.5),
       CASE WHEN (trip_count-baseline)/deviation>=4 THEN 'critical' ELSE 'warning' END,
       format('该区域该星期与小时基线 %s 单，当前 %s 单，z-score=%s',round(baseline,1),trip_count,round(((trip_count-baseline)/deviation)::numeric,2))
FROM scored WHERE deviation>0 AND (trip_count-baseline)/deviation>=2;

