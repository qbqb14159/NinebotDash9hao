// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

import Foundation

// MARK: - Trip Merge & Split Domain Models

public enum TripEditConflictKind: String, Codable, Equatable, Sendable {
    case activeOrUnarchivedTrip
    case insufficientTrips
    case timeOverlap
    case differentVehicle
    case differentBatteryProfile
    case odometerMultiplierMismatch
    case missingMetadataWarning
    case emptySplitPart
    case invalidSplitBoundary
    case alreadySupersededEdit
}

public struct TripEditConflict: Codable, Equatable, Sendable, Identifiable {
    public var id: String { "\(kind.rawValue):\(message)" }
    public let kind: TripEditConflictKind
    public let isBlocking: Bool
    public let message: String

    public init(kind: TripEditConflictKind, isBlocking: Bool, message: String) {
        self.kind = kind
        self.isBlocking = isBlocking
        self.message = message
    }
}

public struct TripMergePreview: Equatable, Sendable {
    public let orderedTrips: [RecordedTrip]
    public let totalDistanceKm: Double
    /// Wall-clock total span (`last.endedAt - first.startedAt`).
    public let totalElapsedDurationSec: TimeInterval
    /// Actual riding/moving duration summed across segments (never includes inter-segment gaps).
    public let movingDurationSec: TimeInterval
    /// Stop duration occurring inside individual segments.
    public let inSegmentStopDurationSec: TimeInterval
    /// Inter-segment stop/parking gaps between consecutive merged trips.
    public let betweenSegmentStopDurationSec: TimeInterval
    public let totalStopDurationSec: TimeInterval
    public let consumedWh: Double
    public let regenWh: Double
    public let netWh: Double
    public let avgWhPerKm: Double?
    public let segments: [TripSegmentDescriptor]
    public let conflicts: [TripEditConflict]
    public let mergedSidecar: RideTripSidecarMetadata

    public var canMerge: Bool {
        !conflicts.contains(where: { $0.isBlocking }) && orderedTrips.count >= 2
    }
}

public struct TripSplitPreview: Equatable, Sendable {
    public let sourceTrip: RecordedTrip
    public let splitTimestamp: TimeInterval
    /// Partition index into the sorted valid track points: first part = `[0 ..< splitPointIndex]`,
    /// second part = `[splitPointIndex ..< count]`.
    public let splitPointIndex: Int
    public let firstDistanceKm: Double
    public let secondDistanceKm: Double
    public let firstDurationSec: TimeInterval
    public let secondDurationSec: TimeInterval
    public let firstMovingDurationSec: TimeInterval
    public let secondMovingDurationSec: TimeInterval
    public let firstPointCount: Int
    public let secondPointCount: Int
    public let firstCoordinateSegments: [[(latitude: Double, longitude: Double)]]
    public let secondCoordinateSegments: [[(latitude: Double, longitude: Double)]]
    public let conflicts: [TripEditConflict]

    public var canSplit: Bool {
        !conflicts.contains(where: { $0.isBlocking }) && firstPointCount > 0 && secondPointCount > 0
    }

    public static func == (lhs: TripSplitPreview, rhs: TripSplitPreview) -> Bool {
        lhs.sourceTrip.id == rhs.sourceTrip.id
            && abs(lhs.splitTimestamp - rhs.splitTimestamp) < 1e-6
            && lhs.splitPointIndex == rhs.splitPointIndex
            && lhs.firstPointCount == rhs.firstPointCount
            && lhs.secondPointCount == rhs.secondPointCount
            && lhs.conflicts == rhs.conflicts
    }
}

// MARK: - Recomputer Reusing Existing Analytics Engines

/// Recomputes all derived summary metrics strictly from raw track points & explicit segment boundaries,
/// reusing `RideBehaviorAnalyzer` and `RideElevationAccumulator`. Never integrates across segment
/// boundaries or fabricates distance between separate trips.
public enum TripMetricsRecomputer {
    public struct SegmentMetricResult: Sendable {
        public let descriptor: TripSegmentDescriptor
        public let consumedWh: Double
        public let regenWh: Double
        public let peakPowerWatts: Double
        public let peakRegenWatts: Double
        public let maxSpeedKmh: Double
        public let elevationGainMeters: Double
        public let elevationLossMeters: Double
        public let inSegmentStopDurationSec: TimeInterval
        public let peakDischargeCurrentA: Double
        public let peakChargeCurrentA: Double
        public let maxCellDeltaMv: Int?
    }

    public struct RecomputedTripMetrics: Sendable {
        public let summary: CustomTripArchiveSummary
        public let segments: [TripSegmentDescriptor]
        public let inSegmentStopDurationSec: TimeInterval
        public let betweenSegmentStopDurationSec: TimeInterval
    }

    /// Splits `trackPoints` into explicit contiguous slices based on `segmentRanges`, recomputing each
    /// segment independently with zero cross-segment distance, energy, or elevation integration.
    /// When `trailingContinuousPoint` is provided (continuous split boundary), integrates the single
    /// real boundary interval `(lastPoint -> trailingContinuousPoint)` into the last segment so
    /// total distance, consumed Wh, and regen Wh are strictly conserved without duplicating track points.
    public static func recompute(
        tripId: String,
        trackPoints: [TripTrackPoint],
        segmentRanges: [(range: Range<Int>, sourceTripId: String?, fallbackSummary: CustomTripArchiveSummary?)],
        archiveReason: String,
        note: String?,
        updatedAt: TimeInterval,
        sourceSummaries: [CustomTripArchiveSummary] = [],
        trailingContinuousPoint: TripTrackPoint? = nil
    ) -> RecomputedTripMetrics {
        let thresholds = RideAnalyticsThresholds.default
        let maxGap = thresholds.maxContinuousGapSec

        var segmentDescriptors: [TripSegmentDescriptor] = []
        var totalDistanceKm = 0.0
        var totalMovingDurationSec = 0.0
        var totalInSegmentStopSec = 0.0
        var totalBetweenSegmentStopSec = 0.0
        var totalConsumedWh = 0.0
        var totalRegenWh = 0.0
        var maxSpeedKmh = 0.0
        var peakPowerWatts = 0.0
        var peakRegenWatts = 0.0
        var totalElevGain = 0.0
        var totalElevLoss = 0.0
        var peakDischargeA = 0.0
        var peakChargeA = 0.0
        var maxCellDelta: Int? = nil

        var overallStart: TimeInterval?
        var overallEnd: TimeInterval?
        var prevSegmentEnd: TimeInterval?

        for (sliceIdx, slice) in segmentRanges.enumerated() {
            let clampedStart = max(0, min(trackPoints.count, slice.range.lowerBound))
            let clampedEnd = max(clampedStart, min(trackPoints.count, slice.range.upperBound))
            let pts = Array(trackPoints[clampedStart..<clampedEnd])
            let isLastSlice = (sliceIdx == segmentRanges.count - 1)
            let bridgePoint: TripTrackPoint? = (isLastSlice && !pts.isEmpty) ? trailingContinuousPoint : nil

            let segStart: TimeInterval
            let segEnd: TimeInterval
            if let first = pts.first, let last = pts.last {
                segStart = first.timestamp
                segEnd = max(first.timestamp, last.timestamp)
            } else if let fb = slice.fallbackSummary {
                segStart = fb.startedAt
                segEnd = max(fb.startedAt, fb.endedAt)
            } else {
                continue
            }

            if overallStart == nil || segStart < overallStart! { overallStart = segStart }
            if overallEnd == nil || segEnd > overallEnd! { overallEnd = segEnd }

            let gapBefore: TimeInterval?
            if let prevEnd = prevSegmentEnd {
                let g = max(0.0, segStart - prevEnd)
                gapBefore = g
                totalBetweenSegmentStopSec += g
            } else {
                gapBefore = nil
            }
            prevSegmentEnd = segEnd

            var segDistKm = 0.0
            var segConsumedWh = 0.0
            var segRegenWh = 0.0
            var segMaxSpeed = 0.0
            var segPeakPower = 0.0
            var segPeakRegen = 0.0
            var segPeakDischargeA = 0.0
            var segPeakChargeA = 0.0
            var segMaxCellDelta: Int? = nil
            var segMovingSec = 0.0
            var segStopSec = 0.0
            var segElevGain = 0.0
            var segElevLoss = 0.0

            if pts.isEmpty, let fb = slice.fallbackSummary {
                // Fallback for legacy point-less trip: preserve known per-segment values without fabricating points.
                segDistKm = max(0.0, fb.distanceKm)
                segMovingSec = max(0.0, fb.movingDurationSec ?? fb.durationSec)
                segStopSec = max(0.0, fb.durationSec - segMovingSec)
                segConsumedWh = max(0.0, fb.consumedWh)
                segRegenWh = max(0.0, fb.regenWh)
                segMaxSpeed = max(0.0, fb.maxSpeedKmh)
                segPeakPower = max(0.0, fb.peakPowerWatts)
                segPeakRegen = max(0.0, fb.peakRegenWatts)
                segElevGain = max(0.0, fb.elevationGainMeters ?? 0.0)
                segElevLoss = max(0.0, fb.elevationLossMeters ?? 0.0)
                segPeakDischargeA = max(0.0, fb.peakDischargeCurrentA ?? 0.0)
                segPeakChargeA = max(0.0, fb.peakChargeCurrentA ?? 0.0)
                segMaxCellDelta = fb.maxCellDeltaMv
            } else {
                // Reuse existing RideElevationAccumulator with breakContinuity at gaps.
                var elevAcc = RideElevationAccumulator(
                    hysteresisOverrideMeters: 3.0,
                    maxContinuousGapSec: maxGap
                )

                for i in 0..<pts.count {
                    let p = pts[i]
                    if p.hasValidSpeed {
                        segMaxSpeed = max(segMaxSpeed, p.speedKmh)
                    }
                    if let pw = p.powerWatts, pw.isFinite {
                        if pw > 0 { segPeakPower = max(segPeakPower, pw) }
                        if pw < 0 { segPeakRegen = max(segPeakRegen, abs(pw)) }
                    }
                    if let curr = p.currentA, curr.isFinite {
                        if curr > 0 { segPeakDischargeA = max(segPeakDischargeA, curr) }
                        if curr < 0 { segPeakChargeA = max(segPeakChargeA, abs(curr)) }
                    }
                    if let cd = p.cellDeltaMv {
                        segMaxCellDelta = max(segMaxCellDelta ?? cd, cd)
                    }

                    if i > 0 {
                        let prev = pts[i - 1]
                        let dt = p.timestamp - prev.timestamp
                        if dt > 0 && dt <= maxGap {
                            // Distance: trapezoidal speed integration (same rule as RidePlaybackEngine & RideBehaviorAnalyzer)
                            if prev.hasValidSpeed && p.hasValidSpeed {
                                segDistKm += max(0.0, 0.5 * (prev.speedKmh + p.speedKmh) / 3600.0 * dt)
                            } else if prev.hasValidCoordinate && p.hasValidCoordinate {
                                let stepM = TripGeoMath.haversineMeters(
                                    lat1: prev.latitude, lon1: prev.longitude,
                                    lat2: p.latitude, lon2: p.longitude
                                )
                                if stepM.isFinite && (stepM / dt) * 3.6 <= 160.0 {
                                    segDistKm += stepM / 1000.0
                                }
                            }

                            // Power trapezoidal energy integration (with 15W deadband matching CustomRideSessionHub)
                            if let p1 = prev.powerWatts, let p2 = p.powerWatts, p1.isFinite, p2.isFinite {
                                let avgP = 0.5 * (p1 + p2)
                                if abs(avgP) >= 15.0 {
                                    let wh = abs(avgP) * dt / 3600.0
                                    if avgP > 0 {
                                        segConsumedWh += wh
                                    } else {
                                        segRegenWh += wh
                                    }
                                }
                            }
                        } else {
                            elevAcc.breakContinuity()
                        }
                    }

                    if p.hasValidAltitude {
                        _ = elevAcc.ingest(
                            altitudeMeters: p.altitudeMeters,
                            source: .gps,
                            speedKmh: p.hasValidSpeed ? p.speedKmh : 0.0,
                            timestamp: p.timestamp
                        )
                    }
                }

                // Integrate the single continuous split-boundary interval (pts.last -> bridgePoint)
                // without duplicating bridgePoint into `pts`, strictly conserving distance & energy.
                var behaviorPts = pts
                if let lastPt = pts.last, let bridge = bridgePoint {
                    let dt = bridge.timestamp - lastPt.timestamp
                    if dt > 0 && dt <= maxGap {
                        if lastPt.hasValidSpeed && bridge.hasValidSpeed {
                            segDistKm += max(0.0, 0.5 * (lastPt.speedKmh + bridge.speedKmh) / 3600.0 * dt)
                        } else if lastPt.hasValidCoordinate && bridge.hasValidCoordinate {
                            let stepM = TripGeoMath.haversineMeters(
                                lat1: lastPt.latitude, lon1: lastPt.longitude,
                                lat2: bridge.latitude, lon2: bridge.longitude
                            )
                            if stepM.isFinite && (stepM / dt) * 3.6 <= 160.0 {
                                segDistKm += stepM / 1000.0
                            }
                        }
                        if let p1 = lastPt.powerWatts, let p2 = bridge.powerWatts, p1.isFinite, p2.isFinite {
                            let avgP = 0.5 * (p1 + p2)
                            if abs(avgP) >= 15.0 {
                                let wh = abs(avgP) * dt / 3600.0
                                if avgP > 0 {
                                    segConsumedWh += wh
                                } else {
                                    segRegenWh += wh
                                }
                            }
                        }
                        if bridge.hasValidAltitude {
                            _ = elevAcc.ingest(
                                altitudeMeters: bridge.altitudeMeters,
                                source: .gps,
                                speedKmh: bridge.hasValidSpeed ? bridge.speedKmh : 0.0,
                                timestamp: bridge.timestamp
                            )
                        }
                        behaviorPts.append(bridge)
                    }
                }

                // Reuse RideBehaviorAnalyzer for moving & stop durations inside this segment.
                let segDuration: TimeInterval = max(0.0, segEnd - segStart)
                let segAvgSpeed: Double = segDuration > 0 ? (segDistKm / (segDuration / 3600.0)) : 0.0
                let tempSummary = CustomTripArchiveSummary(
                    id: slice.sourceTripId ?? tripId,
                    startedAt: segStart,
                    endedAt: segEnd,
                    distanceKm: segDistKm,
                    durationSec: segDuration,
                    maxSpeedKmh: segMaxSpeed,
                    avgSpeedKmh: segAvgSpeed,
                    peakPowerWatts: segPeakPower,
                    peakRegenWatts: segPeakRegen,
                    consumedWh: segConsumedWh,
                    regenWh: segRegenWh,
                    avgWhPerKm: nil,
                    maxCellDeltaMv: nil,
                    maxCellTempC: nil,
                    maxMosTempC: nil,
                    archiveReason: archiveReason
                )
                let behavior = RideBehaviorAnalyzer.analyze(
                    trip: RecordedTrip(summary: tempSummary, trackPoints: behaviorPts)
                )
                segMovingSec = behavior.effectiveMovingDurationSec
                segStopSec = behavior.effectiveStoppedDurationSec
                segElevGain = elevAcc.gainMeters
                segElevLoss = elevAcc.lossMeters
            }

            totalDistanceKm += segDistKm
            totalMovingDurationSec += segMovingSec
            totalInSegmentStopSec += segStopSec
            totalConsumedWh += segConsumedWh
            totalRegenWh += segRegenWh
            maxSpeedKmh = max(maxSpeedKmh, segMaxSpeed)
            peakPowerWatts = max(peakPowerWatts, segPeakPower)
            peakRegenWatts = max(peakRegenWatts, segPeakRegen)
            totalElevGain += segElevGain
            totalElevLoss += segElevLoss
            peakDischargeA = max(peakDischargeA, segPeakDischargeA)
            peakChargeA = max(peakChargeA, segPeakChargeA)
            if let cd = segMaxCellDelta {
                maxCellDelta = max(maxCellDelta ?? cd, cd)
            }

            segmentDescriptors.append(
                TripSegmentDescriptor(
                    sourceTripId: slice.sourceTripId,
                    startedAt: segStart,
                    endedAt: segEnd,
                    pointStartIndex: clampedStart,
                    pointCount: pts.count,
                    distanceKm: segDistKm,
                    movingDurationSec: segMovingSec,
                    stopGapBeforeSec: gapBefore
                )
            )
        }

        let finalStart = overallStart ?? (sourceSummaries.map(\.startedAt).min() ?? 0.0)
        let finalEnd = max(finalStart, overallEnd ?? (sourceSummaries.map(\.endedAt).max() ?? finalStart))
        let totalElapsedSec = max(0.0, finalEnd - finalStart)
        let avgSpeedKmh = totalElapsedSec > 0 ? (totalDistanceKm / (totalElapsedSec / 3600.0)) : 0.0
        let movingAvgSpeedKmh: Double? = totalMovingDurationSec > 0.5
            ? (totalDistanceKm / (totalMovingDurationSec / 3600.0))
            : nil
        let netWh = max(0.0, totalConsumedWh - totalRegenWh)
        let avgWhPerKm: Double? = totalDistanceKm >= 0.05
            ? (netWh > 0.01 ? (netWh / totalDistanceKm) : (totalConsumedWh > 0.01 ? (totalConsumedWh / totalDistanceKm) : nil))
            : nil

        // Endpoints for SOC & Voltage from valid track points
        let startSoc = trackPoints.first(where: { $0.socPercent != nil })?.socPercent
            ?? sourceSummaries.first?.startSocPercent
        let endSoc = trackPoints.last(where: { $0.socPercent != nil })?.socPercent
            ?? sourceSummaries.last?.endSocPercent
        let startVolt = trackPoints.first(where: { ($0.voltageV ?? 0).isFinite && ($0.voltageV ?? 0) > 0 })?.voltageV
            ?? sourceSummaries.first?.startVoltageV
        let endVolt = trackPoints.last(where: { ($0.voltageV ?? 0).isFinite && ($0.voltageV ?? 0) > 0 })?.voltageV
            ?? sourceSummaries.last?.endVoltageV

        let maxCellTempC = sourceSummaries.compactMap(\.maxCellTempC).max()
        let maxMosTempC = sourceSummaries.compactMap(\.maxMosTempC).max()
        let minFrontBar = sourceSummaries.compactMap(\.minFrontTireBar).min()
        let minRearBar = sourceSummaries.compactMap(\.minRearTireBar).min()
        let weatherText = sourceSummaries.compactMap(\.weatherText).first
        let ambientTempC = sourceSummaries.compactMap(\.ambientTempC).first

        let summary = CustomTripArchiveSummary(
            id: tripId,
            startedAt: finalStart,
            endedAt: finalEnd,
            distanceKm: totalDistanceKm,
            durationSec: totalElapsedSec,
            maxSpeedKmh: maxSpeedKmh,
            avgSpeedKmh: avgSpeedKmh,
            peakPowerWatts: peakPowerWatts,
            peakRegenWatts: peakRegenWatts,
            consumedWh: totalConsumedWh,
            regenWh: totalRegenWh,
            avgWhPerKm: avgWhPerKm,
            maxCellDeltaMv: maxCellDelta,
            maxCellTempC: maxCellTempC,
            maxMosTempC: maxMosTempC,
            archiveReason: archiveReason,
            movingDurationSec: totalMovingDurationSec,
            movingAvgSpeedKmh: movingAvgSpeedKmh,
            elevationGainMeters: totalElevGain > 0.01 ? totalElevGain : nil,
            elevationLossMeters: totalElevLoss > 0.01 ? totalElevLoss : nil,
            startSocPercent: startSoc,
            endSocPercent: endSoc,
            startVoltageV: startVolt,
            endVoltageV: endVolt,
            peakDischargeCurrentA: peakDischargeA > 0.01 ? peakDischargeA : nil,
            peakChargeCurrentA: peakChargeA > 0.01 ? peakChargeA : nil,
            minFrontTireBar: minFrontBar,
            minRearTireBar: minRearBar,
            weatherText: weatherText,
            ambientTempC: ambientTempC,
            bmsConsumedAhDelta: nil, // Not summed blindly across edited boundaries
            note: note,
            updatedAt: updatedAt
        )

        return RecomputedTripMetrics(
            summary: summary,
            segments: segmentDescriptors,
            inSegmentStopDurationSec: totalInSegmentStopSec,
            betweenSegmentStopDurationSec: totalBetweenSegmentStopSec
        )
    }
}

// MARK: - Trip Edit Engine (Merge & Split Validation, Preview & Construction)

public enum TripEditEngine {
    public static let overlapToleranceSec: TimeInterval = 1.0

    /// Evaluates compatibility and produces a full merge preview sorted chronologically.
    public static func previewMerge(
        trips: [RecordedTrip],
        sidecarsByTripId: [String: RideTripSidecarMetadata],
        activeOrUnarchivedIds: Set<String>
    ) -> TripMergePreview {
        let ordered = trips.sorted {
            if abs($0.summary.startedAt - $1.summary.startedAt) > 1e-6 {
                return $0.summary.startedAt < $1.summary.startedAt
            }
            return $0.id < $1.id
        }

        var conflicts: [TripEditConflict] = []
        if ordered.count < 2 {
            conflicts.append(TripEditConflict(
                kind: .insufficientTrips,
                isBlocking: true,
                message: "至少需要选择 2 条已归档行程才能合并。"
            ))
        }

        // 1. Active / unarchived guard
        for trip in ordered where activeOrUnarchivedIds.contains(trip.id) {
            conflicts.append(TripEditConflict(
                kind: .activeOrUnarchivedTrip,
                isBlocking: true,
                message: "包含正在记录或尚未完成归档的行程，禁止合并。"
            ))
            break
        }

        // 2. Time overlap guard (strict chronological non-overlap)
        if ordered.count >= 2 {
            for i in 1..<ordered.count {
                let prev = ordered[i - 1]
                let curr = ordered[i]
                let prevEnd = max(prev.summary.endedAt, prev.trackPoints.last?.timestamp ?? prev.summary.endedAt)
                let currStart = min(curr.summary.startedAt, curr.trackPoints.first?.timestamp ?? curr.summary.startedAt)
                if prevEnd > currStart + overlapToleranceSec {
                    conflicts.append(TripEditConflict(
                        kind: .timeOverlap,
                        isBlocking: true,
                        message: "所选行程存在时间重叠（重合约 \(Int((prevEnd - currStart).rounded())) 秒），已阻止不安全合并。"
                    ))
                    break
                }
            }
        }

        // 3. Vehicle & battery profile compatibility guard
        let sidecars = ordered.map { sidecarsByTripId[$0.id] ?? RideTripSidecarMetadata() }
        let distinctVehicles = Set(
            sidecars.compactMap { normalizedNonEmpty($0.vehicleSnapshotName) }
        )
        if distinctVehicles.count > 1 {
            conflicts.append(TripEditConflict(
                kind: .differentVehicle,
                isBlocking: true,
                message: "所选行程属于不同车辆（\(distinctVehicles.sorted().joined(separator: " / "))），禁止合并。"
            ))
        }

        let distinctBatteryUUIDs = Set(
            sidecars.compactMap { normalizedNonEmpty($0.batteryDeviceUUID) }
        )
        let distinctBatteryLabels = Set(
            sidecars.compactMap { normalizedNonEmpty($0.batterySnapshotLabel) }
        )
        let distinctCapacities = sidecars.compactMap(\.batteryCapacityAh).filter { $0.isFinite && $0 > 0 }
        let distinctVoltages = sidecars.compactMap(\.batteryNominalVoltageV).filter { $0.isFinite && $0 > 0 }

        var batteryIncompatible = false
        if distinctBatteryUUIDs.count > 1 {
            batteryIncompatible = true
        } else if distinctBatteryUUIDs.isEmpty && distinctBatteryLabels.count > 1 {
            batteryIncompatible = true
        } else if let minCap = distinctCapacities.min(), let maxCap = distinctCapacities.max(),
                  maxCap > minCap * 1.01 {
            batteryIncompatible = true
        } else if let minV = distinctVoltages.min(), let maxV = distinctVoltages.max(),
                  abs(maxV - minV) > 0.5 {
            batteryIncompatible = true
        }

        if batteryIncompatible {
            conflicts.append(TripEditConflict(
                kind: .differentBatteryProfile,
                isBlocking: true,
                message: "所选行程绑定了不同的电池档案或规格，禁止合并。"
            ))
        }

        // Check odometer calibration multiplier consistency (non-blocking warning, drops unsafe odometer snapshot)
        let odoMultipliers = sidecars.compactMap { $0.odometerSnapshot?.appliedMultiplier }.filter { $0.isFinite && $0 > 0 }
        let hasOdoMismatch: Bool = {
            guard let lo = odoMultipliers.min(), let hi = odoMultipliers.max() else { return false }
            return abs(hi - lo) > 0.005
        }()
        if hasOdoMismatch {
            conflicts.append(TripEditConflict(
                kind: .odometerMultiplierMismatch,
                isBlocking: false,
                message: "各段里程校准倍率不同，合并后将清除原车表显对照快照以避免误校准。"
            ))
        }

        // Flatten points and build explicit segment slices preserving existing sub-segments,
        // while safely reuniting adjacent continuous halves from the SAME split operation so
        // `original -> split -> re-merge` strictly conserves distance & energy without bridging unrelated trips.
        let (combinedPoints, segmentSlices) = buildMergePointsAndSlices(from: ordered)

        let mergedNote = mergeNotes(from: ordered)
        let mergedSidecar = mergeSidecars(sidecars, dropOdometerSnapshot: true)

        let recomputed = TripMetricsRecomputer.recompute(
            tripId: "preview-merge",
            trackPoints: combinedPoints,
            segmentRanges: segmentSlices,
            archiveReason: "merged",
            note: mergedNote,
            updatedAt: Date().timeIntervalSince1970,
            sourceSummaries: ordered.map(\.summary)
        )

        let totalStop = recomputed.inSegmentStopDurationSec + recomputed.betweenSegmentStopDurationSec
        let netWh = max(0.0, recomputed.summary.consumedWh - recomputed.summary.regenWh)

        return TripMergePreview(
            orderedTrips: ordered,
            totalDistanceKm: recomputed.summary.distanceKm,
            totalElapsedDurationSec: recomputed.summary.durationSec,
            movingDurationSec: recomputed.summary.movingDurationSec ?? 0.0,
            inSegmentStopDurationSec: recomputed.inSegmentStopDurationSec,
            betweenSegmentStopDurationSec: recomputed.betweenSegmentStopDurationSec,
            totalStopDurationSec: totalStop,
            consumedWh: recomputed.summary.consumedWh,
            regenWh: recomputed.summary.regenWh,
            netWh: netWh,
            avgWhPerKm: recomputed.summary.avgWhPerKm,
            segments: recomputed.segments,
            conflicts: conflicts,
            mergedSidecar: mergedSidecar
        )
    }

    /// Constructs the final merged `RecordedTrip` from a validated `TripMergePreview`.
    public static func buildMergedTrip(
        from preview: TripMergePreview,
        editId: String = UUID().uuidString,
        newTripId: String = UUID().uuidString,
        editedAt: TimeInterval = Date().timeIntervalSince1970
    ) -> RecordedTrip? {
        guard preview.canMerge else { return nil }
        let (combinedPoints, segmentSlices) = buildMergePointsAndSlices(from: preview.orderedTrips)

        let recomputed = TripMetricsRecomputer.recompute(
            tripId: newTripId,
            trackPoints: combinedPoints,
            segmentRanges: segmentSlices,
            archiveReason: "merged",
            note: mergeNotes(from: preview.orderedTrips),
            updatedAt: editedAt,
            sourceSummaries: preview.orderedTrips.map(\.summary)
        )

        let lineage = TripEditLineage(
            editId: editId,
            kind: .merged,
            editedAt: editedAt,
            sourceTripIds: preview.orderedTrips.map(\.id),
            siblingResultIds: [newTripId],
            splitTimestamp: nil,
            partIndex: nil
        )

        return RecordedTrip(
            schemaVersion: RecordedTrip.currentSchemaVersion,
            summary: recomputed.summary,
            trackPoints: combinedPoints,
            segments: recomputed.segments,
            editLineage: lineage
        )
    }

    /// Evaluates a split point on `trip` and produces an accurate two-part preview.
    /// Strictly preserves all boundary points without duplication or loss:
    /// part 1 = `sortedPoints[0 ..< splitIndex]`, part 2 = `sortedPoints[splitIndex ..< count]`.
    public static func previewSplit(
        trip: RecordedTrip,
        atTimestamp splitTimestamp: TimeInterval,
        activeOrUnarchivedIds: Set<String>
    ) -> TripSplitPreview {
        var conflicts: [TripEditConflict] = []

        if activeOrUnarchivedIds.contains(trip.id) {
            conflicts.append(TripEditConflict(
                kind: .activeOrUnarchivedTrip,
                isBlocking: true,
                message: "正在记录或尚未完成归档的行程禁止拆分。"
            ))
        }

        let sortedPts = deduplicatedSortedPoints(trip.trackPoints)
        guard sortedPts.count >= 2 else {
            conflicts.append(TripEditConflict(
                kind: .emptySplitPart,
                isBlocking: true,
                message: "行程采样点不足（至少需要 2 个采样点），无法拆分。"
            ))
            return TripSplitPreview(
                sourceTrip: trip,
                splitTimestamp: splitTimestamp,
                splitPointIndex: 0,
                firstDistanceKm: 0, secondDistanceKm: 0,
                firstDurationSec: 0, secondDurationSec: 0,
                firstMovingDurationSec: 0, secondMovingDurationSec: 0,
                firstPointCount: sortedPts.count, secondPointCount: 0,
                firstCoordinateSegments: [], secondCoordinateSegments: [],
                conflicts: conflicts
            )
        }

        // Partition strictly: first part has timestamps <= splitTimestamp, second part > splitTimestamp
        let splitIdx = sortedPts.firstIndex(where: { $0.timestamp > splitTimestamp }) ?? sortedPts.count
        if splitIdx <= 0 || splitIdx >= sortedPts.count {
            conflicts.append(TripEditConflict(
                kind: .invalidSplitBoundary,
                isBlocking: true,
                message: "拆分点位于行程起点或终点边界，不能产生空行程，请调整拆分位置。"
            ))
            return TripSplitPreview(
                sourceTrip: trip,
                splitTimestamp: splitTimestamp,
                splitPointIndex: splitIdx,
                firstDistanceKm: 0, secondDistanceKm: 0,
                firstDurationSec: 0, secondDurationSec: 0,
                firstMovingDurationSec: 0, secondMovingDurationSec: 0,
                firstPointCount: splitIdx, secondPointCount: sortedPts.count - splitIdx,
                firstCoordinateSegments: [], secondCoordinateSegments: [],
                conflicts: conflicts
            )
        }

        let (part1, part2) = buildSplitPartsUnchecked(
            sourceTrip: trip,
            sortedPoints: sortedPts,
            splitIndex: splitIdx,
            splitTimestamp: splitTimestamp,
            editId: "preview-split",
            firstId: "preview-part1",
            secondId: "preview-part2",
            editedAt: Date().timeIntervalSince1970
        )

        if part1.summary.durationSec <= 0 && part1.trackPoints.count < 2 {
            conflicts.append(TripEditConflict(
                kind: .emptySplitPart,
                isBlocking: true,
                message: "前段行程有效时长不足，无法拆分。"
            ))
        }
        if part2.summary.durationSec <= 0 && part2.trackPoints.count < 2 {
            conflicts.append(TripEditConflict(
                kind: .emptySplitPart,
                isBlocking: true,
                message: "后段行程有效时长不足，无法拆分。"
            ))
        }

        let eng1 = RidePlaybackEngine(trip: part1)
        let eng2 = RidePlaybackEngine(trip: part2)

        return TripSplitPreview(
            sourceTrip: trip,
            splitTimestamp: splitTimestamp,
            splitPointIndex: splitIdx,
            firstDistanceKm: part1.summary.distanceKm,
            secondDistanceKm: part2.summary.distanceKm,
            firstDurationSec: part1.summary.durationSec,
            secondDurationSec: part2.summary.durationSec,
            firstMovingDurationSec: part1.summary.movingDurationSec ?? 0.0,
            secondMovingDurationSec: part2.summary.movingDurationSec ?? 0.0,
            firstPointCount: part1.trackPoints.count,
            secondPointCount: part2.trackPoints.count,
            firstCoordinateSegments: eng1.routeCoordinateSegments,
            secondCoordinateSegments: eng2.routeCoordinateSegments,
            conflicts: conflicts
        )
    }

    /// Constructs the two split `RecordedTrip` parts and their derived Sidecar metadata.
    public static func buildSplitTrips(
        from preview: TripSplitPreview,
        sourceSidecar: RideTripSidecarMetadata,
        editId: String = UUID().uuidString,
        firstTripId: String = UUID().uuidString,
        secondTripId: String = UUID().uuidString,
        editedAt: TimeInterval = Date().timeIntervalSince1970
    ) -> (first: RecordedTrip, second: RecordedTrip, firstSidecar: RideTripSidecarMetadata, secondSidecar: RideTripSidecarMetadata)? {
        guard preview.canSplit else { return nil }
        let sortedPts = deduplicatedSortedPoints(preview.sourceTrip.trackPoints)
        guard preview.splitPointIndex > 0 && preview.splitPointIndex < sortedPts.count else { return nil }

        let (p1, p2) = buildSplitPartsUnchecked(
            sourceTrip: preview.sourceTrip,
            sortedPoints: sortedPts,
            splitIndex: preview.splitPointIndex,
            splitTimestamp: preview.splitTimestamp,
            editId: editId,
            firstId: firstTripId,
            secondId: secondTripId,
            editedAt: editedAt
        )

        // Inherit tags, vehicle, battery profile; clear odometerSnapshot (cannot safely split cumulative vehicle odometer).
        var inheritedSidecar = sourceSidecar
        inheritedSidecar.odometerSnapshot = nil
        return (p1, p2, inheritedSidecar, inheritedSidecar)
    }

    // MARK: - Helpers

    /// Builds flattened track points and segment ranges for merging `orderedTrips`.
    /// Preserves explicit boundaries between independent trips, while safely reuniting two immediately
    /// adjacent halves that originated from the SAME continuous split (`editLineage.kind == .splitPart`,
    /// same `editId`, consecutive `partIndex`, and continuous timestamp gap `<= maxContinuousGapSec`).
    private static func buildMergePointsAndSlices(
        from orderedTrips: [RecordedTrip]
    ) -> ([TripTrackPoint], [(range: Range<Int>, sourceTripId: String?, fallbackSummary: CustomTripArchiveSummary?)]) {
        let maxGap = RideAnalyticsThresholds.default.maxContinuousGapSec
        var combinedPoints: [TripTrackPoint] = []
        var segmentSlices: [(range: Range<Int>, sourceTripId: String?, fallbackSummary: CustomTripArchiveSummary?)] = []
        var prevTrip: RecordedTrip? = nil

        for trip in orderedTrips {
            let sortedPts = trip.trackPoints.filter { $0.timestamp.isFinite }.sorted { $0.timestamp < $1.timestamp }
            let canReuniteWithPrev: Bool = {
                guard let prev = prevTrip,
                      let prevLin = prev.editLineage,
                      let currLin = trip.editLineage,
                      prevLin.kind == .splitPart,
                      currLin.kind == .splitPart,
                      prevLin.editId == currLin.editId,
                      let pIdx = prevLin.partIndex,
                      let cIdx = currLin.partIndex,
                      cIdx == pIdx + 1,
                      let lastPrevPt = combinedPoints.last,
                      let firstCurrPt = sortedPts.first,
                      !segmentSlices.isEmpty else {
                    return false
                }
                let dt = firstCurrPt.timestamp - lastPrevPt.timestamp
                return dt > 0 && dt <= maxGap
            }()

            if let existingSegs = trip.segments, existingSegs.count > 1, !sortedPts.isEmpty {
                for (segOffset, seg) in existingSegs.enumerated() {
                    let sIdx = max(0, min(sortedPts.count, seg.pointStartIndex))
                    let eIdx = max(sIdx, min(sortedPts.count, sIdx + seg.pointCount))
                    let baseOffset = combinedPoints.count
                    combinedPoints.append(contentsOf: sortedPts[sIdx..<eIdx])
                    if segOffset == 0 && canReuniteWithPrev, let lastSlice = segmentSlices.last {
                        segmentSlices[segmentSlices.count - 1] = (
                            range: lastSlice.range.lowerBound..<combinedPoints.count,
                            sourceTripId: lastSlice.sourceTripId,
                            fallbackSummary: nil
                        )
                    } else {
                        segmentSlices.append((
                            range: baseOffset..<combinedPoints.count,
                            sourceTripId: seg.sourceTripId ?? trip.id,
                            fallbackSummary: nil
                        ))
                    }
                }
            } else {
                let baseOffset = combinedPoints.count
                combinedPoints.append(contentsOf: sortedPts)
                if canReuniteWithPrev, !sortedPts.isEmpty, let lastSlice = segmentSlices.last {
                    segmentSlices[segmentSlices.count - 1] = (
                        range: lastSlice.range.lowerBound..<combinedPoints.count,
                        sourceTripId: lastSlice.sourceTripId,
                        fallbackSummary: nil
                    )
                } else {
                    segmentSlices.append((
                        range: baseOffset..<combinedPoints.count,
                        sourceTripId: trip.id,
                        fallbackSummary: sortedPts.isEmpty ? trip.summary : nil
                    ))
                }
            }
            prevTrip = trip
        }
        return (combinedPoints, segmentSlices)
    }

    private static func buildSplitPartsUnchecked(
        sourceTrip: RecordedTrip,
        sortedPoints: [TripTrackPoint],
        splitIndex: Int,
        splitTimestamp: TimeInterval,
        editId: String,
        firstId: String,
        secondId: String,
        editedAt: TimeInterval
    ) -> (RecordedTrip, RecordedTrip) {
        let firstPts = Array(sortedPoints[0..<splitIndex])
        let secondPts = Array(sortedPoints[splitIndex..<sortedPoints.count])

        let firstRanges = sliceSegmentRanges(
            originalSegments: sourceTrip.segments,
            partRange: 0..<splitIndex,
            fallbackSourceId: sourceTrip.id
        )
        let secondRanges = sliceSegmentRanges(
            originalSegments: sourceTrip.segments,
            partRange: splitIndex..<sortedPoints.count,
            fallbackSourceId: sourceTrip.id
        )

        // If splitting inside a continuous non-segment-break interval (dt <= maxGap),
        // pass `secondPts.first` as the read-only trailing bridge point for part 1 so the
        // single interval `(firstPts.last -> secondPts.first)` is conserved in distance & energy
        // without duplicating any track point.
        let isExplicitSegmentBreakAtSplit: Bool = {
            guard let segs = sourceTrip.segments, segs.count > 1 else { return false }
            return segs.dropFirst().contains(where: { $0.pointStartIndex == splitIndex })
        }()
        let trailingBridge: TripTrackPoint? = {
            guard !isExplicitSegmentBreakAtSplit,
                  let left = firstPts.last,
                  let right = secondPts.first else { return nil }
            let dt = right.timestamp - left.timestamp
            return (dt > 0 && dt <= RideAnalyticsThresholds.default.maxContinuousGapSec) ? right : nil
        }()

        let recomputed1 = TripMetricsRecomputer.recompute(
            tripId: firstId,
            trackPoints: firstPts,
            segmentRanges: firstRanges,
            archiveReason: "split_part_1",
            note: sourceTrip.summary.note,
            updatedAt: editedAt,
            sourceSummaries: [sourceTrip.summary],
            trailingContinuousPoint: trailingBridge
        )
        let recomputed2 = TripMetricsRecomputer.recompute(
            tripId: secondId,
            trackPoints: secondPts,
            segmentRanges: secondRanges,
            archiveReason: "split_part_2",
            note: sourceTrip.summary.note,
            updatedAt: editedAt,
            sourceSummaries: [sourceTrip.summary]
        )

        let lineage1 = TripEditLineage(
            editId: editId,
            kind: .splitPart,
            editedAt: editedAt,
            sourceTripIds: [sourceTrip.id],
            siblingResultIds: [firstId, secondId],
            splitTimestamp: splitTimestamp,
            partIndex: 0
        )
        let lineage2 = TripEditLineage(
            editId: editId,
            kind: .splitPart,
            editedAt: editedAt,
            sourceTripIds: [sourceTrip.id],
            siblingResultIds: [firstId, secondId],
            splitTimestamp: splitTimestamp,
            partIndex: 1
        )

        let trip1 = RecordedTrip(
            schemaVersion: RecordedTrip.currentSchemaVersion,
            summary: recomputed1.summary,
            trackPoints: firstPts,
            segments: recomputed1.segments.count > 1 ? recomputed1.segments : nil,
            editLineage: lineage1
        )
        let trip2 = RecordedTrip(
            schemaVersion: RecordedTrip.currentSchemaVersion,
            summary: recomputed2.summary,
            trackPoints: secondPts,
            segments: recomputed2.segments.count > 1 ? recomputed2.segments : nil,
            editLineage: lineage2
        )
        return (trip1, trip2)
    }

    private static func sliceSegmentRanges(
        originalSegments: [TripSegmentDescriptor]?,
        partRange: Range<Int>,
        fallbackSourceId: String
    ) -> [(range: Range<Int>, sourceTripId: String?, fallbackSummary: CustomTripArchiveSummary?)] {
        let partCount = partRange.count
        guard partCount > 0 else { return [] }
        guard let originalSegments, originalSegments.count > 1 else {
            return [(range: 0..<partCount, sourceTripId: fallbackSourceId, fallbackSummary: nil)]
        }

        var result: [(range: Range<Int>, sourceTripId: String?, fallbackSummary: CustomTripArchiveSummary?)] = []
        for seg in originalSegments {
            let segRange = seg.pointStartIndex..<(seg.pointStartIndex + seg.pointCount)
            let lo = max(segRange.lowerBound, partRange.lowerBound)
            let hi = min(segRange.upperBound, partRange.upperBound)
            if hi > lo {
                let localLo = lo - partRange.lowerBound
                let localHi = hi - partRange.lowerBound
                result.append((range: localLo..<localHi, sourceTripId: seg.sourceTripId ?? fallbackSourceId, fallbackSummary: nil))
            }
        }
        if result.isEmpty {
            return [(range: 0..<partCount, sourceTripId: fallbackSourceId, fallbackSummary: nil)]
        }
        return result
    }

    private static func deduplicatedSortedPoints(_ points: [TripTrackPoint]) -> [TripTrackPoint] {
        var sorted = points.filter { $0.timestamp.isFinite }
        sorted.sort { $0.timestamp < $1.timestamp }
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

    private static func normalizedNonEmpty(_ raw: String?) -> String? {
        guard let s = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else {
            return nil
        }
        return s
    }

    private static func mergeNotes(from trips: [RecordedTrip]) -> String? {
        var seen = Set<String>()
        var parts: [String] = []
        for trip in trips {
            if let note = normalizedNonEmpty(trip.summary.note), !seen.contains(note) {
                seen.insert(note)
                parts.append(note)
            }
        }
        return parts.isEmpty ? nil : parts.joined(separator: " / ")
    }

    private static func mergeSidecars(
        _ sidecars: [RideTripSidecarMetadata],
        dropOdometerSnapshot: Bool
    ) -> RideTripSidecarMetadata {
        var tags: [String] = []
        var tagSet = Set<String>()
        for sc in sidecars {
            for t in sc.tags {
                let trimmed = t.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty && !tagSet.contains(trimmed) {
                    tagSet.insert(trimmed)
                    tags.append(trimmed)
                }
            }
        }
        let firstWithVehicle = sidecars.first { normalizedNonEmpty($0.vehicleSnapshotName) != nil }
        let firstWithBattery = sidecars.first {
            normalizedNonEmpty($0.batteryDeviceUUID) != nil
                || normalizedNonEmpty($0.batterySnapshotLabel) != nil
                || $0.batteryCapacityAh != nil
        }
        let firstWithMod = sidecars.first { normalizedNonEmpty($0.modTag) != nil }

        return RideTripSidecarMetadata(
            tags: tags,
            vehicleSnapshotName: firstWithVehicle?.vehicleSnapshotName,
            batteryDeviceUUID: firstWithBattery?.batteryDeviceUUID,
            batterySnapshotLabel: firstWithBattery?.batterySnapshotLabel,
            batteryCapacityAh: firstWithBattery?.batteryCapacityAh,
            batteryNominalVoltageV: firstWithBattery?.batteryNominalVoltageV,
            batteryNominalWh: firstWithBattery?.batteryNominalWh,
            modTag: firstWithMod?.modTag,
            odometerSnapshot: dropOdometerSnapshot ? nil : sidecars.first?.odometerSnapshot
        )
    }
}
