<script setup>
import { computed, inject, onBeforeUnmount, onMounted, ref } from 'vue'
import { api, apiPost } from '../api'
import { nyLabel } from '../time'

const clock = inject('globalClock')
const items = ref([]), meta = ref({}), error = ref(''), busy = ref(false), autoBusy = ref(false)
const expanded = ref(null)
const latest = computed(() => items.value[0] || null)
const history = computed(() => items.value.slice(1))
const autoOn = computed(() => Boolean(meta.value.auto?.enabled))
const intervalSec = computed(() => meta.value.auto?.intervalSec || 120)

async function load (silent = false) {
  try {
    const r = await api('/ai-stream', { limit: 16 })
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
  <div class="ai-page">
    <section class="ai-hero">
      <div class="ai-hero-copy">
        <small>NYC / REALTIME AI OPERATIONS</small>
        <h1>AI 实时运营解读</h1>
        <p>跟随模拟时钟持续读取供需、撮合与取消快照，生成有数据依据的运营判断。</p>
      </div>
      <div class="ai-hero-clock">
        <span>当前模拟时刻</span>
        <strong>{{ nyLabel(clock.state.clock?.simulated_at) }}</strong>
        <em :class="{ live: clock.state.clock?.clock_state === 'running' }">{{ clock.state.clock?.clock_state === 'running' ? '运行中' : '已暂停' }} · 批次 #{{ clock.state.clock?.simulation_run_id || '—' }}</em>
      </div>
    </section>

    <section class="ai-controls">
      <button class="primary" :disabled="busy" @click="analyze">{{ busy ? '正在生成解读…' : '立即分析当前时刻' }}</button>
      <button class="toggle" :class="{ on: autoOn }" :disabled="autoBusy" @click="toggleAuto">
        <i></i>{{ autoOn ? '自动实时解读已开启' : '开启自动实时解读' }}
      </button>
      <label v-if="autoOn">解读间隔
        <select :value="intervalSec" @change="changeInterval"><option :value="60">60 秒</option><option :value="120">120 秒</option><option :value="300">300 秒</option></select>
      </label>
      <span v-if="autoOn" class="auto-hint">模拟运行时每 {{ intervalSec }} 秒真实时间生成一条，自动消耗 DeepSeek 额度</span>
      <span class="model-tag">{{ meta.model || 'deepseek-chat' }}</span>
    </section>
    <p v-if="meta.auto?.lastError" class="notice">自动解读最近一次失败：{{ meta.auto.lastError }}</p>
    <p v-if="error" class="notice">{{ error }}</p>
    <p v-if="!meta.aiConfigured" class="notice">尚未配置 DEEPSEEK_API_KEY，配置并重启后端后可使用 AI 解读。</p>

    <div v-if="!latest" class="ai-empty">
      <div class="pulse-ring"></div>
      <h2>等待第一条 AI 解读</h2>
      <p>让模拟时钟运行起来，点击“立即分析当前时刻”，或开启自动实时解读。</p>
    </div>

    <template v-else>
      <section class="metrics-strip">
        <article><span>等待请求</span><strong>{{ latest.snapshot.city_totals.waiting_requests }}</strong></article>
        <article><span>可接司机</span><strong>{{ latest.snapshot.city_totals.available_drivers }}</strong></article>
        <article><span>活动行程</span><strong>{{ latest.snapshot.city_totals.active_trips }}</strong></article>
        <article><span>近 2h 完成</span><strong>{{ latest.snapshot.last_2h.completed }}</strong></article>
        <article><span>近 2h 取消</span><strong>{{ latest.snapshot.last_2h.cancelled }}</strong></article>
        <article><span>平均撮合等待</span><strong>{{ latest.snapshot.last_2h.avg_wait_seconds ?? '—' }}<small v-if="latest.snapshot.last_2h.avg_wait_seconds"> 秒</small></strong></article>
      </section>

      <article class="insight-main">
        <header>
          <div><span class="eyebrow">LATEST INSIGHT · #{{ latest.insight_id }}</span><h2>{{ nyLabel(latest.simulated_at) }} 运营态势</h2></div>
          <div class="insight-meta"><span>{{ latest.trigger_kind === 'auto' ? '自动实时' : '手动分析' }}</span><span>{{ latest.model }}</span><span>{{ (latest.elapsed_ms / 1000).toFixed(1) }}s</span></div>
        </header>
        <p class="summary">{{ latest.analysis.summary }}</p>
        <div class="insight-columns">
          <section v-if="latest.analysis.key_findings?.length" class="findings">
            <h3><b>01</b> 关键发现</h3>
            <ul><li v-for="(f, i) in latest.analysis.key_findings" :key="i"><span>{{ String(i + 1).padStart(2, '0') }}</span><p>{{ f }}</p></li></ul>
          </section>
          <section v-if="latest.analysis.actions?.length" class="actions">
            <h3><b>02</b> 建议行动</h3>
            <ol><li v-for="(a, i) in latest.analysis.actions" :key="i">{{ a }}</li></ol>
          </section>
        </div>
        <footer v-if="latest.analysis.caveats?.length"><strong>口径与限制</strong><p v-for="(c, i) in latest.analysis.caveats" :key="i">{{ c }}</p></footer>
      </article>

      <section v-if="history.length" class="history-block">
        <div class="history-title"><h2>解读时间线</h2><span>每条快照均保留当时模拟时刻，不随后续运行改写</span></div>
        <article v-for="item in history" :key="item.insight_id" class="history-item" :class="{ open: expanded === item.insight_id }">
          <button class="history-head" @click="expanded = expanded === item.insight_id ? null : item.insight_id">
            <span class="history-dot"></span>
            <strong>{{ nyLabel(item.simulated_at) }}</strong>
            <small>#{{ item.insight_id }} · {{ item.trigger_kind === 'auto' ? '自动' : '手动' }}</small>
            <p>{{ item.analysis.summary }}</p>
            <i>{{ expanded === item.insight_id ? '−' : '+' }}</i>
          </button>
          <div v-if="expanded === item.insight_id" class="history-detail">
            <section v-if="item.analysis.key_findings?.length"><h4>关键发现</h4><ul><li v-for="f in item.analysis.key_findings" :key="f">{{ f }}</li></ul></section>
            <section v-if="item.analysis.actions?.length"><h4>建议行动</h4><ul><li v-for="a in item.analysis.actions" :key="a">{{ a }}</li></ul></section>
            <small v-for="c in item.analysis.caveats" :key="c">{{ c }}</small>
          </div>
        </article>
      </section>
    </template>
    <p class="ai-disclaimer">AI 内容仅用于教学仿真辅助研判，需人工复核；不会自动执行调度，也不代表 TLC 真实运营事件。</p>
  </div>
</template>

<style scoped>
.ai-page{--ink:#162f36;--muted:#6b7f83;--teal:#2d7b6d;--teal-dark:#1e5a50;--line:#dce5e1;padding-bottom:30px}
.ai-hero{position:relative;overflow:hidden;display:flex;justify-content:space-between;align-items:end;gap:30px;margin:22px 0 18px;padding:30px 34px;border-radius:18px;background:radial-gradient(circle at 85% 10%,rgba(87,174,148,.28),transparent 38%),linear-gradient(120deg,#102f35 0%,#173e40 58%,#1b4b45 100%);color:#f3f8f5;box-shadow:0 16px 40px rgba(20,54,52,.13)}
.ai-hero:after{content:"";position:absolute;right:-50px;bottom:-100px;width:280px;height:280px;border:1px solid rgba(255,255,255,.09);border-radius:50%;box-shadow:0 0 0 42px rgba(255,255,255,.025),0 0 0 90px rgba(255,255,255,.018)}
.ai-hero-copy{position:relative;z-index:1}.ai-hero-copy small{letter-spacing:.18em;color:#8fc9b7;font-size:11px}.ai-hero-copy h1{margin:8px 0 10px;font-size:32px;letter-spacing:.02em}.ai-hero-copy p{margin:0;max-width:590px;color:#bed3ca;font-size:14px;line-height:1.7}
.ai-hero-clock{position:relative;z-index:1;min-width:225px;padding:16px 20px;border:1px solid rgba(255,255,255,.13);border-radius:12px;background:rgba(255,255,255,.055);backdrop-filter:blur(6px)}.ai-hero-clock span{font-size:12px;color:#9ebcb1}.ai-hero-clock strong{display:block;margin:6px 0;font-size:21px}.ai-hero-clock em{font-style:normal;font-size:12px;color:#c3d4cb}.ai-hero-clock em.live{color:#8ce0b8}
.ai-controls{display:flex;align-items:center;gap:12px;flex-wrap:wrap;margin:16px 0 18px}.ai-controls button{border-radius:9px;padding:10px 16px;cursor:pointer;font-size:13px}.ai-controls .primary{border:1px solid var(--teal);background:var(--teal);color:#fff;box-shadow:0 4px 12px rgba(45,123,109,.18)}.ai-controls .primary:hover{background:var(--teal-dark)}.ai-controls button:disabled{opacity:.55;cursor:wait}
.ai-controls .toggle{display:flex;align-items:center;gap:8px;border:1px solid #bdcec6;background:#fff;color:#36564e}.ai-controls .toggle i{width:8px;height:8px;border-radius:50%;background:#a7b8b1}.ai-controls .toggle.on{border-color:#7db9a3;background:#edf7f1;color:#1f6651}.ai-controls .toggle.on i{background:#36a373;box-shadow:0 0 0 4px rgba(54,163,115,.14)}
.ai-controls label{font-size:13px;color:var(--muted)}.ai-controls select{margin-left:6px;padding:7px;border:1px solid var(--line);border-radius:7px;background:#fff}.auto-hint{font-size:12px;color:#8a7250}.model-tag{margin-left:auto;padding:5px 9px;border-radius:6px;background:#eef2ef;color:#637970;font:11px monospace}
.metrics-strip{display:grid;grid-template-columns:repeat(6,1fr);gap:10px;margin:20px 0 16px}.metrics-strip article{padding:15px 16px;border:1px solid var(--line);border-radius:12px;background:#fff}.metrics-strip span{display:block;color:var(--muted);font-size:12px}.metrics-strip strong{display:block;margin-top:7px;color:var(--ink);font-size:26px;font-weight:650}.metrics-strip small{font-size:12px;font-weight:400;color:var(--muted)}
.insight-main{border:1px solid #d5e3dc;border-radius:16px;background:linear-gradient(180deg,#fbfdfb,#f6faf7);box-shadow:0 10px 30px rgba(34,66,53,.06);overflow:hidden}.insight-main>header{display:flex;justify-content:space-between;gap:20px;align-items:start;padding:24px 28px 0}.eyebrow{font-size:10px;letter-spacing:.15em;color:#699383}.insight-main h2{margin:6px 0 0;font-size:22px;color:var(--ink)}.insight-meta{display:flex;gap:6px;flex-wrap:wrap}.insight-meta span{padding:5px 8px;border-radius:6px;background:#e8f0eb;color:#5a7669;font-size:11px;white-space:nowrap}
.summary{margin:20px 28px 24px;padding-left:16px;border-left:3px solid #56a68b;color:#28473e;font-size:16px;line-height:1.9}
.insight-columns{display:grid;grid-template-columns:1.15fr 1fr;gap:0;border-top:1px solid #e0eae3}.insight-columns section{padding:22px 28px}.insight-columns section+section{border-left:1px solid #e0eae3;background:#f0f6f2}.insight-columns h3{display:flex;align-items:center;gap:8px;margin:0 0 15px;color:#31574a;font-size:15px}.insight-columns h3 b{font-size:11px;color:#83a998;font-weight:500}.findings ul{list-style:none;margin:0;padding:0}.findings li{display:flex;gap:11px;margin:0 0 13px}.findings li>span{flex:none;display:grid;place-items:center;width:24px;height:24px;border-radius:7px;background:#e1ede5;color:#54816d;font-size:10px}.findings li p{margin:2px 0 0;color:#4b5f56;font-size:13px;line-height:1.75}.actions ol{margin:0;padding-left:20px}.actions li{margin-bottom:13px;padding-left:5px;color:#3c584b;font-size:13px;line-height:1.75}.actions li::marker{color:#5b9b80;font-weight:700}
.insight-main>footer{padding:16px 28px 20px;border-top:1px solid #e3eae4;background:#f7f7f1}.insight-main>footer strong{color:#8a7952;font-size:12px}.insight-main>footer p{margin:6px 0;color:#837c67;font-size:12px;line-height:1.6}
.history-block{margin-top:28px}.history-title{display:flex;align-items:baseline;gap:14px;margin-bottom:10px}.history-title h2{margin:0;color:var(--ink);font-size:20px}.history-title span{color:var(--muted);font-size:12px}.history-item{border-bottom:1px solid var(--line)}.history-head{display:grid;grid-template-columns:12px 165px 100px 1fr 20px;align-items:center;gap:12px;width:100%;padding:16px 4px;border:none;background:transparent;text-align:left;cursor:pointer}.history-dot{width:7px;height:7px;border-radius:50%;background:#80b5a0}.history-head strong{color:#36534a;font-size:14px}.history-head small{color:#8a9b93;font-size:11px}.history-head p{margin:0;overflow:hidden;text-overflow:ellipsis;white-space:nowrap;color:#6b7b73;font-size:13px}.history-head i{font-style:normal;color:#7f9b8c;font-size:18px}.history-head:hover{background:#f6faf7}.history-item.open{background:#f7faf8}.history-detail{padding:0 24px 18px 205px}.history-detail h4{margin:12px 0 8px;color:#456b5a;font-size:13px}.history-detail ul{margin:0;padding-left:18px;color:#64776c;font-size:13px;line-height:1.8}.history-detail>small{display:block;margin-top:8px;color:#938770;font-size:11px}
.ai-empty{padding:70px 20px;text-align:center;border:1px dashed #c6d8cf;border-radius:16px;background:#f8fbf9}.ai-empty h2{margin:16px 0 8px;color:#3c5e50;font-size:21px}.ai-empty p{color:var(--muted);font-size:13px}.pulse-ring{width:42px;height:42px;margin:auto;border:3px solid #b6d5c6;border-top-color:#3c9677;border-radius:50%;animation:spin 1.4s linear infinite}@keyframes spin{to{transform:rotate(360deg)}}.ai-disclaimer{margin-top:24px;color:#8a9890;font-size:11px;text-align:center}
@media(max-width:1000px){.metrics-strip{grid-template-columns:repeat(3,1fr)}.history-head{grid-template-columns:12px 150px 1fr 20px}.history-head small{display:none}.history-detail{padding-left:20px}}
@media(max-width:760px){.ai-hero{display:block;padding:24px}.ai-hero-clock{margin-top:20px}.insight-columns{grid-template-columns:1fr}.insight-columns section+section{border-left:none;border-top:1px solid #e0eae3}.metrics-strip{grid-template-columns:repeat(2,1fr)}.model-tag{margin-left:0}.history-title span{display:none}}
</style>
