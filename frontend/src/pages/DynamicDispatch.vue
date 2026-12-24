<script setup>
import * as echarts from 'echarts'
import {computed,inject,onBeforeUnmount,onMounted,ref} from 'vue'
import {api,base} from '../api'
import BaseChart from '../components/BaseChart.vue'
import DataBadge from '../components/DataBadge.vue'
import StatePanel from '../components/StatePanel.vue'
import {nyLabel} from '../time'
import {useRemote} from '../composables/useRemote'

const filters=inject('filters'),globalClock=inject('globalClock'),market=ref([]),requests=ref([]),drivers=ref([]),matches=ref([]),strategies=ref([])
const zoneId=ref(filters.zoneId||''),geoReady=ref(false),busy=ref(false),mapZoom=ref(1),mapCenter=ref(null),{loading,error,run}=useRemote()
const selected=computed(()=>market.value.find(x=>Number(x.zone_id)===Number(zoneId.value)))
const activeStrategies=computed(()=>strategies.value.filter(x=>x.incident_status==='active').slice(0,8))
const upcoming=computed(()=>strategies.value.find(x=>x.incident_status==='upcoming'))
const f=n=>Number(n||0).toLocaleString()
const mapOption=computed(()=>({
  animationDurationUpdate:350,
  tooltip:{backgroundColor:'rgba(28,40,47,.94)',borderWidth:0,textStyle:{color:'#fff',fontSize:11},formatter:p=>`${p.seriesName}<br><b>${p.data.name}</b><br>${Number(p.data.count).toLocaleString()} ${p.seriesName==='等待乘客请求'?'个请求':'名司机'}`},
  legend:{top:8,left:'center',itemWidth:10,itemHeight:10,data:['等待乘客请求','可接单司机'],textStyle:{color:'#56636a',fontSize:10}},
  geo:{map:'NYC_DYNAMIC',roam:true,zoom:mapZoom.value,scaleLimit:{min:1,max:12},...(mapCenter.value?{center:mapCenter.value}:{}),
    itemStyle:{areaColor:'#edf1ef',borderColor:'#c7d0cc',borderWidth:.7},
    emphasis:{itemStyle:{areaColor:'#dfe8e4',borderColor:'#879c93'},label:{show:false}},select:{disabled:true}},
  series:[
    {name:'等待乘客请求',type:'effectScatter',coordinateSystem:'geo',z:4,showEffectOn:'render',rippleEffect:{scale:2.4,brushType:'stroke',number:2},
      symbol:'circle',symbolSize:v=>Math.max(9,Math.min(24,8+Math.sqrt(v[2])*3)),
      itemStyle:{color:'#c45f48',borderColor:'#fff8f4',borderWidth:1.5,shadowBlur:8,shadowColor:'rgba(156,64,45,.28)'},
      data:market.value.filter(x=>Number(x.waiting_requests)>0).map(x=>({name:x.zone_name,value:[Number(x.centroid_lon),Number(x.centroid_lat),Number(x.waiting_requests)],count:x.waiting_requests,zoneId:x.zone_id}))},
    {name:'可接单司机',type:'scatter',coordinateSystem:'geo',z:3,symbol:'circle',
      symbolSize:v=>Math.max(7,Math.min(18,6+Math.log2(v[2]+1)*2.6)),
      itemStyle:{color:'#28725b',borderColor:'#f5fbf8',borderWidth:1.5,opacity:.88,shadowBlur:5,shadowColor:'rgba(35,92,73,.25)'},
      emphasis:{scale:1.35,itemStyle:{borderWidth:2}},
      data:market.value.filter(x=>Number(x.available_drivers)>0).map(x=>({name:x.zone_name,value:[Number(x.centroid_lon),Number(x.centroid_lat),Number(x.available_drivers)],count:x.available_drivers,zoneId:x.zone_id}))}
  ]
}))

async function load(){
  if(busy.value)return;busy.value=true
  try{
    const q=zoneId.value?{zoneId:zoneId.value}:{}
    const [m,r,d,x,s,manual,identities]=await Promise.all([
      api('/dynamic/market'),api('/dynamic/requests',{...q,status:'waiting',limit:500}),api('/dynamic/drivers',{...q,available:true}),api('/dynamic/matches',q),api('/dynamic/strategies'),api('/interactive/state'),api('/interactive/identities')
    ])
    const zoneMap=new Map(m.data.map(row=>[Number(row.zone_id),{...row}]))
    const zoneInfo=new Map(identities.data.zones.map(row=>[Number(row.zone_id),row]))
    for(const request of manual.data.requests.filter(row=>row.status==='waiting')){
      const z=Number(request.pickup_zone_id),row=zoneMap.get(z)||{...zoneInfo.get(z),waiting_requests:0,available_drivers:0,active_trips:0}
      row.waiting_requests=Number(row.waiting_requests||0)+1;zoneMap.set(z,row)
    }
    for(const driver of manual.data.drivers.filter(row=>row.online&&!row.busy&&!row.in_planned_pool)){
      const z=Number(driver.zone_id),row=zoneMap.get(z)||{...zoneInfo.get(z),waiting_requests:0,available_drivers:0,active_trips:0}
      row.available_drivers=Number(row.available_drivers||0)+1;zoneMap.set(z,row)
    }
    for(const match of manual.data.matches.filter(row=>row.status==='in_trip')){
      const z=Number(match.pickup_zone_id),row=zoneMap.get(z)||{...zoneInfo.get(z),waiting_requests:0,available_drivers:0,active_trips:0}
      row.active_trips=Number(row.active_trips||0)+1;zoneMap.set(z,row)
    }
    market.value=[...zoneMap.values()].filter(row=>row.zone_id)
    requests.value=[...manual.data.requests.filter(row=>row.status==='waiting').map(row=>({...row,passenger_request_id:`manual-${row.request_id}`,request_at:row.requested_at,desired_pickup_at:row.requested_at,party_size:1,service_class:'standard',max_wait_seconds:600,phone_masked:'演示请求',live_status:'waiting'})),...r.data].filter(row=>!zoneId.value||Number(row.pickup_zone_id)===Number(zoneId.value))
    drivers.value=[...manual.data.drivers.filter(row=>row.online&&!row.busy&&!row.in_planned_pool).map(row=>({...row,availability_status:'手动上线',current_zone_id:row.zone_id})),...d.data].filter(row=>!zoneId.value||Number(row.current_zone_id)===Number(zoneId.value))
    matches.value=[...manual.data.matches.map(row=>({...row,dispatch_match_id:`manual-${row.match_id}`,order_code:`手动 #${row.request_id}`,matched_at:row.accepted_at,live_status:row.status,actual_end_at:row.ended_at})),...x.data].filter(row=>!zoneId.value||Number(row.pickup_zone_id)===Number(zoneId.value));strategies.value=s.data
  }finally{busy.value=false}
}
async function selectPoint(p){if(p?.data?.zoneId){zoneId.value=p.data.zoneId;await load()}}
function clearZone(){zoneId.value='';load()}
function applyZone(){filters.zoneId=zoneId.value}
function captureMapRoam(state){if(Number.isFinite(Number(state?.zoom)))mapZoom.value=Number(state.zoom);if(Array.isArray(state?.center))mapCenter.value=state.center}
function changeMapZoom(factor){mapZoom.value=Math.max(1,Math.min(12,mapZoom.value*factor))}
function resetMap(){mapZoom.value=1;mapCenter.value=null}
let timer
onMounted(()=>run(async()=>{const geo=await fetch(base+'/zones/geojson').then(r=>{if(!r.ok)throw new Error('区划文件尚未准备');return r.json()});echarts.registerMap('NYC_DYNAMIC',geo);geoReady.value=true;await load();timer=setInterval(load,2000)}).catch(()=>{}))
onBeforeUnmount(()=>clearInterval(timer))
</script>

<template>
  <div class="page-note">本页与数据库中的全局模拟时钟一致。橙红色脉冲点是尚未撮合的合成乘客请求，绿色圆点是可接单的合成司机；包括<RouterLink to="/passenger">乘客端</RouterLink>发单和<RouterLink to="/driver-live">司机端</RouterLink>上线。计划司机只在活跃待命或预计 5 分钟内结束时计入候选池。点位只使用 Taxi Zone 中心点，不是个人 GPS。</div>
  <div class="toolbar"><button :class="{active:!zoneId}" @click="clearZone">全市</button><button v-if="selected" class="active">{{selected.borough}} · {{selected.zone_name}}</button><button v-if="selected" @click="applyZone">同步为全站区域筛选</button><span class="toolbar-time">{{nyLabel(globalClock.state.clock?.simulated_at)}} · 每 2 秒刷新</span><DataBadge kind="MIXED_DERIVED" /></div>
  <StatePanel :loading :error :empty="!geoReady">
    <div class="kpis compact-kpis">
      <article><span>当前等待请求</span><strong>{{f(selected?.waiting_requests??globalClock.state.totals.waiting_requests)}}</strong><small>撮合后立即移出候选池</small></article>
      <article><span>可接单司机</span><strong>{{f(selected?.available_drivers??globalClock.state.totals.available_drivers)}}</strong><small>5 分钟活动候选池</small></article>
      <article><span>进行中行程</span><strong>{{f(selected?.active_trips??globalClock.state.totals.active_trips)}}</strong><small>包含已开始的手动演示行程</small></article>
      <article><span>生效事件区域</span><strong>{{f(globalClock.state.totals.incident_zones)}}</strong><small>{{globalClock.state.activeIncidents[0]?.title||'当前无事件'}}</small></article>
    </div>

    <div class="grid dispatch-layout">
      <article class="card"><div class="card-title"><div><h2>区域请求与可接单司机</h2><p>滚轮缩放、拖拽平移；点击圆点查看该区域逐单数据。</p></div><div class="map-controls"><button title="缩小" @click="changeMapZoom(.72)">−</button><button @click="resetMap">复位</button><button title="放大" @click="changeMapZoom(1.4)">＋</button></div><DataBadge kind="SYNTHETIC" /></div>
        <BaseChart height="590px" @chart-click="selectPoint" @chart-georoam="captureMapRoam" :option="mapOption" />
      </article>
      <div class="dispatch-side">
        <article class="card"><div class="card-title"><div><h2>当前区域缺口</h2><p>正值表示乘客多于可接单司机。</p></div></div><BaseChart height="260px" :option="{tooltip:{trigger:'axis'},grid:{left:110,right:20,top:10,bottom:25},xAxis:{type:'value'},yAxis:{type:'category',inverse:true,data:market.slice().sort((a,b)=>(b.waiting_requests-b.available_drivers)-(a.waiting_requests-a.available_drivers)).slice(0,10).map(x=>x.zone_name),axisLabel:{width:100,overflow:'truncate'}},series:[{type:'bar',data:market.slice().sort((a,b)=>(b.waiting_requests-b.available_drivers)-(a.waiting_requests-a.available_drivers)).slice(0,10).map(x=>Number(x.waiting_requests)-Number(x.available_drivers)),itemStyle:{color:p=>p.value>=0?'#b6574b':'#2f765e'}}]}" /></article>
        <article class="card incident-card"><div class="card-title"><div><h2>自动发生的事件</h2><p>事件已预写入数据库，没有手动情景按钮。</p></div></div>
          <div v-if="!globalClock.state.activeIncidents.length" class="empty-inline">当前没有事件生效。<br><small v-if="upcoming">下一事件：{{nyLabel(upcoming.starts_at)}} · {{upcoming.zone_name}}</small></div>
          <div class="incident-row" v-for="i in globalClock.state.activeIncidents" :key="i.incident_id"><b :class="i.severity">{{i.severity}}</b><div><strong>{{i.zone_name}} · {{i.title}}</strong><p>{{i.description}}</p><small>需求×{{i.demand_multiplier}} · 供给×{{i.supply_multiplier}} · 用时×{{i.travel_time_multiplier}}</small></div></div>
        </article>
      </div>
    </div>

    <article class="card live-ai-entry"><div><small>REALTIME AI OPERATIONS</small><h2>AI 实时运营解读</h2><p>持续读取当前供需、撮合与取消快照，生成有数据依据的态势判断与行动建议。</p></div><RouterLink to="/live/strategy">进入 AI 实时分析 ↗</RouterLink></article>

    <article class="card"><div class="card-title"><div><h2>等待撮合的乘客请求</h2><p>司机接受后，该请求从这里消失并进入撮合表。</p></div><DataBadge kind="SYNTHETIC" /></div><div class="table-wrap dynamic-table"><table><thead><tr><th>请求时间</th><th>乘客</th><th>脱敏联系</th><th>上车区域</th><th>目的区域</th><th>人数</th><th>车型</th><th>最长等待</th><th>状态</th></tr></thead><tbody><tr v-for="r in requests" :key="r.passenger_request_id"><td>{{nyLabel(r.request_at)}}</td><td>{{r.passenger_code}}</td><td>{{r.phone_masked}}</td><td>{{r.pickup_zone}}</td><td>{{r.dropoff_zone}}</td><td>{{r.party_size}}</td><td>{{r.service_class}}</td><td>{{Math.round(r.max_wait_seconds/60)}} 分钟</td><td><b class="status waiting">等待司机</b></td></tr></tbody></table></div></article>

    <article class="card"><div class="card-title"><div><h2>已经建立的司机—乘客连接</h2><p>取消记录不会删除；状态和取消原因会永久保留。</p></div><DataBadge kind="SYNTHETIC" /></div><div class="table-wrap dynamic-table"><table><thead><tr><th>撮合时间</th><th>订单</th><th>乘客</th><th>司机</th><th>行程</th><th>预计结束</th><th>实际结束</th><th>里程</th><th>状态</th><th>取消原因</th></tr></thead><tbody><tr v-for="m in matches" :key="m.dispatch_match_id"><td>{{nyLabel(m.matched_at)}}</td><td>{{m.order_code}}</td><td>{{m.passenger_code}}</td><td>{{m.driver_code}}</td><td>{{m.pickup_zone}} → {{m.dropoff_zone}}</td><td>{{nyLabel(m.expected_end_at)}}</td><td>{{nyLabel(m.actual_end_at)}}</td><td>{{m.trip_miles==null?'—':Number(m.trip_miles).toFixed(1)+' mi'}}</td><td><b :class="'status '+m.live_status">{{m.live_status}}</b></td><td>{{m.cancel_reason||'—'}}</td></tr></tbody></table></div></article>

    <div class="grid two">
      <article class="card"><div class="card-title"><div><h2>当前可接单司机</h2><p>即将结束司机只进入候选池，不会提前开始下一段行程。</p></div></div><div class="table-wrap short-table"><table><thead><tr><th>司机</th><th>区域</th><th>评分</th><th>状态</th><th>预计结束</th></tr></thead><tbody><tr v-for="d in drivers.slice(0,100)" :key="d.driver_id"><td>{{d.driver_code}}</td><td>{{d.zone_name}}</td><td>{{d.rating}}</td><td>{{d.availability_status}}</td><td>{{nyLabel(d.expected_end_at)}}</td></tr></tbody></table></div></article>
      <article class="card"><div class="card-title"><div><h2>当前事件的精细策略</h2><p>包含执行步骤、量化收益、监控指标和回滚条件。</p></div><DataBadge kind="SCENARIO_INJECTED" /></div><div v-if="!activeStrategies.length" class="empty-inline">当前无事件，因此没有需要立即执行的策略。</div><div class="strategy-action" v-for="s in activeStrategies" :key="s.incident_strategy_id"><div><b>P{{s.priority}}</b><strong>{{s.strategy_title}}</strong><small>{{s.zone_name}} · 置信度 {{Math.round(s.confidence*100)}}%</small></div><ol><li v-for="step in s.action_steps" :key="step">{{step}}</li></ol><p>预计等待 {{(s.expected_wait_change_pct*100).toFixed(1)}}%，完成率 {{(s.expected_completion_change_pct*100).toFixed(1)}}%</p><p class="rollback">回滚：{{s.rollback_condition}}</p></div></article>
    </div>
  </StatePanel>
</template>

<style scoped>
.live-ai-entry{display:flex;justify-content:space-between;align-items:center;gap:24px;margin:20px 0;padding:24px 28px;border:1px solid #d5e3dc;background:linear-gradient(120deg,#f4faf6,#edf5f0)}
.live-ai-entry small{letter-spacing:.14em;color:#6a9582;font-size:10px}.live-ai-entry h2{margin:7px 0;color:#254a3d;font-size:21px}.live-ai-entry p{margin:0;color:#6c8075;font-size:13px}.live-ai-entry a{flex:none;padding:10px 15px;border-radius:8px;background:#2d7b6d;color:#fff;text-decoration:none;font-size:13px}
@media(max-width:700px){.strategy-case-head{display:block}.strategy-case-head span{white-space:normal}}
</style>

