## 九号仪表投屏 v1.7.2-custom.9（Build 52 · iOS & Android 双端正式版）

本版为 **iOS & Android 双端统一正式版**，落地双端 1:1 对齐的「定制模块专属诊断日志系统」，并同步包含 Android 液态玻璃三档 UI 更新。

### 双端核心更新（iOS & Android）

- **防室内 GPS 漂移误开骑行记录**：新增硬件连接前置门槛——未连接九号仪表投屏、仪表 Wi-Fi、原车蓝牙或彦阳 BMS 任一设备时，即使手机 GPS 在室内漂移报速也绝不自动开启骑行记录。
- **定制模块专属诊断日志系统**：独立于原版日志的 5×512 KB 磁盘滚动 JSONL 与 500 条内存热环，覆盖调度、骑行中枢、轨迹存储、云同步、蓝牙密钥、研阳 BMS、安全守护、投屏启动、导航瓦片、主题扩展 10 大定制模块；热路径零同步磁盘 I/O，应用退后台与退出时自动执行 200 ms 同步刷盘。
- **消除静默异常盲区**：修复 BLE 密钥会话重建空 `catch` 静默吞错、补充 `<100 m` 短程丢弃详情，对研阳 BMS 丢包与瓦片抓取失败按 30s 窗口计数聚合，兼顾问题可追溯性与低存储开销。
- **全出口隐私脱敏与三件套 ZIP 导出**：设置页「诊断与反馈」新增 **定制诊断 / 原版日志** 分段切换，共用默认开启的隐私脱敏开关（覆盖 SN / MAC / 坐标 / 本机路径 / iCloud 书签 / SAF URI / `dev#<6hex>` 设备指纹及敏感键名），支持 **INFO / DEBUG（24 小时自动复位 INFO）**、10 大模块胶囊筛选、一键导出三件套 ZIP（`manifest.json` + `custom-diag.jsonl` + `upstream-recent.txt`）及一键复制可读文本。

### Android 端一并包含的 UI 更新（自 v1.7.2-custom.8 合并发布）

- **三档界面风格与液态玻璃底栏**：在「设置 → 界面风格」支持 **液态玻璃（默认） / 纯色悬浮 / 安卓原生** 三档切换；Android 13+ 启用原生 AGSL 光学折射与可拖拽透镜底栏，新增「底栏白底 / 黑底」选项与顶栏状态栏渐变护幕防叠字。

### 下载资产与校验

- Android：`NinebotDash9hao-Android-1.7.2-custom.9-build52-release.apk`（及 `.sha256`）
- iOS：`NinebotDash9hao-1.7.2-custom.9-build52-unsigned.ipa`（及 `.sha256`）

### 安装提示

- **Android**：固定正式签名（V1+V2+V3），可直接覆盖安装升级（覆盖 Build 36–51 均无需卸载）。
- **iOS**：未签名 IPA，请使用 SideStore / AltStore / Feather / TrollStore 等自签安装（覆盖 Build 42 及之前版本即可保留数据）。
