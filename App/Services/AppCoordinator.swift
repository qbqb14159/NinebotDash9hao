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
            let shouldPollNitro = settings.nitroConfig.enabled && settings.nitroConfig.mode != .algorithmOnly
            if vehicleBLEManager.nitroPollingEnabled != shouldPollNitro {
                vehicleBLEManager.nitroPollingEnabled = shouldPollNitro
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
            if oldValue.cyclingRouteMode != settings.cyclingRouteMode,
               pendingDestination != nil {
                refreshCandidateRoutesForCurrentMode()
            }
            scheduleImmediateFrameRender()
        }
    }

    @Published var amapKeyInput: String = ""
    @Published var amapKeyStatus: String = "未配置高德 Web 服务 Key"
    @Published var isVerifyingKey: Bool = false

    @Published var searchQuery: String = ""
    @Published var searchResults: [POITip] = []
    @Published var isSearchingPOI: Bool = false
    @Published var recentDestinations: [RecentDestination] = []
    @Published var navStatusBanner: String? = nil
    @Published var isNavigating: Bool = false
    @Published var activeRouteDestinationName: String? = nil
    @Published var pendingDestination: RecentDestination? = nil
    @Published var candidateRoutes: [NavRoute] = []
    @Published var selectedCandidateRouteIndex: Int = 0
    @Published var isLoadingCandidateRoutes: Bool = false

    @Published var castTelemetry = NinebotCastEngine.CastTelemetry()
    @Published var diagnosticAlertCount: Int = 0
    @Published var diagnosticEntryCount: Int = 0
    @Published var availableUpdate: AppReleaseUpdateInfo? = nil
    @Published var dismissedUpdateVersion: String? = nil
    @Published var isCheckingUpdate: Bool = false
    @Published var updateCheckStatusText: String = "尚未检查"
    @Published var weatherState = WeatherHUDState()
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

    let amapService = AmapWebService()
    let appleMapService = AppleMapSnapshotService()
    let weatherService = AmapWeatherService()
    var mapFetchEpoch: UInt64 = 0
    let navEngine = NavigationEngine()
    let castEngine = NinebotCastEngine()
    let previewRenderer = FighterHUDRenderer()
    let mockSimulator = MockRideSimulator()
    let displayAnimator = DisplayTelemetryAnimator()
    let hallCalibrator = HallGPSSpeedCalibrator()
    let nitroEngine = NitroBoostEngine()
    var lastFrameTickUptime: TimeInterval = 0
    var cachedAmapKey: String = ""
    var tripMaxSpeedKmh: Double = 0
    var vehicleTripBaseOffsetKm: Double?
    var isAppInBackground: Bool = false

    let previewRenderQueue = DispatchQueue(label: "com.ninebotfighterhud.preview.render", qos: .userInteractive)
    var isPreviewRenderInFlight = false

    let defaults = UserDefaults.standard
    let settingsKey = "ninebot.fighterhud.settings.v1"
    let migratedBatteryKey = "ninebot.fighterhud.migrated_v031_battery_54v90ah"
    let recentsKey = "ninebot.fighterhud.recents.v1"

    var frameTimer: DispatchSourceTimer?
    var peakTracker = YYBMSPeakTracker()
    var latestMockReading: YYBMSReading?
    var lastMetricsPublishedAt: TimeInterval = 0
    var lastPreviewRenderedAt: TimeInterval = 0
    var lastMapFetchLocation: GeoCoordinate?
    var lastMapFetchAt: TimeInterval = 0
    var isFetchingMap = false
    var isRerouting = false
    let animStartUptime = ProcessInfo.processInfo.systemUptime
    var lastHealthAuditAt: TimeInterval = 0
    var avgPreviewRenderMs: Double = 0
    var amapRequestSuccessCount: Int = 0
    var amapRequestFailCount: Int = 0
    var amapLastErrorCode: String?
    var amapLastErrorMessage: String?
    var lastWeatherFetchAt: TimeInterval = 0
    var lastWeatherFetchSucceeded: Bool = false
    var lastRegeoCoord: GeoCoordinate?
    var cachedAdcode: String?
    var isFetchingWeather: Bool = false
    var mockRainPreviewSinceUptime: TimeInterval = 0
    var renderAnomalyCount: Int = 0
    var lastRenderAnomaly: String?
    var lastRenderAnomalyLogAt: TimeInterval = 0
    var lastBMSTelemetryLogAt: TimeInterval = 0
    var powerHistoryWatts: [Int] = []
    var lastPowerSampleAt: TimeInterval = 0
    var gaugeSweepStartUptime: TimeInterval = 0
    var currentSchedulerIntervalMs: Int = 33
    var isNormalizingSettings = false
    var navSessionID: UInt64 = 0
    var activeSearchTask: Task<Void, Never>?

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
        vehicleBLEManager.nitroPollingEnabled = settings.nitroConfig.enabled && settings.nitroConfig.mode != .algorithmOnly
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

        let currentAppVer = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.6.0"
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


    // MARK: - Setup

    func setupCallbacks() {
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
    var desiredSchedulerIntervalMs: Int {
        (castTelemetry.isCasting && settings.effectiveFPS >= 25) ? 16 : 33
    }

    func startFrameScheduler() {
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

    func restartFrameSchedulerForCurrentCadence() {
        if frameTimer != nil {
            startFrameScheduler()
        }
    }

    func triggerGaugeSweep() {
        gaugeSweepStartUptime = ProcessInfo.processInfo.systemUptime
    }

    func stopFrameScheduler() {
        frameTimer?.cancel()
        frameTimer = nil
    }

    func scheduleImmediateFrameRender() {
        onFrameTick(forceMetrics: true)
    }

    func onFrameTick(forceMetrics: Bool) {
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
        let freshNos = vehicleBLEManager.freshFactoryNos
        state.nitroState = nitroEngine.step(
            uptime: uptime,
            config: settings.nitroConfig,
            speedKmh: state.speedKmh,
            powerWatts: state.powerWatts,
            voltageVolts: state.voltageVolts,
            nominalVoltage: Int(settings.batteryNominalVoltage.rounded()),
            longitudinalG: state.longitudinalG,
            bleConnected: vehicleBLEManager.connectionState.isAuthenticated,
            factoryNosPercent: freshNos?.reading.percent,
            factoryNosOpen: freshNos?.reading.isOpen,
            factoryNosUpdatedUptime: freshNos?.updatedUptime,
            isSimulated: settings.mockModeEnabled,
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

    func handleMockModeToggle() {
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

    deinit {
        frameTimer?.cancel()
    }
}
