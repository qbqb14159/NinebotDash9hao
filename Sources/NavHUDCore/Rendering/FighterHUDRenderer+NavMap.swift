import CoreGraphics
import Foundation

extension FighterHUDRenderer {
    /// 统一无框暗角 / 亮色悬浮高德导航视口（替代生硬四边框，H.264 4:2:0 清晰可读）
    func drawFramelessNavViewport(
        state: HUDRenderState,
        rect: CGRect,
        palette: HUDThemePalette,
        isCircular: Bool,
        in ctx: CGContext
    ) {
        let isLight = !palette.isDark
        let accent = palette.accentPrimary

        // 顶部无框边角航电刻度（矩形模式下显示）
        if !isCircular {
            ctx.saveGState()
            ctx.setFillColor(accent.copy(alpha: isLight ? 0.20 : 0.24) ?? accent)
            ctx.fill(CGRect(x: rect.minX + 2, y: rect.minY - 1.5, width: 34, height: 4.5))
            ctx.fill(CGRect(x: rect.maxX - 36, y: rect.minY - 1.5, width: 34, height: 4.5))
            ctx.setFillColor(accent.copy(alpha: 0.88) ?? accent)
            ctx.fill(CGRect(x: rect.minX + 4, y: rect.minY, width: 30, height: 2.2))
            ctx.fill(CGRect(x: rect.maxX - 34, y: rect.minY, width: 30, height: 2.2))
            ctx.restoreGState()
        }

        if state.navDisplayMode == .simpleArrow && state.navState.isNavigating {
            drawSimpleNavViewport(state: state, rect: rect, palette: palette, in: ctx)
            return
        }

        let cardRect = isCircular
            ? rect
            : CGRect(x: rect.minX, y: rect.minY + 5, width: rect.width, height: rect.height - 5)

        ctx.saveGState()
        let clipPath: CGPath = isCircular
            ? CGPath(ellipseIn: cardRect, transform: nil)
            : CGPath(roundedRect: cardRect, cornerWidth: 14, cornerHeight: 14, transform: nil)
        ctx.addPath(clipPath)
        ctx.clip()

        // 渐变底板
        let bgColors: CFArray = isLight
            ? [FighterHUDTheme.cgColor(0xFFFFFF, alpha: 0.98), FighterHUDTheme.cgColor(0xF1F5FA, alpha: 0.98)] as CFArray
            : [FighterHUDTheme.cgColor(0x030710, alpha: 0.96), FighterHUDTheme.cgColor(0x071122, alpha: 0.96)] as CFArray
        if let grad = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0, 1]) {
            ctx.drawLinearGradient(grad, start: CGPoint(x: cardRect.midX, y: cardRect.minY), end: CGPoint(x: cardRect.midX, y: cardRect.maxY), options: [])
        }

        // 街景瓦片 + 导航路线或战术雷达
        let mapRect = CGRect(x: cardRect.minX, y: cardRect.minY + (isCircular ? 38 : 54), width: cardRect.width, height: cardRect.height - (isCircular ? 38 : 54))
        drawMapOrRadarArea(state: state, rect: mapRect, accent: accent, isLight: isLight, in: ctx)

        // 顶部柔和渐隐遮罩（确保转向大字与路名清晰浮现）
        let scrimBaseHex: UInt32 = isLight ? 0xFFFFFF : 0x000000
        let topFade = [
            FighterHUDTheme.cgColor(scrimBaseHex, alpha: isLight ? 0.94 : 0.92),
            FighterHUDTheme.cgColor(scrimBaseHex, alpha: isLight ? 0.68 : 0.58),
            FighterHUDTheme.cgColor(scrimBaseHex, alpha: 0.0)
        ] as CFArray
        if let grad = CGGradient(colorsSpace: colorSpace, colors: topFade, locations: [0, 0.58, 1]) {
            ctx.drawLinearGradient(grad, start: CGPoint(x: cardRect.midX, y: cardRect.minY), end: CGPoint(x: cardRect.midX, y: cardRect.minY + 74), options: [])
        }

        // 底部柔和渐隐遮罩
        let botFade = [
            FighterHUDTheme.cgColor(scrimBaseHex, alpha: 0.0),
            FighterHUDTheme.cgColor(scrimBaseHex, alpha: isLight ? 0.92 : 0.88)
        ] as CFArray
        if let grad = CGGradient(colorsSpace: colorSpace, colors: botFade, locations: [0, 1]) {
            ctx.drawLinearGradient(grad, start: CGPoint(x: cardRect.midX, y: cardRect.maxY - 34), end: CGPoint(x: cardRect.midX, y: cardRect.maxY), options: [])
        }

        // 导航文本
        let nav = state.navState
        let primaryText = palette.textPrimary
        let secondaryText = palette.textSecondary
        let iconColor = nav.isOffRoute ? palette.accentWarn : accent

        if nav.isNavigating {
            let iconX = isCircular ? cardRect.midX - 50 : cardRect.minX + 8
            let iconY = isCircular ? cardRect.minY + 18 : cardRect.minY + 12
            let iconSize: CGFloat = isCircular ? 26 : 32
            drawManeuverIcon(
                nav.maneuver,
                in: CGRect(x: iconX, y: iconY, width: iconSize, height: iconSize),
                lineWidth: isCircular ? 3.6 : 4.0,
                color: iconColor,
                in: ctx
            )
            drawText(
                nav.isOffRoute ? "偏航重算" : nav.formattedTurnDistance,
                at: CGPoint(x: iconX + (isCircular ? 30 : 38), y: isCircular ? cardRect.minY + 16 : cardRect.minY + 7),
                font: FighterHUDTheme.font(.boldDisplay, size: isCircular ? 19 : 24),
                color: nav.isOffRoute ? palette.accentWarn : primaryText,
                alignment: .left,
                maxWidth: cardRect.width - (isCircular ? 106 : 52),
                in: ctx
            )
            let subtitle = nav.roadName.isEmpty ? nav.actionText : "\(nav.maneuver.chineseVerb) \(nav.roadName)"
            drawText(
                subtitle,
                at: CGPoint(x: isCircular ? cardRect.midX : cardRect.minX + 46, y: isCircular ? cardRect.minY + 46 : cardRect.minY + 36),
                font: FighterHUDTheme.font(.semiboldUI, size: isCircular ? 11.5 : 12.5),
                color: secondaryText,
                alignment: isCircular ? .center : .left,
                maxWidth: cardRect.width - (isCircular ? 58 : 52),
                in: ctx
            )
            if isCircular {
                drawText(
                    "\(nav.formattedRemainingDistance) · \(nav.isWeakNetwork ? "弱网" : nav.formattedETA)",
                    at: CGPoint(x: cardRect.midX, y: cardRect.maxY - 30),
                    font: FighterHUDTheme.font(.boldDisplay, size: 11),
                    color: accent,
                    alignment: .center,
                    maxWidth: cardRect.width - 68,
                    in: ctx
                )
            } else {
                drawText(
                    nav.formattedRemainingDistance,
                    at: CGPoint(x: cardRect.minX + 10, y: cardRect.maxY - 22),
                    font: FighterHUDTheme.font(.boldDisplay, size: 12.5),
                    color: primaryText,
                    alignment: .left,
                    in: ctx
                )
                drawText(
                    nav.isWeakNetwork ? "弱网雷达" : nav.formattedETA,
                    at: CGPoint(x: cardRect.maxX - 10, y: cardRect.maxY - 22),
                    font: FighterHUDTheme.font(.boldDisplay, size: 12.5),
                    color: nav.isWeakNetwork ? palette.accentWarn : accent,
                    alignment: .right,
                    in: ctx
                )
            }
        } else {
            let iconX = isCircular ? cardRect.midX - 54 : cardRect.minX + 8
            drawManeuverIcon(
                .straight,
                in: CGRect(x: iconX, y: cardRect.minY + 12, width: 26, height: 30),
                lineWidth: 3.6,
                color: accent,
                in: ctx
            )
            drawText(
                "自由巡航",
                at: CGPoint(x: iconX + 34, y: cardRect.minY + 8),
                font: FighterHUDTheme.font(.boldDisplay, size: isCircular ? 19 : 22),
                color: primaryText,
                alignment: .left,
                in: ctx
            )
            drawText(
                "航向 \(state.compassCardinal) \(state.normalizedHeadingInt)°",
                at: CGPoint(x: isCircular ? cardRect.midX : cardRect.minX + 42, y: cardRect.minY + 36),
                font: FighterHUDTheme.font(.semiboldUI, size: 12.5),
                color: secondaryText,
                alignment: isCircular ? .center : .left,
                in: ctx
            )
            if !isCircular {
                drawText(
                    state.cyclingRouteMode.title,
                    at: CGPoint(x: cardRect.minX + 10, y: cardRect.maxY - 22),
                    font: FighterHUDTheme.font(.semiboldUI, size: 11.5),
                    color: secondaryText,
                    alignment: .left,
                    in: ctx
                )
                drawText(
                    "待设导航",
                    at: CGPoint(x: cardRect.maxX - 10, y: cardRect.maxY - 22),
                    font: FighterHUDTheme.font(.mediumUI, size: 11.5),
                    color: palette.textMuted,
                    alignment: .right,
                    in: ctx
                )
            }
        }
        ctx.restoreGState()

        // 圆形雷达或亮色卡片保留 1.5px 极细外环以界定边界
        if isCircular || isLight {
            ctx.saveGState()
            ctx.addPath(clipPath)
            ctx.setStrokeColor(isCircular ? accent.copy(alpha: 0.65) ?? accent : palette.navCardStroke)
            ctx.setLineWidth(isCircular ? 2.0 : 1.5)
            ctx.strokePath()
            ctx.restoreGState()
        }
    }

    /// 通用左上角叠加导航窗（供 15 套无内建小地图主题统一调用）
    func drawHotPlugNavOverlay(state: HUDRenderState, in ctx: CGContext) {
        let palette = FighterHUDTheme.palette(for: state)
        let rect = FighterHUDTheme.unifiedNavOverlayRect
        // 柔和底垫遮蔽底层表盘线条，不画死板重框
        ctx.saveGState()
        let padRect = rect.insetBy(dx: -5, dy: -4)
        let padPath = CGPath(roundedRect: padRect, cornerWidth: 16, cornerHeight: 16, transform: nil)
        ctx.addPath(padPath)
        ctx.setFillColor(palette.canvasBg.copy(alpha: 0.90) ?? palette.canvasBg)
        ctx.fillPath()
        ctx.restoreGState()

        drawFramelessNavViewport(state: state, rect: rect, palette: palette, isCircular: false, in: ctx)
    }

    private func drawSimpleNavViewport(state: HUDRenderState, rect: CGRect, palette: HUDThemePalette, in ctx: CGContext) {
        let nav = state.navState
        let centerX = rect.midX
        let accent = palette.accentPrimary

        ctx.saveGState()
        if !palette.isDark {
            let bgPath = CGPath(roundedRect: rect, cornerWidth: 14, cornerHeight: 14, transform: nil)
            ctx.addPath(bgPath)
            ctx.setFillColor(palette.navCardBg)
            ctx.fillPath()
            ctx.addPath(bgPath)
            ctx.setStrokeColor(palette.navCardStroke)
            ctx.setLineWidth(1.5)
            ctx.strokePath()
        } else {
            let glowColors = [accent.copy(alpha: 0.22) ?? accent, accent.copy(alpha: 0.0) ?? accent] as CFArray
            if let grad = CGGradient(colorsSpace: colorSpace, colors: glowColors, locations: [0, 1]) {
                let glowCenter = CGPoint(x: centerX, y: rect.minY + 62)
                ctx.drawRadialGradient(grad, startCenter: glowCenter, startRadius: 6, endCenter: glowCenter, endRadius: 56, options: [])
            }
        }
        ctx.restoreGState()

        drawManeuverIcon(
            nav.maneuver,
            in: CGRect(x: centerX - 34, y: rect.minY + 24, width: 68, height: 68),
            lineWidth: 7.2,
            color: nav.isOffRoute ? palette.accentWarn : accent,
            in: ctx
        )
        drawText(
            nav.isOffRoute ? "偏航重算" : nav.formattedTurnDistance,
            at: CGPoint(x: centerX, y: rect.minY + 104),
            font: FighterHUDTheme.font(.boldDisplay, size: 32),
            color: palette.textPrimary,
            alignment: .center,
            maxWidth: rect.width - 14,
            in: ctx
        )
        ctx.saveGState()
        ctx.setFillColor(accent.copy(alpha: 0.28) ?? accent)
        ctx.fill(CGRect(x: centerX - 48, y: rect.minY + 152, width: 96, height: 1.5))
        ctx.restoreGState()

        drawText(
            nav.formattedRemainingDistance,
            at: CGPoint(x: centerX, y: rect.minY + 162),
            font: FighterHUDTheme.font(.boldDisplay, size: 20),
            color: accent,
            alignment: .center,
            in: ctx
        )
    }

    /// 统一对齐街景瓦片与电光路线绘制
    @discardableResult
    func drawAlignedStreetMapAndRoute(
        state: HUDRenderState,
        riderPt: CGPoint,
        displayScale: CGFloat,
        accentColor: CGColor,
        isLight: Bool,
        glowWidth: CGFloat,
        coreWidth: CGFloat,
        innerWidth: CGFloat,
        allowFreeCruiseMap: Bool = false,
        drawRouteOverlay: Bool = true,
        in ctx: CGContext
    ) -> Bool {
        let nav = state.navState
        let headingRad = CGFloat(state.headingDegrees * .pi / 180.0)
        let cosH = cos(Double(headingRad))
        let sinH = sin(Double(headingRad))
        let safeScale = max(0.35, displayScale)
        let effectiveMPP = max(0.25, nav.mapMetersPerPixel / Double(safeScale))
        let anchorGCJ = (nav.isLocationSnapped ? nav.matchedLocationGCJ02 : nil) ?? nav.currentLocationGCJ02

        var drewStreetMap = false
        if (nav.isNavigating || allowFreeCruiseMap) && !nav.isWeakNetwork, let mapImage = nav.mapSnapshotImage {
            var mapCenterScreen = riderPt
            if let anchor = anchorGCJ, let mapCenter = nav.mapCenterGCJ02 {
                let delta = CoordinateTransform.localOffsetMeters(from: anchor, to: mapCenter)
                let rightM = delta.east * cosH - delta.north * sinH
                let fwdM = delta.east * sinH + delta.north * cosH
                mapCenterScreen = CGPoint(
                    x: riderPt.x + CGFloat(rightM / effectiveMPP),
                    y: riderPt.y - CGFloat(fwdM / effectiveMPP)
                )
            }
            let drawW = CGFloat(mapImage.width) * safeScale
            let drawH = CGFloat(mapImage.height) * safeScale
            ctx.saveGState()
            ctx.interpolationQuality = .high
            ctx.translateBy(x: mapCenterScreen.x, y: mapCenterScreen.y)
            ctx.rotate(by: -headingRad)
            ctx.scaleBy(x: 1, y: -1)
            ctx.draw(mapImage, in: CGRect(x: -drawW * 0.5, y: -drawH * 0.5, width: drawW, height: drawH))
            ctx.restoreGState()
            drewStreetMap = true
        }

        if drawRouteOverlay && nav.isNavigating, let origin = anchorGCJ, nav.upcomingPolylineGCJ02.count >= 2 {
            var points: [CGPoint] = []
            points.reserveCapacity(nav.upcomingPolylineGCJ02.count)
            for coord in nav.upcomingPolylineGCJ02 {
                let offset = CoordinateTransform.localOffsetMeters(from: origin, to: coord)
                let rightMeters = offset.east * cosH - offset.north * sinH
                let forwardMeters = offset.east * sinH + offset.north * cosH
                points.append(CGPoint(
                    x: riderPt.x + CGFloat(rightMeters / effectiveMPP),
                    y: riderPt.y - CGFloat(forwardMeters / effectiveMPP)
                ))
            }
            if points.count >= 2 {
                ctx.saveGState()
                let routePath = CGMutablePath()
                routePath.move(to: points[0])
                for pt in points.dropFirst() { routePath.addLine(to: pt) }
                ctx.setLineCap(.round)
                ctx.setLineJoin(.round)

                ctx.addPath(routePath)
                ctx.setStrokeColor(accentColor.copy(alpha: isLight ? 0.22 : 0.20) ?? accentColor)
                ctx.setLineWidth(glowWidth)
                ctx.strokePath()

                ctx.addPath(routePath)
                ctx.setStrokeColor(accentColor)
                ctx.setLineWidth(coreWidth)
                ctx.strokePath()

                ctx.addPath(routePath)
                ctx.setStrokeColor(FighterHUDTheme.cgColor(isLight ? 0xFFFFFF : 0xE0FFFF, alpha: 0.92))
                ctx.setLineWidth(innerWidth)
                ctx.strokePath()
                ctx.restoreGState()
            }
        }
        return drewStreetMap
    }

    private func drawMapOrRadarArea(state: HUDRenderState, rect: CGRect, accent: CGColor, isLight: Bool, in ctx: CGContext) {
        ctx.saveGState()
        ctx.clip(to: rect)

        let nav = state.navState
        let riderPt = CGPoint(x: rect.midX, y: rect.minY + rect.height * 0.62)
        let headingRad = CGFloat(state.headingDegrees * .pi / 180.0)

        let navMapScale: CGFloat
        if let mapImg = nav.mapSnapshotImage, mapImg.width >= 900, nav.mapMetersPerPixel > 0 {
            // 高清 2x 底图（如 MapKit 1400px）按实际 mpp 归一化到小窗经典视野（~1.2 m/px），保持 2x 超采样锐度
            navMapScale = CGFloat(max(0.42, min(0.85, 0.85 * (nav.mapMetersPerPixel / 1.05))))
        } else {
            navMapScale = 0.85
        }
        let hasStreetMap = drawAlignedStreetMapAndRoute(
            state: state,
            riderPt: riderPt,
            displayScale: navMapScale,
            accentColor: accent,
            isLight: isLight,
            glowWidth: 9.5,
            coreWidth: 5.0,
            innerWidth: 2.0,
            in: ctx
        )
        if !hasStreetMap {
            drawTacticalRadarGrid(center: riderPt, headingRad: headingRad, animationTime: state.animationTime, isNavigating: nav.isNavigating, accent: accent, isLight: isLight, in: ctx)
            if nav.isNavigating {
                var radarNav = nav
                radarNav.mapSnapshotImage = nil
                radarNav.isWeakNetwork = true
                var radarState = state
                radarState.navState = radarNav
                _ = drawAlignedStreetMapAndRoute(
                    state: radarState,
                    riderPt: riderPt,
                    displayScale: 0.85,
                    accentColor: accent,
                    isLight: isLight,
                    glowWidth: 9.5,
                    coreWidth: 5.0,
                    innerWidth: 2.0,
                    in: ctx
                )
            }
        }

        let northRadius: CGFloat = 50
        let northX = riderPt.x - sin(headingRad) * northRadius
        let northY = riderPt.y - cos(headingRad) * northRadius
        drawText(
            "N",
            at: CGPoint(x: northX, y: northY - 6),
            font: FighterHUDTheme.font(.boldDisplay, size: 11.5),
            color: FighterHUDTheme.hudCrimson,
            alignment: .center,
            in: ctx
        )

        drawFighterCursor(at: riderPt, accent: accent, isLight: isLight, in: ctx)
        ctx.restoreGState()
    }

    private func drawTacticalRadarGrid(center: CGPoint, headingRad: CGFloat, animationTime: TimeInterval, isNavigating: Bool, accent: CGColor, isLight: Bool, in ctx: CGContext) {
        ctx.saveGState()
        ctx.setStrokeColor(accent.copy(alpha: isLight ? 0.25 : 0.22) ?? accent)
        ctx.setLineWidth(1.4)
        for radius in [CGFloat(34), CGFloat(68), CGFloat(102)] {
            ctx.addArc(center: center, radius: radius, startAngle: .pi * 1.12, endAngle: .pi * 1.88, clockwise: false)
            ctx.strokePath()
        }

        ctx.saveGState()
        ctx.translateBy(x: center.x, y: center.y)
        ctx.rotate(by: -headingRad)
        ctx.setStrokeColor(accent.copy(alpha: isLight ? 0.16 : 0.14) ?? accent)
        ctx.setLineWidth(1.2)
        ctx.move(to: CGPoint(x: -116, y: 0))
        ctx.addLine(to: CGPoint(x: 116, y: 0))
        ctx.move(to: CGPoint(x: 0, y: -116))
        ctx.addLine(to: CGPoint(x: 0, y: 116))
        ctx.strokePath()
        ctx.restoreGState()

        let sway = CGFloat(sin(animationTime.finiteOr(0) * 1.4)) * (isNavigating ? 0.04 : 0.12)
        let beamAngle = -CGFloat.pi / 2 + sway
        let beamPath = CGMutablePath()
        beamPath.move(to: center)
        beamPath.addArc(center: center, radius: 62, startAngle: beamAngle - 0.34, endAngle: beamAngle + 0.34, clockwise: false)
        beamPath.closeSubpath()

        ctx.saveGState()
        ctx.addPath(beamPath)
        ctx.clip()
        let wedgeColors = [accent.copy(alpha: isLight ? 0.20 : 0.28) ?? accent, accent.copy(alpha: 0.0) ?? accent] as CFArray
        if let grad = CGGradient(colorsSpace: colorSpace, colors: wedgeColors, locations: [0, 1]) {
            ctx.drawRadialGradient(grad, startCenter: center, startRadius: 4, endCenter: center, endRadius: 62, options: [])
        }
        ctx.restoreGState()
        ctx.restoreGState()
    }

    private func drawFighterCursor(at center: CGPoint, accent: CGColor, isLight: Bool, in ctx: CGContext) {
        ctx.saveGState()
        let path = CGMutablePath()
        path.move(to: CGPoint(x: center.x, y: center.y - 13))
        path.addLine(to: CGPoint(x: center.x + 9.5, y: center.y + 9.5))
        path.addLine(to: CGPoint(x: center.x, y: center.y + 4.5))
        path.addLine(to: CGPoint(x: center.x - 9.5, y: center.y + 9.5))
        path.closeSubpath()

        ctx.addPath(path)
        ctx.setStrokeColor(accent.copy(alpha: 0.30) ?? accent)
        ctx.setLineWidth(5.0)
        ctx.strokePath()

        ctx.addPath(path)
        ctx.setFillColor(isLight ? accent : FighterHUDTheme.hudWhite)
        ctx.fillPath()

        ctx.addPath(path)
        ctx.setStrokeColor(isLight ? FighterHUDTheme.hudWhite : accent)
        ctx.setLineWidth(1.8)
        ctx.strokePath()
        ctx.restoreGState()
    }

}
