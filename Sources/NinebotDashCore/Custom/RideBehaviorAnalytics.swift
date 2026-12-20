// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

import Foundation

/// Centralized, cross-platform thresholds for V3 ride analytics (Phase 1A+).
/// Every constant is mirrored 1:1 in `Custom/test_vectors/v3_behavior_and_stops_vectors.json`.
public struct RideAnalyticsThresholds: Equatable, Sendable {
    /// Maximum time gap (seconds) between two consecutive track points to be treated as continuous.
    /// Intervals with `dt > maxContinuousGapSec` are classified as telemetry gaps (`unknownDurationSec`),
    /// never as stopped or moving time.
    public var maxContinuousGapSec: TimeInterval
    /// Minimum average interval speed (km/h) classified as effective moving (matches `CustomRideSessionHub`).
    public var movingSpeedThresholdKmh: Double
    /// Speed ceiling (km/h) below which a valid interval is classified as stopped / stop-candidate.
    /// Creates a `0.5 km/h` hysteresis band `[1.5, 2.0)` below `movingSpeedThresholdKmh` to filter GPS drift.
    public var enterStopSpeedKmh: Double
    /// Speed floor (km/h) required to exit an active stop event (hysteresis upper bound).
    public var exitStopSpeedKmh: Double
    /// Minimum continuous low-speed duration (seconds) required to confirm a stop event.
    public var minStopDurationSec: TimeInterval
    /// Sustained moving duration (seconds) above `exitStopSpeedKmh` to exit an active stop.
    public var exitStopMinDurationSec: TimeInterval
    /// Alternative displacement threshold (meters) from stop anchor to exit an active stop.
    public var exitStopMinDisplacementMeters: Double
    /// Default electricity tariff (CNY/kWh) for parameterized cost estimation (Phase 1B).
    public var defaultElectricityPricePerKwh: Double
    /// Default charger + battery round-trip charging efficiency (`0.88` = 88%, Phase 1B).
    public var defaultChargingEfficiency: Double
    /// Minimum data coverage ratio for `.high` confidence.
    public var highConfidenceCoverageThreshold: Double
    /// Minimum data coverage ratio for `.medium` confidence.
    public var mediumConfidenceCoverageThreshold: Double
    /// Minimum data coverage ratio below which confidence is `.insufficient`.
    public var insufficientConfidenceCoverageThreshold: Double

    public static let `default` = RideAnalyticsThresholds()

    public init(
        maxContinuousGapSec: TimeInterval = 5.0,
        movingSpeedThresholdKmh: Double = 2.0,
        enterStopSpeedKmh: Double = 1.5,
        exitStopSpeedKmh: Double = 2.5,
        minStopDurationSec: TimeInterval = 5.0,
        exitStopMinDurationSec: TimeInterval = 2.0,
        exitStopMinDisplacementMeters: Double = 8.0,
        defaultElectricityPricePerKwh: Double = 1.60,
        defaultChargingEfficiency: Double = 0.88,
        highConfidenceCoverageThreshold: Double = 0.85,
        mediumConfidenceCoverageThreshold: Double = 0.50,
        insufficientConfidenceCoverageThreshold: Double = 0.20
    ) {
        self.maxContinuousGapSec = max(0.5, maxContinuousGapSec)
        self.movingSpeedThresholdKmh = max(0.1, movingSpeedThresholdKmh)
        self.enterStopSpeedKmh = max(0.0, min(enterStopSpeedKmh, self.movingSpeedThresholdKmh))
        self.exitStopSpeedKmh = max(self.movingSpeedThresholdKmh, exitStopSpeedKmh)
        self.minStopDurationSec = max(1.0, minStopDurationSec)
        self.exitStopMinDurationSec = max(0.5, exitStopMinDurationSec)
        self.exitStopMinDisplacementMeters = max(1.0, exitStopMinDisplacementMeters)
        self.defaultElectricityPricePerKwh = max(0.0, defaultElectricityPricePerKwh)
        self.defaultChargingEfficiency = min(1.0, max(0.1, defaultChargingEfficiency))
        self.highConfidenceCoverageThreshold = min(1.0, max(0.5, highConfidenceCoverageThreshold))
        self.mediumConfidenceCoverageThreshold = min(self.highConfidenceCoverageThreshold, max(0.2, mediumConfidenceCoverageThreshold))
        self.insufficientConfidenceCoverageThreshold = min(self.mediumConfidenceCoverageThreshold, max(0.0, insufficientConfidenceCoverageThreshold))
    }
}

/// Confidence tier of track-derived analytics based on valid interval coverage.
public enum RideAnalyticsConfidence: String, Codable, Equatable, Sendable {
    case high
    case medium
    case low
    case insufficient
}

/// Eight standard speed zones for ride behavior distribution.
public enum RideSpeedZone: String, CaseIterable, Codable, Equatable, Sendable {
    case stationary
    case kmh0to10
    case kmh10to20
    case kmh20to30
    case kmh30to40
    case kmh40to50
    case kmh50to60
    case kmh60Plus

    /// Classifies an interval average speed into one of 8 speed zones.
    /// Returns `nil` for the ambiguous gray zone `[enterStopThresholdKmh, movingThresholdKmh)`
    /// so gray-zone time stays unified with `unknownDurationSec` rather than inflating `.stationary`.
    public static func classify(
        speedKmh: Double,
        enterStopThresholdKmh: Double,
        movingThresholdKmh: Double
    ) -> RideSpeedZone? {
        if speedKmh < enterStopThresholdKmh { return .stationary }
        if speedKmh < movingThresholdKmh { return nil }
        if speedKmh < 10.0 { return .kmh0to10 }
        if speedKmh < 20.0 { return .kmh10to20 }
        if speedKmh < 30.0 { return .kmh20to30 }
        if speedKmh < 40.0 { return .kmh30to40 }
        if speedKmh < 50.0 { return .kmh40to50 }
        if speedKmh < 60.0 { return .kmh50to60 }
        return .kmh60Plus
    }

    public static func classify(speedKmh: Double, movingThresholdKmh: Double) -> RideSpeedZone {
        classify(speedKmh: speedKmh, enterStopThresholdKmh: movingThresholdKmh, movingThresholdKmh: movingThresholdKmh) ?? .stationary
    }
}

/// Aggregated time & distance bucket for a single `RideSpeedZone`.
public struct RideSpeedZoneStat: Codable, Equatable, Sendable {
    public let zone: RideSpeedZone
    public let durationSec: TimeInterval
    public let timeRatio: Double
    public let distanceKm: Double
    public let distanceRatio: Double
}

/// Aggregated time & distance bucket for a single factory `gearRaw` value.
public struct RideGearStat: Codable, Equatable, Sendable {
    public let gearRaw: Int
    public let durationSec: TimeInterval
    public let timeRatio: Double
    public let distanceKm: Double
    public let distanceRatio: Double
}

/// A confirmed stop event detected via speed + duration + hysteresis (never spanning telemetry gaps).
/// `durationSec` accumulates only clear-stop intervals (`< enterStopSpeedKmh`), excluding brief unconfirmed
/// hysteresis blips so `totalConfirmedStopDurationSec <= effectiveStoppedDurationSec` holds strictly.
public struct RideStopEvent: Codable, Equatable, Sendable {
    public let startTimestamp: TimeInterval
    public let endTimestamp: TimeInterval
    public let durationSec: TimeInterval
    public let latitude: Double?
    public let longitude: Double?
}

/// A validated contiguous interval between two track points (`0 < dt <= maxContinuousGapSec`).
public struct RideValidInterval: Equatable, Sendable {
    public let startIndex: Int
    public let endIndex: Int
    public let startTimestamp: TimeInterval
    public let endTimestamp: TimeInterval
    public let dtSec: TimeInterval
    public let avgSpeedKmh: Double
    public let distanceKm: Double
    public let gearRaw: Int?
}

/// Complete Phase 1A behavior & data-quality analytics report for a `RecordedTrip`.
/// Explicitly separates authoritative `RecordedTrip.summary` metrics from track-derived metrics.
public struct RideBehaviorAnalysis: Equatable, Sendable {
    // Authoritative summary values (read-only mirror of RecordedTrip.summary)
    public let authoritativeSummaryDurationSec: TimeInterval
    public let authoritativeSummaryDistanceKm: Double
    public let authoritativeSummaryMovingDurationSec: TimeInterval?

    // Track interval & data quality metrics
    public let validIntervalCount: Int
    public let gapCount: Int
    public let invalidTimestampPairCount: Int
    public let referenceDurationSec: TimeInterval
    public let observedValidDurationSec: TimeInterval
    public let effectiveMovingDurationSec: TimeInterval
    public let effectiveStoppedDurationSec: TimeInterval
    public let unknownDurationSec: TimeInterval
    public let dataCoverageRatio: Double
    public let movingRatio: Double?
    public let confidence: RideAnalyticsConfidence

    // Stop events & continuous riding
    public let stopEvents: [RideStopEvent]
    public let stopCount: Int
    public let totalConfirmedStopDurationSec: TimeInterval
    public let averageStopDurationSec: TimeInterval?
    public let longestStopDurationSec: TimeInterval?
    public let stopsPerKm: Double?
    public let longestContinuousRideDurationSec: TimeInterval
    public let longestContinuousRideDistanceKm: Double

    // Time-weighted moving speed percentiles
    public let speedP50Kmh: Double?
    public let speedP85Kmh: Double?
    public let speedP95Kmh: Double?

    // Distributions
    public let speedZones: [RideSpeedZoneStat]
    public let gearDistribution: [RideGearStat]
    public let knownGearDurationSec: TimeInterval
    public let gearCoverageRatio: Double
}

/// Pure, stateless, offline analyzer for Phase 1A ride behavior & valid-interval infrastructure.
public enum RideBehaviorAnalyzer {

    /// Extracts validated contiguous intervals and gap/invalid counters from raw track points.
    /// Reusable by Phase 1B (power/energy) and Phase 1C (splits/battery) without duplicating gap logic.
    public static func extractValidIntervals(
        from points: [TripTrackPoint],
        thresholds: RideAnalyticsThresholds = .default
    ) -> (intervals: [RideValidInterval], gapCount: Int, gapDurationSec: TimeInterval, invalidTimestampPairCount: Int) {
        guard points.count >= 2 else {
            return ([], 0, 0.0, 0)
        }
        var intervals: [RideValidInterval] = []
        intervals.reserveCapacity(points.count - 1)
        var gapCount = 0
        var gapDurationSec = 0.0
        var invalidPairs = 0

        var lastGoodIdx: Int? = nil
        var lastMonotonicTimestamp: TimeInterval? = nil
        var inBrokenSpan = false

        for idx in points.indices {
            let curr = points[idx]
            // Non-finite timestamp cannot be ordered on the timeline; break continuity.
            guard curr.timestamp.isFinite else {
                invalidPairs += 1
                lastGoodIdx = nil
                continue
            }
            // Duplicate or out-of-order timestamp: deduplicate without breaking the monotonic chain.
            if let prevTime = lastMonotonicTimestamp, curr.timestamp <= prevTime {
                invalidPairs += 1
                continue
            }

            let speedValid = curr.speedKmh.isFinite && curr.speedKmh >= 0
            if !speedValid {
                invalidPairs += 1
                if let prevTime = lastMonotonicTimestamp {
                    gapDurationSec += (curr.timestamp - prevTime)
                    if !inBrokenSpan {
                        gapCount += 1
                        inBrokenSpan = true
                    }
                }
                lastMonotonicTimestamp = curr.timestamp
                lastGoodIdx = nil
                continue
            }

            if let prevIdx = lastGoodIdx {
                let prev = points[prevIdx]
                let dt = curr.timestamp - prev.timestamp
                if dt > thresholds.maxContinuousGapSec {
                    gapCount += 1
                    gapDurationSec += dt
                } else {
                    let avgSpeed = (prev.speedKmh + curr.speedKmh) * 0.5
                    let distKm = (avgSpeed * dt) / 3600.0
                    intervals.append(
                        RideValidInterval(
                            startIndex: prevIdx,
                            endIndex: idx,
                            startTimestamp: prev.timestamp,
                            endTimestamp: curr.timestamp,
                            dtSec: dt,
                            avgSpeedKmh: avgSpeed,
                            distanceKm: distKm,
                            gearRaw: prev.gearRaw
                        )
                    )
                }
            } else if let prevTime = lastMonotonicTimestamp {
                // Recovering after one or more invalid-speed samples: preserve missing time as a gap.
                gapDurationSec += (curr.timestamp - prevTime)
                if !inBrokenSpan {
                    gapCount += 1
                }
                inBrokenSpan = false
            }
            lastMonotonicTimestamp = curr.timestamp
            lastGoodIdx = idx
        }
        return (intervals, gapCount, gapDurationSec, invalidPairs)
    }

    /// Computes full Phase 1A ride behavior & data-quality analytics for a `RecordedTrip`.
    public static func analyze(
        trip: RecordedTrip,
        thresholds: RideAnalyticsThresholds = .default
    ) -> RideBehaviorAnalysis {
        let points = trip.trackPoints
        let authDuration = trip.summary.durationSec.isFinite ? max(0.0, trip.summary.durationSec) : 0.0
        let authDistance = trip.summary.distanceKm.isFinite ? max(0.0, trip.summary.distanceKm) : 0.0
        let authMoving = trip.summary.movingDurationSec.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }

        let extracted = extractValidIntervals(from: points, thresholds: thresholds)
        let intervals = extracted.intervals

        var observedValidDur = 0.0
        var knownClassifiedDist = 0.0
        var effectiveMovingDur = 0.0
        var effectiveStoppedDur = 0.0
        var ambiguousTransitionDur = 0.0

        var zoneDur: [RideSpeedZone: Double] = [:]
        var zoneDist: [RideSpeedZone: Double] = [:]
        var gearDur: [Int: Double] = [:]
        var gearDist: [Int: Double] = [:]
        var knownGearDur = 0.0
        var knownGearDist = 0.0
        var movingSpeedSamples: [(speed: Double, weight: Double)] = []
        movingSpeedSamples.reserveCapacity(intervals.count)

        for iv in intervals {
            observedValidDur += iv.dtSec

            if iv.avgSpeedKmh >= thresholds.movingSpeedThresholdKmh {
                effectiveMovingDur += iv.dtSec
                movingSpeedSamples.append((iv.avgSpeedKmh, iv.dtSec))
            } else if iv.avgSpeedKmh < thresholds.enterStopSpeedKmh {
                effectiveStoppedDur += iv.dtSec
            } else {
                ambiguousTransitionDur += iv.dtSec
            }

            if let zone = RideSpeedZone.classify(
                speedKmh: iv.avgSpeedKmh,
                enterStopThresholdKmh: thresholds.enterStopSpeedKmh,
                movingThresholdKmh: thresholds.movingSpeedThresholdKmh
            ) {
                zoneDur[zone, default: 0.0] += iv.dtSec
                zoneDist[zone, default: 0.0] += iv.distanceKm
                knownClassifiedDist += iv.distanceKm
            }

            if let g = iv.gearRaw {
                gearDur[g, default: 0.0] += iv.dtSec
                gearDist[g, default: 0.0] += iv.distanceKm
                knownGearDur += iv.dtSec
                knownGearDist += iv.distanceKm
            }
        }

        let (stops, longestRideDur, longestRideDist) = detectStopsAndContinuousRide(
            intervals: intervals,
            points: points,
            thresholds: thresholds
        )

        let totalTrackSpan = observedValidDur + extracted.gapDurationSec
        let refDuration = max(authDuration, totalTrackSpan)
        let uncoveredBoundary = max(0.0, refDuration - totalTrackSpan)
        let unknownDur = extracted.gapDurationSec + ambiguousTransitionDur + uncoveredBoundary
        let knownClassifiedDur = effectiveMovingDur + effectiveStoppedDur
        let coverageRatio = refDuration > 0 ? min(1.0, max(0.0, knownClassifiedDur / refDuration)) : 0.0
        let movingRatio: Double? = knownClassifiedDur > 0 ? (effectiveMovingDur / knownClassifiedDur) : nil

        let confidence: RideAnalyticsConfidence
        if intervals.isEmpty || coverageRatio < thresholds.insufficientConfidenceCoverageThreshold {
            confidence = .insufficient
        } else if coverageRatio < thresholds.mediumConfidenceCoverageThreshold {
            confidence = .low
        } else if coverageRatio < thresholds.highConfidenceCoverageThreshold {
            confidence = .medium
        } else {
            confidence = .high
        }

        let totalConfirmedStopDur = stops.reduce(0.0) { $0 + $1.durationSec }
        let avgStopDur: Double? = stops.isEmpty ? nil : (totalConfirmedStopDur / Double(stops.count))
        let longestStopDur: TimeInterval? = stops.map(\.durationSec).max()
        let stopsPerKm: Double? = authDistance >= 0.5 ? (Double(stops.count) / authDistance) : nil

        let speedZones = RideSpeedZone.allCases.map { z in
            let d = zoneDur[z] ?? 0.0
            let dist = zoneDist[z] ?? 0.0
            return RideSpeedZoneStat(
                zone: z,
                durationSec: d,
                timeRatio: knownClassifiedDur > 0 ? (d / knownClassifiedDur) : 0.0,
                distanceKm: dist,
                distanceRatio: knownClassifiedDist > 0 ? (dist / knownClassifiedDist) : 0.0
            )
        }

        let gearStats = gearDur.keys.sorted().map { g in
            let d = gearDur[g] ?? 0.0
            let dist = gearDist[g] ?? 0.0
            return RideGearStat(
                gearRaw: g,
                durationSec: d,
                timeRatio: knownGearDur > 0 ? (d / knownGearDur) : 0.0,
                distanceKm: dist,
                distanceRatio: knownGearDist > 0 ? (dist / knownGearDist) : 0.0
            )
        }

        return RideBehaviorAnalysis(
            authoritativeSummaryDurationSec: authDuration,
            authoritativeSummaryDistanceKm: authDistance,
            authoritativeSummaryMovingDurationSec: authMoving,
            validIntervalCount: intervals.count,
            gapCount: extracted.gapCount,
            invalidTimestampPairCount: extracted.invalidTimestampPairCount,
            referenceDurationSec: refDuration,
            observedValidDurationSec: observedValidDur,
            effectiveMovingDurationSec: effectiveMovingDur,
            effectiveStoppedDurationSec: effectiveStoppedDur,
            unknownDurationSec: unknownDur,
            dataCoverageRatio: coverageRatio,
            movingRatio: movingRatio,
            confidence: confidence,
            stopEvents: stops,
            stopCount: stops.count,
            totalConfirmedStopDurationSec: totalConfirmedStopDur,
            averageStopDurationSec: avgStopDur,
            longestStopDurationSec: longestStopDur,
            stopsPerKm: stopsPerKm,
            longestContinuousRideDurationSec: longestRideDur,
            longestContinuousRideDistanceKm: longestRideDist,
            speedP50Kmh: weightedQuantile(samples: movingSpeedSamples, quantile: 0.50),
            speedP85Kmh: weightedQuantile(samples: movingSpeedSamples, quantile: 0.85),
            speedP95Kmh: weightedQuantile(samples: movingSpeedSamples, quantile: 0.95),
            speedZones: speedZones,
            gearDistribution: gearStats,
            knownGearDurationSec: knownGearDur,
            gearCoverageRatio: observedValidDur > 0 ? (knownGearDur / observedValidDur) : 0.0
        )
    }

    // MARK: - Private Helpers

    private static func detectStopsAndContinuousRide(
        intervals: [RideValidInterval],
        points: [TripTrackPoint],
        thresholds: RideAnalyticsThresholds
    ) -> (stops: [RideStopEvent], longestRideDur: TimeInterval, longestRideDist: Double) {
        enum StopState {
            case riding
            case candidate(start: TimeInterval, end: TimeInterval, dur: TimeInterval, lat: Double?, lon: Double?)
            case stopped(
                start: TimeInterval,
                end: TimeInterval,
                stopDur: TimeInterval,
                pendingMoveDur: TimeInterval,
                pendingMoveDist: Double,
                pendingFastExitDur: TimeInterval,
                lat: Double?,
                lon: Double?
            )
        }

        var stops: [RideStopEvent] = []
        var state: StopState = .riding
        var curRideDur = 0.0
        var curRideDist = 0.0
        var maxRideDur = 0.0
        var maxRideDist = 0.0
        var prevEndIdx: Int? = nil

        func flushActiveStop() {
            if case .stopped(let s, let e, let stopDur, _, _, _, let lat, let lon) = state {
                if stopDur >= thresholds.minStopDurationSec {
                    stops.append(RideStopEvent(startTimestamp: s, endTimestamp: e, durationSec: stopDur, latitude: lat, longitude: lon))
                }
            }
            state = .riding
        }

        func validCoord(at idx: Int) -> (Double?, Double?) {
            let p = points[idx]
            return TripGeoMath.isValidCoordinate(latitude: p.latitude, longitude: p.longitude)
                ? (p.latitude, p.longitude)
                : (nil, nil)
        }

        func hasMovedFarEnough(anchorLat: Double?, anchorLon: Double?, toIndex idx: Int) -> Bool {
            guard let aLat = anchorLat, let aLon = anchorLon else { return false }
            let (cLat, cLon) = validCoord(at: idx)
            guard let cLat, let cLon else { return false }
            return TripGeoMath.haversineMeters(lat1: aLat, lon1: aLon, lat2: cLat, lon2: cLon) >= thresholds.exitStopMinDisplacementMeters
        }

        func startStopCandidate(from iv: RideValidInterval) {
            let (lat, lon) = validCoord(at: iv.startIndex)
            if iv.dtSec >= thresholds.minStopDurationSec {
                state = .stopped(
                    start: iv.startTimestamp,
                    end: iv.endTimestamp,
                    stopDur: iv.dtSec,
                    pendingMoveDur: 0.0,
                    pendingMoveDist: 0.0,
                    pendingFastExitDur: 0.0,
                    lat: lat,
                    lon: lon
                )
                curRideDur = 0.0
                curRideDist = 0.0
            } else {
                state = .candidate(start: iv.startTimestamp, end: iv.endTimestamp, dur: iv.dtSec, lat: lat, lon: lon)
            }
        }

        for iv in intervals {
            // Break state cleanly across telemetry gaps or invalid-speed breaks (non-adjacent point indices).
            if let lastEnd = prevEndIdx, iv.startIndex != lastEnd {
                flushActiveStop()
                curRideDur = 0.0
                curRideDist = 0.0
            }
            prevEndIdx = iv.endIndex

            let isClearStop = iv.avgSpeedKmh < thresholds.enterStopSpeedKmh
            let isGrayZone = !isClearStop && iv.avgSpeedKmh < thresholds.movingSpeedThresholdKmh
            let isAboveExit = iv.avgSpeedKmh >= thresholds.exitStopSpeedKmh
            let isLowMoving = !isClearStop && !isGrayZone && !isAboveExit

            switch state {
            case .riding:
                if isClearStop {
                    startStopCandidate(from: iv)
                } else if isLowMoving || isAboveExit {
                    curRideDur += iv.dtSec
                    curRideDist += iv.distanceKm
                    maxRideDur = max(maxRideDur, curRideDur)
                    maxRideDist = max(maxRideDist, curRideDist)
                }
                // Gray zone [enterStopSpeedKmh, movingSpeedThresholdKmh) is unknown: neither stop nor riding.

            case .candidate(let s, _, let dur, let lat, let lon):
                if isClearStop {
                    let newDur = dur + iv.dtSec
                    if newDur >= thresholds.minStopDurationSec {
                        state = .stopped(
                            start: s,
                            end: iv.endTimestamp,
                            stopDur: newDur,
                            pendingMoveDur: 0.0,
                            pendingMoveDist: 0.0,
                            pendingFastExitDur: 0.0,
                            lat: lat,
                            lon: lon
                        )
                        curRideDur = 0.0
                        curRideDist = 0.0
                    } else {
                        state = .candidate(start: s, end: iv.endTimestamp, dur: newDur, lat: lat, lon: lon)
                    }
                } else if isGrayZone {
                    // Gray zone never counts toward stop confirmation; cancel unconfirmed candidate.
                    state = .riding
                } else {
                    // Valid moving ([2.0, 2.5) or >= 2.5): cancel unconfirmed candidate and record continuous ride.
                    state = .riding
                    curRideDur += iv.dtSec
                    curRideDist += iv.distanceKm
                    maxRideDur = max(maxRideDur, curRideDur)
                    maxRideDist = max(maxRideDist, curRideDist)
                }

            case .stopped(let s, let e, let stopDur, let pendingMoveDur, let pendingMoveDist, let pendingFastExitDur, let lat, let lon):
                if isClearStop {
                    // Fallback to clear stop before exit confirmation: preserve single stop event without splitting,
                    // accumulating only clear-stop duration (never adding unconfirmed blip duration to stopDur).
                    state = .stopped(
                        start: s,
                        end: iv.endTimestamp,
                        stopDur: stopDur + iv.dtSec,
                        pendingMoveDur: 0.0,
                        pendingMoveDist: 0.0,
                        pendingFastExitDur: 0.0,
                        lat: lat,
                        lon: lon
                    )
                } else if isGrayZone {
                    // Never swallow gray-zone unknown time into a confirmed stop or pending ride.
                    flushActiveStop()
                } else if isLowMoving {
                    // [2.0, 2.5): buffer continuous valid moving time/distance and check displacement exit;
                    // reset >= exitStopSpeedKmh fast-exit timer without lowering the speed threshold.
                    let nextMoveDur = pendingMoveDur + iv.dtSec
                    let nextMoveDist = pendingMoveDist + iv.distanceKm
                    if hasMovedFarEnough(anchorLat: lat, anchorLon: lon, toIndex: iv.endIndex) {
                        flushActiveStop()
                        curRideDur = nextMoveDur
                        curRideDist = nextMoveDist
                        maxRideDur = max(maxRideDur, curRideDur)
                        maxRideDist = max(maxRideDist, curRideDist)
                    } else {
                        state = .stopped(
                            start: s,
                            end: e,
                            stopDur: stopDur,
                            pendingMoveDur: nextMoveDur,
                            pendingMoveDist: nextMoveDist,
                            pendingFastExitDur: 0.0,
                            lat: lat,
                            lon: lon
                        )
                    }
                } else {
                    // isAboveExit (>= 2.5): advance both continuous valid moving buffer and fast-exit confirmation timer.
                    let nextMoveDur = pendingMoveDur + iv.dtSec
                    let nextMoveDist = pendingMoveDist + iv.distanceKm
                    let nextFastExitDur = pendingFastExitDur + iv.dtSec
                    if nextFastExitDur >= thresholds.exitStopMinDurationSec || hasMovedFarEnough(anchorLat: lat, anchorLon: lon, toIndex: iv.endIndex) {
                        flushActiveStop()
                        curRideDur = nextMoveDur
                        curRideDist = nextMoveDist
                        maxRideDur = max(maxRideDur, curRideDur)
                        maxRideDist = max(maxRideDist, curRideDist)
                    } else {
                        state = .stopped(
                            start: s,
                            end: e,
                            stopDur: stopDur,
                            pendingMoveDur: nextMoveDur,
                            pendingMoveDist: nextMoveDist,
                            pendingFastExitDur: nextFastExitDur,
                            lat: lat,
                            lon: lon
                        )
                    }
                }
            }
        }
        flushActiveStop()
        return (stops, maxRideDur, maxRideDist)
    }

    private static func weightedQuantile(
        samples: [(speed: Double, weight: Double)],
        quantile: Double
    ) -> Double? {
        let totalWeight = samples.reduce(0.0) { $0 + $1.weight }
        guard totalWeight > 0 else { return nil }
        let sorted = samples.sorted { $0.speed < $1.speed }
        let target = min(1.0, max(0.0, quantile)) * totalWeight
        var cumulative = 0.0
        for item in sorted {
            cumulative += item.weight
            if cumulative + 1e-12 >= target {
                return item.speed
            }
        }
        return sorted.last?.speed
    }
}
