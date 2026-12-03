import CoreGraphics
import CoreText
import Foundation

/// 7 套扩展旗舰 5 寸仪表 UI 皮肤：
/// 【带常驻专属小地图窗（5 套 + 主文件战机导航共 6 套）】
/// 1. 超跑导航（GT NAV）：左侧 3D 金属圆形地图/雷达表盘 + 中置金属红针车速大表
/// 2. 宝马 M 导航（M-SPORT）：左侧 M 蓝框小地图 + 巨幅斜体速度 + 经典折线爬坡功率带
/// 3. 杜卡迪赛道（TRACK EVO）：顶置 22 格 LED 功率灯 + 左侧碳纤红线小地图 + G 值遥测
/// 4. 动能竞速（KINETIK）：左侧红白机能框小地图 + 240° 开放功率弧环 + 双全宽能量条
/// 5. 极简高亮（DAYLIGHT）：左上亮色白天街景小地图 + 白底黑字烈日防反光高对比卡片
///
/// 【纯净无地图竞速皮肤（2 套）】
/// 6. 纯血超跑（PURE GT）：经典 3D 金属拉丝功率圆表 + 激光红针大车速表
/// 7. 跃马黄表（SCUDERIA）：法拉利 Giallo Modena 跃马黄大表盘 + 碳纤赛道遥测
extension FighterHUDRenderer {

    // MARK: - Shared Themed Mini-Map Component (Dark / Light / Circular / Simple Arrow)

    struct MiniMapStyle {
        let accentColor: CGColor
        let borderColor: CGColor
        let isLight: Bool
        let isCircular: Bool
        let cornerRadius: CGFloat

        init(accentColor: CGColor, borderColor: CGColor, isLight: Bool = false, isCircular: Bool = false, cornerRadius: CGFloat = 12) {
            self.accentColor = accentColor
            self.borderColor = borderColor
            self.isLight = isLight
            self.isCircular = isCircular
            self.cornerRadius = cornerRadius
        }
    }

    func drawThemedMiniMapViewport(state: HUDRenderState, in rect: CGRect, style: MiniMapStyle, in ctx: CGContext) {
        let nav = state.navState

        ctx.saveGState()
        let clipPath: CGPath = style.isCircular
            ? CGPath(ellipseIn: rect, transform: nil)
            : CGPath(roundedRect: rect, cornerWidth: style.cornerRadius, cornerHeight: style.cornerRadius, transform: nil)

        ctx.addPath(clipPath)
        ctx.clip()

        // 1. 简易大箭头模式（正在导航且用户开启简易模式时生效）
        if state.navDisplayMode == .simpleArrow && nav.isNavigating {
            ctx.setFillColor(style.isLight ? FighterHUDTheme.hudWhite : FighterHUDTheme.pureBlack)
            ctx.fill(rect)
            let iconSize = min(rect.width, rect.height) * 0.34
            drawManeuverIcon(
                nav.maneuver,
                in: CGRect(x: rect.midX - iconSize / 2, y: rect.minY + rect.height * 0.14, width: iconSize, height: iconSize),
                lineWidth: 6.2,
                color: style.accentColor,
                in: ctx
            )
            drawText(
                nav.isOffRoute ? "偏航重算" : nav.formattedTurnDistance,
                at: CGPoint(x: rect.midX, y: rect.minY + rect.height * 0.56),
                font: FighterHUDTheme.font(.boldDisplay, size: 28),
                color: style.isLight ? FighterHUDTheme.cgColor(0x0E1726) : FighterHUDTheme.hudWhite,
                alignment: .center,
                in: ctx
            )
            drawText(
                nav.formattedRemainingDistance,
                at: CGPoint(x: rect.midX, y: rect.minY + rect.height * 0.78),
                font: FighterHUDTheme.font(.boldDisplay, size: 16),
                color: style.accentColor,
                alignment: .center,
                in: ctx
            )
            ctx.restoreGState()
            drawMiniMapBorder(clipPath, borderColor: style.borderColor, isCircular: style.isCircular, in: ctx)
            return
        }

        // 2. 底板填充（暗黑深海蓝 or 日光亮白灰）
        ctx.setFillColor(style.isLight ? FighterHUDTheme.cgColor(0xE9EFF6) : FighterHUDTheme.cgColor(0x060E1C))
        ctx.fill(rect)

        let riderPt = CGPoint(x: rect.midX, y: rect.minY + rect.height * (style.isCircular ? 0.58 : 0.64))
        let headingRad = CGFloat(state.headingDegrees * .pi / 180.0)

        // 3. 街景底图（有网）或 风格化战术雷达/路网网格（自由巡航 / 弱网）
        if nav.isNavigating && !nav.isWeakNetwork, let mapImage = nav.mapSnapshotImage {
            ctx.saveGState()
            ctx.translateBy(x: riderPt.x, y: riderPt.y)
            ctx.rotate(by: -headingRad)
            ctx.scaleBy(x: 1, y: -1)
            let drawSize = max(rect.width, rect.height) * 1.45
            ctx.draw(mapImage, in: CGRect(x: -drawSize / 2, y: -drawSize / 2, width: drawSize, height: drawSize))
            ctx.restoreGState()
        } else {
            drawMiniRadar(center: riderPt, headingRad: headingRad, accent: style.accentColor, isLight: style.isLight, animTime: state.animationTime, in: ctx)
        }

        // 4. 导航中叠加主题色发光矢量电光路线
        if nav.isNavigating, let origin = nav.currentLocationGCJ02, nav.upcomingPolylineGCJ02.count >= 2 {
            let mpp = max(0.5, nav.mapMetersPerPixel)
            var pts: [CGPoint] = []
            let cosH = cos(Double(headingRad))
            let sinH = sin(Double(headingRad))
            for coord in nav.upcomingPolylineGCJ02 {
                let off = CoordinateTransform.localOffsetMeters(from: origin, to: coord)
                let rightM = off.east * cosH - off.north * sinH
                let fwdM = off.east * sinH + off.north * cosH
                pts.append(CGPoint(x: riderPt.x + CGFloat(rightM / mpp), y: riderPt.y - CGFloat(fwdM / mpp)))
            }
            if pts.count >= 2 {
                ctx.saveGState()
                let routePath = CGMutablePath()
                routePath.move(to: pts[0])
                for pt in pts.dropFirst() { routePath.addLine(to: pt) }
                ctx.setLineCap(.round)
                ctx.setLineJoin(.round)

                ctx.addPath(routePath)
                ctx.setStrokeColor(style.accentColor.copy(alpha: style.isLight ? 0.25 : 0.28) ?? style.accentColor)
                ctx.setLineWidth(12)
                ctx.strokePath()

                ctx.addPath(routePath)
                ctx.setStrokeColor(style.accentColor)
                ctx.setLineWidth(5.0)
                ctx.strokePath()

                ctx.addPath(routePath)
                ctx.setStrokeColor(FighterHUDTheme.hudWhite.copy(alpha: 0.9) ?? FighterHUDTheme.hudWhite)
                ctx.setLineWidth(1.8)
                ctx.strokePath()
                ctx.restoreGState()
            }
        }

        // 5. 指北红标 N + 车头战机光标
        let northR = min(rect.width, rect.height) * 0.27
        let nx = riderPt.x - sin(headingRad) * northR
        let ny = riderPt.y - cos(headingRad) * northR
        drawText("N", at: CGPoint(x: nx, y: ny - 6), font: FighterHUDTheme.font(.boldDisplay, size: 11), color: FighterHUDTheme.hudCrimson, alignment: .center, in: ctx)

        ctx.saveGState()
        let tri = CGMutablePath()
        tri.move(to: CGPoint(x: riderPt.x, y: riderPt.y - 12))
        tri.addLine(to: CGPoint(x: riderPt.x + 8.5, y: riderPt.y + 9))
        tri.addLine(to: CGPoint(x: riderPt.x, y: riderPt.y + 4.5))
        tri.addLine(to: CGPoint(x: riderPt.x - 8.5, y: riderPt.y + 9))
        tri.closeSubpath()
        ctx.addPath(tri)
        ctx.setFillColor(style.isLight ? style.accentColor : FighterHUDTheme.hudWhite)
        ctx.fillPath()
        ctx.addPath(tri)
        ctx.setStrokeColor(style.isLight ? FighterHUDTheme.hudWhite : style.accentColor)
        ctx.setLineWidth(1.8)
        ctx.strokePath()
        ctx.restoreGState()

        // 6. 顶部转向浮层与底部里程浮层
        if style.isCircular {
            // 圆形地图表盘：上下弧形柔和暗罩 + 居中精简转向/航向
            let topGrad = [FighterHUDTheme.cgColor(0x000000, alpha: 0.92), FighterHUDTheme.cgColor(0x000000, alpha: 0.0)] as CFArray
            if let g = CGGradient(colorsSpace: colorSpace, colors: topGrad, locations: [0, 1]) {
                ctx.drawLinearGradient(g, start: CGPoint(x: rect.midX, y: rect.minY), end: CGPoint(x: rect.midX, y: rect.minY + 62), options: [])
            }
            let botGrad = [FighterHUDTheme.cgColor(0x000000, alpha: 0.0), FighterHUDTheme.cgColor(0x000000, alpha: 0.92)] as CFArray
            if let g = CGGradient(colorsSpace: colorSpace, colors: botGrad, locations: [0, 1]) {
                ctx.drawLinearGradient(g, start: CGPoint(x: rect.midX, y: rect.maxY - 40), end: CGPoint(x: rect.midX, y: rect.maxY), options: [])
            }
            if nav.isNavigating {
                drawManeuverIcon(nav.maneuver, in: CGRect(x: rect.midX - 46, y: rect.minY + 18, width: 22, height: 22), lineWidth: 3.0, color: style.accentColor, in: ctx)
                drawText(nav.formattedTurnDistance, at: CGPoint(x: rect.midX - 18, y: rect.minY + 17), font: FighterHUDTheme.font(.boldDisplay, size: 19), color: FighterHUDTheme.hudWhite, alignment: .left, in: ctx)
                drawText(nav.roadName.isEmpty ? nav.maneuver.chineseVerb : nav.roadName, at: CGPoint(x: rect.midX, y: rect.minY + 41), font: FighterHUDTheme.font(.semiboldUI, size: 11), color: FighterHUDTheme.hudSoftWhite, alignment: .center, maxWidth: rect.width * 0.65, in: ctx)
                drawText("\(nav.formattedRemainingDistance) · \(nav.formattedETA)", at: CGPoint(x: rect.midX, y: rect.maxY - 30), font: FighterHUDTheme.font(.boldDisplay, size: 10.5), color: style.accentColor, alignment: .center, maxWidth: rect.width * 0.62, in: ctx)
            } else {
                drawText("雷达巡航", at: CGPoint(x: rect.midX, y: rect.minY + 20), font: FighterHUDTheme.font(.boldDisplay, size: 15), color: FighterHUDTheme.hudWhite, alignment: .center, in: ctx)
                drawText("\(state.compassCardinal) \(state.normalizedHeadingInt)°", at: CGPoint(x: rect.midX, y: rect.maxY - 30), font: FighterHUDTheme.font(.boldDisplay, size: 11.5), color: style.accentColor, alignment: .center, in: ctx)
            }
        } else {
            // 矩形小地图窗：顶部高对比转向条 + 底部剩余距离
            let headerH: CGFloat = 46
            if style.isLight {
                ctx.setFillColor(nav.isNavigating ? style.accentColor : FighterHUDTheme.cgColor(0xFFFFFF, alpha: 0.92))
                ctx.fill(CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: headerH))
            } else {
                let topFade = [FighterHUDTheme.cgColor(0x000000, alpha: 0.94), FighterHUDTheme.cgColor(0x000000, alpha: 0.62), FighterHUDTheme.cgColor(0x000000, alpha: 0.0)] as CFArray
                if let g = CGGradient(colorsSpace: colorSpace, colors: topFade, locations: [0, 0.7, 1]) {
                    ctx.drawLinearGradient(g, start: CGPoint(x: rect.midX, y: rect.minY), end: CGPoint(x: rect.midX, y: rect.minY + headerH + 14), options: [])
                }
            }

            let textPrimary = (style.isLight && !nav.isNavigating) ? FighterHUDTheme.cgColor(0x0E1726) : FighterHUDTheme.hudWhite
            let textSub = (style.isLight && !nav.isNavigating) ? FighterHUDTheme.cgColor(0x52657D) : FighterHUDTheme.hudSoftWhite

            if nav.isNavigating {
                drawManeuverIcon(nav.maneuver, in: CGRect(x: rect.minX + 8, y: rect.minY + 8, width: 28, height: 28), lineWidth: 3.4, color: style.isLight ? FighterHUDTheme.hudWhite : style.accentColor, in: ctx)
                drawText(nav.isOffRoute ? "重算中" : nav.formattedTurnDistance, at: CGPoint(x: rect.minX + 42, y: rect.minY + 4), font: FighterHUDTheme.font(.boldDisplay, size: 20), color: textPrimary, alignment: .left, maxWidth: rect.width - 48, in: ctx)
                let sub = nav.roadName.isEmpty ? nav.maneuver.chineseVerb : "\(nav.maneuver.chineseVerb) \(nav.roadName)"
                drawText(sub, at: CGPoint(x: rect.minX + 42, y: rect.minY + 27), font: FighterHUDTheme.font(.semiboldUI, size: 11.5), color: textSub, alignment: .left, maxWidth: rect.width - 46, in: ctx)
            } else {
                drawManeuverIcon(.straight, in: CGRect(x: rect.minX + 8, y: rect.minY + 9, width: 22, height: 24), lineWidth: 3.0, color: style.accentColor, in: ctx)
                drawText("自由巡航", at: CGPoint(x: rect.minX + 36, y: rect.minY + 6), font: FighterHUDTheme.font(.boldDisplay, size: 17), color: textPrimary, alignment: .left, in: ctx)
                drawText("航向 \(state.compassCardinal) \(state.normalizedHeadingInt)°", at: CGPoint(x: rect.minX + 36, y: rect.minY + 27), font: FighterHUDTheme.font(.semiboldUI, size: 11.5), color: textSub, alignment: .left, in: ctx)
            }

            // 底部条
            if style.isLight {
                ctx.setFillColor(FighterHUDTheme.cgColor(0xFFFFFF, alpha: 0.90))
                ctx.fill(CGRect(x: rect.minX, y: rect.maxY - 24, width: rect.width, height: 24))
            } else {
                let botFade = [FighterHUDTheme.cgColor(0x000000, alpha: 0.0), FighterHUDTheme.cgColor(0x000000, alpha: 0.90)] as CFArray
                if let g = CGGradient(colorsSpace: colorSpace, colors: botFade, locations: [0, 1]) {
                    ctx.drawLinearGradient(g, start: CGPoint(x: rect.midX, y: rect.maxY - 30), end: CGPoint(x: rect.midX, y: rect.maxY), options: [])
                }
            }
            if nav.isNavigating {
                drawText(nav.formattedRemainingDistance, at: CGPoint(x: rect.minX + 8, y: rect.maxY - 19), font: FighterHUDTheme.font(.boldDisplay, size: 11.5), color: style.isLight ? FighterHUDTheme.cgColor(0x0E1726) : FighterHUDTheme.hudWhite, alignment: .left, in: ctx)
                drawText(nav.isWeakNetwork ? "雷达" : nav.formattedETA, at: CGPoint(x: rect.maxX - 8, y: rect.maxY - 19), font: FighterHUDTheme.font(.boldDisplay, size: 11.5), color: style.accentColor, alignment: .right, in: ctx)
            } else {
                drawText(state.cyclingRouteMode.title, at: CGPoint(x: rect.minX + 8, y: rect.maxY - 19), font: FighterHUDTheme.font(.semiboldUI, size: 11), color: textSub, alignment: .left, in: ctx)
                drawText("待设导航", at: CGPoint(x: rect.maxX - 8, y: rect.maxY - 19), font: FighterHUDTheme.font(.mediumUI, size: 11), color: FighterHUDTheme.hudLabelGray, alignment: .right, in: ctx)
            }

            // 暗黑主题增加左右纯黑暗角羽化，自然融进车机纯黑底色（去网页边框感）
            if !style.isLight {
                let edgeW: CGFloat = 18
                let leftGrad = [FighterHUDTheme.cgColor(0x000000, alpha: 0.92), FighterHUDTheme.cgColor(0x000000, alpha: 0.0)] as CFArray
                if let lg = CGGradient(colorsSpace: colorSpace, colors: leftGrad, locations: [0, 1]) {
                    ctx.drawLinearGradient(lg, start: CGPoint(x: rect.minX, y: rect.midY), end: CGPoint(x: rect.minX + edgeW, y: rect.midY), options: [])
                    ctx.drawLinearGradient(lg, start: CGPoint(x: rect.maxX, y: rect.midY), end: CGPoint(x: rect.maxX - edgeW, y: rect.midY), options: [])
                }
            }
        }

        ctx.restoreGState()
        // 仅圆形表盘与亮色主题保留边框；暗黑矩形采用无框暗角融合
        if style.isCircular || style.isLight {
            drawMiniMapBorder(clipPath, borderColor: style.borderColor, isCircular: style.isCircular, in: ctx)
        }
    }

    /// 全主题统一左上角高德导航视口（固定在左上角、统一 216×204 分辨率，严格避让九号顶栏与右上悬浮卡）
    func drawHotPlugNavOverlay(state: HUDRenderState, in ctx: CGContext) {
        let rect = FighterHUDTheme.unifiedNavOverlayRect
        let rgb = state.themeStyle.accentRGB
        let accent = CGColor(
            colorSpace: colorSpace,
            components: [CGFloat(rgb.0), CGFloat(rgb.1), CGFloat(rgb.2), 1.0]
        ) ?? FighterHUDTheme.hudCyan

        // 背后先垫纯黑渐变暗角，避免底层表盘线条透出干扰路标阅读
        ctx.saveGState()
        let backdropRect = rect.insetBy(dx: -8, dy: -6)
        ctx.setFillColor(FighterHUDTheme.cgColor(0x000000, alpha: 0.88))
        ctx.addPath(CGPath(roundedRect: backdropRect, cornerWidth: 16, cornerHeight: 16, transform: nil))
        ctx.fillPath()
        ctx.restoreGState()

        drawThemedMiniMapViewport(
            state: state,
            in: rect,
            style: MiniMapStyle(
                accentColor: accent,
                borderColor: FighterHUDTheme.cgColor(0x000000, alpha: 0.0),
                isLight: false,
                isCircular: false,
                cornerRadius: 12
            ),
            in: ctx
        )
    }

    private func drawMiniMapBorder(_ path: CGPath, borderColor: CGColor, isCircular: Bool, in ctx: CGContext) {
        ctx.saveGState()
        ctx.addPath(path)
        ctx.setStrokeColor(borderColor)
        ctx.setLineWidth(isCircular ? 3.2 : 1.3)
        ctx.strokePath()
        ctx.restoreGState()
    }

    private func drawMiniRadar(center: CGPoint, headingRad: CGFloat, accent: CGColor, isLight: Bool, animTime: TimeInterval, in ctx: CGContext) {
        ctx.saveGState()
        let ringColor = accent.copy(alpha: isLight ? 0.24 : 0.22) ?? accent
        ctx.setStrokeColor(ringColor)
        ctx.setLineWidth(1.0)
        for r in [CGFloat(32), CGFloat(64), CGFloat(96)] {
            ctx.strokeEllipse(in: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))
        }
        ctx.saveGState()
        ctx.translateBy(x: center.x, y: center.y)
        ctx.rotate(by: -headingRad)
        ctx.setStrokeColor(accent.copy(alpha: isLight ? 0.16 : 0.14) ?? accent)
        ctx.move(to: CGPoint(x: -110, y: 0)); ctx.addLine(to: CGPoint(x: 110, y: 0))
        ctx.move(to: CGPoint(x: 0, y: -110)); ctx.addLine(to: CGPoint(x: 0, y: 110))
        ctx.strokePath()
        ctx.restoreGState()

        let sway = CGFloat(sin(animTime * 1.4)) * 0.10
        let beamAngle = -CGFloat.pi / 2 + sway
        let wedge = CGMutablePath()
        wedge.move(to: center)
        wedge.addArc(center: center, radius: 56, startAngle: beamAngle - 0.34, endAngle: beamAngle + 0.34, clockwise: false)
        wedge.closeSubpath()
        ctx.addPath(wedge)
        ctx.clip()
        let cols = [accent.copy(alpha: isLight ? 0.22 : 0.28) ?? accent, accent.copy(alpha: 0.0) ?? accent] as CFArray
        if let grad = CGGradient(colorsSpace: colorSpace, colors: cols, locations: [0, 1]) {
            ctx.drawRadialGradient(grad, startCenter: center, startRadius: 4, endCenter: center, endRadius: 56, options: [])
        }
        ctx.restoreGState()
    }

    func formatAccelText(_ state: HUDRenderState) -> String {
        switch state.accelerationUnit {
        case .gForce:
            return String(format: "%+.2f G", state.longitudinalG)
        case .metersPerSecondSquared:
            return String(format: "%+.1f m/s²", state.longitudinalG * 9.80665)
        }
    }

    // =========================================================================
    // MARK: - 1. GT NAV（超跑导航：左侧 3D 金属圆形地图/雷达表盘 + 中置金属红针车速表）
    // =========================================================================

    func drawGTCockpitNavTheme(state: HUDRenderState, in ctx: CGContext) {
        if state.safeAreaMode == .phoneStandalone {
            drawRightStandaloneBMSPod(state: state, in: ctx)
        }

        // 左侧升级为 3D 金属拉丝「圆形导航地图/雷达表盘」（按统一左上角导航窗开关控制）
        if state.shouldShowNavWindow {
            let navBox = FighterHUDTheme.unifiedNavOverlayRect
            let diameter = min(navBox.width, navBox.height)
            let mapRect = CGRect(x: navBox.midX - diameter / 2, y: navBox.midY - diameter / 2, width: diameter, height: diameter)
            drawThemedMiniMapViewport(
                state: state,
                in: mapRect,
                style: MiniMapStyle(
                    accentColor: FighterHUDTheme.hudCyan,
                    borderColor: FighterHUDTheme.cgColor(0x8FA3BA, alpha: 0.85),
                    isLight: false,
                    isCircular: true
                ),
                in: ctx
            )
            // 外圈精工金属双环
            ctx.setStrokeColor(FighterHUDTheme.cgColor(0x364354, alpha: 0.85))
            ctx.setLineWidth(1.5)
            ctx.strokeEllipse(in: mapRect.insetBy(dx: 4, dy: 4))
        }

        // 中置 3D 精工大车速表盘（表内同时融入实时功率弧读数与 G 值）
        drawCentralGTSpeedDial(state: state, includePowerInCenter: true, in: ctx)

        // 左下三行数据区（直接展示实时功率 + 极速/均速 + 里程）
        let power = state.powerWatts
        let isRegen = (power ?? 0) < -20
        drawKeyValuePair(
            label: isRegen ? "动能回收" : "实时功率",
            value: power.map { "\($0)W" } ?? "--W",
            x: 24, y: 280,
            valueColor: isRegen ? FighterHUDTheme.hudEmerald : FighterHUDTheme.hudWhite,
            align: .left, in: ctx
        )
        drawKeyValuePair(label: "极速", value: String(format: "%.0f", state.maxSpeedKmh), x: 216, y: 280, valueColor: FighterHUDTheme.hudAmber, align: .right, in: ctx)
        drawThinDivider(x: 24, y: 326, width: 192, in: ctx)
        drawInlineRow(label: "里程", value: String(format: "%.1f km", state.tripDistanceKm), x: 24, width: 192, y: 336, valueColor: FighterHUDTheme.hudWhite, in: ctx)
        drawThinDivider(x: 24, y: 368, width: 192, in: ctx)
        drawInlineRow(label: "均速", value: String(format: "%.1f km/h", state.avgSpeedKmh), x: 24, width: 192, y: 378, valueColor: FighterHUDTheme.hudSoftWhite, in: ctx)

        drawGTRightAndFooter(state: state, in: ctx)
    }

    // =========================================================================
    // MARK: - 2. PURE GT（纯血超跑双圆表 · 无地图干扰）
    // =========================================================================

    func drawPureGTTheme(state: HUDRenderState, in ctx: CGContext) {
        if state.safeAreaMode == .phoneStandalone {
            drawRightStandaloneBMSPod(state: state, in: ctx)
        }

        // 左侧纯血金属实时功率圆表（零地图，原汁原味双圆表机械美感）
        let powerCenter = CGPoint(x: 118, y: 164)
        let powerRadius: CGFloat = 92
        drawMetallicBezel(center: powerCenter, radius: powerRadius, in: ctx)

        let power = state.powerWatts
        let isRegen = (power ?? 0) < -20
        let powerFrac: CGFloat = power.map {
            isRegen
                ? CGFloat(min(1.0, abs(Double($0)) / max(200, state.maxRegenWatts)))
                : CGFloat(min(1.0, max(0, Double($0)) / max(500, state.maxPowerWatts)))
        } ?? 0

        let pStart: CGFloat = 150 * .pi / 180
        let pSweep: CGFloat = 240 * .pi / 180
        drawDialArc(center: powerCenter, radius: powerRadius - 14, startAngle: pStart, sweep: pSweep, width: 12, color: FighterHUDTheme.cgColor(0x202938), in: ctx)
        drawDialArc(center: powerCenter, radius: powerRadius - 14, startAngle: pStart + pSweep * 0.78, sweep: pSweep * 0.22, width: 12, color: FighterHUDTheme.cgColor(0x8C192D), in: ctx)

        if powerFrac > 0.01 {
            let activeColor = isRegen ? FighterHUDTheme.hudEmerald : (powerFrac > 0.75 ? FighterHUDTheme.hudCrimson : FighterHUDTheme.hudWhite)
            drawDialArc(center: powerCenter, radius: powerRadius - 14, startAngle: pStart, sweep: pSweep * powerFrac, width: 12, color: activeColor, glow: true, in: ctx)
            let needleAngle = pStart + pSweep * powerFrac
            drawDialNeedle(center: powerCenter, innerRadius: powerRadius - 24, outerRadius: powerRadius - 4, angle: needleAngle, color: isRegen ? FighterHUDTheme.hudEmerald : FighterHUDTheme.hudCrimson, width: 3.2, in: ctx)
        }

        drawText(isRegen ? "动能回收" : "实时功率", at: CGPoint(x: powerCenter.x, y: powerCenter.y - 46), font: FighterHUDTheme.font(.semiboldUI, size: 12), color: isRegen ? FighterHUDTheme.hudEmerald : FighterHUDTheme.hudLabelGray, alignment: .center, in: ctx)
        drawText(power.map { "\($0)" } ?? "--", at: CGPoint(x: powerCenter.x, y: powerCenter.y - 24), font: FighterHUDTheme.font(.boldDisplay, size: 34), color: isRegen ? FighterHUDTheme.hudEmerald : FighterHUDTheme.hudWhite, alignment: .center, in: ctx)
        drawText("W", at: CGPoint(x: powerCenter.x, y: powerCenter.y + 18), font: FighterHUDTheme.font(.boldDisplay, size: 13), color: FighterHUDTheme.hudSoftWhite, alignment: .center, in: ctx)
        drawText("MAX \(state.maxPowerWatts.safeRoundedInt(fallback: 3600))W", at: CGPoint(x: powerCenter.x, y: powerCenter.y + 39), font: FighterHUDTheme.font(.mediumUI, size: 10.5), color: FighterHUDTheme.hudLabelGray, alignment: .center, in: ctx)

        drawCentralGTSpeedDial(state: state, includePowerInCenter: false, in: ctx)

        // 左下三行性能数据
        drawKeyValuePair(label: "极速", value: String(format: "%.0f", state.maxSpeedKmh), x: 24, y: 280, valueColor: FighterHUDTheme.hudWhite, align: .left, in: ctx)
        drawKeyValuePair(label: "均速", value: String(format: "%.0f", state.avgSpeedKmh), x: 216, y: 280, valueColor: FighterHUDTheme.hudWhite, align: .right, in: ctx)
        drawThinDivider(x: 24, y: 326, width: 192, in: ctx)
        drawInlineRow(label: "里程", value: String(format: "%.1f km", state.tripDistanceKm), x: 24, width: 192, y: 336, valueColor: FighterHUDTheme.hudWhite, in: ctx)
        drawThinDivider(x: 24, y: 368, width: 192, in: ctx)
        let headingInt = state.normalizedHeadingInt
        drawInlineRow(label: "航向", value: "\(state.compassCardinal) \(headingInt)°", x: 24, width: 192, y: 378, valueColor: FighterHUDTheme.hudSoftWhite, in: ctx)

        drawGTRightAndFooter(state: state, in: ctx)
    }

    private func drawCentralGTSpeedDial(state: HUDRenderState, includePowerInCenter: Bool, in ctx: CGContext) {
        let speedCenter = CGPoint(x: 424, y: 240)
        let speedRadius: CGFloat = 182
        drawMetallicBezel(center: speedCenter, radius: speedRadius, in: ctx)

        let sStart: CGFloat = 135 * .pi / 180
        let sSweep: CGFloat = 270 * .pi / 180
        let speedFrac = CGFloat(min(1.0, max(0, state.speedKmh / Double(state.maxSpeedScale.rawValue))))

        ctx.saveGState()
        let redStart = sStart + sSweep * 0.80
        let redEnd = sStart + sSweep
        let redArc = CGMutablePath()
        redArc.addArc(center: speedCenter, radius: speedRadius - 10, startAngle: redStart, endAngle: redEnd, clockwise: false)
        redArc.addArc(center: speedCenter, radius: speedRadius - 66, startAngle: redEnd, endAngle: redStart, clockwise: true)
        redArc.closeSubpath()
        ctx.addPath(redArc)
        ctx.setFillColor(FighterHUDTheme.cgColor(0xD91A34, alpha: state.isRedline ? 0.62 : 0.42))
        ctx.fillPath()
        ctx.restoreGState()

        let majorCount = 8
        let totalTicks = majorCount * 5
        for i in 0...totalTicks {
            let t = CGFloat(i) / CGFloat(totalTicks)
            let angle = sStart + sSweep * t
            let isMajor = i % 5 == 0
            let outerR = speedRadius - 10
            let innerR = outerR - (isMajor ? 18 : 9)
            ctx.setStrokeColor(t >= 0.80 ? FighterHUDTheme.hudCrimson : (isMajor ? FighterHUDTheme.hudWhite : FighterHUDTheme.cgColor(0x6D7B8F)))
            ctx.setLineWidth(isMajor ? 2.4 : 1.1)
            ctx.move(to: CGPoint(x: speedCenter.x + cos(angle) * innerR, y: speedCenter.y + sin(angle) * innerR))
            ctx.addLine(to: CGPoint(x: speedCenter.x + cos(angle) * outerR, y: speedCenter.y + sin(angle) * outerR))
            ctx.strokePath()

            if isMajor {
                let labelVal = Int((Double(state.maxSpeedScale.rawValue) * Double(t)).rounded())
                let textR = speedRadius - 42
                drawText("\(labelVal)", at: CGPoint(x: speedCenter.x + cos(angle) * textR, y: speedCenter.y + sin(angle) * textR - 10), font: FighterHUDTheme.font(.boldItalicUI, size: 17), color: FighterHUDTheme.hudSoftWhite, alignment: .center, in: ctx)
            }
        }

        ctx.setStrokeColor(FighterHUDTheme.cgColor(0x4C5A6E, alpha: 0.7))
        ctx.setLineWidth(2.0)
        ctx.strokeEllipse(in: CGRect(x: speedCenter.x - 94, y: speedCenter.y - 94, width: 188, height: 188))

        // 若是 GT NAV 模式，在内圈左下绘制精致功率填充微弧
        if includePowerInCenter, let p = state.powerWatts {
            let isRegen = p < -20
            let frac = CGFloat(min(1.0, abs(Double(p)) / max(500, isRegen ? state.maxRegenWatts : state.maxPowerWatts)))
            let arcCol = isRegen ? FighterHUDTheme.hudEmerald : (frac > 0.72 ? FighterHUDTheme.hudCrimson : FighterHUDTheme.hudCyan)
            drawDialArc(center: speedCenter, radius: 94, startAngle: 145 * .pi / 180, sweep: (250 * .pi / 180) * frac, width: 4.5, color: arcCol, glow: true, in: ctx)
        }

        let speedAngle = sStart + sSweep * speedFrac
        drawDialNeedle(center: speedCenter, innerRadius: 94, outerRadius: speedRadius - 8, angle: speedAngle, color: FighterHUDTheme.hudCrimson, width: 4.0, in: ctx)

        drawText(includePowerInCenter ? "GT NAV" : "PURE GT", at: CGPoint(x: speedCenter.x, y: speedCenter.y - 68), font: FighterHUDTheme.font(.boldItalicUI, size: 12), color: FighterHUDTheme.hudCrimson, alignment: .center, in: ctx)
        drawText("km/h", at: CGPoint(x: speedCenter.x, y: speedCenter.y - 50), font: FighterHUDTheme.font(.semiboldUI, size: 12), color: FighterHUDTheme.hudSubtext, alignment: .center, in: ctx)

        drawText("\(max(0, state.speedKmh.safeRoundedInt()))", at: CGPoint(x: speedCenter.x, y: speedCenter.y - 38), font: FighterHUDTheme.font(.heavyItalicDisplay, size: 84), color: state.isRedline ? FighterHUDTheme.hudRedlineWhite : FighterHUDTheme.hudWhite, alignment: .center, in: ctx)

        let gColor = state.longitudinalG < -0.05 ? FighterHUDTheme.hudCrimson : (state.longitudinalG > 0.05 ? FighterHUDTheme.hudCyan : FighterHUDTheme.hudAmber)
        drawText(formatAccelText(state), at: CGPoint(x: speedCenter.x, y: speedCenter.y + 56), font: FighterHUDTheme.font(.boldDisplay, size: 13.5), color: gColor, alignment: .center, in: ctx)
    }

    private func drawGTRightAndFooter(state: HUDRenderState, in ctx: CGContext) {
        let rightX: CGFloat = 632
        let rightW: CGFloat = 192
        drawKeyValuePair(label: "车电", value: state.socPercent.map { "\($0)%" } ?? "--%", x: rightX, y: 280, valueColor: FighterHUDTheme.hudEmerald, align: .left, in: ctx)
        drawKeyValuePair(label: "电压", value: state.voltageVolts.map { String(format: "%.1fV", $0) } ?? "--V", x: rightX + rightW, y: 280, valueColor: FighterHUDTheme.hudSoftWhite, align: .right, in: ctx)
        drawThinDivider(x: rightX, y: 326, width: rightW, in: ctx)
        drawInlineRow(label: "续航", value: state.estimatedRangeKm.map { String(format: "%.1f km", $0) } ?? "-- km", x: rightX, width: rightW, y: 336, valueColor: FighterHUDTheme.hudHotPower, in: ctx)
        drawThinDivider(x: rightX, y: 368, width: rightW, in: ctx)
        drawInlineRow(label: "峰值", value: "\(state.peakPowerWatts) W", x: rightX, width: rightW, y: 378, valueColor: FighterHUDTheme.hudCrimson, in: ctx)

        ctx.setFillColor(FighterHUDTheme.cgColor(0x0D131E))
        ctx.fill(CGRect(x: 0, y: 434, width: 848, height: 46))
        ctx.setFillColor(FighterHUDTheme.cgColor(0x52647C, alpha: 0.6))
        ctx.fill(CGRect(x: 0, y: 434, width: 848, height: 1.5))

        ctx.setFillColor(state.bmsConnected ? FighterHUDTheme.hudCrimson : FighterHUDTheme.hudAmber)
        ctx.fillEllipse(in: CGRect(x: 24, y: 453, width: 8, height: 8))
        drawText("\(state.sourceBadge.rawValue)遥测", at: CGPoint(x: 40, y: 448), font: FighterHUDTheme.font(.semiboldUI, size: 13), color: FighterHUDTheme.hudSoftWhite, alignment: .left, in: ctx)
        drawText(Self.formatHHMM(state.timestamp), at: CGPoint(x: 286, y: 444), font: FighterHUDTheme.font(.boldDisplay, size: 21), color: FighterHUDTheme.hudWhite, alignment: .center, in: ctx)
        drawInlineGBar(g: state.longitudinalG, centerX: 528, centerY: 456, halfWidth: 74, in: ctx)
        drawText("量程 \(state.maxSpeedScale.rawValue) km/h", at: CGPoint(x: 824, y: 448), font: FighterHUDTheme.font(.semiboldUI, size: 13), color: FighterHUDTheme.hudSubtext, alignment: .right, in: ctx)
    }

    // =========================================================================
    // MARK: - 3. BMW M-SPORT NAV（左侧 M 蓝框小地图 + 巨幅速度 + 折线爬坡功率带）
    // =========================================================================

    func drawBMWMSportTheme(state: HUDRenderState, in ctx: CGContext) {
        if state.safeAreaMode == .phoneStandalone {
            drawRightStandaloneBMSPod(state: state, in: ctx)
        }

        // 顶部 M 三色斜标 + 时间 + 里程
        let mColors = [FighterHUDTheme.cgColor(0x00AEEF), FighterHUDTheme.cgColor(0x1E4AD8), FighterHUDTheme.cgColor(0xE61E3C)]
        for (idx, col) in mColors.enumerated() {
            let x0 = CGFloat(24 + idx * 13)
            let p = CGMutablePath()
            p.move(to: CGPoint(x: x0 + 7, y: 52))
            p.addLine(to: CGPoint(x: x0 + 16, y: 52))
            p.addLine(to: CGPoint(x: x0 + 9, y: 74))
            p.addLine(to: CGPoint(x: x0, y: 74))
            p.closeSubpath()
            ctx.addPath(p)
            ctx.setFillColor(col)
            ctx.fillPath()
        }
        drawText(Self.formatHHMM(state.timestamp), at: CGPoint(x: 76, y: 52), font: FighterHUDTheme.font(.boldDisplay, size: 20), color: FighterHUDTheme.hudWhite, alignment: .left, in: ctx)
        drawText("M-SPORT NAV", at: CGPoint(x: 342, y: 56), font: FighterHUDTheme.font(.boldItalicUI, size: 13), color: FighterHUDTheme.cgColor(0x00AEEF), alignment: .center, in: ctx)
        drawText(String(format: "里程 %.1f km", state.tripDistanceKm), at: CGPoint(x: 602, y: 54), font: FighterHUDTheme.font(.boldDisplay, size: 16), color: FighterHUDTheme.hudSoftWhite, alignment: .right, in: ctx)

        ctx.setFillColor(FighterHUDTheme.cgColor(0x1E7AE8, alpha: 0.7))
        ctx.fill(CGRect(x: 24, y: 80, width: 578, height: 1.5))

        // 左侧统一左上角高德导航小地图窗
        if state.shouldShowNavWindow {
            drawThemedMiniMapViewport(
                state: state,
                in: FighterHUDTheme.unifiedNavOverlayRect,
                style: MiniMapStyle(
                    accentColor: FighterHUDTheme.cgColor(0x00AEEF),
                    borderColor: FighterHUDTheme.cgColor(0x1E6AE8, alpha: 0.72),
                    cornerRadius: 12
                ),
                in: ctx
            )
        }

        // 中部巨幅斜体速度（x: 234...440）
        let speedColor = state.isRedline ? FighterHUDTheme.hudCrimson : FighterHUDTheme.hudWhite
        drawText("\(max(0, state.speedKmh.safeRoundedInt()))", at: CGPoint(x: 332, y: 96), font: FighterHUDTheme.font(.heavyItalicDisplay, size: 122), color: speedColor, alignment: .center, in: ctx)
        drawText("KM/H", at: CGPoint(x: 332, y: 224), font: FighterHUDTheme.font(.boldItalicUI, size: 14), color: FighterHUDTheme.hudSubtext, alignment: .center, in: ctx)

        // 速度右侧：功率 + 峰值 + 独立加速度（x: 444...602）
        let power = state.powerWatts
        let isRegen = (power ?? 0) < -20
        drawText(isRegen ? "动能回收" : "实时功率", at: CGPoint(x: 602, y: 98), font: FighterHUDTheme.font(.semiboldUI, size: 12), color: FighterHUDTheme.hudLabelGray, alignment: .right, in: ctx)
        drawText(power.map { "\($0) W" } ?? "-- W", at: CGPoint(x: 602, y: 116), font: FighterHUDTheme.font(.heavyItalicDisplay, size: 30), color: isRegen ? FighterHUDTheme.hudEmerald : FighterHUDTheme.hudWhite, alignment: .right, in: ctx)

        drawText("本次峰值", at: CGPoint(x: 602, y: 158), font: FighterHUDTheme.font(.semiboldUI, size: 11.5), color: FighterHUDTheme.hudLabelGray, alignment: .right, in: ctx)
        drawText("\(state.peakPowerWatts) W", at: CGPoint(x: 602, y: 174), font: FighterHUDTheme.font(.boldItalicUI, size: 21), color: FighterHUDTheme.hudAmber, alignment: .right, in: ctx)

        drawText("加速度", at: CGPoint(x: 602, y: 210), font: FighterHUDTheme.font(.semiboldUI, size: 11.5), color: FighterHUDTheme.hudLabelGray, alignment: .right, in: ctx)
        drawText(formatAccelText(state), at: CGPoint(x: 602, y: 226), font: FighterHUDTheme.font(.boldDisplay, size: 17), color: state.longitudinalG < -0.06 ? FighterHUDTheme.hudCrimson : FighterHUDTheme.cgColor(0x00AEEF), alignment: .right, in: ctx)

        // 左下极速琥珀斜切胶囊
        let maxCap = CGMutablePath()
        maxCap.move(to: CGPoint(x: 24, y: 298))
        maxCap.addLine(to: CGPoint(x: 256, y: 298))
        maxCap.addLine(to: CGPoint(x: 272, y: 326))
        maxCap.addLine(to: CGPoint(x: 24, y: 326))
        maxCap.closeSubpath()
        ctx.addPath(maxCap)
        ctx.setFillColor(FighterHUDTheme.hudAmber)
        ctx.fillPath()
        drawText(String(format: "极速 %.1f · 均速 %.1f", state.maxSpeedKmh, state.avgSpeedKmh), at: CGPoint(x: 34, y: 304), font: FighterHUDTheme.font(.boldDisplay, size: 14), color: FighterHUDTheme.pureBlack, alignment: .left, in: ctx)

        // 标志性 BMW 折线爬坡式功率推进带
        drawBMWRampPowerBar(state: state, in: ctx)

        // 右下车电方框
        let socBox = CGRect(x: 742, y: 348, width: 82, height: 64)
        ctx.addPath(CGPath(roundedRect: socBox, cornerWidth: 8, cornerHeight: 8, transform: nil))
        ctx.setStrokeColor(FighterHUDTheme.hudWhite)
        ctx.setLineWidth(2.0)
        ctx.strokePath()
        drawText("车电", at: CGPoint(x: 732, y: 372), font: FighterHUDTheme.font(.semiboldUI, size: 13), color: FighterHUDTheme.hudLabelGray, alignment: .right, in: ctx)
        drawText(state.socPercent.map { "\($0)" } ?? "--", at: CGPoint(x: socBox.midX, y: socBox.minY + 8), font: FighterHUDTheme.font(.boldDisplay, size: 28), color: FighterHUDTheme.hudWhite, alignment: .center, in: ctx)
        drawText("%", at: CGPoint(x: socBox.midX, y: socBox.minY + 42), font: FighterHUDTheme.font(.semiboldUI, size: 12), color: FighterHUDTheme.hudSubtext, alignment: .center, in: ctx)

        ctx.setFillColor(FighterHUDTheme.cgColor(0x00AEEF, alpha: 0.45))
        ctx.fill(CGRect(x: 24, y: 432, width: 800, height: 1.5))
        ctx.setFillColor(state.bmsConnected ? FighterHUDTheme.hudCyan : FighterHUDTheme.hudAmber)
        ctx.fillEllipse(in: CGRect(x: 24, y: 451, width: 8, height: 8))
        drawText(state.sourceBadge.rawValue, at: CGPoint(x: 38, y: 446), font: FighterHUDTheme.font(.semiboldUI, size: 13), color: FighterHUDTheme.hudSoftWhite, alignment: .left, in: ctx)
        drawText("续航  \(state.estimatedRangeKm.map { String(format: "%.0f km", $0) } ?? "-- km")", at: CGPoint(x: 240, y: 444), font: FighterHUDTheme.font(.boldDisplay, size: 15), color: FighterHUDTheme.hudWhite, alignment: .left, in: ctx)
        drawText("电压  \(state.voltageVolts.map { String(format: "%.1fV", $0) } ?? "--V")", at: CGPoint(x: 420, y: 444), font: FighterHUDTheme.font(.boldDisplay, size: 15), color: FighterHUDTheme.hudSoftWhite, alignment: .left, in: ctx)
        drawInlineGBar(g: state.longitudinalG, centerX: 678, centerY: 454, halfWidth: 62, in: ctx)
        drawText(state.compassCardinal, at: CGPoint(x: 824, y: 444), font: FighterHUDTheme.font(.boldDisplay, size: 15), color: FighterHUDTheme.hudWhite, alignment: .right, in: ctx)
    }

    private func drawBMWRampPowerBar(state: HUDRenderState, in ctx: CGContext) {
        let power = state.powerWatts ?? 0
        let isRegen = power < -20
        let frac = isRegen ? 0.0 : min(1.0, max(0.0, Double(power) / max(500.0, state.maxPowerWatts)))
        let regenFrac = isRegen ? min(1.0, abs(Double(power)) / max(200.0, state.maxRegenWatts)) : 0.0

        let regenPath = CGMutablePath()
        regenPath.move(to: CGPoint(x: 24, y: 348))
        regenPath.addLine(to: CGPoint(x: 56, y: 348))
        regenPath.addLine(to: CGPoint(x: 72, y: 404))
        regenPath.addLine(to: CGPoint(x: 40, y: 404))
        regenPath.closeSubpath()
        ctx.addPath(regenPath)
        ctx.setFillColor(regenFrac > 0.05 ? FighterHUDTheme.hudEmerald : FighterHUDTheme.cgColor(0x202733))
        ctx.fillPath()
        drawText("回收", at: CGPoint(x: 48, y: 410), font: FighterHUDTheme.font(.semiboldUI, size: 11), color: regenFrac > 0.05 ? FighterHUDTheme.hudEmerald : FighterHUDTheme.hudLabelGray, alignment: .center, in: ctx)

        func rampEdge(t: CGFloat) -> (top: CGPoint, bottom: CGPoint) {
            let x = 74 + t * 748
            if t <= 0.36 {
                return (CGPoint(x: x, y: 348), CGPoint(x: x + 16, y: 404))
            } else if t <= 0.54 {
                let k = (t - 0.36) / 0.18
                return (CGPoint(x: x, y: 348 - k * 72), CGPoint(x: x + 16, y: 404 - k * 90))
            } else {
                return (CGPoint(x: x, y: 276), CGPoint(x: x + 16, y: 314))
            }
        }

        let segs = 36
        for i in 0..<segs {
            let t0 = CGFloat(i) / CGFloat(segs)
            let t1 = min(1.0, CGFloat(i + 1) / CGFloat(segs) + 0.004)
            let e0 = rampEdge(t: t0)
            let e1 = rampEdge(t: t1)
            let quad = CGMutablePath()
            quad.move(to: e0.top); quad.addLine(to: e1.top); quad.addLine(to: e1.bottom); quad.addLine(to: e0.bottom); quad.closeSubpath()
            let isLit = Double(t0) < frac
            let isRed = t0 >= 0.80
            let fill: CGColor
            if isLit {
                fill = isRed ? FighterHUDTheme.hudCrimson : (t0 >= 0.55 ? FighterHUDTheme.hudOrange : FighterHUDTheme.hudAmber)
            } else {
                fill = isRed ? FighterHUDTheme.cgColor(0x521521) : FighterHUDTheme.cgColor(0x232934)
            }
            ctx.addPath(quad)
            ctx.setFillColor(fill)
            ctx.fillPath()
        }
        ctx.setFillColor(FighterHUDTheme.hudCrimson)
        ctx.fill(CGRect(x: 688, y: 271, width: 134, height: 3.5))
    }

    // =========================================================================
    // MARK: - 4. DUCATI TRACK EVO（顶置 22 格 LED 功率灯 + 左侧碳纤赛道小地图）
    // =========================================================================

    func drawDucatiTrackTheme(state: HUDRenderState, in ctx: CGContext) {
        if state.safeAreaMode == .phoneStandalone {
            drawRightStandaloneBMSPod(state: state, in: ctx)
        }

        // 碳纤斜纹底纹
        ctx.saveGState()
        ctx.setStrokeColor(FighterHUDTheme.cgColor(0x131A26, alpha: 0.65))
        ctx.setLineWidth(1.0)
        for x in stride(from: -480, to: 900, by: 22) {
            ctx.move(to: CGPoint(x: CGFloat(x), y: 48))
            ctx.addLine(to: CGPoint(x: CGFloat(x + 420), y: 468))
        }
        ctx.strokePath()
        ctx.restoreGState()

        // 顶部 MotoGP 22 格 LED 功率灯带
        drawMotoGPLedPowerStrip(state: state, x: 24, y: 54, width: 578, in: ctx)

        // 左侧统一左上角杜卡迪橙红赛道小地图窗
        if state.shouldShowNavWindow {
            drawThemedMiniMapViewport(
                state: state,
                in: FighterHUDTheme.unifiedNavOverlayRect,
                style: MiniMapStyle(
                    accentColor: FighterHUDTheme.hudOrange,
                    borderColor: FighterHUDTheme.cgColor(0xFF4524, alpha: 0.60),
                    cornerRadius: 12
                ),
                in: ctx
            )
        }

        // 左下紧凑赛道 G-Force 遥测卡（y: 302...418）
        let gCard = CGRect(x: 24, y: 302, width: 206, height: 116)
        ctx.addPath(CGPath(roundedRect: gCard, cornerWidth: 12, cornerHeight: 12, transform: nil))
        ctx.setFillColor(FighterHUDTheme.cgColor(0x090F1A, alpha: 0.94))
        ctx.fillPath()
        ctx.addPath(CGPath(roundedRect: gCard, cornerWidth: 12, cornerHeight: 12, transform: nil))
        ctx.setStrokeColor(FighterHUDTheme.cgColor(0xFF4524, alpha: 0.35))
        ctx.setLineWidth(1.2)
        ctx.strokePath()

        drawText("G-FORCE", at: CGPoint(x: 36, y: 312), font: FighterHUDTheme.font(.boldDisplay, size: 11), color: FighterHUDTheme.hudLabelGray, alignment: .left, in: ctx)
        drawText(formatAccelText(state), at: CGPoint(x: 218, y: 309), font: FighterHUDTheme.font(.boldItalicUI, size: 16), color: state.longitudinalG < -0.05 ? FighterHUDTheme.hudCrimson : FighterHUDTheme.hudCyan, alignment: .right, in: ctx)
        drawInlineGBar(g: state.longitudinalG, centerX: 127, centerY: 340, halfWidth: 88, in: ctx)
        drawInlineRow(label: "极速", value: String(format: "%.1f km/h", state.maxSpeedKmh), x: 36, width: 182, y: 356, valueColor: FighterHUDTheme.hudAmber, in: ctx)
        drawInlineRow(label: "里程", value: String(format: "%.1f km", state.tripDistanceKm), x: 36, width: 182, y: 384, valueColor: FighterHUDTheme.hudWhite, in: ctx)

        // 中央巨幅赛道车速 + MOTOR OUTPUT 功率卡
        let centerX: CGFloat = 426
        drawText("\(max(0, state.speedKmh.safeRoundedInt()))", at: CGPoint(x: centerX, y: 114), font: FighterHUDTheme.font(.heavyItalicDisplay, size: 144), color: state.isRedline ? FighterHUDTheme.hudCrimson : FighterHUDTheme.hudWhite, alignment: .center, in: ctx)
        drawText("KM/H", at: CGPoint(x: centerX, y: 264), font: FighterHUDTheme.font(.boldItalicUI, size: 15), color: FighterHUDTheme.hudSubtext, alignment: .center, in: ctx)

        let power = state.powerWatts
        let isRegen = (power ?? 0) < -20
        let pCard = CGRect(x: 268, y: 302, width: 316, height: 116)
        ctx.addPath(CGPath(roundedRect: pCard, cornerWidth: 14, cornerHeight: 14, transform: nil))
        ctx.setFillColor(FighterHUDTheme.cgColor(0x0D1422, alpha: 0.94))
        ctx.fillPath()
        ctx.addPath(CGPath(roundedRect: pCard, cornerWidth: 14, cornerHeight: 14, transform: nil))
        let barBase = isRegen ? FighterHUDTheme.hudEmerald : FighterHUDTheme.hudOrange
        ctx.setStrokeColor(barBase.copy(alpha: 0.55) ?? barBase)
        ctx.setLineWidth(1.5)
        ctx.strokePath()

        drawText(isRegen ? "REGEN POWER" : "MOTOR OUTPUT", at: CGPoint(x: centerX, y: 312), font: FighterHUDTheme.font(.boldDisplay, size: 11.5), color: isRegen ? FighterHUDTheme.hudEmerald : FighterHUDTheme.hudOrange, alignment: .center, in: ctx)
        drawText(power.map { "\($0) W" } ?? "-- W", at: CGPoint(x: centerX, y: 332), font: FighterHUDTheme.font(.heavyItalicDisplay, size: 46), color: isRegen ? FighterHUDTheme.hudEmerald : FighterHUDTheme.hudWhite, alignment: .center, in: ctx)
        drawText("PEAK \(state.peakPowerWatts) W", at: CGPoint(x: centerX, y: 390), font: FighterHUDTheme.font(.boldDisplay, size: 13), color: FighterHUDTheme.hudAmber, alignment: .center, in: ctx)

        // 右下电池碳纤舱
        let rCard = CGRect(x: 624, y: 280, width: 200, height: 138)
        ctx.addPath(CGPath(roundedRect: rCard, cornerWidth: 12, cornerHeight: 12, transform: nil))
        ctx.setFillColor(FighterHUDTheme.cgColor(0x090F1A, alpha: 0.92))
        ctx.fillPath()
        ctx.addPath(CGPath(roundedRect: rCard, cornerWidth: 12, cornerHeight: 12, transform: nil))
        ctx.setStrokeColor(FighterHUDTheme.cgColor(0x18E88A, alpha: 0.35))
        ctx.setLineWidth(1.2)
        ctx.strokePath()

        drawText("BATTERY", at: CGPoint(x: 638, y: 292), font: FighterHUDTheme.font(.boldDisplay, size: 11), color: FighterHUDTheme.hudLabelGray, alignment: .left, in: ctx)
        drawText(state.socPercent.map { "\($0)%" } ?? "--%", at: CGPoint(x: 810, y: 286), font: FighterHUDTheme.font(.boldDisplay, size: 28), color: FighterHUDTheme.hudEmerald, alignment: .right, in: ctx)
        drawInlineRow(label: "续航", value: state.estimatedRangeKm.map { String(format: "%.1f km", $0) } ?? "-- km", x: 638, width: 172, y: 330, valueColor: FighterHUDTheme.hudWhite, in: ctx)
        drawInlineRow(label: "总压", value: state.voltageVolts.map { String(format: "%.1f V", $0) } ?? "-- V", x: 638, width: 172, y: 358, valueColor: FighterHUDTheme.hudSoftWhite, in: ctx)
        drawInlineRow(label: "MOS", value: state.mosTemperatureC.map { String(format: "%.0f°C", $0) } ?? "--°C", x: 638, width: 172, y: 386, valueColor: FighterHUDTheme.hudAmber, in: ctx)

        ctx.setFillColor(FighterHUDTheme.hudCrimson)
        ctx.fill(CGRect(x: 24, y: 440, width: 6, height: 22))
        drawText("\(state.sourceBadge.rawValue) · 均速 \(String(format: "%.1f", state.avgSpeedKmh)) · \(state.compassCardinal) \(state.normalizedHeadingInt)°", at: CGPoint(x: 40, y: 443), font: FighterHUDTheme.font(.boldDisplay, size: 13.5), color: FighterHUDTheme.hudSoftWhite, alignment: .left, in: ctx)
        drawText(Self.formatHHMM(state.timestamp), at: CGPoint(x: 824, y: 440), font: FighterHUDTheme.font(.boldDisplay, size: 20), color: FighterHUDTheme.hudWhite, alignment: .right, in: ctx)
    }

    private func drawMotoGPLedPowerStrip(state: HUDRenderState, x: CGFloat, y: CGFloat, width: CGFloat, in ctx: CGContext) {
        let power = state.powerWatts
        let isRegen = (power ?? 0) < -20
        let pFrac: Double = power.map {
            isRegen ? min(1, abs(Double($0)) / max(200, state.maxRegenWatts))
                    : min(1, max(0, Double($0)) / max(500, state.maxPowerWatts))
        } ?? 0
        let blocks = 22
        let gap: CGFloat = 4
        let blockW = (width - CGFloat(blocks - 1) * gap) / CGFloat(blocks)

        for i in 0..<blocks {
            let t = Double(i + 1) / Double(blocks)
            let bx = x + CGFloat(i) * (blockW + gap)
            let bh: CGFloat = 16 + CGFloat(i) * 0.45
            let by = y + 28 - bh
            let rect = CGRect(x: bx, y: by, width: blockW, height: bh)
            let isLit = t <= pFrac + 0.02
            let color: CGColor
            if isLit {
                if isRegen { color = FighterHUDTheme.hudEmerald }
                else if t >= 0.82 { color = FighterHUDTheme.hudCrimson }
                else if t >= 0.58 { color = FighterHUDTheme.hudOrange }
                else if t >= 0.35 { color = FighterHUDTheme.hudAmber }
                else { color = FighterHUDTheme.hudEmerald }
            } else {
                color = t >= 0.82 ? FighterHUDTheme.cgColor(0x3D141F) : FighterHUDTheme.cgColor(0x1C2330)
            }
            if isLit {
                let haloRect = rect.insetBy(dx: -1.2, dy: -1.2)
                ctx.addPath(CGPath(roundedRect: haloRect, cornerWidth: 3.5, cornerHeight: 3.5, transform: nil))
                ctx.setFillColor(color.copy(alpha: 0.28) ?? color)
                ctx.fillPath()
            }
            ctx.addPath(CGPath(roundedRect: rect, cornerWidth: 2.5, cornerHeight: 2.5, transform: nil))
            ctx.setFillColor(color)
            ctx.fillPath()
        }
    }

    // =========================================================================
    // MARK: - 5. KINETIK NAV（左侧红白机能框小地图 + 240° 开放功率弧环）
    // =========================================================================

    func drawKinetikRedTheme(state: HUDRenderState, in ctx: CGContext) {
        if state.safeAreaMode == .phoneStandalone {
            drawRightStandaloneBMSPod(state: state, in: ctx)
        }

        let frame = CGMutablePath()
        frame.move(to: CGPoint(x: 24, y: 52))
        frame.addLine(to: CGPoint(x: 598, y: 52))
        frame.addLine(to: CGPoint(x: 610, y: 64))
        frame.addLine(to: CGPoint(x: 610, y: 278))
        frame.addLine(to: CGPoint(x: 824, y: 278))
        frame.addLine(to: CGPoint(x: 834, y: 288))
        frame.addLine(to: CGPoint(x: 834, y: 458))
        frame.addLine(to: CGPoint(x: 824, y: 468))
        frame.addLine(to: CGPoint(x: 24, y: 468))
        frame.addLine(to: CGPoint(x: 14, y: 458))
        frame.addLine(to: CGPoint(x: 14, y: 62))
        frame.closeSubpath()

        ctx.saveGState()
        ctx.addPath(frame)
        ctx.clip()
        ctx.setFillColor(FighterHUDTheme.cgColor(0x07080C))
        ctx.fill(CGRect(x: 14, y: 52, width: 820, height: 416))

        ctx.setStrokeColor(FighterHUDTheme.cgColor(0x181C26, alpha: 0.7))
        ctx.setLineWidth(0.8)
        for x in stride(from: 24, to: 834, by: 28) {
            ctx.move(to: CGPoint(x: CGFloat(x), y: 52)); ctx.addLine(to: CGPoint(x: CGFloat(x), y: 468))
        }
        for y in stride(from: 52, to: 468, by: 28) {
            ctx.move(to: CGPoint(x: 14, y: CGFloat(y))); ctx.addLine(to: CGPoint(x: 834, y: CGFloat(y)))
        }
        ctx.strokePath()
        ctx.restoreGState()

        ctx.addPath(frame)
        ctx.setStrokeColor(FighterHUDTheme.cgColor(0x3B4252, alpha: 0.8))
        ctx.setLineWidth(1.5)
        ctx.strokePath()

        ctx.setFillColor(state.bmsConnected ? FighterHUDTheme.hudWhite : FighterHUDTheme.hudAmber)
        ctx.fillEllipse(in: CGRect(x: 36, y: 68, width: 8, height: 8))
        drawText(state.sourceBadge.rawValue, at: CGPoint(x: 50, y: 64), font: FighterHUDTheme.font(.boldDisplay, size: 12), color: FighterHUDTheme.hudSoftWhite, alignment: .left, in: ctx)
        drawText("K I N E T I K •", at: CGPoint(x: 428, y: 64), font: FighterHUDTheme.font(.boldDisplay, size: 14), color: FighterHUDTheme.hudCrimson, alignment: .center, in: ctx)

        // 左侧统一左上角红白机能框小地图
        if state.shouldShowNavWindow {
            drawThemedMiniMapViewport(
                state: state,
                in: FighterHUDTheme.unifiedNavOverlayRect,
                style: MiniMapStyle(
                    accentColor: FighterHUDTheme.hudCrimson,
                    borderColor: FighterHUDTheme.cgColor(0xFF2452, alpha: 0.65),
                    cornerRadius: 10
                ),
                in: ctx
            )
        }

        // 左下极速/里程精简数据
        drawInlineRow(label: "极速 / 均速", value: String(format: "%.0f / %.0f", state.maxSpeedKmh, state.avgSpeedKmh), x: 36, width: 202, y: 298, valueColor: FighterHUDTheme.hudWhite, in: ctx)
        drawInlineRow(label: "里程 / 电压", value: String(format: "%.1fkm · %@", state.tripDistanceKm, state.voltageVolts.map { String(format: "%.1fV", $0) } ?? "--V"), x: 36, width: 202, y: 326, valueColor: FighterHUDTheme.hudSoftWhite, in: ctx)

        // 中右 240° 开放大功率弧环（center 432, 222, r = 122）
        let arcCenter = CGPoint(x: 432, y: 222)
        let arcR: CGFloat = 122
        let pStart: CGFloat = 180 * .pi / 180
        let pSweep: CGFloat = 215 * .pi / 180
        let regenStart: CGFloat = 180 * .pi / 180
        let regenSweep: CGFloat = -38 * .pi / 180

        drawDialArc(center: arcCenter, radius: arcR, startAngle: pStart, sweep: pSweep, width: 14, color: FighterHUDTheme.cgColor(0x232630), in: ctx)
        drawDialArc(center: arcCenter, radius: arcR, startAngle: regenStart + regenSweep, sweep: abs(regenSweep), width: 14, color: FighterHUDTheme.cgColor(0x112B22), in: ctx)

        let power = state.powerWatts
        let isRegen = (power ?? 0) < -20
        let pFrac = power.map { isRegen ? 0.0 : min(1.0, max(0.0, Double($0) / max(500, state.maxPowerWatts))) } ?? 0
        let rFrac = power.map { isRegen ? min(1.0, abs(Double($0)) / max(200, state.maxRegenWatts)) : 0.0 } ?? 0

        if pFrac > 0.01 {
            drawDialArc(center: arcCenter, radius: arcR, startAngle: pStart, sweep: pSweep * CGFloat(pFrac), width: 14, color: pFrac > 0.72 ? FighterHUDTheme.hudCrimson : FighterHUDTheme.hudWhite, glow: true, in: ctx)
        }
        if rFrac > 0.02 {
            let sweep = abs(regenSweep) * CGFloat(rFrac)
            drawDialArc(center: arcCenter, radius: arcR, startAngle: regenStart - sweep, sweep: sweep, width: 14, color: FighterHUDTheme.hudEmerald, glow: true, in: ctx)
        }

        drawText("\(max(0, state.speedKmh.safeRoundedInt()))", at: CGPoint(x: arcCenter.x, y: 150), font: FighterHUDTheme.font(.boldDisplay, size: 92), color: state.isRedline ? FighterHUDTheme.hudCrimson : FighterHUDTheme.hudWhite, alignment: .center, in: ctx)
        drawText("km/h  ·  \(formatAccelText(state))", at: CGPoint(x: arcCenter.x, y: 252), font: FighterHUDTheme.font(.boldDisplay, size: 13), color: state.longitudinalG < -0.05 ? FighterHUDTheme.hudCrimson : FighterHUDTheme.hudSubtext, alignment: .center, in: ctx)
        drawText(power.map { "\($0) W" } ?? "-- W", at: CGPoint(x: arcCenter.x, y: 278), font: FighterHUDTheme.font(.boldDisplay, size: 28), color: isRegen ? FighterHUDTheme.hudEmerald : FighterHUDTheme.hudWhite, alignment: .center, in: ctx)
        drawText(isRegen ? "动能回收" : "实时功率", at: CGPoint(x: arcCenter.x, y: 312), font: FighterHUDTheme.font(.mediumUI, size: 11.5), color: FighterHUDTheme.hudLabelGray, alignment: .center, in: ctx)

        // 底部双全宽能量条
        let barW: CGFloat = 544
        drawInlineRow(label: "车电", value: state.socPercent.map { "\($0)%" } ?? "--%", x: 36, width: barW, y: 366, valueColor: FighterHUDTheme.hudWhite, in: ctx)
        ctx.setFillColor(FighterHUDTheme.cgColor(0x232732))
        ctx.fill(CGRect(x: 36, y: 392, width: barW, height: 7))
        ctx.setFillColor(FighterHUDTheme.hudWhite)
        ctx.fill(CGRect(x: 36, y: 392, width: barW * CGFloat(max(0, min(100, state.socPercent ?? 0))) / 100.0, height: 7))

        drawInlineRow(label: "续航", value: state.estimatedRangeKm.map { String(format: "%.1f km", $0) } ?? "-- km", x: 36, width: barW, y: 414, valueColor: FighterHUDTheme.hudCrimson, in: ctx)
        ctx.setFillColor(FighterHUDTheme.cgColor(0x232732))
        ctx.fill(CGRect(x: 36, y: 440, width: barW, height: 7))
        ctx.setFillColor(FighterHUDTheme.hudCrimson)
        ctx.fill(CGRect(x: 36, y: 440, width: barW * CGFloat(min(1.0, max(0.0, (state.estimatedRangeKm ?? 0) / 80.0))), height: 7))

        // 右下信息舱
        ctx.setStrokeColor(FighterHUDTheme.cgColor(0x2F3545))
        ctx.setLineWidth(1.2)
        ctx.move(to: CGPoint(x: 610, y: 280)); ctx.addLine(to: CGPoint(x: 610, y: 466)); ctx.strokePath()
        drawText(Self.formatHHMM(state.timestamp), at: CGPoint(x: 628, y: 294), font: FighterHUDTheme.font(.boldDisplay, size: 36), color: FighterHUDTheme.hudWhite, alignment: .left, in: ctx)
        drawText("当前时间", at: CGPoint(x: 628, y: 336), font: FighterHUDTheme.font(.mediumUI, size: 11.5), color: FighterHUDTheme.hudLabelGray, alignment: .left, in: ctx)
        drawText("\(state.peakPowerWatts) W", at: CGPoint(x: 628, y: 362), font: FighterHUDTheme.font(.boldDisplay, size: 28), color: FighterHUDTheme.hudCrimson, alignment: .left, in: ctx)
        drawText("峰值功率", at: CGPoint(x: 628, y: 396), font: FighterHUDTheme.font(.mediumUI, size: 11.5), color: FighterHUDTheme.hudCrimson, alignment: .left, in: ctx)
        drawInlineGBar(g: state.longitudinalG, centerX: 722, centerY: 434, halfWidth: 92, in: ctx)
    }

    // =========================================================================
    // MARK: - 6. DAYLIGHT NAV（极简高亮 + 左上亮色清晰白天街景小地图）
    // =========================================================================

    func drawDaylightProTheme(state: HUDRenderState, in ctx: CGContext) {
        ctx.setFillColor(FighterHUDTheme.cgColor(0xEEF2F7))
        ctx.fill(CGRect(x: 0, y: 44, width: 848, height: 436))

        let darkInk = FighterHUDTheme.cgColor(0x0E1726)
        let mutedInk = FighterHUDTheme.cgColor(0x52657D)
        let brightBlue = FighterHUDTheme.cgColor(0x0A66FF)
        let cardWhite = FighterHUDTheme.hudWhite
        let cardBorder = FighterHUDTheme.cgColor(0xD3DCE8)

        func drawLightCard(_ rect: CGRect) {
            let p = CGPath(roundedRect: rect, cornerWidth: 16, cornerHeight: 16, transform: nil)
            ctx.addPath(p); ctx.setFillColor(cardWhite); ctx.fillPath()
            ctx.addPath(p); ctx.setStrokeColor(cardBorder); ctx.setLineWidth(1.2); ctx.strokePath()
        }

        // 左上统一「亮色白天清晰街景小地图」
        if state.shouldShowNavWindow {
            drawThemedMiniMapViewport(
                state: state,
                in: FighterHUDTheme.unifiedNavOverlayRect,
                style: MiniMapStyle(
                    accentColor: brightBlue,
                    borderColor: cardBorder,
                    isLight: true,
                    cornerRadius: 16
                ),
                in: ctx
            )
        }

        // 左下电池卡（y: 266...382）
        let leftBot = CGRect(x: 18, y: 266, width: 200, height: 116)
        drawLightCard(leftBot)
        ctx.setFillColor(FighterHUDTheme.cgColor(0x10B981))
        ctx.fill(CGRect(x: leftBot.minX + 14, y: leftBot.minY + 14, width: 4, height: 16))
        drawText("电池状态", at: CGPoint(x: leftBot.minX + 24, y: leftBot.minY + 14), font: FighterHUDTheme.font(.boldDisplay, size: 13.5), color: mutedInk, alignment: .left, in: ctx)
        drawText(state.socPercent.map { "\($0)%" } ?? "--%", at: CGPoint(x: leftBot.midX, y: leftBot.minY + 42), font: FighterHUDTheme.font(.boldDisplay, size: 36), color: FighterHUDTheme.cgColor(0x059669), alignment: .center, in: ctx)
        let voltStr = state.voltageVolts.map { String(format: "%.1fV", $0) } ?? "--V"
        let rangeStr = state.estimatedRangeKm.map { String(format: "续航 %.0fkm", $0) } ?? "续航 --"
        drawText("\(voltStr) · \(rangeStr)", at: CGPoint(x: leftBot.midX, y: leftBot.minY + 90), font: FighterHUDTheme.font(.semiboldUI, size: 12), color: mutedInk, alignment: .center, in: ctx)

        // 中央超大黑字车速主卡
        let centerCard = CGRect(x: 230, y: 54, width: 376, height: 328)
        drawLightCard(centerCard)

        let pill = CGRect(x: centerCard.midX - 122, y: centerCard.minY + 18, width: 244, height: 30)
        ctx.addPath(CGPath(roundedRect: pill, cornerWidth: 15, cornerHeight: 15, transform: nil))
        ctx.setFillColor(FighterHUDTheme.cgColor(0xF1F5FA))
        ctx.fillPath()
        ctx.setFillColor(state.bmsConnected ? FighterHUDTheme.cgColor(0x10B981) : FighterHUDTheme.hudAmber)
        ctx.fillEllipse(in: CGRect(x: pill.minX + 14, y: pill.midY - 4, width: 8, height: 8))
        drawText("\(state.sourceBadge.rawValue)实时", at: CGPoint(x: pill.minX + 28, y: pill.minY + 7), font: FighterHUDTheme.font(.boldDisplay, size: 13), color: darkInk, alignment: .left, in: ctx)
        drawText(String(format: "里程 %.1f km", state.tripDistanceKm), at: CGPoint(x: pill.maxX - 14, y: pill.minY + 7), font: FighterHUDTheme.font(.boldDisplay, size: 12.5), color: mutedInk, alignment: .right, in: ctx)

        drawText("\(max(0, state.speedKmh.safeRoundedInt()))", at: CGPoint(x: centerCard.midX, y: centerCard.minY + 64), font: FighterHUDTheme.font(.boldDisplay, size: 148), color: state.isRedline ? FighterHUDTheme.cgColor(0xDC2626) : darkInk, alignment: .center, in: ctx)
        drawText("KM/H", at: CGPoint(x: centerCard.midX, y: centerCard.minY + 230), font: FighterHUDTheme.font(.boldDisplay, size: 22), color: state.isRedline ? FighterHUDTheme.cgColor(0xDC2626) : brightBlue, alignment: .center, in: ctx)

        let sBar = CGRect(x: centerCard.minX + 24, y: centerCard.minY + 276, width: centerCard.width - 48, height: 18)
        ctx.addPath(CGPath(roundedRect: sBar, cornerWidth: 9, cornerHeight: 9, transform: nil))
        ctx.setFillColor(FighterHUDTheme.cgColor(0xE2E8F0))
        ctx.fillPath()
        let sFrac = CGFloat(min(1.0, max(0.0, state.speedKmh / Double(state.maxSpeedScale.rawValue))))
        if sFrac > 0.02 {
            let fillRect = CGRect(x: sBar.minX, y: sBar.minY, width: max(18, sBar.width * sFrac), height: sBar.height)
            ctx.addPath(CGPath(roundedRect: fillRect, cornerWidth: 9, cornerHeight: 9, transform: nil))
            ctx.setFillColor(state.isRedline ? FighterHUDTheme.cgColor(0xEF4444) : brightBlue)
            ctx.fillPath()
        }
        drawText("0", at: CGPoint(x: sBar.minX, y: sBar.maxY + 6), font: FighterHUDTheme.font(.semiboldUI, size: 12), color: mutedInk, alignment: .left, in: ctx)
        drawText("\(state.maxSpeedScale.rawValue / 2)", at: CGPoint(x: sBar.midX, y: sBar.maxY + 6), font: FighterHUDTheme.font(.semiboldUI, size: 12), color: mutedInk, alignment: .center, in: ctx)
        drawText("\(state.maxSpeedScale.rawValue)", at: CGPoint(x: sBar.maxX, y: sBar.maxY + 6), font: FighterHUDTheme.font(.semiboldUI, size: 12), color: mutedInk, alignment: .right, in: ctx)

        // 右下功率与极速卡
        let rightBot = CGRect(x: 618, y: 280, width: 212, height: 102)
        drawLightCard(rightBot)
        drawText("极速", at: CGPoint(x: rightBot.minX + 14, y: rightBot.minY + 12), font: FighterHUDTheme.font(.boldDisplay, size: 13), color: mutedInk, alignment: .left, in: ctx)
        drawText(String(format: "%.1f km/h", state.maxSpeedKmh), at: CGPoint(x: rightBot.maxX - 14, y: rightBot.minY + 10), font: FighterHUDTheme.font(.boldDisplay, size: 16), color: FighterHUDTheme.cgColor(0xEA580C), alignment: .right, in: ctx)

        let p = state.powerWatts
        let isRegen = (p ?? 0) < -20
        drawText(isRegen ? "回收" : "功率", at: CGPoint(x: rightBot.minX + 14, y: rightBot.minY + 40), font: FighterHUDTheme.font(.boldDisplay, size: 13.5), color: isRegen ? FighterHUDTheme.cgColor(0x059669) : FighterHUDTheme.cgColor(0xD97706), alignment: .left, in: ctx)
        drawText(p.map { "\($0) W" } ?? "-- W", at: CGPoint(x: rightBot.maxX - 14, y: rightBot.minY + 36), font: FighterHUDTheme.font(.boldDisplay, size: 22), color: darkInk, alignment: .right, in: ctx)

        let pFrac = p.map { min(1.0, abs(Double($0)) / max(500, isRegen ? state.maxRegenWatts : state.maxPowerWatts)) } ?? 0
        for i in 0..<12 {
            let bx = rightBot.minX + 14 + CGFloat(i) * 15.4
            let lit = Double(i + 1) / 12.0 <= pFrac + 0.04
            let col: CGColor = !lit ? FighterHUDTheme.cgColor(0xE2E8F0) : (isRegen ? FighterHUDTheme.cgColor(0x10B981) : (i >= 9 ? FighterHUDTheme.cgColor(0xEF4444) : (i >= 6 ? FighterHUDTheme.cgColor(0xF59E0B) : brightBlue)))
            ctx.addPath(CGPath(roundedRect: CGRect(x: bx, y: rightBot.maxY - 22, width: 11.5, height: 12), cornerWidth: 2.5, cornerHeight: 2.5, transform: nil))
            ctx.setFillColor(col)
            ctx.fillPath()
        }

        if state.safeAreaMode == .phoneStandalone {
            let rightTop = CGRect(x: 618, y: 54, width: 212, height: 214)
            drawLightCard(rightTop)
            drawText("YYBMS 电池遥测", at: CGPoint(x: rightTop.minX + 14, y: rightTop.minY + 14), font: FighterHUDTheme.font(.boldDisplay, size: 14), color: brightBlue, alignment: .left, in: ctx)
            drawInlineRow(label: "电流", value: state.currentAmps.map { String(format: "%+.1f A", $0) } ?? "-- A", x: rightTop.minX + 14, width: 184, y: rightTop.minY + 52, valueColor: darkInk, labelColor: mutedInk, in: ctx)
            drawInlineRow(label: "峰值", value: "\(state.peakPowerWatts) W", x: rightTop.minX + 14, width: 184, y: rightTop.minY + 88, valueColor: FighterHUDTheme.cgColor(0xEA580C), labelColor: mutedInk, in: ctx)
            drawInlineRow(label: "MOS", value: state.mosTemperatureC.map { String(format: "%.0f°C", $0) } ?? "--°C", x: rightTop.minX + 14, width: 184, y: rightTop.minY + 124, valueColor: darkInk, labelColor: mutedInk, in: ctx)
            drawInlineRow(label: "压差", value: state.cellDeltaVolts.map { String(format: "%.0f mV", $0 * 1000) } ?? "-- mV", x: rightTop.minX + 14, width: 184, y: rightTop.minY + 160, valueColor: FighterHUDTheme.cgColor(0x059669), labelColor: mutedInk, in: ctx)
        }

        // 底部全宽胶囊
        let footer = CGRect(x: 18, y: 396, width: 812, height: 68)
        drawLightCard(footer)
        drawText(String(format: "均速 %.1f km/h  ·  峰值 %dW", state.avgSpeedKmh, state.peakPowerWatts), at: CGPoint(x: footer.minX + 20, y: footer.midY - 9), font: FighterHUDTheme.font(.boldDisplay, size: 15), color: darkInk, alignment: .left, in: ctx)

        drawText("BRK", at: CGPoint(x: 416, y: footer.midY - 7), font: FighterHUDTheme.font(.boldDisplay, size: 12), color: state.longitudinalG < -0.05 ? FighterHUDTheme.cgColor(0xDC2626) : mutedInk, alignment: .right, in: ctx)
        let gRail = CGRect(x: 428, y: footer.midY - 7, width: 168, height: 14)
        ctx.addPath(CGPath(roundedRect: gRail, cornerWidth: 7, cornerHeight: 7, transform: nil))
        ctx.setFillColor(FighterHUDTheme.cgColor(0xE2E8F0))
        ctx.fillPath()
        let gNorm = CGFloat(min(1.0, max(-1.0, state.longitudinalG / 0.65)))
        if abs(gNorm) > 0.02 {
            let w = abs(gNorm) * 84
            let fill = gNorm > 0 ? CGRect(x: gRail.midX, y: gRail.minY, width: w, height: gRail.height) : CGRect(x: gRail.midX - w, y: gRail.minY, width: w, height: gRail.height)
            ctx.addPath(CGPath(roundedRect: fill, cornerWidth: 7, cornerHeight: 7, transform: nil))
            ctx.setFillColor(gNorm > 0 ? FighterHUDTheme.cgColor(0x10B981) : FighterHUDTheme.cgColor(0xEF4444))
            ctx.fillPath()
        }
        ctx.setFillColor(mutedInk)
        ctx.fill(CGRect(x: gRail.midX - 1, y: gRail.minY - 3, width: 2, height: gRail.height + 6))
        drawText("ACC  \(formatAccelText(state))", at: CGPoint(x: 606, y: footer.midY - 7), font: FighterHUDTheme.font(.boldDisplay, size: 12.5), color: darkInk, alignment: .left, in: ctx)
        drawText(Self.formatHHMM(state.timestamp), at: CGPoint(x: footer.maxX - 20, y: footer.midY - 10), font: FighterHUDTheme.font(.boldDisplay, size: 18), color: darkInk, alignment: .right, in: ctx)
    }

    // =========================================================================
    // MARK: - 7. SCUDERIA YELLOW（法拉利跃马黄大表盘 · 纯净无地图热血竞速）
    // =========================================================================

    func drawScuderiaYellowTheme(state: HUDRenderState, in ctx: CGContext) {
        if state.safeAreaMode == .phoneStandalone {
            drawRightStandaloneBMSPod(state: state, in: ctx)
        }

        // 细碳纤底纹
        ctx.saveGState()
        ctx.setStrokeColor(FighterHUDTheme.cgColor(0x151518, alpha: 0.9))
        ctx.setLineWidth(1.2)
        for x in stride(from: -480, to: 900, by: 16) {
            ctx.move(to: CGPoint(x: CGFloat(x), y: 46))
            ctx.addLine(to: CGPoint(x: CGFloat(x + 420), y: 472))
        }
        ctx.strokePath()
        ctx.restoreGState()

        let giallo = FighterHUDTheme.cgColor(0xFFCC00)      // 法拉利 Giallo Modena 跃马黄
        let gialloDeep = FighterHUDTheme.cgColor(0xD9A200)
        let rosso = FighterHUDTheme.cgColor(0xE10600)       // 法拉利 Rosso Corsa 红
        let inkBlack = FighterHUDTheme.cgColor(0x0A0A0D)

        // 1. 中置经典法拉利跃马黄大表盘（功率指针 + 内嵌纯黑赛道液晶车速窗）
        let dialCenter = CGPoint(x: 424, y: 244)
        let dialR: CGFloat = 180

        // 外环拉丝碳银框
        ctx.saveGState()
        ctx.addEllipse(in: CGRect(x: dialCenter.x - dialR, y: dialCenter.y - dialR, width: dialR * 2, height: dialR * 2))
        ctx.clip()
        let faceGrad = [giallo, gialloDeep] as CFArray
        if let grad = CGGradient(colorsSpace: colorSpace, colors: faceGrad, locations: [0, 1]) {
            ctx.drawRadialGradient(grad, startCenter: CGPoint(x: dialCenter.x, y: dialCenter.y - 40), startRadius: 10, endCenter: dialCenter, endRadius: dialR, options: [])
        }
        ctx.restoreGState()

        ctx.setStrokeColor(FighterHUDTheme.cgColor(0x707884))
        ctx.setLineWidth(5.0)
        ctx.strokeEllipse(in: CGRect(x: dialCenter.x - dialR, y: dialCenter.y - dialR, width: dialR * 2, height: dialR * 2))

        // 功率表盘刻度（0 到 maxPower kW，最后 20% 法拉利红区）
        let startA: CGFloat = 135 * .pi / 180
        let sweepA: CGFloat = 270 * .pi / 180
        let redStart = startA + sweepA * 0.80
        drawDialArc(center: dialCenter, radius: dialR - 14, startAngle: redStart, sweep: sweepA * 0.20, width: 16, color: rosso, in: ctx)

        let majors = 6
        let total = majors * 5
        for i in 0...total {
            let t = CGFloat(i) / CGFloat(total)
            let ang = startA + sweepA * t
            let isMajor = i % 5 == 0
            let outer = dialR - 8
            let inner = outer - (isMajor ? 20 : 10)
            ctx.setStrokeColor(t >= 0.80 ? FighterHUDTheme.hudWhite : inkBlack)
            ctx.setLineWidth(isMajor ? 3.0 : 1.4)
            ctx.move(to: CGPoint(x: dialCenter.x + cos(ang) * inner, y: dialCenter.y + sin(ang) * inner))
            ctx.addLine(to: CGPoint(x: dialCenter.x + cos(ang) * outer, y: dialCenter.y + sin(ang) * outer))
            ctx.strokePath()

            if isMajor {
                let kw = (state.maxPowerWatts / 1000.0) * Double(t)
                let label = String(format: "%.1f", kw).replacingOccurrences(of: ".0", with: "")
                let textR = dialR - 44
                drawText(label, at: CGPoint(x: dialCenter.x + cos(ang) * textR, y: dialCenter.y + sin(ang) * textR - 11), font: FighterHUDTheme.font(.boldItalicUI, size: 18), color: inkBlack, alignment: .center, in: ctx)
            }
        }

        // 顶部 SCUDERIA 标识 + POWER kW（位于外环指针内侧，永不重叠）
        drawText("SCUDERIA", at: CGPoint(x: dialCenter.x, y: dialCenter.y - 94), font: FighterHUDTheme.font(.boldItalicUI, size: 12.5), color: rosso, alignment: .center, in: ctx)
        drawText("POWER kW", at: CGPoint(x: dialCenter.x, y: dialCenter.y - 77), font: FighterHUDTheme.font(.boldDisplay, size: 10), color: inkBlack, alignment: .center, in: ctx)

        // 内嵌纯黑赛道液晶车速窗
        let lcdRect = CGRect(x: dialCenter.x - 84, y: dialCenter.y - 54, width: 168, height: 118)
        ctx.addPath(CGPath(roundedRect: lcdRect, cornerWidth: 16, cornerHeight: 16, transform: nil))
        ctx.setFillColor(inkBlack)
        ctx.fillPath()
        ctx.addPath(CGPath(roundedRect: lcdRect, cornerWidth: 16, cornerHeight: 16, transform: nil))
        ctx.setStrokeColor(rosso)
        ctx.setLineWidth(2.0)
        ctx.strokePath()

        drawText("\(max(0, state.speedKmh.safeRoundedInt()))", at: CGPoint(x: dialCenter.x, y: lcdRect.minY + 4), font: FighterHUDTheme.font(.heavyItalicDisplay, size: 80), color: state.isRedline ? rosso : FighterHUDTheme.hudWhite, alignment: .center, in: ctx)
        drawText("KM/H", at: CGPoint(x: dialCenter.x, y: lcdRect.maxY - 22), font: FighterHUDTheme.font(.boldItalicUI, size: 12.5), color: giallo, alignment: .center, in: ctx)

        // 底部功率数值（W）刻在黄表盘下半区
        let power = state.powerWatts
        let isRegen = (power ?? 0) < -20
        drawText(power.map { "\($0) W" } ?? "-- W", at: CGPoint(x: dialCenter.x, y: dialCenter.y + 84), font: FighterHUDTheme.font(.boldDisplay, size: 22), color: isRegen ? FighterHUDTheme.cgColor(0x047857) : inkBlack, alignment: .center, in: ctx)

        // 法拉利烈焰红机械指针（外环扫掠指针，绝不压挡中央字标与液晶窗）
        let pFrac = power.map { isRegen ? 0.0 : CGFloat(min(1.0, max(0.0, Double($0) / max(500, state.maxPowerWatts)))) } ?? 0
        let needleAngle = startA + sweepA * pFrac
        drawDialNeedle(center: dialCenter, innerRadius: 114, outerRadius: dialR - 8, angle: needleAngle, color: isRegen ? FighterHUDTheme.hudEmerald : rosso, width: 5.5, in: ctx)

        // 2. 左侧赛道遥测舱（零地图，专注 G-Force + 极速/均速/里程/峰值）
        let leftPod = CGRect(x: 20, y: 66, width: 204, height: 356)
        ctx.addPath(CGPath(roundedRect: leftPod, cornerWidth: 14, cornerHeight: 14, transform: nil))
        ctx.setFillColor(FighterHUDTheme.cgColor(0x0C0D12, alpha: 0.94))
        ctx.fillPath()
        ctx.addPath(CGPath(roundedRect: leftPod, cornerWidth: 14, cornerHeight: 14, transform: nil))
        ctx.setStrokeColor(giallo.copy(alpha: 0.45) ?? giallo)
        ctx.setLineWidth(1.4)
        ctx.strokePath()

        // 意大利三色极细赛道条
        ctx.setFillColor(FighterHUDTheme.cgColor(0x009246)); ctx.fill(CGRect(x: 34, y: 80, width: 58, height: 3.5))
        ctx.setFillColor(FighterHUDTheme.hudWhite); ctx.fill(CGRect(x: 92, y: 80, width: 58, height: 3.5))
        ctx.setFillColor(rosso); ctx.fill(CGRect(x: 150, y: 80, width: 58, height: 3.5))

        drawText("RACE TELEMETRY", at: CGPoint(x: 34, y: 94), font: FighterHUDTheme.font(.boldItalicUI, size: 12.5), color: giallo, alignment: .left, in: ctx)
        drawText("G-FORCE", at: CGPoint(x: 34, y: 124), font: FighterHUDTheme.font(.semiboldUI, size: 11), color: FighterHUDTheme.hudLabelGray, alignment: .left, in: ctx)
        drawText(formatAccelText(state), at: CGPoint(x: 208, y: 120), font: FighterHUDTheme.font(.heavyItalicDisplay, size: 22), color: state.longitudinalG < -0.05 ? rosso : giallo, alignment: .right, in: ctx)
        drawInlineGBar(g: state.longitudinalG, centerX: 122, centerY: 162, halfWidth: 86, in: ctx)

        drawThinDivider(x: 34, y: 184, width: 174, in: ctx)
        drawInlineRow(label: "峰值功率", value: "\(state.peakPowerWatts) W", x: 34, width: 174, y: 200, valueColor: rosso, in: ctx)
        drawInlineRow(label: "本次极速", value: String(format: "%.1f km/h", state.maxSpeedKmh), x: 34, width: 174, y: 238, valueColor: giallo, in: ctx)
        drawInlineRow(label: "平均车速", value: String(format: "%.1f km/h", state.avgSpeedKmh), x: 34, width: 174, y: 276, valueColor: FighterHUDTheme.hudWhite, in: ctx)
        drawInlineRow(label: "本次里程", value: String(format: "%.1f km", state.tripDistanceKm), x: 34, width: 174, y: 314, valueColor: FighterHUDTheme.hudWhite, in: ctx)
        drawInlineRow(label: "当前航向", value: "\(state.compassCardinal) \(state.normalizedHeadingInt)°", x: 34, width: 174, y: 352, valueColor: FighterHUDTheme.hudSoftWhite, in: ctx)
        drawText("● \(state.sourceBadge.rawValue)直连", at: CGPoint(x: 34, y: 392), font: FighterHUDTheme.font(.semiboldUI, size: 12), color: FighterHUDTheme.hudEmerald, alignment: .left, in: ctx)

        // 3. 右下电池与温度遥测舱（避让右上安全区）
        let rightPod = CGRect(x: 624, y: 280, width: 204, height: 142)
        ctx.addPath(CGPath(roundedRect: rightPod, cornerWidth: 14, cornerHeight: 14, transform: nil))
        ctx.setFillColor(FighterHUDTheme.cgColor(0x0C0D12, alpha: 0.94))
        ctx.fillPath()
        ctx.addPath(CGPath(roundedRect: rightPod, cornerWidth: 14, cornerHeight: 14, transform: nil))
        ctx.setStrokeColor(rosso.copy(alpha: 0.45) ?? rosso)
        ctx.setLineWidth(1.4)
        ctx.strokePath()

        drawText("BATTERY", at: CGPoint(x: 638, y: 294), font: FighterHUDTheme.font(.boldDisplay, size: 11.5), color: FighterHUDTheme.hudLabelGray, alignment: .left, in: ctx)
        drawText(state.socPercent.map { "\($0)%" } ?? "--%", at: CGPoint(x: 814, y: 286), font: FighterHUDTheme.font(.boldDisplay, size: 30), color: giallo, alignment: .right, in: ctx)
        drawInlineRow(label: "续航", value: state.estimatedRangeKm.map { String(format: "%.1f km", $0) } ?? "-- km", x: 638, width: 176, y: 332, valueColor: FighterHUDTheme.hudWhite, in: ctx)
        drawInlineRow(label: "电压", value: state.voltageVolts.map { String(format: "%.1f V", $0) } ?? "-- V", x: 638, width: 176, y: 360, valueColor: FighterHUDTheme.hudSoftWhite, in: ctx)
        drawInlineRow(label: "MOS", value: state.mosTemperatureC.map { String(format: "%.0f°C", $0) } ?? "--°C", x: 638, width: 176, y: 388, valueColor: FighterHUDTheme.hudAmber, in: ctx)

        // 底栏时间
        drawText(Self.formatHHMM(state.timestamp), at: CGPoint(x: 824, y: 440), font: FighterHUDTheme.font(.boldDisplay, size: 20), color: FighterHUDTheme.hudWhite, alignment: .right, in: ctx)
        drawText("GIALLO MODENA · NO-MAP EDITION", at: CGPoint(x: 24, y: 444), font: FighterHUDTheme.font(.boldItalicUI, size: 12), color: giallo, alignment: .left, in: ctx)
    }

    // MARK: - Low-Level Dial & Table Primitives

    private func drawMetallicBezel(center: CGPoint, radius: CGFloat, in ctx: CGContext) {
        ctx.saveGState()
        let dialBg = [FighterHUDTheme.cgColor(0x18212E), FighterHUDTheme.cgColor(0x06090F)] as CFArray
        ctx.addEllipse(in: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
        ctx.clip()
        if let grad = CGGradient(colorsSpace: colorSpace, colors: dialBg, locations: [0, 1]) {
            ctx.drawRadialGradient(grad, startCenter: CGPoint(x: center.x, y: center.y - radius * 0.25), startRadius: 8, endCenter: center, endRadius: radius, options: [])
        }
        ctx.restoreGState()

        ctx.setStrokeColor(FighterHUDTheme.cgColor(0x8FA3BA, alpha: 0.75))
        ctx.setLineWidth(4.0)
        ctx.strokeEllipse(in: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
        ctx.setStrokeColor(FighterHUDTheme.cgColor(0x364354, alpha: 0.85))
        ctx.setLineWidth(1.5)
        ctx.strokeEllipse(in: CGRect(x: center.x - radius + 5, y: center.y - radius + 5, width: (radius - 5) * 2, height: (radius - 5) * 2))
    }

    private func drawDialArc(center: CGPoint, radius: CGFloat, startAngle: CGFloat, sweep: CGFloat, width: CGFloat, color: CGColor, glow: Bool = false, in ctx: CGContext) {
        ctx.saveGState()
        ctx.setLineCap(.butt)
        if glow {
            ctx.setStrokeColor(color.copy(alpha: 0.25) ?? color)
            ctx.setLineWidth(width + 4.5)
            ctx.addArc(center: center, radius: radius, startAngle: startAngle, endAngle: startAngle + sweep, clockwise: false)
            ctx.strokePath()
        }
        ctx.setStrokeColor(color)
        ctx.setLineWidth(width)
        ctx.addArc(center: center, radius: radius, startAngle: startAngle, endAngle: startAngle + sweep, clockwise: false)
        ctx.strokePath()
        ctx.restoreGState()
    }

    private func drawDialNeedle(center: CGPoint, innerRadius: CGFloat, outerRadius: CGFloat, angle: CGFloat, color: CGColor, width: CGFloat, in ctx: CGContext) {
        ctx.saveGState()
        let p0 = CGPoint(x: center.x + cos(angle) * innerRadius, y: center.y + sin(angle) * innerRadius)
        let p1 = CGPoint(x: center.x + cos(angle) * outerRadius, y: center.y + sin(angle) * outerRadius)
        ctx.setLineCap(.round)
        ctx.setStrokeColor(color.copy(alpha: 0.28) ?? color)
        ctx.setLineWidth(width + 4.0)
        ctx.move(to: p0)
        ctx.addLine(to: p1)
        ctx.strokePath()
        ctx.setStrokeColor(color)
        ctx.setLineWidth(width)
        ctx.move(to: p0)
        ctx.addLine(to: p1)
        ctx.strokePath()
        ctx.restoreGState()
    }

    private func drawKeyValuePair(label: String, value: String, x: CGFloat, y: CGFloat, valueColor: CGColor, align: TextAlignment, in ctx: CGContext) {
        drawText(label, at: CGPoint(x: x, y: y), font: FighterHUDTheme.font(.semiboldUI, size: 12), color: FighterHUDTheme.hudLabelGray, alignment: align, in: ctx)
        drawText(value, at: CGPoint(x: x, y: y + 16), font: FighterHUDTheme.font(.boldDisplay, size: 24), color: valueColor, alignment: align, in: ctx)
    }

    private func drawInlineRow(label: String, value: String, x: CGFloat, width: CGFloat, y: CGFloat, valueColor: CGColor, labelColor: CGColor = FighterHUDTheme.hudLabelGray, in ctx: CGContext) {
        drawText(label, at: CGPoint(x: x, y: y + 2), font: FighterHUDTheme.font(.semiboldUI, size: 12.5), color: labelColor, alignment: .left, in: ctx)
        drawText(value, at: CGPoint(x: x + width, y: y), font: FighterHUDTheme.font(.boldDisplay, size: 16.5), color: valueColor, alignment: .right, in: ctx)
    }

    private func drawThinDivider(x: CGFloat, y: CGFloat, width: CGFloat, in ctx: CGContext) {
        ctx.setFillColor(FighterHUDTheme.cgColor(0x2D3849, alpha: 0.7))
        ctx.fill(CGRect(x: x, y: y, width: width, height: 1))
    }

    // MARK: - Theme 9: 曲速穿梭（WarpTunnel · 3D 透视八角隧道 + 随速星流 + 等离子推进带）

    func drawWarpTunnelTheme(state: HUDRenderState, in ctx: CGContext) {
        if state.safeAreaMode == .phoneStandalone {
            drawRightStandaloneBMSPod(state: state, in: ctx)
        }
        let center = CGPoint(x: 424, y: 214)
        let speedFrac = CGFloat(min(1.0, max(0.0, state.speedKmh.finiteOr(0) / Double(state.maxSpeedScale.rawValue))))
        let powerW = state.powerWatts ?? 0
        let isRegen = powerW < -20
        let accent: CGColor = state.isRedline
            ? FighterHUDTheme.hudCrimson
            : (isRegen ? FighterHUDTheme.hudEmerald : FighterHUDTheme.cgColor(0x38BDF8))

        // 1. 3D 透视八角曲速隧道（5 层透视环，降低全屏宏块脏区开销，保持强立体感）
        ctx.saveGState()
        let flowRate = 0.28 + Double(speedFrac) * 2.4
        let rawPhase = (state.animationTime.finiteOr(0) * flowRate).truncatingRemainder(dividingBy: 1.0)
        let phase = rawPhase < 0 ? rawPhase + 1.0 : rawPhase
        let ringCount = 5
        for ringIdx in 0..<ringCount {
            let depth = (Double(ringIdx) + phase) / Double(ringCount)
            let scale = pow(depth, 1.85)
            let rx = 42.0 + CGFloat(scale) * 395.0
            let ry = 24.0 + CGFloat(scale) * 230.0
            let alpha = CGFloat(min(0.65, depth * 0.72)) * (0.45 + 0.55 * speedFrac)

            let oct = CGMutablePath()
            for v in 0..<8 {
                let ang = CGFloat(v) * (.pi / 4.0) + (.pi / 8.0)
                let pt = CGPoint(x: center.x + cos(ang) * rx, y: center.y + sin(ang) * ry)
                if v == 0 { oct.move(to: pt) } else { oct.addLine(to: pt) }
            }
            oct.closeSubpath()
            ctx.addPath(oct)
            ctx.setStrokeColor(accent.copy(alpha: alpha) ?? accent)
            ctx.setLineWidth(1.0 + CGFloat(depth) * 1.8)
            ctx.strokePath()
        }

        // 2. 放射状随速拉长星流光束（12 道，减缓 H.264 Baseline 码率波动）
        let streakCount = 12
        for idx in 0..<streakCount {
            let ang = (CGFloat(idx) / CGFloat(streakCount)) * (.pi * 2.0) + 0.17
            let rawStarPhase = (state.animationTime.finiteOr(0) * (0.45 + Double(speedFrac) * 2.8) + Double(idx) * 0.37).truncatingRemainder(dividingBy: 1.0)
            let starPhase = rawStarPhase < 0 ? rawStarPhase + 1.0 : rawStarPhase
            let rStart = 76.0 + CGFloat(pow(starPhase, 1.7)) * 310.0
            let streakLen = 14.0 + speedFrac * 68.0 * CGFloat(starPhase)
            let p0 = CGPoint(x: center.x + cos(ang) * rStart, y: center.y + sin(ang) * rStart * 0.62)
            let p1 = CGPoint(x: center.x + cos(ang) * (rStart + streakLen), y: center.y + sin(ang) * (rStart + streakLen) * 0.62)
            ctx.setStrokeColor(FighterHUDTheme.cgColor(0xE0F2FE, alpha: CGFloat(starPhase) * 0.78))
            ctx.setLineWidth(1.2 + speedFrac * 1.4)
            ctx.setLineCap(.round)
            ctx.move(to: p0)
            ctx.addLine(to: p1)
            ctx.strokePath()
        }

        // 3. 底部透视跑道脉冲线
        for lane in [-2, -1, 1, 2] {
            let topX = center.x + CGFloat(lane) * 26
            let botX = center.x + CGFloat(lane) * 155
            ctx.setStrokeColor(accent.copy(alpha: 0.24) ?? accent)
            ctx.setLineWidth(1.2)
            ctx.move(to: CGPoint(x: topX, y: 295))
            ctx.addLine(to: CGPoint(x: botX, y: 472))
            ctx.strokePath()
        }
        ctx.restoreGState()

        // 4. 左右双侧科幻速度瞄准弧
        let arcRadius: CGFloat = 148
        let leftBaseStart: CGFloat = .pi * 0.72
        let leftBaseEnd: CGFloat = .pi * 1.28
        drawArcStroke(center: center, radius: arcRadius, startAngle: leftBaseStart, endAngle: leftBaseEnd, color: FighterHUDTheme.cgColor(0x1E293B, alpha: 0.85), width: 9, in: ctx)
        drawArcStroke(center: center, radius: arcRadius, startAngle: leftBaseEnd - (leftBaseEnd - leftBaseStart) * speedFrac, endAngle: leftBaseEnd, color: accent, width: 9, in: ctx)

        let rightBaseStart: CGFloat = -.pi * 0.28
        let rightBaseEnd: CGFloat = .pi * 0.28
        drawArcStroke(center: center, radius: arcRadius, startAngle: rightBaseStart, endAngle: rightBaseEnd, color: FighterHUDTheme.cgColor(0x1E293B, alpha: 0.85), width: 9, in: ctx)
        drawArcStroke(center: center, radius: arcRadius, startAngle: rightBaseStart, endAngle: rightBaseStart + (rightBaseEnd - rightBaseStart) * speedFrac, color: accent, width: 9, in: ctx)

        // 5. 居中发光巨幅主车速（轻量偏置光影替代 CPU 18px 高斯模糊）
        let warpSpeedStr = "\(max(0, state.speedKmh.safeRoundedInt()))"
        drawText(
            warpSpeedStr,
            at: CGPoint(x: center.x + 2, y: 114),
            font: FighterHUDTheme.font(.heavyItalicDisplay, size: 148),
            color: accent.copy(alpha: 0.28) ?? accent,
            alignment: .center,
            in: ctx
        )
        drawText(
            warpSpeedStr,
            at: CGPoint(x: center.x, y: 112),
            font: FighterHUDTheme.font(.heavyItalicDisplay, size: 148),
            color: state.isRedline ? FighterHUDTheme.hudCrimson : FighterHUDTheme.hudWhite,
            alignment: .center,
            in: ctx
        )
        drawText("KM/H", at: CGPoint(x: center.x, y: 266), font: FighterHUDTheme.font(.boldDisplay, size: 15), color: accent, alignment: .center, in: ctx)

        // 6. 宽幅等离子功率 / G 值推进带
        let barRect = CGRect(x: 134, y: 318, width: 580, height: 14)
        ctx.addPath(CGPath(roundedRect: barRect, cornerWidth: 7, cornerHeight: 7, transform: nil))
        ctx.setFillColor(FighterHUDTheme.cgColor(0x0F172A, alpha: 0.90))
        ctx.fillPath()

        let hasPower = state.powerWatts != nil
        let normVal: CGFloat
        let fillColor: CGColor
        let centerLabel: String
        if hasPower {
            if isRegen {
                normVal = CGFloat(min(1.0, abs(Double(powerW)) / max(200, state.maxRegenWatts)))
                fillColor = FighterHUDTheme.hudEmerald
                centerLabel = "\(powerW) W · 动能回收"
            } else {
                normVal = CGFloat(min(1.0, Double(max(0, powerW)) / max(500, state.maxPowerWatts)))
                fillColor = normVal > 0.82 ? FighterHUDTheme.hudCrimson : (normVal > 0.52 ? FighterHUDTheme.hudAmber : accent)
                centerLabel = "\(powerW) W  ·  峰值 \(state.peakPowerWatts) W"
            }
        } else {
            normVal = CGFloat(min(1.0, abs(state.longitudinalG) / 0.65))
            fillColor = state.longitudinalG >= 0 ? accent : FighterHUDTheme.hudCrimson
            centerLabel = String(format: "纵向加速度 %+.2f G", state.longitudinalG)
        }

        let fillW = max(0, barRect.width * 0.5 * normVal)
        if fillW > 2 {
            let activeRect = CGRect(x: barRect.midX - fillW, y: barRect.minY, width: fillW * 2, height: barRect.height)
            let haloRect = activeRect.insetBy(dx: -2, dy: -2)
            ctx.addPath(CGPath(roundedRect: haloRect, cornerWidth: 9, cornerHeight: 9, transform: nil))
            ctx.setFillColor(fillColor.copy(alpha: 0.25) ?? fillColor)
            ctx.fillPath()
            ctx.addPath(CGPath(roundedRect: activeRect, cornerWidth: 7, cornerHeight: 7, transform: nil))
            ctx.setFillColor(fillColor)
            ctx.fillPath()
        }
        drawText(centerLabel, at: CGPoint(x: center.x, y: 342), font: FighterHUDTheme.font(.boldDisplay, size: 17), color: FighterHUDTheme.hudWhite, alignment: .center, in: ctx)

        // 7. 底部对称四联无框遥测（极速 / 里程 ↔ 电量 / 续航）
        let socStr = state.socPercent.map { "\($0)%" } ?? "--%"
        let rangeStr = state.estimatedRangeKm.map { String(format: "%.0f km", $0) } ?? "-- km"
        drawKeyValuePair(label: "本次极速", value: String(format: "%.0f km/h", state.maxSpeedKmh), x: 86, y: 392, valueColor: FighterHUDTheme.hudWhite, align: .left, in: ctx)
        drawKeyValuePair(label: "单次里程", value: String(format: "%.1f km", state.tripDistanceKm), x: 256, y: 392, valueColor: accent, align: .left, in: ctx)
        drawKeyValuePair(label: "电池电量", value: socStr, x: 592, y: 392, valueColor: FighterHUDTheme.hudEmerald, align: .right, in: ctx)
        drawKeyValuePair(label: "预估续航", value: rangeStr, x: 762, y: 392, valueColor: FighterHUDTheme.hudWhite, align: .right, in: ctx)
    }

    // MARK: - Theme 10: 锋线竞速（Blade Sport · 黑底橙红经典重机 TFT 斜坡折线功率条）

    func drawBladeSportTheme(state: HUDRenderState, in ctx: CGContext) {
        if state.safeAreaMode == .phoneStandalone {
            drawRightStandaloneBMSPod(state: state, in: ctx)
        }
        let orange = FighterHUDTheme.cgColor(0xFF5A1F)
        let crimson = FighterHUDTheme.hudCrimson
        let emerald = FighterHUDTheme.hudEmerald
        let powerW = state.powerWatts ?? 0
        let isRegen = powerW < -20
        let maxP = max(500.0, state.maxPowerWatts.finiteOr(3600))
        let powerFrac = state.powerWatts != nil
            ? CGFloat(min(1.0, max(0.0, Double(max(0, powerW)) / maxP)))
            : CGFloat(min(1.0, max(0.0, state.longitudinalG.finiteOr(0) / 0.65)))
        let peakFrac = CGFloat(min(1.0, max(0.0, Double(state.peakPowerWatts) / maxP)))

        // 1. 经典重机 TFT 折线功率条：左下粗段（0..7）-> 45° 斜坡（8..12）-> 右上细段（13..23），避开右上安全区
        let totalSegs = 24
        let litCount = Double(powerFrac * CGFloat(totalSegs)).safeRoundedInt()
        let peakIndex = state.peakPowerWatts > 80 ? min(totalSegs - 1, max(0, Double(peakFrac * CGFloat(totalSegs)).safeRoundedInt() - 1)) : -1

        for i in 0..<totalSegs {
            let t = CGFloat(i) / CGFloat(totalSegs - 1)
            let x: CGFloat = 54 + t * 530
            let y: CGFloat
            let segH: CGFloat
            if i < 8 {
                y = 330
                segH = 34
            } else if i < 13 {
                let k = CGFloat(i - 7) / 6.0
                y = 330 - k * 238
                segH = 34 - k * 14
            } else {
                y = 92
                segH = 20
            }
            let segW: CGFloat = 15
            let isLit = i < litCount
            let isPeak = (i == peakIndex)
            let segColor: CGColor
            if i >= 19 {
                segColor = crimson
            } else if i >= 12 {
                segColor = orange
            } else {
                segColor = FighterHUDTheme.cgColor(0x38BDF8)
            }

            let rect = CGRect(x: x, y: y - segH, width: segW, height: segH)
            let p = CGMutablePath()
            p.move(to: CGPoint(x: rect.minX + 4, y: rect.minY))
            p.addLine(to: CGPoint(x: rect.maxX + 4, y: rect.minY))
            p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            p.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
            p.closeSubpath()

            if isLit || isPeak {
                if isPeak || i >= 19 {
                    ctx.addPath(p)
                    ctx.setStrokeColor(segColor.copy(alpha: 0.35) ?? segColor)
                    ctx.setLineWidth(4.0)
                    ctx.strokePath()
                }
                ctx.addPath(p)
                ctx.setFillColor(isPeak && !isLit ? FighterHUDTheme.hudWhite : segColor)
                ctx.fillPath()
            } else {
                ctx.addPath(p)
                ctx.setFillColor(FighterHUDTheme.cgColor(0x1C2430))
                ctx.fillPath()
            }
        }

        // 2. 左侧独立翠绿动能回收槽
        let regenFrac = isRegen ? CGFloat(min(1.0, abs(Double(powerW)) / max(200, state.maxRegenWatts.finiteOr(1200)))) : 0
        let regenTrack = CGRect(x: 24, y: 120, width: 12, height: 210)
        ctx.addPath(CGPath(roundedRect: regenTrack, cornerWidth: 6, cornerHeight: 6, transform: nil))
        ctx.setFillColor(FighterHUDTheme.cgColor(0x15202B))
        ctx.fillPath()
        if regenFrac > 0.02 {
            let h = regenTrack.height * regenFrac
            let fill = CGRect(x: regenTrack.minX, y: regenTrack.maxY - h, width: regenTrack.width, height: h)
            ctx.addPath(CGPath(roundedRect: fill.insetBy(dx: -1.5, dy: -1.5), cornerWidth: 7.5, cornerHeight: 7.5, transform: nil))
            ctx.setFillColor(emerald.copy(alpha: 0.28) ?? emerald)
            ctx.fillPath()
            ctx.addPath(CGPath(roundedRect: fill, cornerWidth: 6, cornerHeight: 6, transform: nil))
            ctx.setFillColor(emerald)
            ctx.fillPath()
        }

        // 3. 中央超大斜体主车速（强光高对比）
        drawText(
            "\(max(0, state.speedKmh.safeRoundedInt()))",
            at: CGPoint(x: 410, y: 132),
            font: FighterHUDTheme.font(.heavyItalicDisplay, size: 152),
            color: state.isRedline ? crimson : FighterHUDTheme.hudWhite,
            alignment: .center,
            in: ctx
        )
        drawText("KM/H", at: CGPoint(x: 545, y: 266), font: FighterHUDTheme.font(.boldDisplay, size: 16), color: orange, alignment: .left, in: ctx)

        // 4. 右侧实时功率 / 峰值（严格位于九号右上安全区 y=272 以下与底栏分隔线 y=368 之间）
        if let p = state.powerWatts {
            drawText(p < -20 ? "动能回收" : "实时功率", at: CGPoint(x: 642, y: 278), font: FighterHUDTheme.font(.semiboldUI, size: 12), color: FighterHUDTheme.hudLabelGray, alignment: .left, in: ctx)
            drawText("\(p) W", at: CGPoint(x: 642, y: 296), font: FighterHUDTheme.font(.boldDisplay, size: 30), color: p < -20 ? emerald : orange, alignment: .left, in: ctx)
            drawText("峰值 \(state.peakPowerWatts) W", at: CGPoint(x: 642, y: 336), font: FighterHUDTheme.font(.semiboldUI, size: 13), color: FighterHUDTheme.hudSoftWhite, alignment: .left, in: ctx)
        } else {
            drawText("纵向加速", at: CGPoint(x: 642, y: 278), font: FighterHUDTheme.font(.semiboldUI, size: 12), color: FighterHUDTheme.hudLabelGray, alignment: .left, in: ctx)
            drawText(String(format: "%+.2f G", state.longitudinalG), at: CGPoint(x: 642, y: 296), font: FighterHUDTheme.font(.boldDisplay, size: 28), color: orange, alignment: .left, in: ctx)
        }

        // 5. 底部锐利橙红分隔线与四联数据条
        ctx.setFillColor(orange.copy(alpha: 0.55) ?? orange)
        ctx.fill(CGRect(x: 48, y: 368, width: 752, height: 2))

        let socStr = state.socPercent.map { "\($0)%" } ?? "--%"
        let rangeStr = state.estimatedRangeKm.map { String(format: "%.0f km", $0) } ?? "-- km"
        drawKeyValuePair(label: "本次极速", value: String(format: "%.0f km/h", state.maxSpeedKmh), x: 54, y: 388, valueColor: FighterHUDTheme.hudWhite, align: .left, in: ctx)
        drawKeyValuePair(label: "平均车速", value: String(format: "%.1f km/h", state.avgSpeedKmh), x: 244, y: 388, valueColor: FighterHUDTheme.hudSoftWhite, align: .left, in: ctx)
        drawKeyValuePair(label: "单次里程", value: String(format: "%.1f km", state.tripDistanceKm), x: 438, y: 388, valueColor: orange, align: .left, in: ctx)
        drawKeyValuePair(label: "电量 / 续航", value: "\(socStr) · \(rangeStr)", x: 794, y: 388, valueColor: emerald, align: .right, in: ctx)
    }

    private func drawArcStroke(center: CGPoint, radius: CGFloat, startAngle: CGFloat, endAngle: CGFloat, color: CGColor, width: CGFloat, in ctx: CGContext) {
        guard abs(endAngle - startAngle) > 0.001 else { return }
        ctx.saveGState()
        ctx.setStrokeColor(color)
        ctx.setLineWidth(width)
        ctx.setLineCap(.round)
        ctx.addArc(center: center, radius: radius, startAngle: startAngle, endAngle: endAngle, clockwise: false)
        ctx.strokePath()
        ctx.restoreGState()
    }

    private func drawInlineGBar(g: Double, centerX: CGFloat, centerY: CGFloat, halfWidth: CGFloat, in ctx: CGContext) {
        let rail = CGRect(x: centerX - halfWidth, y: centerY - 3, width: halfWidth * 2, height: 6)
        ctx.addPath(CGPath(roundedRect: rail, cornerWidth: 3, cornerHeight: 3, transform: nil))
        ctx.setFillColor(FighterHUDTheme.cgColor(0x1E2838))
        ctx.fillPath()

        let norm = CGFloat(min(1.0, max(-1.0, g / 0.65)))
        if abs(norm) > 0.02 {
            let w = abs(norm) * halfWidth
            let rect = norm > 0
                ? CGRect(x: centerX, y: centerY - 3, width: w, height: 6)
                : CGRect(x: centerX - w, y: centerY - 3, width: w, height: 6)
            let col = norm > 0 ? FighterHUDTheme.hudCyan : FighterHUDTheme.hudCrimson
            ctx.addPath(CGPath(roundedRect: rect, cornerWidth: 3, cornerHeight: 3, transform: nil))
            ctx.setFillColor(col)
            ctx.fillPath()
        }
        ctx.setFillColor(FighterHUDTheme.hudWhite)
        ctx.fill(CGRect(x: centerX - 1, y: centerY - 5, width: 2, height: 10))
    }
}
