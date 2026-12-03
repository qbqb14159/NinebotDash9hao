package com.ninebotfighterhud.app.core.rendering

import android.graphics.Bitmap
import android.graphics.Canvas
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
import kotlin.math.roundToInt
import kotlin.math.sin

/**
 * 多皮肤「九号 5 寸 / 7 寸仪表 HUD」离屏渲染引擎（21 套主题，与 iOS CoreGraphics 1:1 像素级对齐）：
 * - 基准画布 848×480（5 寸九号全彩仪表像素级排版），支持等比缩放至 1024×600（7 寸）与手机预览画布
 * - 全 21 套皮肤在九号避让模式下强制清理顶部状态栏与右上悬浮卡片纯黑安全区
 * - 线程安全（通过 ThreadLocal 复用 Paint/Path/RectF，零每帧对象分配）
 */
class FighterHUDRenderer {

    internal enum class TextAlignment {
        LEFT, CENTER, RIGHT
    }

    internal class RenderScratch {
        val fillPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            style = Paint.Style.FILL
        }
        val strokePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            style = Paint.Style.STROKE
        }
        val textPaint = Paint(Paint.ANTI_ALIAS_FLAG or Paint.SUBPIXEL_TEXT_FLAG).apply {
            style = Paint.Style.FILL
            fontFeatureSettings = "tnum"
        }
        val bitmapPaint = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG)
        val path = Path()
        val clipPath = Path()
        val auxPath = Path()
        val rectF = RectF()
        val ovalF = RectF()
        val auxRectF = RectF()
        val fontMetrics = Paint.FontMetrics()
        val timeFormatter = SimpleDateFormat("HH:mm", Locale.US)
        val date = Date()
        val waveformDashEffect = android.graphics.DashPathEffect(floatArrayOf(3f, 3f), 0f)
        var currentThemeTag: String = ""
    }

    /** 运行期异常文本哨兵回调（themeTag, rawText），命中 NaN / Inf 时上报诊断中心并拦截上屏 */
    var onRenderAnomaly: ((String, String) -> Unit)? = null
    /** 单元测试文本观测钩子（生产环境为 null，零开销） */
    var textCaptureHandler: ((String) -> Unit)? = null

    private val scratchLocal = object : ThreadLocal<RenderScratch>() {
        override fun initialValue(): RenderScratch = RenderScratch()
    }

    internal val scratch: RenderScratch
        get() = scratchLocal.get()!!

    // MARK: - Public Render Targets

    /** 渲染为可复用 `Bitmap`（供 MediaCodec 硬件 H.264 编码直传九号仪表或 Compose 实时预览） */
    fun renderBitmap(
        state: HUDRenderState,
        width: Int,
        height: Int,
        reusable: Bitmap? = null
    ): Bitmap {
        val safeW = max(1, width)
        val safeH = max(1, height)
        val bitmap = if (
            reusable != null &&
            !reusable.isRecycled &&
            reusable.isMutable &&
            reusable.width == safeW &&
            reusable.height == safeH &&
            reusable.config == Bitmap.Config.ARGB_8888
        ) {
            reusable
        } else {
            Bitmap.createBitmap(safeW, safeH, Bitmap.Config.ARGB_8888)
        }
        val canvas = Canvas(bitmap)
        draw(state, canvas, safeW.toFloat(), safeH.toFloat())
        return bitmap
    }

    fun renderBitmap(
        state: HUDRenderState,
        size: DashboardScreenSize = DashboardScreenSize.FIVE_INCH,
        reusable: Bitmap? = null
    ): Bitmap = renderBitmap(state, size.pixelWidth, size.pixelHeight, reusable)

    // MARK: - Master Draw Pipeline (Normalized 848×480 Top-Down Coordinate Space)

    fun draw(state: HUDRenderState, canvas: Canvas, width: Float, height: Float) {
        if (width <= 0f || height <= 0f) return
        val s = scratch
        canvas.save()
        try {
            // 1. 纯黑底板
            s.fillPaint.shader = null
            s.fillPaint.clearShadowLayer()
            s.fillPaint.color = FighterHUDTheme.PURE_BLACK
            canvas.drawRect(0f, 0f, width, height, s.fillPaint)

            // 2. 映射到 top-left 原点 848×480 设计坐标系（Android Canvas 原生即 top-down）
            canvas.scale(width / FighterHUDTheme.BASE_WIDTH, height / FighterHUDTheme.BASE_HEIGHT)

            // 3. 按当前主题渲染主画面（统一 848×480 坐标系，共 21 套皮肤）
            s.currentThemeTag = state.themeStyle.id
            when (state.themeStyle) {
                HUDThemeStyle.FIGHTER_NAV -> {
                    drawCenterAmbientGlow(state, canvas)
                    if (state.shouldShowNavWindow) {
                        drawLeftNavigationViewport(state, canvas)
                    }
                    if (state.safeAreaMode == HUDSafeAreaMode.PHONE_STANDALONE) {
                        drawRightStandaloneBMSPod(state, canvas)
                    }
                    drawCenterSpeedCockpit(state, canvas)
                    drawAccelerationHUDStrip(state, canvas)
                    drawSweptWingPowerBlade(state, canvas)
                    drawBottomTelemetryPods(state, canvas)
                }
                HUDThemeStyle.GT_COCKPIT -> drawGTCockpitNavTheme(state, canvas)
                HUDThemeStyle.BMW_M_SPORT -> drawBMWMSportTheme(state, canvas)
                HUDThemeStyle.DUCATI_TRACK -> drawDucatiTrackTheme(state, canvas)
                HUDThemeStyle.KINETIK_RED -> drawKinetikRedTheme(state, canvas)
                HUDThemeStyle.DAYLIGHT_PRO -> drawDaylightProTheme(state, canvas)
                HUDThemeStyle.PURE_GT -> drawPureGTTheme(state, canvas)
                HUDThemeStyle.SCUDERIA_YELLOW -> drawScuderiaYellowTheme(state, canvas)
                HUDThemeStyle.WARP_TUNNEL -> drawWarpTunnelTheme(state, canvas)
                HUDThemeStyle.BLADE_SPORT -> drawBladeSportTheme(state, canvas)
                HUDThemeStyle.APEX_DIAL -> drawApexDialTheme(state, canvas)
                HUDThemeStyle.CYBER_SPORT -> drawCyberSportTheme(state, canvas)
                HUDThemeStyle.HYPERDRIVE -> drawHyperdriveTheme(state, canvas)
                HUDThemeStyle.INTERSTELLAR_WARP -> drawInterstellarWarpTheme(state, canvas)
                HUDThemeStyle.CLASSIC_TWIN_DIAL -> drawClassicTwinDialTheme(state, canvas)
                HUDThemeStyle.MOON -> drawMoonTheme(state, canvas)
                HUDThemeStyle.LIGHT_DOTS -> drawLightDotsTheme(state, canvas)
                HUDThemeStyle.POCKET_ARCADE -> drawPocketArcadeTheme(state, canvas)
                HUDThemeStyle.COIN_OP -> drawCoinOpTheme(state, canvas)
                HUDThemeStyle.WINDLINE -> drawWindlineTheme(state, canvas)
                HUDThemeStyle.ORBITAL_POST -> drawOrbitalPostTheme(state, canvas)
            }

            // 3.4 全主题统一左上角高德导航窗（无内建专属小地图的主题按 navWindowMode 统一叠加）
            if (!state.themeStyle.hasBuiltInStyledMiniMap && state.shouldShowNavWindow) {
                drawHotPlugNavOverlay(state, canvas)
            }

            // 3.5 高德天气下雨提醒无框横幅（12 秒渐隐 / 10 分钟复现，严格避让顶栏、左上导航窗与右上九号悬浮卡）
            val weatherBannerAlpha = state.weatherState.bannerAlpha(state.nowUptime).toFloat()
            if (weatherBannerAlpha > 0.01f) {
                drawWeatherAlertBanner(state.weatherState, weatherBannerAlpha, state, canvas)
            }

            // 3.6 原厂胎压/胎温紧凑无框副条（仅在收到实车有效传感器数据时绘制，无传感器零像素占位）
            val tp = state.tirePressure
            if (tp != null && tp.hasSamples) {
                drawCompactTirePressureStrip(
                    tp = tp,
                    state = state,
                    yOffset = if (weatherBannerAlpha > 0.01f) 78f else 50f,
                    canvas = canvas
                )
            }

            // 3.7 全主题通用「实时功率波形浮窗」（默认关闭，严格位于九号右上安全区下方）
            if (state.showPowerWaveformCard) {
                drawPowerWaveformOverlay(state, canvas)
            }

            // 4. 硬安全区守卫：九号避让模式下强制清理顶部原生栏与右上悬浮卡区域，确保全主题零像素越界
            if (state.safeAreaMode == HUDSafeAreaMode.NINEBOT_AVOIDANCE) {
                s.fillPaint.shader = null
                s.fillPaint.clearShadowLayer()
                s.fillPaint.color = FighterHUDTheme.PURE_BLACK
                canvas.drawRect(0f, 0f, FighterHUDTheme.BASE_WIDTH, FighterHUDTheme.NINEBOT_TOP_SAFE_HEIGHT, s.fillPaint)
                canvas.drawRect(FighterHUDTheme.NINEBOT_TOP_RIGHT_SAFE_RECT, s.fillPaint)
            }
        } finally {
            canvas.restore()
        }
    }

    // MARK: - Shared Overlays (Unified Nav / Rain Banner / Tire Pressure)

    /** 全主题统一左上角高德导航视口（固定在左上角、统一 216×204 分辨率，严格避让九号顶栏与右上悬浮卡） */
    internal fun drawHotPlugNavOverlay(state: HUDRenderState, canvas: Canvas) {
        val rect = FighterHUDTheme.UNIFIED_NAV_OVERLAY_RECT
        val accent = state.themeStyle.accentHex.toInt()
        val s = scratch

        // 背后先垫纯黑渐变暗角，避免底层表盘线条透出干扰路标阅读
        s.rectF.set(rect.left - 8f, rect.top - 6f, rect.right + 8f, rect.bottom + 6f)
        s.fillPaint.shader = null
        s.fillPaint.clearShadowLayer()
        s.fillPaint.color = FighterHUDTheme.argb(0x000000, 0.88f)
        canvas.drawRoundRect(s.rectF, 16f, 16f, s.fillPaint)

        drawThemedMiniMapViewport(
            state = state,
            rect = rect,
            style = MiniMapStyle(
                accentColor = accent,
                borderColor = FighterHUDTheme.argb(0x000000, 0f),
                isLight = false,
                isCircular = false,
                cornerRadius = 12f
            ),
            canvas = canvas
        )
    }

    private fun drawWeatherAlertBanner(
        weather: WeatherHUDState,
        alpha: Float,
        state: HUDRenderState,
        canvas: Canvas
    ) {
        val s = scratch
        val bannerLeft = 236f
        val bannerTop = 48f
        val bannerW = 372f
        val bannerH = 24f
        val isLight = state.themeStyle.prefersLightMap
        val isHeavy = weather.liveWeather.contains("暴雨") ||
            weather.liveWeather.contains("雷") ||
            weather.liveWeather.contains("冰雹") ||
            weather.alertText.contains("暴雨")

        val bgColor = when {
            isHeavy -> FighterHUDTheme.argb(0xD97706, 0.90f * alpha)
            isLight -> FighterHUDTheme.argb(0x0284C7, 0.90f * alpha)
            else -> FighterHUDTheme.argb(0x0C4A6E, 0.88f * alpha)
        }
        s.rectF.set(bannerLeft, bannerTop, bannerLeft + bannerW, bannerTop + bannerH)
        s.fillPaint.shader = null
        s.fillPaint.clearShadowLayer()
        s.fillPaint.color = bgColor
        canvas.drawRoundRect(s.rectF, 12f, 12f, s.fillPaint)

        s.strokePaint.shader = null
        s.strokePaint.clearShadowLayer()
        s.strokePaint.pathEffect = null
        s.strokePaint.color = FighterHUDTheme.argb(if (isHeavy) 0xFDE047 else 0x38BDF8, 0.72f * alpha)
        s.strokePaint.strokeWidth = 1.0f
        canvas.drawRoundRect(s.rectF, 12f, 12f, s.strokePaint)

        drawText(
            text = weather.alertText,
            x = bannerLeft + bannerW * 0.5f,
            y = bannerTop + 4.5f,
            style = FighterHUDTheme.FontStyle.SEMIBOLD_UI,
            size = 12f,
            color = FighterHUDTheme.withAlpha(FighterHUDTheme.HUD_WHITE, alpha),
            alignment = TextAlignment.CENTER,
            canvas = canvas,
            maxWidth = bannerW - 18f
        )
    }

    private fun drawCompactTirePressureStrip(
        tp: TirePressureReading,
        state: HUDRenderState,
        yOffset: Float = 50f,
        canvas: Canvas
    ) {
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
        val isLight = state.themeStyle.prefersLightMap
        val s = scratch
        val pillLeft = 294f
        val pillW = 260f
        val pillH = 22f

        val bgColor = when {
            isAlert -> FighterHUDTheme.argb(0xDC2626, 0.85f)
            isLight -> FighterHUDTheme.argb(0x0F172A, 0.10f)
            else -> FighterHUDTheme.argb(0x0B1220, 0.72f)
        }
        s.rectF.set(pillLeft, yOffset, pillLeft + pillW, yOffset + pillH)
        s.fillPaint.shader = null
        s.fillPaint.clearShadowLayer()
        s.fillPaint.color = bgColor
        canvas.drawRoundRect(s.rectF, 11f, 11f, s.fillPaint)

        val textColor = when {
            isAlert -> FighterHUDTheme.HUD_WHITE
            isLight -> FighterHUDTheme.argb(0x0F172A)
            else -> FighterHUDTheme.argb(0x7DD3FC)
        }
        drawText(
            text = text,
            x = pillLeft + pillW * 0.5f,
            y = yOffset + 3.5f,
            style = FighterHUDTheme.FontStyle.SEMIBOLD_UI,
            size = 12f,
            color = textColor,
            alignment = TextAlignment.CENTER,
            canvas = canvas
        )
    }

    // MARK: - Ambient Glow

    private fun drawCenterAmbientGlow(state: HUDRenderState, canvas: Canvas) {
        val s = scratch
        canvas.save()
        canvas.clipRect(230f, 46f, 614f, 278f)
        val glowColor = if (state.isRedline) {
            FighterHUDTheme.argb(0xFF1F4B, 0.20f)
        } else {
            FighterHUDTheme.argb(0x00C8FF, 0.10f)
        }
        val transparent = FighterHUDTheme.argb(0x000000, 0f)
        s.fillPaint.clearShadowLayer()
        s.fillPaint.shader = RadialGradient(
            424f, 158f, 175f,
            intArrayOf(glowColor, glowColor, transparent),
            floatArrayOf(0f, 8f / 175f, 1f),
            Shader.TileMode.CLAMP
        )
        canvas.drawCircle(424f, 158f, 175f, s.fillPaint)
        s.fillPaint.shader = null
        canvas.restore()
    }

    // MARK: - Left Navigation Viewport

    private fun drawLeftNavigationViewport(state: HUDRenderState, canvas: Canvas) {
        val rect = FighterHUDTheme.LEFT_NAV_RECT
        val s = scratch

        // 顶部无框航电边角微发光短横线
        s.fillPaint.shader = null
        s.fillPaint.clearShadowLayer()
        s.fillPaint.color = FighterHUDTheme.argb(0x00E5FF, 0.24f)
        canvas.drawRect(rect.left + 2f, rect.top - 1.5f, rect.left + 38f, rect.top + 3.7f, s.fillPaint)
        canvas.drawRect(rect.right - 38f, rect.top - 1.5f, rect.right - 2f, rect.top + 3.7f, s.fillPaint)
        s.fillPaint.color = FighterHUDTheme.argb(0x00E5FF, 0.80f)
        canvas.drawRect(rect.left + 4f, rect.top, rect.left + 36f, rect.top + 2.2f, s.fillPaint)
        canvas.drawRect(rect.right - 36f, rect.top, rect.right - 4f, rect.top + 2.2f, s.fillPaint)
        s.fillPaint.clearShadowLayer()

        if (state.navDisplayMode == NavDisplayMode.SIMPLE_ARROW && state.navState.isNavigating) {
            drawSimpleNavViewport(state, rect, canvas)
            return
        }

        // 暗黑街景 / 自由巡航战术雷达卡片底板
        val cardLeft = rect.left
        val cardTop = rect.top + 6f
        val cardRight = rect.right
        val cardBottom = rect.bottom
        val cardWidth = cardRight - cardLeft
        val cardMidX = (cardLeft + cardRight) * 0.5f

        canvas.save()
        s.clipPath.reset()
        s.rectF.set(cardLeft, cardTop, cardRight, cardBottom)
        s.clipPath.addRoundRect(s.rectF, 14f, 14f, Path.Direction.CW)
        canvas.clipPath(s.clipPath)

        // 渐变底色（上部近黑，中下部深海午夜蓝）
        s.fillPaint.clearShadowLayer()
        s.fillPaint.shader = LinearGradient(
            cardMidX, cardTop, cardMidX, cardBottom,
            intArrayOf(FighterHUDTheme.argb(0x030710, 0.96f), FighterHUDTheme.argb(0x061020, 0.96f)),
            floatArrayOf(0f, 1f),
            Shader.TileMode.CLAMP
        )
        canvas.drawRect(cardLeft, cardTop, cardRight, cardBottom, s.fillPaint)
        s.fillPaint.shader = null

        // 1. 地图或雷达视口区域（含地图旋转、电光路线、战术雷达圈、战机箭头与红 N）
        val mapRect = RectF(cardLeft, cardTop + 58f, cardRight, cardBottom)
        drawMapOrRadarArea(state, mapRect, canvas)

        // 顶部渐暗遮罩，让转向大字与路名清晰浮现
        s.fillPaint.shader = LinearGradient(
            cardMidX, cardTop, cardMidX, cardTop + 76f,
            intArrayOf(
                FighterHUDTheme.argb(0x000000, 0.95f),
                FighterHUDTheme.argb(0x000000, 0.65f),
                FighterHUDTheme.argb(0x000000, 0f)
            ),
            floatArrayOf(0f, 0.55f, 1f),
            Shader.TileMode.CLAMP
        )
        canvas.drawRect(cardLeft, cardTop, cardRight, cardTop + 76f, s.fillPaint)

        // 底部渐暗遮罩，突出剩余里程与 ETA
        s.fillPaint.shader = LinearGradient(
            cardMidX, cardBottom - 34f, cardMidX, cardBottom,
            intArrayOf(FighterHUDTheme.argb(0x000000, 0f), FighterHUDTheme.argb(0x000000, 0.88f)),
            floatArrayOf(0f, 1f),
            Shader.TileMode.CLAMP
        )
        canvas.drawRect(cardLeft, cardBottom - 34f, cardRight, cardBottom, s.fillPaint)
        s.fillPaint.shader = null

        // 2. 顶部大字转向箭头 + 距离 + 路名
        val nav = state.navState
        if (nav.isNavigating) {
            drawManeuverIcon(
                type = nav.maneuver,
                left = cardLeft + 6f,
                top = cardTop + 12f,
                width = 34f,
                height = 34f,
                lineWidth = 4.2f,
                color = if (nav.isOffRoute) FighterHUDTheme.HUD_AMBER else FighterHUDTheme.HUD_CYAN,
                canvas = canvas
            )
            drawText(
                text = if (nav.isOffRoute) "偏航重算" else nav.formattedTurnDistance,
                x = cardLeft + 46f,
                y = cardTop + 6f,
                style = FighterHUDTheme.FontStyle.BOLD_DISPLAY,
                size = 25f,
                color = if (nav.isOffRoute) FighterHUDTheme.HUD_AMBER else FighterHUDTheme.HUD_WHITE,
                alignment = TextAlignment.LEFT,
                canvas = canvas,
                maxWidth = cardWidth - 52f
            )
            val subtitle = if (nav.roadName.isEmpty()) nav.actionText else "${nav.maneuver.chineseVerb} ${nav.roadName}"
            drawText(
                text = subtitle,
                x = cardLeft + 46f,
                y = cardTop + 37f,
                style = FighterHUDTheme.FontStyle.SEMIBOLD_UI,
                size = 13.5f,
                color = FighterHUDTheme.HUD_SOFT_WHITE,
                alignment = TextAlignment.LEFT,
                canvas = canvas,
                maxWidth = cardWidth - 50f
            )

            // 底部剩余里程与 ETA
            drawText(
                text = nav.formattedRemainingDistance,
                x = cardLeft + 8f,
                y = cardBottom - 22f,
                style = FighterHUDTheme.FontStyle.BOLD_DISPLAY,
                size = 13f,
                color = FighterHUDTheme.HUD_WHITE,
                alignment = TextAlignment.LEFT,
                canvas = canvas
            )
            drawText(
                text = if (nav.isWeakNetwork) "弱网雷达" else nav.formattedETA,
                x = cardRight - 8f,
                y = cardBottom - 22f,
                style = FighterHUDTheme.FontStyle.BOLD_DISPLAY,
                size = 13f,
                color = if (nav.isWeakNetwork) FighterHUDTheme.HUD_AMBER else FighterHUDTheme.HUD_CYAN,
                alignment = TextAlignment.RIGHT,
                canvas = canvas
            )
        } else {
            drawManeuverIcon(
                type = ManeuverType.STRAIGHT,
                left = cardLeft + 8f,
                top = cardTop + 12f,
                width = 28f,
                height = 32f,
                lineWidth = 3.8f,
                color = FighterHUDTheme.HUD_CYAN,
                canvas = canvas
            )
            drawText(
                text = "自由巡航",
                x = cardLeft + 44f,
                y = cardTop + 8f,
                style = FighterHUDTheme.FontStyle.BOLD_DISPLAY,
                size = 23f,
                color = FighterHUDTheme.HUD_WHITE,
                alignment = TextAlignment.LEFT,
                canvas = canvas
            )
            val headingInt = normalizedHeadingInt(state.headingDegrees)
            drawText(
                text = "航向 ${state.compassCardinal} ${headingInt}°",
                x = cardLeft + 44f,
                y = cardTop + 37f,
                style = FighterHUDTheme.FontStyle.SEMIBOLD_UI,
                size = 13.5f,
                color = FighterHUDTheme.HUD_SOFT_WHITE,
                alignment = TextAlignment.LEFT,
                canvas = canvas
            )

            drawText(
                text = state.cyclingRouteMode.title,
                x = cardLeft + 8f,
                y = cardBottom - 22f,
                style = FighterHUDTheme.FontStyle.SEMIBOLD_UI,
                size = 12f,
                color = FighterHUDTheme.HUD_SOFT_WHITE,
                alignment = TextAlignment.LEFT,
                canvas = canvas
            )
            drawText(
                text = "待设导航",
                x = cardRight - 8f,
                y = cardBottom - 22f,
                style = FighterHUDTheme.FontStyle.MEDIUM_UI,
                size = 12f,
                color = FighterHUDTheme.HUD_LABEL_GRAY,
                alignment = TextAlignment.RIGHT,
                canvas = canvas
            )
        }

        canvas.restore()
    }

    private fun drawSimpleNavViewport(state: HUDRenderState, rect: RectF, canvas: Canvas) {
        val nav = state.navState
        val centerX = rect.centerX()
        val s = scratch

        // 超大发光转向箭头背景光晕
        val glowCenterY = rect.top + 62f
        s.fillPaint.clearShadowLayer()
        s.fillPaint.shader = RadialGradient(
            centerX, glowCenterY, 56f,
            intArrayOf(
                FighterHUDTheme.argb(0x00E5FF, 0.22f),
                FighterHUDTheme.argb(0x00E5FF, 0.22f),
                FighterHUDTheme.argb(0x00E5FF, 0f)
            ),
            floatArrayOf(0f, 6f / 56f, 1f),
            Shader.TileMode.CLAMP
        )
        canvas.drawCircle(centerX, glowCenterY, 56f, s.fillPaint)
        s.fillPaint.shader = null

        drawManeuverIcon(
            type = nav.maneuver,
            left = centerX - 34f,
            top = rect.top + 26f,
            width = 68f,
            height = 68f,
            lineWidth = 7.5f,
            color = if (nav.isOffRoute) FighterHUDTheme.HUD_AMBER else FighterHUDTheme.HUD_CYAN,
            canvas = canvas
        )

        drawText(
            text = if (nav.isOffRoute) "偏航重算" else nav.formattedTurnDistance,
            x = centerX,
            y = rect.top + 108f,
            style = FighterHUDTheme.FontStyle.BOLD_DISPLAY,
            size = 34f,
            color = FighterHUDTheme.HUD_WHITE,
            alignment = TextAlignment.CENTER,
            canvas = canvas
        )

        // 精致青色分隔线
        s.fillPaint.color = FighterHUDTheme.argb(0x00E5FF, 0.22f)
        canvas.drawRect(centerX - 50f, rect.top + 158f, centerX + 50f, rect.top + 159.2f, s.fillPaint)

        drawText(
            text = nav.formattedRemainingDistance,
            x = centerX,
            y = rect.top + 168f,
            style = FighterHUDTheme.FontStyle.BOLD_DISPLAY,
            size = 22f,
            color = FighterHUDTheme.HUD_CYAN,
            alignment = TextAlignment.CENTER,
            canvas = canvas
        )
    }

    private fun drawMapOrRadarArea(state: HUDRenderState, rect: RectF, canvas: Canvas) {
        val s = scratch
        canvas.save()
        canvas.clipRect(rect)

        val nav = state.navState
        val riderX = rect.centerX()
        val riderY = rect.top + rect.height() * 0.64f
        val headingRad = state.headingDegrees * PI / 180.0
        val mapBitmap = nav.mapSnapshotBitmap

        if (nav.isNavigating && !nav.isWeakNetwork && mapBitmap != null && !mapBitmap.isRecycled) {
            // 绘制航向朝上的暗黑街景底图（Android Canvas 为 top-down，无需 Y 轴翻转）
            canvas.save()
            canvas.translate(riderX, riderY)
            canvas.rotate(-state.headingDegrees.toFloat())
            val halfSize = 145f // drawSize = 290
            s.rectF.set(-halfSize, -halfSize, halfSize, halfSize)
            canvas.drawBitmap(mapBitmap, null, s.rectF, s.bitmapPaint)
            canvas.restore()
        } else {
            drawTacticalRadarGrid(riderX, riderY, headingRad, state.animationTime, nav.isNavigating, canvas)
        }

        // 若处于导航中，叠加高对比发光青色矢量路线
        val origin = nav.currentLocationGCJ02
        if (nav.isNavigating && origin != null && nav.upcomingPolylineGCJ02.size >= 2) {
            val mpp = max(0.5, nav.mapMetersPerPixel)
            val cosH = cos(headingRad)
            val sinH = sin(headingRad)
            s.path.reset()
            var count = 0
            for (coord in nav.upcomingPolylineGCJ02) {
                val (east, north) = CoordinateTransform.localOffsetMeters(origin, coord)
                val rightMeters = east * cosH - north * sinH
                val forwardMeters = east * sinH + north * cosH
                val px = riderX + (rightMeters / mpp).toFloat()
                val py = riderY - (forwardMeters / mpp).toFloat()
                if (count == 0) s.path.moveTo(px, py) else s.path.lineTo(px, py)
                count++
            }
            if (count >= 2) {
                s.strokePaint.shader = null
                s.strokePaint.pathEffect = null
                s.strokePaint.strokeCap = Paint.Cap.ROUND
                s.strokePaint.strokeJoin = Paint.Join.ROUND

                // 外层霓虹泛光
                s.strokePaint.clearShadowLayer()
                s.strokePaint.color = FighterHUDTheme.argb(0x00E5FF, 0.24f)
                s.strokePaint.strokeWidth = 14f
                canvas.drawPath(s.path, s.strokePaint)

                // 主青色电光带
                s.strokePaint.color = FighterHUDTheme.HUD_CYAN
                s.strokePaint.strokeWidth = 5.5f
                canvas.drawPath(s.path, s.strokePaint)

                // 内芯冰白高亮
                s.strokePaint.clearShadowLayer()
                s.strokePaint.color = FighterHUDTheme.argb(0xE0FFFF, 0.95f)
                s.strokePaint.strokeWidth = 2.2f
                canvas.drawPath(s.path, s.strokePaint)
            }
        }

        // 红色指北标记 N（随车头航向实时旋转）
        val northRadius = 54f
        val northX = riderX - sin(headingRad).toFloat() * northRadius
        val northY = riderY - cos(headingRad).toFloat() * northRadius
        drawText(
            text = "N",
            x = northX,
            y = northY - 6f,
            style = FighterHUDTheme.FontStyle.BOLD_DISPLAY,
            size = 12f,
            color = FighterHUDTheme.HUD_CRIMSON,
            alignment = TextAlignment.CENTER,
            canvas = canvas
        )

        // 战机机头光标（白色内芯 + 发光青色描边）
        drawFighterCursor(riderX, riderY, canvas)

        canvas.restore()
    }

    private fun drawTacticalRadarGrid(
        centerX: Float,
        centerY: Float,
        headingRad: Double,
        animationTime: Double,
        isNavigating: Boolean,
        canvas: Canvas
    ) {
        val s = scratch

        // 同心雷达距离环（201.6° -> 338.4°，sweep = +136.8° 向上圆弧）
        s.strokePaint.shader = null
        s.strokePaint.clearShadowLayer()
        s.strokePaint.pathEffect = null
        s.strokePaint.strokeCap = Paint.Cap.BUTT
        s.strokePaint.color = FighterHUDTheme.argb(0x00D8FF, 0.22f)
        s.strokePaint.strokeWidth = 1.0f
        val startDeg = (1.12 * 180.0).toFloat()
        val sweepDeg = ((1.88 - 1.12) * 180.0).toFloat()
        for (radius in floatArrayOf(36f, 72f, 108f)) {
            s.ovalF.set(centerX - radius, centerY - radius, centerX + radius, centerY + radius)
            canvas.drawArc(s.ovalF, startDeg, sweepDeg, false, s.strokePaint)
        }

        // 旋转十字方位线
        canvas.save()
        canvas.translate(centerX, centerY)
        canvas.rotate((-headingRad * 180.0 / PI).toFloat())
        s.strokePaint.color = FighterHUDTheme.argb(0x00C8FF, 0.14f)
        s.strokePaint.strokeWidth = 1.0f
        canvas.drawLine(-120f, 0f, 120f, 0f, s.strokePaint)
        canvas.drawLine(0f, -120f, 0f, 120f, s.strokePaint)
        canvas.restore()

        // 前方柔和扇形扫描光束
        val sway = sin(animationTime * 1.4).toFloat() * if (isNavigating) 0.04f else 0.12f
        val beamAngleDeg = ((-PI / 2.0 + sway) * 180.0 / PI).toFloat()
        val halfSpanDeg = (0.34 * 180.0 / PI).toFloat()
        s.path.reset()
        s.path.moveTo(centerX, centerY)
        s.ovalF.set(centerX - 64f, centerY - 64f, centerX + 64f, centerY + 64f)
        s.path.arcTo(s.ovalF, beamAngleDeg - halfSpanDeg, halfSpanDeg * 2f)
        s.path.close()

        canvas.save()
        canvas.clipPath(s.path)
        s.fillPaint.clearShadowLayer()
        s.fillPaint.shader = RadialGradient(
            centerX, centerY, 64f,
            intArrayOf(
                FighterHUDTheme.argb(0x00E5FF, 0.30f),
                FighterHUDTheme.argb(0x00E5FF, 0.30f),
                FighterHUDTheme.argb(0x00E5FF, 0f)
            ),
            floatArrayOf(0f, 4f / 64f, 1f),
            Shader.TileMode.CLAMP
        )
        canvas.drawCircle(centerX, centerY, 64f, s.fillPaint)
        s.fillPaint.shader = null
        canvas.restore()
    }

    private fun drawFighterCursor(centerX: Float, centerY: Float, canvas: Canvas) {
        val s = scratch
        s.path.reset()
        s.path.moveTo(centerX, centerY - 14f)
        s.path.lineTo(centerX + 10f, centerY + 10f)
        s.path.lineTo(centerX, centerY + 5f)
        s.path.lineTo(centerX - 10f, centerY + 10f)
        s.path.close()

        s.strokePaint.shader = null
        s.strokePaint.clearShadowLayer()
        s.strokePaint.color = FighterHUDTheme.argb(0x00E5FF, 0.32f)
        s.strokePaint.strokeWidth = 5.5f
        canvas.drawPath(s.path, s.strokePaint)

        s.fillPaint.shader = null
        s.fillPaint.clearShadowLayer()
        s.fillPaint.color = FighterHUDTheme.HUD_WHITE
        canvas.drawPath(s.path, s.fillPaint)

        s.strokePaint.shader = null
        s.strokePaint.clearShadowLayer()
        s.strokePaint.pathEffect = null
        s.strokePaint.strokeJoin = Paint.Join.MITER
        s.strokePaint.color = FighterHUDTheme.HUD_CYAN
        s.strokePaint.strokeWidth = 2.0f
        canvas.drawPath(s.path, s.strokePaint)
    }

    // MARK: - Right Standalone BMS Pod (Only in Phone Standalone Mode)

    internal fun drawRightStandaloneBMSPod(state: HUDRenderState, canvas: Canvas) {
        val rect = FighterHUDTheme.RIGHT_STANDALONE_POD_RECT
        val s = scratch

        // 顶部对称航电微发光短横线
        val accent = if (state.bmsHasAlarm) FighterHUDTheme.HUD_CRIMSON else FighterHUDTheme.HUD_CYAN
        s.fillPaint.shader = null
        s.fillPaint.clearShadowLayer()
        s.fillPaint.color = FighterHUDTheme.withAlpha(accent, 0.25f)
        canvas.drawRect(rect.left + 2f, rect.top - 1.5f, rect.left + 38f, rect.top + 3.7f, s.fillPaint)
        canvas.drawRect(rect.right - 38f, rect.top - 1.5f, rect.right - 2f, rect.top + 3.7f, s.fillPaint)
        s.fillPaint.color = FighterHUDTheme.withAlpha(accent, 0.82f)
        canvas.drawRect(rect.left + 4f, rect.top, rect.left + 36f, rect.top + 2.2f, s.fillPaint)
        canvas.drawRect(rect.right - 36f, rect.top, rect.right - 4f, rect.top + 2.2f, s.fillPaint)
        s.fillPaint.clearShadowLayer()

        val cardLeft = rect.left
        val cardTop = rect.top + 6f
        val cardRight = rect.right
        val cardBottom = rect.bottom
        val cardMidX = (cardLeft + cardRight) * 0.5f
        val cardW = cardRight - cardLeft

        s.rectF.set(cardLeft, cardTop, cardRight, cardBottom)
        s.fillPaint.color = FighterHUDTheme.argb(0x060E1C, 0.92f)
        canvas.drawRoundRect(s.rectF, 14f, 14f, s.fillPaint)

        s.strokePaint.shader = null
        s.strokePaint.clearShadowLayer()
        s.strokePaint.pathEffect = null
        s.strokePaint.color = FighterHUDTheme.argb(0x00E5FF, 0.16f)
        s.strokePaint.strokeWidth = 1.0f
        canvas.drawRoundRect(s.rectF, 14f, 14f, s.strokePaint)

        drawText(
            text = if (state.bmsConnected) "YYBMS 电池遥测" else "YYBMS 未连接",
            x = cardLeft + 12f,
            y = cardTop + 10f,
            style = FighterHUDTheme.FontStyle.BOLD_DISPLAY,
            size = 13.5f,
            color = if (state.bmsHasAlarm) FighterHUDTheme.HUD_CRIMSON else FighterHUDTheme.HUD_CYAN,
            alignment = TextAlignment.LEFT,
            canvas = canvas
        )

        val currentText = state.currentAmps?.let { String.format(Locale.US, "%+.1f A", it) } ?: "-- A"
        val mosText = state.mosTemperatureC?.let { String.format(Locale.US, "%.0f°C", it) } ?: "--°C"
        val battText = state.maxBatteryTemperatureC?.let { String.format(Locale.US, "%.0f°C", it) } ?: "--°C"
        val deltaText = state.cellDeltaVolts?.let { String.format(Locale.US, "%.0f mV", it * 1000.0) } ?: "-- mV"

        val rowLabels = arrayOf("实时电流", "MOS 温度", "电芯温度", "单体压差")
        val rowValues = arrayOf(currentText, mosText, battText, deltaText)
        val rowColors = intArrayOf(
            if ((state.currentAmps ?: 0.0) < -0.5) FighterHUDTheme.HUD_EMERALD else FighterHUDTheme.HUD_WHITE,
            if ((state.mosTemperatureC ?: 0.0) >= 65.0) FighterHUDTheme.HUD_AMBER else FighterHUDTheme.HUD_SOFT_WHITE,
            if ((state.maxBatteryTemperatureC ?: 0.0) >= 50.0) FighterHUDTheme.HUD_AMBER else FighterHUDTheme.HUD_SOFT_WHITE,
            if ((state.cellDeltaVolts ?: 0.0) >= 0.08) FighterHUDTheme.HUD_AMBER else FighterHUDTheme.HUD_EMERALD
        )

        for (index in 0 until 4) {
            val y = cardTop + 42f + index * 34f
            drawText(
                text = rowLabels[index],
                x = cardLeft + 12f,
                y = y,
                style = FighterHUDTheme.FontStyle.MEDIUM_UI,
                size = 12f,
                color = FighterHUDTheme.HUD_LABEL_GRAY,
                alignment = TextAlignment.LEFT,
                canvas = canvas
            )
            drawText(
                text = rowValues[index],
                x = cardRight - 12f,
                y = y - 2f,
                style = FighterHUDTheme.FontStyle.BOLD_DISPLAY,
                size = 16f,
                color = rowColors[index],
                alignment = TextAlignment.RIGHT,
                canvas = canvas
            )
        }

        val statusText = if (state.bmsHasAlarm) (state.bmsAlarmSummary ?: "保护告警") else "状态正常 · 只读保护"
        drawText(
            text = statusText,
            x = cardMidX,
            y = cardBottom - 22f,
            style = FighterHUDTheme.FontStyle.SEMIBOLD_UI,
            size = 11.5f,
            color = if (state.bmsHasAlarm) FighterHUDTheme.HUD_CRIMSON else FighterHUDTheme.HUD_EMERALD,
            alignment = TextAlignment.CENTER,
            canvas = canvas,
            maxWidth = cardW - 16f
        )
    }

    // MARK: - Center Primary Speed Cockpit

    private fun drawCenterSpeedCockpit(state: HUDRenderState, canvas: Canvas) {
        val centerX = 424f

        // 1. 顶部居中时间（避让 y: 0..<44 原生栏）
        drawText(
            text = formatTime(state.timestampMillis),
            x = centerX,
            y = 49f,
            style = FighterHUDTheme.FontStyle.BOLD_DISPLAY,
            size = 18f,
            color = FighterHUDTheme.HUD_SOFT_WHITE,
            alignment = TextAlignment.CENTER,
            canvas = canvas
        )

        if (state.bmsHasAlarm) {
            drawText(
                text = "⚠ BMS 保护告警",
                x = centerX,
                y = 70f,
                style = FighterHUDTheme.FontStyle.BOLD_DISPLAY,
                size = 11f,
                color = FighterHUDTheme.HUD_CRIMSON,
                alignment = TextAlignment.CENTER,
                canvas = canvas
            )
        }

        // 2. 两侧战机垂直俯仰速度标尺（x = 258 与 x = 590）
        val speedFraction = (state.speedKmh / state.maxSpeedScale.kmh.toDouble()).toFloat().coerceIn(0f, 1f)
        drawVerticalPitchLadder(258f, isLeft = true, fraction = speedFraction, isRedline = state.isRedline, canvas = canvas)
        drawVerticalPitchLadder(590f, isLeft = false, fraction = speedFraction, isRedline = state.isRedline, canvas = canvas)

        // 3. 超大斜体实时速度数字
        val speedText = max(0, state.speedKmh.safeRoundToInt()).toString()
        val digitColor = if (state.isRedline) FighterHUDTheme.HUD_REDLINE_WHITE else FighterHUDTheme.HUD_WHITE
        val glowColor = if (state.isRedline) {
            FighterHUDTheme.argb(0xFF204E, 0.78f)
        } else {
            FighterHUDTheme.argb(0x00D8FF, 0.36f)
        }

        drawText(
            text = speedText,
            x = centerX,
            y = 76f,
            style = FighterHUDTheme.FontStyle.HEAVY_ITALIC_DISPLAY,
            size = 132f,
            color = digitColor,
            alignment = TextAlignment.CENTER,
            canvas = canvas,
            shadowRadius = if (state.isRedline) 20f else 12f,
            shadowColor = glowColor
        )

        // 4. KM/H 单位
        drawText(
            text = "K M / H",
            x = centerX,
            y = 215f,
            style = FighterHUDTheme.FontStyle.BOLD_ITALIC_UI,
            size = 13f,
            color = if (state.isRedline) FighterHUDTheme.argb(0xFF8FA6) else FighterHUDTheme.HUD_SUBTEXT,
            alignment = TextAlignment.CENTER,
            canvas = canvas
        )
    }

    private fun drawVerticalPitchLadder(
        x: Float,
        isLeft: Boolean,
        fraction: Float,
        isRedline: Boolean,
        canvas: Canvas
    ) {
        val s = scratch
        val topY = 82f
        val bottomY = 232f
        val height = bottomY - topY
        val redlineBottomY = topY + height * 0.22f
        val tickDir = if (isLeft) 1f else -1f

        s.strokePaint.shader = null
        s.strokePaint.clearShadowLayer()
        s.strokePaint.pathEffect = null
        s.strokePaint.strokeCap = Paint.Cap.ROUND

        // 底槽轨道（下方深灰，上方红线警告段暗红）
        s.strokePaint.color = FighterHUDTheme.argb(0x313D50)
        s.strokePaint.strokeWidth = 3.0f
        canvas.drawLine(x, bottomY, x, redlineBottomY, s.strokePaint)

        s.strokePaint.color = FighterHUDTheme.argb(0x7A2038)
        canvas.drawLine(x, redlineBottomY, x, topY, s.strokePaint)

        // 水平俯仰刻度线（8 格）
        val ticks = 8
        for (i in 0..ticks) {
            val t = i.toFloat() / ticks.toFloat()
            val y = bottomY - t * height
            val isMajor = i % 2 == 0
            val len = if (isMajor) 13f else 8f
            val isLit = t <= fraction + 0.01f
            val inRed = t >= 0.78f

            s.strokePaint.color = when {
                isLit -> if (isRedline) FighterHUDTheme.HUD_CRIMSON else FighterHUDTheme.HUD_CYAN
                inRed -> FighterHUDTheme.argb(0x7A2038)
                else -> FighterHUDTheme.argb(0x364458)
            }
            s.strokePaint.strokeWidth = if (isMajor) 2.0f else 1.3f
            canvas.drawLine(x, y, x + tickDir * len, y, s.strokePaint)
        }

        // 动态填充光柱
        val fillHeight = height * fraction
        if (fillHeight > 1f) {
            val fillTopY = bottomY - fillHeight
            val activeColor = if (isRedline) FighterHUDTheme.HUD_CRIMSON else FighterHUDTheme.HUD_CYAN
            s.strokePaint.clearShadowLayer()
            s.strokePaint.color = FighterHUDTheme.withAlpha(activeColor, 0.28f)
            s.strokePaint.strokeWidth = 7.5f
            canvas.drawLine(x, bottomY, x, fillTopY, s.strokePaint)
            s.strokePaint.color = activeColor
            s.strokePaint.strokeWidth = 3.6f
            canvas.drawLine(x, bottomY, x, fillTopY, s.strokePaint)
        }

        // 白色内指俯仰三角形游标
        val pointerY = bottomY - fillHeight
        val tipX = x + tickDir * 19f
        val baseX = x + tickDir * 11f
        s.path.reset()
        s.path.moveTo(tipX, pointerY)
        s.path.lineTo(baseX, pointerY - 5f)
        s.path.lineTo(baseX, pointerY + 5f)
        s.path.close()
        s.fillPaint.shader = null
        s.fillPaint.clearShadowLayer()
        s.fillPaint.color = FighterHUDTheme.HUD_WHITE
        canvas.drawPath(s.path, s.fillPaint)
    }

    // MARK: - Dedicated Longitudinal Acceleration HUD Strip

    private fun drawAccelerationHUDStrip(state: HUDRenderState, canvas: Canvas) {
        val s = scratch
        val centerX = 424f
        val stripY = 248f
        val halfBarWidth = 82f
        val barHeight = 5.0f

        val g = state.longitudinalG.coerceIn(-1.0, 1.0)
        val normalized = (g / 0.65).toFloat().coerceIn(-1f, 1f)
        val isAccelerating = g > 0.03
        val isBraking = g < -0.03

        // 左侧 BRAKE 与右侧 ACCEL 航电状态微标
        drawText(
            text = "BRAKE",
            x = centerX - halfBarWidth - 8f,
            y = stripY - 5f,
            style = FighterHUDTheme.FontStyle.BOLD_DISPLAY,
            size = 9.5f,
            color = if (isBraking) FighterHUDTheme.HUD_CRIMSON else FighterHUDTheme.argb(0x46566B),
            alignment = TextAlignment.RIGHT,
            canvas = canvas
        )
        drawText(
            text = "ACCEL",
            x = centerX + halfBarWidth + 8f,
            y = stripY - 5f,
            style = FighterHUDTheme.FontStyle.BOLD_DISPLAY,
            size = 9.5f,
            color = if (isAccelerating) {
                if (g > 0.35) FighterHUDTheme.HUD_AMBER else FighterHUDTheme.HUD_CYAN
            } else {
                FighterHUDTheme.argb(0x46566B)
            },
            alignment = TextAlignment.LEFT,
            canvas = canvas
        )

        // 双向指示条底槽
        s.fillPaint.shader = null
        s.fillPaint.clearShadowLayer()
        s.fillPaint.color = FighterHUDTheme.argb(0x131C2B)
        s.rectF.set(centerX - halfBarWidth, stripY - barHeight * 0.5f, centerX + halfBarWidth, stripY + barHeight * 0.5f)
        canvas.drawRoundRect(s.rectF, barHeight * 0.5f, barHeight * 0.5f, s.fillPaint)

        // 刻度细线（左右 50% 参照点）
        s.fillPaint.color = FighterHUDTheme.argb(0x2B3B52)
        canvas.drawRect(centerX - halfBarWidth * 0.5f, stripY - 4f, centerX - halfBarWidth * 0.5f + 1f, stripY + 4f, s.fillPaint)
        canvas.drawRect(centerX + halfBarWidth * 0.5f, stripY - 4f, centerX + halfBarWidth * 0.5f + 1f, stripY + 4f, s.fillPaint)

        // 动态加减速光条
        if (abs(normalized) > 0.02f) {
            val fillW = abs(normalized) * halfBarWidth
            if (normalized > 0f) {
                s.rectF.set(centerX, stripY - barHeight * 0.5f, centerX + fillW, stripY + barHeight * 0.5f)
            } else {
                s.rectF.set(centerX - fillW, stripY - barHeight * 0.5f, centerX, stripY + barHeight * 0.5f)
            }
            val fillColor = if (normalized > 0f) {
                if (normalized > 0.55f) FighterHUDTheme.HUD_AMBER else FighterHUDTheme.HUD_CYAN
            } else {
                if (normalized < -0.45f) FighterHUDTheme.HUD_CRIMSON else FighterHUDTheme.HUD_ORANGE
            }
            s.fillPaint.clearShadowLayer()
            s.fillPaint.color = fillColor
            canvas.drawRoundRect(s.rectF, barHeight * 0.5f, barHeight * 0.5f, s.fillPaint)
        }

        // 中央零位刻度线
        s.fillPaint.color = FighterHUDTheme.argb(0xCBD8E6, 0.85f)
        canvas.drawRect(centerX - 1f, stripY - 5f, centerX + 1f, stripY + 5f, s.fillPaint)

        // 实时加速度数字读数
        val valueStr = when (state.accelerationUnit) {
            AccelerationUnit.G_FORCE -> String.format(Locale.US, "%+.2f G", g)
            AccelerationUnit.METERS_PER_SECOND_SQUARED -> String.format(Locale.US, "%+.1f m/s²", g * 9.80665)
        }
        val valueColor = when {
            isBraking -> FighterHUDTheme.HUD_CRIMSON
            isAccelerating -> FighterHUDTheme.HUD_CYAN
            else -> FighterHUDTheme.HUD_SUBTEXT
        }
        drawText(
            text = valueStr,
            x = centerX,
            y = stripY + 7f,
            style = FighterHUDTheme.FontStyle.BOLD_DISPLAY,
            size = 11.5f,
            color = valueColor,
            alignment = TextAlignment.CENTER,
            canvas = canvas
        )
    }

    // MARK: - Swept-Wing Power Blade (Full-Width Inverted-V)

    private fun sweptWingX(u: Float, side: Float): Float {
        val c = u.coerceIn(0f, 1f)
        val inv = 1f - c
        val apexX = 424f
        val controlX = 424f + side * 214f
        val tipX = 424f + side * 408f
        return inv * inv * apexX + 2f * inv * c * controlX + c * c * tipX
    }

    private fun sweptWingY(u: Float, yOffset: Float = 0f): Float {
        val c = u.coerceIn(0f, 1f)
        val inv = 1f - c
        val apexY = 284f + yOffset
        val controlY = 304f + yOffset
        val tipY = 362f + yOffset
        return inv * inv * apexY + 2f * inv * c * controlY + c * c * tipY
    }

    private fun sweptWingThickness(u: Float): Float = 16.0f * (1.0f - 0.68f * u)

    private fun buildWingSegmentQuad(path: Path, u0: Float, u1: Float, side: Float) {
        path.reset()
        path.moveTo(sweptWingX(u0, side), sweptWingY(u0))
        path.lineTo(sweptWingX(u1, side), sweptWingY(u1))
        path.lineTo(sweptWingX(u1, side), sweptWingY(u1, sweptWingThickness(u1)))
        path.lineTo(sweptWingX(u0, side), sweptWingY(u0, sweptWingThickness(u0)))
        path.close()
    }

    private fun drawSweptWingPowerBlade(state: HUDRenderState, canvas: Canvas) {
        val s = scratch
        val power = state.powerWatts
        val isRegen = (power ?: 0) < -20
        val fillFraction = if (power != null) {
            if (isRegen) {
                (abs(power.toDouble()) / max(200.0, state.maxRegenWatts)).toFloat().coerceIn(0f, 1f)
            } else {
                (max(0.0, power.toDouble()) / max(500.0, state.maxPowerWatts)).toFloat().coerceIn(0f, 1f)
            }
        } else {
            0f
        }
        val peakFraction = (max(0.0, state.peakPowerWatts.toDouble()) / max(500.0, state.maxPowerWatts)).toFloat().coerceIn(0f, 1f)

        // 1. 全宽未激活掠翼暗槽（含翼尖暗红区标记）
        val segments = 32
        val overlap = 0.004f
        s.fillPaint.shader = null
        s.fillPaint.clearShadowLayer()
        val sides = floatArrayOf(-1f, 1f)
        for (side in sides) {
            for (i in 0 until segments) {
                val u0 = i.toFloat() / segments.toFloat()
                val u1 = min(1.0f, (i + 1).toFloat() / segments.toFloat() + overlap)
                buildWingSegmentQuad(s.path, u0, u1, side)
                s.fillPaint.color = if (u0 >= 0.78f) FighterHUDTheme.argb(0x4D1729) else FighterHUDTheme.argb(0x1E2837)
                canvas.drawPath(s.path, s.fillPaint)
            }
        }

        // 顶部细微高光脊线
        s.strokePaint.shader = null
        s.strokePaint.clearShadowLayer()
        s.strokePaint.pathEffect = null
        s.strokePaint.strokeCap = Paint.Cap.BUTT
        s.strokePaint.color = FighterHUDTheme.argb(0x7DA0C4, 0.45f)
        s.strokePaint.strokeWidth = 1.2f
        for (side in sides) {
            s.path.reset()
            s.path.moveTo(sweptWingX(0f, side), sweptWingY(0f))
            for (i in 1..24) {
                val u = i / 24f
                s.path.lineTo(sweptWingX(u, side), sweptWingY(u))
            }
            canvas.drawPath(s.path, s.strokePaint)
        }

        // 2. 渐隐体积光晕（6 层柔和向下回声弧线）
        if (fillFraction > 0.01f) {
            s.strokePaint.strokeWidth = 2.4f
            for (layer in 1..6) {
                val dy = layer * 6.5f
                val alpha = max(0.02f, 0.20f - layer * 0.028f)
                s.strokePaint.color = FighterHUDTheme.powerRampColor(fillFraction * 0.6f, isRegen, alpha)
                val steps = max(4, ceil(fillFraction * 28.0).toInt())
                for (side in sides) {
                    s.path.reset()
                    s.path.moveTo(sweptWingX(0f, side), sweptWingY(0f, sweptWingThickness(0f) + dy))
                    for (st in 1..steps) {
                        val u = min(fillFraction, st.toFloat() / steps.toFloat() * fillFraction)
                        s.path.lineTo(sweptWingX(u, side), sweptWingY(u, sweptWingThickness(u) + dy))
                    }
                    canvas.drawPath(s.path, s.strokePaint)
                }
            }
        }

        // 3. 激活态掠翼光刃分段着色
        if (fillFraction > 0.005f) {
            for (side in sides) {
                for (i in 0 until segments) {
                    val u0 = i.toFloat() / segments.toFloat()
                    val u1 = (i + 1).toFloat() / segments.toFloat()
                    if (u0 >= fillFraction) break
                    val clampedU1 = min(fillFraction, u1 + overlap)
                    buildWingSegmentQuad(s.path, u0, clampedU1, side)
                    val uMid = (u0 + min(fillFraction, u1)) * 0.5f
                    s.fillPaint.color = FighterHUDTheme.powerRampColor(uMid, isRegen, 1f)
                    canvas.drawPath(s.path, s.fillPaint)
                }
            }

            // 中央顶点冰白能量核心微光
            canvas.save()
            canvas.clipRect(340f, 274f, 508f, 354f)
            val c0 = FighterHUDTheme.argb(if (isRegen) 0xB8FFE0 else 0xE6FFFF, 0.55f)
            val c1 = FighterHUDTheme.argb(if (isRegen) 0x10E88A else 0x00E5FF, 0f)
            s.fillPaint.shader = RadialGradient(
                424f, 290f, 50f,
                intArrayOf(c0, c0, c1),
                floatArrayOf(0f, 2f / 50f, 1f),
                Shader.TileMode.CLAMP
            )
            canvas.drawCircle(424f, 290f, 50f, s.fillPaint)
            s.fillPaint.shader = null
            canvas.restore()
        }

        // 4. 双翼对称峰值停留白色游标
        val markerU = max(fillFraction, peakFraction)
        if (markerU > 0.03f) {
            s.strokePaint.color = FighterHUDTheme.HUD_WHITE
            s.strokePaint.strokeWidth = 2.6f
            s.strokePaint.strokeCap = Paint.Cap.ROUND
            s.strokePaint.clearShadowLayer()
            for (side in sides) {
                val tx = sweptWingX(markerU, side)
                val ty = sweptWingY(markerU, -3f)
                val by = sweptWingY(markerU, sweptWingThickness(markerU) + 4f)
                canvas.drawLine(tx, ty, tx, by, s.strokePaint)
            }
            s.strokePaint.clearShadowLayer()
        }

        // 5. 光刃下方居中大字实时功率（W）与峰值功率
        val powerText: String
        val powerColor: Int
        if (power != null) {
            powerText = power.toString()
            powerColor = when {
                isRegen -> FighterHUDTheme.HUD_EMERALD
                fillFraction >= 0.72f -> FighterHUDTheme.HUD_HOT_POWER
                else -> FighterHUDTheme.HUD_WARM_POWER
            }
        } else {
            powerText = "--"
            powerColor = FighterHUDTheme.HUD_LABEL_GRAY
        }

        val centerX = 424f
        val numberWidth = measureTextWidth(powerText, FighterHUDTheme.FontStyle.HEAVY_ITALIC_DISPLAY, 46f)
        val unitWidth = measureTextWidth(" W", FighterHUDTheme.FontStyle.BOLD_DISPLAY, 17f)
        val startX = centerX - (numberWidth + unitWidth) * 0.5f

        drawText(
            text = powerText,
            x = startX,
            y = 334f,
            style = FighterHUDTheme.FontStyle.HEAVY_ITALIC_DISPLAY,
            size = 46f,
            color = powerColor,
            alignment = TextAlignment.LEFT,
            canvas = canvas,
            shadowRadius = 10f,
            shadowColor = FighterHUDTheme.withAlpha(powerColor, 0.35f)
        )
        drawText(
            text = " W",
            x = startX + numberWidth + 2f,
            y = 360f,
            style = FighterHUDTheme.FontStyle.BOLD_DISPLAY,
            size = 17f,
            color = FighterHUDTheme.HUD_SOFT_WHITE,
            alignment = TextAlignment.LEFT,
            canvas = canvas
        )

        val subtitleText = when {
            power == null -> "彦阳未连接 · 峰值 ${state.peakPowerWatts}W"
            isRegen -> "动能回收 · 峰值 ${state.peakPowerWatts}W"
            else -> "实时功率 · 峰值 ${state.peakPowerWatts}W"
        }
        drawText(
            text = subtitleText,
            x = centerX,
            y = 400f,
            style = FighterHUDTheme.FontStyle.SEMIBOLD_UI,
            size = 13f,
            color = if (isRegen) FighterHUDTheme.HUD_EMERALD else FighterHUDTheme.HUD_SUBTEXT,
            alignment = TextAlignment.CENTER,
            canvas = canvas
        )
    }

    // MARK: - Bottom Symmetrical Data Pods

    private fun drawBottomTelemetryPods(state: HUDRenderState, canvas: Canvas) {
        val s = scratch
        val leftCol1X = 24f
        val leftCol2X = 158f
        val labelY = 382f
        val valueY = 404f
        val footerY = 446f

        // --- 左侧数据舱：里程 / 极速 / 连接状态与均速 ---
        drawText("里程", leftCol1X, labelY, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 12.5f, FighterHUDTheme.HUD_LABEL_GRAY, TextAlignment.LEFT, canvas)
        val tripStr = String.format(Locale.US, "%.1f", state.tripDistanceKm)
        val tripW = measureTextWidth(tripStr, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 28f)
        drawText(tripStr, leftCol1X, valueY, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 28f, FighterHUDTheme.HUD_WHITE, TextAlignment.LEFT, canvas)
        drawText(" km", leftCol1X + tripW + 2f, valueY + 14f, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 12.5f, FighterHUDTheme.HUD_SUBTEXT, TextAlignment.LEFT, canvas)

        drawText("极速", leftCol2X, labelY, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 12.5f, FighterHUDTheme.HUD_LABEL_GRAY, TextAlignment.LEFT, canvas)
        val maxStr = String.format(Locale.US, "%.1f", state.maxSpeedKmh)
        drawText(maxStr, leftCol2X, valueY, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 28f, FighterHUDTheme.HUD_AMBER, TextAlignment.LEFT, canvas)

        // 状态圆点 + 数据源 + 均速
        val dotColor = when {
            state.bmsHasAlarm -> FighterHUDTheme.HUD_CRIMSON
            state.sourceBadge == TelemetrySourceBadge.MOCK -> FighterHUDTheme.HUD_EMERALD
            state.bmsConnected -> FighterHUDTheme.HUD_CYAN
            state.gpsLocked -> FighterHUDTheme.HUD_AMBER
            else -> FighterHUDTheme.HUD_LABEL_GRAY
        }
        s.fillPaint.shader = null
        s.fillPaint.clearShadowLayer()
        s.fillPaint.color = FighterHUDTheme.withAlpha(dotColor, 0.32f)
        s.ovalF.set(leftCol1X - 2f, footerY + 2f, leftCol1X + 9.5f, footerY + 13.5f)
        canvas.drawOval(s.ovalF, s.fillPaint)
        s.fillPaint.color = dotColor
        s.ovalF.set(leftCol1X, footerY + 4f, leftCol1X + 7.5f, footerY + 11.5f)
        canvas.drawOval(s.ovalF, s.fillPaint)
        s.fillPaint.clearShadowLayer()

        val avgStr = String.format(Locale.US, "%.1f", state.avgSpeedKmh)
        val leftFooter = "${state.sourceBadge.label} · 均速 $avgStr"
        drawText(leftFooter, leftCol1X + 13f, footerY, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 12.5f, FighterHUDTheme.HUD_SUBTEXT, TextAlignment.LEFT, canvas)

        // --- 右侧数据舱：车电（SOC + 进度条） / 续航 / 电压与航向 ---
        val rightCol1RightX = 686f
        val rightCol2RightX = 824f

        drawText("车电", rightCol1RightX, labelY, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 12.5f, FighterHUDTheme.HUD_LABEL_GRAY, TextAlignment.RIGHT, canvas)
        val soc = state.socPercent
        val socText = soc?.let { "$it%" } ?: "--%"
        val socColor = when {
            soc == null -> FighterHUDTheme.HUD_LABEL_GRAY
            soc <= 15 -> FighterHUDTheme.HUD_CRIMSON
            soc <= 30 -> FighterHUDTheme.HUD_AMBER
            else -> FighterHUDTheme.HUD_EMERALD
        }
        drawText(socText, rightCol1RightX, valueY, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 28f, socColor, TextAlignment.RIGHT, canvas)

        // SOC 底部精简发光进度条
        val barW = 94f
        val barH = 3.8f
        val barLeft = rightCol1RightX - barW
        val barTop = footerY - 6f
        s.fillPaint.color = FighterHUDTheme.argb(0x232F40)
        s.rectF.set(barLeft, barTop, rightCol1RightX, barTop + barH)
        canvas.drawRoundRect(s.rectF, 2f, 2f, s.fillPaint)
        if (soc != null) {
            val fillW = barW * soc.coerceIn(0, 100) / 100f
            if (fillW > 1f) {
                s.fillPaint.clearShadowLayer()
                s.fillPaint.color = socColor
                s.rectF.set(barLeft, barTop, barLeft + fillW, barTop + barH)
                canvas.drawRoundRect(s.rectF, 2f, 2f, s.fillPaint)
                s.fillPaint.clearShadowLayer()
            }
        }

        // 右下第二列：续航
        drawText("续航", rightCol2RightX, labelY, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 12.5f, FighterHUDTheme.HUD_LABEL_GRAY, TextAlignment.RIGHT, canvas)
        val rangeStr = state.estimatedRangeKm?.let { String.format(Locale.US, "%.1f", it) } ?: "--"
        val kmW = measureTextWidth(" km", FighterHUDTheme.FontStyle.SEMIBOLD_UI, 12.5f)
        drawText(" km", rightCol2RightX, valueY + 14f, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 12.5f, FighterHUDTheme.HUD_SUBTEXT, TextAlignment.RIGHT, canvas)
        drawText(rangeStr, rightCol2RightX - kmW - 1f, valueY, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 28f, FighterHUDTheme.HUD_WHITE, TextAlignment.RIGHT, canvas)

        // 实时电压 + 航向
        val headingInt = normalizedHeadingInt(state.headingDegrees)
        val headingStr = "${state.compassCardinal} ${headingInt}°"
        val rightFooter = state.voltageVolts?.let { String.format(Locale.US, "%.1fV · %s", it, headingStr) } ?: headingStr
        drawText(rightFooter, rightCol2RightX, footerY, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 12.5f, FighterHUDTheme.HUD_SUBTEXT, TextAlignment.RIGHT, canvas)
    }

    // MARK: - Vector Maneuver Icons

    internal fun drawManeuverIcon(
        type: ManeuverType,
        left: Float,
        top: Float,
        width: Float,
        height: Float,
        lineWidth: Float,
        color: Int,
        canvas: Canvas
    ) {
        val s = scratch
        val minX = left
        val maxX = left + width
        val minY = top
        val maxY = top + height
        val midX = left + width * 0.5f
        val midY = top + height * 0.5f
        val w = width
        val h = height

        s.strokePaint.shader = null
        s.strokePaint.pathEffect = null
        s.strokePaint.color = color
        s.strokePaint.strokeWidth = lineWidth
        s.strokePaint.strokeCap = Paint.Cap.ROUND
        s.strokePaint.strokeJoin = Paint.Join.ROUND
        s.strokePaint.clearShadowLayer()

        s.fillPaint.shader = null
        s.fillPaint.color = color
        s.fillPaint.clearShadowLayer()

        fun drawArrowHead(tipX: Float, tipY: Float, angleRad: Double, size: Float) {
            val p1x = tipX + cos(angleRad + 2.42).toFloat() * size
            val p1y = tipY + sin(angleRad + 2.42).toFloat() * size
            val p2x = tipX + cos(angleRad - 2.42).toFloat() * size
            val p2y = tipY + sin(angleRad - 2.42).toFloat() * size
            s.path.reset()
            s.path.moveTo(p1x, p1y)
            s.path.lineTo(tipX, tipY)
            s.path.lineTo(p2x, p2y)
            canvas.drawPath(s.path, s.strokePaint)
        }

        val headSize = min(w, h) * 0.30f

        when (type) {
            ManeuverType.STRAIGHT, ManeuverType.FREE_CRUISE -> {
                val tipY = minY + h * 0.12f
                canvas.drawLine(midX, maxY - h * 0.12f, midX, tipY, s.strokePaint)
                drawArrowHead(midX, tipY, -PI / 2.0, headSize)
            }
            ManeuverType.TURN_LEFT -> {
                val tipX = minX + w * 0.14f
                val tipY = minY + h * 0.34f
                s.path.reset()
                s.path.moveTo(maxX - w * 0.24f, maxY - h * 0.12f)
                s.path.lineTo(maxX - w * 0.24f, minY + h * 0.42f)
                s.path.quadTo(maxX - w * 0.24f, minY + h * 0.34f, maxX - w * 0.34f, minY + h * 0.34f)
                s.path.lineTo(tipX, tipY)
                canvas.drawPath(s.path, s.strokePaint)
                drawArrowHead(tipX, tipY, PI, headSize)
            }
            ManeuverType.TURN_RIGHT -> {
                val tipX = maxX - w * 0.14f
                val tipY = minY + h * 0.34f
                s.path.reset()
                s.path.moveTo(minX + w * 0.24f, maxY - h * 0.12f)
                s.path.lineTo(minX + w * 0.24f, minY + h * 0.42f)
                s.path.quadTo(minX + w * 0.24f, minY + h * 0.34f, minX + w * 0.34f, minY + h * 0.34f)
                s.path.lineTo(tipX, tipY)
                canvas.drawPath(s.path, s.strokePaint)
                drawArrowHead(tipX, tipY, 0.0, headSize)
            }
            ManeuverType.SLIGHT_LEFT -> {
                val tipX = minX + w * 0.24f
                val tipY = minY + h * 0.18f
                s.path.reset()
                s.path.moveTo(midX + w * 0.12f, maxY - h * 0.12f)
                s.path.lineTo(midX + w * 0.12f, midY + h * 0.05f)
                s.path.lineTo(tipX, tipY)
                canvas.drawPath(s.path, s.strokePaint)
                drawArrowHead(tipX, tipY, -PI * 0.72, headSize)
            }
            ManeuverType.SLIGHT_RIGHT -> {
                val tipX = maxX - w * 0.24f
                val tipY = minY + h * 0.18f
                s.path.reset()
                s.path.moveTo(midX - w * 0.12f, maxY - h * 0.12f)
                s.path.lineTo(midX - w * 0.12f, midY + h * 0.05f)
                s.path.lineTo(tipX, tipY)
                canvas.drawPath(s.path, s.strokePaint)
                drawArrowHead(tipX, tipY, -PI * 0.28, headSize)
            }
            ManeuverType.SHARP_LEFT -> {
                val tipX = minX + w * 0.18f
                val tipY = maxY - h * 0.30f
                s.path.reset()
                s.path.moveTo(maxX - w * 0.22f, maxY - h * 0.12f)
                s.path.lineTo(maxX - w * 0.22f, minY + h * 0.26f)
                s.path.lineTo(tipX, tipY)
                canvas.drawPath(s.path, s.strokePaint)
                drawArrowHead(tipX, tipY, PI * 0.74, headSize)
            }
            ManeuverType.SHARP_RIGHT -> {
                val tipX = maxX - w * 0.18f
                val tipY = maxY - h * 0.30f
                s.path.reset()
                s.path.moveTo(minX + w * 0.22f, maxY - h * 0.12f)
                s.path.lineTo(minX + w * 0.22f, minY + h * 0.26f)
                s.path.lineTo(tipX, tipY)
                canvas.drawPath(s.path, s.strokePaint)
                drawArrowHead(tipX, tipY, PI * 0.26, headSize)
            }
            ManeuverType.U_TURN -> {
                val tipX = minX + w * 0.26f
                val tipY = maxY - h * 0.24f
                val arcCenterY = minY + h * 0.36f
                val r = w * 0.24f
                s.path.reset()
                s.path.moveTo(maxX - w * 0.26f, maxY - h * 0.12f)
                s.path.lineTo(maxX - w * 0.26f, arcCenterY)
                s.ovalF.set(midX - r, arcCenterY - r, midX + r, arcCenterY + r)
                s.path.arcTo(s.ovalF, 0f, -180f, false)
                s.path.lineTo(tipX, tipY)
                canvas.drawPath(s.path, s.strokePaint)
                drawArrowHead(tipX, tipY, PI / 2.0, headSize)
            }
            ManeuverType.ROUNDABOUT -> {
                s.ovalF.set(midX - w * 0.22f, midY - h * 0.22f, midX + w * 0.22f, midY + h * 0.22f)
                canvas.drawOval(s.ovalF, s.strokePaint)
                val tipY = minY + h * 0.10f
                canvas.drawLine(midX, midY - h * 0.22f, midX, tipY, s.strokePaint)
                drawArrowHead(midX, tipY, -PI / 2.0, headSize * 0.85f)
            }
            ManeuverType.DESTINATION -> {
                s.ovalF.set(midX - w * 0.26f, minY + h * 0.14f, midX + w * 0.26f, minY + h * 0.66f)
                canvas.drawOval(s.ovalF, s.strokePaint)
                s.ovalF.set(midX - w * 0.10f, minY + h * 0.30f, midX + w * 0.10f, minY + h * 0.50f)
                canvas.drawOval(s.ovalF, s.fillPaint)
                canvas.drawLine(midX, minY + h * 0.66f, midX, maxY - h * 0.10f, s.strokePaint)
            }
        }

        s.strokePaint.clearShadowLayer()
        s.fillPaint.clearShadowLayer()
    }

    // MARK: - Text & Formatting Helpers

    internal fun formatTime(timestampMillis: Long): String {
        val s = scratch
        s.date.time = timestampMillis
        return s.timeFormatter.format(s.date)
    }

    internal fun normalizedHeadingInt(headingDegrees: Double): Int {
        if (!headingDegrees.isFinite()) return 0
        val norm = ((headingDegrees % 360.0) + 360.0) % 360.0
        return norm.safeRoundToInt() % 360
    }

    internal fun measureTextWidth(text: String, style: FighterHUDTheme.FontStyle, size: Float): Float {
        val paint = scratch.textPaint
        FighterHUDTheme.applyFont(paint, style, size)
        return paint.measureText(text)
    }

    internal fun drawText(
        text: String,
        x: Float,
        y: Float,
        style: FighterHUDTheme.FontStyle,
        size: Float,
        color: Int,
        alignment: TextAlignment,
        canvas: Canvas,
        maxWidth: Float? = null,
        shadowRadius: Float = 0f,
        shadowColor: Int = 0,
        shadowDx: Float = 0f,
        shadowDy: Float = 0f
    ) {
        if (text.isEmpty()) return
        val s = scratch
        val (safeText, hadAnomaly) = sanitizeDisplayText(text)
        if (hadAnomaly) {
            onRenderAnomaly?.invoke(s.currentThemeTag.ifEmpty { "unknown" }, text)
        }
        textCaptureHandler?.invoke(safeText)
        val paint = s.textPaint
        FighterHUDTheme.applyFont(paint, style, size)

        var displayText = safeText
        if (maxWidth != null && paint.measureText(displayText) > maxWidth && displayText.length > 2) {
            var end = displayText.length
            while (end > 2) {
                end--
                val candidate = displayText.substring(0, end) + "…"
                if (paint.measureText(candidate) <= maxWidth) {
                    displayText = candidate
                    break
                }
                if (end == 2) {
                    displayText = candidate
                }
            }
        }

        paint.textAlign = when (alignment) {
            TextAlignment.LEFT -> Paint.Align.LEFT
            TextAlignment.CENTER -> Paint.Align.CENTER
            TextAlignment.RIGHT -> Paint.Align.RIGHT
        }
        paint.getFontMetrics(s.fontMetrics)
        val baselineY = y - s.fontMetrics.ascent

        if (shadowRadius <= 0f && shadowColor != 0 && (shadowDx != 0f || shadowDy != 0f)) {
            // 锐利无模糊街机硬投影（Android setShadowLayer radius=0 会清除阴影，故采用二次绘制）
            paint.clearShadowLayer()
            paint.color = shadowColor
            canvas.drawText(displayText, x + shadowDx, baselineY + shadowDy, paint)
            paint.color = color
            canvas.drawText(displayText, x, baselineY, paint)
        } else if (shadowRadius > 0f && shadowColor != 0) {
            // 轻量偏置半透明光影替代 CPU/离屏高斯模糊，零 GC/零模糊卡顿
            paint.clearShadowLayer()
            paint.color = FighterHUDTheme.withAlpha(shadowColor, 0.28f)
            canvas.drawText(displayText, x + 2f, baselineY + 2f, paint)
            paint.color = color
            canvas.drawText(displayText, x, baselineY, paint)
        } else {
            paint.clearShadowLayer()
            paint.color = color
            canvas.drawText(displayText, x, baselineY, paint)
        }
    }

    companion object {
        private val INVALID_NUMERIC_REGEX = Regex(
            "(?:^|(?<=[^A-Za-z]))[-+]?(?:[Nn][Aa][Nn]|[Ii][Nn][Ff](?:[Ii][Nn][Ii][Tt][Yy])?)(?=$|[\\s|·/°%℃]|[WwVvAaGg](?=$|[^A-Za-z]))"
        )

        /** 过滤渲染层意外流入的 NaN / Inf 数值文本，防止异常字符直接投屏到车机 */
        fun sanitizeDisplayText(text: String): Pair<String, Boolean> {
            val lower = text.lowercase(Locale.US)
            if (!lower.contains("nan") && !lower.contains("inf")) {
                return text to false
            }
            if (!INVALID_NUMERIC_REGEX.containsMatchIn(text)) {
                return text to false
            }
            val cleaned = INVALID_NUMERIC_REGEX.replace(text, "--")
            return cleaned to true
        }
    }
}
