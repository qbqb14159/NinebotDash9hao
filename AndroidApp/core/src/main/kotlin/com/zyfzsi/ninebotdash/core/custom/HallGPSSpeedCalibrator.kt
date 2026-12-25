// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.core.custom

import com.zyfzsi.ninebotdash.core.controller.TelemetrySourceArbiter
import com.zyfzsi.ninebotdash.core.telemetry.DashboardBrand
import com.zyfzsi.ninebotdash.core.telemetry.TelemetrySnapshot
import com.zyfzsi.ninebotdash.core.telemetry.TelemetrySource
import java.util.Locale
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.round

/**
 * 原车霍尔车速 vs GPS 实测车速自动标定器 + 加速超前延迟补偿计算器（1:1 对齐 iOS 侧实现）：
 * - 严格倍率定义：`推荐倍率 = GPS 实测车速 / 原始未校准霍尔车速`（被除数 = GPS，除数 = 原始霍尔）
 * - 校准应用定义：`显示车速 = 原始霍尔车速 × 倍率`（精确到小数点后 3 位，如 0.925×）
 * - 全程使用「原始未缩放霍尔车速」作为分母，避免多次检测产生二次叠加漂移。
 */
class HallGPSSpeedCalibrator(val config: Config = Config()) {
    data class PairedSample(
        val uptime: Double,
        val rawHallSpeedKmh: Double,
        val hallAgeSeconds: Double = 0.1,
        val gpsSpeedKmh: Double,
        val gpsLocked: Boolean,
        val gpsHorizontalAccuracy: Double?,
        val gpsSpeedAccuracy: Double? = null,
        val gpsAgeSeconds: Double = 0.2,
        val gpsSampleTimestamp: Double? = null,
        val longitudinalG: Double = 0.0,
        val bumpIntensity: Double = 0.0
    )

    data class CalibrationSuggestion(
        val suggestedMultiplier: Double,
        val currentMultiplier: Double,
        val medianRawHallKmh: Double,
        val medianGPSKmh: Double,
        val sampleCount: Int,
        val spreadRatio: Double
    ) {
        val formattedSuggestedMultiplier: String
            get() = String.format(Locale.US, "%.3f", suggestedMultiplier)
    }

    enum class AlignmentMode(val rawValue: String) {
        /** Linearly interpolated between two bracketing raw Hall samples around GPS observation time. */
        INTERPOLATED("interpolated"),
        /** Matched to nearest raw Hall endpoint within `maxHallAlignmentSkewSeconds`. */
        NEAREST_WITHIN_SKEW("nearestWithinSkew"),
        /** Legacy direct pairing when caller did not populate raw Hall history (within `maxDirectAlignmentSkewSeconds`). */
        DIRECT_FALLBACK("directFallback"),
        /** Alignment failed (outside history bounds, BLE gap too wide, or skew exceeded). */
        UNAVAILABLE("unavailable")
    }

    enum class SampleRejectionReason(val rawValue: String) {
        DUPLICATE_OR_OUT_OF_ORDER_GPS("duplicateOrOutOfOrderGPS"),
        INVALID_VALUES("invalidValues"),
        GPS_NOT_LOCKED("gpsNotLocked"),
        SPEED_TOO_LOW("speedTooLow"),
        HALL_STALE("hallStale"),
        GPS_STALE("gpsStale"),
        GPS_ACCURACY_POOR("gpsAccuracyPoor"),
        GPS_SPEED_ACCURACY_POOR("gpsSpeedAccuracyPoor"),
        NOT_STEADY_G("notSteadyG"),
        BUMP_TOO_HIGH("bumpTooHigh"),
        TIME_ALIGNMENT_UNAVAILABLE("timeAlignmentUnavailable"),
        RATIO_OUT_OF_BOUNDS("ratioOutOfBounds"),
        SAMPLE_TOO_FREQUENT("sampleTooFrequent")
    }

    data class AlignedHallSample(
        val targetUptime: Double,
        val alignedRawHallSpeedKmh: Double,
        val mode: AlignmentMode,
        val residualOffsetSeconds: Double,
        val bracketGapSeconds: Double
    )

    data class Diagnostics(
        val hallHistoryCount: Int = 0,
        val acceptedWindowCount: Int = 0,
        val totalAcceptedSamples: Int = 0,
        val totalRejectedSamples: Int = 0,
        val totalAlignedInterpolated: Int = 0,
        val totalAlignedNearest: Int = 0,
        val totalAlignedDirectFallback: Int = 0,
        val lastAlignmentMode: AlignmentMode? = null,
        val lastRejectionReason: SampleRejectionReason? = null,
        val lastResidualOffsetSeconds: Double? = null,
        val lastRawTimeSkewSeconds: Double? = null,
        val lastPairedRatio: Double? = null
    )

    data class StrictVehicleBLEHallSample(
        val rawHallSpeedKmh: Double,
        val hallAgeSeconds: Double?
    )

    data class SplitDisplaySpeed(
        val authoritativeSpeedKmh: Double,
        val displaySpeedKmh: Double
    )

    data class Config(
        val minRawHallSpeedKmh: Double = 15.0,
        val minGPSSpeedKmh: Double = 12.0,
        val maxHorizontalAccuracyMeters: Double = 10.0,
        val maxSpeedAccuracyMps: Double = 1.2,
        val maxHallAgeSeconds: Double = 0.6,
        val maxGPSAgeSeconds: Double = 1.5,
        val maxAbsLongitudinalG: Double = 0.055,
        val maxBumpIntensity: Double = 0.35,
        val maxSpeedSpanKmh: Double = 2.5,
        val minSteadyDurationSeconds: Double = 6.0,
        val minSampleCount: Int = 7,
        val maxSpreadRatio: Double = 0.030,
        val minDeviationToPrompt: Double = 0.020,
        val promptCooldownSeconds: Double = 180.0,
        /** Maximum gap between two bracketing raw Hall samples allowed for linear interpolation. */
        val maxHallInterpolationGapSeconds: Double = 0.8,
        /** Maximum allowed endpoint offset when GPS observation time sits just outside the Hall history range. */
        val maxHallAlignmentSkewSeconds: Double = 0.35,
        /** Maximum allowed raw observation-time skew when no Hall history buffer was populated. */
        val maxDirectAlignmentSkewSeconds: Double = 0.65,
        /** Retention window for the raw Hall speed history ring buffer. */
        val hallHistoryRetentionSeconds: Double = 4.5,
        /** Hard cap on stored raw Hall history entries. */
        val maxHallHistorySamples: Int = 240
    )

    private data class HallHistoryPoint(
        val sampleUptime: Double,
        val rawHallKmh: Double
    )

    private data class WindowPoint(
        val uptime: Double,
        val rawHallKmh: Double,
        val gpsKmh: Double,
        val ratio: Double
    )

    var diagnostics: Diagnostics = Diagnostics()
        private set

    private val hallHistory = ArrayList<HallHistoryPoint>(64)
    private val window = ArrayList<WindowPoint>(16)
    private var lastPromptedAt: Double = Double.NEGATIVE_INFINITY
    private var ignoredMultiplier: Double? = null
    private var lastConsumedGPSSampleTimestamp: Double? = null
    private val rejectionAggregator = CustomDiagnosticAggregator(
        module = CustomDiagModule.SCHED,
        eventName = "hall_cal_rejections",
        level = CustomDiagLevel.DEBUG,
        windowSec = 60.0
    )

    /**
     * 记录一条带观测时间戳的原始未缩放霍尔车速样本，供 GPS 到达时按观测时间对齐插值。
     * 绝不扣减任何未经验证的固定 GPS 内部延迟，仅使用真实单调时钟 `uptime - hallAgeSeconds`。
     */
    fun recordRawHallSpeed(
        uptime: Double,
        rawHallSpeedKmh: Double,
        hallAgeSeconds: Double
    ) {
        if (!uptime.isFinite() || uptime < 0.0 ||
            !rawHallSpeedKmh.isFinite() || rawHallSpeedKmh < 0.0 ||
            !hallAgeSeconds.isFinite() || hallAgeSeconds < 0.0 ||
            hallAgeSeconds > config.maxHallAgeSeconds
        ) {
            return
        }
        val sampleUptime = uptime - hallAgeSeconds
        if (!sampleUptime.isFinite()) return

        val last = hallHistory.lastOrNull()
        if (last != null) {
            if (sampleUptime < last.sampleUptime - 0.5) {
                hallHistory.clear()
            } else if (sampleUptime < last.sampleUptime - 1e-4) {
                return
            } else if (abs(sampleUptime - last.sampleUptime) <= 1e-4) {
                return
            }
        }

        hallHistory.add(HallHistoryPoint(sampleUptime = sampleUptime, rawHallKmh = rawHallSpeedKmh))

        val cutoff = sampleUptime - max(1.0, config.hallHistoryRetentionSeconds)
        val firstValidIdx = hallHistory.indexOfFirst { it.sampleUptime >= cutoff }
        if (firstValidIdx > 0) {
            hallHistory.subList(0, firstValidIdx).clear()
        }
        val cap = max(16, config.maxHallHistorySamples)
        if (hallHistory.size > cap) {
            hallHistory.subList(0, hallHistory.size - cap).clear()
        }
        diagnostics = diagnostics.copy(hallHistoryCount = hallHistory.size)
    }

    /**
     * 按 GPS 真实观测单调时刻 `targetUptime = uptime - gpsAgeSeconds` 在原始霍尔历史缓存中对齐插值。
     * 若目标时刻超出缓存可信区间或落在 BLE 断帧空洞内，严格返回 `null` 拒绝配对。
     */
    fun alignedRawHallSpeed(atTargetUptime: Double): AlignedHallSample? {
        if (!atTargetUptime.isFinite() || hallHistory.isEmpty()) return null

        val maxSkew = max(0.0, config.maxHallAlignmentSkewSeconds)
        val maxGap = max(0.05, config.maxHallInterpolationGapSeconds)

        val hi = hallHistory.indexOfFirst { it.sampleUptime >= atTargetUptime }
        if (hi >= 0) {
            val p1 = hallHistory[hi]
            if (hi == 0) {
                val offset = p1.sampleUptime - atTargetUptime
                if (offset > maxSkew) return null
                return AlignedHallSample(
                    targetUptime = atTargetUptime,
                    alignedRawHallSpeedKmh = p1.rawHallKmh,
                    mode = AlignmentMode.NEAREST_WITHIN_SKEW,
                    residualOffsetSeconds = offset,
                    bracketGapSeconds = 0.0
                )
            }
            val p0 = hallHistory[hi - 1]
            val gap = p1.sampleUptime - p0.sampleUptime
            if (gap <= 1e-6) {
                return AlignedHallSample(
                    targetUptime = atTargetUptime,
                    alignedRawHallSpeedKmh = p1.rawHallKmh,
                    mode = AlignmentMode.INTERPOLATED,
                    residualOffsetSeconds = 0.0,
                    bracketGapSeconds = 0.0
                )
            }
            if (gap > maxGap) return null
            val frac = (atTargetUptime - p0.sampleUptime) / gap
            val interp = p0.rawHallKmh + (p1.rawHallKmh - p0.rawHallKmh) * frac
            if (!interp.isFinite() || interp < 0.0) return null
            return AlignedHallSample(
                targetUptime = atTargetUptime,
                alignedRawHallSpeedKmh = interp,
                mode = AlignmentMode.INTERPOLATED,
                residualOffsetSeconds = 0.0,
                bracketGapSeconds = gap
            )
        } else {
            val last = hallHistory.lastOrNull() ?: return null
            val offset = atTargetUptime - last.sampleUptime
            if (offset < 0.0 || offset > maxSkew) return null
            return AlignedHallSample(
                targetUptime = atTargetUptime,
                alignedRawHallSpeedKmh = last.rawHallKmh,
                mode = AlignmentMode.NEAREST_WITHIN_SKEW,
                residualOffsetSeconds = offset,
                bracketGapSeconds = 0.0
            )
        }
    }

    fun resetWindow() {
        window.clear()
        diagnostics = diagnostics.copy(acceptedWindowCount = 0)
    }

    /**
     * 清空本段霍尔历史与稳态窗口（当测速源切离原车 BLE、BLE 断连或进入模拟模式时调用），
     * 保留冷却期、已忽略倍率与 GPS 去重游标，避免跨来源混算污染。
     */
    fun resetSamplingSession() {
        rejectionAggregator.flush(reason = "reset_session")
        hallHistory.clear()
        window.clear()
        diagnostics = diagnostics.copy(
            hallHistoryCount = 0,
            acceptedWindowCount = 0
        )
    }

    fun resetAll() {
        rejectionAggregator.flush(reason = "reset_all")
        hallHistory.clear()
        window.clear()
        lastPromptedAt = Double.NEGATIVE_INFINITY
        ignoredMultiplier = null
        lastConsumedGPSSampleTimestamp = null
        diagnostics = Diagnostics()
    }

    fun markIgnored(multiplier: Double, atUptime: Double) {
        ignoredMultiplier = clampMultiplier(multiplier)
        lastPromptedAt = atUptime
        window.clear()
        diagnostics = diagnostics.copy(acceptedWindowCount = 0)
    }

    fun snooze(atUptime: Double) {
        lastPromptedAt = atUptime
        window.clear()
        diagnostics = diagnostics.copy(acceptedWindowCount = 0)
    }

    fun markApplied(atUptime: Double) {
        ignoredMultiplier = null
        lastPromptedAt = atUptime
        window.clear()
        diagnostics = diagnostics.copy(acceptedWindowCount = 0)
        CustomDiagnosticLogStore.shared.log(
            CustomDiagLevel.INFO,
            CustomDiagModule.SCHED,
            "hall_cal_applied"
        )
    }

    fun ingest(sample: PairedSample, currentMultiplier: Double): CalibrationSuggestion? {
        val sampleTs = sample.gpsSampleTimestamp
        if (sampleTs != null) {
            if (!sampleTs.isFinite()) {
                recordRejection(SampleRejectionReason.INVALID_VALUES, resetSteadyWindow = true, atUptime = sample.uptime)
                return null
            }
            val prevTs = lastConsumedGPSSampleTimestamp
            if (prevTs != null && abs(sampleTs - prevTs) < 1e-4) {
                return null
            }
            if (prevTs != null && sampleTs < prevTs) {
                recordRejection(SampleRejectionReason.DUPLICATE_OR_OUT_OF_ORDER_GPS, resetSteadyWindow = false, atUptime = sample.uptime)
                return null
            }
            lastConsumedGPSSampleTimestamp = sampleTs
        }

        val rejection = validateSampleEligibility(sample)
        if (rejection != null) {
            recordRejection(rejection, resetSteadyWindow = true, atUptime = sample.uptime)
            return null
        }

        val gpsObsUptime = sample.uptime - sample.gpsAgeSeconds
        val hallObsUptime = sample.uptime - sample.hallAgeSeconds
        val rawSkew = abs(hallObsUptime - gpsObsUptime)
        diagnostics = diagnostics.copy(lastRawTimeSkewSeconds = rawSkew)

        val effectiveRawHallKmh: Double
        if (hallHistory.isNotEmpty()) {
            val aligned = alignedRawHallSpeed(atTargetUptime = gpsObsUptime)
            if (aligned == null) {
                diagnostics = diagnostics.copy(
                    lastAlignmentMode = AlignmentMode.UNAVAILABLE,
                    lastResidualOffsetSeconds = null
                )
                recordRejection(SampleRejectionReason.TIME_ALIGNMENT_UNAVAILABLE, resetSteadyWindow = true, atUptime = sample.uptime)
                return null
            }
            effectiveRawHallKmh = aligned.alignedRawHallSpeedKmh
            diagnostics = diagnostics.copy(
                lastAlignmentMode = aligned.mode,
                lastResidualOffsetSeconds = aligned.residualOffsetSeconds,
                totalAlignedInterpolated = diagnostics.totalAlignedInterpolated +
                    if (aligned.mode == AlignmentMode.INTERPOLATED) 1 else 0,
                totalAlignedNearest = diagnostics.totalAlignedNearest +
                    if (aligned.mode == AlignmentMode.NEAREST_WITHIN_SKEW) 1 else 0
            )
        } else {
            if (rawSkew > max(0.0, config.maxDirectAlignmentSkewSeconds)) {
                diagnostics = diagnostics.copy(
                    lastAlignmentMode = AlignmentMode.UNAVAILABLE,
                    lastResidualOffsetSeconds = rawSkew
                )
                recordRejection(SampleRejectionReason.TIME_ALIGNMENT_UNAVAILABLE, resetSteadyWindow = true, atUptime = sample.uptime)
                return null
            }
            effectiveRawHallKmh = sample.rawHallSpeedKmh
            diagnostics = diagnostics.copy(
                lastAlignmentMode = AlignmentMode.DIRECT_FALLBACK,
                lastResidualOffsetSeconds = rawSkew,
                totalAlignedDirectFallback = diagnostics.totalAlignedDirectFallback + 1
            )
        }

        if (!effectiveRawHallKmh.isFinite() || effectiveRawHallKmh < config.minRawHallSpeedKmh) {
            recordRejection(SampleRejectionReason.SPEED_TOO_LOW, resetSteadyWindow = true, atUptime = sample.uptime)
            return null
        }

        val lastPt = window.lastOrNull()
        if (lastPt != null && sample.uptime - lastPt.uptime > 2.5) {
            window.clear()
        }
        val latest = window.lastOrNull()
        if (latest != null && sample.uptime - latest.uptime < 0.4) {
            recordRejection(SampleRejectionReason.SAMPLE_TOO_FREQUENT, resetSteadyWindow = false, atUptime = sample.uptime)
            return null
        }

        // 严格：被除数 = GPS 实测车速，除数 = 对齐后的原始未校准霍尔车速
        val ratio = sample.gpsSpeedKmh / effectiveRawHallKmh
        if (!ratio.isFinite() || ratio < MIN_MULTIPLIER || ratio > MAX_MULTIPLIER) {
            recordRejection(SampleRejectionReason.RATIO_OUT_OF_BOUNDS, resetSteadyWindow = true, atUptime = sample.uptime)
            return null
        }

        rejectionAggregator.recordSample(atUptime = sample.uptime)
        window.add(WindowPoint(sample.uptime, effectiveRawHallKmh, sample.gpsSpeedKmh, ratio))
        diagnostics = diagnostics.copy(
            totalAcceptedSamples = diagnostics.totalAcceptedSamples + 1,
            lastRejectionReason = null,
            lastPairedRatio = ratio
        )

        val cutoff = sample.uptime - 12.0
        while (window.isNotEmpty() && window.first().uptime < cutoff) {
            window.removeAt(0)
        }

        while (window.size >= 2) {
            val hallSpan = (window.maxOf { it.rawHallKmh }) - (window.minOf { it.rawHallKmh })
            val gpsSpan = (window.maxOf { it.gpsKmh }) - (window.minOf { it.gpsKmh })
            if (hallSpan <= config.maxSpeedSpanKmh && gpsSpan <= config.maxSpeedSpanKmh) break
            window.removeAt(0)
        }

        diagnostics = diagnostics.copy(acceptedWindowCount = window.size)

        if (window.size < config.minSampleCount) return null
        if ((window.last().uptime - window.first().uptime) < config.minSteadyDurationSeconds) return null
        if ((sample.uptime - lastPromptedAt) < config.promptCooldownSeconds) return null

        val sortedRatios = window.map { it.ratio }.sorted()
        val count = sortedRatios.size
        val q1 = sortedRatios[count / 4]
        val q3 = sortedRatios[(count * 3) / 4]
        val trimmed = if (count >= 5) sortedRatios.subList(1, count - 1) else sortedRatios
        val medianRatio = median(trimmed)
        if (medianRatio <= 0.0) return null

        val spreadRatio = (q3 - q1) / medianRatio
        if (spreadRatio > config.maxSpreadRatio) return null

        val suggested = clampMultiplier(medianRatio)
        val current = clampMultiplier(currentMultiplier)
        if (abs(suggested - current) < config.minDeviationToPrompt) return null

        val ignored = ignoredMultiplier
        if (ignored != null && abs(suggested - ignored) < 0.025) return null

        val medianHall = median(window.map { it.rawHallKmh }.sorted())
        val medianGPS = median(window.map { it.gpsKmh }.sorted())
        lastPromptedAt = sample.uptime
        window.clear()
        diagnostics = diagnostics.copy(acceptedWindowCount = 0)

        CustomDiagnosticLogStore.shared.log(
            CustomDiagLevel.INFO,
            CustomDiagModule.SCHED,
            "hall_cal_suggested",
            kv = mapOf(
                "suggested" to String.format(Locale.US, "%.3f", suggested),
                "current" to String.format(Locale.US, "%.3f", current),
                "samples" to count.toString(),
                "spread" to String.format(Locale.US, "%.4f", spreadRatio)
            )
        )

        return CalibrationSuggestion(
            suggestedMultiplier = suggested,
            currentMultiplier = current,
            medianRawHallKmh = medianHall,
            medianGPSKmh = medianGPS,
            sampleCount = count,
            spreadRatio = spreadRatio
        )
    }

    private fun recordRejection(
        reason: SampleRejectionReason,
        resetSteadyWindow: Boolean,
        atUptime: Double = System.nanoTime() / 1_000_000_000.0
    ) {
        if (resetSteadyWindow) {
            window.clear()
        }
        rejectionAggregator.recordError(reason.rawValue, atUptime = atUptime)
        diagnostics = diagnostics.copy(
            totalRejectedSamples = diagnostics.totalRejectedSamples + 1,
            lastRejectionReason = reason,
            acceptedWindowCount = window.size
        )
    }

    private fun validateSampleEligibility(sample: PairedSample): SampleRejectionReason? {
        if (!sample.uptime.isFinite() || sample.uptime < 0.0 ||
            !sample.rawHallSpeedKmh.isFinite() || sample.rawHallSpeedKmh < 0.0 ||
            !sample.gpsSpeedKmh.isFinite() || sample.gpsSpeedKmh < 0.0 ||
            !sample.hallAgeSeconds.isFinite() ||
            !sample.gpsAgeSeconds.isFinite() ||
            !sample.longitudinalG.isFinite() ||
            !sample.bumpIntensity.isFinite()
        ) {
            return SampleRejectionReason.INVALID_VALUES
        }
        if (!sample.gpsLocked) return SampleRejectionReason.GPS_NOT_LOCKED
        if (sample.hallAgeSeconds < 0.0 || sample.hallAgeSeconds > config.maxHallAgeSeconds) {
            return SampleRejectionReason.HALL_STALE
        }
        if (sample.gpsAgeSeconds < 0.0 || sample.gpsAgeSeconds > config.maxGPSAgeSeconds) {
            return SampleRejectionReason.GPS_STALE
        }
        if (sample.gpsSpeedKmh < config.minGPSSpeedKmh) {
            return SampleRejectionReason.SPEED_TOO_LOW
        }
        if (abs(sample.longitudinalG) > config.maxAbsLongitudinalG) {
            return SampleRejectionReason.NOT_STEADY_G
        }
        if (sample.bumpIntensity < 0.0 || sample.bumpIntensity > config.maxBumpIntensity) {
            return SampleRejectionReason.BUMP_TOO_HIGH
        }
        val hAcc = sample.gpsHorizontalAccuracy
        if (hAcc == null || !hAcc.isFinite() || hAcc <= 0.0 || hAcc > config.maxHorizontalAccuracyMeters) {
            return SampleRejectionReason.GPS_ACCURACY_POOR
        }
        val sAcc = sample.gpsSpeedAccuracy
        if (sAcc != null) {
            if (!sAcc.isFinite()) return SampleRejectionReason.GPS_SPEED_ACCURACY_POOR
            if (sAcc >= 0.0 && sAcc > config.maxSpeedAccuracyMps) {
                return SampleRejectionReason.GPS_SPEED_ACCURACY_POOR
            }
        }
        return null
    }

    companion object {
        const val MIN_MULTIPLIER = 0.750
        const val MAX_MULTIPLIER = 1.250
        const val MAX_LEAD_SECONDS = 0.30

        /**
         * Strict raw-GPS paired sample builder for Hall calibration.
         * Rejects samples whenever raw GPS speed is missing (`null`) or non-finite, preventing
         * any silent fallback to IMU-fused speed.
         */
        fun makeRawGPSPairedSample(
            uptime: Double,
            rawHallSpeedKmh: Double?,
            hallAgeSeconds: Double?,
            rawGPSSpeedKmh: Double?,
            gpsLocked: Boolean,
            gpsHorizontalAccuracy: Double?,
            gpsSpeedAccuracy: Double? = null,
            gpsAgeSeconds: Double?,
            gpsSampleTimestamp: Double? = null,
            longitudinalG: Double = 0.0,
            bumpIntensity: Double = 0.0
        ): PairedSample? {
            if (!uptime.isFinite() ||
                rawHallSpeedKmh == null || !rawHallSpeedKmh.isFinite() || rawHallSpeedKmh < 0.0 ||
                hallAgeSeconds == null || !hallAgeSeconds.isFinite() ||
                rawGPSSpeedKmh == null || !rawGPSSpeedKmh.isFinite() || rawGPSSpeedKmh < 0.0 ||
                gpsAgeSeconds == null || !gpsAgeSeconds.isFinite()
            ) {
                return null
            }
            return PairedSample(
                uptime = uptime,
                rawHallSpeedKmh = rawHallSpeedKmh,
                hallAgeSeconds = hallAgeSeconds,
                gpsSpeedKmh = rawGPSSpeedKmh,
                gpsLocked = gpsLocked,
                gpsHorizontalAccuracy = gpsHorizontalAccuracy,
                gpsSpeedAccuracy = gpsSpeedAccuracy,
                gpsAgeSeconds = gpsAgeSeconds,
                gpsSampleTimestamp = gpsSampleTimestamp,
                longitudinalG = longitudinalG,
                bumpIntensity = bumpIntensity
            )
        }

        /**
         * 严格提取原车 BLE 霍尔样本：仅当原车 BLE 在线且仲裁最终来源确认为 `VEHICLE_BLE` 时返回。
         * 当外接控制器接管速度（即使功率未接管导致 `controllerOwnsSpeedAndPower == false`）时，严格返回 `null`。
         */
        fun extractStrictVehicleBLEHallSample(
            arbiterResult: TelemetrySourceArbiter.Result,
            ninebotConnected: Boolean
        ): StrictVehicleBLEHallSample? {
            if (!ninebotConnected || arbiterResult.snapshot.telemetrySource != TelemetrySource.VEHICLE_BLE) {
                return null
            }
            val rawHall = arbiterResult.rawDirectSpeedForDiag
            if (rawHall == null || !rawHall.isFinite() || rawHall < 0.0) {
                return null
            }
            return StrictVehicleBLEHallSample(
                rawHallSpeedKmh = rawHall,
                hallAgeSeconds = arbiterResult.directSpeedAgeSec
            )
        }

        /**
         * 仅在最终权威来源为 `VEHICLE_BLE` 且 `ninebotLeadDeltaKmh` 为有限值时，将超前补偿增量叠加到展示车速；
         * `authoritativeSpeedKmh` 始终保持仲裁输出的原始权威车速，不受超前补偿影响。
         */
        fun splitAuthoritativeAndDisplaySpeed(
            authoritativeSnapshot: TelemetrySnapshot,
            ninebotLeadDeltaKmh: Double
        ): SplitDisplaySpeed {
            val authoritative = if (authoritativeSnapshot.speedKmh.isFinite()) {
                max(0.0, authoritativeSnapshot.speedKmh)
            } else {
                0.0
            }
            if (authoritativeSnapshot.telemetrySource != TelemetrySource.VEHICLE_BLE ||
                !ninebotLeadDeltaKmh.isFinite() ||
                ninebotLeadDeltaKmh == 0.0
            ) {
                return SplitDisplaySpeed(authoritativeSpeedKmh = authoritative, displaySpeedKmh = authoritative)
            }
            val display = max(0.0, authoritative + ninebotLeadDeltaKmh)
            return SplitDisplaySpeed(authoritativeSpeedKmh = authoritative, displaySpeedKmh = display)
        }

        fun clampMultiplier(raw: Double): Double {
            if (!raw.isFinite()) return 1.000
            val clamped = raw.coerceIn(MIN_MULTIPLIER, MAX_MULTIPLIER)
            return round(clamped * 1000.0) / 1000.0
        }

        fun calibratedDisplaySpeed(
            rawHallSpeedKmh: Double,
            multiplier: Double,
            longitudinalG: Double = 0.0,
            bumpIntensity: Double = 0.0,
            leadCompensationEnabled: Boolean = false,
            leadSeconds: Double = 0.16
        ): Double {
            if (!rawHallSpeedKmh.isFinite()) return 0.0
            val safeRaw = max(0.0, rawHallSpeedKmh)
            val safeScale = clampMultiplier(multiplier)
            val baseSpeed = safeRaw * safeScale
            if (!leadCompensationEnabled ||
                baseSpeed < 1.5 ||
                !longitudinalG.isFinite() ||
                !bumpIntensity.isFinite() ||
                !leadSeconds.isFinite()
            ) {
                return baseSpeed
            }
            val safeBump = max(0.0, bumpIntensity)
            if (safeBump >= 0.45) return baseSpeed

            val safeLead = min(MAX_LEAD_SECONDS, max(0.0, leadSeconds))
            val deadbandG = 0.04
            val absG = abs(longitudinalG)
            if (absG <= deadbandG || safeLead <= 0.0) return baseSpeed
            val effectiveG = (if (longitudinalG >= 0.0) 1.0 else -1.0) * (absG - deadbandG)
            val bumpAttenuation = max(0.0, 1.0 - (safeBump / 0.45))
            // 1 G = 9.80665 m/s² = 35.30394 km/h per second
            val rawLeadDelta = effectiveG * 35.30394 * safeLead * bumpAttenuation
            val clampedDelta = rawLeadDelta.coerceIn(-6.0, 6.0)
            return max(0.0, baseSpeed + clampedDelta)
        }

        private fun median(sorted: List<Double>): Double {
            if (sorted.isEmpty()) return 0.0
            val mid = sorted.size / 2
            return if (sorted.size % 2 == 0) (sorted[mid - 1] + sorted[mid]) * 0.5 else sorted[mid]
        }
    }
}

/**
 * 目标仪表 IP 输入校验与持久化清洗策略（供 Settings 表单显式保存与启动加载共用）。
 * 1:1 对齐 iOS `DashboardTargetIPPolicy`。
 */
sealed class DashboardTargetIPValidationResult {
    data class Valid(val normalizedIP: String) : DashboardTargetIPValidationResult()
    data class EmptyRequiresDefault(val defaultIP: String) : DashboardTargetIPValidationResult()
    data class Invalid(val message: String) : DashboardTargetIPValidationResult()
}

object DashboardTargetIPPolicy {
    /** 严格校验标准点分十进制 IPv4（4 段 0..255，无前导零、无端口、无多余字符）。 */
    fun isValidIPv4(raw: String): Boolean {
        val trimmed = raw.trim()
        if (trimmed.isEmpty()) return false
        val parts = trimmed.split('.')
        if (parts.size != 4) return false
        for (part in parts) {
            if (part.isEmpty() || part.length > 3) return false
            if (part.length > 1 && part[0] == '0') return false
            for (ch in part) {
                if (ch !in '0'..'9') return false
            }
            val value = part.toIntOrNull() ?: return false
            if (value !in 0..255) return false
        }
        return true
    }

    /**
     * 校验用户输入的仪表目标 IP：
     * - 极核（`DashboardBrand.ZEEHO`）允许留空以使用自动发现；
     * - 九号（`DashboardBrand.NINEBOT`）不允许留空，必须为合法 IPv4 或显式恢复默认 IP。
     */
    fun validateInput(
        raw: String,
        brand: DashboardBrand,
        defaultIP: String
    ): DashboardTargetIPValidationResult {
        val trimmed = raw.trim()
        if (trimmed.isEmpty()) {
            return if (brand == DashboardBrand.ZEEHO) {
                DashboardTargetIPValidationResult.Valid(normalizedIP = "")
            } else {
                DashboardTargetIPValidationResult.EmptyRequiresDefault(defaultIP = defaultIP)
            }
        }
        if (isValidIPv4(trimmed)) {
            return DashboardTargetIPValidationResult.Valid(normalizedIP = trimmed)
        }
        val example = defaultIP.ifEmpty { "192.168.1.1" }
        return DashboardTargetIPValidationResult.Invalid(
            message = "请输入有效的 IPv4 地址（例如 $example），勿包含端口或多余字符"
        )
    }

    /** 启动加载持久化 IP 时的兜底清洗：历史脏值或非法空值自动回退至型号默认 IP。 */
    fun sanitizePersistedIP(
        persisted: String?,
        brand: DashboardBrand,
        defaultIP: String
    ): String {
        if (persisted == null) {
            return if (brand == DashboardBrand.ZEEHO) "" else defaultIP
        }
        return when (val res = validateInput(persisted, brand, defaultIP)) {
            is DashboardTargetIPValidationResult.Valid -> res.normalizedIP
            is DashboardTargetIPValidationResult.EmptyRequiresDefault,
            is DashboardTargetIPValidationResult.Invalid -> if (brand == DashboardBrand.ZEEHO) "" else defaultIP
        }
    }
}
