import { query } from './db.js'
import { invalidateDynamicCache } from './analysis-cache.js'
import {recordCurrentStrategies} from './live-strategy.js'

let ticking=false
let syncing=false

// 单条 advance 语句有 30s statement_timeout；大跨度必须分块，否则
// 一次性推进数月/数年必然超时，且 FOR UPDATE 行锁会拖垮整个运行时。
const CHUNK_MS=6*3600*1000
const MAX_CHUNKS_PER_CALL=4

export async function syncRuntimeTo(target,{full=false}={}){
  if(!target||syncing)return null
  syncing=true
  try{
    const targetMs=new Date(target).getTime()
    let [state]=await query('SELECT processed_until FROM sim.dispatch_runtime_state WHERE runtime_id=1')
    if(!state||targetMs<new Date(state.processed_until).getTime()){
      // reset(NULL) 只清空到窗口起点，不触发函数内部的大跨度 advance。
      await query('SELECT sim.reset_dispatch_runtime(NULL) result')
      ;[state]=await query('SELECT processed_until FROM sim.dispatch_runtime_state WHERE runtime_id=1')
    }
    let cursor=new Date(state.processed_until).getTime()
    let result=null,chunks=0
    while(cursor<targetMs&&(full||chunks<MAX_CHUNKS_PER_CALL)){
      const next=Math.min(cursor+CHUNK_MS,targetMs)
      const [row]=await query('SELECT sim.advance_dispatch_runtime($1::timestamptz) result',[new Date(next).toISOString()])
      result=row?.result
      cursor=next;chunks++
    }
    invalidateDynamicCache()
    try{await recordCurrentStrategies()}catch(error){console.error('strategy snapshot failed:',error.message)}
    return result
  }finally{syncing=false}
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

