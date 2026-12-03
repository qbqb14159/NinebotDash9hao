# 九号骑行仪表g（NinebotFighterHUD）

> [!CAUTION]
> **重要免责与自用声明（使用前请必读）**
> 1. **仅供个人自用**：本项目为作者个人兴趣开发与自用学习研究工具，**严禁用于任何商业用途、二次打包倒卖或非法改装用途**。
> 2. **不承担侵权及任何责任**：本项目部分协议与功能思路参考了公开社区开源项目与技术资料，所有第三方品牌、商标、界面元素及协议知识产权均归原权利人所有。作者不对因使用、修改、传播本项目产生的任何版权/商标侵权争议、车辆硬件或电池损坏、数据异常、骑行安全事故或法律责任承担任何直接或连带责任，一切风险由使用者自行承担。
> 3. **24 小时内删除**：若你通过本仓库下载了源码或构建产物（IPA），**仅限个人技术交流与测试，请在下载后 24 小时内彻底删除**，勿作传播。如权利人认为本仓库内容涉及侵权，请联系作者，核实后将第一时间删除相关内容。
> 4. **安全骑行提示**：行车途中请专注路况，切勿在骑行时操作手机。本应用提供的速度、电量、导航信息均仅供参考，一切以道路交通法规及原车硬件状态为准。

---

## 简介

适用于 **iOS 16.0+** 的原生 Swift / SwiftUI 骑行仪表投屏应用，专为**九号 5 寸全彩仪表（`848×480`）**深度适配（同时兼容 7 寸 `1024×600`），融合无线低延迟投屏、彦阳保护板（YYBMS）只读蓝牙遥测、高德电动自行车导航与 50Hz 六轴惯导速度融合。

### 核心特性

1. **21 套 5 寸 / 7 寸像素级定制仪表皮肤 + 独立主题库 + 全系左上角统一导航窗与实时功率波形浮窗**
   - **15 套官方旗舰皮肤**：战机导航（Fighter NAV）、超跑导航（GT NAV）、宝马 M 导航（M-SPORT）、杜卡迪赛道（Track Evo）、动能竞速（Kinetik）、极简高亮（Daylight）、纯血超跑（Pure GT）、跃马黄表（Scuderia）、曲速穿梭（WarpTunnel）、锋线竞速（Blade Sport）、钛曜巨盘（Apex Dial）、运动霓虹（Cyber Sport）、超维引擎（Hyperdrive）、**星际光速（Starlight）**、**复古双盘（Twin Dial · 含 1.4s 满格扫表自检）**。
   - **6 套创意系列皮肤**：月球（Moon）、光点（Light Dots）、掌上街机（Pocket Arcade）、投币乐园（Coin-Op）、风线（Windline）、轨道哨站（Orbital Post）。
   - **全系左上角统一高德导航窗 & 实时功率波形浮窗**：所有 21 套主题共用固定左上角统一分辨率导航视口（`216×204` @ 5"，7" 等比缩放），支持「导航自动 / 常驻显示 / 关闭」三档一键切换，并可选开启右上安全区下方的近 15 秒实时功率/回充波形浮窗，全系严格避让九号顶部与右上安全区。
   - **高德天气数据源与下雨提醒横幅**：复用已配置高德 Web 服务 Key（15 分钟静默刷新、跨区 >3 km 自动逆地理），雨雪天顶部自动浮现 12 秒渐隐 / 10 分钟复现的无框提醒横幅（模拟骑行模式支持一键预览下雨横幅）。

2. **九号低延迟无线投屏 & 霍尔车速自校准**
   - Wi-Fi `en0` 网卡绑定 + 蜂窝网络导航并存，连九号无网热点时手机流量不断网。
   - 默认 `20 FPS` 硬编 H.264/UDP（5 寸 `5012/5013`）与 H.264/KCP（7 寸），内置 4 级 RTT 拥塞码率自适应、CVPixelBufferPool 渲染池化、等红灯低帧排空瞬时唤醒、车机主动退屏联动停流、锁屏静音音频保活与编解码会话自动重建。
   - 原车蓝牙霍尔车速支持 **15–18Hz 单在途闭环采样** + 50Hz IMU 加速超前补偿，并内置**霍尔 vs GPS 稳态巡航自动标定**（3 位小数倍率，自动检测偏差并弹窗推荐）。

3. **GPS + 50Hz 无磁力计六轴惯导速度融合**
   - 采用 `.xArbitraryZVertical` 无磁力计水平面，彻底免疫电动车电机/大电流强磁干扰。
   - 2D 水平速度矢量积分 + Smith Predictor 延迟补偿 + 垂直轴 `upG` 颠簸 RMS 动态降敏 + 显示层临界阻尼无过冲弹簧（30Hz 步进），兼顾起步跟手与颠簸路面稳速。

4. **彦阳保护板（YYBMS）严格只读蓝牙接入**
   - 仅发送 Modbus FC03 白名单查询帧，绝不写参、不控车；支持 `FFE0/FFE2/FFE1` 主通道及 `FFE0/FFE1` / `FEE9` 自动回退。
   - 实时读取功率（支持动能回收负功率与电流方向 3 档极性设置）、总压、电流、SOC、MOS/电芯温度、逐串电芯压差与保护告警；内置无车模拟演示模式。

5. **高德「Web服务」电动自行车导航**
   - 纯 Web API 轻量实现，免重型地图 SDK；支持电动车/自行车模式、地点联想、最近目的地、偏航自动重算、路口大箭头与街景/战术雷达小窗。
   - 高德 Key 使用 iOS Keychain 加密存储，支持脱敏展示与防密码弹窗录入。

6. **Apple 原生 HIG 界面 & 智能诊断中心**
   - 采用原生 iOS 分组界面与系统语义色系，支持 **跟随系统 / 浅色 / 深色** 外观切换，在 **iOS 26+** 自动启用原生液态玻璃（Liquid Glass）底栏与导航栏。
   - 内置诊断中心：自动健康体检（端口占用 / 网段错配 / 高德错误码 / BMS CRC / 定位权限）、YYBMS 原始 HEX 抓包、JSONL 持久化日志与一键脱敏导出（Markdown / TXT / JSON）。

---

## 工程结构

- `Package.swift` & `Sources/NavHUDCore/`：核心逻辑与渲染库（YYBMS 协议、高德导航、GPS+IMU 融合、九号推流封包、CoreGraphics 离屏仪表渲染）
- `Sources/CKCP/`：KCP 低延迟传输核心（MIT，用于九号 7 寸屏）
- `App/`：iOS 16.0+ SwiftUI 应用与系统硬件服务层（CoreBluetooth / CoreLocation / CoreMotion / VideoToolbox / AVFoundation）
- `Android/`：Android 8.0+ (API 26–36) 原生 Jetpack Compose Material 3 应用（100% 功能与 21 套仪表盘像素 UI 同步对齐）
- `Tests/NavHUDCoreTests/`：覆盖 YYBMS 实车报文、九号协议、导航偏航、速度融合、坐标系防反相与 HUD 安全区的单元测试
- `NinebotFighterHUD.xcodeproj`：Xcode 工程文件
- `Scripts/build_unsigned_ipa.sh`：一键编译构建 iOS 未签名自签 IPA 脚本
- `Scripts/build_android_apk.sh`：一键单元测试并编译打包 Android APK 脚本

---

## 构建与测试

1. **构建 iOS 未签名 IPA / 手机端 SideStore 一键更新**（需 macOS + Xcode）：
   ```bash
   bash Scripts/build_unsigned_ipa.sh
   ```
   产物输出至 `dist/NinebotFighterHUD-1.2.1-unsigned.ipa`（亦可在 GitHub Releases 下载预构建未签名包，使用 Sideloadly / AltStore / SideStore / 爱思助手 / TrollStore 自签安装）。
   - **SideStore / AltStore / Feather 订阅源（手机免电脑一键覆盖更新）**：
     ```
     https://raw.githubusercontent.com/qbqb14159/NinebotFighterHUD/main/source.json
     ```

2. **构建 Android APK**（需 JDK + Android SDK）：
   ```bash
   bash Scripts/build_android_apk.sh
   ```
   产物输出至 `dist/NinebotFighterHUD-1.2.1-android.apk`。

3. **使用 Xcode 编译运行 iOS**：
   打开 `NinebotFighterHUD.xcodeproj`，在 `Signing & Capabilities` 中选择你的 Apple ID / Team 后真机编译运行。

4. **运行核心单元测试**：
   ```bash
   swift test
   ./Android/gradlew -p Android :app:testDebugUnitTest
   ```

---

## 版本更新记录

完整变更记录亦见 [CHANGELOG.md](CHANGELOG.md)：

- **v1.2.1（Build 20 · iOS & Android 最大稳定性重构版）**：收敛车机无线推流至 `15 / 20（推荐）/ 25 / 30 FPS` 稳态甜区并收紧码率（旧版 45/60 FPS 自动迁移）、25/30 FPS 自动切 60Hz 状态调度消拍频抖动、全 21 套皮肤清零 CPU/离屏高斯模糊并轻量化曲速/星际粒子、投屏期手机小窗预览自动降频 5Hz 且锁屏停绘；全量修复双端 20+ 项 P0/P1 稳定性隐患（编码器死循环/Surface 泄漏/回调箱竞态、UDP 瞬态断流/Socket 泄漏/动态 Wi-Fi 热重绑、Android 首装 GPS 不启动与 API 26–28 崩溃、BLE 分片与 GATT 冲突、全链路 `NaN/Inf` 崩溃免疫、`bladeSport` 安全区裁切、导航取消防复活）；新增 30 秒 `CAST_PERF` 周期性能落盘与停播汇总保留。
- **v1.2.0（Build 19 · iOS & Android 双端同步）**：彻底修复 Android 未连车机 Wi-Fi 时停止投屏无响应及投屏低帧/画面撕裂（独立收包线程测真实 RTT、4 级渐进 Baseline+0 B-frames 编码回退、全帧排空不丢参考帧、拥塞隔帧前置到编码前、低延迟 Wi-Fi 锁、会话代际锁防回写）；解锁 5 寸 45/60 FPS 与 7 寸 45 FPS 档位及分档码率、Android 升至 `AVCLevel31/32`、推流调度高精度自适应与调帧率即时生效；新增 **星际光速（STARLIGHT）** 与 **复古双盘（TWIN DIAL · 含 1.4s 满格扫表自检）** 2 套皮肤（总计 21 套）及全皮肤通用 **实时功率波形浮窗**；诊断中心与 JSON 导出包新增实测推流帧率（`actualFPS`）与单帧编码耗时（`framePipelineMs`）。
- **v1.1.2（Build 18 · iOS & Android 双端同步）**：修复 9 套扩展表盘彦阳正功率显示 `0`、负功率显示 `nan` 及动能回收绿色高亮；新增双端运行期 `NaN/Inf` 渲染文本拦截哨兵、精简会话 JSON 诊断快照导出与发版前自动化质量门禁。
- **v1.1.1（Build 17 · iOS & Android 双端同步）**：首发原生 **Android APK**（Jetpack Compose Material 3 规范、功能与全 19 套仪表盘 UI 100% 同步）；彻底修复彦阳保护板离车挂起连接 15 秒误报「服务发现超时」并导致 `disconnecting` 永久死锁无法自动回连的问题，补齐回前台自动唤醒；修复彦阳解绑/重绑状态与 UI 显示错乱、新增扫描开关切换与解绑二次确认；修复 iOS「免九号出行开屏」页偶发自动切换黑夜模式（同步 UIKit `UIWindow` 外观 + 解耦 18Hz 蓝牙车速与页面表单重绘）；补齐诊断日志全格式车辆 SN 脱敏、`0x71/0xFF` 重复退屏日志去重与 YYBMS 异常体检。
- **v1.1.0（Build 16）**：全链路低延迟升级（九号蓝牙车速升级 15–18Hz 单在途闭环采样、取消原车霍尔车速二次弹簧滞后、新增 50Hz IMU 加速超前补偿、5 寸推荐帧率提升至 20 FPS、`CVPixelBufferPool` 池化零分配渲染）；新增**霍尔 vs GPS 稳态自动标定与 3 位小数倍率校准**；落地 10 项全量代码 Review 优化（车机退屏 `0x71/0xFF` 联动停流、后台 30Hz 定时挂起省电、BLE 认证超时熔断、单程清零与极速对齐霍尔、诊断报告补齐车辆蓝牙专段并异步落盘、清理敏感凭证引导文案）。
- **v1.0.0（Build 15）**：新增高德天气数据源与 12 秒渐隐下雨提醒横幅；全 19 套主题统一左上角可开关高德导航窗；新增 9 套仪表主题（总计 19 套）与独立主题库；新增终点自动结束导航与原车单次里程只读同步。
- **v0.9.0（Build 14）**：新增可选本机按 P 键设备配对（二次弹窗防误触，日常连接严格只读）与 GitHub Releases 静默版本检测提醒。
- **v0.8.0（Build 13）**：新增 **曲速穿梭（WarpTunnel 3D 透视隧道）** 与 **锋线竞速（Blade Sport 重机斜坡折线功率条）** 两套皮肤（总数达 10 套）；全系升级无框纯黑暗角融合与纯表盘皮肤导航视口热插拔；全面精简清理 App 内 3 处重复设置项（导航样式归「导航」页、避让模式归「设置」页、彦阳电流极性归「电池」页）。
- **v0.7.0（Build 12）**：新增九号原厂胎压/胎温只读监测（`BLE 0x04:0x8A`，设置可开关，无传感器自动零占位隐藏，异常高低压/高温变色告警）；iOS H.264 编码升级 `vImage` Full-Range NV12 SIMD 转换消除车机黑底发灰；新增「使用指南与常见问题」。
- **v0.6.0（Build 11）**：新增「免九号出行自动开屏（路线 A）」——支持导入用户自有 32 位离线蓝牙凭证（仅本机 Keychain 加密保存），采用只读 V2 协议（`0x5B → 0x5D`，绝不发 `0x5C` 写密钥、不顶掉官方无感解锁）+ 闭合白名单 `0x23:0x71` 自动唤醒仪表投屏、探活保活与优雅退屏，并支持优先显示原车蓝牙霍尔实时车速（`DIS 0x01:0x26`），蓝牙断开自动无缝回退 GPS+IMU。
- **v0.5.1（Build 10）**：修复行驶中途打开 App 首次 GPS 坐标系混用问题；显示层临界阻尼弹簧提速（`omega: 14.5 → 26.0`，零过冲）、50Hz 残差追赶提速（`0.14s → 0.08s`）、状态步进提频至 30Hz 消除加减速慢半拍；修复 3～5 km/h 平顺慢溜误触发 ZUPT 归零。
- **v0.5.0（Build 9）**：在保持 8 套仪表盘皮肤零改动前提下，全 App 界面重绘为 Apple 原生 HIG 风格；新增 **跟随系统 / 浅色 / 深色** 外观切换；重绘 1024×1024 原生风格 App 图标。
- **v0.4.2（Build 8）**：移除高德 Key 输入框 `SecureField` 改为脱敏展示 + `.oneTimeCode` 编辑，消除输入地址/Key 时弹出 iOS“是否保存密码”提示。
- **v0.4.1（Build 7）**：修复导航左右转向箭头反向（高德 v5 步骤索引修正）；保留动能回收负功率并新增彦阳电流方向 3 档极性设置；优化彦阳蓝牙首次连接与重连退避；修复锁屏/解锁 `H.264 -12903` 编码器失效。
- **v0.4.0（Build 6）**：升级无磁力计 `.xArbitraryZVertical` + 2D 水平矢量积分 + Smith Predictor 延迟补偿 + `upG` 颠簸感知速度融合；新增临界阻尼动画器、5 寸投屏 4 级 RTT 拥塞控制、高德底图 24 项 LRU 缓存与非投屏退后台省电休眠。
- **v0.3.0 ~ v0.3.2（Build 3–5）**：新增智能诊断中心（健康体检、YYBMS 原始 HEX 抓包、JSONL 日志与一键脱敏导出）；恢复纯原生 `TabView` 并补齐 `iOS 27.2 SDK` 元数据以正确显示 iOS 26+ 原生液态玻璃；默认电池参数调整为 54V / 90Ah。
- **v0.2.0（Build 2）**：聚焦 5 寸 `848×480` 屏幕，扩展至 8 套旗舰仪表皮肤（6 套小地图导航 + 2 套纯表盘无地图）。
- **v0.1.0（Build 1）**：初始版本，打通九号无线投屏、彦阳保护板只读蓝牙遥测与高德电动自行车导航。

---

## 开源致谢与许可

详见 `LICENSES/` 目录：
- `maibms-MIT.txt`（YYBMS 协议布局参考）
- `KCP-LICENSE.txt`（skywind3000/kcp MIT）
- `YANYANG-BMS-LICENSE.txt`
- 底层九号投屏协议与 HUD/融合思路参考了 `xmz28/CarWithin`、`zyfzsi/NinebotDash` 等社区公开开源项目，特此致谢。

---

> **再次提醒**：本项目纯属个人自用学习记录，不提供任何商业支持或担保，**下载后请于 24 小时内删除**。
