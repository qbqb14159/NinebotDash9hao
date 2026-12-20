// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

import Foundation
import XCTest
@testable import NinebotDashCore

final class RidePowerEnergyAnalyticsTests: XCTestCase {

    // MARK: - Golden Vectors Loader

    private struct PowerGoldenVectors: Decodable {
        struct Constants: Decodable {
            let maxPowerGapSec: Double
            let powerDeadbandWatts: Double
            let currentDeadbandAmps: Double
            let highPowerThresholdWatts: Double
            let sustainedPeakWindowsSec: [Double]
            let electricityPricePerKwh: Double
            let chargingEfficiency: Double
            let groupedEnergyMinCoverageRatio: Double
            let minDistanceForEfficiencyKm: Double
        }
        struct PointInput: Decodable {
            let t: Double
            let speedKmh: Double?
            let powerWatts: Double?
            let currentA: Double?
            let gearRaw: Int?
        }
        struct PeakExpected: Decodable {
            let averageWatts: Double?
            let startTimestamp: Double?
            let endTimestamp: Double?
            let unavailableReason: String?
        }
        struct Expected: Decodable {
            let validPowerDurationSec: Double
            let validPowerIntervalCount: Int
            let powerGapCount: Int
            let powerCoverageRatio: Double
            let dischargeDurationSec: Double
            let avgDischargePowerWatts: Double?
            let avgNetPowerWatts: Double?
            let peakDischargePowerWatts: Double?
            let peakRegenPowerWatts: Double?
            let highPowerDurationSec: Double
            let highPowerRatio: Double?
            let powerZones: [String: Double]
            let sustainedPeaks: [String: PeakExpected]
            let validCurrentDurationSec: Double
            let dischargeCurrentDurationSec: Double
            let avgDischargeCurrentA: Double?
            let peakDischargeCurrentA: Double?
            let unavailableReason: String?
        }
        struct Scenario: Decodable {
            let name: String
            let summaryDurationSec: Double
            let summaryDistanceKm: Double
            let points: [PointInput]
            let expected: Expected
        }
        struct EnergyExpected: Decodable {
            let basis: String?
            let consumedWh: Double?
            let regenWh: Double?
            let netWh: Double?
            let trackConsumedWh: Double
            let trackRegenWh: Double
            let whPerKm: Double?
            let kwhPer100Km: Double?
            let ahPerKm: Double?
            let regenRatio: Double?
            let regenEquivalentDistanceKm: Double?
            let jointSpeedPowerCoverageRatio: Double
            let movingConsumedWh: Double?
            let movingRegenWh: Double?
            let movingNetWh: Double?
            let stoppedConsumedWh: Double?
            let stoppedRegenWh: Double?
            let stoppedNetWh: Double?
            let groupedEnergyUnavailableReason: String?
            let speedZoneConsumedWh: [String: Double]
            let gearPowerCoverageRatio: Double
            let gearConsumedWh: [String: Double]
            let batterySideNetKwh: Double?
            let gridSideKwh: Double?
            let batterySideCost: Double?
            let gridSideCost: Double?
            let costUnavailableReason: String?
            let unavailableReason: String?
        }
        struct EnergyScenario: Decodable {
            let name: String
            let summaryDurationSec: Double
            let summaryDistanceKm: Double
            let summaryConsumedWh: Double
            let summaryRegenWh: Double
            let summaryBmsConsumedAhDelta: Double?
            let points: [PointInput]
            let expected: EnergyExpected
        }
        let constants: Constants
        let scenarios: [Scenario]
        let energyScenarios: [EnergyScenario]
    }

    private func loadGoldenVectors() throws -> PowerGoldenVectors {
        var dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        for _ in 0..<8 {
            let candidate = dir.appendingPathComponent("Custom/test_vectors/v3_power_energy_cost_vectors.json")
            if FileManager.default.fileExists(atPath: candidate.path) {
                let data = try Data(contentsOf: candidate)
                return try JSONDecoder().decode(PowerGoldenVectors.self, from: data)
            }
            let parent = dir.deletingLastPathComponent()
            if parent.path == dir.path { break }
            dir = parent
        }
        throw NSError(domain: "RidePowerEnergyAnalyticsTests", code: 1, userInfo: [NSLocalizedDescriptionKey: "Missing 1B-1 golden vectors"])
    }

    private func makeTrip(
        durationSec: Double, distanceKm: Double, points: [TripTrackPoint],
        consumedWh: Double = 0, regenWh: Double = 0, bmsConsumedAhDelta: Double? = nil
    ) -> RecordedTrip {
        let start = points.first?.timestamp ?? 0.0
        let end = max(start + durationSec, points.last?.timestamp ?? (start + durationSec))
        let summary = CustomTripArchiveSummary(
            id: "test-trip-1b",
            startedAt: start,
            endedAt: end,
            distanceKm: distanceKm,
            durationSec: durationSec,
            maxSpeedKmh: 36.0,
            avgSpeedKmh: durationSec > 0 ? (distanceKm / durationSec) * 3600.0 : 0.0,
            peakPowerWatts: 0,
            peakRegenWatts: 0,
            consumedWh: consumedWh,
            regenWh: regenWh,
            avgWhPerKm: nil,
            maxCellDeltaMv: nil,
            maxCellTempC: nil,
            maxMosTempC: nil,
            archiveReason: "manual",
            movingDurationSec: nil,
            bmsConsumedAhDelta: bmsConsumedAhDelta
        )
        return RecordedTrip(summary: summary, trackPoints: points)
    }

    // MARK: - 1. Golden Vectors Parity

    func testGoldenVectorsConstantsAndScenarios() throws {
        let vectors = try loadGoldenVectors()
        let cfg = RidePowerEnergyConfig.default

        XCTAssertEqual(cfg.maxPowerGapSec, vectors.constants.maxPowerGapSec, accuracy: 1e-9)
        XCTAssertEqual(cfg.powerDeadbandWatts, vectors.constants.powerDeadbandWatts, accuracy: 1e-9)
        XCTAssertEqual(cfg.currentDeadbandAmps, vectors.constants.currentDeadbandAmps, accuracy: 1e-9)
        XCTAssertEqual(cfg.highPowerThresholdWatts, vectors.constants.highPowerThresholdWatts, accuracy: 1e-9)
        XCTAssertEqual(cfg.sustainedPeakWindowsSec, vectors.constants.sustainedPeakWindowsSec)
        XCTAssertEqual(cfg.electricityPricePerKwh, vectors.constants.electricityPricePerKwh, accuracy: 1e-9)
        XCTAssertEqual(cfg.chargingEfficiency, vectors.constants.chargingEfficiency, accuracy: 1e-9)
        XCTAssertEqual(cfg.groupedEnergyMinCoverageRatio, vectors.constants.groupedEnergyMinCoverageRatio, accuracy: 1e-9)
        XCTAssertEqual(cfg.minDistanceForEfficiencyKm, vectors.constants.minDistanceForEfficiencyKm, accuracy: 1e-9)

        for scenario in vectors.scenarios {
            let pts = scenario.points.map {
                TripTrackPoint(
                    timestamp: $0.t, latitude: 31.23, longitude: 121.47, altitudeMeters: 0,
                    speedKmh: 36.0, powerWatts: $0.powerWatts, currentA: $0.currentA
                )
            }
            let res = RidePowerAnalyzer.analyze(
                trip: makeTrip(durationSec: scenario.summaryDurationSec, distanceKm: scenario.summaryDistanceKm, points: pts),
                config: cfg
            )
            let exp = scenario.expected

            XCTAssertEqual(res.validPowerDurationSec, exp.validPowerDurationSec, accuracy: 1e-6, "\(scenario.name) validPowerDur")
            XCTAssertEqual(res.validPowerIntervalCount, exp.validPowerIntervalCount, "\(scenario.name) intervalCount")
            XCTAssertEqual(res.powerGapCount, exp.powerGapCount, "\(scenario.name) gapCount")
            XCTAssertEqual(res.powerCoverageRatio, exp.powerCoverageRatio, accuracy: 1e-6, "\(scenario.name) coverage")
            XCTAssertEqual(res.dischargeDurationSec, exp.dischargeDurationSec, accuracy: 1e-6, "\(scenario.name) dischargeDur")
            assertOptionalEqual(res.avgDischargePowerWatts, exp.avgDischargePowerWatts, accuracy: 1e-6, "\(scenario.name) avgDischargeW")
            assertOptionalEqual(res.avgNetPowerWatts, exp.avgNetPowerWatts, accuracy: 1e-6, "\(scenario.name) avgNetW")
            assertOptionalEqual(res.peakDischargePowerWatts, exp.peakDischargePowerWatts, accuracy: 1e-6, "\(scenario.name) peakDischargeW")
            assertOptionalEqual(res.peakRegenPowerWatts, exp.peakRegenPowerWatts, accuracy: 1e-6, "\(scenario.name) peakRegenW")
            XCTAssertEqual(res.highPowerDurationSec, exp.highPowerDurationSec, accuracy: 1e-6, "\(scenario.name) highPowerDur")
            assertOptionalEqual(res.highPowerRatio, exp.highPowerRatio, accuracy: 1e-6, "\(scenario.name) highPowerRatio")
            XCTAssertEqual(res.unavailableReason?.rawValue, exp.unavailableReason, "\(scenario.name) unavailableReason")

            // 7 zones must sum strictly to validPowerDurationSec
            let zoneSum = res.powerZones.reduce(0.0) { $0 + $1.durationSec }
            XCTAssertEqual(zoneSum, res.validPowerDurationSec, accuracy: 1e-9, "\(scenario.name) zoneSum == validPowerDurationSec")
            for stat in res.powerZones {
                let expDur = try XCTUnwrap(exp.powerZones[stat.zone.rawValue], "\(scenario.name) zone \(stat.zone.rawValue)")
                XCTAssertEqual(stat.durationSec, expDur, accuracy: 1e-6, "\(scenario.name) zone \(stat.zone.rawValue)")
            }

            // Sustained peaks
            for peak in res.sustainedPeaks {
                let key = String(Int(peak.windowSec))
                let expPeak = try XCTUnwrap(exp.sustainedPeaks[key], "\(scenario.name) peak \(key)s")
                assertOptionalEqual(peak.averageWatts, expPeak.averageWatts, accuracy: 1e-6, "\(scenario.name) peak \(key)s avg")
                assertOptionalEqual(peak.startTimestamp, expPeak.startTimestamp, accuracy: 1e-6, "\(scenario.name) peak \(key)s start")
                assertOptionalEqual(peak.endTimestamp, expPeak.endTimestamp, accuracy: 1e-6, "\(scenario.name) peak \(key)s end")
                XCTAssertEqual(peak.unavailableReason?.rawValue, expPeak.unavailableReason, "\(scenario.name) peak \(key)s reason")
            }

            XCTAssertEqual(res.validCurrentDurationSec, exp.validCurrentDurationSec, accuracy: 1e-6, "\(scenario.name) validCurDur")
            XCTAssertEqual(res.dischargeCurrentDurationSec, exp.dischargeCurrentDurationSec, accuracy: 1e-6, "\(scenario.name) disCurDur")
            assertOptionalEqual(res.avgDischargeCurrentA, exp.avgDischargeCurrentA, accuracy: 1e-6, "\(scenario.name) avgDisCur")
            assertOptionalEqual(res.peakDischargeCurrentA, exp.peakDischargeCurrentA, accuracy: 1e-6, "\(scenario.name) peakDisCur")
        }
    }

    // MARK: - 2. Non-Finite & Out-of-Order Timestamp Guard

    func testNonFinitePowerAndOutOfOrderTimestampsSafelyHandled() {
        let pts = [
            TripTrackPoint(timestamp: 0.0, latitude: 31.0, longitude: 121.0, speedKmh: 20.0, powerWatts: 1000.0, currentA: -15.0),
            TripTrackPoint(timestamp: 0.0, latitude: 31.0, longitude: 121.0, speedKmh: 20.0, powerWatts: 9999.0, currentA: -99.0), // duplicate ts
            TripTrackPoint(timestamp: -1.0, latitude: 31.0, longitude: 121.0, speedKmh: 20.0, powerWatts: 9999.0, currentA: -99.0), // backward ts
            TripTrackPoint(timestamp: 1.0, latitude: 31.0, longitude: 121.0, speedKmh: 20.0, powerWatts: 1000.0, currentA: -15.0),
            TripTrackPoint(timestamp: 2.0, latitude: 31.0, longitude: 121.0, speedKmh: 20.0, powerWatts: .nan, currentA: .infinity),
            TripTrackPoint(timestamp: 3.0, latitude: 31.0, longitude: 121.0, speedKmh: 20.0, powerWatts: 1000.0, currentA: -15.0),
            TripTrackPoint(timestamp: 4.0, latitude: 31.0, longitude: 121.0, speedKmh: 20.0, powerWatts: 1000.0, currentA: -15.0)
        ]
        let res = RidePowerAnalyzer.analyze(trip: makeTrip(durationSec: 4.0, distanceKm: 0.02, points: pts))
        XCTAssertEqual(res.validPowerDurationSec, 2.0, accuracy: 1e-6)
        XCTAssertEqual(res.powerGapCount, 1)
        XCTAssertEqual(res.peakDischargePowerWatts ?? -1, 1000.0, accuracy: 1e-6)
        XCTAssertEqual(res.validCurrentDurationSec, 2.0, accuracy: 1e-6)
        XCTAssertEqual(res.avgDischargeCurrentA ?? -1, 15.0, accuracy: 1e-6)
    }

    func testR1B101SustainedPeakRejectsNonPositivePureRegenAndPureIdleWindows() {
        // Pure downhill regen (-500W for 10s): 5s/10s have complete windows but avg <= 0 -> nil + .noDischargePower
        let regenPts = (0...10).map {
            TripTrackPoint(timestamp: Double($0), latitude: 31.0, longitude: 121.0, speedKmh: 30.0, powerWatts: -500.0)
        }
        let regenRes = RidePowerAnalyzer.analyze(trip: makeTrip(durationSec: 10.0, distanceKm: 0.08, points: regenPts))
        for peak in regenRes.sustainedPeaks {
            XCTAssertNil(peak.averageWatts, "pure regen \(peak.windowSec)s must be nil")
            XCTAssertNil(peak.startTimestamp)
            XCTAssertNil(peak.endTimestamp)
            let expectedReason: RideMetricUnavailableReason = peak.windowSec <= 10.0 ? .noDischargePower : .insufficientContinuousWindow
            XCTAssertEqual(peak.unavailableReason, expectedReason)
        }

        // Pure deadband idle (5W -> 0W for 10s): 5s/10s have complete windows but avg == 0 -> nil + .noDischargePower
        let idlePts = (0...10).map {
            TripTrackPoint(timestamp: Double($0), latitude: 31.0, longitude: 121.0, speedKmh: 0.0, powerWatts: 5.0)
        }
        let idleRes = RidePowerAnalyzer.analyze(trip: makeTrip(durationSec: 10.0, distanceKm: 0.0, points: idlePts))
        for peak in idleRes.sustainedPeaks {
            XCTAssertNil(peak.averageWatts, "pure idle \(peak.windowSec)s must be nil")
            XCTAssertNil(peak.startTimestamp)
            XCTAssertNil(peak.endTimestamp)
            let expectedReason: RideMetricUnavailableReason = peak.windowSec <= 10.0 ? .noDischargePower : .insufficientContinuousWindow
            XCTAssertEqual(peak.unavailableReason, expectedReason)
        }
    }

    // MARK: - 3. End-to-End CustomRideSessionHub Power Source Priority & Fallback Matrix (Public API Only)

    func testPowerSourcePriorityAndFallbackMatrixThroughPublicHubAPI() {
        // Scenario 1: Fresh Smart BMS overrides simultaneous vehicle BLE power (BMS 3600W vs vehicle 900W over 2s -> 2.0 Wh).
        do {
            let hub = CustomRideSessionHub(config: CustomRideSessionConfig(bmsMaxAgeSec: 5.0))
            var bms = BMSTelemetry()
            bms.packVoltageVolts = 72.0
            bms.dischargePowerWatts = 3600.0
            bms.lastUpdatedUptime = 100.0
            bms.powerUpdatedUptime = 100.0
            hub.updateBMSTelemetry(bms, connected: true, at: 100.0, monotonicUptime: 100.0)

            var snap = TelemetrySnapshot()
            snap.telemetrySource = .vehicleBLE
            snap.bleConnected = true
            snap.speedKmh = 36.0
            snap.vehiclePowerWatts = 900.0
            _ = hub.ingestTelemetry(LiveRideTelemetryInput(
                snapshot: snap, monotonicUptimeSec: 100.0, isStreaming: true,
                powerSource: .vehicleBLE, powerAgeSeconds: 0.1
            ))

            bms.lastUpdatedUptime = 102.0
            bms.powerUpdatedUptime = 102.0
            hub.updateBMSTelemetry(bms, connected: true, at: 102.0, monotonicUptime: 102.0)
            _ = hub.ingestTelemetry(LiveRideTelemetryInput(
                snapshot: snap, monotonicUptimeSec: 102.0, isStreaming: true,
                powerSource: .vehicleBLE, powerAgeSeconds: 0.1
            ))
            XCTAssertEqual(hub.latestEnergyMetrics.consumedWh, 2.0, accuracy: 1e-4, "Scenario 1: BMS priority over vehicle BLE")
        }

        // Scenario 2: BMS stale (> 2.5s freshness gate) falls back to fresh explicit vehicleBLE power (1800W for 2s -> 1.0 Wh).
        do {
            let hub = CustomRideSessionHub(config: CustomRideSessionConfig(bmsMaxAgeSec: 5.0))
            var bms = BMSTelemetry()
            bms.dischargePowerWatts = 3600.0
            bms.lastUpdatedUptime = 100.0
            bms.powerUpdatedUptime = 100.0
            hub.updateBMSTelemetry(bms, connected: true, at: 100.0, monotonicUptime: 100.0)

            var snap = TelemetrySnapshot()
            snap.telemetrySource = .vehicleBLE
            snap.bleConnected = true
            snap.speedKmh = 36.0
            snap.vehiclePowerWatts = 1800.0
            // Seed at t=103.0 (BMS age = 3.0s > 2.5s -> falls back to vehicleBLE 1800W)
            _ = hub.ingestTelemetry(LiveRideTelemetryInput(
                snapshot: snap, monotonicUptimeSec: 103.0, isStreaming: true,
                powerSource: .vehicleBLE, powerAgeSeconds: 0.1
            ))
            _ = hub.ingestTelemetry(LiveRideTelemetryInput(
                snapshot: snap, monotonicUptimeSec: 105.0, isStreaming: true,
                powerSource: .vehicleBLE, powerAgeSeconds: 0.1
            ))
            XCTAssertEqual(hub.latestEnergyMetrics.consumedWh, 1.0, accuracy: 1e-4, "Scenario 2a: Stale BMS falls back to vehicleBLE")
        }

        // Scenario 2b: BMS powerUpdatedUptime stale (> 2.5s) while non-power lastUpdatedUptime keeps refreshing -> MUST fall back to vehicleBLE.
        do {
            let hub = CustomRideSessionHub(config: CustomRideSessionConfig(bmsMaxAgeSec: 5.0))
            var bms = BMSTelemetry()
            bms.dischargePowerWatts = 3600.0
            bms.lastUpdatedUptime = 100.0
            bms.powerUpdatedUptime = 100.0
            hub.updateBMSTelemetry(bms, connected: true, at: 100.0, monotonicUptime: 100.0)

            var snap = TelemetrySnapshot()
            snap.telemetrySource = .vehicleBLE
            snap.bleConnected = true
            snap.speedKmh = 36.0
            snap.vehiclePowerWatts = 1800.0
            // Refresh non-power BMS frame (lastUpdatedUptime = 103.0 / 105.0) while powerUpdatedUptime stays at 100.0 (age > 2.5s)
            bms.lastUpdatedUptime = 103.0
            bms.socPercent = 85
            hub.updateBMSTelemetry(bms, connected: true, at: 103.0, monotonicUptime: 103.0)
            _ = hub.ingestTelemetry(LiveRideTelemetryInput(
                snapshot: snap, monotonicUptimeSec: 103.0, isStreaming: true,
                powerSource: .vehicleBLE, powerAgeSeconds: 0.1
            ))
            bms.lastUpdatedUptime = 105.0
            hub.updateBMSTelemetry(bms, connected: true, at: 105.0, monotonicUptime: 105.0)
            _ = hub.ingestTelemetry(LiveRideTelemetryInput(
                snapshot: snap, monotonicUptimeSec: 105.0, isStreaming: true,
                powerSource: .vehicleBLE, powerAgeSeconds: 0.1
            ))
            XCTAssertEqual(hub.latestEnergyMetrics.consumedWh, 1.0, accuracy: 1e-4, "Scenario 2b: Fresh non-power BMS frame never extends stale powerUpdatedUptime")
        }

        // Scenario 3: BMS disconnected falls back to fresh vehicleBLE; when vehicleBLE also absent/stale -> 0 integration.
        do {
            let hub = CustomRideSessionHub(config: CustomRideSessionConfig(bmsMaxAgeSec: 5.0))
            var bms = BMSTelemetry()
            bms.dischargePowerWatts = 3600.0
            bms.lastUpdatedUptime = 100.0
            bms.powerUpdatedUptime = 100.0
            hub.updateBMSTelemetry(bms, connected: false, at: 100.0, monotonicUptime: 100.0)

            var snap = TelemetrySnapshot()
            snap.telemetrySource = .vehicleBLE
            snap.bleConnected = true
            snap.speedKmh = 36.0
            snap.vehiclePowerWatts = 1800.0
            _ = hub.ingestTelemetry(LiveRideTelemetryInput(
                snapshot: snap, monotonicUptimeSec: 100.0, isStreaming: true,
                powerSource: .vehicleBLE, powerAgeSeconds: 0.1
            ))
            _ = hub.ingestTelemetry(LiveRideTelemetryInput(
                snapshot: snap, monotonicUptimeSec: 102.0, isStreaming: true,
                powerSource: .vehicleBLE, powerAgeSeconds: 0.1
            ))
            XCTAssertEqual(hub.latestEnergyMetrics.consumedWh, 1.0, accuracy: 1e-4, "Scenario 3a: Disconnected BMS falls back to vehicleBLE")

            // Now vehicleBLE becomes stale (age 3.0s > 2.5s) -> no additional energy integrated
            _ = hub.ingestTelemetry(LiveRideTelemetryInput(
                snapshot: snap, monotonicUptimeSec: 104.0, isStreaming: true,
                powerSource: .vehicleBLE, powerAgeSeconds: 3.0
            ))
            XCTAssertEqual(hub.latestEnergyMetrics.consumedWh, 1.0, accuracy: 1e-4, "Scenario 3b: Stale vehicleBLE halts integration")
        }

        // Scenario 4: Cross-session resetSession() blocks pre-reset BMS power until fresh post-reset BMS update arrives.
        do {
            let hub = CustomRideSessionHub(config: CustomRideSessionConfig(bmsMaxAgeSec: 5.0))
            var bms = BMSTelemetry()
            bms.dischargePowerWatts = 3600.0
            bms.lastUpdatedUptime = 100.0
            bms.powerUpdatedUptime = 100.0
            hub.updateBMSTelemetry(bms, connected: true, at: 100.0, monotonicUptime: 100.0)
            hub.resetSession()

            var snap = TelemetrySnapshot()
            snap.telemetrySource = .gpsIMU
            snap.bleConnected = false
            snap.hasGPSFix = true
            snap.speedKmh = 36.0
            snap.vehiclePowerWatts = nil
            // Pre-reset BMS power (powerUpdatedUptime == 100.0) must NOT integrate in new session
            _ = hub.ingestTelemetry(LiveRideTelemetryInput(
                snapshot: snap, monotonicUptimeSec: 100.5, isStreaming: true,
                gpsSpeedValid: true, gpsAgeSeconds: 0.1, powerSource: .smartBMS
            ))
            _ = hub.ingestTelemetry(LiveRideTelemetryInput(
                snapshot: snap, monotonicUptimeSec: 102.0, isStreaming: true,
                gpsSpeedValid: true, gpsAgeSeconds: 0.1, powerSource: .smartBMS
            ))
            XCTAssertEqual(hub.latestEnergyMetrics.consumedWh, 0.0, accuracy: 1e-6, "Scenario 4: Pre-reset BMS power isolated across sessions")
        }

        // Scenario 5: Online hub 5.0s integration skip vs 3.0s trapezoidal clamp vs 2.5s BMS staleness.
        do {
            let hub = CustomRideSessionHub(config: CustomRideSessionConfig(bmsMaxAgeSec: 5.0))
            var snap = TelemetrySnapshot()
            snap.telemetrySource = .vehicleBLE
            snap.bleConnected = true
            snap.speedKmh = 36.0
            snap.vehiclePowerWatts = 3600.0
            _ = hub.ingestTelemetry(LiveRideTelemetryInput(
                snapshot: snap, monotonicUptimeSec: 100.0, isStreaming: true,
                powerSource: .vehicleBLE, powerAgeSeconds: 0.1
            ))
            // dt = 6.0s (> 5.0s online hub maxIntegrationDtSec) -> integration skipped (0 Wh)
            _ = hub.ingestTelemetry(LiveRideTelemetryInput(
                snapshot: snap, monotonicUptimeSec: 106.0, isStreaming: true,
                powerSource: .vehicleBLE, powerAgeSeconds: 0.1
            ))
            XCTAssertEqual(hub.latestEnergyMetrics.consumedWh, 0.0, accuracy: 1e-6, "Scenario 5a: dt > 5.0s skipped by hub")

            // dt = 4.0s (<= 5.0s hub limit, clamped to 3.0s by EnergyCredibilityPolicy.trapezoidalEnergyWh -> 3.0 Wh)
            _ = hub.ingestTelemetry(LiveRideTelemetryInput(
                snapshot: snap, monotonicUptimeSec: 110.0, isStreaming: true,
                powerSource: .vehicleBLE, powerAgeSeconds: 0.1
            ))
            XCTAssertEqual(hub.latestEnergyMetrics.consumedWh, 3.0, accuracy: 1e-4, "Scenario 5b: dt in (3.0, 5.0] clamped to 3.0s")
        }

        // Scenario 6: Legacy fallback when powerSource == nil uses vehiclePowerWatts only when bleConnected/isDirectBLE.
        do {
            let hub = CustomRideSessionHub(config: CustomRideSessionConfig(bmsMaxAgeSec: 5.0))
            var snap = TelemetrySnapshot()
            snap.telemetrySource = .vehicleBLE
            snap.bleConnected = true
            snap.speedKmh = 36.0
            snap.vehiclePowerWatts = 1800.0
            _ = hub.ingestTelemetry(LiveRideTelemetryInput(
                snapshot: snap, monotonicUptimeSec: 100.0, isStreaming: true, powerSource: nil
            ))
            _ = hub.ingestTelemetry(LiveRideTelemetryInput(
                snapshot: snap, monotonicUptimeSec: 102.0, isStreaming: true, powerSource: nil
            ))
            XCTAssertEqual(hub.latestEnergyMetrics.consumedWh, 1.0, accuracy: 1e-4, "Scenario 6: Legacy nil powerSource fallback")
        }

        // Scenario 7: Explicit powerSource == .none strictly rejects leaking vehiclePowerWatts even when bleConnected == true.
        do {
            let hub = CustomRideSessionHub(config: CustomRideSessionConfig(bmsMaxAgeSec: 5.0))
            var snap = TelemetrySnapshot()
            snap.telemetrySource = .vehicleBLE
            snap.bleConnected = true
            snap.speedKmh = 36.0
            snap.vehiclePowerWatts = 3600.0
            _ = hub.ingestTelemetry(LiveRideTelemetryInput(
                snapshot: snap, monotonicUptimeSec: 100.0, isStreaming: true,
                powerSource: TelemetryPowerSource.none, powerAgeSeconds: 0.1
            ))
            _ = hub.ingestTelemetry(LiveRideTelemetryInput(
                snapshot: snap, monotonicUptimeSec: 102.0, isStreaming: true,
                powerSource: TelemetryPowerSource.none, powerAgeSeconds: 0.1
            ))
            XCTAssertEqual(hub.latestEnergyMetrics.consumedWh, 0.0, accuracy: 1e-6, "Scenario 7: Explicit .none rejects vehiclePowerWatts leak")
        }
    }

    // MARK: - 4. Batch 1B-2 Energy, Grouped Energy & Electricity Cost Golden Vectors

    func testEnergyAndCostGoldenVectors() throws {
        let vectors = try loadGoldenVectors()
        let cfg = RidePowerEnergyConfig.default

        for sc in vectors.energyScenarios {
            let pts = sc.points.map {
                TripTrackPoint(
                    timestamp: $0.t, latitude: 31.23, longitude: 121.47, altitudeMeters: 0,
                    speedKmh: $0.speedKmh ?? 0.0, powerWatts: $0.powerWatts,
                    currentA: $0.currentA, gearRaw: $0.gearRaw
                )
            }
            let trip = makeTrip(
                durationSec: sc.summaryDurationSec, distanceKm: sc.summaryDistanceKm, points: pts,
                consumedWh: sc.summaryConsumedWh, regenWh: sc.summaryRegenWh,
                bmsConsumedAhDelta: sc.summaryBmsConsumedAhDelta
            )
            let report = RidePowerEnergyAnalyzer.analyze(trip: trip, config: cfg)
            let e = report.energy, c = report.electricityCost, exp = sc.expected

            XCTAssertEqual(e.basis?.rawValue, exp.basis, "\(sc.name) basis")
            assertOptionalEqual(e.consumedWh, exp.consumedWh, accuracy: 1e-6, "\(sc.name) consumedWh")
            assertOptionalEqual(e.regenWh, exp.regenWh, accuracy: 1e-6, "\(sc.name) regenWh")
            assertOptionalEqual(e.netWh, exp.netWh, accuracy: 1e-6, "\(sc.name) netWh")
            XCTAssertEqual(e.trackConsumedWh, exp.trackConsumedWh, accuracy: 1e-6, "\(sc.name) trackConsumedWh")
            XCTAssertEqual(e.trackRegenWh, exp.trackRegenWh, accuracy: 1e-6, "\(sc.name) trackRegenWh")
            assertOptionalEqual(e.whPerKm, exp.whPerKm, accuracy: 1e-6, "\(sc.name) whPerKm")
            assertOptionalEqual(e.kwhPer100Km, exp.kwhPer100Km, accuracy: 1e-6, "\(sc.name) kwhPer100Km")
            assertOptionalEqual(e.ahPerKm, exp.ahPerKm, accuracy: 1e-6, "\(sc.name) ahPerKm")
            assertOptionalEqual(e.regenRatio, exp.regenRatio, accuracy: 1e-6, "\(sc.name) regenRatio")
            assertOptionalEqual(e.regenEquivalentDistanceKm, exp.regenEquivalentDistanceKm, accuracy: 1e-6, "\(sc.name) regenEqKm")
            XCTAssertEqual(e.jointSpeedPowerCoverageRatio, exp.jointSpeedPowerCoverageRatio, accuracy: 1e-6, "\(sc.name) jointCov")
            assertOptionalEqual(e.movingConsumedWh, exp.movingConsumedWh, accuracy: 1e-6, "\(sc.name) movingConsumed")
            assertOptionalEqual(e.movingRegenWh, exp.movingRegenWh, accuracy: 1e-6, "\(sc.name) movingRegen")
            assertOptionalEqual(e.movingNetWh, exp.movingNetWh, accuracy: 1e-6, "\(sc.name) movingNet")
            assertOptionalEqual(e.stoppedConsumedWh, exp.stoppedConsumedWh, accuracy: 1e-6, "\(sc.name) stoppedConsumed")
            assertOptionalEqual(e.stoppedRegenWh, exp.stoppedRegenWh, accuracy: 1e-6, "\(sc.name) stoppedRegen")
            assertOptionalEqual(e.stoppedNetWh, exp.stoppedNetWh, accuracy: 1e-6, "\(sc.name) stoppedNet")
            XCTAssertEqual(e.groupedEnergyUnavailableReason?.rawValue, exp.groupedEnergyUnavailableReason, "\(sc.name) groupedReason")
            XCTAssertEqual(e.gearPowerCoverageRatio, exp.gearPowerCoverageRatio, accuracy: 1e-6, "\(sc.name) gearCov")

            if exp.speedZoneConsumedWh.isEmpty {
                XCTAssertTrue(e.speedZoneEnergy.isEmpty, "\(sc.name) speedZoneEnergy must be empty")
            } else {
                for (zoneKey, expVal) in exp.speedZoneConsumedWh {
                    let stat = try XCTUnwrap(e.speedZoneEnergy.first(where: { $0.zone.rawValue == zoneKey }))
                    XCTAssertEqual(stat.consumedWh, expVal, accuracy: 1e-6, "\(sc.name) zone \(zoneKey)")
                }
            }
            for (gearKey, expVal) in exp.gearConsumedWh {
                let stat = try XCTUnwrap(e.gearEnergy.first(where: { String($0.gearRaw) == gearKey }))
                XCTAssertEqual(stat.consumedWh, expVal, accuracy: 1e-6, "\(sc.name) gear \(gearKey)")
            }

            assertOptionalEqual(c.batterySideNetKwh, exp.batterySideNetKwh, accuracy: 1e-6, "\(sc.name) batteryKwh")
            assertOptionalEqual(c.gridSideKwh, exp.gridSideKwh, accuracy: 1e-6, "\(sc.name) gridKwh")
            assertOptionalEqual(c.batterySideCost, exp.batterySideCost, accuracy: 1e-6, "\(sc.name) batteryCost")
            assertOptionalEqual(c.gridSideCost, exp.gridSideCost, accuracy: 1e-6, "\(sc.name) gridCost")
            XCTAssertEqual(c.unavailableReason?.rawValue, exp.costUnavailableReason, "\(sc.name) costReason")
            XCTAssertEqual(e.unavailableReason?.rawValue, exp.unavailableReason, "\(sc.name) energyReason")
        }
    }

    func testElectricityCostDisabledShortDistancePureRegenAndNegativeSpeedGuards() {
        let pts = [
            TripTrackPoint(timestamp: 0.0, latitude: 31.0, longitude: 121.0, speedKmh: 36.0, powerWatts: 1800.0, currentA: -25.0),
            TripTrackPoint(timestamp: 2.0, latitude: 31.0, longitude: 121.0, speedKmh: 36.0, powerWatts: 1800.0, currentA: -25.0)
        ]
        // 1. Disabled electricity cost -> all cost fields nil, unavailableReason nil.
        let disabledCfg = RidePowerEnergyConfig(electricityCostEnabled: false)
        let disabledRep = RidePowerEnergyAnalyzer.analyze(
            trip: makeTrip(durationSec: 2.0, distanceKm: 1.0, points: pts, consumedWh: 100.0, regenWh: 0.0),
            config: disabledCfg
        )
        XCTAssertFalse(disabledRep.electricityCost.enabled)
        XCTAssertNil(disabledRep.electricityCost.batterySideCost)
        XCTAssertNil(disabledRep.electricityCost.gridSideCost)
        XCTAssertNil(disabledRep.electricityCost.unavailableReason)

        // 2. Short distance (< 0.10 km) -> efficiency nil + .insufficientDistance, cost still valid.
        let shortRep = RidePowerEnergyAnalyzer.analyze(
            trip: makeTrip(durationSec: 2.0, distanceKm: 0.05, points: pts, consumedWh: 10.0, regenWh: 2.0)
        )
        XCTAssertNil(shortRep.energy.whPerKm)
        XCTAssertNil(shortRep.energy.kwhPer100Km)
        XCTAssertNil(shortRep.energy.ahPerKm)
        XCTAssertNil(shortRep.energy.regenEquivalentDistanceKm)
        XCTAssertEqual(shortRep.energy.efficiencyUnavailableReason, .insufficientDistance)
        XCTAssertEqual(shortRep.electricityCost.batterySideNetKwh ?? -1, 0.008, accuracy: 1e-6)

        // 3. Pure regen (consumedWh == 0, regenWh == 50) -> whPerKm nil (.noDischargePower), cost == 0.0 (not nil).
        let pureRegenRep = RidePowerEnergyAnalyzer.analyze(
            trip: makeTrip(durationSec: 2.0, distanceKm: 1.0, points: [], consumedWh: 0.0, regenWh: 50.0)
        )
        XCTAssertNil(pureRegenRep.energy.whPerKm)
        XCTAssertNil(pureRegenRep.energy.regenRatio)
        XCTAssertEqual(pureRegenRep.energy.efficiencyUnavailableReason, .noDischargePower)
        XCTAssertEqual(pureRegenRep.electricityCost.gridSideCost ?? -1, 0.0, accuracy: 1e-9)
        XCTAssertNil(pureRegenRep.electricityCost.unavailableReason)

        // 4. Negative speed breaks joint speed+power interval (coverage 0.5 < 0.85 -> gated).
        let negSpeedPts = [
            TripTrackPoint(timestamp: 0.0, latitude: 31.0, longitude: 121.0, speedKmh: 20.0, powerWatts: 1000.0),
            TripTrackPoint(timestamp: 2.0, latitude: 31.0, longitude: 121.0, speedKmh: 20.0, powerWatts: 1000.0),
            TripTrackPoint(timestamp: 4.0, latitude: 31.0, longitude: 121.0, speedKmh: -1.0, powerWatts: 1000.0),
            TripTrackPoint(timestamp: 6.0, latitude: 31.0, longitude: 121.0, speedKmh: 20.0, powerWatts: 1000.0),
            TripTrackPoint(timestamp: 8.0, latitude: 31.0, longitude: 121.0, speedKmh: 20.0, powerWatts: 1000.0)
        ]
        let negRep = RidePowerEnergyAnalyzer.analyze(trip: makeTrip(durationSec: 8.0, distanceKm: 0.2, points: negSpeedPts))
        XCTAssertEqual(negRep.power.validPowerDurationSec, 8.0, accuracy: 1e-6)
        XCTAssertEqual(negRep.energy.jointSpeedPowerDurationSec, 4.0, accuracy: 1e-6)
        XCTAssertEqual(negRep.energy.jointSpeedPowerCoverageRatio, 0.5, accuracy: 1e-6)
        XCTAssertEqual(negRep.energy.groupedEnergyUnavailableReason, .insufficientCoverage)
        XCTAssertNil(negRep.energy.movingConsumedWh)
    }

    func testR1B201TrackDerivedEfficiencyAndAhCoverageGatingAndSummaryOverride() {
        // Helper to build a 20s trip with valid power+current for the first `validSec` seconds.
        func makePartialPoints(validSec: Int) -> [TripTrackPoint] {
            var pts: [TripTrackPoint] = []
            for t in stride(from: 0, through: 20, by: 1) {
                let valid = t <= validSec
                pts.append(TripTrackPoint(
                    timestamp: Double(t), latitude: 31.0, longitude: 121.0,
                    speedKmh: 36.0,
                    powerWatts: valid ? 1800.0 : nil,
                    currentA: valid ? -25.0 : nil
                ))
            }
            return pts
        }

        // 1. Track-derived with 80% coverage (< 0.85): ahPerKm, whPerKm, kwhPer100Km, regenEquivalentDistanceKm all nil.
        let cov80Rep = RidePowerEnergyAnalyzer.analyze(
            trip: makeTrip(durationSec: 20.0, distanceKm: 0.5, points: makePartialPoints(validSec: 16))
        )
        XCTAssertEqual(cov80Rep.energy.basis, .trackDerived)
        XCTAssertNil(cov80Rep.energy.ahPerKm, "R1B2-01: track current coverage 0.80 < 0.85 must return nil ahPerKm")
        XCTAssertNil(cov80Rep.energy.whPerKm, "R1B2-01: track power coverage 0.80 < 0.85 must return nil whPerKm")
        XCTAssertNil(cov80Rep.energy.kwhPer100Km)
        XCTAssertNil(cov80Rep.energy.regenEquivalentDistanceKm)
        XCTAssertEqual(cov80Rep.energy.efficiencyUnavailableReason, .insufficientCoverage)

        // 2. Track-derived at exact 85% coverage (17/20 = 0.85 >= 0.85): all efficiency metrics valid.
        let cov85Rep = RidePowerEnergyAnalyzer.analyze(
            trip: makeTrip(durationSec: 20.0, distanceKm: 0.5, points: makePartialPoints(validSec: 17))
        )
        XCTAssertEqual(cov85Rep.energy.basis, .trackDerived)
        XCTAssertEqual(cov85Rep.energy.whPerKm ?? -1, (1800.0 * 17.0 / 3600.0) / 0.5, accuracy: 1e-6)
        XCTAssertEqual(cov85Rep.energy.kwhPer100Km ?? -1, ((1800.0 * 17.0 / 3600.0) / 0.5) * 0.1, accuracy: 1e-6)
        XCTAssertEqual(cov85Rep.energy.ahPerKm ?? -1, (25.0 * 17.0 / 3600.0) / 0.5, accuracy: 1e-6)
        XCTAssertEqual(cov85Rep.energy.regenEquivalentDistanceKm ?? -1, 0.0, accuracy: 1e-6)
        XCTAssertNil(cov85Rep.energy.efficiencyUnavailableReason)

        // 3. Authoritative summary overrides low track coverage (50%): both whPerKm and ahPerKm stay valid.
        let authLowCovRep = RidePowerEnergyAnalyzer.analyze(
            trip: makeTrip(
                durationSec: 20.0, distanceKm: 2.0, points: makePartialPoints(validSec: 10),
                consumedWh: 60.0, regenWh: 10.0, bmsConsumedAhDelta: 0.8
            )
        )
        XCTAssertEqual(authLowCovRep.energy.basis, .authoritativeSummary)
        XCTAssertEqual(authLowCovRep.energy.whPerKm ?? -1, 25.0, accuracy: 1e-6)
        XCTAssertEqual(authLowCovRep.energy.kwhPer100Km ?? -1, 2.5, accuracy: 1e-6)
        XCTAssertEqual(authLowCovRep.energy.ahPerKm ?? -1, 0.4, accuracy: 1e-6)
        XCTAssertNil(authLowCovRep.energy.efficiencyUnavailableReason)

        // 4. Authoritative summary energy without bmsConsumedAhDelta + low track current coverage (50%):
        //    whPerKm valid from summary, ahPerKm nil due to track current coverage < 0.85.
        let mixedRep = RidePowerEnergyAnalyzer.analyze(
            trip: makeTrip(
                durationSec: 20.0, distanceKm: 2.0, points: makePartialPoints(validSec: 10),
                consumedWh: 60.0, regenWh: 10.0, bmsConsumedAhDelta: nil
            )
        )
        XCTAssertEqual(mixedRep.energy.basis, .authoritativeSummary)
        XCTAssertEqual(mixedRep.energy.whPerKm ?? -1, 25.0, accuracy: 1e-6)
        XCTAssertNil(mixedRep.energy.ahPerKm, "R1B2-01: track current fallback still requires >= 0.85 even when summary Wh exists")
    }

    // MARK: - Helpers

    private func assertOptionalEqual(
        _ actual: Double?, _ expected: Double?, accuracy: Double, _ message: String,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        if let exp = expected {
            XCTAssertNotNil(actual, "\(message) expected \(exp) got nil", file: file, line: line)
            if let act = actual {
                XCTAssertEqual(act, exp, accuracy: accuracy, message, file: file, line: line)
            }
        } else {
            XCTAssertNil(actual, "\(message) expected nil got \(String(describing: actual))", file: file, line: line)
        }
    }
}
