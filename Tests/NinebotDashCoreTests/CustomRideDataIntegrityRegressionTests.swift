// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

import Foundation
import XCTest
@testable import NinebotDashCore

/// Regression suite covering real-vehicle data integrity, renderer/telemetry decoupling,
/// single-source distance integration, BMS/GPS freshness, and lifecycle continuity.
final class CustomRideDataIntegrityRegressionTests: XCTestCase {

    // MARK: - 1. 36 km/h for 100s with 100m-quantized vehicle odometer -> 1.0 km ± 1%

    func testConstant36Kmh100SecondsWith100mQuantizedOdometerDoesNotDoubleCount() {
        for hz in [1, 10, 30] {
            let hub = CustomRideSessionHub()
            let dt = 1.0 / Double(hz)
            let totalSteps = 100 * hz
            var lastMetrics = CustomEnergyMetrics()

            for step in 0...totalSteps {
                let elapsed = Double(step) * dt
                var snap = TelemetrySnapshot()
                snap.timestamp = Date(timeIntervalSince1970: 1_700_000_000.0 + elapsed)
                snap.telemetrySource = .vehicleBLE
                snap.bleConnected = true
                snap.dashboardConnected = true
                snap.speedKmh = 36.0
                // Ninebot BLE protocol: vehicleTripDistanceKm = Double(u16) * 0.1 (100m steps)
                let quantizedOdo = floor((36.0 * elapsed / 3600.0) / 0.1) * 0.1
                snap.tripDistanceKm = quantizedOdo
                snap.vehicleTripDistanceKm = quantizedOdo
                snap.vehiclePowerWatts = 1080.0
                snap.batteryNominalVoltage = 72
                snap.vehicleBatteryPercent = 80

                let input = LiveRideTelemetryInput(
                    snapshot: snap,
                    monotonicUptimeSec: 1000.0 + elapsed,
                    wallTimestampSec: snap.timestamp.timeIntervalSince1970,
                    isStreaming: true,
                    isLiveSession: true
                )
                lastMetrics = hub.ingestTelemetry(input)
            }

            // Must be 1.0 km ± 1% (0.99 ... 1.01 km), never ~1.90-1.99 km
            XCTAssertEqual(
                lastMetrics.sessionDistanceKm,
                1.0,
                accuracy: 0.01,
                "Distance double-counted at \(hz) Hz: got \(lastMetrics.sessionDistanceKm) km"
            )
            // Odometer cross-check tracked separately
            XCTAssertEqual(lastMetrics.vehicleOdometerCheckDeltaKm, 1.0, accuracy: 0.01)
        }
    }

    // MARK: - 2. 1080W for 100s -> 30 Wh consumed, 30 Wh/km average

    func testConstant1080WFor100SecondsProduces30WhAnd30WhPerKm() {
        let hub = CustomRideSessionHub()
        var lastMetrics = CustomEnergyMetrics()

        for sec in 0...100 {
            let elapsed = Double(sec)
            let mono = 2000.0 + elapsed
            let wall = 1_700_000_000.0 + elapsed

            var bms = BMSTelemetry()
            bms.socPercent = 75
            bms.packVoltageVolts = 75.6
            bms.currentAmps = -(1080.0 / 75.6)
            bms.dischargePowerWatts = 1080.0
            bms.remainingCapacityAh = 20.0
            bms.designCapacityAh = 30.0
            bms.cellCount = 20
            bms.lastUpdatedUptime = mono
            hub.updateBMSTelemetry(bms, connected: true, at: wall, monotonicUptime: mono, deviceId: "YYBMS-TEST")

            var snap = TelemetrySnapshot()
            snap.timestamp = Date(timeIntervalSince1970: wall)
            snap.telemetrySource = .vehicleBLE
            snap.bleConnected = true
            snap.dashboardConnected = true
            snap.speedKmh = 36.0
            snap.tripDistanceKm = floor((elapsed * 0.01) / 0.1) * 0.1
            snap.vehiclePowerWatts = 1080.0
            snap.batteryNominalVoltage = 72
            snap.vehicleBatteryPercent = 75

            lastMetrics = hub.ingestTelemetry(
                LiveRideTelemetryInput(
                    snapshot: snap,
                    monotonicUptimeSec: mono,
                    wallTimestampSec: wall,
                    isStreaming: true,
                    isLiveSession: true,
                    deviceId: "YYBMS-TEST"
                )
            )
        }

        XCTAssertEqual(lastMetrics.sessionDistanceKm, 1.0, accuracy: 0.01)
        XCTAssertEqual(lastMetrics.consumedWh, 30.0, accuracy: 0.05)
        XCTAssertEqual(lastMetrics.regenWh, 0.0, accuracy: 1e-6)
        XCTAssertEqual(lastMetrics.whPerKm ?? 0, 30.0, accuracy: 0.2)

        let archived = hub.finalizeAndArchiveCurrentSession(at: 1_700_000_100.0, reason: "test")
        XCTAssertNotNil(archived)
        XCTAssertEqual(archived?.consumedWh ?? 0, 30.0, accuracy: 0.05)
        XCTAssertEqual(archived?.avgWhPerKm ?? 0, 30.0, accuracy: 0.2)
    }

    // MARK: - 3. 5 / 15 / 30 / 60 FPS independent render timelines through real LiveTelemetryScheduler + TelemetrySourceArbiter

    func testIdenticalTelemetryAcross5_15_30_60FPSRenderingProducesIdenticalStats() {
        func runSimulation(renderFps: Int) -> (metrics: CustomEnergyMetrics, renderedFrames: Int, ingestedSamples: Int) {
            let hub = CustomRideSessionHub()
            let scheduler = LiveTelemetryScheduler(
                config: .init(activeHz: 10.0, backgroundHz: 1.0, bmsMaxAgeSec: 5.0),
                sessionHub: hub
            )
            let overlayHub = CustomOverlayHub()
            let canvas = NullMockDashCanvas(screen: .fiveInch)

            let durationSec = 60.0
            let telemetryDt = 1.0 / 10.0 // 10 Hz telemetry timeline
            let renderDt = 1.0 / Double(renderFps) // exact 5 / 15 / 30 / 60 FPS timeline

            var nextTelemetryT = 0.0
            var nextRenderT = 0.0
            var telemetryStep = 0
            var renderedFrames = 0
            var latestSnap = TelemetrySnapshot()

            // Independent dual-timeline event loop (no integer division aliasing)
            while nextTelemetryT <= durationSec + 1e-9 || nextRenderT <= durationSec + 1e-9 {
                let runTelemetry = nextTelemetryT <= nextRenderT + 1e-9 && nextTelemetryT <= durationSec + 1e-9
                if runTelemetry {
                    let elapsed = nextTelemetryT
                    let mono = 3000.0 + elapsed
                    let wall = 1_700_000_000.0 + elapsed

                    var baseGps = TelemetrySnapshot()
                    baseGps.timestamp = Date(timeIntervalSince1970: wall)
                    baseGps.dashboardConnected = true
                    baseGps.batteryNominalVoltage = 72
                    baseGps.vehicleBatteryPercent = 70

                    var nb = VehicleBLETelemetry()
                    nb.speedKmh = 36.0
                    nb.lastSpeedUpdatedUptime = mono
                    nb.tripDistanceKm = floor((elapsed * 0.01) / 0.1) * 0.1
                    nb.powerWatts = (telemetryStep % 20 < 15) ? 1200.0 : -400.0
                    nb.lastPowerUpdatedUptime = mono
                    nb.batteryPercent = 70
                    nb.lastBatteryUpdatedUptime = mono

                    let res = scheduler.sampleAndIngest(
                        LiveTelemetryScheduler.RawSampleInput(
                            baseGpsSnapshot: baseGps,
                            monotonicUptimeSec: mono,
                            wallTimestampSec: wall,
                            isDemoMode: false,
                            isStreaming: true,
                            preferNinebotBLE: true,
                            ninebotConnected: true,
                            ninebotTelemetry: nb,
                            ninebotSpeedHz: 10.0
                        )
                    )
                    latestSnap = res.arbitrated.snapshot
                    telemetryStep += 1
                    nextTelemetryT = Double(telemetryStep) * telemetryDt
                } else if nextRenderT <= durationSec + 1e-9 {
                    let mono = 3000.0 + nextRenderT
                    overlayHub.drawPostFrame(
                        canvas: canvas,
                        snapshot: latestSnap,
                        isLightTheme: false,
                        sessionHub: hub,
                        isPreview: false,
                        monotonicUptime: mono
                    )
                    renderedFrames += 1
                    nextRenderT = Double(renderedFrames) * renderDt
                } else {
                    break
                }
            }
            return (hub.latestEnergyMetrics, renderedFrames, scheduler.totalIngestedSamples)
        }

        let r5 = runSimulation(renderFps: 5)
        let r15 = runSimulation(renderFps: 15)
        let r30 = runSimulation(renderFps: 30)
        let r60 = runSimulation(renderFps: 60)

        // Verify each render timeline actually executed its exact distinct FPS (not aliased to 10 FPS)
        XCTAssertEqual(r5.renderedFrames, 301)   // 60s * 5 FPS + t=0
        XCTAssertEqual(r15.renderedFrames, 901)  // 60s * 15 FPS + t=0
        XCTAssertEqual(r30.renderedFrames, 1801) // 60s * 30 FPS + t=0
        XCTAssertEqual(r60.renderedFrames, 3601) // 60s * 60 FPS + t=0
        XCTAssertEqual(r5.ingestedSamples, 601)
        XCTAssertEqual(r15.ingestedSamples, 601)
        XCTAssertEqual(r30.ingestedSamples, 601)
        XCTAssertEqual(r60.ingestedSamples, 601)

        for other in [r15.metrics, r30.metrics, r60.metrics] {
            XCTAssertEqual(r5.metrics.sessionDistanceKm, other.sessionDistanceKm, accuracy: 1e-9)
            XCTAssertEqual(r5.metrics.consumedWh, other.consumedWh, accuracy: 1e-9)
            XCTAssertEqual(r5.metrics.regenWh, other.regenWh, accuracy: 1e-9)
            XCTAssertEqual(r5.metrics.whPerKm ?? -1, other.whPerKm ?? -1, accuracy: 1e-9)
            XCTAssertEqual(r5.metrics.dynamicRangeKm ?? -1, other.dynamicRangeKm ?? -1, accuracy: 1e-9)
        }
    }

    // MARK: - 4. Opening Theme Gallery during active ride NEVER mutates or resets real stats

    func testThemeGalleryPreviewDuringActiveRideDoesNotPolluteOrResetRealSession() {
        let hub = CustomRideSessionHub()
        let overlayHub = CustomOverlayHub()
        let canvas = NullMockDashCanvas(screen: .fiveInch)

        // Afternoon 16:00 real ride
        let afternoonBase: TimeInterval = 1_700_057_600.0 // 16:00

        for sec in 0...50 {
            let mono = 5000.0 + Double(sec)
            let wall = afternoonBase + Double(sec)
            var snap = TelemetrySnapshot()
            snap.timestamp = Date(timeIntervalSince1970: wall)
            snap.telemetrySource = .vehicleBLE
            snap.bleConnected = true
            snap.dashboardConnected = true
            snap.hasGPSFix = true
            snap.speedKmh = 36.0
            snap.vehiclePowerWatts = 1080.0
            snap.batteryNominalVoltage = 72
            snap.vehicleBatteryPercent = 80
            _ = hub.ingestTelemetry(
                LiveRideTelemetryInput(
                    snapshot: snap,
                    monotonicUptimeSec: mono,
                    wallTimestampSec: wall,
                    isStreaming: true,
                    isLiveSession: true,
                    coordinateSample: LiveTrackCoordinateSample(
                        latitude: 39.9042 + Double(sec) * 0.0001,
                        longitude: 116.4074,
                        altitudeMeters: 42.0,
                        fixUptimeSec: mono,
                        sampleTimestampSec: wall,
                        isValidFix: true
                    )
                )
            )
        }

        let beforeMetrics = hub.latestEnergyMetrics
        let beforeTracks = hub.currentSessionTrackPointCount
        let beforeExtremes = hub.currentSessionBMSExtremes()
        XCTAssertEqual(beforeMetrics.sessionDistanceKm, 0.5, accuracy: 0.01)
        XCTAssertEqual(beforeMetrics.consumedWh, 15.0, accuracy: 0.05)
        XCTAssertGreaterThan(beforeTracks, 10)

        // Simulate opening Theme Gallery: midday 12:00 static snapshot with isSimulated = false, dashboardConnected = true
        var gallerySnap = TelemetrySnapshot()
        gallerySnap.timestamp = Date(timeIntervalSince1970: afternoonBase - 14_400.0) // 4 hours earlier!
        gallerySnap.speedKmh = 48.2
        gallerySnap.tripDistanceKm = 12.64
        gallerySnap.vehiclePowerWatts = 1480.0
        gallerySnap.isSimulated = false
        gallerySnap.dashboardConnected = true
        gallerySnap.bleConnected = true
        gallerySnap.telemetrySource = .vehicleBLE

        // Even if called with default isPreview=false OR isPreview=true, renderer MUST be strictly read-only
        overlayHub.drawPostFrame(canvas: canvas, snapshot: gallerySnap, isLightTheme: false, sessionHub: hub, isPreview: false, monotonicUptime: 5060.0)
        overlayHub.drawPostFrame(canvas: canvas, snapshot: gallerySnap, isLightTheme: true, sessionHub: hub, isPreview: true, monotonicUptime: 5061.0)

        XCTAssertEqual(hub.latestEnergyMetrics, beforeMetrics)
        XCTAssertEqual(hub.currentSessionTrackPointCount, beforeTracks)
        XCTAssertEqual(hub.currentSessionBMSExtremes(), beforeExtremes)
    }

    // MARK: - 5. Simulated / Demo ride strictly isolated from Real ride

    func testSimulatedRideDoesNotPolluteRealRide() {
        let hub = CustomRideSessionHub()

        for sec in 0...40 {
            let mono = 6000.0 + Double(sec)
            var snap = TelemetrySnapshot()
            snap.timestamp = Date(timeIntervalSince1970: 1_700_000_000.0 + Double(sec))
            snap.telemetrySource = .vehicleBLE
            snap.bleConnected = true
            snap.dashboardConnected = true
            snap.speedKmh = 36.0
            snap.vehiclePowerWatts = 1080.0
            _ = hub.ingestTelemetry(
                LiveRideTelemetryInput(snapshot: snap, monotonicUptimeSec: mono, isStreaming: true, isLiveSession: true)
            )
        }
        let realBefore = hub.latestEnergyMetrics

        // Feed demo & simulated frames
        for sec in 41...80 {
            let mono = 6000.0 + Double(sec)
            var demoSnap = TelemetrySnapshot()
            demoSnap.timestamp = Date(timeIntervalSince1970: 1_700_000_000.0 + Double(sec))
            demoSnap.telemetrySource = .demo
            demoSnap.isSimulated = true
            demoSnap.speedKmh = 75.0
            demoSnap.vehiclePowerWatts = 4500.0
            _ = hub.ingestTelemetry(
                LiveRideTelemetryInput(snapshot: demoSnap, monotonicUptimeSec: mono, isStreaming: true, isLiveSession: true)
            )
            // Also non-live flag with non-simulated snapshot
            var nonLiveSnap = demoSnap
            nonLiveSnap.isSimulated = false
            nonLiveSnap.telemetrySource = .vehicleBLE
            _ = hub.ingestTelemetry(
                LiveRideTelemetryInput(snapshot: nonLiveSnap, monotonicUptimeSec: mono + 0.5, isStreaming: false, isLiveSession: false)
            )
        }

        XCTAssertEqual(hub.latestEnergyMetrics, realBefore)
    }

    // MARK: - 6. Stale GPS & Stale BMS excluded; power direction & dynamic source switch verified

    func testStaleGPSRejectedByCalibratorAndDeduplicatesSameSampleTimestamp() {
        let cal = HallGPSSpeedCalibrator()

        // 1. Stale GPS age (> 1.2s) must be rejected
        for i in 0..<15 {
            let sample = HallGPSSpeedCalibrator.PairedSample(
                uptime: 100.0 + Double(i),
                rawHallSpeedKmh: 50.0,
                hallAgeSeconds: 0.1,
                gpsSpeedKmh: 45.0,
                gpsLocked: true,
                gpsHorizontalAccuracy: 5.0,
                gpsSpeedAccuracy: 0.4,
                gpsAgeSeconds: 2.5, // stale!
                gpsSampleTimestamp: 1000.0 + Double(i)
            )
            XCTAssertNil(cal.ingest(sample, currentMultiplier: 1.0))
        }

        // 2. Repeated consumption of the exact same GPS sample timestamp across high-rate ticks must be ignored
        cal.resetAll()
        for i in 0..<25 {
            let sample = HallGPSSpeedCalibrator.PairedSample(
                uptime: 200.0 + Double(i) * 0.5,
                rawHallSpeedKmh: 50.0,
                hallAgeSeconds: 0.1,
                gpsSpeedKmh: 45.0,
                gpsLocked: true,
                gpsHorizontalAccuracy: 5.0,
                gpsSpeedAccuracy: 0.4,
                gpsAgeSeconds: 0.2,
                gpsSampleTimestamp: 2000.0 // constant timestamp!
            )
            XCTAssertNil(cal.ingest(sample, currentMultiplier: 1.0))
        }

        // 3. Poor GPS speed accuracy (> maxSpeedAccuracyMps) must be rejected
        cal.resetAll()
        for i in 0..<15 {
            let sample = HallGPSSpeedCalibrator.PairedSample(
                uptime: 300.0 + Double(i),
                rawHallSpeedKmh: 50.0,
                hallAgeSeconds: 0.1,
                gpsSpeedKmh: 45.0,
                gpsLocked: true,
                gpsHorizontalAccuracy: 5.0,
                gpsSpeedAccuracy: 3.5, // too noisy!
                gpsAgeSeconds: 0.2,
                gpsSampleTimestamp: 3000.0 + Double(i)
            )
            XCTAssertNil(cal.ingest(sample, currentMultiplier: 1.0))
        }
    }

    func testStaleBMSPowerIsNotIntegratedAndSwitchesDynamicallyWithFreshnessAndDirection() {
        let hub = CustomRideSessionHub(
            config: CustomRideSessionConfig(bmsMaxAgeSec: 5.0, maxGPSAgeForDistanceSec: 3.0)
        )

        // Fresh BMS discharge (+3600W) at t=100..102 -> +2 Wh consumed
        var bms = BMSTelemetry()
        bms.dischargePowerWatts = 3600.0
        bms.currentAmps = -50.0
        bms.packVoltageVolts = 72.0
        bms.lastUpdatedUptime = 100.0
        hub.updateBMSTelemetry(bms, connected: true, at: 100.0, monotonicUptime: 100.0)

        for sec in 0...2 {
            let mono = 100.0 + Double(sec)
            var snap = TelemetrySnapshot()
            snap.telemetrySource = .vehicleBLE
            snap.bleConnected = true
            snap.speedKmh = 36.0
            snap.vehiclePowerWatts = 1800.0 // BMS should win while fresh
            _ = hub.ingestTelemetry(LiveRideTelemetryInput(snapshot: snap, monotonicUptimeSec: mono, isStreaming: true))
        }
        XCTAssertEqual(hub.latestEnergyMetrics.consumedWh, 2.0, accuracy: 1e-4)

        // BMS goes stale (still connected=true, but no update since t=100).
        // At t=106..110 (age > 5s), BMS 3600W must NOT be integrated.
        // Without vehicle BLE power (bleConnected=false), consumedWh must stay 2.0!
        for sec in 6...10 {
            let mono = 100.0 + Double(sec)
            var snap = TelemetrySnapshot()
            snap.telemetrySource = .gpsIMU
            snap.bleConnected = false
            snap.hasGPSFix = true
            snap.speedKmh = 36.0
            snap.vehiclePowerWatts = nil
            _ = hub.ingestTelemetry(
                LiveRideTelemetryInput(
                    snapshot: snap,
                    monotonicUptimeSec: mono,
                    isStreaming: true,
                    gpsSpeedValid: true,
                    gpsAgeSeconds: 0.3
                )
            )
        }
        XCTAssertEqual(hub.latestEnergyMetrics.consumedWh, 2.0, accuracy: 1e-4)
        // Stale GPS (> 3s) must NOT add distance either
        let distBeforeStaleGPS = hub.latestEnergyMetrics.sessionDistanceKm
        var staleGpsSnap = TelemetrySnapshot()
        staleGpsSnap.telemetrySource = .gpsIMU
        staleGpsSnap.bleConnected = false
        staleGpsSnap.hasGPSFix = true
        staleGpsSnap.speedKmh = 50.0
        _ = hub.ingestTelemetry(
            LiveRideTelemetryInput(
                snapshot: staleGpsSnap,
                monotonicUptimeSec: 112.0,
                isStreaming: true,
                gpsSpeedValid: true,
                gpsAgeSeconds: 6.0 // stale GPS!
            )
        )
        XCTAssertEqual(hub.latestEnergyMetrics.sessionDistanceKm, distBeforeStaleGPS, accuracy: 1e-9)

        // BMS refreshes with regen (-1800W) at t=113..115 -> +1.0 Wh regen
        bms.dischargePowerWatts = -1800.0
        bms.currentAmps = 25.0
        bms.lastUpdatedUptime = 113.0
        hub.updateBMSTelemetry(bms, connected: true, at: 113.0, monotonicUptime: 113.0)
        for sec in 13...15 {
            let mono = 100.0 + Double(sec)
            bms.lastUpdatedUptime = mono
            hub.updateBMSTelemetry(bms, connected: true, at: mono, monotonicUptime: mono)
            var snap = TelemetrySnapshot()
            snap.telemetrySource = .vehicleBLE
            snap.bleConnected = true
            snap.speedKmh = 36.0
            snap.vehiclePowerWatts = 0.0
            _ = hub.ingestTelemetry(LiveRideTelemetryInput(snapshot: snap, monotonicUptimeSec: mono, isStreaming: true))
        }
        // dt=1s at t=113 (from 112->113) + dt=1s (113->114) + dt=1s (114->115) = 3s * 1800W / 3600 = 1.5 Wh
        XCTAssertEqual(hub.latestEnergyMetrics.regenWh, 1.5, accuracy: 1e-4)
    }

    // MARK: - 7. Disconnect/reconnect, wall-clock jump, background gap & per-device nominal voltage

    func testDisconnectReconnectWallClockJumpAndBackgroundGapMaintainContinuity() {
        let hub = CustomRideSessionHub()

        // Ride 30s at 36 km/h -> 0.30 km
        for sec in 0...30 {
            var snap = TelemetrySnapshot()
            snap.timestamp = Date(timeIntervalSince1970: 1_700_000_000.0 + Double(sec))
            snap.telemetrySource = .vehicleBLE
            snap.bleConnected = true
            snap.dashboardConnected = true
            snap.speedKmh = 36.0
            snap.tripDistanceKm = 10.0 + floor((Double(sec) * 0.01) / 0.1) * 0.1
            snap.vehiclePowerWatts = 1080.0
            _ = hub.ingestTelemetry(
                LiveRideTelemetryInput(
                    snapshot: snap,
                    monotonicUptimeSec: 1000.0 + Double(sec),
                    wallTimestampSec: snap.timestamp.timeIntervalSince1970,
                    isStreaming: true
                )
            )
        }
        XCTAssertEqual(hub.latestEnergyMetrics.sessionDistanceKm, 0.30, accuracy: 0.005)
        XCTAssertEqual(hub.latestEnergyMetrics.consumedWh, 9.0, accuracy: 0.05)

        // 1) System wall clock jumps BACKWARDS by 1 hour (NTP/timezone), monotonic clock advances +1s
        var wallJumpSnap = TelemetrySnapshot()
        wallJumpSnap.timestamp = Date(timeIntervalSince1970: 1_700_000_031.0 - 3600.0)
        wallJumpSnap.telemetrySource = .vehicleBLE
        wallJumpSnap.bleConnected = true
        wallJumpSnap.speedKmh = 36.0
        wallJumpSnap.tripDistanceKm = 10.3
        wallJumpSnap.vehiclePowerWatts = 1080.0
        _ = hub.ingestTelemetry(
            LiveRideTelemetryInput(
                snapshot: wallJumpSnap,
                monotonicUptimeSec: 1031.0,
                wallTimestampSec: wallJumpSnap.timestamp.timeIntervalSince1970,
                isStreaming: true
            )
        )
        // Session MUST NOT reset!
        XCTAssertEqual(hub.latestEnergyMetrics.sessionDistanceKm, 0.31, accuracy: 0.005)

        // 2) Lock screen / background gap of 20 seconds + BLE disconnect & reconnect with vehicle trip odometer reset to 0.0
        var reconnectSnap = TelemetrySnapshot()
        reconnectSnap.timestamp = Date(timeIntervalSince1970: 1_700_000_051.0)
        reconnectSnap.telemetrySource = .vehicleBLE
        reconnectSnap.bleConnected = false
        reconnectSnap.speedKmh = 0.0
        _ = hub.ingestTelemetry(
            LiveRideTelemetryInput(snapshot: reconnectSnap, monotonicUptimeSec: 1051.0, isStreaming: false)
        )

        // Reconnect at t=1052 with tripDistanceKm = 0.0 (scooter rebooted) and continue riding 10s
        for sec in 0...10 {
            var snap = TelemetrySnapshot()
            snap.timestamp = Date(timeIntervalSince1970: 1_700_000_052.0 + Double(sec))
            snap.telemetrySource = .vehicleBLE
            snap.bleConnected = true
            snap.speedKmh = 36.0
            snap.tripDistanceKm = Double(sec) * 0.0 // stays 0.0 then jumps
            snap.vehiclePowerWatts = 1080.0
            _ = hub.ingestTelemetry(
                LiveRideTelemetryInput(snapshot: snap, monotonicUptimeSec: 1052.0 + Double(sec), isStreaming: true)
            )
        }
        // 0.31 km + 0.10 km = 0.41 km (no jump, no double-count, no reset!)
        XCTAssertEqual(hub.latestEnergyMetrics.sessionDistanceKm, 0.41, accuracy: 0.015)
    }

    func testNominalVoltagePrefersUserConfirmedUUIDProfileAndNeverAutoPersistsUnconfirmedGuesses() {
        let hub = CustomRideSessionHub()
        let stableUUID = "11111111-2222-3333-4444-555555555555"

        // 1. Without user confirmation, a full-charge 72V pack at 84.0V must NOT be persisted for the device.
        var snap = TelemetrySnapshot()
        snap.telemetrySource = .vehicleBLE
        snap.bleConnected = true
        snap.speedKmh = 36.0
        snap.vehiclePowerWatts = 1080.0
        snap.vehicleBatteryVoltage = 84.0
        snap.vehicleBatteryPercent = 100
        snap.batteryNominalVoltage = nil

        for sec in 0...40 {
            _ = hub.ingestTelemetry(
                LiveRideTelemetryInput(
                    snapshot: snap,
                    monotonicUptimeSec: 100.0 + Double(sec),
                    isStreaming: true,
                    deviceId: stableUUID
                )
            )
        }
        XCTAssertEqual(hub.lastResolvedNominalVoltageSource, .transientVoltageEstimate)
        XCTAssertNil(hub.persistedNominalVoltage(forDeviceId: stableUUID))
        XCTAssertNil(hub.batteryProfile(forDeviceUUID: stableUUID))

        // 2. Device name (non-UUID) MUST be rejected as a persistence key.
        let rejectedByName = hub.setUserConfirmedBatteryProfile(
            CustomBatteryPackProfile(nominalVoltageV: 72.0, chemistry: .lfp, cellCount: 24, capacityAh: 50.0, isUserConfirmed: true),
            forDeviceUUID: "YYBMS-24S"
        )
        XCTAssertFalse(rejectedByName)
        XCTAssertNil(hub.batteryProfile(forDeviceUUID: "YYBMS-24S"))

        // 3. Unconfirmed profile MUST be rejected even with a valid UUID.
        let rejectedUnconfirmed = hub.setUserConfirmedBatteryProfile(
            CustomBatteryPackProfile(nominalVoltageV: 72.0, chemistry: .lfp, cellCount: 24, capacityAh: 50.0, isUserConfirmed: false),
            forDeviceUUID: stableUUID
        )
        XCTAssertFalse(rejectedUnconfirmed)
        XCTAssertNil(hub.batteryProfile(forDeviceUUID: stableUUID))

        // 4. User-confirmed profile keyed by stable UUID IS persisted and takes highest priority.
        let accepted = hub.setUserConfirmedBatteryProfile(
            CustomBatteryPackProfile(nominalVoltageV: nil, chemistry: .lfp, cellCount: 24, capacityAh: 50.0, isUserConfirmed: true),
            forDeviceUUID: stableUUID
        )
        XCTAssertTrue(accepted)
        XCTAssertEqual(hub.persistedNominalVoltage(forDeviceId: stableUUID), 72.0)

        _ = hub.ingestTelemetry(
            LiveRideTelemetryInput(
                snapshot: snap,
                monotonicUptimeSec: 201.0,
                isStreaming: true,
                deviceId: stableUUID
            )
        )
        XCTAssertEqual(hub.lastResolvedNominalVoltageSource, .userConfigured)
    }

    // MARK: - 8. Integration: Stale BMS + Ninebot Online + Missing Vehicle Power through real TelemetrySourceArbiter

    func testStaleBMSWithNinebotOnlineAndMissingVehiclePowerStopsIntegratingThroughArbiter() {
        let hub = CustomRideSessionHub(config: CustomRideSessionConfig(bmsMaxAgeSec: 5.0))
        let scheduler = LiveTelemetryScheduler(
            config: .init(activeHz: 10.0, backgroundHz: 1.0, bmsMaxAgeSec: 5.0),
            sessionHub: hub
        )

        var bms = BMSTelemetry()
        bms.dischargePowerWatts = 3600.0
        bms.currentAmps = -50.0
        bms.packVoltageVolts = 72.0
        bms.lastUpdatedUptime = 100.0
        hub.updateBMSTelemetry(bms, connected: true, at: 100.0, monotonicUptime: 100.0)

        // Phase 1 (t=100..102): BMS fresh (3600W), Ninebot online with NO vehicle power -> 2 Wh consumed
        for sec in 0...2 {
            let mono = 100.0 + Double(sec)
            var nb = VehicleBLETelemetry()
            nb.speedKmh = 36.0
            nb.lastSpeedUpdatedUptime = mono
            nb.powerWatts = nil // vehicle reports no power
            let res = scheduler.sampleAndIngest(
                LiveTelemetryScheduler.RawSampleInput(
                    baseGpsSnapshot: TelemetrySnapshot(),
                    monotonicUptimeSec: mono,
                    wallTimestampSec: 1_700_000_000.0 + Double(sec),
                    isStreaming: true,
                    ninebotConnected: true,
                    ninebotTelemetry: nb,
                    bmsEnabled: true,
                    bmsUsePowerFallback: true,
                    bmsConnected: true,
                    bmsTelemetry: bms
                )
            )
            XCTAssertEqual(res.arbitrated.powerSource, .smartBMS)
            XCTAssertEqual(res.arbitrated.snapshot.vehiclePowerWatts, 3600.0)
        }
        XCTAssertEqual(hub.latestEnergyMetrics.consumedWh, 2.0, accuracy: 1e-4)

        // Phase 2 (t=106..115): BMS frozen at lastUpdatedUptime=100 (stale by 6..15s), still connected=true!
        // Ninebot BLE still online with speed=36 km/h and powerWatts=nil.
        // Arbiter MUST strip stale BMS fallback so consumedWh stays strictly 2.0 Wh (NOT +1 Wh/s).
        for sec in 6...15 {
            let mono = 100.0 + Double(sec)
            var nb = VehicleBLETelemetry()
            nb.speedKmh = 36.0
            nb.lastSpeedUpdatedUptime = mono
            nb.powerWatts = nil
            let res = scheduler.sampleAndIngest(
                LiveTelemetryScheduler.RawSampleInput(
                    baseGpsSnapshot: TelemetrySnapshot(),
                    monotonicUptimeSec: mono,
                    wallTimestampSec: 1_700_000_000.0 + Double(sec),
                    isStreaming: true,
                    ninebotConnected: true,
                    ninebotTelemetry: nb,
                    bmsEnabled: true,
                    bmsUsePowerFallback: true,
                    bmsConnected: true,
                    bmsTelemetry: bms
                )
            )
            XCTAssertEqual(res.arbitrated.powerSource, .none, "Stale BMS power leaked at t=\(mono)")
            XCTAssertNil(res.arbitrated.snapshot.vehiclePowerWatts, "Stale BMS power must not appear in snapshot.vehiclePowerWatts")
        }
        XCTAssertEqual(hub.latestEnergyMetrics.consumedWh, 2.0, accuracy: 1e-4)
    }

    // MARK: - 9. Integration: Stale BMS + Ninebot Online + Valid Vehicle Power falls back cleanly through Arbiter

    func testStaleBMSWithNinebotOnlineAndValidVehiclePowerFallsBackThroughArbiter() {
        let hub = CustomRideSessionHub(config: CustomRideSessionConfig(bmsMaxAgeSec: 5.0))
        let scheduler = LiveTelemetryScheduler(
            config: .init(activeHz: 10.0, backgroundHz: 1.0, bmsMaxAgeSec: 5.0),
            sessionHub: hub
        )

        var bms = BMSTelemetry()
        bms.dischargePowerWatts = 3600.0
        bms.lastUpdatedUptime = 200.0
        hub.updateBMSTelemetry(bms, connected: true, at: 200.0, monotonicUptime: 200.0)

        // Phase 1 (t=200..202): BMS fresh -> hub uses fresh BMS 3600W (+2.0 Wh)
        for sec in 0...2 {
            let mono = 200.0 + Double(sec)
            var nb = VehicleBLETelemetry()
            nb.speedKmh = 36.0
            nb.lastSpeedUpdatedUptime = mono
            nb.powerWatts = 1080.0
            nb.lastPowerUpdatedUptime = mono
            let res = scheduler.sampleAndIngest(
                LiveTelemetryScheduler.RawSampleInput(
                    baseGpsSnapshot: TelemetrySnapshot(),
                    monotonicUptimeSec: mono,
                    wallTimestampSec: 1_700_000_000.0 + Double(sec),
                    isStreaming: true,
                    ninebotConnected: true,
                    ninebotTelemetry: nb,
                    bmsEnabled: true,
                    bmsUsePowerFallback: true,
                    bmsConnected: true,
                    bmsTelemetry: bms
                )
            )
            XCTAssertEqual(res.arbitrated.powerSource, .vehicleBLE)
        }
        XCTAssertEqual(hub.latestEnergyMetrics.consumedWh, 2.0, accuracy: 1e-4)

        // Phase 2 (t=206..216): BMS stale (>5s), Ninebot vehicle power 1080W is fresh.
        // Hub MUST seamlessly fall back to Ninebot 1080W: 10s * 1080W / 3600 = +3.0 Wh -> total 5.0 Wh.
        for sec in 6...16 {
            let mono = 200.0 + Double(sec)
            var nb = VehicleBLETelemetry()
            nb.speedKmh = 36.0
            nb.lastSpeedUpdatedUptime = mono
            nb.powerWatts = 1080.0
            nb.lastPowerUpdatedUptime = mono
            let res = scheduler.sampleAndIngest(
                LiveTelemetryScheduler.RawSampleInput(
                    baseGpsSnapshot: TelemetrySnapshot(),
                    monotonicUptimeSec: mono,
                    wallTimestampSec: 1_700_000_000.0 + Double(sec),
                    isStreaming: true,
                    ninebotConnected: true,
                    ninebotTelemetry: nb,
                    bmsEnabled: true,
                    bmsUsePowerFallback: true,
                    bmsConnected: true,
                    bmsTelemetry: bms
                )
            )
            XCTAssertEqual(res.arbitrated.powerSource, .vehicleBLE)
            XCTAssertEqual(res.arbitrated.snapshot.vehiclePowerWatts, 1080.0)
        }
        // dt from 202->206 is 4s (clamped to EnergyCredibilityPolicy.maxIntegrationDtSec = 3s -> 0.9 Wh)
        // + 10s (206->216, 3.0 Wh) = +3.9 Wh -> 5.9 Wh
        XCTAssertEqual(hub.latestEnergyMetrics.consumedWh, 5.9, accuracy: 0.05)
    }

    // MARK: - 10. Integration: 24S Battery crossing 3.55V/Cell never flips tier or auto-persists

    func test24SBatteryCrossing355VCellThresholdNeverFlipsTierOrAutoPersists() {
        let stableUUID = "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE"

        // (a) Direct static check: without chemistry, 24S must NOT flip between 84V and 72V across 3.55V/cell
        var bmsHigh = BMSTelemetry()
        bmsHigh.cellCount = 24
        bmsHigh.cellVoltagesVolts = Array(repeating: 3.56, count: 24)
        bmsHigh.packVoltageVolts = 24.0 * 3.56 // 85.44V

        var bmsLow = BMSTelemetry()
        bmsLow.cellCount = 24
        bmsLow.cellVoltagesVolts = Array(repeating: 3.54, count: 24)
        bmsLow.packVoltageVolts = 24.0 * 3.54 // 84.96V

        XCTAssertEqual(
            CustomRideSessionHub.nominalVoltageFromBMSCellSpec(bmsHigh, chemistry: nil),
            CustomRideSessionHub.nominalVoltageFromBMSCellSpec(bmsLow, chemistry: nil)
        )
        XCTAssertNil(CustomRideSessionHub.nominalVoltageFromBMSCellSpec(bmsHigh, chemistry: nil))
        XCTAssertEqual(CustomRideSessionHub.nominalVoltageFromBMSCellSpec(bmsHigh, chemistry: .lfp), 72.0)
        XCTAssertEqual(CustomRideSessionHub.nominalVoltageFromBMSCellSpec(bmsLow, chemistry: .lfp), 72.0)
        XCTAssertEqual(CustomRideSessionHub.nominalVoltageFromBMSCellSpec(bmsHigh, chemistry: .ternaryLithium), 84.0)
        XCTAssertEqual(CustomRideSessionHub.nominalVoltageFromBMSCellSpec(bmsLow, chemistry: .ternaryLithium), 84.0)

        // (b) Live ride with unconfirmed 24S crossing 3.56V -> 3.54V: session dynamic range must NOT jump tier,
        //     and nothing is auto-persisted for the device UUID.
        let hub = CustomRideSessionHub()
        var rangeAt356: Double?
        var rangeAt354: Double?
        for sec in 0...50 {
            let mono = 1000.0 + Double(sec)
            let cellV = sec <= 40 ? 3.56 : 3.54
            var bms = BMSTelemetry()
            bms.cellCount = 24
            bms.cellVoltagesVolts = Array(repeating: cellV, count: 24)
            bms.packVoltageVolts = cellV * 24.0
            bms.remainingCapacityAh = 20.0
            bms.dischargePowerWatts = 1080.0
            bms.lastUpdatedUptime = mono
            hub.updateBMSTelemetry(bms, connected: true, at: mono, monotonicUptime: mono, deviceId: stableUUID)

            var snap = TelemetrySnapshot()
            snap.telemetrySource = .vehicleBLE
            snap.bleConnected = true
            snap.speedKmh = 36.0
            snap.vehiclePowerWatts = 1080.0
            let m = hub.ingestTelemetry(
                LiveRideTelemetryInput(snapshot: snap, monotonicUptimeSec: mono, isStreaming: true, deviceId: stableUUID)
            )
            if sec == 40 { rangeAt356 = m.dynamicRangeKm }
            if sec == 50 { rangeAt354 = m.dynamicRangeKm }
        }
        XCTAssertNotNil(rangeAt356)
        XCTAssertNotNil(rangeAt354)
        XCTAssertEqual(rangeAt356 ?? -1, rangeAt354 ?? -2, accuracy: 0.5)
        XCTAssertNil(hub.persistedNominalVoltage(forDeviceId: stableUUID))
    }

    // MARK: - 11. Integration: Paused rendering continues independent 1 Hz telemetry collection

    func testPausedRenderingContinuesIndependent1HzTelemetryCollection() {
        let hub = CustomRideSessionHub()
        let scheduler = LiveTelemetryScheduler(
            config: .init(activeHz: 10.0, backgroundHz: 1.0, bmsMaxAgeSec: 5.0),
            sessionHub: hub
        )

        // Pause rendering (simulating background/lock/stopped casting)
        scheduler.isRenderPaused = true
        XCTAssertEqual(scheduler.currentIntervalSec, 1.0, accuracy: 1e-6)

        // Advance independent 1 Hz telemetry loop for 20 seconds while rendering stays paused (0 render calls)
        for sec in 0...20 {
            let mono = 500.0 + Double(sec)
            XCTAssertTrue(scheduler.isSampleDue(atMonotonicUptime: mono))
            var nb = VehicleBLETelemetry()
            nb.speedKmh = 36.0
            nb.lastSpeedUpdatedUptime = mono
            nb.powerWatts = 1080.0
            nb.lastPowerUpdatedUptime = mono

            let res = scheduler.sampleAndIngest(
                LiveTelemetryScheduler.RawSampleInput(
                    baseGpsSnapshot: TelemetrySnapshot(),
                    monotonicUptimeSec: mono,
                    wallTimestampSec: 1_700_000_000.0 + Double(sec),
                    isStreaming: false,
                    ninebotConnected: true,
                    ninebotTelemetry: nb
                )
            )
            XCTAssertTrue(res.didIngest)
        }

        // 20s at 36 km/h = 0.20 km; 20s at 1080W = 6.0 Wh
        XCTAssertEqual(hub.latestEnergyMetrics.sessionDistanceKm, 0.20, accuracy: 0.005)
        XCTAssertEqual(hub.latestEnergyMetrics.consumedWh, 6.0, accuracy: 0.05)
    }

    // MARK: - 12. Integration: HTTP /api/status and on-demand /frame.jpg requests never mutate ride stats

    func testHTTPStatusAndOnDemandJPEGRequestsNeverMutateRideStats() {
        let hub = CustomRideSessionHub()
        let scheduler = LiveTelemetryScheduler(sessionHub: hub)
        let overlayHub = CustomOverlayHub()
        let canvas = NullMockDashCanvas(screen: .fiveInch)

        // Record 40s of real ride telemetry
        for sec in 0...40 {
            let mono = 800.0 + Double(sec)
            let wall = 1_700_000_000.0 + Double(sec)
            var baseGps = TelemetrySnapshot()
            baseGps.hasGPSFix = true
            var nb = VehicleBLETelemetry()
            nb.speedKmh = 36.0
            nb.lastSpeedUpdatedUptime = mono
            nb.powerWatts = 1080.0
            nb.lastPowerUpdatedUptime = mono
            _ = scheduler.sampleAndIngest(
                LiveTelemetryScheduler.RawSampleInput(
                    baseGpsSnapshot: baseGps,
                    monotonicUptimeSec: mono,
                    wallTimestampSec: wall,
                    isStreaming: true,
                    ninebotConnected: true,
                    ninebotTelemetry: nb,
                    coordinateSample: LiveTrackCoordinateSample(
                        latitude: 31.2304 + Double(sec) * 0.0001,
                        longitude: 121.4737,
                        altitudeMeters: 10.0,
                        fixUptimeSec: mono,
                        sampleTimestampSec: wall,
                        isValidFix: true
                    )
                )
            )
        }

        let metricsBefore = hub.latestEnergyMetrics
        let trackCountBefore = hub.currentSessionTrackPointCount
        let samplesBefore = scheduler.totalIngestedSamples

        // Simulate 50 rapid HTTP `/api/status` queries and `/frame.jpg` on-demand renders
        for i in 0..<50 {
            let roSnap = scheduler.buildReadOnlySnapshot(fallback: TelemetrySnapshot())
            _ = roSnap.speedKmh
            overlayHub.drawPostFrame(
                canvas: canvas,
                snapshot: roSnap,
                isLightTheme: false,
                sessionHub: hub,
                isPreview: false,
                monotonicUptime: 850.0 + Double(i) * 0.2
            )
        }

        XCTAssertEqual(hub.latestEnergyMetrics, metricsBefore)
        XCTAssertEqual(hub.currentSessionTrackPointCount, trackCountBefore)
        XCTAssertEqual(scheduler.totalIngestedSamples, samplesBefore)
    }

    // MARK: - 13. Integration: Stale GPS coordinates after GPS fix loss are NEVER repeatedly recorded in track

    func testStaleCoordinatesAfterGPSLossAreNeverRepeatedInTrack() {
        let hub = CustomRideSessionHub(config: CustomRideSessionConfig(maxGPSAgeForDistanceSec: 3.0))

        // Phase 1 (t=100..109): Valid GPS moving every second -> records 10 track points
        for sec in 0..<10 {
            let mono = 100.0 + Double(sec)
            let wall = 1_700_000_000.0 + Double(sec)
            var snap = TelemetrySnapshot()
            snap.telemetrySource = .vehicleBLE
            snap.bleConnected = true
            snap.hasGPSFix = true
            snap.speedKmh = 36.0
            _ = hub.ingestTelemetry(
                LiveRideTelemetryInput(
                    snapshot: snap,
                    monotonicUptimeSec: mono,
                    wallTimestampSec: wall,
                    isStreaming: true,
                    coordinateSample: LiveTrackCoordinateSample(
                        latitude: 39.9000 + Double(sec) * 0.0001,
                        longitude: 116.4000,
                        altitudeMeters: 40.0,
                        fixUptimeSec: mono,
                        sampleTimestampSec: wall,
                        isValidFix: true
                    )
                )
            )
        }
        let countAfterValidPhase = hub.currentSessionTrackPointCount
        XCTAssertEqual(countAfterValidPhase, 10)

        // Phase 2 (t=110..125): GPS fix lost (`hasGPSFix = false`) AND stale coordinate from t=109 re-sent
        let staleCoord = LiveTrackCoordinateSample(
            latitude: 39.9009,
            longitude: 116.4000,
            altitudeMeters: 40.0,
            fixUptimeSec: 109.0,
            sampleTimestampSec: 1_700_000_009.0,
            isValidFix: true
        )
        for sec in 10...25 {
            let mono = 100.0 + Double(sec)
            let wall = 1_700_000_000.0 + Double(sec)
            var snap = TelemetrySnapshot()
            snap.telemetrySource = .vehicleBLE
            snap.bleConnected = true
            snap.hasGPSFix = (sec >= 15) // Even if hasGPSFix flips true while coord is stale (>3s) and duplicate!
            snap.speedKmh = 36.0
            _ = hub.ingestTelemetry(
                LiveRideTelemetryInput(
                    snapshot: snap,
                    monotonicUptimeSec: mono,
                    wallTimestampSec: wall,
                    isStreaming: true,
                    coordinateSample: staleCoord
                )
            )
        }
        // During GPS loss with live BLE telemetry, stale GPS coordinates MUST NEVER be replayed;
        // instead, only 1 Hz `(0, 0)` coordinate-less telemetry points may be appended.
        let draftAfterLoss = hub.captureActiveDraftSnapshot()
        let validCoordCountAfterLoss = draftAfterLoss?.unflushedTrackPoints.filter { $0.point.hasValidCoordinate }.count ?? -1
        let zeroCoordCountAfterLoss = draftAfterLoss?.unflushedTrackPoints.filter { !$0.point.hasValidCoordinate }.count ?? -1
        XCTAssertEqual(validCoordCountAfterLoss, countAfterValidPhase)
        XCTAssertEqual(zeroCoordCountAfterLoss, 16)

        // Phase 3 (t=126): Fresh GPS fix recovers -> resumes recording valid GPS track points
        var recoveredSnap = TelemetrySnapshot()
        recoveredSnap.telemetrySource = .vehicleBLE
        recoveredSnap.bleConnected = true
        recoveredSnap.hasGPSFix = true
        recoveredSnap.speedKmh = 36.0
        _ = hub.ingestTelemetry(
            LiveRideTelemetryInput(
                snapshot: recoveredSnap,
                monotonicUptimeSec: 126.0,
                wallTimestampSec: 1_700_000_026.0,
                isStreaming: true,
                coordinateSample: LiveTrackCoordinateSample(
                    latitude: 39.9025,
                    longitude: 116.4000,
                    altitudeMeters: 40.0,
                    fixUptimeSec: 126.0,
                    sampleTimestampSec: 1_700_000_026.0,
                    isValidFix: true
                )
            )
        )
        let draftAfterRecovery = hub.captureActiveDraftSnapshot()
        let validCoordCountAfterRecovery = draftAfterRecovery?.unflushedTrackPoints.filter { $0.point.hasValidCoordinate }.count ?? -1
        XCTAssertEqual(validCoordCountAfterRecovery, countAfterValidPhase + 1)
    }

    // MARK: - 14. Integration (Real Yanyang Protocol): Partial register freeze must NOT keep expired power fresh

    func testYanyangRealProtocolPartialFreezeStopsStalePowerIntegration() {
        let driver = YanyangBMSDriver()
        let hub = CustomRideSessionHub(config: CustomRideSessionConfig(bmsMaxAgeSec: 5.0))
        let scheduler = LiveTelemetryScheduler(
            config: .init(activeHz: 10.0, backgroundHz: 1.0, bmsMaxAgeSec: 5.0),
            sessionHub: hub
        )

        var bmsTel = BMSTelemetry()
        // t = 100: Receive authentic Yanyang pack frame: 20S, 72.000V, 50.00A discharge -> 3600W
        let packFrame = Self.makeYanyangPackFrame(cellCount: 20, voltageMv: 72_000, rawCurrentCentiA: 5000)
        let rPack = driver.ingestNotification(packFrame, into: &bmsTel, now: Date(timeIntervalSince1970: 1_700_000_100), uptime: 100.0)
        XCTAssertEqual(rPack.validFrames, 1)
        XCTAssertEqual(bmsTel.dischargePowerWatts ?? 0, 3600.0, accuracy: 1.0)
        XCTAssertEqual(bmsTel.powerUpdatedUptime, 100.0)
        XCTAssertEqual(bmsTel.lastUpdatedUptime, 100.0)

        // t = 100..105: Even with bmsMaxAgeSec = 5.0, EnergyCredibilityPolicy.maxPowerSampleAgeSec (2.5s) caps
        // BMS power freshness, so only t = 100..102 (2s) integrates -> 3600W * 2s / 3600 = 2.0 Wh;
        // t = 103..105 (age 3s..5s > 2.5s) must stop integrating.
        for sec in 0...5 {
            let mono = 100.0 + Double(sec)
            hub.updateBMSTelemetry(bmsTel, connected: true, at: 1_700_000_000.0 + mono, monotonicUptime: bmsTel.lastUpdatedUptime)
            var nb = VehicleBLETelemetry()
            nb.speedKmh = 36.0
            nb.lastSpeedUpdatedUptime = mono
            nb.powerWatts = nil
            _ = scheduler.sampleAndIngest(
                LiveTelemetryScheduler.RawSampleInput(
                    baseGpsSnapshot: TelemetrySnapshot(),
                    monotonicUptimeSec: mono,
                    wallTimestampSec: 1_700_000_000.0 + mono,
                    isStreaming: true,
                    ninebotConnected: true,
                    ninebotTelemetry: nb,
                    bmsEnabled: true,
                    bmsUsePowerFallback: true,
                    bmsConnected: true,
                    bmsTelemetry: bmsTel
                )
            )
        }
        XCTAssertEqual(hub.latestEnergyMetrics.consumedWh, 2.0, accuracy: 0.05)

        // t = 106: Only SOC/Temp/Cap frame arrives (pack register is frozen!)
        let socFrame = Self.makeYanyangSocTempCapFrame(soc: 80, designDeciAh: 400, actualDeciAh: 320)
        let rSoc = driver.ingestNotification(socFrame, into: &bmsTel, now: Date(timeIntervalSince1970: 1_700_000_106), uptime: 106.0)
        XCTAssertEqual(rSoc.validFrames, 1)
        XCTAssertEqual(bmsTel.lastUpdatedUptime, 106.0, "General BMS uptime advances on SOC/temp frame")
        XCTAssertEqual(bmsTel.powerUpdatedUptime, 100.0, "Power uptime MUST NOT advance on non-power frame")

        // t = 106, 107: Even though lastUpdatedUptime is fresh (106), power is expired (age 6s, 7s > 2.5s freshness cap)
        var lastArbSource: TelemetryPowerSource = .smartBMS
        for sec in 6...7 {
            let mono = 100.0 + Double(sec)
            hub.updateBMSTelemetry(bmsTel, connected: true, at: 1_700_000_000.0 + mono, monotonicUptime: bmsTel.lastUpdatedUptime)
            var nb = VehicleBLETelemetry()
            nb.speedKmh = 36.0
            nb.lastSpeedUpdatedUptime = mono
            nb.powerWatts = nil
            let res = scheduler.sampleAndIngest(
                LiveTelemetryScheduler.RawSampleInput(
                    baseGpsSnapshot: TelemetrySnapshot(),
                    monotonicUptimeSec: mono,
                    wallTimestampSec: 1_700_000_000.0 + mono,
                    isStreaming: true,
                    ninebotConnected: true,
                    ninebotTelemetry: nb,
                    bmsEnabled: true,
                    bmsUsePowerFallback: true,
                    bmsConnected: true,
                    bmsTelemetry: bmsTel
                )
            )
            lastArbSource = res.arbitrated.powerSource
        }

        XCTAssertEqual(lastArbSource, .none)
        XCTAssertEqual(
            hub.latestEnergyMetrics.consumedWh,
            2.0,
            accuracy: 0.05,
            "Frozen pack register must stop integrating at 2.0 Wh (2.5s power freshness cap) even when SOC/temp frames keep refreshing"
        )
    }

    // MARK: - 15. Integration (Real Yanyang Protocol): Constant power with continuous pack frames MUST keep integrating

    func testYanyangConstantPowerContinuousPackRefreshKeepsIntegrating() {
        let driver = YanyangBMSDriver()
        let hub = CustomRideSessionHub(config: CustomRideSessionConfig(bmsMaxAgeSec: 5.0))
        let scheduler = LiveTelemetryScheduler(
            config: .init(activeHz: 10.0, backgroundHz: 1.0, bmsMaxAgeSec: 5.0),
            sessionHub: hub
        )

        var bmsTel = BMSTelemetry()
        let identicalPackFrame = Self.makeYanyangPackFrame(cellCount: 20, voltageMv: 72_000, rawCurrentCentiA: 5000)

        // Send the exact same 72V / 50A (3600W) pack frame every second for 10 seconds (t = 100..110)
        for sec in 0...10 {
            let mono = 100.0 + Double(sec)
            let rPack = driver.ingestNotification(
                identicalPackFrame,
                into: &bmsTel,
                now: Date(timeIntervalSince1970: 1_700_000_000.0 + mono),
                uptime: mono
            )
            XCTAssertEqual(rPack.validFrames, 1)
            XCTAssertEqual(bmsTel.powerUpdatedUptime, mono)

            hub.updateBMSTelemetry(bmsTel, connected: true, at: 1_700_000_000.0 + mono, monotonicUptime: mono)
            var nb = VehicleBLETelemetry()
            nb.speedKmh = 36.0
            nb.lastSpeedUpdatedUptime = mono
            nb.powerWatts = nil
            let res = scheduler.sampleAndIngest(
                LiveTelemetryScheduler.RawSampleInput(
                    baseGpsSnapshot: TelemetrySnapshot(),
                    monotonicUptimeSec: mono,
                    wallTimestampSec: 1_700_000_000.0 + mono,
                    isStreaming: true,
                    ninebotConnected: true,
                    ninebotTelemetry: nb,
                    bmsEnabled: true,
                    bmsUsePowerFallback: true,
                    bmsConnected: true,
                    bmsTelemetry: bmsTel
                )
            )
            XCTAssertEqual(res.arbitrated.powerSource, .smartBMS)
        }

        // 3600W * 10s / 3600 = 10.0 Wh
        XCTAssertEqual(hub.latestEnergyMetrics.consumedWh, 10.0, accuracy: 0.05)
    }

    // MARK: - 16. Integration: Inactive session (walking / pushing) NEVER integrates or archives; re-anchors on start

    func testInactiveSessionNeverIntegratesOrArchivesAndReanchorsOnStart() {
        let hub = CustomRideSessionHub(config: CustomRideSessionConfig(minimumArchiveDistanceKm: 0.10))
        let scheduler = LiveTelemetryScheduler(sessionHub: hub)

        // Phase 1: No BLE, no streaming, valid GPS walking/pushing at 2.0 km/h for 200 seconds
        for sec in 0...200 {
            let mono = 100.0 + Double(sec)
            let wall = 1_700_000_000.0 + mono
            var gps = TelemetrySnapshot()
            gps.telemetrySource = .gpsIMU
            gps.hasGPSFix = true
            gps.speedKmh = 2.0
            gps.vehiclePowerWatts = 300.0
            _ = scheduler.sampleAndIngest(
                LiveTelemetryScheduler.RawSampleInput(
                    baseGpsSnapshot: gps,
                    monotonicUptimeSec: mono,
                    wallTimestampSec: wall,
                    isStreaming: false,
                    ninebotConnected: false,
                    gpsSpeedValid: true,
                    gpsAgeSeconds: 0.2
                )
            )
        }

        XCTAssertFalse(hub.isSessionActive, "2 km/h without BLE or streaming must not activate session")
        XCTAssertEqual(hub.latestEnergyMetrics.sessionDistanceKm, 0.0, accuracy: 1e-9)
        XCTAssertEqual(hub.latestEnergyMetrics.consumedWh, 0.0, accuracy: 1e-9)
        XCTAssertEqual(hub.currentSessionMaxSpeedKmh, 0.0, accuracy: 1e-9)
        XCTAssertNil(
            hub.finalizeAndArchiveRecordedTrip(at: 1_700_000_300.0, reason: "manual"),
            "Inactive session must NEVER produce an archived trip"
        )

        // Phase 1b: Indoor GPS drift at 36 km/h WITHOUT dashboard/streaming/vehicle BLE/Yanyang BMS must NEVER activate session
        for sec in 0...10 {
            let mono = 301.0 + Double(sec)
            let wall = 1_700_000_000.0 + mono
            var gps = TelemetrySnapshot()
            gps.telemetrySource = .gpsIMU
            gps.hasGPSFix = true
            gps.speedKmh = 36.0
            _ = scheduler.sampleAndIngest(
                LiveTelemetryScheduler.RawSampleInput(
                    baseGpsSnapshot: gps,
                    monotonicUptimeSec: mono,
                    wallTimestampSec: wall,
                    isStreaming: false,
                    ninebotConnected: false,
                    bmsConnected: false,
                    gpsSpeedValid: true,
                    gpsAgeSeconds: 0.2
                )
            )
        }
        XCTAssertFalse(hub.isSessionActive, "GPS drift without dashboard/vehicle BLE/BMS link must never activate session")
        XCTAssertEqual(hub.latestEnergyMetrics.sessionDistanceKm, 0.0, accuracy: 1e-9)

        // Phase 2: Connected to Yanyang BMS and riding at 36 km/h (> 3 km/h) for 20 seconds (t = 320..340)
        for sec in 0...20 {
            let mono = 320.0 + Double(sec)
            let wall = 1_700_000_000.0 + mono
            var gps = TelemetrySnapshot()
            gps.telemetrySource = .gpsIMU
            gps.hasGPSFix = true
            gps.speedKmh = 36.0
            _ = scheduler.sampleAndIngest(
                LiveTelemetryScheduler.RawSampleInput(
                    baseGpsSnapshot: gps,
                    monotonicUptimeSec: mono,
                    wallTimestampSec: wall,
                    isStreaming: false,
                    ninebotConnected: false,
                    bmsConnected: true,
                    gpsSpeedValid: true,
                    gpsAgeSeconds: 0.2
                )
            )
        }

        XCTAssertTrue(hub.isSessionActive)
        // 20s @ 36 km/h = 0.20 km (anchor re-established at t=320, so prior drift is NOT integrated)
        XCTAssertEqual(hub.latestEnergyMetrics.sessionDistanceKm, 0.20, accuracy: 0.005)
        let archived = hub.finalizeAndArchiveRecordedTrip(at: 1_700_000_340.0, reason: "manual")
        XCTAssertNotNil(archived)
        XCTAssertEqual(archived?.summary.distanceKm ?? 0, 0.20, accuracy: 0.005)
        XCTAssertEqual(archived?.summary.durationSec ?? 0, 20.0, accuracy: 0.1)
        XCTAssertEqual(archived?.summary.avgSpeedKmh ?? 0, 36.0, accuracy: 0.5)
        XCTAssertEqual(archived?.summary.maxSpeedKmh ?? 0, 36.0, accuracy: 0.1)
    }

    // MARK: - 17. Integration: Stale GPS speed NEVER pollutes max speed or track speed

    func testStaleGPSSpeedNeverPollutesMaxSpeedOrTrackSpeed() {
        let hub = CustomRideSessionHub(
            config: CustomRideSessionConfig(minimumArchiveDistanceKm: 0.10, maxGPSAgeForDistanceSec: 3.0)
        )

        // First 14 seconds (t = 100..114): valid fresh GPS speed 36 km/h -> 140m
        for sec in 0...14 {
            let mono = 100.0 + Double(sec)
            let wall = 1_700_000_000.0 + mono
            var snap = TelemetrySnapshot()
            snap.telemetrySource = .gpsIMU
            snap.hasGPSFix = true
            snap.speedKmh = 36.0
            _ = hub.ingestTelemetry(
                LiveRideTelemetryInput(
                    snapshot: snap,
                    monotonicUptimeSec: mono,
                    wallTimestampSec: wall,
                    isStreaming: true,
                    gpsSpeedValid: true,
                    gpsAgeSeconds: 0.2,
                    coordinateSample: LiveTrackCoordinateSample(
                        latitude: 31.2300 + Double(sec) * 0.0001,
                        longitude: 121.4700,
                        altitudeMeters: 10.0,
                        fixUptimeSec: mono,
                        sampleTimestampSec: wall,
                        isValidFix: true
                    )
                )
            )
        }

        // t = 115: stale GPS sample claiming 90 km/h with age = 7.0s (> 3.0s)
        var staleSnap = TelemetrySnapshot()
        staleSnap.telemetrySource = .gpsIMU
        staleSnap.hasGPSFix = true
        staleSnap.speedKmh = 90.0
        _ = hub.ingestTelemetry(
            LiveRideTelemetryInput(
                snapshot: staleSnap,
                monotonicUptimeSec: 115.0,
                wallTimestampSec: 1_700_000_115.0,
                isStreaming: true,
                gpsSpeedValid: true,
                gpsAgeSeconds: 7.0,
                coordinateSample: LiveTrackCoordinateSample(
                    latitude: 31.2320,
                    longitude: 121.4700,
                    altitudeMeters: 10.0,
                    fixUptimeSec: 108.0,
                    sampleTimestampSec: 1_700_000_108.0,
                    isValidFix: true
                )
            )
        )

        XCTAssertEqual(hub.latestEnergyMetrics.sessionDistanceKm, 0.14, accuracy: 0.005)
        XCTAssertEqual(hub.currentSessionMaxSpeedKmh, 36.0, accuracy: 0.1)
        let archived = hub.finalizeAndArchiveRecordedTrip(at: 1_700_000_115.0, reason: "manual")
        XCTAssertNotNil(archived)
        XCTAssertEqual(archived?.summary.distanceKm ?? 0, 0.14, accuracy: 0.005)
        XCTAssertEqual(archived?.summary.maxSpeedKmh ?? 0, 36.0, accuracy: 0.1)
        XCTAssertFalse(archived?.trackPoints.contains(where: { $0.speedKmh > 40.0 }) ?? true)
    }

    // MARK: - 18. Per-device UUID battery profile isolation (no cross-device or global default leakage)

    func testPerDeviceBatteryUUIDIsolationAndNoImplicitDefaultOverwrite() {
        let uuidA = "11111111-2222-3333-4444-555555555555"
        let uuidB = "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE"
        let uuidC = "99999999-8888-7777-6666-555555555555"

        let hub = CustomRideSessionHub()

        // Confirm & save 84V 24S NCM 45Ah strictly for Device A
        let profileA = CustomBatteryPackProfile(
            nominalVoltageV: 84.0,
            chemistry: .ternaryLithium,
            cellCount: 24,
            capacityAh: 45.0,
            isUserConfirmed: true
        )
        XCTAssertTrue(hub.setUserConfirmedBatteryProfile(profileA, forDeviceUUID: uuidA))
        XCTAssertNil(hub.config.defaultBatteryProfile, "Saving device A must NEVER implicitly overwrite global default")
        XCTAssertNil(hub.batteryProfile(forDeviceUUID: uuidB), "Unconfigured device B must NOT inherit device A")

        // Verify Device A uses its confirmed 84V profile (dynamicRange = 20Ah * 84V / 30 Wh/km = 56 km)
        for sec in 0...50 {
            let mono = 100.0 + Double(sec)
            var bmsA = BMSTelemetry()
            bmsA.cellCount = 24
            bmsA.remainingCapacityAh = 20.0
            bmsA.dischargePowerWatts = 1080.0
            bmsA.lastUpdatedUptime = mono
            bmsA.powerUpdatedUptime = mono
            hub.updateBMSTelemetry(bmsA, connected: true, at: mono, monotonicUptime: mono, deviceId: uuidA)

            var snap = TelemetrySnapshot()
            snap.telemetrySource = .vehicleBLE
            snap.bleConnected = true
            snap.speedKmh = 36.0
            snap.vehiclePowerWatts = 1080.0
            _ = hub.ingestTelemetry(LiveRideTelemetryInput(snapshot: snap, monotonicUptimeSec: mono, isStreaming: true, deviceId: uuidA))
        }
        XCTAssertEqual(hub.lastResolvedNominalVoltageSource, .userConfigured)
        XCTAssertEqual(hub.latestEnergyMetrics.dynamicRangeKm ?? 0, 56.0, accuracy: 1.0)

        // Now even if an explicit global default (48V) exists, switching to unconfigured Device B (17S -> 60V)
        // must NOT inherit Device A (84V) OR global default (48V).
        var cfg = hub.config
        cfg.defaultBatteryProfile = CustomBatteryPackProfile(nominalVoltageV: 48.0, chemistry: .lfp, cellCount: 16, capacityAh: 30.0, isUserConfirmed: true)
        hub.config = cfg

        hub.resetSession()
        for sec in 0...50 {
            let mono = 300.0 + Double(sec)
            var bmsB = BMSTelemetry()
            bmsB.cellCount = 17 // Unambiguous 60V spec
            bmsB.remainingCapacityAh = 20.0
            bmsB.dischargePowerWatts = 1080.0
            bmsB.lastUpdatedUptime = mono
            bmsB.powerUpdatedUptime = mono
            hub.updateBMSTelemetry(bmsB, connected: true, at: mono, monotonicUptime: mono, deviceId: uuidB)

            var snap = TelemetrySnapshot()
            snap.telemetrySource = .vehicleBLE
            snap.bleConnected = true
            snap.speedKmh = 36.0
            snap.vehiclePowerWatts = 1080.0
            _ = hub.ingestTelemetry(LiveRideTelemetryInput(snapshot: snap, monotonicUptimeSec: mono, isStreaming: true, deviceId: uuidB))
        }
        // Device B: 20Ah * 60V / 30 Wh/km = 40.0 km (from deterministic BMS 17S spec, NOT 84V from A or 48V from default)
        XCTAssertEqual(hub.lastResolvedNominalVoltageSource, .bmsCellSpec)
        XCTAssertEqual(hub.latestEnergyMetrics.dynamicRangeKm ?? 0, 40.0, accuracy: 1.0)
        XCTAssertNil(hub.batteryProfile(forDeviceUUID: uuidC))
    }

    // MARK: - 19. Rev 4: Ride peak power & regen never pollute across sessions while BLE stays connected

    func testPeakPowerAndRegenDoNotPolluteAcrossSessionsWhileBLEConnected() {
        let hub = CustomRideSessionHub(
            config: CustomRideSessionConfig(
                autoStopOnPowerOffEnabled: true,
                powerOffDebounceSec: 5.0,
                minimumArchiveDistanceKm: 0.10
            )
        )
        let scheduler = LiveTelemetryScheduler(
            config: .init(activeHz: 10.0, backgroundHz: 1.0, bmsMaxAgeSec: 5.0),
            sessionHub: hub
        )

        // Trip 1 (t = 100..115): 3600W discharge + 1800W regen, upstream snapshot & BMS carry cumulative peaks
        var bms = BMSTelemetry()
        bms.packVoltageVolts = 72.0
        bms.cellCount = 20
        for sec in 0...15 {
            let mono = 100.0 + Double(sec)
            let wall = 1_700_000_000.0 + mono
            bms.dischargePowerWatts = (sec == 10) ? -1800.0 : 3600.0
            bms.currentAmps = (sec == 10) ? 25.0 : -50.0
            bms.peakPowerWatts = 3600.0
            bms.peakRegenWatts = 1800.0
            bms.lastUpdatedUptime = mono
            bms.powerUpdatedUptime = mono
            hub.updateBMSTelemetry(bms, connected: true, at: wall, monotonicUptime: mono)

            var nb = VehicleBLETelemetry()
            nb.speedKmh = 36.0
            nb.lastSpeedUpdatedUptime = mono
            nb.powerWatts = bms.dischargePowerWatts
            nb.lastPowerUpdatedUptime = mono

            var baseGps = TelemetrySnapshot()
            baseGps.peakPowerWatts = 3600.0
            baseGps.peakRegenWatts = 1800.0

            _ = scheduler.sampleAndIngest(
                LiveTelemetryScheduler.RawSampleInput(
                    baseGpsSnapshot: baseGps,
                    monotonicUptimeSec: mono,
                    wallTimestampSec: wall,
                    isStreaming: true,
                    ninebotConnected: true,
                    ninebotTelemetry: nb,
                    bmsEnabled: true,
                    bmsUsePowerFallback: true,
                    bmsConnected: true,
                    bmsTelemetry: bms
                )
            )
            _ = hub.evaluatePowerOffAutoStop(
                isStreaming: true,
                bleConnected: true,
                vehicleMainPowerOn: true,
                isSimulated: false,
                at: wall
            )
        }

        let trip1 = hub.finalizeAndArchiveRecordedTrip(at: 1_700_000_115.0, reason: "manual")
        XCTAssertNotNil(trip1)
        XCTAssertEqual(trip1?.summary.peakPowerWatts ?? 0, 3600.0, accuracy: 0.1)
        XCTAssertEqual(trip1?.summary.peakRegenWatts ?? 0, 1800.0, accuracy: 0.1)

        // Trip 2 (t = 200..215): BLE stays connected; live power is strictly <= 720W (with -300W regen on 1 tick),
        // while upstream snapshot.peakPowerWatts & bms.peakPowerWatts STILL carry Trip 1's 3600W / 1800W!
        for sec in 0...15 {
            let mono = 200.0 + Double(sec)
            let wall = 1_700_000_000.0 + mono
            bms.dischargePowerWatts = (sec == 10) ? -300.0 : 720.0
            bms.currentAmps = (sec == 10) ? 4.17 : -10.0
            bms.peakPowerWatts = 3600.0
            bms.peakRegenWatts = 1800.0
            bms.lastUpdatedUptime = mono
            bms.powerUpdatedUptime = mono
            hub.updateBMSTelemetry(bms, connected: true, at: wall, monotonicUptime: mono)

            var nb = VehicleBLETelemetry()
            nb.speedKmh = 36.0
            nb.lastSpeedUpdatedUptime = mono
            nb.powerWatts = bms.dischargePowerWatts
            nb.lastPowerUpdatedUptime = mono

            var baseGps = TelemetrySnapshot()
            baseGps.peakPowerWatts = 3600.0
            baseGps.peakRegenWatts = 1800.0

            _ = scheduler.sampleAndIngest(
                LiveTelemetryScheduler.RawSampleInput(
                    baseGpsSnapshot: baseGps,
                    monotonicUptimeSec: mono,
                    wallTimestampSec: wall,
                    isStreaming: true,
                    ninebotConnected: true,
                    ninebotTelemetry: nb,
                    bmsEnabled: true,
                    bmsUsePowerFallback: true,
                    bmsConnected: true,
                    bmsTelemetry: bms
                )
            )
            _ = hub.evaluatePowerOffAutoStop(
                isStreaming: true,
                bleConnected: true,
                vehicleMainPowerOn: true,
                isSimulated: false,
                at: wall
            )
        }

        // Auto-stop archive via vehicle power off + 5s debounce
        let offStart = 1_700_000_216.0
        XCTAssertNil(
            hub.evaluatePowerOffAutoStop(
                isStreaming: true,
                bleConnected: true,
                vehicleMainPowerOn: false,
                isSimulated: false,
                at: offStart
            )
        )
        let autoAction = hub.evaluatePowerOffAutoStop(
            isStreaming: true,
            bleConnected: true,
            vehicleMainPowerOn: false,
            isSimulated: false,
            at: offStart + 5.1
        )
        XCTAssertNotNil(autoAction?.archivedTrip)
        XCTAssertEqual(autoAction?.archivedTrip?.peakPowerWatts ?? 0, 720.0, accuracy: 0.1)
        XCTAssertEqual(autoAction?.archivedTrip?.peakRegenWatts ?? 0, 300.0, accuracy: 0.1)

        // Trip 3 (t = 300..315): strictly 720W discharge with ZERO regen, stale 3600W/1800W still in snapshot/bms
        for sec in 0...15 {
            let mono = 300.0 + Double(sec)
            let wall = 1_700_000_000.0 + mono
            bms.dischargePowerWatts = 720.0
            bms.currentAmps = -10.0
            bms.peakPowerWatts = 3600.0
            bms.peakRegenWatts = 1800.0
            bms.lastUpdatedUptime = mono
            bms.powerUpdatedUptime = mono
            hub.updateBMSTelemetry(bms, connected: true, at: wall, monotonicUptime: mono)

            var nb = VehicleBLETelemetry()
            nb.speedKmh = 36.0
            nb.lastSpeedUpdatedUptime = mono
            nb.powerWatts = 720.0
            nb.lastPowerUpdatedUptime = mono

            var baseGps = TelemetrySnapshot()
            baseGps.peakPowerWatts = 3600.0
            baseGps.peakRegenWatts = 1800.0

            _ = scheduler.sampleAndIngest(
                LiveTelemetryScheduler.RawSampleInput(
                    baseGpsSnapshot: baseGps,
                    monotonicUptimeSec: mono,
                    wallTimestampSec: wall,
                    isStreaming: true,
                    ninebotConnected: true,
                    ninebotTelemetry: nb,
                    bmsEnabled: true,
                    bmsUsePowerFallback: true,
                    bmsConnected: true,
                    bmsTelemetry: bms
                )
            )
        }
        let trip3 = hub.finalizeAndArchiveRecordedTrip(at: 1_700_000_315.0, reason: "manual")
        XCTAssertNotNil(trip3)
        XCTAssertEqual(trip3?.summary.peakPowerWatts ?? 0, 720.0, accuracy: 0.1)
        XCTAssertEqual(trip3?.summary.peakRegenWatts ?? -1, 0.0, accuracy: 0.1)
    }

    // MARK: - 20. Rev 4: Global default & fallbackNominalPackWh never pollute unconfigured UUID devices

    func testGlobalDefaultAndFallbackCapacityNeverPolluteNewDeviceUUID() {
        let newUUID = "12345678-1234-1234-1234-1234567890AB"
        let globalProfile = CustomBatteryPackProfile(
            nominalVoltageV: 84.0,
            chemistry: .ternaryLithium,
            cellCount: 24,
            capacityAh: 80.0,
            isUserConfirmed: true
        )
        let hub = CustomRideSessionHub(
            config: CustomRideSessionConfig(
                fallbackNominalPackWh: 2160.0,
                defaultBatteryProfile: globalProfile
            )
        )

        // Ride 40s at 36 km/h & 1080W (0.40 km -> 30 Wh/km), SOC 50%, NO BMS capacity, known newUUID
        var metrics = CustomEnergyMetrics()
        for sec in 0...40 {
            let mono = 100.0 + Double(sec)
            var snap = TelemetrySnapshot()
            snap.telemetrySource = .vehicleBLE
            snap.bleConnected = true
            snap.speedKmh = 36.0
            snap.vehiclePowerWatts = 1080.0
            snap.batteryNominalVoltage = 72
            snap.vehicleBatteryPercent = 50
            metrics = hub.ingestTelemetry(
                LiveRideTelemetryInput(
                    snapshot: snap,
                    monotonicUptimeSec: mono,
                    isStreaming: true,
                    deviceId: newUUID
                )
            )
        }
        XCTAssertEqual(metrics.whPerKm ?? 0, 30.0, accuracy: 0.2)
        // Must NOT inherit 112 km (84V*80Ah*50%/30) or 36 km (2160Wh*50%/30)
        XCTAssertNil(metrics.dynamicRangeKm)
        XCTAssertEqual(metrics.compactOverlayLabel, "30 Wh/km · 剩 -- km")

        // 1) When fresh BMS remainingCapacityAh arrives (20Ah @ 72V), dynamicRangeKm recovers to 48 km
        var bms = BMSTelemetry()
        bms.remainingCapacityAh = 20.0
        bms.socPercent = 50
        bms.dischargePowerWatts = 1080.0
        bms.lastUpdatedUptime = 141.0
        bms.powerUpdatedUptime = 141.0
        hub.updateBMSTelemetry(bms, connected: true, at: 141.0, monotonicUptime: 141.0, deviceId: newUUID)

        var snapWithBms = TelemetrySnapshot()
        snapWithBms.telemetrySource = .vehicleBLE
        snapWithBms.bleConnected = true
        snapWithBms.speedKmh = 36.0
        snapWithBms.vehiclePowerWatts = 1080.0
        snapWithBms.batteryNominalVoltage = 72
        snapWithBms.vehicleBatteryPercent = 50
        let withBmsMetrics = hub.ingestTelemetry(
            LiveRideTelemetryInput(
                snapshot: snapWithBms,
                monotonicUptimeSec: 141.0,
                isStreaming: true,
                deviceId: newUUID
            )
        )
        XCTAssertEqual(withBmsMetrics.dynamicRangeKm ?? 0, 48.0, accuracy: 0.5)

        // 2) Without BMS capacity, saving a per-device confirmed profile (72V, 40Ah) for newUUID restores 50% * 2880Wh / 30 = 48 km
        hub.updateBMSTelemetry(BMSTelemetry(), connected: false, at: 142.0, monotonicUptime: 142.0)
        XCTAssertTrue(
            hub.setUserConfirmedBatteryProfile(
                CustomBatteryPackProfile(nominalVoltageV: 72.0, chemistry: .ternaryLithium, cellCount: 20, capacityAh: 40.0, isUserConfirmed: true),
                forDeviceUUID: newUUID
            )
        )
        let withProfileMetrics = hub.ingestTelemetry(
            LiveRideTelemetryInput(
                snapshot: snapWithBms,
                monotonicUptimeSec: 142.0,
                isStreaming: true,
                deviceId: newUUID
            )
        )
        XCTAssertEqual(withProfileMetrics.dynamicRangeKm ?? 0, 48.0, accuracy: 0.5)
    }

    // MARK: - 21. Rev 4: Unified battery profile target resolution across 5 scenarios

    func testUnifiedBatteryProfileTargetResolutionAndIsolation() {
        let uuidA = "11111111-2222-3333-4444-555555555555"
        let uuidB = "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE"
        let uuidC = "99999999-8888-7777-6666-555555555555"

        // 1. Online BMS takes highest priority
        let t1 = CustomRideSessionHub.resolveBatteryProfileTarget(
            onlineBMSDeviceUUID: uuidA.lowercased(),
            onlineVehicleBLEDeviceUUID: uuidB,
            preferredBMSDeviceUUID: uuidC
        )
        XCTAssertEqual(t1, .onlineBMS(uuidA))
        XCTAssertEqual(t1.deviceUUID, uuidA)
        XCTAssertTrue(t1.isOnline)

        // 2. BMS offline + Vehicle BLE online -> onlineVehicleBLE
        let t2 = CustomRideSessionHub.resolveBatteryProfileTarget(
            onlineBMSDeviceUUID: nil,
            onlineVehicleBLEDeviceUUID: uuidB.lowercased(),
            preferredBMSDeviceUUID: uuidC
        )
        XCTAssertEqual(t2, .onlineVehicleBLE(uuidB))
        XCTAssertEqual(t2.deviceUUID, uuidB)
        XCTAssertTrue(t2.isOnline)

        // 3. Both offline + valid preferred BMS -> offlinePreferredBMS
        let t3 = CustomRideSessionHub.resolveBatteryProfileTarget(
            onlineBMSDeviceUUID: nil,
            onlineVehicleBLEDeviceUUID: nil,
            preferredBMSDeviceUUID: uuidC.lowercased()
        )
        XCTAssertEqual(t3, .offlinePreferredBMS(uuidC))
        XCTAssertEqual(t3.deviceUUID, uuidC)
        XCTAssertFalse(t3.isOnline)

        // 4. Switching BMS A -> B updates resolved target without cross-writing profiles
        let hub = CustomRideSessionHub()
        let profA = CustomBatteryPackProfile(nominalVoltageV: 84.0, chemistry: .ternaryLithium, cellCount: 24, capacityAh: 80.0, isUserConfirmed: true)
        let targetA = CustomRideSessionHub.resolveBatteryProfileTarget(
            onlineBMSDeviceUUID: uuidA,
            onlineVehicleBLEDeviceUUID: nil,
            preferredBMSDeviceUUID: nil
        )
        XCTAssertEqual(targetA.deviceUUID, uuidA)
        XCTAssertTrue(hub.setUserConfirmedBatteryProfile(profA, forDeviceUUID: targetA.deviceUUID!))

        let targetB = CustomRideSessionHub.resolveBatteryProfileTarget(
            onlineBMSDeviceUUID: uuidB,
            onlineVehicleBLEDeviceUUID: nil,
            preferredBMSDeviceUUID: uuidA
        )
        XCTAssertEqual(targetB, .onlineBMS(uuidB))
        XCTAssertNil(hub.batteryProfile(forDeviceUUID: targetB.deviceUUID!))

        let profB = CustomBatteryPackProfile(nominalVoltageV: 60.0, chemistry: .lfp, cellCount: 19, capacityAh: 30.0, isUserConfirmed: true)
        XCTAssertTrue(hub.setUserConfirmedBatteryProfile(profB, forDeviceUUID: targetB.deviceUUID!))
        XCTAssertEqual(hub.batteryProfile(forDeviceUUID: uuidA), profA)
        XCTAssertEqual(hub.batteryProfile(forDeviceUUID: uuidB), profB)

        // 5. All offline without valid UUID (including non-UUID advertised name) -> globalDefault
        let t5 = CustomRideSessionHub.resolveBatteryProfileTarget(
            onlineBMSDeviceUUID: nil,
            onlineVehicleBLEDeviceUUID: nil,
            preferredBMSDeviceUUID: "YYBMS-24S"
        )
        XCTAssertEqual(t5, .globalDefault)
        XCTAssertNil(t5.deviceUUID)
        XCTAssertFalse(t5.isOnline)
    }

    // MARK: - Real Yanyang Modbus Frame Builders

    private static func makeYanyangModbusReply(payload: [UInt8], slaveID: UInt8 = 0x01) -> Data {
        var frame: [UInt8] = [slaveID, 0x03, UInt8(payload.count)]
        frame.append(contentsOf: payload)
        let crc = BMSChecksum.crc16Modbus(frame[...])
        frame.append(UInt8(crc & 0xFF))
        frame.append(UInt8((crc >> 8) & 0xFF))
        return Data(frame)
    }

    private static func makeYanyangPackFrame(
        cellCount: UInt8,
        batteryType: UInt8 = 0,
        voltageMv: UInt32,
        rawCurrentCentiA: Int32
    ) -> Data {
        var p = [UInt8](repeating: 0, count: 12)
        p[0] = cellCount
        p[1] = batteryType
        p[2] = UInt8(voltageMv & 0xFF)
        p[3] = UInt8((voltageMv >> 8) & 0xFF)
        p[4] = UInt8((voltageMv >> 16) & 0xFF)
        p[5] = UInt8((voltageMv >> 24) & 0xFF)
        let curBits = UInt32(bitPattern: rawCurrentCentiA)
        p[6] = UInt8(curBits & 0xFF)
        p[7] = UInt8((curBits >> 8) & 0xFF)
        p[8] = UInt8((curBits >> 16) & 0xFF)
        p[9] = UInt8((curBits >> 24) & 0xFF)
        return makeYanyangModbusReply(payload: p)
    }

    private static func makeYanyangSocTempCapFrame(
        soc: UInt8,
        designDeciAh: UInt16,
        actualDeciAh: UInt16
    ) -> Data {
        var p = [UInt8](repeating: 0, count: 18)
        p[0] = UInt8(clamping: 30 + 40)
        p[1] = UInt8(clamping: 35 + 40)
        p[2] = UInt8(clamping: 26 + 40)
        p[3] = UInt8(clamping: 27 + 40)
        p[12] = UInt8(designDeciAh & 0xFF)
        p[13] = UInt8((designDeciAh >> 8) & 0xFF)
        p[14] = UInt8(actualDeciAh & 0xFF)
        p[15] = UInt8((actualDeciAh >> 8) & 0xFF)
        p[16] = soc
        p[17] = 99
        return makeYanyangModbusReply(payload: p)
    }

    // MARK: - 22. Rev 4.1: Previous session BMS power cache must not pollute new session while BMS refresh is delayed

    func testPreviousSessionBMSPowerCacheDoesNotPolluteNewSessionWhileBMSDelayed() {
        let hub = CustomRideSessionHub(
            config: CustomRideSessionConfig(
                autoStopOnPowerOffEnabled: true,
                powerOffDebounceSec: 5.0,
                minimumArchiveDistanceKm: 0.05,
                bmsMaxAgeSec: 5.0,
                vehiclePowerMaxAgeSec: 5.0
            )
        )
        let scheduler = LiveTelemetryScheduler(
            config: .init(activeHz: 10.0, backgroundHz: 1.0, bmsMaxAgeSec: 5.0),
            sessionHub: hub
        )
        let uuid = "12345678-1234-1234-1234-1234567890AB"

        func makeBle(speed: Double, power: Double, uptime: TimeInterval) -> VehicleBLETelemetry {
            var ble = VehicleBLETelemetry()
            ble.speedKmh = speed
            ble.lastSpeedUpdatedUptime = uptime
            ble.powerWatts = power
            ble.lastPowerUpdatedUptime = uptime
            ble.batteryPercent = 80
            return ble
        }

        // Trip 1 (t = 100..115, 15s): BMS reports 3600W (72V * 50A), vehicle BLE reports 720W.
        var lastTrip1BMS = BMSTelemetry()
        for sec in 0...15 {
            let mono = 100.0 + Double(sec)
            let wall = 1_700_000_000.0 + mono
            var bms = BMSTelemetry()
            bms.packVoltageVolts = 72.0
            bms.currentAmps = -50.0
            bms.dischargePowerWatts = 3600.0
            bms.socPercent = 80
            bms.lastUpdatedUptime = mono
            bms.powerUpdatedUptime = mono
            lastTrip1BMS = bms
            hub.updateBMSTelemetry(bms, connected: true, at: wall, monotonicUptime: mono, deviceId: uuid)

            _ = scheduler.sampleAndIngest(
                LiveTelemetryScheduler.RawSampleInput(
                    baseGpsSnapshot: TelemetrySnapshot(),
                    monotonicUptimeSec: mono,
                    wallTimestampSec: wall,
                    isStreaming: true,
                    ninebotConnected: true,
                    ninebotTelemetry: makeBle(speed: 36.0, power: 720.0, uptime: mono),
                    bmsEnabled: true,
                    bmsUsePowerFallback: true,
                    bmsConnected: true,
                    bmsTelemetry: bms
                )
            )
        }

        // Manual archive at t = 115 while keeping BLE & BMS connected (live BMS display cache stays intact).
        let trip1 = hub.finalizeAndArchiveRecordedTrip(at: 1_700_000_115.0, reason: "manual")
        XCTAssertNotNil(trip1)
        XCTAssertEqual(trip1?.summary.peakPowerWatts ?? 0, 3600.0, accuracy: 1.0)
        XCTAssertEqual(trip1?.summary.consumedWh ?? 0, 15.0, accuracy: 0.1)

        // Live display cache is NOT wiped and BMS remains connected.
        let cachedDisplay = hub.currentBMSState(atMonotonicUptime: 116.0)
        XCTAssertTrue(cachedDisplay.connected)
        XCTAssertEqual(cachedDisplay.telemetry?.dischargePowerWatts ?? 0, 3600.0, accuracy: 0.1)

        // Trip 2 (t = 116..131, 15s): vehicle BLE power is 720W throughout.
        // For the first 3 seconds (t = 116, 117, 118), BMS power frame is delayed (still holding Trip 1's t=115 3600W cache).
        // Even if a non-power SOC frame arrives at t=117, it must NOT activate Trip 1's 3600W power cache.
        // At t = 119..131, fresh BMS power frames arrive at 720W (72V * 10A).
        var currentBMS = lastTrip1BMS
        for sec in 0...15 {
            let mono = 116.0 + Double(sec)
            let wall = 1_700_000_000.0 + mono
            if sec == 1 {
                // Non-power SOC frame at t=117: updates general uptime, keeps powerUpdatedUptime = 115.0
                currentBMS.socPercent = 79
                currentBMS.lastUpdatedUptime = mono
                hub.updateBMSTelemetry(currentBMS, connected: true, at: wall, monotonicUptime: mono, deviceId: uuid)
            } else if sec >= 3 {
                // Fresh BMS power frame from t=119 onwards: 720W
                var freshBMS = BMSTelemetry()
                freshBMS.packVoltageVolts = 72.0
                freshBMS.currentAmps = -10.0
                freshBMS.dischargePowerWatts = 720.0
                freshBMS.socPercent = 79
                freshBMS.lastUpdatedUptime = mono
                freshBMS.powerUpdatedUptime = mono
                currentBMS = freshBMS
                hub.updateBMSTelemetry(freshBMS, connected: true, at: wall, monotonicUptime: mono, deviceId: uuid)
            }

            _ = scheduler.sampleAndIngest(
                LiveTelemetryScheduler.RawSampleInput(
                    baseGpsSnapshot: TelemetrySnapshot(),
                    monotonicUptimeSec: mono,
                    wallTimestampSec: wall,
                    isStreaming: true,
                    ninebotConnected: true,
                    ninebotTelemetry: makeBle(speed: 36.0, power: 720.0, uptime: mono),
                    bmsEnabled: true,
                    bmsUsePowerFallback: true,
                    bmsConnected: true,
                    bmsTelemetry: currentBMS
                )
            )
        }

        let trip2 = hub.finalizeAndArchiveRecordedTrip(at: 1_700_000_131.0, reason: "manual")
        XCTAssertNotNil(trip2)
        // Must use valid 720W vehicle power during the 3s BMS delay, NEVER Trip 1's cached 3600W.
        // Expected: peakPowerWatts = 720W (NOT 3600W), consumedWh = 720 * 15 / 3600 = 3.0 Wh (NOT 4.6 Wh).
        XCTAssertEqual(trip2?.summary.peakPowerWatts ?? 0, 720.0, accuracy: 1.0)
        XCTAssertEqual(trip2?.summary.consumedWh ?? 0, 3.0, accuracy: 0.05)
    }

    // MARK: - 23. SPEED-03: Unified anti-bypass guard strips Hall lead delta from blackbox & ride stats

    func testLiveTelemetrySchedulerStripsHallLeadDeltaFromBlackboxStatsAndTrack() {
        func runRide(leadDeltaKmh: Double) -> RecordedTrip {
            let hub = CustomRideSessionHub(
                config: CustomRideSessionConfig(minimumArchiveDistanceKm: 0.05)
            )
            let scheduler = LiveTelemetryScheduler(
                config: .init(activeHz: 10.0, backgroundHz: 1.0, bmsMaxAgeSec: 5.0),
                sessionHub: hub
            )
            for sec in 0...20 {
                let mono = 500.0 + Double(sec)
                let wall = 1_700_000_000.0 + mono
                var baseGps = TelemetrySnapshot()
                baseGps.hasGPSFix = true
                var nb = VehicleBLETelemetry()
                nb.speedKmh = 40.0
                nb.lastSpeedUpdatedUptime = mono
                nb.powerWatts = 1080.0
                nb.lastPowerUpdatedUptime = mono
                _ = scheduler.sampleAndIngest(
                    LiveTelemetryScheduler.RawSampleInput(
                        baseGpsSnapshot: baseGps,
                        monotonicUptimeSec: mono,
                        wallTimestampSec: wall,
                        isStreaming: true,
                        ninebotConnected: true,
                        ninebotTelemetry: nb,
                        ninebotSpeedMultiplier: 0.900, // 40.0 * 0.900 = 36.0 km/h
                        ninebotSpeedLeadDeltaKmh: leadDeltaKmh,
                        coordinateSample: LiveTrackCoordinateSample(
                            latitude: 31.2300 + Double(sec) * 0.0001,
                            longitude: 121.4700,
                            altitudeMeters: 10.0,
                            fixUptimeSec: mono,
                            sampleTimestampSec: wall,
                            isValidFix: true
                        )
                    )
                )
            }
            return hub.finalizeAndArchiveRecordedTrip(at: 1_700_000_520.0, reason: "manual")!
        }

        let baseline = runRide(leadDeltaKmh: 0.0)
        let withLead = runRide(leadDeltaKmh: 5.5)

        XCTAssertEqual(baseline.summary.distanceKm, 0.20, accuracy: 0.005)
        XCTAssertEqual(withLead.summary.distanceKm, baseline.summary.distanceKm, accuracy: 1e-9)
        XCTAssertEqual(withLead.summary.maxSpeedKmh, baseline.summary.maxSpeedKmh, accuracy: 1e-9)
        XCTAssertEqual(withLead.summary.avgSpeedKmh, baseline.summary.avgSpeedKmh, accuracy: 1e-9)
        XCTAssertEqual(withLead.summary.maxSpeedKmh, 36.0, accuracy: 0.01)
        XCTAssertEqual(withLead.trackPoints.count, baseline.trackPoints.count)
        for (lhs, rhs) in zip(withLead.trackPoints, baseline.trackPoints) {
            XCTAssertEqual(lhs.speedKmh, rhs.speedKmh, accuracy: 1e-9)
            XCTAssertEqual(lhs.speedKmh, 36.0, accuracy: 0.01)
        }
    }

    func testCustomRideSessionHubDirectIngestStripsAnnotatedHallLeadDelta() {
        let hub = CustomRideSessionHub(
            config: CustomRideSessionConfig(minimumArchiveDistanceKm: 0.05)
        )
        for sec in 0...20 {
            let mono = 600.0 + Double(sec)
            let wall = 1_700_000_000.0 + mono
            var snap = TelemetrySnapshot()
            snap.telemetrySource = .vehicleBLE
            snap.bleConnected = true
            snap.hasGPSFix = true
            // Display speed 41.0 km/h = 36.0 km/h calibrated + 5.0 km/h lead prediction
            snap.speedKmh = 41.0
            snap.vehiclePowerWatts = 1080.0
            _ = hub.ingestTelemetry(
                LiveRideTelemetryInput(
                    snapshot: snap,
                    monotonicUptimeSec: mono,
                    wallTimestampSec: wall,
                    isStreaming: true,
                    coordinateSample: LiveTrackCoordinateSample(
                        latitude: 31.2300 + Double(sec) * 0.0001,
                        longitude: 121.4700,
                        altitudeMeters: 10.0,
                        fixUptimeSec: mono,
                        sampleTimestampSec: wall,
                        isValidFix: true
                    ),
                    hallSpeedLeadDeltaKmh: 5.0
                )
            )
        }
        let trip = hub.finalizeAndArchiveRecordedTrip(at: 1_700_000_620.0, reason: "manual")
        XCTAssertNotNil(trip)
        XCTAssertEqual(trip?.summary.distanceKm ?? 0, 0.20, accuracy: 0.005)
        XCTAssertEqual(trip?.summary.maxSpeedKmh ?? 0, 36.0, accuracy: 0.01)
        XCTAssertFalse(trip?.trackPoints.contains(where: { $0.speedKmh > 36.5 }) ?? true)
    }

    func testTripDisplayCoordinateAppliesGcj02InMainlandChinaAndPreservesOverseas() {
        // Shanghai (mainland China): WGS-84 -> GCJ-02 must shift by ~300-600m
        let shLat = 31.2304
        let shLon = 121.4737
        let shDisp = TripGeoMath.toDisplayCoordinate(latitude: shLat, longitude: shLon)
        let shiftMeters = TripGeoMath.haversineMeters(lat1: shLat, lon1: shLon, lat2: shDisp.latitude, lon2: shDisp.longitude)
        XCTAssertGreaterThan(shiftMeters, 200.0)
        XCTAssertLessThan(shiftMeters, 800.0)

        // San Francisco (overseas): must remain untouched
        let sfLat = 37.7749
        let sfLon = -122.4194
        let sfDisp = TripGeoMath.toDisplayCoordinate(latitude: sfLat, longitude: sfLon)
        XCTAssertEqual(sfDisp.latitude, sfLat, accuracy: 1e-9)
        XCTAssertEqual(sfDisp.longitude, sfLon, accuracy: 1e-9)
    }
}

private final class NullMockDashCanvas: DashCanvas {
    let screen: DashScreenProfile
    init(screen: DashScreenProfile) { self.screen = screen }
    func save() {}
    func restore() {}
    func translate(dx: Double, dy: Double) {}
    func scale(sx: Double, sy: Double) {}
    func clipRect(rect: DashRect) {}
    func clipPath(path: DashPath, evenOdd: Bool) {}
    func clipStrokedPath(path: DashPath, lineWidth: Double, cap: DashLineCap, join: DashLineJoin) {}
    func clipOutKeepouts() {}
    func clipOutNinebotKeepouts() {}
    func setShadow(blur: Double, color: DashColor) {}
    func clearShadow() {}
    func setFontDesign(design: DashFontDesign) {}
    func fillRect(rect: DashRect, color: DashColor) {}
    func fillPath(path: DashPath, color: DashColor) {}
    func strokePath(path: DashPath, color: DashColor, lineWidth: Double, cap: DashLineCap, join: DashLineJoin, dash: [Double]?) {}
    func fillCircle(cx: Double, cy: Double, radius: Double, color: DashColor) {}
    func drawLine(x1: Double, y1: Double, x2: Double, y2: Double, color: DashColor, width: Double, cap: DashLineCap) {}
    func drawArc(cx: Double, cy: Double, radius: Double, startDeg: Double, endDeg: Double, color: DashColor, lineWidth: Double, cap: DashLineCap) {}
    func drawPill(rect: DashRect, fill: DashColor, stroke: DashColor, radius: Double) {}
    func drawSolidCard(rect: DashRect, fill: DashColor, stroke: DashColor, radius: Double) {}
    func drawGlassCard(rect: DashRect) {}
    func fillLinearGradient(rect: DashRect, x1: Double, y1: Double, x2: Double, y2: Double, colors: [DashColor], locations: [Double]?) {}
    func drawRadialGlow(cx: Double, cy: Double, radius: Double, innerColor: DashColor, outerColor: DashColor) {}
    func drawRadialGradient(cx: Double, cy: Double, radius: Double, colors: [DashColor], locations: [Double]) {}
    func drawText(text: String, x: Double, y: Double, size: Double, weight: DashFontWeight, color: DashColor, align: DashTextAlign, monoDigits: Bool, glowColor: DashColor?, skew: Double, kern: Double, strokeColor: DashColor?, strokeWidthPercent: Double) {}
    func drawGradientText(text: String, x: Double, y: Double, size: Double, colors: [DashColor], glowColor: DashColor, skew: Double, align: DashTextAlign, kern: Double, horizontal: Bool) {}
    func drawImage(name: String, cx: Double, cy: Double, width: Double, height: Double, anchorX: Double, anchorY: Double, rotationDeg: Double, scaleX: Double, scaleY: Double, alpha: Double, additive: Bool) {}
    var hasCustomWallpaper: Bool { false }
    func drawCustomWallpaper(rect: DashRect) {}
}
