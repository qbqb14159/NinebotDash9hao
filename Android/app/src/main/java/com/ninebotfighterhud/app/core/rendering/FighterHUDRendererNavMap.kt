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


internal fun FighterHUDRenderer.drawFramelessNavViewport(
    state: HUDRenderState,
    rect: RectF,
    palette: HUDThemePalette,
    isCircular: Boolean,
    canvas: Canvas
) {
    val s = scratch
    val isLight = !palette.isDark
    val accent = palette.accentPrimary

    if (!isCircular) {
        s.fillPaint.shader = null
        s.fillPaint.clearShadowLayer()
        s.fillPaint.color = FighterHUDTheme.withAlpha(accent, if (isLight) 0.20f else 0.24f)
        canvas.drawRect(rect.left + 2f, rect.top - 1.5f, rect.left + 36f, rect.top + 3f, s.fillPaint)
        canvas.drawRect(rect.right - 36f, rect.top - 1.5f, rect.right - 2f, rect.top + 3f, s.fillPaint)
        s.fillPaint.color = FighterHUDTheme.withAlpha(accent, 0.88f)
        canvas.drawRect(rect.left + 4f, rect.top, rect.left + 34f, rect.top + 2.2f, s.fillPaint)
        canvas.drawRect(rect.right - 34f, rect.top, rect.right - 4f, rect.top + 2.2f, s.fillPaint)
    }

    if (state.navDisplayMode == NavDisplayMode.SIMPLE_ARROW && state.navState.isNavigating) {
        drawSimpleNavViewport(state, rect, palette, canvas)
        return
    }

    val cardLeft = rect.left
    val cardTop = if (isCircular) rect.top else rect.top + 5f
    val cardRight = rect.right
    val cardBottom = rect.bottom
    val cardW = cardRight - cardLeft
    val cardMidX = (cardLeft + cardRight) * 0.5f

    canvas.save()
    s.clipPath.reset()
    s.rectF.set(cardLeft, cardTop, cardRight, cardBottom)
    if (isCircular) {
        s.clipPath.addOval(s.rectF, Path.Direction.CW)
    } else {
        s.clipPath.addRoundRect(s.rectF, 14f, 14f, Path.Direction.CW)
    }
    canvas.clipPath(s.clipPath)

    s.fillPaint.clearShadowLayer()
    s.fillPaint.shader = LinearGradient(
        cardMidX, cardTop, cardMidX, cardBottom,
        if (isLight) intArrayOf(FighterHUDTheme.argb(0xFFFFFF, 0.98f), FighterHUDTheme.argb(0xF1F5FA, 0.98f))
        else intArrayOf(FighterHUDTheme.argb(0x030710, 0.96f), FighterHUDTheme.argb(0x071122, 0.96f)),
        floatArrayOf(0f, 1f),
        Shader.TileMode.CLAMP
    )
    canvas.drawRect(cardLeft, cardTop, cardRight, cardBottom, s.fillPaint)
    s.fillPaint.shader = null

    val mapRect = RectF(cardLeft, cardTop + (if (isCircular) 38f else 54f), cardRight, cardBottom)
    drawMapOrRadarArea(state, mapRect, accent, isLight, canvas)

    val scrimHex = if (isLight) 0xFFFFFF else 0x000000
    s.fillPaint.shader = LinearGradient(
        cardMidX, cardTop, cardMidX, cardTop + 74f,
        intArrayOf(
            FighterHUDTheme.argb(scrimHex, if (isLight) 0.94f else 0.92f),
            FighterHUDTheme.argb(scrimHex, if (isLight) 0.68f else 0.58f),
            FighterHUDTheme.argb(scrimHex, 0f)
        ),
        floatArrayOf(0f, 0.58f, 1f),
        Shader.TileMode.CLAMP
    )
    canvas.drawRect(cardLeft, cardTop, cardRight, cardTop + 74f, s.fillPaint)

    s.fillPaint.shader = LinearGradient(
        cardMidX, cardBottom - 34f, cardMidX, cardBottom,
        intArrayOf(FighterHUDTheme.argb(scrimHex, 0f), FighterHUDTheme.argb(scrimHex, if (isLight) 0.92f else 0.88f)),
        floatArrayOf(0f, 1f),
        Shader.TileMode.CLAMP
    )
    canvas.drawRect(cardLeft, cardBottom - 34f, cardRight, cardBottom, s.fillPaint)
    s.fillPaint.shader = null

    val nav = state.navState
    val iconColor = if (nav.isOffRoute) palette.accentWarn else accent
    if (nav.isNavigating) {
        val iconX = if (isCircular) cardMidX - 50f else cardLeft + 8f
        val iconY = if (isCircular) cardTop + 18f else cardTop + 12f
        val iconSize = if (isCircular) 26f else 32f
        drawManeuverIcon(nav.maneuver, iconX, iconY, iconSize, iconSize, if (isCircular) 3.6f else 4.0f, iconColor, canvas)
        drawText(
            if (nav.isOffRoute) "偏航重算" else nav.formattedTurnDistance,
            iconX + (if (isCircular) 30f else 38f), if (isCircular) cardTop + 16f else cardTop + 7f,
            FighterHUDTheme.FontStyle.BOLD_DISPLAY,
            if (isCircular) 19f else 24f,
            if (nav.isOffRoute) palette.accentWarn else palette.textPrimary,
            TextAlignment.LEFT, canvas,
            maxWidth = cardW - (if (isCircular) 106f else 52f)
        )
        val subtitle = if (nav.roadName.isEmpty()) nav.actionText else "${nav.maneuver.chineseVerb} ${nav.roadName}"
        drawText(
            subtitle,
            if (isCircular) cardMidX else cardLeft + 46f, if (isCircular) cardTop + 46f else cardTop + 36f,
            FighterHUDTheme.FontStyle.SEMIBOLD_UI, if (isCircular) 11.5f else 12.5f, palette.textSecondary,
            if (isCircular) TextAlignment.CENTER else TextAlignment.LEFT, canvas,
            maxWidth = cardW - (if (isCircular) 58f else 52f)
        )
        if (isCircular) {
            drawText(
                "${nav.formattedRemainingDistance} · ${if (nav.isWeakNetwork) "弱网" else nav.formattedETA}",
                cardMidX, cardBottom - 30f,
                FighterHUDTheme.FontStyle.BOLD_DISPLAY, 11f, accent,
                TextAlignment.CENTER, canvas, maxWidth = cardW - 68f
            )
        } else {
            drawText(nav.formattedRemainingDistance, cardLeft + 10f, cardBottom - 22f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 12.5f, palette.textPrimary, TextAlignment.LEFT, canvas)
            drawText(if (nav.isWeakNetwork) "弱网雷达" else nav.formattedETA, cardRight - 10f, cardBottom - 22f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 12.5f, if (nav.isWeakNetwork) palette.accentWarn else accent, TextAlignment.RIGHT, canvas)
        }
    } else {
        val iconX = if (isCircular) cardMidX - 54f else cardLeft + 8f
        drawManeuverIcon(ManeuverType.STRAIGHT, iconX, cardTop + 12f, 26f, 30f, 3.6f, accent, canvas)
        drawText("自由巡航", iconX + 34f, cardTop + 8f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, if (isCircular) 19f else 22f, palette.textPrimary, TextAlignment.LEFT, canvas)
        drawText("航向 ${state.compassCardinal} ${normalizedHeadingInt(state.headingDegrees)}°", if (isCircular) cardMidX else cardLeft + 42f, cardTop + 36f, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 12.5f, palette.textSecondary, if (isCircular) TextAlignment.CENTER else TextAlignment.LEFT, canvas)
        if (!isCircular) {
            drawText(state.cyclingRouteMode.title, cardLeft + 10f, cardBottom - 22f, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 11.5f, palette.textSecondary, TextAlignment.LEFT, canvas)
            drawText("待设导航", cardRight - 10f, cardBottom - 22f, FighterHUDTheme.FontStyle.MEDIUM_UI, 11.5f, palette.textMuted, TextAlignment.RIGHT, canvas)
        }
    }
    canvas.restore()

    if (isCircular || isLight) {
        s.strokePaint.shader = null
        s.strokePaint.pathEffect = null
        s.strokePaint.clearShadowLayer()
        s.strokePaint.color = if (isCircular) FighterHUDTheme.withAlpha(accent, 0.65f) else palette.navCardStroke
        s.strokePaint.strokeWidth = if (isCircular) 2.0f else 1.5f
        s.rectF.set(cardLeft, cardTop, cardRight, cardBottom)
        if (isCircular) canvas.drawOval(s.rectF, s.strokePaint) else canvas.drawRoundRect(s.rectF, 14f, 14f, s.strokePaint)
    }
}

internal fun FighterHUDRenderer.drawHotPlugNavOverlay(state: HUDRenderState, canvas: Canvas) {
    val palette = FighterHUDTheme.palette(state)
    val rect = FighterHUDTheme.UNIFIED_NAV_OVERLAY_RECT
    val s = scratch
    s.rectF.set(rect.left - 5f, rect.top - 4f, rect.right + 5f, rect.bottom + 4f)
    s.fillPaint.shader = null
    s.fillPaint.clearShadowLayer()
    s.fillPaint.color = FighterHUDTheme.withAlpha(palette.canvasBg, 0.90f)
    canvas.drawRoundRect(s.rectF, 16f, 16f, s.fillPaint)
    drawFramelessNavViewport(state, rect, palette, isCircular = false, canvas = canvas)
}

internal fun FighterHUDRenderer.drawSimpleNavViewport(state: HUDRenderState, rect: RectF, palette: HUDThemePalette, canvas: Canvas) {
    val nav = state.navState
    val centerX = rect.centerX()
    val accent = palette.accentPrimary
    val s = scratch

    if (!palette.isDark) {
        s.fillPaint.shader = null
        s.fillPaint.color = palette.navCardBg
        canvas.drawRoundRect(rect, 14f, 14f, s.fillPaint)
        s.strokePaint.shader = null
        s.strokePaint.pathEffect = null
        s.strokePaint.color = palette.navCardStroke
        s.strokePaint.strokeWidth = 1.5f
        canvas.drawRoundRect(rect, 14f, 14f, s.strokePaint)
    } else {
        s.fillPaint.clearShadowLayer()
        s.fillPaint.shader = RadialGradient(
            centerX, rect.top + 62f, 56f,
            intArrayOf(FighterHUDTheme.withAlpha(accent, 0.22f), FighterHUDTheme.withAlpha(accent, 0f)),
            floatArrayOf(0f, 1f),
            Shader.TileMode.CLAMP
        )
        canvas.drawCircle(centerX, rect.top + 62f, 56f, s.fillPaint)
        s.fillPaint.shader = null
    }

    drawManeuverIcon(nav.maneuver, centerX - 34f, rect.top + 24f, 68f, 68f, 7.2f, if (nav.isOffRoute) palette.accentWarn else accent, canvas)
    drawText(if (nav.isOffRoute) "偏航重算" else nav.formattedTurnDistance, centerX, rect.top + 104f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 32f, palette.textPrimary, TextAlignment.CENTER, canvas, maxWidth = rect.width() - 14f)
    s.fillPaint.color = FighterHUDTheme.withAlpha(accent, 0.28f)
    canvas.drawRect(centerX - 48f, rect.top + 152f, centerX + 48f, rect.top + 153.5f, s.fillPaint)
    drawText(nav.formattedRemainingDistance, centerX, rect.top + 162f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 20f, accent, TextAlignment.CENTER, canvas)
}

internal fun FighterHUDRenderer.drawAlignedStreetMapAndRoute(
    state: HUDRenderState,
    riderX: Float,
    riderY: Float,
    displayScale: Float,
    accentColor: Int,
    isLight: Boolean,
    glowWidth: Float,
    coreWidth: Float,
    innerWidth: Float,
    canvas: Canvas,
    allowFreeCruiseMap: Boolean = false,
    drawRouteOverlay: Boolean = true
): Boolean {
    val s = scratch
    val nav = state.navState
    val headingRad = state.headingDegrees * PI / 180.0
    val cosH = cos(headingRad)
    val sinH = sin(headingRad)
    val safeScale = max(0.35f, displayScale)
    val effectiveMPP = max(0.25, nav.mapMetersPerPixel / safeScale.toDouble())
    val anchorGCJ = (if (nav.isLocationSnapped) nav.matchedLocationGCJ02 else null) ?: nav.currentLocationGCJ02
    val mapBitmap = nav.mapSnapshotBitmap

    var drewStreetMap = false
    if ((nav.isNavigating || allowFreeCruiseMap) && !nav.isWeakNetwork && mapBitmap != null && !mapBitmap.isRecycled) {
        var mapCenterX = riderX
        var mapCenterY = riderY
        val mapCenter = nav.mapCenterGCJ02
        if (anchorGCJ != null && mapCenter != null) {
            val (east, north) = CoordinateTransform.localOffsetMeters(anchorGCJ, mapCenter)
            val rightM = east * cosH - north * sinH
            val fwdM = east * sinH + north * cosH
            mapCenterX = riderX + (rightM / effectiveMPP).toFloat()
            mapCenterY = riderY - (fwdM / effectiveMPP).toFloat()
        }
        val halfW = mapBitmap.width * safeScale * 0.5f
        val halfH = mapBitmap.height * safeScale * 0.5f
        canvas.save()
        canvas.translate(mapCenterX, mapCenterY)
        canvas.rotate(-state.headingDegrees.toFloat())
        s.rectF.set(-halfW, -halfH, halfW, halfH)
        canvas.drawBitmap(mapBitmap, null, s.rectF, s.bitmapPaint)
        canvas.restore()
        drewStreetMap = true
    }
    if (drewStreetMap && drawRouteOverlay && nav.isNavigating) {
        drawAlignedRoutePolylineOnly(state, riderX, riderY, safeScale, accentColor, isLight, glowWidth, coreWidth, innerWidth, canvas)
    }
    return drewStreetMap
}

internal fun FighterHUDRenderer.drawAlignedRoutePolylineOnly(
    state: HUDRenderState,
    riderX: Float,
    riderY: Float,
    displayScale: Float,
    accentColor: Int,
    isLight: Boolean,
    glowWidth: Float,
    coreWidth: Float,
    innerWidth: Float,
    canvas: Canvas
) {
    val s = scratch
    val nav = state.navState
    val origin = (if (nav.isLocationSnapped) nav.matchedLocationGCJ02 else null) ?: nav.currentLocationGCJ02
    if (!nav.isNavigating || origin == null || nav.upcomingPolylineGCJ02.size < 2) return
    val headingRad = state.headingDegrees * PI / 180.0
    val cosH = cos(headingRad)
    val sinH = sin(headingRad)
    val safeScale = max(0.35f, displayScale)
    val effectiveMPP = max(0.25, nav.mapMetersPerPixel / safeScale.toDouble())

    s.path.reset()
    var count = 0
    for (coord in nav.upcomingPolylineGCJ02) {
        val (east, north) = CoordinateTransform.localOffsetMeters(origin, coord)
        val px = riderX + ((east * cosH - north * sinH) / effectiveMPP).toFloat()
        val py = riderY - ((east * sinH + north * cosH) / effectiveMPP).toFloat()
        if (count == 0) s.path.moveTo(px, py) else s.path.lineTo(px, py)
        count++
    }
    if (count >= 2) {
        s.strokePaint.shader = null
        s.strokePaint.pathEffect = null
        s.strokePaint.strokeCap = Paint.Cap.ROUND
        s.strokePaint.strokeJoin = Paint.Join.ROUND
        s.strokePaint.clearShadowLayer()

        s.strokePaint.color = FighterHUDTheme.withAlpha(accentColor, if (isLight) 0.22f else 0.20f)
        s.strokePaint.strokeWidth = glowWidth
        canvas.drawPath(s.path, s.strokePaint)

        s.strokePaint.color = accentColor
        s.strokePaint.strokeWidth = coreWidth
        canvas.drawPath(s.path, s.strokePaint)

        s.strokePaint.color = FighterHUDTheme.argb(if (isLight) 0xFFFFFF else 0xE0FFFF, 0.92f)
        s.strokePaint.strokeWidth = innerWidth
        canvas.drawPath(s.path, s.strokePaint)
    }
}

internal fun FighterHUDRenderer.drawMapOrRadarArea(state: HUDRenderState, rect: RectF, accent: Int, isLight: Boolean, canvas: Canvas) {
    canvas.save()
    canvas.clipRect(rect)
    val nav = state.navState
    val riderX = rect.centerX()
    val riderY = rect.top + rect.height() * 0.62f
    val headingRad = state.headingDegrees * PI / 180.0

    val mapBmp = nav.mapSnapshotBitmap
    val navMapScale = if (mapBmp != null && !mapBmp.isRecycled && mapBmp.width >= 900 && nav.mapMetersPerPixel > 0.0) {
        // 高清 2x 底图（1280×1280）按实际 mpp 归一化到小窗经典视野（~1.2 m/px），保持 2x 超采样锐度
        (0.85 * (nav.mapMetersPerPixel / 1.05)).coerceIn(0.42, 0.85).toFloat()
    } else {
        0.85f
    }
    val hasStreetMap = drawAlignedStreetMapAndRoute(state, riderX, riderY, navMapScale, accent, isLight, 9.5f, 5.0f, 2.0f, canvas)
    if (!hasStreetMap) {
        drawTacticalRadarGrid(riderX, riderY, headingRad, state.animationTime, nav.isNavigating, accent, isLight, canvas)
        if (nav.isNavigating) {
            drawAlignedRoutePolylineOnly(state, riderX, riderY, navMapScale, accent, isLight, 9.5f, 5.0f, 2.0f, canvas)
        }
    }

    val northX = riderX - sin(headingRad).toFloat() * 50f
    val northY = riderY - cos(headingRad).toFloat() * 50f
    drawText("N", northX, northY - 6f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 11.5f, FighterHUDTheme.HUD_CRIMSON, TextAlignment.CENTER, canvas)
    drawFighterCursor(riderX, riderY, accent, isLight, canvas)
    canvas.restore()
}

internal fun FighterHUDRenderer.drawTacticalRadarGrid(centerX: Float, centerY: Float, headingRad: Double, animationTime: Double, isNavigating: Boolean, accent: Int, isLight: Boolean, canvas: Canvas) {
    val s = scratch
    s.strokePaint.shader = null
    s.strokePaint.pathEffect = null
    s.strokePaint.clearShadowLayer()
    s.strokePaint.strokeCap = Paint.Cap.BUTT
    s.strokePaint.color = FighterHUDTheme.withAlpha(accent, if (isLight) 0.25f else 0.22f)
    s.strokePaint.strokeWidth = 1.4f
    val startDeg = (1.12 * 180.0).toFloat()
    val sweepDeg = ((1.88 - 1.12) * 180.0).toFloat()
    for (radius in floatArrayOf(34f, 68f, 102f)) {
        s.ovalF.set(centerX - radius, centerY - radius, centerX + radius, centerY + radius)
        canvas.drawArc(s.ovalF, startDeg, sweepDeg, false, s.strokePaint)
    }

    canvas.save()
    canvas.translate(centerX, centerY)
    canvas.rotate((-headingRad * 180.0 / PI).toFloat())
    s.strokePaint.color = FighterHUDTheme.withAlpha(accent, if (isLight) 0.16f else 0.14f)
    s.strokePaint.strokeWidth = 1.2f
    canvas.drawLine(-116f, 0f, 116f, 0f, s.strokePaint)
    canvas.drawLine(0f, -116f, 0f, 116f, s.strokePaint)
    canvas.restore()

    val sway = sin(animationTime.finiteOr(0.0) * 1.4).toFloat() * if (isNavigating) 0.04f else 0.12f
    val beamAngleDeg = ((-PI / 2.0 + sway) * 180.0 / PI).toFloat()
    val halfSpanDeg = (0.34 * 180.0 / PI).toFloat()
    s.path.reset()
    s.path.moveTo(centerX, centerY)
    s.ovalF.set(centerX - 62f, centerY - 62f, centerX + 62f, centerY + 62f)
    s.path.arcTo(s.ovalF, beamAngleDeg - halfSpanDeg, halfSpanDeg * 2f)
    s.path.close()

    canvas.save()
    canvas.clipPath(s.path)
    s.fillPaint.shader = RadialGradient(
        centerX, centerY, 62f,
        intArrayOf(FighterHUDTheme.withAlpha(accent, if (isLight) 0.20f else 0.28f), FighterHUDTheme.withAlpha(accent, 0f)),
        floatArrayOf(0f, 1f),
        Shader.TileMode.CLAMP
    )
    canvas.drawCircle(centerX, centerY, 62f, s.fillPaint)
    s.fillPaint.shader = null
    canvas.restore()
}

internal fun FighterHUDRenderer.drawFighterCursor(centerX: Float, centerY: Float, accent: Int, isLight: Boolean, canvas: Canvas) {
    val s = scratch
    s.path.reset()
    s.path.moveTo(centerX, centerY - 13f)
    s.path.lineTo(centerX + 9.5f, centerY + 9.5f)
    s.path.lineTo(centerX, centerY + 4.5f)
    s.path.lineTo(centerX - 9.5f, centerY + 9.5f)
    s.path.close()

    s.strokePaint.shader = null
    s.strokePaint.pathEffect = null
    s.strokePaint.color = FighterHUDTheme.withAlpha(accent, 0.30f)
    s.strokePaint.strokeWidth = 5.0f
    canvas.drawPath(s.path, s.strokePaint)

    s.fillPaint.shader = null
    s.fillPaint.color = if (isLight) accent else FighterHUDTheme.HUD_WHITE
    canvas.drawPath(s.path, s.fillPaint)

    s.strokePaint.color = if (isLight) FighterHUDTheme.HUD_WHITE else accent
    s.strokePaint.strokeWidth = 1.8f
    canvas.drawPath(s.path, s.strokePaint)
}

