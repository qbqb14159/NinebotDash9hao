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

    /// Strict raw-GPS paired sample builder for Hall calibration.
    /// Rejects samples whenever raw GPS speed is missing (`nil`) or non-finite, preventing
    /// any silent fallback to IMU-fused speed.
    public static func makeRawGPSPairedSample(
        uptime: TimeInterval,
        rawHallSpeedKmh: Double?,
        hallAgeSeconds: TimeInterval?,
        rawGPSSpeedKmh: Double?,
        gpsLocked: Bool,
        gpsHorizontalAccuracy: Double?,
        gpsSpeedAccuracy: Double? = nil,
        gpsAgeSeconds: TimeInterval?,
        gpsSampleTimestamp: TimeInterval? = nil,
        longitudinalG: Double = 0,
        bumpIntensity: Double = 0
    ) -> PairedSample? {
        guard uptime.isFinite,
              let rawHall = rawHallSpeedKmh, rawHall.isFinite, rawHall >= 0,
              let hallAge = hallAgeSeconds, hallAge.isFinite,
              let rawGPS = rawGPSSpeedKmh, rawGPS.isFinite, rawGPS >= 0,
              let gpsAge = gpsAgeSeconds, gpsAge.isFinite else {
            return nil
        }
        return PairedSample(
            uptime: uptime,
            rawHallSpeedKmh: rawHall,
            hallAgeSeconds: hallAge,
            gpsSpeedKmh: rawGPS,
            gpsLocked: gpsLocked,
            gpsHorizontalAccuracy: gpsHorizontalAccuracy,
            gpsSpeedAccuracy: gpsSpeedAccuracy,
            gpsAgeSeconds: gpsAge,
            gpsSampleTimestamp: gpsSampleTimestamp,
            longitudinalG: longitudinalG,
            bumpIntensity: bumpIntensity
        )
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

    public enum AlignmentMode: String, Equatable, Sendable {
        /// Linearly interpolated between two bracketing raw Hall samples around GPS observation time.
        case interpolated
        /// Matched to nearest raw Hall endpoint within `maxHallAlignmentSkewSeconds`.
        case nearestWithinSkew
        /// Legacy direct pairing when caller did not populate raw Hall history (within `maxDirectAlignmentSkewSeconds`).
        case directFallback
        /// Alignment failed (outside history bounds, BLE gap too wide, or skew exceeded).
        case unavailable
    }

    public enum SampleRejectionReason: String, Equatable, Sendable {
        case duplicateOrOutOfOrderGPS
        case invalidValues
        case gpsNotLocked
        case speedTooLow
        case hallStale
        case gpsStale
        case gpsAccuracyPoor
        case gpsSpeedAccuracyPoor
        case notSteadyG
        case bumpTooHigh
        case timeAlignmentUnavailable
        case ratioOutOfBounds
        case sampleTooFrequent
    }

    public struct AlignedHallSample: Equatable, Sendable {
        public let targetUptime: TimeInterval
        public let alignedRawHallSpeedKmh: Double
        public let mode: AlignmentMode
        public let residualOffsetSeconds: TimeInterval
        public let bracketGapSeconds: TimeInterval

        public init(
            targetUptime: TimeInterval,
            alignedRawHallSpeedKmh: Double,
            mode: AlignmentMode,
            residualOffsetSeconds: TimeInterval,
            bracketGapSeconds: TimeInterval
        ) {
            self.targetUptime = targetUptime
            self.alignedRawHallSpeedKmh = alignedRawHallSpeedKmh
            self.mode = mode
            self.residualOffsetSeconds = residualOffsetSeconds
            self.bracketGapSeconds = bracketGapSeconds
        }
    }

    public struct Diagnostics: Equatable, Sendable {
        public var hallHistoryCount: Int = 0
        public var acceptedWindowCount: Int = 0
        public var totalAcceptedSamples: Int = 0
        public var totalRejectedSamples: Int = 0
        public var totalAlignedInterpolated: Int = 0
        public var totalAlignedNearest: Int = 0
        public var totalAlignedDirectFallback: Int = 0
        public var lastAlignmentMode: AlignmentMode?
        public var lastRejectionReason: SampleRejectionReason?
        public var lastResidualOffsetSeconds: TimeInterval?
        public var lastRawTimeSkewSeconds: TimeInterval?
        public var lastPairedRatio: Double?

        public init() {}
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
        /// Maximum gap between two bracketing raw Hall samples allowed for linear interpolation.
        public var maxHallInterpolationGapSeconds: TimeInterval = 0.8
        /// Maximum allowed endpoint offset when GPS observation time sits just outside the Hall history range.
        public var maxHallAlignmentSkewSeconds: TimeInterval = 0.35
        /// Maximum allowed raw observation-time skew when no Hall history buffer was populated.
        public var maxDirectAlignmentSkewSeconds: TimeInterval = 0.65
        /// Retention window for the raw Hall speed history ring buffer.
        public var hallHistoryRetentionSeconds: TimeInterval = 4.5
        /// Hard cap on stored raw Hall history entries.
        public var maxHallHistorySamples: Int = 240

        public init() {}
    }

    private struct HallHistoryPoint {
        let sampleUptime: TimeInterval
        let rawHallKmh: Double
    }

    private struct WindowPoint {
        let uptime: TimeInterval
        let rawHallKmh: Double
        let gpsKmh: Double
        let ratio: Double // 严格为 gpsKmh / rawHallKmh
    }

    public var config: Config
    public private(set) var diagnostics = Diagnostics()
    private var hallHistory: [HallHistoryPoint] = []
    private var window: [WindowPoint] = []
    private var lastPromptedAt: TimeInterval = -.infinity
    private var ignoredMultiplier: Double?
    private var lastConsumedGPSSampleTimestamp: TimeInterval?
    private let rejectionAggregator = CustomDiagnosticAggregator(
        module: .sched,
        eventName: "hall_cal_rejections",
        level: .info,
        windowSec: 60.0
    )

    public init(config: Config = Config()) {
        self.config = config
    }

    /// 记录一条带观测时间戳的原始未缩放霍尔车速样本，供 GPS 到达时按观测时间对齐插值。
    /// 绝不扣减任何未经验证的固定 GPS 内部延迟，仅使用真实单调时钟 `uptime - hallAgeSeconds`。
    public func recordRawHallSpeed(
        uptime: TimeInterval,
        rawHallSpeedKmh: Double,
        hallAgeSeconds: TimeInterval
    ) {
        guard uptime.isFinite, uptime >= 0,
              rawHallSpeedKmh.isFinite, rawHallSpeedKmh >= 0,
              hallAgeSeconds.isFinite, hallAgeSeconds >= 0,
              hallAgeSeconds <= config.maxHallAgeSeconds else {
            return
        }
        let sampleUptime = uptime - hallAgeSeconds
        guard sampleUptime.isFinite else { return }

        if let last = hallHistory.last {
            if sampleUptime < last.sampleUptime - 0.5 {
                // Monotonic clock jump backward / new replay session: reset history cleanly.
                hallHistory.removeAll(keepingCapacity: true)
            } else if sampleUptime < last.sampleUptime - 1e-4 {
                // Out-of-order older packet: ignore.
                return
            } else if abs(sampleUptime - last.sampleUptime) <= 1e-4 {
                // Repeated read of the exact same BLE packet: do not duplicate.
                return
            }
        }

        hallHistory.append(HallHistoryPoint(sampleUptime: sampleUptime, rawHallKmh: rawHallSpeedKmh))

        let cutoff = sampleUptime - max(1.0, config.hallHistoryRetentionSeconds)
        if let firstValidIdx = hallHistory.firstIndex(where: { $0.sampleUptime >= cutoff }), firstValidIdx > 0 {
            hallHistory.removeFirst(firstValidIdx)
        }
        let cap = max(16, config.maxHallHistorySamples)
        if hallHistory.count > cap {
            hallHistory.removeFirst(hallHistory.count - cap)
        }
        diagnostics.hallHistoryCount = hallHistory.count
    }

    /// 按 GPS 真实观测单调时刻 `targetUptime = uptime - gpsAgeSeconds` 在原始霍尔历史缓存中对齐插值。
    /// 若目标时刻超出缓存可信区间或落在 BLE 断帧空洞内，严格返回 `nil` 拒绝配对。
    public func alignedRawHallSpeed(atTargetUptime targetUptime: TimeInterval) -> AlignedHallSample? {
        guard targetUptime.isFinite, !hallHistory.isEmpty else { return nil }

        let maxSkew = max(0.0, config.maxHallAlignmentSkewSeconds)
        let maxGap = max(0.05, config.maxHallInterpolationGapSeconds)

        if let hi = hallHistory.firstIndex(where: { $0.sampleUptime >= targetUptime }) {
            let p1 = hallHistory[hi]
            if hi == 0 {
                let offset = p1.sampleUptime - targetUptime
                guard offset <= maxSkew else { return nil }
                return AlignedHallSample(
                    targetUptime: targetUptime,
                    alignedRawHallSpeedKmh: p1.rawHallKmh,
                    mode: .nearestWithinSkew,
                    residualOffsetSeconds: offset,
                    bracketGapSeconds: 0.0
                )
            }
            let p0 = hallHistory[hi - 1]
            let gap = p1.sampleUptime - p0.sampleUptime
            if gap <= 1e-6 {
                return AlignedHallSample(
                    targetUptime: targetUptime,
                    alignedRawHallSpeedKmh: p1.rawHallKmh,
                    mode: .interpolated,
                    residualOffsetSeconds: 0.0,
                    bracketGapSeconds: 0.0
                )
            }
            guard gap <= maxGap else {
                // Do not interpolate across a BLE dropout gap.
                return nil
            }
            let frac = (targetUptime - p0.sampleUptime) / gap
            let interp = p0.rawHallKmh + (p1.rawHallKmh - p0.rawHallKmh) * frac
            guard interp.isFinite, interp >= 0 else { return nil }
            return AlignedHallSample(
                targetUptime: targetUptime,
                alignedRawHallSpeedKmh: interp,
                mode: .interpolated,
                residualOffsetSeconds: 0.0,
                bracketGapSeconds: gap
            )
        } else if let last = hallHistory.last {
            let offset = targetUptime - last.sampleUptime
            guard offset >= 0, offset <= maxSkew else { return nil }
            return AlignedHallSample(
                targetUptime: targetUptime,
                alignedRawHallSpeedKmh: last.rawHallKmh,
                mode: .nearestWithinSkew,
                residualOffsetSeconds: offset,
                bracketGapSeconds: 0.0
            )
        }
        return nil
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
        guard rawHallSpeedKmh.isFinite else { return 0.0 }
        let safeRaw = max(0.0, rawHallSpeedKmh)
        let safeScale = clampMultiplier(multiplier)
        let baseSpeed = safeRaw * safeScale
        guard leadCompensationEnabled,
              baseSpeed >= 1.5,
              longitudinalG.isFinite,
              bumpIntensity.isFinite,
              leadSeconds.isFinite else {
            return baseSpeed
        }
        let safeBump = max(0.0, bumpIntensity)
        guard safeBump < 0.45 else {
            return baseSpeed
        }

        let safeLead = min(maxLeadSeconds, max(0.0, leadSeconds))
        let deadbandG = 0.04
        let absG = abs(longitudinalG)
        guard absG > deadbandG, safeLead > 0 else {
            return baseSpeed
        }

        let effectiveG = (longitudinalG >= 0 ? 1.0 : -1.0) * (absG - deadbandG)
        let bumpAttenuation = max(0.0, 1.0 - (safeBump / 0.45))
        // 1 G = 9.80665 m/s² = 35.30394 km/h per second
        let rawLeadDeltaKmh = effectiveG * 35.30394 * safeLead * bumpAttenuation
        let clampedDelta = min(6.0, max(-6.0, rawLeadDeltaKmh))
        return max(0.0, baseSpeed + clampedDelta)
    }

    public func resetWindow() {
        window.removeAll(keepingCapacity: true)
        diagnostics.acceptedWindowCount = 0
    }

    /// 清空本段霍尔历史与稳态窗口（当测速源切离原车 BLE、BLE 断连或进入模拟模式时调用），
    /// 保留冷却期、已忽略倍率与 GPS 去重游标，避免跨来源混算污染。
    public func resetSamplingSession() {
        hallHistory.removeAll(keepingCapacity: true)
        window.removeAll(keepingCapacity: true)
        diagnostics.hallHistoryCount = 0
        diagnostics.acceptedWindowCount = 0
    }

    /// 严格提取原车 BLE 霍尔样本：仅当原车 BLE 在线且仲裁最终来源确认为 `.vehicleBLE` 时返回。
    /// 当外接控制器接管速度（即使功率未接管导致 `controllerOwnsSpeedAndPower == false`）时，严格返回 `nil`。
    public static func extractStrictVehicleBLEHallSample(
        arbiterResult: TelemetrySourceArbiter.Result,
        ninebotConnected: Bool
    ) -> (rawHallSpeedKmh: Double, hallAgeSeconds: TimeInterval?)? {
        guard ninebotConnected,
              arbiterResult.snapshot.telemetrySource == .vehicleBLE,
              let rawHall = arbiterResult.rawDirectSpeedForDiag,
              rawHall.isFinite,
              rawHall >= 0 else {
            return nil
        }
        return (rawHallSpeedKmh: rawHall, hallAgeSeconds: arbiterResult.directSpeedAgeSec)
    }

    /// 将权威车速（供骑行统计、BMS 运动检测、导航引擎使用）与展示车速（可叠加原车霍尔超前补偿）严格隔离。
    public struct SplitDisplaySpeed: Equatable, Sendable {
        public let authoritativeSpeedKmh: Double
        public let displaySpeedKmh: Double

        public init(authoritativeSpeedKmh: Double, displaySpeedKmh: Double) {
            self.authoritativeSpeedKmh = authoritativeSpeedKmh
            self.displaySpeedKmh = displaySpeedKmh
        }
    }

    /// 仅在最终权威来源为 `.vehicleBLE` 且 `ninebotLeadDeltaKmh` 为有限值时，将超前补偿增量叠加到展示车速；
    /// `authoritativeSpeedKmh` 始终保持仲裁输出的原始权威车速，不受超前补偿影响。
    public static func splitAuthoritativeAndDisplaySpeed(
        authoritativeSnapshot: TelemetrySnapshot,
        ninebotLeadDeltaKmh: Double
    ) -> SplitDisplaySpeed {
        let authoritative = authoritativeSnapshot.speedKmh.isFinite ? max(0.0, authoritativeSnapshot.speedKmh) : 0.0
        guard authoritativeSnapshot.telemetrySource == .vehicleBLE,
              ninebotLeadDeltaKmh.isFinite,
              ninebotLeadDeltaKmh != 0.0 else {
            return SplitDisplaySpeed(authoritativeSpeedKmh: authoritative, displaySpeedKmh: authoritative)
        }
        let display = max(0.0, authoritative + ninebotLeadDeltaKmh)
        return SplitDisplaySpeed(authoritativeSpeedKmh: authoritative, displaySpeedKmh: display)
    }

    public func resetAll() {
        hallHistory.removeAll(keepingCapacity: true)
        window.removeAll(keepingCapacity: true)
        lastPromptedAt = -.infinity
        ignoredMultiplier = nil
        lastConsumedGPSSampleTimestamp = nil
        diagnostics = Diagnostics()
    }

    /// 用户选择「忽略本次」后，本轮骑行内不再对相近推荐值重复弹窗
    public func markIgnored(multiplier: Double, at uptime: TimeInterval) {
        ignoredMultiplier = Self.clampMultiplier(multiplier)
        lastPromptedAt = uptime
        window.removeAll(keepingCapacity: true)
        diagnostics.acceptedWindowCount = 0
    }

    /// 用户点击「稍后提醒」后进入冷却并清空当前窗口
    public func snooze(at uptime: TimeInterval) {
        lastPromptedAt = uptime
        window.removeAll(keepingCapacity: true)
        diagnostics.acceptedWindowCount = 0
    }

    /// 用户应用新倍率后清理窗口并允许未来如果换胎再检测
    public func markApplied(at uptime: TimeInterval) {
        ignoredMultiplier = nil
        lastPromptedAt = uptime
        window.removeAll(keepingCapacity: true)
        diagnostics.acceptedWindowCount = 0
        CustomDiagnosticLogStore.shared.info(
            .sched,
            "hall_cal_applied",
            "用户应用霍尔车速校准倍率",
            kv: ["uptime_s": String(format: "%.1f", uptime)]
        )
    }

    /// 喂入一条独立 GPS + 原始霍尔配对样本（建议 1Hz 随 GPS 更新调用）。
    /// 若已通过 `recordRawHallSpeed` 维护原始霍尔短时历史，将按 GPS 观测单调时间 `uptime - gpsAgeSeconds`
    /// 对齐插值原始霍尔速度；满足连续稳态巡航与精度门槛且偏差显著时，返回 `CalibrationSuggestion`。
    public func ingest(
        _ sample: PairedSample,
        currentMultiplier: Double
    ) -> CalibrationSuggestion? {
        // Deduplicate: never consume the exact same underlying GPS fix more than once.
        if let sampleTs = sample.gpsSampleTimestamp {
            guard sampleTs.isFinite else {
                recordRejection(.invalidValues, resetSteadyWindow: true, atUptime: sample.uptime)
                return nil
            }
            if let lastTs = lastConsumedGPSSampleTimestamp, abs(sampleTs - lastTs) < 1e-4 {
                return nil
            }
            if let lastTs = lastConsumedGPSSampleTimestamp, sampleTs < lastTs {
                recordRejection(.duplicateOrOutOfOrderGPS, resetSteadyWindow: false, atUptime: sample.uptime)
                return nil
            }
            // Mark this unique GPS fix as seen so higher-frequency render ticks do not re-evaluate it.
            lastConsumedGPSSampleTimestamp = sampleTs
        }

        if let rejection = validateSampleEligibility(sample) {
            recordRejection(rejection, resetSteadyWindow: true, atUptime: sample.uptime)
            return nil
        }

        let gpsObsUptime = sample.uptime - sample.gpsAgeSeconds
        let hallObsUptime = sample.uptime - sample.hallAgeSeconds
        let rawSkew = abs(hallObsUptime - gpsObsUptime)
        diagnostics.lastRawTimeSkewSeconds = rawSkew

        let effectiveRawHallKmh: Double
        if !hallHistory.isEmpty {
            guard let aligned = alignedRawHallSpeed(atTargetUptime: gpsObsUptime) else {
                diagnostics.lastAlignmentMode = .unavailable
                diagnostics.lastResidualOffsetSeconds = nil
                recordRejection(.timeAlignmentUnavailable, resetSteadyWindow: true, atUptime: sample.uptime)
                return nil
            }
            effectiveRawHallKmh = aligned.alignedRawHallSpeedKmh
            diagnostics.lastAlignmentMode = aligned.mode
            diagnostics.lastResidualOffsetSeconds = aligned.residualOffsetSeconds
            switch aligned.mode {
            case .interpolated:
                diagnostics.totalAlignedInterpolated += 1
            case .nearestWithinSkew:
                diagnostics.totalAlignedNearest += 1
            case .directFallback, .unavailable:
                break
            }
        } else {
            guard rawSkew <= max(0.0, config.maxDirectAlignmentSkewSeconds) else {
                diagnostics.lastAlignmentMode = .unavailable
                diagnostics.lastResidualOffsetSeconds = rawSkew
                recordRejection(.timeAlignmentUnavailable, resetSteadyWindow: true, atUptime: sample.uptime)
                return nil
            }
            effectiveRawHallKmh = sample.rawHallSpeedKmh
            diagnostics.lastAlignmentMode = .directFallback
            diagnostics.lastResidualOffsetSeconds = rawSkew
            diagnostics.totalAlignedDirectFallback += 1
        }

        guard effectiveRawHallKmh.isFinite, effectiveRawHallKmh >= config.minRawHallSpeedKmh else {
            recordRejection(.speedTooLow, resetSteadyWindow: true, atUptime: sample.uptime)
            return nil
        }

        // 若采样间隔中断 > 2.5 秒（如过隧道或断链），重置稳态窗口
        if let last = window.last, sample.uptime - last.uptime > 2.5 {
            window.removeAll(keepingCapacity: true)
        }
        // 忽略时间回退或同拍重复样本（至少间隔 0.4 秒以确保独立 GPS 观测量）
        if let last = window.last, sample.uptime - last.uptime < 0.4 {
            recordRejection(.sampleTooFrequent, resetSteadyWindow: false, atUptime: sample.uptime)
            return nil
        }

        // 严格：被除数 = GPS 车速，除数 = 对齐后的原始未校准霍尔车速
        let ratio = sample.gpsSpeedKmh / effectiveRawHallKmh
        guard ratio.isFinite, ratio >= Self.minMultiplier, ratio <= Self.maxMultiplier else {
            recordRejection(.ratioOutOfBounds, resetSteadyWindow: true, atUptime: sample.uptime)
            return nil
        }
        rejectionAggregator.recordSample(atUptime: sample.uptime)

        let point = WindowPoint(
            uptime: sample.uptime,
            rawHallKmh: effectiveRawHallKmh,
            gpsKmh: sample.gpsSpeedKmh,
            ratio: ratio
        )
        window.append(point)
        diagnostics.totalAcceptedSamples += 1
        diagnostics.lastRejectionReason = nil
        diagnostics.lastPairedRatio = ratio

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

        diagnostics.acceptedWindowCount = window.count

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
        diagnostics.acceptedWindowCount = 0

        CustomDiagnosticLogStore.shared.info(
            .sched,
            "hall_cal_suggested",
            "霍尔速度标定生成推荐倍率",
            kv: [
                "suggested": String(format: "%.3f", suggested),
                "current": String(format: "%.3f", current),
                "samples": "\(count)",
                "spread": String(format: "%.4f", spreadRatio),
            ]
        )
        return CalibrationSuggestion(
            suggestedMultiplier: suggested,
            currentMultiplier: current,
            medianRawHallKmh: medianHall,
            medianGPSKmh: medianGPS,
            sampleCount: count,
            spreadRatio: spreadRatio
        )
    }

    private func recordRejection(_ reason: SampleRejectionReason, resetSteadyWindow: Bool, atUptime: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        diagnostics.totalRejectedSamples += 1
        diagnostics.lastRejectionReason = reason
        rejectionAggregator.recordError(category: reason.rawValue, atUptime: atUptime)
        if resetSteadyWindow {
            window.removeAll(keepingCapacity: true)
            diagnostics.acceptedWindowCount = 0
        }
    }

    private func validateSampleEligibility(_ sample: PairedSample) -> SampleRejectionReason? {
        guard sample.uptime.isFinite,
              sample.uptime >= 0,
              sample.rawHallSpeedKmh.isFinite,
              sample.rawHallSpeedKmh >= 0,
              sample.gpsSpeedKmh.isFinite,
              sample.gpsSpeedKmh >= 0,
              sample.hallAgeSeconds.isFinite,
              sample.gpsAgeSeconds.isFinite,
              sample.longitudinalG.isFinite,
              sample.bumpIntensity.isFinite else {
            return .invalidValues
        }
        guard sample.gpsLocked else { return .gpsNotLocked }
        guard sample.hallAgeSeconds >= 0 && sample.hallAgeSeconds <= config.maxHallAgeSeconds else {
            return .hallStale
        }
        guard sample.gpsAgeSeconds >= 0 && sample.gpsAgeSeconds <= config.maxGPSAgeSeconds else {
            return .gpsStale
        }
        guard sample.gpsSpeedKmh >= config.minGPSSpeedKmh else {
            return .speedTooLow
        }
        guard abs(sample.longitudinalG) <= config.maxAbsLongitudinalG else {
            return .notSteadyG
        }
        guard sample.bumpIntensity >= 0 && sample.bumpIntensity <= config.maxBumpIntensity else {
            return .bumpTooHigh
        }
        guard let hAcc = sample.gpsHorizontalAccuracy,
              hAcc.isFinite,
              hAcc > 0 && hAcc <= config.maxHorizontalAccuracyMeters else {
            return .gpsAccuracyPoor
        }
        if let sAcc = sample.gpsSpeedAccuracy {
            guard sAcc.isFinite else { return .gpsSpeedAccuracyPoor }
            if sAcc >= 0, sAcc > config.maxSpeedAccuracyMps {
                return .gpsSpeedAccuracyPoor
            }
        }
        return nil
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

/// 目标仪表 IP 输入校验与持久化清洗策略（供 Settings 表单显式保存与启动加载共用）。
public enum DashboardTargetIPValidationResult: Equatable, Sendable {
    case valid(normalizedIP: String)
    case emptyRequiresDefault(defaultIP: String)
    case invalid(message: String)
}

public enum DashboardTargetIPPolicy {
    /// 严格校验标准点分十进制 IPv4（4 段 0...255，无前导零、无端口、无多余字符）。
    public static func isValidIPv4(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let parts = trimmed.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        for part in parts {
            guard !part.isEmpty, part.count <= 3 else { return false }
            if part.count > 1, part.first == "0" {
                return false
            }
            for scalar in part.unicodeScalars {
                guard scalar.value >= 48 && scalar.value <= 57 else { return false }
            }
            guard let value = Int(part), (0...255).contains(value) else { return false }
        }
        return true
    }

    /// 校验用户输入的仪表目标 IP：
    /// - 极核（`.zeeho`）允许留空以使用自动发现；
    /// - 九号（`.ninebot`）不允许留空，必须为合法 IPv4 或显式恢复默认 IP。
    public static func validateInput(
        _ raw: String,
        brand: DashboardBrand,
        defaultIP: String
    ) -> DashboardTargetIPValidationResult {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            if brand == .zeeho {
                return .valid(normalizedIP: "")
            }
            return .emptyRequiresDefault(defaultIP: defaultIP)
        }
        if isValidIPv4(trimmed) {
            return .valid(normalizedIP: trimmed)
        }
        let example = defaultIP.isEmpty ? "192.168.1.1" : defaultIP
        return .invalid(message: "请输入有效的 IPv4 地址（例如 \(example)），勿包含端口或多余字符")
    }

    /// 启动加载持久化 IP 时的兜底清洗：历史脏值或非法空值自动回退至型号默认 IP。
    public static func sanitizePersistedIP(
        _ persisted: String?,
        brand: DashboardBrand,
        defaultIP: String
    ) -> String {
        guard let persisted else {
            return brand == .zeeho ? "" : defaultIP
        }
        switch validateInput(persisted, brand: brand, defaultIP: defaultIP) {
        case .valid(let normalized):
            return normalized
        case .emptyRequiresDefault, .invalid:
            return brand == .zeeho ? "" : defaultIP
        }
    }
}
