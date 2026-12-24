// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

import Foundation

/// Standard distance-split presets (km) for Phase 1C offline split analytics.
public enum RideSplitLengthPreset: Double, CaseIterable, Codable, Sendable, Equatable {
    case m500 = 0.5
    case km1 = 1.0
    case km2 = 2.0
    case km5 = 5.0
}

public struct RideSplitConfig: Equatable, Sendable {
    public let splitLengthKm: Double
    public let thresholds: RideAnalyticsThresholds
    public let powerEnergyConfig: RidePowerEnergyConfig
    public let elevationHysteresisMeters: Double
    public let minCoverageRatio: Double
    public let minDistanceForEfficiencyKm: Double

    public init(
        splitLengthKm: Double = RideSplitLengthPreset.km1.rawValue,
        thresholds: RideAnalyticsThresholds = .default,
        powerEnergyConfig: RidePowerEnergyConfig = .default,
        elevationHysteresisMeters: Double = RideElevationAccumulator.defaultElevationHysteresisMeters,
        minCoverageRatio: Double = 0.85,
        minDistanceForEfficiencyKm: Double = 0.10
    ) {
        self.splitLengthKm = max(0.05, splitLengthKm.isFinite ? splitLengthKm : 1.0)
        self.thresholds = thresholds
        self.powerEnergyConfig = powerEnergyConfig
        self.elevationHysteresisMeters = max(
            0.0,
            elevationHysteresisMeters.isFinite ? elevationHysteresisMeters : RideElevationAccumulator.defaultElevationHysteresisMeters
        )
        self.minCoverageRatio = min(1.0, max(0.0, minCoverageRatio))
        self.minDistanceForEfficiencyKm = max(0.0, minDistanceForEfficiencyKm)
    }

    public init(preset: RideSplitLengthPreset, thresholds: RideAnalyticsThresholds = .default) {
        self.init(splitLengthKm: preset.rawValue, thresholds: thresholds)
    }

    public static let `default` = RideSplitConfig()
}

public struct RideSplitSegment: Codable, Sendable, Equatable {
    public let index: Int
    public let startDistanceKm: Double
    public let endDistanceKm: Double
    public let targetDistanceKm: Double
    public let actualDistanceKm: Double
    public let isPartialTail: Bool
    public let startTimestamp: TimeInterval
    public let endTimestamp: TimeInterval
    public let validDurationSec: TimeInterval
    public let movingDurationSec: TimeInterval
    public let stoppedDurationSec: TimeInterval
    public let grayZoneDurationSec: TimeInterval
    public let avgSpeedKmh: Double?
    public let movingAvgSpeedKmh: Double?
    public let maxSpeedKmh: Double
    public let validPowerDurationSec: TimeInterval
    public let powerCoverageRatio: Double
    public let avgDischargePowerWatts: Double?
    public let avgNetPowerWatts: Double?
    public let consumedWh: Double?
    public let regenWh: Double?
    public let netWh: Double?
    public let whPerKm: Double?
    public let powerUnavailableReason: RideMetricUnavailableReason?
    public let efficiencyUnavailableReason: RideMetricUnavailableReason?
    public let elevationCoverageRatio: Double
    public let elevationGainMeters: Double?
    public let elevationLossMeters: Double?
    public let elevationUnavailableReason: RideMetricUnavailableReason?
    public let stopCount: Int
    /// Real observed in-segment integer SOC samples only (no interpolation; UI must not sum per-segment `socDeltaPercent`).
    public let startSocPercent: Int?
    public let endSocPercent: Int?
    public let socDeltaPercent: Int?
}

public struct RideSplitTotalsCheck: Codable, Sendable, Equatable {
    public let trackDistanceKm: Double
    public let splitsDistanceKm: Double
    public let trackValidDurationSec: TimeInterval
    public let splitsValidDurationSec: TimeInterval
    public let trackMovingDurationSec: TimeInterval
    public let splitsMovingDurationSec: TimeInterval
    public let trackStoppedDurationSec: TimeInterval
    public let splitsStoppedDurationSec: TimeInterval
    public let trackConsumedWh: Double
    public let splitsConsumedWh: Double
    public let trackRegenWh: Double
    public let splitsRegenWh: Double
    public let trackElevationGainMeters: Double
    public let splitsElevationGainMeters: Double
    public let trackElevationLossMeters: Double
    public let splitsElevationLossMeters: Double
    public let trackStopCount: Int
    public let splitsStopCount: Int
}

public struct RideSplitReport: Codable, Sendable, Equatable {
    public let splitLengthKm: Double
    public let segments: [RideSplitSegment]
    public let totalsCheck: RideSplitTotalsCheck
    public let unavailableReason: RideMetricUnavailableReason?
}

public enum RideSplitAnalyzer {

    private struct SegmentBuilder {
        let index: Int
        let startDistanceKm: Double
        let targetDistanceKm: Double
        var distanceKm = 0.0
        var startTimestamp: TimeInterval?
        var endTimestamp: TimeInterval?
        var validDurationSec = 0.0, movingDurationSec = 0.0, stoppedDurationSec = 0.0, grayZoneDurationSec = 0.0
        var movingDistanceKm = 0.0, maxSpeedKmh = 0.0
        var validPowerDurationSec = 0.0, dischargeDurationSec = 0.0, dischargeWattSec = 0.0, netWattSec = 0.0
        var consumedWh = 0.0, regenWh = 0.0
        var validElevationDurationSec = 0.0, elevationGainMeters = 0.0, elevationLossMeters = 0.0
        var stopCount = 0
        var startSocPercent: Int?, endSocPercent: Int?

        mutating func recordSoc(_ raw: Int?) {
            guard let soc = raw, (0...100).contains(soc) else { return }
            if startSocPercent == nil { startSocPercent = soc }
            endSocPercent = soc
        }
    }

    public static func analyze(trip: RecordedTrip, config: RideSplitConfig = .default) -> RideSplitReport {
        let points = trip.trackPoints
        let intervals = RideBehaviorAnalyzer.extractValidIntervals(from: points, thresholds: config.thresholds).intervals
        let splitLen = config.splitLengthKm

        guard !intervals.isEmpty else {
            let zero = RideSplitTotalsCheck(
                trackDistanceKm: 0, splitsDistanceKm: 0, trackValidDurationSec: 0, splitsValidDurationSec: 0,
                trackMovingDurationSec: 0, splitsMovingDurationSec: 0, trackStoppedDurationSec: 0, splitsStoppedDurationSec: 0,
                trackConsumedWh: 0, splitsConsumedWh: 0, trackRegenWh: 0, splitsRegenWh: 0,
                trackElevationGainMeters: 0, splitsElevationGainMeters: 0,
                trackElevationLossMeters: 0, splitsElevationLossMeters: 0, trackStopCount: 0, splitsStopCount: 0
            )
            return RideSplitReport(splitLengthKm: splitLen, segments: [], totalsCheck: zero, unavailableReason: .noValidTrackIntervals)
        }

        let behavior = RideBehaviorAnalyzer.analyze(trip: trip, thresholds: config.thresholds)
        let pCfg = config.powerEnergyConfig, thr = config.thresholds
        var builders: [SegmentBuilder] = []
        var active = SegmentBuilder(index: 1, startDistanceKm: 0.0, targetDistanceKm: splitLen)

        var trackDistanceKm = 0.0, trackValidDur = 0.0, trackMovingDur = 0.0, trackStoppedDur = 0.0
        var trackConsumedWh = 0.0, trackRegenWh = 0.0, trackElevGain = 0.0, trackElevLoss = 0.0
        var prevEndIdx: Int?
        var elevAccumulator = RideElevationAccumulator(
            hysteresisOverrideMeters: config.elevationHysteresisMeters,
            minMovingSpeedKmh: RideElevationAccumulator.defaultMinMovingSpeedKmh,
            maxContinuousGapSec: config.thresholds.maxContinuousGapSec
        )

        func advanceSegmentIfFull() {
            if active.distanceKm + 1e-12 >= splitLen {
                builders.append(active)
                let nextIdx = builders.count + 1
                active = SegmentBuilder(index: nextIdx, startDistanceKm: Double(nextIdx - 1) * splitLen, targetDistanceKm: splitLen)
            }
        }

        for iv in intervals {
            if let lastEnd = prevEndIdx, iv.startIndex != lastEnd {
                elevAccumulator.breakContinuity()
            }
            prevEndIdx = iv.endIndex

            let p0 = points[iv.startIndex], p1 = points[iv.endIndex]
            let isMoving = iv.avgSpeedKmh >= thr.movingSpeedThresholdKmh
            let isStopped = iv.avgSpeedKmh < thr.enterStopSpeedKmh

            trackDistanceKm += iv.distanceKm
            trackValidDur += iv.dtSec
            if isMoving { trackMovingDur += iv.dtSec } else if isStopped { trackStoppedDur += iv.dtSec }

            let powerValid = iv.dtSec <= pCfg.maxPowerGapSec && (p0.powerWatts?.isFinite ?? false) && (p1.powerWatts?.isFinite ?? false)
            let p0Db = powerValid ? RidePowerAnalyzer.applyDeadband(p0.powerWatts!, threshold: pCfg.powerDeadbandWatts) : 0.0
            let p1Db = powerValid ? RidePowerAnalyzer.applyDeadband(p1.powerWatts!, threshold: pCfg.powerDeadbandWatts) : 0.0
            if powerValid {
                let fullStep = EnergyCredibilityPolicy.trapezoidalEnergyWh(prevPowerW: p0Db, currentPowerW: p1Db, dtSec: iv.dtSec)
                trackConsumedWh += fullStep.dischargeWh
                trackRegenWh += fullStep.regenWh
            }

            // Unified elevation hysteresis & low-speed freeze evaluated strictly once per raw interval
            // (invariant across split presets and identical to live CustomRideSessionHub accumulation).
            let elevValid = RideElevationAccumulator.isValidAltitude(p0.altitudeMeters, treatZeroAsInvalid: true)
                && RideElevationAccumulator.isValidAltitude(p1.altitudeMeters, treatZeroAsInvalid: true)
            var ivElevGain = 0.0, ivElevLoss = 0.0
            if elevValid {
                if elevAccumulator.anchorAltitudeMeters == nil {
                    _ = elevAccumulator.ingest(
                        altitudeMeters: p0.altitudeMeters,
                        source: .gps,
                        speedKmh: iv.avgSpeedKmh,
                        timestamp: iv.startTimestamp,
                        treatZeroAsInvalid: true
                    )
                }
                let stepElev = elevAccumulator.ingest(
                    altitudeMeters: p1.altitudeMeters,
                    source: .gps,
                    speedKmh: iv.avgSpeedKmh,
                    timestamp: iv.endTimestamp,
                    treatZeroAsInvalid: true
                )
                ivElevGain = stepElev.gainDelta
                ivElevLoss = stepElev.lossDelta
                trackElevGain += ivElevGain
                trackElevLoss += ivElevLoss
            } else {
                elevAccumulator.breakContinuity()
            }

            func accumulate(
                t0: TimeInterval, t1: TimeInterval, subDt: TimeInterval, subDist: Double,
                v0: Double, v1: Double, pw0: Double, pw1: Double,
                subElevGain: Double, subElevLoss: Double, atStart: Bool, atEnd: Bool
            ) {
                if active.startTimestamp == nil { active.startTimestamp = t0 }
                active.endTimestamp = t1
                active.distanceKm += subDist
                active.validDurationSec += subDt
                if isMoving { active.movingDurationSec += subDt; active.movingDistanceKm += subDist }
                else if isStopped { active.stoppedDurationSec += subDt }
                else { active.grayZoneDurationSec += subDt }
                active.maxSpeedKmh = max(active.maxSpeedKmh, max(v0, v1))

                if powerValid {
                    let step = EnergyCredibilityPolicy.trapezoidalEnergyWh(prevPowerW: pw0, currentPowerW: pw1, dtSec: subDt)
                    active.validPowerDurationSec += subDt
                    active.consumedWh += step.dischargeWh
                    active.regenWh += step.regenWh
                    active.netWattSec += 0.5 * (pw0 + pw1) * subDt
                    let pos = positiveIntegralAndDuration(v0: pw0, v1: pw1, dt: subDt)
                    active.dischargeWattSec += pos.integral
                    active.dischargeDurationSec += pos.duration
                }

                if elevValid {
                    active.validElevationDurationSec += subDt
                    active.elevationGainMeters += subElevGain
                    active.elevationLossMeters += subElevLoss
                }
                if atStart { active.recordSoc(p0.socPercent) }
                if atEnd { active.recordSoc(p1.socPercent) }
            }

            if iv.distanceKm <= 1e-12 {
                // Keep trailing/stationary zero-distance intervals on current segment (prevents 0-km ghost tail).
                accumulate(
                    t0: iv.startTimestamp, t1: iv.endTimestamp, subDt: iv.dtSec, subDist: 0.0,
                    v0: p0.speedKmh, v1: p1.speedKmh, pw0: p0Db, pw1: p1Db,
                    subElevGain: ivElevGain, subElevLoss: ivElevLoss, atStart: true, atEnd: true
                )
                continue
            }

            var remDist = iv.distanceKm, remDt = iv.dtSec, remGain = ivElevGain, remLoss = ivElevLoss
            var curT = iv.startTimestamp, curV = p0.speedKmh, curP = p0Db, isFirstSub = true
            while remDist > 1e-12 {
                advanceSegmentIfFull()
                let room = max(0.0, splitLen - active.distanceKm)
                let takeAll = remDist <= room + 1e-12
                let u = takeAll ? 1.0 : min(1.0, room / remDist)
                let subDist = takeAll ? remDist : room
                let subDt = remDt * u
                let subGain = takeAll ? remGain : (remGain * u)
                let subLoss = takeAll ? remLoss : (remLoss * u)
                let nextT = takeAll ? iv.endTimestamp : (curT + subDt)
                let nextV = takeAll ? p1.speedKmh : (curV + (p1.speedKmh - curV) * u)
                let nextP = takeAll ? p1Db : (curP + (p1Db - curP) * u)

                accumulate(
                    t0: curT, t1: nextT, subDt: subDt, subDist: subDist,
                    v0: curV, v1: nextV, pw0: curP, pw1: nextP,
                    subElevGain: subGain, subElevLoss: subLoss, atStart: isFirstSub, atEnd: takeAll
                )
                remDist = takeAll ? 0.0 : max(0.0, remDist - subDist)
                remDt = takeAll ? 0.0 : max(0.0, remDt - subDt)
                remGain = takeAll ? 0.0 : max(0.0, remGain - subGain)
                remLoss = takeAll ? 0.0 : max(0.0, remLoss - subLoss)
                curT = nextT; curV = nextV; curP = nextP; isFirstSub = false
            }
        }

        if active.validDurationSec > 0 || builders.isEmpty { builders.append(active) }

        // Assign each confirmed stop uniquely by startTimestamp (exact boundary -> later segment).
        for stop in behavior.stopEvents {
            let idx = builders.lastIndex(where: { ($0.startTimestamp ?? .infinity) <= stop.startTimestamp + 1e-9 }) ?? 0
            builders[idx].stopCount += 1
        }

        var splitsDist = 0.0, splitsValid = 0.0, splitsMoving = 0.0, splitsStopped = 0.0
        var splitsConsumed = 0.0, splitsRegen = 0.0, splitsElevGain = 0.0, splitsElevLoss = 0.0
        var splitsStops = 0

        let segments: [RideSplitSegment] = builders.map { b in
            splitsDist += b.distanceKm; splitsValid += b.validDurationSec
            splitsMoving += b.movingDurationSec; splitsStopped += b.stoppedDurationSec
            splitsConsumed += b.consumedWh; splitsRegen += b.regenWh
            splitsElevGain += b.elevationGainMeters; splitsElevLoss += b.elevationLossMeters
            splitsStops += b.stopCount

            let powerCov = b.validDurationSec > 0 ? min(1.0, b.validPowerDurationSec / b.validDurationSec) : 0.0
            let hasPower = b.validPowerDurationSec > 0
            let (whPerKm, effReason) = segmentEfficiency(
                hasPower: hasPower, distanceKm: b.distanceKm, powerCov: powerCov,
                consumedWh: b.consumedWh, regenWh: b.regenWh, config: config
            )
            let elevCov = b.validDurationSec > 0 ? min(1.0, b.validElevationDurationSec / b.validDurationSec) : 0.0
            let elevAvailable = b.validElevationDurationSec > 0 && elevCov + 1e-12 >= config.minCoverageRatio
            let elevReason: RideMetricUnavailableReason? = elevAvailable
                ? nil : (b.validElevationDurationSec <= 0 ? .noElevationData : .insufficientCoverage)

            return RideSplitSegment(
                index: b.index, startDistanceKm: b.startDistanceKm, endDistanceKm: b.startDistanceKm + b.distanceKm,
                targetDistanceKm: b.targetDistanceKm, actualDistanceKm: b.distanceKm,
                isPartialTail: b.distanceKm < splitLen - 1e-9,
                startTimestamp: b.startTimestamp ?? intervals[0].startTimestamp,
                endTimestamp: b.endTimestamp ?? intervals[0].endTimestamp,
                validDurationSec: b.validDurationSec, movingDurationSec: b.movingDurationSec,
                stoppedDurationSec: b.stoppedDurationSec, grayZoneDurationSec: b.grayZoneDurationSec,
                avgSpeedKmh: b.validDurationSec > 0 ? (b.distanceKm / (b.validDurationSec / 3600.0)) : nil,
                movingAvgSpeedKmh: b.movingDurationSec > 0 ? (b.movingDistanceKm / (b.movingDurationSec / 3600.0)) : nil,
                maxSpeedKmh: b.maxSpeedKmh, validPowerDurationSec: b.validPowerDurationSec,
                powerCoverageRatio: powerCov,
                avgDischargePowerWatts: b.dischargeDurationSec > 0 ? (b.dischargeWattSec / b.dischargeDurationSec) : nil,
                avgNetPowerWatts: hasPower ? (b.netWattSec / b.validPowerDurationSec) : nil,
                consumedWh: hasPower ? b.consumedWh : nil, regenWh: hasPower ? b.regenWh : nil,
                netWh: hasPower ? (b.consumedWh - b.regenWh) : nil,
                whPerKm: whPerKm, powerUnavailableReason: hasPower ? nil : .noPowerData,
                efficiencyUnavailableReason: effReason, elevationCoverageRatio: elevCov,
                elevationGainMeters: elevAvailable ? b.elevationGainMeters : nil,
                elevationLossMeters: elevAvailable ? b.elevationLossMeters : nil,
                elevationUnavailableReason: elevReason, stopCount: b.stopCount,
                startSocPercent: b.startSocPercent, endSocPercent: b.endSocPercent,
                socDeltaPercent: (b.startSocPercent != nil && b.endSocPercent != nil) ? (b.startSocPercent! - b.endSocPercent!) : nil
            )
        }

        let totals = RideSplitTotalsCheck(
            trackDistanceKm: trackDistanceKm, splitsDistanceKm: splitsDist,
            trackValidDurationSec: trackValidDur, splitsValidDurationSec: splitsValid,
            trackMovingDurationSec: trackMovingDur, splitsMovingDurationSec: splitsMoving,
            trackStoppedDurationSec: trackStoppedDur, splitsStoppedDurationSec: splitsStopped,
            trackConsumedWh: trackConsumedWh, splitsConsumedWh: splitsConsumed,
            trackRegenWh: trackRegenWh, splitsRegenWh: splitsRegen,
            trackElevationGainMeters: trackElevGain, splitsElevationGainMeters: splitsElevGain,
            trackElevationLossMeters: trackElevLoss, splitsElevationLossMeters: splitsElevLoss,
            trackStopCount: behavior.stopCount, splitsStopCount: splitsStops
        )
        return RideSplitReport(splitLengthKm: splitLen, segments: segments, totalsCheck: totals, unavailableReason: nil)
    }

    private static func segmentEfficiency(
        hasPower: Bool, distanceKm: Double, powerCov: Double,
        consumedWh: Double, regenWh: Double, config: RideSplitConfig
    ) -> (Double?, RideMetricUnavailableReason?) {
        if !hasPower { return (nil, .noPowerData) }
        if distanceKm + 1e-12 < config.minDistanceForEfficiencyKm { return (nil, .insufficientDistance) }
        if powerCov + 1e-12 < config.minCoverageRatio { return (nil, .insufficientCoverage) }
        let posNet = max(0.0, consumedWh - regenWh)
        if posNet > 0.01 { return (posNet / distanceKm, nil) }
        if consumedWh > 0.01 { return (consumedWh / distanceKm, nil) }
        return (nil, .noDischargePower)
    }

    private static func positiveIntegralAndDuration(
        v0: Double, v1: Double, dt: TimeInterval
    ) -> (integral: Double, duration: TimeInterval) {
        if v0 <= 0.0 && v1 <= 0.0 { return (0.0, 0.0) }
        if v0 >= 0.0 && v1 >= 0.0 { return (0.5 * (v0 + v1) * dt, dt) }
        let pos = max(v0, v1)
        let dtPos = dt * pos / (abs(v0) + abs(v1))
        return (0.5 * pos * dtPos, dtPos)
    }
}
