import CoreGraphics
import CoreText
import Foundation

/// 9 套扩展旗舰与创意皮肤（对标 NinebotDash 1.6.2 主题家族，全量适配九号 5"/7" 避让安全区与左上角统一可开关高德导航窗）：
/// 【官方旗舰扩展（3 套）】
/// 1. 钛曜巨盘（APEX DIAL）
/// 2. 运动霓虹（CYBER SPORT）
/// 3. 超维引擎（HYPERDRIVE）
/// 【创意系列皮肤（6 套）】
/// 4. 月球（MOON）
/// 5. 光点（LIGHT DOTS）
/// 6. 掌上街机（POCKET ARCADE）
/// 7. 投币乐园（COIN-OP）
/// 8. 风线（WINDLINE）
/// 9. 轨道哨站（ORBITAL POST）
extension FighterHUDRenderer {

    // MARK: - 1. 钛曜巨盘 (APEX DIAL)

    func drawApexDialTheme(state: HUDRenderState, in ctx: CGContext) {
        if state.safeAreaMode == .phoneStandalone {
            drawRightStandaloneBMSPod(state: state, in: ctx)
        }

        let center = CGPoint(x: 424, y: 244)
        let radius: CGFloat = 176
        let startAngle: CGFloat = 140 * .pi / 180
        let sweepAngle: CGFloat = 260 * .pi / 180

        // 钛金径向背光
        ctx.saveGState()
        let glowColors = [
            FighterHUDTheme.cgColor(state.isRedline ? 0xFF2452 : 0x38BDF8, alpha: 0.16),
            FighterHUDTheme.cgColor(0x000000, alpha: 0.0)
        ] as CFArray
        if let g = CGGradient(colorsSpace: colorSpace, colors: glowColors, locations: [0, 1]) {
            ctx.drawRadialGradient(g, startCenter: center, startRadius: 20, endCenter: center, endRadius: radius + 24, options: [])
        }
        ctx.restoreGState()

        // 外圈钛金拉丝双环
        ctx.saveGState()
        ctx.setStrokeColor(FighterHUDTheme.cgColor(0x64748B, alpha: 0.55))
        ctx.setLineWidth(3.0)
        ctx.strokeEllipse(in: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
        ctx.setStrokeColor(FighterHUDTheme.cgColor(0xCBD5E1, alpha: 0.25))
        ctx.setLineWidth(1.2)
        ctx.strokeEllipse(in: CGRect(x: center.x - radius + 8, y: center.y - radius + 8, width: (radius - 8) * 2, height: (radius - 8) * 2))

        // 刻度盘（0...100 km/h，每 2 km/h 一格，每 10 km/h 主刻度）
        let maxDialSpeed: CGFloat = max(60, CGFloat(state.maxSpeedScale.rawValue))
        let ticks = 50
        let speedFrac = max(0, min(1, CGFloat(state.speedKmh) / maxDialSpeed))

        for i in 0...ticks {
            let frac = CGFloat(i) / CGFloat(ticks)
            let angle = startAngle + sweepAngle * frac
            let isMajor = (i % 5 == 0)
            let innerR = radius - (isMajor ? 24 : 15)
            let outerR = radius - 6
            let p1 = CGPoint(x: center.x + cos(angle) * innerR, y: center.y + sin(angle) * innerR)
            let p2 = CGPoint(x: center.x + cos(angle) * outerR, y: center.y + sin(angle) * outerR)

            let lit = frac <= speedFrac
            let inRedZone = frac >= 0.80
            ctx.setStrokeColor(
                lit
                    ? (inRedZone ? FighterHUDTheme.hudCrimson : FighterHUDTheme.cgColor(0x38BDF8))
                    : (inRedZone ? FighterHUDTheme.cgColor(0x7F1D1D, alpha: 0.65) : FighterHUDTheme.cgColor(0x334155, alpha: 0.8))
            )
            ctx.setLineWidth(isMajor ? 2.8 : 1.4)
            ctx.move(to: p1)
            ctx.addLine(to: p2)
            ctx.strokePath()
        }

        // 进度电光弧
        if speedFrac > 0.005 {
            let endAngle = startAngle + sweepAngle * speedFrac
            let arcColor = state.isRedline ? FighterHUDTheme.hudCrimson : FighterHUDTheme.cgColor(0x38BDF8)
            ctx.setLineCap(.round)
            ctx.beginPath()
            ctx.addArc(center: center, radius: radius - 30, startAngle: startAngle, endAngle: endAngle, clockwise: false)
            ctx.setStrokeColor(arcColor.copy(alpha: 0.25) ?? arcColor)
            ctx.setLineWidth(10.0)
            ctx.strokePath()
            ctx.beginPath()
            ctx.addArc(center: center, radius: radius - 30, startAngle: startAngle, endAngle: endAngle, clockwise: false)
            ctx.setStrokeColor(arcColor)
            ctx.setLineWidth(5.5)
            ctx.strokePath()
        }
        ctx.restoreGState()

        // 激光指针尖端
        let needleAngle = startAngle + sweepAngle * speedFrac
        ctx.saveGState()
        let nTip = CGPoint(x: center.x + cos(needleAngle) * (radius - 10), y: center.y + sin(needleAngle) * (radius - 10))
        let nBase = CGPoint(x: center.x + cos(needleAngle) * (radius - 52), y: center.y + sin(needleAngle) * (radius - 52))
        ctx.setLineCap(.round)
        ctx.setStrokeColor(FighterHUDTheme.cgColor(0x38BDF8, alpha: 0.30))
        ctx.setLineWidth(7.0)
        ctx.move(to: nBase)
        ctx.addLine(to: nTip)
        ctx.strokePath()
        ctx.setStrokeColor(state.isRedline ? FighterHUDTheme.hudCrimson : FighterHUDTheme.hudWhite)
        ctx.setLineWidth(3.2)
        ctx.move(to: nBase)
        ctx.addLine(to: nTip)
        ctx.strokePath()
        ctx.restoreGState()

        // 中央巨幅车速
        drawText("APEX DIAL", at: CGPoint(x: center.x, y: center.y - 84), font: FighterHUDTheme.font(.boldDisplay, size: 12), color: FighterHUDTheme.cgColor(0x94A3B8), alignment: .center, in: ctx)
        drawText("\(max(0, state.speedKmh.safeRoundedInt()))", at: CGPoint(x: center.x, y: center.y - 62), font: FighterHUDTheme.font(.heavyItalicDisplay, size: 112), color: state.isRedline ? FighterHUDTheme.hudCrimson : FighterHUDTheme.hudWhite, alignment: .center, in: ctx)
        drawText("KM/H", at: CGPoint(x: center.x, y: center.y + 58), font: FighterHUDTheme.font(.boldDisplay, size: 15), color: FighterHUDTheme.cgColor(0x38BDF8), alignment: .center, in: ctx)

        // 底部功率弧读数
        let powerText = state.powerWatts.map { "\($0) W" } ?? "-- W"
        drawText(powerText, at: CGPoint(x: center.x, y: center.y + 94), font: FighterHUDTheme.font(.boldDisplay, size: 22), color: (state.powerWatts ?? 0) < -20 ? FighterHUDTheme.hudEmerald : FighterHUDTheme.hudSoftWhite, alignment: .center, in: ctx)

        // 左右底栏精简遥测
        drawExtendedFooterStrip(state: state, accent: FighterHUDTheme.cgColor(0x38BDF8), in: ctx)
    }

    // MARK: - 2. 运动霓虹 (CYBER SPORT)

    func drawCyberSportTheme(state: HUDRenderState, in ctx: CGContext) {
        if state.safeAreaMode == .phoneStandalone {
            drawRightStandaloneBMSPod(state: state, in: ctx)
        }

        let neonCyan = FighterHUDTheme.cgColor(0x00F5FF)
        let neonPink = FighterHUDTheme.cgColor(0xFF2E93)

        // 底部透视赛博地平线网格
        ctx.saveGState()
        ctx.clip(to: CGRect(x: 0, y: 318, width: FighterHUDTheme.baseWidth, height: 162))
        ctx.setStrokeColor(FighterHUDTheme.cgColor(0xFF2E93, alpha: 0.22))
        ctx.setLineWidth(1.0)
        for row in 0..<6 {
            let y = 324 + CGFloat(row * row) * 4.5
            ctx.move(to: CGPoint(x: 0, y: y))
            ctx.addLine(to: CGPoint(x: FighterHUDTheme.baseWidth, y: y))
        }
        for col in -6...6 {
            let topX = 424 + CGFloat(col) * 38
            let botX = 424 + CGFloat(col) * 110
            ctx.move(to: CGPoint(x: topX, y: 320))
            ctx.addLine(to: CGPoint(x: botX, y: 480))
        }
        ctx.strokePath()
        ctx.restoreGState()

        // 顶部霓虹倾斜功率条（24 格）
        let barCount = 24
        let powerFrac = max(0, min(1, abs(CGFloat(state.powerWatts ?? 0)) / max(1000, CGFloat(state.maxPowerWatts.finiteOr(3600)))))
        let litCount = Double(powerFrac * CGFloat(barCount)).safeRoundedInt()
        let startX: CGFloat = 238
        let barW: CGFloat = 11
        let gap: CGFloat = 4.5
        for i in 0..<barCount {
            let x = startX + CGFloat(i) * (barW + gap)
            let h: CGFloat = 14 + CGFloat(i) * 0.7
            let y: CGFloat = 88 - h
            let p = CGMutablePath()
            p.move(to: CGPoint(x: x + 4, y: y))
            p.addLine(to: CGPoint(x: x + barW + 4, y: y))
            p.addLine(to: CGPoint(x: x + barW, y: y + h))
            p.addLine(to: CGPoint(x: x, y: y + h))
            p.closeSubpath()
            let lit = i < litCount
            let color: CGColor = lit
                ? (i >= 18 ? neonPink : neonCyan)
                : FighterHUDTheme.cgColor(0x1E293B, alpha: 0.85)
            ctx.addPath(p)
            ctx.setFillColor(color)
            ctx.fillPath()
        }

        // 中央霓虹双影速度
        let speedStr = "\(max(0, state.speedKmh.safeRoundedInt()))"
        drawText(speedStr, at: CGPoint(x: 428, y: 120), font: FighterHUDTheme.font(.heavyItalicDisplay, size: 138), color: FighterHUDTheme.cgColor(0xFF2E93, alpha: 0.45), alignment: .center, in: ctx)
        drawText(speedStr, at: CGPoint(x: 424, y: 116), font: FighterHUDTheme.font(.heavyItalicDisplay, size: 138), color: FighterHUDTheme.hudWhite, alignment: .center, in: ctx)

        drawText("KM/H  ·  CYBER SPORT", at: CGPoint(x: 424, y: 266), font: FighterHUDTheme.font(.boldItalicUI, size: 15), color: neonCyan, alignment: .center, in: ctx)

        // 中部加速度与功率标签条
        let accelColor = state.longitudinalG < -0.05 ? neonPink : neonCyan
        let powerLabel = state.powerWatts.map { "\($0)W" } ?? "--W"
        drawText(String(format: "G %.2f  |  %@", state.longitudinalG, powerLabel), at: CGPoint(x: 424, y: 296), font: FighterHUDTheme.font(.boldDisplay, size: 18), color: accelColor, alignment: .center, in: ctx)

        drawExtendedFooterStrip(state: state, accent: neonPink, in: ctx)
    }

    // MARK: - 3. 超维引擎 (HYPERDRIVE)

    func drawHyperdriveTheme(state: HUDRenderState, in ctx: CGContext) {
        if state.safeAreaMode == .phoneStandalone {
            drawRightStandaloneBMSPod(state: state, in: ctx)
        }

        let center = CGPoint(x: 424, y: 226)
        let violet = FighterHUDTheme.cgColor(0xA855F7)
        let cyan = FighterHUDTheme.cgColor(0x38BDF8)
        let speedNorm = max(0.08, min(1.0, CGFloat(state.speedKmh) / 90.0))

        // 超空间星轨射线
        ctx.saveGState()
        let rayCount = 28
        for i in 0..<rayCount {
            let angle = CGFloat(i) * (2 * .pi / CGFloat(rayCount)) + CGFloat(state.animationTime * 0.15)
            let innerR: CGFloat = 118 + CGFloat((i * 19) % 40)
            let length: CGFloat = (36 + CGFloat((i * 13) % 55)) * speedNorm
            let p1 = CGPoint(x: center.x + cos(angle) * innerR, y: center.y + sin(angle) * innerR)
            let p2 = CGPoint(x: center.x + cos(angle) * (innerR + length), y: center.y + sin(angle) * (innerR + length))
            ctx.setStrokeColor(i % 2 == 0 ? FighterHUDTheme.cgColor(0xA855F7, alpha: 0.35) : FighterHUDTheme.cgColor(0x38BDF8, alpha: 0.30))
            ctx.setLineWidth(i % 3 == 0 ? 2.0 : 1.1)
            ctx.move(to: p1)
            ctx.addLine(to: p2)
            ctx.strokePath()
        }

        // 六边形反应堆核心外框
        let hexR: CGFloat = 126
        let hexPath = CGMutablePath()
        for i in 0..<6 {
            let a = CGFloat(i) * (.pi / 3) - .pi / 6
            let pt = CGPoint(x: center.x + cos(a) * hexR, y: center.y + sin(a) * hexR)
            if i == 0 { hexPath.move(to: pt) } else { hexPath.addLine(to: pt) }
        }
        hexPath.closeSubpath()
        ctx.addPath(hexPath)
        ctx.setStrokeColor(FighterHUDTheme.cgColor(0xA855F7, alpha: 0.22))
        ctx.setLineWidth(6.5)
        ctx.strokePath()
        ctx.addPath(hexPath)
        ctx.setStrokeColor(FighterHUDTheme.cgColor(0xA855F7, alpha: 0.72))
        ctx.setLineWidth(2.4)
        ctx.strokePath()

        // 双对称等离子能量弧
        let powerFrac = max(0.02, min(1.0, abs(CGFloat(state.powerWatts ?? 0)) / max(1000, CGFloat(state.maxPowerWatts.finiteOr(3600)))))
        let arcR: CGFloat = 148
        ctx.beginPath()
        ctx.addArc(center: center, radius: arcR, startAngle: .pi * 0.72, endAngle: .pi * (0.72 + 0.56 * powerFrac), clockwise: false)
        ctx.setStrokeColor(cyan)
        ctx.setLineWidth(6)
        ctx.setLineCap(.round)
        ctx.strokePath()

        ctx.beginPath()
        ctx.addArc(center: center, radius: arcR, startAngle: .pi * 0.28, endAngle: .pi * (0.28 - 0.56 * powerFrac), clockwise: true)
        ctx.setStrokeColor(violet)
        ctx.setLineWidth(6)
        ctx.setLineCap(.round)
        ctx.strokePath()
        ctx.restoreGState()

        drawText("HYPERDRIVE", at: CGPoint(x: center.x, y: center.y - 76), font: FighterHUDTheme.font(.boldDisplay, size: 12), color: violet, alignment: .center, in: ctx)
        drawText("\(max(0, state.speedKmh.safeRoundedInt()))", at: CGPoint(x: center.x, y: center.y - 54), font: FighterHUDTheme.font(.heavyItalicDisplay, size: 108), color: state.isRedline ? FighterHUDTheme.hudCrimson : FighterHUDTheme.hudWhite, alignment: .center, in: ctx)
        drawText("KM/H", at: CGPoint(x: center.x, y: center.y + 62), font: FighterHUDTheme.font(.boldDisplay, size: 14), color: cyan, alignment: .center, in: ctx)

        drawExtendedFooterStrip(state: state, accent: violet, in: ctx)
    }

    // MARK: - 4. 月球 (MOON)

    func drawMoonTheme(state: HUDRenderState, in ctx: CGContext) {
        if state.safeAreaMode == .phoneStandalone {
            drawRightStandaloneBMSPod(state: state, in: ctx)
        }

        let center = CGPoint(x: 424, y: 222)
        let moonR: CGFloat = 128
        let silver = FighterHUDTheme.cgColor(0xE2E8F0)

        // 月晕柔光
        ctx.saveGState()
        let halo = [FighterHUDTheme.cgColor(0xCBD5E1, alpha: 0.20), FighterHUDTheme.cgColor(0x000000, alpha: 0.0)] as CFArray
        if let g = CGGradient(colorsSpace: colorSpace, colors: halo, locations: [0, 1]) {
            ctx.drawRadialGradient(g, startCenter: center, startRadius: moonR * 0.6, endCenter: center, endRadius: moonR + 48, options: [])
        }

        // 月球表面暗调球体与环形山纹理
        ctx.setFillColor(FighterHUDTheme.cgColor(0x111827, alpha: 0.92))
        ctx.fillEllipse(in: CGRect(x: center.x - moonR, y: center.y - moonR, width: moonR * 2, height: moonR * 2))
        ctx.setStrokeColor(FighterHUDTheme.cgColor(0xE2E8F0, alpha: 0.45))
        ctx.setLineWidth(1.6)
        ctx.strokeEllipse(in: CGRect(x: center.x - moonR, y: center.y - moonR, width: moonR * 2, height: moonR * 2))

        // 低调环形山暗斑
        let craters: [(CGFloat, CGFloat, CGFloat)] = [(-56, -42, 22), (48, -50, 16), (-64, 34, 18), (58, 40, 26), (12, -74, 12)]
        ctx.setFillColor(FighterHUDTheme.cgColor(0x1E293B, alpha: 0.55))
        for (dx, dy, cr) in craters {
            ctx.fillEllipse(in: CGRect(x: center.x + dx - cr, y: center.y + dy - cr, width: cr * 2, height: cr * 2))
        }

        // 绕月速度轨道弧
        let speedFrac = max(0.01, min(1.0, CGFloat(state.speedKmh) / max(60, CGFloat(state.maxSpeedScale.rawValue))))
        let orbitR = moonR + 18
        ctx.setStrokeColor(FighterHUDTheme.cgColor(0x334155, alpha: 0.55))
        ctx.setLineWidth(2.0)
        ctx.strokeEllipse(in: CGRect(x: center.x - orbitR, y: center.y - orbitR, width: orbitR * 2, height: orbitR * 2))

        let startA: CGFloat = -.pi / 2
        let endA = startA + 2 * .pi * speedFrac
        ctx.beginPath()
        ctx.addArc(center: center, radius: orbitR, startAngle: startA, endAngle: endA, clockwise: false)
        ctx.setStrokeColor(silver)
        ctx.setLineWidth(4.0)
        ctx.setLineCap(.round)
        ctx.strokePath()

        // 轨道卫星亮点
        let satPt = CGPoint(x: center.x + cos(endA) * orbitR, y: center.y + sin(endA) * orbitR)
        ctx.setFillColor(silver.copy(alpha: 0.30) ?? silver)
        ctx.fillEllipse(in: CGRect(x: satPt.x - 7.5, y: satPt.y - 7.5, width: 15, height: 15))
        ctx.setFillColor(FighterHUDTheme.hudWhite)
        ctx.fillEllipse(in: CGRect(x: satPt.x - 4.5, y: satPt.y - 4.5, width: 9, height: 9))
        ctx.restoreGState()

        drawText("LUNAR", at: CGPoint(x: center.x, y: center.y - 72), font: FighterHUDTheme.font(.mediumUI, size: 12), color: FighterHUDTheme.cgColor(0x94A3B8), alignment: .center, in: ctx)
        drawText("\(max(0, state.speedKmh.safeRoundedInt()))", at: CGPoint(x: center.x, y: center.y - 52), font: FighterHUDTheme.font(.boldDisplay, size: 102), color: FighterHUDTheme.hudWhite, alignment: .center, in: ctx)
        drawText("KM/H", at: CGPoint(x: center.x, y: center.y + 56), font: FighterHUDTheme.font(.mediumUI, size: 13), color: silver, alignment: .center, in: ctx)

        drawExtendedFooterStrip(state: state, accent: silver, in: ctx)
    }

    // MARK: - 5. 光点 (LIGHT DOTS)

    func drawLightDotsTheme(state: HUDRenderState, in ctx: CGContext) {
        if state.safeAreaMode == .phoneStandalone {
            drawRightStandaloneBMSPod(state: state, in: ctx)
        }

        let dotAmber = FighterHUDTheme.cgColor(0xFBBF24)
        let dotEmerald = FighterHUDTheme.cgColor(0x34D399)
        let dotOff = FighterHUDTheme.cgColor(0x1E293B, alpha: 0.75)

        // 顶部点阵能量矩阵（30 列 × 4 行）
        let cols = 30
        let rows = 4
        let speedFrac = max(0, min(1, CGFloat(state.speedKmh.finiteOr(0)) / max(60, CGFloat(state.maxSpeedScale.rawValue))))
        let litCols = Double(speedFrac * CGFloat(cols)).safeRoundedInt()
        let matrixX: CGFloat = 238
        let matrixY: CGFloat = 62
        let spacing: CGFloat = 12.2

        for c in 0..<cols {
            let isLit = c < litCols
            let color: CGColor = !isLit ? dotOff : (c >= 24 ? FighterHUDTheme.hudCrimson : (c >= 16 ? dotAmber : dotEmerald))
            ctx.setFillColor(color)
            for r in 0..<rows {
                let cx = matrixX + CGFloat(c) * spacing
                let cy = matrixY + CGFloat(r) * 10
                ctx.fillEllipse(in: CGRect(x: cx - 3.2, y: cy - 3.2, width: 6.4, height: 6.4))
            }
        }

        // 中央点阵感速度大字
        drawText("\(max(0, state.speedKmh.safeRoundedInt()))", at: CGPoint(x: 424, y: 122), font: FighterHUDTheme.font(.boldDisplay, size: 136), color: state.isRedline ? FighterHUDTheme.hudCrimson : dotAmber, alignment: .center, in: ctx)
        drawText("KM/H  ·  LIGHT DOTS", at: CGPoint(x: 424, y: 268), font: FighterHUDTheme.font(.boldDisplay, size: 14), color: dotEmerald, alignment: .center, in: ctx)

        // 底部点阵功率均衡器（20 列）
        let powerFrac = max(0, min(1, abs(CGFloat(state.powerWatts ?? 0)) / max(1000, CGFloat(state.maxPowerWatts.finiteOr(3600)))))
        let pLit = Double(powerFrac * 20).safeRoundedInt()
        let eqX: CGFloat = 264
        let eqY: CGFloat = 310
        for i in 0..<20 {
            let color = i < pLit ? (i >= 15 ? FighterHUDTheme.hudCrimson : dotAmber) : dotOff
            ctx.setFillColor(color)
            ctx.fillEllipse(in: CGRect(x: eqX + CGFloat(i) * 16, y: eqY, width: 9, height: 9))
        }

        drawExtendedFooterStrip(state: state, accent: dotAmber, in: ctx)
    }

    // MARK: - 6. 掌上街机 (POCKET ARCADE)

    func drawPocketArcadeTheme(state: HUDRenderState, in ctx: CGContext) {
        if state.safeAreaMode == .phoneStandalone {
            drawRightStandaloneBMSPod(state: state, in: ctx)
        }

        let gbGreen = FighterHUDTheme.cgColor(0x4ADE80)
        let gbDark = FighterHUDTheme.cgColor(0x0B2418)
        let accentPink = FighterHUDTheme.cgColor(0xF43F5E)

        // 掌机屏幕内框（位于安全区中央）
        let screenRect = CGRect(x: 238, y: 66, width: 372, height: 274)
        ctx.saveGState()
        let framePath = CGPath(roundedRect: screenRect, cornerWidth: 16, cornerHeight: 16, transform: nil)
        ctx.addPath(framePath)
        ctx.setFillColor(gbDark)
        ctx.fillPath()
        ctx.addPath(framePath)
        ctx.setStrokeColor(gbGreen)
        ctx.setLineWidth(3.0)
        ctx.strokePath()
        ctx.restoreGState()

        // 掌机顶条
        drawText("POCKET-HUD  LV.\(max(1, (state.speedKmh.finiteOr(0) / 10.0).safeRoundedInt(.down)))", at: CGPoint(x: screenRect.minX + 16, y: screenRect.minY + 12), font: FighterHUDTheme.font(.boldDisplay, size: 12), color: gbGreen, alignment: .left, in: ctx)
        let socStr = state.socPercent.map { "BAT \($0)%" } ?? "BAT --"
        drawText(socStr, at: CGPoint(x: screenRect.maxX - 16, y: screenRect.minY + 12), font: FighterHUDTheme.font(.boldDisplay, size: 12), color: gbGreen, alignment: .right, in: ctx)

        // 复古像素风格速度
        drawText("\(max(0, state.speedKmh.safeRoundedInt()))", at: CGPoint(x: screenRect.midX, y: screenRect.minY + 42), font: FighterHUDTheme.font(.boldDisplay, size: 124), color: gbGreen, alignment: .center, in: ctx)
        drawText("KM/H", at: CGPoint(x: screenRect.midX, y: screenRect.minY + 178), font: FighterHUDTheme.font(.boldDisplay, size: 15), color: FighterHUDTheme.cgColor(0x86EFAC), alignment: .center, in: ctx)

        // 掌机底部 HP/PWR 格条
        let segs = 14
        let powerFrac = max(0, min(1, abs(CGFloat(state.powerWatts ?? 0)) / max(1000, CGFloat(state.maxPowerWatts.finiteOr(3600)))))
        let lit = Double(powerFrac * CGFloat(segs)).safeRoundedInt()
        drawText("PWR", at: CGPoint(x: screenRect.minX + 18, y: screenRect.maxY - 40), font: FighterHUDTheme.font(.boldDisplay, size: 13), color: gbGreen, alignment: .left, in: ctx)
        for i in 0..<segs {
            let bx = screenRect.minX + 64 + CGFloat(i) * 20
            ctx.setFillColor(i < lit ? (i >= 11 ? accentPink : gbGreen) : FighterHUDTheme.cgColor(0x14532D))
            ctx.fill(CGRect(x: bx, y: screenRect.maxY - 38, width: 14, height: 16))
        }

        // 右下 A/B 按键装饰（严格在九号右上禁区 y >= 280 以下）
        ctx.setFillColor(accentPink)
        ctx.fillEllipse(in: CGRect(x: 690, y: 318, width: 34, height: 34))
        ctx.fillEllipse(in: CGRect(x: 744, y: 292, width: 34, height: 34))
        drawText("B", at: CGPoint(x: 707, y: 325), font: FighterHUDTheme.font(.boldDisplay, size: 16), color: FighterHUDTheme.hudWhite, alignment: .center, in: ctx)
        drawText("A", at: CGPoint(x: 761, y: 299), font: FighterHUDTheme.font(.boldDisplay, size: 16), color: FighterHUDTheme.hudWhite, alignment: .center, in: ctx)

        drawExtendedFooterStrip(state: state, accent: gbGreen, in: ctx)
    }

    // MARK: - 7. 投币乐园 (COIN-OP)

    func drawCoinOpTheme(state: HUDRenderState, in ctx: CGContext) {
        if state.safeAreaMode == .phoneStandalone {
            drawRightStandaloneBMSPod(state: state, in: ctx)
        }

        let gold = FighterHUDTheme.cgColor(0xFACC15)
        let arcadeRed = FighterHUDTheme.cgColor(0xFF3366)
        let arcadeBlue = FighterHUDTheme.cgColor(0x38BDF8)

        // 街机顶灯招牌
        let marqueeRect = CGRect(x: 244, y: 54, width: 360, height: 32)
        ctx.addPath(CGPath(roundedRect: marqueeRect, cornerWidth: 8, cornerHeight: 8, transform: nil))
        ctx.setFillColor(FighterHUDTheme.cgColor(0x1E1B4B, alpha: 0.9))
        ctx.fillPath()
        ctx.addPath(CGPath(roundedRect: marqueeRect, cornerWidth: 8, cornerHeight: 8, transform: nil))
        ctx.setStrokeColor(gold)
        ctx.setLineWidth(2.0)
        ctx.strokePath()
        drawText(String(format: "HI-SCORE %.0f KM/H   ·   1P", state.maxSpeedKmh), at: CGPoint(x: marqueeRect.midX, y: marqueeRect.minY + 7), font: FighterHUDTheme.font(.boldDisplay, size: 14), color: gold, alignment: .center, in: ctx)

        // 街机彩虹段速条（18 格）
        let rainbowHex: [UInt32] = [0x22C55E, 0x22C55E, 0x22C55E, 0x22C55E, 0x38BDF8, 0x38BDF8, 0x38BDF8, 0x38BDF8, 0xFACC15, 0xFACC15, 0xFACC15, 0xFACC15, 0xFB923C, 0xFB923C, 0xFB923C, 0xFF3366, 0xFF3366, 0xFF3366]
        let speedFrac = max(0, min(1, CGFloat(state.speedKmh.finiteOr(0)) / max(60, CGFloat(state.maxSpeedScale.rawValue))))
        let lit = Double(speedFrac * CGFloat(rainbowHex.count)).safeRoundedInt()
        for (i, hex) in rainbowHex.enumerated() {
            let bx = 244 + CGFloat(i) * 20.2
            ctx.setFillColor(i < lit ? FighterHUDTheme.cgColor(hex) : FighterHUDTheme.cgColor(0x1E293B))
            ctx.fill(CGRect(x: bx, y: 100, width: 15, height: 18))
        }

        // 中心大字速度（零模糊硬投影）
        let coinSpeed = "\(max(0, state.speedKmh.safeRoundedInt()))"
        drawText(coinSpeed, at: CGPoint(x: 428, y: 136), font: FighterHUDTheme.font(.heavyItalicDisplay, size: 134), color: arcadeRed, alignment: .center, in: ctx)
        drawText(coinSpeed, at: CGPoint(x: 424, y: 132), font: FighterHUDTheme.font(.heavyItalicDisplay, size: 134), color: gold, alignment: .center, in: ctx)

        drawText("KM/H  ·  COIN-OP TURBO", at: CGPoint(x: 424, y: 278), font: FighterHUDTheme.font(.boldDisplay, size: 15), color: arcadeBlue, alignment: .center, in: ctx)

        drawExtendedFooterStrip(state: state, accent: gold, in: ctx)
    }

    // MARK: - 8. 风线 (WINDLINE)

    func drawWindlineTheme(state: HUDRenderState, in ctx: CGContext) {
        if state.safeAreaMode == .phoneStandalone {
            drawRightStandaloneBMSPod(state: state, in: ctx)
        }

        let teal = FighterHUDTheme.cgColor(0x2DD4BF)
        let ice = FighterHUDTheme.cgColor(0xE0F2FE)
        let speedFactor = max(0.15, min(1.0, CGFloat(state.speedKmh) / 80.0))

        // 空气动力学流线（绕中央车速区平滑分流，避让顶部与右上安全区）
        ctx.saveGState()
        let lines = 7
        for i in 0..<lines {
            let offset = CGFloat(i - 3) * 26
            let baseY = 224 + offset
            let deflect = (offset >= 0 ? 1 : -1) * (28 + abs(offset) * 0.35) * speedFactor
            let phase = CGFloat(sin(state.animationTime * (2.5 + Double(i) * 0.3))) * 6
            let path = CGMutablePath()
            path.move(to: CGPoint(x: 20, y: baseY))
            path.addCurve(
                to: CGPoint(x: 424, y: baseY + deflect + phase),
                control1: CGPoint(x: 190, y: baseY),
                control2: CGPoint(x: 290, y: baseY + deflect)
            )
            path.addCurve(
                to: CGPoint(x: 828, y: baseY),
                control1: CGPoint(x: 560, y: baseY + deflect),
                control2: CGPoint(x: 680, y: baseY)
            )
            ctx.addPath(path)
            ctx.setStrokeColor(i == 3 ? FighterHUDTheme.cgColor(0x2DD4BF, alpha: 0.48) : FighterHUDTheme.cgColor(0x2DD4BF, alpha: 0.22))
            ctx.setLineWidth(i == 3 ? 2.4 : 1.3)
            ctx.strokePath()
        }
        ctx.restoreGState()

        drawText("WINDLINE AERO", at: CGPoint(x: 424, y: 92), font: FighterHUDTheme.font(.semiboldUI, size: 12), color: teal, alignment: .center, in: ctx)
        drawText("\(max(0, state.speedKmh.safeRoundedInt()))", at: CGPoint(x: 424, y: 124), font: FighterHUDTheme.font(.heavyItalicDisplay, size: 132), color: state.isRedline ? FighterHUDTheme.hudCrimson : ice, alignment: .center, in: ctx)
        drawText("KM/H", at: CGPoint(x: 424, y: 266), font: FighterHUDTheme.font(.boldDisplay, size: 15), color: teal, alignment: .center, in: ctx)

        // 水平极简功率风刃条
        let barW: CGFloat = 340
        let barRect = CGRect(x: 424 - barW / 2, y: 304, width: barW, height: 6)
        ctx.setFillColor(FighterHUDTheme.cgColor(0x1E293B))
        ctx.fill(barRect)
        let pFrac = max(0, min(1, abs(CGFloat(state.powerWatts ?? 0)) / max(1000, CGFloat(state.maxPowerWatts))))
        ctx.setFillColor((state.powerWatts ?? 0) < -20 ? FighterHUDTheme.hudEmerald : teal)
        ctx.fill(CGRect(x: barRect.minX, y: barRect.minY, width: barW * pFrac, height: barRect.height))

        drawExtendedFooterStrip(state: state, accent: teal, in: ctx)
    }

    // MARK: - 9. 轨道哨站 (ORBITAL POST)

    func drawOrbitalPostTheme(state: HUDRenderState, in ctx: CGContext) {
        if state.safeAreaMode == .phoneStandalone {
            drawRightStandaloneBMSPod(state: state, in: ctx)
        }

        let center = CGPoint(x: 424, y: 222)
        let amber = FighterHUDTheme.cgColor(0xFB923C)
        let iceBlue = FighterHUDTheme.cgColor(0x7DD3FC)

        // 轨道准星同心环
        ctx.saveGState()
        for (r, dash) in [(CGFloat(154), [CGFloat(8), CGFloat(6)]), (CGFloat(126), [CGFloat(3), CGFloat(5)])] {
            ctx.setStrokeColor(FighterHUDTheme.cgColor(0x7DD3FC, alpha: 0.30))
            ctx.setLineWidth(1.4)
            ctx.setLineDash(phase: CGFloat(state.animationTime * 8), lengths: dash)
            ctx.strokeEllipse(in: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))
        }
        ctx.setLineDash(phase: 0, lengths: [])

        // 十字标尺短线
        ctx.setStrokeColor(FighterHUDTheme.cgColor(0xFB923C, alpha: 0.65))
        ctx.setLineWidth(1.8)
        for angle in [CGFloat(0), .pi / 2, .pi, 3 * .pi / 2] {
            let p1 = CGPoint(x: center.x + cos(angle) * 132, y: center.y + sin(angle) * 132)
            let p2 = CGPoint(x: center.x + cos(angle) * 164, y: center.y + sin(angle) * 164)
            ctx.move(to: p1); ctx.addLine(to: p2)
        }
        ctx.strokePath()

        // 航向方位角标
        drawText("HDG \(state.compassCardinal) \(state.normalizedHeadingInt)°", at: CGPoint(x: center.x, y: 54), font: FighterHUDTheme.font(.boldDisplay, size: 12), color: iceBlue, alignment: .center, in: ctx)
        ctx.restoreGState()

        drawText("ORBITAL POST", at: CGPoint(x: center.x, y: center.y - 76), font: FighterHUDTheme.font(.boldDisplay, size: 11.5), color: amber, alignment: .center, in: ctx)
        drawText("\(max(0, state.speedKmh.safeRoundedInt()))", at: CGPoint(x: center.x, y: center.y - 54), font: FighterHUDTheme.font(.boldDisplay, size: 108), color: FighterHUDTheme.hudWhite, alignment: .center, in: ctx)
        drawText("KM/H", at: CGPoint(x: center.x, y: center.y + 60), font: FighterHUDTheme.font(.boldDisplay, size: 14), color: iceBlue, alignment: .center, in: ctx)

        drawExtendedFooterStrip(state: state, accent: amber, in: ctx)
    }

    // MARK: - Shared Extended Footer Strip (All 9 Themes, 100% Safe-Area Compliant)

    private func drawExtendedFooterStrip(state: HUDRenderState, accent: CGColor, in ctx: CGContext) {
        let yBase: CGFloat = 394
        ctx.saveGState()
        ctx.setFillColor(FighterHUDTheme.cgColor(0xFFFFFF, alpha: 0.08))
        ctx.fill(CGRect(x: 24, y: yBase - 8, width: 800, height: 1.0))
        ctx.restoreGState()

        let isRegen = (state.powerWatts ?? 0) < -20
        let powerStr = state.powerWatts.map { "\($0)W" } ?? "--W"
        let powerTitle = isRegen ? "动能回收" : "实时功率"
        let socStr = state.socPercent.map { "\($0)%" } ?? "--%"
        let voltStr = state.voltageVolts.map { String(format: "%.1fV", $0) } ?? "--V"
        let tripStr = String(format: "%.1f km", state.tripDistanceKm)
        let maxStr = String(format: "%.0f km/h", state.maxSpeedKmh)
        let timeStr = Self.formatHHMM(state.timestamp)

        let items: [(String, String, CGFloat, Bool)] = [
            (powerTitle, powerStr, 92, true),
            ("电池电量", "\(socStr) · \(voltStr)", 256, false),
            ("本次里程", tripStr, 424, false),
            ("极速记录", maxStr, 592, false),
            ("当前时间", timeStr, 756, false)
        ]

        for (label, value, cx, isPower) in items {
            let valueColor: CGColor = isPower ? (isRegen ? FighterHUDTheme.hudEmerald : accent) : FighterHUDTheme.hudWhite
            drawText(label, at: CGPoint(x: cx, y: yBase + 2), font: FighterHUDTheme.font(.mediumUI, size: 11), color: isPower && isRegen ? FighterHUDTheme.hudEmerald : FighterHUDTheme.hudLabelGray, alignment: .center, in: ctx)
            drawText(value, at: CGPoint(x: cx, y: yBase + 20), font: FighterHUDTheme.font(.boldDisplay, size: 18), color: valueColor, alignment: .center, in: ctx)
        }
    }
}
