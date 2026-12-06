package com.ninebotfighterhud.app.core.rendering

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

/**
 * 多皮肤「九号 5 寸 / 7 寸仪表 HUD」离屏渲染引擎（21 套主题统一响应式规范重写，与 iOS 1:1 对齐）：
 * - 基准画布 848×480，支持等比缩放至 1024×600（7 寸）与手机预览画布
 * - 亮色主题（如 `DAYLIGHT_PRO`）的九号顶栏与右上避让窗自动保持亮色底板（0xF2F5FA），绝不变黑！
 */
class FighterHUDRenderer {

    internal enum class TextAlignment { LEFT, CENTER, RIGHT }

    internal data class PowerReadout(
        val value: String,
        val unit: String,
        val isRegen: Boolean,
        val fraction: Float
    )

    internal class RenderScratch {
        val fillPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply { style = Paint.Style.FILL }
        val strokePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply { style = Paint.Style.STROKE }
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
        val waveformDashEffect = DashPathEffect(floatArrayOf(3f, 3f), 0f)
        val orbitalDashEffect = DashPathEffect(floatArrayOf(6f, 5f), 0f)
        var currentThemeTag: String = ""
    }

    var onRenderAnomaly: ((String, String) -> Unit)? = null
    var textCaptureHandler: ((String) -> Unit)? = null

    private val scratchLocal = object : ThreadLocal<RenderScratch>() {
        override fun initialValue(): RenderScratch = RenderScratch()
    }

    internal val scratch: RenderScratch
        get() = scratchLocal.get()!!

    // MARK: - Public Render Targets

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

    // MARK: - Master Draw Pipeline

    fun draw(state: HUDRenderState, canvas: Canvas, width: Float, height: Float) {
        if (width <= 0f || height <= 0f) return
        val s = scratch
        val palette = FighterHUDTheme.palette(state)
        canvas.save()
        try {
            // 1. 按主题语义底色填充（深色纯黑，亮色 0xF2F5FA）
            s.fillPaint.shader = null
            s.fillPaint.clearShadowLayer()
            s.fillPaint.color = palette.canvasBg
            canvas.drawRect(0f, 0f, width, height, s.fillPaint)

            // 2. 映射到 848×480 设计坐标系
            canvas.scale(width / FighterHUDTheme.BASE_WIDTH, height / FighterHUDTheme.BASE_HEIGHT)

            // 3. 渲染 21 套主题主画面
            s.currentThemeTag = state.themeStyle.id
            if (state.nitroState.stage == com.ninebotfighterhud.app.core.telemetry.NitroStage.PURE_NITRO) {
                drawNitroWarpOverlay(state, canvas)
            } else {
                when (state.themeStyle) {
                    HUDThemeStyle.FIGHTER_NAV -> drawFighterNavTheme(state, canvas)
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
                    HUDThemeStyle.PURE_MAP -> drawPureMapTheme(state, canvas)
                    HUDThemeStyle.AURORA_CHORD -> drawAuroraChordTheme(state, canvas)
                    HUDThemeStyle.FIREFLY -> drawFireflyTheme(state, canvas)
                    HUDThemeStyle.POWER_FX -> drawPowerFXTheme(state, canvas)
                }
                if (state.nitroState.isActive) {
                    drawNitroWarpOverlay(state, canvas)
                }
            }

            // 3.3 ~ 3.7 全局 HUD 浮层（九号避让模式下仅裁出信息层，绝不覆盖主题满屏动态背景）
            canvas.save()
            clipOutNinebotKeepouts(state, canvas)

            if (state.safeAreaMode == HUDSafeAreaMode.PHONE_STANDALONE &&
                state.themeStyle != HUDThemeStyle.FIGHTER_NAV &&
                !state.showPowerWaveformCard
            ) {
                drawRightStandaloneBMSPod(state, canvas)
            }

            if (!state.themeStyle.hasBuiltInStyledMiniMap && state.shouldShowNavWindow) {
                drawHotPlugNavOverlay(state, canvas)
            }

            val weatherBannerAlpha = state.weatherState.bannerAlpha(state.nowUptime).toFloat()
            if (weatherBannerAlpha > 0.01f) {
                drawWeatherAlertBanner(state.weatherState, weatherBannerAlpha, state, canvas)
            }

            val tp = state.tirePressure
            if (tp != null && tp.hasSamples) {
                drawCompactTirePressureStrip(tp, state, if (weatherBannerAlpha > 0.01f) 78f else 50f, canvas)
            }

            if (state.showPowerWaveformCard) {
                drawPowerWaveformOverlay(state, canvas)
            }

            canvas.restore()
        } finally {
            canvas.restore()
        }
    }

    /** 九号避让区软裁切（仅裁切信息/控件层，不涂黑也不破坏主题满屏背景与 3D 动效） */
    internal fun clipOutNinebotKeepouts(state: HUDRenderState, canvas: Canvas) {
        if (state.safeAreaMode != HUDSafeAreaMode.NINEBOT_AVOIDANCE) return
        canvas.clipOutRect(0f, 0f, FighterHUDTheme.BASE_WIDTH, FighterHUDTheme.NINEBOT_TOP_SAFE_HEIGHT)
        canvas.clipOutRect(FighterHUDTheme.NINEBOT_TOP_RIGHT_SAFE_RECT)
    }

    // MARK: - Theme 1: Fighter NAV (战机导航)

    private fun drawFighterNavTheme(state: HUDRenderState, canvas: Canvas) {
        val s = scratch
        val palette = FighterHUDTheme.palette(state)
        val stage = HUDResponsiveStage.resolve(state)
        val heroX = stage.heroCenterX

        canvas.save()
        val clipL = max(12f, heroX - 196f)
        canvas.clipRect(clipL, 46f, min(612f, clipL + 392f), 278f)
        val glowColor = if (state.isRedline) {
            FighterHUDTheme.argb(if (palette.isDark) 0xFF1F4B else 0xDC2626, if (palette.isDark) 0.22f else 0.14f)
        } else {
            FighterHUDTheme.argb(if (palette.isDark) 0x00C8FF else 0x0284C7, if (palette.isDark) 0.12f else 0.10f)
        }
        s.fillPaint.clearShadowLayer()
        s.fillPaint.shader = RadialGradient(
            heroX, 158f, 175f,
            intArrayOf(glowColor, glowColor, FighterHUDTheme.withAlpha(palette.canvasBg, 0f)),
            floatArrayOf(0f, 8f / 175f, 1f),
            Shader.TileMode.CLAMP
        )
        canvas.drawCircle(heroX, 158f, 175f, s.fillPaint)
        s.fillPaint.shader = null
        canvas.restore()

        if (state.shouldShowNavWindow) {
            drawFramelessNavViewport(state, stage.navSlot, palette, isCircular = false, canvas = canvas)
        }
        if (state.safeAreaMode == HUDSafeAreaMode.PHONE_STANDALONE) {
            drawRightStandaloneBMSPod(state, canvas)
        }

        // 深色版保持右上安全位常驻时钟；白色版不显示时间
        if (palette.isDark) {
            drawText(formatTime(state.timestampMillis), 604f, 48f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 18f, palette.textSecondary, TextAlignment.RIGHT, canvas)
        }
        if (state.bmsHasAlarm) {
            drawText("⚠ BMS 保护告警", heroX, 70f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 11.5f, palette.accentDanger, TextAlignment.CENTER, canvas)
        }

        val speedFrac = (state.speedKmh.finiteOr(0.0) / state.maxSpeedScale.kmh.toDouble()).toFloat().coerceIn(0f, 1f)
        val halfSpan = if (state.shouldShowNavWindow) 166f else 184f
        drawVerticalPitchLadder(heroX - halfSpan, isLeft = true, fraction = speedFrac, isRedline = state.isRedline, palette = palette, canvas = canvas)
        drawVerticalPitchLadder(heroX + halfSpan, isLeft = false, fraction = speedFrac, isRedline = state.isRedline, palette = palette, canvas = canvas)

        val speedText = max(0, state.speedKmh.safeRoundToInt()).toString()
        val digitColor = if (state.isRedline) (if (palette.isDark) FighterHUDTheme.HUD_REDLINE_WHITE else palette.accentDanger) else palette.textPrimary
        drawText(speedText, heroX, 74f, FighterHUDTheme.FontStyle.HEAVY_ITALIC_DISPLAY, 134f, digitColor, TextAlignment.CENTER, canvas)
        val unitColor = if (state.isRedline) (if (palette.isDark) FighterHUDTheme.argb(0xFF8FA6) else palette.accentDanger) else palette.textSecondary
        drawText("K M / H", heroX, 214f, FighterHUDTheme.FontStyle.BOLD_ITALIC_UI, 13f, unitColor, TextAlignment.CENTER, canvas)

        drawCompactGForceStrip(state, heroX, 248f, 86f, palette, canvas)
        drawSweptWingPowerBlade(state, palette, canvas)
        drawBottomTelemetryPods(state, palette, canvas)
    }

    // MARK: - Shared Reactive Design Primitives

    internal fun effectiveOutputScaleWatts(state: HUDRenderState): Double {
        val curOut = max(0.0, (state.powerWatts ?: 0).toDouble())
        val peakCandidate = max(max(0, state.peakPowerWatts).toDouble(), curOut)
        return FighterHUDTheme.adaptiveOutputPowerScale(peakCandidate)
    }

    internal fun effectiveRegenScaleWatts(state: HUDRenderState): Double {
        val curRegenAbs = abs(min(0.0, (state.powerWatts ?: 0).toDouble()))
        val peakCandidate = max(abs(state.peakRegenWatts).toDouble(), curRegenAbs)
        return FighterHUDTheme.adaptiveRegenPowerScale(peakCandidate)
    }

    internal fun formattedPowerReadout(state: HUDRenderState): PowerReadout {
        val p = state.powerWatts ?: return PowerReadout("--", "W", false, 0f)
        val isRegen = p < -15
        val frac = when {
            isRegen -> (abs(p.toDouble()) / effectiveRegenScaleWatts(state)).toFloat().coerceIn(0f, 1f)
            p > 15 -> (p.toDouble() / effectiveOutputScaleWatts(state)).toFloat().coerceIn(0f, 1f)
            else -> 0f
        }
        return PowerReadout(p.toString(), "W", isRegen, frac)
    }

    internal fun socColor(soc: Int?, palette: HUDThemePalette): Int = when {
        soc == null -> palette.textMuted
        soc <= 15 -> palette.accentDanger
        soc <= 30 -> palette.accentWarn
        else -> palette.accentRegen
    }

    internal fun powerColor(isRegen: Boolean, fraction: Float, hasPower: Boolean, palette: HUDThemePalette): Int = when {
        !hasPower -> palette.textMuted
        isRegen -> palette.accentRegen
        fraction >= 0.80f -> palette.accentDanger
        fraction >= 0.58f -> palette.accentWarn
        else -> palette.accentPrimary
    }

    internal fun drawFramelessNavViewport(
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

    internal fun drawHotPlugNavOverlay(state: HUDRenderState, canvas: Canvas) {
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

    private fun drawSimpleNavViewport(state: HUDRenderState, rect: RectF, palette: HUDThemePalette, canvas: Canvas) {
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

    internal fun drawAlignedStreetMapAndRoute(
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
        if (nav.isNavigating && !nav.isWeakNetwork && mapBitmap != null && !mapBitmap.isRecycled) {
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
        if (drewStreetMap) {
            drawAlignedRoutePolylineOnly(state, riderX, riderY, safeScale, accentColor, isLight, glowWidth, coreWidth, innerWidth, canvas)
        }
        return drewStreetMap
    }

    internal fun drawAlignedRoutePolylineOnly(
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

    private fun drawMapOrRadarArea(state: HUDRenderState, rect: RectF, accent: Int, isLight: Boolean, canvas: Canvas) {
        canvas.save()
        canvas.clipRect(rect)
        val nav = state.navState
        val riderX = rect.centerX()
        val riderY = rect.top + rect.height() * 0.62f
        val headingRad = state.headingDegrees * PI / 180.0

        val hasStreetMap = drawAlignedStreetMapAndRoute(state, riderX, riderY, 0.85f, accent, isLight, 9.5f, 5.0f, 2.0f, canvas)
        if (!hasStreetMap) {
            drawTacticalRadarGrid(riderX, riderY, headingRad, state.animationTime, nav.isNavigating, accent, isLight, canvas)
            if (nav.isNavigating) {
                drawAlignedRoutePolylineOnly(state, riderX, riderY, 0.85f, accent, isLight, 9.5f, 5.0f, 2.0f, canvas)
            }
        }

        val northX = riderX - sin(headingRad).toFloat() * 50f
        val northY = riderY - cos(headingRad).toFloat() * 50f
        drawText("N", northX, northY - 6f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 11.5f, FighterHUDTheme.HUD_CRIMSON, TextAlignment.CENTER, canvas)
        drawFighterCursor(riderX, riderY, accent, isLight, canvas)
        canvas.restore()
    }

    private fun drawTacticalRadarGrid(centerX: Float, centerY: Float, headingRad: Double, animationTime: Double, isNavigating: Boolean, accent: Int, isLight: Boolean, canvas: Canvas) {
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

    private fun drawFighterCursor(centerX: Float, centerY: Float, accent: Int, isLight: Boolean, canvas: Canvas) {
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

    internal fun drawCompactGForceStrip(
        state: HUDRenderState,
        centerX: Float,
        y: Float,
        halfWidth: Float,
        palette: HUDThemePalette,
        canvas: Canvas
    ) {
        val s = scratch
        val barHeight = 5.4f
        val g = state.longitudinalG.finiteOr(0.0).coerceIn(-1.0, 1.0)
        val normalized = (g / 0.65).toFloat().coerceIn(-1f, 1f)
        val isAccelerating = g > 0.03
        val isBraking = g < -0.03

        drawText("BRAKE", centerX - halfWidth - 8f, y - 5f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 9.5f, if (isBraking) palette.accentDanger else palette.textMuted, TextAlignment.RIGHT, canvas)
        drawText("ACCEL", centerX + halfWidth + 8f, y - 5f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 9.5f, if (isAccelerating) (if (g > 0.35) palette.accentWarn else palette.accentPrimary) else palette.textMuted, TextAlignment.LEFT, canvas)

        s.fillPaint.shader = null
        s.fillPaint.clearShadowLayer()
        s.fillPaint.color = palette.trackFill
        s.rectF.set(centerX - halfWidth, y - barHeight * 0.5f, centerX + halfWidth, y + barHeight * 0.5f)
        canvas.drawRoundRect(s.rectF, barHeight * 0.5f, barHeight * 0.5f, s.fillPaint)

        s.fillPaint.color = palette.surfaceStroke
        canvas.drawRect(centerX - halfWidth * 0.5f, y - 4f, centerX - halfWidth * 0.5f + 1.4f, y + 4f, s.fillPaint)
        canvas.drawRect(centerX + halfWidth * 0.5f, y - 4f, centerX + halfWidth * 0.5f + 1.4f, y + 4f, s.fillPaint)

        if (abs(normalized) > 0.02f) {
            val fillW = abs(normalized) * halfWidth
            if (normalized > 0f) s.rectF.set(centerX, y - barHeight * 0.5f, centerX + fillW, y + barHeight * 0.5f)
            else s.rectF.set(centerX - fillW, y - barHeight * 0.5f, centerX, y + barHeight * 0.5f)
            s.fillPaint.color = if (normalized > 0f) {
                if (normalized > 0.55f) palette.accentWarn else palette.accentPrimary
            } else {
                if (normalized < -0.45f) palette.accentDanger else FighterHUDTheme.HUD_ORANGE
            }
            canvas.drawRoundRect(s.rectF, barHeight * 0.5f, barHeight * 0.5f, s.fillPaint)
        }

        s.fillPaint.color = palette.textSecondary
        canvas.drawRect(centerX - 1f, y - 5f, centerX + 1f, y + 5f, s.fillPaint)

        val valueStr = when (state.accelerationUnit) {
            AccelerationUnit.G_FORCE -> String.format(Locale.US, "%+.2f G", g)
            AccelerationUnit.METERS_PER_SECOND_SQUARED -> String.format(Locale.US, "%+.1f m/s²", g * 9.80665)
        }
        val valueColor = when {
            isBraking -> palette.accentDanger
            isAccelerating -> palette.accentPrimary
            else -> palette.textSecondary
        }
        drawText(valueStr, centerX, y + 7f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 11.5f, valueColor, TextAlignment.CENTER, canvas)
    }

    internal fun drawSegmentedEnergyBar(
        left: Float,
        top: Float,
        width: Float,
        height: Float,
        segments: Int,
        fraction: Float,
        peakFraction: Float,
        isRegen: Boolean,
        slanted: Boolean,
        palette: HUDThemePalette,
        canvas: Canvas
    ) {
        val s = scratch
        val count = max(8, segments)
        val gap = 3.2f
        val segW = (width - (count - 1) * gap) / count.toFloat()
        val skew = if (slanted) 6.0f else 0f
        val bottom = top + height

        val peakIdx = if (peakFraction > 0.05f) ((peakFraction.toDouble() * count).safeRoundToInt() - 1).coerceIn(0, count - 1) else -1
        s.fillPaint.shader = null
        s.fillPaint.clearShadowLayer()
        for (i in 0 until count) {
            val t = i.toFloat() / count.toFloat()
            val x = left + i * (segW + gap)
            val lit = (i + 0.5f) / count.toFloat() <= fraction
            val isPeak = i == peakIdx
            val inRedZone = t >= 0.78f

            s.path.reset()
            s.path.moveTo(x + skew, top)
            s.path.lineTo(x + segW + skew, top)
            s.path.lineTo(x + segW, bottom)
            s.path.lineTo(x, bottom)
            s.path.close()

            s.fillPaint.color = when {
                lit -> when {
                    isRegen -> palette.accentRegen
                    t >= 0.80f -> palette.accentDanger
                    t >= 0.56f -> palette.accentWarn
                    else -> palette.accentPrimary
                }
                isPeak -> FighterHUDTheme.withAlpha(palette.textPrimary, 0.78f)
                inRedZone -> FighterHUDTheme.withAlpha(palette.accentDanger, if (palette.isDark) 0.22f else 0.16f)
                else -> palette.trackFill
            }
            canvas.drawPath(s.path, s.fillPaint)
        }
    }

    internal fun drawPrecisionArcGauge(
        centerX: Float,
        centerY: Float,
        radius: Float,
        startDeg: Float,
        sweepDeg: Float,
        fraction: Float,
        trackWidth: Float,
        majorTicks: Int,
        redlineStart: Float,
        activeColor: Int,
        palette: HUDThemePalette,
        drawNeedle: Boolean,
        needleColor: Int = palette.accentDanger,
        canvas: Canvas
    ) {
        val s = scratch
        val clamped = fraction.coerceIn(0f, 1f)
        s.ovalF.set(centerX - radius, centerY - radius, centerX + radius, centerY + radius)
        s.strokePaint.shader = null
        s.strokePaint.pathEffect = null
        s.strokePaint.clearShadowLayer()
        s.strokePaint.strokeCap = Paint.Cap.ROUND

        // 底轨
        s.strokePaint.color = palette.trackFill
        s.strokePaint.strokeWidth = trackWidth
        canvas.drawArc(s.ovalF, startDeg, sweepDeg, false, s.strokePaint)

        // 红线警示段
        if (redlineStart < 0.99f) {
            s.strokePaint.color = FighterHUDTheme.withAlpha(palette.accentDanger, if (palette.isDark) 0.34f else 0.24f)
            canvas.drawArc(s.ovalF, startDeg + sweepDeg * redlineStart, sweepDeg * (1f - redlineStart), false, s.strokePaint)
        }

        // 激活弧
        if (clamped > 0.005f) {
            val activeSweep = sweepDeg * clamped
            s.strokePaint.color = FighterHUDTheme.withAlpha(activeColor, 0.24f)
            s.strokePaint.strokeWidth = trackWidth + 5f
            canvas.drawArc(s.ovalF, startDeg, activeSweep, false, s.strokePaint)

            s.strokePaint.color = activeColor
            s.strokePaint.strokeWidth = trackWidth
            canvas.drawArc(s.ovalF, startDeg, activeSweep, false, s.strokePaint)
        }

        // 精密刻度线
        if (majorTicks > 1) {
            val totalSub = majorTicks * 2
            for (i in 0..totalSub) {
                val t = i.toFloat() / totalSub.toFloat()
                val rad = (startDeg + sweepDeg * t) * PI / 180.0
                val isMajor = i % 2 == 0
                val innerR = radius - trackWidth * 0.5f - (if (isMajor) 11f else 6f)
                val outerR = radius - trackWidth * 0.5f - 2f
                val isLit = t <= clamped + 0.01f
                val inRed = t >= redlineStart
                s.strokePaint.color = when {
                    isLit -> activeColor
                    inRed -> FighterHUDTheme.withAlpha(palette.accentDanger, 0.65f)
                    else -> FighterHUDTheme.withAlpha(palette.textMuted, 0.55f)
                }
                s.strokePaint.strokeWidth = if (isMajor) 2.2f else 1.5f
                canvas.drawLine(
                    centerX + cos(rad).toFloat() * innerR, centerY + sin(rad).toFloat() * innerR,
                    centerX + cos(rad).toFloat() * outerR, centerY + sin(rad).toFloat() * outerR,
                    s.strokePaint
                )
            }
        }

        if (drawNeedle) {
            val angle = (startDeg + sweepDeg * clamped) * PI / 180.0
            val tipR = radius - trackWidth * 0.5f - 2f
            val innerR = max(radius * 0.66f, tipR - 28f)
            val cosA = cos(angle).toFloat()
            val sinA = sin(angle).toFloat()
            s.strokePaint.color = FighterHUDTheme.withAlpha(needleColor, 0.28f)
            s.strokePaint.strokeWidth = 6.5f
            canvas.drawLine(centerX + cosA * innerR, centerY + sinA * innerR, centerX + cosA * tipR, centerY + sinA * tipR, s.strokePaint)
            s.strokePaint.color = needleColor
            s.strokePaint.strokeWidth = 3.6f
            canvas.drawLine(centerX + cosA * innerR, centerY + sinA * innerR, centerX + cosA * tipR, centerY + sinA * tipR, s.strokePaint)
        }
    }

    internal fun drawReactiveFooterBar(
        state: HUDRenderState,
        palette: HUDThemePalette,
        canvas: Canvas,
        accentOverride: Int? = null
    ) {
        val s = scratch
        val accent = accentOverride ?: palette.accentPrimary
        val topY = 412f
        val valueY = 428f

        s.fillPaint.shader = null
        s.fillPaint.clearShadowLayer()
        s.fillPaint.color = palette.surfaceStroke
        canvas.drawRect(20f, topY - 4f, 828f, topY - 2.5f, s.fillPaint)
        s.fillPaint.color = accent
        canvas.drawRect(20f, topY - 4f, 72f, topY - 2f, s.fillPaint)

        drawText("TRIP", 24f, topY + 2f, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 10.5f, palette.textMuted, TextAlignment.LEFT, canvas)
        drawText(String.format(Locale.US, "%.1f km", state.tripDistanceKm.finiteOr(0.0)), 24f, valueY, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 20f, palette.textPrimary, TextAlignment.LEFT, canvas)

        drawText("MAX · AVG", 152f, topY + 2f, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 10.5f, palette.textMuted, TextAlignment.LEFT, canvas)
        drawText(String.format(Locale.US, "%.0f / %.0f", state.maxSpeedKmh.finiteOr(0.0), state.avgSpeedKmh.finiteOr(0.0)), 152f, valueY, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 20f, palette.accentWarn, TextAlignment.LEFT, canvas)

        val pInfo = formattedPowerReadout(state)
        val pColor = powerColor(pInfo.isRegen, pInfo.fraction, state.powerWatts != null, palette)
        drawText("${state.sourceBadge.label} · ${if (pInfo.isRegen) "动能回收" else "实时功率"}", 400f, topY + 2f, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 10.5f, palette.textMuted, TextAlignment.CENTER, canvas)
        drawText("${pInfo.value}W · 峰${state.peakPowerWatts}W", 400f, valueY, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 20f, pColor, TextAlignment.CENTER, canvas)

        val soc = state.socPercent
        val sColor = socColor(soc, palette)
        drawText("SOC", 562f, topY + 2f, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 10.5f, palette.textMuted, TextAlignment.LEFT, canvas)
        drawText(soc?.let { "$it%" } ?: "--%", 562f, valueY, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 20f, sColor, TextAlignment.LEFT, canvas)

        s.fillPaint.color = palette.trackFill
        s.rectF.set(562f, 454f, 624f, 458f)
        canvas.drawRoundRect(s.rectF, 2f, 2f, s.fillPaint)
        if (soc != null) {
            val fillW = 62f * soc.coerceIn(0, 100) / 100f
            if (fillW > 1f) {
                s.fillPaint.color = sColor
                s.rectF.set(562f, 454f, 562f + fillW, 458f)
                canvas.drawRoundRect(s.rectF, 2f, 2f, s.fillPaint)
            }
        }

        val rangeStr = state.estimatedRangeKm?.let { String.format(Locale.US, "%.0fkm", it) }
            ?: state.voltageVolts?.let { String.format(Locale.US, "%.1fV", it) } ?: "--"
        drawText("RANGE", 644f, topY + 2f, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 10.5f, palette.textMuted, TextAlignment.LEFT, canvas)
        drawText(rangeStr, 644f, valueY, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 20f, palette.textPrimary, TextAlignment.LEFT, canvas)

        // 深色版保持右下常驻时钟 + 航向；白色版不显示时间，仅保留航向
        if (palette.isDark) {
            drawText("${state.compassCardinal} ${normalizedHeadingInt(state.headingDegrees)}°", 824f, topY + 2f, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 10.5f, palette.textMuted, TextAlignment.RIGHT, canvas)
            drawText(formatTime(state.timestampMillis), 824f, valueY, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 20f, palette.textPrimary, TextAlignment.RIGHT, canvas)
        } else {
            drawText("HDG", 824f, topY + 2f, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 10.5f, palette.textMuted, TextAlignment.RIGHT, canvas)
            drawText("${state.compassCardinal} ${normalizedHeadingInt(state.headingDegrees)}°", 824f, valueY, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 19f, palette.textPrimary, TextAlignment.RIGHT, canvas)
        }
    }

    // MARK: - Palette-Aware Global Overlays

    private fun drawWeatherAlertBanner(weather: WeatherHUDState, alpha: Float, state: HUDRenderState, canvas: Canvas) {
        val s = scratch
        val bannerLeft = 236f
        val bannerTop = 48f
        val bannerW = if (state.themeStyle == HUDThemeStyle.FIGHTER_NAV) 286f else 372f
        val bannerH = 24f
        val isLight = state.isLightAppearance
        val isHeavy = weather.liveWeather.contains("暴雨") || weather.liveWeather.contains("雷") || weather.liveWeather.contains("冰雹") || weather.alertText.contains("暴雨")

        val bgColor = when {
            isHeavy -> FighterHUDTheme.argb(0xD97706, 0.92f * alpha)
            isLight -> FighterHUDTheme.argb(0x0284C7, 0.92f * alpha)
            else -> FighterHUDTheme.argb(0x0C4A6E, 0.90f * alpha)
        }
        s.rectF.set(bannerLeft, bannerTop, bannerLeft + bannerW, bannerTop + bannerH)
        s.fillPaint.shader = null
        s.fillPaint.clearShadowLayer()
        s.fillPaint.color = bgColor
        canvas.drawRoundRect(s.rectF, 12f, 12f, s.fillPaint)

        s.strokePaint.shader = null
        s.strokePaint.pathEffect = null
        s.strokePaint.color = FighterHUDTheme.argb(if (isHeavy) 0xFDE047 else 0x38BDF8, 0.78f * alpha)
        s.strokePaint.strokeWidth = 1.4f
        canvas.drawRoundRect(s.rectF, 12f, 12f, s.strokePaint)

        drawText(weather.alertText, bannerLeft + bannerW * 0.5f, bannerTop + 4.5f, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 12f, FighterHUDTheme.withAlpha(FighterHUDTheme.HUD_WHITE, alpha), TextAlignment.CENTER, canvas, maxWidth = bannerW - 18f)
    }

    private fun drawCompactTirePressureStrip(tp: TirePressureReading, state: HUDRenderState, yOffset: Float, canvas: Canvas) {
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
        val isLight = state.isLightAppearance
        val s = scratch
        val pillLeft = if (state.themeStyle == HUDThemeStyle.FIGHTER_NAV) 236f else 294f
        val pillW = if (state.themeStyle == HUDThemeStyle.FIGHTER_NAV) 286f else 260f

        s.rectF.set(pillLeft, yOffset, pillLeft + pillW, yOffset + 22f)
        s.fillPaint.shader = null
        s.fillPaint.clearShadowLayer()
        s.fillPaint.color = when {
            isAlert -> FighterHUDTheme.argb(0xDC2626, 0.88f)
            isLight -> FighterHUDTheme.argb(0xFFFFFF, 0.90f)
            else -> FighterHUDTheme.argb(0x0B1220, 0.78f)
        }
        canvas.drawRoundRect(s.rectF, 11f, 11f, s.fillPaint)
        if (isLight && !isAlert) {
            s.strokePaint.shader = null
            s.strokePaint.pathEffect = null
            s.strokePaint.color = FighterHUDTheme.argb(0xCBD5E1)
            s.strokePaint.strokeWidth = 1.2f
            canvas.drawRoundRect(s.rectF, 11f, 11f, s.strokePaint)
        }

        val textColor = when {
            isAlert -> FighterHUDTheme.HUD_WHITE
            isLight -> FighterHUDTheme.argb(0x0F172A)
            else -> FighterHUDTheme.argb(0x7DD3FC)
        }
        drawText(text, pillLeft + pillW * 0.5f, yOffset + 3.5f, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 12f, textColor, TextAlignment.CENTER, canvas)
    }

    internal fun drawRightStandaloneBMSPod(state: HUDRenderState, canvas: Canvas) {
        val palette = FighterHUDTheme.palette(state)
        val rect = FighterHUDTheme.RIGHT_STANDALONE_POD_RECT
        val accent = if (state.bmsHasAlarm) palette.accentDanger else palette.accentPrimary
        val s = scratch

        s.fillPaint.shader = null
        s.fillPaint.clearShadowLayer()
        s.fillPaint.color = FighterHUDTheme.withAlpha(accent, 0.24f)
        canvas.drawRect(rect.left + 2f, rect.top - 1.5f, rect.left + 36f, rect.top + 3f, s.fillPaint)
        canvas.drawRect(rect.right - 36f, rect.top - 1.5f, rect.right - 2f, rect.top + 3f, s.fillPaint)
        s.fillPaint.color = FighterHUDTheme.withAlpha(accent, 0.86f)
        canvas.drawRect(rect.left + 4f, rect.top, rect.left + 34f, rect.top + 2.2f, s.fillPaint)
        canvas.drawRect(rect.right - 34f, rect.top, rect.right - 4f, rect.top + 2.2f, s.fillPaint)

        val cardTop = rect.top + 5f
        s.rectF.set(rect.left, cardTop, rect.right, rect.bottom)
        s.fillPaint.color = palette.surfaceFill
        canvas.drawRoundRect(s.rectF, 14f, 14f, s.fillPaint)
        s.strokePaint.shader = null
        s.strokePaint.pathEffect = null
        s.strokePaint.color = palette.surfaceStroke
        s.strokePaint.strokeWidth = 1.5f
        canvas.drawRoundRect(s.rectF, 14f, 14f, s.strokePaint)

        drawText(if (state.bmsConnected) "YYBMS 电池遥测" else "YYBMS 未连接", rect.left + 12f, cardTop + 10f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 13.5f, accent, TextAlignment.LEFT, canvas)

        val currentText = state.currentAmps?.let { String.format(Locale.US, "%+.1f A", it) } ?: "-- A"
        val mosText = state.mosTemperatureC?.let { String.format(Locale.US, "%.0f°C", it) } ?: "--°C"
        val battText = state.maxBatteryTemperatureC?.let { String.format(Locale.US, "%.0f°C", it) } ?: "--°C"
        val deltaText = state.cellDeltaVolts?.let { String.format(Locale.US, "%.0f mV", it * 1000.0) } ?: "-- mV"

        val labels = arrayOf("实时电流", "MOS 温度", "电芯温度", "单体压差")
        val values = arrayOf(currentText, mosText, battText, deltaText)
        val colors = intArrayOf(
            if ((state.currentAmps ?: 0.0) < -0.5) palette.accentRegen else palette.textPrimary,
            if ((state.mosTemperatureC ?: 0.0) >= 65.0) palette.accentWarn else palette.textSecondary,
            if ((state.maxBatteryTemperatureC ?: 0.0) >= 50.0) palette.accentWarn else palette.textSecondary,
            if ((state.cellDeltaVolts ?: 0.0) >= 0.08) palette.accentWarn else palette.accentRegen
        )
        for (i in 0 until 4) {
            val y = cardTop + 42f + i * 34f
            drawText(labels[i], rect.left + 12f, y, FighterHUDTheme.FontStyle.MEDIUM_UI, 12f, palette.textMuted, TextAlignment.LEFT, canvas)
            drawText(values[i], rect.right - 12f, y - 2f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 16f, colors[i], TextAlignment.RIGHT, canvas)
        }
        val statusText = if (state.bmsHasAlarm) (state.bmsAlarmSummary ?: "保护告警") else "状态正常 · 只读保护"
        drawText(statusText, rect.centerX(), rect.bottom - 22f, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 11.5f, if (state.bmsHasAlarm) palette.accentDanger else palette.accentRegen, TextAlignment.CENTER, canvas, maxWidth = rect.width() - 16f)
    }

    // MARK: - Fighter Pitch Ladder & Swept-Wing Blade

    private fun drawVerticalPitchLadder(x: Float, isLeft: Boolean, fraction: Float, isRedline: Boolean, palette: HUDThemePalette, canvas: Canvas) {
        val s = scratch
        val topY = 82f
        val bottomY = 232f
        val height = bottomY - topY
        val redlineBottomY = topY + height * 0.22f
        val tickDir = if (isLeft) 1f else -1f
        val activeColor = if (isRedline) palette.accentDanger else palette.accentPrimary
        val redTrack = FighterHUDTheme.withAlpha(palette.accentDanger, if (palette.isDark) 0.45f else 0.30f)
        val baseTrack = if (palette.isDark) FighterHUDTheme.argb(0x313D50) else palette.trackFill
        val unlitTick = if (palette.isDark) FighterHUDTheme.argb(0x364458) else palette.surfaceStroke

        s.strokePaint.shader = null
        s.strokePaint.pathEffect = null
        s.strokePaint.clearShadowLayer()
        s.strokePaint.strokeCap = Paint.Cap.ROUND
        s.strokePaint.color = baseTrack
        s.strokePaint.strokeWidth = 3.0f
        canvas.drawLine(x, bottomY, x, redlineBottomY, s.strokePaint)
        s.strokePaint.color = redTrack
        canvas.drawLine(x, redlineBottomY, x, topY, s.strokePaint)

        for (i in 0..8) {
            val t = i / 8f
            val y = bottomY - t * height
            val isMajor = i % 2 == 0
            val len = if (isMajor) 13f else 8f
            val isLit = t <= fraction + 0.01f
            s.strokePaint.color = when {
                isLit -> activeColor
                t >= 0.78f -> redTrack
                else -> unlitTick
            }
            s.strokePaint.strokeWidth = if (isMajor) 2.0f else 1.5f
            canvas.drawLine(x, y, x + tickDir * len, y, s.strokePaint)
        }

        val fillH = height * fraction
        if (fillH > 1f) {
            s.strokePaint.color = FighterHUDTheme.withAlpha(activeColor, if (palette.isDark) 0.28f else 0.20f)
            s.strokePaint.strokeWidth = 7.5f
            canvas.drawLine(x, bottomY, x, bottomY - fillH, s.strokePaint)
            s.strokePaint.color = activeColor
            s.strokePaint.strokeWidth = 3.6f
            canvas.drawLine(x, bottomY, x, bottomY - fillH, s.strokePaint)
        }

        val py = bottomY - fillH
        s.path.reset()
        s.path.moveTo(x + tickDir * 19f, py)
        s.path.lineTo(x + tickDir * 11f, py - 5f)
        s.path.lineTo(x + tickDir * 11f, py + 5f)
        s.path.close()
        s.fillPaint.shader = null
        s.fillPaint.color = palette.textPrimary
        canvas.drawPath(s.path, s.fillPaint)
    }

    private fun sweptWingX(u: Float, side: Float): Float {
        val c = u.coerceIn(0f, 1f); val inv = 1f - c
        return inv * inv * 424f + 2f * inv * c * (424f + side * 214f) + c * c * (424f + side * 408f)
    }

    private fun sweptWingY(u: Float, yOffset: Float = 0f): Float {
        val c = u.coerceIn(0f, 1f); val inv = 1f - c
        return inv * inv * (284f + yOffset) + 2f * inv * c * (304f + yOffset) + c * c * (362f + yOffset)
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

    private fun drawSweptWingPowerBlade(state: HUDRenderState, palette: HUDThemePalette, canvas: Canvas) {
        val s = scratch
        val pInfo = formattedPowerReadout(state)
        val fillFrac = pInfo.fraction
        val isRegen = pInfo.isRegen
        val peakFrac = (max(0.0, state.peakPowerWatts.toDouble()) / effectiveOutputScaleWatts(state)).toFloat().coerceIn(0f, 1f)
        val redUnlit = if (palette.isDark) FighterHUDTheme.argb(0x4D1729) else FighterHUDTheme.argb(0xFECDD3)
        val normalUnlit = if (palette.isDark) FighterHUDTheme.argb(0x1E2837) else palette.trackFill

        val segments = 32
        val overlap = 0.004f
        val sides = floatArrayOf(-1f, 1f)
        s.fillPaint.shader = null
        s.fillPaint.clearShadowLayer()
        for (side in sides) {
            for (i in 0 until segments) {
                val u0 = i.toFloat() / segments
                val u1 = min(1f, (i + 1).toFloat() / segments + overlap)
                buildWingSegmentQuad(s.path, u0, u1, side)
                s.fillPaint.color = if (u0 >= 0.78f) redUnlit else normalUnlit
                canvas.drawPath(s.path, s.fillPaint)
            }
        }

        s.strokePaint.shader = null
        s.strokePaint.pathEffect = null
        s.strokePaint.color = if (palette.isDark) FighterHUDTheme.argb(0x7DA0C4, 0.45f) else palette.surfaceStroke
        s.strokePaint.strokeWidth = 1.4f
        for (side in sides) {
            s.path.reset()
            s.path.moveTo(sweptWingX(0f, side), sweptWingY(0f))
            for (i in 1..24) s.path.lineTo(sweptWingX(i / 24f, side), sweptWingY(i / 24f))
            canvas.drawPath(s.path, s.strokePaint)
        }

        if (fillFrac > 0.01f) {
            s.strokePaint.strokeWidth = 2.4f
            for (layer in 1..5) {
                val dy = layer * 6.5f
                val alpha = max(0.02f, (if (palette.isDark) 0.20f else 0.14f) - layer * 0.024f)
                s.strokePaint.color = FighterHUDTheme.powerRampColor(fillFrac * 0.6f, isRegen, alpha)
                val steps = max(4, ceil(fillFrac * 28.0).toInt())
                for (side in sides) {
                    s.path.reset()
                    s.path.moveTo(sweptWingX(0f, side), sweptWingY(0f, sweptWingThickness(0f) + dy))
                    for (st in 1..steps) {
                        val u = min(fillFrac, st.toFloat() / steps * fillFrac)
                        s.path.lineTo(sweptWingX(u, side), sweptWingY(u, sweptWingThickness(u) + dy))
                    }
                    canvas.drawPath(s.path, s.strokePaint)
                }
            }

            for (side in sides) {
                for (i in 0 until segments) {
                    val u0 = i.toFloat() / segments
                    val u1 = (i + 1).toFloat() / segments
                    if (u0 >= fillFrac) break
                    buildWingSegmentQuad(s.path, u0, min(fillFrac, u1 + overlap), side)
                    s.fillPaint.color = FighterHUDTheme.powerRampColor((u0 + min(fillFrac, u1)) * 0.5f, isRegen, 1f)
                    canvas.drawPath(s.path, s.fillPaint)
                }
            }
        }

        val markerU = max(fillFrac, peakFrac)
        if (markerU > 0.03f) {
            s.strokePaint.color = palette.textPrimary
            s.strokePaint.strokeWidth = 2.6f
            s.strokePaint.strokeCap = Paint.Cap.ROUND
            for (side in sides) {
                val tx = sweptWingX(markerU, side)
                canvas.drawLine(tx, sweptWingY(markerU, -3f), tx, sweptWingY(markerU, sweptWingThickness(markerU) + 4f), s.strokePaint)
            }
        }

        val powerColor = when {
            state.powerWatts == null -> palette.textMuted
            isRegen -> palette.accentRegen
            fillFrac >= 0.72f -> palette.accentDanger
            else -> if (palette.isDark) FighterHUDTheme.HUD_WARM_POWER else palette.accentWarn
        }
        val numW = measureTextWidth(pInfo.value, FighterHUDTheme.FontStyle.HEAVY_ITALIC_DISPLAY, 46f)
        val unitW = measureTextWidth(" W", FighterHUDTheme.FontStyle.BOLD_DISPLAY, 17f)
        val startX = 424f - (numW + unitW) * 0.5f
        drawText(pInfo.value, startX, 334f, FighterHUDTheme.FontStyle.HEAVY_ITALIC_DISPLAY, 46f, powerColor, TextAlignment.LEFT, canvas)
        drawText(" W", startX + numW + 2f, 360f, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 17f, palette.textSecondary, TextAlignment.LEFT, canvas)

        val subtitle = when {
            state.powerWatts == null -> "彦阳未连接 · 峰值 ${state.peakPowerWatts}W"
            isRegen -> "动能回收 · 峰值 ${state.peakPowerWatts}W"
            else -> "实时功率 · 峰值 ${state.peakPowerWatts}W"
        }
        drawText(subtitle, 424f, 400f, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 13f, if (isRegen) palette.accentRegen else palette.textSecondary, TextAlignment.CENTER, canvas)
    }

    private fun drawBottomTelemetryPods(state: HUDRenderState, palette: HUDThemePalette, canvas: Canvas) {
        val s = scratch
        val leftCol1X = 24f; val leftCol2X = 158f
        val labelY = 382f; val valueY = 404f; val footerY = 446f

        drawText("里程", leftCol1X, labelY, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 12.5f, palette.textMuted, TextAlignment.LEFT, canvas)
        val tripStr = String.format(Locale.US, "%.1f", state.tripDistanceKm.finiteOr(0.0))
        val tripW = measureTextWidth(tripStr, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 28f)
        drawText(tripStr, leftCol1X, valueY, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 28f, palette.textPrimary, TextAlignment.LEFT, canvas)
        drawText(" km", leftCol1X + tripW + 2f, valueY + 14f, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 12.5f, palette.textSecondary, TextAlignment.LEFT, canvas)

        drawText("极速", leftCol2X, labelY, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 12.5f, palette.textMuted, TextAlignment.LEFT, canvas)
        drawText(String.format(Locale.US, "%.1f", state.maxSpeedKmh.finiteOr(0.0)), leftCol2X, valueY, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 28f, palette.accentWarn, TextAlignment.LEFT, canvas)

        val dotColor = when {
            state.bmsHasAlarm -> palette.accentDanger
            state.sourceBadge == TelemetrySourceBadge.MOCK -> palette.accentRegen
            state.bmsConnected -> palette.accentPrimary
            state.gpsLocked -> palette.accentWarn
            else -> palette.textMuted
        }
        s.fillPaint.shader = null
        s.fillPaint.color = FighterHUDTheme.withAlpha(dotColor, 0.32f)
        s.ovalF.set(leftCol1X - 2f, footerY + 2f, leftCol1X + 9.5f, footerY + 13.5f)
        canvas.drawOval(s.ovalF, s.fillPaint)
        s.fillPaint.color = dotColor
        s.ovalF.set(leftCol1X, footerY + 4f, leftCol1X + 7.5f, footerY + 11.5f)
        canvas.drawOval(s.ovalF, s.fillPaint)
        drawText("${state.sourceBadge.label} · 均速 ${String.format(Locale.US, "%.1f", state.avgSpeedKmh.finiteOr(0.0))}", leftCol1X + 13f, footerY, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 12.5f, palette.textSecondary, TextAlignment.LEFT, canvas)

        val rightCol1RightX = 686f; val rightCol2RightX = 824f
        drawText("车电", rightCol1RightX, labelY, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 12.5f, palette.textMuted, TextAlignment.RIGHT, canvas)
        val soc = state.socPercent
        val sColor = socColor(soc, palette)
        drawText(soc?.let { "$it%" } ?: "--%", rightCol1RightX, valueY, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 28f, sColor, TextAlignment.RIGHT, canvas)

        s.fillPaint.color = palette.trackFill
        s.rectF.set(rightCol1RightX - 94f, footerY - 6f, rightCol1RightX, footerY - 2f)
        canvas.drawRoundRect(s.rectF, 2f, 2f, s.fillPaint)
        if (soc != null) {
            val fillW = 94f * soc.coerceIn(0, 100) / 100f
            if (fillW > 1f) {
                s.fillPaint.color = sColor
                s.rectF.set(rightCol1RightX - 94f, footerY - 6f, rightCol1RightX - 94f + fillW, footerY - 2f)
                canvas.drawRoundRect(s.rectF, 2f, 2f, s.fillPaint)
            }
        }

        drawText("续航", rightCol2RightX, labelY, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 12.5f, palette.textMuted, TextAlignment.RIGHT, canvas)
        val rangeStr = state.estimatedRangeKm?.let { String.format(Locale.US, "%.1f", it) } ?: "--"
        val kmW = measureTextWidth(" km", FighterHUDTheme.FontStyle.SEMIBOLD_UI, 12.5f)
        drawText(" km", rightCol2RightX, valueY + 14f, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 12.5f, palette.textSecondary, TextAlignment.RIGHT, canvas)
        drawText(rangeStr, rightCol2RightX - kmW - 1f, valueY, FighterHUDTheme.FontStyle.BOLD_DISPLAY, 28f, palette.textPrimary, TextAlignment.RIGHT, canvas)

        val headingStr = "${state.compassCardinal} ${normalizedHeadingInt(state.headingDegrees)}°"
        val rightFooter = state.voltageVolts?.let { String.format(Locale.US, "%.1fV · %s", it, headingStr) } ?: headingStr
        drawText(rightFooter, rightCol2RightX, footerY, FighterHUDTheme.FontStyle.SEMIBOLD_UI, 12.5f, palette.textSecondary, TextAlignment.RIGHT, canvas)
    }

    // MARK: - Vector Maneuver Icons

    internal fun drawManeuverIcon(type: ManeuverType, left: Float, top: Float, width: Float, height: Float, lineWidth: Float, color: Int, canvas: Canvas) {
        val s = scratch
        val minX = left; val maxX = left + width; val minY = top; val maxY = top + height
        val midX = left + width * 0.5f; val midY = top + height * 0.5f
        val headSize = min(width, height) * 0.30f

        s.strokePaint.shader = null
        s.strokePaint.pathEffect = null
        s.strokePaint.color = color
        s.strokePaint.strokeWidth = lineWidth
        s.strokePaint.strokeCap = Paint.Cap.ROUND
        s.strokePaint.strokeJoin = Paint.Join.ROUND
        s.fillPaint.shader = null
        s.fillPaint.color = color

        fun drawArrowHead(tipX: Float, tipY: Float, angleRad: Double, size: Float) {
            s.path.reset()
            s.path.moveTo(tipX + cos(angleRad + 2.42).toFloat() * size, tipY + sin(angleRad + 2.42).toFloat() * size)
            s.path.lineTo(tipX, tipY)
            s.path.lineTo(tipX + cos(angleRad - 2.42).toFloat() * size, tipY + sin(angleRad - 2.42).toFloat() * size)
            canvas.drawPath(s.path, s.strokePaint)
        }

        when (type) {
            ManeuverType.STRAIGHT, ManeuverType.FREE_CRUISE -> {
                val tipY = minY + height * 0.12f
                canvas.drawLine(midX, maxY - height * 0.12f, midX, tipY, s.strokePaint)
                drawArrowHead(midX, tipY, -PI / 2.0, headSize)
            }
            ManeuverType.TURN_LEFT -> {
                val tipX = minX + width * 0.14f; val tipY = minY + height * 0.34f
                s.path.reset()
                s.path.moveTo(maxX - width * 0.24f, maxY - height * 0.12f)
                s.path.lineTo(maxX - width * 0.24f, minY + height * 0.42f)
                s.path.quadTo(maxX - width * 0.24f, minY + height * 0.34f, maxX - width * 0.34f, minY + height * 0.34f)
                s.path.lineTo(tipX, tipY)
                canvas.drawPath(s.path, s.strokePaint)
                drawArrowHead(tipX, tipY, PI, headSize)
            }
            ManeuverType.TURN_RIGHT -> {
                val tipX = maxX - width * 0.14f; val tipY = minY + height * 0.34f
                s.path.reset()
                s.path.moveTo(minX + width * 0.24f, maxY - height * 0.12f)
                s.path.lineTo(minX + width * 0.24f, minY + height * 0.42f)
                s.path.quadTo(minX + width * 0.24f, minY + height * 0.34f, minX + width * 0.34f, minY + height * 0.34f)
                s.path.lineTo(tipX, tipY)
                canvas.drawPath(s.path, s.strokePaint)
                drawArrowHead(tipX, tipY, 0.0, headSize)
            }
            ManeuverType.SLIGHT_LEFT -> {
                val tipX = minX + width * 0.24f; val tipY = minY + height * 0.18f
                s.path.reset(); s.path.moveTo(midX + width * 0.12f, maxY - height * 0.12f); s.path.lineTo(midX + width * 0.12f, midY + height * 0.05f); s.path.lineTo(tipX, tipY)
                canvas.drawPath(s.path, s.strokePaint); drawArrowHead(tipX, tipY, -PI * 0.72, headSize)
            }
            ManeuverType.SLIGHT_RIGHT -> {
                val tipX = maxX - width * 0.24f; val tipY = minY + height * 0.18f
                s.path.reset(); s.path.moveTo(midX - width * 0.12f, maxY - height * 0.12f); s.path.lineTo(midX - width * 0.12f, midY + height * 0.05f); s.path.lineTo(tipX, tipY)
                canvas.drawPath(s.path, s.strokePaint); drawArrowHead(tipX, tipY, -PI * 0.28, headSize)
            }
            ManeuverType.SHARP_LEFT -> {
                val tipX = minX + width * 0.18f; val tipY = maxY - height * 0.30f
                s.path.reset(); s.path.moveTo(maxX - width * 0.22f, maxY - height * 0.12f); s.path.lineTo(maxX - width * 0.22f, minY + height * 0.26f); s.path.lineTo(tipX, tipY)
                canvas.drawPath(s.path, s.strokePaint); drawArrowHead(tipX, tipY, PI * 0.74, headSize)
            }
            ManeuverType.SHARP_RIGHT -> {
                val tipX = maxX - width * 0.18f; val tipY = maxY - height * 0.30f
                s.path.reset(); s.path.moveTo(minX + width * 0.22f, maxY - height * 0.12f); s.path.lineTo(minX + width * 0.22f, minY + height * 0.26f); s.path.lineTo(tipX, tipY)
                canvas.drawPath(s.path, s.strokePaint); drawArrowHead(tipX, tipY, PI * 0.26, headSize)
            }
            ManeuverType.U_TURN -> {
                val tipX = minX + width * 0.26f; val tipY = maxY - height * 0.24f; val arcY = minY + height * 0.36f; val r = width * 0.24f
                s.path.reset(); s.path.moveTo(maxX - width * 0.26f, maxY - height * 0.12f); s.path.lineTo(maxX - width * 0.26f, arcY)
                s.ovalF.set(midX - r, arcY - r, midX + r, arcY + r); s.path.arcTo(s.ovalF, 0f, -180f, false); s.path.lineTo(tipX, tipY)
                canvas.drawPath(s.path, s.strokePaint); drawArrowHead(tipX, tipY, PI / 2.0, headSize)
            }
            ManeuverType.ROUNDABOUT -> {
                s.ovalF.set(midX - width * 0.22f, midY - height * 0.22f, midX + width * 0.22f, midY + height * 0.22f)
                canvas.drawOval(s.ovalF, s.strokePaint)
                val tipY = minY + height * 0.10f
                canvas.drawLine(midX, midY - height * 0.22f, midX, tipY, s.strokePaint)
                drawArrowHead(midX, tipY, -PI / 2.0, headSize * 0.85f)
            }
            ManeuverType.EXIT_ROUNDABOUT -> {
                s.ovalF.set(midX - width * 0.24f, midY - height * 0.16f, midX + width * 0.18f, midY + height * 0.26f)
                canvas.drawOval(s.ovalF, s.strokePaint)
                val tipX = maxX - width * 0.10f; val tipY = minY + height * 0.14f
                canvas.drawLine(midX + width * 0.08f, midY - height * 0.10f, tipX, tipY, s.strokePaint)
                drawArrowHead(tipX, tipY, -PI / 4.0, headSize * 0.90f)
            }
            ManeuverType.DESTINATION -> {
                s.ovalF.set(midX - width * 0.26f, minY + height * 0.14f, midX + width * 0.26f, minY + height * 0.66f)
                canvas.drawOval(s.ovalF, s.strokePaint)
                s.ovalF.set(midX - width * 0.10f, minY + height * 0.30f, midX + width * 0.10f, minY + height * 0.50f)
                canvas.drawOval(s.ovalF, s.fillPaint)
                canvas.drawLine(midX, minY + height * 0.66f, midX, maxY - height * 0.10f, s.strokePaint)
            }
        }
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
        if (hadAnomaly) onRenderAnomaly?.invoke(s.currentThemeTag.ifEmpty { "unknown" }, text)
        textCaptureHandler?.invoke(safeText)
        val paint = s.textPaint
        FighterHUDTheme.applyFont(paint, style, size)

        var displayText = safeText
        if (maxWidth != null && paint.measureText(displayText) > maxWidth && displayText.length > 2) {
            var end = displayText.length
            while (end > 2) {
                end--
                val candidate = displayText.substring(0, end) + "…"
                if (paint.measureText(candidate) <= maxWidth || end == 2) {
                    displayText = candidate
                    break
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
        paint.clearShadowLayer()
        paint.color = color
        canvas.drawText(displayText, x, baselineY, paint)
    }

    companion object {
        private val INVALID_NUMERIC_REGEX = Regex(
            "(?:^|(?<=[^A-Za-z]))[-+]?(?:[Nn][Aa][Nn]|[Ii][Nn][Ff](?:[Ii][Nn][Ii][Tt][Yy])?)(?=$|[\\s|·/°%℃]|[WwVvAaGg](?=$|[^A-Za-z]))"
        )

        fun sanitizeDisplayText(text: String): Pair<String, Boolean> {
            val lower = text.lowercase(Locale.US)
            if (!lower.contains("nan") && !lower.contains("inf")) return text to false
            if (!INVALID_NUMERIC_REGEX.containsMatchIn(text)) return text to false
            return INVALID_NUMERIC_REGEX.replace(text, "--") to true
        }
    }
}
