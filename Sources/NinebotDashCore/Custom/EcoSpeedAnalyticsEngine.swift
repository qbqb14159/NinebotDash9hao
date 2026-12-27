// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

import Foundation

// MARK: - Eco-Speed Analytics Models

public enum EcoSpeedTimeRange: String, Codable, Equatable, Sendable, CaseIterable {
    case all
    case last30Days
    case last90Days

    public var displayName: String {
        switch self {
        case .all: return "全部时间"
        case .last30Days: return "近 30 天"
        case .last90Days: return "近 90 天"
        }
    }

    public var lookbackSeconds: TimeInterval? {
        switch self {
        case .all: return nil
        case .last30Days: return 30.0 * 86400.0
        case .last90Days: return 90.0 * 86400.0
        }
    }
}

public enum EcoSpeedConfidence: String, Codable, Equatable, Sendable, Comparable {
    case insufficient
    case low
    case medium
    case high

    private var rank: Int {
        switch self {
        case .insufficient: return 0
        case .low: return 1
        case .medium: return 2
        case .high: return 3
        }
    }

    public static func < (lhs: EcoSpeedConfidence, rhs: EcoSpeedConfidence) -> Bool {
        lhs.rank < rhs.rank
    }

    public var displayName: String {
        switch self {
        case .high: return "高可信"
        case .medium: return "中可信"
        case .low: return "低可信"
        case .insufficient: return "样本不足"
        }
    }
}

public enum EcoSpeedSlopeCategory: String, Codable, Equatable, Sendable {
    case flat
    case uphill
    case downhill
    case unclassified
}

public enum EcoSpeedInsufficientDataReason: String, Codable, Equatable, Sendable {
    case noTrips
    case mixedVehicleOrBatteryProfiles
    case noSteadyStateSamples
    case insufficientCredibleBins

    public var message: String {
        switch self {
        case .noTrips:
            return "当前筛选条件下暂无可用骑行记录。"
        case .mixedVehicleOrBatteryProfiles:
            return "检测到多台车辆或不同电池档案，已自动隔离防混算，请先选择单一车辆/电池档案。"
        case .noSteadyStateSamples:
            return "过滤急加减速、强回充、低速与断连后无有效稳态巡航样本。"
        case .insufficientCredibleBins:
            return "各速度区间的稳态巡航里程或时长不足，暂不输出经济时速结论。"
        }
    }
}

public struct EcoSpeedProfileDescriptor: Codable, Equatable, Sendable, Identifiable {
    public var id: String { signature }
    public let signature: String
    public let vehicleName: String?
    public let batteryDeviceUUID: String?
    public let batteryProfileLabel: String?
    public let packCapacityWh: Double?
    public let tripCount: Int

    public init(
        signature: String,
        vehicleName: String?,
        batteryDeviceUUID: String?,
        batteryProfileLabel: String?,
        packCapacityWh: Double?,
        tripCount: Int
    ) {
        self.signature = signature
        self.vehicleName = vehicleName
        self.batteryDeviceUUID = batteryDeviceUUID
        self.batteryProfileLabel = batteryProfileLabel
        self.packCapacityWh = packCapacityWh
        self.tripCount = tripCount
    }
}

public struct EcoSpeedProfileFilter: Codable, Equatable, Sendable {
    public let vehicleName: String?
    public let batteryDeviceUUID: String?
    public let batteryProfileLabel: String?
    public let profileSignature: String?

    public init(
        vehicleName: String? = nil,
        batteryDeviceUUID: String? = nil,
        batteryProfileLabel: String? = nil,
        profileSignature: String? = nil
    ) {
        self.vehicleName = vehicleName
        self.batteryDeviceUUID = batteryDeviceUUID
        self.batteryProfileLabel = batteryProfileLabel
        self.profileSignature = profileSignature
    }

    public var isEmpty: Bool {
        let v = vehicleName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let u = batteryDeviceUUID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let l = batteryProfileLabel?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let s = profileSignature?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return v.isEmpty && u.isEmpty && l.isEmpty && s.isEmpty
    }
}

public struct EcoSpeedAnalysisConfig: Codable, Equatable, Sendable {
    public let maxContinuousGapSec: TimeInterval
    public let minCruiseSpeedKmh: Double
    public let maxValidSpeedKmh: Double
    public let maxValidAbsPowerWatts: Double
    /// Maximum absolute acceleration (m/s²) allowed for steady-state cruise.
    public let maxSteadyAccelMps2: Double
    /// Maximum speed jump (km/h) across a single interval for steady-state cruise.
    public let maxSteadySpeedDeltaKmh: Double
    /// Power below this threshold (e.g. -150 W) is excluded as strong regen / braking.
    public let strongRegenPowerThresholdWatts: Double
    /// Power deadband matching CustomRideSessionHub (±15 W).
    public let powerDeadbandWatts: Double
    /// Grade threshold (%) separating flat from uphill/downhill when elevation quality is valid.
    public let flatGradeThresholdPercent: Double
    /// Minimum altitude sample coverage ratio required to classify slope on a trip.
    public let minElevationCoverageRatio: Double
    /// Sub-segment target distance (km) for bin P25/median/P75 distribution samples.
    public let subSegmentDistanceKm: Double
    /// Confidence thresholds per speed bin.
    public let lowConfidenceMinDistanceKm: Double
    public let lowConfidenceMinDurationSec: TimeInterval
    public let mediumConfidenceMinDistanceKm: Double
    public let mediumConfidenceMinDurationSec: TimeInterval
    public let highConfidenceMinDistanceKm: Double
    public let highConfidenceMinDurationSec: TimeInterval
    /// Steep-rise inflection detection thresholds between adjacent credible bins.
    public let steepRiseRelativeJumpRatio: Double
    public let steepRiseMinAbsoluteJumpWhPerKm: Double
    /// Whether main curve uses flat steady-state only when slope is available (default true).
    public let preferFlatMainCurve: Bool

    public static let `default` = EcoSpeedAnalysisConfig()

    public init(
        maxContinuousGapSec: TimeInterval = RideAnalyticsThresholds.default.maxContinuousGapSec,
        minCruiseSpeedKmh: Double = 5.0,
        maxValidSpeedKmh: Double = 160.0,
        maxValidAbsPowerWatts: Double = 25000.0,
        maxSteadyAccelMps2: Double = 1.2,
        maxSteadySpeedDeltaKmh: Double = 5.0,
        strongRegenPowerThresholdWatts: Double = -150.0,
        powerDeadbandWatts: Double = 15.0,
        flatGradeThresholdPercent: Double = 2.0,
        minElevationCoverageRatio: Double = 0.50,
        subSegmentDistanceKm: Double = 0.10,
        lowConfidenceMinDistanceKm: Double = 0.30,
        lowConfidenceMinDurationSec: TimeInterval = 20.0,
        mediumConfidenceMinDistanceKm: Double = 1.00,
        mediumConfidenceMinDurationSec: TimeInterval = 60.0,
        highConfidenceMinDistanceKm: Double = 3.00,
        highConfidenceMinDurationSec: TimeInterval = 180.0,
        steepRiseRelativeJumpRatio: Double = 0.15,
        steepRiseMinAbsoluteJumpWhPerKm: Double = 4.0,
        preferFlatMainCurve: Bool = true
    ) {
        self.maxContinuousGapSec = max(0.5, maxContinuousGapSec)
        self.minCruiseSpeedKmh = max(2.0, minCruiseSpeedKmh)
        self.maxValidSpeedKmh = max(30.0, maxValidSpeedKmh)
        self.maxValidAbsPowerWatts = max(500.0, maxValidAbsPowerWatts)
        self.maxSteadyAccelMps2 = max(0.2, maxSteadyAccelMps2)
        self.maxSteadySpeedDeltaKmh = max(1.0, maxSteadySpeedDeltaKmh)
        self.strongRegenPowerThresholdWatts = min(-15.0, strongRegenPowerThresholdWatts)
        self.powerDeadbandWatts = max(0.0, powerDeadbandWatts)
        self.flatGradeThresholdPercent = max(0.5, flatGradeThresholdPercent)
        self.minElevationCoverageRatio = min(1.0, max(0.0, minElevationCoverageRatio))
        self.subSegmentDistanceKm = max(0.02, subSegmentDistanceKm)
        self.lowConfidenceMinDistanceKm = max(0.05, lowConfidenceMinDistanceKm)
        self.lowConfidenceMinDurationSec = max(5.0, lowConfidenceMinDurationSec)
        self.mediumConfidenceMinDistanceKm = max(self.lowConfidenceMinDistanceKm, mediumConfidenceMinDistanceKm)
        self.mediumConfidenceMinDurationSec = max(self.lowConfidenceMinDurationSec, mediumConfidenceMinDurationSec)
        self.highConfidenceMinDistanceKm = max(self.mediumConfidenceMinDistanceKm, highConfidenceMinDistanceKm)
        self.highConfidenceMinDurationSec = max(self.mediumConfidenceMinDurationSec, highConfidenceMinDurationSec)
        self.steepRiseRelativeJumpRatio = max(0.05, steepRiseRelativeJumpRatio)
        self.steepRiseMinAbsoluteJumpWhPerKm = max(1.0, steepRiseMinAbsoluteJumpWhPerKm)
        self.preferFlatMainCurve = preferFlatMainCurve
    }

    /// Deterministic cache signature covering every parameter affecting `extractTripContribution`.
    public var cacheFingerprint: String {
        String(
            format: "g=%.3f|ms=%.3f|xs=%.3f|xp=%.1f|ma=%.3f|md=%.3f|sr=%.1f|db=%.1f|fg=%.3f|ec=%.3f|sd=%.3f|pf=%d",
            maxContinuousGapSec,
            minCruiseSpeedKmh,
            maxValidSpeedKmh,
            maxValidAbsPowerWatts,
            maxSteadyAccelMps2,
            maxSteadySpeedDeltaKmh,
            strongRegenPowerThresholdWatts,
            powerDeadbandWatts,
            flatGradeThresholdPercent,
            minElevationCoverageRatio,
            subSegmentDistanceKm,
            preferFlatMainCurve ? 1 : 0
        )
    }
}

public struct EcoSpeedBinStat: Codable, Equatable, Sendable, Identifiable {
    public let binIndex: Int
    public let minSpeedKmh: Double
    /// `nil` for the open-ended `60+` km/h bin.
    public let maxSpeedKmh: Double?
    /// Strictly `effectiveNetOrDischargeWh / effectiveDistanceKm` (never arithmetic mean of instantaneous Wh/km).
    public let avgWhPerKm: Double?
    public let effectiveDistanceKm: Double
    public let effectiveDurationSec: TimeInterval
    public let effectiveDischargeWh: Double
    public let effectiveRegenWh: Double
    public let effectiveNetWh: Double
    public let sampleCount: Int
    public let distributionSampleCount: Int
    public let p25WhPerKm: Double?
    public let medianWhPerKm: Double?
    public let p75WhPerKm: Double?
    public let confidence: EcoSpeedConfidence
    public let estimatedRangeKm: Double?

    public var id: String {
        if let maxS = maxSpeedKmh {
            return "\(Int(minSpeedKmh))-\(Int(maxS))"
        }
        return "\(Int(minSpeedKmh))+"
    }

    public var displayLabel: String {
        if let maxS = maxSpeedKmh {
            return "\(Int(minSpeedKmh))–\(Int(maxS)) km/h"
        }
        return "\(Int(minSpeedKmh))+ km/h"
    }

    public var isCredible: Bool {
        confidence != .insufficient && avgWhPerKm != nil
    }
}

public struct EcoSpeedRecommendation: Codable, Equatable, Sendable {
    public let minSpeedKmh: Double
    public let maxSpeedKmh: Double
    public let expectedWhPerKm: Double
    public let wasClampedToSpeedLimit: Bool
    public let note: String

    public var range: ClosedRange<Double> {
        minSpeedKmh...maxSpeedKmh
    }
}

public struct EcoSpeedAnalyticsReport: Codable, Equatable, Sendable {
    public let timeRange: EcoSpeedTimeRange
    public let appliedFilter: EcoSpeedProfileFilter
    public let resolvedProfile: EcoSpeedProfileDescriptor?
    public let availableProfiles: [EcoSpeedProfileDescriptor]
    public let hasMixedProfiles: Bool
    public let analyzedTripCount: Int
    public let totalSteadyDistanceKm: Double
    public let totalSteadyDurationSec: TimeInterval
    public let packCapacityWh: Double?
    public let elevationQualityInsufficient: Bool
    public let bins: [EcoSpeedBinStat]
    public let uphillBins: [EcoSpeedBinStat]
    public let downhillBins: [EcoSpeedBinStat]
    public let optimalBin: EcoSpeedBinStat?
    public let steepRiseBin: EcoSpeedBinStat?
    public let overallConfidence: EcoSpeedConfidence
    public let insufficientDataReason: EcoSpeedInsufficientDataReason?
    public let notes: [String]

    public var credibleBins: [EcoSpeedBinStat] {
        bins.filter(\.isCredible)
    }

    /// Recommends a safe, credible eco cruise speed range whose `avgWhPerKm <= targetMaxWhPerKm`.
    /// Strictly clamps upper bound to `speedLimitKmh` when provided and never suggests speeding.
    public func recommendEcoSpeedRange(
        targetMaxWhPerKm: Double,
        speedLimitKmh: Double? = nil
    ) -> EcoSpeedRecommendation? {
        guard targetMaxWhPerKm.isFinite, targetMaxWhPerKm > 0 else { return nil }
        let validLimit: Double? = {
            guard let lim = speedLimitKmh, lim.isFinite, lim > 0 else { return nil }
            return lim
        }()

        let qualifying = bins.filter { bin in
            guard bin.isCredible, let wh = bin.avgWhPerKm, wh <= targetMaxWhPerKm + 1e-6 else {
                return false
            }
            if let lim = validLimit, bin.minSpeedKmh >= lim {
                return false
            }
            return true
        }
        guard !qualifying.isEmpty else { return nil }

        // Select the most efficient qualifying bin and merge adjacent qualifying bins around it.
        guard let bestBin = qualifying.min(by: { ($0.avgWhPerKm ?? .infinity) < ($1.avgWhPerKm ?? .infinity) }) else {
            return nil
        }

        let qualifyingByIdx = Dictionary(uniqueKeysWithValues: qualifying.map { ($0.binIndex, $0) })
        var loIdx = bestBin.binIndex
        var hiIdx = bestBin.binIndex
        while qualifyingByIdx[loIdx - 1] != nil { loIdx -= 1 }
        while qualifyingByIdx[hiIdx + 1] != nil { hiIdx += 1 }

        let loBin = qualifyingByIdx[loIdx]!
        let hiBin = qualifyingByIdx[hiIdx]!

        let rawMin = loBin.minSpeedKmh
        let rawMax = hiBin.maxSpeedKmh ?? (hiBin.minSpeedKmh + 5.0)
        var finalMax = rawMax
        var clamped = false
        if let lim = validLimit, finalMax > lim {
            finalMax = lim
            clamped = true
        }
        guard finalMax >= rawMin else { return nil }

        // Weighted average Wh/km across the selected band
        var sumWh = 0.0
        var sumDist = 0.0
        for idx in loIdx...hiIdx {
            if let b = qualifyingByIdx[idx] {
                let effWh = b.effectiveNetWh > 0.01 ? b.effectiveNetWh : b.effectiveDischargeWh
                sumWh += effWh
                sumDist += b.effectiveDistanceKm
            }
        }
        let expectedWh = sumDist > 0 ? (sumWh / sumDist) : (bestBin.avgWhPerKm ?? targetMaxWhPerKm)
        let note: String
        if clamped, let lim = validLimit {
            note = String(format: "建议匀速 %.0f–%.0f km/h（已按道路限速 %.0f km/h 封顶）", rawMin, finalMax, lim)
        } else {
            note = String(format: "建议匀速 %.0f–%.0f km/h（预计约 %.1f Wh/km）", rawMin, finalMax, expectedWh)
        }
        return EcoSpeedRecommendation(
            minSpeedKmh: rawMin,
            maxSpeedKmh: finalMax,
            expectedWhPerKm: expectedWh,
            wasClampedToSpeedLimit: clamped,
            note: note
        )
    }
}

// MARK: - Per-Trip Compact Contribution (For Incremental Cache)

public struct EcoSpeedBinAccumulator: Codable, Equatable, Sendable {
    public var dischargeWh: Double = 0.0
    public var regenWh: Double = 0.0
    public var distanceKm: Double = 0.0
    public var durationSec: TimeInterval = 0.0
    public var sampleCount: Int = 0
    /// Compact sub-segment Wh/km values for P25 / median / P75 distribution.
    public var subSegmentWhPerKm: [Double] = []

    public var netWh: Double {
        dischargeWh - regenWh
    }

    public mutating func merge(_ other: EcoSpeedBinAccumulator) {
        dischargeWh += other.dischargeWh
        regenWh += other.regenWh
        distanceKm += other.distanceKm
        durationSec += other.durationSec
        sampleCount += other.sampleCount
        if !other.subSegmentWhPerKm.isEmpty {
            subSegmentWhPerKm.append(contentsOf: other.subSegmentWhPerKm)
        }
    }
}

public struct EcoSpeedTripContribution: Codable, Equatable, Sendable {
    public let tripId: String
    public let startedAt: TimeInterval
    public let updatedAt: TimeInterval
    public let sidecarDigest: String
    public let configFingerprint: String
    public let profileSignature: String
    public let vehicleName: String?
    public let batteryDeviceUUID: String?
    public let batteryProfileLabel: String?
    public let packCapacityWh: Double?
    public let elevationQualityInsufficient: Bool
    /// Keyed by binIndex (0...11)
    public let flatOrUnclassifiedBins: [Int: EcoSpeedBinAccumulator]
    public let uphillBins: [Int: EcoSpeedBinAccumulator]
    public let downhillBins: [Int: EcoSpeedBinAccumulator]
}

// MARK: - Incremental Thread-Safe Cache

public final class EcoSpeedAnalyticsCache: @unchecked Sendable {
    private let lock = NSLock()
    private var entriesByTripId: [String: EcoSpeedTripContribution] = [:]
    private var lastObservedMutationRevision: UInt64?
    private var _hitCount: Int = 0
    private var _missCount: Int = 0

    public init() {}

    public var cachedTripCount: Int {
        lock.withLock { entriesByTripId.count }
    }

    public var cacheHitCount: Int {
        lock.withLock { _hitCount }
    }

    public var cacheMissCount: Int {
        lock.withLock { _missCount }
    }

    public func invalidateAll() {
        lock.withLock {
            entriesByTripId.removeAll()
            lastObservedMutationRevision = nil
        }
    }

    public func invalidate(tripId: String) {
        lock.withLock {
            _ = entriesByTripId.removeValue(forKey: tripId)
        }
    }

    /// Returns an `EcoSpeedAnalyticsReport` incrementally reusing cached per-trip contributions.
    /// Drops any deleted/replaced trip entries and re-computes trips whose `updatedAt`, `sidecarDigest`,
    /// or `storeMutationRevision` changed.
    public func analyze(
        trips: [RecordedTrip],
        metadataByTripId: [String: RideTripSidecarMetadata] = [:],
        timeRange: EcoSpeedTimeRange = .all,
        profileFilter: EcoSpeedProfileFilter = EcoSpeedProfileFilter(),
        fallbackPackCapacityWh: Double? = nil,
        referenceTimestamp: TimeInterval = Date().timeIntervalSince1970,
        config: EcoSpeedAnalysisConfig = .default,
        storeMutationRevision: UInt64? = nil
    ) -> EcoSpeedAnalyticsReport {
        // Deduplicate trips by id keeping the freshest entry
        var uniqueTripsById: [String: RecordedTrip] = [:]
        for t in trips {
            if let existing = uniqueTripsById[t.id] {
                let existingUpd = existing.summary.updatedAt ?? existing.summary.endedAt
                let newUpd = t.summary.updatedAt ?? t.summary.endedAt
                if newUpd >= existingUpd {
                    uniqueTripsById[t.id] = t
                }
            } else {
                uniqueTripsById[t.id] = t
            }
        }
        let currentIds = Set(uniqueTripsById.keys)

        let contributions: [EcoSpeedTripContribution] = lock.withLock {
            // Invalidate cached entries when store mutation revision changes
            if let rev = storeMutationRevision {
                if let prevRev = lastObservedMutationRevision, prevRev != rev {
                    entriesByTripId.removeAll()
                }
                lastObservedMutationRevision = rev
            }

            // Prune deleted / merged-away / split-away trips immediately
            if !entriesByTripId.isEmpty {
                entriesByTripId = entriesByTripId.filter { currentIds.contains($0.key) }
            }

            let cfgFingerprint = config.cacheFingerprint
            var out: [EcoSpeedTripContribution] = []
            out.reserveCapacity(uniqueTripsById.count)

            for trip in uniqueTripsById.values {
                let meta = metadataByTripId[trip.id]
                let digest = EcoSpeedAnalyticsEngine.sidecarDigest(meta)
                let updatedAt = trip.summary.updatedAt ?? trip.summary.endedAt
                if let cached = entriesByTripId[trip.id],
                   abs(cached.updatedAt - updatedAt) < 1e-6,
                   cached.sidecarDigest == digest,
                   cached.configFingerprint == cfgFingerprint {
                    _hitCount += 1
                    out.append(cached)
                } else {
                    _missCount += 1
                    let fresh = EcoSpeedAnalyticsEngine.extractTripContribution(
                        trip: trip,
                        metadata: meta,
                        config: config
                    )
                    entriesByTripId[trip.id] = fresh
                    out.append(fresh)
                }
            }
            return out
        }

        return EcoSpeedAnalyticsEngine.aggregate(
            contributions: contributions,
            timeRange: timeRange,
            profileFilter: profileFilter,
            fallbackPackCapacityWh: fallbackPackCapacityWh,
            referenceTimestamp: referenceTimestamp,
            config: config
        )
    }
}

// MARK: - Eco-Speed Analytics Engine

public enum EcoSpeedAnalyticsEngine {
    /// 12 standard 5 km/h bins: [5,10), [10,15), ..., [55,60), [60, +inf).
    public static let binCount: Int = 12
    public static let binWidthKmh: Double = 5.0
    public static let binStartSpeedKmh: Double = 5.0

    public static func binBounds(forIndex idx: Int) -> (min: Double, max: Double?) {
        let minS = binStartSpeedKmh + Double(idx) * binWidthKmh
        let maxS: Double? = (idx < binCount - 1) ? (minS + binWidthKmh) : nil
        return (minS, maxS)
    }

    public static func binIndex(forSpeedKmh speedKmh: Double) -> Int? {
        guard speedKmh.isFinite, speedKmh >= binStartSpeedKmh else { return nil }
        let idx = Int((speedKmh - binStartSpeedKmh) / binWidthKmh)
        return min(binCount - 1, max(0, idx))
    }

    /// Stateless convenience entry point (no caching).
    public static func analyze(
        trips: [RecordedTrip],
        metadataByTripId: [String: RideTripSidecarMetadata] = [:],
        timeRange: EcoSpeedTimeRange = .all,
        profileFilter: EcoSpeedProfileFilter = EcoSpeedProfileFilter(),
        fallbackPackCapacityWh: Double? = nil,
        referenceTimestamp: TimeInterval = Date().timeIntervalSince1970,
        config: EcoSpeedAnalysisConfig = .default
    ) -> EcoSpeedAnalyticsReport {
        let contributions = trips.map {
            extractTripContribution(trip: $0, metadata: metadataByTripId[$0.id], config: config)
        }
        return aggregate(
            contributions: contributions,
            timeRange: timeRange,
            profileFilter: profileFilter,
            fallbackPackCapacityWh: fallbackPackCapacityWh,
            referenceTimestamp: referenceTimestamp,
            config: config
        )
    }

    /// Computes a deterministic digest string of all profile-relevant sidecar fields for cache invalidation.
    public static func sidecarDigest(_ meta: RideTripSidecarMetadata?) -> String {
        guard let meta else { return "none" }
        let v = normalized(meta.vehicleSnapshotName) ?? ""
        let u = RideBatterySnapshotResolver.normalizedUUID(meta.batteryDeviceUUID) ?? ""
        let l = RideBatterySnapshotResolver.normalizedLabel(meta.batterySnapshotLabel) ?? ""
        let ah = meta.batteryCapacityAh.map { String(format: "%.2f", $0) } ?? ""
        let volt = meta.batteryNominalVoltageV.map { String(format: "%.2f", $0) } ?? ""
        let wh = meta.batteryNominalWh.map { String(format: "%.1f", $0) } ?? ""
        let mod = normalized(meta.modTag) ?? ""
        return "\(v)|\(u)|\(l)|\(ah)|\(volt)|\(wh)|\(mod)"
    }

    /// Computes canonical isolation signature for vehicle + battery profile.
    public static func profileSignature(for meta: RideTripSidecarMetadata?) -> (
        signature: String,
        vehicleName: String?,
        batteryUUID: String?,
        batteryLabel: String?,
        packWh: Double?
    ) {
        let v = normalized(meta?.vehicleSnapshotName)
        let u = RideBatterySnapshotResolver.normalizedUUID(meta?.batteryDeviceUUID)
        let l = RideBatterySnapshotResolver.normalizedLabel(meta?.batterySnapshotLabel)
        let cap = RideBatterySnapshotResolver.resolvedHistoricalCapacity(for: meta)
        let wh = cap?.nominalWh
        let batPart: String
        if let u {
            batPart = "uuid:\(u)"
        } else if let l {
            batPart = "label:\(l)"
        } else if let wh {
            batPart = String(format: "wh:%.0f", wh)
        } else {
            batPart = "default_battery"
        }
        let vehPart = v.map { "veh:\($0)" } ?? "default_vehicle"
        return ("\(vehPart)|\(batPart)", v, u, l, wh)
    }

    /// Extracts steady-state cruise contributions from a single `RecordedTrip`, respecting segment boundaries,
    /// telemetry gaps, acceleration/deceleration bounds, strong-regen exclusion, and slope quality.
    public static func extractTripContribution(
        trip: RecordedTrip,
        metadata: RideTripSidecarMetadata?,
        config: EcoSpeedAnalysisConfig = .default
    ) -> EcoSpeedTripContribution {
        let prof = profileSignature(for: metadata)
        let updatedAt = trip.summary.updatedAt ?? trip.summary.endedAt
        let digest = sidecarDigest(metadata)

        // Build contiguous point slices respecting explicit `RecordedTrip.segments`.
        let slices: [[TripTrackPoint]] = buildContiguousPointSlices(trip: trip)

        // Assess elevation quality across valid intervals before classifying slope.
        var totalValidSpeedIntervals = 0
        var validElevationIntervals = 0
        var minAlt = Double.greatestFiniteMagnitude
        var maxAlt = -Double.greatestFiniteMagnitude

        for slice in slices where slice.count >= 2 {
            for i in 1..<slice.count {
                let a = slice[i - 1], b = slice[i]
                let dt = b.timestamp - a.timestamp
                guard dt > 0, dt <= config.maxContinuousGapSec,
                      a.hasValidSpeed, b.hasValidSpeed else { continue }
                totalValidSpeedIntervals += 1
                if a.hasValidAltitude && b.hasValidAltitude {
                    let dAlt = abs(b.altitudeMeters - a.altitudeMeters)
                    if dAlt <= 25.0 {
                        validElevationIntervals += 1
                        minAlt = min(minAlt, min(a.altitudeMeters, b.altitudeMeters))
                        maxAlt = max(maxAlt, max(a.altitudeMeters, b.altitudeMeters))
                    }
                }
            }
        }
        let elevCoverage = totalValidSpeedIntervals > 0
            ? Double(validElevationIntervals) / Double(totalValidSpeedIntervals)
            : 0.0
        let elevationUsable = totalValidSpeedIntervals > 0
            && elevCoverage + 1e-9 >= config.minElevationCoverageRatio
            && validElevationIntervals > 0
            && minAlt.isFinite
            && maxAlt.isFinite
        let elevationQualityInsufficient = !elevationUsable

        var flatOrUnclassified: [Int: EcoSpeedBinAccumulator] = [:]
        var uphill: [Int: EcoSpeedBinAccumulator] = [:]
        var downhill: [Int: EcoSpeedBinAccumulator] = [:]

        // Per-bin sub-segment builders (accumulate steady intervals until >= subSegmentDistanceKm to emit a distribution sample).
        struct SubSegState {
            var distKm: Double = 0.0
            var dischargeWh: Double = 0.0
            var regenWh: Double = 0.0
        }
        var flatSubSeg: [Int: SubSegState] = [:]
        var upSubSeg: [Int: SubSegState] = [:]
        var downSubSeg: [Int: SubSegState] = [:]

        func flushSubSeg(
            binIdx: Int,
            subState: inout [Int: SubSegState],
            target: inout [Int: EcoSpeedBinAccumulator]
        ) {
            guard let st = subState[binIdx], st.distKm >= config.subSegmentDistanceKm * 0.5 else {
                subState[binIdx] = nil
                return
            }
            let net = st.dischargeWh - st.regenWh
            let effWh = net > 0.001 ? net : st.dischargeWh
            if effWh > 0.001 {
                let rate = effWh / st.distKm
                if rate.isFinite && rate > 0 && rate < 500.0 {
                    var acc = target[binIdx] ?? EcoSpeedBinAccumulator()
                    acc.subSegmentWhPerKm.append(rate)
                    target[binIdx] = acc
                }
            }
            subState[binIdx] = nil
        }

        func flushAllSubSegs() {
            for k in Array(flatSubSeg.keys) { flushSubSeg(binIdx: k, subState: &flatSubSeg, target: &flatOrUnclassified) }
            for k in Array(upSubSeg.keys) { flushSubSeg(binIdx: k, subState: &upSubSeg, target: &uphill) }
            for k in Array(downSubSeg.keys) { flushSubSeg(binIdx: k, subState: &downSubSeg, target: &downhill) }
        }

        for slice in slices {
            guard slice.count >= 2 else { continue }
            for i in 1..<slice.count {
                let a = slice[i - 1]
                let b = slice[i]
                let dt = b.timestamp - a.timestamp
                guard dt > 0, dt <= config.maxContinuousGapSec else {
                    flushAllSubSegs()
                    continue
                }
                guard a.hasValidSpeed, b.hasValidSpeed,
                      a.speedKmh <= config.maxValidSpeedKmh,
                      b.speedKmh <= config.maxValidSpeedKmh else {
                    continue
                }
                guard let rawPA = a.powerWatts, let rawPB = b.powerWatts,
                      rawPA.isFinite, rawPB.isFinite,
                      abs(rawPA) <= config.maxValidAbsPowerWatts,
                      abs(rawPB) <= config.maxValidAbsPowerWatts else {
                    continue
                }

                // 1. Exclude stops / low speed (< 5 km/h)
                let avgSpeed = 0.5 * (a.speedKmh + b.speedKmh)
                guard a.speedKmh >= config.minCruiseSpeedKmh,
                      b.speedKmh >= config.minCruiseSpeedKmh,
                      let bIdx = binIndex(forSpeedKmh: avgSpeed) else {
                    continue
                }

                // 2. Exclude hard acceleration / deceleration & large speed jumps
                let speedDelta = abs(b.speedKmh - a.speedKmh)
                let accelMps2 = ((b.speedKmh - a.speedKmh) / 3.6) / dt
                guard speedDelta <= config.maxSteadySpeedDeltaKmh,
                      abs(accelMps2) <= config.maxSteadyAccelMps2 else {
                    continue
                }

                // 3. Exclude strong regen / braking
                guard rawPA >= config.strongRegenPowerThresholdWatts,
                      rawPB >= config.strongRegenPowerThresholdWatts else {
                    continue
                }

                // 4. Compute exact interval distance & trapezoidal energy
                let distKm = (avgSpeed * dt) / 3600.0
                guard distKm > 1e-7 else { continue }

                let p0 = abs(rawPA) > config.powerDeadbandWatts ? rawPA : 0.0
                let p1 = abs(rawPB) > config.powerDeadbandWatts ? rawPB : 0.0
                let energy = EnergyCredibilityPolicy.trapezoidalEnergyWh(
                    prevPowerW: p0,
                    currentPowerW: p1,
                    dtSec: dt
                )

                // 5. Classify slope when elevation quality is sufficient
                let slopeCat: EcoSpeedSlopeCategory
                if elevationUsable, a.hasValidAltitude, b.hasValidAltitude {
                    let distMeters = distKm * 1000.0
                    if distMeters >= 2.0 {
                        let gradePct = ((b.altitudeMeters - a.altitudeMeters) / distMeters) * 100.0
                        if !gradePct.isFinite || abs(gradePct) > 35.0 {
                            slopeCat = .unclassified
                        } else if gradePct > config.flatGradeThresholdPercent {
                            slopeCat = .uphill
                        } else if gradePct < -config.flatGradeThresholdPercent {
                            slopeCat = .downhill
                        } else {
                            slopeCat = .flat
                        }
                    } else {
                        slopeCat = .flat
                    }
                } else {
                    slopeCat = .unclassified
                }

                func record(
                    into dict: inout [Int: EcoSpeedBinAccumulator],
                    sub: inout [Int: SubSegState]
                ) {
                    var acc = dict[bIdx] ?? EcoSpeedBinAccumulator()
                    acc.dischargeWh += energy.dischargeWh
                    acc.regenWh += energy.regenWh
                    acc.distanceKm += distKm
                    acc.durationSec += dt
                    acc.sampleCount += 1
                    dict[bIdx] = acc

                    var st = sub[bIdx] ?? SubSegState()
                    st.distKm += distKm
                    st.dischargeWh += energy.dischargeWh
                    st.regenWh += energy.regenWh
                    if st.distKm >= config.subSegmentDistanceKm {
                        let net = st.dischargeWh - st.regenWh
                        let effWh = net > 0.001 ? net : st.dischargeWh
                        if effWh > 0.001 {
                            let rate = effWh / st.distKm
                            if rate.isFinite && rate > 0 && rate < 500.0 {
                                var updated = dict[bIdx] ?? EcoSpeedBinAccumulator()
                                updated.subSegmentWhPerKm.append(rate)
                                dict[bIdx] = updated
                            }
                        }
                        sub[bIdx] = SubSegState()
                    } else {
                        sub[bIdx] = st
                    }
                }

                switch slopeCat {
                case .flat, .unclassified:
                    record(into: &flatOrUnclassified, sub: &flatSubSeg)
                case .uphill:
                    record(into: &uphill, sub: &upSubSeg)
                case .downhill:
                    record(into: &downhill, sub: &downSubSeg)
                }
            }
            flushAllSubSegs()
        }

        return EcoSpeedTripContribution(
            tripId: trip.id,
            startedAt: trip.summary.startedAt,
            updatedAt: updatedAt,
            sidecarDigest: digest,
            configFingerprint: config.cacheFingerprint,
            profileSignature: prof.signature,
            vehicleName: prof.vehicleName,
            batteryDeviceUUID: prof.batteryUUID,
            batteryProfileLabel: prof.batteryLabel,
            packCapacityWh: prof.packWh,
            elevationQualityInsufficient: elevationQualityInsufficient,
            flatOrUnclassifiedBins: flatOrUnclassified,
            uphillBins: uphill,
            downhillBins: downhill
        )
    }

    /// Aggregates per-trip contributions with time-range filtering, profile isolation, confidence gating,
    /// and optimal / steep-rise inflection detection.
    public static func aggregate(
        contributions: [EcoSpeedTripContribution],
        timeRange: EcoSpeedTimeRange = .all,
        profileFilter: EcoSpeedProfileFilter = EcoSpeedProfileFilter(),
        fallbackPackCapacityWh: Double? = nil,
        referenceTimestamp: TimeInterval = Date().timeIntervalSince1970,
        config: EcoSpeedAnalysisConfig = .default
    ) -> EcoSpeedAnalyticsReport {
        // 1. Time range filtering
        let timeFiltered: [EcoSpeedTripContribution]
        if let lookback = timeRange.lookbackSeconds {
            let cutoff = referenceTimestamp - lookback
            timeFiltered = contributions.filter {
                $0.startedAt >= cutoff && $0.startedAt <= referenceTimestamp + 3600.0
            }
        } else {
            timeFiltered = contributions
        }

        // Collect all distinct profiles present in this time window
        let availableProfiles = buildProfileDescriptors(from: timeFiltered)

        // 2. Apply explicit profile filter if provided
        let filtered: [EcoSpeedTripContribution]
        if profileFilter.isEmpty {
            filtered = timeFiltered
        } else {
            let wantSig = normalized(profileFilter.profileSignature)
            let wantVeh = normalized(profileFilter.vehicleName)
            let wantUUID = RideBatterySnapshotResolver.normalizedUUID(profileFilter.batteryDeviceUUID)
            let wantLabel = RideBatterySnapshotResolver.normalizedLabel(profileFilter.batteryProfileLabel)
            filtered = timeFiltered.filter { c in
                if let wantSig, c.profileSignature != wantSig { return false }
                if let wantVeh, c.vehicleName != wantVeh { return false }
                if let wantUUID, c.batteryDeviceUUID != wantUUID { return false }
                if let wantLabel, c.batteryProfileLabel != wantLabel { return false }
                return true
            }
        }

        guard !filtered.isEmpty else {
            return makeEmptyReport(
                timeRange: timeRange,
                appliedFilter: profileFilter,
                availableProfiles: availableProfiles,
                hasMixedProfiles: false,
                reason: .noTrips
            )
        }

        // 3. Enforce strict vehicle/battery profile isolation (never mix distinct profiles)
        let distinctSignatures = Set(filtered.map(\.profileSignature))
        if distinctSignatures.count > 1 {
            return makeEmptyReport(
                timeRange: timeRange,
                appliedFilter: profileFilter,
                availableProfiles: availableProfiles,
                hasMixedProfiles: true,
                reason: .mixedVehicleOrBatteryProfiles
            )
        }

        let resolvedProfile = buildProfileDescriptors(from: filtered).first
        let resolvedPackWh: Double? = {
            if let pWh = resolvedProfile?.packCapacityWh, pWh.isFinite, pWh > 100.0 {
                return pWh
            }
            if let fb = fallbackPackCapacityWh, fb.isFinite, fb > 100.0 {
                return fb
            }
            return nil
        }()

        // 4. Merge per-bin accumulators across all matching trips
        var mainAcc: [Int: EcoSpeedBinAccumulator] = [:]
        var upAcc: [Int: EcoSpeedBinAccumulator] = [:]
        var downAcc: [Int: EcoSpeedBinAccumulator] = [:]
        var anyElevInsufficient = false

        for c in filtered {
            if c.elevationQualityInsufficient { anyElevInsufficient = true }
            for (k, v) in c.flatOrUnclassifiedBins {
                var cur = mainAcc[k] ?? EcoSpeedBinAccumulator()
                cur.merge(v)
                mainAcc[k] = cur
            }
            for (k, v) in c.uphillBins {
                var cur = upAcc[k] ?? EcoSpeedBinAccumulator()
                cur.merge(v)
                upAcc[k] = cur
                if !config.preferFlatMainCurve {
                    var m = mainAcc[k] ?? EcoSpeedBinAccumulator()
                    m.merge(v)
                    mainAcc[k] = m
                }
            }
            for (k, v) in c.downhillBins {
                var cur = downAcc[k] ?? EcoSpeedBinAccumulator()
                cur.merge(v)
                downAcc[k] = cur
                if !config.preferFlatMainCurve {
                    var m = mainAcc[k] ?? EcoSpeedBinAccumulator()
                    m.merge(v)
                    mainAcc[k] = m
                }
            }
        }

        let mainBins = buildBinStats(from: mainAcc, packCapacityWh: resolvedPackWh, config: config)
        let uphillBins = buildBinStats(from: upAcc, packCapacityWh: resolvedPackWh, config: config)
        let downhillBins = buildBinStats(from: downAcc, packCapacityWh: resolvedPackWh, config: config)

        let totalDist = mainBins.reduce(0.0) { $0 + $1.effectiveDistanceKm }
        let totalDur = mainBins.reduce(0.0) { $0 + $1.effectiveDurationSec }
        let credible = mainBins.filter(\.isCredible)

        var notes: [String] = []
        if anyElevInsufficient {
            notes.append("部分或全部行程缺少可信海拔数据，未能按坡度过滤，结果包含未区分坡度的稳态巡航样本。")
        } else if config.preferFlatMainCurve {
            notes.append("主曲线基于平路稳态巡航样本统计，上下坡样本已单独保留。")
        }

        guard totalDist > 0.0, totalDur > 0.0 else {
            return EcoSpeedAnalyticsReport(
                timeRange: timeRange,
                appliedFilter: profileFilter,
                resolvedProfile: resolvedProfile,
                availableProfiles: availableProfiles,
                hasMixedProfiles: false,
                analyzedTripCount: filtered.count,
                totalSteadyDistanceKm: 0.0,
                totalSteadyDurationSec: 0.0,
                packCapacityWh: resolvedPackWh,
                elevationQualityInsufficient: anyElevInsufficient,
                bins: mainBins,
                uphillBins: uphillBins,
                downhillBins: downhillBins,
                optimalBin: nil,
                steepRiseBin: nil,
                overallConfidence: .insufficient,
                insufficientDataReason: .noSteadyStateSamples,
                notes: notes + [EcoSpeedInsufficientDataReason.noSteadyStateSamples.message]
            )
        }

        guard !credible.isEmpty else {
            return EcoSpeedAnalyticsReport(
                timeRange: timeRange,
                appliedFilter: profileFilter,
                resolvedProfile: resolvedProfile,
                availableProfiles: availableProfiles,
                hasMixedProfiles: false,
                analyzedTripCount: filtered.count,
                totalSteadyDistanceKm: totalDist,
                totalSteadyDurationSec: totalDur,
                packCapacityWh: resolvedPackWh,
                elevationQualityInsufficient: anyElevInsufficient,
                bins: mainBins,
                uphillBins: uphillBins,
                downhillBins: downhillBins,
                optimalBin: nil,
                steepRiseBin: nil,
                overallConfidence: .insufficient,
                insufficientDataReason: .insufficientCredibleBins,
                notes: notes + [EcoSpeedInsufficientDataReason.insufficientCredibleBins.message]
            )
        }

        // Optimal bin: lowest avgWhPerKm among credible bins (tie-break by higher confidence, then longer distance)
        let optimalBin = credible.min { a, b in
            let wa = a.avgWhPerKm ?? .infinity
            let wb = b.avgWhPerKm ?? .infinity
            if abs(wa - wb) > 1e-6 { return wa < wb }
            if a.confidence != b.confidence { return a.confidence > b.confidence }
            return a.effectiveDistanceKm > b.effectiveDistanceKm
        }

        // Steep-rise inflection bin: first credible bin above optimalBin whose Wh/km jumps steeply
        // compared to the immediately preceding credible bin.
        let steepRiseBin = detectSteepRiseBin(
            credibleBins: credible,
            optimalBin: optimalBin,
            config: config
        )

        let overallConfidence: EcoSpeedConfidence = {
            let highCount = credible.filter { $0.confidence == .high }.count
            let medOrHigher = credible.filter { $0.confidence >= .medium }.count
            if highCount >= 2 || (highCount >= 1 && totalDist >= 10.0) {
                return .high
            }
            if medOrHigher >= 2 || totalDist >= 3.0 {
                return .medium
            }
            return .low
        }()

        return EcoSpeedAnalyticsReport(
            timeRange: timeRange,
            appliedFilter: profileFilter,
            resolvedProfile: resolvedProfile,
            availableProfiles: availableProfiles,
            hasMixedProfiles: false,
            analyzedTripCount: filtered.count,
            totalSteadyDistanceKm: totalDist,
            totalSteadyDurationSec: totalDur,
            packCapacityWh: resolvedPackWh,
            elevationQualityInsufficient: anyElevInsufficient,
            bins: mainBins,
            uphillBins: uphillBins,
            downhillBins: downhillBins,
            optimalBin: optimalBin,
            steepRiseBin: steepRiseBin,
            overallConfidence: overallConfidence,
            insufficientDataReason: nil,
            notes: notes
        )
    }

    // MARK: - Private Helpers

    private static func buildContiguousPointSlices(trip: RecordedTrip) -> [[TripTrackPoint]] {
        let raw = trip.trackPoints
        guard !raw.isEmpty else { return [] }

        if let segments = trip.segments, segments.count > 1 {
            var slices: [[TripTrackPoint]] = []
            for seg in segments {
                let lo = max(0, min(raw.count, seg.pointStartIndex))
                let hi = max(lo, min(raw.count, lo + seg.pointCount))
                if hi > lo {
                    let clean = sanitizedOrdered(Array(raw[lo..<hi]))
                    if clean.count >= 2 { slices.append(clean) }
                }
            }
            if !slices.isEmpty { return slices }
        }
        let clean = sanitizedOrdered(raw)
        return clean.count >= 2 ? [clean] : []
    }

    private static func sanitizedOrdered(_ points: [TripTrackPoint]) -> [TripTrackPoint] {
        let sorted = points.filter { $0.timestamp.isFinite }.sorted { $0.timestamp < $1.timestamp }
        var unique: [TripTrackPoint] = []
        unique.reserveCapacity(sorted.count)
        var lastTs: TimeInterval?
        for p in sorted {
            if let prev = lastTs, p.timestamp <= prev { continue }
            lastTs = p.timestamp
            unique.append(p)
        }
        return unique
    }

    private static func buildBinStats(
        from accumulators: [Int: EcoSpeedBinAccumulator],
        packCapacityWh: Double?,
        config: EcoSpeedAnalysisConfig
    ) -> [EcoSpeedBinStat] {
        (0..<binCount).map { idx in
            let bounds = binBounds(forIndex: idx)
            let acc = accumulators[idx] ?? EcoSpeedBinAccumulator()
            let effWh: Double? = {
                if acc.netWh > 0.01 { return acc.netWh }
                if acc.dischargeWh > 0.01 { return acc.dischargeWh }
                return nil
            }()
            // Strict total-energy / total-distance ratio (NEVER mean of instantaneous Wh/km).
            let avgWhPerKm: Double? = (acc.distanceKm > 1e-6 && effWh != nil)
                ? (effWh! / acc.distanceKm)
                : nil

            let confidence: EcoSpeedConfidence
            if avgWhPerKm == nil
                || acc.distanceKm < config.lowConfidenceMinDistanceKm
                || acc.durationSec < config.lowConfidenceMinDurationSec {
                confidence = .insufficient
            } else if acc.distanceKm >= config.highConfidenceMinDistanceKm
                        && acc.durationSec >= config.highConfidenceMinDurationSec {
                confidence = .high
            } else if acc.distanceKm >= config.mediumConfidenceMinDistanceKm
                        && acc.durationSec >= config.mediumConfidenceMinDurationSec {
                confidence = .medium
            } else {
                confidence = .low
            }

            let sortedDist = acc.subSegmentWhPerKm.sorted()
            let p25 = percentile(sortedDist, p: 0.25)
            let med = percentile(sortedDist, p: 0.50)
            let p75 = percentile(sortedDist, p: 0.75)

            let estRange: Double?
            if confidence != .insufficient,
               let packWh = packCapacityWh, packWh.isFinite, packWh > 100.0,
               let avg = avgWhPerKm, avg > 1.0 {
                estRange = packWh / avg
            } else {
                estRange = nil
            }

            return EcoSpeedBinStat(
                binIndex: idx,
                minSpeedKmh: bounds.min,
                maxSpeedKmh: bounds.max,
                avgWhPerKm: avgWhPerKm,
                effectiveDistanceKm: acc.distanceKm,
                effectiveDurationSec: acc.durationSec,
                effectiveDischargeWh: acc.dischargeWh,
                effectiveRegenWh: acc.regenWh,
                effectiveNetWh: acc.netWh,
                sampleCount: acc.sampleCount,
                distributionSampleCount: sortedDist.count,
                p25WhPerKm: p25,
                medianWhPerKm: med,
                p75WhPerKm: p75,
                confidence: confidence,
                estimatedRangeKm: estRange
            )
        }
    }

    private static func detectSteepRiseBin(
        credibleBins: [EcoSpeedBinStat],
        optimalBin: EcoSpeedBinStat?,
        config: EcoSpeedAnalysisConfig
    ) -> EcoSpeedBinStat? {
        guard credibleBins.count >= 2 else { return nil }
        let sorted = credibleBins.sorted { $0.binIndex < $1.binIndex }
        let minAllowedIdx = optimalBin?.binIndex ?? sorted[0].binIndex

        var firstSteep: EcoSpeedBinStat?
        for i in 1..<sorted.count {
            let prev = sorted[i - 1]
            let curr = sorted[i]
            guard curr.binIndex > minAllowedIdx,
                  let wPrev = prev.avgWhPerKm, wPrev > 0.1,
                  let wCurr = curr.avgWhPerKm else {
                continue
            }
            let absJump = wCurr - wPrev
            let relJump = absJump / wPrev
            if absJump >= config.steepRiseMinAbsoluteJumpWhPerKm && relJump >= config.steepRiseRelativeJumpRatio {
                firstSteep = curr
                break
            }
        }
        return firstSteep
    }

    private static func percentile(_ sorted: [Double], p: Double) -> Double? {
        guard !sorted.isEmpty else { return nil }
        if sorted.count == 1 { return sorted[0] }
        let pos = min(1.0, max(0.0, p)) * Double(sorted.count - 1)
        let lo = Int(floor(pos))
        let hi = min(sorted.count - 1, lo + 1)
        let frac = pos - Double(lo)
        return sorted[lo] + (sorted[hi] - sorted[lo]) * frac
    }

    private static func buildProfileDescriptors(from contributions: [EcoSpeedTripContribution]) -> [EcoSpeedProfileDescriptor] {
        var grouped: [String: [EcoSpeedTripContribution]] = [:]
        for c in contributions {
            grouped[c.profileSignature, default: []].append(c)
        }
        return grouped.keys.sorted().compactMap { sig in
            guard let list = grouped[sig], let first = list.first else { return nil }
            let capWh = list.compactMap(\.packCapacityWh).first
            return EcoSpeedProfileDescriptor(
                signature: sig,
                vehicleName: first.vehicleName,
                batteryDeviceUUID: first.batteryDeviceUUID,
                batteryProfileLabel: first.batteryProfileLabel,
                packCapacityWh: capWh,
                tripCount: list.count
            )
        }
    }

    private static func makeEmptyReport(
        timeRange: EcoSpeedTimeRange,
        appliedFilter: EcoSpeedProfileFilter,
        availableProfiles: [EcoSpeedProfileDescriptor],
        hasMixedProfiles: Bool,
        reason: EcoSpeedInsufficientDataReason
    ) -> EcoSpeedAnalyticsReport {
        EcoSpeedAnalyticsReport(
            timeRange: timeRange,
            appliedFilter: appliedFilter,
            resolvedProfile: nil,
            availableProfiles: availableProfiles,
            hasMixedProfiles: hasMixedProfiles,
            analyzedTripCount: 0,
            totalSteadyDistanceKm: 0.0,
            totalSteadyDurationSec: 0.0,
            packCapacityWh: nil,
            elevationQualityInsufficient: false,
            bins: [],
            uphillBins: [],
            downhillBins: [],
            optimalBin: nil,
            steepRiseBin: nil,
            overallConfidence: .insufficient,
            insufficientDataReason: reason,
            notes: [reason.message]
        )
    }

    private static func normalized(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}
