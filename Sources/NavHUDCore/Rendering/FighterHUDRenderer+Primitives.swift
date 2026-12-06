import CoreGraphics
import CoreText
import Foundation

extension FighterHUDRenderer {
    /// 通用紧凑 G 值加减速条（全 21 套主题共享，H.264 清晰度 >= 1.5px）
    func drawCompactGForceStrip(
        state: HUDRenderState,
        centerX: CGFloat,
        y: CGFloat,
        halfWidth: CGFloat,
        palette: HUDThemePalette,
        in ctx: CGContext
    ) {
        let barHeight: CGFloat = 5.4
        let g = max(-1.0, min(1.0, state.longitudinalG.finiteOr(0)))
        let normalized = CGFloat(min(1.0, max(-1.0, g / 0.65)))
        let isAccelerating = g > 0.03
        let isBraking = g < -0.03

        ctx.saveGState()
        drawText(
            "BRAKE",
            at: CGPoint(x: centerX - halfWidth - 8, y: y - 5),
            font: FighterHUDTheme.font(.boldDisplay, size: 9.5),
            color: isBraking ? palette.accentDanger : palette.textMuted,
            alignment: .right,
            in: ctx
        )
        drawText(
            "ACCEL",
            at: CGPoint(x: centerX + halfWidth + 8, y: y - 5),
            font: FighterHUDTheme.font(.boldDisplay, size: 9.5),
            color: isAccelerating ? (g > 0.35 ? palette.accentWarn : palette.accentPrimary) : palette.textMuted,
            alignment: .left,
            in: ctx
        )

        let railRect = CGRect(x: centerX - halfWidth, y: y - barHeight / 2, width: halfWidth * 2, height: barHeight)
        ctx.addPath(CGPath(roundedRect: railRect, cornerWidth: barHeight / 2, cornerHeight: barHeight / 2, transform: nil))
        ctx.setFillColor(palette.trackFill)
        ctx.fillPath()

        ctx.setFillColor(palette.surfaceStroke)
        ctx.fill(CGRect(x: centerX - halfWidth * 0.5, y: y - 4, width: 1.4, height: 8))
        ctx.fill(CGRect(x: centerX + halfWidth * 0.5, y: y - 4, width: 1.4, height: 8))

        if abs(normalized) > 0.02 {
            let fillW = abs(normalized) * halfWidth
            let fillRect = normalized > 0
                ? CGRect(x: centerX, y: y - barHeight / 2, width: fillW, height: barHeight)
                : CGRect(x: centerX - fillW, y: y - barHeight / 2, width: fillW, height: barHeight)
            let fillColor: CGColor = normalized > 0
                ? (normalized > 0.55 ? palette.accentWarn : palette.accentPrimary)
                : (normalized < -0.45 ? palette.accentDanger : FighterHUDTheme.hudOrange)
            ctx.addPath(CGPath(roundedRect: fillRect, cornerWidth: barHeight / 2, cornerHeight: barHeight / 2, transform: nil))
            ctx.setFillColor(fillColor)
            ctx.fillPath()
        }

        ctx.setFillColor(palette.textSecondary)
        ctx.fill(CGRect(x: centerX - 1, y: y - 5, width: 2, height: 10))

        let valueStr: String
        switch state.accelerationUnit {
        case .gForce:
            valueStr = String(format: "%+.2f G", g)
        case .metersPerSecondSquared:
            valueStr = String(format: "%+.1f m/s²", g * 9.80665)
        }
        let valueColor: CGColor = isBraking ? palette.accentDanger : (isAccelerating ? palette.accentPrimary : palette.textSecondary)
        drawText(
            valueStr,
            at: CGPoint(x: centerX, y: y + 7),
            font: FighterHUDTheme.font(.boldDisplay, size: 11.5),
            color: valueColor,
            alignment: .center,
            in: ctx
        )
        ctx.restoreGState()
    }

    /// 通用分段 LED / 赛车功率条（供宝马 M、杜卡迪、锋线、赛博、街机等主题复用）
    func drawSegmentedEnergyBar(
        rect: CGRect,
        segments: Int,
        fraction: CGFloat,
        peakFraction: CGFloat,
        isRegen: Bool,
        slanted: Bool,
        palette: HUDThemePalette,
        in ctx: CGContext
    ) {
        let count = max(8, segments)
        let gap: CGFloat = 3.2
        let segW = (rect.width - CGFloat(count - 1) * gap) / CGFloat(count)
        let skew: CGFloat = slanted ? 6.0 : 0.0

        let peakIdx = peakFraction > 0.05 ? min(count - 1, max(0, Int((peakFraction * CGFloat(count)).rounded()) - 1)) : -1
        ctx.saveGState()
        for i in 0..<count {
            let t = CGFloat(i) / CGFloat(count)
            let x = rect.minX + CGFloat(i) * (segW + gap)
            let lit = (CGFloat(i) + 0.5) / CGFloat(count) <= fraction
            let isPeak = i == peakIdx
            let inRedZone = t >= 0.78

            let path = CGMutablePath()
            path.move(to: CGPoint(x: x + skew, y: rect.minY))
            path.addLine(to: CGPoint(x: x + segW + skew, y: rect.minY))
            path.addLine(to: CGPoint(x: x + segW, y: rect.maxY))
            path.addLine(to: CGPoint(x: x, y: rect.maxY))
            path.closeSubpath()

            let color: CGColor
            if lit {
                if isRegen {
                    color = palette.accentRegen
                } else if t >= 0.80 {
                    color = palette.accentDanger
                } else if t >= 0.56 {
                    color = palette.accentWarn
                } else {
                    color = palette.accentPrimary
                }
            } else if isPeak {
                color = palette.textPrimary.copy(alpha: 0.78) ?? palette.textPrimary
            } else if inRedZone {
                color = palette.accentDanger.copy(alpha: palette.isDark ? 0.22 : 0.16) ?? palette.trackFill
            } else {
                color = palette.trackFill
            }
            ctx.addPath(path)
            ctx.setFillColor(color)
            ctx.fillPath()
        }
        ctx.restoreGState()
    }

    /// 通用精密仪表弧（含刻度、红线区、激活光弧、可选指针，线条 >= 1.6px 保证 H.264 4:2:0 锐利）
    func drawPrecisionArcGauge(
        center: CGPoint,
        radius: CGFloat,
        startDeg: CGFloat,
        sweepDeg: CGFloat,
        fraction: CGFloat,
        trackWidth: CGFloat,
        majorTicks: Int,
        redlineStart: CGFloat,
        activeColor: CGColor,
        palette: HUDThemePalette,
        drawNeedle: Bool,
        needleColor: CGColor? = nil,
        in ctx: CGContext
    ) {
        let clamped = max(0, min(1, fraction))
        let startRad = startDeg * .pi / 180.0
        let endRad = (startDeg + sweepDeg) * .pi / 180.0
        let redRad = (startDeg + sweepDeg * redlineStart) * .pi / 180.0

        ctx.saveGState()
        ctx.setLineCap(.round)

        // 底轨
        ctx.addArc(center: center, radius: radius, startAngle: startRad, endAngle: endRad, clockwise: false)
        ctx.setStrokeColor(palette.trackFill)
        ctx.setLineWidth(trackWidth)
        ctx.strokePath()

        // 红线警示段底轨
        if redlineStart < 0.99 {
            ctx.addArc(center: center, radius: radius, startAngle: redRad, endAngle: endRad, clockwise: false)
            ctx.setStrokeColor(palette.accentDanger.copy(alpha: palette.isDark ? 0.34 : 0.24) ?? palette.accentDanger)
            ctx.setLineWidth(trackWidth)
            ctx.strokePath()
        }

        // 激活弧
        if clamped > 0.005 {
            let activeEnd = startRad + (endRad - startRad) * clamped
            ctx.addArc(center: center, radius: radius, startAngle: startRad, endAngle: activeEnd, clockwise: false)
            ctx.setStrokeColor(activeColor.copy(alpha: 0.24) ?? activeColor)
            ctx.setLineWidth(trackWidth + 5.0)
            ctx.strokePath()

            ctx.addArc(center: center, radius: radius, startAngle: startRad, endAngle: activeEnd, clockwise: false)
            ctx.setStrokeColor(activeColor)
            ctx.setLineWidth(trackWidth)
            ctx.strokePath()
        }

        // 精密刻度线
        if majorTicks > 1 {
            let totalSub = majorTicks * 2
            for i in 0...totalSub {
                let t = CGFloat(i) / CGFloat(totalSub)
                let a = startRad + (endRad - startRad) * t
                let isMajor = i % 2 == 0
                let innerR = radius - trackWidth * 0.5 - (isMajor ? 11 : 6)
                let outerR = radius - trackWidth * 0.5 - 2
                let isLit = t <= clamped + 0.01
                let inRed = t >= redlineStart

                ctx.setStrokeColor(
                    isLit ? activeColor : (inRed ? palette.accentDanger.copy(alpha: 0.65) ?? palette.accentDanger : palette.textMuted.copy(alpha: 0.55) ?? palette.textMuted)
                )
                ctx.setLineWidth(isMajor ? 2.2 : 1.5)
                ctx.move(to: CGPoint(x: center.x + cos(a) * innerR, y: center.y + sin(a) * innerR))
                ctx.addLine(to: CGPoint(x: center.x + cos(a) * outerR, y: center.y + sin(a) * outerR))
                ctx.strokePath()
            }
        }

        // 外缘悬空金属指针（绝不穿过中央速度/功率数字）
        if drawNeedle {
            let angle = startRad + (endRad - startRad) * clamped
            let tipR = radius - trackWidth * 0.5 - 2
            let innerR = max(radius * 0.66, tipR - 28)
            let nColor = needleColor ?? palette.accentDanger
            ctx.setStrokeColor(nColor.copy(alpha: 0.28) ?? nColor)
            ctx.setLineWidth(6.5)
            ctx.move(to: CGPoint(x: center.x + cos(angle) * innerR, y: center.y + sin(angle) * innerR))
            ctx.addLine(to: CGPoint(x: center.x + cos(angle) * tipR, y: center.y + sin(angle) * tipR))
            ctx.strokePath()
            ctx.setStrokeColor(nColor)
            ctx.setLineWidth(3.6)
            ctx.move(to: CGPoint(x: center.x + cos(angle) * innerR, y: center.y + sin(angle) * innerR))
            ctx.addLine(to: CGPoint(x: center.x + cos(angle) * tipR, y: center.y + sin(angle) * tipR))
            ctx.strokePath()
        }
        ctx.restoreGState()
    }

    /// 通用底部响应式遥测信息栏（内置左里程/极速、中功率/电压、右车电/续航与零碰撞时钟）
    func drawReactiveFooterBar(
        state: HUDRenderState,
        palette: HUDThemePalette,
        accentOverride: CGColor? = nil,
        in ctx: CGContext
    ) {
        let accent = accentOverride ?? palette.accentPrimary
        let topY: CGFloat = 412
        let valueY: CGFloat = 428
        let clockRect = Self.clockRect(for: state)

        ctx.saveGState()
        // 顶部极细装饰线
        ctx.setFillColor(palette.surfaceStroke)
        ctx.fill(CGRect(x: 20, y: topY - 4, width: 808, height: 1.5))
        ctx.setFillColor(accent)
        ctx.fill(CGRect(x: 20, y: topY - 4, width: 52, height: 2.0))

        // 左列 1：里程
        drawText("TRIP", at: CGPoint(x: 24, y: topY + 2), font: FighterHUDTheme.font(.semiboldUI, size: 10.5), color: palette.textMuted, alignment: .left, in: ctx)
        drawText(String(format: "%.1f km", state.tripDistanceKm.finiteOr(0)), at: CGPoint(x: 24, y: valueY), font: FighterHUDTheme.font(.boldDisplay, size: 20), color: palette.textPrimary, alignment: .left, in: ctx)

        // 左列 2：极速 / 均速
        drawText("MAX · AVG", at: CGPoint(x: 152, y: topY + 2), font: FighterHUDTheme.font(.semiboldUI, size: 10.5), color: palette.textMuted, alignment: .left, in: ctx)
        drawText(String(format: "%.0f / %.0f", state.maxSpeedKmh.finiteOr(0), state.avgSpeedKmh.finiteOr(0)), at: CGPoint(x: 152, y: valueY), font: FighterHUDTheme.font(.boldDisplay, size: 20), color: palette.accentWarn, alignment: .left, in: ctx)

        // 中列：实时功率 + 峰值 + 数据源状态点
        let pInfo = formattedPowerReadout(state)
        let pColor = powerColor(isRegen: pInfo.isRegen, fraction: pInfo.fraction, hasPower: state.powerWatts != nil, palette: palette)
        drawText(
            "\(state.sourceBadge.rawValue) · \(pInfo.isRegen ? "动能回收" : "实时功率")",
            at: CGPoint(x: 400, y: topY + 2),
            font: FighterHUDTheme.font(.semiboldUI, size: 10.5),
            color: palette.textMuted,
            alignment: .center,
            in: ctx
        )
        drawText(
            "\(pInfo.value)W · 峰\(state.peakPowerWatts)W",
            at: CGPoint(x: 400, y: valueY),
            font: FighterHUDTheme.font(.boldDisplay, size: 20),
            color: pColor,
            alignment: .center,
            in: ctx
        )

        // 右列 1：车电 SOC + 迷你进度条
        let soc = state.socPercent
        let sColor = socColor(for: soc, palette: palette)
        drawText("SOC", at: CGPoint(x: 562, y: topY + 2), font: FighterHUDTheme.font(.semiboldUI, size: 10.5), color: palette.textMuted, alignment: .left, in: ctx)
        drawText(soc.map { "\($0)%" } ?? "--%", at: CGPoint(x: 562, y: valueY), font: FighterHUDTheme.font(.boldDisplay, size: 20), color: sColor, alignment: .left, in: ctx)
        let barRect = CGRect(x: 562, y: 454, width: 62, height: 4.0)
        ctx.addPath(CGPath(roundedRect: barRect, cornerWidth: 2, cornerHeight: 2, transform: nil))
        ctx.setFillColor(palette.trackFill)
        ctx.fillPath()
        if let soc {
            let fillW = barRect.width * CGFloat(max(0, min(100, soc))) / 100.0
            if fillW > 1 {
                ctx.addPath(CGPath(roundedRect: CGRect(x: barRect.minX, y: barRect.minY, width: fillW, height: barRect.height), cornerWidth: 2, cornerHeight: 2, transform: nil))
                ctx.setFillColor(sColor)
                ctx.fillPath()
            }
        }

        // 右列 2：续航 / 电压
        let rangeStr = state.estimatedRangeKm.map { String(format: "%.0fkm", $0) } ?? (state.voltageVolts.map { String(format: "%.1fV", $0) } ?? "--")
        drawText("RANGE", at: CGPoint(x: 644, y: topY + 2), font: FighterHUDTheme.font(.semiboldUI, size: 10.5), color: palette.textMuted, alignment: .left, in: ctx)
        drawText(rangeStr, at: CGPoint(x: 644, y: valueY), font: FighterHUDTheme.font(.boldDisplay, size: 20), color: palette.textPrimary, alignment: .left, in: ctx)

        // 深色版保持右下常驻时钟 + 航向；白色版不显示时间，仅保留航向
        if palette.isDark {
            drawText(
                "\(state.compassCardinal) \(state.normalizedHeadingInt)°",
                at: CGPoint(x: clockRect.maxX, y: topY + 2),
                font: FighterHUDTheme.font(.semiboldUI, size: 10.5),
                color: palette.textMuted,
                alignment: .right,
                in: ctx
            )
            drawText(
                Self.formatHHMM(state.timestamp),
                at: CGPoint(x: clockRect.maxX, y: clockRect.minY),
                font: FighterHUDTheme.font(.boldDisplay, size: 20),
                color: palette.textPrimary,
                alignment: .right,
                in: ctx
            )
        } else {
            drawText(
                "HDG",
                at: CGPoint(x: clockRect.maxX, y: topY + 2),
                font: FighterHUDTheme.font(.semiboldUI, size: 10.5),
                color: palette.textMuted,
                alignment: .right,
                in: ctx
            )
            drawText(
                "\(state.compassCardinal) \(state.normalizedHeadingInt)°",
                at: CGPoint(x: clockRect.maxX, y: valueY),
                font: FighterHUDTheme.font(.boldDisplay, size: 19),
                color: palette.textPrimary,
                alignment: .right,
                in: ctx
            )
        }
        ctx.restoreGState()
    }

    // MARK: - Palette-Aware Global Overlays

    func drawWeatherAlertBanner(_ weather: WeatherHUDState, alpha: CGFloat, state: HUDRenderState, in ctx: CGContext) {
        let bannerRect = Self.weatherBannerRect(for: state.themeStyle)
        let isLight = state.isLightAppearance
        let isHeavy = weather.liveWeather.contains("暴雨") || weather.liveWeather.contains("雷") || weather.liveWeather.contains("冰雹") || weather.alertText.contains("暴雨")

        ctx.saveGState()
        ctx.setAlpha(alpha)

        let bgColor: CGColor
        if isHeavy {
            bgColor = FighterHUDTheme.cgColor(0xD97706, alpha: 0.92)
        } else if isLight {
            bgColor = FighterHUDTheme.cgColor(0x0284C7, alpha: 0.92)
        } else {
            bgColor = FighterHUDTheme.cgColor(0x0C4A6E, alpha: 0.90)
        }
        let path = CGPath(roundedRect: bannerRect, cornerWidth: 12, cornerHeight: 12, transform: nil)
        ctx.addPath(path)
        ctx.setFillColor(bgColor)
        ctx.fillPath()

        ctx.addPath(path)
        ctx.setStrokeColor(FighterHUDTheme.cgColor(isHeavy ? 0xFDE047 : 0x38BDF8, alpha: 0.78))
        ctx.setLineWidth(1.4)
        ctx.strokePath()

        drawText(
            weather.alertText,
            at: CGPoint(x: bannerRect.midX, y: bannerRect.minY + 4.5),
            font: FighterHUDTheme.font(.semiboldUI, size: 12),
            color: FighterHUDTheme.hudWhite,
            alignment: .center,
            maxWidth: bannerRect.width - 18,
            in: ctx
        )
        ctx.restoreGState()
    }

    func drawCompactTirePressureStrip(_ tp: TirePressureReading, state: HUDRenderState, yOffset: CGFloat = 50, in ctx: CGContext) {
        var parts: [String] = []
        if tp.frontPressureBar != nil || tp.frontTemperatureC != nil {
            let p = tp.frontPressureBar.map { String(format: "%.1fbar", $0) } ?? "--"
            let t = tp.frontTemperatureC.map { String(format: "%.0f°", $0) } ?? ""
            parts.append("前 \(p)\(t.isEmpty ? "" : " \(t)")")
        }
        if tp.rearPressureBar != nil || tp.rearTemperatureC != nil {
            let p = tp.rearPressureBar.map { String(format: "%.1fbar", $0) } ?? "--"
            let t = tp.rearTemperatureC.map { String(format: "%.0f°", $0) } ?? ""
            parts.append("后 \(p)\(t.isEmpty ? "" : " \(t)")")
        }
        guard !parts.isEmpty else { return }

        let text = parts.joined(separator: "  ·  ")
        let isAlert = tp.hasPressureOrTempAlert
        let isLight = state.isLightAppearance
        let pillRect = Self.tirePressureRect(for: state.themeStyle, yOffset: yOffset)

        ctx.saveGState()
        let bgColor: CGColor = isAlert
            ? FighterHUDTheme.cgColor(0xDC2626, alpha: 0.88)
            : (isLight ? FighterHUDTheme.cgColor(0xFFFFFF, alpha: 0.90) : FighterHUDTheme.cgColor(0x0B1220, alpha: 0.78))
        let path = CGPath(roundedRect: pillRect, cornerWidth: 11, cornerHeight: 11, transform: nil)
        ctx.addPath(path)
        ctx.setFillColor(bgColor)
        ctx.fillPath()
        if isLight && !isAlert {
            ctx.addPath(path)
            ctx.setStrokeColor(FighterHUDTheme.cgColor(0xCBD5E1))
            ctx.setLineWidth(1.2)
            ctx.strokePath()
        }

        let textColor: CGColor = isAlert
            ? FighterHUDTheme.hudWhite
            : (isLight ? FighterHUDTheme.cgColor(0x0F172A) : FighterHUDTheme.cgColor(0x7DD3FC))
        drawText(
            text,
            at: CGPoint(x: pillRect.midX, y: pillRect.minY + 3.5),
            font: FighterHUDTheme.font(.semiboldUI, size: 12),
            color: textColor,
            alignment: .center,
            in: ctx
        )
        ctx.restoreGState()
    }

    // MARK: - Right Standalone BMS Pod (Only in Phone Standalone Mode)

    func drawRightStandaloneBMSPod(state: HUDRenderState, in ctx: CGContext) {
        let palette = FighterHUDTheme.palette(for: state)
        let rect = FighterHUDTheme.rightStandalonePodRect
        let accent = state.bmsHasAlarm ? palette.accentDanger : palette.accentPrimary

        ctx.saveGState()
        ctx.setFillColor(accent.copy(alpha: 0.24) ?? accent)
        ctx.fill(CGRect(x: rect.minX + 2, y: rect.minY - 1.5, width: 34, height: 4.5))
        ctx.fill(CGRect(x: rect.maxX - 36, y: rect.minY - 1.5, width: 34, height: 4.5))
        ctx.setFillColor(accent.copy(alpha: 0.86) ?? accent)
        ctx.fill(CGRect(x: rect.minX + 4, y: rect.minY, width: 30, height: 2.2))
        ctx.fill(CGRect(x: rect.maxX - 34, y: rect.minY, width: 30, height: 2.2))

        let cardRect = CGRect(x: rect.minX, y: rect.minY + 5, width: rect.width, height: rect.height - 5)
        let cardPath = CGPath(roundedRect: cardRect, cornerWidth: 14, cornerHeight: 14, transform: nil)
        ctx.addPath(cardPath)
        ctx.setFillColor(palette.surfaceFill)
        ctx.fillPath()
        ctx.addPath(cardPath)
        ctx.setStrokeColor(palette.surfaceStroke)
        ctx.setLineWidth(1.5)
        ctx.strokePath()

        drawText(
            state.bmsConnected ? "YYBMS 电池遥测" : "YYBMS 未连接",
            at: CGPoint(x: cardRect.minX + 12, y: cardRect.minY + 10),
            font: FighterHUDTheme.font(.boldDisplay, size: 13.5),
            color: accent,
            alignment: .left,
            in: ctx
        )

        let currentText = state.currentAmps.map { String(format: "%+.1f A", $0) } ?? "-- A"
        let mosText = state.mosTemperatureC.map { String(format: "%.0f°C", $0) } ?? "--°C"
        let battText = state.maxBatteryTemperatureC.map { String(format: "%.0f°C", $0) } ?? "--°C"
        let deltaText = state.cellDeltaVolts.map { String(format: "%.0f mV", $0 * 1000) } ?? "-- mV"

        let rows: [(String, String, CGColor)] = [
            ("实时电流", currentText, (state.currentAmps ?? 0) < -0.5 ? palette.accentRegen : palette.textPrimary),
            ("MOS 温度", mosText, (state.mosTemperatureC ?? 0) >= 65 ? palette.accentWarn : palette.textSecondary),
            ("电芯温度", battText, (state.maxBatteryTemperatureC ?? 0) >= 50 ? palette.accentWarn : palette.textSecondary),
            ("单体压差", deltaText, (state.cellDeltaVolts ?? 0) >= 0.08 ? palette.accentWarn : palette.accentRegen)
        ]

        for (index, row) in rows.enumerated() {
            let y = cardRect.minY + 42 + CGFloat(index) * 34
            drawText(row.0, at: CGPoint(x: cardRect.minX + 12, y: y), font: FighterHUDTheme.font(.mediumUI, size: 12), color: palette.textMuted, alignment: .left, in: ctx)
            drawText(row.1, at: CGPoint(x: cardRect.maxX - 12, y: y - 2), font: FighterHUDTheme.font(.boldDisplay, size: 16), color: row.2, alignment: .right, in: ctx)
        }

        let statusText = state.bmsHasAlarm ? (state.bmsAlarmSummary ?? "保护告警") : "状态正常 · 只读保护"
        drawText(
            statusText,
            at: CGPoint(x: cardRect.midX, y: cardRect.maxY - 22),
            font: FighterHUDTheme.font(.semiboldUI, size: 11.5),
            color: state.bmsHasAlarm ? palette.accentDanger : palette.accentRegen,
            alignment: .center,
            maxWidth: cardRect.width - 16,
            in: ctx
        )
        ctx.restoreGState()
    }


    // MARK: - Vector Maneuver Icons

    func drawManeuverIcon(_ type: ManeuverType, in rect: CGRect, lineWidth: CGFloat, color: CGColor, in ctx: CGContext) {
        ctx.saveGState()
        ctx.setStrokeColor(color)
        ctx.setFillColor(color)
        ctx.setLineWidth(lineWidth)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        let minX = rect.minX, maxX = rect.maxX, minY = rect.minY, maxY = rect.maxY
        let midX = rect.midX, midY = rect.midY, w = rect.width, h = rect.height
        let headSize = min(w, h) * 0.30

        func drawArrowHead(tip: CGPoint, angle: CGFloat, size: CGFloat) {
            ctx.move(to: CGPoint(x: tip.x + cos(angle + 2.42) * size, y: tip.y + sin(angle + 2.42) * size))
            ctx.addLine(to: tip)
            ctx.addLine(to: CGPoint(x: tip.x + cos(angle - 2.42) * size, y: tip.y + sin(angle - 2.42) * size))
            ctx.strokePath()
        }

        switch type {
        case .straight, .freeCruise:
            let tip = CGPoint(x: midX, y: minY + h * 0.12)
            ctx.move(to: CGPoint(x: midX, y: maxY - h * 0.12))
            ctx.addLine(to: tip)
            ctx.strokePath()
            drawArrowHead(tip: tip, angle: -.pi / 2, size: headSize)
        case .turnLeft:
            let tip = CGPoint(x: minX + w * 0.14, y: minY + h * 0.34)
            ctx.move(to: CGPoint(x: maxX - w * 0.24, y: maxY - h * 0.12))
            ctx.addLine(to: CGPoint(x: maxX - w * 0.24, y: minY + h * 0.42))
            ctx.addQuadCurve(to: CGPoint(x: maxX - w * 0.34, y: minY + h * 0.34), control: CGPoint(x: maxX - w * 0.24, y: minY + h * 0.34))
            ctx.addLine(to: tip)
            ctx.strokePath()
            drawArrowHead(tip: tip, angle: .pi, size: headSize)
        case .turnRight:
            let tip = CGPoint(x: maxX - w * 0.14, y: minY + h * 0.34)
            ctx.move(to: CGPoint(x: minX + w * 0.24, y: maxY - h * 0.12))
            ctx.addLine(to: CGPoint(x: minX + w * 0.24, y: minY + h * 0.42))
            ctx.addQuadCurve(to: CGPoint(x: minX + w * 0.34, y: minY + h * 0.34), control: CGPoint(x: minX + w * 0.24, y: minY + h * 0.34))
            ctx.addLine(to: tip)
            ctx.strokePath()
            drawArrowHead(tip: tip, angle: 0, size: headSize)
        case .slightLeft:
            let tip = CGPoint(x: minX + w * 0.24, y: minY + h * 0.18)
            ctx.move(to: CGPoint(x: midX + w * 0.12, y: maxY - h * 0.12))
            ctx.addLine(to: CGPoint(x: midX + w * 0.12, y: midY + h * 0.05))
            ctx.addLine(to: tip)
            ctx.strokePath()
            drawArrowHead(tip: tip, angle: -.pi * 0.72, size: headSize)
        case .slightRight:
            let tip = CGPoint(x: maxX - w * 0.24, y: minY + h * 0.18)
            ctx.move(to: CGPoint(x: midX - w * 0.12, y: maxY - h * 0.12))
            ctx.addLine(to: CGPoint(x: midX - w * 0.12, y: midY + h * 0.05))
            ctx.addLine(to: tip)
            ctx.strokePath()
            drawArrowHead(tip: tip, angle: -.pi * 0.28, size: headSize)
        case .sharpLeft:
            let tip = CGPoint(x: minX + w * 0.18, y: maxY - h * 0.30)
            ctx.move(to: CGPoint(x: maxX - w * 0.22, y: maxY - h * 0.12))
            ctx.addLine(to: CGPoint(x: maxX - w * 0.22, y: minY + h * 0.26))
            ctx.addLine(to: tip)
            ctx.strokePath()
            drawArrowHead(tip: tip, angle: .pi * 0.74, size: headSize)
        case .sharpRight:
            let tip = CGPoint(x: maxX - w * 0.18, y: maxY - h * 0.30)
            ctx.move(to: CGPoint(x: minX + w * 0.22, y: maxY - h * 0.12))
            ctx.addLine(to: CGPoint(x: minX + w * 0.22, y: minY + h * 0.26))
            ctx.addLine(to: tip)
            ctx.strokePath()
            drawArrowHead(tip: tip, angle: .pi * 0.26, size: headSize)
        case .uTurn:
            let tip = CGPoint(x: minX + w * 0.26, y: maxY - h * 0.24)
            ctx.move(to: CGPoint(x: maxX - w * 0.26, y: maxY - h * 0.12))
            ctx.addLine(to: CGPoint(x: maxX - w * 0.26, y: minY + h * 0.36))
            ctx.addArc(center: CGPoint(x: midX, y: minY + h * 0.36), radius: w * 0.24, startAngle: 0, endAngle: .pi, clockwise: true)
            ctx.addLine(to: tip)
            ctx.strokePath()
            drawArrowHead(tip: tip, angle: .pi / 2, size: headSize)
        case .roundabout:
            ctx.addEllipse(in: CGRect(x: midX - w * 0.22, y: midY - h * 0.22, width: w * 0.44, height: h * 0.44))
            ctx.strokePath()
            let tip = CGPoint(x: midX, y: minY + h * 0.10)
            ctx.move(to: CGPoint(x: midX, y: midY - h * 0.22))
            ctx.addLine(to: tip)
            ctx.strokePath()
            drawArrowHead(tip: tip, angle: -.pi / 2, size: headSize * 0.85)
        case .exitRoundabout:
            ctx.addEllipse(in: CGRect(x: midX - w * 0.24, y: midY - h * 0.16, width: w * 0.42, height: h * 0.42))
            ctx.strokePath()
            let exitTip = CGPoint(x: maxX - w * 0.10, y: minY + h * 0.14)
            ctx.move(to: CGPoint(x: midX + w * 0.08, y: midY - h * 0.10))
            ctx.addLine(to: exitTip)
            ctx.strokePath()
            drawArrowHead(tip: exitTip, angle: -.pi / 4, size: headSize * 0.90)
        case .destination:
            ctx.addEllipse(in: CGRect(x: midX - w * 0.26, y: minY + h * 0.14, width: w * 0.52, height: h * 0.52))
            ctx.strokePath()
            ctx.fillEllipse(in: CGRect(x: midX - w * 0.10, y: minY + h * 0.30, width: w * 0.20, height: h * 0.20))
            ctx.move(to: CGPoint(x: midX, y: minY + h * 0.66))
            ctx.addLine(to: CGPoint(x: midX, y: maxY - h * 0.10))
            ctx.strokePath()
        }
        ctx.restoreGState()
    }

    // MARK: - CoreText & Overlay Geometry

    enum TextAlignment { case left, center, right }

    func measureTextWidth(_ text: String, font: CTFont) -> CGFloat {
        let attr = NSAttributedString(string: text, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
        return CGFloat(CTLineGetTypographicBounds(CTLineCreateWithAttributedString(attr), nil, nil, nil))
    }

    public static func weatherBannerRect(for theme: HUDThemeStyle) -> CGRect {
        theme == .fighterNav
            ? CGRect(x: 236, y: 48, width: 286, height: 24)
            : CGRect(x: 236, y: 48, width: 372, height: 24)
    }

    public static func tirePressureRect(for theme: HUDThemeStyle, yOffset: CGFloat) -> CGRect {
        theme == .fighterNav
            ? CGRect(x: 236, y: yOffset, width: 286, height: 22)
            : CGRect(x: 294, y: yOffset, width: 260, height: 22)
    }

    public static let powerWaveformRect = CGRect(x: 604, y: 282, width: 230, height: 100)

    /// 全 21 套主题时钟安全锚点（保证与顶栏、右上避让卡、导航窗、天气、胎压、波形浮窗零碰撞）
    public static func clockRect(for state: HUDRenderState) -> CGRect {
        if state.themeStyle == .fighterNav {
            return CGRect(x: 540, y: 48, width: 64, height: 22)
        }
        return CGRect(x: 756, y: 428, width: 68, height: 24)
    }

    public static func activeOverlayRects(for state: HUDRenderState) -> [(name: String, rect: CGRect)] {
        var rects: [(String, CGRect)] = []
        if state.safeAreaMode == .ninebotAvoidance {
            rects.append(("ninebotTopBar", CGRect(x: 0, y: 0, width: FighterHUDTheme.baseWidth, height: FighterHUDTheme.ninebotTopSafeHeight)))
            rects.append(("ninebotTopRightCard", FighterHUDTheme.ninebotTopRightSafeRect))
        }
        if state.shouldShowNavWindow {
            rects.append(("navWindow", FighterHUDTheme.unifiedNavOverlayRect))
        }
        let weatherAlpha = state.weatherState.bannerAlpha(at: state.nowUptime)
        if weatherAlpha > 0.01 {
            rects.append(("weatherBanner", weatherBannerRect(for: state.themeStyle)))
        }
        if let tp = state.tirePressure, tp.hasSamples {
            rects.append(("tirePressure", tirePressureRect(for: state.themeStyle, yOffset: weatherAlpha > 0.01 ? 78 : 50)))
        }
        if state.showPowerWaveformCard {
            rects.append(("powerWaveform", powerWaveformRect))
        }
        return rects
    }

    func drawText(
        _ text: String,
        at origin: CGPoint,
        font: CTFont,
        color: CGColor,
        alignment: TextAlignment,
        maxWidth: CGFloat? = nil,
        in ctx: CGContext
    ) {
        guard !text.isEmpty else { return }

        let sanitized = Self.sanitizeDisplayText(text)
        if sanitized.hadAnomaly {
            let tag = (Thread.current.threadDictionary["nhud.activeThemeTag"] as? String) ?? "unknown"
            onRenderAnomaly?(tag, text)
        }
        let displayText = sanitized.text
        textCaptureHandler?(displayText)
        var line = makeLine(displayText, font: font, color: color)
        var width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))

        if let maxWidth, width > maxWidth, displayText.count > 2 {
            let ellipsisLine = makeLine("…", font: font, color: color)
            if let truncated = CTLineCreateTruncatedLine(line, Double(maxWidth), .end, ellipsisLine) {
                line = truncated
                width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
            }
        }

        let ascent = CTFontGetAscent(font)
        let drawX: CGFloat
        switch alignment {
        case .left: drawX = origin.x
        case .center: drawX = origin.x - width / 2.0
        case .right: drawX = origin.x - width
        }

        ctx.saveGState()
        ctx.translateBy(x: drawX, y: origin.y + ascent)
        ctx.scaleBy(x: 1, y: -1)
        ctx.textMatrix = .identity
        ctx.textPosition = .zero
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }

    private func makeLine(_ text: String, font: CTFont, color: CGColor) -> CTLine {
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color
        ]
        return CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
    }
}
