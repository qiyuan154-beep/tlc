import { Router } from 'express'
import { z } from 'zod'
import { pool, query } from './db.js'

export const interactive = Router()
const route = fn => (req,res,next)=>Promise.resolve(fn(req,res)).catch(next)
const fail=(res,message,status=409)=>res.status(status).json({error:{code:'INTERACTIVE_CONFLICT',message}})
const send=(res,data)=>res.json({data,meta:{dataClass:'SYNTHETIC',notice:'演示身份及 Taxi Zone 级位置；不是实际乘客、司机或 GPS'}})
const id=z.coerce.number().int().positive()
const zone=z.coerce.number().int().min(1).max(265)

async function state(client){
  const {rows:[s]}=await client.query(`SELECT c.simulation_run_id,c.simulated_at,r.runtime_epoch
    FROM sim.v_project_clock c JOIN sim.dispatch_runtime_state r USING(simulation_run_id) WHERE r.runtime_id=1`)
  if(!s)throw new Error('模拟时钟或运行时尚未初始化')
  return s
}
async function tx(fn){
  const client=await pool.connect()
  try{await client.query('BEGIN');const result=await fn(client);await client.query('COMMIT');return result}
  catch(e){await client.query('ROLLBACK');throw e}finally{client.release()}
}

interactive.get('/identities',route(async(_req,res)=>{
  const [people,drivers,zones,platforms]=await Promise.all([
    query(`SELECT passenger_id,passenger_code FROM sim.passenger WHERE simulation_run_id=(SELECT simulation_run_id FROM sim.project_clock WHERE clock_id=1) ORDER BY passenger_id LIMIT 80`),
    query(`SELECT driver_id,driver_code,platform_id,home_zone_id FROM sim.driver d WHERE simulation_run_id=(SELECT simulation_run_id FROM sim.project_clock WHERE clock_id=1)
      ORDER BY EXISTS(SELECT 1 FROM sim.dispatch_match m WHERE m.driver_id=d.driver_id),driver_id LIMIT 80`),
    query('SELECT zone_id,borough,zone_name,centroid_lon,centroid_lat FROM core.taxi_zone WHERE centroid_lon IS NOT NULL ORDER BY borough,zone_name'),
    query('SELECT platform_id,platform_name FROM core.platform ORDER BY platform_id')
  ])
  send(res,{passengers:people,drivers,zones,platforms})
}))

interactive.get('/state',route(async(req,res)=>{
  const passengerId=req.query.passengerId?id.parse(req.query.passengerId):null
  const driverId=req.query.driverId?id.parse(req.query.driverId):null
  const [clock]=await query('SELECT c.simulated_at,c.simulation_run_id,r.runtime_epoch FROM sim.v_project_clock c JOIN sim.dispatch_runtime_state r USING(simulation_run_id) WHERE r.runtime_id=1')
  const [requests,drivers,matches]=await Promise.all([
    query(`SELECT r.*,p.passenger_code,pu.zone_name pickup_zone,dz.zone_name dropoff_zone,
      m.driver_id,d.driver_code,m.accepted_at,m.expected_end_at,m.ended_at
      FROM sim.interactive_request r JOIN sim.passenger p USING(passenger_id)
      JOIN core.taxi_zone pu ON pu.zone_id=r.pickup_zone_id JOIN core.taxi_zone dz ON dz.zone_id=r.dropoff_zone_id
      LEFT JOIN sim.interactive_match m USING(request_id) LEFT JOIN sim.driver d ON d.driver_id=m.driver_id
      WHERE r.simulation_run_id=$1 AND r.runtime_epoch=$2 AND ($3::bigint IS NULL OR r.passenger_id=$3)
      ORDER BY r.requested_at DESC LIMIT 100`,[clock.simulation_run_id,clock.runtime_epoch,passengerId]),
    query(`SELECT s.*,d.driver_code,d.platform_id,z.zone_name,
      EXISTS(SELECT 1 FROM sim.interactive_match m JOIN sim.interactive_request r USING(request_id)
        WHERE m.driver_id=s.driver_id AND m.status IN ('matched','in_trip') AND r.runtime_epoch=$2)
      OR EXISTS(SELECT 1 FROM sim.dispatch_match m WHERE m.driver_id=s.driver_id) busy,
      EXISTS(SELECT 1 FROM sim.v_driver_live_state v WHERE v.driver_id=s.driver_id AND v.available_for_offer) in_planned_pool
      FROM sim.interactive_driver_state s JOIN sim.driver d USING(driver_id) JOIN core.taxi_zone z ON z.zone_id=s.zone_id
      WHERE s.simulation_run_id=$1 AND s.runtime_epoch=$2 AND ($3::bigint IS NULL OR s.driver_id=$3)
      ORDER BY s.driver_id`,[clock.simulation_run_id,clock.runtime_epoch,driverId]),
    query(`SELECT m.*,r.passenger_id,r.pickup_zone_id,r.dropoff_zone_id,r.platform_id,r.runtime_epoch,
      p.passenger_code,d.driver_code,pu.zone_name pickup_zone,dz.zone_name dropoff_zone
      FROM sim.interactive_match m JOIN sim.interactive_request r USING(request_id)
      JOIN sim.passenger p USING(passenger_id) JOIN sim.driver d ON d.driver_id=m.driver_id
      JOIN core.taxi_zone pu ON pu.zone_id=r.pickup_zone_id JOIN core.taxi_zone dz ON dz.zone_id=r.dropoff_zone_id
      WHERE r.simulation_run_id=$1 AND r.runtime_epoch=$2 AND ($3::bigint IS NULL OR m.driver_id=$3)
      ORDER BY m.accepted_at DESC LIMIT 100`,[clock.simulation_run_id,clock.runtime_epoch,driverId])
  ])
  send(res,{clock,requests,drivers,matches})
}))

interactive.post('/requests',route(async(req,res)=>{
  const input=z.object({passengerId:id,platformId:id,pickupZoneId:zone,dropoffZoneId:zone}).parse(req.body)
  if(input.pickupZoneId===input.dropoffZoneId)return fail(res,'起点和终点不能相同',400)
  const result=await tx(async client=>{
    const s=await state(client)
    const {rows:[person]}=await client.query('SELECT passenger_id FROM sim.passenger WHERE passenger_id=$1 AND simulation_run_id=$2 FOR UPDATE',[input.passengerId,s.simulation_run_id])
    if(!person)return null
    const {rows:[existing]}=await client.query("SELECT request_id FROM sim.interactive_request WHERE passenger_id=$1 AND status IN ('waiting','matched','in_trip') LIMIT 1",[input.passengerId])
    if(existing)return {conflict:'这位乘客已有进行中的请求'}
    const {rows:[row]}=await client.query(`INSERT INTO sim.interactive_request(simulation_run_id,runtime_epoch,passenger_id,platform_id,pickup_zone_id,dropoff_zone_id,requested_at)
      VALUES($1,$2,$3,$4,$5,$6,$7) RETURNING *`,[s.simulation_run_id,s.runtime_epoch,input.passengerId,input.platformId,input.pickupZoneId,input.dropoffZoneId,s.simulated_at])
    return row
  })
  if(!result)return fail(res,'乘客不属于当前仿真批次',400)
  if(result.conflict)return fail(res,result.conflict)
  send(res,result)
}))

interactive.post('/requests/:requestId/cancel',route(async(req,res)=>{
  const requestId=id.parse(req.params.requestId),passengerId=id.parse(req.body?.passengerId)
  const result=await tx(async client=>{
    const s=await state(client)
    const {rows:[r]}=await client.query('SELECT * FROM sim.interactive_request WHERE request_id=$1 AND passenger_id=$2 AND runtime_epoch=$3 FOR UPDATE',[requestId,passengerId,s.runtime_epoch])
    if(!r)return null
    if(!['waiting','matched'].includes(r.status))return {conflict:'此请求已无法取消'}
    await client.query("UPDATE sim.interactive_request SET status='cancelled',cancelled_at=$2 WHERE request_id=$1",[requestId,s.simulated_at])
    await client.query("UPDATE sim.interactive_match SET status='cancelled',ended_at=$2 WHERE request_id=$1 AND status='matched'",[requestId,s.simulated_at])
    return {requestId,status:'cancelled'}
  })
  if(!result)return fail(res,'请求不存在或不属于当前时间线',404)
  if(result.conflict)return fail(res,result.conflict)
  send(res,result)
}))

interactive.post('/drivers/online',route(async(req,res)=>{
  const input=z.object({driverId:id,zoneId:zone,online:z.boolean()}).parse(req.body)
  const result=await tx(async client=>{
    const s=await state(client)
    const {rows:[driver]}=await client.query('SELECT driver_id FROM sim.driver WHERE driver_id=$1 AND simulation_run_id=$2 FOR UPDATE',[input.driverId,s.simulation_run_id])
    if(!driver)return null
    const {rows:[active]}=await client.query("SELECT match_id FROM sim.interactive_match WHERE driver_id=$1 AND status IN ('matched','in_trip') LIMIT 1",[input.driverId])
    if(active)return {conflict:'进行中订单不可下线或切换区域'}
    const {rows:[row]}=await client.query(`INSERT INTO sim.interactive_driver_state(driver_id,simulation_run_id,runtime_epoch,zone_id,online,updated_at)
      VALUES($1,$2,$3,$4,$5,$6) ON CONFLICT(driver_id) DO UPDATE SET simulation_run_id=excluded.simulation_run_id,
      runtime_epoch=excluded.runtime_epoch,zone_id=excluded.zone_id,online=excluded.online,updated_at=excluded.updated_at RETURNING *`,
      [input.driverId,s.simulation_run_id,s.runtime_epoch,input.zoneId,input.online,s.simulated_at])
    return row
  })
  if(!result)return fail(res,'司机不属于当前仿真批次',400)
  if(result.conflict)return fail(res,result.conflict)
  send(res,result)
}))

interactive.post('/requests/:requestId/accept',route(async(req,res)=>{
  const requestId=id.parse(req.params.requestId),driverId=id.parse(req.body?.driverId)
  const result=await tx(async client=>{
    const s=await state(client)
    const {rows:[driver]}=await client.query('SELECT d.driver_id,d.platform_id,s.zone_id,s.online,s.runtime_epoch FROM sim.driver d JOIN sim.interactive_driver_state s USING(driver_id) WHERE d.driver_id=$1 FOR UPDATE OF s',[driverId])
    if(!driver||!driver.online||Number(driver.runtime_epoch)!==Number(s.runtime_epoch))return {conflict:'请先上线'}
    const {rows:[r]}=await client.query('SELECT * FROM sim.interactive_request WHERE request_id=$1 AND runtime_epoch=$2 FOR UPDATE',[requestId,s.runtime_epoch])
    if(!r||r.status!=='waiting')return {conflict:'该请求已被接单或取消'}
    if(driver.platform_id!==r.platform_id||driver.zone_id!==r.pickup_zone_id)return {conflict:'仅同平台、同上车区域的司机可接单'}
    const {rows:[active]}=await client.query("SELECT match_id FROM sim.interactive_match WHERE driver_id=$1 AND status IN ('matched','in_trip') LIMIT 1",[driverId])
    if(active)return {conflict:'司机已有进行中订单'}
    const {rows:[planned]}=await client.query('SELECT dispatch_match_id FROM sim.dispatch_match WHERE driver_id=$1 LIMIT 1',[driverId])
    if(planned)return {conflict:'该司机正在执行计划订单，请换一位演示司机'}
    const {rows:[m]}=await client.query(`INSERT INTO sim.interactive_match(request_id,driver_id,accepted_at,expected_end_at,status)
      VALUES($1,$2,$3,$3::timestamptz+interval '20 minutes','matched') RETURNING *`,[requestId,driverId,s.simulated_at])
    await client.query("UPDATE sim.interactive_request SET status='matched' WHERE request_id=$1",[requestId])
    return m
  })
  if(result.conflict)return fail(res,result.conflict)
  send(res,result)
}))

interactive.post('/matches/:matchId/complete',route(async(req,res)=>{
  const matchId=id.parse(req.params.matchId),driverId=id.parse(req.body?.driverId)
  const result=await tx(async client=>{
    const s=await state(client)
    const {rows:[m]}=await client.query(`SELECT m.*,r.runtime_epoch,r.dropoff_zone_id FROM sim.interactive_match m
      JOIN sim.interactive_request r USING(request_id) WHERE m.match_id=$1 AND m.driver_id=$2 FOR UPDATE OF m,r`,[matchId,driverId])
    if(!m||Number(m.runtime_epoch)!==Number(s.runtime_epoch))return null
    if(m.status!=='in_trip')return {conflict:'请先开始行程'}
    await client.query("UPDATE sim.interactive_match SET status='completed',ended_at=$2 WHERE match_id=$1",[matchId,s.simulated_at])
    await client.query("UPDATE sim.interactive_request SET status='completed',completed_at=$2 WHERE request_id=$1",[m.request_id,s.simulated_at])
    await client.query('UPDATE sim.interactive_driver_state SET zone_id=$2,updated_at=$3 WHERE driver_id=$1',[driverId,m.dropoff_zone_id,s.simulated_at])
    return {matchId,status:'completed'}
  })
  if(!result)return fail(res,'订单不属于当前时间线',404)
  if(result.conflict)return fail(res,result.conflict)
  send(res,result)
}))

interactive.post('/matches/:matchId/start',route(async(req,res)=>{
  const matchId=id.parse(req.params.matchId),driverId=id.parse(req.body?.driverId)
  const result=await tx(async client=>{
    const s=await state(client)
    const {rows:[m]}=await client.query(`SELECT m.*,r.runtime_epoch FROM sim.interactive_match m
      JOIN sim.interactive_request r USING(request_id) WHERE m.match_id=$1 AND m.driver_id=$2 FOR UPDATE OF m,r`,[matchId,driverId])
    if(!m||Number(m.runtime_epoch)!==Number(s.runtime_epoch))return null
    if(m.status!=='matched')return {conflict:'订单已开始或结束'}
    await client.query("UPDATE sim.interactive_match SET status='in_trip',started_at=$2 WHERE match_id=$1",[matchId,s.simulated_at])
    await client.query("UPDATE sim.interactive_request SET status='in_trip' WHERE request_id=$1",[m.request_id])
    return {matchId,status:'in_trip'}
  })
  if(!result)return fail(res,'订单不属于当前时间线',404)
  if(result.conflict)return fail(res,result.conflict)
  send(res,result)
}))
