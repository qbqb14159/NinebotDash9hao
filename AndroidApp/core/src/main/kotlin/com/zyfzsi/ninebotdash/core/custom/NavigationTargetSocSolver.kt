// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.core.custom

import java.util.Locale
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

// MARK: - Target Arrival SOC Reverse Solver Models (1:1 parity with iOS NavigationTargetSocSolver.swift)

enum class NavigationTargetSocStatus(val rawValue: String, val displayLabel: String) {
    NORMAL("normal", "余量充足"),
    NEAR_BUDGET("near_budget", "接近预算"),
    OVER_BUDGET("over_budget", "超预算"),
    UNREACHABLE("unreachable", "当前无法达成"),
    INSUFFICIENT_DATA("insufficient_data", "样本不足")
}

data class NavigationTargetSocConfig(
    val minTargetSocPercent: Double = 5.0,
    val maxTargetSocPercent: Double = 90.0,
    val minReasonableWhPerKm: Double = NavigationEnergyPredictorConstants.MIN_REASONABLE_WH_PER_KM,
    val nearBudgetUsageRatio: Double = 0.90,
    val nearBudgetSocMarginPercent: Double = 3.0,
    val arrivalDistanceThresholdMeters: Double = NavigationEnergyPredictorConstants.ARRIVAL_DISTANCE_THRESHOLD_METERS,
    val minRefreshIntervalSec: Double = NavigationEnergyPredictorConstants.MIN_REFRESH_INTERVAL_SEC,
    val minRefreshDistanceDeltaMeters: Double = NavigationEnergyPredictorConstants.MIN_REFRESH_DISTANCE_DELTA_METERS,
    val statusHysteresisSocPercent: Double = 1.5,
    val requiredConsecutiveStateChecks: Int = 2
) {
    companion object {
        val DEFAULT = NavigationTargetSocConfig()
    }
}

data class NavigationTargetSocEvaluation(
    val status: NavigationTargetSocStatus,
    val targetArrivalSocPercent: Double,
    val currentSocPercent: Double?,
    val predictedArrivalSocPercent: Double?,
    val remainingDistanceKm: Double,
    val availableRideWh: Double?,
    val targetReserveWh: Double?,
    val allowedWhPerKm: Double?,
    val recentActualWhPerKm: Double?,
    val budgetDeltaWhPerKm: Double?,
    val suggestedEcoSpeedRange: EcoSpeedRangeRecommendation?,
    val maxReachableDistanceToTargetKm: Double?,
    val batterySource: NavigationEnergyBatterySource?,
    val confidence: NavigationEnergyConfidence?,
    val headline: String,
    val detailMessage: String,
    val compactDashboardHint: String?,
    val notices: List<String>
)

// MARK: - Reverse Solver Engine

object NavigationTargetSocSolver {

    fun solve(
        battery: LiveBatteryEnergyInput,
        liveEnergy: LiveEnergyConsumptionInput,
        baseline: HistoricalEnergyBaseline,
        prediction: NavigationEnergyPrediction?,
        targetArrivalSocPercent: Double,
        remainingDistanceMeters: Double,
        roadSpeedLimitKmh: Double? = null,
        ecoSpeedReport: EcoSpeedAnalyticsReport? = null,
        config: NavigationTargetSocConfig = NavigationTargetSocConfig.DEFAULT
    ): NavigationTargetSocEvaluation {
        val rawTarget = if (targetArrivalSocPercent.isFinite()) targetArrivalSocPercent else 20.0
        val clampedTarget = min(config.maxTargetSocPercent, max(config.minTargetSocPercent, rawTarget))
        val targetInt = clampedTarget.roundToInt()

        if (battery.isDemoOrPreview) {
            return insufficientEvaluation(
                targetSoc = clampedTarget,
                remainingKm = max(0.0, if (remainingDistanceMeters.isFinite()) remainingDistanceMeters / 1000.0 else 0.0),
                headline = "演示模式暂不反推",
                detail = "演示模式下不生成真实目标电量预算",
                notices = listOf("演示模式下不生成真实电量预算")
            )
        }

        if (!remainingDistanceMeters.isFinite() || remainingDistanceMeters < 0.0) {
            return insufficientEvaluation(
                targetSoc = clampedTarget,
                remainingKm = 0.0,
                headline = "路线距离无效",
                detail = "当前剩余里程无效，暂无法计算目标电量预算",
                notices = listOf("当前剩余里程无效")
            )
        }

        val remKm = remainingDistanceMeters / 1000.0

        // Reuse NavigationEnergyPredictor's authoritative battery resolver.
        val resolvedBat = NavigationEnergyPredictor.resolveEffectiveBatteryEnergy(battery)
        if (resolvedBat == null) {
            return insufficientEvaluation(
                targetSoc = clampedTarget,
                remainingKm = remKm,
                headline = "缺少电池电量或容量",
                detail = "请先连接彦阳 BMS 或原车蓝牙并确认电池容量规格",
                notices = listOf("未解析到可用实时电池能量")
            )
        }

        val curSoc = resolvedBat.currentSoc
        val remWh = resolvedBat.remainingWh
        val packWh = resolvedBat.packWh
        val targetReserveWh = packWh * (clampedTarget / 100.0)
        val availableRideWh = remWh - targetReserveWh

        // Already arrived / within arrival threshold
        if ((prediction != null && prediction.isArrived) || remainingDistanceMeters < config.arrivalDistanceThresholdMeters) {
            val met = curSoc + 1e-6 >= clampedTarget
            return NavigationTargetSocEvaluation(
                status = if (met) NavigationTargetSocStatus.NORMAL else NavigationTargetSocStatus.UNREACHABLE,
                targetArrivalSocPercent = clampedTarget,
                currentSocPercent = curSoc,
                predictedArrivalSocPercent = curSoc,
                remainingDistanceKm = 0.0,
                availableRideWh = availableRideWh,
                targetReserveWh = targetReserveWh,
                allowedWhPerKm = null,
                recentActualWhPerKm = prediction?.effectiveWhPerKm,
                budgetDeltaWhPerKm = null,
                suggestedEcoSpeedRange = null,
                maxReachableDistanceToTargetKm = null,
                batterySource = resolvedBat.source,
                confidence = NavigationEnergyConfidence.HIGH,
                headline = if (met) "已到达 · 达成目标 ≥$targetInt%" else "已到达 · 低于目标 $targetInt%",
                detailMessage = "当前剩余电量 ${curSoc.roundToInt()}%（目标 ≥$targetInt%）",
                compactDashboardHint = if (met) "目标$targetInt%已达" else "低于目标$targetInt%",
                notices = listOf("已到达目的地")
            )
        }

        // 1:1 parity with iOS NavigationTargetSocSolver.swift:215:
        // Prefer credible live rolling Wh/km FIRST, then fused prediction effectiveWhPerKm, then historical baseline.
        val effectiveRate: Double? = liveEnergy.rollingWhPerKm?.takeIf {
            it.isFinite() &&
                it >= NavigationEnergyPredictorConstants.MIN_REASONABLE_WH_PER_KM &&
                it <= NavigationEnergyPredictorConstants.MAX_REASONABLE_WH_PER_KM &&
                liveEnergy.rollingWindowKm >= NavigationEnergyPredictorConstants.MIN_LIVE_WINDOW_KM_FOR_BLEND
        }
            ?: prediction?.takeIf { it.isAvailable }?.effectiveWhPerKm?.takeIf { it.isFinite() && it > 0.0 }
            ?: baseline.weightedWhPerKm?.takeIf { it.isFinite() && it > 0.0 }

        val notices = mutableListOf<String>()

        // Unreachable immediately if current SOC is already below target SOC (availableRideWh <= 0)
        if (availableRideWh <= 0.01) {
            return NavigationTargetSocEvaluation(
                status = NavigationTargetSocStatus.UNREACHABLE,
                targetArrivalSocPercent = clampedTarget,
                currentSocPercent = curSoc,
                predictedArrivalSocPercent = prediction?.arrivalSocPercent,
                remainingDistanceKm = remKm,
                availableRideWh = availableRideWh,
                targetReserveWh = targetReserveWh,
                allowedWhPerKm = null,
                recentActualWhPerKm = effectiveRate,
                budgetDeltaWhPerKm = null,
                suggestedEcoSpeedRange = null,
                maxReachableDistanceToTargetKm = 0.0,
                batterySource = resolvedBat.source,
                confidence = prediction?.confidence,
                headline = "当前电量已低于目标 $targetInt%",
                detailMessage = "当前剩余 ${curSoc.roundToInt()}%，已低于设定的到达目标 $targetInt%，建议下调目标或沿途补电",
                compactDashboardHint = "目标$targetInt%难达",
                notices = listOf("当前电量已低于目标剩余电量")
            )
        }

        val allowedWhPerKm = availableRideWh / remKm
        val maxReachableKm: Double? = if (effectiveRate != null && effectiveRate > 0.1) {
            max(0.0, availableRideWh / effectiveRate)
        } else {
            null
        }

        // Physical lower-bound check: if required Wh/km is below minimum physical consumption, target is unreachable
        if (allowedWhPerKm < config.minReasonableWhPerKm) {
            notices.add(
                String.format(
                    Locale.US,
                    "达成目标要求能耗 ≤ %.1f Wh/km，低于车辆物理下限 %.0f Wh/km",
                    allowedWhPerKm,
                    config.minReasonableWhPerKm
                )
            )
            return NavigationTargetSocEvaluation(
                status = NavigationTargetSocStatus.UNREACHABLE,
                targetArrivalSocPercent = clampedTarget,
                currentSocPercent = curSoc,
                predictedArrivalSocPercent = prediction?.arrivalSocPercent,
                remainingDistanceKm = remKm,
                availableRideWh = availableRideWh,
                targetReserveWh = targetReserveWh,
                allowedWhPerKm = allowedWhPerKm,
                recentActualWhPerKm = effectiveRate,
                budgetDeltaWhPerKm = effectiveRate?.let { it - allowedWhPerKm },
                suggestedEcoSpeedRange = null,
                maxReachableDistanceToTargetKm = maxReachableKm,
                batterySource = resolvedBat.source,
                confidence = prediction?.confidence,
                headline = "剩余里程过长，无法保证到达 ≥$targetInt%",
                detailMessage = String.format(
                    Locale.US,
                    "可用预算 %.0f Wh / %.1f km = %.1f Wh/km（低于最低可行能耗），建议沿途补电或降低目标",
                    availableRideWh,
                    remKm,
                    allowedWhPerKm
                ),
                compactDashboardHint = "目标$targetInt%难达",
                notices = notices
            )
        }

        // If we have neither a valid forward prediction nor any credible consumption rate, return budget-only insufficientData
        if (effectiveRate == null) {
            notices.add("暂无历史或实时能耗样本，仅提供理论预算上限，不输出速度建议")
            return NavigationTargetSocEvaluation(
                status = NavigationTargetSocStatus.INSUFFICIENT_DATA,
                targetArrivalSocPercent = clampedTarget,
                currentSocPercent = curSoc,
                predictedArrivalSocPercent = null,
                remainingDistanceKm = remKm,
                availableRideWh = availableRideWh,
                targetReserveWh = targetReserveWh,
                allowedWhPerKm = allowedWhPerKm,
                recentActualWhPerKm = null,
                budgetDeltaWhPerKm = null,
                suggestedEcoSpeedRange = null,
                maxReachableDistanceToTargetKm = null,
                batterySource = resolvedBat.source,
                confidence = null,
                headline = String.format(Locale.US, "预算上限 ≤ %.1f Wh/km", allowedWhPerKm),
                detailMessage = String.format(
                    Locale.US,
                    "距离 %.1f km，保底 %d%% 最多可用 %.0f Wh；骑行积累能耗样本后将对比实时状态",
                    remKm,
                    targetInt,
                    availableRideWh
                ),
                compactDashboardHint = "控≤${allowedWhPerKm.roundToInt()}Wh/km",
                notices = notices
            )
        }

        val predictedArrSoc = prediction?.arrivalSocPercent
            ?: min(curSoc, max(-99.0, ((remWh - remKm * effectiveRate) / packWh) * 100.0))
        val budgetDelta = effectiveRate - allowedWhPerKm
        val usageRatio = effectiveRate / allowedWhPerKm

        // Optional eco-speed range suggestion strictly from real observed history (never fabricated!)
        val speedSuggestion: EcoSpeedRangeRecommendation? = ecoSpeedReport?.recommendEcoSpeedRange(
            targetMaxWhPerKm = allowedWhPerKm,
            speedLimitKmh = roadSpeedLimitKmh
        )
        if (speedSuggestion == null) {
            if (ecoSpeedReport == null || ecoSpeedReport.insufficientDataReason != null) {
                notices.add("历史稳态速度能耗样本不足，暂仅提供 Wh/km 预算上限")
            } else {
                notices.add(
                    String.format(
                        Locale.US,
                        "历史各速度档均高于 %.1f Wh/km 预算，建议降低目标或准备补电",
                        allowedWhPerKm
                    )
                )
            }
        } else if (speedSuggestion.isClampedBySpeedLimit && roadSpeedLimitKmh != null) {
            notices.add("建议车速已按当前道路限速 ${roadSpeedLimitKmh.roundToInt()} km/h 收敛")
        }

        val status: NavigationTargetSocStatus = when {
            budgetDelta > 0.0 || predictedArrSoc < clampedTarget ->
                NavigationTargetSocStatus.OVER_BUDGET
            usageRatio >= config.nearBudgetUsageRatio || (predictedArrSoc - clampedTarget) <= config.nearBudgetSocMarginPercent ->
                NavigationTargetSocStatus.NEAR_BUDGET
            else ->
                NavigationTargetSocStatus.NORMAL
        }

        val speedPhrase: String? = speedSuggestion?.let {
            "建议巡航 ${it.minSpeedKmh.roundToInt()}–${it.maxSpeedKmh.roundToInt()} km/h"
        }

        val headline: String
        val detail: String
        val compactHint: String

        when (status) {
            NavigationTargetSocStatus.NORMAL -> {
                headline = String.format(Locale.US, "预算充足 · 上限 %.1f Wh/km", allowedWhPerKm)
                detail = String.format(
                    Locale.US,
                    "当前 %.1f Wh/km，预计到达 %.0f%%（目标 ≥%d%%）%s",
                    effectiveRate,
                    predictedArrSoc,
                    targetInt,
                    speedPhrase?.let { " · $it" } ?: ""
                )
                compactHint = if (speedSuggestion != null) {
                    "≤${allowedWhPerKm.roundToInt()}Wh · 宜${speedSuggestion.minSpeedKmh.roundToInt()}-${speedSuggestion.maxSpeedKmh.roundToInt()}"
                } else {
                    "控≤${allowedWhPerKm.roundToInt()}Wh/km"
                }
            }
            NavigationTargetSocStatus.NEAR_BUDGET -> {
                headline = String.format(Locale.US, "接近预算 · 控 ≤ %.1f Wh/km", allowedWhPerKm)
                detail = String.format(
                    Locale.US,
                    "当前 %.1f Wh/km，预计到达 %.0f%%（接近目标 %d%%）%s",
                    effectiveRate,
                    predictedArrSoc,
                    targetInt,
                    speedPhrase?.let { " · $it" } ?: "，请保持平稳巡航"
                )
                compactHint = if (speedSuggestion != null) {
                    "控≤${allowedWhPerKm.roundToInt()}Wh · ${speedSuggestion.minSpeedKmh.roundToInt()}-${speedSuggestion.maxSpeedKmh.roundToInt()}"
                } else {
                    "控≤${allowedWhPerKm.roundToInt()}Wh/km"
                }
            }
            NavigationTargetSocStatus.OVER_BUDGET -> {
                headline = String.format(Locale.US, "超预算 +%.1f Wh/km", budgetDelta)
                detail = String.format(
                    Locale.US,
                    "当前 %.1f > 上限 %.1f Wh/km，预计到达 %.0f%%（低于目标 %d%%）%s",
                    effectiveRate,
                    allowedWhPerKm,
                    predictedArrSoc,
                    targetInt,
                    speedPhrase?.let { " · $it" } ?: "，建议降速巡航"
                )
                compactHint = if (speedSuggestion != null) {
                    "超预算 · 降${speedSuggestion.minSpeedKmh.roundToInt()}-${speedSuggestion.maxSpeedKmh.roundToInt()}"
                } else {
                    "超预算 · 控≤${allowedWhPerKm.roundToInt()}Wh"
                }
            }
            NavigationTargetSocStatus.UNREACHABLE, NavigationTargetSocStatus.INSUFFICIENT_DATA -> {
                headline = "目标 $targetInt% 状态异常"
                detail = "请检查电量与路线信息"
                compactHint = "目标$targetInt%"
            }
        }

        return NavigationTargetSocEvaluation(
            status = status,
            targetArrivalSocPercent = clampedTarget,
            currentSocPercent = curSoc,
            predictedArrivalSocPercent = predictedArrSoc,
            remainingDistanceKm = remKm,
            availableRideWh = availableRideWh,
            targetReserveWh = targetReserveWh,
            allowedWhPerKm = allowedWhPerKm,
            recentActualWhPerKm = effectiveRate,
            budgetDeltaWhPerKm = budgetDelta,
            suggestedEcoSpeedRange = speedSuggestion,
            maxReachableDistanceToTargetKm = maxReachableKm,
            batterySource = resolvedBat.source,
            confidence = prediction?.confidence,
            headline = headline,
            detailMessage = detail,
            compactDashboardHint = compactHint,
            notices = notices
        )
    }

    private fun insufficientEvaluation(
        targetSoc: Double,
        remainingKm: Double,
        headline: String,
        detail: String,
        notices: List<String>
    ): NavigationTargetSocEvaluation = NavigationTargetSocEvaluation(
        status = NavigationTargetSocStatus.INSUFFICIENT_DATA,
        targetArrivalSocPercent = targetSoc,
        currentSocPercent = null,
        predictedArrivalSocPercent = null,
        remainingDistanceKm = remainingKm,
        availableRideWh = null,
        targetReserveWh = null,
        allowedWhPerKm = null,
        recentActualWhPerKm = null,
        budgetDeltaWhPerKm = null,
        suggestedEcoSpeedRange = null,
        maxReachableDistanceToTargetKm = null,
        batterySource = null,
        confidence = null,
        headline = headline,
        detailMessage = detail,
        compactDashboardHint = null,
        notices = notices
    )
}

// MARK: - Throttled & Hysteresis-Stabilized Smoother

class NavigationTargetSocSmoother(
    private val config: NavigationTargetSocConfig = NavigationTargetSocConfig.DEFAULT
) {
    private var lastContextRevision: Long? = null
    private var lastRouteKey: String? = null
    private var lastTargetSoc: Double? = null
    private var lastUpdateUptimeSec: Double? = null
    private var lastRemainingMeters: Double? = null
    private var lastEvaluation: NavigationTargetSocEvaluation? = null
    private var pendingStatus: NavigationTargetSocStatus? = null
    private var pendingStatusCount: Int = 0

    fun reset() {
        lastContextRevision = null
        lastRouteKey = null
        lastTargetSoc = null
        lastUpdateUptimeSec = null
        lastRemainingMeters = null
        lastEvaluation = null
        pendingStatus = null
        pendingStatusCount = 0
    }

    fun update(
        contextRevision: Long,
        routeKey: String,
        uptimeSec: Double,
        isRerouting: Boolean,
        battery: LiveBatteryEnergyInput,
        liveEnergy: LiveEnergyConsumptionInput,
        baseline: HistoricalEnergyBaseline,
        prediction: NavigationEnergyPrediction?,
        targetArrivalSocPercent: Double,
        remainingDistanceMeters: Double,
        roadSpeedLimitKmh: Double? = null,
        ecoSpeedReport: EcoSpeedAnalyticsReport? = null
    ): NavigationTargetSocEvaluation {
        val targetChanged = lastTargetSoc != null && abs(lastTargetSoc!! - targetArrivalSocPercent) > 1e-6
        val isArrived = prediction?.isArrived == true
        if (isRerouting ||
            contextRevision != lastContextRevision ||
            routeKey != lastRouteKey ||
            targetChanged ||
            isArrived
        ) {
            reset()
        }

        val cached = lastEvaluation
        val prevUptime = lastUpdateUptimeSec
        val prevRem = lastRemainingMeters
        if (cached != null && prevUptime != null && prevRem != null &&
            !isRerouting && !isArrived
        ) {
            val dt = uptimeSec - prevUptime
            val distDelta = abs(prevRem - remainingDistanceMeters)
            if (dt >= 0.0 && dt < config.minRefreshIntervalSec &&
                distDelta < config.minRefreshDistanceDeltaMeters
            ) {
                return cached
            }
        }

        val fresh = NavigationTargetSocSolver.solve(
            battery = battery,
            liveEnergy = liveEnergy,
            baseline = baseline,
            prediction = prediction,
            targetArrivalSocPercent = targetArrivalSocPercent,
            remainingDistanceMeters = remainingDistanceMeters,
            roadSpeedLimitKmh = roadSpeedLimitKmh,
            ecoSpeedReport = ecoSpeedReport,
            config = config
        )

        val stabilized: NavigationTargetSocEvaluation
        if (cached != null && cached.status != fresh.status) {
            val isHardTransition = fresh.status == NavigationTargetSocStatus.INSUFFICIENT_DATA ||
                cached.status == NavigationTargetSocStatus.INSUFFICIENT_DATA ||
                fresh.status == NavigationTargetSocStatus.UNREACHABLE ||
                cached.status == NavigationTargetSocStatus.UNREACHABLE ||
                remainingDistanceMeters < config.arrivalDistanceThresholdMeters

            val socDelta: Double = if (cached.predictedArrivalSocPercent != null && fresh.predictedArrivalSocPercent != null) {
                abs(fresh.predictedArrivalSocPercent - cached.predictedArrivalSocPercent)
            } else {
                config.statusHysteresisSocPercent + 1.0
            }

            if (!isHardTransition && socDelta < config.statusHysteresisSocPercent) {
                if (pendingStatus == fresh.status) {
                    pendingStatusCount += 1
                } else {
                    pendingStatus = fresh.status
                    pendingStatusCount = 1
                }
                if (pendingStatusCount < max(1, config.requiredConsecutiveStateChecks)) {
                    stabilized = fresh.copy(
                        status = cached.status,
                        headline = cached.headline,
                        detailMessage = cached.detailMessage,
                        compactDashboardHint = cached.compactDashboardHint
                    )
                } else {
                    pendingStatus = null
                    pendingStatusCount = 0
                    stabilized = fresh
                }
            } else {
                pendingStatus = null
                pendingStatusCount = 0
                stabilized = fresh
            }
        } else {
            pendingStatus = null
            pendingStatusCount = 0
            stabilized = fresh
        }

        lastContextRevision = contextRevision
        lastRouteKey = routeKey
        lastTargetSoc = targetArrivalSocPercent
        lastUpdateUptimeSec = uptimeSec
        lastRemainingMeters = remainingDistanceMeters
        lastEvaluation = stabilized
        return stabilized
    }
}
