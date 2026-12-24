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

export async function currentSnapshot () {
  const [clock] = await query(`SELECT c.simulation_run_id,c.simulated_at,s.runtime_epoch FROM sim.v_project_clock c
    JOIN sim.dispatch_runtime_state s USING(simulation_run_id) WHERE s.runtime_id=1`)
  if (!clock) return null
  const [totals, zones, recent, trend, recentZones, incidents, manual] = await Promise.all([
    query(`SELECT coalesce(sum(waiting_requests),0)::int waiting_requests,coalesce(sum(available_drivers),0)::int available_drivers,
      coalesce(sum(finishing_drivers),0)::int finishing_drivers,coalesce(sum(active_trips),0)::int active_trips
      FROM sim.v_zone_dynamic_state`),
    query(`SELECT d.zone_id,z.zone_name,z.borough,d.waiting_requests,d.available_drivers,d.finishing_drivers,d.active_trips
      FROM sim.v_zone_dynamic_state d JOIN core.taxi_zone z ON z.zone_id=d.zone_id
      WHERE d.waiting_requests>0 OR d.active_trips>0 OR d.available_drivers>0
      ORDER BY d.waiting_requests DESC,d.active_trips DESC LIMIT 10`),
    query(`SELECT count(*) FILTER(WHERE requested_at>$2::timestamptz-interval '2 hours' AND requested_at<=$2)::int requested,
      count(*) FILTER(WHERE actual_end_at>$2::timestamptz-interval '2 hours' AND actual_end_at<=$2)::int finished,
      count(*) FILTER(WHERE status='completed' AND actual_end_at>$2::timestamptz-interval '2 hours' AND actual_end_at<=$2)::int completed,
      count(*) FILTER(WHERE status='cancelled' AND actual_end_at>$2::timestamptz-interval '2 hours' AND actual_end_at<=$2)::int cancelled,
      count(*) FILTER(WHERE status='unassigned' AND actual_end_at>$2::timestamptz-interval '2 hours' AND actual_end_at<=$2)::int unassigned,
      round(avg(extract(epoch FROM matched_at-requested_at)) FILTER(WHERE matched_at IS NOT NULL AND actual_end_at>$2::timestamptz-interval '2 hours' AND actual_end_at<=$2),1) avg_wait_seconds
      FROM sim.simulated_trip WHERE simulation_run_id=$1 AND
      ((requested_at>$2::timestamptz-interval '2 hours' AND requested_at<=$2) OR
       (actual_end_at>$2::timestamptz-interval '2 hours' AND actual_end_at<=$2))`,
      [clock.simulation_run_id, clock.simulated_at]),
    query(`WITH buckets AS (
        SELECT ($2::timestamptz-interval '2 hours')+i*interval '30 minutes' bucket_start FROM generate_series(0,3) i
      ), bucket_rows AS (
        SELECT b.bucket_start,t.order_id,t.requested_at,t.matched_at,t.actual_end_at,t.status FROM buckets b
        LEFT JOIN sim.simulated_trip t ON t.simulation_run_id=$1 AND
          ((t.requested_at>b.bucket_start AND t.requested_at<=b.bucket_start+interval '30 minutes') OR
           (t.actual_end_at>b.bucket_start AND t.actual_end_at<=b.bucket_start+interval '30 minutes'))
      )
      SELECT bucket_start,
        count(order_id) FILTER(WHERE requested_at>bucket_start AND requested_at<=bucket_start+interval '30 minutes')::int requested,
        count(order_id) FILTER(WHERE status='completed' AND actual_end_at>bucket_start AND actual_end_at<=bucket_start+interval '30 minutes')::int completed,
        count(order_id) FILTER(WHERE status='cancelled' AND actual_end_at>bucket_start AND actual_end_at<=bucket_start+interval '30 minutes')::int cancelled,
        count(order_id) FILTER(WHERE status='unassigned' AND actual_end_at>bucket_start AND actual_end_at<=bucket_start+interval '30 minutes')::int unassigned,
        round(avg(extract(epoch FROM matched_at-requested_at)) FILTER(WHERE matched_at IS NOT NULL AND actual_end_at>bucket_start AND actual_end_at<=bucket_start+interval '30 minutes'),1) avg_wait_seconds
      FROM bucket_rows GROUP BY bucket_start ORDER BY bucket_start`,
      [clock.simulation_run_id, clock.simulated_at]),
    query(`SELECT t.pickup_zone_id zone_id,z.zone_name,z.borough,
      count(*) FILTER(WHERE t.requested_at>$2::timestamptz-interval '2 hours' AND t.requested_at<=$2)::int requested,
      count(*) FILTER(WHERE t.actual_end_at>$2::timestamptz-interval '2 hours' AND t.actual_end_at<=$2)::int finished,
      count(*) FILTER(WHERE t.status='completed' AND t.actual_end_at>$2::timestamptz-interval '2 hours' AND t.actual_end_at<=$2)::int completed,
      count(*) FILTER(WHERE t.status='cancelled' AND t.actual_end_at>$2::timestamptz-interval '2 hours' AND t.actual_end_at<=$2)::int cancelled,
      round(avg(extract(epoch FROM t.matched_at-t.requested_at)) FILTER(WHERE t.matched_at IS NOT NULL AND t.actual_end_at>$2::timestamptz-interval '2 hours' AND t.actual_end_at<=$2),1) avg_wait_seconds
      FROM sim.simulated_trip t JOIN core.taxi_zone z ON z.zone_id=t.pickup_zone_id
      WHERE t.simulation_run_id=$1 AND
        ((t.requested_at>$2::timestamptz-interval '2 hours' AND t.requested_at<=$2) OR
         (t.actual_end_at>$2::timestamptz-interval '2 hours' AND t.actual_end_at<=$2))
      GROUP BY t.pickup_zone_id,z.zone_name,z.borough
      ORDER BY finished DESC,requested DESC,t.pickup_zone_id LIMIT 10`,
      [clock.simulation_run_id, clock.simulated_at]),
    query(`SELECT i.incident_type,i.title,i.severity,z.zone_name,i.demand_multiplier,i.supply_multiplier,i.travel_time_multiplier,i.starts_at,i.ends_at
      FROM sim.dynamic_incident i JOIN core.taxi_zone z ON z.zone_id=i.zone_id
      WHERE i.simulation_run_id=$1 AND i.starts_at<$2 AND i.ends_at>$2::timestamptz-interval '2 hours'
      ORDER BY i.severity DESC,i.starts_at LIMIT 12`,
      [clock.simulation_run_id, clock.simulated_at]),
    query(`SELECT
      (SELECT count(*)::int FROM sim.interactive_request r WHERE r.simulation_run_id=$1 AND r.runtime_epoch=$2 AND r.status='waiting') manual_waiting,
      (SELECT count(*)::int FROM sim.interactive_driver_state d WHERE d.simulation_run_id=$1 AND d.runtime_epoch=$2 AND d.online) manual_online_drivers`,
      [clock.simulation_run_id, clock.runtime_epoch])
  ])
  const metrics = recent[0]
  return {
    simulated_at: clock.simulated_at,
    simulation_run_id: clock.simulation_run_id,
    analysis_window: {
      start: new Date(clock.simulated_at.getTime() - 2 * 60 * 60 * 1000),
      end: clock.simulated_at,
      duration_minutes: 120,
      bucket_minutes: 30,
      timezone: 'America/New_York'
    },
    city_totals: { ...totals[0], manual_waiting_requests: manual[0].manual_waiting, manual_online_drivers: manual[0].manual_online_drivers },
    last_2h: {
      ...metrics,
      completion_rate: metrics.finished ? metrics.completed / metrics.finished : null,
      cancellation_rate: metrics.finished ? metrics.cancelled / metrics.finished : null
    },
    window_trend: trend,
    window_top_zones: recentZones,
    top_zones: zones,
    active_scenario_incidents: incidents.filter(i => i.starts_at <= clock.simulated_at && i.ends_at > clock.simulated_at),
    window_scenario_incidents: incidents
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
    systemPrompt: '你是网约车城市运营分析师。输入同时包含当前模拟时刻前2小时的运营数据（last_2h、window_trend、window_top_zones、window_scenario_incidents）和当前切面（city_totals、top_zones、active_scenario_incidents）。必须分别分析这两个维度，不得用当前切面代替时段分析。请只输出 JSON：{"summary":"100-180字，综合过去2小时变化和当前状态，不要在开头重复教学仿真或数据免责声明","window_analysis":[{"dimension":"需求/完成/取消/等待/区域/趋势中的一项","finding":"过去2小时的结论，必须体现时段变化或区域差异","evidence":"对应字段和具体数字"}],"current_analysis":[{"dimension":"等待/供给/活动行程/区域/当前事件中的一项","finding":"当前切面的结论","evidence":"对应字段和具体数字"}],"actions":[{"priority":1,"target":"适用区域或全市","action":"可执行的调度或运营建议","review_after":"例如30分钟后"}],"caveats":[]}。window_analysis 输出3-5项，current_analysis 输出2-4项，actions 输出2-4项，priority 为1-5整数。趋势分析必须参考4个30分钟分段，不允许只说当前值；某段为0时如实说明低活动或暂无记录。输入时间戳为 UTC，凡涉及具体钟点或日期必须按 analysis_window.timezone 换算为纽约当地时间，不得把 UTC 小时直接当作纽约钟点。只依据输入数据，不得编造数字或真实平台事件，不要输出未要求的字段。',
    userPayload: snapshot,
    maxTokens: 2400,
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
