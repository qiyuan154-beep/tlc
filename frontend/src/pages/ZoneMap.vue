<script setup>
import * as echarts from 'echarts'
import {computed,inject,onMounted,ref} from 'vue'
import {api,base} from '../api'
import BaseChart from '../components/BaseChart.vue'
import DataBadge from '../components/DataBadge.vue'
import StatePanel from '../components/StatePanel.vue'
import {nyLabel} from '../time'
import {useRemote} from '../composables/useRemote'

const filters=inject('filters'),zones=ref([]),timeline=ref([]),selectedId=ref(null),metric=ref('trip_count')
const {loading,error,run}=useRemote()
const labels={trip_count:'订单需求',avg_wait_seconds:'平均等待（秒）',avg_driver_pay:'司机单均收入'}
const selectedZone=computed(()=>zones.value.find(x=>Number(x.zone_id)===Number(selectedId.value)))
const boroughData=computed(()=>Object.entries(zones.value.reduce((a,z)=>(a[z.borough]=(a[z.borough]||0)+Number(z.trip_count||0),a),{})).map(([name,value])=>({name,value})))

async function loadTimeline(){
  if(!selectedId.value)return
  timeline.value=(await api('/zones/'+selectedId.value+'/timeline',{...filters,zoneId:undefined})).data
}
async function locate(params){if(!params?.name)return;selectedId.value=Number(params.name);await loadTimeline()}
function applyZone(){filters.zoneId=selectedId.value}
onMounted(()=>run(async()=>{
  const [m,g]=await Promise.all([api('/zones/metrics',filters),fetch(base+'/zones/geojson').then(r=>{if(!r.ok)throw new Error('区划文件尚未准备');return r.json()})])
  zones.value=m.data;echarts.registerMap('NYC_ZONES',g);selectedId.value=Number(filters.zoneId)||Number(zones.value[0]?.zone_id);await loadTimeline()
}).catch(()=>{}))
</script>

<template>
  <div class="page-note">地图负责定位，右侧图表负责比较。点击任一区域后，下方会显示该区域的小时需求、等待和司机收入；只有点击“应用为全站筛选”才会改变其他页面。</div>
  <div class="toolbar"><button v-for="(v,k) in labels" :key="k" :class="{active:metric===k}" @click="metric=k">{{v}}</button><button v-if="selectedZone" @click="applyZone">应用为全站筛选：{{selectedZone.zone_name}}</button><DataBadge /></div>
  <StatePanel :loading :error :empty="!zones.length">
    <div class="grid map-layout">
      <article class="card"><div class="card-title"><div><h2>Taxi Zone 分布</h2><p>颜色表示所选指标；不是 GPS 热点。</p></div></div><BaseChart @chart-click="locate" height="560px" :option="{tooltip:{formatter:p=>{const z=zones.find(x=>String(x.zone_id)===p.name);return z?z.zone_name+'<br>'+labels[metric]+'：'+(p.value??'—')+'<br>点击查看小时明细':'无数据'}},visualMap:{min:0,max:Math.max(...zones.map(z=>Number(z[metric]||0))),left:12,bottom:18,text:['高','低'],inRange:{color:['#edf1ef','#a9c2ca','#356d88']}},series:[{type:'map',map:'NYC_ZONES',roam:true,selectedMode:'single',itemStyle:{borderColor:'#fff',borderWidth:.5},emphasis:{itemStyle:{areaColor:'#c17a42'}},data:zones.map(z=>({name:String(z.zone_id),value:Number(z[metric]),selected:Number(z.zone_id)===Number(selectedId)}))}]}" /></article>
      <div class="map-charts">
        <article class="card"><div class="card-title"><div><h2>需求最高的区域</h2><p>同一筛选窗口内横向比较。</p></div></div><BaseChart height="260px" :option="{tooltip:{trigger:'axis'},grid:{left:105,right:18,top:8,bottom:22},xAxis:{type:'value'},yAxis:{type:'category',inverse:true,data:zones.slice(0,10).map(x=>x.zone_name),axisLabel:{width:95,overflow:'truncate'}},series:[{type:'bar',data:zones.slice(0,10).map(x=>x.trip_count),itemStyle:{color:'#356d88'}}]}" /></article>
        <article class="card"><div class="card-title"><div><h2>各行政区需求占比</h2><p>用于判断需求是否过度集中。</p></div></div><BaseChart height="250px" :option="{tooltip:{trigger:'item'},legend:{bottom:0},series:[{type:'pie',radius:['42%','68%'],center:['50%','43%'],label:{formatter:'{b} {d}%'},data:boroughData}]}" /></article>
      </div>
    </div>
    <article class="card"><div class="card-title"><div><h2>{{selectedZone?.zone_name||'区域'}}小时变化</h2><p>需求、等待时间与司机收入放在同一时间轴，便于定位具体异常时刻。</p></div><DataBadge /></div><BaseChart height="340px" :option="{tooltip:{trigger:'axis'},legend:{data:['订单量','平均等待（秒）','司机收入']},xAxis:{type:'category',data:timeline.map(x=>nyLabel(x.bucket))},yAxis:[{type:'value',name:'订单量'},{type:'value',name:'秒 / 美元'}],series:[{name:'订单量',type:'bar',data:timeline.map(x=>x.trip_count),itemStyle:{color:'#356d88'}},{name:'平均等待（秒）',type:'line',yAxisIndex:1,data:timeline.map(x=>x.avg_wait_seconds),lineStyle:{color:'#b7652d'}},{name:'司机收入',type:'line',yAxisIndex:1,data:timeline.map(x=>x.total_driver_pay),lineStyle:{color:'#31715a'}}]}" /></article>
  </StatePanel>
</template>

