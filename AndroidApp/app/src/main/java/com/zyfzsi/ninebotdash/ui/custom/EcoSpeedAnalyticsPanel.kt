// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.ui.custom

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Info
import androidx.compose.material.icons.filled.Speed
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.zyfzsi.ninebotdash.core.custom.EcoSpeedAnalysisConfig
import com.zyfzsi.ninebotdash.core.custom.EcoSpeedAnalyticsReport
import com.zyfzsi.ninebotdash.core.custom.EcoSpeedBinStat
import com.zyfzsi.ninebotdash.core.custom.EcoSpeedConfidence
import com.zyfzsi.ninebotdash.core.custom.EcoSpeedFilter
import com.zyfzsi.ninebotdash.core.custom.EcoSpeedProfileSummary
import com.zyfzsi.ninebotdash.custom.CustomFeatureStore
import com.zyfzsi.ninebotdash.custom.RecordedTrip
import com.zyfzsi.ninebotdash.custom.toCoreTrip
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.util.Locale
import kotlin.math.max
import kotlin.math.roundToInt

private enum class EcoGradeViewMode(val label: String) {
    MAIN("智能主曲线"),
    FLAT("平路"),
    ALL("全坡度"),
    UPHILL("上坡"),
    DOWNHILL("下坡")
}

/**
 * F01: 经济时速分析面板（挂载在「骑行 -> 数据统计」页签）
 * - 支持多车辆/多电池配置隔离与筛选，不跨配置混算
 * - 展示最优经济时速区间、能耗陡增拐点、各 5 km/h 速度档 Wh/km 与可信度徽标
 */
private enum class EcoTimeRangeOption(val label: String, val days: Int?) {
    LAST_30_DAYS("近 30 天", 30),
    LAST_90_DAYS("近 90 天", 90),
    ALL_TIME("全部历史", null)
}

@Composable
fun EcoSpeedAnalyticsPanel(
    trips: List<RecordedTrip>,
    customStore: CustomFeatureStore,
    modifier: Modifier = Modifier
) {
    val tripsRev by customStore.tripsContentRevision.collectAsState()
    val metaRev by customStore.metadataRevision.collectAsState()
    val combinedRev = remember(tripsRev, metaRev) { tripsRev * 1_000_000L + metaRev }

    var gradeMode by remember { mutableStateOf(EcoGradeViewMode.MAIN) }
    var timeRange by remember { mutableStateOf(EcoTimeRangeOption.LAST_90_DAYS) }
    var selectedProfileSignature by remember { mutableStateOf<String?>(null) }
    var baseReport by remember { mutableStateOf<EcoSpeedAnalyticsReport?>(null) }
    var activeReport by remember { mutableStateOf<EcoSpeedAnalyticsReport?>(null) }

    LaunchedEffect(trips, combinedRev, timeRange, selectedProfileSignature) {
        val (base, filtered) = withContext(Dispatchers.Default) {
            val coreTrips = trips.map { it.toCoreTrip() }
            val meta = customStore.rideSidecarStore.allMetadata()
            val minTs: Double? = timeRange.days?.let { d ->
                (System.currentTimeMillis() / 1000.0) - d.toDouble() * 86_400.0
            }
            val timeFilter = EcoSpeedFilter(minTimestamp = minTs)
            val fullReport = customStore.ecoSpeedAnalyticsCache.analyze(
                trips = coreTrips,
                storeMutationRevision = combinedRev,
                metadataByTripId = meta,
                filter = timeFilter,
                config = EcoSpeedAnalysisConfig.DEFAULT
            )
            val chosenProfile: EcoSpeedProfileSummary? = selectedProfileSignature?.let { sig ->
                fullReport.detectedProfiles.firstOrNull { it.signature == sig }
            }
            val effectiveReport = if (chosenProfile != null) {
                customStore.ecoSpeedAnalyticsCache.analyze(
                    trips = coreTrips,
                    storeMutationRevision = combinedRev,
                    metadataByTripId = meta,
                    filter = EcoSpeedFilter(
                        profileSignature = chosenProfile.signature,
                        minTimestamp = minTs
                    ),
                    config = EcoSpeedAnalysisConfig.DEFAULT
                )
            } else {
                fullReport
            }
            Pair(fullReport, effectiveReport)
        }
        baseReport = base
        activeReport = filtered
    }

    val report = activeReport
    val detectedProfiles = baseReport?.detectedProfiles.orEmpty()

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
            verticalArrangement = Arrangement.spacedBy(10.dp)
        ) {
            // Header
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically
            ) {
                Icon(
                    imageVector = Icons.Default.Speed,
                    contentDescription = null,
                    tint = Color(0xFF00B894),
                    modifier = Modifier.size(18.dp)
                )
                Spacer(Modifier.width(6.dp))
                Text(
                    text = "经济时速分析",
                    fontWeight = FontWeight.Bold,
                    fontSize = 15.sp,
                    modifier = Modifier.weight(1f)
                )
                if (report != null && report.analyzedTripCount > 0) {
                    Text(
                        text = String.format(
                            Locale.US,
                            "%d 趟 · %.1f km 稳态",
                            report.analyzedTripCount,
                            report.totalSteadyDistanceKm
                        ),
                        fontSize = 11.sp,
                        fontFamily = FontFamily.Monospace,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                }
            }

            // Time range filter (default 90 days, parity with iOS EcoSpeedAnalyticsView)
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .horizontalScroll(rememberScrollState()),
                horizontalArrangement = Arrangement.spacedBy(6.dp)
            ) {
                EcoTimeRangeOption.entries.forEach { option ->
                    FilterChip(
                        selected = timeRange == option,
                        onClick = { timeRange = option },
                        label = { Text(option.label, fontSize = 11.5.sp) }
                    )
                }
            }

            // Profile selector when multiple vehicle/battery profiles exist
            if (detectedProfiles.size > 1) {
                Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    Text(
                        text = "配置隔离筛选（检测到 ${detectedProfiles.size} 组车辆/电池配置）",
                        fontSize = 11.5.sp,
                        color = Color(0xFFFF9500),
                        fontWeight = FontWeight.Medium
                    )
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .horizontalScroll(rememberScrollState()),
                        horizontalArrangement = Arrangement.spacedBy(6.dp)
                    ) {
                        FilterChip(
                            selected = selectedProfileSignature == null,
                            onClick = { selectedProfileSignature = null },
                            label = { Text("全部（不混算）", fontSize = 11.5.sp) }
                        )
                        detectedProfiles.forEach { profile ->
                            val batPart = profile.batteryLabel
                                ?: profile.batteryDeviceUUID?.take(8)
                                ?: profile.batteryNominalWh?.let { "${it.roundToInt()}Wh" }
                            val label = listOfNotNull(
                                profile.vehicleName,
                                batPart
                            ).joinToString(" · ").ifBlank { "默认配置" }
                            FilterChip(
                                selected = selectedProfileSignature == profile.signature,
                                onClick = { selectedProfileSignature = profile.signature },
                                label = { Text("$label (${profile.tripCount}趟)", fontSize = 11.5.sp) }
                            )
                        }
                    }
                }
            }

            if (report == null) {
                Text(
                    text = "正在分析历史稳态巡航能耗...",
                    fontSize = 12.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
                return@Column
            }

            // Insufficient data or mixed-profile notice
            val reason = report.insufficientDataReason
            if (reason != null) {
                Surface(
                    shape = RoundedCornerShape(12.dp),
                    color = Color(0xFFFF9500).copy(alpha = 0.12f),
                    border = BorderStroke(1.dp, Color(0xFFFF9500).copy(alpha = 0.35f)),
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Row(
                        modifier = Modifier.padding(12.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp)
                    ) {
                        Icon(
                            imageVector = Icons.Default.Info,
                            contentDescription = null,
                            tint = Color(0xFFFF9500),
                            modifier = Modifier.size(18.dp)
                        )
                        Text(
                            text = reason.userMessage,
                            fontSize = 12.sp,
                            color = MaterialTheme.colorScheme.onSurface
                        )
                    }
                }
                return@Column
            }

            // Key callout cards: Optimal eco-speed & Steep-rise inflection
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                val opt = report.optimalBin
                Surface(
                    modifier = Modifier.weight(1f),
                    shape = RoundedCornerShape(12.dp),
                    color = Color(0xFF00B894).copy(alpha = 0.12f)
                ) {
                    Column(
                        modifier = Modifier.padding(10.dp),
                        verticalArrangement = Arrangement.spacedBy(2.dp)
                    ) {
                        Text(
                            text = "最优经济时速",
                            fontSize = 11.sp,
                            color = Color(0xFF00B894),
                            fontWeight = FontWeight.SemiBold
                        )
                        Text(
                            text = opt?.label ?: "--",
                            fontSize = 15.sp,
                            fontWeight = FontWeight.Bold,
                            fontFamily = FontFamily.Monospace,
                            color = MaterialTheme.colorScheme.onSurface
                        )
                        Text(
                            text = opt?.avgWhPerKm?.let {
                                String.format(Locale.US, "%.1f Wh/km · %s", it, opt.confidence.displayLabel)
                            } ?: "--",
                            fontSize = 10.5.sp,
                            fontFamily = FontFamily.Monospace,
                            color = MaterialTheme.colorScheme.onSurfaceVariant
                        )
                    }
                }

                val steep = report.steepRiseStartSpeedKmh
                Surface(
                    modifier = Modifier.weight(1f),
                    shape = RoundedCornerShape(12.dp),
                    color = MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.55f)
                ) {
                    Column(
                        modifier = Modifier.padding(10.dp),
                        verticalArrangement = Arrangement.spacedBy(2.dp)
                    ) {
                        Text(
                            text = "能耗陡增拐点",
                            fontSize = 11.sp,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            fontWeight = FontWeight.SemiBold
                        )
                        Text(
                            text = steep?.let { "${it.roundToInt()}+ km/h" } ?: "未检测到",
                            fontSize = 15.sp,
                            fontWeight = FontWeight.Bold,
                            fontFamily = FontFamily.Monospace,
                            color = if (steep != null) Color(0xFFFF9500) else MaterialTheme.colorScheme.onSurface
                        )
                        Text(
                            text = if (steep != null) "高于此速度风阻耗电明显上升" else "当前样本曲线较平缓",
                            fontSize = 10.5.sp,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis
                        )
                    }
                }
            }

            // Grade filter chips
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .horizontalScroll(rememberScrollState()),
                horizontalArrangement = Arrangement.spacedBy(6.dp)
            ) {
                EcoGradeViewMode.entries.forEach { mode ->
                    FilterChip(
                        selected = gradeMode == mode,
                        onClick = { gradeMode = mode },
                        label = { Text(mode.label, fontSize = 11.5.sp) }
                    )
                }
            }

            val displayBins: List<EcoSpeedBinStat> = when (gradeMode) {
                EcoGradeViewMode.MAIN -> report.mainBins
                EcoGradeViewMode.FLAT -> report.flatBins
                EcoGradeViewMode.ALL -> report.allGradeBins
                EcoGradeViewMode.UPHILL -> report.uphillBins
                EcoGradeViewMode.DOWNHILL -> report.downhillBins
            }.filter { it.distanceKm > 0.01 && it.avgWhPerKm != null }

            if (displayBins.isEmpty()) {
                Text(
                    text = "当前坡度分组暂无足够稳态巡航样本。",
                    fontSize = 12.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
            } else {
                val maxRate = max(10.0, displayBins.mapNotNull { it.avgWhPerKm }.maxOrNull() ?: 60.0)
                Column(verticalArrangement = Arrangement.spacedBy(7.dp)) {
                    displayBins.forEach { bin ->
                        EcoSpeedBinBarRow(
                            bin = bin,
                            maxRateWhPerKm = maxRate,
                            isOptimal = report.optimalBin?.binIndex == bin.binIndex &&
                                (gradeMode == EcoGradeViewMode.MAIN ||
                                    (gradeMode == EcoGradeViewMode.FLAT && report.usesFlatMainCurve) ||
                                    (gradeMode == EcoGradeViewMode.ALL && !report.usesFlatMainCurve))
                        )
                    }
                }
            }

            // Notices footer
            report.notices.forEach { notice ->
                Text(
                    text = "• $notice",
                    fontSize = 11.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
            }
        }
    }
}

@Composable
private fun EcoSpeedBinBarRow(
    bin: EcoSpeedBinStat,
    maxRateWhPerKm: Double,
    isOptimal: Boolean
) {
    val rate = bin.avgWhPerKm ?: return
    val ratio = (rate / maxRateWhPerKm).coerceIn(0.06, 1.0).toFloat()
    val barColor = when {
        isOptimal -> Color(0xFF00B894)
        !bin.confidence.isCredible -> MaterialTheme.colorScheme.outline.copy(alpha = 0.55f)
        bin.confidence == EcoSpeedConfidence.HIGH -> MaterialTheme.colorScheme.primary
        bin.confidence == EcoSpeedConfidence.MEDIUM -> Color(0xFF38BDF8)
        else -> Color(0xFFFF9500)
    }

    Column(verticalArrangement = Arrangement.spacedBy(3.dp)) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically
        ) {
            Text(
                text = bin.label,
                fontSize = 11.5.sp,
                fontWeight = if (isOptimal) FontWeight.Bold else FontWeight.Medium,
                fontFamily = FontFamily.Monospace,
                color = if (isOptimal) Color(0xFF00B894) else MaterialTheme.colorScheme.onSurface,
                modifier = Modifier.width(86.dp)
            )
            Box(
                modifier = Modifier
                    .weight(1f)
                    .height(10.dp)
                    .clip(RoundedCornerShape(999.dp))
                    .background(MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.65f))
            ) {
                Box(
                    modifier = Modifier
                        .fillMaxWidth(ratio)
                        .height(10.dp)
                        .clip(RoundedCornerShape(999.dp))
                        .background(barColor)
                )
            }
            Spacer(Modifier.width(8.dp))
            Text(
                text = String.format(Locale.US, "%.1f Wh/km", rate),
                fontSize = 11.5.sp,
                fontWeight = FontWeight.SemiBold,
                fontFamily = FontFamily.Monospace,
                color = MaterialTheme.colorScheme.onSurface
            )
        }
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.SpaceBetween
        ) {
            val iqText = if (bin.p25WhPerKm != null && bin.p75WhPerKm != null) {
                String.format(Locale.US, "P25–P75: %.1f–%.1f", bin.p25WhPerKm, bin.p75WhPerKm)
            } else {
                String.format(Locale.US, "%.2f km · %d 趟", bin.distanceKm, bin.tripCount)
            }
            Text(
                text = iqText,
                fontSize = 10.sp,
                fontFamily = FontFamily.Monospace,
                color = MaterialTheme.colorScheme.onSurfaceVariant
            )
            Text(
                text = "${bin.confidence.displayLabel}${if (isOptimal) " · 最省电" else ""}",
                fontSize = 10.sp,
                fontWeight = if (isOptimal) FontWeight.SemiBold else FontWeight.Normal,
                color = if (isOptimal) Color(0xFF00B894) else MaterialTheme.colorScheme.onSurfaceVariant
            )
        }
    }
}
