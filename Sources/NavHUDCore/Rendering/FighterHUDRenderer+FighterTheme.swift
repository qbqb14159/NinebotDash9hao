import CoreGraphics
import Foundation

extension FighterHUDRenderer {
    // MARK: - Theme 1: Fighter NAV (战机导航 · 响应式重制)

    func drawFighterNavTheme(state: HUDRenderState, in ctx: CGContext) {
        let palette = FighterHUDTheme.palette(for: state)
        let stage = HUDResponsiveStage.resolve(for: state)
        let heroX = stage.heroCenterX

        // 中央柔和航电环境光（严格裁切，不越界进入右上避让区）
        ctx.saveGState()
        ctx.clip(to: CGRect(x: max(12, heroX - 196), y: 46, width: min(392, 612 - max(12, heroX - 196)), height: 232))
        let glowColor = state.isRedline
            ? FighterHUDTheme.cgColor(palette.isDark ? 0xFF1F4B : 0xDC2626, alpha: palette.isDark ? 0.22 : 0.14)
            : FighterHUDTheme.cgColor(palette.isDark ? 0x00C8FF : 0x0284C7, alpha: palette.isDark ? 0.12 : 0.10)
        let fadeColor = palette.canvasBg.copy(alpha: 0) ?? FighterHUDTheme.cgColor(0x000000, alpha: 0)
        if let gradient = CGGradient(colorsSpace: colorSpace, colors: [glowColor, fadeColor] as CFArray, locations: [0, 1]) {
            let center = CGPoint(x: heroX, y: 158)
            ctx.drawRadialGradient(gradient, startCenter: center, startRadius: 8, endCenter: center, endRadius: 175, options: [])
        }
        ctx.restoreGState()

        if state.shouldShowNavWindow {
            drawFramelessNavViewport(state: state, rect: stage.navSlot, palette: palette, isCircular: false, in: ctx)
        }
        if state.safeAreaMode == .phoneStandalone {
            drawRightStandaloneBMSPod(state: state, in: ctx)
        }

        // 深色版保持右上安全位常驻时钟；白色版不显示时间
        if palette.isDark {
            let clockRect = Self.clockRect(for: state)
            drawText(
                Self.formatHHMM(state.timestamp),
                at: CGPoint(x: clockRect.maxX, y: clockRect.minY),
                font: FighterHUDTheme.font(.boldDisplay, size: 18),
                color: palette.textSecondary,
                alignment: .right,
                in: ctx
            )
        }

        if state.bmsHasAlarm {
            drawText(
                "⚠ BMS 保护告警",
                at: CGPoint(x: heroX, y: 70),
                font: FighterHUDTheme.font(.boldDisplay, size: 11.5),
                color: palette.accentDanger,
                alignment: .center,
                in: ctx
            )
        }

        // 两侧战机垂直俯仰速度标尺（随 heroX 自适应展开）
        let speedFraction = CGFloat(min(1.0, max(0.0, state.speedKmh.finiteOr(0) / Double(state.maxSpeedScale.rawValue))))
        let ladderHalfSpan: CGFloat = state.shouldShowNavWindow ? 166 : 184
        drawVerticalPitchLadder(x: heroX - ladderHalfSpan, isLeft: true, fraction: speedFraction, isRedline: state.isRedline, palette: palette, in: ctx)
        drawVerticalPitchLadder(x: heroX + ladderHalfSpan, isLeft: false, fraction: speedFraction, isRedline: state.isRedline, palette: palette, in: ctx)

        // 超大斜体实时速度数字
        let speedText = "\(max(0, state.speedKmh.safeRoundedInt()))"
        let digitColor = state.isRedline ? (palette.isDark ? FighterHUDTheme.hudRedlineWhite : palette.accentDanger) : palette.textPrimary
        drawText(
            speedText,
            at: CGPoint(x: heroX, y: 74),
            font: FighterHUDTheme.font(.heavyItalicDisplay, size: 134),
            color: digitColor,
            alignment: .center,
            in: ctx
        )
        drawText(
            "K M / H",
            at: CGPoint(x: heroX, y: 214),
            font: FighterHUDTheme.font(.boldItalicUI, size: 13),
            color: state.isRedline ? (palette.isDark ? FighterHUDTheme.cgColor(0xFF8FA6) : palette.accentDanger) : palette.textSecondary,
            alignment: .center,
            in: ctx
        )

        // 独立纵向 G 值加速度指示条
        drawCompactGForceStrip(state: state, centerX: heroX, y: 248, halfWidth: 86, palette: palette, in: ctx)

        // 全宽倒 V 掠翼功率光刃
        drawSweptWingPowerBlade(state: state, palette: palette, in: ctx)

        // 底部对称遥测数据舱
        drawBottomTelemetryPods(state: state, palette: palette, in: ctx)
    }


    // MARK: - Fighter Pitch Ladder & Swept-Wing Power Blade

    private func drawVerticalPitchLadder(x: CGFloat, isLeft: Bool, fraction: CGFloat, isRedline: Bool, palette: HUDThemePalette, in ctx: CGContext) {
        let topY: CGFloat = 82
        let bottomY: CGFloat = 232
        let height = bottomY - topY
        let redlineBottomY = topY + height * 0.22
        let tickDir: CGFloat = isLeft ? 1 : -1
        let activeColor = isRedline ? palette.accentDanger : palette.accentPrimary
        let redTrack = palette.accentDanger.copy(alpha: palette.isDark ? 0.45 : 0.30) ?? palette.accentDanger
        let baseTrack = palette.isDark ? FighterHUDTheme.cgColor(0x313D50) : palette.trackFill
        let unlitTick = palette.isDark ? FighterHUDTheme.cgColor(0x364458) : palette.surfaceStroke

        ctx.saveGState()
        ctx.setLineCap(.round)

        ctx.setStrokeColor(baseTrack)
        ctx.setLineWidth(3.0)
        ctx.move(to: CGPoint(x: x, y: bottomY))
        ctx.addLine(to: CGPoint(x: x, y: redlineBottomY))
        ctx.strokePath()

        ctx.setStrokeColor(redTrack)
        ctx.move(to: CGPoint(x: x, y: redlineBottomY))
        ctx.addLine(to: CGPoint(x: x, y: topY))
        ctx.strokePath()

        let ticks = 8
        for i in 0...ticks {
            let t = CGFloat(i) / CGFloat(ticks)
            let y = bottomY - t * height
            let isMajor = i % 2 == 0
            let len: CGFloat = isMajor ? 13 : 8
            let isLit = t <= fraction + 0.01
            let inRed = t >= 0.78

            let tickColor: CGColor = isLit ? activeColor : (inRed ? redTrack : unlitTick)
            ctx.setStrokeColor(tickColor)
            ctx.setLineWidth(isMajor ? 2.0 : 1.5)
            ctx.move(to: CGPoint(x: x, y: y))
            ctx.addLine(to: CGPoint(x: x + tickDir * len, y: y))
            ctx.strokePath()
        }

        let fillHeight = height * fraction
        if fillHeight > 1 {
            let fillTopY = bottomY - fillHeight
            ctx.setStrokeColor(activeColor.copy(alpha: palette.isDark ? 0.28 : 0.20) ?? activeColor)
            ctx.setLineWidth(7.5)
            ctx.move(to: CGPoint(x: x, y: bottomY))
            ctx.addLine(to: CGPoint(x: x, y: fillTopY))
            ctx.strokePath()
            ctx.setStrokeColor(activeColor)
            ctx.setLineWidth(3.6)
            ctx.move(to: CGPoint(x: x, y: bottomY))
            ctx.addLine(to: CGPoint(x: x, y: fillTopY))
            ctx.strokePath()
        }

        let pointerY = bottomY - fillHeight
        let tri = CGMutablePath()
        tri.move(to: CGPoint(x: x + tickDir * 19, y: pointerY))
        tri.addLine(to: CGPoint(x: x + tickDir * 11, y: pointerY - 5))
        tri.addLine(to: CGPoint(x: x + tickDir * 11, y: pointerY + 5))
        tri.closeSubpath()
        ctx.addPath(tri)
        ctx.setFillColor(palette.textPrimary)
        ctx.fillPath()
        ctx.restoreGState()
    }

    private func sweptWingPoint(u: CGFloat, side: CGFloat, yOffset: CGFloat = 0) -> CGPoint {
        let clamped = max(0, min(1, u))
        let apex = CGPoint(x: 424, y: 284 + yOffset)
        let control = CGPoint(x: 424 + side * 214, y: 304 + yOffset)
        let tip = CGPoint(x: 424 + side * 408, y: 362 + yOffset)
        let inv = 1 - clamped
        return CGPoint(
            x: inv * inv * apex.x + 2 * inv * clamped * control.x + clamped * clamped * tip.x,
            y: inv * inv * apex.y + 2 * inv * clamped * control.y + clamped * clamped * tip.y
        )
    }

    private func sweptWingThickness(u: CGFloat) -> CGFloat {
        16.0 * (1.0 - 0.68 * u)
    }

    private func wingSegmentQuad(u0: CGFloat, u1: CGFloat, side: CGFloat) -> CGPath {
        let p0Top = sweptWingPoint(u: u0, side: side)
        let p1Top = sweptWingPoint(u: u1, side: side)
        let p1Bot = sweptWingPoint(u: u1, side: side, yOffset: sweptWingThickness(u: u1))
        let p0Bot = sweptWingPoint(u: u0, side: side, yOffset: sweptWingThickness(u: u0))
        let path = CGMutablePath()
        path.move(to: p0Top)
        path.addLine(to: p1Top)
        path.addLine(to: p1Bot)
        path.addLine(to: p0Bot)
        path.closeSubpath()
        return path
    }

    private func drawSweptWingPowerBlade(state: HUDRenderState, palette: HUDThemePalette, in ctx: CGContext) {
        let pInfo = formattedPowerReadout(state)
        let fillFraction = pInfo.fraction
        let isRegen = pInfo.isRegen
        let peakFraction = CGFloat(min(1.0, max(0.0, Double(state.peakPowerWatts) / effectiveOutputScaleWatts(state))))
        let redUnlit = palette.isDark ? FighterHUDTheme.cgColor(0x4D1729) : FighterHUDTheme.cgColor(0xFECDD3)
        let normalUnlit = palette.isDark ? FighterHUDTheme.cgColor(0x1E2837) : palette.trackFill

        ctx.saveGState()
        let segments = 32
        let overlap: CGFloat = 0.004
        for side in [CGFloat(-1), CGFloat(1)] {
            for i in 0..<segments {
                let u0 = CGFloat(i) / CGFloat(segments)
                let u1 = min(1.0, CGFloat(i + 1) / CGFloat(segments) + overlap)
                ctx.addPath(wingSegmentQuad(u0: u0, u1: u1, side: side))
                ctx.setFillColor(u0 >= 0.78 ? redUnlit : normalUnlit)
                ctx.fillPath()
            }
        }

        for side in [CGFloat(-1), CGFloat(1)] {
            ctx.beginPath()
            ctx.move(to: sweptWingPoint(u: 0, side: side))
            for i in 1...24 { ctx.addLine(to: sweptWingPoint(u: CGFloat(i) / 24.0, side: side)) }
            ctx.setStrokeColor(palette.isDark ? FighterHUDTheme.cgColor(0x7DA0C4, alpha: 0.45) : palette.surfaceStroke)
            ctx.setLineWidth(1.4)
            ctx.strokePath()
        }

        if fillFraction > 0.01 {
            for layer in 1...5 {
                let dy = CGFloat(layer) * 6.5
                let alpha = max(0.02, (palette.isDark ? 0.20 : 0.14) - CGFloat(layer) * 0.024)
                for side in [CGFloat(-1), CGFloat(1)] {
                    let steps = max(4, Int(ceil(fillFraction * 28)))
                    ctx.beginPath()
                    ctx.move(to: sweptWingPoint(u: 0, side: side, yOffset: sweptWingThickness(u: 0) + dy))
                    for s in 1...steps {
                        let u = min(fillFraction, CGFloat(s) / CGFloat(steps) * fillFraction)
                        ctx.addLine(to: sweptWingPoint(u: u, side: side, yOffset: sweptWingThickness(u: u) + dy))
                    }
                    ctx.setStrokeColor(FighterHUDTheme.powerRampColor(fraction: fillFraction * 0.6, isRegen: isRegen, alpha: alpha))
                    ctx.setLineWidth(2.4)
                    ctx.strokePath()
                }
            }

            for side in [CGFloat(-1), CGFloat(1)] {
                for i in 0..<segments {
                    let u0 = CGFloat(i) / CGFloat(segments)
                    let u1 = CGFloat(i + 1) / CGFloat(segments)
                    guard u0 < fillFraction else { break }
                    let clampedU1 = min(fillFraction, u1 + overlap)
                    let uMid = (u0 + min(fillFraction, u1)) * 0.5
                    ctx.addPath(wingSegmentQuad(u0: u0, u1: clampedU1, side: side))
                    ctx.setFillColor(FighterHUDTheme.powerRampColor(fraction: uMid, isRegen: isRegen, alpha: 1.0))
                    ctx.fillPath()
                }
            }
        }

        let markerU = max(fillFraction, peakFraction)
        if markerU > 0.03 {
            for side in [CGFloat(-1), CGFloat(1)] {
                ctx.setStrokeColor(palette.textPrimary)
                ctx.setLineWidth(2.6)
                ctx.setLineCap(.round)
                ctx.move(to: sweptWingPoint(u: markerU, side: side, yOffset: -3))
                ctx.addLine(to: sweptWingPoint(u: markerU, side: side, yOffset: sweptWingThickness(u: markerU) + 4))
                ctx.strokePath()
            }
        }

        let powerColor: CGColor = state.powerWatts == nil
            ? palette.textMuted
            : (isRegen ? palette.accentRegen : (fillFraction >= 0.72 ? palette.accentDanger : (palette.isDark ? FighterHUDTheme.hudWarmPower : palette.accentWarn)))
        let powerFont = FighterHUDTheme.font(.heavyItalicDisplay, size: 46)
        let unitFont = FighterHUDTheme.font(.boldDisplay, size: 17)
        let numW = measureTextWidth(pInfo.value, font: powerFont)
        let unitW = measureTextWidth(" W", font: unitFont)
        let startX = 424 - (numW + unitW) * 0.5

        drawText(pInfo.value, at: CGPoint(x: startX, y: 334), font: powerFont, color: powerColor, alignment: .left, in: ctx)
        drawText(" W", at: CGPoint(x: startX + numW + 2, y: 360), font: unitFont, color: palette.textSecondary, alignment: .left, in: ctx)

        let subtitleText = state.powerWatts == nil
            ? "彦阳未连接 · 峰值 \(state.peakPowerWatts)W"
            : (isRegen ? "动能回收 · 峰值 \(state.peakPowerWatts)W" : "实时功率 · 峰值 \(state.peakPowerWatts)W")
        drawText(subtitleText, at: CGPoint(x: 424, y: 400), font: FighterHUDTheme.font(.semiboldUI, size: 13), color: isRegen ? palette.accentRegen : palette.textSecondary, alignment: .center, in: ctx)
        ctx.restoreGState()
    }

    private func drawBottomTelemetryPods(state: HUDRenderState, palette: HUDThemePalette, in ctx: CGContext) {
        let labelFont = FighterHUDTheme.font(.semiboldUI, size: 12.5)
        let valueFont = FighterHUDTheme.font(.boldDisplay, size: 28)
        let unitFont = FighterHUDTheme.font(.semiboldUI, size: 12.5)
        let footerFont = FighterHUDTheme.font(.semiboldUI, size: 12.5)

        let leftCol1X: CGFloat = 24
        let leftCol2X: CGFloat = 158
        let labelY: CGFloat = 382
        let valueY: CGFloat = 404
        let footerY: CGFloat = 446

        drawText("里程", at: CGPoint(x: leftCol1X, y: labelY), font: labelFont, color: palette.textMuted, alignment: .left, in: ctx)
        let tripStr = String(format: "%.1f", state.tripDistanceKm.finiteOr(0))
        let tripW = measureTextWidth(tripStr, font: valueFont)
        drawText(tripStr, at: CGPoint(x: leftCol1X, y: valueY), font: valueFont, color: palette.textPrimary, alignment: .left, in: ctx)
        drawText(" km", at: CGPoint(x: leftCol1X + tripW + 2, y: valueY + 14), font: unitFont, color: palette.textSecondary, alignment: .left, in: ctx)

        drawText("极速", at: CGPoint(x: leftCol2X, y: labelY), font: labelFont, color: palette.textMuted, alignment: .left, in: ctx)
        drawText(String(format: "%.1f", state.maxSpeedKmh.finiteOr(0)), at: CGPoint(x: leftCol2X, y: valueY), font: valueFont, color: palette.accentWarn, alignment: .left, in: ctx)

        let dotColor: CGColor = state.bmsHasAlarm ? palette.accentDanger
            : (state.sourceBadge == .mock ? palette.accentRegen : (state.bmsConnected ? palette.accentPrimary : (state.gpsLocked ? palette.accentWarn : palette.textMuted)))
        ctx.setFillColor(dotColor.copy(alpha: 0.32) ?? dotColor)
        ctx.fillEllipse(in: CGRect(x: leftCol1X - 2, y: footerY + 2, width: 11.5, height: 11.5))
        ctx.setFillColor(dotColor)
        ctx.fillEllipse(in: CGRect(x: leftCol1X, y: footerY + 4, width: 7.5, height: 7.5))
        drawText("\(state.sourceBadge.rawValue) · 均速 \(String(format: "%.1f", state.avgSpeedKmh.finiteOr(0)))", at: CGPoint(x: leftCol1X + 13, y: footerY), font: footerFont, color: palette.textSecondary, alignment: .left, in: ctx)

        let rightCol1RightX: CGFloat = 686
        let rightCol2RightX: CGFloat = 824

        drawText("车电", at: CGPoint(x: rightCol1RightX, y: labelY), font: labelFont, color: palette.textMuted, alignment: .right, in: ctx)
        let sColor = socColor(for: state.socPercent, palette: palette)
        drawText(state.socPercent.map { "\($0)%" } ?? "--%", at: CGPoint(x: rightCol1RightX, y: valueY), font: valueFont, color: sColor, alignment: .right, in: ctx)

        let barRect = CGRect(x: rightCol1RightX - 94, y: footerY - 6, width: 94, height: 4.0)
        ctx.addPath(CGPath(roundedRect: barRect, cornerWidth: 2, cornerHeight: 2, transform: nil))
        ctx.setFillColor(palette.trackFill)
        ctx.fillPath()
        if let soc = state.socPercent {
            let fillW = barRect.width * CGFloat(max(0, min(100, soc))) / 100.0
            if fillW > 1 {
                ctx.addPath(CGPath(roundedRect: CGRect(x: barRect.minX, y: barRect.minY, width: fillW, height: barRect.height), cornerWidth: 2, cornerHeight: 2, transform: nil))
                ctx.setFillColor(sColor)
                ctx.fillPath()
            }
        }

        drawText("续航", at: CGPoint(x: rightCol2RightX, y: labelY), font: labelFont, color: palette.textMuted, alignment: .right, in: ctx)
        let rangeStr = state.estimatedRangeKm.map { String(format: "%.1f", $0) } ?? "--"
        let kmW = measureTextWidth(" km", font: unitFont)
        drawText(" km", at: CGPoint(x: rightCol2RightX, y: valueY + 14), font: unitFont, color: palette.textSecondary, alignment: .right, in: ctx)
        drawText(rangeStr, at: CGPoint(x: rightCol2RightX - kmW - 1, y: valueY), font: valueFont, color: palette.textPrimary, alignment: .right, in: ctx)

        let headingStr = "\(state.compassCardinal) \(state.normalizedHeadingInt)°"
        let rightFooter = state.voltageVolts.map { String(format: "%.1fV · %@", $0, headingStr) } ?? headingStr
        drawText(rightFooter, at: CGPoint(x: rightCol2RightX, y: footerY), font: footerFont, color: palette.textSecondary, alignment: .right, in: ctx)
    }

}
