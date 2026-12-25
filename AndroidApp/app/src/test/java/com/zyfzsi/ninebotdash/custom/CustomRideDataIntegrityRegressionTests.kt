// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.custom

import com.zyfzsi.ninebotdash.core.battery.BatteryChemistry
import com.zyfzsi.ninebotdash.core.battery.BatterySettingsConfig
import com.zyfzsi.ninebotdash.core.battery.BatteryVoltagePlatform
import com.zyfzsi.ninebotdash.core.ble.VehicleBLETelemetry
import com.zyfzsi.ninebotdash.core.bms.BMSChecksum
import com.zyfzsi.ninebotdash.core.bms.BMSTelemetry
import com.zyfzsi.ninebotdash.core.bms.YanyangBMSDriver
import com.zyfzsi.ninebotdash.core.controller.TelemetryPowerSource
import com.zyfzsi.ninebotdash.core.custom.HallGPSSpeedCalibrator
import com.zyfzsi.ninebotdash.core.telemetry.TelemetrySnapshot
import com.zyfzsi.ninebotdash.core.telemetry.TelemetrySource
import com.zyfzsi.ninebotdash.sensor.AndroidLocationMotionProvider
import com.zyfzsi.ninebotdash.renderer.DashCanvas
import com.zyfzsi.ninebotdash.renderer.DashColor
import com.zyfzsi.ninebotdash.renderer.DashFontDesign
import com.zyfzsi.ninebotdash.renderer.DashFontWeight
import com.zyfzsi.ninebotdash.renderer.DashLineCap
import com.zyfzsi.ninebotdash.renderer.DashLineJoin
import com.zyfzsi.ninebotdash.renderer.DashPath
import com.zyfzsi.ninebotdash.renderer.DashRect
import com.zyfzsi.ninebotdash.renderer.DashScreenProfile
import com.zyfzsi.ninebotdash.renderer.DashTextAlign
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.floor

/**
 * Regression suite covering real-vehicle data integrity, renderer/telemetry decoupling,
 * single-source distance integration, BMS/GPS freshness, and lifecycle continuity.
 * 1:1 port of Swift `CustomRideDataIntegrityRegressionTests.swift` (24 tests).
 */
class CustomRideDataIntegrityRegressionTests {

    // MARK: - 1. 36 km/h for 100s with 100m-quantized vehicle odometer -> 1.0 km ± 1%

    @Test
    fun constant36Kmh100SecondsWith100mQuantizedOdometerDoesNotDoubleCount() {
        for (hz in listOf(1, 10, 30)) {
            val hub = CustomRideSessionHub()
            val dt = 1.0 / hz.toDouble()
            val totalSteps = 100 * hz
            var lastMetrics = CustomEnergyMetrics()

            for (step in 0..totalSteps) {
                val elapsed = step.toDouble() * dt
                val wallSec = 1_700_000_000.0 + elapsed
                val snap = TelemetrySnapshot(
                    timestampMs = (wallSec * 1000.0).toLong(),
                    telemetrySource = TelemetrySource.VEHICLE_BLE,
                    bleConnected = true,
                    dashboardConnected = true,
                    speedKmh = 36.0,
                    tripDistanceKm = floor((36.0 * elapsed / 3600.0) / 0.1) * 0.1,
                    vehiclePowerWatts = 1080.0,
                    batteryNominalVoltage = 72,
                    vehicleBatteryPercent = 80
                )
                val input = LiveRideTelemetryInput(
                    snapshot = snap,
                    monotonicUptimeSec = 1000.0 + elapsed,
                    wallTimestampSec = wallSec,
                    isStreaming = true,
                    isLiveSession = true
                )
                lastMetrics = hub.ingestTelemetry(input)
            }

            assertEquals(
                "Distance double-counted at $hz Hz: got ${lastMetrics.sessionDistanceKm} km",
                1.0,
                lastMetrics.sessionDistanceKm,
                0.01
            )
            assertEquals(1.0, lastMetrics.vehicleOdometerCheckDeltaKm, 0.01)
        }
    }

    // MARK: - 2. 1080W for 100s -> 30 Wh consumed, 30 Wh/km average

    @Test
    fun constant1080WFor100SecondsProduces30WhAnd30WhPerKm() {
        val hub = CustomRideSessionHub()
        var lastMetrics = CustomEnergyMetrics()

        for (sec in 0..100) {
            val elapsed = sec.toDouble()
            val mono = 2000.0 + elapsed
            val wall = 1_700_000_000.0 + elapsed

            val bms = BMSTelemetry(
                socPercent = 75,
                packVoltageVolts = 75.6,
                currentAmps = -(1080.0 / 75.6),
                dischargePowerWatts = 1080.0,
                remainingCapacityAh = 20.0,
                designCapacityAh = 30.0,
                cellCount = 20,
                lastUpdatedUptimeSec = mono,
                powerUpdatedUptimeSec = mono
            )
            hub.updateBMSTelemetry(bms, connected = true, atTimestampSec = wall, monotonicUptimeSec = mono, deviceId = "YYBMS-TEST")

            val snap = TelemetrySnapshot(
                timestampMs = (wall * 1000.0).toLong(),
                telemetrySource = TelemetrySource.VEHICLE_BLE,
                bleConnected = true,
                dashboardConnected = true,
                speedKmh = 36.0,
                tripDistanceKm = floor((elapsed * 0.01) / 0.1) * 0.1,
                vehiclePowerWatts = 1080.0,
                batteryNominalVoltage = 72,
                vehicleBatteryPercent = 75
            )
            lastMetrics = hub.ingestTelemetry(
                LiveRideTelemetryInput(
                    snapshot = snap,
                    monotonicUptimeSec = mono,
                    wallTimestampSec = wall,
                    isStreaming = true,
                    isLiveSession = true,
                    deviceId = "YYBMS-TEST"
                )
            )
        }

        assertEquals(1.0, lastMetrics.sessionDistanceKm, 0.01)
        assertEquals(30.0, lastMetrics.consumedWh, 0.05)
        assertEquals(0.0, lastMetrics.regenWh, 1e-6)
        assertEquals(30.0, lastMetrics.whPerKm ?: 0.0, 0.2)

        val archived = hub.finalizeAndArchiveCurrentSession(atTimestampSec = 1_700_000_100.0, reason = "test")
        assertNotNull(archived)
        assertEquals(30.0, archived?.consumedWh ?: 0.0, 0.05)
        assertEquals(30.0, archived?.avgWhPerKm ?: 0.0, 0.2)
    }

    // MARK: - 3. 5 / 15 / 30 / 60 FPS independent render timelines through real LiveTelemetryScheduler + TelemetrySourceArbiter

    @Test
    fun identicalTelemetryAcross5_15_30_60FPSRenderingProducesIdenticalStats() {
        data class SimResult(val metrics: CustomEnergyMetrics, val renderedFrames: Int, val ingestedSamples: Int)

        fun runSimulation(renderFps: Int): SimResult {
            val hub = CustomRideSessionHub()
            val scheduler = LiveTelemetryScheduler(
                config = LiveTelemetryScheduler.Config(activeHz = 10.0, backgroundHz = 1.0, bmsMaxAgeSec = 5.0),
                sessionHub = hub
            )
            val overlayHub = CustomOverlayHub()
            val canvas = NullMockDashCanvas(DashScreenProfile.FIVE_INCH)

            val durationSec = 60.0
            val telemetryDt = 1.0 / 10.0
            val renderDt = 1.0 / renderFps.toDouble()

            var nextTelemetryT = 0.0
            var nextRenderT = 0.0
            var telemetryStep = 0
            var renderedFrames = 0
            var latestSnap = TelemetrySnapshot()

            while (nextTelemetryT <= durationSec + 1e-9 || nextRenderT <= durationSec + 1e-9) {
                val runTelemetry = nextTelemetryT <= nextRenderT + 1e-9 && nextTelemetryT <= durationSec + 1e-9
                if (runTelemetry) {
                    val elapsed = nextTelemetryT
                    val mono = 3000.0 + elapsed
                    val wall = 1_700_000_000.0 + elapsed

                    val baseGps = TelemetrySnapshot(
                        timestampMs = (wall * 1000.0).toLong(),
                        dashboardConnected = true,
                        batteryNominalVoltage = 72,
                        vehicleBatteryPercent = 70
                    )
                    val nb = VehicleBLETelemetry(
                        speedKmh = 36.0,
                        lastSpeedUpdatedUptimeSec = mono,
                        tripDistanceKm = floor((elapsed * 0.01) / 0.1) * 0.1,
                        powerWatts = if (telemetryStep % 20 < 15) 1200.0 else -400.0,
                        lastPowerUpdatedUptimeSec = mono,
                        batteryPercent = 70,
                        lastBatteryUpdatedUptimeSec = mono
                    )
                    val res = scheduler.sampleAndIngest(
                        LiveTelemetryScheduler.RawSampleInput(
                            baseGpsSnapshot = baseGps,
                            monotonicUptimeSec = mono,
                            wallTimestampSec = wall,
                            isDemoMode = false,
                            isStreaming = true,
                            preferNinebotBLE = true,
                            ninebotConnected = true,
                            ninebotTelemetry = nb,
                            ninebotSpeedHz = 10.0
                        )
                    )
                    latestSnap = res.arbitrated.snapshot
                    telemetryStep += 1
                    nextTelemetryT = telemetryStep.toDouble() * telemetryDt
                } else if (nextRenderT <= durationSec + 1e-9) {
                    val mono = 3000.0 + nextRenderT
                    overlayHub.drawPostFrame(
                        canvas = canvas,
                        snapshot = latestSnap,
                        isLightTheme = false,
                        sessionHub = hub,
                        isPreview = false,
                        monotonicUptimeSec = mono
                    )
                    renderedFrames += 1
                    nextRenderT = renderedFrames.toDouble() * renderDt
                } else {
                    break
                }
            }
            return SimResult(hub.latestEnergyMetrics, renderedFrames, scheduler.totalIngestedSamples)
        }

        val r5 = runSimulation(5)
        val r15 = runSimulation(15)
        val r30 = runSimulation(30)
        val r60 = runSimulation(60)

        assertEquals(301, r5.renderedFrames)
        assertEquals(901, r15.renderedFrames)
        assertEquals(1801, r30.renderedFrames)
        assertEquals(3601, r60.renderedFrames)
        assertEquals(601, r5.ingestedSamples)
        assertEquals(601, r15.ingestedSamples)
        assertEquals(601, r30.ingestedSamples)
        assertEquals(601, r60.ingestedSamples)

        for (other in listOf(r15.metrics, r30.metrics, r60.metrics)) {
            assertEquals(r5.metrics.sessionDistanceKm, other.sessionDistanceKm, 1e-9)
            assertEquals(r5.metrics.consumedWh, other.consumedWh, 1e-9)
            assertEquals(r5.metrics.regenWh, other.regenWh, 1e-9)
            assertEquals(r5.metrics.whPerKm ?: -1.0, other.whPerKm ?: -1.0, 1e-9)
            assertEquals(r5.metrics.dynamicRangeKm ?: -1.0, other.dynamicRangeKm ?: -1.0, 1e-9)
        }
    }

    // MARK: - 4. Opening Theme Gallery during active ride NEVER mutates or resets real stats

    @Test
    fun themeGalleryPreviewDuringActiveRideDoesNotPolluteOrResetRealSession() {
        val hub = CustomRideSessionHub()
        val overlayHub = CustomOverlayHub()
        val canvas = NullMockDashCanvas(DashScreenProfile.FIVE_INCH)

        val afternoonBase = 1_700_057_600.0
        for (sec in 0..50) {
            val mono = 5000.0 + sec.toDouble()
            val wall = afternoonBase + sec.toDouble()
            val snap = TelemetrySnapshot(
                timestampMs = (wall * 1000.0).toLong(),
                telemetrySource = TelemetrySource.VEHICLE_BLE,
                bleConnected = true,
                dashboardConnected = true,
                hasGPSFix = true,
                speedKmh = 36.0,
                vehiclePowerWatts = 1080.0,
                batteryNominalVoltage = 72,
                vehicleBatteryPercent = 80
            )
            hub.ingestTelemetry(
                LiveRideTelemetryInput(
                    snapshot = snap,
                    monotonicUptimeSec = mono,
                    wallTimestampSec = wall,
                    isStreaming = true,
                    isLiveSession = true,
                    coordinateSample = LiveTrackCoordinateSample(
                        latitude = 39.9042 + sec.toDouble() * 0.0001,
                        longitude = 116.4074,
                        altitudeMeters = 42.0,
                        fixUptimeSec = mono,
                        sampleTimestampSec = wall,
                        isValidFix = true
                    )
                )
            )
        }

        val beforeMetrics = hub.latestEnergyMetrics
        val beforeTracks = hub.currentSessionTrackPointCount
        val beforeExtremes = hub.currentSessionBMSExtremes()
        assertEquals(0.5, beforeMetrics.sessionDistanceKm, 0.01)
        assertEquals(15.0, beforeMetrics.consumedWh, 0.05)
        assertTrue(beforeTracks > 10)

        val gallerySnap = TelemetrySnapshot(
            timestampMs = ((afternoonBase - 14_400.0) * 1000.0).toLong(),
            speedKmh = 48.2,
            tripDistanceKm = 12.64,
            vehiclePowerWatts = 1480.0,
            isSimulated = false,
            dashboardConnected = true,
            bleConnected = true,
            telemetrySource = TelemetrySource.VEHICLE_BLE
        )

        overlayHub.drawPostFrame(canvas, gallerySnap, isLightTheme = false, sessionHub = hub, isPreview = false, monotonicUptimeSec = 5060.0)
        overlayHub.drawPostFrame(canvas, gallerySnap, isLightTheme = true, sessionHub = hub, isPreview = true, monotonicUptimeSec = 5061.0)

        assertEquals(beforeMetrics, hub.latestEnergyMetrics)
        assertEquals(beforeTracks, hub.currentSessionTrackPointCount)
        assertEquals(beforeExtremes, hub.currentSessionBMSExtremes())
    }

    // MARK: - 5. Simulated / Demo ride strictly isolated from Real ride

    @Test
    fun simulatedRideDoesNotPolluteRealRide() {
        val hub = CustomRideSessionHub()

        for (sec in 0..40) {
            val mono = 6000.0 + sec.toDouble()
            val snap = TelemetrySnapshot(
                timestampMs = ((1_700_000_000.0 + sec.toDouble()) * 1000.0).toLong(),
                telemetrySource = TelemetrySource.VEHICLE_BLE,
                bleConnected = true,
                dashboardConnected = true,
                speedKmh = 36.0,
                vehiclePowerWatts = 1080.0
            )
            hub.ingestTelemetry(
                LiveRideTelemetryInput(snapshot = snap, monotonicUptimeSec = mono, isStreaming = true, isLiveSession = true)
            )
        }
        val realBefore = hub.latestEnergyMetrics

        for (sec in 41..80) {
            val mono = 6000.0 + sec.toDouble()
            val demoSnap = TelemetrySnapshot(
                timestampMs = ((1_700_000_000.0 + sec.toDouble()) * 1000.0).toLong(),
                telemetrySource = TelemetrySource.DEMO,
                isSimulated = true,
                speedKmh = 75.0,
                vehiclePowerWatts = 4500.0
            )
            hub.ingestTelemetry(
                LiveRideTelemetryInput(snapshot = demoSnap, monotonicUptimeSec = mono, isStreaming = true, isLiveSession = true)
            )
            val nonLiveSnap = demoSnap.copy(isSimulated = false, telemetrySource = TelemetrySource.VEHICLE_BLE)
            hub.ingestTelemetry(
                LiveRideTelemetryInput(snapshot = nonLiveSnap, monotonicUptimeSec = mono + 0.5, isStreaming = false, isLiveSession = false)
            )
        }

        assertEquals(realBefore, hub.latestEnergyMetrics)
    }

    // MARK: - 6. Stale GPS & Stale BMS excluded; power direction & dynamic source switch verified

    @Test
    fun staleGPSRejectedByCalibratorAndDeduplicatesSameSampleTimestamp() {
        val cal = HallGPSSpeedCalibrator()

        // 1. Stale GPS age (> 1.2s) must be rejected
        for (i in 0 until 15) {
            val sample = HallGPSSpeedCalibrator.PairedSample(
                uptime = 100.0 + i.toDouble(),
                rawHallSpeedKmh = 50.0,
                hallAgeSeconds = 0.1,
                gpsSpeedKmh = 45.0,
                gpsLocked = true,
                gpsHorizontalAccuracy = 5.0,
                gpsSpeedAccuracy = 0.4,
                gpsAgeSeconds = 2.5,
                gpsSampleTimestamp = 1000.0 + i.toDouble()
            )
            assertNull(cal.ingest(sample, currentMultiplier = 1.0))
        }

        // 2. Repeated consumption of the exact same GPS sample timestamp across high-rate ticks must be ignored
        cal.resetAll()
        for (i in 0 until 25) {
            val sample = HallGPSSpeedCalibrator.PairedSample(
                uptime = 200.0 + i.toDouble() * 0.5,
                rawHallSpeedKmh = 50.0,
                hallAgeSeconds = 0.1,
                gpsSpeedKmh = 45.0,
                gpsLocked = true,
                gpsHorizontalAccuracy = 5.0,
                gpsSpeedAccuracy = 0.4,
                gpsAgeSeconds = 0.2,
                gpsSampleTimestamp = 2000.0
            )
            assertNull(cal.ingest(sample, currentMultiplier = 1.0))
        }

        // 3. Poor GPS speed accuracy (> maxSpeedAccuracyMps) must be rejected
        cal.resetAll()
        for (i in 0 until 15) {
            val sample = HallGPSSpeedCalibrator.PairedSample(
                uptime = 300.0 + i.toDouble(),
                rawHallSpeedKmh = 50.0,
                hallAgeSeconds = 0.1,
                gpsSpeedKmh = 45.0,
                gpsLocked = true,
                gpsHorizontalAccuracy = 5.0,
                gpsSpeedAccuracy = 3.5,
                gpsAgeSeconds = 0.2,
                gpsSampleTimestamp = 3000.0 + i.toDouble()
            )
            assertNull(cal.ingest(sample, currentMultiplier = 1.0))
        }
    }

    @Test
    fun staleBMSPowerIsNotIntegratedAndSwitchesDynamicallyWithFreshnessAndDirection() {
        val hub = CustomRideSessionHub(
            config = CustomRideSessionConfig(bmsMaxAgeSec = 5.0, maxGPSAgeForDistanceSec = 3.0)
        )

        var bms = BMSTelemetry(
            dischargePowerWatts = 3600.0,
            currentAmps = -50.0,
            packVoltageVolts = 72.0,
            lastUpdatedUptimeSec = 100.0,
            powerUpdatedUptimeSec = 100.0
        )
        hub.updateBMSTelemetry(bms, connected = true, atTimestampSec = 100.0, monotonicUptimeSec = 100.0)

        for (sec in 0..2) {
            val mono = 100.0 + sec.toDouble()
            val snap = TelemetrySnapshot(
                telemetrySource = TelemetrySource.VEHICLE_BLE,
                bleConnected = true,
                speedKmh = 36.0,
                vehiclePowerWatts = 1800.0
            )
            hub.ingestTelemetry(LiveRideTelemetryInput(snapshot = snap, monotonicUptimeSec = mono, isStreaming = true))
        }
        assertEquals(2.0, hub.latestEnergyMetrics.consumedWh, 1e-4)

        for (sec in 6..10) {
            val mono = 100.0 + sec.toDouble()
            val snap = TelemetrySnapshot(
                telemetrySource = TelemetrySource.GPS_IMU,
                bleConnected = false,
                hasGPSFix = true,
                speedKmh = 36.0,
                vehiclePowerWatts = null
            )
            hub.ingestTelemetry(
                LiveRideTelemetryInput(
                    snapshot = snap,
                    monotonicUptimeSec = mono,
                    isStreaming = true,
                    gpsSpeedValid = true,
                    gpsAgeSeconds = 0.3
                )
            )
        }
        assertEquals(2.0, hub.latestEnergyMetrics.consumedWh, 1e-4)

        val distBeforeStaleGPS = hub.latestEnergyMetrics.sessionDistanceKm
        val staleGpsSnap = TelemetrySnapshot(
            telemetrySource = TelemetrySource.GPS_IMU,
            bleConnected = false,
            hasGPSFix = true,
            speedKmh = 50.0
        )
        hub.ingestTelemetry(
            LiveRideTelemetryInput(
                snapshot = staleGpsSnap,
                monotonicUptimeSec = 112.0,
                isStreaming = true,
                gpsSpeedValid = true,
                gpsAgeSeconds = 6.0
            )
        )
        assertEquals(distBeforeStaleGPS, hub.latestEnergyMetrics.sessionDistanceKm, 1e-9)

        bms = bms.copy(dischargePowerWatts = -1800.0, currentAmps = 25.0, lastUpdatedUptimeSec = 113.0, powerUpdatedUptimeSec = 113.0)
        hub.updateBMSTelemetry(bms, connected = true, atTimestampSec = 113.0, monotonicUptimeSec = 113.0)
        for (sec in 13..15) {
            val mono = 100.0 + sec.toDouble()
            bms = bms.copy(lastUpdatedUptimeSec = mono, powerUpdatedUptimeSec = mono)
            hub.updateBMSTelemetry(bms, connected = true, atTimestampSec = mono, monotonicUptimeSec = mono)
            val snap = TelemetrySnapshot(
                telemetrySource = TelemetrySource.VEHICLE_BLE,
                bleConnected = true,
                speedKmh = 36.0,
                vehiclePowerWatts = 0.0
            )
            hub.ingestTelemetry(LiveRideTelemetryInput(snapshot = snap, monotonicUptimeSec = mono, isStreaming = true))
        }
        assertEquals(1.5, hub.latestEnergyMetrics.regenWh, 1e-4)
    }

    // MARK: - 7. Disconnect/reconnect, wall-clock jump, background gap & per-device nominal voltage

    @Test
    fun disconnectReconnectWallClockJumpAndBackgroundGapMaintainContinuity() {
        val hub = CustomRideSessionHub()

        for (sec in 0..30) {
            val wall = 1_700_000_000.0 + sec.toDouble()
            val snap = TelemetrySnapshot(
                timestampMs = (wall * 1000.0).toLong(),
                telemetrySource = TelemetrySource.VEHICLE_BLE,
                bleConnected = true,
                dashboardConnected = true,
                speedKmh = 36.0,
                tripDistanceKm = 10.0 + floor((sec.toDouble() * 0.01) / 0.1) * 0.1,
                vehiclePowerWatts = 1080.0
            )
            hub.ingestTelemetry(
                LiveRideTelemetryInput(
                    snapshot = snap,
                    monotonicUptimeSec = 1000.0 + sec.toDouble(),
                    wallTimestampSec = wall,
                    isStreaming = true
                )
            )
        }
        assertEquals(0.30, hub.latestEnergyMetrics.sessionDistanceKm, 0.005)
        assertEquals(9.0, hub.latestEnergyMetrics.consumedWh, 0.05)

        val jumpedWall = 1_700_000_031.0 - 3600.0
        val wallJumpSnap = TelemetrySnapshot(
            timestampMs = (jumpedWall * 1000.0).toLong(),
            telemetrySource = TelemetrySource.VEHICLE_BLE,
            bleConnected = true,
            speedKmh = 36.0,
            tripDistanceKm = 10.3,
            vehiclePowerWatts = 1080.0
        )
        hub.ingestTelemetry(
            LiveRideTelemetryInput(
                snapshot = wallJumpSnap,
                monotonicUptimeSec = 1031.0,
                wallTimestampSec = jumpedWall,
                isStreaming = true
            )
        )
        assertEquals(0.31, hub.latestEnergyMetrics.sessionDistanceKm, 0.005)

        val reconnectSnap = TelemetrySnapshot(
            timestampMs = 1_700_000_051_000L,
            telemetrySource = TelemetrySource.VEHICLE_BLE,
            bleConnected = false,
            speedKmh = 0.0
        )
        hub.ingestTelemetry(
            LiveRideTelemetryInput(snapshot = reconnectSnap, monotonicUptimeSec = 1051.0, isStreaming = false)
        )

        for (sec in 0..10) {
            val wall = 1_700_000_052.0 + sec.toDouble()
            val snap = TelemetrySnapshot(
                timestampMs = (wall * 1000.0).toLong(),
                telemetrySource = TelemetrySource.VEHICLE_BLE,
                bleConnected = true,
                speedKmh = 36.0,
                tripDistanceKm = 0.0,
                vehiclePowerWatts = 1080.0
            )
            hub.ingestTelemetry(
                LiveRideTelemetryInput(snapshot = snap, monotonicUptimeSec = 1052.0 + sec.toDouble(), isStreaming = true)
            )
        }
        assertEquals(0.41, hub.latestEnergyMetrics.sessionDistanceKm, 0.015)
    }

    @Test
    fun nominalVoltagePrefersUserConfirmedUUIDProfileAndNeverAutoPersistsUnconfirmedGuesses() {
        val hub = CustomRideSessionHub()
        val stableUUID = "11111111-2222-3333-4444-555555555555"

        val snap = TelemetrySnapshot(
            telemetrySource = TelemetrySource.VEHICLE_BLE,
            bleConnected = true,
            speedKmh = 36.0,
            vehiclePowerWatts = 1080.0,
            vehicleBatteryVoltage = 84.0,
            vehicleBatteryPercent = 100,
            batteryNominalVoltage = null
        )

        for (sec in 0..40) {
            hub.ingestTelemetry(
                LiveRideTelemetryInput(
                    snapshot = snap,
                    monotonicUptimeSec = 100.0 + sec.toDouble(),
                    isStreaming = true,
                    deviceId = stableUUID
                )
            )
        }
        assertEquals(NominalVoltageSource.TRANSIENT_VOLTAGE_ESTIMATE, hub.lastResolvedNominalVoltageSource)
        assertNull(hub.persistedNominalVoltage(forDeviceId = stableUUID))
        assertNull(hub.batteryProfile(forDeviceId = stableUUID))

        val rejectedByName = hub.setUserConfirmedBatteryProfile(
            CustomBatteryPackProfile(nominalVoltageV = 72.0, chemistry = BatteryChemistry.LFP, cellCount = 24, capacityAh = 50.0, isUserConfirmed = true),
            forDeviceId = "YYBMS-24S"
        )
        assertFalse(rejectedByName)
        assertNull(hub.batteryProfile(forDeviceId = "YYBMS-24S"))

        val rejectedUnconfirmed = hub.setUserConfirmedBatteryProfile(
            CustomBatteryPackProfile(nominalVoltageV = 72.0, chemistry = BatteryChemistry.LFP, cellCount = 24, capacityAh = 50.0, isUserConfirmed = false),
            forDeviceId = stableUUID
        )
        assertFalse(rejectedUnconfirmed)
        assertNull(hub.batteryProfile(forDeviceId = stableUUID))

        val accepted = hub.setUserConfirmedBatteryProfile(
            CustomBatteryPackProfile(nominalVoltageV = null, chemistry = BatteryChemistry.LFP, cellCount = 24, capacityAh = 50.0, isUserConfirmed = true),
            forDeviceId = stableUUID
        )
        assertTrue(accepted)
        assertEquals(72.0, hub.persistedNominalVoltage(forDeviceId = stableUUID) ?: 0.0, 1e-6)

        hub.ingestTelemetry(
            LiveRideTelemetryInput(
                snapshot = snap,
                monotonicUptimeSec = 201.0,
                isStreaming = true,
                deviceId = stableUUID
            )
        )
        assertEquals(NominalVoltageSource.USER_CONFIGURED, hub.lastResolvedNominalVoltageSource)
    }

    // MARK: - 8. Integration: Stale BMS + Ninebot Online + Missing Vehicle Power through real TelemetrySourceArbiter

    @Test
    fun staleBMSWithNinebotOnlineAndMissingVehiclePowerStopsIntegratingThroughArbiter() {
        val hub = CustomRideSessionHub(config = CustomRideSessionConfig(bmsMaxAgeSec = 5.0))
        val scheduler = LiveTelemetryScheduler(
            config = LiveTelemetryScheduler.Config(activeHz = 10.0, backgroundHz = 1.0, bmsMaxAgeSec = 5.0),
            sessionHub = hub
        )

        val bms = BMSTelemetry(
            dischargePowerWatts = 3600.0,
            currentAmps = -50.0,
            packVoltageVolts = 72.0,
            lastUpdatedUptimeSec = 100.0,
            powerUpdatedUptimeSec = 100.0
        )
        hub.updateBMSTelemetry(bms, connected = true, atTimestampSec = 100.0, monotonicUptimeSec = 100.0)

        for (sec in 0..2) {
            val mono = 100.0 + sec.toDouble()
            val nb = VehicleBLETelemetry(
                speedKmh = 36.0,
                lastSpeedUpdatedUptimeSec = mono,
                powerWatts = null
            )
            val res = scheduler.sampleAndIngest(
                LiveTelemetryScheduler.RawSampleInput(
                    baseGpsSnapshot = TelemetrySnapshot(),
                    monotonicUptimeSec = mono,
                    wallTimestampSec = 1_700_000_000.0 + sec.toDouble(),
                    isStreaming = true,
                    ninebotConnected = true,
                    ninebotTelemetry = nb,
                    bmsEnabled = true,
                    bmsUsePowerFallback = true,
                    bmsConnected = true,
                    bmsTelemetry = bms
                )
            )
            assertEquals(TelemetryPowerSource.SMART_BMS, res.arbitrated.powerSource)
            assertEquals(3600.0, res.arbitrated.snapshot.vehiclePowerWatts ?: 0.0, 1e-6)
        }
        assertEquals(2.0, hub.latestEnergyMetrics.consumedWh, 1e-4)

        for (sec in 6..15) {
            val mono = 100.0 + sec.toDouble()
            val nb = VehicleBLETelemetry(
                speedKmh = 36.0,
                lastSpeedUpdatedUptimeSec = mono,
                powerWatts = null
            )
            val res = scheduler.sampleAndIngest(
                LiveTelemetryScheduler.RawSampleInput(
                    baseGpsSnapshot = TelemetrySnapshot(),
                    monotonicUptimeSec = mono,
                    wallTimestampSec = 1_700_000_000.0 + sec.toDouble(),
                    isStreaming = true,
                    ninebotConnected = true,
                    ninebotTelemetry = nb,
                    bmsEnabled = true,
                    bmsUsePowerFallback = true,
                    bmsConnected = true,
                    bmsTelemetry = bms
                )
            )
            assertEquals("Stale BMS power leaked at t=$mono", TelemetryPowerSource.NONE, res.arbitrated.powerSource)
            assertNull("Stale BMS power must not appear in snapshot.vehiclePowerWatts", res.arbitrated.snapshot.vehiclePowerWatts)
        }
        assertEquals(2.0, hub.latestEnergyMetrics.consumedWh, 1e-4)
    }

    // MARK: - 9. Integration: Stale BMS + Ninebot Online + Valid Vehicle Power falls back cleanly through Arbiter

    @Test
    fun staleBMSWithNinebotOnlineAndValidVehiclePowerFallsBackThroughArbiter() {
        val hub = CustomRideSessionHub(config = CustomRideSessionConfig(bmsMaxAgeSec = 5.0))
        val scheduler = LiveTelemetryScheduler(
            config = LiveTelemetryScheduler.Config(activeHz = 10.0, backgroundHz = 1.0, bmsMaxAgeSec = 5.0),
            sessionHub = hub
        )

        val bms = BMSTelemetry(
            dischargePowerWatts = 3600.0,
            lastUpdatedUptimeSec = 200.0,
            powerUpdatedUptimeSec = 200.0
        )
        hub.updateBMSTelemetry(bms, connected = true, atTimestampSec = 200.0, monotonicUptimeSec = 200.0)

        for (sec in 0..2) {
            val mono = 200.0 + sec.toDouble()
            val nb = VehicleBLETelemetry(
                speedKmh = 36.0,
                lastSpeedUpdatedUptimeSec = mono,
                powerWatts = 1080.0,
                lastPowerUpdatedUptimeSec = mono
            )
            val res = scheduler.sampleAndIngest(
                LiveTelemetryScheduler.RawSampleInput(
                    baseGpsSnapshot = TelemetrySnapshot(),
                    monotonicUptimeSec = mono,
                    wallTimestampSec = 1_700_000_000.0 + sec.toDouble(),
                    isStreaming = true,
                    ninebotConnected = true,
                    ninebotTelemetry = nb,
                    bmsEnabled = true,
                    bmsUsePowerFallback = true,
                    bmsConnected = true,
                    bmsTelemetry = bms
                )
            )
            assertEquals(TelemetryPowerSource.VEHICLE_BLE, res.arbitrated.powerSource)
        }
        assertEquals(2.0, hub.latestEnergyMetrics.consumedWh, 1e-4)

        for (sec in 6..16) {
            val mono = 200.0 + sec.toDouble()
            val nb = VehicleBLETelemetry(
                speedKmh = 36.0,
                lastSpeedUpdatedUptimeSec = mono,
                powerWatts = 1080.0,
                lastPowerUpdatedUptimeSec = mono
            )
            val res = scheduler.sampleAndIngest(
                LiveTelemetryScheduler.RawSampleInput(
                    baseGpsSnapshot = TelemetrySnapshot(),
                    monotonicUptimeSec = mono,
                    wallTimestampSec = 1_700_000_000.0 + sec.toDouble(),
                    isStreaming = true,
                    ninebotConnected = true,
                    ninebotTelemetry = nb,
                    bmsEnabled = true,
                    bmsUsePowerFallback = true,
                    bmsConnected = true,
                    bmsTelemetry = bms
                )
            )
            assertEquals(TelemetryPowerSource.VEHICLE_BLE, res.arbitrated.powerSource)
            assertEquals(1080.0, res.arbitrated.snapshot.vehiclePowerWatts ?: 0.0, 1e-6)
        }
        // 4s gap is clamped to EnergyCredibilityPolicy.MAX_INTEGRATION_DT_SEC (3.0s): 2.0 + 3.0 + 3 * (1080 / 3600) = 5.9 Wh
        assertEquals(5.9, hub.latestEnergyMetrics.consumedWh, 0.05)
    }

    // MARK: - 10. Integration: 24S Battery crossing 3.55V/Cell never flips tier or auto-persists

    @Test
    fun battery24SCrossing355VCellThresholdNeverFlipsTierOrAutoPersists() {
        val stableUUID = "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE"

        val bmsHigh = BMSTelemetry(
            cellCount = 24,
            cellVoltagesVolts = List(24) { 3.56 },
            packVoltageVolts = 24.0 * 3.56
        )
        val bmsLow = BMSTelemetry(
            cellCount = 24,
            cellVoltagesVolts = List(24) { 3.54 },
            packVoltageVolts = 24.0 * 3.54
        )

        assertEquals(
            CustomRideSessionHub.nominalVoltageFromBMSCellSpec(bmsHigh, chemistry = null),
            CustomRideSessionHub.nominalVoltageFromBMSCellSpec(bmsLow, chemistry = null)
        )
        assertNull(CustomRideSessionHub.nominalVoltageFromBMSCellSpec(bmsHigh, chemistry = null))
        assertEquals(72.0, CustomRideSessionHub.nominalVoltageFromBMSCellSpec(bmsHigh, chemistry = BatteryChemistry.LFP) ?: 0.0, 1e-6)
        assertEquals(72.0, CustomRideSessionHub.nominalVoltageFromBMSCellSpec(bmsLow, chemistry = BatteryChemistry.LFP) ?: 0.0, 1e-6)
        assertEquals(84.0, CustomRideSessionHub.nominalVoltageFromBMSCellSpec(bmsHigh, chemistry = BatteryChemistry.TERNARY_LITHIUM) ?: 0.0, 1e-6)
        assertEquals(84.0, CustomRideSessionHub.nominalVoltageFromBMSCellSpec(bmsLow, chemistry = BatteryChemistry.TERNARY_LITHIUM) ?: 0.0, 1e-6)

        val hub = CustomRideSessionHub()
        var rangeAt356: Double? = null
        var rangeAt354: Double? = null
        for (sec in 0..50) {
            val mono = 1000.0 + sec.toDouble()
            val cellV = if (sec <= 40) 3.56 else 3.54
            val bms = BMSTelemetry(
                cellCount = 24,
                cellVoltagesVolts = List(24) { cellV },
                packVoltageVolts = cellV * 24.0,
                remainingCapacityAh = 20.0,
                dischargePowerWatts = 1080.0,
                lastUpdatedUptimeSec = mono,
                powerUpdatedUptimeSec = mono
            )
            hub.updateBMSTelemetry(bms, connected = true, atTimestampSec = mono, monotonicUptimeSec = mono, deviceId = stableUUID)

            val snap = TelemetrySnapshot(
                telemetrySource = TelemetrySource.VEHICLE_BLE,
                bleConnected = true,
                speedKmh = 36.0,
                vehiclePowerWatts = 1080.0
            )
            val m = hub.ingestTelemetry(
                LiveRideTelemetryInput(snapshot = snap, monotonicUptimeSec = mono, isStreaming = true, deviceId = stableUUID)
            )
            if (sec == 40) rangeAt356 = m.dynamicRangeKm
            if (sec == 50) rangeAt354 = m.dynamicRangeKm
        }
        assertNotNull(rangeAt356)
        assertNotNull(rangeAt354)
        assertEquals(rangeAt356 ?: -1.0, rangeAt354 ?: -2.0, 0.5)
        assertNull(hub.persistedNominalVoltage(forDeviceId = stableUUID))
    }

    // MARK: - 11. Integration: Paused rendering continues independent 1 Hz telemetry collection

    @Test
    fun pausedRenderingContinuesIndependent1HzTelemetryCollection() {
        val hub = CustomRideSessionHub()
        val scheduler = LiveTelemetryScheduler(
            config = LiveTelemetryScheduler.Config(activeHz = 10.0, backgroundHz = 1.0, bmsMaxAgeSec = 5.0),
            sessionHub = hub
        )

        scheduler.isRenderPaused = true
        assertEquals(1.0, scheduler.currentIntervalSec, 1e-6)

        for (sec in 0..20) {
            val mono = 500.0 + sec.toDouble()
            assertTrue(scheduler.isSampleDue(mono))
            val nb = VehicleBLETelemetry(
                speedKmh = 36.0,
                lastSpeedUpdatedUptimeSec = mono,
                powerWatts = 1080.0,
                lastPowerUpdatedUptimeSec = mono
            )
            val res = scheduler.sampleAndIngest(
                LiveTelemetryScheduler.RawSampleInput(
                    baseGpsSnapshot = TelemetrySnapshot(),
                    monotonicUptimeSec = mono,
                    wallTimestampSec = 1_700_000_000.0 + sec.toDouble(),
                    isStreaming = false,
                    ninebotConnected = true,
                    ninebotTelemetry = nb
                )
            )
            assertTrue(res.didIngest)
        }

        assertEquals(0.20, hub.latestEnergyMetrics.sessionDistanceKm, 0.005)
        assertEquals(6.0, hub.latestEnergyMetrics.consumedWh, 0.05)
    }

    // MARK: - 12. Integration: HTTP /api/status and on-demand /frame.jpg requests never mutate ride stats

    @Test
    fun httpStatusAndOnDemandJPEGRequestsNeverMutateRideStats() {
        val hub = CustomRideSessionHub()
        val scheduler = LiveTelemetryScheduler(sessionHub = hub)
        val overlayHub = CustomOverlayHub()
        val canvas = NullMockDashCanvas(DashScreenProfile.FIVE_INCH)

        for (sec in 0..40) {
            val mono = 800.0 + sec.toDouble()
            val wall = 1_700_000_000.0 + sec.toDouble()
            val baseGps = TelemetrySnapshot(hasGPSFix = true)
            val nb = VehicleBLETelemetry(
                speedKmh = 36.0,
                lastSpeedUpdatedUptimeSec = mono,
                powerWatts = 1080.0,
                lastPowerUpdatedUptimeSec = mono
            )
            scheduler.sampleAndIngest(
                LiveTelemetryScheduler.RawSampleInput(
                    baseGpsSnapshot = baseGps,
                    monotonicUptimeSec = mono,
                    wallTimestampSec = wall,
                    isStreaming = true,
                    ninebotConnected = true,
                    ninebotTelemetry = nb,
                    coordinateSample = LiveTrackCoordinateSample(
                        latitude = 31.2304 + sec.toDouble() * 0.0001,
                        longitude = 121.4737,
                        altitudeMeters = 10.0,
                        fixUptimeSec = mono,
                        sampleTimestampSec = wall,
                        isValidFix = true
                    )
                )
            )
        }

        val metricsBefore = hub.latestEnergyMetrics
        val trackCountBefore = hub.currentSessionTrackPointCount
        val samplesBefore = scheduler.totalIngestedSamples

        for (i in 0 until 50) {
            val roSnap = scheduler.buildReadOnlySnapshot(TelemetrySnapshot())
            roSnap.speedKmh
            overlayHub.drawPostFrame(
                canvas = canvas,
                snapshot = roSnap,
                isLightTheme = false,
                sessionHub = hub,
                isPreview = false,
                monotonicUptimeSec = 850.0 + i.toDouble() * 0.2
            )
        }

        assertEquals(metricsBefore, hub.latestEnergyMetrics)
        assertEquals(trackCountBefore, hub.currentSessionTrackPointCount)
        assertEquals(samplesBefore, scheduler.totalIngestedSamples)
    }

    // MARK: - 13. Integration: Stale GPS coordinates after GPS fix loss are NEVER repeatedly recorded in track

    @Test
    fun staleCoordinatesAfterGPSLossAreNeverRepeatedInTrack() {
        val hub = CustomRideSessionHub(config = CustomRideSessionConfig(maxGPSAgeForDistanceSec = 3.0))

        for (sec in 0 until 10) {
            val mono = 100.0 + sec.toDouble()
            val wall = 1_700_000_000.0 + sec.toDouble()
            val snap = TelemetrySnapshot(
                telemetrySource = TelemetrySource.VEHICLE_BLE,
                bleConnected = true,
                hasGPSFix = true,
                speedKmh = 36.0
            )
            hub.ingestTelemetry(
                LiveRideTelemetryInput(
                    snapshot = snap,
                    monotonicUptimeSec = mono,
                    wallTimestampSec = wall,
                    isStreaming = true,
                    coordinateSample = LiveTrackCoordinateSample(
                        latitude = 39.9000 + sec.toDouble() * 0.0001,
                        longitude = 116.4000,
                        altitudeMeters = 40.0,
                        fixUptimeSec = mono,
                        sampleTimestampSec = wall,
                        isValidFix = true
                    )
                )
            )
        }
        val countAfterValidPhase = hub.currentSessionTrackPointCount
        assertEquals(10, countAfterValidPhase)

        val staleCoord = LiveTrackCoordinateSample(
            latitude = 39.9009,
            longitude = 116.4000,
            altitudeMeters = 40.0,
            fixUptimeSec = 109.0,
            sampleTimestampSec = 1_700_000_009.0,
            isValidFix = true
        )
        for (sec in 10..25) {
            val mono = 100.0 + sec.toDouble()
            val wall = 1_700_000_000.0 + sec.toDouble()
            val snap = TelemetrySnapshot(
                telemetrySource = TelemetrySource.VEHICLE_BLE,
                bleConnected = true,
                hasGPSFix = (sec >= 15),
                speedKmh = 36.0
            )
            hub.ingestTelemetry(
                LiveRideTelemetryInput(
                    snapshot = snap,
                    monotonicUptimeSec = mono,
                    wallTimestampSec = wall,
                    isStreaming = true,
                    coordinateSample = staleCoord
                )
            )
        }
        // During GPS loss with live BLE telemetry, stale GPS coordinates MUST NEVER be replayed;
        // instead, only 1 Hz `(0, 0)` coordinate-less telemetry points may be appended.
        val draftAfterLoss = hub.captureActiveDraftSnapshot()
        val validCoordCountAfterLoss = draftAfterLoss?.unflushedTrackPoints?.count { it.point.hasValidCoordinate } ?: -1
        val zeroCoordCountAfterLoss = draftAfterLoss?.unflushedTrackPoints?.count { !it.point.hasValidCoordinate } ?: -1
        assertEquals(countAfterValidPhase, validCoordCountAfterLoss)
        assertEquals(16, zeroCoordCountAfterLoss)

        val recoveredSnap = TelemetrySnapshot(
            telemetrySource = TelemetrySource.VEHICLE_BLE,
            bleConnected = true,
            hasGPSFix = true,
            speedKmh = 36.0
        )
        hub.ingestTelemetry(
            LiveRideTelemetryInput(
                snapshot = recoveredSnap,
                monotonicUptimeSec = 126.0,
                wallTimestampSec = 1_700_000_026.0,
                isStreaming = true,
                coordinateSample = LiveTrackCoordinateSample(
                    latitude = 39.9025,
                    longitude = 116.4000,
                    altitudeMeters = 40.0,
                    fixUptimeSec = 126.0,
                    sampleTimestampSec = 1_700_000_026.0,
                    isValidFix = true
                )
            )
        )
        val draftAfterRecovery = hub.captureActiveDraftSnapshot()
        val validCoordCountAfterRecovery = draftAfterRecovery?.unflushedTrackPoints?.count { it.point.hasValidCoordinate } ?: -1
        assertEquals(countAfterValidPhase + 1, validCoordCountAfterRecovery)
    }

    // MARK: - 14. Integration (Real Yanyang Protocol): Partial register freeze must NOT keep expired power fresh

    @Test
    fun yanyangRealProtocolPartialFreezeStopsStalePowerIntegration() {
        val driver = YanyangBMSDriver()
        val hub = CustomRideSessionHub(config = CustomRideSessionConfig(bmsMaxAgeSec = 5.0))
        val scheduler = LiveTelemetryScheduler(
            config = LiveTelemetryScheduler.Config(activeHz = 10.0, backgroundHz = 1.0, bmsMaxAgeSec = 5.0),
            sessionHub = hub
        )

        var bmsTel = BMSTelemetry()
        val packFrame = makeYanyangPackFrame(cellCount = 20, voltageMv = 72_000, rawCurrentCentiA = 5000)
        val (telAfterPack, rPack) = driver.ingestNotification(packFrame, bmsTel, nowWallMs = 1_700_000_100_000L, uptimeSec = 100.0)
        bmsTel = telAfterPack
        assertEquals(1, rPack.validFrames)
        assertEquals(3600.0, bmsTel.dischargePowerWatts ?: 0.0, 1.0)
        assertEquals(100.0, bmsTel.powerUpdatedUptimeSec ?: -1.0, 1e-6)
        assertEquals(100.0, bmsTel.lastUpdatedUptimeSec ?: -1.0, 1e-6)

        for (sec in 0..5) {
            val mono = 100.0 + sec.toDouble()
            hub.updateBMSTelemetry(bmsTel, connected = true, atTimestampSec = 1_700_000_000.0 + mono, monotonicUptimeSec = bmsTel.lastUpdatedUptimeSec)
            val nb = VehicleBLETelemetry(
                speedKmh = 36.0,
                lastSpeedUpdatedUptimeSec = mono,
                powerWatts = null
            )
            scheduler.sampleAndIngest(
                LiveTelemetryScheduler.RawSampleInput(
                    baseGpsSnapshot = TelemetrySnapshot(),
                    monotonicUptimeSec = mono,
                    wallTimestampSec = 1_700_000_000.0 + mono,
                    isStreaming = true,
                    ninebotConnected = true,
                    ninebotTelemetry = nb,
                    bmsEnabled = true,
                    bmsUsePowerFallback = true,
                    bmsConnected = true,
                    bmsTelemetry = bmsTel
                )
            )
        }
        // Even with bmsMaxAgeSec = 5.0, EnergyCredibilityPolicy.MAX_POWER_SAMPLE_AGE_SEC (2.5s) caps BMS power freshness -> 2.0 Wh
        assertEquals(2.0, hub.latestEnergyMetrics.consumedWh, 0.05)

        val socFrame = makeYanyangSocTempCapFrame(soc = 80, designDeciAh = 400, actualDeciAh = 320)
        val (telAfterSoc, rSoc) = driver.ingestNotification(socFrame, bmsTel, nowWallMs = 1_700_000_106_000L, uptimeSec = 106.0)
        bmsTel = telAfterSoc
        assertEquals(1, rSoc.validFrames)
        assertEquals(106.0, bmsTel.lastUpdatedUptimeSec ?: -1.0, 1e-6)
        assertEquals(100.0, bmsTel.powerUpdatedUptimeSec ?: -1.0, 1e-6)

        var lastArbSource = TelemetryPowerSource.SMART_BMS
        for (sec in 6..7) {
            val mono = 100.0 + sec.toDouble()
            hub.updateBMSTelemetry(bmsTel, connected = true, atTimestampSec = 1_700_000_000.0 + mono, monotonicUptimeSec = bmsTel.lastUpdatedUptimeSec)
            val nb = VehicleBLETelemetry(
                speedKmh = 36.0,
                lastSpeedUpdatedUptimeSec = mono,
                powerWatts = null
            )
            val res = scheduler.sampleAndIngest(
                LiveTelemetryScheduler.RawSampleInput(
                    baseGpsSnapshot = TelemetrySnapshot(),
                    monotonicUptimeSec = mono,
                    wallTimestampSec = 1_700_000_000.0 + mono,
                    isStreaming = true,
                    ninebotConnected = true,
                    ninebotTelemetry = nb,
                    bmsEnabled = true,
                    bmsUsePowerFallback = true,
                    bmsConnected = true,
                    bmsTelemetry = bmsTel
                )
            )
            lastArbSource = res.arbitrated.powerSource
        }

        assertEquals(TelemetryPowerSource.NONE, lastArbSource)
        assertEquals(
            "Frozen pack register must stop integrating at 2.0 Wh (2.5s power freshness cap) even when SOC/temp frames keep refreshing",
            2.0,
            hub.latestEnergyMetrics.consumedWh,
            0.05
        )
    }

    // MARK: - 15. Integration (Real Yanyang Protocol): Constant power with continuous pack frames MUST keep integrating

    @Test
    fun yanyangConstantPowerContinuousPackRefreshKeepsIntegrating() {
        val driver = YanyangBMSDriver()
        val hub = CustomRideSessionHub(config = CustomRideSessionConfig(bmsMaxAgeSec = 5.0))
        val scheduler = LiveTelemetryScheduler(
            config = LiveTelemetryScheduler.Config(activeHz = 10.0, backgroundHz = 1.0, bmsMaxAgeSec = 5.0),
            sessionHub = hub
        )

        var bmsTel = BMSTelemetry()
        val identicalPackFrame = makeYanyangPackFrame(cellCount = 20, voltageMv = 72_000, rawCurrentCentiA = 5000)

        for (sec in 0..10) {
            val mono = 100.0 + sec.toDouble()
            val (nextTel, rPack) = driver.ingestNotification(
                identicalPackFrame,
                bmsTel,
                nowWallMs = ((1_700_000_000.0 + mono) * 1000.0).toLong(),
                uptimeSec = mono
            )
            bmsTel = nextTel
            assertEquals(1, rPack.validFrames)
            assertEquals(mono, bmsTel.powerUpdatedUptimeSec ?: -1.0, 1e-6)

            hub.updateBMSTelemetry(bmsTel, connected = true, atTimestampSec = 1_700_000_000.0 + mono, monotonicUptimeSec = mono)
            val nb = VehicleBLETelemetry(
                speedKmh = 36.0,
                lastSpeedUpdatedUptimeSec = mono,
                powerWatts = null
            )
            val res = scheduler.sampleAndIngest(
                LiveTelemetryScheduler.RawSampleInput(
                    baseGpsSnapshot = TelemetrySnapshot(),
                    monotonicUptimeSec = mono,
                    wallTimestampSec = 1_700_000_000.0 + mono,
                    isStreaming = true,
                    ninebotConnected = true,
                    ninebotTelemetry = nb,
                    bmsEnabled = true,
                    bmsUsePowerFallback = true,
                    bmsConnected = true,
                    bmsTelemetry = bmsTel
                )
            )
            assertEquals(TelemetryPowerSource.SMART_BMS, res.arbitrated.powerSource)
        }

        assertEquals(10.0, hub.latestEnergyMetrics.consumedWh, 0.05)
    }

    // MARK: - 16. Integration: Inactive session (walking / pushing) NEVER integrates or archives; re-anchors on start

    @Test
    fun inactiveSessionNeverIntegratesOrArchivesAndReanchorsOnStart() {
        val hub = CustomRideSessionHub(config = CustomRideSessionConfig(minimumArchiveDistanceKm = 0.10))
        val scheduler = LiveTelemetryScheduler(sessionHub = hub)

        for (sec in 0..200) {
            val mono = 100.0 + sec.toDouble()
            val wall = 1_700_000_000.0 + mono
            val gps = TelemetrySnapshot(
                telemetrySource = TelemetrySource.GPS_IMU,
                hasGPSFix = true,
                speedKmh = 2.0,
                vehiclePowerWatts = 300.0
            )
            scheduler.sampleAndIngest(
                LiveTelemetryScheduler.RawSampleInput(
                    baseGpsSnapshot = gps,
                    monotonicUptimeSec = mono,
                    wallTimestampSec = wall,
                    isStreaming = false,
                    ninebotConnected = false,
                    gpsSpeedValid = true,
                    gpsAgeSeconds = 0.2
                )
            )
        }

        assertFalse("2 km/h without BLE or streaming must not activate session", hub.isSessionActive)
        assertEquals(0.0, hub.latestEnergyMetrics.sessionDistanceKm, 1e-9)
        assertEquals(0.0, hub.latestEnergyMetrics.consumedWh, 1e-9)
        assertEquals(0.0, hub.currentSessionMaxSpeedKmh, 1e-9)
        assertNull(hub.finalizeAndArchiveRecordedTrip(atTimestampSec = 1_700_000_300.0, reason = "manual"))

        // Phase 1b: Indoor GPS drift at 36 km/h WITHOUT dashboard/streaming/vehicle BLE/Yanyang BMS must NEVER activate session
        for (sec in 0..10) {
            val mono = 301.0 + sec.toDouble()
            val wall = 1_700_000_000.0 + mono
            val gps = TelemetrySnapshot(
                telemetrySource = TelemetrySource.GPS_IMU,
                hasGPSFix = true,
                speedKmh = 36.0
            )
            scheduler.sampleAndIngest(
                LiveTelemetryScheduler.RawSampleInput(
                    baseGpsSnapshot = gps,
                    monotonicUptimeSec = mono,
                    wallTimestampSec = wall,
                    isStreaming = false,
                    ninebotConnected = false,
                    bmsConnected = false,
                    gpsSpeedValid = true,
                    gpsAgeSeconds = 0.2
                )
            )
        }
        assertFalse("GPS drift without dashboard/vehicle BLE/BMS link must never activate session", hub.isSessionActive)
        assertEquals(0.0, hub.latestEnergyMetrics.sessionDistanceKm, 1e-9)

        // Phase 2: Connected to Yanyang BMS and riding at 36 km/h (> 3 km/h) for 20 seconds -> activates & re-anchors
        for (sec in 0..20) {
            val mono = 320.0 + sec.toDouble()
            val wall = 1_700_000_000.0 + mono
            val gps = TelemetrySnapshot(
                telemetrySource = TelemetrySource.GPS_IMU,
                hasGPSFix = true,
                speedKmh = 36.0
            )
            scheduler.sampleAndIngest(
                LiveTelemetryScheduler.RawSampleInput(
                    baseGpsSnapshot = gps,
                    monotonicUptimeSec = mono,
                    wallTimestampSec = wall,
                    isStreaming = false,
                    ninebotConnected = false,
                    bmsConnected = true,
                    gpsSpeedValid = true,
                    gpsAgeSeconds = 0.2
                )
            )
        }

        assertTrue(hub.isSessionActive)
        assertEquals(0.20, hub.latestEnergyMetrics.sessionDistanceKm, 0.005)
        val archived = hub.finalizeAndArchiveRecordedTrip(atTimestampSec = 1_700_000_340.0, reason = "manual")
        assertNotNull(archived)
        assertEquals(0.20, archived?.summary?.distanceKm ?: 0.0, 0.005)
        assertEquals(20.0, archived?.summary?.durationSec ?: 0.0, 0.1)
        assertEquals(36.0, archived?.summary?.avgSpeedKmh ?: 0.0, 0.5)
        assertEquals(36.0, archived?.summary?.maxSpeedKmh ?: 0.0, 0.1)
    }

    // MARK: - 17. Integration: Stale GPS speed NEVER pollutes max speed or track speed

    @Test
    fun staleGPSSpeedNeverPollutesMaxSpeedOrTrackSpeed() {
        val hub = CustomRideSessionHub(
            config = CustomRideSessionConfig(minimumArchiveDistanceKm = 0.10, maxGPSAgeForDistanceSec = 3.0)
        )

        for (sec in 0..14) {
            val mono = 100.0 + sec.toDouble()
            val wall = 1_700_000_000.0 + mono
            val snap = TelemetrySnapshot(
                telemetrySource = TelemetrySource.GPS_IMU,
                hasGPSFix = true,
                speedKmh = 36.0
            )
            hub.ingestTelemetry(
                LiveRideTelemetryInput(
                    snapshot = snap,
                    monotonicUptimeSec = mono,
                    wallTimestampSec = wall,
                    isStreaming = true,
                    gpsSpeedValid = true,
                    gpsAgeSeconds = 0.2,
                    coordinateSample = LiveTrackCoordinateSample(
                        latitude = 31.2300 + sec.toDouble() * 0.0001,
                        longitude = 121.4700,
                        altitudeMeters = 10.0,
                        fixUptimeSec = mono,
                        sampleTimestampSec = wall,
                        isValidFix = true
                    )
                )
            )
        }

        val staleSnap = TelemetrySnapshot(
            telemetrySource = TelemetrySource.GPS_IMU,
            hasGPSFix = true,
            speedKmh = 90.0
        )
        hub.ingestTelemetry(
            LiveRideTelemetryInput(
                snapshot = staleSnap,
                monotonicUptimeSec = 115.0,
                wallTimestampSec = 1_700_000_115.0,
                isStreaming = true,
                gpsSpeedValid = true,
                gpsAgeSeconds = 7.0,
                coordinateSample = LiveTrackCoordinateSample(
                    latitude = 31.2320,
                    longitude = 121.4700,
                    altitudeMeters = 10.0,
                    fixUptimeSec = 108.0,
                    sampleTimestampSec = 1_700_000_108.0,
                    isValidFix = true
                )
            )
        )

        assertEquals(0.14, hub.latestEnergyMetrics.sessionDistanceKm, 0.005)
        assertEquals(36.0, hub.currentSessionMaxSpeedKmh, 0.1)
        val archived = hub.finalizeAndArchiveRecordedTrip(atTimestampSec = 1_700_000_115.0, reason = "manual")
        assertNotNull(archived)
        assertEquals(0.14, archived?.summary?.distanceKm ?: 0.0, 0.005)
        assertEquals(36.0, archived?.summary?.maxSpeedKmh ?: 0.0, 0.1)
        assertFalse(archived?.trackPoints?.any { it.speedKmh > 40.0 } ?: true)
    }

    // MARK: - 18. Per-device UUID battery profile isolation

    @Test
    fun perDeviceBatteryUUIDIsolationAndNoImplicitDefaultOverwrite() {
        val uuidA = "11111111-2222-3333-4444-555555555555"
        val uuidB = "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE"
        val uuidC = "99999999-8888-7777-6666-555555555555"

        val hub = CustomRideSessionHub()

        val profileA = CustomBatteryPackProfile(
            nominalVoltageV = 84.0,
            chemistry = BatteryChemistry.TERNARY_LITHIUM,
            cellCount = 24,
            capacityAh = 45.0,
            isUserConfirmed = true
        )
        assertTrue(hub.setUserConfirmedBatteryProfile(profileA, forDeviceId = uuidA))
        assertNull(hub.config.defaultBatteryProfile)
        assertNull(hub.batteryProfile(forDeviceId = uuidB))

        for (sec in 0..50) {
            val mono = 100.0 + sec.toDouble()
            val bmsA = BMSTelemetry(
                cellCount = 24,
                remainingCapacityAh = 20.0,
                dischargePowerWatts = 1080.0,
                lastUpdatedUptimeSec = mono,
                powerUpdatedUptimeSec = mono
            )
            hub.updateBMSTelemetry(bmsA, connected = true, atTimestampSec = mono, monotonicUptimeSec = mono, deviceId = uuidA)

            val snap = TelemetrySnapshot(
                telemetrySource = TelemetrySource.VEHICLE_BLE,
                bleConnected = true,
                speedKmh = 36.0,
                vehiclePowerWatts = 1080.0
            )
            hub.ingestTelemetry(LiveRideTelemetryInput(snapshot = snap, monotonicUptimeSec = mono, isStreaming = true, deviceId = uuidA))
        }
        assertEquals(NominalVoltageSource.USER_CONFIGURED, hub.lastResolvedNominalVoltageSource)
        assertEquals(56.0, hub.latestEnergyMetrics.dynamicRangeKm ?: 0.0, 1.0)

        hub.config = hub.config.copy(
            defaultBatteryProfile = CustomBatteryPackProfile(
                nominalVoltageV = 48.0,
                chemistry = BatteryChemistry.LFP,
                cellCount = 16,
                capacityAh = 30.0,
                isUserConfirmed = true
            )
        )

        hub.resetSession()
        for (sec in 0..50) {
            val mono = 300.0 + sec.toDouble()
            val bmsB = BMSTelemetry(
                cellCount = 17,
                remainingCapacityAh = 20.0,
                dischargePowerWatts = 1080.0,
                lastUpdatedUptimeSec = mono,
                powerUpdatedUptimeSec = mono
            )
            hub.updateBMSTelemetry(bmsB, connected = true, atTimestampSec = mono, monotonicUptimeSec = mono, deviceId = uuidB)

            val snap = TelemetrySnapshot(
                telemetrySource = TelemetrySource.VEHICLE_BLE,
                bleConnected = true,
                speedKmh = 36.0,
                vehiclePowerWatts = 1080.0
            )
            hub.ingestTelemetry(LiveRideTelemetryInput(snapshot = snap, monotonicUptimeSec = mono, isStreaming = true, deviceId = uuidB))
        }
        assertEquals(NominalVoltageSource.BMS_CELL_SPEC, hub.lastResolvedNominalVoltageSource)
        assertEquals(40.0, hub.latestEnergyMetrics.dynamicRangeKm ?: 0.0, 1.0)
        assertNull(hub.batteryProfile(forDeviceId = uuidC))
    }

    // MARK: - 19. Rev 4: Ride peak power & regen never pollute across sessions while BLE stays connected

    @Test
    fun peakPowerAndRegenDoNotPolluteAcrossSessionsWhileBLEConnected() {
        val hub = CustomRideSessionHub(
            config = CustomRideSessionConfig(
                autoStopOnPowerOffEnabled = true,
                powerOffDebounceSec = 5.0,
                minimumArchiveDistanceKm = 0.10
            )
        )
        val scheduler = LiveTelemetryScheduler(
            config = LiveTelemetryScheduler.Config(activeHz = 10.0, backgroundHz = 1.0, bmsMaxAgeSec = 5.0),
            sessionHub = hub
        )

        // Trip 1
        for (sec in 0..15) {
            val mono = 100.0 + sec.toDouble()
            val wall = 1_700_000_000.0 + mono
            val bms = BMSTelemetry(
                packVoltageVolts = 72.0,
                cellCount = 20,
                dischargePowerWatts = if (sec == 10) -1800.0 else 3600.0,
                currentAmps = if (sec == 10) 25.0 else -50.0,
                peakPowerWatts = 3600.0,
                peakRegenWatts = 1800.0,
                lastUpdatedUptimeSec = mono,
                powerUpdatedUptimeSec = mono
            )
            hub.updateBMSTelemetry(bms, connected = true, atTimestampSec = wall, monotonicUptimeSec = mono)

            val nb = VehicleBLETelemetry(
                speedKmh = 36.0,
                lastSpeedUpdatedUptimeSec = mono,
                powerWatts = bms.dischargePowerWatts,
                lastPowerUpdatedUptimeSec = mono
            )
            val baseGps = TelemetrySnapshot(peakPowerWatts = 3600.0, peakRegenWatts = 1800.0)
            scheduler.sampleAndIngest(
                LiveTelemetryScheduler.RawSampleInput(
                    baseGpsSnapshot = baseGps,
                    monotonicUptimeSec = mono,
                    wallTimestampSec = wall,
                    isStreaming = true,
                    ninebotConnected = true,
                    ninebotTelemetry = nb,
                    bmsEnabled = true,
                    bmsUsePowerFallback = true,
                    bmsConnected = true,
                    bmsTelemetry = bms
                )
            )
            hub.evaluatePowerOffAutoStop(
                isStreaming = true,
                bleConnected = true,
                vehicleMainPowerOn = true,
                isSimulated = false,
                atTimestampSec = wall
            )
        }

        val trip1 = hub.finalizeAndArchiveRecordedTrip(atTimestampSec = 1_700_000_115.0, reason = "manual")
        assertNotNull(trip1)
        assertEquals(3600.0, trip1?.summary?.peakPowerWatts ?: 0.0, 0.1)
        assertEquals(1800.0, trip1?.summary?.peakRegenWatts ?: 0.0, 0.1)

        // Trip 2
        for (sec in 0..15) {
            val mono = 200.0 + sec.toDouble()
            val wall = 1_700_000_000.0 + mono
            val bms = BMSTelemetry(
                packVoltageVolts = 72.0,
                cellCount = 20,
                dischargePowerWatts = if (sec == 10) -300.0 else 720.0,
                currentAmps = if (sec == 10) 4.17 else -10.0,
                peakPowerWatts = 3600.0,
                peakRegenWatts = 1800.0,
                lastUpdatedUptimeSec = mono,
                powerUpdatedUptimeSec = mono
            )
            hub.updateBMSTelemetry(bms, connected = true, atTimestampSec = wall, monotonicUptimeSec = mono)

            val nb = VehicleBLETelemetry(
                speedKmh = 36.0,
                lastSpeedUpdatedUptimeSec = mono,
                powerWatts = bms.dischargePowerWatts,
                lastPowerUpdatedUptimeSec = mono
            )
            val baseGps = TelemetrySnapshot(peakPowerWatts = 3600.0, peakRegenWatts = 1800.0)
            scheduler.sampleAndIngest(
                LiveTelemetryScheduler.RawSampleInput(
                    baseGpsSnapshot = baseGps,
                    monotonicUptimeSec = mono,
                    wallTimestampSec = wall,
                    isStreaming = true,
                    ninebotConnected = true,
                    ninebotTelemetry = nb,
                    bmsEnabled = true,
                    bmsUsePowerFallback = true,
                    bmsConnected = true,
                    bmsTelemetry = bms
                )
            )
            hub.evaluatePowerOffAutoStop(
                isStreaming = true,
                bleConnected = true,
                vehicleMainPowerOn = true,
                isSimulated = false,
                atTimestampSec = wall
            )
        }

        val offStart = 1_700_000_216.0
        assertNull(
            hub.evaluatePowerOffAutoStop(
                isStreaming = true,
                bleConnected = true,
                vehicleMainPowerOn = false,
                isSimulated = false,
                atTimestampSec = offStart
            )
        )
        val autoAction = hub.evaluatePowerOffAutoStop(
            isStreaming = true,
            bleConnected = true,
            vehicleMainPowerOn = false,
            isSimulated = false,
            atTimestampSec = offStart + 5.1
        )
        assertNotNull(autoAction?.archivedTrip)
        assertEquals(720.0, autoAction?.archivedTrip?.peakPowerWatts ?: 0.0, 0.1)
        assertEquals(300.0, autoAction?.archivedTrip?.peakRegenWatts ?: 0.0, 0.1)

        // Trip 3
        for (sec in 0..15) {
            val mono = 300.0 + sec.toDouble()
            val wall = 1_700_000_000.0 + mono
            val bms = BMSTelemetry(
                packVoltageVolts = 72.0,
                cellCount = 20,
                dischargePowerWatts = 720.0,
                currentAmps = -10.0,
                peakPowerWatts = 3600.0,
                peakRegenWatts = 1800.0,
                lastUpdatedUptimeSec = mono,
                powerUpdatedUptimeSec = mono
            )
            hub.updateBMSTelemetry(bms, connected = true, atTimestampSec = wall, monotonicUptimeSec = mono)

            val nb = VehicleBLETelemetry(
                speedKmh = 36.0,
                lastSpeedUpdatedUptimeSec = mono,
                powerWatts = 720.0,
                lastPowerUpdatedUptimeSec = mono
            )
            val baseGps = TelemetrySnapshot(peakPowerWatts = 3600.0, peakRegenWatts = 1800.0)
            scheduler.sampleAndIngest(
                LiveTelemetryScheduler.RawSampleInput(
                    baseGpsSnapshot = baseGps,
                    monotonicUptimeSec = mono,
                    wallTimestampSec = wall,
                    isStreaming = true,
                    ninebotConnected = true,
                    ninebotTelemetry = nb,
                    bmsEnabled = true,
                    bmsUsePowerFallback = true,
                    bmsConnected = true,
                    bmsTelemetry = bms
                )
            )
        }
        val trip3 = hub.finalizeAndArchiveRecordedTrip(atTimestampSec = 1_700_000_315.0, reason = "manual")
        assertNotNull(trip3)
        assertEquals(720.0, trip3?.summary?.peakPowerWatts ?: 0.0, 0.1)
        assertEquals(0.0, trip3?.summary?.peakRegenWatts ?: -1.0, 0.1)
    }

    // MARK: - 20. Rev 4: Global default & fallbackNominalPackWh never pollute unconfigured UUID devices

    @Test
    fun globalDefaultAndFallbackCapacityNeverPolluteNewDeviceUUID() {
        val newUUID = "12345678-1234-1234-1234-1234567890AB"
        val globalProfile = CustomBatteryPackProfile(
            nominalVoltageV = 84.0,
            chemistry = BatteryChemistry.TERNARY_LITHIUM,
            cellCount = 24,
            capacityAh = 80.0,
            isUserConfirmed = true
        )
        val hub = CustomRideSessionHub(
            config = CustomRideSessionConfig(
                fallbackNominalPackWh = 2160.0,
                defaultBatteryProfile = globalProfile
            )
        )

        var metrics = CustomEnergyMetrics()
        for (sec in 0..40) {
            val mono = 100.0 + sec.toDouble()
            val snap = TelemetrySnapshot(
                telemetrySource = TelemetrySource.VEHICLE_BLE,
                bleConnected = true,
                speedKmh = 36.0,
                vehiclePowerWatts = 1080.0,
                batteryNominalVoltage = 72,
                vehicleBatteryPercent = 50
            )
            metrics = hub.ingestTelemetry(
                LiveRideTelemetryInput(
                    snapshot = snap,
                    monotonicUptimeSec = mono,
                    isStreaming = true,
                    deviceId = newUUID
                )
            )
        }
        assertEquals(30.0, metrics.whPerKm ?: 0.0, 0.2)
        assertNull(metrics.dynamicRangeKm)
        assertEquals("30 Wh/km · 剩 -- km", metrics.compactOverlayLabel)

        val bms = BMSTelemetry(
            remainingCapacityAh = 20.0,
            socPercent = 50,
            dischargePowerWatts = 1080.0,
            lastUpdatedUptimeSec = 141.0,
            powerUpdatedUptimeSec = 141.0
        )
        hub.updateBMSTelemetry(bms, connected = true, atTimestampSec = 141.0, monotonicUptimeSec = 141.0, deviceId = newUUID)

        val snapWithBms = TelemetrySnapshot(
            telemetrySource = TelemetrySource.VEHICLE_BLE,
            bleConnected = true,
            speedKmh = 36.0,
            vehiclePowerWatts = 1080.0,
            batteryNominalVoltage = 72,
            vehicleBatteryPercent = 50
        )
        val withBmsMetrics = hub.ingestTelemetry(
            LiveRideTelemetryInput(
                snapshot = snapWithBms,
                monotonicUptimeSec = 141.0,
                isStreaming = true,
                deviceId = newUUID
            )
        )
        assertEquals(48.0, withBmsMetrics.dynamicRangeKm ?: 0.0, 0.5)

        hub.updateBMSTelemetry(BMSTelemetry(), connected = false, atTimestampSec = 142.0, monotonicUptimeSec = 142.0)
        assertTrue(
            hub.setUserConfirmedBatteryProfile(
                CustomBatteryPackProfile(
                    nominalVoltageV = 72.0,
                    chemistry = BatteryChemistry.TERNARY_LITHIUM,
                    cellCount = 20,
                    capacityAh = 40.0,
                    isUserConfirmed = true
                ),
                forDeviceId = newUUID
            )
        )
        val withProfileMetrics = hub.ingestTelemetry(
            LiveRideTelemetryInput(
                snapshot = snapWithBms,
                monotonicUptimeSec = 142.0,
                isStreaming = true,
                deviceId = newUUID
            )
        )
        assertEquals(48.0, withProfileMetrics.dynamicRangeKm ?: 0.0, 0.5)
    }

    // MARK: - 21. Rev 4: Unified battery profile target resolution across 5 scenarios

    @Test
    fun unifiedBatteryProfileTargetResolutionAndIsolation() {
        val uuidA = "11111111-2222-3333-4444-555555555555"
        val uuidB = "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE"
        val uuidC = "99999999-8888-7777-6666-555555555555"

        val t1 = CustomRideSessionHub.resolveBatteryProfileTarget(
            onlineBMSDeviceId = uuidA.lowercase(),
            onlineVehicleBLEDeviceId = uuidB,
            preferredBMSDeviceId = uuidC
        )
        assertEquals(CustomBatteryProfileTarget.OnlineBMS(uuidA), t1)
        assertEquals(uuidA, t1.deviceIdOrNull)
        assertTrue(t1.isOnline)

        val t2 = CustomRideSessionHub.resolveBatteryProfileTarget(
            onlineBMSDeviceId = null,
            onlineVehicleBLEDeviceId = uuidB.lowercase(),
            preferredBMSDeviceId = uuidC
        )
        assertEquals(CustomBatteryProfileTarget.OnlineVehicleBLE(uuidB), t2)
        assertEquals(uuidB, t2.deviceIdOrNull)
        assertTrue(t2.isOnline)

        val t3 = CustomRideSessionHub.resolveBatteryProfileTarget(
            onlineBMSDeviceId = null,
            onlineVehicleBLEDeviceId = null,
            preferredBMSDeviceId = uuidC.lowercase()
        )
        assertEquals(CustomBatteryProfileTarget.OfflinePreferredBMS(uuidC), t3)
        assertEquals(uuidC, t3.deviceIdOrNull)
        assertFalse(t3.isOnline)

        val hub = CustomRideSessionHub()
        val profA = CustomBatteryPackProfile(nominalVoltageV = 84.0, chemistry = BatteryChemistry.TERNARY_LITHIUM, cellCount = 24, capacityAh = 80.0, isUserConfirmed = true)
        val targetA = CustomRideSessionHub.resolveBatteryProfileTarget(
            onlineBMSDeviceId = uuidA,
            onlineVehicleBLEDeviceId = null,
            preferredBMSDeviceId = null
        )
        assertEquals(uuidA, targetA.deviceIdOrNull)
        assertTrue(hub.setUserConfirmedBatteryProfile(profA, forDeviceId = targetA.deviceIdOrNull!!))

        val targetB = CustomRideSessionHub.resolveBatteryProfileTarget(
            onlineBMSDeviceId = uuidB,
            onlineVehicleBLEDeviceId = null,
            preferredBMSDeviceId = uuidA
        )
        assertEquals(CustomBatteryProfileTarget.OnlineBMS(uuidB), targetB)
        assertNull(hub.batteryProfile(forDeviceId = targetB.deviceIdOrNull!!))

        val profB = CustomBatteryPackProfile(nominalVoltageV = 60.0, chemistry = BatteryChemistry.LFP, cellCount = 19, capacityAh = 30.0, isUserConfirmed = true)
        assertTrue(hub.setUserConfirmedBatteryProfile(profB, forDeviceId = targetB.deviceIdOrNull!!))
        assertEquals(profA, hub.batteryProfile(forDeviceId = uuidA))
        assertEquals(profB, hub.batteryProfile(forDeviceId = uuidB))

        val t5 = CustomRideSessionHub.resolveBatteryProfileTarget(
            onlineBMSDeviceId = null,
            onlineVehicleBLEDeviceId = null,
            preferredBMSDeviceId = "YYBMS-24S"
        )
        assertEquals(CustomBatteryProfileTarget.GlobalDefault, t5)
        assertNull(t5.deviceIdOrNull)
        assertFalse(t5.isOnline)
    }

    // MARK: - 22. Rev 4.1: Previous session BMS power cache must not pollute new session while BMS refresh is delayed

    @Test
    fun previousSessionBMSPowerCacheDoesNotPolluteNewSessionWhileBMSDelayed() {
        val hub = CustomRideSessionHub(
            config = CustomRideSessionConfig(
                autoStopOnPowerOffEnabled = true,
                powerOffDebounceSec = 5.0,
                minimumArchiveDistanceKm = 0.05,
                bmsMaxAgeSec = 5.0,
                vehiclePowerMaxAgeSec = 5.0
            )
        )
        val scheduler = LiveTelemetryScheduler(
            config = LiveTelemetryScheduler.Config(activeHz = 10.0, backgroundHz = 1.0, bmsMaxAgeSec = 5.0),
            sessionHub = hub
        )
        val uuid = "12345678-1234-1234-1234-1234567890AB"

        fun makeBle(speed: Double, power: Double, uptime: Double) = VehicleBLETelemetry(
            speedKmh = speed,
            lastSpeedUpdatedUptimeSec = uptime,
            powerWatts = power,
            lastPowerUpdatedUptimeSec = uptime,
            batteryPercent = 80
        )

        var lastTrip1BMS = BMSTelemetry()
        for (sec in 0..15) {
            val mono = 100.0 + sec.toDouble()
            val wall = 1_700_000_000.0 + mono
            val bms = BMSTelemetry(
                packVoltageVolts = 72.0,
                currentAmps = -50.0,
                dischargePowerWatts = 3600.0,
                socPercent = 80,
                lastUpdatedUptimeSec = mono,
                powerUpdatedUptimeSec = mono
            )
            lastTrip1BMS = bms
            hub.updateBMSTelemetry(bms, connected = true, atTimestampSec = wall, monotonicUptimeSec = mono, deviceId = uuid)

            scheduler.sampleAndIngest(
                LiveTelemetryScheduler.RawSampleInput(
                    baseGpsSnapshot = TelemetrySnapshot(),
                    monotonicUptimeSec = mono,
                    wallTimestampSec = wall,
                    isStreaming = true,
                    ninebotConnected = true,
                    ninebotTelemetry = makeBle(36.0, 720.0, mono),
                    bmsEnabled = true,
                    bmsUsePowerFallback = true,
                    bmsConnected = true,
                    bmsTelemetry = bms
                )
            )
        }

        val trip1 = hub.finalizeAndArchiveRecordedTrip(atTimestampSec = 1_700_000_115.0, reason = "manual")
        assertNotNull(trip1)
        assertEquals(3600.0, trip1?.summary?.peakPowerWatts ?: 0.0, 1.0)
        assertEquals(15.0, trip1?.summary?.consumedWh ?: 0.0, 0.1)

        val cachedDisplay = hub.currentBMSState(atMonotonicUptimeSec = 116.0)
        assertTrue(cachedDisplay.connected)
        assertEquals(3600.0, cachedDisplay.telemetry?.dischargePowerWatts ?: 0.0, 0.1)

        var currentBMS = lastTrip1BMS
        for (sec in 0..15) {
            val mono = 116.0 + sec.toDouble()
            val wall = 1_700_000_000.0 + mono
            if (sec == 1) {
                currentBMS = currentBMS.copy(socPercent = 79, lastUpdatedUptimeSec = mono)
                hub.updateBMSTelemetry(currentBMS, connected = true, atTimestampSec = wall, monotonicUptimeSec = mono, deviceId = uuid)
            } else if (sec >= 3) {
                val freshBMS = BMSTelemetry(
                    packVoltageVolts = 72.0,
                    currentAmps = -10.0,
                    dischargePowerWatts = 720.0,
                    socPercent = 79,
                    lastUpdatedUptimeSec = mono,
                    powerUpdatedUptimeSec = mono
                )
                currentBMS = freshBMS
                hub.updateBMSTelemetry(freshBMS, connected = true, atTimestampSec = wall, monotonicUptimeSec = mono, deviceId = uuid)
            }

            scheduler.sampleAndIngest(
                LiveTelemetryScheduler.RawSampleInput(
                    baseGpsSnapshot = TelemetrySnapshot(),
                    monotonicUptimeSec = mono,
                    wallTimestampSec = wall,
                    isStreaming = true,
                    ninebotConnected = true,
                    ninebotTelemetry = makeBle(36.0, 720.0, mono),
                    bmsEnabled = true,
                    bmsUsePowerFallback = true,
                    bmsConnected = true,
                    bmsTelemetry = currentBMS
                )
            )
        }

        val trip2 = hub.finalizeAndArchiveRecordedTrip(atTimestampSec = 1_700_000_131.0, reason = "manual")
        assertNotNull(trip2)
        assertEquals(720.0, trip2?.summary?.peakPowerWatts ?: 0.0, 1.0)
        assertEquals(3.0, trip2?.summary?.consumedWh ?: 0.0, 0.05)
    }

    // MARK: - Real Yanyang Modbus Frame Builders

    private fun makeYanyangModbusReply(payload: ByteArray, slaveID: Int = 0x01): ByteArray {
        val frame = ByteArray(3 + payload.size + 2)
        frame[0] = slaveID.toByte()
        frame[1] = 0x03
        frame[2] = payload.size.toByte()
        payload.copyInto(frame, destinationOffset = 3)
        val crc = BMSChecksum.crc16Modbus(frame, 0, 3 + payload.size)
        frame[3 + payload.size] = (crc and 0xFF).toByte()
        frame[3 + payload.size + 1] = ((crc ushr 8) and 0xFF).toByte()
        return frame
    }

    private fun makeYanyangPackFrame(
        cellCount: Int,
        batteryType: Int = 0,
        voltageMv: Int,
        rawCurrentCentiA: Int
    ): ByteArray {
        val p = ByteArray(12)
        p[0] = cellCount.toByte()
        p[1] = batteryType.toByte()
        p[2] = (voltageMv and 0xFF).toByte()
        p[3] = ((voltageMv ushr 8) and 0xFF).toByte()
        p[4] = ((voltageMv ushr 16) and 0xFF).toByte()
        p[5] = ((voltageMv ushr 24) and 0xFF).toByte()
        p[6] = (rawCurrentCentiA and 0xFF).toByte()
        p[7] = ((rawCurrentCentiA ushr 8) and 0xFF).toByte()
        p[8] = ((rawCurrentCentiA ushr 16) and 0xFF).toByte()
        p[9] = ((rawCurrentCentiA ushr 24) and 0xFF).toByte()
        return makeYanyangModbusReply(p)
    }

    private fun makeYanyangSocTempCapFrame(
        soc: Int,
        designDeciAh: Int,
        actualDeciAh: Int
    ): ByteArray {
        val p = ByteArray(18)
        p[0] = (30 + 40).toByte()
        p[1] = (35 + 40).toByte()
        p[2] = (26 + 40).toByte()
        p[3] = (27 + 40).toByte()
        p[12] = (designDeciAh and 0xFF).toByte()
        p[13] = ((designDeciAh ushr 8) and 0xFF).toByte()
        p[14] = (actualDeciAh and 0xFF).toByte()
        p[15] = ((actualDeciAh ushr 8) and 0xFF).toByte()
        p[16] = soc.toByte()
        p[17] = 99
        return makeYanyangModbusReply(p)
    }

    // MARK: - 25. P0 Review Regression: Deep sleep clock offset must NOT suppress MOS 90C alert

    @Test
    fun unifiedClockPreventsDeepSleepOffsetFromSuppressingMosOverTempAlert() {
        var elapsedRealtimeSec = 1000.0
        val deepSleepDriftSec = 10.0
        val previousClock = AndroidTelemetryClock.clockProvider
        try {
            AndroidTelemetryClock.clockProvider = { elapsedRealtimeSec }
            val hub = CustomRideSessionHub(config = CustomRideSessionConfig(bmsMaxAgeSec = 5.0))
            val overlayHub = CustomOverlayHub()
            val canvas = NullMockDashCanvas(DashScreenProfile.FIVE_INCH)
            val prevConfig = GlobalSafetyGuardian.config
            try {
                GlobalSafetyGuardian.config = SafetyGuardianConfig(
                    isEnabled = true,
                    mosTempThresholdC = 75.0,
                    debounceSec = 1.5,
                    cooldownSec = 15.0
                )

                val bms = BMSTelemetry(
                    packVoltageVolts = 72.0,
                    mosfetTempC = 90.0,
                    lastUpdatedUptimeSec = elapsedRealtimeSec
                )
                hub.updateBMSTelemetry(
                    telemetry = bms,
                    connected = true,
                    atTimestampSec = 1_700_000_000.0,
                    monotonicUptimeSec = elapsedRealtimeSec
                )

                // Control check: a 10s lagging clock (simulating System.nanoTime after deep sleep)
                // makes age = -10.0s (< -1.0s) and suppresses freshness.
                assertFalse(
                    hub.currentOverlaySnapshot(atMonotonicUptimeSec = elapsedRealtimeSec - deepSleepDriftSec).bmsIsFresh
                )

                // With unified AndroidTelemetryClock, default drawPostFrame uses elapsedRealtimeSec
                // and triggers MOS 90C alert once sustained past debounceSec (1.5s).
                for (step in 0..4) {
                    val dt = step * 0.5
                    elapsedRealtimeSec = 1000.0 + dt
                    val updatedBms = bms.copy(lastUpdatedUptimeSec = elapsedRealtimeSec)
                    hub.updateBMSTelemetry(
                        telemetry = updatedBms,
                        connected = true,
                        atTimestampSec = 1_700_000_000.0 + dt,
                        monotonicUptimeSec = elapsedRealtimeSec
                    )
                    val snap = TelemetrySnapshot(
                        timestampMs = ((1_700_000_000.0 + dt) * 1000.0).toLong(),
                        telemetrySource = TelemetrySource.VEHICLE_BLE,
                        bleConnected = true,
                        speedKmh = 25.0
                    )
                    overlayHub.drawPostFrame(
                        canvas = canvas,
                        snapshot = snap,
                        isLightTheme = false,
                        sessionHub = hub,
                        isPreview = false
                    )
                }

                assertEquals(SafetyAlertKind.BMS_MOS_OVER_TEMP, overlayHub.safetyGuardian.currentActiveAlert?.kind)
            } finally {
                GlobalSafetyGuardian.config = prevConfig
            }
        } finally {
            AndroidTelemetryClock.clockProvider = previousClock
        }
    }

    // MARK: - 26. P1 Review Regression: Power frozen + fresh temperature still triggers MOS 90C alert

    @Test
    fun powerFrozenWithFreshTemperatureStillTriggersMosOverTempAlert() {
        val hub = CustomRideSessionHub(config = CustomRideSessionConfig(bmsMaxAgeSec = 5.0))
        val overlayHub = CustomOverlayHub()
        val canvas = NullMockDashCanvas(DashScreenProfile.FIVE_INCH)
        val prevConfig = GlobalSafetyGuardian.config
        try {
            GlobalSafetyGuardian.config = SafetyGuardianConfig(
                isEnabled = true,
                mosTempThresholdC = 75.0,
                debounceSec = 1.5,
                cooldownSec = 15.0
            )

            // Power froze at t=100.0s, while temperature register keeps updating at t=110.0..112.5s
            for (step in 0..5) {
                val now = 110.0 + step * 0.5
                val wall = 1_700_000_110.0 + step * 0.5
                val bms = BMSTelemetry(
                    packVoltageVolts = 72.0,
                    dischargePowerWatts = 3600.0,
                    mosfetTempC = 90.0,
                    lastUpdatedUptimeSec = now,
                    powerUpdatedUptimeSec = 100.0
                )
                // Mirrors fixed CustomFeatureStore wiring: general pack timestamp uses lastUpdatedUptimeSec
                hub.updateBMSTelemetry(
                    telemetry = bms,
                    connected = true,
                    atTimestampSec = wall,
                    monotonicUptimeSec = bms.lastUpdatedUptimeSec
                )
                val snap = TelemetrySnapshot(
                    timestampMs = (wall * 1000.0).toLong(),
                    telemetrySource = TelemetrySource.VEHICLE_BLE,
                    bleConnected = true,
                    speedKmh = 30.0
                )
                overlayHub.drawPostFrame(
                    canvas = canvas,
                    snapshot = snap,
                    isLightTheme = false,
                    sessionHub = hub,
                    isPreview = false,
                    monotonicUptimeSec = now
                )
            }

            assertTrue(hub.currentOverlaySnapshot(atMonotonicUptimeSec = 112.5).bmsIsFresh)
            assertEquals(SafetyAlertKind.BMS_MOS_OVER_TEMP, overlayHub.safetyGuardian.currentActiveAlert?.kind)
        } finally {
            GlobalSafetyGuardian.config = prevConfig
        }
    }

    // MARK: - 27. P1 Review Regression: Power frozen stops integration without blocking other valid BMS data

    @Test
    fun powerFrozenStopsIntegrationWithoutBlockingValidBmsAlertsAndData() {
        val hub = CustomRideSessionHub(config = CustomRideSessionConfig(bmsMaxAgeSec = 5.0))
        val scheduler = LiveTelemetryScheduler(
            config = LiveTelemetryScheduler.Config(activeHz = 10.0, backgroundHz = 1.0, bmsMaxAgeSec = 5.0),
            sessionHub = hub
        )
        val overlayHub = CustomOverlayHub()
        val canvas = NullMockDashCanvas(DashScreenProfile.FIVE_INCH)
        val prevConfig = GlobalSafetyGuardian.config
        try {
            GlobalSafetyGuardian.config = SafetyGuardianConfig(
                isEnabled = true,
                mosTempThresholdC = 75.0,
                cellDeltaThresholdMv = 50,
                debounceSec = 1.5,
                cooldownSec = 15.0
            )

            // Phase 1 (t=100..103s): fresh BMS power (3600W) integrates energy normally
            for (sec in 0..3) {
                val now = 100.0 + sec.toDouble()
                val wall = 1_700_000_100.0 + sec.toDouble()
                val bms = BMSTelemetry(
                    packVoltageVolts = 72.0,
                    dischargePowerWatts = 3600.0,
                    mosfetTempC = 40.0,
                    deltaCellMillivolts = 15,
                    lastUpdatedUptimeSec = now,
                    powerUpdatedUptimeSec = now
                )
                hub.updateBMSTelemetry(bms, connected = true, atTimestampSec = wall, monotonicUptimeSec = bms.lastUpdatedUptimeSec)
                val res = scheduler.sampleAndIngest(
                    LiveTelemetryScheduler.RawSampleInput(
                        baseGpsSnapshot = TelemetrySnapshot(
                            timestampMs = (wall * 1000.0).toLong(),
                            telemetrySource = TelemetrySource.GPS_IMU,
                            hasGPSFix = true,
                            speedKmh = 36.0
                        ),
                        monotonicUptimeSec = now,
                        wallTimestampSec = wall,
                        isStreaming = true,
                        bmsEnabled = true,
                        bmsUsePowerFallback = true,
                        bmsConnected = true,
                        bmsTelemetry = bms,
                        gpsSpeedValid = true,
                        gpsAgeSeconds = 0.1
                    )
                )
                assertEquals(TelemetryPowerSource.SMART_BMS, res.arbitrated.powerSource)
            }
            val consumedWhBeforeFreeze = hub.latestEnergyMetrics.consumedWh
            assertTrue("Expected positive energy integration before power freeze", consumedWhBeforeFreeze > 2.0)

            // Phase 2 (t=109..114s): power stays frozen at t=103s (age > 5s), while temp/delta/protection keep updating
            for (sec in 9..14) {
                val now = 100.0 + sec.toDouble()
                val wall = 1_700_000_100.0 + sec.toDouble()
                val bms = BMSTelemetry(
                    packVoltageVolts = 72.0,
                    dischargePowerWatts = 3600.0,
                    mosfetTempC = 90.0,
                    deltaCellMillivolts = 120,
                    faultCode = 1L,
                    faultSummary = "过流保护",
                    lastUpdatedUptimeSec = now,
                    powerUpdatedUptimeSec = 103.0
                )
                hub.updateBMSTelemetry(bms, connected = true, atTimestampSec = wall, monotonicUptimeSec = bms.lastUpdatedUptimeSec)
                val res = scheduler.sampleAndIngest(
                    LiveTelemetryScheduler.RawSampleInput(
                        baseGpsSnapshot = TelemetrySnapshot(
                            timestampMs = (wall * 1000.0).toLong(),
                            telemetrySource = TelemetrySource.GPS_IMU,
                            hasGPSFix = true,
                            speedKmh = 36.0
                        ),
                        monotonicUptimeSec = now,
                        wallTimestampSec = wall,
                        isStreaming = true,
                        bmsEnabled = true,
                        bmsUsePowerFallback = true,
                        bmsConnected = true,
                        bmsTelemetry = bms,
                        gpsSpeedValid = true,
                        gpsAgeSeconds = 0.1
                    )
                )
                assertEquals(TelemetryPowerSource.NONE, res.arbitrated.powerSource)
                overlayHub.drawPostFrame(
                    canvas = canvas,
                    snapshot = res.arbitrated.snapshot,
                    isLightTheme = false,
                    sessionHub = hub,
                    isPreview = false,
                    monotonicUptimeSec = now
                )
            }

            // Stale power must NOT integrate any additional Wh
            assertEquals(consumedWhBeforeFreeze, hub.latestEnergyMetrics.consumedWh, 1e-6)
            // Other fresh BMS data and safety alerts must remain completely functional
            val overlaySnap = hub.currentOverlaySnapshot(atMonotonicUptimeSec = 114.0)
            assertTrue(overlaySnap.bmsIsFresh)
            assertEquals(90.0, overlaySnap.bmsTelemetry?.mosfetTempC ?: 0.0, 1e-6)
            assertEquals(120, overlaySnap.bmsTelemetry?.deltaCellMillivolts)
            assertEquals(1L, overlaySnap.bmsTelemetry?.faultCode)
            assertNotNull(overlayHub.safetyGuardian.currentActiveAlert)
        } finally {
            GlobalSafetyGuardian.config = prevConfig
        }
    }

    // MARK: - 28. P1 Review Regression: 100 callbacks with alternating 2ms jitter must NOT drop 50%

    @Test
    fun absoluteSchedulePrevents50PercentDropUnderAlternating2msJitterAndSupports1HzBackground() {
        val hub = CustomRideSessionHub()
        val scheduler = LiveTelemetryScheduler(
            config = LiveTelemetryScheduler.Config(activeHz = 10.0, backgroundHz = 1.0, bmsMaxAgeSec = 5.0),
            sessionHub = hub
        )

        // 100 callbacks at 10Hz with alternating +2ms scheduling jitter
        for (i in 0 until 100) {
            val jitter = if (i % 2 == 0) 0.002 else 0.0
            val now = 100.0 + i * 0.1 + jitter
            val wall = 1_700_000_000.0 + i * 0.1 + jitter
            assertTrue("Sample $i at $now should be due without 50% drop", scheduler.isSampleDue(now))
            val res = scheduler.sampleAndIngest(
                LiveTelemetryScheduler.RawSampleInput(
                    baseGpsSnapshot = TelemetrySnapshot(
                        timestampMs = (wall * 1000.0).toLong(),
                        telemetrySource = TelemetrySource.VEHICLE_BLE,
                        bleConnected = true,
                        speedKmh = 36.0,
                        vehiclePowerWatts = 1000.0
                    ),
                    monotonicUptimeSec = now,
                    wallTimestampSec = wall,
                    isStreaming = true
                )
            )
            assertTrue(res.didIngest)
        }
        assertEquals(100, scheduler.totalIngestedSamples)

        // Long 5-second stall recovery: must ingest only once and NOT catch up missed historical ticks
        val stallRecovery = 115.0
        assertTrue(scheduler.isSampleDue(stallRecovery))
        scheduler.sampleAndIngest(
            LiveTelemetryScheduler.RawSampleInput(
                baseGpsSnapshot = TelemetrySnapshot(
                    timestampMs = 1_700_000_015_000L,
                    telemetrySource = TelemetrySource.VEHICLE_BLE,
                    bleConnected = true,
                    speedKmh = 36.0,
                    vehiclePowerWatts = 1000.0
                ),
                monotonicUptimeSec = stallRecovery,
                wallTimestampSec = 1_700_000_015.0,
                isStreaming = true
            )
        )
        assertEquals(101, scheduler.totalIngestedSamples)
        assertFalse("Must not catch up historical ticks after stall", scheduler.isSampleDue(stallRecovery + 0.005))
        assertTrue(scheduler.nextDelayMs(stallRecovery) in 95L..105L)

        // Switch to background 1Hz: nextDelayMs sleeps ~1000ms (no 10Hz wakeups)
        scheduler.isRenderPaused = true
        assertEquals(1.0, scheduler.currentIntervalSec, 1e-6)
        assertFalse(scheduler.isSampleDue(stallRecovery + 0.1))
        assertTrue("Background sleep delay should be ~900ms at +100ms", scheduler.nextDelayMs(stallRecovery + 0.1) in 880L..920L)
        assertTrue(scheduler.isSampleDue(stallRecovery + 1.0))

        // Switch back to foreground 10Hz: immediately resumes 10Hz cadence
        scheduler.isRenderPaused = false
        assertEquals(0.1, scheduler.currentIntervalSec, 1e-6)
        assertTrue(scheduler.isSampleDue(stallRecovery + 0.12))
    }

    // MARK: - 29. GPS calibration rejects missing metadata and uses raw GPS speed with dedup

    @Test
    fun gpsCalibrationRejectsMissingMetadataAndUsesRawGpsSpeedWithDedup() {
        val baseSnap = TelemetrySnapshot(
            telemetrySource = TelemetrySource.GPS_IMU,
            hasGPSFix = true,
            speedKmh = 50.0, // Fused snapshot speed intentionally different from raw GPS speed
            gpsAccuracyMeters = 4.0,
            longitudinalG = 0.0
        )

        // Missing gpsSample -> MUST reject (never fabricate 0.25s age)
        assertNull(
            CustomFeatureStore.buildLiveCalibrationSample(
                uptimeSec = 200.0,
                rawHallSpeedKmh = 45.0,
                hallAgeSeconds = 0.1,
                baseGpsSnapshot = baseSnap,
                gpsSample = null
            )
        )

        // Invalid fix -> MUST reject
        assertNull(
            CustomFeatureStore.buildLiveCalibrationSample(
                uptimeSec = 200.0,
                rawHallSpeedKmh = 45.0,
                hallAgeSeconds = 0.1,
                baseGpsSnapshot = baseSnap,
                gpsSample = AndroidLocationMotionProvider.LatestGpsSampleMetadata(
                    sampleTimestampSec = 199.8,
                    receivedUptimeSec = 199.9,
                    initialFixAgeSec = 0.1,
                    speedKmh = 40.0,
                    horizontalAccuracyMeters = 5.0,
                    speedAccuracyMps = 0.3,
                    hasValidFix = false
                )
            )
        )

        // Missing raw GPS speed -> MUST reject (must not silently fall back to fused snapshot speed)
        assertNull(
            CustomFeatureStore.buildLiveCalibrationSample(
                uptimeSec = 200.0,
                rawHallSpeedKmh = 45.0,
                hallAgeSeconds = 0.1,
                baseGpsSnapshot = baseSnap,
                gpsSample = AndroidLocationMotionProvider.LatestGpsSampleMetadata(
                    sampleTimestampSec = 199.8,
                    receivedUptimeSec = 199.9,
                    initialFixAgeSec = 0.1,
                    speedKmh = null,
                    horizontalAccuracyMeters = 5.0,
                    speedAccuracyMps = 0.3,
                    hasValidFix = true
                )
            )
        )

        // Valid GPS metadata -> prefers raw gpsSample.speedKmh, true age, accuracy, and dedups by sampleTimestampSec
        val calibrator = HallGPSSpeedCalibrator()
        val duplicateMeta = AndroidLocationMotionProvider.LatestGpsSampleMetadata(
            sampleTimestampSec = 199.8,
            receivedUptimeSec = 199.9,
            initialFixAgeSec = 0.1,
            speedKmh = 40.0,
            horizontalAccuracyMeters = 5.0,
            speedAccuracyMps = 0.25,
            hasValidFix = true
        )
        val built = CustomFeatureStore.buildLiveCalibrationSample(
            uptimeSec = 200.0,
            rawHallSpeedKmh = 45.0,
            hallAgeSeconds = 0.1,
            baseGpsSnapshot = baseSnap,
            gpsSample = duplicateMeta
        )
        assertNotNull(built)
        assertEquals(40.0, built!!.gpsSpeedKmh, 1e-6)
        assertEquals(0.2, built.gpsAgeSeconds ?: -1.0, 1e-6)
        assertEquals(5.0, built.gpsHorizontalAccuracy ?: -1.0, 1e-6)
        assertEquals(0.25, built.gpsSpeedAccuracy ?: -1.0, 1e-6)
        assertEquals(199.8, built.gpsSampleTimestamp ?: -1.0, 1e-6)

        // Feeding 40 duplicate GPS timestamps must NEVER trigger calibration
        for (i in 0 until 40) {
            val s = CustomFeatureStore.buildLiveCalibrationSample(
                uptimeSec = 200.0 + i * 0.1,
                rawHallSpeedKmh = 45.0,
                hallAgeSeconds = 0.1,
                baseGpsSnapshot = baseSnap,
                gpsSample = duplicateMeta
            )!!
            assertNull(calibrator.ingest(s, currentMultiplier = 1.0))
        }

        // Feeding distinct fresh GPS timestamps converges and suggests ~40/45 = 0.889
        var suggestion: HallGPSSpeedCalibrator.CalibrationSuggestion? = null
        for (i in 1..40) {
            val t = 210.0 + i.toDouble()
            val freshMeta = AndroidLocationMotionProvider.LatestGpsSampleMetadata(
                sampleTimestampSec = t - 0.1,
                receivedUptimeSec = t - 0.05,
                initialFixAgeSec = 0.05,
                speedKmh = 40.0,
                horizontalAccuracyMeters = 5.0,
                speedAccuracyMps = 0.25,
                hasValidFix = true
            )
            val s = CustomFeatureStore.buildLiveCalibrationSample(
                uptimeSec = t,
                rawHallSpeedKmh = 45.0,
                hallAgeSeconds = 0.1,
                baseGpsSnapshot = baseSnap,
                gpsSample = freshMeta
            )!!
            suggestion = calibrator.ingest(s, currentMultiplier = 1.0)
            if (suggestion != null) break
        }
        assertNotNull("Expected calibration suggestion with distinct fresh GPS samples", suggestion)
        assertEquals(40.0 / 45.0, suggestion!!.suggestedMultiplier, 0.02)
    }

    // MARK: - 30. Battery profile sync aligns 48/60/72V and preserves 84/96/108V auto fallback

    @Test
    fun batteryProfileSyncAligns48_60_72VAndPreservesHighVoltageAutoFallback() {
        val initial = BatterySettingsConfig(
            voltagePlatform = BatteryVoltagePlatform.AUTO_48_OR_72,
            batteryChemistry = BatteryChemistry.TERNARY_LITHIUM,
            batteryCapacityAh = 32.0
        )

        val synced48 = CustomFeatureStore.syncUpstreamBatterySettings(
            current = initial,
            profile = CustomBatteryPackProfile(
                nominalVoltageV = 48.0,
                chemistry = BatteryChemistry.LFP,
                capacityAh = 30.0,
                isUserConfirmed = true
            )
        )
        assertEquals(BatteryVoltagePlatform.V48, synced48.voltagePlatform)
        assertEquals(BatteryChemistry.LFP, synced48.batteryChemistry)
        assertEquals(30.0, synced48.batteryCapacityAh, 1e-6)

        val synced60 = CustomFeatureStore.syncUpstreamBatterySettings(
            current = synced48,
            profile = CustomBatteryPackProfile(
                nominalVoltageV = 60.0,
                chemistry = BatteryChemistry.TERNARY_LITHIUM,
                capacityAh = 45.0,
                isUserConfirmed = true
            )
        )
        assertEquals(BatteryVoltagePlatform.V60, synced60.voltagePlatform)
        assertEquals(BatteryChemistry.TERNARY_LITHIUM, synced60.batteryChemistry)
        assertEquals(45.0, synced60.batteryCapacityAh, 1e-6)

        val synced72 = CustomFeatureStore.syncUpstreamBatterySettings(
            current = synced60,
            profile = CustomBatteryPackProfile(
                nominalVoltageV = 72.0,
                chemistry = BatteryChemistry.LEAD_ACID,
                capacityAh = 32.0,
                isUserConfirmed = true
            )
        )
        assertEquals(BatteryVoltagePlatform.V72, synced72.voltagePlatform)
        assertEquals(BatteryChemistry.LEAD_ACID, synced72.batteryChemistry)
        assertEquals(32.0, synced72.batteryCapacityAh, 1e-6)

        // 84 / 96 / 108V must reset upstream voltagePlatform to AUTO_48_OR_72 while syncing chemistry & capacity
        for (hv in listOf(84.0, 96.0, 108.0)) {
            val syncedHv = CustomFeatureStore.syncUpstreamBatterySettings(
                current = synced72,
                profile = CustomBatteryPackProfile(
                    nominalVoltageV = hv,
                    chemistry = BatteryChemistry.TERNARY_LITHIUM,
                    capacityAh = 60.0,
                    isUserConfirmed = true
                )
            )
            assertEquals("Expected AUTO_48_OR_72 for ${hv}V pack", BatteryVoltagePlatform.AUTO_48_OR_72, syncedHv.voltagePlatform)
            assertEquals(BatteryChemistry.TERNARY_LITHIUM, syncedHv.batteryChemistry)
            assertEquals(60.0, syncedHv.batteryCapacityAh, 1e-6)
        }
    }

    @Test
    fun tripDisplayCoordinateAppliesGcj02InMainlandChinaAndPreservesOverseas() {
        // Shanghai (mainland China): WGS-84 -> GCJ-02 must shift by ~300-600m
        val shLat = 31.2304
        val shLon = 121.4737
        val (shDispLat, shDispLon) = TripGeoMath.toDisplayCoordinate(shLat, shLon)
        val shiftMeters = TripGeoMath.haversineMeters(shLat, shLon, shDispLat, shDispLon)
        assertTrue("Mainland China coordinate must apply GCJ-02 shift (got ${shiftMeters}m)", shiftMeters in 200.0..800.0)

        // San Francisco (overseas): must remain untouched
        val sfLat = 37.7749
        val sfLon = -122.4194
        val (sfDispLat, sfDispLon) = TripGeoMath.toDisplayCoordinate(sfLat, sfLon)
        assertEquals(sfLat, sfDispLat, 1e-9)
        assertEquals(sfLon, sfDispLon, 1e-9)
    }
}

private class NullMockDashCanvas(
    override val screen: DashScreenProfile
) : DashCanvas {
    override fun save() {}
    override fun restore() {}
    override fun translate(dx: Double, dy: Double) {}
    override fun scale(sx: Double, sy: Double) {}
    override fun clipRect(rect: DashRect) {}
    override fun clipPath(path: DashPath, evenOdd: Boolean) {}
    override fun clipStrokedPath(path: DashPath, lineWidth: Double, cap: DashLineCap, join: DashLineJoin) {}
    override fun clipOutKeepouts() {}
    override fun setShadow(blur: Double, color: DashColor) {}
    override fun clearShadow() {}
    override fun setFontDesign(design: DashFontDesign) {}
    override fun fillRect(rect: DashRect, color: DashColor) {}
    override fun fillPath(path: DashPath, color: DashColor) {}
    override fun strokePath(path: DashPath, color: DashColor, lineWidth: Double, cap: DashLineCap, join: DashLineJoin, dash: List<Double>?) {}
    override fun fillCircle(cx: Double, cy: Double, radius: Double, color: DashColor) {}
    override fun drawLine(x1: Double, y1: Double, x2: Double, y2: Double, color: DashColor, width: Double, cap: DashLineCap) {}
    override fun drawArc(cx: Double, cy: Double, radius: Double, startDeg: Double, endDeg: Double, color: DashColor, lineWidth: Double, cap: DashLineCap) {}
    override fun drawPill(rect: DashRect, fill: DashColor, stroke: DashColor, radius: Double) {}
    override fun drawSolidCard(rect: DashRect, fill: DashColor, stroke: DashColor, radius: Double) {}
    override fun drawGlassCard(rect: DashRect) {}
    override fun fillLinearGradient(rect: DashRect, x1: Double, y1: Double, x2: Double, y2: Double, colors: List<DashColor>, locations: List<Double>?) {}
    override fun drawRadialGlow(cx: Double, cy: Double, radius: Double, innerColor: DashColor, outerColor: DashColor) {}
    override fun drawRadialGradient(cx: Double, cy: Double, radius: Double, colors: List<DashColor>, locations: List<Double>) {}
    override fun drawText(text: String, x: Double, y: Double, size: Double, weight: DashFontWeight, color: DashColor, align: DashTextAlign, monoDigits: Boolean, glowColor: DashColor?, skew: Double, kern: Double, strokeColor: DashColor?, strokeWidthPercent: Double) {}
    override fun drawGradientText(text: String, x: Double, y: Double, size: Double, colors: List<DashColor>, glowColor: DashColor, skew: Double, align: DashTextAlign, kern: Double, horizontal: Boolean) {}
    override fun drawImage(name: String, cx: Double, cy: Double, width: Double, height: Double, anchorX: Double, anchorY: Double, rotationDeg: Double, scaleX: Double, scaleY: Double, alpha: Double, additive: Boolean) {}
}
