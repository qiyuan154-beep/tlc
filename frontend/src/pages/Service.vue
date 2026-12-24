<script setup>
import {inject,onMounted,ref} from 'vue'
import {api} from '../api'
import BaseChart from '../components/BaseChart.vue'
import DataBadge from '../components/DataBadge.vue'
import StatePanel from '../components/StatePanel.vue'
import {nyLabel} from '../time'
import {useRemote} from '../composables/useRemote'
const filters=inject('filters'),funnel=ref(null),cancel=ref({stages:[],reasons:[],zones:[],details:[]}),{loading,error,run}=useRemote()
const stageName={before_dispatch:'派单前',after_accept:'接单后',after_arrive:'到达后'}
onMounted(()=>run(async()=>{[funnel.value,cancel.value]=await Promise.all([api('/service/funnel',filters).then(x=>x.data),api('/service/cancellations').then(x=>x.data)])}).catch(()=>{}))
</script>
<template><StatePanel :loading :error :empty="!funnel">
  <div class="page-note">本页查看已保存的离线合成运营档案。取消请求独立生成，不关联真实已完成 Trip；新版模拟按固定种子对每条候选行程随机抽样，数量不会强制凑整，并区分派单前、接单后和到达后三个阶段。</div>
  <div class="kpis"><article><span>全部请求</span><strong>{{Number(funnel.requested).toLocaleString()}}</strong></article><article><span>已完成</span><strong>{{Number(funnel.completed).toLocaleString()}}</strong></article><article><span>已取消</span><strong>{{Number(funnel.cancelled).toLocaleString()}}</strong><small>独立合成请求</small></article><article class="warn"><span>合成取消率</span><strong>{{(Number(funnel.cancel_rate)*100).toFixed(1)}}%</strong><DataBadge kind="SYNTHETIC" /></article></div>
  <div class="grid three">
    <article class="card"><div class="card-title"><div><h2>取消发生阶段</h2><p>识别流失出现在派单链路的哪一步。</p></div></div><BaseChart height="290px" :option="{tooltip:{trigger:'item'},series:[{type:'pie',radius:['40%','68%'],label:{formatter:'{b}\n{c} 单'},data:cancel.stages.map(x=>({name:stageName[x.cancel_stage],value:x.cancelled_count}))}]}" /></article>
    <article class="card"><div class="card-title"><div><h2>取消原因</h2><p>同时显示规模和平均取消耗时。</p></div></div><BaseChart height="290px" :option="{tooltip:{trigger:'axis'},grid:{left:105,right:20,top:8,bottom:25},xAxis:{type:'value'},yAxis:{type:'category',inverse:true,data:cancel.reasons.map(x=>x.cancel_reason)},series:[{type:'bar',data:cancel.reasons.map(x=>x.cancelled_count),itemStyle:{color:'#a65b4f'}}]}" /></article>
    <article class="card"><div class="card-title"><div><h2>取消最多的区域</h2><p>高取消量不等于高取消率，需结合区域订单量。</p></div></div><BaseChart height="290px" :option="{tooltip:{trigger:'axis'},grid:{left:105,right:20,top:8,bottom:25},xAxis:{type:'value'},yAxis:{type:'category',inverse:true,data:cancel.zones.slice(0,10).map(x=>x.zone_name)},series:[{type:'bar',data:cancel.zones.slice(0,10).map(x=>x.cancelled_count),itemStyle:{color:'#b7652d'}}]}" /></article>
  </div>
  <article class="card"><div class="card-title"><div><h2>取消订单明细</h2><p>保留取消时刻、阶段、原因和区域，便于逐单核查。</p></div><DataBadge kind="SYNTHETIC" /></div><div class="table-wrap"><table><thead><tr><th>取消时刻</th><th>阶段</th><th>原因</th><th>区域</th><th>平台</th><th>从请求到取消</th></tr></thead><tbody><tr v-for="c in cancel.details" :key="c.cancellation_detail_id"><td>{{nyLabel(c.cancelled_at)}}</td><td>{{stageName[c.cancel_stage]}}</td><td>{{c.cancel_reason}}</td><td>{{c.zone_name}}</td><td>{{c.platform_name}}</td><td>{{Math.round(c.time_to_cancel_seconds/60)}} 分钟</td></tr></tbody></table></div></article>
</StatePanel></template>

