// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

import Foundation
import XCTest
@testable import NinebotDashCore

final class RideBehaviorAnalyticsTests: XCTestCase {

    // MARK: - Golden Vectors Loader

    private struct BehaviorGoldenVectors: Decodable {
        struct Constants: Decodable {
            let maxContinuousGapSec: Double
            let movingSpeedThresholdKmh: Double
            let enterStopSpeedKmh: Double
            let exitStopSpeedKmh: Double
            let minStopDurationSec: Double
            let exitStopMinDurationSec: Double
            let exitStopMinDisplacementMeters: Double
            let defaultElectricityPricePerKwh: Double
            let defaultChargingEfficiency: Double
        }
        struct PointInput: Decodable {
            let t: Double
            let lat: Double
            let lon: Double
            let speedKmh: Double
            let gearRaw: Int?
        }
        struct Expected: Decodable {
            let validIntervalCount: Int
            let gapCount: Int
            let effectiveMovingDurationSec: Double
            let effectiveStoppedDurationSec: Double
            let unknownDurationSec: Double
            let dataCoverageRatio: Double
            let movingRatio: Double?
            let confidence: String
            let stopCount: Int
            let totalConfirmedStopDurationSec: Double
            let longestStopDurationSec: Double?
            let longestContinuousRideDurationSec: Double?
            let longestContinuousRideDistanceKm: Double?
            let stationaryZoneDurationSec: Double?
            let speedP50Kmh: Double?
            let speedP85Kmh: Double?
            let speedP95Kmh: Double?
            let gearCoverageRatio: Double
            let gearDurations: [String: Double]
        }
        struct Scenario: Decodable {
            let name: String
            let summaryDurationSec: Double
            let summaryDistanceKm: Double
            let summaryMovingDurationSec: Double?
            let points: [PointInput]
            let expected: Expected
        }
        let constants: Constants
        let scenarios: [Scenario]
    }

    private func loadGoldenVectors() throws -> BehaviorGoldenVectors {
        var dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        for _ in 0..<8 {
            let candidate = dir.appendingPathComponent("Custom/test_vectors/v3_behavior_and_stops_vectors.json")
            if FileManager.default.fileExists(atPath: candidate.path) {
                let data = try Data(contentsOf: candidate)
                return try JSONDecoder().decode(BehaviorGoldenVectors.self, from: data)
            }
            let parent = dir.deletingLastPathComponent()
            if parent.path == dir.path { break }
            dir = parent
        }
        throw NSError(domain: "RideBehaviorAnalyticsTests", code: 1, userInfo: [NSLocalizedDescriptionKey: "Missing golden vectors"])
    }

    private func makeTrip(
        durationSec: Double,
        distanceKm: Double,
        movingDurationSec: Double? = nil,
        points: [TripTrackPoint]
    ) -> RecordedTrip {
        let start = points.first?.timestamp ?? 1000.0
        let end = max(start + durationSec, points.last?.timestamp ?? (start + durationSec))
        let summary = CustomTripArchiveSummary(
            id: "test-trip-1a",
            startedAt: start,
            endedAt: end,
            distanceKm: distanceKm,
            durationSec: durationSec,
            maxSpeedKmh: points.map(\.speedKmh).max() ?? 0.0,
            avgSpeedKmh: durationSec > 0 ? (distanceKm / durationSec) * 3600.0 : 0.0,
            peakPowerWatts: 0,
            peakRegenWatts: 0,
            consumedWh: 0,
            regenWh: 0,
            avgWhPerKm: nil,
            maxCellDeltaMv: nil,
            maxCellTempC: nil,
            maxMosTempC: nil,
            archiveReason: "manual",
            movingDurationSec: movingDurationSec
        )
        return RecordedTrip(summary: summary, trackPoints: points)
    }

    // MARK: - 1. Golden Vectors Parity

    func testGoldenVectorsConstantsAndScenarios() throws {
        let vectors = try loadGoldenVectors()
        let t = RideAnalyticsThresholds.default

        XCTAssertEqual(t.maxContinuousGapSec, vectors.constants.maxContinuousGapSec, accuracy: 1e-9)
        XCTAssertEqual(t.movingSpeedThresholdKmh, vectors.constants.movingSpeedThresholdKmh, accuracy: 1e-9)
        XCTAssertEqual(t.enterStopSpeedKmh, vectors.constants.enterStopSpeedKmh, accuracy: 1e-9)
        XCTAssertEqual(t.exitStopSpeedKmh, vectors.constants.exitStopSpeedKmh, accuracy: 1e-9)
        XCTAssertEqual(t.minStopDurationSec, vectors.constants.minStopDurationSec, accuracy: 1e-9)
        XCTAssertEqual(t.exitStopMinDurationSec, vectors.constants.exitStopMinDurationSec, accuracy: 1e-9)
        XCTAssertEqual(t.exitStopMinDisplacementMeters, vectors.constants.exitStopMinDisplacementMeters, accuracy: 1e-9)
        XCTAssertEqual(t.defaultElectricityPricePerKwh, vectors.constants.defaultElectricityPricePerKwh, accuracy: 1e-9)
        XCTAssertEqual(t.defaultChargingEfficiency, vectors.constants.defaultChargingEfficiency, accuracy: 1e-9)

        for scenario in vectors.scenarios {
            let trackPoints = scenario.points.map {
                TripTrackPoint(
                    timestamp: $0.t,
                    latitude: $0.lat,
                    longitude: $0.lon,
                    altitudeMeters: 0,
                    speedKmh: $0.speedKmh,
                    gearRaw: $0.gearRaw
                )
            }
            let trip = makeTrip(
                durationSec: scenario.summaryDurationSec,
                distanceKm: scenario.summaryDistanceKm,
                movingDurationSec: scenario.summaryMovingDurationSec,
                points: trackPoints
            )
            let result = RideBehaviorAnalyzer.analyze(trip: trip, thresholds: t)
            let exp = scenario.expected

            XCTAssertEqual(result.validIntervalCount, exp.validIntervalCount, "\(scenario.name) validIntervalCount")
            XCTAssertEqual(result.gapCount, exp.gapCount, "\(scenario.name) gapCount")
            XCTAssertEqual(result.effectiveMovingDurationSec, exp.effectiveMovingDurationSec, accuracy: 1e-4, "\(scenario.name) moving")
            XCTAssertEqual(result.effectiveStoppedDurationSec, exp.effectiveStoppedDurationSec, accuracy: 1e-4, "\(scenario.name) stopped")
            XCTAssertEqual(result.unknownDurationSec, exp.unknownDurationSec, accuracy: 1e-4, "\(scenario.name) unknown")
            XCTAssertEqual(result.dataCoverageRatio, exp.dataCoverageRatio, accuracy: 1e-4, "\(scenario.name) coverage")
            if let expMovingRatio = exp.movingRatio {
                XCTAssertEqual(result.movingRatio ?? -1, expMovingRatio, accuracy: 1e-4, "\(scenario.name) movingRatio")
            } else {
                XCTAssertNil(result.movingRatio, "\(scenario.name) movingRatio nil")
            }
            XCTAssertEqual(result.confidence.rawValue, exp.confidence, "\(scenario.name) confidence")
            XCTAssertEqual(result.stopCount, exp.stopCount, "\(scenario.name) stopCount")
            XCTAssertEqual(result.totalConfirmedStopDurationSec, exp.totalConfirmedStopDurationSec, accuracy: 1e-4, "\(scenario.name) stopDur")
            if let expLongest = exp.longestStopDurationSec {
                XCTAssertEqual(result.longestStopDurationSec ?? -1, expLongest, accuracy: 1e-4, "\(scenario.name) longestStop")
            } else {
                XCTAssertNil(result.longestStopDurationSec, "\(scenario.name) longestStop nil")
            }
            if let expRideDur = exp.longestContinuousRideDurationSec {
                XCTAssertEqual(result.longestContinuousRideDurationSec, expRideDur, accuracy: 1e-4, "\(scenario.name) longestRideDur")
            }
            if let expRideDist = exp.longestContinuousRideDistanceKm {
                XCTAssertEqual(result.longestContinuousRideDistanceKm, expRideDist, accuracy: 1e-6, "\(scenario.name) longestRideDist")
            }
            if let expStationary = exp.stationaryZoneDurationSec {
                let actualStationary = result.speedZones.first(where: { $0.zone == .stationary })?.durationSec ?? -1
                XCTAssertEqual(actualStationary, expStationary, accuracy: 1e-4, "\(scenario.name) stationaryZoneDur")
            }
            if let expP50 = exp.speedP50Kmh {
                XCTAssertEqual(result.speedP50Kmh ?? -1, expP50, accuracy: 1e-4, "\(scenario.name) P50")
            } else {
                XCTAssertNil(result.speedP50Kmh)
            }
            if let expP85 = exp.speedP85Kmh {
                XCTAssertEqual(result.speedP85Kmh ?? -1, expP85, accuracy: 1e-4, "\(scenario.name) P85")
            } else {
                XCTAssertNil(result.speedP85Kmh)
            }
            if let expP95 = exp.speedP95Kmh {
                XCTAssertEqual(result.speedP95Kmh ?? -1, expP95, accuracy: 1e-4, "\(scenario.name) P95")
            } else {
                XCTAssertNil(result.speedP95Kmh)
            }
            XCTAssertEqual(result.gearCoverageRatio, exp.gearCoverageRatio, accuracy: 1e-4, "\(scenario.name) gearCoverage")
            XCTAssertEqual(result.gearDistribution.count, exp.gearDurations.count, "\(scenario.name) gear count")
            for bucket in result.gearDistribution {
                let expDur = try XCTUnwrap(exp.gearDurations[String(bucket.gearRaw)], "\(scenario.name) unexpected gear \(bucket.gearRaw)")
                XCTAssertEqual(bucket.durationSec, expDur, accuracy: 1e-4, "\(scenario.name) gear \(bucket.gearRaw) duration")
            }
        }
    }

    // MARK: - 2. Time-Weighted Speed Percentiles (Sampling Density Invariance)

    func testTimeWeightedPercentilesResistSamplingDensityBias() {
        // 10s at 20 km/h sampled at 1 Hz (10 intervals of 1s), followed by 10s at 40 km/h sampled at 0.2 Hz (2 intervals of 5s).
        // Unweighted median would be biased toward 20 km/h; time-weighted P50 must reflect 50/50 split cleanly.
        var pts: [TripTrackPoint] = []
        for i in 0...10 {
            pts.append(TripTrackPoint(timestamp: 1000.0 + Double(i), latitude: 31.23, longitude: 121.47, speedKmh: 20.0))
        }
        // Jump to 40 km/h immediately at t=1010.0? Use clean step: 1011..1021 at 40 km/h with 5s intervals
        pts.append(TripTrackPoint(timestamp: 1015.0, latitude: 31.23, longitude: 121.47, speedKmh: 40.0))
        pts.append(TripTrackPoint(timestamp: 1020.0, latitude: 31.23, longitude: 121.47, speedKmh: 40.0))
        pts.append(TripTrackPoint(timestamp: 1025.0, latitude: 31.23, longitude: 121.47, speedKmh: 40.0))

        let trip = makeTrip(durationSec: 25.0, distanceKm: 0.22, points: pts)
        let res = RideBehaviorAnalyzer.analyze(trip: trip)
        // Intervals: 10s @ 20 km/h, 5s @ 30 km/h (transition), 10s @ 40 km/h -> total 25s
        // Cum weights: 10s (40%) @ 20, 15s (60%) @ 30, 25s (100%) @ 40 -> P50 = 30, P85 = 40, P95 = 40
        XCTAssertEqual(res.speedP50Kmh ?? -1, 30.0, accuracy: 1e-4)
        XCTAssertEqual(res.speedP85Kmh ?? -1, 40.0, accuracy: 1e-4)
        XCTAssertEqual(res.speedP95Kmh ?? -1, 40.0, accuracy: 1e-4)
    }

    // MARK: - 3. Ambiguous Gray Zone & Uncovered Summary Boundary

    func testGrayZoneAndUncoveredBoundaryAreUnknownNotForcedIntoMovingOrStopped() {
        // Summary says 100s, track only covers 10s, of which 4s are in [1.5, 2.0) gray zone.
        let pts = [
            TripTrackPoint(timestamp: 1000.0, latitude: 31.23, longitude: 121.47, speedKmh: 1.7),
            TripTrackPoint(timestamp: 1002.0, latitude: 31.23, longitude: 121.47, speedKmh: 1.7),
            TripTrackPoint(timestamp: 1004.0, latitude: 31.23, longitude: 121.47, speedKmh: 1.7),
            TripTrackPoint(timestamp: 1006.0, latitude: 31.23, longitude: 121.47, speedKmh: 20.0),
            TripTrackPoint(timestamp: 1008.0, latitude: 31.23, longitude: 121.47, speedKmh: 20.0),
            TripTrackPoint(timestamp: 1010.0, latitude: 31.23, longitude: 121.47, speedKmh: 20.0)
        ]
        let trip = makeTrip(durationSec: 100.0, distanceKm: 0.5, movingDurationSec: 80.0, points: pts)
        let res = RideBehaviorAnalyzer.analyze(trip: trip)

        // Authoritative summary fields are preserved distinctly
        XCTAssertEqual(res.authoritativeSummaryDurationSec, 100.0, accuracy: 1e-6)
        XCTAssertEqual(res.authoritativeSummaryMovingDurationSec ?? -1, 80.0, accuracy: 1e-6)

        // Track-derived: 4s gray zone + 90s uncovered boundary = 94s unknown; 6s moving; 0s stopped
        XCTAssertEqual(res.effectiveMovingDurationSec, 6.0, accuracy: 1e-4)
        XCTAssertEqual(res.effectiveStoppedDurationSec, 0.0, accuracy: 1e-4)
        XCTAssertEqual(res.unknownDurationSec, 94.0, accuracy: 1e-4)
        XCTAssertEqual(res.dataCoverageRatio, 0.06, accuracy: 1e-4)
        XCTAssertEqual(res.confidence, .insufficient)
        XCTAssertEqual(res.effectiveMovingDurationSec + res.effectiveStoppedDurationSec + res.unknownDurationSec, 100.0, accuracy: 1e-4)
    }

    // MARK: - 4. Speed Zones 8 Buckets & Distance/Time Ratios

    func testSpeedZoneDistributionCoversAllEightBuckets() {
        let speeds: [Double] = [0.0, 5.0, 15.0, 25.0, 35.0, 45.0, 55.0, 65.0]
        var pts: [TripTrackPoint] = []
        var t = 1000.0
        for s in speeds {
            pts.append(TripTrackPoint(timestamp: t, latitude: 31.23, longitude: 121.47, speedKmh: s))
            pts.append(TripTrackPoint(timestamp: t + 2.0, latitude: 31.23, longitude: 121.47, speedKmh: s))
            t += 12.0 // gap of 10s between buckets so no cross-bucket transition interval
        }
        let trip = makeTrip(durationSec: 16.0, distanceKm: 0.2, points: pts)
        let res = RideBehaviorAnalyzer.analyze(trip: trip)

        XCTAssertEqual(res.speedZones.count, 8)
        for zone in res.speedZones {
            XCTAssertEqual(zone.durationSec, 2.0, accuracy: 1e-4, "zone \(zone.zone.rawValue) duration")
            XCTAssertEqual(zone.timeRatio, 0.125, accuracy: 1e-4, "zone \(zone.zone.rawValue) timeRatio")
        }
        let totalDistRatio = res.speedZones.reduce(0.0) { $0 + $1.distanceRatio }
        XCTAssertEqual(totalDistRatio, 1.0, accuracy: 1e-4)
    }

    // MARK: - 5. Empty Track & Invalid Timestamps Resilience

    func testEmptyTrackReturnsInsufficientConfidenceWithoutCrashing() {
        let trip = makeTrip(durationSec: 120.0, distanceKm: 1.5, movingDurationSec: 90.0, points: [])
        let res = RideBehaviorAnalyzer.analyze(trip: trip)

        XCTAssertEqual(res.validIntervalCount, 0)
        XCTAssertEqual(res.effectiveMovingDurationSec, 0.0, accuracy: 1e-6)
        XCTAssertEqual(res.effectiveStoppedDurationSec, 0.0, accuracy: 1e-6)
        XCTAssertEqual(res.unknownDurationSec, 120.0, accuracy: 1e-6)
        XCTAssertEqual(res.dataCoverageRatio, 0.0, accuracy: 1e-6)
        XCTAssertNil(res.movingRatio)
        XCTAssertEqual(res.confidence, .insufficient)
        XCTAssertEqual(res.stopCount, 0)
        XCTAssertNil(res.speedP50Kmh)
        XCTAssertTrue(res.gearDistribution.isEmpty)
    }

    func testOutOfOrderAndDuplicateTimestampsAreSafelyIgnored() {
        let pts = [
            TripTrackPoint(timestamp: 1000.0, latitude: 31.23, longitude: 121.47, speedKmh: 20.0),
            TripTrackPoint(timestamp: 1000.0, latitude: 31.23, longitude: 121.47, speedKmh: 20.0), // duplicate
            TripTrackPoint(timestamp: 999.0,  latitude: 31.23, longitude: 121.47, speedKmh: 20.0), // backward
            TripTrackPoint(timestamp: 1002.0, latitude: 31.23, longitude: 121.47, speedKmh: 20.0)  // valid dt=2s from 1000
        ]
        let trip = makeTrip(durationSec: 2.0, distanceKm: 0.02, points: pts)
        let res = RideBehaviorAnalyzer.analyze(trip: trip)

        XCTAssertEqual(res.validIntervalCount, 1)
        XCTAssertEqual(res.invalidTimestampPairCount, 2)
        XCTAssertEqual(res.effectiveMovingDurationSec, 2.0, accuracy: 1e-4)
    }

    // MARK: - 6. Phase 1A Rev 1 Regressions (R1A-01 / R1A-02 / R1A-03)

    func testR1A01GrayZoneAndSpeedBoundariesNeverInflateStopOrStationaryZone() {
        // R1A-01 repro: [0,0,3.6,0,3.6,0] -> avg speeds [0, 1.8, 1.8, 1.8, 1.8]
        let reproSpeeds: [Double] = [0, 0, 3.6, 0, 3.6, 0]
        let reproPts = reproSpeeds.enumerated().map {
            TripTrackPoint(timestamp: Double($0.offset), latitude: 31.0, longitude: 121.0, speedKmh: $0.element)
        }
        let reproRes = RideBehaviorAnalyzer.analyze(trip: makeTrip(durationSec: 5.0, distanceKm: 0.002, points: reproPts))
        XCTAssertEqual(reproRes.stopCount, 0)
        XCTAssertEqual(reproRes.totalConfirmedStopDurationSec, 0.0, accuracy: 1e-4)
        XCTAssertEqual(reproRes.effectiveStoppedDurationSec, 1.0, accuracy: 1e-4)
        XCTAssertEqual(reproRes.unknownDurationSec, 4.0, accuracy: 1e-4)
        XCTAssertEqual(reproRes.speedZones.first(where: { $0.zone == .stationary })?.durationSec ?? -1, 1.0, accuracy: 1e-4)

        // Confirmed stop followed by gray zone (1.8) and low-moving [2.0, 2.5) must never absorb them into stop duration
        // t=0..5: 0 km/h (5s confirmed stop); t=6: 3.6 -> [5,6] avg 1.8 (gray); t=7: 0.0 -> [6,7] avg 1.8 (gray)
        let confirmedThenGray: [Double] = [0, 0, 0, 0, 0, 0, 3.6, 0]
        let grayPts = confirmedThenGray.enumerated().map {
            TripTrackPoint(timestamp: Double($0.offset), latitude: 31.0, longitude: 121.0, speedKmh: $0.element)
        }
        let grayRes = RideBehaviorAnalyzer.analyze(trip: makeTrip(durationSec: 7.0, distanceKm: 0.001, points: grayPts))
        XCTAssertEqual(grayRes.stopCount, 1)
        XCTAssertEqual(grayRes.totalConfirmedStopDurationSec, 5.0, accuracy: 1e-4)
        XCTAssertEqual(grayRes.effectiveStoppedDurationSec, 5.0, accuracy: 1e-4)
        XCTAssertEqual(grayRes.unknownDurationSec, 2.0, accuracy: 1e-4)

        // Exact boundaries: 1.5 (gray), 2.0 (low-moving), 2.5 (exit-moving)
        let boundarySpeeds: [Double] = [1.5, 1.5, 2.0, 2.0, 2.5, 2.5]
        // Intervals: [0,1]=1.5 (gray), [1,2]=1.75 (gray), [2,3]=2.0 (moving), [3,4]=2.25 (moving), [4,5]=2.5 (moving)
        let boundaryPts = boundarySpeeds.enumerated().map {
            TripTrackPoint(timestamp: Double($0.offset), latitude: 31.0, longitude: 121.0, speedKmh: $0.element)
        }
        let bRes = RideBehaviorAnalyzer.analyze(trip: makeTrip(durationSec: 5.0, distanceKm: 0.003, points: boundaryPts))
        XCTAssertEqual(bRes.effectiveStoppedDurationSec, 0.0, accuracy: 1e-4)
        XCTAssertEqual(bRes.unknownDurationSec, 2.0, accuracy: 1e-4)
        XCTAssertEqual(bRes.effectiveMovingDurationSec, 3.0, accuracy: 1e-4)
        XCTAssertEqual(bRes.stopCount, 0)
        XCTAssertEqual(bRes.speedZones.first(where: { $0.zone == .stationary })?.durationSec ?? -1, 0.0, accuracy: 1e-4)
        XCTAssertEqual(bRes.speedZones.first(where: { $0.zone == .kmh0to10 })?.durationSec ?? -1, 3.0, accuracy: 1e-4)
    }

    func testR1A02StopExitPreservesContinuousRideAcrossTimeDisplacementFallbackAndEnd() {
        // R1A-02 repro: [0,0,0,0,0,0,6,6] -> 5s stop + 2s exit (avg 3 then 6 -> 0.0025 km)
        let reproSpeeds: [Double] = [0, 0, 0, 0, 0, 0, 6, 6]
        let reproPts = reproSpeeds.enumerated().map {
            TripTrackPoint(timestamp: Double($0.offset), latitude: 31.0, longitude: 121.0, speedKmh: $0.element)
        }
        let reproRes = RideBehaviorAnalyzer.analyze(trip: makeTrip(durationSec: 7.0, distanceKm: 0.0025, points: reproPts))
        XCTAssertEqual(reproRes.stopCount, 1)
        XCTAssertEqual(reproRes.totalConfirmedStopDurationSec, 5.0, accuracy: 1e-4)
        XCTAssertEqual(reproRes.effectiveMovingDurationSec, 2.0, accuracy: 1e-4)
        XCTAssertEqual(reproRes.longestContinuousRideDurationSec, 2.0, accuracy: 1e-4)
        XCTAssertEqual(reproRes.longestContinuousRideDistanceKm, 0.0025, accuracy: 1e-6)

        // Displacement-triggered exit in 1s (> 8m shift from anchor)
        var dispPts: [TripTrackPoint] = (0...5).map {
            TripTrackPoint(timestamp: Double($0), latitude: 31.0, longitude: 121.0, speedKmh: 0.0)
        }
        // 0.0001 deg latitude ~= 11.1 meters >= 8.0m
        dispPts.append(TripTrackPoint(timestamp: 6.0, latitude: 31.0001, longitude: 121.0, speedKmh: 18.0))
        let dispRes = RideBehaviorAnalyzer.analyze(trip: makeTrip(durationSec: 6.0, distanceKm: 0.0025, points: dispPts))
        XCTAssertEqual(dispRes.stopCount, 1)
        XCTAssertEqual(dispRes.totalConfirmedStopDurationSec, 5.0, accuracy: 1e-4)
        XCTAssertEqual(dispRes.longestContinuousRideDurationSec, 1.0, accuracy: 1e-4)
        XCTAssertEqual(dispRes.longestContinuousRideDistanceKm, 9.0 / 3600.0, accuracy: 1e-6)

        // End-of-trip truncation during unconfirmed 1s exit: preserves 5s stop, does not emit unconfirmed ride
        let endTruncSpeeds: [Double] = [0, 0, 0, 0, 0, 0, 6]
        let endTruncPts = endTruncSpeeds.enumerated().map {
            TripTrackPoint(timestamp: Double($0.offset), latitude: 31.0, longitude: 121.0, speedKmh: $0.element)
        }
        let endTruncRes = RideBehaviorAnalyzer.analyze(trip: makeTrip(durationSec: 6.0, distanceKm: 0.001, points: endTruncPts))
        XCTAssertEqual(endTruncRes.stopCount, 1)
        XCTAssertEqual(endTruncRes.totalConfirmedStopDurationSec, 5.0, accuracy: 1e-4)
        XCTAssertEqual(endTruncRes.longestContinuousRideDurationSec, 0.0, accuracy: 1e-4)

        // Gap during unconfirmed 1s exit: breaks cleanly, preserves 5s stop, resets continuous ride
        let gapExitPts = [
            TripTrackPoint(timestamp: 0.0, latitude: 31.0, longitude: 121.0, speedKmh: 0.0),
            TripTrackPoint(timestamp: 5.0, latitude: 31.0, longitude: 121.0, speedKmh: 0.0),
            TripTrackPoint(timestamp: 6.0, latitude: 31.0, longitude: 121.0, speedKmh: 6.0), // 1s pending exit (<2s)
            TripTrackPoint(timestamp: 20.0, latitude: 31.0, longitude: 121.0, speedKmh: 18.0), // 14s gap
            TripTrackPoint(timestamp: 21.0, latitude: 31.0, longitude: 121.0, speedKmh: 18.0) // 1s new ride
        ]
        let gapExitRes = RideBehaviorAnalyzer.analyze(trip: makeTrip(durationSec: 21.0, distanceKm: 0.01, points: gapExitPts))
        XCTAssertEqual(gapExitRes.stopCount, 1)
        XCTAssertEqual(gapExitRes.totalConfirmedStopDurationSec, 5.0, accuracy: 1e-4)
        XCTAssertEqual(gapExitRes.longestContinuousRideDurationSec, 1.0, accuracy: 1e-4)
        XCTAssertEqual(gapExitRes.longestContinuousRideDistanceKm, 18.0 / 3600.0, accuracy: 1e-6)

        // Brief 1.0s >=2.5 blip followed by return to 0 km/h (<1.5): keeps 1 stop, accumulates 6.0s clear-stop (excluding 1.0s blip)
        let blipPts = [
            TripTrackPoint(timestamp: 0.0, latitude: 31.0, longitude: 121.0, speedKmh: 0.0),
            TripTrackPoint(timestamp: 5.0, latitude: 31.0, longitude: 121.0, speedKmh: 0.0),
            TripTrackPoint(timestamp: 5.5, latitude: 31.0, longitude: 121.0, speedKmh: 6.0), // avg 3.0, 0.5s pending exit
            TripTrackPoint(timestamp: 6.0, latitude: 31.0, longitude: 121.0, speedKmh: 0.0), // avg 3.0, 1.0s pending exit (<2s)
            TripTrackPoint(timestamp: 7.0, latitude: 31.0, longitude: 121.0, speedKmh: 0.0)  // avg 0.0, continues same stop (+1s)
        ]
        let blipRes = RideBehaviorAnalyzer.analyze(trip: makeTrip(durationSec: 7.0, distanceKm: 0.001, points: blipPts))
        XCTAssertEqual(blipRes.stopCount, 1)
        XCTAssertEqual(blipRes.totalConfirmedStopDurationSec, 6.0, accuracy: 1e-4)
        XCTAssertEqual(blipRes.longestContinuousRideDurationSec, 0.0, accuracy: 1e-4)
    }

    func testR1A03InvalidSpeedBreaksContinuityForNegativeNaNInfinityAndConsecutiveInvalid() {
        // R1A-03 repro: [0,0,0,-1,0,0] -> stopCount=0, unknownDurationSec=2
        let negSpeeds: [Double] = [0, 0, 0, -1, 0, 0]
        let negPts = negSpeeds.enumerated().map {
            TripTrackPoint(timestamp: Double($0.offset), latitude: 31.0, longitude: 121.0, speedKmh: $0.element)
        }
        let negRes = RideBehaviorAnalyzer.analyze(trip: makeTrip(durationSec: 5.0, distanceKm: 0.0, points: negPts))
        XCTAssertEqual(negRes.stopCount, 0)
        XCTAssertEqual(negRes.totalConfirmedStopDurationSec, 0.0, accuracy: 1e-4)
        XCTAssertEqual(negRes.effectiveStoppedDurationSec, 3.0, accuracy: 1e-4)
        XCTAssertEqual(negRes.unknownDurationSec, 2.0, accuracy: 1e-4)
        XCTAssertEqual(negRes.gapCount, 1)

        // Consecutive NaN, +Infinity, -Infinity, negative must break continuity & preserve 5s unknown
        let multiInvalid: [Double] = [0, 0, .nan, .infinity, -.infinity, -5.0, 0, 0]
        let multiPts = multiInvalid.enumerated().map {
            TripTrackPoint(timestamp: Double($0.offset), latitude: 31.0, longitude: 121.0, speedKmh: $0.element)
        }
        let multiRes = RideBehaviorAnalyzer.analyze(trip: makeTrip(durationSec: 7.0, distanceKm: 0.0, points: multiPts))
        XCTAssertEqual(multiRes.stopCount, 0)
        XCTAssertEqual(multiRes.effectiveStoppedDurationSec, 2.0, accuracy: 1e-4)
        XCTAssertEqual(multiRes.unknownDurationSec, 5.0, accuracy: 1e-4)
        XCTAssertEqual(multiRes.validIntervalCount, 2)
        XCTAssertEqual(multiRes.gapCount, 1)
    }

    // MARK: - 7. Phase 1A Rev 2 Regressions (R1A-04)

    func testR1A04SustainedLowMovingAfterStopExitsByDisplacementOrFastFollowupAndProtectsDrift() {
        // Repro Scenario A: 6 points @ 0 km/h + 35 points @ 2.2 km/h, lat = 31 + max(0, i-5) * 0.0000055
        var ptsA: [TripTrackPoint] = []
        for i in 0..<41 {
            let speed = i < 6 ? 0.0 : 2.2
            let lat = 31.0 + Double(max(0, i - 5)) * 0.0000055
            ptsA.append(TripTrackPoint(timestamp: Double(i), latitude: lat, longitude: 121.0, speedKmh: speed))
        }
        let resA = RideBehaviorAnalyzer.analyze(trip: makeTrip(durationSec: 40.0, distanceKm: 0.021, points: ptsA))
        XCTAssertEqual(resA.stopCount, 1)
        XCTAssertEqual(resA.totalConfirmedStopDurationSec, 6.0, accuracy: 1e-4)
        XCTAssertEqual(resA.effectiveMovingDurationSec, 34.0, accuracy: 1e-4)
        XCTAssertEqual(resA.longestContinuousRideDurationSec, 34.0, accuracy: 1e-4)
        XCTAssertEqual(resA.longestContinuousRideDistanceKm, (34.0 * 2.2) / 3600.0, accuracy: 1e-6)

        // Repro Scenario B: Scenario A + two 6.0 km/h points
        var ptsB = ptsA
        ptsB.append(TripTrackPoint(timestamp: 41.0, latitude: 31.0 + 36.0 * 0.0000055, longitude: 121.0, speedKmh: 6.0))
        ptsB.append(TripTrackPoint(timestamp: 42.0, latitude: 31.0 + 37.0 * 0.0000055, longitude: 121.0, speedKmh: 6.0))
        let resB = RideBehaviorAnalyzer.analyze(trip: makeTrip(durationSec: 42.0, distanceKm: 0.024, points: ptsB))
        XCTAssertEqual(resB.stopCount, 1)
        XCTAssertEqual(resB.effectiveMovingDurationSec, 36.0, accuracy: 1e-4)
        XCTAssertEqual(resB.longestContinuousRideDurationSec, 36.0, accuracy: 1e-4)
        XCTAssertEqual(resB.longestContinuousRideDistanceKm, (34.0 * 2.2 + 4.1 + 6.0) / 3600.0, accuracy: 1e-6)

        // Fixed-coordinate Scenario B (0m displacement): low-moving buffered, then >=2.5 for 2s flushes all 36s
        var ptsBFixed: [TripTrackPoint] = []
        for i in 0..<41 {
            ptsBFixed.append(TripTrackPoint(timestamp: Double(i), latitude: 31.0, longitude: 121.0, speedKmh: i < 6 ? 0.0 : 2.2))
        }
        ptsBFixed.append(TripTrackPoint(timestamp: 41.0, latitude: 31.0, longitude: 121.0, speedKmh: 6.0))
        ptsBFixed.append(TripTrackPoint(timestamp: 42.0, latitude: 31.0, longitude: 121.0, speedKmh: 6.0))
        let resBFixed = RideBehaviorAnalyzer.analyze(trip: makeTrip(durationSec: 42.0, distanceKm: 0.024, points: ptsBFixed))
        XCTAssertEqual(resBFixed.stopCount, 1)
        XCTAssertEqual(resBFixed.longestContinuousRideDurationSec, 36.0, accuracy: 1e-4)
        XCTAssertEqual(resBFixed.longestContinuousRideDistanceKm, (34.0 * 2.2 + 4.1 + 6.0) / 3600.0, accuracy: 1e-6)

        // Negative case: < 8m displacement with [2.0, 2.5) speed only must NOT exit stop (GPS drift guard)
        var driftPts: [TripTrackPoint] = []
        for i in 0..<11 {
            let speed = i < 6 ? 0.0 : 2.2
            let lat = 31.0 + Double(max(0, i - 5)) * 0.0000055 // max ~3.06m < 8.0m
            driftPts.append(TripTrackPoint(timestamp: Double(i), latitude: lat, longitude: 121.0, speedKmh: speed))
        }
        let driftRes = RideBehaviorAnalyzer.analyze(trip: makeTrip(durationSec: 10.0, distanceKm: 0.0025, points: driftPts))
        XCTAssertEqual(driftRes.stopCount, 1)
        XCTAssertEqual(driftRes.totalConfirmedStopDurationSec, 6.0, accuracy: 1e-4)
        XCTAssertEqual(driftRes.effectiveMovingDurationSec, 4.0, accuracy: 1e-4)
        XCTAssertEqual(driftRes.longestContinuousRideDurationSec, 0.0, accuracy: 1e-4)

        // Alternating [2.0, 2.5) and >= 2.5 at fixed coordinate: no double-count or loss upon 2s fast confirmation
        // t=0..5: 0 (5s stop); t=6: 6.0 ([5,6]=3.0 fast 1s); t=7: 2.2 ([6,7]=4.1 fast 2s -> exits immediately!)
        // To test genuine alternation before exit: t=5..6 avg 2.2 (low), t=6..7 avg 3.0 (fast 1s), t=7..8 avg 2.2 (low, resets fast), t=8..9 avg 3.0 (fast 1s), t=9..10 avg 3.0 (fast 2s -> exits with all 5s!)
        let altPts = [
            TripTrackPoint(timestamp: 0.0, latitude: 31.0, longitude: 121.0, speedKmh: 0.0),
            TripTrackPoint(timestamp: 5.0, latitude: 31.0, longitude: 121.0, speedKmh: 0.0),
            TripTrackPoint(timestamp: 6.0, latitude: 31.0, longitude: 121.0, speedKmh: 4.4), // avg 2.2 (low, move=1, fast=0)
            TripTrackPoint(timestamp: 7.0, latitude: 31.0, longitude: 121.0, speedKmh: 1.6), // avg 3.0 (fast, move=2, fast=1)
            TripTrackPoint(timestamp: 8.0, latitude: 31.0, longitude: 121.0, speedKmh: 2.8), // avg 2.2 (low, move=3, fast=0)
            TripTrackPoint(timestamp: 9.0, latitude: 31.0, longitude: 121.0, speedKmh: 3.2), // avg 3.0 (fast, move=4, fast=1)
            TripTrackPoint(timestamp: 10.0, latitude: 31.0, longitude: 121.0, speedKmh: 2.8) // avg 3.0 (fast, move=5, fast=2 -> exit!)
        ]
        let altRes = RideBehaviorAnalyzer.analyze(trip: makeTrip(durationSec: 10.0, distanceKm: 0.005, points: altPts))
        XCTAssertEqual(altRes.stopCount, 1)
        XCTAssertEqual(altRes.totalConfirmedStopDurationSec, 5.0, accuracy: 1e-4)
        XCTAssertEqual(altRes.effectiveMovingDurationSec, 5.0, accuracy: 1e-4)
        XCTAssertEqual(altRes.longestContinuousRideDurationSec, 5.0, accuracy: 1e-4)
        XCTAssertEqual(altRes.longestContinuousRideDistanceKm, (2.2 + 3.0 + 2.2 + 3.0 + 3.0) / 3600.0, accuracy: 1e-6)
    }

    func testR1A06HysteresisBlipFallbackDoesNotSplitStopOrDropClearStopDuration() {
        // PROBE-A: 5s stop + 1s brief >=2.5 blip + 10s stop -> 1 stop with 15.0s clear-stop duration
        let probeA = [
            TripTrackPoint(timestamp: 0.0,  latitude: 31.0, longitude: 121.0, speedKmh: 0.0),
            TripTrackPoint(timestamp: 5.0,  latitude: 31.0, longitude: 121.0, speedKmh: 0.0),
            TripTrackPoint(timestamp: 5.5,  latitude: 31.0, longitude: 121.0, speedKmh: 6.0),
            TripTrackPoint(timestamp: 6.0,  latitude: 31.0, longitude: 121.0, speedKmh: 0.0),
            TripTrackPoint(timestamp: 11.0, latitude: 31.0, longitude: 121.0, speedKmh: 0.0),
            TripTrackPoint(timestamp: 16.0, latitude: 31.0, longitude: 121.0, speedKmh: 0.0)
        ]
        let resA = RideBehaviorAnalyzer.analyze(trip: makeTrip(durationSec: 16.0, distanceKm: 0.001, points: probeA))
        XCTAssertEqual(resA.stopCount, 1)
        XCTAssertEqual(resA.totalConfirmedStopDurationSec, 15.0, accuracy: 1e-4)
        XCTAssertEqual(resA.effectiveStoppedDurationSec, 15.0, accuracy: 1e-4)
        XCTAssertEqual(resA.longestContinuousRideDurationSec, 0.0, accuracy: 1e-4)

        // PROBE-B: 5s stop + 1s brief [2.0, 2.5) blip + 4s stop -> 1 stop with 9.0s clear-stop duration
        let probeB = [
            TripTrackPoint(timestamp: 0.0,  latitude: 31.0, longitude: 121.0, speedKmh: 0.0),
            TripTrackPoint(timestamp: 5.0,  latitude: 31.0, longitude: 121.0, speedKmh: 0.0),
            TripTrackPoint(timestamp: 5.5,  latitude: 31.0, longitude: 121.0, speedKmh: 4.4),
            TripTrackPoint(timestamp: 6.0,  latitude: 31.0, longitude: 121.0, speedKmh: 0.0),
            TripTrackPoint(timestamp: 10.0, latitude: 31.0, longitude: 121.0, speedKmh: 0.0)
        ]
        let resB = RideBehaviorAnalyzer.analyze(trip: makeTrip(durationSec: 10.0, distanceKm: 0.0006, points: probeB))
        XCTAssertEqual(resB.stopCount, 1)
        XCTAssertEqual(resB.totalConfirmedStopDurationSec, 9.0, accuracy: 1e-4)
        XCTAssertEqual(resB.effectiveStoppedDurationSec, 9.0, accuracy: 1e-4)
        XCTAssertEqual(resB.longestContinuousRideDurationSec, 0.0, accuracy: 1e-4)
    }
}
