// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.custom

import android.content.ContextWrapper
import com.zyfzsi.ninebotdash.core.ble.VehicleBLETelemetry
import com.zyfzsi.ninebotdash.core.bms.BMSTelemetry
import com.zyfzsi.ninebotdash.core.navigation.BackgroundGPSStallReason
import com.zyfzsi.ninebotdash.core.stream.BackgroundPowerPolicy
import com.zyfzsi.ninebotdash.core.telemetry.TelemetrySnapshot
import com.zyfzsi.ninebotdash.core.telemetry.TelemetrySource
import com.zyfzsi.ninebotdash.sensor.AndroidLocationMotionProvider
import com.zyfzsi.ninebotdash.service.DashboardRuntime
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * End-to-end production pipeline regression tests for the P1 fix:
 * background independent navigation MUST feed arbitrated, freshness-validated vehicle speed
 * into [AndroidLocationMotionProvider] GPS stall watchdog from [LiveTelemetryScheduler]
 * without depending on video rendering.
 */
class BackgroundNavGpsWatchdogSpeedTest {

    private class MinimalContext : ContextWrapper(null) {
        override fun getSystemService(name: String): Any? = null
    }

    private fun runIndependentTelemetryTick(
        scheduler: LiveTelemetryScheduler,
        sensorProvider: AndroidLocationMotionProvider,
        nowSec: Double,
        bleConnected: Boolean,
        bleSpeedKmh: Double?,
        bleSpeedUpdatedUptimeSec: Double?,
        gpsHasFix: Boolean,
        gpsSpeedKmh: Double = 0.0,
        isDemoMode: Boolean = false,
        isStreaming: Boolean = false
    ): TelemetrySnapshot {
        val nbTel = VehicleBLETelemetry(
            speedKmh = bleSpeedKmh,
            lastSpeedUpdatedUptimeSec = bleSpeedUpdatedUptimeSec
        )
        val baseGps = TelemetrySnapshot(
            timestampMs = (nowSec * 1000L).toLong(),
            telemetrySource = if (isDemoMode) TelemetrySource.DEMO else TelemetrySource.GPS_IMU,
            isSimulated = isDemoMode,
            hasGPSFix = gpsHasFix,
            speedKmh = gpsSpeedKmh
        )
        val sampled = scheduler.sampleAndIngest(
            LiveTelemetryScheduler.RawSampleInput(
                baseGpsSnapshot = baseGps,
                monotonicUptimeSec = nowSec,
                wallTimestampSec = 1_760_000_000.0 + nowSec,
                isDemoMode = isDemoMode,
                isStreaming = isStreaming,
                preferNinebotBLE = true,
                ninebotConnected = bleConnected,
                onlineNinebotDeviceId = if (bleConnected) "AA:BB:CC:DD:EE:01" else null,
                ninebotTelemetry = nbTel,
                ninebotSpeedHz = if (bleConnected) 10.0 else 0.0,
                bmsEnabled = false,
                bmsUsePowerFallback = false,
                bmsConnected = false,
                bmsTelemetry = BMSTelemetry(),
                gpsSpeedValid = gpsHasFix,
                gpsAgeSeconds = if (gpsHasFix) 0.2 else null
            )
        )
        DashboardRuntime.resolveWatchdogExternalVehicleSpeedKmh(
            isDemoMode = isDemoMode,
            arbitratedSnapshot = sampled.arbitrated.snapshot
        )?.let { watchdogSpeedKmh ->
            sensorProvider.updateExternalVehicleSpeedKmh(watchdogSpeedKmh, nowSec)
        }
        return sampled.arbitrated.snapshot
    }

    @Test
    fun lockedScreenNoRender_freshBle30KmhAndGpsStalledOver25s_triggersWatchdogSelfHeal() {
        val hub = CustomRideSessionHub()
        val scheduler = LiveTelemetryScheduler(sessionHub = hub).apply {
            isRenderPaused = true // 1 Hz background telemetry scheduling
        }
        val sensorProvider = AndroidLocationMotionProvider(MinimalContext())
        val t0 = 100.0
        sensorProvider.configureWatchdogStateForTest(
            backgroundEnabled = true,
            navigationActive = true,
            resetAtUptimeSec = t0
        )
        sensorProvider.recordWatchdogLocationFix(atNowUptimeSec = t0, accuracyMeters = 8.0, fixAgeSeconds = 0.2)

        // Confirm render loop is paused while locked with no video stream
        val needRender = BackgroundPowerPolicy.shouldRunRenderLoop(
            appForeground = false,
            isStreaming = false,
            streamerAcceptsVideoFrames = false,
            hasHttpStreamClients = false
        )
        assertFalse(needRender)
        assertTrue(
            BackgroundPowerPolicy.shouldRunBackgroundNavigationCompute(
                navigationActive = true,
                isDemoMode = false,
                shouldRunRenderLoop = needRender
            )
        )

        var restartTriggeredAt: Double? = null
        var restartLog: String? = null
        var restartReason: BackgroundGPSStallReason? = null

        // Advance 1 Hz for 30s with fresh BLE 30 km/h and NO GPS callback after t0
        for (sec in 1..30) {
            val now = t0 + sec.toDouble()
            val snap = runIndependentTelemetryTick(
                scheduler = scheduler,
                sensorProvider = sensorProvider,
                nowSec = now,
                bleConnected = true,
                bleSpeedKmh = 30.0,
                bleSpeedUpdatedUptimeSec = now - 0.1,
                gpsHasFix = false,
                gpsSpeedKmh = 0.0
            )
            assertEquals(TelemetrySource.VEHICLE_BLE, snap.telemetrySource)
            assertEquals(30.0, snap.speedKmh, 1e-3)

            if (sec % 5 == 0 || sec == 26) {
                val decision = sensorProvider.evaluateBackgroundLocationStallAt(
                    nowUptimeSec = now,
                    isLocationUpdatingOverride = true
                )
                if (decision.shouldRestartLocation && restartTriggeredAt == null) {
                    restartTriggeredAt = now
                    restartLog = decision.diagnosticLog
                    restartReason = decision.stallReason
                }
            }
        }

        assertNotNull("Watchdog MUST trigger self-heal when BLE=30km/h and GPS stalled >25s without render", restartTriggeredAt)
        assertTrue("Expected restart after >25s stall, got at ${restartTriggeredAt!! - t0}s", (restartTriggeredAt - t0) >= 25.0)
        assertEquals(BackgroundGPSStallReason.NO_SYSTEM_CALLBACK, restartReason)
        assertNotNull("Watchdog self-heal MUST emit observable diagnostic log", restartLog)
    }

    @Test
    fun stationaryVehicle_orStaleBleCache_orRecoveredStreamWithGpsFix_neverFalseTriggersWatchdog() {
        val hub = CustomRideSessionHub()
        val scheduler = LiveTelemetryScheduler(sessionHub = hub).apply {
            isRenderPaused = true
        }
        val sensorProvider = AndroidLocationMotionProvider(MinimalContext())

        // Case A: Stationary vehicle (BLE = 0 km/h) with GPS stalled 35s -> NEVER triggers restart
        val t0 = 500.0
        sensorProvider.configureWatchdogStateForTest(
            backgroundEnabled = true,
            navigationActive = true,
            resetAtUptimeSec = t0
        )
        sensorProvider.recordWatchdogLocationFix(atNowUptimeSec = t0, accuracyMeters = 8.0, fixAgeSeconds = 0.2)
        for (sec in 1..35) {
            val now = t0 + sec.toDouble()
            runIndependentTelemetryTick(
                scheduler = scheduler,
                sensorProvider = sensorProvider,
                nowSec = now,
                bleConnected = true,
                bleSpeedKmh = 0.0,
                bleSpeedUpdatedUptimeSec = now,
                gpsHasFix = false,
                gpsSpeedKmh = 0.0
            )
            if (sec % 5 == 0) {
                val decision = sensorProvider.evaluateBackgroundLocationStallAt(
                    nowUptimeSec = now,
                    isLocationUpdatingOverride = true
                )
                assertFalse("Stationary vehicle must never trigger GPS restart at +${sec}s", decision.shouldRestartLocation)
            }
        }

        // Case B: Stale BLE cache (lastSpeedUpdatedUptimeSec frozen at t1, > 6s expired) -> NEVER sustains moving state
        val t1 = 1000.0
        sensorProvider.configureWatchdogStateForTest(
            backgroundEnabled = true,
            navigationActive = true,
            resetAtUptimeSec = t1
        )
        sensorProvider.recordWatchdogLocationFix(atNowUptimeSec = t1, accuracyMeters = 8.0, fixAgeSeconds = 0.2)
        for (sec in 1..35) {
            val now = t1 + sec.toDouble()
            val snap = runIndependentTelemetryTick(
                scheduler = scheduler,
                sensorProvider = sensorProvider,
                nowSec = now,
                bleConnected = true,
                bleSpeedKmh = 30.0,
                bleSpeedUpdatedUptimeSec = t1, // Frozen/stale BLE speed cache!
                gpsHasFix = false,
                gpsSpeedKmh = 0.0
            )
            if (sec > 7) {
                // Once BLE speed exceeds 6s freshness threshold, arbiter MUST drop stale BLE cache
                assertEquals("Expired BLE cache must not keep 30 km/h alive", 0.0, snap.speedKmh, 1e-6)
            }
            if (sec % 5 == 0) {
                val decision = sensorProvider.evaluateBackgroundLocationStallAt(
                    nowUptimeSec = now,
                    isLocationUpdatingOverride = true
                )
                assertFalse("Stale BLE cache must NOT trigger false GPS restart at +${sec}s", decision.shouldRestartLocation)
            }
        }

        // Case C: Stream recovered with normal fresh GPS fixes while riding at 30 km/h -> NEVER false triggers
        val t2 = 2000.0
        sensorProvider.configureWatchdogStateForTest(
            backgroundEnabled = true,
            navigationActive = true,
            resetAtUptimeSec = t2
        )
        scheduler.isRenderPaused = false
        for (sec in 1..30) {
            val now = t2 + sec.toDouble()
            sensorProvider.recordWatchdogLocationFix(atNowUptimeSec = now, accuracyMeters = 8.0, fixAgeSeconds = 0.2)
            runIndependentTelemetryTick(
                scheduler = scheduler,
                sensorProvider = sensorProvider,
                nowSec = now,
                bleConnected = true,
                bleSpeedKmh = 30.0,
                bleSpeedUpdatedUptimeSec = now,
                gpsHasFix = true,
                gpsSpeedKmh = 30.0,
                isStreaming = true
            )
            if (sec % 5 == 0) {
                val decision = sensorProvider.evaluateBackgroundLocationStallAt(
                    nowUptimeSec = now,
                    isLocationUpdatingOverride = true
                )
                assertFalse("Healthy GPS during recovered stream must NOT trigger restart", decision.shouldRestartLocation)
            }
        }

        // Case D: Demo mode simulated speed must NEVER be forwarded to watchdog
        assertNull(
            DashboardRuntime.resolveWatchdogExternalVehicleSpeedKmh(
                isDemoMode = true,
                arbitratedSnapshot = TelemetrySnapshot(
                    telemetrySource = TelemetrySource.DEMO,
                    isSimulated = true,
                    speedKmh = 45.0
                )
            )
        )
    }
}
