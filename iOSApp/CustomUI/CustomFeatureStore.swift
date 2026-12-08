// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

#if os(iOS)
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

    @Published var pendingCalibrationSuggestion: HallGPSSpeedCalibrator.CalibrationSuggestion?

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
