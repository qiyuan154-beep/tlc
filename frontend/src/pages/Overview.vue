<script setup>
import {computed,inject,onMounted,ref} from 'vue'
import {api} from '../api'
import BaseChart from '../components/BaseChart.vue'
import DataBadge from '../components/DataBadge.vue'
import StatePanel from '../components/StatePanel.vue'
import {useRemote} from '../composables/useRemote'
import {focusHour,nyLabel} from '../time'
import DataExplorer from '../components/DataExplorer.vue'

const filters=inject('filters'),data=ref({totals:{},series:[]}),zones=ref([]),{loading,error,run}=useRemote()
onMounted(()=>run(async()=>{[data.value,zones.value]=await Promise.all([api('/overview',filters).then(x=>x.data),api('/zones/metrics',filters).then(x=>x.data)])}).catch(()=>{}))
const fmt=n=>new Intl.NumberFormat('zh-CN',{notation:'compact',maximumFractionDigits:1}).format(n||0)
const peak=computed(()=>data.value.series.reduce((a,x)=>Number(x.trip_count)>Number(a?.trip_count||0)?x:a,null))
const avgHourly=computed(()=>data.value.series.length?data.value.totals.tripCount/data.value.series.length:0)
const locate=params=>{const row=data.value.series[params.dataIndex];if(row)focusHour(filters,row.bucket)}
const heat=computed(()=>{
  const cells=new Map(),days=['周一','周二','周三','周四','周五','周六','周日']
  for(const row of data.value.series){
    const d=new Date(row.bucket)
    const weekday=['Mon','Tue','Wed','Thu','Fri','Sat','Sun'].indexOf(new Intl.DateTimeFormat('en-US',{timeZone:'America/New_York',weekday:'short'}).format(d))
    const hour=Number(new Intl.DateTimeFormat('en-US',{timeZone:'America/New_York',hour:'2-digit',hour12:false}).format(d).replace('24','0'))
    const key=hour+'-'+weekday;cells.set(key,(cells.get(key)||0)+Number(row.trip_count))
  }
  return {days,data:[...cells].map(([key,value])=>{const [h,d]=key.split('-').map(Number);return[h,d,value]}),max:Math.max(1,...cells.values())}
})
</script>

<template><StatePanel :loading :error :empty="!data.series.length">
  <div class="page-note">本页只使用真实 TLC 全量聚合。点击需求曲线上的任一时刻，会把全站筛选缩小到该小时，便于继续查看区域、OD 和订单明细。</div>
  <div class="kpis">
    <article><span>筛选窗口内行程</span><strong>{{fmt(data.totals.tripCount)}}</strong><small>{{data.series.length.toLocaleString()}} 个有效小时</small></article>
    <article><span>平均每小时需求</span><strong>{{fmt(avgHourly)}}</strong><small>用于与峰值比较</small></article>
    <article><span>需求最高时刻</span><strong>{{peak?nyLabel(peak.bucket):'—'}}</strong><small>{{peak?Number(peak.trip_count).toLocaleString()+' 单':'无数据'}}</small></article>
    <article><span>需求最高区域</span><strong>{{zones[0]?.zone_name||'—'}}</strong><small>{{zones[0]?Number(zones[0].trip_count).toLocaleString()+' 单':'无数据'}}</small></article>
  </div>
  <div class="grid two">
    <article class="card"><div class="card-title"><div><h2>城市需求时间线</h2><p>点击时点可联动全站；面积仅表示订单量。</p></div><DataBadge /></div><BaseChart @chart-click="locate" :option="{tooltip:{trigger:'axis'},grid:{left:48,right:18,bottom:35,top:18},dataZoom:[{type:'inside'}],xAxis:{type:'category',data:data.series.map(x=>nyLabel(x.bucket)),axisLabel:{color:'#68737a'}},yAxis:{type:'value'},series:[{type:'line',showSymbol:false,areaStyle:{color:'rgba(53,109,136,.12)'},lineStyle:{color:'#356d88',width:2},data:data.series.map(x=>x.trip_count)}]}" /></article>
    <article class="card"><div class="card-title"><div><h2>需求最高的 12 个区域</h2><p>同时检查总量与区域集中度。</p></div></div><BaseChart :option="{tooltip:{trigger:'axis'},grid:{left:112,right:20,bottom:25,top:8},xAxis:{type:'value'},yAxis:{type:'category',inverse:true,data:zones.slice(0,12).map(x=>x.zone_name),axisLabel:{width:100,overflow:'truncate'}},series:[{type:'bar',data:zones.slice(0,12).map(x=>x.trip_count),itemStyle:{color:'#356d88'}}]}" /></article>
  </div>
  <article class="card"><div class="card-title"><div><h2>星期 × 小时需求热区</h2><p>用于识别稳定高峰，而不是只看单个峰值。</p></div></div><BaseChart height="310px" :option="{tooltip:{formatter:p=>heat.days[p.value[1]]+' '+String(p.value[0]).padStart(2,'0')+':00<br>'+Number(p.value[2]).toLocaleString()+' 单'},grid:{left:62,right:25,top:15,bottom:48},xAxis:{type:'category',data:Array.from({length:24},(_,i)=>String(i).padStart(2,'0'))},yAxis:{type:'category',data:heat.days},visualMap:{min:0,max:heat.max,orient:'horizontal',left:'center',bottom:0,inRange:{color:['#f1f1ed','#9fbac5','#285f7d']}},series:[{type:'heatmap',data:heat.data,label:{show:false}}]}" /></article>
  <DataExplorer />
</StatePanel></template>

