<script setup>
import {computed,onMounted,ref,watch} from 'vue'
import {api} from '../api'
const catalog=ref([]),schema=ref('core'),table=ref(''),column=ref(''),q=ref(''),page=ref(1)
const rows=ref([]),columns=ref([]),hasMore=ref(false),busy=ref(false),error=ref('')
const schemas=computed(()=>[...new Set(catalog.value.map(x=>x.schema_name))])
const tables=computed(()=>catalog.value.filter(x=>x.schema_name===schema.value))
const selected=computed(()=>tables.value.find(x=>x.table_name===table.value))
async function load(){
  if(!table.value)return
  busy.value=true;error.value=''
  try{const result=(await api('/data/rows',{schema:schema.value,table:table.value,column:column.value,q:q.value,page:page.value,limit:30})).data;rows.value=result.rows;columns.value=result.columns;hasMore.value=result.hasMore}
  catch(e){error.value=e.message}finally{busy.value=false}
}
function search(){page.value=1;load()}
watch(schema,()=>{table.value=tables.value[0]?.table_name||''})
watch(table,()=>{column.value='';q.value='';page.value=1;load()})
onMounted(async()=>{try{catalog.value=(await api('/data/catalog')).data;table.value=tables.value.find(x=>x.table_name==='trip_sample')?.table_name||tables.value[0]?.table_name||''}catch(e){error.value=e.message}})
const cell=value=>value==null?'—':typeof value==='object'?JSON.stringify(value):String(value)
</script>
<template><article class="card data-explorer"><div class="card-title"><div><h2>项目数据检索</h2><p>raw、core、sim、analytics、knowledge 表按页读取；可指定字段查询，不受上方图表展示条数限制。</p></div></div>
  <div class="toolbar"><label>Schema<select v-model="schema"><option v-for="s in schemas" :key="s">{{s}}</option></select></label><label>数据表<select v-model="table"><option v-for="t in tables" :key="t.table_name">{{t.table_name}}</option></select></label><label>检索字段<select v-model="column"><option value="">选择字段</option><option v-for="c in selected?.columns||[]" :key="c">{{c}}</option></select></label><label>检索内容<input v-model="q" placeholder="编号、时间或文本" @keyup.enter="search"></label><button class="active" :disabled="busy" @click="search">检索</button></div>
  <div v-if="error" class="state error">{{error}}</div><div v-else-if="busy" class="state">正在读取…</div><div v-else class="table-wrap"><table><thead><tr><th v-for="c in columns" :key="c">{{c}}</th></tr></thead><tbody><tr v-for="(row,i) in rows" :key="i"><td v-for="c in columns" :key="c" :title="cell(row[c])">{{cell(row[c])}}</td></tr></tbody></table><div v-if="!rows.length" class="empty-inline">当前没有记录。可切换数据表或检索条件。</div></div>
  <div class="explorer-pages"><span>第 {{page}} 页 · {{rows.length}} 条</span><div><button :disabled="page<=1||busy" @click="page--;load()">上一页</button><button :disabled="!hasMore||busy" @click="page++;load()">下一页</button></div></div>
  <p class="notice">数据来源以表中 source_label 为准。此处只读；账号密码哈希不会通过检索接口输出。</p>
</article></template>
