// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

import XCTest
@testable import NinebotDashCore

final class RideTrackCorrectionTests: XCTestCase {
    private func track(_ metres: [Double], speed: Double = 36) -> [TripTrackPoint] {
        metres.enumerated().map { i, m in
            TripTrackPoint(timestamp: Double(i), latitude: 30 + m / 111_195, longitude: 120,
                           speedKmh: speed, powerWatts: Double(i * 50), horizontalAccuracyMeters: 5)
        }
    }

    func testStraightSpikeUsesSpeedAndConfirmedFixWithoutChangingTelemetry() {
        let raw = track([0, 10, 299, 30, 40, 50])
        let display = RideTrackCorrection.displayPoints(raw)
        XCTAssertEqual(display[2].latitude, 30 + 20 / 111_195, accuracy: 1e-7)
        XCTAssertNil(display[2].horizontalAccuracyMeters)
        XCTAssertEqual(display.map(\.powerWatts), raw.map(\.powerWatts))
        XCTAssertEqual(display.map(\.timestamp), raw.map(\.timestamp))
        XCTAssertEqual(raw[2].latitude, 30 + 299 / 111_195, accuracy: 1e-7)
        XCTAssertEqual(display[3...], raw[3...])
    }

    func testLongFreezeThenReacquisitionDoesNotDrawCatchUpLine() {
        let raw = track([0, 10, 10, 10, 10, 10, 10, 70, 80, 90])
        let display = RideTrackCorrection.displayPoints(raw)
        XCTAssertTrue(display[2...6].allSatisfy { !$0.hasValidCoordinate })
        XCTAssertEqual(TripGeoMath.splitIntoValidCoordinateSegments(display), [Array(raw[0...1]), Array(raw[7...9])])
    }

    func testStationaryDriftAndUnconfirmedRecovery() {
        let stopped = track([0, 138, 120, 112], speed: 0)
        XCTAssertTrue(RideTrackCorrection.displayPoints(stopped).allSatisfy { $0.latitude == stopped[0].latitude })
        let unknown = track([0, 100, 110], speed: -1)
        XCTAssertFalse(RideTrackCorrection.displayPoints(unknown)[1].hasValidCoordinate)
        XCTAssertFalse(RideTrackCorrection.displayPoints(unknown)[2].hasValidCoordinate)
    }

    func testAlternatingFreezeAndCatchUpPreservesRoute() {
        let display = RideTrackCorrection.displayPoints(track([0, 1, 20, 21, 40, 41]))
        for i in 0...4 {
            XCTAssertEqual(display[i].latitude, 30 + Double(i * 10) / 111_195, accuracy: 1e-7)
        }
        XCTAssertFalse(display[5].hasValidCoordinate)
    }

    func testFusionWithoutIMUExpiresFromSampleNotCallback() {
        let engine = SpeedFusionEngine()
        engine.ingestGPSSpeed(gpsSpeedMps: 10, speedAccuracyMps: 1, fixAgeSeconds: 2, uptime: 10)
        engine.expireGPSOnlySpeed(atUptime: 11)
        XCTAssertEqual(engine.speedKmh, 36, accuracy: 0.01)
        engine.expireGPSOnlySpeed(atUptime: 11.1)
        XCTAssertEqual(engine.speedKmh, 0)
    }

    func testRejectedSpeedDoesNotKeepGPSOnlyDisplayMoving() {
        let engine = SpeedFusionEngine()
        engine.fusionEnabled = false
        engine.ingestGPSSpeed(gpsSpeedMps: 10, speedAccuracyMps: 1, fixAgeSeconds: 0, uptime: 10)
        engine.expireGPSOnlySpeed(atUptime: 12)
        XCTAssertEqual(engine.speedKmh, 36, accuracy: 0.01)
        engine.expireGPSOnlySpeed(atUptime: 14)
        XCTAssertEqual(engine.speedKmh, 0)
        engine.ingestGPSSpeed(gpsSpeedMps: 5, speedAccuracyMps: 1, fixAgeSeconds: 0, uptime: 15)
        XCTAssertEqual(engine.speedKmh, 18, accuracy: 0.01)
    }

    func testNeverProjectAcrossTurnOrMissingFix() {
        var turn = track([0, 10, 200, -10, -20, -30])
        XCTAssertFalse(RideTrackCorrection.displayPoints(turn)[2].hasValidCoordinate)
        turn[2] = TripTrackPoint(timestamp: 2, latitude: 0, longitude: 0, speedKmh: 36)
        XCTAssertEqual(RideTrackCorrection.displayPoints(turn), turn)
    }
}
