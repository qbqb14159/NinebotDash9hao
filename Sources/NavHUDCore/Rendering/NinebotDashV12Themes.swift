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

        drawText("ORBITAL POST · TELEMETRY", at: CGPoint(x: center.x, y: center.y - 74), font: FighterHUDTheme.font(.semiboldUI, size: 10.5), color: palette.accentSecondary, alignment: .center, in: ctx)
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
}
