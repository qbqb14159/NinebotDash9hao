import CoreGraphics
import CoreText
import Foundation

/// 语义化主题调色板（借鉴 NinebotDash 1.6.5 ReactiveThemeCore 规范，按 21 套主题独立配置）
/// - 关键约束：亮色背景主题（如 `daylightPro`）的 `safeAreaFillHex` 保持与画布一致的亮色（0xF2F5FA），绝不涂黑！
public struct HUDThemePalette: Sendable {
    public let isDark: Bool
    public let canvasBgHex: UInt32
    public let safeAreaFillHex: UInt32
    public let surfaceFillHex: UInt32
    public let surfaceStrokeHex: UInt32
    public let trackFillHex: UInt32
    public let textPrimaryHex: UInt32
    public let textSecondaryHex: UInt32
    public let textMutedHex: UInt32
    public let accentPrimaryHex: UInt32
    public let accentSecondaryHex: UInt32
    public let accentWarnHex: UInt32
    public let accentDangerHex: UInt32
    public let accentRegenHex: UInt32
    public let navCardBgHex: UInt32
    public let navCardStrokeHex: UInt32

    public var canvasBg: CGColor { FighterHUDTheme.cgColor(canvasBgHex) }
    public var safeAreaFill: CGColor { FighterHUDTheme.cgColor(safeAreaFillHex) }
    public var surfaceFill: CGColor { FighterHUDTheme.cgColor(surfaceFillHex, alpha: isDark ? 0.90 : 0.96) }
    public var surfaceStroke: CGColor { FighterHUDTheme.cgColor(surfaceStrokeHex, alpha: isDark ? 0.34 : 0.90) }
    public var trackFill: CGColor { FighterHUDTheme.cgColor(trackFillHex) }
    public var textPrimary: CGColor { FighterHUDTheme.cgColor(textPrimaryHex) }
    public var textSecondary: CGColor { FighterHUDTheme.cgColor(textSecondaryHex) }
    public var textMuted: CGColor { FighterHUDTheme.cgColor(textMutedHex) }
    public var accentPrimary: CGColor { FighterHUDTheme.cgColor(accentPrimaryHex) }
    public var accentSecondary: CGColor { FighterHUDTheme.cgColor(accentSecondaryHex) }
    public var accentWarn: CGColor { FighterHUDTheme.cgColor(accentWarnHex) }
    public var accentDanger: CGColor { FighterHUDTheme.cgColor(accentDangerHex) }
    public var accentRegen: CGColor { FighterHUDTheme.cgColor(accentRegenHex) }
    public var navCardBg: CGColor { FighterHUDTheme.cgColor(navCardBgHex, alpha: isDark ? 0.94 : 0.96) }
    public var navCardStroke: CGColor { FighterHUDTheme.cgColor(navCardStrokeHex, alpha: isDark ? 0.28 : 0.85) }
}

/// 避让区感知的响应式画布槽位解算器（借鉴 NinebotDash 1.6.5 ReactiveLayout 规范）
/// - 根据导航窗开关、九号右上避让模式、功率波形浮窗自动平滑重排主视觉中心与辅助槽位，零重叠
public struct HUDResponsiveStage: Sendable {
    public let topSafeY: CGFloat
    public let navActive: Bool
    public let rightKeepoutActive: Bool
    public let waveformActive: Bool

    /// 主视觉中心 X：导航开启时居中 424；导航关闭且右侧避让开启时平滑左移至 326 平衡留白；手机独立纯表盘居中 424
    public let heroCenterX: CGFloat
    /// 主视觉可用宽带（避开左侧导航与右侧避让/BMS舱）
    public let heroBandRect: CGRect
    /// 左上导航视口（固定锚点与分辨率）
    public let navSlot: CGRect
    /// 右上独立 BMS 舱（仅手机独立模式）
    public let standaloneBMSSlot: CGRect
    /// 底部主遥测栏区域
    public let footerRect: CGRect
    /// 右下功率/副信息安全带（位于九号右上避让区下方 y >= 278）
    public let lowerRightSlot: CGRect

    public static func resolve(for state: HUDRenderState) -> HUDResponsiveStage {
        let rightKeepout = state.safeAreaMode == .ninebotAvoidance
        let topSafeY: CGFloat = rightKeepout ? FighterHUDTheme.ninebotTopSafeHeight : 14
        let navActive = state.shouldShowNavWindow
        let waveformActive = state.showPowerWaveformCard

        let leftBound: CGFloat = navActive ? 232 : 24
        let rightBound: CGFloat = rightKeepout ? 612 : (navActive ? 616 : 824)
        let heroCenterX: CGFloat
        if navActive {
            heroCenterX = 424
        } else if rightKeepout {
            heroCenterX = 326
        } else {
            heroCenterX = 424
        }

        let heroBandRect = CGRect(
            x: leftBound,
            y: topSafeY + 8,
            width: max(220, rightBound - leftBound),
            height: 238
        )
        let footerRect = CGRect(x: 18, y: 404, width: 812, height: 64)
        let lowerRightSlot = CGRect(x: 618, y: 278, width: 214, height: 112)

        return HUDResponsiveStage(
            topSafeY: topSafeY,
            navActive: navActive,
            rightKeepoutActive: rightKeepout,
            waveformActive: waveformActive,
            heroCenterX: heroCenterX,
            heroBandRect: heroBandRect,
            navSlot: FighterHUDTheme.unifiedNavOverlayRect,
            standaloneBMSSlot: FighterHUDTheme.rightStandalonePodRect,
            footerRect: footerRect,
            lowerRightSlot: lowerRightSlot
        )
    }
}

/// 战机 NAV HUD 配色与字体辅助（纯 CoreGraphics / CoreText，iOS 与 macOS 像素级一致）
public enum FighterHUDTheme {
    public static let baseWidth: CGFloat = 848
    public static let baseHeight: CGFloat = 480

    /// 九号原生顶栏安全避让高度（y: 0..<44，深色主题保持纯黑，亮色主题保持亮色底板）
    public static let ninebotTopSafeHeight: CGFloat = 44
    /// 九号原生右上角悬浮卡片安全避让矩形（九号避让模式下保持与当前主题底色一致，零内容绘制）
    public static let ninebotTopRightSafeRect = CGRect(x: 618, y: 44, width: 230, height: 228)

    /// 统一左上角高德导航视口（全 21 套主题共享固定左上角锚点与统一分辨率，严格避开九号顶栏与右上禁区）
    public static let unifiedNavOverlayRect = CGRect(x: 10, y: 54, width: 216, height: 204)
    /// 左侧导航视口（与统一左上角导航窗保持同锚点同分辨率）
    public static let leftNavRect = unifiedNavOverlayRect
    /// 手机独立模式下释放的右上角 BMS 遥测舱（与左侧导航视口严格镜像对称）
    public static let rightStandalonePodRect = CGRect(x: 622, y: 54, width: 216, height: 204)

    /// 亮色主题标准背景色（极简高亮画布与避让窗共用，绝不变黑）
    public static let daylightCanvasHex: UInt32 = 0xF2F5FA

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

    /// 按当前渲染状态获取调色板（支持全 21 套主题一键切换深色版 / 白色版）
    public static func palette(for state: HUDRenderState) -> HUDThemePalette {
        palette(for: state.themeStyle, isLight: state.isLightAppearance)
    }

    /// 获取任意主题的完整语义化调色板（深色版或日间防反光白色版）
    public static func palette(for style: HUDThemeStyle, isLight: Bool? = nil) -> HUDThemePalette {
        let light = isLight ?? style.prefersLightMap
        if light {
            switch style {
            case .daylightPro: return lightPalette(accent: 0x0066FF, secondary: 0x0284C7)
            case .fighterNav: return lightPalette(accent: 0x0284C7, secondary: 0x2563EB)
            case .gtCockpit: return lightPalette(accent: 0xDC2626, secondary: 0x475569)
            case .bmwMSport: return lightPalette(accent: 0x0077CC, secondary: 0xE11D48)
            case .ducatiTrack: return lightPalette(accent: 0xEA580C, secondary: 0xDC2626)
            case .kinetikRed: return lightPalette(accent: 0xE11D48, secondary: 0x1E293B)
            case .pureGT: return lightPalette(accent: 0xDC2626, secondary: 0x475569)
            case .scuderiaYellow: return lightPalette(accent: 0xEAB308, secondary: 0xDC2626)
            case .warpTunnel: return lightPalette(accent: 0x2563EB, secondary: 0x7C3AED)
            case .bladeSport: return lightPalette(accent: 0xEA580C, secondary: 0xD97706)
            case .apexDial: return lightPalette(accent: 0xDC2626, secondary: 0x475569)
            case .cyberSport: return lightPalette(accent: 0x9333EA, secondary: 0x0284C7)
            case .hyperdrive: return lightPalette(accent: 0x0D9488, secondary: 0x0284C7)
            case .interstellarWarp: return lightPalette(accent: 0xEA580C, secondary: 0xD97706)
            case .classicTwinDial: return lightPalette(accent: 0xC2410C, secondary: 0x334155)
            case .moon: return lightPalette(accent: 0x475569, secondary: 0x64748B)
            case .lightDots: return lightPalette(accent: 0xD97706, secondary: 0xF59E0B)
            case .pocketArcade: return lightPalette(accent: 0x15803D, secondary: 0x16A34A)
            case .coinOp: return lightPalette(accent: 0xA21CAF, secondary: 0x0284C7)
            case .windline: return lightPalette(accent: 0x0284C7, secondary: 0x0891B2)
            case .orbitalPost: return lightPalette(accent: 0xD97706, secondary: 0x0284C7)
            case .pureMap: return lightPalette(accent: 0x1677FF, secondary: 0x00B274)
            case .auroraChord: return lightPalette(accent: 0x0D9488, secondary: 0x7C3AED)
            case .firefly: return lightPalette(accent: 0x16A34A, secondary: 0xD97706)
            case .powerFX: return lightPalette(accent: 0xE11D48, secondary: 0x2563EB)
            }
        }
        switch style {
        case .daylightPro:
            return lightPalette(accent: 0x0066FF, secondary: 0x0284C7)
        case .fighterNav:
            return darkPalette(accent: 0x00E5FF, secondary: 0x2A85FF, surface: 0x07101E, stroke: 0x1E3A5F)
        case .gtCockpit:
            return darkPalette(accent: 0xFF2D46, secondary: 0xD6DEE8, surface: 0x0B0E14, stroke: 0x2A3242)
        case .bmwMSport:
            return darkPalette(accent: 0x00A8FF, secondary: 0xE11D48, surface: 0x070D1A, stroke: 0x1D3557)
        case .ducatiTrack:
            return darkPalette(accent: 0xFF551A, secondary: 0xFF2438, surface: 0x100A0C, stroke: 0x3D1C22)
        case .kinetikRed:
            return darkPalette(accent: 0xF52246, secondary: 0xFFFFFF, surface: 0x0E090D, stroke: 0x3A1A26)
        case .pureGT:
            return darkPalette(accent: 0xDC2638, secondary: 0xC8D3E0, surface: 0x0A0D12, stroke: 0x2A313D)
        case .scuderiaYellow:
            return darkPalette(accent: 0xFFD000, secondary: 0xE11D2E, surface: 0x110F08, stroke: 0x3F3618)
        case .warpTunnel:
            return darkPalette(accent: 0x60A5FA, secondary: 0xA78BFA, surface: 0x070B19, stroke: 0x263566)
        case .bladeSport:
            return darkPalette(accent: 0xFF5E1A, secondary: 0xFFB020, surface: 0x0F0B08, stroke: 0x3C2617)
        case .apexDial:
            return darkPalette(accent: 0xEB4636, secondary: 0x94A3B8, surface: 0x0B0D11, stroke: 0x2C333F)
        case .cyberSport:
            return darkPalette(accent: 0xB84DFF, secondary: 0x00E5FF, surface: 0x0B0717, stroke: 0x3A1F5E)
        case .hyperdrive:
            return darkPalette(accent: 0x00F2C7, secondary: 0x38BDF8, surface: 0x051116, stroke: 0x14414A)
        case .interstellarWarp:
            return darkPalette(accent: 0xFF7024, secondary: 0xFDE047, surface: 0x0E0907, stroke: 0x422618)
        case .classicTwinDial:
            return darkPalette(accent: 0xF58B2A, secondary: 0xF3E6C8, surface: 0x0E0C0A, stroke: 0x3B3022)
        case .moon:
            return darkPalette(accent: 0xD8E0F2, secondary: 0x8BA0C4, surface: 0x080A10, stroke: 0x232A3A)
        case .lightDots:
            return darkPalette(accent: 0xFFC738, secondary: 0xFFE8A3, surface: 0x0B0A07, stroke: 0x38301B)
        case .pocketArcade:
            return darkPalette(accent: 0x34F57A, secondary: 0x86EFAC, surface: 0x06120A, stroke: 0x1A472A)
        case .coinOp:
            return darkPalette(accent: 0xD946EF, secondary: 0x38BDF8, surface: 0x100617, stroke: 0x4A1D66)
        case .windline:
            return darkPalette(accent: 0x5CD6FF, secondary: 0xA5F3FC, surface: 0x060E16, stroke: 0x1B394D)
        case .orbitalPost:
            return darkPalette(accent: 0xFA9E2E, secondary: 0x67E8F9, surface: 0x0A0E14, stroke: 0x333F52)
        case .pureMap:
            return darkPalette(accent: 0x3B82F6, secondary: 0x10B981, surface: 0x09111E, stroke: 0x1E3A5F)
        case .auroraChord:
            return darkPalette(accent: 0x2EEBC2, secondary: 0x8B5CF6, surface: 0x061019, stroke: 0x1A3D4C)
        case .firefly:
            return darkPalette(accent: 0x8FFA6B, secondary: 0xFBBF24, surface: 0x07120D, stroke: 0x1E4229)
        case .powerFX:
            return darkPalette(accent: 0xFF3B7F, secondary: 0x00E5FF, surface: 0x110713, stroke: 0x451A3E)
        }
    }

    private static func lightPalette(accent: UInt32, secondary: UInt32) -> HUDThemePalette {
        HUDThemePalette(
            isDark: false,
            canvasBgHex: daylightCanvasHex,
            safeAreaFillHex: daylightCanvasHex,
            surfaceFillHex: 0xFFFFFF,
            surfaceStrokeHex: 0xCBD5E1,
            trackFillHex: 0xDCE4F0,
            textPrimaryHex: 0x0C121E,
            textSecondaryHex: 0x334155,
            textMutedHex: 0x64748B,
            accentPrimaryHex: accent,
            accentSecondaryHex: secondary,
            accentWarnHex: 0xD97706,
            accentDangerHex: 0xDC2626,
            accentRegenHex: 0x059669,
            navCardBgHex: 0xFFFFFF,
            navCardStrokeHex: 0xCBD5E1
        )
    }

    private static func darkPalette(
        accent: UInt32,
        secondary: UInt32,
        surface: UInt32,
        stroke: UInt32
    ) -> HUDThemePalette {
        HUDThemePalette(
            isDark: true,
            canvasBgHex: 0x000000,
            safeAreaFillHex: 0x000000,
            surfaceFillHex: surface,
            surfaceStrokeHex: stroke,
            trackFillHex: 0x182130,
            textPrimaryHex: 0xFFFFFF,
            textSecondaryHex: 0xCBD8E6,
            textMutedHex: 0x7F95AE,
            accentPrimaryHex: accent,
            accentSecondaryHex: secondary,
            accentWarnHex: 0xFFB020,
            accentDangerHex: 0xFF2452,
            accentRegenHex: 0x18E88A,
            navCardBgHex: 0x050B16,
            navCardStrokeHex: stroke
        )
    }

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

    /// 自适应加速输出满刻度（单调上浮分段取整：500W 起步，兼容日常代步至 20kW+ 改装车）
    public static func adaptiveOutputPowerScale(_ peakOutputWatts: Double) -> Double {
        let p = peakOutputWatts.isFinite ? max(0.0, peakOutputWatts) : 0.0
        if p <= 500.0 { return 500.0 }
        if p <= 1000.0 { return ceil(p / 100.0) * 100.0 }
        if p <= 2500.0 { return ceil(p / 250.0) * 250.0 }
        if p <= 10000.0 { return ceil(p / 500.0) * 500.0 }
        return ceil(p / 1000.0) * 1000.0
    }

    /// 自适应动能回收满刻度（与加速独立分开计算：200W 起步，按 100 / 250 / 500W 分段向上取整）
    public static func adaptiveRegenPowerScale(_ peakRegenAbsWatts: Double) -> Double {
        let p = peakRegenAbsWatts.isFinite ? abs(peakRegenAbsWatts) : 0.0
        if p <= 200.0 { return 200.0 }
        if p <= 1000.0 { return ceil(p / 100.0) * 100.0 }
        if p <= 3000.0 { return ceil(p / 250.0) * 250.0 }
        return ceil(p / 500.0) * 500.0
    }

    /// 功率光刃多段肾上腺素色阶：冰白/青 -> 钴蓝 -> 琥珀 -> 炽橙 -> 绯红
    public static func powerRampColor(fraction: CGFloat, isRegen: Bool, alpha: CGFloat = 1.0) -> CGColor {
        let t = max(0, min(1, fraction))
        if isRegen {
            return lerpColor((0.68, 1.0, 0.88), (0.06, 0.88, 0.50), t: t, alpha: alpha)
        }
        let stops: [(CGFloat, (CGFloat, CGFloat, CGFloat))] = [
            (0.00, (0.85, 0.99, 1.00)),
            (0.22, (0.00, 0.88, 1.00)),
            (0.48, (0.16, 0.54, 1.00)),
            (0.70, (1.00, 0.70, 0.14)),
            (0.86, (1.00, 0.42, 0.16)),
            (1.00, (1.00, 0.14, 0.34))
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
            weight = 0.62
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
