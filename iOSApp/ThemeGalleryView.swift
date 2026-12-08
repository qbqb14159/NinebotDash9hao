// Copyright (c) 2026 Fancy (zyfzsi) <https://github.com/zyfzsi/NinebotDash>
// SPDX-License-Identifier: GPL-3.0-only
// Licensed under the GNU General Public License v3.0 with additional terms under Section 7 (see NOTICE).

#if os(iOS)
import CoreGraphics
import SwiftUI
import UIKit

#if canImport(NinebotDashCore)
import NinebotDashCore
#endif

private enum GalleryCategory: String, CaseIterable, Identifiable {
    case all = "all"
    case favorites = "favorites"
    case official = "official"
    case community = "community"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "全部"
        case .favorites: return "收藏"
        case .official: return "官方"
        case .community: return "社区"
        }
    }
}

private enum GalleryPreviewScenario: String, CaseIterable, Identifiable, Hashable {
    case blePower = "ble"
    case gpsOnly = "gps"
    case navigation = "nav"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .blePower: return "实车功率"
        case .gpsOnly: return "手机测速"
        case .navigation: return "高德导航"
        }
    }

    func makeStaticSnapshot(timestamp: Date = Date()) -> TelemetrySnapshot {
        switch self {
        case .blePower:
            return TelemetrySnapshot(
                speedKmh: 48.2, maxSpeedKmh: 64.5, avgSpeedKmh: 36.8, tripDistanceKm: 12.64,
                tripDurationSec: 1245, altitudeMeters: 42, headingDegrees: 128, gpsAccuracyMeters: 3.2,
                hasGPSFix: true, longitudinalG: 0.34,
                telemetrySource: .vehicleBLE, vehiclePowerWatts: 1480, peakPowerWatts: 2850,
                peakRegenWatts: -720, vehicleBatteryPercent: 84, vehicleBatteryVoltage: 79.4,
                batterySourceKind: .vehicleBLE, batteryNominalVoltage: 72,
                vehicleRangeKm: 61.2, vehicleMainPowerOn: true, bleConnected: true, batteryLevel: 0.84,
                speedHistory: [12, 22, 31, 38, 44, 48, 52, 49, 46, 48.2],
                timestamp: timestamp, isSimulated: false, dashboardConnected: true, maxScaleKmh: 80,
                tirePressure: .samplePreview,
                vehicleGear: .samplePreview
            )
        case .gpsOnly:
            return TelemetrySnapshot(
                speedKmh: 52.4, maxSpeedKmh: 61.8, avgSpeedKmh: 35.4, tripDistanceKm: 8.42,
                tripDurationSec: 856, altitudeMeters: 118, headingDegrees: 215, gpsAccuracyMeters: 4.2,
                hasGPSFix: true, longitudinalG: 0.36,
                telemetrySource: .gpsIMU, vehiclePowerWatts: nil, peakPowerWatts: 0,
                peakRegenWatts: 0, vehicleBatteryPercent: nil, vehicleRangeKm: nil,
                vehicleMainPowerOn: nil, bleConnected: false, batteryLevel: 0.88,
                speedHistory: [18, 26, 35, 42, 49, 55, 51, 52.4],
                timestamp: timestamp, isSimulated: false, dashboardConnected: true, maxScaleKmh: 80
            )
        case .navigation:
            let nav = NavigationHUDState(
                status: .navigating,
                travelMode: .electrobike,
                destinationName: "王府井步行街",
                maneuver: .left,
                nextTurnDistanceMeters: 120.0,
                nextRoadName: "阜荣街辅路",
                remainingDistanceMeters: 6400.0,
                remainingDurationSeconds: 1180.0,
                mapHeadingDeg: 311.0,
                upcomingPoints: [
                    NavigationMapPoint(x: 0.0, y: 0.0),
                    NavigationMapPoint(x: 0.0, y: -56.0),
                    NavigationMapPoint(x: -58.0, y: -56.0)
                ],
                passedPoints: [
                    NavigationMapPoint(x: 0.0, y: 52.0),
                    NavigationMapPoint(x: 0.0, y: 0.0)
                ],
                hasNextTurnPoint: true,
                nextTurnX: 0.0,
                nextTurnY: -56.0,
                simpleMode: false
            )
            return TelemetrySnapshot(
                speedKmh: 43.2, maxSpeedKmh: 62.4, avgSpeedKmh: 34.8, tripDistanceKm: 6.84,
                tripDurationSec: 720, altitudeMeters: 44, headingDegrees: 311, gpsAccuracyMeters: 3.4,
                hasGPSFix: true, longitudinalG: 0.24,
                telemetrySource: .vehicleBLE, vehiclePowerWatts: 1620, peakPowerWatts: 2940,
                peakRegenWatts: -640, vehicleBatteryPercent: 84, vehicleBatteryVoltage: 79.4,
                batterySourceKind: .vehicleBLE, batteryNominalVoltage: 72,
                vehicleRangeKm: 56.4, vehicleMainPowerOn: true, bleConnected: true, batteryLevel: 0.86,
                speedHistory: [18, 24, 30, 34, 39, 44, 41, 43.2],
                timestamp: timestamp, isSimulated: false, dashboardConnected: true, maxScaleKmh: 80,
                navigation: nav, tirePressure: .samplePreview,
                vehicleGear: .samplePreview
            )
        }
    }

    func makeSimulatedSnapshot(using simulator: DemoRideSimulator, dt: TimeInterval) -> TelemetrySnapshot {
        switch self {
        case .blePower:
            return simulator.advance(
                dt: dt,
                dashboardConnected: true,
                includeNavigation: false,
                includeTirePressure: true
            )
        case .gpsOnly:
            var snap = simulator.advance(
                dt: dt,
                dashboardConnected: true,
                includeNavigation: false,
                includeTirePressure: false
            )
            snap.telemetrySource = .gpsIMU
            snap.vehiclePowerWatts = nil
            snap.peakPowerWatts = 0
            snap.peakRegenWatts = 0
            snap.vehicleBatteryPercent = nil
            snap.vehicleBatteryVoltage = nil
            snap.batterySourceKind = .none
            snap.batteryNominalVoltage = nil
            snap.vehicleRangeKm = nil
            snap.vehicleMainPowerOn = nil
            snap.bleConnected = false
            return snap
        case .navigation:
            return simulator.advance(
                dt: dt,
                dashboardConnected: true,
                includeNavigation: true,
                includeTirePressure: true
            )
        }
    }
}

private enum GalleryPreviewScreen: String, CaseIterable, Identifiable, Hashable {
    case fiveInch = "5inch"
    case fourThreeInch = "4.3inch"
    case sevenInch = "7inch"
    case zeehoSixTwoInch = "zeeho_6.2inch"
    case zeehoAE3FiveInch = "zeeho_ae3"
    case zeehoClean = "clean_full"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .fiveInch: return "九号 5\""
        case .fourThreeInch: return "九号 4.3\""
        case .sevenInch: return "九号 7\""
        case .zeehoSixTwoInch: return "极核 6.2\""
        case .zeehoAE3FiveInch: return "极核 AE3"
        case .zeehoClean: return "极核预适配"
        }
    }

    var subtitleLabel: String {
        switch self {
        case .fiveInch: return "5 寸仪表"
        case .fourThreeInch: return "4.3 寸仪表"
        case .sevenInch: return "7 寸仪表"
        case .zeehoSixTwoInch: return "极核 6.2 寸"
        case .zeehoAE3FiveInch: return "极核 AE3 5 寸"
        case .zeehoClean: return "极核预适配"
        }
    }

    var profile: DashScreenProfile {
        switch self {
        case .fiveInch: return .fiveInch
        case .fourThreeInch: return .fourThreeInch
        case .sevenInch: return .sevenInch
        case .zeehoSixTwoInch: return .zeehoSixTwoInch
        case .zeehoAE3FiveInch: return .zeehoAE3FiveInch
        case .zeehoClean: return .cleanFullScreen
        }
    }

    static func from(model: NinebotDashboardModel) -> GalleryPreviewScreen {
        switch model {
        case .fiveInch: return .fiveInch
        case .fourThreeInch: return .fourThreeInch
        case .sevenInch: return .sevenInch
        case .zeehoSixTwoInch: return .zeehoSixTwoInch
        case .zeehoAE3FiveInch: return .zeehoAE3FiveInch
        }
    }
}

private struct GalleryThumbnailKey: Hashable {
    let theme: DashboardTheme
    let screen: GalleryPreviewScreen
    let scenario: GalleryPreviewScenario
}

/// Offscreen preview & thumbnail renderer completely isolated from the vehicle casting pipeline.
///
/// - `liveRenderer` drives the pinned stage (static snapshot or 20 FPS local `DemoRideSimulator`).
/// - `thumbnailRenderer` renders half-resolution static thumbnails on a serial background queue so
///   switching/animating the pinned preview never invalidates or blocks the 2-column thumbnail grid.
private final class ThemeGalleryPreviewEngine: ObservableObject {
    @Published var previewImage: CGImage?
    @Published var thumbnails: [GalleryThumbnailKey: CGImage] = [:]

    private let queue = DispatchQueue(label: "NinebotDash.themeGalleryPreview", qos: .userInitiated)
    private let liveRenderer = DashboardRenderer()
    private let thumbnailRenderer = DashboardRenderer(spriteCacheByteLimit: 12 * 1024 * 1024)
    private let simulator = DemoRideSimulator()
    private let colorSpace = CGColorSpaceCreateDeviceRGB()

    private var requestID: UInt64 = 0
    private var thumbGeneration: UInt64 = 0
    private var simTimer: DispatchSourceTimer?
    private var lastSimTick: TimeInterval = 0
    private var activeSimConfig: (theme: DashboardTheme, scenario: GalleryPreviewScenario, screen: GalleryPreviewScreen, keepout: Bool)?

    private static var referenceThumbnailDate: Date {
        Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: Date()) ?? Date()
    }

    deinit {
        simTimer?.cancel()
    }

    func updatePreview(
        theme: DashboardTheme,
        scenario: GalleryPreviewScenario,
        screen: GalleryPreviewScreen,
        keepoutGuides: Bool,
        simulateRide: Bool
    ) {
        requestID &+= 1
        let currentID = requestID
        let profile = screen.profile

        queue.async { [weak self] in
            guard let self else { return }
            self.activeSimConfig = (theme, scenario, screen, keepoutGuides)

            if simulateRide {
                self.ensureSimulationTimerOnQueue()
                let snap = scenario.makeSimulatedSnapshot(using: self.simulator, dt: 1.0 / 60.0)
                if let pb = self.liveRenderer.renderPixelBuffer(
                    snapshot: snap,
                    theme: theme,
                    screenProfile: profile,
                    drawKeepoutGuides: keepoutGuides
                ), let cg = self.liveRenderer.makeCGImage(from: pb) {
                    DispatchQueue.main.async {
                        guard self.requestID == currentID else { return }
                        self.previewImage = cg
                    }
                }
            } else {
                self.stopSimulationTimerOnQueue()
                let snap = scenario.makeStaticSnapshot()
                guard let pb = self.liveRenderer.renderPixelBuffer(
                    snapshot: snap,
                    theme: theme,
                    screenProfile: profile,
                    drawKeepoutGuides: keepoutGuides
                ), let cg = self.liveRenderer.makeCGImage(from: pb) else {
                    return
                }
                DispatchQueue.main.async {
                    guard self.requestID == currentID else { return }
                    self.previewImage = cg
                }
            }
        }
    }

    func pauseSimulation() {
        queue.async { [weak self] in
            self?.stopSimulationTimerOnQueue()
        }
    }

    func warmThumbnails(
        themes: [DashboardTheme],
        screen: GalleryPreviewScreen,
        scenario: GalleryPreviewScenario
    ) {
        thumbGeneration &+= 1
        let gen = thumbGeneration
        let existingKeys = Set(thumbnails.keys)
        let missing = themes.filter { !existingKeys.contains(GalleryThumbnailKey(theme: $0, screen: screen, scenario: scenario)) }
        guard !missing.isEmpty else { return }

        let profile = screen.profile
        let thumbW = max(180, Int((profile.width * 0.5).rounded()))
        let thumbH = max(100, Int((profile.height * 0.5).rounded()))
        let snap = scenario.makeStaticSnapshot(timestamp: Self.referenceThumbnailDate)

        queue.async { [weak self] in
            guard let self else { return }
            for theme in missing {
                if self.thumbGeneration != gen { return }
                let key = GalleryThumbnailKey(theme: theme, screen: screen, scenario: scenario)
                guard let pb = self.thumbnailRenderer.renderPixelBuffer(
                    snapshot: snap,
                    theme: theme,
                    screenProfile: profile,
                    drawKeepoutGuides: false
                ),
                      let fullCG = self.thumbnailRenderer.makeCGImage(from: pb),
                      let scaledCG = self.downscale(fullCG, width: thumbW, height: thumbH) else {
                    continue
                }
                DispatchQueue.main.async {
                    if self.thumbnails.count >= 60 {
                        self.thumbnails = self.thumbnails.filter { $0.key.screen == screen && $0.key.scenario == scenario }
                    }
                    self.thumbnails[key] = scaledCG
                }
            }
        }
    }

    private func downscale(_ image: CGImage, width: Int, height: Int) -> CGImage? {
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else { return image }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage() ?? image
    }

    private func ensureSimulationTimerOnQueue() {
        guard simTimer == nil else { return }
        lastSimTick = ProcessInfo.processInfo.systemUptime
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 0.05, repeating: 0.05, leeway: .milliseconds(8))
        timer.setEventHandler { [weak self] in
            guard let self, let cfg = self.activeSimConfig else { return }
            let now = ProcessInfo.processInfo.systemUptime
            let dt = min(max(now - self.lastSimTick, 0.016), 0.12)
            self.lastSimTick = now
            let snap = cfg.scenario.makeSimulatedSnapshot(using: self.simulator, dt: dt)
            guard let pb = self.liveRenderer.renderPixelBuffer(
                snapshot: snap,
                theme: cfg.theme,
                screenProfile: cfg.screen.profile,
                drawKeepoutGuides: cfg.keepout
            ), let cg = self.liveRenderer.makeCGImage(from: pb) else {
                return
            }
            DispatchQueue.main.async {
                self.previewImage = cg
            }
        }
        simTimer = timer
        timer.resume()
    }

    private func stopSimulationTimerOnQueue() {
        simTimer?.cancel()
        simTimer = nil
    }
}

/// Top-level Theme Gallery page (Issues #20 & #30).
///
/// - Pinned top preview stage with preview-local `模拟骑行` (20 FPS `DemoRideSimulator`, isolated from real casting).
/// - Two-layer filtering: source/favorites (`全部 / 收藏 / 官方 / 社区`) + visual style tags (`竞速 / 机械 / 科幻 / 极简 / 像素 / 导航`).
/// - 2-column rendered thumbnail grid showing theme artwork, name, active/preview badge, style & author.
/// - Wide windows (iPad, landscape) switch automatically to a side-by-side layout.
struct ThemeGalleryView: View {
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject var controller: DashboardController
    var isActiveTab: Bool = true

    @StateObject private var previewEngine = ThemeGalleryPreviewEngine()
    @State private var inspectedTheme: DashboardTheme
    @State private var selectedCategory: GalleryCategory = .all
    @State private var selectedStyleTag: ThemeStyleTag? = nil
    @State private var previewScenario: GalleryPreviewScenario = .blePower
    @State private var previewScreen: GalleryPreviewScreen
    @State private var isSimulatingRide: Bool = false
    @State private var showKeepoutGuides: Bool = false
    @State private var showDetailSheet: Bool = false
    @State private var isZoomed: Bool = false
    @Namespace private var categoryUnderlineNamespace

    init(controller: DashboardController, isActiveTab: Bool = true) {
        self.controller = controller
        self.isActiveTab = isActiveTab
        _inspectedTheme = State(initialValue: controller.selectedTheme)
        _previewScreen = State(initialValue: GalleryPreviewScreen.from(model: controller.dashboardModel))
    }

    private func baseThemes(for category: GalleryCategory) -> [DashboardTheme] {
        switch category {
        case .all: return DashboardTheme.allCases
        case .favorites: return ThemeFavorites.ordered(controller.favoriteThemes)
        case .official: return DashboardTheme.officialThemes
        case .community: return DashboardTheme.communityThemes
        }
    }

    private var filteredThemes: [DashboardTheme] {
        let base = baseThemes(for: selectedCategory)
        guard let tag = selectedStyleTag else { return base }
        return base.filter { $0.styleTags.contains(tag) }
    }

    private var inspectedIndex: Int? {
        filteredThemes.firstIndex(of: inspectedTheme)
    }

    private var positionLabel: String {
        guard let idx = inspectedIndex else { return "" }
        return "\(idx + 1) / \(filteredThemes.count)"
    }

    private var canStep: Bool { filteredThemes.count > 1 }

    private var previewAspectRatio: CGFloat {
        let p = previewScreen.profile
        return CGFloat(p.width / max(1.0, p.height))
    }

    private var isInspectedCompatibleWithPreviewScreen: Bool {
        previewScreen.profile.isCoveredBy(inspectedTheme.compatibility)
    }

    private var shouldRunSimulation: Bool {
        isSimulatingRide && isActiveTab && scenePhase == .active
    }

    private func stepTheme(_ delta: Int) {
        let list = filteredThemes
        guard !list.isEmpty else { return }
        let base = inspectedIndex ?? 0
        let count = list.count
        let next = ((base + delta) % count + count) % count
        withAnimation(.easeInOut(duration: 0.16)) {
            inspectedTheme = list[next]
        }
    }

    /// Stars / un-stars a theme. When un-starring the inspected theme inside the「收藏」tab,
    /// move the inspection to its neighbour so the preview never points at a vanished card.
    private func toggleFavorite(_ theme: DashboardTheme) {
        let before = filteredThemes
        withAnimation(.easeInOut(duration: 0.16)) {
            controller.toggleFavorite(theme)
            guard selectedCategory == .favorites,
                  theme == inspectedTheme,
                  !controller.favoriteThemes.contains(theme),
                  let idx = before.firstIndex(of: theme) else { return }
            let after = filteredThemes
            if !after.isEmpty {
                inspectedTheme = after[min(idx, after.count - 1)]
            }
        }
    }

    var body: some View {
        GeometryReader { geo in
            let isWide = geo.size.width >= 600 && geo.size.width > geo.size.height
            Group {
                if isWide {
                    HStack(alignment: .top, spacing: 16) {
                        ScrollView {
                            previewStage(maxPreviewHeight: geo.size.height * 0.56)
                                .padding(.bottom, 8)
                        }
                        .scrollIndicators(.hidden)
                        .frame(maxWidth: .infinity)

                        VStack(spacing: 8) {
                            filterSection(horizontalPadding: 0)
                            themeGrid(horizontalPadding: 0)
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .padding(.horizontal, 16)
                } else {
                    VStack(spacing: 8) {
                        previewStage(maxPreviewHeight: geo.size.height * 0.27)
                            .padding(.horizontal, 16)
                        filterSection(horizontalPadding: 16)
                        themeGrid(horizontalPadding: 16)
                    }
                }
            }
            .padding(.top, 4)
        }
        .background(DS.bg.ignoresSafeArea())
        .safeAreaInset(edge: .bottom, spacing: 0) {
            bottomApplyBar
        }
        .onAppear {
            refreshPreviewAndThumbnails()
        }
        .onChange(of: isActiveTab) { active in
            if active {
                refreshPreviewAndThumbnails()
            } else {
                previewEngine.pauseSimulation()
            }
        }
        .onChange(of: scenePhase) { _ in
            syncPreviewState()
        }
        .onChange(of: controller.dashboardModel) { model in
            previewScreen = GalleryPreviewScreen.from(model: model)
        }
        .onChange(of: controller.selectedTheme) { activeTheme in
            if !isActiveTab {
                inspectedTheme = activeTheme
            }
        }
        .onChange(of: inspectedTheme) { _ in syncPreviewState() }
        .onChange(of: isSimulatingRide) { _ in syncPreviewState() }
        .onChange(of: previewScenario) { _ in refreshPreviewAndThumbnails() }
        .onChange(of: previewScreen) { _ in refreshPreviewAndThumbnails() }
        .onChange(of: showKeepoutGuides) { _ in syncPreviewState() }
        .sheet(isPresented: $showDetailSheet) {
            ThemeDetailSheet(
                theme: inspectedTheme,
                currentModel: controller.dashboardModel,
                isFavorite: controller.favoriteThemes.contains(inspectedTheme),
                onToggleFavorite: { toggleFavorite(inspectedTheme) }
            )
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .overlay {
            if isZoomed {
                zoomOverlay
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.18), value: isZoomed)
    }

    private func syncPreviewState() {
        guard isActiveTab else {
            previewEngine.pauseSimulation()
            return
        }
        previewEngine.updatePreview(
            theme: inspectedTheme,
            scenario: previewScenario,
            screen: previewScreen,
            keepoutGuides: showKeepoutGuides,
            simulateRide: shouldRunSimulation
        )
    }

    private func refreshPreviewAndThumbnails() {
        syncPreviewState()
        guard isActiveTab else { return }
        previewEngine.warmThumbnails(
            themes: DashboardTheme.allCases,
            screen: previewScreen,
            scenario: previewScenario
        )
    }

    private var themeSwipeGesture: some Gesture {
        DragGesture(minimumDistance: 20)
            .onEnded { value in
                let dx = value.translation.width
                let dy = value.translation.height
                guard canStep, abs(dx) > abs(dy), abs(dx) > 48 else { return }
                stepTheme(dx < 0 ? 1 : -1)
            }
    }

    // MARK: - Pinned Preview Stage

    private func previewStage(maxPreviewHeight: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            previewCanvas
                .frame(maxWidth: max(140, maxPreviewHeight * previewAspectRatio))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity)

            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text(inspectedTheme.displayName)
                            .font(.headline.weight(.bold))
                            .foregroundStyle(DS.textPrimary)
                            .lineLimit(1)
                        if inspectedTheme == controller.selectedTheme {
                            GalleryBadge(text: "使用中", color: DS.green)
                        }
                        GalleryFavoriteButton(
                            isFavorite: controller.favoriteThemes.contains(inspectedTheme),
                            themeName: inspectedTheme.displayName,
                            size: 28
                        ) {
                            toggleFavorite(inspectedTheme)
                        }
                        Button {
                            showDetailSheet = true
                        } label: {
                            Image(systemName: "info.circle")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(DS.textSecondary)
                                .frame(width: 26, height: 26)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("查看主题简介与适配详情")
                    }

                    Button {
                        showDetailSheet = true
                    } label: {
                        HStack(spacing: 4) {
                            Text("\(previewScreen.subtitleLabel) · \(inspectedTheme.tier.shortBadge) · \(inspectedTheme.author)")
                                .font(.caption)
                                .foregroundStyle(DS.textSecondary)
                                .lineLimit(1)
                            if inspectedTheme.authorURL != nil {
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 9, weight: .bold))
                                    .foregroundStyle(DS.textTertiary)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }

                Spacer(minLength: 4)

                HStack(spacing: 6) {
                    Text("模拟骑行")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(isSimulatingRide ? DS.accentText : DS.textSecondary)
                        .lineLimit(1)
                    Toggle("", isOn: $isSimulatingRide)
                        .labelsHidden()
                        .tint(DS.accent)
                }
            }

            HStack(spacing: 8) {
                GallerySegmentedBar(
                    options: GalleryPreviewScenario.allCases.map { ($0, $0.title) },
                    selected: previewScenario,
                    onSelect: { previewScenario = $0 }
                )
                screenPickerMenu
            }
        }
        .padding(10)
        .background(DS.surface)
        .clipShape(RoundedRectangle(cornerRadius: DS.cardRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: DS.cardRadius, style: .continuous)
                .stroke(DS.border, lineWidth: 1)
        )
    }

    private var previewCanvas: some View {
        ZStack {
            RoundedRectangle(cornerRadius: DS.innerRadius, style: .continuous)
                .fill(Color.black)
            if let cg = previewEngine.previewImage {
                Image(decorative: cg, scale: 1.0)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: DS.innerRadius, style: .continuous))
            } else {
                ProgressView().tint(DS.accent)
            }
        }
        .aspectRatio(previewAspectRatio, contentMode: .fit)
        .contentShape(Rectangle())
        .onTapGesture { isZoomed = true }
        .gesture(themeSwipeGesture)
        .overlay(alignment: .topLeading) {
            if !isInspectedCompatibleWithPreviewScreen {
                let previewBrand = previewScreen.profile.brand
                let label: String = {
                    if let b = previewBrand, !inspectedTheme.compatibility.supports(brand: b) {
                        return "不支持\(b.displayName)"
                    }
                    return "未声明适配此屏"
                }()
                GalleryOverlayChip(text: label, dotColor: DS.amber)
                    .padding(8)
            }
        }
        .overlay(alignment: .topTrailing) {
            Button {
                showKeepoutGuides.toggle()
            } label: {
                GalleryOverlayChip(
                    text: showKeepoutGuides ? "避让框：开" : "避让框",
                    dotColor: showKeepoutGuides ? DS.red : DS.textTertiary
                )
            }
            .buttonStyle(.plain)
            .padding(8)
        }
        .overlay(alignment: .bottomTrailing) {
            Image(systemName: "arrow.up.left.and.arrow.down.right")
                .font(.caption2.weight(.bold))
                .foregroundStyle(Color.white.opacity(0.85))
                .padding(6)
                .background(Color.black.opacity(0.55))
                .clipShape(Circle())
                .padding(8)
                .allowsHitTesting(false)
        }
        .overlay(alignment: .leading) {
            if canStep {
                GalleryStepButton(systemName: "chevron.left", label: "上一个主题") { stepTheme(-1) }
                    .padding(.leading, 6)
            }
        }
        .overlay(alignment: .trailing) {
            if canStep {
                GalleryStepButton(systemName: "chevron.right", label: "下一个主题") { stepTheme(1) }
                    .padding(.trailing, 6)
            }
        }
        .environment(\.colorScheme, .dark)
    }

    private var screenPickerMenu: some View {
        Menu {
            ForEach(GalleryPreviewScreen.allCases) { screen in
                let covered = screen.profile.isCoveredBy(inspectedTheme.compatibility)
                let title = covered ? screen.title : "\(screen.title)（未声明适配）"
                Button {
                    previewScreen = screen
                } label: {
                    if screen == previewScreen {
                        Label(title, systemImage: "checkmark")
                    } else {
                        Text(title)
                    }
                }
            }
        } label: {
            HStack(spacing: 5) {
                Circle()
                    .fill(isInspectedCompatibleWithPreviewScreen ? DS.green : DS.amber)
                    .frame(width: 6, height: 6)
                Text(previewScreen.title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(DS.textPrimary)
                    .lineLimit(1)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(DS.textSecondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(DS.bg)
            .clipShape(RoundedRectangle(cornerRadius: DS.smallRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: DS.smallRadius, style: .continuous)
                    .stroke(DS.border, lineWidth: 1)
            )
        }
        .accessibilityLabel("切换预览屏幕")
    }

    // MARK: - Two-Layer Filter Bar

    private func filterSection(horizontalPadding: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 18) {
                ForEach(GalleryCategory.allCases) { cat in
                    let isSel = cat == selectedCategory
                    Button {
                        selectCategory(cat)
                    } label: {
                        VStack(spacing: 4) {
                            HStack(spacing: 3) {
                                if cat == .favorites {
                                    Image(systemName: isSel || !controller.favoriteThemes.isEmpty ? "star.fill" : "star")
                                        .font(.caption2)
                                        .foregroundStyle(isSel ? DS.accentText : (!controller.favoriteThemes.isEmpty ? DS.amber : DS.textTertiary))
                                }
                                Text(cat.title)
                                    .font(.subheadline.weight(isSel ? .bold : .medium))
                                    .foregroundStyle(isSel ? DS.accentText : DS.textSecondary)
                            }
                            ZStack {
                                Capsule()
                                    .fill(Color.clear)
                                    .frame(height: 2.5)
                                if isSel {
                                    Capsule()
                                        .fill(DS.accent)
                                        .frame(height: 2.5)
                                        .matchedGeometryEffect(id: "galleryCategoryUnderline", in: categoryUnderlineNamespace)
                                }
                            }
                        }
                        .fixedSize(horizontal: true, vertical: false)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }

                Spacer(minLength: 4)

                Text("\(filteredThemes.count) 款")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(DS.textTertiary)
            }
            .padding(.horizontal, horizontalPadding + 2)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 7) {
                    GalleryStyleChip(
                        title: "全部风格",
                        isSelected: selectedStyleTag == nil
                    ) {
                        selectStyleTag(nil)
                    }
                    ForEach(ThemeStyleTag.allCases) { tag in
                        GalleryStyleChip(
                            title: tag.displayName,
                            isSelected: selectedStyleTag == tag
                        ) {
                            selectStyleTag(selectedStyleTag == tag ? nil : tag)
                        }
                    }
                }
                .padding(.horizontal, horizontalPadding)
                .padding(.vertical, 1)
            }
        }
    }

    private func selectCategory(_ cat: GalleryCategory) {
        withAnimation(.easeInOut(duration: 0.16)) {
            selectedCategory = cat
            alignInspectionWithFilteredList()
        }
    }

    private func selectStyleTag(_ tag: ThemeStyleTag?) {
        withAnimation(.easeInOut(duration: 0.16)) {
            selectedStyleTag = tag
            alignInspectionWithFilteredList()
        }
    }

    private func alignInspectionWithFilteredList() {
        let list = filteredThemes
        if let first = list.first, !list.contains(inspectedTheme) {
            inspectedTheme = first
        }
    }

    // MARK: - 2-Column Thumbnail Grid

    private func themeGrid(horizontalPadding: CGFloat) -> some View {
        let columns = [
            GridItem(.flexible(), spacing: 10),
            GridItem(.flexible(), spacing: 10)
        ]
        return ScrollViewReader { proxy in
            ScrollView {
                if filteredThemes.isEmpty {
                    VStack(spacing: 8) {
                        if selectedCategory == .favorites && controller.favoriteThemes.isEmpty {
                            favoritesEmptyStateCard
                        } else if selectedStyleTag != nil {
                            filteredEmptyStateCard
                        } else {
                            communityEmptyStateCard
                        }
                    }
                    .padding(.horizontal, horizontalPadding)
                    .padding(.bottom, 12)
                } else {
                    LazyVGrid(columns: columns, spacing: 10) {
                        ForEach(filteredThemes) { theme in
                            let thumbKey = GalleryThumbnailKey(theme: theme, screen: previewScreen, scenario: previewScenario)
                            GalleryThemeGridCard(
                                theme: theme,
                                thumbnail: previewEngine.thumbnails[thumbKey],
                                aspectRatio: previewAspectRatio,
                                isInspected: theme == inspectedTheme,
                                isActive: theme == controller.selectedTheme,
                                isFavorite: controller.favoriteThemes.contains(theme),
                                isCompatible: theme.compatibility.supports(model: controller.dashboardModel),
                                onTap: {
                                    withAnimation(.easeInOut(duration: 0.16)) {
                                        inspectedTheme = theme
                                    }
                                },
                                onToggleFavorite: { toggleFavorite(theme) }
                            )
                            .id(theme)
                        }
                    }
                    .padding(.horizontal, horizontalPadding)
                    .padding(.top, 2)
                    .padding(.bottom, 12)
                }
            }
            .scrollIndicators(.hidden)
            .onAppear {
                if (inspectedIndex ?? 0) >= 2 {
                    proxy.scrollTo(inspectedTheme, anchor: .top)
                }
            }
            .onChange(of: inspectedTheme) { theme in
                DispatchQueue.main.async {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        proxy.scrollTo(theme)
                    }
                }
            }
        }
    }

    private var favoritesEmptyStateCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: "star.circle")
                    .font(.title2)
                    .foregroundStyle(DS.amber)
                Text("还没有收藏的主题")
                    .font(.headline)
                    .foregroundStyle(DS.textPrimary)
            }
            Text("点击任意主题卡片右上角的 ☆ 即可收藏。收藏的主题会集中显示在这里，并在「仪表」首页显示快捷切换条。")
                .font(.footnote)
                .foregroundStyle(DS.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DS.surface)
        .clipShape(RoundedRectangle(cornerRadius: DS.cardRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: DS.cardRadius, style: .continuous)
                .stroke(DS.amber.opacity(0.35), lineWidth: 1)
        )
    }

    private var filteredEmptyStateCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("该分类下暂无「\(selectedStyleTag?.displayName ?? "")」风格主题")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(DS.textPrimary)
            Button {
                withAnimation(.easeInOut(duration: 0.16)) {
                    selectedStyleTag = nil
                    alignInspectionWithFilteredList()
                }
            } label: {
                Text("查看全部风格")
                    .font(.footnote.weight(.semibold))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(DS.accent.opacity(0.16))
                    .foregroundStyle(DS.accentText)
                    .clipShape(Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DS.surface)
        .clipShape(RoundedRectangle(cornerRadius: DS.cardRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: DS.cardRadius, style: .continuous)
                .stroke(DS.border, lineWidth: 1)
        )
    }

    private var communityEmptyStateCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "sparkles.rectangle.stack")
                    .font(.title2)
                    .foregroundStyle(DS.purple)
                VStack(alignment: .leading, spacing: 2) {
                    Text("欢迎共创社区主题")
                        .font(.headline)
                        .foregroundStyle(DS.textPrimary)
                    Text("基于单文件矢量引擎，提交 1 个 Swift 文件即可同步双端")
                        .font(.footnote)
                        .foregroundStyle(DS.textSecondary)
                }
            }
            if let repoURL = URL(string: "https://github.com/zyfzsi/NinebotDash") {
                Button {
                    openURL(repoURL)
                } label: {
                    Label("前往 GitHub 了解投稿规范", systemImage: "arrow.up.right.square")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 40)
                        .background(DS.purple.opacity(0.18))
                        .foregroundStyle(DS.purple)
                        .clipShape(RoundedRectangle(cornerRadius: DS.smallRadius, style: .continuous))
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DS.surface)
        .clipShape(RoundedRectangle(cornerRadius: DS.cardRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: DS.cardRadius, style: .continuous)
                .stroke(DS.purple.opacity(0.35), lineWidth: 1)
        )
    }

    // MARK: - Full-size preview

    private var zoomOverlay: some View {
        ZStack {
            Color.black.opacity(0.95)
                .ignoresSafeArea()
            if let cg = previewEngine.previewImage {
                Image(decorative: cg, scale: 1.0)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 48)
            }
            VStack {
                HStack(spacing: 8) {
                    Text(inspectedTheme.displayName)
                        .font(.headline.weight(.bold))
                        .foregroundStyle(.white)
                    Text(positionLabel)
                        .font(.caption.monospaced())
                        .foregroundStyle(Color.white.opacity(0.6))
                }
                Spacer()
                Text(canStep ? "左右滑动切换主题，轻点任意处返回" : "轻点任意处返回")
                    .font(.caption)
                    .foregroundStyle(Color.white.opacity(0.55))
            }
            .padding(.vertical, 12)
            .allowsHitTesting(false)
            if canStep {
                HStack {
                    GalleryStepButton(systemName: "chevron.left", label: "上一个主题") { stepTheme(-1) }
                    Spacer()
                    GalleryStepButton(systemName: "chevron.right", label: "下一个主题") { stepTheme(1) }
                }
                .padding(.horizontal, 12)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { isZoomed = false }
        .gesture(themeSwipeGesture)
    }

    // MARK: - Bottom CTA

    private var bottomApplyBar: some View {
        let isAlreadyActive = inspectedTheme == controller.selectedTheme
        let isBlockedByBrand = inspectedTheme.capabilities.requiresNinebotBLE
            && !inspectedTheme.compatibility.supports(brand: controller.dashboardModel.brand)
        let isDisabled = isAlreadyActive || isBlockedByBrand
        return Button {
            guard !isDisabled else { return }
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            withAnimation(.easeInOut(duration: 0.16)) {
                controller.selectedTheme = inspectedTheme
            }
        } label: {
            HStack(spacing: 8) {
                if isBlockedByBrand {
                    Image(systemName: "nosign")
                        .font(.body.weight(.bold))
                } else if isAlreadyActive {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.body.weight(.bold))
                }
                Text(
                    isBlockedByBrand
                        ? "仅支持九号蓝牙车型，不支持\(controller.dashboardModel.brand.displayName)"
                        : (isAlreadyActive ? "当前已使用「\(inspectedTheme.displayName)」" : "应用「\(inspectedTheme.displayName)」")
                )
                    .font(.headline)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, minHeight: 54)
            .background(isDisabled ? DS.surfaceHigh : DS.accent)
            .foregroundStyle(isBlockedByBrand ? DS.amber : (isAlreadyActive ? DS.textSecondary : DS.onAccent))
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(isBlockedByBrand ? DS.amber.opacity(0.4) : (isAlreadyActive ? DS.border : Color.clear), lineWidth: 1)
            )
            .shadow(color: isDisabled ? .clear : DS.accent.opacity(0.24), radius: 14, y: 5)
        }
        .disabled(isDisabled)
        .buttonStyle(.plain)
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 8)
        .background(
            LinearGradient(
                stops: [
                    .init(color: DS.bg.opacity(0), location: 0),
                    .init(color: DS.bg, location: 0.3),
                    .init(color: DS.bg, location: 1)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea(edges: .bottom)
        )
    }
}

// MARK: - Gallery Subviews

private struct GalleryThemeGridCard: View {
    let theme: DashboardTheme
    let thumbnail: CGImage?
    let aspectRatio: CGFloat
    let isInspected: Bool
    let isActive: Bool
    let isFavorite: Bool
    let isCompatible: Bool
    let onTap: () -> Void
    let onToggleFavorite: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack(alignment: .topTrailing) {
                Button(action: onTap) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color.black)
                        if let thumbnail {
                            Image(decorative: thumbnail, scale: 1.0)
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        } else {
                            ProgressView()
                                .controlSize(.small)
                                .tint(DS.accent)
                        }
                    }
                    .aspectRatio(aspectRatio, contentMode: .fit)
                }
                .buttonStyle(.plain)

                Button(action: onToggleFavorite) {
                    Image(systemName: isFavorite ? "star.fill" : "star")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(isFavorite ? Color(red: 0.98, green: 0.75, blue: 0.14) : Color.white.opacity(0.82))
                        .frame(width: 24, height: 24)
                        .background(Color.black.opacity(0.55))
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
                .padding(5)
                .accessibilityLabel(isFavorite ? "取消收藏「\(theme.displayName)」" : "收藏「\(theme.displayName)」")
            }
            .padding(6)

            Button(action: onTap) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 4) {
                        Text(theme.displayName)
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(isInspected ? DS.accentText : DS.textPrimary)
                            .lineLimit(1)
                        Spacer(minLength: 2)
                        if isActive {
                            Text("使用中")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(DS.green)
                        } else if isInspected {
                            Text("预览中")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(DS.accentText)
                        } else if !isCompatible {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.caption2)
                                .foregroundStyle(DS.amber)
                        }
                    }

                    Text("\(theme.primaryStyleLabel) · \(theme.author)")
                        .font(.caption)
                        .foregroundStyle(DS.textSecondary)
                        .lineLimit(1)
                }
                .padding(.horizontal, 10)
                .padding(.top, 2)
                .padding(.bottom, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .background(isInspected ? DS.accent.opacity(0.08) : DS.surface)
        .clipShape(RoundedRectangle(cornerRadius: DS.innerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: DS.innerRadius, style: .continuous)
                .stroke(isInspected ? DS.accent : DS.border, lineWidth: isInspected ? 1.8 : 1)
        )
    }
}

private struct GalleryStyleChip: View {
    @Environment(\.colorScheme) private var scheme
    let title: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(isSelected ? .semibold : .medium))
                .foregroundStyle(isSelected ? DS.accentText : DS.textSecondary)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(
                    isSelected
                        ? DS.accent.opacity(scheme == .light ? 0.14 : 0.18)
                        : DS.surfaceHigh
                )
                .clipShape(Capsule())
                .overlay(
                    Capsule()
                        .stroke(isSelected ? DS.accent.opacity(0.45) : Color.clear, lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
    }
}

private struct ThemeDetailSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    let theme: DashboardTheme
    let currentModel: NinebotDashboardModel
    let isFavorite: Bool
    let onToggleFavorite: () -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 8) {
                        Text(theme.displayName)
                            .font(.title3.weight(.bold))
                            .foregroundStyle(DS.textPrimary)
                        GalleryBadge(
                            text: theme.tier.displayName,
                            color: theme.isCommunity ? DS.purple : DS.accentText
                        )
                        Spacer()
                        GalleryFavoriteButton(
                            isFavorite: isFavorite,
                            themeName: theme.displayName,
                            action: onToggleFavorite
                        )
                    }

                    Text(theme.themeDescription)
                        .font(.subheadline)
                        .foregroundStyle(DS.textPrimary.opacity(0.92))
                        .lineSpacing(4)
                        .fixedSize(horizontal: false, vertical: true)

                    HStack(spacing: 10) {
                        Label("作者：\(theme.author)", systemImage: "person.crop.circle")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(DS.textSecondary)
                        if let urlStr = theme.authorURL,
                           urlStr.hasPrefix("https://github.com/"),
                           let url = URL(string: urlStr) {
                            Button {
                                openURL(url)
                            } label: {
                                HStack(spacing: 4) {
                                    Text("GitHub 主页")
                                    Image(systemName: "arrow.up.right")
                                        .font(.caption2.weight(.bold))
                                }
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(DS.accentText)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(DS.accent.opacity(0.14))
                                .clipShape(Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                        Spacer()
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        detailTagRow("视觉风格", tags: styleDetailTags)
                        detailTagRow("适配品牌", tags: brandDetailTags)
                        detailTagRow("适配尺寸", tags: screenDetailTags)
                        detailTagRow("渲染特性", tags: capabilityDetailTags)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(DS.surface)
                    .clipShape(RoundedRectangle(cornerRadius: DS.innerRadius, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: DS.innerRadius, style: .continuous)
                            .stroke(DS.border, lineWidth: 1)
                    )

                    if !theme.compatibility.supports(model: currentModel) {
                        let mismatchText: String = !theme.compatibility.supports(brand: currentModel.brand)
                            ? "当前设置为「\(currentModel.displayName)」，该主题仅支持\(theme.compatibility.compactBrandsSummary)，不支持\(currentModel.brand.displayName)。"
                            : "你当前设置为「\(currentModel.displayName)」，该主题未声明适配此尺寸，切换后将使用兜底缩放。"
                        HStack(spacing: 6) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(DS.amber)
                                .font(.caption)
                            Text(mismatchText)
                                .font(.caption)
                                .foregroundStyle(DS.amber)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    } else if theme.capabilities.requiresNinebotBLE {
                        HStack(spacing: 6) {
                            Image(systemName: "dot.radiowaves.left.and.right")
                                .foregroundStyle(DS.accentText)
                                .font(.caption)
                            Text("此主题需配对九号原厂蓝牙凭证以读取实时档位，换挡瞬间触发居中巨字与全屏冲击波变色特效（未配对时可在模拟骑行预览）。")
                                .font(.caption)
                                .foregroundStyle(DS.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(16)
            }
            .background(DS.bg.ignoresSafeArea())
            .navigationTitle("主题详情")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") { dismiss() }
                        .fontWeight(.semibold)
                }
            }
        }
        .tint(DS.accent)
    }

    private func detailTagRow(_ title: String, tags: [(String, Color)]) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(DS.textTertiary)
                .frame(width: 56, alignment: .leading)
                .padding(.top, 2)
            GalleryWrapTags(tags: tags)
        }
    }

    private var styleDetailTags: [(String, Color)] {
        if theme.styleTags.isEmpty {
            return [(theme.shortTag, DS.accentText)]
        }
        return theme.styleTags.map { ($0.displayName, DS.accentText) }
    }

    private var brandDetailTags: [(String, Color)] {
        var tags: [(String, Color)] = theme.compatibility.brands.map { brand in
            (brand.badgeLabel, brand.isCastingSupported ? DS.green : DS.blue)
        }
        if theme.compatibility.supportsAllBrands {
            tags.append(("全品牌自适应", DS.accentText))
        }
        return tags
    }

    private var screenDetailTags: [(String, Color)] {
        var tags: [(String, Color)] = theme.compatibility.screens.map { sz in
            let isCurrent = sz == currentModel.screenSize
            return (sz.displayName, isCurrent ? DS.accentText : DS.textSecondary)
        }
        if theme.compatibility.supportsAllScreens {
            tags.append(("全尺寸响应式", DS.green))
        }
        return tags
    }

    private var capabilityDetailTags: [(String, Color)] {
        var tags: [(String, Color)] = []
        if theme.capabilities.supportsNavigation {
            tags.append(("高德导航热插拔", DS.accentText))
        }
        if theme.isLightAppearance {
            tags.append(("强光浅色底", DS.amber))
        } else {
            tags.append(("深色座舱", DS.textSecondary))
        }
        if theme.isContinuousDynamic {
            tags.append(("常驻动效", DS.purple))
        }
        if theme.capabilities.hasCustomNitroEffect {
            tags.append(("专属氮气特效", DS.purple))
        }
        if theme.capabilities.requiresNinebotBLE {
            tags.append(("需九号蓝牙凭证", DS.amber))
        }
        return tags
    }
}

private struct GalleryFavoriteButton: View {
    let isFavorite: Bool
    let themeName: String
    var size: CGFloat = 34
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: isFavorite ? "star.fill" : "star")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(isFavorite ? DS.amber : DS.textTertiary)
                .frame(width: size, height: size)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isFavorite ? "取消收藏「\(themeName)」" : "收藏「\(themeName)」")
    }
}

private struct GalleryStepButton: View {
    let systemName: String
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.subheadline.weight(.bold))
                .foregroundStyle(Color.white.opacity(0.92))
                .frame(width: 34, height: 34)
                .background(Color.black.opacity(0.5))
                .clipShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

private struct GalleryBadge: View {
    @Environment(\.colorScheme) private var scheme
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 7)
            .padding(.vertical, 2.5)
            .background(color.opacity(scheme == .light ? 0.08 : 0.16))
            .clipShape(Capsule())
    }
}

private struct GalleryOverlayChip: View {
    let text: String
    let dotColor: Color

    var body: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(dotColor)
                .frame(width: 6, height: 6)
            Text(text)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(Color.white.opacity(0.92))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Color.black.opacity(0.62))
        .clipShape(Capsule())
    }
}

private struct GallerySegmentedBar<Value: Hashable>: View {
    let options: [(Value, String)]
    let selected: Value
    let onSelect: (Value) -> Void

    var body: some View {
        HStack(spacing: 4) {
            ForEach(Array(options.enumerated()), id: \.offset) { _, pair in
                let isSel = pair.0 == selected
                Button {
                    onSelect(pair.0)
                } label: {
                    Text(pair.1)
                        .font(.caption.weight(isSel ? .semibold : .medium))
                        .foregroundStyle(isSel ? DS.accentText : DS.textSecondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .padding(.horizontal, 4)
                        .background(isSel ? DS.surfaceHigh : Color.clear)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .stroke(isSel ? DS.accent.opacity(0.45) : Color.clear, lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(DS.bg)
        .clipShape(RoundedRectangle(cornerRadius: DS.smallRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: DS.smallRadius, style: .continuous)
                .stroke(DS.border, lineWidth: 1)
        )
    }
}

private struct GalleryWrapTags: View {
    let tags: [(String, Color)]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(Array(tags.enumerated()), id: \.offset) { _, item in
                    GalleryBadge(text: item.0, color: item.1)
                }
            }
        }
    }
}
#endif
