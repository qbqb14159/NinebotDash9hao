// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.core.custom

import com.zyfzsi.ninebotdash.core.navigation.NavigationTravelMode
import java.util.Locale
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToLong

// MARK: - Constants (Cross-Platform Parity Contract, 1:1 with NavigationEnergyPredictor.swift)

object NavigationEnergyPredictorConstants {
    const val MIN_REASONABLE_WH_PER_KM: Double = 10.0
    const val MAX_REASONABLE_WH_PER_KM: Double = 150.0

    const val MIN_LIVE_WINDOW_KM_FOR_BLEND: Double = 0.3
    const val LIVE_BLEND_SATURATION_KM: Double = 3.0
    const val MAX_LIVE_BLEND_WEIGHT_WITH_EXACT_HISTORY: Double = 0.75
    const val MAX_LIVE_BLEND_WEIGHT_WITH_FALLBACK_HISTORY: Double = 0.85
    const val MIN_LIVE_WINDOW_KM_WITHOUT_HISTORY: Double = 1.0

    const val RELIABLE_HISTORY_MIN_TRIPS: Int = 2
    const val RELIABLE_HISTORY_MIN_DISTANCE_KM: Double = 5.0
    const val WEAK_HISTORY_MIN_DISTANCE_KM: Double = 1.0
    const val HISTORY_LOOKBACK_SEC: Double = 90.0 * 86400.0
    const val HISTORY_MAX_TRIPS: Int = 30

    const val ROUTE_FACTOR_MIN: Double = 0.92
    const val ROUTE_FACTOR_MAX: Double = 1.18
    const val HIGH_TRAFFIC_LIGHT_DENSITY_PER_KM: Double = 1.5
    const val HIGH_SPEED_DELTA_THRESHOLD_KMH: Double = 8.0

    const val ARRIVAL_DISTANCE_THRESHOLD_METERS: Double = 30.0
    const val MIN_REFRESH_INTERVAL_SEC: Double = 2.0
    const val MIN_REFRESH_DISTANCE_DELTA_METERS: Double = 100.0
    const val SOC_DISPLAY_HYSTERESIS_PERCENT: Double = 1.0
}

// MARK: - Input Models

enum class NavigationEnergyBatterySource(val rawValue: String, val displayLabel: String) {
    YANYANG_BMS_AH("yanyang_bms_ah", "彦阳 BMS 剩余容量"),
    YANYANG_BMS_SOC("yanyang_bms_soc", "彦阳 BMS SOC"),
    VEHICLE_BLE_SOC("vehicle_ble_soc", "原车 BLE 电量");

    companion object {
        fun fromRaw(raw: String?): NavigationEnergyBatterySource? = entries.firstOrNull { it.rawValue == raw }
    }
}

enum class NavigationEnergyBaselineScope(val rawValue: String, val displayLabel: String) {
    EXACT_UUID("exact_uuid", "同电池历史基线"),
    SAME_LABEL("same_label", "同配置历史基线"),
    ALL_TRIPS_FALLBACK("all_trips_fallback", "跨电池历史能耗"),
    NONE("none", "无历史基线");

    companion object {
        fun fromRaw(raw: String?): NavigationEnergyBaselineScope =
            entries.firstOrNull { it.rawValue == raw } ?: NONE
    }
}

enum class NavigationEnergyConfidence(val rawValue: String, val displayLabel: String) {
    HIGH("high", "高可信"),
    MEDIUM("medium", "中可信"),
    LOW("low", "粗略估算");

    companion object {
        fun fromRaw(raw: String?): NavigationEnergyConfidence? = entries.firstOrNull { it.rawValue == raw }
    }
}

enum class NavigationEnergyUnavailableReason(val rawValue: String, val userMessage: String) {
    DEMO_MODE("demo_mode", "演示模式下不生成真实电量预测"),
    NO_BATTERY_TELEMETRY("no_battery_telemetry", "未检测到实时电池电量，请先连接彦阳 BMS 或原车蓝牙"),
    MISSING_BATTERY_CAPACITY("missing_battery_capacity", "缺少当前电池总容量规格，请连接彦阳 BMS 或在电池设置中确认容量"),
    INSUFFICIENT_ENERGY_DATA("insufficient_energy_data", "历史能耗样本不足，骑行满 1.0 km 后将自动生成到达电量预测"),
    INVALID_ROUTE_DISTANCE("invalid_route_distance", "当前路线距离无效，暂无法预测到达电量");

    companion object {
        fun fromRaw(raw: String?): NavigationEnergyUnavailableReason? = entries.firstOrNull { it.rawValue == raw }
    }
}

enum class NavigationRoundTripMode(val rawValue: String) {
    EXACT_INITIAL_ROUTE("exact_initial_route"),
    REROUTED_ORIGINAL_BASELINE_ESTIMATE("rerouted_original_baseline_estimate"),
    UNAVAILABLE_AFTER_REROUTE("unavailable_after_reroute"),
    UNAVAILABLE("unavailable");

    companion object {
        fun fromRaw(raw: String?): NavigationRoundTripMode =
            entries.firstOrNull { it.rawValue == raw } ?: UNAVAILABLE
    }
}

data class LiveBatteryEnergyInput(
    val isDemoOrPreview: Boolean = false,
    val bmsConnected: Boolean = false,
    val bmsIsFresh: Boolean = false,
    val bmsSocPercent: Int? = null,
    val bmsRemainingAh: Double? = null,
    val bmsDesignAh: Double? = null,
    val bmsNominalVoltageV: Double? = null,
    val vehicleBleConnected: Boolean = false,
    val vehicleSocPercent: Int? = null,
    val activeDeviceUUID: String? = null,
    /** Legacy/shared confirmed pack Wh; when channel-specific fields are provided, each channel uses ONLY its own bound capacity. */
    val confirmedProfilePackWh: Double? = null,
    /** Confirmed pack Wh bound strictly to the online BMS device UUID. */
    val bmsConfirmedProfilePackWh: Double? = null,
    /** Confirmed pack Wh bound strictly to the online Vehicle BLE device UUID. */
    val vehicleConfirmedProfilePackWh: Double? = null
)

data class LiveEnergyConsumptionInput(
    val rollingWhPerKm: Double? = null,
    val rollingWindowKm: Double = 0.0,
    val sessionDistanceKm: Double = 0.0,
    val sessionConsumedWh: Double = 0.0,
    val sessionRegenWh: Double = 0.0
)

data class HistoricalEnergyBaseline(
    val scope: NavigationEnergyBaselineScope = NavigationEnergyBaselineScope.NONE,
    val weightedWhPerKm: Double? = null,
    val p25WhPerKm: Double? = null,
    val p75WhPerKm: Double? = null,
    val sampleTripCount: Int = 0,
    val sampleDistanceKm: Double = 0.0,
    val historicalAvgSpeedKmh: Double? = null
) {
    val isReliable: Boolean
        get() = weightedWhPerKm != null &&
            sampleTripCount >= NavigationEnergyPredictorConstants.RELIABLE_HISTORY_MIN_TRIPS &&
            sampleDistanceKm >= NavigationEnergyPredictorConstants.RELIABLE_HISTORY_MIN_DISTANCE_KM &&
            (scope == NavigationEnergyBaselineScope.EXACT_UUID || scope == NavigationEnergyBaselineScope.SAME_LABEL)

    val isWeak: Boolean
        get() = weightedWhPerKm != null &&
            !isReliable &&
            sampleTripCount >= 1 &&
            sampleDistanceKm >= NavigationEnergyPredictorConstants.WEAK_HISTORY_MIN_DISTANCE_KM
}

data class NavigationRouteEnergyTarget(
    val isNavigating: Boolean,
    val isArrived: Boolean = false,
    val isRerouting: Boolean = false,
    val isDemoRoute: Boolean = false,
    val remainingDistanceMeters: Double,
    val remainingDurationSeconds: Double? = null,
    val routeTotalDistanceMeters: Double? = null,
    /** Locked initial route total distance from the original departure origin to destination (preserved across reroutes). */
    val initialRouteTotalDistanceMeters: Double? = null,
    /** True once a reroute has occurred during the current navigation session. */
    val hasRerouted: Boolean = false,
    val trafficLightsCount: Int? = null,
    val travelMode: NavigationTravelMode = NavigationTravelMode.ELECTROBIKE,
    val usedLongDistanceFallback: Boolean = false
)

// MARK: - Output Model

data class NavigationEnergyPrediction(
    val isAvailable: Boolean,
    val isArrived: Boolean,
    val unavailableReason: NavigationEnergyUnavailableReason?,
    val confidence: NavigationEnergyConfidence?,
    val batterySource: NavigationEnergyBatterySource?,
    val baselineScope: NavigationEnergyBaselineScope,

    val currentSocPercent: Double?,
    val currentRemainingWh: Double?,
    val packTotalWh: Double?,

    val effectiveWhPerKm: Double?,
    val liveBlendWeight: Double,
    val routeAdjustmentFactor: Double,
    val remainingDistanceKm: Double,

    val estimatedConsumptionWh: Double?,
    val arrivalSocPercent: Double?,
    val arrivalSocLowPercent: Double?,
    val arrivalSocHighPercent: Double?,
    val arrivalRemainingWh: Double?,
    val canReachDestination: Boolean,
    val shortfallWh: Double?,
    val shortfallKm: Double?,

    val roundTripDistanceKm: Double,
    val roundTripEstimatedConsumptionWh: Double?,
    val roundTripArrivalSocPercent: Double?,
    val roundTripArrivalRemainingWh: Double?,
    val canCompleteRoundTrip: Boolean,
    val roundTripEstimatedByDoubleRemaining: Boolean,
    val roundTripMode: NavigationRoundTripMode,
    val roundTripNotice: String?,

    val notices: List<String>
)

// MARK: - Predictor Engine

object NavigationEnergyPredictor {

    data class ResolvedBatteryEnergy(
        val source: NavigationEnergyBatterySource,
        val currentSoc: Double,
        val remainingWh: Double,
        val packWh: Double
    )

    /**
     * Builds a historical energy baseline from local recorded trips, strictly isolating by battery identity first.
     */
    fun buildHistoricalBaseline(
        trips: List<RideAnalyticsTrip>,
        metadataByTripId: Map<String, RideTripSidecarMetadata> = emptyMap(),
        activeDeviceUUID: String? = null,
        activeBatteryLabel: String? = null,
        referenceTimestamp: Double = System.currentTimeMillis() / 1000.0,
        allowCrossBatteryFallback: Boolean = true
    ): HistoricalEnergyBaseline {
        val cutoffTs = referenceTimestamp - NavigationEnergyPredictorConstants.HISTORY_LOOKBACK_SEC
        val normUUID = if (RideAnalyticsDeviceId.isValidStableDeviceUUID(activeDeviceUUID)) {
            activeDeviceUUID?.trim()?.uppercase(Locale.US)
        } else {
            null
        }
        val normLabel = RideBatterySnapshotResolver.normalizedLabel(activeBatteryLabel)

        data class EligibleTrip(
            val trip: RideAnalyticsTrip,
            val distKm: Double,
            val netWh: Double,
            val whPerKm: Double,
            val durationSec: Double,
            val meta: RideTripSidecarMetadata?
        )

        val eligible = trips.mapNotNull { trip ->
            val s = trip.summary
            if (s.startedAt < cutoffTs ||
                s.startedAt > referenceTimestamp + 3600.0 ||
                !s.distanceKm.isFinite() ||
                s.distanceKm < NavigationEnergyPredictorConstants.WEAK_HISTORY_MIN_DISTANCE_KM ||
                !s.consumedWh.isFinite() ||
                s.consumedWh <= 0.01
            ) {
                return@mapNotNull null
            }
            val regen = if (s.regenWh.isFinite() && s.regenWh > 0.0) s.regenWh else 0.0
            val netWh = s.consumedWh - regen
            if (netWh <= 0.01) return@mapNotNull null
            val rate = netWh / s.distanceKm
            if (!rate.isFinite() ||
                rate < NavigationEnergyPredictorConstants.MIN_REASONABLE_WH_PER_KM ||
                rate > NavigationEnergyPredictorConstants.MAX_REASONABLE_WH_PER_KM
            ) {
                return@mapNotNull null
            }
            val dur = if (s.durationSec.isFinite() && s.durationSec > 0.0) s.durationSec else 0.0
            EligibleTrip(trip, s.distanceKm, netWh, rate, dur, metadataByTripId[trip.id])
        }.sortedByDescending { it.trip.summary.startedAt }

        fun aggregate(subset: List<EligibleTrip>, scope: NavigationEnergyBaselineScope): HistoricalEnergyBaseline {
            val capped = subset.take(NavigationEnergyPredictorConstants.HISTORY_MAX_TRIPS)
            if (capped.isEmpty()) return HistoricalEnergyBaseline()
            val totalDist = capped.sumOf { it.distKm }
            val totalNet = capped.sumOf { it.netWh }
            val totalDur = capped.sumOf { it.durationSec }
            if (totalDist <= 0.0 || totalNet <= 0.0) return HistoricalEnergyBaseline()
            val weighted = clamp(
                totalNet / totalDist,
                NavigationEnergyPredictorConstants.MIN_REASONABLE_WH_PER_KM,
                NavigationEnergyPredictorConstants.MAX_REASONABLE_WH_PER_KM
            )
            val rates = capped.map { it.whPerKm }.sorted()
            val p25 = rates[rates.size / 4]
            val p75 = rates[min(rates.size - 1, (rates.size * 3) / 4)]
            val avgSpd = if (totalDur > 60.0) totalDist / (totalDur / 3600.0) else null
            return HistoricalEnergyBaseline(
                scope = scope,
                weightedWhPerKm = weighted,
                p25WhPerKm = p25,
                p75WhPerKm = p75,
                sampleTripCount = capped.size,
                sampleDistanceKm = totalDist,
                historicalAvgSpeedKmh = avgSpd
            )
        }

        // 1. Exact stable BMS UUID match
        if (normUUID != null) {
            val uuidMatched = eligible.filter {
                RideBatterySnapshotResolver.normalizedUUID(it.meta?.batteryDeviceUUID) == normUUID
            }
            if (uuidMatched.isNotEmpty()) {
                val candidate = aggregate(uuidMatched, NavigationEnergyBaselineScope.EXACT_UUID)
                if (candidate.isReliable || !allowCrossBatteryFallback) {
                    return candidate
                }
                if (normLabel != null) {
                    val labelMatched = eligible.filter {
                        RideBatterySnapshotResolver.normalizedLabel(it.meta?.batterySnapshotLabel) == normLabel
                    }
                    val labelCandidate = aggregate(labelMatched, NavigationEnergyBaselineScope.SAME_LABEL)
                    if (labelCandidate.isReliable) {
                        return labelCandidate
                    }
                }
                return candidate
            }
        }

        // 2. Same battery label match
        if (normLabel != null) {
            val labelMatched = eligible.filter {
                RideBatterySnapshotResolver.normalizedLabel(it.meta?.batterySnapshotLabel) == normLabel
            }
            if (labelMatched.isNotEmpty()) {
                return aggregate(labelMatched, NavigationEnergyBaselineScope.SAME_LABEL)
            }
        }

        // 3. Fallback across all trips when permitted
        if (allowCrossBatteryFallback && eligible.isNotEmpty()) {
            return aggregate(eligible, NavigationEnergyBaselineScope.ALL_TRIPS_FALLBACK)
        }

        return HistoricalEnergyBaseline()
    }

    /**
     * Computes arrival SOC, consumption Wh, round-trip SOC, confidence band, and explicit unavailability reasons.
     */
    fun predict(
        battery: LiveBatteryEnergyInput,
        liveEnergy: LiveEnergyConsumptionInput,
        baseline: HistoricalEnergyBaseline,
        target: NavigationRouteEnergyTarget
    ): NavigationEnergyPrediction {
        if (battery.isDemoOrPreview || target.isDemoRoute) {
            return unavailable(NavigationEnergyUnavailableReason.DEMO_MODE, baseline.scope, target)
        }

        if (!target.remainingDistanceMeters.isFinite() || target.remainingDistanceMeters < 0.0) {
            return unavailable(NavigationEnergyUnavailableReason.INVALID_ROUTE_DISTANCE, baseline.scope, target)
        }

        val remKm = target.remainingDistanceMeters / 1000.0
        val totalKm = target.routeTotalDistanceMeters
            ?.takeIf { it.isFinite() && it > 0.0 }
            ?.let { it / 1000.0 }

        // Step 1: Resolve live battery remaining Wh & pack Wh
        val resolvedBat = resolveBatteryEnergy(battery)
        if (resolvedBat == null) {
            val reason = if (isContradictoryBMSSocAndAh(battery)) {
                NavigationEnergyUnavailableReason.NO_BATTERY_TELEMETRY
            } else if (hasAnyLiveSocOrAh(battery)) {
                NavigationEnergyUnavailableReason.MISSING_BATTERY_CAPACITY
            } else {
                NavigationEnergyUnavailableReason.NO_BATTERY_TELEMETRY
            }
            return unavailable(reason, baseline.scope, target)
        }

        // Handle already arrived state directly using real-time SOC
        if (target.isArrived || (target.isNavigating && target.remainingDistanceMeters < NavigationEnergyPredictorConstants.ARRIVAL_DISTANCE_THRESHOLD_METERS)) {
            return NavigationEnergyPrediction(
                isAvailable = true,
                isArrived = true,
                unavailableReason = null,
                confidence = NavigationEnergyConfidence.HIGH,
                batterySource = resolvedBat.source,
                baselineScope = baseline.scope,
                currentSocPercent = resolvedBat.currentSoc,
                currentRemainingWh = resolvedBat.remainingWh,
                packTotalWh = resolvedBat.packWh,
                effectiveWhPerKm = null,
                liveBlendWeight = 0.0,
                routeAdjustmentFactor = 1.0,
                remainingDistanceKm = 0.0,
                estimatedConsumptionWh = 0.0,
                arrivalSocPercent = resolvedBat.currentSoc,
                arrivalSocLowPercent = resolvedBat.currentSoc,
                arrivalSocHighPercent = resolvedBat.currentSoc,
                arrivalRemainingWh = resolvedBat.remainingWh,
                canReachDestination = true,
                shortfallWh = null,
                shortfallKm = null,
                roundTripDistanceKm = totalKm ?: 0.0,
                roundTripEstimatedConsumptionWh = null,
                roundTripArrivalSocPercent = null,
                roundTripArrivalRemainingWh = null,
                canCompleteRoundTrip = true,
                roundTripEstimatedByDoubleRemaining = false,
                roundTripMode = NavigationRoundTripMode.UNAVAILABLE,
                roundTripNotice = null,
                notices = listOf("已到达目的地")
            )
        }

        if (remKm < 0.01) {
            return unavailable(NavigationEnergyUnavailableReason.INVALID_ROUTE_DISTANCE, baseline.scope, target)
        }

        // Step 2: Fuse live recent energy with historical baseline
        val notices = mutableListOf<String>()
        val validLiveWhPerKm = liveEnergy.rollingWhPerKm?.takeIf { r ->
            r.isFinite() &&
                r >= NavigationEnergyPredictorConstants.MIN_REASONABLE_WH_PER_KM &&
                r <= NavigationEnergyPredictorConstants.MAX_REASONABLE_WH_PER_KM &&
                liveEnergy.rollingWindowKm >= NavigationEnergyPredictorConstants.MIN_LIVE_WINDOW_KM_FOR_BLEND
        }

        val isDownhillRegenSegment = validLiveWhPerKm == null &&
            liveEnergy.rollingWindowKm >= NavigationEnergyPredictorConstants.MIN_LIVE_WINDOW_KM_FOR_BLEND &&
            liveEnergy.sessionRegenWh > 0.01

        val histWh = baseline.weightedWhPerKm
        val hasHist = histWh != null
        val maxLiveWeight = if (baseline.scope == NavigationEnergyBaselineScope.ALL_TRIPS_FALLBACK) {
            NavigationEnergyPredictorConstants.MAX_LIVE_BLEND_WEIGHT_WITH_FALLBACK_HISTORY
        } else {
            NavigationEnergyPredictorConstants.MAX_LIVE_BLEND_WEIGHT_WITH_EXACT_HISTORY
        }

        val liveWeight: Double
        val baseWhPerKm: Double
        if (histWh != null) {
            if (validLiveWhPerKm != null) {
                val progress = clamp(
                    (liveEnergy.rollingWindowKm - NavigationEnergyPredictorConstants.MIN_LIVE_WINDOW_KM_FOR_BLEND) /
                        (NavigationEnergyPredictorConstants.LIVE_BLEND_SATURATION_KM - NavigationEnergyPredictorConstants.MIN_LIVE_WINDOW_KM_FOR_BLEND),
                    0.0,
                    1.0
                )
                liveWeight = progress * maxLiveWeight
                baseWhPerKm = clamp(
                    liveWeight * validLiveWhPerKm + (1.0 - liveWeight) * histWh,
                    NavigationEnergyPredictorConstants.MIN_REASONABLE_WH_PER_KM,
                    NavigationEnergyPredictorConstants.MAX_REASONABLE_WH_PER_KM
                )
            } else {
                liveWeight = 0.0
                baseWhPerKm = clamp(
                    histWh,
                    NavigationEnergyPredictorConstants.MIN_REASONABLE_WH_PER_KM,
                    NavigationEnergyPredictorConstants.MAX_REASONABLE_WH_PER_KM
                )
                if (isDownhillRegenSegment) {
                    notices.add("当前处于下坡回充段，暂按历史基线保守估算")
                }
            }
        } else if (validLiveWhPerKm != null &&
            liveEnergy.rollingWindowKm >= NavigationEnergyPredictorConstants.MIN_LIVE_WINDOW_KM_WITHOUT_HISTORY
        ) {
            liveWeight = 1.0
            baseWhPerKm = clamp(
                validLiveWhPerKm,
                NavigationEnergyPredictorConstants.MIN_REASONABLE_WH_PER_KM,
                NavigationEnergyPredictorConstants.MAX_REASONABLE_WH_PER_KM
            )
            notices.add("暂无历史基线，当前仅基于本趟实测能耗估算")
        } else {
            return unavailable(NavigationEnergyUnavailableReason.INSUFFICIENT_ENERGY_DATA, baseline.scope, target)
        }

        // Step 3: Lightweight route adjustment strictly from real Amap route fields
        val routeFactor = computeRouteAdjustmentFactor(
            target = target,
            remainingKm = remKm,
            totalKm = totalKm,
            historicalAvgSpeedKmh = baseline.historicalAvgSpeedKmh,
            liveWeight = liveWeight
        )
        val effectiveWh = clamp(
            baseWhPerKm * routeFactor,
            NavigationEnergyPredictorConstants.MIN_REASONABLE_WH_PER_KM,
            NavigationEnergyPredictorConstants.MAX_REASONABLE_WH_PER_KM
        )

        // Step 4: Confidence classification
        val confidence = when {
            resolvedBat.source != NavigationEnergyBatterySource.VEHICLE_BLE_SOC &&
                baseline.isReliable &&
                liveWeight >= 0.30 -> NavigationEnergyConfidence.HIGH
            resolvedBat.source != NavigationEnergyBatterySource.VEHICLE_BLE_SOC &&
                baseline.isReliable -> {
                notices.add("按同电池历史能耗估算，行驶后将自动修正")
                NavigationEnergyConfidence.MEDIUM
            }
            !hasHist && liveWeight >= 1.0 &&
                resolvedBat.source != NavigationEnergyBatterySource.VEHICLE_BLE_SOC -> NavigationEnergyConfidence.MEDIUM
            resolvedBat.source == NavigationEnergyBatterySource.VEHICLE_BLE_SOC &&
                (baseline.isReliable || liveWeight >= 0.5) -> {
                notices.add("当前使用原车 BLE 电量，连接彦阳 BMS 可提升精度")
                NavigationEnergyConfidence.MEDIUM
            }
            else -> {
                when {
                    baseline.scope == NavigationEnergyBaselineScope.ALL_TRIPS_FALLBACK ->
                        notices.add("当前电池还没有行程记录，暂用其他电池的历史能耗估算")
                    baseline.isWeak ->
                        notices.add("历史里程较短，预计到达电量的误差可能较大")
                    else ->
                        notices.add("可用行程较少，预计电量可能波动较大")
                }
                NavigationEnergyConfidence.LOW
            }
        }
        notices.add("未计入未知坡度与逆风影响")

        // Step 5: One-way arrival & uncertainty band
        val oneWayConsumeWh = remKm * effectiveWh
        val arrivalWh = resolvedBat.remainingWh - oneWayConsumeWh
        val rawArrivalSoc = (arrivalWh / resolvedBat.packWh) * 100.0
        val arrivalSoc = min(resolvedBat.currentSoc, max(-99.0, rawArrivalSoc))
        val canReach = arrivalWh >= 0.0
        val shortfallWh = if (canReach) null else abs(arrivalWh)
        val shortfallKm = shortfallWh?.let { it / effectiveWh }

        val histHalfSpread = run {
            val p25 = baseline.p25WhPerKm
            val p75 = baseline.p75WhPerKm
            val w = baseline.weightedWhPerKm
            if (p25 != null && p75 != null && w != null && w > 0.1 && p75 >= p25) {
                clamp((p75 - p25) / (2.0 * w), 0.06, 0.25)
            } else {
                0.12
            }
        }
        val halfBandRatio = when (confidence) {
            NavigationEnergyConfidence.HIGH -> max(0.06, histHalfSpread * (1.0 - 0.4 * liveWeight))
            NavigationEnergyConfidence.MEDIUM -> max(0.12, histHalfSpread)
            NavigationEnergyConfidence.LOW -> 0.20
        }

        val highConsumeWh = remKm * effectiveWh * (1.0 + halfBandRatio)
        val lowConsumeWh = remKm * effectiveWh * max(0.5, 1.0 - halfBandRatio)
        val arrivalSocLow = min(resolvedBat.currentSoc, max(-99.0, ((resolvedBat.remainingWh - highConsumeWh) / resolvedBat.packWh) * 100.0))
        val arrivalSocHigh = min(resolvedBat.currentSoc, max(-99.0, ((resolvedBat.remainingWh - lowConsumeWh) / resolvedBat.packWh) * 100.0))

        // Step 6: Round-trip estimate (NAV-04 / NAV-10)
        val lockedInitialKm = target.initialRouteTotalDistanceMeters
            ?.takeIf { it.isFinite() && it > 0.0 }
            ?.let { it / 1000.0 }
        val didReroute = target.hasRerouted

        val roundTripMode: NavigationRoundTripMode
        val roundTripKm: Double
        val rtConsumeWh: Double?
        val rtArrivalWh: Double?
        val rtArrivalSoc: Double?
        val canCompleteRT: Boolean
        val estimatedByDoubleRemaining = false
        val roundTripNotice: String?

        if (!target.isNavigating) {
            roundTripMode = NavigationRoundTripMode.EXACT_INITIAL_ROUTE
            roundTripKm = 2.0 * remKm
            val cWh = roundTripKm * effectiveWh
            val aWh = resolvedBat.remainingWh - cWh
            rtConsumeWh = cWh
            rtArrivalWh = aWh
            rtArrivalSoc = min(resolvedBat.currentSoc, max(-99.0, (aWh / resolvedBat.packWh) * 100.0))
            canCompleteRT = aWh >= 0.0
            roundTripNotice = null
        } else if (didReroute) {
            if (lockedInitialKm != null) {
                roundTripMode = NavigationRoundTripMode.REROUTED_ORIGINAL_BASELINE_ESTIMATE
                roundTripKm = remKm + lockedInitialKm
                val cWh = roundTripKm * effectiveWh
                val aWh = resolvedBat.remainingWh - cWh
                rtConsumeWh = cWh
                rtArrivalWh = aWh
                rtArrivalSoc = min(resolvedBat.currentSoc, max(-99.0, (aWh / resolvedBat.packWh) * 100.0))
                canCompleteRT = aWh >= 0.0
                roundTripNotice = "已重新规划去程，返程电量仍按原出发路线估算"
                notices.add(roundTripNotice)
            } else {
                roundTripMode = NavigationRoundTripMode.UNAVAILABLE_AFTER_REROUTE
                roundTripKm = 0.0
                rtConsumeWh = null
                rtArrivalWh = null
                rtArrivalSoc = null
                canCompleteRT = false
                roundTripNotice = "偏航重算后缺少原始出发路线基准，暂不提供往返电量预测"
                notices.add(roundTripNotice)
            }
        } else {
            val baseKm = lockedInitialKm ?: totalKm
            if (baseKm != null && baseKm >= remKm) {
                roundTripMode = NavigationRoundTripMode.EXACT_INITIAL_ROUTE
                roundTripKm = remKm + baseKm
                val cWh = roundTripKm * effectiveWh
                val aWh = resolvedBat.remainingWh - cWh
                rtConsumeWh = cWh
                rtArrivalWh = aWh
                rtArrivalSoc = min(resolvedBat.currentSoc, max(-99.0, (aWh / resolvedBat.packWh) * 100.0))
                canCompleteRT = aWh >= 0.0
                roundTripNotice = null
            } else {
                roundTripMode = NavigationRoundTripMode.UNAVAILABLE
                roundTripKm = 0.0
                rtConsumeWh = null
                rtArrivalWh = null
                rtArrivalSoc = null
                canCompleteRT = false
                roundTripNotice = "缺少完整路线总里程基准，暂不提供往返电量预测"
            }
        }

        return NavigationEnergyPrediction(
            isAvailable = true,
            isArrived = false,
            unavailableReason = null,
            confidence = confidence,
            batterySource = resolvedBat.source,
            baselineScope = baseline.scope,
            currentSocPercent = resolvedBat.currentSoc,
            currentRemainingWh = resolvedBat.remainingWh,
            packTotalWh = resolvedBat.packWh,
            effectiveWhPerKm = effectiveWh,
            liveBlendWeight = liveWeight,
            routeAdjustmentFactor = routeFactor,
            remainingDistanceKm = remKm,
            estimatedConsumptionWh = oneWayConsumeWh,
            arrivalSocPercent = arrivalSoc,
            arrivalSocLowPercent = arrivalSocLow,
            arrivalSocHighPercent = arrivalSocHigh,
            arrivalRemainingWh = arrivalWh,
            canReachDestination = canReach,
            shortfallWh = shortfallWh,
            shortfallKm = shortfallKm,
            roundTripDistanceKm = roundTripKm,
            roundTripEstimatedConsumptionWh = rtConsumeWh,
            roundTripArrivalSocPercent = rtArrivalSoc,
            roundTripArrivalRemainingWh = rtArrivalWh,
            canCompleteRoundTrip = canCompleteRT,
            roundTripEstimatedByDoubleRemaining = estimatedByDoubleRemaining,
            roundTripMode = roundTripMode,
            roundTripNotice = roundTripNotice,
            notices = notices
        )
    }

    // MARK: - Shared Effective Battery Source Resolution (NAV-09)

    fun resolveEffectiveBatteryEnergy(b: LiveBatteryEnergyInput): ResolvedBatteryEnergy? =
        resolveBatteryEnergy(b)

    fun resolvedBatterySourceCacheKey(b: LiveBatteryEnergyInput): String {
        if (b.isDemoOrPreview) return "unavailable|${b.activeDeviceUUID ?: "none"}"
        val resolved = resolveBatteryEnergy(b) ?: return "unavailable|${b.activeDeviceUUID ?: "none"}"
        return "${resolved.source.rawValue}|${b.activeDeviceUUID ?: "none"}|${resolved.packWh.roundToLong()}"
    }

    // MARK: - Private Helpers

    private fun hasAnyLiveSocOrAh(b: LiveBatteryEnergyInput): Boolean {
        if (b.bmsConnected && b.bmsIsFresh) {
            val rem = b.bmsRemainingAh
            if (rem != null && rem.isFinite() && rem >= 0.0) return true
            val soc = b.bmsSocPercent
            if (soc != null && soc in 0..100) return true
        }
        val vSoc = b.vehicleSocPercent
        if (b.vehicleBleConnected && vSoc != null && vSoc in 0..100) {
            return true
        }
        return false
    }

    private fun isContradictoryBMSSocAndAh(b: LiveBatteryEnergyInput): Boolean {
        if (!b.bmsConnected || !b.bmsIsFresh) return false
        val remAh = b.bmsRemainingAh ?: return false
        val bmsSoc = b.bmsSocPercent ?: return false
        if (!remAh.isFinite() || remAh < 0.0 || bmsSoc !in 0..100) return false
        if (bmsSoc == 0 && remAh > 1e-6) return true
        val designAh = b.bmsDesignAh ?: return false
        if (!designAh.isFinite() || designAh <= 1.0) return false
        if (remAh == 0.0 && bmsSoc > 5) return true
        val ahSoc = (remAh / designAh) * 100.0
        return abs(ahSoc - bmsSoc.toDouble()) > 25.0
    }

    private fun resolveBatteryEnergy(b: LiveBatteryEnergyInput): ResolvedBatteryEnergy? {
        if (isContradictoryBMSSocAndAh(b)) {
            return null
        }

        // NAV-13: Fresh valid BMS SOC == 0% MUST be handled conservatively BEFORE nominalV lookup
        // and BEFORE remainingAh priority, and MUST NEVER fall back to optimistic vehicle BLE SOC.
        if (b.bmsConnected && b.bmsIsFresh && b.bmsSocPercent == 0) {
            val remAh = b.bmsRemainingAh
            if (remAh != null && remAh.isFinite() && remAh > 1e-6) {
                return null
            }
            val bmsConfirmedWh = b.bmsConfirmedProfilePackWh
                ?: if (b.vehicleConfirmedProfilePackWh == null) b.confirmedProfilePackWh else null
            val nominalV = b.bmsNominalVoltageV
            val designAh = b.bmsDesignAh
            if (nominalV != null && nominalV.isFinite() && nominalV in 24.0..120.0 &&
                designAh != null && designAh.isFinite() && designAh > 1.0
            ) {
                val packWh = designAh * nominalV
                return ResolvedBatteryEnergy(
                    source = if (remAh == 0.0) NavigationEnergyBatterySource.YANYANG_BMS_AH else NavigationEnergyBatterySource.YANYANG_BMS_SOC,
                    currentSoc = 0.0,
                    remainingWh = 0.0,
                    packWh = packWh
                )
            }
            if (bmsConfirmedWh != null && bmsConfirmedWh.isFinite() && bmsConfirmedWh >= 100.0) {
                return ResolvedBatteryEnergy(
                    source = NavigationEnergyBatterySource.YANYANG_BMS_SOC,
                    currentSoc = 0.0,
                    remainingWh = 0.0,
                    packWh = bmsConfirmedWh
                )
            }
            return null
        }

        // Priority 1: Fresh Yanyang BMS remainingAh + designAh + nominalV
        val nominalV = b.bmsNominalVoltageV
        if (b.bmsConnected && b.bmsIsFresh &&
            nominalV != null && nominalV.isFinite() && nominalV in 24.0..120.0
        ) {
            val remAh = b.bmsRemainingAh
            val designAh = b.bmsDesignAh
            if (remAh != null && remAh.isFinite() && remAh >= 0.0 &&
                designAh != null && designAh.isFinite() && designAh > 1.0
            ) {
                val packWh = designAh * nominalV
                val remWh = min(packWh, remAh * nominalV)
                val bmsSoc = b.bmsSocPercent
                val soc = if (bmsSoc != null && bmsSoc in 0..100) {
                    bmsSoc.toDouble()
                } else {
                    clamp((remAh / designAh) * 100.0, 0.0, 100.0)
                }
                return ResolvedBatteryEnergy(
                    source = NavigationEnergyBatterySource.YANYANG_BMS_AH,
                    currentSoc = soc,
                    remainingWh = remWh,
                    packWh = packWh
                )
            }

            // Priority 2: Fresh Yanyang BMS SOC + (designAh * nominalV OR BMS-channel user-confirmed packWh)
            val bmsSoc = b.bmsSocPercent
            if (bmsSoc != null && bmsSoc in 0..100) {
                val bmsConfirmedWh = b.bmsConfirmedProfilePackWh
                    ?: if (b.vehicleConfirmedProfilePackWh == null) b.confirmedProfilePackWh else null
                val packWh = when {
                    designAh != null && designAh.isFinite() && designAh > 1.0 -> designAh * nominalV
                    bmsConfirmedWh != null && bmsConfirmedWh.isFinite() && bmsConfirmedWh >= 100.0 -> bmsConfirmedWh
                    else -> null
                }
                if (packWh != null) {
                    val soc = bmsSoc.toDouble()
                    return ResolvedBatteryEnergy(
                        source = NavigationEnergyBatterySource.YANYANG_BMS_SOC,
                        currentSoc = soc,
                        remainingWh = (soc / 100.0) * packWh,
                        packWh = packWh
                    )
                }
                if (bmsSoc == 0) {
                    return null
                }
            }
        }

        // Priority 3: Vehicle BLE SOC + vehicle-BLE-channel user-confirmed packWh (strictly no BMS or global fallback)
        val vehicleConfirmedWh = b.vehicleConfirmedProfilePackWh
            ?: if (b.bmsConfirmedProfilePackWh == null) b.confirmedProfilePackWh else null
        val vSoc = b.vehicleSocPercent
        if (b.vehicleBleConnected &&
            vSoc != null && vSoc in 0..100 &&
            vehicleConfirmedWh != null && vehicleConfirmedWh.isFinite() && vehicleConfirmedWh >= 100.0
        ) {
            val soc = vSoc.toDouble()
            return ResolvedBatteryEnergy(
                source = NavigationEnergyBatterySource.VEHICLE_BLE_SOC,
                currentSoc = soc,
                remainingWh = (soc / 100.0) * vehicleConfirmedWh,
                packWh = vehicleConfirmedWh
            )
        }

        return null
    }

    private fun computeRouteAdjustmentFactor(
        target: NavigationRouteEnergyTarget,
        remainingKm: Double,
        totalKm: Double?,
        historicalAvgSpeedKmh: Double?,
        liveWeight: Double
    ): Double {
        val routeWeight = max(0.0, 1.0 - liveWeight)
        if (routeWeight <= 0.01) return 1.0

        var kLight = 1.0
        val lights = target.trafficLightsCount
        if (lights != null && lights > 0) {
            val refKm = max(0.5, totalKm ?: remainingKm)
            val density = lights.toDouble() / refKm
            if (density > NavigationEnergyPredictorConstants.HIGH_TRAFFIC_LIGHT_DENSITY_PER_KM) {
                val extra = min(0.08, (density - NavigationEnergyPredictorConstants.HIGH_TRAFFIC_LIGHT_DENSITY_PER_KM) * 0.03)
                kLight = 1.0 + extra * routeWeight
            }
        }

        var kSpeed = 1.0
        val durSec = target.remainingDurationSeconds
        if (durSec != null && durSec.isFinite() && durSec >= 60.0 &&
            historicalAvgSpeedKmh != null && historicalAvgSpeedKmh.isFinite() && historicalAvgSpeedKmh >= 5.0
        ) {
            val routeSpd = clamp(remainingKm / (durSec / 3600.0), 5.0, 80.0)
            val delta = routeSpd - historicalAvgSpeedKmh
            if (delta > NavigationEnergyPredictorConstants.HIGH_SPEED_DELTA_THRESHOLD_KMH) {
                val extra = min(0.12, (delta - NavigationEnergyPredictorConstants.HIGH_SPEED_DELTA_THRESHOLD_KMH) * 0.008)
                kSpeed = 1.0 + extra * routeWeight
            }
        }

        return clamp(
            kLight * kSpeed,
            NavigationEnergyPredictorConstants.ROUTE_FACTOR_MIN,
            NavigationEnergyPredictorConstants.ROUTE_FACTOR_MAX
        )
    }

    private fun unavailable(
        reason: NavigationEnergyUnavailableReason,
        baselineScope: NavigationEnergyBaselineScope,
        target: NavigationRouteEnergyTarget
    ): NavigationEnergyPrediction {
        val remKm = if (target.remainingDistanceMeters.isFinite()) max(0.0, target.remainingDistanceMeters / 1000.0) else 0.0
        return NavigationEnergyPrediction(
            isAvailable = false,
            isArrived = false,
            unavailableReason = reason,
            confidence = null,
            batterySource = null,
            baselineScope = baselineScope,
            currentSocPercent = null,
            currentRemainingWh = null,
            packTotalWh = null,
            effectiveWhPerKm = null,
            liveBlendWeight = 0.0,
            routeAdjustmentFactor = 1.0,
            remainingDistanceKm = remKm,
            estimatedConsumptionWh = null,
            arrivalSocPercent = null,
            arrivalSocLowPercent = null,
            arrivalSocHighPercent = null,
            arrivalRemainingWh = null,
            canReachDestination = false,
            shortfallWh = null,
            shortfallKm = null,
            roundTripDistanceKm = 0.0,
            roundTripEstimatedConsumptionWh = null,
            roundTripArrivalSocPercent = null,
            roundTripArrivalRemainingWh = null,
            canCompleteRoundTrip = false,
            roundTripEstimatedByDoubleRemaining = false,
            roundTripMode = NavigationRoundTripMode.UNAVAILABLE,
            roundTripNotice = null,
            notices = listOf(reason.userMessage)
        )
    }

    private fun clamp(value: Double, minVal: Double, maxVal: Double): Double =
        min(maxVal, max(minVal, value))
}

// MARK: - Navigation Prediction Smoother (Throttle + Hysteresis + Reroute Reset)

class NavigationEnergyPredictionSmoother {
    private var lastRouteKey: String? = null
    private var lastUpdateUptimeSec: Double? = null
    private var lastRemainingMeters: Double? = null
    private var lastPrediction: NavigationEnergyPrediction? = null
    private var lastLoggedStateKey: String? = null

    fun reset() {
        lastRouteKey = null
        lastUpdateUptimeSec = null
        lastRemainingMeters = null
        lastPrediction = null
    }

    fun update(
        routeKey: String,
        uptimeSec: Double,
        battery: LiveBatteryEnergyInput,
        liveEnergy: LiveEnergyConsumptionInput,
        baseline: HistoricalEnergyBaseline,
        target: NavigationRouteEnergyTarget
    ): NavigationEnergyPrediction {
        if (target.isRerouting || target.isArrived || routeKey != lastRouteKey) {
            reset()
        }

        val cached = lastPrediction
        val prevUptime = lastUpdateUptimeSec
        val prevRem = lastRemainingMeters
        if (cached != null && prevUptime != null && prevRem != null &&
            !target.isRerouting && !target.isArrived
        ) {
            val dt = uptimeSec - prevUptime
            val distDelta = abs(prevRem - target.remainingDistanceMeters)
            if (dt >= 0.0 && dt < NavigationEnergyPredictorConstants.MIN_REFRESH_INTERVAL_SEC &&
                distDelta < NavigationEnergyPredictorConstants.MIN_REFRESH_DISTANCE_DELTA_METERS
            ) {
                return cached
            }
        }

        val fresh = NavigationEnergyPredictor.predict(
            battery = battery,
            liveEnergy = liveEnergy,
            baseline = baseline,
            target = target
        )

        val prevSoc = cached?.arrivalSocPercent
        val nextSoc = fresh.arrivalSocPercent
        val stabilized = if (cached != null &&
            cached.isAvailable &&
            fresh.isAvailable &&
            !fresh.isArrived &&
            prevSoc != null &&
            nextSoc != null &&
            cached.canReachDestination == fresh.canReachDestination &&
            abs(nextSoc - prevSoc) < NavigationEnergyPredictorConstants.SOC_DISPLAY_HYSTERESIS_PERCENT
        ) {
            fresh.copy(arrivalSocPercent = prevSoc)
        } else {
            fresh
        }

        val stateKey = "${stabilized.isAvailable}|${stabilized.unavailableReason?.rawValue ?: "ok"}|${stabilized.batterySource?.rawValue ?: "none"}|${stabilized.canReachDestination}"
        if (stateKey != lastLoggedStateKey && stabilized.unavailableReason != NavigationEnergyUnavailableReason.DEMO_MODE) {
            lastLoggedStateKey = stateKey
            val lvl = if (stabilized.isAvailable) CustomDiagLevel.INFO else CustomDiagLevel.WARN
            CustomDiagnosticLogStore.shared.log(
                level = lvl,
                module = CustomDiagModule.NAV_TILE,
                event = "nav_energy_state_changed",
                message = if (stabilized.isAvailable) "导航到达电量预测可用" else "导航到达电量预测不可用",
                kv = mapOf(
                    "available" to stabilized.isAvailable.toString(),
                    "reason" to (stabilized.unavailableReason?.rawValue ?: "ok"),
                    "source" to (stabilized.batterySource?.rawValue ?: "none"),
                    "canReach" to stabilized.canReachDestination.toString()
                )
            )
        }

        lastRouteKey = routeKey
        lastUpdateUptimeSec = uptimeSec
        lastRemainingMeters = target.remainingDistanceMeters
        lastPrediction = stabilized
        return stabilized
    }
}
