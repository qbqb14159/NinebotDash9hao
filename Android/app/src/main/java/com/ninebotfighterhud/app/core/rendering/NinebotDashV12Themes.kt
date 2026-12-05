package com.ninebotfighterhud.app.core.rendering

import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.RadialGradient
import android.graphics.Shader
import com.ninebotfighterhud.app.core.models.HUDRenderState
import com.ninebotfighterhud.app.core.models.HUDThemeStyle
import com.ninebotfighterhud.app.core.models.finiteOr
import com.ninebotfighterhud.app.core.models.safeRoundToInt
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.cos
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

    drawText("ORBITAL POST · TELEMETRY", heroX, centerY - 74f, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 10.5f, palette.accentSecondary, FighterHUDRenderer.TextAlignment.CENTER, canvas)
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
