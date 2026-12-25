# NYC Mobility Intelligence

一个从零构建的 **NYC TLC 城市网约车运营分析与智能决策支持项目**。技术栈为 PostgreSQL + Python + Node.js/Express + Vue 3/Vite + ECharts，不使用 Docker。

项目把数据可信度当作一等公民：

- `REAL_TLC_SAMPLE`：来自官方 HVFHV Parquet 的分层真实样本。
- `REAL_TLC_DERIVED`：在外部 Parquet 全量扫描后生成的聚合指标。
- `SYNTHETIC`：基于真实行程时间与区域约束生成的司机、乘客和运营事件。
- `SCENARIO_INJECTED`：在明确假设下重放的策略实验。

取消请求独立生成，数据库约束禁止它关联真实已完成行程；地图 OD 连线只代表 Taxi Zone 间关系，不冒充 GPS 轨迹。

## 1. 项目结构

```text
tlc/
├─ config/                 项目参数与平台映射
├─ data/                   raw 外部原始、derived 中间结果、geo 区划
├─ sql/                    数据库 schema、基础表、视图、运行时函数、分析 SQL、验证
├─ python/src/tlc_pipeline 下载/检查/聚合/抽样/导入/模拟/实验 CLI
├─ backend/                Express REST API
├─ frontend/               Vue 3 历史数据与动态模拟双视角看板
├─ scripts/                Windows PowerShell 启停与验证
├─ docs/                   架构、口径、数据字典、运行记录
└─ runtime/                项目私有 PostgreSQL 数据与日志（不提交）
```

## 2. 本机已核查环境

开发时检测到 Python 3.12.5、Node 20.20.2、npm 10.8.2、Git 2.55 与 PostgreSQL 18.6。未发现已运行的 PostgreSQL Windows 服务，因此项目提供 `scripts/Start-Postgres.ps1`，在 `runtime/postgres` 初始化仅属于本项目的数据库实例，当前默认端口 `15432`。`Start-All.ps1` 从 `.env` 读取端口，并在报告 API 就绪前实际检查数据库连接。

## 3. 首次安装

在 PowerShell 中进入项目根目录：

```powershell
Set-ExecutionPolicy -Scope Process Bypass
.\scripts\Setup.ps1
.\scripts\Initialize-Database.ps1
```

`Setup.ps1` 会创建 `.venv`、安装 Python/Node 依赖并从 `.env.example` 生成 `.env`。不要把 `.env` 提交到 Git。项目私有数据库只监听 `127.0.0.1`，开发模式使用 `trust`；如需局域网或生产部署，必须切换为 SCRAM 强密码。

## 4. 先跑小规模端到端

如果你手动下载数据（推荐），把官方文件放入 `data/raw/`，然后运行：

```powershell
.\scripts\Process-Local-Data.ps1 -Months '2025-01' -SampleRows 20000 -SimulationTrips 5000
```

完整操作见 `docs/数据下载与导入操作步骤.md`。

如果希望脚本下载，才使用下面的可选命令：

```powershell
.\scripts\Run-Data-Pipeline.ps1 -Months '2025-01' -SampleRows 20000 -SimulationTrips 5000
```

脚本依次执行：可恢复下载 → 官方字段检查 → 全量聚合 → 分层抽样 → 数据库初始化 → COPY 导入 → 连续时空运营仿真 → 策略实验 → 质量验证。

注意：即使数据库只装入 2 万样本，`download` 仍会保存完整月度 Parquet。下载中断时保留 `.part`，再次执行会使用 HTTP Range 续传。`manifest.json` 保存 URL、大小、ETag、SHA-256 与批次信息。

小规模确认后扩展为目标规模：

```powershell
.\scripts\Run-Data-Pipeline.ps1 -Months '2024-06:2025-05' -SampleRows 2500000 -SimulationTrips 1000000
```

当前一年原始数据共 239,856,188 条行程，不直接全量塞入 PostgreSQL：DuckDB 直接扫描 Parquet 生成全量小时/区域与 OD 聚合，PostgreSQL 保存 250 万分层样本及聚合结果。

当前数据库保留 250 万条真实分层样本，上车时间覆盖纽约当地时间 2024-06-01 00:00:21 至 2025-05-31 23:59:59。模拟输入按时间从这 250 万条中均匀选取 100 万条，使动态批次覆盖完整一年的上车日期。100 万条是一年范围内的总量；最后一单可能跨日下车，因此模拟窗口结束时间略晚于 2025-06-01 00:00。

## 5. 启动 API 与看板

```powershell
.\scripts\Start-All.ps1
```

- 前端：`http://127.0.0.1:5173`
- API：`http://127.0.0.1:3000/api/health`
- 日志：`runtime/logs/`

`Start-All.ps1` 会检查 PostgreSQL、API 和前端是否真正可访问；已有健康服务会复用，缺失的服务才启动。后端以普通 Node 进程运行，日志写入带启动时间的 `api-*.out.log` / `api-*.err.log`。如果浏览器显示 `ERR_CONNECTION_REFUSED`，先重新运行上述脚本并检查其就绪结果；仅打开前端页面不代表 API 仍在运行。后端代码修改后需结束旧后端进程，再运行脚本加载新代码。

看板导航分为两列：左侧“历史数据库”展示城市运营总览、区域交互热力地图、OD 流向与 Trip 详情、司机运营时间轴、乘客与服务漏斗、异常诊断及策略实验；右侧“动态模拟”展示对应的动态页面，新增独立的“实时策略分析”页。顶部可在两列间切换。乘客端和司机端代码与原路由保留，但暂不显示在导航中；独立的 2 小时订单回放页面和接口已删除。

历史总览底部提供项目数据检索，覆盖项目 schema 中的基础表。可按表、字段和关键词逐页查询，图表未展示的行也可检索；密码哈希不在检索结果中。历史页面使用已导入或已保存的分析数据，不跟随模拟时钟变化。历史司机和服务页中标明的合成档案仍属离线模拟结果，不应解释为 TLC 真实司机或取消率。

所有时间筛选与图表按 `America/New_York` 解释。动态总览设置运行/暂停、时刻和倍速，右侧动态页面共用数据库中的项目时钟，并约每 2 秒刷新。后端每秒推进数据库运行时：`sim.order_request` 是不变的订单计划源，A 表 `sim.passenger_request` 保存当前等待请求，B 表 `sim.driver_offer` 保存当前司机候选，C 表 `sim.dispatch_match` 保存已撮合但尚未结束的行程。订单结束后从 A/B/C 移除并归档到 `sim.simulated_trip`；右侧六类分析以这个累积账本及当前队列为数据来源。完成、取消和未分配记录不会丢失。

每次启动后端都会把运行时清到当前仿真窗口起点；向后调整时钟也会清空并用固定种子确定性重放到目标时刻，向前调整则只增量处理，避免重复行程。数据库同时校验司机和乘客不能在重叠时段参与两单。地图上的点和连线仍然只表示 Taxi Zone 级位置及关系，不冒充 GPS 轨迹。

“动态供需与撮合”用于观察当前等待乘客、空闲或临近结束司机、活动行程、自动发生的预置事件与对应策略。历史页的 TLC 指标、离线合成档案和右侧动态账本分别标注来源；地图仍只表达 Taxi Zone 级关系。

“动态司机运营时间轴”新增逐单合成评分、评价文本、每小时均分和评价筛选。仅已完成的动态行程生成评价；回拨时间时与动态行程一同重建。`sql/22_contextual_review_materials.sql` 提供每星 200 条、共 1,000 条不重复材料，并按该次行程的时段、等待、时长、里程、费用和车速选择上下文、填入真实模拟数值。建表和基础规则见 `sql/17_driver_reviews.sql`，详细口径见 `docs/模拟司机评价.md`。这些评价不是 TLC 真实乘客反馈，评价文本检索也尚未接入 W12 的 BM25/向量检索。

“历史数据库 → 司机评价归档与检索”读取独立 `feedback` schema：生成评价时同步归档，回拨模拟时间后仍保留；同一批次订单重放只计一次评分。建表脚本为 `sql/18_feedback_archive.sql`。归档文字仍为合成材料，不能与 TLC 官方资料混为一类。

“实时策略分析”把运行时触发的策略案例写入独立的 `analytics.live_strategy_case`，回拨时间或重启后仍保留。可按区域查看证据、行动步骤和人工复核状态；DeepSeek 解读为可选功能，需在 `.env` 配置 `DEEPSEEK_API_KEY`，且只在手动点击时调用。实施范围、数据口径和后续精度改进见 `docs/实时策略分析实施清单.md`。

分析接口在后端内存中缓存已完成的结果：历史分析按筛选条件缓存最多 30 分钟；动态分析在数据不变时复用结果，模拟时钟推进、重新定位或乘客/司机操作成功后立即失效。缓存限制为 160 项、64 MB，并在后端进程重启时自动清空；重新导入数据后请重启后端。窄屏侧栏可点击遮罩、关闭按钮或按 Esc 关闭。

乘客端 `/passenger` 与司机端 `/driver-live` 使用同一全局模拟时钟和合成演示身份。乘客可发单、取消；司机可按区域上线或下线，接同平台同区域的等待请求，随后开始、完成行程。新操作写入 `sim.interactive_request`、`sim.interactive_driver_state`、`sim.interactive_match`，管理员动态供需地图约每 2 秒同步。请求被接单后从等待点位移出，司机也从空闲点位移出；完成后司机位置更新到目的区域。取消和完成的记录保留在交互表。时钟回拨或后端重启会创建新运行时批次，旧批次操作退出当前地图并保留历史状态。地图按 Taxi Zone 汇总，绝不表示个人 GPS。当前身份选择只是教学演示，尚未提供安全登录、真实派单或支付；手动交互行程不写入 TLC 真实行程表。

当前模拟器默认以 20% 的概率对每条候选行程独立抽取合成取消请求，因此实际取消数随固定种子复现，但不强制等于 10,000。取消请求独立于真实已完成 Trip，用于派单前、接单后、到达后三阶段分析。20% 是教学仿真参数，不是 TLC 或任何平台的真实取消率；修改算法后需重新运行 `simulate` 才能更新历史页已有批次。

如果旧版在 `core.hourly_zone_metric` 因 2025-03-09 夏令时重复键中断，已有 Parquet、聚合和 250 万样本无需重算。更新代码后从项目根目录继续：

```powershell
.\scripts\Start-Postgres.ps1
.\.venv\Scripts\tlc.exe init-db
.\.venv\Scripts\tlc.exe load --seed 20251103
.\.venv\Scripts\tlc.exe simulate --target 1000000 --seed 20251103
.\.venv\Scripts\tlc.exe experiment
.\.venv\Scripts\tlc.exe validate
```

`load` 会重新装载 core 层；修复版在纽约本地时间转成 `timestamptz` 后合并夏令时折叠键，并按行程数重新加权平均值，因此不丢弃冲突小时的订单。对春季夏令时不存在时段造成的极个别时间倒置记录，保留下车时刻并按原始行程秒数回推上车时刻。

## 6. Python CLI

```powershell
.\.venv\Scripts\tlc.exe --help
.\.venv\Scripts\tlc.exe doctor
.\.venv\Scripts\tlc.exe download --months 2025-01
.\.venv\Scripts\tlc.exe prepare-zones
.\.venv\Scripts\tlc.exe inspect
.\.venv\Scripts\tlc.exe aggregate
.\.venv\Scripts\tlc.exe sample --target 2500000 --seed 20251103
.\.venv\Scripts\tlc.exe init-db
.\.venv\Scripts\tlc.exe load --seed 20251103
.\.venv\Scripts\tlc.exe simulate --target 1000000 --seed 20251103
.\.venv\Scripts\tlc.exe experiment
.\.venv\Scripts\tlc.exe validate
```

同一源文件、参数和种子会生成稳定样本；模拟批次、抽样种子、配置和来源都可追溯。

## 7. 验证

```powershell
.\scripts\Verify.ps1
.\.venv\Scripts\tlc.exe validate
```

第一条运行 Python 单测、Node 单测、后端语法检查和前端生产构建；第二条检查实际数据库约束和数据质量。任何未实际运行的检查都不会被写成“已通过”，详见 `docs/验证记录.md`。

## 8. 官方数据

- Trip Record Data：https://www.nyc.gov/site/tlc/about/tlc-trip-record-data.page
- HVFHV 字段字典：https://www.nyc.gov/assets/tlc/downloads/pdf/data_dictionary_trip_records_hvfhs.pdf
- Taxi Zone lookup：https://d37ci6vzurychx.cloudfront.net/misc/taxi_zone_lookup.csv
- Taxi Zone shapes：https://d37ci6vzurychx.cloudfront.net/misc/taxi_zones.zip

官方说明提示数据由服务商报送，TLC 不保证完整性或绝对准确性；看板中的“真实”表示真实公开来源，不代表无误。

## 9. 官方资料混合检索

项目已在独立 `rag` schema 对官方 PDF 建立 pgvector 512 维段落向量、课程同款 BM25 和 RRF 混合检索。历史数据库新增“官方资料检索与评测”页，实时策略案例可按需检索相关官方段落。首次或重建运行 `./scripts/Initialize-Rag.ps1`；语料、18 个标准答案问题、实测指标和失败案例见 `docs/W12_检索实施与评估.md`。`knowledge.document` 原有 `embedding_json` 仍是旧占位字段，不是本次向量列。

