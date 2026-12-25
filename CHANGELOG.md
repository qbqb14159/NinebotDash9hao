# 版本更新日志（Changelog）

## [v1.7.2-custom.10] - 2026-12-25 (iOS & Android 双端正式版 · Build 53)

- **中国大陆骑行轨迹地图展示 GCJ-02 纠偏（双端对齐）**：在双端 `TripGeoMath` 新增统一展示转换纯函数 `toDisplayCoordinate`（中国大陆自动转 GCJ-02，海外原样保留 WGS-84）；原始落盘 `trackPoints`、归档 JSONL、里程统计与 GPX/CSV 导出永保纯 WGS-84，历史行程无需迁移自动对齐道路。
- **iOS 全量 MapKit 骑行与底图坐标统一**：接入 `TripDetailView`（热力轨迹/起终点/停车点/游标）、`TripPlaybackView`（离线回放与游标）、`TripHistoryStatsView`（多行程足迹）、`TripSharePosterView`（分享海报底图/轨迹/300m 隐私圈）以及 `AppleMapTileProvider`（移除多余的 `gcj02ToWgs84` 反向转换，消除导航切换 Apple 地图底图时的偏移隐患）。
- **导航核心引擎零改动**：双端导航定位与高德瓦片链路继续保持既有的纯 GCJ-02 精准贴路逻辑。

## [v1.7.2-custom.9] - 2026-12-25 (iOS & Android 双端正式版 · Build 52)

- **防室内 GPS 漂移误开骑行记录（双端）**：`CustomRideSessionHub` 新增硬件连接前置门槛——未连接仪表投屏、仪表 Wi-Fi、原车蓝牙或彦阳 BMS 时，禁止仅凭手机 GPS 漂移速度自动开启骑行会话，避免居家长时间误记行程。
- **双端「定制模块专属诊断日志系统」（1:1 对齐）**：新增独立 5×512 KB 滚动 JSONL 存储与 500 条内存热环，覆盖 `SCHED` / `RIDE_HUB` / `TRIP_IO` / `CLOUD_SYNC` / `BLE_KEY` / `YYBMS` / `GUARD_HUD` / `CAST_BOOT` / `NAV_TILE` / `THEME_EXT` 10 大定制模块；256 有界队列满载优先丢弃 `DEBUG`，支持 `DEBUG` 24h 自动回落 `INFO` 与应用退后台/退出 `flushSync(200ms)` 刷盘。
- **排障盲区闭环与零死锁并发加固**：消除 BLE 密钥会话重建空 `catch` 静默吞错、研阳 BMS 丢包盲区（30s 窗口聚合）及 `<100 m` 短程丢弃详情盲区；采用叶锁 `setActiveSessionId` 推送缓存消除跨锁 AB-BA 死锁，并在 iOS 侧将诊断刷新/ZIP 打包/清空全部移至后台线程。
- **双重隐私脱敏与三件套 ZIP 导出**：在复用上游脱敏规则基础上，补充本机路径、iCloud 书签、SAF `content://` URI、`dev#<6hex>` 设备指纹及敏感键名（`bookmark`/`folder_path`/`saf_uri`/`sn`/`lat`/`api_key` 等）全出口脱敏；设置页「诊断与反馈」支持「定制诊断 / 原版日志」分段切换、模块胶囊筛选、一键导出三件套 ZIP（`manifest.json` + `custom-diag.jsonl` + `upstream-recent.txt`）及一键复制可读摘要。

## [v1.7.2-custom.8] - 2026-12-25 (Android 独立 UI 更新版 · Build 51)

- **三档界面风格切换**：设置页新增「液态玻璃（默认） / 纯色悬浮 / 安卓原生」三档切换并持久化，不改动仪表盘画布渲染。
- **硬件 AGSL 液态玻璃与可拖拽透镜底栏**：Android 13+ 启用 AGSL 光学折射与色散渲染；4-Tab 悬浮底栏支持轻点直达与横向拖拽跟手切换，拖动时凸起液态透镜带果冻形变与光学放大。
- **液态玻璃「底栏白底 / 黑底」选项**：开启后底栏透明度与纯色悬浮一致（浅色纯白、深色纯黑），透镜气泡仅折射放大底栏自身与图标文字，不透视页面底层杂字。
- **顶栏护幕与配色统一**：顶栏新增状态栏渐变护幕防滚动叠字，右侧操作钮改为悬浮清澈玻璃胶囊，系统状态栏/导航栏图标随浅深色自适应，统一设置页胶囊按钮蓝白配色。

## [v1.7.2-custom.7] - 2026-12-24 (iOS & Android 双端正式版)

- **海拔降噪与统一 3.0 m 爬升口径**：双端实时记录、历史分析与 GPX 导入统一复用 `RideElevationAccumulator`（`3.0 m` 迟滞）；接入气压计相对高度与纯 GPS 降级过滤（`verticalAccuracy > 20 m`、5 点滑动中值 + 低通滤波）；静止 `< 2.0 km/h` 冻结锚点，停车恢复/换源/定位恢复/时间断口重建锚点并排除无效高度（含 `0.0` 哨兵）。
- **车辆电源三态与行程/投屏解耦**：引入显式 `POWERED_ON` / `POWERED_OFF` / `UNKNOWN` 状态；锁车或未知时禁止仅凭蓝牙连接静止误开行程；任一有效车辆源在线后停投屏不断趟，全部有效车辆源断连后 5 秒防抖自动归档并释放后台定位；低功耗待机保留开机探测能力。
- **无 GPS 遥测完整性与全下游补齐**：采样窗口无有效 GPS 点落盘时按 1 Hz 补写 `(0,0)` 无坐标遥测（缺失速度记 `-1.0` 哨兵）；补齐图表降采样、300 米脱敏海报、里程校准静止判定、详情与回放真分段绘制、GPX 多 `<trkseg>` 导出与导入跨段重置、CSV 缺失速度留空。
- **后台定位看门狗分级退避**：保留行驶中定位中断自动恢复能力，补充 `15s → 45s → 90s` 分级退避与有效恢复重置，诊断日志脱敏不泄露坐标或设备 UUID。

## [v1.7.2-custom.6] - 2026-12-23 (iOS & Android 双端正式版)

- 双端在锁屏等待投屏或中途断屏时继续推进导航、偏航重算与语音引导，并改善移动中定位中断的检测与恢复。
- 修复彦阳 15S 电池到达电量可能持续显示 `--` 的问题，分别判断电量、剩余容量和功率数据是否过期。
- Android 新增到达电量及返程估算、仪表里程与 GPS 校准对照、骑行标签和周期报告脱敏分享；改善同协议电池切换及备用蓝牙通道连接。

## [v1.7.2-custom.5] - 2026-12-23 (iOS 独立定制发版)

- 基于 `v1.7.2-custom.4` 递增定制发版 `v1.7.2-custom.5` (Build 40)，仅发布 iOS 无签名 IPA（Android 端将于 1:1 对齐后发布）。
- **导航到达电量估算与返程判断（手机 + 投屏同源）**：新增 `NavigationEnergyPredictor` 与 `NavigationEnergyOverlay`，严格隔离 BMS 5s / 原车 BLE 45s 字段级新鲜度与容量来源，偏航重算锁定原路线基准并显式标注估算态，规划取消/失败时无损保留正在进行的真实导航进度与目的地。
- **周 / 月 / 年骑行周期报告与脱敏分享海报**：新增 `RidePeriodicReportEngine`、`RidePeriodicReportView` 与 `RidePeriodicSharePosterView`，支持标签/电池精准筛选、环比统计、5 项严格历史基线 `NEW PR`、电费估算开关；强化单次与周期海报 300m 隐私安全（跨 `±180°`、高纬度球面+平面弦双校验、投影画布真实可见性校验与自动分段矢量降级）。
- **独立仪表里程倍率校准与 GPS 交叉验证**：新增 `OdometerCalibrationAnalytics`，基于真实九号原车 BLE 100m 阶梯报文与独立 GPS 轨迹在同有效区间内闭合配对，支持双向单调时钟右端点对齐与覆盖率门控，快照无侵入存入 `RideTripSidecarMetadata`。
- **智能 BMS & 后台 Wi-Fi 链路十轮稳定性加固**：落地 `BMSConnectionLifecycleCoordinator` 与 `BMSDiscoveredCandidateCache`，解决连续取消超时延迟重连的旧回调隔离、显式 UUID 防同名串台、BLE 分包广播按字段合并、ANT 共享及非相邻复用 Notify 特征值强制物理重连隔离、以及家用模糊网段后台扫描静默策略。
- **仪表页精简与发版门禁**：隐藏仪表首页重复的骑行记录常驻入口卡（保留底栏一级「骑行」Tab）；新增 `Tools/verify_release_notes.py` 自动化 Release Notes 校验门禁与 3 份跨平台黄金测试向量。

## [v1.7.2-custom.4] - 2026-12-20 (iOS & Android 双端正式版)

- 基于上游 `v1.7.2` 递增定制发版 `v1.7.2-custom.4` (Build 39)。
- Android 1:1 对齐 QA Phase 1、Ride V3 骑行分析与 4-Tab 重构；修复双端导航小地图与全屏底图瓦片管线；新增骑行分享海报「显示地图底图」开关。

## [v1.7.2-custom.3] - 2026-12-20 (iOS 独立定制发版)

- 基于 `v1.7.2-custom.2` 递增定制发版 `v1.7.2-custom.3` (Build 38)，仅发布 iOS 无签名 IPA。
- 重构 iOS 底部 4-Tab 布局为 **仪表 · 骑行 · 导航 · 设置**：「骑行记录（黑匣子）」独立进入底栏一级 Tab；原「设备连接（原车蓝牙 + 彦阳 BMS）」整合至仪表首页顶部实时状态胶囊、右上角天线按钮与「设置」页首项入口，避免 5-Tab 拥挤与重复导航栈。

## [v1.7.2-custom.2] - 2026-12-20 (iOS 独立定制发版)

- 基于上游 `v1.7.2` 递增定制发版 `v1.7.2-custom.2` (Build 37)，仅发布 iOS 无签名 IPA（Android 端将于双端对齐后发布）。
- 包含 QA Phase 1（测速校准/超前隔离、浅色局部对比度、投屏启动诊断、UI 入口恢复）与骑行记录 V3（iOS + Core 完整复盘、历史统计、专业分析、离线回放数值面板与 Rev 7 电池容量绑定协调器）。

## v1.7.1 (Build 34 · NinebotDash9hao 定制移植版) - 2026-12-11
- **同步上游 v1.7.1（严格对齐上游 Build 34）**：
  - 合入上游 `zyfzsi/NinebotDash` v1.7.1 全部新增功能与修复：外置控制器新增「雁鑫（VIT MCU）」只读蓝牙接入、25 km/h 速度表满刻度模式、极核（ZEEHO）已记忆仪表自动重连、九号 4.3 寸屏字体颜色调节、自定义壁纸 0% 压暗自由度、剩余续航模式切换（标准预估 `0x25` / 动态精准 `0xAF`）、九号蓝牙 VCU `0x03` 误判开机与投屏中通电拉起 TFT 修复、Android 11+ TTS 引擎可见性声明、`SIX STARS` / `OUT & PROUD` 续航与 BLE 轮询修复等。
- **定制项与不变量核验**：
  - 上游 31 套内置主题 0 冲突、0 改动；完整保留全部定制能力（应用展示名 `九号仪表投屏`、霍尔/GPS 速度校准、高德 HD / Apple Maps 底图、九号蓝牙离线密钥 3 处握手修复、全局日间白底模式与 TFT 日夜联动、4-Tab 原生 UI 与彦阳 `YYBMS` 锁定、实时功率波形通用浮窗与两套私有预装 FluxVM 主题）。
  - `Tools/verify_fork_invariants.py` 16 项不变量、iOS SwiftPM 与 Android Gradle 双端单测全部通过。

## v1.7.0 (Build 36 · NinebotDash9hao 定制移植版) - 2026-12-11
- **Android 正式签名切换**：
  - 功能与代码逻辑与 Build 35 完全一致，仅切换为固定 Android Release 正式签名证书（启用 V1+V2+V3 签名）。
  - 从 Build 35 升级本版需最后一次卸载重装，之后所有版本可直接覆盖升级。

## v1.7.0 (Build 35 · NinebotDash9hao 定制移植版) - 2026-12-11
- **Android 端交互与投屏修复**：
  - 修复主题画廊全屏弹窗底部「应用主题」确认按钮在 Edge-to-Edge 模式下被系统导航栏遮挡的问题（改为 Activity 内全屏覆盖层）。
  - 修复点击「开始投屏到仪表」在未配对 P2P 仪表或缺少 P2P 权限时静默无响应的问题：补齐 P2P 权限引导、无已保存仪表自动弹出扫描器、后台重连加载/取消态，以及首页「仪表直连 (P2P) / 仪表 Wi-Fi 热点」切换入口。

## v1.7.0 (Build 34 · NinebotDash9hao 定制移植版) - 2026-12-11
- **阶段 1 · 通用外挂浮窗 Hub（双端零冲突）**：
  - 新增 `CustomOverlayHub` 统一渲染调度，集成实时功率波形浮窗、骑行状态角标与自定义浮窗配置。
- **阶段 2 · 4-Tab CustomUI 深度增强（双端）**：
  - 强化仪表页、导航页、连接页（九号离线密钥 + 彦阳 BMS）与设置页的交互体验和状态联动。
- **阶段 3 · 私有 FluxVM 主题静默预装与 0-Token 自动发版闭环**：
  - 新增 **「复古双盘」（`classic_twin_dial`）** 与 **「跃马黄表」（`scuderia_yellow`）** 两套私有 FluxVM `.ndtheme` 主题，首次启动静默预装至双端热加载主题库（零改动上游 `Themes/*` 源码，尊重用户手动卸载）。
  - 落地 `Tools/verify_fork_invariants.py` 与 `Tools/auto_release.sh` 全自动同步校验与发版流水线。

## v1.7.0 (Build 33 · NinebotDash9hao 定制移植版) - 2026-12-09
- **同步上游 v1.7.0 (Build 33)**：
  - 合入上游 `zyfzsi/NinebotDash` v1.7.0 (Build 33) 全部新特性：原生 FluxVM 热加载主题引擎与官方主题市场（国内多源加速与启动自动检测更新）、主题自定义静态壁纸编辑器与压暗遮罩、手机全屏横屏原生 HiDPI 矢量渲染、社区新主题「六星通缉 SIX STARS」（`sixstars`）与「OUT & PROUD」（`outproud`）、九号 5 寸避让区实机重校准、Android 硬件 H.264 EGL14 Input Surface 编码优化、车辆通电 3 秒稳定保护与原车档位严格读取九号车机蓝牙等。
- **定制项兼容与增强**：
  - 完整保留并核验 6 大定制能力（霍尔/GPS 速度校准、高德 HD `scale=2` 瓦片底图与 Apple Maps 切换、九号蓝牙离线密钥 3 处挂钩修复、画布级全局日间白底模式与 TFT 日夜联动、双端 4-Tab 原生 UI 与彦阳 BMS 锁定、实时功率波形通用浮窗）。
  - 扩展 `LightAppearanceDashCanvasProxy` 透传 `hasCustomWallpaper` / `drawCustomWallpaper`，并将日间白底与功率波形浮窗挂钩同步覆盖到双端热加载主题渲染路径。
  - 更新 Android 4-Tab 主题画廊接入热主题市场与 `CustomWallpaperEditorSheet` 自定义壁纸编辑弹窗。

## v1.6.8 (Build 32 · NinebotDash9hao 定制移植版) - 2026-12-09
- **同步上游 v1.6.8 (Build 32)**：
  - 合入上游 `zyfzsi/NinebotDash` v1.6.8 (Build 32) 更新内容与新版特性。
  - 保留全部定制功能（霍尔/GPS 速度校准、高德 HD 瓦片底图、九号蓝牙离线密钥修复、画布级全局日间白底模式、双端 4-Tab 原生 UI、彦阳 BMS 协议锁定与实时功率波形通用浮窗）。
- **工程与同步**：
  - 适配 `Tools/sync_upstream.sh` 并切换 GitHub Actions 为手动触发。

## v1.6.7.1 (Build 32 · NinebotDash9hao 定制移植版) - 2026-12-08
- **彦阳 BMS 协议锁定与实时功率波形通用浮窗（双端）**：
  - 锁定彦阳 BMS 协议解析。
  - 新增零冲突实时功率波形通用浮窗，支持双端仪表叠加显示。
- **同步上游 v1.6.7.1**：
  - `PureMap` 主题优化：收窄左侧 HUD 信息栏并优化磨砂渐变羽化，进一步拓宽地图可视区域。
  - 支持 4 段式版本号（SemVer）与新版特性弹窗。
- **双端定制同步与修复**：
  - 补回 iOS 设置页诊断日志与分享入口。
  - 优化 Android 端自定义 4-Tab UI 与主题配色。

## v1.6.7.1 (Build 31 · NinebotDash9hao 定制移植版) - 2026-12-08
- **同步上游 v1.6.7.1 (Build 31)**：
  - `PureMap` 主题优化：收窄左侧 HUD 信息栏并优化磨砂渐变羽化，进一步拓宽地图可视区域。
  - 支持 4 段式版本号（SemVer）与新版特性弹窗。
- **双端定制同步与修复**：
  - 补回 iOS 设置页诊断日志与分享入口。
  - 优化 Android 端自定义 4-Tab UI 与主题配色（`CustomRootScreen`、`CustomTheme`、`NinebotDashTheme` 及各设置/连接弹窗）。

## v1.6.7 (Build 30 · NinebotDash9hao 定制移植版) - 2026-12-07
基于上游 `zyfzsi/NinebotDash` v1.6.7 (Build 30, commit `b0044cc`)，保留上游 GPL-3.0 LICENSE 与 NOTICE 署名，双端（iOS + Android）完成以下 6 项定制（0 行改动上游 27 套仪表主题源码）：

1. **霍尔/GPS 速度校准**：新增 `HallGPSSpeedCalibrator`（稳态巡航自动检测偏差弹窗 + 手动倍率 `0.50–1.50×` + 可选 IMU 超前补偿），通过 `TelemetrySourceArbiter` 默认参数钩子接入。
2. **高清导航底图**：新增 `AmapHDTileFetcher`（高德 `scale=2` 512px 视网膜瓦片拼接与暗色重着色，免静态图配额），iOS 额外保留 Apple Maps（`MKMapSnapshotter`）切换。
3. **九号蓝牙离线密钥修复**：连接后透传真实蓝牙广播名（`peripheral.name`）参与 `0x5B` 密钥派生；手动输入裸 32/64 位 Hex 密钥直走 V2 `0x5B/0x5D` 握手（仅结构化 JSON 走 `0x60/0x05`）。
4. **画布级全局日间白底模式**：新增 `LightAppearanceDashCanvasProxy`，拦截 `DashCanvas` 在不改上游主题源码的前提下将所有黑底仪表转为高对比白底黑字（保留彩色色相），首页/设置页一键切换并联动九号 TFT 原厂状态栏字体颜色。
5. **双端 4-Tab 原生 UI**：重构为「仪表 / 导航 / 连接 / 设置」，在「连接」页集中放置九号原车蓝牙与彦阳 YYBMS / 智能保护板入口，隐藏外接控制器入口。
6. **上游同步脚本**：新增 `Tools/sync_upstream.sh` 自动化拉取上游更新、同步主题与生成 Xcode 工程。
