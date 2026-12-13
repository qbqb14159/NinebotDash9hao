// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.core.custom

import java.util.Locale
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.round

/**
 * 原车霍尔车速 vs GPS 实测车速自动标定器 + 加速超前延迟补偿计算器（1:1 对齐 iOS 侧实现）：
 * - 严格倍率定义：`推荐倍率 = GPS 实测车速 / 原始未校准霍尔车速`（被除数 = GPS，除数 = 原始霍尔）
 * - 校准应用定义：`显示车速 = 原始霍尔车速 × 倍率`（精确到小数点后 3 位，如 0.925×）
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
        val promptCooldownSeconds: Double = 180.0
    )

    private data class WindowPoint(
        val uptime: Double,
        val rawHallKmh: Double,
        val gpsKmh: Double,
        val ratio: Double
    )

    private val window = ArrayList<WindowPoint>(16)
    private var lastPromptedAt: Double = Double.NEGATIVE_INFINITY
    private var ignoredMultiplier: Double? = null
    private var lastConsumedGPSSampleTimestamp: Double? = null

    fun resetWindow() {
        window.clear()
    }

    fun resetAll() {
        window.clear()
        lastPromptedAt = Double.NEGATIVE_INFINITY
        ignoredMultiplier = null
        lastConsumedGPSSampleTimestamp = null
    }

    fun markIgnored(multiplier: Double, atUptime: Double) {
        ignoredMultiplier = clampMultiplier(multiplier)
        lastPromptedAt = atUptime
        window.clear()
    }

    fun snooze(atUptime: Double) {
        lastPromptedAt = atUptime
        window.clear()
    }

    fun markApplied(atUptime: Double) {
        ignoredMultiplier = null
        lastPromptedAt = atUptime
        window.clear()
    }

    fun ingest(sample: PairedSample, currentMultiplier: Double): CalibrationSuggestion? {
        val sampleTs = sample.gpsSampleTimestamp
        if (sampleTs != null) {
            if (!sampleTs.isFinite()) {
                window.clear()
                return null
            }
            val prevTs = lastConsumedGPSSampleTimestamp
            if (prevTs != null) {
                if (sampleTs < prevTs) {
                    window.clear()
                    return null
                }
                if (abs(sampleTs - prevTs) < 1e-4) {
                    return null
                }
            }
        }

        if (!isEligibleSample(sample)) {
            window.clear()
            return null
        }

        val lastPt = window.lastOrNull()
        if (lastPt != null && sample.uptime - lastPt.uptime > 2.5) {
            window.clear()
        }
        val latest = window.lastOrNull()
        if (latest != null && sample.uptime - latest.uptime < 0.4) {
            return null
        }

        // 严格：被除数 = GPS 实测车速，除数 = 原始未校准霍尔车速
        val ratio = sample.gpsSpeedKmh / sample.rawHallSpeedKmh
        if (!ratio.isFinite() || ratio < MIN_MULTIPLIER || ratio > MAX_MULTIPLIER) {
            window.clear()
            return null
        }

        if (sampleTs != null) {
            lastConsumedGPSSampleTimestamp = sampleTs
        }
        window.add(WindowPoint(sample.uptime, sample.rawHallSpeedKmh, sample.gpsSpeedKmh, ratio))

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

        return CalibrationSuggestion(
            suggestedMultiplier = suggested,
            currentMultiplier = current,
            medianRawHallKmh = medianHall,
            medianGPSKmh = medianGPS,
            sampleCount = count,
            spreadRatio = spreadRatio
        )
    }

    private fun isEligibleSample(sample: PairedSample): Boolean {
        if (!sample.gpsLocked) return false
        if (!sample.rawHallSpeedKmh.isFinite() || !sample.gpsSpeedKmh.isFinite()) return false
        if (!sample.hallAgeSeconds.isFinite() || !sample.gpsAgeSeconds.isFinite()) return false
        if (!sample.longitudinalG.isFinite() || !sample.bumpIntensity.isFinite()) return false
        if (sample.rawHallSpeedKmh < config.minRawHallSpeedKmh || sample.gpsSpeedKmh < config.minGPSSpeedKmh) return false
        if (sample.hallAgeSeconds < 0.0 || sample.hallAgeSeconds > config.maxHallAgeSeconds) return false
        if (sample.gpsAgeSeconds < 0.0 || sample.gpsAgeSeconds > config.maxGPSAgeSeconds) return false
        if (abs(sample.longitudinalG) > config.maxAbsLongitudinalG) return false
        if (sample.bumpIntensity > config.maxBumpIntensity) return false
        val hAcc = sample.gpsHorizontalAccuracy ?: return false
        if (!hAcc.isFinite() || hAcc <= 0.0 || hAcc > config.maxHorizontalAccuracyMeters) return false
        val sAcc = sample.gpsSpeedAccuracy
        if (sAcc != null && (!sAcc.isFinite() || (sAcc >= 0.0 && sAcc > config.maxSpeedAccuracyMps))) return false
        return true
    }

    companion object {
        const val MIN_MULTIPLIER = 0.750
        const val MAX_MULTIPLIER = 1.250
        const val MAX_LEAD_SECONDS = 0.30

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
            val safeRaw = max(0.0, rawHallSpeedKmh)
            val safeScale = clampMultiplier(multiplier)
            val baseSpeed = safeRaw * safeScale
            if (!leadCompensationEnabled || baseSpeed < 1.5 || bumpIntensity >= 0.45) {
                return baseSpeed
            }
            val safeLead = leadSeconds.coerceIn(0.0, MAX_LEAD_SECONDS)
            val deadbandG = 0.04
            val absG = abs(longitudinalG)
            if (absG <= deadbandG || safeLead <= 0.0) return baseSpeed
            val effectiveG = (if (longitudinalG >= 0.0) 1.0 else -1.0) * (absG - deadbandG)
            val bumpAttenuation = max(0.0, 1.0 - (bumpIntensity / 0.45))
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
