// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

import Foundation
import XCTest
@testable import NinebotDashCore

final class OdometerCalibrationTests: XCTestCase {

    private struct TrackSpec: Decodable {
        let startLat: Double
        let startLon: Double
        let stepLatDeg: Double
        let pointCount: Int
        let dtSec: Double
        let speedKmh: Double
    }

    private struct ExpectedOutput: Decodable {
        let isAvailable: Bool
        let unavailableReason: String?
        let credibility: String
        let calibratedVehicleOdoKm: Double?
        let suggestedMultiplier: Double?
        let expectFullTripDiffNil: Bool?
        let pairedRawDeltaVsGpsPercent: Double?
    }

    private struct Scenario: Decodable {
        let name: String
        let currentEffectiveMultiplier: Double
        let recordedSummaryKm: Double
        let tripDurationSec: Double?
        let snapshot: RideTripOdometerSnapshot?
        let gpsTrack: TrackSpec
        let expected: ExpectedOutput
    }

    private struct VectorFile: Decodable {
        let schemaVersion: Int
        let feature: String
        let tolerance: Double
        let scenarios: [Scenario]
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
            .appendingPathComponent("odometer_calibration_vectors.json")
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode(VectorFile.self, from: data)
    }

    private func buildTrack(from spec: TrackSpec) -> [TripTrackPoint] {
        (0..<spec.pointCount).map { i in
            TripTrackPoint(
                timestamp: 1_800_000_000.0 + Double(i) * spec.dtSec,
                latitude: spec.startLat + Double(i) * spec.stepLatDeg,
                longitude: spec.startLon,
                speedKmh: spec.speedKmh
            )
        }
    }

    func testGoldenVectors() throws {
        let vf = try loadVectors()
        let tol = vf.tolerance
        XCTAssertEqual(vf.scenarios.count, 9)

        for sc in vf.scenarios {
            let track = buildTrack(from: sc.gpsTrack)
            let trackDur = (track.last?.timestamp ?? 0) - (track.first?.timestamp ?? 0)
            let effectiveDur = sc.tripDurationSec ?? trackDur
            let summary = CustomTripArchiveSummary(
                id: sc.name,
                startedAt: (track.last?.timestamp ?? 0) - effectiveDur,
                endedAt: track.last?.timestamp ?? 0,
                distanceKm: sc.recordedSummaryKm,
                durationSec: effectiveDur,
                maxSpeedKmh: sc.gpsTrack.speedKmh,
                avgSpeedKmh: sc.gpsTrack.speedKmh,
                peakPowerWatts: 1500,
                peakRegenWatts: 100,
                consumedWh: 150,
                regenWh: 10,
                avgWhPerKm: 30,
                maxCellDeltaMv: 20,
                maxCellTempC: 30,
                maxMosTempC: 36,
                archiveReason: "manual"
            )
            let trip = RecordedTrip(summary: summary, trackPoints: track)
            let actual = OdometerCalibrationAnalyzer.analyze(
                trip: trip,
                snapshot: sc.snapshot,
                currentEffectiveMultiplier: sc.currentEffectiveMultiplier
            )

            XCTAssertEqual(actual.isAvailable, sc.expected.isAvailable, sc.name)
            XCTAssertEqual(actual.unavailableReason?.rawValue, sc.expected.unavailableReason, sc.name)
            XCTAssertEqual(actual.credibility.rawValue, sc.expected.credibility, sc.name)

            if let eCal = sc.expected.calibratedVehicleOdoKm {
                XCTAssertEqual(actual.calibratedVehicleOdoKm ?? -1, eCal, accuracy: tol, sc.name)
            } else {
                XCTAssertNil(actual.calibratedVehicleOdoKm, sc.name)
            }

            if let eSug = sc.expected.suggestedMultiplier {
                XCTAssertEqual(actual.suggestedMultiplier ?? -1, eSug, accuracy: tol, sc.name)
            } else {
                XCTAssertNil(actual.suggestedMultiplier, sc.name)
            }

            if let expectFullNil = sc.expected.expectFullTripDiffNil {
                if expectFullNil {
                    XCTAssertNil(actual.rawDeltaVsGpsKm, "\(sc.name): expected nil full-trip rawDeltaVsGpsKm")
                    XCTAssertNil(actual.rawDeltaVsGpsPercent, "\(sc.name): expected nil full-trip rawDeltaVsGpsPercent")
                } else {
                    XCTAssertNotNil(actual.rawDeltaVsGpsPercent, "\(sc.name): expected non-nil full-trip rawDeltaVsGpsPercent")
                }
            }
            if let eLocalPct = sc.expected.pairedRawDeltaVsGpsPercent {
                XCTAssertEqual(actual.pairedRawDeltaVsGpsPercent ?? -999, eLocalPct, accuracy: 0.1, sc.name)
            }
        }
    }

    func testIndependentGpsDistanceFiltersDriftStationaryAndTunnelGaps() {
        let baseTs: TimeInterval = 1_800_000_000.0
        var pts: [TripTrackPoint] = []

        // 1. Stationary jitter (speed < 2 km/h, jitter ~4 m) -> must NOT accumulate distance
        for i in 0..<5 {
            pts.append(TripTrackPoint(
                timestamp: baseTs + Double(i),
                latitude: 31.2300 + (i % 2 == 0 ? 0.0 : 0.000035),
                longitude: 121.4700,
                speedKmh: 0.5
            ))
        }
        // 2. Clean moving segment (~555 m over 50s -> ~40 km/h)
        for i in 0...25 {
            pts.append(TripTrackPoint(
                timestamp: baseTs + 5.0 + Double(i * 2),
                latitude: 31.2300 + Double(i) * 0.0002,
                longitude: 121.4700,
                speedKmh: 40.0
            ))
        }
        // 3. GPS teleportation spike (+1 km in 1 sec = 3600 km/h) -> rejected as drift
        pts.append(TripTrackPoint(
            timestamp: baseTs + 56.0,
            latitude: 31.2450,
            longitude: 121.4700,
            speedKmh: 40.0
        ))
        // 4. Tunnel gap (dt = 20s > 5s) -> gap counted, not bridged
        pts.append(TripTrackPoint(
            timestamp: baseTs + 76.0,
            latitude: 31.2360,
            longitude: 121.4700,
            speedKmh: 35.0
        ))

        let res = OdometerCalibrationAnalyzer.computeIndependentGpsDistance(trackPoints: pts)
        XCTAssertGreaterThan(res.validDistanceKm, 0.50)
        XCTAssertLessThan(res.validDistanceKm, 0.62) // Spike & tunnel never added
        XCTAssertGreaterThanOrEqual(res.rejectedStationarySegmentCount, 3)
        XCTAssertGreaterThanOrEqual(res.rejectedDriftSegmentCount, 1)
        XCTAssertGreaterThanOrEqual(res.gapCount, 1)
    }

    func testHubPairedOdometerHandlesDisconnectResetJumpAndMidTripChange() {
        let hub = CustomRideSessionHub()
        hub.updateOdometerCalibrationSetting(effectiveMultiplier: 0.96, followsHall: false)

        let wall0: TimeInterval = 1_800_000_000.0
        func tick(t: Double, speed: Double, odo: Double, ble: Bool, lat: Double) {
            let snap = TelemetrySnapshot(
                speedKmh: speed,
                tripDistanceKm: odo,
                telemetrySource: ble ? .vehicleBLE : .gpsIMU,
                bleConnected: ble,
                isSimulated: false,
                vehicleTripDistanceKm: ble ? odo : nil
            )
            let coord = LiveTrackCoordinateSample(
                latitude: lat, longitude: 121.4700, fixUptimeSec: t, sampleTimestampSec: wall0 + t, isValidFix: true
            )
            hub.ingestTelemetry(LiveRideTelemetryInput(
                snapshot: snap,
                monotonicUptimeSec: t,
                wallTimestampSec: wall0 + t,
                isStreaming: true,
                isLiveSession: true,
                ninebotBleConnected: ble,
                rawNinebotTripDistanceKm: ble ? odo : nil,
                coordinateSample: coord
            ))
        }

        // Start riding with clean increments (+0.3 km odo)
        tick(t: 10.0, speed: 30.0, odo: 1.0, ble: true, lat: 31.2300)
        tick(t: 12.0, speed: 30.0, odo: 1.1, ble: true, lat: 31.2302)
        tick(t: 14.0, speed: 30.0, odo: 1.2, ble: true, lat: 31.2304)
        tick(t: 16.0, speed: 30.0, odo: 1.3, ble: true, lat: 31.2306)

        // BLE disconnect & reconnect at a jumped odometer value -> must re-anchor without adding jump
        tick(t: 18.0, speed: 30.0, odo: 1.3, ble: false, lat: 31.2308)
        tick(t: 20.0, speed: 30.0, odo: 5.0, ble: true, lat: 31.2310)
        tick(t: 22.0, speed: 30.0, odo: 5.1, ble: true, lat: 31.2312)

        // Scooter trip odometer reset (5.1 -> 0.0) -> must re-anchor and increment reset count
        tick(t: 24.0, speed: 30.0, odo: 0.0, ble: true, lat: 31.2314)
        tick(t: 26.0, speed: 30.0, odo: 0.1, ble: true, lat: 31.2316)

        // Mid-trip multiplier change -> must set midTripMultiplierChanged = true
        hub.updateOdometerCalibrationSetting(effectiveMultiplier: 0.92, followsHall: false)

        let packet = hub.freezeAndDetachActiveSessionForArchive(at: wall0 + 30.0, reason: "manual", bypassMinimumDistance: true)
        XCTAssertNotNil(packet)
        let snap = hub.consumeFrozenOdometerSnapshot(sessionId: packet!.sessionId)
        XCTAssertNotNil(snap)
        // Consumed once -> second consume returns nil
        XCTAssertNil(hub.consumeFrozenOdometerSnapshot(sessionId: packet!.sessionId))

        XCTAssertEqual(snap!.rawVehicleOdoKm ?? -1, 0.5, accuracy: 1e-4) // 0.3 + 0.1 + 0.1 (jump & reset excluded)
        XCTAssertEqual(snap!.appliedMultiplier, 0.92, accuracy: 1e-4)
        XCTAssertEqual(snap!.bleDisconnectCount, 1)
        XCTAssertEqual(snap!.resetOrJumpCount, 1)
        XCTAssertTrue(snap!.midTripMultiplierChanged)
    }

    // MARK: - Mandatory End-to-End Scenarios 1 ~ 5 (DIST-02 / DIST-03 / DIST-04)

    /// Scenario 1 & 2: 10 Hz telemetry + 1 Hz GPS + 36 km/h continuous 5 km ride with 100m vehicle odo steps,
    /// executed through real `LiveTelemetryScheduler.sampleAndIngest` -> `TelemetrySourceArbiter` -> `CustomRideSessionHub` -> `OdometerCalibrationAnalyzer`.
    func testScenario1And2_TenHzTelemetryOneHzGpsFiveKmAndMultipliers() {
        let hub = CustomRideSessionHub()
        let scheduler = LiveTelemetryScheduler(sessionHub: hub)
        let wall0: TimeInterval = 1_800_000_000.0
        // 36 km/h = 10 m/s -> 500 seconds = 5.00 km; 1 deg lat ≈ 111,195 m -> 10 m ≈ 0.000089932 deg
        let latStepPerSec = 10.0 / 111_195.0
        var lastFixSec = -1
        var currentLat = 31.2300
        var currentFixUptime = 10.0
        var currentFixWall = wall0 + 10.0

        // 500 seconds at 10 Hz = 5001 ticks
        for tickIdx in 0...5000 {
            let t = 10.0 + Double(tickIdx) * 0.1
            let wholeSec = tickIdx / 10
            if wholeSec != lastFixSec {
                lastFixSec = wholeSec
                currentLat = 31.2300 + Double(wholeSec) * latStepPerSec
                currentFixUptime = 10.0 + Double(wholeSec)
                currentFixWall = wall0 + currentFixUptime
            }
            let distKmSoFar = Double(wholeSec) * 0.01 // 10m/s = 0.01 km/s
            let steppedOdoKm = floor(distKmSoFar * 10.0) / 10.0 // 100m step quantization

            var bleTel = VehicleBLETelemetry()
            bleTel.speedKmh = 36.0
            bleTel.lastSpeedUpdatedUptime = t
            bleTel.tripDistanceKm = steppedOdoKm
            bleTel.lastTripDistanceUpdatedUptime = t

            let baseGps = TelemetrySnapshot(
                speedKmh: 36.0,
                tripDistanceKm: distKmSoFar,
                hasGPSFix: true,
                telemetrySource: .gpsIMU,
                isSimulated: false
            )
            let coord = LiveTrackCoordinateSample(
                latitude: currentLat,
                longitude: 121.4700,
                fixUptimeSec: currentFixUptime,
                sampleTimestampSec: currentFixWall,
                isValidFix: true
            )
            scheduler.sampleAndIngest(LiveTelemetryScheduler.RawSampleInput(
                baseGpsSnapshot: baseGps,
                monotonicUptimeSec: t,
                wallTimestampSec: wall0 + t,
                isDemoMode: false,
                isStreaming: true,
                preferNinebotBLE: true,
                ninebotConnected: true,
                ninebotTelemetry: bleTel,
                gpsSpeedValid: true,
                gpsAgeSeconds: t - currentFixUptime,
                coordinateSample: coord,
                onlineNinebotDeviceUUID: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE"
            ))
        }

        let packet = hub.freezeAndDetachActiveSessionForArchive(at: wall0 + 515.0, reason: "manual", bypassMinimumDistance: true)!
        let odoSnap = hub.consumeFrozenOdometerSnapshot(sessionId: packet.sessionId)!

        // Scenario 1 assertions: 10 Hz ticks with 1 Hz GPS must NOT trigger false 360 km/h drift rejection!
        XCTAssertEqual(odoSnap.rawVehicleOdoKm ?? -1, 5.0, accuracy: 0.11)
        XCTAssertEqual(odoSnap.pairedValidOdoKm ?? -1, 5.0, accuracy: 0.11)
        XCTAssertEqual(odoSnap.pairedValidGpsKm ?? -1, 5.0, accuracy: 0.08)

        // Scenario 2 (Round-3 evidence correction #1): verify 1.00, 0.90, 1.15 multipliers via real
        // `hub.updateOdometerCalibrationSetting` -> `LiveTelemetryScheduler` -> archive freeze pipeline.
        for (mult, expectedCal) in [(1.00, 5.00), (0.90, 4.50), (1.15, 5.75)] {
            let runHub = CustomRideSessionHub()
            runHub.updateOdometerCalibrationSetting(effectiveMultiplier: mult, followsHall: false)
            let runScheduler = LiveTelemetryScheduler(sessionHub: runHub)
            var runLastFixSec = -1
            var runLat = 31.2300
            var runFixUp = 10.0
            var runFixWall = wall0 + 10.0
            for tickIdx in 0...5000 {
                let t = 10.0 + Double(tickIdx) * 0.1
                let wholeSec = tickIdx / 10
                if wholeSec != runLastFixSec {
                    runLastFixSec = wholeSec
                    runLat = 31.2300 + Double(wholeSec) * latStepPerSec
                    runFixUp = 10.0 + Double(wholeSec)
                    runFixWall = wall0 + runFixUp
                }
                let distKmSoFar = Double(wholeSec) * 0.01
                let steppedOdoKm = floor(distKmSoFar * 10.0) / 10.0
                var bleTel = VehicleBLETelemetry()
                bleTel.speedKmh = 36.0
                bleTel.lastSpeedUpdatedUptime = t
                bleTel.tripDistanceKm = steppedOdoKm
                bleTel.lastTripDistanceUpdatedUptime = t
                let baseGps = TelemetrySnapshot(
                    speedKmh: 36.0, tripDistanceKm: distKmSoFar,
                    hasGPSFix: true, telemetrySource: .gpsIMU, isSimulated: false
                )
                let coord = LiveTrackCoordinateSample(
                    latitude: runLat, longitude: 121.4700,
                    fixUptimeSec: runFixUp, sampleTimestampSec: runFixWall, isValidFix: true
                )
                runScheduler.sampleAndIngest(LiveTelemetryScheduler.RawSampleInput(
                    baseGpsSnapshot: baseGps, monotonicUptimeSec: t, wallTimestampSec: wall0 + t,
                    isDemoMode: false, isStreaming: true, preferNinebotBLE: true,
                    ninebotConnected: true, ninebotTelemetry: bleTel,
                    gpsSpeedValid: true, gpsAgeSeconds: t - runFixUp, coordinateSample: coord,
                    onlineNinebotDeviceUUID: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE"
                ))
            }
            let runPacket = runHub.freezeAndDetachActiveSessionForArchive(at: wall0 + 515.0, reason: "manual", bypassMinimumDistance: true)!
            let runSnap = runHub.consumeFrozenOdometerSnapshot(sessionId: runPacket.sessionId)!
            let runTrip = RecordedTrip(summary: runPacket.summary, trackPoints: runPacket.tailTrackPoints.map(\.point))
            let rep = OdometerCalibrationAnalyzer.analyze(trip: runTrip, snapshot: runSnap, currentEffectiveMultiplier: mult)
            XCTAssertTrue(rep.isAvailable)
            XCTAssertEqual(rep.appliedMultiplier ?? -1, mult, accuracy: 1e-4)
            XCTAssertEqual(rep.credibility, .high)
            XCTAssertEqual(rep.calibratedVehicleOdoKm ?? -1, expectedCal, accuracy: 0.12)
            XCTAssertEqual(rep.independentGpsKm, 5.0, accuracy: 0.10)
            if mult == 1.00 {
                XCTAssertNil(rep.suggestedMultiplier) // Within 100m quantization error -> no spurious suggestion
            } else {
                XCTAssertNotNil(rep.suggestedMultiplier)
                XCTAssertEqual(rep.suggestedMultiplier ?? -1, 1.0, accuracy: 0.03)
            }
        }
    }

    /// Scenario 3: Low-speed continuous riding (7.2 km/h = 2 m/s), stationary drift, duplicate & out-of-order fixes, tunnel gap & recovery.
    func testScenario3_LowSpeedContinuousStationaryDuplicateOutOfOrderAndTunnel() {
        let hub = CustomRideSessionHub()
        let wall0: TimeInterval = 1_800_000_000.0
        let latStep2m = 2.0 / 111_195.0 // 2.0 m per second (7.2 km/h)

        func feed(t: Double, fixT: Double, lat: Double, speed: Double, odo: Double) {
            let snap = TelemetrySnapshot(
                speedKmh: speed, telemetrySource: .vehicleBLE, bleConnected: true, isSimulated: false, vehicleTripDistanceKm: odo
            )
            let coord = LiveTrackCoordinateSample(latitude: lat, longitude: 121.47, fixUptimeSec: fixT, sampleTimestampSec: wall0 + fixT, isValidFix: true)
            hub.ingestTelemetry(LiveRideTelemetryInput(
                snapshot: snap, monotonicUptimeSec: t, wallTimestampSec: wall0 + t,
                isStreaming: true, isLiveSession: true,
                ninebotBleConnected: true, rawNinebotTripDistanceKm: odo, coordinateSample: coord
            ))
        }

        // 1. Low-speed continuous riding for 60s at 2 m/s -> 120m (must NOT be systematically dropped!)
        for s in 0...60 {
            let t = 10.0 + Double(s)
            feed(t: t, fixT: t, lat: 31.2300 + Double(s) * latStep2m, speed: 7.2, odo: floor(Double(s) * 0.002 * 10.0) / 10.0)
        }
        // 2. Duplicate fix & out-of-order older fix -> must NOT add distance
        feed(t: 70.2, fixT: 70.0, lat: 31.2300 + 60.0 * latStep2m, speed: 7.2, odo: 0.1)
        feed(t: 70.4, fixT: 65.0, lat: 31.2300 + 55.0 * latStep2m, speed: 7.2, odo: 0.1)
        // 3. Stationary jitter (< 2 km/h, 3m oscillation) -> must NOT add distance
        for i in 1...4 {
            let t = 70.0 + Double(i)
            let jitterLat = 31.2300 + 60.0 * latStep2m + (i % 2 == 0 ? 0.0 : 3.0 / 111_195.0)
            feed(t: t, fixT: t, lat: jitterLat, speed: 0.5, odo: 0.1)
        }
        // 4. Tunnel gap (20s jump, +200m far away) -> must NOT bridge across tunnel gap
        let postTunnelLat = 31.2300 + 60.0 * latStep2m + 200.0 / 111_195.0
        feed(t: 95.0, fixT: 95.0, lat: postTunnelLat, speed: 36.0, odo: 0.3)
        // 5. Recovery after tunnel (+50m over 5s) -> starts new paired segment
        for s in 1...5 {
            let t = 95.0 + Double(s)
            feed(t: t, fixT: t, lat: postTunnelLat + Double(s) * (10.0 / 111_195.0), speed: 36.0, odo: 0.3)
        }

        let packet = hub.freezeAndDetachActiveSessionForArchive(at: wall0 + 105.0, reason: "manual", bypassMinimumDistance: true)!
        let odoSnap = hub.consumeFrozenOdometerSnapshot(sessionId: packet.sessionId)!
        // Expected paired GPS ≈ 0.12 km (low-speed) + 0.05 km (post-tunnel) = 0.17 km (tunnel 200m & stationary jitter excluded!)
        XCTAssertGreaterThan(odoSnap.pairedValidGpsKm ?? 0, 0.15)
        XCTAssertLessThan(odoSnap.pairedValidGpsKm ?? 1, 0.20)
        XCTAssertGreaterThanOrEqual(odoSnap.pairedSegmentCount ?? 0, 2)
    }

    /// Scenario 4: BLE online with nil vehicle odo, >45s stale odo, recovery, reset, jump, disconnect/reconnect (never falls back to fused GPS tripDistanceKm).
    func testScenario4_PureNinebotOdoRejectsNilStaleAndFusedGpsFallback() {
        let hub = CustomRideSessionHub()
        let scheduler = LiveTelemetryScheduler(sessionHub: hub)
        let wall0: TimeInterval = 1_800_000_000.0

        // 1. Ninebot BLE connected, but tripDistanceKm is nil while baseGpsSnapshot.tripDistanceKm grows 0 -> 2.0 km
        for i in 0...10 {
            let t = 10.0 + Double(i)
            var ble = VehicleBLETelemetry()
            ble.speedKmh = 30.0
            ble.lastSpeedUpdatedUptime = t
            ble.tripDistanceKm = nil // Missing vehicle odo
            let gpsSnap = TelemetrySnapshot(speedKmh: 30.0, tripDistanceKm: Double(i) * 0.2, hasGPSFix: true, telemetrySource: .gpsIMU, isSimulated: false)
            scheduler.sampleAndIngest(LiveTelemetryScheduler.RawSampleInput(
                baseGpsSnapshot: gpsSnap, monotonicUptimeSec: t, wallTimestampSec: wall0 + t,
                isStreaming: true, ninebotConnected: true, ninebotTelemetry: ble,
                coordinateSample: LiveTrackCoordinateSample(latitude: 31.23 + Double(i) * 0.0001, longitude: 121.47, fixUptimeSec: t, sampleTimestampSec: wall0 + t)
            ))
        }
        // Must have 0.0 vehicle odo (never fell back to fused GPS tripDistanceKm = 2.0 km!)
        XCTAssertEqual(hub.vehicleOdometerCheckDeltaKm, 0.0, accuracy: 1e-6)

        // 2. Stale Ninebot odo (>45s old) -> freshReadings clears it to nil, must NOT accrue
        var staleBle = VehicleBLETelemetry()
        staleBle.speedKmh = 30.0
        staleBle.lastSpeedUpdatedUptime = 70.0
        staleBle.tripDistanceKm = 5.0
        staleBle.lastTripDistanceUpdatedUptime = 20.0 // 50s old > 45s
        scheduler.sampleAndIngest(LiveTelemetryScheduler.RawSampleInput(
            baseGpsSnapshot: TelemetrySnapshot(speedKmh: 30.0, tripDistanceKm: 3.0, hasGPSFix: true, telemetrySource: .gpsIMU, isSimulated: false),
            monotonicUptimeSec: 70.0, wallTimestampSec: wall0 + 70.0,
            isStreaming: true, ninebotConnected: true, ninebotTelemetry: staleBle
        ))
        XCTAssertEqual(hub.vehicleOdometerCheckDeltaKm, 0.0, accuracy: 1e-6)

        // 3. Recovery with fresh odo (5.0 -> 5.2), then reset (0.0), then jump (3.5), then valid (+0.1)
        for (t, odo) in [(72.0, 5.0), (74.0, 5.2), (76.0, 0.0), (78.0, 3.5), (80.0, 3.6)] {
            var ble = VehicleBLETelemetry()
            ble.speedKmh = 30.0
            ble.lastSpeedUpdatedUptime = t
            ble.tripDistanceKm = odo
            ble.lastTripDistanceUpdatedUptime = t
            scheduler.sampleAndIngest(LiveTelemetryScheduler.RawSampleInput(
                baseGpsSnapshot: TelemetrySnapshot(speedKmh: 30.0, hasGPSFix: true, telemetrySource: .gpsIMU, isSimulated: false),
                monotonicUptimeSec: t, wallTimestampSec: wall0 + t,
                isStreaming: true, ninebotConnected: true, ninebotTelemetry: ble
            ))
        }
        // Valid increments: +0.2 (5.0->5.2) + 0.1 (3.5->3.6) = 0.3 km; reset & jump excluded
        XCTAssertEqual(hub.vehicleOdometerCheckDeltaKm, 0.3, accuracy: 1e-4)
    }

    /// Scenario 5: 10 km full trip where first 6 km has NO GPS and last 4 km has clean GPS.
    /// Must report ~40% coverage (NOT 100%), downgrade credibility, suppress full-trip diff & suggestion, and provide local paired diff.
    func testScenario5_PartialGpsCoverageNeverReports100PercentOrHighCredibilityFullDiff() {
        let baseTs: TimeInterval = 1_800_000_000.0
        // 1000s total trip (10 km @ 36 km/h); GPS only exists for last 400s (4 km)
        let latStep = 10.0 / 111_195.0
        let last4KmTrack: [TripTrackPoint] = (0...400).map { s in
            TripTrackPoint(
                timestamp: baseTs + 600.0 + Double(s),
                latitude: 31.2300 + Double(s) * latStep,
                longitude: 121.4700,
                speedKmh: 36.0
            )
        }
        let summary = CustomTripArchiveSummary(
            id: "partial-gps-10km",
            startedAt: baseTs,
            endedAt: baseTs + 1000.0,
            distanceKm: 10.0,
            durationSec: 1000.0,
            maxSpeedKmh: 36.0,
            avgSpeedKmh: 36.0,
            peakPowerWatts: 1500,
            peakRegenWatts: 100,
            consumedWh: 300,
            regenWh: 20,
            avgWhPerKm: 28,
            maxCellDeltaMv: 20,
            maxCellTempC: 30,
            maxMosTempC: 36,
            archiveReason: "manual"
        )
        let trip = RecordedTrip(summary: summary, trackPoints: last4KmTrack)
        let snap = RideTripOdometerSnapshot(
            rawVehicleOdoKm: 10.0,
            appliedMultiplier: 1.0,
            followHallMultiplierAtArchive: true,
            pairedValidOdoKm: 4.2,
            pairedValidGpsKm: 4.0,
            pairedValidDurationSec: 400.0,
            pairedSegmentCount: 1
        )

        let report = OdometerCalibrationAnalyzer.analyze(trip: trip, snapshot: snap, currentEffectiveMultiplier: 1.0)
        XCTAssertTrue(report.isAvailable)
        XCTAssertEqual(report.gpsCoverageRatio, 0.40, accuracy: 0.02)
        XCTAssertEqual(report.pairedCoverageRatio, 0.40, accuracy: 0.02)
        XCTAssertEqual(report.credibility, .low)
        XCTAssertNil(report.rawDeltaVsGpsKm)
        XCTAssertNil(report.rawDeltaVsGpsPercent)
        XCTAssertNil(report.calibratedDeltaVsGpsPercent)
        XCTAssertNil(report.suggestedMultiplier)
        // Local paired diff IS available and accurate (4.2 - 4.0 = +0.2 km / +5%)
        XCTAssertEqual(report.pairedRawDeltaVsGpsKm ?? -99, 0.2, accuracy: 1e-3)
        XCTAssertEqual(report.pairedRawDeltaVsGpsPercent ?? -99, 5.0, accuracy: 0.1)
    }

    // MARK: - Round 4 Mandatory Regression Scenarios 2 ~ 5 (DIST-05 / DIST-06)

    /// Round 4 Scenario 2 (DIST-05 exact counterexample):
    /// 5 km ride @ 36 km/h (500s), 10 Hz telemetry, 1 Hz GPS, 100m odo steps, true multiplier 1.000.
    /// At t=400s odo is 4.0 km; during t=400..450s BLE stays connected but odo stops updating (cached).
    /// At t=450s odo resumes at 4.5 km and finishes at 5.0 km.
    /// MUST NOT inflate paired GPS to ~4.94 km or emit false ~1.098x multiplier suggestion!
    func testRound4_Scenario2_OdometerCacheStall400To450sNeverEmitsFalseSuggestion() {
        let hub = CustomRideSessionHub()
        hub.updateOdometerCalibrationSetting(effectiveMultiplier: 1.0, followsHall: false)
        let scheduler = LiveTelemetryScheduler(sessionHub: hub)
        let wall0: TimeInterval = 1_800_000_000.0
        let latStepPerSec = 10.0 / 111_195.0 // 36 km/h = 10 m/s

        var lastFixSec = -1
        var currentLat = 31.2300
        var currentFixUptime = 10.0
        var currentFixWall = wall0 + 10.0

        var lastRealOdoKm = 0.0
        var lastRealOdoUptime = 10.0

        for tickIdx in 0...5000 {
            let relSec = Double(tickIdx) * 0.1
            let t = 10.0 + relSec
            let wholeSec = tickIdx / 10
            if wholeSec != lastFixSec {
                lastFixSec = wholeSec
                currentLat = 31.2300 + Double(wholeSec) * latStepPerSec
                currentFixUptime = 10.0 + Double(wholeSec)
                currentFixWall = wall0 + currentFixUptime
            }

            let distKmSoFar = Double(wholeSec) * 0.01
            let steppedOdoKm = floor(distKmSoFar * 10.0) / 10.0
            let isStalled = (relSec > 400.0 && relSec < 450.0)
            if !isStalled {
                lastRealOdoKm = steppedOdoKm
                lastRealOdoUptime = t
            }

            var bleTel = VehicleBLETelemetry()
            bleTel.speedKmh = 36.0
            bleTel.lastSpeedUpdatedUptime = t
            bleTel.tripDistanceKm = lastRealOdoKm
            bleTel.lastTripDistanceUpdatedUptime = lastRealOdoUptime

            let baseGps = TelemetrySnapshot(
                speedKmh: 36.0, tripDistanceKm: distKmSoFar,
                hasGPSFix: true, telemetrySource: .gpsIMU, isSimulated: false
            )
            let coord = LiveTrackCoordinateSample(
                latitude: currentLat, longitude: 121.4700,
                fixUptimeSec: currentFixUptime, sampleTimestampSec: currentFixWall, isValidFix: true
            )
            scheduler.sampleAndIngest(LiveTelemetryScheduler.RawSampleInput(
                baseGpsSnapshot: baseGps, monotonicUptimeSec: t, wallTimestampSec: wall0 + t,
                isDemoMode: false, isStreaming: true, preferNinebotBLE: true,
                ninebotConnected: true, ninebotTelemetry: bleTel,
                gpsSpeedValid: true, gpsAgeSeconds: t - currentFixUptime, coordinateSample: coord,
                onlineNinebotDeviceUUID: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE"
            ))
        }

        let packet = hub.freezeAndDetachActiveSessionForArchive(at: wall0 + 515.0, reason: "manual", bypassMinimumDistance: true)!
        let odoSnap = hub.consumeFrozenOdometerSnapshot(sessionId: packet.sessionId)!
        let trip = RecordedTrip(summary: packet.summary, trackPoints: packet.tailTrackPoints.map(\.point))
        let report = OdometerCalibrationAnalyzer.analyze(trip: trip, snapshot: odoSnap, currentEffectiveMultiplier: 1.0)

        // Paired odo and paired GPS must both cover ~4.50 km (0..400s + 450..500s), NEVER 4.50 vs 4.94 km!
        XCTAssertEqual(odoSnap.pairedValidOdoKm ?? -1, 4.50, accuracy: 0.12)
        XCTAssertEqual(odoSnap.pairedValidGpsKm ?? -1, 4.50, accuracy: 0.12)
        let ratio = (odoSnap.pairedValidGpsKm ?? 0) / max(0.01, odoSnap.pairedValidOdoKm ?? 1)
        XCTAssertEqual(ratio, 1.000, accuracy: 0.025, "Stalled cached odo must NOT inflate GPS/Odo ratio to ~1.098")
        XCTAssertNil(report.suggestedMultiplier, "True 1.000x ride with cached odo stall must NOT emit false calibration suggestion")
    }

    /// Round 4 Scenario 3 (DIST-05):
    /// Distinguish (a) repeated cached reads (same odoUpdateUptime -> pending GPS NOT committed),
    /// (b) real same-value new odometer packets (odoUpdateUptime advances -> pending GPS IS committed),
    /// and (c) normal asynchronous 100m step updates.
    func testRound4_Scenario3_RealSameValuePacketVsCachedReadVsAsync100mStep() {
        let wall0: TimeInterval = 1_800_000_000.0
        let latStepPerSec = 10.0 / 111_195.0 // 10 m/s

        // Case A: Cached repeat reads only (odoUpdateUptime stuck at 10.0) -> unconfirmed GPS discarded on archive
        let hubCached = CustomRideSessionHub()
        for s in 0...5 {
            let t = 10.0 + Double(s)
            let snap = TelemetrySnapshot(
                speedKmh: 36.0, tripDistanceKm: 1.0, telemetrySource: .vehicleBLE,
                bleConnected: true, isSimulated: false, vehicleTripDistanceKm: 1.0
            )
            let coord = LiveTrackCoordinateSample(
                latitude: 31.2300 + Double(s) * latStepPerSec, longitude: 121.4700,
                fixUptimeSec: t, sampleTimestampSec: wall0 + t, isValidFix: true
            )
            hubCached.ingestTelemetry(LiveRideTelemetryInput(
                snapshot: snap, monotonicUptimeSec: t, wallTimestampSec: wall0 + t,
                isStreaming: true, isLiveSession: true, ninebotBleConnected: true,
                rawNinebotTripDistanceKm: 1.0, rawNinebotTripDistanceUpdatedUptime: 10.0,
                coordinateSample: coord
            ))
        }
        let pktCached = hubCached.freezeAndDetachActiveSessionForArchive(at: wall0 + 16.0, reason: "manual", bypassMinimumDistance: true)!
        let snapCached = hubCached.consumeFrozenOdometerSnapshot(sessionId: pktCached.sessionId)
        XCTAssertEqual(snapCached?.pairedValidGpsKm ?? 0.0, 0.0, accuracy: 1e-4, "Cached-only reads must never commit pending GPS")

        // Case B: Real same-value packets (odoUpdateUptime advances every second while value remains 1.0, then steps to 1.1 at s=10)
        let hubReal = CustomRideSessionHub()
        for s in 0...10 {
            let t = 10.0 + Double(s)
            let odo = s < 10 ? 1.0 : 1.1
            let snap = TelemetrySnapshot(
                speedKmh: 36.0, tripDistanceKm: odo, telemetrySource: .vehicleBLE,
                bleConnected: true, isSimulated: false, vehicleTripDistanceKm: odo
            )
            let coord = LiveTrackCoordinateSample(
                latitude: 31.2300 + Double(s) * latStepPerSec, longitude: 121.4700,
                fixUptimeSec: t, sampleTimestampSec: wall0 + t, isValidFix: true
            )
            hubReal.ingestTelemetry(LiveRideTelemetryInput(
                snapshot: snap, monotonicUptimeSec: t, wallTimestampSec: wall0 + t,
                isStreaming: true, isLiveSession: true, ninebotBleConnected: true,
                rawNinebotTripDistanceKm: odo, rawNinebotTripDistanceUpdatedUptime: t,
                coordinateSample: coord
            ))
        }
        let pktReal = hubReal.freezeAndDetachActiveSessionForArchive(at: wall0 + 21.0, reason: "manual", bypassMinimumDistance: true)!
        let snapReal = hubReal.consumeFrozenOdometerSnapshot(sessionId: pktReal.sessionId)!
        XCTAssertEqual(snapReal.pairedValidOdoKm ?? -1, 0.10, accuracy: 1e-4)
        XCTAssertEqual(snapReal.pairedValidGpsKm ?? -1, 0.10, accuracy: 0.01)
    }

    /// Round 4 Scenario 4 (DIST-05):
    /// GPS outage, BLE disconnect/recovery, and unclosed pending GPS tail at archive end are all cleanly discarded.
    func testRound4_Scenario4_GpsOutageBleDisconnectAndUnclosedTailDiscarded() {
        let hub = CustomRideSessionHub()
        let wall0: TimeInterval = 1_800_000_000.0
        let latStepPerSec = 10.0 / 111_195.0

        func ingest(t: Double, latIdx: Int, odo: Double?, odoUp: Double?, ble: Bool, validGps: Bool) {
            let snap = TelemetrySnapshot(
                speedKmh: 36.0, tripDistanceKm: odo ?? 0, telemetrySource: ble ? .vehicleBLE : .gpsIMU,
                bleConnected: ble, isSimulated: false, vehicleTripDistanceKm: odo
            )
            let coord = LiveTrackCoordinateSample(
                latitude: 31.2300 + Double(latIdx) * latStepPerSec, longitude: 121.4700,
                fixUptimeSec: t, sampleTimestampSec: wall0 + t, isValidFix: validGps
            )
            hub.ingestTelemetry(LiveRideTelemetryInput(
                snapshot: snap, monotonicUptimeSec: t, wallTimestampSec: wall0 + t,
                isStreaming: true, isLiveSession: true, ninebotBleConnected: ble,
                rawNinebotTripDistanceKm: odo, rawNinebotTripDistanceUpdatedUptime: odoUp,
                coordinateSample: coord
            ))
        }

        // Segment 1: t=10..20s clean 100m paired
        for s in 0...10 {
            ingest(t: 10.0 + Double(s), latIdx: s, odo: s < 10 ? 1.0 : 1.1, odoUp: 10.0 + Double(s), ble: true, validGps: true)
        }
        // GPS outage gap t=21..30s (invalid fix), then BLE disconnect at t=31s
        ingest(t: 25.0, latIdx: 15, odo: 1.1, odoUp: 25.0, ble: true, validGps: false)
        ingest(t: 31.0, latIdx: 21, odo: nil, odoUp: nil, ble: false, validGps: true)
        // Segment 2: BLE recovers at t=35..45s clean 100m paired
        for s in 0...10 {
            ingest(t: 35.0 + Double(s), latIdx: 25 + s, odo: s < 10 ? 2.0 : 2.1, odoUp: 35.0 + Double(s), ble: true, validGps: true)
        }
        // Unclosed tail t=46..50s: GPS moves 50m, but odo stays cached at t=45.0 -> MUST be discarded at archive!
        for s in 1...5 {
            ingest(t: 45.0 + Double(s), latIdx: 35 + s, odo: 2.1, odoUp: 45.0, ble: true, validGps: true)
        }

        let packet = hub.freezeAndDetachActiveSessionForArchive(at: wall0 + 51.0, reason: "manual", bypassMinimumDistance: true)!
        let snap = hub.consumeFrozenOdometerSnapshot(sessionId: packet.sessionId)!
        XCTAssertEqual(snap.pairedValidOdoKm ?? -1, 0.20, accuracy: 1e-4)
        XCTAssertEqual(snap.pairedValidGpsKm ?? -1, 0.20, accuracy: 0.015, "Unclosed 50m tail & outages must NOT inflate paired GPS")
        XCTAssertGreaterThanOrEqual(snap.pairedSegmentCount ?? 0, 2)
    }

    /// Round 4 Scenario 5 (DIST-06):
    /// (a) Full 10 km GPS with odometer valid only for last 4 km (reverse missing) -> hides misleading full-trip -60% diff & suggestion;
    /// (b) Missing pairedValidDurationSec -> never substitutes GPS coverage;
    /// (c) Full 100% GPS + 100% paired coverage -> high credibility & full-trip diff enabled.
    func testRound4_Scenario5_ReverseMissingOdometerMissingPairedDurationAndFullCoverage() {
        let baseTs: TimeInterval = 1_800_000_000.0
        let latStepPerSec = 10.0 / 111_195.0
        let full10KmTrack = (0...1000).map { s in
            TripTrackPoint(
                timestamp: baseTs + Double(s),
                latitude: 31.2300 + Double(s) * latStepPerSec,
                longitude: 121.4700,
                speedKmh: 36.0
            )
        }
        let summary = CustomTripArchiveSummary(
            id: "dist06-reverse", startedAt: baseTs, endedAt: baseTs + 1000.0,
            distanceKm: 10.0, durationSec: 1000.0, maxSpeedKmh: 36, avgSpeedKmh: 36,
            peakPowerWatts: 1500, peakRegenWatts: 100, consumedWh: 300, regenWh: 20,
            avgWhPerKm: 28, maxCellDeltaMv: 20, maxCellTempC: 30, maxMosTempC: 36, archiveReason: "manual"
        )
        let trip = RecordedTrip(summary: summary, trackPoints: full10KmTrack)

        // (a) Reverse missing: 100% GPS (10 km), odometer only valid for last 4 km (40% paired)
        let reverseSnap = RideTripOdometerSnapshot(
            rawVehicleOdoKm: 4.0, appliedMultiplier: 1.0, followHallMultiplierAtArchive: true,
            pairedValidOdoKm: 4.0, pairedValidGpsKm: 4.0, pairedValidDurationSec: 400.0, pairedSegmentCount: 1
        )
        let reverseRep = OdometerCalibrationAnalyzer.analyze(trip: trip, snapshot: reverseSnap, currentEffectiveMultiplier: 1.0)
        XCTAssertTrue(reverseRep.isAvailable)
        XCTAssertGreaterThan(reverseRep.gpsCoverageRatio, 0.95)
        XCTAssertEqual(reverseRep.pairedCoverageRatio, 0.40, accuracy: 0.02)
        XCTAssertEqual(reverseRep.credibility, .low)
        XCTAssertNil(reverseRep.rawDeltaVsGpsKm, "Must NOT report misleading -6 km / -60% full-trip diff when odo coverage is 40%")
        XCTAssertNil(reverseRep.rawDeltaVsGpsPercent)
        XCTAssertNil(reverseRep.calibratedDeltaVsGpsPercent)
        XCTAssertNil(reverseRep.suggestedMultiplier)
        XCTAssertEqual(reverseRep.pairedRawDeltaVsGpsKm ?? -99, 0.0, accuracy: 1e-3)

        // (b) Missing pairedValidDurationSec -> must NOT fall back to GPS coverage
        let noPairSnap = RideTripOdometerSnapshot(
            rawVehicleOdoKm: 10.0, appliedMultiplier: 1.0, followHallMultiplierAtArchive: true,
            pairedValidOdoKm: 0.0, pairedValidGpsKm: 0.0, pairedValidDurationSec: nil, pairedSegmentCount: 0
        )
        let noPairRep = OdometerCalibrationAnalyzer.analyze(trip: trip, snapshot: noPairSnap, currentEffectiveMultiplier: 1.0)
        XCTAssertEqual(noPairRep.pairedCoverageRatio, 0.0, accuracy: 1e-6)
        XCTAssertEqual(noPairRep.credibility, .unavailable)
        XCTAssertNil(noPairRep.rawDeltaVsGpsPercent)
        XCTAssertNil(noPairRep.suggestedMultiplier)

        // (c) Full coverage (100% GPS + 100% paired) -> high credibility & full-trip diff available
        let fullSnap = RideTripOdometerSnapshot(
            rawVehicleOdoKm: 10.0, appliedMultiplier: 1.0, followHallMultiplierAtArchive: true,
            pairedValidOdoKm: 10.0, pairedValidGpsKm: 10.0, pairedValidDurationSec: 1000.0, pairedSegmentCount: 1
        )
        let fullRep = OdometerCalibrationAnalyzer.analyze(trip: trip, snapshot: fullSnap, currentEffectiveMultiplier: 1.0)
        XCTAssertEqual(fullRep.credibility, .high)
        XCTAssertNotNil(fullRep.rawDeltaVsGpsKm)
        XCTAssertNotNil(fullRep.rawDeltaVsGpsPercent)
    }

    // MARK: - Round 5 Mandatory Regression Scenarios 1 ~ 5 (DIST-07 / DIST-08)

    /// Round 5 Scenario 1 (DIST-07 exact counterexample):
    /// 36 km/h 5 km (500s), true multiplier 1.000, 10Hz telemetry, 1Hz GPS, 100m odo step.
    /// t=400s odo=4.0km then stops updating (BLE stays connected); t=401s GPS drops; t=431s GPS recovers;
    /// t=440s odo resumes at 4.4km (< 45s cache timeout), continues to 5.0km.
    /// Must NOT pair 400m odo increment against ~90m GPS increment or emit reverse false multiplier suggestion.
    func testRound5_Scenario1_StaggeredOdoStallAndGpsOutageNeverMisalignsPairedInterval() {
        let hub = CustomRideSessionHub()
        hub.updateOdometerCalibrationSetting(effectiveMultiplier: 1.0, followsHall: false)
        let scheduler = LiveTelemetryScheduler(sessionHub: hub)
        let wall0: TimeInterval = 1_800_000_000.0
        let latStepPerSec = 10.0 / 111_195.0 // 36 km/h = 10 m/s

        var lastFixSec = -1
        var currentLat = 31.2300
        var currentFixUptime = 10.0
        var currentFixWall = wall0 + 10.0

        var lastRealOdoKm = 0.0
        var lastRealOdoUptime = 10.0

        for tickIdx in 0...5000 {
            let relSec = Double(tickIdx) * 0.1
            let t = 10.0 + relSec
            let wholeSec = tickIdx / 10

            let gpsOutage = (relSec >= 401.0 && relSec < 431.0)
            let odoStalled = (relSec > 400.0 && relSec < 440.0)

            if !gpsOutage && wholeSec != lastFixSec {
                lastFixSec = wholeSec
                currentLat = 31.2300 + Double(wholeSec) * latStepPerSec
                currentFixUptime = 10.0 + Double(wholeSec)
                currentFixWall = wall0 + currentFixUptime
            }

            let distKmSoFar = Double(wholeSec) * 0.01
            let steppedOdoKm = floor(distKmSoFar * 10.0) / 10.0
            if !odoStalled {
                lastRealOdoKm = steppedOdoKm
                lastRealOdoUptime = t
            }

            var bleTel = VehicleBLETelemetry()
            bleTel.speedKmh = 36.0
            bleTel.lastSpeedUpdatedUptime = t
            bleTel.tripDistanceKm = lastRealOdoKm
            bleTel.lastTripDistanceUpdatedUptime = lastRealOdoUptime

            let baseGps = TelemetrySnapshot(
                speedKmh: gpsOutage ? 0.0 : 36.0,
                tripDistanceKm: distKmSoFar,
                hasGPSFix: !gpsOutage,
                telemetrySource: .gpsIMU,
                isSimulated: false
            )
            let coord: LiveTrackCoordinateSample? = gpsOutage
                ? LiveTrackCoordinateSample(latitude: currentLat, longitude: 121.4700, fixUptimeSec: currentFixUptime, sampleTimestampSec: currentFixWall, isValidFix: false)
                : LiveTrackCoordinateSample(latitude: currentLat, longitude: 121.4700, fixUptimeSec: currentFixUptime, sampleTimestampSec: currentFixWall, isValidFix: true)

            scheduler.sampleAndIngest(LiveTelemetryScheduler.RawSampleInput(
                baseGpsSnapshot: baseGps,
                monotonicUptimeSec: t,
                wallTimestampSec: wall0 + t,
                isDemoMode: false,
                isStreaming: true,
                preferNinebotBLE: true,
                ninebotConnected: true,
                ninebotTelemetry: bleTel,
                gpsSpeedValid: !gpsOutage,
                gpsAgeSeconds: gpsOutage ? 99.0 : (t - currentFixUptime),
                coordinateSample: coord,
                onlineNinebotDeviceUUID: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE"
            ))
        }

        let packet = hub.freezeAndDetachActiveSessionForArchive(at: wall0 + 515.0, reason: "manual", bypassMinimumDistance: true)!
        let odoSnap = hub.consumeFrozenOdometerSnapshot(sessionId: packet.sessionId)!
        let trip = RecordedTrip(summary: packet.summary, trackPoints: packet.tailTrackPoints.map(\.point))
        let report = OdometerCalibrationAnalyzer.analyze(trip: trip, snapshot: odoSnap, currentEffectiveMultiplier: 1.0)

        // Raw odo still tracks full 5.0 km (independent of paired anchor), while paired odo & GPS both track ~4.60 km (0..400s + 440..500s).
        XCTAssertEqual(odoSnap.rawVehicleOdoKm ?? -1, 5.00, accuracy: 0.12)
        XCTAssertEqual(odoSnap.pairedValidOdoKm ?? -1, 4.60, accuracy: 0.12)
        XCTAssertEqual(odoSnap.pairedValidGpsKm ?? -1, 4.60, accuracy: 0.12)
        let ratio = (odoSnap.pairedValidGpsKm ?? 0) / max(0.01, odoSnap.pairedValidOdoKm ?? 1)
        XCTAssertEqual(ratio, 1.000, accuracy: 0.025, "Staggered odo stall + GPS outage must NEVER misalign paired ratio")
        XCTAssertNil(report.suggestedMultiplier, "True 1.000x ride must NOT emit reverse false multiplier suggestion")
        // Full-trip diff must be hidden because of the outage/multi-segment discontinuity, while local paired diff ≈ 0%
        XCTAssertNil(report.rawDeltaVsGpsPercent)
        XCTAssertEqual(report.pairedRawDeltaVsGpsPercent ?? -99, 0.0, accuracy: 2.5)
    }

    /// Round 5 Scenario 2 (DIST-07):
    /// GPS drops first, odo stalls later, reverse recovery order, plus multiple interleaved outages.
    func testRound5_Scenario2_ReverseOutageAndMultipleInterleavedInterruptions() {
        let hub = CustomRideSessionHub()
        hub.updateOdometerCalibrationSetting(effectiveMultiplier: 1.0, followsHall: false)
        let scheduler = LiveTelemetryScheduler(sessionHub: hub)
        let wall0: TimeInterval = 1_800_000_000.0
        let latStepPerSec = 10.0 / 111_195.0 // 36 km/h = 10 m/s

        var lastFixSec = -1
        var currentLat = 31.2300
        var currentFixUptime = 10.0
        var currentFixWall = wall0 + 10.0
        var lastRealOdoKm = 0.0
        var lastRealOdoUptime = 10.0

        // 500s ride with TWO interleaved interruptions:
        // Outage A (reverse order): GPS drops t=100..140s, odo stalls t=110..130s (odo recovers BEFORE GPS)
        // Outage B (forward order): odo stalls t=300..335s, GPS drops t=305..325s (GPS recovers BEFORE odo)
        for tickIdx in 0...5000 {
            let relSec = Double(tickIdx) * 0.1
            let t = 10.0 + relSec
            let wholeSec = tickIdx / 10

            let gpsOut = (relSec >= 100.0 && relSec < 140.0) || (relSec >= 305.0 && relSec < 325.0)
            let odoStalled = (relSec > 110.0 && relSec < 130.0) || (relSec > 300.0 && relSec < 335.0)

            if !gpsOut && wholeSec != lastFixSec {
                lastFixSec = wholeSec
                currentLat = 31.2300 + Double(wholeSec) * latStepPerSec
                currentFixUptime = 10.0 + Double(wholeSec)
                currentFixWall = wall0 + currentFixUptime
            }

            let distKmSoFar = Double(wholeSec) * 0.01
            let steppedOdoKm = floor(distKmSoFar * 10.0) / 10.0
            if !odoStalled {
                lastRealOdoKm = steppedOdoKm
                lastRealOdoUptime = t
            }

            var bleTel = VehicleBLETelemetry()
            bleTel.speedKmh = 36.0
            bleTel.lastSpeedUpdatedUptime = t
            bleTel.tripDistanceKm = lastRealOdoKm
            bleTel.lastTripDistanceUpdatedUptime = lastRealOdoUptime

            let baseGps = TelemetrySnapshot(
                speedKmh: gpsOut ? 0.0 : 36.0,
                tripDistanceKm: distKmSoFar,
                hasGPSFix: !gpsOut,
                telemetrySource: .gpsIMU,
                isSimulated: false
            )
            let coord = LiveTrackCoordinateSample(
                latitude: currentLat, longitude: 121.4700,
                fixUptimeSec: currentFixUptime, sampleTimestampSec: currentFixWall, isValidFix: !gpsOut
            )

            scheduler.sampleAndIngest(LiveTelemetryScheduler.RawSampleInput(
                baseGpsSnapshot: baseGps,
                monotonicUptimeSec: t,
                wallTimestampSec: wall0 + t,
                isDemoMode: false,
                isStreaming: true,
                preferNinebotBLE: true,
                ninebotConnected: true,
                ninebotTelemetry: bleTel,
                gpsSpeedValid: !gpsOut,
                gpsAgeSeconds: gpsOut ? 99.0 : (t - currentFixUptime),
                coordinateSample: coord,
                onlineNinebotDeviceUUID: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE"
            ))
        }

        let packet = hub.freezeAndDetachActiveSessionForArchive(at: wall0 + 515.0, reason: "manual", bypassMinimumDistance: true)!
        let odoSnap = hub.consumeFrozenOdometerSnapshot(sessionId: packet.sessionId)!
        let trip = RecordedTrip(summary: packet.summary, trackPoints: packet.tailTrackPoints.map(\.point))
        let report = OdometerCalibrationAnalyzer.analyze(trip: trip, snapshot: odoSnap, currentEffectiveMultiplier: 1.0)

        // Active paired windows: [0..100s] (1.0km) + [140..300s] (1.6km) + [335..500s] (1.65km) = 4.25 km
        XCTAssertEqual(odoSnap.pairedValidOdoKm ?? -1, 4.25, accuracy: 0.15)
        XCTAssertEqual(odoSnap.pairedValidGpsKm ?? -1, 4.25, accuracy: 0.15)
        let ratio = (odoSnap.pairedValidGpsKm ?? 0) / max(0.01, odoSnap.pairedValidOdoKm ?? 1)
        XCTAssertEqual(ratio, 1.000, accuracy: 0.03)
        XCTAssertGreaterThanOrEqual(odoSnap.pairedSegmentCount ?? 0, 3)
        XCTAssertNil(report.suggestedMultiplier)
    }

    /// Round 5 Scenario 3 (DIST-07):
    /// Normal asynchronous 100m steps, real same-value packets, and unclosed trip-end tail:
    /// no legitimate paired mileage is lost, and unclosed tail is cleanly excluded.
    func testRound5_Scenario3_Async100mStepsRealSameValuePacketsAndUnclosedEndTail() {
        let hub = CustomRideSessionHub()
        let wall0: TimeInterval = 1_800_000_000.0
        let latStepPerSec = 10.0 / 111_195.0 // 10 m/s

        // 0..30s: GPS arrives on integer seconds (t = 10, 11, ..., 40),
        // real odo packets arrive asynchronously at t + 0.4s (same-value packets every 2s, 100m steps at 10s, 20s, 30s).
        // Then t=41..45s: GPS continues 50m while odo stays cached at t=40.4s (unclosed tail -> discarded at archive).
        var currentOdo = 0.0
        var currentOdoUptime = 10.0
        var currentLat = 31.2300
        var currentFixUptime = 10.0

        for step in 0...350 { // 35.0s at 10Hz
            let relSec = Double(step) * 0.1
            let t = 10.0 + relSec
            let wholeSec = step / 10
            let fracTenths = step % 10

            if fracTenths == 0 {
                currentLat = 31.2300 + Double(wholeSec) * latStepPerSec
                currentFixUptime = t
            }
            // Async real odo packets on .4s offset up to step 304 (30.4s)
            if step <= 304 && fracTenths == 4 && (wholeSec % 2 == 0) {
                currentOdo = floor(Double(wholeSec) * 0.01 * 10.0) / 10.0
                currentOdoUptime = t
            }

            let snap = TelemetrySnapshot(
                speedKmh: 36.0, tripDistanceKm: currentOdo, telemetrySource: .vehicleBLE,
                bleConnected: true, isSimulated: false, vehicleTripDistanceKm: currentOdo
            )
            let coord = LiveTrackCoordinateSample(
                latitude: currentLat, longitude: 121.4700,
                fixUptimeSec: currentFixUptime, sampleTimestampSec: wall0 + currentFixUptime, isValidFix: true
            )
            hub.ingestTelemetry(LiveRideTelemetryInput(
                snapshot: snap, monotonicUptimeSec: t, wallTimestampSec: wall0 + t,
                isStreaming: true, isLiveSession: true,
                ninebotBleConnected: true,
                rawNinebotTripDistanceKm: currentOdo,
                rawNinebotTripDistanceUpdatedUptime: currentOdoUptime,
                coordinateSample: coord
            ))
        }

        let packet = hub.freezeAndDetachActiveSessionForArchive(at: wall0 + 46.0, reason: "manual", bypassMinimumDistance: true)!
        let odoSnap = hub.consumeFrozenOdometerSnapshot(sessionId: packet.sessionId)!
        // 0..30s = 0.30 km odo and ~0.30 km GPS (unclosed 50m tail at 30.4..35.0s must NOT be committed)
        XCTAssertEqual(odoSnap.rawVehicleOdoKm ?? -1, 0.30, accuracy: 1e-4)
        XCTAssertEqual(odoSnap.pairedValidOdoKm ?? -1, 0.30, accuracy: 1e-4)
        XCTAssertEqual(odoSnap.pairedValidGpsKm ?? -1, 0.30, accuracy: 0.02)
        XCTAssertEqual(odoSnap.pairedSegmentCount ?? 0, 1)
    }

    /// Round 5 Scenario 4 (DIST-08 exact counterexample):
    /// Full GPS 5.00 km, valid odo 4.50 km, paired GPS 4.50 km, paired odo 4.50 km, paired coverage 90%, true same-interval diff 0%.
    /// MUST NOT display false -10% full-trip diff; MUST show ~0% local paired diff, and still allow suggestion calculation independently.
    func testRound5_Scenario4_NinetyPercentCoverageIncompleteIntervalHidesFalseMinus10PercentFullDiff() {
        let baseTs: TimeInterval = 1_800_000_000.0
        let latStepPerSec = 10.0 / 111_195.0 // 36 km/h -> 500s = 5.00 km
        let full5KmTrack = (0...500).map { s in
            TripTrackPoint(
                timestamp: baseTs + Double(s),
                latitude: 31.2300 + Double(s) * latStepPerSec,
                longitude: 121.4700,
                speedKmh: 36.0
            )
        }
        let summary = CustomTripArchiveSummary(
            id: "dist08-counterexample", startedAt: baseTs, endedAt: baseTs + 500.0,
            distanceKm: 5.0, durationSec: 500.0, maxSpeedKmh: 36, avgSpeedKmh: 36,
            peakPowerWatts: 1500, peakRegenWatts: 100, consumedWh: 150, regenWh: 10,
            avgWhPerKm: 28, maxCellDeltaMv: 20, maxCellTempC: 30, maxMosTempC: 36, archiveReason: "manual"
        )
        let trip = RecordedTrip(summary: summary, trackPoints: full5KmTrack)

        // Part A: True same-interval diff = 0% (4.50 vs 4.50 km, 90% paired coverage, full GPS 5.00 km)
        let snapZeroDiff = RideTripOdometerSnapshot(
            rawVehicleOdoKm: 4.50, appliedMultiplier: 1.0, followHallMultiplierAtArchive: true,
            pairedValidOdoKm: 4.50, pairedValidGpsKm: 4.50, pairedValidDurationSec: 450.0, pairedSegmentCount: 1
        )
        let repZero = OdometerCalibrationAnalyzer.analyze(trip: trip, snapshot: snapZeroDiff, currentEffectiveMultiplier: 1.0)
        XCTAssertTrue(repZero.isAvailable)
        XCTAssertEqual(repZero.pairedCoverageRatio, 0.90, accuracy: 0.01)
        XCTAssertNil(repZero.rawDeltaVsGpsKm, "Must NOT display false -0.50 km full-trip diff when interval is incomplete")
        XCTAssertNil(repZero.rawDeltaVsGpsPercent, "Must NOT display false -10% full-trip diff")
        XCTAssertNil(repZero.calibratedDeltaVsGpsPercent)
        XCTAssertEqual(repZero.pairedValidOdoKm ?? -1, 4.50, accuracy: 1e-3)
        XCTAssertEqual(repZero.pairedValidGpsKm ?? -1, 4.50, accuracy: 1e-3)
        XCTAssertEqual(repZero.pairedRawDeltaVsGpsPercent ?? -99, 0.0, accuracy: 0.1)
        XCTAssertEqual(repZero.pairedCalibratedDeltaVsGpsPercent ?? -99, 0.0, accuracy: 0.1)
        XCTAssertNil(repZero.suggestedMultiplier)

        // Part B: Same 90% partial interval, but real 10% odo over-reporting (pairedOdo 5.00 vs pairedGps 4.50) ->
        // full-trip diff still hidden, yet suggestion (0.900) MUST still be generated!
        let snapRealBias = RideTripOdometerSnapshot(
            rawVehicleOdoKm: 5.00, appliedMultiplier: 1.0, followHallMultiplierAtArchive: true,
            pairedValidOdoKm: 5.00, pairedValidGpsKm: 4.50, pairedValidDurationSec: 450.0, pairedSegmentCount: 1
        )
        let repBias = OdometerCalibrationAnalyzer.analyze(trip: trip, snapshot: snapRealBias, currentEffectiveMultiplier: 1.0)
        XCTAssertNil(repBias.rawDeltaVsGpsPercent, "Full-trip diff remains hidden due to incomplete interval")
        XCTAssertEqual(repBias.suggestedMultiplier ?? -1, 0.900, accuracy: 0.005, "Partial-missing trip with >=80% coverage & sufficient paired distance MUST still compute suggestion")
    }

    /// Round 5 Scenario 5 (DIST-08):
    /// Verify credibility, local paired diff, full-trip diff, and suggestion gating across
    /// GPS or paired coverage = 0%, 40%, 60%, 79%, 80%, 90%, 100%.
    func testRound5_Scenario5_CoverageMatrixZeroToHundredPercentCredibilityAndGating() {
        let baseTs: TimeInterval = 1_800_000_000.0
        let latStepPerSec = 10.0 / 111_195.0 // 10 m/s -> 500s = 5.00 km
        let full5KmTrack = (0...500).map { s in
            TripTrackPoint(
                timestamp: baseTs + Double(s),
                latitude: 31.2300 + Double(s) * latStepPerSec,
                longitude: 121.4700,
                speedKmh: 36.0
            )
        }
        let summary = CustomTripArchiveSummary(
            id: "dist08-matrix", startedAt: baseTs, endedAt: baseTs + 500.0,
            distanceKm: 5.0, durationSec: 500.0, maxSpeedKmh: 36, avgSpeedKmh: 36,
            peakPowerWatts: 1500, peakRegenWatts: 100, consumedWh: 150, regenWh: 10,
            avgWhPerKm: 28, maxCellDeltaMv: 20, maxCellTempC: 30, maxMosTempC: 36, archiveReason: "manual"
        )
        let trip = RecordedTrip(summary: summary, trackPoints: full5KmTrack)

        struct CaseSpec {
            let covPct: Int
            let expectedCredibility: OdometerCrossCheckCredibility
            let expectLocalDiff: Bool
            let expectFullDiff: Bool
            let expectSuggestion: Bool
        }
        let cases: [CaseSpec] = [
            CaseSpec(covPct: 0,   expectedCredibility: .unavailable, expectLocalDiff: false, expectFullDiff: false, expectSuggestion: false),
            CaseSpec(covPct: 40,  expectedCredibility: .low,         expectLocalDiff: true,  expectFullDiff: false, expectSuggestion: false),
            CaseSpec(covPct: 60,  expectedCredibility: .low,         expectLocalDiff: true,  expectFullDiff: false, expectSuggestion: false),
            CaseSpec(covPct: 79,  expectedCredibility: .low,         expectLocalDiff: true,  expectFullDiff: false, expectSuggestion: false),
            CaseSpec(covPct: 80,  expectedCredibility: .medium,      expectLocalDiff: true,  expectFullDiff: false, expectSuggestion: true),
            CaseSpec(covPct: 90,  expectedCredibility: .high,        expectLocalDiff: true,  expectFullDiff: false, expectSuggestion: true),
            CaseSpec(covPct: 100, expectedCredibility: .high,        expectLocalDiff: true,  expectFullDiff: true,  expectSuggestion: true)
        ]

        for c in cases {
            let ratio = Double(c.covPct) / 100.0
            let pairedGpsKm = 5.0 * ratio
            let pairedOdoKm = pairedGpsKm * 1.10 // 10% odo over-report -> suggested ≈ 0.909
            let rawOdoKm = c.covPct == 0 ? 5.0 : pairedOdoKm
            let snap = RideTripOdometerSnapshot(
                rawVehicleOdoKm: rawOdoKm,
                appliedMultiplier: 1.0,
                followHallMultiplierAtArchive: true,
                pairedValidOdoKm: c.covPct == 0 ? 0.0 : pairedOdoKm,
                pairedValidGpsKm: c.covPct == 0 ? 0.0 : pairedGpsKm,
                pairedValidDurationSec: c.covPct == 0 ? 0.0 : 500.0 * ratio,
                pairedSegmentCount: 1
            )
            let rep = OdometerCalibrationAnalyzer.analyze(trip: trip, snapshot: snap, currentEffectiveMultiplier: 1.0)
            XCTAssertEqual(rep.credibility, c.expectedCredibility, "Paired coverage \(c.covPct)% credibility mismatch")
            if c.covPct > 0 && c.covPct < 80 {
                XCTAssertTrue(rep.suggestionSkipReason?.contains("同时有效") == true)
            }
            XCTAssertEqual(rep.pairedRawDeltaVsGpsPercent != nil, c.expectLocalDiff, "Paired coverage \(c.covPct)% local diff mismatch")
            XCTAssertEqual(rep.rawDeltaVsGpsPercent != nil, c.expectFullDiff, "Paired coverage \(c.covPct)% full diff mismatch")
            XCTAssertEqual(rep.suggestedMultiplier != nil, c.expectSuggestion, "Paired coverage \(c.covPct)% suggestion mismatch")
            if c.expectSuggestion {
                XCTAssertEqual(rep.suggestedMultiplier ?? -1, 1.0 / 1.10, accuracy: 0.01, "Paired coverage \(c.covPct)% suggested multiplier")
            }
        }
    }

    // MARK: - Round 6 Mandatory Regression Scenarios 5–8 (DIST-09 & DIST-10)

    /// Round 6 Scenario 5 (DIST-09):
    /// Closed paired odo = 3.00km, paired GPS = 3.00km, pendingPairedDurationSec = 0.
    /// GPS stalls (still within 5s cache window); 4s later a real odometer packet adds +0.10km
    /// with the SAME stale GPS timestamp, followed immediately by archive.
    /// Result MUST NOT commit the one-sided +0.10km into `pairedValidOdoKm` (must stay 3.00 vs 3.00),
    /// while preserving `rawVehicleOdoKm == 3.10`.
    func testRound6_Scenario05_GpsStallWithin5sCacheWindowNeverCommitsOneSidedOdometerStep() {
        let hub = CustomRideSessionHub(config: CustomRideSessionConfig(
            minimumArchiveDistanceKm: 0.1
        ))
        let baseWall: TimeInterval = 1_800_100_000.0
        let baseLat = 31.2300
        let baseLon = 121.4700
        let degLatPerMeter = 1.0 / 111_195.0

        // Ride 300s at 36 km/h (10 m/s) -> 3.00 km cleanly closed paired segment.
        for sec in 0...300 {
            let t = Double(sec)
            let distMeters = t * 10.0
            let odoKm = floor(distMeters / 100.0) * 0.1
            let snap = TelemetrySnapshot(
                speedKmh: 36.0,
                tripDistanceKm: odoKm,
                hasGPSFix: true,
                telemetrySource: .vehicleBLE,
                isSimulated: false
            )
            let coord = LiveTrackCoordinateSample(
                latitude: baseLat + distMeters * degLatPerMeter,
                longitude: baseLon,
                altitudeMeters: 10.0,
                fixUptimeSec: t,
                sampleTimestampSec: baseWall + t,
                isValidFix: true
            )
            hub.ingestTelemetry(LiveRideTelemetryInput(
                snapshot: snap,
                monotonicUptimeSec: t,
                wallTimestampSec: baseWall + t,
                ninebotBleConnected: true,
                rawNinebotTripDistanceKm: odoKm,
                rawNinebotTripDistanceUpdatedUptime: t,
                coordinateSample: coord
            ))
        }

        // Now GPS freezes at fix t=300s (still inside 5s cache window at t=304s).
        // At t=304s a real new odometer packet arrives with +0.10 km (3.10 km), then archive immediately.
        let frozenCoord = LiveTrackCoordinateSample(
            latitude: baseLat + 3000.0 * degLatPerMeter,
            longitude: baseLon,
            altitudeMeters: 10.0,
            fixUptimeSec: 300.0,
            sampleTimestampSec: baseWall + 300.0,
            isValidFix: true
        )
        hub.ingestTelemetry(LiveRideTelemetryInput(
            snapshot: TelemetrySnapshot(
                speedKmh: 36.0,
                tripDistanceKm: 3.10,
                hasGPSFix: true,
                telemetrySource: .vehicleBLE,
                isSimulated: false
            ),
            monotonicUptimeSec: 304.0,
            wallTimestampSec: baseWall + 304.0,
            ninebotBleConnected: true,
            rawNinebotTripDistanceKm: 3.10,
            rawNinebotTripDistanceUpdatedUptime: 304.0,
            coordinateSample: frozenCoord
        ))

        let packet = hub.freezeAndDetachActiveSessionForArchive(at: baseWall + 304.1, reason: "manual")
        XCTAssertNotNil(packet)
        let sid = packet!.sessionId
        let snap = hub.consumeFrozenOdometerSnapshot(sessionId: sid)
        XCTAssertNotNil(snap)
        XCTAssertEqual(snap?.rawVehicleOdoKm ?? -1, 3.10, accuracy: 0.001, "Raw odometer must retain real +0.10 km")
        XCTAssertEqual(snap?.pairedValidOdoKm ?? -1, 3.00, accuracy: 0.001, "One-sided odometer step during GPS stall MUST NOT be committed to pairedValidOdoKm")
        XCTAssertEqual(snap?.pairedValidGpsKm ?? -1, 3.00, accuracy: 0.02, "Paired GPS remains 3.00 km")
        XCTAssertEqual(snap?.hasUnclosedTailInterval, true, "Unclosed staged odometer tail must be recorded")
    }

    /// Round 6 Scenario 6 (DIST-09):
    /// Verifies duplicate GPS, out-of-order GPS, subsequent GPS recovery, and normal async 100m steps:
    /// neither over-counts on stalled/out-of-order GPS nor under-counts when GPS resumes normally.
    func testRound6_Scenario06_DuplicateOutOfOrderGpsAndRecoveryPreserveExactAsyncSteps() {
        let hub = CustomRideSessionHub(config: CustomRideSessionConfig(
            minimumArchiveDistanceKm: 0.1
        ))
        let baseWall: TimeInterval = 1_800_200_000.0
        let baseLat = 31.2300
        let baseLon = 121.4700
        let degLatPerMeter = 1.0 / 111_195.0

        // 1. Normal async ride: 0..20s @ 36km/h (10m/s, 1Hz GPS, 100m odo step at t=10.2s and t=20.2s)
        for sec in 0...20 {
            let t = Double(sec)
            let distMeters = t * 10.0
            let odoKm = floor(distMeters / 100.0) * 0.1
            let coord = LiveTrackCoordinateSample(
                latitude: baseLat + distMeters * degLatPerMeter,
                longitude: baseLon,
                altitudeMeters: 10.0,
                fixUptimeSec: t,
                sampleTimestampSec: baseWall + t,
                isValidFix: true
            )
            // GPS arrives at integer second with cached odo
            hub.ingestTelemetry(LiveRideTelemetryInput(
                snapshot: TelemetrySnapshot(speedKmh: 36.0, tripDistanceKm: odoKm, hasGPSFix: true, telemetrySource: .vehicleBLE, isSimulated: false),
                monotonicUptimeSec: t,
                wallTimestampSec: baseWall + t,
                ninebotBleConnected: true,
                rawNinebotTripDistanceKm: sec == 0 ? 0.0 : floor(Double(sec - 1) * 10.0 / 100.0) * 0.1,
                rawNinebotTripDistanceUpdatedUptime: sec == 0 ? 0.0 : Double(sec - 1) + 0.2,
                coordinateSample: coord
            ))
            // Real odo arrives 0.2s later with duplicate GPS
            if sec > 0 {
                hub.ingestTelemetry(LiveRideTelemetryInput(
                    snapshot: TelemetrySnapshot(speedKmh: 36.0, tripDistanceKm: odoKm, hasGPSFix: true, telemetrySource: .vehicleBLE, isSimulated: false),
                    monotonicUptimeSec: t + 0.2,
                    wallTimestampSec: baseWall + t + 0.2,
                    ninebotBleConnected: true,
                    rawNinebotTripDistanceKm: odoKm,
                    rawNinebotTripDistanceUpdatedUptime: t + 0.2,
                    coordinateSample: coord
                ))
            }
        }

        // 2. Out-of-order older GPS fix (t=18.0s) arrives at t=21.0s with new odo +0.10km (0.30km) while pendingPairedDurationSec==0 -> MUST NOT commit!
        let olderCoord = LiveTrackCoordinateSample(
            latitude: baseLat + 180.0 * degLatPerMeter,
            longitude: baseLon,
            altitudeMeters: 10.0,
            fixUptimeSec: 18.0,
            sampleTimestampSec: baseWall + 18.0,
            isValidFix: true
        )
        hub.ingestTelemetry(LiveRideTelemetryInput(
            snapshot: TelemetrySnapshot(speedKmh: 36.0, tripDistanceKm: 0.30, hasGPSFix: true, telemetrySource: .vehicleBLE, isSimulated: false),
            monotonicUptimeSec: 21.0,
            wallTimestampSec: baseWall + 21.0,
            ninebotBleConnected: true,
            rawNinebotTripDistanceKm: 0.30,
            rawNinebotTripDistanceUpdatedUptime: 21.0,
            coordinateSample: olderCoord
        ))

        // 3. Subsequent valid independent GPS fixes recover at t=22..30s (within 5s of t=20s),
        //    and real odometer confirms right endpoint at t=30.0s -> staged 0.10km is cleanly folded in with 20..30s GPS!
        for sec in 22...30 {
            let t = Double(sec)
            let distMeters = t * 10.0
            let coord = LiveTrackCoordinateSample(
                latitude: baseLat + distMeters * degLatPerMeter,
                longitude: baseLon,
                altitudeMeters: 10.0,
                fixUptimeSec: t,
                sampleTimestampSec: baseWall + t,
                isValidFix: true
            )
            hub.ingestTelemetry(LiveRideTelemetryInput(
                snapshot: TelemetrySnapshot(speedKmh: 36.0, tripDistanceKm: 0.30, hasGPSFix: true, telemetrySource: .vehicleBLE, isSimulated: false),
                monotonicUptimeSec: t,
                wallTimestampSec: baseWall + t,
                ninebotBleConnected: true,
                rawNinebotTripDistanceKm: 0.30,
                rawNinebotTripDistanceUpdatedUptime: sec == 30 ? 30.0 : 21.0,
                coordinateSample: coord
            ))
        }

        let packet = hub.freezeAndDetachActiveSessionForArchive(at: baseWall + 30.5, reason: "manual")
        let snap = hub.consumeFrozenOdometerSnapshot(sessionId: packet!.sessionId)
        XCTAssertEqual(snap?.rawVehicleOdoKm ?? -1, 0.30, accuracy: 0.001)
        XCTAssertEqual(snap?.pairedValidOdoKm ?? -1, 0.30, accuracy: 0.001, "Staged step must close cleanly once GPS recovers")
        XCTAssertEqual(snap?.pairedValidGpsKm ?? -1, 0.30, accuracy: 0.015, "Paired GPS must match full 30s interval")
    }

    /// Round 6 Scenario 7 (DIST-10):
    /// 5.00 km GPS / 4.90 km raw odo / 4.90 km paired odo / 4.90 km paired GPS / 98% coverage
    /// (last 10s odometer stall while BLE remains connected until archive).
    /// MUST NOT show false `-2.0%` full-trip diff (`rawDeltaVsGpsPercent == nil`),
    /// and MUST show ~0% local same-interval diff (4.90 km vs 4.90 km).
    func testRound6_Scenario07_Last10sOdoStall98PctCoverageNeverShowsFalseMinus2PctFullDiff() {
        let hub = CustomRideSessionHub(config: CustomRideSessionConfig(
            minimumArchiveDistanceKm: 0.1
        ))
        let baseWall: TimeInterval = 1_800_300_000.0
        let baseLat = 31.2300
        let baseLon = 121.4700
        let degLatPerMeter = 1.0 / 111_195.0

        var track: [TripTrackPoint] = []
        for sec in 0...500 {
            let t = Double(sec)
            let distMeters = t * 10.0
            let lat = baseLat + distMeters * degLatPerMeter
            track.append(TripTrackPoint(timestamp: baseWall + t, latitude: lat, longitude: baseLon, speedKmh: 36.0))
            // Last 10s (t=491..500): odometer stops updating at 4.90 km while BLE remains connected
            let stalled = sec > 490
            let odoKm = stalled ? 4.90 : floor(distMeters / 100.0) * 0.1
            let odoUpd = stalled ? 490.0 : t
            let coord = LiveTrackCoordinateSample(
                latitude: lat,
                longitude: baseLon,
                altitudeMeters: 10.0,
                fixUptimeSec: t,
                sampleTimestampSec: baseWall + t,
                isValidFix: true
            )
            hub.ingestTelemetry(LiveRideTelemetryInput(
                snapshot: TelemetrySnapshot(speedKmh: 36.0, tripDistanceKm: odoKm, hasGPSFix: true, telemetrySource: .vehicleBLE, isSimulated: false),
                monotonicUptimeSec: t,
                wallTimestampSec: baseWall + t,
                ninebotBleConnected: true,
                rawNinebotTripDistanceKm: odoKm,
                rawNinebotTripDistanceUpdatedUptime: odoUpd,
                coordinateSample: coord
            ))
        }

        let packet = hub.freezeAndDetachActiveSessionForArchive(at: baseWall + 500.1, reason: "manual")!
        let snap = hub.consumeFrozenOdometerSnapshot(sessionId: packet.sessionId)!
        XCTAssertEqual(snap.hasUnclosedTailInterval, true)
        XCTAssertEqual(snap.rawVehicleOdoKm ?? -1, 4.90, accuracy: 0.001)
        XCTAssertEqual(snap.pairedValidOdoKm ?? -1, 4.90, accuracy: 0.001)
        XCTAssertEqual(snap.pairedValidGpsKm ?? -1, 4.90, accuracy: 0.02)

        let trip = RecordedTrip(summary: packet.summary, trackPoints: track)
        let rep = OdometerCalibrationAnalyzer.analyze(trip: trip, snapshot: snap, currentEffectiveMultiplier: 1.0)
        XCTAssertTrue(rep.isAvailable)
        XCTAssertEqual(rep.credibility, OdometerCrossCheckCredibility.high)
        XCTAssertNil(rep.rawDeltaVsGpsKm, "98% coverage with 10s tail stall MUST NOT display false -2% full-trip diff")
        XCTAssertNil(rep.rawDeltaVsGpsPercent, "98% coverage with 10s tail stall MUST NOT display false -2% full-trip diff")
        XCTAssertEqual(rep.pairedRawDeltaVsGpsPercent ?? -99, 0.0, accuracy: 0.5, "Local paired diff must be ~0%")
        XCTAssertNil(rep.suggestedMultiplier, "True 1.000 ratio must not emit false multiplier suggestion")
    }

    /// Round 6 Scenario 8 (DIST-10):
    /// Verifies leading unpaired gap, unclosed tail gap, normal async 1s sampling, and complete trip
    /// keep interval completeness, credibility, and multiplier suggestion cleanly decoupled.
    func testRound6_Scenario08_LeadingTailAsyncAndCompleteTripDecoupleCompletenessCredibilityAndSuggestion() {
        let baseTs: TimeInterval = 1_800_400_000.0
        let degLatPerMeter = 1.0 / 111_195.0
        let track: [TripTrackPoint] = (0...500).map { i in
            TripTrackPoint(timestamp: baseTs + Double(i), latitude: 31.23 + Double(i) * 10.0 * degLatPerMeter, longitude: 121.47, speedKmh: 36.0)
        }
        let summary = CustomTripArchiveSummary(
            id: "r6-s8", startedAt: baseTs, endedAt: baseTs + 500, distanceKm: 5.0, durationSec: 500,
            maxSpeedKmh: 36, avgSpeedKmh: 36, peakPowerWatts: 1200, peakRegenWatts: 0,
            consumedWh: 150, regenWh: 0, avgWhPerKm: 30, maxCellDeltaMv: 10, maxCellTempC: 28, maxMosTempC: 32, archiveReason: "manual"
        )
        let trip = RecordedTrip(summary: summary, trackPoints: track)

        // 1. Leading unpaired gap (still 96% paired, true multiplier 0.909) -> NO full-trip diff, YES suggestion & high credibility
        let leadingGapSnap = RideTripOdometerSnapshot(
            rawVehicleOdoKm: 5.28, appliedMultiplier: 1.0, followHallMultiplierAtArchive: true,
            pairedValidOdoKm: 5.28, pairedValidGpsKm: 4.80, pairedValidDurationSec: 480.0,
            pairedSegmentCount: 1, hasLeadingUnpairedInterval: true, hasUnclosedTailInterval: false, pairedIntervalDisruptionCount: 0
        )
        let rLead = OdometerCalibrationAnalyzer.analyze(trip: trip, snapshot: leadingGapSnap, currentEffectiveMultiplier: 1.0)
        XCTAssertNil(rLead.rawDeltaVsGpsPercent, "Leading gap must suppress full-trip diff")
        XCTAssertEqual(rLead.credibility, .high)
        XCTAssertNotNil(rLead.suggestedMultiplier, "Suggestion remains available when paired distance & coverage meet threshold")
        XCTAssertEqual(rLead.suggestedMultiplier ?? -1, 4.80 / 5.28, accuracy: 0.01)

        // 2. Unclosed tail gap (98% paired, true multiplier 0.909) -> NO full-trip diff, YES suggestion
        let tailGapSnap = RideTripOdometerSnapshot(
            rawVehicleOdoKm: 5.39, appliedMultiplier: 1.0, followHallMultiplierAtArchive: true,
            pairedValidOdoKm: 5.39, pairedValidGpsKm: 4.90, pairedValidDurationSec: 490.0,
            pairedSegmentCount: 1, hasLeadingUnpairedInterval: false, hasUnclosedTailInterval: true, pairedIntervalDisruptionCount: 0,
            unclosedTailGpsKm: 0.10, unclosedTailDurationSec: 10.0
        )
        let rTail = OdometerCalibrationAnalyzer.analyze(trip: trip, snapshot: tailGapSnap, currentEffectiveMultiplier: 1.0)
        XCTAssertNil(rTail.rawDeltaVsGpsPercent, "Unclosed tail gap must suppress full-trip diff")
        XCTAssertEqual(rTail.credibility, .high)
        XCTAssertNotNil(rTail.suggestedMultiplier)

        // 3. Normal async 1s boundary (pairedGps = 4.99km vs gps = 5.00km, 1s async) -> YES full-trip diff & YES suggestion
        let normalAsyncSnap = RideTripOdometerSnapshot(
            rawVehicleOdoKm: 5.50, appliedMultiplier: 1.0, followHallMultiplierAtArchive: true,
            pairedValidOdoKm: 5.50, pairedValidGpsKm: 4.99, pairedValidDurationSec: 499.0,
            pairedSegmentCount: 1, hasLeadingUnpairedInterval: false, hasUnclosedTailInterval: false, pairedIntervalDisruptionCount: 0
        )
        let rAsync = OdometerCalibrationAnalyzer.analyze(trip: trip, snapshot: normalAsyncSnap, currentEffectiveMultiplier: 1.0)
        XCTAssertNotNil(rAsync.rawDeltaVsGpsPercent, "Normal 1s async boundary must still allow full-trip diff")
        XCTAssertEqual(rAsync.credibility, .high)
        XCTAssertNotNil(rAsync.suggestedMultiplier)

        // 4. Complete 100% trip within 100m quantization band (rawOdo=5.00, pairedOdo=5.00, gps=5.00, pairedGps=5.00) -> YES full-trip diff, NO false suggestion
        let completeQuantSnap = RideTripOdometerSnapshot(
            rawVehicleOdoKm: 5.00, appliedMultiplier: 1.0, followHallMultiplierAtArchive: true,
            pairedValidOdoKm: 5.00, pairedValidGpsKm: 5.00, pairedValidDurationSec: 500.0,
            pairedSegmentCount: 1, hasLeadingUnpairedInterval: false, hasUnclosedTailInterval: false, pairedIntervalDisruptionCount: 0
        )
        let rComplete = OdometerCalibrationAnalyzer.analyze(trip: trip, snapshot: completeQuantSnap, currentEffectiveMultiplier: 1.0)
        XCTAssertNotNil(rComplete.rawDeltaVsGpsPercent, "Complete interval must allow full-trip diff")
        XCTAssertEqual(rComplete.credibility, .high)
        XCTAssertNil(rComplete.suggestedMultiplier, "True 1.000 within 100m quantization band -> no false suggestion")
    }

    // MARK: - Round 7 Mandatory Regressions (DIST-11)

    /// Round 7 Scenario 5 (DIST-11):
    /// Mandatory 90 km/h (25 m/s) counterexample:
    /// t=120s: closed paired 3.000 km / 3.000 km.
    /// t=121s: GPS advances 25 m (3.025 km), odo cached 3.00 km -> pendingPairedDurationSec = 1s.
    /// t=122-123s: GPS stalls (still inside 5s cache window).
    /// t=124s: real odo packet arrives at 3.10 km (GPS still at t=121s, monotonic lag = 3.0s > 1.2s).
    /// t=124.1s: archive immediately with no further GPS fix.
    /// MUST NOT commit misaligned 3.100 km odo against 3.025 km GPS!
    func testRound7_Scenario05_90KmhStalledGpsWith25mPendingNeverPairsWith100mOdoStepOnArchive() {
        let hub = CustomRideSessionHub(config: CustomRideSessionConfig(
            minimumArchiveDistanceKm: 0.1
        ))
        let baseWall: TimeInterval = 1_700_600_000
        let baseLat = 31.2300
        let baseLon = 121.4700
        let mPerDegLat = 111_195.0
        let speedKmh = 90.0
        let speedMps = 25.0 // 90 km/h = 25 m/s

        // Cruise 0..120s at 25 m/s -> 3.000 km closed on both sides (each 4s = 100m step)
        var lastOdoKm = 100.0
        var lastOdoUpd: TimeInterval = 0.0
        for sec in 0...120 {
            let t = Double(sec)
            let distM = t * speedMps
            if sec > 0 && sec % 4 == 0 {
                lastOdoKm += 0.1
                lastOdoUpd = t
            }
            let gps = LiveTrackCoordinateSample(
                latitude: baseLat + distM / mPerDegLat,
                longitude: baseLon,
                altitudeMeters: 10,
                fixUptimeSec: t,
                sampleTimestampSec: baseWall + t,
                isValidFix: true
            )
            let snap = TelemetrySnapshot(
                speedKmh: speedKmh,
                tripDistanceKm: lastOdoKm - 100.0,
                hasGPSFix: true,
                telemetrySource: .vehicleBLE,
                isSimulated: false
            )
            hub.ingestTelemetry(LiveRideTelemetryInput(
                snapshot: snap,
                monotonicUptimeSec: t,
                wallTimestampSec: baseWall + t,
                ninebotBleConnected: true,
                rawNinebotTripDistanceKm: lastOdoKm,
                rawNinebotTripDistanceUpdatedUptime: lastOdoUpd,
                coordinateSample: gps
            ))
        }

        // t=121s: GPS advances +25m (3.025 km), odo remains cached at 103.0 km -> pendingPairedDurationSec = 1s
        let gps121 = LiveTrackCoordinateSample(
            latitude: baseLat + (121.0 * speedMps) / mPerDegLat,
            longitude: baseLon,
            altitudeMeters: 10,
            fixUptimeSec: 121.0,
            sampleTimestampSec: baseWall + 121.0,
            isValidFix: true
        )
        hub.ingestTelemetry(LiveRideTelemetryInput(
            snapshot: TelemetrySnapshot(speedKmh: speedKmh, tripDistanceKm: 3.00, hasGPSFix: true, telemetrySource: .vehicleBLE, isSimulated: false),
            monotonicUptimeSec: 121.0,
            wallTimestampSec: baseWall + 121.0,
            ninebotBleConnected: true,
            rawNinebotTripDistanceKm: lastOdoKm,
            rawNinebotTripDistanceUpdatedUptime: lastOdoUpd,
            coordinateSample: gps121
        ))

        // t=122s, 123s: GPS stalls at t=121s; t=124s: real odo packet arrives at 103.1 km (GPS lag = 3.0s > 1.2s)
        for t in [122.0, 123.0, 124.0] {
            if t == 124.0 {
                lastOdoKm += 0.1
                lastOdoUpd = t
            }
            hub.ingestTelemetry(LiveRideTelemetryInput(
                snapshot: TelemetrySnapshot(speedKmh: speedKmh, tripDistanceKm: lastOdoKm - 100.0, hasGPSFix: true, telemetrySource: .vehicleBLE, isSimulated: false),
                monotonicUptimeSec: t,
                wallTimestampSec: baseWall + t,
                ninebotBleConnected: true,
                rawNinebotTripDistanceKm: lastOdoKm,
                rawNinebotTripDistanceUpdatedUptime: lastOdoUpd,
                coordinateSample: gps121
            ))
        }

        // t=124.1s: archive immediately with no further GPS fix
        let packet = try! XCTUnwrap(hub.freezeAndDetachActiveSessionForArchive(at: baseWall + 124.1, reason: "manual"))
        let odoSnap = try! XCTUnwrap(hub.consumeFrozenOdometerSnapshot(sessionId: packet.sessionId))

        // Raw odometer preserves real 3.10 km; paired odometer MUST remain 3.00 km (NOT 3.10 km against 3.025 km GPS)
        XCTAssertEqual(odoSnap.rawVehicleOdoKm ?? 0, 3.10, accuracy: 0.005)
        XCTAssertEqual(odoSnap.pairedValidOdoKm ?? 0, 3.00, accuracy: 0.005, "Stalled GPS (3s lag) must NOT close 100m odo step against 25m pending GPS")
        XCTAssertEqual(odoSnap.pairedValidGpsKm ?? 0, 3.00, accuracy: 0.02)
        XCTAssertEqual(odoSnap.hasUnclosedTailInterval, true)
    }

    /// Round 7 Scenario 6 (DIST-11):
    /// Verifies async phase offsets (0.1s, 0.4s, 0.9s pass; 1.5s, 3.0s, 4.0s defer),
    /// out-of-order GPS rejection, staged odometer closure upon subsequent GPS recovery,
    /// and discarding unclosed tail on outage.
    func testRound7_Scenario06_AsyncPhasesOutOfOrderGpsAndStagedOdoRecoveryClosure() {
        let baseWall: TimeInterval = 1_700_610_000
        let baseLat = 31.2300
        let baseLon = 121.4700
        let mPerDegLat = 111_195.0

        func runPhaseProbe(gpsLagSec: TimeInterval, recoverAfterStep: Bool, injectOutOfOrderGps: Bool = false) -> RideTripOdometerSnapshot {
            let hub = CustomRideSessionHub(config: CustomRideSessionConfig(
                minimumArchiveDistanceKm: 0.1
            ))
            var odo = 10.0
            var odoUpd: TimeInterval = 0.0
            for sec in 0...100 {
                let t = Double(sec)
                if sec > 0 && sec % 10 == 0 {
                    odo += 0.1
                    odoUpd = t
                }
                let gps = LiveTrackCoordinateSample(
                    latitude: baseLat + (t * 10.0) / mPerDegLat,
                    longitude: baseLon,
                    altitudeMeters: 5,
                    fixUptimeSec: t,
                    sampleTimestampSec: baseWall + t,
                    isValidFix: true
                )
                hub.ingestTelemetry(LiveRideTelemetryInput(
                    snapshot: TelemetrySnapshot(speedKmh: 36.0, tripDistanceKm: odo - 10.0, hasGPSFix: true, telemetrySource: .vehicleBLE, isSimulated: false),
                    monotonicUptimeSec: t,
                    wallTimestampSec: baseWall + t,
                    ninebotBleConnected: true,
                    rawNinebotTripDistanceKm: odo,
                    rawNinebotTripDistanceUpdatedUptime: odoUpd,
                    coordinateSample: gps
                ))
            }

            let lastGpsT = 110.0 - gpsLagSec
            var lastGps = LiveTrackCoordinateSample(
                latitude: baseLat + (lastGpsT * 10.0) / mPerDegLat,
                longitude: baseLon,
                altitudeMeters: 5,
                fixUptimeSec: lastGpsT,
                sampleTimestampSec: baseWall + lastGpsT,
                isValidFix: true
            )
            for stepSec in 101...Int(floor(lastGpsT)) {
                let t = Double(stepSec)
                let g = LiveTrackCoordinateSample(
                    latitude: baseLat + (t * 10.0) / mPerDegLat,
                    longitude: baseLon,
                    altitudeMeters: 5,
                    fixUptimeSec: t,
                    sampleTimestampSec: baseWall + t,
                    isValidFix: true
                )
                lastGps = g
                hub.ingestTelemetry(LiveRideTelemetryInput(
                    snapshot: TelemetrySnapshot(speedKmh: 36.0, tripDistanceKm: odo - 10.0, hasGPSFix: true, telemetrySource: .vehicleBLE, isSimulated: false),
                    monotonicUptimeSec: t,
                    wallTimestampSec: baseWall + t,
                    ninebotBleConnected: true,
                    rawNinebotTripDistanceKm: odo,
                    rawNinebotTripDistanceUpdatedUptime: odoUpd,
                    coordinateSample: g
                ))
            }
            if lastGpsT > floor(lastGpsT) + 1e-6 {
                lastGps = LiveTrackCoordinateSample(
                    latitude: baseLat + (lastGpsT * 10.0) / mPerDegLat,
                    longitude: baseLon,
                    altitudeMeters: 5,
                    fixUptimeSec: lastGpsT,
                    sampleTimestampSec: baseWall + lastGpsT,
                    isValidFix: true
                )
                hub.ingestTelemetry(LiveRideTelemetryInput(
                    snapshot: TelemetrySnapshot(speedKmh: 36.0, tripDistanceKm: odo - 10.0, hasGPSFix: true, telemetrySource: .vehicleBLE, isSimulated: false),
                    monotonicUptimeSec: lastGpsT,
                    wallTimestampSec: baseWall + lastGpsT,
                    ninebotBleConnected: true,
                    rawNinebotTripDistanceKm: odo,
                    rawNinebotTripDistanceUpdatedUptime: odoUpd,
                    coordinateSample: lastGps
                ))
            }

            // At t=110.0s, real odo step (+0.10 km) arrives while GPS is `lastGps` (or older out-of-order GPS)
            odo += 0.1
            odoUpd = 110.0
            let stepGps: LiveTrackCoordinateSample = injectOutOfOrderGps
                ? LiveTrackCoordinateSample(
                    latitude: baseLat + ((lastGpsT - 1.0) * 10.0) / mPerDegLat,
                    longitude: baseLon,
                    altitudeMeters: 5,
                    fixUptimeSec: lastGpsT - 1.0,
                    sampleTimestampSec: baseWall + lastGpsT - 1.0,
                    isValidFix: true
                )
                : lastGps
            hub.ingestTelemetry(LiveRideTelemetryInput(
                snapshot: TelemetrySnapshot(speedKmh: 36.0, tripDistanceKm: odo - 10.0, hasGPSFix: true, telemetrySource: .vehicleBLE, isSimulated: false),
                monotonicUptimeSec: 110.0,
                wallTimestampSec: baseWall + 110.0,
                ninebotBleConnected: true,
                rawNinebotTripDistanceKm: odo,
                rawNinebotTripDistanceUpdatedUptime: odoUpd,
                coordinateSample: stepGps
            ))

            if recoverAfterStep {
                let recT = 110.2
                let recGps = LiveTrackCoordinateSample(
                    latitude: baseLat + (recT * 10.0) / mPerDegLat,
                    longitude: baseLon,
                    altitudeMeters: 5,
                    fixUptimeSec: recT,
                    sampleTimestampSec: baseWall + recT,
                    isValidFix: true
                )
                hub.ingestTelemetry(LiveRideTelemetryInput(
                    snapshot: TelemetrySnapshot(speedKmh: 36.0, tripDistanceKm: odo - 10.0, hasGPSFix: true, telemetrySource: .vehicleBLE, isSimulated: false),
                    monotonicUptimeSec: recT,
                    wallTimestampSec: baseWall + recT,
                    ninebotBleConnected: true,
                    rawNinebotTripDistanceKm: odo,
                    rawNinebotTripDistanceUpdatedUptime: odoUpd,
                    coordinateSample: recGps
                ))
            }

            let packet = try! XCTUnwrap(hub.freezeAndDetachActiveSessionForArchive(at: baseWall + 110.3, reason: "manual"))
            return try! XCTUnwrap(hub.consumeFrozenOdometerSnapshot(sessionId: packet.sessionId))
        }

        // Normal 1 Hz GPS async phases (0.1s, 0.4s, 0.9s) MUST close immediately without losing 100m step
        for lag in [0.1, 0.4, 0.9] {
            let snap = runPhaseProbe(gpsLagSec: lag, recoverAfterStep: false)
            XCTAssertEqual(snap.pairedValidOdoKm ?? 0, 1.10, accuracy: 0.005, "Normal async lag \(lag)s must commit 1.10 km")
        }

        // Stalled GPS lags (1.5s, 3.0s, 4.0s) without recovery MUST NOT close misaligned step
        for lag in [1.5, 3.0, 4.0] {
            let snap = runPhaseProbe(gpsLagSec: lag, recoverAfterStep: false)
            XCTAssertEqual(snap.pairedValidOdoKm ?? 0, 1.00, accuracy: 0.005, "Stalled GPS lag \(lag)s must defer unclosed step")
            XCTAssertEqual(snap.rawVehicleOdoKm ?? 0, 1.10, accuracy: 0.005)
        }

        // Out-of-order GPS during 3.0s lag MUST also obey the same right-endpoint rule
        let oooSnap = runPhaseProbe(gpsLagSec: 3.0, recoverAfterStep: false, injectOutOfOrderGps: true)
        XCTAssertEqual(oooSnap.pairedValidOdoKm ?? 0, 1.00, accuracy: 0.005)

        // Stalled GPS lag (3.0s) followed by continuous GPS recovery at 110.2s MUST close staged 0.10 km accurately!
        let recoveredSnap = runPhaseProbe(gpsLagSec: 3.0, recoverAfterStep: true)
        XCTAssertEqual(recoveredSnap.pairedValidOdoKm ?? 0, 1.10, accuracy: 0.005, "Continuous GPS recovery must close staged 0.10 km step")
        XCTAssertEqual(recoveredSnap.pairedValidGpsKm ?? 0, 1.102, accuracy: 0.015)
    }

    // MARK: - Round 8 Mandatory Regression Scenarios 7–9 (DIST-12)

    /// Round 8 Scenario 7 (DIST-12):
    /// Mandatory 90 km/h (25 m/s) counterexample:
    /// t=300.0s closed 3.00 km / 3.00 km -> t=300.1s real same-value odo packet 3.00 km staged ->
    /// t=301..303s GPS & odo silent -> t=304.0s GPS jumps 100m to 3.10 km (3.9s later than staged odo!) ->
    /// t=304.1s immediate archive.
    /// MUST NOT commit 0.10 km GPS with 0.00 km odo (`pairedValidGpsKm` MUST remain 3.00 km, not 3.10 km).
    func testRound8_Scenario07_GpsLaterThanStagedSameValueOdoCounterexample() {
        let baseWall: TimeInterval = 1_776_200_000.0
        let baseLat = 31.2304
        let baseLon = 121.4737
        let mPerDegLat = 111_195.0
        let speedMs = 25.0 // 90 km/h

        let hub = CustomRideSessionHub(config: CustomRideSessionConfig(
            minimumArchiveDistanceKm: 0.1
        ))

        var odo = 10.0
        var odoUpd: TimeInterval = 0.0

        // Drive 300s at 25 m/s -> 7.50 km? Wait: 90 km/h * 120s = 3.00 km! Let's anchor at t=180..300s (120s * 25 m/s = 3.00 km)
        // so t=300.0s matches the exact counterexample timestamps with 3.00 km closed.
        for sec in 0...120 {
            let t = 180.0 + Double(sec)
            let distMeters = Double(sec) * speedMs
            let odoSteps = floor(distMeters / 100.0)
            let nextOdo = 10.0 + odoSteps * 0.10
            if sec == 0 || nextOdo > odo + 1e-6 {
                odo = nextOdo
                odoUpd = t
            }
            let gps = LiveTrackCoordinateSample(
                latitude: baseLat + distMeters / mPerDegLat,
                longitude: baseLon,
                altitudeMeters: 5,
                fixUptimeSec: t,
                sampleTimestampSec: baseWall + t,
                isValidFix: true
            )
            hub.ingestTelemetry(LiveRideTelemetryInput(
                snapshot: TelemetrySnapshot(speedKmh: 90.0, tripDistanceKm: odo - 10.0, hasGPSFix: true, telemetrySource: .vehicleBLE, isSimulated: false),
                monotonicUptimeSec: t,
                wallTimestampSec: baseWall + t,
                ninebotBleConnected: true,
                rawNinebotTripDistanceKm: odo,
                rawNinebotTripDistanceUpdatedUptime: odoUpd,
                coordinateSample: gps
            ))
        }

        // t=300.1s: duplicate GPS from 300.0s + REAL same-value odo packet (3.00 km) -> stagedPairedOdoClose = (13.00, 300.1)
        let gps300 = LiveTrackCoordinateSample(
            latitude: baseLat + 3000.0 / mPerDegLat,
            longitude: baseLon,
            altitudeMeters: 5,
            fixUptimeSec: 300.0,
            sampleTimestampSec: baseWall + 300.0,
            isValidFix: true
        )
        hub.ingestTelemetry(LiveRideTelemetryInput(
            snapshot: TelemetrySnapshot(speedKmh: 90.0, tripDistanceKm: 3.00, hasGPSFix: true, telemetrySource: .vehicleBLE, isSimulated: false),
            monotonicUptimeSec: 300.1,
            wallTimestampSec: baseWall + 300.1,
            ninebotBleConnected: true,
            rawNinebotTripDistanceKm: 13.00,
            rawNinebotTripDistanceUpdatedUptime: 300.1,
            coordinateSample: gps300
        ))

        // t=304.0s: GPS recovers at 3100m (dt=4.0s <= 5.0s), odo still cached at 300.1s (3.9s earlier!)
        let gps304 = LiveTrackCoordinateSample(
            latitude: baseLat + 3100.0 / mPerDegLat,
            longitude: baseLon,
            altitudeMeters: 5,
            fixUptimeSec: 304.0,
            sampleTimestampSec: baseWall + 304.0,
            isValidFix: true
        )
        hub.ingestTelemetry(LiveRideTelemetryInput(
            snapshot: TelemetrySnapshot(speedKmh: 90.0, tripDistanceKm: 3.00, hasGPSFix: true, telemetrySource: .vehicleBLE, isSimulated: false),
            monotonicUptimeSec: 304.0,
            wallTimestampSec: baseWall + 304.0,
            ninebotBleConnected: true,
            rawNinebotTripDistanceKm: 13.00,
            rawNinebotTripDistanceUpdatedUptime: 300.1,
            coordinateSample: gps304
        ))

        // t=304.1s: immediate archive
        let packet = try! XCTUnwrap(hub.freezeAndDetachActiveSessionForArchive(at: baseWall + 304.1, reason: "manual"))
        let snap = try! XCTUnwrap(hub.consumeFrozenOdometerSnapshot(sessionId: packet.sessionId))

        XCTAssertEqual(snap.pairedValidOdoKm ?? 0, 3.00, accuracy: 0.005, "Paired odo must remain 3.00 km")
        XCTAssertEqual(snap.pairedValidGpsKm ?? 0, 3.00, accuracy: 0.015, "Staged 300.1s odo MUST NOT close 304.0s GPS (+100m)")
        XCTAssertEqual(snap.hasUnclosedTailInterval, true, "Unclosed 100m GPS tail must be recorded as interval integrity evidence")

        let report = OdometerCalibrationAnalyzer.analyze(
            trip: RecordedTrip(summary: packet.summary, trackPoints: packet.tailTrackPoints.map(\.point)),
            snapshot: snap,
            currentEffectiveMultiplier: 1.0
        )
        XCTAssertNil(report.rawDeltaVsGpsPercent, "Trip with unclosed 100m tail must NOT display false full-trip delta")
    }

    /// Round 8 Scenario 8 (DIST-12):
    /// Full bidirectional async phase matrix (`0.1, 0.4, 0.9, 1.2, 1.5, 3.0, 4.0` seconds) for BOTH:
    /// - Odometer later than GPS (`odoUpd > gpsFix`),
    /// - GPS later than odometer (`gpsFix > odoUpd`),
    /// covering both real same-value packets and positive +100m steps.
    func testRound8_Scenario08_BidirectionalAsyncPhaseMatrix() {
        let baseWall: TimeInterval = 1_776_210_000.0
        let baseLat = 31.2304
        let baseLon = 121.4737
        let mPerDegLat = 111_195.0

        func runBidirectionalProbe(
            direction: String,
            deltaSec: TimeInterval,
            positiveStep: Bool
        ) -> RideTripOdometerSnapshot {
            let hub = CustomRideSessionHub(config: CustomRideSessionConfig(
                minimumArchiveDistanceKm: 0.1
            ))
            var odo = 10.0
            var odoUpd: TimeInterval = 0.0
            // 100s at 10 m/s -> 1.00 km closed at t=100.0s
            for sec in 0...100 {
                let t = Double(sec)
                let distM = Double(sec) * 10.0
                let nextOdo = 10.0 + floor(distM / 100.0) * 0.10
                if sec == 0 || nextOdo > odo + 1e-6 {
                    odo = nextOdo
                    odoUpd = t
                }
                let gps = LiveTrackCoordinateSample(
                    latitude: baseLat + distM / mPerDegLat,
                    longitude: baseLon,
                    altitudeMeters: 5,
                    fixUptimeSec: t,
                    sampleTimestampSec: baseWall + t,
                    isValidFix: true
                )
                hub.ingestTelemetry(LiveRideTelemetryInput(
                    snapshot: TelemetrySnapshot(speedKmh: 36.0, tripDistanceKm: odo - 10.0, hasGPSFix: true, telemetrySource: .vehicleBLE, isSimulated: false),
                    monotonicUptimeSec: t,
                    wallTimestampSec: baseWall + t,
                    ninebotBleConnected: true,
                    rawNinebotTripDistanceKm: odo,
                    rawNinebotTripDistanceUpdatedUptime: odoUpd,
                    coordinateSample: gps
                ))
            }

            if direction == "odoLaterThanGps" {
                // Pending GPS at t=101.0s (+10m), then odo packet arrives at t = 101.0 + deltaSec while GPS is still at 101.0s
                let gps101 = LiveTrackCoordinateSample(
                    latitude: baseLat + 1010.0 / mPerDegLat,
                    longitude: baseLon,
                    altitudeMeters: 5,
                    fixUptimeSec: 101.0,
                    sampleTimestampSec: baseWall + 101.0,
                    isValidFix: true
                )
                hub.ingestTelemetry(LiveRideTelemetryInput(
                    snapshot: TelemetrySnapshot(speedKmh: 36.0, tripDistanceKm: 1.00, hasGPSFix: true, telemetrySource: .vehicleBLE, isSimulated: false),
                    monotonicUptimeSec: 101.0,
                    wallTimestampSec: baseWall + 101.0,
                    ninebotBleConnected: true,
                    rawNinebotTripDistanceKm: 11.00,
                    rawNinebotTripDistanceUpdatedUptime: odoUpd,
                    coordinateSample: gps101
                ))
                let tOdo = 101.0 + deltaSec
                let newOdo = positiveStep ? 11.10 : 11.00
                hub.ingestTelemetry(LiveRideTelemetryInput(
                    snapshot: TelemetrySnapshot(speedKmh: 36.0, tripDistanceKm: newOdo - 10.0, hasGPSFix: true, telemetrySource: .vehicleBLE, isSimulated: false),
                    monotonicUptimeSec: tOdo,
                    wallTimestampSec: baseWall + tOdo,
                    ninebotBleConnected: true,
                    rawNinebotTripDistanceKm: newOdo,
                    rawNinebotTripDistanceUpdatedUptime: tOdo,
                    coordinateSample: gps101
                ))
                let pkt = try! XCTUnwrap(hub.freezeAndDetachActiveSessionForArchive(at: baseWall + tOdo + 0.1, reason: "manual"))
                return try! XCTUnwrap(hub.consumeFrozenOdometerSnapshot(sessionId: pkt.sessionId))
            } else {
                // gpsLaterThanOdo:
                // At t=100.1s (duplicate GPS from 100.0s), real odo packet arrives (staged because pending==0),
                // then new GPS arrives at t = 100.1 + deltaSec while odo remains cached at 100.1s.
                let gps100 = LiveTrackCoordinateSample(
                    latitude: baseLat + 1000.0 / mPerDegLat,
                    longitude: baseLon,
                    altitudeMeters: 5,
                    fixUptimeSec: 100.0,
                    sampleTimestampSec: baseWall + 100.0,
                    isValidFix: true
                )
                let newOdo = positiveStep ? 11.10 : 11.00
                hub.ingestTelemetry(LiveRideTelemetryInput(
                    snapshot: TelemetrySnapshot(speedKmh: 36.0, tripDistanceKm: newOdo - 10.0, hasGPSFix: true, telemetrySource: .vehicleBLE, isSimulated: false),
                    monotonicUptimeSec: 100.1,
                    wallTimestampSec: baseWall + 100.1,
                    ninebotBleConnected: true,
                    rawNinebotTripDistanceKm: newOdo,
                    rawNinebotTripDistanceUpdatedUptime: 100.1,
                    coordinateSample: gps100
                ))
                let tGps = 100.1 + deltaSec
                let distM = 1000.0 + (tGps - 100.0) * 10.0
                let gpsLater = LiveTrackCoordinateSample(
                    latitude: baseLat + distM / mPerDegLat,
                    longitude: baseLon,
                    altitudeMeters: 5,
                    fixUptimeSec: tGps,
                    sampleTimestampSec: baseWall + tGps,
                    isValidFix: true
                )
                hub.ingestTelemetry(LiveRideTelemetryInput(
                    snapshot: TelemetrySnapshot(speedKmh: 36.0, tripDistanceKm: newOdo - 10.0, hasGPSFix: true, telemetrySource: .vehicleBLE, isSimulated: false),
                    monotonicUptimeSec: tGps,
                    wallTimestampSec: baseWall + tGps,
                    ninebotBleConnected: true,
                    rawNinebotTripDistanceKm: newOdo,
                    rawNinebotTripDistanceUpdatedUptime: 100.1,
                    coordinateSample: gpsLater
                ))
                let pkt = try! XCTUnwrap(hub.freezeAndDetachActiveSessionForArchive(at: baseWall + tGps + 0.1, reason: "manual"))
                return try! XCTUnwrap(hub.consumeFrozenOdometerSnapshot(sessionId: pkt.sessionId))
            }
        }

        let phases: [TimeInterval] = [0.1, 0.4, 0.9, 1.2, 1.5, 3.0, 4.0]
        for direction in ["odoLaterThanGps", "gpsLaterThanOdo"] {
            for positiveStep in [false, true] {
                for delta in phases {
                    let snap = runBidirectionalProbe(direction: direction, deltaSec: delta, positiveStep: positiveStep)
                    let shouldClose = delta <= 1.2 + 1e-6
                    if shouldClose {
                        let expectedOdo = positiveStep ? 1.10 : 1.00
                        XCTAssertEqual(snap.pairedValidOdoKm ?? 0, expectedOdo, accuracy: 0.005, "\(direction) step=\(positiveStep) dt=\(delta)s must close")
                        XCTAssertGreaterThan(snap.pairedValidGpsKm ?? 0, 1.001, "\(direction) step=\(positiveStep) dt=\(delta)s must include closed GPS delta")
                    } else {
                        XCTAssertEqual(snap.pairedValidOdoKm ?? 0, 1.00, accuracy: 0.005, "\(direction) step=\(positiveStep) dt=\(delta)s must NOT close misaligned right endpoint")
                        XCTAssertEqual(snap.pairedValidGpsKm ?? 0, 1.00, accuracy: 0.008, "\(direction) step=\(positiveStep) dt=\(delta)s must keep paired GPS at 1.00 km")
                    }
                }
            }
        }
    }

    /// Round 8 Scenario 9 (DIST-12):
    /// Expired staged odometer packet is cleared and MUST NOT block subsequent valid pairing when
    /// a fresh odometer packet arrives aligned with recovered GPS; also verifies out-of-order GPS and archive integrity.
    func testRound8_Scenario09_ExpiredStagedOdoClearedAndSubsequentPairingRecovers() {
        let baseWall: TimeInterval = 1_776_220_000.0
        let baseLat = 31.2304
        let baseLon = 121.4737
        let mPerDegLat = 111_195.0

        let hub = CustomRideSessionHub(config: CustomRideSessionConfig(
            minimumArchiveDistanceKm: 0.1
        ))
        var odo = 10.0
        var odoUpd: TimeInterval = 0.0
        for sec in 0...100 {
            let t = Double(sec)
            let distM = Double(sec) * 10.0
            let nextOdo = 10.0 + floor(distM / 100.0) * 0.10
            if sec == 0 || nextOdo > odo + 1e-6 {
                odo = nextOdo
                odoUpd = t
            }
            let gps = LiveTrackCoordinateSample(
                latitude: baseLat + distM / mPerDegLat,
                longitude: baseLon,
                altitudeMeters: 5,
                fixUptimeSec: t,
                sampleTimestampSec: baseWall + t,
                isValidFix: true
            )
            hub.ingestTelemetry(LiveRideTelemetryInput(
                snapshot: TelemetrySnapshot(speedKmh: 36.0, tripDistanceKm: odo - 10.0, hasGPSFix: true, telemetrySource: .vehicleBLE, isSimulated: false),
                monotonicUptimeSec: t,
                wallTimestampSec: baseWall + t,
                ninebotBleConnected: true,
                rawNinebotTripDistanceKm: odo,
                rawNinebotTripDistanceUpdatedUptime: odoUpd,
                coordinateSample: gps
            ))
        }

        // t=100.1s: stage same-value odo packet (11.00)
        let gps100 = LiveTrackCoordinateSample(
            latitude: baseLat + 1000.0 / mPerDegLat,
            longitude: baseLon,
            altitudeMeters: 5,
            fixUptimeSec: 100.0,
            sampleTimestampSec: baseWall + 100.0,
            isValidFix: true
        )
        hub.ingestTelemetry(LiveRideTelemetryInput(
            snapshot: TelemetrySnapshot(speedKmh: 36.0, tripDistanceKm: 1.00, hasGPSFix: true, telemetrySource: .vehicleBLE, isSimulated: false),
            monotonicUptimeSec: 100.1,
            wallTimestampSec: baseWall + 100.1,
            ninebotBleConnected: true,
            rawNinebotTripDistanceKm: 11.00,
            rawNinebotTripDistanceUpdatedUptime: 100.1,
            coordinateSample: gps100
        ))

        // t=104.0s: GPS arrives 3.9s later (dt=4.0s <= 5.0s, continuous) -> expired staged 100.1s odo is cleared, NOT committed
        let gps104 = LiveTrackCoordinateSample(
            latitude: baseLat + 1040.0 / mPerDegLat,
            longitude: baseLon,
            altitudeMeters: 5,
            fixUptimeSec: 104.0,
            sampleTimestampSec: baseWall + 104.0,
            isValidFix: true
        )
        hub.ingestTelemetry(LiveRideTelemetryInput(
            snapshot: TelemetrySnapshot(speedKmh: 36.0, tripDistanceKm: 1.00, hasGPSFix: true, telemetrySource: .vehicleBLE, isSimulated: false),
            monotonicUptimeSec: 104.0,
            wallTimestampSec: baseWall + 104.0,
            ninebotBleConnected: true,
            rawNinebotTripDistanceKm: 11.00,
            rawNinebotTripDistanceUpdatedUptime: 100.1,
            coordinateSample: gps104
        ))

        // Inject an out-of-order older GPS fix (102.0s) -> must be ignored without corrupting pairing
        let oooGps = LiveTrackCoordinateSample(
            latitude: baseLat + 1020.0 / mPerDegLat,
            longitude: baseLon,
            altitudeMeters: 5,
            fixUptimeSec: 102.0,
            sampleTimestampSec: baseWall + 102.0,
            isValidFix: true
        )
        hub.ingestTelemetry(LiveRideTelemetryInput(
            snapshot: TelemetrySnapshot(speedKmh: 36.0, tripDistanceKm: 1.00, hasGPSFix: true, telemetrySource: .vehicleBLE, isSimulated: false),
            monotonicUptimeSec: 104.2,
            wallTimestampSec: baseWall + 104.2,
            ninebotBleConnected: true,
            rawNinebotTripDistanceKm: 11.00,
            rawNinebotTripDistanceUpdatedUptime: 100.1,
            coordinateSample: oooGps
        ))

        // Continue normal riding 105..110s -> at t=110.0s, fresh odo 11.10 arrives aligned with GPS 110.0s -> MUST close cleanly!
        for sec in 105...110 {
            let t = Double(sec)
            let distM = Double(sec) * 10.0
            let isStep = (sec == 110)
            let curOdo = isStep ? 11.10 : 11.00
            let curOdoUpd = isStep ? 110.0 : 100.1
            let gps = LiveTrackCoordinateSample(
                latitude: baseLat + distM / mPerDegLat,
                longitude: baseLon,
                altitudeMeters: 5,
                fixUptimeSec: t,
                sampleTimestampSec: baseWall + t,
                isValidFix: true
            )
            hub.ingestTelemetry(LiveRideTelemetryInput(
                snapshot: TelemetrySnapshot(speedKmh: 36.0, tripDistanceKm: curOdo - 10.0, hasGPSFix: true, telemetrySource: .vehicleBLE, isSimulated: false),
                monotonicUptimeSec: t,
                wallTimestampSec: baseWall + t,
                ninebotBleConnected: true,
                rawNinebotTripDistanceKm: curOdo,
                rawNinebotTripDistanceUpdatedUptime: curOdoUpd,
                coordinateSample: gps
            ))
        }

        let pkt = try! XCTUnwrap(hub.freezeAndDetachActiveSessionForArchive(at: baseWall + 110.1, reason: "manual"))
        let snap = try! XCTUnwrap(hub.consumeFrozenOdometerSnapshot(sessionId: pkt.sessionId))
        XCTAssertEqual(snap.pairedValidOdoKm ?? 0, 1.10, accuracy: 0.005, "Clearing expired staged odo must allow subsequent continuous pairing to close 1.10 km")
        XCTAssertEqual(snap.pairedValidGpsKm ?? 0, 1.10, accuracy: 0.015)
    }
}
