<script setup>defineProps({loading:Boolean,error:String,empty:Boolean})</script>
<template><div v-if="loading" class="state">正在读取分析结果…</div><div v-else-if="error" class="state error">{{error}}<small>请确认 PostgreSQL 与后端 API 已启动。</small></div><div v-else-if="empty" class="state">当前筛选条件下暂无数据。</div><slot v-else /></template>

