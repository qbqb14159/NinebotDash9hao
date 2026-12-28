// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.ui.custom

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.BatteryChargingFull
import androidx.compose.material.icons.filled.Bolt
import androidx.compose.material.icons.filled.Info
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.zyfzsi.ninebotdash.core.custom.GlobalNavigationEnergyOverlay
import com.zyfzsi.ninebotdash.core.custom.HistoricalEnergyBaseline
import com.zyfzsi.ninebotdash.core.custom.LiveBatteryEnergyInput
import com.zyfzsi.ninebotdash.core.custom.LiveEnergyConsumptionInput
import com.zyfzsi.ninebotdash.core.custom.NavigationEnergyConfidence
import com.zyfzsi.ninebotdash.core.custom.NavigationEnergyPrediction
import com.zyfzsi.ninebotdash.core.custom.NavigationEnergyPredictor
import com.zyfzsi.ninebotdash.core.custom.NavigationRoundTripMode
import com.zyfzsi.ninebotdash.core.custom.NavigationRouteEnergyTarget
import com.zyfzsi.ninebotdash.core.navigation.NavigationRoute
import com.zyfzsi.ninebotdash.core.navigation.NavigationStatus
import com.zyfzsi.ninebotdash.custom.CustomFeatureStore
import com.zyfzsi.ninebotdash.custom.CustomRideSessionHub
import com.zyfzsi.ninebotdash.service.DashboardUiState
import java.util.Locale
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.roundToInt

private data class CandidateRouteEnergyItem(
    val label: String,
    val route: NavigationRoute,
    val prediction: NavigationEnergyPrediction
)

/**
 * 导航到达剩余电量预测卡片（零侵入挂载在导航 Tab 顶部，不改动上游 `NavigationSheet.kt`）：
 * - 导航进行中：展示到达预计剩余电量 + 区间、预计耗电量、往返剩余电量、置信度与偏航修正提示
 * - 候选路线规划态（最多 3 条）：并排对比各方案到达电量与耗电
 * - 空闲态：收起为 1 行轻量电量来源与历史能耗基线条
 */
@Composable
fun NavigationEnergyCard(
    state: DashboardUiState,
    customStore: CustomFeatureStore,
    modifier: Modifier = Modifier
) {
    val cachedBaselineOrNull by customStore.cachedNavEnergyBaseline.collectAsState()
    val baseline = cachedBaselineOrNull ?: HistoricalEnergyBaseline()

    // NAV-02 / NAV-03 / NAV-05: Strictly use CustomRideSessionHub's unified freshness-gated battery channel.
    val batteryInput: LiveBatteryEnergyInput = CustomRideSessionHub.shared.currentBatteryEnergyInput(
        isDemoOrPreview = state.isDemoMode
    )
    val overlay = CustomRideSessionHub.shared.currentOverlaySnapshot()
    val m = overlay.energyMetrics
    val liveEnergy = LiveEnergyConsumptionInput(
        rollingWhPerKm = m.whPerKm,
        rollingWindowKm = m.windowDistanceKm,
        sessionDistanceKm = m.sessionDistanceKm,
        sessionConsumedWh = m.consumedWh,
        sessionRegenWh = m.regenWh
    )

    val nav = state.navHudState
    val isActiveNav = nav.status == NavigationStatus.NAVIGATING ||
        nav.status == NavigationStatus.REROUTING ||
        nav.status == NavigationStatus.ARRIVED

    val activePrediction: NavigationEnergyPrediction? = if (isActiveNav) {
        val initialM = GlobalNavigationEnergyOverlay.initialRouteTotalDistanceMeters
        val hasRerouted = GlobalNavigationEnergyOverlay.hasRerouted
        val totalM = GlobalNavigationEnergyOverlay.activeRouteTotalDistanceMeters
            ?.takeIf { it.isFinite() && it > 0.0 }
            ?: if (!hasRerouted && nav.routeProgress > 0.05 && nav.routeProgress < 0.995 && nav.remainingDistanceMeters > 0.0) {
                nav.remainingDistanceMeters / (1.0 - nav.routeProgress)
            } else {
                null
            }
        val target = NavigationRouteEnergyTarget(
            isNavigating = true,
            isArrived = nav.status == NavigationStatus.ARRIVED,
            isRerouting = nav.status == NavigationStatus.REROUTING,
            isDemoRoute = state.isDemoMode,
            remainingDistanceMeters = nav.remainingDistanceMeters,
            remainingDurationSeconds = nav.remainingDurationSeconds.takeIf { it > 0.0 },
            routeTotalDistanceMeters = totalM,
            initialRouteTotalDistanceMeters = initialM,
            hasRerouted = hasRerouted,
            travelMode = nav.travelMode
        )
        NavigationEnergyPredictor.predict(
            battery = batteryInput,
            liveEnergy = liveEnergy,
            baseline = baseline,
            target = target
        )
    } else {
        null
    }

    val candidateItems: List<CandidateRouteEnergyItem> = if (activePrediction == null && state.navCandidateRoutes.isNotEmpty()) {
        val routes = state.navCandidateRoutes.take(3)
        val labels = NavigationRoute.assignCandidateLabels(routes)
        routes.mapIndexed { idx, route ->
            val target = NavigationRouteEnergyTarget(
                isNavigating = false,
                isDemoRoute = state.isDemoMode,
                remainingDistanceMeters = route.totalDistanceMeters,
                remainingDurationSeconds = route.totalDurationSeconds,
                routeTotalDistanceMeters = route.totalDistanceMeters,
                trafficLightsCount = route.trafficLightsCount,
                travelMode = route.travelMode,
                usedLongDistanceFallback = route.usedLongDistanceFallback
            )
            val pred = NavigationEnergyPredictor.predict(
                battery = batteryInput,
                liveEnergy = liveEnergy,
                baseline = baseline,
                target = target
            )
            CandidateRouteEnergyItem(
                label = labels.getOrElse(idx) { "方案 ${idx + 1}" },
                route = route,
                prediction = pred
            )
        }
    } else {
        emptyList()
    }

    Card(
        modifier = modifier.fillMaxWidth(),
        shape = RoundedCornerShape(16.dp),
        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surface),
        elevation = CardDefaults.cardElevation(defaultElevation = 0.dp),
        border = BorderStroke(0.5.dp, MaterialTheme.colorScheme.outline.copy(alpha = 0.45f))
    ) {
        when {
            activePrediction != null -> ActiveNavigationEnergyContent(activePrediction)
            candidateItems.isNotEmpty() -> CandidateRoutesEnergyContent(
                items = candidateItems,
                selectedIndex = state.navSelectedCandidateIndex
            )
            else -> IdleBaselineStripContent(
                batteryInput = batteryInput,
                baseline = baseline,
                isDemoMode = state.isDemoMode
            )
        }
    }
}

@Composable
private fun ActiveNavigationEnergyContent(prediction: NavigationEnergyPrediction) {
    val tint = predictionStatusColor(prediction)
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .padding(14.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp)
    ) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically
        ) {
            Icon(
                imageVector = Icons.Default.Bolt,
                contentDescription = null,
                tint = tint,
                modifier = Modifier.size(16.dp)
            )
            Spacer(Modifier.width(5.dp))
            Text(
                text = "到达电量预测",
                fontSize = 13.sp,
                fontWeight = FontWeight.Bold,
                modifier = Modifier.weight(1f)
            )
            val badgeText = if (prediction.confidence != null) {
                "${prediction.batterySource?.displayLabel.orEmpty()} · ${prediction.confidence?.displayLabel.orEmpty()}"
            } else {
                "数据不足"
            }
            val badgeColor = if (prediction.confidence != null) tint else MaterialTheme.colorScheme.onSurfaceVariant
            Surface(
                shape = RoundedCornerShape(999.dp),
                color = badgeColor.copy(alpha = 0.14f)
            ) {
                Text(
                    text = badgeText,
                    fontSize = 10.5.sp,
                    fontWeight = FontWeight.SemiBold,
                    color = badgeColor,
                    modifier = Modifier.padding(horizontal = 8.dp, vertical = 2.dp),
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis
                )
            }
        }

        if (prediction.isAvailable) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                EnergyMetricCell(
                    title = if (prediction.isArrived) "当前剩余" else "到达预计",
                    primary = arrivalPrimaryText(prediction),
                    secondary = arrivalSecondaryText(prediction),
                    tint = tint,
                    modifier = Modifier.weight(1f)
                )
                EnergyMetricCell(
                    title = "预计耗电",
                    primary = prediction.estimatedConsumptionWh?.let { "${it.roundToInt()} Wh" } ?: "--",
                    secondary = prediction.effectiveWhPerKm?.let { String.format(Locale.US, "%.1f Wh/km", it) } ?: "--",
                    tint = MaterialTheme.colorScheme.onSurface,
                    modifier = Modifier.weight(1f)
                )
                EnergyMetricCell(
                    title = "往返预计",
                    primary = roundTripPrimaryText(prediction),
                    secondary = roundTripSecondaryText(prediction),
                    tint = roundTripTint(prediction),
                    modifier = Modifier.weight(1f)
                )
            }

            if (prediction.roundTripMode == NavigationRoundTripMode.REROUTED_ORIGINAL_BASELINE_ESTIMATE) {
                Text(
                    text = "已重新规划去程，返程电量仍按原出发路线估算",
                    fontSize = 11.sp,
                    color = Color(0xFFFF9500),
                    fontWeight = FontWeight.Medium
                )
            }

            val firstNotice = prediction.notices.firstOrNull()
            if (firstNotice != null) {
                val weightPct = (prediction.liveBlendWeight * 100.0).roundToInt()
                val footerText = if (weightPct > 0) {
                    String.format(
                        Locale.US,
                        "剩余 %.1f km · 实时能耗权重 %d%% · %s",
                        prediction.remainingDistanceKm,
                        weightPct,
                        firstNotice
                    )
                } else {
                    String.format(
                        Locale.US,
                        "剩余 %.1f km · %s",
                        prediction.remainingDistanceKm,
                        firstNotice
                    )
                }
                Text(
                    text = footerText,
                    fontSize = 11.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis
                )
            }
        } else {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp)
            ) {
                Icon(
                    imageVector = Icons.Default.Info,
                    contentDescription = null,
                    tint = Color(0xFFFF9500),
                    modifier = Modifier.size(16.dp)
                )
                Text(
                    text = prediction.unavailableReason?.userMessage ?: "暂无法计算到达电量",
                    fontSize = 12.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis
                )
            }
        }
    }
}

@Composable
private fun CandidateRoutesEnergyContent(
    items: List<CandidateRouteEnergyItem>,
    selectedIndex: Int
) {
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .padding(14.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp)
    ) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically
        ) {
            Icon(
                imageVector = Icons.Default.Bolt,
                contentDescription = null,
                tint = MaterialTheme.colorScheme.primary,
                modifier = Modifier.size(16.dp)
            )
            Spacer(Modifier.width(5.dp))
            Text(
                text = "候选路线电量预估",
                fontSize = 13.sp,
                fontWeight = FontWeight.Bold,
                modifier = Modifier.weight(1f)
            )
            val baseWh = items.firstOrNull { it.prediction.isAvailable }?.prediction?.effectiveWhPerKm
            if (baseWh != null) {
                Text(
                    text = String.format(Locale.US, "基准 %.0f Wh/km", baseWh),
                    fontSize = 11.sp,
                    fontFamily = FontFamily.Monospace,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
            }
        }

        val first = items.firstOrNull()
        if (first != null && !first.prediction.isAvailable) {
            Text(
                text = first.prediction.unavailableReason?.userMessage ?: "数据不足，暂无法预估候选路线电量",
                fontSize = 12.sp,
                color = MaterialTheme.colorScheme.onSurfaceVariant
            )
        } else {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                items.take(3).forEachIndexed { idx, item ->
                    val selected = idx == selectedIndex
                    val p = item.prediction
                    Surface(
                        modifier = Modifier.weight(1f),
                        shape = RoundedCornerShape(10.dp),
                        color = if (selected) {
                            MaterialTheme.colorScheme.primary.copy(alpha = 0.12f)
                        } else {
                            MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.55f)
                        },
                        border = if (selected) {
                            BorderStroke(1.dp, MaterialTheme.colorScheme.primary.copy(alpha = 0.5f))
                        } else {
                            null
                        }
                    ) {
                        Column(
                            modifier = Modifier.padding(8.dp),
                            verticalArrangement = Arrangement.spacedBy(2.dp)
                        ) {
                            Text(
                                text = item.label,
                                fontSize = 11.sp,
                                fontWeight = FontWeight.SemiBold,
                                color = if (selected) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurfaceVariant,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis
                            )
                            Text(
                                text = arrivalPrimaryText(p),
                                fontSize = 14.sp,
                                fontWeight = FontWeight.Bold,
                                fontFamily = FontFamily.Monospace,
                                color = predictionStatusColor(p),
                                maxLines = 1
                            )
                            Text(
                                text = p.estimatedConsumptionWh?.let { "耗 ${it.roundToInt()}Wh" } ?: "--",
                                fontSize = 10.5.sp,
                                fontFamily = FontFamily.Monospace,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                                maxLines = 1
                            )
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun IdleBaselineStripContent(
    batteryInput: LiveBatteryEnergyInput,
    baseline: HistoricalEnergyBaseline,
    isDemoMode: Boolean
) {
    val bmsFresh = batteryInput.bmsConnected && batteryInput.bmsIsFresh
    val bmsSoc = if (bmsFresh) batteryInput.bmsSocPercent else null
    val vehicleSoc = if (batteryInput.vehicleBleConnected) batteryInput.vehicleSocPercent else null
    val resolved = NavigationEnergyPredictor.resolveEffectiveBatteryEnergy(batteryInput)

    val sourceTint = when {
        isDemoMode -> Color(0xFFFF9500)
        bmsFresh -> Color(0xFF00B894)
        vehicleSoc != null -> MaterialTheme.colorScheme.primary
        else -> MaterialTheme.colorScheme.onSurfaceVariant
    }
    val sourceLabel = when {
        isDemoMode -> "演示模式（不生成电量预测）"
        bmsSoc != null -> "彦阳 BMS $bmsSoc%"
        vehicleSoc != null -> "原车电量 $vehicleSoc%"
        else -> "未连接有效电量源"
    }
    val baselineText = when {
        isDemoMode -> "切回真实骑行后生效"
        baseline.weightedWhPerKm != null ->
            String.format(Locale.US, "%s %.1f Wh/km", baseline.scope.displayLabel, baseline.weightedWhPerKm)
        resolved == null && (bmsSoc != null || vehicleSoc != null) -> "需先确认电池容量规格"
        else -> "暂无历史能耗基线"
    }

    Row(
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 14.dp, vertical = 11.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Icon(
            imageVector = Icons.Default.BatteryChargingFull,
            contentDescription = null,
            tint = sourceTint,
            modifier = Modifier.size(16.dp)
        )
        Spacer(Modifier.width(6.dp))
        Text(
            text = sourceLabel,
            fontSize = 12.sp,
            fontWeight = FontWeight.SemiBold,
            fontFamily = FontFamily.Monospace,
            color = MaterialTheme.colorScheme.onSurface,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
            modifier = Modifier.weight(1f)
        )
        Spacer(Modifier.width(8.dp))
        Text(
            text = baselineText,
            fontSize = 11.5.sp,
            fontFamily = FontFamily.Monospace,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis
        )
    }
}

@Composable
private fun EnergyMetricCell(
    title: String,
    primary: String,
    secondary: String,
    tint: Color,
    modifier: Modifier = Modifier
) {
    Surface(
        modifier = modifier,
        shape = RoundedCornerShape(10.dp),
        color = MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.55f)
    ) {
        Column(
            modifier = Modifier.padding(horizontal = 9.dp, vertical = 8.dp),
            verticalArrangement = Arrangement.spacedBy(2.dp)
        ) {
            Text(
                text = title,
                fontSize = 10.5.sp,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                maxLines = 1
            )
            Text(
                text = primary,
                fontSize = 14.sp,
                fontWeight = FontWeight.Bold,
                fontFamily = FontFamily.Monospace,
                color = tint,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis
            )
            Text(
                text = secondary,
                fontSize = 10.sp,
                fontFamily = FontFamily.Monospace,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis
            )
        }
    }
}

@Composable
private fun predictionStatusColor(prediction: NavigationEnergyPrediction): Color {
    val soc = prediction.arrivalSocPercent
    if (!prediction.isAvailable || soc == null) return MaterialTheme.colorScheme.onSurfaceVariant
    if (!prediction.canReachDestination || soc < 10.0) return MaterialTheme.colorScheme.error
    if (soc <= 20.0) return Color(0xFFFF9500)
    return Color(0xFF00B894)
}

private fun arrivalPrimaryText(prediction: NavigationEnergyPrediction): String {
    val soc = prediction.arrivalSocPercent ?: return "--"
    if (!prediction.canReachDestination) {
        return "不足 (-${abs(soc).roundToInt()}%)"
    }
    val prefix = if (prediction.confidence == NavigationEnergyConfidence.LOW) "~" else ""
    return "$prefix${soc.roundToInt()}%"
}

private fun arrivalSecondaryText(prediction: NavigationEnergyPrediction): String {
    if (!prediction.canReachDestination && prediction.shortfallKm != null) {
        return String.format(Locale.US, "缺约 %.1f km", prediction.shortfallKm)
    }
    val lo = prediction.arrivalSocLowPercent
    val hi = prediction.arrivalSocHighPercent
    if (lo != null && hi != null && !prediction.isArrived) {
        return "${max(0.0, lo).roundToInt()}%~${max(0.0, hi).roundToInt()}%"
    }
    return prediction.arrivalRemainingWh?.let { "${max(0.0, it).roundToInt()} Wh" } ?: "--"
}

private fun roundTripPrimaryText(prediction: NavigationEnergyPrediction): String {
    val rt = prediction.roundTripArrivalSocPercent
        ?: return if (prediction.roundTripMode == NavigationRoundTripMode.UNAVAILABLE_AFTER_REROUTE) {
            "偏航暂停"
        } else {
            "--"
        }
    val isReroutedEst = prediction.roundTripMode == NavigationRoundTripMode.REROUTED_ORIGINAL_BASELINE_ESTIMATE
    if (!prediction.canCompleteRoundTrip) {
        return if (isReroutedEst) "返程不足(估)" else "返程不足"
    }
    val prefix = if (prediction.confidence == NavigationEnergyConfidence.LOW || isReroutedEst) "~" else ""
    return "$prefix${rt.roundToInt()}%"
}

private fun roundTripSecondaryText(prediction: NavigationEnergyPrediction): String =
    when (prediction.roundTripMode) {
        NavigationRoundTripMode.EXACT_INITIAL_ROUTE ->
            String.format(Locale.US, "共 %.1f km", prediction.roundTripDistanceKm)
        NavigationRoundTripMode.REROUTED_ORIGINAL_BASELINE_ESTIMATE ->
            String.format(Locale.US, "按原路线估算 %.1f km", prediction.roundTripDistanceKm)
        NavigationRoundTripMode.UNAVAILABLE_AFTER_REROUTE -> "偏航无原基准"
        NavigationRoundTripMode.UNAVAILABLE -> "缺少路线基准"
    }

@Composable
private fun roundTripTint(prediction: NavigationEnergyPrediction): Color {
    if (prediction.roundTripArrivalSocPercent == null) return MaterialTheme.colorScheme.onSurfaceVariant
    if (!prediction.canCompleteRoundTrip) return Color(0xFFFF9500)
    return if (prediction.roundTripMode == NavigationRoundTripMode.REROUTED_ORIGINAL_BASELINE_ESTIMATE) {
        Color(0xFFFF9500)
    } else {
        Color(0xFF00B894)
    }
}
