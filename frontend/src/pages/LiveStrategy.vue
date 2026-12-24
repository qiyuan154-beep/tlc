<script setup>
import {computed,inject,onBeforeUnmount,onMounted,ref} from 'vue'
import {api,apiPatch,apiPost} from '../api'
import {nyLabel} from '../time'
import BaseChart from '../components/BaseChart.vue'

const clock=inject('globalClock'),cases=ref([]),zones=ref([]),zoneId=ref(''),busy=ref(false),error=ref(''),message=ref('')
const retrieved=ref({})
async function findEvidence(item){
  try{
    const question=/wait|等待|取消/i.test(item.title)?'What are TLC passenger wait time requirements?':
      /driver|司机|运力/i.test(item.title)?'What do TLC documents say about driver pay and utilization?':
      'What do TLC reports say about high volume for-hire trip operations?'
    retrieved.value={...retrieved.value,[item.case_id]:(await api('/rag/search',{q:question})).data.slice(0,3)}
  }catch(e){error.value=e.message}
}
const statusNames={proposed:'待复核',reviewed:'已复核',applied:'已执行（人工标记）',dismissed:'已关闭'}
const current=computed(()=>cases.value.filter(x=>Number(x.simulation_run_id)===Number(clock.state.clock?.simulation_run_id)))
const counts=computed(()=>{const tally={};for(const item of cases.value)tally[item.signal_code]=(tally[item.signal_code]||0)+1;return tally})
const chart=computed(()=>({tooltip:{trigger:'axis'},grid:{left:145,right:20,top:16,bottom:35},xAxis:{type:'value',name:'已保存案例'},yAxis:{type:'category',data:Object.keys(counts.value).slice(0,10),axisLabel:{width:140,overflow:'truncate'}},series:[{type:'bar',data:Object.values(counts.value).slice(0,10),itemStyle:{color:'#37718a'}}]}))
async function load(){try{cases.value=(await api('/live-strategy/cases',{zoneId:zoneId.value,limit:100})).data;error.value=''}catch(e){error.value=e.message}}
async function act(fn){busy.value=true;message.value='';try{const result=await fn();message.value=result||'操作完成';await load()}catch(e){error.value=e.message}finally{busy.value=false}}
const analyze=()=>act(async()=>{const r=await apiPost('/live-strategy/analyze');return `当前时刻新增 ${r.data.inserted} 条案例`})
const ai=item=>act(async()=>{await apiPost(`/live-strategy/cases/${item.case_id}/ai`);return 'AI 解读已保存，请人工复核'})
const review=(item,status)=>act(async()=>{await apiPatch(`/live-strategy/cases/${item.case_id}`,{status,note:status==='dismissed'?'人工关闭':'人工复核'});return '复核状态已保存'})
const followup=item=>act(async()=>{await apiPost(`/live-strategy/cases/${item.case_id}/followup`);return '后续窗口快照已保存；请按描述性结果解读'})
let timer
onMounted(async()=>{await load();try{zones.value=(await api('/meta/filters')).data.zones||[]}catch{}timer=setInterval(load,5000)})
onBeforeUnmount(()=>clearInterval(timer))
</script>

<template>
  <div class="page-note">本页保存的是模拟运行时的策略案例，不会因调节全局时钟或重启后端而清空。案例的“观测”来自合成运营队列；预置事件会单独标明。</div>
  <section class="strategy-header"><div><small>NYC / LIVE DECISION JOURNAL</small><h1>实时策略分析</h1><p>捕捉供需失衡、取消与等待异常，记录证据、处置步骤和人工复核。</p></div><div class="strategy-now"><span>项目模拟时刻</span><strong>{{nyLabel(clock.state.clock?.simulated_at)}}</strong><small>当前批次 #{{clock.state.clock?.simulation_run_id||'—'}}</small></div></section>
  <div class="toolbar"><label>区域 <select v-model="zoneId" @change="load"><option value="">全市</option><option v-for="z in zones" :key="z.zone_id" :value="z.zone_id">{{z.borough}} · {{z.zone_name}}</option></select></label><button :disabled="busy" @click="analyze">分析当前时刻</button><RouterLink to="/live/dispatch">返回动态供需 ↗</RouterLink></div>
  <p v-if="error" class="notice">{{error}}</p><p v-if="message" class="notice">{{message}}</p>
  <div class="strategy-stat-grid"><article><span>当前批次案例</span><strong>{{current.length}}</strong></article><article><span>显示的历史案例</span><strong>{{cases.length}}</strong></article><article><span>待复核</span><strong>{{cases.filter(x=>x.review_status==='proposed').length}}</strong></article><article><span>已关闭</span><strong>{{cases.filter(x=>x.review_status==='dismissed').length}}</strong></article></div>
  <div class="strategy-columns"><article class="card"><div class="card-title"><div><h2>最近案例类型</h2><p>按当前筛选的最近 100 条统计。</p></div></div><BaseChart height="250px" :option="chart" /></article><article class="card"><div class="card-title"><div><h2>分析口径</h2></div></div><p>每五分钟模拟时间最多记录 20 条。触发数据包括当下队列、可接司机、近两小时结束与取消行程。</p><p>预置事件是提前写入的情景，不代表 TLC 真实事故。预期收益是待验证假设；人工标记执行后仍需另做效果回访。</p><p>AI 解读仅在点击时调用 DeepSeek，模型内容不会自动执行策略。</p></article></div>
  <article class="card strategy-list"><div class="card-title"><div><h2>可追溯策略案例</h2><p>保存的快照不会随着模拟时间回拨而改写。</p></div></div>
    <div v-if="!cases.length" class="empty-inline">还没有记录。推进模拟时间，或点击“分析当前时刻”。</div>
    <section v-for="item in cases" :key="item.case_id" class="strategy-record">
      <header><div><small>#{{item.case_id}} · {{nyLabel(item.observed_at)}} · {{item.zone_name}}</small><h3>{{item.title}}</h3></div><div class="record-tags"><span>{{item.signal_class==='SCENARIO_INJECTED'?'预置情景':'合成运行观测'}}</span><span>P{{item.severity}}</span><span>{{statusNames[item.review_status]}}</span></div></header>
      <div class="record-metrics"><span>等待 <b>{{item.evidence.waiting_requests}}</b></span><span>可接司机 <b>{{item.evidence.available_drivers}}</b></span><span>近 2 小时结束 <b>{{item.evidence.finished}}</b></span><span>取消 <b>{{item.evidence.cancelled}}</b></span><span>平均撮合等待 <b>{{item.evidence.avg_wait_seconds??'—'}} 秒</b></span></div>
      <p v-if="item.evidence.active_incidents" class="record-incident">情景：{{item.evidence.active_incidents}} · 需求倍率 {{item.evidence.demand_multiplier}} · 供给倍率 {{item.evidence.supply_multiplier}}</p>
      <ol><li v-for="step in item.action_steps" :key="step">{{step}}</li></ol><p><b>可能效果：</b>{{item.expected_effect}}</p><p><b>资源代价：</b>{{item.tradeoff}}</p><p><b>停止条件：</b>{{item.rollback_condition}}</p>
      <p v-if="item.source_refs?.length">资料来源：<a v-for="url in item.source_refs" :key="url" :href="url" target="_blank" rel="noopener noreferrer">TLC 官方文件 ↗</a></p>
      <div v-if="retrieved[item.case_id]?.length" class="record-ai"><strong>相关官方段落 · 检索证据，需核对适用日期</strong><p v-for="e in retrieved[item.case_id]" :key="e.chunk_id">{{e.title}} 第 {{e.page_number}} 页：{{e.body}} <a :href="e.source_uri" target="_blank" rel="noopener noreferrer">原文 ↗</a></p></div>
      <div v-if="item.ai_analysis" class="record-ai"><strong>DeepSeek 辅助解读 · {{item.model_name}} · 待人工复核</strong><p>{{item.ai_analysis.summary}}</p><ul><li v-for="action in item.ai_analysis.actions" :key="action">{{action}}</li></ul><small v-for="caveat in item.ai_analysis.caveats" :key="caveat">{{caveat}}</small></div>
      <div v-if="item.followup" class="record-ai"><strong>后续运行快照 · {{nyLabel(item.followup.window_end)}}</strong><p>后续 {{Math.round(item.followup.observed_minutes)}} 分钟：结束 {{item.followup.finished}}、完成 {{item.followup.completed}}、取消 {{item.followup.cancelled}}、平均撮合等待 {{item.followup.avg_wait_seconds??'—'}} 秒。</p><small>{{item.followup.interpretation}}</small></div>
      <footer><button @click="findEvidence(item)">检索官方依据</button><button :disabled="busy" @click="ai(item)">生成 AI 解读</button><button :disabled="busy" @click="followup(item)">记录效果回访</button><button :disabled="busy" @click="review(item,'reviewed')">标记已复核</button><button :disabled="busy" @click="review(item,'applied')">人工标记执行</button><button :disabled="busy" @click="review(item,'dismissed')">关闭建议</button></footer>
    </section>
  </article>
</template>

<style scoped>
.strategy-header{display:flex;justify-content:space-between;align-items:end;gap:25px;margin:20px 0 24px;border-bottom:1px solid #cbd4d1;padding-bottom:20px}.strategy-header small{color:#687c83;letter-spacing:.12em}.strategy-header h1{margin:6px 0;font-size:30px;color:#1c3440}.strategy-header p{margin:0;color:#65747a}.strategy-now{min-width:190px;text-align:right}.strategy-now span,.strategy-now small{display:block}.strategy-now strong{display:block;font-size:20px;margin:5px 0}.strategy-stat-grid{display:grid;grid-template-columns:repeat(4,1fr);gap:1px;background:#cbd4d1;margin:20px 0}.strategy-stat-grid article{background:#fff;padding:16px}.strategy-stat-grid span{display:block;color:#6e7c80;font-size:12px}.strategy-stat-grid strong{display:block;font-size:25px;margin-top:5px}.strategy-columns{display:grid;grid-template-columns:1.3fr 1fr;gap:16px;margin:20px 0}.strategy-columns .card p{line-height:1.7;font-size:13px}.strategy-record{border-top:1px solid #d5dcd8;padding:20px 2px}.strategy-record header{display:flex;justify-content:space-between;gap:15px}.strategy-record h3{margin:5px 0 12px;color:#233b46;font-size:18px}.strategy-record small{color:#728086}.record-tags{display:flex;gap:6px;flex-wrap:wrap;align-content:start}.record-tags span{font-size:11px;background:#eef2f0;padding:5px 8px;white-space:nowrap}.record-metrics{display:flex;gap:8px;flex-wrap:wrap}.record-metrics span{background:#f3f5f1;padding:8px 11px;font-size:12px}.strategy-record p{font-size:13px;line-height:1.6}.strategy-record ol{line-height:1.8;padding-left:24px}.strategy-record a{margin-right:12px;color:#276f88}.record-incident{color:#a35e30}.record-ai{border-left:3px solid #4d806f;background:#eef4f1;padding:13px 16px}.record-ai small{display:block;margin-top:5px}.strategy-record footer{display:flex;gap:8px;flex-wrap:wrap;margin-top:14px}.strategy-record footer button{border:1px solid #cbd5d1;background:#fff;padding:7px 11px;color:#234554;cursor:pointer}.strategy-record footer button:disabled{opacity:.5}@media(max-width:800px){.strategy-header{display:block}.strategy-now{text-align:left;margin-top:18px}.strategy-stat-grid{grid-template-columns:repeat(2,1fr)}.strategy-columns{grid-template-columns:1fr}.strategy-record header{display:block}}
</style>
