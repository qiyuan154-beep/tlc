<script setup>defineProps({kind:{type:String,default:'REAL_TLC_DERIVED'}})</script>
<template><span class="data-badge" :class="kind.toLowerCase()">{{({REAL_TLC_DERIVED:'真实聚合',REAL_TLC_SAMPLE:'真实样本',SYNTHETIC:'合成运营',SYNTHETIC_ESTIMATE:'合成估计',SCENARIO_INJECTED:'策略情景',MIXED_DERIVED:'混合口径'})[kind]||kind}}</span></template>

