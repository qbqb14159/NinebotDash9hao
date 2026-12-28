// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

import Foundation

// MARK: - Phase 5: Professional Ride Analytics (Acceleration, Range Forecast, Voltage Sag & Internal Resistance)

public struct RideAccelerationSplit: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let fromSpeedKmh: Double
    public let toSpeedKmh: Double
    public let bestTimeSec: TimeInterval?
    public let startTimestamp: TimeInterval?
    public let endTimestamp: TimeInterval?
    public let unavailableReason: RideMetricUnavailableReason?
}

public struct RideHarshEvent: Codable, Sendable, Equatable, Identifiable {
    public enum Kind: String, Codable, Sendable, Equatable {
        case harshAcceleration
        case harshBraking
    }
    public let id: String
    public let kind: Kind
    public let timestamp: TimeInterval
    public let accelerationMps2: Double
    public let speedKmh: Double
    public let latitude: Double
    public let longitude: Double
}

public struct RidePowerSpeedBin: Codable, Sendable, Equatable, Identifiable {
    public let minSpeedKmh: Double
    public let maxSpeedKmh: Double
    public let durationSec: TimeInterval
    public let avgPowerWatts: Double
    public var id: String { "\(Int(minSpeedKmh))-\(Int(maxSpeedKmh))" }
}

public struct RideCruiseRangeAnalysis: Codable, Sendable, Equatable {
    public let stableCruiseDurationSec: TimeInterval
    public let stableCruiseDistanceKm: Double
    public let stableCruiseAvgSpeedKmh: Double?
    public let stableCruiseWhPerKm: Double?
    public let kmPerOnePercentSoc: Double?
    public let fullChargeRangeEstimateKm: Double?
    public let limitationsNote: String
    public let unavailableReason: RideMetricUnavailableReason?
}

public struct RideInternalResistanceEstimate: Codable, Sendable, Equatable {
    public let pairedTransitionCount: Int
    public let maxTransientSagV: Double?
    /// Estimated pack internal resistance (mΩ), strictly bounded & paired; nil when synchronization/samples insufficient.
    public let estimatedResistanceMilliOhm: Double?
    public let resistanceRangeLowMilliOhm: Double?
    public let resistanceRangeHighMilliOhm: Double?
    public let disclaimer: String
    public let unavailableReason: RideMetricUnavailableReason?
}

public struct RideProAnalyticsReport: Codable, Sendable, Equatable {
    public let medianSampleIntervalSec: TimeInterval?
    public let accelerationSplits: [RideAccelerationSplit]
    public let harshEvents: [RideHarshEvent]
    public let powerSpeedCurve: [RidePowerSpeedBin]
    public let cruiseRange: RideCruiseRangeAnalysis
    public let internalResistance: RideInternalResistanceEstimate
}

public enum RideCellDeltaEvent: String, Codable, Sendable {
    case spike, sustained

    static func classify(_ trip: RecordedTrip, threshold: Int) -> Self? {
        guard let peak = trip.summary.maxCellDeltaMv, peak >= threshold else { return nil }
        let points = trip.trackPoints
        if let segments = trip.segments, !segments.isEmpty {
            for segment in segments {
                let start = segment.pointStartIndex
                guard start >= 0, start < points.count, segment.pointCount > 0,
                      segment.pointCount <= points.count - start else { continue }
                if sustained(points[start..<(start + segment.pointCount)], threshold: threshold) {
                    return .sustained
                }
            }
        } else if sustained(points[...], threshold: threshold) {
            return .sustained
        }
        return .spike
    }

    private static func sustained(_ points: ArraySlice<TripTrackPoint>, threshold: Int) -> Bool {
        var count = 0
        var first = 0.0, last = 0.0, lastTrackTime = 0.0
        var previousValue = 0
        var timestamped = false
        for point in points {
            let trackTime = point.timestamp
            let time = point.cellDeltaSampleTimestamp ?? trackTime
            guard let value = point.cellDeltaMv, value >= threshold, value <= 5000,
                  trackTime.isFinite, trackTime > 0, time.isFinite, time > 0 else {
                count = 0
                continue
            }
            let hasTimestamp = point.cellDeltaSampleTimestamp != nil
            if count > 0 && (trackTime <= lastTrackTime || trackTime - lastTrackTime > 12 ||
                timestamped != hasTimestamp || time < last) {
                count = 0
            }
            lastTrackTime = trackTime
            // Legacy tracks have no frame time. A run of identical cached values is one observation.
            if count > 0 && (hasTimestamp ? time == last : value == previousValue) { continue }
            if count == 0 || time - last > 12 {
                count = 0
                first = time
            }
            timestamped = hasTimestamp
            previousValue = value
            last = time
            count += 1
            if count >= 3 && time - first >= 4 { return true }
        }
        return false
    }
}

public struct RideBatteryLongTermHealthPoint: Codable, Sendable, Equatable, Identifiable {
    public let tripId: String
    public let startedAt: TimeInterval
    public let maxCellDeltaMv: Int?
    public let maxCellTempC: Double?
    public let avgWhPerKm: Double?
    public let estimatedResistanceMilliOhm: Double?
    public let cellDeltaEvent: RideCellDeltaEvent?
    public var id: String { tripId }
}

public struct RideBatteryLongTermHealthSummary: Codable, Sendable, Equatable {
    public let tripCount: Int
    public let equivalentFullCycles: Double?
    public let weakCellAlertCount: Int
    public let cellDeltaSpikeCount: Int
    public let highTempAlertCount: Int
    public let points: [RideBatteryLongTermHealthPoint]
    public let note: String
}

public enum RideProAnalyzer {

    public static func analyze(
        trip: RecordedTrip,
        nominalPackWh: Double? = nil,
        maxAccelerationSampleDtSec: TimeInterval = 1.25
    ) -> RideProAnalyticsReport {
        let pts = sanitizePoints(trip.trackPoints)
        let dts: [TimeInterval] = zip(pts, pts.dropFirst()).compactMap { a, b in
            let dt = b.timestamp - a.timestamp
            return (dt > 0 && dt <= 5.0) ? dt : nil
        }.sorted()
        let medianDt = dts.isEmpty ? nil : dts[dts.count / 2]

        return RideProAnalyticsReport(
            medianSampleIntervalSec: medianDt,
            accelerationSplits: computeAccelerationSplits(pts, maxDt: maxAccelerationSampleDtSec),
            harshEvents: detectHarshEvents(pts),
            powerSpeedCurve: computePowerSpeedCurve(pts),
            cruiseRange: computeCruiseRange(trip: trip, pts: pts, nominalPackWh: nominalPackWh),
            internalResistance: estimateInternalResistance(pts)
        )
    }

    public static func analyzeBatteryLongTermHealth(
        trips: [RecordedTrip],
        nominalPackWh: Double? = nil,
        metadataByTripId: [String: RideTripSidecarMetadata] = [:],
        selectedBatteryLabel: String? = nil,
        weakCellThresholdMv: Int = 50,
        highTempThresholdC: Double = 55.0
    ) -> RideBatteryLongTermHealthSummary {
        _ = nominalPackWh // Explicitly never used as silent fallback for historical trips (V3-03 Rev 2).
        let trimmedSelection = selectedBatteryLabel?.trimmingCharacters(in: .whitespacesAndNewlines)
        let activeFilter = (trimmedSelection?.isEmpty == false) ? trimmedSelection : nil

        let filtered: [RecordedTrip] = trips.filter { trip in
            guard let activeFilter else { return true }
            let meta = metadataByTripId[trip.id]
            if let label = RideBatterySnapshotResolver.normalizedLabel(meta?.batterySnapshotLabel), label == activeFilter {
                return true
            }
            if let uuid = RideBatterySnapshotResolver.normalizedUUID(meta?.batteryDeviceUUID), uuid == activeFilter.uppercased() {
                return true
            }
            return false
        }.sorted { $0.summary.startedAt < $1.summary.startedAt }

        var distinctIdentities = Set<String>()
        var distinctUUIDs = Set<String>()
        var hasUnboundTrip = false
        var hasMissingHistoricalCapacity = false
        var minBoundWh: Double? = nil
        var maxBoundWh: Double? = nil

        var totalDischargedWh = 0.0
        var accumulatedCycleFraction = 0.0
        var weakCount = 0
        var spikeCount = 0
        var highTempCount = 0
        var points: [RideBatteryLongTermHealthPoint] = []

        for trip in filtered {
            let s = trip.summary
            let meta = metadataByTripId[trip.id]
            let discharged = (s.consumedWh.isFinite && s.consumedWh > 0) ? s.consumedWh : 0.0
            totalDischargedWh += discharged

            if let idKey = RideBatterySnapshotResolver.effectiveIdentityKey(for: meta) {
                distinctIdentities.insert(idKey)
            } else {
                hasUnboundTrip = true
            }
            if let uuid = RideBatterySnapshotResolver.normalizedUUID(meta?.batteryDeviceUUID) {
                distinctUUIDs.insert(uuid)
            }

            if let cap = RideBatterySnapshotResolver.resolvedHistoricalCapacity(for: meta) {
                minBoundWh = minBoundWh.map { min($0, cap.nominalWh) } ?? cap.nominalWh
                maxBoundWh = maxBoundWh.map { max($0, cap.nominalWh) } ?? cap.nominalWh
                accumulatedCycleFraction += discharged / cap.nominalWh
            } else {
                hasMissingHistoricalCapacity = true
            }

            let event = RideCellDeltaEvent.classify(trip, threshold: weakCellThresholdMv)
            if event == .sustained { weakCount += 1 }
            if event == .spike { spikeCount += 1 }
            if let temp = s.maxCellTempC, temp >= highTempThresholdC { highTempCount += 1 }
            let rEst = estimateInternalResistance(sanitizePoints(trip.trackPoints)).estimatedResistanceMilliOhm
            points.append(RideBatteryLongTermHealthPoint(
                tripId: trip.id, startedAt: s.startedAt, maxCellDeltaMv: s.maxCellDeltaMv,
                maxCellTempC: s.maxCellTempC, avgWhPerKm: s.avgWhPerKm, estimatedResistanceMilliOhm: rEst,
                cellDeltaEvent: event
            ))
        }

        let hasCapacityConflict: Bool = {
            guard let lo = minBoundWh, let hi = maxBoundWh else { return false }
            return (hi - lo) > max(10.0, lo * 0.02)
        }()
        let hasMixedIdentities = distinctIdentities.count >= 2 || distinctUUIDs.count >= 2
        let hasMixedBoundAndUnbound = !distinctIdentities.isEmpty && hasUnboundTrip

        let cycles: Double?
        let note: String
        if filtered.isEmpty {
            cycles = nil
            note = "暂无符合条件的骑行记录。"
        } else if hasMixedIdentities {
            cycles = nil
            note = "检测到多块不同电池记录，已自动隔离防混算；请先筛选单一电池后再查看等效满循环。"
        } else if hasMixedBoundAndUnbound {
            cycles = nil
            note = "包含未绑定电池身份的历史记录，禁止与已知电池混算；请先筛选单一电池。"
        } else if hasUnboundTrip {
            cycles = nil
            note = "历史记录未绑定可信电池身份与容量快照，无法估算等效满循环。"
        } else if hasCapacityConflict {
            cycles = nil
            note = "同名电池记录存在容量规格冲突，已拒绝按同一电池合并计算等效满循环。"
        } else if hasMissingHistoricalCapacity {
            cycles = nil
            note = "部分或全部历史记录缺少绑定容量快照（禁止回退当前电池配置），无法计算等效满循环。"
        } else if totalDischargedWh > 0 && accumulatedCycleFraction > 0 {
            cycles = accumulatedCycleFraction
            note = "等效循环按每趟行程保存的电池容量估算，用于跟踪累计使用量。更换配置后，历史数值保持不变。"
        } else {
            cycles = nil
            note = "暂无有效放电量用于估算等效满循环。"
        }

        return RideBatteryLongTermHealthSummary(
            tripCount: filtered.count, equivalentFullCycles: cycles,
            weakCellAlertCount: weakCount, cellDeltaSpikeCount: spikeCount,
            highTempAlertCount: highTempCount, points: points,
            note: note
        )
    }

    // MARK: - Sub-Analyzers

    private static func sanitizePoints(_ raw: [TripTrackPoint]) -> [TripTrackPoint] {
        var result: [TripTrackPoint] = []
        result.reserveCapacity(raw.count)
        var lastTs: TimeInterval?
        for p in raw where p.timestamp.isFinite && p.speedKmh.isFinite && p.speedKmh >= 0 {
            if let prev = lastTs, p.timestamp <= prev { continue }
            lastTs = p.timestamp
            result.append(p)
        }
        return result
    }

    private static func computeAccelerationSplits(
        _ pts: [TripTrackPoint], maxDt: TimeInterval
    ) -> [RideAccelerationSplit] {
        let targets: [(String, Double, Double)] = [
            ("0-30", 0.0, 30.0), ("0-40", 0.0, 40.0), ("0-50", 0.0, 50.0), ("30-60", 30.0, 60.0)
        ]
        guard pts.count >= 3 else {
            return targets.map { RideAccelerationSplit(id: $0.0, fromSpeedKmh: $0.1, toSpeedKmh: $0.2, bestTimeSec: nil, startTimestamp: nil, endTimestamp: nil, unavailableReason: .insufficientCoverage) }
        }

        // Split into high-cadence continuous runs (`dt <= maxDt`) so low-frequency tracks never fabricate precision times.
        var runs: [[TripTrackPoint]] = []
        var cur: [TripTrackPoint] = [pts[0]]
        for i in 1..<pts.count {
            let dt = pts[i].timestamp - pts[i - 1].timestamp
            if dt > 0 && dt <= maxDt {
                cur.append(pts[i])
            } else {
                if cur.count >= 2 { runs.append(cur) }
                cur = [pts[i]]
            }
        }
        if cur.count >= 2 { runs.append(cur) }
        guard !runs.isEmpty else {
            return targets.map { RideAccelerationSplit(id: $0.0, fromSpeedKmh: $0.1, toSpeedKmh: $0.2, bestTimeSec: nil, startTimestamp: nil, endTimestamp: nil, unavailableReason: .insufficientCoverage) }
        }

        return targets.map { id, fromSpd, toSpd in
            var bestDur: TimeInterval?
            var bestStart: TimeInterval?
            var bestEnd: TimeInterval?
            let startGate = fromSpd <= 0.1 ? 1.5 : fromSpd

            for run in runs {
                var activeStart: TimeInterval?
                for i in 0..<(run.count - 1) {
                    let a = run[i], b = run[i + 1]
                    if a.speedKmh <= startGate && b.speedKmh > startGate {
                        let frac = (startGate - a.speedKmh) / max(1e-6, b.speedKmh - a.speedKmh)
                        activeStart = a.timestamp + (b.timestamp - a.timestamp) * min(1.0, max(0.0, frac))
                    } else if b.speedKmh < max(0.0, startGate - 3.0) {
                        activeStart = nil
                    }
                    if let sTs = activeStart, b.speedKmh >= toSpd {
                        let frac = (toSpd - a.speedKmh) / max(1e-6, b.speedKmh - a.speedKmh)
                        let endTs = a.speedKmh >= toSpd ? a.timestamp : (a.timestamp + (b.timestamp - a.timestamp) * min(1.0, max(0.0, frac)))
                        let dur = endTs - sTs
                        if dur >= 0.4 && dur <= 30.0 {
                            if bestDur == nil || dur < bestDur! {
                                bestDur = dur; bestStart = sTs; bestEnd = endTs
                            }
                        }
                        activeStart = nil
                    }
                }
            }
            return RideAccelerationSplit(
                id: id, fromSpeedKmh: fromSpd, toSpeedKmh: toSpd,
                bestTimeSec: bestDur, startTimestamp: bestStart, endTimestamp: bestEnd,
                unavailableReason: bestDur == nil ? .insufficientDistance : nil
            )
        }
    }

    private static func detectHarshEvents(_ pts: [TripTrackPoint]) -> [RideHarshEvent] {
        guard pts.count >= 2 else { return [] }
        var events: [RideHarshEvent] = []
        var lastEventTs: TimeInterval = -.greatestFiniteMagnitude
        for i in 1..<pts.count {
            let a = pts[i - 1], b = pts[i]
            let dt = b.timestamp - a.timestamp
            guard dt >= 0.2 && dt <= 2.5 else { continue }
            let accel = ((b.speedKmh - a.speedKmh) / 3.6) / dt
            guard abs(accel) <= 12.0 else { continue } // Reject GPS glitch spikes
            if accel >= 2.5 && (b.timestamp - lastEventTs) >= 3.0 {
                events.append(RideHarshEvent(
                    id: "ha-\(Int(b.timestamp))", kind: .harshAcceleration, timestamp: b.timestamp,
                    accelerationMps2: accel, speedKmh: b.speedKmh, latitude: b.latitude, longitude: b.longitude
                ))
                lastEventTs = b.timestamp
            } else if accel <= -3.0 && a.speedKmh >= 10.0 && (b.timestamp - lastEventTs) >= 3.0 {
                events.append(RideHarshEvent(
                    id: "hb-\(Int(b.timestamp))", kind: .harshBraking, timestamp: b.timestamp,
                    accelerationMps2: accel, speedKmh: b.speedKmh, latitude: b.latitude, longitude: b.longitude
                ))
                lastEventTs = b.timestamp
            }
        }
        return events
    }

    private static func computePowerSpeedCurve(_ pts: [TripTrackPoint]) -> [RidePowerSpeedBin] {
        guard pts.count >= 2 else { return [] }
        var binDur: [Int: Double] = [:]
        var binEnergyWsec: [Int: Double] = [:]
        for i in 1..<pts.count {
            let a = pts[i - 1], b = pts[i]
            let dt = b.timestamp - a.timestamp
            guard dt > 0 && dt <= EnergyCredibilityPolicy.maxPowerSampleAgeSec,
                  let pA = a.powerWatts, let pB = b.powerWatts, pA.isFinite, pB.isFinite else { continue }
            let avgSpd = 0.5 * (a.speedKmh + b.speedKmh)
            guard avgSpd >= 2.0 else { continue }
            let binIdx = min(10, Int(avgSpd / 10.0))
            binDur[binIdx, default: 0.0] += dt
            binEnergyWsec[binIdx, default: 0.0] += 0.5 * (pA + pB) * dt
        }
        return binDur.keys.sorted().compactMap { idx in
            let dur = binDur[idx] ?? 0
            guard dur >= 2.0 else { return nil }
            return RidePowerSpeedBin(
                minSpeedKmh: Double(idx * 10), maxSpeedKmh: Double((idx + 1) * 10),
                durationSec: dur, avgPowerWatts: (binEnergyWsec[idx] ?? 0) / dur
            )
        }
    }

    private static func computeCruiseRange(
        trip: RecordedTrip, pts: [TripTrackPoint], nominalPackWh: Double?
    ) -> RideCruiseRangeAnalysis {
        var cruiseDur = 0.0, cruiseDistKm = 0.0, cruiseNetWh = 0.0
        var runDur = 0.0, runDist = 0.0, runWh = 0.0, runMinS = Double.greatestFiniteMagnitude, runMaxS = 0.0

        func flushRun() {
            if runDur >= 15.0 {
                cruiseDur += runDur; cruiseDistKm += runDist; cruiseNetWh += runWh
            }
            runDur = 0; runDist = 0; runWh = 0; runMinS = .greatestFiniteMagnitude; runMaxS = 0
        }

        if pts.count >= 2 {
            for i in 1..<pts.count {
                let a = pts[i - 1], b = pts[i]
                let dt = b.timestamp - a.timestamp
                guard dt > 0 && dt <= EnergyCredibilityPolicy.maxPowerSampleAgeSec,
                      let pA = a.powerWatts, let pB = b.powerWatts, pA.isFinite, pB.isFinite,
                      a.speedKmh >= 12.0, b.speedKmh >= 12.0 else { flushRun(); continue }
                let nextMin = min(runMinS, min(a.speedKmh, b.speedKmh))
                let nextMax = max(runMaxS, max(a.speedKmh, b.speedKmh))
                if (nextMax - nextMin) <= 6.0 {
                    runMinS = nextMin; runMaxS = nextMax
                    runDur += dt
                    runDist += 0.5 * (a.speedKmh + b.speedKmh) / 3600.0 * dt
                    runWh += 0.5 * (pA + pB) * dt / 3600.0
                } else {
                    flushRun()
                }
            }
        }
        flushRun()

        let cruiseAvgSpd = cruiseDur > 0 ? (cruiseDistKm / (cruiseDur / 3600.0)) : nil
        let cruiseWhPerKm = (cruiseDistKm >= 0.1 && cruiseNetWh > 0.01) ? (cruiseNetWh / cruiseDistKm) : nil

        let kmPerSoc: Double? = {
            guard let s0 = trip.summary.startSocPercent, let s1 = trip.summary.endSocPercent,
                  (s0 - s1) >= 3, trip.summary.distanceKm >= 0.5 else { return nil }
            return trip.summary.distanceKm / Double(s0 - s1)
        }()

        let fullRangeKm: Double? = {
            if let kps = kmPerSoc { return kps * 100.0 }
            if let packWh = nominalPackWh, packWh > 100, let whKm = cruiseWhPerKm ?? trip.summary.avgWhPerKm, whKm > 1.0 {
                return packWh / whKm
            }
            return nil
        }()

        var notes: [String] = [String(format: "样本里程 %.2f km", trip.summary.distanceKm)]
        if let temp = trip.summary.ambientTempC { notes.append(String(format: "气温 %.0f℃", temp)) }
        if let gain = trip.summary.elevationGainMeters, gain > 0 { notes.append(String(format: "爬升 +%.0f m", gain)) }
        notes.append("续航估算受风阻、坡度与温度影响")

        let reason: RideMetricUnavailableReason? = (cruiseWhPerKm == nil && kmPerSoc == nil && fullRangeKm == nil) ? .insufficientCoverage : nil
        return RideCruiseRangeAnalysis(
            stableCruiseDurationSec: cruiseDur, stableCruiseDistanceKm: cruiseDistKm,
            stableCruiseAvgSpeedKmh: cruiseAvgSpd, stableCruiseWhPerKm: cruiseWhPerKm,
            kmPerOnePercentSoc: kmPerSoc, fullChargeRangeEstimateKm: fullRangeKm,
            limitationsNote: notes.joined(separator: " · "), unavailableReason: reason
        )
    }

    private static func estimateInternalResistance(_ pts: [TripTrackPoint]) -> RideInternalResistanceEstimate {
        let disclaimer = "内阻根据电压和电流的同步变化估算。请在温度和电量相近时比较，排查电芯故障还需结合保护板告警和检测结果。"
        guard pts.count >= 2 else {
            return RideInternalResistanceEstimate(
                pairedTransitionCount: 0, maxTransientSagV: nil,
                estimatedResistanceMilliOhm: nil, resistanceRangeLowMilliOhm: nil,
                resistanceRangeHighMilliOhm: nil, disclaimer: disclaimer,
                unavailableReason: .insufficientCoverage
            )
        }
        var rSamples: [Double] = []
        var maxSagV: Double?

        for i in 1..<pts.count {
            let a = pts[i - 1], b = pts[i]
            let dt = b.timestamp - a.timestamp
            guard dt > 0 && dt <= EnergyCredibilityPolicy.maxPowerSampleAgeSec,
                  let vA = a.voltageV, let vB = b.voltageV,
                  let cA = a.currentA, let cB = b.currentA,
                  vA.isFinite, vB.isFinite, vA >= 10, vB >= 10,
                  cA.isFinite, cB.isFinite else { continue }
            // Discharge current is negative: dI_discharge = (-cB) - (-cA) = cA - cB
            let dI = cA - cB
            let dV = vA - vB // Positive voltage sag when discharge current jumps up
            if abs(dI) >= 10.0 && (dV * dI) > 0 {
                let rOhm = dV / dI
                let rMilli = rOhm * 1000.0
                if rMilli >= 5.0 && rMilli <= 500.0 {
                    rSamples.append(rMilli)
                    if dI > 0 { maxSagV = max(maxSagV ?? 0.0, dV) }
                }
            }
        }
        guard rSamples.count >= 3 else {
            return RideInternalResistanceEstimate(
                pairedTransitionCount: rSamples.count, maxTransientSagV: maxSagV,
                estimatedResistanceMilliOhm: nil, resistanceRangeLowMilliOhm: nil,
                resistanceRangeHighMilliOhm: nil, disclaimer: disclaimer,
                unavailableReason: .insufficientCoverage
            )
        }
        let sorted = rSamples.sorted()
        let med = sorted[sorted.count / 2]
        let p25 = sorted[sorted.count / 4]
        let p75 = sorted[min(sorted.count - 1, (sorted.count * 3) / 4)]
        return RideInternalResistanceEstimate(
            pairedTransitionCount: rSamples.count, maxTransientSagV: maxSagV,
            estimatedResistanceMilliOhm: med, resistanceRangeLowMilliOhm: p25,
            resistanceRangeHighMilliOhm: p75, disclaimer: disclaimer, unavailableReason: nil
        )
    }
}
