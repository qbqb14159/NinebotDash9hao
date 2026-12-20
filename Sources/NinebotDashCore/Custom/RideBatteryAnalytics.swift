// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

import Foundation

// MARK: - Batch 1C-2: Basic Battery Analytics

public enum RideBatteryMetricBasis: String, Codable, Sendable, Equatable {
    case trackDerived
    case summaryFallback
}

public struct RideBatteryConfig: Codable, Sendable, Equatable {
    /// Confirmed pack capacity (Ah), accepted only when finite and within `[minConfirmedCapacityAh, maxConfirmedCapacityAh]`.
    public let confirmedCapacityAh: Double?
    public let minValidVoltageV: Double
    public let maxValidVoltageV: Double
    public let maxValidCellDeltaMv: Int
    public let minConfirmedCapacityAh: Double
    public let maxConfirmedCapacityAh: Double
    public let maxTelemetryGapSec: TimeInterval
    public let maxCurrentGapSec: TimeInterval
    public let currentDeadbandAmps: Double
    public let minCoverageRatio: Double

    public init(
        confirmedCapacityAh: Double? = nil,
        minValidVoltageV: Double = 10.0,
        maxValidVoltageV: Double = 150.0,
        maxValidCellDeltaMv: Int = 5000,
        minConfirmedCapacityAh: Double = 5.0,
        maxConfirmedCapacityAh: Double = 300.0,
        maxTelemetryGapSec: TimeInterval = RideAnalyticsThresholds.default.maxContinuousGapSec,
        maxCurrentGapSec: TimeInterval = EnergyCredibilityPolicy.maxPowerSampleAgeSec,
        currentDeadbandAmps: Double = 0.2,
        minCoverageRatio: Double = 0.85
    ) {
        let minCap = max(0.1, minConfirmedCapacityAh.isFinite ? minConfirmedCapacityAh : 5.0)
        let maxCap = max(minCap, maxConfirmedCapacityAh.isFinite ? maxConfirmedCapacityAh : 300.0)
        self.minConfirmedCapacityAh = minCap
        self.maxConfirmedCapacityAh = maxCap
        self.confirmedCapacityAh = confirmedCapacityAh.flatMap { ($0.isFinite && $0 >= minCap && $0 <= maxCap) ? $0 : nil }
        let minV = minValidVoltageV.isFinite ? max(0.1, minValidVoltageV) : 10.0
        self.minValidVoltageV = minV
        self.maxValidVoltageV = max(minV, maxValidVoltageV.isFinite ? maxValidVoltageV : 150.0)
        self.maxValidCellDeltaMv = max(0, maxValidCellDeltaMv)
        self.maxTelemetryGapSec = max(0.1, maxTelemetryGapSec.isFinite ? maxTelemetryGapSec : 5.0)
        self.maxCurrentGapSec = max(0.1, maxCurrentGapSec.isFinite ? maxCurrentGapSec : 2.5)
        self.currentDeadbandAmps = max(0.0, currentDeadbandAmps.isFinite ? currentDeadbandAmps : 0.2)
        self.minCoverageRatio = min(1.0, max(0.0, minCoverageRatio.isFinite ? minCoverageRatio : 0.85))
    }

    /// Convenience initializer accepting `batteryProfile.capacityAh` ONLY when `isUserConfirmed == true`.
    public init(
        batteryProfile: CustomBatteryPackProfile?,
        minValidVoltageV: Double = 10.0, maxValidVoltageV: Double = 150.0,
        maxValidCellDeltaMv: Int = 5000,
        maxTelemetryGapSec: TimeInterval = RideAnalyticsThresholds.default.maxContinuousGapSec,
        maxCurrentGapSec: TimeInterval = EnergyCredibilityPolicy.maxPowerSampleAgeSec,
        currentDeadbandAmps: Double = 0.2, minCoverageRatio: Double = 0.85
    ) {
        self.init(
            confirmedCapacityAh: (batteryProfile?.isUserConfirmed == true) ? batteryProfile?.capacityAh : nil,
            minValidVoltageV: minValidVoltageV, maxValidVoltageV: maxValidVoltageV,
            maxValidCellDeltaMv: maxValidCellDeltaMv, maxTelemetryGapSec: maxTelemetryGapSec,
            maxCurrentGapSec: maxCurrentGapSec, currentDeadbandAmps: currentDeadbandAmps,
            minCoverageRatio: minCoverageRatio
        )
    }

    public static let `default` = RideBatteryConfig()
}

// MARK: - Sub-Reports

public struct RideBatteryVoltageMetrics: Codable, Sendable, Equatable {
    public let basis: RideBatteryMetricBasis?
    public let sampleCount: Int
    public let validDurationSec, coverageRatio: Double
    public let minVoltageV, maxVoltageV, voltageSpanV: Double?
    public let minVoltageTimestamp, maxVoltageTimestamp: TimeInterval?
    public let avgVoltageV, startVoltageV, endVoltageV, voltageDropV: Double?
    public let extremesUnavailableReason, avgUnavailableReason: RideMetricUnavailableReason?
    public let voltageDropUnavailableReason, unavailableReason: RideMetricUnavailableReason?
}

public struct RideBatteryCellDeltaMetrics: Codable, Sendable, Equatable {
    public let basis: RideBatteryMetricBasis?
    public let sampleCount: Int
    public let validDurationSec, coverageRatio: Double
    public let minCellDeltaMv, maxCellDeltaMv: Int?
    public let maxCellDeltaTimestamp: TimeInterval?
    public let summaryMaxCellDeltaMv: Int?
    public let avgCellDeltaMv, p95CellDeltaMv: Double?
    public let distributionUnavailableReason, unavailableReason: RideMetricUnavailableReason?
}

public struct RideBatteryCRateMetrics: Codable, Sendable, Equatable {
    public let confirmedCapacityAh: Double?
    public let basis: RideBatteryMetricBasis?
    public let validCurrentDurationSec, dischargeCurrentDurationSec, currentCoverageRatio: Double
    public let avgDischargeCurrentA, peakDischargeCurrentA: Double?
    public let avgDischargeCRate, peakDischargeCRate: Double?
    public let avgUnavailableReason, peakUnavailableReason: RideMetricUnavailableReason?
}

public struct RideBatteryReport: Codable, Sendable, Equatable {
    public let referenceDurationSec: TimeInterval
    public let voltage: RideBatteryVoltageMetrics
    public let cellDelta: RideBatteryCellDeltaMetrics
    public let cRate: RideBatteryCRateMetrics
}

// MARK: - Battery Analyzer

public enum RideBatteryAnalyzer {

    /// Exact continuous-time quantile over piecewise-linear segments `[(v0, v1, dt)]` (`p` in `[0, 1]`).
    /// Completely invariant to non-uniform sampling density (e.g. 1 Hz vs 4 Hz).
    public static func timeWeightedPercentile(
        _ segments: [(Double, Double, TimeInterval)],
        p: Double
    ) -> Double? {
        let valid = segments.filter { $0.2 > 0 && $0.0.isFinite && $0.1.isFinite }
        let totalDt = valid.reduce(0.0) { $0 + $1.2 }
        guard totalDt > 0 else { return nil }
        let target = min(1.0, max(0.0, p)) * totalDt

        var breakpoints: [Double] = []
        breakpoints.reserveCapacity(valid.count * 2)
        for (a, b, _) in valid { breakpoints.append(a); breakpoints.append(b) }
        breakpoints.sort()
        var uniqueX: [Double] = []
        for x in breakpoints where uniqueX.last != x { uniqueX.append(x) }

        func massAtOrBelow(_ x: Double) -> Double {
            var mass = 0.0
            for (a, b, dt) in valid {
                let lo = min(a, b), hi = max(a, b)
                if x >= hi { mass += dt }
                else if x > lo { mass += dt * (x - lo) / (hi - lo) }
            }
            return mass
        }

        var prevX = uniqueX[0]
        var prevMass = massAtOrBelow(prevX)
        if prevMass + 1e-12 >= target { return prevX }

        for k in 1..<uniqueX.count {
            let x = uniqueX[k]
            let curMass = massAtOrBelow(x)
            if curMass + 1e-12 >= target {
                var rampMass = 0.0
                for (a, b, dt) in valid {
                    let lo = min(a, b), hi = max(a, b)
                    if hi > lo && lo <= prevX && hi >= x { rampMass += dt * (x - prevX) / (hi - lo) }
                }
                if rampMass > 1e-12 && target <= prevMass + rampMass + 1e-12 {
                    return prevX + (x - prevX) * min(1.0, max(0.0, (target - prevMass) / rampMass))
                }
                return x
            }
            prevX = x; prevMass = curMass
        }
        return uniqueX.last
    }

    public static func analyze(trip: RecordedTrip, config: RideBatteryConfig = .default) -> RideBatteryReport {
        let authDuration = trip.summary.durationSec.isFinite ? max(0.0, trip.summary.durationSec) : 0.0
        var firstTs: TimeInterval?, lastTs: TimeInterval?

        var vCount = 0, vArea = 0.0, vValidDur = 0.0
        var lastV: (t: TimeInterval, v: Double)?
        var minV: Double?, maxV: Double?, minVTs: TimeInterval?, maxVTs: TimeInterval?
        var firstV: Double?, lastValidV: Double?

        var dCount = 0, dArea = 0.0, dValidDur = 0.0
        var dSegments: [(Double, Double, TimeInterval)] = []
        var lastD: (t: TimeInterval, d: Int)?
        var minD: Int?, maxD: Int?, maxDTs: TimeInterval?

        // Independent scan of all valid finite currentA samples so isolated spikes / >2.5s samples preserve peak C-rate (R1C2-01).
        var currentSampleCount = 0
        var observedPeakDischargeA: Double?

        for pt in trip.trackPoints {
            guard pt.timestamp.isFinite else { continue }
            if let prevT = lastTs, pt.timestamp <= prevT { continue }
            if firstTs == nil { firstTs = pt.timestamp }
            lastTs = pt.timestamp

            if let v = validVoltage(pt.voltageV, config: config) {
                vCount += 1
                if firstV == nil { firstV = v }; lastValidV = v
                if minV == nil || v < minV! { minV = v; minVTs = pt.timestamp }
                if maxV == nil || v > maxV! { maxV = v; maxVTs = pt.timestamp }
                if let prev = lastV {
                    let dt = pt.timestamp - prev.t
                    if dt > 0 && dt <= config.maxTelemetryGapSec { vValidDur += dt; vArea += 0.5 * (prev.v + v) * dt }
                }
                lastV = (pt.timestamp, v)
            } else { lastV = nil }

            if let d = validCellDelta(pt.cellDeltaMv, config: config) {
                dCount += 1
                if minD == nil || d < minD! { minD = d }
                if maxD == nil || d > maxD! { maxD = d; maxDTs = pt.timestamp }
                if let prev = lastD {
                    let dt = pt.timestamp - prev.t
                    if dt > 0 && dt <= config.maxTelemetryGapSec {
                        dValidDur += dt; dArea += 0.5 * Double(prev.d + d) * dt
                        dSegments.append((Double(prev.d), Double(d), dt))
                    }
                }
                lastD = (pt.timestamp, d)
            } else { lastD = nil }

            if let rawC = pt.currentA, rawC.isFinite {
                currentSampleCount += 1
                if rawC < -config.currentDeadbandAmps { observedPeakDischargeA = max(observedPeakDischargeA ?? 0.0, -rawC) }
            }
        }

        let trackSpanSec = (firstTs != nil && lastTs != nil) ? max(0.0, lastTs! - firstTs!) : 0.0
        let refDurationSec = max(authDuration, trackSpanSec)

        return RideBatteryReport(
            referenceDurationSec: refDurationSec,
            voltage: buildVoltageMetrics(
                summary: trip.summary, sampleCount: vCount, voltageArea: vArea, validDurationSec: vValidDur,
                referenceDurationSec: refDurationSec, minV: minV, maxV: maxV, minVTs: minVTs, maxVTs: maxVTs,
                firstV: firstV, lastV: lastValidV, config: config
            ),
            cellDelta: buildCellDeltaMetrics(
                summary: trip.summary, sampleCount: dCount, cellDeltaArea: dArea, segments: dSegments,
                validDurationSec: dValidDur, referenceDurationSec: refDurationSec,
                minDelta: minD, maxDelta: maxD, maxDeltaTs: maxDTs, config: config
            ),
            cRate: buildCRateMetrics(
                trip: trip, currentSampleCount: currentSampleCount, observedPeakDischargeA: observedPeakDischargeA,
                referenceDurationSec: refDurationSec, config: config
            )
        )
    }

    // MARK: - Sub-Report Builders

    private static func validVoltage(_ value: Double?, config: RideBatteryConfig) -> Double? {
        guard let v = value, v.isFinite, v >= config.minValidVoltageV, v <= config.maxValidVoltageV else { return nil }
        return v
    }

    private static func validCellDelta(_ value: Int?, config: RideBatteryConfig) -> Int? {
        guard let d = value, d >= 0, d <= config.maxValidCellDeltaMv else { return nil }
        return d
    }

    private static func buildVoltageMetrics(
        summary: CustomTripArchiveSummary, sampleCount: Int, voltageArea: Double,
        validDurationSec: TimeInterval, referenceDurationSec: TimeInterval,
        minV: Double?, maxV: Double?, minVTs: TimeInterval?, maxVTs: TimeInterval?,
        firstV: Double?, lastV: Double?, config: RideBatteryConfig
    ) -> RideBatteryVoltageMetrics {
        let coverage = referenceDurationSec > 0 ? min(1.0, validDurationSec / referenceDurationSec) : 0.0
        let sumStart = validVoltage(summary.startVoltageV, config: config)
        let sumEnd = validVoltage(summary.endVoltageV, config: config)
        let hasSummaryEndpoints = (sumStart != nil || sumEnd != nil)
        let fullCoverage = validDurationSec > 0 && coverage + 1e-12 >= config.minCoverageRatio

        // R1C2-02: Prefer authoritative summary start/end; fallback to track start/end ONLY when coverage >= minCoverageRatio.
        let startV: Double?, endV: Double?, dropV: Double?, dropReason: RideMetricUnavailableReason?
        if hasSummaryEndpoints {
            startV = sumStart; endV = sumEnd
            dropV = (sumStart != nil && sumEnd != nil) ? (sumStart! - sumEnd!) : nil
            dropReason = dropV == nil ? .noVoltageData : nil
        } else if sampleCount >= 2, fullCoverage, let firstV, let lastV {
            startV = firstV; endV = lastV; dropV = firstV - lastV; dropReason = nil
        } else {
            startV = nil; endV = nil; dropV = nil
            dropReason = sampleCount > 0 ? .insufficientCoverage : .noVoltageData
        }

        if sampleCount > 0, let minV, let maxV {
            return RideBatteryVoltageMetrics(
                basis: .trackDerived, sampleCount: sampleCount, validDurationSec: validDurationSec, coverageRatio: coverage,
                minVoltageV: minV, maxVoltageV: maxV, voltageSpanV: maxV - minV,
                minVoltageTimestamp: minVTs, maxVoltageTimestamp: maxVTs,
                avgVoltageV: fullCoverage ? (voltageArea / validDurationSec) : nil,
                startVoltageV: startV, endVoltageV: endV, voltageDropV: dropV,
                extremesUnavailableReason: nil, avgUnavailableReason: fullCoverage ? nil : .insufficientCoverage,
                voltageDropUnavailableReason: dropReason, unavailableReason: nil
            )
        }
        return RideBatteryVoltageMetrics(
            basis: hasSummaryEndpoints ? .summaryFallback : nil, sampleCount: 0, validDurationSec: 0.0, coverageRatio: 0.0,
            minVoltageV: nil, maxVoltageV: nil, voltageSpanV: nil, minVoltageTimestamp: nil, maxVoltageTimestamp: nil,
            avgVoltageV: nil, startVoltageV: startV, endVoltageV: endV, voltageDropV: dropV,
            extremesUnavailableReason: .noVoltageData, avgUnavailableReason: .noVoltageData,
            voltageDropUnavailableReason: dropReason, unavailableReason: hasSummaryEndpoints ? nil : .noVoltageData
        )
    }

    private static func buildCellDeltaMetrics(
        summary: CustomTripArchiveSummary, sampleCount: Int, cellDeltaArea: Double,
        segments: [(Double, Double, TimeInterval)], validDurationSec: TimeInterval,
        referenceDurationSec: TimeInterval, minDelta: Int?, maxDelta: Int?,
        maxDeltaTs: TimeInterval?, config: RideBatteryConfig
    ) -> RideBatteryCellDeltaMetrics {
        let coverage = referenceDurationSec > 0 ? min(1.0, validDurationSec / referenceDurationSec) : 0.0
        let summaryMax = validCellDelta(summary.maxCellDeltaMv, config: config)
        if sampleCount > 0 {
            let distOk = validDurationSec > 0 && coverage + 1e-12 >= config.minCoverageRatio
            return RideBatteryCellDeltaMetrics(
                basis: .trackDerived, sampleCount: sampleCount, validDurationSec: validDurationSec, coverageRatio: coverage,
                minCellDeltaMv: minDelta, maxCellDeltaMv: maxDelta, maxCellDeltaTimestamp: maxDeltaTs,
                summaryMaxCellDeltaMv: summaryMax, avgCellDeltaMv: distOk ? (cellDeltaArea / validDurationSec) : nil,
                p95CellDeltaMv: distOk ? timeWeightedPercentile(segments, p: 0.95) : nil,
                distributionUnavailableReason: distOk ? nil : .insufficientCoverage, unavailableReason: nil
            )
        }
        return RideBatteryCellDeltaMetrics(
            basis: summaryMax != nil ? .summaryFallback : nil, sampleCount: 0, validDurationSec: 0.0, coverageRatio: 0.0,
            minCellDeltaMv: nil, maxCellDeltaMv: summaryMax, maxCellDeltaTimestamp: nil,
            summaryMaxCellDeltaMv: summaryMax, avgCellDeltaMv: nil, p95CellDeltaMv: nil,
            distributionUnavailableReason: .noCellDeltaData, unavailableReason: summaryMax != nil ? nil : .noCellDeltaData
        )
    }

    private static func buildCRateMetrics(
        trip: RecordedTrip, currentSampleCount: Int, observedPeakDischargeA: Double?,
        referenceDurationSec: TimeInterval, config: RideBatteryConfig
    ) -> RideBatteryCRateMetrics {
        let power = RidePowerAnalyzer.analyze(
            trip: trip,
            config: RidePowerEnergyConfig(maxPowerGapSec: config.maxCurrentGapSec, currentDeadbandAmps: config.currentDeadbandAmps)
        )
        let validCurDur = power.validCurrentDurationSec
        let curCoverage = referenceDurationSec > 0 ? min(1.0, validCurDur / referenceDurationSec) : 0.0
        let summaryPeakA = trip.summary.peakDischargeCurrentA.flatMap { ($0.isFinite && $0 > config.currentDeadbandAmps) ? $0 : nil }

        let basis: RideBatteryMetricBasis?, avgDisA: Double?, peakDisA: Double?
        if currentSampleCount > 0 {
            basis = .trackDerived; avgDisA = validCurDur > 0 ? power.avgDischargeCurrentA : nil; peakDisA = observedPeakDischargeA
        } else if let summaryPeakA {
            basis = .summaryFallback; avgDisA = nil; peakDisA = summaryPeakA
        } else {
            basis = nil; avgDisA = nil; peakDisA = nil
        }

        let avgCRate: Double?, avgReason: RideMetricUnavailableReason?
        let peakCRate: Double?, peakReason: RideMetricUnavailableReason?
        if let cap = config.confirmedCapacityAh {
            if currentSampleCount == 0 {
                avgCRate = nil; avgReason = .noCurrentData
            } else if validCurDur <= 0 || curCoverage + 1e-12 < config.minCoverageRatio {
                avgCRate = nil; avgReason = .insufficientCoverage
            } else if let avgDisA {
                avgCRate = avgDisA / cap; avgReason = nil
            } else {
                avgCRate = nil; avgReason = .noDischargeCurrent
            }

            if basis == nil {
                peakCRate = nil; peakReason = .noCurrentData
            } else if let peakDisA {
                peakCRate = peakDisA / cap; peakReason = nil
            } else {
                peakCRate = nil; peakReason = .noDischargeCurrent
            }
        } else {
            avgCRate = nil; avgReason = .noConfirmedCapacity
            peakCRate = nil; peakReason = .noConfirmedCapacity
        }

        return RideBatteryCRateMetrics(
            confirmedCapacityAh: config.confirmedCapacityAh, basis: basis,
            validCurrentDurationSec: validCurDur, dischargeCurrentDurationSec: power.dischargeCurrentDurationSec,
            currentCoverageRatio: curCoverage, avgDischargeCurrentA: avgDisA, peakDischargeCurrentA: peakDisA,
            avgDischargeCRate: avgCRate, peakDischargeCRate: peakCRate,
            avgUnavailableReason: avgReason, peakUnavailableReason: peakReason
        )
    }
}
