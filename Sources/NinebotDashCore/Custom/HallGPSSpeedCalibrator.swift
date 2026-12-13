import Foundation

/// 原车霍尔车速 vs GPS 实测车速自动标定器 + 加速超前延迟补偿计算器：
/// - 严格倍率定义：`推荐倍率 = GPS 实测车速 / 原始未校准霍尔车速`（被除数 = GPS，除数 = 原始霍尔）
/// - 校准应用定义：`显示车速 = 原始霍尔车速 × 倍率`
///   示例：霍尔 50 km/h、GPS 45 km/h -> 倍率 = 45 / 50 = 0.900 -> 50 × 0.900 = 45.0 km/h
///   示例：霍尔 45 km/h、GPS 50 km/h -> 倍率 = 50 / 45 = 1.111 -> 45 × 1.111 = 50.0 km/h
/// - 全程使用「原始未缩放霍尔车速」作为分母，避免多次检测产生二次叠加漂移。
public final class HallGPSSpeedCalibrator {
    public static let minMultiplier: Double = 0.750
    public static let maxMultiplier: Double = 1.250
    public static let maxLeadSeconds: Double = 0.30

    public struct PairedSample: Equatable, Sendable {
        public let uptime: TimeInterval
        public let rawHallSpeedKmh: Double
        public let hallAgeSeconds: TimeInterval
        public let gpsSpeedKmh: Double
        public let gpsLocked: Bool
        public let gpsHorizontalAccuracy: Double?
        public let gpsSpeedAccuracy: Double?
        public let gpsAgeSeconds: TimeInterval
        /// Optional underlying GPS fix timestamp (seconds since 1970 or monotonic sample ID) used to deduplicate
        /// repeated reads of the same GPS fix across higher-frequency render/telemetry ticks.
        public let gpsSampleTimestamp: TimeInterval?
        public let longitudinalG: Double
        public let bumpIntensity: Double

        public init(
            uptime: TimeInterval,
            rawHallSpeedKmh: Double,
            hallAgeSeconds: TimeInterval = 0.1,
            gpsSpeedKmh: Double,
            gpsLocked: Bool,
            gpsHorizontalAccuracy: Double?,
            gpsSpeedAccuracy: Double? = nil,
            gpsAgeSeconds: TimeInterval = 0.2,
            gpsSampleTimestamp: TimeInterval? = nil,
            longitudinalG: Double = 0,
            bumpIntensity: Double = 0
        ) {
            self.uptime = uptime
            self.rawHallSpeedKmh = rawHallSpeedKmh
            self.hallAgeSeconds = hallAgeSeconds
            self.gpsSpeedKmh = gpsSpeedKmh
            self.gpsLocked = gpsLocked
            self.gpsHorizontalAccuracy = gpsHorizontalAccuracy
            self.gpsSpeedAccuracy = gpsSpeedAccuracy
            self.gpsAgeSeconds = gpsAgeSeconds
            self.gpsSampleTimestamp = gpsSampleTimestamp
            self.longitudinalG = longitudinalG
            self.bumpIntensity = bumpIntensity
        }
    }

    public struct CalibrationSuggestion: Equatable, Sendable {
        /// 推荐霍尔速度倍率（保留 3 位小数，如 0.925）
        public let suggestedMultiplier: Double
        public let currentMultiplier: Double
        public let medianRawHallKmh: Double
        public let medianGPSKmh: Double
        public let sampleCount: Int
        public let spreadRatio: Double

        public init(
            suggestedMultiplier: Double,
            currentMultiplier: Double,
            medianRawHallKmh: Double,
            medianGPSKmh: Double,
            sampleCount: Int,
            spreadRatio: Double
        ) {
            self.suggestedMultiplier = suggestedMultiplier
            self.currentMultiplier = currentMultiplier
            self.medianRawHallKmh = medianRawHallKmh
            self.medianGPSKmh = medianGPSKmh
            self.sampleCount = sampleCount
            self.spreadRatio = spreadRatio
        }

        public var formattedSuggestedMultiplier: String {
            String(format: "%.3f", suggestedMultiplier)
        }
    }

    /// 稳态窗口配置参数
    public struct Config: Equatable, Sendable {
        public var minRawHallSpeedKmh: Double = 15.0
        public var minGPSSpeedKmh: Double = 12.0
        public var maxHorizontalAccuracyMeters: Double = 10.0
        public var maxSpeedAccuracyMps: Double = 1.2
        public var maxHallAgeSeconds: TimeInterval = 0.6
        public var maxGPSAgeSeconds: TimeInterval = 1.5
        public var maxAbsLongitudinalG: Double = 0.055
        public var maxBumpIntensity: Double = 0.35
        public var maxSpeedSpanKmh: Double = 2.5
        public var minSteadyDurationSeconds: TimeInterval = 6.0
        public var minSampleCount: Int = 7
        public var maxSpreadRatio: Double = 0.030
        public var minDeviationToPrompt: Double = 0.020
        public var promptCooldownSeconds: TimeInterval = 180.0

        public init() {}
    }

    private struct WindowPoint {
        let uptime: TimeInterval
        let rawHallKmh: Double
        let gpsKmh: Double
        let ratio: Double // 严格为 gpsKmh / rawHallKmh
    }

    public var config: Config
    private var window: [WindowPoint] = []
    private var lastPromptedAt: TimeInterval = -.infinity
    private var ignoredMultiplier: Double?
    private var lastConsumedGPSSampleTimestamp: TimeInterval?

    public init(config: Config = Config()) {
        self.config = config
    }

    /// 归一化并钳位倍率至 `[0.750, 1.250]`，精确到小数点后 3 位
    public static func clampMultiplier(_ raw: Double) -> Double {
        guard raw.isFinite else { return 1.0 }
        let clamped = min(maxMultiplier, max(minMultiplier, raw))
        return (clamped * 1000.0).rounded() / 1000.0
    }

    /// 应用霍尔车速倍率与可选 IMU 加速超前补偿（抵消 BLE→渲染→编码→UDP→车机解码往返滞后）
    public static func calibratedDisplaySpeed(
        rawHallSpeedKmh: Double,
        multiplier: Double,
        longitudinalG: Double = 0,
        bumpIntensity: Double = 0,
        leadCompensationEnabled: Bool = false,
        leadSeconds: TimeInterval = 0.16
    ) -> Double {
        let safeRaw = max(0.0, rawHallSpeedKmh)
        let safeScale = clampMultiplier(multiplier)
        let baseSpeed = safeRaw * safeScale
        guard leadCompensationEnabled,
              baseSpeed >= 1.5,
              bumpIntensity < 0.45 else {
            return baseSpeed
        }

        let safeLead = min(maxLeadSeconds, max(0.0, leadSeconds))
        let deadbandG = 0.04
        let absG = abs(longitudinalG)
        guard absG > deadbandG, safeLead > 0 else {
            return baseSpeed
        }

        let effectiveG = (longitudinalG >= 0 ? 1.0 : -1.0) * (absG - deadbandG)
        let bumpAttenuation = max(0.0, 1.0 - (bumpIntensity / 0.45))
        // 1 G = 9.80665 m/s² = 35.30394 km/h per second
        let rawLeadDeltaKmh = effectiveG * 35.30394 * safeLead * bumpAttenuation
        let clampedDelta = min(6.0, max(-6.0, rawLeadDeltaKmh))
        return max(0.0, baseSpeed + clampedDelta)
    }

    public func resetWindow() {
        window.removeAll(keepingCapacity: true)
    }

    public func resetAll() {
        window.removeAll(keepingCapacity: true)
        lastPromptedAt = -.infinity
        ignoredMultiplier = nil
        lastConsumedGPSSampleTimestamp = nil
    }

    /// 用户选择「忽略本次」后，本轮骑行内不再对相近推荐值重复弹窗
    public func markIgnored(multiplier: Double, at uptime: TimeInterval) {
        ignoredMultiplier = Self.clampMultiplier(multiplier)
        lastPromptedAt = uptime
        window.removeAll(keepingCapacity: true)
    }

    /// 用户点击「稍后提醒」后进入冷却并清空当前窗口
    public func snooze(at uptime: TimeInterval) {
        lastPromptedAt = uptime
        window.removeAll(keepingCapacity: true)
    }

    /// 用户应用新倍率后清理窗口并允许未来如果换胎再检测
    public func markApplied(at uptime: TimeInterval) {
        ignoredMultiplier = nil
        lastPromptedAt = uptime
        window.removeAll(keepingCapacity: true)
    }

    /// 喂入一条独立 GPS + 原始霍尔配对样本（建议 1Hz 随 GPS 更新调用）。
    /// 满足连续稳态巡航与精度门槛且偏差显著时，返回 `CalibrationSuggestion`。
    public func ingest(
        _ sample: PairedSample,
        currentMultiplier: Double
    ) -> CalibrationSuggestion? {
        // Deduplicate: never consume the exact same underlying GPS fix more than once.
        if let sampleTs = sample.gpsSampleTimestamp {
            if let lastTs = lastConsumedGPSSampleTimestamp, abs(sampleTs - lastTs) < 1e-4 {
                return nil
            }
            if let lastTs = lastConsumedGPSSampleTimestamp, sampleTs < lastTs {
                return nil
            }
        }

        guard isEligibleSample(sample) else {
            window.removeAll(keepingCapacity: true)
            return nil
        }

        if let sampleTs = sample.gpsSampleTimestamp {
            lastConsumedGPSSampleTimestamp = sampleTs
        }

        // 若采样间隔中断 > 2.5 秒（如过隧道或断链），重置稳态窗口
        if let last = window.last, sample.uptime - last.uptime > 2.5 {
            window.removeAll(keepingCapacity: true)
        }
        // 忽略时间回退或同拍重复样本（至少间隔 0.4 秒以确保独立 GPS 观测量）
        if let last = window.last, sample.uptime - last.uptime < 0.4 {
            return nil
        }

        // 严格：被除数 = GPS 车速，除数 = 原始未校准霍尔车速
        let ratio = sample.gpsSpeedKmh / sample.rawHallSpeedKmh
        guard ratio.isFinite, ratio >= Self.minMultiplier, ratio <= Self.maxMultiplier else {
            window.removeAll(keepingCapacity: true)
            return nil
        }

        let point = WindowPoint(
            uptime: sample.uptime,
            rawHallKmh: sample.rawHallSpeedKmh,
            gpsKmh: sample.gpsSpeedKmh,
            ratio: ratio
        )
        window.append(point)

        // 只保留最近 12 秒内的稳态巡航样本
        let cutoff = sample.uptime - 12.0
        while let first = window.first, first.uptime < cutoff {
            window.removeFirst()
        }

        // 校验窗口内车速波动幅度（若中途明显加减速，截断旧样本保留最新平稳段）
        while window.count >= 2 {
            let halls = window.map(\.rawHallKmh)
            let gpses = window.map(\.gpsKmh)
            let hallSpan = (halls.max() ?? 0) - (halls.min() ?? 0)
            let gpsSpan = (gpses.max() ?? 0) - (gpses.min() ?? 0)
            if hallSpan <= config.maxSpeedSpanKmh && gpsSpan <= config.maxSpeedSpanKmh {
                break
            }
            window.removeFirst()
        }

        guard window.count >= config.minSampleCount,
              let first = window.first,
              let last = window.last,
              (last.uptime - first.uptime) >= config.minSteadyDurationSeconds else {
            return nil
        }

        // 冷却期内不重复弹窗
        guard (sample.uptime - lastPromptedAt) >= config.promptCooldownSeconds else {
            return nil
        }

        let sortedRatios = window.map(\.ratio).sorted()
        let count = sortedRatios.count
        let q1 = sortedRatios[count / 4]
        let q3 = sortedRatios[(count * 3) / 4]
        let trimmed: ArraySlice<Double> = count >= 5 ? sortedRatios.dropFirst().dropLast() : sortedRatios[...]
        let medianRatio = Self.median(Array(trimmed))
        guard medianRatio > 0 else { return nil }

        let spreadRatio = (q3 - q1) / medianRatio
        guard spreadRatio <= config.maxSpreadRatio else {
            return nil
        }

        let suggested = Self.clampMultiplier(medianRatio)
        let current = Self.clampMultiplier(currentMultiplier)

        guard abs(suggested - current) >= config.minDeviationToPrompt else {
            return nil
        }

        if let ignored = ignoredMultiplier, abs(suggested - ignored) < 0.025 {
            return nil
        }

        let medianHall = Self.median(window.map(\.rawHallKmh).sorted())
        let medianGPS = Self.median(window.map(\.gpsKmh).sorted())
        lastPromptedAt = sample.uptime
        window.removeAll(keepingCapacity: true)

        return CalibrationSuggestion(
            suggestedMultiplier: suggested,
            currentMultiplier: current,
            medianRawHallKmh: medianHall,
            medianGPSKmh: medianGPS,
            sampleCount: count,
            spreadRatio: spreadRatio
        )
    }

    private func isEligibleSample(_ sample: PairedSample) -> Bool {
        guard sample.gpsLocked,
              sample.rawHallSpeedKmh.isFinite,
              sample.gpsSpeedKmh.isFinite,
              sample.hallAgeSeconds.isFinite,
              sample.gpsAgeSeconds.isFinite,
              sample.rawHallSpeedKmh >= config.minRawHallSpeedKmh,
              sample.gpsSpeedKmh >= config.minGPSSpeedKmh,
              sample.hallAgeSeconds >= 0 && sample.hallAgeSeconds <= config.maxHallAgeSeconds,
              sample.gpsAgeSeconds >= 0 && sample.gpsAgeSeconds <= config.maxGPSAgeSeconds,
              abs(sample.longitudinalG) <= config.maxAbsLongitudinalG,
              sample.bumpIntensity <= config.maxBumpIntensity else {
            return false
        }
        guard let hAcc = sample.gpsHorizontalAccuracy,
              hAcc.isFinite,
              hAcc > 0 && hAcc <= config.maxHorizontalAccuracyMeters else {
            return false
        }
        if let sAcc = sample.gpsSpeedAccuracy {
            guard sAcc.isFinite else { return false }
            if sAcc >= 0, sAcc > config.maxSpeedAccuracyMps {
                return false
            }
        }
        return true
    }

    private static func median(_ sorted: [Double]) -> Double {
        guard !sorted.isEmpty else { return 0 }
        let mid = sorted.count / 2
        if sorted.count.isMultiple(of: 2) {
            return (sorted[mid - 1] + sorted[mid]) * 0.5
        }
        return sorted[mid]
    }
}
