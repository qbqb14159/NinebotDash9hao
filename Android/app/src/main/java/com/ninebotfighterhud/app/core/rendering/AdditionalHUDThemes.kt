package com.ninebotfighterhud.app.core.rendering

import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.RectF
import com.ninebotfighterhud.app.core.models.HUDRenderState
import com.ninebotfighterhud.app.core.models.HUDThemeStyle
import com.ninebotfighterhud.app.core.models.finiteOr
import com.ninebotfighterhud.app.core.models.safeRoundToInt
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.max
import kotlin.math.pow
import kotlin.math.sin

/**
 * 7 套核心汽车/重机/亮色主题（与 iOS `AdditionalHUDThemes.swift` 1:1 像素级对齐）：
 * 1. `GT_COCKPIT`（超跑导航）
 * 2. `BMW_M_SPORT`（宝马 M 导航）
 * 3. `DUCATI_TRACK`（杜卡迪赛道）
 * 4. `KINETIK_RED`（动能竞速）
 * 5. `DAYLIGHT_PRO`（极简高亮 · 亮色底板 + 亮色避让窗）
 * 6. `PURE_GT`（纯血超跑）
 * 7. `SCUDERIA_YELLOW`（跃马黄表）
 */
internal fun FighterHUDRenderer.drawGTCockpitNavTheme(state: HUDRenderState, canvas: Canvas) {
    val s = scratch
    val palette = FighterHUDTheme.palette(state)
    val stage = HUDResponsiveStage.resolve(state)
    val speedFrac = (state.speedKmh.finiteOr(0.0) / state.maxSpeedScale.kmh.toDouble()).toFloat().coerceIn(0f, 1f)
    val pInfo = formattedPowerReadout(state)

    if (state.shouldShowNavWindow) {
        val navCircle = RectF(stage.navSlot.left + 6f, stage.navSlot.top, stage.navSlot.left + 210f, stage.navSlot.top + 204f)
        drawFramelessNavViewport(state, navCircle, palette, isCircular = true, canvas = canvas)
    }

    val dialX = stage.heroCenterX
    val dialY = 192f
    val dialR = if (state.shouldShowNavWindow) 126f else 138f

    s.strokePaint.shader = null
    s.strokePaint.pathEffect = null
    s.strokePaint.color = FighterHUDTheme.argb(0x475569, 0.72f)
    s.strokePaint.strokeWidth = 3.0f
    canvas.drawCircle(dialX, dialY, dialR + 10f, s.strokePaint)

    s.fillPaint.shader = null
    s.fillPaint.color = palette.surfaceFill
    canvas.drawCircle(dialX, dialY, dialR + 6f, s.fillPaint)

    drawPrecisionArcGauge(
        centerX = dialX, centerY = dialY, radius = dialR - 6f,
        startDeg = 140f, sweepDeg = 260f, fraction = speedFrac,
        trackWidth = 9.0f, majorTicks = 8, redlineStart = 0.80f,
        activeColor = if (state.isRedline) palette.accentDanger else palette.accentPrimary,
        palette = palette, drawNeedle = true, needleColor = palette.accentPrimary, canvas = canvas
    )

    drawText("GT COCKPIT", dialX, dialY - 68f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 11f, palette.accentSecondary, FighterHUDRenderer.TextAlignment.CENTER, canvas)
    drawText(max(0, state.speedKmh.safeRoundToInt()).toString(), dialX, dialY - 42f, FighterHUDTheme.FontStyle.HEAVY_ITALIC_DISPLAY, 84f, palette.textPrimary, FighterHUDRenderer.TextAlignment.CENTER, canvas)
    drawText("KM/H", dialX, dialY + 48f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 12f, palette.textMuted, FighterHUDRenderer.TextAlignment.CENTER, canvas)

    val peakFrac = (max(0.0, state.peakPowerWatts.toDouble()) / effectiveOutputScaleWatts(state)).toFloat().coerceIn(0f, 1f)
    drawSegmentedEnergyBar(24f, 344f, if (state.showPowerWaveformCard) 560f else 800f, 14f, 26, pInfo.fraction, peakFrac, pInfo.isRegen, slanted = true, palette = palette, canvas = canvas)
    drawCompactGForceStrip(state, stage.heroCenterX, 380f, 90f, palette, canvas)
    drawReactiveFooterBar(state, palette, canvas)
}

internal fun FighterHUDRenderer.drawBMWMSportTheme(state: HUDRenderState, canvas: Canvas) {
    val s = scratch
    val palette = FighterHUDTheme.palette(state)
    val stage = HUDResponsiveStage.resolve(state)
    val pInfo = formattedPowerReadout(state)
    val peakFrac = (max(0.0, state.peakPowerWatts.toDouble()) / effectiveOutputScaleWatts(state)).toFloat().coerceIn(0f, 1f)
    val heroX = stage.heroCenterX

    if (state.shouldShowNavWindow) {
        drawFramelessNavViewport(state, stage.navSlot, palette, isCircular = false, canvas = canvas)
    }

    val stripeColors = intArrayOf(FighterHUDTheme.argb(0x00A8FF), FighterHUDTheme.argb(0x1D4ED8), FighterHUDTheme.argb(0xE11D48))
    s.fillPaint.shader = null
    for (idx in stripeColors.indices) {
        val sx = heroX - 42f + idx * 14f
        s.path.reset()
        s.path.moveTo(sx + 8f, 58f)
        s.path.lineTo(sx + 18f, 58f)
        s.path.lineTo(sx + 10f, 74f)
        s.path.lineTo(sx, 74f)
        s.path.close()
        s.fillPaint.color = stripeColors[idx]
        canvas.drawPath(s.path, s.fillPaint)
    }
    drawText("M-SPORT", heroX + 12f, 59f, FighterHUDTheme.FontStyle.BOLD_ITALIC_UI, 13f, palette.textSecondary, FighterHUDRenderer.TextAlignment.LEFT, canvas)

    drawText(max(0, state.speedKmh.safeRoundToInt()).toString(), heroX, 84f, FighterHUDTheme.FontStyle.HEAVY_ITALIC_DISPLAY, 128f, if (state.isRedline) palette.accentDanger else palette.textPrimary, FighterHUDRenderer.TextAlignment.CENTER, canvas)
    drawText("KM/H", heroX, 218f, FighterHUDTheme.FontStyle.BOLD_ITALIC_UI, 13f, palette.accentPrimary, FighterHUDRenderer.TextAlignment.CENTER, canvas)

    val rampLeft = 28f
    val rampWidth = if (state.showPowerWaveformCard) 556f else 792f
    val blocks = 24
    val gap = 3.5f
    val blockW = (rampWidth - (blocks - 1) * gap) / blocks
    val baseY = 354f

    val peakIdx = if (peakFrac > 0.05f) (peakFrac.toDouble() * (blocks - 1)).safeRoundToInt().coerceIn(0, blocks - 1) else -1
    for (i in 0 until blocks) {
        val t = i.toFloat() / (blocks - 1).toFloat()
        val h = 14f + t.toDouble().pow(1.35).toFloat() * 44f
        val x = rampLeft + i * (blockW + gap)
        val lit = t <= pInfo.fraction + 0.01f && pInfo.fraction > 0.01f
        val isPeak = i == peakIdx

        s.path.reset()
        s.path.moveTo(x + 6f, baseY - h)
        s.path.lineTo(x + blockW + 6f, baseY - h)
        s.path.lineTo(x + blockW, baseY)
        s.path.lineTo(x, baseY)
        s.path.close()

        s.fillPaint.color = when {
            lit -> when {
                pInfo.isRegen -> palette.accentRegen
                t >= 0.80f -> FighterHUDTheme.argb(0xE11D48)
                t >= 0.52f -> FighterHUDTheme.argb(0x2563EB)
                else -> FighterHUDTheme.argb(0x00A8FF)
            }
            isPeak -> palette.textPrimary
            else -> if (t >= 0.80f) (if (palette.isDark) FighterHUDTheme.argb(0x3B1420) else FighterHUDTheme.argb(0xFECDD3)) else palette.trackFill
        }
        canvas.drawPath(s.path, s.fillPaint)
    }

    drawText("${pInfo.value} W", 34f, 282f, FighterHUDTheme.FontStyle.HEAVY_ITALIC_DISPLAY, 32f, powerColor(pInfo.isRegen, pInfo.fraction, state.powerWatts != null, palette), FighterHUDRenderer.TextAlignment.LEFT, canvas)
    drawCompactGForceStrip(state, heroX, 380f, 90f, palette, canvas)
    drawReactiveFooterBar(state, palette, canvas)
}

internal fun FighterHUDRenderer.drawDucatiTrackTheme(state: HUDRenderState, canvas: Canvas) {
    val s = scratch
    val palette = FighterHUDTheme.palette(state)
    val stage = HUDResponsiveStage.resolve(state)
    val pInfo = formattedPowerReadout(state)
    val peakFrac = (max(0.0, state.peakPowerWatts.toDouble()) / effectiveOutputScaleWatts(state)).toFloat().coerceIn(0f, 1f)
    val heroX = stage.heroCenterX

    if (state.shouldShowNavWindow) {
        drawFramelessNavViewport(state, stage.navSlot, palette, isCircular = false, canvas = canvas)
    }

    val ledLeft = if (stage.navActive) 236f else 32f
    val ledRight = if (stage.rightKeepoutActive) 606f else 816f
    drawSegmentedEnergyBar(ledLeft, 58f, ledRight - ledLeft, 18f, 22, pInfo.fraction, peakFrac, pInfo.isRegen, slanted = true, palette = palette, canvas = canvas)

    drawText(max(0, state.speedKmh.safeRoundToInt()).toString(), heroX, 88f, FighterHUDTheme.FontStyle.HEAVY_ITALIC_DISPLAY, 132f, if (state.isRedline) palette.accentDanger else palette.textPrimary, FighterHUDRenderer.TextAlignment.CENTER, canvas)
    drawText("TRACK EVO · KM/H", heroX, 226f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 12f, palette.accentPrimary, FighterHUDRenderer.TextAlignment.CENTER, canvas)

    val cardW = if (state.showPowerWaveformCard) 556f else 792f
    s.rectF.set(28f, 286f, 28f + cardW, 394f)
    s.fillPaint.shader = null
    s.fillPaint.color = palette.surfaceFill
    canvas.drawRoundRect(s.rectF, 14f, 14f, s.fillPaint)
    s.strokePaint.shader = null
    s.strokePaint.pathEffect = null
    s.strokePaint.color = palette.surfaceStroke
    s.strokePaint.strokeWidth = 1.5f
    canvas.drawRoundRect(s.rectF, 14f, 14f, s.strokePaint)

    drawText("OUTPUT POWER", 46f, 300f, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 11f, palette.textMuted, FighterHUDRenderer.TextAlignment.LEFT, canvas)
    drawText("${pInfo.value} W", 46f, 320f, FighterHUDTheme.FontStyle.HEAVY_ITALIC_DISPLAY, 40f, powerColor(pInfo.isRegen, pInfo.fraction, state.powerWatts != null, palette), FighterHUDRenderer.TextAlignment.LEFT, canvas)
    drawText("PEAK ${state.peakPowerWatts}W", 46f, 370f, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 11.5f, palette.textSecondary, FighterHUDRenderer.TextAlignment.LEFT, canvas)

    drawCompactGForceStrip(state, 28f + cardW - 150f, 334f, 82f, palette, canvas)
    drawReactiveFooterBar(state, palette, canvas)
}

internal fun FighterHUDRenderer.drawKinetikRedTheme(state: HUDRenderState, canvas: Canvas) {
    val palette = FighterHUDTheme.palette(state)
    val stage = HUDResponsiveStage.resolve(state)
    val pInfo = formattedPowerReadout(state)
    val heroX = stage.heroCenterX

    if (state.shouldShowNavWindow) {
        drawFramelessNavViewport(state, stage.navSlot, palette, isCircular = false, canvas = canvas)
    }

    val arcY = 202f
    val arcR = if (state.shouldShowNavWindow) 132f else 142f
    drawPrecisionArcGauge(
        centerX = heroX, centerY = arcY, radius = arcR,
        startDeg = 150f, sweepDeg = 240f, fraction = pInfo.fraction,
        trackWidth = 14f, majorTicks = 10, redlineStart = 0.78f,
        activeColor = if (pInfo.isRegen) palette.accentRegen else palette.accentPrimary,
        palette = palette, drawNeedle = false, canvas = canvas
    )

    drawText("KINETIK", heroX, arcY - 78f, FighterHUDTheme.FontStyle.BOLD_ITALIC_UI, 12f, palette.accentPrimary, FighterHUDRenderer.TextAlignment.CENTER, canvas)
    drawText(max(0, state.speedKmh.safeRoundToInt()).toString(), heroX, arcY - 54f, FighterHUDTheme.FontStyle.HEAVY_ITALIC_DISPLAY, 108f, palette.textPrimary, FighterHUDRenderer.TextAlignment.CENTER, canvas)
    drawText("KM/H", heroX, arcY + 58f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 12.5f, palette.textMuted, FighterHUDRenderer.TextAlignment.CENTER, canvas)

    drawText("${pInfo.value} W", heroX, 310f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 28f, powerColor(pInfo.isRegen, pInfo.fraction, state.powerWatts != null, palette), FighterHUDRenderer.TextAlignment.CENTER, canvas)
    drawCompactGForceStrip(state, heroX, 374f, 92f, palette, canvas)
    drawReactiveFooterBar(state, palette, canvas)
}

internal fun FighterHUDRenderer.drawDaylightProTheme(state: HUDRenderState, canvas: Canvas) {
    val s = scratch
    val palette = FighterHUDTheme.palette(state)
    val stage = HUDResponsiveStage.resolve(state)
    val pInfo = formattedPowerReadout(state)
    val peakFrac = (max(0.0, state.peakPowerWatts.toDouble()) / effectiveOutputScaleWatts(state)).toFloat().coerceIn(0f, 1f)

    if (state.shouldShowNavWindow) {
        drawFramelessNavViewport(state, stage.navSlot, palette, isCircular = false, canvas = canvas)
    }

    val heroCardX = if (stage.navActive) 236f else 24f
    val heroCardW = if (stage.navActive) 364f else 566f
    val heroCardMidX = heroCardX + heroCardW * 0.5f

    s.rectF.set(heroCardX, 58f, heroCardX + heroCardW, 270f)
    s.fillPaint.shader = null
    s.fillPaint.color = palette.surfaceFill
    canvas.drawRoundRect(s.rectF, 18f, 18f, s.fillPaint)
    s.strokePaint.shader = null
    s.strokePaint.pathEffect = null
    s.strokePaint.color = palette.surfaceStroke
    s.strokePaint.strokeWidth = 1.5f
    canvas.drawRoundRect(s.rectF, 18f, 18f, s.strokePaint)

    s.fillPaint.color = if (state.isRedline) palette.accentDanger else palette.accentPrimary
    canvas.drawRect(heroCardMidX - 44f, 68f, heroCardMidX + 44f, 71.5f, s.fillPaint)

    drawText(max(0, state.speedKmh.safeRoundToInt()).toString(), heroCardMidX, 84f, FighterHUDTheme.FontStyle.HEAVY_ITALIC_DISPLAY, 126f, if (state.isRedline) palette.accentDanger else palette.textPrimary, FighterHUDRenderer.TextAlignment.CENTER, canvas)
    drawText("KM/H", heroCardMidX, 220f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 13f, palette.textMuted, FighterHUDRenderer.TextAlignment.CENTER, canvas)

    if (state.bmsHasAlarm) {
        drawText("⚠ BMS 保护告警", heroCardMidX, 248f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 11.5f, palette.accentDanger, FighterHUDRenderer.TextAlignment.CENTER, canvas)
    }

    val midCardW = if (state.showPowerWaveformCard) 572f else 800f
    s.rectF.set(24f, 284f, 24f + midCardW, 396f)
    s.fillPaint.color = palette.surfaceFill
    canvas.drawRoundRect(s.rectF, 16f, 16f, s.fillPaint)
    canvas.drawRoundRect(s.rectF, 16f, 16f, s.strokePaint)

    drawText(if (pInfo.isRegen) "动能回收" else "实时功率", 42f, 298f, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 11.5f, palette.textMuted, FighterHUDRenderer.TextAlignment.LEFT, canvas)
    drawText("${pInfo.value} W", 42f, 316f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 34f, powerColor(pInfo.isRegen, pInfo.fraction, state.powerWatts != null, palette), FighterHUDRenderer.TextAlignment.LEFT, canvas)
    drawSegmentedEnergyBar(42f, 372f, midCardW - 36f, 12f, 24, pInfo.fraction, peakFrac, pInfo.isRegen, slanted = false, palette = palette, canvas = canvas)
    drawCompactGForceStrip(state, 24f + midCardW - 146f, 320f, 74f, palette, canvas)

    drawReactiveFooterBar(state, palette, canvas)
}

internal fun FighterHUDRenderer.drawPureGTTheme(state: HUDRenderState, canvas: Canvas) {
    val palette = FighterHUDTheme.palette(state)
    val speedFrac = (state.speedKmh.finiteOr(0.0) / state.maxSpeedScale.kmh.toDouble()).toFloat().coerceIn(0f, 1f)
    val pInfo = formattedPowerReadout(state)
    val rightKeepout = state.safeAreaMode == com.ninebotfighterhud.app.core.models.HUDSafeAreaMode.NINEBOT_AVOIDANCE

    val leftX: Float; val leftY: Float; val leftR: Float
    val rightX: Float; val rightY: Float; val rightR: Float
    when {
        state.shouldShowNavWindow -> {
            leftX = 424f; leftY = 186f; leftR = 124f
            rightX = 716f; rightY = 334f; rightR = 62f
        }
        rightKeepout -> {
            leftX = 204f; leftY = 214f; leftR = 136f
            rightX = 484f; rightY = 224f; rightR = 114f
        }
        else -> {
            leftX = 254f; leftY = 214f; leftR = 142f
            rightX = 594f; rightY = 214f; rightR = 136f
        }
    }

    drawPrecisionArcGauge(leftX, leftY, leftR, 135f, 270f, speedFrac, 10f, 10, 0.80f, if (state.isRedline) palette.accentDanger else palette.accentPrimary, palette, drawNeedle = true, needleColor = palette.accentPrimary, canvas = canvas)
    drawText("PURE GT", leftX, leftY - 68f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 11f, palette.accentSecondary, FighterHUDRenderer.TextAlignment.CENTER, canvas)
    drawText(max(0, state.speedKmh.safeRoundToInt()).toString(), leftX, leftY - 44f, FighterHUDTheme.FontStyle.HEAVY_ITALIC_DISPLAY, 84f, palette.textPrimary, FighterHUDRenderer.TextAlignment.CENTER, canvas)
    drawText("KM/H", leftX, leftY + 46f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 12f, palette.textMuted, FighterHUDRenderer.TextAlignment.CENTER, canvas)

    if (!state.showPowerWaveformCard) {
        drawPrecisionArcGauge(rightX, rightY, rightR, 140f, 260f, pInfo.fraction, if (state.shouldShowNavWindow) 7f else 9f, 8, 0.78f, if (pInfo.isRegen) palette.accentRegen else palette.accentWarn, palette, drawNeedle = !state.shouldShowNavWindow, needleColor = palette.accentWarn, canvas = canvas)
        drawText(pInfo.value, rightX, rightY - (if (state.shouldShowNavWindow) 18f else 26f), FighterHUDTheme.FontStyle.BOLD_DISPLAY, if (state.shouldShowNavWindow) 24f else 38f, powerColor(pInfo.isRegen, pInfo.fraction, state.powerWatts != null, palette), FighterHUDRenderer.TextAlignment.CENTER, canvas)
        drawText("WATT", rightX, rightY + (if (state.shouldShowNavWindow) 12f else 22f), FighterHUDTheme.FontStyle.SEMIBOLD_UI, 10.5f, palette.textMuted, FighterHUDRenderer.TextAlignment.CENTER, canvas)
    }

    drawCompactGForceStrip(state, if (state.shouldShowNavWindow) 424f else 408f, 368f, 90f, palette, canvas)
    drawReactiveFooterBar(state, palette, canvas)
}

internal fun FighterHUDRenderer.drawScuderiaYellowTheme(state: HUDRenderState, canvas: Canvas) {
    val s = scratch
    val palette = FighterHUDTheme.palette(state)
    val stage = HUDResponsiveStage.resolve(state)
    val speedFrac = (state.speedKmh.finiteOr(0.0) / state.maxSpeedScale.kmh.toDouble()).toFloat().coerceIn(0f, 1f)
    val pInfo = formattedPowerReadout(state)
    val dialX = stage.heroCenterX
    val dialY = 196f
    val dialR = if (state.shouldShowNavWindow) 124f else 138f

    s.fillPaint.shader = null
    s.fillPaint.color = FighterHUDTheme.argb(0xFFD000)
    canvas.drawCircle(dialX, dialY, dialR, s.fillPaint)
    s.strokePaint.shader = null
    s.strokePaint.pathEffect = null
    s.strokePaint.color = FighterHUDTheme.argb(0x475569)
    s.strokePaint.strokeWidth = 4.5f
    canvas.drawCircle(dialX, dialY, dialR + 2f, s.strokePaint)

    val startRad = 135.0 * PI / 180.0
    val sweepRad = 270.0 * PI / 180.0
    for (i in 0..20) {
        val t = i / 20.0
        val a = startRad + sweepRad * t
        val isMajor = i % 2 == 0
        val rIn = dialR - (if (isMajor) 20f else 12f)
        val rOut = dialR - 5f
        s.strokePaint.color = if (t >= 0.80) FighterHUDTheme.argb(0xD90429) else FighterHUDTheme.argb(0x111827)
        s.strokePaint.strokeWidth = if (isMajor) 2.8f else 1.6f
        canvas.drawLine(dialX + cos(a).toFloat() * rIn, dialY + sin(a).toFloat() * rIn, dialX + cos(a).toFloat() * rOut, dialY + sin(a).toFloat() * rOut, s.strokePaint)
    }

    val nAngle = startRad + sweepRad * speedFrac
    val tipR = dialR - 12f
    val innerR = max(dialR * 0.66f, tipR - 26f)
    val cosA = cos(nAngle).toFloat()
    val sinA = sin(nAngle).toFloat()
    s.strokePaint.strokeCap = Paint.Cap.ROUND
    s.strokePaint.color = FighterHUDTheme.argb(0xDC0A2D, 0.28f)
    s.strokePaint.strokeWidth = 7.2f
    canvas.drawLine(dialX + cosA * innerR, dialY + sinA * innerR, dialX + cosA * tipR, dialY + sinA * tipR, s.strokePaint)
    s.strokePaint.color = FighterHUDTheme.argb(0xDC0A2D)
    s.strokePaint.strokeWidth = 4.2f
    canvas.drawLine(dialX + cosA * innerR, dialY + sinA * innerR, dialX + cosA * tipR, dialY + sinA * tipR, s.strokePaint)

    drawText("SCUDERIA", dialX, dialY - 68f, FighterHUDTheme.FontStyle.BOLD_ITALIC_UI, 11.5f, FighterHUDTheme.argb(0x111827), FighterHUDRenderer.TextAlignment.CENTER, canvas)
    drawText(max(0, state.speedKmh.safeRoundToInt()).toString(), dialX, dialY - 42f, FighterHUDTheme.FontStyle.HEAVY_ITALIC_DISPLAY, 80f, FighterHUDTheme.argb(0x0B0F19), FighterHUDRenderer.TextAlignment.CENTER, canvas)
    drawText("KM/H", dialX, dialY + 46f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 12f, FighterHUDTheme.argb(0x374151), FighterHUDRenderer.TextAlignment.CENTER, canvas)

    val peakFrac = (max(0.0, state.peakPowerWatts.toDouble()) / effectiveOutputScaleWatts(state)).toFloat().coerceIn(0f, 1f)
    drawSegmentedEnergyBar(24f, 344f, if (state.showPowerWaveformCard) 560f else 800f, 14f, 24, pInfo.fraction, peakFrac, pInfo.isRegen, slanted = true, palette = palette, canvas = canvas)
    drawCompactGForceStrip(state, stage.heroCenterX, 380f, 90f, palette, canvas)
    drawReactiveFooterBar(state, palette, canvas)
}
