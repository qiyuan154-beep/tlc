import {Router} from 'express'
import {z} from 'zod'
import {readFile} from 'node:fs/promises'
import {query} from './db.js'
import {callDeepSeek,aiConfigured,aiModel} from './deepseek.js'

export const liveStrategy=Router()
const wrap=fn=>(req,res,next)=>Promise.resolve(fn(req,res,next)).catch(next)
let lastBucket=''

const rules={
  demand_gap:{title:'当前等待请求超过可接运力',strategy:'reposition_supply',steps:['核对邻近区域的空闲司机与预计到达时间','仅在预计接驾可接受时扩大邻区派单','5 分钟后复核等待队列与取消数量'],effect:'可能缩短等待；收益须以执行后数据验证',tradeoff:'跨区空驶和邻区运力下降',rollback:'等待未改善或邻区缺口扩大时停止跨区调度',refs:['https://www.nyc.gov/assets/tlc/downloads/pdf/data_dictionary_trip_records_hvfhs.pdf']},
  cancellation_spike:{title:'近两小时取消占比偏高',strategy:'cancel_recovery',steps:['按取消阶段和原因检查订单','优先联系仍在等待的乘客并展示预计接驾时间','核对司机到达延迟后再决定是否补充运力'],effect:'可能减少后续取消；当前取消记录不改写',tradeoff:'客服与调度资源占用',rollback:'投诉或等待继续上升时重新诊断',refs:['https://www.nyc.gov/assets/tlc/downloads/pdf/proposed_amendment_of_wait_time_restrictions_for_hvfhs.pdf']},
  long_wait:{title:'近两小时撮合等待偏长',strategy:'dispatch_radius',steps:['检查同区与邻区可接司机及五分钟内结束行程','小范围调整候选池并观察接驾时间','区分平台与时段后复核等待分布'],effect:'可能降低撮合等待',tradeoff:'接驾距离与空驶时间可能增加',rollback:'接驾时间上升或完成率下降时恢复原候选范围',refs:['https://www.nyc.gov/assets/tlc/downloads/pdf/proposed_amendment_of_wait_time_restrictions_for_hvfhs.pdf']},
  supply_surplus:{title:'近两小时运力相对需求过剩',strategy:'driver_incentive',steps:['暂停该区域新增司机激励','检查相邻区域是否存在真实等待队列','建议司机自愿转移，记录转移前后空驶'],effect:'可能减少无效待命',tradeoff:'转移可能造成原区域后续供给不足',rollback:'本区等待请求重新增长时撤回转移建议',refs:[]},
  incident_demand_surge:{title:'预置需求激增情景',strategy:'surge_dispatch',steps:['确认等待队列是否同步增长','从相邻低缺口区域调入可接司机并限制接驾距离','按五分钟窗口复核等待和取消'],effect:'可能缓解局部等待；仅为情景推演',tradeoff:'邻区供给与空驶成本',rollback:'邻区缺口扩大或本区等待未下降时回退',refs:[]},
  incident_supply_shortage:{title:'预置司机短缺情景',strategy:'supply_recovery',steps:['核对在线司机与即将结束行程','优先安排可在五分钟内接驾的司机','扩大范围前比较预计接驾时间'],effect:'可能改善接单率；效果需后验验证',tradeoff:'司机空驶和跨区覆盖',rollback:'接驾时间恶化时缩小候选范围',refs:[]},
  incident_oversupply:{title:'预置运力过剩情景',strategy:'surplus_control',steps:['暂停新增司机激励','观察等待队列与已完成订单','允许司机自愿转往相邻缺口区'],effect:'可能降低无效待命；仅为情景推演',tradeoff:'过早撤离可能造成突发短缺',rollback:'等待队列增长时停止转移',refs:[]},
  incident_weather_delay:{title:'预置天气延迟情景',strategy:'eta_adjustment',steps:['检查行程时长与预计结束时间偏差','向等待乘客展示更保守的接驾预估','降低远距离派单并保护司机安全'],effect:'可能降低预估误差与超时取消',tradeoff:'保守 ETA 可能抑制下单',rollback:'行程时长恢复常态后撤回调整',refs:[]},
  incident_event_release:{title:'预置活动散场情景',strategy:'event_staging',steps:['观察散场区域连续五分钟的请求增量','分批引导邻区空闲司机进入候选池','避免一批司机同时涌入同一上车区'],effect:'可能缩短集中等待',tradeoff:'周边区域供给下降',rollback:'散场需求回落时结束临时引导',refs:[]},
  incident_airport_queue:{title:'预置机场排队情景',strategy:'airport_queue',steps:['检查机场区域等待与司机待命数量','优先使用符合机场规则的候车资源','比较出发与到达方向的空驶压力'],effect:'可能改善机场队列；不替代机场实际管理规则',tradeoff:'司机排队时间和跨区空驶',rollback:'机场等待恢复时停止额外调入',refs:[]},
  incident_road_disruption:{title:'预置道路受阻情景',strategy:'route_risk',steps:['比较受影响区域的行程时长和接驾延误','暂缓远距离派单并提示 ETA 不确定性','观察邻近区域需求转移'],effect:'可能减少超时接驾',tradeoff:'候选池缩小可能降低撮合率',rollback:'路况恢复且等待下降后撤回',refs:[]}
}

export function detectSignals(row){
  const waiting=Number(row.waiting_requests||0),available=Number(row.available_drivers||0)
  const finished=Number(row.finished||0),cancelled=Number(row.cancelled||0),avg=Number(row.avg_wait_seconds||0)
  const found=[]
  const supplyLabel=row.incident_types?.length?'SCENARIO_INJECTED':'OBSERVED_SYNTHETIC'
  if(waiting>=2&&waiting>available)found.push(['demand_gap',Math.min(5,2+waiting-available),supplyLabel])
  if(finished>=5&&cancelled>=2&&cancelled/finished>=.25)found.push(['cancellation_spike',4,'OBSERVED_SYNTHETIC'])
  if(finished>=3&&avg>=600)found.push(['long_wait',3,'OBSERVED_SYNTHETIC'])
  if(available>=10&&waiting===0&&finished>=2)found.push(['supply_surplus',2,supplyLabel])
  for(const type of row.incident_types||[])if(rules[`incident_${type}`])found.push([`incident_${type}`,3,'SCENARIO_INJECTED'])
  return found
}

export async function recordCurrentStrategies({force=false}={}){
  const [clock]=await query(`SELECT c.simulation_run_id,c.simulated_at,r.run_key,s.runtime_epoch
    FROM sim.v_project_clock c JOIN sim.simulation_run r USING(simulation_run_id)
    JOIN sim.dispatch_runtime_state s USING(simulation_run_id) WHERE s.runtime_id=1`)
  if(!clock)return {inserted:0,reason:'no_clock'}
  const bucket=new Date(Math.floor(new Date(clock.simulated_at).getTime()/300000)*300000).toISOString()
  const key=`${clock.simulation_run_id}:${clock.runtime_epoch}:${bucket}`
  if(!force&&key===lastBucket)return {inserted:0,reason:'same_bucket'}
  const [zones,recent,incidents,manualRequests,manualDrivers,zoneNames]=await Promise.all([
    query('SELECT * FROM sim.v_zone_dynamic_state'),
    query(`SELECT pickup_zone_id,count(*) finished,count(*) FILTER(WHERE status='cancelled') cancelled,
      round(avg(extract(epoch FROM matched_at-requested_at)) FILTER(WHERE matched_at IS NOT NULL),1) avg_wait_seconds
      FROM sim.simulated_trip WHERE simulation_run_id=$1 AND actual_end_at>$2::timestamptz-interval '2 hours'
        AND actual_end_at<=$2 GROUP BY pickup_zone_id`,[clock.simulation_run_id,clock.simulated_at]),
    query(`SELECT zone_id,array_agg(DISTINCT incident_type) incident_types FROM sim.dynamic_incident
      WHERE simulation_run_id=$1 AND starts_at<=$2 AND ends_at>$2 GROUP BY zone_id`,
      [clock.simulation_run_id,clock.simulated_at]),
    query(`SELECT pickup_zone_id zone_id,count(*)::int waiting FROM sim.interactive_request
      WHERE simulation_run_id=$1 AND runtime_epoch=$2 AND status='waiting' GROUP BY pickup_zone_id`,
      [clock.simulation_run_id,clock.runtime_epoch]),
    query(`SELECT d.zone_id,count(*)::int available FROM sim.interactive_driver_state d
      WHERE d.simulation_run_id=$1 AND d.runtime_epoch=$2 AND d.online
        AND NOT EXISTS(SELECT 1 FROM sim.interactive_match m WHERE m.driver_id=d.driver_id AND m.status IN ('matched','in_trip'))
        AND NOT EXISTS(SELECT 1 FROM sim.dispatch_match m WHERE m.driver_id=d.driver_id)
        AND NOT EXISTS(SELECT 1 FROM sim.v_driver_live_state v WHERE v.driver_id=d.driver_id AND v.available_for_offer)
      GROUP BY d.zone_id`,[clock.simulation_run_id,clock.runtime_epoch]),
    query('SELECT zone_id,zone_name FROM core.taxi_zone')
  ])
  const byZone=new Map(recent.map(x=>[Number(x.pickup_zone_id),x]))
  const incidentByZone=new Map(incidents.map(x=>[Number(x.zone_id),x.incident_types]))
  const manualWaiting=new Map(manualRequests.map(x=>[Number(x.zone_id),Number(x.waiting)]))
  const manualAvailable=new Map(manualDrivers.map(x=>[Number(x.zone_id),Number(x.available)]))
  const stateByZone=new Map(zones.map(x=>[Number(x.zone_id),x]))
  const candidates=[]
  for(const zone of zoneNames){
    const id=Number(zone.zone_id),state=stateByZone.get(id)||{}
    const data={...zone,...state,...(byZone.get(id)||{}),incident_types:incidentByZone.get(id)||[],
      manual_waiting_requests:manualWaiting.get(id)||0,manual_available_drivers:manualAvailable.get(id)||0,
      waiting_requests:Number(state.waiting_requests||0)+(manualWaiting.get(id)||0),
      available_drivers:Number(state.available_drivers||0)+(manualAvailable.get(id)||0)}
    for(const [signal,severity,signalClass] of detectSignals(data))candidates.push({data,signal,severity,signalClass})
  }
  candidates.sort((a,b)=>b.severity-a.severity||Number(b.data.waiting_requests)-Number(a.data.waiting_requests))
  let inserted=0
  for(const {data,signal,severity,signalClass} of candidates.slice(0,20)){
    const rule=rules[signal]
    const evidence={source:'sim runtime snapshot + interactive current epoch',window_minutes:120,
      manual_waiting_requests:data.manual_waiting_requests,manual_available_drivers:data.manual_available_drivers,
      waiting_requests:Number(data.waiting_requests||0),
      available_drivers:Number(data.available_drivers||0),active_trips:Number(data.active_trips||0),
      finished:Number(data.finished||0),cancelled:Number(data.cancelled||0),
      avg_wait_seconds:data.avg_wait_seconds==null?null:Number(data.avg_wait_seconds),
      active_incidents:data.active_incidents||null,incident_types:data.incident_types,
      demand_multiplier:Number(data.demand_multiplier||1),
      supply_multiplier:Number(data.supply_multiplier||1)}
    const rows=await query(`INSERT INTO analytics.live_strategy_case
      (simulation_run_id,simulation_run_key,runtime_epoch,observed_at,bucket_at,zone_id,zone_name,signal_code,
       signal_class,severity,strategy_code,title,evidence,action_steps,expected_effect,tradeoff,rollback_condition,source_refs)
      VALUES($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12,$13::jsonb,$14::jsonb,$15,$16,$17,$18::jsonb)
      ON CONFLICT(simulation_run_id,runtime_epoch,bucket_at,zone_id,signal_code) DO NOTHING RETURNING case_id`,
      [clock.simulation_run_id,clock.run_key,clock.runtime_epoch,clock.simulated_at,bucket,data.zone_id,data.zone_name,
       signal,signalClass,severity,rule.strategy,rule.title,JSON.stringify(evidence),JSON.stringify(rule.steps),
       rule.effect,rule.tradeoff,rule.rollback,JSON.stringify(rule.refs)])
    inserted+=rows.length
  }
  lastBucket=key
  return {inserted,candidates:candidates.length,bucket_at:bucket}
}

liveStrategy.get('/cases',wrap(async(req,res)=>{
  const limit=z.coerce.number().int().min(1).max(100).default(30).parse(req.query.limit)
  const zoneId=req.query.zoneId?z.coerce.number().int().min(1).max(265).parse(req.query.zoneId):null
  const rows=await query(`SELECT * FROM analytics.live_strategy_case
    WHERE ($1::smallint IS NULL OR zone_id=$1) ORDER BY created_at DESC,case_id DESC LIMIT $2`,[zoneId,limit])
  res.json({data:rows,meta:{retention:'persistent across clock rewind and backend restart',dataClass:'SYNTHETIC_OR_SCENARIO_EXPLICIT'}})
}))

liveStrategy.post('/analyze',wrap(async(_req,res)=>{
  const result=await recordCurrentStrategies({force:true})
  res.json({data:result})
}))

liveStrategy.patch('/cases/:id',wrap(async(req,res)=>{
  const id=z.coerce.number().int().positive().parse(req.params.id)
  const body=z.object({status:z.enum(['proposed','reviewed','applied','dismissed']),note:z.string().max(1000).default('')}).parse(req.body)
  const rows=await query(`UPDATE analytics.live_strategy_case SET review_status=$2,review_note=$3,reviewed_at=now()
    WHERE case_id=$1 RETURNING case_id,review_status,review_note,reviewed_at`,[id,body.status,body.note])
  if(!rows.length)return res.status(404).json({error:{message:'策略记录不存在'}})
  res.json({data:rows[0]})
}))

liveStrategy.post('/cases/:id/followup',wrap(async(req,res)=>{
  const id=z.coerce.number().int().positive().parse(req.params.id)
  const [item]=await query('SELECT * FROM analytics.live_strategy_case WHERE case_id=$1',[id])
  if(!item)return res.status(404).json({error:{message:'策略记录不存在'}})
  const [clock]=await query(`SELECT c.simulation_run_id,c.simulated_at,s.runtime_epoch FROM sim.v_project_clock c
    JOIN sim.dispatch_runtime_state s USING(simulation_run_id) WHERE s.runtime_id=1`)
  if(Number(clock.simulation_run_id)!==Number(item.simulation_run_id)||Number(clock.runtime_epoch)!==Number(item.runtime_epoch))
    return res.status(409).json({error:{message:'该案例属于旧运行代次，无法用当前回放队列做效果回访'}})
  const minutes=(new Date(clock.simulated_at)-new Date(item.observed_at))/60000
  if(minutes<30)return res.status(409).json({error:{message:'模拟时间至少推进 30 分钟后才能记录回访'}})
  const [result]=await query(`SELECT count(*)::int finished,count(*) FILTER(WHERE status='completed')::int completed,
    count(*) FILTER(WHERE status='cancelled')::int cancelled,
    round(avg(extract(epoch FROM matched_at-requested_at)) FILTER(WHERE matched_at IS NOT NULL),1) avg_wait_seconds
    FROM sim.simulated_trip WHERE simulation_run_id=$1 AND pickup_zone_id=$2
      AND actual_end_at>$3 AND actual_end_at<=least($4::timestamptz,$3::timestamptz+interval '2 hours')`,
    [item.simulation_run_id,item.zone_id,item.observed_at,clock.simulated_at])
  const followup={window_start:item.observed_at,window_end:new Date(Math.min(new Date(clock.simulated_at).getTime(),new Date(item.observed_at).getTime()+7200000)).toISOString(),
    observed_minutes:Math.min(minutes,120),...result,interpretation:'描述性后续快照；不能据此认定策略造成变化'}
  const [saved]=await query(`UPDATE analytics.live_strategy_case SET followup=$2::jsonb,followup_recorded_at=now()
    WHERE case_id=$1 RETURNING *`,[id,JSON.stringify(followup)])
  res.json({data:saved})
}))

liveStrategy.post('/cases/:id/ai',wrap(async(req,res)=>{
  const id=z.coerce.number().int().positive().parse(req.params.id)
  const [item]=await query('SELECT * FROM analytics.live_strategy_case WHERE case_id=$1',[id])
  if(!item)return res.status(404).json({error:{message:'策略记录不存在'}})
  if(!aiConfigured())return res.status(503).json({error:{message:'请在 .env 配置 DEEPSEEK_API_KEY 后重启后端'}})
  const sourceFiles= item.signal_code==='long_wait'
    ? ['dictionaries/hvfhs_trip_data_dictionary_2025.txt','policy/fhv_wait_time_rules_2025_01.txt']
      : ['dictionaries/hvfhs_trip_data_dictionary_2025.txt']
  const references=[]
  for(const name of sourceFiles){
    const content=await readFile(new URL(`../../data/knowledge_sources/text/${name}`,import.meta.url),'utf8').catch(()=>null)
    if(content)references.push({file:name,excerpt:content.slice(0,1800)})
  }
  let payload
  try{
    payload=await callDeepSeek({
      systemPrompt:'你是网约车运营分析助手。仅根据给出的合成数据与官方材料摘录写 JSON。不得伪称真实平台事件，不得编造收益、引文、政策生效日期或因果关系。JSON 格式：{"summary":"...","actions":["..."],"caveats":["..."]}。',
      userPayload:{case_id:id,observed_at:item.observed_at,signal_class:item.signal_class,
        title:item.title,evidence:item.evidence,rule_actions:item.action_steps,official_excerpts:references},
      maxTokens:1200,timeoutMs:60000
    })
  }catch(error){return res.status(error.status||502).json({error:{message:`AI 生成失败：${error.message}`}})}
  const [saved]=await query(`UPDATE analytics.live_strategy_case SET ai_analysis=$2::jsonb,model_name=$3,
    ai_generated_at=now(),source_refs=$4::jsonb WHERE case_id=$1 RETURNING *`,
    [id,JSON.stringify(payload),aiModel(),JSON.stringify(item.source_refs)])
  res.json({data:saved,meta:{notice:'AI 是待人工复核的解释，不改变规则判断或模拟数据'}})
}))

// AI 实时综合解读：不依赖预置规则卡片，直接把当前模拟时刻的运营快照发给模型。
// 快照来自合成运行时与预置事件，元信息中明确标注，不冒充 TLC 真实事件。
liveStrategy.post('/ai-current',wrap(async(_req,res)=>{
  if(!aiConfigured())return res.status(503).json({error:{message:'请在 .env 配置 DEEPSEEK_API_KEY 后重启后端；规则案例不依赖 AI，仍可正常使用'}})
  const [clock]=await query(`SELECT c.simulation_run_id,c.simulated_at,s.runtime_epoch FROM sim.v_project_clock c
    JOIN sim.dispatch_runtime_state s USING(simulation_run_id) WHERE s.runtime_id=1`)
  if(!clock)return res.status(409).json({error:{message:'模拟运行时尚未初始化'}})
  const [totals,zones,recent,incidents,manual]=await Promise.all([
    query(`SELECT coalesce(sum(waiting_requests),0)::int waiting_requests,coalesce(sum(available_drivers),0)::int available_drivers,
      coalesce(sum(finishing_drivers),0)::int finishing_drivers,coalesce(sum(active_trips),0)::int active_trips
      FROM sim.v_zone_dynamic_state`),
    query(`SELECT d.zone_id,z.zone_name,z.borough,d.waiting_requests,d.available_drivers,d.finishing_drivers,d.active_trips
      FROM sim.v_zone_dynamic_state d JOIN core.taxi_zone z ON z.zone_id=d.zone_id
      WHERE d.waiting_requests>0 OR d.active_trips>0 OR d.available_drivers>0
      ORDER BY d.waiting_requests DESC,d.active_trips DESC LIMIT 10`),
    query(`SELECT count(*)::int finished,count(*) FILTER(WHERE status='completed')::int completed,
      count(*) FILTER(WHERE status='cancelled')::int cancelled,count(*) FILTER(WHERE status='unassigned')::int unassigned,
      round(avg(extract(epoch FROM matched_at-requested_at)) FILTER(WHERE matched_at IS NOT NULL),1) avg_wait_seconds
      FROM sim.simulated_trip WHERE simulation_run_id=$1 AND actual_end_at>$2::timestamptz-interval '2 hours' AND actual_end_at<=$2`,
      [clock.simulation_run_id,clock.simulated_at]),
    query(`SELECT i.incident_type,i.title,i.severity,z.zone_name,i.demand_multiplier,i.supply_multiplier,i.travel_time_multiplier
      FROM sim.dynamic_incident i JOIN core.taxi_zone z ON z.zone_id=i.zone_id
      WHERE i.simulation_run_id=$1 AND i.starts_at<=$2 AND i.ends_at>$2 ORDER BY i.severity DESC LIMIT 8`,
      [clock.simulation_run_id,clock.simulated_at]),
    query(`SELECT
      (SELECT count(*)::int FROM sim.interactive_request r WHERE r.simulation_run_id=$1 AND r.runtime_epoch=$2 AND r.status='waiting') manual_waiting,
      (SELECT count(*)::int FROM sim.interactive_driver_state d WHERE d.simulation_run_id=$1 AND d.runtime_epoch=$2 AND d.online) manual_online_drivers`,
      [clock.simulation_run_id,clock.runtime_epoch])
  ])
  const snapshot={
    data_notice:'以下为教学仿真数据（SYNTHETIC）与预置情景（SCENARIO_INJECTED），不是 TLC 真实事件',
    simulated_at:clock.simulated_at,simulation_run_id:clock.simulation_run_id,
    city_totals:{...totals[0],manual_waiting_requests:manual[0].manual_waiting,manual_online_drivers:manual[0].manual_online_drivers},
    last_2h:recent[0],
    top_zones:zones,
    active_scenario_incidents:incidents
  }
  try{
    const analysis=await callDeepSeek({
      systemPrompt:'你是网约车城市运营分析师。输入是某一模拟时刻的运营快照 JSON（教学仿真数据，含预置情景，不是真实平台事件）。请输出 JSON：{"summary":"120-250字整体态势解读，引用快照中的具体数字","key_findings":["3-5条关键发现，每条注明对应数据依据"],"actions":["2-4条可操作的调度/运营建议，注明适用区域与复核时间"],"caveats":["数据口径、合成数据局限、不可外推之处"]}。只依据输入数据，不得编造未出现的数字、真实平台事件或政策结论；预置情景必须说明是演练条件。',
      userPayload:snapshot,maxTokens:1800,timeoutMs:90000
    })
    res.json({data:{analysis,snapshot,model:aiModel(),generated_at:new Date().toISOString(),simulated_at:clock.simulated_at},
      meta:{dataClass:'SYNTHETIC_WITH_SCENARIO',notice:'AI 解读为待人工复核的辅助意见，不自动执行任何策略'}})
  }catch(error){res.status(error.status||502).json({error:{message:`AI 实时分析失败：${error.message}`}})}
}))
