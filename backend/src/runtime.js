import { query } from './db.js'
import { invalidateDynamicCache } from './analysis-cache.js'
import {recordCurrentStrategies} from './live-strategy.js'

let ticking=false

export async function syncRuntimeTo(target){
  if(!target)return null
  const [state]=await query('SELECT processed_until FROM sim.dispatch_runtime_state WHERE runtime_id=1')
  const backward=!state || new Date(target).getTime()<new Date(state.processed_until).getTime()
  const [row]=backward
    ? await query('SELECT sim.reset_dispatch_runtime($1::timestamptz) result',[target])
    : await query('SELECT sim.advance_dispatch_runtime($1::timestamptz) result',[target])
  invalidateDynamicCache()
  try{await recordCurrentStrategies()}catch(error){console.error('strategy snapshot failed:',error.message)}
  return row?.result
}

export async function initializeRuntime(){
  const [clock]=await query('SELECT window_start FROM sim.v_project_clock')
  if(!clock)throw new Error('全局模拟时钟尚未初始化，请执行 tlc simulate 或 sql/13_refresh_runtime_support.sql')
  await query(`UPDATE sim.project_clock SET anchor_simulated_at=$1,anchor_real_at=clock_timestamp(),
    clock_state='paused',version=version+1,updated_at=now(),updated_by='backend-startup' WHERE clock_id=1`,[clock.window_start])
  await query('SELECT sim.reset_dispatch_runtime($1::timestamptz)',[clock.window_start])
  invalidateDynamicCache()
}

export function startRuntimeTicker(){
  const timer=setInterval(async()=>{
    if(ticking)return;ticking=true
    try{
      const [clock]=await query("SELECT simulated_at,clock_state,reached_end,window_end FROM sim.v_project_clock")
      if(clock?.clock_state==='running'){
        await syncRuntimeTo(clock.simulated_at)
        if(clock.reached_end)await query(`UPDATE sim.project_clock SET anchor_simulated_at=$1,anchor_real_at=clock_timestamp(),
          clock_state='paused',version=version+1,updated_at=now(),updated_by='runtime-window-end' WHERE clock_id=1`,[clock.window_end])
      }
    }catch(error){console.error('runtime tick failed:',error.message)}finally{ticking=false}
  },1000)
  timer.unref()
  return timer
}

