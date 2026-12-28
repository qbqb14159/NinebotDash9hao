// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.ui.custom

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.BatteryStd
import androidx.compose.material.icons.filled.Speed
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Slider
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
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
import com.zyfzsi.ninebotdash.core.custom.GlobalNavigationTargetSocOverlay
import com.zyfzsi.ninebotdash.core.custom.HistoricalEnergyBaseline
import com.zyfzsi.ninebotdash.core.custom.LiveEnergyConsumptionInput
import com.zyfzsi.ninebotdash.core.custom.NavigationEnergyPredictor
import com.zyfzsi.ninebotdash.core.custom.NavigationRouteEnergyTarget
import com.zyfzsi.ninebotdash.core.custom.NavigationTargetSocEvaluation
import com.zyfzsi.ninebotdash.core.custom.NavigationTargetSocSolver
import com.zyfzsi.ninebotdash.core.custom.NavigationTargetSocStatus
import com.zyfzsi.ninebotdash.core.navigation.NavigationStatus
import com.zyfzsi.ninebotdash.custom.CustomFeatureStore
import com.zyfzsi.ninebotdash.custom.CustomFeatureUiState
import com.zyfzsi.ninebotdash.custom.CustomRideSessionHub
import com.zyfzsi.ninebotdash.service.DashboardUiState
import java.util.Locale
import kotlin.math.roundToInt

/**
 * F02: 目标剩余电量反推能耗上限卡片（挂载在导航 Tab 中 NavigationEnergyCard 下方）
 * - 支持开启/关闭反推与投屏副胶囊联动
 * - 支持 5%–90% 滑块与 15/20/30/40% 快捷预设
 * - 实时给出允许能耗上限 (Wh/km)、实时对比、真实历史建议经济巡航区间与 5 态提示
 */
@Composable
fun NavigationTargetSocCard(
    state: DashboardUiState,
    customState: CustomFeatureUiState,
    customStore: CustomFeatureStore,
    modifier: Modifier = Modifier
) {
    val cachedBaselineOrNull by customStore.cachedNavEnergyBaseline.collectAsState()
    val baseline = cachedBaselineOrNull ?: HistoricalEnergyBaseline()

    val enabled = customState.navigationTargetSocEnabled
    val targetSoc = customState.navigationTargetSocPercent.coerceIn(5.0, 90.0)
    val nav = state.navHudState
    val isActiveNav = nav.status == NavigationStatus.NAVIGATING ||
        nav.status == NavigationStatus.REROUTING ||
        nav.status == NavigationStatus.ARRIVED

    val selectedCandidateDistanceM = state.navCandidateRoutes
        .getOrNull(state.navSelectedCandidateIndex)
        ?.totalDistanceMeters
    val effectiveRemainingM: Double? = when {
        isActiveNav -> nav.remainingDistanceMeters
        selectedCandidateDistanceM != null && selectedCandidateDistanceM > 0.0 -> selectedCandidateDistanceM
        else -> null
    }

    val evaluation: NavigationTargetSocEvaluation? = if (enabled && effectiveRemainingM != null) {
        val batteryInput = CustomRideSessionHub.shared.currentBatteryEnergyInput(isDemoOrPreview = state.isDemoMode)
        val overlay = CustomRideSessionHub.shared.currentOverlaySnapshot()
        val m = overlay.energyMetrics
        val liveEnergy = LiveEnergyConsumptionInput(
            rollingWhPerKm = m.whPerKm,
            rollingWindowKm = m.windowDistanceKm,
            sessionDistanceKm = m.sessionDistanceKm,
            sessionConsumedWh = m.consumedWh,
            sessionRegenWh = m.regenWh
        )
        val target = NavigationRouteEnergyTarget(
            isNavigating = isActiveNav,
            isArrived = nav.status == NavigationStatus.ARRIVED,
            isRerouting = nav.status == NavigationStatus.REROUTING,
            isDemoRoute = state.isDemoMode,
            remainingDistanceMeters = effectiveRemainingM,
            remainingDurationSeconds = if (isActiveNav) nav.remainingDurationSeconds.takeIf { it > 0.0 } else null,
            routeTotalDistanceMeters = GlobalNavigationEnergyOverlay.activeRouteTotalDistanceMeters ?: effectiveRemainingM,
            initialRouteTotalDistanceMeters = GlobalNavigationEnergyOverlay.initialRouteTotalDistanceMeters,
            hasRerouted = GlobalNavigationEnergyOverlay.hasRerouted,
            travelMode = nav.travelMode
        )
        val prediction = NavigationEnergyPredictor.predict(
            battery = batteryInput,
            liveEnergy = liveEnergy,
            baseline = baseline,
            target = target
        )
        NavigationTargetSocSolver.solve(
            battery = batteryInput,
            liveEnergy = liveEnergy,
            baseline = baseline,
            prediction = prediction,
            targetArrivalSocPercent = targetSoc,
            remainingDistanceMeters = effectiveRemainingM,
            roadSpeedLimitKmh = null,
            ecoSpeedReport = GlobalNavigationTargetSocOverlay.cachedEcoSpeedReport
        )
    } else {
        null
    }

    Card(
        modifier = modifier.fillMaxWidth(),
        shape = RoundedCornerShape(16.dp),
        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surface),
        elevation = CardDefaults.cardElevation(defaultElevation = 0.dp),
        border = BorderStroke(0.5.dp, MaterialTheme.colorScheme.outline.copy(alpha = 0.45f))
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
                    imageVector = Icons.Default.BatteryStd,
                    contentDescription = null,
                    tint = if (enabled) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.size(18.dp)
                )
                Spacer(Modifier.width(6.dp))
                Column(modifier = Modifier.weight(1f)) {
                    Text(
                        text = "目标剩余电量反推",
                        fontSize = 13.5.sp,
                        fontWeight = FontWeight.Bold
                    )
                    Text(
                        text = if (enabled) {
                            "到达保底 ≥ ${targetSoc.roundToInt()}% · 同步投屏副胶囊"
                        } else {
                            "开启后根据剩余里程反推最大允许能耗 (Wh/km)"
                        },
                        fontSize = 11.sp,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                }
                Switch(
                    checked = enabled,
                    onCheckedChange = { customStore.setNavigationTargetSocEnabled(it) }
                )
            }

            if (enabled) {
                // Quick presets + Slider (5% - 90%)
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(6.dp)
                ) {
                    listOf(15, 20, 30, 40).forEach { preset ->
                        FilterChip(
                            selected = targetSoc.roundToInt() == preset,
                            onClick = { customStore.setNavigationTargetSocPercent(preset.toDouble()) },
                            label = { Text("$preset%", fontSize = 11.5.sp, fontFamily = FontFamily.Monospace) },
                            modifier = Modifier.weight(1f)
                        )
                    }
                }

                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Text(
                        text = "目标到达电量",
                        fontSize = 12.sp,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                    Spacer(Modifier.width(8.dp))
                    Slider(
                        value = targetSoc.toFloat(),
                        onValueChange = { raw ->
                            val snapped = (raw / 5f).roundToInt() * 5.0
                            customStore.setNavigationTargetSocPercent(snapped.coerceIn(5.0, 90.0))
                        },
                        valueRange = 5f..90f,
                        steps = 16,
                        modifier = Modifier.weight(1f)
                    )
                    Spacer(Modifier.width(6.dp))
                    Text(
                        text = "${targetSoc.roundToInt()}%",
                        fontSize = 13.sp,
                        fontWeight = FontWeight.Bold,
                        fontFamily = FontFamily.Monospace,
                        color = MaterialTheme.colorScheme.primary
                    )
                }

                if (evaluation != null) {
                    val statusTint = targetSocStatusColor(evaluation.status)
                    Surface(
                        shape = RoundedCornerShape(12.dp),
                        color = statusTint.copy(alpha = 0.11f),
                        border = BorderStroke(1.dp, statusTint.copy(alpha = 0.35f)),
                        modifier = Modifier.fillMaxWidth()
                    ) {
                        Column(
                            modifier = Modifier.padding(11.dp),
                            verticalArrangement = Arrangement.spacedBy(5.dp)
                        ) {
                            Row(
                                modifier = Modifier.fillMaxWidth(),
                                verticalAlignment = Alignment.CenterVertically
                            ) {
                                Text(
                                    text = evaluation.headline,
                                    fontSize = 13.sp,
                                    fontWeight = FontWeight.Bold,
                                    color = statusTint,
                                    modifier = Modifier.weight(1f),
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis
                                )
                                Surface(
                                    shape = RoundedCornerShape(999.dp),
                                    color = statusTint.copy(alpha = 0.18f)
                                ) {
                                    Text(
                                        text = evaluation.status.displayLabel,
                                        fontSize = 10.sp,
                                        fontWeight = FontWeight.SemiBold,
                                        color = statusTint,
                                        modifier = Modifier.padding(horizontal = 7.dp, vertical = 2.dp)
                                    )
                                }
                            }
                            Text(
                                text = evaluation.detailMessage,
                                fontSize = 11.5.sp,
                                color = MaterialTheme.colorScheme.onSurface
                            )
                            val eco = evaluation.suggestedEcoSpeedRange
                            if (eco != null) {
                                Row(
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(5.dp)
                                ) {
                                    Icon(
                                        imageVector = Icons.Default.Speed,
                                        contentDescription = null,
                                        tint = Color(0xFF00B894),
                                        modifier = Modifier.size(14.dp)
                                    )
                                    Text(
                                        text = String.format(
                                            Locale.US,
                                            "历史经济巡航参考：%d–%d km/h（约 %.1f Wh/km · %s）",
                                            eco.minSpeedKmh.roundToInt(),
                                            eco.maxSpeedKmh.roundToInt(),
                                            eco.expectedWhPerKm,
                                            eco.confidence.displayLabel
                                        ),
                                        fontSize = 11.sp,
                                        fontWeight = FontWeight.Medium,
                                        color = Color(0xFF00B894)
                                    )
                                }
                            }
                            val firstNotice = evaluation.notices.firstOrNull()
                            if (firstNotice != null) {
                                Text(
                                    text = firstNotice,
                                    fontSize = 10.5.sp,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant
                                )
                            }
                        }
                    }
                } else {
                    Text(
                        text = "规划候选路线或开始导航后，将自动反推每公里能耗预算上限并同步到仪表投屏。",
                        fontSize = 11.5.sp,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                }
            }
        }
    }
}

@Composable
private fun targetSocStatusColor(status: NavigationTargetSocStatus): Color = when (status) {
    NavigationTargetSocStatus.NORMAL -> Color(0xFF00B894)
    NavigationTargetSocStatus.NEAR_BUDGET -> Color(0xFFFF9500)
    NavigationTargetSocStatus.OVER_BUDGET -> Color(0xFFFF3B30)
    NavigationTargetSocStatus.UNREACHABLE -> Color(0xFFFF3B30)
    NavigationTargetSocStatus.INSUFFICIENT_DATA -> MaterialTheme.colorScheme.onSurfaceVariant
}
