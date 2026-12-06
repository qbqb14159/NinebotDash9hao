package com.ninebotfighterhud.app.core.rendering

import android.graphics.Paint
import android.graphics.RectF
import android.graphics.Typeface
import android.os.Build
import com.ninebotfighterhud.app.core.models.HUDRenderState
import com.ninebotfighterhud.app.core.models.HUDSafeAreaMode
import com.ninebotfighterhud.app.core.models.HUDThemeStyle
import java.util.EnumMap

/**
 * 语义化主题调色板（借鉴 NinebotDash 1.6.5 ReactiveThemeCore 规范，与 iOS 1:1 对齐）
 * - 关键约束：亮色主题（如 `DAYLIGHT_PRO`）的 `safeAreaFillHex` 保持与画布一致的亮色（0xF2F5FA），绝不变黑！
 */
data class HUDThemePalette(
    val isDark: Boolean,
    val canvasBgHex: Int,
    val safeAreaFillHex: Int,
    val surfaceFillHex: Int,
    val surfaceStrokeHex: Int,
    val trackFillHex: Int,
    val textPrimaryHex: Int,
    val textSecondaryHex: Int,
    val textMutedHex: Int,
    val accentPrimaryHex: Int,
    val accentSecondaryHex: Int,
    val accentWarnHex: Int,
    val accentDangerHex: Int,
    val accentRegenHex: Int,
    val navCardBgHex: Int,
    val navCardStrokeHex: Int
) {
    val canvasBg: Int get() = FighterHUDTheme.argb(canvasBgHex)
    val safeAreaFill: Int get() = FighterHUDTheme.argb(safeAreaFillHex)
    val surfaceFill: Int get() = FighterHUDTheme.argb(surfaceFillHex, if (isDark) 0.90f else 0.96f)
    val surfaceStroke: Int get() = FighterHUDTheme.argb(surfaceStrokeHex, if (isDark) 0.34f else 0.90f)
    val trackFill: Int get() = FighterHUDTheme.argb(trackFillHex)
    val textPrimary: Int get() = FighterHUDTheme.argb(textPrimaryHex)
    val textSecondary: Int get() = FighterHUDTheme.argb(textSecondaryHex)
    val textMuted: Int get() = FighterHUDTheme.argb(textMutedHex)
    val accentPrimary: Int get() = FighterHUDTheme.argb(accentPrimaryHex)
    val accentSecondary: Int get() = FighterHUDTheme.argb(accentSecondaryHex)
    val accentWarn: Int get() = FighterHUDTheme.argb(accentWarnHex)
    val accentDanger: Int get() = FighterHUDTheme.argb(accentDangerHex)
    val accentRegen: Int get() = FighterHUDTheme.argb(accentRegenHex)
    val navCardBg: Int get() = FighterHUDTheme.argb(navCardBgHex, if (isDark) 0.94f else 0.96f)
    val navCardStroke: Int get() = FighterHUDTheme.argb(navCardStrokeHex, if (isDark) 0.28f else 0.85f)
}

/**
 * 避让区感知的响应式画布槽位解算器（与 iOS `HUDResponsiveStage` 1:1 对齐）
 */
data class HUDResponsiveStage(
    val topSafeY: Float,
    val navActive: Boolean,
    val rightKeepoutActive: Boolean,
    val waveformActive: Boolean,
    val heroCenterX: Float,
    val heroBandRect: RectF,
    val navSlot: RectF,
    val standaloneBMSSlot: RectF,
    val footerRect: RectF,
    val lowerRightSlot: RectF
) {
    companion object {
        fun resolve(state: HUDRenderState): HUDResponsiveStage {
            val rightKeepout = state.safeAreaMode == HUDSafeAreaMode.NINEBOT_AVOIDANCE
            val topSafeY = if (rightKeepout) FighterHUDTheme.NINEBOT_TOP_SAFE_HEIGHT else 14f
            val navActive = state.shouldShowNavWindow
            val waveformActive = state.showPowerWaveformCard

            val leftBound = if (navActive) 232f else 24f
            val rightBound = when {
                rightKeepout -> 612f
                navActive -> 616f
                else -> 824f
            }
            val heroCenterX = when {
                navActive -> 424f
                rightKeepout -> 326f
                else -> 424f
            }
            return HUDResponsiveStage(
                topSafeY = topSafeY,
                navActive = navActive,
                rightKeepoutActive = rightKeepout,
                waveformActive = waveformActive,
                heroCenterX = heroCenterX,
                heroBandRect = RectF(leftBound, topSafeY + 8f, maxOf(leftBound + 220f, rightBound), topSafeY + 246f),
                navSlot = FighterHUDTheme.UNIFIED_NAV_OVERLAY_RECT,
                standaloneBMSSlot = FighterHUDTheme.RIGHT_STANDALONE_POD_RECT,
                footerRect = RectF(18f, 404f, 830f, 468f),
                lowerRightSlot = RectF(618f, 278f, 832f, 390f)
            )
        }
    }
}

/**
 * 战机 NAV HUD 配色、安全区常量与字体辅助（纯 android.graphics.Canvas，与 iOS CoreGraphics 1:1 像素级对齐）
 */
object FighterHUDTheme {
    const val BASE_WIDTH = 848f
    const val BASE_HEIGHT = 480f

    /** 九号原生顶栏安全避让高度（y: 0..<44，深色主题保持纯黑，亮色主题保持亮色底板） */
    const val NINEBOT_TOP_SAFE_HEIGHT = 44f

    /** 九号原生右上角悬浮卡片安全避让矩形 */
    val NINEBOT_TOP_RIGHT_SAFE_RECT = RectF(618f, 44f, 848f, 272f)

    /** 统一左上角高德导航视口（全 21 套主题共享固定左上角锚点与统一 216×204 分辨率） */
    val UNIFIED_NAV_OVERLAY_RECT = RectF(10f, 54f, 226f, 258f)

    /** 左侧导航视口 */
    val LEFT_NAV_RECT = UNIFIED_NAV_OVERLAY_RECT

    /** 手机独立模式下释放的右上角 BMS 遥测舱 */
    val RIGHT_STANDALONE_POD_RECT = RectF(622f, 54f, 838f, 258f)

    /** 亮色主题标准背景色（极简高亮画布与避让窗共用，绝不变黑） */
    const val DAYLIGHT_CANVAS_HEX = 0xF2F5FA

    // MARK: - Colors

    val PURE_BLACK: Int = argb(0x000000)
    val HUD_CYAN: Int = argb(0x00E5FF)
    val HUD_ELECTRIC_BLUE: Int = argb(0x2A85FF)
    val HUD_WHITE: Int = argb(0xFFFFFF)
    val HUD_SOFT_WHITE: Int = argb(0xE8F1FA)
    val HUD_LABEL_GRAY: Int = argb(0x7F95AE)
    val HUD_SUBTEXT: Int = argb(0x9CB2C9)
    val HUD_TRACK_DARK: Int = argb(0x182130)
    val HUD_NAV_CARD_BG: Int = argb(0x060D1A)

    val HUD_EMERALD: Int = argb(0x18E88A)
    val HUD_AMBER: Int = argb(0xFFB020)
    val HUD_ORANGE: Int = argb(0xFF6B2B)
    val HUD_CRIMSON: Int = argb(0xFF2452)
    val HUD_REDLINE_WHITE: Int = argb(0xFFE6EC)
    val HUD_WARM_POWER: Int = argb(0xFFF3D9)
    val HUD_HOT_POWER: Int = argb(0xFF7B5C)

    fun palette(state: HUDRenderState): HUDThemePalette =
        palette(state.themeStyle, isLight = state.isLightAppearance)

    fun palette(style: HUDThemeStyle, isLight: Boolean? = null): HUDThemePalette {
        val light = isLight ?: style.prefersLightMap
        if (light) {
            return when (style) {
                HUDThemeStyle.DAYLIGHT_PRO -> lightPalette(0x0066FF, 0x0284C7)
                HUDThemeStyle.FIGHTER_NAV -> lightPalette(0x0284C7, 0x2563EB)
                HUDThemeStyle.GT_COCKPIT -> lightPalette(0xDC2626, 0x475569)
                HUDThemeStyle.BMW_M_SPORT -> lightPalette(0x0077CC, 0xE11D48)
                HUDThemeStyle.DUCATI_TRACK -> lightPalette(0xEA580C, 0xDC2626)
                HUDThemeStyle.KINETIK_RED -> lightPalette(0xE11D48, 0x1E293B)
                HUDThemeStyle.PURE_GT -> lightPalette(0xDC2626, 0x475569)
                HUDThemeStyle.SCUDERIA_YELLOW -> lightPalette(0xEAB308, 0xDC2626)
                HUDThemeStyle.WARP_TUNNEL -> lightPalette(0x2563EB, 0x7C3AED)
                HUDThemeStyle.BLADE_SPORT -> lightPalette(0xEA580C, 0xD97706)
                HUDThemeStyle.APEX_DIAL -> lightPalette(0xDC2626, 0x475569)
                HUDThemeStyle.CYBER_SPORT -> lightPalette(0x9333EA, 0x0284C7)
                HUDThemeStyle.HYPERDRIVE -> lightPalette(0x0D9488, 0x0284C7)
                HUDThemeStyle.INTERSTELLAR_WARP -> lightPalette(0xEA580C, 0xD97706)
                HUDThemeStyle.CLASSIC_TWIN_DIAL -> lightPalette(0xC2410C, 0x334155)
                HUDThemeStyle.MOON -> lightPalette(0x475569, 0x64748B)
                HUDThemeStyle.LIGHT_DOTS -> lightPalette(0xD97706, 0xF59E0B)
                HUDThemeStyle.POCKET_ARCADE -> lightPalette(0x15803D, 0x16A34A)
                HUDThemeStyle.COIN_OP -> lightPalette(0xA21CAF, 0x0284C7)
                HUDThemeStyle.WINDLINE -> lightPalette(0x0284C7, 0x0891B2)
                HUDThemeStyle.ORBITAL_POST -> lightPalette(0xD97706, 0x0284C7)
                HUDThemeStyle.PURE_MAP -> lightPalette(0x1677FF, 0x00B274)
                HUDThemeStyle.AURORA_CHORD -> lightPalette(0x0D9488, 0x7C3AED)
                HUDThemeStyle.FIREFLY -> lightPalette(0x16A34A, 0xD97706)
                HUDThemeStyle.POWER_FX -> lightPalette(0xE11D48, 0x2563EB)
            }
        }
        return when (style) {
            HUDThemeStyle.DAYLIGHT_PRO -> lightPalette(0x0066FF, 0x0284C7)
            HUDThemeStyle.FIGHTER_NAV -> darkPalette(0x00E5FF, 0x2A85FF, 0x07101E, 0x1E3A5F)
            HUDThemeStyle.GT_COCKPIT -> darkPalette(0xFF2D46, 0xD6DEE8, 0x0B0E14, 0x2A3242)
            HUDThemeStyle.BMW_M_SPORT -> darkPalette(0x00A8FF, 0xE11D48, 0x070D1A, 0x1D3557)
            HUDThemeStyle.DUCATI_TRACK -> darkPalette(0xFF551A, 0xFF2438, 0x100A0C, 0x3D1C22)
            HUDThemeStyle.KINETIK_RED -> darkPalette(0xF52246, 0xFFFFFF, 0x0E090D, 0x3A1A26)
            HUDThemeStyle.PURE_GT -> darkPalette(0xDC2638, 0xC8D3E0, 0x0A0D12, 0x2A313D)
            HUDThemeStyle.SCUDERIA_YELLOW -> darkPalette(0xFFD000, 0xE11D2E, 0x110F08, 0x3F3618)
            HUDThemeStyle.WARP_TUNNEL -> darkPalette(0x60A5FA, 0xA78BFA, 0x070B19, 0x263566)
            HUDThemeStyle.BLADE_SPORT -> darkPalette(0xFF5E1A, 0xFFB020, 0x0F0B08, 0x3C2617)
            HUDThemeStyle.APEX_DIAL -> darkPalette(0xEB4636, 0x94A3B8, 0x0B0D11, 0x2C333F)
            HUDThemeStyle.CYBER_SPORT -> darkPalette(0xB84DFF, 0x00E5FF, 0x0B0717, 0x3A1F5E)
            HUDThemeStyle.HYPERDRIVE -> darkPalette(0x00F2C7, 0x38BDF8, 0x051116, 0x14414A)
            HUDThemeStyle.INTERSTELLAR_WARP -> darkPalette(0xFF7024, 0xFDE047, 0x0E0907, 0x422618)
            HUDThemeStyle.CLASSIC_TWIN_DIAL -> darkPalette(0xF58B2A, 0xF3E6C8, 0x0E0C0A, 0x3B3022)
            HUDThemeStyle.MOON -> darkPalette(0xD8E0F2, 0x8BA0C4, 0x080A10, 0x232A3A)
            HUDThemeStyle.LIGHT_DOTS -> darkPalette(0xFFC738, 0xFFE8A3, 0x0B0A07, 0x38301B)
            HUDThemeStyle.POCKET_ARCADE -> darkPalette(0x34F57A, 0x86EFAC, 0x06120A, 0x1A472A)
            HUDThemeStyle.COIN_OP -> darkPalette(0xD946EF, 0x38BDF8, 0x100617, 0x4A1D66)
            HUDThemeStyle.WINDLINE -> darkPalette(0x5CD6FF, 0xA5F3FC, 0x060E16, 0x1B394D)
            HUDThemeStyle.ORBITAL_POST -> darkPalette(0xFA9E2E, 0x67E8F9, 0x0A0E14, 0x333F52)
            HUDThemeStyle.PURE_MAP -> darkPalette(0x3B82F6, 0x10B981, 0x09111E, 0x1E3A5F)
            HUDThemeStyle.AURORA_CHORD -> darkPalette(0x2EEBC2, 0x8B5CF6, 0x061019, 0x1A3D4C)
            HUDThemeStyle.FIREFLY -> darkPalette(0x8FFA6B, 0xFBBF24, 0x07120D, 0x1E4229)
            HUDThemeStyle.POWER_FX -> darkPalette(0xFF3B7F, 0x00E5FF, 0x110713, 0x451A3E)
        }
    }

    private fun lightPalette(accent: Int, secondary: Int) = HUDThemePalette(
        isDark = false,
        canvasBgHex = DAYLIGHT_CANVAS_HEX,
        safeAreaFillHex = DAYLIGHT_CANVAS_HEX,
        surfaceFillHex = 0xFFFFFF,
        surfaceStrokeHex = 0xCBD5E1,
        trackFillHex = 0xDCE4F0,
        textPrimaryHex = 0x0C121E,
        textSecondaryHex = 0x334155,
        textMutedHex = 0x64748B,
        accentPrimaryHex = accent,
        accentSecondaryHex = secondary,
        accentWarnHex = 0xD97706,
        accentDangerHex = 0xDC2626,
        accentRegenHex = 0x059669,
        navCardBgHex = 0xFFFFFF,
        navCardStrokeHex = 0xCBD5E1
    )

    private fun darkPalette(accent: Int, secondary: Int, surface: Int, stroke: Int) = HUDThemePalette(
        isDark = true,
        canvasBgHex = 0x000000,
        safeAreaFillHex = 0x000000,
        surfaceFillHex = surface,
        surfaceStrokeHex = stroke,
        trackFillHex = 0x182130,
        textPrimaryHex = 0xFFFFFF,
        textSecondaryHex = 0xCBD8E6,
        textMutedHex = 0x7F95AE,
        accentPrimaryHex = accent,
        accentSecondaryHex = secondary,
        accentWarnHex = 0xFFB020,
        accentDangerHex = 0xFF2452,
        accentRegenHex = 0x18E88A,
        navCardBgHex = 0x050B16,
        navCardStrokeHex = stroke
    )

    fun argb(hex: Int, alpha: Float = 1f): Int {
        val a = (alpha.coerceIn(0f, 1f) * 255f + 0.5f).toInt() and 0xFF
        return (a shl 24) or (hex and 0x00FFFFFF)
    }

    fun withAlpha(color: Int, alpha: Float): Int {
        val a = (alpha.coerceIn(0f, 1f) * 255f + 0.5f).toInt() and 0xFF
        return (a shl 24) or (color and 0x00FFFFFF)
    }

    fun lerpColor(
        r1: Float, g1: Float, b1: Float,
        r2: Float, g2: Float, b2: Float,
        t: Float,
        alpha: Float = 1f
    ): Int {
        val c = t.coerceIn(0f, 1f)
        val a = (alpha.coerceIn(0f, 1f) * 255f + 0.5f).toInt() and 0xFF
        val r = ((r1 + (r2 - r1) * c).coerceIn(0f, 1f) * 255f + 0.5f).toInt() and 0xFF
        val g = ((g1 + (g2 - g1) * c).coerceIn(0f, 1f) * 255f + 0.5f).toInt() and 0xFF
        val b = ((b1 + (b2 - b1) * c).coerceIn(0f, 1f) * 255f + 0.5f).toInt() and 0xFF
        return (a shl 24) or (r shl 16) or (g shl 8) or b
    }

    private data class ColorStop(val t: Float, val r: Float, val g: Float, val b: Float)

    private val POWER_RAMP_STOPS = arrayOf(
        ColorStop(0.00f, 0.85f, 0.99f, 1.00f),
        ColorStop(0.22f, 0.00f, 0.88f, 1.00f),
        ColorStop(0.48f, 0.16f, 0.54f, 1.00f),
        ColorStop(0.70f, 1.00f, 0.70f, 0.14f),
        ColorStop(0.86f, 1.00f, 0.42f, 0.16f),
        ColorStop(1.00f, 1.00f, 0.14f, 0.34f)
    )

    /** 自适应加速输出满刻度（单调上浮分段取整：500W 起步，兼容日常代步至 20kW+ 改装车） */
    fun adaptiveOutputPowerScale(peakOutputWatts: Double): Double {
        val p = if (peakOutputWatts.isFinite()) maxOf(0.0, peakOutputWatts) else 0.0
        return when {
            p <= 500.0 -> 500.0
            p <= 1000.0 -> kotlin.math.ceil(p / 100.0) * 100.0
            p <= 2500.0 -> kotlin.math.ceil(p / 250.0) * 250.0
            p <= 10000.0 -> kotlin.math.ceil(p / 500.0) * 500.0
            else -> kotlin.math.ceil(p / 1000.0) * 1000.0
        }
    }

    /** 自适应动能回收满刻度（与加速独立分开计算：200W 起步，按 100 / 250 / 500W 分段向上取整） */
    fun adaptiveRegenPowerScale(peakRegenAbsWatts: Double): Double {
        val p = if (peakRegenAbsWatts.isFinite()) kotlin.math.abs(peakRegenAbsWatts) else 0.0
        return when {
            p <= 200.0 -> 200.0
            p <= 1000.0 -> kotlin.math.ceil(p / 100.0) * 100.0
            p <= 3000.0 -> kotlin.math.ceil(p / 250.0) * 250.0
            else -> kotlin.math.ceil(p / 500.0) * 500.0
        }
    }

    fun powerRampColor(fraction: Float, isRegen: Boolean, alpha: Float = 1f): Int {
        val t = fraction.coerceIn(0f, 1f)
        if (isRegen) {
            return lerpColor(0.68f, 1.0f, 0.88f, 0.06f, 0.88f, 0.50f, t, alpha)
        }
        for (i in 0 until POWER_RAMP_STOPS.size - 1) {
            val s0 = POWER_RAMP_STOPS[i]
            val s1 = POWER_RAMP_STOPS[i + 1]
            if (t <= s1.t) {
                val localT = (t - s0.t) / maxOf(0.0001f, s1.t - s0.t)
                return lerpColor(s0.r, s0.g, s0.b, s1.r, s1.g, s1.b, localT, alpha)
            }
        }
        val last = POWER_RAMP_STOPS.last()
        return lerpColor(last.r, last.g, last.b, last.r, last.g, last.b, 1f, alpha)
    }

    // MARK: - Font Cache

    enum class FontStyle {
        HEAVY_ITALIC_DISPLAY,
        BOLD_DISPLAY,
        SEMIBOLD_UI,
        MEDIUM_UI,
        BOLD_ITALIC_UI
    }

    private val typefaceCache: Map<FontStyle, Typeface> by lazy {
        EnumMap<FontStyle, Typeface>(FontStyle::class.java).apply {
            for (style in FontStyle.entries) {
                put(style, createTypeface(style))
            }
        }
    }

    private fun createTypeface(style: FontStyle): Typeface {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            val weight = when (style) {
                FontStyle.HEAVY_ITALIC_DISPLAY -> 900
                FontStyle.BOLD_DISPLAY -> 700
                FontStyle.SEMIBOLD_UI -> 600
                FontStyle.MEDIUM_UI -> 500
                FontStyle.BOLD_ITALIC_UI -> 700
            }
            Typeface.create(Typeface.SANS_SERIF, weight, false)
        } else {
            val legacyStyle = when (style) {
                FontStyle.HEAVY_ITALIC_DISPLAY,
                FontStyle.BOLD_DISPLAY,
                FontStyle.SEMIBOLD_UI,
                FontStyle.BOLD_ITALIC_UI -> Typeface.BOLD
                FontStyle.MEDIUM_UI -> Typeface.NORMAL
            }
            Typeface.create(Typeface.SANS_SERIF, legacyStyle)
        }
    }

    fun typeface(style: FontStyle): Typeface = typefaceCache[style] ?: Typeface.SANS_SERIF

    fun applyFont(paint: Paint, style: FontStyle, size: Float) {
        paint.typeface = typeface(style)
        paint.textSize = size
        paint.textSkewX = when (style) {
            FontStyle.HEAVY_ITALIC_DISPLAY -> -0.18f
            FontStyle.BOLD_ITALIC_UI -> -0.15f
            else -> 0f
        }
        paint.isFakeBoldText = Build.VERSION.SDK_INT < Build.VERSION_CODES.P &&
            style == FontStyle.HEAVY_ITALIC_DISPLAY
        paint.fontFeatureSettings = "tnum"
    }
}
