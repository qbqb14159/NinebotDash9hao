package com.ninebotfighterhud.app.core.rendering

import android.graphics.Canvas
import android.graphics.LinearGradient
import android.graphics.Paint
import android.graphics.RadialGradient
import android.graphics.Shader
import com.ninebotfighterhud.app.core.models.HUDRenderState
import com.ninebotfighterhud.app.core.models.HUDThemeStyle
import com.ninebotfighterhud.app.core.models.finiteOr
import com.ninebotfighterhud.app.core.models.safeRoundToInt
import com.ninebotfighterhud.app.core.telemetry.NitroColorPreset
import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.exp
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.sin

/**
 * v1.5.0 3 套新主题（极光弦澜 / 萤火微光 / 功率动效）+ 全局三阶段氮气特效覆盖层
 * 与 iOS `V15ThemesAndNitro.swift` 1:1 像素级对齐
 */

internal fun FighterHUDRenderer.drawAuroraChordTheme(state: HUDRenderState, canvas: Canvas) {
    val s = scratch
    val palette = FighterHUDTheme.palette(state)
    val isLight = !palette.isDark
    val stage = HUDResponsiveStage.resolve(state)
    val heroX = stage.heroCenterX
    val speedFrac = (state.speedKmh.finiteOr(0.0) / state.maxSpeedScale.kmh.toDouble()).toFloat().coerceIn(0f, 1f)
    val pInfo = formattedPowerReadout(state)
    val t = state.animationTime.finiteOr(0.0)

    s.fillPaint.clearShadowLayer()
    s.fillPaint.shader = LinearGradient(
        424f, 0f, 424f, 480f,
        if (isLight) intArrayOf(FighterHUDTheme.argb(0xEEF7F6), FighterHUDTheme.argb(0xE8EEFA), FighterHUDTheme.argb(0xF2F5FA))
        else intArrayOf(FighterHUDTheme.argb(0x020912), FighterHUDTheme.argb(0x041322), FighterHUDTheme.argb(0x02060E)),
        floatArrayOf(0f, 0.5f, 1f),
        Shader.TileMode.CLAMP
    )
    canvas.drawRect(0f, 0f, 848f, 480f, s.fillPaint)
    s.fillPaint.shader = null

    val baseYs = floatArrayOf(116f, 152f, 192f)
    val amps = floatArrayOf(26f, 22f, 18f)
    val freqs = doubleArrayOf(1.8, 2.3, 1.5)
    val speeds = doubleArrayOf(0.65, -0.52, 0.42)
    val hexes = if (isLight) intArrayOf(0x0D9488, 0x7C3AED, 0x0284C7) else intArrayOf(0x2EEBC2, 0x8B5CF6, 0x38BDF8)
    val alphas = if (isLight) floatArrayOf(0.16f, 0.13f, 0.11f) else floatArrayOf(0.24f, 0.20f, 0.16f)
    val widths = floatArrayOf(54f, 46f, 36f)

    s.strokePaint.shader = null
    s.strokePaint.pathEffect = null
    s.strokePaint.strokeCap = Paint.Cap.ROUND
    for (r in baseYs.indices) {
        s.path.reset()
        for (i in 0..44) {
            val u = i / 44f
            val x = u * 848f
            val wave = sin(u * PI * freqs[r] + t * speeds[r]) * (amps[r] * (0.75 + 0.55 * speedFrac))
            val y = baseYs[r] + wave.toFloat()
            if (i == 0) s.path.moveTo(x, y) else s.path.lineTo(x, y)
        }
        s.strokePaint.color = FighterHUDTheme.argb(hexes[r], alphas[r])
        s.strokePaint.strokeWidth = widths[r]
        canvas.drawPath(s.path, s.strokePaint)
    }

    canvas.save()
    clipOutNinebotKeepouts(state, canvas)
    try {
        val wingSpan = 68f + 110f * speedFrac
        val wingY = 232f
        s.strokePaint.color = FighterHUDTheme.withAlpha(palette.accentPrimary, 0.28f)
        s.strokePaint.strokeWidth = 7f
        canvas.drawLine(heroX - wingSpan, wingY, heroX + wingSpan, wingY, s.strokePaint)
        s.strokePaint.color = palette.accentPrimary
        s.strokePaint.strokeWidth = 2.6f
        canvas.drawLine(heroX - wingSpan, wingY, heroX + wingSpan, wingY, s.strokePaint)

        drawText("AURORA CHORD", heroX, 68f, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 11.5f, palette.accentPrimary, FighterHUDRenderer.TextAlignment.CENTER, canvas)
        drawText(max(0, state.speedKmh.safeRoundToInt()).toString(), heroX, 88f, FighterHUDTheme.FontStyle.HEAVY_ITALIC_DISPLAY, 132f, palette.textPrimary, FighterHUDRenderer.TextAlignment.CENTER, canvas)
        drawText("KM/H", heroX, 242f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 12.5f, palette.textSecondary, FighterHUDRenderer.TextAlignment.CENTER, canvas)

        val ridgeL = 48f
        val ridgeR = if (state.showPowerWaveformCard) 556f else 800f
        val ridgeBaseY = 334f
        val ridgePeakH = 14f + pInfo.fraction * 46f
        val ridgeColor = if (pInfo.isRegen) palette.accentRegen else (if (pInfo.fraction >= 0.78f) palette.accentDanger else palette.accentPrimary)

        s.path.reset()
        s.path.moveTo(ridgeL, ridgeBaseY)
        for (i in 0..48) {
            val u = i / 48f
            val x = ridgeL + (ridgeR - ridgeL) * u
            val bell = exp(-((u - 0.5) * 3.8).pow(2.0))
            val ripple = 1.0 + 0.08 * sin(u * 14.0 - t * 3.5)
            val y = ridgeBaseY - (bell * ripple).toFloat() * ridgePeakH
            s.path.lineTo(x, y)
        }
        s.path.lineTo(ridgeR, ridgeBaseY)
        s.path.close()

        s.fillPaint.color = FighterHUDTheme.withAlpha(ridgeColor, if (isLight) 0.16f else 0.22f)
        canvas.drawPath(s.path, s.fillPaint)
        s.strokePaint.color = ridgeColor
        s.strokePaint.strokeWidth = 2.4f
        canvas.drawPath(s.path, s.strokePaint)

        drawText(
            "${pInfo.value} W · ${if (pInfo.isRegen) "动能回收" else "输出负载"}",
            heroX, 292f,
            FighterHUDTheme.FontStyle.BOLD_DISPLAY, 17f,
            powerColor(pInfo.isRegen, pInfo.fraction, state.powerWatts != null, palette),
            FighterHUDRenderer.TextAlignment.CENTER, canvas
        )

        drawCompactGForceStrip(state, heroX, 368f, 94f, palette, canvas)
        drawReactiveFooterBar(state, palette, canvas)
    } finally {
        canvas.restore()
    }
}

internal fun FighterHUDRenderer.drawFireflyTheme(state: HUDRenderState, canvas: Canvas) {
    val s = scratch
    val palette = FighterHUDTheme.palette(state)
    val isLight = !palette.isDark
    val stage = HUDResponsiveStage.resolve(state)
    val heroX = stage.heroCenterX
    val centerY = 198f
    val speedFrac = (state.speedKmh.finiteOr(0.0) / state.maxSpeedScale.kmh.toDouble()).toFloat().coerceIn(0f, 1f)
    val pInfo = formattedPowerReadout(state)
    val t = state.animationTime.finiteOr(0.0)

    s.fillPaint.clearShadowLayer()
    s.fillPaint.shader = LinearGradient(
        424f, 0f, 424f, 480f,
        if (isLight) intArrayOf(FighterHUDTheme.argb(0xF3F9F2), FighterHUDTheme.argb(0xECF5EE))
        else intArrayOf(FighterHUDTheme.argb(0x030B08), FighterHUDTheme.argb(0x05140E)),
        floatArrayOf(0f, 1f),
        Shader.TileMode.CLAMP
    )
    canvas.drawRect(0f, 0f, 848f, 480f, s.fillPaint)
    s.fillPaint.shader = null

    for (i in 0 until 32) {
        val seed = i * 1.6180339
        val baseX = (sin(seed * 7.3) * 0.5 + 0.5) * 848.0
        val driftX = sin(t * (0.45 + (i % 5) * 0.14) + seed * 3.1) * (18.0 + speedFrac * 24.0)
        val rise = (t * (14.0 + (i % 4) * 7.0 + speedFrac * 28.0) + seed * 91.0) % 460.0
        val px = (baseX + driftX).toFloat()
        val py = (460.0 - rise).toFloat()
        val twinkle = (0.35 + 0.65 * (0.5 + 0.5 * sin(t * (2.2 + (i % 3) * 0.9) + seed * 5.0))).toFloat()
        val r = if (i % 4 == 0) 4.2f else 2.6f
        val colHex = if (i % 3 == 0) (if (isLight) 0xD97706 else 0xFDE047) else (if (isLight) 0x16A34A else 0x8FFA6B)

        s.fillPaint.color = FighterHUDTheme.argb(colHex, twinkle * (if (isLight) 0.24f else 0.30f))
        canvas.drawCircle(px, py, r * 2.4f, s.fillPaint)
        s.fillPaint.color = FighterHUDTheme.argb(colHex, twinkle * (if (isLight) 0.78f else 0.92f))
        canvas.drawCircle(px, py, r, s.fillPaint)
    }

    canvas.save()
    clipOutNinebotKeepouts(state, canvas)
    try {
        val breath = (0.5 + 0.5 * sin(t * 2.0)).toFloat()
        val haloR = 128f + breath * 5f
        s.strokePaint.shader = null
        s.strokePaint.pathEffect = null
        s.strokePaint.color = FighterHUDTheme.withAlpha(palette.accentPrimary, 0.22f + 0.12f * breath)
        s.strokePaint.strokeWidth = 2f
        canvas.drawCircle(heroX, centerY, haloR, s.strokePaint)

        drawPrecisionArcGauge(heroX, centerY, 118f, 138f, 264f, speedFrac, 9f, 10, 0.80f, palette.accentPrimary, palette, drawNeedle = false, canvas = canvas)
        drawPrecisionArcGauge(heroX, centerY, 100f, 148f, 244f, pInfo.fraction, 4.5f, 0, 0.82f, if (pInfo.isRegen) palette.accentRegen else palette.accentSecondary, palette, drawNeedle = false, canvas = canvas)

        drawText("FIREFLY GLOW", heroX, centerY - 68f, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 10.5f, palette.accentSecondary, FighterHUDRenderer.TextAlignment.CENTER, canvas)
        drawText(max(0, state.speedKmh.safeRoundToInt()).toString(), heroX, centerY - 46f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 96f, palette.textPrimary, FighterHUDRenderer.TextAlignment.CENTER, canvas)
        drawText("KM/H · ${pInfo.value}W", heroX, centerY + 56f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 13.5f, palette.accentPrimary, FighterHUDRenderer.TextAlignment.CENTER, canvas)

        drawCompactGForceStrip(state, heroX, 372f, 90f, palette, canvas)
        drawReactiveFooterBar(state, palette, canvas)
    } finally {
        canvas.restore()
    }
}

internal fun FighterHUDRenderer.drawPowerFXTheme(state: HUDRenderState, canvas: Canvas) {
    val s = scratch
    val palette = FighterHUDTheme.palette(state)
    val isLight = !palette.isDark
    val stage = HUDResponsiveStage.resolve(state)
    val heroX = stage.heroCenterX
    val pInfo = formattedPowerReadout(state)
    val peakFrac = (max(0.0, state.peakPowerWatts.toDouble()) / effectiveOutputScaleWatts(state)).toFloat().coerceIn(0f, 1f)
    val t = state.animationTime.finiteOr(0.0)

    val levelTag: String
    val levelColor: Int
    when {
        state.powerWatts == null -> { levelTag = "待命 IDLE"; levelColor = palette.textMuted }
        pInfo.isRegen -> { levelTag = "动能回收 REGEN"; levelColor = palette.accentRegen }
        pInfo.fraction >= 0.85f -> { levelTag = "全力爆发 MAX"; levelColor = palette.accentDanger }
        pInfo.fraction >= 0.62f -> { levelTag = "强劲推背 BOOST"; levelColor = palette.accentPrimary }
        pInfo.fraction >= 0.35f -> { levelTag = "运动输出 SPORT"; levelColor = palette.accentSecondary }
        else -> { levelTag = "经济巡航 ECO"; levelColor = palette.accentRegen }
    }

    val glowAlpha = if (isLight) 0.08f + 0.10f * pInfo.fraction else 0.14f + 0.24f * pInfo.fraction
    s.fillPaint.clearShadowLayer()
    s.fillPaint.shader = RadialGradient(
        heroX, 186f, 240f,
        intArrayOf(FighterHUDTheme.withAlpha(levelColor, glowAlpha), FighterHUDTheme.withAlpha(palette.canvasBg, 0f)),
        floatArrayOf(0f, 1f),
        Shader.TileMode.CLAMP
    )
    canvas.drawCircle(heroX, 186f, 240f, s.fillPaint)
    s.fillPaint.shader = null

    canvas.save()
    clipOutNinebotKeepouts(state, canvas)
    try {
        s.rectF.set(heroX - 78f, 56f, heroX + 78f, 80f)
        s.fillPaint.color = FighterHUDTheme.withAlpha(levelColor, if (isLight) 0.14f else 0.22f)
        canvas.drawRoundRect(s.rectF, 12f, 12f, s.fillPaint)
        s.strokePaint.shader = null
        s.strokePaint.pathEffect = null
        s.strokePaint.color = FighterHUDTheme.withAlpha(levelColor, 0.72f)
        s.strokePaint.strokeWidth = 1.5f
        canvas.drawRoundRect(s.rectF, 12f, 12f, s.strokePaint)
        drawText(levelTag, heroX, 61f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 11.5f, levelColor, FighterHUDRenderer.TextAlignment.CENTER, canvas)

        drawText(max(0, state.speedKmh.safeRoundToInt()).toString(), heroX, 84f, FighterHUDTheme.FontStyle.HEAVY_ITALIC_DISPLAY, 124f, palette.textPrimary, FighterHUDRenderer.TextAlignment.CENTER, canvas)
        drawText("KM/H", heroX, 216f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 12.5f, palette.textMuted, FighterHUDRenderer.TextAlignment.CENTER, canvas)

        val waveL = 32f
        val waveR = if (state.showPowerWaveformCard) 556f else 816f
        val waveMidY = 282f
        s.path.reset()
        for (i in 0..56) {
            val u = i / 56f
            val x = waveL + (waveR - waveL) * u
            val env = sin(u * PI)
            val amp = (4.0 + pInfo.fraction * 20.0) * env
            val y = waveMidY + (sin(u * 18.0 - t * (4.0 + pInfo.fraction * 8.0)) * amp).toFloat()
            if (i == 0) s.path.moveTo(x, y) else s.path.lineTo(x, y)
        }
        s.strokePaint.strokeCap = Paint.Cap.ROUND
        s.strokePaint.color = FighterHUDTheme.withAlpha(levelColor, 0.28f)
        s.strokePaint.strokeWidth = 7f
        canvas.drawPath(s.path, s.strokePaint)
        s.strokePaint.color = levelColor
        s.strokePaint.strokeWidth = 2.4f
        canvas.drawPath(s.path, s.strokePaint)

        val powerTextX = if (state.shouldShowNavWindow) 248f else waveL
        val peakX = min(waveR, if (state.safeAreaMode == com.ninebotfighterhud.app.core.models.HUDSafeAreaMode.NINEBOT_AVOIDANCE) 604f else waveR)
        drawText("${pInfo.value} W", powerTextX, 234f, FighterHUDTheme.FontStyle.HEAVY_ITALIC_DISPLAY, 32f, levelColor, FighterHUDRenderer.TextAlignment.LEFT, canvas)
        drawText("PEAK ${state.peakPowerWatts} W", peakX, 248f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 13f, palette.textSecondary, FighterHUDRenderer.TextAlignment.RIGHT, canvas)

        drawSegmentedEnergyBar(waveL, 316f, waveR - waveL, 18f, 26, pInfo.fraction, peakFrac, pInfo.isRegen, slanted = true, palette = palette, canvas = canvas)
        drawCompactGForceStrip(state, heroX, 368f, 92f, palette, canvas)
        drawReactiveFooterBar(state, palette, canvas, accentOverride = levelColor)
    } finally {
        canvas.restore()
    }
}

private fun nitroPrimaryColor(preset: NitroColorPreset, animTime: Double): Int {
    if (preset != NitroColorPreset.PRISM) return FighterHUDTheme.argb(preset.primaryHex)
    val phase = animTime * 1.8
    return FighterHUDTheme.lerpColor(
        (0.5 + 0.5 * sin(phase)).toFloat(),
        (0.5 + 0.5 * sin(phase + 2.094)).toFloat(),
        (0.5 + 0.5 * sin(phase + 4.188)).toFloat(),
        0f, 0f, 0f, 0f
    )
}

private fun nitroSecondaryColor(preset: NitroColorPreset, animTime: Double): Int {
    if (preset != NitroColorPreset.PRISM) return FighterHUDTheme.argb(preset.secondaryHex)
    val phase = animTime * 1.8
    return FighterHUDTheme.lerpColor(
        (0.5 + 0.5 * sin(phase + 1.4)).toFloat(),
        (0.5 + 0.5 * sin(phase + 3.5)).toFloat(),
        (0.5 + 0.5 * sin(phase + 5.6)).toFloat(),
        0f, 0f, 0f, 0f
    )
}

internal fun FighterHUDRenderer.drawNitroWarpOverlay(state: HUDRenderState, canvas: Canvas) {
    val nitro = state.nitroState
    if (!nitro.isActive) return

    val s = scratch
    val t = state.animationTime.finiteOr(0.0)
    val primary = nitroPrimaryColor(nitro.colorPreset, t)
    val secondary = nitroSecondaryColor(nitro.colorPreset, t)
    val takeover = nitro.takeoverMix.toFloat().coerceIn(0f, 1f)
    val shuttle = nitro.shuttleMix.toFloat().coerceIn(0f, 1f)
    val strobe = nitro.strobeMix.toFloat().coerceIn(0f, 1f)
    val steadyEdge = nitro.edgeSteadyMix.toFloat().coerceIn(0f, 1f)
    val speedFrac = (state.speedKmh.finiteOr(0.0) / state.maxSpeedScale.kmh.toDouble()).toFloat().coerceIn(0f, 1f)

    if (takeover > 0.01f) {
        s.fillPaint.shader = null
        s.fillPaint.clearShadowLayer()
        s.fillPaint.color = FighterHUDTheme.argb(0x02030A, takeover)
        canvas.drawRect(0f, 0f, 848f, 480f, s.fillPaint)

        s.fillPaint.shader = RadialGradient(
            424f, 210f, 430f,
            intArrayOf(
                FighterHUDTheme.withAlpha(primary, 0.34f * takeover),
                FighterHUDTheme.withAlpha(secondary, 0.16f * takeover),
                FighterHUDTheme.argb(0x02030A, 0f)
            ),
            floatArrayOf(0f, 0.48f, 1f),
            Shader.TileMode.CLAMP
        )
        canvas.drawCircle(424f, 210f, 430f, s.fillPaint)
        s.fillPaint.shader = null
    }

    if (shuttle > 0.01f) {
        val cx = 424f
        val cy = 210f
        s.strokePaint.shader = null
        s.strokePaint.pathEffect = null
        s.strokePaint.strokeCap = Paint.Cap.ROUND
        val phaseBase = t * (1.8 + speedFrac * 2.6)
        for (i in 0 until 72) {
            val angle = i * (PI * 2.0 / 72.0) + ((i * 19) % 11) * 0.012
            val laneRate = 0.72 + (i % 5) * 0.16
            val u = (((phaseBase * laneRate + i * 0.137) % 1.0 + 1.0) % 1.0).toFloat()
            val r0 = 44f * exp(u * 2.38f)
            val len = (24f + 108f * u) * (0.65f + 0.55f * speedFrac)
            val dx = cos(angle).toFloat() * 1.38f
            val dy = sin(angle).toFloat() * 0.92f
            val alpha = min(0.95f, shuttle * u * 1.15f * (1f - max(0f, (u - 0.88f) / 0.12f)))
            if (alpha > 0.02f) {
                val col = when {
                    i % 3 == 0 -> FighterHUDTheme.HUD_WHITE
                    i % 2 == 0 -> primary
                    else -> secondary
                }
                s.strokePaint.color = FighterHUDTheme.withAlpha(col, alpha)
                s.strokePaint.strokeWidth = 1.5f + 2.2f * u
                canvas.drawLine(cx + dx * r0, cy + dy * r0, cx + dx * (r0 + len), cy + dy * (r0 + len), s.strokePaint)
            }
        }
    }

    val flashPulse = if (sin(t * 28.0) >= 0.0) 1f else 0.12f
    val edgeAlpha = min(1f, strobe * flashPulse + steadyEdge * 0.92f)
    if (edgeAlpha > 0.02f) {
        val railW = 52f
        s.fillPaint.shader = LinearGradient(
            0f, 240f, railW, 240f,
            intArrayOf(
                FighterHUDTheme.withAlpha(primary, 0.78f * edgeAlpha),
                FighterHUDTheme.withAlpha(secondary, 0.24f * edgeAlpha),
                FighterHUDTheme.withAlpha(primary, 0f)
            ),
            floatArrayOf(0f, 0.45f, 1f),
            Shader.TileMode.CLAMP
        )
        canvas.drawRect(0f, 0f, railW, 480f, s.fillPaint)
        s.fillPaint.shader = LinearGradient(
            848f, 240f, 848f - railW, 240f,
            intArrayOf(
                FighterHUDTheme.withAlpha(primary, 0.78f * edgeAlpha),
                FighterHUDTheme.withAlpha(secondary, 0.24f * edgeAlpha),
                FighterHUDTheme.withAlpha(primary, 0f)
            ),
            floatArrayOf(0f, 0.45f, 1f),
            Shader.TileMode.CLAMP
        )
        canvas.drawRect(848f - railW, 0f, 848f, 480f, s.fillPaint)
        s.fillPaint.shader = null
        s.fillPaint.color = FighterHUDTheme.withAlpha(FighterHUDTheme.HUD_WHITE, 0.92f * edgeAlpha)
        canvas.drawRect(0f, 0f, 5.5f, 480f, s.fillPaint)
        canvas.drawRect(842.5f, 0f, 848f, 480f, s.fillPaint)
    }

    if (takeover > 0.35f) {
        canvas.save()
        clipOutNinebotKeepouts(state, canvas)
        try {
            val stage = HUDResponsiveStage.resolve(state)
            val heroX = stage.heroCenterX
            val pInfo = formattedPowerReadout(state)

            drawText(
                if (nitro.isDemoPreview) "N₂O NITRO BOOST · 演示" else "N₂O NITRO BOOST",
                heroX, 60f, FighterHUDTheme.FontStyle.BOLD_ITALIC_UI, 13.5f, primary,
                FighterHUDRenderer.TextAlignment.CENTER, canvas
            )
            drawText(
                max(0, state.speedKmh.safeRoundToInt()).toString(),
                heroX, 84f, FighterHUDTheme.FontStyle.HEAVY_ITALIC_DISPLAY, 146f, FighterHUDTheme.HUD_WHITE,
                FighterHUDRenderer.TextAlignment.CENTER, canvas
            )
            drawText("K M / H", heroX, 242f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 14f, secondary, FighterHUDRenderer.TextAlignment.CENTER, canvas)
            drawText("${pInfo.value} W", heroX, 274f, FighterHUDTheme.FontStyle.HEAVY_ITALIC_DISPLAY, 38f, primary, FighterHUDRenderer.TextAlignment.CENTER, canvas)

            val tankFrac = (nitro.tankPercent / 100.0).toFloat().coerceIn(0f, 1f)
            val barW = 280f
            s.fillPaint.shader = null
            s.rectF.set(heroX - barW * 0.5f, 336f, heroX + barW * 0.5f, 346f)
            s.fillPaint.color = FighterHUDTheme.argb(0x1E293B, 0.85f)
            canvas.drawRoundRect(s.rectF, 5f, 5f, s.fillPaint)
            if (tankFrac > 0.01f) {
                s.rectF.set(heroX - barW * 0.5f, 336f, heroX - barW * 0.5f + barW * tankFrac, 346f)
                s.fillPaint.color = primary
                canvas.drawRoundRect(s.rectF, 5f, 5f, s.fillPaint)
            }
            drawText(
                "NOS 气罐 ${nitro.tankPercent.safeRoundToInt()}%",
                heroX, 354f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 12f, FighterHUDTheme.HUD_SOFT_WHITE,
                FighterHUDRenderer.TextAlignment.CENTER, canvas
            )

            val darkPal = FighterHUDTheme.palette(HUDThemeStyle.FIGHTER_NAV, isLight = false)
            drawReactiveFooterBar(state, darkPal, canvas, accentOverride = primary)
        } finally {
            canvas.restore()
        }
    }
}
