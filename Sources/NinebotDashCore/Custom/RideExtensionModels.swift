// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

import Foundation

// MARK: - Phase 7: Data Quality Report, Event Timeline & Sidecar Metadata Models

public enum RideDataQualityGrade: String, Codable, Sendable, Equatable {
    case a = "A"
    case b = "B"
    case c = "C"
    case d = "D"

    public var label: String {
        switch self {
        case .a: return "A · 采集较完整"
        case .b: return "B · 采集一般"
        case .c: return "C · 缺失较多"
        case .d: return "D · 数据不足"
        }
    }
}

public struct RideDataQualityReport: Codable, Sendable, Equatable {
    public let grade: RideDataQualityGrade
    public let totalPointCount: Int
    public let validGpsRatio: Double
    public let powerCoverageRatio: Double
    public let voltageCoverageRatio: Double
    public let currentCoverageRatio: Double
    public let cellDeltaCoverageRatio: Double
    public let telemetryGapCount: Int
    public let medianIntervalSec: TimeInterval?
    public let p95IntervalSec: TimeInterval?
    public let notes: [String]
}

public enum RideDataQualityAnalyzer {
    public static func analyze(
        trip: RecordedTrip,
        powerReport: RidePowerEnergyReport? = nil,
        batteryReport: RideBatteryReport? = nil
    ) -> RideDataQualityReport {
        let pts = trip.trackPoints
        let n = pts.count
        let gpsValidCount = pts.lazy.filter { TripGeoMath.isValidCoordinate(latitude: $0.latitude, longitude: $0.longitude) }.count
        let gpsRatio = n > 0 ? Double(gpsValidCount) / Double(n) : 0.0

        var dts: [TimeInterval] = []
        var gapCount = 0
        var lastTs: TimeInterval?
        for p in pts where p.timestamp.isFinite {
            if let prev = lastTs {
                let dt = p.timestamp - prev
                if dt > 0 {
                    dts.append(dt)
                    if dt > RideAnalyticsThresholds.default.maxContinuousGapSec { gapCount += 1 }
                }
            }
            lastTs = p.timestamp
        }
        dts.sort()
        let medDt = dts.isEmpty ? nil : (dts[(dts.count - 1) / 2] + dts[dts.count / 2]) / 2
        let p95Dt = dts.isEmpty ? nil : dts[Int(ceil(Double(dts.count) * 0.95)) - 1]

        let pr = powerReport ?? RidePowerEnergyAnalyzer.analyze(trip: trip)
        let br = batteryReport ?? RideBatteryAnalyzer.analyze(trip: trip)
        let powerCov = pr.power.powerCoverageRatio
        let voltCov = br.voltage.coverageRatio
        let curCov = br.cRate.currentCoverageRatio
        let deltaCov = br.cellDelta.coverageRatio

        var notes: [String] = []
        if dts.isEmpty { notes.append("采样时间不足，无法判断记录是否连续") }
        if powerCov < 0.85 { notes.append("功率记录不足，部分路段的能耗可能无法计算") }
        notes.append("采集等级看记录是否齐全。有坐标的采样点包含漂移点，轨迹筛选结果见「仪表里程校准与 GPS 对照」。")

        let score = (gpsRatio * 0.30) + (powerCov * 0.30) + (voltCov * 0.20) + (deltaCov * 0.20)
        let grade: RideDataQualityGrade
        if dts.isEmpty { grade = .d }
        else if score >= 0.88 && gapCount <= 2 { grade = .a }
        else if score >= 0.65 { grade = .b }
        else if score >= 0.30 { grade = .c }
        else { grade = .d }

        return RideDataQualityReport(
            grade: grade, totalPointCount: n, validGpsRatio: gpsRatio,
            powerCoverageRatio: powerCov, voltageCoverageRatio: voltCov,
            currentCoverageRatio: curCov, cellDeltaCoverageRatio: deltaCov,
            telemetryGapCount: gapCount, medianIntervalSec: medDt, p95IntervalSec: p95Dt, notes: notes
        )
    }
}

// MARK: - Unified Event Timeline

public struct RideTimelineEvent: Codable, Sendable, Equatable, Identifiable {
    public enum Category: String, Codable, Sendable, Equatable {
        case start, end, stop, peakSpeed, peakPower, peakRegen, minVoltage, maxCellDelta, harshAccel, harshBrake, manualMarker
    }
    public let id: String
    public let category: Category
    public let title: String
    public let detail: String
    public let timestamp: TimeInterval
    public let elapsedSec: TimeInterval
    public let latitude: Double?
    public let longitude: Double?
}

public enum RideEventTimelineBuilder {
    public static func build(
        trip: RecordedTrip,
        behavior: RideBehaviorAnalysis,
        power: RidePowerEnergyReport,
        battery: RideBatteryReport,
        pro: RideProAnalyticsReport
    ) -> [RideTimelineEvent] {
        let startT = trip.trackPoints.first?.timestamp ?? trip.summary.startedAt
        let endT = trip.trackPoints.last?.timestamp ?? trip.summary.endedAt
        var events: [RideTimelineEvent] = []

        func coordNear(_ ts: TimeInterval) -> (Double?, Double?) {
            guard let pt = trip.trackPoints.min(by: { abs($0.timestamp - ts) < abs($1.timestamp - ts) }),
                  TripGeoMath.isValidCoordinate(latitude: pt.latitude, longitude: pt.longitude) else { return (nil, nil) }
            return (pt.latitude, pt.longitude)
        }

        let sc = coordNear(startT)
        events.append(RideTimelineEvent(
            id: "start", category: .start, title: "出发",
            detail: String(format: "总里程 %.2f km", trip.summary.distanceKm),
            timestamp: startT, elapsedSec: 0, latitude: sc.0, longitude: sc.1
        ))

        for (idx, stop) in behavior.stopEvents.enumerated() {
            let c = coordNear(stop.startTimestamp)
            events.append(RideTimelineEvent(
                id: "stop-\(idx)", category: .stop, title: "停车 #\(idx + 1)",
                detail: String(format: "停留 %.0f 秒", stop.durationSec),
                timestamp: stop.startTimestamp, elapsedSec: max(0, stop.startTimestamp - startT),
                latitude: stop.latitude ?? c.0, longitude: stop.longitude ?? c.1
            ))
        }

        if let maxSpdPt = trip.trackPoints.max(by: { $0.speedKmh < $1.speedKmh }), maxSpdPt.speedKmh > 0 {
            let valid = TripGeoMath.isValidCoordinate(latitude: maxSpdPt.latitude, longitude: maxSpdPt.longitude)
            events.append(RideTimelineEvent(
                id: "peak-speed", category: .peakSpeed, title: "最高车速",
                detail: String(format: "%.1f km/h", maxSpdPt.speedKmh),
                timestamp: maxSpdPt.timestamp, elapsedSec: max(0, maxSpdPt.timestamp - startT),
                latitude: valid ? maxSpdPt.latitude : nil, longitude: valid ? maxSpdPt.longitude : nil
            ))
        }

        if let maxPPt = trip.trackPoints.compactMap({ p -> (TripTrackPoint, Double)? in
            guard let w = p.powerWatts, w > 15.0 else { return nil }
            return (p, w)
        }).max(by: { $0.1 < $1.1 }) {
            let valid = TripGeoMath.isValidCoordinate(latitude: maxPPt.0.latitude, longitude: maxPPt.0.longitude)
            events.append(RideTimelineEvent(
                id: "peak-power", category: .peakPower, title: "峰值输出功率",
                detail: "\(Int(maxPPt.1.rounded())) W",
                timestamp: maxPPt.0.timestamp, elapsedSec: max(0, maxPPt.0.timestamp - startT),
                latitude: valid ? maxPPt.0.latitude : nil, longitude: valid ? maxPPt.0.longitude : nil
            ))
        }

        if let minV = battery.voltage.minVoltageV, let minVTs = battery.voltage.minVoltageTimestamp {
            let c = coordNear(minVTs)
            events.append(RideTimelineEvent(
                id: "min-voltage", category: .minVoltage, title: "最低母线电压",
                detail: String(format: "%.1f V", minV),
                timestamp: minVTs, elapsedSec: max(0, minVTs - startT), latitude: c.0, longitude: c.1
            ))
        }

        if let maxD = battery.cellDelta.maxCellDeltaMv, let maxDTs = battery.cellDelta.maxCellDeltaTimestamp, maxD > 0 {
            let c = coordNear(maxDTs)
            events.append(RideTimelineEvent(
                id: "max-cell-delta", category: .maxCellDelta, title: "最大电芯压差",
                detail: "\(maxD) mV",
                timestamp: maxDTs, elapsedSec: max(0, maxDTs - startT), latitude: c.0, longitude: c.1
            ))
        }

        for h in pro.harshEvents.prefix(8) {
            let valid = TripGeoMath.isValidCoordinate(latitude: h.latitude, longitude: h.longitude)
            events.append(RideTimelineEvent(
                id: h.id, category: h.kind == .harshAcceleration ? .harshAccel : .harshBrake,
                title: h.kind == .harshAcceleration ? "急加速" : "急减速",
                detail: String(format: "%.1f m/s² @ %.0f km/h", h.accelerationMps2, h.speedKmh),
                timestamp: h.timestamp, elapsedSec: max(0, h.timestamp - startT),
                latitude: valid ? h.latitude : nil, longitude: valid ? h.longitude : nil
            ))
        }

        let ec = coordNear(endT)
        events.append(RideTimelineEvent(
            id: "end", category: .end, title: "到达终点",
            detail: String(format: "耗时 %.0f 分钟", trip.summary.durationSec / 60.0),
            timestamp: endT, elapsedSec: max(0, endT - startT), latitude: ec.0, longitude: ec.1
        ))

        return events.sorted { $0.timestamp < $1.timestamp }
    }

    /// Merges manual markers into an existing timeline without changing the `build(...)` signature.
    public static func mergeManualMarkers(
        events: [RideTimelineEvent],
        markers: [TripManualMarker],
        tripStartTimestamp: TimeInterval
    ) -> [RideTimelineEvent] {
        guard !markers.isEmpty else { return events }
        var combined = events
        combined.reserveCapacity(events.count + markers.count)
        for marker in markers {
            var parts: [String] = []
            if let note = marker.note, !note.isEmpty { parts.append(note) }
            if let spd = marker.speedKmh { parts.append(String(format: "%.1f km/h", spd)) }
            if let pwr = marker.powerWatts { parts.append(String(format: "%.0f W", pwr)) }
            if let soc = marker.socPercent { parts.append("\(soc)%") }
            let detail = parts.isEmpty ? marker.kind.displayName : parts.joined(separator: " · ")
            let elapsed = marker.elapsedSec ?? max(0.0, marker.createdAt - tripStartTimestamp)
            combined.append(RideTimelineEvent(
                id: "manual-marker-\(marker.id)",
                category: .manualMarker,
                title: marker.kind.displayName,
                detail: detail,
                timestamp: marker.createdAt,
                elapsedSec: elapsed,
                latitude: marker.latitude,
                longitude: marker.longitude
            ))
        }
        return combined.sorted {
            if abs($0.timestamp - $1.timestamp) > 1e-6 {
                return $0.timestamp < $1.timestamp
            }
            return $0.id < $1.id
        }
    }
}

// MARK: - Sidecar Extension Metadata (Zero Schema V1/V2 Mutation)

public struct RideTripBatteryCapacitySnapshot: Codable, Sendable, Equatable {
    public let deviceUUID: String?
    public let label: String
    public let capacityAh: Double?
    public let nominalVoltageV: Double?
    public let nominalWh: Double

    public init(
        deviceUUID: String? = nil,
        label: String,
        capacityAh: Double? = nil,
        nominalVoltageV: Double? = nil,
        nominalWh: Double
    ) {
        self.deviceUUID = deviceUUID
        self.label = label
        self.capacityAh = capacityAh
        self.nominalVoltageV = nominalVoltageV
        self.nominalWh = nominalWh
    }
}

public struct RideTripSidecarMetadata: Codable, Sendable, Equatable {
    public var tags: [String]
    public var vehicleSnapshotName: String?
    public var batteryDeviceUUID: String?
    public var batterySnapshotLabel: String?
    public var batteryCapacityAh: Double?
    public var batteryNominalVoltageV: Double?
    public var batteryNominalWh: Double?
    public var modTag: String?
    public var odometerSnapshot: RideTripOdometerSnapshot?

    public init(
        tags: [String] = [],
        vehicleSnapshotName: String? = nil,
        batteryDeviceUUID: String? = nil,
        batterySnapshotLabel: String? = nil,
        batteryCapacityAh: Double? = nil,
        batteryNominalVoltageV: Double? = nil,
        batteryNominalWh: Double? = nil,
        modTag: String? = nil,
        odometerSnapshot: RideTripOdometerSnapshot? = nil
    ) {
        self.tags = tags
        self.vehicleSnapshotName = vehicleSnapshotName
        self.batteryDeviceUUID = batteryDeviceUUID
        self.batterySnapshotLabel = batterySnapshotLabel
        self.batteryCapacityAh = batteryCapacityAh
        self.batteryNominalVoltageV = batteryNominalVoltageV
        self.batteryNominalWh = batteryNominalWh
        self.modTag = modTag
        self.odometerSnapshot = odometerSnapshot
    }
}

/// Pure resolver for V3-03 historical battery identity & capacity snapshot consistency.
/// Guarantees historical trips use ONLY their own bound snapshot and NEVER fall back to current battery settings.
public enum RideBatterySnapshotResolver {
    /// V3-03b: Independent credibility check for automatic historical battery binding.
    /// ONLY an actual online BMS UUID (`.onlineBMS`) is credible; vehicle BLE, offline preferred BMS, and global default are strictly rejected.
    public static func isCredibleHistoricalBatteryTarget(_ target: CustomBatteryProfileTarget) -> Bool {
        guard case .onlineBMS(let uuid) = target else { return false }
        return CustomRideSessionHub.isValidStableDeviceUUID(uuid)
    }

    /// V3-03b: Builds a confirmed historical snapshot strictly from a credible online BMS target.
    /// Rejects `.onlineVehicleBLE`, `.offlinePreferredBMS`, `.globalDefault`, and unconfirmed profiles.
    public static func makeConfirmedHistoricalSnapshot(
        from target: CustomBatteryProfileTarget,
        profile: CustomBatteryPackProfile?,
        customLabel: String? = nil
    ) -> RideTripBatteryCapacitySnapshot? {
        guard case .onlineBMS(let uuid) = target,
              CustomRideSessionHub.isValidStableDeviceUUID(uuid) else {
            return nil
        }
        return makeConfirmedSnapshot(deviceUUID: uuid, profile: profile, customLabel: customLabel)
    }

    /// Builds a confirmed historical snapshot only when battery identity is credible AND capacity/voltage are user-confirmed.
    public static func makeConfirmedSnapshot(
        deviceUUID: String?,
        profile: CustomBatteryPackProfile?,
        customLabel: String? = nil
    ) -> RideTripBatteryCapacitySnapshot? {
        guard let profile, profile.isUserConfirmed,
              let ah = profile.capacityAh, ah.isFinite, ah >= 5.0, ah <= 300.0,
              let v = profile.effectiveNominalVoltageV, v.isFinite, v >= 24.0, v <= 120.0 else {
            return nil
        }
        let normUUID: String? = CustomRideSessionHub.isValidStableDeviceUUID(deviceUUID)
            ? deviceUUID?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            : nil
        let trimmedLabel = customLabel?.trimmingCharacters(in: .whitespacesAndNewlines)
        let explicitLabel = (trimmedLabel?.isEmpty == false) ? trimmedLabel : nil

        // Credible identity required: either a valid stable device UUID or an explicit user label.
        guard normUUID != nil || explicitLabel != nil else { return nil }

        let wh = ah * v
        let finalLabel: String
        if let explicitLabel {
            finalLabel = explicitLabel
        } else if let product = profile.confirmedProduct {
            finalLabel = product.label
        } else if let normUUID {
            let shortId = String(normUUID.prefix(8))
            finalLabel = String(format: "%.0fV %.0fAh (%.0fWh) · %@", v, ah, wh, shortId)
        } else {
            return nil
        }

        return RideTripBatteryCapacitySnapshot(
            deviceUUID: normUUID,
            label: finalLabel,
            capacityAh: ah,
            nominalVoltageV: v,
            nominalWh: wh
        )
    }

    /// Resolves ONLY the trip's own historical bound capacity (Ah, V, Wh). Never falls back to current battery config.
    public static func resolvedHistoricalCapacity(for meta: RideTripSidecarMetadata?) -> RideTripBatteryCapacitySnapshot? {
        guard let meta else { return nil }
        let normUUID = normalizedUUID(meta.batteryDeviceUUID)
        let normLabel = normalizedLabel(meta.batterySnapshotLabel)
        let ah = (meta.batteryCapacityAh?.isFinite == true && (meta.batteryCapacityAh ?? 0) >= 5.0) ? meta.batteryCapacityAh : nil
        let v = (meta.batteryNominalVoltageV?.isFinite == true && (meta.batteryNominalVoltageV ?? 0) >= 24.0) ? meta.batteryNominalVoltageV : nil
        let storedWh = (meta.batteryNominalWh?.isFinite == true && (meta.batteryNominalWh ?? 0) > 100.0) ? meta.batteryNominalWh : nil

        let consistentWh: Double?
        if let ah, let v {
            consistentWh = ah * v
        } else {
            consistentWh = storedWh
        }
        guard let wh = consistentWh, wh > 100.0 else { return nil }

        // Capacity without any identity is still returned for single-trip detail if explicitly bound,
        // while long-term health enforces identity isolation via `effectiveIdentity(for:)`.
        let label = normLabel ?? normUUID.map { "BMS-\($0.prefix(8))" } ?? String(format: "%.0fWh", wh)
        return RideTripBatteryCapacitySnapshot(
            deviceUUID: normUUID,
            label: label,
            capacityAh: ah,
            nominalVoltageV: v,
            nominalWh: wh
        )
    }

    public static func normalizedUUID(_ raw: String?) -> String? {
        guard CustomRideSessionHub.isValidStableDeviceUUID(raw),
              let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return trimmed.uppercased()
    }

    public static func normalizedLabel(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    /// Returns a non-nil identity key when the trip is bound to a known battery (UUID preferred over label).
    public static func effectiveIdentityKey(for meta: RideTripSidecarMetadata?) -> String? {
        if let uuid = normalizedUUID(meta?.batteryDeviceUUID) { return "uuid:\(uuid)" }
        if let label = normalizedLabel(meta?.batterySnapshotLabel) { return "label:\(label)" }
        return nil
    }
}

protocol CustomPreferenceStore {
    func data(forKey key: String) -> Data?
    func string(forKey key: String) -> String?
    func set(_ value: Any?, forKey key: String)
}

extension UserDefaults: CustomPreferenceStore {}

public enum RideTripSidecarStorageState: Equatable, Sendable {
    case healthy
    case corrupted(String)

    public var isHealthy: Bool {
        if case .healthy = self { return true }
        return false
    }
}

public enum RideTripSidecarStoreError: Error, LocalizedError, Equatable, Sendable {
    case corruptedStorage(String)
    case encodingFailed(String)
    case concurrentModification(tripId: String)

    public var errorDescription: String? {
        switch self {
        case .corruptedStorage(let detail):
            return "行程扩展元数据存储已损坏：\(detail)"
        case .encodingFailed(let detail):
            return "行程扩展元数据编码失败：\(detail)"
        case .concurrentModification(let tripId):
            return "行程扩展元数据已被外部并发修改，已拒绝覆盖（\(tripId)）"
        }
    }
}

/// Core testable persistence layer for V3 trip sidecar metadata (zero RecordedTrip V1/V2 schema mutation).
public final class RideTripSidecarStore: @unchecked Sendable {
    public static let defaultStorageKey = "custom.rideV3.tripMetadata.v1"

    private let userDefaults: CustomPreferenceStore
    private let storageKey: String
    private let lock = NSLock()
    private var cache: [String: RideTripSidecarMetadata] = [:]
    private var _storageState: RideTripSidecarStorageState = .healthy

    public var storageState: RideTripSidecarStorageState {
        lock.withLock { _storageState }
    }

    public convenience init(userDefaults: UserDefaults = .standard, storageKey: String = RideTripSidecarStore.defaultStorageKey) {
        self.init(userDefaults: userDefaults as CustomPreferenceStore, storageKey: storageKey)
    }

    init(userDefaults: CustomPreferenceStore, storageKey: String = RideTripSidecarStore.defaultStorageKey) {
        self.userDefaults = userDefaults
        self.storageKey = storageKey
        if let data = userDefaults.data(forKey: storageKey) {
            do {
                self.cache = try JSONDecoder().decode([String: RideTripSidecarMetadata].self, from: data)
                self._storageState = .healthy
            } catch {
                self.cache = [:]
                self._storageState = .corrupted(error.localizedDescription)
            }
        }
    }

    public func allMetadata() -> [String: RideTripSidecarMetadata] {
        lock.withLock { cache }
    }

    public func allMetadataThrowing() throws -> [String: RideTripSidecarMetadata] {
        try lock.withLock {
            if case .corrupted(let detail) = _storageState {
                throw RideTripSidecarStoreError.corruptedStorage(detail)
            }
            return cache
        }
    }

    public func metadata(for tripId: String) -> RideTripSidecarMetadata {
        lock.withLock { cache[tripId] ?? RideTripSidecarMetadata() }
    }

    @discardableResult
    public func updateMetadata(for tripId: String, mutate: (inout RideTripSidecarMetadata) -> Void) -> RideTripSidecarMetadata {
        let updated: RideTripSidecarMetadata = lock.withLock {
            var current = cache[tripId] ?? RideTripSidecarMetadata()
            mutate(&current)
            cache[tripId] = current
            if let encoded = try? JSONEncoder().encode(cache) {
                userDefaults.set(encoded, forKey: storageKey)
            }
            return current
        }
        return updated
    }

    /// Explicit correction of an existing pack, never an automatic fallback for future rides.
    /// Keep a recoverable copy of the old sidecar before a single, locked batch write.
    public func correctBatteryHistory(
        tripIDs: [String], deviceUUID: String, profile: CustomBatteryPackProfile
    ) throws -> Int {
        guard let product = profile.confirmedProduct,
              let uuid = RideBatterySnapshotResolver.normalizedUUID(deviceUUID),
              let snapshot = RideBatterySnapshotResolver.makeConfirmedSnapshot(deviceUUID: uuid, profile: profile)
        else { return 0 }
        return try lock.withLock {
            if case .corrupted(let detail) = _storageState {
                throw RideTripSidecarStoreError.corruptedStorage(detail)
            }
            var updated = cache
            var changed = 0
            let oldLabel = "48V 90Ah (4320Wh) · \(uuid.prefix(8))"
            let standardLabel = "54V 90Ah (4860Wh) · \(uuid.prefix(8))"
            for id in tripIDs {
                var m = updated[id] ?? RideTripSidecarMetadata()
                guard RideBatterySnapshotResolver.normalizedLabel(m.vehicleSnapshotName) == nil else { continue }
                let label = RideBatterySnapshotResolver.normalizedLabel(m.batterySnapshotLabel)
                if let raw = RideBatterySnapshotResolver.normalizedLabel(m.batteryDeviceUUID) {
                    guard RideBatterySnapshotResolver.normalizedUUID(raw) == uuid,
                          label == nil || label == oldLabel || label == standardLabel || label == product.label,
                          m.batteryCapacityAh == nil || m.batteryCapacityAh == 90,
                          m.batteryNominalVoltageV == nil || m.batteryNominalVoltageV == 48 || m.batteryNominalVoltageV == 54,
                          m.batteryNominalWh == nil || m.batteryNominalWh == 4320 || m.batteryNominalWh == 4860
                    else { continue }
                } else {
                    guard label == nil, m.batteryCapacityAh == nil, m.batteryNominalVoltageV == nil,
                          m.batteryNominalWh == nil else { continue }
                }
                m.batteryDeviceUUID = uuid
                m.batterySnapshotLabel = snapshot.label
                m.batteryCapacityAh = snapshot.capacityAh
                m.batteryNominalVoltageV = snapshot.nominalVoltageV
                m.batteryNominalWh = snapshot.nominalWh
                guard updated[id] != m else { continue }
                updated[id] = m
                changed += 1
            }
            guard changed > 0 else { return 0 }
            let data = try JSONEncoder().encode(updated)
            let backupKey = storageKey + ".beforeBatteryCorrection." + uuid
            if userDefaults.data(forKey: backupKey) == nil {
                let original = try JSONEncoder().encode(cache)
                userDefaults.set(original, forKey: backupKey)
                guard userDefaults.data(forKey: backupKey) == original else {
                    throw RideTripSidecarStoreError.encodingFailed("原档案备份失败，未修改历史行程")
                }
            }
            userDefaults.set(data, forKey: storageKey)
            guard userDefaults.data(forKey: storageKey) == data else {
                throw RideTripSidecarStoreError.encodingFailed("历史行程保存失败")
            }
            cache = updated
            return changed
        }
    }

    /// Replaces or removes the sidecar metadata for `tripId` (used by transactional trip merge/split & undo).
    public func replaceMetadata(_ metadata: RideTripSidecarMetadata?, for tripId: String) {
        try? replaceMetadataThrowing(metadata, for: tripId)
    }

    /// Throwing variant for transactional backup restore & rollback (never swallows storage corruption or encode failure).
    public func replaceMetadataThrowing(_ metadata: RideTripSidecarMetadata?, for tripId: String) throws {
        try lock.withLock {
            if case .corrupted(let detail) = _storageState {
                throw RideTripSidecarStoreError.corruptedStorage(detail)
            }
            var updated = cache
            if let metadata {
                updated[tripId] = metadata
            } else {
                updated.removeValue(forKey: tripId)
            }
            let encoded: Data
            do {
                encoded = try JSONEncoder().encode(updated)
            } catch {
                throw RideTripSidecarStoreError.encodingFailed(error.localizedDescription)
            }
            userDefaults.set(encoded, forKey: storageKey)
            cache = updated
        }
    }

    /// Deterministic throwing SHA-256 digest of a `RideTripSidecarMetadata` value (never silently degrades to empty bytes).
    public static func persistenceDigestHexThrowing(_ metadata: RideTripSidecarMetadata) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        do {
            let data = try encoder.encode(metadata)
            return TripRecorderStore.sha256Hex(data)
        } catch {
            throw RideTripSidecarStoreError.encodingFailed(error.localizedDescription)
        }
    }

    public static func persistenceDigestHex(_ metadata: RideTripSidecarMetadata) -> String {
        (try? persistenceDigestHexThrowing(metadata)) ?? ""
    }

    /// Atomic forward CAS write under `lock`: writes `metadata` ONLY if the current stored state
    /// still matches `expectedPreviousDigest` (`nil` = must still be absent; `some(h)` = must still exist with digest `h`).
    /// Protects user edits/creations occurring between pre-mutation snapshot and forward write.
    public func saveMetadataForwardIfMatchingPreviousDigestThrowing(
        _ metadata: RideTripSidecarMetadata,
        for tripId: String,
        expectedPreviousDigest: String?
    ) throws {
        try lock.withLock {
            if case .corrupted(let detail) = _storageState {
                throw RideTripSidecarStoreError.corruptedStorage(detail)
            }
            let current = cache[tripId]
            if let expectedPrev = expectedPreviousDigest {
                guard let current else {
                    throw RideTripSidecarStoreError.concurrentModification(tripId: tripId)
                }
                let actualDigest = try Self.persistenceDigestHexThrowing(current)
                guard actualDigest == expectedPrev else {
                    throw RideTripSidecarStoreError.concurrentModification(tripId: tripId)
                }
            } else {
                guard current == nil else {
                    throw RideTripSidecarStoreError.concurrentModification(tripId: tripId)
                }
            }
            var updated = cache
            updated[tripId] = metadata
            let encoded: Data
            do {
                encoded = try JSONEncoder().encode(updated)
            } catch {
                throw RideTripSidecarStoreError.encodingFailed(error.localizedDescription)
            }
            userDefaults.set(encoded, forKey: storageKey)
            cache = updated
        }
    }

    /// Atomic conditional replace/delete for transactional rollback:
    /// applies `replacement` ONLY when the current on-disk/in-memory entry matches `expectedCurrentDigest`
    /// (or is already equal to `replacement`, making retries idempotent).
    /// Returns `true` if applied or already at target state; `false` if modified externally (preserved untouched).
    @discardableResult
    public func replaceMetadataIfMatchingDigestThrowing(
        _ replacement: RideTripSidecarMetadata?,
        for tripId: String,
        expectedCurrentDigest: String
    ) throws -> Bool {
        try lock.withLock {
            if case .corrupted(let detail) = _storageState {
                throw RideTripSidecarStoreError.corruptedStorage(detail)
            }
            let current = cache[tripId]
            if let replacement {
                let replacementDigest = try Self.persistenceDigestHexThrowing(replacement)
                guard let current else {
                    // Externally deleted — do not resurrect.
                    return false
                }
                let currentDigest = try Self.persistenceDigestHexThrowing(current)
                if currentDigest == replacementDigest {
                    return true
                }
                guard currentDigest == expectedCurrentDigest else {
                    return false
                }
            } else {
                guard let current else {
                    // Already absent (idempotent).
                    return true
                }
                let currentDigest = try Self.persistenceDigestHexThrowing(current)
                guard currentDigest == expectedCurrentDigest else {
                    return false
                }
            }
            var updated = cache
            if let replacement {
                updated[tripId] = replacement
            } else {
                updated.removeValue(forKey: tripId)
            }
            let encoded: Data
            do {
                encoded = try JSONEncoder().encode(updated)
            } catch {
                throw RideTripSidecarStoreError.encodingFailed(error.localizedDescription)
            }
            userDefaults.set(encoded, forKey: storageKey)
            cache = updated
            return true
        }
    }

    /// Binds a confirmed historical battery snapshot to `tripId` ONLY if the trip has no existing battery snapshot.
    /// Guarantees historical trips are immutable once bound and never overwritten by later battery changes.
    @discardableResult
    public func bindConfirmedBatterySnapshotIfAbsent(
        forTripId tripId: String,
        deviceUUID: String?,
        profile: CustomBatteryPackProfile?,
        customLabel: String? = nil
    ) -> Bool {
        guard let snapshot = RideBatterySnapshotResolver.makeConfirmedSnapshot(
            deviceUUID: deviceUUID,
            profile: profile,
            customLabel: customLabel
        ) else {
            return false
        }
        return bindSnapshotIfAbsent(forTripId: tripId, snapshot: snapshot)
    }

    /// Binds a pre-validated immutable `RideTripBatteryCapacitySnapshot` ONLY if `tripId` has no existing battery snapshot.
    @discardableResult
    public func bindSnapshotIfAbsent(
        forTripId tripId: String,
        snapshot: RideTripBatteryCapacitySnapshot
    ) -> Bool {
        guard snapshot.nominalWh.isFinite, snapshot.nominalWh > 100.0 else { return false }
        return lock.withLock {
            var current = cache[tripId] ?? RideTripSidecarMetadata()
            // Do not overwrite an already bound historical battery snapshot.
            let alreadyHasBattery = (RideBatterySnapshotResolver.normalizedUUID(current.batteryDeviceUUID) != nil)
                || (RideBatterySnapshotResolver.normalizedLabel(current.batterySnapshotLabel) != nil)
                || (current.batteryNominalWh != nil && (current.batteryNominalWh ?? 0) > 100.0)
            guard !alreadyHasBattery else { return false }

            current.batteryDeviceUUID = snapshot.deviceUUID
            current.batterySnapshotLabel = snapshot.label
            current.batteryCapacityAh = snapshot.capacityAh
            current.batteryNominalVoltageV = snapshot.nominalVoltageV
            current.batteryNominalWh = snapshot.nominalWh
            cache[tripId] = current
            if let encoded = try? JSONEncoder().encode(cache) {
                userDefaults.set(encoded, forKey: storageKey)
            }
            return true
        }
    }
}

/// V3-03a + V3-03b: Session-scoped immutable historical battery snapshot coordinator.
///
/// Guarantees:
/// - Captures confirmed battery snapshot strictly from `.onlineBMS` during the ride, keyed by `sessionId`.
/// - Rejects `.onlineVehicleBLE`, `.offlinePreferredBMS`, and `.globalDefault` (vehicle BLE never impersonates BMS).
/// - Detects mid-ride BMS switches (`observedBMSUUIDs.count > 1`) and invalidates automatic binding for that session.
/// - Freezes the session snapshot synchronously at archive/detach time so subsequent battery switches, async delays,
///   save failures + retries, interleaved sessions, or draft recoveries NEVER cross-bind another battery.
/// - After process restart with no captured snapshot, returns `false` (leaves trip unbound; never guesses from live config).
/// - Strictly idempotent across repeated archive callbacks.
public final class RideSessionBatterySnapshotCoordinator: @unchecked Sendable {
    private struct SessionState {
        var observedBMSUUIDs: Set<String> = []
        var capturedSnapshot: RideTripBatteryCapacitySnapshot? = nil
        var isConflicted: Bool = false
        var isFrozen: Bool = false
        /// Current online BMS UUID eligible for mid-ride confirmed-profile backfill.
        /// Strictly separated from `observedBMSUUIDs`, `capturedSnapshot`, and `isConflicted`.
        var backfillEligibleBMSUUID: String? = nil
        /// Whether an explicit revocation (disconnect or missing/invalid UUID) is currently active.
        var isEligibilityRevoked: Bool = false
        /// Latest active explicit revocation watermarks, strictly separated by clock/generation source.
        /// Every active constraint must be strictly exceeded (`>`) on its matching source
        /// before an online event can clear `isEligibilityRevoked`.
        var activeRevocationMonotonicUptime: TimeInterval? = nil
        var activeWallOnlyRevocationTimestamp: TimeInterval? = nil
        /// Capture-time connection generation recorded on the active revocation (never minted at delivery).
        var activeRevocationConnectionGeneration: UInt64? = nil
        /// True when a monotonic-less (wall-only) revocation occurred in a session with monotonic clock
        /// history. Because system wall clock is non-monotonic (NTP/manual rollback), wall-clock comparison
        /// alone cannot prove an online notification was captured after such a revocation; recovery requires
        /// either an authoritative real-time scheduler observation (`isAuthoritativeLiveSample == true`) or
        /// a capture-time `connectionGeneration` strictly greater than `activeRevocationConnectionGeneration`.
        var requiresAuthoritativeOrGenerationProof: Bool = false
        /// True when any active monotonic-less revocation lacked a capture-time `connectionGeneration`.
        /// Earlier revocations' `activeRevocationConnectionGeneration` is retained to reject stale frames,
        /// but cannot serve as recovery proof past a generationless revocation; recovery must wait for
        /// an authoritative live scheduler observation (`isAuthoritativeLiveSample == true`) in monotonic
        /// sessions (or strictly newer wall time in pure wall-only sessions).
        var hasUnprovenGenerationlessRevocation: Bool = false
        /// Latest accepted online eligibility event watermarks, strictly separated by source.
        var lastEligibilityEventUptime: TimeInterval? = nil
        var lastEligibilityWallTimestamp: TimeInterval? = nil
        var lastEligibilityConnectionGeneration: UInt64? = nil
    }

    private let lock = NSLock()
    private var sessions: [String: SessionState] = [:]
    private var sessionOrder: [String] = []
    private var consumedSessionIds: Set<String> = []
    private var consumedOrder: [String] = []
    private let maxTrackedSessions: Int

    public init(maxTrackedSessions: Int = 64) {
        self.maxTrackedSessions = max(8, maxTrackedSessions)
    }

    /// Records a live target observed during an active ride session.
    /// Only `.onlineBMS` with a valid stable UUID is accepted; non-BMS targets are silently ignored.
    /// Accepts a pre-resolved immutable `confirmedProfile` value so no external callback runs inside `lock`.
    /// When `allowSnapshotCapture == false` (e.g., adopting a pre-session fresh BMS cache on session start),
    /// the UUID is recorded strictly for multi-battery conflict detection without capturing a snapshot or
    /// granting backfill eligibility.
    public func recordObservedTarget(
        sessionId: String,
        target: CustomBatteryProfileTarget,
        confirmedProfile: CustomBatteryPackProfile? = nil,
        customLabel: String? = nil,
        eventUptime: TimeInterval? = nil,
        wallTimestamp: TimeInterval? = nil,
        connectionGeneration: UInt64? = nil,
        isAuthoritativeLiveSample: Bool = false,
        allowSnapshotCapture: Bool = true
    ) {
        guard !sessionId.isEmpty else { return }
        guard case .onlineBMS(let rawUUID) = target,
              let normUUID = RideBatterySnapshotResolver.normalizedUUID(rawUUID) else {
            return
        }
        lock.withLock {
            guard !consumedSessionIds.contains(sessionId) else { return }
            var state = sessions[sessionId] ?? SessionState()
            guard !state.isFrozen else { return }

            state.observedBMSUUIDs.insert(normUUID)
            if state.observedBMSUUIDs.count > 1 {
                // Mid-ride BMS switch detected: mark session conflicted so it never misattributes to one battery.
                state.isConflicted = true
                state.capturedSnapshot = nil
                state.backfillEligibleBMSUUID = nil
                upsertSessionLocked(sessionId: sessionId, state: state)
                return
            }

            let hasInvalidTimestamp = (eventUptime.map { !$0.isFinite } ?? false)
                || (wallTimestamp.map { !$0.isFinite } ?? false)
            let validMono: TimeInterval? = hasInvalidTimestamp ? nil : eventUptime
            let validWall: TimeInterval? = hasInvalidTimestamp ? nil : wallTimestamp

            let canApplyOnlineEligibility: Bool = {
                guard allowSnapshotCapture, !hasInvalidTimestamp else { return false }
                if state.isEligibilityRevoked {
                    let hasGenerationProof: Bool = {
                        guard !state.hasUnprovenGenerationlessRevocation,
                              let revGen = state.activeRevocationConnectionGeneration,
                              let evGen = connectionGeneration,
                              evGen > revGen else {
                            return false
                        }
                        if let lastGen = state.lastEligibilityConnectionGeneration {
                            guard evGen > lastGen else { return false }
                        }
                        return true
                    }()

                    // 1. If the active revocation carries a capture-time connection generation,
                    //    require strictly newer generation (or authoritative live scheduler sample when
                    //    the scheduler does not attach a generation counter).
                    if let revGen = state.activeRevocationConnectionGeneration {
                        if let evGen = connectionGeneration {
                            guard evGen > revGen else { return false }
                        } else {
                            guard isAuthoritativeLiveSample else { return false }
                        }
                    }

                    // 2. If the active revocation carries a monotonic timestamp, require strictly newer monotonic time.
                    if let revMono = state.activeRevocationMonotonicUptime {
                        guard let evMono = validMono, evMono > revMono else { return false }
                    }

                    // 3. If a wall-only revocation occurred in a monotonic-clock session, wall-clock comparison
                    //    alone cannot prove ordering across arbitrary system clock rollbacks; require either
                    //    authoritative live scheduler confirmation or strictly newer capture-time connectionGeneration.
                    if state.requiresAuthoritativeOrGenerationProof {
                        guard isAuthoritativeLiveSample || hasGenerationProof else { return false }
                    }

                    // 4. For pure wall-only sessions (or non-authoritative events without generation proof),
                    //    require strictly newer wall timestamp than the active wall-only revocation.
                    if let revWall = state.activeWallOnlyRevocationTimestamp,
                       !isAuthoritativeLiveSample && !hasGenerationProof {
                        guard let evWall = validWall, evWall > revWall else { return false }
                    }

                    // 5. Require strictly newer than the latest accepted eligibility watermark
                    //    (rejecting older or replayed pre-disconnect samples). When there is no active
                    //    monotonic revocation (Step 2 already enforces `evMono > revMono` when present),
                    //    a pure capture-time `hasGenerationProof` (with `validMono == nil`) is allowed
                    //    to recover past historical online `lastEligibilityEventUptime`, whereas any
                    //    supplied `validMono` must still strictly exceed `lastMono`.
                    if let lastMono = state.lastEligibilityEventUptime {
                        if let evMono = validMono {
                            guard evMono > lastMono else { return false }
                        } else {
                            guard hasGenerationProof else { return false }
                        }
                    } else if let lastWall = state.lastEligibilityWallTimestamp,
                              !isAuthoritativeLiveSample && !hasGenerationProof {
                        guard let evWall = validWall, evWall > lastWall else { return false }
                    }

                    return validMono != nil || validWall != nil || hasGenerationProof
                }

                if let evGen = connectionGeneration, let lastGen = state.lastEligibilityConnectionGeneration {
                    guard evGen >= lastGen else { return false }
                }
                if let evMono = validMono, let lastMono = state.lastEligibilityEventUptime {
                    return evMono >= lastMono
                }
                if validMono == nil, let evWall = validWall, let lastWall = state.lastEligibilityWallTimestamp {
                    return evWall >= lastWall
                }
                return true
            }()

            if canApplyOnlineEligibility {
                state.isEligibilityRevoked = false
                state.activeRevocationMonotonicUptime = nil
                state.activeWallOnlyRevocationTimestamp = nil
                state.activeRevocationConnectionGeneration = nil
                state.requiresAuthoritativeOrGenerationProof = false
                state.hasUnprovenGenerationlessRevocation = false
                if state.capturedSnapshot == nil {
                    if let snap = RideBatterySnapshotResolver.makeConfirmedHistoricalSnapshot(
                        from: .onlineBMS(normUUID),
                        profile: confirmedProfile,
                        customLabel: customLabel
                    ) {
                        state.capturedSnapshot = snap
                    }
                }
                if let evMono = validMono {
                    state.lastEligibilityEventUptime = max(state.lastEligibilityEventUptime ?? evMono, evMono)
                }
                if let evWall = validWall {
                    state.lastEligibilityWallTimestamp = max(state.lastEligibilityWallTimestamp ?? evWall, evWall)
                }
                if let evGen = connectionGeneration {
                    state.lastEligibilityConnectionGeneration = max(state.lastEligibilityConnectionGeneration ?? evGen, evGen)
                }
                state.backfillEligibleBMSUUID = normUUID
            }

            upsertSessionLocked(sessionId: sessionId, state: state)
        }
    }

    /// Revokes current mid-ride backfill eligibility (e.g. live sampling saw BMS disconnect or missing/invalid UUID)
    /// WITHOUT clearing historical `observedBMSUUIDs`, `isConflicted`, `capturedSnapshot`, or `isFrozen`.
    /// Creates an empty session state when the revocation is the first BMS fact in `sessionId` so subsequent
    /// delayed older online notifications cannot bypass the disconnect watermark.
    public func revokeBackfillEligibility(
        sessionId: String,
        eventUptime: TimeInterval? = nil,
        wallTimestamp: TimeInterval? = nil,
        isWallTimestampExplicitCapture: Bool = true,
        connectionGeneration: UInt64? = nil
    ) {
        guard !sessionId.isEmpty else { return }
        lock.withLock {
            guard !consumedSessionIds.contains(sessionId) else { return }
            var state = sessions[sessionId] ?? SessionState()
            guard !state.isFrozen else { return }

            let validMono: TimeInterval? = (eventUptime?.isFinite == true) ? eventUptime : nil
            let validWall: TimeInterval? = (wallTimestamp?.isFinite == true) ? wallTimestamp : nil

            // Reject revocations that are strictly behind already accepted generation or monotonic
            // watermarks (prevents stale dual-clock/older-generation disconnects from polluting
            // watermarks or weakening a newer revocation).
            // Within the same session, wall-only revocations (`validMono == nil`) are never
            // rejected by `evWall < lastEligibilityWallTimestamp` because system wall clock is
            // non-monotonic (NTP/manual rollback); prior-session isolation is enforced upstream
            // before calling the coordinator.
            _ = isWallTimestampExplicitCapture
            if let evGen = connectionGeneration {
                if let lastGen = state.lastEligibilityConnectionGeneration, evGen < lastGen {
                    return
                }
                if let revGen = state.activeRevocationConnectionGeneration, evGen < revGen {
                    return
                }
            }
            if let evMono = validMono {
                if let lastMono = state.lastEligibilityEventUptime, evMono < lastMono {
                    return
                }
                if let revMono = state.activeRevocationMonotonicUptime, evMono < revMono {
                    return
                }
            }

            state.isEligibilityRevoked = true
            state.backfillEligibleBMSUUID = nil
            if let evGen = connectionGeneration {
                state.activeRevocationConnectionGeneration = max(state.activeRevocationConnectionGeneration ?? evGen, evGen)
                state.lastEligibilityConnectionGeneration = max(state.lastEligibilityConnectionGeneration ?? evGen, evGen)
            }
            if let evMono = validMono {
                state.activeRevocationMonotonicUptime = max(state.activeRevocationMonotonicUptime ?? evMono, evMono)
                state.lastEligibilityEventUptime = max(state.lastEligibilityEventUptime ?? evMono, evMono)
            } else {
                if connectionGeneration == nil {
                    state.hasUnprovenGenerationlessRevocation = true
                }
                if let evWall = validWall {
                    state.activeWallOnlyRevocationTimestamp = max(state.activeWallOnlyRevocationTimestamp ?? evWall, evWall)
                }
                if state.lastEligibilityEventUptime != nil || state.activeRevocationMonotonicUptime != nil {
                    state.requiresAuthoritativeOrGenerationProof = true
                }
            }
            upsertSessionLocked(sessionId: sessionId, state: state)
        }
    }

    /// Backfills a newly user-confirmed battery profile for an active unfrozen session ONLY if
    /// `deviceUUID` was already credibly observed as the sole online BMS in this session AND
    /// still holds live backfill eligibility.
    /// Never guesses from unverified live state and never clears existing multi-BMS conflict evidence.
    public func updateConfirmedProfileIfObserved(
        sessionId: String,
        deviceUUID: String,
        profile: CustomBatteryPackProfile,
        customLabel: String? = nil
    ) {
        guard !sessionId.isEmpty,
              let normUUID = RideBatterySnapshotResolver.normalizedUUID(deviceUUID) else {
            return
        }
        lock.withLock {
            guard !consumedSessionIds.contains(sessionId),
                  var state = sessions[sessionId],
                  !state.isFrozen,
                  !state.isConflicted,
                  state.observedBMSUUIDs == [normUUID],
                  state.backfillEligibleBMSUUID == normUUID,
                  state.capturedSnapshot == nil else {
                return
            }
            if let snap = RideBatterySnapshotResolver.makeConfirmedHistoricalSnapshot(
                from: .onlineBMS(normUUID),
                profile: profile,
                customLabel: customLabel
            ) {
                state.capturedSnapshot = snap
                sessions[sessionId] = state
            }
        }
    }

    /// Freezes the session's historical battery snapshot synchronously at archive/detach time.
    /// Once frozen, later battery switches or live target changes cannot mutate this session's snapshot.
    /// Accepts a pre-resolved immutable `confirmedProfile` value so no external callback runs inside `lock`.
    public func freezeSession(
        sessionId: String,
        liveTarget: CustomBatteryProfileTarget? = nil,
        confirmedProfile: CustomBatteryPackProfile? = nil,
        customLabel: String? = nil
    ) {
        guard !sessionId.isEmpty else { return }
        lock.withLock {
            guard !consumedSessionIds.contains(sessionId) else { return }
            var state = sessions[sessionId] ?? SessionState()
            guard !state.isFrozen else { return }

            if let liveTarget,
               case .onlineBMS(let rawUUID) = liveTarget,
               let normUUID = RideBatterySnapshotResolver.normalizedUUID(rawUUID) {
                state.observedBMSUUIDs.insert(normUUID)
                if state.observedBMSUUIDs.count > 1 {
                    state.isConflicted = true
                    state.capturedSnapshot = nil
                } else if !state.isConflicted, state.capturedSnapshot == nil {
                    state.capturedSnapshot = RideBatterySnapshotResolver.makeConfirmedHistoricalSnapshot(
                        from: .onlineBMS(normUUID),
                        profile: confirmedProfile,
                        customLabel: customLabel
                    )
                }
            }

            state.backfillEligibleBMSUUID = nil
            state.isFrozen = true
            upsertSessionLocked(sessionId: sessionId, state: state)
        }
    }

    /// Consumes ONLY `sessionId`'s own frozen snapshot on save success and binds it into `sidecarStore`.
    /// Unfrozen sessions return `false` without removing pending state.
    /// Never reads live/current battery config. Strictly idempotent per `sessionId`.
    /// Sidecar persistence runs strictly outside `lock`.
    @discardableResult
    public func consumeAndBindIfEligible(
        sessionId: String,
        into sidecarStore: RideTripSidecarStore
    ) -> Bool {
        guard !sessionId.isEmpty else { return false }
        let snapshotToBind: RideTripBatteryCapacitySnapshot? = lock.withLock {
            guard !consumedSessionIds.contains(sessionId) else { return nil }
            guard let state = sessions[sessionId], state.isFrozen else {
                // Missing (e.g., process restart, no-BMS ride, unknown draft) or not yet frozen -> do not consume.
                return nil
            }
            sessions.removeValue(forKey: sessionId)
            sessionOrder.removeAll { $0 == sessionId }
            markConsumedLocked(sessionId)
            guard !state.isConflicted else { return nil }
            return state.capturedSnapshot
        }
        guard let snap = snapshotToBind else { return false }
        return sidecarStore.bindSnapshotIfAbsent(forTripId: sessionId, snapshot: snap)
    }

    /// Drops any pending snapshot for an explicitly discarded draft/session (including frozen drafts).
    public func discardSession(sessionId: String) {
        guard !sessionId.isEmpty else { return }
        lock.withLock {
            sessions.removeValue(forKey: sessionId)
            sessionOrder.removeAll { $0 == sessionId }
        }
    }

    /// Drops pending state for an active unfrozen session (e.g., manual reset or short-trip discard)
    /// without disturbing already-frozen snapshots awaiting async archive or retry.
    public func discardUnfrozenSession(sessionId: String) {
        guard !sessionId.isEmpty else { return }
        lock.withLock {
            guard let state = sessions[sessionId], !state.isFrozen else { return }
            sessions.removeValue(forKey: sessionId)
            sessionOrder.removeAll { $0 == sessionId }
        }
    }

    /// Read-only inspection helper for tests and diagnostics.
    public func pendingSnapshot(forSessionId sessionId: String) -> RideTripBatteryCapacitySnapshot? {
        lock.withLock {
            guard let state = sessions[sessionId], !state.isConflicted else { return nil }
            return state.capturedSnapshot
        }
    }

    private func upsertSessionLocked(sessionId: String, state: SessionState) {
        if sessions[sessionId] == nil {
            sessionOrder.append(sessionId)
            if sessionOrder.count > maxTrackedSessions {
                if let unfrozenIdx = sessionOrder.firstIndex(where: { sessions[$0]?.isFrozen == false }) {
                    let evicted = sessionOrder.remove(at: unfrozenIdx)
                    sessions.removeValue(forKey: evicted)
                } else {
                    let evicted = sessionOrder.removeFirst()
                    sessions.removeValue(forKey: evicted)
                }
            }
        }
        sessions[sessionId] = state
    }

    private func markConsumedLocked(_ sessionId: String) {
        if consumedSessionIds.insert(sessionId).inserted {
            consumedOrder.append(sessionId)
            if consumedOrder.count > maxTrackedSessions * 2 {
                let evicted = consumedOrder.removeFirst()
                consumedSessionIds.remove(evicted)
            }
        }
    }
}

/// Pure helper for V3-02 share poster privacy masking (never falls back to unmasked route when masked).
public enum RideSharePrivacyHelper {
    /// Returns disconnected visible polyline segments outside start/end privacy circles (REPORT-07).
    /// - Splits cleanly whenever the track enters/exits a privacy circle OR when a direct segment between two
    ///   outside points crosses through the start/end privacy circle (segment-circle distance < radius).
    /// - Never bridges across hidden privacy regions and never falls back to raw unmasked short routes.
    public static func maskedSegments(
        from points: [TripTrackPoint],
        maskStartEndRegion: Bool,
        maskRadiusMeters: Double = 300.0
    ) -> [[(Double, Double)]] {
        // Split across mid-track (0,0) coordinate-less telemetry gaps first so we never bridge across GPS dropouts.
        let validSegments = TripGeoMath.splitIntoValidCoordinateSegments(points)
        guard let first = validSegments.first?.first, let last = validSegments.last?.last else { return [] }
        let totalValidCount = validSegments.reduce(0) { $0 + $1.count }
        guard totalValidCount >= 2 else { return [] }
        guard maskStartEndRegion, maskRadiusMeters > 0 else {
            return validSegments.compactMap { seg in
                guard seg.count >= 2 else { return nil }
                return seg.map { ($0.latitude, $0.longitude) }
            }
        }

        // Anchor privacy circles to the first and last valid GPS coordinates (immune to leading/trailing (0,0) points).
        let startCenter = (first.latitude, first.longitude)
        let endCenter = (last.latitude, last.longitude)

        func isInsidePrivacyCircle(_ pt: (Double, Double)) -> Bool {
            let threshold = maskRadiusMeters + boundarySafetyEpsilonMeters
            let dStart = TripGeoMath.haversineMeters(lat1: pt.0, lon1: pt.1, lat2: startCenter.0, lon2: startCenter.1)
            if dStart <= threshold { return true }
            let dEnd = TripGeoMath.haversineMeters(lat1: pt.0, lon1: pt.1, lat2: endCenter.0, lon2: endCenter.1)
            return dEnd <= threshold
        }

        func segmentCrossesCircle(a: (Double, Double), b: (Double, Double), center: (Double, Double)) -> Bool {
            segmentViolatesPrivacyCircle(segStart: a, segEnd: b, center: center, maskRadiusMeters: maskRadiusMeters)
        }

        var segments: [[(Double, Double)]] = []
        var currentSegment: [(Double, Double)] = []

        func flushCurrent() {
            if currentSegment.count >= 2 {
                segments.append(currentSegment)
            }
            currentSegment.removeAll(keepingCapacity: true)
        }

        for validSeg in validSegments {
            for rawPt in validSeg {
                let coord = (rawPt.latitude, rawPt.longitude)
                if isInsidePrivacyCircle(coord) {
                    flushCurrent()
                    continue
                }
                if let prev = currentSegment.last {
                    if segmentCrossesCircle(a: prev, b: coord, center: startCenter)
                        || segmentCrossesCircle(a: prev, b: coord, center: endCenter) {
                        // Direct segment between two outside points cuts across the privacy circle -> break segment!
                        flushCurrent()
                    }
                }
                currentSegment.append(coord)
            }
            // Break across every (0,0) GPS dropout segment boundary.
            flushCurrent()
        }
        return segments
    }

    /// Shortest spherical great-circle distance in meters from `point` to the geodesic arc `segStart -> segEnd`
    /// using 3D unit-sphere vectors (REPORT-09).
    /// Accurate at all valid latitudes (including high latitudes near ±90°) and across the ±180° antimeridian,
    /// with zero clamped `cos(lat)` distortion.
    public static func pointToSegmentDistanceMeters(
        point: (Double, Double),
        segStart: (Double, Double),
        segEnd: (Double, Double)
    ) -> Double {
        let earthRadiusMeters = 6_371_000.0

        @inline(__always)
        func toUnitVector(_ coord: (Double, Double)) -> (Double, Double, Double) {
            let lat = coord.0 * .pi / 180.0
            let lon = coord.1 * .pi / 180.0
            let cosLat = cos(lat)
            return (cosLat * cos(lon), cosLat * sin(lon), sin(lat))
        }

        @inline(__always)
        func dot(_ u: (Double, Double, Double), _ v: (Double, Double, Double)) -> Double {
            u.0 * v.0 + u.1 * v.1 + u.2 * v.2
        }

        @inline(__always)
        func cross(_ u: (Double, Double, Double), _ v: (Double, Double, Double)) -> (Double, Double, Double) {
            (
                u.1 * v.2 - u.2 * v.1,
                u.2 * v.0 - u.0 * v.2,
                u.0 * v.1 - u.1 * v.0
            )
        }

        @inline(__always)
        func norm(_ v: (Double, Double, Double)) -> Double {
            sqrt(v.0 * v.0 + v.1 * v.1 + v.2 * v.2)
        }

        @inline(__always)
        func angularDistance(_ u: (Double, Double, Double), _ v: (Double, Double, Double)) -> Double {
            atan2(norm(cross(u, v)), dot(u, v))
        }

        let p = toUnitVector(point)
        let a = toUnitVector(segStart)
        let b = toUnitVector(segEnd)

        let nRaw = cross(a, b)
        let nLen = norm(nRaw)
        if nLen <= 1e-12 {
            // Degenerate zero-length (or antipodal) segment -> distance to nearest endpoint.
            return earthRadiusMeters * min(angularDistance(p, a), angularDistance(p, b))
        }
        let n = (nRaw.0 / nLen, nRaw.1 / nLen, nRaw.2 / nLen)

        // Project `p` onto the great-circle plane defined by `a` and `b`.
        let pDotN = dot(p, n)
        let projRaw = (p.0 - pDotN * n.0, p.1 - pDotN * n.1, p.2 - pDotN * n.2)
        let projLen = norm(projRaw)
        if projLen > 1e-12 {
            let q = (projRaw.0 / projLen, projRaw.1 / projLen, projRaw.2 / projLen)
            // `q` lies on the minor great-circle arc A -> B iff it is on the inward side of both endpoint normals.
            let inStart = dot(cross(n, a), q) >= -1e-12
            let inEnd = dot(cross(b, n), q) >= -1e-12
            if inStart && inEnd {
                let crossTrackRad = asin(min(1.0, abs(pDotN)))
                return earthRadiusMeters * crossTrackRad
            }
        }

        return earthRadiusMeters * min(angularDistance(p, a), angularDistance(p, b))
    }

    /// Conservative floating-point tolerance (1 micrometer) ensuring exact `300.0m` boundary points/segments
    /// are consistently rejected across both single-trip and periodic privacy checks (REPORT-10).
    public static let boundarySafetyEpsilonMeters: Double = 1e-6

    /// Shortest signed longitude delta in `[-180, 180]` degrees from `lonA` to `lonB`,
    /// preserving the true antimeridian-crossing direction (REPORT-10).
    public static func shortestLongitudeDeltaDegrees(from lonA: Double, to lonB: Double) -> Double {
        var delta = (lonB - lonA).truncatingRemainder(dividingBy: 360.0)
        if delta > 180.0 { delta -= 360.0 }
        if delta < -180.0 { delta += 360.0 }
        return delta
    }

    /// Unwraps longitude coordinates continuously across segments relative to a reference longitude so
    /// 2D vector canvases draw antimeridian-crossing tracks along their true short path rather than
    /// spanning 360° across the globe (REPORT-10).
    public static func unwrapSegmentsForPlanarCanvas(
        _ segments: [[(Double, Double)]]
    ) -> [[(Double, Double)]] {
        guard let refLon = segments.first?.first?.1 else { return segments }
        return segments.map { seg in
            guard let first = seg.first else { return [] }
            var out: [(Double, Double)] = []
            out.reserveCapacity(seg.count)
            var currentLon = refLon + shortestLongitudeDeltaDegrees(from: refLon, to: first.1)
            out.append((first.0, currentLon))
            for i in 1..<seg.count {
                let dLon = shortestLongitudeDeltaDegrees(from: seg[i - 1].1, to: seg[i].1)
                currentLon += dLon
                out.append((seg[i].0, currentLon))
            }
            return out
        }
    }

    /// Shortest spherical distance in meters from `point` to the linearly interpolated `(lat(t), lon(t))`
    /// line actually drawn by 2D vector canvases (`PosterRouteCanvas` / `PeriodicFootprintVectorCanvas`)
    /// using unwrapped shortest longitude delta (REPORT-10).
    /// Closes the high-latitude gap where a great-circle arc curves outside 300m (~310m) while the
    /// constant-latitude / linear-projected canvas `addLine` chord cuts inside 300m (~289m).
    public static func projectedLinearLineMinDistanceMeters(
        point: (Double, Double),
        segStart: (Double, Double),
        segEnd: (Double, Double)
    ) -> Double {
        let dLat = segEnd.0 - segStart.0
        let dLon = shortestLongitudeDeltaDegrees(from: segStart.1, to: segEnd.1)

        @inline(__always)
        func distAt(_ t: Double) -> Double {
            let lat = segStart.0 + t * dLat
            let lon = segStart.1 + t * dLon
            return TripGeoMath.haversineMeters(lat1: point.0, lon1: point.1, lat2: lat, lon2: lon)
        }

        // Golden-section search over unimodal t in [0, 1] (32 iterations -> interval < 2e-7).
        var lo = 0.0
        var hi = 1.0
        let invPhi = 0.6180339887498949
        var x1 = hi - invPhi * (hi - lo)
        var x2 = lo + invPhi * (hi - lo)
        var f1 = distAt(x1)
        var f2 = distAt(x2)
        for _ in 0..<32 {
            if f1 < f2 {
                hi = x2
                x2 = x1
                f2 = f1
                x1 = hi - invPhi * (hi - lo)
                f1 = distAt(x1)
            } else {
                lo = x1
                x1 = x2
                f1 = f2
                x2 = lo + invPhi * (hi - lo)
                f2 = distAt(x2)
            }
        }
        return min(distAt(0.0), min(distAt(1.0), min(f1, f2)))
    }

    /// Unified privacy violation predicate (REPORT-09 / REPORT-10):
    /// Rejects any segment whose geodesic great-circle arc OR final planar-projected canvas line
    /// comes within `<= maskRadiusMeters` (plus conservative floating-point epsilon) of `center`.
    public static func segmentViolatesPrivacyCircle(
        segStart: (Double, Double),
        segEnd: (Double, Double),
        center: (Double, Double),
        maskRadiusMeters: Double
    ) -> Bool {
        let threshold = maskRadiusMeters + boundarySafetyEpsilonMeters
        if pointToSegmentDistanceMeters(point: center, segStart: segStart, segEnd: segEnd) <= threshold {
            return true
        }
        if projectedLinearLineMinDistanceMeters(point: center, segStart: segStart, segEnd: segEnd) <= threshold {
            return true
        }
        return false
    }

    /// Unified WGS-84 masking engine combining optional start/end masking and enabled custom `PrivacyZone` circles.
    /// - Breaks cleanly whenever a point falls inside any circle OR a chord crosses through any circle.
    /// - Never connects across hidden regions and never falls back to unmasked coordinates when entire route is hidden.
    /// - Never exposes zone names or coordinates in the returned result.
    public static func maskedTrackSegments(
        from points: [TripTrackPoint],
        policy: PrivacyMaskingPolicy
    ) -> PrivacyMaskedTrackResult {
        let validSegments = TripGeoMath.splitIntoValidCoordinateSegments(points)
        let totalValidCount = validSegments.reduce(0) { $0 + $1.count }
        guard let first = validSegments.first?.first,
              let last = validSegments.last?.last,
              totalValidCount >= 2 else {
            return PrivacyMaskedTrackResult(
                segments: [],
                hiddenPointCount: 0,
                visiblePointCount: 0,
                isEntireRouteHidden: false,
                triggeredCustomZoneCount: 0,
                startEndMasked: false
            )
        }

        let enabledZones = policy.enabledCustomZones
        let applyStartEnd = policy.maskStartEndRegion && policy.startEndRadiusMeters > 0.0
        guard applyStartEnd || !enabledZones.isEmpty else {
            let kept = validSegments.filter { $0.count >= 2 }
            let visCount = kept.reduce(0) { $0 + $1.count }
            return PrivacyMaskedTrackResult(
                segments: kept,
                hiddenPointCount: max(0, totalValidCount - visCount),
                visiblePointCount: visCount,
                isEntireRouteHidden: false,
                triggeredCustomZoneCount: 0,
                startEndMasked: false
            )
        }

        let startCenter = (first.latitude, first.longitude)
        let endCenter = (last.latitude, last.longitude)
        let startEndRadius = policy.startEndRadiusMeters
        var triggeredZoneIds = Set<String>()
        var didTriggerStartEnd = false

        func pointIsMasked(_ pt: (Double, Double)) -> Bool {
            var masked = false
            if applyStartEnd {
                let thr = startEndRadius + boundarySafetyEpsilonMeters
                if TripGeoMath.haversineMeters(lat1: pt.0, lon1: pt.1, lat2: startCenter.0, lon2: startCenter.1) <= thr
                    || TripGeoMath.haversineMeters(lat1: pt.0, lon1: pt.1, lat2: endCenter.0, lon2: endCenter.1) <= thr {
                    didTriggerStartEnd = true
                    masked = true
                }
            }
            for zone in enabledZones {
                let thr = zone.radiusMeters + boundarySafetyEpsilonMeters
                let d = TripGeoMath.haversineMeters(
                    lat1: pt.0, lon1: pt.1,
                    lat2: zone.centerLatitudeWGS84, lon2: zone.centerLongitudeWGS84
                )
                if d <= thr {
                    triggeredZoneIds.insert(zone.id)
                    masked = true
                }
            }
            return masked
        }

        func chordCrossesAnyCircle(a: (Double, Double), b: (Double, Double)) -> Bool {
            var crossed = false
            if applyStartEnd {
                if segmentViolatesPrivacyCircle(segStart: a, segEnd: b, center: startCenter, maskRadiusMeters: startEndRadius)
                    || segmentViolatesPrivacyCircle(segStart: a, segEnd: b, center: endCenter, maskRadiusMeters: startEndRadius) {
                    didTriggerStartEnd = true
                    crossed = true
                }
            }
            for zone in enabledZones {
                if segmentViolatesPrivacyCircle(
                    segStart: a,
                    segEnd: b,
                    center: (zone.centerLatitudeWGS84, zone.centerLongitudeWGS84),
                    maskRadiusMeters: zone.radiusMeters
                ) {
                    triggeredZoneIds.insert(zone.id)
                    crossed = true
                }
            }
            return crossed
        }

        var resultSegments: [[TripTrackPoint]] = []
        var currentSegment: [TripTrackPoint] = []

        func flushCurrent() {
            if currentSegment.count >= 2 {
                resultSegments.append(currentSegment)
            }
            currentSegment.removeAll(keepingCapacity: true)
        }

        for validSeg in validSegments {
            for pt in validSeg {
                let coord = (pt.latitude, pt.longitude)
                if pointIsMasked(coord) {
                    flushCurrent()
                    continue
                }
                if let prev = currentSegment.last {
                    let prevCoord = (prev.latitude, prev.longitude)
                    if chordCrossesAnyCircle(a: prevCoord, b: coord) {
                        flushCurrent()
                    }
                }
                currentSegment.append(pt)
            }
            flushCurrent()
        }

        let visibleCount = resultSegments.reduce(0) { $0 + $1.count }
        let hiddenCount = max(0, totalValidCount - visibleCount)
        return PrivacyMaskedTrackResult(
            segments: resultSegments,
            hiddenPointCount: hiddenCount,
            visiblePointCount: visibleCount,
            isEntireRouteHidden: resultSegments.isEmpty && totalValidCount >= 2,
            triggeredCustomZoneCount: triggeredZoneIds.count,
            startEndMasked: applyStartEnd && didTriggerStartEnd
        )
    }

    /// Returns `true` if the given WGS-84 coordinate falls inside any active custom privacy zone
    /// or (when `policy.maskStartEndRegion == true` and `referencePoints` has valid GPS coordinates)
    /// inside the start/end privacy circles of `referencePoints`.
    public static func isCoordinateMasked(
        latitude: Double,
        longitude: Double,
        referencePoints: [TripTrackPoint] = [],
        policy: PrivacyMaskingPolicy
    ) -> Bool {
        guard TripGeoMath.isValidCoordinate(latitude: latitude, longitude: longitude) else { return false }
        if policy.maskStartEndRegion && policy.startEndRadiusMeters > 0.0 {
            let validSegs = TripGeoMath.splitIntoValidCoordinateSegments(referencePoints)
            if let first = validSegs.first?.first, let last = validSegs.last?.last {
                let thr = policy.startEndRadiusMeters + boundarySafetyEpsilonMeters
                if TripGeoMath.haversineMeters(lat1: latitude, lon1: longitude, lat2: first.latitude, lon2: first.longitude) <= thr
                    || TripGeoMath.haversineMeters(lat1: latitude, lon1: longitude, lat2: last.latitude, lon2: last.longitude) <= thr {
                    return true
                }
            }
        }
        for zone in policy.enabledCustomZones {
            let thr = zone.radiusMeters + boundarySafetyEpsilonMeters
            let d = TripGeoMath.haversineMeters(
                lat1: latitude, lon1: longitude,
                lat2: zone.centerLatitudeWGS84, lon2: zone.centerLongitudeWGS84
            )
            if d <= thr {
                return true
            }
        }
        return false
    }

    /// Filters manual markers so markers inside any active privacy circle (or outside visible bounds when GPS-less and masked) are omitted.
    public static func filterVisibleManualMarkers(
        _ markers: [TripManualMarker],
        referencePoints: [TripTrackPoint],
        policy: PrivacyMaskingPolicy
    ) -> [TripManualMarker] {
        guard policy.isMaskingActive else { return markers }
        let trackResult = maskedTrackSegments(from: referencePoints, policy: policy)
        if trackResult.isEntireRouteHidden {
            return []
        }
        return markers.filter { marker in
            if let lat = marker.latitude, let lon = marker.longitude,
               TripGeoMath.isValidCoordinate(latitude: lat, longitude: lon) {
                return !isCoordinateMasked(latitude: lat, longitude: lon, referencePoints: referencePoints, policy: policy)
            }
            if let visStart = trackResult.visibleStartTimestamp, let visEnd = trackResult.visibleEndTimestamp {
                return marker.createdAt >= visStart && marker.createdAt <= visEnd
            }
            return false
        }
    }

    /// Generic event filter for synchronizing ride events / POIs with `PrivacyMaskingPolicy`.
    public static func filterVisibleEvents<T>(
        _ events: [T],
        coordinate: (T) -> (Double, Double)?,
        timestamp: (T) -> TimeInterval? = { _ in nil },
        referencePoints: [TripTrackPoint],
        policy: PrivacyMaskingPolicy
    ) -> [T] {
        guard policy.isMaskingActive else { return events }
        let trackResult = maskedTrackSegments(from: referencePoints, policy: policy)
        if trackResult.isEntireRouteHidden {
            return []
        }
        return events.filter { item in
            if let coord = coordinate(item),
               TripGeoMath.isValidCoordinate(latitude: coord.0, longitude: coord.1) {
                return !isCoordinateMasked(latitude: coord.0, longitude: coord.1, referencePoints: referencePoints, policy: policy)
            }
            if let ts = timestamp(item),
               let visStart = trackResult.visibleStartTimestamp,
               let visEnd = trackResult.visibleEndTimestamp {
                return ts >= visStart && ts <= visEnd
            }
            return true
        }
    }

    /// Returns `true` if a persisted `ParkingLocationRecord` falls inside any active privacy zone (or masked start/end circle).
    public static func isParkingLocationMasked(
        _ record: ParkingLocationRecord,
        referencePoints: [TripTrackPoint] = [],
        policy: PrivacyMaskingPolicy
    ) -> Bool {
        isCoordinateMasked(
            latitude: record.latitudeWGS84,
            longitude: record.longitudeWGS84,
            referencePoints: referencePoints,
            policy: policy
        )
    }

    /// Map snapshot bounding region computed from unwrapped longitudes (REPORT-11).
    public struct ShareMapSnapshotRegion: Sendable, Equatable {
        public let centerLatitude: Double
        public let centerLongitude: Double
        public let latitudeDelta: Double
        public let longitudeDelta: Double

        public init(
            centerLatitude: Double,
            centerLongitude: Double,
            latitudeDelta: Double,
            longitudeDelta: Double
        ) {
            self.centerLatitude = centerLatitude
            self.centerLongitude = centerLongitude
            self.latitudeDelta = latitudeDelta
            self.longitudeDelta = longitudeDelta
        }
    }

    /// Projected 2D privacy circle on a rendered map snapshot canvas (REPORT-11).
    public struct ProjectedPrivacyCircle: Sendable, Equatable {
        public let centerX: Double
        public let centerY: Double
        public let radiusPoints: Double

        public init(centerX: Double, centerY: Double, radiusPoints: Double) {
            self.centerX = centerX
            self.centerY = centerY
            self.radiusPoints = radiusPoints
        }
    }

    /// Normalizes an unwrapped longitude into canonical geographic range `[-180, 180]`.
    public static func normalizeLongitudeDegrees(_ lon: Double) -> Double {
        guard lon.isFinite else { return 0.0 }
        var normalized = lon.truncatingRemainder(dividingBy: 360.0)
        if normalized > 180.0 { normalized -= 360.0 }
        if normalized < -180.0 { normalized += 360.0 }
        if normalized == -180.0 { return 180.0 }
        return normalized
    }

    /// Computes the geographic center and span for `MKMapSnapshotter` using unwrapped longitudes
    /// across independent visible segments so antimeridian-crossing tracks focus locally around ±180°
    /// instead of spanning 320° around 0° longitude (REPORT-11).
    public static func computeMapSnapshotRegion(
        for segments: [[(Double, Double)]]
    ) -> ShareMapSnapshotRegion? {
        let validSegments = segments.filter { $0.count >= 2 }
        guard !validSegments.isEmpty else { return nil }
        let unwrapped = unwrapSegmentsForPlanarCanvas(validSegments)
        let allCoords = unwrapped.flatMap { $0 }
        guard !allCoords.isEmpty else { return nil }
        let lats = allCoords.map(\.0)
        let lons = allCoords.map(\.1)
        guard let minLat = lats.min(), let maxLat = lats.max(),
              let minLon = lons.min(), let maxLon = lons.max(),
              minLat.isFinite, maxLat.isFinite, minLon.isFinite, maxLon.isFinite else {
            return nil
        }
        let centerLat = min(89.9, max(-89.9, (minLat + maxLat) * 0.5))
        let centerLon = normalizeLongitudeDegrees((minLon + maxLon) * 0.5)
        let latDelta = min(160.0, max(0.003, (maxLat - minLat) * 1.45))
        let lonDelta = min(320.0, max(0.003, (maxLon - minLon) * 1.45))
        return ShareMapSnapshotRegion(
            centerLatitude: centerLat,
            centerLongitude: centerLon,
            latitudeDelta: latDelta,
            longitudeDelta: lonDelta
        )
    }

    /// Extracts valid start and end privacy center coordinates from raw trip track points (REPORT-11).
    public static func privacyCenters(from points: [TripTrackPoint]) -> [(Double, Double)] {
        let valid = points.filter { TripGeoMath.isValidCoordinate(latitude: $0.latitude, longitude: $0.longitude) }
        guard let first = valid.first, let last = valid.last else { return [] }
        if abs(first.latitude - last.latitude) < 1e-9 && abs(first.longitude - last.longitude) < 1e-9 {
            return [(first.latitude, first.longitude)]
        }
        return [(first.latitude, first.longitude), (last.latitude, last.longitude)]
    }

    /// 2D Euclidean shortest distance from `point` to segment `segStart -> segEnd` in canvas points.
    public static func pointToSegment2DDistance(
        point: (Double, Double),
        segStart: (Double, Double),
        segEnd: (Double, Double)
    ) -> Double {
        let dx = segEnd.0 - segStart.0
        let dy = segEnd.1 - segStart.1
        let lenSq = dx * dx + dy * dy
        if lenSq <= 1e-12 {
            return hypot(point.0 - segStart.0, point.1 - segStart.1)
        }
        let t = max(0.0, min(1.0, ((point.0 - segStart.0) * dx + (point.1 - segStart.1) * dy) / lenSq))
        let projX = segStart.0 + t * dx
        let projY = segStart.1 + t * dy
        return hypot(point.0 - projX, point.1 - projY)
    }

    /// Exact 2D segment-axis-aligned rectangle intersection test using Liang-Barsky clipping (REPORT-12).
    /// Returns `true` iff any point of segment `segStart -> segEnd` (`t ∈ [0, 1]`) lies inside or on
    /// the boundary of `[minX, maxX] × [minY, maxY]`.
    public static func segmentIntersectsRect(
        segStart: (Double, Double),
        segEnd: (Double, Double),
        minX: Double,
        maxX: Double,
        minY: Double,
        maxY: Double
    ) -> Bool {
        guard segStart.0.isFinite, segStart.1.isFinite,
              segEnd.0.isFinite, segEnd.1.isFinite,
              minX.isFinite, maxX.isFinite, minY.isFinite, maxY.isFinite,
              minX <= maxX, minY <= maxY else {
            return false
        }
        let dx = segEnd.0 - segStart.0
        let dy = segEnd.1 - segStart.1
        var t0 = 0.0
        var t1 = 1.0

        func clip(_ p: Double, _ q: Double) -> Bool {
            if abs(p) <= 1e-12 {
                return q >= 0.0
            }
            let r = q / p
            if p < 0.0 {
                if r > t1 { return false }
                if r > t0 { t0 = r }
            } else {
                if r < t0 { return false }
                if r < t1 { t1 = r }
            }
            return true
        }

        return clip(-dx, segStart.0 - minX)
            && clip(dx, maxX - segStart.0)
            && clip(-dy, segStart.1 - minY)
            && clip(dy, maxY - segStart.1)
            && t0 <= t1
    }

    /// Validates projected `MKMapSnapshotter` segments before drawing on a map backdrop (REPORT-11 / REPORT-12).
    /// Returns `false` (triggering automatic fallback to the masked segmented vector canvas) if:
    /// 1. Segment/point counts mismatch, any coordinate is non-finite, or no valid segment exists;
    /// 2. Any projected point falls outside the ±25% anomaly tolerance bounds around the canvas;
    /// 3. Any short geographic edge (`|dLon| < 90°`) projects into an anomalous cross-world long line
    ///    exceeding 75% of the canvas width;
    /// 4. No valid projected segment actually intersects the visible `[0, canvasWidth] × [0, canvasHeight]` canvas;
    /// 5. Any actually drawn 2D projected edge enters a projected start/end privacy circle (`<= radiusPoints`).
    public static func validateProjectedMapSegments(
        geoSegments: [[(Double, Double)]],
        projectedSegments: [[(Double, Double)]],
        canvasWidth: Double,
        canvasHeight: Double,
        projectedPrivacyCircles: [ProjectedPrivacyCircle]
    ) -> Bool {
        guard canvasWidth > 0, canvasHeight > 0,
              geoSegments.count == projectedSegments.count else {
            return false
        }
        var validSegmentCount = 0
        var anySegmentVisibleInCanvas = false
        let maxPlausibleLocalEdgePts = canvasWidth * 0.75
        let toleranceX = canvasWidth * 0.25
        let toleranceY = canvasHeight * 0.25
        let minAllowedX = -toleranceX
        let maxAllowedX = canvasWidth + toleranceX
        let minAllowedY = -toleranceY
        let maxAllowedY = canvasHeight + toleranceY

        for (geoSeg, projSeg) in zip(geoSegments, projectedSegments) {
            guard geoSeg.count == projSeg.count else { return false }
            guard geoSeg.count >= 2 else { continue }
            validSegmentCount += 1

            for pt in projSeg {
                guard pt.0.isFinite, pt.1.isFinite,
                      pt.0 >= minAllowedX, pt.0 <= maxAllowedX,
                      pt.1 >= minAllowedY, pt.1 <= maxAllowedY else {
                    return false
                }
            }

            for i in 1..<geoSeg.count {
                let geoA = geoSeg[i - 1]
                let geoB = geoSeg[i]
                let ptA = projSeg[i - 1]
                let ptB = projSeg[i]

                let geoDLon = abs(shortestLongitudeDeltaDegrees(from: geoA.1, to: geoB.1))
                let projDist = hypot(ptB.0 - ptA.0, ptB.1 - ptA.1)
                if !projDist.isFinite { return false }
                if geoDLon < 90.0 && projDist > maxPlausibleLocalEdgePts {
                    return false
                }

                if !anySegmentVisibleInCanvas,
                   segmentIntersectsRect(
                       segStart: ptA,
                       segEnd: ptB,
                       minX: 0.0,
                       maxX: canvasWidth,
                       minY: 0.0,
                       maxY: canvasHeight
                   ) {
                    anySegmentVisibleInCanvas = true
                }

                for circle in projectedPrivacyCircles {
                    guard circle.centerX.isFinite, circle.centerY.isFinite,
                          circle.radiusPoints.isFinite, circle.radiusPoints > 0 else {
                        return false
                    }
                    let distPts = pointToSegment2DDistance(
                        point: (circle.centerX, circle.centerY),
                        segStart: ptA,
                        segEnd: ptB
                    )
                    if distPts <= circle.radiusPoints + 1e-3 {
                        return false
                    }
                }
            }
        }
        return validSegmentCount > 0 && anySegmentVisibleInCanvas
    }

    public static func maskedCoordinates(
        from points: [TripTrackPoint],
        maskStartEndRegion: Bool,
        maskRadiusMeters: Double = 300.0
    ) -> [(Double, Double)] {
        let segs = maskedSegments(from: points, maskStartEndRegion: maskStartEndRegion, maskRadiusMeters: maskRadiusMeters)
        return segs.flatMap { $0 }
    }
}

// MARK: - Phase 2 Core Chart Data & Peak/Gap-Preserving Downsampler (V3-06 Shared Production Algorithm)

public enum RideChartMetricKind: String, CaseIterable, Identifiable, Sendable {
    case speed, acceleration, power, current, voltage, soc, cellDelta, altitude, grade, gear, cumulativeWh

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .speed: return "车速"
        case .acceleration: return "加速度"
        case .power: return "功率"
        case .current: return "电流"
        case .voltage: return "电压"
        case .soc: return "SOC"
        case .cellDelta: return "压差"
        case .altitude: return "海拔"
        case .grade: return "坡度"
        case .gear: return "挡位"
        case .cumulativeWh: return "累计电量"
        }
    }

    public var unit: String {
        switch self {
        case .speed: return "km/h"
        case .acceleration: return "m/s²"
        case .power: return "W"
        case .current: return "A"
        case .voltage: return "V"
        case .soc: return "%"
        case .cellDelta: return "mV"
        case .altitude: return "m"
        case .grade: return "%"
        case .gear: return "档"
        case .cumulativeWh: return "Wh"
        }
    }
}

public struct RideChartSampleRow: Sendable, Equatable {
    public let timestamp: TimeInterval
    public let elapsedSec: TimeInterval
    public let distanceKm: Double
    public let isGapBreakBefore: Bool
    public let values: [RideChartMetricKind: Double]

    public init(
        timestamp: TimeInterval,
        elapsedSec: TimeInterval,
        distanceKm: Double,
        isGapBreakBefore: Bool,
        values: [RideChartMetricKind: Double]
    ) {
        self.timestamp = timestamp
        self.elapsedSec = elapsedSec
        self.distanceKm = distanceKm
        self.isGapBreakBefore = isGapBreakBefore
        self.values = values
    }
}

public enum RideChartDownsampler {
    public static func buildRows(from raw: [TripTrackPoint]) -> [RideChartSampleRow] {
        var pts: [TripTrackPoint] = []
        var lastTs: TimeInterval?
        for p in raw where p.timestamp.isFinite {
            if let prev = lastTs, p.timestamp <= prev { continue }
            lastTs = p.timestamp
            pts.append(p)
        }
        guard let firstTs = pts.first?.timestamp else { return [] }
        var rows: [RideChartSampleRow] = []
        rows.reserveCapacity(pts.count)
        var accDistKm = 0.0
        var accWh = 0.0

        for i in 0..<pts.count {
            let p = pts[i]
            var isGap = false
            var accel: Double? = nil
            var gradePct: Double? = nil

            if i > 0 {
                let prev = pts[i - 1]
                let dt = p.timestamp - prev.timestamp
                if dt > RideAnalyticsThresholds.default.maxContinuousGapSec {
                    isGap = true
                } else if dt > 0 {
                    let dKm: Double
                    if prev.hasValidSpeed && p.hasValidSpeed {
                        dKm = max(0.0, 0.5 * (prev.speedKmh + p.speedKmh) / 3600.0 * dt)
                        let a = ((p.speedKmh - prev.speedKmh) / 3.6) / dt
                        if abs(a) <= 12.0 { accel = a }
                    } else if prev.hasValidCoordinate && p.hasValidCoordinate {
                        let stepM = TripGeoMath.haversineMeters(lat1: prev.latitude, lon1: prev.longitude, lat2: p.latitude, lon2: p.longitude)
                        dKm = (stepM.isFinite && (stepM / dt) * 3.6 <= 160.0) ? (stepM / 1000.0) : 0.0
                    } else {
                        dKm = 0.0
                    }
                    accDistKm += dKm
                    if dKm * 1000.0 >= 5.0 && prev.hasValidAltitude && p.hasValidAltitude {
                        let g = ((p.altitudeMeters - prev.altitudeMeters) / (dKm * 1000.0)) * 100.0
                        if abs(g) <= 35.0 { gradePct = g }
                    }
                    if dt <= EnergyCredibilityPolicy.maxPowerSampleAgeSec,
                       let p0 = prev.powerWatts, let p1 = p.powerWatts, p0.isFinite, p1.isFinite {
                        accWh += 0.5 * (p0 + p1) * dt / 3600.0
                    }
                }
            }

            var vals: [RideChartMetricKind: Double] = [:]
            if p.hasValidSpeed { vals[.speed] = p.speedKmh }
            if let accel { vals[.acceleration] = accel }
            if let w = p.powerWatts, w.isFinite { vals[.power] = w; vals[.cumulativeWh] = accWh }
            if let c = p.currentA, c.isFinite { vals[.current] = c }
            if let v = p.voltageV, v.isFinite, v >= 10 { vals[.voltage] = v }
            if let s = p.socPercent { vals[.soc] = Double(s) }
            if let d = p.cellDeltaMv, d >= 0 { vals[.cellDelta] = Double(d) }
            if p.altitudeMeters != 0 { vals[.altitude] = p.altitudeMeters }
            if let gradePct { vals[.grade] = gradePct }
            if let g = p.gearRaw { vals[.gear] = Double(g) }

            rows.append(RideChartSampleRow(
                timestamp: p.timestamp, elapsedSec: max(0, p.timestamp - firstTs),
                distanceKm: accDistKm, isGapBreakBefore: isGap, values: vals
            ))
        }
        return rows
    }

    public static func downsamplePreservingExtrema(
        _ rows: [RideChartSampleRow],
        metric: RideChartMetricKind,
        maxPoints: Int
    ) -> [RideChartSampleRow] {
        guard rows.count > maxPoints, maxPoints >= 4 else { return rows }
        let bucketCount = maxPoints / 2
        let stride = Double(rows.count) / Double(bucketCount)
        var selectedIndices: [Int] = []
        selectedIndices.reserveCapacity(maxPoints)

        for b in 0..<bucketCount {
            let lo = Int(Double(b) * stride)
            let hi = min(rows.count, Int(Double(b + 1) * stride))
            guard lo < hi else { continue }
            var minIdx: Int? = nil, maxIdx: Int? = nil
            var minVal = Double.greatestFiniteMagnitude
            var maxVal = -Double.greatestFiniteMagnitude
            for idx in lo..<hi {
                if let v = rows[idx].values[metric] {
                    if v < minVal { minVal = v; minIdx = idx }
                    if v > maxVal { maxVal = v; maxIdx = idx }
                }
            }
            if let mn = minIdx, let mx = maxIdx {
                if mn <= mx {
                    selectedIndices.append(mn)
                    if mx != mn { selectedIndices.append(mx) }
                } else {
                    selectedIndices.append(mx)
                    selectedIndices.append(mn)
                }
            }
        }

        var out: [RideChartSampleRow] = []
        out.reserveCapacity(selectedIndices.count)
        var prevRawIdx: Int? = nil
        for rawIdx in selectedIndices {
            let src = rows[rawIdx]
            var hasBreak = src.isGapBreakBefore
            if let prev = prevRawIdx, prev < rawIdx {
                for mid in (prev + 1)...rawIdx {
                    if rows[mid].isGapBreakBefore || rows[mid].values[metric] == nil {
                        hasBreak = true
                        break
                    }
                }
            }
            if hasBreak != src.isGapBreakBefore {
                out.append(RideChartSampleRow(
                    timestamp: src.timestamp, elapsedSec: src.elapsedSec,
                    distanceKm: src.distanceKm, isGapBreakBefore: true, values: src.values
                ))
            } else {
                out.append(src)
            }
            prevRawIdx = rawIdx
        }
        return out
    }
}

public struct RideManualRouteDefinition: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public var name: String
    public let representativeTripId: String
    public let createdAt: TimeInterval

    public init(id: String = UUID().uuidString, name: String, representativeTripId: String, createdAt: TimeInterval = Date().timeIntervalSince1970) {
        self.id = id; self.name = name; self.representativeTripId = representativeTripId; self.createdAt = createdAt
    }
}

public struct RideMaintenanceReminder: Codable, Sendable, Equatable, Identifiable {
    public static let minIntervalKm: Double = 50.0
    public static let maxIntervalKm: Double = 1_000_000.0

    public static func sanitizedIntervalKm(_ raw: Double) -> Double {
        guard raw.isFinite else { return 1000.0 }
        return min(maxIntervalKm, max(minIntervalKm, raw))
    }

    public static func sanitizedOdometerKm(_ raw: Double) -> Double {
        guard raw.isFinite else { return 0.0 }
        return min(100_000_000.0, max(0.0, raw))
    }

    public let id: String
    public var title: String
    public var intervalKm: Double
    public var lastServiceOdometerKm: Double
    public var notes: String

    public init(
        id: String = UUID().uuidString,
        title: String,
        intervalKm: Double,
        lastServiceOdometerKm: Double = 0.0,
        notes: String = ""
    ) {
        self.id = id
        self.title = title
        self.intervalKm = Self.sanitizedIntervalKm(intervalKm)
        self.lastServiceOdometerKm = Self.sanitizedOdometerKm(lastServiceOdometerKm)
        self.notes = notes
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, intervalKm, lastServiceOdometerKm, notes
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(String.self, forKey: .id)
        self.title = try c.decode(String.self, forKey: .title)
        let rawInterval = try c.decode(Double.self, forKey: .intervalKm)
        let rawOdo = try c.decodeIfPresent(Double.self, forKey: .lastServiceOdometerKm) ?? 0.0
        self.intervalKm = Self.sanitizedIntervalKm(rawInterval)
        self.lastServiceOdometerKm = Self.sanitizedOdometerKm(rawOdo)
        self.notes = try c.decodeIfPresent(String.self, forKey: .notes) ?? ""
    }

    public func remainingKm(currentCumulativeKm: Double) -> Double {
        let safeOdo = Self.sanitizedOdometerKm(lastServiceOdometerKm)
        let safeInterval = Self.sanitizedIntervalKm(intervalKm)
        let safeCurrent = currentCumulativeKm.isFinite ? max(0.0, currentCumulativeKm) : 0.0
        return (safeOdo + safeInterval) - safeCurrent
    }

    public func progressRatio(currentCumulativeKm: Double) -> Double {
        let safeOdo = Self.sanitizedOdometerKm(lastServiceOdometerKm)
        let safeInterval = Self.sanitizedIntervalKm(intervalKm)
        let safeCurrent = currentCumulativeKm.isFinite ? max(0.0, currentCumulativeKm) : 0.0
        let elapsed = max(0.0, safeCurrent - safeOdo)
        return min(1.0, elapsed / max(1.0, safeInterval))
    }

    public static let defaultReminders: [RideMaintenanceReminder] = [
        RideMaintenanceReminder(id: "maint-tire", title: "胎压与轮胎磨损检查", intervalKm: 500, notes: "检查前后胎压及胎面异物"),
        RideMaintenanceReminder(id: "maint-brake", title: "刹车片与碟盘检查", intervalKm: 2000, notes: "检查来令片厚度与刹车油"),
        RideMaintenanceReminder(id: "maint-gear-oil", title: "减速箱齿轮油更换", intervalKm: 3000, notes: "中置电机车型按里程更换"),
        RideMaintenanceReminder(id: "maint-battery", title: "电池均衡与插头巡检", intervalKm: 1500, notes: "关注满电静置压差与大电流插头温升")
    ]
}

// MARK: - 骑行分享海报底图状态机（纯内存状态协调，不涉及持久化 Schema）

/// 骑行分享海报底图加载与导出门控状态机：
/// - 通过单调递增 `requestID` 隔离并发与取消，防止过期快照或旧任务取消覆盖新状态；
/// - 严格遵守隐私脱敏门控（脱敏后不足 2 点绝不触发底图拉取）；
/// - 禁止在「显示地图底图」开启且底图仍在加载或失败时静默导出无底图 PNG。
public struct TripSharePosterBackdropStateMachine: Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        case disabled
        case insufficientTrack
        case loading(requestID: UInt64)
        case ready(requestID: UInt64)
        case failed(requestID: UInt64, message: String)
    }

    public enum ExportReadiness: Equatable, Sendable {
        case readyWithMap
        case readyVectorOnly
        case loadingMap
        case mapFailed(message: String)
    }

    public private(set) var activeRequestID: UInt64 = 0
    public private(set) var phase: Phase = .disabled

    public init() {}

    public var isLoading: Bool {
        if case .loading = phase { return true }
        return false
    }

    public var failureMessage: String? {
        if case .failed(_, let msg) = phase { return msg }
        return nil
    }

    public var canDisplayMapBackdrop: Bool {
        if case .ready(let id) = phase, id == activeRequestID {
            return true
        }
        return false
    }

    public var exportReadiness: ExportReadiness {
        switch phase {
        case .disabled, .insufficientTrack:
            return .readyVectorOnly
        case .loading:
            return .loadingMap
        case .ready:
            return .readyWithMap
        case .failed(_, let message):
            return .mapFailed(message: message)
        }
    }

    /// 发起一次新的底图状态切换或拉取请求。
    /// - Returns: 需要真正发起底图拉取时返回唯一 `requestID`；关闭底图或脱敏后轨迹不足 2 点时返回 `nil`。
    @discardableResult
    public mutating func beginRequest(showMapBackdrop: Bool, maskedCoordCount: Int) -> UInt64? {
        activeRequestID &+= 1
        let reqID = activeRequestID
        guard showMapBackdrop else {
            phase = .disabled
            return nil
        }
        guard maskedCoordCount >= 2 else {
            phase = .insufficientTrack
            return nil
        }
        phase = .loading(requestID: reqID)
        return reqID
    }

    /// 记录指定请求的成功结果；过期请求直接忽略并返回 `false`。
    @discardableResult
    public mutating func completeSuccess(requestID: UInt64) -> Bool {
        guard requestID == activeRequestID,
              case .loading(let loadingID) = phase,
              loadingID == requestID else {
            return false
        }
        phase = .ready(requestID: requestID)
        return true
    }

    /// 记录指定请求的失败结果；过期请求直接忽略并返回 `false`。
    @discardableResult
    public mutating func completeFailure(requestID: UInt64, message: String) -> Bool {
        guard requestID == activeRequestID,
              case .loading(let loadingID) = phase,
              loadingID == requestID else {
            return false
        }
        let clean = message.trimmingCharacters(in: .whitespacesAndNewlines)
        phase = .failed(requestID: requestID, message: clean.isEmpty ? "地图底图加载失败" : clean)
        return true
    }

    /// 处理任务取消；旧请求的取消绝不会清空或覆盖新请求的加载/就绪状态。
    public mutating func handleCancellation(requestID: UInt64) {
        guard requestID == activeRequestID,
              case .loading(let loadingID) = phase,
              loadingID == requestID else {
            return
        }
        phase = .failed(requestID: requestID, message: "底图加载已取消")
    }
}

