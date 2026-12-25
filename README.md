<div align="center">
  <h1>九号仪表投屏 · NinebotDash9hao</h1>
  <p><strong>iOS / Android 非官方定制版 · 双端统一 <code>v1.7.2-custom.10</code>（Build 53）· 2026-12-25 更新</strong></p>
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
| **Android** | [Android 正式签名 APK（v1.7.2-custom.10 / Build 53）](https://github.com/qbqb14159/NinebotDash9hao/releases/download/v1.7.2-custom.10/NinebotDash9hao-Android-1.7.2-custom.10-build53-release.apk) | 固定正式签名（V1+V2+V3），可直接覆盖安装升级 |
| **iOS** | [iOS 未签名 IPA（v1.7.2-custom.10 / Build 53）](https://github.com/qbqb14159/NinebotDash9hao/releases/download/v1.7.2-custom.10/NinebotDash9hao-1.7.2-custom.10-build53-unsigned.ipa) | 未签名包，需使用 SideStore / AltStore / Feather / TrollStore 等自行签名安装 |
| **校验与说明** | [v1.7.2-custom.10 Release 页面](https://github.com/qbqb14159/NinebotDash9hao/releases/tag/v1.7.2-custom.10) | 含安装包 `.sha256` 校验文件与更新说明 |

## 本版更新（v1.7.2-custom.10 / Build 53 · 双端正式版）

本版为 **iOS & Android 双端统一正式版**，重点修复中国大陆轨迹复盘地图偏移，并同步延续 `custom.9` 的双端定制诊断日志与防误开趟特性：

1. **中国大陆骑行轨迹地图展示 GCJ-02 纠偏（不改写原始 WGS-84 数据）**
   - 新增双端统一展示转换入口 `TripGeoMath.toDisplayCoordinate`（中国大陆自动转换 GCJ-02，海外保持 WGS-84 原值）；所有历史行程无需迁移，升级后打开复盘即自动贴合道路。
   - **iOS 端**全面接入 `TripDetailView`（热力轨迹/起终点/停车点/游标）、`TripPlaybackView`（离线回放路线与游标）、`TripHistoryStatsView`（多行程足迹叠图）、`TripSharePosterView`（分享海报底图、轨迹与 300m 隐私圈）及 `AppleMapTileProvider`（导航选 Apple 地图底图不再反向偏移）。
   - 底层 `trackPoints`、归档 JSONL、里程/配速统计与 GPX/CSV 导出均保持标准 WGS-84，导航核心引擎零改动。
2. **防室内 GPS 漂移误开骑行记录 & 定制模块专属诊断日志系统**
   - 未连接九号仪表投屏、仪表 Wi-Fi、原车蓝牙或彦阳 BMS 时，绝不因室内 GPS 漂移自动开趟；设置页「诊断与反馈」支持「定制诊断 / 原版日志」分段切换、24h 自动复位 DEBUG 与脱敏三件套 ZIP 导出。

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
