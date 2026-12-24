<script setup>
import * as echarts from 'echarts'
import {computed,inject,onBeforeUnmount,onMounted,ref,watch} from 'vue'
import {api,apiPost,base} from '../api'
import BaseChart from '../components/BaseChart.vue'
import DataBadge from '../components/DataBadge.vue'
import {nyClockLabel,nyLabel} from '../time'

const props=defineProps({role:{type:String,required:true}})
const globalClock=inject('globalClock')
const identities=ref({passengers:[],drivers:[],zones:[],platforms:[]})
const state=ref({requests:[],drivers:[],matches:[],clock:null})
const personId=ref(''),platformId=ref(''),pickupZoneId=ref(''),dropoffZoneId=ref(''),driverZoneId=ref('')
const loading=ref(true),busy=ref(false),error=ref(''),message=ref(''),mapReady=ref(false),mapZoom=ref(1),mapCenter=ref(null)
const passengerMode=computed(()=>props.role==='passenger')
const person=computed(()=>passengerMode.value?identities.value.passengers.find(x=>String(x.passenger_id)===String(personId.value)):identities.value.drivers.find(x=>String(x.driver_id)===String(personId.value)))
const myRequests=computed(()=>state.value.requests.filter(x=>String(x.passenger_id)===String(personId.value)))
const myDriver=computed(()=>state.value.drivers.find(x=>String(x.driver_id)===String(personId.value)))
const myMatches=computed(()=>state.value.matches.filter(x=>String(x.driver_id)===String(personId.value)))
const currentRequest=computed(()=>myRequests.value.find(x=>['waiting','matched','in_trip'].includes(x.status)))
const currentMatch=computed(()=>myMatches.value.find(x=>['matched','in_trip'].includes(x.status)))
const availableRequests=computed(()=>state.value.requests.filter(x=>x.status==='waiting'&&Number(x.platform_id)===Number(person.value?.platform_id)&&Number(x.pickup_zone_id)===Number(myDriver.value?.zone_id)))
const platformName=id=>identities.value.platforms.find(x=>Number(x.platform_id)===Number(id))?.platform_name||'—'
const statusName={waiting:'等待司机',matched:'已接单',in_trip:'行程中',completed:'已完成',cancelled:'已取消'}
const waiting=computed(()=>state.value.requests.filter(x=>x.status==='waiting'))
const idleDrivers=computed(()=>state.value.drivers.filter(x=>x.online&&!x.busy))
const points=(rows,kind)=>{
  const grouped=new Map()
  for(const row of rows){
    const id=Number(kind==='request'?row.pickup_zone_id:row.zone_id)
    const z=identities.value.zones.find(x=>Number(x.zone_id)===id)
    if(!z)continue
    const item=grouped.get(id)||{name:z.zone_name,value:[Number(z.centroid_lon),Number(z.centroid_lat),0],kind,zoneId:id,codes:[]}
    item.value[2]++;item.codes.push(kind==='request'?row.passenger_code:row.driver_code);grouped.set(id,item)
  }
  return [...grouped.values()]
}
const mapOption=computed(()=>({
  tooltip:{formatter:p=>p.data?.codes?`${p.data.name}<br>${p.data.kind==='request'?'等待乘客':'在线司机'} ${p.data.value[2]} 位<br>${p.data.codes.slice(0,5).join('、')}`:p.name},
  legend:{top:6,left:'center',data:['等待乘客','在线司机']},
  geo:{map:'NYC_INTERACTIVE',roam:true,zoom:mapZoom.value,scaleLimit:{min:1,max:12},...(mapCenter.value?{center:mapCenter.value}:{}),itemStyle:{areaColor:'#f3f3ed',borderColor:'#c4cbc7',borderWidth:.7},emphasis:{itemStyle:{areaColor:'#e8eeeb'}}},
  series:[
    {name:'等待乘客',type:'scatter',coordinateSystem:'geo',symbol:'circle',symbolSize:v=>Math.min(25,10+Math.sqrt(v[2])*3),itemStyle:{color:'#bd6942',borderColor:'#fff',borderWidth:2,shadowBlur:8,shadowColor:'#bd694277'},data:points(waiting.value,'request')},
    {name:'在线司机',type:'scatter',coordinateSystem:'geo',symbol:'roundRect',symbolSize:v=>Math.min(25,9+Math.sqrt(v[2])*3),itemStyle:{color:'#28725b',borderColor:'#fff',borderWidth:2,shadowBlur:7,shadowColor:'#28725b77'},data:points(idleDrivers.value,'driver')}
  ]
}))

async function refresh(){
  try{state.value=(await api('/interactive/state')).data;error.value=''}catch(e){error.value=e.message}
}
async function action(path,payload){
  if(busy.value)return
  busy.value=true;error.value='';message.value=''
  try{await apiPost(path,payload);message.value='操作已写入模拟数据库';await refresh();await globalClock.refresh()}
  catch(e){error.value=e.message}finally{busy.value=false}
}
function createRequest(){action('/interactive/requests',{passengerId:Number(personId.value),platformId:Number(platformId.value),pickupZoneId:Number(pickupZoneId.value),dropoffZoneId:Number(dropoffZoneId.value)})}
function toggleOnline(online){action('/interactive/drivers/online',{driverId:Number(personId.value),zoneId:Number(driverZoneId.value),online})}
function setZoneFromMap(p){if(!p?.data?.zoneId)return;if(passengerMode.value)pickupZoneId.value=String(p.data.zoneId);else if(!myDriver.value?.online)driverZoneId.value=String(p.data.zoneId)}
function captureMapRoam(s){if(Number.isFinite(Number(s?.zoom)))mapZoom.value=Number(s.zoom);if(Array.isArray(s?.center))mapCenter.value=s.center}
watch(personId,()=>{if(!passengerMode.value){driverZoneId.value=String(person.value?.home_zone_id||identities.value.zones[0]?.zone_id||'')}})
let timer
onMounted(async()=>{
  try{
    const [ids,geo]=await Promise.all([api('/interactive/identities'),fetch(base+'/zones/geojson').then(r=>{if(!r.ok)throw new Error('区域地图尚未准备');return r.json()})])
    identities.value=ids.data;echarts.registerMap('NYC_INTERACTIVE',geo);mapReady.value=true
    personId.value=String(passengerMode.value?ids.data.passengers[0]?.passenger_id||'':ids.data.drivers[0]?.driver_id||'')
    platformId.value=String(ids.data.platforms[0]?.platform_id||'')
    pickupZoneId.value=String(ids.data.zones[0]?.zone_id||'');dropoffZoneId.value=String(ids.data.zones[1]?.zone_id||'')
    driverZoneId.value=String(person.value?.home_zone_id||ids.data.zones[0]?.zone_id||'')
    await refresh();timer=setInterval(refresh,2000)
  }catch(e){error.value=e.message}finally{loading.value=false}
})
onBeforeUnmount(()=>clearInterval(timer))
</script>

<template>
  <div class="portal" :class="passengerMode?'portal-passenger':'portal-driver'">
    <div class="portal-intro"><div><small>{{passengerMode?'PASSENGER VIEW':'DRIVER VIEW'}} · 合成运营演示</small><h2>{{passengerMode?'从乘客发出请求开始':'上线、接单、完成行程'}}</h2><p>操作保存到数据库，管理员地图约每 2 秒同步。地图按 Taxi Zone 中心显示，点位不代表 GPS。</p></div><div class="portal-clock"><span>项目模拟时间</span><strong>{{nyClockLabel(state.clock?.simulated_at||globalClock.state.clock?.simulated_at)}}</strong><small>在总览页统一调整时钟</small></div></div>
    <div v-if="loading" class="state">正在读取演示身份和地图…</div>
    <div v-else-if="!identities.zones.length" class="state error">{{error||'当前没有区域数据，请先导入并生成模拟数据。'}}</div>
    <template v-else>
      <div v-if="error" class="portal-alert" role="alert">{{error}}</div><div v-if="message" class="portal-success" role="status">{{message}}</div>
      <div class="portal-grid">
        <div class="portal-column">
          <section class="portal-panel"><div class="portal-panel-head"><div><small>01 / 身份</small><h2>{{passengerMode?'选择演示乘客':'选择演示司机'}}</h2></div><DataBadge kind="SYNTHETIC" /></div>
            <label class="portal-field">演示账号<select v-model="personId"><option v-for="p in passengerMode?identities.passengers:identities.drivers" :key="p.passenger_id||p.driver_id" :value="String(p.passenger_id||p.driver_id)">{{p.passenger_code||p.driver_code}}</option></select></label>
            <p class="portal-hint">这是项目生成的合成身份选择器，尚未接入账号认证。</p>
          </section>
          <section v-if="passengerMode" class="portal-panel"><div class="portal-panel-head"><div><small>02 / 发单</small><h2>准备一次出行</h2></div></div>
            <div class="portal-fields"><label class="portal-field">平台<select v-model="platformId"><option v-for="p in identities.platforms" :key="p.platform_id" :value="String(p.platform_id)">{{p.platform_name}}</option></select></label>
              <label class="portal-field">上车区域<select v-model="pickupZoneId"><option v-for="z in identities.zones" :key="z.zone_id" :value="String(z.zone_id)">{{z.borough}} · {{z.zone_name}}</option></select></label>
              <label class="portal-field">目的区域<select v-model="dropoffZoneId"><option v-for="z in identities.zones" :key="z.zone_id" :value="String(z.zone_id)">{{z.borough}} · {{z.zone_name}}</option></select></label></div>
            <button class="portal-primary" :disabled="busy||!!currentRequest||!personId||pickupZoneId===dropoffZoneId" @click="createRequest">{{currentRequest?'当前订单进行中':'发出打车请求'}} <span>↗</span></button>
            <p class="portal-hint">每位乘客同时只能有一个进行中的请求；司机接单后，地图上的等待点会消失。</p>
          </section>
          <section v-else class="portal-panel"><div class="portal-panel-head"><div><small>02 / 值守</small><h2>上线接单</h2></div><b class="portal-state" :class="{online:myDriver?.online}">{{myDriver?.online?'已上线':'未上线'}}</b></div>
            <p class="portal-hint">所属平台：{{platformName(person?.platform_id)}}。只可接同平台、同上车区域的请求。</p>
            <label class="portal-field">当前接单区域<select v-model="driverZoneId" :disabled="myDriver?.online"><option v-for="z in identities.zones" :key="z.zone_id" :value="String(z.zone_id)">{{z.borough}} · {{z.zone_name}}</option></select></label>
            <button class="portal-primary" :disabled="busy||!!currentMatch||!personId||!driverZoneId" @click="toggleOnline(!myDriver?.online)">{{myDriver?.online?'下线':'上线并显示在地图'}} <span>{{myDriver?.online?'○':'↗'}}</span></button>
            <p class="portal-hint">上线后按当前区域出现在地图；接单后移出空闲司机点位。若司机正在执行计划订单，接单会被拒绝。</p>
          </section>
        </div>
        <section class="portal-panel portal-map-panel"><div class="portal-panel-head"><div><small>03 / 区域动态</small><h2>当前供需地图</h2></div><div class="map-controls"><button @click="mapZoom=Math.max(1,mapZoom/.75)">−</button><button @click="mapZoom=1;mapCenter=null">复位</button><button @click="mapZoom=Math.min(12,mapZoom*1.4)">＋</button></div></div>
          <BaseChart v-if="mapReady" height="490px" :option="mapOption" @chart-click="setZoneFromMap" @chart-georoam="captureMapRoam" />
          <div class="portal-map-foot"><span><i class="dot request"></i>{{waiting.length}} 个等待请求</span><span><i class="dot driver"></i>{{idleDrivers.length}} 位在线空闲司机</span><small>可滚轮缩放、拖拽平移、点选区域</small></div>
        </section>
      </div>
      <div class="portal-lower">
        <section v-if="passengerMode" class="portal-panel"><div class="portal-panel-head"><div><small>04 / 我的进度</small><h2>打车请求</h2></div></div>
          <div v-if="!myRequests.length" class="empty-inline">还没有请求。选择起终点后发单即可在地图和管理员端看到。</div>
          <div v-for="r in myRequests" :key="r.request_id" class="portal-order"><div><b>#{{r.request_id}} · {{r.pickup_zone}} → {{r.dropoff_zone}}</b><small>{{nyLabel(r.requested_at)}} · {{platformName(r.platform_id)}}</small></div><div><b class="portal-state" :class="r.status">{{statusName[r.status]}}</b><small v-if="r.driver_code">司机 {{r.driver_code}}</small><button v-if="['waiting','matched'].includes(r.status)" class="portal-text-button" :disabled="busy" @click="action(`/interactive/requests/${r.request_id}/cancel`,{passengerId:Number(personId)})">取消请求</button></div></div>
        </section>
        <section v-else class="portal-panel"><div class="portal-panel-head"><div><small>04 / 候选</small><h2>可接的乘客请求</h2></div><span class="portal-count">{{availableRequests.length}} 单</span></div>
          <div v-if="!myDriver?.online" class="empty-inline">上线后可查看当前区域、当前平台的等待请求。</div><div v-else-if="!availableRequests.length" class="empty-inline">当前区域暂无可接请求。可切换司机身份或等待乘客发单。</div>
          <div v-for="r in myDriver?.online?availableRequests:[]" :key="r.request_id" class="portal-order"><div><b>{{r.passenger_code}} · {{r.pickup_zone}} → {{r.dropoff_zone}}</b><small>请求于 {{nyLabel(r.requested_at)}}</small></div><button class="portal-small-primary" :disabled="busy||!!currentMatch||myDriver?.busy" @click="action(`/interactive/requests/${r.request_id}/accept`,{driverId:Number(personId)})">接单</button></div>
        </section>
        <section v-if="!passengerMode" class="portal-panel"><div class="portal-panel-head"><div><small>05 / 行程</small><h2>我的接单记录</h2></div></div>
          <div v-if="!myMatches.length" class="empty-inline">接单后，乘客与司机的连接会保存在这里。</div>
          <div v-for="m in myMatches" :key="m.match_id" class="portal-order"><div><b>{{m.passenger_code}} · {{m.pickup_zone}} → {{m.dropoff_zone}}</b><small>接单 {{nyLabel(m.accepted_at)}} · 预计结束 {{nyLabel(m.expected_end_at)}}</small></div><div><b class="portal-state" :class="m.status">{{statusName[m.status]}}</b><button v-if="m.status==='matched'" class="portal-text-button" :disabled="busy" @click="action(`/interactive/matches/${m.match_id}/start`,{driverId:Number(personId)})">开始行程</button><button v-if="m.status==='in_trip'" class="portal-text-button" :disabled="busy" @click="action(`/interactive/matches/${m.match_id}/complete`,{driverId:Number(personId)})">完成行程</button></div></div>
        </section>
      </div>
    </template>
  </div>
</template>
