# NinebotDash9hao 双端功能一致性矩阵（Feature Parity Matrix）

本文档记录 `NinebotDash9hao`（分支 `custom`）所有自研定制模块与核心通信策略在 **iOS / Core（Swift）** 与 **Android（Kotlin）** 两端的落盘路径、共享常量、行为对齐状态、已知平台差异及待对齐项。

---

## 1. 核心通信与可信度策略（Batch 1 / 2 / 3）

| 模块 | iOS / Core 文件路径 | Android 文件路径 | 跨端共享常量 / 契约 | 对齐状态 |
| :--- | :--- | :--- | :--- | :--- |
| **首次连接无心跳恢复（Batch 1）** | `Sources/NinebotDashCore/Custom/FirstConnectRecoveryPolicy.swift`<br>`Sources/NinebotDashCore/NinebotStreamer.swift`<br>`iOSApp/CoreBluetoothTransport.swift` | `AndroidApp/core/src/main/kotlin/com/zyfzsi/ninebotdash/core/custom/FirstConnectRecoveryPolicy.kt`<br>`AndroidApp/app/src/main/java/com/zyfzsi/ninebotdash/stream/AndroidNinebotStreamer.kt`<br>`AndroidApp/app/src/main/java/com/zyfzsi/ninebotdash/ble/AndroidBleTransport.kt` | `ninebotGattSetupTimeout = 8.0s (8000ms)`<br>`wifiFirstHeartbeatInitialWait = 8.0s`<br>`wifiFirstConnectCooldownLadder = [2.0, 6.0, 15.0, 30.0]s` | 1:1 对齐（黄金向量覆盖） |
| **长期失联退避与功耗控制（Batch 2）** | `Sources/NinebotDashCore/Custom/ReconnectBackoffPolicy.swift`<br>`Sources/NinebotDashCore/BLE/NinebotBLETelemetryClient.swift`<br>`Sources/NinebotDashCore/Controllers/ExternalControllerBLEClient.swift`<br>`Sources/NinebotDashCore/Battery/BMS/SmartBMSBLEClient.swift`<br>`iOSApp/CoreBluetoothTransport.swift` | `AndroidApp/core/src/main/kotlin/com/zyfzsi/ninebotdash/core/custom/ReconnectBackoffPolicy.kt`<br>`AndroidApp/core/src/main/kotlin/com/zyfzsi/ninebotdash/core/ble/NinebotBLETelemetryClient.kt`<br>`AndroidApp/core/src/main/kotlin/com/zyfzsi/ninebotdash/core/controller/ExternalControllerBLEClient.kt`<br>`AndroidApp/core/src/main/kotlin/com/zyfzsi/ninebotdash/core/bms/SmartBMSBLEClient.kt`<br>`AndroidApp/app/src/main/java/com/zyfzsi/ninebotdash/ble/AndroidBleTransport.kt`<br>`AndroidApp/app/src/main/java/com/zyfzsi/ninebotdash/service/DashboardForegroundService.kt` | `shortWindow = 60s` (`[2, 4, 8, 15]s`)<br>`mediumWindow = 600s` (`[30, 60]s`)<br>`longForeground = 180s` / `longBackground = 300s`<br>`fallbackScanWindow = 12s`<br>`connectedReprobeFast = 3s` / `Slow = 15s` (after `60s`)<br>`wakeLockReleaseNoHeartbeat = 60s` | 1:1 对齐（黄金向量覆盖） |
| **彦阳功率采样与能耗可信度（Batch 3 + Phase 1/2 加固）** | `Sources/NinebotDashCore/Custom/EnergyCredibilityPolicy.swift`<br>`Sources/NinebotDashCore/Battery/BMS/YanyangBMSDriver.swift`<br>`Sources/NinebotDashCore/Battery/BMS/SmartBMSBLEClient.swift`<br>`Sources/NinebotDashCore/Custom/CustomRideSessionHub.swift`<br>`iOSApp/DashboardController.swift` | `AndroidApp/core/src/main/kotlin/com/zyfzsi/ninebotdash/core/custom/EnergyCredibilityPolicy.kt`<br>`AndroidApp/core/src/main/kotlin/com/zyfzsi/ninebotdash/core/bms/YanyangBMSDriver.kt`<br>`AndroidApp/core/src/main/kotlin/com/zyfzsi/ninebotdash/core/bms/SmartBMSBLEClient.kt`<br>`AndroidApp/app/src/main/java/com/zyfzsi/ninebotdash/custom/CustomRideSessionHub.kt`<br>`AndroidApp/app/src/main/java/com/zyfzsi/ninebotdash/service/DashboardRuntime.kt` | `fastPack = 0.6s` / `idlePack = 1.5s` / `fallbackPack = 2.0s`<br>`timeoutFallbackThreshold = 3` / `recoverySuccessThreshold = 2`<br>`lastAttemptAt` 降级退避门控 + 连续 `>= 2` 次 `PACK` 公平性让位<br>双端实时车速 `>= 2.0 km/h` 联动 `setVehicleMoving`（演示/断开复位 `nil`/`null`）<br>`socTempCap = 4.0s` / `slowMeta = 10.0s`；`maxPowerSampleAge = 2.5s` / `maxIntegrationDt = 3.0s` | 1:1 对齐（黄金向量 + Codex 回归覆盖） |

---

## 2. 自研核心业务与展示模块

| 模块 | iOS / Core 文件路径 | Android 文件路径 | 核心契约 / 说明 | 对齐状态 |
| :--- | :--- | :--- | :--- | :--- |
| **独立遥测调度器** | `Sources/NinebotDashCore/Custom/LiveTelemetryScheduler.swift`<br>`iOSApp/DashboardController.swift` | `AndroidApp/app/src/main/java/com/zyfzsi/ninebotdash/custom/LiveTelemetryScheduler.kt`<br>`AndroidApp/app/src/main/java/com/zyfzsi/ninebotdash/service/DashboardRuntime.kt` | 与渲染帧率解耦；前台 10 Hz / 后台 1 Hz | 1:1 对齐 |
| **骑行会话与动态续航中枢** | `Sources/NinebotDashCore/Custom/CustomRideSessionHub.swift` | `AndroidApp/app/src/main/java/com/zyfzsi/ninebotdash/custom/CustomRideSessionHub.kt` | 单调时钟积分、±15W 死区、3–5 km 滚动 Wh/km、库仑计只读交叉校验 | 1:1 对齐 |
| **行程持久化与原子删除（Rev 2 加固）** | `Sources/NinebotDashCore/Custom/TripDraftCoordinator.swift`<br>`Sources/NinebotDashCore/Custom/TripRecorderStore.swift` | `AndroidApp/app/src/main/java/com/zyfzsi/ninebotdash/custom/TripDraftCoordinator.kt`<br>`AndroidApp/app/src/main/java/com/zyfzsi/ninebotdash/custom/TripRecorderStore.kt` | 原子草稿刷盘、两阶段云端删除事务（`prepare`→本地删→`commit`/`rollback`）、锁内 `mutationRevision` 原子 CAS 写回/删除、单锁原子 `updateNote`、坏文件保护、`notifySyncHooks` 精准静音、`UnifiedTripResetGateway` | 1:1 对齐（Rev 2 回归覆盖） |
| **文件夹双向同步与 Outbox（Batch 5 + Rev 2 加固）** | `Sources/NinebotDashCore/Custom/TripFolderSyncEngine.swift`<br>`iOSApp/CustomUI/TripCloudFolderManager.swift` | `AndroidApp/app/src/main/java/com/zyfzsi/ninebotdash/custom/TripFolderSyncEngine.kt`<br>`AndroidApp/app/src/main/java/com/zyfzsi/ninebotdash/custom/TripCloudFolderManager.kt` | 三类删除物理隔离（`Deleted/` 私有、`SyncPendingDeletions/<scopeId>/`、`SyncConfirmedDeletions/<scopeId>/`）；`bindingEpoch` 代际中止；单调 `opSeq` CAS 清理；`writeTombstone` 门控远端删；Android SAF 零 `"wt"` 回退 + `.bak_`/`.tmp_` 中断恢复；`NDTRIP-CANON-V2` 流式 SHA-256 跨端平局收敛（11+8 黄金向量 100% 一致） | 1:1 对齐（黄金向量 + Rev 2 回归覆盖） |
| **跨端导入/导出与 GPX 指纹（Batch 5 + Rev 2 加固）** | `Sources/NinebotDashCore/Custom/TripArchiveTransfer.swift` | `AndroidApp/app/src/main/java/com/zyfzsi/ninebotdash/custom/TripArchiveTransfer.kt` | `.ndtrips.json` 无损备份包 + 单条 JSON + GPX 1.1；无时间戳 GPX v2 确定性 FNV-1a 64-bit 指纹（3 组跨端黄金向量 1:1 一致）；fail-closed 拦截活跃目录待删/已确认删除行程与本地损坏文件保护 | 1:1 对齐（黄金向量 + Rev 2 回归覆盖） |
| **白底代理与叠加层挂钩** | `Sources/NinebotDashCore/DashboardRenderer.swift` (`LightAppearanceDashCanvasProxy`, `customOverlayHub`) | `AndroidApp/app/src/main/java/com/zyfzsi/ninebotdash/renderer/AndroidDashboardRenderer.kt` | 严禁修改 `Sources/NinebotDashCore/Themes/*`，通过代理层实现白底与叠加层 | 1:1 对齐 |
| **离线蓝牙密钥直连短帧** | `Sources/NinebotDashCore/BLE/NinebotBLEConfig.swift`<br>`Sources/NinebotDashCore/BLE/NinebotBLETelemetryClient.swift` | `AndroidApp/core/src/main/kotlin/com/zyfzsi/ninebotdash/core/ble/NinebotBLEConfig.kt`<br>`AndroidApp/core/src/main/kotlin/com/zyfzsi/ninebotdash/core/ble/NinebotBLETelemetryClient.kt`<br>`AndroidApp/app/src/main/java/com/zyfzsi/ninebotdash/ui/BleSettingsSheet.kt` | `connectedPeripheralName` 优先真实蓝牙名；`wasStructuredPayload` + `preferShortFrame` | 1:1 对齐 |
| **预装私享 FluxVM 主题** | `Sources/NinebotDashCore/Resources/CustomThemes/*.ndtheme` | `AndroidApp/app/src/main/assets/custom_themes/*.ndtheme` | `classic_twin_dial-v1.0.0.ndtheme`、`scuderia_yellow-v1.0.0.ndtheme` 双端字节一致 | 1:1 对齐 |
| **独立定制版本标识（方案 A）** | `Custom/release_version.json`<br>`iOSApp/CustomUI/CustomRootView.swift` | `Custom/release_version.json`<br>`AndroidApp/app/build.gradle.kts` (`androidComponents`)<br>`AndroidApp/app/src/main/java/com/zyfzsi/ninebotdash/ui/custom/CustomRootScreen.kt` | `defaultConfig.versionCode` 保持纯上游整数字面量，底部插件注入定制版本号 | 1:1 对齐 |

---

## 3. 已知平台差异（合理架构差异，非缺陷）

1. **蓝牙扫描与系统限流机制**：
   - **iOS**：基于 `CoreBluetooth`，通过 `retrieveConnectedPeripherals` 定期重探（`ConnectedReprobeTracker`：60s 未命中由 3s 降频为 15s）及 12s 有界兜底扫描，无 Android 式的 30s/5 次扫描静默降级限制。
   - **Android**：基于 `BluetoothLeScanner`，Android 7+ 限制 30 秒内最多启动 5 次扫描（超限会被系统静默降级为机会扫描）；`AndroidBleTransport.kt` 额外维护 30s 滑动窗口扫描时间戳队列（阈值 4 次/30s 留余量）并支持 15s 已保存 MAC 直连超时（`SAVED_MAC_GATT_CONNECT_TIMEOUT_MS`）。
2. **后台保活与功耗锁**：
   - **iOS**：依赖系统后台模式与 `setBackgroundStandbyMode`，无显式 `WakeLock` / `WifiLock` API。
   - **Android**：前台服务 `DashboardForegroundService` 持有 `PARTIAL_WAKE_LOCK` 与 `WifiLock`，连续 `60s`（`WAKE_LOCK_RELEASE_NO_HEARTBEAT_MS`）无 5013 心跳时自动释放电源锁，心跳恢复或重连推流时重新获取。
3. **外观配色偏好（Android 专属）**：
   - **Android** 提供 `CustomColorSchemePreference`（跟随系统 / 浅色 / 深色切换），iOS 端沿用 SwiftUI 系统外观管理。
4. **生命周期退场刷盘**：
   - **Android** 在 `DashboardForegroundService.onTaskRemoved` 额外挂钩 `flushActiveTripDraftForLifecycleExit`；iOS 端在 `scenePhase` 后台切换与定时协调器中触发草稿刷盘。

---

## 4. 待对齐项与后续演进（Backlog）

- **库仑计偏差 UI 展示**：当前双端 `CustomRideSessionHub` 已计算并暴露只读属性 `bmsConsumedAhDelta`、`bmsCrossCheckWh`、`bmsCoulombCrossCheck`，后续可在双端「BMS 健康详情页」与「行程详情页」统一增加只读诊断角标。
- **行驶态信号自动联动 BMS 步频（已完成）**：双端 `DashboardController`（iOS）与 `DashboardRuntime`（Android）已将实时车速 `>= 2.0 km/h` 变化同步至 `SmartBMSBLEClient.setVehicleMoving`，演示模式或 BMS 断开时自动复位 `nil`/`null`。
- **黄金测试向量持续扩充**：任何新增跨端算法（如未来 GPS 漂移滤波、温度补偿续航）均须同步在 `Custom/test_vectors/` 新增 JSON 向量，并在双端 `CrossPlatformGoldenVectorsTest(s)` 中回放验证。
