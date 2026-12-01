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

1. **8 套 5 寸像素级定制仪表皮肤（`848×480`）**
   - **6 套导航小窗皮肤**：战机导航（Fighter NAV）、超跑双环（GT Cockpit）、BMW M Sport、杜卡迪赛道（Ducati Track）、红翼战机（Kinetik Red）、白昼高亮（Daylight Pro）。
   - **2 套无地图纯表盘皮肤**：纯血 GT 双圆表（Pure GT）、跃马黄表（Scuderia Yellow）。
   - 全系严格避让九号仪表顶部状态栏与右上悬浮卡片，并支持手机横屏独立预览模式。

2. **九号低延迟无线投屏**
   - Wi-Fi `en0` 网卡绑定 + 蜂窝网络导航并存，连九号无网热点时手机流量不断网。
   - 默认 `15 FPS` 硬编 H.264/UDP（5 寸 `5012/5013`）与 H.264/KCP（7 寸），内置 4 级 RTT 拥塞码率自适应、等红灯低帧排空、锁屏静音音频保活与编解码会话自动重建。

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
- `Tests/NavHUDCoreTests/`：覆盖 YYBMS 实车报文、九号协议、导航偏航、速度融合、坐标系防反相与 HUD 安全区的单元测试
- `NinebotFighterHUD.xcodeproj`：Xcode 工程文件
- `Scripts/build_unsigned_ipa.sh`：一键编译构建未签名自签 IPA 脚本

---

## 构建与测试

1. **命令行一键构建未签名 IPA**（需 macOS + Xcode）：
   ```bash
   bash Scripts/build_unsigned_ipa.sh
   ```
   产物输出至 `dist/NinebotFighterHUD-0.5.1-unsigned.ipa`（亦可在 GitHub Releases 下载预构建未签名包，使用 Sideloadly / AltStore / SideStore / 爱思助手 / TrollStore 自签安装）。

2. **使用 Xcode 编译运行**：
   打开 `NinebotFighterHUD.xcodeproj`，在 `Signing & Capabilities` 中选择你的 Apple ID / Team 后真机编译运行。

3. **运行核心单元测试**：
   ```bash
   swift test
   ```

---

## 开源致谢与许可

详见 `LICENSES/` 目录：
- `maibms-MIT.txt`（YYBMS 协议布局参考）
- `KCP-LICENSE.txt`（skywind3000/kcp MIT）
- `YANYANG-BMS-LICENSE.txt`
- 底层九号投屏协议与 HUD/融合思路参考了 `xmz28/CarWithin`、`zyfzsi/NinebotDash` 等社区公开开源项目，特此致谢。

---

> **再次提醒**：本项目纯属个人自用学习记录，不提供任何商业支持或担保，**下载后请于 24 小时内删除**。
