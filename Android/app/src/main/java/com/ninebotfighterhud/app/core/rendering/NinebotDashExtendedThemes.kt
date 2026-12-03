package com.ninebotfighterhud.app.core.rendering

import android.graphics.Canvas
import android.graphics.DashPathEffect
import android.graphics.Paint
import android.graphics.RadialGradient
import android.graphics.Shader
import com.ninebotfighterhud.app.core.models.HUDRenderState
import com.ninebotfighterhud.app.core.models.HUDSafeAreaMode
import com.ninebotfighterhud.app.core.models.finiteOr
import com.ninebotfighterhud.app.core.models.safeRoundToInt
import java.util.Locale
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.max
import kotlin.math.roundToInt
import kotlin.math.sin

/**
 * 9 套扩展旗舰与创意皮肤（与 iOS `NinebotDashExtendedThemes.swift` 1:1 像素级对齐）：
 * 【官方旗舰扩展（3 套）】
 * 1. 钛曜巨盘（APEX_DIAL）
 * 2. 运动霓虹（CYBER_SPORT）
 * 3. 超维引擎（HYPERDRIVE）
 * 【创意系列皮肤（6 套）】
 * 4. 月球（MOON）
 * 5. 光点（LIGHT_DOTS）
 * 6. 掌上街机（POCKET_ARCADE）
 * 7. 投币乐园（COIN_OP）
 * 8. 风线（WINDLINE）
 * 9. 轨道哨站（ORBITAL_POST）
 */

// MARK: - 1. 钛曜巨盘 (APEX DIAL)

internal fun FighterHUDRenderer.drawApexDialTheme(state: HUDRenderState, canvas: Canvas) {
    val s = scratch
    if (state.safeAreaMode == HUDSafeAreaMode.PHONE_STANDALONE) {
        drawRightStandaloneBMSPod(state, canvas)
    }

    val cx = 424f
    val cy = 244f
    val radius = 176f
    val startDeg = 140f
    val sweepDeg = 260f

    // 钛金径向背光
    val glowRadius = radius + 24f
    val glowC0 = FighterHUDTheme.argb(if (state.isRedline) 0xFF2452 else 0x38BDF8, 0.16f)
    val glowC1 = FighterHUDTheme.argb(0x000000, 0f)
    s.fillPaint.clearShadowLayer()
    s.fillPaint.shader = RadialGradient(
        cx, cy, glowRadius,
        intArrayOf(glowC0, glowC0, glowC1),
        floatArrayOf(0f, 20f / glowRadius, 1f),
        Shader.TileMode.CLAMP
    )
    canvas.drawCircle(cx, cy, glowRadius, s.fillPaint)
    s.fillPaint.shader = null

    // 外圈钛金拉丝双环
    s.strokePaint.shader = null
    s.strokePaint.clearShadowLayer()
    s.strokePaint.pathEffect = null
    s.strokePaint.strokeCap = Paint.Cap.BUTT
    s.strokePaint.color = FighterHUDTheme.argb(0x64748B, 0.55f)
    s.strokePaint.strokeWidth = 3.0f
    canvas.drawCircle(cx, cy, radius, s.strokePaint)
    s.strokePaint.color = FighterHUDTheme.argb(0xCBD5E1, 0.25f)
    s.strokePaint.strokeWidth = 1.2f
    canvas.drawCircle(cx, cy, radius - 8f, s.strokePaint)

    // 刻度盘（50 格，每 5 格主刻度）
    val maxDialSpeed = max(60f, state.maxSpeedScale.kmh.toFloat())
    val ticks = 50
    val speedFrac = (state.speedKmh.toFloat() / maxDialSpeed).coerceIn(0f, 1f)

    for (i in 0..ticks) {
        val frac = i.toFloat() / ticks.toFloat()
        val angleRad = (startDeg + sweepDeg * frac) * PI / 180.0
        val isMajor = i % 5 == 0
        val innerR = radius - if (isMajor) 24f else 15f
        val outerR = radius - 6f
        val cosA = cos(angleRad).toFloat()
        val sinA = sin(angleRad).toFloat()
        val lit = frac <= speedFrac
        val inRedZone = frac >= 0.80f
        s.strokePaint.color = when {
            lit -> if (inRedZone) FighterHUDTheme.HUD_CRIMSON else FighterHUDTheme.argb(0x38BDF8)
            inRedZone -> FighterHUDTheme.argb(0x7F1D1D, 0.65f)
            else -> FighterHUDTheme.argb(0x334155, 0.8f)
        }
        s.strokePaint.strokeWidth = if (isMajor) 2.8f else 1.4f
        canvas.drawLine(cx + cosA * innerR, cy + sinA * innerR, cx + cosA * outerR, cy + sinA * outerR, s.strokePaint)
    }

    // 进度电光弧
    if (speedFrac > 0.005f) {
        val arcR = radius - 30f
        s.ovalF.set(cx - arcR, cy - arcR, cx + arcR, cy + arcR)
        val arcColor = if (state.isRedline) FighterHUDTheme.HUD_CRIMSON else FighterHUDTheme.argb(0x38BDF8)
        s.strokePaint.clearShadowLayer()
        s.strokePaint.strokeCap = Paint.Cap.ROUND
        s.strokePaint.color = FighterHUDTheme.withAlpha(arcColor, 0.25f)
        s.strokePaint.strokeWidth = 10f
        canvas.drawArc(s.ovalF, startDeg, sweepDeg * speedFrac, false, s.strokePaint)
        s.strokePaint.color = arcColor
        s.strokePaint.strokeWidth = 5.5f
        canvas.drawArc(s.ovalF, startDeg, sweepDeg * speedFrac, false, s.strokePaint)
    }

    // 激光指针尖端
    val needleRad = (startDeg + sweepDeg * speedFrac) * PI / 180.0
    val cosN = cos(needleRad).toFloat()
    val sinN = sin(needleRad).toFloat()
    s.strokePaint.clearShadowLayer()
    s.strokePaint.strokeCap = Paint.Cap.ROUND
    s.strokePaint.color = FighterHUDTheme.argb(0x38BDF8, 0.30f)
    s.strokePaint.strokeWidth = 7.0f
    canvas.drawLine(cx + cosN * (radius - 52f), cy + sinN * (radius - 52f), cx + cosN * (radius - 10f), cy + sinN * (radius - 10f), s.strokePaint)
    s.strokePaint.color = if (state.isRedline) FighterHUDTheme.HUD_CRIMSON else FighterHUDTheme.HUD_WHITE
    s.strokePaint.strokeWidth = 3.2f
    canvas.drawLine(cx + cosN * (radius - 52f), cy + sinN * (radius - 52f), cx + cosN * (radius - 10f), cy + sinN * (radius - 10f), s.strokePaint)

    // 中央巨幅车速
    drawText("APEX DIAL", cx, cy - 84f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 12f, FighterHUDTheme.argb(0x94A3B8), FighterHUDRenderer.TextAlignment.CENTER, canvas)
    drawText(max(0, state.speedKmh.safeRoundToInt()).toString(), cx, cy - 62f, FighterHUDTheme.FontStyle.HEAVY_ITALIC_DISPLAY, 112f, if (state.isRedline) FighterHUDTheme.HUD_CRIMSON else FighterHUDTheme.HUD_WHITE, FighterHUDRenderer.TextAlignment.CENTER, canvas)
    drawText("KM/H", cx, cy + 58f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 15f, FighterHUDTheme.argb(0x38BDF8), FighterHUDRenderer.TextAlignment.CENTER, canvas)

    // 底部功率弧读数
    val powerText = state.powerWatts?.let { "$it W" } ?: "-- W"
    drawText(powerText, cx, cy + 94f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 22f, if ((state.powerWatts ?: 0) < -20) FighterHUDTheme.HUD_EMERALD else FighterHUDTheme.HUD_SOFT_WHITE, FighterHUDRenderer.TextAlignment.CENTER, canvas)

    drawExtendedFooterStrip(state, FighterHUDTheme.argb(0x38BDF8), canvas)
}

// MARK: - 2. 运动霓虹 (CYBER SPORT)

internal fun FighterHUDRenderer.drawCyberSportTheme(state: HUDRenderState, canvas: Canvas) {
    val s = scratch
    if (state.safeAreaMode == HUDSafeAreaMode.PHONE_STANDALONE) {
        drawRightStandaloneBMSPod(state, canvas)
    }

    val neonCyan = FighterHUDTheme.argb(0x00F5FF)
    val neonPink = FighterHUDTheme.argb(0xFF2E93)

    // 底部透视赛博地平线网格
    canvas.save()
    canvas.clipRect(0f, 318f, FighterHUDTheme.BASE_WIDTH, 480f)
    s.strokePaint.shader = null
    s.strokePaint.clearShadowLayer()
    s.strokePaint.pathEffect = null
    s.strokePaint.color = FighterHUDTheme.argb(0xFF2E93, 0.22f)
    s.strokePaint.strokeWidth = 1.0f
    for (row in 0 until 6) {
        val y = 324f + (row * row) * 4.5f
        canvas.drawLine(0f, y, FighterHUDTheme.BASE_WIDTH, y, s.strokePaint)
    }
    for (col in -6..6) {
        val topX = 424f + col * 38f
        val botX = 424f + col * 110f
        canvas.drawLine(topX, 320f, botX, 480f, s.strokePaint)
    }
    canvas.restore()

    // 顶部霓虹倾斜功率条（24 格）
    val barCount = 24
    val powerFrac = (abs(state.powerWatts ?: 0).toFloat() / max(1000f, state.maxPowerWatts.toFloat())).coerceIn(0f, 1f)
    val litCount = (powerFrac * barCount).safeRoundToInt()
    val startX = 238f
    val barW = 11f
    val gap = 4.5f
    s.fillPaint.shader = null
    s.fillPaint.clearShadowLayer()
    for (i in 0 until barCount) {
        val x = startX + i * (barW + gap)
        val h = 14f + i * 0.7f
        val y = 88f - h
        s.path.reset()
        s.path.moveTo(x + 4f, y)
        s.path.lineTo(x + barW + 4f, y)
        s.path.lineTo(x + barW, y + h)
        s.path.lineTo(x, y + h)
        s.path.close()
        val lit = i < litCount
        s.fillPaint.color = if (lit) (if (i >= 18) neonPink else neonCyan) else FighterHUDTheme.argb(0x1E293B, 0.85f)
        canvas.drawPath(s.path, s.fillPaint)
    }

    // 中央霓虹双影速度
    val speedStr = max(0, state.speedKmh.safeRoundToInt()).toString()
    drawText(speedStr, 428f, 120f, FighterHUDTheme.FontStyle.HEAVY_ITALIC_DISPLAY, 138f, FighterHUDTheme.argb(0xFF2E93, 0.45f), FighterHUDRenderer.TextAlignment.CENTER, canvas)
    drawText(
        text = speedStr,
        x = 424f,
        y = 116f,
        style = FighterHUDTheme.FontStyle.HEAVY_ITALIC_DISPLAY,
        size = 138f,
        color = FighterHUDTheme.HUD_WHITE,
        alignment = FighterHUDRenderer.TextAlignment.CENTER,
        canvas = canvas,
        shadowRadius = 18f,
        shadowColor = if (state.isRedline) neonPink else neonCyan
    )

    drawText("KM/H  ·  CYBER SPORT", 424f, 266f, FighterHUDTheme.FontStyle.BOLD_ITALIC_UI, 15f, neonCyan, FighterHUDRenderer.TextAlignment.CENTER, canvas)

    val accelColor = if (state.longitudinalG < -0.05) neonPink else neonCyan
    val pLabel = state.powerWatts?.let { "${it}W" } ?: "--W"
    drawText(String.format(Locale.US, "G %.2f  |  %s", state.longitudinalG, pLabel), 424f, 296f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 18f, accelColor, FighterHUDRenderer.TextAlignment.CENTER, canvas)

    drawExtendedFooterStrip(state, neonPink, canvas)
}

// MARK: - 3. 超维引擎 (HYPERDRIVE)

internal fun FighterHUDRenderer.drawHyperdriveTheme(state: HUDRenderState, canvas: Canvas) {
    val s = scratch
    if (state.safeAreaMode == HUDSafeAreaMode.PHONE_STANDALONE) {
        drawRightStandaloneBMSPod(state, canvas)
    }

    val cx = 424f
    val cy = 226f
    val violet = FighterHUDTheme.argb(0xA855F7)
    val cyan = FighterHUDTheme.argb(0x38BDF8)
    val speedNorm = (state.speedKmh.toFloat() / 90f).coerceIn(0.08f, 1.0f)

    // 超空间星轨射线
    s.strokePaint.shader = null
    s.strokePaint.clearShadowLayer()
    s.strokePaint.pathEffect = null
    s.strokePaint.strokeCap = Paint.Cap.BUTT
    val rayCount = 28
    for (i in 0 until rayCount) {
        val angle = i * (2.0 * PI / rayCount) + state.animationTime * 0.15
        val innerR = 118f + ((i * 19) % 40).toFloat()
        val length = (36f + ((i * 13) % 55).toFloat()) * speedNorm
        val cosA = cos(angle).toFloat()
        val sinA = sin(angle).toFloat()
        s.strokePaint.color = if (i % 2 == 0) FighterHUDTheme.argb(0xA855F7, 0.35f) else FighterHUDTheme.argb(0x38BDF8, 0.30f)
        s.strokePaint.strokeWidth = if (i % 3 == 0) 2.0f else 1.1f
        canvas.drawLine(cx + cosA * innerR, cy + sinA * innerR, cx + cosA * (innerR + length), cy + sinA * (innerR + length), s.strokePaint)
    }

    // 六边形反应堆核心外框
    val hexR = 126f
    s.path.reset()
    for (i in 0 until 6) {
        val a = i * (PI / 3.0) - PI / 6.0
        val px = cx + cos(a).toFloat() * hexR
        val py = cy + sin(a).toFloat() * hexR
        if (i == 0) s.path.moveTo(px, py) else s.path.lineTo(px, py)
    }
    s.path.close()
    s.strokePaint.clearShadowLayer()
    s.strokePaint.color = FighterHUDTheme.argb(0xA855F7, 0.22f)
    s.strokePaint.strokeWidth = 6.5f
    canvas.drawPath(s.path, s.strokePaint)
    s.strokePaint.color = FighterHUDTheme.argb(0xA855F7, 0.72f)
    s.strokePaint.strokeWidth = 2.4f
    canvas.drawPath(s.path, s.strokePaint)

    // 双对称等离子能量弧（左侧 clockwise:false -> 正扫角，右侧 clockwise:true -> 负扫角）
    val powerFrac = (abs(state.powerWatts ?: 0).toFloat() / max(1000f, state.maxPowerWatts.toFloat())).coerceIn(0.02f, 1.0f)
    val arcR = 148f
    val arcSpanDeg = 100.8f * powerFrac // 0.56 * 180
    s.ovalF.set(cx - arcR, cy - arcR, cx + arcR, cy + arcR)
    s.strokePaint.strokeWidth = 6f
    s.strokePaint.strokeCap = Paint.Cap.ROUND

    s.strokePaint.color = cyan
    canvas.drawArc(s.ovalF, 129.6f, arcSpanDeg, false, s.strokePaint)

    s.strokePaint.color = violet
    canvas.drawArc(s.ovalF, 50.4f, -arcSpanDeg, false, s.strokePaint)
    s.strokePaint.clearShadowLayer()

    drawText("HYPERDRIVE", cx, cy - 76f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 12f, violet, FighterHUDRenderer.TextAlignment.CENTER, canvas)
    drawText(max(0, state.speedKmh.safeRoundToInt()).toString(), cx, cy - 54f, FighterHUDTheme.FontStyle.HEAVY_ITALIC_DISPLAY, 108f, if (state.isRedline) FighterHUDTheme.HUD_CRIMSON else FighterHUDTheme.HUD_WHITE, FighterHUDRenderer.TextAlignment.CENTER, canvas)
    drawText("KM/H", cx, cy + 62f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 14f, cyan, FighterHUDRenderer.TextAlignment.CENTER, canvas)

    drawExtendedFooterStrip(state, violet, canvas)
}

// MARK: - 4. 月球 (MOON)

internal fun FighterHUDRenderer.drawMoonTheme(state: HUDRenderState, canvas: Canvas) {
    val s = scratch
    if (state.safeAreaMode == HUDSafeAreaMode.PHONE_STANDALONE) {
        drawRightStandaloneBMSPod(state, canvas)
    }

    val cx = 424f
    val cy = 222f
    val moonR = 128f
    val silver = FighterHUDTheme.argb(0xE2E8F0)

    // 月晕柔光
    val haloOuter = moonR + 48f
    val h0 = FighterHUDTheme.argb(0xCBD5E1, 0.20f)
    val h1 = FighterHUDTheme.argb(0x000000, 0f)
    s.fillPaint.clearShadowLayer()
    s.fillPaint.shader = RadialGradient(
        cx, cy, haloOuter,
        intArrayOf(h0, h0, h1),
        floatArrayOf(0f, (moonR * 0.6f) / haloOuter, 1f),
        Shader.TileMode.CLAMP
    )
    canvas.drawCircle(cx, cy, haloOuter, s.fillPaint)
    s.fillPaint.shader = null

    // 月球表面暗调球体与环形山纹理
    s.fillPaint.color = FighterHUDTheme.argb(0x111827, 0.92f)
    canvas.drawCircle(cx, cy, moonR, s.fillPaint)
    s.strokePaint.shader = null
    s.strokePaint.clearShadowLayer()
    s.strokePaint.pathEffect = null
    s.strokePaint.color = FighterHUDTheme.argb(0xE2E8F0, 0.45f)
    s.strokePaint.strokeWidth = 1.6f
    canvas.drawCircle(cx, cy, moonR, s.strokePaint)

    // 低调环形山暗斑
    s.fillPaint.color = FighterHUDTheme.argb(0x1E293B, 0.55f)
    canvas.drawCircle(cx - 56f, cy - 42f, 22f, s.fillPaint)
    canvas.drawCircle(cx + 48f, cy - 50f, 16f, s.fillPaint)
    canvas.drawCircle(cx - 64f, cy + 34f, 18f, s.fillPaint)
    canvas.drawCircle(cx + 58f, cy + 40f, 26f, s.fillPaint)
    canvas.drawCircle(cx + 12f, cy - 74f, 12f, s.fillPaint)

    // 绕月速度轨道弧
    val speedFrac = (state.speedKmh.toFloat() / max(60f, state.maxSpeedScale.kmh.toFloat())).coerceIn(0.01f, 1.0f)
    val orbitR = moonR + 18f
    s.strokePaint.color = FighterHUDTheme.argb(0x334155, 0.55f)
    s.strokePaint.strokeWidth = 2.0f
    canvas.drawCircle(cx, cy, orbitR, s.strokePaint)

    val startDeg = -90f
    val sweepDeg = 360f * speedFrac
    s.ovalF.set(cx - orbitR, cy - orbitR, cx + orbitR, cy + orbitR)
    s.strokePaint.color = silver
    s.strokePaint.strokeWidth = 4.0f
    s.strokePaint.strokeCap = Paint.Cap.ROUND
    canvas.drawArc(s.ovalF, startDeg, sweepDeg, false, s.strokePaint)

    // 轨道卫星亮点
    val endRad = (startDeg + sweepDeg) * PI / 180.0
    val satX = cx + cos(endRad).toFloat() * orbitR
    val satY = cy + sin(endRad).toFloat() * orbitR
    s.fillPaint.clearShadowLayer()
    s.fillPaint.color = FighterHUDTheme.withAlpha(silver, 0.30f)
    canvas.drawCircle(satX, satY, 7.5f, s.fillPaint)
    s.fillPaint.color = FighterHUDTheme.HUD_WHITE
    canvas.drawCircle(satX, satY, 4.5f, s.fillPaint)

    drawText("LUNAR", cx, cy - 72f, FighterHUDTheme.FontStyle.MEDIUM_UI, 12f, FighterHUDTheme.argb(0x94A3B8), FighterHUDRenderer.TextAlignment.CENTER, canvas)
    drawText(max(0, state.speedKmh.safeRoundToInt()).toString(), cx, cy - 52f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 102f, FighterHUDTheme.HUD_WHITE, FighterHUDRenderer.TextAlignment.CENTER, canvas)
    drawText("KM/H", cx, cy + 56f, FighterHUDTheme.FontStyle.MEDIUM_UI, 13f, silver, FighterHUDRenderer.TextAlignment.CENTER, canvas)

    drawExtendedFooterStrip(state, silver, canvas)
}

// MARK: - 5. 光点 (LIGHT DOTS)

internal fun FighterHUDRenderer.drawLightDotsTheme(state: HUDRenderState, canvas: Canvas) {
    val s = scratch
    if (state.safeAreaMode == HUDSafeAreaMode.PHONE_STANDALONE) {
        drawRightStandaloneBMSPod(state, canvas)
    }

    val dotAmber = FighterHUDTheme.argb(0xFBBF24)
    val dotEmerald = FighterHUDTheme.argb(0x34D399)
    val dotOff = FighterHUDTheme.argb(0x1E293B, 0.75f)

    // 顶部点阵能量矩阵（30 列 × 4 行）
    val cols = 30
    val rows = 4
    val speedFrac = (state.speedKmh.toFloat() / max(60f, state.maxSpeedScale.kmh.toFloat())).coerceIn(0f, 1f)
    val litCols = (speedFrac * cols).safeRoundToInt()
    val matrixX = 238f
    val matrixY = 62f
    val spacing = 12.2f

    s.fillPaint.shader = null
    s.fillPaint.clearShadowLayer()
    for (c in 0 until cols) {
        val isLit = c < litCols
        s.fillPaint.color = when {
            !isLit -> dotOff
            c >= 24 -> FighterHUDTheme.HUD_CRIMSON
            c >= 16 -> dotAmber
            else -> dotEmerald
        }
        val cx = matrixX + c * spacing
        for (r in 0 until rows) {
            val cy = matrixY + r * 10f
            canvas.drawCircle(cx, cy, 3.2f, s.fillPaint)
        }
    }

    // 中央点阵感速度大字
    drawText(max(0, state.speedKmh.safeRoundToInt()).toString(), 424f, 122f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 136f, if (state.isRedline) FighterHUDTheme.HUD_CRIMSON else dotAmber, FighterHUDRenderer.TextAlignment.CENTER, canvas)
    drawText("KM/H  ·  LIGHT DOTS", 424f, 268f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 14f, dotEmerald, FighterHUDRenderer.TextAlignment.CENTER, canvas)

    // 底部点阵功率均衡器（20 列）
    val powerFrac = (abs(state.powerWatts ?: 0).toFloat() / max(1000f, state.maxPowerWatts.toFloat())).coerceIn(0f, 1f)
    val pLit = (powerFrac * 20f).safeRoundToInt()
    val eqX = 264f
    val eqY = 310f
    for (i in 0 until 20) {
        s.fillPaint.color = if (i < pLit) (if (i >= 15) FighterHUDTheme.HUD_CRIMSON else dotAmber) else dotOff
        val left = eqX + i * 16f
        canvas.drawOval(left, eqY, left + 9f, eqY + 9f, s.fillPaint)
    }

    drawExtendedFooterStrip(state, dotAmber, canvas)
}

// MARK: - 6. 掌上街机 (POCKET ARCADE)

internal fun FighterHUDRenderer.drawPocketArcadeTheme(state: HUDRenderState, canvas: Canvas) {
    val s = scratch
    if (state.safeAreaMode == HUDSafeAreaMode.PHONE_STANDALONE) {
        drawRightStandaloneBMSPod(state, canvas)
    }

    val gbGreen = FighterHUDTheme.argb(0x4ADE80)
    val gbDark = FighterHUDTheme.argb(0x0B2418)
    val accentPink = FighterHUDTheme.argb(0xF43F5E)

    // 掌机屏幕内框（位于安全区中央）
    val scLeft = 238f
    val scTop = 66f
    val scRight = 610f
    val scBottom = 340f
    val scMidX = 424f
    s.rectF.set(scLeft, scTop, scRight, scBottom)
    s.fillPaint.shader = null
    s.fillPaint.clearShadowLayer()
    s.fillPaint.color = gbDark
    canvas.drawRoundRect(s.rectF, 16f, 16f, s.fillPaint)
    s.strokePaint.shader = null
    s.strokePaint.clearShadowLayer()
    s.strokePaint.pathEffect = null
    s.strokePaint.color = gbGreen
    s.strokePaint.strokeWidth = 3.0f
    canvas.drawRoundRect(s.rectF, 16f, 16f, s.strokePaint)

    // 掌机顶条
    drawText("POCKET-HUD  LV.${max(1, (state.speedKmh / 10.0).toInt())}", scLeft + 16f, scTop + 12f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 12f, gbGreen, FighterHUDRenderer.TextAlignment.LEFT, canvas)
    val socStr = state.socPercent?.let { "BAT $it%" } ?: "BAT --"
    drawText(socStr, scRight - 16f, scTop + 12f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 12f, gbGreen, FighterHUDRenderer.TextAlignment.RIGHT, canvas)

    // 复古像素风格速度
    drawText(max(0, state.speedKmh.safeRoundToInt()).toString(), scMidX, scTop + 42f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 124f, gbGreen, FighterHUDRenderer.TextAlignment.CENTER, canvas)
    drawText("KM/H", scMidX, scTop + 178f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 15f, FighterHUDTheme.argb(0x86EFAC), FighterHUDRenderer.TextAlignment.CENTER, canvas)

    // 掌机底部 HP/PWR 格条
    val segs = 14
    val powerFrac = (abs(state.powerWatts ?: 0).toFloat() / max(1000f, state.maxPowerWatts.toFloat())).coerceIn(0f, 1f)
    val lit = (powerFrac * segs).safeRoundToInt()
    drawText("PWR", scLeft + 18f, scBottom - 40f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 13f, gbGreen, FighterHUDRenderer.TextAlignment.LEFT, canvas)
    for (i in 0 until segs) {
        val bx = scLeft + 64f + i * 20f
        s.fillPaint.color = if (i < lit) (if (i >= 11) accentPink else gbGreen) else FighterHUDTheme.argb(0x14532D)
        canvas.drawRect(bx, scBottom - 38f, bx + 14f, scBottom - 22f, s.fillPaint)
    }

    // 右下 A/B 按键装饰（严格在九号右上禁区 y >= 280 以下）
    s.fillPaint.color = accentPink
    canvas.drawOval(690f, 318f, 724f, 352f, s.fillPaint)
    canvas.drawOval(744f, 292f, 778f, 326f, s.fillPaint)
    drawText("B", 707f, 325f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 16f, FighterHUDTheme.HUD_WHITE, FighterHUDRenderer.TextAlignment.CENTER, canvas)
    drawText("A", 761f, 299f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 16f, FighterHUDTheme.HUD_WHITE, FighterHUDRenderer.TextAlignment.CENTER, canvas)

    drawExtendedFooterStrip(state, gbGreen, canvas)
}

// MARK: - 7. 投币乐园 (COIN-OP)

internal fun FighterHUDRenderer.drawCoinOpTheme(state: HUDRenderState, canvas: Canvas) {
    val s = scratch
    if (state.safeAreaMode == HUDSafeAreaMode.PHONE_STANDALONE) {
        drawRightStandaloneBMSPod(state, canvas)
    }

    val gold = FighterHUDTheme.argb(0xFACC15)
    val arcadeRed = FighterHUDTheme.argb(0xFF3366)
    val arcadeBlue = FighterHUDTheme.argb(0x38BDF8)

    // 街机顶灯招牌
    s.rectF.set(244f, 54f, 604f, 86f)
    s.fillPaint.shader = null
    s.fillPaint.clearShadowLayer()
    s.fillPaint.color = FighterHUDTheme.argb(0x1E1B4B, 0.9f)
    canvas.drawRoundRect(s.rectF, 8f, 8f, s.fillPaint)
    s.strokePaint.shader = null
    s.strokePaint.clearShadowLayer()
    s.strokePaint.pathEffect = null
    s.strokePaint.color = gold
    s.strokePaint.strokeWidth = 2.0f
    canvas.drawRoundRect(s.rectF, 8f, 8f, s.strokePaint)
    drawText(String.format(Locale.US, "HI-SCORE %.0f KM/H   ·   1P", state.maxSpeedKmh), 424f, 61f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 14f, gold, FighterHUDRenderer.TextAlignment.CENTER, canvas)

    // 街机彩虹段速条（18 格）
    val rainbowHex = intArrayOf(
        0x22C55E, 0x22C55E, 0x22C55E, 0x22C55E,
        0x38BDF8, 0x38BDF8, 0x38BDF8, 0x38BDF8,
        0xFACC15, 0xFACC15, 0xFACC15, 0xFACC15,
        0xFB923C, 0xFB923C, 0xFB923C,
        0xFF3366, 0xFF3366, 0xFF3366
    )
    val speedFrac = (state.speedKmh.toFloat() / max(60f, state.maxSpeedScale.kmh.toFloat())).coerceIn(0f, 1f)
    val lit = (speedFrac * rainbowHex.size).safeRoundToInt()
    for (i in rainbowHex.indices) {
        val bx = 244f + i * 20.2f
        s.fillPaint.color = if (i < lit) FighterHUDTheme.argb(rainbowHex[i]) else FighterHUDTheme.argb(0x1E293B)
        canvas.drawRect(bx, 100f, bx + 15f, 118f, s.fillPaint)
    }

    // 中心大字速度（锐利 4×4 街机红硬投影）
    drawText(
        text = max(0, state.speedKmh.safeRoundToInt()).toString(),
        x = 424f,
        y = 132f,
        style = FighterHUDTheme.FontStyle.HEAVY_ITALIC_DISPLAY,
        size = 134f,
        color = gold,
        alignment = FighterHUDRenderer.TextAlignment.CENTER,
        canvas = canvas,
        shadowRadius = 0f,
        shadowColor = arcadeRed,
        shadowDx = 4f,
        shadowDy = 4f
    )

    drawText("KM/H  ·  COIN-OP TURBO", 424f, 278f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 15f, arcadeBlue, FighterHUDRenderer.TextAlignment.CENTER, canvas)

    drawExtendedFooterStrip(state, gold, canvas)
}

// MARK: - 8. 风线 (WINDLINE)

internal fun FighterHUDRenderer.drawWindlineTheme(state: HUDRenderState, canvas: Canvas) {
    val s = scratch
    if (state.safeAreaMode == HUDSafeAreaMode.PHONE_STANDALONE) {
        drawRightStandaloneBMSPod(state, canvas)
    }

    val teal = FighterHUDTheme.argb(0x2DD4BF)
    val ice = FighterHUDTheme.argb(0xE0F2FE)
    val speedFactor = (state.speedKmh.toFloat() / 80f).coerceIn(0.15f, 1.0f)

    // 空气动力学流线（7 条三次贝塞尔流线）
    s.strokePaint.shader = null
    s.strokePaint.clearShadowLayer()
    s.strokePaint.pathEffect = null
    s.strokePaint.strokeCap = Paint.Cap.BUTT
    for (i in 0 until 7) {
        val offset = (i - 3) * 26f
        val baseY = 224f + offset
        val deflect = (if (offset >= 0f) 1f else -1f) * (28f + abs(offset) * 0.35f) * speedFactor
        val phase = sin(state.animationTime * (2.5 + i * 0.3)).toFloat() * 6f
        s.path.reset()
        s.path.moveTo(20f, baseY)
        s.path.cubicTo(190f, baseY, 290f, baseY + deflect, 424f, baseY + deflect + phase)
        s.path.cubicTo(560f, baseY + deflect, 680f, baseY, 828f, baseY)
        s.strokePaint.color = FighterHUDTheme.argb(0x2DD4BF, if (i == 3) 0.48f else 0.22f)
        s.strokePaint.strokeWidth = if (i == 3) 2.4f else 1.3f
        canvas.drawPath(s.path, s.strokePaint)
    }

    drawText("WINDLINE AERO", 424f, 92f, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 12f, teal, FighterHUDRenderer.TextAlignment.CENTER, canvas)
    drawText(max(0, state.speedKmh.safeRoundToInt()).toString(), 424f, 124f, FighterHUDTheme.FontStyle.HEAVY_ITALIC_DISPLAY, 132f, if (state.isRedline) FighterHUDTheme.HUD_CRIMSON else ice, FighterHUDRenderer.TextAlignment.CENTER, canvas)
    drawText("KM/H", 424f, 266f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 15f, teal, FighterHUDRenderer.TextAlignment.CENTER, canvas)

    // 水平极简功率风刃条
    val barW = 340f
    val barLeft = 424f - barW * 0.5f
    s.fillPaint.shader = null
    s.fillPaint.clearShadowLayer()
    s.fillPaint.color = FighterHUDTheme.argb(0x1E293B)
    canvas.drawRect(barLeft, 304f, barLeft + barW, 310f, s.fillPaint)
    val pFrac = (abs(state.powerWatts ?: 0).toFloat() / max(1000f, state.maxPowerWatts.toFloat())).coerceIn(0f, 1f)
    s.fillPaint.color = if ((state.powerWatts ?: 0) < -20) FighterHUDTheme.HUD_EMERALD else teal
    canvas.drawRect(barLeft, 304f, barLeft + barW * pFrac, 310f, s.fillPaint)

    drawExtendedFooterStrip(state, teal, canvas)
}

// MARK: - 9. 轨道哨站 (ORBITAL POST)

internal fun FighterHUDRenderer.drawOrbitalPostTheme(state: HUDRenderState, canvas: Canvas) {
    val s = scratch
    if (state.safeAreaMode == HUDSafeAreaMode.PHONE_STANDALONE) {
        drawRightStandaloneBMSPod(state, canvas)
    }

    val cx = 424f
    val cy = 222f
    val amber = FighterHUDTheme.argb(0xFB923C)
    val iceBlue = FighterHUDTheme.argb(0x7DD3FC)

    // 轨道准星同心虚线环
    s.strokePaint.shader = null
    s.strokePaint.clearShadowLayer()
    s.strokePaint.strokeCap = Paint.Cap.BUTT
    s.strokePaint.color = FighterHUDTheme.argb(0x7DD3FC, 0.30f)
    s.strokePaint.strokeWidth = 1.4f
    val phase = (state.animationTime * 8.0).toFloat()

    s.strokePaint.pathEffect = DashPathEffect(floatArrayOf(8f, 6f), phase)
    canvas.drawCircle(cx, cy, 154f, s.strokePaint)

    s.strokePaint.pathEffect = DashPathEffect(floatArrayOf(3f, 5f), phase)
    canvas.drawCircle(cx, cy, 126f, s.strokePaint)

    s.strokePaint.pathEffect = null

    // 十字标尺短线
    s.strokePaint.color = FighterHUDTheme.argb(0xFB923C, 0.65f)
    s.strokePaint.strokeWidth = 1.8f
    val angles = doubleArrayOf(0.0, PI / 2.0, PI, 3.0 * PI / 2.0)
    for (angle in angles) {
        val cosA = cos(angle).toFloat()
        val sinA = sin(angle).toFloat()
        canvas.drawLine(cx + cosA * 132f, cy + sinA * 132f, cx + cosA * 164f, cy + sinA * 164f, s.strokePaint)
    }

    // 航向方位角标
    drawText("HDG ${state.compassCardinal} ${normalizedHeadingInt(state.headingDegrees)}°", cx, 54f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 12f, iceBlue, FighterHUDRenderer.TextAlignment.CENTER, canvas)

    drawText("ORBITAL POST", cx, cy - 76f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 11.5f, amber, FighterHUDRenderer.TextAlignment.CENTER, canvas)
    drawText(max(0, state.speedKmh.safeRoundToInt()).toString(), cx, cy - 54f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 108f, FighterHUDTheme.HUD_WHITE, FighterHUDRenderer.TextAlignment.CENTER, canvas)
    drawText("KM/H", cx, cy + 60f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 14f, iceBlue, FighterHUDRenderer.TextAlignment.CENTER, canvas)

    drawExtendedFooterStrip(state, amber, canvas)
}

// MARK: - Shared Extended Footer Strip (All 9 Themes, 100% Safe-Area Compliant)

private fun FighterHUDRenderer.drawExtendedFooterStrip(state: HUDRenderState, accent: Int, canvas: Canvas) {
    val s = scratch
    val yBase = 394f
    s.fillPaint.shader = null
    s.fillPaint.clearShadowLayer()
    s.fillPaint.color = FighterHUDTheme.argb(0xFFFFFF, 0.08f)
    canvas.drawRect(24f, yBase - 8f, 824f, yBase - 7f, s.fillPaint)

    val isRegen = (state.powerWatts ?: 0) < -20
    val powerStr = state.powerWatts?.let { "${it}W" } ?: "--W"
    val socStr = state.socPercent?.let { "$it%" } ?: "--%"
    val voltStr = state.voltageVolts?.let { String.format(Locale.US, "%.1fV", it) } ?: "--V"
    val tripStr = String.format(Locale.US, "%.1f km", state.tripDistanceKm)
    val maxStr = String.format(Locale.US, "%.0f km/h", state.maxSpeedKmh)
    val timeStr = formatTime(state.timestampMillis)

    val labels = arrayOf(if (isRegen) "动能回收" else "实时功率", "电池电量", "本次里程", "极速记录", "当前时间")
    val values = arrayOf(powerStr, "$socStr · $voltStr", tripStr, maxStr, timeStr)
    val xs = floatArrayOf(92f, 256f, 424f, 592f, 756f)

    for (i in labels.indices) {
        val labelColor = if (i == 0 && isRegen) FighterHUDTheme.HUD_EMERALD else FighterHUDTheme.HUD_LABEL_GRAY
        val valueColor = if (i == 0) (if (isRegen) FighterHUDTheme.HUD_EMERALD else accent) else FighterHUDTheme.HUD_WHITE
        drawText(labels[i], xs[i], yBase + 2f, FighterHUDTheme.FontStyle.MEDIUM_UI, 11f, labelColor, FighterHUDRenderer.TextAlignment.CENTER, canvas)
        drawText(values[i], xs[i], yBase + 20f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 18f, valueColor, FighterHUDRenderer.TextAlignment.CENTER, canvas)
    }
}
