import CoreGraphics
import CoreText
import Foundation

/// 6 套社区创意精选主题 + 全主题通用实时功率波形浮窗（统一响应式规范重写）：
/// 16. `moon`（月球）
/// 17. `lightDots`（光点）
/// 18. `pocketArcade`（掌上街机）
/// 19. `coinOp`（投币乐园）
/// 20. `windline`（风线）
/// 21. `orbitalPost`（轨道哨站）
extension FighterHUDRenderer {

    // MARK: - 16. Moon (月球 · 极简随负荷变色月环)

    func drawMoonTheme(state: HUDRenderState, in ctx: CGContext) {
        let palette = FighterHUDTheme.palette(for: state)
        let stage = HUDResponsiveStage.resolve(for: state)
        let heroX = stage.heroCenterX
        let center = CGPoint(x: heroX, y: 204)
        let pInfo = formattedPowerReadout(state)
        let haloColor: CGColor = pInfo.isRegen
            ? palette.accentRegen
            : (pInfo.fraction > 0.78 ? palette.accentDanger : (pInfo.fraction > 0.48 ? FighterHUDTheme.cgColor(0xFBBF24) : palette.accentPrimary))

        // 月晕径向柔和光环
        ctx.saveGState()
        let glowColors = [haloColor.copy(alpha: 0.22) ?? haloColor, haloColor.copy(alpha: 0.0) ?? haloColor] as CFArray
        if let grad = CGGradient(colorsSpace: colorSpace, colors: glowColors, locations: [0, 1]) {
            ctx.drawRadialGradient(grad, startCenter: center, startRadius: 88, endCenter: center, endRadius: 158, options: [])
        }
        ctx.setStrokeColor(haloColor.copy(alpha: 0.32) ?? haloColor)
        ctx.setLineWidth(2.0)
        ctx.strokeEllipse(in: CGRect(x: center.x - 126, y: center.y - 126, width: 252, height: 252))
        ctx.restoreGState()

        drawPrecisionArcGauge(center: center, radius: 118, startDeg: -90, sweepDeg: 360, fraction: max(0.06, pInfo.fraction), trackWidth: 6.0, majorTicks: 0, redlineStart: 1.0, activeColor: haloColor, palette: palette, drawNeedle: false, in: ctx)

        drawText("MOON HALO", at: CGPoint(x: center.x, y: center.y - 74), font: FighterHUDTheme.font(.mediumUI, size: 11), color: palette.accentSecondary, alignment: .center, in: ctx)
        drawText("\(max(0, state.speedKmh.safeRoundedInt()))", at: CGPoint(x: center.x, y: center.y - 46), font: FighterHUDTheme.font(.boldDisplay, size: 102), color: palette.textPrimary, alignment: .center, in: ctx)
        drawText("KM/H · \(pInfo.value)W", at: CGPoint(x: center.x, y: center.y + 62), font: FighterHUDTheme.font(.semiboldUI, size: 13), color: haloColor, alignment: .center, in: ctx)

        drawCompactGForceStrip(state: state, centerX: heroX, y: 372, halfWidth: 88, palette: palette, in: ctx)
        drawReactiveFooterBar(state: state, palette: palette, accentOverride: haloColor, in: ctx)
    }

    // MARK: - 17. Light Dots (光点 · 恒定节拍金色脉冲星阵)

    func drawLightDotsTheme(state: HUDRenderState, in ctx: CGContext) {
        let palette = FighterHUDTheme.palette(for: state)
        let stage = HUDResponsiveStage.resolve(for: state)
        let heroX = stage.heroCenterX
        let center = CGPoint(x: heroX, y: 204)
        let speedFrac = CGFloat(min(1.0, max(0.0, state.speedKmh.finiteOr(0) / Double(state.maxSpeedScale.rawValue))))
        let pInfo = formattedPowerReadout(state)
        let pulse = CGFloat(0.82 + 0.18 * sin(state.animationTime.finiteOr(0) * 3.0))

        // 36 颗环形光点星座，随速度与功率点亮
        ctx.saveGState()
        let dotCount = 36
        let startRad: CGFloat = 140 * .pi / 180
        let sweepRad: CGFloat = 260 * .pi / 180
        for i in 0..<dotCount {
            let t = CGFloat(i) / CGFloat(dotCount - 1)
            let a = startRad + sweepRad * t
            let lit = t <= speedFrac + 0.01 && speedFrac > 0.01
            let rOuter: CGFloat = 132
            let dotR: CGFloat = lit ? (4.6 * pulse) : 2.6
            let pt = CGPoint(x: center.x + cos(a) * rOuter, y: center.y + sin(a) * rOuter)
            ctx.setFillColor(lit ? (t >= 0.80 ? palette.accentDanger : palette.accentPrimary) : palette.trackFill)
            ctx.fillEllipse(in: CGRect(x: pt.x - dotR, y: pt.y - dotR, width: dotR * 2, height: dotR * 2))

            // 内环功率光点
            let pLit = t <= pInfo.fraction + 0.01 && pInfo.fraction > 0.01
            let rInner: CGFloat = 112
            let pDotR: CGFloat = pLit ? 3.2 : 1.8
            let pPt = CGPoint(x: center.x + cos(a) * rInner, y: center.y + sin(a) * rInner)
            ctx.setFillColor(pLit ? (pInfo.isRegen ? palette.accentRegen : palette.accentSecondary) : palette.trackFill)
            ctx.fillEllipse(in: CGRect(x: pPt.x - pDotR, y: pPt.y - pDotR, width: pDotR * 2, height: pDotR * 2))
        }
        ctx.restoreGState()

        drawText("LIGHT DOTS", at: CGPoint(x: center.x, y: center.y - 68), font: FighterHUDTheme.font(.semiboldUI, size: 11), color: palette.accentSecondary, alignment: .center, in: ctx)
        drawText("\(max(0, state.speedKmh.safeRoundedInt()))", at: CGPoint(x: center.x, y: center.y - 44), font: FighterHUDTheme.font(.boldDisplay, size: 102), color: palette.textPrimary, alignment: .center, in: ctx)
        drawText("KM/H · \(pInfo.value)W", at: CGPoint(x: center.x, y: center.y + 62), font: FighterHUDTheme.font(.semiboldUI, size: 13.5), color: palette.accentPrimary, alignment: .center, in: ctx)

        drawCompactGForceStrip(state: state, centerX: heroX, y: 372, halfWidth: 88, palette: palette, in: ctx)
        drawReactiveFooterBar(state: state, palette: palette, in: ctx)
    }

    // MARK: - 18. Pocket Arcade (掌上街机 · 复古 8-bit 像素荧光座舱)

    func drawPocketArcadeTheme(state: HUDRenderState, in ctx: CGContext) {
        let palette = FighterHUDTheme.palette(for: state)
        let stage = HUDResponsiveStage.resolve(for: state)
        let heroX = stage.heroCenterX
        let pInfo = formattedPowerReadout(state)
        let peakFrac = CGFloat(min(1.0, max(0.0, Double(state.peakPowerWatts) / effectiveOutputScaleWatts(state))))

        // 复古像素外框装饰（避开顶部与右侧避让区）
        let frameX: CGFloat = stage.navActive ? 236 : 28
        let frameW: CGFloat = (stage.rightKeepoutActive ? 604 : 820) - frameX
        let frameRect = CGRect(x: frameX, y: 58, width: frameW, height: 222)
        ctx.saveGState()
        ctx.setFillColor(palette.surfaceFill)
        ctx.fill(frameRect)
        ctx.setStrokeColor(palette.accentPrimary)
        ctx.setLineWidth(2.4)
        ctx.stroke(frameRect)
        ctx.restoreGState()

        drawText("1P SCORE · ARCADE HUD", at: CGPoint(x: frameRect.minX + 14, y: frameRect.minY + 10), font: FighterHUDTheme.font(.boldDisplay, size: 11.5), color: palette.accentPrimary, alignment: .left, in: ctx)
        drawText("LV.\(state.maxSpeedScale.rawValue)", at: CGPoint(x: frameRect.maxX - 14, y: frameRect.minY + 10), font: FighterHUDTheme.font(.boldDisplay, size: 11.5), color: palette.accentSecondary, alignment: .right, in: ctx)

        drawText("\(max(0, state.speedKmh.safeRoundedInt()))", at: CGPoint(x: heroX, y: frameRect.minY + 34), font: FighterHUDTheme.font(.boldDisplay, size: 120), color: palette.accentPrimary, alignment: .center, in: ctx)
        drawText("KM/H · PWR \(pInfo.value)W", at: CGPoint(x: heroX, y: frameRect.maxY - 30), font: FighterHUDTheme.font(.boldDisplay, size: 14), color: palette.textPrimary, alignment: .center, in: ctx)

        // 血条式 8-bit 像素功率槽
        drawSegmentedEnergyBar(rect: CGRect(x: 28, y: 310, width: state.showPowerWaveformCard ? 556 : 792, height: 22), segments: 20, fraction: pInfo.fraction, peakFraction: peakFrac, isRegen: pInfo.isRegen, slanted: false, palette: palette, in: ctx)
        drawCompactGForceStrip(state: state, centerX: heroX, y: 364, halfWidth: 92, palette: palette, in: ctx)
        drawReactiveFooterBar(state: state, palette: palette, in: ctx)
    }

    // MARK: - 19. Coin-Op (投币乐园 · 紫晶霓虹复古街机台)

    func drawCoinOpTheme(state: HUDRenderState, in ctx: CGContext) {
        let palette = FighterHUDTheme.palette(for: state)
        let stage = HUDResponsiveStage.resolve(for: state)
        let heroX = stage.heroCenterX
        let pInfo = formattedPowerReadout(state)
        let peakFrac = CGFloat(min(1.0, max(0.0, Double(state.peakPowerWatts) / effectiveOutputScaleWatts(state))))

        // Synthwave 霓虹透视网格
        ctx.saveGState()
        ctx.setStrokeColor(palette.accentPrimary.copy(alpha: 0.22) ?? palette.accentPrimary)
        ctx.setLineWidth(1.5)
        for i in 0..<5 {
            let y = 296 + CGFloat(i) * 24
            ctx.move(to: CGPoint(x: 20, y: y))
            ctx.addLine(to: CGPoint(x: 828, y: y))
        }
        for k in -4...4 {
            ctx.move(to: CGPoint(x: heroX + CGFloat(k) * 44, y: 296))
            ctx.addLine(to: CGPoint(x: heroX + CGFloat(k) * 110, y: 396))
        }
        ctx.strokePath()
        ctx.restoreGState()

        drawText("INSERT COIN · CREDIT 01", at: CGPoint(x: heroX, y: 58), font: FighterHUDTheme.font(.boldItalicUI, size: 12), color: palette.accentSecondary, alignment: .center, in: ctx)
        drawText("\(max(0, state.speedKmh.safeRoundedInt()))", at: CGPoint(x: heroX, y: 84), font: FighterHUDTheme.font(.heavyItalicDisplay, size: 132), color: palette.textPrimary, alignment: .center, in: ctx)
        drawText("KM/H · \(pInfo.value)W", at: CGPoint(x: heroX, y: 224), font: FighterHUDTheme.font(.boldDisplay, size: 15), color: palette.accentPrimary, alignment: .center, in: ctx)

        drawSegmentedEnergyBar(rect: CGRect(x: 28, y: 312, width: state.showPowerWaveformCard ? 556 : 792, height: 18), segments: 24, fraction: pInfo.fraction, peakFraction: peakFrac, isRegen: pInfo.isRegen, slanted: true, palette: palette, in: ctx)
        drawCompactGForceStrip(state: state, centerX: heroX, y: 368, halfWidth: 90, palette: palette, in: ctx)
        drawReactiveFooterBar(state: state, palette: palette, in: ctx)
    }

    // MARK: - 20. Windline (风线 · 空气动力流线飘带)

    func drawWindlineTheme(state: HUDRenderState, in ctx: CGContext) {
        let palette = FighterHUDTheme.palette(for: state)
        let stage = HUDResponsiveStage.resolve(for: state)
        let heroX = stage.heroCenterX
        let speedFrac = CGFloat(min(1.0, max(0.0, state.speedKmh.finiteOr(0) / Double(state.maxSpeedScale.rawValue))))
        let pInfo = formattedPowerReadout(state)
        let phase = CGFloat(state.animationTime.finiteOr(0) * (1.8 + Double(speedFrac) * 4.0))

        // 5 条空气动力正弦流线
        ctx.saveGState()
        let xStart: CGFloat = stage.navActive ? 232 : 20
        let xEnd: CGFloat = stage.rightKeepoutActive ? 610 : 828
        for idx in 0..<5 {
            let baseY = 96 + CGFloat(idx) * 48
            let amp = 6 + speedFrac * 14
            let path = CGMutablePath()
            let steps = 32
            for s in 0...steps {
                let u = CGFloat(s) / CGFloat(steps)
                let x = xStart + (xEnd - xStart) * u
                let y = baseY + sin(u * .pi * 3.0 - phase + CGFloat(idx) * 0.7) * amp
                if s == 0 { path.move(to: CGPoint(x: x, y: y)) } else { path.addLine(to: CGPoint(x: x, y: y)) }
            }
            ctx.addPath(path)
            ctx.setStrokeColor(palette.accentPrimary.copy(alpha: 0.18 + CGFloat(idx % 3) * 0.12) ?? palette.accentPrimary)
            ctx.setLineWidth(2.0)
            ctx.strokePath()
        }
        ctx.restoreGState()

        drawText("WINDLINE AERO", at: CGPoint(x: heroX, y: 66), font: FighterHUDTheme.font(.semiboldUI, size: 11.5), color: palette.accentSecondary, alignment: .center, in: ctx)
        drawText("\(max(0, state.speedKmh.safeRoundedInt()))", at: CGPoint(x: heroX, y: 92), font: FighterHUDTheme.font(.heavyItalicDisplay, size: 128), color: palette.textPrimary, alignment: .center, in: ctx)
        drawText("KM/H", at: CGPoint(x: heroX, y: 228), font: FighterHUDTheme.font(.boldDisplay, size: 12.5), color: palette.accentPrimary, alignment: .center, in: ctx)

        // 流体功率丝带条
        let barW: CGFloat = state.showPowerWaveformCard ? 556 : 792
        let barRect = CGRect(x: 28, y: 318, width: barW, height: 12)
        ctx.saveGState()
        ctx.addPath(CGPath(roundedRect: barRect, cornerWidth: 6, cornerHeight: 6, transform: nil))
        ctx.setFillColor(palette.trackFill)
        ctx.fillPath()
        let fillW = barRect.width * pInfo.fraction
        if fillW > 2 {
            ctx.addPath(CGPath(roundedRect: CGRect(x: barRect.minX, y: barRect.minY, width: fillW, height: barRect.height), cornerWidth: 6, cornerHeight: 6, transform: nil))
            ctx.setFillColor(pInfo.isRegen ? palette.accentRegen : palette.accentPrimary)
            ctx.fillPath()
        }
        ctx.restoreGState()
        drawText("POWER \(pInfo.value) W", at: CGPoint(x: 28, y: 294), font: FighterHUDTheme.font(.boldDisplay, size: 16), color: powerColor(isRegen: pInfo.isRegen, fraction: pInfo.fraction, hasPower: state.powerWatts != nil, palette: palette), alignment: .left, in: ctx)

        drawCompactGForceStrip(state: state, centerX: heroX, y: 368, halfWidth: 92, palette: palette, in: ctx)
        drawReactiveFooterBar(state: state, palette: palette, in: ctx)
    }

    // MARK: - 21. Orbital Post (轨道哨站 · 航天器遥测轨道标尺)

    func drawOrbitalPostTheme(state: HUDRenderState, in ctx: CGContext) {
        let palette = FighterHUDTheme.palette(for: state)
        let stage = HUDResponsiveStage.resolve(for: state)
        let heroX = stage.heroCenterX
        let center = CGPoint(x: heroX, y: 204)
        let speedFrac = CGFloat(min(1.0, max(0.0, state.speedKmh.finiteOr(0) / Double(state.maxSpeedScale.rawValue))))
        let pInfo = formattedPowerReadout(state)

        // 轨道倾角虚线外环 + 琥珀色轨道推进弧
        ctx.saveGState()
        ctx.setStrokeColor(palette.accentSecondary.copy(alpha: 0.28) ?? palette.accentSecondary)
        ctx.setLineWidth(1.6)
        ctx.setLineDash(phase: 0, lengths: [6, 5])
        ctx.strokeEllipse(in: CGRect(x: center.x - 134, y: center.y - 134, width: 268, height: 268))
        ctx.restoreGState()

        drawPrecisionArcGauge(center: center, radius: 120, startDeg: 135, sweepDeg: 270, fraction: speedFrac, trackWidth: 8.5, majorTicks: 10, redlineStart: 0.80, activeColor: palette.accentPrimary, palette: palette, drawNeedle: false, in: ctx)
        drawPrecisionArcGauge(center: center, radius: 102, startDeg: 145, sweepDeg: 250, fraction: pInfo.fraction, trackWidth: 4.5, majorTicks: 0, redlineStart: 0.82, activeColor: pInfo.isRegen ? palette.accentRegen : palette.accentSecondary, palette: palette, drawNeedle: false, in: ctx)

        drawText("ORBITAL POST", at: CGPoint(x: center.x, y: center.y - 68), font: FighterHUDTheme.font(.semiboldUI, size: 10.5), color: palette.accentSecondary, alignment: .center, in: ctx)
        drawText("\(max(0, state.speedKmh.safeRoundedInt()))", at: CGPoint(x: center.x, y: center.y - 46), font: FighterHUDTheme.font(.boldDisplay, size: 96), color: palette.textPrimary, alignment: .center, in: ctx)
        drawText("KM/H · \(pInfo.value)W", at: CGPoint(x: center.x, y: center.y + 56), font: FighterHUDTheme.font(.boldDisplay, size: 13.5), color: palette.accentPrimary, alignment: .center, in: ctx)

        drawCompactGForceStrip(state: state, centerX: heroX, y: 372, halfWidth: 90, palette: palette, in: ctx)
        drawReactiveFooterBar(state: state, palette: palette, in: ctx)
    }

    // MARK: - Universal Power Waveform Overlay (Palette-Aware Light/Dark)

    func drawPowerWaveformOverlay(state: HUDRenderState, in ctx: CGContext) {
        let palette = FighterHUDTheme.palette(for: state)
        let rect = Self.powerWaveformRect
        let pInfo = formattedPowerReadout(state)
        let maxW = effectiveOutputScaleWatts(state)
        let maxRegen = effectiveRegenScaleWatts(state)

        ctx.saveGState()
        let path = CGPath(roundedRect: rect, cornerWidth: 12, cornerHeight: 12, transform: nil)
        ctx.addPath(path)
        ctx.setFillColor(palette.surfaceFill)
        ctx.fillPath()
        ctx.addPath(path)
        ctx.setStrokeColor(palette.surfaceStroke)
        ctx.setLineWidth(1.5)
        ctx.strokePath()

        drawText("实时功率波形", at: CGPoint(x: rect.minX + 10, y: rect.minY + 7), font: FighterHUDTheme.font(.semiboldUI, size: 10.5), color: palette.textMuted, alignment: .left, in: ctx)
        drawText("\(pInfo.value)W", at: CGPoint(x: rect.maxX - 10, y: rect.minY + 6), font: FighterHUDTheme.font(.boldDisplay, size: 12.5), color: powerColor(isRegen: pInfo.isRegen, fraction: pInfo.fraction, hasPower: state.powerWatts != nil, palette: palette), alignment: .right, in: ctx)

        let plotRect = CGRect(x: rect.minX + 10, y: rect.minY + 26, width: rect.width - 20, height: rect.height - 34)
        let zeroY = plotRect.minY + plotRect.height * 0.72

        // 零线参考虚线
        ctx.saveGState()
        ctx.setStrokeColor(palette.textMuted.copy(alpha: 0.45) ?? palette.textMuted)
        ctx.setLineWidth(1.0)
        ctx.setLineDash(phase: 0, lengths: [3, 3])
        ctx.move(to: CGPoint(x: plotRect.minX, y: zeroY))
        ctx.addLine(to: CGPoint(x: plotRect.maxX, y: zeroY))
        ctx.strokePath()
        ctx.restoreGState()

        let samples = state.powerHistoryWatts
        if samples.count >= 2 {
            let linePath = CGMutablePath()
            let count = samples.count
            for (idx, w) in samples.enumerated() {
                let x = plotRect.minX + plotRect.width * CGFloat(idx) / CGFloat(count - 1)
                let y: CGFloat
                if w >= 0 {
                    let frac = CGFloat(min(1.0, Double(w) / maxW))
                    y = zeroY - frac * (zeroY - plotRect.minY)
                } else {
                    let frac = CGFloat(min(1.0, abs(Double(w)) / maxRegen))
                    y = zeroY + frac * (plotRect.maxY - zeroY)
                }
                if idx == 0 { linePath.move(to: CGPoint(x: x, y: y)) } else { linePath.addLine(to: CGPoint(x: x, y: y)) }
            }
            ctx.addPath(linePath)
            ctx.setStrokeColor(pInfo.isRegen ? palette.accentRegen : palette.accentPrimary)
            ctx.setLineWidth(2.2)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.strokePath()
        } else {
            drawText("等待功率采样...", at: CGPoint(x: plotRect.midX, y: plotRect.midY - 6), font: FighterHUDTheme.font(.mediumUI, size: 10.5), color: palette.textMuted, alignment: .center, in: ctx)
        }
        ctx.restoreGState()
    }

    // MARK: - 22. Pure Map (全屏地图 · 高德全屏街景基底 + 左栏常驻车速 + 全屏路线导航，支持深浅双版)

    private func pureMapRotPoint(cx: CGFloat, cy: CGFloat, ux: CGFloat, uy: CGFloat, cosH: CGFloat, sinH: CGFloat) -> CGPoint {
        CGPoint(x: cx + ux * cosH + uy * sinH, y: cy - ux * sinH + uy * cosH)
    }

    private func fillPureMapQuad(
        cx: CGFloat, cy: CGFloat,
        x0: CGFloat, y0: CGFloat, w: CGFloat, h: CGFloat,
        cosH: CGFloat, sinH: CGFloat,
        color: CGColor,
        in ctx: CGContext
    ) {
        let p0 = pureMapRotPoint(cx: cx, cy: cy, ux: x0, uy: y0, cosH: cosH, sinH: sinH)
        let p1 = pureMapRotPoint(cx: cx, cy: cy, ux: x0 + w, uy: y0, cosH: cosH, sinH: sinH)
        let p2 = pureMapRotPoint(cx: cx, cy: cy, ux: x0 + w, uy: y0 + h, cosH: cosH, sinH: sinH)
        let p3 = pureMapRotPoint(cx: cx, cy: cy, ux: x0, uy: y0 + h, cosH: cosH, sinH: sinH)
        let path = CGMutablePath()
        path.move(to: p0)
        path.addLine(to: p1)
        path.addLine(to: p2)
        path.addLine(to: p3)
        path.closeSubpath()
        ctx.addPath(path)
        ctx.setFillColor(color)
        ctx.fillPath()
    }

    private func drawPureMapRoad(
        cx: CGFloat, cy: CGFloat,
        x1: CGFloat, y1: CGFloat, x2: CGFloat, y2: CGFloat,
        cosH: CGFloat, sinH: CGFloat,
        casingColor: CGColor, fillColor: CGColor,
        casingW: CGFloat, fillW: CGFloat,
        in ctx: CGContext
    ) {
        let a = pureMapRotPoint(cx: cx, cy: cy, ux: x1, uy: y1, cosH: cosH, sinH: sinH)
        let b = pureMapRotPoint(cx: cx, cy: cy, ux: x2, uy: y2, cosH: cosH, sinH: sinH)
        ctx.setLineCap(.butt)
        ctx.setStrokeColor(casingColor)
        ctx.setLineWidth(casingW)
        ctx.move(to: a)
        ctx.addLine(to: b)
        ctx.strokePath()
        ctx.setStrokeColor(fillColor)
        ctx.setLineWidth(fillW)
        ctx.move(to: a)
        ctx.addLine(to: b)
        ctx.strokePath()
    }

    private func drawProceduralPureMapBackdrop(
        state: HUDRenderState,
        riderPt: CGPoint,
        isLight: Bool,
        in ctx: CGContext
    ) {
        let s: CGFloat = 1.12
        let tileP: CGFloat = 640.0 * s
        let rad = CGFloat(state.headingDegrees.finiteOr(0) * .pi / 180.0)
        let cosH = cos(rad)
        let sinH = sin(rad)

        let distMeters = CGFloat(max(0.0, state.tripDistanceKm.finiteOr(0)) * 1000.0)
        let scrollPx = distMeters * 0.44 * s
        let camU = ((scrollPx * sinH).truncatingRemainder(dividingBy: tileP) + tileP).truncatingRemainder(dividingBy: tileP)
        let camV = ((-scrollPx * cosH).truncatingRemainder(dividingBy: tileP) + tileP).truncatingRemainder(dividingBy: tileP)

        let parkFill = FighterHUDTheme.cgColor(isLight ? 0xD4EFCE : 0x10261F)
        let parkAccent = FighterHUDTheme.cgColor(isLight ? 0xC4E7BD : 0x143328)
        let blockFill = FighterHUDTheme.cgColor(isLight ? 0xEBE7DE : 0x141D2E)
        let riverBank = FighterHUDTheme.cgColor(isLight ? 0x8EC4F8 : 0x132B47)
        let riverWater = FighterHUDTheme.cgColor(isLight ? 0xA9D6FF : 0x1B3B60)

        let minorCase = FighterHUDTheme.cgColor(isLight ? 0xD6D1C6 : 0x1E293B)
        let majorCase = FighterHUDTheme.cgColor(isLight ? 0xC4BEB2 : 0x263449)
        let roadFill = FighterHUDTheme.cgColor(isLight ? 0xFFFFFF : 0x2B3A52)
        let hwyCase = FighterHUDTheme.cgColor(isLight ? 0xE2A438 : 0x8A5A1E)
        let hwyFill = FighterHUDTheme.cgColor(isLight ? 0xFFDF7E : 0xC98A2E)

        ctx.saveGState()
        for ty in -1...1 {
            for tx in -1...1 {
                let ox = CGFloat(tx) * tileP - camU
                let oy = CGFloat(ty) * tileP - camV

                fillPureMapQuad(cx: riderPt.x, cy: riderPt.y, x0: ox + 22 * s, y0: oy + 22 * s, w: 116 * s, h: 116 * s, cosH: cosH, sinH: sinH, color: parkFill, in: ctx)
                fillPureMapQuad(cx: riderPt.x, cy: riderPt.y, x0: ox + 42 * s, y0: oy + 44 * s, w: 68 * s, h: 58 * s, cosH: cosH, sinH: sinH, color: parkAccent, in: ctx)
                fillPureMapQuad(cx: riderPt.x, cy: riderPt.y, x0: ox + 344 * s, y0: oy + 342 * s, w: 120 * s, h: 118 * s, cosH: cosH, sinH: sinH, color: parkFill, in: ctx)

                fillPureMapQuad(cx: riderPt.x, cy: riderPt.y, x0: ox + 178 * s, y0: oy + 26 * s, w: 124 * s, h: 110 * s, cosH: cosH, sinH: sinH, color: blockFill, in: ctx)
                fillPureMapQuad(cx: riderPt.x, cy: riderPt.y, x0: ox + 346 * s, y0: oy + 28 * s, w: 116 * s, h: 106 * s, cosH: cosH, sinH: sinH, color: blockFill, in: ctx)
                fillPureMapQuad(cx: riderPt.x, cy: riderPt.y, x0: ox + 26 * s, y0: oy + 182 * s, w: 112 * s, h: 118 * s, cosH: cosH, sinH: sinH, color: blockFill, in: ctx)
                fillPureMapQuad(cx: riderPt.x, cy: riderPt.y, x0: ox + 502 * s, y0: oy + 184 * s, w: 112 * s, h: 116 * s, cosH: cosH, sinH: sinH, color: blockFill, in: ctx)
                fillPureMapQuad(cx: riderPt.x, cy: riderPt.y, x0: ox + 180 * s, y0: oy + 344 * s, w: 120 * s, h: 114 * s, cosH: cosH, sinH: sinH, color: blockFill, in: ctx)
            }
        }

        // 连续蜿蜒城市水系
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        for ty in -1...1 {
            let oy = CGFloat(ty) * tileP - camV + 528 * s
            let riverPath = CGMutablePath()
            let steps = 28
            let xStart = -tileP - camU
            let xSpan = tileP * 3.0
            for i in 0...steps {
                let u = xStart + xSpan * (CGFloat(i) / CGFloat(steps))
                let wavePhase = ((u + camU) / tileP) * .pi * 2.0
                let v = oy + sin(wavePhase) * 34 * s
                let pt = pureMapRotPoint(cx: riderPt.x, cy: riderPt.y, ux: u, uy: v, cosH: cosH, sinH: sinH)
                if i == 0 { riverPath.move(to: pt) } else { riverPath.addLine(to: pt) }
            }
            ctx.addPath(riverPath)
            ctx.setStrokeColor(riverBank)
            ctx.setLineWidth(28 * s)
            ctx.strokePath()
            ctx.addPath(riverPath)
            ctx.setStrokeColor(riverWater)
            ctx.setLineWidth(23 * s)
            ctx.strokePath()
        }

        // 次干道 + 主干道 + 高德金黄快速路
        let spanLo = -tileP - camU
        let spanHi = tileP * 2.0 - camU
        let vSpanLo = -tileP - camV
        let vSpanHi = tileP * 2.0 - camV

        for k in -4...8 where k % 2 != 0 {
            let posU = CGFloat(k) * 160 * s - camU
            let posV = CGFloat(k) * 160 * s - camV
            drawPureMapRoad(cx: riderPt.x, cy: riderPt.y, x1: posU, y1: vSpanLo, x2: posU, y2: vSpanHi, cosH: cosH, sinH: sinH, casingColor: minorCase, fillColor: roadFill, casingW: max(5.0, 8.5 * s), fillW: max(3.4, 6.2 * s), in: ctx)
            drawPureMapRoad(cx: riderPt.x, cy: riderPt.y, x1: spanLo, y1: posV, x2: spanHi, y2: posV, cosH: cosH, sinH: sinH, casingColor: minorCase, fillColor: roadFill, casingW: max(5.0, 8.5 * s), fillW: max(3.4, 6.2 * s), in: ctx)
        }
        for k in -2...4 {
            let posU = CGFloat(k) * 320 * s - camU
            let posV = CGFloat(k) * 320 * s - camV
            drawPureMapRoad(cx: riderPt.x, cy: riderPt.y, x1: posU, y1: vSpanLo, x2: posU, y2: vSpanHi, cosH: cosH, sinH: sinH, casingColor: majorCase, fillColor: roadFill, casingW: max(9.0, 15.0 * s), fillW: max(6.8, 11.8 * s), in: ctx)
            if k % 2 != 0 {
                drawPureMapRoad(cx: riderPt.x, cy: riderPt.y, x1: spanLo, y1: posV, x2: spanHi, y2: posV, cosH: cosH, sinH: sinH, casingColor: hwyCase, fillColor: hwyFill, casingW: max(10.5, 17.5 * s), fillW: max(8.0, 13.5 * s), in: ctx)
            } else {
                drawPureMapRoad(cx: riderPt.x, cy: riderPt.y, x1: spanLo, y1: posV, x2: spanHi, y2: posV, cosH: cosH, sinH: sinH, casingColor: majorCase, fillColor: roadFill, casingW: max(9.0, 15.0 * s), fillW: max(6.8, 11.8 * s), in: ctx)
            }
        }
        ctx.restoreGState()
    }

    private func drawPureMapRouteRibbon(
        state: HUDRenderState,
        riderPt: CGPoint,
        isLight: Bool,
        hasLiveTile: Bool,
        displayScale: CGFloat,
        palette: HUDThemePalette,
        in ctx: CGContext
    ) {
        let nav = state.navState
        guard nav.isNavigating,
              let origin = (nav.isLocationSnapped ? nav.matchedLocationGCJ02 : nil) ?? nav.currentLocationGCJ02,
              nav.upcomingPolylineGCJ02.count >= 2 else { return }

        let headingRad = state.headingDegrees.finiteOr(0) * .pi / 180.0
        let cosH = cos(headingRad)
        let sinH = sin(headingRad)
        let effectiveMPP = max(0.25, nav.mapMetersPerPixel / Double(max(0.35, displayScale)))

        var points: [CGPoint] = []
        points.reserveCapacity(nav.upcomingPolylineGCJ02.count)
        for coord in nav.upcomingPolylineGCJ02 {
            let offset = CoordinateTransform.localOffsetMeters(from: origin, to: coord)
            let rightM = offset.east * cosH - offset.north * sinH
            let fwdM = offset.east * sinH + offset.north * cosH
            points.append(CGPoint(
                x: riderPt.x + CGFloat(rightM / effectiveMPP),
                y: riderPt.y - CGFloat(fwdM / effectiveMPP)
            ))
        }
        guard points.count >= 2 else { return }

        ctx.saveGState()
        let path = CGMutablePath()
        path.move(to: points[0])
        for pt in points.dropFirst() { path.addLine(to: pt) }
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        if !hasLiveTile {
            ctx.addPath(path)
            ctx.setStrokeColor(FighterHUDTheme.cgColor(isLight ? 0xC0BAAE : 0x1E293B, alpha: 0.92))
            ctx.setLineWidth(24)
            ctx.strokePath()
            ctx.addPath(path)
            ctx.setStrokeColor(FighterHUDTheme.cgColor(isLight ? 0xFFFFFF : 0x2B3A52, alpha: 0.96))
            ctx.setLineWidth(19)
            ctx.strokePath()
        }

        let outerCol = nav.isOffRoute ? FighterHUDTheme.cgColor(0xBA5E08, alpha: 0.95) : FighterHUDTheme.cgColor(0x007E52, alpha: 0.95)
        let innerCol = nav.isOffRoute ? FighterHUDTheme.cgColor(0xF59E0B, alpha: 0.98) : FighterHUDTheme.cgColor(0x00BA76, alpha: 0.98)

        ctx.addPath(path)
        ctx.setStrokeColor(outerCol)
        ctx.setLineWidth(14.0)
        ctx.strokePath()

        ctx.addPath(path)
        ctx.setStrokeColor(innerCol)
        ctx.setLineWidth(9.8)
        ctx.strokePath()

        // 路线方向前进白色动态箭头
        let chevronPhase = CGFloat((abs(state.animationTime.finiteOr(0)).truncatingRemainder(dividingBy: 1.6)) / 1.6)
        let spacing: CGFloat = 42
        var accum = chevronPhase * spacing
        let chevSize: CGFloat = 4.0
        ctx.setStrokeColor(FighterHUDTheme.cgColor(0xFFFFFF, alpha: 0.92))
        ctx.setLineWidth(2.0)
        for i in 0..<(points.count - 1) {
            let p0 = points[i]
            let p1 = points[i + 1]
            let dx = p1.x - p0.x
            let dy = p1.y - p0.y
            let segLen = hypot(dx, dy)
            guard segLen >= 2 else { continue }
            let ux = dx / segLen
            let uy = dy / segLen
            let nx = -uy
            let ny = ux
            var distAlong = spacing - accum
            while distAlong <= segLen {
                let cx = p0.x + ux * distAlong
                let cy = p0.y + uy * distAlong
                ctx.move(to: CGPoint(x: cx - ux * chevSize + nx * chevSize * 0.88, y: cy - uy * chevSize + ny * chevSize * 0.88))
                ctx.addLine(to: CGPoint(x: cx + ux * chevSize * 0.65, y: cy + uy * chevSize * 0.65))
                ctx.addLine(to: CGPoint(x: cx - ux * chevSize - nx * chevSize * 0.88, y: cy - uy * chevSize - ny * chevSize * 0.88))
                ctx.strokePath()
                distAlong += spacing
            }
            accum = (accum + segLen).truncatingRemainder(dividingBy: spacing)
        }

        // 转向节点与终点标记
        if points.count >= 2 {
            let turnPt = points[1]
            ctx.setFillColor(palette.accentPrimary)
            ctx.fillEllipse(in: CGRect(x: turnPt.x - 7, y: turnPt.y - 7, width: 14, height: 14))
            ctx.setFillColor(FighterHUDTheme.hudWhite)
            ctx.fillEllipse(in: CGRect(x: turnPt.x - 3.6, y: turnPt.y - 3.6, width: 7.2, height: 7.2))
        }
        if let dest = points.last {
            ctx.setFillColor(palette.accentDanger.copy(alpha: 0.28) ?? palette.accentDanger)
            ctx.fillEllipse(in: CGRect(x: dest.x - 10, y: dest.y - 10, width: 20, height: 20))
            ctx.setFillColor(palette.accentDanger)
            ctx.fillEllipse(in: CGRect(x: dest.x - 6, y: dest.y - 6, width: 12, height: 12))
            ctx.setFillColor(FighterHUDTheme.hudWhite)
            ctx.fillEllipse(in: CGRect(x: dest.x - 2.6, y: dest.y - 2.6, width: 5.2, height: 5.2))
        }
        ctx.restoreGState()
    }

    func drawPureMapTheme(state: HUDRenderState, in ctx: CGContext) {
        let palette = FighterHUDTheme.palette(for: state)
        let isLight = !palette.isDark
        let riderPt = CGPoint(x: 492, y: 306)
        let speedFrac = CGFloat(min(1.0, max(0.0, state.speedKmh.finiteOr(0) / Double(state.maxSpeedScale.rawValue))))
        let pInfo = formattedPowerReadout(state)
        let outFrac: CGFloat = pInfo.isRegen ? 0 : pInfo.fraction
        let regFrac: CGFloat = pInfo.isRegen ? pInfo.fraction : 0
        let peakFrac = CGFloat(min(1.0, max(0.0, Double(state.peakPowerWatts) / effectiveOutputScaleWatts(state))))

        // Pass 1: 全屏地图底图（0..848 × 0..480 穿透九号避让窗，绝不挖黑）
        ctx.saveGState()
        ctx.setFillColor(FighterHUDTheme.cgColor(isLight ? 0xF5F3EC : 0x0B1220))
        ctx.fill(CGRect(x: 0, y: 0, width: FighterHUDTheme.baseWidth, height: FighterHUDTheme.baseHeight))

        var drewLiveTile = false
        var activeDisplayScale: CGFloat = 1.55
        if !state.navState.isWeakNetwork, let mapImg = state.navState.mapSnapshotImage {
            // 高清 2x 底图（如 iOS MapKit 1400×1400）1:1 像素对齐渲染，杜绝拉伸模糊；旧 512px 兜底图维持 1.55x
            activeDisplayScale = mapImg.width >= 900 ? 1.0 : 1.55
            drewLiveTile = drawAlignedStreetMapAndRoute(
                state: state,
                riderPt: riderPt,
                displayScale: activeDisplayScale,
                accentColor: palette.accentSecondary,
                isLight: isLight,
                glowWidth: 16.0,
                coreWidth: 10.0,
                innerWidth: 3.2,
                allowFreeCruiseMap: true,
                drawRouteOverlay: false,
                in: ctx
            )
        }
        if !drewLiveTile {
            drawProceduralPureMapBackdrop(state: state, riderPt: riderPt, isLight: isLight, in: ctx)
        }
        drawPureMapRouteRibbon(
            state: state,
            riderPt: riderPt,
            isLight: isLight,
            hasLiveTile: drewLiveTile,
            displayScale: activeDisplayScale,
            palette: palette,
            in: ctx
        )

        // 骑行者呼吸光环 + 前方视野锥 + 导航指针圆盘
        let breath = CGFloat(0.5 + 0.5 * sin(state.animationTime.finiteOr(0) * 2.24))
        let haloR: CGFloat = 30 + 7.5 * breath
        ctx.setFillColor(palette.accentPrimary.copy(alpha: 0.12 + 0.07 * breath) ?? palette.accentPrimary)
        ctx.fillEllipse(in: CGRect(x: riderPt.x - haloR, y: riderPt.y - haloR, width: haloR * 2, height: haloR * 2))
        ctx.setStrokeColor(palette.accentPrimary.copy(alpha: 0.24 + 0.12 * breath) ?? palette.accentPrimary)
        ctx.setLineWidth(1.6)
        ctx.strokeEllipse(in: CGRect(x: riderPt.x - haloR, y: riderPt.y - haloR, width: haloR * 2, height: haloR * 2))

        ctx.saveGState()
        let conePath = CGMutablePath()
        conePath.move(to: CGPoint(x: riderPt.x, y: riderPt.y - 4))
        conePath.addLine(to: CGPoint(x: riderPt.x - 26, y: riderPt.y - 68))
        conePath.addLine(to: CGPoint(x: riderPt.x + 26, y: riderPt.y - 68))
        conePath.closeSubpath()
        ctx.addPath(conePath)
        ctx.clip()
        if let coneGrad = CGGradient(
            colorsSpace: colorSpace,
            colors: [palette.accentPrimary.copy(alpha: 0.32) ?? palette.accentPrimary, palette.accentPrimary.copy(alpha: 0.0) ?? palette.accentPrimary] as CFArray,
            locations: [0, 1]
        ) {
            ctx.drawLinearGradient(coneGrad, start: CGPoint(x: riderPt.x, y: riderPt.y - 4), end: CGPoint(x: riderPt.x, y: riderPt.y - 68), options: [])
        }
        ctx.restoreGState()

        ctx.setFillColor(FighterHUDTheme.cgColor(0x0E1A2E, alpha: 0.20))
        ctx.fillEllipse(in: CGRect(x: riderPt.x - 17, y: riderPt.y - 15, width: 34, height: 34))
        ctx.setFillColor(FighterHUDTheme.cgColor(isLight ? 0xFFFFFF : 0x0F172A, alpha: 0.98))
        ctx.fillEllipse(in: CGRect(x: riderPt.x - 16, y: riderPt.y - 16, width: 32, height: 32))
        ctx.setStrokeColor(palette.accentPrimary.copy(alpha: 0.36) ?? palette.accentPrimary)
        ctx.setLineWidth(1.6)
        ctx.strokeEllipse(in: CGRect(x: riderPt.x - 16, y: riderPt.y - 16, width: 32, height: 32))

        let arrowPath = CGMutablePath()
        arrowPath.move(to: CGPoint(x: riderPt.x, y: riderPt.y - 10.5))
        arrowPath.addLine(to: CGPoint(x: riderPt.x + 7.8, y: riderPt.y + 7.2))
        arrowPath.addLine(to: CGPoint(x: riderPt.x, y: riderPt.y + 3.4))
        arrowPath.addLine(to: CGPoint(x: riderPt.x - 7.8, y: riderPt.y + 7.2))
        arrowPath.closeSubpath()
        ctx.addPath(arrowPath)
        ctx.setFillColor(palette.accentPrimary)
        ctx.fillPath()

        // 左侧无框羽化渐隐遮罩（保证左栏文字 100% 清晰，不画生硬方框）
        let featherW: CGFloat = 344
        let featherHex: UInt32 = isLight ? 0xFAFBFD : 0x080E1A
        if let fGrad = CGGradient(
            colorsSpace: colorSpace,
            colors: [
                FighterHUDTheme.cgColor(featherHex, alpha: 0.95),
                FighterHUDTheme.cgColor(featherHex, alpha: 0.86),
                FighterHUDTheme.cgColor(featherHex, alpha: 0.44),
                FighterHUDTheme.cgColor(featherHex, alpha: 0.0)
            ] as CFArray,
            locations: [0.0, 0.56, 0.80, 1.0]
        ) {
            ctx.drawLinearGradient(fGrad, start: CGPoint(x: 0, y: 240), end: CGPoint(x: featherW, y: 240), options: [])
        }
        ctx.restoreGState()

        // Pass 2: 信息层软裁出九号避让窗
        ctx.saveGState()
        clipOutNinebotKeepouts(state: state, in: ctx)
        defer { ctx.restoreGState() }

        let hudL: CGFloat = 20
        let hudR: CGFloat = 248
        let hudW: CGFloat = hudR - hudL

        // 1. 顶行：深色版保留 HH:mm 时钟；白色版不显示时间，改为简洁标牌 + 数据源状态点
        if palette.isDark {
            drawText(Self.formatHHMM(state.timestamp), at: CGPoint(x: hudL, y: 52), font: FighterHUDTheme.font(.boldDisplay, size: 19), color: palette.textPrimary, alignment: .left, in: ctx)
        } else {
            drawText("全屏导航", at: CGPoint(x: hudL, y: 54), font: FighterHUDTheme.font(.boldDisplay, size: 14), color: palette.accentPrimary, alignment: .left, in: ctx)
        }
        let dotColor: CGColor = state.bmsHasAlarm ? palette.accentDanger
            : (state.sourceBadge == .mock ? palette.accentRegen : (state.bmsConnected ? palette.accentPrimary : (state.gpsLocked ? palette.accentWarn : palette.textMuted)))
        ctx.setFillColor(dotColor)
        ctx.fillEllipse(in: CGRect(x: hudR - 8, y: 59, width: 7.5, height: 7.5))
        drawText(state.sourceBadge.rawValue, at: CGPoint(x: hudR - 14, y: 55), font: FighterHUDTheme.font(.semiboldUI, size: 12), color: palette.textSecondary, alignment: .right, in: ctx)

        // 2. 左上主车速大字 + 细车速条（左上角不再避让小地图！）
        let speedStr = "\(max(0, state.speedKmh.safeRoundedInt()))"
        let speedColor: CGColor = pInfo.isRegen ? palette.accentRegen : (state.isRedline ? palette.accentDanger : palette.textPrimary)
        drawText(speedStr, at: CGPoint(x: hudL - 2, y: 78), font: FighterHUDTheme.font(.heavyItalicDisplay, size: 108), color: speedColor, alignment: .left, in: ctx)
        drawText("km/h", at: CGPoint(x: hudR, y: 170), font: FighterHUDTheme.font(.boldDisplay, size: 14), color: palette.textSecondary, alignment: .right, in: ctx)

        let speedBarY: CGFloat = 204
        ctx.setLineCap(.round)
        ctx.setStrokeColor(palette.trackFill)
        ctx.setLineWidth(4.0)
        ctx.move(to: CGPoint(x: hudL, y: speedBarY))
        ctx.addLine(to: CGPoint(x: hudR, y: speedBarY))
        ctx.strokePath()
        if speedFrac > 0.01 {
            ctx.setStrokeColor(pInfo.isRegen ? palette.accentRegen : (state.isRedline ? palette.accentDanger : palette.accentPrimary))
            ctx.move(to: CGPoint(x: hudL, y: speedBarY))
            ctx.addLine(to: CGPoint(x: hudL + hudW * speedFrac, y: speedBarY))
            ctx.strokePath()
        }

        // 3. 左中区：无框路口转向指引（或自由巡航航向）
        let nav = state.navState
        if nav.isNavigating {
            let badgeCol = nav.isOffRoute ? palette.accentWarn : palette.accentPrimary
            let iconRect = CGRect(x: hudL, y: 224, width: 42, height: 42)
            ctx.addPath(CGPath(roundedRect: iconRect, cornerWidth: 10, cornerHeight: 10, transform: nil))
            ctx.setFillColor(badgeCol)
            ctx.fillPath()
            drawManeuverIcon(nav.maneuver, in: iconRect.insetBy(dx: 6, dy: 6), lineWidth: 3.6, color: FighterHUDTheme.hudWhite, in: ctx)

            drawText(nav.isOffRoute ? "偏航重算" : nav.formattedTurnDistance, at: CGPoint(x: iconRect.maxX + 10, y: 220), font: FighterHUDTheme.font(.boldDisplay, size: 25), color: palette.textPrimary, alignment: .left, maxWidth: hudR - iconRect.maxX - 10, in: ctx)
            let roadSub = nav.roadName.isEmpty ? nav.actionText : "\(nav.maneuver.chineseVerb) \(nav.roadName)"
            drawText(roadSub, at: CGPoint(x: iconRect.maxX + 10, y: 250), font: FighterHUDTheme.font(.semiboldUI, size: 13.5), color: palette.textSecondary, alignment: .left, maxWidth: hudR - iconRect.maxX - 10, in: ctx)
            drawText("\(nav.formattedRemainingDistance) · \(nav.isWeakNetwork ? "弱网" : nav.formattedETA)", at: CGPoint(x: hudL, y: 276), font: FighterHUDTheme.font(.boldDisplay, size: 13), color: badgeCol, alignment: .left, maxWidth: hudW, in: ctx)
        } else {
            drawText("\(state.compassCardinal) \(state.normalizedHeadingInt)°", at: CGPoint(x: hudL, y: 230), font: FighterHUDTheme.font(.boldDisplay, size: 24), color: palette.textPrimary, alignment: .left, in: ctx)
            drawText("实时街景巡航", at: CGPoint(x: hudL, y: 262), font: FighterHUDTheme.font(.semiboldUI, size: 13), color: palette.textMuted, alignment: .left, in: ctx)
        }

        // 4. 中下区：实时功率（独立自动量程）+ 双向负载进度条 + G 值
        let pCol = powerColor(isRegen: pInfo.isRegen, fraction: pInfo.fraction, hasPower: state.powerWatts != nil, palette: palette)
        let pLabel = pInfo.isRegen ? "动能回收" : (state.peakPowerWatts >= 50 ? "功率 · 峰\(state.peakPowerWatts)W" : "实时功率")
        drawText(pLabel, at: CGPoint(x: hudL, y: 322), font: FighterHUDTheme.font(.semiboldUI, size: 12), color: palette.textMuted, alignment: .left, in: ctx)
        drawText("\(pInfo.value) W", at: CGPoint(x: hudR, y: 314), font: FighterHUDTheme.font(.boldDisplay, size: 22), color: pCol, alignment: .right, in: ctx)

        let loadBarY: CGFloat = 350
        let originX = hudL + hudW * 0.26
        ctx.setLineCap(.round)
        ctx.setStrokeColor(palette.trackFill)
        ctx.setLineWidth(3.6)
        ctx.move(to: CGPoint(x: hudL, y: loadBarY))
        ctx.addLine(to: CGPoint(x: hudR, y: loadBarY))
        ctx.strokePath()

        if outFrac > 0.01 {
            ctx.setStrokeColor(outFrac >= 0.78 ? palette.accentDanger : palette.accentPrimary)
            ctx.move(to: CGPoint(x: originX, y: loadBarY))
            ctx.addLine(to: CGPoint(x: originX + (hudR - originX) * outFrac, y: loadBarY))
            ctx.strokePath()
        }
        if regFrac > 0.01 {
            ctx.setStrokeColor(palette.accentRegen)
            ctx.move(to: CGPoint(x: originX, y: loadBarY))
            ctx.addLine(to: CGPoint(x: originX - (originX - hudL) * regFrac, y: loadBarY))
            ctx.strokePath()
        }
        ctx.setFillColor(palette.textMuted)
        ctx.fillEllipse(in: CGRect(x: originX - 2.5, y: loadBarY - 2.5, width: 5, height: 5))
        if peakFrac > 0.04 {
            let pkX = originX + (hudR - originX) * peakFrac
            ctx.setFillColor(palette.accentWarn)
            ctx.fillEllipse(in: CGRect(x: pkX - 2.6, y: loadBarY - 2.6, width: 5.2, height: 5.2))
        }

        let g = max(-1.0, min(1.0, state.longitudinalG.finiteOr(0)))
        let gStr = state.accelerationUnit == .gForce ? String(format: "%+.2f G", g) : String(format: "%+.1f m/s²", g * 9.80665)
        drawText("纵向加速度", at: CGPoint(x: hudL, y: 366), font: FighterHUDTheme.font(.semiboldUI, size: 11.5), color: palette.textMuted, alignment: .left, in: ctx)
        drawText(gStr, at: CGPoint(x: hudR, y: 365), font: FighterHUDTheme.font(.boldDisplay, size: 13), color: g < -0.04 ? palette.accentDanger : palette.textSecondary, alignment: .right, in: ctx)

        // 5. 底部遥测行：车电 SOC + 电压 + 续航/里程
        ctx.setFillColor(palette.surfaceStroke)
        ctx.fill(CGRect(x: hudL, y: 396, width: hudW, height: 1.4))

        let soc = state.socPercent
        let sColor = socColor(for: soc, palette: palette)
        let socStr = soc.map { "\($0)%" } ?? "--%"
        drawText(socStr, at: CGPoint(x: hudL, y: 412), font: FighterHUDTheme.font(.boldDisplay, size: 24), color: sColor, alignment: .left, in: ctx)
        if let v = state.voltageVolts {
            drawText(String(format: "%.1fV", v), at: CGPoint(x: hudL + 66, y: 421), font: FighterHUDTheme.font(.semiboldUI, size: 13), color: palette.textSecondary, alignment: .left, in: ctx)
        }
        let rightStat = state.estimatedRangeKm.map { String(format: "续航 %.0fkm", $0) }
            ?? String(format: "里程 %.1fkm", state.tripDistanceKm.finiteOr(0))
        drawText(rightStat, at: CGPoint(x: hudR, y: 418), font: FighterHUDTheme.font(.boldDisplay, size: 14.5), color: palette.textPrimary, alignment: .right, in: ctx)

        drawText(String(format: "里程 %.1fkm · 极速 %.0f", state.tripDistanceKm.finiteOr(0), state.maxSpeedKmh.finiteOr(0)), at: CGPoint(x: hudL, y: 446), font: FighterHUDTheme.font(.semiboldUI, size: 11.5), color: palette.textMuted, alignment: .left, in: ctx)

        // 6. 右下角实时旋转指北针徽章（位于九号右上避让区 y<=272 下方，波形开启时自动让位）
        if !state.showPowerWaveformCard {
            let cx: CGFloat = 804
            let cy: CGFloat = 366
            let r: CGFloat = 17
            ctx.setFillColor(FighterHUDTheme.cgColor(0x0E1726, alpha: isLight ? 0.14 : 0.42))
            ctx.fillEllipse(in: CGRect(x: cx - r - 1, y: cy - r + 1.5, width: (r + 1) * 2, height: (r + 1) * 2))
            ctx.setFillColor(FighterHUDTheme.cgColor(isLight ? 0xFFFFFF : 0x151E30, alpha: 0.94))
            ctx.fillEllipse(in: CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2))

            let nRad = CGFloat((-state.headingDegrees.finiteOr(0) - 90.0) * .pi / 180.0)
            let ux = cos(nRad), uy = sin(nRad)
            let nx = -uy, ny = ux
            let tipLen = r * 0.62
            let halfBase = r * 0.22

            let northNeedle = CGMutablePath()
            northNeedle.move(to: CGPoint(x: cx + ux * tipLen, y: cy + uy * tipLen))
            northNeedle.addLine(to: CGPoint(x: cx + nx * halfBase, y: cy + ny * halfBase))
            northNeedle.addLine(to: CGPoint(x: cx - nx * halfBase, y: cy - ny * halfBase))
            northNeedle.closeSubpath()
            ctx.addPath(northNeedle)
            ctx.setFillColor(palette.accentDanger)
            ctx.fillPath()

            let southNeedle = CGMutablePath()
            southNeedle.move(to: CGPoint(x: cx - ux * tipLen * 0.78, y: cy - uy * tipLen * 0.78))
            southNeedle.addLine(to: CGPoint(x: cx + nx * halfBase, y: cy + ny * halfBase))
            southNeedle.addLine(to: CGPoint(x: cx - nx * halfBase, y: cy - ny * halfBase))
            southNeedle.closeSubpath()
            ctx.addPath(southNeedle)
            ctx.setFillColor(FighterHUDTheme.cgColor(0x94A3B8, alpha: 0.85))
            ctx.fillPath()

            drawText("N", at: CGPoint(x: cx, y: cy - r - 15), font: FighterHUDTheme.font(.boldDisplay, size: 11), color: palette.accentDanger, alignment: .center, in: ctx)
        }
    }
}
