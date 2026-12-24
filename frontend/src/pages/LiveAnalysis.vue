<script setup>
import * as echarts from 'echarts'
import {computed,inject,onBeforeUnmount,onMounted,ref,watch} from 'vue'
import {api,base} from '../api'
import BaseChart from '../components/BaseChart.vue'
import ClockControl from '../components/ClockControl.vue'
import DataBadge from '../components/DataBadge.vue'
import {nyLabel} from '../time'

const props=defineProps({section:{type:String,required:true}})
const globalClock=inject('globalClock')
const data=ref({}),reviews=ref({}),reviewQuery=ref(''),reviewRating=ref(''),loading=ref(true),error=ref(''),busy=ref(false),geoReady=ref(false)
const q=ref(''),page=ref(1),selected=ref(null),driverId=ref(''),driverTimeline=ref([]),driverScores=ref([]),selectedZoneId=ref('')
const f=n=>Number(n||0).toLocaleString()
const pct=(a,b)=>b?((Number(a||0)/Number(b))*100).toFixed(1)+'%':'—'
const statuses={completed:'已完成',cancelled:'已取消',unassigned:'未分配',driver_arriving:'司机前往中',in_trip:'行程中'}
const rows=computed(()=>data.value.rows||[])
const selectedZone=computed(()=>rows.value.find(x=>String(x.zone_id)===String(selectedZoneId.value)))
const ledger=computed(()=>Object.fromEntries((data.value.ledger||[]).map(x=>[x.status,Number(x.count)])))
const totalRequests=computed(()=>Object.values(ledger.value).reduce((a,b)=>a+b,0)+Number(data.value.waiting||0)+Number(data.value.matched||0))
const flagged=computed(()=>rows.value.filter(x=>x.signal!=='正常'))
const advice=signal=>({供给不足:'关注等待队列，先检查邻区空闲司机与跨区到达成本；短时扩大可接单范围。',运力闲置:'减缓该区新增司机上线提示，观察邻区需求后再引导转移。',取消偏高:'核对取消原因和等待时长，优先复查派单与接驾环节。',等待偏长:'对比同区可用司机及前 30 分钟需求，尝试缩短接驾距离。'})[signal]||'继续观察'
const currentRows=computed(()=>data.value.archived||[])

async function load(){
  if(busy.value)return
  busy.value=true
  try{
    const params=props.section==='trips'?{q:q.value,page:page.value}:{}
    if(props.section==='trips'){
      const [trips,od]=await Promise.all([api('/live/trips',params),api('/live/od')])
      data.value={...trips.data,od:od.data.rows}
    }else if(props.section==='drivers'){
      const [drivers,feedback]=await Promise.all([api('/live/drivers'),api('/live/reviews',{q:reviewQuery.value,rating:reviewRating.value})])
      data.value=drivers.data
      reviews.value=feedback.data
    }else data.value=(await api('/live/'+props.section,params)).data
    error.value=''
    if(props.section==='zones'&&!selectedZoneId.value)selectedZoneId.value=String(data.value.rows?.[0]?.zone_id||'')
    if(props.section==='trips'&&!selected.value)selected.value=data.value.archived?.[0]||null
    if(props.section==='drivers'&&!driverId.value&&data.value.rows?.length)driverId.value=String(data.value.rows[0].driver_id)
    else if(props.section==='drivers'&&driverId.value)loadDriver()
  }catch(e){error.value=e.message}finally{loading.value=false;busy.value=false}
}
async function loadDriver(){if(!driverId.value)return;try{const result=(await api('/live/drivers/'+driverId.value)).data;driverTimeline.value=result.rows;driverScores.value=result.hourly||[]}catch(e){error.value=e.message}}
function search(){page.value=1;selected.value=null;load()}
watch(driverId,loadDriver)
let timer
onMounted(async()=>{
  if(props.section==='zones')try{const geo=await fetch(base+'/zones/geojson').then(r=>r.json());echarts.registerMap('NYC_LIVE_ZONES',geo);geoReady.value=true}catch{}
  await load();timer=setInterval(load,2000)
})
onBeforeUnmount(()=>clearInterval(timer))
</script>

<template><div class="live-analysis">
  <div class="page-note">本列只分析当前模拟批次已入库的行程及正在等待、撮合的队列；每 2 秒从 PostgreSQL 更新。所有司机、乘客和订单均为合成运营数据，真实 TLC 样本仅提供部分行程约束。</div>
  <ClockControl v-if="section==='overview'" />
  <div class="toolbar"><span class="toolbar-time">已入库至 {{nyLabel(data.clock?.simulated_at||globalClock.state.clock?.simulated_at)}} · {{data.clock?.runtime_epoch?'运行批次 '+data.clock.runtime_epoch:''}}</span><DataBadge kind="SYNTHETIC" /></div>
  <div v-if="error" class="state error">{{error}}</div><div v-else-if="loading" class="state">正在读取当前运行时数据…</div>
  <template v-else-if="section==='overview'">
    <div class="kpis"><article><span>已处理请求</span><strong>{{f(data.summary?.total)}}</strong><small>写入模拟行程账本</small></article><article><span>完成</span><strong>{{f(data.summary?.completed)}}</strong></article><article><span>取消 / 未分配</span><strong>{{f(data.summary?.cancelled)}} / {{f(data.summary?.unassigned)}}</strong></article><article><span>平均撮合等待</span><strong>{{data.summary?.avg_wait_seconds??'—'}} 秒</strong></article></div>
    <div class="grid two"><article class="card"><div class="card-title"><div><h2>最近 2 小时完成与取消</h2><p>按记录结束的分钟累计，不把预设订单当作已发生。</p></div></div><BaseChart :option="{tooltip:{trigger:'axis'},legend:{data:['完成','取消','未分配']},xAxis:{type:'category',data:(data.trend||[]).map(x=>nyLabel(x.bucket_at))},yAxis:{type:'value'},series:[{name:'完成',type:'bar',data:(data.trend||[]).map(x=>x.completed),itemStyle:{color:'#31715a'}},{name:'取消',type:'bar',data:(data.trend||[]).map(x=>x.cancelled),itemStyle:{color:'#b7652d'}},{name:'未分配',type:'line',data:(data.trend||[]).map(x=>x.unassigned),lineStyle:{color:'#8c5f76'}}]}" /></article>
      <article class="card"><div class="card-title"><div><h2>最近落账的订单</h2><p>时钟推进后，这里逐条出现新结果。</p></div></div><div class="table-wrap"><table><thead><tr><th>结束时刻</th><th>订单</th><th>区域</th><th>结果</th></tr></thead><tbody><tr v-for="t in data.latest||[]" :key="t.order_code"><td>{{nyLabel(t.actual_end_at)}}</td><td>{{t.order_code}}</td><td>{{t.pickup_zone}} → {{t.dropoff_zone}}</td><td>{{statuses[t.status]}}</td></tr></tbody></table></div></article></div>
  </template>
  <template v-else-if="section==='zones'"><div class="kpis"><article><span>有运营记录的区域</span><strong>{{f(rows.length)}}</strong></article><article><span>当前等待</span><strong>{{f(rows.reduce((a,x)=>a+Number(x.waiting),0))}}</strong></article><article><span>当前可接单司机</span><strong>{{f(rows.reduce((a,x)=>a+Number(x.available),0))}}</strong></article><article><span>已完成行程</span><strong>{{f(rows.reduce((a,x)=>a+Number(x.completed),0))}}</strong></article></div>
    <div class="grid map-layout"><article class="card"><div class="card-title"><div><h2>动态区域地图</h2><p>颜色为该运行批次累计完成量；只表示 Taxi Zone。</p></div></div><BaseChart v-if="geoReady" height="530px" @chart-click="p=>selectedZoneId=p.name" :option="{tooltip:{formatter:p=>{const z=rows.find(x=>String(x.zone_id)===p.name);return z?z.zone_name+'<br>完成 '+f(z.completed)+' · 等待 '+f(z.waiting):'暂无运营记录'}},visualMap:{min:0,max:Math.max(1,...rows.map(x=>Number(x.completed))),left:8,bottom:8,inRange:{color:['#f2f2ed','#a8c5bc','#276c58']}},series:[{type:'map',map:'NYC_LIVE_ZONES',roam:true,data:rows.map(x=>({name:String(x.zone_id),value:Number(x.completed)}))}]}" /><div v-else class="empty-inline">区域图尚未准备，可使用右侧图表查看区域变化。</div></article>
      <div class="map-charts"><article class="card"><div class="card-title"><div><h2>等待最多的区域</h2></div></div><BaseChart height="260px" :option="{tooltip:{trigger:'axis'},grid:{left:110,right:15,top:10,bottom:24},xAxis:{type:'value'},yAxis:{type:'category',inverse:true,data:rows.slice().sort((a,b)=>b.waiting-a.waiting).slice(0,10).map(x=>x.zone_name),axisLabel:{width:98,overflow:'truncate'}},series:[{type:'bar',data:rows.slice().sort((a,b)=>b.waiting-a.waiting).slice(0,10).map(x=>x.waiting),itemStyle:{color:'#b7652d'}}]}" /></article><article class="card"><div class="card-title"><div><h2>{{selectedZone?.zone_name||'选择区域'}} · 供需快照</h2></div></div><div v-if="selectedZone" class="live-zone-facts"><span>累计完成 <b>{{f(selectedZone.completed)}}</b></span><span>累计取消 <b>{{f(selectedZone.cancelled)}}</b></span><span>正在等待 <b>{{f(selectedZone.waiting)}}</b></span><span>可接司机 <b>{{f(selectedZone.available)}}</b></span><span>行程中 <b>{{f(selectedZone.active_trips)}}</b></span><span>平均撮合等待 <b>{{selectedZone.avg_wait_seconds??'—'}} 秒</b></span></div></article></div></div>
  </template>
  <template v-else-if="section==='od'"><article class="card"><div class="card-title"><div><h2>已完成订单的 OD 流向</h2><p>基于当前批次持久化行程，区域级连线不是 GPS 轨迹。</p></div></div><BaseChart :option="{tooltip:{trigger:'axis'},grid:{left:155,right:20,top:8,bottom:28},xAxis:{type:'value'},yAxis:{type:'category',inverse:true,data:(data.rows||[]).slice(0,15).map(x=>x.origin_name+' → '+x.destination_name),axisLabel:{width:145,overflow:'truncate'}},series:[{type:'bar',data:(data.rows||[]).slice(0,15).map(x=>x.trip_count),itemStyle:{color:'#285f7d'}}]}" /><div class="table-wrap"><table><thead><tr><th>起点</th><th>终点</th><th>完成量</th><th>平均时长</th></tr></thead><tbody><tr v-for="x in data.rows||[]" :key="x.pickup_zone_id+'-'+x.dropoff_zone_id"><td>{{x.origin_name}}</td><td>{{x.destination_name}}</td><td>{{f(x.trip_count)}}</td><td>{{x.avg_minutes??'—'}} 分钟</td></tr></tbody></table></div></article></template>
  <template v-else-if="section==='trips'"><article class="card"><div class="card-title"><div><h2>已完成订单 OD 流向</h2><p>区域级流向来自动态行程账本，不代表 GPS 轨迹。</p></div></div><BaseChart height="300px" :option="{tooltip:{trigger:'axis'},grid:{left:150,right:20,top:8,bottom:28},xAxis:{type:'value'},yAxis:{type:'category',inverse:true,data:(data.od||[]).slice(0,10).map(x=>x.origin_name+' → '+x.destination_name),axisLabel:{width:140,overflow:'truncate'}},series:[{type:'bar',data:(data.od||[]).slice(0,10).map(x=>x.trip_count),itemStyle:{color:'#285f7d'}}]}" /></article><div class="toolbar"><label>订单编号或行程 ID<input v-model="q" @keyup.enter="search" placeholder="例如 O0000123"></label><button class="active" @click="search">查询</button></div>
    <div class="grid two"><article class="card"><div class="card-title"><div><h2>当前进行中撮合</h2><p>结束后从队列移出，转存到下方账本。</p></div></div><div class="table-wrap"><table><thead><tr><th>订单</th><th>司机</th><th>乘客</th><th>区域</th><th>状态</th></tr></thead><tbody><tr v-for="x in data.active||[]" :key="x.dispatch_match_id"><td>{{x.order_code}}</td><td>{{x.driver_code}}</td><td>{{x.passenger_code}}</td><td>{{x.pickup_zone}} → {{x.dropoff_zone}}</td><td>{{statuses[x.status]||x.status}}</td></tr></tbody></table></div></article>
      <article class="card insight"><div class="card-title"><div><h2>选中订单详情</h2><p>点击已落账记录查看完整字段。</p></div></div><template v-if="selected"><div class="route"><b>{{selected.pickup_zone}}</b><i>→</i><b>{{selected.dropoff_zone}}</b><span>{{selected.order_code}} · {{statuses[selected.status]}}</span></div><table><tbody><tr v-for="(v,k) in selected" :key="k"><td>{{k}}</td><td>{{v==null?'—':v}}</td></tr></tbody></table></template></article></div>
    <article class="card"><div class="card-title"><div><h2>已落账模拟行程</h2><p>每页 50 条；包含完成、取消、未分配，不把取消冒充真实 Trip。</p></div></div><div class="table-wrap"><table><thead><tr><th>结束</th><th>订单</th><th>乘客</th><th>司机</th><th>平台</th><th>区域</th><th>里程</th><th>基础车费</th><th>状态</th></tr></thead><tbody><tr v-for="t in currentRows" :key="t.simulated_trip_id" @click="selected=t"><td>{{nyLabel(t.actual_end_at)}}</td><td>{{t.order_code}}</td><td>{{t.passenger_code}}</td><td>{{t.driver_code||'—'}}</td><td>{{t.platform_name}}</td><td>{{t.pickup_zone}} → {{t.dropoff_zone}}</td><td>{{t.trip_miles??'—'}}</td><td>{{t.base_passenger_fare??'—'}}</td><td>{{statuses[t.status]}}</td></tr></tbody></table></div><div class="explorer-pages"><span>第 {{page}} 页</span><div><button :disabled="page<=1" @click="page--;load()">上一页</button><button :disabled="!data.hasMore" @click="page++;load()">下一页</button></div></div></article>
  </template>
  <template v-else-if="section==='drivers'">
    <div class="page-note">司机评分与文字评价均由已完成的模拟行程确定性生成，不是 TLC 真实乘客反馈。取消、未分配和进行中行程不参与评分；少量评价不宜用于司机排名。</div>
    <div class="kpis">
      <article><span>已生成模拟评价</span><strong>{{f(reviews.summary?.review_count)}}</strong><small>一条已完成行程对应一条</small></article>
      <article><span>模拟平均评分</span><strong>{{reviews.summary?.average_rating??'—'}}<small v-if="reviews.summary?.average_rating"> / 5</small></strong></article>
      <article><span>1–2 分评价</span><strong>{{f(reviews.summary?.low_rating_count)}}</strong><small>仅供服务复核线索</small></article>
    </div>
    <div class="grid driver-layout">
      <article class="card"><div class="card-title"><div><h2>实时司机工作量与评分</h2><p>评分旁显示评价数；少于 5 条时只作为个案观察。</p></div></div><div class="table-wrap"><table><thead><tr><th>司机</th><th>完成</th><th>取消</th><th>评价</th><th>模拟均分</th><th>当前</th></tr></thead><tbody><tr v-for="d in data.rows||[]" :key="d.driver_id" @click="driverId=String(d.driver_id)" :class="{selected:driverId===String(d.driver_id)}"><td>{{d.driver_code}}</td><td>{{f(d.completed)}}</td><td>{{f(d.cancelled)}}</td><td>{{f(d.review_count)}}</td><td>{{d.average_rating??'—'}}<small v-if="Number(d.review_count)>0&&Number(d.review_count)<5"> · 样本少</small></td><td>{{d.busy?'进行中':'空闲'}}</td></tr></tbody></table></div></article>
      <article class="card"><div class="card-title"><div><h2>司机行程与模拟评价</h2><p>点击左侧司机查看逐单记录；仅已完成订单有评价。</p></div></div><BaseChart v-if="driverScores.length" height="210px" :option="{tooltip:{trigger:'axis'},grid:{left:45,right:16,top:16,bottom:48},xAxis:{type:'category',data:driverScores.map(x=>nyLabel(x.hour_at)),axisLabel:{rotate:35}},yAxis:{type:'value',min:1,max:5},series:[{name:'小时均分',type:'line',data:driverScores.map(x=>Number(x.average_rating)),smooth:true,lineStyle:{color:'#285f7d'},itemStyle:{color:'#285f7d'}}]}" /><p v-if="driverScores.length" class="notice">每点为该小时新增评价的均分；评价数量见下方逐单记录。</p><div class="timeline"><div v-for="t in driverTimeline" :key="t.order_code" class="portal-order"><div><b>{{t.order_code}} · {{statuses[t.status]}}</b><small>{{t.pickup_zone}} → {{t.dropoff_zone}}</small><small v-if="t.rating">{{'★'.repeat(Number(t.rating))}}{{'☆'.repeat(5-Number(t.rating))}} · {{t.review_text}}</small></div><small>{{nyLabel(t.actual_end_at)}}</small></div><div v-if="!driverTimeline.length" class="empty-inline">尚无已落账行程。</div></div></article>
    </div>
    <article class="card"><div class="card-title"><div><h2>逐条模拟评价</h2><p>随模拟时间生成，回拨后与行程账本一同重建。此处为文字筛选，尚未接入 W12 的 BM25 与向量检索。</p></div><DataBadge kind="SYNTHETIC" /></div>
      <div class="toolbar"><label>评价、司机或订单<input v-model="reviewQuery" @keyup.enter="load" placeholder="输入关键词"></label><label>星级<select v-model="reviewRating" @change="load"><option value="">全部</option><option v-for="n in [5,4,3,2,1]" :key="n" :value="String(n)">{{n}} 星</option></select></label><button @click="load">检索评价</button></div>
      <div class="table-wrap"><table><thead><tr><th>完成时刻</th><th>订单</th><th>司机</th><th>乘客</th><th>星级</th><th>模拟评价</th></tr></thead><tbody><tr v-for="r in reviews.rows||[]" :key="r.review_id"><td>{{nyLabel(r.reviewed_at)}}</td><td>{{r.order_code}}</td><td>{{r.driver_code}}</td><td>{{r.passenger_code}}</td><td>{{r.rating}} / 5</td><td>{{r.review_text}}</td></tr></tbody></table><div v-if="!reviews.rows?.length" class="empty-inline">当前条件下暂无模拟评价。</div></div>
    </article>
  </template>
  <template v-else-if="section==='service'"><div class="kpis"><article><span>进入流程的请求</span><strong>{{f(totalRequests)}}</strong></article><article><span>等待 / 已撮合</span><strong>{{f(data.waiting)}} / {{f(data.matched)}}</strong></article><article><span>完成 / 取消</span><strong>{{f(ledger.completed)}} / {{f(ledger.cancelled)}}</strong></article><article><span>已结束请求取消率</span><strong>{{pct(ledger.cancelled,Object.values(ledger).reduce((a,b)=>a+b,0))}}</strong></article></div>
    <div class="grid two"><article class="card"><div class="card-title"><div><h2>当前漏斗</h2><p>使用队列和已落账行程，不读取预设订单终态。</p></div></div><BaseChart :option="{tooltip:{trigger:'axis'},grid:{left:110,right:20,top:8,bottom:25},xAxis:{type:'value'},yAxis:{type:'category',data:['已完成','行程中/已撮合','等待司机','取消','未分配']},series:[{type:'bar',data:[ledger.completed||0,data.matched||0,data.waiting||0,ledger.cancelled||0,ledger.unassigned||0],itemStyle:{color:'#285f7d'}}]}" /></article><article class="card"><div class="card-title"><div><h2>取消原因</h2><p>仅来自动态运行后保存的取消记录。</p></div></div><BaseChart :option="{tooltip:{trigger:'item'},series:[{type:'pie',radius:['42%','70%'],data:(data.reasons||[]).map(x=>({name:x.reason,value:x.count}))}]}" /></article></div><article class="card"><div class="card-title"><div><h2>取消较多区域</h2><p>结合已结束订单量判断，避免只看绝对数。</p></div></div><div class="table-wrap"><table><thead><tr><th>区域</th><th>已结束请求</th><th>取消</th><th>取消占比</th></tr></thead><tbody><tr v-for="z in data.byZone||[]" :key="z.zone_name"><td>{{z.zone_name}}</td><td>{{f(z.total)}}</td><td>{{f(z.cancelled)}}</td><td>{{pct(z.cancelled,z.total)}}</td></tr></tbody></table></div></article></template>
  <template v-else-if="section==='diagnostics'"><div class="kpis"><article><span>观察区域</span><strong>{{f(rows.length)}}</strong></article><article><span>当前有信号</span><strong>{{f(flagged.length)}}</strong></article><article><span>供给不足</span><strong>{{f(flagged.filter(x=>x.signal==='供给不足').length)}}</strong></article><article><span>取消偏高</span><strong>{{f(flagged.filter(x=>x.signal==='取消偏高').length)}}</strong></article></div>
    <article class="card"><div class="card-title"><div><h2>运行时异常与应对建议</h2><p>基于当前供需与已落账结果计算。阈值是教学规则，建议需复核后执行。</p></div><DataBadge kind="SYNTHETIC" /></div><div class="table-wrap"><table><thead><tr><th>区域</th><th>信号</th><th>等待</th><th>可接司机</th><th>已结束</th><th>取消</th><th>平均等候</th><th>建议</th></tr></thead><tbody><tr v-for="z in rows" :key="z.zone_id"><td>{{z.zone_name}}</td><td><b :class="z.signal==='正常'?'pass':'warn'">{{z.signal}}</b></td><td>{{f(z.waiting)}}</td><td>{{f(z.available)}}</td><td>{{f(z.total)}}</td><td>{{f(z.cancelled)}} ({{pct(z.cancelled,z.total)}})</td><td>{{z.wait_seconds??'—'}} 秒</td><td>{{advice(z.signal)}}</td></tr></tbody></table></div><p class="notice">触发阈值：需求比运力多 2 单、运力比需求多 5 辆；取消率至少 10 单且达到 20%；平均等候 600 秒。</p></article></template>
  <div v-if="!error&&section!=='overview'&&!loading&&!(data.rows?.length||data.archived?.length||data.active?.length||data.ledger?.length||data.reasons?.length)" class="empty-inline">此时刻尚无可分析的已落账结果。到“动态城市总览”运行模拟时钟后会逐步出现。</div>
</div></template>
