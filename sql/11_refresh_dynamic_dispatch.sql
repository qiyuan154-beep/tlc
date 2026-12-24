-- Rebuild dynamic dispatch projections from the latest completed simulation run.
TRUNCATE sim.incident_strategy,sim.dynamic_incident,sim.project_clock,
         sim.dispatch_match,sim.driver_offer,sim.passenger_request,
         sim.passenger_account,sim.driver_account RESTART IDENTITY;

UPDATE sim.passenger SET
  display_name='乘客-'||passenger_code,
  phone_masked='***-***-'||lpad((passenger_id%10000)::text,4,'0'),
  email_alias=lower(passenger_code)||'@passenger.example.invalid',
  contact_preference=(ARRAY['app','sms','voice'])[1+(passenger_id%3)::int],
  accessibility_note=CASE WHEN passenger_id%29=0 THEN '需要无障碍车辆' WHEN passenger_id%17=0 THEN '偏好文字联系' ELSE '无' END;

UPDATE sim.driver SET
  display_name='司机-'||driver_code,
  phone_masked='***-***-'||lpad((driver_id%10000)::text,4,'0'),
  email_alias=lower(driver_code)||'@driver.example.invalid',
  service_years=1+(driver_id%12)::smallint,
  rating=round((4.55+(driver_id%45)/100.0)::numeric,2),
  vehicle_plate_masked='NY-***-'||lpad((driver_id%1000)::text,3,'0'),
  service_language=(ARRAY['英语','英语/西班牙语','英语/中文','英语/法语'])[1+(driver_id%4)::int];

INSERT INTO sim.passenger_account(passenger_id,login_name,phone_masked,email_alias)
SELECT passenger_id,'p_'||simulation_run_id||'_'||lower(passenger_code),phone_masked,email_alias FROM sim.passenger;

INSERT INTO sim.driver_account(driver_id,login_name,phone_masked,email_alias)
SELECT driver_id,'d_'||simulation_run_id||'_'||lower(driver_code),phone_masked,email_alias FROM sim.driver;

WITH latest AS (SELECT max(simulation_run_id) run_id FROM sim.simulation_run WHERE status='completed'),
events AS (
  SELECT o.order_id,min(e.event_at) FILTER(WHERE e.event_type='picked_up') picked_up_at,
         min(e.event_at) FILTER(WHERE e.event_type='completed') completed_at,
         min(e.event_at) FILTER(WHERE e.event_type='cancelled') cancelled_at
  FROM sim.order_request o LEFT JOIN sim.assignment_event e USING(order_id)
  WHERE o.simulation_run_id=(SELECT run_id FROM latest) GROUP BY o.order_id
)
INSERT INTO sim.passenger_request(simulation_run_id,order_id,passenger_id,request_at,desired_pickup_at,
  pickup_zone_id,dropoff_zone_id,party_size,service_class,max_wait_seconds,status,cancelled_at,cancel_reason,completed_at)
SELECT o.simulation_run_id,o.order_id,o.passenger_id,o.requested_at,coalesce(e.picked_up_at,o.requested_at+interval '8 minutes'),
       o.pickup_zone_id,o.dropoff_zone_id,1+(o.order_id%4)::smallint,
       CASE WHEN d.vehicle_class IS NOT NULL THEN d.vehicle_class ELSE 'standard' END,
       300+(o.order_id%6)::integer*120,o.status,e.cancelled_at,o.cancel_reason,e.completed_at
FROM sim.order_request o JOIN latest l ON l.run_id=o.simulation_run_id LEFT JOIN events e USING(order_id)
LEFT JOIN LATERAL (SELECT d.vehicle_class FROM sim.assignment_event ae JOIN sim.driver d USING(driver_id)
  WHERE ae.order_id=o.order_id ORDER BY ae.event_at LIMIT 1) d ON true;

WITH latest AS (SELECT max(simulation_run_id) run_id FROM sim.simulation_run WHERE status='completed'),
event_flow AS (
  SELECT o.order_id,o.simulation_run_id,min(e.driver_id) FILTER(WHERE e.driver_id IS NOT NULL) driver_id,
         min(e.event_at) FILTER(WHERE e.event_type='offered') offered_at,
         min(e.event_at) FILTER(WHERE e.event_type='accepted') accepted_at,
         min(e.event_at) FILTER(WHERE e.event_type='rejected') rejected_at,
         min(e.event_at) FILTER(WHERE e.event_type='picked_up') pickup_at
  FROM sim.order_request o JOIN sim.assignment_event e USING(order_id)
  WHERE o.simulation_run_id=(SELECT run_id FROM latest)
  GROUP BY o.order_id,o.simulation_run_id
), prepared AS (
  SELECT f.*,pr.passenger_request_id,
         coalesce(prev.previous_end,f.offered_at) predicted_available_at,
         greatest(f.offered_at,coalesce(prev.previous_end-interval '5 minutes',f.offered_at)) effective_offered_at
  FROM event_flow f JOIN sim.passenger_request pr USING(order_id)
  LEFT JOIN LATERAL (
    SELECT max(e2.event_at) previous_end FROM sim.assignment_event e2
    WHERE e2.driver_id=f.driver_id AND e2.event_type IN ('completed','cancelled') AND e2.event_at<f.offered_at
  ) prev ON true
  WHERE f.driver_id IS NOT NULL AND f.offered_at IS NOT NULL
)
INSERT INTO sim.driver_offer(simulation_run_id,passenger_request_id,driver_id,offered_at,predicted_available_at,
  expected_pickup_at,availability_rule,availability_lead_minutes,response_status,responded_at,response_seconds,score,score_detail)
SELECT simulation_run_id,passenger_request_id,driver_id,effective_offered_at,predicted_available_at,pickup_at,
       CASE WHEN predicted_available_at<=effective_offered_at THEN 'idle' ELSE 'finishing_5m' END,
       CASE WHEN predicted_available_at<=effective_offered_at THEN 0 ELSE 5 END,
       CASE WHEN accepted_at IS NOT NULL THEN 'accepted' WHEN rejected_at IS NOT NULL THEN 'rejected' ELSE 'expired' END,
       CASE WHEN accepted_at IS NOT NULL THEN greatest(accepted_at,effective_offered_at)
            WHEN rejected_at IS NOT NULL THEN greatest(rejected_at,effective_offered_at) END,
       CASE WHEN coalesce(accepted_at,rejected_at) IS NULL THEN NULL
            ELSE greatest(0,extract(epoch FROM (greatest(coalesce(accepted_at,rejected_at),effective_offered_at)-effective_offered_at))::integer) END,
       round((100-greatest(0,extract(epoch FROM (predicted_available_at-effective_offered_at)))/60*4)::numeric,2),
       jsonb_build_object('availability_minutes',round((extract(epoch FROM (predicted_available_at-effective_offered_at))/60)::numeric,1),'rule','idle-or-finishing-within-5m')
FROM prepared;

WITH event_flow AS (
  SELECT o.order_id,min(e.event_at) FILTER(WHERE e.event_type='picked_up') pickup_at,
         min(e.event_at) FILTER(WHERE e.event_type='completed') completed_at,
         min(e.event_at) FILTER(WHERE e.event_type='cancelled') cancelled_at
  FROM sim.order_request o LEFT JOIN sim.assignment_event e USING(order_id) GROUP BY o.order_id
), base AS (
  SELECT offer.driver_offer_id,offer.simulation_run_id,offer.passenger_request_id,offer.driver_id,pr.order_id,
         offer.responded_at matched_at,ef.pickup_at,ef.completed_at,ef.cancelled_at,o.status,o.cancel_reason,o.trip_seconds,
         avg(o.trip_seconds) FILTER(WHERE o.status='completed') OVER(PARTITION BY pr.pickup_zone_id ORDER BY pr.request_at ROWS BETWEEN 20 PRECEDING AND 1 PRECEDING) rolling_seconds
  FROM sim.driver_offer offer JOIN sim.passenger_request pr USING(passenger_request_id)
  JOIN sim.order_request o USING(order_id) JOIN event_flow ef USING(order_id)
  WHERE offer.response_status='accepted'
)
INSERT INTO sim.dispatch_match(simulation_run_id,passenger_request_id,driver_offer_id,order_id,driver_id,matched_at,
  trip_start_at,expected_end_at,actual_end_at,match_status,cancelled_at,cancel_reason,eta_method,eta_confidence)
SELECT simulation_run_id,passenger_request_id,driver_offer_id,order_id,driver_id,matched_at,pickup_at,
       CASE WHEN pickup_at IS NULL THEN NULL ELSE pickup_at+make_interval(secs=>greatest(60,round(coalesce(rolling_seconds,trip_seconds,600))::integer)) END,
       coalesce(completed_at,cancelled_at),CASE WHEN status='completed' THEN 'completed' ELSE 'cancelled' END,
       cancelled_at,cancel_reason,'rolling_previous_20_zone_trips',CASE WHEN rolling_seconds IS NULL THEN 0.55 ELSE 0.78 END
FROM base;

INSERT INTO sim.project_clock(clock_id,simulation_run_id,anchor_simulated_at,clock_state,speed_multiplier,updated_by)
SELECT 1,simulation_run_id,window_start,'paused',120,'dynamic-refresh'
FROM sim.simulation_run WHERE status='completed' ORDER BY completed_at DESC LIMIT 1;

WITH latest AS (SELECT simulation_run_id FROM sim.project_clock WHERE clock_id=1),
sd AS (
  SELECT s.*,z.zone_name,
         row_number() OVER(ORDER BY s.demand_trip_count DESC,s.bucket_at) demand_rank,
         row_number() OVER(ORDER BY s.supply_demand_gap DESC,s.bucket_at) shortage_rank,
         row_number() OVER(ORDER BY s.supply_demand_gap ASC,s.bucket_at) oversupply_rank,
         row_number() OVER(ORDER BY s.avg_wait_seconds DESC NULLS LAST,s.bucket_at) wait_rank,
         row_number() OVER(PARTITION BY (extract(hour FROM s.bucket_at) BETWEEN 17 AND 23) ORDER BY s.demand_trip_count DESC,s.bucket_at) event_rank,
         row_number() OVER(PARTITION BY (z.zone_name ILIKE '%airport%' OR z.zone_name ILIKE '%JFK%' OR z.zone_name ILIKE '%LaGuardia%') ORDER BY s.demand_trip_count DESC,s.bucket_at) airport_rank
  FROM analytics.zone_hourly_supply_demand s JOIN latest l USING(simulation_run_id) JOIN core.taxi_zone z ON z.zone_id=s.pickup_zone_id
), candidates AS (
  SELECT 'demand_surge' incident_type,demand_rank rn,* FROM sd WHERE demand_rank<=3
  UNION ALL SELECT 'supply_shortage',shortage_rank,* FROM sd WHERE shortage_rank<=3
  UNION ALL SELECT 'oversupply',oversupply_rank,* FROM sd WHERE oversupply_rank<=3
  UNION ALL SELECT 'weather_delay',wait_rank,* FROM sd WHERE wait_rank<=3
  UNION ALL SELECT 'event_release',event_rank,* FROM sd WHERE event_rank<=3 AND extract(hour FROM bucket_at) BETWEEN 17 AND 23
  UNION ALL SELECT 'airport_queue',airport_rank,* FROM sd WHERE airport_rank<=3 AND (zone_name ILIKE '%airport%' OR zone_name ILIKE '%JFK%' OR zone_name ILIKE '%LaGuardia%')
), numbered AS (
  SELECT *,row_number() OVER(PARTITION BY incident_type ORDER BY rn,bucket_at,pickup_zone_id) type_seq FROM candidates
)
INSERT INTO sim.dynamic_incident(simulation_run_id,incident_code,incident_type,starts_at,ends_at,zone_id,severity,
  demand_multiplier,supply_multiplier,travel_time_multiplier,title,description,detection_rule)
SELECT simulation_run_id,incident_type||'-'||lpad(type_seq::text,2,'0')||'-z'||pickup_zone_id,incident_type,
       bucket_at,bucket_at+CASE WHEN incident_type IN ('weather_delay','airport_queue') THEN interval '3 hours' ELSE interval '2 hours' END,
       pickup_zone_id,CASE WHEN type_seq=1 THEN 'critical' WHEN type_seq=2 THEN 'warning' ELSE 'info' END,
       CASE incident_type WHEN 'demand_surge' THEN 1.80 WHEN 'event_release' THEN 2.15 WHEN 'airport_queue' THEN 1.45 ELSE 1 END,
       CASE incident_type WHEN 'supply_shortage' THEN 0.55 WHEN 'oversupply' THEN 1.45 WHEN 'weather_delay' THEN 0.82 ELSE 1 END,
       CASE incident_type WHEN 'weather_delay' THEN 1.65 WHEN 'airport_queue' THEN 1.35 ELSE 1 END,
       CASE incident_type WHEN 'demand_surge' THEN '区域需求异常增长' WHEN 'supply_shortage' THEN '可用运力短缺'
         WHEN 'oversupply' THEN '司机供给明显过剩' WHEN 'weather_delay' THEN '天气导致行程延迟'
         WHEN 'event_release' THEN '大型活动集中散场' ELSE '机场排队与接驾拥堵' END,
       format('%s 在 %s 预埋的动态事件；基础需求=%s、基础供给=%s、平均等待=%s秒。',zone_name,bucket_at,demand_trip_count,supply_driver_count,round(avg_wait_seconds,0)),
       jsonb_build_object('base_demand',demand_trip_count,'base_supply',supply_driver_count,'gap',supply_demand_gap,'avg_wait_seconds',avg_wait_seconds,'preseeded',true)
FROM numbered;

INSERT INTO sim.incident_strategy(incident_id,strategy_code,strategy_title,priority,action_steps,trigger_metric,trigger_threshold,
  expected_wait_change_pct,expected_completion_change_pct,estimated_driver_minutes,monitoring_metric,rollback_condition,confidence)
SELECT i.incident_id,i.incident_type||'_primary',
       CASE i.incident_type WHEN 'demand_surge' THEN '分批调入邻区空闲司机' WHEN 'supply_shortage' THEN '扩大邻区候选池并设置等待上限'
         WHEN 'oversupply' THEN '向相邻缺口区柔性疏导' WHEN 'weather_delay' THEN '下调并单量并延长 ETA'
         WHEN 'event_release' THEN '建立活动出口分区排队' ELSE '机场蓄车池分层放行' END,
       CASE i.severity WHEN 'critical' THEN 5 WHEN 'warning' THEN 4 ELSE 3 END,
       CASE i.incident_type
         WHEN 'demand_surge' THEN '["先调度 10% 邻区空闲司机","5 分钟后复核等待中请求","缺口仍大于 20 时再追加 5%"]'::jsonb
         WHEN 'supply_shortage' THEN '["候选半径扩大一个相邻区域","仅向预计 5 分钟内结束司机预派单","保护高评分与无障碍订单"]'::jsonb
         WHEN 'oversupply' THEN '["识别 15 分钟内无单司机","分批引导到相邻需求缺口区","保留 25% 本区安全余量"]'::jsonb
         WHEN 'weather_delay' THEN '["ETA 乘以实时路况系数","降低单司机并发预派单数量","向乘客主动推送延迟说明"]'::jsonb
         WHEN 'event_release' THEN '["按出口拆分上车点","设置步行缓冲区","每 5 分钟调整司机入口"]'::jsonb
         ELSE '["按航站楼拆分蓄车池","优先放行等待最久司机","监控进场道路速度"]'::jsonb END,
       CASE WHEN i.incident_type='oversupply' THEN 'available_driver_surplus' ELSE 'waiting_request_gap' END,
       CASE i.severity WHEN 'critical' THEN 20 WHEN 'warning' THEN 12 ELSE 8 END,
       CASE i.incident_type WHEN 'oversupply' THEN -0.03 ELSE -0.16 END,
       CASE i.incident_type WHEN 'oversupply' THEN 0.01 ELSE 0.055 END,
       CASE i.severity WHEN 'critical' THEN 900 WHEN 'warning' THEN 600 ELSE 360 END,
       'p90_wait_seconds','连续两个 5 分钟窗口改善不足 3% 或邻区等待上升超过 12% 时回滚',
       CASE i.severity WHEN 'critical' THEN 0.82 WHEN 'warning' THEN 0.76 ELSE 0.68 END
FROM sim.dynamic_incident i;

INSERT INTO sim.incident_strategy(incident_id,strategy_code,strategy_title,priority,action_steps,trigger_metric,trigger_threshold,
  expected_wait_change_pct,expected_completion_change_pct,estimated_driver_minutes,monitoring_metric,rollback_condition,confidence)
SELECT i.incident_id,i.incident_type||'_guardrail','小流量试运行与保护阈值',greatest(2,s.priority-1),
       '["先覆盖 20% 请求作为对照组","每 5 分钟比较等待与取消","达到保护阈值立即停止扩围"]'::jsonb,
       'cancel_rate_delta',0.03,-0.06,0.018,180,'cancel_rate_and_neighbor_wait',
       '取消率上升 3 个百分点、邻区等待上升 10% 或司机空驶增加 15% 时立即回滚',0.88
FROM sim.dynamic_incident i JOIN sim.incident_strategy s ON s.incident_id=i.incident_id AND s.strategy_code=i.incident_type||'_primary';

