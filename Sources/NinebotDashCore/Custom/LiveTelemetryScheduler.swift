// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

import Foundation

/// Decoupled, renderer-independent live telemetry cadence & arbitration coordinator.
///
/// Architectural guarantees:
/// 1. **Single authoritative write path**: Only `sampleAndIngest(...)` writes into `CustomRideSessionHub`.
///    Renderers, theme gallery previews, HTTP `/api/status`, and on-demand `/frame.jpg` are strictly read-only.
/// 2. **Independent from render timer**: Pausing the render timer (`renderPaused = true`) NEVER pauses telemetry
///    sampling; it automatically switches cadence between active telemetry rate (default 10 Hz) and lightweight
///    background/standby rate (default 1 Hz) whenever a real vehicle/BMS connection is active.
/// 3. **Freshness-gated arbitration**: Passes `bmsUpdatedUptime` & `bmsMaxAgeSec` into `TelemetrySourceArbiter.merge`
///    and forwards `arb.powerSource` + `arb.powerAgeSec` into `CustomRideSessionHub.ingestTelemetry`.
public final class LiveTelemetryScheduler: @unchecked Sendable {
    public struct Config: Equatable, Sendable {
        /// Telemetry sampling rate (Hz) while rendering is active.
        public var activeHz: Double
        /// Telemetry sampling rate (Hz) while rendering is paused (background / lock screen / stopped casting).
        public var backgroundHz: Double
        /// Maximum BMS data age (seconds) before power fallback is rejected.
        public var bmsMaxAgeSec: TimeInterval

        public init(
            activeHz: Double = 10.0,
            backgroundHz: Double = 1.0,
            bmsMaxAgeSec: TimeInterval = 5.0
        ) {
            self.activeHz = max(1.0, min(30.0, activeHz))
            self.backgroundHz = max(0.5, min(5.0, backgroundHz))
            self.bmsMaxAgeSec = max(0.5, bmsMaxAgeSec)
        }
    }

    /// Raw sensor/BLE sample pulled on each telemetry tick.
    public struct RawSampleInput: Sendable {
        public var baseGpsSnapshot: TelemetrySnapshot
        public var monotonicUptimeSec: TimeInterval
        public var wallTimestampSec: TimeInterval
        public var isDemoMode: Bool
        public var isStreaming: Bool
        public var preferNinebotBLE: Bool
        public var ninebotConnected: Bool
        public var ninebotTelemetry: VehicleBLETelemetry
        public var ninebotSpeedHz: Double
        public var ninebotRangeMode: NinebotRangeMode
        public var controllerEnabled: Bool
        public var useControllerSpeed: Bool
        public var controllerConnected: Bool
        public var controllerTelemetry: ExternalControllerTelemetry
        public var controllerSpeedHz: Double
        public var controllerImuDeltaKmh: Double
        public var bmsEnabled: Bool
        public var bmsUsePowerFallback: Bool
        public var bmsConnected: Bool
        public var bmsTelemetry: BMSTelemetry
        public var ninebotSpeedMultiplier: Double
        public var ninebotSpeedLeadDeltaKmh: Double
        public var gpsSpeedValid: Bool
        public var gpsAgeSeconds: TimeInterval?
        public var coordinateSample: LiveTrackCoordinateSample?
        public var stableDeviceUUID: String?
        /// Credible online BMS device UUID only (never vehicle BLE or offline preferred fallback).
        public var onlineBMSDeviceUUID: String?
        /// Credible online Ninebot vehicle BLE device UUID only (never BMS or external controller).
        public var onlineNinebotDeviceUUID: String?
        public var configuredNominalVoltage: Double?

        public init(
            baseGpsSnapshot: TelemetrySnapshot,
            monotonicUptimeSec: TimeInterval,
            wallTimestampSec: TimeInterval = Date().timeIntervalSince1970,
            isDemoMode: Bool = false,
            isStreaming: Bool = false,
            preferNinebotBLE: Bool = true,
            ninebotConnected: Bool = false,
            ninebotTelemetry: VehicleBLETelemetry = VehicleBLETelemetry(),
            ninebotSpeedHz: Double = 10.0,
            ninebotRangeMode: NinebotRangeMode = .standard,
            controllerEnabled: Bool = false,
            useControllerSpeed: Bool = false,
            controllerConnected: Bool = false,
            controllerTelemetry: ExternalControllerTelemetry = ExternalControllerTelemetry(),
            controllerSpeedHz: Double = 0,
            controllerImuDeltaKmh: Double = 0,
            bmsEnabled: Bool = false,
            bmsUsePowerFallback: Bool = true,
            bmsConnected: Bool = false,
            bmsTelemetry: BMSTelemetry = BMSTelemetry(),
            ninebotSpeedMultiplier: Double = 1.0,
            ninebotSpeedLeadDeltaKmh: Double = 0.0,
            gpsSpeedValid: Bool = true,
            gpsAgeSeconds: TimeInterval? = nil,
            coordinateSample: LiveTrackCoordinateSample? = nil,
            stableDeviceUUID: String? = nil,
            onlineBMSDeviceUUID: String? = nil,
            onlineNinebotDeviceUUID: String? = nil,
            configuredNominalVoltage: Double? = nil
        ) {
            self.baseGpsSnapshot = baseGpsSnapshot
            self.monotonicUptimeSec = monotonicUptimeSec
            self.wallTimestampSec = wallTimestampSec
            self.isDemoMode = isDemoMode
            self.isStreaming = isStreaming
            self.preferNinebotBLE = preferNinebotBLE
            self.ninebotConnected = ninebotConnected
            self.ninebotTelemetry = ninebotTelemetry
            self.ninebotSpeedHz = ninebotSpeedHz
            self.ninebotRangeMode = ninebotRangeMode
            self.controllerEnabled = controllerEnabled
            self.useControllerSpeed = useControllerSpeed
            self.controllerConnected = controllerConnected
            self.controllerTelemetry = controllerTelemetry
            self.controllerSpeedHz = controllerSpeedHz
            self.controllerImuDeltaKmh = controllerImuDeltaKmh
            self.bmsEnabled = bmsEnabled
            self.bmsUsePowerFallback = bmsUsePowerFallback
            self.bmsConnected = bmsConnected
            self.bmsTelemetry = bmsTelemetry
            self.ninebotSpeedMultiplier = ninebotSpeedMultiplier
            self.ninebotSpeedLeadDeltaKmh = ninebotSpeedLeadDeltaKmh
            self.gpsSpeedValid = gpsSpeedValid
            self.gpsAgeSeconds = gpsAgeSeconds
            self.coordinateSample = coordinateSample
            self.stableDeviceUUID = stableDeviceUUID
            self.onlineBMSDeviceUUID = onlineBMSDeviceUUID
            self.onlineNinebotDeviceUUID = onlineNinebotDeviceUUID
            self.configuredNominalVoltage = configuredNominalVoltage
        }
    }

    public struct SampleResult: Sendable {
        public let arbitrated: TelemetrySourceArbiter.Result
        public let metrics: CustomEnergyMetrics
        public let didIngest: Bool
    }

    private let lock = NSLock()
    private let config: Config
    private let sessionHub: CustomRideSessionHub

    private var _isRenderPaused: Bool = false
    private var _lastSampledUptime: TimeInterval?
    private var _speedHistory: [Double] = []
    private var _lastHistoryUptime: TimeInterval = 0
    private var _latestArbitratedSnapshot: TelemetrySnapshot?
    private var _totalIngestedSamples: Int = 0
    private var _lastSpeedSource: TelemetrySource?
    private var _lastBMSPowerFresh: Bool?

    public init(
        config: Config = Config(),
        sessionHub: CustomRideSessionHub = .shared
    ) {
        self.config = config
        self.sessionHub = sessionHub
    }

    public var isRenderPaused: Bool {
        get { lock.withLock { _isRenderPaused } }
        set {
            let changed: Bool = lock.withLock {
                let prev = _isRenderPaused
                _isRenderPaused = newValue
                return prev != newValue
            }
            if changed {
                let targetHz = newValue ? config.backgroundHz : config.activeHz
                CustomDiagnosticLogStore.shared.info(
                    .sched,
                    "cadence_switched",
                    newValue ? "遥测切频至后台低频" : "遥测切频至前台高频",
                    kv: [
                        "render_paused": newValue ? "true" : "false",
                        "target_hz": String(format: "%.1f", targetHz),
                    ]
                )
            }
        }
    }

    /// Current target telemetry sampling interval (seconds), independent of render FPS.
    public var currentIntervalSec: TimeInterval {
        lock.withLock {
            let hz = _isRenderPaused ? config.backgroundHz : config.activeHz
            return 1.0 / hz
        }
    }

    public var totalIngestedSamples: Int {
        lock.withLock { _totalIngestedSamples }
    }

    /// Read-only cached snapshot for HTTP `/api/status`, `/frame.jpg`, or preview consumers.
    /// NEVER mutates `CustomRideSessionHub`.
    public var latestReadOnlySnapshot: TelemetrySnapshot? {
        lock.withLock { _latestArbitratedSnapshot }
    }

    /// Returns whether a telemetry sample is due at `monotonicUptimeSec` under the current cadence.
    public func isSampleDue(atMonotonicUptime monotonicUptimeSec: TimeInterval) -> Bool {
        lock.withLock {
            guard let last = _lastSampledUptime else { return true }
            let interval = 1.0 / (_isRenderPaused ? config.backgroundHz : config.activeHz)
            return (monotonicUptimeSec - last) >= (interval - 1e-6)
        }
    }

    /// Executes the single authoritative telemetry arbitration + ingestion step.
    /// Safe to call whether rendering is running or paused.
    @discardableResult
    public func sampleAndIngest(_ raw: RawSampleInput) -> SampleResult {
        lock.withLock {
            let now = raw.monotonicUptimeSec
            let bmsMaxAge = max(0.5, config.bmsMaxAgeSec)

            // Gate BMS fallback power BEFORE arbitration using dedicated power freshness timestamp
            // (so SOC/temp/cell frames cannot extend expired pack voltage/current power).
            let bmsPowerUpdatedAt = raw.bmsTelemetry.effectivePowerUpdatedUptime
            let bmsFreshForArbiter: Bool = {
                guard raw.bmsEnabled, raw.bmsUsePowerFallback, raw.bmsConnected,
                      let p = raw.bmsTelemetry.dischargePowerWatts, p.isFinite else {
                    return false
                }
                guard let updatedAt = bmsPowerUpdatedAt else { return false }
                let age = now - updatedAt
                return age.isFinite && age >= -1.0 && age <= bmsMaxAge
            }()

            let bmsFallbackPower: Double? = bmsFreshForArbiter ? raw.bmsTelemetry.dischargePowerWatts : nil

            if raw.bmsEnabled && raw.bmsConnected {
                if let prevFresh = _lastBMSPowerFresh, prevFresh != bmsFreshForArbiter {
                    let ageStr = bmsPowerUpdatedAt.map { String(format: "%.2f", now - $0) } ?? "nil"
                    if bmsFreshForArbiter {
                        CustomDiagnosticLogStore.shared.info(
                            .sched,
                            "bms_power_recovered",
                            "BMS 功率帧恢复新鲜",
                            kv: ["age_sec": ageStr]
                        )
                    } else {
                        CustomDiagnosticLogStore.shared.warn(
                            .sched,
                            "bms_power_stale",
                            "BMS 功率帧超时失鲜 (>5s)",
                            kv: ["age_sec": ageStr, "max_age_sec": String(format: "%.1f", bmsMaxAge)]
                        )
                    }
                }
                _lastBMSPowerFresh = bmsFreshForArbiter
            } else {
                _lastBMSPowerFresh = nil
            }

            let arb = TelemetrySourceArbiter.merge(
                baseGpsSnapshot: raw.baseGpsSnapshot,
                nowUptime: now,
                preferNinebotBLE: raw.preferNinebotBLE,
                ninebotConnected: raw.ninebotConnected,
                ninebotTelemetry: raw.ninebotTelemetry,
                ninebotSpeedHz: raw.ninebotSpeedHz,
                ninebotRangeMode: raw.ninebotRangeMode,
                controllerEnabled: raw.controllerEnabled,
                useControllerSpeed: raw.useControllerSpeed,
                controllerConnected: raw.controllerConnected,
                controllerTelemetry: raw.controllerTelemetry,
                controllerSpeedHz: raw.controllerSpeedHz,
                controllerImuDeltaKmh: raw.controllerImuDeltaKmh,
                bmsPowerFallbackWatts: bmsFallbackPower,
                bmsPeakPowerWatts: bmsFreshForArbiter ? raw.bmsTelemetry.peakPowerWatts : 0,
                bmsPeakRegenWatts: bmsFreshForArbiter ? raw.bmsTelemetry.peakRegenWatts : 0,
                bmsUpdatedUptime: bmsPowerUpdatedAt,
                bmsMaxAgeSec: bmsMaxAge,
                ninebotSpeedMultiplier: raw.ninebotSpeedMultiplier,
                // Unified statistics anti-bypass contract (SPEED-03):
                // Ride statistics & blackbox MUST always use calibrated Hall speed WITHOUT display lead prediction.
                ninebotSpeedLeadDeltaKmh: 0.0,
                speedHistory: &_speedHistory,
                lastHistoryUptime: &_lastHistoryUptime
            )

            if !raw.isDemoMode && arb.snapshot.telemetrySource != .demo {
                let newSrc = arb.snapshot.telemetrySource
                if let prevSrc = _lastSpeedSource, prevSrc != newSrc {
                    CustomDiagnosticLogStore.shared.info(
                        .sched,
                        "speed_source_switched",
                        "速度源仲裁切换 \(prevSrc.rawValue) -> \(newSrc.rawValue)",
                        kv: [
                            "from": prevSrc.rawValue,
                            "to": newSrc.rawValue,
                            "power_src": arb.powerSource.rawValue,
                        ]
                    )
                }
                _lastSpeedSource = newSrc
            }

            var finalSnap = arb.snapshot
            if finalSnap.vehicleBatteryPercent == nil {
                finalSnap.vehicleBatteryPercent = arb.effectiveBleBatteryPercent
            }
            if finalSnap.vehicleBatteryVoltage == nil {
                finalSnap.vehicleBatteryVoltage = arb.effectiveBleVoltageVolts
            }
            var finalArb = arb
            finalArb.snapshot = finalSnap
            _latestArbitratedSnapshot = finalSnap

            guard !raw.isDemoMode,
                  !finalSnap.isSimulated,
                  finalSnap.telemetrySource != .demo else {
                return SampleResult(
                    arbitrated: finalArb,
                    metrics: sessionHub.latestEnergyMetrics,
                    didIngest: false
                )
            }

            // DIST-02 & NAV-05: Extract pure, freshness-gated (45s) Ninebot vehicle BLE odometer & battery SOC
            // strictly bypassing fused GPS/controller tripDistanceKm and synthesized display battery%.
            let freshNinebotForCustom = raw.ninebotConnected ? raw.ninebotTelemetry.freshReadings(at: now) : VehicleBLETelemetry()
            sessionHub.updateVehicleBLEBatteryState(
                connected: raw.ninebotConnected,
                deviceId: raw.onlineNinebotDeviceUUID,
                rawSocPercent: raw.ninebotConnected ? raw.ninebotTelemetry.batteryPercent : nil,
                socUpdatedUptime: raw.ninebotConnected ? raw.ninebotTelemetry.lastBatteryUpdatedUptime : nil
            )

            _lastSampledUptime = now
            let vehiclePowerState: VehiclePowerState = raw.ninebotConnected
                ? VehiclePowerState(mainPowerOn: raw.ninebotTelemetry.effectiveVehiclePoweredOn)
                : .unknown
            let input = LiveRideTelemetryInput(
                snapshot: finalSnap,
                monotonicUptimeSec: now,
                wallTimestampSec: raw.wallTimestampSec,
                isStreaming: raw.isStreaming,
                isLiveSession: true,
                gpsSpeedValid: raw.gpsSpeedValid,
                gpsAgeSeconds: raw.gpsAgeSeconds,
                deviceId: raw.stableDeviceUUID,
                bmsConnected: raw.bmsConnected,
                onlineBMSDeviceUUID: raw.onlineBMSDeviceUUID,
                ninebotBleConnected: raw.ninebotConnected,
                onlineNinebotDeviceUUID: raw.onlineNinebotDeviceUUID,
                rawNinebotTripDistanceKm: raw.ninebotConnected ? freshNinebotForCustom.tripDistanceKm : nil,
                rawNinebotTripDistanceUpdatedUptime: (raw.ninebotConnected && freshNinebotForCustom.tripDistanceKm != nil) ? raw.ninebotTelemetry.lastTripDistanceUpdatedUptime : nil,
                configuredNominalVoltage: raw.configuredNominalVoltage,
                powerSource: finalArb.powerSource,
                powerAgeSeconds: finalArb.powerAgeSec,
                coordinateSample: raw.coordinateSample,
                vehiclePowerState: vehiclePowerState
            )
            let metrics = sessionHub.ingestTelemetry(input)
            _totalIngestedSamples += 1
            return SampleResult(arbitrated: finalArb, metrics: metrics, didIngest: true)
        }
    }

    /// Pure read-only status/preview snapshot builder (for HTTP `/api/status`, `/frame.jpg`, or gallery).
    /// Guaranteed NEVER to call `CustomRideSessionHub.ingestTelemetry`.
    public func buildReadOnlySnapshot(fallback: TelemetrySnapshot) -> TelemetrySnapshot {
        lock.withLock {
            _latestArbitratedSnapshot ?? fallback
        }
    }
}
