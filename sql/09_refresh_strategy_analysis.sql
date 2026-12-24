\set ON_ERROR_STOP on

TRUNCATE analytics.strategy_recommendation,analytics.strategy_evaluation RESTART IDENTITY;

WITH cancellation AS (
  SELECT simulation_run_id,pickup_zone_id,
         count(*)::numeric/nullif((SELECT count(*) FROM sim.order_request o
           WHERE o.simulation_run_id=c.simulation_run_id AND o.pickup_zone_id=c.pickup_zone_id),0) cancellation_rate
  FROM sim.cancellation_detail c GROUP BY simulation_run_id,pickup_zone_id
), candidates AS (
  SELECT s.*,coalesce(c.cancellation_rate,0) cancellation_rate,
         CASE
           WHEN coalesce(c.cancellation_rate,0)>=0.02 THEN 'cancel_recovery'
           WHEN s.imbalance_index>=0.70 THEN 'reposition_supply'
           WHEN s.avg_wait_seconds>=900 THEN 'driver_incentive'
           ELSE 'dispatch_radius' END strategy_code
  FROM analytics.zone_hourly_supply_demand s
  LEFT JOIN cancellation c USING(simulation_run_id,pickup_zone_id)
  WHERE s.imbalance_index>=0.25 OR s.avg_wait_seconds>=600 OR coalesce(c.cancellation_rate,0)>=0.01
)
INSERT INTO analytics.strategy_recommendation(
  simulation_run_id,bucket_at,pickup_zone_id,strategy_code,priority,demand_trip_count,supply_driver_count,
  avg_wait_seconds,cancellation_rate,expected_wait_reduction_pct,expected_completion_uplift_pct,
  expected_extra_empty_minutes,rationale,assumptions)
SELECT simulation_run_id,bucket_at,pickup_zone_id,strategy_code,
       least(5,greatest(1,ceil(coalesce(imbalance_index,0)*4+coalesce(avg_wait_seconds,0)/900)::int)),
       demand_trip_count,supply_driver_count,avg_wait_seconds,cancellation_rate,
       least(0.35,greatest(0.03,coalesce(imbalance_index,0)*0.22+coalesce(avg_wait_seconds,0)/12000)),
       least(0.18,greatest(0.01,coalesce(imbalance_index,0)*0.10+cancellation_rate*0.6)),
       round(greatest(0,supply_demand_gap)*0.12,2),
       CASE strategy_code
         WHEN 'reposition_supply' THEN '需求显著高于模拟供给，建议从相邻低负荷区域预调度司机。'
         WHEN 'driver_incentive' THEN '等待时间持续偏高，建议对限定时段和区域投放司机激励。'
         WHEN 'cancel_recovery' THEN '该区域取消占比偏高，建议缩短二次派单与乘客确认链路。'
         ELSE '存在中等供需缺口，建议小幅扩大派单半径并监控空驶代价。' END,
       jsonb_build_object('model','rule_based_scenario_v1','not_real_outcome',true,'surge_multiplier',suggested_surge_multiplier)
FROM candidates;

INSERT INTO analytics.strategy_evaluation(
  simulation_run_id,pickup_zone_id,strategy_code,metric_code,baseline_value,projected_value,delta_value,
  metric_unit,sample_size,confidence_note)
SELECT simulation_run_id,pickup_zone_id,strategy_code,'avg_wait_seconds',
       round(avg(avg_wait_seconds),6),round(avg(avg_wait_seconds*(1-expected_wait_reduction_pct)),6),
       round(avg(-avg_wait_seconds*expected_wait_reduction_pct),6),'seconds',count(*),
       '规则情景估计；仅用于方案比较，不代表实际上线效果。'
FROM analytics.strategy_recommendation WHERE avg_wait_seconds IS NOT NULL
GROUP BY simulation_run_id,pickup_zone_id,strategy_code
UNION ALL
SELECT simulation_run_id,pickup_zone_id,strategy_code,'completion_rate_uplift',0,
       round(avg(expected_completion_uplift_pct),6),round(avg(expected_completion_uplift_pct),6),
       'ratio',count(*),'基于供需缺口与取消分布的情景估计。'
FROM analytics.strategy_recommendation
GROUP BY simulation_run_id,pickup_zone_id,strategy_code;

