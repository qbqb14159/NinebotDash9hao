// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

import Foundation
import XCTest
@testable import NinebotDashCore

/// Comprehensive regression test suite for Task 1A (4 Core Modules):
/// 1. `EcoSpeedAnalyticsEngine` (5 km/h steady-state cruise energy, filtering, slope quality, isolation, cache)
/// 2. `NavigationTargetSocSolver` (target arrival SOC reverse budget, 5 states, hysteresis smoother, speed limit clamp)
/// 3. `TripRangeSelectionEngine` (TripMetricsRecomputer parity, boundary interpolation, gaps/segments, O(log N) prefix preview)
/// 4. `TripManualMarkerStore` (live debounce, nil GPS, persistence, archive bind, merge/split/undo/recovery, range conversion)
final class NextBatchPhase1Tests: XCTestCase {

    // MARK: - Helpers

    private func makeTempDir(_ name: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("NinebotDashPhase1Tests_\(name)_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeSteadyTrip(
        id: String,
        startTs: TimeInterval = 1_700_000_000,
        segments spec: [(count: Int, stepSec: TimeInterval, speedKmh: Double, powerW: Double, altStart: Double, altStepPerPt: Double)],
        withGPS: Bool = true,
        updatedAt: TimeInterval? = nil
    ) -> RecordedTrip {
        var pts: [TripTrackPoint] = []
        var t = startTs
        var idx = 0
        for seg in spec {
            for i in 0..<seg.count {
                if idx > 0 { t += seg.stepSec }
                let lat = withGPS ? (31.2300 + Double(idx) * 0.0001) : 0.0
                let lon = withGPS ? (121.4700 + Double(idx) * 0.0001) : 0.0
                let alt = seg.altStart + Double(i) * seg.altStepPerPt
                pts.append(TripTrackPoint(
                    timestamp: t,
                    latitude: lat,
                    longitude: lon,
                    altitudeMeters: alt,
                    speedKmh: seg.speedKmh,
                    powerWatts: seg.powerW,
                    cellDeltaMv: 18,
                    voltageV: 72.0 - Double(idx) * 0.005,
                    currentA: -seg.powerW / 72.0,
                    socPercent: max(10, 90 - idx / 20),
                    gearRaw: 2
                ))
                idx += 1
            }
        }
        let rec = TripMetricsRecomputer.recompute(
            tripId: id,
            trackPoints: pts,
            segmentRanges: [(range: 0..<pts.count, sourceTripId: id, fallbackSummary: nil)],
            archiveReason: "manual",
            note: nil,
            updatedAt: updatedAt ?? t
        )
        return RecordedTrip(summary: rec.summary, trackPoints: pts)
    }

    private func makePrediction(
        isAvailable: Bool = true,
        isArrived: Bool = false,
        unavailableReason: NavigationEnergyUnavailableReason? = nil,
        currentSoc: Double = 80.0,
        remainingWh: Double = 2400.0,
        packWh: Double = 3000.0,
        effectiveWhPerKm: Double = 30.0,
        remKm: Double = 20.0,
        arrivalSoc: Double = 60.0
    ) -> NavigationEnergyPrediction {
        let reasonField = unavailableReason.map { "\"unavailableReason\": \"\($0.rawValue)\"," } ?? ""
        let json = """
        {
          "isAvailable": \(isAvailable),
          "isArrived": \(isArrived),
          \(reasonField)
          "confidence": "\(NavigationEnergyConfidence.high.rawValue)",
          "batterySource": "\(NavigationEnergyBatterySource.yanyangBMSAh.rawValue)",
          "baselineScope": "\(NavigationEnergyBaselineScope.exactUUID.rawValue)",
          "currentSocPercent": \(currentSoc),
          "currentRemainingWh": \(remainingWh),
          "packTotalWh": \(packWh),
          "effectiveWhPerKm": \(effectiveWhPerKm),
          "liveBlendWeight": 0.25,
          "routeAdjustmentFactor": 1.0,
          "remainingDistanceKm": \(remKm),
          "estimatedConsumptionWh": \(effectiveWhPerKm * remKm),
          "arrivalSocPercent": \(arrivalSoc),
          "arrivalSocLowPercent": \(arrivalSoc - 3.0),
          "arrivalSocHighPercent": \(arrivalSoc + 3.0),
          "arrivalRemainingWh": \(packWh * arrivalSoc / 100.0),
          "canReachDestination": \(arrivalSoc > 0),
          "roundTripDistanceKm": \(remKm * 2.0),
          "roundTripEstimatedConsumptionWh": \(effectiveWhPerKm * remKm * 2.0),
          "roundTripArrivalSocPercent": \(max(0.0, currentSoc - (currentSoc - arrivalSoc) * 2.0)),
          "roundTripArrivalRemainingWh": \(max(0.0, remainingWh - effectiveWhPerKm * remKm * 2.0)),
          "canCompleteRoundTrip": \(currentSoc - (currentSoc - arrivalSoc) * 2.0 > 0),
          "roundTripEstimatedByDoubleRemaining": false,
          "roundTripMode": "\(NavigationRoundTripMode.exactInitialRoute.rawValue)",
          "notices": []
        }
        """
        return try! JSONDecoder().decode(NavigationEnergyPrediction.self, from: Data(json.utf8))
    }

    // MARK: - 1. Eco-Speed Analytics Engine Tests

    func testEcoSpeedStrictTotalEnergyOverTotalDistanceNotArithmeticMean() {
        // Two steady cruise trips in the SAME 30-35 km/h bin (32 km/h):
        // Trip 1: 360s at 32 km/h -> 3.2 km, 640 W -> 20 Wh/km (total 64 Wh)
        // Trip 2: 45s at 32 km/h -> 0.4 km, 1920 W -> 60 Wh/km (total 24 Wh)
        // True weighted ratio = (64 + 24) / (3.2 + 0.4) = 88 / 3.6 = 24.444... Wh/km
        // Naive arithmetic mean = (20 + 60) / 2 = 40.0 Wh/km (MUST NOT be used!)
        let t1 = makeSteadyTrip(
            id: "eco-w1",
            startTs: 1_700_000_000,
            segments: [(count: 361, stepSec: 1.0, speedKmh: 32.0, powerW: 640.0, altStart: 10.0, altStepPerPt: 0.0)]
        )
        let t2 = makeSteadyTrip(
            id: "eco-w2",
            startTs: 1_700_010_000,
            segments: [(count: 46, stepSec: 1.0, speedKmh: 32.0, powerW: 1920.0, altStart: 10.0, altStepPerPt: 0.0)]
        )
        let meta = RideTripSidecarMetadata(
            vehicleSnapshotName: "E300P",
            batteryDeviceUUID: "00000000-0000-0000-0000-000000000001",
            batteryCapacityAh: 50.0,
            batteryNominalVoltageV: 72.0,
            batteryNominalWh: 3600.0
        )

        let report = EcoSpeedAnalyticsEngine.analyze(
            trips: [t1, t2],
            metadataByTripId: ["eco-w1": meta, "eco-w2": meta]
        )

        let bin30 = try! XCTUnwrap(report.bins.first { $0.minSpeedKmh == 30.0 })
        XCTAssertEqual(bin30.effectiveDistanceKm, 3.6, accuracy: 0.02)
        let avgWh = try! XCTUnwrap(bin30.avgWhPerKm)
        XCTAssertEqual(avgWh, 88.0 / 3.6, accuracy: 0.2)
        XCTAssertLessThan(abs(avgWh - 24.44), 0.5)
        XCTAssertGreaterThan(abs(avgWh - 40.0), 10.0, "Must NEVER use arithmetic mean of instantaneous Wh/km")
        XCTAssertEqual(bin30.confidence, .high)
        XCTAssertEqual(bin30.estimatedRangeKm ?? 0, 3600.0 / avgWh, accuracy: 1.0)
    }

    func testEcoSpeedFiltersHardAccelDecelStopsStrongRegenNaNGapsAndSegmentBoundaries() {
        let baseTs: TimeInterval = 1_700_000_000
        var pts: [TripTrackPoint] = []
        // 1. Valid steady cruise at 27 km/h (bin 25-30) for 60s -> 0.45 km, 675W -> 25 Wh/km
        for i in 0...60 {
            pts.append(TripTrackPoint(timestamp: baseTs + Double(i), latitude: 31.23, longitude: 121.47, altitudeMeters: 15.0, speedKmh: 27.0, powerWatts: 675.0))
        }
        // 2. Low-speed / stop (< 5 km/h) -> excluded
        for i in 61...70 {
            pts.append(TripTrackPoint(timestamp: baseTs + Double(i), latitude: 31.23, longitude: 121.47, altitudeMeters: 15.0, speedKmh: 2.0, powerWatts: 200.0))
        }
        // 3. Hard acceleration jump (20 -> 38 km/h in 1s, 5 m/s²) -> excluded
        pts.append(TripTrackPoint(timestamp: baseTs + 71, latitude: 31.23, longitude: 121.47, altitudeMeters: 15.0, speedKmh: 20.0, powerWatts: 3000.0))
        pts.append(TripTrackPoint(timestamp: baseTs + 72, latitude: 31.23, longitude: 121.47, altitudeMeters: 15.0, speedKmh: 38.0, powerWatts: 4500.0))
        // 4. Strong regen (< -150W) -> excluded
        pts.append(TripTrackPoint(timestamp: baseTs + 73, latitude: 31.23, longitude: 121.47, altitudeMeters: 15.0, speedKmh: 37.0, powerWatts: -800.0))
        pts.append(TripTrackPoint(timestamp: baseTs + 74, latitude: 31.23, longitude: 121.47, altitudeMeters: 15.0, speedKmh: 36.0, powerWatts: -600.0))
        // 5. NaN power -> excluded
        pts.append(TripTrackPoint(timestamp: baseTs + 75, latitude: 31.23, longitude: 121.47, altitudeMeters: 15.0, speedKmh: 36.0, powerWatts: Double.nan))
        // 6. Telemetry gap (> 5s): jumps from +75 to +100 -> excluded across gap
        let seg2StartIdx = pts.count
        pts.append(TripTrackPoint(timestamp: baseTs + 100, latitude: 31.23, longitude: 121.47, altitudeMeters: 15.0, speedKmh: 42.0, powerWatts: 1500.0))
        // 7. Explicit segment boundary right after index seg2StartIdx (single point in seg2, followed by seg3 at +101)
        let seg3StartIdx = pts.count
        pts.append(TripTrackPoint(timestamp: baseTs + 101, latitude: 31.23, longitude: 121.47, altitudeMeters: 15.0, speedKmh: 42.0, powerWatts: 1500.0))

        let summary = CustomTripArchiveSummary(
            id: "eco-filter", startedAt: baseTs, endedAt: baseTs + 101, distanceKm: 1.0, durationSec: 101,
            maxSpeedKmh: 42, avgSpeedKmh: 25, peakPowerWatts: 4500, peakRegenWatts: 800,
            consumedWh: 50, regenWh: 5, avgWhPerKm: 45, maxCellDeltaMv: nil, maxCellTempC: nil, maxMosTempC: nil, archiveReason: "manual"
        )
        let segments = [
            TripSegmentDescriptor(sourceTripId: "s1", startedAt: baseTs, endedAt: baseTs + 75, pointStartIndex: 0, pointCount: seg2StartIdx, distanceKm: 0.5, movingDurationSec: 60),
            TripSegmentDescriptor(sourceTripId: "s2", startedAt: baseTs + 100, endedAt: baseTs + 100, pointStartIndex: seg2StartIdx, pointCount: 1, distanceKm: 0.0, movingDurationSec: 0),
            TripSegmentDescriptor(sourceTripId: "s3", startedAt: baseTs + 101, endedAt: baseTs + 101, pointStartIndex: seg3StartIdx, pointCount: 1, distanceKm: 0.0, movingDurationSec: 0)
        ]
        let trip = RecordedTrip(summary: summary, trackPoints: pts, segments: segments)

        let report = EcoSpeedAnalyticsEngine.analyze(trips: [trip])
        let bin25 = try! XCTUnwrap(report.bins.first { $0.minSpeedKmh == 25.0 })
        let bin40 = try! XCTUnwrap(report.bins.first { $0.minSpeedKmh == 40.0 })
        XCTAssertEqual(bin25.effectiveDistanceKm, 0.45, accuracy: 0.01)
        XCTAssertEqual(bin25.avgWhPerKm ?? 0, 25.0, accuracy: 0.2)
        // Cross-segment boundary at 42 km/h must NOT produce any steady distance!
        XCTAssertEqual(bin40.effectiveDistanceKm, 0.0, accuracy: 1e-6)
        XCTAssertEqual(bin40.sampleCount, 0)
    }

    func testEcoSpeedElevationQualityInsufficientAndSlopeClassification() {
        // 1. No altitude (all 0.0) -> elevationQualityInsufficient == true, never fabricates uphill/downhill
        let noAltTrip = makeSteadyTrip(
            id: "no-alt",
            segments: [(count: 80, stepSec: 1.0, speedKmh: 36.0, powerW: 1080.0, altStart: 0.0, altStepPerPt: 0.0)]
        )
        let noAltReport = EcoSpeedAnalyticsEngine.analyze(trips: [noAltTrip])
        XCTAssertTrue(noAltReport.elevationQualityInsufficient)
        XCTAssertTrue(noAltReport.uphillBins.allSatisfy { $0.sampleCount == 0 })
        XCTAssertTrue(noAltReport.downhillBins.allSatisfy { $0.sampleCount == 0 })
        let bin35NoAlt = try! XCTUnwrap(noAltReport.bins.first { $0.minSpeedKmh == 35.0 })
        XCTAssertGreaterThan(bin35NoAlt.effectiveDistanceKm, 0.5)

        // 2. Valid altitude: flat (0% grade) + uphill (+5% grade: 10m/s * 0.05 = +0.5m/pt) + downhill (-5%)
        let slopedTrip = makeSteadyTrip(
            id: "sloped",
            segments: [
                (count: 60, stepSec: 1.0, speedKmh: 36.0, powerW: 1000.0, altStart: 20.0, altStepPerPt: 0.0),
                (count: 60, stepSec: 1.0, speedKmh: 36.0, powerW: 2200.0, altStart: 20.0, altStepPerPt: 0.5),
                (count: 60, stepSec: 1.0, speedKmh: 36.0, powerW: 300.0, altStart: 50.0, altStepPerPt: -0.5)
            ]
        )
        let slopedReport = EcoSpeedAnalyticsEngine.analyze(trips: [slopedTrip])
        XCTAssertFalse(slopedReport.elevationQualityInsufficient)
        let flatBin35 = try! XCTUnwrap(slopedReport.bins.first { $0.minSpeedKmh == 35.0 })
        let upBin35 = try! XCTUnwrap(slopedReport.uphillBins.first { $0.minSpeedKmh == 35.0 })
        let downBin35 = try! XCTUnwrap(slopedReport.downhillBins.first { $0.minSpeedKmh == 35.0 })
        XCTAssertGreaterThan(flatBin35.effectiveDistanceKm, 0.4)
        XCTAssertGreaterThan(upBin35.effectiveDistanceKm, 0.4)
        XCTAssertGreaterThan(downBin35.effectiveDistanceKm, 0.4)
        XCTAssertGreaterThan(upBin35.avgWhPerKm ?? 0, flatBin35.avgWhPerKm ?? 999)
        XCTAssertLessThan(downBin35.avgWhPerKm ?? 999, flatBin35.avgWhPerKm ?? 0)
    }

    func testEcoSpeedProfileIsolationAndTimeRangeFilter() {
        let now: TimeInterval = 1_750_000_000
        let recentTrip = makeSteadyTrip(
            id: "t-recent",
            startTs: now - 5 * 86400,
            segments: [(count: 80, stepSec: 1.0, speedKmh: 32.0, powerW: 800.0, altStart: 10.0, altStepPerPt: 0.0)]
        )
        let old60Trip = makeSteadyTrip(
            id: "t-60d",
            startTs: now - 60 * 86400,
            segments: [(count: 80, stepSec: 1.0, speedKmh: 32.0, powerW: 800.0, altStart: 10.0, altStepPerPt: 0.0)]
        )
        let otherVehicleTrip = makeSteadyTrip(
            id: "t-other-veh",
            startTs: now - 2 * 86400,
            segments: [(count: 80, stepSec: 1.0, speedKmh: 32.0, powerW: 1600.0, altStart: 10.0, altStepPerPt: 0.0)]
        )
        let metaA = RideTripSidecarMetadata(vehicleSnapshotName: "E300P", batteryDeviceUUID: "00000000-0000-0000-0000-00000000000A")
        let metaB = RideTripSidecarMetadata(vehicleSnapshotName: "M95C", batteryDeviceUUID: "00000000-0000-0000-0000-00000000000B")
        let metaMap = ["t-recent": metaA, "t-60d": metaA, "t-other-veh": metaB]

        // Mixing two profiles without filter MUST refuse mixing
        let mixed = EcoSpeedAnalyticsEngine.analyze(
            trips: [recentTrip, otherVehicleTrip],
            metadataByTripId: metaMap,
            timeRange: .all,
            referenceTimestamp: now
        )
        XCTAssertTrue(mixed.hasMixedProfiles)
        XCTAssertEqual(mixed.insufficientDataReason, .mixedVehicleOrBatteryProfiles)
        XCTAssertEqual(mixed.availableProfiles.count, 2)
        XCTAssertNil(mixed.optimalBin)

        // Filtering to E300P isolates cleanly + time ranges work
        let filterA = EcoSpeedProfileFilter(vehicleName: "E300P")
        let last30 = EcoSpeedAnalyticsEngine.analyze(
            trips: [recentTrip, old60Trip, otherVehicleTrip],
            metadataByTripId: metaMap,
            timeRange: .last30Days,
            profileFilter: filterA,
            referenceTimestamp: now
        )
        XCTAssertEqual(last30.analyzedTripCount, 1)

        let last90 = EcoSpeedAnalyticsEngine.analyze(
            trips: [recentTrip, old60Trip, otherVehicleTrip],
            metadataByTripId: metaMap,
            timeRange: .last90Days,
            profileFilter: filterA,
            referenceTimestamp: now
        )
        XCTAssertEqual(last90.analyzedTripCount, 2)
    }

    func testEcoSpeedInsufficientDataProtectionAndRecommendRangeWithSpeedLimit() {
        // 1. Short trip (< 0.30 km) -> insufficient, no fabricated optimalBin
        let shortTrip = makeSteadyTrip(
            id: "short",
            segments: [(count: 10, stepSec: 1.0, speedKmh: 20.0, powerW: 400.0, altStart: 10.0, altStepPerPt: 0.0)]
        )
        let shortReport = EcoSpeedAnalyticsEngine.analyze(trips: [shortTrip])
        XCTAssertEqual(shortReport.overallConfidence, .insufficient)
        XCTAssertEqual(shortReport.insufficientDataReason, .insufficientCredibleBins)
        XCTAssertNil(shortReport.optimalBin)

        // 2. Multi-bin trip: 22 km/h (22 Wh/km), 32 km/h (24 Wh/km, +9% gentle), 47 km/h (55 Wh/km -> steep rise)
        let multiTrip = makeSteadyTrip(
            id: "multi",
            segments: [
                (count: 100, stepSec: 1.0, speedKmh: 22.0, powerW: 484.0, altStart: 10.0, altStepPerPt: 0.0),
                (count: 100, stepSec: 1.0, speedKmh: 32.0, powerW: 768.0, altStart: 10.0, altStepPerPt: 0.0),
                (count: 100, stepSec: 1.0, speedKmh: 47.0, powerW: 2585.0, altStart: 10.0, altStepPerPt: 0.0)
            ]
        )
        let report = EcoSpeedAnalyticsEngine.analyze(trips: [multiTrip], fallbackPackCapacityWh: 3000.0)
        XCTAssertEqual(report.optimalBin?.minSpeedKmh, 20.0)
        XCTAssertEqual(report.steepRiseBin?.minSpeedKmh, 45.0)

        // Recommend with road speed limit 23 km/h -> strictly clamped to 23 km/h!
        let rec = try! XCTUnwrap(report.recommendEcoSpeedRange(targetMaxWhPerKm: 35.0, speedLimitKmh: 23.0))
        XCTAssertEqual(rec.minSpeedKmh, 20.0)
        XCTAssertEqual(rec.maxSpeedKmh, 23.0)
        XCTAssertTrue(rec.wasClampedToSpeedLimit)
    }

    func testEcoSpeedIncrementalCacheHitAndInvalidation() {
        let cache = EcoSpeedAnalyticsCache()
        let t1 = makeSteadyTrip(
            id: "c1", startTs: 1_700_000_000,
            segments: [(count: 80, stepSec: 1.0, speedKmh: 32.0, powerW: 800.0, altStart: 10.0, altStepPerPt: 0.0)],
            updatedAt: 1_700_000_100
        )
        let t2 = makeSteadyTrip(
            id: "c2", startTs: 1_700_001_000,
            segments: [(count: 80, stepSec: 1.0, speedKmh: 32.0, powerW: 1120.0, altStart: 10.0, altStepPerPt: 0.0)],
            updatedAt: 1_700_001_100
        )
        let meta1 = RideTripSidecarMetadata(vehicleSnapshotName: "E300P")

        let r1 = cache.analyze(trips: [t1, t2], metadataByTripId: ["c1": meta1, "c2": meta1], storeMutationRevision: 1)
        XCTAssertEqual(cache.cacheMissCount, 2)
        XCTAssertEqual(cache.cacheHitCount, 0)
        XCTAssertEqual(r1.analyzedTripCount, 2)

        // Second call with identical inputs -> 100% cache hit
        let r2 = cache.analyze(trips: [t1, t2], metadataByTripId: ["c1": meta1, "c2": meta1], storeMutationRevision: 1)
        XCTAssertEqual(cache.cacheHitCount, 2)
        XCTAssertEqual(r1.totalSteadyDistanceKm, r2.totalSteadyDistanceKm, accuracy: 1e-9)

        // Delete t2 under same revision -> cache drops t2 contribution and reuses t1 without ghost distance
        let r3 = cache.analyze(trips: [t1], metadataByTripId: ["c1": meta1], storeMutationRevision: 1)
        XCTAssertEqual(cache.cachedTripCount, 1)
        XCTAssertEqual(r3.analyzedTripCount, 1)
        XCTAssertLessThan(r3.totalSteadyDistanceKm, r1.totalSteadyDistanceKm * 0.6)
        XCTAssertEqual(cache.cacheMissCount, 2)

        // Sidecar profile mutation (or revision bump) -> forces cache miss and recomputation
        let metaUpdated = RideTripSidecarMetadata(vehicleSnapshotName: "E300P", batteryCapacityAh: 60.0, batteryNominalVoltageV: 72.0)
        let r4 = cache.analyze(trips: [t1], metadataByTripId: ["c1": metaUpdated], storeMutationRevision: 2)
        XCTAssertEqual(cache.cacheMissCount, 3)
        XCTAssertEqual(r4.packCapacityWh ?? 0, 4320.0, accuracy: 0.1)
    }

    // MARK: - 2. Target Arrival SOC Reverse Solver Tests

    func testTargetSocFiveStateTransitionsAndExactBudgetMath() {
        let bms = LiveBatteryEnergyInput(
            isDemoOrPreview: false, bmsConnected: true, bmsIsFresh: true,
            bmsSocPercent: 60, bmsRemainingAh: 25.0, bmsDesignAh: 41.6666667, bmsNominalVoltageV: 72.0, activeDeviceUUID: "BMS-1"
        )
        // Resolved: packWh = 3000 Wh, remainingWh = 1800 Wh, currentSoc = 60%
        let baseline = HistoricalEnergyBaseline(scope: .exactUUID, weightedWhPerKm: 30.0, sampleTripCount: 5)
        let liveOk = LiveEnergyConsumptionInput(rollingWhPerKm: 25.0, rollingWindowKm: 1.5, sessionDistanceKm: 5.0)

        // 1. Normal: target 20% (reserve 600 Wh) -> available 1200 Wh / 20 km = 60 Wh/km allowed; actual 25 Wh/km
        let predNormal = makePrediction(currentSoc: 60, remainingWh: 1800, packWh: 3000, effectiveWhPerKm: 25, remKm: 20, arrivalSoc: 43.3)
        let evalNormal = NavigationTargetSocSolver.solve(
            battery: bms, liveEnergy: liveOk, baseline: baseline, prediction: predNormal,
            targetArrivalSocPercent: 20.0, remainingDistanceMeters: 20_000
        )
        XCTAssertEqual(evalNormal.status, .normal)
        XCTAssertEqual(evalNormal.targetReserveWh ?? 0, 600.0, accuracy: 2.0)
        XCTAssertEqual(evalNormal.availableRideEnergyWh ?? 0, 1200.0, accuracy: 2.0)
        XCTAssertEqual(evalNormal.allowedWhPerKm ?? 0, 60.0, accuracy: 0.2)
        XCTAssertEqual(evalNormal.budgetDeltaWhPerKm ?? 0, -35.0, accuracy: 0.2)

        // 2. Near budget: allowed 30 Wh/km, actual 28.5 Wh/km (95% usage >= 90%)
        let liveNear = LiveEnergyConsumptionInput(rollingWhPerKm: 28.5, rollingWindowKm: 1.5, sessionDistanceKm: 5.0)
        let predNear = makePrediction(currentSoc: 60, remainingWh: 1800, packWh: 3000, effectiveWhPerKm: 28.5, remKm: 40, arrivalSoc: 22.0)
        let evalNear = NavigationTargetSocSolver.solve(
            battery: bms, liveEnergy: liveNear, baseline: baseline, prediction: predNear,
            targetArrivalSocPercent: 20.0, remainingDistanceMeters: 40_000
        )
        XCTAssertEqual(evalNear.status, .nearBudget)

        // 3. Over budget: allowed 30 Wh/km (>= 10 Wh/km feasible), actual 42 Wh/km -> overBudget
        let liveOver = LiveEnergyConsumptionInput(rollingWhPerKm: 42.0, rollingWindowKm: 1.5, sessionDistanceKm: 5.0)
        let predOver = makePrediction(currentSoc: 60, remainingWh: 1800, packWh: 3000, effectiveWhPerKm: 42.0, remKm: 40, arrivalSoc: 4.0)
        let evalOver = NavigationTargetSocSolver.solve(
            battery: bms, liveEnergy: liveOver, baseline: baseline, prediction: predOver,
            targetArrivalSocPercent: 20.0, remainingDistanceMeters: 40_000
        )
        XCTAssertEqual(evalOver.status, .overBudget)
        XCTAssertGreaterThan(evalOver.budgetDeltaWhPerKm ?? -1, 0)

        // 4a. Unreachable: currentSoc (60%) <= targetSoc (70%)
        let evalUnreachSoc = NavigationTargetSocSolver.solve(
            battery: bms, liveEnergy: liveOk, baseline: baseline, prediction: predNormal,
            targetArrivalSocPercent: 70.0, remainingDistanceMeters: 10_000
        )
        XCTAssertEqual(evalUnreachSoc.status, .unreachable)

        // 4b. Unreachable: allowedWhPerKm = 1200 / 200 km = 6 Wh/km < minReasonableWhPerKm (10)
        let evalUnreachPhys = NavigationTargetSocSolver.solve(
            battery: bms, liveEnergy: liveOk, baseline: baseline, prediction: predNormal,
            targetArrivalSocPercent: 20.0, remainingDistanceMeters: 200_000
        )
        XCTAssertEqual(evalUnreachPhys.status, .unreachable)

        // 5. Insufficient data: demo mode / unavailable forward prediction passed through verbatim
        let predDemo = makePrediction(isAvailable: false, unavailableReason: .demoMode)
        let evalDemo = NavigationTargetSocSolver.solve(
            battery: LiveBatteryEnergyInput(isDemoOrPreview: true), liveEnergy: liveOk, baseline: baseline,
            prediction: predDemo, targetArrivalSocPercent: 20.0, remainingDistanceMeters: 10_000
        )
        XCTAssertEqual(evalDemo.status, .insufficientData)
        XCTAssertEqual(evalDemo.unavailableReason, .demoMode)
    }

    func testTargetSocNearZeroDistanceDoesNotDivideByZero() {
        let bms = LiveBatteryEnergyInput(
            isDemoOrPreview: false, bmsConnected: true, bmsIsFresh: true,
            bmsSocPercent: 35, bmsRemainingAh: 14.0, bmsDesignAh: 40.0, bmsNominalVoltageV: 72.0, activeDeviceUUID: "BMS-1"
        )
        let pred = makePrediction(currentSoc: 35, remainingWh: 1008, packWh: 2880, effectiveWhPerKm: 30, remKm: 0.02, arrivalSoc: 35)
        let evalNear = NavigationTargetSocSolver.solve(
            battery: bms, liveEnergy: LiveEnergyConsumptionInput(), baseline: HistoricalEnergyBaseline(),
            prediction: pred, targetArrivalSocPercent: 20.0, remainingDistanceMeters: 20.0
        )
        XCTAssertTrue(evalNear.isNearArrival)
        XCTAssertEqual(evalNear.status, .normal)
        XCTAssertNil(evalNear.allowedWhPerKm)

        let evalZeroBelow = NavigationTargetSocSolver.solve(
            battery: bms, liveEnergy: LiveEnergyConsumptionInput(), baseline: HistoricalEnergyBaseline(),
            prediction: pred, targetArrivalSocPercent: 40.0, remainingDistanceMeters: 0.0
        )
        XCTAssertTrue(evalZeroBelow.isNearArrival)
        XCTAssertEqual(evalZeroBelow.status, .unreachable)
        XCTAssertNil(evalZeroBelow.allowedWhPerKm)
    }

    func testTargetSocSmootherHysteresisThrottlingAndRerouteReset() {
        var smoother = NavigationTargetSocSmoother()
        let bms = LiveBatteryEnergyInput(
            isDemoOrPreview: false, bmsConnected: true, bmsIsFresh: true,
            bmsSocPercent: 60, bmsRemainingAh: 25.0, bmsDesignAh: 41.6666667, bmsNominalVoltageV: 72.0, activeDeviceUUID: "BMS-1"
        )
        let baseline = HistoricalEnergyBaseline(scope: .exactUUID, weightedWhPerKm: 26.0, sampleTripCount: 5)
        let liveNormal = LiveEnergyConsumptionInput(rollingWhPerKm: 24.0, rollingWindowKm: 1.5, sessionDistanceKm: 5.0)
        let predNormal = makePrediction(currentSoc: 60, remainingWh: 1800, packWh: 3000, effectiveWhPerKm: 24, remKm: 40, arrivalSoc: 23.5)

        // Initial commit -> .normal
        let e1 = smoother.update(
            contextRevision: 1, routeKey: "route-A", uptimeSec: 100.0,
            battery: bms, liveEnergy: liveNormal, baseline: baseline, prediction: predNormal,
            targetArrivalSocPercent: 20.0, remainingDistanceMeters: 40_000
        )
        XCTAssertEqual(e1.status, .normal)

        // Within throttle window (0.5s later, 10m delta) -> returns cached e1
        let liveNear = LiveEnergyConsumptionInput(rollingWhPerKm: 28.0, rollingWindowKm: 1.5, sessionDistanceKm: 5.0)
        let predNear = makePrediction(currentSoc: 60, remainingWh: 1800, packWh: 3000, effectiveWhPerKm: 28, remKm: 40, arrivalSoc: 22.8)
        let eThrottled = smoother.update(
            contextRevision: 1, routeKey: "route-A", uptimeSec: 100.5,
            battery: bms, liveEnergy: liveNear, baseline: baseline, prediction: predNear,
            targetArrivalSocPercent: 20.0, remainingDistanceMeters: 39_990
        )
        XCTAssertEqual(eThrottled.status, .normal)

        // Past throttle (105s), first tick inside 1.5% SOC hysteresis (23.5 -> 22.8, delta 0.7%) -> held at .normal
        let eHyst1 = smoother.update(
            contextRevision: 1, routeKey: "route-A", uptimeSec: 105.0,
            battery: bms, liveEnergy: liveNear, baseline: baseline, prediction: predNear,
            targetArrivalSocPercent: 20.0, remainingDistanceMeters: 39_800
        )
        XCTAssertEqual(eHyst1.status, .normal)

        // Second consecutive tick confirming .nearBudget -> switches cleanly
        let eHyst2 = smoother.update(
            contextRevision: 1, routeKey: "route-A", uptimeSec: 110.0,
            battery: bms, liveEnergy: liveNear, baseline: baseline, prediction: predNear,
            targetArrivalSocPercent: 20.0, remainingDistanceMeters: 39_600
        )
        XCTAssertEqual(eHyst2.status, .nearBudget)

        // Reroute resets smoother immediately without hysteresis delay
        let eReroute = smoother.update(
            contextRevision: 2, routeKey: "route-A", uptimeSec: 110.2, isRerouting: true,
            battery: bms, liveEnergy: liveNormal, baseline: baseline, prediction: predNormal,
            targetArrivalSocPercent: 20.0, remainingDistanceMeters: 40_000
        )
        XCTAssertEqual(eReroute.status, .normal)
    }

    func testTargetSocEcoSpeedSuggestionRespectsRoadSpeedLimitSafetyRedline() {
        let multiTrip = makeSteadyTrip(
            id: "eco-nav",
            segments: [
                (count: 100, stepSec: 1.0, speedKmh: 27.0, powerW: 675.0, altStart: 10.0, altStepPerPt: 0.0), // 25 Wh/km
                (count: 100, stepSec: 1.0, speedKmh: 37.0, powerW: 1295.0, altStart: 10.0, altStepPerPt: 0.0) // 35 Wh/km
            ]
        )
        let ecoReport = EcoSpeedAnalyticsEngine.analyze(trips: [multiTrip])
        let bms = LiveBatteryEnergyInput(
            isDemoOrPreview: false, bmsConnected: true, bmsIsFresh: true,
            bmsSocPercent: 60, bmsRemainingAh: 25.0, bmsDesignAh: 41.6666667, bmsNominalVoltageV: 72.0, activeDeviceUUID: "BMS-1"
        )
        let pred = makePrediction(currentSoc: 60, remainingWh: 1800, packWh: 3000, effectiveWhPerKm: 40, remKm: 40, arrivalSoc: 6.7)
        let liveOver = LiveEnergyConsumptionInput(rollingWhPerKm: 40.0, rollingWindowKm: 1.5, sessionDistanceKm: 5.0)

        // Road limit 28 km/h -> upper bound MUST NOT exceed 28 km/h
        let evalClamped = NavigationTargetSocSolver.solve(
            battery: bms, liveEnergy: liveOver, baseline: HistoricalEnergyBaseline(), prediction: pred,
            targetArrivalSocPercent: 20.0, remainingDistanceMeters: 40_000,
            roadSpeedLimitKmh: 28.0, ecoSpeedReport: ecoReport
        )
        XCTAssertEqual(evalClamped.status, .overBudget)
        let range = try! XCTUnwrap(evalClamped.recommendedSpeedRangeKmh)
        XCTAssertLessThanOrEqual(range.upperBound, 28.0)
        XCTAssertTrue(evalClamped.speedSuggestionClampedToLimit)

        // Road limit 20 km/h (below lowest qualifying 25-30 bin) -> MUST NOT suggest speeding
        let evalNoSpeeding = NavigationTargetSocSolver.solve(
            battery: bms, liveEnergy: liveOver, baseline: HistoricalEnergyBaseline(), prediction: pred,
            targetArrivalSocPercent: 20.0, remainingDistanceMeters: 40_000,
            roadSpeedLimitKmh: 20.0, ecoSpeedReport: ecoReport
        )
        XCTAssertNil(evalNoSpeeding.recommendedSpeedRangeKmh)
        XCTAssertNotNil(evalNoSpeeding.speedSuggestionNote)

        // GlobalNavigationTargetSocOverlay toggle & isolation
        let origEnabled = GlobalNavigationTargetSocOverlay.isEnabled
        let origTarget = GlobalNavigationTargetSocOverlay.targetArrivalSocPercent
        defer {
            GlobalNavigationTargetSocOverlay.isEnabled = origEnabled
            GlobalNavigationTargetSocOverlay.targetArrivalSocPercent = origTarget
        }
        GlobalNavigationTargetSocOverlay.isEnabled = true
        GlobalNavigationTargetSocOverlay.targetArrivalSocPercent = 120.0 // clamped to max
        XCTAssertEqual(GlobalNavigationTargetSocOverlay.targetArrivalSocPercent, NavigationTargetSocConfig.default.maxTargetSocPercent)
        XCTAssertNotNil(GlobalNavigationTargetSocOverlay.compactPillText(for: evalClamped))
    }

    // MARK: - 3. Custom Range Selection Engine Tests

    func testTripRangeSelectionMatchesTripMetricsRecomputerAndIsReadOnly() {
        let trip = makeSteadyTrip(
            id: "range-1",
            startTs: 1_700_000_000,
            segments: [
                (count: 40, stepSec: 1.0, speedKmh: 36.0, powerW: 1200.0, altStart: 10.0, altStepPerPt: 0.2),
                (count: 20, stepSec: 1.0, speedKmh: 36.0, powerW: -300.0, altStart: 18.0, altStepPerPt: -0.2)
            ]
        )
        let originalSnapshot = trip

        // Full range must match TripMetricsRecomputer identically
        let full = TripRangeSelectionEngine.analyze(
            trip: trip,
            startTimestamp: trip.trackPoints.first!.timestamp,
            endTimestamp: trip.trackPoints.last!.timestamp
        )
        XCTAssertEqual(full.distanceKm, trip.summary.distanceKm, accuracy: 1e-9)
        XCTAssertEqual(full.consumedWh, trip.summary.consumedWh, accuracy: 1e-9)
        XCTAssertEqual(full.regenWh, trip.summary.regenWh, accuracy: 1e-9)
        XCTAssertEqual(full.netWh, max(0.0, trip.summary.consumedWh - trip.summary.regenWh), accuracy: 1e-9)
        XCTAssertEqual(full.maxSpeedKmh, trip.summary.maxSpeedKmh, accuracy: 1e-9)
        XCTAssertNil(full.batteryTempDeltaC, "TripTrackPoint has no battery temperature; must remain nil")
        XCTAssertEqual(trip, originalSnapshot, "Range selection must be strictly read-only")

        // Sub-range by indices [10...30] must match TripMetricsRecomputer on slice 10..<31
        let sub = TripRangeSelectionEngine.analyze(trip: trip, startIndex: 10, endIndex: 30)
        let expected = TripMetricsRecomputer.recompute(
            tripId: trip.id,
            trackPoints: Array(trip.trackPoints[10...30]),
            segmentRanges: [(range: 0..<21, sourceTripId: trip.id, fallbackSummary: nil)],
            archiveReason: "range_selection",
            note: nil,
            updatedAt: trip.trackPoints[30].timestamp
        )
        XCTAssertEqual(sub.distanceKm, expected.summary.distanceKm, accuracy: 1e-9)
        XCTAssertEqual(sub.consumedWh, expected.summary.consumedWh, accuracy: 1e-9)
        XCTAssertEqual(sub.regenWh, expected.summary.regenWh, accuracy: 1e-9)
    }

    func testTripRangeSelectionBoundaryNormalizationInterpolationAndNoCrossGapFabrication() {
        let base: TimeInterval = 1_700_000_000
        var pts: [TripTrackPoint] = []
        // Seg 1: 0..10s at 36 km/h (10 m/s), 1000W
        for i in 0...10 {
            pts.append(TripTrackPoint(timestamp: base + Double(i), latitude: 31.23, longitude: 121.47, altitudeMeters: 10.0, speedKmh: 36.0, powerWatts: 1000.0))
        }
        // Gap of 30s (10 -> 40s), Seg 2: 40..50s at 36 km/h, 1000W
        for i in 40...50 {
            pts.append(TripTrackPoint(timestamp: base + Double(i), latitude: 31.24, longitude: 121.48, altitudeMeters: 10.0, speedKmh: 36.0, powerWatts: 1000.0))
        }
        let rec = TripMetricsRecomputer.recompute(
            tripId: "gap-trip",
            trackPoints: pts,
            segmentRanges: [
                (range: 0..<11, sourceTripId: "s1", fallbackSummary: nil),
                (range: 11..<22, sourceTripId: "s2", fallbackSummary: nil)
            ],
            archiveReason: "merged",
            note: nil,
            updatedAt: base + 50
        )
        let trip = RecordedTrip(summary: rec.summary, trackPoints: pts, segments: rec.segments)

        // 1. Reversed + out-of-bounds endpoints -> swapped & clamped
        let normRes = TripRangeSelectionEngine.analyze(trip: trip, startTimestamp: base + 999, endTimestamp: base - 999)
        XCTAssertTrue(normRes.selection.wasSwapped)
        XCTAssertTrue(normRes.selection.wasClamped)
        XCTAssertEqual(normRes.distanceKm, 0.20, accuracy: 0.002, "Must NEVER fabricate distance across 30s gap")
        XCTAssertTrue(normRes.dataQuality.crossesSegmentBoundary)
        XCTAssertEqual(normRes.dataQuality.segmentCount, 2)

        // 2. Continuous boundary interpolation inside Seg 1: [base + 2.5, base + 7.5] -> 5.0s -> 0.05 km
        let interpRes = TripRangeSelectionEngine.analyze(trip: trip, startTimestamp: base + 2.5, endTimestamp: base + 7.5)
        XCTAssertTrue(interpRes.selection.isInterpolatedStart)
        XCTAssertTrue(interpRes.selection.isInterpolatedEnd)
        XCTAssertEqual(interpRes.distanceKm, 0.05, accuracy: 0.001)
        XCTAssertEqual(interpRes.consumedWh, 1000.0 * 5.0 / 3600.0, accuracy: 0.01)

        // 3. Selection starting & ending inside the 30s gap [base + 15, base + 35] -> ZERO fabricated distance/energy!
        let inGap = TripRangeSelectionEngine.analyze(trip: trip, startTimestamp: base + 15.0, endTimestamp: base + 35.0)
        XCTAssertFalse(inGap.selection.isInterpolatedStart)
        XCTAssertFalse(inGap.selection.isInterpolatedEnd)
        XCTAssertEqual(inGap.distanceKm, 0.0, accuracy: 1e-9)
        XCTAssertEqual(inGap.consumedWh, 0.0, accuracy: 1e-9)
    }

    func testTripRangeSelectionOutOfOrderDuplicatesAndGpsLessTelemetry() {
        let base: TimeInterval = 1_700_000_000
        let rawPts: [TripTrackPoint] = [
            TripTrackPoint(timestamp: base + 4, latitude: 0, longitude: 0, altitudeMeters: 0, speedKmh: 36.0, powerWatts: 1000.0),
            TripTrackPoint(timestamp: base + 0, latitude: 0, longitude: 0, altitudeMeters: 0, speedKmh: 36.0, powerWatts: 1000.0),
            TripTrackPoint(timestamp: base + 2, latitude: 0, longitude: 0, altitudeMeters: 0, speedKmh: 36.0, powerWatts: 1000.0),
            TripTrackPoint(timestamp: base + 2, latitude: 0, longitude: 0, altitudeMeters: 0, speedKmh: 99.0, powerWatts: 9999.0), // duplicate ts dropped
            TripTrackPoint(timestamp: base + 6, latitude: 0, longitude: 0, altitudeMeters: 0, speedKmh: 36.0, powerWatts: 1000.0)
        ]
        let summary = CustomTripArchiveSummary(
            id: "nogps", startedAt: base, endedAt: base + 6, distanceKm: 0.06, durationSec: 6,
            maxSpeedKmh: 36, avgSpeedKmh: 36, peakPowerWatts: 1000, peakRegenWatts: 0,
            consumedWh: 1.67, regenWh: 0, avgWhPerKm: nil, maxCellDeltaMv: nil, maxCellTempC: nil, maxMosTempC: nil, archiveReason: "manual"
        )
        let trip = RecordedTrip(summary: summary, trackPoints: rawPts)

        let res = TripRangeSelectionEngine.analyze(trip: trip, startTimestamp: base, endTimestamp: base + 6)
        XCTAssertEqual(res.dataQuality.validGpsRatio, 0.0, accuracy: 1e-9)
        XCTAssertEqual(res.distanceKm, 0.06, accuracy: 0.001)
        XCTAssertEqual(res.maxSpeedKmh, 36.0, accuracy: 0.1)
    }

    func testTripRangePrefixIndexQuickPreviewPerformanceAndAccuracy() {
        // Construct a 6,000-point long trip (100 minutes at 1 Hz)
        let count = 6_000
        let base: TimeInterval = 1_700_000_000
        let trip = makeSteadyTrip(
            id: "long-6k",
            startTs: base,
            segments: [(count: count, stepSec: 1.0, speedKmh: 36.0, powerW: 1080.0, altStart: 12.0, altStepPerPt: 0.0)]
        )

        let index = TripRangeSelectionEngine.buildPrefixIndex(for: trip)
        let startWall = CFAbsoluteTimeGetCurrent()
        var lastPreview: TripRangeQuickPreview?
        for step in 0..<100 {
            let s = base + Double(step * 20) + 0.5
            let e = base + Double(3000 + step * 20) + 0.5
            lastPreview = index.quickPreview(startTimestamp: s, endTimestamp: e)
        }
        let elapsedSec = CFAbsoluteTimeGetCurrent() - startWall
        XCTAssertLessThan(elapsedSec, 0.25, "100 O(log N) previews on 6,000 points must be fast enough for 60fps dragging")

        let preview = try! XCTUnwrap(lastPreview)
        let exact = TripRangeSelectionEngine.analyze(
            trip: trip,
            startTimestamp: preview.selection.startTimestamp,
            endTimestamp: preview.selection.endTimestamp
        )
        XCTAssertEqual(preview.distanceKm, exact.distanceKm, accuracy: 0.002)
        XCTAssertEqual(preview.consumedWh, exact.consumedWh, accuracy: 0.05)
        XCTAssertEqual(preview.avgWhPerKm ?? 0, exact.avgWhPerKm ?? 0, accuracy: 0.1)
    }

    // MARK: - 4. Manual Marker Store & Lifecycle Tests

    func testManualMarkerLiveDebounceGpsNilAndRestartPersistence() throws {
        let dir = try makeTempDir("markers_persist")
        defer { try? FileManager.default.removeItem(at: dir) }

        let store1 = TripManualMarkerStore(directoryURL: dir, debounceIntervalSec: 1.5)
        // 1. Live marker with invalid (0,0) GPS -> latitude & longitude MUST be nil
        let m1 = try XCTUnwrap(store1.addLiveMarker(
            rideSessionId: "sess-1",
            kind: .roadHazard,
            createdAt: 1_700_000_010.0,
            elapsedSec: 10.0,
            latitude: 0.0,
            longitude: 0.0,
            speedKmh: 34.5,
            powerWatts: 1150.0,
            voltageV: 71.8,
            socPercent: 82
        ))
        XCTAssertNil(m1.latitude)
        XCTAssertNil(m1.longitude)
        XCTAssertFalse(m1.hasValidCoordinate)
        XCTAssertEqual(m1.speedKmh, 34.5)

        // 2. Rapid misclick 0.8s later -> suppressed by 1.5s debounce
        let suppressed = store1.addLiveMarker(
            rideSessionId: "sess-1",
            kind: .general,
            createdAt: 1_700_000_010.8
        )
        XCTAssertNil(suppressed)

        // 3. Valid click 2.0s later with real GPS -> accepted
        let m2 = try XCTUnwrap(store1.addLiveMarker(
            rideSessionId: "sess-1",
            kind: .scenic,
            createdAt: 1_700_000_012.0,
            elapsedSec: 12.0,
            latitude: 31.2304,
            longitude: 121.4737,
            speedKmh: 28.0
        ))
        XCTAssertTrue(m2.hasValidCoordinate)

        // 4. Simulate process restart by instantiating a brand new store on the same directory
        let store2 = TripManualMarkerStore(directoryURL: dir, debounceIntervalSec: 1.5)
        let restored = store2.markers(forRideSessionId: "sess-1")
        XCTAssertEqual(restored.count, 2)
        XCTAssertEqual(restored.map(\.id), [m1.id, m2.id])
        XCTAssertNil(restored[0].latitude)
        XCTAssertEqual(restored[1].latitude ?? 0, 31.2304, accuracy: 1e-6)
    }

    func testManualMarkerArchiveBindingCrudAndExportImport() throws {
        let dir = try makeTempDir("markers_crud")
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = TripManualMarkerStore(directoryURL: dir, debounceIntervalSec: 0.0)
        let mLive = try XCTUnwrap(store.addLiveMarker(rideSessionId: "sess-arc", kind: .testStart, createdAt: 100.0))
        XCTAssertNil(mLive.tripId)

        let boundCount = store.bindRideSession("sess-arc", toTripId: "trip-arc")
        XCTAssertEqual(boundCount, 1)
        XCTAssertEqual(store.markers(forTripId: "trip-arc").map(\.id), [mLive.id])

        // Historical marker + update note & kind + delete
        let mHist = try XCTUnwrap(store.addHistoricalMarker(tripId: "trip-arc", kind: .testEnd, createdAt: 200.0, note: "初始备注"))
        XCTAssertTrue(mHist.isHistoricalManual)

        let updated = try XCTUnwrap(store.updateMarker(id: mHist.id, kind: .vehicleAnomaly, note: .some("电控异响")))
        XCTAssertEqual(updated.kind, .vehicleAnomaly)
        XCTAssertEqual(updated.note, "电控异响")

        // Export & import into a separate store
        let json = try store.exportJSON(forTripIds: ["trip-arc"])
        let dir2 = try makeTempDir("markers_import")
        defer { try? FileManager.default.removeItem(at: dir2) }
        let store2 = TripManualMarkerStore(directoryURL: dir2)
        let summary1 = try store2.importJSON(json)
        XCTAssertEqual(summary1.addedCount, 2)
        XCTAssertEqual(store2.markers(forTripId: "trip-arc").count, 2)

        // Re-importing identical JSON skips duplicates
        let summary2 = try store2.importJSON(json)
        XCTAssertEqual(summary2.addedCount, 0)
        XCTAssertEqual(summary2.skippedCount, 2)

        XCTAssertTrue(store.deleteMarker(id: mHist.id))
        XCTAssertEqual(store.markers(forTripId: "trip-arc").count, 1)
    }

    func testManualMarkerMergeSplitUndoAndCrashRecoveryViaCoordinator() throws {
        let dir = try makeTempDir("markers_tx")
        defer { try? FileManager.default.removeItem(at: dir) }

        let defaults = UserDefaults(suiteName: "phase1_markers_\(UUID().uuidString)")!
        let recorder = TripRecorderStore(storageDirectory: dir)
        let draftCoord = TripDraftCoordinator(sessionHub: CustomRideSessionHub(), recorderStore: recorder)
        let sidecarStore = RideTripSidecarStore(userDefaults: defaults)
        let markerStore = TripManualMarkerStore(directoryURL: dir, debounceIntervalSec: 0.0)

        let editCoord = TripEditTransactionCoordinator(
            recorderStore: recorder,
            draftCoordinator: draftCoord,
            sidecarStore: sidecarStore,
            activeSessionIdProvider: { nil },
            manualMarkerHooks: markerStore.makeTripEditBindingHooks()
        )

        let tripA = makeSteadyTrip(
            id: "MK-A", startTs: 1_700_000_000,
            segments: [(count: 25, stepSec: 1.0, speedKmh: 36.0, powerW: 1000.0, altStart: 10.0, altStepPerPt: 0.0)]
        )
        let tripB = makeSteadyTrip(
            id: "MK-B", startTs: 1_700_000_300,
            segments: [(count: 25, stepSec: 1.0, speedKmh: 36.0, powerW: 1000.0, altStart: 10.0, altStepPerPt: 0.0)]
        )
        _ = try recorder.save(tripA)
        _ = try recorder.save(tripB)

        let mA = try XCTUnwrap(markerStore.addHistoricalMarker(tripId: "MK-A", kind: .testStart, createdAt: 1_700_000_010))
        let mB = try XCTUnwrap(markerStore.addHistoricalMarker(tripId: "MK-B", kind: .testEnd, createdAt: 1_700_000_310))

        // 1. Merge A + B -> both markers rebind to mergedTrip.id
        guard case .success(let mergeRes) = editCoord.executeMerge(trips: [tripA, tripB]) else {
            return XCTFail("Merge failed")
        }
        let mergedId = mergeRes.mergedTrip.id
        XCTAssertEqual(Set(markerStore.markers(forTripId: mergedId).map(\.id)), Set([mA.id, mB.id]))
        XCTAssertTrue(markerStore.markers(forTripId: "MK-A").isEmpty)
        XCTAssertTrue(markerStore.markers(forTripId: "MK-B").isEmpty)

        // 2. Split merged trip at midpoint (1_700_000_150) -> mA (< split) in part1, mB (>= split) in part2
        guard case .success(let splitRes) = editCoord.executeSplit(trip: mergeRes.mergedTrip, atTimestamp: 1_700_000_150) else {
            return XCTFail("Split failed")
        }
        XCTAssertEqual(markerStore.markers(forTripId: splitRes.first.id).map(\.id), [mA.id])
        XCTAssertEqual(markerStore.markers(forTripId: splitRes.second.id).map(\.id), [mB.id])

        // 3. Undo split -> both markers remap onto newly restored merged trip UUID
        guard case .success(let restoredFromSplit) = editCoord.undoEdit(editId: splitRes.editId) else {
            return XCTFail("Undo split failed")
        }
        let restoredMergedId = try XCTUnwrap(restoredFromSplit.first?.id)
        XCTAssertEqual(Set(markerStore.markers(forTripId: restoredMergedId).map(\.id)), Set([mA.id, mB.id]))

        // 4. Undo merge -> markers remap onto the two fresh restored original trip UUIDs (one each)
        guard case .success(let restoredOriginals) = editCoord.undoEdit(editId: mergeRes.editId) else {
            return XCTFail("Undo merge failed")
        }
        XCTAssertEqual(restoredOriginals.count, 2)
        let restoredMarkerCounts = restoredOriginals.map { markerStore.markers(forTripId: $0.id).count }.sorted()
        XCTAssertEqual(restoredMarkerCounts, [1, 1])
    }

    func testManualMarkerPairToRangeSelectionAndTimelineMerge() throws {
        let base: TimeInterval = 1_700_000_000
        let trip = makeSteadyTrip(
            id: "mk-range",
            startTs: base,
            segments: [(count: 60, stepSec: 1.0, speedKmh: 36.0, powerW: 1080.0, altStart: 10.0, altStepPerPt: 0.0)]
        )
        let mEnd = TripManualMarker(tripId: "mk-range", kind: .testEnd, createdAt: base + 40.0, note: "终点")
        let mStart = TripManualMarker(tripId: "mk-range", kind: .testStart, createdAt: base + 10.0, note: "起点")
        let mSame = TripManualMarker(tripId: "mk-range", kind: .general, createdAt: base + 10.0)

        // Identical timestamp -> nil (zero span)
        XCTAssertNil(TripManualMarkerStore.rangeFromMarkers(mStart, mSame))

        // Reversed markers auto-ordered
        let bounds = try XCTUnwrap(TripManualMarkerStore.rangeFromMarkers(mEnd, mStart))
        XCTAssertEqual(bounds.startTimestamp, base + 10.0)
        XCTAssertEqual(bounds.endTimestamp, base + 40.0)

        let report = TripRangeSelectionEngine.analyze(
            trip: trip,
            startTimestamp: bounds.startTimestamp,
            endTimestamp: bounds.endTimestamp,
            manualMarkers: [mStart, mEnd]
        )
        XCTAssertEqual(report.distanceKm, 0.30, accuracy: 0.002)
        XCTAssertEqual(report.manualMarkers.count, 2)
        let manualEvents = report.timelineEvents.filter { $0.category == .manualMarker }
        XCTAssertEqual(manualEvents.count, 2)
        XCTAssertTrue(manualEvents.first?.detail.contains("起点") == true)
    }

    // MARK: - Independent Review Remediation Regression Tests (P1-01/02/03 & P2-01/02)

    private final class FaultInjectingTripFileSystem: TripFileSystem, @unchecked Sendable {
        private let base = DefaultTripFileSystem()
        private let lock = NSLock()
        var failWriteURLPredicate: ((URL) -> Error?)?
        var failRemoveURLPredicate: ((URL) -> Error?)?
        var writeDelayPredicate: ((URL) -> TimeInterval)?

        func createDirectory(at url: URL, fileProtection: Bool) throws {
            try base.createDirectory(at: url, fileProtection: fileProtection)
        }

        func writeAtomic(_ data: Data, to url: URL, fileProtection: Bool) throws {
            if let delay = lock.withLock({ writeDelayPredicate?(url) }), delay > 0 {
                Thread.sleep(forTimeInterval: delay)
            }
            if let err = lock.withLock({ failWriteURLPredicate?(url) }) {
                throw err
            }
            try base.writeAtomic(data, to: url, fileProtection: fileProtection)
        }

        func appendAndSync(_ data: Data, to url: URL, fileProtection: Bool) throws {
            if let err = lock.withLock({ failWriteURLPredicate?(url) }) {
                throw err
            }
            try base.appendAndSync(data, to: url, fileProtection: fileProtection)
        }

        func truncateFile(at url: URL, toLength length: UInt64) throws {
            try base.truncateFile(at: url, toLength: length)
        }

        func readData(from url: URL) throws -> Data {
            try base.readData(from: url)
        }

        func contentsOfDirectory(at url: URL) throws -> [URL] {
            try base.contentsOfDirectory(at: url)
        }

        func fileExists(at url: URL) -> Bool {
            base.fileExists(at: url)
        }

        func removeItem(at url: URL) throws {
            if let err = lock.withLock({ failRemoveURLPredicate?(url) }) {
                throw err
            }
            try base.removeItem(at: url)
        }

        func moveItem(from src: URL, to dst: URL) throws {
            try base.moveItem(from: src, to: dst)
        }
    }

    func testReview01_MergeAddMarkerThenUndoHasNoOrphanMarkers() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("nd_rev01_\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let defaults = UserDefaults(suiteName: "nd_rev01_\(UUID().uuidString)")!
        let recorder = TripRecorderStore(storageDirectory: dir)
        let draftCoord = TripDraftCoordinator(sessionHub: CustomRideSessionHub(), recorderStore: recorder)
        let sidecarStore = RideTripSidecarStore(userDefaults: defaults)
        let markerStore = TripManualMarkerStore(directoryURL: dir, debounceIntervalSec: 0.0)
        let editCoord = TripEditTransactionCoordinator(
            recorderStore: recorder,
            draftCoordinator: draftCoord,
            sidecarStore: sidecarStore,
            activeSessionIdProvider: { nil },
            manualMarkerHooks: markerStore.makeTripEditBindingHooks()
        )

        let tripA = makeSteadyTrip(
            id: "REV1-A", startTs: 1_700_000_000,
            segments: [(count: 25, stepSec: 1.0, speedKmh: 36.0, powerW: 1000.0, altStart: 10.0, altStepPerPt: 0.0)]
        )
        let tripB = makeSteadyTrip(
            id: "REV1-B", startTs: 1_700_000_300,
            segments: [(count: 25, stepSec: 1.0, speedKmh: 36.0, powerW: 1000.0, altStart: 10.0, altStepPerPt: 0.0)]
        )
        _ = try recorder.save(tripA)
        _ = try recorder.save(tripB)

        guard case .success(let mergeRes) = editCoord.executeMerge(trips: [tripA, tripB]) else {
            return XCTFail("Merge failed")
        }
        let mergedId = mergeRes.mergedTrip.id

        // Add markers AFTER merge: one in A's span, one in B's span, one in the gap between A and B.
        let mInA = try markerStore.addHistoricalMarkerResult(tripId: mergedId, kind: .testStart, createdAt: 1_700_000_010).get()
        let mInB = try markerStore.addHistoricalMarkerResult(tripId: mergedId, kind: .testEnd, createdAt: 1_700_000_310).get()
        let mGap = try markerStore.addHistoricalMarkerResult(tripId: mergedId, kind: .roadHazard, createdAt: 1_700_000_150).get()

        guard case .success(let restored) = editCoord.undoEdit(editId: mergeRes.editId) else {
            return XCTFail("Undo merge failed")
        }
        let restoredA = try XCTUnwrap(restored.first(where: { $0.editLineage?.restoredFromTripId == "REV1-A" }))
        let restoredB = try XCTUnwrap(restored.first(where: { $0.editLineage?.restoredFromTripId == "REV1-B" }))

        XCTAssertEqual(markerStore.marker(id: mInA.id)?.tripId, restoredA.id)
        XCTAssertEqual(markerStore.marker(id: mInB.id)?.tripId, restoredB.id)
        // Gap marker is preserved (not deleted) and detached from dead mergedId
        XCTAssertNotNil(markerStore.marker(id: mGap.id))
        XCTAssertNil(markerStore.marker(id: mGap.id)?.tripId)
        XCTAssertTrue(markerStore.markers(forTripId: mergedId).isEmpty)
        XCTAssertEqual(markerStore.lastUnassignedRevertMarkerIds, [mGap.id])
    }

    func testReview02_SplitAddMarkersOnBothPartsThenUndoRebindsAllToRestoredOriginal() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("nd_rev02_\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let defaults = UserDefaults(suiteName: "nd_rev02_\(UUID().uuidString)")!
        let recorder = TripRecorderStore(storageDirectory: dir)
        let draftCoord = TripDraftCoordinator(sessionHub: CustomRideSessionHub(), recorderStore: recorder)
        let sidecarStore = RideTripSidecarStore(userDefaults: defaults)
        let markerStore = TripManualMarkerStore(directoryURL: dir, debounceIntervalSec: 0.0)
        let editCoord = TripEditTransactionCoordinator(
            recorderStore: recorder,
            draftCoordinator: draftCoord,
            sidecarStore: sidecarStore,
            activeSessionIdProvider: { nil },
            manualMarkerHooks: markerStore.makeTripEditBindingHooks()
        )

        let tripA = makeSteadyTrip(
            id: "REV2-A", startTs: 1_700_000_000,
            segments: [(count: 60, stepSec: 1.0, speedKmh: 36.0, powerW: 1000.0, altStart: 10.0, altStepPerPt: 0.0)]
        )
        _ = try recorder.save(tripA)
        let mOrig = try markerStore.addHistoricalMarkerResult(tripId: "REV2-A", kind: .general, createdAt: 1_700_000_005).get()

        guard case .success(let splitRes) = editCoord.executeSplit(trip: tripA, atTimestamp: 1_700_000_030) else {
            return XCTFail("Split failed")
        }
        let mPart1 = try markerStore.addHistoricalMarkerResult(tripId: splitRes.first.id, kind: .testStart, createdAt: 1_700_000_012).get()
        let mPart2 = try markerStore.addHistoricalMarkerResult(tripId: splitRes.second.id, kind: .testEnd, createdAt: 1_700_000_045).get()

        guard case .success(let restored) = editCoord.undoEdit(editId: splitRes.editId) else {
            return XCTFail("Undo split failed")
        }
        let restoredAId = try XCTUnwrap(restored.first?.id)
        XCTAssertEqual(Set(markerStore.markers(forTripId: restoredAId).map(\.id)), Set([mOrig.id, mPart1.id, mPart2.id]))
        XCTAssertTrue(markerStore.markers(forTripId: splitRes.first.id).isEmpty)
        XCTAssertTrue(markerStore.markers(forTripId: splitRes.second.id).isEmpty)
        XCTAssertTrue(markerStore.lastUnassignedRevertMarkerIds.isEmpty)
    }

    func testReview03_ManualMarkerWriteENOSPCReportsFailureAndPreservesDiskData() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("nd_rev03_\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let fs = FaultInjectingTripFileSystem()
        let store = TripManualMarkerStore(directoryURL: dir, fileSystem: fs, debounceIntervalSec: 0.0)

        let baseline = try store.addLiveMarkerResult(
            rideSessionId: "sess-ok",
            kind: .general,
            createdAt: 1_700_000_010
        ).get()

        // Inject ENOSPC on every write
        let enospc = NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC), userInfo: [NSLocalizedDescriptionKey: "No space left on device"])
        fs.failWriteURLPredicate = { _ in enospc }

        // Synchronous Result API must report failure and NOT pollute memory
        let syncRes = store.addLiveMarkerResult(rideSessionId: "sess-ok", kind: .roadHazard, createdAt: 1_700_000_020)
        if case .failure(.persistenceFailed) = syncRes {
            // expected
        } else {
            XCTFail("Expected .persistenceFailed from sync API, got \(syncRes)")
        }
        XCTAssertEqual(store.allMarkers().map(\.id), [baseline.id])

        // Async API must also report failure and NOT pollute memory
        let exp = expectation(description: "async write failure")
        store.addLiveMarkerAsync(rideSessionId: "sess-ok", kind: .scenic, createdAt: 1_700_000_030) { result in
            if case .failure(.persistenceFailed) = result {
                // expected
            } else {
                XCTFail("Expected .persistenceFailed from async API, got \(result)")
            }
            exp.fulfill()
        }
        wait(for: [exp], timeout: 5.0)
        XCTAssertEqual(store.allMarkers().map(\.id), [baseline.id])

        // Reload fresh store from disk: original baseline marker is 100% intact
        let reloaded = TripManualMarkerStore(directoryURL: dir, fileSystem: DefaultTripFileSystem(), debounceIntervalSec: 0.0)
        XCTAssertEqual(reloaded.storageState, .healthy)
        XCTAssertEqual(reloaded.allMarkers(), [baseline])
    }

    func testReview04_ManualMarkerCorruptedFileRefusesOverwrite() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("nd_rev04_\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let fileURL = dir.appendingPathComponent(TripManualMarkerStore.defaultFilename)
        let rawCorrupted = Data("{not valid json!!!".utf8)
        try rawCorrupted.write(to: fileURL)

        let store = TripManualMarkerStore(directoryURL: dir, debounceIntervalSec: 0.0)
        if case .corrupted = store.storageState {
            // expected
        } else {
            XCTFail("Expected .corrupted storage state, got \(store.storageState)")
        }

        if case .failure(.storageCorrupted) = store.addLiveMarkerResult(rideSessionId: "s1", createdAt: 1_700_000_010) {
        } else {
            XCTFail("Expected addLiveMarkerResult to refuse overwrite on corrupted file")
        }
        if case .failure(.storageCorrupted) = store.addHistoricalMarkerResult(tripId: "t1", createdAt: 1_700_000_010) {
        } else {
            XCTFail("Expected addHistoricalMarkerResult to refuse overwrite on corrupted file")
        }
        if case .failure(.storageCorrupted) = store.updateMarkerResult(id: "any", kind: .scenic) {
        } else {
            XCTFail("Expected updateMarkerResult to refuse overwrite on corrupted file")
        }
        if case .failure(.storageCorrupted) = store.deleteMarkerResult(id: "any") {
        } else {
            XCTFail("Expected deleteMarkerResult to refuse overwrite on corrupted file")
        }

        // Original corrupted bytes on disk MUST remain 100% untouched
        let afterBytes = try Data(contentsOf: fileURL)
        XCTAssertEqual(afterBytes, rawCorrupted)
    }

    func testReview05_EditPreparingRollbackDeleteFailureKeepsManifestAndRecoversOnRestart() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("nd_rev05_\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let defaults = UserDefaults(suiteName: "nd_rev05_\(UUID().uuidString)")!
        let fs = FaultInjectingTripFileSystem()
        let recorder = TripRecorderStore(storageDirectory: dir, fileSystem: fs)
        let draftCoord = TripDraftCoordinator(sessionHub: CustomRideSessionHub(), recorderStore: recorder)
        let sidecarStore = RideTripSidecarStore(userDefaults: defaults)
        let editCoord = TripEditTransactionCoordinator(
            recorderStore: recorder,
            draftCoordinator: draftCoord,
            sidecarStore: sidecarStore,
            activeSessionIdProvider: { nil }
        )

        let tripA = makeSteadyTrip(
            id: "REV5-A", startTs: 1_700_000_000,
            segments: [(count: 60, stepSec: 1.0, speedKmh: 36.0, powerW: 1000.0, altStart: 10.0, altStepPerPt: 0.0)]
        )
        _ = try recorder.save(tripA)

        // Allow first split part write, fail second split part write, AND fail deletion during rollback.
        var savedNewTripCount = 0
        let ioErr = NSError(domain: NSPOSIXErrorDomain, code: Int(EIO), userInfo: [NSLocalizedDescriptionKey: "Injected I/O failure"])
        fs.failWriteURLPredicate = { url in
            if url.lastPathComponent.hasSuffix(".json")
                && !url.path.contains("EditBackups")
                && !url.lastPathComponent.contains("REV5-A") {
                savedNewTripCount += 1
                if savedNewTripCount >= 2 {
                    return ioErr
                }
            }
            return nil
        }
        fs.failRemoveURLPredicate = { url in
            if url.pathExtension == "json" && !url.path.contains("EditBackups") {
                return ioErr
            }
            return nil
        }

        let res = editCoord.executeSplit(trip: tripA, atTimestamp: 1_700_000_030)
        if case .failure = res {
            // expected
        } else {
            XCTFail("Expected split to fail when second write fails")
        }

        // Manifest backup directory MUST be preserved because rollback deletion failed
        let backupDirs = try FileManager.default.contentsOfDirectory(at: editCoord.backupsRootURL, includingPropertiesForKeys: nil)
        XCTAssertEqual(backupDirs.count, 1)

        // Clear injected faults and simulate restart recovery
        fs.failWriteURLPredicate = nil
        fs.failRemoveURLPredicate = nil

        let recovery = editCoord.recoverInterruptedTransactions()
        XCTAssertEqual(recovery.rolledBackPreparingCount, 1)
        XCTAssertTrue(recovery.errors.isEmpty)

        // Backup directory is now cleaned up and only the original trip remains
        let remainingBackups = (try? FileManager.default.contentsOfDirectory(at: editCoord.backupsRootURL, includingPropertiesForKeys: nil)) ?? []
        XCTAssertTrue(remainingBackups.isEmpty)
        let finalTrips = recorder.loadAll()
        XCTAssertEqual(finalTrips.map(\.id), ["REV5-A"])
    }

    func testReview06_EcoSpeedCacheConfigChangeAndRevisionChangeMatchUncachedResult() {
        let base: TimeInterval = 1_700_000_000
        let trip = makeSteadyTrip(
            id: "REV6-A",
            startTs: base,
            segments: [
                (count: 100, stepSec: 1.0, speedKmh: 20.0, powerW: 400.0, altStart: 10.0, altStepPerPt: 0.0),
                (count: 100, stepSec: 1.0, speedKmh: 40.0, powerW: 1200.0, altStart: 10.0, altStepPerPt: 0.0)
            ]
        )

        let cache = EcoSpeedAnalyticsCache()
        let configA = EcoSpeedAnalysisConfig(minCruiseSpeedKmh: 5.0)
        let configB = EcoSpeedAnalysisConfig(minCruiseSpeedKmh: 30.0)

        let cachedA = cache.analyze(trips: [trip], config: configA, storeMutationRevision: 1)
        let uncachedA = EcoSpeedAnalyticsEngine.analyze(trips: [trip], config: configA)
        XCTAssertEqual(cachedA, uncachedA)
        XCTAssertEqual(cache.cacheMissCount, 1)

        // Same config & revision -> cache hit
        _ = cache.analyze(trips: [trip], config: configA, storeMutationRevision: 1)
        XCTAssertEqual(cache.cacheHitCount, 1)

        // Different config (same trip updatedAt & same revision) -> MUST invalidate and match uncached B
        let cachedB = cache.analyze(trips: [trip], config: configB, storeMutationRevision: 1)
        let uncachedB = EcoSpeedAnalyticsEngine.analyze(trips: [trip], config: configB)
        XCTAssertEqual(cachedB, uncachedB)
        XCTAssertEqual(cache.cacheMissCount, 2)

        // Revision change (even with same config & trip) -> MUST invalidate cache
        _ = cache.analyze(trips: [trip], config: configB, storeMutationRevision: 2)
        XCTAssertEqual(cache.cacheMissCount, 3)
    }

    // MARK: - Second-Pass Review Remediation Tests (07-12)

    func testReview07_AsyncMarkerFollowedImmediatelyByArchiveBindDoesNotLoseAssociation() throws {
        let dir = try makeTempDir("rev07_async_bind")
        defer { try? FileManager.default.removeItem(at: dir) }
        let fs = FaultInjectingTripFileSystem()
        var delayedOnce = false
        fs.writeDelayPredicate = { url in
            if url.lastPathComponent == TripManualMarkerStore.defaultFilename && !delayedOnce {
                delayedOnce = true
                return 0.08
            }
            return 0
        }
        let store = TripManualMarkerStore(directoryURL: dir, fileSystem: fs, debounceIntervalSec: 0.0)

        let addExp = expectation(description: "async live marker added")
        let bindExp = expectation(description: "async archive bind completed")
        var createdId: String?

        store.addLiveMarkerAsync(
            rideSessionId: "S-REV7",
            kind: .roadHazard,
            createdAt: 1_700_000_050,
            speedKmh: 31.5
        ) { res in
            if case .success(let marker) = res {
                createdId = marker.id
            }
            addExp.fulfill()
        }

        // Immediately archive-bind before the delayed async marker write finishes
        var boundCount: Int = -1
        store.bindRideSessionAsync("S-REV7", toTripId: "S-REV7") { res in
            if case .success(let count) = res {
                boundCount = count
            }
            bindExp.fulfill()
        }

        wait(for: [addExp, bindExp], timeout: 5.0)
        let markerId = try XCTUnwrap(createdId)
        XCTAssertEqual(boundCount, 1)
        XCTAssertEqual(store.marker(id: markerId)?.tripId, "S-REV7")
        XCTAssertEqual(store.markers(forTripId: "S-REV7").map(\.id), [markerId])

        // Reload from disk to confirm association persisted atomically
        let reloaded = TripManualMarkerStore(directoryURL: dir, fileSystem: DefaultTripFileSystem(), debounceIntervalSec: 0.0)
        XCTAssertEqual(reloaded.markers(forTripId: "S-REV7").map(\.id), [markerId])
    }

    func testReview08_ArchiveBindWriteFailureThenRestartRecoveryAutoBindsWithoutLosingMarker() throws {
        let dir = try makeTempDir("rev08_bind_recover")
        defer { try? FileManager.default.removeItem(at: dir) }
        let fs = FaultInjectingTripFileSystem()
        let store1 = TripManualMarkerStore(directoryURL: dir, fileSystem: fs, debounceIntervalSec: 0.0)

        // 1. Persist live marker + a revert-unassigned marker
        let liveMarker = try store1.addLiveMarkerResult(
            rideSessionId: "S-REV8",
            kind: .testStart,
            createdAt: 1_700_000_010
        ).get()
        let revertUnassigned = TripManualMarker(
            id: "M-REV8-UNASSIGNED",
            tripId: nil,
            rideSessionId: nil,
            kind: .roadHazard,
            createdAt: 1_700_000_020,
            isHistoricalManual: true,
            isUnassignedFromRevert: true
        )
        _ = try store1.importBundleThrowing(TripManualMarkerExportBundle(markers: [revertUnassigned]))

        // 2. Inject ENOSPC during archive bind -> MUST return .failure (not silently 0) & record pending retry
        let enospc = NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC), userInfo: [NSLocalizedDescriptionKey: "No space left on device"])
        fs.failWriteURLPredicate = { _ in enospc }
        let bindRes = store1.bindRideSessionResult("S-REV8", toTripId: "S-REV8")
        if case .failure(.persistenceFailed) = bindRes {
            // expected
        } else {
            XCTFail("Expected .persistenceFailed on bind write error, got \(bindRes)")
        }
        XCTAssertEqual(store1.pendingSessionBindingsSnapshot["S-REV8"], "S-REV8")
        XCTAssertNil(store1.marker(id: liveMarker.id)?.tripId)

        // 3. Clear fault and simulate restart with a fresh store instance -> recoverUnboundLiveMarkers auto-binds
        fs.failWriteURLPredicate = nil
        let store2 = TripManualMarkerStore(directoryURL: dir, fileSystem: fs, debounceIntervalSec: 0.0)
        let recoveredCount = try store2.recoverUnboundLiveMarkers(archivedTripIds: ["S-REV8"])
        XCTAssertEqual(recoveredCount, 1)
        XCTAssertEqual(store2.marker(id: liveMarker.id)?.tripId, "S-REV8")
        // Revert-unassigned marker MUST NEVER be mis-bound during startup recovery
        XCTAssertNil(store2.marker(id: revertUnassigned.id)?.tripId)
        XCTAssertEqual(store2.unassignedMarkers().map(\.id), [revertUnassigned.id])

        // Reload once more to verify disk persistence
        let store3 = TripManualMarkerStore(directoryURL: dir, fileSystem: DefaultTripFileSystem(), debounceIntervalSec: 0.0)
        XCTAssertEqual(store3.markers(forTripId: "S-REV8").map(\.id), [liveMarker.id])
        XCTAssertEqual(store3.unassignedMarkers().map(\.id), [revertUnassigned.id])
    }

    func testReview09_ValidJSONWithDuplicateMarkerIDsDoesNotCrashAndRefusesOverwrite() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let dup1 = TripManualMarker(id: "DUP-ID-1", tripId: "T1", kind: .general, createdAt: 1_700_000_010)
        let dup2 = TripManualMarker(id: "DUP-ID-1", tripId: "T2", kind: .scenic, createdAt: 1_700_000_020)

        // Case A: StorageEnvelope format with duplicate IDs
        do {
            let dir = try makeTempDir("rev09_dup_envelope")
            defer { try? FileManager.default.removeItem(at: dir) }
            let fileURL = dir.appendingPathComponent(TripManualMarkerStore.defaultFilename)
            let listJSON = String(data: try encoder.encode([dup1, dup2]), encoding: .utf8)!
            let envelopeData = Data("{\"schemaVersion\":1,\"markers\":\(listJSON)}".utf8)
            try envelopeData.write(to: fileURL)

            let store = TripManualMarkerStore(directoryURL: dir, debounceIntervalSec: 0.0)
            if case .corrupted = store.storageState {
                // expected
            } else {
                XCTFail("Expected .corrupted for duplicate IDs in StorageEnvelope, got \(store.storageState)")
            }
            if case .failure(.storageCorrupted) = store.addLiveMarkerResult(rideSessionId: "S1", createdAt: 1_700_000_030) {
            } else {
                XCTFail("Expected addLiveMarkerResult to refuse overwrite")
            }
            if case .failure(.storageCorrupted) = store.updateMarkerResult(id: "DUP-ID-1", kind: .roadHazard) {
            } else {
                XCTFail("Expected updateMarkerResult to refuse overwrite")
            }
            if case .failure(.storageCorrupted) = store.deleteMarkerResult(id: "DUP-ID-1") {
            } else {
                XCTFail("Expected deleteMarkerResult to refuse overwrite")
            }
            XCTAssertEqual(try Data(contentsOf: fileURL), envelopeData)
        }

        // Case B: Legacy plain array [TripManualMarker] format with duplicate IDs
        do {
            let dir = try makeTempDir("rev09_dup_array")
            defer { try? FileManager.default.removeItem(at: dir) }
            let fileURL = dir.appendingPathComponent(TripManualMarkerStore.defaultFilename)
            let arrayData = try encoder.encode([dup1, dup2])
            try arrayData.write(to: fileURL)

            let store = TripManualMarkerStore(directoryURL: dir, debounceIntervalSec: 0.0)
            if case .corrupted = store.storageState {
                // expected
            } else {
                XCTFail("Expected .corrupted for duplicate IDs in legacy array, got \(store.storageState)")
            }
            if case .failure(.storageCorrupted) = store.addHistoricalMarkerResult(tripId: "T1", createdAt: 1_700_000_030) {
            } else {
                XCTFail("Expected addHistoricalMarkerResult to refuse overwrite")
            }
            XCTAssertEqual(try Data(contentsOf: fileURL), arrayData)
        }
    }

    func testReview10_ZeroByteMarkerFileIsTreatedAsCorruptedAndRefusesOverwrite() throws {
        let dir = try makeTempDir("rev10_zero_byte")
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileURL = dir.appendingPathComponent(TripManualMarkerStore.defaultFilename)
        try Data().write(to: fileURL)

        let store = TripManualMarkerStore(directoryURL: dir, debounceIntervalSec: 0.0)
        if case .corrupted = store.storageState {
            // expected
        } else {
            XCTFail("Expected 0-byte marker file to be .corrupted, got \(store.storageState)")
        }

        if case .failure(.storageCorrupted) = store.addLiveMarkerResult(rideSessionId: "S1", createdAt: 1_700_000_010) {
            // expected
        } else {
            XCTFail("Expected addLiveMarkerResult to refuse overwrite on 0-byte file")
        }

        let diskData = try Data(contentsOf: fileURL)
        XCTAssertTrue(diskData.isEmpty, "0-byte file must remain untouched")
    }

    func testReview11_UnassignedMarkerFromRevertPersistsAcrossRestartAndCanBeReassigned() throws {
        let dir = try makeTempDir("rev11_unassigned_persist")
        defer { try? FileManager.default.removeItem(at: dir) }
        let defaults = UserDefaults(suiteName: "nd_rev11_\(UUID().uuidString)")!
        let recorder = TripRecorderStore(storageDirectory: dir)
        let draftCoord = TripDraftCoordinator(sessionHub: CustomRideSessionHub(), recorderStore: recorder)
        let sidecarStore = RideTripSidecarStore(userDefaults: defaults)
        let markerStore = TripManualMarkerStore(directoryURL: dir, debounceIntervalSec: 0.0)
        let editCoord = TripEditTransactionCoordinator(
            recorderStore: recorder,
            draftCoordinator: draftCoord,
            sidecarStore: sidecarStore,
            activeSessionIdProvider: { nil },
            manualMarkerHooks: markerStore.makeTripEditBindingHooks()
        )

        let tripA = makeSteadyTrip(
            id: "REV11-A", startTs: 1_700_000_000,
            segments: [(count: 25, stepSec: 1.0, speedKmh: 36.0, powerW: 1000.0, altStart: 10.0, altStepPerPt: 0.0)]
        )
        let tripB = makeSteadyTrip(
            id: "REV11-B", startTs: 1_700_000_300,
            segments: [(count: 25, stepSec: 1.0, speedKmh: 36.0, powerW: 1000.0, altStart: 10.0, altStepPerPt: 0.0)]
        )
        _ = try recorder.save(tripA)
        _ = try recorder.save(tripB)

        guard case .success(let mergeRes) = editCoord.executeMerge(trips: [tripA, tripB]) else {
            return XCTFail("Merge failed")
        }
        let mGap = try markerStore.addHistoricalMarkerResult(
            tripId: mergeRes.mergedTrip.id,
            kind: .roadHazard,
            createdAt: 1_700_000_150,
            note: "段间空隙标记"
        ).get()

        guard case .success(let undoOutcome) = editCoord.undoEditWithOutcome(editId: mergeRes.editId) else {
            return XCTFail("Undo merge failed")
        }
        XCTAssertEqual(undoOutcome.unassignedMarkerIds, [mGap.id])
        XCTAssertEqual(editCoord.lastUndoUnassignedMarkerIds, [mGap.id])
        let restoredA = try XCTUnwrap(undoOutcome.restoredTrips.first(where: { $0.editLineage?.restoredFromTripId == "REV11-A" }))

        // Simulate app restart: new TripManualMarkerStore instance MUST still find unassigned marker
        let restartedStore = TripManualMarkerStore(directoryURL: dir, debounceIntervalSec: 0.0)
        let unassigned = restartedStore.unassignedMarkers()
        XCTAssertEqual(unassigned.map(\.id), [mGap.id])
        XCTAssertNil(unassigned.first?.rideSessionId)
        XCTAssertEqual(unassigned.first?.isUnassignedFromRevert, true)

        // Reassign to restoredA and verify persistence
        let reassigned = try restartedStore.reassignMarkerResult(id: mGap.id, toTripId: restoredA.id).get()
        XCTAssertEqual(reassigned.tripId, restoredA.id)
        XCTAssertNil(reassigned.isUnassignedFromRevert)
        XCTAssertTrue(restartedStore.unassignedMarkers().isEmpty)

        let verifiedStore = TripManualMarkerStore(directoryURL: dir, debounceIntervalSec: 0.0)
        XCTAssertTrue(verifiedStore.unassignedMarkers().isEmpty)
        XCTAssertEqual(verifiedStore.markers(forTripId: restoredA.id).map(\.id), [mGap.id])
    }

    func testReview12_RevertCompletedBackupDirDeleteFailureDoesNotResurrectUserDeletedTripOnRestart() throws {
        let dir = try makeTempDir("rev12_revert_completed")
        defer { try? FileManager.default.removeItem(at: dir) }
        let defaults = UserDefaults(suiteName: "nd_rev12_\(UUID().uuidString)")!
        let fs = FaultInjectingTripFileSystem()
        let recorder = TripRecorderStore(storageDirectory: dir, fileSystem: fs)
        let draftCoord = TripDraftCoordinator(sessionHub: CustomRideSessionHub(), recorderStore: recorder)
        let sidecarStore = RideTripSidecarStore(userDefaults: defaults)
        let editCoord = TripEditTransactionCoordinator(
            recorderStore: recorder,
            draftCoordinator: draftCoord,
            sidecarStore: sidecarStore,
            activeSessionIdProvider: { nil }
        )

        let tripA = makeSteadyTrip(
            id: "REV12-A", startTs: 1_700_000_000,
            segments: [(count: 25, stepSec: 1.0, speedKmh: 36.0, powerW: 1000.0, altStart: 10.0, altStepPerPt: 0.0)]
        )
        let tripB = makeSteadyTrip(
            id: "REV12-B", startTs: 1_700_000_300,
            segments: [(count: 25, stepSec: 1.0, speedKmh: 36.0, powerW: 1000.0, altStart: 10.0, altStepPerPt: 0.0)]
        )
        _ = try recorder.save(tripA)
        _ = try recorder.save(tripB)

        guard case .success(let mergeRes) = editCoord.executeMerge(trips: [tripA, tripB]) else {
            return XCTFail("Merge failed")
        }

        // Intercept removal of EditBackups/<editId> directory ONLY
        let ioErr = NSError(domain: NSPOSIXErrorDomain, code: Int(EIO), userInfo: [NSLocalizedDescriptionKey: "Simulated backup dir remove failure"])
        fs.failRemoveURLPredicate = { url in
            if url.path.contains("EditBackups") && url.lastPathComponent == mergeRes.editId {
                return ioErr
            }
            return nil
        }

        guard case .success(let restored) = editCoord.undoEdit(editId: mergeRes.editId) else {
            return XCTFail("Undo merge should still succeed even if backup dir cleanup fails")
        }
        XCTAssertEqual(restored.count, 2)
        XCTAssertTrue(editCoord.listUndoableEdits().isEmpty, ".revertCompleted must not appear in undoable edits")

        // Verify manifest.json on disk is already persisted as .revertCompleted
        let manifestURL = editCoord.backupsRootURL
            .appendingPathComponent(mergeRes.editId, isDirectory: true)
            .appendingPathComponent("manifest.json")
        let manifestData = try Data(contentsOf: manifestURL)
        let manifest = try JSONDecoder().decode(TripEditTransactionRecord.self, from: manifestData)
        XCTAssertEqual(manifest.state, .revertCompleted)

        // User actively deletes restored trip A'
        let restoredA = try XCTUnwrap(restored.first(where: { $0.editLineage?.restoredFromTripId == "REV12-A" }))
        let restoredB = try XCTUnwrap(restored.first(where: { $0.editLineage?.restoredFromTripId == "REV12-B" }))
        guard case .success = draftCoord.deleteFormalTripSync(sessionId: restoredA.id) else {
            return XCTFail("User deletion of restored A' failed")
        }
        XCTAssertEqual(recorder.loadAll().map(\.id), [restoredB.id])

        // Clear backup dir remove failure and simulate restart recovery
        fs.failRemoveURLPredicate = nil
        let recovery = editCoord.recoverInterruptedTransactions()
        XCTAssertEqual(recovery.completedRevertingCount, 1)
        XCTAssertTrue(recovery.errors.isEmpty)

        // Backup directory is cleaned up AND user-deleted A' MUST NOT be resurrected!
        let remainingBackups = (try? FileManager.default.contentsOfDirectory(at: editCoord.backupsRootURL, includingPropertiesForKeys: nil)) ?? []
        XCTAssertTrue(remainingBackups.isEmpty)
        XCTAssertEqual(recorder.loadAll().map(\.id), [restoredB.id])
    }

    // MARK: - Third Review Tests (13–14): Freeze vs Formal Archive Binding & Discarded Draft Detach

    func testReview13_FreezeSucceedsFormalArchiveFailsThenRetrySucceedsBindsMarkersCleanly() throws {
        let dir = try makeTempDir("rev13_freeze_retry")
        defer { try? FileManager.default.removeItem(at: dir) }

        let fs = FaultInjectingTripFileSystem()
        let recorder = TripRecorderStore(storageDirectory: dir, fileSystem: fs)
        let hub = CustomRideSessionHub()
        let markerStore = TripManualMarkerStore(directoryURL: dir, debounceIntervalSec: 0)
        let draftCoord = TripDraftCoordinator(
            sessionHub: hub,
            recorderStore: recorder,
            manualMarkerStore: markerStore
        )

        let sid = "REV13-SESS-1"
        let trip = makeSteadyTrip(
            id: sid, startTs: 1_700_000_000,
            segments: [(count: 25, stepSec: 1.0, speedKmh: 36.0, powerW: 1000.0, altStart: 10.0, altStepPerPt: 0.0)]
        )
        let packet = FrozenTripArchivePacket(
            sessionId: sid,
            summary: trip.summary,
            tailTrackPoints: trip.trackPoints.enumerated().map { SequencedTripTrackPoint(seq: $0.offset + 1, point: $0.element) },
            lastFlushedSequence: 0,
            totalTrackPointCount: trip.trackPoints.count,
            reason: "manual",
            frozenAt: 1_700_000_030
        )

        // Add two live markers during active ride session
        let m1 = try markerStore.addLiveMarkerResult(
            rideSessionId: sid, kind: .general, createdAt: 1_700_000_005, speedKmh: 36.0
        ).get()
        let m2 = try markerStore.addLiveMarkerResult(
            rideSessionId: sid, kind: .scenic, createdAt: 1_700_000_015, speedKmh: 36.0
        ).get()
        XCTAssertNil(markerStore.marker(id: m1.id)?.tripId)
        XCTAssertNil(markerStore.marker(id: m2.id)?.tripId)

        // Simulate ENOSPC on formal trip save (while PendingRetries still persists)
        let enospc = NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC), userInfo: [NSLocalizedDescriptionKey: "No space left"])
        fs.failWriteURLPredicate = { url in
            if url.pathExtension == "json" && !url.path.contains("PendingRetries") && !url.path.contains("Deleted") && !url.path.contains("Drafts") && url.lastPathComponent != "manual_markers.json" {
                return enospc
            }
            return nil
        }

        let firstArchive = draftCoord.archiveFrozenPacketSync(packet)
        if case .success = firstArchive {
            return XCTFail("Expected formal archive to fail under simulated ENOSPC")
        }

        // Formal archive failed: markers MUST NOT be prematurely bound to a non-existent trip ID
        XCTAssertNil(markerStore.marker(id: m1.id)?.tripId)
        XCTAssertNil(markerStore.marker(id: m2.id)?.tripId)
        XCTAssertEqual(markerStore.marker(id: m1.id)?.rideSessionId, sid)
        XCTAssertEqual(markerStore.marker(id: m2.id)?.rideSessionId, sid)

        // Clear disk-full fault and retry formal archive
        fs.failWriteURLPredicate = nil
        guard case .success(let savedTrip) = draftCoord.retryFailedTripSync(sessionId: sid) else {
            return XCTFail("Expected retryFailedTripSync to succeed after fault cleared")
        }
        XCTAssertEqual(savedTrip.id, sid)

        // Both markers must now be cleanly bound to the formal trip ID, with no duplicates and no omissions
        let boundMarkers = markerStore.markers(forTripId: sid)
        XCTAssertEqual(Set(boundMarkers.map(\.id)), Set([m1.id, m2.id]))
        XCTAssertEqual(boundMarkers.count, 2)
        XCTAssertTrue(markerStore.unassignedMarkers().isEmpty)
    }

    func testReview14_FreezeSucceedsFormalArchiveFailsThenDiscardDraftAndRestartKeepsManageableUnassignedMarkers() throws {
        let dir = try makeTempDir("rev14_freeze_discard")
        defer { try? FileManager.default.removeItem(at: dir) }

        let fs = FaultInjectingTripFileSystem()
        let recorder = TripRecorderStore(storageDirectory: dir, fileSystem: fs)
        let hub = CustomRideSessionHub()
        let markerStore = TripManualMarkerStore(directoryURL: dir, debounceIntervalSec: 0)
        let draftCoord = TripDraftCoordinator(
            sessionHub: hub,
            recorderStore: recorder,
            manualMarkerStore: markerStore
        )

        let sid = "REV14-SESS-1"
        let trip = makeSteadyTrip(
            id: sid, startTs: 1_700_000_000,
            segments: [(count: 25, stepSec: 1.0, speedKmh: 36.0, powerW: 1000.0, altStart: 10.0, altStepPerPt: 0.0)]
        )
        let packet = FrozenTripArchivePacket(
            sessionId: sid,
            summary: trip.summary,
            tailTrackPoints: trip.trackPoints.enumerated().map { SequencedTripTrackPoint(seq: $0.offset + 1, point: $0.element) },
            lastFlushedSequence: 0,
            totalTrackPointCount: trip.trackPoints.count,
            reason: "manual",
            frozenAt: 1_700_000_030
        )

        let m1 = try markerStore.addLiveMarkerResult(
            rideSessionId: sid, kind: .roadHazard, createdAt: 1_700_000_010, speedKmh: 35.0
        ).get()

        // Simulate ENOSPC on formal trip save
        let enospc = NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC), userInfo: [NSLocalizedDescriptionKey: "No space left"])
        fs.failWriteURLPredicate = { url in
            if url.pathExtension == "json" && !url.path.contains("PendingRetries") && !url.path.contains("Deleted") && !url.path.contains("Drafts") && url.lastPathComponent != "manual_markers.json" {
                return enospc
            }
            return nil
        }

        let archiveRes = draftCoord.archiveFrozenPacketSync(packet)
        if case .success = archiveRes {
            return XCTFail("Expected formal archive to fail")
        }

        // Clear fault so discard transaction can proceed cleanly, then user explicitly discards whole trip/draft
        fs.failWriteURLPredicate = nil
        guard case .success = draftCoord.discardDraftSync(sessionId: sid, forceDiscardWholeTrip: true) else {
            return XCTFail("Expected discardDraftSync(forceDiscardWholeTrip: true) to succeed")
        }

        // Simulate app restart with fresh TripManualMarkerStore instance
        let restartedStore = TripManualMarkerStore(directoryURL: dir, debounceIntervalSec: 0)
        XCTAssertTrue(restartedStore.markers(forTripId: sid).isEmpty, "No marker may remain bound to discarded trip ID")
        let unassigned = restartedStore.unassignedMarkers()
        XCTAssertEqual(unassigned.map(\.id), [m1.id], "Discarded draft marker must be preserved in unassignedMarkers after restart")
        XCTAssertNil(unassigned.first?.tripId)
        XCTAssertNil(unassigned.first?.rideSessionId)

        // Verify user can manage (reassign or delete) the preserved marker after restart
        let targetTripId = "EXISTING-TRIP-1"
        let reassigned = try restartedStore.reassignMarkerResult(id: m1.id, toTripId: targetTripId).get()
        XCTAssertEqual(reassigned.tripId, targetTripId)
        XCTAssertTrue(restartedStore.unassignedMarkers().isEmpty)
    }

    func testReview15_DiscardMarkerDetachWriteFailureRecoversAfterRestart() throws {
        let dir = try makeTempDir("rev15_discard_marker_detach_fail")
        defer { try? FileManager.default.removeItem(at: dir) }

        let fs = FaultInjectingTripFileSystem()
        let recorder = TripRecorderStore(storageDirectory: dir, fileSystem: fs)
        let hub = CustomRideSessionHub()
        let markerStore = TripManualMarkerStore(directoryURL: dir, fileSystem: fs, debounceIntervalSec: 0)
        let draftCoord = TripDraftCoordinator(
            sessionHub: hub,
            recorderStore: recorder,
            manualMarkerStore: markerStore
        )

        let sid = "REV15-SESS-1"
        let trip = makeSteadyTrip(
            id: sid, startTs: 1_700_000_000,
            segments: [(count: 25, stepSec: 1.0, speedKmh: 36.0, powerW: 1000.0, altStart: 10.0, altStepPerPt: 0.0)]
        )
        let packet = FrozenTripArchivePacket(
            sessionId: sid,
            summary: trip.summary,
            tailTrackPoints: trip.trackPoints.enumerated().map { SequencedTripTrackPoint(seq: $0.offset + 1, point: $0.element) },
            lastFlushedSequence: 0,
            totalTrackPointCount: trip.trackPoints.count,
            reason: "manual",
            frozenAt: 1_700_000_030
        )

        // Add two live markers during active ride session (persisted cleanly to manual_markers.json)
        let m1 = try markerStore.addLiveMarkerResult(
            rideSessionId: sid, kind: .roadHazard, createdAt: 1_700_000_008, speedKmh: 35.0
        ).get()
        let m2 = try markerStore.addLiveMarkerResult(
            rideSessionId: sid, kind: .scenic, createdAt: 1_700_000_018, speedKmh: 36.0
        ).get()

        // Step 1: Simulate ENOSPC on formal trip save so PendingRetry is created
        let enospc = NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC), userInfo: [NSLocalizedDescriptionKey: "No space left"])
        fs.failWriteURLPredicate = { url in
            if url.pathExtension == "json" && !url.path.contains("PendingRetries") && !url.path.contains("Deleted") && !url.path.contains("Drafts") && url.lastPathComponent != "manual_markers.json" {
                return enospc
            }
            return nil
        }
        let archiveRes = draftCoord.archiveFrozenPacketSync(packet)
        if case .success = archiveRes {
            return XCTFail("Expected formal archive to fail under simulated ENOSPC")
        }

        // Step 2: Inject write failure ONLY on manual_markers.json during explicit whole-trip discard
        fs.failWriteURLPredicate = { url in
            if url.lastPathComponent == "manual_markers.json" {
                return enospc
            }
            return nil
        }

        let discardRes = draftCoord.discardDraftSync(sessionId: sid, forceDiscardWholeTrip: true)
        if case .success = discardRes {
            return XCTFail("Expected discardDraftSync to report failure when manual_markers.json write fails")
        }
        XCTAssertNotNil(draftCoord.currentState().lastErrorMessage)

        // Verify durable deletion tombstone evidence is preserved on disk for restart compensation
        let tombstoneURL = dir
            .appendingPathComponent("Deleted", isDirectory: true)
            .appendingPathComponent("\(sid).deleted")
        XCTAssertTrue(FileManager.default.fileExists(atPath: tombstoneURL.path), "Deletion tombstone must be preserved when marker detach fails")
        XCTAssertTrue(recorder.loadAll().isEmpty, "Discarded trip must not exist as a formal trip")

        // Step 3: Clear write fault and simulate app restart + startup recovery
        fs.failWriteURLPredicate = nil
        let restartedRecorder = TripRecorderStore(storageDirectory: dir, fileSystem: fs)
        let restartedHub = CustomRideSessionHub()
        let restartedMarkerStore = TripManualMarkerStore(directoryURL: dir, fileSystem: fs, debounceIntervalSec: 0)
        let restartedDraftCoord = TripDraftCoordinator(
            sessionHub: restartedHub,
            recorderStore: restartedRecorder,
            manualMarkerStore: restartedMarkerStore
        )

        let recoveryReport = restartedDraftCoord.performStartupRecoverySync()
        XCTAssertTrue(recoveryReport.errors.isEmpty, "Expected clean startup recovery after fault cleared: \(recoveryReport.errors)")
        XCTAssertTrue(recoveryReport.cleanedRedundantSessionIds.contains(sid))
        XCTAssertFalse(FileManager.default.fileExists(atPath: tombstoneURL.path), "Tombstone should be cleaned up once marker detach succeeds")

        // Discarded trip MUST NOT be resurrected
        XCTAssertTrue(restartedRecorder.loadAll().isEmpty)
        XCTAssertTrue(restartedDraftCoord.currentState().pendingFailedTrips.isEmpty)
        XCTAssertTrue(restartedDraftCoord.currentState().recoverableDrafts.isEmpty)

        // Both markers must now be in unassignedMarkers, with no duplicates and no stale session/trip binding
        XCTAssertTrue(restartedMarkerStore.markers(forTripId: sid).isEmpty)
        XCTAssertTrue(restartedMarkerStore.markers(forRideSessionId: sid).isEmpty)
        let unassigned = restartedMarkerStore.unassignedMarkers()
        XCTAssertEqual(unassigned.count, 2)
        XCTAssertEqual(Set(unassigned.map(\.id)), Set([m1.id, m2.id]))
        XCTAssertEqual(restartedMarkerStore.allMarkers().count, 2, "Must not duplicate markers after restart recovery")
        for m in unassigned {
            XCTAssertNil(m.tripId)
            XCTAssertNil(m.rideSessionId)
            XCTAssertEqual(m.isUnassignedFromRevert, true)
        }
    }
}
