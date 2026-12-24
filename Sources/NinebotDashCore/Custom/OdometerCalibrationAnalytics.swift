// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

import Foundation

// MARK: - DIST-01: Odometer Multiplier Calibration & Independent GPS Cross-Check

public enum OdometerCalibrationConstants {
    public static let minMultiplier: Double = 0.50
    public static let maxMultiplier: Double = 1.50
    public static let defaultMultiplier: Double = 1.00

    /// Ninebot vehicle trip odometer step resolution (100 m = 0.1 km).
    public static let vehicleOdoQuantizationStepKm: Double = 0.10
    /// Single-step odometer jump threshold considered abnormal and re-anchored without adding.
    public static let maxValidOdoStepJumpKm: Double = 2.00

    /// Independent GPS track filtering thresholds.
    public static let maxValidGpsStepDtSec: TimeInterval = 5.0
    public static let maxPlausibleGpsSpeedKmh: Double = 160.0
    public static let stationarySpeedThresholdKmh: Double = 2.0
    public static let stationaryJitterMaxMeters: Double = 8.0
    /// Minimum non-zero moving step (0.5 m) so continuous low-speed riding (e.g. 5–8 km/h @ 1 Hz) is never systematically dropped.
    public static let minMovingStepMeters: Double = 0.5
    /// Minimum GPS & paired coverage ratios required for full-trip diff credibility and suggestion gating.
    public static let minCoverageForFullTripDiff: Double = 0.80
    public static let minCoverageForHighCredibility: Double = 0.85
    public static let minCoverageForMediumCredibility: Double = 0.80

    /// Suggestion gating thresholds (accounts for 100 m quantization uncertainty).
    public static let minPairedGpsKmForSuggestion: Double = 3.0
    public static let minPairedOdoKmForSuggestion: Double = 2.5
    public static let minGpsCoverageRatioForSuggestion: Double = 0.80
    public static let minSuggestedMultiplier: Double = 0.70
    public static let maxSuggestedMultiplier: Double = 1.35
    public static let minSuggestionDeltaFromCurrent: Double = 0.015

    public static func clampMultiplier(_ value: Double) -> Double {
        guard value.isFinite else { return defaultMultiplier }
        return min(maxMultiplier, max(minMultiplier, value))
    }
}

public struct OdometerCalibrationConfig: Codable, Equatable, Sendable {
    public var followHallSpeedMultiplier: Bool
    public var independentMultiplier: Double

    public init(
        followHallSpeedMultiplier: Bool = true,
        independentMultiplier: Double = OdometerCalibrationConstants.defaultMultiplier
    ) {
        self.followHallSpeedMultiplier = followHallSpeedMultiplier
        self.independentMultiplier = OdometerCalibrationConstants.clampMultiplier(independentMultiplier)
    }

    public func effectiveMultiplier(hallSpeedMultiplier: Double) -> Double {
        if followHallSpeedMultiplier {
            return OdometerCalibrationConstants.clampMultiplier(hallSpeedMultiplier)
        }
        return OdometerCalibrationConstants.clampMultiplier(independentMultiplier)
    }
}

/// Immutable per-trip odometer snapshot stored in Sidecar metadata (zero mutation to RecordedTrip V1/V2 JSON schema).
/// Strictly stores raw vehicle odometer increment and the single applied multiplier locked at archive time.
public struct RideTripOdometerSnapshot: Codable, Equatable, Sendable {
    /// Raw valid Ninebot vehicle odometer increment accumulated during the trip (km, never pre-multiplied).
    public let rawVehicleOdoKm: Double?
    /// Multiplier locked for this trip at archive time (never re-applied on top of calibrated distance).
    public let appliedMultiplier: Double
    public let followHallMultiplierAtArchive: Bool
    /// Raw vehicle odometer increment accumulated strictly over GPS-valid paired intervals (km).
    public let pairedValidOdoKm: Double?
    /// Independent GPS distance accumulated strictly over the same BLE+GPS paired intervals (km).
    public let pairedValidGpsKm: Double?
    /// Duration (seconds) of paired BLE+GPS valid intervals.
    public let pairedValidDurationSec: Double?
    /// Count of distinct continuous paired BLE+GPS segments (each boundary adds up to 0.1 km quantization uncertainty).
    public let pairedSegmentCount: Int?
    /// True if user modified odometer multiplier mid-trip (disables suggestion generation for this trip).
    public let midTripMultiplierChanged: Bool
    /// Count of odometer resets (d < 0) or abnormal jumps (d >= 2 km) re-anchored during the trip.
    public let resetOrJumpCount: Int
    /// Count of vehicle BLE disconnects observed during the trip.
    public let bleDisconnectCount: Int
    /// DIST-10: Optional sidecar completeness evidence recorded during collection (nil on legacy V1/V2 records).
    public let hasLeadingUnpairedInterval: Bool?
    public let hasUnclosedTailInterval: Bool?
    public let pairedIntervalDisruptionCount: Int?
    public let unclosedTailGpsKm: Double?
    public let unclosedTailDurationSec: Double?

    public init(
        rawVehicleOdoKm: Double?,
        appliedMultiplier: Double = OdometerCalibrationConstants.defaultMultiplier,
        followHallMultiplierAtArchive: Bool = true,
        pairedValidOdoKm: Double? = nil,
        pairedValidGpsKm: Double? = nil,
        pairedValidDurationSec: Double? = nil,
        pairedSegmentCount: Int? = nil,
        midTripMultiplierChanged: Bool = false,
        resetOrJumpCount: Int = 0,
        bleDisconnectCount: Int = 0,
        hasLeadingUnpairedInterval: Bool? = nil,
        hasUnclosedTailInterval: Bool? = nil,
        pairedIntervalDisruptionCount: Int? = nil,
        unclosedTailGpsKm: Double? = nil,
        unclosedTailDurationSec: Double? = nil
    ) {
        self.rawVehicleOdoKm = (rawVehicleOdoKm.map { $0.isFinite && $0 >= 0 } == true) ? rawVehicleOdoKm : nil
        self.appliedMultiplier = OdometerCalibrationConstants.clampMultiplier(appliedMultiplier)
        self.followHallMultiplierAtArchive = followHallMultiplierAtArchive
        self.pairedValidOdoKm = (pairedValidOdoKm.map { $0.isFinite && $0 >= 0 } == true) ? pairedValidOdoKm : nil
        self.pairedValidGpsKm = (pairedValidGpsKm.map { $0.isFinite && $0 >= 0 } == true) ? pairedValidGpsKm : nil
        self.pairedValidDurationSec = (pairedValidDurationSec.map { $0.isFinite && $0 >= 0 } == true) ? pairedValidDurationSec : nil
        self.pairedSegmentCount = pairedSegmentCount.map { max(1, $0) }
        self.midTripMultiplierChanged = midTripMultiplierChanged
        self.resetOrJumpCount = max(0, resetOrJumpCount)
        self.bleDisconnectCount = max(0, bleDisconnectCount)
        self.hasLeadingUnpairedInterval = hasLeadingUnpairedInterval
        self.hasUnclosedTailInterval = hasUnclosedTailInterval
        self.pairedIntervalDisruptionCount = pairedIntervalDisruptionCount.map { max(0, $0) }
        self.unclosedTailGpsKm = (unclosedTailGpsKm.map { $0.isFinite && $0 >= 0 } == true) ? unclosedTailGpsKm : nil
        self.unclosedTailDurationSec = (unclosedTailDurationSec.map { $0.isFinite && $0 >= 0 } == true) ? unclosedTailDurationSec : nil
    }
}

public struct IndependentGpsDistanceResult: Codable, Equatable, Sendable {
    public let validDistanceKm: Double
    public let validDurationSec: Double
    public let totalSpanDurationSec: Double
    public let coverageRatio: Double
    public let validSegmentCount: Int
    public let rejectedDriftSegmentCount: Int
    public let rejectedStationarySegmentCount: Int
    public let gapCount: Int
}

public enum OdometerCrossCheckCredibility: String, Codable, Equatable, Sendable {
    case high
    case medium
    case low
    case unavailable

    public var displayLabel: String {
        switch self {
        case .high: return "高可信"
        case .medium: return "中可信"
        case .low: return "低可信"
        case .unavailable: return "不可用"
        }
    }
}

public enum OdometerCalibrationUnavailableReason: String, Codable, Equatable, Sendable {
    case missingOdometerSnapshot = "missing_odometer_snapshot"
    case insufficientOdometerDistance = "insufficient_odometer_distance"
    case insufficientGpsDistance = "insufficient_gps_distance"
    case lowGpsCoverage = "low_gps_coverage"
    case midTripMultiplierChanged = "mid_trip_multiplier_changed"

    public var displayText: String {
        switch self {
        case .missingOdometerSnapshot:
            return "历史记录缺少原车仪表里程快照，无法进行仪表里程校准对照"
        case .insufficientOdometerDistance:
            return "原车仪表有效里程不足（< 0.1 km），暂无法对照"
        case .insufficientGpsDistance:
            return "GPS 有效轨迹里程不足，暂无法交叉验证"
        case .lowGpsCoverage:
            return "GPS 有效覆盖率偏低，本次行程不生成建议倍率"
        case .midTripMultiplierChanged:
            return "本趟骑行中途修改过倍率，已跳过建议倍率计算"
        }
    }
}

public struct OdometerCalibrationReport: Codable, Equatable, Sendable {
    public let isAvailable: Bool
    public let unavailableReason: OdometerCalibrationUnavailableReason?
    public let credibility: OdometerCrossCheckCredibility

    public let rawVehicleOdoKm: Double?
    public let appliedMultiplier: Double?
    public let calibratedVehicleOdoKm: Double?
    public let independentGpsKm: Double
    public let recordedSummaryKm: Double

    /// Full-trip raw vehicle odometer minus GPS distance (nil when GPS coverage < 80% to prevent misleading diffs).
    public let rawDeltaVsGpsKm: Double?
    public let rawDeltaVsGpsPercent: Double?
    /// Full-trip calibrated vehicle odometer minus GPS distance (nil when GPS coverage < 80%).
    public let calibratedDeltaVsGpsKm: Double?
    public let calibratedDeltaVsGpsPercent: Double?

    /// Same-interval paired comparison (raw/calibrated paired odometer vs paired GPS) when full-trip coverage is partial.
    public let pairedRawDeltaVsGpsKm: Double?
    public let pairedRawDeltaVsGpsPercent: Double?
    public let pairedCalibratedDeltaVsGpsKm: Double?
    public let pairedCalibratedDeltaVsGpsPercent: Double?

    /// GPS valid duration / full trip effective duration (accounts for leading/trailing & mid-trip outages).
    public let gpsCoverageRatio: Double
    /// BLE+GPS simultaneous paired valid duration / full trip effective duration.
    public let pairedCoverageRatio: Double
    public let quantizationUncertaintyPercent: Double?

    public let pairedValidOdoKm: Double?
    public let pairedValidGpsKm: Double?
    public let suggestedMultiplier: Double?
    public let suggestionSkipReason: String?

    public let resetOrJumpCount: Int
    public let bleDisconnectCount: Int
    public let midTripMultiplierChanged: Bool
    public let notes: [String]
}

// MARK: - Analyzer

public enum OdometerCalibrationAnalyzer {

    /// Independently computes valid GPS trajectory distance directly from `trackPoints`
    /// without reusing `summary.distanceKm` (Hall/calibrated speed integrated distance).
    /// DIST-03 / DIST-04:
    /// - Deduplicates identical timestamps and ignores out-of-order fixes.
    /// - Preserves low-speed continuous motion (>= 0.5 m) while filtering stationary jitter.
    /// - Uses `totalTripDurationSec` (full trip effective duration, including leading/trailing GPS outages) as coverage denominator.
    public static func computeIndependentGpsDistance(
        trackPoints: [TripTrackPoint],
        totalTripDurationSec: TimeInterval? = nil
    ) -> IndependentGpsDistanceResult {
        let sorted = trackPoints
            .filter { $0.timestamp.isFinite }
            .sorted { $0.timestamp < $1.timestamp }

        let trackSpan = sorted.count >= 2
            ? max(0.0, (sorted.last?.timestamp ?? 0.0) - (sorted.first?.timestamp ?? 0.0))
            : 0.0
        let effectiveTotalDur: Double = {
            if let tripDur = totalTripDurationSec, tripDur.isFinite, tripDur > 0 {
                return max(tripDur, trackSpan)
            }
            return trackSpan
        }()

        guard sorted.count >= 2 else {
            return IndependentGpsDistanceResult(
                validDistanceKm: 0.0,
                validDurationSec: 0.0,
                totalSpanDurationSec: effectiveTotalDur,
                coverageRatio: 0.0,
                validSegmentCount: 0,
                rejectedDriftSegmentCount: 0,
                rejectedStationarySegmentCount: 0,
                gapCount: 0
            )
        }

        var totalMeters = 0.0
        var validDur = 0.0
        var validSegs = 0
        var driftSegs = 0
        var stationarySegs = 0
        var gaps = 0

        for i in 1..<sorted.count {
            let a = sorted[i - 1]
            let b = sorted[i]
            let dt = b.timestamp - a.timestamp
            guard dt > 1e-6 else { continue } // Ignore duplicate timestamps

            let aValid = TripGeoMath.isValidCoordinate(latitude: a.latitude, longitude: a.longitude)
            let bValid = TripGeoMath.isValidCoordinate(latitude: b.latitude, longitude: b.longitude)
            if !aValid || !bValid || dt > OdometerCalibrationConstants.maxValidGpsStepDtSec {
                gaps += 1
                continue
            }

            let stepMeters = TripGeoMath.haversineMeters(
                lat1: a.latitude, lon1: a.longitude,
                lat2: b.latitude, lon2: b.longitude
            )
            guard stepMeters.isFinite, stepMeters >= 0 else { continue }

            // Reject GPS drift / teleportation spikes (> 160 km/h)
            let impliedSpeedKmh = (stepMeters / dt) * 3.6
            if impliedSpeedKmh > OdometerCalibrationConstants.maxPlausibleGpsSpeedKmh {
                driftSegs += 1
                continue
            }

            // Valid GPS continuity for coverage accounting
            validDur += dt
            validSegs += 1

            // Filter stationary GPS jitter without dropping low-speed continuous riding (>= 2 km/h)
            // Guard against missing-speed sentinel (-1.0) so missing speed is never misclassified as stationary.
            let bothStationary = a.hasValidSpeed && b.hasValidSpeed
                && a.speedKmh < OdometerCalibrationConstants.stationarySpeedThresholdKmh
                && b.speedKmh < OdometerCalibrationConstants.stationarySpeedThresholdKmh
            if bothStationary && stepMeters < OdometerCalibrationConstants.stationaryJitterMaxMeters {
                stationarySegs += 1
                continue
            }
            if stepMeters < OdometerCalibrationConstants.minMovingStepMeters {
                stationarySegs += 1
                continue
            }

            totalMeters += stepMeters
        }

        let coverage = effectiveTotalDur > 1e-6 ? min(1.0, max(0.0, validDur / effectiveTotalDur)) : 0.0
        return IndependentGpsDistanceResult(
            validDistanceKm: totalMeters / 1000.0,
            validDurationSec: validDur,
            totalSpanDurationSec: effectiveTotalDur,
            coverageRatio: coverage,
            validSegmentCount: validSegs,
            rejectedDriftSegmentCount: driftSegs,
            rejectedStationarySegmentCount: stationarySegs,
            gapCount: gaps
        )
    }

    /// Evaluates odometer calibration comparison and quantization-aware multiplier suggestion for a single trip.
    /// Never mutates trip history and never re-applies multiplier on an already calibrated value.
    public static func analyze(
        trip: RecordedTrip,
        snapshot: RideTripOdometerSnapshot?,
        currentEffectiveMultiplier: Double
    ) -> OdometerCalibrationReport {
        let tripSpanDur = max(
            trip.summary.durationSec.isFinite ? max(0.0, trip.summary.durationSec) : 0.0,
            max(0.0, trip.summary.endedAt - trip.summary.startedAt)
        )
        let gps = computeIndependentGpsDistance(
            trackPoints: trip.trackPoints,
            totalTripDurationSec: tripSpanDur > 0 ? tripSpanDur : nil
        )
        let recordedKm = (trip.summary.distanceKm.isFinite && trip.summary.distanceKm >= 0) ? trip.summary.distanceKm : 0.0
        let currentMult = OdometerCalibrationConstants.clampMultiplier(currentEffectiveMultiplier)
        let denomDur = max(gps.totalSpanDurationSec, tripSpanDur)
        let pairedCov: Double = {
            guard let pDur = snapshot?.pairedValidDurationSec, pDur.isFinite, pDur > 0, denomDur > 1e-6 else {
                return 0.0
            }
            return min(1.0, max(0.0, pDur / denomDur))
        }()

        guard let snapshot, let rawOdo = snapshot.rawVehicleOdoKm else {
            return OdometerCalibrationReport(
                isAvailable: false,
                unavailableReason: .missingOdometerSnapshot,
                credibility: .unavailable,
                rawVehicleOdoKm: nil,
                appliedMultiplier: nil,
                calibratedVehicleOdoKm: nil,
                independentGpsKm: gps.validDistanceKm,
                recordedSummaryKm: recordedKm,
                rawDeltaVsGpsKm: nil,
                rawDeltaVsGpsPercent: nil,
                calibratedDeltaVsGpsKm: nil,
                calibratedDeltaVsGpsPercent: nil,
                pairedRawDeltaVsGpsKm: nil,
                pairedRawDeltaVsGpsPercent: nil,
                pairedCalibratedDeltaVsGpsKm: nil,
                pairedCalibratedDeltaVsGpsPercent: nil,
                gpsCoverageRatio: gps.coverageRatio,
                pairedCoverageRatio: pairedCov,
                quantizationUncertaintyPercent: nil,
                pairedValidOdoKm: nil,
                pairedValidGpsKm: nil,
                suggestedMultiplier: nil,
                suggestionSkipReason: OdometerCalibrationUnavailableReason.missingOdometerSnapshot.displayText,
                resetOrJumpCount: snapshot?.resetOrJumpCount ?? 0,
                bleDisconnectCount: snapshot?.bleDisconnectCount ?? 0,
                midTripMultiplierChanged: snapshot?.midTripMultiplierChanged ?? false,
                notes: [OdometerCalibrationUnavailableReason.missingOdometerSnapshot.displayText]
            )
        }

        let appliedMult = OdometerCalibrationConstants.clampMultiplier(snapshot.appliedMultiplier)
        let calibratedOdo = rawOdo * appliedMult

        if rawOdo < OdometerCalibrationConstants.vehicleOdoQuantizationStepKm {
            return OdometerCalibrationReport(
                isAvailable: false,
                unavailableReason: .insufficientOdometerDistance,
                credibility: .unavailable,
                rawVehicleOdoKm: rawOdo,
                appliedMultiplier: appliedMult,
                calibratedVehicleOdoKm: calibratedOdo,
                independentGpsKm: gps.validDistanceKm,
                recordedSummaryKm: recordedKm,
                rawDeltaVsGpsKm: nil,
                rawDeltaVsGpsPercent: nil,
                calibratedDeltaVsGpsKm: nil,
                calibratedDeltaVsGpsPercent: nil,
                pairedRawDeltaVsGpsKm: nil,
                pairedRawDeltaVsGpsPercent: nil,
                pairedCalibratedDeltaVsGpsKm: nil,
                pairedCalibratedDeltaVsGpsPercent: nil,
                gpsCoverageRatio: gps.coverageRatio,
                pairedCoverageRatio: pairedCov,
                quantizationUncertaintyPercent: nil,
                pairedValidOdoKm: snapshot.pairedValidOdoKm,
                pairedValidGpsKm: snapshot.pairedValidGpsKm,
                suggestedMultiplier: nil,
                suggestionSkipReason: OdometerCalibrationUnavailableReason.insufficientOdometerDistance.displayText,
                resetOrJumpCount: snapshot.resetOrJumpCount,
                bleDisconnectCount: snapshot.bleDisconnectCount,
                midTripMultiplierChanged: snapshot.midTripMultiplierChanged,
                notes: [OdometerCalibrationUnavailableReason.insufficientOdometerDistance.displayText]
            )
        }

        let segmentCount = max(1, snapshot.pairedSegmentCount ?? (1 + snapshot.bleDisconnectCount + snapshot.resetOrJumpCount))
        let cumulativeQuantStepKm = OdometerCalibrationConstants.vehicleOdoQuantizationStepKm * Double(segmentCount)
        let quantPct = min(100.0, (cumulativeQuantStepKm / rawOdo) * 100.0)

        // DIST-04 / DIST-06 / DIST-08: 80% GPS & paired coverage is only a necessary condition for full-trip diff.
        // Never substitute GPS coverage when `pairedValidDurationSec` is missing (missing paired duration => 0% paired coverage),
        // and require actual full-trip interval completeness so odometer loss/re-anchor or GPS gaps never show false full-trip diffs.
        let effectivePairedCov = pairedCov
        let pairedOdo = snapshot.pairedValidOdoKm
        let pairedGps = snapshot.pairedValidGpsKm
        let hasPairedDiff = (pairedOdo ?? 0) >= 0.3 && (pairedGps ?? 0) >= 0.3

        // DIST-08 / DIST-10: Do NOT infer full-trip interval completeness from loose distance tolerances (e.g. 0.12 km).
        // Require explicit collection-time completeness evidence when present AND tight paired-vs-raw/GPS alignment
        // (100 m quantization affects `rawOdo vs gps`, NOT `rawOdo vs pairedOdo` or `gps vs pairedGps` beyond ~1s async lag).
        let isFullTripIntervalComplete: Bool = {
            guard snapshot.bleDisconnectCount == 0,
                  snapshot.resetOrJumpCount == 0,
                  gps.gapCount == 0,
                  gps.rejectedDriftSegmentCount == 0,
                  segmentCount == 1,
                  snapshot.hasLeadingUnpairedInterval != true,
                  snapshot.hasUnclosedTailInterval != true,
                  (snapshot.pairedIntervalDisruptionCount ?? 0) == 0,
                  let pOdo = pairedOdo,
                  let pGps = pairedGps else {
                return false
            }
            if let unclosedKm = snapshot.unclosedTailGpsKm, unclosedKm >= 0.03 {
                return false
            }
            if let unclosedSec = snapshot.unclosedTailDurationSec, unclosedSec >= 3.0 {
                return false
            }
            if let pairedDur = snapshot.pairedValidDurationSec,
               gps.validDurationSec > 0,
               (gps.validDurationSec - pairedDur) >= 3.0 {
                return false
            }
            // Normal 1 Hz GPS vs 10 Hz BLE async boundary is at most ~1-2 s (~0.025 km at 45 km/h),
            // whereas any real unclosed tail (e.g. 10s / 0.10 km stall) or unpaired raw odometer step (>0) breaks completeness.
            let maxAsyncBoundaryGpsKm = 0.025
            let maxUnpairedRawOdoKm = 0.001
            return abs(gps.validDistanceKm - pGps) <= maxAsyncBoundaryGpsKm
                && abs(rawOdo - pOdo) <= maxUnpairedRawOdoKm
        }()

        let allowFullTripDiff = gps.validDistanceKm >= 0.2
            && gps.coverageRatio >= OdometerCalibrationConstants.minCoverageForFullTripDiff
            && effectivePairedCov >= OdometerCalibrationConstants.minCoverageForFullTripDiff
            && hasPairedDiff
            && isFullTripIntervalComplete
        let rawDeltaKm: Double? = allowFullTripDiff ? (rawOdo - gps.validDistanceKm) : nil
        let rawDeltaPct: Double? = allowFullTripDiff ? ((rawOdo - gps.validDistanceKm) / gps.validDistanceKm) * 100.0 : nil
        let calDeltaKm: Double? = allowFullTripDiff ? (calibratedOdo - gps.validDistanceKm) : nil
        let calDeltaPct: Double? = allowFullTripDiff ? ((calibratedOdo - gps.validDistanceKm) / gps.validDistanceKm) * 100.0 : nil

        // Same-interval paired comparison (strictly within simultaneously valid BLE+GPS windows)
        let pairedRawDeltaKm: Double? = hasPairedDiff ? (pairedOdo! - pairedGps!) : nil
        let pairedRawDeltaPct: Double? = hasPairedDiff ? ((pairedOdo! - pairedGps!) / pairedGps!) * 100.0 : nil
        let pairedCalOdo: Double? = pairedOdo.map { $0 * appliedMult }
        let pairedCalDeltaKm: Double? = hasPairedDiff ? (pairedCalOdo! - pairedGps!) : nil
        let pairedCalDeltaPct: Double? = hasPairedDiff ? ((pairedCalOdo! - pairedGps!) / pairedGps!) * 100.0 : nil

        // Unified credibility classification (DIST-08): < 80% GPS or paired coverage MUST NOT be marked medium or high.
        let credibility: OdometerCrossCheckCredibility
        if !hasPairedDiff {
            credibility = .unavailable
        } else if gps.coverageRatio < OdometerCalibrationConstants.minCoverageForMediumCredibility
            || effectivePairedCov < OdometerCalibrationConstants.minCoverageForMediumCredibility {
            credibility = .low
        } else if gps.coverageRatio >= OdometerCalibrationConstants.minCoverageForHighCredibility
            && effectivePairedCov >= OdometerCalibrationConstants.minCoverageForHighCredibility
            && (pairedGps ?? 0) >= OdometerCalibrationConstants.minPairedGpsKmForSuggestion
            && snapshot.resetOrJumpCount == 0
            && snapshot.bleDisconnectCount == 0 {
            credibility = .high
        } else {
            credibility = .medium
        }

        // Suggestion calculation strictly using same valid paired interval (pairedGps / pairedOdo),
        // decoupled from `allowFullTripDiff` so partial-missing trips with sufficient paired distance & >=80% coverage still work.
        var suggested: Double? = nil
        var skipReason: String? = nil

        if snapshot.midTripMultiplierChanged {
            skipReason = OdometerCalibrationUnavailableReason.midTripMultiplierChanged.displayText
        } else if !hasPairedDiff {
            skipReason = "缺少有效 BLE+GPS 同区间配对数据，暂无法计算建议倍率"
        } else if gps.coverageRatio < OdometerCalibrationConstants.minGpsCoverageRatioForSuggestion
            || effectivePairedCov < OdometerCalibrationConstants.minGpsCoverageRatioForSuggestion {
            skipReason = OdometerCalibrationUnavailableReason.lowGpsCoverage.displayText
        } else if let pOdo = pairedOdo, let pGps = pairedGps,
                  pOdo >= OdometerCalibrationConstants.minPairedOdoKmForSuggestion,
                  pGps >= OdometerCalibrationConstants.minPairedGpsKmForSuggestion {
            let ratio = pGps / pOdo
            let quantThresholdRatio = cumulativeQuantStepKm / pOdo
            let requiredDelta = max(OdometerCalibrationConstants.minSuggestionDeltaFromCurrent, quantThresholdRatio)
            if ratio < OdometerCalibrationConstants.minSuggestedMultiplier || ratio > OdometerCalibrationConstants.maxSuggestedMultiplier {
                skipReason = "计算倍率超出合理范围 (0.70–1.35)，已拦截异常建议"
            } else if abs(ratio - currentMult) < requiredDelta {
                skipReason = "当前倍率偏差在 100m 累计量化误差范围内，无需调整"
            } else {
                suggested = (ratio * 1000.0).rounded() / 1000.0
            }
        } else {
            skipReason = "有效配对里程不足（需同步有效 GPS ≥ 3.0 km 且仪表 ≥ 2.5 km）"
        }

        var notes: [String] = []
        notes.append(String(format: "原车仪表 100m 步进累计量化不确定度约 ±%.1f%%（%d 段）", quantPct, segmentCount))
        if !allowFullTripDiff {
            if !hasPairedDiff {
                notes.append("缺少同有效区间 BLE+GPS 配对数据，已隐藏偏差对比与建议倍率")
            } else if gps.coverageRatio < OdometerCalibrationConstants.minCoverageForFullTripDiff {
                notes.append(String(format: "GPS 覆盖率不足（%.0f%% < 80%%），已隐藏全程偏差对比，仅保留同有效区间局部对照", gps.coverageRatio * 100.0))
            } else if effectivePairedCov < OdometerCalibrationConstants.minCoverageForFullTripDiff {
                notes.append(String(format: "原车仪表/配对覆盖率不足（%.0f%% < 80%%），已隐藏全程偏差对比，仅保留同有效区间局部对照", effectivePairedCov * 100.0))
            } else if !isFullTripIntervalComplete {
                notes.append("行程存在仪表缺失、重锚或 GPS 中断，全程累计区间不一致，已隐藏全程偏差并改用同有效区间局部对照")
            }
        }
        if gps.rejectedDriftSegmentCount > 0 {
            notes.append("已过滤 \(gps.rejectedDriftSegmentCount) 处 GPS 漂移跳变段")
        }
        if gps.gapCount > 0 {
            notes.append("存在 \(gps.gapCount) 处定位缺失/隧道断连段")
        }
        if snapshot.bleDisconnectCount > 0 {
            notes.append("本趟发生 \(snapshot.bleDisconnectCount) 次原车 BLE 断连，重连段已重新锚定")
        }
        if snapshot.resetOrJumpCount > 0 {
            notes.append("本趟检测到 \(snapshot.resetOrJumpCount) 次仪表里程清零或异常跳变，已跳过异常增量")
        }
        if snapshot.midTripMultiplierChanged {
            notes.append("本趟中途调整过倍率，已关闭建议倍率生成")
        }

        return OdometerCalibrationReport(
            isAvailable: true,
            unavailableReason: nil,
            credibility: credibility,
            rawVehicleOdoKm: rawOdo,
            appliedMultiplier: appliedMult,
            calibratedVehicleOdoKm: calibratedOdo,
            independentGpsKm: gps.validDistanceKm,
            recordedSummaryKm: recordedKm,
            rawDeltaVsGpsKm: rawDeltaKm,
            rawDeltaVsGpsPercent: rawDeltaPct,
            calibratedDeltaVsGpsKm: calDeltaKm,
            calibratedDeltaVsGpsPercent: calDeltaPct,
            pairedRawDeltaVsGpsKm: pairedRawDeltaKm,
            pairedRawDeltaVsGpsPercent: pairedRawDeltaPct,
            pairedCalibratedDeltaVsGpsKm: pairedCalDeltaKm,
            pairedCalibratedDeltaVsGpsPercent: pairedCalDeltaPct,
            gpsCoverageRatio: gps.coverageRatio,
            pairedCoverageRatio: effectivePairedCov,
            quantizationUncertaintyPercent: quantPct,
            pairedValidOdoKm: pairedOdo,
            pairedValidGpsKm: pairedGps,
            suggestedMultiplier: suggested,
            suggestionSkipReason: skipReason,
            resetOrJumpCount: snapshot.resetOrJumpCount,
            bleDisconnectCount: snapshot.bleDisconnectCount,
            midTripMultiplierChanged: snapshot.midTripMultiplierChanged,
            notes: notes
        )
    }
}
