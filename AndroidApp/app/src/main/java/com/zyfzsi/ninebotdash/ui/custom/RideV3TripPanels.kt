// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.ui.custom

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.BarChart
import androidx.compose.material.icons.filled.ChevronRight
import androidx.compose.material.icons.filled.Map
import androidx.compose.material.icons.filled.Pause
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material.icons.filled.Replay
import androidx.compose.material.icons.filled.Share
import androidx.compose.material.icons.filled.Shield
import androidx.compose.material.icons.filled.Tune
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.FilterChip
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Slider
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableDoubleStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.draw.drawWithCache
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.zyfzsi.ninebotdash.core.custom.OdometerCalibrationConstants
import com.zyfzsi.ninebotdash.core.custom.OdometerCalibrationReport
import com.zyfzsi.ninebotdash.core.custom.OdometerCrossCheckCredibility
import com.zyfzsi.ninebotdash.core.custom.RideAnalyticsTrip
import com.zyfzsi.ninebotdash.core.custom.RideBatteryAnalyzer
import com.zyfzsi.ninebotdash.core.custom.RideBatteryConfig
import com.zyfzsi.ninebotdash.core.custom.RideBatteryLongTermHealthSummary
import com.zyfzsi.ninebotdash.core.custom.RideBatteryReport
import com.zyfzsi.ninebotdash.core.custom.RideCellDeltaCategory
import com.zyfzsi.ninebotdash.core.custom.RideBatterySnapshotResolver
import com.zyfzsi.ninebotdash.core.custom.RideBehaviorAnalysis
import com.zyfzsi.ninebotdash.core.custom.RideBehaviorAnalyzer
import com.zyfzsi.ninebotdash.core.custom.RideChartDownsampler
import com.zyfzsi.ninebotdash.core.custom.RideChartMetricKind
import com.zyfzsi.ninebotdash.core.custom.RideChartSampleRow
import com.zyfzsi.ninebotdash.core.custom.RideCommonRouteCluster
import com.zyfzsi.ninebotdash.core.custom.RideDataQualityAnalyzer
import com.zyfzsi.ninebotdash.core.custom.RideDataQualityReport
import com.zyfzsi.ninebotdash.core.custom.RideEventTimelineBuilder
import com.zyfzsi.ninebotdash.core.custom.RideHistoryAnalyzer
import com.zyfzsi.ninebotdash.core.custom.RideHistoryPeriod
import com.zyfzsi.ninebotdash.core.custom.RideHistoryStatsReport
import com.zyfzsi.ninebotdash.core.custom.RidePlaybackEngine
import com.zyfzsi.ninebotdash.core.custom.RidePowerEnergyAnalyzer
import com.zyfzsi.ninebotdash.core.custom.RidePowerEnergyReport
import com.zyfzsi.ninebotdash.core.custom.RideProAnalyticsReport
import com.zyfzsi.ninebotdash.core.custom.RideProAnalyzer
import com.zyfzsi.ninebotdash.core.custom.RideSharePrivacyHelper
import com.zyfzsi.ninebotdash.core.custom.RideSplitAnalyzer
import com.zyfzsi.ninebotdash.core.custom.RideSplitReport
import com.zyfzsi.ninebotdash.core.custom.RideTimelineEvent
import com.zyfzsi.ninebotdash.core.custom.RideTripBatteryCapacitySnapshot
import com.zyfzsi.ninebotdash.core.custom.RideTripSidecarMetadata
import com.zyfzsi.ninebotdash.custom.AmapHDTileFetcher
import com.zyfzsi.ninebotdash.custom.CustomFeatureStore
import com.zyfzsi.ninebotdash.custom.RecordedTrip
import com.zyfzsi.ninebotdash.custom.toCoreTrip
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.util.Locale
import java.util.TimeZone
import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/**
 * Aggregated Ride V3 offline analytics snapshot for a single trip, computed off the main thread.
 */
data class RideV3TripDetailBundle(
    val coreTrip: RideAnalyticsTrip,
    val behavior: RideBehaviorAnalysis,
    val powerEnergy: RidePowerEnergyReport,
    val splits: RideSplitReport,
    val battery: RideBatteryReport,
    val pro: RideProAnalyticsReport,
    val quality: RideDataQualityReport,
    val timeline: List<RideTimelineEvent>,
    val chartRows: List<RideChartSampleRow>,
    val historicalSnapshot: RideTripBatteryCapacitySnapshot?
)

/**
 * Computes all Ride V3 single-trip analytics off the main thread.
 * Uses strictly the trip's historical sidecar battery snapshot (V3-03), never falling back to live settings.
 */
suspend fun computeRideV3TripDetailBundle(
    engine: RidePlaybackEngine,
    sidecarMeta: RideTripSidecarMetadata
): RideV3TripDetailBundle = withContext(Dispatchers.Default) {
    val coreTrip = engine.trip
    val histSnap = RideBatterySnapshotResolver.resolvedHistoricalCapacity(sidecarMeta)
    val behavior = RideBehaviorAnalyzer.analyze(coreTrip)
    val powerEnergy = RidePowerEnergyAnalyzer.analyze(coreTrip)
    val splits = RideSplitAnalyzer.analyze(coreTrip)
    val batteryConfig = RideBatteryConfig.create(confirmedCapacityAh = histSnap?.capacityAh)
    val battery = RideBatteryAnalyzer.analyze(coreTrip, batteryConfig)
    val pro = RideProAnalyzer.analyze(coreTrip, nominalPackWh = histSnap?.nominalWh)
    val quality = RideDataQualityAnalyzer.analyze(coreTrip, powerEnergy, battery)
    val timeline = RideEventTimelineBuilder.build(coreTrip, behavior, powerEnergy, battery, pro)
    val chartRows = RideChartDownsampler.buildRows(coreTrip.trackPoints, coreTrip.segmentStartIndices)
    RideV3TripDetailBundle(
        coreTrip = coreTrip,
        behavior = behavior,
        powerEnergy = powerEnergy,
        splits = splits,
        battery = battery,
        pro = pro,
        quality = quality,
        timeline = timeline,
        chartRows = chartRows,
        historicalSnapshot = histSnap
    )
}

/**
 * V3-06: Dual-curve downsampled telemetry chart preserving per-bucket primary/secondary extrema and gap breaks.
 */
@Composable
fun RideV3DualCurveCard(rows: List<RideChartSampleRow>, onCursor: (Int) -> Unit) {
    var primaryMetric by remember { mutableStateOf(RideChartMetricKind.SPEED) }
    var secondaryMetric by remember { mutableStateOf<RideChartMetricKind?>(RideChartMetricKind.POWER) }

    val primaryOptions = listOf(
        RideChartMetricKind.SPEED,
        RideChartMetricKind.POWER,
        RideChartMetricKind.VOLTAGE,
        RideChartMetricKind.CELL_DELTA,
        RideChartMetricKind.ALTITUDE
    )
    val secondaryOptions = listOf<RideChartMetricKind?>(
        RideChartMetricKind.POWER,
        RideChartMetricKind.SPEED,
        RideChartMetricKind.CURRENT,
        RideChartMetricKind.SOC,
        null
    )

    val primarySeries = chartSeries(rows, primaryMetric)
    val secondarySeries = chartSeries(rows, secondaryMetric)

    Card(
        modifier = Modifier.fillMaxWidth(),
        shape = RoundedCornerShape(16.dp),
        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surface)
    ) {
        Column(modifier = Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Row(modifier = Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Text("双轴遥测曲线 (V3)", fontWeight = FontWeight.SemiBold, fontSize = 15.sp, modifier = Modifier.weight(1f))
                Text(
                    text = "${primarySeries.size} 采样点",
                    fontSize = 11.sp,
                    fontFamily = FontFamily.Monospace,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
            }

            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .horizontalScroll(rememberScrollState()),
                horizontalArrangement = Arrangement.spacedBy(6.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                Text("主轴:", fontSize = 11.sp, color = Color(0xFF0A84FF), fontWeight = FontWeight.SemiBold)
                primaryOptions.forEach { m ->
                    FilterChip(
                        selected = primaryMetric == m,
                        onClick = { primaryMetric = m },
                        label = { Text(m.title, fontSize = 11.sp) }
                    )
                }
            }

            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .horizontalScroll(rememberScrollState()),
                horizontalArrangement = Arrangement.spacedBy(6.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                Text("副轴:", fontSize = 11.sp, color = Color(0xFFFF9500), fontWeight = FontWeight.SemiBold)
                secondaryOptions.forEach { m ->
                    FilterChip(
                        selected = secondaryMetric == m,
                        onClick = { secondaryMetric = m },
                        label = { Text(m?.title ?: "关闭", fontSize = 11.sp) }
                    )
                }
            }

            val pVals = remember(primarySeries, primaryMetric) {
                primarySeries.mapNotNull { it.values[primaryMetric] }
            }
            val sVals = remember(secondarySeries, secondaryMetric) {
                val m = secondaryMetric ?: return@remember emptyList<Double>()
                secondarySeries.mapNotNull { it.values[m] }
            }

            if (pVals.size < 2) {
                Text(
                    text = "当前维度暂无足够连续样本绘制曲线。",
                    fontSize = 12.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
            } else {
                val maxElapsed = max(1.0, rows.lastOrNull()?.elapsedSec ?: 1.0)
                val pMin = pVals.minOrNull() ?: 0.0
                val pMax = max(pMin + 1e-3, pVals.maxOrNull() ?: 1.0)
                val sMin = sVals.minOrNull() ?: 0.0
                val sMax = max(sMin + 1e-3, sVals.maxOrNull() ?: 1.0)

                Box(
                    modifier = Modifier
                        .fillMaxWidth()
                        .height(170.dp)
                        .clip(RoundedCornerShape(12.dp))
                        .background(Color(0xFF0D111A))
                ) {
                    Canvas(modifier = Modifier.fillMaxSize().graphicsLayer()) {
                        val padX = 12.dp.toPx()
                        val padY = 16.dp.toPx()
                        val w = (size.width - padX * 2f).coerceAtLeast(1f)
                        val h = (size.height - padY * 2f).coerceAtLeast(1f)

                        val gridColor = Color.White.copy(alpha = 0.08f)
                        for (g in 0..3) {
                            val gy = padY + h * (g / 3f)
                            drawLine(gridColor, Offset(padX, gy), Offset(size.width - padX, gy), strokeWidth = 1f)
                        }

                        fun drawSeries(
                            series: List<RideChartSampleRow>,
                            metric: RideChartMetricKind,
                            vMin: Double,
                            vMax: Double,
                            color: Color,
                            strokeDp: Float
                        ) {
                            var prevOffset: Offset? = null
                            for (row in series) {
                                val v = row.values[metric]
                                if (v == null) {
                                    prevOffset = null
                                    continue
                                }
                                val x = padX + ((row.elapsedSec / maxElapsed).coerceIn(0.0, 1.0).toFloat() * w)
                                val normY = ((v - vMin) / (vMax - vMin)).coerceIn(0.0, 1.0).toFloat()
                                val y = padY + (1f - normY) * h
                                val cur = Offset(x, y)
                                val p = prevOffset
                                if (p != null && !row.isGapBreakBefore) {
                                    drawLine(color, p, cur, strokeWidth = strokeDp.dp.toPx(), cap = StrokeCap.Round)
                                }
                                prevOffset = cur
                            }
                        }

                        val secM = secondaryMetric
                        if (secM != null && sVals.size >= 2) {
                            drawSeries(secondarySeries, secM, sMin, sMax, Color(0xFFFF9500).copy(alpha = 0.78f), 1.8f)
                        }
                        drawSeries(primarySeries, primaryMetric, pMin, pMax, Color(0xFF0A84FF), 2.4f)
                    }
                    TripChartCursor(rows, maxElapsed, primaryMetric, secondaryMetric, onCursor)

                    Text(
                        text = String.format(Locale.US, "%s %.1f..%.1f %s", primaryMetric.title, pMin, pMax, primaryMetric.unit),
                        fontSize = 10.sp,
                        fontFamily = FontFamily.Monospace,
                        color = Color(0xFF64B5FF),
                        modifier = Modifier
                            .align(Alignment.TopStart)
                            .padding(6.dp)
                    )
                    val secM = secondaryMetric
                    if (secM != null && sVals.size >= 2) {
                        Text(
                            text = String.format(Locale.US, "%s %.1f..%.1f %s", secM.title, sMin, sMax, secM.unit),
                            fontSize = 10.sp,
                            fontFamily = FontFamily.Monospace,
                            color = Color(0xFFFFB74D),
                            modifier = Modifier
                                .align(Alignment.TopEnd)
                                .padding(6.dp)
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun chartSeries(rows: List<RideChartSampleRow>, metric: RideChartMetricKind?): List<RideChartSampleRow> {
    if (metric == null) return emptyList()
    if (rows.size <= 220) return rows
    var result by remember(rows, metric) { mutableStateOf<List<RideChartSampleRow>>(emptyList()) }
    LaunchedEffect(rows, metric) {
        result = withContext(Dispatchers.Default) {
            RideChartDownsampler.downsamplePreservingExtrema(rows, metric, maxPoints = 220)
        }
    }
    return result
}

@Composable
private fun TripChartCursor(
    rows: List<RideChartSampleRow>, maxElapsed: Double, primary: RideChartMetricKind,
    secondary: RideChartMetricKind?, onCursor: (Int) -> Unit
) {
    var index by remember(rows) { mutableIntStateOf(-1) }
    val callback by androidx.compose.runtime.rememberUpdatedState(onCursor)
    fun select(x: Float, width: Int, padding: Float) {
        val elapsed = ((x - padding) / (width - 2 * padding).coerceAtLeast(1f)).coerceIn(0f, 1f) * maxElapsed
        val hit = rows.binarySearchBy(elapsed) { it.elapsedSec }
        val right = -hit - 1
        val next = when {
            hit >= 0 -> hit
            right == 0 -> 0
            right >= rows.size -> rows.lastIndex
            elapsed - rows[right - 1].elapsedSec < rows[right].elapsedSec - elapsed -> right - 1
            else -> right
        }
        if (next != index) {
            index = next
            callback(next)
        }
    }
    Box(Modifier.fillMaxSize()
        .pointerInput(rows) { detectTapGestures { select(it.x, size.width, 12.dp.toPx()) } }
        .pointerInput(rows) {
            detectHorizontalDragGestures { change, _ -> select(change.position.x, size.width, 12.dp.toPx()) }
        }
    ) {
        val row = rows.getOrNull(index) ?: return@Box
        Canvas(Modifier.fillMaxSize()) {
            val pad = 12.dp.toPx()
            val x = pad + (row.elapsedSec / maxElapsed).toFloat() * (size.width - 2 * pad)
            drawLine(Color.White, Offset(x, 0f), Offset(x, size.height), 1.dp.toPx())
        }
        fun label(metric: RideChartMetricKind): String {
            val value = row.values[metric]?.let { String.format(Locale.US, "%.1f", it) } ?: "--"
            return "${metric.title} $value ${metric.unit}"
        }
        Text(
            TripFormatUtils.formatDuration(row.elapsedSec) + "  " + label(primary) +
                (secondary?.let { "  " + label(it) } ?: ""),
            color = Color.White, fontSize = 11.sp,
            modifier = Modifier.align(Alignment.BottomCenter).background(Color.Black.copy(alpha = 0.8f)).padding(4.dp)
        )
    }
}

private enum class RideV3DetailTab(val label: String) {
    BEHAVIOR("行为/停顿"),
    POWER_COST("功率/电费"),
    SPLITS("分段 1km"),
    BATTERY("电池/快照"),
    PRO("专业分析"),
    QUALITY("质量/事件")
}

@Composable
fun RideV3AnalyticsTabsCard(bundle: RideV3TripDetailBundle) {
    var selectedTab by remember { mutableStateOf(RideV3DetailTab.BEHAVIOR) }

    Card(
        modifier = Modifier.fillMaxWidth(),
        shape = RoundedCornerShape(16.dp),
        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surface)
    ) {
        Column(modifier = Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Row(modifier = Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Text("Ride V3 深度复盘分析", fontWeight = FontWeight.SemiBold, fontSize = 15.sp, modifier = Modifier.weight(1f))
                Surface(
                    shape = RoundedCornerShape(999.dp),
                    color = MaterialTheme.colorScheme.primaryContainer.copy(alpha = 0.65f)
                ) {
                    Text(
                        text = bundle.quality.grade.label,
                        fontSize = 10.sp,
                        fontWeight = FontWeight.SemiBold,
                        color = MaterialTheme.colorScheme.onPrimaryContainer,
                        modifier = Modifier.padding(horizontal = 8.dp, vertical = 3.dp)
                    )
                }
            }

            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .horizontalScroll(rememberScrollState()),
                horizontalArrangement = Arrangement.spacedBy(6.dp)
            ) {
                RideV3DetailTab.entries.forEach { tab ->
                    FilterChip(
                        selected = selectedTab == tab,
                        onClick = { selectedTab = tab },
                        label = { Text(tab.label, fontSize = 12.sp) }
                    )
                }
            }

            when (selectedTab) {
                RideV3DetailTab.BEHAVIOR -> BehaviorPanel(bundle.behavior)
                RideV3DetailTab.POWER_COST -> PowerCostPanel(bundle.powerEnergy)
                RideV3DetailTab.SPLITS -> SplitsPanel(bundle.splits)
                RideV3DetailTab.BATTERY -> BatteryPanel(bundle.battery, bundle.historicalSnapshot, bundle.pro.cellDeltaCategory)
                RideV3DetailTab.PRO -> ProAnalyticsPanel(bundle.pro)
                RideV3DetailTab.QUALITY -> QualityTimelinePanel(bundle.quality, bundle.timeline)
            }
        }
    }
}

@Composable
private fun BehaviorPanel(b: RideBehaviorAnalysis) {
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        V3StatRow(
            "有效移动时长" to TripFormatUtils.formatDuration(b.effectiveMovingDurationSec),
            "有效停顿时长" to TripFormatUtils.formatDuration(b.effectiveStoppedDurationSec)
        )
        V3StatRow(
            "确认停车次数" to "${b.stopCount} 次",
            "最长连续骑行" to String.format(Locale.US, "%.2f km", b.longestContinuousRideDistanceKm)
        )
        V3StatRow(
            "速度 P50 / P85" to "${b.speedP50Kmh?.let { String.format(Locale.US, "%.1f", it) } ?: "--"} / ${b.speedP85Kmh?.let { String.format(Locale.US, "%.1f", it) } ?: "--"} km/h",
            "速度 P95 / 覆盖率" to "${b.speedP95Kmh?.let { String.format(Locale.US, "%.1f", it) } ?: "--"} km/h · ${(b.dataCoverageRatio * 100.0).roundToInt()}%"
        )
        val activeZones = b.speedZones.filter { it.durationSec >= 1.0 }
        if (activeZones.isNotEmpty()) {
            Text("速度区间分布", fontSize = 12.sp, fontWeight = FontWeight.SemiBold, color = MaterialTheme.colorScheme.onSurfaceVariant)
            activeZones.forEach { z ->
                Row(modifier = Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                    Text(speedZoneLabel(z.zone.rawValue), fontSize = 11.5.sp, modifier = Modifier.width(86.dp))
                    Text(
                        text = String.format(Locale.US, "%s (%.0f%%) · %.2f km", TripFormatUtils.formatDuration(z.durationSec), z.timeRatio * 100.0, z.distanceKm),
                        fontSize = 11.5.sp,
                        fontFamily = FontFamily.Monospace,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                }
            }
        }
    }
}

@Composable
private fun PowerCostPanel(r: RidePowerEnergyReport) {
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        V3StatRow(
            "放电均功率" to (r.power.avgDischargePowerWatts?.let { "${it.roundToInt()} W" } ?: "--"),
            "净平均功率" to (r.power.avgNetPowerWatts?.let { "${it.roundToInt()} W" } ?: "--")
        )
        V3StatRow(
            "动能回收占比" to (r.energy.regenRatio?.let { String.format(Locale.US, "%.1f%%", it * 100.0) } ?: "--"),
            "回充等效里程" to (r.energy.regenEquivalentDistanceKm?.let { String.format(Locale.US, "+%.2f km", it) } ?: "--")
        )
        V3StatRow(
            "净耗电 / 百公里" to "${r.energy.netWh?.let { String.format(Locale.US, "%.0f Wh", it) } ?: "--"} · ${r.energy.kwhPer100Km?.let { String.format(Locale.US, "%.2f kWh", it) } ?: "--"}",
            "估算充电电费" to (r.electricityCost.gridSideCost?.let { String.format(Locale.US, "¥%.2f", it) } ?: "--")
        )
        val peaks = r.power.sustainedPeaks.filter { it.averageWatts != null }
        if (peaks.isNotEmpty()) {
            Text("持续峰值功率窗口", fontSize = 12.sp, fontWeight = FontWeight.SemiBold, color = MaterialTheme.colorScheme.onSurfaceVariant)
            Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                peaks.forEach { pk ->
                    Surface(
                        modifier = Modifier.weight(1f),
                        shape = RoundedCornerShape(10.dp),
                        color = MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.45f)
                    ) {
                        Column(
                            modifier = Modifier.padding(vertical = 6.dp, horizontal = 4.dp),
                            horizontalAlignment = Alignment.CenterHorizontally
                        ) {
                            Text("${pk.windowSec.roundToInt()}s", fontSize = 10.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
                            Text("${pk.averageWatts?.roundToInt() ?: 0}W", fontSize = 12.sp, fontWeight = FontWeight.Bold, fontFamily = FontFamily.Monospace)
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun SplitsPanel(report: RideSplitReport) {
    if (report.segments.isEmpty()) {
        Text("无足够连续轨迹分段数据。", fontSize = 12.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
        return
    }
    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
        report.segments.take(20).forEach { seg ->
            Surface(
                shape = RoundedCornerShape(10.dp),
                color = MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.4f),
                modifier = Modifier.fillMaxWidth()
            ) {
                Row(
                    modifier = Modifier.padding(horizontal = 10.dp, vertical = 8.dp),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Text(
                        text = if (seg.isPartialTail) String.format(Locale.US, "#%d (%.2fkm)", seg.index, seg.actualDistanceKm) else "#${seg.index} km",
                        fontSize = 12.sp,
                        fontWeight = FontWeight.Bold,
                        fontFamily = FontFamily.Monospace,
                        modifier = Modifier.width(86.dp)
                    )
                    Text(
                        text = String.format(
                            Locale.US,
                            "%.1f km/h · %s · %s",
                            seg.avgSpeedKmh ?: 0.0,
                            seg.whPerKm?.let { String.format(Locale.US, "%.1f Wh/km", it) } ?: "-- Wh/km",
                            seg.elevationGainMeters?.let { String.format(Locale.US, "+%.0fm", it) } ?: ""
                        ),
                        fontSize = 11.5.sp,
                        fontFamily = FontFamily.Monospace,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis
                    )
                }
            }
        }
        if (report.segments.size > 20) {
            Text("仅展示前 20 段（共 ${report.segments.size} 段）", fontSize = 11.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
}

@Composable
private fun BatteryPanel(
    b: RideBatteryReport,
    histSnap: RideTripBatteryCapacitySnapshot?,
    cellDeltaCategory: RideCellDeltaCategory
) {
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Surface(
            shape = RoundedCornerShape(10.dp),
            color = MaterialTheme.colorScheme.secondaryContainer.copy(alpha = 0.45f),
            modifier = Modifier.fillMaxWidth()
        ) {
            Column(modifier = Modifier.padding(10.dp), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text("本趟绑定电池快照（历史冻结，不随当前配置漂移）", fontSize = 11.sp, fontWeight = FontWeight.SemiBold)
                Text(
                    text = histSnap?.label ?: "未绑定可信在线 BMS 容量快照（C 率与长期循环已按规则门控）",
                    fontSize = 11.5.sp,
                    fontFamily = FontFamily.Monospace,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
            }
        }
        V3StatRow(
            "电压 最低 / 最高" to "${b.voltage.minVoltageV?.let { String.format(Locale.US, "%.1f", it) } ?: "--"} / ${b.voltage.maxVoltageV?.let { String.format(Locale.US, "%.1f", it) } ?: "--"} V",
            "起止压降 / 均压" to "${b.voltage.voltageDropV?.let { String.format(Locale.US, "%.1fV", it) } ?: "--"} / ${b.voltage.avgVoltageV?.let { String.format(Locale.US, "%.1fV", it) } ?: "--"}"
        )
        V3StatRow(
            "压差 均值 / P95" to "${b.cellDelta.avgCellDeltaMv?.let { String.format(Locale.US, "%.0f", it) } ?: "--"} / ${b.cellDelta.p95CellDeltaMv?.let { String.format(Locale.US, "%.0f", it) } ?: "--"} mV",
            "压差 峰值" to ((b.cellDelta.summaryMaxCellDeltaMv ?: b.cellDelta.maxCellDeltaMv)?.let { "$it mV" } ?: "--")
        )
        when (cellDeltaCategory) {
            RideCellDeltaCategory.SUSTAINED -> Text("压差持续异常：至少 3 次独立读数 ≥ 50 mV，跨度至少 4 秒。", fontSize = 12.sp)
            RideCellDeltaCategory.SPIKE -> Text("压差尖峰：峰值 ≥ 50 mV，尚不能确认持续异常。", fontSize = 12.sp)
            RideCellDeltaCategory.NONE -> Unit
        }
        V3StatRow(
            "放电均 C 率" to (b.cRate.avgDischargeCRate?.let { String.format(Locale.US, "%.2f C", it) } ?: "--"),
            "峰值放电 C 率" to (b.cRate.peakDischargeCRate?.let { String.format(Locale.US, "%.2f C", it) } ?: "--")
        )
    }
}

@Composable
private fun ProAnalyticsPanel(pro: RideProAnalyticsReport) {
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        val accelValid = pro.accelerationSplits.filter { it.bestTimeSec != null }
        if (accelValid.isNotEmpty()) {
            Text("加速分段最佳成绩", fontSize = 12.sp, fontWeight = FontWeight.SemiBold, color = MaterialTheme.colorScheme.onSurfaceVariant)
            Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                pro.accelerationSplits.forEach { sp ->
                    Surface(
                        modifier = Modifier.weight(1f),
                        shape = RoundedCornerShape(10.dp),
                        color = MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.45f)
                    ) {
                        Column(
                            modifier = Modifier.padding(vertical = 6.dp, horizontal = 4.dp),
                            horizontalAlignment = Alignment.CenterHorizontally
                        ) {
                            Text(sp.id, fontSize = 10.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
                            Text(
                                text = sp.bestTimeSec?.let { String.format(Locale.US, "%.1fs", it) } ?: "--",
                                fontSize = 12.sp,
                                fontWeight = FontWeight.Bold,
                                fontFamily = FontFamily.Monospace
                            )
                        }
                    }
                }
            }
        }
        val harshAccel = pro.harshEvents.count { it.kind == com.zyfzsi.ninebotdash.core.custom.RideHarshEvent.Kind.HARSH_ACCELERATION }
        val harshBrake = pro.harshEvents.count { it.kind == com.zyfzsi.ninebotdash.core.custom.RideHarshEvent.Kind.HARSH_BRAKING }
        V3StatRow(
            "急加速 / 急减速" to "$harshAccel / $harshBrake 次",
            "稳态巡航均耗" to (pro.cruiseRange.stableCruiseWhPerKm?.let { String.format(Locale.US, "%.1f Wh/km", it) } ?: "--")
        )
        V3StatRow(
            "满电续航估算" to (pro.cruiseRange.fullChargeRangeEstimateKm?.let { String.format(Locale.US, "%.0f km", it) } ?: "--"),
            "估算内阻 (mΩ)" to (pro.internalResistance.estimatedResistanceMilliOhm?.let { String.format(Locale.US, "%.0f mΩ", it) } ?: "--")
        )
        Text(
            text = pro.internalResistance.disclaimer,
            fontSize = 10.5.sp,
            color = MaterialTheme.colorScheme.onSurfaceVariant
        )
    }
}

@Composable
private fun QualityTimelinePanel(q: RideDataQualityReport, timeline: List<RideTimelineEvent>) {
    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
        V3StatRow(
            "GPS 有效率" to String.format(Locale.US, "%.0f%%", q.validGpsRatio * 100.0),
            "功率 / 电压覆盖" to String.format(Locale.US, "%.0f%% / %.0f%%", q.powerCoverageRatio * 100.0, q.voltageCoverageRatio * 100.0)
        )
        q.notes.forEach { n ->
            Text("• $n", fontSize = 11.5.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        if (timeline.isNotEmpty()) {
            HorizontalDivider(modifier = Modifier.padding(vertical = 4.dp))
            Text("关键事件时间线", fontSize = 12.sp, fontWeight = FontWeight.SemiBold, color = MaterialTheme.colorScheme.onSurfaceVariant)
            timeline.take(10).forEach { ev ->
                Row(modifier = Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                    Text(
                        text = TripFormatUtils.formatDuration(ev.elapsedSec),
                        fontSize = 11.sp,
                        fontFamily = FontFamily.Monospace,
                        color = MaterialTheme.colorScheme.primary,
                        modifier = Modifier.width(56.dp)
                    )
                    Text(ev.title, fontSize = 11.5.sp, fontWeight = FontWeight.Medium, modifier = Modifier.width(84.dp))
                    Text(ev.detail, fontSize = 11.5.sp, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1, overflow = TextOverflow.Ellipsis)
                }
            }
        }
    }
}

/**
 * V3-05: Independent-clock offline numeric playback panel with segmented route polyline canvas.
 */
@Composable
internal fun RideV3OfflinePlaybackCard(engine: RidePlaybackEngine, projection: RouteProjection) {
    val coreTrip = engine.trip
    var elapsedSec by remember(coreTrip.id) { mutableDoubleStateOf(0.0) }
    var isPlaying by remember(coreTrip.id) { mutableStateOf(false) }
    var speedMultiplier by remember(coreTrip.id) { mutableIntStateOf(2) }

    LaunchedEffect(isPlaying, speedMultiplier, engine) {
        if (!isPlaying || !engine.isPlayable) return@LaunchedEffect
        var lastTick = android.os.SystemClock.elapsedRealtime()
        while (isPlaying) {
            delay(100L)
            val tick = android.os.SystemClock.elapsedRealtime()
            val next = elapsedSec + (tick - lastTick) * speedMultiplier / 1000.0
            lastTick = tick
            if (next >= engine.totalDurationSec) {
                elapsedSec = engine.totalDurationSec
                isPlaying = false
            } else {
                elapsedSec = next
            }
        }
    }

    val frame = remember(engine, elapsedSec) { engine.frame(elapsedSec) }

    Card(
        modifier = Modifier.fillMaxWidth(),
        shape = RoundedCornerShape(16.dp),
        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surface)
    ) {
        Column(modifier = Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Row(modifier = Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Text("离线数值回放 (独立时钟)", fontWeight = FontWeight.SemiBold, fontSize = 15.sp, modifier = Modifier.weight(1f))
                Text(
                    text = "${TripFormatUtils.formatDuration(frame.elapsedSec)} / ${TripFormatUtils.formatDuration(engine.totalDurationSec)}",
                    fontSize = 11.5.sp,
                    fontFamily = FontFamily.Monospace,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
            }

            if (!engine.isPlayable) {
                Text("当前行程缺少可回放轨迹点。", fontSize = 12.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
                return@Column
            }

            // Segmented route polyline canvas (V3-05: never bridges telemetry gaps)
            if (engine.routeCoordinateSegments.isNotEmpty()) {
                Box(Modifier.fillMaxWidth().height(140.dp).clip(RoundedCornerShape(12.dp)).background(Color(0xFF0D111A))) {
                    PlaybackRouteLayer(engine, projection)
                    Canvas(Modifier.fillMaxSize()) {
                        val lat = frame.lastKnownLatitude ?: return@Canvas
                        val lon = frame.lastKnownLongitude ?: return@Canvas
                        val center = projection.Viewport(size, 16.dp.toPx()).offset(lat, lon)
                        drawCircle(Color.White, 6.dp.toPx(), center)
                        drawCircle(if (frame.hasValidCoordinate) Color(0xFF34C759) else Color(0xFFFF9500), 4.dp.toPx(), center)
                    }
                }
            }

            if (frame.isTelemetryGap) {
                Surface(
                    shape = RoundedCornerShape(10.dp),
                    color = Color(0xFFFF9500).copy(alpha = 0.16f),
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Text(
                        text = String.format(
                            Locale.US,
                            if (frame.isSegmentBreak) "行程分段（跨度 %.1f 秒）：已截断插值" else
                                "遥测缺口（跨度 %.1f 秒）：已截断插值，不伪造车速/功率/坐标",
                            frame.gapDurationSec ?: 0.0
                        ),
                        fontSize = 11.5.sp,
                        color = Color(0xFFFF9500),
                        modifier = Modifier.padding(horizontal = 10.dp, vertical = 7.dp)
                    )
                }
            }

            V3StatRow(
                "回放车速" to if (frame.isTelemetryGap) "--" else String.format(Locale.US, "%.1f km/h", frame.speedKmh),
                "回放功率" to (frame.powerWatts?.let { "${it.roundToInt()} W" } ?: "--")
            )
            V3StatRow(
                "电压 / SOC" to "${frame.voltageV?.let { String.format(Locale.US, "%.1fV", it) } ?: "--"} / ${frame.socPercent?.let { "$it%" } ?: "--"}",
                "累计里程" to String.format(Locale.US, "%.2f km", frame.distanceKm)
            )

            Slider(
                value = elapsedSec.toFloat().coerceIn(0f, max(0.01f, engine.totalDurationSec.toFloat())),
                onValueChange = {
                    isPlaying = false
                    elapsedSec = it.toDouble()
                },
                valueRange = 0f..max(0.01f, engine.totalDurationSec.toFloat())
            )

            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                FilledTonalButton(
                    onClick = {
                        if (elapsedSec >= engine.totalDurationSec) elapsedSec = 0.0
                        isPlaying = !isPlaying
                    }
                ) {
                    Icon(if (isPlaying) Icons.Default.Pause else Icons.Default.PlayArrow, contentDescription = null, modifier = Modifier.size(16.dp))
                    Spacer(Modifier.width(4.dp))
                    Text(if (isPlaying) "暂停" else "播放", fontSize = 12.sp)
                }
                FilledTonalButton(
                    onClick = {
                        isPlaying = false
                        elapsedSec = 0.0
                    }
                ) {
                    Icon(Icons.Default.Replay, contentDescription = null, modifier = Modifier.size(16.dp))
                }
                Spacer(Modifier.weight(1f))
                listOf(1, 2, 4, 8).forEach { mult ->
                    FilterChip(
                        selected = speedMultiplier == mult,
                        onClick = { speedMultiplier = mult },
                        label = { Text("${mult}x", fontSize = 11.sp) }
                    )
                }
            }
        }
    }
}

@Composable
private fun PlaybackRouteLayer(engine: RidePlaybackEngine, projection: RouteProjection) {
    val layer = remember(engine, projection) {
        Modifier.fillMaxSize().graphicsLayer().drawWithCache {
            val viewport = projection.Viewport(size, 16.dp.toPx())
            val path = androidx.compose.ui.graphics.Path()
            for (segment in engine.routeCoordinateSegments) {
                for ((i, point) in segment.withIndex()) {
                    val offset = viewport.offset(point.first, point.second)
                    if (i == 0) path.moveTo(offset.x, offset.y) else path.lineTo(offset.x, offset.y)
                }
            }
            val stroke = androidx.compose.ui.graphics.drawscope.Stroke(3.dp.toPx(), cap = StrokeCap.Round)
            onDrawBehind { drawPath(path, Color(0xFF32D2FF), style = stroke) }
        }
    }
    Spacer(layer)
}

@Composable
private fun SegmentedRouteCanvas(
    segments: List<List<Pair<Double, Double>>>,
    cursorLat: Double?,
    cursorLon: Double?,
    isGap: Boolean,
    modifier: Modifier = Modifier
) {
    val allPts = remember(segments) { segments.flatten() }
    if (allPts.size < 2) return
    val projection = remember(allPts) {
        val avgLatRad = (allPts.sumOf { it.first } / allPts.size) * PI / 180.0
        val cosLat = cos(avgLatRad).coerceAtLeast(0.1)
        val xs = allPts.map { it.second * cosLat }
        val ys = allPts.map { it.first }
        Triple(
            Pair(xs.minOrNull() ?: 0.0, xs.maxOrNull() ?: 0.0),
            Pair(ys.minOrNull() ?: 0.0, ys.maxOrNull() ?: 0.0),
            cosLat
        )
    }

    Box(
        modifier = modifier
            .clip(RoundedCornerShape(12.dp))
            .background(Color(0xFF0D111A))
    ) {
        Canvas(modifier = Modifier.fillMaxSize()) {
            val pad = 16.dp.toPx()
            val drawW = (size.width - pad * 2f).coerceAtLeast(1f)
            val drawH = (size.height - pad * 2f).coerceAtLeast(1f)
            val (xRange, yRange, cosLat) = projection
            val spanX = max(1e-6, xRange.second - xRange.first)
            val spanY = max(1e-6, yRange.second - yRange.first)
            val scale = min(drawW / spanX.toFloat(), drawH / spanY.toFloat())
            val offX = pad + (drawW - spanX.toFloat() * scale) / 2f
            val offY = pad + (drawH - spanY.toFloat() * scale) / 2f

            fun toOffset(lat: Double, lon: Double): Offset {
                val x = offX + ((lon * cosLat - xRange.first).toFloat() * scale)
                val y = size.height - (offY + ((lat - yRange.first).toFloat() * scale))
                return Offset(x, y)
            }

            for (seg in segments) {
                for (i in 0 until seg.lastIndex) {
                    drawLine(
                        color = Color(0xFF32D2FF),
                        start = toOffset(seg[i].first, seg[i].second),
                        end = toOffset(seg[i + 1].first, seg[i + 1].second),
                        strokeWidth = 3.dp.toPx(),
                        cap = StrokeCap.Round
                    )
                }
            }

            if (cursorLat != null && cursorLon != null) {
                val c = toOffset(cursorLat, cursorLon)
                drawCircle(Color.White, radius = 6.dp.toPx(), center = c)
                drawCircle(if (isGap) Color(0xFFFF9500) else Color(0xFF34C759), radius = 4.dp.toPx(), center = c)
            }
        }
    }
}

/**
 * DIST-07: Single-trip odometer cross-check & independent multiplier calibration card.
 * Strictly hides full-trip diff and suggested multiplier when GPS coverage < 80% or full-trip diff is null,
 * and requires explicit AlertDialog confirmation before applying a suggested multiplier.
 */
@Composable
fun RideV3OdometerCalibrationCard(
    report: OdometerCalibrationReport,
    currentEffectiveMultiplier: Double,
    onApplySuggestedMultiplier: (Double) -> Unit
) {
    var pendingSuggestedMultiplier by remember { mutableStateOf<Double?>(null) }

    val credibilityColor = when (report.credibility) {
        OdometerCrossCheckCredibility.HIGH -> Color(0xFF34C759)
        OdometerCrossCheckCredibility.MEDIUM -> Color(0xFF0A84FF)
        OdometerCrossCheckCredibility.LOW -> Color(0xFFFF9500)
        OdometerCrossCheckCredibility.UNAVAILABLE -> MaterialTheme.colorScheme.onSurfaceVariant
    }

    Card(
        modifier = Modifier.fillMaxWidth(),
        shape = RoundedCornerShape(16.dp),
        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surface)
    ) {
        Column(modifier = Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Row(modifier = Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Icon(
                    Icons.Default.Tune,
                    contentDescription = null,
                    tint = MaterialTheme.colorScheme.primary,
                    modifier = Modifier.size(18.dp)
                )
                Spacer(Modifier.width(6.dp))
                Text(
                    text = "仪表里程交叉核验",
                    fontWeight = FontWeight.SemiBold,
                    fontSize = 15.sp,
                    modifier = Modifier.weight(1f)
                )
                Surface(
                    shape = RoundedCornerShape(999.dp),
                    color = credibilityColor.copy(alpha = 0.16f)
                ) {
                    Text(
                        text = report.credibility.displayLabel,
                        fontSize = 10.5.sp,
                        fontWeight = FontWeight.SemiBold,
                        color = credibilityColor,
                        modifier = Modifier.padding(horizontal = 8.dp, vertical = 3.dp)
                    )
                }
            }

            if (!report.isAvailable) {
                Text(
                    text = report.unavailableReason?.displayText ?: "当前行程缺少可用的车辆仪表里程快照。",
                    fontSize = 12.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
                V3StatRow(
                    "独立 GPS 里程" to String.format(Locale.US, "%.2f km", report.independentGpsKm),
                    "当前生效里程倍率" to String.format(Locale.US, "%.3fx", currentEffectiveMultiplier)
                )
            } else {
                V3StatRow(
                    "原车仪表里程" to (report.rawVehicleOdoKm?.let { String.format(Locale.US, "%.2f km", it) } ?: "--"),
                    "独立 GPS 里程" to String.format(Locale.US, "%.2f km", report.independentGpsKm)
                )
                V3StatRow(
                    "校准仪表里程" to (
                        report.calibratedVehicleOdoKm?.let {
                            String.format(Locale.US, "%.2f km (%.3fx)", it, report.appliedMultiplier ?: 1.0)
                        } ?: "--"
                    ),
                    "有效 GPS 覆盖率" to String.format(
                        Locale.US,
                        "%.0f%% (配对 %.0f%%)",
                        report.gpsCoverageRatio * 100.0,
                        report.pairedCoverageRatio * 100.0
                    )
                )

                val allowFullTripDiff =
                    report.gpsCoverageRatio >= OdometerCalibrationConstants.MIN_COVERAGE_FOR_FULL_TRIP_DIFF &&
                        report.rawDeltaVsGpsPercent != null

                if (allowFullTripDiff) {
                    val rawPct = report.rawDeltaVsGpsPercent ?: 0.0
                    val rawKm = report.rawDeltaVsGpsKm ?: 0.0
                    val calPct = report.calibratedDeltaVsGpsPercent ?: 0.0
                    val calKm = report.calibratedDeltaVsGpsKm ?: 0.0
                    V3StatRow(
                        "整趟原表偏差" to String.format(Locale.US, "%+.2f km (%+.1f%%)", rawKm, rawPct),
                        "整趟校准偏差" to String.format(Locale.US, "%+.2f km (%+.1f%%)", calKm, calPct)
                    )
                } else {
                    Surface(
                        shape = RoundedCornerShape(10.dp),
                        color = Color(0xFFFF9500).copy(alpha = 0.14f),
                        modifier = Modifier.fillMaxWidth()
                    ) {
                        Text(
                            text = "有效 GPS 覆盖率不足 80% 或行程存在断点，已隐藏整趟偏差，仅展示重叠有效区间局部对照。",
                            fontSize = 11.5.sp,
                            color = Color(0xFFFF9500),
                            modifier = Modifier.padding(horizontal = 10.dp, vertical = 7.dp)
                        )
                    }
                    if (report.pairedValidOdoKm != null && report.pairedValidGpsKm != null) {
                        V3StatRow(
                            "重叠区间仪表 / GPS" to String.format(
                                Locale.US,
                                "%.2f / %.2f km",
                                report.pairedValidOdoKm,
                                report.pairedValidGpsKm
                            ),
                            "重叠区间原表偏差" to (
                                report.pairedRawDeltaVsGpsPercent?.let {
                                    String.format(Locale.US, "%+.2f km (%+.1f%%)", report.pairedRawDeltaVsGpsKm ?: 0.0, it)
                                } ?: "--"
                            )
                        )
                    }
                }

                val suggested = report.suggestedMultiplier?.takeIf {
                    report.gpsCoverageRatio >= OdometerCalibrationConstants.MIN_COVERAGE_FOR_FULL_TRIP_DIFF
                }
                if (suggested != null) {
                    Surface(
                        shape = RoundedCornerShape(12.dp),
                        color = MaterialTheme.colorScheme.primaryContainer.copy(alpha = 0.45f),
                        modifier = Modifier.fillMaxWidth()
                    ) {
                        Row(
                            modifier = Modifier.padding(horizontal = 12.dp, vertical = 10.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(10.dp)
                        ) {
                            Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                                Text("建议独立里程倍率", fontSize = 11.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
                                Text(
                                    text = String.format(Locale.US, "%.3fx（当前 %.3fx）", suggested, currentEffectiveMultiplier),
                                    fontSize = 13.5.sp,
                                    fontWeight = FontWeight.Bold,
                                    fontFamily = FontFamily.Monospace
                                )
                            }
                            Button(onClick = { pendingSuggestedMultiplier = suggested }) {
                                Text("应用建议倍率", fontSize = 12.sp)
                            }
                        }
                    }
                } else if (!report.suggestionSkipReason.isNullOrBlank()) {
                    Text(
                        text = "建议倍率：${report.suggestionSkipReason}",
                        fontSize = 11.5.sp,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                }

                report.notes.take(4).forEach { note ->
                    Text(
                        text = "• $note",
                        fontSize = 11.sp,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                }
            }
        }
    }

    val pending = pendingSuggestedMultiplier
    if (pending != null) {
        AlertDialog(
            onDismissRequest = { pendingSuggestedMultiplier = null },
            title = { Text("确认应用建议里程倍率？", fontWeight = FontWeight.Bold) },
            text = {
                Text(
                    text = String.format(
                        Locale.US,
                        "将里程倍率单独设为 %.3f×，从下一趟骑行生效。霍尔车速倍率和已归档里程保持原值。",
                        pending
                    ),
                    fontSize = 13.sp
                )
            },
            confirmButton = {
                Button(
                    onClick = {
                        pendingSuggestedMultiplier = null
                        onApplySuggestedMultiplier(pending)
                    }
                ) {
                    Text("确认应用")
                }
            },
            dismissButton = {
                TextButton(onClick = { pendingSuggestedMultiplier = null }) { Text("取消") }
            }
        )
    }
}

/**
 * V3-02 / REPORT-08/11/12: Privacy-masked segmented share card dialog.
 * Uses [RideSharePrivacyHelper.maskedSegments] + [RideSharePrivacyHelper.unwrapSegmentsForPlanarCanvas]
 * + [RideSharePrivacyHelper.validateProjectedMapSegments] with zero chords across 300m privacy circles,
 * and never falls back to raw track when <2 points remain after masking.
 */
@Composable
fun RideV3SharePosterDialog(
    coreTrip: RideAnalyticsTrip,
    customStore: CustomFeatureStore,
    onDismiss: () -> Unit
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val privacyZones by customStore.privacyZones.collectAsState()
    val privacyStorageState by customStore.privacyStorageState.collectAsState()
    var showMapBackdrop by remember { mutableStateOf(true) }
    var maskStartEnd by remember { mutableStateOf(true) }
    var showPrivacyZonesSheet by remember { mutableStateOf(false) }
    val privacyPolicy = remember(maskStartEnd, privacyZones, privacyStorageState) {
        customStore.currentPrivacyPolicy(maskStartEndRegion = maskStartEnd)
    }
    val maskedSegments: List<List<Pair<Double, Double>>> = remember(coreTrip.id, privacyPolicy) {
        RideSharePrivacyHelper.maskedSegments(
            points = coreTrip.trackPoints,
            policy = privacyPolicy
        ).segments
            .map { seg -> seg.map { Pair(it.latitude, it.longitude) } }
            .filter { it.size >= 2 }
    }
    val unwrappedSegments = remember(maskedSegments) {
        RideSharePrivacyHelper.unwrapSegmentsForPlanarCanvas(maskedSegments)
    }
    val flatGeoCoords = remember(maskedSegments) { maskedSegments.flatten() }
    val requestGuard = remember(coreTrip.id) { PosterBackdropRequestGuard() }
    var mapBackdrop by remember(coreTrip.id, privacyPolicy, showMapBackdrop) {
        mutableStateOf<AmapHDTileFetcher.PosterMapBackdrop?>(null)
    }
    var isLoadingBackdrop by remember(coreTrip.id) { mutableStateOf(false) }
    var isExporting by remember(coreTrip.id) { mutableStateOf(false) }
    var exportError by remember(coreTrip.id) { mutableStateOf<String?>(null) }

    DisposableEffect(coreTrip.id) {
        onDispose {
            requestGuard.invalidate()
            mapBackdrop = null
        }
    }

    LaunchedEffect(coreTrip.id, privacyPolicy, showMapBackdrop) {
        // Always clear stale backdrop immediately on toggle so unmasked/old tiles never flash.
        mapBackdrop = null
        val requestId = requestGuard.beginRequest(
            showMapBackdrop = showMapBackdrop && privacyPolicy.isStorageHealthy,
            coordsCount = flatGeoCoords.size
        )
        if (requestId == null) {
            isLoadingBackdrop = false
            return@LaunchedEffect
        }
        isLoadingBackdrop = true
        val fetched = withContext(Dispatchers.IO) {
            RideV3SharePosterRenderer.loadBackdrop { width, height ->
                AmapHDTileFetcher.fetchPosterDarkMapBackdrop(context, flatGeoCoords, width, height)
            }
        }
        if (requestGuard.isCurrent(requestId, showMapBackdrop = showMapBackdrop && privacyPolicy.isStorageHealthy, coordsCount = flatGeoCoords.size)) {
            mapBackdrop = fetched
            isLoadingBackdrop = false
        }
    }

    val s = coreTrip.summary
    val validatedBackdropSegments = remember(maskedSegments, mapBackdrop) {
        RideV3SharePosterRenderer.validateBackdropSegments(maskedSegments, mapBackdrop)
    }
    val readyBackdrop = if (validatedBackdropSegments != null) mapBackdrop else null
    val renderMode = if (!privacyPolicy.isStorageHealthy) {
        PosterRenderMode.ROUTE_HIDDEN_PRIVACY
    } else {
        RideV3SharePosterRenderer.resolvePosterRenderMode(
            showMapBackdrop = showMapBackdrop,
            coordsCount = flatGeoCoords.size,
            hasReadyBackdrop = validatedBackdropSegments != null
        )
    }

    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("行程分享卡片（隐私脱敏）", fontWeight = FontWeight.Bold, fontSize = 16.sp) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Icon(Icons.Default.Map, contentDescription = null, tint = MaterialTheme.colorScheme.primary, modifier = Modifier.size(18.dp))
                    Spacer(Modifier.width(6.dp))
                    Text("显示地图底图", fontSize = 13.sp, modifier = Modifier.weight(1f))
                    Switch(checked = showMapBackdrop, onCheckedChange = { showMapBackdrop = it })
                }
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Icon(Icons.Default.Shield, contentDescription = null, tint = MaterialTheme.colorScheme.primary, modifier = Modifier.size(18.dp))
                    Spacer(Modifier.width(6.dp))
                    Text("起终点 300m 隐私脱敏", fontSize = 13.sp, modifier = Modifier.weight(1f))
                    Switch(checked = maskStartEnd, onCheckedChange = { maskStartEnd = it })
                }
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Text(
                        text = "已启用自定义隐私区：${privacyPolicy.activeCustomZones.size} 个",
                        fontSize = 12.sp,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier.weight(1f)
                    )
                    TextButton(onClick = { showPrivacyZonesSheet = true }) {
                        Text("管理隐私区", fontSize = 12.sp)
                    }
                }

                when (renderMode) {
                    PosterRenderMode.MAP_BACKDROP -> {
                        val backdrop = readyBackdrop!!
                        val segs = validatedBackdropSegments!!
                        Box(
                            modifier = Modifier
                                .fillMaxWidth()
                                .aspectRatio(16f / 9f)
                                .clip(RoundedCornerShape(12.dp))
                                .background(Color(0xFF0D111A))
                        ) {
                            Image(
                                bitmap = backdrop.bitmap.asImageBitmap(),
                                contentDescription = "暗色路网底图",
                                contentScale = ContentScale.FillBounds,
                                modifier = Modifier.fillMaxSize()
                            )
                            Box(
                                modifier = Modifier
                                    .fillMaxSize()
                                    .background(Color.Black.copy(alpha = 0.2f))
                            )
                            Canvas(modifier = Modifier.fillMaxSize()) {
                                val sx = size.width / backdrop.widthPx.toFloat().coerceAtLeast(1f)
                                val sy = size.height / backdrop.heightPx.toFloat().coerceAtLeast(1f)
                                for (pts in segs) {
                                    for (i in 0 until pts.lastIndex) {
                                        val p0 = Offset(pts[i].first * sx, pts[i].second * sy)
                                        val p1 = Offset(pts[i + 1].first * sx, pts[i + 1].second * sy)
                                        drawLine(
                                            color = Color.Black.copy(alpha = 0.45f),
                                            start = p0,
                                            end = p1,
                                            strokeWidth = 5.dp.toPx(),
                                            cap = StrokeCap.Round
                                        )
                                        drawLine(
                                            color = Color(0xFF32D2FF),
                                            start = p0,
                                            end = p1,
                                            strokeWidth = 3.dp.toPx(),
                                            cap = StrokeCap.Round
                                        )
                                    }
                                }
                                val startPt = Offset(segs.first().first().first * sx, segs.first().first().second * sy)
                                val endPt = Offset(segs.last().last().first * sx, segs.last().last().second * sy)
                                drawCircle(Color(0xFF34C759), radius = 4.dp.toPx(), center = startPt)
                                drawCircle(Color(0xFFFF9500), radius = 4.dp.toPx(), center = endPt)
                            }
                        }
                    }
                    PosterRenderMode.VECTOR_FALLBACK -> {
                        Box(
                            modifier = Modifier
                                .fillMaxWidth()
                                .aspectRatio(16f / 9f)
                        ) {
                            SegmentedRouteCanvas(
                                segments = unwrappedSegments,
                                cursorLat = null,
                                cursorLon = null,
                                isGap = false,
                                modifier = Modifier.fillMaxSize()
                            )
                            if (showMapBackdrop && isLoadingBackdrop) {
                                Surface(
                                    shape = RoundedCornerShape(8.dp),
                                    color = Color.Black.copy(alpha = 0.6f),
                                    modifier = Modifier
                                        .align(Alignment.TopEnd)
                                        .padding(6.dp)
                                ) {
                                    Text(
                                        text = "底图加载中…",
                                        fontSize = 10.sp,
                                        color = Color.White.copy(alpha = 0.85f),
                                        modifier = Modifier.padding(horizontal = 7.dp, vertical = 3.dp)
                                    )
                                }
                            }
                        }
                    }
                    PosterRenderMode.ROUTE_HIDDEN_PRIVACY -> {
                        Surface(
                            shape = RoundedCornerShape(12.dp),
                            color = MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.55f),
                            modifier = Modifier.fillMaxWidth()
                        ) {
                            Text(
                                text = if (!privacyPolicy.isStorageHealthy) {
                                    privacyPolicy.storageFailureReason ?: "隐私区域存储异常，已自动隐藏路线并阻止分享。"
                                } else if (privacyPolicy.hasActiveMasking) {
                                    "隐私脱敏后剩余不足 2 个轨迹点，已自动隐藏路线（禁止回退原始轨迹）。"
                                } else {
                                    "本趟行程无足够有效 GPS 轨迹点。"
                                },
                                fontSize = 12.sp,
                                color = if (!privacyPolicy.isStorageHealthy) MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.onSurfaceVariant,
                                textAlign = TextAlign.Center,
                                modifier = Modifier.padding(16.dp)
                            )
                        }
                    }
                }

                if (showMapBackdrop && !isLoadingBackdrop && renderMode == PosterRenderMode.VECTOR_FALLBACK) {
                    Text("地图加载失败，仍可分享纯轨迹海报。", fontSize = 12.sp)
                }
                V3StatRow(
                    "总里程" to String.format(Locale.US, "%.2f km", s.distanceKm),
                    "骑行时长" to TripFormatUtils.formatDuration(s.durationSec)
                )
                V3StatRow(
                    "均速 / 极速" to String.format(Locale.US, "%.1f / %.1f km/h", s.avgSpeedKmh, s.maxSpeedKmh),
                    "平均能耗" to (s.avgWhPerKm?.let { String.format(Locale.US, "%.1f Wh/km", it) } ?: "--")
                )
                exportError?.let { err ->
                    Text(
                        text = "导出失败：$err",
                        fontSize = 11.sp,
                        color = MaterialTheme.colorScheme.error
                    )
                }
            }
        },
        confirmButton = {
            FilledTonalButton(
                enabled = !isExporting && privacyPolicy.isStorageHealthy,
                onClick = {
                    if (!privacyPolicy.isStorageHealthy) {
                        exportError = privacyPolicy.storageFailureReason ?: "隐私区域存储异常，已阻止分享"
                        return@FilledTonalButton
                    }
                    isExporting = true
                    exportError = null
                    // Capture current snapshot immediately — never block on network for basemap.
                    val snapshotSegments = maskedSegments
                    val snapshotMask = privacyPolicy.hasActiveMasking
                    val snapshotShowMap = showMapBackdrop
                    val snapshotBackdrop = readyBackdrop
                    scope.launch {
                        val result = withContext(Dispatchers.IO) {
                            runCatching {
                                RideV3SharePosterRenderer.exportSharePosterPngSegments(
                                    context = context,
                                    coreTrip = coreTrip,
                                    geoSegments = snapshotSegments,
                                    maskStartEnd = snapshotMask,
                                    showMapBackdrop = snapshotShowMap,
                                    backdrop = snapshotBackdrop
                                )
                            }
                        }
                        isExporting = false
                        result.onSuccess { pngFile ->
                            runCatching {
                                RideV3SharePosterRenderer.sharePosterPngFile(context, pngFile)
                            }.onFailure { err ->
                                exportError = err.message ?: "无法调起系统分享"
                            }
                        }.onFailure { err ->
                            exportError = err.message ?: "PNG 导出失败"
                        }
                    }
                }
            ) {
                if (isExporting) {
                    CircularProgressIndicator(modifier = Modifier.size(14.dp), strokeWidth = 2.dp)
                } else {
                    Icon(Icons.Default.Share, contentDescription = null, modifier = Modifier.size(16.dp))
                }
                Spacer(Modifier.width(6.dp))
                Text(if (isExporting) "生成中…" else "分享海报 PNG", fontSize = 12.sp)
            }
        },
        dismissButton = {
            TextButton(onClick = onDismiss) { Text("关闭") }
        }
    )

    if (showPrivacyZonesSheet) {
        PrivacyZonesSheet(
            customStore = customStore,
            onDismiss = { showPrivacyZonesSheet = false }
        )
    }
}

/**
 * V3-03 + V3-04: Background-computed History Statistics & Frequent Routes panel for the 「数据统计」 tab.
 */
@Composable
fun RideV3HistoryStatsPanel(
    trips: List<RecordedTrip>,
    customStore: CustomFeatureStore
) {
    val periods = listOf(
        RideHistoryPeriod.Week,
        RideHistoryPeriod.Month,
        RideHistoryPeriod.Year,
        RideHistoryPeriod.All
    )
    var selectedPeriod by remember { mutableStateOf<RideHistoryPeriod>(RideHistoryPeriod.All) }
    var showPeriodicReport by remember { mutableStateOf(false) }

    var bundle by remember { mutableStateOf<RideV3HistoryStatsComputation?>(null) }
    var isComputing by remember { mutableStateOf(false) }

    LaunchedEffect(trips, selectedPeriod) {
        isComputing = true
        val computed = withContext(Dispatchers.Default) {
            val coreTrips = trips.map { it.toCoreTrip() }
            val metaMap = customStore.rideSidecarStore.allMetadata()
            computeRideV3HistoryStats(
                coreTrips = coreTrips,
                period = selectedPeriod,
                metadataByTripId = metaMap
            )
        }
        bundle = computed
        isComputing = false
    }

    Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
        // §2.3 周期报告入口卡（ISO 周一首日周报 / 月报 / 年报 + 高清长图海报分享）
        Card(
            modifier = Modifier
                .fillMaxWidth()
                .clickable { showPeriodicReport = true },
            shape = RoundedCornerShape(16.dp),
            colors = CardDefaults.cardColors(
                containerColor = MaterialTheme.colorScheme.primaryContainer.copy(alpha = 0.42f)
            )
        ) {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 14.dp, vertical = 12.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(10.dp)
            ) {
                Surface(
                    shape = RoundedCornerShape(10.dp),
                    color = MaterialTheme.colorScheme.primary.copy(alpha = 0.16f)
                ) {
                    Icon(
                        Icons.Default.BarChart,
                        contentDescription = null,
                        tint = MaterialTheme.colorScheme.primary,
                        modifier = Modifier
                            .padding(8.dp)
                            .size(20.dp)
                    )
                }
                Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                    Text(
                        text = "骑行周期报告（周报 / 月报 / 年报）",
                        fontWeight = FontWeight.SemiBold,
                        fontSize = 14.5.sp
                    )
                    Text(
                        text = "环比对比、时段分布、PR 纪录、300m 脱敏足迹与高清海报分享",
                        fontSize = 11.5.sp,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis
                    )
                }
                Icon(
                    Icons.Default.ChevronRight,
                    contentDescription = null,
                    tint = MaterialTheme.colorScheme.onSurfaceVariant
                )
            }
        }

        Card(
            modifier = Modifier.fillMaxWidth(),
            shape = RoundedCornerShape(16.dp),
            colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surface)
        ) {
        Column(modifier = Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Row(modifier = Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Text("周期统计与常用路线", fontWeight = FontWeight.SemiBold, fontSize = 15.sp, modifier = Modifier.weight(1f))
                if (isComputing) {
                    CircularProgressIndicator(modifier = Modifier.size(16.dp), strokeWidth = 2.dp)
                }
            }

            Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                periods.forEach { p ->
                    FilterChip(
                        selected = selectedPeriod == p,
                        onClick = { selectedPeriod = p },
                        label = { Text(p.displayName, fontSize = 12.sp) },
                        modifier = Modifier.weight(1f)
                    )
                }
            }

            val b = bundle
            if (b != null) {
                val cur = b.stats.current
                V3StatRow(
                    "区间里程 / 趟数" to String.format(Locale.US, "%.1f km · %d 趟", cur.totalDistanceKm, cur.tripCount),
                    "净耗电 / 均耗" to "${String.format(Locale.US, "%.0f Wh", cur.totalNetWh)} · ${cur.avgWhPerKm?.let { String.format(Locale.US, "%.1f Wh/km", it) } ?: "--"}"
                )
                V3StatRow(
                    "区间均速 / 极速" to "${cur.avgSpeedKmh?.let { String.format(Locale.US, "%.1f", it) } ?: "--"} / ${cur.maxSpeedKmh?.let { String.format(Locale.US, "%.1f", it) } ?: "--"} km/h",
                    "估算电费" to (cur.estimatedElectricityCostYuan?.let { String.format(Locale.US, "¥%.2f", it) } ?: "--")
                )

                if (b.stats.personalRecords.isNotEmpty()) {
                    HorizontalDivider()
                    Text("个人纪录", fontSize = 12.sp, fontWeight = FontWeight.SemiBold, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    b.stats.personalRecords.take(6).forEach { rec ->
                        Row(modifier = Modifier.fillMaxWidth()) {
                            Text(rec.title, fontSize = 11.5.sp, modifier = Modifier.weight(1f))
                            Text(rec.valueText, fontSize = 11.5.sp, fontWeight = FontWeight.Bold, fontFamily = FontFamily.Monospace)
                        }
                    }
                }

                if (b.routes.isNotEmpty()) {
                    HorizontalDivider()
                    Text("常用路线聚类 (${b.routes.size})", fontSize = 12.sp, fontWeight = FontWeight.SemiBold, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    b.routes.take(5).forEach { cluster ->
                        Row(modifier = Modifier.fillMaxWidth()) {
                            Text(cluster.name, fontSize = 11.5.sp, modifier = Modifier.weight(1f), maxLines = 1, overflow = TextOverflow.Ellipsis)
                            Text(
                                text = "${cluster.rideCount} 次 · 最佳 ${cluster.bestWhPerKm?.let { String.format(Locale.US, "%.1f Wh/km", it) } ?: "--"}",
                                fontSize = 11.sp,
                                fontFamily = FontFamily.Monospace,
                                color = MaterialTheme.colorScheme.onSurfaceVariant
                            )
                        }
                    }
                }
            }
        }
        }
    }

    if (showPeriodicReport) {
        RidePeriodicReportScreen(
            customStore = customStore,
            onDismiss = { showPeriodicReport = false }
        )
    }
}

internal data class VehicleBundle(
    val batteryHealth: RideBatteryLongTermHealthSummary,
    val availableBatteries: List<String>,
    val alerts: Map<RideCellDeltaCategory, List<TripCellDeltaAlert>>,
    val maxCellDeltaObservedMv: Int?,
    val maxCellTempObservedC: Double?,
    val peakPowerObservedW: Double?,
    val tripsWithBmsCount: Int
)

internal fun computeVehicleAnalysis(
    trips: List<RecordedTrip>,
    metadata: Map<String, RideTripSidecarMetadata>,
    selectedBatteryLabel: String?
): VehicleBundle {
    fun label(trip: RecordedTrip) =
        RideBatterySnapshotResolver.normalizedLabel(metadata[trip.id]?.batterySnapshotLabel)

    val batteries = trips.asSequence().mapNotNull(::label).distinct().sorted().toList()
    val filtered = if (selectedBatteryLabel == null) trips else trips.filter { label(it) == selectedBatteryLabel }
    val health = RideProAnalyzer.analyzeBatteryLongTermHealth(
        trips = filtered.map { it.toCoreTrip() },
        metadataByTripId = metadata
    )
    return VehicleBundle(
        health, batteries, cellDeltaAlerts(filtered, health),
        health.points.asSequence().mapNotNull { it.maxCellDeltaMv }.maxOrNull(),
        filtered.asSequence().mapNotNull { it.summary.maxCellTempC }.maxOrNull(),
        filtered.asSequence().map { it.summary.peakPowerWatts }.filter { it > 0.0 }.maxOrNull(),
        countTripsWithBmsTelemetry(filtered)
    )
}

@Composable
fun RideV3VehicleAnalysisPanel(
    trips: List<RecordedTrip>,
    customStore: CustomFeatureStore,
    onSelectPeak: (RecordedTrip, TripCellDeltaPeak) -> Unit
) {
    var selectedBatteryLabel by remember { mutableStateOf<String?>(null) }
    val filter = selectedBatteryLabel
    val metadataRevision by customStore.metadataRevision.collectAsState()
    val tripsRevision by customStore.tripsContentRevision.collectAsState()
    var bundle by remember(trips, tripsRevision, metadataRevision, filter) { mutableStateOf<VehicleBundle?>(null) }
    LaunchedEffect(trips, tripsRevision, metadataRevision, filter) {
        bundle = withContext(Dispatchers.Default) {
            computeVehicleAnalysis(trips, customStore.rideSidecarStore.allMetadata(), filter)
        }
    }

    Card(
        modifier = Modifier.fillMaxWidth(),
        shape = RoundedCornerShape(16.dp),
        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surface)
    ) {
        Column(modifier = Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Row(modifier = Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Text("电池长期健康与车辆分析（单电池隔离）", fontWeight = FontWeight.SemiBold, fontSize = 15.sp, modifier = Modifier.weight(1f))
                if (bundle == null) {
                    CircularProgressIndicator(modifier = Modifier.size(16.dp), strokeWidth = 2.dp)
                }
            }

            val b = bundle
            if (b != null) {
                if (filter != null && filter !in b.availableBatteries) {
                    LaunchedEffect(filter) { selectedBatteryLabel = null }
                    return@Column
                }
                if (b.availableBatteries.isNotEmpty()) {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .horizontalScroll(rememberScrollState()),
                        horizontalArrangement = Arrangement.spacedBy(6.dp)
                    ) {
                        FilterChip(
                            selected = selectedBatteryLabel == null,
                            onClick = { selectedBatteryLabel = null },
                            label = { Text("全部电池", fontSize = 11.sp) }
                        )
                        b.availableBatteries.forEach { label ->
                            FilterChip(
                                selected = filter == label,
                                onClick = { selectedBatteryLabel = if (filter == label) null else label },
                                label = { Text(label, fontSize = 11.sp, maxLines = 1, overflow = TextOverflow.Ellipsis) }
                            )
                        }
                    }
                }
                V3StatRow(
                    "等效满循环" to (b.batteryHealth.equivalentFullCycles?.let { String.format(Locale.US, "%.2f 次", it) } ?: "--"),
                    "高温预警" to "${b.batteryHealth.highTempAlertCount} 趟"
                )
                CellDeltaAlertLinks(b.alerts, filter, onSelectPeak)
                Text(
                    "压差 ≥50 mV：连续至少 3 次独立读数、跨度至少 4 秒才计入持续高压差。其余计入尖峰，同一趟只计一次。",
                    fontSize = 11.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
                V3StatRow(
                    "历史最大压差" to (b.maxCellDeltaObservedMv?.let { "$it mV" } ?: "--"),
                    "历史最高电芯温度" to (b.maxCellTempObservedC?.let { String.format(Locale.US, "%.1f °C", it) } ?: "--")
                )
                V3StatRow(
                    "历史峰值功率" to (b.peakPowerObservedW?.let { "${it.roundToInt()} W" } ?: "--"),
                    "含 BMS 数据趟数" to "${b.tripsWithBmsCount} 趟"
                )
                Text(
                    text = b.batteryHealth.note,
                    fontSize = 11.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
            }
        }
    }
}

/**
 * Combined wrapper retained for compatibility.
 */
internal data class RideV3HistoryStatsComputation(
    val stats: RideHistoryStatsReport,
    val routes: List<RideCommonRouteCluster>
)

internal fun computeRideV3HistoryStats(
    coreTrips: List<RideAnalyticsTrip>,
    period: RideHistoryPeriod,
    metadataByTripId: Map<String, RideTripSidecarMetadata> = emptyMap(),
    referenceDateMs: Long = System.currentTimeMillis(),
    timeZone: TimeZone = TimeZone.getDefault()
): RideV3HistoryStatsComputation {
    val stats = RideHistoryAnalyzer.analyze(
        trips = coreTrips,
        period = period,
        referenceDateMs = referenceDateMs,
        timeZone = timeZone,
        metadataByTripId = metadataByTripId
    )
    val matchedIdSet = stats.matchedTripIds.toHashSet()
    val periodTrips = if (matchedIdSet.isEmpty()) {
        emptyList()
    } else {
        coreTrips.filter { it.id in matchedIdSet }
    }
    val routes = RideHistoryAnalyzer.matchCommonRoutes(
        trips = periodTrips,
        metadataByTripId = metadataByTripId
    )
    return RideV3HistoryStatsComputation(stats = stats, routes = routes)
}

/**
 * Returns true only when the trip carries BMS-exclusive telemetry evidence
 * (excluding startVoltageV/endVoltageV/SOC which may be populated by vehicle BLE fallback).
 */
internal fun hasBmsTelemetryEvidence(trip: RecordedTrip): Boolean {
    val s = trip.summary
    if (s.maxCellDeltaMv != null ||
        s.maxCellTempC != null ||
        s.maxMosTempC != null ||
        s.peakDischargeCurrentA != null ||
        s.peakChargeCurrentA != null ||
        s.bmsConsumedAhDelta != null
    ) {
        return true
    }
    return trip.trackPoints.any { pt ->
        pt.cellDeltaMv != null || pt.currentA != null
    }
}

internal fun countTripsWithBmsTelemetry(trips: List<RecordedTrip>): Int =
    trips.count(::hasBmsTelemetryEvidence)

@Composable
fun RideV3HistoryAnalyticsSection(
    trips: List<RecordedTrip>,
    customStore: CustomFeatureStore,
    onSelectPeak: (RecordedTrip, TripCellDeltaPeak) -> Unit
) {
    Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
        RideV3HistoryStatsPanel(trips = trips, customStore = customStore)
        RideV3VehicleAnalysisPanel(trips = trips, customStore = customStore, onSelectPeak = onSelectPeak)
    }
}

@Composable
private fun V3StatRow(
    left: Pair<String, String>,
    right: Pair<String, String>
) {
    Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        V3StatCell(left.first, left.second, Modifier.weight(1f))
        V3StatCell(right.first, right.second, Modifier.weight(1f))
    }
}

@Composable
private fun V3StatCell(title: String, value: String, modifier: Modifier = Modifier) {
    Surface(
        modifier = modifier,
        shape = RoundedCornerShape(10.dp),
        color = MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.45f)
    ) {
        Column(
            modifier = Modifier.padding(horizontal = 10.dp, vertical = 8.dp),
            verticalArrangement = Arrangement.spacedBy(2.dp)
        ) {
            Text(
                text = title,
                fontSize = 10.5.sp,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis
            )
            Text(
                text = value,
                fontSize = 13.5.sp,
                fontWeight = FontWeight.Bold,
                fontFamily = FontFamily.Monospace,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis
            )
        }
    }
}

private fun speedZoneLabel(raw: String): String = when (raw) {
    "stationary" -> "静止"
    "kmh0to10" -> "0-10 km/h"
    "kmh10to20" -> "10-20 km/h"
    "kmh20to30" -> "20-30 km/h"
    "kmh30to40" -> "30-40 km/h"
    "kmh40to50" -> "40-50 km/h"
    "kmh50to60" -> "50-60 km/h"
    "kmh60Plus" -> "60+ km/h"
    else -> raw
}
