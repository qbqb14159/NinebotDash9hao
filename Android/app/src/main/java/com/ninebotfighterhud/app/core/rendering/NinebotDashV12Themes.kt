package com.ninebotfighterhud.app.core.rendering

import android.graphics.Canvas
import android.graphics.DashPathEffect
import android.graphics.Paint
import android.graphics.RadialGradient
import android.graphics.Shader
import com.ninebotfighterhud.app.core.models.AccelerationUnit
import com.ninebotfighterhud.app.core.models.HUDRenderState
import com.ninebotfighterhud.app.core.models.HUDSafeAreaMode
import com.ninebotfighterhud.app.core.models.finiteOr
import com.ninebotfighterhud.app.core.models.safeRoundToInt
import java.util.Locale
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.roundToInt
import kotlin.math.sin

/**
 * v1.2.0 新增旗舰皮肤与全主题通用叠层（与 iOS NinebotDashV12Themes.swift 1:1 像素对齐）：
 * 1. 星际光速（STARLIGHT）：放射光速粒子流 + 左右多边形括号刻度 + 满功率全屏红温爆燃
 * 2. 复古双盘（TWIN DIAL）：拟物双圆速度/功率表 + 汽车油表式 E-1/2-F 电量尺 + 1.4s 开机满格扫表无缝衔接
 * 3. 全主题通用「实时功率波形浮窗」（默认关闭，严格位于九号右上安全区正下方）
 */

// MARK: - 1. 星际光速 (STARLIGHT / Interstellar Warp)

internal fun FighterHUDRenderer.drawInterstellarWarpTheme(state: HUDRenderState, canvas: Canvas) {
    val s = scratch
    if (state.safeAreaMode == HUDSafeAreaMode.PHONE_STANDALONE) {
        drawRightStandaloneBMSPod(state, canvas)
    }

    val cx = 424f
    val cy = 214f
    val rawPower = state.powerWatts ?: 0
    val isRegen = rawPower < -20
    val maxP = max(1000.0, state.maxPowerWatts)
    val powerRatio = (max(0, rawPower) / maxP).coerceIn(0.0, 1.2)
    val speedRatio = (state.speedKmh / max(40.0, state.maxSpeedScale.kmh.toDouble())).coerceIn(0.0, 1.0)
    val load = max(speedRatio * 0.72, min(1.0, powerRatio))

    val heatIntensity: Float = if (isRegen) 0f else {
        val byPower = max(0.0, (powerRatio - 0.72) / 0.28)
        val byRedline = if (state.isRedline) max(0.55, (speedRatio - 0.78) / 0.22) else 0.0
        min(1.0, max(byPower, byRedline)).toFloat()
    }

    val primaryRgb: Triple<Float, Float, Float>
    val modeBadge: String
    when {
        isRegen -> {
            primaryRgb = Triple(0.10f, 0.90f, 0.56f)
            modeBadge = "REGEN"
        }
        heatIntensity > 0.35f -> {
            primaryRgb = lerpRgb(Triple(1.0f, 0.42f, 0.14f), Triple(1.0f, 0.16f, 0.26f), heatIntensity)
            modeBadge = "X1 MAX"
        }
        load >= 0.42 -> {
            primaryRgb = lerpRgb(Triple(0.18f, 0.72f, 1.0f), Triple(1.0f, 0.48f, 0.16f), ((load - 0.42) / 0.36).toFloat())
            modeBadge = "X1"
        }
        state.speedKmh >= 1.0 || rawPower > 40 -> {
            primaryRgb = Triple(0.20f, 0.76f, 1.0f)
            modeBadge = "C"
        }
        else -> {
            primaryRgb = Triple(0.35f, 0.86f, 0.98f)
            modeBadge = "ECO"
        }
    }
    val primaryColor = rgbColor(primaryRgb, 1f)

    // 1.1 背景光晕 + 满功率全屏红温爆燃渐变
    val bgInner = rgbColor(lerpRgb(primaryRgb, Triple(1.0f, 0.16f, 0.12f), heatIntensity), 0.14f + heatIntensity * 0.42f)
    val bgMid = rgbColor(lerpRgb(primaryRgb, Triple(0.95f, 0.22f, 0.08f), heatIntensity), 0.04f + heatIntensity * 0.24f)
    s.fillPaint.clearShadowLayer()
    s.fillPaint.shader = RadialGradient(
        cx, cy, 430f + heatIntensity * 90f,
        intArrayOf(bgInner, bgMid, 0x00000000),
        floatArrayOf(0f, 0.55f, 1f),
        Shader.TileMode.CLAMP
    )
    canvas.drawRect(0f, 0f, FighterHUDTheme.BASE_WIDTH, FighterHUDTheme.BASE_HEIGHT, s.fillPaint)
    s.fillPaint.shader = null

    // 1.2 放射状星际穿越光速粒子流（24 条随速/随功率加速的径向射线，对齐 iOS v1.2.1 稳态渲染）
    s.strokePaint.shader = null
    s.strokePaint.clearShadowLayer()
    s.strokePaint.pathEffect = null
    s.strokePaint.strokeCap = Paint.Cap.ROUND
    val particleSpeed = 0.32 + load * 2.15 + heatIntensity * 1.1
    val streakCount = 24
    val animT = state.animationTime.finiteOr(0.0)
    for (i in 0 until streakCount) {
        val seed = i * 1.61803398875
        val angle = ((i.toDouble() / streakCount) * PI * 2.0 + sin(seed * 7.1) * 0.08).toFloat()
        val rawPhase = animT * particleSpeed + (seed % 1.0)
        val phase = ((rawPhase % 1.0) + 1.0) % 1.0
        val rStart = (68.0 + phase * phase * 330.0).toFloat()
        val streakLen = (10.0 + phase * (24.0 + load * 62.0 + heatIntensity * 34.0)).toFloat()
        val rEnd = rStart + streakLen
        val cosA = cos(angle)
        val sinA = sin(angle)
        val alpha = (sin(phase * PI).toFloat() * (0.28f + load.toFloat() * 0.52f + heatIntensity * 0.20f)).coerceIn(0f, 0.95f)
        s.strokePaint.color = rgbColor(lerpRgb(primaryRgb, Triple(1.0f, 0.88f, 0.65f), phase.toFloat() * 0.45f), alpha)
        s.strokePaint.strokeWidth = (if (i % 4 == 0) 2.4f else 1.3f) + heatIntensity * 0.9f
        canvas.drawLine(cx + cosA * rStart, cy + sinA * rStart, cx + cosA * rEnd, cy + sinA * rEnd, s.strokePaint)
    }

    // 1.3 左右对称多边形括号刻度
    s.strokePaint.strokeJoin = Paint.Join.ROUND
    for (side in floatArrayOf(-1f, 1f)) {
        val innerX = cx + side * 144f
        val outerX = cx + side * 184f
        val topY = 104f
        val botY = 324f
        val kneeTopY = 148f
        val kneeBotY = 280f

        s.path.reset()
        s.path.moveTo(innerX, topY)
        s.path.lineTo(outerX, kneeTopY)
        s.path.lineTo(outerX, kneeBotY)
        s.path.lineTo(innerX, botY)

        s.strokePaint.color = FighterHUDTheme.withAlpha(primaryColor, 0.24f + heatIntensity * 0.16f)
        s.strokePaint.strokeWidth = 8.0f + heatIntensity * 2.5f
        canvas.drawPath(s.path, s.strokePaint)

        s.strokePaint.color = rgbColor(lerpRgb(primaryRgb, Triple(1.0f, 0.92f, 0.85f), 0.2f), 0.94f)
        s.strokePaint.strokeWidth = 3.2f
        canvas.drawPath(s.path, s.strokePaint)

        val segCount = 14
        val fillFrac = if (side < 0f) min(1.0, powerRatio).toFloat() else speedRatio.toFloat()
        val litCount = (fillFrac * segCount).safeRoundToInt()
        for (seg in 0 until segCount) {
            val frac = seg.toFloat() / (segCount - 1)
            val y = botY - 26f - frac * (botY - topY - 52f)
            val xOuter = outerX - side * 10f
            val xInner = xOuter - side * (if (seg % 3 == 0) 14f else 9f)
            val lit = seg < litCount
            s.strokePaint.color = if (lit) {
                rgbColor(lerpRgb(primaryRgb, Triple(1.0f, 0.95f, 0.9f), frac * 0.35f), 0.95f)
            } else {
                FighterHUDTheme.argb(0x334155, 0.48f)
            }
            s.strokePaint.strokeWidth = if (seg % 3 == 0) 2.6f else 1.8f
            canvas.drawLine(xOuter, y, xInner, y, s.strokePaint)
        }
    }

    // 1.4 模式徽章 + 超大数字时速
    val badgeW = 74f
    s.rectF.set(cx - badgeW / 2f, 86f, cx + badgeW / 2f, 108f)
    s.fillPaint.color = rgbColor(primaryRgb, 0.22f)
    canvas.drawRoundRect(s.rectF, 11f, 11f, s.fillPaint)
    s.strokePaint.color = primaryColor
    s.strokePaint.strokeWidth = 1.2f
    canvas.drawRoundRect(s.rectF, 11f, 11f, s.strokePaint)

    drawText(modeBadge, cx, 89f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 13f, primaryColor, FighterHUDRenderer.TextAlignment.CENTER, canvas)

    val speedGlow = rgbColor(lerpRgb(primaryRgb, Triple(1.0f, 0.20f, 0.14f), heatIntensity), 0.72f)
    drawText(
        text = max(0, state.speedKmh.safeRoundToInt()).toString(),
        x = cx,
        y = 120f,
        style = FighterHUDTheme.FontStyle.HEAVY_ITALIC_DISPLAY,
        size = 136f,
        color = FighterHUDTheme.HUD_WHITE,
        alignment = FighterHUDRenderer.TextAlignment.CENTER,
        canvas = canvas,
        shadowRadius = 16f + heatIntensity * 12f,
        shadowColor = speedGlow
    )
    drawText("KM/H", cx, 268f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 16f, primaryColor, FighterHUDRenderer.TextAlignment.CENTER, canvas)

    val pct = (min(1.0, abs(rawPower.toDouble()) / maxP) * 100.0).safeRoundToInt()
    drawText(
        if (isRegen) "动能回收 ${abs(rawPower)} W" else "POWER  $pct%",
        cx, 296f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 14f,
        if (isRegen) FighterHUDTheme.HUD_EMERALD else FighterHUDTheme.HUD_SOFT_WHITE,
        FighterHUDRenderer.TextAlignment.CENTER, canvas
    )

    // 1.5 左右遥测数据
    val powerValText = state.powerWatts?.let { "$it W" } ?: "-- W"
    drawText("POWER W", 118f, 278f, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 11f, FighterHUDTheme.HUD_LABEL_GRAY, FighterHUDRenderer.TextAlignment.CENTER, canvas)
    drawText(powerValText, 118f, 300f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 26f, if (isRegen) FighterHUDTheme.HUD_EMERALD else primaryColor, FighterHUDRenderer.TextAlignment.CENTER, canvas)

    val peakKwVal = state.peakPowerWatts.toDouble() / 1000.0
    val peakKw = String.format(Locale.US, "%.1f kW", peakKwVal)
    drawText("PEAK", 730f, 278f, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 11f, FighterHUDTheme.HUD_LABEL_GRAY, FighterHUDRenderer.TextAlignment.CENTER, canvas)
    drawText(peakKw, 730f, 298f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 22f, FighterHUDTheme.HUD_SOFT_WHITE, FighterHUDRenderer.TextAlignment.CENTER, canvas)
    val gStr = if (state.accelerationUnit == AccelerationUnit.G_FORCE) {
        String.format(Locale.US, "%+.2f G", state.longitudinalG)
    } else {
        String.format(Locale.US, "%+.1f m/s²", state.longitudinalG * 9.80665)
    }
    drawText(gStr, 730f, 328f, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 13f, FighterHUDTheme.HUD_SUBTEXT, FighterHUDRenderer.TextAlignment.CENTER, canvas)

    // 1.6 底部电池进度条与行程底栏
    drawStarlightFooterBar(state, primaryColor, canvas)
}

private fun FighterHUDRenderer.drawStarlightFooterBar(state: HUDRenderState, accent: Int, canvas: Canvas) {
    val s = scratch
    s.fillPaint.shader = null
    s.fillPaint.clearShadowLayer()
    s.fillPaint.color = FighterHUDTheme.argb(0xFFFFFF, 0.10f)
    canvas.drawRect(24f, 382f, 824f, 383f, s.fillPaint)

    val soc = (state.socPercent ?: 0).coerceIn(0, 100)
    val socText = state.socPercent?.let { "$it%" } ?: "--%"
    val rangeText = state.estimatedRangeKm?.let { String.format(Locale.US, "%.0f km", it) } ?: "-- km"

    s.rectF.set(322f, 404f, 526f, 414f)
    s.fillPaint.color = FighterHUDTheme.argb(0x1E293B)
    canvas.drawRoundRect(s.rectF, 5f, 5f, s.fillPaint)
    val fillW = 204f * soc / 100f
    if (fillW > 2f) {
        s.fillPaint.color = when {
            soc <= 20 -> FighterHUDTheme.HUD_CRIMSON
            soc <= 40 -> FighterHUDTheme.HUD_AMBER
            else -> FighterHUDTheme.HUD_EMERALD
        }
        s.rectF.set(322f, 404f, 322f + fillW, 414f)
        canvas.drawRoundRect(s.rectF, 5f, 5f, s.fillPaint)
    }

    drawText(socText, 310f, 398f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 17f, FighterHUDTheme.HUD_WHITE, FighterHUDRenderer.TextAlignment.RIGHT, canvas)
    drawText(rangeText, 538f, 398f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 17f, FighterHUDTheme.HUD_SOFT_WHITE, FighterHUDRenderer.TextAlignment.LEFT, canvas)
    drawText(String.format(Locale.US, "TRIP %.1f km", state.tripDistanceKm), 40f, 400f, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 14f, FighterHUDTheme.HUD_SUBTEXT, FighterHUDRenderer.TextAlignment.LEFT, canvas)
    drawText(String.format(Locale.US, "MAX %.0f km/h", state.maxSpeedKmh), 808f, 400f, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 14f, accent, FighterHUDRenderer.TextAlignment.RIGHT, canvas)
}

// MARK: - 2. 复古双盘 (TWIN DIAL / Classic Mechanical Twin-Gauge + Startup Sweep)

internal fun FighterHUDRenderer.drawClassicTwinDialTheme(state: HUDRenderState, canvas: Canvas) {
    val s = scratch
    if (state.safeAreaMode == HUDSafeAreaMode.PHONE_STANDALONE) {
        drawRightStandaloneBMSPod(state, canvas)
    }

    val p = state.sweepProgress.coerceIn(0.0, 1.0)
    val isSweeping = p < 0.999
    val maxDialSpeed = max(60.0, state.maxSpeedScale.kmh.toDouble())
    val liveSpeedFrac = (state.speedKmh / maxDialSpeed).coerceIn(0.0, 1.0)
    val maxP = max(1000.0, state.maxPowerWatts)
    val maxR = max(500.0, state.maxRegenWatts)
    val rawPower = (state.powerWatts ?: 0).toDouble()
    val livePowerNorm = if (rawPower < 0) {
        max(0.0, 0.25 + (rawPower / maxR) * 0.25)
    } else {
        min(1.0, 0.25 + (rawPower / maxP) * 0.75)
    }
    val liveSocFrac = ((state.socPercent ?: 0) / 100.0).coerceIn(0.0, 1.0)

    val displaySpeedFrac: Double
    val displayPowerNorm: Double
    val displaySocFrac: Double
    if (isSweeping) {
        if (p < 0.52) {
            val u = easeInOutCubic(p / 0.52)
            displaySpeedFrac = u
            displayPowerNorm = 0.25 + u * 0.75
            displaySocFrac = u
        } else {
            val u = easeInOutCubic((p - 0.52) / 0.48)
            displaySpeedFrac = 1.0 + (liveSpeedFrac - 1.0) * u
            displayPowerNorm = 1.0 + (livePowerNorm - 1.0) * u
            displaySocFrac = 1.0 + (liveSocFrac - 1.0) * u
        }
    } else {
        displaySpeedFrac = liveSpeedFrac
        displayPowerNorm = livePowerNorm
        displaySocFrac = liveSocFrac
    }

    val isWarmGlow = state.isRedline || rawPower > maxP * 0.65
    val haloRgb = if (isWarmGlow) Triple(1.0f, 0.36f, 0.14f) else Triple(0.36f, 0.52f, 1.0f)

    // 2.1 左大圆速度机械表（导航窗开启时自动右移避让，100% 不被左上导航窗遮挡）
    val navOn = state.shouldShowNavWindow
    val sx = if (navOn) 348f else 236f
    val sy = if (navOn) 242f else 238f
    val speedR = if (navOn) 112f else 136f
    drawMechanicalDialShell(sx, sy, speedR, haloRgb, canvas)

    val speedStartDeg = 135.0
    val speedSweepDeg = 270.0
    val majorSteps = (maxDialSpeed / 10.0).toInt()
    val totalTicks = majorSteps * 5
    s.strokePaint.shader = null
    s.strokePaint.clearShadowLayer()
    s.strokePaint.pathEffect = null
    s.strokePaint.strokeCap = Paint.Cap.BUTT

    for (i in 0..totalTicks) {
        val frac = i.toDouble() / totalTicks
        val ang = Math.toRadians(speedStartDeg + speedSweepDeg * frac)
        val isMajor = i % 5 == 0
        val inRed = frac >= 0.80
        val innerR = speedR - if (isMajor) 22f else 14f
        val outerR = speedR - 7f
        val cosA = cos(ang).toFloat()
        val sinA = sin(ang).toFloat()
        s.strokePaint.color = when {
            inRed -> FighterHUDTheme.HUD_CRIMSON
            isMajor -> FighterHUDTheme.HUD_WHITE
            else -> FighterHUDTheme.argb(0x94A3B8, 0.72f)
        }
        s.strokePaint.strokeWidth = if (isMajor) 2.4f else 1.2f
        canvas.drawLine(sx + cosA * innerR, sy + sinA * innerR, sx + cosA * outerR, sy + sinA * outerR, s.strokePaint)

        if (isMajor) {
            val valNum = (i / 5) * 10
            val labelR = speedR - 36f
            drawText(
                valNum.toString(),
                sx + cosA * labelR,
                sy + sinA * labelR - 6f,
                FighterHUDTheme.FontStyle.BOLD_DISPLAY,
                12f,
                if (inRed) FighterHUDTheme.HUD_CRIMSON else FighterHUDTheme.HUD_SOFT_WHITE,
                FighterHUDRenderer.TextAlignment.CENTER,
                canvas
            )
        }
    }

    drawText(
        if (isSweeping) "SELF CHECK" else if (state.isRedline) "SPORT MAX" else "READY",
        sx, sy - 46f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 11f,
        if (isSweeping) FighterHUDTheme.HUD_AMBER else FighterHUDTheme.HUD_EMERALD,
        FighterHUDRenderer.TextAlignment.CENTER, canvas
    )
    drawText(max(0, state.speedKmh.safeRoundToInt()).toString(), sx, sy + 24f, FighterHUDTheme.FontStyle.HEAVY_ITALIC_DISPLAY, 46f, FighterHUDTheme.HUD_WHITE, FighterHUDRenderer.TextAlignment.CENTER, canvas)
    drawText("KM/H", sx, sy + 72f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 11.5f, FighterHUDTheme.HUD_LABEL_GRAY, FighterHUDRenderer.TextAlignment.CENTER, canvas)

    drawMechanicalNeedle(
        sx, sy,
        Math.toRadians(speedStartDeg + speedSweepDeg * displaySpeedFrac),
        speedR - 18f, 22f, FighterHUDTheme.argb(0xFF3B30), canvas
    )

    // 2.2 右小圆功率/动能回收机械表（xMax <= 614 < 618，严格避开九号右上卡）
    val px = if (navOn) 540f else 504f
    val py = if (navOn) 256f else 214f
    val powerR = if (navOn) 72f else 98f
    drawMechanicalDialShell(px, py, powerR, if (rawPower < -20) Triple(0.10f, 0.90f, 0.56f) else haloRgb, canvas)

    s.ovalF.set(px - (powerR - 11f), py - (powerR - 11f), px + (powerR - 11f), py + (powerR - 11f))
    s.strokePaint.strokeWidth = 5f
    s.strokePaint.strokeCap = Paint.Cap.ROUND
    s.strokePaint.color = FighterHUDTheme.HUD_EMERALD
    canvas.drawArc(s.ovalF, 135f, 270f * 0.24f, false, s.strokePaint)
    s.strokePaint.color = FighterHUDTheme.HUD_CRIMSON
    canvas.drawArc(s.ovalF, 135f + 270f * 0.78f, 270f * 0.22f, false, s.strokePaint)

    s.strokePaint.strokeCap = Paint.Cap.BUTT
    for (i in 0..20) {
        val frac = i / 20.0
        val ang = Math.toRadians(135.0 + 270.0 * frac)
        val isMajor = i % 5 == 0
        val cosA = cos(ang).toFloat()
        val sinA = sin(ang).toFloat()
        s.strokePaint.color = if (isMajor) FighterHUDTheme.HUD_WHITE else FighterHUDTheme.argb(0x94A3B8, 0.65f)
        s.strokePaint.strokeWidth = if (isMajor) 2.0f else 1.1f
        val rIn = powerR - if (isMajor) 22f else 16f
        val rOut = powerR - 8f
        canvas.drawLine(px + cosA * rIn, py + sinA * rIn, px + cosA * rOut, py + sinA * rOut, s.strokePaint)
    }

    drawText("CHG", px - powerR * 0.44f, py + powerR * 0.44f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, if (navOn) 8.5f else 10f, FighterHUDTheme.HUD_EMERALD, FighterHUDRenderer.TextAlignment.CENTER, canvas)
    drawText("PWR", px + powerR * 0.44f, py + powerR * 0.44f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, if (navOn) 8.5f else 10f, FighterHUDTheme.HUD_CRIMSON, FighterHUDRenderer.TextAlignment.CENTER, canvas)
    val powerReadout = state.powerWatts?.let { "$it W" } ?: "-- W"
    drawText(powerReadout, px, py + powerR * 0.28f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, if (navOn) 14f else 17f, if (rawPower < -20) FighterHUDTheme.HUD_EMERALD else FighterHUDTheme.HUD_SOFT_WHITE, FighterHUDRenderer.TextAlignment.CENTER, canvas)

    drawMechanicalNeedle(
        px, py,
        Math.toRadians(135.0 + 270.0 * displayPowerNorm),
        powerR - 18f, 16f,
        if (rawPower < -20) FighterHUDTheme.HUD_EMERALD else FighterHUDTheme.argb(0xFF8A2B),
        canvas
    )

    // 2.3 右下汽车油表风格电量尺（E — 1/2 — F）
    drawFuelStyleBatteryScale(state, displaySocFrac, canvas)

    // 2.4 底部 5 列行程栏
    drawTwinDialFooter(state, canvas)
}

private fun FighterHUDRenderer.drawMechanicalDialShell(
    cx: Float,
    cy: Float,
    radius: Float,
    haloRgb: Triple<Float, Float, Float>,
    canvas: Canvas
) {
    val s = scratch
    s.fillPaint.clearShadowLayer()
    s.fillPaint.shader = RadialGradient(
        cx, cy, radius + 24f,
        intArrayOf(rgbColor(haloRgb, 0.24f), 0x00000000),
        floatArrayOf(0.65f, 1f),
        Shader.TileMode.CLAMP
    )
    canvas.drawCircle(cx, cy, radius + 24f, s.fillPaint)
    s.fillPaint.shader = null
    s.fillPaint.color = FighterHUDTheme.argb(0x0B0F17, 0.96f)
    canvas.drawCircle(cx, cy, radius, s.fillPaint)

    s.strokePaint.shader = null
    s.strokePaint.clearShadowLayer()
    s.strokePaint.pathEffect = null
    s.strokePaint.color = FighterHUDTheme.argb(0x94A3B8, 0.62f)
    s.strokePaint.strokeWidth = 3f
    canvas.drawCircle(cx, cy, radius, s.strokePaint)
    s.strokePaint.color = rgbColor(haloRgb, 0.55f)
    s.strokePaint.strokeWidth = 1.4f
    canvas.drawCircle(cx, cy, radius - 5f, s.strokePaint)
}

private fun FighterHUDRenderer.drawMechanicalNeedle(
    cx: Float,
    cy: Float,
    angleRad: Double,
    length: Float,
    tail: Float,
    color: Int,
    canvas: Canvas
) {
    val s = scratch
    val cosA = cos(angleRad).toFloat()
    val sinA = sin(angleRad).toFloat()
    val tipX = cx + cosA * length
    val tipY = cy + sinA * length
    val backX = cx - cosA * tail
    val backY = cy - sinA * tail
    val perpX = -sinA * 3.8f
    val perpY = cosA * 3.8f

    s.path.reset()
    s.path.moveTo(tipX, tipY)
    s.path.lineTo(cx + perpX, cy + perpY)
    s.path.lineTo(backX, backY)
    s.path.lineTo(cx - perpX, cy - perpY)
    s.path.close()

    s.strokePaint.shader = null
    s.strokePaint.clearShadowLayer()
    s.strokePaint.color = FighterHUDTheme.withAlpha(color, 0.30f)
    s.strokePaint.strokeWidth = 4.0f
    canvas.drawPath(s.path, s.strokePaint)

    s.fillPaint.shader = null
    s.fillPaint.clearShadowLayer()
    s.fillPaint.color = color
    canvas.drawPath(s.path, s.fillPaint)

    s.fillPaint.color = FighterHUDTheme.argb(0x1E293B)
    canvas.drawCircle(cx, cy, 10f, s.fillPaint)
    s.strokePaint.color = FighterHUDTheme.argb(0xCBD5E1, 0.85f)
    s.strokePaint.strokeWidth = 1.6f
    canvas.drawCircle(cx, cy, 10f, s.strokePaint)
}

private fun FighterHUDRenderer.drawFuelStyleBatteryScale(
    state: HUDRenderState,
    displaySocFrac: Double,
    canvas: Canvas
) {
    val s = scratch
    val left = 626f
    val top = 292f
    val right = 828f
    val bottom = 372f
    s.rectF.set(left, top, right, bottom)
    s.fillPaint.shader = null
    s.fillPaint.clearShadowLayer()
    s.fillPaint.color = FighterHUDTheme.argb(0x0D131F, 0.90f)
    canvas.drawRoundRect(s.rectF, 12f, 12f, s.fillPaint)
    s.strokePaint.color = FighterHUDTheme.argb(0x334155, 0.65f)
    s.strokePaint.strokeWidth = 1.0f
    canvas.drawRoundRect(s.rectF, 12f, 12f, s.strokePaint)

    val socText = state.socPercent?.let { "$it%" } ?: "--%"
    val rangeText = state.estimatedRangeKm?.let { String.format(Locale.US, "续航 %.0f km", it) } ?: "续航 -- km"
    drawText("电量 $socText", left + 12f, top + 10f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 15f, FighterHUDTheme.HUD_WHITE, FighterHUDRenderer.TextAlignment.LEFT, canvas)
    drawText(rangeText, right - 12f, top + 12f, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 12f, FighterHUDTheme.HUD_SUBTEXT, FighterHUDRenderer.TextAlignment.RIGHT, canvas)

    val barLeft = left + 18f
    val barRight = right - 18f
    val barY = top + 46f
    val barW = barRight - barLeft
    for (i in 0..8) {
        val x = barLeft + barW * (i / 8f)
        val tall = i == 0 || i == 4 || i == 8
        s.strokePaint.color = if (i <= 1) FighterHUDTheme.HUD_CRIMSON else FighterHUDTheme.argb(0xCBD5E1, if (tall) 0.9f else 0.45f)
        s.strokePaint.strokeWidth = if (tall) 2.0f else 1.2f
        canvas.drawLine(x, barY - if (tall) 8f else 5f, x, barY + 2f, s.strokePaint)
    }

    val px = barLeft + barW * displaySocFrac.coerceIn(0.0, 1.0).toFloat()
    s.path.reset()
    s.path.moveTo(px, barY - 12f)
    s.path.lineTo(px - 5.5f, barY - 2f)
    s.path.lineTo(px + 5.5f, barY - 2f)
    s.path.close()
    s.fillPaint.color = if (displaySocFrac <= 0.2) FighterHUDTheme.HUD_CRIMSON else FighterHUDTheme.HUD_EMERALD
    canvas.drawPath(s.path, s.fillPaint)

    drawText("E", barLeft, barY + 8f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 11f, FighterHUDTheme.HUD_CRIMSON, FighterHUDRenderer.TextAlignment.CENTER, canvas)
    drawText("1/2", (barLeft + barRight) * 0.5f, barY + 8f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 10.5f, FighterHUDTheme.HUD_SUBTEXT, FighterHUDRenderer.TextAlignment.CENTER, canvas)
    drawText("F", barRight, barY + 8f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 11f, FighterHUDTheme.HUD_WHITE, FighterHUDRenderer.TextAlignment.CENTER, canvas)
}

private fun FighterHUDRenderer.drawTwinDialFooter(state: HUDRenderState, canvas: Canvas) {
    val s = scratch
    val yBase = 396f
    s.fillPaint.shader = null
    s.fillPaint.clearShadowLayer()
    s.fillPaint.color = FighterHUDTheme.argb(0xFFFFFF, 0.10f)
    canvas.drawRect(24f, yBase - 6f, 824f, yBase - 5f, s.fillPaint)

    val mins = max(0, (state.rideDurationSeconds / 60.0).safeRoundToInt())
    s.date.time = state.timestampMillis
    val timeStr = s.timeFormatter.format(s.date)
    val items = listOf(
        Triple("单次里程", String.format(Locale.US, "%.1f km", state.tripDistanceKm), 104f),
        Triple("骑行时长", "$mins min", 268f),
        Triple("平均速度", String.format(Locale.US, "%.0f km/h", state.avgSpeedKmh), 424f),
        Triple("本程极速", String.format(Locale.US, "%.0f km/h", state.maxSpeedKmh), 584f),
        Triple("当前时间", timeStr, 748f)
    )
    for ((title, value, cx) in items) {
        drawText(title, cx, yBase + 2f, FighterHUDTheme.FontStyle.MEDIUM_UI, 11f, FighterHUDTheme.HUD_LABEL_GRAY, FighterHUDRenderer.TextAlignment.CENTER, canvas)
        drawText(value, cx, yBase + 20f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 17f, FighterHUDTheme.HUD_WHITE, FighterHUDRenderer.TextAlignment.CENTER, canvas)
    }
}

// MARK: - 3. 全主题通用「实时功率波形浮窗」

internal fun FighterHUDRenderer.drawPowerWaveformOverlay(state: HUDRenderState, canvas: Canvas) {
    val s = scratch
    val left = 604f
    val top = 282f
    val right = 834f
    val bottom = 382f

    s.rectF.set(left, top, right, bottom)
    s.fillPaint.shader = null
    s.fillPaint.clearShadowLayer()
    s.fillPaint.color = FighterHUDTheme.argb(0x070D19, 0.88f)
    canvas.drawRoundRect(s.rectF, 14f, 14f, s.fillPaint)
    s.strokePaint.shader = null
    s.strokePaint.clearShadowLayer()
    s.strokePaint.pathEffect = null
    s.strokePaint.color = FighterHUDTheme.argb(0x38BDF8, 0.42f)
    s.strokePaint.strokeWidth = 1.1f
    canvas.drawRoundRect(s.rectF, 14f, 14f, s.strokePaint)

    val curW = state.powerWatts ?: 0
    val isRegen = curW < -20
    val curStr = state.powerWatts?.let { String.format(Locale.US, "%.1f kW", it / 1000.0) } ?: "-- kW"
    val peakKwVal = state.peakPowerWatts.toDouble() / 1000.0
    val peakStr = String.format(Locale.US, "峰值 %.1f", peakKwVal)

    drawText("POWER 实时波形", left + 10f, top + 7f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 10.5f, FighterHUDTheme.HUD_LABEL_GRAY, FighterHUDRenderer.TextAlignment.LEFT, canvas)
    drawText(curStr, right - 10f, top + 6f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 13.5f, if (isRegen) FighterHUDTheme.HUD_EMERALD else FighterHUDTheme.HUD_CYAN, FighterHUDRenderer.TextAlignment.RIGHT, canvas)

    val pLeft = left + 10f
    val pTop = top + 28f
    val pWidth = (right - left) - 20f
    val pHeight = 50f
    val pBottom = pTop + pHeight
    val maxP = max(1200.0, state.maxPowerWatts)
    val minP = -max(600.0, state.maxRegenWatts)
    val span = maxP - minP
    val zeroY = pBottom - ((0.0 - minP) / span).toFloat() * pHeight

    s.strokePaint.color = FighterHUDTheme.argb(0x64748B, 0.45f)
    s.strokePaint.strokeWidth = 0.9f
    s.strokePaint.pathEffect = s.waveformDashEffect
    canvas.drawLine(pLeft, zeroY, pLeft + pWidth, zeroY, s.strokePaint)
    s.strokePaint.pathEffect = null

    val samples = if (state.powerHistoryWatts.isEmpty()) listOf(curW) else state.powerHistoryWatts
    if (samples.size >= 2) {
        s.path.reset()
        s.auxPath.reset()
        val stepX = pWidth / max(1, samples.size - 1)
        for (i in samples.indices) {
            val clamped = samples[i].toDouble().coerceIn(minP, maxP)
            val x = pLeft + i * stepX
            val y = pBottom - ((clamped - minP) / span).toFloat() * pHeight
            if (i == 0) {
                s.path.moveTo(x, y)
                s.auxPath.moveTo(x, zeroY)
                s.auxPath.lineTo(x, y)
            } else {
                s.path.lineTo(x, y)
                s.auxPath.lineTo(x, y)
            }
            if (i == samples.lastIndex) {
                s.auxPath.lineTo(x, zeroY)
                s.auxPath.close()
            }
        }
        s.fillPaint.color = if (isRegen) FighterHUDTheme.argb(0x18E88A, 0.22f) else FighterHUDTheme.argb(0x38BDF8, 0.22f)
        canvas.drawPath(s.auxPath, s.fillPaint)

        s.strokePaint.color = when {
            isRegen -> FighterHUDTheme.HUD_EMERALD
            curW >= maxP * 0.78 -> FighterHUDTheme.HUD_CRIMSON
            else -> FighterHUDTheme.argb(0x38BDF8)
        }
        s.strokePaint.strokeWidth = 2.0f
        s.strokePaint.strokeCap = Paint.Cap.ROUND
        s.strokePaint.strokeJoin = Paint.Join.ROUND
        canvas.drawPath(s.path, s.strokePaint)
    }

    drawText(peakStr, left + 10f, bottom - 17f, FighterHUDTheme.FontStyle.MEDIUM_UI, 10f, FighterHUDTheme.HUD_SUBTEXT, FighterHUDRenderer.TextAlignment.LEFT, canvas)
    drawText("回充 ${state.peakRegenWatts}W", right - 10f, bottom - 17f, FighterHUDTheme.FontStyle.MEDIUM_UI, 10f, FighterHUDTheme.HUD_EMERALD, FighterHUDRenderer.TextAlignment.RIGHT, canvas)
}

private fun easeInOutCubic(t: Double): Double {
    val x = t.coerceIn(0.0, 1.0)
    return if (x < 0.5) 4.0 * x * x * x else 1.0 - (-2.0 * x + 2.0).pow(3.0) / 2.0
}

private fun lerpRgb(
    a: Triple<Float, Float, Float>,
    b: Triple<Float, Float, Float>,
    t: Float
): Triple<Float, Float, Float> {
    val c = t.coerceIn(0f, 1f)
    return Triple(
        a.first + (b.first - a.first) * c,
        a.second + (b.second - a.second) * c,
        a.third + (b.third - a.third) * c
    )
}

private fun rgbColor(rgb: Triple<Float, Float, Float>, alpha: Float): Int {
    val a = (alpha.finiteOr(0f).coerceIn(0f, 1f) * 255f).safeRoundToInt()
    val r = (rgb.first.finiteOr(0f).coerceIn(0f, 1f) * 255f).safeRoundToInt()
    val g = (rgb.second.finiteOr(0f).coerceIn(0f, 1f) * 255f).safeRoundToInt()
    val b = (rgb.third.finiteOr(0f).coerceIn(0f, 1f) * 255f).safeRoundToInt()
    return (a shl 24) or (r shl 16) or (g shl 8) or b
}
