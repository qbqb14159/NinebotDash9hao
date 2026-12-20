// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.custom

import com.zyfzsi.ninebotdash.core.ble.VehicleBLETelemetry
import com.zyfzsi.ninebotdash.core.telemetry.TelemetrySnapshot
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
import com.zyfzsi.ninebotdash.sensor.AndroidLocationMotionProvider
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class QAPhase1AppAlignmentTests {

    @Test
    fun qaF103_brightBackdropNeutralGradientStopsMappedMonotonicallyToDarkRange() {
        val brightBackdrop = LocalBackdropStats(
            meanLuma = 0.88,
            minLuma = 0.82,
            maxLuma = 0.94,
            sampleCount = 9
        )
        val neutralStops = listOf(
            DashColor(242.0, 245.0, 247.0, 1.0),
            DashColor(178.0, 181.0, 184.0, 0.85),
            DashColor(115.0, 117.0, 120.0, 0.60)
        )
        val (resolved, _) = LightAppearanceColorMapper.resolveGradientTextOverBackdrop(
            colors = neutralStops,
            glowColor = DashColor(255.0, 255.0, 255.0, 0.8),
            backdrop = brightBackdrop
        )
        assertEquals(3, resolved.size)
        // Alpha preserved verbatim
        assertEquals(1.0, resolved[0].a, 1e-6)
        assertEquals(0.85, resolved[1].a, 1e-6)
        assertEquals(0.60, resolved[2].a, 1e-6)
        // All neutral stops mapped into high-contrast dark range [0.06, 0.28] and retain gradation
        val lums = resolved.map { (0.299 * it.r + 0.587 * it.g + 0.114 * it.b) / 255.0 }
        for (l in lums) {
            assertTrue("Expected luminance in [0.05, 0.30], got $l", l in 0.05..0.30)
        }
        assertTrue("Expected distinct gradation preserved", lums[0] > lums[1] && lums[1] > lums[2])
    }

    @Test
    fun theme01_proxySamplesLocalBackdropOnlyAfterImageBackdropDrawn() {
        val fakeBase = FakeSamplingCanvas(
            backdropToReturn = LocalBackdropStats(
                meanLuma = 0.12,
                minLuma = 0.08,
                maxLuma = 0.18,
                sampleCount = 9
            )
        )
        val proxy = LightAppearanceDashCanvasProxy(fakeBase)

        // Before any image backdrop is drawn, text uses light-mode mapping (white -> dark)
        proxy.drawText(
            text = "88",
            x = 100.0,
            y = 100.0,
            size = 40.0,
            weight = DashFontWeight.BOLD,
            color = DashColor(255.0, 255.0, 255.0, 1.0),
            align = DashTextAlign.CENTER
        )
        assertEquals(0, fakeBase.sampleCalls)
        val firstColor = fakeBase.drawnTextColors.last()
        assertTrue("Expected white mapped to dark ink on light canvas", firstColor.r < 64.0)

        // Draw an image backdrop -> activates local luminance sampling
        proxy.drawImage(
            name = "wallpaper",
            cx = 424.0,
            cy = 240.0,
            width = 848.0,
            height = 480.0
        )
        proxy.drawText(
            text = "88",
            x = 100.0,
            y = 100.0,
            size = 40.0,
            weight = DashFontWeight.BOLD,
            color = DashColor(255.0, 255.0, 255.0, 1.0),
            align = DashTextAlign.CENTER
        )
        assertEquals(1, fakeBase.sampleCalls)
        val secondColor = fakeBase.drawnTextColors.last()
        // Over dark image backdrop (lum=0.12), white text stays bright!
        assertTrue("Expected white text preserved over dark image backdrop", secondColor.r > 215.0)
    }

    @Test
    fun qaF102_liveTelemetrySchedulerForcesZeroLeadDeltaInStatsPath() {
        val hub = CustomRideSessionHub()
        val scheduler = LiveTelemetryScheduler(sessionHub = hub)
        val result = scheduler.sampleAndIngest(
            LiveTelemetryScheduler.RawSampleInput(
                baseGpsSnapshot = TelemetrySnapshot(speedKmh = 0.0, hasGPSFix = true),
                monotonicUptimeSec = 100.0,
                wallTimestampSec = 1700000000.0,
                isDemoMode = false,
                isStreaming = true,
                preferNinebotBLE = true,
                ninebotConnected = true,
                ninebotTelemetry = VehicleBLETelemetry(
                    speedKmh = 30.0,
                    lastSpeedUpdatedUptimeSec = 99.95
                ),
                ninebotSpeedMultiplier = 1.0,
                ninebotSpeedLeadDeltaKmh = 4.5, // Must be ignored (QA-F1-02)
                gpsSpeedValid = true,
                gpsAgeSeconds = 0.1
            )
        )
        assertNotNull(result)
        assertEquals(30.0, result!!.arbitrated.snapshot.speedKmh, 1e-6)
        assertEquals(30.0, result.arbitrated.snapshot.maxSpeedKmh, 1e-6)
    }

    @Test
    fun buildLiveCalibrationSample_rejectsMissingRawGpsSpeed() {
        val baseSnap = TelemetrySnapshot(speedKmh = 32.0, hasGPSFix = true)
        val noSpeedMeta = AndroidLocationMotionProvider.LatestGpsSampleMetadata(
            speedKmh = null,
            horizontalAccuracyMeters = 5.0,
            speedAccuracyMps = 0.4,
            sampleTimestampSec = 1700000000.0,
            receivedUptimeSec = 100.0,
            initialFixAgeSec = 0.1,
            hasValidFix = true
        )
        assertNull(
            CustomFeatureStore.buildLiveCalibrationSample(
                uptimeSec = 100.2,
                rawHallSpeedKmh = 30.0,
                hallAgeSeconds = 0.05,
                baseGpsSnapshot = baseSnap,
                gpsSample = noSpeedMeta
            )
        )

        val validMeta = noSpeedMeta.copy(speedKmh = 33.0)
        val paired = CustomFeatureStore.buildLiveCalibrationSample(
            uptimeSec = 100.2,
            rawHallSpeedKmh = 30.0,
            hallAgeSeconds = 0.05,
            baseGpsSnapshot = baseSnap,
            gpsSample = validMeta
        )
        assertNotNull(paired)
        assertEquals(33.0, paired!!.gpsSpeedKmh, 1e-9)
        assertEquals(0.3, paired.gpsAgeSeconds, 1e-6)
    }

    private class FakeSamplingCanvas(
        private val backdropToReturn: LocalBackdropStats?
    ) : DashCanvas, DashCanvasLocalLuminanceSampling {
        override val screen: DashScreenProfile = DashScreenProfile.FIVE_INCH
        override val hasCustomWallpaper: Boolean = false
        var sampleCalls = 0
        val drawnTextColors = mutableListOf<DashColor>()

        override fun sampleLocalBackdropLuminance(inLogicalRect: DashRect): LocalBackdropStats? {
            sampleCalls += 1
            return backdropToReturn
        }

        override fun save() {}
        override fun restore() {}
        override fun translate(dx: Double, dy: Double) {}
        override fun scale(sx: Double, sy: Double) {}
        override fun clipRect(rect: DashRect) {}
        override fun clipPath(path: DashPath, evenOdd: Boolean) {}
        override fun clipStrokedPath(path: DashPath, lineWidth: Double, cap: DashLineCap, join: DashLineJoin) {}
        override fun clipOutKeepouts() {}
        override fun clipOutNinebotKeepouts() {}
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
        override fun drawText(
            text: String,
            x: Double,
            y: Double,
            size: Double,
            weight: DashFontWeight,
            color: DashColor,
            align: DashTextAlign,
            monoDigits: Boolean,
            glowColor: DashColor?,
            skew: Double,
            kern: Double,
            strokeColor: DashColor?,
            strokeWidthPercent: Double
        ) {
            drawnTextColors.add(color)
        }
        override fun drawGradientText(
            text: String,
            x: Double,
            y: Double,
            size: Double,
            colors: List<DashColor>,
            glowColor: DashColor,
            skew: Double,
            align: DashTextAlign,
            kern: Double,
            horizontal: Boolean
        ) {}
        override fun drawImage(
            name: String,
            cx: Double,
            cy: Double,
            width: Double,
            height: Double,
            anchorX: Double,
            anchorY: Double,
            rotationDeg: Double,
            scaleX: Double,
            scaleY: Double,
            alpha: Double,
            additive: Boolean
        ) {}
        override fun drawCustomWallpaper(rect: DashRect) {}
    }
}
