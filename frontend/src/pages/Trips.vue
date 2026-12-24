<script setup>
import {inject,onMounted,ref} from 'vue'
import {api} from '../api'
import BaseChart from '../components/BaseChart.vue'
import DataBadge from '../components/DataBadge.vue'
import StatePanel from '../components/StatePanel.vue'
import {useRemote} from '../composables/useRemote'
import {focusHour,nyLabel} from '../time'
const filters=inject('filters'),od=ref([]),trips=ref([]),selected=ref(null),{loading,error,run}=useRemote()
onMounted(()=>run(async()=>{[od.value,trips.value]=await Promise.all([api('/od',{...filters,limit:30}).then(x=>x.data),api('/trips',{...filters,limit:100}).then(x=>x.data)]);selected.value=trips.value[0]||null}).catch(()=>{}))
const locate=t=>{selected.value=t;focusHour(filters,t.pickup_at);filters.zoneId=t.pickup_zone_id||filters.zoneId}
const money=v=>v==null?'—':'$'+Number(v).toFixed(2)
</script>
<template><StatePanel :loading :error :empty="!od.length&&!trips.length">
  <div class="grid two">
    <article class="card"><div class="card-title"><div><h2>主要区域流向</h2><p>月度 OD 全量聚合；区域连线不代表 GPS 轨迹。</p></div><DataBadge /></div><BaseChart :option="{tooltip:{trigger:'axis'},grid:{left:150,right:25,bottom:28,top:8},xAxis:{type:'value'},yAxis:{type:'category',inverse:true,data:od.slice(0,12).map(x=>x.origin_name+' → '+x.destination_name),axisLabel:{width:140,overflow:'truncate'}},series:[{type:'bar',data:od.slice(0,12).map(x=>x.trip_count),itemStyle:{color:'#356d88'}}]}" /></article>
    <article class="card insight"><div class="card-title"><div><h2>选中行程详情</h2><p>点击表格逐单查看，双击可联动该小时与上车区域。</p></div></div><template v-if="selected"><div class="route"><b>{{selected.pickup_zone}}</b><i>→</i><b>{{selected.dropoff_zone}}</b><span>{{selected.trip_miles}} mi · {{Math.round(selected.trip_seconds/60)}} 分钟</span></div><table><tbody><tr><td>请求</td><td>{{nyLabel(selected.request_at)}}</td></tr><tr><td>上车</td><td>{{nyLabel(selected.pickup_at)}}</td></tr><tr><td>基础车费</td><td>{{money(selected.base_passenger_fare)}}</td></tr><tr><td>BCF / 销售税</td><td>{{money(selected.bcf)}} / {{money(selected.sales_tax)}}</td></tr><tr><td>过路费 / 小费</td><td>{{money(selected.tolls)}} / {{money(selected.tips)}}</td></tr><tr><td>司机收入</td><td>{{money(selected.driver_pay)}}</td></tr></tbody></table></template></article>
  </div>
  <article class="card table-card"><div class="card-title"><div><h2>真实行程样本</h2><p>当前显示最多 100 条；金额、时间与服务标志来自官方样本。</p></div><DataBadge kind="REAL_TLC_SAMPLE" /></div><div class="table-wrap"><table><thead><tr><th>上车时刻</th><th>平台</th><th>上车区</th><th>下车区</th><th>里程</th><th>时长</th><th>基础车费</th><th>BCF</th><th>销售税</th><th>司机收入</th><th>共享请求</th><th>无障碍请求</th><th>样本权重</th></tr></thead><tbody><tr v-for="t in trips" :key="t.trip_id" @click="selected=t" @dblclick="locate(t)" :class="{selected:selected?.trip_id===t.trip_id}"><td>{{nyLabel(t.pickup_at)}}</td><td>{{t.platform_name}}</td><td>{{t.pickup_zone}}</td><td>{{t.dropoff_zone}}</td><td>{{Number(t.trip_miles).toFixed(2)}} mi</td><td>{{Math.round(t.trip_seconds/60)}} 分钟</td><td>{{money(t.base_passenger_fare)}}</td><td>{{money(t.bcf)}}</td><td>{{money(t.sales_tax)}}</td><td>{{money(t.driver_pay)}}</td><td>{{t.shared_request_flag?'是':'否'}}</td><td>{{t.wav_request_flag?'是':'否'}}</td><td>{{Number(t.sample_weight).toFixed(2)}}</td></tr></tbody></table></div></article>
</StatePanel></template>

