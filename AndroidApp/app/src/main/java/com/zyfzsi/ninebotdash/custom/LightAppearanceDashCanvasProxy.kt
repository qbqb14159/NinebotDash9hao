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
    var isEnabled: Boolean = false
}

/**
 * Maps dark-cockpit [DashColor] (0..255 RGB, 0..1 alpha) into crisp daytime
 * white-background equivalents while preserving vivid brand/telemetry hues.
 * Exact 1:1 port of iOS `LightAppearanceColorMapper`.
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
                            // Pure black -> crisp white (#FBFDFE); dark cards -> subtle cool light-gray cards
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
                    // Very dark tinted backdrops (deep navy / dark crimson) -> airy tinted white surface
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
                            // White / light-gray text & ticks -> crisp charcoal black / dark slate
                            val v = (1.0 - luma) * 0.45 + 0.06
                            DashColor(
                                r = v * 255.0,
                                g = v * 255.0,
                                b = min(1.0, v + 0.015) * 255.0,
                                a = a
                            )
                        }
                        luma < 0.25 -> {
                            // Dark inactive gauge tracks -> clean light-gray tracks on white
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
                    // Keep vivid red/orange/blue/green/cyan hue intact, gently deepen neon colors for daylight legibility
                    darkenBrightAccent(nr, ng, nb, luma, a, maxLuma = 0.50)
                }
            }

            Role.GLOW -> {
                val mapped = mapColor(color, Role.FOREGROUND)
                DashColor(r = mapped.r, g = mapped.g, b = mapped.b, a = mapped.a * 0.26)
            }
        }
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
 */
class LightAppearanceDashCanvasProxy(private val base: DashCanvas) : DashCanvas {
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
        base.drawCustomWallpaper(rect)
    }
}
