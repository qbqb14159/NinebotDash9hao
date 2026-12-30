// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

import Foundation
import XCTest
@testable import NinebotDashCore

/// Production-path remediation tests covering all 4 objectives & 7 mandatory review requirements:
/// 1. Real-world log replay (1.57 km flat-road vertical noise + 70s GPS dropout / 5 Hz BLE replay)
/// 2. Historical Schema v2 backward compatibility regression
/// 3. GPS dropout distance & energy conservation
/// 4. Stop recovery, altitude source switch, and live vs. split parity
/// 5. Tri-state vehicle power, standby wake-up, and `stop_streaming` decoupling
/// 6. Background power policy (active ride/streaming/navigation vs. locked standby)
/// 7. Coordinate-less `(0,0)` full chain (1 Hz, missing speed `-1.0`, GPX/map/privacy/quality/chart/playback/odo)
/// 8. Watchdog 3-tier protection + `15s -> 45s -> 90s` tiered backoff + valid-recovery reset
final class RideRecordingRemediationTests: XCTestCase {

    // MARK: - Helpers

    private func makeIsolatedHub() -> CustomRideSessionHub {
        CustomRideSessionHub()
    }

    private func makeSnapshot(
        speedKmh: Double,
        powerWatts: Double? = nil,
        voltageV: Double? = nil,
        soc: Int? = nil,
        altitudeMeters: Double = 0.0,
        hasValidAltitude: Bool? = nil,
        altitudeSource: RideAltitudeSource = .unknown,
        hasGPSFix: Bool = true,
        vehicleMainPowerOn: Bool? = true,
        bleConnected: Bool = true,
        telemetrySource: TelemetrySource = .vehicleBLE,
        timestamp: TimeInterval
    ) -> TelemetrySnapshot {
        TelemetrySnapshot(
            speedKmh: speedKmh,
            altitudeMeters: altitudeMeters,
            hasValidAltitude: hasValidAltitude,
            altitudeSource: altitudeSource,
            gpsAccuracyMeters: hasGPSFix ? 6.0 : -1.0,
            hasGPSFix: hasGPSFix,
            telemetrySource: telemetrySource,
            vehiclePowerWatts: powerWatts,
            vehicleBatteryPercent: soc,
            vehicleBatteryVoltage: voltageV,
            batterySourceKind: soc != nil ? .vehicleBLE : .none,
            vehicleMainPowerOn: vehicleMainPowerOn,
            bleConnected: bleConnected,
            timestamp: Date(timeIntervalSince1970: timestamp),
            isSimulated: false
        )
    }

    // MARK: - Suite 1: Real-World Log Replay (1.57km Flat Road Noise + 70s GPS Dropout @ 5Hz BLE)

    func testReplayFlatRoad1570mVerticalNoiseSuppressesFakeClimb() {
        var filter = AltitudeFusionFilter()
        var acc = RideElevationAccumulator()

        // 1.57 km flat road @ 32 km/h (~177 seconds) with realistic +/- 4.5m noisy GPS altitude jitter
        // plus occasional bad verticalAccuracy spikes (> 20m) that must be rejected.
        let baseTs: TimeInterval = 1_766_500_000.0
        for sec in 0..<177 {
            let t = baseTs + Double(sec)
            let isBadSpike = (sec % 17 == 0)
            let rawAlt = isBadSpike ? 42.0 : (12.0 + sin(Double(sec) * 0.7) * 3.8 + cos(Double(sec) * 1.9) * 1.4)
            let vAcc = isBadSpike ? 35.0 : 8.0
            let out = filter.ingestGPS(altitudeMeters: rawAlt, verticalAccuracyMeters: vAcc, timestamp: t)
            acc.ingest(
                altitudeMeters: out.isValid ? out.altitudeMeters : nil,
                source: out.source,
                speedKmh: 32.0,
                timestamp: t
            )
        }

        // On flat road, denoised + 3.5m hysteresis climb must be near zero (< 5m vs 60m+ unfiltered).
        XCTAssertLessThanOrEqual(acc.gainMeters, 5.0)
        XCTAssertLessThanOrEqual(acc.lossMeters, 5.0)
    }

    func testReplay70sGPSDropoutWith5HzBLETelemetryPreservesContinuousRecord() {
        let hub = makeIsolatedHub()
        let baseWall: TimeInterval = 1_766_552_200.0 // ~12:56:40
        let baseUptime: TimeInterval = 1000.0

        // Phase A (28s): Normal GPS + BLE @ 5 Hz (35 km/h, 1.4 kW)
        // Phase B (70s, 12:57:08~12:58:18): GPS completely lost, 5 Hz BLE continues (30~47 km/h, 1.0~2.3 kW)
        // Phase C (22s): GPS recovers, 5 Hz BLE continues (36 km/h, 1.3 kW)
        let totalTicks = (28 + 70 + 22) * 5
        for tick in 0..<totalTicks {
            let elapsed = Double(tick) * 0.2
            let inDropout = elapsed >= 28.0 && elapsed < 98.0
            let speed = inDropout
                ? (30.0 + 17.0 * (0.5 + 0.5 * sin(elapsed * 0.25)))
                : 35.0
            let power = inDropout
                ? (1000.0 + 1300.0 * (0.5 + 0.5 * cos(elapsed * 0.3)))
                : 1350.0
            let wall = baseWall + elapsed
            let uptime = baseUptime + elapsed

            let coord: LiveTrackCoordinateSample? = inDropout ? nil : LiveTrackCoordinateSample(
                latitude: 31.2300 + elapsed * 0.00009,
                longitude: 121.4700 + elapsed * 0.00004,
                altitudeMeters: 15.0,
                fixUptimeSec: uptime,
                sampleTimestampSec: wall,
                isValidFix: true
            )

            let snap = makeSnapshot(
                speedKmh: speed,
                powerWatts: power,
                voltageV: 74.2,
                soc: 82,
                altitudeMeters: inDropout ? 0.0 : 15.0,
                hasValidAltitude: !inDropout,
                altitudeSource: inDropout ? .unknown : .gps,
                hasGPSFix: !inDropout,
                vehicleMainPowerOn: true,
                bleConnected: true,
                timestamp: wall
            )

            _ = hub.ingestTelemetry(LiveRideTelemetryInput(
                snapshot: snap,
                monotonicUptimeSec: uptime,
                wallTimestampSec: wall,
                isStreaming: true,
                isLiveSession: true,
                gpsSpeedValid: !inDropout,
                gpsAgeSeconds: inDropout ? 99.0 : 0.2,
                ninebotBleConnected: true,
                powerSource: .vehicleBLE,
                powerAgeSeconds: 0.2,
                coordinateSample: coord,
                vehiclePowerState: .poweredOn
            ))
        }

        let trip = hub.finalizeAndArchiveRecordedTrip(at: baseWall + 121.0, reason: "test_replay")
        XCTAssertNotNil(trip)
        guard let trip else { return }

        // Must have recorded ~1 Hz coordinate-less (0,0) points during the 70s dropout (~65..75 points).
        let zeroPoints = trip.trackPoints.filter { !$0.hasValidCoordinate }
        XCTAssertGreaterThanOrEqual(zeroPoints.count, 60)
        XCTAssertLessThanOrEqual(zeroPoints.count, 75)
        XCTAssertTrue(zeroPoints.allSatisfy { $0.altitudeMeters == 0.0 && $0.hasValidSpeed && $0.powerWatts != nil })

        // Data quality must show high power/voltage coverage despite GPS dropout, and truthful validGpsRatio.
        let dq = RideDataQualityAnalyzer.analyze(trip: trip)
        XCTAssertGreaterThan(dq.powerCoverageRatio, 0.90)
        XCTAssertGreaterThan(dq.voltageCoverageRatio, 0.90)
        XCTAssertLessThan(dq.validGpsRatio, 0.70)
        XCTAssertGreaterThan(dq.validGpsRatio, 0.20)
    }

    // MARK: - Suite 2: Historical Schema v2 Backward Compatibility Regression

    func testHistoricalSchemaV2DecodeStatsSplitsExportAndPrivacyCompatible() throws {
        // Legacy Schema v2 JSON without any new optional fields.
        let legacyJSON = """
        {
          "schemaVersion": 2,
          "summary": {
            "id": "legacy-trip-001",
            "startedAt": 1766400000,
            "endedAt": 1766400120,
            "durationSec": 120,
            "distanceKm": 1.2,
            "avgSpeedKmh": 36.0,
            "maxSpeedKmh": 42.0,
            "consumedWh": 30.0,
            "regenWh": 1.5,
            "avgWhPerKm": 23.75,
            "peakPowerWatts": 1800,
            "peakRegenWatts": -300,
            "archiveReason": "legacy_v2"
          },
          "trackPoints": [
            {"timestamp": 1766400000, "latitude": 31.2300, "longitude": 121.4700, "speedKmh": 36.0, "powerWatts": 1200, "voltageV": 74.0, "altitudeMeters": 10.0},
            {"timestamp": 1766400002, "latitude": 31.2320, "longitude": 121.4700, "speedKmh": 36.0, "powerWatts": 1200, "voltageV": 73.9, "altitudeMeters": 11.0},
            {"timestamp": 1766400004, "latitude": 31.2340, "longitude": 121.4700, "speedKmh": 36.0, "powerWatts": 1200, "voltageV": 73.8, "altitudeMeters": 16.0},
            {"timestamp": 1766400006, "latitude": 31.2360, "longitude": 121.4700, "speedKmh": 36.0, "powerWatts": 1200, "voltageV": 73.7, "altitudeMeters": 16.0},
            {"timestamp": 1766400008, "latitude": 31.2380, "longitude": 121.4700, "speedKmh": 36.0, "powerWatts": 1200, "voltageV": 73.6, "altitudeMeters": 12.0},
            {"timestamp": 1766400010, "latitude": 31.2400, "longitude": 121.4700, "speedKmh": 36.0, "powerWatts": 1200, "voltageV": 73.5, "altitudeMeters": 12.0}
          ]
        }
        """.data(using: .utf8)!

        let decoded = try JSONDecoder().decode(RecordedTrip.self, from: legacyJSON)
        XCTAssertEqual(decoded.schemaVersion, 2)
        XCTAssertEqual(decoded.trackPoints.count, 6)

        let splits = RideSplitAnalyzer.analyze(trip: decoded)
        XCTAssertFalse(splits.segments.isEmpty)

        let gpx = TripExportFormatter.makeGPX(for: decoded)
        XCTAssertTrue(gpx.contains("<trkseg>"))
        XCTAssertTrue(gpx.contains("</trkseg>"))

        let csv = TripExportFormatter.makeCSV(for: decoded)
        XCTAssertTrue(csv.contains("timestamp_iso"))

        let masked = RideSharePrivacyHelper.maskedSegments(from: decoded.trackPoints, maskStartEndRegion: true, maskRadiusMeters: 250.0)
        XCTAssertFalse(masked.isEmpty)
    }

    // MARK: - Suite 3: GPS Dropout Distance & Energy Conservation

    func testGPSDropoutDistanceAndEnergyConservation() {
        let hub = makeIsolatedHub()
        let baseWall: TimeInterval = 1_766_560_000.0
        let baseUptime: TimeInterval = 2000.0

        // Constant 36 km/h (10 m/s -> 0.01 km/s) and constant 1440 W (0.4 Wh/s) for 100 seconds:
        // t=0..14s: GPS valid; t=15..84s (70s): GPS lost; t=85..99s: GPS valid.
        // Expected total distance ~= 1.00 km; expected total net energy ~= 40.0 Wh.
        for sec in 0...100 {
            let elapsed = Double(sec)
            let inDropout = (sec >= 15 && sec <= 84)
            let wall = baseWall + elapsed
            let uptime = baseUptime + elapsed
            let coord: LiveTrackCoordinateSample? = inDropout ? nil : LiveTrackCoordinateSample(
                latitude: 31.2300 + (elapsed * 10.0) / 111_000.0,
                longitude: 121.4700,
                altitudeMeters: 12.0,
                fixUptimeSec: uptime,
                sampleTimestampSec: wall,
                isValidFix: true
            )
            let snap = makeSnapshot(
                speedKmh: 36.0,
                powerWatts: 1440.0,
                voltageV: 72.0,
                soc: 80,
                altitudeMeters: inDropout ? 0.0 : 12.0,
                hasValidAltitude: !inDropout,
                altitudeSource: inDropout ? .unknown : .gps,
                hasGPSFix: !inDropout,
                timestamp: wall
            )
            _ = hub.ingestTelemetry(LiveRideTelemetryInput(
                snapshot: snap,
                monotonicUptimeSec: uptime,
                wallTimestampSec: wall,
                isStreaming: true,
                isLiveSession: true,
                gpsSpeedValid: !inDropout,
                gpsAgeSeconds: inDropout ? 50.0 : 0.2,
                ninebotBleConnected: true,
                powerSource: .vehicleBLE,
                powerAgeSeconds: 0.2,
                coordinateSample: coord,
                vehiclePowerState: .poweredOn
            ))
        }

        let trip = hub.finalizeAndArchiveRecordedTrip(at: baseWall + 101.0, reason: "test_conservation")
        XCTAssertNotNil(trip)
        guard let trip else { return }

        XCTAssertEqual(trip.summary.distanceKm, 1.0, accuracy: 0.05)
        XCTAssertEqual(trip.summary.consumedWh - trip.summary.regenWh, 40.0, accuracy: 2.0)

        let splitReport = RideSplitAnalyzer.analyze(
            trip: trip,
            config: RideSplitConfig(splitLengthKm: 0.5)
        )
        let splitDistSum = splitReport.segments.reduce(0.0) { $0 + $1.actualDistanceKm }
        XCTAssertEqual(splitDistSum, trip.summary.distanceKm, accuracy: 0.08)

        let powerReport = RidePowerEnergyAnalyzer.analyze(trip: trip)
        XCTAssertEqual(powerReport.energy.trackNetWh, 40.0, accuracy: 2.0)
    }

    // MARK: - Suite 4: Stop Recovery, Source Switch & Live vs. Split Parity

    func testStopRecoverySourceSwitchAndLiveVsSplitParity() {
        var acc = RideElevationAccumulator()
        // 1. Moving climb (+6m in barometric mode, threshold 2.5m)
        acc.ingest(altitudeMeters: 20.0, source: .barometric, speedKmh: 25.0, timestamp: 1.0)
        acc.ingest(altitudeMeters: 26.0, source: .barometric, speedKmh: 25.0, timestamp: 2.0)
        XCTAssertEqual(acc.gainMeters, 6.0, accuracy: 1e-6)

        // 2. Stationary freeze (< 2.0 km/h): drift +8m while stopped must NOT accumulate
        acc.ingest(altitudeMeters: 30.0, source: .barometric, speedKmh: 0.5, timestamp: 3.0)
        acc.ingest(altitudeMeters: 34.0, source: .barometric, speedKmh: 0.0, timestamp: 4.0)
        XCTAssertEqual(acc.gainMeters, 6.0, accuracy: 1e-6)

        // 3. Stop recovery: resuming movement rebuilds anchor at 34.0m (zero jump!)
        acc.ingest(altitudeMeters: 34.0, source: .barometric, speedKmh: 15.0, timestamp: 5.0)
        XCTAssertEqual(acc.gainMeters, 6.0, accuracy: 1e-6)

        // 4. Source switch (barometric -> gps) with 12m inter-sensor offset rebuilds anchor (zero jump!)
        acc.ingest(altitudeMeters: 46.0, source: .gps, speedKmh: 25.0, timestamp: 6.0)
        XCTAssertEqual(acc.gainMeters, 6.0, accuracy: 1e-6)

        // 5. GPS fix loss (invalid nil / 0.0) followed by fix recovery at 60m rebuilds anchor (zero jump!)
        acc.ingest(altitudeMeters: nil, source: .unknown, speedKmh: 25.0, timestamp: 7.0)
        acc.ingest(altitudeMeters: 60.0, source: .gps, speedKmh: 25.0, timestamp: 8.0)
        XCTAssertEqual(acc.gainMeters, 6.0, accuracy: 1e-6)

        // 6. Parity check: live CustomRideSessionHub vs historical RideSplitAnalyzer on identical GPS altitude profile
        let hub = makeIsolatedHub()
        let baseWall: TimeInterval = 1_766_570_000.0
        let baseUptime: TimeInterval = 3000.0
        let alts: [Double] = [10.0, 12.0, 15.0, 19.0, 18.0, 14.0, 10.0, 10.5, 16.0, 21.0]
        for (i, alt) in alts.enumerated() {
            let wall = baseWall + Double(i) * 2.0
            let uptime = baseUptime + Double(i) * 2.0
            let coord = LiveTrackCoordinateSample(
                latitude: 31.2300 + Double(i) * 0.0002,
                longitude: 121.4700,
                altitudeMeters: alt,
                fixUptimeSec: uptime,
                sampleTimestampSec: wall,
                isValidFix: true
            )
            let snap = makeSnapshot(
                speedKmh: 36.0,
                powerWatts: 1000.0,
                voltageV: 72.0,
                altitudeMeters: alt,
                hasValidAltitude: true,
                altitudeSource: .gps,
                hasGPSFix: true,
                timestamp: wall
            )
            _ = hub.ingestTelemetry(LiveRideTelemetryInput(
                snapshot: snap,
                monotonicUptimeSec: uptime,
                wallTimestampSec: wall,
                isStreaming: true,
                isLiveSession: true,
                gpsSpeedValid: true,
                gpsAgeSeconds: 0.2,
                ninebotBleConnected: true,
                powerSource: .vehicleBLE,
                powerAgeSeconds: 0.2,
                coordinateSample: coord,
                vehiclePowerState: .poweredOn
            ))
        }
        let trip = hub.finalizeAndArchiveRecordedTrip(at: baseWall + 20.0, reason: "test_parity")!
        let splitReport = RideSplitAnalyzer.analyze(trip: trip, config: RideSplitConfig(splitLengthKm: 5.0))
        let splitGain = splitReport.segments.compactMap(\.elevationGainMeters).reduce(0.0, +)
        let splitLoss = splitReport.segments.compactMap(\.elevationLossMeters).reduce(0.0, +)

        XCTAssertEqual(trip.summary.elevationGainMeters ?? 0.0, splitGain, accuracy: 0.5)
        XCTAssertEqual(trip.summary.elevationLossMeters ?? 0.0, splitLoss, accuracy: 0.5)
    }

    // MARK: - Suite 5: Tri-State Vehicle Power, Standby Wake-Up & Stop-Streaming Decoupling

    func testTriStateVehiclePowerStandbyWakeUpAndStopStreamingDecoupling() {
        let hub = makeIsolatedHub()
        let baseWall: TimeInterval = 1_766_580_000.0
        let baseUptime: TimeInterval = 4000.0

        // 1. Unknown power on BLE connect alone (stationary) MUST NOT start a trip
        let unknownSnap = makeSnapshot(
            speedKmh: 0.0,
            vehicleMainPowerOn: nil,
            bleConnected: true,
            timestamp: baseWall
        )
        _ = hub.ingestTelemetry(LiveRideTelemetryInput(
            snapshot: unknownSnap,
            monotonicUptimeSec: baseUptime,
            wallTimestampSec: baseWall,
            isStreaming: false,
            isLiveSession: true,
            ninebotBleConnected: true,
            vehiclePowerState: .unknown
        ))
        XCTAssertFalse(hub.isSessionActive)

        // 2. Explicitly poweredOff (locked bike) MUST NOT start a trip across ALL entry points (BLE, streaming, dashboard)
        var offSnap = makeSnapshot(
            speedKmh: 0.0,
            vehicleMainPowerOn: false,
            bleConnected: true,
            timestamp: baseWall + 2.0
        )
        offSnap.dashboardConnected = true
        _ = hub.ingestTelemetry(LiveRideTelemetryInput(
            snapshot: offSnap,
            monotonicUptimeSec: baseUptime + 2.0,
            wallTimestampSec: baseWall + 2.0,
            isStreaming: true,
            isLiveSession: true,
            ninebotBleConnected: true,
            vehiclePowerState: .poweredOff
        ))
        XCTAssertFalse(hub.isSessionActive)

        // 3. Bike unlocks & powers ON -> starts trip cleanly and marks sessionHasEverConnectedValidVehicle
        let onSnap = makeSnapshot(
            speedKmh: 12.0,
            powerWatts: 800.0,
            voltageV: 74.0,
            vehicleMainPowerOn: true,
            bleConnected: true,
            timestamp: baseWall + 10.0
        )
        _ = hub.ingestTelemetry(LiveRideTelemetryInput(
            snapshot: onSnap,
            monotonicUptimeSec: baseUptime + 10.0,
            wallTimestampSec: baseWall + 10.0,
            isStreaming: true,
            isLiveSession: true,
            ninebotBleConnected: true,
            powerSource: .vehicleBLE,
            powerAgeSeconds: 0.2,
            vehiclePowerState: .poweredOn
        ))
        XCTAssertTrue(hub.isSessionActive)
        XCTAssertTrue(hub.hasEverConnectedValidVehicleInCurrentSession)
        // Decoupled: vehicle-backed session MUST NOT archive on stop_streaming!
        XCTAssertFalse(hub.shouldArchiveOnStopStreaming)

        // 4. 5s debounce + auto-archive toggle preserved on poweredOff
        hub.config.autoStopOnPowerOffEnabled = true
        // Observe active poweredOn state first so power-off detection arms cleanly
        XCTAssertNil(hub.evaluatePowerOffAutoStop(
            isStreaming: true,
            bleConnected: true,
            vehiclePowerState: .poweredOn,
            isSimulated: false,
            at: baseUptime + 18.0
        ))
        XCTAssertNil(hub.evaluatePowerOffAutoStop(
            isStreaming: true,
            bleConnected: true,
            vehiclePowerState: .poweredOff,
            isSimulated: false,
            at: baseUptime + 20.0
        ))
        XCTAssertNil(hub.evaluatePowerOffAutoStop(
            isStreaming: true,
            bleConnected: true,
            vehiclePowerState: .poweredOff,
            isSimulated: false,
            at: baseUptime + 23.0
        ))
        // Auto-stop disabled -> must not trigger even after > 5s
        hub.config.autoStopOnPowerOffEnabled = false
        XCTAssertNil(hub.evaluatePowerOffAutoStop(
            isStreaming: true,
            bleConnected: true,
            vehiclePowerState: .poweredOff,
            isSimulated: false,
            at: baseUptime + 26.0
        ))
        // Re-enable -> triggers after 5s sustain
        hub.config.autoStopOnPowerOffEnabled = true
        XCTAssertNil(hub.evaluatePowerOffAutoStop(
            isStreaming: true,
            bleConnected: true,
            vehiclePowerState: .poweredOn,
            isSimulated: false,
            at: baseUptime + 28.0
        ))
        XCTAssertNil(hub.evaluatePowerOffAutoStop(
            isStreaming: true,
            bleConnected: true,
            vehiclePowerState: .poweredOff,
            isSimulated: false,
            at: baseUptime + 30.0
        ))
        let dTrigger = hub.evaluatePowerOffAutoStop(
            isStreaming: true,
            bleConnected: true,
            vehiclePowerState: .poweredOff,
            isSimulated: false,
            at: baseUptime + 35.5
        )
        XCTAssertEqual(dTrigger?.reason, .vehiclePoweredOff)

        // 5. Pure GPS session (never connected to valid vehicle) SHOULD archive on stop_streaming
        hub.resetSession()
        let gpsSnap = makeSnapshot(
            speedKmh: 25.0,
            vehicleMainPowerOn: nil,
            bleConnected: false,
            telemetrySource: .gpsIMU,
            timestamp: baseWall + 50.0
        )
        _ = hub.ingestTelemetry(LiveRideTelemetryInput(
            snapshot: gpsSnap,
            monotonicUptimeSec: baseUptime + 50.0,
            wallTimestampSec: baseWall + 50.0,
            isStreaming: true,
            isLiveSession: true,
            ninebotBleConnected: false,
            vehiclePowerState: .unknown
        ))
        XCTAssertTrue(hub.isSessionActive)
        XCTAssertFalse(hub.hasEverConnectedValidVehicleInCurrentSession)
        XCTAssertTrue(hub.shouldArchiveOnStopStreaming)
    }

    // MARK: - Suite 6: Background Power Policy

    func testBackgroundPowerPolicyActiveRideVsLockedStandby() {
        // 1. Active vehicle ride in background (not streaming, not navigating) -> NO standby, NO sensor pause
        XCTAssertFalse(BackgroundPowerPolicy.shouldUseBLEBackgroundStandby(
            appForeground: false,
            isStreaming: false,
            hasHTTPStreamClients: false,
            powerSavingEnabled: true,
            isNavigationActive: false,
            isVehicleRideActive: true
        ))
        XCTAssertFalse(BackgroundPowerPolicy.shouldPauseSensorsInBackground(
            appForeground: false,
            isStreaming: false,
            hasHTTPStreamClients: false,
            powerSavingEnabled: true,
            isNavigationActive: false,
            isVehicleRideActive: true
        ))

        // 2. Active navigation in background -> NO standby, NO sensor pause
        XCTAssertFalse(BackgroundPowerPolicy.shouldUseBLEBackgroundStandby(
            appForeground: false,
            isStreaming: false,
            hasHTTPStreamClients: false,
            powerSavingEnabled: true,
            isNavigationActive: true,
            isVehicleRideActive: false
        ))

        // 3. Locked / idle in background (not streaming, not navigating, vehicle inactive) -> standby + pause sensors
        XCTAssertTrue(BackgroundPowerPolicy.shouldUseBLEBackgroundStandby(
            appForeground: false,
            isStreaming: false,
            hasHTTPStreamClients: false,
            powerSavingEnabled: true,
            isNavigationActive: false,
            isVehicleRideActive: false
        ))
        XCTAssertTrue(BackgroundPowerPolicy.shouldPauseSensorsInBackground(
            appForeground: false,
            isStreaming: false,
            hasHTTPStreamClients: false,
            powerSavingEnabled: true,
            isNavigationActive: false,
            isVehicleRideActive: false
        ))
    }

    // MARK: - Suite 7: Coordinate-less (0,0) Full Chain (Missing Speed, GPX, Map, Privacy, Quality, Chart, Playback, Odo)

    func testCoordinateLessZeroZeroFullChain() throws {
        let baseTs: TimeInterval = 1_766_590_000.0
        // Track with leading (0,0), Segment 1 (valid GPS), mid-track (0,0) with missing speed (-1.0),
        // Segment 2 (valid GPS), and trailing (0,0).
        let points: [TripTrackPoint] = [
            // Leading (0,0)
            TripTrackPoint(timestamp: baseTs + 0, latitude: 0, longitude: 0, altitudeMeters: 0, speedKmh: 20.0, powerWatts: 800, voltageV: 74.0),
            // Segment 1 (spread > 1.2 km so middle survives 300m privacy circles)
            TripTrackPoint(timestamp: baseTs + 1, latitude: 31.2300, longitude: 121.4700, altitudeMeters: 12.0, speedKmh: 30.0, powerWatts: 1000, voltageV: 74.0),
            TripTrackPoint(timestamp: baseTs + 2, latitude: 31.2350, longitude: 121.4700, altitudeMeters: 12.5, speedKmh: 32.0, powerWatts: 1100, voltageV: 73.9),
            TripTrackPoint(timestamp: baseTs + 3, latitude: 31.2380, longitude: 121.4700, altitudeMeters: 13.0, speedKmh: 34.0, powerWatts: 1150, voltageV: 73.8),
            // Mid-track (0,0) with missing speed sentinel (-1.0)
            TripTrackPoint(timestamp: baseTs + 4, latitude: 0, longitude: 0, altitudeMeters: 0, speedKmh: TripTrackPoint.missingSpeedSentinel, powerWatts: 1200, voltageV: 73.7),
            TripTrackPoint(timestamp: baseTs + 5, latitude: 0, longitude: 0, altitudeMeters: 0, speedKmh: 36.0, powerWatts: 1250, voltageV: 73.6),
            // Segment 2
            TripTrackPoint(timestamp: baseTs + 6, latitude: 31.2420, longitude: 121.4700, altitudeMeters: 14.0, speedKmh: 35.0, powerWatts: 1100, voltageV: 73.5),
            TripTrackPoint(timestamp: baseTs + 7, latitude: 31.2460, longitude: 121.4700, altitudeMeters: 14.5, speedKmh: 33.0, powerWatts: 1050, voltageV: 73.4),
            TripTrackPoint(timestamp: baseTs + 8, latitude: 31.2510, longitude: 121.4700, altitudeMeters: 15.0, speedKmh: 30.0, powerWatts: 950, voltageV: 73.3),
            // Trailing (0,0)
            TripTrackPoint(timestamp: baseTs + 9, latitude: 0, longitude: 0, altitudeMeters: 0, speedKmh: 0.0, powerWatts: 50, voltageV: 73.2)
        ]

        // 1. Missing speed sentinel semantics
        XCTAssertFalse(points[4].hasValidSpeed)
        XCTAssertNil(points[4].validSpeedKmh)
        XCTAssertTrue(points[5].hasValidSpeed)

        // 2. Map segmentation splits into 2 contiguous valid segments (never bridges mid-track (0,0))
        let segs = TripGeoMath.splitIntoValidCoordinateSegments(points)
        XCTAssertEqual(segs.count, 2)
        XCTAssertEqual(segs[0].count, 3)
        XCTAssertEqual(segs[1].count, 3)

        // 3. Privacy masking anchors to first/last VALID GPS (ignores leading/trailing (0,0)) AND splits on mid-track (0,0)
        let masked = RideSharePrivacyHelper.maskedSegments(from: points, maskStartEndRegion: true, maskRadiusMeters: 300.0)
        XCTAssertEqual(masked.count, 2)
        let startAnchor = (31.2300, 121.4700)
        let endAnchor = (31.2510, 121.4700)
        for seg in masked {
            for pt in seg {
                XCTAssertGreaterThan(TripGeoMath.haversineMeters(lat1: pt.0, lon1: pt.1, lat2: startAnchor.0, lon2: startAnchor.1), 300.0)
                XCTAssertGreaterThan(TripGeoMath.haversineMeters(lat1: pt.0, lon1: pt.1, lat2: endAnchor.0, lon2: endAnchor.1), 300.0)
            }
        }

        // 4. Persistence round-trip (JSON) + GPX multi-<trkseg> + CSV missing-speed empty cell
        let summary = CustomTripArchiveSummary(
            id: "zero-zero-chain-001",
            startedAt: baseTs,
            endedAt: baseTs + 9,
            distanceKm: 0.25,
            durationSec: 9,
            maxSpeedKmh: 36,
            avgSpeedKmh: 30,
            peakPowerWatts: 1250,
            peakRegenWatts: 0,
            consumedWh: 2.5,
            regenWh: 0,
            avgWhPerKm: 10.0,
            maxCellDeltaMv: nil,
            maxCellTempC: nil,
            maxMosTempC: nil,
            archiveReason: "test",
            elevationGainMeters: 3.0,
            elevationLossMeters: 0.0,
            startSocPercent: 80,
            endSocPercent: 79
        )
        let trip = RecordedTrip(summary: summary, trackPoints: points)
        let encoded = try JSONEncoder().encode(trip)
        let roundTripped = try JSONDecoder().decode(RecordedTrip.self, from: encoded)
        XCTAssertEqual(roundTripped.trackPoints.count, points.count)
        XCTAssertEqual(roundTripped.trackPoints[4].speedKmh, TripTrackPoint.missingSpeedSentinel)

        let gpx = TripExportFormatter.makeGPX(for: roundTripped)
        let trksegCount = gpx.components(separatedBy: "<trkseg>").count - 1
        XCTAssertEqual(trksegCount, 2)

        let csv = TripExportFormatter.makeCSV(for: roundTripped)
        let csvLines = csv.split(separator: "\n")
        // Row index 5 (header + 4) is missing speed -> speed column should be empty, never "-1.00"
        XCTAssertFalse(csvLines[5].contains("-1.00"))

        // 5. Chart downsampler omits missing speed instead of fake 0.0
        let chartRows = RideChartDownsampler.buildRows(from: points)
        XCTAssertNil(chartRows[4].values[.speed])
        XCTAssertEqual(chartRows[5].values[.speed], 36.0)

        // These privacy-test coordinates move hundreds of metres per second. Only raw export
        // retains those lines; playback must suppress both while retaining the telemetry.
        let playback = RidePlaybackEngine(trip: roundTripped)
        XCTAssertTrue(playback.routeCoordinateSegments.isEmpty)
        XCTAssertEqual(playback.frame(atElapsed: 2).speedKmh, 32.0)

        // 7. Data quality reflects 60% valid GPS and 100% power/voltage coverage
        let dq = RideDataQualityAnalyzer.analyze(trip: roundTripped)
        XCTAssertEqual(dq.validGpsRatio, 0.6, accuracy: 0.01)
        XCTAssertGreaterThan(dq.powerCoverageRatio, 0.95)
        XCTAssertGreaterThan(dq.voltageCoverageRatio, 0.95)
    }

    // MARK: - Suite 8: Watchdog 3-Tier Protection + Tiered Backoff (15s -> 45s -> 90s) + Valid-Recovery Reset

    func testWatchdogThreeTiersBackoffAndValidRecoveryReset() {
        var wd = BackgroundGPSWatchdogState()
        wd.reset(at: 100.0)

        // 1. Initial 15s stall in non-nav background mode -> 1st restart (Tier 1, next cooldown 45s)
        let d1 = wd.evaluate(
            at: 116.0,
            backgroundLocationEnabled: true,
            isLocationUpdating: true,
            isNavigationActive: false,
            isVehicleMoving: true
        )
        XCTAssertTrue(d1.shouldRestartLocation)
        XCTAssertEqual(d1.backoffTier, 1)
        XCTAssertEqual(d1.nextRestartCooldownSec, 45.0, accuracy: 1e-6)
        XCTAssertTrue(d1.diagnosticLog?.contains("待验证假设") == true)
        XCTAssertFalse(d1.diagnosticLog?.contains("31.") == true)

        // 2. 30s after 1st restart (< 45s cooldown) -> suppressed
        let dCooldown1 = wd.evaluate(
            at: 146.0,
            backgroundLocationEnabled: true,
            isLocationUpdating: true,
            isNavigationActive: false,
            isVehicleMoving: true
        )
        XCTAssertFalse(dCooldown1.shouldRestartLocation)
        XCTAssertEqual(dCooldown1.backoffTier, 1)

        // 3. 46s after 1st restart (>= 45s) -> 2nd restart (Tier 2, next cooldown 90s)
        let d2 = wd.evaluate(
            at: 162.0,
            backgroundLocationEnabled: true,
            isLocationUpdating: true,
            isNavigationActive: false,
            isVehicleMoving: true
        )
        XCTAssertTrue(d2.shouldRestartLocation)
        XCTAssertEqual(d2.backoffTier, 2)
        XCTAssertEqual(d2.nextRestartCooldownSec, 90.0, accuracy: 1e-6)

        // 4. 60s after 2nd restart (< 90s cooldown) -> suppressed
        let dCooldown2 = wd.evaluate(
            at: 222.0,
            backgroundLocationEnabled: true,
            isLocationUpdating: true,
            isNavigationActive: false,
            isVehicleMoving: true
        )
        XCTAssertFalse(dCooldown2.shouldRestartLocation)
        XCTAssertEqual(dCooldown2.backoffTier, 2)

        // 5. 91s after 2nd restart (>= 90s) -> 3rd restart (still capped at 90s)
        let d3 = wd.evaluate(
            at: 253.0,
            backgroundLocationEnabled: true,
            isLocationUpdating: true,
            isNavigationActive: false,
            isVehicleMoving: true
        )
        XCTAssertTrue(d3.shouldRestartLocation)
        XCTAssertEqual(d3.nextRestartCooldownSec, 90.0, accuracy: 1e-6)

        // 6. Valid fix arrives -> valid-recovery reset clears backoffTier & consecutiveRestartCount
        let recoveryLog = wd.recordLocationCallback(receivedAt: 260.0, accuracyMeters: 12.0, fixAgeSeconds: 0.3)
        XCTAssertNotNil(recoveryLog)
        XCTAssertTrue(recoveryLog?.contains("已恢复") == true)
        XCTAssertTrue(recoveryLog?.contains("待验证假设") == true)
        XCTAssertEqual(wd.backoffTier, 0)
        XCTAssertEqual(wd.consecutiveRestartCount, 0)

        let dPostRecovery = wd.evaluate(
            at: 260.5,
            backgroundLocationEnabled: true,
            isLocationUpdating: true,
            isNavigationActive: false,
            isVehicleMoving: true
        )
        XCTAssertTrue(dPostRecovery.didRecover)
        XCTAssertFalse(dPostRecovery.shouldRestartLocation)
        XCTAssertEqual(dPostRecovery.backoffTier, 0)

        // 7. consumeRecoveryLog: true prevents duplicate recovery log on subsequent evaluate()
        _ = wd.evaluate(at: 280.0, backgroundLocationEnabled: true, isLocationUpdating: true, isNavigationActive: false, isVehicleMoving: true)
        let consumedLog = wd.recordLocationCallback(receivedAt: 285.0, accuracyMeters: 10.0, fixAgeSeconds: 0.2, consumeRecoveryLog: true)
        XCTAssertNotNil(consumedLog)
        let dNoDup = wd.evaluate(at: 285.5, backgroundLocationEnabled: true, isLocationUpdating: true, isNavigationActive: false, isVehicleMoving: true)
        XCTAssertFalse(dNoDup.didRecover)
        XCTAssertNil(dNoDup.diagnosticLog)
    }

    func testWatchdogRejectsStaleCachedFixAfterRestartAndPreservesBackoff() {
        var wd = BackgroundGPSWatchdogState()
        wd.reset(at: 100.0)
        // Fresh sample at t=100 (sampleTimestamp=1000)
        _ = wd.recordLocationCallback(
            receivedAt: 100.0, accuracyMeters: 31.77, fixAgeSeconds: 0.08,
            sampleTimestampSec: 1000.0, latitude: 31.29, longitude: 121.45, hasValidSystemSpeed: false
        )
        // 101s~103s: degraded >65m invalid fixes, then 19s silence -> 09:15:40.820 T1 restart
        _ = wd.recordLocationCallback(
            receivedAt: 101.0, accuracyMeters: 74.16, fixAgeSeconds: 0.09,
            sampleTimestampSec: 1001.0, latitude: 31.29, longitude: 121.45, hasValidSystemSpeed: false
        )
        _ = wd.recordLocationCallback(
            receivedAt: 103.0, accuracyMeters: 115.13, fixAgeSeconds: 0.08,
            sampleTimestampSec: 1003.0, latitude: 31.29, longitude: 121.45, hasValidSystemSpeed: false
        )
        let d1 = wd.evaluate(
            at: 122.0, backgroundLocationEnabled: true, isLocationUpdating: true,
            isNavigationActive: false, isVehicleMoving: true, independentWheelSpeedKmh: 23.0
        )
        XCTAssertTrue(d1.shouldRestartLocation)
        XCTAssertEqual(d1.backoffTier, 1)

        // 6ms later: iOS replays stale cached fix (age=22.83s, out-of-order sampleTimestamp=1000.0)
        // MUST NOT report recovery or clear backoff!
        let staleLog = wd.recordLocationCallback(
            receivedAt: 122.006, accuracyMeters: 31.77, fixAgeSeconds: 22.83,
            sampleTimestampSec: 1000.0, latitude: 31.29, longitude: 121.45, hasValidSystemSpeed: false,
            consumeRecoveryLog: true
        )
        XCTAssertNil(staleLog, "Stale cached fix immediately after restart must never reset watchdog backoff")
        XCTAssertEqual(wd.backoffTier, 1)
        XCTAssertEqual(wd.consecutiveRestartCount, 1)

        // 1s later: pre-restart cache with age=4.0s (sampled at 119.0 < restart 122.0) even with monotonic timestamp
        // MUST NOT clear T1 backoff!
        let preRestartCacheLog = wd.recordLocationCallback(
            receivedAt: 123.0, accuracyMeters: 20.0, fixAgeSeconds: 4.0,
            sampleTimestampSec: 1019.0, latitude: 31.29, longitude: 121.45, hasValidSystemSpeed: false,
            consumeRecoveryLog: true
        )
        XCTAssertNil(preRestartCacheLog, "Pre-restart cached fix (sampled before restart) must not clear backoff")
        XCTAssertEqual(wd.backoffTier, 1)

        // Future-skewed timestamp (age=-5.0s) must be rejected and never lock out subsequent valid timestamps
        let futureLog = wd.recordLocationCallback(
            receivedAt: 124.0, accuracyMeters: 5.0, fixAgeSeconds: -5.0,
            sampleTimestampSec: 9999.0, latitude: 31.29, longitude: 121.45, hasValidSystemSpeed: true,
            consumeRecoveryLog: true
        )
        XCTAssertNil(futureLog)

        // 20s later (t=142): still within 45s T1 cooldown -> MUST NOT restart again
        let dSuppressed = wd.evaluate(
            at: 142.0, backgroundLocationEnabled: true, isLocationUpdating: true,
            isNavigationActive: false, isVehicleMoving: true, independentWheelSpeedKmh: 25.0
        )
        XCTAssertFalse(dSuppressed.shouldRestartLocation)
        XCTAssertEqual(dSuppressed.backoffTier, 1)

        // 46s after T1 (t=168): enters T2 restart
        let d2 = wd.evaluate(
            at: 168.0, backgroundLocationEnabled: true, isLocationUpdating: true,
            isNavigationActive: false, isVehicleMoving: true, independentWheelSpeedKmh: 25.0
        )
        XCTAssertTrue(d2.shouldRestartLocation)
        XCTAssertEqual(d2.backoffTier, 2)
        XCTAssertEqual(d2.nextRestartCooldownSec, 90.0, accuracy: 1e-6)

        // Genuine fresh post-restart lock (acc=2.26m, age=0.07s, monotonic timestamp) -> recovers cleanly
        let realRecovery = wd.recordLocationCallback(
            receivedAt: 175.0, accuracyMeters: 2.26, fixAgeSeconds: 0.07,
            sampleTimestampSec: 1075.0, latitude: 31.285, longitude: 121.45, hasValidSystemSpeed: true,
            consumeRecoveryLog: true
        )
        XCTAssertNotNil(realRecovery)
        XCTAssertEqual(wd.backoffTier, 0)
        XCTAssertEqual(wd.consecutiveRestartCount, 0)
    }

    func testWatchdogDetectsCoordinateFreezeAfterTeleportAndRecoversOnReal5HzProgress() {
        var wd = BackgroundGPSWatchdogState()
        wd.reset(at: 100.0)
        // Initial anchor at 31.290000, 121.450000
        _ = wd.recordLocationCallback(
            receivedAt: 100.0, accuracyMeters: 9.4, fixAgeSeconds: 0.08,
            sampleTimestampSec: 1000.0, latitude: 31.290000, longitude: 121.450000, hasValidSystemSpeed: false
        )

        // Simulate 2026-12-30 09:13:17: BLE 29 km/h (~8.05 m/s), GPS fires every second with frozen coordinate.
        // Even if system reports a spurious speed flag while coordinate is frozen, it MUST NOT clear freeze!
        var restartAt: TimeInterval? = nil
        for sec in 1...12 {
            let t = 100.0 + Double(sec)
            _ = wd.recordLocationCallback(
                receivedAt: t, accuracyMeters: 9.4 + Double(sec) * 0.4, fixAgeSeconds: 0.08,
                sampleTimestampSec: 1000.0 + Double(sec),
                latitude: 31.290000, longitude: 121.450000, hasValidSystemSpeed: true,
                consumeRecoveryLog: true
            )
            if sec % 3 == 0 {
                let d = wd.evaluate(
                    at: t, backgroundLocationEnabled: true, isLocationUpdating: true,
                    isNavigationActive: false, isVehicleMoving: true, independentWheelSpeedKmh: 29.0
                )
                if d.shouldRestartLocation {
                    restartAt = t
                    XCTAssertEqual(d.stallReason, .frozenCoordinate)
                    XCTAssertEqual(d.backoffTier, 1)
                    break
                }
            }
        }
        XCTAssertNotNil(restartAt, "Wheel-verified coordinate freeze must trigger fast restart within ~9-12s")
        XCTAssertLessThanOrEqual(restartAt ?? 999.0, 112.0)
        let t1 = restartAt ?? 112.0

        // Single 222m teleport jump at t1+5s, then stays frozen at the jumped location (31.292000, 121.450000).
        // MUST NOT clear T1 AND MUST trigger T2 once 45s cooldown expires (not masked for 184s by 222m netDist)!
        let teleportRecovery = wd.recordLocationCallback(
            receivedAt: t1 + 5.0, accuracyMeters: 21.9, fixAgeSeconds: 0.09,
            sampleTimestampSec: 1000.0 + (t1 - 100.0) + 5.0,
            latitude: 31.292000, longitude: 121.450000, hasValidSystemSpeed: false,
            consumeRecoveryLog: true
        )
        XCTAssertNil(teleportRecovery, "Single large teleport jump must not clear freeze state")
        XCTAssertEqual(wd.backoffTier, 1)

        var t2Triggered = false
        for offset in stride(from: 6.0, through: 51.0, by: 3.0) {
            let t = t1 + offset
            _ = wd.recordLocationCallback(
                receivedAt: t, accuracyMeters: 22.0, fixAgeSeconds: 0.08,
                sampleTimestampSec: 1000.0 + (t - 100.0),
                latitude: 31.292000, longitude: 121.450000, hasValidSystemSpeed: false,
                consumeRecoveryLog: true
            )
            let d = wd.evaluate(
                at: t, backgroundLocationEnabled: true, isLocationUpdating: true,
                isNavigationActive: false, isVehicleMoving: true, independentWheelSpeedKmh: 29.0
            )
            if d.shouldRestartLocation {
                t2Triggered = true
                XCTAssertEqual(d.stallReason, .frozenCoordinate)
                XCTAssertEqual(d.backoffTier, 2)
                XCTAssertGreaterThanOrEqual(offset, 45.0)
                break
            }
        }
        XCTAssertTrue(t2Triggered, "Continued freezing after a 222m teleport must still trigger T2 after 45s cooldown")

        // Genuine 5 Hz real spatial progress without Doppler speed (1.6m per 0.2s -> 16m over 10 steps) clears freeze cleanly
        let baseT = t1 + 55.0
        var recoveredLog: String? = nil
        for i in 1...12 {
            let t = baseT + Double(i) * 0.2
            let lat = 31.292000 + Double(i) * 0.000015 // ~1.67m per step
            if let log = wd.recordLocationCallback(
                receivedAt: t, accuracyMeters: 6.0, fixAgeSeconds: 0.05,
                sampleTimestampSec: 1000.0 + (t - 100.0),
                latitude: lat, longitude: 121.450000, hasValidSystemSpeed: false,
                consumeRecoveryLog: true
            ) {
                recoveredLog = log
                break
            }
        }
        XCTAssertNotNil(recoveredLog, "Genuine continuous 5Hz spatial progress without Doppler speed must recover freeze")
        XCTAssertEqual(wd.backoffTier, 0)
        XCTAssertEqual(wd.consecutiveRestartCount, 0)
    }

    func testWatchdogFreezeDetectorDoesNotFalseTriggerOnLowSpeedNoWheelSpeedOrCallbackSilence() {
        var wd = BackgroundGPSWatchdogState()
        wd.reset(at: 100.0)
        _ = wd.recordLocationCallback(
            receivedAt: 100.0, accuracyMeters: 10.0, fixAgeSeconds: 0.08,
            sampleTimestampSec: 1000.0, latitude: 31.290000, longitude: 121.450000, hasValidSystemSpeed: false
        )

        // Case 1: Low-speed crawl (5 km/h < 8 km/h) -> never triggers freeze
        for sec in stride(from: 3.0, through: 21.0, by: 3.0) {
            let t = 100.0 + sec
            _ = wd.recordLocationCallback(
                receivedAt: t, accuracyMeters: 10.0, fixAgeSeconds: 0.08,
                sampleTimestampSec: 1000.0 + sec, latitude: 31.290000, longitude: 121.450000, hasValidSystemSpeed: false
            )
            let d = wd.evaluate(
                at: t, backgroundLocationEnabled: true, isLocationUpdating: true,
                isNavigationActive: false, isVehicleMoving: true, independentWheelSpeedKmh: 5.0
            )
            XCTAssertFalse(d.shouldRestartLocation)
        }

        // Case 2: No independent wheel speed (nil) -> never triggers freeze when callbacks remain fresh & <=65m
        for sec in stride(from: 24.0, through: 42.0, by: 3.0) {
            let t = 100.0 + sec
            _ = wd.recordLocationCallback(
                receivedAt: t, accuracyMeters: 10.0, fixAgeSeconds: 0.08,
                sampleTimestampSec: 1000.0 + sec, latitude: 31.290000, longitude: 121.450000, hasValidSystemSpeed: false
            )
            let d = wd.evaluate(
                at: t, backgroundLocationEnabled: true, isLocationUpdating: true,
                isNavigationActive: false, isVehicleMoving: true, independentWheelSpeedKmh: nil
            )
            XCTAssertFalse(d.shouldRestartLocation)
        }

        // Case 3: Complete callback silence in navigation mode (no fresh coord in window)
        // MUST follow normal 15s + 10s nav stall contract, NOT trigger .frozenCoordinate at 9s!
        var wdNav = BackgroundGPSWatchdogState()
        wdNav.reset(at: 200.0)
        _ = wdNav.recordLocationCallback(
            receivedAt: 200.0, accuracyMeters: 10.0, fixAgeSeconds: 0.08,
            sampleTimestampSec: 2000.0, latitude: 31.290000, longitude: 121.450000, hasValidSystemSpeed: false
        )
        for sec in stride(from: 3.0, through: 15.0, by: 3.0) {
            let d = wdNav.evaluate(
                at: 200.0 + sec, backgroundLocationEnabled: true, isLocationUpdating: true,
                isNavigationActive: true, isVehicleMoving: true, independentWheelSpeedKmh: 30.0
            )
            XCTAssertFalse(d.shouldRestartLocation, "Callback silence must not bypass nav 15s+10s via freeze detector")
        }

        // Case 4: 4s-cadence normal movement (~32m every 4s at 29 km/h) MUST NOT false-trigger freeze!
        var wd4s = BackgroundGPSWatchdogState()
        wd4s.reset(at: 300.0)
        _ = wd4s.recordLocationCallback(
            receivedAt: 300.0, accuracyMeters: 8.0, fixAgeSeconds: 0.05,
            sampleTimestampSec: 3000.0, latitude: 31.290000, longitude: 121.450000, hasValidSystemSpeed: false
        )
        for sec in 1...16 {
            let t = 300.0 + Double(sec)
            if sec % 4 == 0 {
                let lat = 31.290000 + Double(sec / 4) * 0.00029 // ~32m every 4s
                _ = wd4s.recordLocationCallback(
                    receivedAt: t, accuracyMeters: 8.0, fixAgeSeconds: 0.05,
                    sampleTimestampSec: 3000.0 + Double(sec), latitude: lat, longitude: 121.450000, hasValidSystemSpeed: false
                )
            }
            if sec % 3 == 0 {
                let d = wd4s.evaluate(
                    at: t, backgroundLocationEnabled: true, isLocationUpdating: true,
                    isNavigationActive: false, isVehicleMoving: true, independentWheelSpeedKmh: 29.0
                )
                XCTAssertFalse(d.shouldRestartLocation, "Normal 4s-cadence movement must never false-trigger freeze")
            }
        }

        // Case 5: First valid fix after 9s silence MUST NOT immediately trigger freeze (requires >=2 stagnant cluster samples)
        var wdSilentThenGood = BackgroundGPSWatchdogState()
        wdSilentThenGood.reset(at: 400.0)
        _ = wdSilentThenGood.recordLocationCallback(
            receivedAt: 400.0, accuracyMeters: 8.0, fixAgeSeconds: 0.05,
            sampleTimestampSec: 4000.0, latitude: 31.290000, longitude: 121.450000, hasValidSystemSpeed: false
        )
        for sec in [3.0, 6.0] {
            _ = wdSilentThenGood.evaluate(
                at: 400.0 + sec, backgroundLocationEnabled: true, isLocationUpdating: true,
                isNavigationActive: false, isVehicleMoving: true, independentWheelSpeedKmh: 29.0
            )
        }
        _ = wdSilentThenGood.recordLocationCallback(
            receivedAt: 409.0, accuracyMeters: 5.0, fixAgeSeconds: 0.05,
            sampleTimestampSec: 4009.0, latitude: 31.290650, longitude: 121.450000, hasValidSystemSpeed: false
        )
        let dFirstGood = wdSilentThenGood.evaluate(
            at: 409.0, backgroundLocationEnabled: true, isLocationUpdating: true,
            isNavigationActive: false, isVehicleMoving: true, independentWheelSpeedKmh: 29.0
        )
        XCTAssertFalse(dFirstGood.shouldRestartLocation, "First good fix returning after 9s silence must not trigger freeze")

        // Case 6: 70m overspeed jump in 1s (>45m/s, <=80m) followed by continued freeze MUST still trigger T2 after 45s
        var wd70m = BackgroundGPSWatchdogState()
        wd70m.reset(at: 500.0)
        _ = wd70m.recordLocationCallback(
            receivedAt: 500.0, accuracyMeters: 10.0, fixAgeSeconds: 0.05,
            sampleTimestampSec: 5000.0, latitude: 31.290000, longitude: 121.450000, hasValidSystemSpeed: false
        )
        // Trigger T1 freeze at t=512
        for sec in 1...12 {
            let t = 500.0 + Double(sec)
            _ = wd70m.recordLocationCallback(
                receivedAt: t, accuracyMeters: 10.0, fixAgeSeconds: 0.05,
                sampleTimestampSec: 5000.0 + Double(sec), latitude: 31.290000, longitude: 121.450000, hasValidSystemSpeed: false
            )
            if sec % 3 == 0 {
                _ = wd70m.evaluate(
                    at: t, backgroundLocationEnabled: true, isLocationUpdating: true,
                    isNavigationActive: false, isVehicleMoving: true, independentWheelSpeedKmh: 29.0
                )
            }
        }
        XCTAssertEqual(wd70m.backoffTier, 1)
        // 1s later: 70m overspeed jump (70m/s > 45m/s), then stays frozen at new coord
        _ = wd70m.recordLocationCallback(
            receivedAt: 513.0, accuracyMeters: 12.0, fixAgeSeconds: 0.05,
            sampleTimestampSec: 5013.0, latitude: 31.290630, longitude: 121.450000, hasValidSystemSpeed: false
        )
        var t2After70m = false
        for offset in stride(from: 15.0, through: 60.0, by: 3.0) {
            let t = 500.0 + offset
            _ = wd70m.recordLocationCallback(
                receivedAt: t, accuracyMeters: 12.0, fixAgeSeconds: 0.05,
                sampleTimestampSec: 5000.0 + offset, latitude: 31.290630, longitude: 121.450000, hasValidSystemSpeed: false
            )
            let d = wd70m.evaluate(
                at: t, backgroundLocationEnabled: true, isLocationUpdating: true,
                isNavigationActive: false, isVehicleMoving: true, independentWheelSpeedKmh: 29.0
            )
            if d.shouldRestartLocation {
                t2After70m = true
                XCTAssertEqual(d.backoffTier, 2)
                break
            }
        }
        XCTAssertTrue(t2After70m, "Overspeed 70m jump followed by freeze must not mask T2 restart")

        // Case 7: Invalid coordinate (isCoordinateValid: false) with good accuracy MUST NOT clear ordinary stall backoff
        var wdInvalidCoord = BackgroundGPSWatchdogState()
        wdInvalidCoord.reset(at: 600.0)
        let dStall = wdInvalidCoord.evaluate(
            at: 616.0, backgroundLocationEnabled: true, isLocationUpdating: true,
            isNavigationActive: false, isVehicleMoving: true
        )
        XCTAssertTrue(dStall.shouldRestartLocation)
        let badCoordRecovery = wdInvalidCoord.recordLocationCallback(
            receivedAt: 618.0, accuracyMeters: 5.0, fixAgeSeconds: 0.05,
            sampleTimestampSec: 6018.0, latitude: nil, longitude: nil, isCoordinateValid: false,
            consumeRecoveryLog: true
        )
        XCTAssertNil(badCoordRecovery, "Invalid coordinate must never clear ordinary stall backoff")
        XCTAssertEqual(wdInvalidCoord.backoffTier, 1)

        // Case 8: 4s-cadence stagnant coordinate at 29 km/h MUST still trigger T1 freeze and T2 after 45s cooldown
        var wd4sFrozen = BackgroundGPSWatchdogState()
        wd4sFrozen.reset(at: 700.0)
        _ = wd4sFrozen.recordLocationCallback(
            receivedAt: 700.0, accuracyMeters: 10.0, fixAgeSeconds: 0.08,
            sampleTimestampSec: 7000.0, latitude: 31.290000, longitude: 121.450000, hasValidSystemSpeed: false
        )
        var t1At4s: TimeInterval? = nil
        var t2At4s: TimeInterval? = nil
        for sec in 1...66 {
            let t = 700.0 + Double(sec)
            if sec % 4 == 0 {
                _ = wd4sFrozen.recordLocationCallback(
                    receivedAt: t, accuracyMeters: 10.0, fixAgeSeconds: 0.08,
                    sampleTimestampSec: 7000.0 + Double(sec), latitude: 31.290000, longitude: 121.450000,
                    hasValidSystemSpeed: false, consumeRecoveryLog: true
                )
            }
            if sec % 3 == 0 {
                let d = wd4sFrozen.evaluate(
                    at: t, backgroundLocationEnabled: true, isLocationUpdating: true,
                    isNavigationActive: false, isVehicleMoving: true, independentWheelSpeedKmh: 29.0
                )
                if d.shouldRestartLocation {
                    XCTAssertEqual(d.stallReason, .frozenCoordinate)
                    if t1At4s == nil {
                        t1At4s = t
                        XCTAssertEqual(d.backoffTier, 1)
                    } else if t2At4s == nil {
                        t2At4s = t
                        XCTAssertEqual(d.backoffTier, 2)
                        XCTAssertGreaterThanOrEqual(t - (t1At4s ?? t), 45.0)
                        break
                    }
                }
            }
        }
        XCTAssertNotNil(t1At4s, "4s-cadence stagnant coordinate must trigger T1 freeze restart")
        XCTAssertNotNil(t2At4s, "4s-cadence stagnant coordinate must trigger T2 after 45s cooldown")
    }

    // MARK: - Suite 9: Exact Real-Log Timeline Replay (NinebotDash-Log-20261224-130728.txt)

    func testRealLog20261224TimelineReplay() {
        let hub = makeIsolatedHub()
        hub.config.autoStopOnPowerOffEnabled = true
        let t0: TimeInterval = 1_766_552_042.0 // 12:54:02
        let u0: TimeInterval = 5000.0

        // 12:54:02.167 ~ 12:54:03.607: BLE authenticated, power state still `.unknown` for 1.44s -> MUST NOT start trip
        _ = hub.ingestTelemetry(LiveRideTelemetryInput(
            snapshot: makeSnapshot(speedKmh: 0.0, vehicleMainPowerOn: nil, bleConnected: true, timestamp: t0),
            monotonicUptimeSec: u0, wallTimestampSec: t0,
            isStreaming: false, isLiveSession: true, ninebotBleConnected: true, vehiclePowerState: .unknown
        ))
        XCTAssertFalse(hub.isSessionActive)

        // 12:54:03.607: DIS 0xB2=0x9943 -> `.poweredOff` (locked) even with streaming/dashboard -> MUST NOT start trip
        var lockedSnap = makeSnapshot(speedKmh: 0.0, vehicleMainPowerOn: false, bleConnected: true, timestamp: t0 + 1.5)
        lockedSnap.dashboardConnected = true
        _ = hub.ingestTelemetry(LiveRideTelemetryInput(
            snapshot: lockedSnap,
            monotonicUptimeSec: u0 + 1.5, wallTimestampSec: t0 + 1.5,
            isStreaming: true, isLiveSession: true, ninebotBleConnected: true, vehiclePowerState: .poweredOff
        ))
        XCTAssertFalse(hub.isSessionActive)

        // 12:55:23.333: Standby wake-up -> DIS 0xB2=0x5941 (`.poweredOn`) -> starts trip without requiring streaming
        let rideStartOffset: TimeInterval = 81.0
        _ = hub.ingestTelemetry(LiveRideTelemetryInput(
            snapshot: makeSnapshot(speedKmh: 1.0, powerWatts: 0.0, voltageV: 50.6, soc: 80, altitudeMeters: 12.0, hasValidAltitude: true, altitudeSource: .gps, hasGPSFix: true, vehicleMainPowerOn: true, bleConnected: true, timestamp: t0 + rideStartOffset),
            monotonicUptimeSec: u0 + rideStartOffset, wallTimestampSec: t0 + rideStartOffset,
            isStreaming: false, isLiveSession: true, gpsSpeedValid: true, gpsAgeSeconds: 0.1,
            ninebotBleConnected: true, powerSource: .vehicleBLE, powerAgeSeconds: 0.1,
            coordinateSample: LiveTrackCoordinateSample(latitude: 31.2300, longitude: 121.4700, altitudeMeters: 12.0, fixUptimeSec: u0 + rideStartOffset, sampleTimestampSec: t0 + rideStartOffset, isValidFix: true),
            vehiclePowerState: .poweredOn
        ))
        XCTAssertTrue(hub.isSessionActive)
        XCTAssertTrue(hub.hasEverConnectedValidVehicleInCurrentSession)
        XCTAssertFalse(hub.shouldArchiveOnStopStreaming)

        // 12:57:08 ~ 12:58:18 (70s GPS dropout): exact logged BLE speeds (30..47..11 km/h) & powers (603..2300W, -301W regen)
        let dropoutSamples: [(Double, Double)] = [
            (30, 1200), (33, 1000), (33, 1000), (31, 817), (30, 810),
            (35, 1800), (41, 2100), (44, 2200), (44, 2300), (45, 2200),
            (47, 2200), (46, 1000), (33, 603), (24, -301), (11, 431)
        ]
        for sec in 0..<70 {
            let offset = rideStartOffset + 10.0 + Double(sec)
            let pair = dropoutSamples[min(sec / 5, dropoutSamples.count - 1)]
            _ = hub.ingestTelemetry(LiveRideTelemetryInput(
                snapshot: makeSnapshot(speedKmh: pair.0, powerWatts: pair.1, voltageV: 50.2, soc: 79, altitudeMeters: 0.0, hasValidAltitude: false, altitudeSource: .unknown, hasGPSFix: false, vehicleMainPowerOn: true, bleConnected: true, timestamp: t0 + offset),
                monotonicUptimeSec: u0 + offset, wallTimestampSec: t0 + offset,
                isStreaming: true, isLiveSession: true, gpsSpeedValid: false, gpsAgeSeconds: Double(sec + 1),
                ninebotBleConnected: true, powerSource: .vehicleBLE, powerAgeSeconds: 0.1,
                coordinateSample: nil,
                vehiclePowerState: .poweredOn
            ))
        }

        // 12:58:18: GPS recovers
        let recoverOffset = rideStartOffset + 80.0
        _ = hub.ingestTelemetry(LiveRideTelemetryInput(
            snapshot: makeSnapshot(speedKmh: 21.0, powerWatts: 1200.0, voltageV: 50.0, soc: 78, altitudeMeters: 12.5, hasValidAltitude: true, altitudeSource: .gps, hasGPSFix: true, vehicleMainPowerOn: true, bleConnected: true, timestamp: t0 + recoverOffset),
            monotonicUptimeSec: u0 + recoverOffset, wallTimestampSec: t0 + recoverOffset,
            isStreaming: true, isLiveSession: true, gpsSpeedValid: true, gpsAgeSeconds: 0.1,
            ninebotBleConnected: true, powerSource: .vehicleBLE, powerAgeSeconds: 0.1,
            coordinateSample: LiveTrackCoordinateSample(latitude: 31.2360, longitude: 121.4700, altitudeMeters: 12.5, fixUptimeSec: u0 + recoverOffset, sampleTimestampSec: t0 + recoverOffset, isValidFix: true),
            vehiclePowerState: .poweredOn
        ))

        // 12:59:41: 0x71/0xFF stops streaming -> vehicle-backed session MUST NOT archive on stop_streaming
        XCTAssertFalse(hub.shouldArchiveOnStopStreaming)
        XCTAssertNil(hub.evaluatePowerOffAutoStop(isStreaming: false, bleConnected: true, vehiclePowerState: .poweredOn, isSimulated: false, at: u0 + recoverOffset + 1.0))

        // 12:59:44: DIS 0xB2 -> `.poweredOff` -> archives after 5s debounce
        XCTAssertNil(hub.evaluatePowerOffAutoStop(isStreaming: false, bleConnected: true, vehiclePowerState: .poweredOff, isSimulated: false, at: u0 + recoverOffset + 4.0))
        let action = hub.evaluatePowerOffAutoStop(isStreaming: false, bleConnected: true, vehiclePowerState: .poweredOff, isSimulated: false, at: u0 + recoverOffset + 9.5)
        XCTAssertEqual(action?.reason, .vehiclePoweredOff)
        XCTAssertNotNil(action?.archivedTrip)
        XCTAssertFalse(hub.isSessionActive)

        // 13:03:34 ~ 13:04:35: Reconnect with `.unknown` for 3.78s then `.poweredOff` -> MUST NOT false-start
        _ = hub.ingestTelemetry(LiveRideTelemetryInput(
            snapshot: makeSnapshot(speedKmh: 0.0, vehicleMainPowerOn: nil, bleConnected: true, timestamp: t0 + 572.0),
            monotonicUptimeSec: u0 + 572.0, wallTimestampSec: t0 + 572.0,
            isStreaming: false, isLiveSession: true, ninebotBleConnected: true, vehiclePowerState: .unknown
        ))
        XCTAssertFalse(hub.isSessionActive)
    }

    // MARK: - Suite 10: P1-1 Unified Valid-Vehicle Trip Flag & Auto-Archive Eligibility

    func testExternalControllerTripStopStreamingThenDisconnectAutoArchivesAfter5s() {
        let hub = makeIsolatedHub()
        hub.config.autoStopOnPowerOffEnabled = true
        let baseWall: TimeInterval = 1_766_600_000.0
        let baseUptime: TimeInterval = 6000.0

        // External controller connected without vehicle BLE -> arms valid-vehicle trip & auto-stop
        for sec in 0..<25 {
            let wall = baseWall + Double(sec)
            let uptime = baseUptime + Double(sec)
            let snap = makeSnapshot(
                speedKmh: 28.0,
                powerWatts: 1100.0,
                voltageV: 72.0,
                vehicleMainPowerOn: nil,
                bleConnected: false,
                telemetrySource: .externalController,
                timestamp: wall
            )
            _ = hub.ingestTelemetry(LiveRideTelemetryInput(
                snapshot: snap,
                monotonicUptimeSec: uptime,
                wallTimestampSec: wall,
                isStreaming: true,
                isLiveSession: true,
                bmsConnected: false,
                ninebotBleConnected: false,
                powerSource: .externalController,
                powerAgeSeconds: 0.2,
                vehiclePowerState: .unknown
            ))
        }

        XCTAssertTrue(hub.isSessionActive)
        XCTAssertTrue(hub.hasEverConnectedValidVehicleInCurrentSession)
        XCTAssertFalse(hub.shouldArchiveOnStopStreaming)

        // stop_streaming while external controller stays connected -> keeps recording
        XCTAssertNil(hub.evaluatePowerOffAutoStop(
            isStreaming: false,
            bleConnected: false,
            vehiclePowerState: .unknown,
            isSimulated: false,
            at: baseUptime + 26.0,
            externalControllerConnected: true,
            bmsConnected: false,
            hasValidVehicleSpeed: false
        ))
        XCTAssertTrue(hub.isSessionActive)

        // External controller disconnects -> 3s stays active, 5.5s auto-archives
        XCTAssertNil(hub.evaluatePowerOffAutoStop(
            isStreaming: false,
            bleConnected: false,
            vehiclePowerState: .unknown,
            isSimulated: false,
            at: baseUptime + 30.0,
            externalControllerConnected: false,
            bmsConnected: false,
            hasValidVehicleSpeed: false
        ))
        XCTAssertNil(hub.evaluatePowerOffAutoStop(
            isStreaming: false,
            bleConnected: false,
            vehiclePowerState: .unknown,
            isSimulated: false,
            at: baseUptime + 33.0,
            externalControllerConnected: false,
            bmsConnected: false,
            hasValidVehicleSpeed: false
        ))
        let triggered = hub.evaluatePowerOffAutoStop(
            isStreaming: false,
            bleConnected: false,
            vehiclePowerState: .unknown,
            isSimulated: false,
            at: baseUptime + 35.5,
            externalControllerConnected: false,
            bmsConnected: false,
            hasValidVehicleSpeed: false
        )
        XCTAssertEqual(triggered?.reason, .bleDisconnected)
        XCTAssertNotNil(triggered?.archivedTrip)
        XCTAssertFalse(hub.isSessionActive)
    }

    func testStandaloneBMSTripStopStreamingThenDisconnectAutoArchivesAfter5s() {
        let hub = makeIsolatedHub()
        hub.config.autoStopOnPowerOffEnabled = true
        let baseWall: TimeInterval = 1_766_601_000.0
        let baseUptime: TimeInterval = 6200.0

        // Standalone smart BMS with fresh telemetry -> arms valid-vehicle trip & auto-stop
        for sec in 0..<25 {
            let wall = baseWall + Double(sec)
            let uptime = baseUptime + Double(sec)
            var bmsTel = BMSTelemetry()
            bmsTel.socPercent = 85
            bmsTel.packVoltageVolts = 73.5
            bmsTel.currentAmps = -12.0
            bmsTel.dischargePowerWatts = 900.0
            bmsTel.lastUpdatedUptime = uptime
            bmsTel.powerUpdatedUptime = uptime
            hub.updateBMSTelemetry(bmsTel, connected: true, at: wall, monotonicUptime: uptime)

            let snap = makeSnapshot(
                speedKmh: 22.0,
                powerWatts: 900.0,
                voltageV: 73.5,
                soc: 85,
                vehicleMainPowerOn: nil,
                bleConnected: false,
                telemetrySource: .gpsIMU,
                timestamp: wall
            )
            _ = hub.ingestTelemetry(LiveRideTelemetryInput(
                snapshot: snap,
                monotonicUptimeSec: uptime,
                wallTimestampSec: wall,
                isStreaming: true,
                isLiveSession: true,
                gpsSpeedValid: true,
                gpsAgeSeconds: 0.2,
                bmsConnected: true,
                ninebotBleConnected: false,
                powerSource: .smartBMS,
                powerAgeSeconds: 0.2,
                vehiclePowerState: .unknown
            ))
        }

        XCTAssertTrue(hub.isSessionActive)
        XCTAssertTrue(hub.hasEverConnectedValidVehicleInCurrentSession)
        XCTAssertFalse(hub.shouldArchiveOnStopStreaming)

        // stop_streaming while BMS stays connected -> keeps recording
        XCTAssertNil(hub.evaluatePowerOffAutoStop(
            isStreaming: false,
            bleConnected: false,
            vehiclePowerState: .unknown,
            isSimulated: false,
            at: baseUptime + 26.0,
            externalControllerConnected: false,
            bmsConnected: true,
            hasValidVehicleSpeed: false
        ))
        XCTAssertTrue(hub.isSessionActive)

        // BMS disconnects -> 5s debounce auto-archive
        XCTAssertNil(hub.evaluatePowerOffAutoStop(
            isStreaming: false,
            bleConnected: false,
            vehiclePowerState: .unknown,
            isSimulated: false,
            at: baseUptime + 30.0,
            externalControllerConnected: false,
            bmsConnected: false,
            hasValidVehicleSpeed: false
        ))
        let triggered = hub.evaluatePowerOffAutoStop(
            isStreaming: false,
            bleConnected: false,
            vehiclePowerState: .unknown,
            isSimulated: false,
            at: baseUptime + 35.5,
            externalControllerConnected: false,
            bmsConnected: false,
            hasValidVehicleSpeed: false
        )
        XCTAssertEqual(triggered?.reason, .bleDisconnected)
        XCTAssertNotNil(triggered?.archivedTrip)
        XCTAssertFalse(hub.isSessionActive)
    }

    func testUnknownPowerVehicleBLEWithValidSpeedStopStreamingThenDisconnectAutoArchivesAfter5s() {
        let hub = makeIsolatedHub()
        hub.config.autoStopOnPowerOffEnabled = true
        let baseWall: TimeInterval = 1_766_602_000.0
        let baseUptime: TimeInterval = 6400.0

        // Older vehicle BLE without DIS power bit (.unknown) but valid moving speed -> arms valid-vehicle trip
        for sec in 0..<25 {
            let wall = baseWall + Double(sec)
            let uptime = baseUptime + Double(sec)
            let snap = makeSnapshot(
                speedKmh: 20.0,
                powerWatts: 750.0,
                voltageV: 54.0,
                vehicleMainPowerOn: nil,
                bleConnected: true,
                telemetrySource: .vehicleBLE,
                timestamp: wall
            )
            _ = hub.ingestTelemetry(LiveRideTelemetryInput(
                snapshot: snap,
                monotonicUptimeSec: uptime,
                wallTimestampSec: wall,
                isStreaming: true,
                isLiveSession: true,
                ninebotBleConnected: true,
                powerSource: .vehicleBLE,
                powerAgeSeconds: 0.2,
                vehiclePowerState: .unknown
            ))
        }

        XCTAssertTrue(hub.isSessionActive)
        XCTAssertTrue(hub.hasEverConnectedValidVehicleInCurrentSession)
        XCTAssertFalse(hub.shouldArchiveOnStopStreaming)

        // stop_streaming while BLE stays connected with valid speed -> keeps recording
        XCTAssertNil(hub.evaluatePowerOffAutoStop(
            isStreaming: false,
            bleConnected: true,
            vehiclePowerState: .unknown,
            isSimulated: false,
            at: baseUptime + 26.0,
            externalControllerConnected: false,
            bmsConnected: false,
            hasValidVehicleSpeed: true
        ))
        XCTAssertTrue(hub.isSessionActive)

        // BLE disconnects -> 5s debounce auto-archive
        XCTAssertNil(hub.evaluatePowerOffAutoStop(
            isStreaming: false,
            bleConnected: false,
            vehiclePowerState: .unknown,
            isSimulated: false,
            at: baseUptime + 30.0,
            externalControllerConnected: false,
            bmsConnected: false,
            hasValidVehicleSpeed: false
        ))
        let triggered = hub.evaluatePowerOffAutoStop(
            isStreaming: false,
            bleConnected: false,
            vehiclePowerState: .unknown,
            isSimulated: false,
            at: baseUptime + 35.5,
            externalControllerConnected: false,
            bmsConnected: false,
            hasValidVehicleSpeed: false
        )
        XCTAssertEqual(triggered?.reason, .bleDisconnected)
        XCTAssertNotNil(triggered?.archivedTrip)
        XCTAssertFalse(hub.isSessionActive)
    }

    func testAutoStopDisabledNeverAutoArchivesOnExternalControllerOrBMSDisconnect() {
        let hub = makeIsolatedHub()
        hub.config.autoStopOnPowerOffEnabled = false
        let baseWall: TimeInterval = 1_766_603_000.0
        let baseUptime: TimeInterval = 6600.0

        _ = hub.ingestTelemetry(LiveRideTelemetryInput(
            snapshot: makeSnapshot(
                speedKmh: 25.0, powerWatts: 1000.0, voltageV: 72.0,
                vehicleMainPowerOn: nil, bleConnected: false, telemetrySource: .externalController, timestamp: baseWall
            ),
            monotonicUptimeSec: baseUptime,
            wallTimestampSec: baseWall,
            isStreaming: true,
            isLiveSession: true,
            ninebotBleConnected: false,
            powerSource: .externalController,
            powerAgeSeconds: 0.1,
            vehiclePowerState: .unknown
        ))
        XCTAssertTrue(hub.isSessionActive)

        XCTAssertNil(hub.evaluatePowerOffAutoStop(
            isStreaming: false, bleConnected: false, vehiclePowerState: .unknown, isSimulated: false,
            at: baseUptime + 2.0, externalControllerConnected: false
        ))
        XCTAssertNil(hub.evaluatePowerOffAutoStop(
            isStreaming: false, bleConnected: false, vehiclePowerState: .unknown, isSimulated: false,
            at: baseUptime + 15.0, externalControllerConnected: false
        ))
        XCTAssertTrue(hub.isSessionActive)
    }

    // MARK: - Suite 11: P1-2 Duplicate Cached GPS Within Freshness Window & Jittery Background Timer

    func testDuplicateCachedGPSWithinFreshnessWindowAndJitteryTimerPreserve1HzTelemetry() {
        let hub = makeIsolatedHub()
        let baseWall: TimeInterval = 1_766_604_000.0
        let baseUptime: TimeInterval = 7000.0

        // Phase A (t=0..3s @ 5 Hz): Duplicate cached GPS coordinate (same lat/lon & fixUptimeSec) while
        // `gpsAgeSeconds` is still fresh (< 3s) and BLE speed/power updates continuously.
        // Without the `didPersistValidGPSPoint` fix, t=1s, 2s, 3s would be dropped!
        let cachedCoord = LiveTrackCoordinateSample(
            latitude: 31.2300,
            longitude: 121.4700,
            altitudeMeters: 15.0,
            fixUptimeSec: baseUptime,
            sampleTimestampSec: baseWall,
            isValidFix: true
        )
        for tick in 0...15 { // 0.0s .. 3.0s at 5 Hz
            let elapsed = Double(tick) * 0.2
            let wall = baseWall + elapsed
            let uptime = baseUptime + elapsed
            let snap = makeSnapshot(
                speedKmh: 30.0 + elapsed,
                powerWatts: 1200.0 + elapsed * 50.0,
                voltageV: 74.0,
                altitudeMeters: 15.0,
                hasValidAltitude: true,
                altitudeSource: .gps,
                hasGPSFix: true,
                timestamp: wall
            )
            _ = hub.ingestTelemetry(LiveRideTelemetryInput(
                snapshot: snap,
                monotonicUptimeSec: uptime,
                wallTimestampSec: wall,
                isStreaming: true,
                isLiveSession: true,
                gpsSpeedValid: true,
                gpsAgeSeconds: elapsed, // fresh (< 3.0s)
                ninebotBleConnected: true,
                powerSource: .vehicleBLE,
                powerAgeSeconds: 0.1,
                coordinateSample: cachedCoord,
                vehiclePowerState: .poweredOn
            ))
        }

        // Phase B (jittery background intervals during GPS loss: 0.8s, 1.3s, 2.2s, 0.8s, 1.3s, 2.2s)
        let jitterSteps: [Double] = [0.8, 1.3, 2.2, 0.8, 1.3, 2.2]
        var cursor: Double = 3.0
        for step in jitterSteps {
            cursor += step
            let wall = baseWall + cursor
            let uptime = baseUptime + cursor
            let snap = makeSnapshot(
                speedKmh: 34.0,
                powerWatts: 1300.0,
                voltageV: 73.8,
                altitudeMeters: 0.0,
                hasValidAltitude: false,
                altitudeSource: .unknown,
                hasGPSFix: false,
                timestamp: wall
            )
            _ = hub.ingestTelemetry(LiveRideTelemetryInput(
                snapshot: snap,
                monotonicUptimeSec: uptime,
                wallTimestampSec: wall,
                isStreaming: true,
                isLiveSession: true,
                gpsSpeedValid: false,
                gpsAgeSeconds: cursor,
                ninebotBleConnected: true,
                powerSource: .vehicleBLE,
                powerAgeSeconds: 0.1,
                coordinateSample: nil,
                vehiclePowerState: .poweredOn
            ))
        }

        let trip = hub.finalizeAndArchiveRecordedTrip(at: baseWall + cursor + 1.0, reason: "test_dup_gps")!
        // Phase A (0..3s): 1 valid GPS point at t=0 + 3 coordinate-less fallback points at t=1, 2, 3 -> 4 points in [0, 3.0]
        let phaseAPoints = trip.trackPoints.filter { $0.timestamp <= baseWall + 3.05 }
        XCTAssertEqual(phaseAPoints.count, 4)
        XCTAssertTrue(phaseAPoints[0].hasValidCoordinate)
        XCTAssertFalse(phaseAPoints[1].hasValidCoordinate)
        XCTAssertFalse(phaseAPoints[2].hasValidCoordinate)
        XCTAssertFalse(phaseAPoints[3].hasValidCoordinate)

        // Verify no consecutive points are closer than 0.9s (never exceeds 1 Hz)
        for i in 1..<trip.trackPoints.count {
            let dt = trip.trackPoints[i].timestamp - trip.trackPoints[i - 1].timestamp
            XCTAssertGreaterThanOrEqual(dt, 0.95)
        }
        // Phase B spans 8.6s with jittery ticks -> must record >= 4 points (never dropped) and <= 9 points (never > 1 Hz)
        let phaseBPoints = trip.trackPoints.filter { $0.timestamp > baseWall + 3.05 }
        XCTAssertGreaterThanOrEqual(phaseBPoints.count, 4)
        XCTAssertLessThanOrEqual(phaseBPoints.count, 9)
    }

    // MARK: - Suite 12: P2-3 Unified 3.0m Hysteresis (Barometric + Source Switch Parity)

    func testUnified3mHysteresisBarometricAndSourceSwitchLiveVsSplitParity() {
        // Confirm unified 3.0m default across accumulator & split config
        XCTAssertEqual(RideElevationAccumulator.defaultElevationHysteresisMeters, 3.0, accuracy: 1e-9)
        XCTAssertEqual(RideElevationAccumulator.defaultBarometricHysteresisMeters, 3.0, accuracy: 1e-9)
        XCTAssertEqual(RideElevationAccumulator.defaultGPSHysteresisMeters, 3.0, accuracy: 1e-9)
        XCTAssertEqual(RideSplitConfig.default.elevationHysteresisMeters, 3.0, accuracy: 1e-9)

        let hub = makeIsolatedHub()
        let baseWall: TimeInterval = 1_766_605_000.0
        let baseUptime: TimeInterval = 7500.0

        // Barometric climb (+3.2m, +3.5m, -3.4m) followed by smooth source switch to GPS (same elevation level, then +4.0m)
        let profile: [(Double, RideAltitudeSource)] = [
            (20.0, .barometric),
            (21.5, .barometric),
            (23.2, .barometric), // +3.2m (>= 3.0m)
            (25.0, .barometric),
            (26.7, .barometric), // +3.5m (>= 3.0m)
            (25.0, .barometric),
            (23.3, .barometric), // -3.4m (>= 3.0m)
            (23.3, .gps),        // source switch with aligned altitude -> anchor rebuilt at 23.3m
            (25.5, .gps),
            (27.3, .gps)         // +4.0m (>= 3.0m)
        ]

        for (i, step) in profile.enumerated() {
            let wall = baseWall + Double(i) * 2.0
            let uptime = baseUptime + Double(i) * 2.0
            let coord = LiveTrackCoordinateSample(
                latitude: 31.2300 + Double(i) * 0.0002,
                longitude: 121.4700,
                altitudeMeters: step.0,
                fixUptimeSec: uptime,
                sampleTimestampSec: wall,
                isValidFix: true
            )
            let snap = makeSnapshot(
                speedKmh: 36.0,
                powerWatts: 1000.0,
                voltageV: 72.0,
                altitudeMeters: step.0,
                hasValidAltitude: true,
                altitudeSource: step.1,
                hasGPSFix: true,
                timestamp: wall
            )
            _ = hub.ingestTelemetry(LiveRideTelemetryInput(
                snapshot: snap,
                monotonicUptimeSec: uptime,
                wallTimestampSec: wall,
                isStreaming: true,
                isLiveSession: true,
                gpsSpeedValid: true,
                gpsAgeSeconds: 0.1,
                ninebotBleConnected: true,
                powerSource: .vehicleBLE,
                powerAgeSeconds: 0.1,
                coordinateSample: coord,
                vehiclePowerState: .poweredOn
            ))
        }

        let trip = hub.finalizeAndArchiveRecordedTrip(at: baseWall + 20.0, reason: "test_baro_parity")!
        let splitReport = RideSplitAnalyzer.analyze(trip: trip, config: RideSplitConfig(splitLengthKm: 5.0))
        let splitGain = splitReport.segments.compactMap(\.elevationGainMeters).reduce(0.0, +)
        let splitLoss = splitReport.segments.compactMap(\.elevationLossMeters).reduce(0.0, +)

        // Expected gain = 3.2 + 3.5 + 4.0 = 10.7m, loss = 3.4m; live & historical split must match identically!
        XCTAssertEqual(trip.summary.elevationGainMeters ?? 0.0, 10.7, accuracy: 0.05)
        XCTAssertEqual(trip.summary.elevationLossMeters ?? 0.0, 3.4, accuracy: 0.05)
        XCTAssertEqual(trip.summary.elevationGainMeters ?? 0.0, splitGain, accuracy: 0.05)
        XCTAssertEqual(trip.summary.elevationLossMeters ?? 0.0, splitLoss, accuracy: 0.05)
    }

    private func historyTrip(
        _ samples: [(time: Double, speed: Double, altitude: Double)],
        segments: [TripSegmentDescriptor]? = nil
    ) -> RecordedTrip {
        let summary = CustomTripArchiveSummary(
            id: "history", startedAt: 0, endedAt: 60, distanceKm: 0.3, durationSec: 60,
            maxSpeedKmh: 66.8, avgSpeedKmh: 18, peakPowerWatts: 500, peakRegenWatts: 0,
            consumedWh: 3, regenWh: 0, avgWhPerKm: 10, maxCellDeltaMv: 55,
            maxCellTempC: nil, maxMosTempC: nil, archiveReason: "manual",
            elevationGainMeters: 99, elevationLossMeters: 88, note: "original", updatedAt: 70
        )
        let points = samples.map {
            TripTrackPoint(timestamp: $0.time, latitude: 31, longitude: 121,
                           altitudeMeters: $0.altitude, speedKmh: $0.speed, cellDeltaMv: 55)
        }
        return RecordedTrip(schemaVersion: 1, summary: summary, trackPoints: points, segments: segments)
    }

    func testHistoryMetricsRejectIsolatedSpeedAndAltitudeSpikesWithoutEditingTelemetry() {
        let original = historyTrip([(0, 20, 100), (1, 66.8, 180), (2, 20, 100)])
        let repaired = original.recalculatingHistoryMetrics()
        XCTAssertEqual(repaired.summary.maxSpeedKmh, 20)
        XCTAssertEqual(repaired.summary.elevationGainMeters, 0)
        XCTAssertEqual(repaired.summary.elevationLossMeters, 0)
        XCTAssertEqual(repaired.trackPoints, original.trackPoints)
        XCTAssertEqual(repaired.schemaVersion, original.schemaVersion)
        XCTAssertEqual(repaired.summary.note, original.summary.note)
        XCTAssertEqual(repaired.summary.updatedAt, original.summary.updatedAt)
        XCTAssertEqual(repaired.recalculatingHistoryMetrics(), repaired)
    }

    func testHistoryMetricsKeepSustainedSpeedAndRespectSegmentsStopsAndGaps() {
        let segments = [
            TripSegmentDescriptor(startedAt: 0, endedAt: 3, pointStartIndex: 0, pointCount: 4,
                                  distanceKm: 0.1, movingDurationSec: 3),
            TripSegmentDescriptor(startedAt: 4, endedAt: 22, pointStartIndex: 4, pointCount: 6,
                                  distanceKm: 0.2, movingDurationSec: 4)
        ]
        let trip = historyTrip([
            (0, 20, 10), (1, 66.8, 11), (2, 65, 14), (3, 20, 15),
            (4, 20, 25), (5, 20, 21), (6, 0, 20), (7, 20, 16),
            (21, 20, 26), (22, 20, 29)
        ], segments: segments)
        let repaired = trip.recalculatingHistoryMetrics()
        XCTAssertEqual(repaired.summary.maxSpeedKmh, 66.8)
        XCTAssertEqual(repaired.summary.elevationGainMeters, 7)
        XCTAssertEqual(repaired.summary.elevationLossMeters, 4)
        XCTAssertEqual(repaired.segments, segments)
    }

    func testHistoryMetricsRejectSpikesAtEitherEndOnlyWithTwoSupportingPoints() {
        for samples: [(Double, Double, Double)] in [
            [(0, 66.8, 110), (1, 20, 100), (2, 20, 100)],
            [(0, 20, 100), (1, 20, 100), (2, 66.8, 90)]
        ] {
            let repaired = historyTrip(samples).recalculatingHistoryMetrics()
            XCTAssertEqual(repaired.summary.maxSpeedKmh, 20)
            XCTAssertEqual(repaired.summary.elevationGainMeters, 0)
            XCTAssertEqual(repaired.summary.elevationLossMeters, 0)
        }
        let sustained = historyTrip([(0, 66.8, 110), (1, 65, 110), (2, 20, 105)])
        XCTAssertEqual(sustained.recalculatingHistoryMetrics().summary.maxSpeedKmh, 66.8)
        let short = historyTrip([(0, 66.8, 0), (1, 20, 0)])
        XCTAssertEqual(short.recalculatingHistoryMetrics(), short)
    }

    func testHistoryMetricsRejectSpikesOnBothSidesOfAnEditBoundary() {
        let segments = [
            TripSegmentDescriptor(startedAt: 0, endedAt: 2, pointStartIndex: 0, pointCount: 3,
                                  distanceKm: 0.1, movingDurationSec: 2),
            TripSegmentDescriptor(startedAt: 3, endedAt: 5, pointStartIndex: 3, pointCount: 3,
                                  distanceKm: 0.2, movingDurationSec: 2)
        ]
        let trip = historyTrip([
            (0, 20, 100), (1, 20, 100), (2, 66.8, 108),
            (3, 66.8, 108), (4, 20, 116), (5, 20, 116)
        ], segments: segments)
        let repaired = trip.recalculatingHistoryMetrics()
        XCTAssertEqual(repaired.summary.maxSpeedKmh, 20)
        XCTAssertEqual(repaired.summary.elevationGainMeters, 0)
        XCTAssertEqual(repaired.summary.elevationLossMeters, 0)
    }

    func testHistoryMetricsKeepOriginalValuesWithoutContinuousSamples() {
        for trip in [
            historyTrip([]), historyTrip([(0, 20, 100)]),
            historyTrip([(0, 20, 0), (1, 20, 120)]),
            historyTrip([(0, 20, 100), (1, -1, 0), (2, 20, 110)]),
            historyTrip([(0, 20, 100), (10, 21, 110), (10, 22, 115)])
        ] {
            XCTAssertEqual(trip.recalculatingHistoryMetrics(), trip)
        }
    }

    func testHistoryMetricsRebuildElevationIndependentlyOfMissingSpeeds() {
        let trip = historyTrip([(0, -1, 20), (1, -1, 4), (2, -1, 24), (3, -1, 21)])
        let repaired = trip.recalculatingHistoryMetrics()
        XCTAssertEqual(repaired.summary.maxSpeedKmh, 66.8)
        XCTAssertEqual(repaired.summary.elevationGainMeters, 4)
        XCTAssertEqual(repaired.summary.elevationLossMeters, 3)
    }

    // MARK: - Suite 13: P2-4 Multi-<trkseg> GPX Export -> Import Regression

    func testMultiSegmentGPXExportImportPreventsCrossSegmentDistanceSpeedAndElevationPollution() throws {
        let baseTs: TimeInterval = 1_766_606_000.0
        // Segment 1: 3 points moving north ~20m total (alt 10m -> 10.5m -> 11m), speed missing (-1.0) so GPX omits <nd:speed_kmh>
        // Mid-ride (0,0) GPS dropout
        // Segment 2: >660m spatial jump north (31.2302 -> 31.2362) and +28m elevation jump (11m -> 39m) only 3s later!
        let points: [TripTrackPoint] = [
            TripTrackPoint(timestamp: baseTs + 0, latitude: 31.2300, longitude: 121.4700, altitudeMeters: 10.0, speedKmh: TripTrackPoint.missingSpeedSentinel),
            TripTrackPoint(timestamp: baseTs + 1, latitude: 31.2301, longitude: 121.4700, altitudeMeters: 10.5, speedKmh: TripTrackPoint.missingSpeedSentinel),
            TripTrackPoint(timestamp: baseTs + 2, latitude: 31.2302, longitude: 121.4700, altitudeMeters: 11.0, speedKmh: TripTrackPoint.missingSpeedSentinel),
            // Mid-ride GPS dropout -> forces GPX export into 2 separate <trkseg> blocks
            TripTrackPoint(timestamp: baseTs + 3, latitude: 0.0, longitude: 0.0, altitudeMeters: 0.0, speedKmh: 30.0, powerWatts: 1000.0),
            TripTrackPoint(timestamp: baseTs + 4, latitude: 0.0, longitude: 0.0, altitudeMeters: 0.0, speedKmh: 30.0, powerWatts: 1000.0),
            // Segment 2: >660m away & +28m higher, 3s after end of Segment 1
            TripTrackPoint(timestamp: baseTs + 5, latitude: 31.2362, longitude: 121.4700, altitudeMeters: 39.0, speedKmh: TripTrackPoint.missingSpeedSentinel),
            TripTrackPoint(timestamp: baseTs + 6, latitude: 31.2363, longitude: 121.4700, altitudeMeters: 39.5, speedKmh: TripTrackPoint.missingSpeedSentinel),
            TripTrackPoint(timestamp: baseTs + 7, latitude: 31.2364, longitude: 121.4700, altitudeMeters: 40.0, speedKmh: TripTrackPoint.missingSpeedSentinel)
        ]

        let summary = CustomTripArchiveSummary(
            id: "multi-seg-gpx-001",
            startedAt: baseTs,
            endedAt: baseTs + 7,
            distanceKm: 0.05,
            durationSec: 7,
            maxSpeedKmh: 40.0,
            avgSpeedKmh: 30.0,
            peakPowerWatts: 1000.0,
            peakRegenWatts: 0.0,
            consumedWh: 1.0,
            regenWh: 0.0,
            avgWhPerKm: nil,
            maxCellDeltaMv: nil,
            maxCellTempC: nil,
            maxMosTempC: nil,
            archiveReason: "test_multi_seg"
        )
        let original = RecordedTrip(summary: summary, trackPoints: points)

        let gpx = TripExportFormatter.makeGPX(for: original)
        let trksegCount = gpx.components(separatedBy: "<trkseg>").count - 1
        XCTAssertEqual(trksegCount, 2)

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("nd_multi_seg_gpx_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let store = TripRecorderStore(storageDirectory: tempDir, minimumDistanceKm: 0.0)
        let report = TripArchiveTransfer.importData(Data(gpx.utf8), fileName: "multi_seg.gpx", into: store)
        XCTAssertEqual(report.importedCount, 1)
        let importedTrips = store.loadAll()
        XCTAssertEqual(importedTrips.count, 1)
        guard let imported = importedTrips.first else { return }

        // 1. Zero cross-segment distance: intra-segment distance is ~44m (~0.044 km), NOT +667m (~0.71 km)!
        XCTAssertLessThan(imported.summary.distanceKm, 0.08)

        // 2. Zero cross-segment derived speed spike: first point of Segment 2 must NOT derive ~800 km/h!
        XCTAssertEqual(imported.trackPoints.count, 6)
        XCTAssertEqual(imported.trackPoints[3].speedKmh, 0.0, accuracy: 1e-6)
        XCTAssertLessThan(imported.summary.maxSpeedKmh, 60.0)

        // 3. Zero cross-segment elevation gain/loss: +28m jump across <trkseg> must be completely ignored!
        XCTAssertEqual(imported.summary.elevationGainMeters ?? 0.0, 0.0, accuracy: 1e-6)
        XCTAssertEqual(imported.summary.elevationLossMeters ?? 0.0, 0.0, accuracy: 1e-6)
    }
}
