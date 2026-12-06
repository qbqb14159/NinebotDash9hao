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
