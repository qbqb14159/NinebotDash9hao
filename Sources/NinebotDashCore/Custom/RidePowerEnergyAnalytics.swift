// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

import Foundation

// MARK: - Configuration & Shared Types

public enum RideMetricUnavailableReason: String, Codable, Sendable, Equatable {
    case noPowerData
    case noDischargePower
    case noCurrentData
    case insufficientContinuousWindow
    case insufficientCoverage
    case insufficientDistance
    case noValidTrackIntervals
    case noElevationData
    case noVoltageData
    case noCellDeltaData
    case noConfirmedCapacity
    case noDischargeCurrent
}

public struct RidePowerEnergyConfig: Codable, Sendable, Equatable {
    /// Strict offline power/current continuity threshold aligned with `EnergyCredibilityPolicy.maxPowerSampleAgeSec` (2.5s).
    public let maxPowerGapSec: TimeInterval
    /// Endpoint deadband aligned with `CustomRideSessionHub.powerDeadbandWatts` (±15W).
    public let powerDeadbandWatts: Double
    /// Endpoint deadband for BMS pack current (±0.2A).
    public let currentDeadbandAmps: Double
    /// Threshold for high-power duration (default 2000W, matching w2000to3000 + w3000Plus).
    public let highPowerThresholdWatts: Double
    /// Formal sustained peak windows (seconds); each requires a complete valid continuous run >= window.
    public let sustainedPeakWindowsSec: [TimeInterval]
    /// Electricity tariff (CNY/kWh, default 1.60).
    public let electricityPricePerKwh: Double
    /// Charger + battery round-trip charging efficiency (default 0.88 = 88%).
    public let chargingEfficiency: Double
    /// Master toggle for parameterized electricity cost output.
    public let electricityCostEnabled: Bool
    /// Minimum joint speed+power coverage ratio required for moving/stopped & speed-zone energy (default 0.85).
    public let groupedEnergyMinCoverageRatio: Double
    /// Minimum trip/bucket distance (km) required for Wh/km, kWh/100km, and Ah/km (default 0.10 km).
    public let minDistanceForEfficiencyKm: Double

    public init(
        maxPowerGapSec: TimeInterval = EnergyCredibilityPolicy.maxPowerSampleAgeSec,
        powerDeadbandWatts: Double = 15.0,
        currentDeadbandAmps: Double = 0.2,
        highPowerThresholdWatts: Double = 2000.0,
        sustainedPeakWindowsSec: [TimeInterval] = [5.0, 10.0, 30.0, 60.0],
        electricityPricePerKwh: Double = RideAnalyticsThresholds.default.defaultElectricityPricePerKwh,
        chargingEfficiency: Double = RideAnalyticsThresholds.default.defaultChargingEfficiency,
        electricityCostEnabled: Bool = true,
        groupedEnergyMinCoverageRatio: Double = 0.85,
        minDistanceForEfficiencyKm: Double = 0.10
    ) {
        self.maxPowerGapSec = maxPowerGapSec
        self.powerDeadbandWatts = powerDeadbandWatts
        self.currentDeadbandAmps = currentDeadbandAmps
        self.highPowerThresholdWatts = highPowerThresholdWatts
        self.sustainedPeakWindowsSec = sustainedPeakWindowsSec
        self.electricityPricePerKwh = max(0.0, electricityPricePerKwh.isFinite ? electricityPricePerKwh : 0.0)
        self.chargingEfficiency = min(1.0, max(0.1, chargingEfficiency.isFinite ? chargingEfficiency : 0.88))
        self.electricityCostEnabled = electricityCostEnabled
        self.groupedEnergyMinCoverageRatio = min(1.0, max(0.0, groupedEnergyMinCoverageRatio))
        self.minDistanceForEfficiencyKm = max(0.0, minDistanceForEfficiencyKm)
    }

    public static let `default` = RidePowerEnergyConfig()
}

// MARK: - Power Distribution & Sustained Peaks

/// Seven disjoint, exhaustive power zones whose durations sum strictly to `validPowerDurationSec`.
/// Boundaries: regen (< -15), idle [-15, 15], w15to500 (15, 500], w500to1000 (500, 1000],
/// w1000to2000 (1000, 2000], w2000to3000 (2000, 3000], w3000Plus (> 3000).
public enum RidePowerZone: String, CaseIterable, Codable, Sendable, Equatable {
    case regen, idle, w15to500, w500to1000, w1000to2000, w2000to3000, w3000Plus

    public static func classify(watts: Double) -> RidePowerZone {
        if watts < -15.0 { return .regen }
        if watts <= 15.0 { return .idle }
        if watts <= 500.0 { return .w15to500 }
        if watts <= 1000.0 { return .w500to1000 }
        if watts <= 2000.0 { return .w1000to2000 }
        if watts <= 3000.0 { return .w2000to3000 }
        return .w3000Plus
    }
}

public struct RidePowerZoneStat: Codable, Sendable, Equatable {
    public let zone: RidePowerZone
    public let durationSec: TimeInterval
    public let timeRatio: Double

    public init(zone: RidePowerZone, durationSec: TimeInterval, timeRatio: Double) {
        self.zone = zone; self.durationSec = durationSec; self.timeRatio = timeRatio
    }
}

public struct RideSustainedPowerPeak: Codable, Sendable, Equatable {
    public let windowSec: TimeInterval
    public let averageWatts: Double?
    public let startTimestamp: TimeInterval?
    public let endTimestamp: TimeInterval?
    public let unavailableReason: RideMetricUnavailableReason?

    public init(
        windowSec: TimeInterval, averageWatts: Double?,
        startTimestamp: TimeInterval?, endTimestamp: TimeInterval?,
        unavailableReason: RideMetricUnavailableReason?
    ) {
        self.windowSec = windowSec; self.averageWatts = averageWatts
        self.startTimestamp = startTimestamp; self.endTimestamp = endTimestamp
        self.unavailableReason = unavailableReason
    }
}

public struct RidePowerMetrics: Codable, Sendable, Equatable {
    public let validPowerDurationSec: TimeInterval
    public let validPowerIntervalCount: Int
    public let powerGapCount: Int
    public let powerCoverageRatio: Double
    public let dischargeDurationSec: TimeInterval
    public let avgDischargePowerWatts: Double?
    public let avgNetPowerWatts: Double?
    public let peakDischargePowerWatts: Double?
    public let peakRegenPowerWatts: Double?
    public let highPowerThresholdWatts: Double
    public let highPowerDurationSec: TimeInterval
    public let highPowerRatio: Double?
    public let powerZones: [RidePowerZoneStat]
    public let sustainedPeaks: [RideSustainedPowerPeak]
    public let validCurrentDurationSec: TimeInterval
    public let dischargeCurrentDurationSec: TimeInterval
    public let avgDischargeCurrentA: Double?
    public let peakDischargeCurrentA: Double?
    public let unavailableReason: RideMetricUnavailableReason?
}

// MARK: - Power Analyzer

public enum RidePowerAnalyzer {

    struct TimedSample {
        let t: TimeInterval
        let value: Double
    }

    private static let powerZoneBoundaries: [Double] = [-15.0, 15.0, 500.0, 1000.0, 2000.0, 3000.0]

    /// Endpoint deadband matching `CustomRideSessionHub`: `abs(v) > deadband ? v : 0.0`.
    static func applyDeadband(_ value: Double, threshold: Double) -> Double {
        abs(value) > threshold ? value : 0.0
    }

    /// Extracts maximal continuous runs of valid, deadbanded samples with `0 < dt <= maxGapSec`.
    /// Any missing/non-finite value at a valid timestamp breaks continuity.
    static func extractContinuousRuns(
        from points: [TripTrackPoint],
        maxGapSec: TimeInterval,
        deadband: Double,
        extractor: (TripTrackPoint) -> Double?
    ) -> (runs: [[TimedSample]], gapCount: Int, trackSpanSec: TimeInterval) {
        var runs: [[TimedSample]] = []
        var currentRun: [TimedSample] = []
        var gapCount = 0
        var hasSeenValidSample = false
        var lastTimestamp: TimeInterval?
        var firstTimestamp: TimeInterval?

        for pt in points {
            guard pt.timestamp.isFinite else { continue }
            if let prevT = lastTimestamp, pt.timestamp <= prevT { continue }
            if firstTimestamp == nil { firstTimestamp = pt.timestamp }
            lastTimestamp = pt.timestamp

            if let raw = extractor(pt), raw.isFinite {
                let sample = TimedSample(t: pt.timestamp, value: applyDeadband(raw, threshold: deadband))
                if let lastInRun = currentRun.last, sample.t - lastInRun.t <= maxGapSec {
                    currentRun.append(sample)
                } else {
                    if currentRun.count >= 2 { runs.append(currentRun) }
                    if hasSeenValidSample { gapCount += 1 }
                    currentRun = [sample]
                }
                hasSeenValidSample = true
            } else {
                if currentRun.count >= 2 { runs.append(currentRun) }
                currentRun = []
            }
        }
        if currentRun.count >= 2 { runs.append(currentRun) }

        let span = (firstTimestamp != nil && lastTimestamp != nil) ? max(0.0, lastTimestamp! - firstTimestamp!) : 0.0
        return (runs, gapCount, span)
    }

    public static func analyze(
        trip: RecordedTrip,
        config: RidePowerEnergyConfig = .default
    ) -> RidePowerMetrics {
        let powerExtracted = extractContinuousRuns(
            from: trip.trackPoints, maxGapSec: config.maxPowerGapSec,
            deadband: config.powerDeadbandWatts, extractor: \.powerWatts
        )
        let currentExtracted = extractContinuousRuns(
            from: trip.trackPoints, maxGapSec: config.maxPowerGapSec,
            deadband: config.currentDeadbandAmps, extractor: \.currentA
        )

        var validPowerDurationSec = 0.0
        var validPowerIntervalCount = 0
        var dischargeDurationSec = 0.0
        var dischargeWattSec = 0.0
        var totalNetWattSec = 0.0
        var highPowerDurationSec = 0.0
        var peakDischargePowerWatts: Double?
        var peakRegenPowerWatts: Double?
        var zoneDurations: [RidePowerZone: TimeInterval] = Dictionary(
            uniqueKeysWithValues: RidePowerZone.allCases.map { ($0, 0.0) }
        )

        for run in powerExtracted.runs {
            for sample in run {
                if sample.value > 0 {
                    peakDischargePowerWatts = max(peakDischargePowerWatts ?? 0.0, sample.value)
                } else if sample.value < 0 {
                    peakRegenPowerWatts = max(peakRegenPowerWatts ?? 0.0, -sample.value)
                }
            }
            for i in 1..<run.count {
                let p0 = run[i - 1].value, p1 = run[i].value
                let dt = run[i].t - run[i - 1].t
                guard dt > 0 else { continue }

                validPowerDurationSec += dt
                validPowerIntervalCount += 1
                totalNetWattSec += 0.5 * (p0 + p1) * dt

                let pos = positiveIntegralAndDuration(v0: p0, v1: p1, dt: dt)
                dischargeWattSec += pos.integral
                dischargeDurationSec += pos.duration

                highPowerDurationSec += durationAboveThreshold(
                    v0: p0, v1: p1, dt: dt, threshold: config.highPowerThresholdWatts
                )
                accumulatePowerZones(p0: p0, p1: p1, dt: dt, into: &zoneDurations)
            }
        }

        // CustomRideSessionHub convention: currentA < 0 is discharge, currentA > 0 is charge/regen.
        var validCurrentDurationSec = 0.0
        var dischargeCurrentDurationSec = 0.0
        var dischargeAmpSec = 0.0
        var peakDischargeCurrentA: Double?

        for run in currentExtracted.runs {
            for sample in run where sample.value < 0 {
                peakDischargeCurrentA = max(peakDischargeCurrentA ?? 0.0, -sample.value)
            }
            for i in 1..<run.count {
                let c0 = run[i - 1].value, c1 = run[i].value
                let dt = run[i].t - run[i - 1].t
                guard dt > 0 else { continue }
                validCurrentDurationSec += dt
                let dis = positiveIntegralAndDuration(v0: -c0, v1: -c1, dt: dt)
                dischargeAmpSec += dis.integral
                dischargeCurrentDurationSec += dis.duration
            }
        }

        let referenceDurationSec = max(trip.summary.durationSec, powerExtracted.trackSpanSec)
        let powerCoverageRatio = referenceDurationSec > 0
            ? min(1.0, validPowerDurationSec / referenceDurationSec) : 0.0

        let powerZones = RidePowerZone.allCases.map { zone -> RidePowerZoneStat in
            let dur = zoneDurations[zone] ?? 0.0
            return RidePowerZoneStat(
                zone: zone, durationSec: dur,
                timeRatio: validPowerDurationSec > 0 ? dur / validPowerDurationSec : 0.0
            )
        }
        let sustainedPeaks = config.sustainedPeakWindowsSec.map {
            computeSustainedPeak(runs: powerExtracted.runs, windowSec: $0)
        }

        return RidePowerMetrics(
            validPowerDurationSec: validPowerDurationSec,
            validPowerIntervalCount: validPowerIntervalCount,
            powerGapCount: powerExtracted.gapCount,
            powerCoverageRatio: powerCoverageRatio,
            dischargeDurationSec: dischargeDurationSec,
            avgDischargePowerWatts: dischargeDurationSec > 0 ? dischargeWattSec / dischargeDurationSec : nil,
            avgNetPowerWatts: validPowerDurationSec > 0 ? totalNetWattSec / validPowerDurationSec : nil,
            peakDischargePowerWatts: peakDischargePowerWatts,
            peakRegenPowerWatts: peakRegenPowerWatts,
            highPowerThresholdWatts: config.highPowerThresholdWatts,
            highPowerDurationSec: highPowerDurationSec,
            highPowerRatio: validPowerDurationSec > 0 ? highPowerDurationSec / validPowerDurationSec : nil,
            powerZones: powerZones,
            sustainedPeaks: sustainedPeaks,
            validCurrentDurationSec: validCurrentDurationSec,
            dischargeCurrentDurationSec: dischargeCurrentDurationSec,
            avgDischargeCurrentA: dischargeCurrentDurationSec > 0 ? dischargeAmpSec / dischargeCurrentDurationSec : nil,
            peakDischargeCurrentA: peakDischargeCurrentA,
            unavailableReason: validPowerDurationSec > 0 ? nil : .noPowerData
        )
    }

    // MARK: - Exact Piecewise-Linear Segment Helpers

    /// Exact positive-part integral and duration on `[v0, v1]` over `dt`, splitting linearly at 0.
    private static func positiveIntegralAndDuration(
        v0: Double, v1: Double, dt: TimeInterval
    ) -> (integral: Double, duration: TimeInterval) {
        if v0 <= 0.0 && v1 <= 0.0 { return (0.0, 0.0) }
        if v0 >= 0.0 && v1 >= 0.0 { return (0.5 * (v0 + v1) * dt, dt) }
        let pos = max(v0, v1)
        let dtPos = dt * pos / (abs(v0) + abs(v1))
        return (0.5 * pos * dtPos, dtPos)
    }

    /// Exact duration where linear segment `[v0, v1]` satisfies `v > threshold`.
    private static func durationAboveThreshold(
        v0: Double, v1: Double, dt: TimeInterval, threshold: Double
    ) -> TimeInterval {
        if v0 <= threshold && v1 <= threshold { return 0.0 }
        if v0 > threshold && v1 > threshold { return dt }
        if v0 == v1 { return v0 > threshold ? dt : 0.0 }
        let uCross = (threshold - v0) / (v1 - v0)
        return v0 > threshold ? dt * uCross : dt * (1.0 - uCross)
    }

    /// Splits `[p0, p1]` at exact linear intersections with `powerZoneBoundaries` so zone sums == `dt`.
    private static func accumulatePowerZones(
        p0: Double, p1: Double, dt: TimeInterval, into durations: inout [RidePowerZone: TimeInterval]
    ) {
        if p0 == p1 {
            durations[RidePowerZone.classify(watts: p0), default: 0.0] += dt
            return
        }
        let delta = p1 - p0, lo = min(p0, p1), hi = max(p0, p1)
        var splits: [Double] = [0.0, 1.0]
        for b in powerZoneBoundaries where b > lo && b < hi {
            splits.append((b - p0) / delta)
        }
        splits.sort()
        for k in 1..<splits.count {
            let u0 = splits[k - 1], u1 = splits[k], du = u1 - u0
            guard du > 0 else { continue }
            let midVal = p0 + delta * (0.5 * (u0 + u1))
            durations[RidePowerZone.classify(watts: midVal), default: 0.0] += dt * du
        }
    }

    // MARK: - Exact O(N) Continuous-Window Sustained Peak Power

    /// Finds the exact global maximum of `(1/W) * ∫_a^(a+W) P(τ) dτ` over all complete valid continuous runs.
    /// Checks all merged breakpoints `{t_i} ∪ {t_j - W}` plus concave interior stationary points `P(a+W) == P(a)`.
    private static func computeSustainedPeak(
        runs: [[TimedSample]],
        windowSec: TimeInterval
    ) -> RideSustainedPowerPeak {
        guard !runs.isEmpty else {
            return RideSustainedPowerPeak(
                windowSec: windowSec, averageWatts: nil, startTimestamp: nil, endTimestamp: nil,
                unavailableReason: .noPowerData
            )
        }
        guard windowSec > 0 else {
            return RideSustainedPowerPeak(
                windowSec: windowSec, averageWatts: nil, startTimestamp: nil, endTimestamp: nil,
                unavailableReason: .insufficientContinuousWindow
            )
        }

        var hasCompleteWindow = false
        var bestAvg: Double?
        var bestStart: TimeInterval?

        for run in runs {
            let tMin = run[0].t, tMax = run[run.count - 1].t
            guard tMax - tMin + 1e-12 >= windowSec else { continue }
            hasCompleteWindow = true

            var prefix = [Double](repeating: 0.0, count: run.count)
            for i in 1..<run.count {
                prefix[i] = prefix[i - 1] + 0.5 * (run[i - 1].value + run[i].value) * (run[i].t - run[i - 1].t)
            }

            let evalIntegral: (TimeInterval, Int) -> Double = { time, seg in
                let s0 = run[seg], s1 = run[seg + 1]
                let d = time - s0.t, segDt = s1.t - s0.t
                let pAt = segDt > 0 ? s0.value + (s1.value - s0.value) * (d / segDt) : s0.value
                return prefix[seg] + 0.5 * (s0.value + pAt) * d
            }

            let maxA = tMax - windowSec
            var segL = 0, segR = 0, a = tMin

            let consider: (TimeInterval, Int, Int) -> Void = { candA, lIdx, rIdx in
                let avg = (evalIntegral(candA + windowSec, rIdx) - evalIntegral(candA, lIdx)) / windowSec
                guard avg > 1e-12 else { return }
                if bestAvg == nil || avg > bestAvg! + 1e-12 {
                    bestAvg = avg
                    bestStart = candA
                }
            }

            while true {
                while segL + 1 < run.count - 1 && run[segL + 1].t <= a + 1e-12 { segL += 1 }
                while segR + 1 < run.count - 1 && run[segR + 1].t <= a + windowSec + 1e-12 { segR += 1 }
                consider(a, segL, segR)
                if a >= maxA - 1e-12 { break }

                let nextA = min(maxA, min(run[segL + 1].t, run[segR + 1].t - windowSec))
                guard nextA > a + 1e-12 else { break }
                let l0 = run[segL], l1 = run[segL + 1], r0 = run[segR], r1 = run[segR + 1]
                let mL = (l1.value - l0.value) / (l1.t - l0.t)
                let mR = (r1.value - r0.value) / (r1.t - r0.t)
                let dm = mR - mL
                if dm < -1e-12 {
                    let pLAtA = l0.value + mL * (a - l0.t)
                    let pRAtAW = r0.value + mR * (a + windowSec - r0.t)
                    let da = -(pRAtAW - pLAtA) / dm
                    if da > 1e-12 && a + da < nextA - 1e-12 {
                        consider(a + da, segL, segR)
                    }
                }
                a = nextA
            }
        }

        guard let avg = bestAvg, let start = bestStart else {
            return RideSustainedPowerPeak(
                windowSec: windowSec, averageWatts: nil, startTimestamp: nil, endTimestamp: nil,
                unavailableReason: hasCompleteWindow ? .noDischargePower : .insufficientContinuousWindow
            )
        }
        return RideSustainedPowerPeak(
            windowSec: windowSec, averageWatts: avg,
            startTimestamp: start, endTimestamp: start + windowSec, unavailableReason: nil
        )
    }
}

// MARK: - Batch 1B-2: Energy Integration, Grouped Energy & Electricity Cost

public enum RideEnergyBasis: String, Codable, Sendable, Equatable {
    case authoritativeSummary
    case trackDerived
}

public struct RideSpeedZoneEnergyStat: Codable, Sendable, Equatable {
    public let zone: RideSpeedZone
    public let durationSec: TimeInterval
    public let distanceKm: Double
    public let consumedWh: Double
    public let regenWh: Double
    public let netWh: Double
    public let whPerKm: Double?
}

public struct RideGearEnergyStat: Codable, Sendable, Equatable {
    public let gearRaw: Int
    public let durationSec: TimeInterval
    public let distanceKm: Double
    public let consumedWh: Double
    public let regenWh: Double
    public let netWh: Double
    public let whPerKm: Double?
}

public struct RideEnergyMetrics: Codable, Sendable, Equatable {
    public let basis: RideEnergyBasis?
    public let consumedWh: Double?
    public let regenWh: Double?
    public let netWh: Double?
    public let trackConsumedWh: Double
    public let trackRegenWh: Double
    public let trackNetWh: Double
    public let whPerKm: Double?
    public let kwhPer100Km: Double?
    public let ahPerKm: Double?
    public let regenRatio: Double?
    public let regenEquivalentDistanceKm: Double?
    public let jointSpeedPowerDurationSec: TimeInterval
    public let jointSpeedPowerCoverageRatio: Double
    public let movingConsumedWh: Double?
    public let movingRegenWh: Double?
    public let movingNetWh: Double?
    public let stoppedConsumedWh: Double?
    public let stoppedRegenWh: Double?
    public let stoppedNetWh: Double?
    public let speedZoneEnergy: [RideSpeedZoneEnergyStat]
    public let groupedEnergyUnavailableReason: RideMetricUnavailableReason?
    public let gearPowerCoverageRatio: Double
    public let gearEnergy: [RideGearEnergyStat]
    public let efficiencyUnavailableReason: RideMetricUnavailableReason?
    public let unavailableReason: RideMetricUnavailableReason?
}

public struct RideElectricityCostMetrics: Codable, Sendable, Equatable {
    public let enabled: Bool
    public let pricePerKwh: Double
    public let chargingEfficiency: Double
    public let basis: RideEnergyBasis?
    public let batterySideNetKwh: Double?
    public let gridSideKwh: Double?
    public let batterySideCost: Double?
    public let gridSideCost: Double?
    public let unavailableReason: RideMetricUnavailableReason?
}

public struct RidePowerEnergyReport: Codable, Sendable, Equatable {
    public let power: RidePowerMetrics
    public let energy: RideEnergyMetrics
    public let electricityCost: RideElectricityCostMetrics
}

public enum RidePowerEnergyAnalyzer {

    private struct EnergyAccumulator {
        var durationSec: TimeInterval = 0.0
        var distanceKm: Double = 0.0
        var consumedWh: Double = 0.0
        var regenWh: Double = 0.0
        var netWh: Double { consumedWh - regenWh }
    }

    public static func analyze(
        trip: RecordedTrip,
        config: RidePowerEnergyConfig = .default,
        thresholds: RideAnalyticsThresholds = .default
    ) -> RidePowerEnergyReport {
        let power = RidePowerAnalyzer.analyze(trip: trip, config: config)
        let points = trip.trackPoints
        let authDuration = trip.summary.durationSec.isFinite ? max(0.0, trip.summary.durationSec) : 0.0
        let authDistanceKm = trip.summary.distanceKm.isFinite ? max(0.0, trip.summary.distanceKm) : 0.0

        var firstTs: TimeInterval?
        var lastTs: TimeInterval?
        var lastValidPowerPt: TripTrackPoint?
        var lastValidCurrentPt: TripTrackPoint?
        var lastValidJointPt: TripTrackPoint?

        var trackConsumedWh = 0.0
        var trackRegenWh = 0.0
        var dischargeAmpSec = 0.0
        var chargeAmpSec = 0.0

        var jointSpeedPowerDurationSec = 0.0
        var movingAcc = EnergyAccumulator()
        var stoppedAcc = EnergyAccumulator()
        var speedZoneAcc: [RideSpeedZone: EnergyAccumulator] = Dictionary(
            uniqueKeysWithValues: RideSpeedZone.allCases.map { ($0, EnergyAccumulator()) }
        )
        var jointGearPowerDurationSec = 0.0
        var gearAcc: [Int: EnergyAccumulator] = [:]

        for pt in points {
            guard pt.timestamp.isFinite else { continue }
            if let prevT = lastTs, pt.timestamp <= prevT { continue }
            if firstTs == nil { firstTs = pt.timestamp }
            lastTs = pt.timestamp

            let powerValid = pt.powerWatts.map(\.isFinite) ?? false
            let speedValid = pt.speedKmh.isFinite && pt.speedKmh >= 0.0
            let currentValid = pt.currentA.map(\.isFinite) ?? false

            // 1. Track-derived power energy + gear-grouped energy (uses start-endpoint gearRaw).
            if powerValid, let rawP = pt.powerWatts {
                if let prev = lastValidPowerPt, let prevRawP = prev.powerWatts {
                    let dt = pt.timestamp - prev.timestamp
                    if dt > 0 && dt <= config.maxPowerGapSec {
                        let p0 = RidePowerAnalyzer.applyDeadband(prevRawP, threshold: config.powerDeadbandWatts)
                        let p1 = RidePowerAnalyzer.applyDeadband(rawP, threshold: config.powerDeadbandWatts)
                        let step = EnergyCredibilityPolicy.trapezoidalEnergyWh(prevPowerW: p0, currentPowerW: p1, dtSec: dt)
                        trackConsumedWh += step.dischargeWh
                        trackRegenWh += step.regenWh

                        if let gearRaw = prev.gearRaw {
                            jointGearPowerDurationSec += dt
                            var acc = gearAcc[gearRaw] ?? EnergyAccumulator()
                            acc.durationSec += dt
                            acc.consumedWh += step.dischargeWh
                            acc.regenWh += step.regenWh
                            if speedValid && prev.speedKmh.isFinite && prev.speedKmh >= 0.0 {
                                acc.distanceKm += (0.5 * (prev.speedKmh + pt.speedKmh) * dt) / 3600.0
                            }
                            gearAcc[gearRaw] = acc
                        }
                    }
                }
                lastValidPowerPt = pt
            } else {
                lastValidPowerPt = nil
            }

            // 2. Track-derived current integral (currentA < 0 is discharge, > 0 is charge/regen).
            if currentValid, let rawC = pt.currentA {
                if let prev = lastValidCurrentPt, let prevRawC = prev.currentA {
                    let dt = pt.timestamp - prev.timestamp
                    if dt > 0 && dt <= config.maxPowerGapSec {
                        let c0 = RidePowerAnalyzer.applyDeadband(prevRawC, threshold: config.currentDeadbandAmps)
                        let c1 = RidePowerAnalyzer.applyDeadband(rawC, threshold: config.currentDeadbandAmps)
                        let step = EnergyCredibilityPolicy.trapezoidalEnergyWh(prevPowerW: -c0, currentPowerW: -c1, dtSec: dt)
                        dischargeAmpSec += step.dischargeWh * 3600.0
                        chargeAmpSec += step.regenWh * 3600.0
                    }
                }
                lastValidCurrentPt = pt
            } else {
                lastValidCurrentPt = nil
            }

            // 3. Joint speed + power intervals for moving/stopped & speed-zone grouped energy.
            if powerValid && speedValid, let rawP = pt.powerWatts {
                if let prev = lastValidJointPt, let prevRawP = prev.powerWatts {
                    let dt = pt.timestamp - prev.timestamp
                    if dt > 0 && dt <= config.maxPowerGapSec {
                        let p0 = RidePowerAnalyzer.applyDeadband(prevRawP, threshold: config.powerDeadbandWatts)
                        let p1 = RidePowerAnalyzer.applyDeadband(rawP, threshold: config.powerDeadbandWatts)
                        let step = EnergyCredibilityPolicy.trapezoidalEnergyWh(prevPowerW: p0, currentPowerW: p1, dtSec: dt)
                        let avgSpeed = 0.5 * (prev.speedKmh + pt.speedKmh)
                        let distKm = (avgSpeed * dt) / 3600.0
                        jointSpeedPowerDurationSec += dt

                        if let zone = RideSpeedZone.classify(
                            speedKmh: avgSpeed,
                            enterStopThresholdKmh: thresholds.enterStopSpeedKmh,
                            movingThresholdKmh: thresholds.movingSpeedThresholdKmh
                        ) {
                            var zAcc = speedZoneAcc[zone] ?? EnergyAccumulator()
                            zAcc.durationSec += dt
                            zAcc.distanceKm += distKm
                            zAcc.consumedWh += step.dischargeWh
                            zAcc.regenWh += step.regenWh
                            speedZoneAcc[zone] = zAcc

                            if zone == .stationary {
                                stoppedAcc.durationSec += dt
                                stoppedAcc.distanceKm += distKm
                                stoppedAcc.consumedWh += step.dischargeWh
                                stoppedAcc.regenWh += step.regenWh
                            } else {
                                movingAcc.durationSec += dt
                                movingAcc.distanceKm += distKm
                                movingAcc.consumedWh += step.dischargeWh
                                movingAcc.regenWh += step.regenWh
                            }
                        }
                    }
                }
                lastValidJointPt = pt
            } else {
                lastValidJointPt = nil
            }
        }

        let trackSpanSec = (firstTs != nil && lastTs != nil) ? max(0.0, lastTs! - firstTs!) : 0.0
        let referenceDurationSec = max(authDuration, trackSpanSec)
        let jointSpeedPowerCoverageRatio = referenceDurationSec > 0
            ? min(1.0, jointSpeedPowerDurationSec / referenceDurationSec) : 0.0
        let gearPowerCoverageRatio = referenceDurationSec > 0
            ? min(1.0, jointGearPowerDurationSec / referenceDurationSec) : 0.0

        // Energy basis selection (Lock 6): authoritative summary > track-derived > nil.
        let summaryEnergyValid = trip.summary.consumedWh.isFinite
            && trip.summary.regenWh.isFinite
            && trip.summary.consumedWh >= 0.0
            && trip.summary.regenWh >= 0.0
            && (trip.summary.consumedWh > 0.0 || trip.summary.regenWh > 0.0)

        let basis: RideEnergyBasis?
        let consumedWh: Double?
        let regenWh: Double?
        let netWh: Double?
        if summaryEnergyValid {
            basis = .authoritativeSummary
            consumedWh = trip.summary.consumedWh
            regenWh = trip.summary.regenWh
            netWh = trip.summary.consumedWh - trip.summary.regenWh
        } else if power.validPowerDurationSec > 0 {
            basis = .trackDerived
            consumedWh = trackConsumedWh
            regenWh = trackRegenWh
            netWh = trackConsumedWh - trackRegenWh
        } else {
            basis = nil; consumedWh = nil; regenWh = nil; netWh = nil
        }

        let currentCoverageRatio = referenceDurationSec > 0
            ? min(1.0, power.validCurrentDurationSec / referenceDurationSec) : 0.0
        let trackPowerCoverageSufficient = basis != .trackDerived
            || (power.powerCoverageRatio + 1e-12 >= config.groupedEnergyMinCoverageRatio)

        let whPerKm: Double? = (consumedWh != nil && netWh != nil && trackPowerCoverageSufficient)
            ? computeWhPerKm(consumedWh: consumedWh!, netWh: netWh!, distanceKm: authDistanceKm, minDistanceKm: config.minDistanceForEfficiencyKm)
            : nil
        let kwhPer100Km = whPerKm.map { $0 * 0.1 }
        let ahPerKm = computeAhPerKm(
            summaryAhDelta: trip.summary.bmsConsumedAhDelta,
            validCurrentDurationSec: power.validCurrentDurationSec,
            currentCoverageRatio: currentCoverageRatio,
            minCoverageRatio: config.groupedEnergyMinCoverageRatio,
            dischargeAmpSec: dischargeAmpSec,
            chargeAmpSec: chargeAmpSec,
            distanceKm: authDistanceKm,
            minDistanceKm: config.minDistanceForEfficiencyKm
        )
        let regenRatio: Double? = (consumedWh != nil && regenWh != nil && consumedWh! > 0.0)
            ? (regenWh! / consumedWh!) : nil
        let regenEquivalentDistanceKm: Double? = (regenWh != nil && regenWh! >= 0.0 && whPerKm != nil && whPerKm! > 0.0 && authDistanceKm >= config.minDistanceForEfficiencyKm)
            ? (regenWh! / whPerKm!) : nil

        let efficiencyUnavailableReason: RideMetricUnavailableReason?
        if basis == nil {
            efficiencyUnavailableReason = .noPowerData
        } else if authDistanceKm < config.minDistanceForEfficiencyKm {
            efficiencyUnavailableReason = .insufficientDistance
        } else if !trackPowerCoverageSufficient {
            efficiencyUnavailableReason = .insufficientCoverage
        } else if whPerKm == nil {
            efficiencyUnavailableReason = .noDischargePower
        } else {
            efficiencyUnavailableReason = nil
        }

        let groupedAvailable = jointSpeedPowerDurationSec > 0
            && jointSpeedPowerCoverageRatio + 1e-12 >= config.groupedEnergyMinCoverageRatio
        let speedZoneEnergy: [RideSpeedZoneEnergyStat] = groupedAvailable
            ? RideSpeedZone.allCases.map { z in
                let acc = speedZoneAcc[z] ?? EnergyAccumulator()
                return RideSpeedZoneEnergyStat(
                    zone: z, durationSec: acc.durationSec, distanceKm: acc.distanceKm,
                    consumedWh: acc.consumedWh, regenWh: acc.regenWh, netWh: acc.netWh,
                    whPerKm: computeWhPerKm(consumedWh: acc.consumedWh, netWh: acc.netWh, distanceKm: acc.distanceKm, minDistanceKm: config.minDistanceForEfficiencyKm)
                )
            } : []
        let groupedUnavailableReason: RideMetricUnavailableReason? = groupedAvailable
            ? nil : (power.validPowerDurationSec > 0 ? .insufficientCoverage : .noPowerData)

        let gearEnergy: [RideGearEnergyStat] = gearAcc.keys.sorted().map { g in
            let acc = gearAcc[g]!
            return RideGearEnergyStat(
                gearRaw: g, durationSec: acc.durationSec, distanceKm: acc.distanceKm,
                consumedWh: acc.consumedWh, regenWh: acc.regenWh, netWh: acc.netWh,
                whPerKm: computeWhPerKm(consumedWh: acc.consumedWh, netWh: acc.netWh, distanceKm: acc.distanceKm, minDistanceKm: config.minDistanceForEfficiencyKm)
            )
        }

        let energy = RideEnergyMetrics(
            basis: basis, consumedWh: consumedWh, regenWh: regenWh, netWh: netWh,
            trackConsumedWh: trackConsumedWh, trackRegenWh: trackRegenWh, trackNetWh: trackConsumedWh - trackRegenWh,
            whPerKm: whPerKm, kwhPer100Km: kwhPer100Km, ahPerKm: ahPerKm,
            regenRatio: regenRatio, regenEquivalentDistanceKm: regenEquivalentDistanceKm,
            jointSpeedPowerDurationSec: jointSpeedPowerDurationSec,
            jointSpeedPowerCoverageRatio: jointSpeedPowerCoverageRatio,
            movingConsumedWh: groupedAvailable ? movingAcc.consumedWh : nil,
            movingRegenWh: groupedAvailable ? movingAcc.regenWh : nil,
            movingNetWh: groupedAvailable ? movingAcc.netWh : nil,
            stoppedConsumedWh: groupedAvailable ? stoppedAcc.consumedWh : nil,
            stoppedRegenWh: groupedAvailable ? stoppedAcc.regenWh : nil,
            stoppedNetWh: groupedAvailable ? stoppedAcc.netWh : nil,
            speedZoneEnergy: speedZoneEnergy,
            groupedEnergyUnavailableReason: groupedUnavailableReason,
            gearPowerCoverageRatio: gearPowerCoverageRatio,
            gearEnergy: gearEnergy,
            efficiencyUnavailableReason: efficiencyUnavailableReason,
            unavailableReason: basis == nil ? .noPowerData : nil
        )

        let cost = computeElectricityCost(basis: basis, netWh: netWh, config: config)
        return RidePowerEnergyReport(power: power, energy: energy, electricityCost: cost)
    }

    private static func computeWhPerKm(
        consumedWh: Double, netWh: Double, distanceKm: Double, minDistanceKm: Double
    ) -> Double? {
        guard distanceKm >= minDistanceKm, distanceKm > 0 else { return nil }
        let positiveNetWh = max(0.0, netWh)
        if positiveNetWh > 0.01 { return positiveNetWh / distanceKm }
        if consumedWh > 0.01 { return consumedWh / distanceKm }
        return nil
    }

    private static func computeAhPerKm(
        summaryAhDelta: Double?, validCurrentDurationSec: TimeInterval,
        currentCoverageRatio: Double, minCoverageRatio: Double,
        dischargeAmpSec: Double, chargeAmpSec: Double,
        distanceKm: Double, minDistanceKm: Double
    ) -> Double? {
        guard distanceKm >= minDistanceKm, distanceKm > 0 else { return nil }
        if let bmsAh = summaryAhDelta, bmsAh.isFinite, bmsAh > 0.0 {
            return bmsAh / distanceKm
        }
        guard validCurrentDurationSec > 0, currentCoverageRatio + 1e-12 >= minCoverageRatio else { return nil }
        let netAh = (dischargeAmpSec - chargeAmpSec) / 3600.0
        if netAh > 1e-6 { return netAh / distanceKm }
        let disAh = dischargeAmpSec / 3600.0
        return disAh > 1e-6 ? (disAh / distanceKm) : nil
    }

    private static func computeElectricityCost(
        basis: RideEnergyBasis?, netWh: Double?, config: RidePowerEnergyConfig
    ) -> RideElectricityCostMetrics {
        guard config.electricityCostEnabled else {
            return RideElectricityCostMetrics(
                enabled: false, pricePerKwh: config.electricityPricePerKwh,
                chargingEfficiency: config.chargingEfficiency, basis: nil,
                batterySideNetKwh: nil, gridSideKwh: nil, batterySideCost: nil, gridSideCost: nil,
                unavailableReason: nil
            )
        }
        guard let basis, let netWh else {
            return RideElectricityCostMetrics(
                enabled: true, pricePerKwh: config.electricityPricePerKwh,
                chargingEfficiency: config.chargingEfficiency, basis: nil,
                batterySideNetKwh: nil, gridSideKwh: nil, batterySideCost: nil, gridSideCost: nil,
                unavailableReason: .noPowerData
            )
        }
        let billableWh = max(0.0, netWh)
        let batteryKwh = billableWh / 1000.0
        let gridKwh = batteryKwh / config.chargingEfficiency
        return RideElectricityCostMetrics(
            enabled: true, pricePerKwh: config.electricityPricePerKwh,
            chargingEfficiency: config.chargingEfficiency, basis: basis,
            batterySideNetKwh: batteryKwh, gridSideKwh: gridKwh,
            batterySideCost: batteryKwh * config.electricityPricePerKwh,
            gridSideCost: gridKwh * config.electricityPricePerKwh,
            unavailableReason: nil
        )
    }
}
