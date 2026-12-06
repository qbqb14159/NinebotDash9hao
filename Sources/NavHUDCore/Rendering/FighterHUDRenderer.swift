import CoreGraphics
import CoreText
import CoreVideo
import Foundation
import ImageIO

/// 多皮肤「九号 5 寸 / 7 寸仪表 HUD」离屏渲染引擎（21 套主题统一响应式设计规范重写）：
/// - 基准画布 848×480（5 寸九号全彩仪表像素级排版），支持等比缩放至 1024×600（7 寸）与手机预览画布
/// - 借鉴 NinebotDash 1.6.5 语义调色板、避让区感知响应式槽位、无框暗角导航视口与 H.264 4:2:0 清晰度规范
/// - 亮色主题（如 `daylightPro`）的九号顶栏与右上避让窗自动保持亮色底板（0xF2F5FA），绝不变黑
public final class FighterHUDRenderer: @unchecked Sendable {
    /// 线程安全、零锁极速 `HH:mm` 本地时钟格式化
    static func formatHHMM(_ date: Date) -> String {
        let secs = date.timeIntervalSince1970
        var t = time_t(secs.isFinite ? secs : 0)
        var local = tm()
        localtime_r(&t, &local)
        return String(format: "%02d:%02d", Int(local.tm_hour), Int(local.tm_min))
    }

    let colorSpace = CGColorSpaceCreateDeviceRGB()

    private struct PoolKey: Hashable {
        let width: Int
        let height: Int
    }
    private let poolLock = NSLock()
    private var pixelBufferPools: [PoolKey: CVPixelBufferPool] = [:]

    /// 运行期异常文本哨兵回调（themeTag, rawText）
    public var onRenderAnomaly: ((String, String) -> Void)?
    /// 单元测试文本观测钩子（生产环境为 nil，零开销）
    public var textCaptureHandler: ((String) -> Void)?

    private static let invalidNumericRegex = try! NSRegularExpression(
        pattern: #"(?:^|(?<=[^A-Za-z]))[-+]?(?:[Nn][Aa][Nn]|[Ii][Nn][Ff](?:[Ii][Nn][Ii][Tt][Yy])?)(?=$|[\s|·/°%℃]|[WwVvAaGg](?=$|[^A-Za-z]))"#
    )

    /// 过滤渲染层意外流入的 NaN / Inf 数值文本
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
            let poolAttrs: [CFString: Any] = [kCVPixelBufferPoolMinimumBufferCountKey: 3]
            let bufferAttrs: [CFString: Any] = [
                kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey: width,
                kCVPixelBufferHeightKey: height,
                kCVPixelBufferCGImageCompatibilityKey: true,
                kCVPixelBufferCGBitmapContextCompatibilityKey: true,
                kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary
            ]
            var created: CVPixelBufferPool?
            if CVPixelBufferPoolCreate(kCFAllocatorDefault, poolAttrs as CFDictionary, bufferAttrs as CFDictionary, &created) == kCVReturnSuccess,
               let created {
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

    public func renderPixelBuffer(state: HUDRenderState, width: Int, height: Int) -> CVPixelBuffer? {
        var pixelBuffer = dequeuePooledPixelBuffer(width: width, height: height)
        if pixelBuffer == nil {
            let ioSurfaceAttrs: [CFString: Any] = [
                kCVPixelBufferCGImageCompatibilityKey: true,
                kCVPixelBufferCGBitmapContextCompatibilityKey: true,
                kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary
            ]
            var status = CVPixelBufferCreate(
                kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, ioSurfaceAttrs as CFDictionary, &pixelBuffer
            )
            if status != kCVReturnSuccess || pixelBuffer == nil {
                let fallbackAttrs: [CFString: Any] = [
                    kCVPixelBufferCGImageCompatibilityKey: true,
                    kCVPixelBufferCGBitmapContextCompatibilityKey: true
                ]
                status = CVPixelBufferCreate(
                    kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, fallbackAttrs as CFDictionary, &pixelBuffer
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

        let palette = FighterHUDTheme.palette(for: state)

        // 1. 按当前主题语义底色填充画布（深色主题纯黑，亮色主题 0xF2F5FA）
        ctx.setFillColor(palette.canvasBg)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

        // 2. 映射到 top-left 原点 848×480 设计坐标系
        ctx.translateBy(x: 0, y: height)
        ctx.scaleBy(x: width / FighterHUDTheme.baseWidth, y: -(height / FighterHUDTheme.baseHeight))
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)

        // 3. 渲染当前主题主画面（全部 21 套采用统一响应式规范）
        Thread.current.threadDictionary["nhud.activeThemeTag"] = state.themeStyle.rawValue
        defer { Thread.current.threadDictionary.removeObject(forKey: "nhud.activeThemeTag") }

        if state.nitroState.stage == .pureNitro {
            // 纯氮气阶段 100% 接管屏幕，跳过底层原皮肤绘制以节省车机推流 CPU
            drawNitroWarpOverlay(state: state, in: ctx)
        } else {
            switch state.themeStyle {
            case .fighterNav:
                drawFighterNavTheme(state: state, in: ctx)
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
            case .pureMap:
                drawPureMapTheme(state: state, in: ctx)
            case .auroraChord:
                drawAuroraChordTheme(state: state, in: ctx)
            case .firefly:
                drawFireflyTheme(state: state, in: ctx)
            case .powerFX:
                drawPowerFXTheme(state: state, in: ctx)
            }

            if state.nitroState.isActive {
                drawNitroWarpOverlay(state: state, in: ctx)
            }
        }

        // 3.3 ~ 3.7 全局 HUD 浮层（九号避让模式下通过 clipOutNinebotKeepouts 裁出避让窗，绝不覆盖主题满屏动态背景）
        ctx.saveGState()
        clipOutNinebotKeepouts(state: state, in: ctx)

        if state.safeAreaMode == .phoneStandalone && state.themeStyle != .fighterNav && !state.showPowerWaveformCard {
            drawRightStandaloneBMSPod(state: state, in: ctx)
        }

        if !state.themeStyle.hasBuiltInStyledMiniMap && state.shouldShowNavWindow {
            drawHotPlugNavOverlay(state: state, in: ctx)
        }

        let weatherBannerAlpha = state.weatherState.bannerAlpha(at: state.nowUptime)
        if weatherBannerAlpha > 0.01 {
            drawWeatherAlertBanner(state.weatherState, alpha: CGFloat(weatherBannerAlpha), state: state, in: ctx)
        }

        if let tp = state.tirePressure, tp.hasSamples {
            drawCompactTirePressureStrip(tp, state: state, yOffset: weatherBannerAlpha > 0.01 ? 78 : 50, in: ctx)
        }

        if state.showPowerWaveformCard {
            drawPowerWaveformOverlay(state: state, in: ctx)
        }

        ctx.restoreGState()
    }

    /// 九号避让区软裁切（仅裁切信息/控件层，不涂黑也不破坏主题满屏背景与 3D 动效）
    func clipOutNinebotKeepouts(state: HUDRenderState, in ctx: CGContext) {
        guard state.safeAreaMode == .ninebotAvoidance else { return }
        let path = CGMutablePath()
        path.addRect(CGRect(x: 0, y: 0, width: FighterHUDTheme.baseWidth, height: FighterHUDTheme.baseHeight))
        path.addRect(CGRect(x: 0, y: 0, width: FighterHUDTheme.baseWidth, height: FighterHUDTheme.ninebotTopSafeHeight))
        path.addRect(FighterHUDTheme.ninebotTopRightSafeRect)
        ctx.addPath(path)
        ctx.clip(using: .evenOdd)
    }

    // MARK: - Theme 1: Fighter NAV (战机导航 · 响应式重制)

    private func drawFighterNavTheme(state: HUDRenderState, in ctx: CGContext) {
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

    // MARK: - Shared Reactive Design Primitives (NinebotDash 1.6.5 Craft Spec)

    /// 自适应加速输出满刻度（按本趟峰值与当前输出单调上浮分段取整）
    func effectiveOutputScaleWatts(_ state: HUDRenderState) -> Double {
        let curOut = max(0.0, Double(state.powerWatts ?? 0))
        let peakCandidate = max(Double(max(0, state.peakPowerWatts)), curOut)
        return FighterHUDTheme.adaptiveOutputPowerScale(peakCandidate)
    }

    /// 自适应动能回收满刻度（与加速独立分开计算，按本趟回收峰值与当前负功率单调上浮分段取整）
    func effectiveRegenScaleWatts(_ state: HUDRenderState) -> Double {
        let curRegenAbs = abs(min(0.0, Double(state.powerWatts ?? 0)))
        let peakCandidate = max(Double(abs(state.peakRegenWatts)), curRegenAbs)
        return FighterHUDTheme.adaptiveRegenPowerScale(peakCandidate)
    }

    /// 统一语义化功率字符串（±15W 死区过滤，加速与动能回收分别走独立自动量程）
    func formattedPowerReadout(_ state: HUDRenderState) -> (value: String, unit: String, isRegen: Bool, fraction: CGFloat) {
        if let p = state.powerWatts {
            let isRegen = p < -15
            let frac: CGFloat
            if isRegen {
                frac = CGFloat(min(1.0, abs(Double(p)) / effectiveRegenScaleWatts(state)))
            } else if p > 15 {
                frac = CGFloat(min(1.0, Double(p) / effectiveOutputScaleWatts(state)))
            } else {
                frac = 0
            }
            return ("\(p)", "W", isRegen, frac)
        }
        return ("--", "W", false, 0)
    }

    /// 统一语义化 SOC 颜色（按亮/暗主题与电量阈值自适应）
    func socColor(for soc: Int?, palette: HUDThemePalette) -> CGColor {
        guard let soc else { return palette.textMuted }
        if soc <= 15 { return palette.accentDanger }
        if soc <= 30 { return palette.accentWarn }
        return palette.accentRegen
    }

    /// 统一功率数值颜色
    func powerColor(isRegen: Bool, fraction: CGFloat, hasPower: Bool, palette: HUDThemePalette) -> CGColor {
        guard hasPower else { return palette.textMuted }
        if isRegen { return palette.accentRegen }
        if fraction >= 0.80 { return palette.accentDanger }
        if fraction >= 0.58 { return palette.accentWarn }
        return palette.accentPrimary
    }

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
        if nav.isNavigating && !nav.isWeakNetwork, let mapImage = nav.mapSnapshotImage {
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
            ctx.translateBy(x: mapCenterScreen.x, y: mapCenterScreen.y)
            ctx.rotate(by: -headingRad)
            ctx.scaleBy(x: 1, y: -1)
            ctx.draw(mapImage, in: CGRect(x: -drawW * 0.5, y: -drawH * 0.5, width: drawW, height: drawH))
            ctx.restoreGState()
            drewStreetMap = true
        }

        if nav.isNavigating, let origin = anchorGCJ, nav.upcomingPolylineGCJ02.count >= 2 {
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

        let hasStreetMap = drawAlignedStreetMapAndRoute(
            state: state,
            riderPt: riderPt,
            displayScale: 0.85,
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

    private func drawWeatherAlertBanner(_ weather: WeatherHUDState, alpha: CGFloat, state: HUDRenderState, in ctx: CGContext) {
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
