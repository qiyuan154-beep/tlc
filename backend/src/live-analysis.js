import {Router} from 'express'
import {z} from 'zod'
import {query} from './db.js'

export const liveAnalysis=Router()
const wrap=fn=>(req,res,next)=>Promise.resolve(fn(req,res)).catch(next)
const send=(res,data)=>res.json({data,meta:{dataClass:'SYNTHETIC',source:'sim.simulated_trip + 当前运行时队列',notice:'按当前模拟批次读取已保存的运营结果；不是 TLC 真实平台事件。'}})
const run=async()=>{
  const [row]=await query(`SELECT c.simulation_run_id,c.simulated_at,c.window_start,c.window_end,r.runtime_epoch
    FROM sim.v_project_clock c JOIN sim.dispatch_runtime_state r USING(simulation_run_id) WHERE r.runtime_id=1`)
  if(!row)throw new Error('尚未生成模拟运行批次')
  return row
}

liveAnalysis.get('/overview',wrap(async(_req,res)=>{
  const clock=await run(),id=clock.simulation_run_id
  const [summary,trend,latest]=await Promise.all([
    query(`SELECT count(*) total,count(*) FILTER(WHERE status='completed') completed,
      count(*) FILTER(WHERE status='cancelled') cancelled,count(*) FILTER(WHERE status='unassigned') unassigned,
      round(avg(extract(epoch FROM matched_at-requested_at)) FILTER(WHERE matched_at IS NOT NULL),1) avg_wait_seconds,
      round(sum(base_passenger_fare) FILTER(WHERE status='completed'),2) fare_total
      FROM sim.simulated_trip WHERE simulation_run_id=$1`,[id]),
    query(`SELECT date_trunc('minute',actual_end_at) bucket_at,
      count(*) FILTER(WHERE status='completed') completed,count(*) FILTER(WHERE status='cancelled') cancelled,
      count(*) FILTER(WHERE status='unassigned') unassigned
      FROM sim.simulated_trip WHERE simulation_run_id=$1 AND actual_end_at>=$2::timestamptz-interval '2 hours'
      GROUP BY 1 ORDER BY 1`,[id,clock.simulated_at]),
    query(`SELECT t.order_code,t.actual_end_at,t.status,pu.zone_name pickup_zone,dz.zone_name dropoff_zone
      FROM sim.simulated_trip t JOIN core.taxi_zone pu ON pu.zone_id=t.pickup_zone_id
      JOIN core.taxi_zone dz ON dz.zone_id=t.dropoff_zone_id WHERE t.simulation_run_id=$1
      ORDER BY t.actual_end_at DESC LIMIT 12`,[id])
  ])
  send(res,{clock,summary:summary[0],trend,latest})
}))

liveAnalysis.get('/zones',wrap(async(_req,res)=>{
  const clock=await run()
  const rows=await query(`WITH ledger AS (
    SELECT pickup_zone_id,count(*) total,count(*) FILTER(WHERE status='completed') completed,
      count(*) FILTER(WHERE status='cancelled') cancelled,
      round(avg(extract(epoch FROM matched_at-requested_at)) FILTER(WHERE matched_at IS NOT NULL),1) avg_wait_seconds
    FROM sim.simulated_trip WHERE simulation_run_id=$1 GROUP BY pickup_zone_id)
    SELECT z.zone_id,z.zone_name,z.borough,z.centroid_lon,z.centroid_lat,
      coalesce(l.total,0) total,coalesce(l.completed,0) completed,coalesce(l.cancelled,0) cancelled,l.avg_wait_seconds,
      coalesce(v.waiting_requests,0) waiting,coalesce(v.available_drivers,0) available,coalesce(v.active_trips,0) active_trips
    FROM core.taxi_zone z LEFT JOIN ledger l ON l.pickup_zone_id=z.zone_id
    LEFT JOIN sim.v_zone_dynamic_state v ON v.zone_id=z.zone_id
    WHERE l.total IS NOT NULL OR v.zone_id IS NOT NULL ORDER BY total DESC,waiting DESC`,[clock.simulation_run_id])
  send(res,{clock,rows})
}))

liveAnalysis.get('/od',wrap(async(_req,res)=>{
  const clock=await run()
  const rows=await query(`SELECT t.pickup_zone_id,t.dropoff_zone_id,pu.zone_name origin_name,dz.zone_name destination_name,
    count(*) trip_count,round(avg(t.trip_seconds)/60.0,1) avg_minutes
    FROM sim.simulated_trip t JOIN core.taxi_zone pu ON pu.zone_id=t.pickup_zone_id
    JOIN core.taxi_zone dz ON dz.zone_id=t.dropoff_zone_id
    WHERE t.simulation_run_id=$1 AND t.status='completed'
    GROUP BY t.pickup_zone_id,t.dropoff_zone_id,pu.zone_name,dz.zone_name ORDER BY trip_count DESC LIMIT 40`,[clock.simulation_run_id])
  send(res,{clock,rows})
}))

liveAnalysis.get('/trips',wrap(async(req,res)=>{
  const clock=await run()
  const q=String(req.query.q||'').trim()
  if(q.length>80)return res.status(400).json({error:{code:'QUERY_TOO_LONG',message:'检索词最多 80 字'}})
  const page=z.coerce.number().int().min(1).max(10000).default(1).parse(req.query.page)
  const status=z.enum(['completed','cancelled','unassigned']).optional().parse(req.query.status||undefined)
  const values=[clock.simulation_run_id,q,status,51,(page-1)*50]
  const [archived,active]=await Promise.all([
    query(`SELECT t.*,p.platform_name,pu.zone_name pickup_zone,dz.zone_name dropoff_zone,
      d.driver_code,pass.passenger_code FROM sim.simulated_trip t
      JOIN core.platform p USING(platform_id) JOIN core.taxi_zone pu ON pu.zone_id=t.pickup_zone_id
      JOIN core.taxi_zone dz ON dz.zone_id=t.dropoff_zone_id LEFT JOIN sim.driver d USING(driver_id)
      JOIN sim.passenger pass USING(passenger_id)
      WHERE t.simulation_run_id=$1 AND ($2::text='' OR t.order_code ILIKE '%'||$2||'%' OR t.simulated_trip_id::text=$2)
      AND ($3::text IS NULL OR t.status=$3) ORDER BY t.actual_end_at DESC LIMIT $4 OFFSET $5`,values),
    query(`SELECT m.dispatch_match_id,m.order_code,m.requested_at,m.matched_at,m.trip_start_at,m.expected_end_at,
      m.process_status status,m.trip_miles,m.trip_seconds,m.base_passenger_fare,m.bcf,m.sales_tax,
      p.platform_name,pu.zone_name pickup_zone,dz.zone_name dropoff_zone,d.driver_code,pass.passenger_code
      FROM sim.dispatch_match m JOIN core.platform p USING(platform_id)
      JOIN core.taxi_zone pu ON pu.zone_id=m.pickup_zone_id JOIN core.taxi_zone dz ON dz.zone_id=m.dropoff_zone_id
      JOIN sim.driver d USING(driver_id) JOIN sim.passenger pass USING(passenger_id)
      WHERE m.simulation_run_id=$1 AND ($2::text='' OR m.order_code ILIKE '%'||$2||'%')
      ORDER BY m.matched_at DESC LIMIT 50`,[clock.simulation_run_id,q])
  ])
  send(res,{clock,archived:archived.slice(0,50),hasMore:archived.length>50,page,active})
}))

liveAnalysis.get('/drivers',wrap(async(_req,res)=>{
  const clock=await run()
  const rows=await query(`WITH workload AS (SELECT d.driver_id,d.driver_code,d.platform_id,
    count(t.simulated_trip_id) FILTER(WHERE t.status='completed') completed,
    count(t.simulated_trip_id) FILTER(WHERE t.status='cancelled') cancelled,
    round(sum(t.trip_miles) FILTER(WHERE t.status='completed'),1) trip_miles,
    max(t.actual_end_at) last_end_at,
    EXISTS(SELECT 1 FROM sim.dispatch_match m WHERE m.driver_id=d.driver_id) busy
    FROM sim.driver d LEFT JOIN sim.simulated_trip t ON t.driver_id=d.driver_id
    WHERE d.simulation_run_id=$1 GROUP BY d.driver_id,d.driver_code,d.platform_id
    HAVING count(t.simulated_trip_id)>0 OR EXISTS(SELECT 1 FROM sim.dispatch_match m WHERE m.driver_id=d.driver_id)
    ORDER BY completed DESC,last_end_at DESC NULLS LAST LIMIT 100)
    SELECT w.*,coalesce(r.review_count,0) review_count,r.average_rating,coalesce(r.low_rating_count,0) low_rating_count
    FROM workload w LEFT JOIN LATERAL (
      SELECT count(*) review_count,round(avg(rating),2) average_rating,
        count(*) FILTER(WHERE rating<=2) low_rating_count
      FROM sim.driver_review WHERE driver_id=w.driver_id
    ) r ON true ORDER BY w.completed DESC,w.last_end_at DESC NULLS LAST`,[clock.simulation_run_id])
  send(res,{clock,rows})
}))

liveAnalysis.get('/drivers/:id',wrap(async(req,res)=>{
  const clock=await run(),driverId=z.coerce.number().int().positive().parse(req.params.id)
  const [rows,hourly]=await Promise.all([query(`SELECT t.order_code,t.requested_at,t.matched_at,t.trip_start_at,t.actual_end_at,t.status,
    pu.zone_name pickup_zone,dz.zone_name dropoff_zone,t.trip_miles,t.base_passenger_fare,
    r.rating,r.review_text,r.reviewed_at,r.source_label review_source
    FROM sim.simulated_trip t JOIN core.taxi_zone pu ON pu.zone_id=t.pickup_zone_id
    JOIN core.taxi_zone dz ON dz.zone_id=t.dropoff_zone_id
    LEFT JOIN sim.driver_review r ON r.simulated_trip_id=t.simulated_trip_id
    WHERE t.simulation_run_id=$1 AND t.driver_id=$2
    ORDER BY t.actual_end_at DESC LIMIT 150`,[clock.simulation_run_id,driverId]),
    query(`SELECT hour_at,review_count,round(rating_sum::numeric/nullif(review_count,0),2) average_rating,low_rating_count
      FROM sim.driver_score_snapshot WHERE driver_id=$1 ORDER BY hour_at DESC LIMIT 72`,[driverId])])
  send(res,{clock,rows,hourly:hourly.reverse()})
}))

liveAnalysis.get('/reviews',wrap(async(req,res)=>{
  const clock=await run()
  const q=String(req.query.q||'').trim()
  if(q.length>80)return res.status(400).json({error:{code:'QUERY_TOO_LONG',message:'检索词最多 80 字'}})
  const rating=req.query.rating?z.coerce.number().int().min(1).max(5).parse(req.query.rating):null
  const rows=await query(`SELECT r.review_id,r.rating,r.review_text,r.reviewed_at,
    d.driver_code,p.passenger_code,t.order_code,pu.zone_name pickup_zone,
    dz.zone_name dropoff_zone
    FROM sim.driver_review r JOIN sim.driver d USING(driver_id)
    JOIN sim.passenger p USING(passenger_id)
    JOIN sim.simulated_trip t USING(simulated_trip_id)
    JOIN core.taxi_zone pu ON pu.zone_id=t.pickup_zone_id
    JOIN core.taxi_zone dz ON dz.zone_id=t.dropoff_zone_id
    WHERE r.simulation_run_id=$1 AND ($2::smallint IS NULL OR r.rating=$2)
      AND ($3::text='' OR r.review_text ILIKE '%'||$3||'%' OR d.driver_code ILIKE '%'||$3||'%' OR t.order_code ILIKE '%'||$3||'%')
    ORDER BY r.reviewed_at DESC,r.review_id DESC LIMIT 80`,[clock.simulation_run_id,rating,q])
  const [summary]=await query(`SELECT count(*) review_count,round(avg(rating),2) average_rating,
    count(*) FILTER(WHERE rating<=2) low_rating_count
    FROM sim.driver_review WHERE simulation_run_id=$1`,[clock.simulation_run_id])
  send(res,{clock,summary,rows})
}))

liveAnalysis.get('/service',wrap(async(_req,res)=>{
  const clock=await run(),id=clock.simulation_run_id
  const [ledger,waiting,matched,reasons,byZone]=await Promise.all([
    query(`SELECT status,count(*) count FROM sim.simulated_trip WHERE simulation_run_id=$1 GROUP BY status`,[id]),
    query('SELECT count(*) count FROM sim.passenger_request WHERE simulation_run_id=$1',[id]),
    query('SELECT count(*) count FROM sim.dispatch_match WHERE simulation_run_id=$1',[id]),
    query(`SELECT coalesce(cancel_reason,'未注明') reason,count(*) count FROM sim.simulated_trip
      WHERE simulation_run_id=$1 AND status='cancelled' GROUP BY 1 ORDER BY count DESC`,[id]),
    query(`SELECT z.zone_name,count(*) total,count(*) FILTER(WHERE t.status='cancelled') cancelled
      FROM sim.simulated_trip t JOIN core.taxi_zone z ON z.zone_id=t.pickup_zone_id
      WHERE t.simulation_run_id=$1 GROUP BY z.zone_id,z.zone_name ORDER BY cancelled DESC LIMIT 15`,[id])
  ])
  send(res,{clock,ledger,waiting:Number(waiting[0].count),matched:Number(matched[0].count),reasons,byZone})
}))

liveAnalysis.get('/diagnostics',wrap(async(_req,res)=>{
  const clock=await run()
  const rows=await query(`WITH ledger AS (
    SELECT pickup_zone_id,count(*) total,count(*) FILTER(WHERE status='cancelled') cancelled,
      round(avg(extract(epoch FROM matched_at-requested_at)) FILTER(WHERE matched_at IS NOT NULL),0) wait_seconds
    FROM sim.simulated_trip WHERE simulation_run_id=$1 GROUP BY pickup_zone_id)
    SELECT z.zone_id,z.zone_name,coalesce(v.waiting_requests,0) waiting,coalesce(v.available_drivers,0) available,
      coalesce(v.active_trips,0) active_trips,coalesce(l.total,0) total,coalesce(l.cancelled,0) cancelled,
      l.wait_seconds,
      CASE WHEN coalesce(v.waiting_requests,0)>coalesce(v.available_drivers,0)+2 THEN '供给不足'
           WHEN coalesce(v.available_drivers,0)>coalesce(v.waiting_requests,0)+5 THEN '运力闲置'
           WHEN l.total>=10 AND l.cancelled::numeric/l.total>=0.2 THEN '取消偏高'
           WHEN l.wait_seconds>=600 THEN '等待偏长' ELSE '正常' END signal
    FROM core.taxi_zone z LEFT JOIN ledger l ON l.pickup_zone_id=z.zone_id
    LEFT JOIN sim.v_zone_dynamic_state v ON v.zone_id=z.zone_id
    WHERE l.total IS NOT NULL OR v.zone_id IS NOT NULL
    ORDER BY (coalesce(v.waiting_requests,0)-coalesce(v.available_drivers,0)) DESC,coalesce(l.cancelled,0) DESC LIMIT 60`,[clock.simulation_run_id])
  send(res,{clock,rows,thresholds:{supplyGap:2,idleGap:5,minCancelSample:10,cancelRate:0.2,waitSeconds:600}})
}))
