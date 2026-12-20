// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

import Foundation
import XCTest
@testable import NinebotDashCore

final class RideBatteryAnalyticsTests: XCTestCase {

    private struct VectorFile: Decodable {
        let schemaVersion: Int
        let batch: String
        let constants: VectorConstants
        let batteryScenarios: [BatteryScenario]
    }

    private struct VectorConstants: Decodable {
        let minCoverageRatio: Double
        let minValidVoltageV: Double
        let maxValidVoltageV: Double
        let maxValidCellDeltaMv: Int
        let minConfirmedCapacityAh: Double
        let maxConfirmedCapacityAh: Double
        let maxTelemetryGapSec: Double
        let maxCurrentGapSec: Double
        let currentDeadbandAmps: Double
        let p95Method: String
    }

    private struct VectorSummary: Decodable {
        let durationSec: Double
        let startVoltageV: Double?
        let endVoltageV: Double?
        let maxCellDeltaMv: Int?
        let peakDischargeCurrentA: Double?
    }

    private struct VectorPoint: Decodable {
        let t: Double
        let voltageV: Double?
        let cellDeltaMv: Int?
        let currentA: Double?
    }

    private struct ExpectedVoltage: Decodable {
        let basis: String?
        let sampleCount: Int
        let validDurationSec: Double
        let coverageRatio: Double
        let minVoltageV: Double?
        let maxVoltageV: Double?
        let voltageSpanV: Double?
        let minVoltageTimestamp: Double?
        let maxVoltageTimestamp: Double?
        let avgVoltageV: Double?
        let startVoltageV: Double?
        let endVoltageV: Double?
        let voltageDropV: Double?
        let extremesUnavailableReason: String?
        let avgUnavailableReason: String?
        let voltageDropUnavailableReason: String?
        let unavailableReason: String?
    }

    private struct ExpectedCellDelta: Decodable {
        let basis: String?
        let sampleCount: Int
        let validDurationSec: Double
        let coverageRatio: Double
        let minCellDeltaMv: Int?
        let maxCellDeltaMv: Int?
        let maxCellDeltaTimestamp: Double?
        let summaryMaxCellDeltaMv: Int?
        let avgCellDeltaMv: Double?
        let p95CellDeltaMv: Double?
        let distributionUnavailableReason: String?
        let unavailableReason: String?
    }

    private struct ExpectedCRate: Decodable {
        let confirmedCapacityAh: Double?
        let basis: String?
        let validCurrentDurationSec: Double
        let dischargeCurrentDurationSec: Double
        let currentCoverageRatio: Double
        let avgDischargeCurrentA: Double?
        let peakDischargeCurrentA: Double?
        let avgDischargeCRate: Double?
        let peakDischargeCRate: Double?
        let avgUnavailableReason: String?
        let peakUnavailableReason: String?
    }

    private struct ExpectedBatteryReport: Decodable {
        let referenceDurationSec: Double
        let voltage: ExpectedVoltage
        let cellDelta: ExpectedCellDelta
        let cRate: ExpectedCRate
    }

    private struct BatteryScenario: Decodable {
        let name: String
        let confirmedCapacityAh: Double?
        let summary: VectorSummary
        let points: [VectorPoint]
        let expected: ExpectedBatteryReport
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

    private func makeTrip(summary s: VectorSummary, points: [VectorPoint]) -> RecordedTrip {
        let track = points.map {
            TripTrackPoint(
                timestamp: $0.t,
                latitude: 31.2304,
                longitude: 121.4737,
                altitudeMeters: 10.0,
                speedKmh: 36.0,
                powerWatts: nil,
                cellDeltaMv: $0.cellDeltaMv,
                voltageV: $0.voltageV,
                currentA: $0.currentA
            )
        }
        let archiveSummary = CustomTripArchiveSummary(
            id: "battery-test",
            startedAt: points.first?.t ?? 0.0,
            endedAt: (points.first?.t ?? 0.0) + s.durationSec,
            distanceKm: 1.0,
            durationSec: s.durationSec,
            maxSpeedKmh: 36.0,
            avgSpeedKmh: 36.0,
            peakPowerWatts: 0.0,
            peakRegenWatts: 0.0,
            consumedWh: 0.0,
            regenWh: 0.0,
            avgWhPerKm: nil,
            maxCellDeltaMv: s.maxCellDeltaMv,
            maxCellTempC: nil,
            maxMosTempC: nil,
            archiveReason: "manual",
            movingDurationSec: nil,
            startVoltageV: s.startVoltageV,
            endVoltageV: s.endVoltageV,
            peakDischargeCurrentA: s.peakDischargeCurrentA,
            bmsConsumedAhDelta: nil
        )
        return RecordedTrip(summary: archiveSummary, trackPoints: track)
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

    func testBatteryConstantsMatchCode() throws {
        let vectors = try loadVectors()
        let c = vectors.constants
        let cfg = RideBatteryConfig.default
        XCTAssertEqual(vectors.schemaVersion, 1)
        XCTAssertEqual(vectors.batch, "1C-2")
        XCTAssertEqual(cfg.minCoverageRatio, c.minCoverageRatio, accuracy: 1e-9)
        XCTAssertEqual(cfg.minValidVoltageV, c.minValidVoltageV, accuracy: 1e-9)
        XCTAssertEqual(cfg.maxValidVoltageV, c.maxValidVoltageV, accuracy: 1e-9)
        XCTAssertEqual(cfg.maxValidCellDeltaMv, c.maxValidCellDeltaMv)
        XCTAssertEqual(cfg.minConfirmedCapacityAh, c.minConfirmedCapacityAh, accuracy: 1e-9)
        XCTAssertEqual(cfg.maxConfirmedCapacityAh, c.maxConfirmedCapacityAh, accuracy: 1e-9)
        XCTAssertEqual(cfg.maxTelemetryGapSec, c.maxTelemetryGapSec, accuracy: 1e-9)
        XCTAssertEqual(cfg.maxCurrentGapSec, c.maxCurrentGapSec, accuracy: 1e-9)
        XCTAssertEqual(cfg.currentDeadbandAmps, c.currentDeadbandAmps, accuracy: 1e-9)
        XCTAssertEqual(c.p95Method, "time_weighted_piecewise_linear_cdf")
    }

    func testGoldenBatteryVectors() throws {
        let vectors = try loadVectors()
        XCTAssertEqual(vectors.batteryScenarios.count, 10)

        for scenario in vectors.batteryScenarios {
            let trip = makeTrip(summary: scenario.summary, points: scenario.points)
            let config = RideBatteryConfig(confirmedCapacityAh: scenario.confirmedCapacityAh)
            let report = RideBatteryAnalyzer.analyze(trip: trip, config: config)
            let ctx = "[\(scenario.name)]"

            XCTAssertEqual(report.referenceDurationSec, scenario.expected.referenceDurationSec, accuracy: 1e-6, "\(ctx) referenceDurationSec")

            let v = report.voltage, ev = scenario.expected.voltage
            XCTAssertEqual(v.basis?.rawValue, ev.basis, "\(ctx) v.basis")
            XCTAssertEqual(v.sampleCount, ev.sampleCount, "\(ctx) v.sampleCount")
            XCTAssertEqual(v.validDurationSec, ev.validDurationSec, accuracy: 1e-6, "\(ctx) v.validDurationSec")
            XCTAssertEqual(v.coverageRatio, ev.coverageRatio, accuracy: 1e-6, "\(ctx) v.coverageRatio")
            assertOptionalEqual(v.minVoltageV, ev.minVoltageV, "\(ctx) v.minVoltageV")
            assertOptionalEqual(v.maxVoltageV, ev.maxVoltageV, "\(ctx) v.maxVoltageV")
            assertOptionalEqual(v.voltageSpanV, ev.voltageSpanV, "\(ctx) v.voltageSpanV")
            assertOptionalEqual(v.minVoltageTimestamp, ev.minVoltageTimestamp, "\(ctx) v.minVoltageTimestamp")
            assertOptionalEqual(v.maxVoltageTimestamp, ev.maxVoltageTimestamp, "\(ctx) v.maxVoltageTimestamp")
            assertOptionalEqual(v.avgVoltageV, ev.avgVoltageV, "\(ctx) v.avgVoltageV")
            assertOptionalEqual(v.startVoltageV, ev.startVoltageV, "\(ctx) v.startVoltageV")
            assertOptionalEqual(v.endVoltageV, ev.endVoltageV, "\(ctx) v.endVoltageV")
            assertOptionalEqual(v.voltageDropV, ev.voltageDropV, "\(ctx) v.voltageDropV")
            XCTAssertEqual(v.extremesUnavailableReason?.rawValue, ev.extremesUnavailableReason, "\(ctx) v.extremesUnavailableReason")
            XCTAssertEqual(v.avgUnavailableReason?.rawValue, ev.avgUnavailableReason, "\(ctx) v.avgUnavailableReason")
            XCTAssertEqual(v.voltageDropUnavailableReason?.rawValue, ev.voltageDropUnavailableReason, "\(ctx) v.voltageDropUnavailableReason")
            XCTAssertEqual(v.unavailableReason?.rawValue, ev.unavailableReason, "\(ctx) v.unavailableReason")

            let d = report.cellDelta, ed = scenario.expected.cellDelta
            XCTAssertEqual(d.basis?.rawValue, ed.basis, "\(ctx) d.basis")
            XCTAssertEqual(d.sampleCount, ed.sampleCount, "\(ctx) d.sampleCount")
            XCTAssertEqual(d.validDurationSec, ed.validDurationSec, accuracy: 1e-6, "\(ctx) d.validDurationSec")
            XCTAssertEqual(d.coverageRatio, ed.coverageRatio, accuracy: 1e-6, "\(ctx) d.coverageRatio")
            XCTAssertEqual(d.minCellDeltaMv, ed.minCellDeltaMv, "\(ctx) d.minCellDeltaMv")
            XCTAssertEqual(d.maxCellDeltaMv, ed.maxCellDeltaMv, "\(ctx) d.maxCellDeltaMv")
            assertOptionalEqual(d.maxCellDeltaTimestamp, ed.maxCellDeltaTimestamp, "\(ctx) d.maxCellDeltaTimestamp")
            XCTAssertEqual(d.summaryMaxCellDeltaMv, ed.summaryMaxCellDeltaMv, "\(ctx) d.summaryMaxCellDeltaMv")
            assertOptionalEqual(d.avgCellDeltaMv, ed.avgCellDeltaMv, "\(ctx) d.avgCellDeltaMv")
            assertOptionalEqual(d.p95CellDeltaMv, ed.p95CellDeltaMv, "\(ctx) d.p95CellDeltaMv")
            XCTAssertEqual(d.distributionUnavailableReason?.rawValue, ed.distributionUnavailableReason, "\(ctx) d.distributionUnavailableReason")
            XCTAssertEqual(d.unavailableReason?.rawValue, ed.unavailableReason, "\(ctx) d.unavailableReason")

            let cr = report.cRate, ecr = scenario.expected.cRate
            assertOptionalEqual(cr.confirmedCapacityAh, ecr.confirmedCapacityAh, "\(ctx) cr.confirmedCapacityAh")
            XCTAssertEqual(cr.basis?.rawValue, ecr.basis, "\(ctx) cr.basis")
            XCTAssertEqual(cr.validCurrentDurationSec, ecr.validCurrentDurationSec, accuracy: 1e-6, "\(ctx) cr.validCurrentDurationSec")
            XCTAssertEqual(cr.dischargeCurrentDurationSec, ecr.dischargeCurrentDurationSec, accuracy: 1e-6, "\(ctx) cr.dischargeCurrentDurationSec")
            XCTAssertEqual(cr.currentCoverageRatio, ecr.currentCoverageRatio, accuracy: 1e-6, "\(ctx) cr.currentCoverageRatio")
            assertOptionalEqual(cr.avgDischargeCurrentA, ecr.avgDischargeCurrentA, "\(ctx) cr.avgDischargeCurrentA")
            assertOptionalEqual(cr.peakDischargeCurrentA, ecr.peakDischargeCurrentA, "\(ctx) cr.peakDischargeCurrentA")
            assertOptionalEqual(cr.avgDischargeCRate, ecr.avgDischargeCRate, "\(ctx) cr.avgDischargeCRate")
            assertOptionalEqual(cr.peakDischargeCRate, ecr.peakDischargeCRate, "\(ctx) cr.peakDischargeCRate")
            XCTAssertEqual(cr.avgUnavailableReason?.rawValue, ecr.avgUnavailableReason, "\(ctx) cr.avgUnavailableReason")
            XCTAssertEqual(cr.peakUnavailableReason?.rawValue, ecr.peakUnavailableReason, "\(ctx) cr.peakUnavailableReason")
        }
    }

    func testUnconfirmedBatteryPackProfileRejectedAndConfirmedAccepted() {
        let unconfirmed = CustomBatteryPackProfile(
            nominalVoltageV: 72.0, chemistry: .ternaryLithium, capacityAh: 45.0, isUserConfirmed: false
        )
        let confirmed = CustomBatteryPackProfile(
            nominalVoltageV: 72.0, chemistry: .ternaryLithium, capacityAh: 45.0, isUserConfirmed: true
        )
        let outOfRange = CustomBatteryPackProfile(
            nominalVoltageV: 72.0, chemistry: .ternaryLithium, capacityAh: 2.0, isUserConfirmed: true
        )
        XCTAssertNil(RideBatteryConfig(batteryProfile: unconfirmed).confirmedCapacityAh)
        XCTAssertEqual(RideBatteryConfig(batteryProfile: confirmed).confirmedCapacityAh ?? -1, 45.0, accuracy: 1e-9)
        XCTAssertNil(RideBatteryConfig(batteryProfile: outOfRange).confirmedCapacityAh)
    }

    func testTimeWeightedPercentileEdgeCasesAndSamplingInvariance() {
        XCTAssertNil(RideBatteryAnalyzer.timeWeightedPercentile([], p: 0.95))
        XCTAssertEqual(RideBatteryAnalyzer.timeWeightedPercentile([(42.0, 42.0, 5.0)], p: 0.95) ?? -1, 42.0, accuracy: 1e-9)
        // Single linear ramp 10 -> 110 over 10s: P95 = 10 + 0.95 * 100 = 105.0
        XCTAssertEqual(RideBatteryAnalyzer.timeWeightedPercentile([(10.0, 110.0, 10.0)], p: 0.95) ?? -1, 105.0, accuracy: 1e-9)
        // 58s @ 10mV + 2s @ 80mV (96.7% time at 10mV): P95 must be 10.0 regardless of sampling rate
        let coarse = [(10.0, 10.0, 58.0), (80.0, 80.0, 2.0)]
        let fine = [(10.0, 10.0, 58.0)] + Array(repeating: (80.0, 80.0, 0.25), count: 8)
        XCTAssertEqual(RideBatteryAnalyzer.timeWeightedPercentile(coarse, p: 0.95) ?? -1, 10.0, accuracy: 1e-9)
        XCTAssertEqual(RideBatteryAnalyzer.timeWeightedPercentile(fine, p: 0.95) ?? -1, 10.0, accuracy: 1e-9)
    }

    func testSparse3sCurrentPreservesPeakCRateAndReportsInsufficientCoverageForAvg() {
        // R1C2-01: All current samples spaced by 3.0s (> 2.5s maxCurrentGapSec)
        let summary = VectorSummary(durationSec: 9.0, startVoltageV: nil, endVoltageV: nil, maxCellDeltaMv: nil, peakDischargeCurrentA: nil)
        let points = [
            VectorPoint(t: 0.0, voltageV: 72.0, cellDeltaMv: 10, currentA: -20.0),
            VectorPoint(t: 3.0, voltageV: 70.0, cellDeltaMv: 20, currentA: -80.0),
            VectorPoint(t: 6.0, voltageV: 71.0, cellDeltaMv: 15, currentA: -30.0),
            VectorPoint(t: 9.0, voltageV: 71.5, cellDeltaMv: 12, currentA: -20.0)
        ]
        let report = RideBatteryAnalyzer.analyze(trip: makeTrip(summary: summary, points: points), config: RideBatteryConfig(confirmedCapacityAh: 40.0))
        XCTAssertEqual(report.cRate.basis, .trackDerived)
        XCTAssertEqual(report.cRate.validCurrentDurationSec, 0.0, accuracy: 1e-9)
        XCTAssertNil(report.cRate.avgDischargeCurrentA)
        XCTAssertEqual(report.cRate.peakDischargeCurrentA ?? -1, 80.0, accuracy: 1e-9)
        XCTAssertNil(report.cRate.avgDischargeCRate)
        XCTAssertEqual(report.cRate.peakDischargeCRate ?? -1, 2.0, accuracy: 1e-9)
        XCTAssertEqual(report.cRate.avgUnavailableReason, .insufficientCoverage)
        XCTAssertNil(report.cRate.peakUnavailableReason)
    }

    func testSinglePointTrackDoesNotFabricateZeroVoltageDrop() {
        // R1C2-02: Single voltage sample with no summary endpoints must NOT fabricate 0.0V drop
        let summary = VectorSummary(durationSec: 120.0, startVoltageV: nil, endVoltageV: nil, maxCellDeltaMv: nil, peakDischargeCurrentA: nil)
        let points = [VectorPoint(t: 60.0, voltageV: 72.5, cellDeltaMv: 14, currentA: nil)]
        let report = RideBatteryAnalyzer.analyze(trip: makeTrip(summary: summary, points: points))
        XCTAssertEqual(report.voltage.basis, .trackDerived)
        XCTAssertEqual(report.voltage.minVoltageV ?? -1, 72.5, accuracy: 1e-9)
        XCTAssertEqual(report.voltage.maxVoltageV ?? -1, 72.5, accuracy: 1e-9)
        XCTAssertNil(report.voltage.startVoltageV)
        XCTAssertNil(report.voltage.endVoltageV)
        XCTAssertNil(report.voltage.voltageDropV)
        XCTAssertEqual(report.voltage.voltageDropUnavailableReason, .insufficientCoverage)
    }
}
