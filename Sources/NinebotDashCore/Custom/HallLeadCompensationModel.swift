// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

import Foundation

/// Pure-function model, diagnostics, and offline replay harness for SPEED-02:
/// Hall speed lead compensation combining historical filtered forward-acceleration integration
/// (`[t_hall_effective, t_now]`) with bounded future extrapolation (`t_future`).
///
/// Architectural guardrails (per `qareport.md` §3.3 & §6):
/// 1. **Not enabled to replace the active opt-in runtime path yet**: until real-vehicle Hall
///    measurement age and display pipeline latency are measured, runtime continues to use the
///    existing opt-in `HallGPSSpeedCalibrator.calibratedDisplaySpeed` (default OFF).
/// 2. **No fabricated timestamps or delay subtraction**: BLE packet receive age (`hallAge`) is
///    NOT assumed to equal true Hall measurement latency, and `leadSeconds` is a fixed future
///    extrapolation window rather than total measured delay. Future window is never blindly
///    derived via `leadSeconds - hallAge`.
/// 3. **Upstream `SpeedFusionEngine.recentForwardDeltaKmh` contract**: upstream returns `0.0`
///    both for true zero change AND when disabled/stationary/IMU-stale (>0.35s)/window <= 0.02s,
///    applies a 0.35 km/h deadband, clamps window to [0, 1.2s], and clamps output to ±18 km/h.
///    Callers passing an upstream summary MUST supply explicit validity & covered window metadata.
/// 4. **Mutual exclusion**: historical integration covers `[t_hall_effective, t_now]` only;
///    future extrapolation covers `t_future` only. Combined delta is strictly clamped to prevent
///    double compensation. Raw Hall speed itself is NEVER bump-filtered.
public enum HallLeadCompensationModel {
    public enum Strategy: String, Equatable, Sendable {
        /// Existing fixed-window future extrapolation using current filtered longitudinal G.
        case fixedExtrapolation
        /// Integrates historical filtered forward acceleration strictly over `[t_hall_effective, t_now]`.
        case historicalIntegralOnly
        /// Mutually exclusive historical integration + bounded future extrapolation.
        case hybridHistoryAndFuture
    }

    public enum FutureWindowPolicy: Equatable, Sendable {
        /// No future extrapolation (`t_future = 0`).
        case none
        /// Explicitly configured future display-pipeline window (`t_future = clamped(seconds)`).
        case explicitFutureWindow(seconds: TimeInterval)
        /// Explicitly configured total delay budget; future remainder is `max(0, totalBudget - coveredHistorySeconds)`
        /// so historical and future segments never double-count the same interval.
        case totalDelayBudget(seconds: TimeInterval)
    }

    public enum DegradationReason: String, Equatable, Sendable {
        case disabled
        case invalidInput
        case speedTooLow
        case bumpTooHigh
        case imuUnavailableOrStale
        case stationaryLocked
        case untrustedHallTimestamp
        case insufficientHistoryCoverage
        case historyGapOrNonMonotonic
    }

    public struct HistoricalAccelSample: Equatable, Sendable {
        public let uptime: TimeInterval
        /// Filtered forward acceleration in m/s² (e.g., from upstream `SpeedFusionEngine`).
        public let forwardAccelMps2: Double

        public init(uptime: TimeInterval, forwardAccelMps2: Double) {
            self.uptime = uptime
            self.forwardAccelMps2 = forwardAccelMps2
        }
    }

    public struct Config: Equatable, Sendable {
        public var minBaseSpeedKmh: Double = 1.5
        public var deadbandG: Double = 0.04
        /// Matches upstream `SpeedFusionEngine.recentForwardDeltaKmh` 0.35 km/h deadband.
        public var historyDeadbandKmh: Double = 0.35
        /// Matches upstream `SpeedFusionEngine.recentForwardDeltaKmh` 1.2s max window.
        public var maxHistoryWindowSeconds: TimeInterval = 1.2
        /// Matches upstream `SpeedFusionEngine.recentForwardDeltaKmh` 0.02s minimum window.
        public var minHistoryWindowSeconds: TimeInterval = 0.02
        /// Maximum gap between adjacent IMU samples before rejecting integration across a dropout.
        public var maxHistorySampleGapSeconds: TimeInterval = 0.25
        /// Maximum future extrapolation window (matches `HallGPSSpeedCalibrator.maxLeadSeconds`).
        public var maxFutureWindowSeconds: TimeInterval = HallGPSSpeedCalibrator.maxLeadSeconds
        /// Maximum absolute historical delta contribution (km/h).
        public var maxHistoryDeltaKmh: Double = 6.0
        /// Maximum absolute future extrapolation contribution (km/h).
        public var maxFutureDeltaKmh: Double = 6.0
        /// Combined total delta clamp (km/h) preventing double compensation.
        public var maxTotalDeltaKmh: Double = 6.0
        /// Bump intensity ceiling above which IMU-based compensation degrades to 0.
        public var maxBumpIntensity: Double = 0.45

        public init() {}
    }

    public struct Input: Equatable, Sendable {
        public let rawHallSpeedKmh: Double
        public let multiplier: Double
        public let nowUptime: TimeInterval
        /// Verified monotonic Hall measurement timestamp (`t_hall_effective`).
        /// MUST be `nil` when only BLE packet receive age is known without verified sensor latency.
        public let trustedHallEffectiveUptime: TimeInterval?
        public let currentLongitudinalG: Double
        public let bumpIntensity: Double
        public let enabled: Bool
        public let imuAvailable: Bool
        public let imuFresh: Bool
        public let isStationaryLocked: Bool
        public let historySamples: [HistoricalAccelSample]

        public init(
            rawHallSpeedKmh: Double,
            multiplier: Double = 1.0,
            nowUptime: TimeInterval,
            trustedHallEffectiveUptime: TimeInterval? = nil,
            currentLongitudinalG: Double = 0.0,
            bumpIntensity: Double = 0.0,
            enabled: Bool = true,
            imuAvailable: Bool = true,
            imuFresh: Bool = true,
            isStationaryLocked: Bool = false,
            historySamples: [HistoricalAccelSample] = []
        ) {
            self.rawHallSpeedKmh = rawHallSpeedKmh
            self.multiplier = multiplier
            self.nowUptime = nowUptime
            self.trustedHallEffectiveUptime = trustedHallEffectiveUptime
            self.currentLongitudinalG = currentLongitudinalG
            self.bumpIntensity = bumpIntensity
            self.enabled = enabled
            self.imuAvailable = imuAvailable
            self.imuFresh = imuFresh
            self.isStationaryLocked = isStationaryLocked
            self.historySamples = historySamples
        }
    }

    public struct Output: Equatable, Sendable {
        public let baseCalibratedSpeedKmh: Double
        public let displaySpeedKmh: Double
        public let historyDeltaKmh: Double
        public let futureDeltaKmh: Double
        public let totalDeltaKmh: Double
        public let coveredHistorySeconds: TimeInterval
        public let effectiveFutureSeconds: TimeInterval
        public let degradationReasons: [DegradationReason]

        public init(
            baseCalibratedSpeedKmh: Double,
            displaySpeedKmh: Double,
            historyDeltaKmh: Double,
            futureDeltaKmh: Double,
            totalDeltaKmh: Double,
            coveredHistorySeconds: TimeInterval,
            effectiveFutureSeconds: TimeInterval,
            degradationReasons: [DegradationReason]
        ) {
            self.baseCalibratedSpeedKmh = baseCalibratedSpeedKmh
            self.displaySpeedKmh = displaySpeedKmh
            self.historyDeltaKmh = historyDeltaKmh
            self.futureDeltaKmh = futureDeltaKmh
            self.totalDeltaKmh = totalDeltaKmh
            self.coveredHistorySeconds = coveredHistorySeconds
            self.effectiveFutureSeconds = effectiveFutureSeconds
            self.degradationReasons = degradationReasons
        }
    }

    /// Evaluates a single compensation step with explicit conservative degradation and diagnostics.
    public static func evaluate(
        input: Input,
        strategy: Strategy,
        futurePolicy: FutureWindowPolicy = .explicitFutureWindow(seconds: 0.16),
        config: Config = Config()
    ) -> Output {
        guard input.rawHallSpeedKmh.isFinite,
              input.rawHallSpeedKmh >= 0,
              input.nowUptime.isFinite,
              input.currentLongitudinalG.isFinite,
              input.bumpIntensity.isFinite else {
            return Output(
                baseCalibratedSpeedKmh: 0,
                displaySpeedKmh: 0,
                historyDeltaKmh: 0,
                futureDeltaKmh: 0,
                totalDeltaKmh: 0,
                coveredHistorySeconds: 0,
                effectiveFutureSeconds: 0,
                degradationReasons: [.invalidInput]
            )
        }

        let baseSpeed = max(0.0, input.rawHallSpeedKmh) * HallGPSSpeedCalibrator.clampMultiplier(input.multiplier)
        func zeroOutput(_ reasons: [DegradationReason]) -> Output {
            Output(
                baseCalibratedSpeedKmh: baseSpeed,
                displaySpeedKmh: baseSpeed,
                historyDeltaKmh: 0,
                futureDeltaKmh: 0,
                totalDeltaKmh: 0,
                coveredHistorySeconds: 0,
                effectiveFutureSeconds: 0,
                degradationReasons: reasons
            )
        }

        guard input.enabled else { return zeroOutput([.disabled]) }
        guard baseSpeed >= config.minBaseSpeedKmh else { return zeroOutput([.speedTooLow]) }
        guard input.imuAvailable && input.imuFresh else { return zeroOutput([.imuUnavailableOrStale]) }
        guard !input.isStationaryLocked else { return zeroOutput([.stationaryLocked]) }

        let safeBump = max(0.0, input.bumpIntensity)
        guard safeBump < config.maxBumpIntensity else { return zeroOutput([.bumpTooHigh]) }
        let bumpAttenuation = max(0.0, 1.0 - (safeBump / config.maxBumpIntensity))

        var reasons: [DegradationReason] = []
        var historyDeltaKmh = 0.0
        var coveredHistorySec = 0.0

        if strategy == .historicalIntegralOnly || strategy == .hybridHistoryAndFuture {
            let hist = integrateHistory(
                samples: input.historySamples,
                trustedHallEffectiveUptime: input.trustedHallEffectiveUptime,
                nowUptime: input.nowUptime,
                bumpAttenuation: bumpAttenuation,
                config: config
            )
            historyDeltaKmh = hist.deltaKmh
            coveredHistorySec = hist.coveredSeconds
            if let reason = hist.degradation {
                reasons.append(reason)
            }
        }

        let requestedFutureSec: TimeInterval
        switch strategy {
        case .historicalIntegralOnly:
            requestedFutureSec = 0.0
        case .fixedExtrapolation:
            requestedFutureSec = resolveFutureSeconds(
                policy: futurePolicy,
                coveredHistorySeconds: 0.0,
                config: config
            )
        case .hybridHistoryAndFuture:
            requestedFutureSec = resolveFutureSeconds(
                policy: futurePolicy,
                coveredHistorySeconds: coveredHistorySec,
                config: config
            )
        }

        var futureDeltaKmh = 0.0
        if requestedFutureSec > 0 {
            let absG = abs(input.currentLongitudinalG)
            if absG > config.deadbandG {
                let effectiveG = (input.currentLongitudinalG >= 0 ? 1.0 : -1.0) * (absG - config.deadbandG)
                let rawFuture = effectiveG * 35.30394 * requestedFutureSec * bumpAttenuation
                futureDeltaKmh = min(config.maxFutureDeltaKmh, max(-config.maxFutureDeltaKmh, rawFuture))
            }
        }

        let combinedRaw = historyDeltaKmh + futureDeltaKmh
        let totalDelta = min(config.maxTotalDeltaKmh, max(-config.maxTotalDeltaKmh, combinedRaw))
        let displaySpeed = max(0.0, baseSpeed + totalDelta)

        return Output(
            baseCalibratedSpeedKmh: baseSpeed,
            displaySpeedKmh: displaySpeed,
            historyDeltaKmh: historyDeltaKmh,
            futureDeltaKmh: futureDeltaKmh,
            totalDeltaKmh: totalDelta,
            coveredHistorySeconds: coveredHistorySec,
            effectiveFutureSeconds: requestedFutureSec,
            degradationReasons: reasons
        )
    }

    private static func resolveFutureSeconds(
        policy: FutureWindowPolicy,
        coveredHistorySeconds: TimeInterval,
        config: Config
    ) -> TimeInterval {
        let cap = max(0.0, config.maxFutureWindowSeconds)
        switch policy {
        case .none:
            return 0.0
        case .explicitFutureWindow(let seconds):
            guard seconds.isFinite, seconds > 0 else { return 0.0 }
            return min(cap, seconds)
        case .totalDelayBudget(let totalSeconds):
            guard totalSeconds.isFinite, totalSeconds > 0 else { return 0.0 }
            let remaining = max(0.0, totalSeconds - max(0.0, coveredHistorySeconds))
            return min(cap, remaining)
        }
    }

    private struct HistoryIntegrationResult {
        let deltaKmh: Double
        let coveredSeconds: TimeInterval
        let degradation: DegradationReason?
    }

    private static func integrateHistory(
        samples: [HistoricalAccelSample],
        trustedHallEffectiveUptime: TimeInterval?,
        nowUptime: TimeInterval,
        bumpAttenuation: Double,
        config: Config
    ) -> HistoryIntegrationResult {
        guard let hallUptime = trustedHallEffectiveUptime,
              hallUptime.isFinite,
              hallUptime <= nowUptime else {
            return HistoryIntegrationResult(deltaKmh: 0, coveredSeconds: 0, degradation: .untrustedHallTimestamp)
        }

        let requestedWindow = nowUptime - hallUptime
        guard requestedWindow >= config.minHistoryWindowSeconds else {
            return HistoryIntegrationResult(deltaKmh: 0, coveredSeconds: 0, degradation: .insufficientHistoryCoverage)
        }
        guard requestedWindow <= config.maxHistoryWindowSeconds else {
            return HistoryIntegrationResult(deltaKmh: 0, coveredSeconds: 0, degradation: .untrustedHallTimestamp)
        }

        guard samples.count >= 2 else {
            return HistoryIntegrationResult(deltaKmh: 0, coveredSeconds: 0, degradation: .insufficientHistoryCoverage)
        }

        let startUptime = nowUptime - requestedWindow
        var integralMps = 0.0
        var covered = 0.0
        var prevUptime: TimeInterval?

        for idx in samples.indices {
            let cur = samples[idx]
            guard cur.uptime.isFinite, cur.forwardAccelMps2.isFinite else {
                return HistoryIntegrationResult(deltaKmh: 0, coveredSeconds: 0, degradation: .historyGapOrNonMonotonic)
            }
            if let p = prevUptime, cur.uptime < p - 1e-6 {
                return HistoryIntegrationResult(deltaKmh: 0, coveredSeconds: 0, degradation: .historyGapOrNonMonotonic)
            }
            prevUptime = cur.uptime

            guard idx > 0 else { continue }
            let prev = samples[idx - 1]
            let dt = cur.uptime - prev.uptime
            if dt <= 0 { continue }

            let segStart = max(prev.uptime, startUptime)
            let segEnd = min(cur.uptime, nowUptime)
            if segEnd <= segStart { continue }

            if dt > config.maxHistorySampleGapSeconds {
                return HistoryIntegrationResult(deltaKmh: 0, coveredSeconds: 0, degradation: .historyGapOrNonMonotonic)
            }

            let overlap = segEnd - segStart
            // Trapezoidal integration using linearly interpolated boundary accelerations.
            let frac0 = (segStart - prev.uptime) / dt
            let frac1 = (segEnd - prev.uptime) / dt
            let a0 = prev.forwardAccelMps2 + (cur.forwardAccelMps2 - prev.forwardAccelMps2) * frac0
            let a1 = prev.forwardAccelMps2 + (cur.forwardAccelMps2 - prev.forwardAccelMps2) * frac1
            integralMps += 0.5 * (a0 + a1) * overlap
            covered += overlap
        }

        guard covered >= config.minHistoryWindowSeconds,
              covered >= requestedWindow * 0.5 else {
            return HistoryIntegrationResult(deltaKmh: 0, coveredSeconds: covered, degradation: .insufficientHistoryCoverage)
        }

        let rawDeltaKmh = integralMps * 3.6 * bumpAttenuation
        if abs(rawDeltaKmh) < config.historyDeadbandKmh {
            return HistoryIntegrationResult(deltaKmh: 0, coveredSeconds: covered, degradation: nil)
        }
        let clamped = min(config.maxHistoryDeltaKmh, max(-config.maxHistoryDeltaKmh, rawDeltaKmh))
        return HistoryIntegrationResult(deltaKmh: clamped, coveredSeconds: covered, degradation: nil)
    }

    // MARK: - Offline Sample Replay Evaluation

    public struct ReplayFrame: Equatable, Sendable {
        public let input: Input
        /// Ground-truth vehicle speed at `nowUptime` (for offline evaluation only).
        public let groundTruthSpeedKmh: Double

        public init(input: Input, groundTruthSpeedKmh: Double) {
            self.input = input
            self.groundTruthSpeedKmh = groundTruthSpeedKmh
        }
    }

    public struct ReplayMetrics: Equatable, Sendable {
        public let frameCount: Int
        public let meanAbsErrorKmh: Double
        public let maxOvershootKmh: Double
        public let maxBrakingResidualKmh: Double
        public let degradedFrameCount: Int

        public init(
            frameCount: Int,
            meanAbsErrorKmh: Double,
            maxOvershootKmh: Double,
            maxBrakingResidualKmh: Double,
            degradedFrameCount: Int
        ) {
            self.frameCount = frameCount
            self.meanAbsErrorKmh = meanAbsErrorKmh
            self.maxOvershootKmh = maxOvershootKmh
            self.maxBrakingResidualKmh = maxBrakingResidualKmh
            self.degradedFrameCount = degradedFrameCount
        }
    }

    public static func evaluateReplay(
        frames: [ReplayFrame],
        strategy: Strategy,
        futurePolicy: FutureWindowPolicy = .explicitFutureWindow(seconds: 0.16),
        config: Config = Config()
    ) -> ReplayMetrics {
        guard !frames.isEmpty else {
            return ReplayMetrics(
                frameCount: 0,
                meanAbsErrorKmh: 0,
                maxOvershootKmh: 0,
                maxBrakingResidualKmh: 0,
                degradedFrameCount: 0
            )
        }

        var sumAbsErr = 0.0
        var maxOvershoot = 0.0
        var maxBrakeResidual = 0.0
        var degradedCount = 0

        for frame in frames {
            let out = evaluate(
                input: frame.input,
                strategy: strategy,
                futurePolicy: futurePolicy,
                config: config
            )
            let err = out.displaySpeedKmh - frame.groundTruthSpeedKmh
            sumAbsErr += abs(err)
            if err > maxOvershoot {
                maxOvershoot = err
            }
            if frame.groundTruthSpeedKmh <= 0.5 && out.displaySpeedKmh > maxBrakeResidual {
                maxBrakeResidual = out.displaySpeedKmh
            }
            if !out.degradationReasons.isEmpty {
                degradedCount += 1
            }
        }

        return ReplayMetrics(
            frameCount: frames.count,
            meanAbsErrorKmh: sumAbsErr / Double(frames.count),
            maxOvershootKmh: maxOvershoot,
            maxBrakingResidualKmh: maxBrakeResidual,
            degradedFrameCount: degradedCount
        )
    }
}
