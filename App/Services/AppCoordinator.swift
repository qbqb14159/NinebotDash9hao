import CoreGraphics
import Foundation
import NavHUDCore
import SwiftUI
import UIKit

/// 隔离的高频遥测数值存储（4Hz 节流 + Equatable 去重），仅由局部数据卡片观察，
/// 彻底避免触发首页 ScrollView、设置页 Form 与列表页的 SwiftUI 全量重绘。
@MainActor
final class LiveMetricsStore: ObservableObject {
    struct Metrics: Equatable {
        var powerWatts: Int? = nil
        var peakPowerWatts: Int = 0
        var peakRegenWatts: Int = 0
        var longitudinalG: Double = 0
        var socPercent: Int? = nil
        var voltageVolts: Double? = nil
        var tripDistanceKm: Double = 0
        var maxSpeedKmh: Double = 0
        var bmsHasAlarm: Bool = false
        var activeBMSReading: YYBMSReading? = nil
        var navTurnSummary: String = ""
        var navRemainingSummary: String = ""
        var navETASummary: String = ""
        var speedKmh: Double = 0
        var sourceBadge: TelemetrySourceBadge = .gpsOnly
    }

    @Published private(set) var metrics = Metrics()

    func updateIfChanged(_ next: Metrics) {
        if metrics != next {
            metrics = next
        }
    }
}

/// 全局状态协调器（ProMotion 120Hz 零卡顿架构）：
/// - 核心设置与导航交互状态保留在 `AppCoordinator`（低频变化，滚动时零 `objectWillChange`）
/// - 15Hz HUD 预览渲染完全移至后台串行队列 `previewRenderQueue` + 在途丢帧背压保护 + `CALayer` 直出
/// - 非首页且非全屏时自动暂停预览渲染，零后台浪费
/// - 首页与详情页数字卡片通过独立 `LiveMetricsStore` 按 4Hz 节流刷新
@MainActor
final class AppCoordinator: ObservableObject {
    // MARK: - Low-Frequency Published State (Never mutates at 15Hz!)
    @Published var settings: AppSettings {
        didSet {
            if isNormalizingSettings { return }
            if oldValue.screenSize != settings.screenSize {
                isNormalizingSettings = true
                settings.targetIP = settings.screenSize.defaultTargetIP
                settings.targetFPS = settings.screenSize.recommendedFPS
                isNormalizingSettings = false
            } else if settings.targetFPS != settings.effectiveFPS {
                isNormalizingSettings = true
                settings.targetFPS = settings.effectiveFPS
                isNormalizingSettings = false
            }
            saveSettings()
            if oldValue.appColorScheme != settings.appColorScheme {
                applyWindowAppearance(settings.appColorScheme)
            }
            if oldValue.mockModeEnabled != settings.mockModeEnabled {
                handleMockModeToggle()
            }
            if oldValue.gpsLagPreset != settings.gpsLagPreset || oldValue.bumpFilterLevel != settings.bumpFilterLevel {
                telemetryManager.updateFusionConfig(
                    lagPreset: settings.gpsLagPreset,
                    bumpFilter: settings.bumpFilterLevel
                )
            }
            if oldValue.bmsCurrentPolarity != settings.bmsCurrentPolarity {
                bmsManager.setCurrentPolarity(settings.bmsCurrentPolarity)
                appendLog("彦阳电流方向模式已切换：\(settings.bmsCurrentPolarity.title)")
            }
            if oldValue.ninebotTirePressureEnabled != settings.ninebotTirePressureEnabled {
                vehicleBLEManager.tirePressureEnabled = settings.ninebotTirePressureEnabled
                appendLog("九号原厂胎压/胎温读取已\(settings.ninebotTirePressureEnabled ? "开启" : "关闭")")
            }
            if oldValue.mockRainPreviewEnabled != settings.mockRainPreviewEnabled && settings.mockRainPreviewEnabled {
                mockRainPreviewSinceUptime = ProcessInfo.processInfo.systemUptime
            }
            if oldValue.weatherAlertEnabled != settings.weatherAlertEnabled {
                if !settings.weatherAlertEnabled {
                    weatherState = WeatherHUDState()
                } else if let coord = telemetryManager.currentSnapshot().lastCoordinateWGS84 {
                    maybeRefreshWeather(wgs84: coord, uptime: ProcessInfo.processInfo.systemUptime, force: true)
                }
            }
            let oldLight = oldValue.hudAppearanceMode == .light || oldValue.themeStyle.prefersLightMap
            let newLight = settings.hudAppearanceMode == .light || settings.themeStyle.prefersLightMap
            if (oldLight != newLight || (oldValue.themeStyle != settings.themeStyle && settings.themeStyle == .pureMap)),
               let coord = telemetryManager.currentSnapshot().lastCoordinateWGS84 {
                maybeRefreshDarkMapSnapshot(wgs84: coord, uptime: ProcessInfo.processInfo.systemUptime, force: true)
            }
            if oldValue.themeStyle != settings.themeStyle {
                recordDiagnostic(
                    level: .info,
                    category: .system,
                    code: "THEME_CHANGE",
                    message: "切换仪表皮肤：\(oldValue.themeStyle.title) -> \(settings.themeStyle.title)",
                    metadata: ["theme": settings.themeStyle.rawValue]
                )
            }
            if oldValue.themeStyle != settings.themeStyle
                || oldValue.hudAppearanceMode != settings.hudAppearanceMode
                || oldValue.safeAreaMode != settings.safeAreaMode
                || oldValue.navWindowMode != settings.navWindowMode
                || oldValue.navDisplayMode != settings.navDisplayMode
                || oldValue.powerWaveformOverlayEnabled != settings.powerWaveformOverlayEnabled
                || oldValue.nitroConfig != settings.nitroConfig
                || oldValue.mockNitroPreviewEnabled != settings.mockNitroPreviewEnabled {
                if oldValue.themeStyle != settings.themeStyle && settings.themeStyle == .classicTwinDial {
                    triggerGaugeSweep()
                }
                castEngine.requestImmediateFrame(forceKeyframe: oldValue.themeStyle != settings.themeStyle)
            }
            let castTransportChanged = oldValue.effectiveFPS != settings.effectiveFPS
                || oldValue.screenSize != settings.screenSize
                || oldValue.targetIP != settings.targetIP
                || oldValue.idleLowFPSDrainEnabled != settings.idleLowFPSDrainEnabled
                || oldValue.lockScreenKeepAlive != settings.lockScreenKeepAlive
            if castTransportChanged && castTelemetry.isCasting {
                appendLog("投屏参数已更新（\(settings.screenSize.shortTitle) · \(settings.effectiveFPS) FPS · \(settings.targetIP)），正在无缝重启推流…")
                restartFrameSchedulerForCurrentCadence()
                castEngine.start(settings: settings)
            }
            scheduleImmediateFrameRender()
        }
    }

    @Published var amapKeyInput: String = ""
    @Published private(set) var amapKeyStatus: String = "未配置高德 Web 服务 Key"
    @Published private(set) var isVerifyingKey: Bool = false

    @Published var searchQuery: String = ""
    @Published private(set) var searchResults: [POITip] = []
    @Published private(set) var isSearchingPOI: Bool = false
    @Published private(set) var recentDestinations: [RecentDestination] = []
    @Published private(set) var navStatusBanner: String? = nil
    @Published private(set) var isNavigating: Bool = false
    @Published private(set) var activeRouteDestinationName: String? = nil

    @Published private(set) var castTelemetry = NinebotCastEngine.CastTelemetry()
    @Published private(set) var diagnosticAlertCount: Int = 0
    @Published private(set) var diagnosticEntryCount: Int = 0
    @Published private(set) var availableUpdate: AppReleaseUpdateInfo? = nil
    @Published var dismissedUpdateVersion: String? = nil
    @Published private(set) var isCheckingUpdate: Bool = false
    @Published private(set) var updateCheckStatusText: String = "尚未检查"
    @Published private(set) var weatherState = WeatherHUDState()
    @Published var pendingCalibrationSuggestion: HallGPSSpeedCalibrator.CalibrationSuggestion? = nil
    @Published var showWhatsNewSheet: Bool = false

    // MARK: - Isolated High-Frequency Stores & Subsystems
    let previewHub = HUDPreviewSurfaceHub()
    let metricsStore = LiveMetricsStore()
    let bmsManager = YYBMSBluetoothManager()
    let vehicleBLEManager = NinebotVehicleBLEManager()
    let telemetryManager = LiveTelemetryManager()
    let diagnosticStore: DiagnosticStore

    var activeTabIndex: Int = 0 {
        didSet {
            if activeTabIndex == 0 || activeTabIndex == 2 {
                scheduleImmediateFrameRender()
            }
        }
    }

    var isFullScreenPresented: Bool = false {
        didSet {
            if isFullScreenPresented {
                scheduleImmediateFrameRender()
            }
        }
    }

    var isThemeGalleryPresented: Bool = false {
        didSet {
            if isThemeGalleryPresented {
                scheduleImmediateFrameRender()
            }
        }
    }

    private let amapService = AmapWebService()
    private let weatherService = AmapWeatherService()
    private let navEngine = NavigationEngine()
    private let castEngine = NinebotCastEngine()
    private let previewRenderer = FighterHUDRenderer()
    private let mockSimulator = MockRideSimulator()
    private let displayAnimator = DisplayTelemetryAnimator()
    private let hallCalibrator = HallGPSSpeedCalibrator()
    private let nitroEngine = NitroBoostEngine()
    private var lastFrameTickUptime: TimeInterval = 0
    private var cachedAmapKey: String = ""
    private var tripMaxSpeedKmh: Double = 0
    private var vehicleTripBaseOffsetKm: Double?
    private var isAppInBackground: Bool = false

    private let previewRenderQueue = DispatchQueue(label: "com.ninebotfighterhud.preview.render", qos: .userInteractive)
    private var isPreviewRenderInFlight = false

    private let defaults = UserDefaults.standard
    private let settingsKey = "ninebot.fighterhud.settings.v1"
    private let migratedBatteryKey = "ninebot.fighterhud.migrated_v031_battery_54v90ah"
    private let recentsKey = "ninebot.fighterhud.recents.v1"

    private var frameTimer: DispatchSourceTimer?
    private var peakTracker = YYBMSPeakTracker()
    private var latestMockReading: YYBMSReading?
    private var lastMetricsPublishedAt: TimeInterval = 0
    private var lastPreviewRenderedAt: TimeInterval = 0
    private var lastMapFetchLocation: GeoCoordinate?
    private var lastMapFetchAt: TimeInterval = 0
    private var isFetchingMap = false
    private var isRerouting = false
    private let animStartUptime = ProcessInfo.processInfo.systemUptime
    private var lastHealthAuditAt: TimeInterval = 0
    private var avgPreviewRenderMs: Double = 0
    private var amapRequestSuccessCount: Int = 0
    private var amapRequestFailCount: Int = 0
    private var amapLastErrorCode: String?
    private var amapLastErrorMessage: String?
    private var lastWeatherFetchAt: TimeInterval = 0
    private var lastWeatherFetchSucceeded: Bool = false
    private var lastRegeoCoord: GeoCoordinate?
    private var cachedAdcode: String?
    private var isFetchingWeather: Bool = false
    private var mockRainPreviewSinceUptime: TimeInterval = 0
    private var renderAnomalyCount: Int = 0
    private var lastRenderAnomaly: String?
    private var lastRenderAnomalyLogAt: TimeInterval = 0
    private var lastBMSTelemetryLogAt: TimeInterval = 0
    private var powerHistoryWatts: [Int] = []
    private var lastPowerSampleAt: TimeInterval = 0
    private var gaugeSweepStartUptime: TimeInterval = 0
    private var currentSchedulerIntervalMs: Int = 33
    private var isNormalizingSettings = false
    private var navSessionID: UInt64 = 0
    private var activeSearchTask: Task<Void, Never>?

    init() {
        let diagURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Diagnostics", isDirectory: true)
            .appendingPathComponent("session-latest.jsonl")
        self.diagnosticStore = DiagnosticStore(maxEntries: 1500, persistenceURL: diagURL, loadAsync: true)

        if let data = defaults.data(forKey: settingsKey),
           var decoded = try? JSONDecoder().decode(AppSettings.self, from: data) {
            var needsResave = false
            if !defaults.bool(forKey: migratedBatteryKey) {
                if decoded.batteryNominalVoltage == 72.0 && decoded.batteryCapacityAh == 30.0 {
                    decoded.batteryNominalVoltage = 54.0
                    decoded.batteryCapacityAh = 90.0
                    needsResave = true
                }
                defaults.set(true, forKey: migratedBatteryKey)
            }
            let clampedFPS = decoded.effectiveFPS
            if decoded.targetFPS != clampedFPS {
                decoded.targetFPS = clampedFPS
                needsResave = true
            }
            if decoded.mockNitroPreviewEnabled {
                decoded.mockNitroPreviewEnabled = false
                needsResave = true
            }
            self.settings = decoded
            if needsResave, let migratedData = try? JSONEncoder().encode(decoded) {
                defaults.set(migratedData, forKey: settingsKey)
            }
        } else {
            defaults.set(true, forKey: migratedBatteryKey)
            self.settings = AppSettings()
        }

        if let data = defaults.data(forKey: recentsKey),
           let decoded = try? JSONDecoder().decode([RecentDestination].self, from: data) {
            self.recentDestinations = decoded
        }

        let storedKey = KeychainStore.loadAmapKey()
        self.cachedAmapKey = storedKey
        self.amapKeyInput = storedKey
        if !storedKey.isEmpty {
            self.amapKeyStatus = "已安全保存高德 Web 服务 Key（钥匙串加密）"
        }

        setupCallbacks()
        bmsManager.setCurrentPolarity(settings.bmsCurrentPolarity)
        vehicleBLEManager.tirePressureEnabled = settings.ninebotTirePressureEnabled
        telemetryManager.updateFusionConfig(
            lagPreset: settings.gpsLagPreset,
            bumpFilter: settings.bumpFilterLevel
        )
        recordDiagnostic(
            level: .info,
            category: .system,
            code: "APP_LAUNCH",
            message: "九号骑行仪表g 启动完成",
            metadata: [
                "version": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0",
                "theme": settings.themeStyle.rawValue,
                "screen": settings.screenSize.rawValue,
                "mock": settings.mockModeEnabled ? "1" : "0"
            ]
        )
        startFrameScheduler()

        if !settings.mockModeEnabled {
            telemetryManager.requestPermissionAndStart()
            if bmsManager.boundDeviceID != nil {
                bmsManager.start()
            }
            if vehicleBLEManager.credentials?.isConfigured == true {
                vehicleBLEManager.connectIfConfigured()
            }
        }
        refreshDiagnosticBadge()
        scheduleImmediateFrameRender()
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.applyWindowAppearance(self.settings.appColorScheme)
        }

        let currentAppVer = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.5.0"
        if settings.lastSeenWhatsNewVersion != currentAppVer {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                self?.showWhatsNewSheet = true
            }
        }

        // 启动后延迟 2.5 秒静默检查 GitHub Releases 新版本（无网/连车机热点时静默跳过，绝不打扰）
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            await self?.checkForUpdates(manual: false)
        }
    }

    var shouldShowUpdateBanner: Bool {
        guard let update = availableUpdate else { return false }
        return dismissedUpdateVersion != update.latestVersion
    }

    func dismissCurrentUpdateBanner() {
        if let ver = availableUpdate?.latestVersion {
            dismissedUpdateVersion = ver
        }
    }

    func dismissWhatsNew() {
        showWhatsNewSheet = false
        let currentAppVer = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.5.0"
        if settings.lastSeenWhatsNewVersion != currentAppVer {
            settings.lastSeenWhatsNewVersion = currentAppVer
        }
    }

    func openWhatsNew() {
        showWhatsNewSheet = true
    }

    func isFavoriteTheme(_ style: HUDThemeStyle) -> Bool {
        settings.favoriteThemeIDs.contains(style.rawValue)
    }

    func toggleFavoriteTheme(_ style: HUDThemeStyle) {
        if let idx = settings.favoriteThemeIDs.firstIndex(of: style.rawValue) {
            settings.favoriteThemeIDs.remove(at: idx)
        } else {
            settings.favoriteThemeIDs.insert(style.rawValue, at: 0)
        }
    }

    var orderedThemes: [HUDThemeStyle] {
        let favSet = Set(settings.favoriteThemeIDs)
        let favs = HUDThemeStyle.allCases.filter { favSet.contains($0.rawValue) }
        let rest = HUDThemeStyle.allCases.filter { !favSet.contains($0.rawValue) }
        return favs + rest
    }

    func checkForUpdates(manual: Bool) async {
        guard !isCheckingUpdate else { return }
        isCheckingUpdate = true
        if manual {
            updateCheckStatusText = "正在检查 GitHub 最新版本…"
        }
        defer { isCheckingUpdate = false }

        let currentVer = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
        do {
            if let info = try await AppUpdateChecker.fetchUpdateIfAvailable(currentVersion: currentVer) {
                availableUpdate = info
                if manual { dismissedUpdateVersion = nil }
                updateCheckStatusText = "发现新版本 v\(info.latestVersion)"
                recordDiagnostic(
                    level: .info,
                    category: .system,
                    code: "APP_UPDATE_FOUND",
                    message: "检测到 GitHub 新版本：v\(info.latestVersion)（当前 v\(currentVer)）"
                )
            } else {
                availableUpdate = nil
                updateCheckStatusText = "当前已是最新版（v\(currentVer)）"
            }
        } catch {
            if manual {
                updateCheckStatusText = "检查失败（请确认当前可访问互联网）"
            }
        }
    }

    deinit {
        frameTimer?.cancel()
    }

    // MARK: - Setup

    private func setupCallbacks() {
        let anomalyHandler: (String, String) -> Void = { [weak self] themeTag, rawText in
            DispatchQueue.main.async {
                guard let self else { return }
                self.renderAnomalyCount += 1
                self.lastRenderAnomaly = "[\(themeTag)] \(rawText)"
                let now = ProcessInfo.processInfo.systemUptime
                if now - self.lastRenderAnomalyLogAt >= 5.0 {
                    self.lastRenderAnomalyLogAt = now
                    self.recordDiagnostic(
                        level: .warn,
                        category: .system,
                        code: "HUD_RENDER_ANOMALY",
                        message: "HUD 渲染哨兵拦截异常文本（已自动替换为 --）：[\(themeTag)] \(rawText)",
                        metadata: ["theme": themeTag, "count": "\(self.renderAnomalyCount)"]
                    )
                    self.refreshDiagnosticBadge()
                }
            }
        }
        previewRenderer.onRenderAnomaly = anomalyHandler
        castEngine.onRenderAnomaly = anomalyHandler

        bmsManager.onReading = { [weak self] reading in
            guard let self, !self.settings.mockModeEnabled else { return }
            self.peakTracker.ingest(reading)
            let now = ProcessInfo.processInfo.systemUptime
            if self.lastBMSTelemetryLogAt == 0 || (self.castTelemetry.isCasting && now - self.lastBMSTelemetryLogAt >= 60.0) {
                self.lastBMSTelemetryLogAt = now
                let aStr = reading.current.map { String(format: "%+.1fA", $0) } ?? "--A"
                let wStr = reading.power.map { "\($0)W" } ?? "--W"
                let socStr = reading.soc.map { "\($0)%" } ?? "--%"
                self.recordDiagnostic(
                    level: .info,
                    category: .bms,
                    code: "BMS_TELEMETRY",
                    message: "彦阳遥测采样：\(String(format: "%.1fV", reading.voltage)) · \(aStr) · \(wStr) · SOC \(socStr)（方向=\(self.settings.bmsCurrentPolarity.title)）"
                )
            }
        }
        bmsManager.onUnbound = { [weak self] in
            guard let self else { return }
            self.peakTracker.reset()
            self.lastBMSTelemetryLogAt = 0
            self.scheduleImmediateFrameRender()
        }
        bmsManager.onLog = { [weak self] msg in
            let level: DiagnosticLevel = (msg.contains("失败") || msg.contains("超时") || msg.contains("未授权") || msg.contains("关闭")) ? .warn : .info
            self?.recordDiagnostic(level: level, category: .bms, code: "BMS_STATE", message: msg)
        }
        vehicleBLEManager.onLog = { [weak self] msg in
            let level: DiagnosticLevel = (msg.contains("失败") || msg.contains("超时") || msg.contains("拒绝") || msg.contains("无应答")) ? .warn : .info
            self?.recordDiagnostic(level: level, category: .cast, code: "NB_BLE", message: msg)
        }
        vehicleBLEManager.onSpeedUpdate = { [weak self] _, _ in
            guard let self, !self.settings.mockModeEnabled, self.settings.preferNinebotBLESpeed else { return }
            if self.castTelemetry.isCasting {
                self.onFrameTick(forceMetrics: false)
            }
        }
        vehicleBLEManager.onDashboardRequestedStop = { [weak self] in
            guard let self, self.castTelemetry.isCasting else { return }
            self.castEngine.stop()
            self.telemetryManager.setBackgroundLocationEnabled(false)
            if self.isAppInBackground {
                self.stopFrameScheduler()
            }
            self.recordDiagnostic(
                level: .info,
                category: .cast,
                code: "CAST_STOP_BY_DASH",
                message: "车机主动退屏（0x71/0xFF），已联动停止 UDP 推流与后台保活"
            )
        }

        telemetryManager.onGPSLocationUpdate = { [weak self] coord, speedKmh, courseDeg, hAcc in
            guard let self, !self.settings.mockModeEnabled else { return }
            let uptime = ProcessInfo.processInfo.systemUptime
            if let reroute = self.navEngine.updateLocation(
                wgs84: coord,
                speedKmh: speedKmh,
                uptime: uptime,
                courseDegrees: courseDeg,
                horizontalAccuracy: hAcc
            ) {
                self.triggerAutoReroute(reroute)
            }
            if self.navEngine.didAutoArrive && self.isNavigating {
                self.isNavigating = false
                self.activeRouteDestinationName = nil
                self.navStatusBanner = "已到达目的地，导航已自动结束"
                self.appendLog("已抵达目的地（≤25m 保持 3 秒），自动结束导航")
                self.scheduleImmediateFrameRender()
            }
            self.evaluateHallGPSCalibration(uptime: uptime)
            self.maybeRefreshDarkMapSnapshot(wgs84: coord, uptime: uptime)
            self.maybeRefreshWeather(wgs84: coord, uptime: uptime)
        }
        telemetryManager.onDiagnosticEvent = { [weak self] level, code, msg, meta in
            Task { @MainActor [weak self] in
                self?.recordDiagnostic(level: level, category: .telemetry, code: code, message: msg, metadata: meta)
            }
        }

        castEngine.onTelemetryUpdate = { [weak self] telemetry in
            guard let self, self.castTelemetry != telemetry else { return }
            let wasCasting = self.castTelemetry.isCasting
            let wasPortWarn = self.castTelemetry.portOccupiedWarning
            let wasConnected = self.castTelemetry.instrumentConnected
            self.castTelemetry = telemetry
            if telemetry.isCasting != wasCasting {
                if !telemetry.isCasting {
                    // 异步推流异常终止时同步释放后台定位保活与后台定时器，杜绝隐形耗电
                    self.telemetryManager.setBackgroundLocationEnabled(false)
                    if self.isAppInBackground {
                        self.stopFrameScheduler()
                    }
                }
                self.restartFrameSchedulerForCurrentCadence()
            }
            if telemetry.portOccupiedWarning && !wasPortWarn {
                self.recordDiagnostic(level: .error, category: .cast, code: "CAST_PORT_BUSY", message: "检测到 5012/5013 端口被占用（疑似后台挂着官方九号出行）")
            }
            if telemetry.instrumentConnected != wasConnected {
                self.recordDiagnostic(
                    level: telemetry.instrumentConnected ? .info : .warn,
                    category: .cast,
                    code: telemetry.instrumentConnected ? "CAST_LINK_UP" : "CAST_LINK_WAIT",
                    message: telemetry.instrumentConnected ? "九号仪表 5013 心跳握手成功" : "九号仪表心跳中断，等待重新握手",
                    metadata: telemetry.rttMilliseconds.map { ["rttMs": "\($0)"] } ?? [:]
                )
            }
        }
        castEngine.onLog = { [weak self] msg in
            let level: DiagnosticLevel = (msg.contains("异常") || msg.contains("失败") || msg.contains("重建") || msg.contains("占用")) ? .warn : .info
            self?.recordDiagnostic(level: level, category: .cast, code: "CAST_EVENT", message: msg)
        }
        castEngine.onPerfDiagnostic = { [weak self] code, msg, meta in
            self?.recordDiagnostic(level: .info, category: .cast, code: code, message: msg, metadata: meta)
        }
        diagnosticStore.onEntriesChanged = { [weak self] in
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                let count = self.diagnosticStore.entryCount
                if self.diagnosticEntryCount != count {
                    self.diagnosticEntryCount = count
                }
            }
        }
    }

    /// 自适应状态调度器：常规 30Hz (33ms)；25/30 FPS 投屏自动切至 60Hz (16ms) 消除 33ms 拍频抖动
    private var desiredSchedulerIntervalMs: Int {
        (castTelemetry.isCasting && settings.effectiveFPS >= 25) ? 16 : 33
    }

    private func startFrameScheduler() {
        let intervalMs = desiredSchedulerIntervalMs
        if frameTimer != nil && currentSchedulerIntervalMs == intervalMs { return }
        stopFrameScheduler()
        currentSchedulerIntervalMs = intervalMs
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now(), repeating: .milliseconds(intervalMs), leeway: .milliseconds(intervalMs <= 16 ? 2 : 4))
        timer.setEventHandler { [weak self] in
            self?.onFrameTick(forceMetrics: false)
        }
        timer.resume()
        frameTimer = timer
    }

    private func restartFrameSchedulerForCurrentCadence() {
        if frameTimer != nil {
            startFrameScheduler()
        }
    }

    func triggerGaugeSweep() {
        gaugeSweepStartUptime = ProcessInfo.processInfo.systemUptime
    }

    private func stopFrameScheduler() {
        frameTimer?.cancel()
        frameTimer = nil
    }

    func scheduleImmediateFrameRender() {
        onFrameTick(forceMetrics: true)
    }

    private func onFrameTick(forceMetrics: Bool) {
        let now = Date()
        let uptime = ProcessInfo.processInfo.systemUptime
        let rawDt = lastFrameTickUptime > 0 ? (uptime - lastFrameTickUptime) : (1.0 / 30.0)
        // 允许 18Hz 蓝牙回调触发及时刷新，同时避免把 2ms 真实间隔抬高成 16ms 导致弹簧虚拟时间膨胀
        let tickDt = min(0.15, max(0.002, rawDt))
        lastFrameTickUptime = uptime
        let elapsed = uptime - animStartUptime
        var state: HUDRenderState
        let activeBMS: YYBMSReading?

        let effectiveWeather: WeatherHUDState
        if settings.mockModeEnabled && settings.mockRainPreviewEnabled {
            if mockRainPreviewSinceUptime <= 0 {
                mockRainPreviewSinceUptime = uptime
            }
            effectiveWeather = WeatherHUDState.sampleRainPreview(since: mockRainPreviewSinceUptime)
        } else if settings.weatherAlertEnabled {
            effectiveWeather = weatherState
        } else {
            effectiveWeather = WeatherHUDState()
        }

        if settings.mockModeEnabled {
            let mock = mockSimulator.step(
                dt: tickDt,
                maxSpeedScale: settings.maxSpeedScale,
                includeDemoNavigation: !isNavigating
            )
            latestMockReading = mock.bmsReading
            peakTracker.ingest(mock.bmsReading)
            activeBMS = mock.bmsReading
            let rangeKm = YYBMSPeakTracker.estimateRangeKm(
                reading: mock.bmsReading,
                nominalVoltage: settings.batteryNominalVoltage,
                configuredCapacityAh: settings.batteryCapacityAh,
                whPerKm: settings.whPerKm
            )
            state = HUDRenderState(
                themeStyle: settings.themeStyle,
                appearanceMode: settings.hudAppearanceMode,
                timestamp: now,
                speedKmh: mock.speedKmh,
                maxSpeedScale: settings.maxSpeedScale,
                longitudinalG: mock.longitudinalG,
                accelerationUnit: settings.accelerationUnit,
                powerWatts: mock.bmsReading.power,
                peakPowerWatts: peakTracker.peakOutputWatts,
                peakRegenWatts: peakTracker.peakRegenWatts,
                maxPowerWatts: settings.maxPowerWatts,
                maxRegenWatts: settings.maxRegenWatts,
                tripDistanceKm: mock.tripDistanceKm,
                maxSpeedKmh: mock.maxSpeedKmh,
                avgSpeedKmh: mock.avgSpeedKmh,
                rideDurationSeconds: mock.rideDurationSeconds,
                socPercent: mock.bmsReading.soc,
                voltageVolts: mock.bmsReading.voltage,
                currentAmps: mock.bmsReading.current,
                estimatedRangeKm: rangeKm,
                mosTemperatureC: mock.bmsReading.mosTemperature,
                maxBatteryTemperatureC: mock.bmsReading.maxBatteryTemperature,
                cellDeltaVolts: mock.bmsReading.cellDelta,
                bmsHasAlarm: mock.bmsReading.hasAlarm,
                bmsAlarmSummary: mock.bmsReading.alarmSummary,
                bmsConnected: true,
                gpsLocked: true,
                sourceBadge: .mock,
                headingDegrees: mock.headingDegrees,
                navState: isNavigating ? navEngine.hudState : mock.navState,
                navDisplayMode: settings.navDisplayMode,
                navWindowMode: settings.navWindowMode,
                cyclingRouteMode: settings.cyclingRouteMode,
                safeAreaMode: settings.safeAreaMode,
                weatherState: effectiveWeather,
                nowUptime: uptime,
                animationTime: elapsed
            )
        } else {
            let telemetry = telemetryManager.currentSnapshot()
            let bms = bmsManager.freshReading
            let rawHallKmh = settings.preferNinebotBLESpeed ? vehicleBLEManager.freshVehicleSpeedKmh : nil
            let usingBLEHallSpeed = (rawHallKmh != nil)
            let resolvedSpeedKmh: Double
            if let rawHall = rawHallKmh {
                resolvedSpeedKmh = HallGPSSpeedCalibrator.calibratedDisplaySpeed(
                    rawHallSpeedKmh: rawHall,
                    multiplier: settings.hallSpeedMultiplier,
                    longitudinalG: telemetry.longitudinalG,
                    bumpIntensity: telemetry.bumpIntensity,
                    leadCompensationEnabled: settings.hallLeadCompensationEnabled,
                    leadSeconds: settings.hallLeadSeconds
                )
            } else {
                resolvedSpeedKmh = telemetry.displaySpeedKmh
            }

            let resolvedTripKm: Double
            if let rawVehicleTrip = vehicleBLEManager.freshVehicleTripDistanceKm {
                if let offset = vehicleTripBaseOffsetKm {
                    if rawVehicleTrip + 0.05 < offset {
                        vehicleTripBaseOffsetKm = nil
                        resolvedTripKm = rawVehicleTrip
                    } else {
                        resolvedTripKm = max(0, rawVehicleTrip - offset)
                    }
                } else {
                    resolvedTripKm = rawVehicleTrip
                }
            } else {
                resolvedTripKm = telemetry.tripDistanceKm
            }

            // 本程极速对齐实际校准后表显速度（兼容蓝牙霍尔与 GPS 模式）
            let rawCalibratedNoLead = rawHallKmh.map {
                HallGPSSpeedCalibrator.calibratedDisplaySpeed(
                    rawHallSpeedKmh: $0,
                    multiplier: settings.hallSpeedMultiplier
                )
            } ?? telemetry.speedKmh
            if rawCalibratedNoLead > tripMaxSpeedKmh {
                tripMaxSpeedKmh = rawCalibratedNoLead
            }
            let resolvedMaxSpeedKmh = max(tripMaxSpeedKmh, telemetry.maxSpeedKmh)
            let resolvedAvgSpeedKmh: Double
            if telemetry.rideDurationSeconds >= 10, resolvedTripKm > 0 {
                resolvedAvgSpeedKmh = (resolvedTripKm / (telemetry.rideDurationSeconds / 3600.0))
            } else {
                resolvedAvgSpeedKmh = telemetry.avgSpeedKmh
            }

            activeBMS = bms
            let rangeKm = YYBMSPeakTracker.estimateRangeKm(
                reading: bms,
                nominalVoltage: settings.batteryNominalVoltage,
                configuredCapacityAh: settings.batteryCapacityAh,
                whPerKm: settings.whPerKm
            )
            state = HUDRenderState(
                themeStyle: settings.themeStyle,
                appearanceMode: settings.hudAppearanceMode,
                timestamp: now,
                speedKmh: resolvedSpeedKmh,
                maxSpeedScale: settings.maxSpeedScale,
                longitudinalG: telemetry.longitudinalG,
                accelerationUnit: settings.accelerationUnit,
                powerWatts: bms?.power,
                peakPowerWatts: peakTracker.peakOutputWatts,
                peakRegenWatts: peakTracker.peakRegenWatts,
                maxPowerWatts: settings.maxPowerWatts,
                maxRegenWatts: settings.maxRegenWatts,
                tripDistanceKm: resolvedTripKm,
                maxSpeedKmh: resolvedMaxSpeedKmh,
                avgSpeedKmh: resolvedAvgSpeedKmh,
                rideDurationSeconds: telemetry.rideDurationSeconds,
                socPercent: bms?.soc,
                voltageVolts: bms?.voltage,
                currentAmps: bms?.current,
                estimatedRangeKm: rangeKm,
                mosTemperatureC: bms?.mosTemperature,
                maxBatteryTemperatureC: bms?.maxBatteryTemperature,
                cellDeltaVolts: bms?.cellDelta,
                bmsHasAlarm: bms?.hasAlarm ?? false,
                bmsAlarmSummary: bms?.alarmSummary,
                bmsConnected: bms != nil,
                gpsLocked: telemetry.gpsLocked,
                sourceBadge: bms != nil ? .yybms : .gpsOnly,
                tirePressure: settings.ninebotTirePressureEnabled ? vehicleBLEManager.freshTirePressure : nil,
                headingDegrees: telemetry.headingDegrees,
                navState: navEngine.hudState,
                navDisplayMode: settings.navDisplayMode,
                navWindowMode: settings.navWindowMode,
                cyclingRouteMode: settings.cyclingRouteMode,
                safeAreaMode: settings.safeAreaMode,
                weatherState: effectiveWeather,
                nowUptime: uptime,
                animationTime: elapsed
            )
            // 原车霍尔速度改用 60 rad/s 极快跟随（消除 150ms 二次弹簧拖尾），GPS 模式维持默认 26 rad/s
            let animated = displayAnimator.step(
                targetSpeedKmh: state.speedKmh,
                targetLongitudinalG: state.longitudinalG,
                targetPowerWatts: state.powerWatts,
                dt: tickDt,
                speedSpringOmegaOverride: usingBLEHallSpeed ? 60.0 : nil
            )
            state.speedKmh = animated.speedKmh
            state.longitudinalG = animated.longitudinalG
            state.powerWatts = animated.powerWatts
        }

        // 0. 模拟模式也过显示层临界阻尼动画器
        if settings.mockModeEnabled {
            let animated = displayAnimator.step(
                targetSpeedKmh: state.speedKmh,
                targetLongitudinalG: state.longitudinalG,
                targetPowerWatts: state.powerWatts,
                dt: tickDt
            )
            state.speedKmh = animated.speedKmh
            state.longitudinalG = animated.longitudinalG
            state.powerWatts = animated.powerWatts
        }

        // 0.5 实时功率波形 4Hz 环形采样（近 15 秒 60 点）与复古双盘 1.4s 满格扫表相位
        if uptime - lastPowerSampleAt >= 0.25 {
            lastPowerSampleAt = uptime
            powerHistoryWatts.append(state.powerWatts ?? 0)
            if powerHistoryWatts.count > 60 {
                powerHistoryWatts.removeFirst(powerHistoryWatts.count - 60)
            }
        }
        state.powerHistoryWatts = powerHistoryWatts
        state.showPowerWaveformCard = settings.powerWaveformOverlayEnabled
        if gaugeSweepStartUptime > 0 {
            let sweepElapsed = uptime - gaugeSweepStartUptime
            if sweepElapsed < 1.4 {
                state.sweepProgress = max(0.0, min(1.0, sweepElapsed / 1.4))
            } else {
                gaugeSweepStartUptime = 0
                state.sweepProgress = 1.0
            }
        }
        state.nitroState = nitroEngine.step(
            uptime: uptime,
            config: settings.nitroConfig,
            speedKmh: state.speedKmh,
            powerWatts: state.powerWatts,
            voltageVolts: state.voltageVolts,
            longitudinalG: state.longitudinalG,
            factoryNosPercent: nil,
            demoForceActive: settings.mockNitroPreviewEnabled
        )

        // 1. 始终把最新纯值状态交给后台投屏引擎（零主线程渲染开销）
        castEngine.updateHUDState(state)

        // 2. 4Hz 节流刷新独立数字卡片 Store（绝不触发 AppCoordinator 重绘）
        if forceMetrics || (uptime - lastMetricsPublishedAt) >= 0.25 {
            lastMetricsPublishedAt = uptime
            let nav = state.navState
            metricsStore.updateIfChanged(LiveMetricsStore.Metrics(
                powerWatts: state.powerWatts,
                peakPowerWatts: state.peakPowerWatts,
                peakRegenWatts: state.peakRegenWatts,
                longitudinalG: (state.longitudinalG * 100).rounded() / 100.0,
                socPercent: state.socPercent,
                voltageVolts: state.voltageVolts.map { ($0 * 10).rounded() / 10.0 },
                tripDistanceKm: (state.tripDistanceKm * 10).rounded() / 10.0,
                maxSpeedKmh: (state.maxSpeedKmh * 10).rounded() / 10.0,
                bmsHasAlarm: state.bmsHasAlarm,
                activeBMSReading: activeTabIndex == 2 ? activeBMS : nil,
                navTurnSummary: nav.isNavigating ? "\(nav.formattedTurnDistance) · \(nav.maneuver.chineseVerb) \(nav.roadName)" : "",
                navRemainingSummary: nav.isNavigating ? nav.formattedRemainingDistance : "",
                navETASummary: nav.isNavigating ? nav.formattedETA : "",
                speedKmh: (state.speedKmh * 10).rounded() / 10.0,
                sourceBadge: state.sourceBadge
            ))
        }

        // 2.5 后台锁屏投屏时跳过所有前台 UI 体检与离屏预览渲染，节省 40% CPU/电量并规避后台 GPU 风险
        guard !isAppInBackground else { return }

        // 每 2 秒静默刷新健康异常角标（只有告警数变化才触发 @Published，零额外重绘）
        if uptime - lastHealthAuditAt >= 2.0 {
            lastHealthAuditAt = uptime
            refreshDiagnosticBadge()
        }

        // 3. 仅当首页预览、全屏预览或主题库可见时，在后台串行队列异步离屏渲染并直出 CALayer；
        //    投屏期间自动把手机小窗预览降频至 ~5Hz（0.20s），消除与车机 848×480 编码管线的 CPU 抢占
        let shouldRenderPreview = isFullScreenPresented || isThemeGalleryPresented || (activeTabIndex == 0 && previewHub.hasVisibleSurface)
        guard shouldRenderPreview || forceMetrics else { return }
        let previewMinInterval: TimeInterval = (castTelemetry.isCasting && !isFullScreenPresented) ? 0.20 : 0.064
        guard forceMetrics || (uptime - lastPreviewRenderedAt) >= previewMinInterval else { return }

        guard !isPreviewRenderInFlight else { return } // 背压保护：上一帧尚未画完直接丢弃，绝不堆积
        lastPreviewRenderedAt = uptime
        isPreviewRenderInFlight = true

        // 卡片预览采用适中分辨率（640x362）大幅降低内存带宽与发热；全屏横屏采用原尺寸高清渲染
        let targetWidth: Int
        let targetHeight: Int
        if isFullScreenPresented {
            targetWidth = settings.screenSize.pixelWidth
            targetHeight = settings.screenSize.pixelHeight
        } else {
            let ratio = Double(settings.screenSize.pixelWidth) / Double(settings.screenSize.pixelHeight)
            targetWidth = min(settings.screenSize.pixelWidth, 640)
            targetHeight = max(200, Int((Double(targetWidth) / ratio).rounded()))
        }

        let renderer = self.previewRenderer
        previewRenderQueue.async { [weak self] in
            let renderStart = ProcessInfo.processInfo.systemUptime
            let cgImage = renderer.renderImage(state: state, width: targetWidth, height: targetHeight)
            let renderMs = (ProcessInfo.processInfo.systemUptime - renderStart) * 1000.0
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.isPreviewRenderInFlight = false
                if self.avgPreviewRenderMs <= 0.1 {
                    self.avgPreviewRenderMs = renderMs
                } else {
                    self.avgPreviewRenderMs = self.avgPreviewRenderMs * 0.85 + renderMs * 0.15
                }
                if let cgImage {
                    self.previewHub.present(cgImage)
                }
            }
        }
    }

    private func handleMockModeToggle() {
        if settings.mockModeEnabled {
            telemetryManager.pauseForBackground()
            appendLog("已开启模拟骑行与彦阳模拟功率模式（无车调试）")
        } else {
            latestMockReading = nil
            telemetryManager.requestPermissionAndStart()
            if bmsManager.boundDeviceID != nil { bmsManager.start() }
            if vehicleBLEManager.credentials?.isConfigured == true { vehicleBLEManager.connectIfConfigured() }
            appendLog("已切回实车 GPS + IMU + 彦阳保护板实时遥测")
        }
    }

    // MARK: - Hall vs GPS Auto Calibration

    private func evaluateHallGPSCalibration(uptime: TimeInterval) {
        guard settings.preferNinebotBLESpeed,
              settings.hallAutoCalibrateEnabled,
              pendingCalibrationSuggestion == nil else { return }

        guard let rawHallKmh = vehicleBLEManager.freshVehicleSpeedKmh,
              let hallAge = vehicleBLEManager.freshVehicleSpeedAgeSeconds,
              let rawGPS = telemetryManager.latestRawGPSFix() else {
            hallCalibrator.resetWindow()
            return
        }

        let snap = telemetryManager.currentSnapshot()
        let sample = HallGPSSpeedCalibrator.PairedSample(
            uptime: uptime,
            rawHallSpeedKmh: rawHallKmh,
            hallAgeSeconds: hallAge,
            gpsSpeedKmh: rawGPS.speedKmh,
            gpsLocked: snap.gpsLocked,
            gpsHorizontalAccuracy: rawGPS.horizontalAccuracy,
            gpsSpeedAccuracy: rawGPS.speedAccuracy,
            gpsAgeSeconds: max(0, uptime - rawGPS.uptime) + rawGPS.fixAgeSeconds,
            longitudinalG: snap.longitudinalG,
            bumpIntensity: snap.bumpIntensity
        )

        if let suggestion = hallCalibrator.ingest(sample, currentMultiplier: settings.hallSpeedMultiplier) {
            pendingCalibrationSuggestion = suggestion
            recordDiagnostic(
                level: .info,
                category: .telemetry,
                code: "HALL_CAL_SUGGEST",
                message: "稳态巡航检测到霍尔/GPS 偏差：GPS \(String(format: "%.1f", suggestion.medianGPSKmh)) / 原始霍尔 \(String(format: "%.1f", suggestion.medianRawHallKmh)) km/h -> 建议倍率 \(suggestion.formattedSuggestedMultiplier)×"
            )
        }
    }

    func applyCalibrationSuggestion() {
        guard let suggestion = pendingCalibrationSuggestion else { return }
        let clamped = HallGPSSpeedCalibrator.clampMultiplier(suggestion.suggestedMultiplier)
        settings.hallSpeedMultiplier = clamped
        pendingCalibrationSuggestion = nil
        hallCalibrator.markApplied(at: ProcessInfo.processInfo.systemUptime)
        appendLog("已应用霍尔车速校准倍率：\(String(format: "%.3f", clamped))×")
    }

    func snoozeCalibrationSuggestion() {
        pendingCalibrationSuggestion = nil
        hallCalibrator.snooze(at: ProcessInfo.processInfo.systemUptime)
    }

    func ignoreCalibrationSuggestion() {
        if let suggestion = pendingCalibrationSuggestion {
            hallCalibrator.markIgnored(multiplier: suggestion.suggestedMultiplier, at: ProcessInfo.processInfo.systemUptime)
        }
        pendingCalibrationSuggestion = nil
    }

    func setHallSpeedMultiplier(_ value: Double) {
        settings.hallSpeedMultiplier = HallGPSSpeedCalibrator.clampMultiplier(value)
        hallCalibrator.resetWindow()
    }

    // MARK: - Casting & Controls

    /// 同步 UIKit 底层 UIWindow 的 overrideUserInterfaceStyle，彻底杜绝 NavigationStack 推入子页或 Sheet 偶发漂移黑夜模式
    func applyWindowAppearance(_ preference: AppColorSchemePreference) {
        let style = preference.uiInterfaceStyle
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            for window in windowScene.windows {
                if window.overrideUserInterfaceStyle != style {
                    window.overrideUserInterfaceStyle = style
                }
            }
        }
    }

    func handleScenePhaseChange(_ phase: ScenePhase) {
        switch phase {
        case .background:
            isAppInBackground = true
            if !castTelemetry.isCasting {
                if !settings.mockModeEnabled {
                    telemetryManager.pauseForBackground()
                }
                stopFrameScheduler()
            }
        case .active:
            isAppInBackground = false
            applyWindowAppearance(settings.appColorScheme)
            startFrameScheduler()
            if !settings.mockModeEnabled {
                telemetryManager.resumeFromBackgroundIfNeeded()
                bmsManager.ensureConnectedOnForeground()
                vehicleBLEManager.ensureConnectedOnForeground()
            }
            scheduleImmediateFrameRender()
        default:
            break
        }
    }

    func toggleCasting() {
        if castTelemetry.isCasting {
            if settings.ninebotBLEAutoWakeEnabled && vehicleBLEManager.credentials?.isConfigured == true {
                vehicleBLEManager.requestProjectionStop()
            }
            castEngine.stop()
            telemetryManager.setBackgroundLocationEnabled(false)
            if isAppInBackground {
                stopFrameScheduler()
            } else {
                restartFrameSchedulerForCurrentCadence()
            }
        } else {
            if settings.themeStyle == .classicTwinDial {
                triggerGaugeSweep()
            }
            if let wifiIP = NetworkInterfaceDiscovery.wifiIPv4Address(),
               let inferred = NetworkInterfaceDiscovery.inferredGatewayIP(from: wifiIP),
               inferred == "192.168.169.1" || inferred == "192.168.1.1" || inferred == "192.168.49.1" {
                appendLog("检测到仪表 Wi-Fi 网卡：\(wifiIP)（建议仪表 IP：\(inferred)）")
            }
            if !settings.mockModeEnabled {
                telemetryManager.setBackgroundLocationEnabled(true)
            }
            castEngine.start(settings: settings)
            startFrameScheduler()
            if settings.ninebotBLEAutoWakeEnabled && vehicleBLEManager.credentials?.isConfigured == true {
                vehicleBLEManager.requestProjectionStart(mode: settings.ninebotTFTProjectionMode)
            }
        }
    }

    func resetTrip() {
        telemetryManager.resetTrip()
        mockSimulator.resetTrip()
        peakTracker.reset()
        powerHistoryWatts.removeAll()
        tripMaxSpeedKmh = 0
        vehicleTripBaseOffsetKm = vehicleBLEManager.freshVehicleTripDistanceKm
        appendLog("单次行程数据、极速与峰值功率已清零")
        scheduleImmediateFrameRender()
    }

    func cycleNextTheme() {
        let all = HUDThemeStyle.allCases
        guard let idx = all.firstIndex(of: settings.themeStyle) else { return }
        settings.themeStyle = all[(idx + 1) % all.count]
        appendLog("已切换仪表主题：\(settings.themeStyle.title)（\(settings.themeStyle.englishTag)）")
    }

    // MARK: - Amap Web Service Navigation

    func saveAndVerifyAmapKey() {
        let trimmed = amapKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            try KeychainStore.saveAmapKey(trimmed)
            cachedAmapKey = trimmed
        } catch {
            amapKeyStatus = error.localizedDescription
            return
        }
        guard !trimmed.isEmpty else {
            amapKeyStatus = "已清除高德 Key"
            return
        }
        isVerifyingKey = true
        amapKeyStatus = "正在验证高德 Web 服务 Key…"
        Task {
            do {
                let message = try await amapService.verifyKey(trimmed)
                self.amapKeyStatus = message
                self.recordAmapSuccess(code: "AMAP_KEY_OK", message: "高德 Web 服务 Key 校验通过")
            } catch {
                self.amapKeyStatus = error.localizedDescription
                self.recordAmapFailure(error, action: "Key 校验")
            }
            self.isVerifyingKey = false
        }
    }

    func performPOISearch() {
        let key = cachedAmapKey
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            searchResults = []
            return
        }
        isSearchingPOI = true
        let nearGCJ02 = telemetryManager.currentSnapshot().lastCoordinateWGS84.map(CoordinateTransform.wgs84ToGCJ02)
        activeSearchTask?.cancel()
        activeSearchTask = Task {
            do {
                let tips = try await amapService.searchInputTips(keywords: query, nearGCJ02: nearGCJ02, apiKey: key)
                guard !Task.isCancelled else { return }
                self.searchResults = tips
                self.navStatusBanner = tips.isEmpty ? "未找到匹配地点" : nil
                self.recordAmapSuccess(code: "AMAP_POI_OK", message: "目的地联想命中 \(tips.count) 条结果")
            } catch {
                guard !Task.isCancelled else { return }
                self.navStatusBanner = error.localizedDescription
                self.recordAmapFailure(error, action: "目的地搜索")
            }
            self.isSearchingPOI = false
        }
    }

    func startNavigation(to destination: POITip) {
        let recent = RecentDestination(name: destination.name, address: destination.address.isEmpty ? destination.district : destination.address, location: destination.location)
        recordRecentDestination(recent)
        startNavigation(to: destination.location, name: destination.name)
    }

    func startNavigation(to recent: RecentDestination) {
        recordRecentDestination(recent)
        startNavigation(to: recent.location, name: recent.name)
    }

    func startNavigation(to destinationGCJ02: GeoCoordinate, name: String) {
        let key = cachedAmapKey
        guard !key.isEmpty else {
            navStatusBanner = "请先配置并保存高德「Web服务」Key"
            return
        }
        guard let live = telemetryManager.currentSnapshot().lastCoordinateWGS84 ?? (settings.mockModeEnabled ? GeoCoordinate(latitude: 39.9985, longitude: 116.4720) : nil) else {
            navStatusBanner = "正在等待手机 GPS 定位锁定，请移至室外或开启模拟模式"
            return
        }
        let originGCJ02 = CoordinateTransform.wgs84ToGCJ02(live)
        navStatusBanner = "正在规划\(settings.cyclingRouteMode.title)路线…"
        let mode = settings.cyclingRouteMode
        navSessionID &+= 1
        let sessionToken = navSessionID

        Task {
            do {
                let route = try await amapService.planRoute(
                    from: originGCJ02,
                    to: destinationGCJ02,
                    destinationName: name,
                    mode: mode,
                    apiKey: key
                )
                guard self.navSessionID == sessionToken else { return }
                self.navEngine.startNavigation(route: route)
                self.isNavigating = true
                self.activeRouteDestinationName = route.destinationName
                self.navStatusBanner = "导航中：前往 \(name)（\(String(format: "%.1f", route.totalDistanceMeters / 1000)) km）"
                self.recordAmapSuccess(code: "AMAP_ROUTE_OK", message: "已开航：\(name) · \(mode.title)（\(String(format: "%.1f", route.totalDistanceMeters / 1000)) km）")
                self.maybeRefreshDarkMapSnapshot(wgs84: live, uptime: ProcessInfo.processInfo.systemUptime, force: true)
                self.scheduleImmediateFrameRender()
            } catch {
                guard self.navSessionID == sessionToken else { return }
                self.navStatusBanner = error.localizedDescription
                self.recordAmapFailure(error, action: "路线规划")
            }
        }
    }

    func stopNavigation() {
        navSessionID &+= 1
        isRerouting = false
        navEngine.stopNavigation()
        isNavigating = false
        activeRouteDestinationName = nil
        navStatusBanner = "已结束导航，切回自由巡航战术雷达"
        appendLog("已停止导航")
        scheduleImmediateFrameRender()
    }

    private func triggerAutoReroute(_ trigger: NavigationEngine.RerouteTrigger) {
        guard !isRerouting else { return }
        let key = cachedAmapKey
        guard !key.isEmpty else { return }
        isRerouting = true
        let sessionToken = navSessionID
        navStatusBanner = "检测到偏航，正在自动重算路线…"
        appendLog("触发偏航自动重算")

        Task {
            defer { self.isRerouting = false }
            do {
                let route = try await amapService.planRoute(
                    from: trigger.originGCJ02,
                    to: trigger.destinationGCJ02,
                    destinationName: trigger.destinationName,
                    mode: trigger.mode,
                    apiKey: key
                )
                guard self.navSessionID == sessionToken, self.isNavigating else { return }
                self.navEngine.startNavigation(route: route)
                self.navStatusBanner = "偏航重算完成：继续前往 \(trigger.destinationName)"
                self.recordAmapSuccess(code: "AMAP_REROUTE_OK", message: "偏航自动重算完成")
            } catch {
                guard self.navSessionID == sessionToken, self.isNavigating else { return }
                self.navStatusBanner = "偏航重算暂不可用，保持雷达引导"
                self.recordAmapFailure(error, action: "偏航重算")
            }
        }
    }

    private func maybeRefreshDarkMapSnapshot(wgs84: GeoCoordinate, uptime: TimeInterval, force: Bool = false) {
        guard settings.navDisplayMode == .darkStreetMap,
              (settings.navWindowMode != .off || settings.themeStyle == .pureMap),
              isNavigating,
              (!isFetchingMap || force) else { return }
        let gcj = CoordinateTransform.wgs84ToGCJ02(wgs84)
        let existing = navEngine.hudState
        let distFromMapCenter: Double
        if let mapCenter = existing.mapCenterGCJ02, existing.mapSnapshotImage != nil {
            distFromMapCenter = CoordinateTransform.distanceMeters(from: mapCenter, to: gcj)
        } else {
            distFromMapCenter = .greatestFiniteMagnitude
        }
        let prefetchThreshold = existing.mapSafePanRadiusMeters > 0
            ? max(28.0, existing.mapSafePanRadiusMeters * 0.72)
            : 35.0
        let needPrefetch = existing.mapSnapshotImage == nil || distFromMapCenter >= prefetchThreshold
        guard force || (needPrefetch && uptime - lastMapFetchAt >= 1.2) else { return }

        isFetchingMap = true
        lastMapFetchAt = uptime
        lastMapFetchLocation = gcj
        let useLightMap = settings.hudAppearanceMode == .light || settings.themeStyle.prefersLightMap
        let sessionToken = navSessionID

        Task {
            defer { self.isFetchingMap = false }
            if let snap = await amapService.fetchDarkStreetSnapshot(centerGCJ02: gcj, zoom: 17, lightMode: useLightMap) {
                guard self.navSessionID == sessionToken, self.isNavigating else { return }
                self.navEngine.updateMapSnapshot(
                    snap.image,
                    centerGCJ02: snap.centerGCJ02,
                    metersPerPixel: snap.metersPerPixel,
                    safePanRadiusMeters: snap.safePanRadiusMeters,
                    isWeakNetwork: false
                )
            } else if self.navSessionID == sessionToken, self.isNavigating {
                let cur = self.navEngine.hudState
                let stillCovered: Bool
                if cur.mapSnapshotImage != nil,
                   let mapCenter = cur.mapCenterGCJ02,
                   cur.mapSafePanRadiusMeters > 0 {
                    stillCovered = CoordinateTransform.distanceMeters(from: mapCenter, to: gcj) <= cur.mapSafePanRadiusMeters
                } else {
                    stillCovered = false
                }
                self.navEngine.updateMapSnapshot(
                    cur.mapSnapshotImage,
                    centerGCJ02: cur.mapCenterGCJ02 ?? gcj,
                    metersPerPixel: cur.mapMetersPerPixel,
                    safePanRadiusMeters: cur.mapSafePanRadiusMeters,
                    isWeakNetwork: !stillCovered
                )
            }
        }
    }

    private func maybeRefreshWeather(wgs84: GeoCoordinate, uptime: TimeInterval, force: Bool = false) {
        guard settings.weatherAlertEnabled, !isFetchingWeather else { return }
        let key = cachedAmapKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }

        let interval = lastWeatherFetchSucceeded
            ? AmapWeatherService.refreshIntervalSeconds
            : AmapWeatherService.failureRetrySeconds
        guard force || lastWeatherFetchAt <= 0 || (uptime - lastWeatherFetchAt) >= interval else { return }

        let gcj = CoordinateTransform.wgs84ToGCJ02(wgs84)
        let needRegeo = cachedAdcode == nil
            || lastRegeoCoord.map { CoordinateTransform.distanceMeters(from: $0, to: gcj) >= AmapWeatherService.regeoMoveThresholdMeters } ?? true

        isFetchingWeather = true
        lastWeatherFetchAt = uptime
        let prevState = weatherState
        let existingAdcode = cachedAdcode

        Task { [weak self] in
            guard let self else { return }
            defer { self.isFetchingWeather = false }

            var adcode = existingAdcode
            if needRegeo {
                if let resolved = await self.weatherService.fetchAdcode(gcj02: gcj, apiKey: key) {
                    adcode = resolved
                    self.cachedAdcode = resolved
                    self.lastRegeoCoord = gcj
                }
            }
            guard let finalAdcode = adcode else {
                self.lastWeatherFetchSucceeded = false
                return
            }
            let (live, forecast) = await self.weatherService.fetchWeather(adcode: finalAdcode, apiKey: key)
            guard live != nil || forecast != nil else {
                self.lastWeatherFetchSucceeded = false
                return
            }
            let nowUptime = ProcessInfo.processInfo.systemUptime
            let next = AmapWeatherService.buildHUDState(
                live: live,
                forecast: forecast,
                previous: prevState,
                nowUptime: nowUptime
            )
            self.weatherState = next
            self.lastWeatherFetchSucceeded = true
            if next.rainAlertActive && next.alertText != prevState.alertText {
                self.appendLog("高德天气提醒：\(next.alertText)")
            }
        }
    }

    // MARK: - Persistence & Logging

    private func saveSettings() {
        if let data = try? JSONEncoder().encode(settings) {
            defaults.set(data, forKey: settingsKey)
        }
    }

    private func recordRecentDestination(_ item: RecentDestination) {
        var list = recentDestinations.filter { $0.name != item.name }
        list.insert(item, at: 0)
        recentDestinations = Array(list.prefix(10))
        if let data = try? JSONEncoder().encode(recentDestinations) {
            defaults.set(data, forKey: recentsKey)
        }
    }

    // MARK: - Diagnostics & Export

    func appendLog(_ message: String) {
        recordDiagnostic(level: .info, category: .system, code: "EVENT", message: message)
    }

    func recordDiagnostic(
        level: DiagnosticLevel = .info,
        category: DiagnosticCategory,
        code: String,
        message: String,
        metadata: [String: String] = [:]
    ) {
        diagnosticStore.record(
            level: level,
            category: category,
            code: code,
            message: message,
            metadata: metadata
        )
        let count = diagnosticStore.entryCount
        if diagnosticEntryCount != count {
            diagnosticEntryCount = count
        }
        if level >= .warn {
            refreshDiagnosticBadge()
        }
    }

    private func recordAmapSuccess(code: String, message: String) {
        amapRequestSuccessCount += 1
        amapLastErrorCode = nil
        amapLastErrorMessage = nil
        recordDiagnostic(level: .info, category: .nav, code: code, message: message)
        refreshDiagnosticBadge()
    }

    private func recordAmapFailure(_ error: Error, action: String) {
        amapRequestFailCount += 1
        if case let AmapError.apiError(code, msg) = error {
            amapLastErrorCode = code
            amapLastErrorMessage = msg
            recordDiagnostic(
                level: .error,
                category: .nav,
                code: "AMAP_\(code)",
                message: "\(action)失败：\(error.localizedDescription)",
                metadata: ["infocode": code]
            )
        } else if case let AmapError.httpStatus(status) = error {
            amapLastErrorCode = "HTTP_\(status)"
            amapLastErrorMessage = "HTTP \(status)"
            recordDiagnostic(
                level: .error,
                category: .nav,
                code: "AMAP_HTTP_\(status)",
                message: "\(action)返回 HTTP \(status)"
            )
        } else {
            amapLastErrorCode = "NET"
            amapLastErrorMessage = error.localizedDescription
            recordDiagnostic(
                level: .warn,
                category: .nav,
                code: "AMAP_NET",
                message: "\(action)网络受阻：\(error.localizedDescription)"
            )
        }
        refreshDiagnosticBadge()
    }

    func currentHealthSnapshot() -> DiagnosticHealthSnapshot {
        var snap = DiagnosticHealthSnapshot()
        let info = Bundle.main.infoDictionary
        snap.appVersion = info?["CFBundleShortVersionString"] as? String ?? "1.2.1"
        snap.buildNumber = info?["CFBundleVersion"] as? String ?? "19"
        snap.deviceModel = UIDevice.current.model
        snap.osVersion = "\(UIDevice.current.systemName) \(UIDevice.current.systemVersion)"
        snap.screenSizeTitle = settings.screenSize.title
        snap.themeTitle = "\(settings.themeStyle.title) (\(settings.themeStyle.englishTag))"
        snap.currentThemeId = settings.themeStyle.rawValue
        snap.mockModeEnabled = settings.mockModeEnabled

        // 投屏链路
        snap.isCasting = castTelemetry.isCasting
        snap.castStatusText = castTelemetry.statusText
        snap.instrumentConnected = castTelemetry.instrumentConnected
        snap.localWiFiIP = NetworkInterfaceDiscovery.wifiIPv4Address() ?? castTelemetry.localWiFiIP
        snap.targetIP = settings.targetIP
        snap.targetFPS = settings.effectiveFPS
        snap.actualFPS = castTelemetry.actualFPS
        snap.framePipelineMs = castTelemetry.framePipelineMs
        snap.rttMilliseconds = castTelemetry.rttMilliseconds
        snap.sentFrames = castTelemetry.sentFrames
        snap.encoderErrorCount = castTelemetry.encoderErrorCount
        snap.congestionLevel = castTelemetry.congestionLevel
        snap.effectiveBitrateKbps = castTelemetry.effectiveBitrateKbps
        snap.portOccupiedWarning = castTelemetry.portOccupiedWarning
        snap.avgPreviewRenderMs = avgPreviewRenderMs
        snap.renderAnomalyCount = renderAnomalyCount
        snap.lastRenderAnomaly = lastRenderAnomaly

        // 彦阳保护板
        snap.bmsPhase = bmsManager.phase.rawValue
        snap.bmsBoundName = bmsManager.boundDeviceName
        snap.bmsActiveChannel = bmsManager.activeChannelDescription
        snap.bmsProtocolName = bmsManager.activeProtocolName
        snap.bmsPacketsReceived = bmsManager.packetsReceivedCount
        snap.bmsCRCErrorCount = bmsManager.crcErrorCount
        let activeBMS = settings.mockModeEnabled ? latestMockReading : bmsManager.freshReading
        snap.bmsHasAlarm = activeBMS?.hasAlarm ?? false
        snap.bmsAlarmSummary = activeBMS?.alarmSummary
        snap.bmsLastValidAgeSeconds = bmsManager.lastValidAgeSeconds
        snap.bmsVoltageVolts = activeBMS?.voltage
        snap.bmsCurrentAmps = activeBMS?.current
        snap.bmsPowerWatts = activeBMS?.power
        snap.bmsSocPercent = activeBMS?.soc
        snap.bmsDirectionMode = settings.bmsCurrentPolarity.title
        snap.bmsRecentHexFrames = bmsManager.recentRawHexFrames

        // 高德导航（直接读取内存缓存 Key，避免每 2 秒体检打主线程 Keychain IPC）
        let storedKey = cachedAmapKey
        snap.amapKeyConfigured = !storedKey.isEmpty
        snap.amapKeyMasked = DiagnosticDoctor.maskKey(storedKey)
        snap.amapKeyStatus = amapKeyStatus
        snap.amapRequestSuccessCount = amapRequestSuccessCount
        snap.amapRequestFailCount = amapRequestFailCount
        snap.amapLastErrorCode = amapLastErrorCode
        snap.amapLastErrorMessage = amapLastErrorMessage
        snap.isNavigating = isNavigating

        // 九号车辆蓝牙 V2
        snap.vehicleBLEConfigured = vehicleBLEManager.credentials?.isConfigured == true
        snap.vehicleBLEStatus = vehicleBLEManager.connectionState.summaryText
        snap.vehicleBLEAuthenticated = vehicleBLEManager.connectionState.isAuthenticated
        snap.vehicleBLEProjectionStatus = vehicleBLEManager.projectionState.statusText
        snap.vehicleBLEHallSpeedKmh = vehicleBLEManager.freshVehicleSpeedKmh
        snap.vehicleBLEHallMultiplier = settings.hallSpeedMultiplier
        snap.vehicleBLEAuthTimeoutHalted = vehicleBLEManager.authTimeoutHalted

        // 定位与惯导
        let telDiag = telemetryManager.diagnosticInfo()
        snap.locationAuthStatus = telDiag.locationAuthStatus
        snap.gpsLocked = telDiag.gpsLocked
        snap.gpsHorizontalAccuracy = telDiag.horizontalAccuracy
        snap.gpsSpeedAccuracy = telDiag.speedAccuracy
        snap.imuActive = telDiag.imuActive
        snap.imuForwardBiasG = telDiag.imuForwardBiasG
        snap.isStationaryLocked = telDiag.isStationaryLocked
        snap.bumpIntensity = telDiag.bumpIntensity
        snap.effectiveLagSec = telDiag.effectiveLagSec
        snap.liveSpeedKmh = metricsStore.metrics.speedKmh
        snap.liveSpeedSource = metricsStore.metrics.sourceBadge.rawValue

        return snap
    }

    func currentFindings() -> [DiagnosticFinding] {
        DiagnosticDoctor.evaluate(snapshot: currentHealthSnapshot())
    }

    func refreshDiagnosticBadge() {
        let count = currentFindings().filter { $0.severity >= .warning }.count
        if diagnosticAlertCount != count {
            diagnosticAlertCount = count
        }
    }

    func buildDiagnosticMarkdown() -> String {
        diagnosticStore.buildMarkdownSummary(snapshot: currentHealthSnapshot())
    }

    private func pruneOldDiagnosticExports(in dir: URL, keepNewest: Int = 6) {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        guard urls.count > keepNewest else { return }
        let sorted = urls.sorted {
            let d0 = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let d1 = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return d0 > d1
        }
        for stale in sorted.dropFirst(keepNewest) {
            try? fm.removeItem(at: stale)
        }
    }

    func exportDiagnosticReportURL() -> URL? {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("NinebotDiagExports", isDirectory: true)
        pruneOldDiagnosticExports(in: dir)
        return try? diagnosticStore.exportFullReportFile(snapshot: currentHealthSnapshot(), directory: dir)
    }

    func exportDiagnosticJSONURL() -> URL? {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("NinebotDiagExports", isDirectory: true)
        pruneOldDiagnosticExports(in: dir)
        return try? diagnosticStore.exportJSONBundleFile(snapshot: currentHealthSnapshot(), directory: dir)
    }

    func clearDiagnosticLogs() {
        diagnosticStore.clear()
        diagnosticEntryCount = 0
        recordDiagnostic(level: .info, category: .system, code: "LOG_CLEARED", message: "已清空历史诊断日志")
    }
}
