<div align="center">
  <h1>九号仪表投屏 · NinebotDash9hao</h1>
  <p><strong>iOS / Android 非官方定制版 · <code>v1.7.2-custom.6</code>（Build 41）· 2026-12-23 更新</strong></p>
  <p>
    <a href="https://github.com/qbqb14159/NinebotDash9hao/releases/latest">
      <img src="https://img.shields.io/github/v/release/qbqb14159/NinebotDash9hao?label=NinebotDash9hao%20Release&color=0ea5e9&style=flat-square" alt="NinebotDash9hao Latest Release" />
    </a>
    <a href="LICENSE">
      <img src="https://img.shields.io/badge/License-GPL--3.0-22c55e?style=flat-square" alt="License: GPL-3.0" />
    </a>
  </p>
</div>

## 下载定制版 · Build 41

[Android 正式签名 APK](https://github.com/qbqb14159/NinebotDash9hao/releases/download/v1.7.2-custom.6/NinebotDash9hao-Android-1.7.2-custom.6-build41-release.apk) · [iOS 未签名 IPA（需自行签名）](https://github.com/qbqb14159/NinebotDash9hao/releases/download/v1.7.2-custom.6/NinebotDash9hao-1.7.2-custom.6-build41-unsigned.ipa) · [更新说明与 SHA-256 校验文件](https://github.com/qbqb14159/NinebotDash9hao/releases/tag/v1.7.2-custom.6)

- **锁屏导航**：请先允许后台定位。确认路线后锁屏等待车辆连接，或骑行中投屏断开时，手机仍会更新导航进度、判断偏航并播报语音。行驶中若定位中断，应用会尝试恢复定位。
- **彦阳 15S 电池**：修复部分车型到达电量持续显示 `--` 的问题。导航按电芯类型估算标称电压，15 串三元锂为 54.75 V，磷酸铁锂为 48 V。
- **Android 新增**：到达电量与返程提示、仪表里程与 GPS 对照、行程标签编辑、周期报告及脱敏海报分享。

本版尚未完成双端实车路测。到达电量仅供参考，请预留安全余量。

## 定制版功能

| 入口 | 可以做什么 |
| --- | --- |
| 仪表 | 连接车辆、开始投屏，切换日间白底模式，查看实时功率波形和预计到达电量。 |
| 骑行 | 查看行程轨迹、能耗和离线回放，编辑标签和车辆配置，生成周报、月报或年报。 |
| 导航 | 查看预计到达电量、剩余续航和返程余量。偏航重算后，返程按原出发路线估算。 |
| 设置 | 连接九号原车蓝牙和彦阳 BMS，调整霍尔测速倍率及独立仪表里程倍率。 |

### 里程校准

在骑行详情里查看仪表与 GPS **同时有有效数据的路段**。GPS 或配对覆盖率不足 80% 时，不显示全程偏差，也不建议调整倍率。

仪表里程倍率默认跟随霍尔测速倍率，也可独立调整。建议倍率由你确认后才会应用，不改写历史行程。

### 到达电量

手机和仪表根据历史能耗和当前剩余电量估算到达电量。BMS 电量百分比与剩余容量分别按 15 秒判断是否过期，功率更新不会延长电量有效期。原车蓝牙电量的有效期为 45 秒。

### 骑行报告与分享

在行程详情中添加标签，再按标签、电池或时间段筛选报告，查看环比、个人纪录和估算电费。分享前可开启起终点 300 米轨迹脱敏。短途若全部位于隐藏范围内，海报不显示轨迹。

## 许可与声明

本项目为非官方修改版。源代码许可见 [GPL-3.0-only](LICENSE)，原始项目、作者署名及第三方素材说明见 [NOTICE](NOTICE)。

本仓库维护者对原创说明文档的使用声明见 [MIT + NO CLAUDE License（MITNC-1.0）](https://github.com/the-shop/mitnc)，不改变源代码的 GPL 许可。
