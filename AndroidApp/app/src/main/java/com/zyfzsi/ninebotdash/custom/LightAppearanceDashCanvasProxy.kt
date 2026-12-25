// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.custom

import com.zyfzsi.ninebotdash.renderer.DashCanvas
import com.zyfzsi.ninebotdash.renderer.DashColor
import com.zyfzsi.ninebotdash.renderer.DashFontDesign
import com.zyfzsi.ninebotdash.renderer.DashFontWeight
import com.zyfzsi.ninebotdash.renderer.DashLineCap
import com.zyfzsi.ninebotdash.renderer.DashLineJoin
import com.zyfzsi.ninebotdash.renderer.DashPath
import com.zyfzsi.ninebotdash.renderer.DashRect
import com.zyfzsi.ninebotdash.renderer.DashScreenProfile
import com.zyfzsi.ninebotdash.renderer.DashTextAlign
import kotlin.math.max
import kotlin.math.min

/**
 * Thread-safe global toggle for the canvas-level daytime white-background mode.
 * When enabled, every dark-appearance theme (current and future upstream themes)
 * automatically renders with a crisp white daytime backdrop without modifying
 * any upstream theme source files.
 */
object GlobalDashboardLightMode {
    @Volatile
    private var _isEnabled: Boolean = false

    var isEnabled: Boolean
        get() = _isEnabled
        set(value) {
            if (_isEnabled != value) {
                _isEnabled = value
                com.zyfzsi.ninebotdash.core.custom.CustomDiagnosticLogStore.shared.info(
                    module = com.zyfzsi.ninebotdash.core.custom.CustomDiagModule.GUARD_HUD,
                    event = "light_mode_toggled",
                    message = if (value) "仪表盘浅色日间模式已开启" else "仪表盘浅色日间模式已关闭",
                    kv = mapOf("enabled" to value.toString())
                )
            }
        }
}

/** Local luminance statistics sampled from pixels already rendered beneath a text region. */
data class LocalBackdropStats(
    val meanLuma: Double,
    val minLuma: Double,
    val maxLuma: Double,
    val sampleCount: Int
) {
    val safeMeanLuma: Double = min(1.0, max(0.0, if (meanLuma.isFinite()) meanLuma else 0.5))
    val safeMinLuma: Double = min(1.0, max(0.0, if (minLuma.isFinite()) minLuma else safeMeanLuma))
    val safeMaxLuma: Double = min(1.0, max(safeMinLuma, if (maxLuma.isFinite()) maxLuma else safeMeanLuma))
    val safeSampleCount: Int = max(0, sampleCount)
    val lumaRange: Double get() = max(0.0, safeMaxLuma - safeMinLuma)
}

/**
 * Optional capability implemented by raster-backed [DashCanvas] implementations to sample
 * local pixel luminance beneath text without modifying the upstream `DashCanvas` interface.
 */
interface DashCanvasLocalLuminanceSampling {
    fun sampleLocalBackdropLuminance(inLogicalRect: DashRect): LocalBackdropStats?
}

/** Resolved text styling after local-contrast adaptation over an image/pattern backdrop. */
data class ResolvedBackdropTextStyle(
    val color: DashColor,
    val strokeColor: DashColor?,
    val strokeWidthPercent: Double,
    val glowColor: DashColor?
)

/**
 * Maps dark-cockpit [DashColor] (0..255 RGB, 0..1 alpha) into crisp daytime
 * white-background equivalents while preserving vivid brand/telemetry hues.
 * Exact 1:1 port of iOS `LightAppearanceColorMapper` (including THEME-01 & QA-F1-03).
 */
object LightAppearanceColorMapper {
    enum class Role {
        SURFACE,
        FOREGROUND,
        GLOW
    }

    fun mapColor(color: DashColor, role: Role): DashColor {
        val nr = clamp01(color.r / 255.0)
        val ng = clamp01(color.g / 255.0)
        val nb = clamp01(color.b / 255.0)
        val a = clamp01(color.a)

        val maxC = max(nr, max(ng, nb))
        val minC = min(nr, min(ng, nb))
        val chroma = maxC - minC
        val luma = 0.299 * nr + 0.587 * ng + 0.114 * nb
        val isNeutral = chroma < 0.12

        return when (role) {
            Role.SURFACE -> {
                if (isNeutral) {
                    when {
                        luma < 0.28 -> {
                            val t = luma / 0.28
                            val v = 0.988 - t * 0.088
                            DashColor(
                                r = v * 255.0,
                                g = min(1.0, v + 0.003) * 255.0,
                                b = min(1.0, v + 0.008) * 255.0,
                                a = a
                            )
                        }
                        luma < 0.65 -> {
                            val t = (luma - 0.28) / 0.37
                            val v = 0.89 - t * 0.20
                            DashColor(
                                r = v * 255.0,
                                g = v * 255.0,
                                b = min(1.0, v + 0.01) * 255.0,
                                a = a
                            )
                        }
                        else -> {
                            val v = max(0.10, 1.0 - luma)
                            DashColor(r = v * 255.0, g = v * 255.0, b = v * 255.0, a = a)
                        }
                    }
                } else {
                    if (luma < 0.16 && maxC < 0.32) {
                        val tintMix = 0.10
                        val base = 0.96
                        val denom = max(0.01, maxC)
                        val outR = base * (1.0 - tintMix) + (nr / denom) * tintMix
                        val outG = base * (1.0 - tintMix) + (ng / denom) * tintMix
                        val outB = base * (1.0 - tintMix) + (nb / denom) * tintMix
                        DashColor(r = outR * 255.0, g = outG * 255.0, b = outB * 255.0, a = a)
                    } else {
                        darkenBrightAccent(nr, ng, nb, luma, a, maxLuma = 0.58)
                    }
                }
            }

            Role.FOREGROUND -> {
                if (isNeutral) {
                    when {
                        luma > 0.58 -> {
                            val v = (1.0 - luma) * 0.45 + 0.06
                            DashColor(
                                r = v * 255.0,
                                g = v * 255.0,
                                b = min(1.0, v + 0.015) * 255.0,
                                a = a
                            )
                        }
                        luma < 0.25 -> {
                            val v = 0.86 - luma * 0.36
                            DashColor(
                                r = v * 255.0,
                                g = v * 255.0,
                                b = min(1.0, v + 0.015) * 255.0,
                                a = a
                            )
                        }
                        else -> {
                            val t = (luma - 0.25) / 0.33
                            val v = 0.56 - t * 0.26
                            DashColor(
                                r = v * 255.0,
                                g = v * 255.0,
                                b = min(1.0, v + 0.015) * 255.0,
                                a = a
                            )
                        }
                    }
                } else {
                    darkenBrightAccent(nr, ng, nb, luma, a, maxLuma = 0.50)
                }
            }

            Role.GLOW -> {
                val mapped = mapColor(color, Role.FOREGROUND)
                DashColor(r = mapped.r, g = mapped.g, b = mapped.b, a = mapped.a * 0.26)
            }
        }
    }

    /**
     * Adapts text fill, stroke, and glow to the local luminance directly behind the text rect
     * (prioritizing local legibility over whole-image average brightness).
     */
    fun resolveTextAppearanceOverBackdrop(
        color: DashColor,
        strokeColor: DashColor?,
        strokeWidthPercent: Double,
        glowColor: DashColor?,
        backdrop: LocalBackdropStats
    ): ResolvedBackdropTextStyle {
        val nr = clamp01(color.r / 255.0)
        val ng = clamp01(color.g / 255.0)
        val nb = clamp01(color.b / 255.0)
        val a = clamp01(color.a)

        val maxC = max(nr, max(ng, nb))
        val minC = min(nr, min(ng, nb))
        val chroma = maxC - minC
        val luma = 0.299 * nr + 0.587 * ng + 0.114 * nb
        val isNeutral = chroma < 0.12

        val bgLuma = backdrop.safeMeanLuma
        val isBusyPattern = backdrop.lumaRange >= 0.35
        val isMidToneBand = bgLuma in 0.44..0.56
        val callerHasStroke = strokeColor != null && strokeWidthPercent != 0.0

        val outColor: DashColor
        val textIsLight: Boolean

        if (isNeutral) {
            if (bgLuma < 0.44) {
                outColor = DashColor(r = 247.0, g = 250.0, b = 255.0, a = a)
                textIsLight = true
            } else if (bgLuma > 0.56) {
                outColor = DashColor(r = 16.0, g = 21.0, b = 28.0, a = a)
                textIsLight = false
            } else if (bgLuma < 0.50) {
                outColor = DashColor(r = 247.0, g = 250.0, b = 255.0, a = a)
                textIsLight = true
            } else {
                outColor = DashColor(r = 16.0, g = 21.0, b = 28.0, a = a)
                textIsLight = false
            }
        } else {
            if (bgLuma >= 0.48) {
                outColor = mapColor(color, Role.FOREGROUND)
                textIsLight = false
            } else {
                outColor = if (luma < 0.34 && luma > 0.001) {
                    val lift = min(1.85, 0.42 / luma)
                    DashColor(
                        r = clamp01(nr * lift) * 255.0,
                        g = clamp01(ng * lift) * 255.0,
                        b = clamp01(nb * lift) * 255.0,
                        a = a
                    )
                } else {
                    DashColor(r = nr * 255.0, g = ng * 255.0, b = nb * 255.0, a = a)
                }
                val outLuma = (0.299 * outColor.r + 0.587 * outColor.g + 0.114 * outColor.b) / 255.0
                textIsLight = outLuma >= 0.45
            }
        }

        val outStrokeColor: DashColor?
        val outStrokeWidth: Double
        if (callerHasStroke && strokeColor != null) {
            outStrokeWidth = strokeWidthPercent
            val sAlpha = clamp01(strokeColor.a)
            outStrokeColor = if (textIsLight) {
                DashColor(r = 12.0, g = 16.0, b = 24.0, a = max(0.70, sAlpha))
            } else {
                DashColor(r = 248.0, g = 251.0, b = 255.0, a = max(0.75, sAlpha))
            }
        } else if (isMidToneBand || isBusyPattern) {
            outStrokeWidth = if (isNeutral) -4.0 else -3.5
            outStrokeColor = if (textIsLight) {
                DashColor(r = 12.0, g = 16.0, b = 24.0, a = 0.78 * a)
            } else {
                DashColor(r = 250.0, g = 252.0, b = 255.0, a = 0.82 * a)
            }
        } else {
            outStrokeColor = null
            outStrokeWidth = 0.0
        }

        val outGlow = glowColor?.let { glow ->
            if (bgLuma < 0.48) {
                DashColor(
                    r = clamp01(glow.r / 255.0) * 255.0,
                    g = clamp01(glow.g / 255.0) * 255.0,
                    b = clamp01(glow.b / 255.0) * 255.0,
                    a = clamp01(glow.a) * 0.45
                )
            } else {
                mapColor(glow, Role.GLOW)
            }
        }

        return ResolvedBackdropTextStyle(
            color = outColor,
            strokeColor = outStrokeColor,
            strokeWidthPercent = outStrokeWidth,
            glowColor = outGlow
        )
    }

    /**
     * Adapts gradient text stops and glow over an image/pattern backdrop (THEME-01 + QA-F1-03).
     */
    fun resolveGradientTextOverBackdrop(
        colors: List<DashColor>,
        glowColor: DashColor,
        backdrop: LocalBackdropStats
    ): Pair<List<DashColor>, DashColor> {
        val bgLuma = backdrop.safeMeanLuma
        if (bgLuma < 0.46) {
            val adapted = colors.map { c ->
                val nr = clamp01(c.r / 255.0)
                val ng = clamp01(c.g / 255.0)
                val nb = clamp01(c.b / 255.0)
                val a = clamp01(c.a)
                val chroma = max(nr, max(ng, nb)) - min(nr, min(ng, nb))
                val luma = 0.299 * nr + 0.587 * ng + 0.114 * nb
                if (chroma < 0.12) {
                    val v = 0.76 + luma * 0.22
                    DashColor(
                        r = v * 255.0,
                        g = min(1.0, v + 0.008) * 255.0,
                        b = min(1.0, v + 0.02) * 255.0,
                        a = a
                    )
                } else if (luma < 0.34 && luma > 0.001) {
                    val lift = min(1.85, 0.42 / luma)
                    DashColor(
                        r = clamp01(nr * lift) * 255.0,
                        g = clamp01(ng * lift) * 255.0,
                        b = clamp01(nb * lift) * 255.0,
                        a = a
                    )
                } else {
                    DashColor(r = nr * 255.0, g = ng * 255.0, b = nb * 255.0, a = a)
                }
            }
            val adaptedGlow = DashColor(
                r = clamp01(glowColor.r / 255.0) * 255.0,
                g = clamp01(glowColor.g / 255.0) * 255.0,
                b = clamp01(glowColor.b / 255.0) * 255.0,
                a = clamp01(glowColor.a) * 0.45
            )
            return adapted to adaptedGlow
        }

        // QA-F1-03: Bright backdrop (bgLuma >= 0.46): neutral gradient stops map monotonically
        // into dark high-contrast band [0.06, 0.28], preserving alpha and stop gradation.
        val adapted = colors.map { c ->
            val nr = clamp01(c.r / 255.0)
            val ng = clamp01(c.g / 255.0)
            val nb = clamp01(c.b / 255.0)
            val a = clamp01(c.a)
            val chroma = max(nr, max(ng, nb)) - min(nr, min(ng, nb))
            val luma = 0.299 * nr + 0.587 * ng + 0.114 * nb
            if (chroma < 0.12) {
                val v = 0.06 + luma * 0.22
                DashColor(
                    r = v * 255.0,
                    g = v * 255.0,
                    b = min(1.0, v + 0.015) * 255.0,
                    a = a
                )
            } else {
                mapColor(c, Role.FOREGROUND)
            }
        }
        return adapted to mapColor(glowColor, Role.GLOW)
    }

    private fun darkenBrightAccent(
        nr: Double,
        ng: Double,
        nb: Double,
        luma: Double,
        a: Double,
        maxLuma: Double
    ): DashColor {
        if (luma <= maxLuma || luma <= 0.001) {
            return DashColor(r = nr * 255.0, g = ng * 255.0, b = nb * 255.0, a = a)
        }
        val scale = maxLuma / luma
        return DashColor(
            r = clamp01(nr * scale) * 255.0,
            g = clamp01(ng * scale) * 255.0,
            b = clamp01(nb * scale) * 255.0,
            a = a
        )
    }

    private fun clamp01(v: Double): Double = min(1.0, max(0.0, v))
}

/**
 * Zero-conflict [DashCanvas] proxy that converts any dark-appearance theme into
 * a high-contrast daytime white-background cockpit on the fly.
 * Instantiated fresh per frame, ensuring zero cross-frame or theme-switch cache contamination.
 */
class LightAppearanceDashCanvasProxy(private val base: DashCanvas) : DashCanvas {
    private var hasDrawnImageBackdrop: Boolean = false

    override val screen: DashScreenProfile
        get() = base.screen

    override fun save() = base.save()
    override fun restore() = base.restore()
    override fun translate(dx: Double, dy: Double) = base.translate(dx, dy)
    override fun scale(sx: Double, sy: Double) = base.scale(sx, sy)
    override fun clipRect(rect: DashRect) = base.clipRect(rect)
    override fun clipPath(path: DashPath, evenOdd: Boolean) = base.clipPath(path, evenOdd)
    override fun clipStrokedPath(
        path: DashPath,
        lineWidth: Double,
        cap: DashLineCap,
        join: DashLineJoin
    ) = base.clipStrokedPath(path, lineWidth, cap, join)

    override fun clipOutKeepouts() = base.clipOutKeepouts()
    override fun clipOutNinebotKeepouts() = base.clipOutNinebotKeepouts()

    override fun setShadow(blur: Double, color: DashColor) {
        base.setShadow(blur * 0.35, LightAppearanceColorMapper.mapColor(color, LightAppearanceColorMapper.Role.GLOW))
    }

    override fun clearShadow() = base.clearShadow()
    override fun setFontDesign(design: DashFontDesign) = base.setFontDesign(design)

    override fun fillRect(rect: DashRect, color: DashColor) {
        val role = if (rect.width * rect.height >= 2400.0) {
            LightAppearanceColorMapper.Role.SURFACE
        } else {
            LightAppearanceColorMapper.Role.FOREGROUND
        }
        base.fillRect(rect, LightAppearanceColorMapper.mapColor(color, role))
    }

    override fun fillPath(path: DashPath, color: DashColor) {
        base.fillPath(path, LightAppearanceColorMapper.mapColor(color, LightAppearanceColorMapper.Role.FOREGROUND))
    }

    override fun strokePath(
        path: DashPath,
        color: DashColor,
        lineWidth: Double,
        cap: DashLineCap,
        join: DashLineJoin,
        dash: List<Double>?
    ) {
        base.strokePath(
            path = path,
            color = LightAppearanceColorMapper.mapColor(color, LightAppearanceColorMapper.Role.FOREGROUND),
            lineWidth = lineWidth,
            cap = cap,
            join = join,
            dash = dash
        )
    }

    override fun fillCircle(cx: Double, cy: Double, radius: Double, color: DashColor) {
        val role = if (radius >= 48.0) {
            LightAppearanceColorMapper.Role.SURFACE
        } else {
            LightAppearanceColorMapper.Role.FOREGROUND
        }
        base.fillCircle(cx, cy, radius, LightAppearanceColorMapper.mapColor(color, role))
    }

    override fun drawLine(
        x1: Double,
        y1: Double,
        x2: Double,
        y2: Double,
        color: DashColor,
        width: Double,
        cap: DashLineCap
    ) {
        base.drawLine(
            x1 = x1,
            y1 = y1,
            x2 = x2,
            y2 = y2,
            color = LightAppearanceColorMapper.mapColor(color, LightAppearanceColorMapper.Role.FOREGROUND),
            width = width,
            cap = cap
        )
    }

    override fun drawArc(
        cx: Double,
        cy: Double,
        radius: Double,
        startDeg: Double,
        endDeg: Double,
        color: DashColor,
        lineWidth: Double,
        cap: DashLineCap
    ) {
        base.drawArc(
            cx = cx,
            cy = cy,
            radius = radius,
            startDeg = startDeg,
            endDeg = endDeg,
            color = LightAppearanceColorMapper.mapColor(color, LightAppearanceColorMapper.Role.FOREGROUND),
            lineWidth = lineWidth,
            cap = cap
        )
    }

    override fun drawPill(rect: DashRect, fill: DashColor, stroke: DashColor, radius: Double) {
        base.drawPill(
            rect = rect,
            fill = LightAppearanceColorMapper.mapColor(fill, LightAppearanceColorMapper.Role.SURFACE),
            stroke = LightAppearanceColorMapper.mapColor(stroke, LightAppearanceColorMapper.Role.FOREGROUND),
            radius = radius
        )
    }

    override fun drawSolidCard(rect: DashRect, fill: DashColor, stroke: DashColor, radius: Double) {
        base.drawSolidCard(
            rect = rect,
            fill = LightAppearanceColorMapper.mapColor(fill, LightAppearanceColorMapper.Role.SURFACE),
            stroke = LightAppearanceColorMapper.mapColor(stroke, LightAppearanceColorMapper.Role.FOREGROUND),
            radius = radius
        )
    }

    override fun drawGlassCard(rect: DashRect) {
        base.drawSolidCard(
            rect = rect,
            fill = DashColor(r = 244.0, g = 247.0, b = 251.0, a = 0.92),
            stroke = DashColor(r = 204.0, g = 213.0, b = 225.0, a = 0.90),
            radius = 14.0
        )
    }

    override fun fillLinearGradient(
        rect: DashRect,
        x1: Double,
        y1: Double,
        x2: Double,
        y2: Double,
        colors: List<DashColor>,
        locations: List<Double>?
    ) {
        val role = if (rect.width * rect.height >= 2400.0) {
            LightAppearanceColorMapper.Role.SURFACE
        } else {
            LightAppearanceColorMapper.Role.FOREGROUND
        }
        base.fillLinearGradient(
            rect = rect,
            x1 = x1,
            y1 = y1,
            x2 = x2,
            y2 = y2,
            colors = colors.map { LightAppearanceColorMapper.mapColor(it, role) },
            locations = locations
        )
    }

    override fun drawRadialGlow(
        cx: Double,
        cy: Double,
        radius: Double,
        innerColor: DashColor,
        outerColor: DashColor
    ) {
        base.drawRadialGlow(
            cx = cx,
            cy = cy,
            radius = radius,
            innerColor = LightAppearanceColorMapper.mapColor(innerColor, LightAppearanceColorMapper.Role.GLOW),
            outerColor = LightAppearanceColorMapper.mapColor(outerColor, LightAppearanceColorMapper.Role.GLOW)
        )
    }

    override fun drawRadialGradient(
        cx: Double,
        cy: Double,
        radius: Double,
        colors: List<DashColor>,
        locations: List<Double>
    ) {
        base.drawRadialGradient(
            cx = cx,
            cy = cy,
            radius = radius,
            colors = colors.map { LightAppearanceColorMapper.mapColor(it, LightAppearanceColorMapper.Role.SURFACE) },
            locations = locations
        )
    }

    private fun estimatedLogicalTextRect(
        text: String,
        x: Double,
        y: Double,
        size: Double,
        align: DashTextAlign,
        kern: Double
    ): DashRect? {
        if (text.isEmpty() || !x.isFinite() || !y.isFinite() || !size.isFinite() || size <= 0.0) return null
        val safeKern = if (kern.isFinite()) kern else 0.0
        val count = max(1, text.length)
        val estimatedW = max(size * 0.65, count.toDouble() * size * 0.62 + max(0.0, (count - 1).toDouble() * safeKern))
        val estimatedH = size * 1.1
        val originX = when (align) {
            DashTextAlign.LEFT -> x
            DashTextAlign.CENTER -> x - estimatedW * 0.5
            DashTextAlign.RIGHT -> x - estimatedW
        }
        return DashRect(x = originX, y = y - estimatedH * 0.5, width = estimatedW, height = estimatedH)
    }

    override fun drawText(
        text: String,
        x: Double,
        y: Double,
        size: Double,
        weight: DashFontWeight,
        color: DashColor,
        align: DashTextAlign,
        monoDigits: Boolean,
        glowColor: DashColor?,
        skew: Double,
        kern: Double,
        strokeColor: DashColor?,
        strokeWidthPercent: Double
    ) {
        if (hasDrawnImageBackdrop) {
            val sampler = base as? DashCanvasLocalLuminanceSampling
            val rect = if (sampler != null) estimatedLogicalTextRect(text, x, y, size, align, kern) else null
            val stats = if (sampler != null && rect != null) sampler.sampleLocalBackdropLuminance(rect) else null
            if (stats != null && stats.safeSampleCount > 0) {
                val resolved = LightAppearanceColorMapper.resolveTextAppearanceOverBackdrop(
                    color = color,
                    strokeColor = strokeColor,
                    strokeWidthPercent = strokeWidthPercent,
                    glowColor = glowColor,
                    backdrop = stats
                )
                base.drawText(
                    text = text,
                    x = x,
                    y = y,
                    size = size,
                    weight = weight,
                    color = resolved.color,
                    align = align,
                    monoDigits = monoDigits,
                    glowColor = resolved.glowColor,
                    skew = skew,
                    kern = kern,
                    strokeColor = resolved.strokeColor,
                    strokeWidthPercent = resolved.strokeWidthPercent
                )
                return
            }
        }

        base.drawText(
            text = text,
            x = x,
            y = y,
            size = size,
            weight = weight,
            color = LightAppearanceColorMapper.mapColor(color, LightAppearanceColorMapper.Role.FOREGROUND),
            align = align,
            monoDigits = monoDigits,
            glowColor = glowColor?.let { LightAppearanceColorMapper.mapColor(it, LightAppearanceColorMapper.Role.GLOW) },
            skew = skew,
            kern = kern,
            strokeColor = strokeColor?.let { LightAppearanceColorMapper.mapColor(it, LightAppearanceColorMapper.Role.SURFACE) },
            strokeWidthPercent = strokeWidthPercent
        )
    }

    override fun drawGradientText(
        text: String,
        x: Double,
        y: Double,
        size: Double,
        colors: List<DashColor>,
        glowColor: DashColor,
        skew: Double,
        align: DashTextAlign,
        kern: Double,
        horizontal: Boolean
    ) {
        if (hasDrawnImageBackdrop) {
            val sampler = base as? DashCanvasLocalLuminanceSampling
            val rect = if (sampler != null) estimatedLogicalTextRect(text, x, y, size, align, kern) else null
            val stats = if (sampler != null && rect != null) sampler.sampleLocalBackdropLuminance(rect) else null
            if (stats != null && stats.safeSampleCount > 0) {
                val (resolvedColors, resolvedGlow) = LightAppearanceColorMapper.resolveGradientTextOverBackdrop(
                    colors = colors,
                    glowColor = glowColor,
                    backdrop = stats
                )
                base.drawGradientText(
                    text = text,
                    x = x,
                    y = y,
                    size = size,
                    colors = resolvedColors,
                    glowColor = resolvedGlow,
                    skew = skew,
                    align = align,
                    kern = kern,
                    horizontal = horizontal
                )
                return
            }
        }

        base.drawGradientText(
            text = text,
            x = x,
            y = y,
            size = size,
            colors = colors.map { LightAppearanceColorMapper.mapColor(it, LightAppearanceColorMapper.Role.FOREGROUND) },
            glowColor = LightAppearanceColorMapper.mapColor(glowColor, LightAppearanceColorMapper.Role.GLOW),
            skew = skew,
            align = align,
            kern = kern,
            horizontal = horizontal
        )
    }

    override fun drawImage(
        name: String,
        cx: Double,
        cy: Double,
        width: Double,
        height: Double,
        anchorX: Double,
        anchorY: Double,
        rotationDeg: Double,
        scaleX: Double,
        scaleY: Double,
        alpha: Double,
        additive: Boolean
    ) {
        if (alpha > 0.004 && width.isFinite() && height.isFinite() && width > 0.0 && height > 0.0) {
            hasDrawnImageBackdrop = true
        }
        base.drawImage(
            name = name,
            cx = cx,
            cy = cy,
            width = width,
            height = height,
            anchorX = anchorX,
            anchorY = anchorY,
            rotationDeg = rotationDeg,
            scaleX = scaleX,
            scaleY = scaleY,
            alpha = alpha,
            additive = false
        )
    }

    override val hasCustomWallpaper: Boolean
        get() = base.hasCustomWallpaper

    override fun drawCustomWallpaper(rect: DashRect) {
        if (base.hasCustomWallpaper && rect.width.isFinite() && rect.height.isFinite() && rect.width > 0.0 && rect.height > 0.0) {
            hasDrawnImageBackdrop = true
        }
        base.drawCustomWallpaper(rect)
    }
}
