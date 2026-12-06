# NinebotFighterHUD — Agent 工作指引（低 Token 约定）

## 1. 省 Token 硬纪律
- **双端强制拆会话（`.handoff.md` 接力协议）**：禁止在同一会话里同时改 iOS（`Sources/`、`App/`）和 Android（`Android/`）（除非用户明确指定“本轮强制双端同改”）。
  1. 收到双端需求时，**只改 iOS** 并跑通 iOS 单测，随后**强制停手**，将 ≤20 行交接单写入根目录 `.handoff.md`（含：改动目标、iOS 已改文件与关键常量/公式、Android 对应目标文件、验证项），并在回复末尾提示用户：`iOS 已完结，请新开会话发送「按 .handoff.md 同步 Android」`。
  2. 新会话收到该指令后，读取 `.handoff.md` 只改 Android 并跑通 Android 单测，完成后**删除 `.handoff.md`**。
- **先定位再局部读**：改代码前先用 `rg -n` 定位行号，只 `read_file` 目标函数 ±80 行；禁止整文件通读。
- **批量编辑**：同一文件多处修改必须用 `Edits` 数组一次提交，禁止单文件连续调用多次 `edit_file`。
- **静默验证**：默认运行 `./Scripts/verify_release.sh`（成功只打印 5 行摘要，失败自动吐最后 60 行日志；排查全量日志加 `--verbose`）。诊断 JSON 先用 `python3` 提炼异常，不要全文 `read_file`。
- **控制上下文与档位**：常规迭代用 Medium；上下文接近 10 万及时 `/compact` 或换新会话；不主动拉起并行全库审计子代理。
- **九号避让区规范**：避让区仅要求“不绘制 UI 信息/控件”，**不要求强制涂黑**；亮色/白色主题可保持纯白底色，满屏特效主题（`warpTunnel`/`interstellarWarp`/`auroraChord`/`firefly`/`powerFX`）允许背景与特效自然延伸。
- **升版新版特性同步硬约束**：每次升级版本号时，必须同步把双端新版特性弹窗（iOS `ContentView.swift` / `SettingsView.swift`、Android `MainActivity.kt` / `SettingsScreen.kt`）更新为**当前版本的真实更新内容**（已接入 `Scripts/check_format_strings.py` 自动门禁）。

## 2. 双端核心文件映射
| 模块 | iOS (`Sources/NavHUDCore/` 或 `App/`) | Android (`Android/app/src/main/java/com/ninebotfighterhud/app/`) |
|---|---|---|
| 数据模型 | `Sources/NavHUDCore/Models/DashboardModels.swift` | `core/models/DashboardModels.kt` |
| 导航模型/引擎 | `Sources/NavHUDCore/Navigation/{NavigationEngine,AmapWebService}.swift` | `core/navigation/{NavigationEngine,AmapWebService}.kt` |
| 推流协议/节奏 | `Sources/NavHUDCore/Streaming/{NinebotProtocol,NinebotKCPTransport,StreamCadenceController}.swift` | `core/streaming/{NinebotProtocol,NinebotKCPTransport,StreamCadenceController}.kt` |
| 遥测/氮气 | `Sources/NavHUDCore/Telemetry/{TelemetryFusionEngine,DisplayTelemetryAnimator,NitroBoostEngine}.swift` | `core/telemetry/{TelemetryFusionEngine,DisplayTelemetryAnimator,NitroBoostEngine}.kt` |
| 诊断引擎 | `Sources/NavHUDCore/Diagnostics/DiagnosticEngine.swift` | `core/diagnostics/DiagnosticEngine.kt` |
| 主题调色板 | `Sources/NavHUDCore/Rendering/FighterHUDTheme.swift` | `core/rendering/FighterHUDTheme.kt` |
| 渲染主调度 | `Sources/NavHUDCore/Rendering/FighterHUDRenderer.swift` | `core/rendering/FighterHUDRenderer.kt` |
| 导航/雷达视口 | `Sources/NavHUDCore/Rendering/FighterHUDRenderer+NavMap.swift` | `core/rendering/FighterHUDRendererNavMap.kt` |
| 通用绘图原语 | `Sources/NavHUDCore/Rendering/FighterHUDRenderer+Primitives.swift` | `core/rendering/FighterHUDRendererPrimitives.kt` |
| 战机主题 | `Sources/NavHUDCore/Rendering/FighterHUDRenderer+FighterTheme.swift` | `core/rendering/FighterHUDRendererFighterTheme.kt` |
| 扩展主题包 | `Sources/NavHUDCore/Rendering/{AdditionalHUDThemes,NinebotDashExtendedThemes,NinebotDashV12Themes,V15ThemesAndNitro}.swift` | `core/rendering/{AdditionalHUDThemes,NinebotDashExtendedThemes,NinebotDashV12Themes,V15ThemesAndNitro}.kt` |
| 应用协调器 | `App/Services/AppCoordinator{,+LifecycleAndSettings,+Navigation,+Diagnostics}.swift` | `services/AppCoordinator{,Navigation,Diagnostics}.kt` |
| 投屏/编码 | `App/Services/{NinebotCastEngine,NinebotH264Encoder}.swift` | `services/{NinebotCastEngine,NinebotH264Encoder}.kt` |
| 蓝牙/BMS | `App/Services/{NinebotVehicleBLEManager,YYBMSBluetoothManager}.swift` | `services/{NinebotVehicleBLEManager,YYBMSBluetoothManager}.kt` |

## 3. 主题归属速查（25 套）
- `FighterHUDRenderer+FighterTheme`：`fighterNav`
- `AdditionalHUDThemes`：`gtCockpit`, `bmwMSport`, `ducatiTrack`, `kinetikRed`, `daylightPro`, `pureGT`, `scuderiaYellow`
- `NinebotDashExtendedThemes`：`warpTunnel`, `bladeSport`, `apexDial`, `cyberSport`, `hyperdrive`, `interstellarWarp`, `classicTwinDial`
- `NinebotDashV12Themes`：`moon`, `lightDots`, `pocketArcade`, `coinOp`, `windline`, `orbitalPost`, `pureMap` + 功率波形浮窗
- `V15ThemesAndNitro`：`auroraChord`, `firefly`, `powerFX` + 氮气加速特效

## 4. 常用单端快速验证命令
- **仅 iOS Core 单测**：`CLANG_MODULE_CACHE_PATH=/tmp/clang-module-cache SWIFTPM_MODULECACHE_OVERRIDE=/tmp/swift-module-cache swift test --disable-sandbox 2>&1 | tail -n 30`
- **仅 Android 单测**：`Android/gradlew -p Android :app:testDebugUnitTest --console=plain 2>&1 | tail -n 30`
- **双端全量门禁**：`./Scripts/verify_release.sh`（发版加 `--release`）
