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


internal fun FighterHUDRenderer.drawCompactGForceStrip(
    state: HUDRenderState,
    centerX: Float,
    y: Float,
    halfWidth: Float,
    palette: HUDThemePalette,
    canvas: Canvas
) {
    val s = scratch
    val barHeight = 5.4f
    val g = state.longitudinalG.finiteOr(0.0).coerceIn(-1.0, 1.0)
    val normalized = (g / 0.65).toFloat().coerceIn(-1f, 1f)
    val isAccelerating = g > 0.03
    val isBraking = g < -0.03

    drawText("BRAKE", centerX - halfWidth - 8f, y - 5f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 9.5f, if (isBraking) palette.accentDanger else palette.textMuted, TextAlignment.RIGHT, canvas)
    drawText("ACCEL", centerX + halfWidth + 8f, y - 5f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 9.5f, if (isAccelerating) (if (g > 0.35) palette.accentWarn else palette.accentPrimary) else palette.textMuted, TextAlignment.LEFT, canvas)

    s.fillPaint.shader = null
    s.fillPaint.clearShadowLayer()
    s.fillPaint.color = palette.trackFill
    s.rectF.set(centerX - halfWidth, y - barHeight * 0.5f, centerX + halfWidth, y + barHeight * 0.5f)
    canvas.drawRoundRect(s.rectF, barHeight * 0.5f, barHeight * 0.5f, s.fillPaint)

    s.fillPaint.color = palette.surfaceStroke
    canvas.drawRect(centerX - halfWidth * 0.5f, y - 4f, centerX - halfWidth * 0.5f + 1.4f, y + 4f, s.fillPaint)
    canvas.drawRect(centerX + halfWidth * 0.5f, y - 4f, centerX + halfWidth * 0.5f + 1.4f, y + 4f, s.fillPaint)

    if (abs(normalized) > 0.02f) {
        val fillW = abs(normalized) * halfWidth
        if (normalized > 0f) s.rectF.set(centerX, y - barHeight * 0.5f, centerX + fillW, y + barHeight * 0.5f)
        else s.rectF.set(centerX - fillW, y - barHeight * 0.5f, centerX, y + barHeight * 0.5f)
        s.fillPaint.color = if (normalized > 0f) {
            if (normalized > 0.55f) palette.accentWarn else palette.accentPrimary
        } else {
            if (normalized < -0.45f) palette.accentDanger else FighterHUDTheme.HUD_ORANGE
        }
        canvas.drawRoundRect(s.rectF, barHeight * 0.5f, barHeight * 0.5f, s.fillPaint)
    }

    s.fillPaint.color = palette.textSecondary
    canvas.drawRect(centerX - 1f, y - 5f, centerX + 1f, y + 5f, s.fillPaint)

    val valueStr = when (state.accelerationUnit) {
        AccelerationUnit.G_FORCE -> String.format(Locale.US, "%+.2f G", g)
        AccelerationUnit.METERS_PER_SECOND_SQUARED -> String.format(Locale.US, "%+.1f m/s²", g * 9.80665)
    }
    val valueColor = when {
        isBraking -> palette.accentDanger
        isAccelerating -> palette.accentPrimary
        else -> palette.textSecondary
    }
    drawText(valueStr, centerX, y + 7f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 11.5f, valueColor, TextAlignment.CENTER, canvas)
}

internal fun FighterHUDRenderer.drawSegmentedEnergyBar(
    left: Float,
    top: Float,
    width: Float,
    height: Float,
    segments: Int,
    fraction: Float,
    peakFraction: Float,
    isRegen: Boolean,
    slanted: Boolean,
    palette: HUDThemePalette,
    canvas: Canvas
) {
    val s = scratch
    val count = max(8, segments)
    val gap = 3.2f
    val segW = (width - (count - 1) * gap) / count.toFloat()
    val skew = if (slanted) 6.0f else 0f
    val bottom = top + height

    val peakIdx = if (peakFraction > 0.05f) ((peakFraction.toDouble() * count).safeRoundToInt() - 1).coerceIn(0, count - 1) else -1
    s.fillPaint.shader = null
    s.fillPaint.clearShadowLayer()
    for (i in 0 until count) {
        val t = i.toFloat() / count.toFloat()
        val x = left + i * (segW + gap)
        val lit = (i + 0.5f) / count.toFloat() <= fraction
        val isPeak = i == peakIdx
        val inRedZone = t >= 0.78f

        s.path.reset()
        s.path.moveTo(x + skew, top)
        s.path.lineTo(x + segW + skew, top)
        s.path.lineTo(x + segW, bottom)
        s.path.lineTo(x, bottom)
        s.path.close()

        s.fillPaint.color = when {
            lit -> when {
                isRegen -> palette.accentRegen
                t >= 0.80f -> palette.accentDanger
                t >= 0.56f -> palette.accentWarn
                else -> palette.accentPrimary
            }
            isPeak -> FighterHUDTheme.withAlpha(palette.textPrimary, 0.78f)
            inRedZone -> FighterHUDTheme.withAlpha(palette.accentDanger, if (palette.isDark) 0.22f else 0.16f)
            else -> palette.trackFill
        }
        canvas.drawPath(s.path, s.fillPaint)
    }
}

internal fun FighterHUDRenderer.drawPrecisionArcGauge(
    centerX: Float,
    centerY: Float,
    radius: Float,
    startDeg: Float,
    sweepDeg: Float,
    fraction: Float,
    trackWidth: Float,
    majorTicks: Int,
    redlineStart: Float,
    activeColor: Int,
    palette: HUDThemePalette,
    drawNeedle: Boolean,
    needleColor: Int = palette.accentDanger,
    canvas: Canvas
) {
    val s = scratch
    val clamped = fraction.coerceIn(0f, 1f)
    s.ovalF.set(centerX - radius, centerY - radius, centerX + radius, centerY + radius)
    s.strokePaint.shader = null
    s.strokePaint.pathEffect = null
    s.strokePaint.clearShadowLayer()
    s.strokePaint.strokeCap = Paint.Cap.ROUND

    // 底轨
    s.strokePaint.color = palette.trackFill
    s.strokePaint.strokeWidth = trackWidth
    canvas.drawArc(s.ovalF, startDeg, sweepDeg, false, s.strokePaint)

    // 红线警示段
    if (redlineStart < 0.99f) {
        s.strokePaint.color = FighterHUDTheme.withAlpha(palette.accentDanger, if (palette.isDark) 0.34f else 0.24f)
        canvas.drawArc(s.ovalF, startDeg + sweepDeg * redlineStart, sweepDeg * (1f - redlineStart), false, s.strokePaint)
    }

    // 激活弧
    if (clamped > 0.005f) {
        val activeSweep = sweepDeg * clamped
        s.strokePaint.color = FighterHUDTheme.withAlpha(activeColor, 0.24f)
        s.strokePaint.strokeWidth = trackWidth + 5f
        canvas.drawArc(s.ovalF, startDeg, activeSweep, false, s.strokePaint)

        s.strokePaint.color = activeColor
        s.strokePaint.strokeWidth = trackWidth
        canvas.drawArc(s.ovalF, startDeg, activeSweep, false, s.strokePaint)
    }

    // 精密刻度线
    if (majorTicks > 1) {
        val totalSub = majorTicks * 2
        for (i in 0..totalSub) {
            val t = i.toFloat() / totalSub.toFloat()
            val rad = (startDeg + sweepDeg * t) * PI / 180.0
            val isMajor = i % 2 == 0
            val innerR = radius - trackWidth * 0.5f - (if (isMajor) 11f else 6f)
            val outerR = radius - trackWidth * 0.5f - 2f
            val isLit = t <= clamped + 0.01f
            val inRed = t >= redlineStart
            s.strokePaint.color = when {
                isLit -> activeColor
                inRed -> FighterHUDTheme.withAlpha(palette.accentDanger, 0.65f)
                else -> FighterHUDTheme.withAlpha(palette.textMuted, 0.55f)
            }
            s.strokePaint.strokeWidth = if (isMajor) 2.2f else 1.5f
            canvas.drawLine(
                centerX + cos(rad).toFloat() * innerR, centerY + sin(rad).toFloat() * innerR,
                centerX + cos(rad).toFloat() * outerR, centerY + sin(rad).toFloat() * outerR,
                s.strokePaint
            )
        }
    }

    if (drawNeedle) {
        val angle = (startDeg + sweepDeg * clamped) * PI / 180.0
        val tipR = radius - trackWidth * 0.5f - 2f
        val innerR = max(radius * 0.66f, tipR - 28f)
        val cosA = cos(angle).toFloat()
        val sinA = sin(angle).toFloat()
        s.strokePaint.color = FighterHUDTheme.withAlpha(needleColor, 0.28f)
        s.strokePaint.strokeWidth = 6.5f
        canvas.drawLine(centerX + cosA * innerR, centerY + sinA * innerR, centerX + cosA * tipR, centerY + sinA * tipR, s.strokePaint)
        s.strokePaint.color = needleColor
        s.strokePaint.strokeWidth = 3.6f
        canvas.drawLine(centerX + cosA * innerR, centerY + sinA * innerR, centerX + cosA * tipR, centerY + sinA * tipR, s.strokePaint)
    }
}

internal fun FighterHUDRenderer.drawReactiveFooterBar(
    state: HUDRenderState,
    palette: HUDThemePalette,
    canvas: Canvas,
    accentOverride: Int? = null
) {
    val s = scratch
    val accent = accentOverride ?: palette.accentPrimary
    val topY = 412f
    val valueY = 428f

    s.fillPaint.shader = null
    s.fillPaint.clearShadowLayer()
    s.fillPaint.color = palette.surfaceStroke
    canvas.drawRect(20f, topY - 4f, 828f, topY - 2.5f, s.fillPaint)
    s.fillPaint.color = accent
    canvas.drawRect(20f, topY - 4f, 72f, topY - 2f, s.fillPaint)

    drawText("TRIP", 24f, topY + 2f, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 10.5f, palette.textMuted, TextAlignment.LEFT, canvas)
    drawText(String.format(Locale.US, "%.1f km", state.tripDistanceKm.finiteOr(0.0)), 24f, valueY, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 20f, palette.textPrimary, TextAlignment.LEFT, canvas)

    drawText("MAX · AVG", 152f, topY + 2f, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 10.5f, palette.textMuted, TextAlignment.LEFT, canvas)
    drawText(String.format(Locale.US, "%.0f / %.0f", state.maxSpeedKmh.finiteOr(0.0), state.avgSpeedKmh.finiteOr(0.0)), 152f, valueY, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 20f, palette.accentWarn, TextAlignment.LEFT, canvas)

    val pInfo = formattedPowerReadout(state)
    val pColor = powerColor(pInfo.isRegen, pInfo.fraction, state.powerWatts != null, palette)
    drawText("${state.sourceBadge.label} · ${if (pInfo.isRegen) "动能回收" else "实时功率"}", 400f, topY + 2f, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 10.5f, palette.textMuted, TextAlignment.CENTER, canvas)
    drawText("${pInfo.value}W · 峰${state.peakPowerWatts}W", 400f, valueY, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 20f, pColor, TextAlignment.CENTER, canvas)

    val soc = state.socPercent
    val sColor = socColor(soc, palette)
    drawText("SOC", 562f, topY + 2f, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 10.5f, palette.textMuted, TextAlignment.LEFT, canvas)
    drawText(soc?.let { "$it%" } ?: "--%", 562f, valueY, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 20f, sColor, TextAlignment.LEFT, canvas)

    s.fillPaint.color = palette.trackFill
    s.rectF.set(562f, 454f, 624f, 458f)
    canvas.drawRoundRect(s.rectF, 2f, 2f, s.fillPaint)
    if (soc != null) {
        val fillW = 62f * soc.coerceIn(0, 100) / 100f
        if (fillW > 1f) {
            s.fillPaint.color = sColor
            s.rectF.set(562f, 454f, 562f + fillW, 458f)
            canvas.drawRoundRect(s.rectF, 2f, 2f, s.fillPaint)
        }
    }

    val rangeStr = state.estimatedRangeKm?.let { String.format(Locale.US, "%.0fkm", it) }
        ?: state.voltageVolts?.let { String.format(Locale.US, "%.1fV", it) } ?: "--"
    drawText("RANGE", 644f, topY + 2f, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 10.5f, palette.textMuted, TextAlignment.LEFT, canvas)
    drawText(rangeStr, 644f, valueY, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 20f, palette.textPrimary, TextAlignment.LEFT, canvas)

    // 深色版保持右下常驻时钟 + 航向；白色版不显示时间，仅保留航向
    if (palette.isDark) {
        drawText("${state.compassCardinal} ${normalizedHeadingInt(state.headingDegrees)}°", 824f, topY + 2f, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 10.5f, palette.textMuted, TextAlignment.RIGHT, canvas)
        drawText(formatTime(state.timestampMillis), 824f, valueY, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 20f, palette.textPrimary, TextAlignment.RIGHT, canvas)
    } else {
        drawText("HDG", 824f, topY + 2f, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 10.5f, palette.textMuted, TextAlignment.RIGHT, canvas)
        drawText("${state.compassCardinal} ${normalizedHeadingInt(state.headingDegrees)}°", 824f, valueY, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 19f, palette.textPrimary, TextAlignment.RIGHT, canvas)
    }
}

// MARK: - Palette-Aware Global Overlays

internal fun FighterHUDRenderer.drawWeatherAlertBanner(weather: WeatherHUDState, alpha: Float, state: HUDRenderState, canvas: Canvas) {
    val s = scratch
    val bannerLeft = 236f
    val bannerTop = 48f
    val bannerW = if (state.themeStyle == HUDThemeStyle.FIGHTER_NAV) 286f else 372f
    val bannerH = 24f
    val isLight = state.isLightAppearance
    val isHeavy = weather.liveWeather.contains("暴雨") || weather.liveWeather.contains("雷") || weather.liveWeather.contains("冰雹") || weather.alertText.contains("暴雨")

    val bgColor = when {
        isHeavy -> FighterHUDTheme.argb(0xD97706, 0.92f * alpha)
        isLight -> FighterHUDTheme.argb(0x0284C7, 0.92f * alpha)
        else -> FighterHUDTheme.argb(0x0C4A6E, 0.90f * alpha)
    }
    s.rectF.set(bannerLeft, bannerTop, bannerLeft + bannerW, bannerTop + bannerH)
    s.fillPaint.shader = null
    s.fillPaint.clearShadowLayer()
    s.fillPaint.color = bgColor
    canvas.drawRoundRect(s.rectF, 12f, 12f, s.fillPaint)

    s.strokePaint.shader = null
    s.strokePaint.pathEffect = null
    s.strokePaint.color = FighterHUDTheme.argb(if (isHeavy) 0xFDE047 else 0x38BDF8, 0.78f * alpha)
    s.strokePaint.strokeWidth = 1.4f
    canvas.drawRoundRect(s.rectF, 12f, 12f, s.strokePaint)

    drawText(weather.alertText, bannerLeft + bannerW * 0.5f, bannerTop + 4.5f, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 12f, FighterHUDTheme.withAlpha(FighterHUDTheme.HUD_WHITE, alpha), TextAlignment.CENTER, canvas, maxWidth = bannerW - 18f)
}

internal fun FighterHUDRenderer.drawCompactTirePressureStrip(tp: TirePressureReading, state: HUDRenderState, yOffset: Float, canvas: Canvas) {
    val parts = ArrayList<String>(2)
    if (tp.frontPressureBar != null || tp.frontTemperatureC != null) {
        val p = tp.frontPressureBar?.let { String.format(Locale.US, "%.1fbar", it) } ?: "--"
        val t = tp.frontTemperatureC?.let { String.format(Locale.US, "%.0f°", it) } ?: ""
        parts.add(if (t.isEmpty()) "前 $p" else "前 $p $t")
    }
    if (tp.rearPressureBar != null || tp.rearTemperatureC != null) {
        val p = tp.rearPressureBar?.let { String.format(Locale.US, "%.1fbar", it) } ?: "--"
        val t = tp.rearTemperatureC?.let { String.format(Locale.US, "%.0f°", it) } ?: ""
        parts.add(if (t.isEmpty()) "后 $p" else "后 $p $t")
    }
    if (parts.isEmpty()) return

    val text = parts.joinToString("  ·  ")
    val isAlert = tp.hasPressureOrTempAlert
    val isLight = state.isLightAppearance
    val s = scratch
    val pillLeft = if (state.themeStyle == HUDThemeStyle.FIGHTER_NAV) 236f else 294f
    val pillW = if (state.themeStyle == HUDThemeStyle.FIGHTER_NAV) 286f else 260f

    s.rectF.set(pillLeft, yOffset, pillLeft + pillW, yOffset + 22f)
    s.fillPaint.shader = null
    s.fillPaint.clearShadowLayer()
    s.fillPaint.color = when {
        isAlert -> FighterHUDTheme.argb(0xDC2626, 0.88f)
        isLight -> FighterHUDTheme.argb(0xFFFFFF, 0.90f)
        else -> FighterHUDTheme.argb(0x0B1220, 0.78f)
    }
    canvas.drawRoundRect(s.rectF, 11f, 11f, s.fillPaint)
    if (isLight && !isAlert) {
        s.strokePaint.shader = null
        s.strokePaint.pathEffect = null
        s.strokePaint.color = FighterHUDTheme.argb(0xCBD5E1)
        s.strokePaint.strokeWidth = 1.2f
        canvas.drawRoundRect(s.rectF, 11f, 11f, s.strokePaint)
    }

    val textColor = when {
        isAlert -> FighterHUDTheme.HUD_WHITE
        isLight -> FighterHUDTheme.argb(0x0F172A)
        else -> FighterHUDTheme.argb(0x7DD3FC)
    }
    drawText(text, pillLeft + pillW * 0.5f, yOffset + 3.5f, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 12f, textColor, TextAlignment.CENTER, canvas)
}

internal fun FighterHUDRenderer.drawRightStandaloneBMSPod(state: HUDRenderState, canvas: Canvas) {
    val palette = FighterHUDTheme.palette(state)
    val rect = FighterHUDTheme.RIGHT_STANDALONE_POD_RECT
    val accent = if (state.bmsHasAlarm) palette.accentDanger else palette.accentPrimary
    val s = scratch

    s.fillPaint.shader = null
    s.fillPaint.clearShadowLayer()
    s.fillPaint.color = FighterHUDTheme.withAlpha(accent, 0.24f)
    canvas.drawRect(rect.left + 2f, rect.top - 1.5f, rect.left + 36f, rect.top + 3f, s.fillPaint)
    canvas.drawRect(rect.right - 36f, rect.top - 1.5f, rect.right - 2f, rect.top + 3f, s.fillPaint)
    s.fillPaint.color = FighterHUDTheme.withAlpha(accent, 0.86f)
    canvas.drawRect(rect.left + 4f, rect.top, rect.left + 34f, rect.top + 2.2f, s.fillPaint)
    canvas.drawRect(rect.right - 34f, rect.top, rect.right - 4f, rect.top + 2.2f, s.fillPaint)

    val cardTop = rect.top + 5f
    s.rectF.set(rect.left, cardTop, rect.right, rect.bottom)
    s.fillPaint.color = palette.surfaceFill
    canvas.drawRoundRect(s.rectF, 14f, 14f, s.fillPaint)
    s.strokePaint.shader = null
    s.strokePaint.pathEffect = null
    s.strokePaint.color = palette.surfaceStroke
    s.strokePaint.strokeWidth = 1.5f
    canvas.drawRoundRect(s.rectF, 14f, 14f, s.strokePaint)

    drawText(if (state.bmsConnected) "YYBMS 电池遥测" else "YYBMS 未连接", rect.left + 12f, cardTop + 10f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 13.5f, accent, TextAlignment.LEFT, canvas)

    val currentText = state.currentAmps?.let { String.format(Locale.US, "%+.1f A", it) } ?: "-- A"
    val mosText = state.mosTemperatureC?.let { String.format(Locale.US, "%.0f°C", it) } ?: "--°C"
    val battText = state.maxBatteryTemperatureC?.let { String.format(Locale.US, "%.0f°C", it) } ?: "--°C"
    val deltaText = state.cellDeltaVolts?.let { String.format(Locale.US, "%.0f mV", it * 1000.0) } ?: "-- mV"

    val labels = arrayOf("实时电流", "MOS 温度", "电芯温度", "单体压差")
    val values = arrayOf(currentText, mosText, battText, deltaText)
    val colors = intArrayOf(
        if ((state.currentAmps ?: 0.0) < -0.5) palette.accentRegen else palette.textPrimary,
        if ((state.mosTemperatureC ?: 0.0) >= 65.0) palette.accentWarn else palette.textSecondary,
        if ((state.maxBatteryTemperatureC ?: 0.0) >= 50.0) palette.accentWarn else palette.textSecondary,
        if ((state.cellDeltaVolts ?: 0.0) >= 0.08) palette.accentWarn else palette.accentRegen
    )
    for (i in 0 until 4) {
        val y = cardTop + 42f + i * 34f
        drawText(labels[i], rect.left + 12f, y, FighterHUDTheme.FontStyle.MEDIUM_UI, 12f, palette.textMuted, TextAlignment.LEFT, canvas)
        drawText(values[i], rect.right - 12f, y - 2f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 16f, colors[i], TextAlignment.RIGHT, canvas)
    }
    val statusText = if (state.bmsHasAlarm) (state.bmsAlarmSummary ?: "保护告警") else "状态正常 · 只读保护"
    drawText(statusText, rect.centerX(), rect.bottom - 22f, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 11.5f, if (state.bmsHasAlarm) palette.accentDanger else palette.accentRegen, TextAlignment.CENTER, canvas, maxWidth = rect.width() - 16f)
}


// MARK: - Vector Maneuver Icons

internal fun FighterHUDRenderer.drawManeuverIcon(type: ManeuverType, left: Float, top: Float, width: Float, height: Float, lineWidth: Float, color: Int, canvas: Canvas) {
    val s = scratch
    val minX = left; val maxX = left + width; val minY = top; val maxY = top + height
    val midX = left + width * 0.5f; val midY = top + height * 0.5f
    val headSize = min(width, height) * 0.30f

    s.strokePaint.shader = null
    s.strokePaint.pathEffect = null
    s.strokePaint.color = color
    s.strokePaint.strokeWidth = lineWidth
    s.strokePaint.strokeCap = Paint.Cap.ROUND
    s.strokePaint.strokeJoin = Paint.Join.ROUND
    s.fillPaint.shader = null
    s.fillPaint.color = color

    fun drawArrowHead(tipX: Float, tipY: Float, angleRad: Double, size: Float) {
        s.path.reset()
        s.path.moveTo(tipX + cos(angleRad + 2.42).toFloat() * size, tipY + sin(angleRad + 2.42).toFloat() * size)
        s.path.lineTo(tipX, tipY)
        s.path.lineTo(tipX + cos(angleRad - 2.42).toFloat() * size, tipY + sin(angleRad - 2.42).toFloat() * size)
        canvas.drawPath(s.path, s.strokePaint)
    }

    when (type) {
        ManeuverType.STRAIGHT, ManeuverType.FREE_CRUISE -> {
            val tipY = minY + height * 0.12f
            canvas.drawLine(midX, maxY - height * 0.12f, midX, tipY, s.strokePaint)
            drawArrowHead(midX, tipY, -PI / 2.0, headSize)
        }
        ManeuverType.TURN_LEFT -> {
            val tipX = minX + width * 0.14f; val tipY = minY + height * 0.34f
            s.path.reset()
            s.path.moveTo(maxX - width * 0.24f, maxY - height * 0.12f)
            s.path.lineTo(maxX - width * 0.24f, minY + height * 0.42f)
            s.path.quadTo(maxX - width * 0.24f, minY + height * 0.34f, maxX - width * 0.34f, minY + height * 0.34f)
            s.path.lineTo(tipX, tipY)
            canvas.drawPath(s.path, s.strokePaint)
            drawArrowHead(tipX, tipY, PI, headSize)
        }
        ManeuverType.TURN_RIGHT -> {
            val tipX = maxX - width * 0.14f; val tipY = minY + height * 0.34f
            s.path.reset()
            s.path.moveTo(minX + width * 0.24f, maxY - height * 0.12f)
            s.path.lineTo(minX + width * 0.24f, minY + height * 0.42f)
            s.path.quadTo(minX + width * 0.24f, minY + height * 0.34f, minX + width * 0.34f, minY + height * 0.34f)
            s.path.lineTo(tipX, tipY)
            canvas.drawPath(s.path, s.strokePaint)
            drawArrowHead(tipX, tipY, 0.0, headSize)
        }
        ManeuverType.SLIGHT_LEFT -> {
            val tipX = minX + width * 0.24f; val tipY = minY + height * 0.18f
            s.path.reset(); s.path.moveTo(midX + width * 0.12f, maxY - height * 0.12f); s.path.lineTo(midX + width * 0.12f, midY + height * 0.05f); s.path.lineTo(tipX, tipY)
            canvas.drawPath(s.path, s.strokePaint); drawArrowHead(tipX, tipY, -PI * 0.72, headSize)
        }
        ManeuverType.SLIGHT_RIGHT -> {
            val tipX = maxX - width * 0.24f; val tipY = minY + height * 0.18f
            s.path.reset(); s.path.moveTo(midX - width * 0.12f, maxY - height * 0.12f); s.path.lineTo(midX - width * 0.12f, midY + height * 0.05f); s.path.lineTo(tipX, tipY)
            canvas.drawPath(s.path, s.strokePaint); drawArrowHead(tipX, tipY, -PI * 0.28, headSize)
        }
        ManeuverType.SHARP_LEFT -> {
            val tipX = minX + width * 0.18f; val tipY = maxY - height * 0.30f
            s.path.reset(); s.path.moveTo(maxX - width * 0.22f, maxY - height * 0.12f); s.path.lineTo(maxX - width * 0.22f, minY + height * 0.26f); s.path.lineTo(tipX, tipY)
            canvas.drawPath(s.path, s.strokePaint); drawArrowHead(tipX, tipY, PI * 0.74, headSize)
        }
        ManeuverType.SHARP_RIGHT -> {
            val tipX = maxX - width * 0.18f; val tipY = maxY - height * 0.30f
            s.path.reset(); s.path.moveTo(minX + width * 0.22f, maxY - height * 0.12f); s.path.lineTo(minX + width * 0.22f, minY + height * 0.26f); s.path.lineTo(tipX, tipY)
            canvas.drawPath(s.path, s.strokePaint); drawArrowHead(tipX, tipY, PI * 0.26, headSize)
        }
        ManeuverType.U_TURN -> {
            val tipX = minX + width * 0.26f; val tipY = maxY - height * 0.24f; val arcY = minY + height * 0.36f; val r = width * 0.24f
            s.path.reset(); s.path.moveTo(maxX - width * 0.26f, maxY - height * 0.12f); s.path.lineTo(maxX - width * 0.26f, arcY)
            s.ovalF.set(midX - r, arcY - r, midX + r, arcY + r); s.path.arcTo(s.ovalF, 0f, -180f, false); s.path.lineTo(tipX, tipY)
            canvas.drawPath(s.path, s.strokePaint); drawArrowHead(tipX, tipY, PI / 2.0, headSize)
        }
        ManeuverType.ROUNDABOUT -> {
            s.ovalF.set(midX - width * 0.22f, midY - height * 0.22f, midX + width * 0.22f, midY + height * 0.22f)
            canvas.drawOval(s.ovalF, s.strokePaint)
            val tipY = minY + height * 0.10f
            canvas.drawLine(midX, midY - height * 0.22f, midX, tipY, s.strokePaint)
            drawArrowHead(midX, tipY, -PI / 2.0, headSize * 0.85f)
        }
        ManeuverType.EXIT_ROUNDABOUT -> {
            s.ovalF.set(midX - width * 0.24f, midY - height * 0.16f, midX + width * 0.18f, midY + height * 0.26f)
            canvas.drawOval(s.ovalF, s.strokePaint)
            val tipX = maxX - width * 0.10f; val tipY = minY + height * 0.14f
            canvas.drawLine(midX + width * 0.08f, midY - height * 0.10f, tipX, tipY, s.strokePaint)
            drawArrowHead(tipX, tipY, -PI / 4.0, headSize * 0.90f)
        }
        ManeuverType.DESTINATION -> {
            s.ovalF.set(midX - width * 0.26f, minY + height * 0.14f, midX + width * 0.26f, minY + height * 0.66f)
            canvas.drawOval(s.ovalF, s.strokePaint)
            s.ovalF.set(midX - width * 0.10f, minY + height * 0.30f, midX + width * 0.10f, minY + height * 0.50f)
            canvas.drawOval(s.ovalF, s.fillPaint)
            canvas.drawLine(midX, minY + height * 0.66f, midX, maxY - height * 0.10f, s.strokePaint)
        }
    }
}

// MARK: - Text & Formatting Helpers

internal fun FighterHUDRenderer.formatTime(timestampMillis: Long): String {
    val s = scratch
    s.date.time = timestampMillis
    return s.timeFormatter.format(s.date)
}

internal fun FighterHUDRenderer.normalizedHeadingInt(headingDegrees: Double): Int {
    if (!headingDegrees.isFinite()) return 0
    val norm = ((headingDegrees % 360.0) + 360.0) % 360.0
    return norm.safeRoundToInt() % 360
}

internal fun FighterHUDRenderer.measureTextWidth(text: String, style: FighterHUDTheme.FontStyle, size: Float): Float {
    val paint = scratch.textPaint
    FighterHUDTheme.applyFont(paint, style, size)
    return paint.measureText(text)
}

internal fun FighterHUDRenderer.drawText(
    text: String,
    x: Float,
    y: Float,
    style: FighterHUDTheme.FontStyle,
    size: Float,
    color: Int,
    alignment: FighterHUDRenderer.TextAlignment,
    canvas: Canvas,
    maxWidth: Float? = null,
    shadowRadius: Float = 0f,
    shadowColor: Int = 0,
    shadowDx: Float = 0f,
    shadowDy: Float = 0f
) {
    if (text.isEmpty()) return
    val s = scratch
    val (safeText, hadAnomaly) = FighterHUDRenderer.sanitizeDisplayText(text)
    if (hadAnomaly) onRenderAnomaly?.invoke(s.currentThemeTag.ifEmpty { "unknown" }, text)
    textCaptureHandler?.invoke(safeText)
    val paint = s.textPaint
    FighterHUDTheme.applyFont(paint, style, size)

    var displayText = safeText
    if (maxWidth != null && paint.measureText(displayText) > maxWidth && displayText.length > 2) {
        var end = displayText.length
        while (end > 2) {
            end--
            val candidate = displayText.substring(0, end) + "…"
            if (paint.measureText(candidate) <= maxWidth || end == 2) {
                displayText = candidate
                break
            }
        }
    }

    paint.textAlign = when (alignment) {
        FighterHUDRenderer.TextAlignment.LEFT -> Paint.Align.LEFT
        FighterHUDRenderer.TextAlignment.CENTER -> Paint.Align.CENTER
        FighterHUDRenderer.TextAlignment.RIGHT -> Paint.Align.RIGHT
    }
    paint.getFontMetrics(s.fontMetrics)
    val baselineY = y - s.fontMetrics.ascent
    paint.clearShadowLayer()
    paint.color = color
    canvas.drawText(displayText, x, baselineY, paint)
}
