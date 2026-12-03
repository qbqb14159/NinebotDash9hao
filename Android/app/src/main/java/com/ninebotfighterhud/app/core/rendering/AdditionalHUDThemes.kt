package com.ninebotfighterhud.app.core.rendering

import android.graphics.Canvas
import android.graphics.LinearGradient
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RadialGradient
import android.graphics.RectF
import android.graphics.Shader
import com.ninebotfighterhud.app.core.models.AccelerationUnit
import com.ninebotfighterhud.app.core.models.HUDRenderState
import com.ninebotfighterhud.app.core.models.HUDSafeAreaMode
import com.ninebotfighterhud.app.core.models.ManeuverType
import com.ninebotfighterhud.app.core.models.NavDisplayMode
import com.ninebotfighterhud.app.core.models.finiteOr
import com.ninebotfighterhud.app.core.models.safeRoundToInt
import com.ninebotfighterhud.app.core.navigation.CoordinateTransform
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
 * 9 套扩展旗舰 5 寸仪表 UI 皮肤（与 iOS `AdditionalHUDThemes.swift` 1:1 像素级对齐）：
 * 1. 超跑导航（GT_COCKPIT）
 * 2. 纯血超跑（PURE_GT）
 * 3. 宝马 M 导航（BMW_M_SPORT）
 * 4. 杜卡迪赛道（DUCATI_TRACK）
 * 5. 动能竞速（KINETIK_RED）
 * 6. 极简高亮（DAYLIGHT_PRO）
 * 7. 跃马黄表（SCUDERIA_YELLOW）
 * 8. 曲速穿梭（WARP_TUNNEL）
 * 9. 锋线竞速（BLADE_SPORT）
 */

internal data class MiniMapStyle(
    val accentColor: Int,
    val borderColor: Int,
    val isLight: Boolean = false,
    val isCircular: Boolean = false,
    val cornerRadius: Float = 12f
)

// MARK: - Shared Themed Mini-Map Component (Dark / Light / Circular / Simple Arrow)

internal fun FighterHUDRenderer.drawThemedMiniMapViewport(
    state: HUDRenderState,
    rect: RectF,
    style: MiniMapStyle,
    canvas: Canvas
) {
    val nav = state.navState
    val s = scratch

    s.clipPath.reset()
    if (style.isCircular) {
        s.clipPath.addOval(rect, Path.Direction.CW)
    } else {
        s.clipPath.addRoundRect(rect, style.cornerRadius, style.cornerRadius, Path.Direction.CW)
    }

    canvas.save()
    canvas.clipPath(s.clipPath)

    // 1. 简易大箭头模式
    if (state.navDisplayMode == NavDisplayMode.SIMPLE_ARROW && nav.isNavigating) {
        s.fillPaint.shader = null
        s.fillPaint.clearShadowLayer()
        s.fillPaint.color = if (style.isLight) FighterHUDTheme.HUD_WHITE else FighterHUDTheme.PURE_BLACK
        canvas.drawRect(rect, s.fillPaint)

        val iconSize = min(rect.width(), rect.height()) * 0.34f
        drawManeuverIcon(
            type = nav.maneuver,
            left = rect.centerX() - iconSize * 0.5f,
            top = rect.top + rect.height() * 0.14f,
            width = iconSize,
            height = iconSize,
            lineWidth = 6.2f,
            color = style.accentColor,
            canvas = canvas
        )
        drawText(
            text = if (nav.isOffRoute) "偏航重算" else nav.formattedTurnDistance,
            x = rect.centerX(),
            y = rect.top + rect.height() * 0.56f,
            style = FighterHUDTheme.FontStyle.BOLD_DISPLAY,
            size = 28f,
            color = if (style.isLight) FighterHUDTheme.argb(0x0E1726) else FighterHUDTheme.HUD_WHITE,
            alignment = FighterHUDRenderer.TextAlignment.CENTER,
            canvas = canvas
        )
        drawText(
            text = nav.formattedRemainingDistance,
            x = rect.centerX(),
            y = rect.top + rect.height() * 0.78f,
            style = FighterHUDTheme.FontStyle.BOLD_DISPLAY,
            size = 16f,
            color = style.accentColor,
            alignment = FighterHUDRenderer.TextAlignment.CENTER,
            canvas = canvas
        )
        canvas.restore()
        drawMiniMapBorder(s.clipPath, style.borderColor, style.isCircular, canvas)
        return
    }

    // 2. 底板填充（暗黑深海蓝 or 日光亮白灰）
    s.fillPaint.shader = null
    s.fillPaint.clearShadowLayer()
    s.fillPaint.color = if (style.isLight) FighterHUDTheme.argb(0xE9EFF6) else FighterHUDTheme.argb(0x060E1C)
    canvas.drawRect(rect, s.fillPaint)

    val riderX = rect.centerX()
    val riderY = rect.top + rect.height() * (if (style.isCircular) 0.58f else 0.64f)
    val headingRad = state.headingDegrees * PI / 180.0
    val mapBitmap = nav.mapSnapshotBitmap

    // 3. 街景底图（有网）或 风格化战术雷达（自由巡航 / 弱网）
    if (nav.isNavigating && !nav.isWeakNetwork && mapBitmap != null && !mapBitmap.isRecycled) {
        canvas.save()
        canvas.translate(riderX, riderY)
        canvas.rotate(-state.headingDegrees.toFloat())
        val drawSize = max(rect.width(), rect.height()) * 1.45f
        val half = drawSize * 0.5f
        s.rectF.set(-half, -half, half, half)
        canvas.drawBitmap(mapBitmap, null, s.rectF, s.bitmapPaint)
        canvas.restore()
    } else {
        drawMiniRadar(riderX, riderY, headingRad, style.accentColor, style.isLight, state.animationTime, canvas)
    }

    // 4. 导航中叠加主题色发光矢量电光路线
    val origin = nav.currentLocationGCJ02
    if (nav.isNavigating && origin != null && nav.upcomingPolylineGCJ02.size >= 2) {
        val mpp = max(0.5, nav.mapMetersPerPixel)
        val cosH = cos(headingRad)
        val sinH = sin(headingRad)
        s.path.reset()
        var count = 0
        for (coord in nav.upcomingPolylineGCJ02) {
            val (east, north) = CoordinateTransform.localOffsetMeters(origin, coord)
            val rightM = east * cosH - north * sinH
            val fwdM = east * sinH + north * cosH
            val px = riderX + (rightM / mpp).toFloat()
            val py = riderY - (fwdM / mpp).toFloat()
            if (count == 0) s.path.moveTo(px, py) else s.path.lineTo(px, py)
            count++
        }
        if (count >= 2) {
            s.strokePaint.shader = null
            s.strokePaint.pathEffect = null
            s.strokePaint.strokeCap = Paint.Cap.ROUND
            s.strokePaint.strokeJoin = Paint.Join.ROUND

            s.strokePaint.color = FighterHUDTheme.withAlpha(style.accentColor, if (style.isLight) 0.30f else 0.42f)
            s.strokePaint.strokeWidth = 12f
            s.strokePaint.clearShadowLayer()
            s.strokePaint.color = FighterHUDTheme.withAlpha(style.accentColor, if (style.isLight) 0.25f else 0.28f)
            canvas.drawPath(s.path, s.strokePaint)

            s.strokePaint.color = style.accentColor
            s.strokePaint.strokeWidth = 5.0f
            canvas.drawPath(s.path, s.strokePaint)

            s.strokePaint.clearShadowLayer()
            s.strokePaint.color = FighterHUDTheme.withAlpha(FighterHUDTheme.HUD_WHITE, 0.9f)
            s.strokePaint.strokeWidth = 1.8f
            canvas.drawPath(s.path, s.strokePaint)
        }
    }

    // 5. 指北红标 N + 车头战机光标
    val northR = min(rect.width(), rect.height()) * 0.27f
    val nx = riderX - sin(headingRad).toFloat() * northR
    val ny = riderY - cos(headingRad).toFloat() * northR
    drawText("N", nx, ny - 6f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 11f, FighterHUDTheme.HUD_CRIMSON, FighterHUDRenderer.TextAlignment.CENTER, canvas)

    s.path.reset()
    s.path.moveTo(riderX, riderY - 12f)
    s.path.lineTo(riderX + 8.5f, riderY + 9f)
    s.path.lineTo(riderX, riderY + 4.5f)
    s.path.lineTo(riderX - 8.5f, riderY + 9f)
    s.path.close()
    s.fillPaint.shader = null
    s.fillPaint.clearShadowLayer()
    s.fillPaint.color = if (style.isLight) style.accentColor else FighterHUDTheme.HUD_WHITE
    canvas.drawPath(s.path, s.fillPaint)
    s.strokePaint.shader = null
    s.strokePaint.clearShadowLayer()
    s.strokePaint.pathEffect = null
    s.strokePaint.strokeJoin = Paint.Join.MITER
    s.strokePaint.color = if (style.isLight) FighterHUDTheme.HUD_WHITE else style.accentColor
    s.strokePaint.strokeWidth = 1.8f
    canvas.drawPath(s.path, s.strokePaint)

    // 6. 顶部转向浮层与底部里程浮层
    if (style.isCircular) {
        s.fillPaint.clearShadowLayer()
        s.fillPaint.shader = LinearGradient(
            rect.centerX(), rect.top, rect.centerX(), rect.top + 62f,
            intArrayOf(FighterHUDTheme.argb(0x000000, 0.92f), FighterHUDTheme.argb(0x000000, 0f)),
            floatArrayOf(0f, 1f),
            Shader.TileMode.CLAMP
        )
        canvas.drawRect(rect.left, rect.top, rect.right, rect.top + 62f, s.fillPaint)

        s.fillPaint.shader = LinearGradient(
            rect.centerX(), rect.bottom - 40f, rect.centerX(), rect.bottom,
            intArrayOf(FighterHUDTheme.argb(0x000000, 0f), FighterHUDTheme.argb(0x000000, 0.92f)),
            floatArrayOf(0f, 1f),
            Shader.TileMode.CLAMP
        )
        canvas.drawRect(rect.left, rect.bottom - 40f, rect.right, rect.bottom, s.fillPaint)
        s.fillPaint.shader = null

        if (nav.isNavigating) {
            drawManeuverIcon(nav.maneuver, rect.centerX() - 46f, rect.top + 18f, 22f, 22f, 3.0f, style.accentColor, canvas)
            drawText(nav.formattedTurnDistance, rect.centerX() - 18f, rect.top + 17f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 19f, FighterHUDTheme.HUD_WHITE, FighterHUDRenderer.TextAlignment.LEFT, canvas)
            drawText(
                text = if (nav.roadName.isEmpty()) nav.maneuver.chineseVerb else nav.roadName,
                x = rect.centerX(),
                y = rect.top + 41f,
                style = FighterHUDTheme.FontStyle.SEMIBOLD_UI,
                size = 11f,
                color = FighterHUDTheme.HUD_SOFT_WHITE,
                alignment = FighterHUDRenderer.TextAlignment.CENTER,
                canvas = canvas,
                maxWidth = rect.width() * 0.65f
            )
            drawText(
                text = "${nav.formattedRemainingDistance} · ${nav.formattedETA}",
                x = rect.centerX(),
                y = rect.bottom - 30f,
                style = FighterHUDTheme.FontStyle.BOLD_DISPLAY,
                size = 10.5f,
                color = style.accentColor,
                alignment = FighterHUDRenderer.TextAlignment.CENTER,
                canvas = canvas,
                maxWidth = rect.width() * 0.62f
            )
        } else {
            drawText("雷达巡航", rect.centerX(), rect.top + 20f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 15f, FighterHUDTheme.HUD_WHITE, FighterHUDRenderer.TextAlignment.CENTER, canvas)
            drawText("${state.compassCardinal} ${normalizedHeadingInt(state.headingDegrees)}°", rect.centerX(), rect.bottom - 30f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 11.5f, style.accentColor, FighterHUDRenderer.TextAlignment.CENTER, canvas)
        }
    } else {
        val headerH = 46f
        s.fillPaint.clearShadowLayer()
        if (style.isLight) {
            s.fillPaint.shader = null
            s.fillPaint.color = if (nav.isNavigating) style.accentColor else FighterHUDTheme.argb(0xFFFFFF, 0.92f)
            canvas.drawRect(rect.left, rect.top, rect.right, rect.top + headerH, s.fillPaint)
        } else {
            s.fillPaint.shader = LinearGradient(
                rect.centerX(), rect.top, rect.centerX(), rect.top + headerH + 14f,
                intArrayOf(
                    FighterHUDTheme.argb(0x000000, 0.94f),
                    FighterHUDTheme.argb(0x000000, 0.62f),
                    FighterHUDTheme.argb(0x000000, 0f)
                ),
                floatArrayOf(0f, 0.7f, 1f),
                Shader.TileMode.CLAMP
            )
            canvas.drawRect(rect.left, rect.top, rect.right, rect.top + headerH + 14f, s.fillPaint)
            s.fillPaint.shader = null
        }

        val textPrimary = if (style.isLight && !nav.isNavigating) FighterHUDTheme.argb(0x0E1726) else FighterHUDTheme.HUD_WHITE
        val textSub = if (style.isLight && !nav.isNavigating) FighterHUDTheme.argb(0x52657D) else FighterHUDTheme.HUD_SOFT_WHITE

        if (nav.isNavigating) {
            drawManeuverIcon(
                type = nav.maneuver,
                left = rect.left + 8f,
                top = rect.top + 8f,
                width = 28f,
                height = 28f,
                lineWidth = 3.4f,
                color = if (style.isLight) FighterHUDTheme.HUD_WHITE else style.accentColor,
                canvas = canvas
            )
            drawText(
                text = if (nav.isOffRoute) "重算中" else nav.formattedTurnDistance,
                x = rect.left + 42f,
                y = rect.top + 4f,
                style = FighterHUDTheme.FontStyle.BOLD_DISPLAY,
                size = 20f,
                color = textPrimary,
                alignment = FighterHUDRenderer.TextAlignment.LEFT,
                canvas = canvas,
                maxWidth = rect.width() - 48f
            )
            val sub = if (nav.roadName.isEmpty()) nav.maneuver.chineseVerb else "${nav.maneuver.chineseVerb} ${nav.roadName}"
            drawText(
                text = sub,
                x = rect.left + 42f,
                y = rect.top + 27f,
                style = FighterHUDTheme.FontStyle.SEMIBOLD_UI,
                size = 11.5f,
                color = textSub,
                alignment = FighterHUDRenderer.TextAlignment.LEFT,
                canvas = canvas,
                maxWidth = rect.width() - 46f
            )
        } else {
            drawManeuverIcon(ManeuverType.STRAIGHT, rect.left + 8f, rect.top + 9f, 22f, 24f, 3.0f, style.accentColor, canvas)
            drawText("自由巡航", rect.left + 36f, rect.top + 6f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 17f, textPrimary, FighterHUDRenderer.TextAlignment.LEFT, canvas)
            drawText("航向 ${state.compassCardinal} ${normalizedHeadingInt(state.headingDegrees)}°", rect.left + 36f, rect.top + 27f, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 11.5f, textSub, FighterHUDRenderer.TextAlignment.LEFT, canvas)
        }

        // 底部条
        if (style.isLight) {
            s.fillPaint.shader = null
            s.fillPaint.color = FighterHUDTheme.argb(0xFFFFFF, 0.90f)
            canvas.drawRect(rect.left, rect.bottom - 24f, rect.right, rect.bottom, s.fillPaint)
        } else {
            s.fillPaint.shader = LinearGradient(
                rect.centerX(), rect.bottom - 30f, rect.centerX(), rect.bottom,
                intArrayOf(FighterHUDTheme.argb(0x000000, 0f), FighterHUDTheme.argb(0x000000, 0.90f)),
                floatArrayOf(0f, 1f),
                Shader.TileMode.CLAMP
            )
            canvas.drawRect(rect.left, rect.bottom - 30f, rect.right, rect.bottom, s.fillPaint)
            s.fillPaint.shader = null
        }

        if (nav.isNavigating) {
            drawText(
                text = nav.formattedRemainingDistance,
                x = rect.left + 8f,
                y = rect.bottom - 19f,
                style = FighterHUDTheme.FontStyle.BOLD_DISPLAY,
                size = 11.5f,
                color = if (style.isLight) FighterHUDTheme.argb(0x0E1726) else FighterHUDTheme.HUD_WHITE,
                alignment = FighterHUDRenderer.TextAlignment.LEFT,
                canvas = canvas
            )
            drawText(
                text = if (nav.isWeakNetwork) "雷达" else nav.formattedETA,
                x = rect.right - 8f,
                y = rect.bottom - 19f,
                style = FighterHUDTheme.FontStyle.BOLD_DISPLAY,
                size = 11.5f,
                color = style.accentColor,
                alignment = FighterHUDRenderer.TextAlignment.RIGHT,
                canvas = canvas
            )
        } else {
            drawText(state.cyclingRouteMode.title, rect.left + 8f, rect.bottom - 19f, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 11f, textSub, FighterHUDRenderer.TextAlignment.LEFT, canvas)
            drawText("待设导航", rect.right - 8f, rect.bottom - 19f, FighterHUDTheme.FontStyle.MEDIUM_UI, 11f, FighterHUDTheme.HUD_LABEL_GRAY, FighterHUDRenderer.TextAlignment.RIGHT, canvas)
        }

        // 暗黑主题左右纯黑暗角羽化
        if (!style.isLight) {
            val edgeW = 18f
            s.fillPaint.shader = LinearGradient(
                rect.left, rect.centerY(), rect.left + edgeW, rect.centerY(),
                intArrayOf(FighterHUDTheme.argb(0x000000, 0.92f), FighterHUDTheme.argb(0x000000, 0f)),
                floatArrayOf(0f, 1f),
                Shader.TileMode.CLAMP
            )
            canvas.drawRect(rect.left, rect.top, rect.left + edgeW, rect.bottom, s.fillPaint)

            s.fillPaint.shader = LinearGradient(
                rect.right, rect.centerY(), rect.right - edgeW, rect.centerY(),
                intArrayOf(FighterHUDTheme.argb(0x000000, 0.92f), FighterHUDTheme.argb(0x000000, 0f)),
                floatArrayOf(0f, 1f),
                Shader.TileMode.CLAMP
            )
            canvas.drawRect(rect.right - edgeW, rect.top, rect.right, rect.bottom, s.fillPaint)
            s.fillPaint.shader = null
        }
    }

    canvas.restore()

    if (style.isCircular || style.isLight) {
        drawMiniMapBorder(s.clipPath, style.borderColor, style.isCircular, canvas)
    }
}

private fun FighterHUDRenderer.drawMiniMapBorder(
    path: Path,
    borderColor: Int,
    isCircular: Boolean,
    canvas: Canvas
) {
    val s = scratch
    s.strokePaint.shader = null
    s.strokePaint.clearShadowLayer()
    s.strokePaint.pathEffect = null
    s.strokePaint.color = borderColor
    s.strokePaint.strokeWidth = if (isCircular) 3.2f else 1.3f
    canvas.drawPath(path, s.strokePaint)
}

private fun FighterHUDRenderer.drawMiniRadar(
    centerX: Float,
    centerY: Float,
    headingRad: Double,
    accent: Int,
    isLight: Boolean,
    animTime: Double,
    canvas: Canvas
) {
    val s = scratch
    s.strokePaint.shader = null
    s.strokePaint.clearShadowLayer()
    s.strokePaint.pathEffect = null
    s.strokePaint.color = FighterHUDTheme.withAlpha(accent, if (isLight) 0.24f else 0.22f)
    s.strokePaint.strokeWidth = 1.0f
    for (r in floatArrayOf(32f, 64f, 96f)) {
        canvas.drawCircle(centerX, centerY, r, s.strokePaint)
    }

    canvas.save()
    canvas.translate(centerX, centerY)
    canvas.rotate((-headingRad * 180.0 / PI).toFloat())
    s.strokePaint.color = FighterHUDTheme.withAlpha(accent, if (isLight) 0.16f else 0.14f)
    canvas.drawLine(-110f, 0f, 110f, 0f, s.strokePaint)
    canvas.drawLine(0f, -110f, 0f, 110f, s.strokePaint)
    canvas.restore()

    val sway = sin(animTime * 1.4).toFloat() * 0.10f
    val beamAngleDeg = ((-PI / 2.0 + sway) * 180.0 / PI).toFloat()
    val halfSpanDeg = (0.34 * 180.0 / PI).toFloat()
    s.path.reset()
    s.path.moveTo(centerX, centerY)
    s.ovalF.set(centerX - 56f, centerY - 56f, centerX + 56f, centerY + 56f)
    s.path.arcTo(s.ovalF, beamAngleDeg - halfSpanDeg, halfSpanDeg * 2f)
    s.path.close()

    canvas.save()
    canvas.clipPath(s.path)
    val c0 = FighterHUDTheme.withAlpha(accent, if (isLight) 0.22f else 0.28f)
    val c1 = FighterHUDTheme.withAlpha(accent, 0f)
    s.fillPaint.clearShadowLayer()
    s.fillPaint.shader = RadialGradient(
        centerX, centerY, 56f,
        intArrayOf(c0, c0, c1),
        floatArrayOf(0f, 4f / 56f, 1f),
        Shader.TileMode.CLAMP
    )
    canvas.drawCircle(centerX, centerY, 56f, s.fillPaint)
    s.fillPaint.shader = null
    canvas.restore()
}

internal fun FighterHUDRenderer.formatAccelText(state: HUDRenderState): String =
    when (state.accelerationUnit) {
        AccelerationUnit.G_FORCE -> String.format(Locale.US, "%+.2f G", state.longitudinalG)
        AccelerationUnit.METERS_PER_SECOND_SQUARED -> String.format(Locale.US, "%+.1f m/s²", state.longitudinalG * 9.80665)
    }

// =========================================================================
// MARK: - 1. GT NAV（超跑导航）
// =========================================================================

internal fun FighterHUDRenderer.drawGTCockpitNavTheme(state: HUDRenderState, canvas: Canvas) {
    val s = scratch
    if (state.safeAreaMode == HUDSafeAreaMode.PHONE_STANDALONE) {
        drawRightStandaloneBMSPod(state, canvas)
    }

    if (state.shouldShowNavWindow) {
        val navBox = FighterHUDTheme.UNIFIED_NAV_OVERLAY_RECT
        val diameter = min(navBox.width(), navBox.height())
        val mapRect = RectF(
            navBox.centerX() - diameter * 0.5f,
            navBox.centerY() - diameter * 0.5f,
            navBox.centerX() + diameter * 0.5f,
            navBox.centerY() + diameter * 0.5f
        )
        drawThemedMiniMapViewport(
            state = state,
            rect = mapRect,
            style = MiniMapStyle(
                accentColor = FighterHUDTheme.HUD_CYAN,
                borderColor = FighterHUDTheme.argb(0x8FA3BA, 0.85f),
                isLight = false,
                isCircular = true
            ),
            canvas = canvas
        )
        // 外圈精工金属双环
        s.strokePaint.shader = null
        s.strokePaint.clearShadowLayer()
        s.strokePaint.pathEffect = null
        s.strokePaint.color = FighterHUDTheme.argb(0x364354, 0.85f)
        s.strokePaint.strokeWidth = 1.5f
        s.ovalF.set(mapRect.left + 4f, mapRect.top + 4f, mapRect.right - 4f, mapRect.bottom - 4f)
        canvas.drawOval(s.ovalF, s.strokePaint)
    }

    drawCentralGTSpeedDial(state, includePowerInCenter = true, canvas = canvas)

    val power = state.powerWatts
    val isRegen = (power ?: 0) < -20
    drawKeyValuePair(
        label = if (isRegen) "动能回收" else "实时功率",
        value = power?.let { "${it}W" } ?: "--W",
        x = 24f, y = 280f,
        valueColor = if (isRegen) FighterHUDTheme.HUD_EMERALD else FighterHUDTheme.HUD_WHITE,
        align = FighterHUDRenderer.TextAlignment.LEFT,
        canvas = canvas
    )
    drawKeyValuePair("极速", String.format(Locale.US, "%.0f", state.maxSpeedKmh), 216f, 280f, FighterHUDTheme.HUD_AMBER, FighterHUDRenderer.TextAlignment.RIGHT, canvas)
    drawThinDivider(24f, 326f, 192f, canvas)
    drawInlineRow("里程", String.format(Locale.US, "%.1f km", state.tripDistanceKm), 24f, 192f, 336f, FighterHUDTheme.HUD_WHITE, canvas = canvas)
    drawThinDivider(24f, 368f, 192f, canvas)
    drawInlineRow("均速", String.format(Locale.US, "%.1f km/h", state.avgSpeedKmh), 24f, 192f, 378f, FighterHUDTheme.HUD_SOFT_WHITE, canvas = canvas)

    drawGTRightAndFooter(state, canvas)
}

// =========================================================================
// MARK: - 2. PURE GT（纯血超跑双圆表）
// =========================================================================

internal fun FighterHUDRenderer.drawPureGTTheme(state: HUDRenderState, canvas: Canvas) {
    if (state.safeAreaMode == HUDSafeAreaMode.PHONE_STANDALONE) {
        drawRightStandaloneBMSPod(state, canvas)
    }

    val powerCx = 118f
    val powerCy = 164f
    val powerRadius = 92f
    drawMetallicBezel(powerCx, powerCy, powerRadius, canvas)

    val power = state.powerWatts
    val isRegen = (power ?: 0) < -20
    val powerFrac = if (power != null) {
        if (isRegen) {
            (abs(power.toDouble()) / max(200.0, state.maxRegenWatts)).toFloat().coerceIn(0f, 1f)
        } else {
            (max(0.0, power.toDouble()) / max(500.0, state.maxPowerWatts)).toFloat().coerceIn(0f, 1f)
        }
    } else {
        0f
    }

    val pStartDeg = 150f
    val pSweepDeg = 240f
    drawDialArc(powerCx, powerCy, powerRadius - 14f, pStartDeg, pSweepDeg, 12f, FighterHUDTheme.argb(0x202938), canvas = canvas)
    drawDialArc(powerCx, powerCy, powerRadius - 14f, pStartDeg + pSweepDeg * 0.78f, pSweepDeg * 0.22f, 12f, FighterHUDTheme.argb(0x8C192D), canvas = canvas)

    if (powerFrac > 0.01f) {
        val activeColor = when {
            isRegen -> FighterHUDTheme.HUD_EMERALD
            powerFrac > 0.75f -> FighterHUDTheme.HUD_CRIMSON
            else -> FighterHUDTheme.HUD_WHITE
        }
        drawDialArc(powerCx, powerCy, powerRadius - 14f, pStartDeg, pSweepDeg * powerFrac, 12f, activeColor, glow = true, canvas = canvas)
        val needleRad = (pStartDeg + pSweepDeg * powerFrac) * PI / 180.0
        drawDialNeedle(powerCx, powerCy, powerRadius - 24f, powerRadius - 4f, needleRad, if (isRegen) FighterHUDTheme.HUD_EMERALD else FighterHUDTheme.HUD_CRIMSON, 3.2f, canvas)
    }

    drawText(if (isRegen) "动能回收" else "实时功率", powerCx, powerCy - 46f, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 12f, if (isRegen) FighterHUDTheme.HUD_EMERALD else FighterHUDTheme.HUD_LABEL_GRAY, FighterHUDRenderer.TextAlignment.CENTER, canvas)
    drawText(power?.toString() ?: "--", powerCx, powerCy - 24f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 34f, if (isRegen) FighterHUDTheme.HUD_EMERALD else FighterHUDTheme.HUD_WHITE, FighterHUDRenderer.TextAlignment.CENTER, canvas)
    drawText("W", powerCx, powerCy + 18f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 13f, FighterHUDTheme.HUD_SOFT_WHITE, FighterHUDRenderer.TextAlignment.CENTER, canvas)
    drawText("MAX ${state.maxPowerWatts.toInt()}W", powerCx, powerCy + 39f, FighterHUDTheme.FontStyle.MEDIUM_UI, 10.5f, FighterHUDTheme.HUD_LABEL_GRAY, FighterHUDRenderer.TextAlignment.CENTER, canvas)

    drawCentralGTSpeedDial(state, includePowerInCenter = false, canvas = canvas)

    drawKeyValuePair("极速", String.format(Locale.US, "%.0f", state.maxSpeedKmh), 24f, 280f, FighterHUDTheme.HUD_WHITE, FighterHUDRenderer.TextAlignment.LEFT, canvas)
    drawKeyValuePair("均速", String.format(Locale.US, "%.0f", state.avgSpeedKmh), 216f, 280f, FighterHUDTheme.HUD_WHITE, FighterHUDRenderer.TextAlignment.RIGHT, canvas)
    drawThinDivider(24f, 326f, 192f, canvas)
    drawInlineRow("里程", String.format(Locale.US, "%.1f km", state.tripDistanceKm), 24f, 192f, 336f, FighterHUDTheme.HUD_WHITE, canvas = canvas)
    drawThinDivider(24f, 368f, 192f, canvas)
    val headingInt = normalizedHeadingInt(state.headingDegrees)
    drawInlineRow("航向", "${state.compassCardinal} ${headingInt}°", 24f, 192f, 378f, FighterHUDTheme.HUD_SOFT_WHITE, canvas = canvas)

    drawGTRightAndFooter(state, canvas)
}

private fun FighterHUDRenderer.drawCentralGTSpeedDial(
    state: HUDRenderState,
    includePowerInCenter: Boolean,
    canvas: Canvas
) {
    val s = scratch
    val cx = 424f
    val cy = 240f
    val speedRadius = 182f
    drawMetallicBezel(cx, cy, speedRadius, canvas)

    val sStartDeg = 135f
    val sSweepDeg = 270f
    val speedFrac = (state.speedKmh / state.maxSpeedScale.kmh.toDouble()).toFloat().coerceIn(0f, 1f)

    // 红区扇形带
    val redStartDeg = sStartDeg + sSweepDeg * 0.80f
    val redSweepDeg = sSweepDeg * 0.20f
    val outerR = speedRadius - 10f
    val innerBandR = speedRadius - 66f
    s.path.reset()
    s.ovalF.set(cx - outerR, cy - outerR, cx + outerR, cy + outerR)
    s.path.arcTo(s.ovalF, redStartDeg, redSweepDeg, true)
    s.ovalF.set(cx - innerBandR, cy - innerBandR, cx + innerBandR, cy + innerBandR)
    s.path.arcTo(s.ovalF, redStartDeg + redSweepDeg, -redSweepDeg, false)
    s.path.close()
    s.fillPaint.shader = null
    s.fillPaint.clearShadowLayer()
    s.fillPaint.color = FighterHUDTheme.argb(0xD91A34, if (state.isRedline) 0.62f else 0.42f)
    canvas.drawPath(s.path, s.fillPaint)

    val majorCount = 8
    val totalTicks = majorCount * 5
    s.strokePaint.shader = null
    s.strokePaint.clearShadowLayer()
    s.strokePaint.pathEffect = null
    s.strokePaint.strokeCap = Paint.Cap.BUTT
    for (i in 0..totalTicks) {
        val t = i.toFloat() / totalTicks.toFloat()
        val angleRad = (sStartDeg + sSweepDeg * t) * PI / 180.0
        val isMajor = i % 5 == 0
        val innerR = outerR - if (isMajor) 18f else 9f
        s.strokePaint.color = when {
            t >= 0.80f -> FighterHUDTheme.HUD_CRIMSON
            isMajor -> FighterHUDTheme.HUD_WHITE
            else -> FighterHUDTheme.argb(0x6D7B8F)
        }
        s.strokePaint.strokeWidth = if (isMajor) 2.4f else 1.1f
        val cosA = cos(angleRad).toFloat()
        val sinA = sin(angleRad).toFloat()
        canvas.drawLine(cx + cosA * innerR, cy + sinA * innerR, cx + cosA * outerR, cy + sinA * outerR, s.strokePaint)

        if (isMajor) {
            val labelVal = (state.maxSpeedScale.kmh * t.toDouble()).roundToInt()
            val textR = speedRadius - 42f
            drawText(
                text = labelVal.toString(),
                x = cx + cosA * textR,
                y = cy + sinA * textR - 10f,
                style = FighterHUDTheme.FontStyle.BOLD_ITALIC_UI,
                size = 17f,
                color = FighterHUDTheme.HUD_SOFT_WHITE,
                alignment = FighterHUDRenderer.TextAlignment.CENTER,
                canvas = canvas
            )
        }
    }

    s.strokePaint.color = FighterHUDTheme.argb(0x4C5A6E, 0.7f)
    s.strokePaint.strokeWidth = 2.0f
    canvas.drawCircle(cx, cy, 94f, s.strokePaint)

    if (includePowerInCenter && state.powerWatts != null) {
        val p = state.powerWatts
        val isRegen = p < -20
        val frac = (abs(p.toDouble()) / max(500.0, if (isRegen) state.maxRegenWatts else state.maxPowerWatts)).toFloat().coerceIn(0f, 1f)
        val arcCol = when {
            isRegen -> FighterHUDTheme.HUD_EMERALD
            frac > 0.72f -> FighterHUDTheme.HUD_CRIMSON
            else -> FighterHUDTheme.HUD_CYAN
        }
        drawDialArc(cx, cy, 94f, 145f, 250f * frac, 4.5f, arcCol, glow = true, canvas = canvas)
    }

    val speedAngleRad = (sStartDeg + sSweepDeg * speedFrac) * PI / 180.0
    drawDialNeedle(cx, cy, 94f, speedRadius - 8f, speedAngleRad, FighterHUDTheme.HUD_CRIMSON, 4.0f, canvas)

    drawText(if (includePowerInCenter) "GT NAV" else "PURE GT", cx, cy - 68f, FighterHUDTheme.FontStyle.BOLD_ITALIC_UI, 12f, FighterHUDTheme.HUD_CRIMSON, FighterHUDRenderer.TextAlignment.CENTER, canvas)
    drawText("km/h", cx, cy - 50f, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 12f, FighterHUDTheme.HUD_SUBTEXT, FighterHUDRenderer.TextAlignment.CENTER, canvas)

    drawText(
        text = max(0, state.speedKmh.safeRoundToInt()).toString(),
        x = cx,
        y = cy - 38f,
        style = FighterHUDTheme.FontStyle.HEAVY_ITALIC_DISPLAY,
        size = 84f,
        color = if (state.isRedline) FighterHUDTheme.HUD_REDLINE_WHITE else FighterHUDTheme.HUD_WHITE,
        alignment = FighterHUDRenderer.TextAlignment.CENTER,
        canvas = canvas,
        shadowRadius = if (state.isRedline) 16f else 8f,
        shadowColor = if (state.isRedline) FighterHUDTheme.HUD_CRIMSON else FighterHUDTheme.argb(0xFFFFFF, 0.25f)
    )

    val gColor = when {
        state.longitudinalG < -0.05 -> FighterHUDTheme.HUD_CRIMSON
        state.longitudinalG > 0.05 -> FighterHUDTheme.HUD_CYAN
        else -> FighterHUDTheme.HUD_AMBER
    }
    drawText(formatAccelText(state), cx, cy + 56f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 13.5f, gColor, FighterHUDRenderer.TextAlignment.CENTER, canvas)
}

private fun FighterHUDRenderer.drawGTRightAndFooter(state: HUDRenderState, canvas: Canvas) {
    val s = scratch
    val rightX = 632f
    val rightW = 192f
    drawKeyValuePair("车电", state.socPercent?.let { "$it%" } ?: "--%", rightX, 280f, FighterHUDTheme.HUD_EMERALD, FighterHUDRenderer.TextAlignment.LEFT, canvas)
    drawKeyValuePair("电压", state.voltageVolts?.let { String.format(Locale.US, "%.1fV", it) } ?: "--V", rightX + rightW, 280f, FighterHUDTheme.HUD_SOFT_WHITE, FighterHUDRenderer.TextAlignment.RIGHT, canvas)
    drawThinDivider(rightX, 326f, rightW, canvas)
    drawInlineRow("续航", state.estimatedRangeKm?.let { String.format(Locale.US, "%.1f km", it) } ?: "-- km", rightX, rightW, 336f, FighterHUDTheme.HUD_HOT_POWER, canvas = canvas)
    drawThinDivider(rightX, 368f, rightW, canvas)
    drawInlineRow("峰值", "${state.peakPowerWatts} W", rightX, rightW, 378f, FighterHUDTheme.HUD_CRIMSON, canvas = canvas)

    s.fillPaint.shader = null
    s.fillPaint.clearShadowLayer()
    s.fillPaint.color = FighterHUDTheme.argb(0x0D131E)
    canvas.drawRect(0f, 434f, 848f, 480f, s.fillPaint)
    s.fillPaint.color = FighterHUDTheme.argb(0x52647C, 0.6f)
    canvas.drawRect(0f, 434f, 848f, 435.5f, s.fillPaint)

    s.fillPaint.color = if (state.bmsConnected) FighterHUDTheme.HUD_CRIMSON else FighterHUDTheme.HUD_AMBER
    canvas.drawOval(24f, 453f, 32f, 461f, s.fillPaint)
    drawText("${state.sourceBadge.label}遥测", 40f, 448f, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 13f, FighterHUDTheme.HUD_SOFT_WHITE, FighterHUDRenderer.TextAlignment.LEFT, canvas)
    drawText(formatTime(state.timestampMillis), 286f, 444f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 21f, FighterHUDTheme.HUD_WHITE, FighterHUDRenderer.TextAlignment.CENTER, canvas)
    drawInlineGBar(state.longitudinalG, 528f, 456f, 74f, canvas)
    drawText("量程 ${state.maxSpeedScale.kmh} km/h", 824f, 448f, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 13f, FighterHUDTheme.HUD_SUBTEXT, FighterHUDRenderer.TextAlignment.RIGHT, canvas)
}

// =========================================================================
// MARK: - 3. BMW M-SPORT NAV
// =========================================================================

internal fun FighterHUDRenderer.drawBMWMSportTheme(state: HUDRenderState, canvas: Canvas) {
    val s = scratch
    if (state.safeAreaMode == HUDSafeAreaMode.PHONE_STANDALONE) {
        drawRightStandaloneBMSPod(state, canvas)
    }

    // 顶部 M 三色斜标 + 时间 + 里程
    val mColors = intArrayOf(FighterHUDTheme.argb(0x00AEEF), FighterHUDTheme.argb(0x1E4AD8), FighterHUDTheme.argb(0xE61E3C))
    s.fillPaint.shader = null
    s.fillPaint.clearShadowLayer()
    for (idx in mColors.indices) {
        val x0 = 24f + idx * 13f
        s.path.reset()
        s.path.moveTo(x0 + 7f, 52f)
        s.path.lineTo(x0 + 16f, 52f)
        s.path.lineTo(x0 + 9f, 74f)
        s.path.lineTo(x0, 74f)
        s.path.close()
        s.fillPaint.color = mColors[idx]
        canvas.drawPath(s.path, s.fillPaint)
    }
    drawText(formatTime(state.timestampMillis), 76f, 52f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 20f, FighterHUDTheme.HUD_WHITE, FighterHUDRenderer.TextAlignment.LEFT, canvas)
    drawText("M-SPORT NAV", 342f, 56f, FighterHUDTheme.FontStyle.BOLD_ITALIC_UI, 13f, FighterHUDTheme.argb(0x00AEEF), FighterHUDRenderer.TextAlignment.CENTER, canvas)
    drawText(String.format(Locale.US, "里程 %.1f km", state.tripDistanceKm), 602f, 54f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 16f, FighterHUDTheme.HUD_SOFT_WHITE, FighterHUDRenderer.TextAlignment.RIGHT, canvas)

    s.fillPaint.color = FighterHUDTheme.argb(0x1E7AE8, 0.7f)
    canvas.drawRect(24f, 80f, 602f, 81.5f, s.fillPaint)

    if (state.shouldShowNavWindow) {
        drawThemedMiniMapViewport(
            state = state,
            rect = FighterHUDTheme.UNIFIED_NAV_OVERLAY_RECT,
            style = MiniMapStyle(
                accentColor = FighterHUDTheme.argb(0x00AEEF),
                borderColor = FighterHUDTheme.argb(0x1E6AE8, 0.72f),
                cornerRadius = 12f
            ),
            canvas = canvas
        )
    }

    val speedColor = if (state.isRedline) FighterHUDTheme.HUD_CRIMSON else FighterHUDTheme.HUD_WHITE
    drawText(
        text = max(0, state.speedKmh.safeRoundToInt()).toString(),
        x = 332f,
        y = 96f,
        style = FighterHUDTheme.FontStyle.HEAVY_ITALIC_DISPLAY,
        size = 122f,
        color = speedColor,
        alignment = FighterHUDRenderer.TextAlignment.CENTER,
        canvas = canvas,
        shadowRadius = if (state.isRedline) 18f else 8f,
        shadowColor = if (state.isRedline) FighterHUDTheme.HUD_CRIMSON else FighterHUDTheme.argb(0x00AEEF, 0.35f)
    )
    drawText("KM/H", 332f, 224f, FighterHUDTheme.FontStyle.BOLD_ITALIC_UI, 14f, FighterHUDTheme.HUD_SUBTEXT, FighterHUDRenderer.TextAlignment.CENTER, canvas)

    val power = state.powerWatts
    val isRegen = (power ?: 0) < -20
    drawText(if (isRegen) "动能回收" else "实时功率", 602f, 98f, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 12f, FighterHUDTheme.HUD_LABEL_GRAY, FighterHUDRenderer.TextAlignment.RIGHT, canvas)
    drawText(power?.let { "$it W" } ?: "-- W", 602f, 116f, FighterHUDTheme.FontStyle.HEAVY_ITALIC_DISPLAY, 30f, if (isRegen) FighterHUDTheme.HUD_EMERALD else FighterHUDTheme.HUD_WHITE, FighterHUDRenderer.TextAlignment.RIGHT, canvas)

    drawText("本次峰值", 602f, 158f, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 11.5f, FighterHUDTheme.HUD_LABEL_GRAY, FighterHUDRenderer.TextAlignment.RIGHT, canvas)
    drawText("${state.peakPowerWatts} W", 602f, 174f, FighterHUDTheme.FontStyle.BOLD_ITALIC_UI, 21f, FighterHUDTheme.HUD_AMBER, FighterHUDRenderer.TextAlignment.RIGHT, canvas)

    drawText("加速度", 602f, 210f, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 11.5f, FighterHUDTheme.HUD_LABEL_GRAY, FighterHUDRenderer.TextAlignment.RIGHT, canvas)
    drawText(formatAccelText(state), 602f, 226f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 17f, if (state.longitudinalG < -0.06) FighterHUDTheme.HUD_CRIMSON else FighterHUDTheme.argb(0x00AEEF), FighterHUDRenderer.TextAlignment.RIGHT, canvas)

    // 左下极速琥珀斜切胶囊
    s.path.reset()
    s.path.moveTo(24f, 298f)
    s.path.lineTo(256f, 298f)
    s.path.lineTo(272f, 326f)
    s.path.lineTo(24f, 326f)
    s.path.close()
    s.fillPaint.shader = null
    s.fillPaint.clearShadowLayer()
    s.fillPaint.color = FighterHUDTheme.HUD_AMBER
    canvas.drawPath(s.path, s.fillPaint)
    drawText(String.format(Locale.US, "极速 %.1f · 均速 %.1f", state.maxSpeedKmh, state.avgSpeedKmh), 34f, 304f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 14f, FighterHUDTheme.PURE_BLACK, FighterHUDRenderer.TextAlignment.LEFT, canvas)

    drawBMWRampPowerBar(state, canvas)

    // 右下车电方框
    s.rectF.set(742f, 348f, 824f, 412f)
    s.strokePaint.shader = null
    s.strokePaint.clearShadowLayer()
    s.strokePaint.pathEffect = null
    s.strokePaint.color = FighterHUDTheme.HUD_WHITE
    s.strokePaint.strokeWidth = 2.0f
    canvas.drawRoundRect(s.rectF, 8f, 8f, s.strokePaint)
    drawText("车电", 732f, 372f, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 13f, FighterHUDTheme.HUD_LABEL_GRAY, FighterHUDRenderer.TextAlignment.RIGHT, canvas)
    drawText(state.socPercent?.toString() ?: "--", 783f, 356f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 28f, FighterHUDTheme.HUD_WHITE, FighterHUDRenderer.TextAlignment.CENTER, canvas)
    drawText("%", 783f, 390f, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 12f, FighterHUDTheme.HUD_SUBTEXT, FighterHUDRenderer.TextAlignment.CENTER, canvas)

    s.fillPaint.color = FighterHUDTheme.argb(0x00AEEF, 0.45f)
    canvas.drawRect(24f, 432f, 824f, 433.5f, s.fillPaint)
    s.fillPaint.color = if (state.bmsConnected) FighterHUDTheme.HUD_CYAN else FighterHUDTheme.HUD_AMBER
    canvas.drawOval(24f, 451f, 32f, 459f, s.fillPaint)
    drawText(state.sourceBadge.label, 38f, 446f, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 13f, FighterHUDTheme.HUD_SOFT_WHITE, FighterHUDRenderer.TextAlignment.LEFT, canvas)
    val rangeStr = state.estimatedRangeKm?.let { String.format(Locale.US, "%.0f km", it) } ?: "-- km"
    val voltStr = state.voltageVolts?.let { String.format(Locale.US, "%.1fV", it) } ?: "--V"
    drawText("续航  $rangeStr", 240f, 444f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 15f, FighterHUDTheme.HUD_WHITE, FighterHUDRenderer.TextAlignment.LEFT, canvas)
    drawText("电压  $voltStr", 420f, 444f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 15f, FighterHUDTheme.HUD_SOFT_WHITE, FighterHUDRenderer.TextAlignment.LEFT, canvas)
    drawInlineGBar(state.longitudinalG, 678f, 454f, 62f, canvas)
    drawText(state.compassCardinal, 824f, 444f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 15f, FighterHUDTheme.HUD_WHITE, FighterHUDRenderer.TextAlignment.RIGHT, canvas)
}

private fun FighterHUDRenderer.drawBMWRampPowerBar(state: HUDRenderState, canvas: Canvas) {
    val s = scratch
    val power = state.powerWatts ?: 0
    val isRegen = power < -20
    val frac = if (isRegen) 0.0 else (power.toDouble() / max(500.0, state.maxPowerWatts)).coerceIn(0.0, 1.0)
    val regenFrac = if (isRegen) (abs(power.toDouble()) / max(200.0, state.maxRegenWatts)).coerceIn(0.0, 1.0) else 0.0

    s.path.reset()
    s.path.moveTo(24f, 348f)
    s.path.lineTo(56f, 348f)
    s.path.lineTo(72f, 404f)
    s.path.lineTo(40f, 404f)
    s.path.close()
    s.fillPaint.shader = null
    s.fillPaint.clearShadowLayer()
    s.fillPaint.color = if (regenFrac > 0.05) FighterHUDTheme.HUD_EMERALD else FighterHUDTheme.argb(0x202733)
    canvas.drawPath(s.path, s.fillPaint)
    drawText("回收", 48f, 410f, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 11f, if (regenFrac > 0.05) FighterHUDTheme.HUD_EMERALD else FighterHUDTheme.HUD_LABEL_GRAY, FighterHUDRenderer.TextAlignment.CENTER, canvas)

    fun rampTopY(t: Float): Float = when {
        t <= 0.36f -> 348f
        t <= 0.54f -> 348f - ((t - 0.36f) / 0.18f) * 72f
        else -> 276f
    }

    fun rampBotY(t: Float): Float = when {
        t <= 0.36f -> 404f
        t <= 0.54f -> 404f - ((t - 0.36f) / 0.18f) * 90f
        else -> 314f
    }

    val segs = 36
    for (i in 0 until segs) {
        val t0 = i.toFloat() / segs.toFloat()
        val t1 = min(1.0f, (i + 1).toFloat() / segs.toFloat() + 0.004f)
        val x0 = 74f + t0 * 748f
        val x1 = 74f + t1 * 748f
        s.path.reset()
        s.path.moveTo(x0, rampTopY(t0))
        s.path.lineTo(x1, rampTopY(t1))
        s.path.lineTo(x1 + 16f, rampBotY(t1))
        s.path.lineTo(x0 + 16f, rampBotY(t0))
        s.path.close()
        val isLit = t0.toDouble() < frac
        val isRed = t0 >= 0.80f
        s.fillPaint.color = if (isLit) {
            when {
                isRed -> FighterHUDTheme.HUD_CRIMSON
                t0 >= 0.55f -> FighterHUDTheme.HUD_ORANGE
                else -> FighterHUDTheme.HUD_AMBER
            }
        } else {
            if (isRed) FighterHUDTheme.argb(0x521521) else FighterHUDTheme.argb(0x232934)
        }
        canvas.drawPath(s.path, s.fillPaint)
    }
    s.fillPaint.color = FighterHUDTheme.HUD_CRIMSON
    canvas.drawRect(688f, 271f, 822f, 274.5f, s.fillPaint)
}

// =========================================================================
// MARK: - 4. DUCATI TRACK EVO
// =========================================================================

internal fun FighterHUDRenderer.drawDucatiTrackTheme(state: HUDRenderState, canvas: Canvas) {
    val s = scratch
    if (state.safeAreaMode == HUDSafeAreaMode.PHONE_STANDALONE) {
        drawRightStandaloneBMSPod(state, canvas)
    }

    // 碳纤斜纹底纹
    s.strokePaint.shader = null
    s.strokePaint.clearShadowLayer()
    s.strokePaint.pathEffect = null
    s.strokePaint.color = FighterHUDTheme.argb(0x131A26, 0.65f)
    s.strokePaint.strokeWidth = 1.0f
    var cx = -480
    while (cx < 900) {
        canvas.drawLine(cx.toFloat(), 48f, (cx + 420).toFloat(), 468f, s.strokePaint)
        cx += 22
    }

    drawMotoGPLedPowerStrip(state, 24f, 54f, 578f, canvas)

    if (state.shouldShowNavWindow) {
        drawThemedMiniMapViewport(
            state = state,
            rect = FighterHUDTheme.UNIFIED_NAV_OVERLAY_RECT,
            style = MiniMapStyle(
                accentColor = FighterHUDTheme.HUD_ORANGE,
                borderColor = FighterHUDTheme.argb(0xFF4524, 0.60f),
                cornerRadius = 12f
            ),
            canvas = canvas
        )
    }

    // 左下紧凑赛道 G-Force 遥测卡
    s.rectF.set(24f, 302f, 230f, 418f)
    s.fillPaint.shader = null
    s.fillPaint.clearShadowLayer()
    s.fillPaint.color = FighterHUDTheme.argb(0x090F1A, 0.94f)
    canvas.drawRoundRect(s.rectF, 12f, 12f, s.fillPaint)
    s.strokePaint.color = FighterHUDTheme.argb(0xFF4524, 0.35f)
    s.strokePaint.strokeWidth = 1.2f
    canvas.drawRoundRect(s.rectF, 12f, 12f, s.strokePaint)

    drawText("G-FORCE", 36f, 312f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 11f, FighterHUDTheme.HUD_LABEL_GRAY, FighterHUDRenderer.TextAlignment.LEFT, canvas)
    drawText(formatAccelText(state), 218f, 309f, FighterHUDTheme.FontStyle.BOLD_ITALIC_UI, 16f, if (state.longitudinalG < -0.05) FighterHUDTheme.HUD_CRIMSON else FighterHUDTheme.HUD_CYAN, FighterHUDRenderer.TextAlignment.RIGHT, canvas)
    drawInlineGBar(state.longitudinalG, 127f, 340f, 88f, canvas)
    drawInlineRow("极速", String.format(Locale.US, "%.1f km/h", state.maxSpeedKmh), 36f, 182f, 356f, FighterHUDTheme.HUD_AMBER, canvas = canvas)
    drawInlineRow("里程", String.format(Locale.US, "%.1f km", state.tripDistanceKm), 36f, 182f, 384f, FighterHUDTheme.HUD_WHITE, canvas = canvas)

    // 中央巨幅赛道车速 + MOTOR OUTPUT 功率卡
    val centerX = 426f
    drawText(
        text = max(0, state.speedKmh.safeRoundToInt()).toString(),
        x = centerX,
        y = 114f,
        style = FighterHUDTheme.FontStyle.HEAVY_ITALIC_DISPLAY,
        size = 144f,
        color = if (state.isRedline) FighterHUDTheme.HUD_CRIMSON else FighterHUDTheme.HUD_WHITE,
        alignment = FighterHUDRenderer.TextAlignment.CENTER,
        canvas = canvas,
        shadowRadius = 16f,
        shadowColor = if (state.isRedline) FighterHUDTheme.HUD_CRIMSON else FighterHUDTheme.argb(0xFF6B2B, 0.4f)
    )
    drawText("KM/H", centerX, 264f, FighterHUDTheme.FontStyle.BOLD_ITALIC_UI, 15f, FighterHUDTheme.HUD_SUBTEXT, FighterHUDRenderer.TextAlignment.CENTER, canvas)

    val power = state.powerWatts
    val isRegen = (power ?: 0) < -20
    s.rectF.set(268f, 302f, 584f, 418f)
    s.fillPaint.color = FighterHUDTheme.argb(0x0D1422, 0.94f)
    canvas.drawRoundRect(s.rectF, 14f, 14f, s.fillPaint)
    val barBase = if (isRegen) FighterHUDTheme.HUD_EMERALD else FighterHUDTheme.HUD_ORANGE
    s.strokePaint.color = FighterHUDTheme.withAlpha(barBase, 0.55f)
    s.strokePaint.strokeWidth = 1.5f
    canvas.drawRoundRect(s.rectF, 14f, 14f, s.strokePaint)

    drawText(if (isRegen) "REGEN POWER" else "MOTOR OUTPUT", centerX, 312f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 11.5f, barBase, FighterHUDRenderer.TextAlignment.CENTER, canvas)
    drawText(power?.let { "$it W" } ?: "-- W", centerX, 332f, FighterHUDTheme.FontStyle.HEAVY_ITALIC_DISPLAY, 46f, if (isRegen) FighterHUDTheme.HUD_EMERALD else FighterHUDTheme.HUD_WHITE, FighterHUDRenderer.TextAlignment.CENTER, canvas)
    drawText("PEAK ${state.peakPowerWatts} W", centerX, 390f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 13f, FighterHUDTheme.HUD_AMBER, FighterHUDRenderer.TextAlignment.CENTER, canvas)

    // 右下电池碳纤舱
    s.rectF.set(624f, 280f, 824f, 418f)
    s.fillPaint.color = FighterHUDTheme.argb(0x090F1A, 0.92f)
    canvas.drawRoundRect(s.rectF, 12f, 12f, s.fillPaint)
    s.strokePaint.color = FighterHUDTheme.argb(0x18E88A, 0.35f)
    s.strokePaint.strokeWidth = 1.2f
    canvas.drawRoundRect(s.rectF, 12f, 12f, s.strokePaint)

    drawText("BATTERY", 638f, 292f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 11f, FighterHUDTheme.HUD_LABEL_GRAY, FighterHUDRenderer.TextAlignment.LEFT, canvas)
    drawText(state.socPercent?.let { "$it%" } ?: "--%", 810f, 286f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 28f, FighterHUDTheme.HUD_EMERALD, FighterHUDRenderer.TextAlignment.RIGHT, canvas)
    drawInlineRow("续航", state.estimatedRangeKm?.let { String.format(Locale.US, "%.1f km", it) } ?: "-- km", 638f, 172f, 330f, FighterHUDTheme.HUD_WHITE, canvas = canvas)
    drawInlineRow("总压", state.voltageVolts?.let { String.format(Locale.US, "%.1f V", it) } ?: "-- V", 638f, 172f, 358f, FighterHUDTheme.HUD_SOFT_WHITE, canvas = canvas)
    drawInlineRow("MOS", state.mosTemperatureC?.let { String.format(Locale.US, "%.0f°C", it) } ?: "--°C", 638f, 172f, 386f, FighterHUDTheme.HUD_AMBER, canvas = canvas)

    s.fillPaint.color = FighterHUDTheme.HUD_CRIMSON
    canvas.drawRect(24f, 440f, 30f, 462f, s.fillPaint)
    drawText(
        text = "${state.sourceBadge.label} · 均速 ${String.format(Locale.US, "%.1f", state.avgSpeedKmh)} · ${state.compassCardinal} ${normalizedHeadingInt(state.headingDegrees)}°",
        x = 40f,
        y = 443f,
        style = FighterHUDTheme.FontStyle.BOLD_DISPLAY,
        size = 13.5f,
        color = FighterHUDTheme.HUD_SOFT_WHITE,
        alignment = FighterHUDRenderer.TextAlignment.LEFT,
        canvas = canvas
    )
    drawText(formatTime(state.timestampMillis), 824f, 440f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 20f, FighterHUDTheme.HUD_WHITE, FighterHUDRenderer.TextAlignment.RIGHT, canvas)
}

private fun FighterHUDRenderer.drawMotoGPLedPowerStrip(
    state: HUDRenderState,
    x: Float,
    y: Float,
    width: Float,
    canvas: Canvas
) {
    val s = scratch
    val power = state.powerWatts
    val isRegen = (power ?: 0) < -20
    val pFrac = if (power != null) {
        if (isRegen) (abs(power.toDouble()) / max(200.0, state.maxRegenWatts)).coerceIn(0.0, 1.0)
        else (max(0.0, power.toDouble()) / max(500.0, state.maxPowerWatts)).coerceIn(0.0, 1.0)
    } else 0.0

    val blocks = 22
    val gap = 4f
    val blockW = (width - (blocks - 1) * gap) / blocks.toFloat()

    s.fillPaint.shader = null
    for (i in 0 until blocks) {
        val t = (i + 1).toDouble() / blocks.toDouble()
        val bx = x + i * (blockW + gap)
        val bh = 16f + i * 0.45f
        val by = y + 28f - bh
        val isLit = t <= pFrac + 0.02
        val color = if (isLit) {
            when {
                isRegen -> FighterHUDTheme.HUD_EMERALD
                t >= 0.82 -> FighterHUDTheme.HUD_CRIMSON
                t >= 0.58 -> FighterHUDTheme.HUD_ORANGE
                t >= 0.35 -> FighterHUDTheme.HUD_AMBER
                else -> FighterHUDTheme.HUD_EMERALD
            }
        } else {
            if (t >= 0.82) FighterHUDTheme.argb(0x3D141F) else FighterHUDTheme.argb(0x1C2330)
        }
        s.fillPaint.clearShadowLayer()
        if (isLit) {
            s.fillPaint.color = FighterHUDTheme.withAlpha(color, 0.28f)
            s.rectF.set(bx - 1.2f, by - 1.2f, bx + blockW + 1.2f, by + bh + 1.2f)
            canvas.drawRoundRect(s.rectF, 3.5f, 3.5f, s.fillPaint)
        }
        s.fillPaint.color = color
        s.rectF.set(bx, by, bx + blockW, by + bh)
        canvas.drawRoundRect(s.rectF, 2.5f, 2.5f, s.fillPaint)
    }
    s.fillPaint.clearShadowLayer()
}

// =========================================================================
// MARK: - 5. KINETIK NAV
// =========================================================================

internal fun FighterHUDRenderer.drawKinetikRedTheme(state: HUDRenderState, canvas: Canvas) {
    val s = scratch
    if (state.safeAreaMode == HUDSafeAreaMode.PHONE_STANDALONE) {
        drawRightStandaloneBMSPod(state, canvas)
    }

    s.auxPath.reset()
    s.auxPath.moveTo(24f, 52f)
    s.auxPath.lineTo(598f, 52f)
    s.auxPath.lineTo(610f, 64f)
    s.auxPath.lineTo(610f, 278f)
    s.auxPath.lineTo(824f, 278f)
    s.auxPath.lineTo(834f, 288f)
    s.auxPath.lineTo(834f, 458f)
    s.auxPath.lineTo(824f, 468f)
    s.auxPath.lineTo(24f, 468f)
    s.auxPath.lineTo(14f, 458f)
    s.auxPath.lineTo(14f, 62f)
    s.auxPath.close()

    canvas.save()
    canvas.clipPath(s.auxPath)
    s.fillPaint.shader = null
    s.fillPaint.clearShadowLayer()
    s.fillPaint.color = FighterHUDTheme.argb(0x07080C)
    canvas.drawRect(14f, 52f, 834f, 468f, s.fillPaint)

    s.strokePaint.shader = null
    s.strokePaint.clearShadowLayer()
    s.strokePaint.pathEffect = null
    s.strokePaint.color = FighterHUDTheme.argb(0x181C26, 0.7f)
    s.strokePaint.strokeWidth = 0.8f
    var gx = 24
    while (gx < 834) {
        canvas.drawLine(gx.toFloat(), 52f, gx.toFloat(), 468f, s.strokePaint)
        gx += 28
    }
    var gy = 52
    while (gy < 468) {
        canvas.drawLine(14f, gy.toFloat(), 834f, gy.toFloat(), s.strokePaint)
        gy += 28
    }
    canvas.restore()

    s.strokePaint.color = FighterHUDTheme.argb(0x3B4252, 0.8f)
    s.strokePaint.strokeWidth = 1.5f
    canvas.drawPath(s.auxPath, s.strokePaint)

    s.fillPaint.color = if (state.bmsConnected) FighterHUDTheme.HUD_WHITE else FighterHUDTheme.HUD_AMBER
    canvas.drawOval(36f, 68f, 44f, 76f, s.fillPaint)
    drawText(state.sourceBadge.label, 50f, 64f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 12f, FighterHUDTheme.HUD_SOFT_WHITE, FighterHUDRenderer.TextAlignment.LEFT, canvas)
    drawText("K I N E T I K •", 428f, 64f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 14f, FighterHUDTheme.HUD_CRIMSON, FighterHUDRenderer.TextAlignment.CENTER, canvas)

    if (state.shouldShowNavWindow) {
        drawThemedMiniMapViewport(
            state = state,
            rect = FighterHUDTheme.UNIFIED_NAV_OVERLAY_RECT,
            style = MiniMapStyle(
                accentColor = FighterHUDTheme.HUD_CRIMSON,
                borderColor = FighterHUDTheme.argb(0xFF2452, 0.65f),
                cornerRadius = 10f
            ),
            canvas = canvas
        )
    }

    drawInlineRow("极速 / 均速", String.format(Locale.US, "%.0f / %.0f", state.maxSpeedKmh, state.avgSpeedKmh), 36f, 202f, 298f, FighterHUDTheme.HUD_WHITE, canvas = canvas)
    val voltSuffix = state.voltageVolts?.let { String.format(Locale.US, "%.1fV", it) } ?: "--V"
    drawInlineRow("里程 / 电压", String.format(Locale.US, "%.1fkm · %s", state.tripDistanceKm, voltSuffix), 36f, 202f, 326f, FighterHUDTheme.HUD_SOFT_WHITE, canvas = canvas)

    // 中右 240° 开放大功率弧环
    val arcCx = 432f
    val arcCy = 222f
    val arcR = 122f
    val pStartDeg = 180f
    val pSweepDeg = 215f
    val regenStartDeg = 180f
    val regenSpanDeg = 38f

    drawDialArc(arcCx, arcCy, arcR, pStartDeg, pSweepDeg, 14f, FighterHUDTheme.argb(0x232630), canvas = canvas)
    drawDialArc(arcCx, arcCy, arcR, regenStartDeg - regenSpanDeg, regenSpanDeg, 14f, FighterHUDTheme.argb(0x112B22), canvas = canvas)

    val power = state.powerWatts
    val isRegen = (power ?: 0) < -20
    val pFrac = if (power != null && !isRegen) (power.toDouble() / max(500.0, state.maxPowerWatts)).coerceIn(0.0, 1.0) else 0.0
    val rFrac = if (power != null && isRegen) (abs(power.toDouble()) / max(200.0, state.maxRegenWatts)).coerceIn(0.0, 1.0) else 0.0

    if (pFrac > 0.01) {
        drawDialArc(arcCx, arcCy, arcR, pStartDeg, pSweepDeg * pFrac.toFloat(), 14f, if (pFrac > 0.72) FighterHUDTheme.HUD_CRIMSON else FighterHUDTheme.HUD_WHITE, glow = true, canvas = canvas)
    }
    if (rFrac > 0.02) {
        val sweep = regenSpanDeg * rFrac.toFloat()
        drawDialArc(arcCx, arcCy, arcR, regenStartDeg - sweep, sweep, 14f, FighterHUDTheme.HUD_EMERALD, glow = true, canvas = canvas)
    }

    drawText(max(0, state.speedKmh.safeRoundToInt()).toString(), arcCx, 150f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 92f, if (state.isRedline) FighterHUDTheme.HUD_CRIMSON else FighterHUDTheme.HUD_WHITE, FighterHUDRenderer.TextAlignment.CENTER, canvas)
    drawText("km/h  ·  ${formatAccelText(state)}", arcCx, 252f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 13f, if (state.longitudinalG < -0.05) FighterHUDTheme.HUD_CRIMSON else FighterHUDTheme.HUD_SUBTEXT, FighterHUDRenderer.TextAlignment.CENTER, canvas)
    drawText(power?.let { "$it W" } ?: "-- W", arcCx, 278f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 28f, if (isRegen) FighterHUDTheme.HUD_EMERALD else FighterHUDTheme.HUD_WHITE, FighterHUDRenderer.TextAlignment.CENTER, canvas)
    drawText(if (isRegen) "动能回收" else "实时功率", arcCx, 312f, FighterHUDTheme.FontStyle.MEDIUM_UI, 11.5f, FighterHUDTheme.HUD_LABEL_GRAY, FighterHUDRenderer.TextAlignment.CENTER, canvas)

    // 底部双全宽能量条
    val barW = 544f
    s.fillPaint.shader = null
    s.fillPaint.clearShadowLayer()
    drawInlineRow("车电", state.socPercent?.let { "$it%" } ?: "--%", 36f, barW, 366f, FighterHUDTheme.HUD_WHITE, canvas = canvas)
    s.fillPaint.color = FighterHUDTheme.argb(0x232732)
    canvas.drawRect(36f, 392f, 36f + barW, 399f, s.fillPaint)
    s.fillPaint.color = FighterHUDTheme.HUD_WHITE
    val socRatio = (state.socPercent ?: 0).coerceIn(0, 100) / 100f
    canvas.drawRect(36f, 392f, 36f + barW * socRatio, 399f, s.fillPaint)

    drawInlineRow("续航", state.estimatedRangeKm?.let { String.format(Locale.US, "%.1f km", it) } ?: "-- km", 36f, barW, 414f, FighterHUDTheme.HUD_CRIMSON, canvas = canvas)
    s.fillPaint.color = FighterHUDTheme.argb(0x232732)
    canvas.drawRect(36f, 440f, 36f + barW, 447f, s.fillPaint)
    s.fillPaint.color = FighterHUDTheme.HUD_CRIMSON
    val rangeRatio = ((state.estimatedRangeKm ?: 0.0) / 80.0).toFloat().coerceIn(0f, 1f)
    canvas.drawRect(36f, 440f, 36f + barW * rangeRatio, 447f, s.fillPaint)

    // 右下信息舱
    s.strokePaint.color = FighterHUDTheme.argb(0x2F3545)
    s.strokePaint.strokeWidth = 1.2f
    canvas.drawLine(610f, 280f, 610f, 466f, s.strokePaint)
    drawText(formatTime(state.timestampMillis), 628f, 294f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 36f, FighterHUDTheme.HUD_WHITE, FighterHUDRenderer.TextAlignment.LEFT, canvas)
    drawText("当前时间", 628f, 336f, FighterHUDTheme.FontStyle.MEDIUM_UI, 11.5f, FighterHUDTheme.HUD_LABEL_GRAY, FighterHUDRenderer.TextAlignment.LEFT, canvas)
    drawText("${state.peakPowerWatts} W", 628f, 362f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 28f, FighterHUDTheme.HUD_CRIMSON, FighterHUDRenderer.TextAlignment.LEFT, canvas)
    drawText("峰值功率", 628f, 396f, FighterHUDTheme.FontStyle.MEDIUM_UI, 11.5f, FighterHUDTheme.HUD_CRIMSON, FighterHUDRenderer.TextAlignment.LEFT, canvas)
    drawInlineGBar(state.longitudinalG, 722f, 434f, 92f, canvas)
}

// =========================================================================
// MARK: - 6. DAYLIGHT PRO
// =========================================================================

internal fun FighterHUDRenderer.drawDaylightProTheme(state: HUDRenderState, canvas: Canvas) {
    val s = scratch
    s.fillPaint.shader = null
    s.fillPaint.clearShadowLayer()
    s.fillPaint.color = FighterHUDTheme.argb(0xEEF2F7)
    canvas.drawRect(0f, 44f, 848f, 480f, s.fillPaint)

    val darkInk = FighterHUDTheme.argb(0x0E1726)
    val mutedInk = FighterHUDTheme.argb(0x52657D)
    val brightBlue = FighterHUDTheme.argb(0x0A66FF)
    val cardWhite = FighterHUDTheme.HUD_WHITE
    val cardBorder = FighterHUDTheme.argb(0xD3DCE8)

    fun drawLightCard(left: Float, top: Float, width: Float, height: Float) {
        s.rectF.set(left, top, left + width, top + height)
        s.fillPaint.shader = null
        s.fillPaint.clearShadowLayer()
        s.fillPaint.color = cardWhite
        canvas.drawRoundRect(s.rectF, 16f, 16f, s.fillPaint)
        s.strokePaint.shader = null
        s.strokePaint.clearShadowLayer()
        s.strokePaint.pathEffect = null
        s.strokePaint.color = cardBorder
        s.strokePaint.strokeWidth = 1.2f
        canvas.drawRoundRect(s.rectF, 16f, 16f, s.strokePaint)
    }

    if (state.shouldShowNavWindow) {
        drawThemedMiniMapViewport(
            state = state,
            rect = FighterHUDTheme.UNIFIED_NAV_OVERLAY_RECT,
            style = MiniMapStyle(
                accentColor = brightBlue,
                borderColor = cardBorder,
                isLight = true,
                cornerRadius = 16f
            ),
            canvas = canvas
        )
    }

    // 左下电池卡
    drawLightCard(18f, 266f, 200f, 116f)
    s.fillPaint.color = FighterHUDTheme.argb(0x10B981)
    canvas.drawRect(32f, 280f, 36f, 296f, s.fillPaint)
    drawText("电池状态", 42f, 280f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 13.5f, mutedInk, FighterHUDRenderer.TextAlignment.LEFT, canvas)
    drawText(state.socPercent?.let { "$it%" } ?: "--%", 118f, 308f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 36f, FighterHUDTheme.argb(0x059669), FighterHUDRenderer.TextAlignment.CENTER, canvas)
    val voltStr = state.voltageVolts?.let { String.format(Locale.US, "%.1fV", it) } ?: "--V"
    val rangeStr = state.estimatedRangeKm?.let { String.format(Locale.US, "续航 %.0fkm", it) } ?: "续航 --"
    drawText("$voltStr · $rangeStr", 118f, 356f, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 12f, mutedInk, FighterHUDRenderer.TextAlignment.CENTER, canvas)

    // 中央超大黑字车速主卡
    val cLeft = 230f
    val cTop = 54f
    val cW = 376f
    val cH = 328f
    val cMidX = cLeft + cW * 0.5f
    drawLightCard(cLeft, cTop, cW, cH)

    val pillLeft = cMidX - 122f
    val pillTop = cTop + 18f
    val pillRight = cMidX + 122f
    val pillBottom = pillTop + 30f
    s.rectF.set(pillLeft, pillTop, pillRight, pillBottom)
    s.fillPaint.color = FighterHUDTheme.argb(0xF1F5FA)
    canvas.drawRoundRect(s.rectF, 15f, 15f, s.fillPaint)
    s.fillPaint.color = if (state.bmsConnected) FighterHUDTheme.argb(0x10B981) else FighterHUDTheme.HUD_AMBER
    canvas.drawOval(pillLeft + 14f, pillTop + 11f, pillLeft + 22f, pillTop + 19f, s.fillPaint)
    drawText("${state.sourceBadge.label}实时", pillLeft + 28f, pillTop + 7f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 13f, darkInk, FighterHUDRenderer.TextAlignment.LEFT, canvas)
    drawText(String.format(Locale.US, "里程 %.1f km", state.tripDistanceKm), pillRight - 14f, pillTop + 7f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 12.5f, mutedInk, FighterHUDRenderer.TextAlignment.RIGHT, canvas)

    drawText(max(0, state.speedKmh.safeRoundToInt()).toString(), cMidX, cTop + 64f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 148f, if (state.isRedline) FighterHUDTheme.argb(0xDC2626) else darkInk, FighterHUDRenderer.TextAlignment.CENTER, canvas)
    drawText("KM/H", cMidX, cTop + 230f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 22f, if (state.isRedline) FighterHUDTheme.argb(0xDC2626) else brightBlue, FighterHUDRenderer.TextAlignment.CENTER, canvas)

    val sBarLeft = cLeft + 24f
    val sBarTop = cTop + 276f
    val sBarW = cW - 48f
    val sBarH = 18f
    s.rectF.set(sBarLeft, sBarTop, sBarLeft + sBarW, sBarTop + sBarH)
    s.fillPaint.color = FighterHUDTheme.argb(0xE2E8F0)
    canvas.drawRoundRect(s.rectF, 9f, 9f, s.fillPaint)
    val sFrac = (state.speedKmh / state.maxSpeedScale.kmh.toDouble()).toFloat().coerceIn(0f, 1f)
    if (sFrac > 0.02f) {
        s.rectF.set(sBarLeft, sBarTop, sBarLeft + max(18f, sBarW * sFrac), sBarTop + sBarH)
        s.fillPaint.color = if (state.isRedline) FighterHUDTheme.argb(0xEF4444) else brightBlue
        canvas.drawRoundRect(s.rectF, 9f, 9f, s.fillPaint)
    }
    drawText("0", sBarLeft, sBarTop + sBarH + 6f, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 12f, mutedInk, FighterHUDRenderer.TextAlignment.LEFT, canvas)
    drawText((state.maxSpeedScale.kmh / 2).toString(), sBarLeft + sBarW * 0.5f, sBarTop + sBarH + 6f, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 12f, mutedInk, FighterHUDRenderer.TextAlignment.CENTER, canvas)
    drawText(state.maxSpeedScale.kmh.toString(), sBarLeft + sBarW, sBarTop + sBarH + 6f, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 12f, mutedInk, FighterHUDRenderer.TextAlignment.RIGHT, canvas)

    // 右下功率与极速卡
    val rbLeft = 618f
    val rbTop = 280f
    val rbW = 212f
    val rbH = 102f
    val rbRight = rbLeft + rbW
    val rbBottom = rbTop + rbH
    drawLightCard(rbLeft, rbTop, rbW, rbH)
    drawText("极速", rbLeft + 14f, rbTop + 12f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 13f, mutedInk, FighterHUDRenderer.TextAlignment.LEFT, canvas)
    drawText(String.format(Locale.US, "%.1f km/h", state.maxSpeedKmh), rbRight - 14f, rbTop + 10f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 16f, FighterHUDTheme.argb(0xEA580C), FighterHUDRenderer.TextAlignment.RIGHT, canvas)

    val p = state.powerWatts
    val isRegen = (p ?: 0) < -20
    drawText(if (isRegen) "回收" else "功率", rbLeft + 14f, rbTop + 40f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 13.5f, if (isRegen) FighterHUDTheme.argb(0x059669) else FighterHUDTheme.argb(0xD97706), FighterHUDRenderer.TextAlignment.LEFT, canvas)
    drawText(p?.let { "$it W" } ?: "-- W", rbRight - 14f, rbTop + 36f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 22f, darkInk, FighterHUDRenderer.TextAlignment.RIGHT, canvas)

    val pFrac = if (p != null) (abs(p.toDouble()) / max(500.0, if (isRegen) state.maxRegenWatts else state.maxPowerWatts)).coerceIn(0.0, 1.0) else 0.0
    for (i in 0 until 12) {
        val bx = rbLeft + 14f + i * 15.4f
        val lit = (i + 1).toDouble() / 12.0 <= pFrac + 0.04
        val col = when {
            !lit -> FighterHUDTheme.argb(0xE2E8F0)
            isRegen -> FighterHUDTheme.argb(0x10B981)
            i >= 9 -> FighterHUDTheme.argb(0xEF4444)
            i >= 6 -> FighterHUDTheme.argb(0xF59E0B)
            else -> brightBlue
        }
        s.rectF.set(bx, rbBottom - 22f, bx + 11.5f, rbBottom - 10f)
        s.fillPaint.color = col
        canvas.drawRoundRect(s.rectF, 2.5f, 2.5f, s.fillPaint)
    }

    if (state.safeAreaMode == HUDSafeAreaMode.PHONE_STANDALONE) {
        val rtLeft = 618f
        val rtTop = 54f
        drawLightCard(rtLeft, rtTop, 212f, 214f)
        drawText("YYBMS 电池遥测", rtLeft + 14f, rtTop + 14f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 14f, brightBlue, FighterHUDRenderer.TextAlignment.LEFT, canvas)
        drawInlineRow("电流", state.currentAmps?.let { String.format(Locale.US, "%+.1f A", it) } ?: "-- A", rtLeft + 14f, 184f, rtTop + 52f, darkInk, mutedInk, canvas)
        drawInlineRow("峰值", "${state.peakPowerWatts} W", rtLeft + 14f, 184f, rtTop + 88f, FighterHUDTheme.argb(0xEA580C), mutedInk, canvas)
        drawInlineRow("MOS", state.mosTemperatureC?.let { String.format(Locale.US, "%.0f°C", it) } ?: "--°C", rtLeft + 14f, 184f, rtTop + 124f, darkInk, mutedInk, canvas)
        drawInlineRow("压差", state.cellDeltaVolts?.let { String.format(Locale.US, "%.0f mV", it * 1000.0) } ?: "-- mV", rtLeft + 14f, 184f, rtTop + 160f, FighterHUDTheme.argb(0x059669), mutedInk, canvas)
    }

    // 底部全宽胶囊
    val fLeft = 18f
    val fTop = 396f
    val fW = 812f
    val fH = 68f
    val fMidY = fTop + fH * 0.5f
    drawLightCard(fLeft, fTop, fW, fH)
    drawText(String.format(Locale.US, "均速 %.1f km/h  ·  峰值 %dW", state.avgSpeedKmh, state.peakPowerWatts), fLeft + 20f, fMidY - 9f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 15f, darkInk, FighterHUDRenderer.TextAlignment.LEFT, canvas)

    drawText("BRK", 416f, fMidY - 7f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 12f, if (state.longitudinalG < -0.05) FighterHUDTheme.argb(0xDC2626) else mutedInk, FighterHUDRenderer.TextAlignment.RIGHT, canvas)
    val railLeft = 428f
    val railTop = fMidY - 7f
    val railW = 168f
    val railH = 14f
    val railMidX = railLeft + railW * 0.5f
    s.rectF.set(railLeft, railTop, railLeft + railW, railTop + railH)
    s.fillPaint.color = FighterHUDTheme.argb(0xE2E8F0)
    canvas.drawRoundRect(s.rectF, 7f, 7f, s.fillPaint)
    val gNorm = (state.longitudinalG / 0.65).toFloat().coerceIn(-1f, 1f)
    if (abs(gNorm) > 0.02f) {
        val w = abs(gNorm) * 84f
        if (gNorm > 0f) {
            s.rectF.set(railMidX, railTop, railMidX + w, railTop + railH)
        } else {
            s.rectF.set(railMidX - w, railTop, railMidX, railTop + railH)
        }
        s.fillPaint.color = if (gNorm > 0f) FighterHUDTheme.argb(0x10B981) else FighterHUDTheme.argb(0xEF4444)
        canvas.drawRoundRect(s.rectF, 7f, 7f, s.fillPaint)
    }
    s.fillPaint.color = mutedInk
    canvas.drawRect(railMidX - 1f, railTop - 3f, railMidX + 1f, railTop + railH + 3f, s.fillPaint)
    drawText("ACC  ${formatAccelText(state)}", 606f, fMidY - 7f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 12.5f, darkInk, FighterHUDRenderer.TextAlignment.LEFT, canvas)
    drawText(formatTime(state.timestampMillis), fLeft + fW - 20f, fMidY - 10f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 18f, darkInk, FighterHUDRenderer.TextAlignment.RIGHT, canvas)
}

// =========================================================================
// MARK: - 7. SCUDERIA YELLOW
// =========================================================================

internal fun FighterHUDRenderer.drawScuderiaYellowTheme(state: HUDRenderState, canvas: Canvas) {
    val s = scratch
    if (state.safeAreaMode == HUDSafeAreaMode.PHONE_STANDALONE) {
        drawRightStandaloneBMSPod(state, canvas)
    }

    // 细碳纤底纹
    s.strokePaint.shader = null
    s.strokePaint.clearShadowLayer()
    s.strokePaint.pathEffect = null
    s.strokePaint.color = FighterHUDTheme.argb(0x151518, 0.9f)
    s.strokePaint.strokeWidth = 1.2f
    var cx = -480
    while (cx < 900) {
        canvas.drawLine(cx.toFloat(), 46f, (cx + 420).toFloat(), 472f, s.strokePaint)
        cx += 16
    }

    val giallo = FighterHUDTheme.argb(0xFFCC00)
    val gialloDeep = FighterHUDTheme.argb(0xD9A200)
    val rosso = FighterHUDTheme.argb(0xE10600)
    val inkBlack = FighterHUDTheme.argb(0x0A0A0D)

    val dialCx = 424f
    val dialCy = 244f
    val dialR = 180f

    canvas.save()
    s.clipPath.reset()
    s.clipPath.addCircle(dialCx, dialCy, dialR, Path.Direction.CW)
    canvas.clipPath(s.clipPath)
    s.fillPaint.clearShadowLayer()
    s.fillPaint.shader = RadialGradient(
        dialCx, dialCy - 40f, dialR,
        intArrayOf(giallo, giallo, gialloDeep),
        floatArrayOf(0f, 10f / dialR, 1f),
        Shader.TileMode.CLAMP
    )
    canvas.drawCircle(dialCx, dialCy, dialR, s.fillPaint)
    s.fillPaint.shader = null
    canvas.restore()

    s.strokePaint.color = FighterHUDTheme.argb(0x707884)
    s.strokePaint.strokeWidth = 5.0f
    canvas.drawCircle(dialCx, dialCy, dialR, s.strokePaint)

    val startDeg = 135f
    val sweepDeg = 270f
    drawDialArc(dialCx, dialCy, dialR - 14f, startDeg + sweepDeg * 0.80f, sweepDeg * 0.20f, 16f, rosso, canvas = canvas)

    val majors = 6
    val total = majors * 5
    s.strokePaint.strokeCap = Paint.Cap.BUTT
    for (i in 0..total) {
        val t = i.toFloat() / total.toFloat()
        val angRad = (startDeg + sweepDeg * t) * PI / 180.0
        val isMajor = i % 5 == 0
        val outer = dialR - 8f
        val inner = outer - if (isMajor) 20f else 10f
        val cosA = cos(angRad).toFloat()
        val sinA = sin(angRad).toFloat()
        s.strokePaint.color = if (t >= 0.80f) FighterHUDTheme.HUD_WHITE else inkBlack
        s.strokePaint.strokeWidth = if (isMajor) 3.0f else 1.4f
        canvas.drawLine(dialCx + cosA * inner, dialCy + sinA * inner, dialCx + cosA * outer, dialCy + sinA * outer, s.strokePaint)

        if (isMajor) {
            val kw = (state.maxPowerWatts / 1000.0) * t.toDouble()
            val label = String.format(Locale.US, "%.1f", kw).removeSuffix(".0")
            val textR = dialR - 44f
            drawText(label, dialCx + cosA * textR, dialCy + sinA * textR - 11f, FighterHUDTheme.FontStyle.BOLD_ITALIC_UI, 18f, inkBlack, FighterHUDRenderer.TextAlignment.CENTER, canvas)
        }
    }

    drawText("SCUDERIA", dialCx, dialCy - 94f, FighterHUDTheme.FontStyle.BOLD_ITALIC_UI, 12.5f, rosso, FighterHUDRenderer.TextAlignment.CENTER, canvas)
    drawText("POWER kW", dialCx, dialCy - 77f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 10f, inkBlack, FighterHUDRenderer.TextAlignment.CENTER, canvas)

    // 内嵌纯黑赛道液晶车速窗
    val lcdTop = dialCy - 54f
    val lcdBottom = lcdTop + 118f
    s.rectF.set(dialCx - 84f, lcdTop, dialCx + 84f, lcdBottom)
    s.fillPaint.shader = null
    s.fillPaint.clearShadowLayer()
    s.fillPaint.color = inkBlack
    canvas.drawRoundRect(s.rectF, 16f, 16f, s.fillPaint)
    s.strokePaint.color = rosso
    s.strokePaint.strokeWidth = 2.0f
    canvas.drawRoundRect(s.rectF, 16f, 16f, s.strokePaint)

    drawText(max(0, state.speedKmh.safeRoundToInt()).toString(), dialCx, lcdTop + 4f, FighterHUDTheme.FontStyle.HEAVY_ITALIC_DISPLAY, 80f, if (state.isRedline) rosso else FighterHUDTheme.HUD_WHITE, FighterHUDRenderer.TextAlignment.CENTER, canvas)
    drawText("KM/H", dialCx, lcdBottom - 22f, FighterHUDTheme.FontStyle.BOLD_ITALIC_UI, 12.5f, giallo, FighterHUDRenderer.TextAlignment.CENTER, canvas)

    val power = state.powerWatts
    val isRegen = (power ?: 0) < -20
    drawText(power?.let { "$it W" } ?: "-- W", dialCx, dialCy + 84f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 22f, if (isRegen) FighterHUDTheme.argb(0x047857) else inkBlack, FighterHUDRenderer.TextAlignment.CENTER, canvas)

    val pFrac = if (power != null && !isRegen) (power.toDouble() / max(500.0, state.maxPowerWatts)).toFloat().coerceIn(0f, 1f) else 0f
    val needleRad = (startDeg + sweepDeg * pFrac) * PI / 180.0
    drawDialNeedle(dialCx, dialCy, 114f, dialR - 8f, needleRad, if (isRegen) FighterHUDTheme.HUD_EMERALD else rosso, 5.5f, canvas)

    // 左侧赛道遥测舱
    s.rectF.set(20f, 66f, 224f, 422f)
    s.fillPaint.color = FighterHUDTheme.argb(0x0C0D12, 0.94f)
    canvas.drawRoundRect(s.rectF, 14f, 14f, s.fillPaint)
    s.strokePaint.color = FighterHUDTheme.withAlpha(giallo, 0.45f)
    s.strokePaint.strokeWidth = 1.4f
    canvas.drawRoundRect(s.rectF, 14f, 14f, s.strokePaint)

    s.fillPaint.color = FighterHUDTheme.argb(0x009246); canvas.drawRect(34f, 80f, 92f, 83.5f, s.fillPaint)
    s.fillPaint.color = FighterHUDTheme.HUD_WHITE; canvas.drawRect(92f, 80f, 150f, 83.5f, s.fillPaint)
    s.fillPaint.color = rosso; canvas.drawRect(150f, 80f, 208f, 83.5f, s.fillPaint)

    drawText("RACE TELEMETRY", 34f, 94f, FighterHUDTheme.FontStyle.BOLD_ITALIC_UI, 12.5f, giallo, FighterHUDRenderer.TextAlignment.LEFT, canvas)
    drawText("G-FORCE", 34f, 124f, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 11f, FighterHUDTheme.HUD_LABEL_GRAY, FighterHUDRenderer.TextAlignment.LEFT, canvas)
    drawText(formatAccelText(state), 208f, 120f, FighterHUDTheme.FontStyle.HEAVY_ITALIC_DISPLAY, 22f, if (state.longitudinalG < -0.05) rosso else giallo, FighterHUDRenderer.TextAlignment.RIGHT, canvas)
    drawInlineGBar(state.longitudinalG, 122f, 162f, 86f, canvas)

    drawThinDivider(34f, 184f, 174f, canvas)
    drawInlineRow("峰值功率", "${state.peakPowerWatts} W", 34f, 174f, 200f, rosso, canvas = canvas)
    drawInlineRow("本次极速", String.format(Locale.US, "%.1f km/h", state.maxSpeedKmh), 34f, 174f, 238f, giallo, canvas = canvas)
    drawInlineRow("平均车速", String.format(Locale.US, "%.1f km/h", state.avgSpeedKmh), 34f, 174f, 276f, FighterHUDTheme.HUD_WHITE, canvas = canvas)
    drawInlineRow("本次里程", String.format(Locale.US, "%.1f km", state.tripDistanceKm), 34f, 174f, 314f, FighterHUDTheme.HUD_WHITE, canvas = canvas)
    drawInlineRow("当前航向", "${state.compassCardinal} ${normalizedHeadingInt(state.headingDegrees)}°", 34f, 174f, 352f, FighterHUDTheme.HUD_SOFT_WHITE, canvas = canvas)
    drawText("● ${state.sourceBadge.label}直连", 34f, 392f, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 12f, FighterHUDTheme.HUD_EMERALD, FighterHUDRenderer.TextAlignment.LEFT, canvas)

    // 右下电池与温度遥测舱
    s.rectF.set(624f, 280f, 828f, 422f)
    s.fillPaint.color = FighterHUDTheme.argb(0x0C0D12, 0.94f)
    canvas.drawRoundRect(s.rectF, 14f, 14f, s.fillPaint)
    s.strokePaint.color = FighterHUDTheme.withAlpha(rosso, 0.45f)
    s.strokePaint.strokeWidth = 1.4f
    canvas.drawRoundRect(s.rectF, 14f, 14f, s.strokePaint)

    drawText("BATTERY", 638f, 294f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 11.5f, FighterHUDTheme.HUD_LABEL_GRAY, FighterHUDRenderer.TextAlignment.LEFT, canvas)
    drawText(state.socPercent?.let { "$it%" } ?: "--%", 814f, 286f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 30f, giallo, FighterHUDRenderer.TextAlignment.RIGHT, canvas)
    drawInlineRow("续航", state.estimatedRangeKm?.let { String.format(Locale.US, "%.1f km", it) } ?: "-- km", 638f, 176f, 332f, FighterHUDTheme.HUD_WHITE, canvas = canvas)
    drawInlineRow("电压", state.voltageVolts?.let { String.format(Locale.US, "%.1f V", it) } ?: "-- V", 638f, 176f, 360f, FighterHUDTheme.HUD_SOFT_WHITE, canvas = canvas)
    drawInlineRow("MOS", state.mosTemperatureC?.let { String.format(Locale.US, "%.0f°C", it) } ?: "--°C", 638f, 176f, 388f, FighterHUDTheme.HUD_AMBER, canvas = canvas)

    drawText(formatTime(state.timestampMillis), 824f, 440f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 20f, FighterHUDTheme.HUD_WHITE, FighterHUDRenderer.TextAlignment.RIGHT, canvas)
    drawText("GIALLO MODENA · NO-MAP EDITION", 24f, 444f, FighterHUDTheme.FontStyle.BOLD_ITALIC_UI, 12f, giallo, FighterHUDRenderer.TextAlignment.LEFT, canvas)
}

// =========================================================================
// MARK: - 8. WARP TUNNEL（曲速穿梭）
// =========================================================================

internal fun FighterHUDRenderer.drawWarpTunnelTheme(state: HUDRenderState, canvas: Canvas) {
    val s = scratch
    if (state.safeAreaMode == HUDSafeAreaMode.PHONE_STANDALONE) {
        drawRightStandaloneBMSPod(state, canvas)
    }
    val cx = 424f
    val cy = 214f
    val speedFrac = (state.speedKmh.finiteOr(0.0) / state.maxSpeedScale.kmh.toDouble()).toFloat().coerceIn(0f, 1f)
    val powerW = state.powerWatts ?: 0
    val isRegen = powerW < -20
    val accent = when {
        state.isRedline -> FighterHUDTheme.HUD_CRIMSON
        isRegen -> FighterHUDTheme.HUD_EMERALD
        else -> FighterHUDTheme.argb(0x38BDF8)
    }

    // 1. 3D 透视八角曲速隧道（5 层透视环，对齐 iOS v1.2.1）
    s.strokePaint.shader = null
    s.strokePaint.clearShadowLayer()
    s.strokePaint.pathEffect = null
    val flowRate = 0.28 + speedFrac.toDouble() * 2.4
    val animT = state.animationTime.finiteOr(0.0)
    val phase = ((animT * flowRate) % 1.0 + 1.0) % 1.0
    val ringCount = 5
    for (ringIdx in 0 until ringCount) {
        val depth = (ringIdx.toDouble() + phase) / ringCount.toDouble()
        val scale = depth.pow(1.85).toFloat()
        val rx = 42f + scale * 395f
        val ry = 24f + scale * 230f
        val alpha = min(0.65f, (depth * 0.72).toFloat()) * (0.45f + 0.55f * speedFrac)

        s.path.reset()
        for (v in 0 until 8) {
            val ang = v * (PI / 4.0) + (PI / 8.0)
            val px = cx + cos(ang).toFloat() * rx
            val py = cy + sin(ang).toFloat() * ry
            if (v == 0) s.path.moveTo(px, py) else s.path.lineTo(px, py)
        }
        s.path.close()
        s.strokePaint.color = FighterHUDTheme.withAlpha(accent, alpha)
        s.strokePaint.strokeWidth = 1.0f + depth.toFloat() * 1.8f
        canvas.drawPath(s.path, s.strokePaint)
    }

    // 2. 放射状随速拉长星流光束（12 道，对齐 iOS v1.2.1）
    s.strokePaint.strokeCap = Paint.Cap.ROUND
    val streakCount = 12
    for (idx in 0 until streakCount) {
        val ang = (idx.toDouble() / streakCount.toDouble()) * (PI * 2.0) + 0.17
        val starPhase = (((animT * (0.45 + speedFrac.toDouble() * 2.8) + idx * 0.37) % 1.0) + 1.0) % 1.0
        val rStart = 76f + starPhase.pow(1.7).toFloat() * 310f
        val streakLen = 14f + speedFrac * 68f * starPhase.toFloat()
        val cosA = cos(ang).toFloat()
        val sinA = sin(ang).toFloat()
        s.strokePaint.color = FighterHUDTheme.argb(0xE0F2FE, starPhase.toFloat() * 0.78f)
        s.strokePaint.strokeWidth = 1.2f + speedFrac * 1.4f
        canvas.drawLine(
            cx + cosA * rStart,
            cy + sinA * rStart * 0.62f,
            cx + cosA * (rStart + streakLen),
            cy + sinA * (rStart + streakLen) * 0.62f,
            s.strokePaint
        )
    }

    // 3. 底部透视跑道脉冲线
    s.strokePaint.color = FighterHUDTheme.withAlpha(accent, 0.24f)
    s.strokePaint.strokeWidth = 1.2f
    for (lane in intArrayOf(-2, -1, 1, 2)) {
        canvas.drawLine(cx + lane * 26f, 295f, cx + lane * 155f, 472f, s.strokePaint)
    }

    // 4. 左右双侧科幻速度瞄准弧
    val arcRadius = 148f
    val leftBaseStartDeg = 129.6f // 0.72 * 180
    val leftBaseEndDeg = 230.4f   // 1.28 * 180
    val leftSpan = leftBaseEndDeg - leftBaseStartDeg
    drawArcStroke(cx, cy, arcRadius, leftBaseStartDeg, leftSpan, FighterHUDTheme.argb(0x1E293B, 0.85f), 9f, canvas)
    drawArcStroke(cx, cy, arcRadius, leftBaseEndDeg - leftSpan * speedFrac, leftSpan * speedFrac, accent, 9f, canvas)

    val rightBaseStartDeg = -50.4f // -0.28 * 180
    val rightSpan = 100.8f         // 0.56 * 180
    drawArcStroke(cx, cy, arcRadius, rightBaseStartDeg, rightSpan, FighterHUDTheme.argb(0x1E293B, 0.85f), 9f, canvas)
    drawArcStroke(cx, cy, arcRadius, rightBaseStartDeg, rightSpan * speedFrac, accent, 9f, canvas)

    // 5. 居中发光巨幅主车速
    drawText(
        text = max(0, state.speedKmh.safeRoundToInt()).toString(),
        x = cx,
        y = 112f,
        style = FighterHUDTheme.FontStyle.HEAVY_ITALIC_DISPLAY,
        size = 148f,
        color = if (state.isRedline) FighterHUDTheme.HUD_CRIMSON else FighterHUDTheme.HUD_WHITE,
        alignment = FighterHUDRenderer.TextAlignment.CENTER,
        canvas = canvas,
        shadowRadius = 18f,
        shadowColor = FighterHUDTheme.withAlpha(accent, 0.55f)
    )
    drawText("KM/H", cx, 266f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 15f, accent, FighterHUDRenderer.TextAlignment.CENTER, canvas)

    // 6. 宽幅等离子功率 / G 值推进带
    val barLeft = 134f
    val barTop = 318f
    val barW = 580f
    val barH = 14f
    val barMidX = barLeft + barW * 0.5f
    s.rectF.set(barLeft, barTop, barLeft + barW, barTop + barH)
    s.fillPaint.shader = null
    s.fillPaint.clearShadowLayer()
    s.fillPaint.color = FighterHUDTheme.argb(0x0F172A, 0.90f)
    canvas.drawRoundRect(s.rectF, 7f, 7f, s.fillPaint)

    val normVal: Float
    val fillColor: Int
    val centerLabel: String
    if (state.powerWatts != null) {
        if (isRegen) {
            normVal = (abs(powerW.toDouble()) / max(200.0, state.maxRegenWatts)).toFloat().coerceIn(0f, 1f)
            fillColor = FighterHUDTheme.HUD_EMERALD
            centerLabel = "$powerW W · 动能回收"
        } else {
            normVal = (max(0, powerW).toDouble() / max(500.0, state.maxPowerWatts)).toFloat().coerceIn(0f, 1f)
            fillColor = when {
                normVal > 0.82f -> FighterHUDTheme.HUD_CRIMSON
                normVal > 0.52f -> FighterHUDTheme.HUD_AMBER
                else -> accent
            }
            centerLabel = "$powerW W  ·  峰值 ${state.peakPowerWatts} W"
        }
    } else {
        normVal = (abs(state.longitudinalG) / 0.65).toFloat().coerceIn(0f, 1f)
        fillColor = if (state.longitudinalG >= 0.0) accent else FighterHUDTheme.HUD_CRIMSON
        centerLabel = String.format(Locale.US, "纵向加速度 %+.2f G", state.longitudinalG)
    }

    val fillW = max(0f, barW * 0.5f * normVal)
    if (fillW > 2f) {
        s.fillPaint.clearShadowLayer()
        s.rectF.set(barMidX - fillW - 2f, barTop - 2f, barMidX + fillW + 2f, barTop + barH + 2f)
        s.fillPaint.color = FighterHUDTheme.withAlpha(fillColor, 0.25f)
        canvas.drawRoundRect(s.rectF, 9f, 9f, s.fillPaint)
        s.rectF.set(barMidX - fillW, barTop, barMidX + fillW, barTop + barH)
        s.fillPaint.color = fillColor
        canvas.drawRoundRect(s.rectF, 7f, 7f, s.fillPaint)
    }
    drawText(centerLabel, cx, 342f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 17f, FighterHUDTheme.HUD_WHITE, FighterHUDRenderer.TextAlignment.CENTER, canvas)

    // 7. 底部对称四联无框遥测
    val socStr = state.socPercent?.let { "$it%" } ?: "--%"
    val rangeStr = state.estimatedRangeKm?.let { String.format(Locale.US, "%.0f km", it) } ?: "-- km"
    drawKeyValuePair("本次极速", String.format(Locale.US, "%.0f km/h", state.maxSpeedKmh), 86f, 392f, FighterHUDTheme.HUD_WHITE, FighterHUDRenderer.TextAlignment.LEFT, canvas)
    drawKeyValuePair("单次里程", String.format(Locale.US, "%.1f km", state.tripDistanceKm), 256f, 392f, accent, FighterHUDRenderer.TextAlignment.LEFT, canvas)
    drawKeyValuePair("电池电量", socStr, 592f, 392f, FighterHUDTheme.HUD_EMERALD, FighterHUDRenderer.TextAlignment.RIGHT, canvas)
    drawKeyValuePair("预估续航", rangeStr, 762f, 392f, FighterHUDTheme.HUD_WHITE, FighterHUDRenderer.TextAlignment.RIGHT, canvas)
}

// =========================================================================
// MARK: - 9. BLADE SPORT（锋线竞速）
// =========================================================================

internal fun FighterHUDRenderer.drawBladeSportTheme(state: HUDRenderState, canvas: Canvas) {
    val s = scratch
    if (state.safeAreaMode == HUDSafeAreaMode.PHONE_STANDALONE) {
        drawRightStandaloneBMSPod(state, canvas)
    }
    val orange = FighterHUDTheme.argb(0xFF5A1F)
    val crimson = FighterHUDTheme.HUD_CRIMSON
    val emerald = FighterHUDTheme.HUD_EMERALD
    val powerW = state.powerWatts ?: 0
    val isRegen = powerW < -20
    val maxP = max(500.0, state.maxPowerWatts.finiteOr(3600.0))
    val powerFrac = if (state.powerWatts != null) {
        (max(0, powerW).toDouble() / maxP).toFloat().coerceIn(0f, 1f)
    } else {
        (state.longitudinalG.finiteOr(0.0) / 0.65).toFloat().coerceIn(0f, 1f)
    }
    val peakFrac = (state.peakPowerWatts.toDouble() / maxP).toFloat().coerceIn(0f, 1f)

    // 1. 经典重机 TFT 折线功率条（24 格）
    val totalSegs = 24
    val litCount = (powerFrac * totalSegs).safeRoundToInt()
    val peakIndex = if (state.peakPowerWatts > 80) min(totalSegs - 1, max(0, (peakFrac * totalSegs).safeRoundToInt() - 1)) else -1

    s.fillPaint.shader = null
    s.fillPaint.clearShadowLayer()
    s.strokePaint.shader = null
    s.strokePaint.clearShadowLayer()
    for (i in 0 until totalSegs) {
        val t = i.toFloat() / (totalSegs - 1).toFloat()
        val x = 54f + t * 530f
        val y: Float
        val segH: Float
        when {
            i < 8 -> {
                y = 330f
                segH = 34f
            }
            i < 13 -> {
                val k = (i - 7) / 6f
                y = 330f - k * 238f
                segH = 34f - k * 14f
            }
            else -> {
                y = 92f
                segH = 20f
            }
        }
        val segW = 15f
        val isLit = i < litCount
        val isPeak = i == peakIndex
        val segColor = when {
            i >= 19 -> crimson
            i >= 12 -> orange
            else -> FighterHUDTheme.argb(0x38BDF8)
        }

        val minY = y - segH
        s.path.reset()
        s.path.moveTo(x + 4f, minY)
        s.path.lineTo(x + segW + 4f, minY)
        s.path.lineTo(x + segW, y)
        s.path.lineTo(x, y)
        s.path.close()

        if (isLit || isPeak) {
            if (isPeak || i >= 19) {
                s.strokePaint.color = FighterHUDTheme.withAlpha(segColor, 0.35f)
                s.strokePaint.strokeWidth = 4.0f
                canvas.drawPath(s.path, s.strokePaint)
            }
            s.fillPaint.color = if (isPeak && !isLit) FighterHUDTheme.HUD_WHITE else segColor
        } else {
            s.fillPaint.color = FighterHUDTheme.argb(0x1C2430)
        }
        canvas.drawPath(s.path, s.fillPaint)
    }

    // 2. 左侧独立翠绿动能回收槽
    val regenFrac = if (isRegen) (abs(powerW.toDouble()) / max(200.0, state.maxRegenWatts.finiteOr(1200.0))).toFloat().coerceIn(0f, 1f) else 0f
    s.rectF.set(24f, 120f, 36f, 330f)
    s.fillPaint.color = FighterHUDTheme.argb(0x15202B)
    canvas.drawRoundRect(s.rectF, 6f, 6f, s.fillPaint)
    if (regenFrac > 0.02f) {
        val h = 210f * regenFrac
        s.rectF.set(22.5f, 330f - h - 1.5f, 37.5f, 331.5f)
        s.fillPaint.color = FighterHUDTheme.withAlpha(emerald, 0.28f)
        canvas.drawRoundRect(s.rectF, 7.5f, 7.5f, s.fillPaint)
        s.rectF.set(24f, 330f - h, 36f, 330f)
        s.fillPaint.color = emerald
        canvas.drawRoundRect(s.rectF, 6f, 6f, s.fillPaint)
    }

    // 3. 中央超大斜体主车速
    drawText(max(0, state.speedKmh.safeRoundToInt()).toString(), 410f, 132f, FighterHUDTheme.FontStyle.HEAVY_ITALIC_DISPLAY, 152f, if (state.isRedline) crimson else FighterHUDTheme.HUD_WHITE, FighterHUDRenderer.TextAlignment.CENTER, canvas)
    drawText("KM/H", 545f, 266f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 16f, orange, FighterHUDRenderer.TextAlignment.LEFT, canvas)

    // 4. 右侧实时功率 / 峰值（严格位于九号右上安全区 y=272 以下与底栏分隔线 y=368 之间）
    if (state.powerWatts != null) {
        val p = state.powerWatts
        drawText(if (p < -20) "动能回收" else "实时功率", 642f, 278f, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 12f, FighterHUDTheme.HUD_LABEL_GRAY, FighterHUDRenderer.TextAlignment.LEFT, canvas)
        drawText("$p W", 642f, 296f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 30f, if (p < -20) emerald else orange, FighterHUDRenderer.TextAlignment.LEFT, canvas)
        drawText("峰值 ${state.peakPowerWatts} W", 642f, 336f, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 13f, FighterHUDTheme.HUD_SOFT_WHITE, FighterHUDRenderer.TextAlignment.LEFT, canvas)
    } else {
        drawText("纵向加速", 642f, 278f, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 12f, FighterHUDTheme.HUD_LABEL_GRAY, FighterHUDRenderer.TextAlignment.LEFT, canvas)
        drawText(String.format(Locale.US, "%+.2f G", state.longitudinalG), 642f, 296f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 28f, orange, FighterHUDRenderer.TextAlignment.LEFT, canvas)
    }

    // 5. 底部锐利橙红分隔线与四联数据条
    s.fillPaint.color = FighterHUDTheme.withAlpha(orange, 0.55f)
    canvas.drawRect(48f, 368f, 800f, 370f, s.fillPaint)

    val socStr = state.socPercent?.let { "$it%" } ?: "--%"
    val rangeStr = state.estimatedRangeKm?.let { String.format(Locale.US, "%.0f km", it) } ?: "-- km"
    drawKeyValuePair("本次极速", String.format(Locale.US, "%.0f km/h", state.maxSpeedKmh), 54f, 388f, FighterHUDTheme.HUD_WHITE, FighterHUDRenderer.TextAlignment.LEFT, canvas)
    drawKeyValuePair("平均车速", String.format(Locale.US, "%.1f km/h", state.avgSpeedKmh), 244f, 388f, FighterHUDTheme.HUD_SOFT_WHITE, FighterHUDRenderer.TextAlignment.LEFT, canvas)
    drawKeyValuePair("单次里程", String.format(Locale.US, "%.1f km", state.tripDistanceKm), 438f, 388f, orange, FighterHUDRenderer.TextAlignment.LEFT, canvas)
    drawKeyValuePair("电量 / 续航", "$socStr · $rangeStr", 794f, 388f, emerald, FighterHUDRenderer.TextAlignment.RIGHT, canvas)
}

// MARK: - Low-Level Dial & Table Primitives

private fun FighterHUDRenderer.drawMetallicBezel(cx: Float, cy: Float, radius: Float, canvas: Canvas) {
    val s = scratch
    canvas.save()
    s.clipPath.reset()
    s.clipPath.addCircle(cx, cy, radius, Path.Direction.CW)
    canvas.clipPath(s.clipPath)
    s.fillPaint.clearShadowLayer()
    s.fillPaint.shader = RadialGradient(
        cx, cy - radius * 0.25f, radius,
        intArrayOf(FighterHUDTheme.argb(0x18212E), FighterHUDTheme.argb(0x18212E), FighterHUDTheme.argb(0x06090F)),
        floatArrayOf(0f, 8f / radius, 1f),
        Shader.TileMode.CLAMP
    )
    canvas.drawCircle(cx, cy, radius, s.fillPaint)
    s.fillPaint.shader = null
    canvas.restore()

    s.strokePaint.shader = null
    s.strokePaint.clearShadowLayer()
    s.strokePaint.pathEffect = null
    s.strokePaint.color = FighterHUDTheme.argb(0x8FA3BA, 0.75f)
    s.strokePaint.strokeWidth = 4.0f
    canvas.drawCircle(cx, cy, radius, s.strokePaint)

    s.strokePaint.color = FighterHUDTheme.argb(0x364354, 0.85f)
    s.strokePaint.strokeWidth = 1.5f
    canvas.drawCircle(cx, cy, radius - 5f, s.strokePaint)
}

private fun FighterHUDRenderer.drawDialArc(
    cx: Float,
    cy: Float,
    radius: Float,
    startDeg: Float,
    sweepDeg: Float,
    width: Float,
    color: Int,
    glow: Boolean = false,
    canvas: Canvas
) {
    if (abs(sweepDeg) < 0.05f) return
    val s = scratch
    s.strokePaint.shader = null
    s.strokePaint.pathEffect = null
    s.strokePaint.clearShadowLayer()
    s.strokePaint.strokeCap = Paint.Cap.BUTT
    s.ovalF.set(cx - radius, cy - radius, cx + radius, cy + radius)
    if (glow) {
        s.strokePaint.color = FighterHUDTheme.withAlpha(color, 0.25f)
        s.strokePaint.strokeWidth = width + 4.5f
        canvas.drawArc(s.ovalF, startDeg, sweepDeg, false, s.strokePaint)
    }
    s.strokePaint.color = color
    s.strokePaint.strokeWidth = width
    canvas.drawArc(s.ovalF, startDeg, sweepDeg, false, s.strokePaint)
}

private fun FighterHUDRenderer.drawDialNeedle(
    cx: Float,
    cy: Float,
    innerRadius: Float,
    outerRadius: Float,
    angleRad: Double,
    color: Int,
    width: Float,
    canvas: Canvas
) {
    val s = scratch
    val cosA = cos(angleRad).toFloat()
    val sinA = sin(angleRad).toFloat()
    val x0 = cx + cosA * innerRadius
    val y0 = cy + sinA * innerRadius
    val x1 = cx + cosA * outerRadius
    val y1 = cy + sinA * outerRadius
    s.strokePaint.shader = null
    s.strokePaint.pathEffect = null
    s.strokePaint.clearShadowLayer()
    s.strokePaint.strokeCap = Paint.Cap.ROUND
    s.strokePaint.color = FighterHUDTheme.withAlpha(color, 0.28f)
    s.strokePaint.strokeWidth = width + 4.0f
    canvas.drawLine(x0, y0, x1, y1, s.strokePaint)
    s.strokePaint.color = color
    s.strokePaint.strokeWidth = width
    canvas.drawLine(x0, y0, x1, y1, s.strokePaint)
}

private fun FighterHUDRenderer.drawKeyValuePair(
    label: String,
    value: String,
    x: Float,
    y: Float,
    valueColor: Int,
    align: FighterHUDRenderer.TextAlignment,
    canvas: Canvas
) {
    drawText(label, x, y, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 12f, FighterHUDTheme.HUD_LABEL_GRAY, align, canvas)
    drawText(value, x, y + 16f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 24f, valueColor, align, canvas)
}

private fun FighterHUDRenderer.drawInlineRow(
    label: String,
    value: String,
    x: Float,
    width: Float,
    y: Float,
    valueColor: Int,
    labelColor: Int = FighterHUDTheme.HUD_LABEL_GRAY,
    canvas: Canvas
) {
    drawText(label, x, y + 2f, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 12.5f, labelColor, FighterHUDRenderer.TextAlignment.LEFT, canvas)
    drawText(value, x + width, y, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 16.5f, valueColor, FighterHUDRenderer.TextAlignment.RIGHT, canvas)
}

private fun FighterHUDRenderer.drawThinDivider(x: Float, y: Float, width: Float, canvas: Canvas) {
    val s = scratch
    s.fillPaint.shader = null
    s.fillPaint.clearShadowLayer()
    s.fillPaint.color = FighterHUDTheme.argb(0x2D3849, 0.7f)
    canvas.drawRect(x, y, x + width, y + 1f, s.fillPaint)
}

private fun FighterHUDRenderer.drawArcStroke(
    cx: Float,
    cy: Float,
    radius: Float,
    startDeg: Float,
    sweepDeg: Float,
    color: Int,
    width: Float,
    canvas: Canvas
) {
    if (abs(sweepDeg) < 0.05f) return
    val s = scratch
    s.strokePaint.shader = null
    s.strokePaint.clearShadowLayer()
    s.strokePaint.pathEffect = null
    s.strokePaint.color = color
    s.strokePaint.strokeWidth = width
    s.strokePaint.strokeCap = Paint.Cap.ROUND
    s.ovalF.set(cx - radius, cy - radius, cx + radius, cy + radius)
    canvas.drawArc(s.ovalF, startDeg, sweepDeg, false, s.strokePaint)
}

private fun FighterHUDRenderer.drawInlineGBar(
    g: Double,
    centerX: Float,
    centerY: Float,
    halfWidth: Float,
    canvas: Canvas
) {
    val s = scratch
    s.fillPaint.shader = null
    s.fillPaint.clearShadowLayer()
    s.fillPaint.color = FighterHUDTheme.argb(0x1E2838)
    s.rectF.set(centerX - halfWidth, centerY - 3f, centerX + halfWidth, centerY + 3f)
    canvas.drawRoundRect(s.rectF, 3f, 3f, s.fillPaint)

    val norm = (g / 0.65).toFloat().coerceIn(-1f, 1f)
    if (abs(norm) > 0.02f) {
        val w = abs(norm) * halfWidth
        if (norm > 0f) {
            s.rectF.set(centerX, centerY - 3f, centerX + w, centerY + 3f)
        } else {
            s.rectF.set(centerX - w, centerY - 3f, centerX, centerY + 3f)
        }
        s.fillPaint.color = if (norm > 0f) FighterHUDTheme.HUD_CYAN else FighterHUDTheme.HUD_CRIMSON
        canvas.drawRoundRect(s.rectF, 3f, 3f, s.fillPaint)
    }
    s.fillPaint.color = FighterHUDTheme.HUD_WHITE
    canvas.drawRect(centerX - 1f, centerY - 5f, centerX + 1f, centerY + 5f, s.fillPaint)
}
