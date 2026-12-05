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
import kotlin.math.PI
import kotlin.math.ceil
import kotlin.math.cos
import kotlin.math.exp
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sin

/**
 * 7 套进阶性能/科幻/复古主题（与 iOS `NinebotDashExtendedThemes.swift` 1:1 像素级对齐）：
 * 9.  `WARP_TUNNEL`（曲速穿梭）
 * 10. `BLADE_SPORT`（锋线竞速）
 * 11. `APEX_DIAL`（钛曜巨盘）
 * 12. `CYBER_SPORT`（运动霓虹）
 * 13. `HYPERDRIVE`（超维引擎）
 * 14. `INTERSTELLAR_WARP`（星际光速）
 * 15. `CLASSIC_TWIN_DIAL`（复古双盘）
 */

private fun warpHeatColor(t: Float, alpha: Float = 1f): Int {
    val x = t.coerceIn(0f, 1f)
    return when {
        x < 0.48f -> FighterHUDTheme.lerpColor(0.0f, 0.92f, 1.0f, 0.13f, 0.53f, 1.0f, x / 0.48f, alpha)
        x < 0.74f -> FighterHUDTheme.lerpColor(0.13f, 0.53f, 1.0f, 0.54f, 0.32f, 1.0f, (x - 0.48f) / 0.26f, alpha)
        x < 0.89f -> FighterHUDTheme.lerpColor(0.54f, 0.32f, 1.0f, 1.0f, 0.17f, 0.38f, (x - 0.74f) / 0.15f, alpha)
        else -> FighterHUDTheme.lerpColor(1.0f, 0.17f, 0.38f, 1.0f, 0.76f, 0.29f, (x - 0.89f) / 0.11f * 0.55f, alpha)
    }
}

private fun warpHashUnit(idx: Int, salt: Int): Float {
    var n = (idx.toLong() * 374761393L + salt.toLong() * 668265263L)
    n = (n xor (n ushr 13)) * 1274126177L
    n = n xor (n ushr 16)
    return (n and 0xFFFFL).toFloat() / 65535f
}

internal fun FighterHUDRenderer.drawWarpTunnelTheme(state: HUDRenderState, canvas: Canvas) {
    val s = scratch
    val palette = FighterHUDTheme.palette(state)
    val isLight = !palette.isDark
    val stage = HUDResponsiveStage.resolve(state)
    val heroX = stage.heroCenterX
    val coreY = 178f
    val speedFrac = (state.speedKmh.finiteOr(0.0) / state.maxSpeedScale.kmh.toDouble()).toFloat().coerceIn(0f, 1f)
    val pInfo = formattedPowerReadout(state)
    val outFrac = if (pInfo.isRegen) 0f else pInfo.fraction
    val regFrac = if (pInfo.isRegen) pInfo.fraction else 0f
    val outScale = effectiveOutputScaleWatts(state)
    val regScale = effectiveRegenScaleWatts(state)
    val peakFrac = (max(0.0, state.peakPowerWatts.toDouble()) / outScale).toFloat().coerceIn(0f, 1f)

    val surge = (speedFrac * 0.72f + outFrac * 0.42f - regFrac * 0.22f).coerceIn(0f, 1f)
    val redHeat = max(max(0f, (speedFrac - 0.76f) / 0.24f), max(0f, (outFrac - 0.72f) / 0.28f))
    val anim = state.animationTime.finiteOr(0.0)
    val rate = 0.28 + speedFrac * 1.85 + outFrac * 0.85
    val warpPhase = (((anim * rate) % 1.0) + 1.0).toFloat() % 1f
    val starPhase = (((anim * rate * 1.55 + 0.27) % 1.0) + 1.0).toFloat() % 1f
    val railPulse = (((anim * rate * 1.30 + 0.51) % 1.0) + 1.0).toFloat() % 1f

    val accent = when {
        pInfo.isRegen -> FighterHUDTheme.argb(if (isLight) 0x059669 else 0x1AF0B0)
        isLight -> if (redHeat > 0.25f) FighterHUDTheme.argb(0xDC2626) else FighterHUDTheme.argb(0x2563EB)
        else -> warpHeatColor((surge * 0.62f + redHeat * 0.46f).coerceIn(0f, 1f))
    }
    val farAccent = when {
        pInfo.isRegen -> FighterHUDTheme.argb(0x10B981)
        redHeat > 0.15f -> FighterHUDTheme.argb(if (isLight) 0xE11D48 else 0xFF2C60)
        else -> FighterHUDTheme.argb(if (isLight) 0x7C3AED else 0x6B4EFF)
    }

    // 1. 全屏底色（深色深空 / 白色冰蓝星廊）+ 消失点径向辉光
    s.fillPaint.clearShadowLayer()
    s.fillPaint.shader = LinearGradient(
        424f, 0f, 424f, 480f,
        if (isLight) intArrayOf(FighterHUDTheme.argb(0xF2F5FA), FighterHUDTheme.argb(0xE3ECF8), FighterHUDTheme.argb(0xEDF3FA))
        else intArrayOf(FighterHUDTheme.argb(0x02050E), FighterHUDTheme.argb(0x040D1E), FighterHUDTheme.argb(0x030814)),
        floatArrayOf(0f, 0.42f, 1f),
        Shader.TileMode.CLAMP
    )
    canvas.drawRect(0f, 0f, 848f, 480f, s.fillPaint)

    val vpX = heroX
    val vpY = coreY + 6f
    val nebulaAlpha = if (isLight) min(0.28f, 0.14f + 0.10f * surge + 0.08f * redHeat) else min(0.58f, 0.24f + 0.24f * surge + 0.14f * redHeat)
    s.fillPaint.shader = RadialGradient(
        vpX, vpY, 460f,
        intArrayOf(
            FighterHUDTheme.withAlpha(accent, nebulaAlpha),
            FighterHUDTheme.withAlpha(farAccent, nebulaAlpha * 0.48f),
            FighterHUDTheme.argb(if (isLight) 0xF2F5FA else 0x020612, 0f)
        ),
        floatArrayOf(0f, 0.44f, 1f),
        Shader.TileMode.CLAMP
    )
    canvas.drawCircle(vpX, vpY, 460f, s.fillPaint)
    s.fillPaint.shader = null

    // 2. 12 条 3D 透视走廊导轨 + 底部跑道脉冲
    val baseRx = 382f
    val baseRy = 250f
    val railXs = floatArrayOf(-0.48f, 0.48f, 1f, 1f, 0.48f, -0.48f, -1f, -1f, -1f, 1f, -0.20f, 0.20f)
    val railYs = floatArrayOf(-1f, -1f, -0.44f, 0.44f, 1f, 1f, 0.44f, -0.44f, 0f, 0f, 1f, 1f)
    val farS = 0.16f; val midS = 0.56f; val nearS = 1.72f

    s.strokePaint.shader = null
    s.strokePaint.pathEffect = null
    for (idx in railXs.indices) {
        val rx = railXs[idx] * baseRx
        val ry = railYs[idx] * baseRy
        val isFloor = idx == 4 || idx == 5 || idx == 10 || idx == 11
        val baseAlpha = if (isFloor) 0.38f + 0.28f * surge else 0.24f + 0.20f * surge
        val railCol = if (isFloor) accent else farAccent

        s.strokePaint.strokeCap = Paint.Cap.BUTT
        s.strokePaint.color = FighterHUDTheme.withAlpha(railCol, baseAlpha * 0.48f)
        s.strokePaint.strokeWidth = if (isFloor) 1.8f else 1.5f
        canvas.drawLine(vpX + rx * farS, vpY + ry * farS, vpX + rx * midS, vpY + ry * midS, s.strokePaint)

        s.strokePaint.color = FighterHUDTheme.withAlpha(railCol, baseAlpha)
        s.strokePaint.strokeWidth = if (isFloor) 2.4f else 1.7f
        canvas.drawLine(vpX + rx * midS, vpY + ry * midS, vpX + rx * nearS, vpY + ry * nearS, s.strokePaint)

        if (isFloor) {
            s.strokePaint.strokeCap = Paint.Cap.ROUND
            for (pIdx in 0 until 3) {
                val pu = ((pIdx / 3f + railPulse + if (idx >= 10) 0.16f else 0f) % 1f + 1f) % 1f
                val sA = 0.17f * exp(pu * 2.15f)
                val sB = sA * (1.16f + 0.20f * surge)
                val pa = min(1f, pu / 0.18f) * min(1f, (1f - pu) / 0.15f) * (0.48f + 0.48f * surge)
                s.strokePaint.color = FighterHUDTheme.argb(if (isLight) 0x2563EB else 0xE0FCFF, pa)
                s.strokePaint.strokeWidth = 2.2f + 2.2f * pu
                canvas.drawLine(vpX + rx * sA, vpY + ry * sA, vpX + rx * sB, vpY + ry * sB, s.strokePaint)
            }
        }
    }

    // 3. 9 层指数透视切角八角星门
    s.strokePaint.strokeCap = Paint.Cap.BUTT
    val gateCount = 9
    for (g in 0 until gateCount) {
        val u = ((g.toFloat() / gateCount + warpPhase) % 1f + 1f) % 1f
        val sc = 0.14f * exp(u * 2.34f)
        val grx = baseRx * sc
        val gry = baseRy * sc
        val vis = min(1f, u / 0.20f) * min(1f, (1f - u) / 0.14f)
        if (vis > 0.01f) {
            val chX = grx * 0.48f
            val chY = gry * 0.44f
            s.path.reset()
            s.path.moveTo(vpX - chX, vpY - gry)
            s.path.lineTo(vpX + chX, vpY - gry)
            s.path.lineTo(vpX + grx, vpY - chY)
            s.path.lineTo(vpX + grx, vpY + chY)
            s.path.lineTo(vpX + chX, vpY + gry)
            s.path.lineTo(vpX - chX, vpY + gry)
            s.path.lineTo(vpX - grx, vpY + chY)
            s.path.lineTo(vpX - grx, vpY - chY)
            s.path.close()
            val ringAlpha = min(if (isLight) 0.72f else 0.95f, vis * (0.30f + 0.54f * u) * (0.76f + 0.34f * surge))
            val gateCol = if (u < 0.45f) farAccent else accent
            s.strokePaint.color = FighterHUDTheme.withAlpha(gateCol, ringAlpha)
            s.strokePaint.strokeWidth = 1.5f + 2.0f * u
            canvas.drawPath(s.path, s.strokePaint)
        }
    }

    // 4. 48 道随速拉长曲速星流光束
    s.strokePaint.strokeCap = Paint.Cap.ROUND
    for (i in 0 until 48) {
        val theta = warpHashUnit(i, 17) * (PI * 2.0)
        val laneSpeed = 0.68f + 0.64f * warpHashUnit(i, 29)
        val u = ((warpHashUnit(i, 43) + starPhase * laneSpeed) % 1f + 1f) % 1f
        val dx = cos(theta).toFloat() * 1.50f
        val dy = sin(theta).toFloat() * 0.94f
        val r0 = 38f * exp(u * 2.52f)
        val streakLen = (6f + 16f * u) + (28f + 112f * u) * surge * laneSpeed
        val starAlpha = min(if (isLight) 0.68f else 0.96f, max(0f, (u - 0.08f) / 0.22f) * min(1f, (1f - u) / 0.10f) * (0.38f + 0.58f * u) * (0.66f + 0.42f * surge))
        if (starAlpha > 0.02f) {
            val tint = when (i % 3) {
                0 -> FighterHUDTheme.argb(if (isLight) 0x1D4ED8 else 0xF4FBFF)
                1 -> accent
                else -> farAccent
            }
            s.strokePaint.color = FighterHUDTheme.withAlpha(tint, starAlpha)
            s.strokePaint.strokeWidth = 1.5f + 1.3f * u
            canvas.drawLine(vpX + dx * r0, vpY + dy * r0, vpX + dx * (r0 + streakLen), vpY + dy * (r0 + streakLen), s.strokePaint)
        }
    }

    // 5. 底部半透明渐隐幕 + 速度核心背衬
    s.fillPaint.shader = LinearGradient(
        424f, 292f, 424f, 480f,
        if (isLight) intArrayOf(FighterHUDTheme.argb(0xF2F5FA, 0f), FighterHUDTheme.argb(0xF2F5FA, 0.80f), FighterHUDTheme.argb(0xF2F5FA, 0.96f))
        else intArrayOf(FighterHUDTheme.argb(0x02050E, 0f), FighterHUDTheme.argb(0x020610, 0.74f), FighterHUDTheme.argb(0x01040C, 0.92f)),
        floatArrayOf(0f, 0.40f, 1f),
        Shader.TileMode.CLAMP
    )
    canvas.drawRect(0f, 292f, 848f, 480f, s.fillPaint)

    val coreR = if (state.shouldShowNavWindow) 114f else 124f
    val coreHex = if (isLight) 0xF8FAFC else 0x020712
    s.fillPaint.shader = RadialGradient(
        heroX, coreY, coreR,
        intArrayOf(FighterHUDTheme.argb(coreHex, 0.88f), FighterHUDTheme.argb(coreHex, 0.60f), FighterHUDTheme.argb(coreHex, 0f)),
        floatArrayOf(0f, 0.62f, 1f),
        Shader.TileMode.CLAMP
    )
    canvas.drawCircle(heroX, coreY, coreR, s.fillPaint)
    s.fillPaint.shader = null

    // 6 ~ 8. 全部 HUD 信息/控件严格裁出九号避让窗，同时保留满屏 3D 曲速背景完整连贯
    canvas.save()
    clipOutNinebotKeepouts(state, canvas)
    try {
    // 6. 左右对称全息速度瞄准弧
    val arcR = if (state.shouldShowNavWindow) 116f else 128f
    val arcW = 8f
    s.ovalF.set(heroX - arcR, coreY - arcR, heroX + arcR, coreY + arcR)
    s.strokePaint.strokeCap = Paint.Cap.BUTT
    s.strokePaint.color = FighterHUDTheme.argb(if (isLight) 0x0F172A else 0xFFFFFF, if (isLight) 0.11f else 0.12f)
    s.strokePaint.strokeWidth = arcW
    canvas.drawArc(s.ovalF, 141f, 78f, false, s.strokePaint)
    canvas.drawArc(s.ovalF, -39f, 78f, false, s.strokePaint)

    val bands = 20
    val bandDeg = 78f / bands
    val exactBands = speedFrac * bands
    if (exactBands > 0.02f) {
        for (b in 0 until bands) {
            val fill = (exactBands - b).coerceIn(0f, 1f)
            if (fill <= 0.01f) continue
            val t = (b + fill) / bands
            s.strokePaint.color = warpHeatColor(t, 0.96f * fill)
            canvas.drawArc(s.ovalF, 141f + b * bandDeg, bandDeg * fill + 0.35f, false, s.strokePaint)
            val ra1 = 39f - b * bandDeg
            val sweep = bandDeg * fill + 0.35f
            canvas.drawArc(s.ovalF, ra1 - sweep, sweep, false, s.strokePaint)
        }
    }

    // 7. 居中全息超大车速
    drawText("WARP 3D", heroX, coreY - 82f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 11.5f, accent, FighterHUDRenderer.TextAlignment.CENTER, canvas)
    drawText(max(0, state.speedKmh.safeRoundToInt()).toString(), heroX, coreY - 62f, FighterHUDTheme.FontStyle.HEAVY_ITALIC_DISPLAY, 116f, if (isLight) palette.textPrimary else FighterHUDTheme.argb(0xF4FBFF), FighterHUDRenderer.TextAlignment.CENTER, canvas)
    drawText("K M / H", heroX, coreY + 58f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 13f, if (isLight) palette.textSecondary else FighterHUDTheme.argb(0x9ECCEC), FighterHUDRenderer.TextAlignment.CENTER, canvas)

    // 8. 无框双向等离子推进带（左 6 格翡翠回收按自动回收满刻度，右 26 格电浆输出按自动加速满刻度）
    val barY = 314f
    val barH = 18f
    val barLeft = 68f
    val barRight = if (state.showPowerWaveformCard) 536f else 756f
    val zeroX = barLeft + (barRight - barLeft) * 0.20f
    val regenHex = if (isLight) 0x059669 else 0x1AF0B0

    s.fillPaint.shader = null
    val regCells = 6
    val regGap = 2.8f
    val regSpan = max(24f, (zeroX - 6f) - barLeft)
    val regW = (regSpan - regGap * (regCells - 1)) / regCells
    val regExact = regFrac * regCells
    for (i in 0 until regCells) {
        val xR = (zeroX - 6f) - i * (regW + regGap)
        s.rectF.set(xR - regW, barY, xR, barY + barH)
        val fill = (regExact - i).coerceIn(0f, 1f)
        s.fillPaint.color = FighterHUDTheme.argb(regenHex, if (fill > 0.02f) 0.32f + 0.68f * fill else (if (isLight) 0.16f else 0.14f))
        canvas.drawRoundRect(s.rectF, 2.4f, 2.4f, s.fillPaint)
    }

    val outX0 = zeroX + 6f
    val outCells = 26
    val outGap = 2.6f
    val outSpan = max(48f, barRight - outX0)
    val outW = (outSpan - outGap * (outCells - 1)) / outCells
    val outExact = outFrac * outCells
    val holdIdx = if (peakFrac > 0.02f) (ceil(peakFrac * outCells).toInt() - 1).coerceIn(0, outCells - 1) else -1
    for (i in 0 until outCells) {
        val t = (i + 1).toFloat() / outCells
        val x = outX0 + i * (outW + outGap)
        s.rectF.set(x, barY, x + outW, barY + barH)
        val fill = (outExact - i).coerceIn(0f, 1f)
        s.fillPaint.color = when {
            fill > 0.02f -> warpHeatColor(t, 0.30f + 0.70f * fill)
            i == holdIdx -> if (isLight) palette.textPrimary else FighterHUDTheme.argb(0xFFFFFF, 0.90f)
            else -> if (t > 0.82f) FighterHUDTheme.argb(0xFF2C60, if (isLight) 0.18f else 0.20f) else FighterHUDTheme.argb(if (isLight) 0x0F172A else 0xFFFFFF, if (isLight) 0.10f else 0.09f)
        }
        canvas.drawRoundRect(s.rectF, 2.4f, 2.4f, s.fillPaint)
    }

    s.strokePaint.strokeCap = Paint.Cap.ROUND
    s.strokePaint.color = if (isLight) palette.textPrimary else FighterHUDTheme.argb(0xF4FBFF)
    s.strokePaint.strokeWidth = 2.6f
    canvas.drawLine(zeroX, barY - 2f, zeroX, barY + barH + 2f, s.strokePaint)

    drawText("-${regScale.safeRoundToInt()}W", barLeft - 6f, barY + 2f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 11f, FighterHUDTheme.argb(regenHex), FighterHUDRenderer.TextAlignment.RIGHT, canvas)
    drawText("${outScale.safeRoundToInt()}W", barRight + 6f, barY + 2f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 11.5f, if (isLight) palette.textPrimary else FighterHUDTheme.argb(0xF4FBFF), FighterHUDRenderer.TextAlignment.LEFT, canvas)

    drawCompactGForceStrip(state, heroX, 368f, 92f, palette, canvas)
    drawReactiveFooterBar(state, palette, canvas, accentOverride = accent)
    } finally {
        canvas.restore()
    }
}

internal fun FighterHUDRenderer.drawBladeSportTheme(state: HUDRenderState, canvas: Canvas) {
    val s = scratch
    val palette = FighterHUDTheme.palette(state)
    val stage = HUDResponsiveStage.resolve(state)
    val pInfo = formattedPowerReadout(state)
    val peakFrac = (max(0.0, state.peakPowerWatts.toDouble()) / effectiveOutputScaleWatts(state)).toFloat().coerceIn(0f, 1f)
    val heroX = stage.heroCenterX

    val barLeft = if (stage.navActive) 236f else 32f
    val barRight = if (stage.rightKeepoutActive) 604f else 816f
    drawSegmentedEnergyBar(barLeft, 60f, barRight - barLeft, 22f, 22, pInfo.fraction, peakFrac, pInfo.isRegen, slanted = true, palette = palette, canvas = canvas)

    drawText(max(0, state.speedKmh.safeRoundToInt()).toString(), heroX, 98f, FighterHUDTheme.FontStyle.HEAVY_ITALIC_DISPLAY, 138f, if (state.isRedline) palette.accentDanger else palette.textPrimary, FighterHUDRenderer.TextAlignment.CENTER, canvas)
    drawText("BLADE TFT · KM/H", heroX, 242f, FighterHUDTheme.FontStyle.BOLD_ITALIC_UI, 12.5f, palette.accentPrimary, FighterHUDRenderer.TextAlignment.CENTER, canvas)

    // 右侧独立功率读数卡（严格落于 y = 280..364, x = 626..820，位于九号右上避让区 y<=272 下方）
    if (!state.showPowerWaveformCard) {
        s.rectF.set(626f, 280f, 820f, 364f)
        s.fillPaint.shader = null
        s.fillPaint.color = palette.surfaceFill
        canvas.drawRoundRect(s.rectF, 12f, 12f, s.fillPaint)
        s.strokePaint.shader = null
        s.strokePaint.pathEffect = null
        s.strokePaint.color = FighterHUDTheme.withAlpha(palette.accentPrimary, 0.45f)
        s.strokePaint.strokeWidth = 1.6f
        canvas.drawRoundRect(s.rectF, 12f, 12f, s.strokePaint)

        drawText(if (pInfo.isRegen) "REGEN POWER" else "MOTOR POWER", 640f, 290f, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 10.5f, palette.textMuted, FighterHUDRenderer.TextAlignment.LEFT, canvas)
        drawText("${pInfo.value} W", 640f, 308f, FighterHUDTheme.FontStyle.HEAVY_ITALIC_DISPLAY, 34f, powerColor(pInfo.isRegen, pInfo.fraction, state.powerWatts != null, palette), FighterHUDRenderer.TextAlignment.LEFT, canvas)
    }

    drawCompactGForceStrip(state, if (stage.navActive) 392f else 310f, 332f, 96f, palette, canvas)
    drawReactiveFooterBar(state, palette, canvas)
}

internal fun FighterHUDRenderer.drawApexDialTheme(state: HUDRenderState, canvas: Canvas) {
    val s = scratch
    val palette = FighterHUDTheme.palette(state)
    val stage = HUDResponsiveStage.resolve(state)
    val speedFrac = (state.speedKmh.finiteOr(0.0) / state.maxSpeedScale.kmh.toDouble()).toFloat().coerceIn(0f, 1f)
    val pInfo = formattedPowerReadout(state)
    val dialX = stage.heroCenterX
    val dialY = 200f
    val dialR = if (state.shouldShowNavWindow) 130f else 138f

    s.strokePaint.shader = null
    s.strokePaint.pathEffect = null
    s.strokePaint.color = FighterHUDTheme.withAlpha(palette.accentSecondary, 0.35f)
    s.strokePaint.strokeWidth = 2.0f
    canvas.drawCircle(dialX, dialY, dialR + 10f, s.strokePaint)

    drawPrecisionArcGauge(dialX, dialY, dialR, 135f, 270f, speedFrac, 10.5f, 12, 0.80f, palette.accentPrimary, palette, drawNeedle = false, canvas = canvas)
    drawPrecisionArcGauge(dialX, dialY, dialR - 20f, 145f, 250f, pInfo.fraction, 5f, 0, 0.82f, if (pInfo.isRegen) palette.accentRegen else palette.accentSecondary, palette, drawNeedle = false, canvas = canvas)

    drawText("APEX TITANIUM", dialX, dialY - 76f, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 10.5f, palette.accentSecondary, FighterHUDRenderer.TextAlignment.CENTER, canvas)
    drawText(max(0, state.speedKmh.safeRoundToInt()).toString(), dialX, dialY - 50f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 98f, palette.textPrimary, FighterHUDRenderer.TextAlignment.CENTER, canvas)
    drawText("KM/H", dialX, dialY + 52f, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 12f, palette.textMuted, FighterHUDRenderer.TextAlignment.CENTER, canvas)
    drawText("${pInfo.value} W", dialX, dialY + 72f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 21f, powerColor(pInfo.isRegen, pInfo.fraction, state.powerWatts != null, palette), FighterHUDRenderer.TextAlignment.CENTER, canvas)

    drawCompactGForceStrip(state, dialX, 376f, 88f, palette, canvas)
    drawReactiveFooterBar(state, palette, canvas)
}

internal fun FighterHUDRenderer.drawCyberSportTheme(state: HUDRenderState, canvas: Canvas) {
    val s = scratch
    val palette = FighterHUDTheme.palette(state)
    val stage = HUDResponsiveStage.resolve(state)
    val heroX = stage.heroCenterX
    val speedFrac = (state.speedKmh.finiteOr(0.0) / state.maxSpeedScale.kmh.toDouble()).toFloat().coerceIn(0f, 1f)
    val pInfo = formattedPowerReadout(state)
    val peakFrac = (max(0.0, state.peakPowerWatts.toDouble()) / effectiveOutputScaleWatts(state)).toFloat().coerceIn(0f, 1f)

    s.strokePaint.shader = null
    s.strokePaint.pathEffect = null
    s.strokePaint.color = FighterHUDTheme.withAlpha(palette.accentPrimary, 0.16f)
    s.strokePaint.strokeWidth = 1.4f
    for (row in 0 until 4) {
        val y = 312f + row * 24f
        canvas.drawLine(20f, y, 828f, y, s.strokePaint)
    }

    drawPrecisionArcGauge(heroX, 196f, 130f, 135f, 115f, speedFrac, 11f, 5, 0.80f, palette.accentSecondary, palette, drawNeedle = false, canvas = canvas)
    drawPrecisionArcGauge(heroX, 196f, 130f, 290f, 115f, pInfo.fraction, 11f, 5, 0.80f, if (pInfo.isRegen) palette.accentRegen else palette.accentPrimary, palette, drawNeedle = false, canvas = canvas)

    drawText("CYBER NEON", heroX, 98f, FighterHUDTheme.FontStyle.BOLD_ITALIC_UI, 11f, palette.accentSecondary, FighterHUDRenderer.TextAlignment.CENTER, canvas)
    drawText(max(0, state.speedKmh.safeRoundToInt()).toString(), heroX, 118f, FighterHUDTheme.FontStyle.HEAVY_ITALIC_DISPLAY, 112f, palette.textPrimary, FighterHUDRenderer.TextAlignment.CENTER, canvas)
    drawText("KM/H", heroX, 236f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 12.5f, palette.accentPrimary, FighterHUDRenderer.TextAlignment.CENTER, canvas)

    drawSegmentedEnergyBar(32f, 318f, if (state.showPowerWaveformCard) 548f else 784f, 14f, 24, pInfo.fraction, peakFrac, pInfo.isRegen, slanted = true, palette = palette, canvas = canvas)
    drawCompactGForceStrip(state, heroX, 368f, 90f, palette, canvas)
    drawReactiveFooterBar(state, palette, canvas)
}

internal fun FighterHUDRenderer.drawHyperdriveTheme(state: HUDRenderState, canvas: Canvas) {
    val s = scratch
    val palette = FighterHUDTheme.palette(state)
    val stage = HUDResponsiveStage.resolve(state)
    val heroX = stage.heroCenterX
    val centerY = 192f
    val speedFrac = (state.speedKmh.finiteOr(0.0) / state.maxSpeedScale.kmh.toDouble()).toFloat().coerceIn(0f, 1f)
    val pInfo = formattedPowerReadout(state)

    s.strokePaint.shader = null
    s.strokePaint.pathEffect = null
    s.strokePaint.strokeWidth = 5.5f
    s.strokePaint.strokeCap = Paint.Cap.ROUND
    for (side in floatArrayOf(-1f, 1f)) {
        for (i in 0 until 6) {
            val t = i / 5f
            val lit = t <= pInfo.fraction + 0.02f && pInfo.fraction > 0.01f
            val x0 = heroX + side * (112f + i * 16f)
            val yMid = centerY + (i - 2.5f) * 20f
            val finLen = 34f - i * 3f
            if (side > 0f && stage.rightKeepoutActive && x0 + finLen > 610f) continue
            if (side < 0f && stage.navActive && x0 - finLen < 232f) continue
            s.strokePaint.color = if (lit) (if (pInfo.isRegen) palette.accentRegen else palette.accentPrimary) else palette.trackFill
            canvas.drawLine(x0, yMid - 8f, x0 + side * finLen, yMid + 8f, s.strokePaint)
        }
    }

    drawPrecisionArcGauge(heroX, centerY, 108f, 130f, 280f, speedFrac, 9f, 10, 0.80f, palette.accentPrimary, palette, drawNeedle = false, canvas = canvas)
    drawText("HYPERDRIVE", heroX, centerY - 68f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 11f, palette.accentSecondary, FighterHUDRenderer.TextAlignment.CENTER, canvas)
    drawText(max(0, state.speedKmh.safeRoundToInt()).toString(), heroX, centerY - 42f, FighterHUDTheme.FontStyle.HEAVY_ITALIC_DISPLAY, 92f, palette.textPrimary, FighterHUDRenderer.TextAlignment.CENTER, canvas)
    drawText("KM/H · ${pInfo.value}W", heroX, centerY + 56f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 13.5f, palette.accentPrimary, FighterHUDRenderer.TextAlignment.CENTER, canvas)

    drawCompactGForceStrip(state, heroX, 364f, 96f, palette, canvas)
    drawReactiveFooterBar(state, palette, canvas)
}

internal fun FighterHUDRenderer.drawInterstellarWarpTheme(state: HUDRenderState, canvas: Canvas) {
    val s = scratch
    val palette = FighterHUDTheme.palette(state)
    val stage = HUDResponsiveStage.resolve(state)
    val heroX = stage.heroCenterX
    val centerY = 196f
    val speedFrac = (state.speedKmh.finiteOr(0.0) / state.maxSpeedScale.kmh.toDouble()).toFloat().coerceIn(0f, 1f)
    val pInfo = formattedPowerReadout(state)
    val isOverdrive = state.isRedline || pInfo.fraction >= 0.82f
    val coreAccent = if (isOverdrive) palette.accentDanger else palette.accentPrimary

    canvas.save()
    s.strokePaint.shader = null
    s.strokePaint.pathEffect = null
    s.strokePaint.strokeCap = Paint.Cap.ROUND
    val tAnim = (state.animationTime.finiteOr(0.0) * (0.9 + speedFrac * 2.5)).toFloat()
    for (i in 0 until 24) {
        val angle = i * (PI * 2.0 / 24.0) + 0.13
        val offset = ((tAnim + i * 0.17f) % 1f + 1f) % 1f
        val r0 = 76f + offset * 170f
        val len = 18f + speedFrac * 62f
        s.strokePaint.color = FighterHUDTheme.withAlpha(coreAccent, 0.20f + offset * 0.45f)
        s.strokePaint.strokeWidth = 1.6f + offset * 1.4f
        canvas.drawLine(heroX + cos(angle).toFloat() * r0, centerY + sin(angle).toFloat() * r0, heroX + cos(angle).toFloat() * (r0 + len), centerY + sin(angle).toFloat() * (r0 + len), s.strokePaint)
    }
    canvas.restore()

    drawPrecisionArcGauge(heroX, centerY, 116f, 140f, 260f, pInfo.fraction, 10f, 8, 0.78f, if (pInfo.isRegen) palette.accentRegen else coreAccent, palette, drawNeedle = false, canvas = canvas)
    drawText(if (isOverdrive) "OVERDRIVE" else "STARLIGHT", heroX, centerY - 70f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 11.5f, coreAccent, FighterHUDRenderer.TextAlignment.CENTER, canvas)
    drawText(max(0, state.speedKmh.safeRoundToInt()).toString(), heroX, centerY - 44f, FighterHUDTheme.FontStyle.HEAVY_ITALIC_DISPLAY, 96f, palette.textPrimary, FighterHUDRenderer.TextAlignment.CENTER, canvas)
    drawText("KM/H · ${pInfo.value}W", heroX, centerY + 56f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 14f, palette.accentSecondary, FighterHUDRenderer.TextAlignment.CENTER, canvas)

    drawCompactGForceStrip(state, heroX, 368f, 92f, palette, canvas)
    drawReactiveFooterBar(state, palette, canvas, accentOverride = coreAccent)
}

internal fun FighterHUDRenderer.drawClassicTwinDialTheme(state: HUDRenderState, canvas: Canvas) {
    val palette = FighterHUDTheme.palette(state)
    val sweep = state.sweepProgress.finiteOr(1.0).coerceIn(0.0, 1.0)
    val isSweeping = sweep < 0.99
    val sweepNeedle = if (isSweeping) sin(sweep * PI).toFloat() else 0f

    val realSpeedFrac = (state.speedKmh.finiteOr(0.0) / state.maxSpeedScale.kmh.toDouble()).toFloat().coerceIn(0f, 1f)
    val pInfo = formattedPowerReadout(state)
    val displaySpeedFrac = if (isSweeping) sweepNeedle else realSpeedFrac
    val displayPowerFrac = if (isSweeping) sweepNeedle else pInfo.fraction

    val leftX: Float; val leftY: Float; val leftR: Float
    val rightX: Float; val rightY: Float; val rightR: Float
    when {
        state.shouldShowNavWindow -> {
            leftX = 424f; leftY = 192f; leftR = 124f
            rightX = 716f; rightY = 334f; rightR = 60f
        }
        state.safeAreaMode == com.ninebotfighterhud.app.core.models.HUDSafeAreaMode.NINEBOT_AVOIDANCE -> {
            leftX = 204f; leftY = 214f; leftR = 136f
            rightX = 484f; rightY = 224f; rightR = 114f
        }
        else -> {
            leftX = 254f; leftY = 214f; leftR = 138f
            rightX = 594f; rightY = 214f; rightR = 132f
        }
    }

    drawPrecisionArcGauge(leftX, leftY, leftR, 135f, 270f, displaySpeedFrac, 8.5f, 10, 0.80f, palette.accentPrimary, palette, drawNeedle = true, needleColor = palette.accentPrimary, canvas = canvas)
    drawText("CLASSIC", leftX, leftY - 64f, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 11f, palette.accentSecondary, FighterHUDRenderer.TextAlignment.CENTER, canvas)
    drawText(max(0, state.speedKmh.safeRoundToInt()).toString(), leftX, leftY - 40f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 78f, if (palette.isDark) palette.accentSecondary else palette.textPrimary, FighterHUDRenderer.TextAlignment.CENTER, canvas)
    drawText("KM/H", leftX, leftY + 44f, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 11.5f, palette.textMuted, FighterHUDRenderer.TextAlignment.CENTER, canvas)

    if (!state.showPowerWaveformCard) {
        drawPrecisionArcGauge(rightX, rightY, rightR, 135f, 270f, displayPowerFrac, if (state.shouldShowNavWindow) 6.5f else 8f, 8, 0.80f, if (pInfo.isRegen) palette.accentRegen else palette.accentSecondary, palette, drawNeedle = !state.shouldShowNavWindow, needleColor = palette.accentPrimary, canvas = canvas)
        drawText(pInfo.value, rightX, rightY - (if (state.shouldShowNavWindow) 16f else 24f), FighterHUDTheme.FontStyle.BOLD_DISPLAY, if (state.shouldShowNavWindow) 22f else 34f, powerColor(pInfo.isRegen, pInfo.fraction, state.powerWatts != null, palette), FighterHUDRenderer.TextAlignment.CENTER, canvas)
        drawText("W", rightX, rightY + (if (state.shouldShowNavWindow) 10f else 18f), FighterHUDTheme.FontStyle.SEMIBOLD_UI, 11f, palette.textMuted, FighterHUDRenderer.TextAlignment.CENTER, canvas)
    }

    drawCompactGForceStrip(state, if (state.shouldShowNavWindow) 424f else 408f, 372f, 88f, palette, canvas)
    drawReactiveFooterBar(state, palette, canvas)
}
