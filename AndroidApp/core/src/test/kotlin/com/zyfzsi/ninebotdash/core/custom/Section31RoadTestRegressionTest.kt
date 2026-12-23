// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.core.custom

import com.zyfzsi.ninebotdash.core.battery.BatteryChemistry
import com.zyfzsi.ninebotdash.core.bms.BMSChecksum
import com.zyfzsi.ninebotdash.core.bms.BMSTelemetry
import com.zyfzsi.ninebotdash.core.bms.YanyangBMSDriver
import com.zyfzsi.ninebotdash.core.navigation.BackgroundGPSStallReason
import com.zyfzsi.ninebotdash.core.navigation.BackgroundGPSWatchdogState
import com.zyfzsi.ninebotdash.core.navigation.NavigationHUDState
import com.zyfzsi.ninebotdash.core.navigation.NavigationStatus
import com.zyfzsi.ninebotdash.core.navigation.NavigationTravelMode
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * §31 Build 40 real-device road test regression tests in `:core`:
 * 1. `BackgroundGPSWatchdogState` 3-tier GPS freshness watchdog.
 * 2. `YanyangBMSDriver` reg 75 `batteryType` -> `BMSTelemetry.batteryChemistry` + `clearLiveReadings()`.
 * 3. `GlobalNavigationEnergyOverlay` `[NAV]` unavailable diagnostic logging & 15s rate limiting.
 */
class Section31RoadTestRegressionTest {

    private fun buildYanyangPackReply(cellCount: Int, batteryType: Int, packMv: Long = 54750L, dischargeCentiA: Int = 500): ByteArray {
        val payload = ByteArray(12)
        payload[0] = (cellCount and 0xFF).toByte()
        payload[1] = (batteryType and 0xFF).toByte()
        // UInt32 LE pack voltage in mV
        payload[2] = (packMv and 0xFF).toByte()
        payload[3] = ((packMv ushr 8) and 0xFF).toByte()
        payload[4] = ((packMv ushr 16) and 0xFF).toByte()
        payload[5] = ((packMv ushr 24) and 0xFF).toByte()
        // Int32 LE discharge-positive current in 0.01A
        payload[6] = (dischargeCentiA and 0xFF).toByte()
        payload[7] = ((dischargeCentiA ushr 8) and 0xFF).toByte()
        payload[8] = ((dischargeCentiA ushr 16) and 0xFF).toByte()
        payload[9] = ((dischargeCentiA ushr 24) and 0xFF).toByte()

        val frame = ByteArray(3 + payload.size + 2)
        frame[0] = 0x01
        frame[1] = 0x03
        frame[2] = payload.size.toByte()
        System.arraycopy(payload, 0, frame, 3, payload.size)
        val crc = BMSChecksum.crc16Modbus(frame, 0, frame.size - 2)
        frame[frame.size - 2] = (crc and 0xFF).toByte()
        frame[frame.size - 1] = ((crc ushr 8) and 0xFF).toByte()
        return frame
    }

    @Test
    fun yanyangReg75MapsBatteryChemistryAndClearLiveReadingsResetsIt() {
        val driver = YanyangBMSDriver()
        driver.initialHandshakeFrames()

        // batteryType == 0 -> TERNARY_LITHIUM (15S ternary)
        val (telTernary, res0) = driver.ingestNotification(
            chunk = buildYanyangPackReply(cellCount = 15, batteryType = 0),
            telemetry = BMSTelemetry(),
            nowWallMs = 1_760_000_000_000L,
            uptimeSec = 100.0
        )
        assertEquals(1, res0.validFrames)
        assertEquals(15, telTernary.cellCount)
        assertEquals(BatteryChemistry.TERNARY_LITHIUM, telTernary.batteryChemistry)

        // batteryType == 1 -> LFP (15S LFP)
        val (telLfp, res1) = driver.ingestNotification(
            chunk = buildYanyangPackReply(cellCount = 15, batteryType = 1, packMv = 48000L),
            telemetry = telTernary,
            nowWallMs = 1_760_000_001_000L,
            uptimeSec = 101.0
        )
        assertEquals(1, res1.validFrames)
        assertEquals(BatteryChemistry.LFP, telLfp.batteryChemistry)

        // Unknown batteryType == 2 -> null (never guesses)
        val (telUnknown, _) = driver.ingestNotification(
            chunk = buildYanyangPackReply(cellCount = 15, batteryType = 2),
            telemetry = telLfp,
            nowWallMs = 1_760_000_002_000L,
            uptimeSec = 102.0
        )
        assertNull(telUnknown.batteryChemistry)

        // clearLiveReadings() must clear batteryChemistry
        val cleared = telTernary.clearLiveReadings()
        assertNull(cleared.batteryChemistry)
        assertNull(cleared.cellCount)
    }

    @Test
    fun navigationEnergyOverlayDiagnosticLogRateLimitsAndFiresImmediatelyOnReasonChange() {
        val prevEnabled = GlobalNavigationEnergyOverlay.isEnabled
        val prevBaseline = GlobalNavigationEnergyOverlay.cachedBaseline
        val prevLogger = GlobalNavigationEnergyOverlay.onDiagnosticLog
        val logs = ArrayList<String>()
        try {
            GlobalNavigationEnergyOverlay.isEnabled = true
            GlobalNavigationEnergyOverlay.cachedBaseline = HistoricalEnergyBaseline()
            GlobalNavigationEnergyOverlay.beginNavigationSession(
                sessionID = 42L,
                destinationName = "测试目的地",
                initialTotalDistanceMeters = 12_000.0
            )
            GlobalNavigationEnergyOverlay.onDiagnosticLog = { msg -> logs.add(msg) }

            val state = NavigationEnergyOverlayState()
            val nav = NavigationHUDState(
                status = NavigationStatus.NAVIGATING,
                travelMode = NavigationTravelMode.ELECTROBIKE,
                destinationName = "测试目的地",
                remainingDistanceMeters = 10_000.0,
                remainingDurationSeconds = 1_200.0,
                routeProgress = 0.17
            )
            val noBattery = LiveBatteryEnergyInput(bmsConnected = false, bmsIsFresh = false)
            val emptyEnergy = LiveEnergyConsumptionInput(rollingWindowKm = 0.0)

            // 1. First unavailable evaluation logs immediately
            val p1 = state.evaluatePrediction(nav, noBattery, emptyEnergy, monotonicUptime = 100.0)
            assertNotNull(p1)
            assertFalse(p1!!.isAvailable)
            assertEquals(1, logs.size)
            assertTrue(logs[0].contains("unavailableReason=no_battery_telemetry"))
            assertTrue(logs[0].contains("bmsConnected=false"))

            // 2. Same reason within 15s is suppressed
            state.evaluatePrediction(nav, noBattery, emptyEnergy, monotonicUptime = 110.0)
            assertEquals(1, logs.size)

            // 3. Same reason after >= 15s emits again
            state.evaluatePrediction(nav, noBattery, emptyEnergy, monotonicUptime = 115.5)
            assertEquals(2, logs.size)

            // 4. Reason change (no_battery_telemetry -> missing_battery_capacity) emits immediately within 15s
            val missingCap = LiveBatteryEnergyInput(
                bmsConnected = true,
                bmsIsFresh = true,
                bmsSocPercent = 80,
                bmsRemainingAh = null,
                bmsDesignAh = null,
                bmsNominalVoltageV = null
            )
            state.evaluatePrediction(nav, missingCap, emptyEnergy, monotonicUptime = 118.0)
            assertEquals(3, logs.size)
            assertTrue(logs[2].contains("unavailableReason=missing_battery_capacity"))
            assertTrue(logs[2].contains("bmsConnected=true"))

            // 5. Transition to available clears lastDiagReason so returning to unavailable logs immediately
            val validBattery = LiveBatteryEnergyInput(
                bmsConnected = true,
                bmsIsFresh = true,
                bmsSocPercent = 80,
                bmsRemainingAh = 32.0,
                bmsDesignAh = 40.0,
                bmsNominalVoltageV = 54.75
            )
            val validEnergy = LiveEnergyConsumptionInput(rollingWhPerKm = 30.0, rollingWindowKm = 2.0)
            val pAvail = state.evaluatePrediction(nav, validBattery, validEnergy, monotonicUptime = 120.0)
            assertNotNull(pAvail)
            assertTrue(pAvail!!.isAvailable)
            assertEquals(3, logs.size)

            // Returning to same missing_battery_capacity reason at t=122 (only 4s after t=118) emits immediately
            state.evaluatePrediction(nav, missingCap, emptyEnergy, monotonicUptime = 122.0)
            assertEquals(4, logs.size)
        } finally {
            GlobalNavigationEnergyOverlay.onDiagnosticLog = prevLogger
            GlobalNavigationEnergyOverlay.isEnabled = prevEnabled
            GlobalNavigationEnergyOverlay.cachedBaseline = prevBaseline
            GlobalNavigationEnergyOverlay.endNavigationSession()
        }
    }

    @Test
    fun backgroundGpsWatchdogDetectsThreeTiersAndRespectsStationaryAndCooldown() {
        val wd = BackgroundGPSWatchdogState(
            stallThresholdSec = 15.0,
            movingSustainSec = 10.0,
            restartCooldownSec = 30.0,
            diagnosticLogCooldownSec = 15.0
        )
        wd.reset(atNow = 100.0)

        // Stationary stops never trigger restart even with no callbacks for 60s
        val stationaryDecision = wd.evaluate(
            atNow = 160.0,
            backgroundLocationEnabled = true,
            isLocationUpdating = true,
            isNavigationActive = true,
            isVehicleMoving = false
        )
        assertFalse(stationaryDecision.shouldRestartLocation)
        assertNull(stationaryDecision.stallReason)

        // Active navigation + moving + continuous acc=50m (valid <=65m, NOT nav-usable <=35m)
        wd.reset(atNow = 200.0)
        wd.recordLocationCallback(receivedAtUptime = 216.0, accuracyMeters = 50.0, fixAgeSeconds = 1.0)
        // First tick past stallThresholdSec starts movingWithoutNavFixSinceUptime at 216.0
        val dStart = wd.evaluate(
            atNow = 216.0,
            backgroundLocationEnabled = true,
            isLocationUpdating = true,
            isNavigationActive = true,
            isVehicleMoving = true
        )
        assertFalse(dStart.shouldRestartLocation)

        // After movingSustainSec (10s -> 226.0) with another 50m callback -> restarts with DEGRADED_ACCURACY_FOR_NAV
        wd.recordLocationCallback(receivedAtUptime = 225.0, accuracyMeters = 50.0, fixAgeSeconds = 1.0)
        val dRestart = wd.evaluate(
            atNow = 226.0,
            backgroundLocationEnabled = true,
            isLocationUpdating = true,
            isNavigationActive = true,
            isVehicleMoving = true
        )
        assertTrue(dRestart.shouldRestartLocation)
        assertEquals(BackgroundGPSStallReason.DEGRADED_ACCURACY_FOR_NAV, dRestart.stallReason)
        assertNotNull(dRestart.diagnosticLog)

        // Cooldown (30s): at t=242 (16s after restart, >15s diag cooldown & >=10s sustain) -> logs without restarting
        wd.recordLocationCallback(receivedAtUptime = 241.0, accuracyMeters = 50.0, fixAgeSeconds = 1.0)
        val dCooldownLog = wd.evaluate(
            atNow = 242.0,
            backgroundLocationEnabled = true,
            isLocationUpdating = true,
            isNavigationActive = true,
            isVehicleMoving = true
        )
        assertFalse(dCooldownLog.shouldRestartLocation)
        assertEquals(BackgroundGPSStallReason.DEGRADED_ACCURACY_FOR_NAV, dCooldownLog.stallReason)
        assertNotNull(dCooldownLog.diagnosticLog)

        // Stale fixAge > 5s even with good accuracy (15m) -> STALE_FIX_AGE_FOR_NAV
        val wdStale = BackgroundGPSWatchdogState()
        wdStale.reset(atNow = 300.0)
        wdStale.recordLocationCallback(receivedAtUptime = 316.0, accuracyMeters = 15.0, fixAgeSeconds = 8.0)
        wdStale.evaluate(316.0, true, true, true, true)
        wdStale.recordLocationCallback(receivedAtUptime = 325.0, accuracyMeters = 15.0, fixAgeSeconds = 8.0)
        val dStale = wdStale.evaluate(326.0, true, true, true, true)
        assertTrue(dStale.shouldRestartLocation)
        assertEquals(BackgroundGPSStallReason.STALE_FIX_AGE_FOR_NAV, dStale.stallReason)

        // Invalid accuracy > 65m -> INVALID_ACCURACY_OVER_65M
        val wdInvalid = BackgroundGPSWatchdogState()
        wdInvalid.reset(atNow = 400.0)
        wdInvalid.recordLocationCallback(receivedAtUptime = 416.0, accuracyMeters = 85.0, fixAgeSeconds = 1.0)
        wdInvalid.evaluate(416.0, true, true, true, true)
        wdInvalid.recordLocationCallback(receivedAtUptime = 425.0, accuracyMeters = 85.0, fixAgeSeconds = 1.0)
        val dInvalid = wdInvalid.evaluate(426.0, true, true, true, true)
        assertTrue(dInvalid.shouldRestartLocation)
        assertEquals(BackgroundGPSStallReason.INVALID_ACCURACY_OVER_65M, dInvalid.stallReason)

        // Mode 2: Non-navigation background projection while moving -> NO_SYSTEM_CALLBACK
        val wdBg = BackgroundGPSWatchdogState()
        wdBg.reset(atNow = 500.0)
        val dBg = wdBg.evaluate(
            atNow = 520.0,
            backgroundLocationEnabled = true,
            isLocationUpdating = true,
            isNavigationActive = false,
            isVehicleMoving = true
        )
        assertTrue(dBg.shouldRestartLocation)
        assertEquals(BackgroundGPSStallReason.NO_SYSTEM_CALLBACK, dBg.stallReason)
    }
}
