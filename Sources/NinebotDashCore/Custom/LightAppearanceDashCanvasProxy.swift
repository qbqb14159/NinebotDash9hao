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

/// Local luminance statistics sampled from pixels already rendered beneath a text region.
public struct LocalBackdropStats: Equatable, Sendable {
    public let meanLuma: Double
    public let minLuma: Double
    public let maxLuma: Double
    public let sampleCount: Int

    public init(meanLuma: Double, minLuma: Double, maxLuma: Double, sampleCount: Int) {
        self.meanLuma = min(1.0, max(0.0, meanLuma.isFinite ? meanLuma : 0.5))
        self.minLuma = min(1.0, max(0.0, minLuma.isFinite ? minLuma : self.meanLuma))
        self.maxLuma = min(1.0, max(self.minLuma, maxLuma.isFinite ? maxLuma : self.meanLuma))
        self.sampleCount = max(0, sampleCount)
    }

    public var lumaRange: Double {
        max(0.0, maxLuma - minLuma)
    }
}

/// Optional capability implemented by raster-backed `DashCanvas` implementations to sample
/// local pixel luminance beneath text without modifying the upstream `DashCanvas` protocol.
public protocol DashCanvasLocalLuminanceSampling: AnyObject {
    func sampleLocalBackdropLuminance(inLogicalRect rect: DashRect) -> LocalBackdropStats?
}

/// Resolved text styling after local-contrast adaptation over an image/pattern backdrop.
public struct ResolvedBackdropTextStyle: Equatable, Sendable {
    public let color: DashColor
    public let strokeColor: DashColor?
    public let strokeWidthPercent: Double
    public let glowColor: DashColor?

    public init(
        color: DashColor,
        strokeColor: DashColor?,
        strokeWidthPercent: Double,
        glowColor: DashColor?
    ) {
        self.color = color
        self.strokeColor = strokeColor
        self.strokeWidthPercent = strokeWidthPercent
        self.glowColor = glowColor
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

    /// Adapts text fill, stroke, and glow to the local luminance directly behind the text rect
    /// (prioritizing local legibility over whole-image average brightness).
    public static func resolveTextAppearanceOverBackdrop(
        color: DashColor,
        strokeColor: DashColor?,
        strokeWidthPercent: Double,
        glowColor: DashColor?,
        backdrop: LocalBackdropStats
    ) -> ResolvedBackdropTextStyle {
        let nr = clamp01(color.r / 255.0)
        let ng = clamp01(color.g / 255.0)
        let nb = clamp01(color.b / 255.0)
        let a = clamp01(color.a)

        let maxC = max(nr, max(ng, nb))
        let minC = min(nr, min(ng, nb))
        let chroma = maxC - minC
        let luma = 0.299 * nr + 0.587 * ng + 0.114 * nb
        let isNeutral = chroma < 0.12

        let bgLuma = clamp01(backdrop.meanLuma)
        let isBusyPattern = backdrop.lumaRange >= 0.35
        let isMidToneBand = bgLuma >= 0.44 && bgLuma <= 0.56
        let callerHasStroke = strokeColor != nil && strokeWidthPercent != 0.0

        let outColor: DashColor
        let textIsLight: Bool

        if isNeutral {
            if bgLuma < 0.44 {
                outColor = DashColor(r: 247.0, g: 250.0, b: 255.0, a: a)
                textIsLight = true
            } else if bgLuma > 0.56 {
                outColor = DashColor(r: 16.0, g: 21.0, b: 28.0, a: a)
                textIsLight = false
            } else if bgLuma < 0.50 {
                outColor = DashColor(r: 247.0, g: 250.0, b: 255.0, a: a)
                textIsLight = true
            } else {
                outColor = DashColor(r: 16.0, g: 21.0, b: 28.0, a: a)
                textIsLight = false
            }
        } else {
            if bgLuma >= 0.48 {
                outColor = mapColor(color, role: .foreground)
                textIsLight = false
            } else {
                // Keep vivid accent bright on dark image regions; gently lift overly dark accents.
                if luma < 0.34, luma > 0.001 {
                    let lift = min(1.85, 0.42 / luma)
                    outColor = DashColor(
                        r: clamp01(nr * lift) * 255.0,
                        g: clamp01(ng * lift) * 255.0,
                        b: clamp01(nb * lift) * 255.0,
                        a: a
                    )
                } else {
                    outColor = DashColor(r: nr * 255.0, g: ng * 255.0, b: nb * 255.0, a: a)
                }
                let outLuma = (0.299 * outColor.r + 0.587 * outColor.g + 0.114 * outColor.b) / 255.0
                textIsLight = outLuma >= 0.45
            }
        }

        let outStrokeColor: DashColor?
        let outStrokeWidth: Double
        if callerHasStroke, let existingStroke = strokeColor {
            outStrokeWidth = strokeWidthPercent
            let sAlpha = clamp01(existingStroke.a)
            outStrokeColor = textIsLight
                ? DashColor(r: 12.0, g: 16.0, b: 24.0, a: max(0.70, sAlpha))
                : DashColor(r: 248.0, g: 251.0, b: 255.0, a: max(0.75, sAlpha))
        } else if isMidToneBand || isBusyPattern {
            outStrokeWidth = isNeutral ? -4.0 : -3.5
            outStrokeColor = textIsLight
                ? DashColor(r: 12.0, g: 16.0, b: 24.0, a: 0.78 * a)
                : DashColor(r: 250.0, g: 252.0, b: 255.0, a: 0.82 * a)
        } else {
            outStrokeColor = nil
            outStrokeWidth = 0.0
        }

        let outGlow: DashColor? = glowColor.map { glow in
            if bgLuma < 0.48 {
                return DashColor(
                    r: clamp01(glow.r / 255.0) * 255.0,
                    g: clamp01(glow.g / 255.0) * 255.0,
                    b: clamp01(glow.b / 255.0) * 255.0,
                    a: clamp01(glow.a) * 0.45
                )
            }
            return mapColor(glow, role: .glow)
        }

        return ResolvedBackdropTextStyle(
            color: outColor,
            strokeColor: outStrokeColor,
            strokeWidthPercent: outStrokeWidth,
            glowColor: outGlow
        )
    }

    /// Adapts gradient text stops and glow over an image/pattern backdrop.
    public static func resolveGradientTextOverBackdrop(
        colors: [DashColor],
        glowColor: DashColor,
        backdrop: LocalBackdropStats
    ) -> (colors: [DashColor], glowColor: DashColor) {
        let bgLuma = clamp01(backdrop.meanLuma)
        if bgLuma < 0.46 {
            let adapted = colors.map { c -> DashColor in
                let nr = clamp01(c.r / 255.0)
                let ng = clamp01(c.g / 255.0)
                let nb = clamp01(c.b / 255.0)
                let a = clamp01(c.a)
                let chroma = max(nr, max(ng, nb)) - min(nr, min(ng, nb))
                let luma = 0.299 * nr + 0.587 * ng + 0.114 * nb
                if chroma < 0.12 {
                    // Map neutral gradient stops monotonically into a bright high-contrast band [0.76, 0.98]
                    // over dark backdrops, preserving stop gradation and alpha.
                    let v = 0.76 + luma * 0.22
                    return DashColor(
                        r: v * 255.0,
                        g: min(1.0, v + 0.008) * 255.0,
                        b: min(1.0, v + 0.02) * 255.0,
                        a: a
                    )
                }
                if luma < 0.34, luma > 0.001 {
                    let lift = min(1.85, 0.42 / luma)
                    return DashColor(
                        r: clamp01(nr * lift) * 255.0,
                        g: clamp01(ng * lift) * 255.0,
                        b: clamp01(nb * lift) * 255.0,
                        a: a
                    )
                }
                return DashColor(r: nr * 255.0, g: ng * 255.0, b: nb * 255.0, a: a)
            }
            let adaptedGlow = DashColor(
                r: clamp01(glowColor.r / 255.0) * 255.0,
                g: clamp01(glowColor.g / 255.0) * 255.0,
                b: clamp01(glowColor.b / 255.0) * 255.0,
                a: clamp01(glowColor.a) * 0.45
            )
            return (adapted, adaptedGlow)
        }

        // Bright backdrop (bgLuma >= 0.46): neutral gradient stops (including dark grays / black)
        // must stay in a dark high-contrast band [0.06, 0.28] instead of inverting to light gray
        // via `mapColor(.foreground)`'s dark-track branch.
        let adapted = colors.map { c -> DashColor in
            let nr = clamp01(c.r / 255.0)
            let ng = clamp01(c.g / 255.0)
            let nb = clamp01(c.b / 255.0)
            let a = clamp01(c.a)
            let chroma = max(nr, max(ng, nb)) - min(nr, min(ng, nb))
            let luma = 0.299 * nr + 0.587 * ng + 0.114 * nb
            if chroma < 0.12 {
                let v = 0.06 + luma * 0.22
                return DashColor(
                    r: v * 255.0,
                    g: v * 255.0,
                    b: min(1.0, v + 0.015) * 255.0,
                    a: a
                )
            }
            return mapColor(c, role: .foreground)
        }
        return (adapted, mapColor(glowColor, role: .glow))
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
/// Instantiated fresh per frame, ensuring zero cross-frame or theme-switch cache contamination.
public final class LightAppearanceDashCanvasProxy: DashCanvas {
    private let base: DashCanvas
    private var hasDrawnImageBackdrop: Bool = false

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

    private func estimatedLogicalTextRect(
        text: String,
        x: Double,
        y: Double,
        size: Double,
        align: DashTextAlign,
        kern: Double
    ) -> DashRect? {
        guard !text.isEmpty, x.isFinite, y.isFinite, size.isFinite, size > 0.0 else { return nil }
        let safeKern = kern.isFinite ? kern : 0.0
        let count = max(1, text.count)
        let estimatedW = max(size * 0.65, Double(count) * size * 0.62 + max(0.0, Double(count - 1) * safeKern))
        let estimatedH = size * 1.1
        let originX: Double
        switch align {
        case .left: originX = x
        case .center: originX = x - estimatedW * 0.5
        case .right: originX = x - estimatedW
        }
        return DashRect(x: originX, y: y - estimatedH * 0.5, width: estimatedW, height: estimatedH)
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
        if hasDrawnImageBackdrop,
           let sampler = base as? DashCanvasLocalLuminanceSampling,
           let rect = estimatedLogicalTextRect(text: text, x: x, y: y, size: size, align: align, kern: kern),
           let stats = sampler.sampleLocalBackdropLuminance(inLogicalRect: rect),
           stats.sampleCount > 0 {
            let resolved = LightAppearanceColorMapper.resolveTextAppearanceOverBackdrop(
                color: color,
                strokeColor: strokeColor,
                strokeWidthPercent: strokeWidthPercent,
                glowColor: glowColor,
                backdrop: stats
            )
            base.drawText(
                text: text, x: x, y: y, size: size, weight: weight,
                color: resolved.color,
                align: align, monoDigits: monoDigits,
                glowColor: resolved.glowColor,
                skew: skew, kern: kern,
                strokeColor: resolved.strokeColor,
                strokeWidthPercent: resolved.strokeWidthPercent
            )
            return
        }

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
        if hasDrawnImageBackdrop,
           let sampler = base as? DashCanvasLocalLuminanceSampling,
           let rect = estimatedLogicalTextRect(text: text, x: x, y: y, size: size, align: align, kern: kern),
           let stats = sampler.sampleLocalBackdropLuminance(inLogicalRect: rect),
           stats.sampleCount > 0 {
            let resolved = LightAppearanceColorMapper.resolveGradientTextOverBackdrop(
                colors: colors,
                glowColor: glowColor,
                backdrop: stats
            )
            base.drawGradientText(
                text: text, x: x, y: y, size: size,
                colors: resolved.colors,
                glowColor: resolved.glowColor,
                skew: skew, align: align, kern: kern, horizontal: horizontal
            )
            return
        }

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
        if alpha > 0.004 && width.isFinite && height.isFinite && width > 0.0 && height > 0.0 {
            hasDrawnImageBackdrop = true
        }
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
        if base.hasCustomWallpaper && rect.width.isFinite && rect.height.isFinite && rect.width > 0.0 && rect.height > 0.0 {
            hasDrawnImageBackdrop = true
        }
        base.drawCustomWallpaper(rect: rect)
    }
}
