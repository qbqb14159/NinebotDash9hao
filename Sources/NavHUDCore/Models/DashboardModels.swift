import CoreGraphics
import Foundation

/// 九号全彩仪表尺寸预设（专注 5 寸 848×480 主力屏，保留 7 寸扩展支持）
public enum DashboardScreenSize: String, CaseIterable, Codable, Sendable, Identifiable {
    case fiveInch = "fiveInch"
    case sevenInch = "sevenInch"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .fiveInch: return "5 寸全彩屏（848×480 · H.264/UDP）"
        case .sevenInch: return "7 寸全彩屏（1024×600 · H.264/KCP）"
        }
    }

    public var shortTitle: String {
        switch self {
        case .fiveInch: return "5 寸"
        case .sevenInch: return "7 寸"
        }
    }

    public var segmentedTitle: String {
        switch self {
        case .fiveInch: return "5 寸 · 848×480"
        case .sevenInch: return "7 寸 · 1024×600"
        }
    }

    public var protocolSubtitle: String {
        switch self {
        case .fiveInch: return "H.264/UDP"
        case .sevenInch: return "H.264/KCP"
        }
    }

    public var pixelWidth: Int {
        switch self {
        case .fiveInch: return 848
        case .sevenInch: return 1024
        }
    }

    public var pixelHeight: Int {
        switch self {
        case .fiveInch: return 480
        case .sevenInch: return 600
        }
    }

    public var defaultTargetIP: String {
        "192.168.1.1"
    }

    public var recommendedFPS: Int {
        switch self {
        case .fiveInch: return 20
        case .sevenInch: return 20
        }
    }

    public var maxFPS: Int {
        switch self {
        case .fiveInch: return 30
        case .sevenInch: return 30
        }
    }

    /// 推流帧率快捷预设档位（v1.2.1 聚焦车机无线链路稳态甜区，移除易致车机缓冲爆涨的 45/60 档）
    public var fpsPresets: [Int] {
        switch self {
        case .fiveInch: return [15, 20, 25, 30]
        case .sevenInch: return [15, 20, 25, 30]
        }
    }

    /// 按目标帧率自适应基础编码码率（克制 2.4GHz 车机热点队列积压，拥塞控制器仍按 RTT 自动回落保护）
    public func bitrate(forFPS fps: Int) -> Int {
        switch self {
        case .fiveInch:
            if fps <= 15 { return 1_200_000 }
            if fps <= 20 { return 1_500_000 }
            if fps <= 25 { return 1_700_000 }
            return 1_800_000
        case .sevenInch:
            if fps <= 15 { return 1_600_000 }
            if fps <= 20 { return 2_000_000 }
            if fps <= 25 { return 2_200_000 }
            return 2_400_000
        }
    }

    public var bitrate: Int {
        bitrate(forFPS: recommendedFPS)
    }

    public var cgSize: CGSize {
        CGSize(width: pixelWidth, height: pixelHeight)
    }
}

/// 最高表底速度刻度（km/h）
public enum MaxSpeedScale: Int, CaseIterable, Codable, Sendable, Identifiable {
    case kmh60 = 60
    case kmh80 = 80
    case kmh100 = 100
    case kmh120 = 120

    public var id: Int { rawValue }
    public var title: String { "\(rawValue) km/h" }
    public var redlineThreshold: Double { Double(rawValue) * 0.80 }
}

/// 加速度显示单位
public enum AccelerationUnit: String, CaseIterable, Codable, Sendable, Identifiable {
    case gForce = "G"
    case metersPerSecondSquared = "m/s²"

    public var id: String { rawValue }
    public var title: String { rawValue }
}

/// 导航渲染模式
public enum NavDisplayMode: String, CaseIterable, Codable, Sendable, Identifiable {
    case darkStreetMap = "map"
    case simpleArrow = "simple"

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .darkStreetMap: return "暗黑街景导航"
        case .simpleArrow: return "简易大箭头模式"
        }
    }

    public var shortTitle: String {
        switch self {
        case .darkStreetMap: return "街景雷达地图"
        case .simpleArrow: return "简易大箭头"
        }
    }
}

/// 骑行导航路线偏好
public enum CyclingRouteMode: String, CaseIterable, Codable, Sendable, Identifiable {
    case electrobike = "electrobike"
    case bicycling = "bicycling"

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .electrobike: return "电动车模式"
        case .bicycling: return "自行车模式"
        }
    }
}

/// 屏幕布局模式：九号避让模式 vs 手机独立模式
public enum HUDSafeAreaMode: String, CaseIterable, Codable, Sendable, Identifiable {
    case ninebotAvoidance = "ninebot"
    case phoneStandalone = "standalone"

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .ninebotAvoidance: return "九号仪表避让模式"
        case .phoneStandalone: return "手机独立全屏模式"
        }
    }

    public var shortTitle: String {
        switch self {
        case .ninebotAvoidance: return "九号仪表避让"
        case .phoneStandalone: return "手机独立模式"
        }
    }
}

/// 全主题统一左上角高德导航窗开关（固定在左上角、统一分辨率，对全部 21 套主题生效）
public enum HUDNavWindowMode: String, CaseIterable, Codable, Sendable, Identifiable {
    case autoOnNav = "auto"
    case alwaysOn = "always"
    case off = "off"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .autoOnNav: return "导航时自动显示"
        case .alwaysOn: return "始终常驻显示"
        case .off: return "关闭（纯表盘）"
        }
    }

    public var shortTitle: String {
        switch self {
        case .autoOnNav: return "导航自动"
        case .alwaysOn: return "常驻显示"
        case .off: return "关闭"
        }
    }
}

/// 21 套内置旗舰 5 寸 / 7 寸仪表 UI 皮肤（全系支持统一左上角导航窗开关 + 胎压 + 下雨横幅 + 实时功率波形）：
/// - 官方经典（15 套）：战机导航、超跑导航、宝马 M、杜卡迪赛道、动能竞速、极简高亮、纯血超跑、跃马黄表、曲速穿梭、锋线竞速、钛曜巨盘、运动霓虹、超维引擎、星际光速、复古双盘
/// - 创意精选（6 套）：月球、光点、掌上街机、投币乐园、风线、轨道哨站
/// 仪表盘整体底色外观（深色版 / 白色版：全 21 套主题均支持一键切换，白色版不显示时间，深色版保持时间位置）
public enum HUDAppearanceMode: String, CaseIterable, Codable, Sendable, Identifiable {
    case dark = "dark"
    case light = "light"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .dark: return "深色版"
        case .light: return "白色版"
        }
    }

    public var shortTitle: String {
        switch self {
        case .dark: return "深色"
        case .light: return "白色"
        }
    }
}

public enum HUDThemeStyle: String, CaseIterable, Codable, Sendable, Identifiable {
    case fighterNav = "fighterNav"
    case gtCockpit = "gtCockpit"
    case bmwMSport = "bmwMSport"
    case ducatiTrack = "ducatiTrack"
    case kinetikRed = "kinetikRed"
    case daylightPro = "daylightPro"
    case pureGT = "pureGT"
    case scuderiaYellow = "scuderiaYellow"
    case warpTunnel = "warpTunnel"
    case bladeSport = "bladeSport"
    case apexDial = "apexDial"
    case cyberSport = "cyberSport"
    case hyperdrive = "hyperdrive"
    case interstellarWarp = "interstellarWarp"
    case classicTwinDial = "classicTwinDial"
    case moon = "moon"
    case lightDots = "lightDots"
    case pocketArcade = "pocketArcade"
    case coinOp = "coinOp"
    case windline = "windline"
    case orbitalPost = "orbitalPost"
    case pureMap = "pureMap"
    case auroraChord = "auroraChord"
    case firefly = "firefly"
    case powerFX = "powerFX"

    public var id: String { rawValue }

    /// 是否属于社区创意系列（供主题画廊分组浏览）
    public var isCreativeSeries: Bool {
        switch self {
        case .moon, .lightDots, .pocketArcade, .coinOp, .windline, .orbitalPost, .auroraChord, .firefly, .powerFX:
            return true
        default:
            return false
        }
    }

    /// 是否有专属定制风格化小地图或全屏大地图（其余由统一左上角无框导航窗按开关呈现）
    public var hasBuiltInStyledMiniMap: Bool {
        switch self {
        case .fighterNav, .gtCockpit, .bmwMSport, .ducatiTrack, .kinetikRed, .daylightPro, .pureMap:
            return true
        default:
            return false
        }
    }

    /// 兼容旧调用方
    public var hasMiniMap: Bool { hasBuiltInStyledMiniMap }

    /// 地图底图偏好（极简高亮使用原生亮色街景，其余暗黑街景）
    public var prefersLightMap: Bool {
        self == .daylightPro
    }

    public var title: String {
        switch self {
        case .fighterNav: return "战机导航"
        case .gtCockpit: return "超跑导航"
        case .bmwMSport: return "宝马 M 导航"
        case .ducatiTrack: return "杜卡迪赛道"
        case .kinetikRed: return "动能竞速"
        case .daylightPro: return "极简高亮"
        case .pureGT: return "纯血超跑"
        case .scuderiaYellow: return "跃马黄表"
        case .warpTunnel: return "曲速穿梭"
        case .bladeSport: return "锋线竞速"
        case .apexDial: return "钛曜巨盘"
        case .cyberSport: return "运动霓虹"
        case .hyperdrive: return "超维引擎"
        case .interstellarWarp: return "星际光速"
        case .classicTwinDial: return "复古双盘"
        case .moon: return "月球"
        case .lightDots: return "光点"
        case .pocketArcade: return "掌上街机"
        case .coinOp: return "投币乐园"
        case .windline: return "风线"
        case .orbitalPost: return "轨道哨站"
        case .pureMap: return "全屏地图"
        case .auroraChord: return "极光弦澜"
        case .firefly: return "萤火微光"
        case .powerFX: return "功率动效"
        }
    }

    public var englishTag: String {
        switch self {
        case .fighterNav: return "NAV HUD"
        case .gtCockpit: return "GT NAV"
        case .bmwMSport: return "M-SPORT"
        case .ducatiTrack: return "TRACK EVO"
        case .kinetikRed: return "KINETIK"
        case .daylightPro: return "DAYLIGHT"
        case .pureGT: return "PURE GT"
        case .scuderiaYellow: return "SCUDERIA"
        case .warpTunnel: return "WARP 3D"
        case .bladeSport: return "BLADE TFT"
        case .apexDial: return "APEX DIAL"
        case .cyberSport: return "CYBER NEON"
        case .hyperdrive: return "HYPERDRIVE"
        case .interstellarWarp: return "STARLIGHT"
        case .classicTwinDial: return "TWIN DIAL"
        case .moon: return "MOON HALO"
        case .lightDots: return "LIGHT DOTS"
        case .pocketArcade: return "ARCADE"
        case .coinOp: return "COIN-OP"
        case .windline: return "WINDLINE"
        case .orbitalPost: return "ORBITAL"
        case .pureMap: return "PURE MAP"
        case .auroraChord: return "AURORA"
        case .firefly: return "FIREFLY"
        case .powerFX: return "POWER FX"
        }
    }

    public var tagline: String {
        switch self {
        case .fighterNav: return "战机 HUD · 无框暗黑街景 + 倒 V 掠翼光刃"
        case .gtCockpit: return "超跑座舱 · 金属红针大表盘 + 圆形雷达地图"
        case .bmwMSport: return "M-Sport · M 蓝电光与经典折线爬坡功率带"
        case .ducatiTrack: return "杜卡迪赛道 · 22 格 LED 功率灯 + G 值遥测"
        case .kinetikRed: return "动能竞速 · 红白高对比 + 240° 开放功率弧"
        case .daylightPro: return "极简高亮 · 白底黑字烈日防反光首选"
        case .pureGT: return "纯血超跑 · 3D 金属拉丝功率/车速双圆表"
        case .scuderiaYellow: return "跃马黄表 · 法拉利 Giallo Modena 大表盘"
        case .warpTunnel: return "曲速穿梭 · 3D 透视八角隧道 + 随速星流光束"
        case .bladeSport: return "锋线竞速 · 黑底橙红重机斜坡折线功率条"
        case .apexDial: return "钛曜巨盘 · 克制原厂风钛灰朱红超大单表盘"
        case .cyberSport: return "运动霓虹 · 赛博青紫双弧与分段电光能量轨"
        case .hyperdrive: return "超维引擎 · 科幻双翼对称矢量与中心核心环"
        case .interstellarWarp: return "星际光速 · 放射粒子流 + 满功率全屏红温爆燃"
        case .classicTwinDial: return "复古双盘 · 机械速度/功率双圆表 + 满格扫表自检"
        case .moon: return "月球 · 极简纯黑随负荷变色月面光环"
        case .lightDots: return "光点 · 恒定节拍金色脉冲星阵"
        case .pocketArcade: return "掌上街机 · 复古 8-bit 像素荧光座舱"
        case .coinOp: return "投币乐园 · 紫晶霓虹棋盘复古街机台"
        case .windline: return "风线 · 极简空气动力流线随速飘带"
        case .orbitalPost: return "轨道哨站 · 航天器遥测轨道标尺与雷达弧"
        case .pureMap: return "全屏地图 · 高德全屏街景基底 + 左栏常驻车速与路线导航"
        case .auroraChord: return "极光弦澜 · 双层流动丝绸极光幕 + 随速天际光翼"
        case .firefly: return "萤火微光 · 浮游生物萤火粒子 + 呼吸等离子光环"
        case .powerFX: return "功率动效 · 肾上腺素负荷等级 + 动态等离功率波"
        }
    }

    public var accentRGB: (Double, Double, Double) {
        switch self {
        case .fighterNav: return (0.0, 0.90, 1.0)
        case .gtCockpit: return (1.0, 0.22, 0.30)
        case .bmwMSport: return (0.12, 0.62, 1.0)
        case .ducatiTrack: return (1.0, 0.42, 0.16)
        case .kinetikRed: return (0.96, 0.18, 0.32)
        case .daylightPro: return (0.12, 0.50, 1.0)
        case .pureGT: return (0.86, 0.20, 0.28)
        case .scuderiaYellow: return (1.0, 0.80, 0.0)
        case .warpTunnel: return (0.45, 0.72, 1.0)
        case .bladeSport: return (1.0, 0.38, 0.12)
        case .apexDial: return (0.92, 0.28, 0.22)
        case .cyberSport: return (0.72, 0.35, 1.0)
        case .hyperdrive: return (0.0, 0.95, 0.78)
        case .interstellarWarp: return (1.0, 0.44, 0.16)
        case .classicTwinDial: return (0.98, 0.52, 0.18)
        case .moon: return (0.85, 0.88, 0.96)
        case .lightDots: return (1.0, 0.78, 0.24)
        case .pocketArcade: return (0.20, 0.95, 0.48)
        case .coinOp: return (0.82, 0.36, 1.0)
        case .windline: return (0.36, 0.84, 1.0)
        case .orbitalPost: return (0.98, 0.62, 0.18)
        case .pureMap: return (0.09, 0.47, 1.0)
        case .auroraChord: return (0.18, 0.92, 0.76)
        case .firefly: return (0.56, 0.98, 0.42)
        case .powerFX: return (1.0, 0.34, 0.56)
        }
    }
}

/// 速度融合 GPS 内部延迟补偿预设（Smith Predictor τ）
public enum GPSLagPreset: String, CaseIterable, Codable, Sendable, Identifiable {
    case light = "light"
    case recommended = "recommended"
    case aggressive = "aggressive"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .light: return "轻柔 0.8s"
        case .recommended: return "推荐 1.4s"
        case .aggressive: return "激进 2.0s"
        }
    }

    public var lagSeconds: TimeInterval {
        switch self {
        case .light: return 0.8
        case .recommended: return 1.4
        case .aggressive: return 2.0
        }
    }
}

/// 颠簸路面抗抖动滤波强度
public enum BumpFilterLevel: String, CaseIterable, Codable, Sendable, Identifiable {
    case standard = "standard"
    case strong = "strong"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .standard: return "标准抗震"
        case .strong: return "强抗颠簸"
        }
    }
}

/// 彦阳保护板电流方向极性配置（兼容不同固件/接线方向，确保加速输出为正、动能回收为负）
public enum YYBMSCurrentPolarity: String, CaseIterable, Codable, Sendable, Identifiable {
    case auto = "auto"
    case normal = "normal"
    case inverted = "inverted"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .auto: return "自动识别"
        case .normal: return "正向原始"
        case .inverted: return "反向取反"
        }
    }
}

/// App 外观主题模式（跟随系统 / 浅色 / 深色）
public enum AppColorSchemePreference: String, CaseIterable, Codable, Sendable, Identifiable {
    case system = "system"
    case light = "light"
    case dark = "dark"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .system: return "跟随系统"
        case .light: return "浅色"
        case .dark: return "深色"
        }
    }
}

/// 持久化应用设置
public struct AppSettings: Codable, Equatable, Sendable {
    public var appColorScheme: AppColorSchemePreference = .system
    public var hudAppearanceMode: HUDAppearanceMode = .dark
    public var themeStyle: HUDThemeStyle = .fighterNav
    public var screenSize: DashboardScreenSize = .fiveInch
    public var targetIP: String = "192.168.1.1"
    public var targetFPS: Int = 20
    public var idleLowFPSDrainEnabled: Bool = true
    public var maxSpeedScale: MaxSpeedScale = .kmh80
    public var maxPowerWatts: Double = 3600
    public var maxRegenWatts: Double = 1200
    public var accelerationUnit: AccelerationUnit = .gForce
    public var navDisplayMode: NavDisplayMode = .darkStreetMap
    public var cyclingRouteMode: CyclingRouteMode = .electrobike
    public var safeAreaMode: HUDSafeAreaMode = .ninebotAvoidance
    public var batteryNominalVoltage: Double = 54.0
    public var batteryCapacityAh: Double = 90.0
    public var whPerKm: Double = 28.0
    public var mockModeEnabled: Bool = false
    public var lockScreenKeepAlive: Bool = true
    public var gpsLagPreset: GPSLagPreset = .recommended
    public var bumpFilterLevel: BumpFilterLevel = .standard
    public var bmsCurrentPolarity: YYBMSCurrentPolarity = .auto
    public var ninebotBLEAutoWakeEnabled: Bool = true
    public var ninebotTFTProjectionMode: NinebotTFTProjectionMode = .simpleNavi
    public var preferNinebotBLESpeed: Bool = true
    public var hallSpeedMultiplier: Double = 1.000
    public var hallAutoCalibrateEnabled: Bool = true
    public var hallLeadCompensationEnabled: Bool = true
    public var hallLeadSeconds: Double = 0.16
    public var ninebotTirePressureEnabled: Bool = true
    public var navWindowMode: HUDNavWindowMode = .autoOnNav
    public var weatherAlertEnabled: Bool = true
    public var mockRainPreviewEnabled: Bool = false
    public var powerWaveformOverlayEnabled: Bool = false
    public var favoriteThemeIDs: [String] = []
    public var nitroConfig: NitroBoostConfig = NitroBoostConfig()
    public var mockNitroPreviewEnabled: Bool = false
    public var lastSeenWhatsNewVersion: String = ""

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        appColorScheme = try c.decodeIfPresent(AppColorSchemePreference.self, forKey: .appColorScheme) ?? .system
        hudAppearanceMode = try c.decodeIfPresent(HUDAppearanceMode.self, forKey: .hudAppearanceMode) ?? .dark
        themeStyle = try c.decodeIfPresent(HUDThemeStyle.self, forKey: .themeStyle) ?? .fighterNav
        screenSize = try c.decodeIfPresent(DashboardScreenSize.self, forKey: .screenSize) ?? .fiveInch
        targetIP = try c.decodeIfPresent(String.self, forKey: .targetIP) ?? "192.168.1.1"
        let decodedFPS = try c.decodeIfPresent(Int.self, forKey: .targetFPS) ?? screenSize.recommendedFPS
        targetFPS = min(max(5, decodedFPS), screenSize.maxFPS)
        idleLowFPSDrainEnabled = try c.decodeIfPresent(Bool.self, forKey: .idleLowFPSDrainEnabled) ?? true
        maxSpeedScale = try c.decodeIfPresent(MaxSpeedScale.self, forKey: .maxSpeedScale) ?? .kmh80
        let decodedMaxPower = try c.decodeIfPresent(Double.self, forKey: .maxPowerWatts) ?? 3600
        maxPowerWatts = decodedMaxPower.isFinite ? min(max(500, decodedMaxPower), 50_000) : 3600
        let decodedMaxRegen = try c.decodeIfPresent(Double.self, forKey: .maxRegenWatts) ?? 1200
        maxRegenWatts = decodedMaxRegen.isFinite ? min(max(200, decodedMaxRegen), 20_000) : 1200
        accelerationUnit = try c.decodeIfPresent(AccelerationUnit.self, forKey: .accelerationUnit) ?? .gForce
        navDisplayMode = try c.decodeIfPresent(NavDisplayMode.self, forKey: .navDisplayMode) ?? .darkStreetMap
        cyclingRouteMode = try c.decodeIfPresent(CyclingRouteMode.self, forKey: .cyclingRouteMode) ?? .electrobike
        safeAreaMode = try c.decodeIfPresent(HUDSafeAreaMode.self, forKey: .safeAreaMode) ?? .ninebotAvoidance
        let decodedVoltage = try c.decodeIfPresent(Double.self, forKey: .batteryNominalVoltage) ?? 54.0
        batteryNominalVoltage = decodedVoltage.isFinite ? min(max(12.0, decodedVoltage), 200.0) : 54.0
        let decodedCap = try c.decodeIfPresent(Double.self, forKey: .batteryCapacityAh) ?? 90.0
        batteryCapacityAh = decodedCap.isFinite ? min(max(5.0, decodedCap), 500.0) : 90.0
        let decodedWhPerKm = try c.decodeIfPresent(Double.self, forKey: .whPerKm) ?? 28.0
        whPerKm = decodedWhPerKm.isFinite ? min(max(5.0, decodedWhPerKm), 300.0) : 28.0
        mockModeEnabled = try c.decodeIfPresent(Bool.self, forKey: .mockModeEnabled) ?? false
        lockScreenKeepAlive = try c.decodeIfPresent(Bool.self, forKey: .lockScreenKeepAlive) ?? true
        gpsLagPreset = try c.decodeIfPresent(GPSLagPreset.self, forKey: .gpsLagPreset) ?? .recommended
        bumpFilterLevel = try c.decodeIfPresent(BumpFilterLevel.self, forKey: .bumpFilterLevel) ?? .standard
        bmsCurrentPolarity = try c.decodeIfPresent(YYBMSCurrentPolarity.self, forKey: .bmsCurrentPolarity) ?? .auto
        ninebotBLEAutoWakeEnabled = try c.decodeIfPresent(Bool.self, forKey: .ninebotBLEAutoWakeEnabled) ?? true
        ninebotTFTProjectionMode = try c.decodeIfPresent(NinebotTFTProjectionMode.self, forKey: .ninebotTFTProjectionMode) ?? .simpleNavi
        preferNinebotBLESpeed = try c.decodeIfPresent(Bool.self, forKey: .preferNinebotBLESpeed) ?? true
        let decodedMultiplier = try c.decodeIfPresent(Double.self, forKey: .hallSpeedMultiplier) ?? 1.000
        hallSpeedMultiplier = HallGPSSpeedCalibrator.clampMultiplier(decodedMultiplier)
        hallAutoCalibrateEnabled = try c.decodeIfPresent(Bool.self, forKey: .hallAutoCalibrateEnabled) ?? true
        hallLeadCompensationEnabled = try c.decodeIfPresent(Bool.self, forKey: .hallLeadCompensationEnabled) ?? true
        let decodedLead = try c.decodeIfPresent(Double.self, forKey: .hallLeadSeconds) ?? 0.16
        hallLeadSeconds = min(HallGPSSpeedCalibrator.maxLeadSeconds, max(0.0, decodedLead))
        ninebotTirePressureEnabled = try c.decodeIfPresent(Bool.self, forKey: .ninebotTirePressureEnabled) ?? true
        navWindowMode = try c.decodeIfPresent(HUDNavWindowMode.self, forKey: .navWindowMode) ?? .autoOnNav
        weatherAlertEnabled = try c.decodeIfPresent(Bool.self, forKey: .weatherAlertEnabled) ?? true
        mockRainPreviewEnabled = try c.decodeIfPresent(Bool.self, forKey: .mockRainPreviewEnabled) ?? false
        powerWaveformOverlayEnabled = try c.decodeIfPresent(Bool.self, forKey: .powerWaveformOverlayEnabled) ?? false
        favoriteThemeIDs = try c.decodeIfPresent([String].self, forKey: .favoriteThemeIDs) ?? []
        nitroConfig = try c.decodeIfPresent(NitroBoostConfig.self, forKey: .nitroConfig) ?? NitroBoostConfig()
        mockNitroPreviewEnabled = try c.decodeIfPresent(Bool.self, forKey: .mockNitroPreviewEnabled) ?? false
        lastSeenWhatsNewVersion = try c.decodeIfPresent(String.self, forKey: .lastSeenWhatsNewVersion) ?? ""
    }

    public var effectiveFPS: Int {
        min(max(5, targetFPS), screenSize.maxFPS)
    }
}

/// 遥测数据源标识
public enum TelemetrySourceBadge: String, Sendable {
    case yybms = "彦阳"
    case gpsOnly = "GPS"
    case mock = "模拟"
}

/// 单帧渲染所需的完整 HUD 状态快照（纯值类型，线程安全）
public struct HUDRenderState: Sendable {
    public var themeStyle: HUDThemeStyle
    public var appearanceMode: HUDAppearanceMode
    public var timestamp: Date
    public var speedKmh: Double
    public var maxSpeedScale: MaxSpeedScale

    /// 纵向加速度（单位：G，正值为推背加速，负值为刹车减速）
    public var longitudinalG: Double
    public var accelerationUnit: AccelerationUnit

    /// 彦阳保护板实时电门功率（W）：正值输出，负值动能回收；nil 表示无有效功率数据
    public var powerWatts: Int?
    public var peakPowerWatts: Int
    public var peakRegenWatts: Int
    public var maxPowerWatts: Double
    public var maxRegenWatts: Double

    /// 行程统计
    public var tripDistanceKm: Double
    public var maxSpeedKmh: Double
    public var avgSpeedKmh: Double
    public var rideDurationSeconds: TimeInterval

    /// 电池状态（YYBMS 实时）
    public var socPercent: Int?
    public var voltageVolts: Double?
    public var currentAmps: Double?
    public var estimatedRangeKm: Double?
    public var mosTemperatureC: Double?
    public var maxBatteryTemperatureC: Double?
    public var cellDeltaVolts: Double?
    public var bmsHasAlarm: Bool
    public var bmsAlarmSummary: String?
    public var bmsConnected: Bool
    public var gpsLocked: Bool
    public var sourceBadge: TelemetrySourceBadge
    public var tirePressure: TirePressureReading?

    /// 航向（0..<360°，0=北）
    public var headingDegrees: Double

    /// 导航与底图
    public var navState: NavHUDState
    public var navDisplayMode: NavDisplayMode
    public var navWindowMode: HUDNavWindowMode
    public var cyclingRouteMode: CyclingRouteMode
    public var safeAreaMode: HUDSafeAreaMode
    public var weatherState: WeatherHUDState
    public var nowUptime: TimeInterval

    /// 动画相位（秒，用于微妙雷达扫描与红线脉冲）
    public var animationTime: TimeInterval

    /// 实时功率波形历史（近 15 秒 60 点）、功率波形浮窗开关、双圆扫表自检相位（0..<1 扫表中，1.0 正常）
    public var powerHistoryWatts: [Int]
    public var showPowerWaveformCard: Bool
    public var sweepProgress: Double
    public var nitroState: NitroRenderState

    /// 统一判定当前帧是否需要在左上角显示高德导航窗（全 21 套主题统一受 `navWindowMode` 控制）
    /// 当前帧是否为白色版外观（全局切白色版，或当前主题为极简高亮均生效；白色版不显示时间）
    public var isLightAppearance: Bool {
        appearanceMode == .light || themeStyle.prefersLightMap
    }

    public var shouldShowNavWindow: Bool {
        switch navWindowMode {
        case .off: return false
        case .alwaysOn: return true
        case .autoOnNav: return navState.isNavigating
        }
    }

    public init(
        themeStyle: HUDThemeStyle = .fighterNav,
        appearanceMode: HUDAppearanceMode = .dark,
        timestamp: Date = Date(),
        speedKmh: Double = 0,
        maxSpeedScale: MaxSpeedScale = .kmh80,
        longitudinalG: Double = 0,
        accelerationUnit: AccelerationUnit = .gForce,
        powerWatts: Int? = nil,
        peakPowerWatts: Int = 0,
        peakRegenWatts: Int = 0,
        maxPowerWatts: Double = 3600,
        maxRegenWatts: Double = 1200,
        tripDistanceKm: Double = 0,
        maxSpeedKmh: Double = 0,
        avgSpeedKmh: Double = 0,
        rideDurationSeconds: TimeInterval = 0,
        socPercent: Int? = nil,
        voltageVolts: Double? = nil,
        currentAmps: Double? = nil,
        estimatedRangeKm: Double? = nil,
        mosTemperatureC: Double? = nil,
        maxBatteryTemperatureC: Double? = nil,
        cellDeltaVolts: Double? = nil,
        bmsHasAlarm: Bool = false,
        bmsAlarmSummary: String? = nil,
        bmsConnected: Bool = false,
        gpsLocked: Bool = false,
        sourceBadge: TelemetrySourceBadge = .gpsOnly,
        tirePressure: TirePressureReading? = nil,
        headingDegrees: Double = 0,
        navState: NavHUDState = .freeCruise(),
        navDisplayMode: NavDisplayMode = .darkStreetMap,
        navWindowMode: HUDNavWindowMode = .autoOnNav,
        cyclingRouteMode: CyclingRouteMode = .electrobike,
        safeAreaMode: HUDSafeAreaMode = .ninebotAvoidance,
        weatherState: WeatherHUDState = WeatherHUDState(),
        nowUptime: TimeInterval = 0,
        animationTime: TimeInterval = 0,
        powerHistoryWatts: [Int] = [],
        showPowerWaveformCard: Bool = false,
        sweepProgress: Double = 1.0,
        nitroState: NitroRenderState = NitroRenderState()
    ) {
        self.themeStyle = themeStyle
        self.appearanceMode = appearanceMode
        self.timestamp = timestamp
        self.speedKmh = speedKmh
        self.maxSpeedScale = maxSpeedScale
        self.longitudinalG = longitudinalG
        self.accelerationUnit = accelerationUnit
        self.powerWatts = powerWatts
        self.peakPowerWatts = peakPowerWatts
        self.peakRegenWatts = peakRegenWatts
        self.maxPowerWatts = maxPowerWatts
        self.maxRegenWatts = maxRegenWatts
        self.tripDistanceKm = tripDistanceKm
        self.maxSpeedKmh = maxSpeedKmh
        self.avgSpeedKmh = avgSpeedKmh
        self.rideDurationSeconds = rideDurationSeconds
        self.socPercent = socPercent
        self.voltageVolts = voltageVolts
        self.currentAmps = currentAmps
        self.estimatedRangeKm = estimatedRangeKm
        self.mosTemperatureC = mosTemperatureC
        self.maxBatteryTemperatureC = maxBatteryTemperatureC
        self.cellDeltaVolts = cellDeltaVolts
        self.bmsHasAlarm = bmsHasAlarm
        self.bmsAlarmSummary = bmsAlarmSummary
        self.bmsConnected = bmsConnected
        self.gpsLocked = gpsLocked
        self.sourceBadge = sourceBadge
        self.tirePressure = tirePressure
        self.headingDegrees = headingDegrees
        self.navState = navState
        self.navDisplayMode = navDisplayMode
        self.navWindowMode = navWindowMode
        self.cyclingRouteMode = cyclingRouteMode
        self.safeAreaMode = safeAreaMode
        self.weatherState = weatherState
        self.nowUptime = nowUptime
        self.animationTime = animationTime
        self.powerHistoryWatts = powerHistoryWatts
        self.showPowerWaveformCard = showPowerWaveformCard
        self.sweepProgress = sweepProgress
        self.nitroState = nitroState
    }

    public var isRedline: Bool {
        speedKmh.isFinite && speedKmh >= maxSpeedScale.redlineThreshold
    }

    public var normalizedHeadingInt: Int {
        guard headingDegrees.isFinite else { return 0 }
        let rounded = Int(headingDegrees.rounded())
        return ((rounded % 360) + 360) % 360
    }

    public var compassCardinal: String {
        guard headingDegrees.isFinite else { return "N" }
        let dirs = ["N", "NE", "E", "SE", "S", "SW", "W", "NW"]
        let normalized = ((headingDegrees.truncatingRemainder(dividingBy: 360)) + 360).truncatingRemainder(dividingBy: 360)
        let idx = ((normalized + 22.5) / 45.0).safeRoundedInt(.down) % 8
        return dirs[max(0, min(7, idx))]
    }
}

public extension Double {
    /// 防止 `NaN` / `±Inf` 在 `Int(Double)` 时触发 Swift fatal trap
    func safeRoundedInt(_ rule: FloatingPointRoundingRule = .toNearestOrAwayFromZero, fallback: Int = 0) -> Int {
        guard isFinite else { return fallback }
        let r = rounded(rule)
        guard r.isFinite, r >= Double(Int.min / 2), r <= Double(Int.max / 2) else { return fallback }
        return Int(r)
    }

    /// 将非有限浮点值收敛为安全默认值
    func finiteOr(_ fallback: Double = 0) -> Double {
        isFinite ? self : fallback
    }
}

public extension CGFloat {
    func finiteOr(_ fallback: CGFloat = 0) -> CGFloat {
        isFinite ? self : fallback
    }
}
