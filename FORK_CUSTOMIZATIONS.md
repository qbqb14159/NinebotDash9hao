# NinebotDash9hao 改造需求与同步核对清单

> 本文件记录 `qbqb14159/NinebotDash9hao`（分支 `custom`）相对于上游 `zyfzsi/NinebotDash` 的全部定制需求、零冲突设计红线与发版核对项。每次同步上游新版本时，AI 与开发者均以本文件为唯一验收基准。

---

## 1. 仓库与版本策略
- **上游仓库**：`https://github.com/zyfzsi/NinebotDash`（`upstream`，GPL-3.0）
- **自用 Fork**：`https://github.com/qbqb14159/NinebotDash9hao`（`origin`，日常开发与发版分支为 `custom`）
- **应用展示名**：双端统一显示为 **`九号仪表投屏`**（iOS `iOSApp/Info.plist` 的 `CFBundleDisplayName`；Android `AndroidApp/app/src/main/res/values/strings.xml` 的 `app_name`）
- **版本号策略（方案 A：独立定制版本源 + CI 构建注入）**：双端源码保持上游短版本号与默认 Build 原样（当前上游基线 `v1.7.1` / Build `34`），由 `Custom/release_version.json` 与 `Tools/custom_version.py` 统一管理定制发布号（`v<上游版本>-custom.<N>`）及全局严格递增的 `effective_build = max(上游Build, 历史最高Build) + 1`，在 CI 构建时注入双端产物并在关于页展示。
- **开源合规红线**：完整保留上游 `LICENSE`（GPL-3.0）与 `NOTICE` 署名，不删除上游版权声明

---

## 2. 零冲突架构红线（核心原则）
1. **绝不修改上游仪表主题源码**：上游 `Sources/NinebotDashCore/Themes/*` 及 Android 对应同步主题文件保持 100% 原样，确保上游新增主题通过 `Tools/sync_themes.py` 增量同步时 **0 冲突**。
2. **自定义代码隔离存放**：所有新增功能尽量放在独立目录（iOS `Sources/NinebotDashCore/Custom/`、`iOSApp/CustomUI/`；Android `custom/`、`ui/custom/`），对上游文件的改动仅限极薄的挂钩点。
3. **只隐藏 UI，不删上游后端**：不使用的外设/第三方控制器入口仅在自定义 UI 层隐藏，不删除上游底层服务代码，避免合并冲突。
4. **按改动规模自动决定是否双端拆会话**：
   - **纯同步上游小版本（合并冲突 ≤ 3 个文件、无大段双端自研 UI/功能改动）**：**不拆会话**，单会话内完成 `git merge`、解决挂钩点冲突并跑通双端单测。
   - **涉及双端自研新功能或大改 UI（需读/改多份双端原生界面或反复排错编译）**：**拆会话执行**（先 iOS + Core 单测，写入 `.handoff.md`，新会话只改 Android），避免上下文滚雪球消耗 Token。

---

## 3. 已落地的 6 大定制需求

### 3.1 霍尔 / GPS 速度校准（双端）
- **目标**：修正电动车表显/霍尔轮速与真实 GPS 速度的偏差，支持自动学习校准系数与手动微调。
- **核心文件**：
  - iOS：`Sources/NinebotDashCore/Custom/HallGPSSpeedCalibrator.swift`、`Sources/NinebotDashCore/Controllers/TelemetrySourceArbiter.swift`
  - Android：`core/custom/HallGPSSpeedCalibrator.kt`、`core/controller/TelemetrySourceArbiter.kt`
- **单测**：`Tests/NinebotDashCoreTests/CustomCalibrationTests.swift` / `CustomCalibrationTests.kt`

### 3.2 高清导航底图 + 地图源切换（双端）
- **目标**：提供比默认底图更清晰的高德高清瓦片（`scale=2` 512px）；iOS 额外支持切换原生 Apple Maps（`MKMapSnapshotter`）底图。
- **核心文件**：
  - iOS：`Sources/NinebotDashCore/Custom/AmapHDTileFetcher.swift`、`Sources/NinebotDashCore/Navigation/DarkMapTileProcessor.swift`、`iOSApp/CustomUI/AppleMapTileProvider.swift`
  - Android：`custom/AmapHDTileFetcher.kt`、`nav/AndroidDarkMapTileManager.kt`

### 3.3 九号原车蓝牙离线密钥握手修复（双端）
- **目标**：确保在原自研版 App（`九号仪表投屏计划`，已弃用）可用的 32/64 位 Hex 离线密钥，在 NinebotDash9hao 上同样可稳定握手连接。
- **关键修复点（同步上游时务必核对不被覆盖）**：
  1. `BLETransport` 暴露当前实际连接的 `connectedPeripheralName`（iOS `CoreBluetoothTransport.swift`、Android `AndroidBleTransport.kt`），在 `NinebotBLETelemetryClient` 计算 `0x5B PRE_COMM` 会话密钥时优先使用真实外设蓝牙名。
  2. 保存离线密钥时不再因 `name.uppercased() != validSN` 而丢弃 `selectedDeviceName`。
  3. 裸 32/64 位手动 Hex 密钥（`!parsed.wasStructuredPayload`）传 `preferShortFrame: false`，直走 V2 `0x5B -> 0x5D`；结构化 JSON 载荷保持 `preferShortFrame: true`（不破坏上游 `NinebotBLEPairingTests` 契约）。

### 3.4 全局仪表「日间白底模式」（画布级代理，0 主题改动）
- **目标**：无需逐一修改上游黑底主题，让现有全部 27 套及未来上游新增的黑底主题自动获得清晰的白天白底版本，并联动车机 TFT 导航日/夜主题同步。
- **实现方式**：
  - 画布代理 `LightAppearanceDashCanvasProxy` + `LightAppearanceColorMapper`（注意 `DashColor` 为 `0...255` RGB、`0...1` Alpha）：把深色中性背景反转为白/浅灰卡片、浅色中性文字转为深炭灰、保留高饱和彩色并做日间亮度钳制、柔化发光并关闭叠加混合。
  - 在 `DashboardRenderer`（iOS）/ `AndroidDashboardRenderer`（Android）渲染入口统一包裹 `canvas`，且同步联动 `effectiveTFTNaviThemeAppearance`。
  - 入口：首页主题卡片右上角一键白/暗胶囊切换 + 设置页「仪表日间白底模式」开关（持久化在 `CustomFeatureStore`）。

### 3.5 精简原生 4-Tab UI 与彦阳 BMS 入口（双端）
- **目标**：用更清爽的 4-Tab 结构替代上游繁杂入口：**仪表 / 导航 / 连接 / 设置**。
- **「连接」页内容**：
  - 九号原车蓝牙（离线密钥配置 + 一键 P 键配对）
  - 电池 / 彦阳 `YYBMS`（默认强制锁定为彦阳 `YYBMS` 且隐藏协议下拉选择器，不暴露其他 BMS 协议与第三方控制器入口）
- **「设置」页内容**：保留原版「诊断与反馈（诊断日志脱敏开关 + 日志预览 + 文件导出分享 + 一键复制 + 清空）」，以及「仪表日间白底模式」「实时功率波形浮窗」开关。
- **核心文件**：
  - iOS：`iOSApp/CustomUI/CustomRootView.swift`、`CustomDesignSystem.swift`、`CustomFeatureStore.swift`、`NinebotDashApp.swift`
  - Android：`ui/custom/CustomRootScreen.kt`、`CustomTheme.kt`、`custom/CustomFeatureStore.kt`、`MainActivity.kt`

### 3.6 实时功率波形通用浮窗（零冲突外挂，双端）
- **目标**：在不改动上游任何仪表主题源码的前提下，在所有主题右下安全区叠绘近 15 秒（60 点 @ 4 Hz）实时功率/动能回收波形浮窗，自动适配日间白底与深色主题。
- **核心文件**：
  - iOS：`Sources/NinebotDashCore/Custom/PowerWaveformOverlay.swift`（`GlobalPowerWaveformOverlay` + `PowerWaveformOverlayState`，仅在 `DashboardRenderer.swift` 末尾加 1 行挂钩）
  - Android：`core/custom/PowerWaveformOverlay.kt`（仅在 `AndroidDashboardRenderer.kt` 末尾加 1 行挂钩）

### 3.7 零 Token 上游更新哨兵（本机自动化）
- **源码真源与部署脚本**：独立仓库 `ninebotdash-update-watcher/`（`watch_ninebotdash.py` + `com.qbqb14159.ninebotdash-watcher.plist` + `install_watcher.sh`），主仓库不再保留冗余副本；运行副本与 LaunchAgent 配置统一通过 `ninebotdash-update-watcher/install_watcher.sh` 原子部署并校验 SHA256。
- **机制**：每 30 分钟用 GitHub ETag 条件请求检测 `zyfzsi/NinebotDash` 新 Release（无更新返回 304，0 Token、0 API 限额），内置并发文件锁、严格 `state.json` v2 状态机与熔断退避、GitHub API 指数退避重试；发现新版本自动执行只读 `git merge-tree` 冲突预检，推送 Telegram（`@qbxopencode_bot`）+ macOS 通知，当前默认保持 `--no-auto-release` 人工确认模式。

### 3.8 第一阶段：双端实车数据完整性改造（已冻结基线）
- **目标**：彻底消除实车骑行数据中的渲染耦合、双计里程、过期 BMS/GPS 污染、跨会话极值/缓存串扰与多设备电池规格串写问题。
- **核心改动**：
  1. **独立遥测调度器**：新增 `LiveTelemetryScheduler.swift` / `LiveTelemetryScheduler.kt`，与渲染帧率及暂停状态完全解耦（活跃 10 Hz / 渲染暂停 1 Hz），HTTP 状态与按需 JPEG 预览零写入。
  2. **三隔离与渲染只读**：`CustomOverlayHub` 改为纯只读，主题画廊预览、模拟骑行与真实会话彻底隔离。
  3. **单源连续里程与单调时钟积分**：里程/极速/轨迹速度/自动启动门槛统一复用单源有效速度；原车 100m 量化里程仅作独立核验统计，严禁累加；积分全程使用单调时钟，支持后台/断连盲区无缝续接；未激活会话禁止积分与归档，启动时重锚。
  4. **BMS 独立功率时效与跨会话边界**：`BMSModels` 新增 `powerUpdatedUptime`，`YanyangBMSDriver` 仅在 pack 电压/电流帧刷新功率时效；`TelemetrySourceArbiter` 在仲裁前过滤过期 BMS 功率并透传来源与时效；`CustomRideSessionHub` 剔除上游累计峰值继承并建立会话时间边界，隔离上一趟残留 BMS 功率缓存。
  5. **GPS 失锁防重放与设备规格隔离**：传递真实 GPS 采样时间戳与精度，失锁即清空缓存坐标；电池规格按真实在线设备 ID（`SmartBMSBLEClient.connectedDeviceID` / 原车 BLE）严格隔离，统一经 `CustomBatteryProfileTarget` 解析，禁止 24S 电压跳档、禁止自动持久化猜测、禁止跨设备覆盖全局默认或回退全局备用容量。
- **核心新增与回归测试文件**：
  - iOS：`Sources/NinebotDashCore/Custom/LiveTelemetryScheduler.swift`、`Tests/NinebotDashCoreTests/CustomRideDataIntegrityRegressionTests.swift`（24 项）
  - Android：`AndroidApp/app/src/main/java/com/zyfzsi/ninebotdash/custom/LiveTelemetryScheduler.kt`、`AndroidApp/app/src/test/java/com/zyfzsi/ninebotdash/custom/CustomRideDataIntegrityRegressionTests.kt`（30 项）

### 3.9 第二阶段：骑行持久化事务与崩溃恢复健壮性改造（双端正式冻结）
- **目标**：保障骑行记录在崩溃、强杀、磁盘满（`ENOSPC`）、权限/硬件 I/O 故障（`EACCES`/`EIO`）及并发删除恢复场景下不丢数据、不静默误报成功、不复活已删除行程。
- **核心机制（iOS + Core 基线 `f456215` · Android Rev 3 同步冻结）**：
  1. **原子草稿与待重试队列**：双端新增 `TripDraftCoordinator.swift` / `TripDraftCoordinator.kt`，协同 `TripRecorderStore` 与 `CustomRideSessionHub` 管理 `Drafts`、`PendingRetries` 与正式行程归档，支持失败重试与启动恢复。
  2. **Tombstone-first 删除事务**：`deleteFormalTrip` 与 `forceDiscardWholeTrip` 严格先做非破坏性可读性校验 → 原子落盘 `Deleted/<sessionId>.deleted` 标记（失败则保留全部原始数据并明确报错）→ 删除正式文件与辅助副本 → 全部确认清理后再移除 Tombstone。
  3. **目录故障防复活与最终守卫**：启动恢复 Step 0 扫描 `Deleted` 目录遇 `EIO`/`EACCES` 立即早停、保留全部文件并阻止自动恢复与 `PendingRetry` 回放；`saveTripWithRetry` 入口额外执行删除标记最终防复活守卫，拦截手动重试/恢复绕过；故障解除重启后自动完成补清。
  4. **错误语义隔离**：删除路径 `ENOSPC` 独立格式化为存储空间不足提示，绝不复用保存路径 `"待重试队列"`/`"暂存"` 文案；严格按 `tombstonePersisted` 区分是否已记录防恢复标记。
  5. **Android 平台差异与加固**：
     - 严格区分 `FileNotFoundException` 中的真实 `ENOENT` 与 `EACCES`/`EPERM`/`EROFS`/`EIO`/`ENOSPC`/`EISDIR`，未知 `FNFE` 保守按 `IOFailure` 处理；
     - `DefaultTripFileSystem` 全面改用 API 26+ `java.nio.file.Files` / `FileChannel` 并引入三态 `probeFileExistence()`（`Exists`/`NotFound`/`IOFailure`），彻底消除父目录无遍历权限（`+x`/`0000`）时 `File.exists()` 静默返回 `false` 导致的降级覆盖风险；
     - `UnifiedTripResetGateway` 统一 HTTP `/api/action?name=reset_trip` 与 UI `reset_trip` 单次归档入口；
     - `DashboardForegroundService.onTaskRemoved()` / `onDestroy()` 接入有界超时（800ms）与短窗口去重的 best-effort 刷盘；`SIGKILL`/Force Stop/LMK/OOM/断电等系统强杀边界由周期性增量草稿刷盘（15s/30点+`fsync`）、`MainActivity.onPause()`/`onStop()` 及冷启动恢复状态机三层兜底。
- **核心文件与最终复审冻结状态**：
  - iOS + Core（基线 `f456215`）：`Sources/NinebotDashCore/Custom/TripDraftCoordinator.swift`、`TripRecorderStore.swift`、`CustomRideSessionHub.swift`、`iOSApp/DashboardController.swift`、`iOSApp/CustomUI/CustomFeatureStore.swift`、`CustomRootView.swift`、`TripHistoryView.swift`；持久化专项测试 `Tests/NinebotDashCoreTests/TripPersistenceRobustnessTests.swift`（**33 / 33 通过**），全量 `swift test` **263 / 263**、真机 Debug 编译通过。
  - Android（Rev 3 冻结提交）：`AndroidApp/app/src/main/java/com/zyfzsi/ninebotdash/custom/TripDraftCoordinator.kt`、`TripRecorderStore.kt`、`CustomRideSessionHub.kt`、`CustomFeatureStore.kt`、`service/DashboardForegroundService.kt`、`service/DashboardRuntime.kt`、`ui/MainActivity.kt`、`ui/custom/CustomRootScreen.kt`、`ui/custom/TripHistoryScreen.kt`；持久化专项测试 `TripPersistenceRobustnessTests.kt`（**44 / 44 通过**，含 4 组真实 POSIX 权限回归），Core **133 / 133**、定制模块 **92 / 92**、全量 `:app:testDebugUnitTest` **160 / 160**、`:app:assembleDebug` 通过。
  - **独立复审与冻结结论**：双端均已通过 ChatGPT 最终独立复审（含 Android 真实临时目录撤销遍历权限场景独立复测，40 点草稿未降级覆盖 50 点待重试副本，恢复权限后完整保留 50 点）与 Fork 不变量校验（**16 / 16 通过**）。第二阶段双端功能正式冻结并独立提交至本地 `custom` 分支（不 push、不发版、自动发版保持暂停），不再扩展整改范围。

---

## 4. 每次同步上游新版本的 6 步验收清单
1. `git fetch upstream --tags` 并将新 tag 合并/变基到 `custom`（优先保证 `Themes/*` 零冲突）。
2. 核对应用名仍为 **`九号仪表投屏`**，版本号已对齐新 Release。
3. 核对第 3.3 节 BLE 离线密钥 3 处挂钩点未被上游覆盖。
4. 核对第 3.4 节 `DashboardRenderer` 白底代理挂钩点与 TFT 日夜联动正常，且上游新增主题在白底模式下可正常渲染。
5. 跑通双端单测（iOS `CustomCalibrationTests|NinebotBLEPairingTests`、Android `:app:testDebugUnitTest`）。
6. 产出 iOS 无签名 Release IPA 与 Android Release APK 后，更新 `CHANGELOG.md` 顶部记录。
