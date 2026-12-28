// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.core.custom

import java.util.Locale
import kotlin.math.abs
import kotlin.math.ceil
import kotlin.math.floor
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

// MARK: - Eco-Speed Analysis Models (1:1 parity with iOS EcoSpeedAnalyticsEngine.swift)

enum class EcoSpeedConfidence(val rawValue: String, val displayLabel: String) {
    HIGH("high", "高可信"),
    MEDIUM("medium", "中可信"),
    LOW("low", "低可信"),
    INSUFFICIENT("insufficient", "样本不足");

    val isCredible: Boolean
        get() = this != INSUFFICIENT
}

enum class EcoSpeedGradeBucket(val rawValue: String, val displayLabel: String) {
    FLAT("flat", "平路"),
    UPHILL("uphill", "上坡"),
    DOWNHILL("downhill", "下坡"),
    UNCLASSIFIED("unclassified", "坡度未知")
}

enum class EcoSpeedInsufficientDataReason(val rawValue: String, val userMessage: String) {
    NO_TRIPS("no_trips", "暂无历史骑行记录"),
    NO_VALID_POWER_OR_SPEED("no_valid_power_or_speed", "历史轨迹缺少有效功率或车速遥测，暂无法计算经济时速"),
    INSUFFICIENT_STEADY_SAMPLES("insufficient_steady_samples", "稳态巡航样本里程不足，继续骑行积累数据后将自动生成建议"),
    MIXED_VEHICLE_OR_BATTERY_PROFILES("mixed_vehicle_or_battery_profiles", "检测到多辆车或多组电池规格记录，请先选择单一车辆/电池配置再查看经济时速")
}

data class EcoSpeedAnalysisConfig(
    val maxContinuousGapSec: Double = RideAnalyticsThresholds.DEFAULT.maxContinuousGapSec,
    val minCruiseSpeedKmh: Double = 5.0,
    val maxValidSpeedKmh: Double = 160.0,
    val maxValidAbsPowerWatts: Double = 25000.0,
    val maxSteadyAccelMps2: Double = 1.2,
    val maxSteadySpeedDeltaKmh: Double = 5.0,
    val strongRegenPowerThresholdWatts: Double = -150.0,
    val powerDeadbandWatts: Double = 15.0,
    val flatGradeThresholdPercent: Double = 2.0,
    val minElevationCoverageRatio: Double = 0.50,
    val subSegmentDistanceKm: Double = 0.10,
    val lowConfidenceMinDistanceKm: Double = 0.30,
    val lowConfidenceMinDurationSec: Double = 20.0,
    val mediumConfidenceMinDistanceKm: Double = 1.00,
    val mediumConfidenceMinDurationSec: Double = 60.0,
    val highConfidenceMinDistanceKm: Double = 3.00,
    val highConfidenceMinDurationSec: Double = 180.0,
    val steepRiseRelativeJumpRatio: Double = 0.15,
    val steepRiseMinAbsoluteJumpWhPerKm: Double = 4.0,
    val preferFlatMainCurve: Boolean = true
) {
    /** Deterministic fingerprint of all config fields affecting EcoSpeedAnalyticsEngine output. */
    val cacheFingerprint: String
        get() = listOf(
            String.format(Locale.US, "%.4f", maxContinuousGapSec),
            String.format(Locale.US, "%.4f", minCruiseSpeedKmh),
            String.format(Locale.US, "%.4f", maxValidSpeedKmh),
            String.format(Locale.US, "%.4f", maxValidAbsPowerWatts),
            String.format(Locale.US, "%.4f", maxSteadyAccelMps2),
            String.format(Locale.US, "%.4f", maxSteadySpeedDeltaKmh),
            String.format(Locale.US, "%.4f", strongRegenPowerThresholdWatts),
            String.format(Locale.US, "%.4f", powerDeadbandWatts),
            String.format(Locale.US, "%.4f", flatGradeThresholdPercent),
            String.format(Locale.US, "%.4f", minElevationCoverageRatio),
            String.format(Locale.US, "%.4f", subSegmentDistanceKm),
            String.format(Locale.US, "%.4f", lowConfidenceMinDistanceKm),
            String.format(Locale.US, "%.4f", lowConfidenceMinDurationSec),
            String.format(Locale.US, "%.4f", mediumConfidenceMinDistanceKm),
            String.format(Locale.US, "%.4f", mediumConfidenceMinDurationSec),
            String.format(Locale.US, "%.4f", highConfidenceMinDistanceKm),
            String.format(Locale.US, "%.4f", highConfidenceMinDurationSec),
            String.format(Locale.US, "%.4f", steepRiseRelativeJumpRatio),
            String.format(Locale.US, "%.4f", steepRiseMinAbsoluteJumpWhPerKm),
            if (preferFlatMainCurve) "1" else "0"
        ).joinToString("|")

    companion object {
        val DEFAULT = EcoSpeedAnalysisConfig()
    }
}

data class EcoSpeedFilter(
    val profileSignature: String? = null,
    val vehicleSnapshotName: String? = null,
    val batteryDeviceUUID: String? = null,
    val batterySnapshotLabel: String? = null,
    val minTimestamp: Double? = null,
    val maxTimestamp: Double? = null,
    val requiredTag: String? = null,
    val modTag: String? = null,
    val includeOnlyFlatWhenAvailable: Boolean = true
)

data class EcoSpeedBinStat(
    val binIndex: Int,
    val minSpeedKmh: Double,
    val maxSpeedKmh: Double?,
    val distanceKm: Double,
    val durationSec: Double,
    val dischargeWh: Double,
    val regenWh: Double,
    val netWh: Double,
    val avgWhPerKm: Double?,
    val p25WhPerKm: Double?,
    val medianWhPerKm: Double?,
    val p75WhPerKm: Double?,
    val subSegmentCount: Int,
    val tripCount: Int,
    val confidence: EcoSpeedConfidence
) {
    val id: Int get() = binIndex

    val label: String
        get() = if (maxSpeedKmh != null) {
            "${minSpeedKmh.roundToInt()}-${maxSpeedKmh.roundToInt()} km/h"
        } else {
            "${minSpeedKmh.roundToInt()}+ km/h"
        }
}

data class EcoSpeedRangeRecommendation(
    val minSpeedKmh: Double,
    val maxSpeedKmh: Double,
    val expectedWhPerKm: Double,
    val confidence: EcoSpeedConfidence,
    val isClampedBySpeedLimit: Boolean
)

data class EcoSpeedProfileSummary(
    val signature: String,
    val vehicleName: String?,
    val batteryDeviceUUID: String?,
    val batteryLabel: String?,
    val batteryNominalWh: Double? = null,
    val tripCount: Int
)

data class EcoSpeedAnalyticsReport(
    val analyzedTripCount: Int,
    val totalSteadyDistanceKm: Double,
    val totalSteadyDurationSec: Double,
    val usesFlatMainCurve: Boolean,
    val elevationCoverageRatio: Double,
    val mainBins: List<EcoSpeedBinStat>,
    val allGradeBins: List<EcoSpeedBinStat>,
    val flatBins: List<EcoSpeedBinStat>,
    val uphillBins: List<EcoSpeedBinStat>,
    val downhillBins: List<EcoSpeedBinStat>,
    val optimalBin: EcoSpeedBinStat?,
    val steepRiseStartSpeedKmh: Double?,
    val hasMixedProfiles: Boolean,
    val detectedProfiles: List<EcoSpeedProfileSummary>,
    val insufficientDataReason: EcoSpeedInsufficientDataReason?,
    val notices: List<String>
) {
    /**
     * Recommends a target cruise speed range whose historical steady-state consumption stays
     * within `targetMaxWhPerKm` (and never exceeds `speedLimitKmh` when provided).
     * Never extrapolates beyond observed credible bins.
     */
    fun recommendEcoSpeedRange(
        targetMaxWhPerKm: Double,
        speedLimitKmh: Double? = null
    ): EcoSpeedRangeRecommendation? {
        if (!targetMaxWhPerKm.isFinite() || targetMaxWhPerKm <= 0.0) return null
        if (hasMixedProfiles) return null
        val limit = speedLimitKmh?.takeIf { it.isFinite() && it > 5.0 }

        val candidates = mainBins.filter { bin ->
            if (!bin.confidence.isCredible) return@filter false
            val rate = bin.avgWhPerKm ?: return@filter false
            if (rate > targetMaxWhPerKm + 1e-6) return@filter false
            if (limit != null && bin.minSpeedKmh >= limit) return@filter false
            true
        }
        if (candidates.isEmpty()) return null

        val best = candidates.minWithOrNull(
            compareBy<EcoSpeedBinStat> { it.avgWhPerKm ?: Double.MAX_VALUE }
                .thenBy { it.minSpeedKmh }
        ) ?: return null

        var loIdx = best.binIndex
        var hiIdx = best.binIndex
        val byIndex = candidates.associateBy { it.binIndex }
        while (byIndex.containsKey(loIdx - 1)) loIdx -= 1
        while (byIndex.containsKey(hiIdx + 1)) hiIdx += 1

        val loBin = byIndex[loIdx] ?: best
        val hiBin = byIndex[hiIdx] ?: best

        var minSpd = loBin.minSpeedKmh
        var maxSpd = hiBin.maxSpeedKmh ?: (hiBin.minSpeedKmh + 5.0)
        var clamped = false
        if (limit != null && maxSpd > limit) {
            maxSpd = limit
            clamped = true
        }
        if (maxSpd <= minSpd) {
            minSpd = max(5.0, maxSpd - 5.0)
        }

        val mergedBins = (loIdx..hiIdx).mapNotNull { byIndex[it] }
        val totalDist = mergedBins.sumOf { it.distanceKm }
        val totalNet = mergedBins.sumOf { it.netWh }
        val totalDis = mergedBins.sumOf { it.dischargeWh }
        val expectedRate = if (totalDist > 1e-6) {
            (if (totalNet > 0.01) totalNet else totalDis) / totalDist
        } else {
            best.avgWhPerKm ?: targetMaxWhPerKm
        }

        return EcoSpeedRangeRecommendation(
            minSpeedKmh = minSpd,
            maxSpeedKmh = maxSpd,
            expectedWhPerKm = expectedRate,
            confidence = best.confidence,
            isClampedBySpeedLimit = clamped
        )
    }
}

// MARK: - Pre-aggregated Per-Trip Slice (for incremental caching)

data class EcoSpeedBinAccumulator(
    var distanceKm: Double = 0.0,
    var durationSec: Double = 0.0,
    var dischargeWh: Double = 0.0,
    var regenWh: Double = 0.0,
    val subSegmentWhPerKm: MutableList<Double> = mutableListOf(),
    val tripIds: MutableSet<String> = mutableSetOf()
) {
    fun merge(other: EcoSpeedBinAccumulator) {
        distanceKm += other.distanceKm
        durationSec += other.durationSec
        dischargeWh += other.dischargeWh
        regenWh += other.regenWh
        subSegmentWhPerKm.addAll(other.subSegmentWhPerKm)
        tripIds.addAll(other.tripIds)
    }

    fun copyAccumulator(): EcoSpeedBinAccumulator = EcoSpeedBinAccumulator(
        distanceKm = distanceKm,
        durationSec = durationSec,
        dischargeWh = dischargeWh,
        regenWh = regenWh,
        subSegmentWhPerKm = subSegmentWhPerKm.toMutableList(),
        tripIds = tripIds.toMutableSet()
    )
}

data class EcoSpeedTripSlice(
    val tripId: String,
    val startedAt: Double,
    val updatedAt: Double,
    val sidecarDigest: String,
    val profileSignature: String,
    val vehicleName: String?,
    val batteryDeviceUUID: String?,
    val batteryLabel: String?,
    val batteryNominalWh: Double? = null,
    val tags: Set<String>,
    val modTag: String?,
    val validSpeedIntervals: Int,
    val validElevationIntervals: Int,
    val allGradeBins: List<EcoSpeedBinAccumulator>,
    val flatBins: List<EcoSpeedBinAccumulator>,
    val uphillBins: List<EcoSpeedBinAccumulator>,
    val downhillBins: List<EcoSpeedBinAccumulator>
)

// MARK: - Core Engine

object EcoSpeedAnalyticsEngine {
    const val BIN_COUNT: Int = 12
    const val BIN_START_KMH: Double = 5.0
    const val BIN_WIDTH_KMH: Double = 5.0

    fun binIndex(speedKmh: Double): Int? {
        if (!speedKmh.isFinite() || speedKmh < BIN_START_KMH) return null
        val idx = floor((speedKmh - BIN_START_KMH) / BIN_WIDTH_KMH).toInt()
        return min(BIN_COUNT - 1, max(0, idx))
    }

    fun binBounds(index: Int): Pair<Double, Double?> {
        val lo = BIN_START_KMH + index.toDouble() * BIN_WIDTH_KMH
        val hi: Double? = if (index < BIN_COUNT - 1) lo + BIN_WIDTH_KMH else null
        return Pair(lo, hi)
    }

    fun profileSignature(metadata: RideTripSidecarMetadata?): String {
        val veh = metadata?.vehicleSnapshotName?.trim()?.takeIf { it.isNotEmpty() } ?: "default_vehicle"
        val batUUID = RideBatterySnapshotResolver.normalizedUUID(metadata?.batteryDeviceUUID)
        val batLabel = RideBatterySnapshotResolver.normalizedLabel(metadata?.batterySnapshotLabel)
        val batWh = metadata?.batteryNominalWh?.takeIf { it.isFinite() && it > 100.0 }
        val batPart = when {
            batUUID != null -> "uuid:$batUUID"
            batLabel != null -> "label:$batLabel"
            batWh != null -> "wh:${batWh.roundToInt()}"
            else -> "default_battery"
        }
        return "veh:$veh|$batPart"
    }

    fun sidecarDigest(metadata: RideTripSidecarMetadata?): String {
        if (metadata == null) return "none"
        val tags = metadata.tags.sorted().joinToString(",")
        val whStr = metadata.batteryNominalWh?.let { String.format(Locale.US, "%.1f", it) } ?: ""
        return listOf(
            metadata.vehicleSnapshotName ?: "",
            metadata.batteryDeviceUUID ?: "",
            metadata.batterySnapshotLabel ?: "",
            whStr,
            metadata.modTag ?: "",
            tags
        ).joinToString("|")
    }

    fun extractTripSlice(
        trip: RideAnalyticsTrip,
        metadata: RideTripSidecarMetadata? = null,
        config: EcoSpeedAnalysisConfig = EcoSpeedAnalysisConfig.DEFAULT
    ): EcoSpeedTripSlice {
        val allAcc = MutableList(BIN_COUNT) { EcoSpeedBinAccumulator() }
        val flatAcc = MutableList(BIN_COUNT) { EcoSpeedBinAccumulator() }
        val upAcc = MutableList(BIN_COUNT) { EcoSpeedBinAccumulator() }
        val downAcc = MutableList(BIN_COUNT) { EcoSpeedBinAccumulator() }

        val pts = trip.trackPoints
            .filter { it.timestamp.isFinite() }
            .sortedBy { it.timestamp }

        var validSpeedIntervals = 0
        var validElevationIntervals = 0
        var totalValidSpeedIntervals = 0

        if (pts.size >= 2) {
            for (i in 1 until pts.size) {
                val a = pts[i - 1]
                val b = pts[i]
                val dt = b.timestamp - a.timestamp
                if (!dt.isFinite() || dt <= 0.0 || dt > config.maxContinuousGapSec) continue
                if (!a.speedKmh.isFinite() || !b.speedKmh.isFinite() || a.speedKmh < 0.0 || b.speedKmh < 0.0) continue
                totalValidSpeedIntervals += 1
                if (hasValidAltitude(a) && hasValidAltitude(b)) {
                    val dAlt = abs(b.altitudeMeters - a.altitudeMeters)
                    if (dAlt <= 25.0) {
                        validElevationIntervals += 1
                    }
                }
            }
        }
        val tripElevationValid = totalValidSpeedIntervals > 0 &&
            (validElevationIntervals.toDouble() / totalValidSpeedIntervals.toDouble()) >= config.minElevationCoverageRatio

        class SubSegmentState(
            var binIdx: Int? = null,
            var distKm: Double = 0.0,
            var dischargeWh: Double = 0.0,
            var regenWh: Double = 0.0
        )

        val allSub = SubSegmentState()
        val flatSub = SubSegmentState()
        val upSub = SubSegmentState()
        val downSub = SubSegmentState()

        fun flushSub(state: SubSegmentState, target: MutableList<EcoSpeedBinAccumulator>, force: Boolean) {
            val idx = state.binIdx
            if (idx == null) {
                state.distKm = 0.0
                state.dischargeWh = 0.0
                state.regenWh = 0.0
                return
            }
            val minFlushKm = if (force) config.subSegmentDistanceKm * 0.5 else config.subSegmentDistanceKm
            if (state.distKm >= minFlushKm && state.distKm > 1e-6) {
                val netWh = state.dischargeWh - state.regenWh
                val energy = if (netWh > 0.01) netWh else state.dischargeWh
                if (energy > 0.01) {
                    val rate = energy / state.distKm
                    if (rate.isFinite() && rate in 1.0..500.0) {
                        target[idx].subSegmentWhPerKm.add(rate)
                    }
                }
                state.distKm = 0.0
                state.dischargeWh = 0.0
                state.regenWh = 0.0
            } else if (force) {
                state.distKm = 0.0
                state.dischargeWh = 0.0
                state.regenWh = 0.0
            }
        }

        fun flushAllSubs() {
            flushSub(allSub, allAcc, force = true)
            flushSub(flatSub, flatAcc, force = true)
            flushSub(upSub, upAcc, force = true)
            flushSub(downSub, downAcc, force = true)
            allSub.binIdx = null
            flatSub.binIdx = null
            upSub.binIdx = null
            downSub.binIdx = null
        }

        fun recordInterval(
            binIdx: Int,
            distKm: Double,
            dt: Double,
            disWh: Double,
            regWh: Double,
            target: MutableList<EcoSpeedBinAccumulator>,
            sub: SubSegmentState
        ) {
            target[binIdx].distanceKm += distKm
            target[binIdx].durationSec += dt
            target[binIdx].dischargeWh += disWh
            target[binIdx].regenWh += regWh
            target[binIdx].tripIds.add(trip.id)

            if (sub.binIdx != binIdx) {
                flushSub(sub, target, force = true)
                sub.binIdx = binIdx
            }
            sub.distKm += distKm
            sub.dischargeWh += disWh
            sub.regenWh += regWh
            if (sub.distKm >= config.subSegmentDistanceKm) {
                flushSub(sub, target, force = false)
            }
        }

        if (pts.size >= 2) {
            for (i in 1 until pts.size) {
                val a = pts[i - 1]
                val b = pts[i]
                val dt = b.timestamp - a.timestamp
                if (!dt.isFinite() || dt <= 0.0 || dt > config.maxContinuousGapSec) {
                    flushAllSubs()
                    continue
                }
                val s1 = a.speedKmh
                val s2 = b.speedKmh
                if (!s1.isFinite() || !s2.isFinite() || s1 < 0.0 || s2 < 0.0 ||
                    s1 > config.maxValidSpeedKmh || s2 > config.maxValidSpeedKmh
                ) {
                    flushAllSubs()
                    continue
                }
                validSpeedIntervals += 1

                val rawP1 = a.powerWatts
                val rawP2 = b.powerWatts
                if (rawP1 == null || rawP2 == null || !rawP1.isFinite() || !rawP2.isFinite() ||
                    abs(rawP1) > config.maxValidAbsPowerWatts || abs(rawP2) > config.maxValidAbsPowerWatts
                ) {
                    flushAllSubs()
                    continue
                }

                val avgSpeed = 0.5 * (s1 + s2)
                if (avgSpeed < config.minCruiseSpeedKmh) {
                    flushAllSubs()
                    continue
                }

                val speedDelta = abs(s2 - s1)
                val accelMps2 = abs(((s2 - s1) / 3.6) / dt)
                if (speedDelta > config.maxSteadySpeedDeltaKmh || accelMps2 > config.maxSteadyAccelMps2) {
                    flushAllSubs()
                    continue
                }

                val avgPowerRaw = 0.5 * (rawP1 + rawP2)
                if (avgPowerRaw < config.strongRegenPowerThresholdWatts) {
                    flushAllSubs()
                    continue
                }

                val idx = binIndex(avgSpeed)
                if (idx == null) {
                    flushAllSubs()
                    continue
                }

                val distKm = (avgSpeed * dt) / 3600.0
                if (distKm <= 1e-9) continue

                val p1 = if (abs(rawP1) > config.powerDeadbandWatts) rawP1 else 0.0
                val p2 = if (abs(rawP2) > config.powerDeadbandWatts) rawP2 else 0.0
                val energy = EnergyCredibilityPolicy.trapezoidalEnergyWh(p1, p2, dt)

                recordInterval(idx, distKm, dt, energy.dischargeWh, energy.regenWh, allAcc, allSub)

                val gradeBucket: EcoSpeedGradeBucket = if (tripElevationValid && hasValidAltitude(a) && hasValidAltitude(b)) {
                    val distMeters = distKm * 1000.0
                    if (distMeters >= 2.0) {
                        val gradePct = ((b.altitudeMeters - a.altitudeMeters) / distMeters) * 100.0
                        when {
                            !gradePct.isFinite() || abs(gradePct) > 35.0 -> EcoSpeedGradeBucket.UNCLASSIFIED
                            gradePct > config.flatGradeThresholdPercent -> EcoSpeedGradeBucket.UPHILL
                            gradePct < -config.flatGradeThresholdPercent -> EcoSpeedGradeBucket.DOWNHILL
                            else -> EcoSpeedGradeBucket.FLAT
                        }
                    } else {
                        EcoSpeedGradeBucket.UNCLASSIFIED
                    }
                } else {
                    EcoSpeedGradeBucket.UNCLASSIFIED
                }

                when (gradeBucket) {
                    EcoSpeedGradeBucket.FLAT -> {
                        recordInterval(idx, distKm, dt, energy.dischargeWh, energy.regenWh, flatAcc, flatSub)
                        flushSub(upSub, upAcc, force = true); upSub.binIdx = null
                        flushSub(downSub, downAcc, force = true); downSub.binIdx = null
                    }
                    EcoSpeedGradeBucket.UPHILL -> {
                        recordInterval(idx, distKm, dt, energy.dischargeWh, energy.regenWh, upAcc, upSub)
                        flushSub(flatSub, flatAcc, force = true); flatSub.binIdx = null
                        flushSub(downSub, downAcc, force = true); downSub.binIdx = null
                    }
                    EcoSpeedGradeBucket.DOWNHILL -> {
                        recordInterval(idx, distKm, dt, energy.dischargeWh, energy.regenWh, downAcc, downSub)
                        flushSub(flatSub, flatAcc, force = true); flatSub.binIdx = null
                        flushSub(upSub, upAcc, force = true); upSub.binIdx = null
                    }
                    EcoSpeedGradeBucket.UNCLASSIFIED -> {
                        flushSub(flatSub, flatAcc, force = true); flatSub.binIdx = null
                        flushSub(upSub, upAcc, force = true); upSub.binIdx = null
                        flushSub(downSub, downAcc, force = true); downSub.binIdx = null
                    }
                }
            }
        }
        flushAllSubs()

        return EcoSpeedTripSlice(
            tripId = trip.id,
            startedAt = trip.summary.startedAt,
            updatedAt = trip.summary.updatedAt ?: trip.summary.endedAt,
            sidecarDigest = sidecarDigest(metadata),
            profileSignature = profileSignature(metadata),
            vehicleName = metadata?.vehicleSnapshotName?.trim()?.takeIf { it.isNotEmpty() },
            batteryDeviceUUID = RideBatterySnapshotResolver.normalizedUUID(metadata?.batteryDeviceUUID),
            batteryLabel = RideBatterySnapshotResolver.normalizedLabel(metadata?.batterySnapshotLabel),
            batteryNominalWh = metadata?.batteryNominalWh?.takeIf { it.isFinite() && it > 100.0 },
            tags = metadata?.tags?.toSet() ?: emptySet(),
            modTag = metadata?.modTag?.trim()?.takeIf { it.isNotEmpty() },
            validSpeedIntervals = validSpeedIntervals,
            validElevationIntervals = validElevationIntervals,
            allGradeBins = allAcc,
            flatBins = flatAcc,
            uphillBins = upAcc,
            downhillBins = downAcc
        )
    }

    fun analyze(
        trips: List<RideAnalyticsTrip>,
        metadataByTripId: Map<String, RideTripSidecarMetadata> = emptyMap(),
        filter: EcoSpeedFilter = EcoSpeedFilter(),
        config: EcoSpeedAnalysisConfig = EcoSpeedAnalysisConfig.DEFAULT
    ): EcoSpeedAnalyticsReport {
        val slices = trips.map { trip ->
            extractTripSlice(trip, metadata = metadataByTripId[trip.id], config = config)
        }
        return aggregate(slices = slices, filter = filter, config = config)
    }

    fun aggregate(
        slices: List<EcoSpeedTripSlice>,
        filter: EcoSpeedFilter = EcoSpeedFilter(),
        config: EcoSpeedAnalysisConfig = EcoSpeedAnalysisConfig.DEFAULT
    ): EcoSpeedAnalyticsReport {
        val filterSig = filter.profileSignature?.trim()?.takeIf { it.isNotEmpty() }
        val filterVeh = filter.vehicleSnapshotName?.trim()?.takeIf { it.isNotEmpty() }
        val filterUUID = RideBatterySnapshotResolver.normalizedUUID(filter.batteryDeviceUUID)
        val filterBatLabel = RideBatterySnapshotResolver.normalizedLabel(filter.batterySnapshotLabel)
        val filterTag = filter.requiredTag?.trim()?.takeIf { it.isNotEmpty() }
        val filterMod = filter.modTag?.trim()?.takeIf { it.isNotEmpty() }

        val filtered = slices.filter { s ->
            if (filterSig != null && s.profileSignature != filterSig) return@filter false
            if (filterVeh != null && s.vehicleName != filterVeh) return@filter false
            if (filterUUID != null && s.batteryDeviceUUID != filterUUID) return@filter false
            if (filterBatLabel != null && s.batteryLabel != filterBatLabel) return@filter false
            if (filter.minTimestamp != null && s.startedAt < filter.minTimestamp) return@filter false
            if (filter.maxTimestamp != null && s.startedAt > filter.maxTimestamp) return@filter false
            if (filterTag != null && !s.tags.contains(filterTag)) return@filter false
            if (filterMod != null && s.modTag != filterMod) return@filter false
            true
        }

        if (filtered.isEmpty()) {
            return emptyReport(EcoSpeedInsufficientDataReason.NO_TRIPS)
        }

        // Detect distinct vehicle/battery profiles
        val profileMap = LinkedHashMap<String, EcoSpeedProfileSummary>()
        for (s in filtered) {
            val existing = profileMap[s.profileSignature]
            if (existing != null) {
                profileMap[s.profileSignature] = existing.copy(tripCount = existing.tripCount + 1)
            } else {
                profileMap[s.profileSignature] = EcoSpeedProfileSummary(
                    signature = s.profileSignature,
                    vehicleName = s.vehicleName,
                    batteryDeviceUUID = s.batteryDeviceUUID,
                    batteryLabel = s.batteryLabel,
                    batteryNominalWh = s.batteryNominalWh,
                    tripCount = 1
                )
            }
        }
        val detectedProfiles = profileMap.values.sortedWith(
            compareByDescending<EcoSpeedProfileSummary> { it.tripCount }.thenBy { it.signature }
        )

        // Any time >1 distinct profileSignature remains after filtering (even if vehicleName matched), flag mixed profiles!
        val hasMixedProfiles = detectedProfiles.size > 1

        val allMerged = MutableList(BIN_COUNT) { EcoSpeedBinAccumulator() }
        val flatMerged = MutableList(BIN_COUNT) { EcoSpeedBinAccumulator() }
        val upMerged = MutableList(BIN_COUNT) { EcoSpeedBinAccumulator() }
        val downMerged = MutableList(BIN_COUNT) { EcoSpeedBinAccumulator() }

        var totalSpeedIntervals = 0
        var totalElevIntervals = 0

        for (s in filtered) {
            totalSpeedIntervals += s.validSpeedIntervals
            totalElevIntervals += s.validElevationIntervals
            for (i in 0 until BIN_COUNT) {
                allMerged[i].merge(s.allGradeBins[i])
                flatMerged[i].merge(s.flatBins[i])
                upMerged[i].merge(s.uphillBins[i])
                downMerged[i].merge(s.downhillBins[i])
            }
        }

        val elevCoverage = if (totalSpeedIntervals > 0) {
            totalElevIntervals.toDouble() / totalSpeedIntervals.toDouble()
        } else {
            0.0
        }

        val allBins = buildBinStats(allMerged, config)
        val flatBins = buildBinStats(flatMerged, config)
        val upBins = buildBinStats(upMerged, config)
        val downBins = buildBinStats(downMerged, config)

        val credibleFlatBins = flatBins.filter { it.confidence.isCredible }
        val useFlatMain = config.preferFlatMainCurve &&
            filter.includeOnlyFlatWhenAvailable &&
            credibleFlatBins.size >= 2

        val mainBins = if (useFlatMain) flatBins else allBins
        val totalSteadyDist = mainBins.sumOf { it.distanceKm }
        val totalSteadyDur = mainBins.sumOf { it.durationSec }

        val credibleMainBins = mainBins.filter { it.confidence.isCredible && it.avgWhPerKm != null }
        val notices = mutableListOf<String>()

        if (hasMixedProfiles) {
            notices.add("检测到 ${detectedProfiles.size} 组不同车辆/电池配置，已停止跨配置混算，请先筛选单一配置")
        } else if (useFlatMain) {
            notices.add("主曲线已自动优先采用平路稳态样本（|坡度| ≤ ${config.flatGradeThresholdPercent.roundToInt()}%）")
        } else if (elevCoverage < config.minElevationCoverageRatio) {
            notices.add("部分历史行程缺少有效海拔，当前展示全坡度综合曲线（未伪造平路分级）")
        }

        val insufficientReason: EcoSpeedInsufficientDataReason? = when {
            hasMixedProfiles -> EcoSpeedInsufficientDataReason.MIXED_VEHICLE_OR_BATTERY_PROFILES
            allBins.sumOf { it.distanceKm } <= 1e-6 -> EcoSpeedInsufficientDataReason.NO_VALID_POWER_OR_SPEED
            credibleMainBins.isEmpty() -> EcoSpeedInsufficientDataReason.INSUFFICIENT_STEADY_SAMPLES
            else -> null
        }

        val optimalBin: EcoSpeedBinStat? = if (hasMixedProfiles) {
            null
        } else {
            credibleMainBins.minWithOrNull(
                compareBy<EcoSpeedBinStat> { it.avgWhPerKm ?: Double.MAX_VALUE }
                    .thenBy { it.minSpeedKmh }
            )
        }

        val steepRiseSpeed: Double? = if (hasMixedProfiles) {
            null
        } else {
            detectSteepRiseSpeed(credibleMainBins, optimalBin, config)
        }

        return EcoSpeedAnalyticsReport(
            analyzedTripCount = filtered.size,
            totalSteadyDistanceKm = totalSteadyDist,
            totalSteadyDurationSec = totalSteadyDur,
            usesFlatMainCurve = useFlatMain,
            elevationCoverageRatio = elevCoverage,
            mainBins = mainBins,
            allGradeBins = allBins,
            flatBins = flatBins,
            uphillBins = upBins,
            downhillBins = downBins,
            optimalBin = optimalBin,
            steepRiseStartSpeedKmh = steepRiseSpeed,
            hasMixedProfiles = hasMixedProfiles,
            detectedProfiles = detectedProfiles,
            insufficientDataReason = insufficientReason,
            notices = notices
        )
    }

    // MARK: - Private Helpers

    private fun hasValidAltitude(pt: RideAnalyticsTrackPoint): Boolean {
        return RideAnalyticsGeoMath.isValidCoordinate(pt.latitude, pt.longitude) &&
            pt.altitudeMeters.isFinite() &&
            abs(pt.altitudeMeters) > 0.01
    }

    private fun buildBinStats(
        accumulators: List<EcoSpeedBinAccumulator>,
        config: EcoSpeedAnalysisConfig
    ): List<EcoSpeedBinStat> {
        return accumulators.mapIndexed { idx, acc ->
            val (lo, hi) = binBounds(idx)
            val netWh = acc.dischargeWh - acc.regenWh
            val confidence = classifyConfidence(acc.distanceKm, acc.durationSec, config)
            val avgWhPerKm: Double? = if (acc.distanceKm > 1e-6) {
                val energy = if (netWh > 0.01) netWh else acc.dischargeWh
                if (energy > 0.01) energy / acc.distanceKm else null
            } else {
                null
            }
            val sortedSubs = acc.subSegmentWhPerKm.sorted()
            val p25 = percentile(sortedSubs, 0.25)
            val median = percentile(sortedSubs, 0.50)
            val p75 = percentile(sortedSubs, 0.75)

            EcoSpeedBinStat(
                binIndex = idx,
                minSpeedKmh = lo,
                maxSpeedKmh = hi,
                distanceKm = acc.distanceKm,
                durationSec = acc.durationSec,
                dischargeWh = acc.dischargeWh,
                regenWh = acc.regenWh,
                netWh = netWh,
                avgWhPerKm = avgWhPerKm,
                p25WhPerKm = p25,
                medianWhPerKm = median,
                p75WhPerKm = p75,
                subSegmentCount = sortedSubs.size,
                tripCount = acc.tripIds.size,
                confidence = confidence
            )
        }
    }

    private fun classifyConfidence(
        distanceKm: Double,
        durationSec: Double,
        config: EcoSpeedAnalysisConfig
    ): EcoSpeedConfidence {
        if (distanceKm >= config.highConfidenceMinDistanceKm && durationSec >= config.highConfidenceMinDurationSec) {
            return EcoSpeedConfidence.HIGH
        }
        if (distanceKm >= config.mediumConfidenceMinDistanceKm && durationSec >= config.mediumConfidenceMinDurationSec) {
            return EcoSpeedConfidence.MEDIUM
        }
        if (distanceKm >= config.lowConfidenceMinDistanceKm && durationSec >= config.lowConfidenceMinDurationSec) {
            return EcoSpeedConfidence.LOW
        }
        return EcoSpeedConfidence.INSUFFICIENT
    }

    private fun percentile(sorted: List<Double>, p: Double): Double? {
        if (sorted.isEmpty()) return null
        if (sorted.size == 1) return sorted[0]
        val clamped = min(1.0, max(0.0, p))
        val pos = clamped * (sorted.size - 1).toDouble()
        val lo = floor(pos).toInt()
        val hi = ceil(pos).toInt()
        if (lo == hi) return sorted[lo]
        val frac = pos - lo.toDouble()
        return sorted[lo] + (sorted[hi] - sorted[lo]) * frac
    }

    private fun detectSteepRiseSpeed(
        credibleBins: List<EcoSpeedBinStat>,
        optimalBin: EcoSpeedBinStat?,
        config: EcoSpeedAnalysisConfig
    ): Double? {
        val opt = optimalBin ?: return null
        val optRate = opt.avgWhPerKm ?: return null
        val aboveOptimal = credibleBins
            .filter { it.binIndex > opt.binIndex && it.avgWhPerKm != null }
            .sortedBy { it.binIndex }
        if (aboveOptimal.isEmpty()) return null

        var prevRate = optRate
        for (bin in aboveOptimal) {
            val rate = bin.avgWhPerKm ?: continue
            val absJump = rate - prevRate
            val relJump = if (prevRate > 1e-6) absJump / prevRate else 0.0
            val aboveOptJump = rate - optRate
            val aboveOptRel = if (optRate > 1e-6) aboveOptJump / optRate else 0.0
            if ((relJump >= config.steepRiseRelativeJumpRatio && absJump >= config.steepRiseMinAbsoluteJumpWhPerKm) ||
                (aboveOptRel >= config.steepRiseRelativeJumpRatio * 1.5 && aboveOptJump >= config.steepRiseMinAbsoluteJumpWhPerKm * 1.5)
            ) {
                return bin.minSpeedKmh
            }
            prevRate = rate
        }
        return null
    }

    private fun emptyReport(reason: EcoSpeedInsufficientDataReason): EcoSpeedAnalyticsReport {
        val emptyBins = (0 until BIN_COUNT).map { idx ->
            val (lo, hi) = binBounds(idx)
            EcoSpeedBinStat(
                binIndex = idx,
                minSpeedKmh = lo,
                maxSpeedKmh = hi,
                distanceKm = 0.0,
                durationSec = 0.0,
                dischargeWh = 0.0,
                regenWh = 0.0,
                netWh = 0.0,
                avgWhPerKm = null,
                p25WhPerKm = null,
                medianWhPerKm = null,
                p75WhPerKm = null,
                subSegmentCount = 0,
                tripCount = 0,
                confidence = EcoSpeedConfidence.INSUFFICIENT
            )
        }
        return EcoSpeedAnalyticsReport(
            analyzedTripCount = 0,
            totalSteadyDistanceKm = 0.0,
            totalSteadyDurationSec = 0.0,
            usesFlatMainCurve = false,
            elevationCoverageRatio = 0.0,
            mainBins = emptyBins,
            allGradeBins = emptyBins,
            flatBins = emptyBins,
            uphillBins = emptyBins,
            downhillBins = emptyBins,
            optimalBin = null,
            steepRiseStartSpeedKmh = null,
            hasMixedProfiles = false,
            detectedProfiles = emptyList(),
            insufficientDataReason = reason,
            notices = listOf(reason.userMessage)
        )
    }
}

// MARK: - Incremental Thread-Safe Cache

class EcoSpeedAnalyticsCache {
    private data class CachedEntry(
        val updatedAt: Double,
        val sidecarDigest: String,
        val slice: EcoSpeedTripSlice
    )

    private val lock = Any()
    private var lastStoreRevision: Long = 0L
    private var lastConfigFingerprint: String = ""
    private val entriesByTripId = HashMap<String, CachedEntry>()

    var cachedTripCount: Int = 0
        get() = synchronized(lock) { entriesByTripId.size }
        private set

    fun invalidateAll() = synchronized(lock) {
        entriesByTripId.clear()
        lastStoreRevision = 0L
        lastConfigFingerprint = ""
    }

    fun analyze(
        trips: List<RideAnalyticsTrip>,
        storeMutationRevision: Long,
        metadataByTripId: Map<String, RideTripSidecarMetadata> = emptyMap(),
        filter: EcoSpeedFilter = EcoSpeedFilter(),
        config: EcoSpeedAnalysisConfig = EcoSpeedAnalysisConfig.DEFAULT
    ): EcoSpeedAnalyticsReport {
        val currentIds = trips.map { it.id }.toSet()
        val configFp = config.cacheFingerprint

        val slicesToAggregate: List<EcoSpeedTripSlice> = synchronized(lock) {
            if (lastConfigFingerprint != configFp) {
                entriesByTripId.clear()
                lastConfigFingerprint = configFp
            }
            // Prune deleted trips
            val iterator = entriesByTripId.keys.iterator()
            while (iterator.hasNext()) {
                if (!currentIds.contains(iterator.next())) {
                    iterator.remove()
                }
            }
            val result = ArrayList<EcoSpeedTripSlice>(trips.size)
            for (trip in trips) {
                val meta = metadataByTripId[trip.id]
                val digest = EcoSpeedAnalyticsEngine.sidecarDigest(meta)
                val updatedAt = trip.summary.updatedAt ?: trip.summary.endedAt
                val cached = entriesByTripId[trip.id]
                if (cached != null &&
                    abs(cached.updatedAt - updatedAt) <= 1e-6 &&
                    cached.sidecarDigest == digest &&
                    lastStoreRevision == storeMutationRevision
                ) {
                    result.add(cached.slice)
                } else if (cached != null &&
                    abs(cached.updatedAt - updatedAt) <= 1e-6 &&
                    cached.sidecarDigest == digest
                ) {
                    result.add(cached.slice)
                } else {
                    val fresh = EcoSpeedAnalyticsEngine.extractTripSlice(trip, metadata = meta, config = config)
                    entriesByTripId[trip.id] = CachedEntry(
                        updatedAt = updatedAt,
                        sidecarDigest = digest,
                        slice = fresh
                    )
                    result.add(fresh)
                }
            }
            lastStoreRevision = storeMutationRevision
            result
        }

        return EcoSpeedAnalyticsEngine.aggregate(slices = slicesToAggregate, filter = filter, config = config)
    }

    companion object {
        val shared = EcoSpeedAnalyticsCache()
    }
}
