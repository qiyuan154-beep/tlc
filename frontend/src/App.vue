<script setup>
import { computed,onBeforeUnmount,onMounted,provide,reactive,ref,watch } from 'vue'
import { useRoute } from 'vue-router'
import { api,apiPost } from './api'
import {nyClockLabel,toNyInput} from './time'
import DynamicPulse from './components/DynamicPulse.vue'

const route=useRoute(),open=ref(false)
const filters=reactive({start:'',end:'',platform:'',zoneId:''})
provide('filters',filters)
const dynamicState=reactive({clock:null,totals:{},activeIncidents:[],nextIncident:null,error:''})
let nextRefreshAfter=0
async function refreshDynamic(){if(Date.now()<nextRefreshAfter)return;try{Object.assign(dynamicState,(await api('/dynamic/summary')).data,{error:''});nextRefreshAfter=0}catch(e){dynamicState.error=e instanceof TypeError?'后端 API 未连接，请运行 scripts/Start-All.ps1。':e.message;nextRefreshAfter=Date.now()+5000}}
async function control(payload){dynamicState.clock=(await apiPost('/clock',payload)).data;nextRefreshAfter=0;await refreshDynamic()}
provide('globalClock',{state:dynamicState,refresh:refreshDynamic,control})
let clockTimer
function onKeydown(event){if(event.key==='Escape')open.value=false}
onMounted(async()=>{try{const meta=(await api('/meta/filters')).data;filters.start=toNyInput(meta.range?.min_at);filters.end=toNyInput(meta.range?.max_at)}catch{}if(dynamicMode.value)await refreshDynamic();clockTimer=setInterval(()=>{if(dynamicMode.value)refreshDynamic()},1000);window.addEventListener('keydown',onKeydown)})
onBeforeUnmount(()=>{clearInterval(clockTimer);window.removeEventListener('keydown',onKeydown)})
watch(()=>route.path,()=>open.value=false)
const title=computed(()=>route.meta.title||'运营分析')
const dynamicMode=computed(()=>route.path.startsWith('/live')||route.path==='/passenger'||route.path==='/driver-live')
watch(dynamicMode,active=>{if(active)refreshDynamic()})
const historical=[['/','◫','城市运营总览'],['/zones','⌖','区域交互热力地图'],['/trips','⇄','OD 流向与 Trip 详情'],['/drivers','◷','司机运营时间轴'],['/driver-feedback','★','司机评价归档与检索'],['/knowledge','◇','官方资料检索与评测'],['/service','▽','乘客与服务漏斗'],['/diagnostics','⚑','异常诊断及策略实验']]
const dynamic=[['/live','◫','动态城市总览'],['/live/dispatch','◎','动态供需与撮合'],['/live/strategy','⚑','实时策略分析'],['/live/zones','⌖','动态区域热力地图'],['/live/trips','⇄','动态 OD 与 Trip 详情'],['/live/drivers','◷','动态司机运营时间轴'],['/live/service','▽','动态乘客与服务漏斗'],['/live/diagnostics','⚑','动态异常诊断及策略']]
</script>
<template>
  <div class="shell">
    <button v-if="open" class="sidebar-backdrop" aria-label="关闭导航" @click="open=false"></button>
    <aside id="project-sidebar" :class="{open}" aria-label="项目导航"><div class="brand"><span class="brand-mark">NY</span><div><strong>城市出行研判</strong><small>NYC TLC 运营分析</small></div><button class="sidebar-close" aria-label="关闭导航" @click="open=false">×</button></div><div class="nav-columns"><div class="nav-column" :class="{current:!dynamicMode}"><RouterLink to="/" class="nav-heading" @click="open=false">历史数据库 <span>01</span></RouterLink><nav><RouterLink v-for="n in historical" :key="n[0]" :to="n[0]" @click="open=false"><b>{{n[1]}}</b><span>{{n[2]}}</span></RouterLink></nav></div><div class="nav-column" :class="{current:dynamicMode}"><RouterLink to="/live" class="nav-heading" @click="open=false">动态模拟 <span>02</span></RouterLink><nav><RouterLink v-for="n in dynamic" :key="n[0]" :to="n[0]" @click="open=false"><b>{{n[1]}}</b><span>{{n[2]}}</span></RouterLink></nav></div></div><div class="legend"><strong>数据口径</strong><span><i class="real"></i>历史真实数据及聚合</span><span><i class="synth"></i>动态合成运营结果</span><span><i class="scenario"></i>策略规则建议</span></div></aside>
    <main><header><button class="menu" :aria-expanded="open" aria-controls="project-sidebar" aria-label="切换导航" @click="open=!open">☰</button><div><small>纽约市 · {{dynamicMode?'动态模拟':'历史数据库'}}</small><h1>{{title}}</h1></div><div class="mode-switch"><RouterLink to="/" :class="{active:!dynamicMode}" @click="open=false">历史数据库</RouterLink><RouterLink to="/live" :class="{active:dynamicMode}" @click="open=false">动态模拟</RouterLink></div><div v-if="dynamicMode" class="live" :class="{ended:dynamicState.clock?.reached_end}"><i></i><span><small>当前模拟时间</small><strong>{{dynamicState.clock?nyClockLabel(dynamicState.clock.simulated_at):'等待动态时钟'}}</strong><em v-if="dynamicState.clock">{{dynamicState.clock.reached_end?'已到仿真终点':dynamicState.clock.clock_state==='running'?'后台运行中':'已暂停'}} · {{Number(dynamicState.clock.speed_multiplier)}}×</em></span></div></header>
      <DynamicPulse v-if="dynamicMode" />
      <div v-if="dynamicMode&&dynamicState.error" class="page-note" role="alert">{{dynamicState.error}}</div>
      <RouterView :key="route.path+JSON.stringify(filters)" />
    </main>
  </div>
</template>

