package com.zyfzsi.ninebotdash.custom

import com.zyfzsi.ninebotdash.core.bms.BMSTelemetry
import com.zyfzsi.ninebotdash.core.controller.TelemetryPowerSource
import com.zyfzsi.ninebotdash.core.telemetry.TelemetrySnapshot
import com.zyfzsi.ninebotdash.core.telemetry.TelemetrySource
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Test

class CustomEnergyCredibilityIntegrationTest {

    @Test
    fun trapezoidalIntegrationAndStalePowerGate() {
        val hub = CustomRideSessionHub(
            config = CustomRideSessionConfig(vehiclePowerMaxAgeSec = 5.0)
        )

        val base = TelemetrySnapshot(
            timestampMs = 1_000_000L,
            telemetrySource = TelemetrySource.VEHICLE_BLE,
            bleConnected = true,
            speedKmh = 36.0,
            vehiclePowerWatts = 0.0
        )
        hub.ingestTelemetry(
            LiveRideTelemetryInput(
                snapshot = base,
                monotonicUptimeSec = 100.0,
                powerSource = TelemetryPowerSource.VEHICLE_BLE,
                powerAgeSeconds = 0.1
            )
        )

        // Ramp 0W -> 3600W over 1.0s => 0.5 Wh (trapezoidal)
        val s1 = base.copy(timestampMs = 1_001_000L, vehiclePowerWatts = 3600.0)
        val m1 = hub.ingestTelemetry(
            LiveRideTelemetryInput(
                snapshot = s1,
                monotonicUptimeSec = 101.0,
                powerSource = TelemetryPowerSource.VEHICLE_BLE,
                powerAgeSeconds = 0.1
            )
        )
        assertEquals(0.5, m1.consumedWh, 1e-6)

        // Stale vehicle power (age = 3.0s > 2.5s cap even though config = 5.0s) must be rejected
        val s2 = s1.copy(timestampMs = 1_002_000L, vehiclePowerWatts = 3600.0)
        val m2 = hub.ingestTelemetry(
            LiveRideTelemetryInput(
                snapshot = s2,
                monotonicUptimeSec = 102.0,
                powerSource = TelemetryPowerSource.VEHICLE_BLE,
                powerAgeSeconds = 3.0
            )
        )
        assertEquals(0.5, m2.consumedWh, 1e-6)
    }

    @Test
    fun coulombCounterCrossCheckTracksAhAndResetsOnNewSession() {
        val hub = CustomRideSessionHub(
            config = CustomRideSessionConfig(bmsMaxAgeSec = 5.0)
        )

        val bmsStart = BMSTelemetry(
            packVoltageVolts = 72.0,
            currentAmps = -50.0,
            dischargePowerWatts = 3600.0,
            remainingCapacityAh = 40.0,
            lastUpdatedUptimeSec = 100.0,
            powerUpdatedUptimeSec = 100.0
        )
        hub.updateBMSTelemetry(bmsStart, connected = true, atTimestampSec = 1_700_000_100.0, monotonicUptimeSec = 100.0)

        val snap = TelemetrySnapshot(
            timestampMs = 1_700_000_100_000L,
            telemetrySource = TelemetrySource.VEHICLE_BLE,
            bleConnected = true,
            speedKmh = 36.0
        )
        hub.ingestTelemetry(LiveRideTelemetryInput(snapshot = snap, monotonicUptimeSec = 100.0, isStreaming = true))

        val bmsEnd = bmsStart.copy(
            remainingCapacityAh = 39.0,
            lastUpdatedUptimeSec = 101.0,
            powerUpdatedUptimeSec = 101.0
        )
        hub.updateBMSTelemetry(bmsEnd, connected = true, atTimestampSec = 1_700_000_101.0, monotonicUptimeSec = 101.0)
        hub.ingestTelemetry(
            LiveRideTelemetryInput(
                snapshot = snap.copy(timestampMs = 1_700_000_101_000L),
                monotonicUptimeSec = 101.0,
                isStreaming = true
            )
        )

        assertEquals(1.0, hub.bmsConsumedAhDelta ?: -1.0, 1e-6)
        assertEquals(72.0, hub.bmsCrossCheckWh ?: -1.0, 1e-6)
        assertNotNull(hub.bmsCoulombCrossCheck)

        // Reset session clears coulomb-counter baselines
        hub.resetSession()
        assertNull(hub.bmsConsumedAhDelta)
        assertNull(hub.bmsCrossCheckWh)
        assertNull(hub.bmsCoulombCrossCheck)
    }
}
