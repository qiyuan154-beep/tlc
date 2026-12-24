import cors from 'cors'
import express from 'express'
import pinoHttp from 'pino-http'
import { z, ZodError } from 'zod'
import { readFile } from 'node:fs/promises'
import { resolve } from 'node:path'
import { query } from './db.js'
import { parseFilters, where } from './filters.js'
import { readClock, updateClock } from './clock.js'
import { interactive } from './interactive.js'
import {dataExplorer} from './data-explorer.js'
import {liveAnalysis} from './live-analysis.js'
import {liveStrategy} from './live-strategy.js'
import {feedback} from './feedback.js'
import {rag} from './rag.js'
import {analysisCache} from './analysis-cache.js'

export const app = express()
app.disable('x-powered-by')
app.use(cors({ origin: process.env.CORS_ORIGIN?.split(',') || ['http://127.0.0.1:5173'] }))
app.use(express.json({ limit: '100kb' }))
app.use(pinoHttp())
app.use(analysisCache)
app.use('/api/interactive',interactive)
app.use('/api/data',dataExplorer)
app.use('/api/live',liveAnalysis)
app.use('/api/live-strategy',liveStrategy)
app.use('/api/feedback',feedback)
app.use('/api/rag',rag)

const asyncRoute = fn => (req, res, next) => Promise.resolve(fn(req, res, next)).catch(next)
const envelope = (res, data, meta = {}) => res.json({ data, meta: { ...meta, generatedAt: new Date().toISOString() } })

app.get('/api/health', asyncRoute(async (_req, res) => {
  const [row] = await query('SELECT current_database() database, now() server_time')
  envelope(res, { status: 'ok', ...row })
}))

const clockSchema=z.object({
  currentTime:z.string().regex(/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}$/).optional(),
  state:z.enum(['running','paused']).optional(),
  speedMultiplier:z.coerce.number().min(0.1).max(3600).optional()
})

app.get('/api/clock',asyncRoute(async(_req,res)=>{
  envelope(res,await readClock(),{timezone:'America/New_York',scope:'global-project-clock'})
}))

app.post('/api/clock',asyncRoute(async(req,res)=>{
  envelope(res,await updateClock(clockSchema.parse(req.body||{})),{timezone:'America/New_York',scope:'global-project-clock'})
}))

app.get('/api/dynamic/summary',asyncRoute(async(_req,res)=>{
  const [clock,totals,activeIncidents,nextIncident,manual]=await Promise.all([
    readClock(),
    query(`SELECT coalesce(sum(waiting_requests),0)::bigint waiting_requests,
      coalesce(sum(available_drivers),0)::bigint available_drivers,
      coalesce(sum(finishing_drivers),0)::bigint finishing_drivers,
      coalesce(sum(active_trips),0)::bigint active_trips,
      count(*) FILTER(WHERE active_incidents<>'')::integer incident_zones
      FROM sim.v_zone_dynamic_state`),
    query(`SELECT i.incident_id,i.incident_code,i.incident_type,i.title,i.severity,i.starts_at,i.ends_at,
      i.zone_id,z.zone_name,i.description,i.demand_multiplier,i.supply_multiplier,i.travel_time_multiplier
      FROM sim.dynamic_incident i JOIN sim.v_project_clock c USING(simulation_run_id) JOIN core.taxi_zone z ON z.zone_id=i.zone_id
      WHERE c.simulated_at>=i.starts_at AND c.simulated_at<i.ends_at ORDER BY i.severity DESC,i.starts_at`),
    query(`SELECT i.incident_id,i.title,i.severity,i.starts_at,z.zone_name FROM sim.dynamic_incident i
      JOIN sim.v_project_clock c USING(simulation_run_id) JOIN core.taxi_zone z ON z.zone_id=i.zone_id
      WHERE i.starts_at>c.simulated_at ORDER BY i.starts_at LIMIT 1`),
    query(`SELECT
      (SELECT count(*) FROM sim.interactive_request r JOIN sim.dispatch_runtime_state s ON s.runtime_epoch=r.runtime_epoch AND s.simulation_run_id=r.simulation_run_id WHERE s.runtime_id=1 AND r.status='waiting') waiting_requests,
      (SELECT count(*) FROM sim.interactive_driver_state d JOIN sim.dispatch_runtime_state s ON s.runtime_epoch=d.runtime_epoch AND s.simulation_run_id=d.simulation_run_id
        WHERE s.runtime_id=1 AND d.online AND NOT EXISTS(SELECT 1 FROM sim.interactive_match m WHERE m.driver_id=d.driver_id AND m.status IN ('matched','in_trip'))
        AND NOT EXISTS(SELECT 1 FROM sim.dispatch_match m WHERE m.driver_id=d.driver_id)
        AND NOT EXISTS(SELECT 1 FROM sim.v_driver_live_state v WHERE v.driver_id=d.driver_id AND v.available_for_offer)) available_drivers,
      (SELECT count(*) FROM sim.interactive_match m JOIN sim.interactive_request r USING(request_id) JOIN sim.dispatch_runtime_state s ON s.runtime_epoch=r.runtime_epoch AND s.simulation_run_id=r.simulation_run_id WHERE s.runtime_id=1 AND m.status='in_trip') active_trips`)
  ])
  for(const key of ['waiting_requests','available_drivers','active_trips'])totals[0][key]=Number(totals[0][key]||0)+Number(manual[0][key]||0)
  envelope(res,{clock,totals:totals[0],activeIncidents,nextIncident:nextIncident[0]||null},{dataClass:'MIXED_EXPLICIT_LABELS'})
}))

app.get('/api/dynamic/market',asyncRoute(async(req,res)=>{
  const zoneId=req.query.zoneId?z.coerce.number().int().min(1).max(265).parse(req.query.zoneId):null
  const rows=await query(`SELECT * FROM sim.v_zone_dynamic_state WHERE ($1::smallint IS NULL OR zone_id=$1) ORDER BY waiting_requests DESC,available_drivers DESC`,[zoneId])
  envelope(res,rows,{dataClass:'MIXED_DERIVED',notice:'点位为 Taxi Zone 中心点，不是乘客或司机 GPS'})
}))

app.get('/api/dynamic/requests',asyncRoute(async(req,res)=>{
  const zoneId=req.query.zoneId?z.coerce.number().int().min(1).max(265).parse(req.query.zoneId):null
  const limit=Math.min(z.coerce.number().int().min(1).default(300).parse(req.query.limit),1000)
  const status=z.enum(['waiting']).optional().parse(req.query.status||undefined)
  const rows=await query(`SELECT passenger_request_id,order_id,passenger_code,phone_masked,request_at,desired_pickup_at,
      pickup_zone_id,pickup_zone,dropoff_zone_id,dropoff_zone,party_size,service_class,max_wait_seconds,live_status
    FROM sim.v_passenger_request_live
    WHERE ($1::smallint IS NULL OR pickup_zone_id=$1) AND ($2::text IS NULL OR live_status=$2)
    ORDER BY CASE live_status WHEN 'waiting' THEN 0 WHEN 'matched' THEN 1 WHEN 'in_trip' THEN 2 ELSE 3 END,request_at DESC LIMIT $3`,[zoneId,status||null,limit])
  envelope(res,rows,{dataClass:'SYNTHETIC',piiNotice:'联系方式为不可联系的合成脱敏数据'})
}))

app.get('/api/dynamic/drivers',asyncRoute(async(req,res)=>{
  const zoneId=req.query.zoneId?z.coerce.number().int().min(1).max(265).parse(req.query.zoneId):null
  const rows=await query(`SELECT d.*,z.zone_name FROM sim.v_driver_live_state d LEFT JOIN core.taxi_zone z ON z.zone_id=d.current_zone_id
    WHERE ($1::smallint IS NULL OR current_zone_id=$1) AND ($2::boolean IS FALSE OR available_for_offer)
    ORDER BY availability_status,expected_end_at NULLS FIRST LIMIT 1000`,[zoneId,req.query.available!=='false'])
  envelope(res,rows,{dataClass:'SYNTHETIC',availabilityRule:'活跃待命司机或预计 5 分钟内结束才进入候选池；其余在线司机标为 standby'})
}))

app.get('/api/dynamic/matches',asyncRoute(async(req,res)=>{
  const zoneId=req.query.zoneId?z.coerce.number().int().min(1).max(265).parse(req.query.zoneId):null
  const rows=await query(`WITH activity AS (
      SELECT 'active-'||m.dispatch_match_id record_id,m.order_id,m.order_code,m.passenger_code,m.driver_code,
        m.pickup_zone_id,m.pickup_zone,m.dropoff_zone_id,m.dropoff_zone,m.matched_at,m.expected_end_at,
        NULL::timestamptz actual_end_at,m.trip_miles,m.live_status,m.cancel_reason
      FROM sim.v_dispatch_match_live m
      UNION ALL
      SELECT 'trip-'||t.simulated_trip_id,t.order_id,t.order_code,p.passenger_code,d.driver_code,
        t.pickup_zone_id,pu.zone_name,t.dropoff_zone_id,dz.zone_name,t.matched_at,t.expected_end_at,t.actual_end_at,
        t.trip_miles,t.status,t.cancel_reason
      FROM sim.simulated_trip t JOIN sim.passenger p USING(passenger_id) LEFT JOIN sim.driver d USING(driver_id)
      JOIN core.taxi_zone pu ON pu.zone_id=t.pickup_zone_id JOIN core.taxi_zone dz ON dz.zone_id=t.dropoff_zone_id)
    SELECT * FROM activity WHERE ($1::smallint IS NULL OR pickup_zone_id=$1)
    ORDER BY coalesce(matched_at,actual_end_at) DESC NULLS LAST LIMIT 500`,[zoneId])
  envelope(res,rows,{dataClass:'SYNTHETIC',retention:'取消记录保留，仅状态改变'})
}))

app.get('/api/dynamic/strategies',asyncRoute(async(req,res)=>{
  const status=z.enum(['active','upcoming','closed']).optional().parse(req.query.status||undefined)
  const rows=await query(`SELECT * FROM analytics.v_dynamic_strategy_detail
    WHERE ($1::text IS NULL OR incident_status=$1)
    ORDER BY CASE incident_status WHEN 'active' THEN 0 WHEN 'upcoming' THEN 1 ELSE 2 END,priority DESC,starts_at LIMIT 300`,[status||null])
  envelope(res,rows,{dataClass:'SCENARIO_INJECTED',notice:'事件已预写入数据库，到达对应时刻自动发生；策略为规则估计并带回滚条件'})
}))

app.get('/api/dynamic/accounts/summary',asyncRoute(async(_req,res)=>{
  const [passengers,drivers]=await Promise.all([
    query(`SELECT account_status,count(*)::bigint account_count,count(password_hash)::bigint activated_credentials FROM sim.passenger_account GROUP BY account_status`),
    query(`SELECT account_status,count(*)::bigint account_count,count(password_hash)::bigint activated_credentials FROM sim.driver_account GROUP BY account_status`)
  ])
  envelope(res,{passengers,drivers},{dataClass:'SYNTHETIC',securityNotice:'当前账号均为待激活；不生成明文密码'})
}))

app.get('/api/meta/filters', asyncRoute(async (_req, res) => {
  const [range, platforms, zones, runs] = await Promise.all([
    query('SELECT min(bucket_at) min_at,max(bucket_at)+interval \'1 hour\' max_at,min(bucket_at)::date min_date,max(bucket_at)::date max_date FROM core.hourly_zone_metric'),
    query('SELECT platform_code,platform_name FROM core.platform ORDER BY platform_name'),
    query('SELECT zone_id,borough,zone_name FROM core.taxi_zone ORDER BY borough,zone_name'),
    query("SELECT simulation_run_id,run_key,status FROM sim.simulation_run ORDER BY created_at DESC LIMIT 20")
  ])
  envelope(res, { range: range[0], platforms, zones, simulationRuns: runs })
}))

app.get('/api/overview', asyncRoute(async (req, res) => {
  const filters = parseFilters(req.query); const w = where(filters)
  const rows = await query(`SELECT date_trunc('hour',h.bucket_at) bucket,
      sum(h.trip_count)::bigint trip_count,
      round(sum(h.avg_wait_seconds*h.trip_count)/nullif(sum(h.trip_count),0),1) avg_wait_seconds,
      round(sum(h.total_driver_pay),2) total_driver_pay,
      round(sum(h.avg_driver_pay*h.trip_count)/nullif(sum(h.trip_count),0),2) avg_driver_pay
    FROM core.hourly_zone_metric h JOIN core.platform p USING(platform_id)${w.sql}
    GROUP BY 1 ORDER BY 1`, w.values)
  const totals = rows.reduce((a,r)=>({tripCount:a.tripCount+Number(r.trip_count),driverPay:a.driverPay+Number(r.total_driver_pay||0)}),{tripCount:0,driverPay:0})
  envelope(res, { totals, series: rows }, { dataClass: 'REAL_TLC_DERIVED', definition: '全量 Parquet 聚合口径' })
}))

app.get('/api/zones/metrics', asyncRoute(async (req, res) => {
  const filters = parseFilters(req.query); const w = where(filters)
  const rows = await query(`SELECT z.zone_id,z.borough,z.zone_name,sum(h.trip_count)::bigint trip_count,
      round(sum(h.avg_wait_seconds*h.trip_count)/nullif(sum(h.trip_count),0),1) avg_wait_seconds,
      round(sum(h.avg_driver_pay*h.trip_count)/nullif(sum(h.trip_count),0),2) avg_driver_pay,
      z.centroid_lon,z.centroid_lat
    FROM core.hourly_zone_metric h JOIN core.platform p USING(platform_id) JOIN core.taxi_zone z ON z.zone_id=h.pickup_zone_id${w.sql}
    GROUP BY z.zone_id,z.borough,z.zone_name,z.centroid_lon,z.centroid_lat ORDER BY trip_count DESC`, w.values)
  envelope(res, rows, { dataClass: 'REAL_TLC_DERIVED' })
}))

app.get('/api/zones/:zoneId/timeline', asyncRoute(async (req,res)=>{
  const zoneId=z.coerce.number().int().min(1).max(265).parse(req.params.zoneId)
  const {zoneId:_ignored,...raw}=req.query;const filters=parseFilters(raw);const w=where(filters)
  const values=[...w.values,zoneId]
  const rows=await query(`SELECT h.bucket_at bucket,sum(h.trip_count)::bigint trip_count,
      round(sum(h.avg_wait_seconds*h.trip_count)/nullif(sum(h.trip_count) FILTER (WHERE h.avg_wait_seconds IS NOT NULL),0),1) avg_wait_seconds,
      round(sum(h.total_driver_pay),2) total_driver_pay
    FROM core.hourly_zone_metric h JOIN core.platform p USING(platform_id)${w.sql}
      ${w.sql?'AND':'WHERE'} h.pickup_zone_id=$${values.length}
    GROUP BY h.bucket_at ORDER BY h.bucket_at`,values)
  envelope(res,rows,{dataClass:'REAL_TLC_DERIVED',timezone:'America/New_York'})
}))

app.get('/api/zones/geojson', asyncRoute(async (_req, res) => {
  const candidates = [resolve(process.cwd(),'../data/geo/taxi_zones.geojson'),resolve(process.cwd(),'data/geo/taxi_zones.geojson')]
  let content
  for (const path of candidates) { try { content = await readFile(path, 'utf8'); break } catch {} }
  if (!content) return res.status(503).json({ error: { code:'GEO_NOT_PREPARED', message:'请先运行 tlc prepare-zones' } })
  res.type('application/geo+json').send(content)
}))

app.get('/api/od', asyncRoute(async (req, res) => {
  const filters = parseFilters(req.query); const values=[]; const clauses=[]
  const add=(sql,v)=>{values.push(v);clauses.push(sql.replace('?',`$${values.length}`))}
  if(filters.start)add('o.service_date>=?::date',filters.start); if(filters.end)add('o.service_date<=?::date',filters.end)
  if(filters.platform)add('p.platform_code=?',filters.platform); if(filters.zoneId)add('o.pickup_zone_id=?',filters.zoneId)
  values.push(Math.min(Number(req.query.limit)||50,200)); const limit=`$${values.length}`
  const rows=await query(`SELECT o.pickup_zone_id,o.dropoff_zone_id,pu.zone_name origin_name,dz.zone_name destination_name,
      pu.centroid_lon origin_lon,pu.centroid_lat origin_lat,dz.centroid_lon destination_lon,dz.centroid_lat destination_lat,
      sum(o.trip_count)::bigint trip_count,round(avg(o.avg_trip_seconds)/60,1) avg_minutes
    FROM core.od_metric o JOIN core.platform p USING(platform_id) JOIN core.taxi_zone pu ON pu.zone_id=o.pickup_zone_id JOIN core.taxi_zone dz ON dz.zone_id=o.dropoff_zone_id
    ${clauses.length?'WHERE '+clauses.join(' AND '):''} GROUP BY o.pickup_zone_id,o.dropoff_zone_id,pu.zone_name,dz.zone_name,pu.centroid_lon,pu.centroid_lat,dz.centroid_lon,dz.centroid_lat ORDER BY trip_count DESC LIMIT ${limit}`,values)
  envelope(res,rows,{dataClass:'REAL_TLC_DERIVED',mapNotice:'区域中心点示意连线，不是 GPS 轨迹'})
}))

app.get('/api/trips', asyncRoute(async (req,res)=>{
  const filters=parseFilters(req.query); const w=where(filters,'t','pickup_at'); const values=[...w.values,Math.min(Number(req.query.limit)||50,200)]
  const rows=await query(`SELECT t.trip_id,p.platform_name,t.request_at,t.on_scene_at,t.pickup_at,t.dropoff_at,t.pickup_zone_id,t.dropoff_zone_id,pu.zone_name pickup_zone,dz.zone_name dropoff_zone,t.trip_miles,t.trip_seconds,t.base_passenger_fare,t.bcf,t.sales_tax,t.tolls,t.tips,t.driver_pay,t.shared_request_flag,t.wav_request_flag,t.sample_weight,t.source_label
    FROM core.trip_sample t JOIN core.platform p USING(platform_id) JOIN core.taxi_zone pu ON pu.zone_id=t.pickup_zone_id JOIN core.taxi_zone dz ON dz.zone_id=t.dropoff_zone_id${w.sql}
    ORDER BY t.pickup_at DESC LIMIT $${values.length}`,values)
  envelope(res,rows,{dataClass:'REAL_TLC_SAMPLE',definition:'分层真实样本明细；sample_weight 用于加权分析'})
}))

app.get('/api/drivers/:driverCode/timeline', asyncRoute(async (req,res)=>{
  const rows=await query(`SELECT driver_code,event_at,event_type,order_code,status,zone_id,metadata FROM analytics.v_driver_timeline
    WHERE driver_code=$1 ORDER BY event_at LIMIT 1000`,[req.params.driverCode])
  envelope(res,rows,{dataClass:'SYNTHETIC',notice:'基于真实行程约束构造，不代表真实司机'})
}))

app.get('/api/service/funnel', asyncRoute(async (req,res)=>{
  const {runId,...rawFilters}=req.query;const filters=parseFilters(rawFilters);const w=where(filters,'o','requested_at')
  const requestedRun=Number(runId);const latest=Number.isInteger(requestedRun)&&requestedRun>0?requestedRun:null
  const values=[latest,...w.values]
  const shifted=w.sql.replace(/\$(\d+)/g,(_,n)=>`$${Number(n)+1}`)
  const rows=await query(`SELECT o.simulation_run_id,count(*) requested,
      count(*) FILTER (WHERE status<>'unassigned') assigned,
      count(*) FILTER (WHERE status='completed') completed,
      count(*) FILTER (WHERE status='cancelled') cancelled,
      round(count(*) FILTER (WHERE status='cancelled')::numeric/nullif(count(*),0),4) cancel_rate,
      'SYNTHETIC' source_label
    FROM sim.order_request o JOIN core.platform p USING(platform_id)
    ${shifted||' WHERE true'} AND o.simulation_run_id=coalesce($1,(SELECT max(simulation_run_id) FROM sim.simulation_run WHERE status='completed'))
    GROUP BY o.simulation_run_id`,values)
  envelope(res,rows[0]||null,{dataClass:'SYNTHETIC'})
}))

app.get('/api/service/cancellations',asyncRoute(async(_req,res)=>{
  const runSql="(SELECT max(simulation_run_id) FROM sim.simulation_run WHERE status='completed')"
  const [stages,reasons,zones,details]=await Promise.all([
    query(`SELECT cancel_stage,count(*)::bigint cancelled_count,round(avg(time_to_cancel_seconds),1) avg_seconds
      FROM sim.cancellation_detail WHERE simulation_run_id=${runSql} GROUP BY cancel_stage ORDER BY cancelled_count DESC`),
    query(`SELECT cancel_reason,count(*)::bigint cancelled_count,round(avg(time_to_cancel_seconds),1) avg_seconds
      FROM sim.cancellation_detail WHERE simulation_run_id=${runSql} GROUP BY cancel_reason ORDER BY cancelled_count DESC`),
    query(`SELECT z.zone_name,z.borough,count(*)::bigint cancelled_count,round(avg(c.time_to_cancel_seconds),1) avg_seconds
      FROM sim.cancellation_detail c JOIN core.taxi_zone z ON z.zone_id=c.pickup_zone_id
      WHERE c.simulation_run_id=${runSql} GROUP BY z.zone_id,z.zone_name,z.borough ORDER BY cancelled_count DESC LIMIT 20`),
    query(`SELECT c.*,z.zone_name,p.platform_name FROM sim.cancellation_detail c
      JOIN core.taxi_zone z ON z.zone_id=c.pickup_zone_id JOIN core.platform p USING(platform_id)
      WHERE c.simulation_run_id=${runSql} ORDER BY c.cancelled_at DESC LIMIT 300`)
  ])
  envelope(res,{stages,reasons,zones,details},{dataClass:'SYNTHETIC',notice:'取消订单为独立合成请求，不代表真实平台取消率'})
}))

app.get('/api/diagnostics', asyncRoute(async (_req,res)=>{
  const [anomalies,quality]=await Promise.all([
    query('SELECT * FROM analytics.anomaly_finding ORDER BY bucket_at DESC,severity LIMIT 100'),
    query('SELECT * FROM analytics.data_quality_result ORDER BY checked_at DESC LIMIT 100')])
  envelope(res,{anomalies,quality},{dataClass:'MIXED_EXPLICIT_LABELS'})
}))

app.get('/api/experiments', asyncRoute(async (req,res)=>{
  const runId=Number(req.query.runId); const rows=Number.isInteger(runId)&&runId>0
    ? await query('SELECT * FROM sim.strategy_result WHERE simulation_run_id=$1 ORDER BY scenario_code,metric_code,strategy_code',[runId])
    : await query('SELECT * FROM sim.strategy_result WHERE simulation_run_id=(SELECT max(simulation_run_id) FROM sim.strategy_result) ORDER BY scenario_code,metric_code,strategy_code')
  envelope(res,rows,{dataClass:'SCENARIO_INJECTED',notice:'结论仅适用于给定模拟条件'})
}))

app.get('/api/strategies', asyncRoute(async (req,res)=>{
  const strategy=z.enum(['reposition_supply','dispatch_radius','driver_incentive','cancel_recovery']).optional().parse(req.query.strategy||undefined)
  const minPriority=z.coerce.number().int().min(1).max(5).default(1).parse(req.query.minPriority)
  const values=[minPriority];let strategyClause=''
  if(strategy){values.push(strategy);strategyClause=` AND r.strategy_code=$${values.length}`}
  const [summary,recommendations,evaluations]=await Promise.all([
    query(`SELECT strategy_code,count(*)::bigint recommendation_count,round(avg(priority),2) avg_priority,
        round(avg(expected_wait_reduction_pct)*100,1) expected_wait_reduction_pct,
        round(avg(expected_completion_uplift_pct)*100,1) expected_completion_uplift_pct,
        round(sum(expected_extra_empty_minutes),1) expected_extra_empty_minutes
      FROM analytics.strategy_recommendation r
      WHERE r.simulation_run_id=(SELECT max(simulation_run_id) FROM analytics.strategy_recommendation)
        AND r.priority>=$1${strategyClause} GROUP BY strategy_code ORDER BY recommendation_count DESC`,values),
    query(`SELECT r.*,z.zone_name,z.borough FROM analytics.strategy_recommendation r
      JOIN core.taxi_zone z ON z.zone_id=r.pickup_zone_id
      WHERE r.simulation_run_id=(SELECT max(simulation_run_id) FROM analytics.strategy_recommendation)
        AND r.priority>=$1${strategyClause} ORDER BY r.priority DESC,r.bucket_at DESC LIMIT 500`,values),
    query(`SELECT e.*,z.zone_name FROM analytics.strategy_evaluation e LEFT JOIN core.taxi_zone z ON z.zone_id=e.pickup_zone_id
      WHERE e.simulation_run_id=(SELECT max(simulation_run_id) FROM analytics.strategy_evaluation)
      ORDER BY e.strategy_code,e.metric_code,abs(e.delta_value) DESC LIMIT 1000`)
  ])
  envelope(res,{summary,recommendations,evaluations},{dataClass:'SCENARIO_INJECTED',notice:'规则情景估计，不代表实际上线效果'})
}))

const realtimeSchema=z.object({
  cursor:z.string().regex(/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}$/).optional(),
  hours:z.coerce.number().int().min(1).max(6).default(2),
  scenario:z.enum(['none','demand_spike','supply_drop','weather_disruption']).default('none')
})

app.get('/api/realtime/snapshot', asyncRoute(async (req,res)=>{
  const input=realtimeSchema.parse(req.query)
  const [cursorRow]=input.cursor
    ? await query("SELECT ($1::timestamp AT TIME ZONE 'America/New_York') cursor",[input.cursor])
    : await query("SELECT max(bucket_at)+interval '1 hour' cursor FROM core.hourly_zone_metric")
  if(!cursorRow?.cursor) return envelope(res,null,{notice:'尚无小时聚合数据'})
  const cursor=cursorRow.cursor
  const [trend,zones,comparison,events]=await Promise.all([
    query(`SELECT h.bucket_at bucket,sum(h.trip_count)::bigint trip_count,
      round(sum(h.avg_wait_seconds*h.trip_count)/nullif(sum(h.trip_count) FILTER (WHERE h.avg_wait_seconds IS NOT NULL),0),1) avg_wait_seconds,
      round(sum(h.total_driver_pay),2) total_driver_pay
      FROM core.hourly_zone_metric h
      WHERE h.bucket_at >= $1::timestamptz-make_interval(hours=>$2) AND h.bucket_at < $1::timestamptz
      GROUP BY h.bucket_at ORDER BY h.bucket_at`,[cursor,input.hours]),
    query(`SELECT z.zone_id,z.zone_name,z.borough,sum(h.trip_count)::bigint trip_count,
      round(sum(h.avg_wait_seconds*h.trip_count)/nullif(sum(h.trip_count) FILTER (WHERE h.avg_wait_seconds IS NOT NULL),0),1) avg_wait_seconds
      FROM core.hourly_zone_metric h JOIN core.taxi_zone z ON z.zone_id=h.pickup_zone_id
      WHERE h.bucket_at >= $1::timestamptz-make_interval(hours=>$2) AND h.bucket_at < $1::timestamptz
      GROUP BY z.zone_id,z.zone_name,z.borough ORDER BY trip_count DESC LIMIT 12`,[cursor,input.hours]),
    query(`WITH city_hour AS (
        SELECT bucket_at,sum(trip_count)::numeric trip_count,
          sum(avg_wait_seconds*trip_count)/nullif(sum(trip_count) FILTER (WHERE avg_wait_seconds IS NOT NULL),0) wait_seconds
        FROM core.hourly_zone_metric GROUP BY bucket_at
      ), anchor AS (SELECT $1::timestamptz-interval '1 hour' anchor_at)
      SELECT coalesce(max(c.trip_count) FILTER (WHERE c.bucket_at=a.anchor_at),0) observed_trip_count,
        coalesce(max(c.wait_seconds) FILTER (WHERE c.bucket_at=a.anchor_at),0) observed_wait_seconds,
        round(avg(c.trip_count) FILTER (WHERE extract(isodow FROM c.bucket_at)=extract(isodow FROM a.anchor_at)
          AND extract(hour FROM c.bucket_at)=extract(hour FROM a.anchor_at)),1) baseline_trip_count,
        round(avg(c.wait_seconds) FILTER (WHERE extract(isodow FROM c.bucket_at)=extract(isodow FROM a.anchor_at)
          AND extract(hour FROM c.bucket_at)=extract(hour FROM a.anchor_at)),1) baseline_wait_seconds
      FROM city_hour c CROSS JOIN anchor a`,[cursor]),
    query(`SELECT e.event_at,z.zone_name,e.event_type event_code,'SYNTHETIC' source_label,
        concat('司机事件 · ',e.event_type) title
      FROM sim.assignment_event e LEFT JOIN core.taxi_zone z ON z.zone_id=e.zone_id
      WHERE e.event_at >= $1::timestamptz-make_interval(hours=>$2) AND e.event_at < $1::timestamptz
      UNION ALL
      SELECT s.bucket_at,z.zone_name,concat('surge_',s.severity),'REAL_TLC_DERIVED',s.explanation
      FROM analytics.surge_event s JOIN core.taxi_zone z ON z.zone_id=s.pickup_zone_id
      WHERE s.bucket_at >= $1::timestamptz-make_interval(hours=>$2) AND s.bucket_at < $1::timestamptz
      ORDER BY event_at DESC LIMIT 40`,[cursor,input.hours])
  ])
  const factors={none:{demand:1,wait:1,label:'无情景注入'},demand_spike:{demand:1.35,wait:1.25,label:'突发需求 +35%'},supply_drop:{demand:1,wait:1.45,label:'可用运力下降'},weather_disruption:{demand:1.15,wait:1.6,label:'恶劣天气扰动'}}
  const factor=factors[input.scenario]
  const observed=comparison[0]||{}
  const scenario=input.scenario==='none'?null:{
    code:input.scenario,label:factor.label,
    projectedTripCount:Math.round(Number(observed.observed_trip_count||0)*factor.demand),
    projectedWaitSeconds:Math.round(Number(observed.observed_wait_seconds||0)*factor.wait),
    source_label:'SCENARIO_INJECTED'
  }
  const strategies=input.scenario==='none'?[]:[
    {code:'zone_rebalance',title:'向高缺口区域预调度运力',reason:'优先检查等待时间与需求同时上升的区域'},
    {code:'dispatch_radius',title:'临时调整派单半径',reason:'先以小范围情景实验比较等待与空驶的权衡'},
    {code:'watch_30m',title:'30 分钟后复核',reason:'若指标回落则撤销临时策略，避免长期外推'}
  ]
  envelope(res,{window:{start:new Date(new Date(cursor).getTime()-input.hours*3600000),end:cursor,hours:input.hours},trend,zones,comparison:observed,events,scenario,strategies},
    {dataClass:'MIXED_EXPLICIT_LABELS',timezone:'America/New_York',notice:'历史小时聚合重放；情景值单独标记，不代表真实发生'})
}))

app.use((req,res)=>res.status(404).json({error:{code:'NOT_FOUND',message:'接口不存在'}}))
app.use((err,req,res,_next)=>{
  req.log?.error(err)
  if(err instanceof ZodError) return res.status(400).json({error:{code:'INVALID_FILTER',message:'筛选参数无效',details:err.issues}})
  if(err.code==='23505')return res.status(409).json({error:{code:'INTERACTIVE_CONFLICT',message:'该乘客或司机已有进行中的订单，请刷新页面'}})
  res.status(500).json({error:{code:'INTERNAL_ERROR',message:process.env.NODE_ENV==='production'?'服务暂时不可用':err.message}})
})

