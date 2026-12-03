package com.ninebotfighterhud.app.core.rendering

import android.graphics.Paint
import android.graphics.RectF
import android.graphics.Typeface
import android.os.Build
import java.util.EnumMap

/**
 * 战机 NAV HUD 配色、安全区常量与字体辅助（纯 android.graphics.Canvas，与 iOS CoreGraphics 1:1 像素级对齐）
 */
object FighterHUDTheme {
    const val BASE_WIDTH = 848f
    const val BASE_HEIGHT = 480f

    /** 九号原生顶栏安全避让高度（y: 0..<44 保持纯黑） */
    const val NINEBOT_TOP_SAFE_HEIGHT = 44f

    /**
     * 九号原生右上角悬浮卡片安全避让矩形（九号避让模式下保持纯黑零绘制）
     * 与 iOS `CGRect(x: 618, y: 44, width: 230, height: 228)` 1:1 对齐，
     * 结合顶栏 0..44 同时完全覆盖 `RectF(620f, 0f, 848f, 184f)` 及下沿悬浮卡禁区。
     */
    val NINEBOT_TOP_RIGHT_SAFE_RECT = RectF(618f, 44f, 848f, 272f)

    /** 统一左上角高德导航视口（全 19 套主题共享固定左上角锚点与统一 216×204 分辨率） */
    val UNIFIED_NAV_OVERLAY_RECT = RectF(10f, 54f, 226f, 258f)

    /** 左侧导航视口（与统一左上角导航窗保持同锚点同分辨率） */
    val LEFT_NAV_RECT = UNIFIED_NAV_OVERLAY_RECT

    /** 手机独立模式下释放的右上角 BMS 遥测舱（与左侧导航视口严格镜像对称：x=622, y=54, w=216, h=204） */
    val RIGHT_STANDALONE_POD_RECT = RectF(622f, 54f, 838f, 258f)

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
        ColorStop(0.00f, 0.85f, 0.99f, 1.00f), // 顶点冰白青
        ColorStop(0.22f, 0.00f, 0.88f, 1.00f), // 电光青
        ColorStop(0.48f, 0.16f, 0.54f, 1.00f), // 战机蓝
        ColorStop(0.70f, 1.00f, 0.70f, 0.14f), // 琥珀金
        ColorStop(0.86f, 1.00f, 0.42f, 0.16f), // 炽烈橙
        ColorStop(1.00f, 1.00f, 0.14f, 0.34f)  // 红线绯红
    )

    /** 功率光刃多段肾上腺素色阶：冰白/青 -> 钴蓝 -> 琥珀 -> 炽橙 -> 绯红 */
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
