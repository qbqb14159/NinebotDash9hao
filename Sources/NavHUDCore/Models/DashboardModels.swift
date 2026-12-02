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
        case .fiveInch: return 15
        case .sevenInch: return 20
        }
    }

    public var maxFPS: Int {
        switch self {
        case .fiveInch: return 30
        case .sevenInch: return 25
        }
    }

    public var bitrate: Int {
        switch self {
        case .fiveInch: return 1_500_000
        case .sevenInch: return 2_000_000
        }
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

/// 10 套内置旗舰 5 寸仪表 UI 皮肤（全系支持高德导航热插拔与无框暗角融合）：
/// - 6 套常驻专属小地图窗（含暗黑/亮色街景 + 战术雷达 + 简易大箭头）
/// - 4 套纯表盘竞速/科幻皮肤（平时纯净满屏大表盘，开导航自动热插拔无框导航窗）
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

    public var id: String { rawValue }

    /// 是否带常驻导航小地图窗（其余纯表盘皮肤在开启导航时自动热插拔无框导航窗）
    public var hasMiniMap: Bool {
        switch self {
        case .pureGT, .scuderiaYellow, .warpTunnel, .bladeSport: return false
        default: return true
        }
    }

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
        case .pureGT: return "PURE GT · 热插拔"
        case .scuderiaYellow: return "SCUDERIA · 热插拔"
        case .warpTunnel: return "WARP TUNNEL · 3D"
        case .bladeSport: return "BLADE SPORT · 机车"
        }
    }

    public var tagline: String {
        switch self {
        case .fighterNav: return "常驻小地图 · 无框暗黑街景 + 倒 V 掠翼光刃"
        case .gtCockpit: return "常驻小地图 · 左侧圆形雷达地图表盘 + 金属红针"
        case .bmwMSport: return "常驻小地图 · M 蓝地图窗 + 经典折线功率带"
        case .ducatiTrack: return "常驻小地图 · 碳纤赛道地图 + 22 格 LED 功率灯"
        case .kinetikRed: return "常驻小地图 · 红白机能地图 + 240° 开放功率弧"
        case .daylightPro: return "常驻小地图 · 亮色街景白底黑字 · 烈日首选"
        case .pureGT: return "纯表盘 · 3D 金属双圆表（开导航自动热插拔）"
        case .scuderiaYellow: return "纯表盘 · 法拉利跃马黄大表盘（开导航自动热插拔）"
        case .warpTunnel: return "3D 透视曲速隧道 + 随速星流光束 + 等离子推进带"
        case .bladeSport: return "黑底橙红重机 TFT · 经典斜坡折线功率条与峰值灯"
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
    public var themeStyle: HUDThemeStyle = .fighterNav
    public var screenSize: DashboardScreenSize = .fiveInch
    public var targetIP: String = "192.168.1.1"
    public var targetFPS: Int = 15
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
    public var ninebotTirePressureEnabled: Bool = true

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        appColorScheme = try c.decodeIfPresent(AppColorSchemePreference.self, forKey: .appColorScheme) ?? .system
        themeStyle = try c.decodeIfPresent(HUDThemeStyle.self, forKey: .themeStyle) ?? .fighterNav
        screenSize = try c.decodeIfPresent(DashboardScreenSize.self, forKey: .screenSize) ?? .fiveInch
        targetIP = try c.decodeIfPresent(String.self, forKey: .targetIP) ?? "192.168.1.1"
        targetFPS = try c.decodeIfPresent(Int.self, forKey: .targetFPS) ?? 15
        idleLowFPSDrainEnabled = try c.decodeIfPresent(Bool.self, forKey: .idleLowFPSDrainEnabled) ?? true
        maxSpeedScale = try c.decodeIfPresent(MaxSpeedScale.self, forKey: .maxSpeedScale) ?? .kmh80
        maxPowerWatts = try c.decodeIfPresent(Double.self, forKey: .maxPowerWatts) ?? 3600
        maxRegenWatts = try c.decodeIfPresent(Double.self, forKey: .maxRegenWatts) ?? 1200
        accelerationUnit = try c.decodeIfPresent(AccelerationUnit.self, forKey: .accelerationUnit) ?? .gForce
        navDisplayMode = try c.decodeIfPresent(NavDisplayMode.self, forKey: .navDisplayMode) ?? .darkStreetMap
        cyclingRouteMode = try c.decodeIfPresent(CyclingRouteMode.self, forKey: .cyclingRouteMode) ?? .electrobike
        safeAreaMode = try c.decodeIfPresent(HUDSafeAreaMode.self, forKey: .safeAreaMode) ?? .ninebotAvoidance
        batteryNominalVoltage = try c.decodeIfPresent(Double.self, forKey: .batteryNominalVoltage) ?? 54.0
        batteryCapacityAh = try c.decodeIfPresent(Double.self, forKey: .batteryCapacityAh) ?? 90.0
        whPerKm = try c.decodeIfPresent(Double.self, forKey: .whPerKm) ?? 28.0
        mockModeEnabled = try c.decodeIfPresent(Bool.self, forKey: .mockModeEnabled) ?? false
        lockScreenKeepAlive = try c.decodeIfPresent(Bool.self, forKey: .lockScreenKeepAlive) ?? true
        gpsLagPreset = try c.decodeIfPresent(GPSLagPreset.self, forKey: .gpsLagPreset) ?? .recommended
        bumpFilterLevel = try c.decodeIfPresent(BumpFilterLevel.self, forKey: .bumpFilterLevel) ?? .standard
        bmsCurrentPolarity = try c.decodeIfPresent(YYBMSCurrentPolarity.self, forKey: .bmsCurrentPolarity) ?? .auto
        ninebotBLEAutoWakeEnabled = try c.decodeIfPresent(Bool.self, forKey: .ninebotBLEAutoWakeEnabled) ?? true
        ninebotTFTProjectionMode = try c.decodeIfPresent(NinebotTFTProjectionMode.self, forKey: .ninebotTFTProjectionMode) ?? .simpleNavi
        preferNinebotBLESpeed = try c.decodeIfPresent(Bool.self, forKey: .preferNinebotBLESpeed) ?? true
        ninebotTirePressureEnabled = try c.decodeIfPresent(Bool.self, forKey: .ninebotTirePressureEnabled) ?? true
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
    public var cyclingRouteMode: CyclingRouteMode
    public var safeAreaMode: HUDSafeAreaMode

    /// 动画相位（秒，用于微妙雷达扫描与红线脉冲）
    public var animationTime: TimeInterval

    public init(
        themeStyle: HUDThemeStyle = .fighterNav,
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
        cyclingRouteMode: CyclingRouteMode = .electrobike,
        safeAreaMode: HUDSafeAreaMode = .ninebotAvoidance,
        animationTime: TimeInterval = 0
    ) {
        self.themeStyle = themeStyle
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
        self.cyclingRouteMode = cyclingRouteMode
        self.safeAreaMode = safeAreaMode
        self.animationTime = animationTime
    }

    public var isRedline: Bool {
        speedKmh >= maxSpeedScale.redlineThreshold
    }

    public var compassCardinal: String {
        let dirs = ["N", "NE", "E", "SE", "S", "SW", "W", "NW"]
        let normalized = ((headingDegrees.truncatingRemainder(dividingBy: 360)) + 360).truncatingRemainder(dividingBy: 360)
        let idx = Int(((normalized + 22.5) / 45.0).rounded(.down)) % 8
        return dirs[idx]
    }
}
