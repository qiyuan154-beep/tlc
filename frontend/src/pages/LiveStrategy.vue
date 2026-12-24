<script setup>
import { computed, inject, onBeforeUnmount, onMounted, ref } from 'vue'
import { api, apiPost } from '../api'
import { nyLabel } from '../time'
import DataBadge from '../components/DataBadge.vue'

const clock = inject('globalClock')
const items = ref([]), meta = ref({}), error = ref(''), busy = ref(false), autoBusy = ref(false)
const expanded = ref(null)
const latest = computed(() => items.value[0] || null)
const history = computed(() => items.value.slice(1))
const autoOn = computed(() => Boolean(meta.value.auto?.enabled))
const intervalSec = computed(() => meta.value.auto?.intervalSec || 120)

const zoneRows = computed(() => {
  if (!latest.value) return []
  const windowZones = latest.value.snapshot.window_top_zones || []
  const currentZones = latest.value.snapshot.top_zones || []
  const ids = [...new Set([...windowZones, ...currentZones].map(zone => zone.zone_id))]
  return ids.map(id => {
    const window = windowZones.find(zone => zone.zone_id === id)
    const current = currentZones.find(zone => zone.zone_id === id)
    return {
      zone_id: id,
      zone_name: (current || window).zone_name,
      borough: (current || window).borough,
      window_requested: window?.requested ?? '—',
      window_completed: window?.completed ?? '—',
      window_cancelled: window?.cancelled ?? '—',
      current_waiting: current?.waiting_requests ?? '—',
      current_available: current?.available_drivers ?? '—',
      current_active: current?.active_trips ?? '—'
    }
  }).sort((a, b) => Number(b.current_waiting === '—' ? -1 : b.current_waiting) - Number(a.current_waiting === '—' ? -1 : a.current_waiting)
    || Number(b.window_completed === '—' ? -1 : b.window_completed) - Number(a.window_completed === '—' ? -1 : a.window_completed))
})

function summaryOf (item) {
  return String(item?.analysis?.summary || '').replace(/本快照为教学仿真数据\s*[（(]SYNTHETIC[）)]\s*并含预置情景\s*[（(]SCENARIO_INJECTED[）)]\s*[，,]?\s*非真实平台事件[。！]?\s*/g, '').trim()
}
function analysisRows (item) {
  const analysis = item?.analysis || {}
  const rows = [
    ...(analysis.window_analysis || []).map(row => ({ ...row, scope: '过去 2 小时' })),
    ...(analysis.current_analysis || []).map(row => ({ ...row, scope: '当前切面' }))
  ]
  if (rows.length) return rows
  return (analysis.key_findings || []).map(finding => ({ scope: '综合', dimension: '关键发现', finding, evidence: '历史记录未单列依据' }))
}
function actionRows (item) {
  return (item?.analysis?.actions || []).map((action, index) => typeof action === 'string'
    ? { priority: index + 1, target: '综合调度', action, review_after: '按原建议复核' }
    : action)
}
function windowStart (item) {
  return item.snapshot.analysis_window?.start || new Date(new Date(item.simulated_at).getTime() - 2 * 60 * 60 * 1000)
}
function waitText (value) {
  return value === null || value === undefined ? '—' : `${Number(value).toFixed(1)} 秒`
}

async function load (silent = false) {
  try {
    const r = await api('/live-strategy/ai-stream', { limit: 16 })
    items.value = r.data
    meta.value = r.meta || {}
    error.value = ''
  } catch (e) { if (!silent) error.value = e.message }
}
async function analyze () {
  busy.value = true; error.value = ''
  try { await apiPost('/live-strategy/ai-current'); await load(true) }
  catch (e) { error.value = e.message }
  finally { busy.value = false }
}
async function toggleAuto () {
  autoBusy.value = true; error.value = ''
  try { meta.value.auto = (await apiPost('/live-strategy/ai-auto', { enabled: !autoOn.value, intervalSec: intervalSec.value })).data }
  catch (e) { error.value = e.message }
  finally { autoBusy.value = false }
}
async function changeInterval (event) {
  const value = Number(event.target.value)
  try { meta.value.auto = (await apiPost('/live-strategy/ai-auto', { enabled: autoOn.value, intervalSec: value })).data }
  catch (e) { error.value = e.message }
}
let timer
onMounted(async () => { await load(); timer = setInterval(() => load(true), 5000) })
onBeforeUnmount(() => clearInterval(timer))
</script>

<template>
  <div>
    <div class="page-note">每次分析覆盖当前模拟时刻向前 2 小时，并单独核对当前供需切面；时段数据按 30 分钟分段展示。</div>
    <section class="strategy-header">
      <div><small>NYC / LIVE AI ANALYSIS</small><h1>实时策略分析</h1><p>同时解读过去 2 小时的运营变化与当前供需状态，再给出对应行动建议。</p></div>
      <div class="strategy-now"><span>项目模拟时刻</span><strong>{{ nyLabel(clock.state.clock?.simulated_at) }}</strong><small>当前批次 #{{ clock.state.clock?.simulation_run_id || '—' }}</small></div>
    </section>

    <div class="toolbar">
      <button :disabled="busy" @click="analyze">{{ busy ? '正在生成双维度解读（通常 5–30 秒）…' : '分析过去 2 小时与当前切面' }}</button>
      <button :class="{ active: autoOn }" :disabled="autoBusy" @click="toggleAuto">{{ autoOn ? '停止自动解读' : '开启自动解读' }}</button>
      <label>间隔 <select :value="intervalSec" @change="changeInterval"><option :value="60">60 秒</option><option :value="120">120 秒</option><option :value="300">300 秒</option></select></label>
      <span class="toolbar-time">{{ meta.model || 'deepseek-chat' }} · 每 5 秒刷新列表</span>
      <DataBadge kind="SYNTHETIC" />
    </div>
    <p v-if="error" class="notice">{{ error }}</p>
    <p v-if="meta.auto?.lastError" class="notice">最近一次自动解读失败：{{ meta.auto.lastError }}</p>
    <p v-if="autoOn" class="notice">自动解读已开启：模拟运行时每 {{ intervalSec }} 秒真实时间调用一次 DeepSeek，会持续消耗 API 额度。</p>

    <template v-if="latest">
      <div class="kpis compact-kpis">
        <article><span>当前等待请求</span><strong>{{ latest.snapshot.city_totals.waiting_requests }}</strong></article>
        <article><span>当前可接司机</span><strong>{{ latest.snapshot.city_totals.available_drivers }}</strong></article>
        <article><span>当前活动行程</span><strong>{{ latest.snapshot.city_totals.active_trips }}</strong></article>
        <article><span>近 2 小时完成</span><strong>{{ latest.snapshot.last_2h.completed }}</strong></article>
        <article><span>近 2 小时取消</span><strong>{{ latest.snapshot.last_2h.cancelled }}</strong></article>
        <article><span>近 2 小时平均撮合等待</span><strong>{{ latest.snapshot.last_2h.avg_wait_seconds ?? '—' }}</strong><small v-if="latest.snapshot.last_2h.avg_wait_seconds != null">秒</small></article>
      </div>

      <article class="card window-card">
        <div class="card-title"><div><h2>运营数据对照</h2><p>{{ nyLabel(windowStart(latest)) }} — {{ nyLabel(latest.simulated_at) }}，对照过去 2 小时与当前切面。</p></div></div>
        <section class="table-section">
          <h3>过去 2 小时 · 30 分钟分段趋势</h3>
          <div v-if="latest.snapshot.window_trend?.length" class="table-wrap"><table class="data-table trend-table"><thead><tr><th>分段起点</th><th>发起请求</th><th>完成</th><th>取消</th><th>未分配</th><th>平均撮合等待</th></tr></thead><tbody>
            <tr v-for="row in latest.snapshot.window_trend" :key="row.bucket_start"><td>{{ nyLabel(row.bucket_start) }}</td><td>{{ row.requested }}</td><td>{{ row.completed }}</td><td>{{ row.cancelled }}</td><td>{{ row.unassigned }}</td><td>{{ waitText(row.avg_wait_seconds) }}</td></tr>
          </tbody></table></div>
          <div v-else class="empty-inline">这条历史解读未保存分时段数据，请重新生成解读。</div>
        </section>
        <section class="table-section">
          <h3>区域对照 · 时段结果与当前队列</h3>
          <div v-if="zoneRows.length" class="table-wrap"><table class="data-table zone-table"><thead><tr><th>区域</th><th>2 小时请求</th><th>2 小时完成</th><th>2 小时取消</th><th>当前等待</th><th>当前可接司机</th><th>当前活动行程</th></tr></thead><tbody>
            <tr v-for="row in zoneRows" :key="row.zone_id"><td><strong>{{ row.zone_name }}</strong><small class="zone-borough">{{ row.borough }}</small></td><td>{{ row.window_requested }}</td><td>{{ row.window_completed }}</td><td>{{ row.window_cancelled }}</td><td>{{ row.current_waiting }}</td><td>{{ row.current_available }}</td><td>{{ row.current_active }}</td></tr>
          </tbody></table></div>
          <div v-else class="empty-inline">过去 2 小时和当前切面均暂无区域运营记录。</div>
        </section>
      </article>

      <article class="card latest-analysis">
        <div class="card-title"><div><h2>最新 AI 双维度解读 · {{ nyLabel(latest.simulated_at) }}</h2><p>#{{ latest.insight_id }} · {{ latest.trigger_kind === 'auto' ? '自动解读' : '手动解读' }} · {{ latest.model }} · 耗时 {{ (latest.elapsed_ms / 1000).toFixed(1) }} 秒</p></div><DataBadge kind="SYNTHETIC" /></div>
        <p class="analysis-summary">{{ summaryOf(latest) }}</p>
        <section class="table-section">
          <h3>时段与当前切面分析</h3>
          <div class="table-wrap"><table class="data-table ai-analysis-table"><thead><tr><th>分析范围</th><th>观察项</th><th>分析结论</th><th>数据依据</th></tr></thead><tbody>
            <tr v-for="(row, index) in analysisRows(latest)" :key="`${row.scope}-${index}`"><td class="scope-cell">{{ row.scope }}</td><td class="dimension-cell">{{ row.dimension }}</td><td>{{ row.finding }}</td><td class="evidence-cell">{{ row.evidence }}</td></tr>
          </tbody></table></div>
        </section>
        <section class="table-section">
          <h3>建议行动</h3>
          <div class="table-wrap"><table class="data-table action-table"><thead><tr><th>优先级</th><th>适用区域</th><th>建议行动</th><th>复核时间</th></tr></thead><tbody>
            <tr v-for="(row, index) in actionRows(latest)" :key="index"><td><span class="priority-label">P{{ row.priority }}</span></td><td>{{ row.target }}</td><td>{{ row.action }}</td><td>{{ row.review_after }}</td></tr>
          </tbody></table></div>
        </section>
      </article>

      <article class="card">
        <div class="card-title"><div><h2>历史解读记录</h2><p>共保留最近 {{ items.length }} 条；每条记录当时的模拟时刻与数据快照，不随后续运行改写。</p></div></div>
        <div v-if="!history.length" class="empty-inline">暂无更早的解读记录。</div>
        <div v-else class="table-wrap"><table class="analysis-table"><thead><tr><th>模拟时刻</th><th>编号</th><th>来源</th><th>模型</th><th>摘要</th><th>操作</th></tr></thead><tbody>
          <template v-for="item in history" :key="item.insight_id"><tr><td>{{ nyLabel(item.simulated_at) }}</td><td>#{{ item.insight_id }}</td><td>{{ item.trigger_kind === 'auto' ? '自动' : '手动' }}</td><td>{{ item.model }}</td><td class="summary-cell">{{ summaryOf(item) }}</td><td><button class="text-button" @click="expanded = expanded === item.insight_id ? null : item.insight_id">{{ expanded === item.insight_id ? '收起' : '展开' }}</button></td></tr>
            <tr v-if="expanded === item.insight_id"><td colspan="6" class="history-detail">
              <section class="table-section"><h3>时段与当前切面分析</h3><div class="table-wrap"><table class="data-table"><thead><tr><th>分析范围</th><th>观察项</th><th>分析结论</th><th>数据依据</th></tr></thead><tbody><tr v-for="(row, index) in analysisRows(item)" :key="index"><td class="scope-cell">{{ row.scope }}</td><td>{{ row.dimension }}</td><td>{{ row.finding }}</td><td>{{ row.evidence }}</td></tr></tbody></table></div></section>
              <section class="table-section"><h3>建议行动</h3><div class="table-wrap"><table class="data-table"><thead><tr><th>优先级</th><th>适用区域</th><th>建议行动</th><th>复核时间</th></tr></thead><tbody><tr v-for="(row, index) in actionRows(item)" :key="index"><td>P{{ row.priority }}</td><td>{{ row.target }}</td><td>{{ row.action }}</td><td>{{ row.review_after }}</td></tr></tbody></table></div></section>
            </td></tr>
          </template>
        </tbody></table></div>
      </article>
    </template>

    <article v-else class="card empty-analysis"><h2>还没有 AI 解读</h2><p>启动模拟时钟后点击“分析过去 2 小时与当前切面”；如需持续分析，再开启自动解读。</p></article>
  </div>
</template>

<style scoped>
.strategy-header{display:flex;justify-content:space-between;align-items:end;gap:25px;margin:20px 0 24px;border-bottom:1px solid #cbd4d1;padding-bottom:20px}
.strategy-header small{color:#687c83;letter-spacing:.12em}.strategy-header h1{margin:6px 0;font-size:30px;color:#1c3440}.strategy-header p{margin:0;color:#65747a}
.strategy-now{min-width:190px;text-align:right}.strategy-now span,.strategy-now small{display:block}.strategy-now strong{display:block;font-size:20px;margin:5px 0}
.window-card{margin-bottom:18px}.latest-analysis{margin:18px 0}.analysis-summary{margin:16px 0;padding:12px 14px;background:#f5f7f4;border-top:1px solid #dce3df;border-bottom:1px solid #dce3df;color:#263f3a;font-size:14px;line-height:1.75}
.table-section{margin-top:16px}.table-section h3{margin:0 0 8px;color:#29453e;font-size:13px;font-weight:650}.data-table{font-size:12px}.data-table th{padding:10px 9px;font-size:10px}.data-table td{padding:11px 9px;white-space:normal;vertical-align:top;line-height:1.65}.latest-analysis .data-table{min-width:720px}.history-detail .data-table{min-width:640px}
.trend-table td:not(:first-child),.trend-table th:not(:first-child),.zone-table td:not(:first-child),.zone-table th:not(:first-child){text-align:right;white-space:nowrap}.zone-table td:first-child{min-width:180px}.zone-borough{display:block;margin-top:2px;color:#818b90;font-size:10px}
.scope-cell{width:94px;white-space:nowrap!important;color:#285f7d;font-weight:650}.dimension-cell{width:110px;color:#344c53;font-weight:600}.evidence-cell{width:29%;color:#607069}.priority-label{display:inline-block;padding:1px 5px;border:1px solid #9eaaa5;color:#344c53;white-space:nowrap}.action-table td:first-child{width:64px;text-align:center}.action-table td:nth-child(2){width:18%}.action-table td:last-child{width:120px;white-space:nowrap}
.analysis-table td{vertical-align:top}.summary-cell{min-width:340px;max-width:650px;color:#5d6c67;font-size:12px;line-height:1.65}.text-button{padding:0;border:none;background:none;color:#286b85;text-decoration:underline;cursor:pointer;white-space:nowrap}.text-button:focus-visible{outline:2px solid #286b85;outline-offset:3px}.history-detail{background:#f5f7f4;padding:16px 20px}.history-detail .table-section{margin:0 0 14px}
.empty-analysis{padding:45px 20px;text-align:center}.empty-analysis h2{color:#344c53;font-size:20px}.empty-analysis p{color:#728086;font-size:13px}
@media(max-width:800px){.strategy-header{display:block}.strategy-now{text-align:left;margin-top:18px}.summary-cell{min-width:240px}}
</style>
