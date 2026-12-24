<script setup>
import * as echarts from 'echarts'
import { onBeforeUnmount,onMounted,ref,watch } from 'vue'
const props=defineProps({option:{type:Object,required:true},height:{type:String,default:'360px'}})
const emit=defineEmits(['chart-click','chart-georoam'])
const el=ref(); let chart; let observer
onMounted(()=>{chart=echarts.init(el.value);chart.setOption(props.option);chart.on('click',params=>emit('chart-click',params));chart.on('georoam',()=>{const geo=chart.getOption().geo?.[0];if(geo)emit('chart-georoam',{zoom:geo.zoom,center:geo.center})});observer=new ResizeObserver(()=>chart.resize());observer.observe(el.value)})
watch(()=>props.option,value=>chart?.setOption(value,true),{deep:true})
onBeforeUnmount(()=>{observer?.disconnect();chart?.dispose()})
</script>
<template><div ref="el" :style="{height}" class="chart"></div></template>

