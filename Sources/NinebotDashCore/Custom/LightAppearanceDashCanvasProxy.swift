// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

import Foundation

/// Thread-safe global toggle for the canvas-level daytime white-background mode.
/// When enabled, every dark-appearance theme (current and future upstream themes)
/// automatically renders with a crisp white daytime backdrop without modifying
/// any upstream theme source files.
public enum GlobalDashboardLightMode {
    private static let lock = NSLock()
    private static var _isEnabled: Bool = false

    public static var isEnabled: Bool {
        get { lock.withLock { _isEnabled } }
        set { lock.withLock { _isEnabled = newValue } }
    }
}

/// Maps dark-cockpit `DashColor` (0...255 RGB, 0...1 alpha) into crisp daytime
/// white-background equivalents while preserving vivid brand/telemetry hues.
public enum LightAppearanceColorMapper {
    public enum Role {
        case surface
        case foreground
        case glow
    }

    public static func mapColor(_ color: DashColor, role: Role) -> DashColor {
        let nr = clamp01(color.r / 255.0)
        let ng = clamp01(color.g / 255.0)
        let nb = clamp01(color.b / 255.0)
        let a = clamp01(color.a)

        let maxC = max(nr, max(ng, nb))
        let minC = min(nr, min(ng, nb))
        let chroma = maxC - minC
        let luma = 0.299 * nr + 0.587 * ng + 0.114 * nb
        let isNeutral = chroma < 0.12

        switch role {
        case .surface:
            if isNeutral {
                if luma < 0.28 {
                    // Pure black -> crisp white (#FBFDFE); dark cards -> subtle cool light-gray cards
                    let t = luma / 0.28
                    let v = 0.988 - t * 0.088
                    return DashColor(r: v * 255.0, g: min(1.0, v + 0.003) * 255.0, b: min(1.0, v + 0.008) * 255.0, a: a)
                } else if luma < 0.65 {
                    let t = (luma - 0.28) / 0.37
                    let v = 0.89 - t * 0.20
                    return DashColor(r: v * 255.0, g: v * 255.0, b: min(1.0, v + 0.01) * 255.0, a: a)
                } else {
                    let v = max(0.10, 1.0 - luma)
                    return DashColor(r: v * 255.0, g: v * 255.0, b: v * 255.0, a: a)
                }
            } else {
                // Very dark tinted backdrops (deep navy / dark crimson) -> airy tinted white surface
                if luma < 0.16 && maxC < 0.32 {
                    let tintMix = 0.10
                    let base = 0.96
                    let outR = base * (1.0 - tintMix) + (nr / max(0.01, maxC)) * tintMix
                    let outG = base * (1.0 - tintMix) + (ng / max(0.01, maxC)) * tintMix
                    let outB = base * (1.0 - tintMix) + (nb / max(0.01, maxC)) * tintMix
                    return DashColor(r: outR * 255.0, g: outG * 255.0, b: outB * 255.0, a: a)
                }
                return darkenBrightAccent(nr: nr, ng: ng, nb: nb, luma: luma, a: a, maxLuma: 0.58)
            }

        case .foreground:
            if isNeutral {
                if luma > 0.58 {
                    // White / light-gray text & ticks -> crisp charcoal black / dark slate
                    let v = (1.0 - luma) * 0.45 + 0.06
                    return DashColor(r: v * 255.0, g: v * 255.0, b: min(1.0, v + 0.015) * 255.0, a: a)
                } else if luma < 0.25 {
                    // Dark inactive gauge tracks -> clean light-gray tracks on white
                    let v = 0.86 - luma * 0.36
                    return DashColor(r: v * 255.0, g: v * 255.0, b: min(1.0, v + 0.015) * 255.0, a: a)
                } else {
                    let t = (luma - 0.25) / 0.33
                    let v = 0.56 - t * 0.26
                    return DashColor(r: v * 255.0, g: v * 255.0, b: min(1.0, v + 0.015) * 255.0, a: a)
                }
            } else {
                // Keep vivid red/orange/blue/green/cyan hue intact, gently deepen neon colors for daylight legibility
                return darkenBrightAccent(nr: nr, ng: ng, nb: nb, luma: luma, a: a, maxLuma: 0.50)
            }

        case .glow:
            let mapped = mapColor(color, role: .foreground)
            return DashColor(r: mapped.r, g: mapped.g, b: mapped.b, a: mapped.a * 0.26)
        }
    }

    private static func darkenBrightAccent(
        nr: Double,
        ng: Double,
        nb: Double,
        luma: Double,
        a: Double,
        maxLuma: Double
    ) -> DashColor {
        guard luma > maxLuma, luma > 0.001 else {
            return DashColor(r: nr * 255.0, g: ng * 255.0, b: nb * 255.0, a: a)
        }
        let scale = maxLuma / luma
        return DashColor(
            r: clamp01(nr * scale) * 255.0,
            g: clamp01(ng * scale) * 255.0,
            b: clamp01(nb * scale) * 255.0,
            a: a
        )
    }

    private static func clamp01(_ v: Double) -> Double {
        min(1.0, max(0.0, v))
    }
}

/// Zero-conflict `DashCanvas` proxy that converts any dark-appearance theme into
/// a high-contrast daytime white-background cockpit on the fly.
public final class LightAppearanceDashCanvasProxy: DashCanvas {
    private let base: DashCanvas

    public init(wrapping base: DashCanvas) {
        self.base = base
    }

    public var screen: DashScreenProfile {
        base.screen
    }

    public func save() { base.save() }
    public func restore() { base.restore() }
    public func translate(dx: Double, dy: Double) { base.translate(dx: dx, dy: dy) }
    public func scale(sx: Double, sy: Double) { base.scale(sx: sx, sy: sy) }
    public func clipRect(rect: DashRect) { base.clipRect(rect: rect) }
    public func clipPath(path: DashPath, evenOdd: Bool) { base.clipPath(path: path, evenOdd: evenOdd) }
    public func clipStrokedPath(path: DashPath, lineWidth: Double, cap: DashLineCap, join: DashLineJoin) {
        base.clipStrokedPath(path: path, lineWidth: lineWidth, cap: cap, join: join)
    }
    public func clipOutKeepouts() { base.clipOutKeepouts() }
    public func clipOutNinebotKeepouts() { base.clipOutNinebotKeepouts() }

    public func setShadow(blur: Double, color: DashColor) {
        base.setShadow(blur: blur * 0.35, color: LightAppearanceColorMapper.mapColor(color, role: .glow))
    }

    public func clearShadow() { base.clearShadow() }
    public func setFontDesign(design: DashFontDesign) { base.setFontDesign(design: design) }

    public func fillRect(rect: DashRect, color: DashColor) {
        let isLargeSurface = rect.width * rect.height >= 2400.0
        let role: LightAppearanceColorMapper.Role = isLargeSurface ? .surface : .foreground
        base.fillRect(rect: rect, color: LightAppearanceColorMapper.mapColor(color, role: role))
    }

    public func fillPath(path: DashPath, color: DashColor) {
        base.fillPath(path: path, color: LightAppearanceColorMapper.mapColor(color, role: .foreground))
    }

    public func strokePath(
        path: DashPath,
        color: DashColor,
        lineWidth: Double,
        cap: DashLineCap,
        join: DashLineJoin,
        dash: [Double]?
    ) {
        base.strokePath(
            path: path,
            color: LightAppearanceColorMapper.mapColor(color, role: .foreground),
            lineWidth: lineWidth,
            cap: cap,
            join: join,
            dash: dash
        )
    }

    public func fillCircle(cx: Double, cy: Double, radius: Double, color: DashColor) {
        let role: LightAppearanceColorMapper.Role = radius >= 48.0 ? .surface : .foreground
        base.fillCircle(cx: cx, cy: cy, radius: radius, color: LightAppearanceColorMapper.mapColor(color, role: role))
    }

    public func drawLine(x1: Double, y1: Double, x2: Double, y2: Double, color: DashColor, width: Double, cap: DashLineCap) {
        base.drawLine(
            x1: x1, y1: y1, x2: x2, y2: y2,
            color: LightAppearanceColorMapper.mapColor(color, role: .foreground),
            width: width,
            cap: cap
        )
    }

    public func drawArc(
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
            cx: cx, cy: cy, radius: radius,
            startDeg: startDeg, endDeg: endDeg,
            color: LightAppearanceColorMapper.mapColor(color, role: .foreground),
            lineWidth: lineWidth,
            cap: cap
        )
    }

    public func drawPill(rect: DashRect, fill: DashColor, stroke: DashColor, radius: Double) {
        base.drawPill(
            rect: rect,
            fill: LightAppearanceColorMapper.mapColor(fill, role: .surface),
            stroke: LightAppearanceColorMapper.mapColor(stroke, role: .foreground),
            radius: radius
        )
    }

    public func drawSolidCard(rect: DashRect, fill: DashColor, stroke: DashColor, radius: Double) {
        base.drawSolidCard(
            rect: rect,
            fill: LightAppearanceColorMapper.mapColor(fill, role: .surface),
            stroke: LightAppearanceColorMapper.mapColor(stroke, role: .foreground),
            radius: radius
        )
    }

    public func drawGlassCard(rect: DashRect) {
        base.drawSolidCard(
            rect: rect,
            fill: DashColor(r: 244.0, g: 247.0, b: 251.0, a: 0.92),
            stroke: DashColor(r: 204.0, g: 213.0, b: 225.0, a: 0.90),
            radius: 14.0
        )
    }

    public func fillLinearGradient(
        rect: DashRect,
        x1: Double,
        y1: Double,
        x2: Double,
        y2: Double,
        colors: [DashColor],
        locations: [Double]?
    ) {
        let isLargeSurface = rect.width * rect.height >= 2400.0
        let role: LightAppearanceColorMapper.Role = isLargeSurface ? .surface : .foreground
        base.fillLinearGradient(
            rect: rect, x1: x1, y1: y1, x2: x2, y2: y2,
            colors: colors.map { LightAppearanceColorMapper.mapColor($0, role: role) },
            locations: locations
        )
    }

    public func drawRadialGlow(cx: Double, cy: Double, radius: Double, innerColor: DashColor, outerColor: DashColor) {
        base.drawRadialGlow(
            cx: cx, cy: cy, radius: radius,
            innerColor: LightAppearanceColorMapper.mapColor(innerColor, role: .glow),
            outerColor: LightAppearanceColorMapper.mapColor(outerColor, role: .glow)
        )
    }

    public func drawRadialGradient(cx: Double, cy: Double, radius: Double, colors: [DashColor], locations: [Double]) {
        base.drawRadialGradient(
            cx: cx, cy: cy, radius: radius,
            colors: colors.map { LightAppearanceColorMapper.mapColor($0, role: .surface) },
            locations: locations
        )
    }

    public func drawText(
        text: String,
        x: Double,
        y: Double,
        size: Double,
        weight: DashFontWeight,
        color: DashColor,
        align: DashTextAlign,
        monoDigits: Bool,
        glowColor: DashColor?,
        skew: Double,
        kern: Double,
        strokeColor: DashColor?,
        strokeWidthPercent: Double
    ) {
        base.drawText(
            text: text, x: x, y: y, size: size, weight: weight,
            color: LightAppearanceColorMapper.mapColor(color, role: .foreground),
            align: align, monoDigits: monoDigits,
            glowColor: glowColor.map { LightAppearanceColorMapper.mapColor($0, role: .glow) },
            skew: skew, kern: kern,
            strokeColor: strokeColor.map { LightAppearanceColorMapper.mapColor($0, role: .surface) },
            strokeWidthPercent: strokeWidthPercent
        )
    }

    public func drawGradientText(
        text: String,
        x: Double,
        y: Double,
        size: Double,
        colors: [DashColor],
        glowColor: DashColor,
        skew: Double,
        align: DashTextAlign,
        kern: Double,
        horizontal: Bool
    ) {
        base.drawGradientText(
            text: text, x: x, y: y, size: size,
            colors: colors.map { LightAppearanceColorMapper.mapColor($0, role: .foreground) },
            glowColor: LightAppearanceColorMapper.mapColor(glowColor, role: .glow),
            skew: skew, align: align, kern: kern, horizontal: horizontal
        )
    }

    public func drawImage(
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
        additive: Bool
    ) {
        base.drawImage(
            name: name, cx: cx, cy: cy, width: width, height: height,
            anchorX: anchorX, anchorY: anchorY, rotationDeg: rotationDeg,
            scaleX: scaleX, scaleY: scaleY, alpha: alpha,
            additive: false
        )
    }

    public var hasCustomWallpaper: Bool {
        base.hasCustomWallpaper
    }

    public func drawCustomWallpaper(rect: DashRect) {
        base.drawCustomWallpaper(rect: rect)
    }
}
