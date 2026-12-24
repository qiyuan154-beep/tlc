import { query } from './db.js'
import { syncRuntimeTo } from './runtime.js'
import { invalidateDynamicCache } from './analysis-cache.js'

export async function readClock(){
  const [row]=await query(`SELECT clock_id,simulation_run_id,clock_state,speed_multiplier,version,
    simulated_at,window_start,window_end,reached_end,updated_at FROM sim.v_project_clock`)
  if(!row) throw new Error('全局模拟时钟尚未初始化，请执行 sql/11_refresh_dynamic_dispatch.sql')
  return row
}

export async function updateClock({currentTime,state,speedMultiplier}){
  const current=await readClock()
  await query(`UPDATE sim.project_clock c SET
      anchor_simulated_at=CASE
        WHEN coalesce($2,c.clock_state)='running' AND greatest(r.window_start,least(r.window_end,
          coalesce(($1::timestamp AT TIME ZONE 'America/New_York'),$4::timestamptz)))>=r.window_end THEN r.window_start
        ELSE greatest(r.window_start,least(r.window_end,
          coalesce(($1::timestamp AT TIME ZONE 'America/New_York'),$4::timestamptz))) END,
      anchor_real_at=clock_timestamp(),
      clock_state=coalesce($2,c.clock_state),
      speed_multiplier=coalesce($3,c.speed_multiplier),
      version=c.version+1,updated_at=now(),updated_by='api'
    FROM sim.simulation_run r WHERE c.clock_id=1 AND r.simulation_run_id=c.simulation_run_id`,
    [currentTime||null,state||null,speedMultiplier||null,current.simulated_at])
  invalidateDynamicCache()
  const next=await readClock()
  // 定位并暂停：完整分块追平，保证暂停时数据精确对齐目标时刻。
  // 运行：只限量推进，剩余跨度由 ticker 持续追赶，避免请求挂起。
  await syncRuntimeTo(next.simulated_at,{full:state==='paused'})
  return readClock()
}

