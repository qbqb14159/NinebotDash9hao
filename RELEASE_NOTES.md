## 九号仪表投屏 v1.7.2-custom.10（Build 53 · iOS & Android 双端正式版）

本版为 **iOS & Android 双端统一正式版**，重点修复中国大陆骑行轨迹复盘/回放/足迹/海报及 iOS Apple 地图导航底图的坐标系偏移问题，同时保持原始轨迹存储与 GPX 导出为国际标准 WGS-84。

### 核心修复与优化（iOS & Android）

- **中国大陆轨迹地图展示 GCJ-02 纠偏（历史行程自动对齐）**：
  - 双端 `TripGeoMath` 新增统一展示坐标转换 `toDisplayCoordinate`（国内自动转 GCJ-02，海外保持 WGS-84 零偏移）；不改写底层落盘 `trackPoints` 与 GPX/CSV 导出，升级后打开历史行程即可直接精准贴合道路。
  - **iOS 端**全面接入轨迹详情热力图（路线、起终点、停车点、游标）、离线回放（路线与实时游标）、多行程足迹叠图及单次分享海报（`MKMapSnapshotter` 底图、轨迹投影与 300 m 隐私圈）。
  - **iOS 导航 Apple 地图底图对齐**：`AppleMapTileProvider` 移除多余的 `gcj02ToWgs84` 反算，直接以 `centerGcj` 对齐高德 GCJ-02 路线；导航核心引擎与默认高德瓦片链路零改动。
- **回归单测补齐**：双端新增 `tripDisplayCoordinateAppliesGcj02InMainlandChinaAndPreservesOverseas` 回归用例，验证国内约 300–600 m 纠偏与海外 0 偏移契约。

### 下载资产与校验

- Android：`NinebotDash9hao-Android-1.7.2-custom.10-build53-release.apk`（及 `.sha256`）
- iOS：`NinebotDash9hao-1.7.2-custom.10-build53-unsigned.ipa`（及 `.sha256`）

### 安装提示

- **Android**：固定正式签名（V1+V2+V3），可直接覆盖安装升级（覆盖 Build 36–52 均无需卸载）。
- **iOS**：未签名 IPA，请使用 SideStore / AltStore / Feather / TrollStore 等自签安装，覆盖安装保留全部历史骑行数据。
