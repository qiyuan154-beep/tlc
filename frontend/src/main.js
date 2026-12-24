import { createApp } from 'vue'
import { createRouter, createWebHistory } from 'vue-router'
import App from './App.vue'
import Overview from './pages/Overview.vue'
import ZoneMap from './pages/ZoneMap.vue'
import Trips from './pages/Trips.vue'
import Drivers from './pages/Drivers.vue'
import DriverFeedback from './pages/DriverFeedback.vue'
import KnowledgeSearch from './pages/KnowledgeSearch.vue'
import Service from './pages/Service.vue'
import Diagnostics from './pages/Diagnostics.vue'
import DynamicDispatch from './pages/DynamicDispatch.vue'
import LiveStrategy from './pages/LiveStrategy.vue'
import InteractivePortal from './pages/InteractivePortal.vue'
import LiveAnalysis from './pages/LiveAnalysis.vue'
import './styles.css'
import './portal.css'

const router=createRouter({history:createWebHistory(),routes:[
  {path:'/',component:Overview,meta:{title:'城市运营总览'}},
  {path:'/realtime',redirect:'/live'},
  {path:'/dispatch',redirect:'/live/dispatch'},
  {path:'/live',component:LiveAnalysis,props:{section:'overview'},meta:{title:'动态城市总览'}},
  {path:'/live/dispatch',component:DynamicDispatch,meta:{title:'动态供需与撮合'}},
  {path:'/live/strategy',component:LiveStrategy,meta:{title:'实时策略分析'}},
  {path:'/live/zones',component:LiveAnalysis,props:{section:'zones'},meta:{title:'动态区域热力地图'}},
  {path:'/live/od',redirect:'/live/trips'},
  {path:'/live/trips',component:LiveAnalysis,props:{section:'trips'},meta:{title:'动态 OD 流向与 Trip 详情'}},
  {path:'/live/drivers',component:LiveAnalysis,props:{section:'drivers'},meta:{title:'动态司机运营时间轴'}},
  {path:'/live/service',component:LiveAnalysis,props:{section:'service'},meta:{title:'动态乘客与服务漏斗'}},
  {path:'/live/diagnostics',component:LiveAnalysis,props:{section:'diagnostics'},meta:{title:'动态异常诊断及策略'}},
  {path:'/passenger',component:InteractivePortal,props:{role:'passenger'},meta:{title:'乘客端 · 发起打车'}},
  {path:'/driver-live',component:InteractivePortal,props:{role:'driver'},meta:{title:'司机端 · 上线接单'}},
  {path:'/zones',component:ZoneMap,meta:{title:'区域交互热力地图'}},
  {path:'/trips',component:Trips,meta:{title:'OD 流向与 Trip 详情'}},
  {path:'/drivers',component:Drivers,meta:{title:'司机模拟运营时间轴'}},
  {path:'/driver-feedback',component:DriverFeedback,meta:{title:'司机评价归档与检索'}},
  {path:'/knowledge',component:KnowledgeSearch,meta:{title:'官方资料检索与评测'}},
  {path:'/service',component:Service,meta:{title:'乘客与服务漏斗'}},
  {path:'/diagnostics',component:Diagnostics,meta:{title:'异常诊断及策略实验'}},
]})
createApp(App).use(router).mount('#app')

