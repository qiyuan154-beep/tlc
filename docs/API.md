# REST API

统一前缀：`/api`。返回结构为 `{ data, meta }`；错误为 `{ error: { code, message, details? } }`。

| 方法 | 路径 | 内容 |
|---|---|---|
| GET | /health | 数据库连通性 |
| GET | /meta/filters | 日期、平台、区域、模拟批次 |
| GET | /overview | 全量衍生总览与时序 |
| GET | /zones/metrics | 区域需求、等待、收入 |
| GET | /zones/geojson | 官方 Taxi Zone GeoJSON |
| GET | /od | Top OD 与区域中心点 |
| GET | /trips | 分层真实样本明细 |
| GET | /drivers/:driverCode/timeline | 合成司机事件轴 |
| GET | /service/funnel | 合成服务漏斗 |
| GET | /diagnostics | 异常与数据质量 |
| GET | /experiments | 情景注入策略结果 |
| GET | /live-strategy/cases?zoneId=&limit= | 持久策略案例，默认最近 30 条 |
| POST | /live-strategy/analyze | 按当前模拟时刻触发一次幂等策略分析 |
| PATCH | /live-strategy/cases/:id | 人工更新状态与备注；JSON `{ "status": "reviewed", "note": "..." }` |
| POST | /live-strategy/cases/:id/followup | 同运行代次推进至少 30 分钟后保存描述性效果回访 |
| POST | /live-strategy/cases/:id/ai | 可选 DeepSeek 解读；需服务端配置密钥 |

通用筛选：`start=YYYY-MM-DD`、`end=YYYY-MM-DD`、`platform=UBER|LYFT|JUNO|VIA`、`zoneId=1..265`。所有 SQL 使用参数绑定，日期范围与枚举经 Zod 验证。

实时策略案例保存在 `analytics.live_strategy_case`，不随模拟时钟回拨删除；`signal_class` 区分合成观测和预置情景。AI 解读与后续窗口快照仅作辅助，不能称为真实平台策略效果。

