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
        static let odometerFollowHall = "custom.odometerFollowHallMultiplier"
        static let odometerIndependentMultiplier = "custom.odometerIndependentMultiplier"
        static let hallAutoCalibrate = "custom.hallAutoCalibrateEnabled"
        static let hallLeadEnabled = "custom.hallLeadCompensationEnabled"
        static let hallLeadSeconds = "custom.hallLeadSeconds"
        static let mapTileProvider = "custom.mapTileProvider"
        static let dashboardLightMode = "custom.dashboardLightModeEnabled"
        static let powerWaveformOverlay = "custom.powerWaveformOverlayEnabled"
        static let navigationEnergyOverlay = "custom.navigationEnergyOverlayEnabled"
        static let safetyGuardianEnabled = "custom.safetyGuardianEnabled"
        static let safetyCellDeltaMv = "custom.safetyCellDeltaThresholdMv"
        static let safetyCellTempC = "custom.safetyCellTempThresholdC"
        static let safetyMosTempC = "custom.safetyMosTempThresholdC"
        static let safetyTireLowBar = "custom.safetyTireLowBar"
        static let safetyTireHighBar = "custom.safetyTireHighBar"
        static let autoStopOnPowerOff = "custom.autoStopOnPowerOffEnabled"
        static let lastNon25MaxScaleKmh = "custom.last_non25_max_scale_kmh"
        static let deviceNominalVoltages = "custom.deviceNominalVoltages.v1"
        static let deviceBatteryProfiles = "custom.deviceBatteryProfiles.v1"
        static let defaultBatteryProfile = "custom.defaultBatteryProfile.v1"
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
    private var navEnergyBaselineGeneration: UInt64 = 0
    private var lockedNavDestinationName: String? = nil

    @Published var hallSpeedMultiplier: Double {
        didSet {
            let clamped = HallGPSSpeedCalibrator.clampMultiplier(hallSpeedMultiplier)
            if clamped != hallSpeedMultiplier {
                hallSpeedMultiplier = clamped
                return
            }
            UserDefaults.standard.set(clamped, forKey: Keys.hallMultiplier)
            syncLockedParams()
            lock.withLock { calibrator.resetWindow() }
            syncOdometerCalibrationToHub()
        }
    }

    @Published var odometerFollowHallMultiplier: Bool {
        didSet {
            UserDefaults.standard.set(odometerFollowHallMultiplier, forKey: Keys.odometerFollowHall)
            syncOdometerCalibrationToHub()
        }
    }

    @Published var odometerIndependentMultiplier: Double {
        didSet {
            let clamped = OdometerCalibrationConstants.clampMultiplier(odometerIndependentMultiplier)
            if clamped != odometerIndependentMultiplier {
                odometerIndependentMultiplier = clamped
                return
            }
            UserDefaults.standard.set(clamped, forKey: Keys.odometerIndependentMultiplier)
            syncOdometerCalibrationToHub()
        }
    }

    var effectiveOdometerMultiplier: Double {
        OdometerCalibrationConfig(
            followHallSpeedMultiplier: odometerFollowHallMultiplier,
            independentMultiplier: odometerIndependentMultiplier
        ).effectiveMultiplier(hallSpeedMultiplier: hallSpeedMultiplier)
    }

    func resetOdometerMultiplierToDefault() {
        odometerFollowHallMultiplier = false
        odometerIndependentMultiplier = OdometerCalibrationConstants.defaultMultiplier
    }

    func applySuggestedOdometerMultiplier(_ suggested: Double) {
        odometerFollowHallMultiplier = false
        odometerIndependentMultiplier = OdometerCalibrationConstants.clampMultiplier(suggested)
    }

    private func syncOdometerCalibrationToHub() {
        CustomRideSessionHub.shared.updateOdometerCalibrationSetting(
            effectiveMultiplier: effectiveOdometerMultiplier,
            followsHall: odometerFollowHallMultiplier
        )
    }

    @Published var hallAutoCalibrateEnabled: Bool {
        didSet {
            UserDefaults.standard.set(hallAutoCalibrateEnabled, forKey: Keys.hallAutoCalibrate)
            syncLockedParams()
            if !hallAutoCalibrateEnabled {
                lock.withLock { calibrator.resetWindow() }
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

    @Published var navigationEnergyOverlayEnabled: Bool {
        didSet {
            UserDefaults.standard.set(navigationEnergyOverlayEnabled, forKey: Keys.navigationEnergyOverlay)
            GlobalNavigationEnergyOverlay.isEnabled = navigationEnergyOverlayEnabled
        }
    }

    @Published private(set) var cachedNavEnergyBaseline: HistoricalEnergyBaseline = HistoricalEnergyBaseline()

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

    @Published var lastNon25MaxScaleKmh: Double {
        didSet {
            let clamped = Self.clampNon25MaxScaleKmh(lastNon25MaxScaleKmh)
            if clamped != lastNon25MaxScaleKmh {
                lastNon25MaxScaleKmh = clamped
                return
            }
            UserDefaults.standard.set(clamped, forKey: Keys.lastNon25MaxScaleKmh)
        }
    }

    // 用户显式可配置的电池规格（标称电压、化学体系、串数、容量），按稳定设备 UUID 持久化
    @Published var batteryConfigChemistry: BatteryChemistry = .ternaryLithium
    /// 0 表示未手动指定串数（或由 BMS 串数配合化学体系推导）
    @Published var batteryConfigCellCount: Int = 20
    /// 0 表示按串数 + 化学体系确定性推导，非 0 表示显式标称电压（48/60/72/84/96/108V）
    @Published var batteryConfigNominalVoltage: Double = 0.0
    @Published var batteryConfigCapacityAh: Double = 32.0
    @Published var batteryConfigIsUserConfirmed: Bool = false
    @Published private(set) var activeBatteryProfileTarget: CustomBatteryProfileTarget = .globalDefault
    @Published private(set) var activeBatteryProfileDeviceUUID: String? = nil

    @Published var lastAutoArchivedTrip: CustomTripArchiveSummary?
    @Published var recordedTrips: [RecordedTrip] = []
    @Published private(set) var tripsContentRevision: UInt64 = 0
    @Published var recoverableTripDrafts: [RecoverableTripDraft] = []
    @Published var pendingFailedTrips: [PendingRetryTripRecord] = []
    @Published var tripPersistenceErrorBanner: String? = nil
    @Published var pendingCalibrationSuggestion: HallGPSSpeedCalibrator.CalibrationSuggestion?
    private var wasStreamingToNinebot: Bool = false
    private let tripIOQueue = DispatchQueue(label: "com.ninebotdash9hao.trip.store.io", qos: .userInitiated)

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
        let savedLastNon25Scale = ud.object(forKey: Keys.lastNon25MaxScaleKmh) != nil
            ? Self.clampNon25MaxScaleKmh(ud.double(forKey: Keys.lastNon25MaxScaleKmh))
            : 80.0
        let savedNavEnergyOverlay = ud.object(forKey: Keys.navigationEnergyOverlay) != nil
            ? ud.bool(forKey: Keys.navigationEnergyOverlay)
            : true
        let savedOdoFollowHall = ud.object(forKey: Keys.odometerFollowHall) != nil
            ? ud.bool(forKey: Keys.odometerFollowHall)
            : true
        let savedOdoIndepMult = ud.object(forKey: Keys.odometerIndependentMultiplier) != nil
            ? OdometerCalibrationConstants.clampMultiplier(ud.double(forKey: Keys.odometerIndependentMultiplier))
            : OdometerCalibrationConstants.defaultMultiplier

        self._params = LiveCalibrationParams(
            multiplier: savedMult,
            leadEnabled: savedLead,
            leadSeconds: savedLeadSec,
            autoEnabled: savedAuto
        )
        self._mapProvider = savedProvider
        self.hallSpeedMultiplier = savedMult
        self.odometerFollowHallMultiplier = savedOdoFollowHall
        self.odometerIndependentMultiplier = savedOdoIndepMult
        self.hallAutoCalibrateEnabled = savedAuto
        self.hallLeadCompensationEnabled = savedLead
        self.hallLeadSeconds = savedLeadSec
        self.mapTileProvider = savedProvider
        self.dashboardLightModeEnabled = savedLightMode
        GlobalDashboardLightMode.isEnabled = savedLightMode
        self.powerWaveformOverlayEnabled = savedPowerWaveform
        GlobalPowerWaveformOverlay.isEnabled = savedPowerWaveform
        self.navigationEnergyOverlayEnabled = savedNavEnergyOverlay
        GlobalNavigationEnergyOverlay.isEnabled = savedNavEnergyOverlay
        CustomRideSessionHub.shared.updateOdometerCalibrationSetting(
            effectiveMultiplier: OdometerCalibrationConfig(
                followHallSpeedMultiplier: savedOdoFollowHall,
                independentMultiplier: savedOdoIndepMult
            ).effectiveMultiplier(hallSpeedMultiplier: savedMult),
            followsHall: savedOdoFollowHall
        )
        self.safetyGuardianEnabled = savedSafetyEnabled
        self.safetyCellDeltaThresholdMv = savedCellDelta
        self.safetyCellTempThresholdC = savedCellTemp
        self.safetyMosTempThresholdC = savedMosTemp
        self.safetyTireLowBar = savedTireLow
        self.safetyTireHighBar = savedTireHigh
        self.autoStopOnPowerOffEnabled = savedAutoStop
        self.lastNon25MaxScaleKmh = savedLastNon25Scale
        if let savedData = ud.data(forKey: Keys.deviceBatteryProfiles),
           let decoded = try? JSONDecoder().decode([String: CustomBatteryPackProfile].self, from: savedData) {
            CustomRideSessionHub.shared.setPersistedBatteryProfiles(decoded)
        }
        if let defaultData = ud.data(forKey: Keys.defaultBatteryProfile),
           let defaultProfile = try? JSONDecoder().decode(CustomBatteryPackProfile.self, from: defaultData),
           defaultProfile.isUserConfirmed {
            self.batteryConfigChemistry = defaultProfile.chemistry ?? .ternaryLithium
            self.batteryConfigCellCount = defaultProfile.cellCount ?? 0
            self.batteryConfigNominalVoltage = defaultProfile.nominalVoltageV ?? 0.0
            self.batteryConfigCapacityAh = defaultProfile.capacityAh ?? 32.0
            self.batteryConfigIsUserConfirmed = true
            var cfg = CustomRideSessionHub.shared.config
            cfg.defaultBatteryProfile = defaultProfile
            CustomRideSessionHub.shared.config = cfg
        }
        CustomRideSessionHub.shared.setOnDeviceBatteryProfileUpdated { deviceUUID, profile in
            var map: [String: CustomBatteryPackProfile] = {
                guard let data = UserDefaults.standard.data(forKey: Keys.deviceBatteryProfiles),
                      let decoded = try? JSONDecoder().decode([String: CustomBatteryPackProfile].self, from: data) else {
                    return [:]
                }
                return decoded
            }()
            if let profile, profile.isUserConfirmed {
                map[deviceUUID] = profile
            } else {
                map.removeValue(forKey: deviceUUID)
            }
            if let encoded = try? JSONEncoder().encode(map) {
                UserDefaults.standard.set(encoded, forKey: Keys.deviceBatteryProfiles)
            }
        }
        syncSafetyGuardianConfig()
        syncRideSessionConfig()
        setupTripDraftCoordinator()
    }

    private func setupTripDraftCoordinator() {
        let coordinator = TripDraftCoordinator.shared
        coordinator.setOnStateChanged { [weak self] state in
            DispatchQueue.main.async {
                guard let self else { return }
                self.recoverableTripDrafts = state.recoverableDrafts
                self.pendingFailedTrips = state.pendingFailedTrips
                self.tripPersistenceErrorBanner = state.lastErrorMessage
            }
        }
        coordinator.setOnTripSaved { [weak self] savedTrip in
            DispatchQueue.main.async {
                guard let self else { return }
                self.consumeCapturedBatterySnapshotIfEligible(forTripId: savedTrip.id)
                self.lastAutoArchivedTrip = savedTrip.summary
                self.reloadRecordedTrips()
            }
        }
        coordinator.startMonitoring()
        coordinator.performStartupRecoveryAsync { [weak self] _ in
            self?.reloadRecordedTrips()
        }
        Task { @MainActor in
            TripCloudFolderManager.shared.start()
        }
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

        CustomRideSessionHub.shared.updateVehicleBLEBatteryState(
            connected: controller.bleState.isConnected,
            deviceId: controller.connectedVehicleBLEDeviceUUID,
            rawSocPercent: controller.bleState.isConnected ? controller.bleTelemetry.batteryPercent : nil,
            socUpdatedUptime: controller.bleState.isConnected ? controller.bleTelemetry.lastBatteryUpdatedUptime : nil
        )
        syncBatteryProfileTarget(
            onlineBMSDeviceUUID: controller.connectedBMSDeviceUUID,
            onlineVehicleBLEDeviceUUID: controller.connectedVehicleBLEDeviceUUID,
            preferredBMSDeviceUUID: controller.bmsConfig.preferredDeviceID
        )
        refreshNavEnergyBaseline()

        RideV3ExtensionStore.shared.$metadataByTripId
            .dropFirst()
            .debounce(for: .milliseconds(200), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.refreshNavEnergyBaseline()
            }
            .store(in: &controllerCancellables)

        controller.$bleTelemetry
            .combineLatest(controller.$bleState)
            .sink { [weak controller] bleTel, bleState in
                let isConn = bleState.isConnected
                CustomRideSessionHub.shared.updateVehicleBLEBatteryState(
                    connected: isConn,
                    deviceId: isConn ? controller?.connectedVehicleBLEDeviceUUID : nil,
                    rawSocPercent: isConn ? bleTel.batteryPercent : nil,
                    socUpdatedUptime: isConn ? bleTel.lastBatteryUpdatedUptime : nil
                )
            }
            .store(in: &controllerCancellables)

        controller.$bmsState
            .combineLatest(controller.$bleState, controller.$bmsConfig)
            .sink { [weak self, weak controller] _, _, _ in
                Task { @MainActor in
                    guard let self, let controller else { return }
                    CustomRideSessionHub.shared.updateVehicleBLEConnection(
                        connected: controller.bleState.isConnected,
                        deviceId: controller.connectedVehicleBLEDeviceUUID
                    )
                    self.syncBatteryProfileTarget(
                        onlineBMSDeviceUUID: controller.connectedBMSDeviceUUID,
                        onlineVehicleBLEDeviceUUID: controller.connectedVehicleBLEDeviceUUID,
                        preferredBMSDeviceUUID: controller.bmsConfig.preferredDeviceID
                    )
                }
            }
            .store(in: &controllerCancellables)

        controller.$bmsLiveEnvelope
            .compactMap { $0 }
            .sink { [weak self, weak controller] envelope in
                // NAV-11C: Strictly use capture-time envelope deviceUUID & connectionGeneration;
                // NEVER re-read mutable `controller.connectedBMSDeviceUUID` at MainActor delivery time.
                let onlineUUID: String? = envelope.state.isConnected ? envelope.deviceUUID : nil
                self?.syncBatteryProfileTarget(
                    onlineBMSDeviceUUID: onlineUUID,
                    onlineVehicleBLEDeviceUUID: controller?.connectedVehicleBLEDeviceUUID,
                    preferredBMSDeviceUUID: controller?.bmsConfig.preferredDeviceID
                )
                let monotonicUptime = envelope.state.isConnected
                    ? (envelope.telemetry.lastUpdatedUptime ?? envelope.capturedUptime)
                    : envelope.capturedUptime
                CustomRideSessionHub.shared.updateBMSTelemetry(
                    envelope.telemetry,
                    connected: envelope.state.isConnected,
                    at: Date().timeIntervalSince1970,
                    monotonicUptime: monotonicUptime,
                    connectionGeneration: envelope.connectionGeneration,
                    deviceId: onlineUUID
                )
            }
            .store(in: &controllerCancellables)

        controller.$bleState
            .combineLatest(controller.$bleTelemetry, controller.$isStreamingToNinebot, controller.$isDemoMode)
            .sink { [weak self, weak controller] bleState, bleTel, isStreaming, isDemo in
                guard let self, let controller else { return }
                Task { @MainActor in
                    if self.wasStreamingToNinebot && !isStreaming && !isDemo {
                        if CustomRideSessionHub.shared.shouldArchiveOnStopStreaming {
                            self.archiveCurrentRideNow(reason: "stop_streaming")
                        } else if CustomRideSessionHub.shared.isSessionActive {
                            controller.appendLog(
                                "投屏已停止，但检测到本趟行程已连接有效车辆，后台继续记录直至熄火或断连 5 秒后自动归档",
                                category: "CUSTOM"
                            )
                        }
                    }
                    self.wasStreamingToNinebot = isStreaming
                    self.evaluatePowerOffAutoStop(
                        controller: controller,
                        isStreaming: isStreaming,
                        bleConnected: bleState.isConnected,
                        vehicleMainPowerOn: bleTel.effectiveVehiclePoweredOn,
                        isSimulated: isDemo,
                        externalControllerConnected: controller.controllerState.isConnected,
                        bmsConnected: controller.bmsState.isConnected,
                        hasValidVehicleSpeed: bleState.isConnected && bleTel.effectiveVehiclePoweredOn == nil && (bleTel.speedKmh ?? -1.0) >= 0.0
                    )
                }
            }
            .store(in: &controllerCancellables)

        controller.$controllerState
            .combineLatest(controller.$bmsState)
            .sink { [weak self, weak controller] ctrlState, bmsState in
                guard let self, let controller else { return }
                Task { @MainActor in
                    self.evaluatePowerOffAutoStop(
                        controller: controller,
                        isStreaming: controller.isStreamingToNinebot,
                        bleConnected: controller.bleState.isConnected,
                        vehicleMainPowerOn: controller.bleTelemetry.effectiveVehiclePoweredOn,
                        isSimulated: controller.isDemoMode,
                        externalControllerConnected: ctrlState.isConnected,
                        bmsConnected: bmsState.isConnected,
                        hasValidVehicleSpeed: controller.bleState.isConnected && controller.bleTelemetry.effectiveVehiclePoweredOn == nil && (controller.bleTelemetry.speedKmh ?? -1.0) >= 0.0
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
                        isSimulated: controller.isDemoMode,
                        externalControllerConnected: controller.controllerState.isConnected,
                        bmsConnected: controller.bmsState.isConnected,
                        hasValidVehicleSpeed: controller.bleState.isConnected && controller.bleTelemetry.effectiveVehiclePoweredOn == nil && (controller.bleTelemetry.speedKmh ?? -1.0) >= 0.0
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
        isSimulated: Bool,
        externalControllerConnected: Bool = false,
        bmsConnected: Bool = false,
        hasValidVehicleSpeed: Bool = false
    ) {
        let now = Date().timeIntervalSince1970
        guard let action = CustomRideSessionHub.shared.evaluatePowerOffAutoStop(
            isStreaming: isStreaming,
            bleConnected: bleConnected,
            vehicleMainPowerOn: vehicleMainPowerOn,
            isSimulated: isSimulated,
            at: now,
            externalControllerConnected: externalControllerConnected,
            bmsConnected: bmsConnected,
            hasValidVehicleSpeed: hasValidVehicleSpeed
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
        controller.refreshBackgroundRidePolicy()

        if let frozen = action.frozenPacket {
            lastAutoArchivedTrip = frozen.summary
            TripDraftCoordinator.shared.archiveFrozenPacketAsync(frozen) { [weak self] result in
                DispatchQueue.main.async {
                    guard let self else { return }
                    switch result {
                    case .success(let saved):
                        self.consumeCapturedBatterySnapshotIfEligible(forTripId: saved.id)
                        self.lastAutoArchivedTrip = saved.summary
                        self.reloadRecordedTrips()
                    case .failure(let error):
                        self.tripPersistenceErrorBanner = error.userFacingMessage
                    }
                }
            }
        } else if let recorded = action.recordedTrip {
            lastAutoArchivedTrip = recorded.summary
            let fallbackPacket = FrozenTripArchivePacket(
                sessionId: recorded.summary.id,
                summary: recorded.summary,
                tailTrackPoints: recorded.trackPoints.enumerated().map { idx, pt in
                    SequencedTripTrackPoint(seq: idx + 1, point: pt)
                },
                lastFlushedSequence: 0,
                totalTrackPointCount: recorded.trackPoints.count,
                reason: recorded.summary.archiveReason,
                frozenAt: recorded.summary.endedAt
            )
            TripDraftCoordinator.shared.archiveFrozenPacketAsync(fallbackPacket) { [weak self] result in
                DispatchQueue.main.async {
                    guard let self else { return }
                    switch result {
                    case .success(let saved):
                        self.consumeCapturedBatterySnapshotIfEligible(forTripId: saved.id)
                        self.reloadRecordedTrips()
                    case .failure(let error):
                        self.tripPersistenceErrorBanner = error.userFacingMessage
                    }
                }
            }
        } else if let archived = action.archivedTrip {
            lastAutoArchivedTrip = archived
            let fallbackPacket = FrozenTripArchivePacket(
                sessionId: archived.id,
                summary: archived,
                tailTrackPoints: [],
                lastFlushedSequence: 0,
                totalTrackPointCount: 0,
                reason: archived.archiveReason,
                frozenAt: archived.endedAt
            )
            TripDraftCoordinator.shared.archiveFrozenPacketAsync(fallbackPacket) { [weak self] result in
                DispatchQueue.main.async {
                    guard let self else { return }
                    switch result {
                    case .success(let saved):
                        self.consumeCapturedBatterySnapshotIfEligible(forTripId: saved.id)
                        self.reloadRecordedTrips()
                    case .failure(let error):
                        self.tripPersistenceErrorBanner = error.userFacingMessage
                    }
                }
            }
        }
    }

    /// V3-03a/c & DIST-01: Consumes ONLY `tripId`'s own Hub-frozen battery & odometer snapshots on archive success.
    private func consumeCapturedBatterySnapshotIfEligible(forTripId tripId: String) {
        _ = RideV3ExtensionStore.shared.consumeSessionBatterySnapshot(
            sessionId: tripId,
            from: CustomRideSessionHub.shared.batterySnapshotCoordinator
        )
        if let odoSnap = CustomRideSessionHub.shared.consumeFrozenOdometerSnapshot(sessionId: tripId) {
            RideV3ExtensionStore.shared.updateMetadata(for: tripId) { meta in
                // Strictly preserve original immutable snapshot; never overwrite historical record.
                if meta.odometerSnapshot == nil {
                    meta.odometerSnapshot = odoSnap
                }
            }
        }
    }

    func applyReloadedTrips(_ loaded: [RecordedTrip]) {
        recordedTrips = loaded
        tripsContentRevision &+= 1
        refreshNavEnergyBaseline(from: loaded)
    }

    func reloadRecordedTrips() {
        tripIOQueue.async { [weak self] in
            let loaded = TripRecorderStore.shared.loadAll()
            DispatchQueue.main.async {
                self?.applyReloadedTrips(loaded)
            }
        }
    }

    func refreshNavEnergyBaseline(from trips: [RecordedTrip]? = nil, clearStaleImmediately: Bool = false) {
        let startWork = { [weak self] in
            guard let self else { return }
            self.navEnergyBaselineGeneration &+= 1
            let gen = self.navEnergyBaselineGeneration
            let sourceTrips = trips ?? self.recordedTrips
            let activeUUID: String? = self.activeBatteryProfileTarget.isOnline ? self.activeBatteryProfileDeviceUUID : nil
            let meta = RideV3ExtensionStore.shared.metadataByTripId
            if clearStaleImmediately {
                let empty = HistoricalEnergyBaseline()
                self.cachedNavEnergyBaseline = empty
                GlobalNavigationEnergyOverlay.cachedBaseline = empty
            }
            self.tripIOQueue.async { [weak self] in
                let baseline = NavigationEnergyPredictor.buildHistoricalBaseline(
                    trips: sourceTrips,
                    metadataByTripId: meta,
                    activeDeviceUUID: activeUUID
                )
                DispatchQueue.main.async {
                    guard let self, self.navEnergyBaselineGeneration == gen else { return }
                    self.cachedNavEnergyBaseline = baseline
                    GlobalNavigationEnergyOverlay.cachedBaseline = baseline
                }
            }
        }
        if Thread.isMainThread {
            startWork()
        } else {
            DispatchQueue.main.async(execute: startWork)
        }
    }

    @discardableResult
    func archiveCurrentRideNow(reason: String = "manual") -> Bool {
        guard let packet = CustomRideSessionHub.shared.freezeAndDetachActiveSessionForArchive(reason: reason) else {
            return false
        }
        TripDraftCoordinator.shared.archiveFrozenPacketAsync(packet) { [weak self] result in
            DispatchQueue.main.async {
                guard let self else { return }
                switch result {
                case .success(let saved):
                    self.consumeCapturedBatterySnapshotIfEligible(forTripId: saved.id)
                    self.lastAutoArchivedTrip = saved.summary
                    self.reloadRecordedTrips()
                case .failure(let error):
                    self.tripPersistenceErrorBanner = error.userFacingMessage
                }
            }
        }
        return true
    }

    func deleteRecordedTrip(id: String) {
        TripDraftCoordinator.shared.deleteFormalTripAsync(sessionId: id) { [weak self] result in
            DispatchQueue.main.async {
                guard let self else { return }
                switch result {
                case .success(let outcome):
                    if let auxError = outcome.auxiliaryCleanupError {
                        if outcome.tombstonePersisted {
                            self.tripPersistenceErrorBanner = "行程已删除，但辅助缓存清理失败（已记录防恢复删除标记，后续重启或重试将继续补清）：\(auxError.userFacingMessage)"
                        } else {
                            self.tripPersistenceErrorBanner = "删除未完全提交（删除标记未落盘，辅助缓存清理失败，请排查磁盘空间或权限后重试）：\(auxError.userFacingMessage)"
                        }
                    }
                    self.reloadRecordedTrips()
                case .failure(let persistenceError):
                    if self.tripPersistenceErrorBanner?.isEmpty != false {
                        self.tripPersistenceErrorBanner = "删除未提交（原始数据已保留，请排查磁盘空间或权限后重试）：\(persistenceError.userFacingMessage)"
                    }
                }
            }
        }
    }

    func updateRecordedTripNote(
        id: String,
        note: String?,
        completion: ((RecordedTrip?) -> Void)? = nil
    ) {
        tripIOQueue.async { [weak self] in
            do {
                let updated = try TripRecorderStore.shared.updateNote(tripId: id, note: note)
                let reloaded = TripRecorderStore.shared.loadAll()
                DispatchQueue.main.async {
                    self?.applyReloadedTrips(reloaded)
                    completion?(updated)
                }
            } catch {
                let err = TripPersistenceError.classify(error)
                DispatchQueue.main.async {
                    self?.tripPersistenceErrorBanner = "保存备注失败：\(err.userFacingMessage)"
                    completion?(nil)
                }
            }
        }
    }

    func importTripsFromURL(
        _ url: URL,
        allowOverwrite: Bool = false,
        completion: @escaping (TripImportReport) -> Void
    ) {
        tripIOQueue.async { [weak self] in
            let accessed = url.startAccessingSecurityScopedResource()
            defer {
                if accessed {
                    url.stopAccessingSecurityScopedResource()
                }
            }
            let report: TripImportReport
            do {
                let data = try Data(contentsOf: url)
                report = TripArchiveTransfer.importData(
                    data,
                    fileName: url.lastPathComponent,
                    into: TripRecorderStore.shared,
                    allowOverwrite: allowOverwrite,
                    bindingState: TripCloudFolderManager.sharedBindingState,
                    outboxStore: TripCloudFolderManager.sharedOutboxStore
                )
            } catch {
                report = TripImportReport(
                    detectedFormat: "unknown",
                    failedCount: 1,
                    errors: ["读取导入文件失败：\(error.localizedDescription)"]
                )
            }
            let reloaded = TripRecorderStore.shared.loadAll()
            DispatchQueue.main.async {
                self?.applyReloadedTrips(reloaded)
                completion(report)
            }
        }
    }

    func recoverDraft(sessionId: String) {
        TripDraftCoordinator.shared.recoverDraftAsync(sessionId: sessionId) { [weak self] result in
            DispatchQueue.main.async {
                guard let self else { return }
                switch result {
                case .success(let saved):
                    self.consumeCapturedBatterySnapshotIfEligible(forTripId: saved.id)
                    self.lastAutoArchivedTrip = saved.summary
                    self.reloadRecordedTrips()
                case .failure(let error):
                    self.tripPersistenceErrorBanner = error.userFacingMessage
                }
            }
        }
    }

    func discardDraft(sessionId: String, forceDiscardWholeTrip: Bool = false) {
        CustomRideSessionHub.shared.batterySnapshotCoordinator.discardSession(sessionId: sessionId)
        TripDraftCoordinator.shared.discardDraftAsync(
            sessionId: sessionId,
            forceDiscardWholeTrip: forceDiscardWholeTrip
        ) { [weak self] result in
            DispatchQueue.main.async {
                guard let self else { return }
                switch result {
                case .success:
                    self.reloadRecordedTrips()
                case .failure(let error):
                    self.tripPersistenceErrorBanner = "放弃草稿失败：\(error.userFacingMessage)"
                }
            }
        }
    }

    func retryFailedTrip(sessionId: String) {
        TripDraftCoordinator.shared.retryFailedTripAsync(sessionId: sessionId) { [weak self] result in
            DispatchQueue.main.async {
                guard let self else { return }
                switch result {
                case .success(let saved):
                    self.consumeCapturedBatterySnapshotIfEligible(forTripId: saved.id)
                    self.lastAutoArchivedTrip = saved.summary
                    self.reloadRecordedTrips()
                case .failure(let error):
                    self.tripPersistenceErrorBanner = error.userFacingMessage
                }
            }
        }
    }

    func dismissPersistenceError() {
        TripDraftCoordinator.shared.dismissErrorBanner()
        if Thread.isMainThread {
            tripPersistenceErrorBanner = nil
        } else {
            DispatchQueue.main.async { [weak self] in
                self?.tripPersistenceErrorBanner = nil
            }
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
        guard p.leadEnabled,
              let raw = rawHallSpeedKmh,
              raw.isFinite,
              raw >= 0,
              longitudinalG.isFinite else {
            return 0.0
        }
        let calWithLead = HallGPSSpeedCalibrator.calibratedDisplaySpeed(
            rawHallSpeedKmh: raw,
            multiplier: p.multiplier,
            longitudinalG: longitudinalG,
            bumpIntensity: 0,
            leadCompensationEnabled: true,
            leadSeconds: p.leadSeconds
        )
        let base = max(0.0, raw) * p.multiplier
        let delta = calWithLead - base
        return delta.isFinite ? delta : 0.0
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

    /// 使用唯一真源解析当前目标设备，并在目标变化时自动刷新表单（未配置则清零为未确认默认，防止串写）。
    func syncBatteryProfileTarget(
        onlineBMSDeviceUUID: String?,
        onlineVehicleBLEDeviceUUID: String?,
        preferredBMSDeviceUUID: String?
    ) {
        let target = CustomRideSessionHub.resolveBatteryProfileTarget(
            onlineBMSDeviceUUID: onlineBMSDeviceUUID,
            onlineVehicleBLEDeviceUUID: onlineVehicleBLEDeviceUUID,
            preferredBMSDeviceUUID: preferredBMSDeviceUUID
        )
        if activeBatteryProfileTarget != target || activeBatteryProfileDeviceUUID != target.deviceUUID {
            activeBatteryProfileTarget = target
            loadBatteryProfileForDeviceUUID(target.deviceUUID)
            refreshNavEnergyBaseline(clearStaleImmediately: true)
        }
    }

    /// 加载指定稳定设备 UUID 的已确认电池规格。
    /// 切换至未配置的新设备时，必须重置为未确认初始状态，严禁继承上一设备的已确认参数或确认状态。
    func loadBatteryProfileForDeviceUUID(_ deviceUUID: String?) {
        if let deviceUUID, CustomRideSessionHub.isValidStableDeviceUUID(deviceUUID) {
            let normUUID = deviceUUID.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            activeBatteryProfileDeviceUUID = normUUID
            if let profile = CustomRideSessionHub.shared.batteryProfile(forDeviceUUID: normUUID),
               profile.isUserConfirmed {
                batteryConfigChemistry = profile.chemistry ?? .ternaryLithium
                batteryConfigCellCount = profile.cellCount ?? 0
                batteryConfigNominalVoltage = profile.nominalVoltageV ?? 0.0
                batteryConfigCapacityAh = profile.capacityAh ?? 32.0
                batteryConfigIsUserConfirmed = true
            } else {
                // Unconfigured new device: reset cleanly so previous device's confirmed settings never leak.
                batteryConfigChemistry = .ternaryLithium
                batteryConfigCellCount = 0
                batteryConfigNominalVoltage = 0.0
                batteryConfigCapacityAh = 32.0
                batteryConfigIsUserConfirmed = false
            }
            return
        }

        // No online device UUID: show explicit global default if present, otherwise unconfirmed defaults.
        activeBatteryProfileDeviceUUID = nil
        if let defaultProfile = CustomRideSessionHub.shared.config.defaultBatteryProfile,
           defaultProfile.isUserConfirmed {
            batteryConfigChemistry = defaultProfile.chemistry ?? .ternaryLithium
            batteryConfigCellCount = defaultProfile.cellCount ?? 0
            batteryConfigNominalVoltage = defaultProfile.nominalVoltageV ?? 0.0
            batteryConfigCapacityAh = defaultProfile.capacityAh ?? 32.0
            batteryConfigIsUserConfirmed = true
        } else {
            batteryConfigChemistry = .ternaryLithium
            batteryConfigCellCount = 0
            batteryConfigNominalVoltage = 0.0
            batteryConfigCapacityAh = 32.0
            batteryConfigIsUserConfirmed = false
        }
    }

    /// 按解析后的明确目标保存用户确认的电池规格，避免 `.globalDefault` 在任何时序下回退到旧设备 UUID。
    @discardableResult
    func saveUserConfirmedBatteryProfile(forTarget target: CustomBatteryProfileTarget) -> CustomBatteryPackProfile {
        activeBatteryProfileTarget = target
        let profile = CustomBatteryPackProfile(
            nominalVoltageV: batteryConfigNominalVoltage >= 24.0 ? batteryConfigNominalVoltage : nil,
            chemistry: batteryConfigChemistry,
            cellCount: batteryConfigCellCount >= 6 ? batteryConfigCellCount : nil,
            capacityAh: batteryConfigCapacityAh >= 5.0 ? batteryConfigCapacityAh : nil,
            isUserConfirmed: true
        )
        batteryConfigIsUserConfirmed = true

        if let targetUUID = target.deviceUUID, CustomRideSessionHub.isValidStableDeviceUUID(targetUUID) {
            let normUUID = targetUUID.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            activeBatteryProfileDeviceUUID = normUUID
            let isOnlineBMSTarget: Bool
            if case .onlineBMS = target {
                isOnlineBMSTarget = true
            } else {
                isOnlineBMSTarget = false
            }
            _ = CustomRideSessionHub.shared.setUserConfirmedBatteryProfile(
                profile,
                forDeviceUUID: normUUID,
                allowActiveSessionBackfill: isOnlineBMSTarget
            )
            GlobalNavigationEnergyOverlay.bumpContextRevision()
            refreshNavEnergyBaseline(clearStaleImmediately: true)
            return profile
        }

        // Explicit global default target: persist ONLY as global default profile.
        // Never overwrite `cfg.fallbackNominalPackWh` here so unknown/unconfigured UUID devices
        // never inherit global fallback capacity.
        activeBatteryProfileDeviceUUID = nil
        if let encoded = try? JSONEncoder().encode(profile) {
            UserDefaults.standard.set(encoded, forKey: Keys.defaultBatteryProfile)
        }
        var cfg = CustomRideSessionHub.shared.config
        cfg.defaultBatteryProfile = profile
        CustomRideSessionHub.shared.config = cfg
        return profile
    }

    /// 保存用户明确确认的电池规格（标称电压、化学体系、串数、容量）。
    /// - 当提供或存在稳定设备 UUID 时，仅按该 UUID 独立持久化，严禁隐式覆盖全局默认配置。
    /// - 仅当无目标设备 UUID 时，才保存为全局默认确认规格。
    @discardableResult
    func saveUserConfirmedBatteryProfile(forDeviceUUID deviceUUID: String? = nil) -> CustomBatteryPackProfile {
        if let deviceUUID, CustomRideSessionHub.isValidStableDeviceUUID(deviceUUID) {
            let normUUID = deviceUUID.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            if case .onlineBMS(let activeOnline) = activeBatteryProfileTarget, activeOnline == normUUID {
                return saveUserConfirmedBatteryProfile(forTarget: .onlineBMS(normUUID))
            }
            return saveUserConfirmedBatteryProfile(forTarget: .offlinePreferredBMS(normUUID))
        }
        return saveUserConfirmedBatteryProfile(forTarget: activeBatteryProfileTarget)
    }


    /// 喂入实车原车霍尔车速 + 原始 GPS 车速配对样本，检测稳态偏差并弹窗建议校准
    /// 严格传递真实原始 GPS 速度、采样时间戳、真实年龄、速度精度与定位精度，禁止回退至融合车速、硬编码或重复消费。
    func ingestLiveCalibrationSample(
        uptime: TimeInterval,
        rawHallSpeedKmh: Double?,
        hallAgeSeconds: TimeInterval?,
        baseGpsSnapshot: TelemetrySnapshot,
        gpsSample: LocationMotionProvider.LatestGPSSampleMetadata?
    ) {
        let p = liveCalibrationParams()
        guard p.autoEnabled else { return }
        if let rawHall = rawHallSpeedKmh, let hallAge = hallAgeSeconds {
            lock.withLock {
                calibrator.recordRawHallSpeed(
                    uptime: uptime,
                    rawHallSpeedKmh: rawHall,
                    hallAgeSeconds: hallAge
                )
            }
        }
        guard let gpsSample,
              gpsSample.hasValidFix else {
            return
        }
        let trueGpsAge = gpsSample.ageSeconds(atUptime: uptime)
        guard let sample = HallGPSSpeedCalibrator.makeRawGPSPairedSample(
            uptime: uptime,
            rawHallSpeedKmh: rawHallSpeedKmh,
            hallAgeSeconds: hallAgeSeconds,
            rawGPSSpeedKmh: gpsSample.speedKmh,
            gpsLocked: gpsSample.hasValidFix && baseGpsSnapshot.hasGPSFix,
            gpsHorizontalAccuracy: gpsSample.horizontalAccuracyMeters > 0 ? gpsSample.horizontalAccuracyMeters : nil,
            gpsSpeedAccuracy: gpsSample.speedAccuracyMps,
            gpsAgeSeconds: trueGpsAge,
            gpsSampleTimestamp: gpsSample.sampleTimestampSec,
            longitudinalG: baseGpsSnapshot.longitudinalG,
            bumpIntensity: 0
        ) else {
            return
        }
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

    func resetCalibrationSamplingSession() {
        lock.withLock { calibrator.resetSamplingSession() }
    }

    func resetCalibrationMultiplier() {
        hallSpeedMultiplier = 1.0
        lock.withLock { calibrator.resetAll() }
        pendingCalibrationSuggestion = nil
    }

    static func clampNon25MaxScaleKmh(_ value: Double) -> Double {
        guard value.isFinite else { return 80.0 }
        return min(160.0, max(60.0, value))
    }

    func rememberNon25MaxScaleKmh(_ scale: Double) {
        guard scale != 25.0, scale.isFinite else { return }
        lastNon25MaxScaleKmh = Self.clampNon25MaxScaleKmh(scale)
    }

    func toggled25ModeScale(currentMaxScaleKmh: Double) -> Double {
        if currentMaxScaleKmh == 25.0 {
            return Self.clampNon25MaxScaleKmh(lastNon25MaxScaleKmh)
        }
        rememberNon25MaxScaleKmh(currentMaxScaleKmh)
        return 25.0
    }
}
#endif
