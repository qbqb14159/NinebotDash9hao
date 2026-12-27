// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

import Foundation

// MARK: - Custom Range Selection Models

/// Normalized selection window on a `RecordedTrip`.
public struct TripRangeSelection: Codable, Equatable, Sendable {
    public let startTimestamp: TimeInterval
    public let endTimestamp: TimeInterval
    /// Inclusive lower/upper indices in the trip's deduplicated chronologically sorted track points (`-1` when empty).
    public let startIndex: Int
    public let endIndex: Int
    public let wasSwapped: Bool
    public let wasClamped: Bool
    public let isInterpolatedStart: Bool
    public let isInterpolatedEnd: Bool

    public init(
        startTimestamp: TimeInterval,
        endTimestamp: TimeInterval,
        startIndex: Int,
        endIndex: Int,
        wasSwapped: Bool = false,
        wasClamped: Bool = false,
        isInterpolatedStart: Bool = false,
        isInterpolatedEnd: Bool = false
    ) {
        self.startTimestamp = startTimestamp
        self.endTimestamp = endTimestamp
        self.startIndex = startIndex
        self.endIndex = endIndex
        self.wasSwapped = wasSwapped
        self.wasClamped = wasClamped
        self.isInterpolatedStart = isInterpolatedStart
        self.isInterpolatedEnd = isInterpolatedEnd
    }
}

/// Fast O(log N) preview snapshot produced from `TripRangePrefixIndex` for 60fps range-slider scrubbing.
public struct TripRangeQuickPreview: Codable, Equatable, Sendable {
    public let selection: TripRangeSelection
    public let elapsedDurationSec: TimeInterval
    public let distanceKm: Double
    public let avgSpeedKmh: Double
    public let consumedWh: Double
    public let regenWh: Double
    public let netWh: Double
    public let avgWhPerKm: Double?
    public let pointCount: Int
    public let gapCount: Int
    public let crossesSegmentBoundary: Bool

    public init(
        selection: TripRangeSelection,
        elapsedDurationSec: TimeInterval,
        distanceKm: Double,
        avgSpeedKmh: Double,
        consumedWh: Double,
        regenWh: Double,
        netWh: Double,
        avgWhPerKm: Double?,
        pointCount: Int,
        gapCount: Int,
        crossesSegmentBoundary: Bool
    ) {
        self.selection = selection
        self.elapsedDurationSec = elapsedDurationSec
        self.distanceKm = distanceKm
        self.avgSpeedKmh = avgSpeedKmh
        self.consumedWh = consumedWh
        self.regenWh = regenWh
        self.netWh = netWh
        self.avgWhPerKm = avgWhPerKm
        self.pointCount = pointCount
        self.gapCount = gapCount
        self.crossesSegmentBoundary = crossesSegmentBoundary
    }
}

/// Data quality summary scoped strictly to the selected sub-range.
public struct TripRangeDataQualitySummary: Codable, Equatable, Sendable {
    public let grade: RideDataQualityGrade
    public let pointCount: Int
    public let validGpsRatio: Double
    public let powerCoverageRatio: Double
    public let voltageCoverageRatio: Double
    public let currentCoverageRatio: Double
    public let gapCount: Int
    public let crossesSegmentBoundary: Bool
    public let segmentCount: Int
    public let notes: [String]

    public init(
        grade: RideDataQualityGrade,
        pointCount: Int,
        validGpsRatio: Double,
        powerCoverageRatio: Double,
        voltageCoverageRatio: Double,
        currentCoverageRatio: Double,
        gapCount: Int,
        crossesSegmentBoundary: Bool,
        segmentCount: Int,
        notes: [String]
    ) {
        self.grade = grade
        self.pointCount = pointCount
        self.validGpsRatio = validGpsRatio
        self.powerCoverageRatio = powerCoverageRatio
        self.voltageCoverageRatio = voltageCoverageRatio
        self.currentCoverageRatio = currentCoverageRatio
        self.gapCount = gapCount
        self.crossesSegmentBoundary = crossesSegmentBoundary
        self.segmentCount = segmentCount
        self.notes = notes
    }
}

/// Complete, read-only custom range analysis report strictly reusing `TripMetricsRecomputer`
/// and existing ride analytics engines.
public struct TripRangeAnalysisReport: Codable, Equatable, Sendable {
    public let tripId: String
    public let selection: TripRangeSelection

    // Time
    public let startTimestamp: TimeInterval
    public let endTimestamp: TimeInterval
    public let elapsedDurationSec: TimeInterval
    public let movingDurationSec: TimeInterval
    public let inSegmentStopDurationSec: TimeInterval
    public let betweenSegmentStopDurationSec: TimeInterval
    public let totalStopDurationSec: TimeInterval

    // Distance & speed
    public let distanceKm: Double
    public let avgSpeedKmh: Double
    public let movingAvgSpeedKmh: Double?
    public let maxSpeedKmh: Double

    // Elevation
    public let elevationGainMeters: Double?
    public let elevationLossMeters: Double?
    /// Net effective grade (%) = (endAlt - startAlt) / (distanceKm * 1000) * 100.
    /// Computed ONLY when altitude is valid and distance meets threshold; otherwise `nil`.
    public let effectiveGradePercent: Double?

    // Power & energy (strictly aligned with `TripMetricsRecomputer`)
    public let avgPowerWatts: Double?
    public let avgDischargePowerWatts: Double?
    public let peakDischargePowerWatts: Double
    public let peakRegenPowerWatts: Double
    public let consumedWh: Double
    public let regenWh: Double
    public let netWh: Double
    public let avgWhPerKm: Double?

    // Battery & electrical
    public let startSocPercent: Int?
    public let endSocPercent: Int?
    public let socDeltaPercent: Int?
    public let startVoltageV: Double?
    public let endVoltageV: Double?
    public let minVoltageV: Double?
    public let avgVoltageV: Double?
    /// `startVoltageV - endVoltageV` (positive = voltage dropped).
    public let voltageDropV: Double?
    /// Maximum sag from start/peak voltage to minimum voltage within the range (`maxV - minV`).
    public let maxVoltageDropV: Double?
    public let avgDischargeCurrentA: Double?
    public let peakDischargeCurrentA: Double?
    public let peakChargeCurrentA: Double?
    public let maxCellDeltaMv: Int?

    // Temperature (`TripTrackPoint` carries no per-point battery temperature; strictly `nil` — never fabricated)
    public let startBatteryTempC: Double?
    public let endBatteryTempC: Double?
    public let batteryTempDeltaC: Double?

    // Events, markers & data quality
    public let timelineEvents: [RideTimelineEvent]
    public let manualMarkers: [TripManualMarker]
    public let dataQuality: TripRangeDataQualitySummary
}

// MARK: - Normalized Track & Segment Representation

private struct NormalizedTrackData: Sendable {
    let points: [TripTrackPoint]
    /// Segment identifier for each point in `points` (monotonically non-decreasing, 0-based).
    let segmentIds: [Int]
    /// Source trip ID per segment index, if available.
    let segmentSourceIds: [String?]
    let hasExplicitMultipleSegments: Bool
}

// MARK: - O(log N) Prefix Sum Index for 60fps Dragging

/// Precomputed prefix-sum index over a trip's deduplicated sorted track points.
/// Mirrors `TripMetricsRecomputer`'s exact distance, energy (±15W deadband), gap (`> maxContinuousGapSec`),
/// and explicit `RecordedTrip.segments` boundary rules so `quickPreview` runs in O(log N) with high accuracy.
public struct TripRangePrefixIndex: Sendable {
    public let tripId: String
    public let pointCount: Int
    public let minTimestamp: TimeInterval
    public let maxTimestamp: TimeInterval

    private let timestamps: [TimeInterval]
    private let segmentIds: [Int]
    private let prefixDistanceKm: [Double]
    private let prefixConsumedWh: [Double]
    private let prefixRegenWh: [Double]
    private let prefixGapCount: [Int]
    /// For each edge `i -> i+1` (`count == max(0, pointCount - 1)`): whether edge is continuous
    /// (`dt <= maxContinuousGapSec` and same explicit segment).
    private let edgeContinuous: [Bool]
    private let maxContinuousGapSec: TimeInterval

    public init(trip: RecordedTrip, maxContinuousGapSec: TimeInterval = RideAnalyticsThresholds.default.maxContinuousGapSec) {
        self.tripId = trip.id
        self.maxContinuousGapSec = max(0.5, maxContinuousGapSec)
        let norm = TripRangeSelectionEngine.normalizeTrack(trip)
        let pts = norm.points
        self.pointCount = pts.count
        self.timestamps = pts.map(\.timestamp)
        self.segmentIds = norm.segmentIds
        self.minTimestamp = pts.first?.timestamp ?? trip.summary.startedAt
        self.maxTimestamp = pts.last?.timestamp ?? trip.summary.endedAt

        var pDist = [Double](repeating: 0.0, count: pts.count)
        var pCons = [Double](repeating: 0.0, count: pts.count)
        var pRegen = [Double](repeating: 0.0, count: pts.count)
        var pGap = [Int](repeating: 0, count: pts.count)
        var eCont = [Bool](repeating: false, count: max(0, pts.count - 1))

        if pts.count >= 2 {
            for i in 1..<pts.count {
                let prev = pts[i - 1]
                let curr = pts[i]
                let dt = curr.timestamp - prev.timestamp
                let sameSeg = norm.segmentIds[i] == norm.segmentIds[i - 1]
                let isCont = sameSeg && dt > 0 && dt <= self.maxContinuousGapSec
                eCont[i - 1] = isCont

                var stepDist = 0.0
                var stepCons = 0.0
                var stepRegen = 0.0
                var stepGap = 0

                if isCont {
                    if prev.hasValidSpeed && curr.hasValidSpeed {
                        stepDist = max(0.0, 0.5 * (prev.speedKmh + curr.speedKmh) / 3600.0 * dt)
                    } else if prev.hasValidCoordinate && curr.hasValidCoordinate {
                        let stepM = TripGeoMath.haversineMeters(
                            lat1: prev.latitude, lon1: prev.longitude,
                            lat2: curr.latitude, lon2: curr.longitude
                        )
                        if stepM.isFinite && (stepM / dt) * 3.6 <= 160.0 {
                            stepDist = stepM / 1000.0
                        }
                    }

                    if let p1 = prev.powerWatts, let p2 = curr.powerWatts, p1.isFinite, p2.isFinite {
                        let avgP = 0.5 * (p1 + p2)
                        if abs(avgP) >= 15.0 {
                            let wh = abs(avgP) * dt / 3600.0
                            if avgP > 0 { stepCons = wh } else { stepRegen = wh }
                        }
                    }
                } else {
                    if sameSeg && dt > self.maxContinuousGapSec {
                        stepGap = 1
                    }
                }

                pDist[i] = pDist[i - 1] + stepDist
                pCons[i] = pCons[i - 1] + stepCons
                pRegen[i] = pRegen[i - 1] + stepRegen
                pGap[i] = pGap[i - 1] + stepGap
            }
        }

        self.prefixDistanceKm = pDist
        self.prefixConsumedWh = pCons
        self.prefixRegenWh = pRegen
        self.prefixGapCount = pGap
        self.edgeContinuous = eCont
    }

    /// O(log N) range preview using binary search + prefix sums with safe continuous-edge fractional interpolation.
    /// Never interpolates across telemetry gaps or explicit segment boundaries.
    public func quickPreview(
        startTimestamp rawStart: TimeInterval,
        endTimestamp rawEnd: TimeInterval
    ) -> TripRangeQuickPreview {
        guard pointCount > 0 else {
            let sel = TripRangeSelection(
                startTimestamp: minTimestamp,
                endTimestamp: maxTimestamp,
                startIndex: -1,
                endIndex: -1
            )
            return TripRangeQuickPreview(
                selection: sel,
                elapsedDurationSec: 0.0,
                distanceKm: 0.0,
                avgSpeedKmh: 0.0,
                consumedWh: 0.0,
                regenWh: 0.0,
                netWh: 0.0,
                avgWhPerKm: nil,
                pointCount: 0,
                gapCount: 0,
                crossesSegmentBoundary: false
            )
        }

        let normSel = normalizeBounds(rawStart: rawStart, rawEnd: rawEnd)
        let sT = normSel.startTimestamp
        let eT = normSel.endTimestamp

        if pointCount == 1 || eT <= sT {
            let idx = lowerBound(sT)
            let clampedIdx = min(pointCount - 1, max(0, idx))
            let sel = TripRangeSelection(
                startTimestamp: sT,
                endTimestamp: eT,
                startIndex: clampedIdx,
                endIndex: clampedIdx,
                wasSwapped: normSel.wasSwapped,
                wasClamped: normSel.wasClamped
            )
            return TripRangeQuickPreview(
                selection: sel,
                elapsedDurationSec: max(0.0, eT - sT),
                distanceKm: 0.0,
                avgSpeedKmh: 0.0,
                consumedWh: 0.0,
                regenWh: 0.0,
                netWh: 0.0,
                avgWhPerKm: nil,
                pointCount: 1,
                gapCount: 0,
                crossesSegmentBoundary: false
            )
        }

        let startSample = prefixValues(at: sT, isStartBoundary: true)
        let endSample = prefixValues(at: eT, isStartBoundary: false)

        let distKm = max(0.0, endSample.dist - startSample.dist)
        let consWh = max(0.0, endSample.cons - startSample.cons)
        let regenWh = max(0.0, endSample.regen - startSample.regen)
        let netWh = max(0.0, consWh - regenWh)

        let effectiveStartIdx = min(pointCount - 1, max(0, startSample.anchorIndex))
        let effectiveEndIdx = min(pointCount - 1, max(effectiveStartIdx, endSample.anchorIndex))
        let gaps = max(0, prefixGapCount[effectiveEndIdx] - prefixGapCount[effectiveStartIdx])
        let crossesSeg = segmentIds[effectiveEndIdx] != segmentIds[effectiveStartIdx]

        let elapsed = max(0.0, eT - sT)
        let avgSpd = elapsed > 0 ? (distKm / (elapsed / 3600.0)) : 0.0
        let avgWhPerKm: Double? = distKm >= 0.05
            ? (netWh > 0.01 ? (netWh / distKm) : (consWh > 0.01 ? (consWh / distKm) : nil))
            : nil

        // Count discrete track points strictly inside [sT, eT]
        let firstInside = lowerBound(sT)
        let firstAfter = upperBound(eT)
        let discreteCount = max(0, firstAfter - firstInside)
        let totalPts = discreteCount + (startSample.interpolated ? 1 : 0) + (endSample.interpolated ? 1 : 0)

        let sel = TripRangeSelection(
            startTimestamp: sT,
            endTimestamp: eT,
            startIndex: effectiveStartIdx,
            endIndex: effectiveEndIdx,
            wasSwapped: normSel.wasSwapped,
            wasClamped: normSel.wasClamped,
            isInterpolatedStart: startSample.interpolated,
            isInterpolatedEnd: endSample.interpolated
        )

        return TripRangeQuickPreview(
            selection: sel,
            elapsedDurationSec: elapsed,
            distanceKm: distKm,
            avgSpeedKmh: avgSpd,
            consumedWh: consWh,
            regenWh: regenWh,
            netWh: netWh,
            avgWhPerKm: avgWhPerKm,
            pointCount: totalPts,
            gapCount: gaps,
            crossesSegmentBoundary: crossesSeg
        )
    }

    // MARK: - Binary Search & Fractional Prefix Evaluation

    private func normalizeBounds(
        rawStart: TimeInterval,
        rawEnd: TimeInterval
    ) -> (startTimestamp: TimeInterval, endTimestamp: TimeInterval, wasSwapped: Bool, wasClamped: Bool) {
        var s = rawStart.isFinite ? rawStart : minTimestamp
        var e = rawEnd.isFinite ? rawEnd : maxTimestamp
        var swapped = false
        if s > e {
            swap(&s, &e)
            swapped = true
        }
        let clampedS = min(maxTimestamp, max(minTimestamp, s))
        let clampedE = min(maxTimestamp, max(minTimestamp, e))
        let clamped = abs(clampedS - s) > 1e-9 || abs(clampedE - e) > 1e-9
        return (clampedS, clampedE, swapped, clamped)
    }

    private func prefixValues(
        at t: TimeInterval,
        isStartBoundary: Bool
    ) -> (dist: Double, cons: Double, regen: Double, anchorIndex: Int, interpolated: Bool) {
        let idx = lowerBound(t)
        if idx <= 0 {
            return (prefixDistanceKm[0], prefixConsumedWh[0], prefixRegenWh[0], 0, false)
        }
        if idx >= pointCount {
            let last = pointCount - 1
            return (prefixDistanceKm[last], prefixConsumedWh[last], prefixRegenWh[last], last, false)
        }
        if abs(timestamps[idx] - t) <= 1e-9 {
            return (prefixDistanceKm[idx], prefixConsumedWh[idx], prefixRegenWh[idx], idx, false)
        }
        let left = idx - 1
        let right = idx
        if edgeContinuous[left] {
            let span = timestamps[right] - timestamps[left]
            let frac = span > 0 ? min(1.0, max(0.0, (t - timestamps[left]) / span)) : 0.0
            let dist = prefixDistanceKm[left] + (prefixDistanceKm[right] - prefixDistanceKm[left]) * frac
            let cons = prefixConsumedWh[left] + (prefixConsumedWh[right] - prefixConsumedWh[left]) * frac
            let regen = prefixRegenWh[left] + (prefixRegenWh[right] - prefixRegenWh[left]) * frac
            return (dist, cons, regen, isStartBoundary ? left : right, true)
        } else {
            // Non-continuous gap or segment boundary: never interpolate across the break!
            // Both `prefix[left]` and `prefix[right]` have identical distance/energy (0 added on break).
            let snapIdx = isStartBoundary ? right : left
            return (prefixDistanceKm[snapIdx], prefixConsumedWh[snapIdx], prefixRegenWh[snapIdx], snapIdx, false)
        }
    }

    /// First index `i` with `timestamps[i] >= target`.
    private func lowerBound(_ target: TimeInterval) -> Int {
        var lo = 0
        var hi = pointCount
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if timestamps[mid] < target {
                lo = mid + 1
            } else {
                hi = mid
            }
        }
        return lo
    }

    /// First index `i` with `timestamps[i] > target`.
    private func upperBound(_ target: TimeInterval) -> Int {
        var lo = 0
        var hi = pointCount
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if timestamps[mid] <= target {
                lo = mid + 1
            } else {
                hi = mid
            }
        }
        return lo
    }
}

// MARK: - Custom Range Selection Engine

/// Read-only custom range analysis engine strictly reusing `TripMetricsRecomputer.recompute(...)`
/// and existing ride analytics engines (`RideDataQualityAnalyzer`, `RideBatteryAnalyzer`,
/// `RidePowerEnergyAnalyzer`, `RideBehaviorAnalyzer`, `RideProAnalyzer`, `RideEventTimelineBuilder`).
public enum TripRangeSelectionEngine {
    public static let minDistanceForGradeKm: Double = 0.05

    /// Builds a reusable O(log N) prefix index for 60fps range scrubbing on long trips.
    public static func buildPrefixIndex(
        for trip: RecordedTrip,
        maxContinuousGapSec: TimeInterval = RideAnalyticsThresholds.default.maxContinuousGapSec
    ) -> TripRangePrefixIndex {
        TripRangePrefixIndex(trip: trip, maxContinuousGapSec: maxContinuousGapSec)
    }

    /// Convenience one-shot quick preview (for repeated slider drags, prefer caching `buildPrefixIndex(for:)`).
    public static func quickPreview(
        trip: RecordedTrip,
        startTimestamp: TimeInterval,
        endTimestamp: TimeInterval
    ) -> TripRangeQuickPreview {
        buildPrefixIndex(for: trip).quickPreview(startTimestamp: startTimestamp, endTimestamp: endTimestamp)
    }

    /// Returns the default full-trip selection bounds for `trip`.
    public static func fullRangeSelection(for trip: RecordedTrip) -> TripRangeSelection {
        let norm = normalizeTrack(trip)
        guard let first = norm.points.first, let last = norm.points.last else {
            return TripRangeSelection(
                startTimestamp: trip.summary.startedAt,
                endTimestamp: trip.summary.endedAt,
                startIndex: -1,
                endIndex: -1
            )
        }
        return TripRangeSelection(
            startTimestamp: first.timestamp,
            endTimestamp: last.timestamp,
            startIndex: 0,
            endIndex: norm.points.count - 1
        )
    }

    /// Full exact analysis selected by point indices (automatically swaps reversed indices and clamps to valid bounds).
    public static func analyze(
        trip: RecordedTrip,
        startIndex rawStartIndex: Int,
        endIndex rawEndIndex: Int,
        manualMarkers: [TripManualMarker] = [],
        batteryConfig: RideBatteryConfig = .default,
        powerConfig: RidePowerEnergyConfig = .default
    ) -> TripRangeAnalysisReport {
        let norm = normalizeTrack(trip)
        guard !norm.points.isEmpty else {
            return analyze(
                trip: trip,
                startTimestamp: trip.summary.startedAt,
                endTimestamp: trip.summary.endedAt,
                manualMarkers: manualMarkers,
                batteryConfig: batteryConfig,
                powerConfig: powerConfig
            )
        }
        var lo = rawStartIndex
        var hi = rawEndIndex
        var wasSwapped = false
        if lo > hi {
            swap(&lo, &hi)
            wasSwapped = true
        }
        let maxIdx = norm.points.count - 1
        let clampedLo = min(maxIdx, max(0, lo))
        let clampedHi = min(maxIdx, max(0, hi))
        let wasClamped = (clampedLo != lo) || (clampedHi != hi)

        return analyzeNormalized(
            trip: trip,
            norm: norm,
            rawStart: norm.points[clampedLo].timestamp,
            rawEnd: norm.points[clampedHi].timestamp,
            forceSwapped: wasSwapped,
            forceClamped: wasClamped,
            manualMarkers: manualMarkers,
            batteryConfig: batteryConfig,
            powerConfig: powerConfig
        )
    }

    /// Full exact analysis selected by timestamps (automatically swaps reversed endpoints, clamps to trip bounds,
    /// linearly interpolates start/end ONLY inside continuous segments, and never mutates `trip`).
    public static func analyze(
        trip: RecordedTrip,
        startTimestamp: TimeInterval,
        endTimestamp: TimeInterval,
        manualMarkers: [TripManualMarker] = [],
        batteryConfig: RideBatteryConfig = .default,
        powerConfig: RidePowerEnergyConfig = .default
    ) -> TripRangeAnalysisReport {
        let norm = normalizeTrack(trip)
        return analyzeNormalized(
            trip: trip,
            norm: norm,
            rawStart: startTimestamp,
            rawEnd: endTimestamp,
            forceSwapped: false,
            forceClamped: false,
            manualMarkers: manualMarkers,
            batteryConfig: batteryConfig,
            powerConfig: powerConfig
        )
    }

    // MARK: - Core Exact Analysis Pipeline

    private static func analyzeNormalized(
        trip: RecordedTrip,
        norm: NormalizedTrackData,
        rawStart: TimeInterval,
        rawEnd: TimeInterval,
        forceSwapped: Bool,
        forceClamped: Bool,
        manualMarkers: [TripManualMarker],
        batteryConfig: RideBatteryConfig,
        powerConfig: RidePowerEnergyConfig
    ) -> TripRangeAnalysisReport {
        let maxGap = RideAnalyticsThresholds.default.maxContinuousGapSec
        let pts = norm.points

        guard let firstPt = pts.first, let lastPt = pts.last else {
            return emptyReport(trip: trip, startTimestamp: trip.summary.startedAt, endTimestamp: trip.summary.endedAt)
        }

        let minT = firstPt.timestamp
        let maxT = lastPt.timestamp

        var s = rawStart.isFinite ? rawStart : minT
        var e = rawEnd.isFinite ? rawEnd : maxT
        var wasSwapped = forceSwapped
        if s > e {
            swap(&s, &e)
            wasSwapped = true
        }
        let clampedS = min(maxT, max(minT, s))
        let clampedE = min(maxT, max(minT, e))
        let wasClamped = forceClamped || abs(clampedS - s) > 1e-9 || abs(clampedE - e) > 1e-9

        // Build sliced points + their segment IDs, interpolating start/end ONLY inside continuous segments.
        var slicedPoints: [TripTrackPoint] = []
        var slicedSegIds: [Int] = []
        var isInterpolatedStart = false
        var isInterpolatedEnd = false

        let startPos = lowerBound(pts, target: clampedS)
        let endPos = upperBound(pts, target: clampedE) // first index strictly > clampedE

        // Optional interpolated start point
        if startPos > 0 && startPos < pts.count && abs(pts[startPos].timestamp - clampedS) > 1e-9 {
            let leftIdx = startPos - 1
            let rightIdx = startPos
            let dt = pts[rightIdx].timestamp - pts[leftIdx].timestamp
            let sameSeg = norm.segmentIds[leftIdx] == norm.segmentIds[rightIdx]
            if sameSeg && dt > 0 && dt <= maxGap {
                let frac = (clampedS - pts[leftIdx].timestamp) / dt
                let interp = interpolatePoint(from: pts[leftIdx], to: pts[rightIdx], timestamp: clampedS, fraction: frac)
                slicedPoints.append(interp)
                slicedSegIds.append(norm.segmentIds[leftIdx])
                isInterpolatedStart = true
            }
        }

        // All discrete points strictly within [clampedS, clampedE]
        if startPos < endPos {
            slicedPoints.append(contentsOf: pts[startPos..<endPos])
            slicedSegIds.append(contentsOf: norm.segmentIds[startPos..<endPos])
        }

        // Optional interpolated end point (only if clampedE > clampedS and lies strictly inside a continuous edge)
        if clampedE > clampedS + 1e-9,
           endPos > 0 && endPos < pts.count {
            let leftIdx = endPos - 1
            let rightIdx = endPos
            if abs(pts[leftIdx].timestamp - clampedE) > 1e-9 {
                let dt = pts[rightIdx].timestamp - pts[leftIdx].timestamp
                let sameSeg = norm.segmentIds[leftIdx] == norm.segmentIds[rightIdx]
                if sameSeg && dt > 0 && dt <= maxGap {
                    let frac = (clampedE - pts[leftIdx].timestamp) / dt
                    let interp = interpolatePoint(from: pts[leftIdx], to: pts[rightIdx], timestamp: clampedE, fraction: frac)
                    if let lastAdded = slicedPoints.last, abs(lastAdded.timestamp - interp.timestamp) <= 1e-9 {
                        // Already present
                    } else {
                        slicedPoints.append(interp)
                        slicedSegIds.append(norm.segmentIds[leftIdx])
                        isInterpolatedEnd = true
                    }
                }
            }
        }

        let startIndexInNorm = min(pts.count - 1, max(0, isInterpolatedStart ? max(0, startPos - 1) : startPos))
        let endIndexInNorm = min(pts.count - 1, max(startIndexInNorm, isInterpolatedEnd ? min(pts.count - 1, endPos) : max(0, endPos - 1)))

        let selection = TripRangeSelection(
            startTimestamp: clampedS,
            endTimestamp: clampedE,
            startIndex: startIndexInNorm,
            endIndex: endIndexInNorm,
            wasSwapped: wasSwapped,
            wasClamped: wasClamped,
            isInterpolatedStart: isInterpolatedStart,
            isInterpolatedEnd: isInterpolatedEnd
        )

        guard !slicedPoints.isEmpty else {
            return emptyReport(trip: trip, selection: selection)
        }

        // Partition slicedPoints into contiguous segment ranges preserving explicit `RecordedTrip.segments` boundaries.
        var segmentRanges: [(range: Range<Int>, sourceTripId: String?, fallbackSummary: CustomTripArchiveSummary?)] = []
        var runStart = 0
        for i in 1..<slicedPoints.count {
            if slicedSegIds[i] != slicedSegIds[i - 1] {
                let segId = slicedSegIds[runStart]
                let srcId = (segId >= 0 && segId < norm.segmentSourceIds.count) ? norm.segmentSourceIds[segId] : trip.id
                segmentRanges.append((range: runStart..<i, sourceTripId: srcId, fallbackSummary: nil))
                runStart = i
            }
        }
        let lastSegId = slicedSegIds[runStart]
        let lastSrcId = (lastSegId >= 0 && lastSegId < norm.segmentSourceIds.count) ? norm.segmentSourceIds[lastSegId] : trip.id
        segmentRanges.append((range: runStart..<slicedPoints.count, sourceTripId: lastSrcId, fallbackSummary: nil))

        // 1. Authoritative core metrics via `TripMetricsRecomputer.recompute(...)` (100% same integration formula!)
        let recomputed = TripMetricsRecomputer.recompute(
            tripId: trip.id,
            trackPoints: slicedPoints,
            segmentRanges: segmentRanges,
            archiveReason: "range_selection",
            note: nil,
            updatedAt: clampedE,
            sourceSummaries: []
        )
        let summary = recomputed.summary

        // 2. Build transient in-memory sub-trip (NEVER persisted, original `trip` strictly untouched).
        let subTrip = RecordedTrip(
            schemaVersion: trip.schemaVersion,
            summary: summary,
            trackPoints: slicedPoints,
            segments: recomputed.segments.count > 1 ? recomputed.segments : nil,
            editLineage: nil
        )

        // 3. Reuse existing ride analyzers on the transient sub-trip.
        let batteryReport = RideBatteryAnalyzer.analyze(trip: subTrip, config: batteryConfig)
        let powerReport = RidePowerEnergyAnalyzer.analyze(trip: subTrip, config: powerConfig)
        let behaviorReport = RideBehaviorAnalyzer.analyze(trip: subTrip)
        let proReport = RideProAnalyzer.analyze(trip: subTrip)
        let qualityReport = RideDataQualityAnalyzer.analyze(
            trip: subTrip,
            powerReport: powerReport,
            batteryReport: batteryReport
        )

        // 4. Filter manual markers inside [clampedS, clampedE] and merge into timeline.
        let inRangeMarkers = manualMarkers
            .filter { $0.createdAt.isFinite && $0.createdAt >= clampedS - 1e-6 && $0.createdAt <= clampedE + 1e-6 }
            .sorted {
                if abs($0.createdAt - $1.createdAt) > 1e-6 { return $0.createdAt < $1.createdAt }
                return $0.id < $1.id
            }
        let baseTimeline = RideEventTimelineBuilder.build(
            trip: subTrip,
            behavior: behaviorReport,
            power: powerReport,
            battery: batteryReport,
            pro: proReport
        )
        let mergedTimeline = RideEventTimelineBuilder.mergeManualMarkers(
            events: baseTimeline,
            markers: inRangeMarkers,
            tripStartTimestamp: summary.startedAt
        )

        // 5. Effective grade (%) only when endpoints have valid altitude and distance >= 50m.
        let effectiveGrade: Double? = {
            guard summary.distanceKm >= Self.minDistanceForGradeKm else { return nil }
            let validAlts = slicedPoints.filter(\.hasValidAltitude)
            guard validAlts.count >= 2,
                  let firstAlt = validAlts.first?.altitudeMeters,
                  let lastAlt = validAlts.last?.altitudeMeters else {
                return nil
            }
            let altCoverage = Double(validAlts.count) / Double(slicedPoints.count)
            guard altCoverage >= 0.5 else { return nil }
            let grade = ((lastAlt - firstAlt) / (summary.distanceKm * 1000.0)) * 100.0
            return (grade.isFinite && abs(grade) <= 40.0) ? grade : nil
        }()

        // 6. Electrical extremes & voltage drops (reconciling BMS sign convention `< 0` discharge and positive fallback)
        let startSoc = summary.startSocPercent
        let endSoc = summary.endSocPercent
        let socDelta: Int? = (startSoc != nil && endSoc != nil) ? (startSoc! - endSoc!) : nil

        let startV = summary.startVoltageV ?? batteryReport.voltage.startVoltageV
        let endV = summary.endVoltageV ?? batteryReport.voltage.endVoltageV
        let minV = batteryReport.voltage.minVoltageV
        let avgV = batteryReport.voltage.avgVoltageV
        let voltageDropV: Double? = (startV != nil && endV != nil) ? (startV! - endV!) : batteryReport.voltage.voltageDropV
        let maxVoltageDropV: Double? = {
            if let maxV = batteryReport.voltage.maxVoltageV, let minV {
                return max(0.0, maxV - minV)
            }
            if let startV, let minV {
                return max(0.0, startV - minV)
            }
            return nil
        }()

        let peakDischargeA = batteryReport.cRate.peakDischargeCurrentA ?? summary.peakDischargeCurrentA
        let peakChargeA: Double? = {
            let bmsCharge = slicedPoints.compactMap(\.currentA).filter { $0.isFinite && $0 > 0.2 }.max()
            return bmsCharge ?? summary.peakChargeCurrentA
        }()

        let netWh = max(0.0, summary.consumedWh - summary.regenWh)
        let crossesSeg = segmentRanges.count > 1

        var qualityNotes = qualityReport.notes
        if crossesSeg {
            qualityNotes.append("选区跨越 \(segmentRanges.count) 个分段边界（段间不虚构里程与能耗）")
        }

        let rangeQuality = TripRangeDataQualitySummary(
            grade: qualityReport.grade,
            pointCount: slicedPoints.count,
            validGpsRatio: qualityReport.validGpsRatio,
            powerCoverageRatio: qualityReport.powerCoverageRatio,
            voltageCoverageRatio: qualityReport.voltageCoverageRatio,
            currentCoverageRatio: qualityReport.currentCoverageRatio,
            gapCount: qualityReport.telemetryGapCount,
            crossesSegmentBoundary: crossesSeg,
            segmentCount: segmentRanges.count,
            notes: qualityNotes
        )

        return TripRangeAnalysisReport(
            tripId: trip.id,
            selection: selection,
            startTimestamp: summary.startedAt,
            endTimestamp: summary.endedAt,
            elapsedDurationSec: summary.durationSec,
            movingDurationSec: summary.movingDurationSec ?? 0.0,
            inSegmentStopDurationSec: recomputed.inSegmentStopDurationSec,
            betweenSegmentStopDurationSec: recomputed.betweenSegmentStopDurationSec,
            totalStopDurationSec: recomputed.inSegmentStopDurationSec + recomputed.betweenSegmentStopDurationSec,
            distanceKm: summary.distanceKm,
            avgSpeedKmh: summary.avgSpeedKmh,
            movingAvgSpeedKmh: summary.movingAvgSpeedKmh,
            maxSpeedKmh: summary.maxSpeedKmh,
            elevationGainMeters: summary.elevationGainMeters,
            elevationLossMeters: summary.elevationLossMeters,
            effectiveGradePercent: effectiveGrade,
            avgPowerWatts: powerReport.power.avgNetPowerWatts,
            avgDischargePowerWatts: powerReport.power.avgDischargePowerWatts,
            peakDischargePowerWatts: summary.peakPowerWatts,
            peakRegenPowerWatts: summary.peakRegenWatts,
            consumedWh: summary.consumedWh,
            regenWh: summary.regenWh,
            netWh: netWh,
            avgWhPerKm: summary.avgWhPerKm,
            startSocPercent: startSoc,
            endSocPercent: endSoc,
            socDeltaPercent: socDelta,
            startVoltageV: startV,
            endVoltageV: endV,
            minVoltageV: minV,
            avgVoltageV: avgV,
            voltageDropV: voltageDropV,
            maxVoltageDropV: maxVoltageDropV,
            avgDischargeCurrentA: batteryReport.cRate.avgDischargeCurrentA,
            peakDischargeCurrentA: peakDischargeA,
            peakChargeCurrentA: peakChargeA,
            maxCellDeltaMv: summary.maxCellDeltaMv ?? batteryReport.cellDelta.maxCellDeltaMv,
            startBatteryTempC: nil,
            endBatteryTempC: nil,
            batteryTempDeltaC: nil,
            timelineEvents: mergedTimeline,
            manualMarkers: inRangeMarkers,
            dataQuality: rangeQuality
        )
    }

    // MARK: - Internal Helpers

    fileprivate static func normalizeTrack(_ trip: RecordedTrip) -> NormalizedTrackData {
        let raw = trip.trackPoints
        guard !raw.isEmpty else {
            return NormalizedTrackData(points: [], segmentIds: [], segmentSourceIds: [], hasExplicitMultipleSegments: false)
        }

        // Attach segment ID to each raw index when explicit segments exist.
        var rawWithSeg: [(index: Int, point: TripTrackPoint, segId: Int)] = []
        rawWithSeg.reserveCapacity(raw.count)

        let segs = (trip.segments?.count ?? 0) > 1 ? trip.segments! : nil
        var segSourceIds: [String?] = []

        if let segs {
            segSourceIds = segs.map { $0.sourceTripId ?? trip.id }
            var segLookup = [Int](repeating: 0, count: raw.count)
            for (sIdx, seg) in segs.enumerated() {
                let lo = max(0, min(raw.count, seg.pointStartIndex))
                let hi = max(lo, min(raw.count, seg.pointStartIndex + seg.pointCount))
                for idx in lo..<hi {
                    segLookup[idx] = sIdx
                }
            }
            for (i, pt) in raw.enumerated() where pt.timestamp.isFinite {
                rawWithSeg.append((i, pt, segLookup[i]))
            }
        } else {
            segSourceIds = [trip.id]
            for (i, pt) in raw.enumerated() where pt.timestamp.isFinite {
                rawWithSeg.append((i, pt, 0))
            }
        }

        // Stable sort by timestamp (preserving original index order on ties)
        rawWithSeg.sort {
            if $0.point.timestamp != $1.point.timestamp {
                return $0.point.timestamp < $1.point.timestamp
            }
            return $0.index < $1.index
        }

        // Deduplicate non-increasing timestamps (identical to TripEditEngine.deduplicatedSortedPoints)
        var points: [TripTrackPoint] = []
        var segmentIds: [Int] = []
        points.reserveCapacity(rawWithSeg.count)
        segmentIds.reserveCapacity(rawWithSeg.count)
        var lastTs: TimeInterval?
        for item in rawWithSeg {
            if let prev = lastTs, item.point.timestamp <= prev { continue }
            lastTs = item.point.timestamp
            points.append(item.point)
            segmentIds.append(item.segId)
        }

        return NormalizedTrackData(
            points: points,
            segmentIds: segmentIds,
            segmentSourceIds: segSourceIds,
            hasExplicitMultipleSegments: segs != nil
        )
    }

    private static func interpolatePoint(
        from a: TripTrackPoint,
        to b: TripTrackPoint,
        timestamp: TimeInterval,
        fraction rawFrac: Double
    ) -> TripTrackPoint {
        let f = min(1.0, max(0.0, rawFrac))
        let lerp: (Double, Double) -> Double = { $0 + ($1 - $0) * f }
        let lerpOpt: (Double?, Double?) -> Double? = { lhs, rhs in
            guard let l = lhs, let r = rhs, l.isFinite, r.isFinite else { return nil }
            return lerp(l, r)
        }

        let (lat, lon): (Double, Double) = (a.hasValidCoordinate && b.hasValidCoordinate)
            ? (lerp(a.latitude, b.latitude), lerp(a.longitude, b.longitude))
            : (0.0, 0.0)
        let alt: Double = (a.hasValidAltitude && b.hasValidAltitude)
            ? lerp(a.altitudeMeters, b.altitudeMeters)
            : 0.0
        let spd: Double = (a.hasValidSpeed && b.hasValidSpeed)
            ? max(0.0, lerp(a.speedKmh, b.speedKmh))
            : TripTrackPoint.missingSpeedSentinel
        let soc: Int? = {
            guard let s1 = a.socPercent, let s2 = b.socPercent else { return nil }
            return Int(lerp(Double(s1), Double(s2)).rounded())
        }()
        let cellDelta: Int? = {
            guard let d1 = a.cellDeltaMv, let d2 = b.cellDeltaMv else { return nil }
            return Int(lerp(Double(d1), Double(d2)).rounded())
        }()

        return TripTrackPoint(
            timestamp: timestamp,
            latitude: lat,
            longitude: lon,
            altitudeMeters: alt,
            speedKmh: spd,
            powerWatts: lerpOpt(a.powerWatts, b.powerWatts),
            cellDeltaMv: cellDelta,
            voltageV: lerpOpt(a.voltageV, b.voltageV),
            currentA: lerpOpt(a.currentA, b.currentA),
            socPercent: soc,
            gearRaw: a.gearRaw ?? b.gearRaw
        )
    }

    private static func lowerBound(_ pts: [TripTrackPoint], target: TimeInterval) -> Int {
        var lo = 0
        var hi = pts.count
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if pts[mid].timestamp < target { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    private static func upperBound(_ pts: [TripTrackPoint], target: TimeInterval) -> Int {
        var lo = 0
        var hi = pts.count
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if pts[mid].timestamp <= target { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    private static func emptyReport(
        trip: RecordedTrip,
        startTimestamp: TimeInterval,
        endTimestamp: TimeInterval
    ) -> TripRangeAnalysisReport {
        let sel = TripRangeSelection(
            startTimestamp: startTimestamp,
            endTimestamp: endTimestamp,
            startIndex: -1,
            endIndex: -1
        )
        return emptyReport(trip: trip, selection: sel)
    }

    private static func emptyReport(
        trip: RecordedTrip,
        selection: TripRangeSelection
    ) -> TripRangeAnalysisReport {
        TripRangeAnalysisReport(
            tripId: trip.id,
            selection: selection,
            startTimestamp: selection.startTimestamp,
            endTimestamp: selection.endTimestamp,
            elapsedDurationSec: max(0.0, selection.endTimestamp - selection.startTimestamp),
            movingDurationSec: 0.0,
            inSegmentStopDurationSec: 0.0,
            betweenSegmentStopDurationSec: 0.0,
            totalStopDurationSec: 0.0,
            distanceKm: 0.0,
            avgSpeedKmh: 0.0,
            movingAvgSpeedKmh: nil,
            maxSpeedKmh: 0.0,
            elevationGainMeters: nil,
            elevationLossMeters: nil,
            effectiveGradePercent: nil,
            avgPowerWatts: nil,
            avgDischargePowerWatts: nil,
            peakDischargePowerWatts: 0.0,
            peakRegenPowerWatts: 0.0,
            consumedWh: 0.0,
            regenWh: 0.0,
            netWh: 0.0,
            avgWhPerKm: nil,
            startSocPercent: nil,
            endSocPercent: nil,
            socDeltaPercent: nil,
            startVoltageV: nil,
            endVoltageV: nil,
            minVoltageV: nil,
            avgVoltageV: nil,
            voltageDropV: nil,
            maxVoltageDropV: nil,
            avgDischargeCurrentA: nil,
            peakDischargeCurrentA: nil,
            peakChargeCurrentA: nil,
            maxCellDeltaMv: nil,
            startBatteryTempC: nil,
            endBatteryTempC: nil,
            batteryTempDeltaC: nil,
            timelineEvents: [],
            manualMarkers: [],
            dataQuality: TripRangeDataQualitySummary(
                grade: .d,
                pointCount: 0,
                validGpsRatio: 0.0,
                powerCoverageRatio: 0.0,
                voltageCoverageRatio: 0.0,
                currentCoverageRatio: 0.0,
                gapCount: 0,
                crossesSegmentBoundary: false,
                segmentCount: 0,
                notes: ["所选区间内无有效轨迹点"]
            )
        )
    }
}
