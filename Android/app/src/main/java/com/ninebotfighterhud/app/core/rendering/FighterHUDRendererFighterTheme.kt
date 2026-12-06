package com.ninebotfighterhud.app.core.rendering

import com.ninebotfighterhud.app.core.rendering.FighterHUDRenderer.TextAlignment

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.DashPathEffect
import android.graphics.LinearGradient
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RadialGradient
import android.graphics.RectF
import android.graphics.Shader
import com.ninebotfighterhud.app.core.ble.TirePressureReading
import com.ninebotfighterhud.app.core.models.AccelerationUnit
import com.ninebotfighterhud.app.core.models.DashboardScreenSize
import com.ninebotfighterhud.app.core.models.HUDRenderState
import com.ninebotfighterhud.app.core.models.HUDSafeAreaMode
import com.ninebotfighterhud.app.core.models.HUDThemeStyle
import com.ninebotfighterhud.app.core.models.ManeuverType
import com.ninebotfighterhud.app.core.models.NavDisplayMode
import com.ninebotfighterhud.app.core.models.TelemetrySourceBadge
import com.ninebotfighterhud.app.core.models.finiteOr
import com.ninebotfighterhud.app.core.models.safeRoundToInt
import com.ninebotfighterhud.app.core.navigation.CoordinateTransform
import com.ninebotfighterhud.app.core.weather.WeatherHUDState
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.ceil
import kotlin.math.cos
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sin


// MARK: - Theme 1: Fighter NAV (战机导航)

internal fun FighterHUDRenderer.drawFighterNavTheme(state: HUDRenderState, canvas: Canvas) {
    val s = scratch
    val palette = FighterHUDTheme.palette(state)
    val stage = HUDResponsiveStage.resolve(state)
    val heroX = stage.heroCenterX

    canvas.save()
    val clipL = max(12f, heroX - 196f)
    canvas.clipRect(clipL, 46f, min(612f, clipL + 392f), 278f)
    val glowColor = if (state.isRedline) {
        FighterHUDTheme.argb(if (palette.isDark) 0xFF1F4B else 0xDC2626, if (palette.isDark) 0.22f else 0.14f)
    } else {
        FighterHUDTheme.argb(if (palette.isDark) 0x00C8FF else 0x0284C7, if (palette.isDark) 0.12f else 0.10f)
    }
    s.fillPaint.clearShadowLayer()
    s.fillPaint.shader = RadialGradient(
        heroX, 158f, 175f,
        intArrayOf(glowColor, glowColor, FighterHUDTheme.withAlpha(palette.canvasBg, 0f)),
        floatArrayOf(0f, 8f / 175f, 1f),
        Shader.TileMode.CLAMP
    )
    canvas.drawCircle(heroX, 158f, 175f, s.fillPaint)
    s.fillPaint.shader = null
    canvas.restore()

    if (state.shouldShowNavWindow) {
        drawFramelessNavViewport(state, stage.navSlot, palette, isCircular = false, canvas = canvas)
    }
    if (state.safeAreaMode == HUDSafeAreaMode.PHONE_STANDALONE) {
        drawRightStandaloneBMSPod(state, canvas)
    }

    // 深色版保持右上安全位常驻时钟；白色版不显示时间
    if (palette.isDark) {
        drawText(formatTime(state.timestampMillis), 604f, 48f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 18f, palette.textSecondary, TextAlignment.RIGHT, canvas)
    }
    if (state.bmsHasAlarm) {
        drawText("⚠ BMS 保护告警", heroX, 70f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 11.5f, palette.accentDanger, TextAlignment.CENTER, canvas)
    }

    val speedFrac = (state.speedKmh.finiteOr(0.0) / state.maxSpeedScale.kmh.toDouble()).toFloat().coerceIn(0f, 1f)
    val halfSpan = if (state.shouldShowNavWindow) 166f else 184f
    drawVerticalPitchLadder(heroX - halfSpan, isLeft = true, fraction = speedFrac, isRedline = state.isRedline, palette = palette, canvas = canvas)
    drawVerticalPitchLadder(heroX + halfSpan, isLeft = false, fraction = speedFrac, isRedline = state.isRedline, palette = palette, canvas = canvas)

    val speedText = max(0, state.speedKmh.safeRoundToInt()).toString()
    val digitColor = if (state.isRedline) (if (palette.isDark) FighterHUDTheme.HUD_REDLINE_WHITE else palette.accentDanger) else palette.textPrimary
    drawText(speedText, heroX, 74f, FighterHUDTheme.FontStyle.HEAVY_ITALIC_DISPLAY, 134f, digitColor, TextAlignment.CENTER, canvas)
    val unitColor = if (state.isRedline) (if (palette.isDark) FighterHUDTheme.argb(0xFF8FA6) else palette.accentDanger) else palette.textSecondary
    drawText("K M / H", heroX, 214f, FighterHUDTheme.FontStyle.BOLD_ITALIC_UI, 13f, unitColor, TextAlignment.CENTER, canvas)

    drawCompactGForceStrip(state, heroX, 248f, 86f, palette, canvas)
    drawSweptWingPowerBlade(state, palette, canvas)
    drawBottomTelemetryPods(state, palette, canvas)
}


// MARK: - Fighter Pitch Ladder & Swept-Wing Blade

internal fun FighterHUDRenderer.drawVerticalPitchLadder(x: Float, isLeft: Boolean, fraction: Float, isRedline: Boolean, palette: HUDThemePalette, canvas: Canvas) {
    val s = scratch
    val topY = 82f
    val bottomY = 232f
    val height = bottomY - topY
    val redlineBottomY = topY + height * 0.22f
    val tickDir = if (isLeft) 1f else -1f
    val activeColor = if (isRedline) palette.accentDanger else palette.accentPrimary
    val redTrack = FighterHUDTheme.withAlpha(palette.accentDanger, if (palette.isDark) 0.45f else 0.30f)
    val baseTrack = if (palette.isDark) FighterHUDTheme.argb(0x313D50) else palette.trackFill
    val unlitTick = if (palette.isDark) FighterHUDTheme.argb(0x364458) else palette.surfaceStroke

    s.strokePaint.shader = null
    s.strokePaint.pathEffect = null
    s.strokePaint.clearShadowLayer()
    s.strokePaint.strokeCap = Paint.Cap.ROUND
    s.strokePaint.color = baseTrack
    s.strokePaint.strokeWidth = 3.0f
    canvas.drawLine(x, bottomY, x, redlineBottomY, s.strokePaint)
    s.strokePaint.color = redTrack
    canvas.drawLine(x, redlineBottomY, x, topY, s.strokePaint)

    for (i in 0..8) {
        val t = i / 8f
        val y = bottomY - t * height
        val isMajor = i % 2 == 0
        val len = if (isMajor) 13f else 8f
        val isLit = t <= fraction + 0.01f
        s.strokePaint.color = when {
            isLit -> activeColor
            t >= 0.78f -> redTrack
            else -> unlitTick
        }
        s.strokePaint.strokeWidth = if (isMajor) 2.0f else 1.5f
        canvas.drawLine(x, y, x + tickDir * len, y, s.strokePaint)
    }

    val fillH = height * fraction
    if (fillH > 1f) {
        s.strokePaint.color = FighterHUDTheme.withAlpha(activeColor, if (palette.isDark) 0.28f else 0.20f)
        s.strokePaint.strokeWidth = 7.5f
        canvas.drawLine(x, bottomY, x, bottomY - fillH, s.strokePaint)
        s.strokePaint.color = activeColor
        s.strokePaint.strokeWidth = 3.6f
        canvas.drawLine(x, bottomY, x, bottomY - fillH, s.strokePaint)
    }

    val py = bottomY - fillH
    s.path.reset()
    s.path.moveTo(x + tickDir * 19f, py)
    s.path.lineTo(x + tickDir * 11f, py - 5f)
    s.path.lineTo(x + tickDir * 11f, py + 5f)
    s.path.close()
    s.fillPaint.shader = null
    s.fillPaint.color = palette.textPrimary
    canvas.drawPath(s.path, s.fillPaint)
}

internal fun FighterHUDRenderer.sweptWingX(u: Float, side: Float): Float {
    val c = u.coerceIn(0f, 1f); val inv = 1f - c
    return inv * inv * 424f + 2f * inv * c * (424f + side * 214f) + c * c * (424f + side * 408f)
}

internal fun FighterHUDRenderer.sweptWingY(u: Float, yOffset: Float = 0f): Float {
    val c = u.coerceIn(0f, 1f); val inv = 1f - c
    return inv * inv * (284f + yOffset) + 2f * inv * c * (304f + yOffset) + c * c * (362f + yOffset)
}

internal fun FighterHUDRenderer.sweptWingThickness(u: Float): Float = 16.0f * (1.0f - 0.68f * u)

internal fun FighterHUDRenderer.buildWingSegmentQuad(path: Path, u0: Float, u1: Float, side: Float) {
    path.reset()
    path.moveTo(sweptWingX(u0, side), sweptWingY(u0))
    path.lineTo(sweptWingX(u1, side), sweptWingY(u1))
    path.lineTo(sweptWingX(u1, side), sweptWingY(u1, sweptWingThickness(u1)))
    path.lineTo(sweptWingX(u0, side), sweptWingY(u0, sweptWingThickness(u0)))
    path.close()
}

internal fun FighterHUDRenderer.drawSweptWingPowerBlade(state: HUDRenderState, palette: HUDThemePalette, canvas: Canvas) {
    val s = scratch
    val pInfo = formattedPowerReadout(state)
    val fillFrac = pInfo.fraction
    val isRegen = pInfo.isRegen
    val peakFrac = (max(0.0, state.peakPowerWatts.toDouble()) / effectiveOutputScaleWatts(state)).toFloat().coerceIn(0f, 1f)
    val redUnlit = if (palette.isDark) FighterHUDTheme.argb(0x4D1729) else FighterHUDTheme.argb(0xFECDD3)
    val normalUnlit = if (palette.isDark) FighterHUDTheme.argb(0x1E2837) else palette.trackFill

    val segments = 32
    val overlap = 0.004f
    val sides = floatArrayOf(-1f, 1f)
    s.fillPaint.shader = null
    s.fillPaint.clearShadowLayer()
    for (side in sides) {
        for (i in 0 until segments) {
            val u0 = i.toFloat() / segments
            val u1 = min(1f, (i + 1).toFloat() / segments + overlap)
            buildWingSegmentQuad(s.path, u0, u1, side)
            s.fillPaint.color = if (u0 >= 0.78f) redUnlit else normalUnlit
            canvas.drawPath(s.path, s.fillPaint)
        }
    }

    s.strokePaint.shader = null
    s.strokePaint.pathEffect = null
    s.strokePaint.color = if (palette.isDark) FighterHUDTheme.argb(0x7DA0C4, 0.45f) else palette.surfaceStroke
    s.strokePaint.strokeWidth = 1.4f
    for (side in sides) {
        s.path.reset()
        s.path.moveTo(sweptWingX(0f, side), sweptWingY(0f))
        for (i in 1..24) s.path.lineTo(sweptWingX(i / 24f, side), sweptWingY(i / 24f))
        canvas.drawPath(s.path, s.strokePaint)
    }

    if (fillFrac > 0.01f) {
        s.strokePaint.strokeWidth = 2.4f
        for (layer in 1..5) {
            val dy = layer * 6.5f
            val alpha = max(0.02f, (if (palette.isDark) 0.20f else 0.14f) - layer * 0.024f)
            s.strokePaint.color = FighterHUDTheme.powerRampColor(fillFrac * 0.6f, isRegen, alpha)
            val steps = max(4, ceil(fillFrac * 28.0).toInt())
            for (side in sides) {
                s.path.reset()
                s.path.moveTo(sweptWingX(0f, side), sweptWingY(0f, sweptWingThickness(0f) + dy))
                for (st in 1..steps) {
                    val u = min(fillFrac, st.toFloat() / steps * fillFrac)
                    s.path.lineTo(sweptWingX(u, side), sweptWingY(u, sweptWingThickness(u) + dy))
                }
                canvas.drawPath(s.path, s.strokePaint)
            }
        }

        for (side in sides) {
            for (i in 0 until segments) {
                val u0 = i.toFloat() / segments
                val u1 = (i + 1).toFloat() / segments
                if (u0 >= fillFrac) break
                buildWingSegmentQuad(s.path, u0, min(fillFrac, u1 + overlap), side)
                s.fillPaint.color = FighterHUDTheme.powerRampColor((u0 + min(fillFrac, u1)) * 0.5f, isRegen, 1f)
                canvas.drawPath(s.path, s.fillPaint)
            }
        }
    }

    val markerU = max(fillFrac, peakFrac)
    if (markerU > 0.03f) {
        s.strokePaint.color = palette.textPrimary
        s.strokePaint.strokeWidth = 2.6f
        s.strokePaint.strokeCap = Paint.Cap.ROUND
        for (side in sides) {
            val tx = sweptWingX(markerU, side)
            canvas.drawLine(tx, sweptWingY(markerU, -3f), tx, sweptWingY(markerU, sweptWingThickness(markerU) + 4f), s.strokePaint)
        }
    }

    val powerColor = when {
        state.powerWatts == null -> palette.textMuted
        isRegen -> palette.accentRegen
        fillFrac >= 0.72f -> palette.accentDanger
        else -> if (palette.isDark) FighterHUDTheme.HUD_WARM_POWER else palette.accentWarn
    }
    val numW = measureTextWidth(pInfo.value, FighterHUDTheme.FontStyle.HEAVY_ITALIC_DISPLAY, 46f)
    val unitW = measureTextWidth(" W", FighterHUDTheme.FontStyle.BOLD_DISPLAY, 17f)
    val startX = 424f - (numW + unitW) * 0.5f
    drawText(pInfo.value, startX, 334f, FighterHUDTheme.FontStyle.HEAVY_ITALIC_DISPLAY, 46f, powerColor, TextAlignment.LEFT, canvas)
    drawText(" W", startX + numW + 2f, 360f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 17f, palette.textSecondary, TextAlignment.LEFT, canvas)

    val subtitle = when {
        state.powerWatts == null -> "彦阳未连接 · 峰值 ${state.peakPowerWatts}W"
        isRegen -> "动能回收 · 峰值 ${state.peakPowerWatts}W"
        else -> "实时功率 · 峰值 ${state.peakPowerWatts}W"
    }
    drawText(subtitle, 424f, 400f, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 13f, if (isRegen) palette.accentRegen else palette.textSecondary, TextAlignment.CENTER, canvas)
}

internal fun FighterHUDRenderer.drawBottomTelemetryPods(state: HUDRenderState, palette: HUDThemePalette, canvas: Canvas) {
    val s = scratch
    val leftCol1X = 24f; val leftCol2X = 158f
    val labelY = 382f; val valueY = 404f; val footerY = 446f

    drawText("里程", leftCol1X, labelY, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 12.5f, palette.textMuted, TextAlignment.LEFT, canvas)
    val tripStr = String.format(Locale.US, "%.1f", state.tripDistanceKm.finiteOr(0.0))
    val tripW = measureTextWidth(tripStr, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 28f)
    drawText(tripStr, leftCol1X, valueY, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 28f, palette.textPrimary, TextAlignment.LEFT, canvas)
    drawText(" km", leftCol1X + tripW + 2f, valueY + 14f, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 12.5f, palette.textSecondary, TextAlignment.LEFT, canvas)

    drawText("极速", leftCol2X, labelY, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 12.5f, palette.textMuted, TextAlignment.LEFT, canvas)
    drawText(String.format(Locale.US, "%.1f", state.maxSpeedKmh.finiteOr(0.0)), leftCol2X, valueY, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 28f, palette.accentWarn, TextAlignment.LEFT, canvas)

    val dotColor = when {
        state.bmsHasAlarm -> palette.accentDanger
        state.sourceBadge == TelemetrySourceBadge.MOCK -> palette.accentRegen
        state.bmsConnected -> palette.accentPrimary
        state.gpsLocked -> palette.accentWarn
        else -> palette.textMuted
    }
    s.fillPaint.shader = null
    s.fillPaint.color = FighterHUDTheme.withAlpha(dotColor, 0.32f)
    s.ovalF.set(leftCol1X - 2f, footerY + 2f, leftCol1X + 9.5f, footerY + 13.5f)
    canvas.drawOval(s.ovalF, s.fillPaint)
    s.fillPaint.color = dotColor
    s.ovalF.set(leftCol1X, footerY + 4f, leftCol1X + 7.5f, footerY + 11.5f)
    canvas.drawOval(s.ovalF, s.fillPaint)
    drawText("${state.sourceBadge.label} · 均速 ${String.format(Locale.US, "%.1f", state.avgSpeedKmh.finiteOr(0.0))}", leftCol1X + 13f, footerY, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 12.5f, palette.textSecondary, TextAlignment.LEFT, canvas)

    val rightCol1RightX = 686f; val rightCol2RightX = 824f
    drawText("车电", rightCol1RightX, labelY, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 12.5f, palette.textMuted, TextAlignment.RIGHT, canvas)
    val soc = state.socPercent
    val sColor = socColor(soc, palette)
    drawText(soc?.let { "$it%" } ?: "--%", rightCol1RightX, valueY, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 28f, sColor, TextAlignment.RIGHT, canvas)

    s.fillPaint.color = palette.trackFill
    s.rectF.set(rightCol1RightX - 94f, footerY - 6f, rightCol1RightX, footerY - 2f)
    canvas.drawRoundRect(s.rectF, 2f, 2f, s.fillPaint)
    if (soc != null) {
        val fillW = 94f * soc.coerceIn(0, 100) / 100f
        if (fillW > 1f) {
            s.fillPaint.color = sColor
            s.rectF.set(rightCol1RightX - 94f, footerY - 6f, rightCol1RightX - 94f + fillW, footerY - 2f)
            canvas.drawRoundRect(s.rectF, 2f, 2f, s.fillPaint)
        }
    }

    drawText("续航", rightCol2RightX, labelY, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 12.5f, palette.textMuted, TextAlignment.RIGHT, canvas)
    val rangeStr = state.estimatedRangeKm?.let { String.format(Locale.US, "%.1f", it) } ?: "--"
    val kmW = measureTextWidth(" km", FighterHUDTheme.FontStyle.SEMIBOLD_UI, 12.5f)
    drawText(" km", rightCol2RightX, valueY + 14f, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 12.5f, palette.textSecondary, TextAlignment.RIGHT, canvas)
    drawText(rangeStr, rightCol2RightX - kmW - 1f, valueY, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 28f, palette.textPrimary, TextAlignment.RIGHT, canvas)

    val headingStr = "${state.compassCardinal} ${normalizedHeadingInt(state.headingDegrees)}°"
    val rightFooter = state.voltageVolts?.let { String.format(Locale.US, "%.1fV · %s", it, headingStr) } ?: headingStr
    drawText(rightFooter, rightCol2RightX, footerY, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 12.5f, palette.textSecondary, TextAlignment.RIGHT, canvas)
}

