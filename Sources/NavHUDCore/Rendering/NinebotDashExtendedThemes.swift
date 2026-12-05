import CoreGraphics
import CoreText
import Foundation

/// 7 套进阶性能/科幻/复古主题（统一响应式规范重写）：
/// 9.  `warpTunnel`（曲速穿梭）
/// 10. `bladeSport`（锋线竞速）
/// 11. `apexDial`（钛曜巨盘）
/// 12. `cyberSport`（运动霓虹）
/// 13. `hyperdrive`（超维引擎）
/// 14. `interstellarWarp`（星际光速）
/// 15. `classicTwinDial`（复古双盘）
extension FighterHUDRenderer {

    // MARK: - 9. Warp Tunnel (曲速穿梭 · 3D 透视八角星门 + 48 道星流 + 双向等离子推进带)

    private func warpHeatColor(_ t: CGFloat, alpha: CGFloat = 1.0) -> CGColor {
        let x = max(0, min(1, t))
        if x < 0.48 {
            return FighterHUDTheme.lerpColor((0.0, 0.92, 1.0), (0.13, 0.53, 1.0), t: x / 0.48, alpha: alpha)
        } else if x < 0.74 {
            return FighterHUDTheme.lerpColor((0.13, 0.53, 1.0), (0.54, 0.32, 1.0), t: (x - 0.48) / 0.26, alpha: alpha)
        } else if x < 0.89 {
            return FighterHUDTheme.lerpColor((0.54, 0.32, 1.0), (1.0, 0.17, 0.38), t: (x - 0.74) / 0.15, alpha: alpha)
        } else {
            return FighterHUDTheme.lerpColor((1.0, 0.17, 0.38), (1.0, 0.76, 0.29), t: (x - 0.89) / 0.11 * 0.55, alpha: alpha)
        }
    }

    private func warpHashUnit(_ idx: Int, _ salt: Int) -> CGFloat {
        var n = UInt64(bitPattern: Int64(idx &* 374761393 &+ salt &* 668265263))
        n = (n ^ (n >> 13)) &* 1274126177
        n = n ^ (n >> 16)
        return CGFloat(n & 0xFFFF) / 65535.0
    }

    func drawWarpTunnelTheme(state: HUDRenderState, in ctx: CGContext) {
        let palette = FighterHUDTheme.palette(for: state)
        let isLight = !palette.isDark
        let stage = HUDResponsiveStage.resolve(for: state)
        let heroX = stage.heroCenterX
        let coreY: CGFloat = 178
        let speedFrac = CGFloat(min(1.0, max(0.0, state.speedKmh.finiteOr(0) / Double(state.maxSpeedScale.rawValue))))
        let pInfo = formattedPowerReadout(state)
        let outFrac: CGFloat = pInfo.isRegen ? 0 : pInfo.fraction
        let regFrac: CGFloat = pInfo.isRegen ? pInfo.fraction : 0
        let outScale = effectiveOutputScaleWatts(state)
        let regScale = effectiveRegenScaleWatts(state)
        let peakFrac = CGFloat(min(1.0, max(0.0, Double(state.peakPowerWatts) / outScale)))

        let surge = min(1.0, max(0.0, speedFrac * 0.72 + outFrac * 0.42 - regFrac * 0.22))
        let redHeat = max(max(0, (speedFrac - 0.76) / 0.24), max(0, (outFrac - 0.72) / 0.28))
        let anim = state.animationTime.finiteOr(0)
        let rate = 0.28 + Double(speedFrac) * 1.85 + Double(outFrac) * 0.85
        let warpPhase = CGFloat((anim * rate).truncatingRemainder(dividingBy: 1.0))
        let starPhase = CGFloat((anim * rate * 1.55 + 0.27).truncatingRemainder(dividingBy: 1.0))
        let railPulse = CGFloat((anim * rate * 1.30 + 0.51).truncatingRemainder(dividingBy: 1.0))

        let accent = pInfo.isRegen
            ? FighterHUDTheme.cgColor(isLight ? 0x059669 : 0x1AF0B0)
            : (isLight ? (redHeat > 0.25 ? FighterHUDTheme.cgColor(0xDC2626) : FighterHUDTheme.cgColor(0x2563EB)) : warpHeatColor(min(1.0, surge * 0.62 + redHeat * 0.46)))
        let farAccent = pInfo.isRegen
            ? FighterHUDTheme.cgColor(0x10B981)
            : (redHeat > 0.15 ? FighterHUDTheme.cgColor(isLight ? 0xE11D48 : 0xFF2C60) : FighterHUDTheme.cgColor(isLight ? 0x7C3AED : 0x6B4EFF))

        // 1. 全屏底色（深色深空 / 白色冰蓝星廊）+ 消失点径向辉光
        ctx.saveGState()
        let fullRect = CGRect(x: 0, y: 0, width: FighterHUDTheme.baseWidth, height: FighterHUDTheme.baseHeight)
        let bgColors: CFArray = isLight
            ? [FighterHUDTheme.cgColor(0xF2F5FA), FighterHUDTheme.cgColor(0xE3ECF8), FighterHUDTheme.cgColor(0xEDF3FA)] as CFArray
            : [FighterHUDTheme.cgColor(0x02050E), FighterHUDTheme.cgColor(0x040D1E), FighterHUDTheme.cgColor(0x030814)] as CFArray
        if let bgGrad = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0.0, 0.42, 1.0]) {
            ctx.drawLinearGradient(bgGrad, start: CGPoint(x: 424, y: 0), end: CGPoint(x: 424, y: 480), options: [])
        }

        let vp = CGPoint(x: heroX, y: coreY + 6)
        let nebulaAlpha = isLight
            ? min(0.28, 0.14 + 0.10 * surge + 0.08 * redHeat)
            : min(0.58, 0.24 + 0.24 * surge + 0.14 * redHeat)
        if let nebGrad = CGGradient(
            colorsSpace: colorSpace,
            colors: [
                accent.copy(alpha: nebulaAlpha) ?? accent,
                farAccent.copy(alpha: nebulaAlpha * 0.48) ?? farAccent,
                FighterHUDTheme.cgColor(isLight ? 0xF2F5FA : 0x020612, alpha: 0.0)
            ] as CFArray,
            locations: [0.0, 0.44, 1.0]
        ) {
            ctx.drawRadialGradient(nebGrad, startCenter: vp, startRadius: 6, endCenter: vp, endRadius: 460, options: [])
        }

        // 2. 12 条 3D 透视走廊导轨 + 底部跑道脉冲光束
        let baseRx: CGFloat = 382
        let baseRy: CGFloat = 250
        let railXs: [CGFloat] = [-0.48, 0.48, 1.0, 1.0, 0.48, -0.48, -1.0, -1.0, -1.0, 1.0, -0.20, 0.20]
        let railYs: [CGFloat] = [-1.0, -1.0, -0.44, 0.44, 1.0, 1.0, 0.44, -0.44, 0.0, 0.0, 1.0, 1.0]
        let farS: CGFloat = 0.16, midS: CGFloat = 0.56, nearS: CGFloat = 1.72

        for idx in 0..<railXs.count {
            let rx = railXs[idx] * baseRx
            let ry = railYs[idx] * baseRy
            let isFloor = (idx == 4 || idx == 5 || idx == 10 || idx == 11)
            let baseAlpha: CGFloat = isFloor ? (0.38 + 0.28 * surge) : (0.24 + 0.20 * surge)
            let railCol = isFloor ? accent : farAccent

            ctx.setStrokeColor(railCol.copy(alpha: baseAlpha * 0.48) ?? railCol)
            ctx.setLineWidth(isFloor ? 1.8 : 1.5)
            ctx.move(to: CGPoint(x: vp.x + rx * farS, y: vp.y + ry * farS))
            ctx.addLine(to: CGPoint(x: vp.x + rx * midS, y: vp.y + ry * midS))
            ctx.strokePath()

            ctx.setStrokeColor(railCol.copy(alpha: baseAlpha) ?? railCol)
            ctx.setLineWidth(isFloor ? 2.4 : 1.7)
            ctx.move(to: CGPoint(x: vp.x + rx * midS, y: vp.y + ry * midS))
            ctx.addLine(to: CGPoint(x: vp.x + rx * nearS, y: vp.y + ry * nearS))
            ctx.strokePath()

            if isFloor {
                ctx.setLineCap(.round)
                for pIdx in 0..<3 {
                    let pu = (CGFloat(pIdx) / 3.0 + railPulse + (idx >= 10 ? 0.16 : 0.0)).truncatingRemainder(dividingBy: 1.0)
                    let sA = 0.17 * exp(pu * 2.15)
                    let sB = sA * (1.16 + 0.20 * surge)
                    let pa = min(1.0, pu / 0.18) * min(1.0, (1.0 - pu) / 0.15) * (0.48 + 0.48 * surge)
                    ctx.setStrokeColor(FighterHUDTheme.cgColor(isLight ? 0x2563EB : 0xE0FCFF, alpha: pa))
                    ctx.setLineWidth(2.2 + 2.2 * pu)
                    ctx.move(to: CGPoint(x: vp.x + rx * sA, y: vp.y + ry * sA))
                    ctx.addLine(to: CGPoint(x: vp.x + rx * sB, y: vp.y + ry * sB))
                    ctx.strokePath()
                }
            }
        }

        // 3. 9 层指数透视切角八角星门（真正 3D 纵深感）
        let gateCount = 9
        for g in 0..<gateCount {
            let u = (CGFloat(g) / CGFloat(gateCount) + warpPhase).truncatingRemainder(dividingBy: 1.0)
            let sc = 0.14 * exp(u * 2.34)
            let grx = baseRx * sc
            let gry = baseRy * sc
            let vis = min(1.0, u / 0.20) * min(1.0, (1.0 - u) / 0.14)
            if vis > 0.01 {
                let chX = grx * 0.48
                let chY = gry * 0.44
                let gatePath = CGMutablePath()
                gatePath.move(to: CGPoint(x: vp.x - chX, y: vp.y - gry))
                gatePath.addLine(to: CGPoint(x: vp.x + chX, y: vp.y - gry))
                gatePath.addLine(to: CGPoint(x: vp.x + grx, y: vp.y - chY))
                gatePath.addLine(to: CGPoint(x: vp.x + grx, y: vp.y + chY))
                gatePath.addLine(to: CGPoint(x: vp.x + chX, y: vp.y + gry))
                gatePath.addLine(to: CGPoint(x: vp.x - chX, y: vp.y + gry))
                gatePath.addLine(to: CGPoint(x: vp.x - grx, y: vp.y + chY))
                gatePath.addLine(to: CGPoint(x: vp.x - grx, y: vp.y - chY))
                gatePath.closeSubpath()

                let ringAlpha = min(isLight ? 0.72 : 0.95, vis * (0.30 + 0.54 * u) * (0.76 + 0.34 * surge))
                let gateCol = u < 0.45 ? farAccent : accent
                ctx.addPath(gatePath)
                ctx.setStrokeColor(gateCol.copy(alpha: ringAlpha) ?? gateCol)
                ctx.setLineWidth(1.5 + 2.0 * u)
                ctx.strokePath()
            }
        }

        // 4. 48 道随速拉长曲速星流光束
        ctx.setLineCap(.round)
        for i in 0..<48 {
            let theta = warpHashUnit(i, 17) * .pi * 2.0
            let laneSpeed = 0.68 + 0.64 * warpHashUnit(i, 29)
            let u = (warpHashUnit(i, 43) + starPhase * laneSpeed).truncatingRemainder(dividingBy: 1.0)
            let dx = cos(theta) * 1.50
            let dy = sin(theta) * 0.94
            let r0 = 38.0 * exp(u * 2.52)
            let streakLen = (6.0 + 16.0 * u) + (28.0 + 112.0 * u) * surge * laneSpeed
            let starAlpha = min(isLight ? 0.68 : 0.96, max(0, (u - 0.08) / 0.22) * min(1.0, (1.0 - u) / 0.10) * (0.38 + 0.58 * u) * (0.66 + 0.42 * surge))
            if starAlpha > 0.02 {
                let tint = (i % 3 == 0) ? FighterHUDTheme.cgColor(isLight ? 0x1D4ED8 : 0xF4FBFF) : ((i % 3 == 1) ? accent : farAccent)
                ctx.setStrokeColor(tint.copy(alpha: starAlpha) ?? tint)
                ctx.setLineWidth(1.5 + 1.3 * u)
                ctx.move(to: CGPoint(x: vp.x + dx * r0, y: vp.y + dy * r0))
                ctx.addLine(to: CGPoint(x: vp.x + dx * (r0 + streakLen), y: vp.y + dy * (r0 + streakLen)))
                ctx.strokePath()
            }
        }

        // 5. 底部座舱半透明渐隐幕（深色暗幕 / 白色冰霜幕）
        let veilRect = CGRect(x: 0, y: 292, width: fullRect.width, height: 188)
        let veilColors: CFArray = isLight
            ? [FighterHUDTheme.cgColor(0xF2F5FA, alpha: 0.0), FighterHUDTheme.cgColor(0xF2F5FA, alpha: 0.80), FighterHUDTheme.cgColor(0xF2F5FA, alpha: 0.96)] as CFArray
            : [FighterHUDTheme.cgColor(0x02050E, alpha: 0.0), FighterHUDTheme.cgColor(0x020610, alpha: 0.74), FighterHUDTheme.cgColor(0x01040C, alpha: 0.92)] as CFArray
        if let veilGrad = CGGradient(colorsSpace: colorSpace, colors: veilColors, locations: [0.0, 0.40, 1.0]) {
            ctx.drawLinearGradient(veilGrad, start: CGPoint(x: 424, y: veilRect.minY), end: CGPoint(x: 424, y: veilRect.maxY), options: [])
        }

        // 速度核心微柔背衬
        let coreR: CGFloat = state.shouldShowNavWindow ? 114 : 124
        let coreHex: UInt32 = isLight ? 0xF8FAFC : 0x020712
        if let coreGrad = CGGradient(
            colorsSpace: colorSpace,
            colors: [
                FighterHUDTheme.cgColor(coreHex, alpha: 0.88),
                FighterHUDTheme.cgColor(coreHex, alpha: 0.60),
                FighterHUDTheme.cgColor(coreHex, alpha: 0.0)
            ] as CFArray,
            locations: [0.0, 0.62, 1.0]
        ) {
            ctx.drawRadialGradient(coreGrad, startCenter: CGPoint(x: heroX, y: coreY), startRadius: 4, endCenter: CGPoint(x: heroX, y: coreY), endRadius: coreR, options: [])
        }
        ctx.restoreGState()

        // 6 ~ 8. 全部 HUD 信息/控件严格裁出九号避让窗，同时保留上方满屏 3D 曲速背景完整连贯
        ctx.saveGState()
        clipOutNinebotKeepouts(state: state, in: ctx)
        defer { ctx.restoreGState() }

        // 6. 左右对称全息速度瞄准弧（20 段热力渐变）
        let arcR: CGFloat = state.shouldShowNavWindow ? 116 : 128
        let arcW: CGFloat = 8.0
        ctx.saveGState()
        ctx.setLineCap(.butt)
        ctx.setStrokeColor(FighterHUDTheme.cgColor(isLight ? 0x0F172A : 0xFFFFFF, alpha: isLight ? 0.11 : 0.12))
        ctx.setLineWidth(arcW)
        ctx.addArc(center: CGPoint(x: heroX, y: coreY), radius: arcR, startAngle: 141 * .pi / 180, endAngle: 219 * .pi / 180, clockwise: false)
        ctx.strokePath()
        ctx.addArc(center: CGPoint(x: heroX, y: coreY), radius: arcR, startAngle: -39 * .pi / 180, endAngle: 39 * .pi / 180, clockwise: false)
        ctx.strokePath()

        let bands = 20
        let bandDeg: CGFloat = 78.0 / CGFloat(bands)
        let exactBands = speedFrac * CGFloat(bands)
        if exactBands > 0.02 {
            for b in 0..<bands {
                let fill = max(0, min(1, exactBands - CGFloat(b)))
                guard fill > 0.01 else { continue }
                let t = (CGFloat(b) + fill) / CGFloat(bands)
                let col = warpHeatColor(t, alpha: 0.96 * fill)
                let la0 = (141 + CGFloat(b) * bandDeg) * .pi / 180
                let la1 = (141 + CGFloat(b) * bandDeg + bandDeg * fill + 0.35) * .pi / 180
                let ra1 = (39 - CGFloat(b) * bandDeg) * .pi / 180
                let ra0 = (39 - CGFloat(b) * bandDeg - bandDeg * fill - 0.35) * .pi / 180
                ctx.setStrokeColor(col)
                ctx.setLineWidth(arcW)
                ctx.addArc(center: CGPoint(x: heroX, y: coreY), radius: arcR, startAngle: la0, endAngle: la1, clockwise: false)
                ctx.strokePath()
                ctx.addArc(center: CGPoint(x: heroX, y: coreY), radius: arcR, startAngle: ra0, endAngle: ra1, clockwise: false)
                ctx.strokePath()
            }
        }
        ctx.restoreGState()

        // 7. 居中全息超大车速
        drawText("WARP 3D", at: CGPoint(x: heroX, y: coreY - 82), font: FighterHUDTheme.font(.boldDisplay, size: 11.5), color: accent, alignment: .center, in: ctx)
        drawText("\(max(0, state.speedKmh.safeRoundedInt()))", at: CGPoint(x: heroX, y: coreY - 62), font: FighterHUDTheme.font(.heavyItalicDisplay, size: 116), color: isLight ? palette.textPrimary : FighterHUDTheme.cgColor(0xF4FBFF), alignment: .center, in: ctx)
        drawText("K M / H", at: CGPoint(x: heroX, y: coreY + 58), font: FighterHUDTheme.font(.boldDisplay, size: 13), color: isLight ? palette.textSecondary : FighterHUDTheme.cgColor(0x9ECCEC), alignment: .center, in: ctx)

        // 8. 无框双向等离子推进带（左 6 格翡翠回收按自动回收满刻度，右 26 格电浆输出按自动加速满刻度）
        let barY: CGFloat = 314
        let barH: CGFloat = 18
        let barLeft: CGFloat = 68
        let barRight: CGFloat = state.showPowerWaveformCard ? 536 : 756
        let zeroX = barLeft + (barRight - barLeft) * 0.20
        let regenHex: UInt32 = isLight ? 0x059669 : 0x1AF0B0

        ctx.saveGState()
        let regCells = 6
        let regGap: CGFloat = 2.8
        let regSpan = max(24, (zeroX - 6) - barLeft)
        let regW = (regSpan - regGap * CGFloat(regCells - 1)) / CGFloat(regCells)
        let regExact = regFrac * CGFloat(regCells)
        for i in 0..<regCells {
            let xR = (zeroX - 6) - CGFloat(i) * (regW + regGap)
            let r = CGRect(x: xR - regW, y: barY, width: regW, height: barH)
            let fill = max(0, min(1, regExact - CGFloat(i)))
            ctx.addPath(CGPath(roundedRect: r, cornerWidth: 2.4, cornerHeight: 2.4, transform: nil))
            ctx.setFillColor(FighterHUDTheme.cgColor(regenHex, alpha: fill > 0.02 ? (0.32 + 0.68 * fill) : (isLight ? 0.16 : 0.14)))
            ctx.fillPath()
        }

        let outX0 = zeroX + 6
        let outCells = 26
        let outGap: CGFloat = 2.6
        let outSpan = max(48, barRight - outX0)
        let outW = (outSpan - outGap * CGFloat(outCells - 1)) / CGFloat(outCells)
        let outExact = outFrac * CGFloat(outCells)
        let holdIdx = peakFrac > 0.02 ? min(outCells - 1, max(0, Int(ceil(peakFrac * CGFloat(outCells))) - 1)) : -1
        for i in 0..<outCells {
            let t = CGFloat(i + 1) / CGFloat(outCells)
            let x = outX0 + CGFloat(i) * (outW + outGap)
            let r = CGRect(x: x, y: barY, width: outW, height: barH)
            let fill = max(0, min(1, outExact - CGFloat(i)))
            ctx.addPath(CGPath(roundedRect: r, cornerWidth: 2.4, cornerHeight: 2.4, transform: nil))
            if fill > 0.02 {
                ctx.setFillColor(warpHeatColor(t, alpha: 0.30 + 0.70 * fill))
            } else if i == holdIdx {
                ctx.setFillColor(isLight ? palette.textPrimary : FighterHUDTheme.cgColor(0xFFFFFF, alpha: 0.90))
            } else {
                ctx.setFillColor(t > 0.82 ? FighterHUDTheme.cgColor(0xFF2C60, alpha: isLight ? 0.18 : 0.20) : FighterHUDTheme.cgColor(isLight ? 0x0F172A : 0xFFFFFF, alpha: isLight ? 0.10 : 0.09))
            }
            ctx.fillPath()
        }

        ctx.setStrokeColor(isLight ? palette.textPrimary : FighterHUDTheme.cgColor(0xF4FBFF))
        ctx.setLineWidth(2.6)
        ctx.setLineCap(.round)
        ctx.move(to: CGPoint(x: zeroX, y: barY - 2))
        ctx.addLine(to: CGPoint(x: zeroX, y: barY + barH + 2))
        ctx.strokePath()
        ctx.restoreGState()

        drawText("-\(Int(regScale))W", at: CGPoint(x: barLeft - 6, y: barY + 2), font: FighterHUDTheme.font(.boldDisplay, size: 11), color: FighterHUDTheme.cgColor(regenHex), alignment: .right, in: ctx)
        drawText("\(Int(outScale))W", at: CGPoint(x: barRight + 6, y: barY + 2), font: FighterHUDTheme.font(.boldDisplay, size: 11.5), color: isLight ? palette.textPrimary : FighterHUDTheme.cgColor(0xF4FBFF), alignment: .left, in: ctx)

        drawCompactGForceStrip(state: state, centerX: heroX, y: 368, halfWidth: 92, palette: palette, in: ctx)
        drawReactiveFooterBar(state: state, palette: palette, accentOverride: accent, in: ctx)
    }

    // MARK: - 10. Blade Sport (锋线竞速 · 重机 TFT，右侧功率严格位于 y >= 278)

    func drawBladeSportTheme(state: HUDRenderState, in ctx: CGContext) {
        let palette = FighterHUDTheme.palette(for: state)
        let stage = HUDResponsiveStage.resolve(for: state)
        let pInfo = formattedPowerReadout(state)
        let peakFrac = CGFloat(min(1.0, max(0.0, Double(state.peakPowerWatts) / effectiveOutputScaleWatts(state))))
        let heroX = stage.heroCenterX

        // 重机斜坡折线功率刃（避让左上导航与右上安全区）
        let barLeft: CGFloat = stage.navActive ? 236 : 32
        let barWidth: CGFloat = (stage.rightKeepoutActive ? 604 : 816) - barLeft
        drawSegmentedEnergyBar(
            rect: CGRect(x: barLeft, y: 60, width: barWidth, height: 22),
            segments: 22,
            fraction: pInfo.fraction,
            peakFraction: peakFrac,
            isRegen: pInfo.isRegen,
            slanted: true,
            palette: palette,
            in: ctx
        )

        // 中央/左中重机巨号速度
        drawText("\(max(0, state.speedKmh.safeRoundedInt()))", at: CGPoint(x: heroX, y: 98), font: FighterHUDTheme.font(.heavyItalicDisplay, size: 138), color: state.isRedline ? palette.accentDanger : palette.textPrimary, alignment: .center, in: ctx)
        drawText("BLADE TFT · KM/H", at: CGPoint(x: heroX, y: 242), font: FighterHUDTheme.font(.boldItalicUI, size: 12.5), color: palette.accentPrimary, alignment: .center, in: ctx)

        // 右侧独立功率读数卡（严格落于 y = 280..366, x = 626..820，完全在九号右上安全区 y<=272 下方）
        if !state.showPowerWaveformCard {
            let pCard = CGRect(x: 626, y: 280, width: 194, height: 84)
            ctx.saveGState()
            let path = CGPath(roundedRect: pCard, cornerWidth: 12, cornerHeight: 12, transform: nil)
            ctx.addPath(path)
            ctx.setFillColor(palette.surfaceFill)
            ctx.fillPath()
            ctx.addPath(path)
            ctx.setStrokeColor(palette.accentPrimary.copy(alpha: 0.45) ?? palette.surfaceStroke)
            ctx.setLineWidth(1.6)
            ctx.strokePath()
            ctx.restoreGState()

            drawText(pInfo.isRegen ? "REGEN POWER" : "MOTOR POWER", at: CGPoint(x: pCard.minX + 14, y: pCard.minY + 10), font: FighterHUDTheme.font(.semiboldUI, size: 10.5), color: palette.textMuted, alignment: .left, in: ctx)
            drawText("\(pInfo.value) W", at: CGPoint(x: pCard.minX + 14, y: pCard.minY + 28), font: FighterHUDTheme.font(.heavyItalicDisplay, size: 34), color: powerColor(isRegen: pInfo.isRegen, fraction: pInfo.fraction, hasPower: state.powerWatts != nil, palette: palette), alignment: .left, in: ctx)
        }

        // 左侧 G-Force 遥测带
        drawCompactGForceStrip(state: state, centerX: stage.navActive ? 392 : 310, y: 332, halfWidth: 96, palette: palette, in: ctx)
        drawReactiveFooterBar(state: state, palette: palette, in: ctx)
    }

    // MARK: - 11. Apex Dial (钛曜巨盘 · 克制原厂风钛灰朱红)

    func drawApexDialTheme(state: HUDRenderState, in ctx: CGContext) {
        let palette = FighterHUDTheme.palette(for: state)
        let stage = HUDResponsiveStage.resolve(for: state)
        let speedFrac = CGFloat(min(1.0, max(0.0, state.speedKmh.finiteOr(0) / Double(state.maxSpeedScale.rawValue))))
        let pInfo = formattedPowerReadout(state)
        let dialCenter = CGPoint(x: stage.heroCenterX, y: 200)
        let dialR: CGFloat = state.shouldShowNavWindow ? 130 : 138

        // 钛灰精密外环（顶部留足九号顶栏边距，底部停在 y<=348 绝不与加减速条重叠）
        ctx.saveGState()
        ctx.setStrokeColor(palette.accentSecondary.copy(alpha: 0.35) ?? palette.surfaceStroke)
        ctx.setLineWidth(2.0)
        ctx.strokeEllipse(in: CGRect(x: dialCenter.x - dialR - 10, y: dialCenter.y - dialR - 10, width: (dialR + 10) * 2, height: (dialR + 10) * 2))
        ctx.restoreGState()

        // 外圈车速弧 + 内圈细腻功率弧
        drawPrecisionArcGauge(center: dialCenter, radius: dialR, startDeg: 135, sweepDeg: 270, fraction: speedFrac, trackWidth: 10.5, majorTicks: 12, redlineStart: 0.80, activeColor: palette.accentPrimary, palette: palette, drawNeedle: false, in: ctx)
        drawPrecisionArcGauge(center: dialCenter, radius: dialR - 20, startDeg: 145, sweepDeg: 250, fraction: pInfo.fraction, trackWidth: 5.0, majorTicks: 0, redlineStart: 0.82, activeColor: pInfo.isRegen ? palette.accentRegen : palette.accentSecondary, palette: palette, drawNeedle: false, in: ctx)

        drawText("APEX TITANIUM", at: CGPoint(x: dialCenter.x, y: dialCenter.y - 76), font: FighterHUDTheme.font(.semiboldUI, size: 10.5), color: palette.accentSecondary, alignment: .center, in: ctx)
        drawText("\(max(0, state.speedKmh.safeRoundedInt()))", at: CGPoint(x: dialCenter.x, y: dialCenter.y - 48), font: FighterHUDTheme.font(.boldDisplay, size: 98), color: palette.textPrimary, alignment: .center, in: ctx)
        drawText("KM/H", at: CGPoint(x: dialCenter.x, y: dialCenter.y + 54), font: FighterHUDTheme.font(.semiboldUI, size: 12), color: palette.textMuted, alignment: .center, in: ctx)
        drawText("\(pInfo.value) W", at: CGPoint(x: dialCenter.x, y: dialCenter.y + 74), font: FighterHUDTheme.font(.boldDisplay, size: 20), color: powerColor(isRegen: pInfo.isRegen, fraction: pInfo.fraction, hasPower: state.powerWatts != nil, palette: palette), alignment: .center, in: ctx)

        drawCompactGForceStrip(state: state, centerX: dialCenter.x, y: 376, halfWidth: 88, palette: palette, in: ctx)
        drawReactiveFooterBar(state: state, palette: palette, in: ctx)
    }

    // MARK: - 12. Cyber Sport (运动霓虹 · 赛博青紫双弧)

    func drawCyberSportTheme(state: HUDRenderState, in ctx: CGContext) {
        let palette = FighterHUDTheme.palette(for: state)
        let stage = HUDResponsiveStage.resolve(for: state)
        let heroX = stage.heroCenterX
        let speedFrac = CGFloat(min(1.0, max(0.0, state.speedKmh.finiteOr(0) / Double(state.maxSpeedScale.rawValue))))
        let pInfo = formattedPowerReadout(state)
        let peakFrac = CGFloat(min(1.0, max(0.0, Double(state.peakPowerWatts) / effectiveOutputScaleWatts(state))))

        // 霓虹地平线网格装饰（底部之上）
        ctx.saveGState()
        ctx.setStrokeColor(palette.accentPrimary.copy(alpha: 0.16) ?? palette.accentPrimary)
        ctx.setLineWidth(1.4)
        for row in 0..<4 {
            let y = 312 + CGFloat(row) * 24
            ctx.move(to: CGPoint(x: 20, y: y))
            ctx.addLine(to: CGPoint(x: 828, y: y))
        }
        ctx.strokePath()
        ctx.restoreGState()

        // 赛博双对称弧：左弧车速（青），右弧功率（紫）
        let arcCenter = CGPoint(x: heroX, y: 196)
        drawPrecisionArcGauge(center: arcCenter, radius: 130, startDeg: 135, sweepDeg: 115, fraction: speedFrac, trackWidth: 11.0, majorTicks: 5, redlineStart: 0.80, activeColor: palette.accentSecondary, palette: palette, drawNeedle: false, in: ctx)
        drawPrecisionArcGauge(center: arcCenter, radius: 130, startDeg: 290, sweepDeg: 115, fraction: pInfo.fraction, trackWidth: 11.0, majorTicks: 5, redlineStart: 0.80, activeColor: pInfo.isRegen ? palette.accentRegen : palette.accentPrimary, palette: palette, drawNeedle: false, in: ctx)

        drawText("CYBER NEON", at: CGPoint(x: heroX, y: 98), font: FighterHUDTheme.font(.boldItalicUI, size: 11), color: palette.accentSecondary, alignment: .center, in: ctx)
        drawText("\(max(0, state.speedKmh.safeRoundedInt()))", at: CGPoint(x: heroX, y: 118), font: FighterHUDTheme.font(.heavyItalicDisplay, size: 112), color: palette.textPrimary, alignment: .center, in: ctx)
        drawText("KM/H", at: CGPoint(x: heroX, y: 236), font: FighterHUDTheme.font(.boldDisplay, size: 12.5), color: palette.accentPrimary, alignment: .center, in: ctx)

        drawSegmentedEnergyBar(rect: CGRect(x: 32, y: 318, width: state.showPowerWaveformCard ? 548 : 784, height: 14), segments: 24, fraction: pInfo.fraction, peakFraction: peakFrac, isRegen: pInfo.isRegen, slanted: true, palette: palette, in: ctx)
        drawCompactGForceStrip(state: state, centerX: heroX, y: 368, halfWidth: 90, palette: palette, in: ctx)
        drawReactiveFooterBar(state: state, palette: palette, in: ctx)
    }

    // MARK: - 13. Hyperdrive (超维引擎 · 科幻双翼矢量核)

    func drawHyperdriveTheme(state: HUDRenderState, in ctx: CGContext) {
        let palette = FighterHUDTheme.palette(for: state)
        let stage = HUDResponsiveStage.resolve(for: state)
        let heroX = stage.heroCenterX
        let centerY: CGFloat = 192
        let speedFrac = CGFloat(min(1.0, max(0.0, state.speedKmh.finiteOr(0) / Double(state.maxSpeedScale.rawValue))))
        let pInfo = formattedPowerReadout(state)

        // 对称能量翼叶片（左右各 6 片随功率点亮）
        ctx.saveGState()
        for side in [CGFloat(-1), CGFloat(1)] {
            for i in 0..<6 {
                let t = CGFloat(i) / 5.0
                let lit = t <= pInfo.fraction + 0.02 && pInfo.fraction > 0.01
                let x0 = heroX + side * (112 + CGFloat(i) * 16)
                let yMid = centerY + (CGFloat(i) - 2.5) * 20
                let finLen: CGFloat = 34 - CGFloat(i) * 3
                // 避免向右翼越界进入右上避让区
                if side > 0 && stage.rightKeepoutActive && x0 + finLen > 610 { continue }
                if side < 0 && stage.navActive && x0 - finLen < 232 { continue }

                ctx.setStrokeColor(lit ? (pInfo.isRegen ? palette.accentRegen : palette.accentPrimary) : palette.trackFill)
                ctx.setLineWidth(5.5)
                ctx.setLineCap(.round)
                ctx.move(to: CGPoint(x: x0, y: yMid - 8))
                ctx.addLine(to: CGPoint(x: x0 + side * finLen, y: yMid + 8))
                ctx.strokePath()
            }
        }
        ctx.restoreGState()

        // 核心圆环
        drawPrecisionArcGauge(center: CGPoint(x: heroX, y: centerY), radius: 108, startDeg: 130, sweepDeg: 280, fraction: speedFrac, trackWidth: 9.0, majorTicks: 10, redlineStart: 0.80, activeColor: palette.accentPrimary, palette: palette, drawNeedle: false, in: ctx)
        drawText("HYPERDRIVE", at: CGPoint(x: heroX, y: centerY - 68), font: FighterHUDTheme.font(.boldDisplay, size: 11), color: palette.accentSecondary, alignment: .center, in: ctx)
        drawText("\(max(0, state.speedKmh.safeRoundedInt()))", at: CGPoint(x: heroX, y: centerY - 42), font: FighterHUDTheme.font(.heavyItalicDisplay, size: 92), color: palette.textPrimary, alignment: .center, in: ctx)
        drawText("KM/H · \(pInfo.value)W", at: CGPoint(x: heroX, y: centerY + 56), font: FighterHUDTheme.font(.boldDisplay, size: 13.5), color: palette.accentPrimary, alignment: .center, in: ctx)

        drawCompactGForceStrip(state: state, centerX: heroX, y: 364, halfWidth: 96, palette: palette, in: ctx)
        drawReactiveFooterBar(state: state, palette: palette, in: ctx)
    }

    // MARK: - 14. Interstellar Warp (星际光速 · 放射粒子流)

    func drawInterstellarWarpTheme(state: HUDRenderState, in ctx: CGContext) {
        let palette = FighterHUDTheme.palette(for: state)
        let stage = HUDResponsiveStage.resolve(for: state)
        let heroX = stage.heroCenterX
        let centerY: CGFloat = 196
        let speedFrac = CGFloat(min(1.0, max(0.0, state.speedKmh.finiteOr(0) / Double(state.maxSpeedScale.rawValue))))
        let pInfo = formattedPowerReadout(state)
        let isOverdrive = state.isRedline || pInfo.fraction >= 0.82
        let coreAccent = isOverdrive ? palette.accentDanger : palette.accentPrimary

        // 放射星流光束（满屏流动，不裁切背景）
        ctx.saveGState()
        let tAnim = CGFloat(state.animationTime.finiteOr(0) * (0.9 + Double(speedFrac) * 2.5))
        for i in 0..<24 {
            let angle = CGFloat(i) * (.pi * 2.0 / 24.0) + 0.13
            let offset = (tAnim + CGFloat(i) * 0.17).truncatingRemainder(dividingBy: 1.0)
            let r0 = 76 + offset * 170
            let len = 18 + speedFrac * 62
            ctx.setStrokeColor(coreAccent.copy(alpha: 0.20 + offset * 0.45) ?? coreAccent)
            ctx.setLineWidth(1.6 + offset * 1.4)
            ctx.setLineCap(.round)
            ctx.move(to: CGPoint(x: heroX + cos(angle) * r0, y: centerY + sin(angle) * r0))
            ctx.addLine(to: CGPoint(x: heroX + cos(angle) * (r0 + len), y: centerY + sin(angle) * (r0 + len)))
            ctx.strokePath()
        }
        ctx.restoreGState()

        // 太阳核心能量环
        drawPrecisionArcGauge(center: CGPoint(x: heroX, y: centerY), radius: 116, startDeg: 140, sweepDeg: 260, fraction: pInfo.fraction, trackWidth: 10.0, majorTicks: 8, redlineStart: 0.78, activeColor: pInfo.isRegen ? palette.accentRegen : coreAccent, palette: palette, drawNeedle: false, in: ctx)
        drawText(isOverdrive ? "OVERDRIVE" : "STARLIGHT", at: CGPoint(x: heroX, y: centerY - 70), font: FighterHUDTheme.font(.boldDisplay, size: 11.5), color: coreAccent, alignment: .center, in: ctx)
        drawText("\(max(0, state.speedKmh.safeRoundedInt()))", at: CGPoint(x: heroX, y: centerY - 44), font: FighterHUDTheme.font(.heavyItalicDisplay, size: 96), color: palette.textPrimary, alignment: .center, in: ctx)
        drawText("KM/H · \(pInfo.value)W", at: CGPoint(x: heroX, y: centerY + 56), font: FighterHUDTheme.font(.boldDisplay, size: 14), color: palette.accentSecondary, alignment: .center, in: ctx)

        drawCompactGForceStrip(state: state, centerX: heroX, y: 368, halfWidth: 92, palette: palette, in: ctx)
        drawReactiveFooterBar(state: state, palette: palette, accentOverride: coreAccent, in: ctx)
    }

    // MARK: - 15. Classic Twin Dial (复古双盘 · 扫表自检支持)

    func drawClassicTwinDialTheme(state: HUDRenderState, in ctx: CGContext) {
        let palette = FighterHUDTheme.palette(for: state)
        let sweep = CGFloat(max(0.0, min(1.0, state.sweepProgress.finiteOr(1.0))))
        let isSweeping = sweep < 0.99
        let sweepNeedle = isSweeping ? sin(sweep * .pi) : 0

        let realSpeedFrac = CGFloat(min(1.0, max(0.0, state.speedKmh.finiteOr(0) / Double(state.maxSpeedScale.rawValue))))
        let pInfo = formattedPowerReadout(state)
        let displaySpeedFrac = isSweeping ? sweepNeedle : realSpeedFrac
        let displayPowerFrac = isSweeping ? sweepNeedle : pInfo.fraction

        let leftCenter: CGPoint
        let leftR: CGFloat
        let rightCenter: CGPoint
        let rightR: CGFloat
        if state.shouldShowNavWindow {
            leftCenter = CGPoint(x: 424, y: 192)
            leftR = 124
            rightCenter = CGPoint(x: 716, y: 334)
            rightR = 60
        } else if state.safeAreaMode == .ninebotAvoidance {
            leftCenter = CGPoint(x: 204, y: 214)
            leftR = 136
            rightCenter = CGPoint(x: 484, y: 224)
            rightR = 114
        } else {
            leftCenter = CGPoint(x: 254, y: 214)
            leftR = 138
            rightCenter = CGPoint(x: 594, y: 214)
            rightR = 132
        }

        // 复古暖金速度大表
        drawPrecisionArcGauge(center: leftCenter, radius: leftR, startDeg: 135, sweepDeg: 270, fraction: displaySpeedFrac, trackWidth: 8.5, majorTicks: 10, redlineStart: 0.80, activeColor: palette.accentPrimary, palette: palette, drawNeedle: true, needleColor: palette.accentPrimary, in: ctx)
        drawText("CLASSIC", at: CGPoint(x: leftCenter.x, y: leftCenter.y - 64), font: FighterHUDTheme.font(.semiboldUI, size: 11), color: palette.accentSecondary, alignment: .center, in: ctx)
        drawText("\(max(0, state.speedKmh.safeRoundedInt()))", at: CGPoint(x: leftCenter.x, y: leftCenter.y - 40), font: FighterHUDTheme.font(.boldDisplay, size: 78), color: palette.isDark ? palette.accentSecondary : palette.textPrimary, alignment: .center, in: ctx)
        drawText("KM/H", at: CGPoint(x: leftCenter.x, y: leftCenter.y + 44), font: FighterHUDTheme.font(.semiboldUI, size: 11.5), color: palette.textMuted, alignment: .center, in: ctx)

        if !state.showPowerWaveformCard {
            drawPrecisionArcGauge(center: rightCenter, radius: rightR, startDeg: 135, sweepDeg: 270, fraction: displayPowerFrac, trackWidth: state.shouldShowNavWindow ? 6.5 : 8.0, majorTicks: 8, redlineStart: 0.80, activeColor: pInfo.isRegen ? palette.accentRegen : palette.accentSecondary, palette: palette, drawNeedle: !state.shouldShowNavWindow, needleColor: palette.accentPrimary, in: ctx)
            drawText("\(pInfo.value)", at: CGPoint(x: rightCenter.x, y: rightCenter.y - (state.shouldShowNavWindow ? 16 : 24)), font: FighterHUDTheme.font(.boldDisplay, size: state.shouldShowNavWindow ? 22 : 34), color: powerColor(isRegen: pInfo.isRegen, fraction: pInfo.fraction, hasPower: state.powerWatts != nil, palette: palette), alignment: .center, in: ctx)
            drawText("W", at: CGPoint(x: rightCenter.x, y: rightCenter.y + (state.shouldShowNavWindow ? 10 : 18)), font: FighterHUDTheme.font(.semiboldUI, size: 11), color: palette.textMuted, alignment: .center, in: ctx)
        }

        drawCompactGForceStrip(state: state, centerX: state.shouldShowNavWindow ? 424 : 408, y: 372, halfWidth: 88, palette: palette, in: ctx)
        drawReactiveFooterBar(state: state, palette: palette, in: ctx)
    }
}
