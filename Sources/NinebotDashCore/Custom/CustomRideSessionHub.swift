// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

import Foundation

/// Immutable rolling energy consumption & dynamic range metrics produced by `CustomRideSessionHub`.
public struct CustomEnergyMetrics: Equatable, Sendable {
    /// Rolling 3–5 km energy consumption in Wh/km (`nil` until >= 0.3 km is accumulated).
    public var whPerKm: Double?
    /// Dynamic remaining range in km computed from remaining Wh / rolling Wh/km (`nil` when unavailable).
    public var dynamicRangeKm: Double?
    /// Total positive drive energy consumed in this session (Wh).
    public var consumedWh: Double
    /// Total regenerative braking energy recovered in this session (Wh).
    public var regenWh: Double
    /// Accumulated calibrated trip distance in this session (km).
    public var sessionDistanceKm: Double
    /// Distance span currently inside the rolling Wh/km window (km).
    public var windowDistanceKm: Double
    /// Observed vehicle 100m-quantized odometer delta for calibration cross-check only (never added to `sessionDistanceKm`).
    public var vehicleOdometerCheckDeltaKm: Double

    public init(
        whPerKm: Double? = nil,
        dynamicRangeKm: Double? = nil,
        consumedWh: Double = 0,
        regenWh: Double = 0,
        sessionDistanceKm: Double = 0,
        windowDistanceKm: Double = 0,
        vehicleOdometerCheckDeltaKm: Double = 0
    ) {
        self.whPerKm = whPerKm
        self.dynamicRangeKm = dynamicRangeKm
        self.consumedWh = consumedWh
        self.regenWh = regenWh
        self.sessionDistanceKm = sessionDistanceKm
        self.windowDistanceKm = windowDistanceKm
        self.vehicleOdometerCheckDeltaKm = vehicleOdometerCheckDeltaKm
    }

    /// Compact single-line label for the top-right header of `PowerWaveformOverlay`,
    /// e.g. `"31 Wh/km · 剩 46 km"`, `"31 Wh/km · 剩 -- km"`, or `"-- Wh/km"`.
    public var compactOverlayLabel: String {
        guard let wh = whPerKm, wh.isFinite, wh > 0 else {
            return "-- Wh/km"
        }
        let whInt = Int(wh.rounded())
        if let range = dynamicRangeKm, range.isFinite, range >= 0 {
            return "\(whInt) Wh/km · 剩 \(Int(range.rounded())) km"
        }
        return "\(whInt) Wh/km · 剩 -- km"
    }
}

/// Read-only snapshot consumed by `CustomOverlayHub.drawPostFrame` so rendering never mutates ride state.
public struct CustomRideOverlaySnapshot: Equatable, Sendable {
    public let energyMetrics: CustomEnergyMetrics
    public let bmsTelemetry: BMSTelemetry?
    public let bmsConnected: Bool
    public let bmsIsFresh: Bool

    public init(
        energyMetrics: CustomEnergyMetrics = CustomEnergyMetrics(),
        bmsTelemetry: BMSTelemetry? = nil,
        bmsConnected: Bool = false,
        bmsIsFresh: Bool = false
    ) {
        self.energyMetrics = energyMetrics
        self.bmsTelemetry = bmsTelemetry
        self.bmsConnected = bmsConnected
        self.bmsIsFresh = bmsIsFresh
    }
}

/// User-confirmed per-device battery pack specification persisted strictly by stable device UUID
/// (NEVER by mutable device name and NEVER auto-persisted from unconfirmed transient voltage heuristics).
public struct CustomBatteryPackProfile: Codable, Equatable, Sendable {
    /// Explicit nominal pack voltage in volts (e.g. 48, 60, 72, 84, 96). If `nil`, derived deterministically
    /// from `chemistry` + `cellCount` without reading instantaneous cell voltage.
    public var nominalVoltageV: Double?
    /// Explicit product selection only. This is descriptive, never a BMS command.
    public var product: Product?
    public enum Product: String, Codable, Sendable {
        case ditu54V90Ah

        public var label: String { "狄兔 54V 90Ah · 14S" }
        public var designCellFullV: Double { 4.30 }
        public var chargeCellLimitV: Double { 4.20 }
    }

    public var confirmedProduct: Product? {
        guard isUserConfirmed, nominalVoltageV == 54, capacityAh == 90, cellCount == 14 else { return nil }
        return product
    }
    /// Explicit battery chemistry (NCM / LFP / Lead-Acid).
    public var chemistry: BatteryChemistry?
    /// Explicit series cell count (e.g. 16, 20, 24).
    public var cellCount: Int?
    /// Explicit pack capacity in Ah (e.g. 32, 50, 60).
    public var capacityAh: Double?
    /// Must be `true` for this profile to be persisted and treated as authoritative.
    public var isUserConfirmed: Bool

    public init(
        nominalVoltageV: Double? = nil,
        chemistry: BatteryChemistry? = nil,
        cellCount: Int? = nil,
        capacityAh: Double? = nil,
        isUserConfirmed: Bool = true
    ) {
        if let v = nominalVoltageV, v.isFinite, v >= 24.0, v <= 120.0 {
            self.nominalVoltageV = v
        } else {
            self.nominalVoltageV = nil
        }
        self.chemistry = chemistry
        if let c = cellCount, c >= 6, c <= 36 {
            self.cellCount = c
        } else {
            self.cellCount = nil
        }
        if let ah = capacityAh, ah.isFinite, ah >= 5.0, ah <= 300.0 {
            self.capacityAh = ah
        } else {
            self.capacityAh = nil
        }
        self.isUserConfirmed = isUserConfirmed
    }

    /// Deterministic nominal pack voltage from explicit voltage OR (chemistry + cellCount),
    /// strictly independent of instantaneous cell/pack voltage.
    public var effectiveNominalVoltageV: Double? {
        if let v = nominalVoltageV, v.isFinite, v >= 24.0, v <= 120.0 {
            return v
        }
        if let chem = chemistry, let cells = cellCount {
            return CustomRideSessionHub.nominalVoltageForSpec(cellCount: cells, chemistry: chem)
        }
        return nil
    }

    /// Exact nominal pack voltage for navigation energy calculation: prefers explicit user-confirmed
    /// nominal voltage, otherwise computes `cellCount * perCellNominal` without snapping to standard tiers.
    public var exactNominalVoltageV: Double? {
        if let v = nominalVoltageV, v.isFinite, v >= 24.0, v <= 120.0 {
            return v
        }
        if let chem = chemistry, let cells = cellCount {
            return CustomRideSessionHub.exactNominalVoltageForSpec(cellCount: cells, chemistry: chem)
        }
        return nil
    }

    /// Deterministic pack energy in Wh when capacity and nominal voltage are available.
    public var effectivePackWh: Double? {
        guard let ah = capacityAh, ah.isFinite, ah > 1.0,
              let v = effectiveNominalVoltageV, v.isFinite, v >= 24.0 else {
            return nil
        }
        return ah * v
    }

    /// Exact pack energy in Wh for navigation energy calculation (uses `exactNominalVoltageV`).
    public var exactPackWh: Double? {
        guard let ah = capacityAh, ah.isFinite, ah > 1.0,
              let v = exactNominalVoltageV, v.isFinite, v >= 24.0 else {
            return nil
        }
        return ah * v
    }
}

/// Freshness-stamped WGS-84 GPS coordinate sample for track recording.
public struct LiveTrackCoordinateSample: Equatable, Sendable {
    public let latitude: Double
    public let longitude: Double
    public let altitudeMeters: Double
    public let fixUptimeSec: TimeInterval
    public let sampleTimestampSec: TimeInterval?
    public let isValidFix: Bool
    public let horizontalAccuracyMeters: Double?

    public init(
        latitude: Double,
        longitude: Double,
        altitudeMeters: Double = 0,
        fixUptimeSec: TimeInterval,
        sampleTimestampSec: TimeInterval? = nil,
        isValidFix: Bool = true,
        horizontalAccuracyMeters: Double? = nil
    ) {
        self.latitude = latitude
        self.longitude = longitude
        self.altitudeMeters = altitudeMeters
        self.fixUptimeSec = fixUptimeSec
        self.sampleTimestampSec = sampleTimestampSec
        self.isValidFix = isValidFix
        if let acc = horizontalAccuracyMeters, acc.isFinite, acc >= 0.0 {
            self.horizontalAccuracyMeters = acc
        } else {
            self.horizontalAccuracyMeters = nil
        }
    }
}

/// Single source of truth for resolving which battery profile target (device UUID or global default)
/// is currently active across UI display, form loading, and persistence.
public enum CustomBatteryProfileTarget: Equatable, Sendable {
    case onlineBMS(String)
    case onlineVehicleBLE(String)
    case offlinePreferredBMS(String)
    case globalDefault

    public var deviceUUID: String? {
        switch self {
        case .onlineBMS(let uuid),
             .onlineVehicleBLE(let uuid),
             .offlinePreferredBMS(let uuid):
            return uuid
        case .globalDefault:
            return nil
        }
    }

    public var isOnline: Bool {
        switch self {
        case .onlineBMS, .onlineVehicleBLE:
            return true
        case .offlinePreferredBMS, .globalDefault:
            return false
        }
    }

    public var displayLabel: String {
        switch self {
        case .onlineBMS:
            return "当前在线 BMS 设备 UUID"
        case .onlineVehicleBLE:
            return "当前在线原车 BLE 设备 UUID"
        case .offlinePreferredBMS:
            return "预设目标设备 UUID（离线）"
        case .globalDefault:
            return "全局默认配置（无绑定设备）"
        }
    }
}

/// Source used to resolve nominal pack voltage for dynamic range calculation.
public enum NominalVoltageSource: String, Codable, Equatable, Sendable {
    case userConfigured = "user_configured"
    case bmsCellSpec = "bms_cell_spec"
    case snapshotNominal = "snapshot_nominal"
    case persistedDeviceSpec = "persisted_device_spec"
    case transientVoltageEstimate = "transient_voltage_estimate"
    case defaultFallback = "default_fallback"
}

/// Tri-state vehicle power state used across trip lifecycle, power-off debounce, and background policy.
/// Strictly distinguishes `unknown` (BLE connected but lock/power status not yet polled or unavailable)
/// from `poweredOn` and `poweredOff` so `unknown` NEVER starts a trip or fakes an active vehicle.
public enum VehiclePowerState: String, Codable, Equatable, Sendable {
    case poweredOn = "powered_on"
    case poweredOff = "powered_off"
    case unknown = "unknown"

    public init(mainPowerOn: Bool?) {
        switch mainPowerOn {
        case true: self = .poweredOn
        case false: self = .poweredOff
        case nil: self = .unknown
        }
    }
}

/// Structured live telemetry sample fed into `CustomRideSessionHub` from the telemetry pipeline (never from renderers).
public struct LiveRideTelemetryInput: Sendable {
    public let snapshot: TelemetrySnapshot
    /// Monotonic clock timestamp in seconds (e.g. `ProcessInfo.processInfo.systemUptime`).
    /// Used for all `dt` integrations so wall-clock jumps never corrupt or reset sessions.
    public let monotonicUptimeSec: TimeInterval
    /// Wall-clock timestamp in seconds since 1970 (for trip start/end metadata and track point timestamps).
    public let wallTimestampSec: TimeInterval
    public let isStreaming: Bool
    /// Explicit guard: must be `true` for real ride telemetry; `false` for demo/preview/gallery.
    public let isLiveSession: Bool
    /// Whether GPS speed is currently valid and usable as a fallback when direct BLE speed is unavailable.
    public let gpsSpeedValid: Bool
    /// True age of the underlying GPS fix in seconds (when available).
    public let gpsAgeSeconds: TimeInterval?
    /// Stable device UUID (e.g. CoreBluetooth peripheral UUID) for per-device battery profile lookup.
    public let deviceId: String?
    /// Explicit user-configured nominal pack voltage (V), if set for this device.
    public let configuredNominalVoltage: Double?
    /// Authoritative source of `snapshot.vehiclePowerWatts` from `TelemetrySourceArbiter`.
    public let powerSource: TelemetryPowerSource?
    /// Age (seconds) of the arbitrated `snapshot.vehiclePowerWatts` reading.
    public let powerAgeSeconds: TimeInterval?
    /// Optional freshness-stamped GPS coordinate sample (prevents stale coordinate replay after GPS loss).
    public let coordinateSample: LiveTrackCoordinateSample?
    /// Explicit BMS connection state observed on this live telemetry tick (`nil` for legacy callers that do not report BMS state).
    public let bmsConnected: Bool?
    /// Credible online BMS device UUID observed on this live telemetry tick (never vehicle BLE fallback).
    public let onlineBMSDeviceUUID: String?
    /// Explicit Ninebot vehicle BLE connection state (strictly distinct from external motor controller BLE).
    public let ninebotBleConnected: Bool?
    /// Credible online Ninebot vehicle BLE device UUID only (never BMS or external controller).
    public let onlineNinebotDeviceUUID: String?
    /// Pure, freshness-gated (45s) Ninebot vehicle BLE trip odometer reading (km). Never fused GPS or controller distance.
    public let rawNinebotTripDistanceKm: Double?
    /// Real monotonic receive timestamp of the Ninebot vehicle odometer packet (distinguishes fresh same-value packets from cached reads).
    public let rawNinebotTripDistanceUpdatedUptime: TimeInterval?
    /// Optional display-only Hall lead prediction delta already added into `snapshot.speedKmh` (km/h).
    /// If a caller ever supplies a display snapshot, `CustomRideSessionHub` strips this delta before
    /// distance, max-speed, average-speed, and track-point recording (SPEED-03 anti-bypass guard).
    public let hallSpeedLeadDeltaKmh: Double
    /// Explicit tri-state vehicle power status (`poweredOn` / `poweredOff` / `unknown`).
    public let vehiclePowerState: VehiclePowerState

    public init(
        snapshot: TelemetrySnapshot,
        monotonicUptimeSec: TimeInterval,
        wallTimestampSec: TimeInterval? = nil,
        isStreaming: Bool = false,
        isLiveSession: Bool = true,
        gpsSpeedValid: Bool = true,
        gpsAgeSeconds: TimeInterval? = nil,
        deviceId: String? = nil,
        bmsConnected: Bool? = nil,
        onlineBMSDeviceUUID: String? = nil,
        ninebotBleConnected: Bool? = nil,
        onlineNinebotDeviceUUID: String? = nil,
        rawNinebotTripDistanceKm: Double? = nil,
        rawNinebotTripDistanceUpdatedUptime: TimeInterval? = nil,
        configuredNominalVoltage: Double? = nil,
        powerSource: TelemetryPowerSource? = nil,
        powerAgeSeconds: TimeInterval? = nil,
        coordinateSample: LiveTrackCoordinateSample? = nil,
        hallSpeedLeadDeltaKmh: Double = 0.0,
        vehiclePowerState: VehiclePowerState = .unknown
    ) {
        self.snapshot = snapshot
        self.monotonicUptimeSec = monotonicUptimeSec
        self.wallTimestampSec = wallTimestampSec ?? snapshot.timestamp.timeIntervalSince1970
        self.isStreaming = isStreaming
        self.isLiveSession = isLiveSession
        self.gpsSpeedValid = gpsSpeedValid
        self.gpsAgeSeconds = gpsAgeSeconds
        self.deviceId = deviceId
        self.bmsConnected = bmsConnected
        self.onlineBMSDeviceUUID = onlineBMSDeviceUUID
        self.ninebotBleConnected = ninebotBleConnected
        self.onlineNinebotDeviceUUID = onlineNinebotDeviceUUID
        self.rawNinebotTripDistanceKm = rawNinebotTripDistanceKm
        self.rawNinebotTripDistanceUpdatedUptime = rawNinebotTripDistanceUpdatedUptime
        self.configuredNominalVoltage = configuredNominalVoltage
        self.powerSource = powerSource
        self.powerAgeSeconds = powerAgeSeconds
        self.coordinateSample = coordinateSample
        self.hallSpeedLeadDeltaKmh = hallSpeedLeadDeltaKmh.isFinite ? hallSpeedLeadDeltaKmh : 0.0
        self.vehiclePowerState = vehiclePowerState
    }
}

/// Reason why the 5-second debounced power-off auto-stop triggered.
public enum PowerOffAutoStopReason: String, Codable, Equatable, Sendable {
    case bleDisconnected = "ble_disconnected"
    case vehiclePoweredOff = "vehicle_powered_off"

    public var displayText: String {
        switch self {
        case .bleDisconnected: return "原车蓝牙断连"
        case .vehiclePoweredOff: return "车辆已熄火"
        }
    }
}

/// Compact archived summary of a completed ride session (used by #10 auto-archive and Stage 2 TripRecorderStore).
public struct CustomTripArchiveSummary: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let startedAt: TimeInterval
    public let endedAt: TimeInterval
    public let distanceKm: Double
    public let durationSec: TimeInterval
    public fileprivate(set) var maxSpeedKmh: Double
    public let avgSpeedKmh: Double
    public let peakPowerWatts: Double
    public let peakRegenWatts: Double
    public let consumedWh: Double
    public let regenWh: Double
    public let avgWhPerKm: Double?
    public let maxCellDeltaMv: Int?
    public let maxCellTempC: Double?
    public let maxMosTempC: Double?
    public let archiveReason: String
    // Schema v2 optional dimensions (100% backward-compatible with v1 JSON)
    public let movingDurationSec: Double?
    public let movingAvgSpeedKmh: Double?
    public fileprivate(set) var elevationGainMeters: Double?
    public fileprivate(set) var elevationLossMeters: Double?
    public let startSocPercent: Int?
    public let endSocPercent: Int?
    public let startVoltageV: Double?
    public let endVoltageV: Double?
    public let peakDischargeCurrentA: Double?
    public let peakChargeCurrentA: Double?
    public let minFrontTireBar: Double?
    public let minRearTireBar: Double?
    public let weatherText: String?
    public let ambientTempC: Double?
    public let bmsConsumedAhDelta: Double?
    public let note: String?
    public let updatedAt: Double?
    /// Stable vehicle identity (e.g. BLE peripheral UUID) for per-vehicle parking & analytics separation.
    public let vehicleDeviceId: String?

    public init(
        id: String = UUID().uuidString,
        startedAt: TimeInterval,
        endedAt: TimeInterval,
        distanceKm: Double,
        durationSec: TimeInterval,
        maxSpeedKmh: Double,
        avgSpeedKmh: Double,
        peakPowerWatts: Double,
        peakRegenWatts: Double,
        consumedWh: Double,
        regenWh: Double,
        avgWhPerKm: Double?,
        maxCellDeltaMv: Int?,
        maxCellTempC: Double?,
        maxMosTempC: Double?,
        archiveReason: String,
        movingDurationSec: Double? = nil,
        movingAvgSpeedKmh: Double? = nil,
        elevationGainMeters: Double? = nil,
        elevationLossMeters: Double? = nil,
        startSocPercent: Int? = nil,
        endSocPercent: Int? = nil,
        startVoltageV: Double? = nil,
        endVoltageV: Double? = nil,
        peakDischargeCurrentA: Double? = nil,
        peakChargeCurrentA: Double? = nil,
        minFrontTireBar: Double? = nil,
        minRearTireBar: Double? = nil,
        weatherText: String? = nil,
        ambientTempC: Double? = nil,
        bmsConsumedAhDelta: Double? = nil,
        note: String? = nil,
        updatedAt: Double? = nil,
        vehicleDeviceId: String? = nil
    ) {
        self.id = id
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.distanceKm = distanceKm
        self.durationSec = durationSec
        self.maxSpeedKmh = maxSpeedKmh
        self.avgSpeedKmh = avgSpeedKmh
        self.peakPowerWatts = peakPowerWatts
        self.peakRegenWatts = peakRegenWatts
        self.consumedWh = consumedWh
        self.regenWh = regenWh
        self.avgWhPerKm = avgWhPerKm
        self.maxCellDeltaMv = maxCellDeltaMv
        self.maxCellTempC = maxCellTempC
        self.maxMosTempC = maxMosTempC
        self.archiveReason = archiveReason
        self.movingDurationSec = movingDurationSec
        self.movingAvgSpeedKmh = movingAvgSpeedKmh
        self.elevationGainMeters = elevationGainMeters
        self.elevationLossMeters = elevationLossMeters
        self.startSocPercent = startSocPercent
        self.endSocPercent = endSocPercent
        self.startVoltageV = startVoltageV
        self.endVoltageV = endVoltageV
        self.peakDischargeCurrentA = peakDischargeCurrentA
        self.peakChargeCurrentA = peakChargeCurrentA
        self.minFrontTireBar = minFrontTireBar
        self.minRearTireBar = minRearTireBar
        self.weatherText = weatherText
        self.ambientTempC = ambientTempC
        self.bmsConsumedAhDelta = bmsConsumedAhDelta
        self.note = note
        self.updatedAt = updatedAt
        let cleanVeh = vehicleDeviceId?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.vehicleDeviceId = (cleanVeh?.isEmpty == false) ? cleanVeh : nil
    }

    public func withUpdatedNote(_ newNote: String?, updatedAt: Double) -> CustomTripArchiveSummary {
        CustomTripArchiveSummary(
            id: id,
            startedAt: startedAt,
            endedAt: endedAt,
            distanceKm: distanceKm,
            durationSec: durationSec,
            maxSpeedKmh: maxSpeedKmh,
            avgSpeedKmh: avgSpeedKmh,
            peakPowerWatts: peakPowerWatts,
            peakRegenWatts: peakRegenWatts,
            consumedWh: consumedWh,
            regenWh: regenWh,
            avgWhPerKm: avgWhPerKm,
            maxCellDeltaMv: maxCellDeltaMv,
            maxCellTempC: maxCellTempC,
            maxMosTempC: maxMosTempC,
            archiveReason: archiveReason,
            movingDurationSec: movingDurationSec,
            movingAvgSpeedKmh: movingAvgSpeedKmh,
            elevationGainMeters: elevationGainMeters,
            elevationLossMeters: elevationLossMeters,
            startSocPercent: startSocPercent,
            endSocPercent: endSocPercent,
            startVoltageV: startVoltageV,
            endVoltageV: endVoltageV,
            peakDischargeCurrentA: peakDischargeCurrentA,
            peakChargeCurrentA: peakChargeCurrentA,
            minFrontTireBar: minFrontTireBar,
            minRearTireBar: minRearTireBar,
            weatherText: weatherText,
            ambientTempC: ambientTempC,
            bmsConsumedAhDelta: bmsConsumedAhDelta,
            note: newNote,
            updatedAt: updatedAt,
            vehicleDeviceId: vehicleDeviceId
        )
    }
}

public extension RecordedTrip {
    /// Repairs only derived history values. Keep the original telemetry and edit provenance intact.
    func recalculatingHistoryMetrics() -> RecordedTrip {
        guard trackPoints.count >= 2 else { return self }
        let segmentStarts = Set((segments ?? []).lazy.map(\.pointStartIndex))
        var elevation = RideElevationAccumulator()
        var hasElevationInterval = false
        var lastAltitude: Double?
        var peak = 0.0
        var hasSpeedWindow = false
        var rejectedSpeed = false
        let speedJumpKmh = 15.0

        // Use the same continuity window for both metrics. Never sort through pauses or edits.
        func isContinuous(at index: Int) -> Bool {
            guard index > 0, index < trackPoints.count else { return false }
            let dt = trackPoints[index].timestamp - trackPoints[index - 1].timestamp
            return dt > 0 && dt <= RideElevationAccumulator.defaultMaxContinuousGapSec
                && !segmentStarts.contains(index)
        }

        var runStart = 0
        var followsPrevious = false
        let excursion = 2 * RideElevationAccumulator.defaultElevationHysteresisMeters
        for index in trackPoints.indices {
            let point = trackPoints[index]
            if !followsPrevious {
                runStart = index
                elevation.breakContinuity()
                lastAltitude = nil
            }
            followsPrevious = isContinuous(at: index + 1)
            guard point.timestamp.isFinite else { continue }

            // At a run boundary require two witnesses on the same side. Never borrow
            // evidence across an edit, pause or non-increasing timestamp.
            let atStart = index == runStart
            let atEnd = !followsPrevious
            let first: TripTrackPoint?
            let second: TripTrackPoint?
            if atStart {
                first = atEnd ? nil : trackPoints[index + 1]
                second = !atEnd && isContinuous(at: index + 2) ? trackPoints[index + 2] : nil
            } else {
                first = trackPoints[index - 1]
                if atEnd {
                    second = index - runStart >= 2 ? trackPoints[index - 2] : nil
                } else {
                    second = trackPoints[index + 1]
                }
            }
            var speed = point.validSpeedKmh
            if let current = speed, let a = first?.validSpeedKmh, let b = second?.validSpeedKmh {
                hasSpeedWindow = true
                if current - max(a, b) > speedJumpKmh {
                    rejectedSpeed = true
                    speed = max(a, b)
                }
            }
            if let speed { peak = max(peak, speed) }

            var altitude = point.altitudeMeters
            guard RideElevationAccumulator.isValidAltitude(altitude) else {
                elevation.breakContinuity()
                lastAltitude = nil
                continue
            }
            // Ignore a one-fix excursion in either direction. At a boundary require
            // the two supporting elevations to agree within the hysteresis band.
            if let a = atStart ? first?.altitudeMeters : lastAltitude, let b = second?.altitudeMeters,
               RideElevationAccumulator.isValidAltitude(a), RideElevationAccumulator.isValidAltitude(b),
               abs(altitude - a) >= excursion, abs(altitude - b) >= excursion,
               (altitude - a) * (altitude - b) > 0,
               !(atStart || atEnd) || abs(a - b) <= RideElevationAccumulator.defaultElevationHysteresisMeters {
                altitude = a
            }
            if let before = lastAltitude {
                if abs(altitude - before) > 2 * excursion {
                    elevation.breakContinuity()
                } else {
                    hasElevationInterval = true
                }
            }
            elevation.ingest(altitudeMeters: altitude, speedKmh: speed, timestamp: point.timestamp)
            lastAltitude = altitude
        }

        var revised = summary
        // Live peaks can slightly exceed downsampled track speeds. Keep that precision
        // unless the track identifies a spike or the archived peak is itself unsupported.
        if hasSpeedWindow && (rejectedSpeed || summary.maxSpeedKmh - peak > speedJumpKmh || peak > summary.maxSpeedKmh) {
            revised.maxSpeedKmh = peak
        }
        if hasElevationInterval {
            revised.elevationGainMeters = elevation.gainMeters
            revised.elevationLossMeters = elevation.lossMeters
        }
        guard revised != summary else { return self }
        return RecordedTrip(
            schemaVersion: schemaVersion, summary: revised, trackPoints: trackPoints,
            segments: segments, editLineage: editLineage
        )
    }
}

/// Session-scoped YYBMS & power extremes for #5 YYBMS Health Detail view.
public struct CustomSessionBMSExtremes: Equatable, Sendable {
    public var maxCellDeltaMv: Int?
    public var maxCellTempC: Double?
    public var maxMosTempC: Double?
    public var peakPowerWatts: Double
    public var peakRegenWatts: Double
    public var peakDischargeCurrentA: Double
    public var peakChargeCurrentA: Double

    public init(
        maxCellDeltaMv: Int? = nil,
        maxCellTempC: Double? = nil,
        maxMosTempC: Double? = nil,
        peakPowerWatts: Double = 0,
        peakRegenWatts: Double = 0,
        peakDischargeCurrentA: Double = 0,
        peakChargeCurrentA: Double = 0
    ) {
        self.maxCellDeltaMv = maxCellDeltaMv
        self.maxCellTempC = maxCellTempC
        self.maxMosTempC = maxMosTempC
        self.peakPowerWatts = peakPowerWatts
        self.peakRegenWatts = peakRegenWatts
        self.peakDischargeCurrentA = peakDischargeCurrentA
        self.peakChargeCurrentA = peakChargeCurrentA
    }
}

/// Immutable snapshot of an active ride session exported for background draft persistence.
public struct ActiveTripDraftSnapshot: Equatable, Sendable {
    public let sessionId: String
    public let startedAt: TimeInterval
    public let lastActiveWallTimestamp: TimeInterval
    public let accumulatedActiveDurationSec: TimeInterval
    public let distanceKm: Double
    public let consumedWh: Double
    public let regenWh: Double
    public let maxSpeedKmh: Double
    public let peakPowerWatts: Double
    public let peakRegenWatts: Double
    public let peakDischargeCurrentA: Double
    public let peakChargeCurrentA: Double
    public let maxCellDeltaMv: Int?
    public let maxCellTempC: Double?
    public let maxMosTempC: Double?
    public let vehicleOdometerCheckDeltaKm: Double
    public let deviceId: String?
    public let totalRecordedTrackPointCount: Int
    public let unflushedTrackPoints: [SequencedTripTrackPoint]
    public let lastFlushedSequence: Int
}

/// Immutable, detached session packet produced atomically on archive trigger so new telemetry
/// can immediately begin a fresh session without touching the frozen session.
public struct FrozenTripArchivePacket: Codable, Equatable, Sendable {
    public let sessionId: String
    public let summary: CustomTripArchiveSummary
    public let tailTrackPoints: [SequencedTripTrackPoint]
    public let lastFlushedSequence: Int
    public let totalTrackPointCount: Int
    public let reason: String
    public let frozenAt: TimeInterval

    public init(
        sessionId: String,
        summary: CustomTripArchiveSummary,
        tailTrackPoints: [SequencedTripTrackPoint],
        lastFlushedSequence: Int,
        totalTrackPointCount: Int,
        reason: String,
        frozenAt: TimeInterval
    ) {
        self.sessionId = sessionId
        self.summary = summary
        self.tailTrackPoints = tailTrackPoints
        self.lastFlushedSequence = lastFlushedSequence
        self.totalTrackPointCount = totalTrackPointCount
        self.reason = reason
        self.frozenAt = frozenAt
    }
}

/// Result emitted once when 5-second power-off / BLE-disconnect debounce confirms.
public struct PowerOffAutoStopAction: Equatable, Sendable {
    public let shouldStopStreaming: Bool
    public let reason: PowerOffAutoStopReason
    public let archivedTrip: CustomTripArchiveSummary?
    public let recordedTrip: RecordedTrip?
    public let frozenPacket: FrozenTripArchivePacket?

    public init(
        shouldStopStreaming: Bool,
        reason: PowerOffAutoStopReason,
        archivedTrip: CustomTripArchiveSummary?,
        recordedTrip: RecordedTrip? = nil,
        frozenPacket: FrozenTripArchivePacket? = nil
    ) {
        self.shouldStopStreaming = shouldStopStreaming
        self.reason = reason
        self.archivedTrip = archivedTrip
        self.recordedTrip = recordedTrip
        self.frozenPacket = frozenPacket
    }
}

/// Configuration for `CustomRideSessionHub`.
public struct CustomRideSessionConfig: Equatable, Sendable {
    /// Fallback nominal pack capacity (Wh) when BMS does not report `designCapacityAh`.
    public var fallbackNominalPackWh: Double = 2160.0
    /// Enable automatic stop-streaming & trip archiving after vehicle power-off / BLE disconnect.
    /// Explicitly NEVER auto-starts streaming on wake-up.
    public var autoStopOnPowerOffEnabled: Bool = true
    /// Debounce confirmation window before triggering stop-streaming & trip archive (seconds).
    public var powerOffDebounceSec: TimeInterval = 5.0
    /// Minimum trip distance (km) to keep when archiving (shorter moves are discarded).
    public var minimumArchiveDistanceKm: Double = 0.10
    /// Maximum age (seconds) before YYBMS telemetry is treated as stale and excluded from power integration.
    public var bmsMaxAgeSec: TimeInterval = 5.0
    /// Independent maximum age (seconds) for slowly-changing BMS SOC / remaining capacity fields.
    /// Matches Yanyang BMS 4s+ slow polling cadence without relaxing the 5s power integration gate.
    public var bmsSocMaxAgeSec: TimeInterval = 15.0
    /// Maximum age (seconds) for fallback GPS speed to contribute to distance integration.
    public var maxGPSAgeForDistanceSec: TimeInterval = 3.0
    /// Maximum age (seconds) for vehicle/controller power reading before treated as stale.
    public var vehiclePowerMaxAgeSec: TimeInterval = 6.0
    /// Optional explicit user-configured nominal pack voltage (V).
    public var configuredNominalVoltage: Double? = nil
    /// Optional explicit user-confirmed default battery pack profile.
    public var defaultBatteryProfile: CustomBatteryPackProfile? = nil

    public init(
        fallbackNominalPackWh: Double = 2160.0,
        autoStopOnPowerOffEnabled: Bool = true,
        powerOffDebounceSec: TimeInterval = 5.0,
        minimumArchiveDistanceKm: Double = 0.10,
        bmsMaxAgeSec: TimeInterval = 5.0,
        bmsSocMaxAgeSec: TimeInterval = 15.0,
        maxGPSAgeForDistanceSec: TimeInterval = 3.0,
        vehiclePowerMaxAgeSec: TimeInterval = 6.0,
        configuredNominalVoltage: Double? = nil,
        defaultBatteryProfile: CustomBatteryPackProfile? = nil
    ) {
        self.fallbackNominalPackWh = fallbackNominalPackWh
        self.autoStopOnPowerOffEnabled = autoStopOnPowerOffEnabled
        self.powerOffDebounceSec = powerOffDebounceSec
        self.minimumArchiveDistanceKm = minimumArchiveDistanceKm
        self.bmsMaxAgeSec = bmsMaxAgeSec
        self.bmsSocMaxAgeSec = bmsSocMaxAgeSec
        self.maxGPSAgeForDistanceSec = maxGPSAgeForDistanceSec
        self.vehiclePowerMaxAgeSec = vehiclePowerMaxAgeSec
        self.configuredNominalVoltage = configuredNominalVoltage
        self.defaultBatteryProfile = defaultBatteryProfile
    }
}

/// Unified, renderer-decoupled ride telemetry & session hub.
///
/// Key guarantees:
/// - **Renderer decoupled**: `CustomOverlayHub.drawPostFrame` only reads immutable `CustomRideOverlaySnapshot`
///   and NEVER mutates ride session state. Demo rides and theme gallery previews are strictly isolated.
/// - **Single-source distance integration**: Integrates calibrated Hall/controller speed as primary source
///   (and fresh valid GPS speed as fallback) using monotonic uptime `dt`. Vehicle 100m-quantized `tripDistanceKm`
///   is tracked solely for calibration cross-check and NEVER double-counted.
/// - **BMS freshness**: Stale BMS telemetry (> `bmsMaxAgeSec`) is never integrated even if BLE remains connected;
///   power seamlessly falls back to fresh vehicle BLE power or skips integration.
/// - **Per-device nominal voltage**: Prefers user config or reliable BMS cell spec (persisted per device),
///   never permanently locking battery spec from instantaneous terminal voltage.
public final class CustomRideSessionHub: @unchecked Sendable {
    public static let shared = CustomRideSessionHub()

    public static let powerDeadbandWatts: Double = 15.0
    public static let maxIntegrationDtSec: TimeInterval = 5.0
    public static let minWindowDistanceKm: Double = 0.30
    public static let maxWindowDistanceKm: Double = 5.00
    public static let windowSampleStepKm: Double = 0.02
    public static let minReasonableWhPerKm: Double = 5.0
    public static let maxReasonableWhPerKm: Double = 250.0
    public static let maxReasonableRangeKm: Double = 500.0
    public static let rideStartSpeedThresholdKmh: Double = 3.0
    public static let trackSampleIntervalSec: TimeInterval = 1.0
    public static let trackSampleMinDisplacementMeters: Double = 5.0

    private struct EnergyWindowSample {
        let cumKm: Double
        let cumConsumedWh: Double
        let cumRegenWh: Double
    }

    private let lock = NSLock()

    // Configuration
    private var _config = CustomRideSessionConfig()

    // Latest BMS snapshot observed from telemetry layer
    private var _bmsTelemetry: BMSTelemetry?
    private var _bmsConnected: Bool = false
    private var _bmsUpdatedAt: TimeInterval?
    private var _bmsUpdatedMonotonicUptime: TimeInterval?
    /// Last explicit monotonic uptime observed on `updateBMSTelemetry` (never polluted by wall-clock fallback).
    private var _bmsLastExplicitMonotonicUptime: TimeInterval?
    /// Last explicit sample capture wall-clock timestamp observed on `updateBMSTelemetry` (never mixed with delivery `at:`).
    private var _bmsLastCaptureWallTimestamp: TimeInterval?
    /// Last capture-time BMS connection generation observed on `updateBMSTelemetry` (never minted at delivery).
    private var _bmsLastConnectionGeneration: UInt64?
    private var _bmsPowerUpdatedMonotonicUptime: TimeInterval?
    private var _bmsSocUpdatedMonotonicUptime: TimeInterval?
    private var _bmsRemainingAhUpdatedMonotonicUptime: TimeInterval?
    /// Monotonic uptime of the last BMS power frame present when the previous session was reset/archived.
    /// Prevents a previous trip's still-cached BMS power frame from bleeding into a new session's integration or peaks
    /// while preserving `_bmsTelemetry` for live display without disconnecting BLE.
    private var lastResetBMSPowerMonotonicUptime: TimeInterval?
    private var _bmsDeviceId: String?

    // Per-device user-confirmed battery specs persisted strictly by stable device UUID
    private var _persistedBatteryProfilesByUUID: [String: CustomBatteryPackProfile] = [:]
    private var _persistedNominalVoltageByDevice: [String: Double] = [:]
    private var _lastResolvedNominalVoltageSource: NominalVoltageSource = .defaultFallback
    private var _lastResolvedDeviceUUID: String?
    private var _vehicleBleConnected: Bool = false
    private var _vehicleBleDeviceId: String?
    private var _rawVehicleBleSocPercent: Int?
    private var _rawVehicleBleSocUpdatedUptime: TimeInterval?
    private var _onDeviceNominalVoltageLearned: ((String, Double) -> Void)?
    private var _onDeviceBatteryProfileUpdated: ((String, CustomBatteryPackProfile?) -> Void)?
    private var sessionLockedTransientNominalV: Double? = nil

    // Energy & rolling window state (integrated strictly via monotonic uptime)
    private var lastMonotonicUptimeSec: TimeInterval?
    private var lastValidPowerWatts: Double?
    private var lastValidPowerMonotonicUptime: TimeInterval?
    private var sessionStartRemainingAh: Double?
    private var sessionLatestRemainingAh: Double?
    private var sessionVoltageSumV: Double = 0.0
    private var sessionVoltageSampleCount: Int = 0
    private var sessionMovingDurationSec: Double = 0.0
    private var sessionElevationAccumulator = RideElevationAccumulator()
    private var sessionStartSocPercent: Int?
    private var sessionLatestSocPercent: Int?
    private var sessionStartVoltageV: Double?
    private var sessionLatestVoltageV: Double?
    private var sessionMinFrontTireBar: Double?
    private var sessionMinRearTireBar: Double?
    private var sessionWeatherText: String?
    private var sessionAmbientTempC: Double?
    private var lastVehicleOdoKm: Double?
    private var lastObservedOdoUpdateUptime: TimeInterval?
    private var lastBleConnected: Bool = false
    private var observedVehicleOdoDeltaKm: Double = 0.0
    private var pairedValidOdoDeltaKm: Double = 0.0
    private var pairedValidGpsDeltaKm: Double = 0.0
    private var pairedValidDurationSec: Double = 0.0
    /// DIST-07: Dedicated paired odometer anchor, completely decoupled from independent raw `lastVehicleOdoKm`.
    /// Invalidated simultaneously with `lastPairedGpsSample` on any GPS or odometer interruption.
    private var pairedOdoAnchorKm: Double? = nil
    private var pairedOdoAnchorUptime: TimeInterval? = nil
    /// DIST-05 / DIST-11: Unconfirmed GPS distance & duration accumulated since the last REAL Ninebot odometer packet.
    /// Committed ONLY when a subsequent valid Ninebot odometer packet arrives AND monotonic GPS fix time covers
    /// the odometer right endpoint (`odoUpdateUptime - gpsFixUptime <= 1.2s`); discarded on timeout/disconnect/gap/drift/archive.
    private static let maxOdoRightEndpointGpsLagSec: TimeInterval = 1.2
    private var pendingPairedGpsDeltaKm: Double = 0.0
    private var pendingPairedDurationSec: Double = 0.0
    private var lastPairedGpsSample: (lat: Double, lon: Double, fixKeyTime: TimeInterval, fixUptimeSec: TimeInterval, speedKmh: Double)? = nil
    private var stagedPairedOdoClose: (odoKm: Double, odoUptime: TimeInterval)? = nil
    private var lastSeenGpsFixKeyTime: TimeInterval? = nil
    private var inActivePairedSegment: Bool = false
    private var sessionPairedSegmentCount: Int = 0
    private var sessionOdoResetOrJumpCount: Int = 0
    private var sessionBleDisconnectCount: Int = 0
    private var sessionMidTripOdoMultiplierChanged: Bool = false
    /// DIST-10: Collection-time interval completeness evidence (start gap, explicit disruption/re-anchor, unclosed tail).
    private var sessionHasEverAnchoredPairedInterval: Bool = false
    private var sessionHadLeadingUnpairedInterval: Bool = false
    private var sessionPairedDisruptionCount: Int = 0
    private var sessionLeadingGpsAnchor: (lat: Double, lon: Double, fixKeyTime: TimeInterval)? = nil
    private var sessionLeadingUnpairedGpsKm: Double = 0.0
    private var sessionLeadingUnpairedDurationSec: Double = 0.0
    private var currentOdometerMultiplier: Double = OdometerCalibrationConstants.defaultMultiplier
    private var currentOdometerFollowsHall: Bool = true
    private var frozenOdometerSnapshotsBySessionId: [String: RideTripOdometerSnapshot] = [:]
    private var sessionDistanceKm: Double = 0.0
    private var consumedWh: Double = 0.0
    private var regenWh: Double = 0.0
    private var energyWindow: [EnergyWindowSample] = [EnergyWindowSample(cumKm: 0, cumConsumedWh: 0, cumRegenWh: 0)]
    private var latestMetrics = CustomEnergyMetrics()

    // Session summary & extremes tracking
    private var sessionActive: Bool = false
    /// Tracks whether the current ride session has ever seen a credible powered-on vehicle, controller, or BMS.
    /// Pure-GPS streaming sessions (`false`) archive on `stop_streaming`; vehicle-backed sessions (`true`)
    /// continue recording in background until 5-second power-off / BLE-disconnect debounce.
    private var sessionHasEverConnectedValidVehicle: Bool = false
    /// Tracks whether the active session was armed via an unknown-power vehicle BLE link with valid speed.
    private var sessionArmedByUnknownPowerVehicleBLE: Bool = false
    private var sessionId: String? = nil {
        didSet {
            if self === CustomRideSessionHub.shared {
                CustomDiagnosticLogStore.shared.setActiveSessionId(sessionId)
            }
        }
    }
    private var sessionStartedAt: TimeInterval?
    private var sessionLastActiveWallTimestamp: TimeInterval?
    private var sessionStartedMonotonicUptime: TimeInterval?
    private var accumulatedActiveDurationSec: TimeInterval = 0.0
    private var sessionDeviceId: String? = nil
    private var sessionMaxSpeedKmh: Double = 0.0
    private var sessionPeakPowerW: Double = 0.0
    private var sessionPeakRegenW: Double = 0.0
    private var sessionPeakDischargeCurrentA: Double = 0.0
    private var sessionPeakChargeCurrentA: Double = 0.0
    private var sessionMaxCellDeltaMv: Int?
    private var sessionMaxCellTempC: Double?
    private var sessionMaxMosTempC: Double?
    private var archivedTripsHistory: [CustomTripArchiveSummary] = []
    private var frozenOrArchivedSessionIds: Set<String> = []
    private var frozenOrArchivedSessionIdOrder: [String] = []

    // Stage 2 Blackbox live coordinate & sequenced trajectory (no 20,000 hard cap; supports bounded memory flushing)
    private var latestCoordinate: LiveTrackCoordinateSample?
    private var lastRecordedCoordFixUptime: TimeInterval?
    private var lastRecordedCoordSampleTimestamp: TimeInterval?
    private var bufferedTrackPoints: [SequencedTripTrackPoint] = []
    private var nextTrackSequence: Int = 1
    private var lastFlushedTrackSequence: Int = 0
    private var lastAppendedTrackPoint: TripTrackPoint? = nil

    // #10 Power-off / BLE-disconnect 5s debounce state
    private var hasSeenActiveVehicle: Bool = false
    private var pendingPowerOffSince: TimeInterval?
    private var pendingPowerOffReason: PowerOffAutoStopReason?
    private var hasTriggeredForCurrentOff: Bool = false

    // Custom diagnostic transition trackers (lock-protected, zero hot-path I/O)
    private var lastLoggedVehiclePowerState: VehiclePowerState?
    private var sessionValidGPSPointCount: Int = 0
    private var lastSessionSpeedSource: String = "unknown"

    // Optional archive & draft listeners (Stage 2 TripRecorderStore / TripDraftCoordinator / CustomFeatureStore)
    private var _onTripArchived: ((CustomTripArchiveSummary) -> Void)?
    private var _onRecordedTripArchived: ((RecordedTrip) -> Void)?
    private var _onSessionDirty: ((String, Int) -> Void)?
    private var _onShortSessionDiscarded: ((String) -> Void)?

    /// Single authoritative session-scoped historical battery snapshot coordinator.
    /// Strict lock order: `hub.lock -> batterySnapshotCoordinator.lock` (never reverse).
    public let batterySnapshotCoordinator: RideSessionBatterySnapshotCoordinator

    public init(
        config: CustomRideSessionConfig = CustomRideSessionConfig(),
        batterySnapshotCoordinator: RideSessionBatterySnapshotCoordinator = RideSessionBatterySnapshotCoordinator()
    ) {
        self._config = config
        self.batterySnapshotCoordinator = batterySnapshotCoordinator
    }

    public var config: CustomRideSessionConfig {
        get { lock.withLock { _config } }
        set { lock.withLock { _config = newValue } }
    }

    public func setOnTripArchived(_ handler: ((CustomTripArchiveSummary) -> Void)?) {
        lock.withLock { _onTripArchived = handler }
    }

    public func setOnRecordedTripArchived(_ handler: ((RecordedTrip) -> Void)?) {
        lock.withLock { _onRecordedTripArchived = handler }
    }

    /// Notified outside the lock whenever an active session records new telemetry or track points.
    /// Arguments: `(sessionId, unflushedTrackPointCount)`.
    public func setOnSessionDirty(_ handler: ((String, Int) -> Void)?) {
        lock.withLock { _onSessionDirty = handler }
    }

    /// Notified outside the lock when an active session is discarded for being shorter than `minimumArchiveDistanceKm`.
    public func setOnShortSessionDiscarded(_ handler: ((String) -> Void)?) {
        lock.withLock { _onShortSessionDiscarded = handler }
    }

    public func setOnDeviceNominalVoltageLearned(_ handler: ((String, Double) -> Void)?) {
        lock.withLock { _onDeviceNominalVoltageLearned = handler }
    }

    public func setOnDeviceBatteryProfileUpdated(_ handler: ((String, CustomBatteryPackProfile?) -> Void)?) {
        lock.withLock { _onDeviceBatteryProfileUpdated = handler }
    }

    /// Validates that a device identifier is a stable UUID (e.g. CoreBluetooth peripheral UUID)
    /// and NOT a mutable advertised device name.
    public static func isValidStableDeviceUUID(_ deviceId: String?) -> Bool {
        guard let raw = deviceId?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return false
        }
        return UUID(uuidString: raw) != nil
    }

    /// Single source of truth for resolving the active battery profile target.
    /// Priority: online BMS UUID > online vehicle BLE UUID > offline preferred BMS UUID > global default.
    public static func resolveBatteryProfileTarget(
        onlineBMSDeviceUUID: String?,
        onlineVehicleBLEDeviceUUID: String?,
        preferredBMSDeviceUUID: String?
    ) -> CustomBatteryProfileTarget {
        if isValidStableDeviceUUID(onlineBMSDeviceUUID),
           let uuid = onlineBMSDeviceUUID?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() {
            return .onlineBMS(uuid)
        }
        if isValidStableDeviceUUID(onlineVehicleBLEDeviceUUID),
           let uuid = onlineVehicleBLEDeviceUUID?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() {
            return .onlineVehicleBLE(uuid)
        }
        if isValidStableDeviceUUID(preferredBMSDeviceUUID),
           let uuid = preferredBMSDeviceUUID?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() {
            return .offlinePreferredBMS(uuid)
        }
        return .globalDefault
    }

    /// Loads per-device user-confirmed battery pack profiles (keyed strictly by stable device UUID).
    public func setPersistedBatteryProfiles(_ map: [String: CustomBatteryPackProfile]) {
        lock.withLock {
            for (k, profile) in map where Self.isValidStableDeviceUUID(k) && profile.isUserConfirmed {
                let normKey = k.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                _persistedBatteryProfilesByUUID[normKey] = profile
                if let v = profile.effectiveNominalVoltageV {
                    _persistedNominalVoltageByDevice[normKey] = v
                }
            }
        }
    }

    /// Persists an explicit user-confirmed battery pack profile for a stable device UUID.
    /// Rejects non-UUID device names and unconfirmed profiles.
    @discardableResult
    public func setUserConfirmedBatteryProfile(
        _ profile: CustomBatteryPackProfile?,
        forDeviceUUID deviceUUID: String,
        allowActiveSessionBackfill: Bool = true
    ) -> Bool {
        guard Self.isValidStableDeviceUUID(deviceUUID) else { return false }
        let normKey = deviceUUID.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if let profile, !profile.isUserConfirmed {
            return false
        }
        var callback: ((String, CustomBatteryPackProfile?) -> Void)?
        lock.withLock {
            if let profile {
                _persistedBatteryProfilesByUUID[normKey] = profile
                if let v = profile.effectiveNominalVoltageV {
                    _persistedNominalVoltageByDevice[normKey] = v
                } else {
                    _persistedNominalVoltageByDevice.removeValue(forKey: normKey)
                }
                // V3-03e: Backfill active session ONLY when the save target represents an online BMS
                // (`allowActiveSessionBackfill == true`) AND the session coordinator confirms live
                // backfill eligibility for `normKey` (never relying on stale `_bmsConnected` cache).
                if allowActiveSessionBackfill, sessionActive, let sid = sessionId {
                    batterySnapshotCoordinator.updateConfirmedProfileIfObserved(
                        sessionId: sid,
                        deviceUUID: normKey,
                        profile: profile
                    )
                }
            } else {
                _persistedBatteryProfilesByUUID.removeValue(forKey: normKey)
                _persistedNominalVoltageByDevice.removeValue(forKey: normKey)
            }
            callback = _onDeviceBatteryProfileUpdated
        }
        callback?(normKey, profile)
        return true
    }

    public func batteryProfile(forDeviceUUID deviceUUID: String) -> CustomBatteryPackProfile? {
        guard Self.isValidStableDeviceUUID(deviceUUID) else { return nil }
        let normKey = deviceUUID.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return lock.withLock { _persistedBatteryProfilesByUUID[normKey] }
    }

    /// Loads or updates per-device persisted nominal voltages (strictly keyed by stable device UUID).
    public func setPersistedNominalVoltages(_ map: [String: Double]) {
        lock.withLock {
            for (k, v) in map where Self.isValidStableDeviceUUID(k) && v.isFinite && v >= 24.0 && v <= 120.0 {
                let normKey = k.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                _persistedNominalVoltageByDevice[normKey] = v
            }
        }
    }

    /// Explicitly persists a user-confirmed nominal voltage for a stable device UUID (rejects device names).
    public func setNominalVoltage(_ voltage: Double?, forDeviceId deviceId: String) {
        guard Self.isValidStableDeviceUUID(deviceId) else { return }
        let normKey = deviceId.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        var callback: ((String, Double) -> Void)?
        lock.withLock {
            if let v = voltage, v.isFinite, v >= 24.0, v <= 120.0 {
                _persistedNominalVoltageByDevice[normKey] = v
                var existing = _persistedBatteryProfilesByUUID[normKey] ?? CustomBatteryPackProfile(isUserConfirmed: true)
                existing.nominalVoltageV = v
                existing.isUserConfirmed = true
                _persistedBatteryProfilesByUUID[normKey] = existing
                callback = _onDeviceNominalVoltageLearned
            } else {
                _persistedNominalVoltageByDevice.removeValue(forKey: normKey)
                _persistedBatteryProfilesByUUID.removeValue(forKey: normKey)
            }
        }
        if let v = voltage, let cb = callback {
            cb(normKey, v)
        }
    }

    public func persistedNominalVoltage(forDeviceId deviceId: String) -> Double? {
        guard Self.isValidStableDeviceUUID(deviceId) else { return nil }
        let normKey = deviceId.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return lock.withLock {
            _persistedBatteryProfilesByUUID[normKey]?.effectiveNominalVoltageV ?? _persistedNominalVoltageByDevice[normKey]
        }
    }

    public var lastResolvedNominalVoltageSource: NominalVoltageSource {
        lock.withLock { _lastResolvedNominalVoltageSource }
    }

    public var latestEnergyMetrics: CustomEnergyMetrics {
        lock.withLock { latestMetrics }
    }

    public var archivedTrips: [CustomTripArchiveSummary] {
        lock.withLock { archivedTripsHistory }
    }

    public var isPowerOffCountdownActive: Bool {
        lock.withLock { pendingPowerOffSince != nil }
    }

    public var currentSessionId: String? {
        lock.withLock { sessionId }
    }

    public var totalRecordedTrackPointCount: Int {
        lock.withLock { max(0, nextTrackSequence - 1) }
    }

    public var currentSessionTrackPointCount: Int {
        lock.withLock { max(0, nextTrackSequence - 1) }
    }

    public var inMemoryTrackPointCount: Int {
        lock.withLock { bufferedTrackPoints.count }
    }

    public var currentSessionDurationSec: TimeInterval {
        lock.withLock { accumulatedActiveDurationSec }
    }

    public var currentSessionDistanceKm: Double {
        lock.withLock { sessionDistanceKm }
    }

    public var isSessionActive: Bool {
        lock.withLock { sessionActive }
    }

    public var hasEverConnectedValidVehicleInCurrentSession: Bool {
        lock.withLock { sessionActive && sessionHasEverConnectedValidVehicle }
    }

    /// True only when an active session has never connected to a valid vehicle (pure-GPS streaming)
    /// and should therefore archive immediately when screen casting stops.
    public var shouldArchiveOnStopStreaming: Bool {
        lock.withLock { sessionActive && !sessionHasEverConnectedValidVehicle }
    }

    /// Exports a consistent read-only draft snapshot of the active session for background disk flushing.
    /// Never performs any disk I/O.
    public func captureActiveDraftSnapshot() -> ActiveTripDraftSnapshot? {
        lock.withLock {
            guard sessionActive, let sid = sessionId else { return nil }
            let started = sessionStartedAt ?? sessionLastActiveWallTimestamp ?? Date().timeIntervalSince1970
            let lastWall = max(started, sessionLastActiveWallTimestamp ?? started)
            let unflushed = bufferedTrackPoints.filter { $0.seq > lastFlushedTrackSequence }
            return ActiveTripDraftSnapshot(
                sessionId: sid,
                startedAt: started,
                lastActiveWallTimestamp: lastWall,
                accumulatedActiveDurationSec: accumulatedActiveDurationSec,
                distanceKm: sessionDistanceKm,
                consumedWh: consumedWh,
                regenWh: regenWh,
                maxSpeedKmh: sessionMaxSpeedKmh,
                peakPowerWatts: sessionPeakPowerW,
                peakRegenWatts: sessionPeakRegenW,
                peakDischargeCurrentA: sessionPeakDischargeCurrentA,
                peakChargeCurrentA: sessionPeakChargeCurrentA,
                maxCellDeltaMv: sessionMaxCellDeltaMv,
                maxCellTempC: sessionMaxCellTempC,
                maxMosTempC: sessionMaxMosTempC,
                vehicleOdometerCheckDeltaKm: observedVehicleOdoDeltaKm,
                deviceId: sessionDeviceId ?? _bmsDeviceId,
                totalRecordedTrackPointCount: max(0, nextTrackSequence - 1),
                unflushedTrackPoints: unflushed,
                lastFlushedSequence: lastFlushedTrackSequence
            )
        }
    }

    /// Releases already-persisted track points from memory for the specified `sessionId`.
    /// Strictly guarded by `sessionId` so an async flush of a previous session can NEVER affect a newer active session.
    public func markTrackPointsFlushed(sessionId targetSessionId: String, upToSequence seq: Int) {
        guard seq > 0 else { return }
        lock.withLock {
            guard sessionActive, sessionId == targetSessionId else { return }
            if seq > lastFlushedTrackSequence {
                lastFlushedTrackSequence = seq
            }
            bufferedTrackPoints.removeAll { $0.seq <= lastFlushedTrackSequence }
        }
    }

    public var currentSessionMaxSpeedKmh: Double {
        lock.withLock { sessionMaxSpeedKmh }
    }

    public var vehicleOdometerCheckDeltaKm: Double {
        lock.withLock { observedVehicleOdoDeltaKm }
    }

    /// Read-only BMS coulomb-counter consumed capacity delta (Ah) for the current session.
    public var bmsConsumedAhDelta: Double? {
        lock.withLock {
            guard let start = sessionStartRemainingAh,
                  let latest = sessionLatestRemainingAh else {
                return nil
            }
            return start - latest
        }
    }

    /// Read-only BMS coulomb-counter estimated net energy (Wh) for the current session.
    public var bmsCrossCheckWh: Double? {
        bmsCoulombCrossCheck?.estimatedWh
    }

    /// Read-only BMS coulomb-counter cross-check comparing remaining Ah delta against integrated net Wh.
    public var bmsCoulombCrossCheck: CoulombCrossCheckResult? {
        lock.withLock {
            let avgV: Double? = sessionVoltageSampleCount > 0
                ? (sessionVoltageSumV / Double(sessionVoltageSampleCount))
                : nil
            return EnergyCredibilityPolicy.coulombCounterCrossCheck(
                startRemainingAh: sessionStartRemainingAh,
                endRemainingAh: sessionLatestRemainingAh,
                avgVoltageV: avgV,
                integratedNetWh: consumedWh - regenWh
            )
        }
    }

    /// Returns session-scoped BMS & power extremes for the YYBMS Health Detail page (#5).
    public func currentSessionBMSExtremes() -> CustomSessionBMSExtremes {
        lock.withLock {
            CustomSessionBMSExtremes(
                maxCellDeltaMv: sessionMaxCellDeltaMv,
                maxCellTempC: sessionMaxCellTempC,
                maxMosTempC: sessionMaxMosTempC,
                peakPowerWatts: sessionPeakPowerW,
                peakRegenWatts: sessionPeakRegenW,
                peakDischargeCurrentA: sessionPeakDischargeCurrentA,
                peakChargeCurrentA: sessionPeakChargeCurrentA
            )
        }
    }

    /// Updates the latest WGS-84 GPS coordinate observed by the app layer (for #6 Blackbox track sampling).
    /// Passing `nil` or `isValidFix: false` clears the cached coordinate so stale positions are never replayed.
    public func updateLiveCoordinate(
        latitude: Double?,
        longitude: Double?,
        altitudeMeters: Double = 0,
        fixUptimeSec: TimeInterval? = nil,
        sampleTimestampSec: TimeInterval? = nil,
        isValidFix: Bool = true,
        horizontalAccuracyMeters: Double? = nil
    ) {
        lock.withLock {
            if isValidFix,
               let lat = latitude, let lon = longitude,
               TripGeoMath.isValidCoordinate(latitude: lat, longitude: lon) {
                latestCoordinate = LiveTrackCoordinateSample(
                    latitude: lat,
                    longitude: lon,
                    altitudeMeters: altitudeMeters.isFinite ? altitudeMeters : 0,
                    fixUptimeSec: fixUptimeSec ?? ProcessInfo.processInfo.systemUptime,
                    sampleTimestampSec: sampleTimestampSec,
                    isValidFix: true,
                    horizontalAccuracyMeters: horizontalAccuracyMeters
                )
            } else {
                latestCoordinate = nil
            }
        }
    }

    /// Read-only query for the latest fresh valid WGS-84 GPS coordinate (returns `nil` if absent or stale).
    public func currentLiveCoordinate(
        atMonotonicUptime monotonicUptime: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) -> (latitude: Double, longitude: Double)? {
        lock.withLock {
            guard let coord = latestCoordinate,
                  coord.isValidFix,
                  TripGeoMath.isValidCoordinate(latitude: coord.latitude, longitude: coord.longitude) else {
                return nil
            }
            let age = monotonicUptime - coord.fixUptimeSec
            let maxAge = max(0.5, _config.maxGPSAgeForDistanceSec)
            guard age.isFinite, age >= -1.0, age <= maxAge else {
                return nil
            }
            return (coord.latitude, coord.longitude)
        }
    }

    /// Resets rolling energy metrics and active session accumulators (e.g. manual trip reset).
    /// Only discards unfrozen battery snapshot state for the active session; previously frozen
    /// snapshots awaiting async archive/retry are preserved.
    public func resetSession() {
        lock.withLock {
            let activeSid = sessionActive ? sessionId : nil
            resetSessionLocked()
            if let sid = activeSid {
                batterySnapshotCoordinator.discardUnfrozenSession(sessionId: sid)
            }
        }
    }

    /// Updates the latest YYBMS telemetry observed from the telemetry layer.
    ///
    /// - Parameters:
    ///   - telemetry: Latest parsed `BMSTelemetry`.
    ///   - connected: Whether BMS BLE transport is currently connected.
    ///   - timestamp: Notification delivery / observation wall-clock timestamp (seconds since 1970).
    ///   - monotonicUptime: Monotonic uptime when the BMS sample was captured (when `connected == true`)
    ///     or when the disconnect event occurred (when `connected == false`).
    ///   - captureWallTimestamp: Optional sample capture wall-clock timestamp comparable against wall-only
    ///     revocations. When `monotonicUptime` is present and `captureWallTimestamp` is `nil`, delivery
    ///     `timestamp` is NOT treated as capture wall clock for revocation recovery.
    ///   - connectionGeneration: Optional capture-time monotonic connection generation assigned by the
    ///     event source when the connection event or sample was acquired (never assigned at late delivery).
    ///   - deviceId: Optional BMS device identifier used to persist reliable cell-count nominal voltage.
    public func updateBMSTelemetry(
        _ telemetry: BMSTelemetry,
        connected: Bool,
        at timestamp: TimeInterval = Date().timeIntervalSince1970,
        monotonicUptime: TimeInterval? = nil,
        captureWallTimestamp: TimeInterval? = nil,
        connectionGeneration: UInt64? = nil,
        deviceId: String? = nil
    ) {
        var shouldBumpNavContext = false
        lock.withLock {
            let prevBmsConnected = _bmsConnected
            let prevBmsDeviceId = _bmsDeviceId
            defer {
                if _bmsConnected != prevBmsConnected || _bmsDeviceId != prevBmsDeviceId {
                    shouldBumpNavContext = true
                }
            }
            let hasInvalidExplicitMono: Bool = {
                if let m = monotonicUptime, !m.isFinite { return true }
                if monotonicUptime == nil, let tm = telemetry.lastUpdatedUptime, !tm.isFinite { return true }
                return false
            }()
            let explicitMono: TimeInterval? = {
                guard !hasInvalidExplicitMono else { return nil }
                let candidate = monotonicUptime ?? telemetry.lastUpdatedUptime
                if let c = candidate, c.isFinite { return c }
                return nil
            }()
            let hasInvalidCaptureWall = captureWallTimestamp.map { !$0.isFinite } ?? false
            let validCaptureWall: TimeInterval? = hasInvalidCaptureWall ? nil : captureWallTimestamp
            let validWall: TimeInterval? = timestamp.isFinite ? timestamp : nil

            let hasValidDeviceUUID = Self.isValidStableDeviceUUID(deviceId)
            // NAV-11C: Reject mismatched capture-time identity if caller attempts to re-tag a telemetry snapshot
            // with a different peripheral UUID or connection generation.
            if hasValidDeviceUUID,
               let sourceUUID = telemetry.sourceDeviceUUID,
               Self.isValidStableDeviceUUID(sourceUUID),
               let normDevice = deviceId?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() {
                let normSource = sourceUUID.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                if normDevice != normSource {
                    return
                }
            }
            if let explicitGen = connectionGeneration,
               let telemetryGen = telemetry.connectionGeneration,
               explicitGen != telemetryGen {
                return
            }
            let effectiveConnectionGeneration = connectionGeneration ?? telemetry.connectionGeneration
            let isRevocationEvent = !connected || !hasValidDeviceUUID

            // Cross-session isolation BEFORE any state mutation:
            // - Valid online (`!isRevocationEvent`): explicitMono > validCaptureWall > validWall.
            // - Revocation (`!connected` or missing/invalid UUID): ONLY reject as prior-session when
            //   explicit capture evidence (`explicitMono` or `validCaptureWall`) is present; never drop
            //   a delivery-wall-only compatibility revocation due to backward system wall-clock jumps.
            let membershipWallTimestamp: TimeInterval = isRevocationEvent
                ? (validCaptureWall ?? .nan)
                : (validCaptureWall ?? validWall ?? .nan)
            let canCheckMembership = !isRevocationEvent || explicitMono != nil || validCaptureWall != nil
            if sessionActive,
               canCheckMembership,
               !isBMSEventBelongingToCurrentSessionLocked(
                   eventMonotonicUptime: explicitMono,
                   eventWallTimestamp: membershipWallTimestamp
               ) {
                return
            }

            // Keep connection generation, monotonic, explicit capture wall, and delivery-only wall clocks
            // strictly separated for same-session out-of-order rejection (strict `<`, preserving equal semantics).
            let isOlderThanLatestBMS: Bool = {
                if let evGen = effectiveConnectionGeneration, let lastGen = _bmsLastConnectionGeneration {
                    if evGen < lastGen { return true }
                    if evGen > lastGen { return false }
                }
                if let evMono = explicitMono {
                    if let lastMono = _bmsLastExplicitMonotonicUptime, lastMono.isFinite, evMono < lastMono {
                        return true
                    }
                    return false
                }
                if let captureWall = validCaptureWall {
                    if let lastCaptureWall = _bmsLastCaptureWallTimestamp, lastCaptureWall.isFinite, captureWall < lastCaptureWall {
                        return true
                    }
                    return false
                }
                if let wall = validWall, let lastWall = _bmsUpdatedAt, lastWall.isFinite, wall < lastWall {
                    return true
                }
                return false
            }()

            // A same-session revocation can ONLY be proven stale by a strictly older connection generation
            // (`evGen < lastGen`) or a comparable strictly older monotonic clock (`evMono < lastMono`).
            // Equal generation (`evGen == lastGen`) without `explicitMono` MUST NOT rely on non-monotonic
            // wall clock comparison to discard a rollback revocation.
            let isStrictlyOlderRevocation: Bool = {
                if let evGen = effectiveConnectionGeneration, let lastGen = _bmsLastConnectionGeneration {
                    if evGen < lastGen { return true }
                    if evGen > lastGen { return false }
                }
                if let evMono = explicitMono, let lastMono = _bmsLastExplicitMonotonicUptime, lastMono.isFinite {
                    return evMono < lastMono
                }
                return false
            }()

            if connected {
                if hasInvalidExplicitMono || validWall == nil || hasInvalidCaptureWall {
                    // Reject non-finite timestamps without polluting watermarks, while still reporting any
                    // valid BMS UUID belonging to the current session for multi-battery conflict detection.
                    if sessionActive, let sid = sessionId,
                       hasValidDeviceUUID,
                       let normId = deviceId?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() {
                        batterySnapshotCoordinator.recordObservedTarget(
                            sessionId: sid,
                            target: .onlineBMS(normId),
                            confirmedProfile: nil,
                            eventUptime: monotonicUptime ?? telemetry.lastUpdatedUptime,
                            wallTimestamp: hasInvalidCaptureWall ? captureWallTimestamp : timestamp
                        )
                    }
                    return
                }
                if isOlderThanLatestBMS {
                    if hasValidDeviceUUID {
                        // Do not overwrite newer live BMS telemetry/watermarks, but still preserve same-session
                        // multi-battery conflict detection without allowing snapshot capture or eligibility restore.
                        if sessionActive, let sid = sessionId,
                           let normId = deviceId?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() {
                            batterySnapshotCoordinator.recordObservedTarget(
                                sessionId: sid,
                                target: .onlineBMS(normId),
                                confirmedProfile: nil,
                                eventUptime: explicitMono,
                                wallTimestamp: (explicitMono != nil) ? validCaptureWall : (validCaptureWall ?? validWall),
                                allowSnapshotCapture: false
                            )
                        }
                        return
                    }
                    // Identity-invalidation revocation (`connected == true` with missing/invalid UUID):
                    // reject as same-session out-of-order ONLY when strictly older generation or monotonic
                    // clock proves it predates the latest accepted BMS state. Same-generation or generationless
                    // monotonic-less revocations (including wall-clock rollbacks) MUST conservatively clear
                    // `_bmsDeviceId` and revoke coordinator backfill eligibility without corrupting newer
                    // telemetry watermarks.
                    if isStrictlyOlderRevocation {
                        return
                    }
                    if _bmsDeviceId != nil {
                        _bmsDeviceId = nil
                        sessionLockedTransientNominalV = nil
                    }
                    if let evGen = effectiveConnectionGeneration {
                        _bmsLastConnectionGeneration = max(_bmsLastConnectionGeneration ?? evGen, evGen)
                    }
                    if sessionActive, let sid = sessionId {
                        batterySnapshotCoordinator.revokeBackfillEligibility(
                            sessionId: sid,
                            eventUptime: nil,
                            wallTimestamp: validCaptureWall ?? validWall,
                            isWallTimestampExplicitCapture: validCaptureWall != nil,
                            connectionGeneration: effectiveConnectionGeneration
                        )
                    }
                    return
                }
                _bmsConnected = true
                if hasValidDeviceUUID,
                   let normId = deviceId?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() {
                    if _bmsDeviceId != normId {
                        sessionLockedTransientNominalV = nil
                    }
                    _bmsDeviceId = normId
                } else if _bmsDeviceId != nil {
                    // Connected without a valid BMS UUID: clear any stale previous BMS UUID.
                    _bmsDeviceId = nil
                    sessionLockedTransientNominalV = nil
                }
                // If captureWallTimestamp > delivery timestamp (`at:`), a backward wall-clock jump
                // occurred between sample capture and delivery, so captureWallTimestamp belongs to a
                // pre-rollback wall-clock epoch and cannot prove ordering against a post-rollback
                // wall-only revocation (nor should it advance `_bmsLastCaptureWallTimestamp`).
                let isCaptureWallComparableToDelivery: Bool = {
                    guard let captureWall = validCaptureWall else { return false }
                    guard let deliveryWall = validWall else { return true }
                    return captureWall <= deliveryWall
                }()
                _bmsTelemetry = telemetry
                _bmsUpdatedAt = timestamp
                let generalUptime = explicitMono ?? validCaptureWall ?? timestamp
                _bmsUpdatedMonotonicUptime = generalUptime
                if let evMono = explicitMono {
                    _bmsLastExplicitMonotonicUptime = evMono
                }
                if isCaptureWallComparableToDelivery, let captureWall = validCaptureWall {
                    _bmsLastCaptureWallTimestamp = captureWall
                }
                if let evGen = effectiveConnectionGeneration {
                    _bmsLastConnectionGeneration = max(_bmsLastConnectionGeneration ?? evGen, evGen)
                }
                if let explicitPowerUptime = telemetry.powerUpdatedUptime, explicitPowerUptime.isFinite {
                    _bmsPowerUpdatedMonotonicUptime = explicitPowerUptime
                } else if telemetry.dischargePowerWatts != nil {
                    _bmsPowerUpdatedMonotonicUptime = generalUptime
                } else {
                    _bmsPowerUpdatedMonotonicUptime = nil
                }
                if _bmsDeviceId != prevBmsDeviceId {
                    _bmsSocUpdatedMonotonicUptime = nil
                    _bmsRemainingAhUpdatedMonotonicUptime = nil
                }
                if let socUpd = telemetry.effectiveSocUpdatedUptime, socUpd.isFinite {
                    _bmsSocUpdatedMonotonicUptime = socUpd
                } else if telemetry.socPercent == nil {
                    _bmsSocUpdatedMonotonicUptime = nil
                }
                if let remAhUpd = telemetry.effectiveRemainingCapacityUpdatedUptime, remAhUpd.isFinite {
                    _bmsRemainingAhUpdatedMonotonicUptime = remAhUpd
                } else if telemetry.remainingCapacityAh == nil || telemetry.isRemainingCapacityDerivedFromSoc {
                    _bmsRemainingAhUpdatedMonotonicUptime = nil
                }
                if sessionActive {
                    let powerFresh = isBMSPowerEligibleForCurrentSessionLocked(atMonotonicUptime: generalUptime)
                    updateSessionBMSExtremesLocked(telemetry, includePowerExtremes: powerFresh)
                    // V3-03d / V3-03g: Any credible online BMS telemetry adopted into the active session's stats
                    // must also be recorded in the session snapshot coordinator under hub.lock -> coordinator.lock.
                    if let sid = sessionId {
                        // When a monotonic capture time is supplied, `at:` is notification delivery time,
                        // NOT capture wall clock, so only an explicit `captureWallTimestamp` comparable to
                        // delivery time can prove ordering against a wall-only revocation. Similarly, when
                        // `captureWallTimestamp > deliveryWall`, a backward clock jump separates capture and
                        // delivery, so neither wall clock may be used to clear a post-rollback revocation.
                        let coordinatorWallTimestamp: TimeInterval? = {
                            if explicitMono != nil {
                                return isCaptureWallComparableToDelivery ? validCaptureWall : nil
                            }
                            if let captureWall = validCaptureWall {
                                return isCaptureWallComparableToDelivery ? captureWall : nil
                            }
                            return validWall
                        }()
                        if let normId = _bmsDeviceId {
                            batterySnapshotCoordinator.recordObservedTarget(
                                sessionId: sid,
                                target: .onlineBMS(normId),
                                confirmedProfile: _persistedBatteryProfilesByUUID[normId],
                                eventUptime: explicitMono,
                                wallTimestamp: coordinatorWallTimestamp,
                                connectionGeneration: connectionGeneration,
                                isAuthoritativeLiveSample: false
                            )
                        } else {
                            batterySnapshotCoordinator.revokeBackfillEligibility(
                                sessionId: sid,
                                eventUptime: explicitMono,
                                wallTimestamp: validCaptureWall ?? validWall,
                                isWallTimestampExplicitCapture: validCaptureWall != nil,
                                connectionGeneration: connectionGeneration
                            )
                        }
                    }
                }
                // NOTE: Unconfirmed BMS voltage/chemistry inferences are NEVER auto-persisted.
            } else {
                // Only reject a same-session out-of-order disconnect when strictly older connection generation
                // or monotonic clock (`explicitMono`) proves it predates the latest accepted BMS state.
                // Same-generation or generationless monotonic-less wall-clock disconnects (delivery-only OR
                // explicit capture wall rollback) must NOT be dropped on backward system wall-clock jumps.
                if isStrictlyOlderRevocation {
                    return
                }
                _bmsConnected = false
                _bmsTelemetry = nil
                _bmsUpdatedAt = nil
                _bmsUpdatedMonotonicUptime = nil
                _bmsLastExplicitMonotonicUptime = nil
                _bmsLastCaptureWallTimestamp = nil
                _bmsPowerUpdatedMonotonicUptime = nil
                _bmsSocUpdatedMonotonicUptime = nil
                _bmsRemainingAhUpdatedMonotonicUptime = nil
                lastResetBMSPowerMonotonicUptime = nil
                _bmsDeviceId = nil
                sessionLockedTransientNominalV = nil
                if let evGen = effectiveConnectionGeneration {
                    _bmsLastConnectionGeneration = max(_bmsLastConnectionGeneration ?? evGen, evGen)
                }
                if sessionActive, let sid = sessionId {
                    batterySnapshotCoordinator.revokeBackfillEligibility(
                        sessionId: sid,
                        eventUptime: explicitMono,
                        wallTimestamp: validCaptureWall ?? validWall,
                        isWallTimestampExplicitCapture: validCaptureWall != nil,
                        connectionGeneration: connectionGeneration
                    )
                }
            }
        }
        if shouldBumpNavContext {
            GlobalNavigationEnergyOverlay.bumpContextRevision()
        }
    }

    /// Returns the latest cached BMS telemetry and connection status (checking freshness when `monotonicUptime` is given).
    public func currentBMSState(atMonotonicUptime monotonicUptime: TimeInterval? = nil) -> (telemetry: BMSTelemetry?, connected: Bool) {
        lock.withLock {
            guard _bmsConnected, let tel = _bmsTelemetry else {
                return (nil, false)
            }
            if let now = monotonicUptime, !isBMSFreshLocked(atMonotonicUptime: now) {
                return (nil, false)
            }
            return (tel, true)
        }
    }

    /// Pure read-only snapshot for `CustomOverlayHub.drawPostFrame`. NEVER mutates session state.
    public func currentOverlaySnapshot(
        atMonotonicUptime monotonicUptime: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) -> CustomRideOverlaySnapshot {
        lock.withLock {
            let fresh = isBMSFreshLocked(atMonotonicUptime: monotonicUptime)
            return CustomRideOverlaySnapshot(
                energyMetrics: latestMetrics,
                bmsTelemetry: fresh ? _bmsTelemetry : nil,
                bmsConnected: _bmsConnected,
                bmsIsFresh: fresh
            )
        }
    }

    /// Updates the current odometer calibration multiplier configuration.
    /// If changed during an active ride session, marks `midTripMultiplierChanged = true` so this trip will not emit a suggestion.
    public func updateOdometerCalibrationSetting(effectiveMultiplier: Double, followsHall: Bool) {
        let clamped = OdometerCalibrationConstants.clampMultiplier(effectiveMultiplier)
        lock.withLock {
            if sessionActive && abs(clamped - currentOdometerMultiplier) > 1e-6 {
                sessionMidTripOdoMultiplierChanged = true
            }
            currentOdometerMultiplier = clamped
            currentOdometerFollowsHall = followsHall
        }
    }

    /// Consumes the frozen per-trip odometer calibration snapshot captured at archive freeze time (one-shot).
    public func consumeFrozenOdometerSnapshot(sessionId: String) -> RideTripOdometerSnapshot? {
        lock.withLock {
            frozenOdometerSnapshotsBySessionId.removeValue(forKey: sessionId)
        }
    }

    /// Updates the currently online Vehicle BLE device UUID (strictly cleared on disconnect, never mixed with BMS UUID).
    public func updateVehicleBLEConnection(connected: Bool, deviceId: String?) {
        let changed: Bool = lock.withLock {
            let newUUID: String? = (connected && Self.isValidStableDeviceUUID(deviceId))
                ? deviceId?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                : nil
            let didChange = (_vehicleBleConnected != connected) || (_vehicleBleDeviceId != newUUID)
            _vehicleBleConnected = connected
            _vehicleBleDeviceId = newUUID
            if !connected {
                _rawVehicleBleSocPercent = nil
                _rawVehicleBleSocUpdatedUptime = nil
            }
            return didChange
        }
        if changed {
            GlobalNavigationEnergyOverlay.bumpContextRevision()
        }
    }

    /// Updates raw, unsynthesized Ninebot vehicle BLE battery SOC + its monotonic sample uptime (45s freshness rule).
    /// Completely bypasses `BatteryTelemetryResolver` synthesized display battery% (NAV-05).
    public func updateVehicleBLEBatteryState(
        connected: Bool,
        deviceId: String?,
        rawSocPercent: Int?,
        socUpdatedUptime: TimeInterval?
    ) {
        let changed: Bool = lock.withLock {
            let newUUID: String? = (connected && Self.isValidStableDeviceUUID(deviceId))
                ? deviceId?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                : nil
            let didChange = (_vehicleBleConnected != connected) || (_vehicleBleDeviceId != newUUID)
            _vehicleBleConnected = connected
            _vehicleBleDeviceId = newUUID
            if connected, let soc = rawSocPercent, soc >= 0, soc <= 100 {
                _rawVehicleBleSocPercent = soc
                _rawVehicleBleSocUpdatedUptime = socUpdatedUptime
            } else {
                _rawVehicleBleSocPercent = nil
                _rawVehicleBleSocUpdatedUptime = nil
            }
            return didChange
        }
        if changed {
            GlobalNavigationEnergyOverlay.bumpContextRevision()
        }
    }

    /// Pure read-only live battery energy input for `NavigationEnergyPredictor`. NEVER mutates session state.
    ///
    /// NAV-02 / NAV-03 / NAV-05 invariants:
    /// - NEVER reads synthesized `snapshot.vehicleBatteryPercent` or `snapshot.batteryNominalVoltage` (which may contain stale 15s BMS, Xiaoha, or voltage-estimated display values).
    /// - BMS channel strictly checks `_bmsConnected && isBMSFreshLocked` (5s) + BMS UUID capacity.
    /// - Vehicle BLE channel strictly checks `_vehicleBleConnected` + raw Ninebot BLE SOC freshness (< 45s) + Vehicle BLE UUID capacity.
    /// - Both phone UI (`NavigationEnergyCardView`) and cast overlay (`CustomOverlayHub`) execute this identical single source of truth.
    public func currentBatteryEnergyInput(
        snapshot: TelemetrySnapshot = TelemetrySnapshot(),
        atMonotonicUptime monotonicUptime: TimeInterval = ProcessInfo.processInfo.systemUptime,
        deviceId: String? = nil,
        isDemoOrPreview: Bool = false
    ) -> LiveBatteryEnergyInput {
        let isolated = isDemoOrPreview || snapshot.isSimulated || snapshot.telemetrySource == .demo
        guard !isolated else {
            return LiveBatteryEnergyInput(isDemoOrPreview: true)
        }
        return lock.withLock {
            // NAV-08: Evaluate per-field freshness (default 15s via `bmsSocMaxAgeSec`) independently for BMS SOC
            // and remaining Ah so ongoing voltage/current/power frames NEVER extend expired SOC or remaining Ah,
            // while keeping the 5s power integration gate (`bmsMaxAgeSec`) untouched.
            let maxBmsSocAge = max(0.5, _config.bmsSocMaxAgeSec)
            func isFieldFresh(_ fieldUptime: TimeInterval?) -> Bool {
                guard _bmsConnected, let upd = fieldUptime, upd.isFinite else { return false }
                let age = monotonicUptime - upd
                return age.isFinite && age >= -1.0 && age <= maxBmsSocAge
            }
            let bmsSocFresh = isFieldFresh(_bmsSocUpdatedMonotonicUptime) && (_bmsTelemetry?.socPercent != nil)
            let bmsRemAhFresh = isFieldFresh(_bmsRemainingAhUpdatedMonotonicUptime)
                && (_bmsTelemetry?.remainingCapacityAh != nil)
                && !(_bmsTelemetry?.isRemainingCapacityDerivedFromSoc ?? false)
            let bmsEnergyFresh = bmsSocFresh || bmsRemAhFresh
            let bms = bmsEnergyFresh ? _bmsTelemetry : nil

            // Strictly isolate online BMS UUID vs online Vehicle BLE UUID
            let onlineBMSUUID: String? = {
                guard bmsEnergyFresh, let raw = _bmsDeviceId, Self.isValidStableDeviceUUID(raw) else { return nil }
                return raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            }()
            let vehicleConnected = _vehicleBleConnected
            let onlineVehicleUUID: String? = {
                guard vehicleConnected else { return nil }
                if let explicit = deviceId, Self.isValidStableDeviceUUID(explicit) {
                    return explicit.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                }
                if let tracked = _vehicleBleDeviceId, Self.isValidStableDeviceUUID(tracked) {
                    return tracked
                }
                return nil
            }()

            // Strict 45s freshness gate for raw Ninebot Vehicle BLE SOC (matches NinebotBLEProfile.freshReadings)
            let vehicleSocFresh: Int? = {
                guard vehicleConnected, let rawSoc = _rawVehicleBleSocPercent, rawSoc >= 0, rawSoc <= 100 else {
                    return nil
                }
                if let updatedAt = _rawVehicleBleSocUpdatedUptime {
                    guard updatedAt.isFinite, monotonicUptime >= updatedAt, (monotonicUptime - updatedAt) < 45.0 else {
                        return nil
                    }
                }
                return rawSoc
            }()

            let bmsProfile: CustomBatteryPackProfile? = onlineBMSUUID.flatMap { uuid in
                let p = _persistedBatteryProfilesByUUID[uuid]
                return (p?.isUserConfirmed == true) ? p : nil
            }
            let vehicleProfile: CustomBatteryPackProfile? = onlineVehicleUUID.flatMap { uuid in
                let p = _persistedBatteryProfilesByUUID[uuid]
                return (p?.isUserConfirmed == true) ? p : nil
            }

            // Pure read-only nominal voltage resolution for the BMS channel ONLY (never uses synthesized snapshot.batteryNominalVoltage).
            // Navigation energy calculation prefers explicit user-confirmed nominal voltage, otherwise exact `cellCount * perCellNominal`
            // without snapping to standard voltage tiers (e.g. 15S ternary lithium = 54.75V instead of 60V; 15S LFP = 48.0V).
            let bmsNominalV: Double? = {
                guard bmsEnergyFresh else { return nil }
                if let profileV = bmsProfile?.exactNominalVoltageV { return profileV }
                if let key = onlineBMSUUID,
                   let persistedV = _persistedNominalVoltageByDevice[key],
                   persistedV.isFinite, persistedV >= 24.0, persistedV <= 120.0 {
                    return persistedV
                }
                if let bms,
                   let cellV = Self.nominalVoltageFromBMSCellSpec(
                       bms,
                       chemistry: bmsProfile?.chemistry ?? bms.batteryChemistry,
                       snapToStandardTier: false
                   ) {
                    return cellV
                }
                return nil
            }()

            let activeOnlineUUID = onlineBMSUUID ?? onlineVehicleUUID

            return LiveBatteryEnergyInput(
                isDemoOrPreview: false,
                bmsConnected: _bmsConnected,
                bmsIsFresh: bmsEnergyFresh,
                bmsSocPercent: bmsSocFresh ? bms?.socPercent : nil,
                bmsRemainingAh: bmsRemAhFresh ? bms?.remainingCapacityAh : nil,
                bmsDesignAh: bmsEnergyFresh ? bms?.designCapacityAh : nil,
                bmsNominalVoltageV: bmsNominalV,
                vehicleBleConnected: vehicleConnected,
                vehicleSocPercent: vehicleSocFresh,
                activeDeviceUUID: activeOnlineUUID,
                confirmedProfilePackWh: nil,
                bmsConfirmedProfilePackWh: bmsProfile?.exactPackWh,
                vehicleConfirmedProfilePackWh: vehicleProfile?.exactPackWh
            )
        }
    }

    /// Primary telemetry ingestion entry point (called from telemetry pipeline, NEVER from renderers).
    ///
    /// Guarantees:
    /// - Demo/simulated/preview inputs are ignored without mutating real ride state.
    /// - All `dt` integrations use monotonic uptime so wall-clock jumps never reset or corrupt sessions.
    /// - Distance uses a single continuous source (calibrated Hall/controller speed primary, fresh GPS fallback);
    ///   vehicle 100m-quantized `tripDistanceKm` is tracked separately for verification only.
    /// - Stale BMS power (> `bmsMaxAgeSec`) is excluded from power integration.
    @discardableResult
    public func ingestTelemetry(_ input: LiveRideTelemetryInput) -> CustomEnergyMetrics {
        let snapshot = input.snapshot
        let mono = input.monotonicUptimeSec
        let wallTs = input.wallTimestampSec

        var dirtyCallback: ((String, Int) -> Void)?
        var dirtySessionId: String?
        var dirtyUnflushedCount: Int = 0

        let metrics: CustomEnergyMetrics = lock.withLock {
            // Strict isolation: simulated / demo / non-live frames NEVER touch real session state.
            guard input.isLiveSession,
                  !snapshot.isSimulated,
                  snapshot.telemetrySource != .demo,
                  mono.isFinite else {
                return latestMetrics
            }

            let validSpeedKmh = resolveDistanceSpeedKmhLocked(input: input)

            if lastLoggedVehiclePowerState != input.vehiclePowerState {
                let prevState = lastLoggedVehiclePowerState?.rawValue ?? "none"
                lastLoggedVehiclePowerState = input.vehiclePowerState
                CustomDiagnosticLogStore.shared.log(
                    level: .info,
                    module: .rideHub,
                    event: "vehicle_power_state_changed",
                    message: "Vehicle power state transitioned \(prevState) -> \(input.vehiclePowerState.rawValue)",
                    sessionId: sessionId ?? "",
                    kv: [
                        "from": prevState,
                        "to": input.vehiclePowerState.rawValue,
                        "ble": (input.ninebotBleConnected ?? snapshot.bleConnected) ? "true" : "false"
                    ]
                )
            }

            let effectiveNinebotConnectedForGate = input.ninebotBleConnected ?? snapshot.bleConnected
            let effectiveBmsConnectedForGate = input.bmsConnected ?? _bmsConnected
            let hasVehicleOrDashboardOrBmsLink = input.isStreaming
                || snapshot.dashboardConnected
                || effectiveNinebotConnectedForGate
                || effectiveBmsConnectedForGate
            let isValidVehiclePoweredOn = effectiveNinebotConnectedForGate && (input.vehiclePowerState == .poweredOn)
            let isVehicleExplicitlyPoweredOff = effectiveNinebotConnectedForGate && (input.vehiclePowerState == .poweredOff)
            let hasCredibleMotion = (validSpeedKmh ?? 0.0) > Self.rideStartSpeedThresholdKmh

            // Auto-start real session ONLY when connected to dashboard/streaming, vehicle BLE, or Yanyang BMS.
            // Never auto-start solely from phone GPS motion when no dashboard/vehicle/BMS is connected (prevents indoor GPS drift false trips).
            // Tri-state guard across ALL entry points:
            // - `.unknown` NEVER auto-starts solely from `bleConnected`.
            // - `.poweredOff` (locked vehicle) blocks stationary auto-start across streaming/dashboard/BLE until poweredOn or credible motion.
            var sessionJustStarted = false
            if !sessionActive {
                let rawShouldStart = input.isStreaming
                    || snapshot.dashboardConnected
                    || isValidVehiclePoweredOn
                    || (hasVehicleOrDashboardOrBmsLink && hasCredibleMotion)
                let shouldStart = isVehicleExplicitlyPoweredOff
                    ? (hasVehicleOrDashboardOrBmsLink && hasCredibleMotion)
                    : rawShouldStart
                guard shouldStart else {
                    lastBleConnected = effectiveNinebotConnectedForGate
                    lastMonotonicUptimeSec = nil
                    if !snapshot.hasGPSFix {
                        latestCoordinate = nil
                    }
                    latestMetrics = computeEnergyMetricsLocked(
                        snapshot: snapshot,
                        monotonicUptime: mono,
                        deviceId: input.deviceId,
                        configuredNominalVoltage: input.configuredNominalVoltage
                    )
                    return latestMetrics
                }
                sessionActive = true
                sessionHasEverConnectedValidVehicle = false
                sessionArmedByUnknownPowerVehicleBLE = false
                sessionJustStarted = true
                let newSid = UUID().uuidString
                sessionId = newSid
                sessionStartedAt = wallTs
                sessionLastActiveWallTimestamp = wallTs
                sessionStartedMonotonicUptime = mono
                accumulatedActiveDurationSec = 0.0
                sessionDeviceId = input.deviceId ?? _bmsDeviceId
                sessionValidGPSPointCount = 0
                lastSessionSpeedSource = snapshot.telemetrySource.rawValue
                // Re-anchor monotonic integration & odometer baseline when a new session starts.
                lastMonotonicUptimeSec = mono
                lastVehicleOdoKm = nil
                lastObservedOdoUpdateUptime = nil
                let triggerSource: String = {
                    if isVehicleExplicitlyPoweredOff { return "motion" }
                    if input.isStreaming { return "streaming" }
                    if snapshot.dashboardConnected { return "dashboard" }
                    if isValidVehiclePoweredOn { return "vehicle_powered_on" }
                    return "motion"
                }()
                CustomDiagnosticLogStore.shared.log(
                    level: .info,
                    module: .rideHub,
                    event: "session_started",
                    message: "Ride session started via \(triggerSource)",
                    sessionId: newSid,
                    kv: [
                        "trigger": triggerSource,
                        "power_state": input.vehiclePowerState.rawValue,
                        "speed_src": snapshot.telemetrySource.rawValue,
                        "streaming": input.isStreaming ? "true" : "false"
                    ]
                )
                invalidatePairedIntervalLocked()
                if isBMSFreshLocked(atMonotonicUptime: mono), let bms = _bmsTelemetry {
                    updateSessionBMSExtremesLocked(
                        bms,
                        includePowerExtremes: isBMSPowerEligibleForCurrentSessionLocked(atMonotonicUptime: mono)
                    )
                    // V3-03d / V3-03f: Record cached BMS identity adopted into the new session's extremes
                    // strictly for multi-battery conflict detection (never capturing a snapshot or granting
                    // backfill eligibility from a pre-session cache).
                    if let sid = sessionId,
                       let cachedBMS = _bmsDeviceId,
                       Self.isValidStableDeviceUUID(cachedBMS) {
                        batterySnapshotCoordinator.recordObservedTarget(
                            sessionId: sid,
                            target: .onlineBMS(cachedBMS),
                            confirmedProfile: nil,
                            eventUptime: nil,
                            allowSnapshotCapture: false
                        )
                    }
                }
            }

            if let inputDeviceId = input.deviceId, !inputDeviceId.isEmpty {
                sessionDeviceId = inputDeviceId
            }
            // V3-03c / V3-03e: Capture credible online BMS identity on every active session frame
            // (including the session-creation first frame) and immediately revoke backfill eligibility
            // when live sampling explicitly sees BMS disconnect or missing/invalid UUID.
            if let sid = sessionId {
                let validWall: TimeInterval? = wallTs.isFinite ? wallTs : nil
                if input.bmsConnected == false {
                    batterySnapshotCoordinator.revokeBackfillEligibility(
                        sessionId: sid,
                        eventUptime: mono,
                        wallTimestamp: validWall
                    )
                } else if let rawBMS = input.onlineBMSDeviceUUID,
                          Self.isValidStableDeviceUUID(rawBMS) {
                    let normBMS = rawBMS.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                    let profile = _persistedBatteryProfilesByUUID[normBMS]
                    batterySnapshotCoordinator.recordObservedTarget(
                        sessionId: sid,
                        target: .onlineBMS(normBMS),
                        confirmedProfile: profile,
                        eventUptime: mono,
                        wallTimestamp: validWall,
                        isAuthoritativeLiveSample: true
                    )
                } else if input.bmsConnected == true {
                    batterySnapshotCoordinator.revokeBackfillEligibility(
                        sessionId: sid,
                        eventUptime: mono,
                        wallTimestamp: validWall
                    )
                }
            }
            if wallTs.isFinite && wallTs > 0 {
                sessionLastActiveWallTimestamp = max(sessionLastActiveWallTimestamp ?? wallTs, wallTs)
            }

            // DIST-02: Detect Ninebot vehicle BLE disconnect & reconnect strictly via Ninebot BLE state
            // (never conflated with external motor controller BLE).
            let effectiveNinebotConnected = input.ninebotBleConnected ?? snapshot.bleConnected
            let bleJustDisconnected = !effectiveNinebotConnected && lastBleConnected
            let bleJustReconnected = effectiveNinebotConnected && !lastBleConnected
            if bleJustDisconnected && !sessionJustStarted {
                sessionBleDisconnectCount += 1
                lastVehicleOdoKm = nil
                lastObservedOdoUpdateUptime = nil
                invalidatePairedIntervalLocked()
            }
            lastBleConnected = effectiveNinebotConnected

            // Update vehicle 100m-quantized odometer cross-check & GPS paired interval (verification only; never added to sessionDistanceKm).
            // DIST-02 / DIST-05: Strictly use pure Ninebot vehicle odometer + its real packet receive timestamp.
            let pureNinebotOdoKm: Double? = effectiveNinebotConnected
                ? (input.rawNinebotTripDistanceKm ?? snapshot.vehicleTripDistanceKm)
                : nil
            let odoUpdateUptime: TimeInterval? = {
                guard pureNinebotOdoKm != nil else { return nil }
                if let explicit = input.rawNinebotTripDistanceUpdatedUptime, explicit.isFinite {
                    return explicit
                }
                return mono
            }()
            updateVehicleOdometerCheckLocked(
                ninebotConnected: effectiveNinebotConnected,
                pureVehicleOdoKm: pureNinebotOdoKm,
                odoUpdateUptime: odoUpdateUptime,
                coordinateSample: input.coordinateSample,
                monotonicUptime: mono,
                effectiveSpeedKmh: validSpeedKmh ?? 0.0,
                resetBaseline: bleJustReconnected || sessionJustStarted
            )

            let effectivePower = resolvePowerWattsLocked(input: input)

            if sessionJustStarted {
                if let p = effectivePower, p.isFinite {
                    lastValidPowerWatts = abs(p) > Self.powerDeadbandWatts ? p : 0.0
                    lastValidPowerMonotonicUptime = mono
                } else {
                    lastValidPowerWatts = nil
                    lastValidPowerMonotonicUptime = nil
                }
            } else if let prevMono = lastMonotonicUptimeSec {
                let dt = mono - prevMono
                if dt < 0 {
                    // Monotonic clock should never go backwards; if a caller passes an out-of-order sample,
                    // ignore integration without resetting the active ride session.
                    return latestMetrics
                }
                if dt > 0 && dt <= Self.maxIntegrationDtSec {
                    accumulatedActiveDurationSec += dt
                    // 1. Trapezoidal power integration with ±15W deadband, NaN/Inf rejection, and 3.0s dt clamp
                    if let p = effectivePower, p.isFinite {
                        let currentDeadbandedP = abs(p) > Self.powerDeadbandWatts ? p : 0.0
                        let prevDeadbandedP: Double
                        if let prevP = lastValidPowerWatts,
                           let prevAt = lastValidPowerMonotonicUptime,
                           (mono - prevAt) <= EnergyCredibilityPolicy.maxPowerSampleAgeSec {
                            prevDeadbandedP = prevP
                        } else {
                            prevDeadbandedP = currentDeadbandedP
                        }
                        let (dWh, rWh) = EnergyCredibilityPolicy.trapezoidalEnergyWh(
                            prevPowerW: prevDeadbandedP,
                            currentPowerW: currentDeadbandedP,
                            dtSec: dt
                        )
                        consumedWh += dWh
                        regenWh += rWh
                        if p > Self.powerDeadbandWatts {
                            sessionPeakPowerW = max(sessionPeakPowerW, p)
                        } else if p < -Self.powerDeadbandWatts {
                            sessionPeakRegenW = max(sessionPeakRegenW, abs(p))
                        }
                        lastValidPowerWatts = currentDeadbandedP
                        lastValidPowerMonotonicUptime = mono
                    }

                    // 2. Single-source continuous distance integration:
                    //    Primary: calibrated Hall / external controller speed (`isDirectBLE`).
                    //    Fallback: fresh, valid GPS speed (`gpsIMU`).
                    //    Vehicle 100m-quantized `tripDistanceKm` is NEVER added here.
                    if let spd = validSpeedKmh, spd >= 2.0 {
                        sessionMovingDurationSec += dt
                    }
                    if let spd = validSpeedKmh, spd > 0.5 {
                        let deltaKm = (spd * dt) / 3600.0
                        if deltaKm > 0 && deltaKm < 2.0 {
                            sessionDistanceKm += deltaKm
                            if let lastPt = energyWindow.last,
                               sessionDistanceKm - lastPt.cumKm >= Self.windowSampleStepKm {
                                energyWindow.append(
                                    EnergyWindowSample(
                                        cumKm: sessionDistanceKm,
                                        cumConsumedWh: consumedWh,
                                        cumRegenWh: regenWh
                                    )
                                )
                                trimEnergyWindowLocked()
                            }
                        }
                    }
                } else if dt > Self.maxIntegrationDtSec {
                    // Note: if dt > maxIntegrationDtSec (e.g. app resumed after lock/background/disconnect gap),
                    // we skip integrating across the blind gap and re-anchor power state from `mono`.
                    if let p = effectivePower, p.isFinite {
                        lastValidPowerWatts = abs(p) > Self.powerDeadbandWatts ? p : 0.0
                        lastValidPowerMonotonicUptime = mono
                    } else {
                        lastValidPowerWatts = nil
                        lastValidPowerMonotonicUptime = nil
                    }
                }
            }

            lastMonotonicUptimeSec = mono
            // Unified speed validity: distance, max speed, and track point speed all share `resolveDistanceSpeedKmhLocked`.
            if let validSpeed = validSpeedKmh {
                sessionMaxSpeedKmh = max(sessionMaxSpeedKmh, validSpeed)
            }
            if let p = effectivePower, p.isFinite {
                if p > Self.powerDeadbandWatts {
                    sessionPeakPowerW = max(sessionPeakPowerW, p)
                } else if p < -Self.powerDeadbandWatts {
                    sessionPeakRegenW = max(sessionPeakRegenW, abs(p))
                }
            }

            if sessionActive {
                let explicitlyPoweredOff = effectiveNinebotConnected && input.vehiclePowerState == .poweredOff
                let bmsFreshForSession = isBMSFreshLocked(atMonotonicUptime: mono)
                let armedByUnknownPowerBLE = effectiveNinebotConnected
                    && input.vehiclePowerState == .unknown
                    && snapshot.telemetrySource == .vehicleBLE
                    && validSpeedKmh != nil
                let validVehicleNow = !explicitlyPoweredOff && (
                    isValidVehiclePoweredOn
                        || snapshot.telemetrySource == .externalController
                        || armedByUnknownPowerBLE
                        || (input.bmsConnected == true && bmsFreshForSession)
                )
                if validVehicleNow {
                    sessionHasEverConnectedValidVehicle = true
                    if armedByUnknownPowerBLE {
                        sessionArmedByUnknownPowerVehicleBLE = true
                    }
                    hasSeenActiveVehicle = true
                    hasTriggeredForCurrentOff = false
                }
                updateSessionV2DimensionsLocked(snapshot: snapshot, atMonotonicUptime: mono, validSpeedKmh: validSpeedKmh)
                let effectiveCoord: LiveTrackCoordinateSample?
                if let sampleCoord = input.coordinateSample {
                    effectiveCoord = sampleCoord
                } else {
                    effectiveCoord = latestCoordinate
                }
                let cellDelta = bmsFreshForSession ? _bmsTelemetry?.deltaCellMillivolts : nil
                let tpVoltage = (bmsFreshForSession ? _bmsTelemetry?.packVoltageVolts : nil) ?? snapshot.vehicleBatteryVoltage
                let tpCurrent = bmsFreshForSession ? _bmsTelemetry?.currentAmps : nil
                let tpSoc = (bmsFreshForSession ? _bmsTelemetry?.socPercent : nil) ?? snapshot.vehicleBatteryPercent
                let tpGear = snapshot.vehicleGear.isSamplePreview ? nil : snapshot.vehicleGear.rawValue
                let trackSpeedKmh = validSpeedKmh ?? TripTrackPoint.missingSpeedSentinel

                var didPersistValidGPSPoint = false
                if let coord = effectiveCoord,
                   coord.isValidFix,
                   snapshot.hasGPSFix,
                   TripGeoMath.isValidCoordinate(latitude: coord.latitude, longitude: coord.longitude) {
                    let coordAge = mono - coord.fixUptimeSec
                    let maxCoordAge = max(0.5, _config.maxGPSAgeForDistanceSec)
                    let isFreshCoord = coordAge.isFinite && coordAge >= -1.0 && coordAge <= maxCoordAge
                    if isFreshCoord {
                        let isDuplicateSample: Bool = {
                            if let sampleTs = coord.sampleTimestampSec, let prevTs = lastRecordedCoordSampleTimestamp {
                                return abs(sampleTs - prevTs) < 1e-4
                            }
                            if let prevFix = lastRecordedCoordFixUptime {
                                return abs(coord.fixUptimeSec - prevFix) < 1e-4
                            }
                            return false
                        }()
                        if !isDuplicateSample {
                            let altValid = snapshot.hasValidAltitude ?? true
                            let alt: Double = {
                                guard altValid else { return 0.0 }
                                if snapshot.altitudeMeters.isFinite && abs(snapshot.altitudeMeters) > 0.01 {
                                    return snapshot.altitudeMeters
                                }
                                return coord.altitudeMeters.isFinite ? coord.altitudeMeters : 0.0
                            }()
                            let didAppend = appendTrackPointIfNeededLocked(
                                timestamp: wallTs,
                                latitude: coord.latitude,
                                longitude: coord.longitude,
                                altitudeMeters: alt,
                                speedKmh: trackSpeedKmh,
                                powerWatts: effectivePower,
                                cellDeltaMv: cellDelta,
                                voltageV: tpVoltage,
                                currentA: tpCurrent,
                                socPercent: tpSoc,
                                gearRaw: tpGear,
                                allowCoordinateLess: false,
                                horizontalAccuracyMeters: coord.horizontalAccuracyMeters
                            )
                            if didAppend {
                                didPersistValidGPSPoint = true
                                sessionValidGPSPointCount += 1
                                lastRecordedCoordFixUptime = coord.fixUptimeSec
                                lastRecordedCoordSampleTimestamp = coord.sampleTimestampSec
                            }
                        }
                    }
                } else if !snapshot.hasGPSFix {
                    // GPS fix lost: clear cached coordinate immediately to prevent replaying stale coordinates.
                    latestCoordinate = nil
                }

                // Whenever no valid GPS point was persisted on this tick (GPS absent, stale, or repeating a cached
                // coordinate within the freshness window), preserve 1 Hz BLE/controller/BMS telemetry as Schema v2
                // `(0, 0)` coordinate-less points (altitude = 0.0, missing speed = -1.0). `appendTrackPointIfNeededLocked`
                // enforces strict 1 Hz throttling (`dt >= trackSampleIntervalSec`) so normal high-rate GPS never duplicates.
                if !didPersistValidGPSPoint {
                    let hasFreshNonGPSTelemetry = (validSpeedKmh != nil && snapshot.telemetrySource.isDirectBLE)
                        || (effectivePower != nil)
                        || (bmsFreshForSession && (_bmsTelemetry?.packVoltageVolts != nil || _bmsTelemetry?.currentAmps != nil))
                    if hasFreshNonGPSTelemetry {
                        _ = appendTrackPointIfNeededLocked(
                            timestamp: wallTs,
                            latitude: 0.0,
                            longitude: 0.0,
                            altitudeMeters: 0.0,
                            speedKmh: trackSpeedKmh,
                            powerWatts: effectivePower,
                            cellDeltaMv: cellDelta,
                            voltageV: tpVoltage,
                            currentA: tpCurrent,
                            socPercent: tpSoc,
                            gearRaw: tpGear,
                            allowCoordinateLess: true
                        )
                    }
                }

                if let sid = sessionId, let cb = _onSessionDirty {
                    dirtyCallback = cb
                    dirtySessionId = sid
                    dirtyUnflushedCount = bufferedTrackPoints.count
                }
            }

            latestMetrics = computeEnergyMetricsLocked(
                snapshot: snapshot,
                monotonicUptime: mono,
                deviceId: input.deviceId,
                configuredNominalVoltage: input.configuredNominalVoltage
            )
            return latestMetrics
        }

        if let sid = dirtySessionId, let cb = dirtyCallback {
            cb(sid, dirtyUnflushedCount)
        }
        return metrics
    }

    /// Legacy compatibility shim; prefer `ingestTelemetry(_:)` from the telemetry pipeline.
    @available(*, deprecated, message: "Use ingestTelemetry(_:) from telemetry pipeline instead of renderer")
    @discardableResult
    public func ingestRenderSnapshot(
        _ snapshot: TelemetrySnapshot,
        isStreaming: Bool = false
    ) -> CustomEnergyMetrics {
        let ts = snapshot.timestamp.timeIntervalSince1970
        let input = LiveRideTelemetryInput(
            snapshot: snapshot,
            monotonicUptimeSec: ts,
            wallTimestampSec: ts,
            isStreaming: isStreaming,
            isLiveSession: !snapshot.isSimulated && snapshot.telemetrySource != .demo,
            gpsSpeedValid: snapshot.hasGPSFix || snapshot.telemetrySource.isDirectBLE,
            gpsAgeSeconds: nil,
            deviceId: nil,
            configuredNominalVoltage: nil
        )
        return ingestTelemetry(input)
    }

    /// Evaluates the #10 power-off / BLE-disconnect 5-second debounced auto-stop state machine.
    ///
    /// Guarantees:
    /// - NEVER auto-starts streaming.
    /// - Ignored during demo/simulated rides.
    /// - Reconnecting or restoring main power within 5 seconds cancels the pending stop.
    /// - Triggers at most once per power-off cycle until the vehicle is seen online again.
    public func evaluatePowerOffAutoStop(
        isStreaming: Bool,
        bleConnected: Bool,
        vehicleMainPowerOn: Bool?,
        isSimulated: Bool,
        at now: TimeInterval,
        externalControllerConnected: Bool = false,
        bmsConnected: Bool = false,
        hasValidVehicleSpeed: Bool = false
    ) -> PowerOffAutoStopAction? {
        evaluatePowerOffAutoStop(
            isStreaming: isStreaming,
            bleConnected: bleConnected,
            vehiclePowerState: VehiclePowerState(mainPowerOn: vehicleMainPowerOn),
            isSimulated: isSimulated,
            at: now,
            externalControllerConnected: externalControllerConnected,
            bmsConnected: bmsConnected,
            hasValidVehicleSpeed: hasValidVehicleSpeed
        )
    }

    /// Unified power-off / disconnect 5-second debounced auto-stop state machine.
    /// Any credible vehicle source that can set `sessionHasEverConnectedValidVehicle = true`
    /// (vehicle BLE `.poweredOn`, vehicle BLE `.unknown` with valid speed, external controller, or smart BMS)
    /// is equally eligible to arm and trigger 5-second debounced auto-archive upon disconnect or explicit power-off.
    public func evaluatePowerOffAutoStop(
        isStreaming: Bool,
        bleConnected: Bool,
        vehiclePowerState: VehiclePowerState,
        isSimulated: Bool,
        at now: TimeInterval,
        externalControllerConnected: Bool = false,
        bmsConnected: Bool = false,
        hasValidVehicleSpeed: Bool = false
    ) -> PowerOffAutoStopAction? {
        var archivedCallback: ((CustomTripArchiveSummary) -> Void)?
        var archivedToNotify: CustomTripArchiveSummary?
        var recordedCallback: ((RecordedTrip) -> Void)?
        var recordedToNotify: RecordedTrip?
        var discardedCallback: ((String) -> Void)?
        var discardedSessionId: String?

        let action: PowerOffAutoStopAction? = lock.withLock {
            guard !isSimulated else {
                pendingPowerOffSince = nil
                pendingPowerOffReason = nil
                return nil
            }

            // 1. Explicit vehicle lock / power-off takes precedence over auxiliary BLE links.
            let explicitlyPoweredOff = bleConnected && vehiclePowerState == .poweredOff

            // 2. Any credible valid vehicle source online arms auto-stop and cancels any pending countdown.
            let vehicleBLEOnline = bleConnected && (
                vehiclePowerState == .poweredOn
                    || (vehiclePowerState == .unknown && (hasValidVehicleSpeed || sessionArmedByUnknownPowerVehicleBLE))
            )
            let anyValidVehicleOnline = !explicitlyPoweredOff && (
                vehicleBLEOnline || externalControllerConnected || bmsConnected
            )
            if anyValidVehicleOnline {
                if let since = pendingPowerOffSince {
                    let elapsedMs = Int(max(0.0, (now - since) * 1000.0))
                    CustomDiagnosticLogStore.shared.log(
                        level: .info,
                        module: .rideHub,
                        event: "power_off_debounce_cancelled",
                        message: "Power-off auto-stop debounce cancelled after \(elapsedMs)ms",
                        sessionId: sessionId ?? "",
                        kv: [
                            "elapsed_ms": "\(elapsedMs)",
                            "prev_reason": pendingPowerOffReason?.rawValue ?? "unknown"
                        ]
                    )
                }
                if bleConnected && vehiclePowerState == .unknown && hasValidVehicleSpeed {
                    sessionArmedByUnknownPowerVehicleBLE = true
                }
                hasSeenActiveVehicle = true
                pendingPowerOffSince = nil
                pendingPowerOffReason = nil
                hasTriggeredForCurrentOff = false
                return nil
            }

            // 3. Vehicle BLE connected with `.unknown` power state (not yet armed by speed, no ext/BMS online):
            // neutral — never arm `hasSeenActiveVehicle` and never start a false countdown.
            if bleConnected && vehiclePowerState == .unknown {
                return nil
            }

            guard _config.autoStopOnPowerOffEnabled else {
                pendingPowerOffSince = nil
                pendingPowerOffReason = nil
                return nil
            }

            guard hasSeenActiveVehicle, !hasTriggeredForCurrentOff else {
                return nil
            }

            let reason: PowerOffAutoStopReason = explicitlyPoweredOff ? .vehiclePoweredOff : .bleDisconnected

            if let since = pendingPowerOffSince {
                if now < since {
                    pendingPowerOffSince = now
                    pendingPowerOffReason = reason
                    return nil
                }
                if now - since >= max(0.5, _config.powerOffDebounceSec) {
                    hasTriggeredForCurrentOff = true
                    let finalReason = pendingPowerOffReason ?? reason
                    let activeSid = sessionId ?? ""
                    pendingPowerOffSince = nil
                    pendingPowerOffReason = nil

                    let (packet, discardedId) = freezeAndDetachActiveSessionLocked(
                        at: now,
                        reason: finalReason.rawValue,
                        bypassMinimumDistance: false
                    )
                    discardedSessionId = discardedId
                    discardedCallback = _onShortSessionDiscarded

                    CustomDiagnosticLogStore.shared.log(
                        level: .info,
                        module: .rideHub,
                        event: "power_off_debounce_triggered",
                        message: "Power-off auto-stop triggered (\(finalReason.rawValue))",
                        sessionId: activeSid,
                        kv: [
                            "reason": finalReason.rawValue,
                            "streaming": isStreaming ? "true" : "false",
                            "archived": packet != nil ? "true" : "false",
                            "discarded_short": discardedId != nil ? "true" : "false"
                        ]
                    )

                    var recorded: RecordedTrip? = nil
                    if let packet {
                        archivedCallback = _onTripArchived
                        archivedToNotify = packet.summary
                        let fullTrip = RecordedTrip(
                            summary: packet.summary,
                            trackPoints: packet.tailTrackPoints.map(\.point)
                        )
                        recorded = fullTrip
                        recordedCallback = _onRecordedTripArchived
                        recordedToNotify = fullTrip
                    }

                    return PowerOffAutoStopAction(
                        shouldStopStreaming: isStreaming,
                        reason: finalReason,
                        archivedTrip: packet?.summary,
                        recordedTrip: recorded,
                        frozenPacket: packet
                    )
                }
                return nil
            } else {
                pendingPowerOffSince = now
                pendingPowerOffReason = reason
                CustomDiagnosticLogStore.shared.log(
                    level: .info,
                    module: .rideHub,
                    event: "power_off_debounce_armed",
                    message: "Power-off auto-stop debounce armed (\(reason.rawValue))",
                    sessionId: sessionId ?? "",
                    kv: [
                        "reason": reason.rawValue,
                        "debounce_s": String(format: "%.1f", max(0.5, _config.powerOffDebounceSec))
                    ]
                )
                return nil
            }
        }

        if let sid = discardedSessionId, let dcb = discardedCallback {
            dcb(sid)
        }
        if let trip = archivedToNotify {
            // Manual marker formal binding is deferred until `TripDraftCoordinator` confirms
            // formal disk persistence succeeds; freeze/in-memory archive retains only `rideSessionId`.
            archivedCallback?(trip)
        }
        if let rec = recordedToNotify, let rcb = recordedCallback {
            rcb(rec)
        }
        return action
    }

    /// Atomically freezes and detaches the active session into an immutable `FrozenTripArchivePacket`
    /// while immediately resetting the active session to idle.
    ///
    /// Guarantees:
    /// - Strictly idempotent per `sessionId`: repeated manual / stop_streaming / power-off calls never produce duplicates.
    /// - New telemetry immediately starts a brand-new session with a fresh `sessionId` and never touches the frozen packet.
    /// - Zero disk I/O occurs inside the lock.
    @discardableResult
    public func freezeAndDetachActiveSessionForArchive(
        at now: TimeInterval = Date().timeIntervalSince1970,
        reason: String = "manual",
        bypassMinimumDistance: Bool = false
    ) -> FrozenTripArchivePacket? {
        var summaryCallback: ((CustomTripArchiveSummary) -> Void)?
        var discardedCallback: ((String) -> Void)?
        var discardedSessionId: String?

        let packet: FrozenTripArchivePacket? = lock.withLock {
            let (frozen, discardedId) = freezeAndDetachActiveSessionLocked(
                at: now,
                reason: reason,
                bypassMinimumDistance: bypassMinimumDistance
            )
            discardedSessionId = discardedId
            discardedCallback = _onShortSessionDiscarded
            if frozen != nil {
                summaryCallback = _onTripArchived
            }
            return frozen
        }

        if let sid = discardedSessionId, let dcb = discardedCallback {
            dcb(sid)
        }
        if let packet {
            // Freeze != formal archive success: keep markers attached via `rideSessionId` until
            // `TripDraftCoordinator` confirms formal save succeeds (or turns them into manageable
            // unassigned markers if the user discards the draft).
            summaryCallback?(packet.summary)
        }
        return packet
    }

    /// Manually archives the current session (if >= minimum distance) and resets accumulators.
    @discardableResult
    public func finalizeAndArchiveCurrentSession(
        at now: TimeInterval = Date().timeIntervalSince1970,
        reason: String = "manual"
    ) -> CustomTripArchiveSummary? {
        finalizeAndArchiveRecordedTrip(at: now, reason: reason)?.summary
    }

    /// Manually archives the current session with its full downsampled track (if >= minimum distance)
    /// and resets accumulators. Preserved for backward compatibility with existing tests.
    @discardableResult
    public func finalizeAndArchiveRecordedTrip(
        at now: TimeInterval = Date().timeIntervalSince1970,
        reason: String = "manual"
    ) -> RecordedTrip? {
        var summaryCallback: ((CustomTripArchiveSummary) -> Void)?
        var recordedCallback: ((RecordedTrip) -> Void)?
        var discardedCallback: ((String) -> Void)?
        var discardedSessionId: String?

        let recorded: RecordedTrip? = lock.withLock {
            let (packet, discardedId) = freezeAndDetachActiveSessionLocked(
                at: now,
                reason: reason,
                bypassMinimumDistance: false
            )
            discardedSessionId = discardedId
            discardedCallback = _onShortSessionDiscarded
            guard let packet else { return nil }
            let fullTrip = RecordedTrip(
                summary: packet.summary,
                trackPoints: packet.tailTrackPoints.map(\.point)
            )
            summaryCallback = _onTripArchived
            recordedCallback = _onRecordedTripArchived
            return fullTrip
        }
        if let sid = discardedSessionId, let dcb = discardedCallback {
            dcb(sid)
        }
        if let recorded {
            // Formal binding happens strictly after formal persistence confirms success.
            summaryCallback?(recorded.summary)
            recordedCallback?(recorded)
        }
        return recorded
    }

    // MARK: - Static Helpers

    /// Computes exact nominal pack voltage (`cellCount * perCellNominal`) without snapping to standard tiers.
    public static func exactNominalVoltageForSpec(cellCount: Int, chemistry: BatteryChemistry) -> Double? {
        guard cellCount >= 6, cellCount <= 36 else { return nil }
        let perCellNominal: Double
        switch chemistry {
        case .lfp:
            perCellNominal = 3.2
        case .ternaryLithium:
            perCellNominal = 3.65
        case .leadAcid:
            perCellNominal = 2.0
        }
        return Double(cellCount) * perCellNominal
    }

    /// Deterministically maps an explicit `(cellCount, chemistry)` pair to a standard nominal pack voltage.
    /// NEVER reads instantaneous cell voltage and NEVER switches chemistry dynamically.
    public static func nominalVoltageForSpec(cellCount: Int, chemistry: BatteryChemistry) -> Double? {
        guard let rawNominal = exactNominalVoltageForSpec(cellCount: cellCount, chemistry: chemistry) else {
            return nil
        }
        let standardTiers: [Double] = [36.0, 48.0, 60.0, 72.0, 84.0, 96.0, 108.0, 120.0]
        if let nearest = standardTiers.min(by: { abs($0 - rawNominal) < abs($1 - rawNominal) }),
           abs(nearest - rawNominal) <= 8.0 {
            return nearest
        }
        return rawNominal.rounded()
    }

    /// Computes a deterministic nominal pack voltage from BMS cell count and an optional known chemistry.
    ///
    /// Guarantees:
    /// - NEVER switches chemistry based on instantaneous cell voltage (eliminating 24S 3.55V tier-flipping).
    /// - When `chemistry` is explicitly known, computes deterministically from `(cellCount, chemistry)`.
    /// - When `chemistry` is unknown, ambiguous cell counts (such as 16S/20S/23S/24S, which overlap LFP vs NCM)
    ///   return `nil` instead of guessing from terminal voltage.
    public static func nominalVoltageFromBMSCellSpec(
        _ telemetry: BMSTelemetry,
        chemistry: BatteryChemistry? = nil,
        snapToStandardTier: Bool = true
    ) -> Double? {
        let count: Int
        if let c = telemetry.cellCount, c >= 6, c <= 36 {
            count = c
        } else if telemetry.cellVoltagesVolts.count >= 6, telemetry.cellVoltagesVolts.count <= 36 {
            count = telemetry.cellVoltagesVolts.count
        } else {
            return nil
        }

        if let chemistry {
            return snapToStandardTier
                ? nominalVoltageForSpec(cellCount: count, chemistry: chemistry)
                : exactNominalVoltageForSpec(cellCount: count, chemistry: chemistry)
        }

        // Without explicit chemistry, only return unambiguous single-chemistry cell counts;
        // NEVER inspect instantaneous cell voltage to guess chemistry (e.g. 24S LFP vs 24S NCM).
        switch count {
        case 13, 14: return 48.0
        case 17: return 60.0
        case 28, 30: return 96.0
        default: return nil
        }
    }

    // MARK: - Private Helpers (lock held)

    private func resetSessionLocked() {
        lastMonotonicUptimeSec = nil
        lastValidPowerWatts = nil
        lastValidPowerMonotonicUptime = nil
        sessionStartRemainingAh = nil
        sessionValidGPSPointCount = 0
        lastSessionSpeedSource = "unknown"
        sessionLatestRemainingAh = nil
        sessionVoltageSumV = 0.0
        sessionVoltageSampleCount = 0
        sessionMovingDurationSec = 0.0
        sessionElevationAccumulator.reset()
        sessionStartSocPercent = nil
        sessionLatestSocPercent = nil
        sessionStartVoltageV = nil
        sessionLatestVoltageV = nil
        sessionMinFrontTireBar = nil
        sessionMinRearTireBar = nil
        sessionWeatherText = nil
        sessionAmbientTempC = nil
        lastVehicleOdoKm = nil
        lastObservedOdoUpdateUptime = nil
        lastBleConnected = false
        observedVehicleOdoDeltaKm = 0.0
        pairedValidOdoDeltaKm = 0.0
        pairedValidGpsDeltaKm = 0.0
        pairedValidDurationSec = 0.0
        pairedOdoAnchorKm = nil
        pairedOdoAnchorUptime = nil
        pendingPairedGpsDeltaKm = 0.0
        pendingPairedDurationSec = 0.0
        lastPairedGpsSample = nil
        stagedPairedOdoClose = nil
        lastSeenGpsFixKeyTime = nil
        inActivePairedSegment = false
        sessionPairedSegmentCount = 0
        sessionOdoResetOrJumpCount = 0
        sessionBleDisconnectCount = 0
        sessionMidTripOdoMultiplierChanged = false
        sessionHasEverAnchoredPairedInterval = false
        sessionHadLeadingUnpairedInterval = false
        sessionPairedDisruptionCount = 0
        sessionLeadingGpsAnchor = nil
        sessionLeadingUnpairedGpsKm = 0.0
        sessionLeadingUnpairedDurationSec = 0.0
        sessionDistanceKm = 0.0
        consumedWh = 0.0
        regenWh = 0.0
        energyWindow = [EnergyWindowSample(cumKm: 0, cumConsumedWh: 0, cumRegenWh: 0)]
        latestMetrics = CustomEnergyMetrics()
        sessionActive = false
        sessionHasEverConnectedValidVehicle = false
        sessionArmedByUnknownPowerVehicleBLE = false
        sessionId = nil
        sessionStartedAt = nil
        sessionLastActiveWallTimestamp = nil
        sessionStartedMonotonicUptime = nil
        accumulatedActiveDurationSec = 0.0
        sessionDeviceId = nil
        sessionMaxSpeedKmh = 0.0
        sessionPeakPowerW = 0.0
        sessionPeakRegenW = 0.0
        sessionPeakDischargeCurrentA = 0.0
        sessionPeakChargeCurrentA = 0.0
        sessionMaxCellDeltaMv = nil
        sessionMaxCellTempC = nil
        sessionMaxMosTempC = nil
        bufferedTrackPoints.removeAll(keepingCapacity: false)
        nextTrackSequence = 1
        lastFlushedTrackSequence = 0
        lastAppendedTrackPoint = nil
        lastRecordedCoordFixUptime = nil
        lastRecordedCoordSampleTimestamp = nil
        sessionLockedTransientNominalV = nil
        // Seal any pre-reset BMS power cache so it cannot participate in the next session's
        // energy integration or peak tracking, while keeping `_bmsTelemetry` intact for live UI display.
        lastResetBMSPowerMonotonicUptime = _bmsPowerUpdatedMonotonicUptime
    }

    private func markSessionFrozenOrArchivedLocked(_ sid: String) {
        if frozenOrArchivedSessionIds.insert(sid).inserted {
            frozenOrArchivedSessionIdOrder.append(sid)
            if frozenOrArchivedSessionIdOrder.count > 200 {
                let evicted = frozenOrArchivedSessionIdOrder.removeFirst()
                frozenOrArchivedSessionIds.remove(evicted)
            }
        }
    }

    private func freezeAndDetachActiveSessionLocked(
        at now: TimeInterval,
        reason: String,
        bypassMinimumDistance: Bool
    ) -> (packet: FrozenTripArchivePacket?, discardedShortSessionId: String?) {
        guard sessionActive, let sid = sessionId else {
            return (nil, nil)
        }
        guard !frozenOrArchivedSessionIds.contains(sid) else {
            resetSessionLocked()
            return (nil, nil)
        }
        markSessionFrozenOrArchivedLocked(sid)

        let summary = archiveCurrentSessionLocked(
            sessionId: sid,
            at: now,
            reason: reason,
            bypassMinimumDistance: bypassMinimumDistance
        )
        let packet: FrozenTripArchivePacket?
        let discardedId: String?
        if let summary {
            batterySnapshotCoordinator.freezeSession(sessionId: sid)
            // Capture immutable odometer snapshot for Sidecar persistence (never mutates V1/V2 summary schema).
            if observedVehicleOdoDeltaKm > 0.0 || sessionOdoResetOrJumpCount > 0 || sessionBleDisconnectCount > 0 {
                let unclosedOdoDeltaKm: Double = {
                    guard let lastOdo = lastVehicleOdoKm, let anchorOdo = pairedOdoAnchorKm else { return 0.0 }
                    return max(0.0, lastOdo - anchorOdo)
                }()
                let hasUnclosedTail = pendingPairedDurationSec >= 3.0
                    || pendingPairedGpsDeltaKm >= 0.03
                    || unclosedOdoDeltaKm > 1e-6
                let odoSnap = RideTripOdometerSnapshot(
                    rawVehicleOdoKm: observedVehicleOdoDeltaKm > 0.0 ? observedVehicleOdoDeltaKm : nil,
                    appliedMultiplier: currentOdometerMultiplier,
                    followHallMultiplierAtArchive: currentOdometerFollowsHall,
                    pairedValidOdoKm: pairedValidOdoDeltaKm > 0 ? pairedValidOdoDeltaKm : nil,
                    pairedValidGpsKm: pairedValidGpsDeltaKm > 0 ? pairedValidGpsDeltaKm : nil,
                    pairedValidDurationSec: pairedValidDurationSec > 0 ? pairedValidDurationSec : nil,
                    pairedSegmentCount: sessionPairedSegmentCount > 0 ? sessionPairedSegmentCount : nil,
                    midTripMultiplierChanged: sessionMidTripOdoMultiplierChanged,
                    resetOrJumpCount: sessionOdoResetOrJumpCount,
                    bleDisconnectCount: sessionBleDisconnectCount,
                    hasLeadingUnpairedInterval: sessionHadLeadingUnpairedInterval,
                    hasUnclosedTailInterval: hasUnclosedTail,
                    pairedIntervalDisruptionCount: sessionPairedDisruptionCount,
                    unclosedTailGpsKm: pendingPairedGpsDeltaKm > 0 ? pendingPairedGpsDeltaKm : nil,
                    unclosedTailDurationSec: pendingPairedDurationSec > 0 ? pendingPairedDurationSec : nil
                )
                frozenOdometerSnapshotsBySessionId[sid] = odoSnap
                if frozenOdometerSnapshotsBySessionId.count > 32,
                   let firstKey = frozenOdometerSnapshotsBySessionId.keys.first(where: { $0 != sid }) {
                    frozenOdometerSnapshotsBySessionId.removeValue(forKey: firstKey)
                }
            }
            archivedTripsHistory.insert(summary, at: 0)
            if archivedTripsHistory.count > 50 {
                archivedTripsHistory.removeLast(archivedTripsHistory.count - 50)
            }
            packet = FrozenTripArchivePacket(
                sessionId: sid,
                summary: summary,
                tailTrackPoints: bufferedTrackPoints,
                lastFlushedSequence: lastFlushedTrackSequence,
                totalTrackPointCount: max(0, nextTrackSequence - 1),
                reason: reason,
                frozenAt: now
            )
            discardedId = nil
        } else {
            batterySnapshotCoordinator.discardUnfrozenSession(sessionId: sid)
            packet = nil
            discardedId = sid
        }
        resetSessionLocked()
        return (packet, discardedId)
    }

    /// Validates whether a BMS event belongs to the active session without mixing monotonic and wall clocks.
    private func isBMSEventBelongingToCurrentSessionLocked(
        eventMonotonicUptime: TimeInterval?,
        eventWallTimestamp: TimeInterval
    ) -> Bool {
        if let evMono = eventMonotonicUptime, evMono.isFinite,
           let startMono = sessionStartedMonotonicUptime, startMono.isFinite {
            return evMono >= startMono
        }
        if eventWallTimestamp.isFinite,
           let startWall = sessionStartedAt, startWall.isFinite {
            return eventWallTimestamp >= startWall
        }
        return true
    }

    private func isBMSFreshLocked(atMonotonicUptime now: TimeInterval) -> Bool {
        guard _bmsConnected,
              _bmsTelemetry != nil,
              let updatedAt = _bmsUpdatedMonotonicUptime,
              now.isFinite,
              updatedAt.isFinite else {
            return false
        }
        let age = now - updatedAt
        return age >= -1.0 && age <= max(0.5, _config.bmsMaxAgeSec)
    }

    /// Dedicated freshness check for BMS voltage/current power readings.
    /// Non-power frames (SOC, temperatures, cell voltages, faults) must NOT keep expired power fresh.
    private func isBMSPowerFreshLocked(atMonotonicUptime now: TimeInterval) -> Bool {
        guard _bmsConnected,
              let tel = _bmsTelemetry,
              let p = tel.dischargePowerWatts,
              p.isFinite,
              let powerUpdatedAt = _bmsPowerUpdatedMonotonicUptime,
              now.isFinite,
              powerUpdatedAt.isFinite else {
            return false
        }
        let age = now - powerUpdatedAt
        let maxAge = min(max(0.5, _config.bmsMaxAgeSec), EnergyCredibilityPolicy.maxPowerSampleAgeSec)
        return age >= -1.0 && age <= maxAge
    }

    /// Session-bounded freshness check for BMS power readings used in ride energy integration and peak stats.
    /// Rejects power frames carried over from before the previous session reset or before the current session started,
    /// allowing fallback to valid vehicle BLE power until a fresh BMS power frame arrives for this session.
    private func isBMSPowerEligibleForCurrentSessionLocked(atMonotonicUptime now: TimeInterval) -> Bool {
        guard isBMSPowerFreshLocked(atMonotonicUptime: now),
              let powerUpdatedAt = _bmsPowerUpdatedMonotonicUptime else {
            return false
        }
        if let resetFloor = lastResetBMSPowerMonotonicUptime, powerUpdatedAt <= resetFloor {
            return false
        }
        if let sessionStart = sessionStartedMonotonicUptime, powerUpdatedAt < sessionStart {
            return false
        }
        return true
    }

    private func resolveDistanceSpeedKmhLocked(input: LiveRideTelemetryInput) -> Double? {
        let s = input.snapshot
        guard s.speedKmh.isFinite, s.speedKmh >= 0 else { return nil }
        // Primary: calibrated Hall / external controller speed (strictly stripped of any display lead delta)
        if s.telemetrySource.isDirectBLE {
            if s.telemetrySource == .vehicleBLE && abs(input.hallSpeedLeadDeltaKmh) > 0 {
                return max(0.0, s.speedKmh - input.hallSpeedLeadDeltaKmh)
            }
            return s.speedKmh
        }
        // Fallback: valid and fresh GPS speed
        if s.telemetrySource == .gpsIMU {
            guard input.gpsSpeedValid, s.hasGPSFix else { return nil }
            if let age = input.gpsAgeSeconds {
                guard age.isFinite, age >= 0, age <= max(0.5, _config.maxGPSAgeForDistanceSec) else {
                    return nil
                }
            }
            return s.speedKmh
        }
        return nil
    }

    private func invalidatePairedIntervalLocked(countDisruption: Bool = false) {
        if countDisruption && (inActivePairedSegment || pairedOdoAnchorKm != nil || lastPairedGpsSample != nil) {
            sessionPairedDisruptionCount += 1
        }
        pairedOdoAnchorKm = nil
        pairedOdoAnchorUptime = nil
        lastPairedGpsSample = nil
        stagedPairedOdoClose = nil
        pendingPairedGpsDeltaKm = 0.0
        pendingPairedDurationSec = 0.0
        inActivePairedSegment = false
    }

    private func recordLeadingUnpairedGpsIfNeededLocked(_ g: (lat: Double, lon: Double, fixKeyTime: TimeInterval, fixUptimeSec: TimeInterval)?) {
        guard !sessionHasEverAnchoredPairedInterval, let g else { return }
        if let prev = sessionLeadingGpsAnchor {
            let dt = g.fixKeyTime - prev.fixKeyTime
            if dt > 0 && dt <= OdometerCalibrationConstants.maxValidGpsStepDtSec {
                let m = TripGeoMath.haversineMeters(lat1: prev.lat, lon1: prev.lon, lat2: g.lat, lon2: g.lon)
                if m.isFinite && (m / dt) * 3.6 <= OdometerCalibrationConstants.maxPlausibleGpsSpeedKmh {
                    sessionLeadingUnpairedDurationSec += dt
                    if m >= OdometerCalibrationConstants.minMovingStepMeters {
                        sessionLeadingUnpairedGpsKm += m / 1000.0
                    }
                    if sessionLeadingUnpairedDurationSec >= 3.0 || sessionLeadingUnpairedGpsKm >= 0.03 {
                        sessionHadLeadingUnpairedInterval = true
                    }
                }
            }
        }
        sessionLeadingGpsAnchor = (g.lat, g.lon, g.fixKeyTime)
    }

    private func establishPairedAnchorLocked(
        rawOdo: Double,
        odoUpdateUptime: TimeInterval?,
        gps: (lat: Double, lon: Double, fixKeyTime: TimeInterval, fixUptimeSec: TimeInterval),
        effectiveSpeedKmh: Double
    ) {
        if !sessionHasEverAnchoredPairedInterval {
            if observedVehicleOdoDeltaKm > 1e-6
                || sessionLeadingUnpairedDurationSec >= 3.0
                || sessionLeadingUnpairedGpsKm >= 0.03 {
                sessionHadLeadingUnpairedInterval = true
            }
            sessionHasEverAnchoredPairedInterval = true
        }
        pairedOdoAnchorKm = rawOdo
        pairedOdoAnchorUptime = odoUpdateUptime
        lastPairedGpsSample = (gps.lat, gps.lon, gps.fixKeyTime, gps.fixUptimeSec, effectiveSpeedKmh)
        stagedPairedOdoClose = nil
        lastSeenGpsFixKeyTime = max(lastSeenGpsFixKeyTime ?? gps.fixKeyTime, gps.fixKeyTime)
        pendingPairedGpsDeltaKm = 0.0
        pendingPairedDurationSec = 0.0
        inActivePairedSegment = false
    }

    /// DIST-11 / DIST-12: Returns true iff the monotonic GPS fix time and monotonic odometer packet time
    /// are mutually aligned within the bidirectional 1 Hz GPS async tolerance (`abs(odoUpd - gpsFix) <= 1.2s`).
    /// Prevents both directions of endpoint mismatch:
    /// - Odometer packet arriving >1.2s after a stalled GPS fix (DIST-11),
    /// - Newer GPS fix arriving >1.2s after an earlier/staged odometer packet (DIST-12).
    private func odoAndGpsRightEndpointsAligned(
        gpsFixUptimeSec: TimeInterval,
        odoUpdateUptime: TimeInterval?
    ) -> Bool {
        guard let odoUpd = odoUpdateUptime, odoUpd.isFinite, gpsFixUptimeSec.isFinite else {
            return false
        }
        return abs(odoUpd - gpsFixUptimeSec) <= Self.maxOdoRightEndpointGpsLagSec + 1e-6
    }

    /// Returns true when an unaligned odometer packet is newer than the current GPS fix (`odoUpd > gpsFix`),
    /// so it may be staged to wait for a subsequent continuous GPS fix to catch up.
    /// Packets already older than `gpsFix - maxLag` can never become aligned with even later GPS fixes and
    /// MUST NOT be staged.
    private func canStageOdoRightEndpoint(
        gpsFixUptimeSec: TimeInterval,
        odoUpdateUptime: TimeInterval?
    ) -> Bool {
        guard let odoUpd = odoUpdateUptime, odoUpd.isFinite, gpsFixUptimeSec.isFinite else {
            return false
        }
        return odoUpd >= gpsFixUptimeSec - Self.maxOdoRightEndpointGpsLagSec - 1e-6
    }

    private func updateVehicleOdometerCheckLocked(
        ninebotConnected: Bool,
        pureVehicleOdoKm: Double?,
        odoUpdateUptime: TimeInterval?,
        coordinateSample: LiveTrackCoordinateSample?,
        monotonicUptime: TimeInterval,
        effectiveSpeedKmh: Double,
        resetBaseline: Bool
    ) {
        // DIST-03 / DIST-11: Identify independent GPS fixes by `fixKeyTime` (`sampleTimestampSec` or `fixUptimeSec`),
        // and ALSO retain monotonic `fixUptimeSec` so right-endpoint alignment against `odoUpdateUptime` stays
        // strictly in the same monotonic clock domain.
        let freshValidGps: (lat: Double, lon: Double, fixKeyTime: TimeInterval, fixUptimeSec: TimeInterval)? = {
            guard let sample = coordinateSample,
                  sample.isValidFix,
                  TripGeoMath.isValidCoordinate(latitude: sample.latitude, longitude: sample.longitude),
                  sample.fixUptimeSec.isFinite,
                  (monotonicUptime - sample.fixUptimeSec) <= OdometerCalibrationConstants.maxValidGpsStepDtSec else {
                return nil
            }
            let keyTime = (sample.sampleTimestampSec?.isFinite == true) ? sample.sampleTimestampSec! : sample.fixUptimeSec
            return (sample.latitude, sample.longitude, keyTime, sample.fixUptimeSec)
        }()

        // DIST-02 / DIST-05 / DIST-07: Strictly require Ninebot BLE connected AND pure non-nil, fresh Ninebot odometer reading.
        // Any disconnect or >45s timeout invalidates BOTH raw odometer baseline and paired interval anchors immediately.
        guard ninebotConnected,
              let rawOdo = pureVehicleOdoKm,
              rawOdo.isFinite,
              rawOdo >= 0.0 else {
            recordLeadingUnpairedGpsIfNeededLocked(freshValidGps)
            lastVehicleOdoKm = nil
            lastObservedOdoUpdateUptime = nil
            invalidatePairedIntervalLocked(countDisruption: true)
            return
        }

        // Determine whether this tick carries a REAL newly received odometer packet vs a cached repeat read.
        let isRealNewOdoPacket: Bool = {
            guard let upd = odoUpdateUptime, upd.isFinite else { return false }
            guard let prevUpd = lastObservedOdoUpdateUptime else { return true }
            return upd > prevUpd + 1e-6
        }()

        // --- A. Independent Raw Odometer Accumulator (completely decoupled from GPS & paired anchors) ---
        if resetBaseline || lastVehicleOdoKm == nil {
            lastVehicleOdoKm = rawOdo
            lastObservedOdoUpdateUptime = odoUpdateUptime
            invalidatePairedIntervalLocked(countDisruption: !resetBaseline)
            // Establish joint paired start anchor ONLY when BOTH a real fresh odometer packet AND a valid fresh GPS fix are present.
            if isRealNewOdoPacket, let g = freshValidGps,
               (lastSeenGpsFixKeyTime == nil || g.fixKeyTime >= lastSeenGpsFixKeyTime! - 1e-6) {
                establishPairedAnchorLocked(
                    rawOdo: rawOdo,
                    odoUpdateUptime: odoUpdateUptime,
                    gps: g,
                    effectiveSpeedKmh: effectiveSpeedKmh
                )
            } else {
                recordLeadingUnpairedGpsIfNeededLocked(freshValidGps)
            }
            return
        }

        var odoDisrupted = false
        if isRealNewOdoPacket, let prevRaw = lastVehicleOdoKm {
            let d = rawOdo - prevRaw
            if d > 0 && d < OdometerCalibrationConstants.maxValidOdoStepJumpKm {
                observedVehicleOdoDeltaKm += d
            } else if d < 0 || d >= OdometerCalibrationConstants.maxValidOdoStepJumpKm {
                // Odometer reset on scooter or abnormal jump -> re-anchor raw without adding, invalidate paired interval
                sessionOdoResetOrJumpCount += 1
                odoDisrupted = true
            }
            lastVehicleOdoKm = rawOdo
            lastObservedOdoUpdateUptime = odoUpdateUptime
        }

        if odoDisrupted {
            invalidatePairedIntervalLocked(countDisruption: true)
            if isRealNewOdoPacket, let g = freshValidGps,
               (lastSeenGpsFixKeyTime == nil || g.fixKeyTime >= lastSeenGpsFixKeyTime! - 1e-6) {
                establishPairedAnchorLocked(
                    rawOdo: rawOdo,
                    odoUpdateUptime: odoUpdateUptime,
                    gps: g,
                    effectiveSpeedKmh: effectiveSpeedKmh
                )
            }
            return
        }

        // --- B. Same-Valid-Interval Paired Accumulator (strictly requires BOTH sides anchored & continuous) ---
        // 1. GPS outage / invalid fix -> invalidate BOTH paired anchors simultaneously.
        guard let g = freshValidGps else {
            invalidatePairedIntervalLocked(countDisruption: true)
            return
        }

        // 2. Ignore out-of-order older GPS fixes without moving GPS anchor.
        //    DIST-09 / DIST-11 / DIST-12: NEVER commit an odometer increment unless `pendingPairedDurationSec > 0`
        //    AND the latest anchored monotonic GPS fix time and odometer packet time are bidirectionally aligned (`<= 1.2s`).
        if let lastSeen = lastSeenGpsFixKeyTime, g.fixKeyTime < lastSeen - 1e-6 {
            if isRealNewOdoPacket, let pOdoAnchor = pairedOdoAnchorKm, let prevGps = lastPairedGpsSample {
                let pairedOdoInc = rawOdo - pOdoAnchor
                if pairedOdoInc >= 0 && pairedOdoInc < OdometerCalibrationConstants.maxValidOdoStepJumpKm {
                    let rightEndpointSupported = odoAndGpsRightEndpointsAligned(
                        gpsFixUptimeSec: prevGps.fixUptimeSec,
                        odoUpdateUptime: odoUpdateUptime
                    )
                    if inActivePairedSegment && pendingPairedDurationSec > 0 && rightEndpointSupported {
                        pairedValidGpsDeltaKm += pendingPairedGpsDeltaKm
                        pairedValidDurationSec += pendingPairedDurationSec
                        pairedValidOdoDeltaKm += pairedOdoInc
                        pendingPairedGpsDeltaKm = 0.0
                        pendingPairedDurationSec = 0.0
                        pairedOdoAnchorKm = rawOdo
                        pairedOdoAnchorUptime = odoUpdateUptime
                        stagedPairedOdoClose = nil
                    } else if canStageOdoRightEndpoint(gpsFixUptimeSec: prevGps.fixUptimeSec, odoUpdateUptime: odoUpdateUptime),
                              let odoUpd = odoUpdateUptime {
                        // Stage unclosed odometer step until a subsequent independent GPS fix confirms the right endpoint.
                        stagedPairedOdoClose = (rawOdo, odoUpd)
                    }
                } else {
                    invalidatePairedIntervalLocked(countDisruption: true)
                }
            }
            return
        }

        // 3. If paired interval is not anchored (e.g. after GPS outage, drift, disconnect, or startup),
        //    MUST wait until BOTH sides have real valid observations before establishing a new joint start anchor.
        //    Cached pre-outage odometer readings (`!isRealNewOdoPacket`) MUST NOT establish a new paired anchor.
        guard let pOdoAnchor = pairedOdoAnchorKm, let prevGps = lastPairedGpsSample else {
            if isRealNewOdoPacket {
                establishPairedAnchorLocked(
                    rawOdo: rawOdo,
                    odoUpdateUptime: odoUpdateUptime,
                    gps: g,
                    effectiveSpeedKmh: effectiveSpeedKmh
                )
            } else {
                recordLeadingUnpairedGpsIfNeededLocked(g)
                lastSeenGpsFixKeyTime = max(lastSeenGpsFixKeyTime ?? g.fixKeyTime, g.fixKeyTime)
            }
            return
        }

        // 4. Both sides are anchored: check GPS step continuity.
        let dtGps = g.fixKeyTime - prevGps.fixKeyTime
        if abs(dtGps) <= 1e-6 {
            // Duplicate 1 Hz GPS fix on a 10 Hz tick: do NOT advance GPS anchor.
            // DIST-09 / DIST-11 / DIST-12: Only close & commit when `pendingPairedDurationSec > 0` AND monotonic GPS
            // fix time and odometer packet time are bidirectionally aligned (`abs(odoUpd - g.fixUptimeSec) <= 1.2s`).
            // If GPS has stalled (>1.2s behind odometer) or `pendingPairedDurationSec == 0`, stage the odometer
            // step (only if not already expired behind GPS) instead of committing a misaligned increment.
            if isRealNewOdoPacket {
                let pairedOdoInc = rawOdo - pOdoAnchor
                if pairedOdoInc >= 0 && pairedOdoInc < OdometerCalibrationConstants.maxValidOdoStepJumpKm {
                    let rightEndpointSupported = odoAndGpsRightEndpointsAligned(
                        gpsFixUptimeSec: g.fixUptimeSec,
                        odoUpdateUptime: odoUpdateUptime
                    )
                    if pendingPairedDurationSec > 0 && rightEndpointSupported {
                        if !inActivePairedSegment {
                            inActivePairedSegment = true
                            sessionPairedSegmentCount += 1
                        }
                        pairedValidGpsDeltaKm += pendingPairedGpsDeltaKm
                        pairedValidDurationSec += pendingPairedDurationSec
                        pairedValidOdoDeltaKm += pairedOdoInc
                        pendingPairedGpsDeltaKm = 0.0
                        pendingPairedDurationSec = 0.0
                        pairedOdoAnchorKm = rawOdo
                        pairedOdoAnchorUptime = odoUpdateUptime
                        stagedPairedOdoClose = nil
                    } else if canStageOdoRightEndpoint(gpsFixUptimeSec: g.fixUptimeSec, odoUpdateUptime: odoUpdateUptime),
                              let odoUpd = odoUpdateUptime {
                        stagedPairedOdoClose = (rawOdo, odoUpd)
                    }
                } else {
                    invalidatePairedIntervalLocked(countDisruption: true)
                }
            }
            return
        }

        if dtGps > OdometerCalibrationConstants.maxValidGpsStepDtSec {
            // Tunnel / GPS outage gap -> invalidate BOTH paired anchors simultaneously!
            // Only re-anchor immediately if a REAL new odometer packet ALSO arrived on this recovery tick.
            invalidatePairedIntervalLocked(countDisruption: true)
            lastSeenGpsFixKeyTime = g.fixKeyTime
            if isRealNewOdoPacket {
                establishPairedAnchorLocked(
                    rawOdo: rawOdo,
                    odoUpdateUptime: odoUpdateUptime,
                    gps: g,
                    effectiveSpeedKmh: effectiveSpeedKmh
                )
            }
            return
        }

        let stepMeters = TripGeoMath.haversineMeters(
            lat1: prevGps.lat, lon1: prevGps.lon,
            lat2: g.lat, lon2: g.lon
        )
        let impliedSpeedKmh = (stepMeters / dtGps) * 3.6
        if !stepMeters.isFinite || impliedSpeedKmh > OdometerCalibrationConstants.maxPlausibleGpsSpeedKmh {
            // True GPS drift/teleportation -> invalidate BOTH paired anchors simultaneously!
            invalidatePairedIntervalLocked(countDisruption: true)
            lastSeenGpsFixKeyTime = g.fixKeyTime
            if isRealNewOdoPacket {
                establishPairedAnchorLocked(
                    rawOdo: rawOdo,
                    odoUpdateUptime: odoUpdateUptime,
                    gps: g,
                    effectiveSpeedKmh: effectiveSpeedKmh
                )
            }
            return
        }

        if !inActivePairedSegment {
            inActivePairedSegment = true
            sessionPairedSegmentCount += 1
        }

        pendingPairedDurationSec += dtGps
        let bothStationary = prevGps.speedKmh < OdometerCalibrationConstants.stationarySpeedThresholdKmh
            && effectiveSpeedKmh < OdometerCalibrationConstants.stationarySpeedThresholdKmh
        if !(bothStationary && stepMeters < OdometerCalibrationConstants.stationaryJitterMaxMeters)
            && stepMeters >= OdometerCalibrationConstants.minMovingStepMeters {
            pendingPairedGpsDeltaKm += stepMeters / 1000.0
        }

        // Close & commit pending paired interval ONLY when a REAL new Ninebot odometer packet (or previously staged
        // odometer step whose timestamp is bidirectionally aligned with this recovered independent GPS fix)
        // confirms the right endpoint!
        if isRealNewOdoPacket {
            let pairedOdoInc = rawOdo - pOdoAnchor
            if pairedOdoInc >= 0 && pairedOdoInc < OdometerCalibrationConstants.maxValidOdoStepJumpKm {
                if odoAndGpsRightEndpointsAligned(gpsFixUptimeSec: g.fixUptimeSec, odoUpdateUptime: odoUpdateUptime) {
                    pairedValidGpsDeltaKm += pendingPairedGpsDeltaKm
                    pairedValidDurationSec += pendingPairedDurationSec
                    pairedValidOdoDeltaKm += pairedOdoInc
                    pendingPairedGpsDeltaKm = 0.0
                    pendingPairedDurationSec = 0.0
                    pairedOdoAnchorKm = rawOdo
                    pairedOdoAnchorUptime = odoUpdateUptime
                    stagedPairedOdoClose = nil
                } else if canStageOdoRightEndpoint(gpsFixUptimeSec: g.fixUptimeSec, odoUpdateUptime: odoUpdateUptime),
                          let odoUpd = odoUpdateUptime {
                    stagedPairedOdoClose = (rawOdo, odoUpd)
                } else {
                    stagedPairedOdoClose = nil
                }
            } else {
                invalidatePairedIntervalLocked(countDisruption: true)
                lastSeenGpsFixKeyTime = g.fixKeyTime
                establishPairedAnchorLocked(
                    rawOdo: rawOdo,
                    odoUpdateUptime: odoUpdateUptime,
                    gps: g,
                    effectiveSpeedKmh: effectiveSpeedKmh
                )
                return
            }
        } else if let staged = stagedPairedOdoClose {
            if odoAndGpsRightEndpointsAligned(gpsFixUptimeSec: g.fixUptimeSec, odoUpdateUptime: staged.odoUptime) {
                let pairedOdoInc = staged.odoKm - pOdoAnchor
                if pairedOdoInc >= 0 && pairedOdoInc < OdometerCalibrationConstants.maxValidOdoStepJumpKm {
                    pairedValidGpsDeltaKm += pendingPairedGpsDeltaKm
                    pairedValidDurationSec += pendingPairedDurationSec
                    pairedValidOdoDeltaKm += pairedOdoInc
                    pendingPairedGpsDeltaKm = 0.0
                    pendingPairedDurationSec = 0.0
                    pairedOdoAnchorKm = staged.odoKm
                    pairedOdoAnchorUptime = staged.odoUptime
                    stagedPairedOdoClose = nil
                } else {
                    stagedPairedOdoClose = nil
                }
            } else if g.fixUptimeSec - staged.odoUptime > Self.maxOdoRightEndpointGpsLagSec + 1e-6 {
                // DIST-12: GPS has moved >1.2s past the staged odometer packet -> staged endpoint is expired
                // and incomparable; discard it so it never closes a later GPS interval or blocks future pairing.
                stagedPairedOdoClose = nil
            }
        }

        lastPairedGpsSample = (g.lat, g.lon, g.fixKeyTime, g.fixUptimeSec, effectiveSpeedKmh)
        lastSeenGpsFixKeyTime = g.fixKeyTime
    }

    @discardableResult
    private func appendTrackPointIfNeededLocked(
        timestamp: TimeInterval,
        latitude: Double,
        longitude: Double,
        altitudeMeters: Double,
        speedKmh: Double,
        powerWatts: Double?,
        cellDeltaMv: Int?,
        voltageV: Double? = nil,
        currentA: Double? = nil,
        socPercent: Int? = nil,
        gearRaw: Int? = nil,
        allowCoordinateLess: Bool = false,
        horizontalAccuracyMeters: Double? = nil
    ) -> Bool {
        let hasValidCoord = TripGeoMath.isValidCoordinate(latitude: latitude, longitude: longitude)
        if !allowCoordinateLess {
            guard hasValidCoord else { return false }
        }
        let storedLat = allowCoordinateLess ? 0.0 : latitude
        let storedLon = allowCoordinateLess ? 0.0 : longitude
        let storedAlt = allowCoordinateLess ? 0.0 : (altitudeMeters.isFinite ? altitudeMeters : 0.0)

        if let last = lastAppendedTrackPoint {
            let dt = timestamp - last.timestamp
            if dt < 0 { return false }
            if allowCoordinateLess {
                // Coordinate-less BLE/BMS telemetry points are throttled strictly at 1 Hz.
                guard dt >= Self.trackSampleIntervalSec else { return false }
            } else if last.hasValidCoordinate {
                let distMeters = TripGeoMath.haversineMeters(
                    lat1: last.latitude,
                    lon1: last.longitude,
                    lat2: storedLat,
                    lon2: storedLon
                )
                // Keep sample if >= 1 Hz OR moved >= 5 m
                guard dt >= Self.trackSampleIntervalSec || distMeters >= Self.trackSampleMinDisplacementMeters else {
                    return false
                }
            }
            // First valid GPS fix recovering after a `(0, 0)` gap is recorded immediately without haversine check.
        }

        let cleanPower = powerWatts.flatMap { $0.isFinite ? $0 : nil }
        let storedSpeed: Double
        if speedKmh.isFinite {
            storedSpeed = speedKmh < 0 ? TripTrackPoint.missingSpeedSentinel : speedKmh
        } else {
            storedSpeed = TripTrackPoint.missingSpeedSentinel
        }
        let point = TripTrackPoint(
            timestamp: timestamp,
            latitude: storedLat,
            longitude: storedLon,
            altitudeMeters: storedAlt,
            speedKmh: storedSpeed,
            powerWatts: cleanPower,
            cellDeltaMv: cellDeltaMv,
            cellDeltaSampleTimestamp: cellDeltaMv == nil ? nil : _bmsTelemetry?.cellDeltaSampleTimestamp,
            voltageV: voltageV.flatMap { $0.isFinite ? $0 : nil },
            currentA: currentA.flatMap { $0.isFinite ? $0 : nil },
            socPercent: socPercent,
            gearRaw: gearRaw,
            horizontalAccuracyMeters: allowCoordinateLess ? nil : horizontalAccuracyMeters
        )
        let seq = nextTrackSequence
        nextTrackSequence += 1
        bufferedTrackPoints.append(SequencedTripTrackPoint(seq: seq, point: point))
        lastAppendedTrackPoint = point
        return true
    }

    private func resolvePowerWattsLocked(input: LiveRideTelemetryInput) -> Double? {
        let snapshot = input.snapshot
        let monotonicUptime = input.monotonicUptimeSec

        // 1. Fresh Smart BMS power always takes priority when BMS power frame itself is fresh
        //    AND arrived within the current session boundary (never reusing previous session's cached power).
        if isBMSPowerEligibleForCurrentSessionLocked(atMonotonicUptime: monotonicUptime),
           let bmsPower = _bmsTelemetry?.dischargePowerWatts,
           bmsPower.isFinite {
            return bmsPower
        }

        // 2. When TelemetrySourceArbiter explicitly annotated the power source, enforce source + freshness strictly:
        //    - `.smartBMS` or `.none` MUST NEVER leak stale BMS power into integration.
        //    - `.vehicleBLE` or `.externalController` is allowed only if finite and within freshness window.
        if let source = input.powerSource {
            switch source {
            case .externalController, .vehicleBLE:
                if let age = input.powerAgeSeconds {
                    let maxAge = min(max(0.5, _config.vehiclePowerMaxAgeSec), EnergyCredibilityPolicy.maxPowerSampleAgeSec)
                    guard age.isFinite, age >= -1.0, age <= maxAge else {
                        return nil
                    }
                }
                if let vehiclePower = snapshot.vehiclePowerWatts, vehiclePower.isFinite {
                    return vehiclePower
                }
                return nil
            case .smartBMS, .none:
                return nil
            }
        }

        // 3. Legacy callers that did not supply `powerSource`:
        //    Fallback to vehicle BLE power only when vehicle BLE is connected and reading is finite.
        if (snapshot.bleConnected || snapshot.telemetrySource.isDirectBLE),
           let vehiclePower = snapshot.vehiclePowerWatts,
           vehiclePower.isFinite {
            return vehiclePower
        }
        return nil
    }

    private func trimEnergyWindowLocked() {
        while energyWindow.count > 2,
              let oldest = energyWindow.first,
              let second = energyWindow.dropFirst().first,
              (sessionDistanceKm - second.cumKm) >= Self.maxWindowDistanceKm {
            _ = oldest
            energyWindow.removeFirst()
        }
    }

    private func computeEnergyMetricsLocked(
        snapshot: TelemetrySnapshot,
        monotonicUptime: TimeInterval,
        deviceId: String?,
        configuredNominalVoltage: Double?
    ) -> CustomEnergyMetrics {
        let oldest = energyWindow.first ?? EnergyWindowSample(cumKm: 0, cumConsumedWh: 0, cumRegenWh: 0)
        let windowKm = max(0.0, sessionDistanceKm - oldest.cumKm)

        var whPerKm: Double? = nil
        if windowKm >= Self.minWindowDistanceKm {
            let deltaConsumed = max(0.0, consumedWh - oldest.cumConsumedWh)
            let deltaRegen = max(0.0, regenWh - oldest.cumRegenWh)
            let deltaNet = deltaConsumed - deltaRegen
            let rawWhPerKm: Double
            if deltaNet > 0.01 {
                rawWhPerKm = deltaNet / windowKm
            } else if deltaConsumed > 0.01 {
                rawWhPerKm = deltaConsumed / windowKm
            } else {
                rawWhPerKm = 0.0
            }
            if rawWhPerKm > 0 {
                whPerKm = min(Self.maxReasonableWhPerKm, max(Self.minReasonableWhPerKm, rawWhPerKm))
            }
        }

        var dynamicRangeKm: Double? = nil
        if let wh = whPerKm,
           wh > 0,
           let remWh = estimateRemainingWhLocked(
               snapshot: snapshot,
               monotonicUptime: monotonicUptime,
               deviceId: deviceId,
               configuredNominalVoltage: configuredNominalVoltage
           ),
           remWh > 0 {
            dynamicRangeKm = min(Self.maxReasonableRangeKm, max(0.0, remWh / wh))
        }

        return CustomEnergyMetrics(
            whPerKm: whPerKm,
            dynamicRangeKm: dynamicRangeKm,
            consumedWh: consumedWh,
            regenWh: regenWh,
            sessionDistanceKm: sessionDistanceKm,
            windowDistanceKm: windowKm,
            vehicleOdometerCheckDeltaKm: observedVehicleOdoDeltaKm
        )
    }

    private func estimateRemainingWhLocked(
        snapshot: TelemetrySnapshot,
        monotonicUptime: TimeInterval,
        deviceId: String?,
        configuredNominalVoltage: Double?
    ) -> Double? {
        let nominalV = resolveNominalVoltageLocked(
            snapshot: snapshot,
            monotonicUptime: monotonicUptime,
            deviceId: deviceId,
            configuredNominalVoltage: configuredNominalVoltage
        )

        let bmsFresh = isBMSFreshLocked(atMonotonicUptime: monotonicUptime)
        let confirmedProfile = resolveConfirmedBatteryProfileLocked(deviceId: deviceId)

        // 1. Prefer direct fresh BMS remainingCapacityAh * nominalV (skip SOC-derived values and reject 0% SOC + >0 Ah contradiction)
        if bmsFresh,
           _bmsTelemetry?.isRemainingCapacityDerivedFromSoc != true,
           let remAh = _bmsTelemetry?.remainingCapacityAh, remAh.isFinite, remAh >= 0 {
            if let bmsSoc = _bmsTelemetry?.socPercent, bmsSoc == 0, remAh > 0 {
                return nil
            }
            return remAh * nominalV
        }

        // 2. Fallback to SOC% * packWh (prefer fresh BMS designCapacityAh, then user-confirmed capacityAh).
        //    When a known stable device UUID is active without BMS or per-device confirmed capacity,
        //    NEVER fall back to `_config.fallbackNominalPackWh` (return nil so dynamic range displays `--`).
        let soc: Int? = (bmsFresh ? _bmsTelemetry?.socPercent : nil) ?? snapshot.vehicleBatteryPercent
        guard let soc, soc >= 0, soc <= 100 else { return nil }

        let candidateId = deviceId ?? _bmsDeviceId
        let hasKnownDeviceUUID = Self.isValidStableDeviceUUID(candidateId)

        let packWh: Double
        if bmsFresh, let designAh = _bmsTelemetry?.designCapacityAh, designAh.isFinite, designAh > 1.0 {
            packWh = designAh * nominalV
        } else if let userAh = confirmedProfile?.capacityAh, userAh.isFinite, userAh > 1.0 {
            packWh = userAh * nominalV
        } else if !hasKnownDeviceUUID {
            packWh = max(100.0, _config.fallbackNominalPackWh)
        } else {
            return nil
        }
        return (Double(soc) / 100.0) * packWh
    }

    private func resolveConfirmedBatteryProfileLocked(deviceId: String?) -> CustomBatteryPackProfile? {
        let candidateId = deviceId ?? _bmsDeviceId
        if Self.isValidStableDeviceUUID(candidateId),
           let normKey = candidateId?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() {
            // Strict per-device isolation: when an online stable device UUID is known,
            // ONLY use that UUID's confirmed profile and NEVER inherit another device's or global default profile.
            if let deviceProfile = _persistedBatteryProfilesByUUID[normKey],
               deviceProfile.isUserConfirmed {
                return deviceProfile
            }
            return nil
        }
        if let defaultProfile = _config.defaultBatteryProfile, defaultProfile.isUserConfirmed {
            return defaultProfile
        }
        return nil
    }

    private func resolveNominalVoltageLocked(
        snapshot: TelemetrySnapshot,
        monotonicUptime: TimeInterval,
        deviceId: String?,
        configuredNominalVoltage: Double?
    ) -> Double {
        let candidateId = deviceId ?? _bmsDeviceId
        let normDeviceUUID: String? = Self.isValidStableDeviceUUID(candidateId)
            ? candidateId?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            : nil
        if normDeviceUUID != _lastResolvedDeviceUUID {
            let prevDevice = _lastResolvedDeviceUUID.map { CustomDiagnosticSanitizer.fingerprintDeviceID($0) } ?? "none"
            let nextDevice = normDeviceUUID.map { CustomDiagnosticSanitizer.fingerprintDeviceID($0) } ?? "none"
            _lastResolvedDeviceUUID = normDeviceUUID
            sessionLockedTransientNominalV = nil
            CustomDiagnosticLogStore.shared.log(
                level: .info,
                module: .rideHub,
                event: "battery_target_changed",
                message: "Battery target device changed \(prevDevice) -> \(nextDevice)",
                sessionId: sessionId ?? "",
                kv: ["from": prevDevice, "to": nextDevice]
            )
        }

        let confirmedProfile = resolveConfirmedBatteryProfileLocked(deviceId: normDeviceUUID)

        // 1. Explicit user configuration (per-call voltage, per-device UUID user-confirmed profile, or global config)
        if let userV = configuredNominalVoltage ?? (normDeviceUUID == nil ? _config.configuredNominalVoltage : nil),
           userV.isFinite, userV >= 24.0, userV <= 120.0 {
            _lastResolvedNominalVoltageSource = .userConfigured
            return userV
        }
        if let profileV = confirmedProfile?.effectiveNominalVoltageV {
            _lastResolvedNominalVoltageSource = .userConfigured
            return profileV
        }

        // 2. User-confirmed per-device nominal voltage (keyed strictly by stable UUID)
        if let normKey = normDeviceUUID,
           let persistedV = _persistedNominalVoltageByDevice[normKey],
           persistedV.isFinite, persistedV >= 24.0, persistedV <= 120.0 {
            _lastResolvedNominalVoltageSource = .persistedDeviceSpec
            return persistedV
        }

        // 3. Deterministic fresh BMS cell-count spec (user-confirmed chemistry takes priority over BMS-reported chemistry; NEVER instantaneous cell voltage)
        if isBMSFreshLocked(atMonotonicUptime: monotonicUptime),
           let bms = _bmsTelemetry,
           let bmsSpecV = Self.nominalVoltageFromBMSCellSpec(bms, chemistry: confirmedProfile?.chemistry ?? bms.batteryChemistry) {
            _lastResolvedNominalVoltageSource = .bmsCellSpec
            return bmsSpecV
        }

        // 4. Upstream snapshot nominal voltage (already resolved by BatteryResolver from user settings / vehicle spec)
        if let nom = snapshot.batteryNominalVoltage, nom >= 24, nom <= 120 {
            _lastResolvedNominalVoltageSource = .snapshotNominal
            return Double(nom)
        }

        // 5. Transient terminal voltage estimate (NEVER persisted; locked within the current session once inferred
        //    so voltage sag across a threshold cannot cause mid-ride tier jumping).
        if let lockedTransient = sessionLockedTransientNominalV {
            _lastResolvedNominalVoltageSource = .transientVoltageEstimate
            return lockedTransient
        }
        let liveV = (isBMSFreshLocked(atMonotonicUptime: monotonicUptime) ? _bmsTelemetry?.packVoltageVolts : nil)
            ?? snapshot.vehicleBatteryVoltage
        if let v = liveV, v.isFinite, v >= 20.0 {
            _lastResolvedNominalVoltageSource = .transientVoltageEstimate
            let tier: Double
            switch v {
            case ..<56.0: tier = 48.0
            case ..<68.5: tier = 60.0
            case ..<85.5: tier = 72.0
            case ..<98.0: tier = 84.0
            default: tier = 96.0
            }
            sessionLockedTransientNominalV = tier
            return tier
        }

        _lastResolvedNominalVoltageSource = .defaultFallback
        return 72.0
    }

    private func updateSessionBMSExtremesLocked(_ bms: BMSTelemetry, includePowerExtremes: Bool = true) {
        if let delta = bms.deltaCellMillivolts, delta >= 0 {
            sessionMaxCellDeltaMv = sessionMaxCellDeltaMv.map { max($0, delta) } ?? delta
        }
        if let maxT = bms.temperaturesC.filter({ $0.isFinite && $0 > -40 && $0 < 150 }).max() {
            sessionMaxCellTempC = sessionMaxCellTempC.map { max($0, maxT) } ?? maxT
        }
        if let mosT = bms.mosfetTempC, mosT.isFinite, mosT > -40, mosT < 180 {
            sessionMaxMosTempC = sessionMaxMosTempC.map { max($0, mosT) } ?? mosT
        }
        if includePowerExtremes {
            if let p = bms.dischargePowerWatts, p.isFinite {
                if p > Self.powerDeadbandWatts {
                    sessionPeakPowerW = max(sessionPeakPowerW, p)
                } else if p < -Self.powerDeadbandWatts {
                    sessionPeakRegenW = max(sessionPeakRegenW, abs(p))
                }
            }
            if let cur = bms.currentAmps, cur.isFinite {
                // Convention: negative = discharging, positive = charging/regen
                if cur < 0 {
                    sessionPeakDischargeCurrentA = max(sessionPeakDischargeCurrentA, abs(cur))
                } else if cur > 0 {
                    sessionPeakChargeCurrentA = max(sessionPeakChargeCurrentA, cur)
                }
            }
        }
        if let remAh = bms.remainingCapacityAh, remAh.isFinite, remAh >= 0.0 {
            if sessionStartRemainingAh == nil {
                sessionStartRemainingAh = remAh
            }
            sessionLatestRemainingAh = remAh
        }
        if let packV = bms.packVoltageVolts, packV.isFinite, packV > 10.0 {
            sessionVoltageSumV += packV
            sessionVoltageSampleCount += 1
        }
    }

    private func archiveCurrentSessionLocked(
        sessionId: String,
        at endTs: TimeInterval,
        reason: String,
        bypassMinimumDistance: Bool = false
    ) -> CustomTripArchiveSummary? {
        guard sessionActive else {
            return nil
        }
        guard bypassMinimumDistance || sessionDistanceKm >= _config.minimumArchiveDistanceKm else {
            let elapsedSec: TimeInterval = {
                if accumulatedActiveDurationSec > 0 { return accumulatedActiveDurationSec }
                if let s = sessionStartedAt { return max(0.0, endTs - s) }
                return 0.0
            }()
            CustomDiagnosticLogStore.shared.log(
                level: .warn,
                module: .rideHub,
                event: "short_trip_discarded",
                message: "Short trip discarded below minimum archive distance",
                sessionId: sessionId,
                kv: [
                    "dist_km": String(format: "%.3f", sessionDistanceKm),
                    "min_km": String(format: "%.2f", _config.minimumArchiveDistanceKm),
                    "dur_s": String(format: "%.1f", elapsedSec),
                    "speed_src": lastSessionSpeedSource,
                    "valid_gps_pts": "\(sessionValidGPSPointCount)",
                    "reason": reason
                ]
            )
            return nil
        }
        let startTs = sessionStartedAt ?? endTs
        let effectiveEndTs = max(startTs, sessionLastActiveWallTimestamp ?? endTs, endTs)
        let duration: TimeInterval
        if accumulatedActiveDurationSec > 0 {
            duration = max(1.0, accumulatedActiveDurationSec)
        } else if let startMono = sessionStartedMonotonicUptime,
                  let endMono = lastMonotonicUptimeSec,
                  endMono >= startMono {
            duration = max(1.0, endMono - startMono)
        } else {
            duration = max(1.0, effectiveEndTs - startTs)
        }
        let avgSpeed = (sessionDistanceKm / duration) * 3600.0
        let netWh = max(0.0, consumedWh - regenWh)
        let avgWhPerKm: Double? = sessionDistanceKm >= 0.1
            ? (netWh > 0.01 ? netWh / sessionDistanceKm : (consumedWh > 0.01 ? consumedWh / sessionDistanceKm : nil))
            : nil

        let movingDuration: Double? = sessionMovingDurationSec > 0.0 ? sessionMovingDurationSec : nil
        let movingAvgSpeed: Double? = movingDuration.map { (sessionDistanceKm / $0) * 3600.0 }
        let elevGain: Double? = sessionElevationAccumulator.validSampleCount > 0 ? sessionElevationAccumulator.gainMeters : nil
        let elevLoss: Double? = sessionElevationAccumulator.validSampleCount > 0 ? sessionElevationAccumulator.lossMeters : nil
        let peakDisA: Double? = sessionPeakDischargeCurrentA > 0.0 ? sessionPeakDischargeCurrentA : nil
        let peakChgA: Double? = sessionPeakChargeCurrentA > 0.0 ? sessionPeakChargeCurrentA : nil
        let ahDelta: Double? = {
            if let s = sessionStartRemainingAh, let e = sessionLatestRemainingAh {
                return s - e
            }
            return nil
        }()

        let avgVForCheck: Double? = sessionVoltageSampleCount > 0
            ? (sessionVoltageSumV / Double(sessionVoltageSampleCount))
            : nil
        if let check = EnergyCredibilityPolicy.coulombCounterCrossCheck(
            startRemainingAh: sessionStartRemainingAh,
            endRemainingAh: sessionLatestRemainingAh,
            avgVoltageV: avgVForCheck,
            integratedNetWh: consumedWh - regenWh
        ), let devPct = check.deviationPercent, abs(devPct) > 25.0 {
            CustomDiagnosticLogStore.shared.log(
                level: .warn,
                module: .rideHub,
                event: "coulomb_crosscheck_divergence",
                message: "Coulomb counter diverges from integrated Wh by \(String(format: "%.1f", devPct))%",
                sessionId: sessionId,
                kv: [
                    "dev_pct": String(format: "%.1f", devPct),
                    "integrated_wh": String(format: "%.1f", consumedWh - regenWh)
                ]
            )
        }
        CustomDiagnosticLogStore.shared.log(
            level: .info,
            module: .rideHub,
            event: "trip_archived",
            message: "Trip archived (\(String(format: "%.2f", sessionDistanceKm)) km, \(Int(duration))s, reason=\(reason))",
            sessionId: sessionId,
            kv: [
                "dist_km": String(format: "%.3f", sessionDistanceKm),
                "dur_s": String(format: "%.1f", duration),
                "consumed_wh": String(format: "%.1f", consumedWh),
                "regen_wh": String(format: "%.1f", regenWh),
                "valid_gps_pts": "\(sessionValidGPSPointCount)",
                "reason": reason
            ]
        )
        return CustomTripArchiveSummary(
            id: sessionId,
            startedAt: startTs,
            endedAt: effectiveEndTs,
            distanceKm: sessionDistanceKm,
            durationSec: duration,
            maxSpeedKmh: sessionMaxSpeedKmh,
            avgSpeedKmh: avgSpeed,
            peakPowerWatts: sessionPeakPowerW,
            peakRegenWatts: sessionPeakRegenW,
            consumedWh: consumedWh,
            regenWh: regenWh,
            avgWhPerKm: avgWhPerKm,
            maxCellDeltaMv: sessionMaxCellDeltaMv,
            maxCellTempC: sessionMaxCellTempC,
            maxMosTempC: sessionMaxMosTempC,
            archiveReason: reason,
            movingDurationSec: movingDuration,
            movingAvgSpeedKmh: movingAvgSpeed,
            elevationGainMeters: elevGain,
            elevationLossMeters: elevLoss,
            startSocPercent: sessionStartSocPercent,
            endSocPercent: sessionLatestSocPercent,
            startVoltageV: sessionStartVoltageV,
            endVoltageV: sessionLatestVoltageV,
            peakDischargeCurrentA: peakDisA,
            peakChargeCurrentA: peakChgA,
            minFrontTireBar: sessionMinFrontTireBar,
            minRearTireBar: sessionMinRearTireBar,
            weatherText: sessionWeatherText,
            ambientTempC: sessionAmbientTempC,
            bmsConsumedAhDelta: ahDelta,
            note: nil,
            updatedAt: effectiveEndTs,
            vehicleDeviceId: sessionDeviceId ?? _vehicleBleDeviceId ?? _bmsDeviceId
        )
    }

    private func updateSessionV2DimensionsLocked(
        snapshot: TelemetrySnapshot,
        atMonotonicUptime mono: TimeInterval,
        validSpeedKmh: Double?
    ) {
        // 1. Unified elevation gain/loss via RideElevationAccumulator (3.0m unified hysteresis,
        //    low-speed freeze < 2.0 km/h, stop-recovery / source-switch / fix-recovery anchor rebuild).
        let explicitValidity = snapshot.hasValidAltitude
        let altAvailable: Bool = {
            if let explicit = explicitValidity { return explicit }
            return snapshot.hasGPSFix
        }()
        let altSource: RideAltitudeSource = snapshot.altitudeSource != .unknown ? snapshot.altitudeSource : .gps
        let altValue: Double? = (altAvailable && snapshot.altitudeMeters.isFinite) ? snapshot.altitudeMeters : nil
        _ = sessionElevationAccumulator.ingest(
            altitudeMeters: altValue,
            source: altSource,
            speedKmh: validSpeedKmh,
            timestamp: mono,
            treatZeroAsInvalid: explicitValidity != true
        )

        // 2. SOC & pack voltage start/end tracking (prefer fresh BMS, fallback to vehicle BLE)
        let bmsFresh = isBMSFreshLocked(atMonotonicUptime: mono)
        if let soc = (bmsFresh ? _bmsTelemetry?.socPercent : nil) ?? snapshot.vehicleBatteryPercent,
           (0...100).contains(soc) {
            if sessionStartSocPercent == nil { sessionStartSocPercent = soc }
            sessionLatestSocPercent = soc
        }
        if let v = (bmsFresh ? _bmsTelemetry?.packVoltageVolts : nil) ?? snapshot.vehicleBatteryVoltage,
           v.isFinite, v > 10.0 {
            if sessionStartVoltageV == nil { sessionStartVoltageV = v }
            sessionLatestVoltageV = v
        }

        // 3. Minimum front/rear tire pressures (ignoring preview samples)
        if !snapshot.tirePressure.isSamplePreview {
            if let f = snapshot.tirePressure.frontPressureBar, f.isFinite, f > 0.2, f < 10.0 {
                sessionMinFrontTireBar = sessionMinFrontTireBar.map { min($0, f) } ?? f
            }
            if let r = snapshot.tirePressure.rearPressureBar, r.isFinite, r > 0.2, r < 10.0 {
                sessionMinRearTireBar = sessionMinRearTireBar.map { min($0, r) } ?? r
            }
        }

        // 4. Weather & ambient temperature
        let cond = snapshot.weather.conditionText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cond.isEmpty {
            sessionWeatherText = cond
        }
        if let temp = snapshot.weather.temperatureC, temp.isFinite, temp > -50.0, temp < 70.0 {
            sessionAmbientTempC = temp
        }
    }
}
