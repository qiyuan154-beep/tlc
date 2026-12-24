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
    <div class="page-note">AI 根据当前模拟时刻的供需队列、近两小时撮合与取消记录生成辅助解读。内容仅供人工复核，不会自动执行调度，也不代表 TLC 真实事件。</div>
    <section class="strategy-header">
      <div><small>NYC / LIVE AI ANALYSIS</small><h1>实时策略分析</h1><p>手动分析当前时刻，或让 AI 在模拟运行期间按固定间隔持续解读。</p></div>
      <div class="strategy-now"><span>项目模拟时刻</span><strong>{{ nyLabel(clock.state.clock?.simulated_at) }}</strong><small>当前批次 #{{ clock.state.clock?.simulation_run_id || '—' }}</small></div>
    </section>

    <div class="toolbar">
      <button :disabled="busy" @click="analyze">{{ busy ? '正在生成解读（通常 5–30 秒）…' : '分析当前时刻' }}</button>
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
        <article><span>等待请求</span><strong>{{ latest.snapshot.city_totals.waiting_requests }}</strong></article>
        <article><span>可接司机</span><strong>{{ latest.snapshot.city_totals.available_drivers }}</strong></article>
        <article><span>活动行程</span><strong>{{ latest.snapshot.city_totals.active_trips }}</strong></article>
        <article><span>近 2 小时完成</span><strong>{{ latest.snapshot.last_2h.completed }}</strong></article>
        <article><span>近 2 小时取消</span><strong>{{ latest.snapshot.last_2h.cancelled }}</strong></article>
        <article><span>平均撮合等待</span><strong>{{ latest.snapshot.last_2h.avg_wait_seconds ?? '—' }}</strong><small v-if="latest.snapshot.last_2h.avg_wait_seconds">秒</small></article>
      </div>

      <article class="card latest-analysis">
        <div class="card-title"><div><h2>最新 AI 解读 · {{ nyLabel(latest.simulated_at) }}</h2><p>#{{ latest.insight_id }} · {{ latest.trigger_kind === 'auto' ? '自动解读' : '手动解读' }} · {{ latest.model }} · 耗时 {{ (latest.elapsed_ms / 1000).toFixed(1) }} 秒</p></div><DataBadge kind="SYNTHETIC" /></div>
        <p class="analysis-summary">{{ latest.analysis.summary }}</p>
        <div class="analysis-sections">
          <section v-if="latest.analysis.key_findings?.length"><h3>关键发现</h3><ol><li v-for="finding in latest.analysis.key_findings" :key="finding">{{ finding }}</li></ol></section>
          <section v-if="latest.analysis.actions?.length"><h3>建议行动</h3><ol><li v-for="action in latest.analysis.actions" :key="action">{{ action }}</li></ol></section>
        </div>
        <div v-if="latest.analysis.caveats?.length" class="analysis-caveats"><strong>口径与限制</strong><p v-for="caveat in latest.analysis.caveats" :key="caveat">{{ caveat }}</p></div>
      </article>

      <article class="card">
        <div class="card-title"><div><h2>历史解读记录</h2><p>共保留最近 {{ items.length }} 条；每条记录当时的模拟时刻与数据快照，不随后续运行改写。</p></div></div>
        <div v-if="!history.length" class="empty-inline">暂无更早的解读记录。</div>
        <div v-else class="table-wrap"><table class="analysis-table"><thead><tr><th>模拟时刻</th><th>编号</th><th>来源</th><th>模型</th><th>摘要</th><th>操作</th></tr></thead><tbody>
          <template v-for="item in history" :key="item.insight_id"><tr><td>{{ nyLabel(item.simulated_at) }}</td><td>#{{ item.insight_id }}</td><td>{{ item.trigger_kind === 'auto' ? '自动' : '手动' }}</td><td>{{ item.model }}</td><td class="summary-cell">{{ item.analysis.summary }}</td><td><button class="text-button" @click="expanded = expanded === item.insight_id ? null : item.insight_id">{{ expanded === item.insight_id ? '收起' : '展开' }}</button></td></tr>
            <tr v-if="expanded === item.insight_id"><td colspan="6" class="history-detail"><div class="analysis-sections"><section v-if="item.analysis.key_findings?.length"><h3>关键发现</h3><ol><li v-for="finding in item.analysis.key_findings" :key="finding">{{ finding }}</li></ol></section><section v-if="item.analysis.actions?.length"><h3>建议行动</h3><ol><li v-for="action in item.analysis.actions" :key="action">{{ action }}</li></ol></section></div><small v-for="caveat in item.analysis.caveats" :key="caveat">{{ caveat }}</small></td></tr>
          </template>
        </tbody></table></div>
      </article>
    </template>

    <article v-else class="card empty-analysis"><h2>还没有 AI 解读</h2><p>启动模拟时钟后点击“分析当前时刻”；如需持续分析，再开启自动解读。</p></article>
  </div>
</template>

<style scoped>
.strategy-header{display:flex;justify-content:space-between;align-items:end;gap:25px;margin:20px 0 24px;border-bottom:1px solid #cbd4d1;padding-bottom:20px}
.strategy-header small{color:#687c83;letter-spacing:.12em}.strategy-header h1{margin:6px 0;font-size:30px;color:#1c3440}.strategy-header p{margin:0;color:#65747a}
.strategy-now{min-width:190px;text-align:right}.strategy-now span,.strategy-now small{display:block}.strategy-now strong{display:block;font-size:20px;margin:5px 0}
.latest-analysis{margin:18px 0}.analysis-summary{margin:20px 0;padding:0 0 0 16px;border-left:3px solid #4d806f;color:#263f3a;font-size:15px;line-height:1.85}
.analysis-sections{display:grid;grid-template-columns:1fr 1fr;gap:24px;margin:20px 0}.analysis-sections section{border-top:1px solid #dce3df;padding-top:15px}.analysis-sections h3{margin:0 0 10px;color:#29453e;font-size:15px}.analysis-sections ol{margin:0;padding-left:22px}.analysis-sections li{margin-bottom:10px;padding-left:3px;color:#52645e;font-size:13px;line-height:1.75}
.analysis-caveats{border-top:1px solid #e0e3dc;padding-top:14px;color:#7a725d}.analysis-caveats strong{font-size:12px}.analysis-caveats p{margin:5px 0;font-size:12px;line-height:1.6}
.analysis-table td{vertical-align:top}.summary-cell{min-width:340px;max-width:650px;color:#5d6c67;font-size:12px;line-height:1.65}.text-button{padding:0;border:none;background:none;color:#286b85;text-decoration:underline;cursor:pointer;white-space:nowrap}.history-detail{background:#f5f7f4;padding:16px 20px}.history-detail .analysis-sections{margin:0 0 14px}.history-detail small{display:block;margin-top:5px;color:#7d7868}
.empty-analysis{padding:45px 20px;text-align:center}.empty-analysis h2{color:#344c53;font-size:20px}.empty-analysis p{color:#728086;font-size:13px}
@media(max-width:800px){.strategy-header{display:block}.strategy-now{text-align:left;margin-top:18px}.analysis-sections{grid-template-columns:1fr}.summary-cell{min-width:240px}}
</style>
