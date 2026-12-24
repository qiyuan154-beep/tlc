-- Refresh profile/account/incident support, then reset transient runtime queues.
TRUNCATE sim.incident_strategy,sim.dynamic_incident,sim.project_clock,sim.passenger_account,sim.driver_account RESTART IDENTITY;

UPDATE sim.passenger SET display_name='乘客-'||passenger_code,
  phone_masked='***-***-'||lpad((passenger_id%10000)::text,4,'0'),
  email_alias=lower(passenger_code)||'@passenger.example.invalid',
  contact_preference=(ARRAY['app','sms','voice'])[1+(passenger_id%3)::int],
  accessibility_note=CASE WHEN passenger_id%29=0 THEN '需要无障碍车辆' WHEN passenger_id%17=0 THEN '偏好文字联系' ELSE '无' END;
WITH zone_pool AS (
  SELECT array_agg(pickup_zone_id ORDER BY trip_count DESC,pickup_zone_id) zones
  FROM (SELECT pickup_zone_id,count(*) trip_count FROM core.trip_sample GROUP BY pickup_zone_id) q
)
UPDATE sim.driver d SET display_name='司机-'||driver_code,
  phone_masked='***-***-'||lpad((driver_id%10000)::text,4,'0'),email_alias=lower(driver_code)||'@driver.example.invalid',
  service_years=1+(driver_id%12)::smallint,rating=round((4.55+(driver_id%45)/100.0)::numeric,2),
  vehicle_plate_masked='NY-***-'||lpad((driver_id%1000)::text,3,'0'),
  service_language=(ARRAY['英语','英语/西班牙语','英语/中文','英语/法语'])[1+(driver_id%4)::int],
  home_zone_id=zone_pool.zones[1+(driver_id%cardinality(zone_pool.zones))::int]
FROM zone_pool;
INSERT INTO sim.passenger_account(passenger_id,login_name,phone_masked,email_alias)
SELECT passenger_id,'p_'||simulation_run_id||'_'||lower(passenger_code),phone_masked,email_alias FROM sim.passenger;
INSERT INTO sim.driver_account(driver_id,login_name,phone_masked,email_alias)
SELECT driver_id,'d_'||simulation_run_id||'_'||lower(driver_code),phone_masked,email_alias FROM sim.driver;

INSERT INTO sim.project_clock(clock_id,simulation_run_id,anchor_simulated_at,clock_state,speed_multiplier,updated_by)
SELECT 1,simulation_run_id,window_start,'paused',10,'runtime-support-refresh'
FROM sim.simulation_run WHERE status='completed' ORDER BY completed_at DESC LIMIT 1;

WITH latest AS (SELECT simulation_run_id FROM sim.project_clock WHERE clock_id=1),
ranked AS (
  SELECT s.*,z.zone_name,
    row_number() OVER(ORDER BY demand_trip_count DESC,bucket_at) demand_rank,
    row_number() OVER(ORDER BY supply_demand_gap DESC,bucket_at) shortage_rank,
    row_number() OVER(ORDER BY supply_demand_gap ASC,bucket_at) oversupply_rank,
    row_number() OVER(ORDER BY avg_wait_seconds DESC NULLS LAST,bucket_at) wait_rank,
    row_number() OVER(ORDER BY CASE WHEN extract(hour FROM bucket_at) BETWEEN 17 AND 23 THEN demand_trip_count ELSE 0 END DESC,bucket_at) event_rank,
    row_number() OVER(ORDER BY CASE WHEN z.zone_name ILIKE '%airport%' OR z.zone_name ILIKE '%JFK%' OR z.zone_name ILIKE '%LaGuardia%' THEN demand_trip_count ELSE 0 END DESC,bucket_at) airport_rank
  FROM analytics.zone_hourly_supply_demand s JOIN latest l USING(simulation_run_id) JOIN core.taxi_zone z ON z.zone_id=s.pickup_zone_id
), candidates AS (
  SELECT 'demand_surge'::text incident_type,demand_rank rn,ranked.* FROM ranked WHERE demand_rank<=3
  UNION ALL SELECT 'supply_shortage',shortage_rank,ranked.* FROM ranked WHERE shortage_rank<=3
  UNION ALL SELECT 'oversupply',oversupply_rank,ranked.* FROM ranked WHERE oversupply_rank<=3
  UNION ALL SELECT 'weather_delay',wait_rank,ranked.* FROM ranked WHERE wait_rank<=3
  UNION ALL SELECT 'event_release',event_rank,ranked.* FROM ranked WHERE event_rank<=3
  UNION ALL SELECT 'airport_queue',airport_rank,ranked.* FROM ranked WHERE airport_rank<=3
)
INSERT INTO sim.dynamic_incident(simulation_run_id,incident_code,incident_type,starts_at,ends_at,zone_id,severity,
  demand_multiplier,supply_multiplier,travel_time_multiplier,title,description,detection_rule)
SELECT simulation_run_id,incident_type||'-'||rn||'-z'||pickup_zone_id,incident_type,bucket_at,
  bucket_at+CASE WHEN incident_type IN('weather_delay','airport_queue') THEN interval '3 hours' ELSE interval '2 hours' END,
  pickup_zone_id,CASE rn WHEN 1 THEN 'critical' WHEN 2 THEN 'warning' ELSE 'info' END,
  CASE incident_type WHEN 'demand_surge' THEN 1.8 WHEN 'event_release' THEN 2.15 WHEN 'airport_queue' THEN 1.45 ELSE 1 END,
  CASE incident_type WHEN 'supply_shortage' THEN .55 WHEN 'oversupply' THEN 1.45 WHEN 'weather_delay' THEN .82 ELSE 1 END,
  CASE incident_type WHEN 'weather_delay' THEN 1.65 WHEN 'airport_queue' THEN 1.35 ELSE 1 END,
  CASE incident_type WHEN 'demand_surge' THEN '区域需求异常增长' WHEN 'supply_shortage' THEN '可用运力短缺'
    WHEN 'oversupply' THEN '司机供给明显过剩' WHEN 'weather_delay' THEN '天气导致行程延迟'
    WHEN 'event_release' THEN '大型活动集中散场' ELSE '机场排队与接驾拥堵' END,
  format('%s 在 %s 预埋的动态事件；基础需求=%s、供给=%s、平均等待=%s秒。',zone_name,bucket_at,demand_trip_count,supply_driver_count,round(avg_wait_seconds,0)),
  jsonb_build_object('base_demand',demand_trip_count,'base_supply',supply_driver_count,'gap',supply_demand_gap,'avg_wait_seconds',avg_wait_seconds,'preseeded',true)
FROM candidates;

INSERT INTO sim.incident_strategy(incident_id,strategy_code,strategy_title,priority,action_steps,trigger_metric,trigger_threshold,
  expected_wait_change_pct,expected_completion_change_pct,estimated_driver_minutes,monitoring_metric,rollback_condition,confidence)
SELECT incident_id,incident_type||'_primary',
  CASE incident_type WHEN 'demand_surge' THEN '分批调入邻区空闲司机' WHEN 'supply_shortage' THEN '扩大邻区候选池并设置等待上限'
    WHEN 'oversupply' THEN '向相邻缺口区柔性疏导' WHEN 'weather_delay' THEN '下调并单量并延长 ETA'
    WHEN 'event_release' THEN '建立活动出口分区排队' ELSE '机场蓄车池分层放行' END,
  CASE severity WHEN 'critical' THEN 5 WHEN 'warning' THEN 4 ELSE 3 END,
  '["小流量启动","5 分钟复核等待和取消","达到阈值后分批扩围"]'::jsonb,'waiting_supply_gap',
  CASE severity WHEN 'critical' THEN 20 WHEN 'warning' THEN 12 ELSE 8 END,-.16,.055,
  CASE severity WHEN 'critical' THEN 900 WHEN 'warning' THEN 600 ELSE 360 END,'p90_wait_seconds',
  '连续两个窗口改善不足 3%，或邻区等待上升超过 12% 时回滚',CASE severity WHEN 'critical' THEN .82 WHEN 'warning' THEN .76 ELSE .68 END
FROM sim.dynamic_incident;
INSERT INTO sim.incident_strategy(incident_id,strategy_code,strategy_title,priority,action_steps,trigger_metric,trigger_threshold,
  expected_wait_change_pct,expected_completion_change_pct,estimated_driver_minutes,monitoring_metric,rollback_condition,confidence)
SELECT i.incident_id,i.incident_type||'_guardrail','小流量对照与保护阈值',greatest(2,s.priority-1),
  '["保留 20% 对照组","每 5 分钟比较等待与取消","触发保护阈值立即停止"]'::jsonb,'cancel_rate_delta',.03,-.06,.018,180,
  'cancel_rate_and_neighbor_wait','取消率上升 3 个百分点、邻区等待上升 10% 或空驶增加 15% 时回滚',.88
FROM sim.dynamic_incident i JOIN sim.incident_strategy s ON s.incident_id=i.incident_id AND s.strategy_code=i.incident_type||'_primary';

SELECT sim.reset_dispatch_runtime((SELECT window_start FROM sim.simulation_run WHERE simulation_run_id=(SELECT simulation_run_id FROM sim.project_clock WHERE clock_id=1)));

