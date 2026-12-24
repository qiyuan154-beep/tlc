<script setup>
import {onMounted,ref} from 'vue'
import {api} from '../api'
import DataBadge from '../components/DataBadge.vue'
import {nyLabel} from '../time'

const data=ref({summary:{},materials:{},drivers:[],reviews:[]}),loading=ref(true),error=ref('')
const q=ref(''),rating=ref(''),page=ref(1)
const fmt=n=>Number(n||0).toLocaleString()
async function load(){
  loading.value=true
  try{data.value=(await api('/feedback',{q:q.value,rating:rating.value,page:page.value})).data;error.value=''}
  catch(e){error.value=e.message}
  finally{loading.value=false}
}
function search(){page.value=1;load()}
onMounted(load)
</script>

<template>
  <div class="page-note">这里保存动态模拟曾生成的司机评价。回拨时间或重启项目不会删除历史归档；同一模拟批次的同一订单再次出现时只记录重放次数。所有评分与文字均为合成数据，不代表真实乘客反馈。</div>
  <div class="toolbar"><DataBadge kind="SYNTHETIC" /><span>材料库 {{fmt(data.materials.total)}} 条 · 每星 200 条 · 按行程时段、等待、里程与费用生成</span><button @click="load">刷新归档</button></div>
  <div v-if="error" class="state error">{{error}}</div>
  <div v-else>
    <div class="kpis"><article><span>归档评价</span><strong>{{fmt(data.summary.review_count)}}</strong></article><article><span>模拟平均评分</span><strong>{{data.summary.average_rating??'—'}}<small v-if="data.summary.average_rating"> / 5</small></strong></article><article><span>低分评价</span><strong>{{fmt(data.summary.low_rating_count)}}</strong><small>1–2 星</small></article><article><span>订单重放</span><strong>{{fmt(data.summary.replay_count)}}</strong><small>不重复计入均分</small></article></div>
    <article class="card"><div class="card-title"><div><h2>司机评价汇总</h2><p>按模拟批次与司机编号汇总，评价数少于 5 条时不宜比较均分。</p></div></div><div class="table-wrap"><table><thead><tr><th>批次</th><th>司机</th><th>评价数</th><th>模拟均分</th><th>低分数</th><th>最近评价时刻</th></tr></thead><tbody><tr v-for="d in data.drivers" :key="d.simulation_run_key+'-'+d.driver_code"><td>{{d.simulation_run_key}}</td><td>{{d.driver_code}}</td><td>{{fmt(d.review_count)}}</td><td>{{d.average_rating}} <small v-if="Number(d.review_count)<5">· 样本少</small></td><td>{{fmt(d.low_rating_count)}}</td><td>{{nyLabel(d.last_trip_at)}}</td></tr></tbody></table><div v-if="!data.drivers.length" class="empty-inline">暂无符合条件的司机。</div></div></article>
    <article class="card"><div class="card-title"><div><h2>历史评价检索</h2><p>可按司机编号、订单号或评价文字查找。当前为文字筛选；BM25 和向量检索将在 W12 阶段接入。</p></div></div><div class="toolbar"><label>关键词<input v-model="q" @keyup.enter="search" placeholder="司机、订单或评价文字"></label><label>星级<select v-model="rating" @change="search"><option value="">全部</option><option v-for="n in [5,4,3,2,1]" :key="n" :value="String(n)">{{n}} 星</option></select></label><button class="active" @click="search">查询</button></div><div class="table-wrap"><table><thead><tr><th>行程结束</th><th>订单</th><th>司机</th><th>乘客</th><th>星级</th><th>模拟评价</th><th>重放</th></tr></thead><tbody><tr v-for="r in data.reviews" :key="r.archive_review_id"><td>{{nyLabel(r.trip_end_at)}}</td><td>{{r.order_code}}</td><td>{{r.driver_code}}</td><td>{{r.passenger_code}}</td><td>{{r.rating}} / 5</td><td>{{r.review_text}}</td><td>{{r.replay_count}}</td></tr></tbody></table><div v-if="!data.reviews.length" class="empty-inline">当前条件下暂无评价。</div></div><div class="explorer-pages"><span>第 {{page}} 页 <small v-if="loading">· 更新中</small></span><div><button :disabled="page<=1" @click="page--;load()">上一页</button><button :disabled="!data.hasMore" @click="page++;load()">下一页</button></div></div></article>
  </div>
</template>
