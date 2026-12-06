package com.ninebotfighterhud.app.core.rendering

import android.graphics.Canvas
import android.graphics.LinearGradient
import android.graphics.Paint
import android.graphics.RadialGradient
import android.graphics.Shader
import com.ninebotfighterhud.app.core.models.AccelerationUnit
import com.ninebotfighterhud.app.core.models.HUDRenderState
import com.ninebotfighterhud.app.core.models.HUDThemeStyle
import com.ninebotfighterhud.app.core.models.TelemetrySourceBadge
import com.ninebotfighterhud.app.core.models.finiteOr
import com.ninebotfighterhud.app.core.models.safeRoundToInt
import com.ninebotfighterhud.app.core.navigation.CoordinateTransform
import java.util.Locale
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sin

/**
 * 6 套社区创意精选主题 + 全主题通用实时功率波形浮窗（与 iOS `NinebotDashV12Themes.swift` 1:1 像素级对齐）：
 * 16. `MOON`（月球）
 * 17. `LIGHT_DOTS`（光点）
 * 18. `POCKET_ARCADE`（掌上街机）
 * 19. `COIN_OP`（投币乐园）
 * 20. `WINDLINE`（风线）
 * 21. `ORBITAL_POST`（轨道哨站）
 */
internal fun FighterHUDRenderer.drawMoonTheme(state: HUDRenderState, canvas: Canvas) {
    val s = scratch
    val palette = FighterHUDTheme.palette(state)
    val stage = HUDResponsiveStage.resolve(state)
    val heroX = stage.heroCenterX
    val centerY = 204f
    val pInfo = formattedPowerReadout(state)
    val haloColor = when {
        pInfo.isRegen -> palette.accentRegen
        pInfo.fraction > 0.78f -> palette.accentDanger
        pInfo.fraction > 0.48f -> FighterHUDTheme.argb(0xFBBF24)
        else -> palette.accentPrimary
    }

    s.fillPaint.clearShadowLayer()
    s.fillPaint.shader = RadialGradient(
        heroX, centerY, 158f,
        intArrayOf(FighterHUDTheme.withAlpha(haloColor, 0.22f), FighterHUDTheme.withAlpha(haloColor, 0f)),
        floatArrayOf(88f / 158f, 1f),
        Shader.TileMode.CLAMP
    )
    canvas.drawCircle(heroX, centerY, 158f, s.fillPaint)
    s.fillPaint.shader = null

    s.strokePaint.shader = null
    s.strokePaint.pathEffect = null
    s.strokePaint.color = FighterHUDTheme.withAlpha(haloColor, 0.32f)
    s.strokePaint.strokeWidth = 2.0f
    canvas.drawCircle(heroX, centerY, 126f, s.strokePaint)

    drawPrecisionArcGauge(heroX, centerY, 118f, -90f, 360f, max(0.06f, pInfo.fraction), 6f, 0, 1.0f, haloColor, palette, drawNeedle = false, canvas = canvas)
    drawText("MOON HALO", heroX, centerY - 74f, FighterHUDTheme.FontStyle.MEDIUM_UI, 11f, palette.accentSecondary, FighterHUDRenderer.TextAlignment.CENTER, canvas)
    drawText(max(0, state.speedKmh.safeRoundToInt()).toString(), heroX, centerY - 46f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 102f, palette.textPrimary, FighterHUDRenderer.TextAlignment.CENTER, canvas)
    drawText("KM/H · ${pInfo.value}W", heroX, centerY + 62f, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 13f, haloColor, FighterHUDRenderer.TextAlignment.CENTER, canvas)

    drawCompactGForceStrip(state, heroX, 372f, 88f, palette, canvas)
    drawReactiveFooterBar(state, palette, canvas, accentOverride = haloColor)
}

internal fun FighterHUDRenderer.drawLightDotsTheme(state: HUDRenderState, canvas: Canvas) {
    val s = scratch
    val palette = FighterHUDTheme.palette(state)
    val stage = HUDResponsiveStage.resolve(state)
    val heroX = stage.heroCenterX
    val centerY = 204f
    val speedFrac = (state.speedKmh.finiteOr(0.0) / state.maxSpeedScale.kmh.toDouble()).toFloat().coerceIn(0f, 1f)
    val pInfo = formattedPowerReadout(state)
    val pulse = (0.82 + 0.18 * sin(state.animationTime.finiteOr(0.0) * 3.0)).toFloat()

    s.fillPaint.shader = null
    val dotCount = 36
    val startRad = 140.0 * PI / 180.0
    val sweepRad = 260.0 * PI / 180.0
    for (i in 0 until dotCount) {
        val t = i.toFloat() / (dotCount - 1).toFloat()
        val a = startRad + sweepRad * t
        val lit = t <= speedFrac + 0.01f && speedFrac > 0.01f
        val dotR = if (lit) 4.6f * pulse else 2.6f
        s.fillPaint.color = if (lit) (if (t >= 0.80f) palette.accentDanger else palette.accentPrimary) else palette.trackFill
        canvas.drawCircle(heroX + cos(a).toFloat() * 132f, centerY + sin(a).toFloat() * 132f, dotR, s.fillPaint)

        val pLit = t <= pInfo.fraction + 0.01f && pInfo.fraction > 0.01f
        val pDotR = if (pLit) 3.2f else 1.8f
        s.fillPaint.color = if (pLit) (if (pInfo.isRegen) palette.accentRegen else palette.accentSecondary) else palette.trackFill
        canvas.drawCircle(heroX + cos(a).toFloat() * 112f, centerY + sin(a).toFloat() * 112f, pDotR, s.fillPaint)
    }

    drawText("LIGHT DOTS", heroX, centerY - 68f, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 11f, palette.accentSecondary, FighterHUDRenderer.TextAlignment.CENTER, canvas)
    drawText(max(0, state.speedKmh.safeRoundToInt()).toString(), heroX, centerY - 44f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 102f, palette.textPrimary, FighterHUDRenderer.TextAlignment.CENTER, canvas)
    drawText("KM/H · ${pInfo.value}W", heroX, centerY + 62f, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 13.5f, palette.accentPrimary, FighterHUDRenderer.TextAlignment.CENTER, canvas)

    drawCompactGForceStrip(state, heroX, 372f, 88f, palette, canvas)
    drawReactiveFooterBar(state, palette, canvas)
}

internal fun FighterHUDRenderer.drawPocketArcadeTheme(state: HUDRenderState, canvas: Canvas) {
    val s = scratch
    val palette = FighterHUDTheme.palette(state)
    val stage = HUDResponsiveStage.resolve(state)
    val heroX = stage.heroCenterX
    val pInfo = formattedPowerReadout(state)
    val peakFrac = (max(0.0, state.peakPowerWatts.toDouble()) / effectiveOutputScaleWatts(state)).toFloat().coerceIn(0f, 1f)

    val frameX = if (stage.navActive) 236f else 28f
    val frameRight = if (stage.rightKeepoutActive) 604f else 820f
    s.fillPaint.shader = null
    s.fillPaint.color = palette.surfaceFill
    canvas.drawRect(frameX, 58f, frameRight, 280f, s.fillPaint)
    s.strokePaint.shader = null
    s.strokePaint.pathEffect = null
    s.strokePaint.color = palette.accentPrimary
    s.strokePaint.strokeWidth = 2.4f
    canvas.drawRect(frameX, 58f, frameRight, 280f, s.strokePaint)

    drawText("1P SCORE · ARCADE HUD", frameX + 14f, 68f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 11.5f, palette.accentPrimary, FighterHUDRenderer.TextAlignment.LEFT, canvas)
    drawText("LV.${state.maxSpeedScale.kmh}", frameRight - 14f, 68f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 11.5f, palette.accentSecondary, FighterHUDRenderer.TextAlignment.RIGHT, canvas)
    drawText(max(0, state.speedKmh.safeRoundToInt()).toString(), heroX, 92f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 120f, palette.accentPrimary, FighterHUDRenderer.TextAlignment.CENTER, canvas)
    drawText("KM/H · PWR ${pInfo.value}W", heroX, 250f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 14f, palette.textPrimary, FighterHUDRenderer.TextAlignment.CENTER, canvas)

    drawSegmentedEnergyBar(28f, 310f, if (state.showPowerWaveformCard) 556f else 792f, 22f, 20, pInfo.fraction, peakFrac, pInfo.isRegen, slanted = false, palette = palette, canvas = canvas)
    drawCompactGForceStrip(state, heroX, 364f, 92f, palette, canvas)
    drawReactiveFooterBar(state, palette, canvas)
}

internal fun FighterHUDRenderer.drawCoinOpTheme(state: HUDRenderState, canvas: Canvas) {
    val s = scratch
    val palette = FighterHUDTheme.palette(state)
    val stage = HUDResponsiveStage.resolve(state)
    val heroX = stage.heroCenterX
    val pInfo = formattedPowerReadout(state)
    val peakFrac = (max(0.0, state.peakPowerWatts.toDouble()) / effectiveOutputScaleWatts(state)).toFloat().coerceIn(0f, 1f)

    s.strokePaint.shader = null
    s.strokePaint.pathEffect = null
    s.strokePaint.color = FighterHUDTheme.withAlpha(palette.accentPrimary, 0.22f)
    s.strokePaint.strokeWidth = 1.5f
    for (i in 0 until 5) {
        val y = 296f + i * 24f
        canvas.drawLine(20f, y, 828f, y, s.strokePaint)
    }
    for (k in -4..4) {
        canvas.drawLine(heroX + k * 44f, 296f, heroX + k * 110f, 396f, s.strokePaint)
    }

    drawText("INSERT COIN · CREDIT 01", heroX, 58f, FighterHUDTheme.FontStyle.BOLD_ITALIC_UI, 12f, palette.accentSecondary, FighterHUDRenderer.TextAlignment.CENTER, canvas)
    drawText(max(0, state.speedKmh.safeRoundToInt()).toString(), heroX, 84f, FighterHUDTheme.FontStyle.HEAVY_ITALIC_DISPLAY, 132f, palette.textPrimary, FighterHUDRenderer.TextAlignment.CENTER, canvas)
    drawText("KM/H · ${pInfo.value}W", heroX, 224f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 15f, palette.accentPrimary, FighterHUDRenderer.TextAlignment.CENTER, canvas)

    drawSegmentedEnergyBar(28f, 312f, if (state.showPowerWaveformCard) 556f else 792f, 18f, 24, pInfo.fraction, peakFrac, pInfo.isRegen, slanted = true, palette = palette, canvas = canvas)
    drawCompactGForceStrip(state, heroX, 368f, 90f, palette, canvas)
    drawReactiveFooterBar(state, palette, canvas)
}

internal fun FighterHUDRenderer.drawWindlineTheme(state: HUDRenderState, canvas: Canvas) {
    val s = scratch
    val palette = FighterHUDTheme.palette(state)
    val stage = HUDResponsiveStage.resolve(state)
    val heroX = stage.heroCenterX
    val speedFrac = (state.speedKmh.finiteOr(0.0) / state.maxSpeedScale.kmh.toDouble()).toFloat().coerceIn(0f, 1f)
    val pInfo = formattedPowerReadout(state)
    val phase = (state.animationTime.finiteOr(0.0) * (1.8 + speedFrac * 4.0)).toFloat()

    val xStart = if (stage.navActive) 232f else 20f
    val xEnd = if (stage.rightKeepoutActive) 610f else 828f
    s.strokePaint.shader = null
    s.strokePaint.pathEffect = null
    s.strokePaint.strokeWidth = 2.0f
    for (idx in 0 until 5) {
        val baseY = 96f + idx * 48f
        val amp = 6f + speedFrac * 14f
        s.path.reset()
        for (st in 0..32) {
            val u = st / 32f
            val x = xStart + (xEnd - xStart) * u
            val y = baseY + sin(u * PI * 3.0 - phase + idx * 0.7).toFloat() * amp
            if (st == 0) s.path.moveTo(x, y) else s.path.lineTo(x, y)
        }
        s.strokePaint.color = FighterHUDTheme.withAlpha(palette.accentPrimary, 0.18f + (idx % 3) * 0.12f)
        canvas.drawPath(s.path, s.strokePaint)
    }

    drawText("WINDLINE AERO", heroX, 66f, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 11.5f, palette.accentSecondary, FighterHUDRenderer.TextAlignment.CENTER, canvas)
    drawText(max(0, state.speedKmh.safeRoundToInt()).toString(), heroX, 92f, FighterHUDTheme.FontStyle.HEAVY_ITALIC_DISPLAY, 128f, palette.textPrimary, FighterHUDRenderer.TextAlignment.CENTER, canvas)
    drawText("KM/H", heroX, 228f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 12.5f, palette.accentPrimary, FighterHUDRenderer.TextAlignment.CENTER, canvas)

    val barW = if (state.showPowerWaveformCard) 556f else 792f
    s.fillPaint.shader = null
    s.fillPaint.color = palette.trackFill
    s.rectF.set(28f, 318f, 28f + barW, 330f)
    canvas.drawRoundRect(s.rectF, 6f, 6f, s.fillPaint)
    val fillW = barW * pInfo.fraction
    if (fillW > 2f) {
        s.fillPaint.color = if (pInfo.isRegen) palette.accentRegen else palette.accentPrimary
        s.rectF.set(28f, 318f, 28f + fillW, 330f)
        canvas.drawRoundRect(s.rectF, 6f, 6f, s.fillPaint)
    }
    drawText("POWER ${pInfo.value} W", 28f, 294f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 16f, powerColor(pInfo.isRegen, pInfo.fraction, state.powerWatts != null, palette), FighterHUDRenderer.TextAlignment.LEFT, canvas)

    drawCompactGForceStrip(state, heroX, 368f, 92f, palette, canvas)
    drawReactiveFooterBar(state, palette, canvas)
}

internal fun FighterHUDRenderer.drawOrbitalPostTheme(state: HUDRenderState, canvas: Canvas) {
    val s = scratch
    val palette = FighterHUDTheme.palette(state)
    val stage = HUDResponsiveStage.resolve(state)
    val heroX = stage.heroCenterX
    val centerY = 204f
    val speedFrac = (state.speedKmh.finiteOr(0.0) / state.maxSpeedScale.kmh.toDouble()).toFloat().coerceIn(0f, 1f)
    val pInfo = formattedPowerReadout(state)

    s.strokePaint.shader = null
    s.strokePaint.pathEffect = s.orbitalDashEffect
    s.strokePaint.color = FighterHUDTheme.withAlpha(palette.accentSecondary, 0.28f)
    s.strokePaint.strokeWidth = 1.6f
    canvas.drawCircle(heroX, centerY, 134f, s.strokePaint)
    s.strokePaint.pathEffect = null

    drawPrecisionArcGauge(heroX, centerY, 120f, 135f, 270f, speedFrac, 8.5f, 10, 0.80f, palette.accentPrimary, palette, drawNeedle = false, canvas = canvas)
    drawPrecisionArcGauge(heroX, centerY, 102f, 145f, 250f, pInfo.fraction, 4.5f, 0, 0.82f, if (pInfo.isRegen) palette.accentRegen else palette.accentSecondary, palette, drawNeedle = false, canvas = canvas)

    drawText("ORBITAL POST", heroX, centerY - 68f, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 10.5f, palette.accentSecondary, FighterHUDRenderer.TextAlignment.CENTER, canvas)
    drawText(max(0, state.speedKmh.safeRoundToInt()).toString(), heroX, centerY - 46f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 96f, palette.textPrimary, FighterHUDRenderer.TextAlignment.CENTER, canvas)
    drawText("KM/H · ${pInfo.value}W", heroX, centerY + 56f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 13.5f, palette.accentPrimary, FighterHUDRenderer.TextAlignment.CENTER, canvas)

    drawCompactGForceStrip(state, heroX, 372f, 90f, palette, canvas)
    drawReactiveFooterBar(state, palette, canvas)
}

internal fun FighterHUDRenderer.drawPowerWaveformOverlay(state: HUDRenderState, canvas: Canvas) {
    val s = scratch
    val palette = FighterHUDTheme.palette(state)
    val pInfo = formattedPowerReadout(state)
    val maxW = effectiveOutputScaleWatts(state)
    val maxRegen = effectiveRegenScaleWatts(state)

    val left = 604f; val top = 282f; val width = 230f; val height = 100f
    s.rectF.set(left, top, left + width, top + height)
    s.fillPaint.shader = null
    s.fillPaint.color = palette.surfaceFill
    canvas.drawRoundRect(s.rectF, 12f, 12f, s.fillPaint)
    s.strokePaint.shader = null
    s.strokePaint.pathEffect = null
    s.strokePaint.color = palette.surfaceStroke
    s.strokePaint.strokeWidth = 1.5f
    canvas.drawRoundRect(s.rectF, 12f, 12f, s.strokePaint)

    drawText("实时功率波形", left + 10f, top + 7f, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 10.5f, palette.textMuted, FighterHUDRenderer.TextAlignment.LEFT, canvas)
    drawText("${pInfo.value}W", left + width - 10f, top + 6f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 12.5f, powerColor(pInfo.isRegen, pInfo.fraction, state.powerWatts != null, palette), FighterHUDRenderer.TextAlignment.RIGHT, canvas)

    val plotL = left + 10f; val plotT = top + 26f; val plotW = width - 20f; val plotH = height - 34f
    val zeroY = plotT + plotH * 0.72f

    s.strokePaint.pathEffect = s.waveformDashEffect
    s.strokePaint.color = FighterHUDTheme.withAlpha(palette.textMuted, 0.45f)
    s.strokePaint.strokeWidth = 1.0f
    canvas.drawLine(plotL, zeroY, plotL + plotW, zeroY, s.strokePaint)
    s.strokePaint.pathEffect = null

    val samples = state.powerHistoryWatts
    if (samples.size >= 2) {
        s.path.reset()
        val count = samples.size
        for (idx in samples.indices) {
            val w = samples[idx]
            val x = plotL + plotW * idx.toFloat() / (count - 1).toFloat()
            val y = if (w >= 0) {
                zeroY - min(1.0, w / maxW).toFloat() * (zeroY - plotT)
            } else {
                zeroY + min(1.0, abs(w.toDouble()) / maxRegen).toFloat() * (plotT + plotH - zeroY)
            }
            if (idx == 0) s.path.moveTo(x, y) else s.path.lineTo(x, y)
        }
        s.strokePaint.color = if (pInfo.isRegen) palette.accentRegen else palette.accentPrimary
        s.strokePaint.strokeWidth = 2.2f
        s.strokePaint.strokeCap = Paint.Cap.ROUND
        s.strokePaint.strokeJoin = Paint.Join.ROUND
        canvas.drawPath(s.path, s.strokePaint)
    } else {
        drawText("等待功率采样...", plotL + plotW * 0.5f, plotT + plotH * 0.5f - 6f, FighterHUDTheme.FontStyle.MEDIUM_UI, 10.5f, palette.textMuted, FighterHUDRenderer.TextAlignment.CENTER, canvas)
    }
}

// MARK: - 22. Pure Map (全屏地图 · 与 iOS drawPureMapTheme 1:1 像素级对齐)

private fun pureMapRotX(cx: Float, ux: Float, uy: Float, cosH: Float, sinH: Float): Float = cx + ux * cosH + uy * sinH
private fun pureMapRotY(cy: Float, ux: Float, uy: Float, cosH: Float, sinH: Float): Float = cy - ux * sinH + uy * cosH

private fun FighterHUDRenderer.fillPureMapQuad(
    cx: Float, cy: Float,
    x0: Float, y0: Float, w: Float, h: Float,
    cosH: Float, sinH: Float,
    color: Int,
    canvas: Canvas
) {
    val s = scratch
    s.path.reset()
    s.path.moveTo(pureMapRotX(cx, x0, y0, cosH, sinH), pureMapRotY(cy, x0, y0, cosH, sinH))
    s.path.lineTo(pureMapRotX(cx, x0 + w, y0, cosH, sinH), pureMapRotY(cy, x0 + w, y0, cosH, sinH))
    s.path.lineTo(pureMapRotX(cx, x0 + w, y0 + h, cosH, sinH), pureMapRotY(cy, x0 + w, y0 + h, cosH, sinH))
    s.path.lineTo(pureMapRotX(cx, x0, y0 + h, cosH, sinH), pureMapRotY(cy, x0, y0 + h, cosH, sinH))
    s.path.close()
    s.fillPaint.shader = null
    s.fillPaint.color = color
    canvas.drawPath(s.path, s.fillPaint)
}

private fun FighterHUDRenderer.drawPureMapRoad(
    cx: Float, cy: Float,
    x1: Float, y1: Float, x2: Float, y2: Float,
    cosH: Float, sinH: Float,
    casingColor: Int, fillColor: Int,
    casingW: Float, fillW: Float,
    canvas: Canvas
) {
    val s = scratch
    val ax = pureMapRotX(cx, x1, y1, cosH, sinH)
    val ay = pureMapRotY(cy, x1, y1, cosH, sinH)
    val bx = pureMapRotX(cx, x2, y2, cosH, sinH)
    val by = pureMapRotY(cy, x2, y2, cosH, sinH)
    s.strokePaint.shader = null
    s.strokePaint.pathEffect = null
    s.strokePaint.strokeCap = Paint.Cap.BUTT
    s.strokePaint.color = casingColor
    s.strokePaint.strokeWidth = casingW
    canvas.drawLine(ax, ay, bx, by, s.strokePaint)
    s.strokePaint.color = fillColor
    s.strokePaint.strokeWidth = fillW
    canvas.drawLine(ax, ay, bx, by, s.strokePaint)
}

private fun FighterHUDRenderer.drawProceduralPureMapBackdrop(
    state: HUDRenderState,
    riderX: Float, riderY: Float,
    isLight: Boolean,
    canvas: Canvas
) {
    val s = scratch
    val sc = 1.12f
    val tileP = 640f * sc
    val rad = state.headingDegrees.finiteOr(0.0) * PI / 180.0
    val cosH = cos(rad).toFloat()
    val sinH = sin(rad).toFloat()

    val distMeters = max(0.0, state.tripDistanceKm.finiteOr(0.0)).toFloat() * 1000f
    val scrollPx = distMeters * 0.44f * sc
    val camU = (((scrollPx * sinH) % tileP) + tileP) % tileP
    val camV = (((-scrollPx * cosH) % tileP) + tileP) % tileP

    val parkFill = FighterHUDTheme.argb(if (isLight) 0xD4EFCE else 0x10261F)
    val parkAccent = FighterHUDTheme.argb(if (isLight) 0xC4E7BD else 0x143328)
    val blockFill = FighterHUDTheme.argb(if (isLight) 0xEBE7DE else 0x141D2E)
    val riverBank = FighterHUDTheme.argb(if (isLight) 0x8EC4F8 else 0x132B47)
    val riverWater = FighterHUDTheme.argb(if (isLight) 0xA9D6FF else 0x1B3B60)

    val minorCase = FighterHUDTheme.argb(if (isLight) 0xD6D1C6 else 0x1E293B)
    val majorCase = FighterHUDTheme.argb(if (isLight) 0xC4BEB2 else 0x263449)
    val roadFill = FighterHUDTheme.argb(if (isLight) 0xFFFFFF else 0x2B3A52)
    val hwyCase = FighterHUDTheme.argb(if (isLight) 0xE2A438 else 0x8A5A1E)
    val hwyFill = FighterHUDTheme.argb(if (isLight) 0xFFDF7E else 0xC98A2E)

    for (ty in -1..1) {
        for (tx in -1..1) {
            val ox = tx * tileP - camU
            val oy = ty * tileP - camV
            fillPureMapQuad(riderX, riderY, ox + 22f * sc, oy + 22f * sc, 116f * sc, 116f * sc, cosH, sinH, parkFill, canvas)
            fillPureMapQuad(riderX, riderY, ox + 42f * sc, oy + 44f * sc, 68f * sc, 58f * sc, cosH, sinH, parkAccent, canvas)
            fillPureMapQuad(riderX, riderY, ox + 344f * sc, oy + 342f * sc, 120f * sc, 118f * sc, cosH, sinH, parkFill, canvas)
            fillPureMapQuad(riderX, riderY, ox + 178f * sc, oy + 26f * sc, 124f * sc, 110f * sc, cosH, sinH, blockFill, canvas)
            fillPureMapQuad(riderX, riderY, ox + 346f * sc, oy + 28f * sc, 116f * sc, 106f * sc, cosH, sinH, blockFill, canvas)
            fillPureMapQuad(riderX, riderY, ox + 26f * sc, oy + 182f * sc, 112f * sc, 118f * sc, cosH, sinH, blockFill, canvas)
            fillPureMapQuad(riderX, riderY, ox + 502f * sc, oy + 184f * sc, 112f * sc, 116f * sc, cosH, sinH, blockFill, canvas)
            fillPureMapQuad(riderX, riderY, ox + 180f * sc, oy + 344f * sc, 120f * sc, 114f * sc, cosH, sinH, blockFill, canvas)
        }
    }

    s.strokePaint.shader = null
    s.strokePaint.pathEffect = null
    s.strokePaint.strokeCap = Paint.Cap.ROUND
    s.strokePaint.strokeJoin = Paint.Join.ROUND
    for (ty in -1..1) {
        val oy = ty * tileP - camV + 528f * sc
        s.path.reset()
        val steps = 28
        val xStart = -tileP - camU
        val xSpan = tileP * 3f
        for (i in 0..steps) {
            val u = xStart + xSpan * (i.toFloat() / steps)
            val wavePhase = ((u + camU) / tileP) * PI * 2.0
            val v = oy + sin(wavePhase).toFloat() * 34f * sc
            val px = pureMapRotX(riderX, u, v, cosH, sinH)
            val py = pureMapRotY(riderY, u, v, cosH, sinH)
            if (i == 0) s.path.moveTo(px, py) else s.path.lineTo(px, py)
        }
        s.strokePaint.color = riverBank
        s.strokePaint.strokeWidth = 28f * sc
        canvas.drawPath(s.path, s.strokePaint)
        s.strokePaint.color = riverWater
        s.strokePaint.strokeWidth = 23f * sc
        canvas.drawPath(s.path, s.strokePaint)
    }

    val spanLo = -tileP - camU
    val spanHi = tileP * 2f - camU
    val vSpanLo = -tileP - camV
    val vSpanHi = tileP * 2f - camV

    for (k in -4..8) {
        if (k % 2 == 0) continue
        val posU = k * 160f * sc - camU
        val posV = k * 160f * sc - camV
        drawPureMapRoad(riderX, riderY, posU, vSpanLo, posU, vSpanHi, cosH, sinH, minorCase, roadFill, max(5f, 8.5f * sc), max(3.4f, 6.2f * sc), canvas)
        drawPureMapRoad(riderX, riderY, spanLo, posV, spanHi, posV, cosH, sinH, minorCase, roadFill, max(5f, 8.5f * sc), max(3.4f, 6.2f * sc), canvas)
    }
    for (k in -2..4) {
        val posU = k * 320f * sc - camU
        val posV = k * 320f * sc - camV
        drawPureMapRoad(riderX, riderY, posU, vSpanLo, posU, vSpanHi, cosH, sinH, majorCase, roadFill, max(9f, 15f * sc), max(6.8f, 11.8f * sc), canvas)
        if (k % 2 != 0) {
            drawPureMapRoad(riderX, riderY, spanLo, posV, spanHi, posV, cosH, sinH, hwyCase, hwyFill, max(10.5f, 17.5f * sc), max(8f, 13.5f * sc), canvas)
        } else {
            drawPureMapRoad(riderX, riderY, spanLo, posV, spanHi, posV, cosH, sinH, majorCase, roadFill, max(9f, 15f * sc), max(6.8f, 11.8f * sc), canvas)
        }
    }
}

private fun FighterHUDRenderer.drawPureMapRouteRibbon(
    state: HUDRenderState,
    riderX: Float, riderY: Float,
    isLight: Boolean,
    hasLiveTile: Boolean,
    displayScale: Float,
    palette: HUDThemePalette,
    canvas: Canvas
) {
    val nav = state.navState
    val origin = (if (nav.isLocationSnapped) nav.matchedLocationGCJ02 else null) ?: nav.currentLocationGCJ02
    if (!nav.isNavigating || origin == null || nav.upcomingPolylineGCJ02.size < 2) return

    val s = scratch
    val headingRad = state.headingDegrees.finiteOr(0.0) * PI / 180.0
    val cosH = cos(headingRad)
    val sinH = sin(headingRad)
    val effectiveMPP = max(0.25, nav.mapMetersPerPixel / max(0.35, displayScale.toDouble()))

    val xs = FloatArray(nav.upcomingPolylineGCJ02.size)
    val ys = FloatArray(nav.upcomingPolylineGCJ02.size)
    s.path.reset()
    for (idx in nav.upcomingPolylineGCJ02.indices) {
        val (east, north) = CoordinateTransform.localOffsetMeters(origin, nav.upcomingPolylineGCJ02[idx])
        val px = riderX + ((east * cosH - north * sinH) / effectiveMPP).toFloat()
        val py = riderY - ((east * sinH + north * cosH) / effectiveMPP).toFloat()
        xs[idx] = px
        ys[idx] = py
        if (idx == 0) s.path.moveTo(px, py) else s.path.lineTo(px, py)
    }

    s.strokePaint.shader = null
    s.strokePaint.pathEffect = null
    s.strokePaint.strokeCap = Paint.Cap.ROUND
    s.strokePaint.strokeJoin = Paint.Join.ROUND

    if (!hasLiveTile) {
        s.strokePaint.color = FighterHUDTheme.argb(if (isLight) 0xC0BAAE else 0x1E293B, 0.92f)
        s.strokePaint.strokeWidth = 24f
        canvas.drawPath(s.path, s.strokePaint)
        s.strokePaint.color = FighterHUDTheme.argb(if (isLight) 0xFFFFFF else 0x2B3A52, 0.96f)
        s.strokePaint.strokeWidth = 19f
        canvas.drawPath(s.path, s.strokePaint)
    }

    val outerCol = if (nav.isOffRoute) FighterHUDTheme.argb(0xBA5E08, 0.95f) else FighterHUDTheme.argb(0x007E52, 0.95f)
    val innerCol = if (nav.isOffRoute) FighterHUDTheme.argb(0xF59E0B, 0.98f) else FighterHUDTheme.argb(0x00BA76, 0.98f)
    s.strokePaint.color = outerCol
    s.strokePaint.strokeWidth = 14f
    canvas.drawPath(s.path, s.strokePaint)
    s.strokePaint.color = innerCol
    s.strokePaint.strokeWidth = 9.8f
    canvas.drawPath(s.path, s.strokePaint)

    val chevronPhase = ((abs(state.animationTime.finiteOr(0.0)) % 1.6) / 1.6).toFloat()
    val spacing = 42f
    var accum = chevronPhase * spacing
    val chevSize = 4f
    s.strokePaint.color = FighterHUDTheme.argb(0xFFFFFF, 0.92f)
    s.strokePaint.strokeWidth = 2f
    for (i in 0 until xs.size - 1) {
        val dx = xs[i + 1] - xs[i]
        val dy = ys[i + 1] - ys[i]
        val segLen = hypot(dx, dy)
        if (segLen < 2f) continue
        val ux = dx / segLen
        val uy = dy / segLen
        val nx = -uy
        val ny = ux
        var distAlong = spacing - accum
        while (distAlong <= segLen) {
            val cx = xs[i] + ux * distAlong
            val cy = ys[i] + uy * distAlong
            s.auxPath.reset()
            s.auxPath.moveTo(cx - ux * chevSize + nx * chevSize * 0.88f, cy - uy * chevSize + ny * chevSize * 0.88f)
            s.auxPath.lineTo(cx + ux * chevSize * 0.65f, cy + uy * chevSize * 0.65f)
            s.auxPath.lineTo(cx - ux * chevSize - nx * chevSize * 0.88f, cy - uy * chevSize - ny * chevSize * 0.88f)
            canvas.drawPath(s.auxPath, s.strokePaint)
            distAlong += spacing
        }
        accum = (accum + segLen) % spacing
    }

    s.fillPaint.shader = null
    if (xs.size >= 2) {
        s.fillPaint.color = palette.accentPrimary
        canvas.drawCircle(xs[1], ys[1], 7f, s.fillPaint)
        s.fillPaint.color = FighterHUDTheme.HUD_WHITE
        canvas.drawCircle(xs[1], ys[1], 3.6f, s.fillPaint)
    }
    val last = xs.size - 1
    s.fillPaint.color = FighterHUDTheme.withAlpha(palette.accentDanger, 0.28f)
    canvas.drawCircle(xs[last], ys[last], 10f, s.fillPaint)
    s.fillPaint.color = palette.accentDanger
    canvas.drawCircle(xs[last], ys[last], 6f, s.fillPaint)
    s.fillPaint.color = FighterHUDTheme.HUD_WHITE
    canvas.drawCircle(xs[last], ys[last], 2.6f, s.fillPaint)
}

internal fun FighterHUDRenderer.drawPureMapTheme(state: HUDRenderState, canvas: Canvas) {
    val s = scratch
    val palette = FighterHUDTheme.palette(state)
    val isLight = !palette.isDark
    val riderX = 492f
    val riderY = 306f
    val speedFrac = (state.speedKmh.finiteOr(0.0) / state.maxSpeedScale.kmh.toDouble()).toFloat().coerceIn(0f, 1f)
    val pInfo = formattedPowerReadout(state)
    val outFrac = if (pInfo.isRegen) 0f else pInfo.fraction
    val regFrac = if (pInfo.isRegen) pInfo.fraction else 0f
    val peakFrac = (max(0.0, state.peakPowerWatts.toDouble()) / effectiveOutputScaleWatts(state)).toFloat().coerceIn(0f, 1f)

    // Pass 1: 全屏地图底图（0..848 × 0..480 穿透九号避让窗，绝不挖黑）
    s.fillPaint.shader = null
    s.fillPaint.color = FighterHUDTheme.argb(if (isLight) 0xF5F3EC else 0x0B1220)
    canvas.drawRect(0f, 0f, FighterHUDTheme.BASE_WIDTH, FighterHUDTheme.BASE_HEIGHT, s.fillPaint)

    var drewLiveTile = false
    var activeDisplayScale = 1.55f
    val mapBmp = state.navState.mapSnapshotBitmap
    if (!state.navState.isWeakNetwork && mapBmp != null && !mapBmp.isRecycled) {
        // 高清 2x 底图（1280×1280）1:1 像素对齐渲染，杜绝拉伸模糊；旧 512px 兜底图维持 1.55x
        activeDisplayScale = if (mapBmp.width >= 900) 1.0f else 1.55f
        drewLiveTile = drawAlignedStreetMapAndRoute(
            state = state,
            riderX = riderX,
            riderY = riderY,
            displayScale = activeDisplayScale,
            accentColor = palette.accentSecondary,
            isLight = isLight,
            glowWidth = 16f,
            coreWidth = 10f,
            innerWidth = 3.2f,
            canvas = canvas,
            allowFreeCruiseMap = true,
            drawRouteOverlay = false
        )
    }
    if (!drewLiveTile) {
        drawProceduralPureMapBackdrop(state, riderX, riderY, isLight, canvas)
    }
    drawPureMapRouteRibbon(
        state = state,
        riderX = riderX,
        riderY = riderY,
        isLight = isLight,
        hasLiveTile = drewLiveTile,
        displayScale = activeDisplayScale,
        palette = palette,
        canvas = canvas
    )

    // 骑行者呼吸光环 + 前方视野锥 + 导航指针圆盘
    val breath = (0.5 + 0.5 * sin(state.animationTime.finiteOr(0.0) * 2.24)).toFloat()
    val haloR = 30f + 7.5f * breath
    s.fillPaint.shader = null
    s.fillPaint.color = FighterHUDTheme.withAlpha(palette.accentPrimary, 0.12f + 0.07f * breath)
    canvas.drawCircle(riderX, riderY, haloR, s.fillPaint)
    s.strokePaint.shader = null
    s.strokePaint.pathEffect = null
    s.strokePaint.color = FighterHUDTheme.withAlpha(palette.accentPrimary, 0.24f + 0.12f * breath)
    s.strokePaint.strokeWidth = 1.6f
    canvas.drawCircle(riderX, riderY, haloR, s.strokePaint)

    canvas.save()
    s.path.reset()
    s.path.moveTo(riderX, riderY - 4f)
    s.path.lineTo(riderX - 26f, riderY - 68f)
    s.path.lineTo(riderX + 26f, riderY - 68f)
    s.path.close()
    canvas.clipPath(s.path)
    s.fillPaint.shader = LinearGradient(
        riderX, riderY - 4f, riderX, riderY - 68f,
        intArrayOf(FighterHUDTheme.withAlpha(palette.accentPrimary, 0.32f), FighterHUDTheme.withAlpha(palette.accentPrimary, 0f)),
        floatArrayOf(0f, 1f),
        Shader.TileMode.CLAMP
    )
    canvas.drawRect(riderX - 28f, riderY - 70f, riderX + 28f, riderY - 2f, s.fillPaint)
    s.fillPaint.shader = null
    canvas.restore()

    s.fillPaint.color = FighterHUDTheme.argb(0x0E1A2E, 0.20f)
    canvas.drawCircle(riderX, riderY + 2f, 17f, s.fillPaint)
    s.fillPaint.color = FighterHUDTheme.argb(if (isLight) 0xFFFFFF else 0x0F172A, 0.98f)
    canvas.drawCircle(riderX, riderY, 16f, s.fillPaint)
    s.strokePaint.color = FighterHUDTheme.withAlpha(palette.accentPrimary, 0.36f)
    s.strokePaint.strokeWidth = 1.6f
    canvas.drawCircle(riderX, riderY, 16f, s.strokePaint)

    s.path.reset()
    s.path.moveTo(riderX, riderY - 10.5f)
    s.path.lineTo(riderX + 7.8f, riderY + 7.2f)
    s.path.lineTo(riderX, riderY + 3.4f)
    s.path.lineTo(riderX - 7.8f, riderY + 7.2f)
    s.path.close()
    s.fillPaint.color = palette.accentPrimary
    canvas.drawPath(s.path, s.fillPaint)

    // 左侧无框羽化渐隐遮罩
    val featherW = 344f
    val featherHex = if (isLight) 0xFAFBFD else 0x080E1A
    s.fillPaint.shader = LinearGradient(
        0f, 240f, featherW, 240f,
        intArrayOf(
            FighterHUDTheme.argb(featherHex, 0.95f),
            FighterHUDTheme.argb(featherHex, 0.86f),
            FighterHUDTheme.argb(featherHex, 0.44f),
            FighterHUDTheme.argb(featherHex, 0f)
        ),
        floatArrayOf(0f, 0.56f, 0.80f, 1f),
        Shader.TileMode.CLAMP
    )
    canvas.drawRect(0f, 0f, featherW, FighterHUDTheme.BASE_HEIGHT, s.fillPaint)
    s.fillPaint.shader = null

    // Pass 2: 信息层软裁出九号避让窗
    canvas.save()
    clipOutNinebotKeepouts(state, canvas)
    try {
        val hudL = 20f
        val hudR = 248f
        val hudW = hudR - hudL

        if (palette.isDark) {
            drawText(formatTime(state.timestampMillis), hudL, 52f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 19f, palette.textPrimary, FighterHUDRenderer.TextAlignment.LEFT, canvas)
        } else {
            drawText("全屏导航", hudL, 54f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 14f, palette.accentPrimary, FighterHUDRenderer.TextAlignment.LEFT, canvas)
        }
        val dotColor = when {
            state.bmsHasAlarm -> palette.accentDanger
            state.sourceBadge == TelemetrySourceBadge.MOCK -> palette.accentRegen
            state.bmsConnected -> palette.accentPrimary
            state.gpsLocked -> palette.accentWarn
            else -> palette.textMuted
        }
        s.fillPaint.color = dotColor
        canvas.drawCircle(hudR - 4.2f, 62.8f, 3.8f, s.fillPaint)
        drawText(state.sourceBadge.label, hudR - 14f, 55f, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 12f, palette.textSecondary, FighterHUDRenderer.TextAlignment.RIGHT, canvas)

        val speedStr = max(0, state.speedKmh.safeRoundToInt()).toString()
        val speedColor = when {
            pInfo.isRegen -> palette.accentRegen
            state.isRedline -> palette.accentDanger
            else -> palette.textPrimary
        }
        drawText(speedStr, hudL - 2f, 78f, FighterHUDTheme.FontStyle.HEAVY_ITALIC_DISPLAY, 108f, speedColor, FighterHUDRenderer.TextAlignment.LEFT, canvas)
        drawText("km/h", hudR, 170f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 14f, palette.textSecondary, FighterHUDRenderer.TextAlignment.RIGHT, canvas)

        val speedBarY = 204f
        s.strokePaint.strokeCap = Paint.Cap.ROUND
        s.strokePaint.color = palette.trackFill
        s.strokePaint.strokeWidth = 4f
        canvas.drawLine(hudL, speedBarY, hudR, speedBarY, s.strokePaint)
        if (speedFrac > 0.01f) {
            s.strokePaint.color = if (pInfo.isRegen) palette.accentRegen else (if (state.isRedline) palette.accentDanger else palette.accentPrimary)
            canvas.drawLine(hudL, speedBarY, hudL + hudW * speedFrac, speedBarY, s.strokePaint)
        }

        val nav = state.navState
        if (nav.isNavigating) {
            val badgeCol = if (nav.isOffRoute) palette.accentWarn else palette.accentPrimary
            s.rectF.set(hudL, 224f, hudL + 42f, 266f)
            s.fillPaint.color = badgeCol
            canvas.drawRoundRect(s.rectF, 10f, 10f, s.fillPaint)
            drawManeuverIcon(nav.maneuver, hudL + 6f, 230f, 30f, 30f, 3.6f, FighterHUDTheme.HUD_WHITE, canvas)
            drawText(if (nav.isOffRoute) "偏航重算" else nav.formattedTurnDistance, hudL + 52f, 220f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 25f, palette.textPrimary, FighterHUDRenderer.TextAlignment.LEFT, canvas, maxWidth = hudR - hudL - 52f)
            val roadSub = if (nav.roadName.isEmpty()) nav.actionText else "${nav.maneuver.chineseVerb} ${nav.roadName}"
            drawText(roadSub, hudL + 52f, 250f, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 13.5f, palette.textSecondary, FighterHUDRenderer.TextAlignment.LEFT, canvas, maxWidth = hudR - hudL - 52f)
            drawText("${nav.formattedRemainingDistance} · ${if (nav.isWeakNetwork) "弱网" else nav.formattedETA}", hudL, 276f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 13f, badgeCol, FighterHUDRenderer.TextAlignment.LEFT, canvas, maxWidth = hudW)
        } else {
            drawText("${state.compassCardinal} ${normalizedHeadingInt(state.headingDegrees)}°", hudL, 230f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 24f, palette.textPrimary, FighterHUDRenderer.TextAlignment.LEFT, canvas)
            drawText("实时街景巡航", hudL, 262f, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 13f, palette.textMuted, FighterHUDRenderer.TextAlignment.LEFT, canvas)
        }

        val pCol = powerColor(pInfo.isRegen, pInfo.fraction, state.powerWatts != null, palette)
        val pLabel = if (pInfo.isRegen) "动能回收" else (if (state.peakPowerWatts >= 50) "功率 · 峰${state.peakPowerWatts}W" else "实时功率")
        drawText(pLabel, hudL, 322f, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 12f, palette.textMuted, FighterHUDRenderer.TextAlignment.LEFT, canvas)
        drawText("${pInfo.value} W", hudR, 314f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 22f, pCol, FighterHUDRenderer.TextAlignment.RIGHT, canvas)

        val loadBarY = 350f
        val originX = hudL + hudW * 0.26f
        s.strokePaint.strokeCap = Paint.Cap.ROUND
        s.strokePaint.color = palette.trackFill
        s.strokePaint.strokeWidth = 3.6f
        canvas.drawLine(hudL, loadBarY, hudR, loadBarY, s.strokePaint)
        if (outFrac > 0.01f) {
            s.strokePaint.color = if (outFrac >= 0.78f) palette.accentDanger else palette.accentPrimary
            canvas.drawLine(originX, loadBarY, originX + (hudR - originX) * outFrac, loadBarY, s.strokePaint)
        }
        if (regFrac > 0.01f) {
            s.strokePaint.color = palette.accentRegen
            canvas.drawLine(originX, loadBarY, originX - (originX - hudL) * regFrac, loadBarY, s.strokePaint)
        }
        s.fillPaint.color = palette.textMuted
        canvas.drawCircle(originX, loadBarY, 2.5f, s.fillPaint)
        if (peakFrac > 0.04f) {
            s.fillPaint.color = palette.accentWarn
            canvas.drawCircle(originX + (hudR - originX) * peakFrac, loadBarY, 2.6f, s.fillPaint)
        }

        val g = state.longitudinalG.finiteOr(0.0).coerceIn(-1.0, 1.0)
        val gStr = when (state.accelerationUnit) {
            AccelerationUnit.G_FORCE -> String.format(Locale.US, "%+.2f G", g)
            AccelerationUnit.METERS_PER_SECOND_SQUARED -> String.format(Locale.US, "%+.1f m/s²", g * 9.80665)
        }
        drawText("纵向加速度", hudL, 366f, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 11.5f, palette.textMuted, FighterHUDRenderer.TextAlignment.LEFT, canvas)
        drawText(gStr, hudR, 365f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 13f, if (g < -0.04) palette.accentDanger else palette.textSecondary, FighterHUDRenderer.TextAlignment.RIGHT, canvas)

        s.fillPaint.color = palette.surfaceStroke
        canvas.drawRect(hudL, 396f, hudR, 397.4f, s.fillPaint)

        val soc = state.socPercent
        val sColor = socColor(soc, palette)
        drawText(soc?.let { "$it%" } ?: "--%", hudL, 412f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 24f, sColor, FighterHUDRenderer.TextAlignment.LEFT, canvas)
        state.voltageVolts?.let { v ->
            drawText(String.format(Locale.US, "%.1fV", v), hudL + 66f, 421f, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 13f, palette.textSecondary, FighterHUDRenderer.TextAlignment.LEFT, canvas)
        }
        val rightStat = state.estimatedRangeKm?.let { String.format(Locale.US, "续航 %.0fkm", it) }
            ?: String.format(Locale.US, "里程 %.1fkm", state.tripDistanceKm.finiteOr(0.0))
        drawText(rightStat, hudR, 418f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 14.5f, palette.textPrimary, FighterHUDRenderer.TextAlignment.RIGHT, canvas)
        drawText(String.format(Locale.US, "里程 %.1fkm · 极速 %.0f", state.tripDistanceKm.finiteOr(0.0), state.maxSpeedKmh.finiteOr(0.0)), hudL, 446f, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 11.5f, palette.textMuted, FighterHUDRenderer.TextAlignment.LEFT, canvas)

        if (!state.showPowerWaveformCard) {
            val cx = 804f
            val cy = 366f
            val r = 17f
            s.fillPaint.color = FighterHUDTheme.argb(0x0E1726, if (isLight) 0.14f else 0.42f)
            canvas.drawCircle(cx, cy + 1.5f, r + 1f, s.fillPaint)
            s.fillPaint.color = FighterHUDTheme.argb(if (isLight) 0xFFFFFF else 0x151E30, 0.94f)
            canvas.drawCircle(cx, cy, r, s.fillPaint)

            val nRad = (-state.headingDegrees.finiteOr(0.0) - 90.0) * PI / 180.0
            val ux = cos(nRad).toFloat(); val uy = sin(nRad).toFloat()
            val nx = -uy; val ny = ux
            val tipLen = r * 0.62f; val halfBase = r * 0.22f

            s.path.reset()
            s.path.moveTo(cx + ux * tipLen, cy + uy * tipLen)
            s.path.lineTo(cx + nx * halfBase, cy + ny * halfBase)
            s.path.lineTo(cx - nx * halfBase, cy - ny * halfBase)
            s.path.close()
            s.fillPaint.color = palette.accentDanger
            canvas.drawPath(s.path, s.fillPaint)

            s.path.reset()
            s.path.moveTo(cx - ux * tipLen * 0.78f, cy - uy * tipLen * 0.78f)
            s.path.lineTo(cx + nx * halfBase, cy + ny * halfBase)
            s.path.lineTo(cx - nx * halfBase, cy - ny * halfBase)
            s.path.close()
            s.fillPaint.color = FighterHUDTheme.argb(0x94A3B8, 0.85f)
            canvas.drawPath(s.path, s.fillPaint)

            drawText("N", cx, cy - r - 15f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 11f, palette.accentDanger, FighterHUDRenderer.TextAlignment.CENTER, canvas)
        }
    } finally {
        canvas.restore()
    }
}
