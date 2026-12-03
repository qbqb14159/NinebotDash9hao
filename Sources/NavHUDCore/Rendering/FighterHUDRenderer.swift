import CoreGraphics
import CoreText
import CoreVideo
import Foundation
import ImageIO

/// 多皮肤「九号 5 寸仪表 HUD」离屏渲染引擎：
/// - 基准画布 848×480（5 寸九号全彩仪表像素级排版），支持等比缩放至 1024×600（7 寸）与手机预览画布
/// - 8 套皮肤（6 套带主题化小地图导航 + 2 套纯表盘超跑）均严格保留九号原生顶部状态栏与右上悬浮卡片零遮挡纯黑避让区
/// - 在 NinebotDash 战机导航基础上专项新增独立「纵向加减速动态指示条 + G 值 / m/s² 读数」，与掠翼功率光刃各司其职
/// - 同时支持输出 `CVPixelBuffer`（直连 VideoToolbox H.264 硬件编码）和 `CGImage` / PNG（SwiftUI 实时预览与截图）
public final class FighterHUDRenderer: @unchecked Sendable {
    static let timeFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "HH:mm"
        return df
    }()

    let colorSpace = CGColorSpaceCreateDeviceRGB()

    // 按分辨率缓存 CVPixelBufferPool，避免投屏每帧重复创建/释放 IOSurface
    private struct PoolKey: Hashable {
        let width: Int
        let height: Int
    }
    private let poolLock = NSLock()
    private var pixelBufferPools: [PoolKey: CVPixelBufferPool] = [:]

    /// 运行期异常文本哨兵回调（themeTag, rawText），命中 NaN / Inf 时自动上报诊断中心并拦截上屏
    public var onRenderAnomaly: ((String, String) -> Void)?
    /// 单元测试文本观测钩子（生产环境为 nil，零开销）
    public var textCaptureHandler: ((String) -> Void)?

    private static let invalidNumericRegex = try! NSRegularExpression(
        pattern: #"(?:^|(?<=[^A-Za-z]))[-+]?(?:[Nn][Aa][Nn]|[Ii][Nn][Ff](?:[Ii][Nn][Ii][Tt][Yy])?)(?=$|[\s|·/°%℃]|[WwVvAaGg](?=$|[^A-Za-z]))"#
    )

    /// 过滤渲染层意外流入的 NaN / Inf 数值文本，防止异常字符直接投屏到车机
    public static func sanitizeDisplayText(_ text: String) -> (text: String, hadAnomaly: Bool) {
        let lower = text.lowercased()
        guard lower.contains("nan") || lower.contains("inf") else {
            return (text, false)
        }
        let ns = text as NSString
        let fullRange = NSRange(location: 0, length: ns.length)
        guard invalidNumericRegex.firstMatch(in: text, range: fullRange) != nil else {
            return (text, false)
        }
        let cleaned = invalidNumericRegex.stringByReplacingMatches(in: text, range: fullRange, withTemplate: "--")
        return (cleaned, true)
    }

    public init() {}

    private func dequeuePooledPixelBuffer(width: Int, height: Int) -> CVPixelBuffer? {
        let key = PoolKey(width: width, height: height)
        poolLock.lock()
        var pool = pixelBufferPools[key]
        if pool == nil {
            let poolAttrs: [CFString: Any] = [
                kCVPixelBufferPoolMinimumBufferCountKey: 3
            ]
            let bufferAttrs: [CFString: Any] = [
                kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey: width,
                kCVPixelBufferHeightKey: height,
                kCVPixelBufferCGImageCompatibilityKey: true,
                kCVPixelBufferCGBitmapContextCompatibilityKey: true,
                kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary
            ]
            var created: CVPixelBufferPool?
            if CVPixelBufferPoolCreate(
                kCFAllocatorDefault,
                poolAttrs as CFDictionary,
                bufferAttrs as CFDictionary,
                &created
            ) == kCVReturnSuccess, let created {
                pixelBufferPools[key] = created
                pool = created
            }
        }
        poolLock.unlock()

        guard let activePool = pool else { return nil }
        var buffer: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, activePool, &buffer) == kCVReturnSuccess else {
            return nil
        }
        return buffer
    }

    // MARK: - Public Render Targets

    /// 渲染为 `CVPixelBuffer`（BGRA32，供 VideoToolbox 硬件 H.264 编码直传九号 5 寸 / 7 寸仪表）
    public func renderPixelBuffer(state: HUDRenderState, width: Int, height: Int) -> CVPixelBuffer? {
        var pixelBuffer = dequeuePooledPixelBuffer(width: width, height: height)
        if pixelBuffer == nil {
            let ioSurfaceAttrs: [CFString: Any] = [
                kCVPixelBufferCGImageCompatibilityKey: true,
                kCVPixelBufferCGBitmapContextCompatibilityKey: true,
                kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary
            ]
            var status = CVPixelBufferCreate(
                kCFAllocatorDefault,
                width,
                height,
                kCVPixelFormatType_32BGRA,
                ioSurfaceAttrs as CFDictionary,
                &pixelBuffer
            )
            if status != kCVReturnSuccess || pixelBuffer == nil {
                let fallbackAttrs: [CFString: Any] = [
                    kCVPixelBufferCGImageCompatibilityKey: true,
                    kCVPixelBufferCGBitmapContextCompatibilityKey: true
                ]
                status = CVPixelBufferCreate(
                    kCFAllocatorDefault,
                    width,
                    height,
                    kCVPixelFormatType_32BGRA,
                    fallbackAttrs as CFDictionary,
                    &pixelBuffer
                )
            }
            guard status == kCVReturnSuccess else { return nil }
        }
        guard let buffer = pixelBuffer else { return nil }

        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }

        guard let baseAddress = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let ctx = CGContext(
            data: baseAddress,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else { return nil }

        draw(state: state, in: ctx, width: CGFloat(width), height: CGFloat(height))
        return buffer
    }

    /// 渲染为 `CGImage`（供 SwiftUI 预览与单测像素检查）
    public func renderImage(state: HUDRenderState, size: DashboardScreenSize = .fiveInch) -> CGImage? {
        renderImage(state: state, width: size.pixelWidth, height: size.pixelHeight)
    }

    public func renderImage(state: HUDRenderState, width: Int, height: Int) -> CGImage? {
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        draw(state: state, in: ctx, width: CGFloat(width), height: CGFloat(height))
        return ctx.makeImage()
    }

    /// 渲染并编码为 PNG（用于离线视觉核验与诊断导出）
    public func renderPNGData(state: HUDRenderState, size: DashboardScreenSize = .fiveInch) -> Data? {
        guard let image = renderImage(state: state, size: size) else { return nil }
        let mutable = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(mutable, "public.png" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return mutable as Data
    }

    // MARK: - Master Draw Pipeline (Normalized 848×480 Top-Down Coordinate Space)

    public func draw(state: HUDRenderState, in ctx: CGContext, width: CGFloat, height: CGFloat) {
        ctx.saveGState()
        defer { ctx.restoreGState() }

        // 1. 纯黑底板
        ctx.setFillColor(FighterHUDTheme.pureBlack)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

        // 2. 映射到 top-left 原点 848×480 设计坐标系
        ctx.translateBy(x: 0, y: height)
        ctx.scaleBy(x: width / FighterHUDTheme.baseWidth, y: -(height / FighterHUDTheme.baseHeight))
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)

        // 3. 按当前主题渲染主画面（统一 848×480 坐标系，共 21 套皮肤）
        Thread.current.threadDictionary["nhud.activeThemeTag"] = state.themeStyle.rawValue
        defer { Thread.current.threadDictionary.removeObject(forKey: "nhud.activeThemeTag") }
        switch state.themeStyle {
        case .fighterNav:
            drawCenterAmbientGlow(state: state, in: ctx)
            if state.shouldShowNavWindow {
                drawLeftNavigationViewport(state: state, in: ctx)
            }
            if state.safeAreaMode == .phoneStandalone {
                drawRightStandaloneBMSPod(state: state, in: ctx)
            }
            drawCenterSpeedCockpit(state: state, in: ctx)
            drawAccelerationHUDStrip(state: state, in: ctx)
            drawSweptWingPowerBlade(state: state, in: ctx)
            drawBottomTelemetryPods(state: state, in: ctx)
        case .gtCockpit:
            drawGTCockpitNavTheme(state: state, in: ctx)
        case .bmwMSport:
            drawBMWMSportTheme(state: state, in: ctx)
        case .ducatiTrack:
            drawDucatiTrackTheme(state: state, in: ctx)
        case .kinetikRed:
            drawKinetikRedTheme(state: state, in: ctx)
        case .daylightPro:
            drawDaylightProTheme(state: state, in: ctx)
        case .pureGT:
            drawPureGTTheme(state: state, in: ctx)
        case .scuderiaYellow:
            drawScuderiaYellowTheme(state: state, in: ctx)
        case .warpTunnel:
            drawWarpTunnelTheme(state: state, in: ctx)
        case .bladeSport:
            drawBladeSportTheme(state: state, in: ctx)
        case .apexDial:
            drawApexDialTheme(state: state, in: ctx)
        case .cyberSport:
            drawCyberSportTheme(state: state, in: ctx)
        case .hyperdrive:
            drawHyperdriveTheme(state: state, in: ctx)
        case .interstellarWarp:
            drawInterstellarWarpTheme(state: state, in: ctx)
        case .classicTwinDial:
            drawClassicTwinDialTheme(state: state, in: ctx)
        case .moon:
            drawMoonTheme(state: state, in: ctx)
        case .lightDots:
            drawLightDotsTheme(state: state, in: ctx)
        case .pocketArcade:
            drawPocketArcadeTheme(state: state, in: ctx)
        case .coinOp:
            drawCoinOpTheme(state: state, in: ctx)
        case .windline:
            drawWindlineTheme(state: state, in: ctx)
        case .orbitalPost:
            drawOrbitalPostTheme(state: state, in: ctx)
        }

        // 3.4 全主题统一左上角高德导航窗（无内建专属小地图的主题按 navWindowMode 统一叠加）
        if !state.themeStyle.hasBuiltInStyledMiniMap && state.shouldShowNavWindow {
            drawHotPlugNavOverlay(state: state, in: ctx)
        }

        // 3.5 高德天气下雨提醒无框横幅（12 秒渐隐 / 10 分钟复现，严格避让顶栏、左上导航窗与右上九号悬浮卡）
        let weatherBannerAlpha = state.weatherState.bannerAlpha(at: state.nowUptime)
        if weatherBannerAlpha > 0.01 {
            drawWeatherAlertBanner(state.weatherState, alpha: CGFloat(weatherBannerAlpha), state: state, in: ctx)
        }

        // 3.6 原厂胎压/胎温紧凑无框副条（仅在开启开关且收到实车有效传感器数据时绘制，无传感器零像素占位）
        if let tp = state.tirePressure, tp.hasSamples {
            drawCompactTirePressureStrip(tp, state: state, yOffset: weatherBannerAlpha > 0.01 ? 78 : 50, in: ctx)
        }

        // 3.7 全主题通用「实时功率波形浮窗」（默认关闭，严格位于九号右上安全区下方）
        if state.showPowerWaveformCard {
            drawPowerWaveformOverlay(state: state, in: ctx)
        }

        // 4. 硬安全区守卫：九号避让模式下强制清理顶部原生栏与右上悬浮卡区域，确保全主题零像素越界
        if state.safeAreaMode == .ninebotAvoidance {
            ctx.setFillColor(FighterHUDTheme.pureBlack)
            ctx.fill(CGRect(x: 0, y: 0, width: FighterHUDTheme.baseWidth, height: FighterHUDTheme.ninebotTopSafeHeight))
            ctx.fill(FighterHUDTheme.ninebotTopRightSafeRect)
        }
    }

    // MARK: - Ambient Glow

    private func drawWeatherAlertBanner(_ weather: WeatherHUDState, alpha: CGFloat, state: HUDRenderState, in ctx: CGContext) {
        let bannerRect = CGRect(x: 236, y: 48, width: 372, height: 24)
        let isLight = state.themeStyle.prefersLightMap
        let isHeavy = weather.liveWeather.contains("暴雨") || weather.liveWeather.contains("雷") || weather.liveWeather.contains("冰雹") || weather.alertText.contains("暴雨")

        ctx.saveGState()
        ctx.setAlpha(alpha)

        let bgColor: CGColor
        if isHeavy {
            bgColor = FighterHUDTheme.cgColor(0xD97706, alpha: 0.90)
        } else if isLight {
            bgColor = FighterHUDTheme.cgColor(0x0284C7, alpha: 0.90)
        } else {
            bgColor = FighterHUDTheme.cgColor(0x0C4A6E, alpha: 0.88)
        }
        let path = CGPath(roundedRect: bannerRect, cornerWidth: 12, cornerHeight: 12, transform: nil)
        ctx.addPath(path)
        ctx.setFillColor(bgColor)
        ctx.fillPath()

        ctx.addPath(path)
        ctx.setStrokeColor(FighterHUDTheme.cgColor(isHeavy ? 0xFDE047 : 0x38BDF8, alpha: 0.72))
        ctx.setLineWidth(1.0)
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

    private func drawCompactTirePressureStrip(_ tp: TirePressureReading, state: HUDRenderState, yOffset: CGFloat = 50, in ctx: CGContext) {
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
        let isLight = state.themeStyle.prefersLightMap
        let pillRect = CGRect(x: 294, y: yOffset, width: 260, height: 22)

        ctx.saveGState()
        let bgColor: CGColor
        if isAlert {
            bgColor = FighterHUDTheme.cgColor(0xDC2626, alpha: 0.85)
        } else if isLight {
            bgColor = FighterHUDTheme.cgColor(0x0F172A, alpha: 0.10)
        } else {
            bgColor = FighterHUDTheme.cgColor(0x0B1220, alpha: 0.72)
        }
        let path = CGPath(roundedRect: pillRect, cornerWidth: 11, cornerHeight: 11, transform: nil)
        ctx.addPath(path)
        ctx.setFillColor(bgColor)
        ctx.fillPath()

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

    private func drawCenterAmbientGlow(state: HUDRenderState, in ctx: CGContext) {
        ctx.saveGState()
        // 裁切至中央区域，确保绝不溢出到右上角九号悬浮卡区域
        ctx.clip(to: CGRect(x: 230, y: 46, width: 384, height: 232))
        let glowColor = state.isRedline
            ? FighterHUDTheme.cgColor(0xFF1F4B, alpha: 0.20)
            : FighterHUDTheme.cgColor(0x00C8FF, alpha: 0.10)
        let colors = [glowColor, FighterHUDTheme.cgColor(0x000000, alpha: 0)] as CFArray
        if let gradient = CGGradient(colorsSpace: colorSpace, colors: colors, locations: [0, 1]) {
            let center = CGPoint(x: 424, y: 158)
            ctx.drawRadialGradient(gradient, startCenter: center, startRadius: 8, endCenter: center, endRadius: 175, options: [])
        }
        ctx.restoreGState()
    }

    // MARK: - Left Navigation Viewport

    private func drawLeftNavigationViewport(state: HUDRenderState, in ctx: CGContext) {
        let rect = FighterHUDTheme.leftNavRect

        // 顶部无框航电边角微发光短横线
        ctx.saveGState()
        ctx.setFillColor(FighterHUDTheme.cgColor(0x00E5FF, alpha: 0.72))
        ctx.setShadow(offset: .zero, blur: 5, color: FighterHUDTheme.cgColor(0x00E5FF, alpha: 0.65))
        ctx.fill(CGRect(x: rect.minX + 4, y: rect.minY, width: 32, height: 2.2))
        ctx.fill(CGRect(x: rect.maxX - 36, y: rect.minY, width: 32, height: 2.2))
        ctx.restoreGState()

        if state.navDisplayMode == .simpleArrow && state.navState.isNavigating {
            drawSimpleNavViewport(state: state, rect: rect, in: ctx)
            return
        }

        // 暗黑街景 / 自由巡航战术雷达卡片底板
        ctx.saveGState()
        let cardRect = CGRect(x: rect.minX, y: rect.minY + 6, width: rect.width, height: rect.height - 6)
        let cardPath = CGPath(roundedRect: cardRect, cornerWidth: 14, cornerHeight: 14, transform: nil)
        ctx.addPath(cardPath)
        ctx.clip()

        // 渐变底色（上部近黑，中下部深海午夜蓝）
        let bgColors = [
            FighterHUDTheme.cgColor(0x030710, alpha: 0.96),
            FighterHUDTheme.cgColor(0x061020, alpha: 0.96)
        ] as CFArray
        if let grad = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0, 1]) {
            ctx.drawLinearGradient(
                grad,
                start: CGPoint(x: cardRect.midX, y: cardRect.minY),
                end: CGPoint(x: cardRect.midX, y: cardRect.maxY),
                options: []
            )
        }

        // 1. 地图或雷达视口区域（含地图旋转、电光路线、战术雷达圈、战机箭头与红 N）
        let mapRect = CGRect(x: cardRect.minX, y: cardRect.minY + 58, width: cardRect.width, height: cardRect.height - 58)
        drawMapOrRadarArea(state: state, rect: mapRect, in: ctx)

        // 顶部渐暗遮罩，让转向大字与路名清晰浮现
        let topFade = [
            FighterHUDTheme.cgColor(0x000000, alpha: 0.95),
            FighterHUDTheme.cgColor(0x000000, alpha: 0.65),
            FighterHUDTheme.cgColor(0x000000, alpha: 0.0)
        ] as CFArray
        if let grad = CGGradient(colorsSpace: colorSpace, colors: topFade, locations: [0, 0.55, 1]) {
            ctx.drawLinearGradient(
                grad,
                start: CGPoint(x: cardRect.midX, y: cardRect.minY),
                end: CGPoint(x: cardRect.midX, y: cardRect.minY + 76),
                options: []
            )
        }

        // 底部渐暗遮罩，突出剩余里程与 ETA
        let bottomFade = [
            FighterHUDTheme.cgColor(0x000000, alpha: 0.0),
            FighterHUDTheme.cgColor(0x000000, alpha: 0.88)
        ] as CFArray
        if let grad = CGGradient(colorsSpace: colorSpace, colors: bottomFade, locations: [0, 1]) {
            ctx.drawLinearGradient(
                grad,
                start: CGPoint(x: cardRect.midX, y: cardRect.maxY - 34),
                end: CGPoint(x: cardRect.midX, y: cardRect.maxY),
                options: []
            )
        }

        // 2. 顶部大字转向箭头 + 距离 + 路名
        let nav = state.navState
        if nav.isNavigating {
            drawManeuverIcon(
                nav.maneuver,
                in: CGRect(x: cardRect.minX + 6, y: cardRect.minY + 12, width: 34, height: 34),
                lineWidth: 4.2,
                color: nav.isOffRoute ? FighterHUDTheme.hudAmber : FighterHUDTheme.hudCyan,
                in: ctx
            )
            drawText(
                nav.isOffRoute ? "偏航重算" : nav.formattedTurnDistance,
                at: CGPoint(x: cardRect.minX + 46, y: cardRect.minY + 6),
                font: FighterHUDTheme.font(.boldDisplay, size: 25),
                color: nav.isOffRoute ? FighterHUDTheme.hudAmber : FighterHUDTheme.hudWhite,
                alignment: .left,
                maxWidth: cardRect.width - 52,
                in: ctx
            )
            let subtitle = nav.roadName.isEmpty ? nav.actionText : "\(nav.maneuver.chineseVerb) \(nav.roadName)"
            drawText(
                subtitle,
                at: CGPoint(x: cardRect.minX + 46, y: cardRect.minY + 37),
                font: FighterHUDTheme.font(.semiboldUI, size: 13.5),
                color: FighterHUDTheme.hudSoftWhite,
                alignment: .left,
                maxWidth: cardRect.width - 50,
                in: ctx
            )

            // 底部剩余里程与 ETA
            drawText(
                nav.formattedRemainingDistance,
                at: CGPoint(x: cardRect.minX + 8, y: cardRect.maxY - 22),
                font: FighterHUDTheme.font(.boldDisplay, size: 13),
                color: FighterHUDTheme.hudWhite,
                alignment: .left,
                in: ctx
            )
            drawText(
                nav.isWeakNetwork ? "弱网雷达" : nav.formattedETA,
                at: CGPoint(x: cardRect.maxX - 8, y: cardRect.maxY - 22),
                font: FighterHUDTheme.font(.boldDisplay, size: 13),
                color: nav.isWeakNetwork ? FighterHUDTheme.hudAmber : FighterHUDTheme.hudCyan,
                alignment: .right,
                in: ctx
            )
        } else {
            // 自由巡航模式（严格复刻 navhud-redline.jpg 左侧战术雷达风格）
            drawManeuverIcon(
                .straight,
                in: CGRect(x: cardRect.minX + 8, y: cardRect.minY + 12, width: 28, height: 32),
                lineWidth: 3.8,
                color: FighterHUDTheme.hudCyan,
                in: ctx
            )
            drawText(
                "自由巡航",
                at: CGPoint(x: cardRect.minX + 44, y: cardRect.minY + 8),
                font: FighterHUDTheme.font(.boldDisplay, size: 23),
                color: FighterHUDTheme.hudWhite,
                alignment: .left,
                in: ctx
            )
            let headingInt = Int(((state.headingDegrees.truncatingRemainder(dividingBy: 360)) + 360).truncatingRemainder(dividingBy: 360).rounded())
            drawText(
                "航向 \(state.compassCardinal) \(headingInt)°",
                at: CGPoint(x: cardRect.minX + 44, y: cardRect.minY + 37),
                font: FighterHUDTheme.font(.semiboldUI, size: 13.5),
                color: FighterHUDTheme.hudSoftWhite,
                alignment: .left,
                in: ctx
            )

            drawText(
                state.cyclingRouteMode.title,
                at: CGPoint(x: cardRect.minX + 8, y: cardRect.maxY - 22),
                font: FighterHUDTheme.font(.semiboldUI, size: 12),
                color: FighterHUDTheme.hudSoftWhite,
                alignment: .left,
                in: ctx
            )
            drawText(
                "待设导航",
                at: CGPoint(x: cardRect.maxX - 8, y: cardRect.maxY - 22),
                font: FighterHUDTheme.font(.mediumUI, size: 12),
                color: FighterHUDTheme.hudLabelGray,
                alignment: .right,
                in: ctx
            )
        }

        ctx.restoreGState()
    }

    private func drawSimpleNavViewport(state: HUDRenderState, rect: CGRect, in ctx: CGContext) {
        let nav = state.navState
        let centerX = rect.midX

        // 超大发光转向箭头（纯黑背景，参考 navhud-simple.jpg）
        ctx.saveGState()
        let glowColors = [
            FighterHUDTheme.cgColor(0x00E5FF, alpha: 0.22),
            FighterHUDTheme.cgColor(0x00E5FF, alpha: 0.0)
        ] as CFArray
        if let grad = CGGradient(colorsSpace: colorSpace, colors: glowColors, locations: [0, 1]) {
            let glowCenter = CGPoint(x: centerX, y: rect.minY + 62)
            ctx.drawRadialGradient(grad, startCenter: glowCenter, startRadius: 6, endCenter: glowCenter, endRadius: 56, options: [])
        }
        ctx.restoreGState()

        drawManeuverIcon(
            nav.maneuver,
            in: CGRect(x: centerX - 34, y: rect.minY + 26, width: 68, height: 68),
            lineWidth: 7.5,
            color: nav.isOffRoute ? FighterHUDTheme.hudAmber : FighterHUDTheme.hudCyan,
            in: ctx
        )

        drawText(
            nav.isOffRoute ? "偏航重算" : nav.formattedTurnDistance,
            at: CGPoint(x: centerX, y: rect.minY + 108),
            font: FighterHUDTheme.font(.boldDisplay, size: 34),
            color: FighterHUDTheme.hudWhite,
            alignment: .center,
            in: ctx
        )

        // 精致青色分隔线
        ctx.saveGState()
        ctx.setFillColor(FighterHUDTheme.cgColor(0x00E5FF, alpha: 0.22))
        ctx.fill(CGRect(x: centerX - 50, y: rect.minY + 158, width: 100, height: 1.2))
        ctx.restoreGState()

        drawText(
            nav.formattedRemainingDistance,
            at: CGPoint(x: centerX, y: rect.minY + 168),
            font: FighterHUDTheme.font(.boldDisplay, size: 22),
            color: FighterHUDTheme.hudCyan,
            alignment: .center,
            in: ctx
        )
    }

    private func drawMapOrRadarArea(state: HUDRenderState, rect: CGRect, in ctx: CGContext) {
        ctx.saveGState()
        ctx.clip(to: rect)

        let nav = state.navState
        let riderPt = CGPoint(x: rect.midX, y: rect.minY + rect.height * 0.64)
        let headingRad = CGFloat(state.headingDegrees * .pi / 180.0)

        if nav.isNavigating && !nav.isWeakNetwork, let mapImage = nav.mapSnapshotImage {
            // 绘制航向朝上的暗黑街景底图
            ctx.saveGState()
            ctx.translateBy(x: riderPt.x, y: riderPt.y)
            ctx.rotate(by: -headingRad)
            // 补偿外层 Y 轴翻转，保证地图文字正向可读
            ctx.scaleBy(x: 1, y: -1)
            let drawSize: CGFloat = 290
            ctx.draw(mapImage, in: CGRect(x: -drawSize / 2, y: -drawSize / 2, width: drawSize, height: drawSize))
            ctx.restoreGState()
        } else {
            // 战术雷达罗盘背景（自由巡航或弱网自动降级）
            drawTacticalRadarGrid(center: riderPt, headingRad: headingRad, animationTime: state.animationTime, isNavigating: nav.isNavigating, in: ctx)
        }

        // 若处于导航中，叠加高对比发光青色矢量路线
        if nav.isNavigating, let origin = nav.currentLocationGCJ02, nav.upcomingPolylineGCJ02.count >= 2 {
            let mpp = max(0.5, nav.mapMetersPerPixel)
            var points: [CGPoint] = []
            for coord in nav.upcomingPolylineGCJ02 {
                let offset = CoordinateTransform.localOffsetMeters(from: origin, to: coord)
                // 旋转到航向朝上（前方为 -Y，右侧为 +X）
                let cosH = cos(Double(headingRad))
                let sinH = sin(Double(headingRad))
                let rightMeters = offset.east * cosH - offset.north * sinH
                let forwardMeters = offset.east * sinH + offset.north * cosH
                let px = riderPt.x + CGFloat(rightMeters / mpp)
                let py = riderPt.y - CGFloat(forwardMeters / mpp)
                points.append(CGPoint(x: px, y: py))
            }

            if points.count >= 2 {
                ctx.saveGState()
                let routePath = CGMutablePath()
                routePath.move(to: points[0])
                for pt in points.dropFirst() {
                    routePath.addLine(to: pt)
                }
                ctx.setLineCap(.round)
                ctx.setLineJoin(.round)

                // 外层霓虹泛光
                ctx.addPath(routePath)
                ctx.setStrokeColor(FighterHUDTheme.cgColor(0x00E5FF, alpha: 0.35))
                ctx.setLineWidth(11)
                ctx.setShadow(offset: .zero, blur: 10, color: FighterHUDTheme.cgColor(0x00E5FF, alpha: 0.85))
                ctx.strokePath()

                // 主青色电光带
                ctx.addPath(routePath)
                ctx.setStrokeColor(FighterHUDTheme.hudCyan)
                ctx.setLineWidth(5.5)
                ctx.strokePath()

                // 内芯冰白高亮
                ctx.addPath(routePath)
                ctx.setStrokeColor(FighterHUDTheme.cgColor(0xE0FFFF, alpha: 0.95))
                ctx.setLineWidth(2.2)
                ctx.strokePath()
                ctx.restoreGState()
            }
        }

        // 红色指北标记 N（随车头航向实时旋转）
        let northRadius: CGFloat = 54
        let northX = riderPt.x - sin(headingRad) * northRadius
        let northY = riderPt.y - cos(headingRad) * northRadius
        drawText(
            "N",
            at: CGPoint(x: northX, y: northY - 6),
            font: FighterHUDTheme.font(.boldDisplay, size: 12),
            color: FighterHUDTheme.hudCrimson,
            alignment: .center,
            in: ctx
        )

        // 战机机头光标（白色内芯 + 发光青色描边）
        drawFighterCursor(at: riderPt, in: ctx)

        ctx.restoreGState()
    }

    private func drawTacticalRadarGrid(center: CGPoint, headingRad: CGFloat, animationTime: TimeInterval, isNavigating: Bool, in ctx: CGContext) {
        ctx.saveGState()

        // 同心雷达距离环
        ctx.setStrokeColor(FighterHUDTheme.cgColor(0x00D8FF, alpha: 0.22))
        ctx.setLineWidth(1.0)
        for radius in [CGFloat(36), CGFloat(72), CGFloat(108)] {
            ctx.addArc(center: center, radius: radius, startAngle: .pi * 1.12, endAngle: .pi * 1.88, clockwise: false)
            ctx.strokePath()
        }

        // 旋转十字方位线
        ctx.saveGState()
        ctx.translateBy(x: center.x, y: center.y)
        ctx.rotate(by: -headingRad)
        ctx.setStrokeColor(FighterHUDTheme.cgColor(0x00C8FF, alpha: 0.14))
        ctx.setLineWidth(1.0)
        ctx.move(to: CGPoint(x: -120, y: 0))
        ctx.addLine(to: CGPoint(x: 120, y: 0))
        ctx.move(to: CGPoint(x: 0, y: -120))
        ctx.addLine(to: CGPoint(x: 0, y: 120))
        ctx.strokePath()
        ctx.restoreGState()

        // 前方柔和扇形扫描光束
        let sway = CGFloat(sin(animationTime * 1.4)) * (isNavigating ? 0.04 : 0.12)
        let beamAngle = -CGFloat.pi / 2 + sway
        let beamPath = CGMutablePath()
        beamPath.move(to: center)
        beamPath.addArc(center: center, radius: 64, startAngle: beamAngle - 0.34, endAngle: beamAngle + 0.34, clockwise: false)
        beamPath.closeSubpath()

        ctx.saveGState()
        ctx.addPath(beamPath)
        ctx.clip()
        let wedgeColors = [
            FighterHUDTheme.cgColor(0x00E5FF, alpha: 0.30),
            FighterHUDTheme.cgColor(0x00E5FF, alpha: 0.0)
        ] as CFArray
        if let grad = CGGradient(colorsSpace: colorSpace, colors: wedgeColors, locations: [0, 1]) {
            ctx.drawRadialGradient(grad, startCenter: center, startRadius: 4, endCenter: center, endRadius: 64, options: [])
        }
        ctx.restoreGState()

        ctx.restoreGState()
    }

    private func drawFighterCursor(at center: CGPoint, in ctx: CGContext) {
        ctx.saveGState()
        let path = CGMutablePath()
        path.move(to: CGPoint(x: center.x, y: center.y - 14))
        path.addLine(to: CGPoint(x: center.x + 10, y: center.y + 10))
        path.addLine(to: CGPoint(x: center.x, y: center.y + 5))
        path.addLine(to: CGPoint(x: center.x - 10, y: center.y + 10))
        path.closeSubpath()

        ctx.setShadow(offset: .zero, blur: 8, color: FighterHUDTheme.hudCyan)
        ctx.addPath(path)
        ctx.setFillColor(FighterHUDTheme.hudWhite)
        ctx.fillPath()

        ctx.addPath(path)
        ctx.setStrokeColor(FighterHUDTheme.hudCyan)
        ctx.setLineWidth(2.0)
        ctx.strokePath()
        ctx.restoreGState()
    }

    // MARK: - Right Standalone BMS Pod (Only in Phone Standalone Mode)

    func drawRightStandaloneBMSPod(state: HUDRenderState, in ctx: CGContext) {
        let rect = FighterHUDTheme.rightStandalonePodRect

        // 顶部对称航电微发光短横线
        ctx.saveGState()
        let accent = state.bmsHasAlarm ? FighterHUDTheme.hudCrimson : FighterHUDTheme.hudCyan
        ctx.setFillColor(accent.copy(alpha: 0.72) ?? accent)
        ctx.setShadow(offset: .zero, blur: 5, color: accent)
        ctx.fill(CGRect(x: rect.minX + 4, y: rect.minY, width: 32, height: 2.2))
        ctx.fill(CGRect(x: rect.maxX - 36, y: rect.minY, width: 32, height: 2.2))
        ctx.restoreGState()

        let cardRect = CGRect(x: rect.minX, y: rect.minY + 6, width: rect.width, height: rect.height - 6)
        ctx.saveGState()
        let cardPath = CGPath(roundedRect: cardRect, cornerWidth: 14, cornerHeight: 14, transform: nil)
        ctx.addPath(cardPath)
        ctx.setFillColor(FighterHUDTheme.cgColor(0x060E1C, alpha: 0.92))
        ctx.fillPath()
        ctx.addPath(cardPath)
        ctx.setStrokeColor(FighterHUDTheme.cgColor(0x00E5FF, alpha: 0.16))
        ctx.setLineWidth(1.0)
        ctx.strokePath()

        drawText(
            state.bmsConnected ? "YYBMS 电池遥测" : "YYBMS 未连接",
            at: CGPoint(x: cardRect.minX + 12, y: cardRect.minY + 10),
            font: FighterHUDTheme.font(.boldDisplay, size: 13.5),
            color: state.bmsHasAlarm ? FighterHUDTheme.hudCrimson : FighterHUDTheme.hudCyan,
            alignment: .left,
            in: ctx
        )

        let currentText = state.currentAmps.map { String(format: "%+.1f A", $0) } ?? "-- A"
        let mosText = state.mosTemperatureC.map { String(format: "%.0f°C", $0) } ?? "--°C"
        let battText = state.maxBatteryTemperatureC.map { String(format: "%.0f°C", $0) } ?? "--°C"
        let deltaText = state.cellDeltaVolts.map { String(format: "%.0f mV", $0 * 1000) } ?? "-- mV"

        let rows: [(String, String, CGColor)] = [
            ("实时电流", currentText, (state.currentAmps ?? 0) < -0.5 ? FighterHUDTheme.hudEmerald : FighterHUDTheme.hudWhite),
            ("MOS 温度", mosText, (state.mosTemperatureC ?? 0) >= 65 ? FighterHUDTheme.hudAmber : FighterHUDTheme.hudSoftWhite),
            ("电芯温度", battText, (state.maxBatteryTemperatureC ?? 0) >= 50 ? FighterHUDTheme.hudAmber : FighterHUDTheme.hudSoftWhite),
            ("单体压差", deltaText, (state.cellDeltaVolts ?? 0) >= 0.08 ? FighterHUDTheme.hudAmber : FighterHUDTheme.hudEmerald)
        ]

        for (index, row) in rows.enumerated() {
            let y = cardRect.minY + 42 + CGFloat(index) * 34
            drawText(row.0, at: CGPoint(x: cardRect.minX + 12, y: y), font: FighterHUDTheme.font(.mediumUI, size: 12), color: FighterHUDTheme.hudLabelGray, alignment: .left, in: ctx)
            drawText(row.1, at: CGPoint(x: cardRect.maxX - 12, y: y - 2), font: FighterHUDTheme.font(.boldDisplay, size: 16), color: row.2, alignment: .right, in: ctx)
        }

        // 底部保护告警状态栏
        let statusText = state.bmsHasAlarm ? (state.bmsAlarmSummary ?? "保护告警") : "状态正常 · 只读保护"
        drawText(
            statusText,
            at: CGPoint(x: cardRect.midX, y: cardRect.maxY - 22),
            font: FighterHUDTheme.font(.semiboldUI, size: 11.5),
            color: state.bmsHasAlarm ? FighterHUDTheme.hudCrimson : FighterHUDTheme.hudEmerald,
            alignment: .center,
            maxWidth: cardRect.width - 16,
            in: ctx
        )
        ctx.restoreGState()
    }

    // MARK: - Center Primary Speed Cockpit

    private func drawCenterSpeedCockpit(state: HUDRenderState, in ctx: CGContext) {
        let centerX: CGFloat = 424

        // 1. 顶部居中时间（避让 y: 0..<44 原生栏）
        let timeStr = Self.timeFormatter.string(from: state.timestamp)
        drawText(
            timeStr,
            at: CGPoint(x: centerX, y: 49),
            font: FighterHUDTheme.font(.boldDisplay, size: 18),
            color: FighterHUDTheme.hudSoftWhite,
            alignment: .center,
            in: ctx
        )

        // 若保护板触发告警，在时间下方/侧边显示紧凑红色告警徽章（仍在中央安全带内）
        if state.bmsHasAlarm {
            drawText(
                "⚠ BMS 保护告警",
                at: CGPoint(x: centerX, y: 70),
                font: FighterHUDTheme.font(.boldDisplay, size: 11),
                color: FighterHUDTheme.hudCrimson,
                alignment: .center,
                in: ctx
            )
        }

        // 2. 两侧战机垂直俯仰速度标尺（x = 258 与 x = 590）
        let speedFraction = CGFloat(min(1.0, max(0.0, state.speedKmh / Double(state.maxSpeedScale.rawValue))))
        drawVerticalPitchLadder(x: 258, isLeft: true, fraction: speedFraction, isRedline: state.isRedline, in: ctx)
        drawVerticalPitchLadder(x: 590, isLeft: false, fraction: speedFraction, isRedline: state.isRedline, in: ctx)

        // 3. 超大斜体实时速度数字
        let speedInt = Int(state.speedKmh.rounded())
        let speedText = "\(max(0, speedInt))"
        let digitColor = state.isRedline ? FighterHUDTheme.hudRedlineWhite : FighterHUDTheme.hudWhite
        let glowColor = state.isRedline
            ? FighterHUDTheme.cgColor(0xFF204E, alpha: 0.78)
            : FighterHUDTheme.cgColor(0x00D8FF, alpha: 0.36)

        ctx.saveGState()
        ctx.setShadow(offset: .zero, blur: state.isRedline ? 20 : 12, color: glowColor)
        drawText(
            speedText,
            at: CGPoint(x: centerX, y: 76),
            font: FighterHUDTheme.font(.heavyItalicDisplay, size: 132),
            color: digitColor,
            alignment: .center,
            in: ctx
        )
        ctx.restoreGState()

        // 4. KM/H 单位
        drawText(
            "K M / H",
            at: CGPoint(x: centerX, y: 215),
            font: FighterHUDTheme.font(.boldItalicUI, size: 13),
            color: state.isRedline ? FighterHUDTheme.cgColor(0xFF8FA6) : FighterHUDTheme.hudSubtext,
            alignment: .center,
            in: ctx
        )
    }

    private func drawVerticalPitchLadder(x: CGFloat, isLeft: Bool, fraction: CGFloat, isRedline: Bool, in ctx: CGContext) {
        let topY: CGFloat = 82
        let bottomY: CGFloat = 232
        let height = bottomY - topY
        let redlineBottomY = topY + height * 0.22
        let tickDir: CGFloat = isLeft ? 1 : -1

        ctx.saveGState()
        ctx.setLineCap(.round)

        // 底槽轨道（下方深灰，上方红线警告段暗红）
        ctx.setStrokeColor(FighterHUDTheme.cgColor(0x313D50))
        ctx.setLineWidth(3.0)
        ctx.move(to: CGPoint(x: x, y: bottomY))
        ctx.addLine(to: CGPoint(x: x, y: redlineBottomY))
        ctx.strokePath()

        ctx.setStrokeColor(FighterHUDTheme.cgColor(0x7A2038))
        ctx.move(to: CGPoint(x: x, y: redlineBottomY))
        ctx.addLine(to: CGPoint(x: x, y: topY))
        ctx.strokePath()

        // 水平俯仰刻度线（8 格）
        let ticks = 8
        for i in 0...ticks {
            let t = CGFloat(i) / CGFloat(ticks)
            let y = bottomY - t * height
            let isMajor = i % 2 == 0
            let len: CGFloat = isMajor ? 13 : 8
            let isLit = t <= fraction + 0.01
            let inRed = t >= 0.78

            let tickColor: CGColor
            if isLit {
                tickColor = isRedline ? FighterHUDTheme.hudCrimson : FighterHUDTheme.hudCyan
            } else if inRed {
                tickColor = FighterHUDTheme.cgColor(0x7A2038)
            } else {
                tickColor = FighterHUDTheme.cgColor(0x364458)
            }
            ctx.setStrokeColor(tickColor)
            ctx.setLineWidth(isMajor ? 2.0 : 1.3)
            ctx.move(to: CGPoint(x: x, y: y))
            ctx.addLine(to: CGPoint(x: x + tickDir * len, y: y))
            ctx.strokePath()
        }

        // 动态填充光柱
        let fillHeight = height * fraction
        if fillHeight > 1 {
            let fillTopY = bottomY - fillHeight
            let activeColor = isRedline ? FighterHUDTheme.hudCrimson : FighterHUDTheme.hudCyan
            ctx.saveGState()
            ctx.setShadow(offset: .zero, blur: 8, color: activeColor)
            ctx.setStrokeColor(activeColor)
            ctx.setLineWidth(3.6)
            ctx.move(to: CGPoint(x: x, y: bottomY))
            ctx.addLine(to: CGPoint(x: x, y: fillTopY))
            ctx.strokePath()
            ctx.restoreGState()
        }

        // 白色内指俯仰三角形游标
        let pointerY = bottomY - fillHeight
        let tipX = x + tickDir * 19
        let baseX = x + tickDir * 11
        let tri = CGMutablePath()
        tri.move(to: CGPoint(x: tipX, y: pointerY))
        tri.addLine(to: CGPoint(x: baseX, y: pointerY - 5))
        tri.addLine(to: CGPoint(x: baseX, y: pointerY + 5))
        tri.closeSubpath()
        ctx.addPath(tri)
        ctx.setFillColor(FighterHUDTheme.hudWhite)
        ctx.fillPath()

        ctx.restoreGState()
    }

    // MARK: - Dedicated Longitudinal Acceleration HUD Strip (Spec Optimization)

    private func drawAccelerationHUDStrip(state: HUDRenderState, in ctx: CGContext) {
        let centerX: CGFloat = 424
        let stripY: CGFloat = 248
        let halfBarWidth: CGFloat = 82
        let barHeight: CGFloat = 5.0

        let g = max(-1.0, min(1.0, state.longitudinalG))
        // 满量程设为 0.65G（电动车常见推背与重刹区间视觉分辨最直观）
        let normalized = CGFloat(min(1.0, max(-1.0, g / 0.65)))
        let isAccelerating = g > 0.03
        let isBraking = g < -0.03

        ctx.saveGState()

        // 左侧 BRAKE 与右侧 ACCEL 航电状态微标
        drawText(
            "BRAKE",
            at: CGPoint(x: centerX - halfBarWidth - 8, y: stripY - 5),
            font: FighterHUDTheme.font(.boldDisplay, size: 9.5),
            color: isBraking ? FighterHUDTheme.hudCrimson : FighterHUDTheme.cgColor(0x46566B),
            alignment: .right,
            in: ctx
        )
        drawText(
            "ACCEL",
            at: CGPoint(x: centerX + halfBarWidth + 8, y: stripY - 5),
            font: FighterHUDTheme.font(.boldDisplay, size: 9.5),
            color: isAccelerating ? (g > 0.35 ? FighterHUDTheme.hudAmber : FighterHUDTheme.hudCyan) : FighterHUDTheme.cgColor(0x46566B),
            alignment: .left,
            in: ctx
        )

        // 双向指示条底槽
        let railRect = CGRect(x: centerX - halfBarWidth, y: stripY - barHeight / 2, width: halfBarWidth * 2, height: barHeight)
        let railPath = CGPath(roundedRect: railRect, cornerWidth: barHeight / 2, cornerHeight: barHeight / 2, transform: nil)
        ctx.addPath(railPath)
        ctx.setFillColor(FighterHUDTheme.cgColor(0x131C2B))
        ctx.fillPath()

        // 刻度细线（左右 50% 参照点）
        ctx.setFillColor(FighterHUDTheme.cgColor(0x2B3B52))
        ctx.fill(CGRect(x: centerX - halfBarWidth * 0.5, y: stripY - 4, width: 1, height: 8))
        ctx.fill(CGRect(x: centerX + halfBarWidth * 0.5, y: stripY - 4, width: 1, height: 8))

        // 动态加减速光条
        if abs(normalized) > 0.02 {
            let fillW = abs(normalized) * halfBarWidth
            let fillRect = normalized > 0
                ? CGRect(x: centerX, y: stripY - barHeight / 2, width: fillW, height: barHeight)
                : CGRect(x: centerX - fillW, y: stripY - barHeight / 2, width: fillW, height: barHeight)
            let fillColor: CGColor
            if normalized > 0 {
                fillColor = normalized > 0.55 ? FighterHUDTheme.hudAmber : FighterHUDTheme.hudCyan
            } else {
                fillColor = normalized < -0.45 ? FighterHUDTheme.hudCrimson : FighterHUDTheme.hudOrange
            }

            ctx.saveGState()
            ctx.setShadow(offset: .zero, blur: 6, color: fillColor)
            let fillPath = CGPath(roundedRect: fillRect, cornerWidth: barHeight / 2, cornerHeight: barHeight / 2, transform: nil)
            ctx.addPath(fillPath)
            ctx.setFillColor(fillColor)
            ctx.fillPath()
            ctx.restoreGState()
        }

        // 中央零位刻度线
        ctx.setFillColor(FighterHUDTheme.cgColor(0xCBD8E6, alpha: 0.85))
        ctx.fill(CGRect(x: centerX - 1, y: stripY - 5, width: 2, height: 10))

        // 实时加速度数字读数（紧贴指示条下方，清晰且绝不与下方掠翼重叠）
        let valueStr: String
        switch state.accelerationUnit {
        case .gForce:
            valueStr = String(format: "%+.2f G", g)
        case .metersPerSecondSquared:
            valueStr = String(format: "%+.1f m/s²", g * 9.80665)
        }
        let valueColor: CGColor = isBraking
            ? FighterHUDTheme.hudCrimson
            : (isAccelerating ? FighterHUDTheme.hudCyan : FighterHUDTheme.hudSubtext)

        drawText(
            valueStr,
            at: CGPoint(x: centerX, y: stripY + 7),
            font: FighterHUDTheme.font(.boldDisplay, size: 11.5),
            color: valueColor,
            alignment: .center,
            in: ctx
        )

        ctx.restoreGState()
    }

    // MARK: - Swept-Wing Power Blade (Full-Width Inverted-V)

    /// 计算掠翼光刃上任意对称比例 `u in [0, 1]` 的左右翼坐标点（u=0 为中央顶点，u=1 为左右翼尖）
    private func sweptWingPoint(u: CGFloat, side: CGFloat, yOffset: CGFloat = 0) -> CGPoint {
        let clamped = max(0, min(1, u))
        let apex = CGPoint(x: 424, y: 284 + yOffset)
        let control = CGPoint(x: 424 + side * 214, y: 304 + yOffset)
        let tip = CGPoint(x: 424 + side * 408, y: 362 + yOffset)

        let inv = 1 - clamped
        let x = inv * inv * apex.x + 2 * inv * clamped * control.x + clamped * clamped * tip.x
        let y = inv * inv * apex.y + 2 * inv * clamped * control.y + clamped * clamped * tip.y
        return CGPoint(x: x, y: y)
    }

    /// 掠翼光刃从顶点到翼尖逐渐收窄的厚度（中心 16pt -> 翼尖 5pt）
    private func sweptWingThickness(u: CGFloat) -> CGFloat {
        16.0 * (1.0 - 0.68 * u)
    }

    private func drawSweptWingPowerBlade(state: HUDRenderState, in ctx: CGContext) {
        let power = state.powerWatts
        let isRegen = (power ?? 0) < -20
        let fillFraction: CGFloat
        if let power {
            if isRegen {
                fillFraction = CGFloat(min(1.0, abs(Double(power)) / max(200.0, state.maxRegenWatts)))
            } else {
                fillFraction = CGFloat(min(1.0, max(0.0, Double(power) / max(500.0, state.maxPowerWatts))))
            }
        } else {
            fillFraction = 0
        }

        let peakFraction = CGFloat(min(1.0, max(0.0, Double(state.peakPowerWatts) / max(500.0, state.maxPowerWatts))))

        ctx.saveGState()

        // 1. 全宽未激活掠翼暗槽（含翼尖暗红区标记，微重叠消除抗锯齿接缝）
        let segments = 64
        let overlap: CGFloat = 0.0035
        for side in [CGFloat(-1), CGFloat(1)] {
            for i in 0..<segments {
                let u0 = CGFloat(i) / CGFloat(segments)
                let u1 = min(1.0, CGFloat(i + 1) / CGFloat(segments) + overlap)
                let segPath = wingSegmentQuad(u0: u0, u1: u1, side: side)
                ctx.addPath(segPath)
                let isRedZone = u0 >= 0.78
                ctx.setFillColor(isRedZone ? FighterHUDTheme.cgColor(0x4D1729) : FighterHUDTheme.cgColor(0x1E2837))
                ctx.fillPath()
            }
        }

        // 顶部细微高光脊线
        for side in [CGFloat(-1), CGFloat(1)] {
            ctx.beginPath()
            ctx.move(to: sweptWingPoint(u: 0, side: side))
            for i in 1...24 {
                let u = CGFloat(i) / 24.0
                ctx.addLine(to: sweptWingPoint(u: u, side: side))
            }
            ctx.setStrokeColor(FighterHUDTheme.cgColor(0x7DA0C4, alpha: 0.45))
            ctx.setLineWidth(1.2)
            ctx.strokePath()
        }

        // 2. 渐隐体积光晕（多层柔和向下回声弧线，复刻 navhud.jpg 光刃底部投影质感）
        if fillFraction > 0.01 {
            for layer in 1...6 {
                let dy = CGFloat(layer) * 6.5
                let alpha = max(0.02, 0.20 - CGFloat(layer) * 0.028)
                for side in [CGFloat(-1), CGFloat(1)] {
                    let steps = max(4, Int(ceil(fillFraction * 28)))
                    ctx.beginPath()
                    ctx.move(to: sweptWingPoint(u: 0, side: side, yOffset: sweptWingThickness(u: 0) + dy))
                    for s in 1...steps {
                        let u = min(fillFraction, CGFloat(s) / CGFloat(steps) * fillFraction)
                        let pt = sweptWingPoint(u: u, side: side, yOffset: sweptWingThickness(u: u) + dy)
                        ctx.addLine(to: pt)
                    }
                    let echoColor = FighterHUDTheme.powerRampColor(fraction: fillFraction * 0.6, isRegen: isRegen, alpha: alpha)
                    ctx.setStrokeColor(echoColor)
                    ctx.setLineWidth(2.4)
                    ctx.strokePath()
                }
            }
        }

        // 3. 激活态掠翼光刃分段着色（从中央顶点向双翼对称展开，逐级升温，无缝丝滑渐变）
        if fillFraction > 0.005 {
            for side in [CGFloat(-1), CGFloat(1)] {
                for i in 0..<segments {
                    let u0 = CGFloat(i) / CGFloat(segments)
                    let u1 = CGFloat(i + 1) / CGFloat(segments)
                    guard u0 < fillFraction else { break }
                    let clampedU1 = min(fillFraction, u1 + overlap)
                    let quad = wingSegmentQuad(u0: u0, u1: clampedU1, side: side)
                    let uMid = (u0 + min(fillFraction, u1)) * 0.5
                    let segColor = FighterHUDTheme.powerRampColor(fraction: uMid, isRegen: isRegen, alpha: 1.0)
                    ctx.addPath(quad)
                    ctx.setFillColor(segColor)
                    ctx.fillPath()
                }
            }

            // 中央顶点冰白能量核心微光（裁切到掠翼区域，避免光晕盖住上方加速度数值）
            ctx.saveGState()
            ctx.clip(to: CGRect(x: 340, y: 274, width: 168, height: 80))
            let apexGlowColors = [
                FighterHUDTheme.cgColor(isRegen ? 0xB8FFE0 : 0xE6FFFF, alpha: 0.55),
                FighterHUDTheme.cgColor(isRegen ? 0x10E88A : 0x00E5FF, alpha: 0.0)
            ] as CFArray
            if let grad = CGGradient(colorsSpace: colorSpace, colors: apexGlowColors, locations: [0, 1]) {
                let apexCenter = CGPoint(x: 424, y: 290)
                ctx.drawRadialGradient(grad, startCenter: apexCenter, startRadius: 2, endCenter: apexCenter, endRadius: 50, options: [])
            }
            ctx.restoreGState()
        }

        // 4. 双翼对称峰值停留白色游标（或实时边界游标）
        let markerU = max(fillFraction, peakFraction)
        if markerU > 0.03 {
            for side in [CGFloat(-1), CGFloat(1)] {
                let topPt = sweptWingPoint(u: markerU, side: side, yOffset: -3)
                let botPt = sweptWingPoint(u: markerU, side: side, yOffset: sweptWingThickness(u: markerU) + 4)
                ctx.saveGState()
                ctx.setShadow(offset: .zero, blur: 4, color: FighterHUDTheme.hudWhite)
                ctx.setStrokeColor(FighterHUDTheme.hudWhite)
                ctx.setLineWidth(2.6)
                ctx.setLineCap(.round)
                ctx.move(to: topPt)
                ctx.addLine(to: botPt)
                ctx.strokePath()
                ctx.restoreGState()
            }
        }

        // 5. 光刃下方居中大字实时功率（W）与峰值功率
        let powerText: String
        let powerColor: CGColor
        if let power {
            powerText = "\(power)"
            if isRegen {
                powerColor = FighterHUDTheme.hudEmerald
            } else if fillFraction >= 0.72 {
                powerColor = FighterHUDTheme.hudHotPower
            } else {
                powerColor = FighterHUDTheme.hudWarmPower
            }
        } else {
            powerText = "--"
            powerColor = FighterHUDTheme.hudLabelGray
        }

        let centerX: CGFloat = 424
        let powerFont = FighterHUDTheme.font(.heavyItalicDisplay, size: 46)
        let unitFont = FighterHUDTheme.font(.boldDisplay, size: 17)
        let numberWidth = measureTextWidth(powerText, font: powerFont)
        let unitWidth = measureTextWidth(" W", font: unitFont)
        let startX = centerX - (numberWidth + unitWidth) / 2.0

        ctx.saveGState()
        ctx.setShadow(offset: .zero, blur: 10, color: powerColor.copy(alpha: 0.35) ?? powerColor)
        drawText(powerText, at: CGPoint(x: startX, y: 334), font: powerFont, color: powerColor, alignment: .left, in: ctx)
        ctx.restoreGState()
        drawText(" W", at: CGPoint(x: startX + numberWidth + 2, y: 360), font: unitFont, color: FighterHUDTheme.hudSoftWhite, alignment: .left, in: ctx)

        let subtitleText: String
        if power == nil {
            subtitleText = "彦阳未连接 · 峰值 \(state.peakPowerWatts)W"
        } else if isRegen {
            subtitleText = "动能回收 · 峰值 \(state.peakPowerWatts)W"
        } else {
            subtitleText = "实时功率 · 峰值 \(state.peakPowerWatts)W"
        }
        drawText(
            subtitleText,
            at: CGPoint(x: centerX, y: 400),
            font: FighterHUDTheme.font(.semiboldUI, size: 13),
            color: isRegen ? FighterHUDTheme.hudEmerald : FighterHUDTheme.hudSubtext,
            alignment: .center,
            in: ctx
        )

        ctx.restoreGState()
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

    // MARK: - Bottom Symmetrical Data Pods

    private func drawBottomTelemetryPods(state: HUDRenderState, in ctx: CGContext) {
        let labelFont = FighterHUDTheme.font(.semiboldUI, size: 12.5)
        let valueFont = FighterHUDTheme.font(.boldDisplay, size: 28)
        let unitFont = FighterHUDTheme.font(.semiboldUI, size: 12.5)
        let footerFont = FighterHUDTheme.font(.semiboldUI, size: 12.5)

        // --- 左侧数据舱：里程 / 极速 / 连接状态与均速 ---
        let leftCol1X: CGFloat = 24
        let leftCol2X: CGFloat = 158
        let labelY: CGFloat = 382
        let valueY: CGFloat = 404
        let footerY: CGFloat = 446

        drawText("里程", at: CGPoint(x: leftCol1X, y: labelY), font: labelFont, color: FighterHUDTheme.hudLabelGray, alignment: .left, in: ctx)
        let tripStr = String(format: "%.1f", state.tripDistanceKm)
        let tripW = measureTextWidth(tripStr, font: valueFont)
        drawText(tripStr, at: CGPoint(x: leftCol1X, y: valueY), font: valueFont, color: FighterHUDTheme.hudWhite, alignment: .left, in: ctx)
        drawText(" km", at: CGPoint(x: leftCol1X + tripW + 2, y: valueY + 14), font: unitFont, color: FighterHUDTheme.hudSubtext, alignment: .left, in: ctx)

        drawText("极速", at: CGPoint(x: leftCol2X, y: labelY), font: labelFont, color: FighterHUDTheme.hudLabelGray, alignment: .left, in: ctx)
        let maxStr = String(format: "%.1f", state.maxSpeedKmh)
        drawText(maxStr, at: CGPoint(x: leftCol2X, y: valueY), font: valueFont, color: FighterHUDTheme.hudAmber, alignment: .left, in: ctx)

        // 状态圆点 + 数据源 + 均速
        let dotColor: CGColor
        if state.bmsHasAlarm {
            dotColor = FighterHUDTheme.hudCrimson
        } else if state.sourceBadge == .mock {
            dotColor = FighterHUDTheme.hudEmerald
        } else if state.bmsConnected {
            dotColor = FighterHUDTheme.hudCyan
        } else if state.gpsLocked {
            dotColor = FighterHUDTheme.hudAmber
        } else {
            dotColor = FighterHUDTheme.hudLabelGray
        }
        ctx.saveGState()
        ctx.setFillColor(dotColor)
        ctx.setShadow(offset: .zero, blur: 5, color: dotColor)
        ctx.fillEllipse(in: CGRect(x: leftCol1X, y: footerY + 4, width: 7.5, height: 7.5))
        ctx.restoreGState()

        let avgStr = String(format: "%.1f", state.avgSpeedKmh)
        let leftFooter = "\(state.sourceBadge.rawValue) · 均速 \(avgStr)"
        drawText(leftFooter, at: CGPoint(x: leftCol1X + 13, y: footerY), font: footerFont, color: FighterHUDTheme.hudSubtext, alignment: .left, in: ctx)

        // --- 右侧数据舱：车电（SOC + 进度条） / 续航 / 电压与航向 ---
        let rightCol1RightX: CGFloat = 686
        let rightCol2RightX: CGFloat = 824

        drawText("车电", at: CGPoint(x: rightCol1RightX, y: labelY), font: labelFont, color: FighterHUDTheme.hudLabelGray, alignment: .right, in: ctx)
        let socText = state.socPercent.map { "\($0)%" } ?? "--%"
        let socColor: CGColor
        if let soc = state.socPercent {
            if soc <= 15 { socColor = FighterHUDTheme.hudCrimson }
            else if soc <= 30 { socColor = FighterHUDTheme.hudAmber }
            else { socColor = FighterHUDTheme.hudEmerald }
        } else {
            socColor = FighterHUDTheme.hudLabelGray
        }
        drawText(socText, at: CGPoint(x: rightCol1RightX, y: valueY), font: valueFont, color: socColor, alignment: .right, in: ctx)

        // SOC 底部精简发光进度条
        let barW: CGFloat = 94
        let barH: CGFloat = 3.8
        let barRect = CGRect(x: rightCol1RightX - barW, y: footerY - 6, width: barW, height: barH)
        ctx.addPath(CGPath(roundedRect: barRect, cornerWidth: 2, cornerHeight: 2, transform: nil))
        ctx.setFillColor(FighterHUDTheme.cgColor(0x232F40))
        ctx.fillPath()
        if let soc = state.socPercent {
            let fillW = barW * CGFloat(max(0, min(100, soc))) / 100.0
            if fillW > 1 {
                let fillRect = CGRect(x: barRect.minX, y: barRect.minY, width: fillW, height: barH)
                ctx.saveGState()
                ctx.setShadow(offset: .zero, blur: 5, color: socColor)
                ctx.addPath(CGPath(roundedRect: fillRect, cornerWidth: 2, cornerHeight: 2, transform: nil))
                ctx.setFillColor(socColor)
                ctx.fillPath()
                ctx.restoreGState()
            }
        }

        // 右下第二列：续航（若有估算值）
        drawText("续航", at: CGPoint(x: rightCol2RightX, y: labelY), font: labelFont, color: FighterHUDTheme.hudLabelGray, alignment: .right, in: ctx)
        let rangeStr = state.estimatedRangeKm.map { String(format: "%.1f", $0) } ?? "--"
        let kmW = measureTextWidth(" km", font: unitFont)
        drawText(" km", at: CGPoint(x: rightCol2RightX, y: valueY + 14), font: unitFont, color: FighterHUDTheme.hudSubtext, alignment: .right, in: ctx)
        drawText(rangeStr, at: CGPoint(x: rightCol2RightX - kmW - 1, y: valueY), font: valueFont, color: FighterHUDTheme.hudWhite, alignment: .right, in: ctx)

        // 实时电压 + 航向
        let headingInt = Int(((state.headingDegrees.truncatingRemainder(dividingBy: 360)) + 360).truncatingRemainder(dividingBy: 360).rounded())
        let headingStr = "\(state.compassCardinal) \(headingInt)°"
        let rightFooter: String
        if let voltage = state.voltageVolts {
            rightFooter = String(format: "%.1fV · %@", voltage, headingStr)
        } else {
            rightFooter = headingStr
        }
        drawText(rightFooter, at: CGPoint(x: rightCol2RightX, y: footerY), font: footerFont, color: FighterHUDTheme.hudSubtext, alignment: .right, in: ctx)
    }

    // MARK: - Vector Maneuver Icons

    func drawManeuverIcon(_ type: ManeuverType, in rect: CGRect, lineWidth: CGFloat, color: CGColor, in ctx: CGContext) {
        ctx.saveGState()
        ctx.setStrokeColor(color)
        ctx.setFillColor(color)
        ctx.setLineWidth(lineWidth)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.setShadow(offset: .zero, blur: 8, color: color)

        let minX = rect.minX
        let maxX = rect.maxX
        let minY = rect.minY
        let maxY = rect.maxY
        let midX = rect.midX
        let midY = rect.midY
        let w = rect.width
        let h = rect.height

        func drawArrowHead(tip: CGPoint, angle: CGFloat, size: CGFloat) {
            let p1 = CGPoint(x: tip.x + cos(angle + 2.42) * size, y: tip.y + sin(angle + 2.42) * size)
            let p2 = CGPoint(x: tip.x + cos(angle - 2.42) * size, y: tip.y + sin(angle - 2.42) * size)
            ctx.move(to: p1)
            ctx.addLine(to: tip)
            ctx.addLine(to: p2)
            ctx.strokePath()
        }

        let headSize = min(w, h) * 0.30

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
            ctx.addQuadCurve(
                to: CGPoint(x: maxX - w * 0.34, y: minY + h * 0.34),
                control: CGPoint(x: maxX - w * 0.24, y: minY + h * 0.34)
            )
            ctx.addLine(to: tip)
            ctx.strokePath()
            drawArrowHead(tip: tip, angle: .pi, size: headSize)

        case .turnRight:
            let tip = CGPoint(x: maxX - w * 0.14, y: minY + h * 0.34)
            ctx.move(to: CGPoint(x: minX + w * 0.24, y: maxY - h * 0.12))
            ctx.addLine(to: CGPoint(x: minX + w * 0.24, y: minY + h * 0.42))
            ctx.addQuadCurve(
                to: CGPoint(x: minX + w * 0.34, y: minY + h * 0.34),
                control: CGPoint(x: minX + w * 0.24, y: minY + h * 0.34)
            )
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

    // MARK: - CoreText Helpers (Top-Down Y-Flipped Safe)

    enum TextAlignment {
        case left, center, right
    }

    func measureTextWidth(_ text: String, font: CTFont) -> CGFloat {
        let attr = NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font
        ])
        let line = CTLineCreateWithAttributedString(attr)
        return CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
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
        var displayText = sanitized.text
        textCaptureHandler?(displayText)
        var line = makeLine(displayText, font: font, color: color)
        var width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))

        if let maxWidth, width > maxWidth, displayText.count > 2 {
            while width > maxWidth && displayText.count > 2 {
                displayText.removeLast()
                line = makeLine(displayText + "…", font: font, color: color)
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
        // 外层坐标系已翻转（Y 向下），CoreText 绘制需局部翻转回 Y 向上，保证文字正向清晰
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
        let attr = NSAttributedString(string: text, attributes: attributes)
        return CTLineCreateWithAttributedString(attr)
    }
}
