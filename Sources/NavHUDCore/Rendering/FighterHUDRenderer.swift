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

}
