import CoreGraphics
import CoreText
import Foundation

/// 7 套核心汽车/重机/亮色主题（借鉴 NinebotDash 1.6.5 响应式槽位与高对比规范重写）：
/// 1. `gtCockpit`（超跑导航）
/// 2. `bmwMSport`（宝马 M 导航）
/// 3. `ducatiTrack`（杜卡迪赛道）
/// 4. `kinetikRed`（动能竞速）
/// 5. `daylightPro`（极简高亮 · 亮色底板 + 亮色避让窗）
/// 6. `pureGT`（纯血超跑）
/// 7. `scuderiaYellow`（跃马黄表）
extension FighterHUDRenderer {

    // MARK: - 2. GT Cockpit Nav (超跑导航)

    func drawGTCockpitNavTheme(state: HUDRenderState, in ctx: CGContext) {
        let palette = FighterHUDTheme.palette(for: state)
        let stage = HUDResponsiveStage.resolve(for: state)
        let speedFrac = CGFloat(min(1.0, max(0.0, state.speedKmh.finiteOr(0) / Double(state.maxSpeedScale.rawValue))))
        let pInfo = formattedPowerReadout(state)

        // 左侧圆形超跑雷达/街景导航
        if state.shouldShowNavWindow {
            let navCircle = CGRect(x: stage.navSlot.minX + 6, y: stage.navSlot.minY, width: 204, height: 204)
            drawFramelessNavViewport(state: state, rect: navCircle, palette: palette, isCircular: true, in: ctx)
        }

        // 中央金属表圈超大机械速度表盘（避开顶部与右侧安全区）
        let dialCenter = CGPoint(x: stage.heroCenterX, y: 192)
        let dialRadius: CGFloat = state.shouldShowNavWindow ? 126 : 138

        ctx.saveGState()
        // 金属拉丝双圈外环
        ctx.setStrokeColor(FighterHUDTheme.cgColor(0x475569, alpha: 0.72))
        ctx.setLineWidth(3.0)
        ctx.strokeEllipse(in: CGRect(x: dialCenter.x - dialRadius - 10, y: dialCenter.y - dialRadius - 10, width: (dialRadius + 10) * 2, height: (dialRadius + 10) * 2))
        ctx.setFillColor(palette.surfaceFill)
        ctx.fillEllipse(in: CGRect(x: dialCenter.x - dialRadius - 6, y: dialCenter.y - dialRadius - 6, width: (dialRadius + 6) * 2, height: (dialRadius + 6) * 2))
        ctx.restoreGState()

        drawPrecisionArcGauge(
            center: dialCenter,
            radius: dialRadius - 6,
            startDeg: 140,
            sweepDeg: 260,
            fraction: speedFrac,
            trackWidth: 9.0,
            majorTicks: 8,
            redlineStart: 0.80,
            activeColor: state.isRedline ? palette.accentDanger : palette.accentPrimary,
            palette: palette,
            drawNeedle: true,
            needleColor: palette.accentPrimary,
            in: ctx
        )

        drawText("GT COCKPIT", at: CGPoint(x: dialCenter.x, y: dialCenter.y - 68), font: FighterHUDTheme.font(.boldDisplay, size: 11), color: palette.accentSecondary, alignment: .center, in: ctx)
        drawText("\(max(0, state.speedKmh.safeRoundedInt()))", at: CGPoint(x: dialCenter.x, y: dialCenter.y - 42), font: FighterHUDTheme.font(.heavyItalicDisplay, size: 84), color: palette.textPrimary, alignment: .center, in: ctx)
        drawText("KM/H", at: CGPoint(x: dialCenter.x, y: dialCenter.y + 48), font: FighterHUDTheme.font(.boldDisplay, size: 12), color: palette.textMuted, alignment: .center, in: ctx)

        // 下方水平分段功率条 + G 值条
        let peakFrac = CGFloat(min(1.0, max(0.0, Double(state.peakPowerWatts) / effectiveOutputScaleWatts(state))))
        drawSegmentedEnergyBar(
            rect: CGRect(x: 24, y: 344, width: state.showPowerWaveformCard ? 560 : 800, height: 14),
            segments: 26,
            fraction: pInfo.fraction,
            peakFraction: peakFrac,
            isRegen: pInfo.isRegen,
            slanted: true,
            palette: palette,
            in: ctx
        )
        drawCompactGForceStrip(state: state, centerX: stage.heroCenterX, y: 380, halfWidth: 90, palette: palette, in: ctx)
        drawReactiveFooterBar(state: state, palette: palette, in: ctx)
    }

    // MARK: - 3. BMW M-Sport Nav (宝马 M 导航)

    func drawBMWMSportTheme(state: HUDRenderState, in ctx: CGContext) {
        let palette = FighterHUDTheme.palette(for: state)
        let stage = HUDResponsiveStage.resolve(for: state)
        let pInfo = formattedPowerReadout(state)
        let peakFrac = CGFloat(min(1.0, max(0.0, Double(state.peakPowerWatts) / effectiveOutputScaleWatts(state))))

        if state.shouldShowNavWindow {
            drawFramelessNavViewport(state: state, rect: stage.navSlot, palette: palette, isCircular: false, in: ctx)
        }

        // M 三色标志斜杠（位于安全区中轴上方）
        let heroX = stage.heroCenterX
        let stripeColors: [CGColor] = [
            FighterHUDTheme.cgColor(0x00A8FF),
            FighterHUDTheme.cgColor(0x1D4ED8),
            FighterHUDTheme.cgColor(0xE11D48)
        ]
        ctx.saveGState()
        for (idx, col) in stripeColors.enumerated() {
            let sx = heroX - 42 + CGFloat(idx) * 14
            let p = CGMutablePath()
            p.move(to: CGPoint(x: sx + 8, y: 58))
            p.addLine(to: CGPoint(x: sx + 18, y: 58))
            p.addLine(to: CGPoint(x: sx + 10, y: 74))
            p.addLine(to: CGPoint(x: sx, y: 74))
            p.closeSubpath()
            ctx.addPath(p)
            ctx.setFillColor(col)
            ctx.fillPath()
        }
        ctx.restoreGState()
        drawText("M-SPORT", at: CGPoint(x: heroX + 12, y: 59), font: FighterHUDTheme.font(.boldItalicUI, size: 13), color: palette.textSecondary, alignment: .left, in: ctx)

        // 中央大号 M 斜体速度
        drawText("\(max(0, state.speedKmh.safeRoundedInt()))", at: CGPoint(x: heroX, y: 84), font: FighterHUDTheme.font(.heavyItalicDisplay, size: 128), color: state.isRedline ? palette.accentDanger : palette.textPrimary, alignment: .center, in: ctx)
        drawText("KM/H", at: CGPoint(x: heroX, y: 218), font: FighterHUDTheme.font(.boldItalicUI, size: 13), color: palette.accentPrimary, alignment: .center, in: ctx)

        // 标志性 M 折线爬坡功率带（24 段递增阶梯块）
        let rampLeft: CGFloat = 28
        let rampWidth: CGFloat = state.showPowerWaveformCard ? 556 : 792
        let blocks = 24
        let gap: CGFloat = 3.5
        let blockW = (rampWidth - CGFloat(blocks - 1) * gap) / CGFloat(blocks)
        let baseY: CGFloat = 354

        let peakBlockIdx = peakFrac > 0.05 ? min(blocks - 1, max(0, Int(ceil(peakFrac * CGFloat(blocks))) - 1)) : -1
        ctx.saveGState()
        for i in 0..<blocks {
            let t = CGFloat(i) / CGFloat(blocks - 1)
            let h: CGFloat = 14 + pow(t, 1.35) * 44
            let x = rampLeft + CGFloat(i) * (blockW + gap)
            let lit = t <= pInfo.fraction + 0.01 && pInfo.fraction > 0.01
            let isPeak = (i == peakBlockIdx)

            let path = CGMutablePath()
            path.move(to: CGPoint(x: x + 6, y: baseY - h))
            path.addLine(to: CGPoint(x: x + blockW + 6, y: baseY - h))
            path.addLine(to: CGPoint(x: x + blockW, y: baseY))
            path.addLine(to: CGPoint(x: x, y: baseY))
            path.closeSubpath()

            let col: CGColor
            if lit {
                if pInfo.isRegen { col = palette.accentRegen }
                else if t >= 0.80 { col = FighterHUDTheme.cgColor(0xE11D48) }
                else if t >= 0.52 { col = FighterHUDTheme.cgColor(0x2563EB) }
                else { col = FighterHUDTheme.cgColor(0x00A8FF) }
            } else if isPeak {
                col = palette.textPrimary
            } else {
                col = t >= 0.80 ? (palette.isDark ? FighterHUDTheme.cgColor(0x3B1420) : FighterHUDTheme.cgColor(0xFECDD3)) : palette.trackFill
            }
            ctx.addPath(path)
            ctx.setFillColor(col)
            ctx.fillPath()
        }
        ctx.restoreGState()

        // 爬坡左侧功率大字读数
        drawText("\(pInfo.value) W", at: CGPoint(x: 34, y: 282), font: FighterHUDTheme.font(.heavyItalicDisplay, size: 32), color: powerColor(isRegen: pInfo.isRegen, fraction: pInfo.fraction, hasPower: state.powerWatts != nil, palette: palette), alignment: .left, in: ctx)
        drawCompactGForceStrip(state: state, centerX: heroX, y: 380, halfWidth: 90, palette: palette, in: ctx)
        drawReactiveFooterBar(state: state, palette: palette, in: ctx)
    }

    // MARK: - 4. Ducati Track (杜卡迪赛道)

    func drawDucatiTrackTheme(state: HUDRenderState, in ctx: CGContext) {
        let palette = FighterHUDTheme.palette(for: state)
        let stage = HUDResponsiveStage.resolve(for: state)
        let pInfo = formattedPowerReadout(state)
        let peakFrac = CGFloat(min(1.0, max(0.0, Double(state.peakPowerWatts) / effectiveOutputScaleWatts(state))))
        let heroX = stage.heroCenterX

        if state.shouldShowNavWindow {
            drawFramelessNavViewport(state: state, rect: stage.navSlot, palette: palette, isCircular: false, in: ctx)
        }

        // 顶部 22 格赛车换挡 LED 功率条（位于安全中央带 y = 58..76）
        let ledLeft: CGFloat = stage.navActive ? 236 : 32
        let ledRight: CGFloat = stage.rightKeepoutActive ? 606 : 816
        drawSegmentedEnergyBar(
            rect: CGRect(x: ledLeft, y: 58, width: ledRight - ledLeft, height: 18),
            segments: 22,
            fraction: pInfo.fraction,
            peakFraction: peakFrac,
            isRegen: pInfo.isRegen,
            slanted: true,
            palette: palette,
            in: ctx
        )

        // 赛道极速大数字
        drawText("\(max(0, state.speedKmh.safeRoundedInt()))", at: CGPoint(x: heroX, y: 88), font: FighterHUDTheme.font(.heavyItalicDisplay, size: 132), color: state.isRedline ? palette.accentDanger : palette.textPrimary, alignment: .center, in: ctx)
        drawText("TRACK EVO · KM/H", at: CGPoint(x: heroX, y: 226), font: FighterHUDTheme.font(.boldDisplay, size: 12), color: palette.accentPrimary, alignment: .center, in: ctx)

        // 中下部赛道遥测卡片（左：实时功率 W；中：G-Force；右：电量/电压）
        let cardW: CGFloat = state.showPowerWaveformCard ? 556 : 792
        let cardRect = CGRect(x: 28, y: 286, width: cardW, height: 108)
        ctx.saveGState()
        let path = CGPath(roundedRect: cardRect, cornerWidth: 14, cornerHeight: 14, transform: nil)
        ctx.addPath(path)
        ctx.setFillColor(palette.surfaceFill)
        ctx.fillPath()
        ctx.addPath(path)
        ctx.setStrokeColor(palette.surfaceStroke)
        ctx.setLineWidth(1.5)
        ctx.strokePath()
        ctx.restoreGState()

        drawText("OUTPUT POWER", at: CGPoint(x: cardRect.minX + 18, y: cardRect.minY + 14), font: FighterHUDTheme.font(.semiboldUI, size: 11), color: palette.textMuted, alignment: .left, in: ctx)
        drawText("\(pInfo.value) W", at: CGPoint(x: cardRect.minX + 18, y: cardRect.minY + 34), font: FighterHUDTheme.font(.heavyItalicDisplay, size: 40), color: powerColor(isRegen: pInfo.isRegen, fraction: pInfo.fraction, hasPower: state.powerWatts != nil, palette: palette), alignment: .left, in: ctx)
        drawText("PEAK \(state.peakPowerWatts)W", at: CGPoint(x: cardRect.minX + 18, y: cardRect.maxY - 24), font: FighterHUDTheme.font(.semiboldUI, size: 11.5), color: palette.textSecondary, alignment: .left, in: ctx)

        drawCompactGForceStrip(state: state, centerX: cardRect.maxX - 150, y: cardRect.midY - 6, halfWidth: 82, palette: palette, in: ctx)
        drawReactiveFooterBar(state: state, palette: palette, in: ctx)
    }

    // MARK: - 5. Kinetik Red (动能竞速)

    func drawKinetikRedTheme(state: HUDRenderState, in ctx: CGContext) {
        let palette = FighterHUDTheme.palette(for: state)
        let stage = HUDResponsiveStage.resolve(for: state)
        let pInfo = formattedPowerReadout(state)
        let heroX = stage.heroCenterX

        if state.shouldShowNavWindow {
            drawFramelessNavViewport(state: state, rect: stage.navSlot, palette: palette, isCircular: false, in: ctx)
        }

        // 240° 开放动能功率主弧包裹大速度
        let arcCenter = CGPoint(x: heroX, y: 202)
        let arcRadius: CGFloat = state.shouldShowNavWindow ? 132 : 142
        drawPrecisionArcGauge(
            center: arcCenter,
            radius: arcRadius,
            startDeg: 150,
            sweepDeg: 240,
            fraction: pInfo.fraction,
            trackWidth: 13.0,
            majorTicks: 10,
            redlineStart: 0.78,
            activeColor: pInfo.isRegen ? palette.accentRegen : palette.accentPrimary,
            palette: palette,
            drawNeedle: false,
            in: ctx
        )

        drawText("KINETIK", at: CGPoint(x: arcCenter.x, y: arcCenter.y - 78), font: FighterHUDTheme.font(.boldItalicUI, size: 12), color: palette.accentPrimary, alignment: .center, in: ctx)
        drawText("\(max(0, state.speedKmh.safeRoundedInt()))", at: CGPoint(x: arcCenter.x, y: arcCenter.y - 54), font: FighterHUDTheme.font(.heavyItalicDisplay, size: 108), color: palette.textPrimary, alignment: .center, in: ctx)
        drawText("KM/H", at: CGPoint(x: arcCenter.x, y: arcCenter.y + 58), font: FighterHUDTheme.font(.boldDisplay, size: 12.5), color: palette.textMuted, alignment: .center, in: ctx)

        // 下方实时功率大读数 + G 值条
        drawText("\(pInfo.value) W", at: CGPoint(x: arcCenter.x, y: 310), font: FighterHUDTheme.font(.boldDisplay, size: 28), color: powerColor(isRegen: pInfo.isRegen, fraction: pInfo.fraction, hasPower: state.powerWatts != nil, palette: palette), alignment: .center, in: ctx)
        drawCompactGForceStrip(state: state, centerX: arcCenter.x, y: 374, halfWidth: 92, palette: palette, in: ctx)
        drawReactiveFooterBar(state: state, palette: palette, in: ctx)
    }

    // MARK: - 6. Daylight Pro (极简高亮 · 亮色背景 + 亮色避让窗，绝不变黑)

    func drawDaylightProTheme(state: HUDRenderState, in ctx: CGContext) {
        let palette = FighterHUDTheme.palette(for: state)
        let stage = HUDResponsiveStage.resolve(for: state)
        let pInfo = formattedPowerReadout(state)
        let peakFrac = CGFloat(min(1.0, max(0.0, Double(state.peakPowerWatts) / effectiveOutputScaleWatts(state))))

        // 亮色主题左侧洁白导航视口（自动匹配亮色高德地图与深黑高对比字体）
        if state.shouldShowNavWindow {
            drawFramelessNavViewport(state: state, rect: stage.navSlot, palette: palette, isCircular: false, in: ctx)
        }

        // 中央纯白浮动速度主卡片（干净高对比，烈日防反光）
        let heroCardW: CGFloat = stage.navActive ? 364 : 566
        let heroCardX: CGFloat = stage.navActive ? 236 : 24
        let heroCardRect = CGRect(x: heroCardX, y: 58, width: heroCardW, height: 212)
        ctx.saveGState()
        let heroPath = CGPath(roundedRect: heroCardRect, cornerWidth: 18, cornerHeight: 18, transform: nil)
        ctx.addPath(heroPath)
        ctx.setFillColor(palette.surfaceFill)
        ctx.fillPath()
        ctx.addPath(heroPath)
        ctx.setStrokeColor(palette.surfaceStroke)
        ctx.setLineWidth(1.5)
        ctx.strokePath()
        ctx.restoreGState()

        // 顶部蓝色极细指示条
        ctx.saveGState()
        ctx.setFillColor(state.isRedline ? palette.accentDanger : palette.accentPrimary)
        ctx.fill(CGRect(x: heroCardRect.midX - 44, y: heroCardRect.minY + 10, width: 88, height: 3.5))
        ctx.restoreGState()

        // 深墨黑超大速度数字（最高日光可读性）
        drawText("\(max(0, state.speedKmh.safeRoundedInt()))", at: CGPoint(x: heroCardRect.midX, y: heroCardRect.minY + 26), font: FighterHUDTheme.font(.heavyItalicDisplay, size: 126), color: state.isRedline ? palette.accentDanger : palette.textPrimary, alignment: .center, in: ctx)
        drawText("KM/H", at: CGPoint(x: heroCardRect.midX, y: heroCardRect.minY + 162), font: FighterHUDTheme.font(.boldDisplay, size: 13), color: palette.textMuted, alignment: .center, in: ctx)

        if state.bmsHasAlarm {
            drawText("⚠ BMS 保护告警", at: CGPoint(x: heroCardRect.midX, y: heroCardRect.maxY - 22), font: FighterHUDTheme.font(.boldDisplay, size: 11.5), color: palette.accentDanger, alignment: .center, in: ctx)
        }

        // 中下部纯白功率与 G-Force 遥测卡片
        let midCardW: CGFloat = state.showPowerWaveformCard ? 572 : 800
        let midCardRect = CGRect(x: 24, y: 284, width: midCardW, height: 112)
        ctx.saveGState()
        let midPath = CGPath(roundedRect: midCardRect, cornerWidth: 16, cornerHeight: 16, transform: nil)
        ctx.addPath(midPath)
        ctx.setFillColor(palette.surfaceFill)
        ctx.fillPath()
        ctx.addPath(midPath)
        ctx.setStrokeColor(palette.surfaceStroke)
        ctx.setLineWidth(1.5)
        ctx.strokePath()
        ctx.restoreGState()

        drawText(pInfo.isRegen ? "动能回收" : "实时功率", at: CGPoint(x: midCardRect.minX + 18, y: midCardRect.minY + 14), font: FighterHUDTheme.font(.semiboldUI, size: 11.5), color: palette.textMuted, alignment: .left, in: ctx)
        drawText("\(pInfo.value) W", at: CGPoint(x: midCardRect.minX + 18, y: midCardRect.minY + 32), font: FighterHUDTheme.font(.boldDisplay, size: 34), color: powerColor(isRegen: pInfo.isRegen, fraction: pInfo.fraction, hasPower: state.powerWatts != nil, palette: palette), alignment: .left, in: ctx)
        drawSegmentedEnergyBar(
            rect: CGRect(x: midCardRect.minX + 18, y: midCardRect.maxY - 24, width: midCardRect.width - 36, height: 12),
            segments: 24,
            fraction: pInfo.fraction,
            peakFraction: peakFrac,
            isRegen: pInfo.isRegen,
            slanted: false,
            palette: palette,
            in: ctx
        )
        drawCompactGForceStrip(state: state, centerX: midCardRect.maxX - 146, y: midCardRect.minY + 36, halfWidth: 74, palette: palette, in: ctx)

        drawReactiveFooterBar(state: state, palette: palette, in: ctx)
    }

    // MARK: - 7. Pure GT (纯血超跑双表)

    func drawPureGTTheme(state: HUDRenderState, in ctx: CGContext) {
        let palette = FighterHUDTheme.palette(for: state)
        let speedFrac = CGFloat(min(1.0, max(0.0, state.speedKmh.finiteOr(0) / Double(state.maxSpeedScale.rawValue))))
        let pInfo = formattedPowerReadout(state)
        let rightKeepout = state.safeAreaMode == .ninebotAvoidance

        // 避让区感知双圆盘：九号避让模式下两表严格落于 x <= 604，零裁切
        let leftCenter: CGPoint
        let leftRadius: CGFloat
        let rightCenter: CGPoint
        let rightRadius: CGFloat
        if state.shouldShowNavWindow {
            leftCenter = CGPoint(x: 424, y: 186)
            leftRadius = 124
            rightCenter = CGPoint(x: 716, y: 334)
            rightRadius = 62
        } else if rightKeepout {
            leftCenter = CGPoint(x: 204, y: 214)
            leftRadius = 136
            rightCenter = CGPoint(x: 484, y: 224)
            rightRadius = 114
        } else {
            leftCenter = CGPoint(x: 254, y: 214)
            leftRadius = 142
            rightCenter = CGPoint(x: 594, y: 214)
            rightRadius = 136
        }

        // 主速度金属双圈大表
        drawPrecisionArcGauge(
            center: leftCenter,
            radius: leftRadius,
            startDeg: 135,
            sweepDeg: 270,
            fraction: speedFrac,
            trackWidth: 10.0,
            majorTicks: 10,
            redlineStart: 0.80,
            activeColor: state.isRedline ? palette.accentDanger : palette.accentPrimary,
            palette: palette,
            drawNeedle: true,
            needleColor: palette.accentPrimary,
            in: ctx
        )
        drawText("PURE GT", at: CGPoint(x: leftCenter.x, y: leftCenter.y - 68), font: FighterHUDTheme.font(.boldDisplay, size: 11), color: palette.accentSecondary, alignment: .center, in: ctx)
        drawText("\(max(0, state.speedKmh.safeRoundedInt()))", at: CGPoint(x: leftCenter.x, y: leftCenter.y - 44), font: FighterHUDTheme.font(.heavyItalicDisplay, size: 84), color: palette.textPrimary, alignment: .center, in: ctx)
        drawText("KM/H", at: CGPoint(x: leftCenter.x, y: leftCenter.y + 46), font: FighterHUDTheme.font(.boldDisplay, size: 12), color: palette.textMuted, alignment: .center, in: ctx)

        // 右侧功率副表（避开波形浮窗）
        if !state.showPowerWaveformCard {
            drawPrecisionArcGauge(
                center: rightCenter,
                radius: rightRadius,
                startDeg: 140,
                sweepDeg: 260,
                fraction: pInfo.fraction,
                trackWidth: state.shouldShowNavWindow ? 7.0 : 9.0,
                majorTicks: 8,
                redlineStart: 0.78,
                activeColor: pInfo.isRegen ? palette.accentRegen : palette.accentWarn,
                palette: palette,
                drawNeedle: !state.shouldShowNavWindow,
                needleColor: palette.accentWarn,
                in: ctx
            )
            drawText("\(pInfo.value)", at: CGPoint(x: rightCenter.x, y: rightCenter.y - (state.shouldShowNavWindow ? 18 : 26)), font: FighterHUDTheme.font(.boldDisplay, size: state.shouldShowNavWindow ? 24 : 38), color: powerColor(isRegen: pInfo.isRegen, fraction: pInfo.fraction, hasPower: state.powerWatts != nil, palette: palette), alignment: .center, in: ctx)
            drawText("WATT", at: CGPoint(x: rightCenter.x, y: rightCenter.y + (state.shouldShowNavWindow ? 12 : 22)), font: FighterHUDTheme.font(.semiboldUI, size: 10.5), color: palette.textMuted, alignment: .center, in: ctx)
        }

        drawCompactGForceStrip(state: state, centerX: state.shouldShowNavWindow ? 424 : 408, y: 368, halfWidth: 90, palette: palette, in: ctx)
        drawReactiveFooterBar(state: state, palette: palette, in: ctx)
    }

    // MARK: - 8. Scuderia Yellow (跃马黄表)

    func drawScuderiaYellowTheme(state: HUDRenderState, in ctx: CGContext) {
        let palette = FighterHUDTheme.palette(for: state)
        let stage = HUDResponsiveStage.resolve(for: state)
        let speedFrac = CGFloat(min(1.0, max(0.0, state.speedKmh.finiteOr(0) / Double(state.maxSpeedScale.rawValue))))
        let pInfo = formattedPowerReadout(state)
        let dialCenter = CGPoint(x: stage.heroCenterX, y: 196)
        let dialR: CGFloat = state.shouldShowNavWindow ? 124 : 138

        // 标志性法拉利 Giallo Modena 鲜黄表盘底面
        ctx.saveGState()
        ctx.setFillColor(FighterHUDTheme.cgColor(0xFFD000))
        ctx.fillEllipse(in: CGRect(x: dialCenter.x - dialR, y: dialCenter.y - dialR, width: dialR * 2, height: dialR * 2))
        ctx.setStrokeColor(FighterHUDTheme.cgColor(0x475569))
        ctx.setLineWidth(4.5)
        ctx.strokeEllipse(in: CGRect(x: dialCenter.x - dialR - 2, y: dialCenter.y - dialR - 2, width: (dialR + 2) * 2, height: (dialR + 2) * 2))

        // 黑色高对比刻度 + 红色红线区
        let startRad: CGFloat = 135 * .pi / 180
        let sweepRad: CGFloat = 270 * .pi / 180
        for i in 0...20 {
            let t = CGFloat(i) / 20.0
            let a = startRad + sweepRad * t
            let isMajor = i % 2 == 0
            let rIn = dialR - (isMajor ? 20 : 12)
            let rOut = dialR - 5
            ctx.setStrokeColor(t >= 0.80 ? FighterHUDTheme.cgColor(0xD90429) : FighterHUDTheme.cgColor(0x111827))
            ctx.setLineWidth(isMajor ? 2.8 : 1.6)
            ctx.move(to: CGPoint(x: dialCenter.x + cos(a) * rIn, y: dialCenter.y + sin(a) * rIn))
            ctx.addLine(to: CGPoint(x: dialCenter.x + cos(a) * rOut, y: dialCenter.y + sin(a) * rOut))
            ctx.strokePath()
        }

        // 经典法拉利红悬空外缘指针（不穿过中心大数字）
        let nAngle = startRad + sweepRad * speedFrac
        let nIn = dialR * 0.66
        let nOut = dialR - 10
        ctx.setStrokeColor(FighterHUDTheme.cgColor(0xDC0A2D))
        ctx.setLineWidth(4.4)
        ctx.setLineCap(.round)
        ctx.move(to: CGPoint(x: dialCenter.x + cos(nAngle) * nIn, y: dialCenter.y + sin(nAngle) * nIn))
        ctx.addLine(to: CGPoint(x: dialCenter.x + cos(nAngle) * nOut, y: dialCenter.y + sin(nAngle) * nOut))
        ctx.strokePath()
        ctx.restoreGState()

        // 黄底黑字极高对比读数
        drawText("SCUDERIA", at: CGPoint(x: dialCenter.x, y: dialCenter.y - 68), font: FighterHUDTheme.font(.boldItalicUI, size: 11.5), color: FighterHUDTheme.cgColor(0x111827), alignment: .center, in: ctx)
        drawText("\(max(0, state.speedKmh.safeRoundedInt()))", at: CGPoint(x: dialCenter.x, y: dialCenter.y - 42), font: FighterHUDTheme.font(.heavyItalicDisplay, size: 80), color: FighterHUDTheme.cgColor(0x0B0F19), alignment: .center, in: ctx)
        drawText("KM/H", at: CGPoint(x: dialCenter.x, y: dialCenter.y + 46), font: FighterHUDTheme.font(.boldDisplay, size: 12), color: FighterHUDTheme.cgColor(0x374151), alignment: .center, in: ctx)

        // 下方水平红黄功率条 + G 值条
        let peakFrac = CGFloat(min(1.0, max(0.0, Double(state.peakPowerWatts) / effectiveOutputScaleWatts(state))))
        drawSegmentedEnergyBar(
            rect: CGRect(x: 24, y: 344, width: state.showPowerWaveformCard ? 560 : 800, height: 14),
            segments: 24,
            fraction: pInfo.fraction,
            peakFraction: peakFrac,
            isRegen: pInfo.isRegen,
            slanted: true,
            palette: palette,
            in: ctx
        )
        drawCompactGForceStrip(state: state, centerX: stage.heroCenterX, y: 380, halfWidth: 90, palette: palette, in: ctx)
        drawReactiveFooterBar(state: state, palette: palette, in: ctx)
    }
}
