// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.core.custom

import com.zyfzsi.ninebotdash.core.ble.VehicleBLETelemetry
import com.zyfzsi.ninebotdash.core.controller.ExternalControllerTelemetry
import com.zyfzsi.ninebotdash.core.controller.TelemetrySourceArbiter
import com.zyfzsi.ninebotdash.core.telemetry.DashboardBrand
import com.zyfzsi.ninebotdash.core.telemetry.TelemetrySnapshot
import com.zyfzsi.ninebotdash.core.telemetry.TelemetrySource
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class QAPhase1AlignmentTests {

    @Test
    fun makeRawGPSPairedSample_rejectsMissingOrNonFiniteRawGpsSpeed() {
        val missingGps = HallGPSSpeedCalibrator.makeRawGPSPairedSample(
            uptime = 100.0,
            rawHallSpeedKmh = 30.0,
            hallAgeSeconds = 0.05,
            rawGPSSpeedKmh = null,
            gpsLocked = true,
            gpsHorizontalAccuracy = 4.0,
            gpsSpeedAccuracy = 0.3,
            gpsAgeSeconds = 0.2,
            gpsSampleTimestamp = 1700000000.0
        )
        assertNull(missingGps)

        val nanGps = HallGPSSpeedCalibrator.makeRawGPSPairedSample(
            uptime = 100.0,
            rawHallSpeedKmh = 30.0,
            hallAgeSeconds = 0.05,
            rawGPSSpeedKmh = Double.NaN,
            gpsLocked = true,
            gpsHorizontalAccuracy = 4.0,
            gpsSpeedAccuracy = 0.3,
            gpsAgeSeconds = 0.2,
            gpsSampleTimestamp = 1700000000.0
        )
        assertNull(nanGps)

        val valid = HallGPSSpeedCalibrator.makeRawGPSPairedSample(
            uptime = 100.0,
            rawHallSpeedKmh = 30.0,
            hallAgeSeconds = 0.05,
            rawGPSSpeedKmh = 33.0,
            gpsLocked = true,
            gpsHorizontalAccuracy = 4.0,
            gpsSpeedAccuracy = 0.3,
            gpsAgeSeconds = 0.2,
            gpsSampleTimestamp = 1700000000.0
        )
        assertNotNull(valid)
        assertEquals(33.0, valid!!.gpsSpeedKmh, 1e-9)
        assertEquals(30.0, valid.rawHallSpeedKmh, 1e-9)
    }

    @Test
    fun rawHallHistory_interpolatesAndRespectsBleGapAndSkewLimits() {
        val cal = HallGPSSpeedCalibrator()
        cal.recordRawHallSpeed(uptime = 10.0, rawHallSpeedKmh = 20.0, hallAgeSeconds = 0.0)
        cal.recordRawHallSpeed(uptime = 10.4, rawHallSpeedKmh = 24.0, hallAgeSeconds = 0.0)

        val interp = cal.alignedRawHallSpeed(atTargetUptime = 10.2)
        assertNotNull(interp)
        assertEquals(HallGPSSpeedCalibrator.AlignmentMode.INTERPOLATED, interp!!.mode)
        assertEquals(22.0, interp.alignedRawHallSpeedKmh, 1e-6)

        // Gap > 0.8s should NOT interpolate across missing BLE ticks
        val calGap = HallGPSSpeedCalibrator()
        calGap.recordRawHallSpeed(uptime = 10.0, rawHallSpeedKmh = 20.0, hallAgeSeconds = 0.0)
        calGap.recordRawHallSpeed(uptime = 12.0, rawHallSpeedKmh = 40.0, hallAgeSeconds = 0.0)
        assertNull(calGap.alignedRawHallSpeed(atTargetUptime = 11.0))

        // Endpoint within skew (0.2s <= 0.35s)
        val nearBefore = calGap.alignedRawHallSpeed(atTargetUptime = 9.8)
        assertNotNull(nearBefore)
        assertEquals(HallGPSSpeedCalibrator.AlignmentMode.NEAREST_WITHIN_SKEW, nearBefore!!.mode)
        assertEquals(20.0, nearBefore.alignedRawHallSpeedKmh, 1e-6)
    }

    @Test
    fun strictVehicleBLEHallExtraction_rejectsNonVehicleBleAndDisconnectedAndStale() {
        val baseSnap = TelemetrySnapshot(speedKmh = 30.0, hasGPSFix = true)
        val bleTel = VehicleBLETelemetry(
            speedKmh = 28.0,
            lastSpeedUpdatedUptimeSec = 100.0
        )
        val arbBle = TelemetrySourceArbiter.merge(
            baseGpsSnapshot = baseSnap,
            nowUptimeSec = 100.2,
            preferNinebotBLE = true,
            ninebotConnected = true,
            ninebotTelemetry = bleTel,
            ninebotSpeedHz = 10.0,
            controllerEnabled = false,
            useControllerSpeed = false,
            controllerConnected = false,
            controllerTelemetry = ExternalControllerTelemetry(),
            controllerSpeedHz = 0.0,
            speedHistory = mutableListOf(),
            lastHistoryUptimeSec = 0.0
        )
        val strict = HallGPSSpeedCalibrator.extractStrictVehicleBLEHallSample(
            arbiterResult = arbBle,
            ninebotConnected = true
        )
        assertNotNull(strict)
        assertEquals(28.0, strict!!.rawHallSpeedKmh, 1e-9)
        assertEquals(0.2, strict.hallAgeSeconds!!, 1e-6)

        // Disconnected must return null
        assertNull(
            HallGPSSpeedCalibrator.extractStrictVehicleBLEHallSample(
                arbiterResult = arbBle,
                ninebotConnected = false
            )
        )

        // GPS fallback (preferNinebotBLE = false) must return null
        val arbGps = TelemetrySourceArbiter.merge(
            baseGpsSnapshot = baseSnap,
            nowUptimeSec = 100.2,
            preferNinebotBLE = false,
            ninebotConnected = true,
            ninebotTelemetry = bleTel,
            ninebotSpeedHz = 10.0,
            controllerEnabled = false,
            useControllerSpeed = false,
            controllerConnected = false,
            controllerTelemetry = ExternalControllerTelemetry(),
            controllerSpeedHz = 0.0,
            speedHistory = mutableListOf(),
            lastHistoryUptimeSec = 0.0
        )
        assertEquals(TelemetrySource.GPS_IMU, arbGps.snapshot.telemetrySource)
        assertNull(
            HallGPSSpeedCalibrator.extractStrictVehicleBLEHallSample(
                arbiterResult = arbGps,
                ninebotConnected = true
            )
        )

        // resetSamplingSession clears history and window
        val cal = HallGPSSpeedCalibrator()
        cal.recordRawHallSpeed(uptime = 10.0, rawHallSpeedKmh = 25.0, hallAgeSeconds = 0.0)
        assertEquals(1, cal.diagnostics.hallHistoryCount)
        cal.resetSamplingSession()
        assertEquals(0, cal.diagnostics.hallHistoryCount)
        assertEquals(0, cal.diagnostics.acceptedWindowCount)
    }

    @Test
    fun splitAuthoritativeAndDisplaySpeed_preservesAuthoritativeAndAppliesLeadOnlyToDisplay() {
        val snap = TelemetrySnapshot(
            speedKmh = 35.0,
            maxSpeedKmh = 35.0,
            telemetrySource = TelemetrySource.VEHICLE_BLE
        )
        val split = HallGPSSpeedCalibrator.splitAuthoritativeAndDisplaySpeed(snap, ninebotLeadDeltaKmh = 2.5)
        assertEquals(35.0, split.authoritativeSpeedKmh, 1e-9)
        assertEquals(37.5, split.displaySpeedKmh, 1e-9)

        // Non-vehicleBLE source never applies Hall lead delta
        val gpsSnap = snap.copy(telemetrySource = TelemetrySource.GPS_IMU)
        val splitGps = HallGPSSpeedCalibrator.splitAuthoritativeAndDisplaySpeed(gpsSnap, ninebotLeadDeltaKmh = 2.5)
        assertEquals(35.0, splitGps.displaySpeedKmh, 1e-9)

        // NaN lead delta safely treated as 0
        val splitNan = HallGPSSpeedCalibrator.splitAuthoritativeAndDisplaySpeed(snap, ninebotLeadDeltaKmh = Double.NaN)
        assertEquals(35.0, splitNan.displaySpeedKmh, 1e-9)
    }

    @Test
    fun dashboardTargetIPPolicy_strictIPv4AndZeehoEmptyHandling() {
        assertTrue(
            DashboardTargetIPPolicy.validateInput("192.168.1.1", DashboardBrand.NINEBOT, "192.168.1.1")
                is DashboardTargetIPValidationResult.Valid
        )
        assertTrue(
            DashboardTargetIPPolicy.validateInput("", DashboardBrand.NINEBOT, "192.168.1.1")
                is DashboardTargetIPValidationResult.EmptyRequiresDefault
        )
        assertTrue(
            DashboardTargetIPPolicy.validateInput("192.168.01.1", DashboardBrand.NINEBOT, "192.168.1.1")
                is DashboardTargetIPValidationResult.Invalid
        )
        assertTrue(
            DashboardTargetIPPolicy.validateInput("192.168.1.256", DashboardBrand.NINEBOT, "192.168.1.1")
                is DashboardTargetIPValidationResult.Invalid
        )
        assertTrue(
            DashboardTargetIPPolicy.validateInput("192.168.1", DashboardBrand.NINEBOT, "192.168.1.1")
                is DashboardTargetIPValidationResult.Invalid
        )

        // Zeeho allows empty string (auto-discover)
        val zeehoEmpty = DashboardTargetIPPolicy.validateInput("   ", DashboardBrand.ZEEHO, "")
        assertTrue(zeehoEmpty is DashboardTargetIPValidationResult.Valid)
        assertEquals("", (zeehoEmpty as DashboardTargetIPValidationResult.Valid).normalizedIP)

        // Sanitize persisted invalid IP falls back to default
        assertEquals(
            "192.168.1.1",
            DashboardTargetIPPolicy.sanitizePersistedIP("bad.ip", DashboardBrand.NINEBOT, "192.168.1.1")
        )
        assertEquals(
            "",
            DashboardTargetIPPolicy.sanitizePersistedIP("", DashboardBrand.ZEEHO, "")
        )
    }

    @Test
    fun hallLeadCompensationModel_defaultOffAndStrategiesAndDegradation() {
        val baseInput = HallLeadCompensationModel.Input(
            rawHallSpeedKmh = 30.0,
            multiplier = 1.0,
            nowUptime = 10.0,
            trustedHallEffectiveUptime = 9.8,
            currentLongitudinalG = 0.25,
            bumpIntensity = 0.0,
            enabled = true,
            imuAvailable = true,
            imuFresh = true,
            isStationaryLocked = false,
            historySamples = listOf(
                HallLeadCompensationModel.HistoricalAccelSample(uptime = 9.8, forwardAccelMps2 = 2.5),
                HallLeadCompensationModel.HistoricalAccelSample(uptime = 10.0, forwardAccelMps2 = 2.5)
            )
        )

        // Disabled input degrades to zero
        val offOut = HallLeadCompensationModel.evaluate(
            input = baseInput.copy(enabled = false),
            strategy = HallLeadCompensationModel.Strategy.HYBRID_HISTORY_AND_FUTURE
        )
        assertEquals(0.0, offOut.totalDeltaKmh, 1e-9)
        assertEquals(30.0, offOut.displaySpeedKmh, 1e-9)
        assertTrue(offOut.degradationReasons.contains(HallLeadCompensationModel.DegradationReason.DISABLED))

        // Strategy B: historical integral only
        val stratB = HallLeadCompensationModel.evaluate(
            input = baseInput,
            strategy = HallLeadCompensationModel.Strategy.HISTORICAL_INTEGRAL_ONLY
        )
        assertTrue("Expected positive history delta for Strategy B", stratB.historyDeltaKmh > 0.5)
        assertEquals(0.0, stratB.futureDeltaKmh, 1e-9)

        // Strategy C: hybrid history + explicit future window
        val stratC = HallLeadCompensationModel.evaluate(
            input = baseInput,
            strategy = HallLeadCompensationModel.Strategy.HYBRID_HISTORY_AND_FUTURE,
            futurePolicy = HallLeadCompensationModel.FutureWindowPolicy.ExplicitFutureWindow(0.15)
        )
        assertTrue("Expected Strategy C totalDelta > Strategy B totalDelta", stratC.totalDeltaKmh > stratB.totalDeltaKmh)

        // Stale IMU degrades cleanly to zero
        val staleImu = HallLeadCompensationModel.evaluate(
            input = baseInput.copy(imuFresh = false),
            strategy = HallLeadCompensationModel.Strategy.FIXED_EXTRAPOLATION
        )
        assertEquals(0.0, staleImu.totalDeltaKmh, 1e-9)
        assertTrue(
            staleImu.degradationReasons.contains(HallLeadCompensationModel.DegradationReason.IMU_UNAVAILABLE_OR_STALE)
        )
    }

    @Test
    fun castStartupDiagnostics_milestonesAndPremultipliedWhiteCompositing() {
        val diag = CastStartupDiagnostics()
        diag.beginSession("5寸", uptime = 100.0)
        assertTrue(diag.needsFirstFrameProbe)

        diag.recordRender(uptime = 100.05, renderMs = 6.2, spriteCacheEntries = 14)

        // Fully transparent pixels composited over white should be 0% non-white
        val transparentRatio = CastStartupDiagnostics.computeNonWhitePixelRatio(
            width = 160,
            height = 100,
            premultiplied = true
        ) { _, _ -> 0x00000000 }
        assertEquals(0.0, transparentRatio!!, 1e-9)

        // Half-opaque black premultiplied (a=128, rgb=0) over white -> ~127 (< 245) => 100% non-white
        val halfBlackPremul = CastStartupDiagnostics.computeNonWhitePixelRatio(
            width = 160,
            height = 100,
            premultiplied = true
        ) { _, _ -> 0x80000000.toInt() }
        assertEquals(1.0, halfBlackPremul!!, 1e-9)

        // Non-premultiplied half-opaque white (a=128, rgb=255) over white -> 255 => 0% non-white
        val halfWhiteNonPremul = CastStartupDiagnostics.computeNonWhitePixelRatio(
            width = 160,
            height = 100,
            premultiplied = false
        ) { _, _ -> 0x80FFFFFF.toInt() }
        assertEquals(0.0, halfWhiteNonPremul!!, 1e-9)

        diag.recordFirstFrameNonWhiteRatio(0.42)
        assertFalse(diag.needsFirstFrameProbe)

        val hbLine = diag.recordHeartbeatReply(100.12)
        assertNotNull(hbLine)
        assertTrue(hbLine!!.contains("[CAST-DIAG]"))
        assertTrue(hbLine.contains("nonWhite=42%"))

        val idrLine = diag.recordFrameSent(isKeyframe = true, uptime = 100.20)
        assertNotNull(idrLine)
        assertTrue(idrLine!!.contains("postHbIdr=+200ms"))
    }
}
