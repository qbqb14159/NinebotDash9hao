<div align="center">
  <h1>九号仪表投屏 · NinebotDash9hao</h1>
  <p><strong>iOS / Android 非官方定制版 · 双端统一 <code>v1.7.2-custom.9</code>（Build 52）· 2026-12-25 更新</strong></p>
  <p>
    <a href="https://github.com/qbqb14159/NinebotDash9hao/releases/latest">
      <img src="https://img.shields.io/github/v/release/qbqb14159/NinebotDash9hao?label=NinebotDash9hao%20Release&color=0ea5e9&style=flat-square" alt="NinebotDash9hao Latest Release" />
    </a>
    <a href="LICENSE">
      <img src="https://img.shields.io/badge/License-GPL--3.0-22c55e?style=flat-square" alt="License: GPL-3.0" />
    </a>
  </p>
</div>

> 基于 [`zyfzsi/NinebotDash`](https://github.com/zyfzsi/NinebotDash) 上游 `v1.7.2` 定制维护的九号 5 寸 / 7 寸仪表无线投屏双端应用。保留上游内置与热加载主题体系，新增骑行黑匣子与周期报告、到达电量估算、独立里程校准、锁屏独立导航、彦阳 BMS 与九号原车蓝牙增强、日间白底模式及实时功率波形浮窗。

## 下载定制版

| 平台 | 安装包 | 安装方式 |
| --- | --- | --- |
| **Android** | [Android 正式签名 APK（v1.7.2-custom.9 / Build 52）](https://github.com/qbqb14159/NinebotDash9hao/releases/download/v1.7.2-custom.9/NinebotDash9hao-Android-1.7.2-custom.9-build52-release.apk) | 固定正式签名（V1+V2+V3），可直接覆盖安装升级 |
| **iOS** | [iOS 未签名 IPA（v1.7.2-custom.9 / Build 52）](https://github.com/qbqb14159/NinebotDash9hao/releases/download/v1.7.2-custom.9/NinebotDash9hao-1.7.2-custom.9-build52-unsigned.ipa) | 未签名包，需使用 SideStore / AltStore / Feather / TrollStore 等自行签名安装 |
| **校验与说明** | [v1.7.2-custom.9 Release 页面](https://github.com/qbqb14159/NinebotDash9hao/releases/tag/v1.7.2-custom.9) | 含安装包 `.sha256` 校验文件与更新说明 |

## 本版更新（v1.7.2-custom.9 / Build 52 · 双端正式版）

本版为 **iOS & Android 双端统一正式版**，落地双端 1:1 对齐的「定制模块专属诊断日志系统」，并同步包含 Android 液态玻璃 UI 壳层更新：

1. **防室内误开骑行记录（双端）**
   - 骑行自动记录新增硬件连接前置门槛：未连接九号仪表投屏、仪表 Wi-Fi、原车蓝牙或彦阳 BMS 任一硬件时，即使手机室内 GPS 漂移报速也绝不自动开趟记录。
2. **双端「定制模块专属诊断日志系统」（iOS & Android 1:1 对齐）**
   - 独立于原版日志的 5×512 KB 磁盘滚动 JSONL + 500 条内存热环，覆盖调度、骑行中枢、轨迹存储、云同步、蓝牙密钥、研阳 BMS、安全守护、投屏启动、导航瓦片、主题扩展 10 大定制模块，零热路径阻塞并在应用退后台/退出时自动刷盘。
   - 消除 BLE 密钥会话重建静默吞错、研阳 BMS 丢包盲区及 `<100 m` 短程静默丢弃盲区，高频异常采用 30s/60s 窗口聚合，避免刷屏与 I/O 抖动。
   - 设置页「诊断与反馈」新增 **定制诊断 / 原版日志** 分段切换，共用默认开启的隐私脱敏开关（覆盖 SN / MAC / 坐标 / 本机路径 / iCloud 书签 / SAF URI / `dev#<6hex>` 设备指纹与敏感键名），支持 **INFO / DEBUG（24 小时自动回落 INFO）** 切换、10 大模块胶囊筛选、一键导出三件套 ZIP 诊断包（`manifest.json` + `custom-diag.jsonl` + `upstream-recent.txt`）与一键复制可读摘要。
3. **Android 端三档界面风格与液态玻璃 UI（一并包含）**
   - 在「设置 → 界面风格」提供 **液态玻璃（默认） / 纯色悬浮 / 安卓原生** 三档选项并持久化；Android 13+ 启用原生 AGSL 光学折射与可拖拽透镜底栏，支持「底栏白底 / 黑底」与顶栏状态栏渐变护幕防叠字。

## 功能入口一览

| 入口 | 主要功能 |
| --- | --- |
| **仪表** | 连接九号仪表开始无线投屏，一键切换日间白底模式与 TFT 日夜联动，开启实时功率波形浮窗，查看实时状态胶囊与预计到达电量。 |
| **骑行** | 黑匣子行程自动记录、轨迹与海拔爬升回放、分段能耗分析、行程标签编辑、车辆/电池配置绑定、周/月/年周期报告、个人纪录（PR）、300 m 脱敏海报分享及 GPX/CSV 导入导出。 |
| **导航** | 锁屏独立后台导航（确认路线后锁屏等待投屏或骑行中断屏均可继续更新进度、判断偏航并播报语音）、到达电量估算、剩余续航与返程余量提示（偏航重算后按原出发路线基准估算）。 |
| **设置** | 连接九号原车蓝牙（含离线密钥修复）与彦阳 BMS，调整霍尔测速倍率与独立仪表里程倍率，管理主题与预装 FluxVM 皮肤（复古双盘 / 跃马黄表），以及查看/导出「定制诊断 / 原版日志」脱敏 ZIP 诊断包。 |

> 上游部分外置控制器（如雁鑫 / VIT MCU / 蓝石）界面入口在本定制版的 4-Tab UI 中默认隐藏，仅保留底层兼容能力。

## 使用说明与关键口径

### 里程校准
- 在骑行详情页可对照 **仪表里程** 与 **GPS 里程** 在同一有效路段内的偏差。
- GPS 或配对覆盖率不足 **80%** 时，界面隐藏全程偏差，也不给出倍率调整建议。
- 仪表里程倍率默认跟随霍尔测速倍率，也可单独调整；建议倍率需由你手动确认后才会应用，不会改写历史行程记录。

### 到达电量与电量有效期
- 手机端与投屏仪表同源计算预计到达电量、剩余续航和返程余量。
- 彦阳 BMS 的电量百分比与剩余容量分别按 **15 秒** 判断是否过期，功率更新不会延长电量有效期；未单独建档的 15 串电池按电芯类型估算标称电压（三元锂 `54.75 V`，磷酸铁锂 `48 V`）。
- 原车蓝牙电量的有效期为 **45 秒**。

### 骑行报告与隐私脱敏
- 在行程详情页为行程添加或切换标签，再在周期报告中按标签、电池或时间范围筛选，查看环比变化、个人纪录与估算电费。
- 导出或分享海报前可开启 **起终点 300 米轨迹脱敏**；若短途行程全部位于隐藏范围内，海报不绘制轨迹线。

### 权限与安装提示
- **锁屏导航与后台记录**：请授予「始终允许」后台定位权限及蓝牙/附近设备权限，并将应用加入系统电池优化白名单。
- **Android 升级**：Build 36 及之后版本均使用同一固定正式签名，可直接覆盖安装；如仍停留在 Build 35 或更早调试签名包，请先卸载再安装。
- **iOS 安装**：下载 `.ipa` 后通过自签工具安装；若出现旧版历史数据兼容提示，建议先通过应用内备份导出行程记录。

## 许可与声明

本项目为非官方修改版，源代码许可证为 [GPL-3.0-only](LICENSE)。原始项目 [`zyfzsi/NinebotDash`](https://github.com/zyfzsi/NinebotDash)、作者署名及第三方素材说明见 [NOTICE](NOTICE)。

本仓库维护者对原创说明文档的使用声明见 [MIT + NO CLAUDE License（MITNC-1.0）](https://github.com/the-shop/mitnc)，不改变源代码的 GPL-3.0-only 许可。
