import { Router } from 'express'
import { z } from 'zod'
import { query } from './db.js'
import { callDeepSeek, aiConfigured, aiModel } from './deepseek.js'

export const liveStrategy = Router()
const wrap = fn => (req, res, next) => Promise.resolve(fn(req, res, next)).catch(next)

// 自动实时分析运行参数（进程级，重启后端恢复默认关闭，避免无意消耗额度）。
const auto = { enabled: false, intervalSec: 120, running: false, lastAt: 0, lastError: '' }

export async function initLiveStrategyStorage () {
  await query(`CREATE TABLE IF NOT EXISTS analytics.live_ai_insight (
    insight_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    simulation_run_id bigint NOT NULL,
    simulated_at timestamptz NOT NULL,
    trigger_kind text NOT NULL CHECK (trigger_kind IN ('manual','auto')),
    model text NOT NULL,
    snapshot jsonb NOT NULL,
    analysis jsonb NOT NULL,
    elapsed_ms integer NOT NULL DEFAULT 0,
    created_at timestamptz NOT NULL DEFAULT now()
  )`)
  await query('CREATE INDEX IF NOT EXISTS ix_live_ai_insight_time ON analytics.live_ai_insight(insight_id DESC)')
}

async function currentSnapshot () {
  const [clock] = await query(`SELECT c.simulation_run_id,c.simulated_at,s.runtime_epoch FROM sim.v_project_clock c
    JOIN sim.dispatch_runtime_state s USING(simulation_run_id) WHERE s.runtime_id=1`)
  if (!clock) return null
  const [totals, zones, recent, incidents, manual] = await Promise.all([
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
      [clock.simulation_run_id, clock.simulated_at]),
    query(`SELECT i.incident_type,i.title,i.severity,z.zone_name,i.demand_multiplier,i.supply_multiplier,i.travel_time_multiplier
      FROM sim.dynamic_incident i JOIN core.taxi_zone z ON z.zone_id=i.zone_id
      WHERE i.simulation_run_id=$1 AND i.starts_at<=$2 AND i.ends_at>$2 ORDER BY i.severity DESC LIMIT 8`,
      [clock.simulation_run_id, clock.simulated_at]),
    query(`SELECT
      (SELECT count(*)::int FROM sim.interactive_request r WHERE r.simulation_run_id=$1 AND r.runtime_epoch=$2 AND r.status='waiting') manual_waiting,
      (SELECT count(*)::int FROM sim.interactive_driver_state d WHERE d.simulation_run_id=$1 AND d.runtime_epoch=$2 AND d.online) manual_online_drivers`,
      [clock.simulation_run_id, clock.runtime_epoch])
  ])
  return {
    data_notice: '以下为教学仿真数据（SYNTHETIC）与预置情景（SCENARIO_INJECTED），不是 TLC 真实事件',
    simulated_at: clock.simulated_at,
    simulation_run_id: clock.simulation_run_id,
    city_totals: { ...totals[0], manual_waiting_requests: manual[0].manual_waiting, manual_online_drivers: manual[0].manual_online_drivers },
    last_2h: recent[0],
    top_zones: zones,
    active_scenario_incidents: incidents
  }
}

async function generateInsight (triggerKind) {
  if (!aiConfigured()) {
    const err = new Error('请在 .env 配置 DEEPSEEK_API_KEY 后重启后端')
    err.status = 503
    throw err
  }
  const snapshot = await currentSnapshot()
  if (!snapshot) {
    const err = new Error('模拟运行时尚未初始化')
    err.status = 409
    throw err
  }
  const started = Date.now()
  const analysis = await callDeepSeek({
    systemPrompt: '你是网约车城市运营分析师。输入是某一模拟时刻的运营快照 JSON（教学仿真数据，含预置情景，不是真实平台事件）。请输出 JSON：{"summary":"120-250字整体态势解读，引用快照中的具体数字","key_findings":["3-5条关键发现，每条注明对应数据依据"],"actions":["2-4条可操作的调度/运营建议，注明适用区域与复核时间"],"caveats":["数据口径、合成数据局限、不可外推之处"]}。只依据输入数据，不得编造未出现的数字、真实平台事件或政策结论；预置情景必须说明是演练条件。',
    userPayload: snapshot,
    maxTokens: 1800,
    timeoutMs: 90000
  })
  const [saved] = await query(`INSERT INTO analytics.live_ai_insight
    (simulation_run_id,simulated_at,trigger_kind,model,snapshot,analysis,elapsed_ms)
    VALUES($1,$2,$3,$4,$5::jsonb,$6::jsonb,$7) RETURNING *`,
    [snapshot.simulation_run_id, snapshot.simulated_at, triggerKind, aiModel(),
      JSON.stringify(snapshot), JSON.stringify(analysis), Date.now() - started])
  return saved
}

// runtime ticker 每次推进后调用：自动模式按真实时间节流，异步执行，不阻塞撮合。
export function noteRuntimeAdvanced () {
  if (!auto.enabled || auto.running || !aiConfigured()) return
  if (Date.now() - auto.lastAt < auto.intervalSec * 1000) return
  auto.lastAt = Date.now()
  auto.running = true
  auto.lastError = ''
  generateInsight('auto')
    .catch(error => { auto.lastError = error.message; console.error('auto AI insight failed:', error.message) })
    .finally(() => { auto.running = false })
}

liveStrategy.post('/ai-current', wrap(async (_req, res) => {
  try {
    const saved = await generateInsight('manual')
    res.json({ data: saved, meta: { dataClass: 'SYNTHETIC_WITH_SCENARIO', notice: 'AI 解读为待人工复核的辅助意见，不自动执行任何策略' } })
  } catch (error) {
    res.status(error.status || 502).json({ error: { message: `AI 实时分析失败：${error.message}` } })
  }
}))

liveStrategy.get('/ai-stream', wrap(async (req, res) => {
  const limit = z.coerce.number().int().min(1).max(50).default(12).parse(req.query.limit)
  const rows = await query('SELECT * FROM analytics.live_ai_insight ORDER BY insight_id DESC LIMIT $1', [limit])
  res.json({ data: rows, meta: { auto: { ...auto }, aiConfigured: aiConfigured(), model: aiModel() } })
}))

liveStrategy.post('/ai-auto', wrap(async (req, res) => {
  const body = z.object({ enabled: z.boolean(), intervalSec: z.coerce.number().int().min(60).max(900).optional() }).parse(req.body)
  auto.enabled = body.enabled
  if (body.intervalSec) auto.intervalSec = body.intervalSec
  auto.lastAt = 0
  if (auto.enabled && !aiConfigured()) {
    auto.enabled = false
    return res.status(503).json({ error: { message: '请先在 .env 配置 DEEPSEEK_API_KEY 并重启后端' } })
  }
  res.json({ data: { ...auto } })
}))
