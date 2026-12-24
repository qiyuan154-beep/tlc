<script setup>
import {computed,inject} from 'vue'
import {nyClockLabel} from '../time'
const globalClock=inject('globalClock')
const s=computed(()=>globalClock.state)
</script>

<template><section class="dynamic-pulse" v-if="s.clock">
  <div class="pulse-time"><span>全局模拟时间</span><strong>{{nyClockLabel(s.clock.simulated_at)}}</strong><small>{{s.clock.reached_end?'已到仿真终点':s.clock.clock_state==='running'?'后台运行中':'已暂停'}} · {{Number(s.clock.speed_multiplier)}}×</small></div>
  <div><span>等待请求</span><strong>{{Number(s.totals.waiting_requests||0).toLocaleString()}}</strong></div>
  <div><span>可接单司机</span><strong>{{Number(s.totals.available_drivers||0).toLocaleString()}}</strong><small>含即将结束 {{Number(s.totals.finishing_drivers||0).toLocaleString()}}</small></div>
  <div><span>进行中行程</span><strong>{{Number(s.totals.active_trips||0).toLocaleString()}}</strong></div>
  <div class="pulse-incident"><span>当前动态事件</span><strong>{{s.activeIncidents.length}}</strong><small v-if="s.activeIncidents[0]">{{s.activeIncidents[0].zone_name}} · {{s.activeIncidents[0].title}}</small><small v-else>当前无预埋事件生效</small></div>
</section></template>

