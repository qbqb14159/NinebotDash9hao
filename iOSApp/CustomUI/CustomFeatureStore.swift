// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

#if os(iOS)
import Combine
import CoreGraphics
import Foundation
import SwiftUI

/// Fork 独立增量功能状态中心（与上游 DashboardController 解耦，最大化减少 rebase 冲突）：
/// 1. 霍尔/GPS 速度自动校准与手动倍率
/// 2. 高清高德 scale=2 瓦片 / Apple Maps / 原版高德静态图 切换
final class CustomFeatureStore: ObservableObject, @unchecked Sendable {
    static let shared = CustomFeatureStore()

    private enum Keys {
        static let hallMultiplier = "custom.hallSpeedMultiplier"
        static let hallAutoCalibrate = "custom.hallAutoCalibrateEnabled"
        static let hallLeadEnabled = "custom.hallLeadCompensationEnabled"
        static let hallLeadSeconds = "custom.hallLeadSeconds"
        static let mapTileProvider = "custom.mapTileProvider"
        static let dashboardLightMode = "custom.dashboardLightModeEnabled"
        static let powerWaveformOverlay = "custom.powerWaveformOverlayEnabled"
        static let safetyGuardianEnabled = "custom.safetyGuardianEnabled"
        static let safetyCellDeltaMv = "custom.safetyCellDeltaThresholdMv"
        static let safetyCellTempC = "custom.safetyCellTempThresholdC"
        static let safetyMosTempC = "custom.safetyMosTempThresholdC"
        static let safetyTireLowBar = "custom.safetyTireLowBar"
        static let safetyTireHighBar = "custom.safetyTireHighBar"
        static let autoStopOnPowerOff = "custom.autoStopOnPowerOffEnabled"
    }

    struct LiveCalibrationParams: Sendable {
        let multiplier: Double
        let leadEnabled: Bool
        let leadSeconds: Double
        let autoEnabled: Bool
    }

    private let lock = NSLock()
    private var _params: LiveCalibrationParams
    private var _mapProvider: MapTileProviderMode
    private let calibrator = HallGPSSpeedCalibrator()
    private let amapHDFetcher = AmapHDTileFetcher()
    private let appleMapProvider = AppleMapTileProvider()
    private weak var boundTileProcessor: DarkMapTileProcessor?
    private weak var boundController: DashboardController?
    private var controllerCancellables: Set<AnyCancellable> = []
    private var powerOffWatchdogTimer: AnyCancellable?

    @Published var hallSpeedMultiplier: Double {
        didSet {
            let clamped = HallGPSSpeedCalibrator.clampMultiplier(hallSpeedMultiplier)
            if clamped != hallSpeedMultiplier {
                hallSpeedMultiplier = clamped
                return
            }
            UserDefaults.standard.set(clamped, forKey: Keys.hallMultiplier)
            syncLockedParams()
            calibrator.resetWindow()
        }
    }

    @Published var hallAutoCalibrateEnabled: Bool {
        didSet {
            UserDefaults.standard.set(hallAutoCalibrateEnabled, forKey: Keys.hallAutoCalibrate)
            syncLockedParams()
            if !hallAutoCalibrateEnabled {
                calibrator.resetWindow()
            }
        }
    }

    @Published var hallLeadCompensationEnabled: Bool {
        didSet {
            UserDefaults.standard.set(hallLeadCompensationEnabled, forKey: Keys.hallLeadEnabled)
            syncLockedParams()
        }
    }

    @Published var hallLeadSeconds: Double {
        didSet {
            let clamped = min(HallGPSSpeedCalibrator.maxLeadSeconds, max(0.0, hallLeadSeconds))
            if clamped != hallLeadSeconds {
                hallLeadSeconds = clamped
                return
            }
            UserDefaults.standard.set(clamped, forKey: Keys.hallLeadSeconds)
            syncLockedParams()
        }
    }

    @Published var mapTileProvider: MapTileProviderMode {
        didSet {
            UserDefaults.standard.set(mapTileProvider.rawValue, forKey: Keys.mapTileProvider)
            lock.withLock { _mapProvider = mapTileProvider }
            applyTileProcessorBinding()
            boundTileProcessor?.clearCache()
        }
    }

    @Published var dashboardLightModeEnabled: Bool {
        didSet {
            UserDefaults.standard.set(dashboardLightModeEnabled, forKey: Keys.dashboardLightMode)
            GlobalDashboardLightMode.isEnabled = dashboardLightModeEnabled
        }
    }

    @Published var powerWaveformOverlayEnabled: Bool {
        didSet {
            UserDefaults.standard.set(powerWaveformOverlayEnabled, forKey: Keys.powerWaveformOverlay)
            GlobalPowerWaveformOverlay.isEnabled = powerWaveformOverlayEnabled
        }
    }

    @Published var safetyGuardianEnabled: Bool {
        didSet {
            UserDefaults.standard.set(safetyGuardianEnabled, forKey: Keys.safetyGuardianEnabled)
            syncSafetyGuardianConfig()
        }
    }

    @Published var safetyCellDeltaThresholdMv: Int {
        didSet {
            let clamped = min(300, max(20, safetyCellDeltaThresholdMv))
            if clamped != safetyCellDeltaThresholdMv {
                safetyCellDeltaThresholdMv = clamped
                return
            }
            UserDefaults.standard.set(clamped, forKey: Keys.safetyCellDeltaMv)
            syncSafetyGuardianConfig()
        }
    }

    @Published var safetyCellTempThresholdC: Double {
        didSet {
            let clamped = min(85.0, max(35.0, safetyCellTempThresholdC))
            if clamped != safetyCellTempThresholdC {
                safetyCellTempThresholdC = clamped
                return
            }
            UserDefaults.standard.set(clamped, forKey: Keys.safetyCellTempC)
            syncSafetyGuardianConfig()
        }
    }

    @Published var safetyMosTempThresholdC: Double {
        didSet {
            let clamped = min(110.0, max(45.0, safetyMosTempThresholdC))
            if clamped != safetyMosTempThresholdC {
                safetyMosTempThresholdC = clamped
                return
            }
            UserDefaults.standard.set(clamped, forKey: Keys.safetyMosTempC)
            syncSafetyGuardianConfig()
        }
    }

    @Published var safetyTireLowBar: Double {
        didSet {
            let clamped = min(2.5, max(1.0, safetyTireLowBar))
            if clamped != safetyTireLowBar {
                safetyTireLowBar = clamped
                return
            }
            UserDefaults.standard.set(clamped, forKey: Keys.safetyTireLowBar)
            syncSafetyGuardianConfig()
        }
    }

    @Published var safetyTireHighBar: Double {
        didSet {
            let clamped = min(4.5, max(2.4, safetyTireHighBar))
            if clamped != safetyTireHighBar {
                safetyTireHighBar = clamped
                return
            }
            UserDefaults.standard.set(clamped, forKey: Keys.safetyTireHighBar)
            syncSafetyGuardianConfig()
        }
    }

    @Published var autoStopOnPowerOffEnabled: Bool {
        didSet {
            UserDefaults.standard.set(autoStopOnPowerOffEnabled, forKey: Keys.autoStopOnPowerOff)
            syncRideSessionConfig()
        }
    }

    @Published var lastAutoArchivedTrip: CustomTripArchiveSummary?
    @Published var recordedTrips: [RecordedTrip] = []
    @Published var pendingCalibrationSuggestion: HallGPSSpeedCalibrator.CalibrationSuggestion?
    private var wasStreamingToNinebot: Bool = false

    private init() {
        let ud = UserDefaults.standard
        let savedMult = ud.object(forKey: Keys.hallMultiplier) != nil
            ? HallGPSSpeedCalibrator.clampMultiplier(ud.double(forKey: Keys.hallMultiplier))
            : 1.0
        let savedAuto = ud.object(forKey: Keys.hallAutoCalibrate) != nil
            ? ud.bool(forKey: Keys.hallAutoCalibrate)
            : true
        let savedLead = ud.bool(forKey: Keys.hallLeadEnabled)
        let savedLeadSec = ud.object(forKey: Keys.hallLeadSeconds) != nil
            ? min(HallGPSSpeedCalibrator.maxLeadSeconds, max(0.0, ud.double(forKey: Keys.hallLeadSeconds)))
            : 0.16
        let savedProvider = ud.string(forKey: Keys.mapTileProvider)
            .flatMap(MapTileProviderMode.init(rawValue:)) ?? .amapHD
        let savedLightMode = ud.bool(forKey: Keys.dashboardLightMode)
        let savedPowerWaveform = ud.bool(forKey: Keys.powerWaveformOverlay)
        let savedSafetyEnabled = ud.object(forKey: Keys.safetyGuardianEnabled) != nil
            ? ud.bool(forKey: Keys.safetyGuardianEnabled)
            : true
        let savedCellDelta = ud.object(forKey: Keys.safetyCellDeltaMv) != nil
            ? min(300, max(20, ud.integer(forKey: Keys.safetyCellDeltaMv)))
            : 50
        let savedCellTemp = ud.object(forKey: Keys.safetyCellTempC) != nil
            ? min(85.0, max(35.0, ud.double(forKey: Keys.safetyCellTempC)))
            : 55.0
        let savedMosTemp = ud.object(forKey: Keys.safetyMosTempC) != nil
            ? min(110.0, max(45.0, ud.double(forKey: Keys.safetyMosTempC)))
            : 75.0
        let savedTireLow = ud.object(forKey: Keys.safetyTireLowBar) != nil
            ? min(2.5, max(1.0, ud.double(forKey: Keys.safetyTireLowBar)))
            : 1.8
        let savedTireHigh = ud.object(forKey: Keys.safetyTireHighBar) != nil
            ? min(4.5, max(2.4, ud.double(forKey: Keys.safetyTireHighBar)))
            : 3.2
        let savedAutoStop = ud.object(forKey: Keys.autoStopOnPowerOff) != nil
            ? ud.bool(forKey: Keys.autoStopOnPowerOff)
            : true

        self._params = LiveCalibrationParams(
            multiplier: savedMult,
            leadEnabled: savedLead,
            leadSeconds: savedLeadSec,
            autoEnabled: savedAuto
        )
        self._mapProvider = savedProvider
        self.hallSpeedMultiplier = savedMult
        self.hallAutoCalibrateEnabled = savedAuto
        self.hallLeadCompensationEnabled = savedLead
        self.hallLeadSeconds = savedLeadSec
        self.mapTileProvider = savedProvider
        self.dashboardLightModeEnabled = savedLightMode
        GlobalDashboardLightMode.isEnabled = savedLightMode
        self.powerWaveformOverlayEnabled = savedPowerWaveform
        GlobalPowerWaveformOverlay.isEnabled = savedPowerWaveform
        self.safetyGuardianEnabled = savedSafetyEnabled
        self.safetyCellDeltaThresholdMv = savedCellDelta
        self.safetyCellTempThresholdC = savedCellTemp
        self.safetyMosTempThresholdC = savedMosTemp
        self.safetyTireLowBar = savedTireLow
        self.safetyTireHighBar = savedTireHigh
        self.autoStopOnPowerOffEnabled = savedAutoStop
        self.recordedTrips = TripRecorderStore.shared.loadAll()
        syncSafetyGuardianConfig()
        syncRideSessionConfig()
    }

    private func syncSafetyGuardianConfig() {
        var cfg = GlobalSafetyGuardian.config
        cfg.isEnabled = safetyGuardianEnabled
        cfg.cellDeltaThresholdMv = safetyCellDeltaThresholdMv
        cfg.cellTempThresholdC = safetyCellTempThresholdC
        cfg.mosTempThresholdC = safetyMosTempThresholdC
        cfg.tireLowBar = safetyTireLowBar
        cfg.tireHighBar = safetyTireHighBar
        GlobalSafetyGuardian.config = cfg
    }

    private func syncRideSessionConfig() {
        var cfg = CustomRideSessionHub.shared.config
        cfg.autoStopOnPowerOffEnabled = autoStopOnPowerOffEnabled
        CustomRideSessionHub.shared.config = cfg
    }

    /// 单向观察上游 `DashboardController` 的已发布遥测与连接态（零侵入上游 Core/Controller）：
    /// - 同步彦阳 YYBMS 实时数据到 `CustomRideSessionHub`（供 #2 安全告警条与 #4 动态续航使用）
    /// - 监听九号原车 BLE 断连或熄火状态，执行 #10 熄火 5 秒防抖停流与行程归档（绝不做上车自动拉起投屏）
    @MainActor
    func bind(controller: DashboardController) {
        if boundController === controller { return }
        boundController = controller
        controllerCancellables.removeAll()
        powerOffWatchdogTimer?.cancel()

        // 零冲突静默预装私有 FluxVM .ndtheme 主题包
        let preinstallReport = CustomPreinstalledThemeInstaller.installBundledIfNeeded(into: controller.hotThemeStore)
        if preinstallReport.didChange {
            controller.refreshInstalledHotThemesList()
        }

        controller.$bmsTelemetry
            .combineLatest(controller.$bmsState)
            .sink { telemetry, state in
                CustomRideSessionHub.shared.updateBMSTelemetry(
                    telemetry,
                    connected: state.isConnected
                )
            }
            .store(in: &controllerCancellables)

        controller.$bleState
            .combineLatest(controller.$bleTelemetry, controller.$isStreamingToNinebot, controller.$isDemoMode)
            .sink { [weak self, weak controller] bleState, bleTel, isStreaming, isDemo in
                guard let self, let controller else { return }
                Task { @MainActor in
                    if self.wasStreamingToNinebot && !isStreaming && !isDemo {
                        self.archiveCurrentRideNow(reason: "stop_stream")
                    }
                    self.wasStreamingToNinebot = isStreaming
                    self.evaluatePowerOffAutoStop(
                        controller: controller,
                        isStreaming: isStreaming,
                        bleConnected: bleState.isConnected,
                        vehicleMainPowerOn: bleTel.effectiveVehiclePoweredOn,
                        isSimulated: isDemo
                    )
                }
            }
            .store(in: &controllerCancellables)

        // 1 Hz watchdog to complete the 5-second debounce even when no new BLE events arrive after disconnect.
        powerOffWatchdogTimer = Timer.publish(every: 1.0, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self, weak controller] _ in
                guard let self, let controller else { return }
                guard CustomRideSessionHub.shared.isPowerOffCountdownActive else { return }
                Task { @MainActor in
                    self.evaluatePowerOffAutoStop(
                        controller: controller,
                        isStreaming: controller.isStreamingToNinebot,
                        bleConnected: controller.bleState.isConnected,
                        vehicleMainPowerOn: controller.bleTelemetry.effectiveVehiclePoweredOn,
                        isSimulated: controller.isDemoMode
                    )
                }
            }
    }

    @MainActor
    private func evaluatePowerOffAutoStop(
        controller: DashboardController,
        isStreaming: Bool,
        bleConnected: Bool,
        vehicleMainPowerOn: Bool?,
        isSimulated: Bool
    ) {
        let now = Date().timeIntervalSince1970
        guard let action = CustomRideSessionHub.shared.evaluatePowerOffAutoStop(
            isStreaming: isStreaming,
            bleConnected: bleConnected,
            vehicleMainPowerOn: vehicleMainPowerOn,
            isSimulated: isSimulated,
            at: now
        ) else {
            return
        }

        if action.shouldStopStreaming && controller.isStreamingToNinebot {
            controller.stopNinebotStreaming(
                sendBLEStop: true,
                recordManualStop: false,
                fromDashboardExit: false
            )
            controller.appendLog(
                "检测到\(action.reason.displayText)已持续 5 秒，已自动停止投屏并归档本趟骑行",
                category: "CUSTOM"
            )
        } else if action.archivedTrip != nil {
            controller.appendLog(
                "检测到\(action.reason.displayText)已持续 5 秒，已自动归档本趟骑行",
                category: "CUSTOM"
            )
        }

        if let recorded = action.recordedTrip {
            lastAutoArchivedTrip = recorded.summary
            persistRecordedTrip(recorded)
        } else if let archived = action.archivedTrip {
            lastAutoArchivedTrip = archived
            persistRecordedTrip(RecordedTrip(summary: archived, trackPoints: []))
        }
    }

    func reloadRecordedTrips() {
        let loaded = TripRecorderStore.shared.loadAll()
        if Thread.isMainThread {
            recordedTrips = loaded
        } else {
            DispatchQueue.main.async { [weak self] in
                self?.recordedTrips = loaded
            }
        }
    }

    @discardableResult
    func archiveCurrentRideNow(reason: String = "manual") -> RecordedTrip? {
        guard let recorded = CustomRideSessionHub.shared.finalizeAndArchiveRecordedTrip(reason: reason) else {
            return nil
        }
        persistRecordedTrip(recorded)
        return recorded
    }

    func deleteRecordedTrip(id: String) {
        try? TripRecorderStore.shared.delete(tripId: id)
        reloadRecordedTrips()
    }

    private func persistRecordedTrip(_ trip: RecordedTrip) {
        do {
            _ = try TripRecorderStore.shared.save(trip)
            reloadRecordedTrips()
        } catch {
            // Non-fatal: keep in-memory archive list intact
        }
    }

    private func syncLockedParams() {
        lock.withLock {
            _params = LiveCalibrationParams(
                multiplier: hallSpeedMultiplier,
                leadEnabled: hallLeadCompensationEnabled,
                leadSeconds: hallLeadSeconds,
                autoEnabled: hallAutoCalibrateEnabled
            )
        }
    }

    /// 供高频渲染/遥测线程无锁争用快速读取当前速度校准参数
    func liveCalibrationParams() -> LiveCalibrationParams {
        lock.withLock { _params }
    }

    /// 供高频遥测线程计算可选的 IMU 加速超前补偿（km/h）
    func computeNinebotLeadDeltaKmh(rawHallSpeedKmh: Double?, longitudinalG: Double) -> Double {
        let p = liveCalibrationParams()
        guard p.leadEnabled, let raw = rawHallSpeedKmh else { return 0.0 }
        let calWithLead = HallGPSSpeedCalibrator.calibratedDisplaySpeed(
            rawHallSpeedKmh: raw,
            multiplier: p.multiplier,
            longitudinalG: longitudinalG,
            bumpIntensity: 0,
            leadCompensationEnabled: true,
            leadSeconds: p.leadSeconds
        )
        let base = max(0.0, raw) * p.multiplier
        return calWithLead - base
    }

    /// 绑定上游 `DarkMapTileProcessor`，注入高清高德 / Apple Maps 切换器
    func bind(tileProcessor: DarkMapTileProcessor) {
        boundTileProcessor = tileProcessor
        applyTileProcessorBinding()
    }

    private func applyTileProcessorBinding() {
        guard let processor = boundTileProcessor else { return }
        let mode = lock.withLock { _mapProvider }
        switch mode {
        case .amapStatic:
            processor.allowKeylessCustomTile = false
            processor.customTileFetcher = nil
        case .amapHD:
            processor.allowKeylessCustomTile = true
            let hd = amapHDFetcher
            processor.customTileFetcher = { cell, sizePx, styleMode in
                await hd.fetchHDTile(cell: cell, sizePx: sizePx, styleMode: styleMode)
            }
        case .appleMaps:
            processor.allowKeylessCustomTile = true
            let apple = appleMapProvider
            let hdFallback = amapHDFetcher
            processor.customTileFetcher = { cell, sizePx, styleMode in
                if let img = await apple.fetchAppleTile(cell: cell, sizePx: sizePx, styleMode: styleMode) {
                    return img
                }
                return await hdFallback.fetchHDTile(cell: cell, sizePx: sizePx, styleMode: styleMode)
            }
        }
    }

    /// 喂入实车原车霍尔车速 + GPS 车速配对样本，检测稳态偏差并弹窗建议校准
    func ingestLiveCalibrationSample(
        uptime: TimeInterval,
        rawHallSpeedKmh: Double?,
        hallAgeSeconds: TimeInterval?,
        baseGpsSnapshot: TelemetrySnapshot
    ) {
        let p = liveCalibrationParams()
        guard p.autoEnabled,
              let rawHall = rawHallSpeedKmh,
              let hallAge = hallAgeSeconds else {
            return
        }
        let sample = HallGPSSpeedCalibrator.PairedSample(
            uptime: uptime,
            rawHallSpeedKmh: rawHall,
            hallAgeSeconds: hallAge,
            gpsSpeedKmh: baseGpsSnapshot.speedKmh,
            gpsLocked: baseGpsSnapshot.hasGPSFix,
            gpsHorizontalAccuracy: baseGpsSnapshot.gpsAccuracyMeters > 0 ? baseGpsSnapshot.gpsAccuracyMeters : nil,
            gpsSpeedAccuracy: nil,
            gpsAgeSeconds: 0.25,
            longitudinalG: baseGpsSnapshot.longitudinalG,
            bumpIntensity: 0
        )
        let suggestion = lock.withLock {
            calibrator.ingest(sample, currentMultiplier: p.multiplier)
        }
        if let suggestion {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.pendingCalibrationSuggestion == nil else { return }
                self.pendingCalibrationSuggestion = suggestion
            }
        }
    }

    func applyCalibrationSuggestion() {
        guard let suggestion = pendingCalibrationSuggestion else { return }
        hallSpeedMultiplier = suggestion.suggestedMultiplier
        lock.withLock {
            calibrator.markApplied(at: ProcessInfo.processInfo.systemUptime)
        }
        pendingCalibrationSuggestion = nil
    }

    func snoozeCalibrationSuggestion() {
        lock.withLock {
            calibrator.snooze(at: ProcessInfo.processInfo.systemUptime)
        }
        pendingCalibrationSuggestion = nil
    }

    func ignoreCalibrationSuggestion() {
        if let suggestion = pendingCalibrationSuggestion {
            lock.withLock {
                calibrator.markIgnored(multiplier: suggestion.suggestedMultiplier, at: ProcessInfo.processInfo.systemUptime)
            }
        }
        pendingCalibrationSuggestion = nil
    }

    func resetCalibrationMultiplier() {
        hallSpeedMultiplier = 1.0
        lock.withLock { calibrator.resetAll() }
        pendingCalibrationSuggestion = nil
    }
}
#endif
