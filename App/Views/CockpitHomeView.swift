import NavHUDCore
import SwiftUI

struct CockpitHomeView: View {
    @EnvironmentObject private var coordinator: AppCoordinator
    @State private var showFullScreenHUD = false
    @State private var showThemeGallery = false
    @State private var showDiagnostics = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    if coordinator.shouldShowUpdateBanner, let update = coordinator.availableUpdate {
                        updateAvailableBanner(update)
                    }

                    if coordinator.castTelemetry.portOccupiedWarning {
                        portWarningBanner
                    }

                    // 1. 实时 5 寸仪表离屏渲染预览卡（仪表盘本身像素 UI 保持原样不变）
                    hudPreviewCard

                    // 2. 8 套仪表皮肤横向快捷切换栏
                    themeSelectorCard

                    // 3. 一键开始 / 停止九号投屏原生主按钮
                    castControlButton

                    // 4. 4 宫格实时遥测卡片（独立 4Hz 节流观察，滚动零整页重绘）
                    CockpitMetricsGridView(
                        metricsStore: coordinator.metricsStore,
                        bmsManager: coordinator.bmsManager,
                        accelerationUnit: coordinator.settings.accelerationUnit,
                        mockModeEnabled: coordinator.settings.mockModeEnabled
                    )

                    // 5. 快捷驾驶控制分组卡
                    quickActionCard
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("仪表")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showDiagnostics = true
                    } label: {
                        if coordinator.diagnosticAlertCount > 0 {
                            Label("诊断", systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                        } else {
                            Image(systemName: "stethoscope")
                        }
                    }
                }

                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showFullScreenHUD = true
                    } label: {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                    }
                }
            }
            .navigationDestination(isPresented: $showDiagnostics) {
                DiagnosticCenterView()
                    .environmentObject(coordinator)
            }
            .fullScreenCover(isPresented: $showFullScreenHUD) {
                FullScreenHUDView()
                    .environmentObject(coordinator)
            }
            .sheet(isPresented: $showThemeGallery) {
                ThemeGalleryView()
                    .environmentObject(coordinator)
            }
            .sheet(isPresented: $coordinator.showWhatsNewSheet, onDismiss: { coordinator.dismissWhatsNew() }) {
                whatsNewSheetView
            }
        }
    }

    // MARK: - Subviews

    private func updateAvailableBanner(_ update: AppReleaseUpdateInfo) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "arrow.down.circle.fill")
                .font(.title2)
                .foregroundStyle(.blue)
            VStack(alignment: .leading, spacing: 2) {
                Text("发现新版本 v\(update.latestVersion)")
                    .font(.subheadline.weight(.semibold))
                Text("点击前往 GitHub Releases 下载最新自签包")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Link("下载", destination: update.htmlURL)
                .font(.caption.weight(.semibold))
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            Button {
                coordinator.dismissCurrentUpdateBanner()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(12)
        .nativeGroupedCard()
    }

    private var portWarningBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.title3)
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("检测到 5012/5013 端口被占用")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                Text("请上划彻底关闭后台官方「九号出行」App 后再重开投屏。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(14)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.35), lineWidth: 0.75)
        )
    }

    private var hudPreviewCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            NativeCardHeader(
                title: "实时推流预览 · \(coordinator.settings.screenSize.shortTitle)",
                systemImage: "display",
                trailingText: "\(coordinator.settings.screenSize.pixelWidth)×\(coordinator.settings.screenSize.pixelHeight) · \(coordinator.settings.effectiveFPS) FPS",
                tint: .blue
            )

            HUDCanvasView(hub: coordinator.previewHub)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .aspectRatio(
                    CGFloat(coordinator.settings.screenSize.pixelWidth) / CGFloat(coordinator.settings.screenSize.pixelHeight),
                    contentMode: .fit
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(
                            coordinator.castTelemetry.instrumentConnected ? Color.green.opacity(0.6) : Color(uiColor: .separator).opacity(0.35),
                            lineWidth: 1
                        )
                )
                .onTapGesture {
                    showFullScreenHUD = true
                }

            HStack(spacing: 8) {
                Circle()
                    .fill(coordinator.castTelemetry.instrumentConnected ? Color.green : (coordinator.castTelemetry.isCasting ? Color.orange : Color(uiColor: .tertiaryLabel)))
                    .frame(width: 8, height: 8)
                Text(coordinator.castTelemetry.statusText)
                    .font(.caption)
                    .foregroundStyle(coordinator.castTelemetry.instrumentConnected ? .green : .secondary)
                    .lineLimit(1)
                Spacer()
                if let rtt = coordinator.castTelemetry.rttMilliseconds, coordinator.castTelemetry.isCasting {
                    Text("RTT \(rtt) ms")
                        .font(.caption2.monospacedDigit().weight(.semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.blue.opacity(0.12), in: Capsule())
                        .foregroundStyle(.blue)
                }
            }
        }
        .padding(14)
        .nativeGroupedCard()
    }

    private var themeSelectorCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                NativeCardHeader(
                    title: "仪表皮肤（\(HUDThemeStyle.allCases.count) 套）",
                    systemImage: "paintpalette.fill",
                    tint: .indigo
                )
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        coordinator.settings.hudAppearanceMode = coordinator.settings.hudAppearanceMode == .dark ? .light : .dark
                    }
                } label: {
                    Label(
                        coordinator.settings.hudAppearanceMode.title,
                        systemImage: coordinator.settings.hudAppearanceMode == .light ? "sun.max.fill" : "moon.fill"
                    )
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(
                        (coordinator.settings.hudAppearanceMode == .light ? Color.orange : Color.indigo).opacity(0.14),
                        in: Capsule()
                    )
                    .foregroundStyle(coordinator.settings.hudAppearanceMode == .light ? .orange : .indigo)
                }
                .buttonStyle(.plain)

                Button {
                    showThemeGallery = true
                } label: {
                    HStack(spacing: 3) {
                        Text("全部主题")
                        Image(systemName: "chevron.right")
                    }
                    .font(.caption.weight(.semibold))
                }
                .buttonStyle(.borderless)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(coordinator.orderedThemes) { theme in
                        let isSelected = coordinator.settings.themeStyle == theme
                        let isFav = coordinator.isFavoriteTheme(theme)
                        let rgb = theme.accentRGB
                        let accent = Color(red: rgb.0, green: rgb.1, blue: rgb.2)
                        Button {
                            withAnimation(.easeInOut(duration: 0.18)) {
                                coordinator.settings.themeStyle = theme
                            }
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 5) {
                                    if isFav {
                                        Image(systemName: "star.fill")
                                            .font(.caption2)
                                            .foregroundStyle(isSelected ? .yellow : .orange)
                                    } else {
                                        Image(systemName: theme.hasMiniMap ? "map.fill" : "gauge.with.needle.fill")
                                            .font(.caption2)
                                            .foregroundStyle(isSelected ? .white : accent)
                                    }
                                    Text(theme.title)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(isSelected ? .white : .primary)
                                }
                                Text(theme.englishTag)
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(isSelected ? .white.opacity(0.85) : .secondary)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 9)
                            .background(
                                isSelected
                                    ? AnyShapeStyle(Color.accentColor)
                                    : AnyShapeStyle(Color(uiColor: .tertiarySystemGroupedBackground)),
                                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .strokeBorder(
                                        isSelected ? Color.clear : Color(uiColor: .separator).opacity(0.30),
                                        lineWidth: 0.5
                                    )
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(14)
        .nativeGroupedCard()
    }

    private var castControlButton: some View {
        let casting = coordinator.castTelemetry.isCasting
        return Button {
            coordinator.toggleCasting()
        } label: {
            Label(
                casting ? "停止仪表投屏" : "一键开始九号投屏",
                systemImage: casting ? "stop.circle.fill" : "dot.radiowaves.left.and.right"
            )
            .font(.headline)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .tint(casting ? .red : .blue)
    }

    private var quickActionCard: some View {
        VStack(spacing: 12) {
            NativeCardHeader(
                title: "快捷控制",
                systemImage: "slider.horizontal.3",
                tint: .blue
            )

            Toggle(isOn: $coordinator.settings.powerWaveformOverlayEnabled) {
                Label("实时功率波形浮窗", systemImage: "chart.xyaxis.line")
                    .font(.subheadline)
            }
            .tint(.cyan)

            Toggle(isOn: $coordinator.settings.mockModeEnabled) {
                Label("模拟骑行 & 模拟功率（无车调试）", systemImage: "waveform.path.ecg")
                    .font(.subheadline)
            }

            Toggle(isOn: $coordinator.settings.mockNitroPreviewEnabled) {
                Label("氮气加速三阶段特效演示", systemImage: "flame.fill")
                    .font(.subheadline)
            }
            .tint(.purple)

            if coordinator.settings.mockModeEnabled {
                Toggle(isOn: $coordinator.settings.mockRainPreviewEnabled) {
                    Label("模拟下雨提醒横幅预览", systemImage: "cloud.rain.fill")
                        .font(.subheadline)
                }
                .tint(.cyan)
            }

            Divider()

            HStack(spacing: 10) {
                Button {
                    showFullScreenHUD = true
                } label: {
                    Label("全屏预览", systemImage: "rectangle.inset.filled")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)

                Button(role: .destructive) {
                    coordinator.resetTrip()
                } label: {
                    Label("行程清零", systemImage: "arrow.counterclockwise")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
            }
        }
        .padding(14)
        .nativeGroupedCard()
    }

    private var whatsNewSheetView: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("九号骑行仪表g v1.5.0")
                            .font(.title2.bold())
                        Text("全新氮气加速特效、3 套创意皮肤、主题收藏置顶与暗色地图升级")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    whatsNewRow(icon: "flame.fill", color: .purple, title: "全局三阶段氮气加速特效", detail: "支持原厂 0x5E / 功率算法双路径触发、虚拟气罐冷却与 8 套配色（含幻彩光），可在设置或首页一键试看。")
                    whatsNewRow(icon: "sparkles", color: .teal, title: "新增 3 套创意皮肤（共 25 套）", detail: "新增「极光弦澜」「萤火微光」「功率动效」，全系支持深色版 / 白色版双切。")
                    whatsNewRow(icon: "star.fill", color: .orange, title: "主题星标收藏与首页置顶", detail: "在主题库点击星标即可收藏常用皮肤，首页快捷皮肤栏自动置顶。")
                    whatsNewRow(icon: "map.fill", color: .blue, title: "全屏地图暗色瓦片联动", detail: "切深色/白色版实时刷新高德暗黑/亮色街景底图，全屏地图不再受左上小窗开关限制。")
                }
                .padding(20)
            }
            .navigationTitle("新版特性")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("开始体验") {
                        coordinator.dismissWhatsNew()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func whatsNewRow(icon: String, color: Color, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(color)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

private struct CockpitMetricsGridView: View {
    @ObservedObject var metricsStore: LiveMetricsStore
    @ObservedObject var bmsManager: YYBMSBluetoothManager
    let accelerationUnit: AccelerationUnit
    let mockModeEnabled: Bool

    var body: some View {
        let m = metricsStore.metrics
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
            StatusMetricTile(
                title: "彦阳实时功率",
                value: m.powerWatts.map { "\($0) W" } ?? "-- W",
                subtitle: "峰值 \(m.peakPowerWatts)W",
                accent: (m.powerWatts ?? 0) < -20 ? .green : .blue,
                icon: "bolt.fill"
            )
            StatusMetricTile(
                title: "纵向加速度",
                value: accelerationUnit == .gForce
                    ? String(format: "%+.2f G", m.longitudinalG)
                    : String(format: "%+.1f m/s²", m.longitudinalG * 9.80665),
                subtitle: "GPS + 50Hz IMU",
                accent: m.longitudinalG < -0.15 ? .red : .orange,
                icon: "speedometer"
            )
            StatusMetricTile(
                title: "电池电量 / 总压",
                value: "\(m.socPercent.map { "\($0)%" } ?? "--%") · \(m.voltageVolts.map { String(format: "%.1fV", $0) } ?? "--V")",
                subtitle: mockModeEnabled ? "模拟保护板" : bmsManager.phase.rawValue,
                accent: m.bmsHasAlarm ? .red : .green,
                icon: "battery.75"
            )
            StatusMetricTile(
                title: "本次里程 / 极速",
                value: String(format: "%.1f km", m.tripDistanceKm),
                subtitle: String(format: "极速 %.1f km/h", m.maxSpeedKmh),
                accent: .indigo,
                icon: "road.lanes"
            )
        }
    }
}

private struct StatusMetricTile: View {
    let title: String
    let value: String
    let subtitle: String
    let accent: Color
    let icon: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(accent)
                Text(title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Text(value)
                .font(.headline.monospacedDigit())
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Text(subtitle)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .nativeGroupedCard(cornerRadius: 15)
    }
}
