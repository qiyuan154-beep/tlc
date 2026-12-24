<script setup>
import {computed,onMounted,ref} from 'vue'
import {api} from '../api'
import BaseChart from '../components/BaseChart.vue'
import DataBadge from '../components/DataBadge.vue'
import StatePanel from '../components/StatePanel.vue'
import {nyLabel} from '../time'
import {useRemote} from '../composables/useRemote'

const diagnostics=ref({anomalies:[],quality:[]}),strategies=ref({summary:[],recommendations:[],evaluations:[]}),dynamicStrategies=ref([])
const minPriority=ref(3),strategy=ref(''),{loading,error,run}=useRemote()
const names={reposition_supply:'跨区补充运力',dispatch_radius:'调整派单半径',driver_incentive:'司机时段激励',cancel_recovery:'取消挽回'}
async function load(){await run(async()=>{[diagnostics.value,strategies.value,dynamicStrategies.value]=await Promise.all([api('/diagnostics').then(x=>x.data),api('/strategies',{minPriority:minPriority.value,strategy:strategy.value||undefined}).then(x=>x.data),api('/dynamic/strategies').then(x=>x.data)])}).catch(()=>{})}
onMounted(load)
const totalRecommendations=computed(()=>strategies.value.summary.reduce((a,x)=>a+Number(x.recommendation_count),0))
const topZones=computed(()=>strategies.value.recommendations.slice(0,50))
const liveStrategies=computed(()=>dynamicStrategies.value.filter(x=>x.incident_status==='active').slice(0,12))
</script>

<template>
  <div class="page-note">策略数据来自小时供需、等待和取消分布的规则情景估计。它适合比较“在哪个时刻、哪个区域、优先做什么”，但不是实际上线后的因果效果。</div>
  <div class="toolbar"><label>最低优先级<select v-model="minPriority" @change="load"><option :value="1">1 级及以上</option><option :value="2">2 级及以上</option><option :value="3">3 级及以上</option><option :value="4">4 级及以上</option><option :value="5">仅 5 级</option></select></label><label>策略类型<select v-model="strategy" @change="load"><option value="">全部策略</option><option v-for="(name,key) in names" :key="key" :value="key">{{name}}</option></select></label><DataBadge kind="SCENARIO_INJECTED" /></div>
  <StatePanel :loading :error :empty="!strategies.summary.length&&!diagnostics.quality.length">
    <div class="kpis">
      <article><span>可分析策略时点</span><strong>{{totalRecommendations.toLocaleString()}}</strong><small>小时 × 区域建议</small></article>
      <article><span>最高优先级建议</span><strong>{{strategies.recommendations.filter(x=>x.priority===5).length}}</strong><small>当前最多展示 500 条明细</small></article>
      <article><span>涉及区域</span><strong>{{new Set(strategies.recommendations.map(x=>x.pickup_zone_id)).size}}</strong><small>按 Taxi Zone 统计</small></article>
      <article><span>数据质量检查</span><strong>{{diagnostics.quality.filter(x=>x.status==='pass').length}} / {{diagnostics.quality.length}}</strong><small>通过项 / 全部项</small></article>
    </div>

    <article class="card live-strategy-panel"><div class="card-title"><div><h2>全局模拟时刻的策略处置单</h2><p>只有预埋事件进入生效时间窗才出现；每条包含步骤、量化收益、监控和回滚条件。</p></div><DataBadge kind="SCENARIO_INJECTED" /></div><div v-if="!liveStrategies.length" class="empty-inline">当前模拟时刻没有事件生效。策略不会为了填满页面而强行出现。</div><div class="strategy-action" v-for="s in liveStrategies" :key="s.incident_strategy_id"><div><b>P{{s.priority}}</b><strong>{{s.zone_name}} · {{s.strategy_title}}</strong><small>{{s.incident_title}} · 置信度 {{Math.round(s.confidence*100)}}%</small></div><ol><li v-for="step in s.action_steps" :key="step">{{step}}</li></ol><p>预计等待 {{(s.expected_wait_change_pct*100).toFixed(1)}}%，完成率 {{(s.expected_completion_change_pct*100).toFixed(1)}}%，需要司机资源 {{s.estimated_driver_minutes}} 分钟</p><p>监控：{{s.monitoring_metric}}；阈值 {{s.trigger_threshold}}</p><p class="rollback">回滚：{{s.rollback_condition}}</p></div></article>

    <div class="strategy-grid"><div class="strategy-tile" v-for="s in strategies.summary" :key="s.strategy_code"><h3>{{names[s.strategy_code]||s.strategy_code}}</h3><strong>{{Number(s.recommendation_count).toLocaleString()}}</strong><p>预计等待下降 {{s.expected_wait_reduction_pct}}%</p><p>预计完成率提升 {{s.expected_completion_uplift_pct}}%</p><p>额外空驶 {{Number(s.expected_extra_empty_minutes).toLocaleString()}} 分钟</p></div></div>

    <div class="grid two">
      <article class="card"><div class="card-title"><div><h2>策略触发条件分布</h2><p>横轴为供需缺口，纵轴为等待时间；颜色代表策略。</p></div></div><BaseChart :option="{tooltip:{formatter:p=>p.data[3]+'<br>'+p.data[4]+'<br>缺口 '+p.data[0]+' · 等待 '+Math.round(p.data[1]/60)+' 分钟'},xAxis:{type:'value',name:'需求－供给'},yAxis:{type:'value',name:'等待秒数'},series:Object.keys(names).map((key,i)=>({name:names[key],type:'scatter',symbolSize:7,data:strategies.recommendations.filter(x=>x.strategy_code===key).map(x=>[Number(x.demand_trip_count)-Number(x.supply_driver_count),Number(x.avg_wait_seconds||0),x.priority,x.zone_name,nyLabel(x.bucket_at)]),itemStyle:{color:['#356d88','#7d8b54','#b7652d','#8c5f76'][i]}}))}" /></article>
      <article class="card"><div class="card-title"><div><h2>不同策略的预期权衡</h2><p>等待下降越高越好；额外空驶越低越好。</p></div></div><BaseChart :option="{tooltip:{trigger:'axis'},legend:{},xAxis:{type:'category',data:strategies.summary.map(x=>names[x.strategy_code])},yAxis:[{type:'value',name:'百分比'},{type:'value',name:'空驶分钟'}],series:[{name:'等待下降%',type:'bar',data:strategies.summary.map(x=>x.expected_wait_reduction_pct),itemStyle:{color:'#356d88'}},{name:'完成率提升%',type:'bar',data:strategies.summary.map(x=>x.expected_completion_uplift_pct),itemStyle:{color:'#7d8b54'}},{name:'额外空驶分钟',type:'line',yAxisIndex:1,data:strategies.summary.map(x=>x.expected_extra_empty_minutes),lineStyle:{color:'#b7652d'}}]}" /></article>
    </div>

    <article class="card"><div class="card-title"><div><h2>高优先级策略明细</h2><p>可直接定位到区域和小时，查看证据、预期收益与代价。</p></div><DataBadge kind="SCENARIO_INJECTED" /></div><div class="table-wrap"><table><thead><tr><th>优先级</th><th>时刻</th><th>区域</th><th>策略</th><th>需求</th><th>供给</th><th>等待</th><th>取消占比</th><th>预计等待下降</th><th>预计完成率提升</th><th>额外空驶</th><th>依据</th></tr></thead><tbody><tr v-for="r in strategies.recommendations" :key="r.recommendation_id"><td><b :class="'priority-'+r.priority">{{r.priority}}</b></td><td>{{nyLabel(r.bucket_at)}}</td><td>{{r.borough}} · {{r.zone_name}}</td><td>{{names[r.strategy_code]}}</td><td>{{Number(r.demand_trip_count).toLocaleString()}}</td><td>{{Number(r.supply_driver_count).toLocaleString()}}</td><td>{{Math.round(Number(r.avg_wait_seconds||0)/60)}} 分钟</td><td>{{(Number(r.cancellation_rate||0)*100).toFixed(2)}}%</td><td>{{(Number(r.expected_wait_reduction_pct)*100).toFixed(1)}}%</td><td>{{(Number(r.expected_completion_uplift_pct)*100).toFixed(1)}}%</td><td>{{r.expected_extra_empty_minutes}} 分钟</td><td>{{r.rationale}}</td></tr></tbody></table></div></article>

    <div class="grid equal">
      <article class="card"><div class="card-title"><div><h2>数据质量</h2><p>不通过的检查应先处理，再解读策略。</p></div></div><div class="quality" v-for="q in diagnostics.quality" :key="q.quality_result_id"><b :class="q.status">{{q.status}}</b><span>{{q.check_name}}</span><strong>{{q.failed_rows}} / {{q.checked_rows}}</strong></div></article>
      <article class="card"><div class="card-title"><div><h2>最近异常信号</h2><p>真实衍生与情景异常按来源区分。</p></div></div><div v-if="!diagnostics.anomalies.length" class="empty-inline">当前没有异常记录。</div><div class="anomaly" v-for="a in diagnostics.anomalies" :key="a.anomaly_id"><b :class="a.severity">{{a.severity}}</b><div><strong>{{a.metric_code}} · {{a.scope_key}}</strong><p>{{a.explanation}}</p></div></div></article>
    </div>
  </StatePanel>
</template>

