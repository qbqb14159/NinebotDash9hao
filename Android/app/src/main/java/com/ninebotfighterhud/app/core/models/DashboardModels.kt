package com.ninebotfighterhud.app.core.models

import android.graphics.Bitmap
import com.ninebotfighterhud.app.core.ble.NinebotTFTProjectionMode
import com.ninebotfighterhud.app.core.ble.TirePressureReading
import com.ninebotfighterhud.app.core.telemetry.HallGPSSpeedCalibrator
import com.ninebotfighterhud.app.core.telemetry.NitroBoostConfig
import com.ninebotfighterhud.app.core.telemetry.NitroRenderState
import com.ninebotfighterhud.app.core.weather.WeatherHUDState
import kotlin.math.floor

/** 九号全彩仪表尺寸预设（专注 5 寸 848×480 主力屏，保留 7 寸扩展支持） */
enum class DashboardScreenSize(
    val rawValue: String,
    val title: String,
    val shortTitle: String,
    val segmentedTitle: String,
    val protocolSubtitle: String,
    val pixelWidth: Int,
    val pixelHeight: Int,
    val recommendedFPS: Int,
    val maxFPS: Int,
    val bitrate: Int
) {
    FIVE_INCH(
        rawValue = "fiveInch",
        title = "5 寸全彩屏（848×480 · H.264/UDP）",
        shortTitle = "5 寸",
        segmentedTitle = "5 寸 · 848×480",
        protocolSubtitle = "H.264/UDP",
        pixelWidth = 848,
        pixelHeight = 480,
        recommendedFPS = 20,
        maxFPS = 30,
        bitrate = 1_500_000
    ),
    SEVEN_INCH(
        rawValue = "sevenInch",
        title = "7 寸全彩屏（1024×600 · H.264/KCP）",
        shortTitle = "7 寸",
        segmentedTitle = "7 寸 · 1024×600",
        protocolSubtitle = "H.264/KCP",
        pixelWidth = 1024,
        pixelHeight = 600,
        recommendedFPS = 20,
        maxFPS = 30,
        bitrate = 2_000_000
    );

    val defaultTargetIP: String get() = "192.168.1.1"

    val fpsPresets: List<Int>
        get() = when (this) {
            FIVE_INCH -> listOf(15, 20, 25, 30)
            SEVEN_INCH -> listOf(15, 20, 25, 30)
        }

    fun bitrateForFPS(fps: Int): Int = when (this) {
        FIVE_INCH -> when {
            fps <= 15 -> 1_200_000
            fps <= 20 -> 1_500_000
            fps <= 25 -> 1_700_000
            else -> 1_800_000
        }
        SEVEN_INCH -> when {
            fps <= 15 -> 1_600_000
            fps <= 20 -> 2_000_000
            fps <= 25 -> 2_200_000
            else -> 2_400_000
        }
    }

    companion object {
        fun fromRaw(raw: String?): DashboardScreenSize =
            entries.firstOrNull { it.rawValue == raw } ?: FIVE_INCH
    }
}

enum class MaxSpeedScale(val kmh: Int) {
    KMH_60(60),
    KMH_80(80),
    KMH_100(100),
    KMH_120(120);

    val title: String get() = "$kmh km/h"
    val redlineThreshold: Double get() = kmh * 0.80

    companion object {
        fun fromInt(v: Int): MaxSpeedScale = entries.firstOrNull { it.kmh == v } ?: KMH_80
    }
}

enum class AccelerationUnit(val rawValue: String, val title: String) {
    G_FORCE("G", "G"),
    METERS_PER_SECOND_SQUARED("m/s²", "m/s²");

    companion object {
        fun fromRaw(raw: String?): AccelerationUnit =
            entries.firstOrNull { it.rawValue == raw } ?: G_FORCE
    }
}

enum class NavDisplayMode(val rawValue: String, val title: String, val shortTitle: String) {
    DARK_STREET_MAP("map", "暗黑街景导航", "街景雷达地图"),
    SIMPLE_ARROW("simple", "简易大箭头模式", "简易大箭头");

    companion object {
        fun fromRaw(raw: String?): NavDisplayMode =
            entries.firstOrNull { it.rawValue == raw } ?: DARK_STREET_MAP
    }
}

enum class CyclingRouteMode(val rawValue: String, val title: String) {
    ELECTROBIKE("electrobike", "电动车模式"),
    BICYCLING("bicycling", "自行车模式");

    companion object {
        fun fromRaw(raw: String?): CyclingRouteMode =
            entries.firstOrNull { it.rawValue == raw } ?: ELECTROBIKE
    }
}

enum class HUDSafeAreaMode(val rawValue: String, val title: String, val shortTitle: String) {
    NINEBOT_AVOIDANCE("ninebot", "九号仪表避让模式", "九号仪表避让"),
    PHONE_STANDALONE("standalone", "手机独立全屏模式", "手机独立模式");

    companion object {
        fun fromRaw(raw: String?): HUDSafeAreaMode =
            entries.firstOrNull { it.rawValue == raw } ?: NINEBOT_AVOIDANCE
    }
}

enum class HUDNavWindowMode(val rawValue: String, val title: String, val shortTitle: String) {
    AUTO_ON_NAV("auto", "导航时自动显示", "导航自动"),
    ALWAYS_ON("always", "始终常驻显示", "常驻显示"),
    OFF("off", "关闭（纯表盘）", "关闭");

    companion object {
        fun fromRaw(raw: String?): HUDNavWindowMode =
            entries.firstOrNull { it.rawValue == raw } ?: AUTO_ON_NAV
    }
}

/** 仪表盘整体底色外观（深色版 / 白色版：全 21 套主题均支持一键切换，白色版不显示时间，深色版保持时间位置） */
enum class HUDAppearanceMode(val rawValue: String, val title: String, val shortTitle: String) {
    DARK("dark", "深色版", "深色"),
    LIGHT("light", "白色版", "白色");

    companion object {
        fun fromRaw(raw: String?): HUDAppearanceMode =
            entries.firstOrNull { it.rawValue == raw } ?: DARK
    }
}

/** 21 套内置旗舰 5 寸 / 7 寸仪表 UI 皮肤（与 iOS v1.2.0 100% 对齐） */
enum class HUDThemeStyle(
    val rawValue: String,
    val title: String,
    val englishTag: String,
    val tagline: String,
    val accentHex: Long,
    val isCreativeSeries: Boolean,
    val hasBuiltInStyledMiniMap: Boolean,
    val prefersLightMap: Boolean = false
) {
    FIGHTER_NAV("fighterNav", "战机导航", "NAV HUD", "战机 HUD · 无框暗黑街景 + 倒 V 掠翼光刃", 0xFF00E6FF, false, true),
    GT_COCKPIT("gtCockpit", "超跑导航", "GT NAV", "超跑座舱 · 金属红针大表盘 + 圆形雷达地图", 0xFFFF384D, false, true),
    BMW_M_SPORT("bmwMSport", "宝马 M 导航", "M-SPORT", "M-Sport · M 蓝电光与经典折线爬坡功率带", 0xFF1F9EFF, false, true),
    DUCATI_TRACK("ducatiTrack", "杜卡迪赛道", "TRACK EVO", "杜卡迪赛道 · 22 格 LED 功率灯 + G 值遥测", 0xFFFF6B29, false, true),
    KINETIK_RED("kinetikRed", "动能竞速", "KINETIK", "动能竞速 · 红白高对比 + 240° 开放功率弧", 0xFFF52E52, false, true),
    DAYLIGHT_PRO("daylightPro", "极简高亮", "DAYLIGHT", "极简高亮 · 白底黑字烈日防反光首选", 0xFF1F80FF, false, true, prefersLightMap = true),
    PURE_GT("pureGT", "纯血超跑", "PURE GT", "纯血超跑 · 3D 金属拉丝功率/车速双圆表", 0xFFDB3347, false, false),
    SCUDERIA_YELLOW("scuderiaYellow", "跃马黄表", "SCUDERIA", "跃马黄表 · 法拉利 Giallo Modena 大表盘", 0xFFFFCC00, false, false),
    WARP_TUNNEL("warpTunnel", "曲速穿梭", "WARP 3D", "曲速穿梭 · 3D 透视八角隧道 + 随速星流光束", 0xFF73B8FF, false, false),
    BLADE_SPORT("bladeSport", "锋线竞速", "BLADE TFT", "锋线竞速 · 黑底橙红重机斜坡折线功率条", 0xFFFF611F, false, false),
    APEX_DIAL("apexDial", "钛曜巨盘", "APEX DIAL", "钛曜巨盘 · 克制原厂风钛灰朱红超大单表盘", 0xFFEB4738, false, false),
    CYBER_SPORT("cyberSport", "运动霓虹", "CYBER NEON", "运动霓虹 · 赛博青紫双弧与分段电光能量轨", 0xFFB859FF, false, false),
    HYPERDRIVE("hyperdrive", "超维引擎", "HYPERDRIVE", "超维引擎 · 科幻双翼对称矢量与中心核心环", 0xFF00F2C7, false, false),
    INTERSTELLAR_WARP("interstellarWarp", "星际光速", "STARLIGHT", "星际光速 · 放射粒子流 + 满功率全屏红温爆燃", 0xFFFF7029, false, false),
    CLASSIC_TWIN_DIAL("classicTwinDial", "复古双盘", "TWIN DIAL", "复古双盘 · 机械速度/功率双圆表 + 满格扫表自检", 0xFFFA852E, false, false),
    MOON("moon", "月球", "MOON HALO", "月球 · 极简纯黑随负荷变色月面光环", 0xFFD9E0F5, true, false),
    LIGHT_DOTS("lightDots", "光点", "LIGHT DOTS", "光点 · 恒定节拍金色脉冲星阵", 0xFFFFC73D, true, false),
    POCKET_ARCADE("pocketArcade", "掌上街机", "ARCADE", "掌上街机 · 复古 8-bit 像素荧光座舱", 0xFF33F27A, true, false),
    COIN_OP("coinOp", "投币乐园", "COIN-OP", "投币乐园 · 紫晶霓虹棋盘复古街机台", 0xFFD15CFF, true, false),
    WINDLINE("windline", "风线", "WINDLINE", "风线 · 极简空气动力流线随速飘带", 0xFF5CD6FF, true, false),
    ORBITAL_POST("orbitalPost", "轨道哨站", "ORBITAL", "轨道哨站 · 航天器遥测轨道标尺与雷达弧", 0xFFFA9E2E, true, false),
    PURE_MAP("pureMap", "全屏地图", "PURE MAP", "全屏地图 · 高德全屏街景基底 + 左栏常驻车速与路线导航", 0xFF1677FF, false, true),
    AURORA_CHORD("auroraChord", "极光弦澜", "AURORA", "极光弦澜 · 双层流动丝绸极光幕 + 随速天际光翼", 0xFF2EEBC2, true, false),
    FIREFLY("firefly", "萤火微光", "FIREFLY", "萤火微光 · 浮游生物萤火粒子 + 呼吸等离子光环", 0xFF8FFA6B, true, false),
    POWER_FX("powerFX", "功率动效", "POWER FX", "功率动效 · 肾上腺素负荷等级 + 动态等离功率波", 0xFFFF578F, true, false);

    val id: String get() = rawValue
    val hasMiniMap: Boolean get() = hasBuiltInStyledMiniMap

    companion object {
        fun fromRaw(raw: String?): HUDThemeStyle =
            entries.firstOrNull { it.rawValue == raw } ?: FIGHTER_NAV
    }
}

enum class GPSLagPreset(val rawValue: String, val title: String, val lagSeconds: Double) {
    LIGHT("light", "轻柔 0.8s", 0.8),
    RECOMMENDED("recommended", "推荐 1.4s", 1.4),
    AGGRESSIVE("aggressive", "激进 2.0s", 2.0);

    companion object {
        fun fromRaw(raw: String?): GPSLagPreset =
            entries.firstOrNull { it.rawValue == raw } ?: RECOMMENDED
    }
}

enum class BumpFilterLevel(val rawValue: String, val title: String) {
    STANDARD("standard", "标准抗震"),
    STRONG("strong", "强抗颠簸");

    companion object {
        fun fromRaw(raw: String?): BumpFilterLevel =
            entries.firstOrNull { it.rawValue == raw } ?: STANDARD
    }
}

enum class YYBMSCurrentPolarity(val rawValue: String, val title: String) {
    AUTO("auto", "自动识别"),
    NORMAL("normal", "正向原始"),
    INVERTED("inverted", "反向取反");

    companion object {
        fun fromRaw(raw: String?): YYBMSCurrentPolarity =
            entries.firstOrNull { it.rawValue == raw } ?: AUTO
    }
}

enum class AppColorSchemePreference(val rawValue: String, val title: String) {
    SYSTEM("system", "跟随系统"),
    LIGHT("light", "浅色"),
    DARK("dark", "深色");

    companion object {
        fun fromRaw(raw: String?): AppColorSchemePreference =
            entries.firstOrNull { it.rawValue == raw } ?: SYSTEM
    }
}

/** 持久化应用设置（与 iOS v1.1.0 字段完全对齐） */
data class AppSettings(
    val appColorScheme: AppColorSchemePreference = AppColorSchemePreference.SYSTEM,
    val hudAppearanceMode: HUDAppearanceMode = HUDAppearanceMode.DARK,
    val themeStyle: HUDThemeStyle = HUDThemeStyle.FIGHTER_NAV,
    val screenSize: DashboardScreenSize = DashboardScreenSize.FIVE_INCH,
    val targetIP: String = "192.168.1.1",
    val targetFPS: Int = 20,
    val idleLowFPSDrainEnabled: Boolean = true,
    val maxSpeedScale: MaxSpeedScale = MaxSpeedScale.KMH_80,
    val maxPowerWatts: Double = 3600.0,
    val maxRegenWatts: Double = 1200.0,
    val accelerationUnit: AccelerationUnit = AccelerationUnit.G_FORCE,
    val navDisplayMode: NavDisplayMode = NavDisplayMode.DARK_STREET_MAP,
    val cyclingRouteMode: CyclingRouteMode = CyclingRouteMode.ELECTROBIKE,
    val safeAreaMode: HUDSafeAreaMode = HUDSafeAreaMode.NINEBOT_AVOIDANCE,
    val batteryNominalVoltage: Double = 54.0,
    val batteryCapacityAh: Double = 90.0,
    val whPerKm: Double = 28.0,
    val mockModeEnabled: Boolean = false,
    val lockScreenKeepAlive: Boolean = true,
    val gpsLagPreset: GPSLagPreset = GPSLagPreset.RECOMMENDED,
    val bumpFilterLevel: BumpFilterLevel = BumpFilterLevel.STANDARD,
    val bmsCurrentPolarity: YYBMSCurrentPolarity = YYBMSCurrentPolarity.AUTO,
    val ninebotBLEAutoWakeEnabled: Boolean = true,
    val ninebotTFTProjectionMode: NinebotTFTProjectionMode = NinebotTFTProjectionMode.SIMPLE_NAVI,
    val preferNinebotBLESpeed: Boolean = true,
    val hallSpeedMultiplier: Double = 1.000,
    val hallAutoCalibrateEnabled: Boolean = true,
    val hallLeadCompensationEnabled: Boolean = true,
    val hallLeadSeconds: Double = 0.16,
    val ninebotTirePressureEnabled: Boolean = true,
    val navWindowMode: HUDNavWindowMode = HUDNavWindowMode.AUTO_ON_NAV,
    val weatherAlertEnabled: Boolean = true,
    val mockRainPreviewEnabled: Boolean = false,
    val powerWaveformOverlayEnabled: Boolean = false,
    val favoriteThemeIDs: List<String> = emptyList(),
    val nitroConfig: NitroBoostConfig = NitroBoostConfig(),
    val mockNitroPreviewEnabled: Boolean = false,
    val lastSeenWhatsNewVersion: String = ""
) {
    val effectiveFPS: Int
        get() = targetFPS.coerceIn(5, screenSize.maxFPS)

    fun normalized(): AppSettings = copy(
        targetFPS = targetFPS.coerceIn(5, screenSize.maxFPS),
        maxPowerWatts = if (maxPowerWatts.isFinite()) maxPowerWatts.coerceIn(500.0, 50_000.0) else 3600.0,
        maxRegenWatts = if (maxRegenWatts.isFinite()) maxRegenWatts.coerceIn(200.0, 20_000.0) else 1200.0,
        batteryNominalVoltage = if (batteryNominalVoltage.isFinite()) batteryNominalVoltage.coerceIn(12.0, 200.0) else 54.0,
        batteryCapacityAh = if (batteryCapacityAh.isFinite()) batteryCapacityAh.coerceIn(5.0, 500.0) else 90.0,
        whPerKm = if (whPerKm.isFinite()) whPerKm.coerceIn(5.0, 300.0) else 28.0,
        hallSpeedMultiplier = HallGPSSpeedCalibrator.clampMultiplier(hallSpeedMultiplier),
        hallLeadSeconds = if (hallLeadSeconds.isFinite()) hallLeadSeconds.coerceIn(0.0, HallGPSSpeedCalibrator.MAX_LEAD_SECONDS) else 0.16
    )
}

enum class TelemetrySourceBadge(val label: String) {
    YYBMS("彦阳"),
    GPS_ONLY("GPS"),
    MOCK("模拟")
}

/** 单帧渲染所需的完整 HUD 状态快照（纯值对象，线程安全） */
data class HUDRenderState(
    val themeStyle: HUDThemeStyle = HUDThemeStyle.FIGHTER_NAV,
    val appearanceMode: HUDAppearanceMode = HUDAppearanceMode.DARK,
    val timestampMillis: Long = System.currentTimeMillis(),
    val speedKmh: Double = 0.0,
    val maxSpeedScale: MaxSpeedScale = MaxSpeedScale.KMH_80,
    val longitudinalG: Double = 0.0,
    val accelerationUnit: AccelerationUnit = AccelerationUnit.G_FORCE,
    val powerWatts: Int? = null,
    val peakPowerWatts: Int = 0,
    val peakRegenWatts: Int = 0,
    val maxPowerWatts: Double = 3600.0,
    val maxRegenWatts: Double = 1200.0,
    val tripDistanceKm: Double = 0.0,
    val maxSpeedKmh: Double = 0.0,
    val avgSpeedKmh: Double = 0.0,
    val rideDurationSeconds: Double = 0.0,
    val socPercent: Int? = null,
    val voltageVolts: Double? = null,
    val currentAmps: Double? = null,
    val estimatedRangeKm: Double? = null,
    val mosTemperatureC: Double? = null,
    val maxBatteryTemperatureC: Double? = null,
    val cellDeltaVolts: Double? = null,
    val bmsHasAlarm: Boolean = false,
    val bmsAlarmSummary: String? = null,
    val bmsConnected: Boolean = false,
    val gpsLocked: Boolean = false,
    val sourceBadge: TelemetrySourceBadge = TelemetrySourceBadge.GPS_ONLY,
    val tirePressure: TirePressureReading? = null,
    val headingDegrees: Double = 0.0,
    val navState: NavHUDState = NavHUDState.freeCruise(),
    val navDisplayMode: NavDisplayMode = NavDisplayMode.DARK_STREET_MAP,
    val navWindowMode: HUDNavWindowMode = HUDNavWindowMode.AUTO_ON_NAV,
    val cyclingRouteMode: CyclingRouteMode = CyclingRouteMode.ELECTROBIKE,
    val safeAreaMode: HUDSafeAreaMode = HUDSafeAreaMode.NINEBOT_AVOIDANCE,
    val weatherState: WeatherHUDState = WeatherHUDState(),
    val nowUptime: Double = 0.0,
    val animationTime: Double = 0.0,
    val powerHistoryWatts: List<Int> = emptyList(),
    val showPowerWaveformCard: Boolean = false,
    val sweepProgress: Double = 1.0,
    val nitroState: NitroRenderState = NitroRenderState()
) {
    /** 当前帧是否为白色版外观（全局切白色版，或当前主题为极简高亮均生效；白色版不显示时间） */
    val isLightAppearance: Boolean
        get() = appearanceMode == HUDAppearanceMode.LIGHT || themeStyle.prefersLightMap

    val shouldShowNavWindow: Boolean
        get() = when (navWindowMode) {
            HUDNavWindowMode.OFF -> false
            HUDNavWindowMode.ALWAYS_ON -> true
            HUDNavWindowMode.AUTO_ON_NAV -> navState.isNavigating
        }

    val isRedline: Boolean
        get() = speedKmh.isFinite() && speedKmh >= maxSpeedScale.redlineThreshold

    val normalizedHeadingInt: Int
        get() {
            if (!headingDegrees.isFinite()) return 0
            val r = kotlin.math.round(headingDegrees).toInt()
            return ((r % 360) + 360) % 360
        }

    val compassCardinal: String
        get() {
            if (!headingDegrees.isFinite()) return "N"
            val dirs = arrayOf("N", "NE", "E", "SE", "S", "SW", "W", "NW")
            val normalized = ((headingDegrees % 360.0) + 360.0) % 360.0
            val idx = (floor((normalized + 22.5) / 45.0).toInt() % 8).coerceIn(0, 7)
            return dirs[idx]
        }
}

fun Double.safeRoundToInt(fallback: Int = 0): Int {
    if (!isFinite()) return fallback
    val r = kotlin.math.round(this)
    if (!r.isFinite() || r < Int.MIN_VALUE / 2 || r > Int.MAX_VALUE / 2) return fallback
    return r.toInt()
}

fun Float.safeRoundToInt(fallback: Int = 0): Int {
    if (!isFinite()) return fallback
    val r = kotlin.math.round(this)
    if (!r.isFinite() || r < Int.MIN_VALUE / 2 || r > Int.MAX_VALUE / 2) return fallback
    return r.toInt()
}

fun Double.finiteOr(fallback: Double = 0.0): Double = if (isFinite()) this else fallback

fun Float.finiteOr(fallback: Float = 0f): Float = if (isFinite()) this else fallback
