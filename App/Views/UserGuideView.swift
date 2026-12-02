import SwiftUI

/// 原生 iOS 分组式「使用指南与常见问题」页面，集中收纳上车配置与排障要点
struct UserGuideView: View {
    @State private var copiedNinebotKey = false

    var body: some View {
        Form {
            Section("1. 免「九号出行」直接开屏与原密码获取") {
                guideRow(
                    icon: "antenna.radiowaves.left.and.right",
                    tint: .blue,
                    title: "方式一：提取原密码（推荐 · 完全不顶号）",
                    detail: "车端只保存 1 份蓝牙密码。在 Root 安卓备机或 Mac 安卓模拟器（如 MuMu Pro / Android Studio 非 Play 镜像）登录官方「九号出行」同步车辆列表（切勿解绑重配），从本地 /data/data/ 下 ble_devices.json 或 device-db 读取 32 位原密码填进本 App，即可与官方无感解锁完美共存。注：新版九号出行云端接口已加密，iOS 普通抓包无法看到明文。"
                )
                guideRow(
                    icon: "hand.point.up.left.fill",
                    tint: .orange,
                    title: "方式二：内置按 P 键配对（0x5C · 会顶号）",
                    detail: "若不便提取原密码，可直接在「免九号出行开屏」页本地生成 16 字节随机新密钥并按车把 P 键写入。风险提示：0x5C 会覆盖车端原密码导致官方 App 暂时无法蓝牙直连，回官方 App 重配即可恢复。所有凭证提取与配对风险请自行评估承担。"
                )
                guideRow(
                    icon: "arrow.triangle.2.circlepath",
                    tint: .teal,
                    title: "如果 0x01 模式未切屏",
                    detail: "不同固件对开屏模式略有差异，可在车辆蓝牙设置页将开屏指令模式切换为「兼容导航容器 (0x02)」后重试，或点击页面底部的「立即发送唤醒投屏」实车测试。"
                )
                Link(destination: URL(string: "https://github.com/liberty322/NinebotKey")!) {
                    Label("免费开源凭证提取指路：liberty322/NinebotKey", systemImage: "safari")
                }
                Button {
                    UIPasteboard.general.string = "https://github.com/liberty322/NinebotKey"
                    copiedNinebotKey = true
                } label: {
                    Label(copiedNinebotKey ? "已复制 NinebotKey 地址" : "复制 NinebotKey 项目链接", systemImage: copiedNinebotKey ? "checkmark" : "doc.on.doc")
                }
            }

            Section("2. 投屏端口冲突与锁屏保活") {
                guideRow(
                    icon: "exclamationmark.triangle.fill",
                    tint: .orange,
                    title: "报 5012 端口被占用怎么办",
                    detail: "请先将后台挂着的官方「九号出行」或其他投屏 App 彻底划掉，再重新点击「开始投屏」。若使用传统借桥方式，也请在仪表出画后立即划掉官方 App。"
                )
                guideRow(
                    icon: "lock.fill",
                    tint: .green,
                    title: "放兜里锁屏不断流",
                    detail: "确认已开启「锁屏静音后台保活」，并在 iOS 系统设置中把本 App 的定位权限设为「始终允许」，即可熄屏放口袋持续推流与导航。"
                )
            }

            Section("3. 高德骑行导航 Key 申请避坑") {
                guideRow(
                    icon: "map.fill",
                    tint: .blue,
                    title: "务必选择「Web服务」类型",
                    detail: "前往高德开放平台创建应用添加 Key 时，服务平台必须勾选「Web服务」（切勿误选 iOS 平台或 JS API），IP 白名单留空即可。Key 仅加密存在本机钥匙串。"
                )
                guideRow(
                    icon: "wifi.exclamationmark",
                    tint: .teal,
                    title: "连仪表无网热点如何导航",
                    detail: "本 App 已将投屏 UDP 绑定在 Wi-Fi (en0)，高德导航请求自动走手机蜂窝流量；如遇系统弹窗询问「是否继续使用无线局域网」，选择允许或保持蜂窝助理开启即可。"
                )
            }

            Section("4. 彦阳保护板与原厂胎压 / 车速") {
                guideRow(
                    icon: "bolt.batteryblock.fill",
                    tint: .green,
                    title: "动能回收不是负功率？",
                    detail: "因不同批次电池排线或分流器方向差异，若拧电门与动能回收正负号反了，可在「电池」页或「设置」中将「彦阳电流方向」切换为「反向取反」，即刻生效无需重连。"
                )
                guideRow(
                    icon: "gauge.with.dots.needle.67percent",
                    tint: .purple,
                    title: "原车车速与原厂胎压",
                    detail: "连上九号车辆蓝牙后，默认优先读取原车霍尔车速（1:1 零延迟对齐车表），蓝牙断开自动无缝切回 GPS + 50Hz 惯导融合；若车上装有原厂胎压传感器，仪表顶部安全区下方会自动浮现前后胎压与胎温（无传感器自动隐藏）。"
                )
            }
        }
        .navigationTitle("使用指南与常见问题")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func guideRow(icon: String, tint: Color, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .foregroundStyle(tint)
                .font(.body)
                .frame(width: 22)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }
}
