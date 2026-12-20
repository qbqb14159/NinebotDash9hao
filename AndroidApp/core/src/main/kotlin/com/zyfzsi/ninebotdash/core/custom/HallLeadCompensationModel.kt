// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.core.custom

import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min

/**
 * Pure-function model, diagnostics, and offline replay harness for SPEED-02:
 * Hall speed lead compensation combining historical filtered forward-acceleration integration
 * (`[t_hall_effective, t_now]`) with bounded future extrapolation (`t_future`).
 *
 * Exact 1:1 Kotlin port of Swift `HallLeadCompensationModel.swift`.
 * Default OFF; does not replace the active opt-in runtime path or bump-filter raw Hall speed.
 */
object HallLeadCompensationModel {
    enum class Strategy(val rawValue: String) {
        /** Existing fixed-window future extrapolation using current filtered longitudinal G. */
        FIXED_EXTRAPOLATION("fixedExtrapolation"),
        /** Integrates historical filtered forward acceleration strictly over `[t_hall_effective, t_now]`. */
        HISTORICAL_INTEGRAL_ONLY("historicalIntegralOnly"),
        /** Mutually exclusive historical integration + bounded future extrapolation. */
        HYBRID_HISTORY_AND_FUTURE("hybridHistoryAndFuture")
    }

    sealed class FutureWindowPolicy {
        /** No future extrapolation (`t_future = 0`). */
        data object None : FutureWindowPolicy()
        /** Explicitly configured future display-pipeline window (`t_future = clamped(seconds)`). */
        data class ExplicitFutureWindow(val seconds: Double) : FutureWindowPolicy()
        /**
         * Explicitly configured total delay budget; future remainder is
         * `max(0, totalBudget - coveredHistorySeconds)` so historical and future segments
         * never double-count the same interval.
         */
        data class TotalDelayBudget(val seconds: Double) : FutureWindowPolicy()
    }

    enum class DegradationReason(val rawValue: String) {
        DISABLED("disabled"),
        INVALID_INPUT("invalidInput"),
        SPEED_TOO_LOW("speedTooLow"),
        BUMP_TOO_HIGH("bumpTooHigh"),
        IMU_UNAVAILABLE_OR_STALE("imuUnavailableOrStale"),
        STATIONARY_LOCKED("stationaryLocked"),
        UNTRUSTED_HALL_TIMESTAMP("untrustedHallTimestamp"),
        INSUFFICIENT_HISTORY_COVERAGE("insufficientHistoryCoverage"),
        HISTORY_GAP_OR_NON_MONOTONIC("historyGapOrNonMonotonic")
    }

    data class HistoricalAccelSample(
        val uptime: Double,
        /** Filtered forward acceleration in m/s² (e.g., from upstream `SpeedFusionEngine`). */
        val forwardAccelMps2: Double
    )

    data class Config(
        val minBaseSpeedKmh: Double = 1.5,
        val deadbandG: Double = 0.04,
        /** Matches upstream `SpeedFusionEngine.recentForwardDeltaKmh` 0.35 km/h deadband. */
        val historyDeadbandKmh: Double = 0.35,
        /** Matches upstream `SpeedFusionEngine.recentForwardDeltaKmh` 1.2s max window. */
        val maxHistoryWindowSeconds: Double = 1.2,
        /** Matches upstream `SpeedFusionEngine.recentForwardDeltaKmh` 0.02s minimum window. */
        val minHistoryWindowSeconds: Double = 0.02,
        /** Maximum gap between adjacent IMU samples before rejecting integration across a dropout. */
        val maxHistorySampleGapSeconds: Double = 0.25,
        /** Maximum future extrapolation window (matches `HallGPSSpeedCalibrator.MAX_LEAD_SECONDS`). */
        val maxFutureWindowSeconds: Double = HallGPSSpeedCalibrator.MAX_LEAD_SECONDS,
        /** Maximum absolute historical delta contribution (km/h). */
        val maxHistoryDeltaKmh: Double = 6.0,
        /** Maximum absolute future extrapolation contribution (km/h). */
        val maxFutureDeltaKmh: Double = 6.0,
        /** Combined total delta clamp (km/h) preventing double compensation. */
        val maxTotalDeltaKmh: Double = 6.0,
        /** Bump intensity ceiling above which IMU-based compensation degrades to 0. */
        val maxBumpIntensity: Double = 0.45
    )

    data class Input(
        val rawHallSpeedKmh: Double,
        val multiplier: Double = 1.0,
        val nowUptime: Double,
        /**
         * Verified monotonic Hall measurement timestamp (`t_hall_effective`).
         * MUST be `null` when only BLE packet receive age is known without verified sensor latency.
         */
        val trustedHallEffectiveUptime: Double? = null,
        val currentLongitudinalG: Double = 0.0,
        val bumpIntensity: Double = 0.0,
        val enabled: Boolean = true,
        val imuAvailable: Boolean = true,
        val imuFresh: Boolean = true,
        val isStationaryLocked: Boolean = false,
        val historySamples: List<HistoricalAccelSample> = emptyList()
    )

    data class Output(
        val baseCalibratedSpeedKmh: Double,
        val displaySpeedKmh: Double,
        val historyDeltaKmh: Double,
        val futureDeltaKmh: Double,
        val totalDeltaKmh: Double,
        val coveredHistorySeconds: Double,
        val effectiveFutureSeconds: Double,
        val degradationReasons: List<DegradationReason>
    )

    /** Evaluates a single compensation step with explicit conservative degradation and diagnostics. */
    fun evaluate(
        input: Input,
        strategy: Strategy,
        futurePolicy: FutureWindowPolicy = FutureWindowPolicy.ExplicitFutureWindow(seconds = 0.16),
        config: Config = Config()
    ): Output {
        if (!input.rawHallSpeedKmh.isFinite() ||
            input.rawHallSpeedKmh < 0.0 ||
            !input.nowUptime.isFinite() ||
            !input.currentLongitudinalG.isFinite() ||
            !input.bumpIntensity.isFinite()
        ) {
            return Output(
                baseCalibratedSpeedKmh = 0.0,
                displaySpeedKmh = 0.0,
                historyDeltaKmh = 0.0,
                futureDeltaKmh = 0.0,
                totalDeltaKmh = 0.0,
                coveredHistorySeconds = 0.0,
                effectiveFutureSeconds = 0.0,
                degradationReasons = listOf(DegradationReason.INVALID_INPUT)
            )
        }

        val baseSpeed = max(0.0, input.rawHallSpeedKmh) * HallGPSSpeedCalibrator.clampMultiplier(input.multiplier)
        fun zeroOutput(reasons: List<DegradationReason>): Output = Output(
            baseCalibratedSpeedKmh = baseSpeed,
            displaySpeedKmh = baseSpeed,
            historyDeltaKmh = 0.0,
            futureDeltaKmh = 0.0,
            totalDeltaKmh = 0.0,
            coveredHistorySeconds = 0.0,
            effectiveFutureSeconds = 0.0,
            degradationReasons = reasons
        )

        if (!input.enabled) return zeroOutput(listOf(DegradationReason.DISABLED))
        if (baseSpeed < config.minBaseSpeedKmh) return zeroOutput(listOf(DegradationReason.SPEED_TOO_LOW))
        if (!input.imuAvailable || !input.imuFresh) return zeroOutput(listOf(DegradationReason.IMU_UNAVAILABLE_OR_STALE))
        if (input.isStationaryLocked) return zeroOutput(listOf(DegradationReason.STATIONARY_LOCKED))

        val safeBump = max(0.0, input.bumpIntensity)
        if (safeBump >= config.maxBumpIntensity) return zeroOutput(listOf(DegradationReason.BUMP_TOO_HIGH))
        val bumpAttenuation = max(0.0, 1.0 - (safeBump / config.maxBumpIntensity))

        val reasons = ArrayList<DegradationReason>(2)
        var historyDeltaKmh = 0.0
        var coveredHistorySec = 0.0

        if (strategy == Strategy.HISTORICAL_INTEGRAL_ONLY || strategy == Strategy.HYBRID_HISTORY_AND_FUTURE) {
            val hist = integrateHistory(
                samples = input.historySamples,
                trustedHallEffectiveUptime = input.trustedHallEffectiveUptime,
                nowUptime = input.nowUptime,
                bumpAttenuation = bumpAttenuation,
                config = config
            )
            historyDeltaKmh = hist.deltaKmh
            coveredHistorySec = hist.coveredSeconds
            if (hist.degradation != null) {
                reasons.add(hist.degradation)
            }
        }

        val requestedFutureSec: Double = when (strategy) {
            Strategy.HISTORICAL_INTEGRAL_ONLY -> 0.0
            Strategy.FIXED_EXTRAPOLATION -> resolveFutureSeconds(
                policy = futurePolicy,
                coveredHistorySeconds = 0.0,
                config = config
            )
            Strategy.HYBRID_HISTORY_AND_FUTURE -> resolveFutureSeconds(
                policy = futurePolicy,
                coveredHistorySeconds = coveredHistorySec,
                config = config
            )
        }

        var futureDeltaKmh = 0.0
        if (requestedFutureSec > 0.0) {
            val absG = abs(input.currentLongitudinalG)
            if (absG > config.deadbandG) {
                val effectiveG = (if (input.currentLongitudinalG >= 0.0) 1.0 else -1.0) * (absG - config.deadbandG)
                val rawFuture = effectiveG * 35.30394 * requestedFutureSec * bumpAttenuation
                futureDeltaKmh = min(config.maxFutureDeltaKmh, max(-config.maxFutureDeltaKmh, rawFuture))
            }
        }

        val combinedRaw = historyDeltaKmh + futureDeltaKmh
        val totalDelta = min(config.maxTotalDeltaKmh, max(-config.maxTotalDeltaKmh, combinedRaw))
        val displaySpeed = max(0.0, baseSpeed + totalDelta)

        return Output(
            baseCalibratedSpeedKmh = baseSpeed,
            displaySpeedKmh = displaySpeed,
            historyDeltaKmh = historyDeltaKmh,
            futureDeltaKmh = futureDeltaKmh,
            totalDeltaKmh = totalDelta,
            coveredHistorySeconds = coveredHistorySec,
            effectiveFutureSeconds = requestedFutureSec,
            degradationReasons = reasons
        )
    }

    private fun resolveFutureSeconds(
        policy: FutureWindowPolicy,
        coveredHistorySeconds: Double,
        config: Config
    ): Double {
        val cap = max(0.0, config.maxFutureWindowSeconds)
        return when (policy) {
            FutureWindowPolicy.None -> 0.0
            is FutureWindowPolicy.ExplicitFutureWindow -> {
                if (!policy.seconds.isFinite() || policy.seconds <= 0.0) 0.0 else min(cap, policy.seconds)
            }
            is FutureWindowPolicy.TotalDelayBudget -> {
                if (!policy.seconds.isFinite() || policy.seconds <= 0.0) {
                    0.0
                } else {
                    val remaining = max(0.0, policy.seconds - max(0.0, coveredHistorySeconds))
                    min(cap, remaining)
                }
            }
        }
    }

    private data class HistoryIntegrationResult(
        val deltaKmh: Double,
        val coveredSeconds: Double,
        val degradation: DegradationReason?
    )

    private fun integrateHistory(
        samples: List<HistoricalAccelSample>,
        trustedHallEffectiveUptime: Double?,
        nowUptime: Double,
        bumpAttenuation: Double,
        config: Config
    ): HistoryIntegrationResult {
        if (trustedHallEffectiveUptime == null ||
            !trustedHallEffectiveUptime.isFinite() ||
            trustedHallEffectiveUptime > nowUptime
        ) {
            return HistoryIntegrationResult(0.0, 0.0, DegradationReason.UNTRUSTED_HALL_TIMESTAMP)
        }

        val requestedWindow = nowUptime - trustedHallEffectiveUptime
        if (requestedWindow < config.minHistoryWindowSeconds) {
            return HistoryIntegrationResult(0.0, 0.0, DegradationReason.INSUFFICIENT_HISTORY_COVERAGE)
        }
        if (requestedWindow > config.maxHistoryWindowSeconds) {
            return HistoryIntegrationResult(0.0, 0.0, DegradationReason.UNTRUSTED_HALL_TIMESTAMP)
        }
        if (samples.size < 2) {
            return HistoryIntegrationResult(0.0, 0.0, DegradationReason.INSUFFICIENT_HISTORY_COVERAGE)
        }

        val startUptime = nowUptime - requestedWindow
        var integralMps = 0.0
        var covered = 0.0
        var prevUptime: Double? = null

        for (idx in samples.indices) {
            val cur = samples[idx]
            if (!cur.uptime.isFinite() || !cur.forwardAccelMps2.isFinite()) {
                return HistoryIntegrationResult(0.0, 0.0, DegradationReason.HISTORY_GAP_OR_NON_MONOTONIC)
            }
            if (prevUptime != null && cur.uptime < prevUptime - 1e-6) {
                return HistoryIntegrationResult(0.0, 0.0, DegradationReason.HISTORY_GAP_OR_NON_MONOTONIC)
            }
            prevUptime = cur.uptime

            if (idx == 0) continue
            val prev = samples[idx - 1]
            val dt = cur.uptime - prev.uptime
            if (dt <= 0.0) continue

            val segStart = max(prev.uptime, startUptime)
            val segEnd = min(cur.uptime, nowUptime)
            if (segEnd <= segStart) continue

            if (dt > config.maxHistorySampleGapSeconds) {
                return HistoryIntegrationResult(0.0, 0.0, DegradationReason.HISTORY_GAP_OR_NON_MONOTONIC)
            }

            val overlap = segEnd - segStart
            val frac0 = (segStart - prev.uptime) / dt
            val frac1 = (segEnd - prev.uptime) / dt
            val a0 = prev.forwardAccelMps2 + (cur.forwardAccelMps2 - prev.forwardAccelMps2) * frac0
            val a1 = prev.forwardAccelMps2 + (cur.forwardAccelMps2 - prev.forwardAccelMps2) * frac1
            integralMps += 0.5 * (a0 + a1) * overlap
            covered += overlap
        }

        if (covered < config.minHistoryWindowSeconds || covered < requestedWindow * 0.5) {
            return HistoryIntegrationResult(0.0, covered, DegradationReason.INSUFFICIENT_HISTORY_COVERAGE)
        }

        val rawDeltaKmh = integralMps * 3.6 * bumpAttenuation
        if (abs(rawDeltaKmh) < config.historyDeadbandKmh) {
            return HistoryIntegrationResult(0.0, covered, null)
        }
        val clamped = min(config.maxHistoryDeltaKmh, max(-config.maxHistoryDeltaKmh, rawDeltaKmh))
        return HistoryIntegrationResult(clamped, covered, null)
    }

    // MARK: - Offline Sample Replay Evaluation

    data class ReplayFrame(
        val input: Input,
        /** Ground-truth vehicle speed at `nowUptime` (for offline evaluation only). */
        val groundTruthSpeedKmh: Double
    )

    data class ReplayMetrics(
        val frameCount: Int,
        val meanAbsErrorKmh: Double,
        val maxOvershootKmh: Double,
        val maxBrakingResidualKmh: Double,
        val degradedFrameCount: Int
    )

    fun evaluateReplay(
        frames: List<ReplayFrame>,
        strategy: Strategy,
        futurePolicy: FutureWindowPolicy = FutureWindowPolicy.ExplicitFutureWindow(seconds = 0.16),
        config: Config = Config()
    ): ReplayMetrics {
        if (frames.isEmpty()) {
            return ReplayMetrics(
                frameCount = 0,
                meanAbsErrorKmh = 0.0,
                maxOvershootKmh = 0.0,
                maxBrakingResidualKmh = 0.0,
                degradedFrameCount = 0
            )
        }

        var sumAbsErr = 0.0
        var maxOvershoot = 0.0
        var maxBrakeResidual = 0.0
        var degradedCount = 0

        for (frame in frames) {
            val out = evaluate(
                input = frame.input,
                strategy = strategy,
                futurePolicy = futurePolicy,
                config = config
            )
            val err = out.displaySpeedKmh - frame.groundTruthSpeedKmh
            sumAbsErr += abs(err)
            if (err > maxOvershoot) {
                maxOvershoot = err
            }
            if (frame.groundTruthSpeedKmh <= 0.5 && out.displaySpeedKmh > maxBrakeResidual) {
                maxBrakeResidual = out.displaySpeedKmh
            }
            if (out.degradationReasons.isNotEmpty()) {
                degradedCount += 1
            }
        }

        return ReplayMetrics(
            frameCount = frames.size,
            meanAbsErrorKmh = sumAbsErr / frames.size.toDouble(),
            maxOvershootKmh = maxOvershoot,
            maxBrakingResidualKmh = maxBrakeResidual,
            degradedFrameCount = degradedCount
        )
    }
}
