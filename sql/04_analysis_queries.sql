-- 可直接用于课程 SQL 展示的代表性查询；API 使用参数化版本，禁止拼接用户输入。

-- Q1 城市日级真实运营趋势（全量衍生聚合口径）
SELECT * FROM analytics.v_overview_daily ORDER BY service_date, platform_code;

-- Q2 区域需求、等待时间及全市排名
WITH zone_day AS (
  SELECT date_trunc('day', bucket_at)::date service_date, pickup_zone_id,
         sum(trip_count) trips,
         sum(avg_wait_seconds * trip_count) / nullif(sum(trip_count),0) avg_wait_seconds
  FROM core.hourly_zone_metric GROUP BY 1,2
)
SELECT z.service_date, t.borough, t.zone_name, z.trips, round(z.avg_wait_seconds,1) avg_wait_seconds,
       dense_rank() OVER (PARTITION BY z.service_date ORDER BY z.trips DESC) demand_rank
FROM zone_day z JOIN core.taxi_zone t ON t.zone_id=z.pickup_zone_id;

-- Q3 某区域 Top OD（区域连线，不是 GPS 轨迹）
SELECT pu.zone_name origin, dest.zone_name destination, sum(o.trip_count) trips,
       round(avg(o.avg_trip_seconds)/60,1) avg_minutes
FROM core.od_metric o
JOIN core.taxi_zone pu ON pu.zone_id=o.pickup_zone_id
JOIN core.taxi_zone dest ON dest.zone_id=o.dropoff_zone_id
WHERE o.pickup_zone_id = 161
GROUP BY pu.zone_name, dest.zone_name ORDER BY trips DESC LIMIT 20;

-- Q4 合成司机连续运营：窗口函数计算相邻事件间隔
SELECT driver_code, event_at, event_type, order_code,
       extract(epoch FROM event_at-lag(event_at) OVER (PARTITION BY driver_code ORDER BY event_at))/60 AS minutes_since_previous
FROM analytics.v_driver_timeline ORDER BY driver_code, event_at;

-- Q5 合成服务漏斗，绝不混入真实完成行程口径
SELECT * FROM analytics.v_sim_service_funnel;

-- Q6 场景实验相对基线变化
SELECT scenario_code, metric_code,
       max(metric_value) FILTER (WHERE strategy_code='baseline') baseline,
       max(metric_value) FILTER (WHERE strategy_code='optimized') optimized,
       max(metric_value) FILTER (WHERE strategy_code='optimized') - max(metric_value) FILTER (WHERE strategy_code='baseline') delta
FROM sim.strategy_result GROUP BY scenario_code, metric_code;

