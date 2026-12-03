import CoreGraphics
import CoreText
import Foundation

/// v1.2.0 新增旗舰皮肤与全主题通用叠层（100% 适配九号 5"/7" 避让安全区）：
/// 1. 星际光速（STARLIGHT）：放射光速粒子流 + 左右多边形括号刻度 + 满功率全屏红温爆燃
/// 2. 复古双盘（TWIN DIAL）：拟物双圆速度/功率表 + 汽车油表式 E-1/2-F 电量尺 + 1.4s 开机满格扫表无缝衔接
/// 3. 全主题通用「实时功率波形浮窗」（默认关闭，严格位于九号右上安全区正下方）
extension FighterHUDRenderer {

    // MARK: - 1. 星际光速 (STARLIGHT / Interstellar Warp)

    func drawInterstellarWarpTheme(state: HUDRenderState, in ctx: CGContext) {
        if state.safeAreaMode == .phoneStandalone {
            drawRightStandaloneBMSPod(state: state, in: ctx)
        }

        let center = CGPoint(x: 424, y: 214)
        let rawPower = state.powerWatts ?? 0
        let isRegen = rawPower < -20
        let maxP = max(1000.0, state.maxPowerWatts)
        let powerRatio = max(0.0, min(1.2, Double(max(0, rawPower)) / maxP))
        let speedRatio = max(0.0, min(1.0, state.speedKmh / max(40.0, Double(state.maxSpeedScale.rawValue))))
        let load = max(speedRatio * 0.72, min(1.0, powerRatio))
        // 满功率 / 红线触发全屏炽热红温爆燃强度（0..1）
        let heatIntensity: CGFloat = {
            if isRegen { return 0 }
            let byPower = max(0.0, (powerRatio - 0.72) / 0.28)
            let byRedline = state.isRedline ? max(0.55, (speedRatio - 0.78) / 0.22) : 0.0
            return CGFloat(min(1.0, max(byPower, byRedline)))
        }()

        // 驱动模式视觉分级（低载冰蓝 -> 中载电光青 -> 高载炽橙 -> 满功爆燃绯红，回充翡翠绿）
        let primaryRGB: (CGFloat, CGFloat, CGFloat)
        let modeBadge: String
        if isRegen {
            primaryRGB = (0.10, 0.90, 0.56)
            modeBadge = "REGEN"
        } else if heatIntensity > 0.35 {
            primaryRGB = FighterHUDTheme.lerpTuple((1.0, 0.42, 0.14), (1.0, 0.16, 0.26), t: heatIntensity)
            modeBadge = "X1 MAX"
        } else if load >= 0.42 {
            primaryRGB = FighterHUDTheme.lerpTuple((0.18, 0.72, 1.0), (1.0, 0.48, 0.16), t: CGFloat((load - 0.42) / 0.36))
            modeBadge = "X1"
        } else if state.speedKmh >= 1.0 || rawPower > 40 {
            primaryRGB = (0.20, 0.76, 1.0)
            modeBadge = "C"
        } else {
            primaryRGB = (0.35, 0.86, 0.98)
            modeBadge = "ECO"
        }
        let primaryColor = FighterHUDTheme.lerpColor(primaryRGB, primaryRGB, t: 0, alpha: 1.0)

        // 1.1 背景光晕 + 满功率全屏红温爆燃渐变
        ctx.saveGState()
        let bgInnerAlpha: CGFloat = 0.14 + heatIntensity * 0.42
        let bgMidAlpha: CGFloat = 0.04 + heatIntensity * 0.24
        let bgColors = [
            FighterHUDTheme.lerpColor(primaryRGB, (1.0, 0.16, 0.12), t: heatIntensity, alpha: bgInnerAlpha),
            FighterHUDTheme.lerpColor(primaryRGB, (0.95, 0.22, 0.08), t: heatIntensity, alpha: bgMidAlpha),
            FighterHUDTheme.cgColor(0x000000, alpha: 0.0)
        ] as CFArray
        if let g = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0.0, 0.55, 1.0]) {
            ctx.drawRadialGradient(
                g,
                startCenter: center,
                startRadius: 24,
                endCenter: center,
                endRadius: 430 + heatIntensity * 90,
                options: [.drawsAfterEndLocation]
            )
        }
        ctx.restoreGState()

        // 1.2 放射状星际穿越光速粒子流（24 条随速/随功率加速的径向射线，兼顾流光观感与 H.264 编码稳态）
        ctx.saveGState()
        ctx.setLineCap(.round)
        let particleSpeed = 0.32 + load * 2.15 + Double(heatIntensity) * 1.1
        let streakCount = 24
        for i in 0..<streakCount {
            let seed = Double(i) * 1.61803398875
            let angle = CGFloat((Double(i) / Double(streakCount)) * Double.pi * 2.0 + sin(seed * 7.1) * 0.08)
            let phase = (state.animationTime.finiteOr(0) * particleSpeed + seed.truncatingRemainder(dividingBy: 1.0))
                .truncatingRemainder(dividingBy: 1.0)
            let safePhase = phase < 0 ? phase + 1.0 : phase
            let rStart = CGFloat(68.0 + safePhase * safePhase * 330.0)
            let streakLen = CGFloat(10.0 + safePhase * (24.0 + load * 62.0 + Double(heatIntensity) * 34.0))
            let rEnd = rStart + streakLen

            let p1 = CGPoint(x: center.x + cos(angle) * rStart, y: center.y + sin(angle) * rStart)
            let p2 = CGPoint(x: center.x + cos(angle) * rEnd, y: center.y + sin(angle) * rEnd)

            let alpha = CGFloat(sin(safePhase * .pi)) * (0.28 + CGFloat(load) * 0.52 + heatIntensity * 0.20)
            let lineW: CGFloat = (i % 4 == 0 ? 2.4 : 1.3) + heatIntensity * 0.9
            ctx.setStrokeColor(FighterHUDTheme.lerpColor(primaryRGB, (1.0, 0.88, 0.65), t: CGFloat(safePhase) * 0.45, alpha: min(0.95, alpha)))
            ctx.setLineWidth(lineW)
            ctx.move(to: p1)
            ctx.addLine(to: p2)
            ctx.strokePath()
        }
        ctx.restoreGState()

        // 1.3 左右对称多边形括号刻度
        ctx.saveGState()
        for side in [-1.0 as CGFloat, 1.0 as CGFloat] {
            let innerX = center.x + side * 144
            let outerX = center.x + side * 184
            let topY: CGFloat = 104
            let botY: CGFloat = 324
            let kneeTopY: CGFloat = 148
            let kneeBotY: CGFloat = 280

            // 主多边形外括号线（轻量双层光晕描边替代 CPU 高斯模糊）
            let bracket = CGMutablePath()
            bracket.move(to: CGPoint(x: innerX, y: topY))
            bracket.addLine(to: CGPoint(x: outerX, y: kneeTopY))
            bracket.addLine(to: CGPoint(x: outerX, y: kneeBotY))
            bracket.addLine(to: CGPoint(x: innerX, y: botY))

            ctx.setLineJoin(.round)
            ctx.setLineCap(.round)
            ctx.addPath(bracket)
            ctx.setStrokeColor(primaryColor.copy(alpha: 0.24 + heatIntensity * 0.16) ?? primaryColor)
            ctx.setLineWidth(8.0 + heatIntensity * 2.5)
            ctx.strokePath()

            ctx.addPath(bracket)
            ctx.setStrokeColor(FighterHUDTheme.lerpColor(primaryRGB, (1.0, 0.92, 0.85), t: 0.2, alpha: 0.94))
            ctx.setLineWidth(3.2)
            ctx.strokePath()

            // 沿括号内侧的 14 格功率/速度动态刻度
            let segCount = 14
            let fillFrac = side < 0 ? CGFloat(min(1.0, powerRatio)) : CGFloat(speedRatio)
            let litCount = Double(fillFrac * CGFloat(segCount)).safeRoundedInt()
            for seg in 0..<segCount {
                let frac = CGFloat(seg) / CGFloat(segCount - 1)
                let y = botY - 26 - frac * (botY - topY - 52)
                let xOuter = outerX - side * 10
                let xInner = xOuter - side * (seg % 3 == 0 ? 14 : 9)
                let lit = seg < litCount
                ctx.setStrokeColor(
                    lit
                        ? FighterHUDTheme.lerpColor(primaryRGB, (1.0, 0.95, 0.9), t: frac * 0.35, alpha: 0.95)
                        : FighterHUDTheme.cgColor(0x334155, alpha: 0.48)
                )
                ctx.setLineWidth(seg % 3 == 0 ? 2.6 : 1.8)
                ctx.move(to: CGPoint(x: xOuter, y: y))
                ctx.addLine(to: CGPoint(x: xInner, y: y))
                ctx.strokePath()
            }
        }
        ctx.restoreGState()

        // 1.4 居中模式徽章 + 超大数字时速
        let badgeW: CGFloat = 74
        let badgeRect = CGRect(x: center.x - badgeW / 2, y: 86, width: badgeW, height: 22)
        ctx.saveGState()
        let badgePath = CGPath(roundedRect: badgeRect, cornerWidth: 11, cornerHeight: 11, transform: nil)
        ctx.addPath(badgePath)
        ctx.setFillColor(FighterHUDTheme.lerpColor(primaryRGB, primaryRGB, t: 0, alpha: 0.22))
        ctx.fillPath()
        ctx.addPath(badgePath)
        ctx.setStrokeColor(primaryColor)
        ctx.setLineWidth(1.2)
        ctx.strokePath()
        ctx.restoreGState()

        drawText(modeBadge, at: CGPoint(x: center.x, y: 89), font: FighterHUDTheme.font(.boldDisplay, size: 13), color: primaryColor, alignment: .center, in: ctx)

        let speedText = "\(max(0, state.speedKmh.safeRoundedInt()))"
        let speedHaloColor = FighterHUDTheme.lerpColor(primaryRGB, (1.0, 0.20, 0.14), t: heatIntensity, alpha: 0.32)
        drawText(speedText, at: CGPoint(x: center.x + 2, y: 122), font: FighterHUDTheme.font(.heavyItalicDisplay, size: 136), color: speedHaloColor, alignment: .center, in: ctx)
        drawText(speedText, at: CGPoint(x: center.x, y: 120), font: FighterHUDTheme.font(.heavyItalicDisplay, size: 136), color: FighterHUDTheme.hudWhite, alignment: .center, in: ctx)

        drawText("KM/H", at: CGPoint(x: center.x, y: 268), font: FighterHUDTheme.font(.boldDisplay, size: 16), color: primaryColor, alignment: .center, in: ctx)

        // 底部中央功率百分比条
        let pct = (min(1.0, abs(Double(rawPower)) / maxP) * 100.0).safeRoundedInt()
        drawText(
            isRegen ? "动能回收 \(abs(rawPower)) W" : "POWER  \(pct)%",
            at: CGPoint(x: center.x, y: 296),
            font: FighterHUDTheme.font(.boldDisplay, size: 14),
            color: isRegen ? FighterHUDTheme.hudEmerald : FighterHUDTheme.hudSoftWhite,
            alignment: .center,
            in: ctx
        )

        // 1.5 左右遥测数据（左：实时功率 W；右：峰值功率 & G 值，避开顶部导航/九号卡片）
        let powerValText = state.powerWatts.map { "\($0) W" } ?? "-- W"
        drawText("POWER W", at: CGPoint(x: 118, y: 278), font: FighterHUDTheme.font(.semiboldUI, size: 11), color: FighterHUDTheme.hudLabelGray, alignment: .center, in: ctx)
        drawText(powerValText, at: CGPoint(x: 118, y: 300), font: FighterHUDTheme.font(.boldDisplay, size: 26), color: isRegen ? FighterHUDTheme.hudEmerald : primaryColor, alignment: .center, in: ctx)

        let peakKw = String(format: "%.1f kW", Double(state.peakPowerWatts) / 1000.0)
        drawText("PEAK", at: CGPoint(x: 730, y: 278), font: FighterHUDTheme.font(.semiboldUI, size: 11), color: FighterHUDTheme.hudLabelGray, alignment: .center, in: ctx)
        drawText(peakKw, at: CGPoint(x: 730, y: 298), font: FighterHUDTheme.font(.boldDisplay, size: 22), color: FighterHUDTheme.hudSoftWhite, alignment: .center, in: ctx)
        let gStr = state.accelerationUnit == .gForce
            ? String(format: "%+.2f G", state.longitudinalG)
            : String(format: "%+.1f m/s²", state.longitudinalG * 9.80665)
        drawText(gStr, at: CGPoint(x: 730, y: 328), font: FighterHUDTheme.font(.semiboldUI, size: 13), color: FighterHUDTheme.hudSubtext, alignment: .center, in: ctx)

        // 1.6 底部电池进度条与行程底栏
        drawStarlightFooterBar(state: state, accent: primaryColor, in: ctx)
    }

    private func drawStarlightFooterBar(state: HUDRenderState, accent: CGColor, in ctx: CGContext) {
        let yLine: CGFloat = 382
        ctx.saveGState()
        ctx.setFillColor(FighterHUDTheme.cgColor(0xFFFFFF, alpha: 0.10))
        ctx.fill(CGRect(x: 24, y: yLine, width: 800, height: 1.0))
        ctx.restoreGState()

        // 居中电池进度条
        let soc = max(0, min(100, state.socPercent ?? 0))
        let socText = state.socPercent.map { "\($0)%" } ?? "--%"
        let rangeText = state.estimatedRangeKm.map { String(format: "%.0f km", $0) } ?? "-- km"
        let barRect = CGRect(x: 322, y: 404, width: 204, height: 10)
        ctx.saveGState()
        let bgP = CGPath(roundedRect: barRect, cornerWidth: 5, cornerHeight: 5, transform: nil)
        ctx.addPath(bgP)
        ctx.setFillColor(FighterHUDTheme.cgColor(0x1E293B))
        ctx.fillPath()
        let fillW = barRect.width * CGFloat(soc) / 100.0
        if fillW > 2 {
            let fillColor = soc <= 20 ? FighterHUDTheme.hudCrimson : (soc <= 40 ? FighterHUDTheme.hudAmber : FighterHUDTheme.hudEmerald)
            let fp = CGPath(roundedRect: CGRect(x: barRect.minX, y: barRect.minY, width: fillW, height: barRect.height), cornerWidth: 5, cornerHeight: 5, transform: nil)
            ctx.addPath(fp)
            ctx.setFillColor(fillColor)
            ctx.fillPath()
        }
        ctx.restoreGState()

        drawText(socText, at: CGPoint(x: 310, y: 398), font: FighterHUDTheme.font(.boldDisplay, size: 17), color: FighterHUDTheme.hudWhite, alignment: .right, in: ctx)
        drawText(rangeText, at: CGPoint(x: 538, y: 398), font: FighterHUDTheme.font(.boldDisplay, size: 17), color: FighterHUDTheme.hudSoftWhite, alignment: .left, in: ctx)

        drawText(String(format: "TRIP %.1f km", state.tripDistanceKm), at: CGPoint(x: 40, y: 400), font: FighterHUDTheme.font(.semiboldUI, size: 14), color: FighterHUDTheme.hudSubtext, alignment: .left, in: ctx)
        drawText(String(format: "MAX %.0f km/h", state.maxSpeedKmh), at: CGPoint(x: 808, y: 400), font: FighterHUDTheme.font(.semiboldUI, size: 14), color: accent, alignment: .right, in: ctx)
    }

    // MARK: - 2. 复古双盘 (TWIN DIAL / Classic Mechanical Twin-Gauge + Startup Sweep)

    func drawClassicTwinDialTheme(state: HUDRenderState, in ctx: CGContext) {
        if state.safeAreaMode == .phoneStandalone {
            drawRightStandaloneBMSPod(state: state, in: ctx)
        }

        // 计算 1.4 秒满格扫表自检相位（0..0.52 平滑冲满格，0.52..1.0 平滑回落无缝衔接真实读数）
        let p = max(0.0, min(1.0, state.sweepProgress))
        let isSweeping = p < 0.999
        let maxDialSpeed = max(60.0, Double(state.maxSpeedScale.rawValue))
        let liveSpeedFrac = max(0.0, min(1.0, state.speedKmh / maxDialSpeed))

        let maxP = max(1000.0, state.maxPowerWatts)
        let maxR = max(500.0, state.maxRegenWatts)
        let rawPower = Double(state.powerWatts ?? 0)
        // 功率表归一化：-1.0（满回充）.. 0.0 .. +1.0（满输出），映射到表盘角度 [0.0..1.0]，零点在 0.25 位置
        let livePowerNorm: Double = rawPower < 0
            ? max(0.0, 0.25 + (rawPower / maxR) * 0.25)
            : min(1.0, 0.25 + (rawPower / maxP) * 0.75)
        let liveSocFrac = max(0.0, min(1.0, Double(state.socPercent ?? 0) / 100.0))

        let displaySpeedFrac: Double
        let displayPowerNorm: Double
        let displaySocFrac: Double
        if isSweeping {
            if p < 0.52 {
                let u = easeInOutCubic(p / 0.52)
                displaySpeedFrac = u
                displayPowerNorm = 0.25 + u * 0.75
                displaySocFrac = u
            } else {
                let u = easeInOutCubic((p - 0.52) / 0.48)
                displaySpeedFrac = 1.0 + (liveSpeedFrac - 1.0) * u
                displayPowerNorm = 1.0 + (livePowerNorm - 1.0) * u
                displaySocFrac = 1.0 + (liveSocFrac - 1.0) * u
            }
        } else {
            displaySpeedFrac = liveSpeedFrac
            displayPowerNorm = livePowerNorm
            displaySocFrac = liveSocFrac
        }

        let isWarmGlow = state.isRedline || rawPower > maxP * 0.65
        let haloRGB: (CGFloat, CGFloat, CGFloat) = isWarmGlow ? (1.0, 0.36, 0.14) : (0.36, 0.52, 1.0)

        // 2.1 左侧大圆速度机械表（导航窗关闭时全幅双圆；开启导航窗时自动右移精排，100% 不被左上导航遮挡）
        let navOn = state.shouldShowNavWindow
        let speedCenter = navOn ? CGPoint(x: 348, y: 242) : CGPoint(x: 236, y: 238)
        let speedR: CGFloat = navOn ? 112 : 136
        drawMechanicalDialShell(center: speedCenter, radius: speedR, haloRGB: haloRGB, in: ctx)

        let speedStart: CGFloat = 135 * .pi / 180
        let speedSweep: CGFloat = 270 * .pi / 180
        let majorSteps = Int(maxDialSpeed / 10.0)
        let totalTicks = majorSteps * 5

        ctx.saveGState()
        for i in 0...totalTicks {
            let frac = CGFloat(i) / CGFloat(totalTicks)
            let ang = speedStart + speedSweep * frac
            let isMajor = (i % 5 == 0)
            let inRed = frac >= 0.80
            let innerR = speedR - (isMajor ? 22 : 14)
            let outerR = speedR - 7
            let p1 = CGPoint(x: speedCenter.x + cos(ang) * innerR, y: speedCenter.y + sin(ang) * innerR)
            let p2 = CGPoint(x: speedCenter.x + cos(ang) * outerR, y: speedCenter.y + sin(ang) * outerR)

            let color: CGColor = inRed
                ? FighterHUDTheme.hudCrimson
                : (isMajor ? FighterHUDTheme.hudWhite : FighterHUDTheme.cgColor(0x94A3B8, alpha: 0.72))
            ctx.setStrokeColor(color)
            ctx.setLineWidth(isMajor ? 2.4 : 1.2)
            ctx.move(to: p1)
            ctx.addLine(to: p2)
            ctx.strokePath()

            if isMajor {
                let val = (i / 5) * 10
                let labelR = speedR - 36
                let lp = CGPoint(x: speedCenter.x + cos(ang) * labelR, y: speedCenter.y + sin(ang) * labelR - 6)
                drawText("\(val)", at: lp, font: FighterHUDTheme.font(.boldDisplay, size: 12), color: inRed ? FighterHUDTheme.hudCrimson : FighterHUDTheme.hudSoftWhite, alignment: .center, in: ctx)
            }
        }
        ctx.restoreGState()

        // 速度表中央数字读数 + 档位提示
        drawText(isSweeping ? "SELF CHECK" : (state.isRedline ? "SPORT MAX" : "READY"), at: CGPoint(x: speedCenter.x, y: speedCenter.y - 46), font: FighterHUDTheme.font(.boldDisplay, size: 11), color: isSweeping ? FighterHUDTheme.hudAmber : FighterHUDTheme.hudEmerald, alignment: .center, in: ctx)
        drawText("\(max(0, state.speedKmh.safeRoundedInt()))", at: CGPoint(x: speedCenter.x, y: speedCenter.y + 24), font: FighterHUDTheme.font(.heavyItalicDisplay, size: 46), color: FighterHUDTheme.hudWhite, alignment: .center, in: ctx)
        drawText("KM/H", at: CGPoint(x: speedCenter.x, y: speedCenter.y + 72), font: FighterHUDTheme.font(.boldDisplay, size: 11.5), color: FighterHUDTheme.hudLabelGray, alignment: .center, in: ctx)

        // 速度表经典拟物激光红针
        drawMechanicalNeedle(center: speedCenter, angle: speedStart + speedSweep * CGFloat(displaySpeedFrac), length: speedR - 18, tail: 22, color: FighterHUDTheme.cgColor(0xFF3B30), in: ctx)

        // 2.2 右侧小圆功率/动能回收机械表（严格位于 xMax <= 614 < 618，100% 避开九号右上卡）
        let powerCenter = navOn ? CGPoint(x: 540, y: 256) : CGPoint(x: 504, y: 214)
        let powerR: CGFloat = navOn ? 72 : 98
        drawMechanicalDialShell(center: powerCenter, radius: powerR, haloRGB: rawPower < -20 ? (0.10, 0.90, 0.56) : haloRGB, in: ctx)

        let pStart: CGFloat = 135 * .pi / 180
        let pSweep: CGFloat = 270 * .pi / 180

        // 绿区回充弧 + 橙红高功率弧
        ctx.saveGState()
        ctx.setLineWidth(5.0)
        ctx.setLineCap(.round)
        ctx.beginPath()
        ctx.addArc(center: powerCenter, radius: powerR - 11, startAngle: pStart, endAngle: pStart + pSweep * 0.24, clockwise: false)
        ctx.setStrokeColor(FighterHUDTheme.hudEmerald)
        ctx.strokePath()

        ctx.beginPath()
        ctx.addArc(center: powerCenter, radius: powerR - 11, startAngle: pStart + pSweep * 0.78, endAngle: pStart + pSweep, clockwise: false)
        ctx.setStrokeColor(FighterHUDTheme.hudCrimson)
        ctx.strokePath()

        for i in 0...20 {
            let frac = CGFloat(i) / 20.0
            let ang = pStart + pSweep * frac
            let isMajor = (i % 5 == 0)
            let p1 = CGPoint(x: powerCenter.x + cos(ang) * (powerR - (isMajor ? 22 : 16)), y: powerCenter.y + sin(ang) * (powerR - (isMajor ? 22 : 16)))
            let p2 = CGPoint(x: powerCenter.x + cos(ang) * (powerR - 8), y: powerCenter.y + sin(ang) * (powerR - 8))
            ctx.setStrokeColor(isMajor ? FighterHUDTheme.hudWhite : FighterHUDTheme.cgColor(0x94A3B8, alpha: 0.65))
            ctx.setLineWidth(isMajor ? 2.0 : 1.1)
            ctx.move(to: p1)
            ctx.addLine(to: p2)
            ctx.strokePath()
        }
        ctx.restoreGState()

        drawText("CHG", at: CGPoint(x: powerCenter.x - powerR * 0.44, y: powerCenter.y + powerR * 0.44), font: FighterHUDTheme.font(.boldDisplay, size: navOn ? 8.5 : 10), color: FighterHUDTheme.hudEmerald, alignment: .center, in: ctx)
        drawText("PWR", at: CGPoint(x: powerCenter.x + powerR * 0.44, y: powerCenter.y + powerR * 0.44), font: FighterHUDTheme.font(.boldDisplay, size: navOn ? 8.5 : 10), color: FighterHUDTheme.hudCrimson, alignment: .center, in: ctx)

        let powerReadout = state.powerWatts.map { "\($0) W" } ?? "-- W"
        drawText(powerReadout, at: CGPoint(x: powerCenter.x, y: powerCenter.y + powerR * 0.28), font: FighterHUDTheme.font(.boldDisplay, size: navOn ? 14 : 17), color: rawPower < -20 ? FighterHUDTheme.hudEmerald : FighterHUDTheme.hudSoftWhite, alignment: .center, in: ctx)

        drawMechanicalNeedle(center: powerCenter, angle: pStart + pSweep * CGFloat(displayPowerNorm), length: powerR - 18, tail: 16, color: rawPower < -20 ? FighterHUDTheme.hudEmerald : FighterHUDTheme.cgColor(0xFF8A2B), in: ctx)

        // 2.3 右下汽车油表风格电量尺（E — 1/2 — F），严格在 y: 292..372（九号右上卡 y<=272 下方）
        drawFuelStyleBatteryScale(state: state, displaySocFrac: displaySocFrac, in: ctx)

        // 2.4 底部经典 5 列行程栏 + 极速/时间
        drawTwinDialFooter(state: state, in: ctx)
    }

    private func drawMechanicalDialShell(center: CGPoint, radius: CGFloat, haloRGB: (CGFloat, CGFloat, CGFloat), in ctx: CGContext) {
        ctx.saveGState()
        let glow = [
            FighterHUDTheme.lerpColor(haloRGB, haloRGB, t: 0, alpha: 0.24),
            FighterHUDTheme.cgColor(0x000000, alpha: 0.0)
        ] as CFArray
        if let g = CGGradient(colorsSpace: colorSpace, colors: glow, locations: [0.65, 1.0]) {
            ctx.drawRadialGradient(g, startCenter: center, startRadius: radius * 0.65, endCenter: center, endRadius: radius + 24, options: [])
        }
        // 表盘深炭底
        let dialRect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
        ctx.setFillColor(FighterHUDTheme.cgColor(0x0B0F17, alpha: 0.96))
        ctx.fillEllipse(in: dialRect)
        // 金属拉丝双圈外框
        ctx.setStrokeColor(FighterHUDTheme.cgColor(0x94A3B8, alpha: 0.62))
        ctx.setLineWidth(3.0)
        ctx.strokeEllipse(in: dialRect)
        ctx.setStrokeColor(FighterHUDTheme.lerpColor(haloRGB, haloRGB, t: 0, alpha: 0.55))
        ctx.setLineWidth(1.4)
        ctx.strokeEllipse(in: dialRect.insetBy(dx: 5, dy: 5))
        ctx.restoreGState()
    }

    private func drawMechanicalNeedle(center: CGPoint, angle: CGFloat, length: CGFloat, tail: CGFloat, color: CGColor, in ctx: CGContext) {
        ctx.saveGState()
        let tip = CGPoint(x: center.x + cos(angle) * length, y: center.y + sin(angle) * length)
        let back = CGPoint(x: center.x - cos(angle) * tail, y: center.y - sin(angle) * tail)
        let perp = CGPoint(x: -sin(angle) * 3.8, y: cos(angle) * 3.8)

        let path = CGMutablePath()
        path.move(to: tip)
        path.addLine(to: CGPoint(x: center.x + perp.x, y: center.y + perp.y))
        path.addLine(to: back)
        path.addLine(to: CGPoint(x: center.x - perp.x, y: center.y - perp.y))
        path.closeSubpath()

        ctx.addPath(path)
        ctx.setStrokeColor(color.copy(alpha: 0.30) ?? color)
        ctx.setLineWidth(4.0)
        ctx.strokePath()

        ctx.addPath(path)
        ctx.setFillColor(color)
        ctx.fillPath()

        // 中心金属轴帽
        ctx.setFillColor(FighterHUDTheme.cgColor(0x1E293B))
        ctx.fillEllipse(in: CGRect(x: center.x - 10, y: center.y - 10, width: 20, height: 20))
        ctx.setStrokeColor(FighterHUDTheme.cgColor(0xCBD5E1, alpha: 0.85))
        ctx.setLineWidth(1.6)
        ctx.strokeEllipse(in: CGRect(x: center.x - 10, y: center.y - 10, width: 20, height: 20))
        ctx.restoreGState()
    }

    private func drawFuelStyleBatteryScale(state: HUDRenderState, displaySocFrac: Double, in ctx: CGContext) {
        let box = CGRect(x: 626, y: 292, width: 202, height: 80)
        ctx.saveGState()
        let cardPath = CGPath(roundedRect: box, cornerWidth: 12, cornerHeight: 12, transform: nil)
        ctx.addPath(cardPath)
        ctx.setFillColor(FighterHUDTheme.cgColor(0x0D131F, alpha: 0.90))
        ctx.fillPath()
        ctx.addPath(cardPath)
        ctx.setStrokeColor(FighterHUDTheme.cgColor(0x334155, alpha: 0.65))
        ctx.setLineWidth(1.0)
        ctx.strokePath()
        ctx.restoreGState()

        let socText = state.socPercent.map { "\($0)%" } ?? "--%"
        let rangeText = state.estimatedRangeKm.map { String(format: "续航 %.0f km", $0) } ?? "续航 -- km"
        drawText("电量 \(socText)", at: CGPoint(x: box.minX + 12, y: box.minY + 10), font: FighterHUDTheme.font(.boldDisplay, size: 15), color: FighterHUDTheme.hudWhite, alignment: .left, in: ctx)
        drawText(rangeText, at: CGPoint(x: box.maxX - 12, y: box.minY + 12), font: FighterHUDTheme.font(.semiboldUI, size: 12), color: FighterHUDTheme.hudSubtext, alignment: .right, in: ctx)

        // E — 1/2 — F 刻度标尺
        let barLeft = box.minX + 18
        let barRight = box.maxX - 18
        let barY = box.minY + 46
        let barW = barRight - barLeft

        ctx.saveGState()
        for i in 0...8 {
            let f = CGFloat(i) / 8.0
            let x = barLeft + barW * f
            let tall = (i == 0 || i == 4 || i == 8)
            ctx.setStrokeColor(i <= 1 ? FighterHUDTheme.hudCrimson : FighterHUDTheme.cgColor(0xCBD5E1, alpha: tall ? 0.9 : 0.45))
            ctx.setLineWidth(tall ? 2.0 : 1.2)
            ctx.move(to: CGPoint(x: x, y: barY - (tall ? 8 : 5)))
            ctx.addLine(to: CGPoint(x: x, y: barY + 2))
            ctx.strokePath()
        }
        // 红白三角指示针
        let px = barLeft + barW * CGFloat(max(0.0, min(1.0, displaySocFrac)))
        let tri = CGMutablePath()
        tri.move(to: CGPoint(x: px, y: barY - 12))
        tri.addLine(to: CGPoint(x: px - 5.5, y: barY - 2))
        tri.addLine(to: CGPoint(x: px + 5.5, y: barY - 2))
        tri.closeSubpath()
        ctx.addPath(tri)
        ctx.setFillColor(displaySocFrac <= 0.2 ? FighterHUDTheme.hudCrimson : FighterHUDTheme.hudEmerald)
        ctx.fillPath()
        ctx.restoreGState()

        drawText("E", at: CGPoint(x: barLeft, y: barY + 8), font: FighterHUDTheme.font(.boldDisplay, size: 11), color: FighterHUDTheme.hudCrimson, alignment: .center, in: ctx)
        drawText("1/2", at: CGPoint(x: (barLeft + barRight) * 0.5, y: barY + 8), font: FighterHUDTheme.font(.boldDisplay, size: 10.5), color: FighterHUDTheme.hudSubtext, alignment: .center, in: ctx)
        drawText("F", at: CGPoint(x: barRight, y: barY + 8), font: FighterHUDTheme.font(.boldDisplay, size: 11), color: FighterHUDTheme.hudWhite, alignment: .center, in: ctx)
    }

    private func drawTwinDialFooter(state: HUDRenderState, in ctx: CGContext) {
        let yBase: CGFloat = 396
        ctx.saveGState()
        ctx.setFillColor(FighterHUDTheme.cgColor(0xFFFFFF, alpha: 0.10))
        ctx.fill(CGRect(x: 24, y: yBase - 6, width: 800, height: 1.0))
        ctx.restoreGState()

        let mins = max(0, (state.rideDurationSeconds / 60.0).safeRoundedInt())
        let items: [(String, String, CGFloat)] = [
            ("单次里程", String(format: "%.1f km", state.tripDistanceKm), 104),
            ("骑行时长", "\(mins) min", 268),
            ("平均速度", String(format: "%.0f km/h", state.avgSpeedKmh), 424),
            ("本程极速", String(format: "%.0f km/h", state.maxSpeedKmh), 584),
            ("当前时间", Self.formatHHMM(state.timestamp), 748)
        ]
        for (title, val, cx) in items {
            drawText(title, at: CGPoint(x: cx, y: yBase + 2), font: FighterHUDTheme.font(.mediumUI, size: 11), color: FighterHUDTheme.hudLabelGray, alignment: .center, in: ctx)
            drawText(val, at: CGPoint(x: cx, y: yBase + 20), font: FighterHUDTheme.font(.boldDisplay, size: 17), color: FighterHUDTheme.hudWhite, alignment: .center, in: ctx)
        }
    }

    // MARK: - 3. 全主题通用「实时功率波形浮窗」

    func drawPowerWaveformOverlay(state: HUDRenderState, in ctx: CGContext) {
        // 严格避开九号右上卡（y<=272）与底栏（y>=390）
        let rect = CGRect(x: 604, y: 282, width: 230, height: 100)
        ctx.saveGState()
        let path = CGPath(roundedRect: rect, cornerWidth: 14, cornerHeight: 14, transform: nil)
        ctx.addPath(path)
        ctx.setFillColor(FighterHUDTheme.cgColor(0x070D19, alpha: 0.88))
        ctx.fillPath()
        ctx.addPath(path)
        ctx.setStrokeColor(FighterHUDTheme.cgColor(0x38BDF8, alpha: 0.42))
        ctx.setLineWidth(1.1)
        ctx.strokePath()
        ctx.restoreGState()

        let curW = state.powerWatts ?? 0
        let isRegen = curW < -20
        let curStr = state.powerWatts.map { String(format: "%.1f kW", Double($0) / 1000.0) } ?? "-- kW"
        let peakStr = String(format: "峰值 %.1f", Double(state.peakPowerWatts) / 1000.0)

        drawText("POWER 实时波形", at: CGPoint(x: rect.minX + 10, y: rect.minY + 7), font: FighterHUDTheme.font(.boldDisplay, size: 10.5), color: FighterHUDTheme.hudLabelGray, alignment: .left, in: ctx)
        drawText(curStr, at: CGPoint(x: rect.maxX - 10, y: rect.minY + 6), font: FighterHUDTheme.font(.boldDisplay, size: 13.5), color: isRegen ? FighterHUDTheme.hudEmerald : FighterHUDTheme.hudCyan, alignment: .right, in: ctx)

        // 波形绘制区域
        let plot = CGRect(x: rect.minX + 10, y: rect.minY + 28, width: rect.width - 20, height: 50)
        let maxP = max(1200.0, state.maxPowerWatts)
        let minP = -max(600.0, state.maxRegenWatts)
        let span = maxP - minP
        let zeroY = plot.maxY - CGFloat((0.0 - minP) / span) * plot.height

        ctx.saveGState()
        // 零线虚线
        ctx.setStrokeColor(FighterHUDTheme.cgColor(0x64748B, alpha: 0.45))
        ctx.setLineWidth(0.9)
        ctx.setLineDash(phase: 0, lengths: [3, 3])
        ctx.move(to: CGPoint(x: plot.minX, y: zeroY))
        ctx.addLine(to: CGPoint(x: plot.maxX, y: zeroY))
        ctx.strokePath()
        ctx.setLineDash(phase: 0, lengths: [])

        let samples = state.powerHistoryWatts.isEmpty ? [curW] : state.powerHistoryWatts
        if samples.count >= 2 {
            let linePath = CGMutablePath()
            let fillPath = CGMutablePath()
            let stepX = plot.width / CGFloat(max(1, samples.count - 1))
            for (i, w) in samples.enumerated() {
                let clamped = max(minP, min(maxP, Double(w)))
                let x = plot.minX + CGFloat(i) * stepX
                let y = plot.maxY - CGFloat((clamped - minP) / span) * plot.height
                if i == 0 {
                    linePath.move(to: CGPoint(x: x, y: y))
                    fillPath.move(to: CGPoint(x: x, y: zeroY))
                    fillPath.addLine(to: CGPoint(x: x, y: y))
                } else {
                    linePath.addLine(to: CGPoint(x: x, y: y))
                    fillPath.addLine(to: CGPoint(x: x, y: y))
                }
                if i == samples.count - 1 {
                    fillPath.addLine(to: CGPoint(x: x, y: zeroY))
                    fillPath.closeSubpath()
                }
            }
            let strokeColor = isRegen ? FighterHUDTheme.hudEmerald : (Double(curW) >= maxP * 0.78 ? FighterHUDTheme.hudCrimson : FighterHUDTheme.cgColor(0x38BDF8))
            ctx.addPath(fillPath)
            ctx.setFillColor(isRegen ? FighterHUDTheme.cgColor(0x18E88A, alpha: 0.22) : FighterHUDTheme.cgColor(0x38BDF8, alpha: 0.22))
            ctx.fillPath()

            ctx.addPath(linePath)
            ctx.setStrokeColor(strokeColor)
            ctx.setLineWidth(2.0)
            ctx.setLineJoin(.round)
            ctx.setLineCap(.round)
            ctx.strokePath()
        }
        ctx.restoreGState()

        drawText(peakStr, at: CGPoint(x: rect.minX + 10, y: rect.maxY - 17), font: FighterHUDTheme.font(.mediumUI, size: 10), color: FighterHUDTheme.hudSubtext, alignment: .left, in: ctx)
        drawText("回充 \(state.peakRegenWatts)W", at: CGPoint(x: rect.maxX - 10, y: rect.maxY - 17), font: FighterHUDTheme.font(.mediumUI, size: 10), color: FighterHUDTheme.hudEmerald, alignment: .right, in: ctx)
    }

    private func easeInOutCubic(_ t: Double) -> Double {
        let x = max(0.0, min(1.0, t))
        return x < 0.5 ? 4 * x * x * x : 1 - pow(-2 * x + 2, 3) / 2
    }
}

private extension FighterHUDTheme {
    static func lerpTuple(_ a: (CGFloat, CGFloat, CGFloat), _ b: (CGFloat, CGFloat, CGFloat), t: CGFloat) -> (CGFloat, CGFloat, CGFloat) {
        let c = max(0, min(1, t))
        return (a.0 + (b.0 - a.0) * c, a.1 + (b.1 - a.1) * c, a.2 + (b.2 - a.2) * c)
    }
}
