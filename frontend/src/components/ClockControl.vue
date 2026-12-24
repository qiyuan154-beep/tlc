<script setup>
import {computed,inject,ref,watch} from 'vue'
import {nyClockLabel,toNyInput} from '../time'
const globalClock=inject('globalClock'),value=ref(''),speed=ref(10),saving=ref(false),dirty=ref(false),error=ref('')
const minValue=computed(()=>toNyInput(globalClock.state.clock?.window_start))
const maxValue=computed(()=>toNyInput(globalClock.state.clock?.window_end))
const atEnd=computed(()=>Boolean(value.value&&maxValue.value&&value.value>=maxValue.value))
function syncFromClock(clock){
  if(!clock)return
  value.value=toNyInput(clock.simulated_at)
  speed.value=Number(clock.speed_multiplier)
}
watch(()=>globalClock.state.clock,c=>{
  // The server clock is polled every second. Once the user starts editing,
  // keep the draft values until a control button submits them.
  if(!dirty.value&&!saving.value)syncFromClock(c)
},{immediate:true})
async function send(payload){
  saving.value=true
  try{
    await globalClock.control(payload)
    dirty.value=false
    error.value=''
    syncFromClock(globalClock.state.clock)
  }catch(e){
    error.value=e instanceof TypeError?'无法连接后端 API。请重新运行 scripts/Start-All.ps1，并检查 3000 端口。':e.message
  }finally{saving.value=false}
}
const setTime=()=>send({currentTime:value.value,state:'paused',speedMultiplier:speed.value})
const run=()=>send({currentTime:atEnd.value?minValue.value:value.value,state:'running',speedMultiplier:speed.value})
const pause=()=>send({state:'paused'})
</script>

<template><article class="clock-control">
  <div><small>项目统一模拟时钟</small><h2>选择一个时刻，所有页面同步变化</h2><p>突发情况已提前写入数据库；运行到对应时段时会自动出现，不需要手动选择事件类型。</p></div>
  <label>纽约模拟时刻<input v-model="value" type="datetime-local" step="1" :min="minValue" :max="maxValue" @input="dirty=true"><small v-if="globalClock.state.clock">可运行范围：{{nyClockLabel(globalClock.state.clock.window_start)}} — {{nyClockLabel(globalClock.state.clock.window_end)}}</small><small v-if="atEnd" class="clock-boundary">已经到达终点；再次运行将从起点重新播放。</small></label>
  <label>运行速度<select v-model.number="speed" @change="dirty=true"><option :value="1">1×（实时）</option><option :value="10">10×（推荐观察队列）</option><option :value="30">30×</option><option :value="60">60×（1秒=1分钟）</option><option :value="120">120×（快速浏览）</option></select></label>
  <div class="clock-actions"><button :disabled="saving" @click="setTime">定位并暂停</button><button class="active" :disabled="saving" @click="run">{{atEnd?'从头重新运行':'从此刻运行'}}</button><button :disabled="saving" @click="pause">暂停</button></div>
  <p v-if="error" class="notice" role="alert">{{error}}</p>
</article></template>

