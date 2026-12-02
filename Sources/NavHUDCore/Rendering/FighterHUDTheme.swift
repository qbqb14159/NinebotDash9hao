import CoreGraphics
import CoreText
import Foundation

/// 战机 NAV HUD 配色与字体辅助（纯 CoreGraphics / CoreText，iOS 与 macOS 像素级一致）
public enum FighterHUDTheme {
    public static let baseWidth: CGFloat = 848
    public static let baseHeight: CGFloat = 480

    /// 九号原生顶栏安全避让高度（y: 0..<44 保持纯黑）
    public static let ninebotTopSafeHeight: CGFloat = 44
    /// 九号原生右上角悬浮卡片安全避让矩形（九号避让模式下保持纯黑零绘制）
    public static let ninebotTopRightSafeRect = CGRect(x: 618, y: 44, width: 230, height: 228)

    /// 统一左上角高德导航视口（全 19 套主题共享固定左上角锚点与统一分辨率，严格避开九号顶栏与右上禁区）
    public static let unifiedNavOverlayRect = CGRect(x: 10, y: 54, width: 216, height: 204)
    /// 左侧导航视口（与统一左上角导航窗保持同锚点同分辨率）
    public static let leftNavRect = unifiedNavOverlayRect
    /// 手机独立模式下释放的右上角 BMS 遥测舱（与左侧导航视口严格镜像对称）
    public static let rightStandalonePodRect = CGRect(x: 622, y: 54, width: 216, height: 204)

    // MARK: - Colors
    public static let pureBlack = cgColor(0x000000)
    public static let hudCyan = cgColor(0x00E5FF)
    public static let hudElectricBlue = cgColor(0x2A85FF)
    public static let hudWhite = cgColor(0xFFFFFF)
    public static let hudSoftWhite = cgColor(0xE8F1FA)
    public static let hudLabelGray = cgColor(0x7F95AE)
    public static let hudSubtext = cgColor(0x9CB2C9)
    public static let hudTrackDark = cgColor(0x182130)
    public static let hudNavCardBg = cgColor(0x060D1A)

    public static let hudEmerald = cgColor(0x18E88A)
    public static let hudAmber = cgColor(0xFFB020)
    public static let hudOrange = cgColor(0xFF6B2B)
    public static let hudCrimson = cgColor(0xFF2452)
    public static let hudRedlineWhite = cgColor(0xFFE6EC)
    public static let hudWarmPower = cgColor(0xFFF3D9)
    public static let hudHotPower = cgColor(0xFF7B5C)

    private static let deviceRGB = CGColorSpaceCreateDeviceRGB()

    public static func cgColor(_ hex: UInt32, alpha: CGFloat = 1.0) -> CGColor {
        let r = CGFloat((hex >> 16) & 0xFF) / 255.0
        let g = CGFloat((hex >> 8) & 0xFF) / 255.0
        let b = CGFloat(hex & 0xFF) / 255.0
        return CGColor(colorSpace: deviceRGB, components: [r, g, b, alpha])!
    }

    public static func lerpColor(_ a: (CGFloat, CGFloat, CGFloat), _ b: (CGFloat, CGFloat, CGFloat), t: CGFloat, alpha: CGFloat = 1.0) -> CGColor {
        let clamped = max(0, min(1, t))
        return CGColor(
            colorSpace: deviceRGB,
            components: [
                a.0 + (b.0 - a.0) * clamped,
                a.1 + (b.1 - a.1) * clamped,
                a.2 + (b.2 - a.2) * clamped,
                alpha
            ]
        )!
    }

    /// 功率光刃多段肾上腺素色阶：冰白/青 -> 钴蓝 -> 琥珀 -> 炽橙 -> 绯红
    public static func powerRampColor(fraction: CGFloat, isRegen: Bool, alpha: CGFloat = 1.0) -> CGColor {
        let t = max(0, min(1, fraction))
        if isRegen {
            return lerpColor((0.68, 1.0, 0.88), (0.06, 0.88, 0.50), t: t, alpha: alpha)
        }
        let stops: [(CGFloat, (CGFloat, CGFloat, CGFloat))] = [
            (0.00, (0.85, 0.99, 1.00)), // 顶点冰白青
            (0.22, (0.00, 0.88, 1.00)), // 电光青
            (0.48, (0.16, 0.54, 1.00)), // 战机蓝
            (0.70, (1.00, 0.70, 0.14)), // 琥珀金
            (0.86, (1.00, 0.42, 0.16)), // 炽烈橙
            (1.00, (1.00, 0.14, 0.34))  // 红线绯红
        ]
        for i in 0..<(stops.count - 1) {
            if t <= stops[i + 1].0 {
                let localT = (t - stops[i].0) / max(0.0001, stops[i + 1].0 - stops[i].0)
                return lerpColor(stops[i].1, stops[i + 1].1, t: localT, alpha: alpha)
            }
        }
        let lastStop = stops.last?.1 ?? (1.0, 0.14, 0.34)
        return lerpColor(lastStop, lastStop, t: 1, alpha: alpha)
    }

    // MARK: - CoreText Font Factory (Thread-Safe Cache)

    public enum FontStyle: Int, Hashable {
        case heavyItalicDisplay
        case boldDisplay
        case semiboldUI
        case mediumUI
        case boldItalicUI
    }

    private struct FontCacheKey: Hashable {
        let style: FontStyle
        let tenthSize: Int
    }

    private static let fontCacheLock = NSLock()
    private static var fontCache: [FontCacheKey: CTFont] = [:]

    public static func font(_ style: FontStyle, size: CGFloat) -> CTFont {
        let key = FontCacheKey(style: style, tenthSize: Int((size * 10).rounded()))
        fontCacheLock.lock()
        if let cached = fontCache[key] {
            fontCacheLock.unlock()
            return cached
        }
        fontCacheLock.unlock()

        let weight: CGFloat
        var italic = false
        switch style {
        case .heavyItalicDisplay:
            weight = 0.62 // Heavy/Black
            italic = true
        case .boldDisplay:
            weight = 0.45
        case .semiboldUI:
            weight = 0.28
        case .mediumUI:
            weight = 0.12
        case .boldItalicUI:
            weight = 0.45
            italic = true
        }

        let baseDescriptor = CTFontDescriptorCreateWithAttributes([
            kCTFontFamilyNameAttribute: "PingFang SC" as CFString
        ] as CFDictionary)

        // 使用系统无衬线字体为主，中文回退 PingFang SC，保证数字刚劲、中文清晰
        var uiFont = CTFontCreateUIFontForLanguage(.system, size, nil) ?? CTFontCreateWithFontDescriptor(baseDescriptor, size, nil)
        let traits: [CFString: Any] = [
            kCTFontWeightTrait: weight,
            kCTFontSlantTrait: italic ? 0.18 : 0.0
        ]
        let weightedDesc = CTFontDescriptorCreateCopyWithAttributes(
            CTFontCopyFontDescriptor(uiFont),
            [kCTFontTraitsAttribute: traits] as CFDictionary
        )
        uiFont = CTFontCreateWithFontDescriptor(weightedDesc, size, nil)
        let finalFont: CTFont
        if italic {
            var skew = CGAffineTransform(a: 1, b: 0, c: 0.16, d: 1, tx: 0, ty: 0)
            finalFont = CTFontCreateCopyWithAttributes(uiFont, size, &skew, nil)
        } else {
            finalFont = uiFont
        }

        fontCacheLock.lock()
        fontCache[key] = finalFont
        fontCacheLock.unlock()
        return finalFont
    }
}
