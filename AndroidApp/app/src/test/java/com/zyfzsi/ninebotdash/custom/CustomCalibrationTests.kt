// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.custom

import com.zyfzsi.ninebotdash.core.ble.NinebotBLECredentials
import com.zyfzsi.ninebotdash.core.ble.NinebotBLEProtocolKind
import com.zyfzsi.ninebotdash.core.ble.VehicleBLETelemetry
import com.zyfzsi.ninebotdash.core.controller.ExternalControllerTelemetry
import com.zyfzsi.ninebotdash.core.controller.TelemetrySourceArbiter
import com.zyfzsi.ninebotdash.core.custom.HallGPSSpeedCalibrator
import com.zyfzsi.ninebotdash.core.telemetry.TelemetrySnapshot
import com.zyfzsi.ninebotdash.renderer.DashColor
import com.zyfzsi.ninebotdash.renderer.DashScreenProfile
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class CustomCalibrationTests {

    @Test
    fun clampMultiplierBoundsAndRounding() {
        assertEquals(0.750, HallGPSSpeedCalibrator.clampMultiplier(0.50), 1e-6)
        assertEquals(1.250, HallGPSSpeedCalibrator.clampMultiplier(1.80), 1e-6)
        assertEquals(0.925, HallGPSSpeedCalibrator.clampMultiplier(0.9254), 1e-6)
        assertEquals(1.000, HallGPSSpeedCalibrator.clampMultiplier(Double.NaN), 1e-6)
    }

    @Test
    fun steadyCruiseGeneratesCalibrationSuggestion() {
        val calibrator = HallGPSSpeedCalibrator()
        var suggestion: HallGPSSpeedCalibrator.CalibrationSuggestion? = null
        // 原始霍尔 50 km/h，GPS 实测 45 km/h -> 推荐倍率 0.900
        for (i in 0..10) {
            suggestion = calibrator.ingest(
                sample = HallGPSSpeedCalibrator.PairedSample(
                    uptime = 10.0 + i * 1.0,
                    rawHallSpeedKmh = 50.0,
                    hallAgeSeconds = 0.1,
                    gpsSpeedKmh = 45.0,
                    gpsLocked = true,
                    gpsHorizontalAccuracy = 4.0,
                    gpsAgeSeconds = 0.2,
                    longitudinalG = 0.01
                ),
                currentMultiplier = 1.0
            )
            if (suggestion != null) break
        }
        assertNotNull("Expected steady cruise calibration suggestion", suggestion)
        assertEquals(0.900, suggestion!!.suggestedMultiplier, 1e-3)
        assertEquals("0.900", suggestion.formattedSuggestedMultiplier)
    }

    @Test
    fun arbiterAppliesNinebotSpeedMultiplierAndLeadDelta() {
        val base = TelemetrySnapshot(speedKmh = 40.0)
        val ble = VehicleBLETelemetry(
            speedKmh = 50.0,
            tripMaxSpeedKmh = 60.0,
            tripAvgSpeedKmh = 30.0,
            lastSpeedUpdatedUptimeSec = 100.0
        )
        val history = mutableListOf<Double>()
        val result = TelemetrySourceArbiter.merge(
            baseGpsSnapshot = base,
            nowUptimeSec = 100.2,
            preferNinebotBLE = true,
            ninebotConnected = true,
            ninebotTelemetry = ble,
            ninebotSpeedHz = 10.0,
            controllerEnabled = false,
            useControllerSpeed = false,
            controllerConnected = false,
            controllerTelemetry = ExternalControllerTelemetry(),
            controllerSpeedHz = 0.0,
            ninebotSpeedMultiplier = 0.920,
            ninebotSpeedLeadDeltaKmh = 1.5,
            speedHistory = history,
            lastHistoryUptimeSec = 0.0
        )
        // 50.0 * 0.920 + 1.5 = 47.5
        assertEquals(47.5, result.snapshot.speedKmh, 1e-6)
        assertEquals(50.0, result.rawDirectSpeedForDiag!!, 1e-6)
        assertEquals(47.5, result.compensatedDirectSpeedForDiag!!, 1e-6)
        assertEquals(55.2, result.snapshot.maxSpeedKmh, 1e-6)
        assertEquals(27.6, result.snapshot.avgSpeedKmh, 1e-6)
        assertNull(result.sourceSwitchReason?.takeIf { it.isEmpty() })
    }

    @Test
    fun manualOfflineBareHexUsesV2WhileStructuredUsesShortFrame() {
        val bareHex = "0123456789abcdef0123456789abcdef"
        val bareCreds = NinebotBLECredentials.manualOffline(
            sn = "N4GSA2401A0001",
            bleKeyHex = bareHex,
            preferShortFrame = false
        )
        assertEquals(NinebotBLEProtocolKind.V2_AUTH, bareCreds.protocolKind)

        val structuredCreds = NinebotBLECredentials.manualOffline(
            sn = "N4GSA2401A0001",
            bleKeyHex = bareHex,
            preferShortFrame = true
        )
        assertEquals(NinebotBLEProtocolKind.SHORT_FRAME_AUTH, structuredCreds.protocolKind)
    }

    @Test
    fun lightAppearanceMapperInvertsNeutralsAndPreservesAccentHue() {
        val blackBg = LightAppearanceColorMapper.mapColor(
            DashColor(0.0, 0.0, 0.0, 1.0),
            LightAppearanceColorMapper.Role.SURFACE
        )
        assertTrue("Pure black backdrop should become crisp white", blackBg.r > 245.0 && blackBg.g > 245.0 && blackBg.b > 245.0)

        val whiteFg = LightAppearanceColorMapper.mapColor(
            DashColor(255.0, 255.0, 255.0, 1.0),
            LightAppearanceColorMapper.Role.FOREGROUND
        )
        assertTrue("Pure white foreground should become dark charcoal", whiteFg.r < 40.0 && whiteFg.g < 40.0 && whiteFg.b < 40.0)

        val redAccent = LightAppearanceColorMapper.mapColor(
            DashColor(240.0, 40.0, 40.0, 1.0),
            LightAppearanceColorMapper.Role.FOREGROUND
        )
        assertTrue("Red accent should preserve dominant red hue", redAccent.r > redAccent.g * 2.0 && redAccent.r > redAccent.b * 2.0)
    }

    @Test
    fun powerWaveformThrottlesCapsAt60AndResetsAfter4sStale() {
        val fx = PowerWaveformOverlayState()

        // 4 Hz throttling: 0.00 accepted, 0.10 & 0.20 ignored, 0.25 accepted
        assertEquals(1, fx.ingest(powerWatts = 800.0, atTimestampSec = 10.00).size)
        assertEquals(1, fx.ingest(powerWatts = 900.0, atTimestampSec = 10.10).size)
        assertEquals(1, fx.ingest(powerWatts = 950.0, atTimestampSec = 10.20).size)
        assertEquals(2, fx.ingest(powerWatts = 1000.0, atTimestampSec = 10.25).size)

        // Cap at 60 rolling samples (~15 s @ 4 Hz)
        var t = 10.50
        for (i in 0 until 80) {
            fx.ingest(powerWatts = 500.0 + i * 10.0, atTimestampSec = t)
            t += 0.25
        }
        assertEquals(PowerWaveformOverlayState.MAX_SAMPLES, fx.sampleCount)

        // Missing power for < 4.0 s preserves samples; >= 4.0 s clears history
        assertEquals(PowerWaveformOverlayState.MAX_SAMPLES, fx.ingest(powerWatts = null, atTimestampSec = t + 3.0).size)
        assertEquals(0, fx.ingest(powerWatts = null, atTimestampSec = t + 4.0).size)
        assertEquals(0, fx.sampleCount)

        // Responsive card rect on 848x480 5" screen matches 604,282,230,100
        val rect = PowerWaveformOverlayState.cardRect(DashScreenProfile.FIVE_INCH)
        assertEquals(604.0, rect.x, 1e-6)
        assertEquals(282.0, rect.y, 1e-6)
        assertEquals(230.0, rect.width, 1e-6)
        assertEquals(100.0, rect.height, 1e-6)
    }
}
