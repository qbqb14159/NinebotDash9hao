import CoreGraphics
import Foundation

// MARK: - v1.5.0 3 套新主题（极光弦澜 / 萤火微光 / 功率动效）+ 全局三阶段氮气特效覆盖层
// 与 Android `V15ThemesAndNitro.kt` 1:1 像素级对齐，全系支持深色版 / 白色版与九号软裁切避让

extension FighterHUDRenderer {

    // MARK: - 23. Aurora Chord (极光弦澜 · 双层流动丝绸极光幕 + 随速天际光翼)

    func drawAuroraChordTheme(state: HUDRenderState, in ctx: CGContext) {
        let palette = FighterHUDTheme.palette(for: state)
        let isLight = !palette.isDark
        let stage = HUDResponsiveStage.resolve(for: state)
        let heroX = stage.heroCenterX
        let speedFrac = CGFloat(min(1.0, max(0.0, state.speedKmh.finiteOr(0) / Double(state.maxSpeedScale.rawValue))))
        let pInfo = formattedPowerReadout(state)
        let t = state.animationTime.finiteOr(0)

        // 1. 全屏双层流动极光丝绸幕（穿透九号避让窗，绝不挖黑）
        ctx.saveGState()
        let bgColors: CFArray = isLight
            ? [FighterHUDTheme.cgColor(0xEEF7F6), FighterHUDTheme.cgColor(0xE8EEFA), FighterHUDTheme.cgColor(0xF2F5FA)] as CFArray
            : [FighterHUDTheme.cgColor(0x020912), FighterHUDTheme.cgColor(0x041322), FighterHUDTheme.cgColor(0x02060E)] as CFArray
        if let grad = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0, 0.5, 1]) {
            ctx.drawLinearGradient(grad, start: CGPoint(x: 424, y: 0), end: CGPoint(x: 424, y: 480), options: [])
        }

        let ribbonSpecs: [(baseY: CGFloat, amp: CGFloat, freq: Double, speed: Double, hex: UInt32, alpha: CGFloat, width: CGFloat)] = [
            (116, 26, 1.8, 0.65, isLight ? 0x0D9488 : 0x2EEBC2, isLight ? 0.16 : 0.24, 54),
            (152, 22, 2.3, -0.52, isLight ? 0x7C3AED : 0x8B5CF6, isLight ? 0.13 : 0.20, 46),
            (192, 18, 1.5, 0.42, isLight ? 0x0284C7 : 0x38BDF8, isLight ? 0.11 : 0.16, 36)
        ]
        for spec in ribbonSpecs {
            let path = CGMutablePath()
            for i in 0...44 {
                let u = CGFloat(i) / 44.0
                let x = u * 848
                let wave = sin(Double(u) * .pi * spec.freq + t * spec.speed) * Double(spec.amp * (0.75 + 0.55 * speedFrac))
                let y = spec.baseY + CGFloat(wave)
                if i == 0 { path.move(to: CGPoint(x: x, y: y)) } else { path.addLine(to: CGPoint(x: x, y: y)) }
            }
            ctx.addPath(path)
            ctx.setStrokeColor(FighterHUDTheme.cgColor(spec.hex, alpha: spec.alpha))
            ctx.setLineWidth(spec.width)
            ctx.setLineCap(.round)
            ctx.strokePath()
        }
        ctx.restoreGState()

        // 2. 信息层软裁出九号避让窗
        ctx.saveGState()
        clipOutNinebotKeepouts(state: state, in: ctx)

        // 随速展开天际光翼
        let wingSpan: CGFloat = 68 + 110 * speedFrac
        let wingY: CGFloat = 232
        ctx.setLineCap(.round)
        ctx.setStrokeColor(palette.accentPrimary.copy(alpha: 0.28) ?? palette.accentPrimary)
        ctx.setLineWidth(7.0)
        ctx.move(to: CGPoint(x: heroX - wingSpan, y: wingY))
        ctx.addLine(to: CGPoint(x: heroX + wingSpan, y: wingY))
        ctx.strokePath()
        ctx.setStrokeColor(palette.accentPrimary)
        ctx.setLineWidth(2.6)
        ctx.move(to: CGPoint(x: heroX - wingSpan, y: wingY))
        ctx.addLine(to: CGPoint(x: heroX + wingSpan, y: wingY))
        ctx.strokePath()

        drawText("AURORA CHORD", at: CGPoint(x: heroX, y: 68), font: FighterHUDTheme.font(.semiboldUI, size: 11.5), color: palette.accentPrimary, alignment: .center, in: ctx)
        drawText("\(max(0, state.speedKmh.safeRoundedInt()))", at: CGPoint(x: heroX, y: 88), font: FighterHUDTheme.font(.heavyItalicDisplay, size: 132), color: palette.textPrimary, alignment: .center, in: ctx)
        drawText("KM/H", at: CGPoint(x: heroX, y: 242), font: FighterHUDTheme.font(.boldDisplay, size: 12.5), color: palette.textSecondary, alignment: .center, in: ctx)

        // 中部潮汐单峰功率脊线
        let ridgeLeft: CGFloat = 48
        let ridgeRight: CGFloat = state.showPowerWaveformCard ? 556 : 800
        let ridgeBaseY: CGFloat = 334
        let ridgePeakH: CGFloat = 14 + pInfo.fraction * 46
        let ridgeColor = pInfo.isRegen ? palette.accentRegen : (pInfo.fraction >= 0.78 ? palette.accentDanger : palette.accentPrimary)

        let ridgePath = CGMutablePath()
        ridgePath.move(to: CGPoint(x: ridgeLeft, y: ridgeBaseY))
        for i in 0...48 {
            let u = CGFloat(i) / 48.0
            let x = ridgeLeft + (ridgeRight - ridgeLeft) * u
            let bell = exp(-pow(Double(u - 0.5) * 3.8, 2.0))
            let ripple = 1.0 + 0.08 * sin(Double(u) * 14.0 - t * 3.5)
            let y = ridgeBaseY - CGFloat(bell * ripple) * ridgePeakH
            ridgePath.addLine(to: CGPoint(x: x, y: y))
        }
        ridgePath.addLine(to: CGPoint(x: ridgeRight, y: ridgeBaseY))
        ridgePath.closeSubpath()

        ctx.addPath(ridgePath)
        ctx.setFillColor(ridgeColor.copy(alpha: isLight ? 0.16 : 0.22) ?? ridgeColor)
        ctx.fillPath()
        ctx.addPath(ridgePath)
        ctx.setStrokeColor(ridgeColor)
        ctx.setLineWidth(2.4)
        ctx.strokePath()

        drawText(
            "\(pInfo.value) W · \(pInfo.isRegen ? "动能回收" : "输出负载")",
            at: CGPoint(x: heroX, y: 292),
            font: FighterHUDTheme.font(.boldDisplay, size: 17),
            color: powerColor(isRegen: pInfo.isRegen, fraction: pInfo.fraction, hasPower: state.powerWatts != nil, palette: palette),
            alignment: .center,
            in: ctx
        )

        drawCompactGForceStrip(state: state, centerX: heroX, y: 368, halfWidth: 94, palette: palette, in: ctx)
        drawReactiveFooterBar(state: state, palette: palette, in: ctx)
        ctx.restoreGState()
    }

    // MARK: - 24. Firefly Glow (萤火微光 · 纯矢量生物萤火粒子 + 呼吸等离子光环)

    func drawFireflyTheme(state: HUDRenderState, in ctx: CGContext) {
        let palette = FighterHUDTheme.palette(for: state)
        let isLight = !palette.isDark
        let stage = HUDResponsiveStage.resolve(for: state)
        let heroX = stage.heroCenterX
        let centerY: CGFloat = 198
        let speedFrac = CGFloat(min(1.0, max(0.0, state.speedKmh.finiteOr(0) / Double(state.maxSpeedScale.rawValue))))
        let pInfo = formattedPowerReadout(state)
        let t = state.animationTime.finiteOr(0)

        // 1. 全屏森林微光背景 + 32 颗有机浮游萤火粒子
        ctx.saveGState()
        let bgColors: CFArray = isLight
            ? [FighterHUDTheme.cgColor(0xF3F9F2), FighterHUDTheme.cgColor(0xECF5EE)] as CFArray
            : [FighterHUDTheme.cgColor(0x030B08), FighterHUDTheme.cgColor(0x05140E)] as CFArray
        if let grad = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0, 1]) {
            ctx.drawLinearGradient(grad, start: CGPoint(x: 424, y: 0), end: CGPoint(x: 424, y: 480), options: [])
        }

        for i in 0..<32 {
            let seed = Double(i) * 1.6180339
            let baseX = (sin(seed * 7.3) * 0.5 + 0.5) * 848.0
            let driftX = sin(t * (0.45 + Double(i % 5) * 0.14) + seed * 3.1) * (18.0 + Double(speedFrac) * 24.0)
            let rise = (t * (14.0 + Double(i % 4) * 7.0 + Double(speedFrac) * 28.0) + seed * 91.0).truncatingRemainder(dividingBy: 460.0)
            let px = CGFloat(baseX + driftX)
            let py = CGFloat(460.0 - rise)
            let twinkle = CGFloat(0.35 + 0.65 * (0.5 + 0.5 * sin(t * (2.2 + Double(i % 3) * 0.9) + seed * 5.0)))
            let r: CGFloat = (i % 4 == 0) ? 4.2 : 2.6
            let colHex: UInt32 = (i % 3 == 0) ? (isLight ? 0xD97706 : 0xFDE047) : (isLight ? 0x16A34A : 0x8FFA6B)

            ctx.setFillColor(FighterHUDTheme.cgColor(colHex, alpha: twinkle * (isLight ? 0.24 : 0.30)))
            ctx.fillEllipse(in: CGRect(x: px - r * 2.4, y: py - r * 2.4, width: r * 4.8, height: r * 4.8))
            ctx.setFillColor(FighterHUDTheme.cgColor(colHex, alpha: twinkle * (isLight ? 0.78 : 0.92)))
            ctx.fillEllipse(in: CGRect(x: px - r, y: py - r, width: r * 2, height: r * 2))
        }
        ctx.restoreGState()

        // 2. 信息层软裁切
        ctx.saveGState()
        clipOutNinebotKeepouts(state: state, in: ctx)

        let breath = CGFloat(0.5 + 0.5 * sin(t * 2.0))
        let haloR: CGFloat = 128 + breath * 5
        ctx.setStrokeColor(palette.accentPrimary.copy(alpha: 0.22 + 0.12 * breath) ?? palette.accentPrimary)
        ctx.setLineWidth(2.0)
        ctx.strokeEllipse(in: CGRect(x: heroX - haloR, y: centerY - haloR, width: haloR * 2, height: haloR * 2))

        drawPrecisionArcGauge(
            center: CGPoint(x: heroX, y: centerY),
            radius: 118,
            startDeg: 138,
            sweepDeg: 264,
            fraction: speedFrac,
            trackWidth: 9.0,
            majorTicks: 10,
            redlineStart: 0.80,
            activeColor: palette.accentPrimary,
            palette: palette,
            drawNeedle: false,
            in: ctx
        )
        drawPrecisionArcGauge(
            center: CGPoint(x: heroX, y: centerY),
            radius: 100,
            startDeg: 148,
            sweepDeg: 244,
            fraction: pInfo.fraction,
            trackWidth: 4.5,
            majorTicks: 0,
            redlineStart: 0.82,
            activeColor: pInfo.isRegen ? palette.accentRegen : palette.accentSecondary,
            palette: palette,
            drawNeedle: false,
            in: ctx
        )

        drawText("FIREFLY GLOW", at: CGPoint(x: heroX, y: centerY - 68), font: FighterHUDTheme.font(.semiboldUI, size: 10.5), color: palette.accentSecondary, alignment: .center, in: ctx)
        drawText("\(max(0, state.speedKmh.safeRoundedInt()))", at: CGPoint(x: heroX, y: centerY - 46), font: FighterHUDTheme.font(.boldDisplay, size: 96), color: palette.textPrimary, alignment: .center, in: ctx)
        drawText("KM/H · \(pInfo.value)W", at: CGPoint(x: heroX, y: centerY + 56), font: FighterHUDTheme.font(.boldDisplay, size: 13.5), color: palette.accentPrimary, alignment: .center, in: ctx)

        drawCompactGForceStrip(state: state, centerX: heroX, y: 372, halfWidth: 90, palette: palette, in: ctx)
        drawReactiveFooterBar(state: state, palette: palette, in: ctx)
        ctx.restoreGState()
    }

    // MARK: - 25. Power FX (功率动效 · 肾上腺素等级徽章 + 等离子功率波)

    func drawPowerFXTheme(state: HUDRenderState, in ctx: CGContext) {
        let palette = FighterHUDTheme.palette(for: state)
        let isLight = !palette.isDark
        let stage = HUDResponsiveStage.resolve(for: state)
        let heroX = stage.heroCenterX
        let pInfo = formattedPowerReadout(state)
        let peakFrac = CGFloat(min(1.0, max(0.0, Double(state.peakPowerWatts) / effectiveOutputScaleWatts(state))))
        let t = state.animationTime.finiteOr(0)

        let levelTag: String
        let levelColor: CGColor
        if state.powerWatts == nil {
            levelTag = "待命 IDLE"
            levelColor = palette.textMuted
        } else if pInfo.isRegen {
            levelTag = "动能回收 REGEN"
            levelColor = palette.accentRegen
        } else if pInfo.fraction >= 0.85 {
            levelTag = "全力爆发 MAX"
            levelColor = palette.accentDanger
        } else if pInfo.fraction >= 0.62 {
            levelTag = "强劲推背 BOOST"
            levelColor = palette.accentPrimary
        } else if pInfo.fraction >= 0.35 {
            levelTag = "运动输出 SPORT"
            levelColor = palette.accentSecondary
        } else {
            levelTag = "经济巡航 ECO"
            levelColor = palette.accentRegen
        }

        // 1. 动态等离子能量背景波
        ctx.saveGState()
        let glowAlpha: CGFloat = isLight ? (0.08 + 0.10 * pInfo.fraction) : (0.14 + 0.24 * pInfo.fraction)
        let glowColors = [levelColor.copy(alpha: glowAlpha) ?? levelColor, palette.canvasBg.copy(alpha: 0) ?? palette.canvasBg] as CFArray
        if let grad = CGGradient(colorsSpace: colorSpace, colors: glowColors, locations: [0, 1]) {
            ctx.drawRadialGradient(grad, startCenter: CGPoint(x: heroX, y: 186), startRadius: 0, endCenter: CGPoint(x: heroX, y: 186), endRadius: 240, options: [])
        }
        ctx.restoreGState()

        // 2. 信息层软裁切
        ctx.saveGState()
        clipOutNinebotKeepouts(state: state, in: ctx)

        // 顶部肾上腺素功率等级胶囊
        let badgeRect = CGRect(x: heroX - 78, y: 56, width: 156, height: 24)
        let badgePath = CGPath(roundedRect: badgeRect, cornerWidth: 12, cornerHeight: 12, transform: nil)
        ctx.addPath(badgePath)
        ctx.setFillColor(levelColor.copy(alpha: isLight ? 0.14 : 0.22) ?? levelColor)
        ctx.fillPath()
        ctx.addPath(badgePath)
        ctx.setStrokeColor(levelColor.copy(alpha: 0.72) ?? levelColor)
        ctx.setLineWidth(1.5)
        ctx.strokePath()
        drawText(levelTag, at: CGPoint(x: heroX, y: 61), font: FighterHUDTheme.font(.boldDisplay, size: 11.5), color: levelColor, alignment: .center, in: ctx)

        // 主速度大字 + 右侧功率双核展示
        drawText("\(max(0, state.speedKmh.safeRoundedInt()))", at: CGPoint(x: heroX, y: 84), font: FighterHUDTheme.font(.heavyItalicDisplay, size: 124), color: palette.textPrimary, alignment: .center, in: ctx)
        drawText("KM/H", at: CGPoint(x: heroX, y: 216), font: FighterHUDTheme.font(.boldDisplay, size: 12.5), color: palette.textMuted, alignment: .center, in: ctx)

        // 动态脉冲功率波形线 + 实时大瓦数
        let waveL: CGFloat = 32
        let waveR: CGFloat = state.showPowerWaveformCard ? 556 : 816
        let waveMidY: CGFloat = 282
        let wavePath = CGMutablePath()
        for i in 0...56 {
            let u = CGFloat(i) / 56.0
            let x = waveL + (waveR - waveL) * u
            let env = sin(Double(u) * .pi)
            let amp = (4.0 + Double(pInfo.fraction) * 20.0) * env
            let y = waveMidY + CGFloat(sin(Double(u) * 18.0 - t * (4.0 + Double(pInfo.fraction) * 8.0)) * amp)
            if i == 0 { wavePath.move(to: CGPoint(x: x, y: y)) } else { wavePath.addLine(to: CGPoint(x: x, y: y)) }
        }
        ctx.addPath(wavePath)
        ctx.setStrokeColor(levelColor.copy(alpha: 0.28) ?? levelColor)
        ctx.setLineWidth(7.0)
        ctx.strokePath()
        ctx.addPath(wavePath)
        ctx.setStrokeColor(levelColor)
        ctx.setLineWidth(2.4)
        ctx.strokePath()

        let powerTextX: CGFloat = state.shouldShowNavWindow ? 248 : waveL
        let peakX: CGFloat = min(waveR, state.safeAreaMode == .ninebotAvoidance ? 604 : waveR)
        drawText("\(pInfo.value) W", at: CGPoint(x: powerTextX, y: 234), font: FighterHUDTheme.font(.heavyItalicDisplay, size: 32), color: levelColor, alignment: .left, in: ctx)
        drawText("PEAK \(state.peakPowerWatts) W", at: CGPoint(x: peakX, y: 248), font: FighterHUDTheme.font(.boldDisplay, size: 13), color: palette.textSecondary, alignment: .right, in: ctx)

        drawSegmentedEnergyBar(
            rect: CGRect(x: waveL, y: 316, width: waveR - waveL, height: 18),
            segments: 26,
            fraction: pInfo.fraction,
            peakFraction: peakFrac,
            isRegen: pInfo.isRegen,
            slanted: true,
            palette: palette,
            in: ctx
        )

        drawCompactGForceStrip(state: state, centerX: heroX, y: 368, halfWidth: 92, palette: palette, in: ctx)
        drawReactiveFooterBar(state: state, palette: palette, accentOverride: levelColor, in: ctx)
        ctx.restoreGState()
    }

    // MARK: - Global Three-Stage Nitro Warp Overlay (0~2s 爆闪 -> 2~2.72s 穿梭 -> 纯氮气稳态)

    private func nitroPaletteColors(preset: NitroColorPreset, animTime: TimeInterval) -> (primary: CGColor, secondary: CGColor) {
        if preset == .prism {
            let phase = animTime * 1.8
            let r1 = CGFloat(0.5 + 0.5 * sin(phase))
            let g1 = CGFloat(0.5 + 0.5 * sin(phase + 2.094))
            let b1 = CGFloat(0.5 + 0.5 * sin(phase + 4.188))
            let r2 = CGFloat(0.5 + 0.5 * sin(phase + 1.4))
            let g2 = CGFloat(0.5 + 0.5 * sin(phase + 3.5))
            let b2 = CGFloat(0.5 + 0.5 * sin(phase + 5.6))
            return (
                FighterHUDTheme.lerpColor((r1, g1, b1), (r1, g1, b1), t: 0),
                FighterHUDTheme.lerpColor((r2, g2, b2), (r2, g2, b2), t: 0)
            )
        }
        return (FighterHUDTheme.cgColor(preset.primaryHex), FighterHUDTheme.cgColor(preset.secondaryHex))
    }

    func drawNitroWarpOverlay(state: HUDRenderState, in ctx: CGContext) {
        let nitro = state.nitroState
        guard nitro.isActive else { return }

        let t = state.animationTime.finiteOr(0)
        let colors = nitroPaletteColors(preset: nitro.colorPreset, animTime: t)
        let primary = colors.primary
        let secondary = colors.secondary
        let takeover = CGFloat(min(1.0, max(0.0, nitro.takeoverMix)))
        let shuttle = CGFloat(min(1.0, max(0.0, nitro.shuttleMix)))
        let strobe = CGFloat(min(1.0, max(0.0, nitro.strobeMix)))
        let steadyEdge = CGFloat(min(1.0, max(0.0, nitro.edgeSteadyMix)))
        let speedFrac = CGFloat(min(1.0, max(0.0, state.speedKmh.finiteOr(0) / Double(state.maxSpeedScale.rawValue))))

        // Stage 2 & 3: 深空接管幕 + 96 道 3D 径向速度穿梭光束（满屏穿透九号避让窗）
        if takeover > 0.01 {
            ctx.saveGState()
            ctx.setFillColor(FighterHUDTheme.cgColor(0x02030A, alpha: takeover))
            ctx.fill(CGRect(x: 0, y: 0, width: 848, height: 480))

            let center = CGPoint(x: 424, y: 210)
            let nebColors = [
                primary.copy(alpha: 0.34 * takeover) ?? primary,
                secondary.copy(alpha: 0.16 * takeover) ?? secondary,
                FighterHUDTheme.cgColor(0x02030A, alpha: 0)
            ] as CFArray
            if let grad = CGGradient(colorsSpace: colorSpace, colors: nebColors, locations: [0, 0.48, 1]) {
                ctx.drawRadialGradient(grad, startCenter: center, startRadius: 0, endCenter: center, endRadius: 430, options: [])
            }
            ctx.restoreGState()
        }

        if shuttle > 0.01 {
            ctx.saveGState()
            let cx: CGFloat = 424
            let cy: CGFloat = 210
            ctx.setLineCap(.round)
            let phaseBase = t * (1.8 + Double(speedFrac) * 2.6)
            for i in 0..<72 {
                let angle = Double(i) * (.pi * 2.0 / 72.0) + Double((i * 19) % 11) * 0.012
                let laneRate = 0.72 + Double(i % 5) * 0.16
                let u = CGFloat(((phaseBase * laneRate + Double(i) * 0.137).truncatingRemainder(dividingBy: 1.0) + 1.0).truncatingRemainder(dividingBy: 1.0))
                let r0 = 44 * exp(u * 2.38)
                let len = (24 + 108 * u) * (0.65 + 0.55 * speedFrac)
                let dx = CGFloat(cos(angle)) * 1.38
                let dy = CGFloat(sin(angle)) * 0.92
                let alpha = min(0.95, shuttle * u * 1.15 * (1.0 - max(0, (u - 0.88) / 0.12)))
                if alpha > 0.02 {
                    let col: CGColor = (i % 3 == 0) ? FighterHUDTheme.hudWhite : ((i % 2 == 0) ? primary : secondary)
                    ctx.setStrokeColor(col.copy(alpha: alpha) ?? col)
                    ctx.setLineWidth(1.5 + 2.2 * u)
                    ctx.move(to: CGPoint(x: cx + dx * r0, y: cy + dy * r0))
                    ctx.addLine(to: CGPoint(x: cx + dx * (r0 + len), y: cy + dy * (r0 + len)))
                    ctx.strokePath()
                }
            }
            ctx.restoreGState()
        }

        // 左右全高霓虹侧轨（阶段 1 高对比爆闪 0%<->100%，阶段 2/3 平滑锁定常亮不闪）
        let flashPulse: CGFloat = sin(t * 28.0) >= 0 ? 1.0 : 0.12
        let edgeAlpha = min(1.0, strobe * flashPulse + steadyEdge * 0.92)
        if edgeAlpha > 0.02 {
            ctx.saveGState()
            let railW: CGFloat = 52
            let leftGrad = CGGradient(
                colorsSpace: colorSpace,
                colors: [primary.copy(alpha: 0.78 * edgeAlpha) ?? primary, secondary.copy(alpha: 0.24 * edgeAlpha) ?? secondary, primary.copy(alpha: 0) ?? primary] as CFArray,
                locations: [0, 0.45, 1]
            )
            if let leftGrad {
                ctx.drawLinearGradient(leftGrad, start: CGPoint(x: 0, y: 240), end: CGPoint(x: railW, y: 240), options: [])
                ctx.drawLinearGradient(leftGrad, start: CGPoint(x: 848, y: 240), end: CGPoint(x: 848 - railW, y: 240), options: [])
            }
            ctx.setFillColor(FighterHUDTheme.hudWhite.copy(alpha: 0.92 * edgeAlpha) ?? FighterHUDTheme.hudWhite)
            ctx.fill(CGRect(x: 0, y: 0, width: 5.5, height: 480))
            ctx.fill(CGRect(x: 842.5, y: 0, width: 5.5, height: 480))
            ctx.restoreGState()
        }

        // Stage 3: 纯氮气居中 HUD 读数（软裁出九号避让窗，保证安全区零遮挡）
        if takeover > 0.35 {
            ctx.saveGState()
            clipOutNinebotKeepouts(state: state, in: ctx)
            let hudAlpha = min(1.0, (takeover - 0.35) / 0.65)
            ctx.setAlpha(hudAlpha)

            let stage = HUDResponsiveStage.resolve(for: state)
            let heroX = stage.heroCenterX
            let pInfo = formattedPowerReadout(state)

            drawText(
                nitro.isDemoPreview ? "N₂O NITRO BOOST · 演示" : "N₂O NITRO BOOST",
                at: CGPoint(x: heroX, y: 60),
                font: FighterHUDTheme.font(.boldItalicUI, size: 13.5),
                color: primary,
                alignment: .center,
                in: ctx
            )
            drawText(
                "\(max(0, state.speedKmh.safeRoundedInt()))",
                at: CGPoint(x: heroX, y: 84),
                font: FighterHUDTheme.font(.heavyItalicDisplay, size: 146),
                color: FighterHUDTheme.hudWhite,
                alignment: .center,
                in: ctx
            )
            drawText(
                "K M / H",
                at: CGPoint(x: heroX, y: 242),
                font: FighterHUDTheme.font(.boldDisplay, size: 14),
                color: secondary,
                alignment: .center,
                in: ctx
            )
            drawText(
                "\(pInfo.value) W",
                at: CGPoint(x: heroX, y: 274),
                font: FighterHUDTheme.font(.heavyItalicDisplay, size: 38),
                color: primary,
                alignment: .center,
                in: ctx
            )

            // 虚拟氮气罐余量条
            let tankFrac = CGFloat(min(1.0, max(0.0, nitro.tankPercent / 100.0)))
            let barW: CGFloat = 280
            let barRect = CGRect(x: heroX - barW * 0.5, y: 336, width: barW, height: 10)
            ctx.addPath(CGPath(roundedRect: barRect, cornerWidth: 5, cornerHeight: 5, transform: nil))
            ctx.setFillColor(FighterHUDTheme.cgColor(0x1E293B, alpha: 0.85))
            ctx.fillPath()
            if tankFrac > 0.01 {
                let fillRect = CGRect(x: barRect.minX, y: barRect.minY, width: barW * tankFrac, height: barRect.height)
                ctx.addPath(CGPath(roundedRect: fillRect, cornerWidth: 5, cornerHeight: 5, transform: nil))
                ctx.setFillColor(primary)
                ctx.fillPath()
            }
            drawText(
                "NOS 气罐 \(Int(nitro.tankPercent.rounded()))%",
                at: CGPoint(x: heroX, y: 354),
                font: FighterHUDTheme.font(.boldDisplay, size: 12),
                color: FighterHUDTheme.hudSoftWhite,
                alignment: .center,
                in: ctx
            )

            let darkPal = FighterHUDTheme.palette(for: .fighterNav, isLight: false)
            drawReactiveFooterBar(state: state, palette: darkPal, accentOverride: primary, in: ctx)
            ctx.restoreGState()
        }
    }
}
