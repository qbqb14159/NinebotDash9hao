// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

import Foundation
import XCTest
@testable import NinebotDashCore

final class RideSplitAnalyticsTests: XCTestCase {

    private struct VectorFile: Decodable {
        let schemaVersion: Int
        let batch: String
        let constants: VectorConstants
        let splitScenarios: [SplitScenario]
    }

    private struct VectorConstants: Decodable {
        let splitLengthPresetsKm: [Double]
        let defaultSplitLengthKm: Double
        let elevationHysteresisMeters: Double
        let minCoverageRatio: Double
        let minDistanceForEfficiencyKm: Double
        let maxContinuousGapSec: Double
        let maxPowerGapSec: Double
        let powerDeadbandWatts: Double
    }

    private struct VectorPoint: Decodable {
        let t: Double
        let speedKmh: Double
        let powerWatts: Double?
        let altitudeMeters: Double
        let socPercent: Int?
    }

    private struct ExpectedSegment: Decodable {
        let index: Int
        let actualDistanceKm: Double
        let isPartialTail: Bool
        let validDurationSec: Double
        let movingDurationSec: Double
        let stoppedDurationSec: Double
        let avgSpeedKmh: Double?
        let maxSpeedKmh: Double
        let powerCoverageRatio: Double
        let consumedWh: Double?
        let regenWh: Double?
        let netWh: Double?
        let whPerKm: Double?
        let powerUnavailableReason: String?
        let efficiencyUnavailableReason: String?
        let elevationGainMeters: Double?
        let elevationLossMeters: Double?
        let elevationUnavailableReason: String?
        let stopCount: Int
        let startSocPercent: Int?
        let endSocPercent: Int?
        let socDeltaPercent: Int?
    }

    private struct ExpectedSplitReport: Decodable {
        let unavailableReason: String?
        let segments: [ExpectedSegment]
    }

    private struct SplitScenario: Decodable {
        let name: String
        let splitLengthKm: Double
        let points: [VectorPoint]
        let expected: ExpectedSplitReport
    }

    private func loadVectors() throws -> VectorFile {
        let testFileURL = URL(fileURLWithPath: #filePath)
        let repoRoot = testFileURL
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let url = repoRoot
            .appendingPathComponent("Custom")
            .appendingPathComponent("test_vectors")
            .appendingPathComponent("v3_splits_and_battery_vectors.json")
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode(VectorFile.self, from: data)
    }

    private func makeTrip(points: [VectorPoint]) -> RecordedTrip {
        let track = points.map {
            TripTrackPoint(
                timestamp: $0.t,
                latitude: 31.2304,
                longitude: 121.4737,
                altitudeMeters: $0.altitudeMeters,
                speedKmh: $0.speedKmh,
                powerWatts: $0.powerWatts,
                socPercent: $0.socPercent
            )
        }
        let duration = (points.last?.t ?? 0.0) - (points.first?.t ?? 0.0)
        let summary = CustomTripArchiveSummary(
            id: "split-test",
            startedAt: points.first?.t ?? 0.0,
            endedAt: points.last?.t ?? 0.0,
            distanceKm: 0.0,
            durationSec: max(0.0, duration),
            maxSpeedKmh: 0.0,
            avgSpeedKmh: 0.0,
            peakPowerWatts: 0.0,
            peakRegenWatts: 0.0,
            consumedWh: 0.0,
            regenWh: 0.0,
            avgWhPerKm: nil,
            maxCellDeltaMv: nil,
            maxCellTempC: nil,
            maxMosTempC: nil,
            archiveReason: "manual",
            movingDurationSec: nil,
            bmsConsumedAhDelta: nil
        )
        return RecordedTrip(summary: summary, trackPoints: track)
    }

    private func assertOptionalEqual(
        _ actual: Double?,
        _ expected: Double?,
        accuracy: Double = 1e-6,
        _ label: String
    ) {
        if let exp = expected {
            XCTAssertNotNil(actual, "\(label): expected \(exp) got nil")
            if let act = actual {
                XCTAssertEqual(act, exp, accuracy: accuracy, label)
            }
        } else {
            XCTAssertNil(actual, "\(label): expected nil got \(String(describing: actual))")
        }
    }

    func testGoldenVectorConstantsAndPresetsMatchCode() throws {
        let vectors = try loadVectors()
        XCTAssertEqual(vectors.schemaVersion, 1)
        XCTAssertEqual(RideSplitLengthPreset.allCases.map(\.rawValue), vectors.constants.splitLengthPresetsKm)
        XCTAssertEqual(RideSplitConfig.default.splitLengthKm, vectors.constants.defaultSplitLengthKm, accuracy: 1e-9)
        XCTAssertEqual(RideSplitConfig.default.elevationHysteresisMeters, RideElevationAccumulator.defaultGPSHysteresisMeters, accuracy: 1e-9)
        XCTAssertEqual(RideSplitConfig.default.minCoverageRatio, vectors.constants.minCoverageRatio, accuracy: 1e-9)
        XCTAssertEqual(RideSplitConfig.default.minDistanceForEfficiencyKm, vectors.constants.minDistanceForEfficiencyKm, accuracy: 1e-9)
    }

    func testGoldenVectorsAndConservationInvariants() throws {
        let vectors = try loadVectors()
        XCTAssertEqual(vectors.splitScenarios.count, 8)

        for scenario in vectors.splitScenarios {
            let trip = makeTrip(points: scenario.points)
            let config = RideSplitConfig(
                splitLengthKm: scenario.splitLengthKm,
                elevationHysteresisMeters: vectors.constants.elevationHysteresisMeters
            )
            let report = RideSplitAnalyzer.analyze(trip: trip, config: config)
            let ctx = "[\(scenario.name)]"

            XCTAssertEqual(report.unavailableReason?.rawValue, scenario.expected.unavailableReason, "\(ctx) unavailableReason")
            XCTAssertEqual(report.segments.count, scenario.expected.segments.count, "\(ctx) segmentCount")

            // Conservation checks (< 1e-6)
            let tc = report.totalsCheck
            XCTAssertEqual(tc.splitsDistanceKm, tc.trackDistanceKm, accuracy: 1e-6, "\(ctx) distance conservation")
            XCTAssertEqual(tc.splitsValidDurationSec, tc.trackValidDurationSec, accuracy: 1e-6, "\(ctx) validDuration conservation")
            XCTAssertEqual(tc.splitsMovingDurationSec, tc.trackMovingDurationSec, accuracy: 1e-6, "\(ctx) movingDuration conservation")
            XCTAssertEqual(tc.splitsStoppedDurationSec, tc.trackStoppedDurationSec, accuracy: 1e-6, "\(ctx) stoppedDuration conservation")
            XCTAssertEqual(tc.splitsConsumedWh, tc.trackConsumedWh, accuracy: 1e-6, "\(ctx) consumedWh conservation")
            XCTAssertEqual(tc.splitsRegenWh, tc.trackRegenWh, accuracy: 1e-6, "\(ctx) regenWh conservation")
            XCTAssertEqual(tc.splitsElevationGainMeters, tc.trackElevationGainMeters, accuracy: 1e-6, "\(ctx) elevGain conservation")
            XCTAssertEqual(tc.splitsElevationLossMeters, tc.trackElevationLossMeters, accuracy: 1e-6, "\(ctx) elevLoss conservation")
            XCTAssertEqual(tc.splitsStopCount, tc.trackStopCount, "\(ctx) stopCount conservation")

            for (seg, exp) in zip(report.segments, scenario.expected.segments) {
                let sCtx = "\(ctx) seg#\(exp.index)"
                XCTAssertEqual(seg.index, exp.index, "\(sCtx) index")
                XCTAssertEqual(seg.actualDistanceKm, exp.actualDistanceKm, accuracy: 1e-6, "\(sCtx) actualDistanceKm")
                XCTAssertEqual(seg.isPartialTail, exp.isPartialTail, "\(sCtx) isPartialTail")
                XCTAssertEqual(seg.validDurationSec, exp.validDurationSec, accuracy: 1e-6, "\(sCtx) validDurationSec")
                XCTAssertEqual(seg.movingDurationSec, exp.movingDurationSec, accuracy: 1e-6, "\(sCtx) movingDurationSec")
                XCTAssertEqual(seg.stoppedDurationSec, exp.stoppedDurationSec, accuracy: 1e-6, "\(sCtx) stoppedDurationSec")
                assertOptionalEqual(seg.avgSpeedKmh, exp.avgSpeedKmh, "\(sCtx) avgSpeedKmh")
                XCTAssertEqual(seg.maxSpeedKmh, exp.maxSpeedKmh, accuracy: 1e-6, "\(sCtx) maxSpeedKmh")
                XCTAssertEqual(seg.powerCoverageRatio, exp.powerCoverageRatio, accuracy: 1e-6, "\(sCtx) powerCoverageRatio")
                assertOptionalEqual(seg.consumedWh, exp.consumedWh, "\(sCtx) consumedWh")
                assertOptionalEqual(seg.regenWh, exp.regenWh, "\(sCtx) regenWh")
                assertOptionalEqual(seg.netWh, exp.netWh, "\(sCtx) netWh")
                assertOptionalEqual(seg.whPerKm, exp.whPerKm, "\(sCtx) whPerKm")
                XCTAssertEqual(seg.powerUnavailableReason?.rawValue, exp.powerUnavailableReason, "\(sCtx) powerUnavailableReason")
                XCTAssertEqual(seg.efficiencyUnavailableReason?.rawValue, exp.efficiencyUnavailableReason, "\(sCtx) efficiencyUnavailableReason")
                assertOptionalEqual(seg.elevationGainMeters, exp.elevationGainMeters, "\(sCtx) elevationGainMeters")
                assertOptionalEqual(seg.elevationLossMeters, exp.elevationLossMeters, "\(sCtx) elevationLossMeters")
                XCTAssertEqual(seg.elevationUnavailableReason?.rawValue, exp.elevationUnavailableReason, "\(sCtx) elevationUnavailableReason")
                XCTAssertEqual(seg.stopCount, exp.stopCount, "\(sCtx) stopCount")
                XCTAssertEqual(seg.startSocPercent, exp.startSocPercent, "\(sCtx) startSocPercent")
                XCTAssertEqual(seg.endSocPercent, exp.endSocPercent, "\(sCtx) endSocPercent")
                XCTAssertEqual(seg.socDeltaPercent, exp.socDeltaPercent, "\(sCtx) socDeltaPercent")
            }
        }
    }

    func testSingleIntervalSpanningMultipleSplitBoundariesConservesTotals() {
        // 1 interval of dt=2.5s at 72 km/h = 0.05 km, with splitLengthKm = 0.05 -> exact 1 split;
        // at 180 km/h (0.125 km in 2.5s) with splitLengthKm = 0.05 -> spans 3 segments (0.05 + 0.05 + 0.025).
        let pts = [
            VectorPoint(t: 0.0, speedKmh: 180.0, powerWatts: 2000.0, altitudeMeters: 10.0, socPercent: 90),
            VectorPoint(t: 2.5, speedKmh: 180.0, powerWatts: -500.0, altitudeMeters: 20.0, socPercent: 89)
        ]
        let report = RideSplitAnalyzer.analyze(trip: makeTrip(points: pts), config: RideSplitConfig(splitLengthKm: 0.05))
        XCTAssertEqual(report.segments.count, 3)
        XCTAssertFalse(report.segments[0].isPartialTail)
        XCTAssertFalse(report.segments[1].isPartialTail)
        XCTAssertTrue(report.segments[2].isPartialTail)
        XCTAssertEqual(report.segments[2].actualDistanceKm, 0.025, accuracy: 1e-9)
        XCTAssertEqual(report.totalsCheck.splitsConsumedWh, report.totalsCheck.trackConsumedWh, accuracy: 1e-9)
        XCTAssertEqual(report.totalsCheck.splitsRegenWh, report.totalsCheck.trackRegenWh, accuracy: 1e-9)
        XCTAssertEqual(report.totalsCheck.splitsElevationGainMeters, 10.0, accuracy: 1e-9)
    }

    func testR1C101CrossPresetElevationHysteresisInvariance() throws {
        let vectors = try loadVectors()
        let scenario = try XCTUnwrap(vectors.splitScenarios.first { $0.name == "cross_preset_elevation_hysteresis_invariance" })
        let trip = makeTrip(points: scenario.points)

        for preset in RideSplitLengthPreset.allCases {
            let report = RideSplitAnalyzer.analyze(
                trip: trip,
                config: RideSplitConfig(
                    splitLengthKm: preset.rawValue,
                    elevationHysteresisMeters: vectors.constants.elevationHysteresisMeters
                )
            )
            let ctx = "preset=\(preset.rawValue)km"
            XCTAssertEqual(report.totalsCheck.trackElevationGainMeters, 2.5, accuracy: 1e-9, "\(ctx) trackGain")
            XCTAssertEqual(report.totalsCheck.trackElevationLossMeters, 2.5, accuracy: 1e-9, "\(ctx) trackLoss")
            XCTAssertEqual(report.totalsCheck.splitsElevationGainMeters, 2.5, accuracy: 1e-9, "\(ctx) splitsGain")
            XCTAssertEqual(report.totalsCheck.splitsElevationLossMeters, 2.5, accuracy: 1e-9, "\(ctx) splitsLoss")
            if preset == .m500 {
                XCTAssertEqual(report.segments.count, 2)
                XCTAssertEqual(report.segments[0].elevationGainMeters ?? -1, 1.5, accuracy: 1e-9)
                XCTAssertEqual(report.segments[0].elevationLossMeters ?? -1, 0.0, accuracy: 1e-9)
                XCTAssertEqual(report.segments[1].elevationGainMeters ?? -1, 1.0, accuracy: 1e-9)
                XCTAssertEqual(report.segments[1].elevationLossMeters ?? -1, 2.5, accuracy: 1e-9)
            }
        }
    }
}
