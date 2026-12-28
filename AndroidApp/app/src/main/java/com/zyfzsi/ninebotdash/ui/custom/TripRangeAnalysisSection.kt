// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.ui.custom

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.RestartAlt
import androidx.compose.material.icons.filled.SwapHoriz
import androidx.compose.material.icons.filled.Timeline
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.RangeSlider
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.zyfzsi.ninebotdash.core.custom.RideAnalyticsTrip
import com.zyfzsi.ninebotdash.core.custom.TripManualMarker
import com.zyfzsi.ninebotdash.core.custom.TripRangeAnalysisReport
import com.zyfzsi.ninebotdash.core.custom.TripRangeQuickPreview
import com.zyfzsi.ninebotdash.core.custom.TripRangeSelectionEngine
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.util.Locale
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/**
 * 带唯一单调 requestId 的外部区间选择事件，确保「选双打点 → 重置 → 同一对双打点再分析」重复操作必然触发。
 */
data class TripRangeExternalRequest(
    val requestId: Long,
    val startTimestamp: Double,
    val endTimestamp: Double
)

/**
 * F03: 行程自定义 A/B 区间分析卡片（挂载在 TripDetailScreen 中）
 * - 拖动双滑块时走 O(log N) 前缀和索引 quickPreview，60fps 无卡顿
 * - 释放滑块或接收 F04 双打点外部区间请求时运行 TripRangeSelectionEngine.analyze 完整精确重算
 * - 回调选中时间戳区间，与热力轨迹图高亮联动
 */
/**
 * Unified production state & transform model for F03 custom range endpoints A and B.
 * Both header display and A/B nudge/swap/reset/slider operations share this single source of truth,
 * ensuring that after swapping (e.g. 10..30 -> B:10, A:30), "A -5s" always adjusts Point A (30 -> 25 -> B:10, A:25).
 */
data class TripRangeEndpointState(
    val pointATs: Double,
    val pointBTs: Double
) {
    val isSwapped: Boolean get() = pointATs > pointBTs
    val normalizedStartTs: Double get() = min(pointATs, pointBTs)
    val normalizedEndTs: Double get() = max(pointATs, pointBTs)

    val leftLabel: String get() = if (isSwapped) "B" else "A"
    val rightLabel: String get() = if (isSwapped) "A" else "B"

    fun swap(): TripRangeEndpointState = copy(pointATs = pointBTs, pointBTs = pointATs)

    fun nudgeA(
        deltaSec: Double,
        minTs: Double,
        maxTs: Double,
        minSpanSec: Double = 1.0
    ): TripRangeEndpointState {
        val nextA = clampEndpoint(
            candidate = pointATs + deltaSec,
            other = pointBTs,
            wasGreater = isSwapped,
            minTs = minTs,
            maxTs = maxTs,
            minSpanSec = minSpanSec
        )
        return copy(pointATs = nextA)
    }

    fun nudgeB(
        deltaSec: Double,
        minTs: Double,
        maxTs: Double,
        minSpanSec: Double = 1.0
    ): TripRangeEndpointState {
        val nextB = clampEndpoint(
            candidate = pointBTs + deltaSec,
            other = pointATs,
            wasGreater = !isSwapped,
            minTs = minTs,
            maxTs = maxTs,
            minSpanSec = minSpanSec
        )
        return copy(pointBTs = nextB)
    }

    fun withNormalizedSlider(
        startTs: Double,
        endTs: Double,
        minTs: Double,
        maxTs: Double
    ): TripRangeEndpointState {
        val lo = min(startTs, endTs).coerceIn(minTs, maxTs)
        val hi = max(startTs, endTs).coerceIn(minTs, maxTs)
        return if (isSwapped) {
            TripRangeEndpointState(pointATs = hi, pointBTs = lo)
        } else {
            TripRangeEndpointState(pointATs = lo, pointBTs = hi)
        }
    }

    companion object {
        fun full(minTs: Double, maxTs: Double): TripRangeEndpointState =
            TripRangeEndpointState(pointATs = minTs, pointBTs = maxTs)

        fun fromEndpoints(
            pointATs: Double,
            pointBTs: Double,
            minTs: Double,
            maxTs: Double
        ): TripRangeEndpointState = TripRangeEndpointState(
            pointATs = pointATs.coerceIn(minTs, maxTs),
            pointBTs = pointBTs.coerceIn(minTs, maxTs)
        )

        private fun clampEndpoint(
            candidate: Double,
            other: Double,
            wasGreater: Boolean,
            minTs: Double,
            maxTs: Double,
            minSpanSec: Double
        ): Double {
            val safeMinSpan = min(minSpanSec, max(0.0, maxTs - minTs))
            return if (wasGreater) {
                val loBound = min(maxTs, other + safeMinSpan)
                candidate.coerceIn(loBound, maxTs)
            } else {
                val hiBound = max(minTs, other - safeMinSpan)
                candidate.coerceIn(minTs, hiBound)
            }
        }
    }
}

@Composable
fun TripRangeAnalysisSection(
    coreTrip: RideAnalyticsTrip,
    manualMarkers: List<TripManualMarker>,
    externalRangeRequest: TripRangeExternalRequest?,
    onSelectedRangeChanged: (Pair<Double, Double>?) -> Unit,
    modifier: Modifier = Modifier
) {
    val prefixIndex = remember(coreTrip.id, coreTrip.trackPoints.size) {
        TripRangeSelectionEngine.buildPrefixIndex(coreTrip)
    }

    if (prefixIndex.pointCount < 2 || prefixIndex.maxTimestamp <= prefixIndex.minTimestamp) {
        return
    }

    val minTs = prefixIndex.minTimestamp
    val maxTs = prefixIndex.maxTimestamp
    val totalSpan = max(1.0, maxTs - minTs)

    var sliderRange by remember(coreTrip.id) { mutableStateOf(0f..1f) }
    var endpointState by remember(coreTrip.id) {
        mutableStateOf(TripRangeEndpointState.full(minTs, maxTs))
    }
    var isDragging by remember(coreTrip.id) { mutableStateOf(false) }
    var quickPreview by remember(coreTrip.id) { mutableStateOf<TripRangeQuickPreview?>(null) }
    var fullReport by remember(coreTrip.id) { mutableStateOf<TripRangeAnalysisReport?>(null) }

    fun fractionToTs(frac: Float): Double =
        minTs + frac.toDouble().coerceIn(0.0, 1.0) * totalSpan

    fun tsToFraction(ts: Double): Float =
        ((ts - minTs) / totalSpan).toFloat().coerceIn(0f, 1f)

    fun commitEndpoints(next: TripRangeEndpointState, notifyFullAsNull: Boolean = true) {
        val clamped = TripRangeEndpointState.fromEndpoints(next.pointATs, next.pointBTs, minTs, maxTs)
        val lo = clamped.normalizedStartTs
        val hi = clamped.normalizedEndTs
        val fLo = tsToFraction(lo)
        val fHi = tsToFraction(hi)
        sliderRange = fLo..fHi
        endpointState = clamped
        isDragging = false
        quickPreview = prefixIndex.quickPreview(lo, hi)
        val full = fLo <= 0.002f && fHi >= 0.998f
        onSelectedRangeChanged(if (notifyFullAsNull && full) null else Pair(lo, hi))
    }

    val isFullRange = sliderRange.start <= 0.002f && sliderRange.endInclusive >= 0.998f

    // React to external dual-marker A->B range trigger keyed by unique requestId
    LaunchedEffect(externalRangeRequest?.requestId) {
        if (externalRangeRequest != null) {
            commitEndpoints(
                next = TripRangeEndpointState.fromEndpoints(
                    pointATs = externalRangeRequest.startTimestamp,
                    pointBTs = externalRangeRequest.endTimestamp,
                    minTs = minTs,
                    maxTs = maxTs
                ),
                notifyFullAsNull = false
            )
        }
    }

    // Offload full report computation to Dispatchers.Default and refresh whenever normalized range OR manualMarkers change
    val committedNormalizedRange = Pair(endpointState.normalizedStartTs, endpointState.normalizedEndTs)
    LaunchedEffect(coreTrip.id, committedNormalizedRange, manualMarkers) {
        val (sTs, eTs) = committedNormalizedRange
        val computed = withContext(Dispatchers.Default) {
            val preview = prefixIndex.quickPreview(sTs, eTs)
            val report = TripRangeSelectionEngine.analyze(
                trip = coreTrip,
                startTimestamp = sTs,
                endTimestamp = eTs,
                manualMarkers = manualMarkers
            )
            Pair(preview, report)
        }
        quickPreview = computed.first
        fullReport = computed.second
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
                    imageVector = Icons.Default.Timeline,
                    contentDescription = null,
                    tint = MaterialTheme.colorScheme.primary,
                    modifier = Modifier.size(18.dp)
                )
                Spacer(Modifier.width(6.dp))
                Text(
                    text = if (endpointState.isSwapped) "自定义区间分析 (B → A 已交换)" else "自定义区间分析 (A → B)",
                    fontWeight = FontWeight.SemiBold,
                    fontSize = 15.sp,
                    modifier = Modifier.weight(1f)
                )
                if (!isFullRange || endpointState.isSwapped) {
                    TextButton(
                        onClick = {
                            commitEndpoints(TripRangeEndpointState.full(minTs, maxTs), notifyFullAsNull = true)
                        }
                    ) {
                        Icon(Icons.Default.RestartAlt, contentDescription = null, modifier = Modifier.size(15.dp))
                        Spacer(Modifier.width(3.dp))
                        Text("重置全段", fontSize = 12.sp)
                    }
                }
            }

            // A / B offset header driven by the exact same TripRangeEndpointState
            val startElapsed = max(0.0, fractionToTs(sliderRange.start) - minTs)
            val endElapsed = max(0.0, fractionToTs(sliderRange.endInclusive) - minTs)
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween
            ) {
                Text(
                    text = "${endpointState.leftLabel}: ${TripFormatUtils.formatDuration(startElapsed)}",
                    fontSize = 11.5.sp,
                    fontFamily = FontFamily.Monospace,
                    fontWeight = FontWeight.SemiBold,
                    color = MaterialTheme.colorScheme.primary
                )
                Text(
                    text = "跨度 ${TripFormatUtils.formatDuration(max(0.0, endElapsed - startElapsed))}",
                    fontSize = 11.sp,
                    fontFamily = FontFamily.Monospace,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
                Text(
                    text = "${endpointState.rightLabel}: ${TripFormatUtils.formatDuration(endElapsed)}",
                    fontSize = 11.5.sp,
                    fontFamily = FontFamily.Monospace,
                    fontWeight = FontWeight.SemiBold,
                    color = MaterialTheme.colorScheme.primary
                )
            }

            RangeSlider(
                value = sliderRange,
                onValueChange = { next ->
                    sliderRange = next
                    isDragging = true
                    val sTs = fractionToTs(next.start)
                    val eTs = fractionToTs(next.endInclusive)
                    quickPreview = prefixIndex.quickPreview(sTs, eTs)
                    val full = next.start <= 0.002f && next.endInclusive >= 0.998f
                    onSelectedRangeChanged(if (full) null else Pair(sTs, eTs))
                },
                onValueChangeFinished = {
                    val sTs = fractionToTs(sliderRange.start)
                    val eTs = fractionToTs(sliderRange.endInclusive)
                    commitEndpoints(
                        endpointState.withNormalizedSlider(sTs, eTs, minTs, maxTs),
                        notifyFullAsNull = true
                    )
                },
                valueRange = 0f..1f,
                modifier = Modifier.fillMaxWidth()
            )

            // 微调（±5s）与交换起终点操作条：全部经由 TripRangeEndpointState 统一转换
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .horizontalScroll(rememberScrollState()),
                horizontalArrangement = Arrangement.spacedBy(6.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                val nudgeSec = 5.0
                FilledTonalButton(
                    onClick = { commitEndpoints(endpointState.nudgeA(-nudgeSec, minTs, maxTs)) },
                    shape = RoundedCornerShape(8.dp)
                ) { Text("A -5s", fontSize = 11.sp) }

                FilledTonalButton(
                    onClick = { commitEndpoints(endpointState.nudgeA(+nudgeSec, minTs, maxTs)) },
                    shape = RoundedCornerShape(8.dp)
                ) { Text("A +5s", fontSize = 11.sp) }

                FilledTonalButton(
                    onClick = { commitEndpoints(endpointState.swap(), notifyFullAsNull = isFullRange) },
                    shape = RoundedCornerShape(8.dp)
                ) {
                    Icon(Icons.Default.SwapHoriz, contentDescription = null, modifier = Modifier.size(14.dp))
                    Spacer(Modifier.width(2.dp))
                    Text("交换", fontSize = 11.sp)
                }

                FilledTonalButton(
                    onClick = { commitEndpoints(endpointState.nudgeB(-nudgeSec, minTs, maxTs)) },
                    shape = RoundedCornerShape(8.dp)
                ) { Text("B -5s", fontSize = 11.sp) }

                FilledTonalButton(
                    onClick = { commitEndpoints(endpointState.nudgeB(+nudgeSec, minTs, maxTs)) },
                    shape = RoundedCornerShape(8.dp)
                ) { Text("B +5s", fontSize = 11.sp) }
            }

            // Metrics grid: preview while dragging, full exact report when settled
            if (isDragging && quickPreview != null) {
                val p = quickPreview!!
                Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    RangeMetricCell("区间里程", String.format(Locale.US, "%.2f km", p.distanceKm), Modifier.weight(1f))
                    RangeMetricCell("平均车速", String.format(Locale.US, "%.1f km/h", p.avgSpeedKmh), Modifier.weight(1f))
                    RangeMetricCell(
                        "区间能耗",
                        p.avgWhPerKm?.let { String.format(Locale.US, "%.1f Wh/km", it) } ?: "--",
                        Modifier.weight(1f)
                    )
                }
            } else if (fullReport != null) {
                val r = fullReport!!
                Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    RangeMetricCell("区间里程", String.format(Locale.US, "%.2f km", r.distanceKm), Modifier.weight(1f))
                    RangeMetricCell("净耗 / 回充", String.format(Locale.US, "%.0f / %.0f Wh", r.netWh, r.regenWh), Modifier.weight(1f))
                    RangeMetricCell(
                        "平均能耗",
                        r.avgWhPerKm?.let { String.format(Locale.US, "%.1f Wh/km", it) } ?: "--",
                        Modifier.weight(1f)
                    )
                }
                Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    RangeMetricCell(
                        "均速 / 极速",
                        String.format(Locale.US, "%.1f / %.1f", r.avgSpeedKmh, r.maxSpeedKmh),
                        Modifier.weight(1f)
                    )
                    RangeMetricCell(
                        "爬升 / 下降",
                        if (r.elevationGainMeters != null || r.elevationLossMeters != null) {
                            String.format(
                                Locale.US,
                                "+%.0f / -%.0f m",
                                r.elevationGainMeters ?: 0.0,
                                r.elevationLossMeters ?: 0.0
                            )
                        } else {
                            "--"
                        },
                        Modifier.weight(1f)
                    )
                    RangeMetricCell(
                        "最低压 / 压差",
                        "${r.minVoltageV?.let { String.format(Locale.US, "%.1fV", it) } ?: "--"} / ${r.maxCellDeltaMv?.let { "${it}mV" } ?: "--"}",
                        Modifier.weight(1f)
                    )
                }

                // Quality & gap summary bar
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.SpaceBetween
                ) {
                    val gradeColor = when (r.dataQuality.grade.rawValue) {
                        "A" -> Color(0xFF00B894)
                        "B" -> MaterialTheme.colorScheme.primary
                        else -> Color(0xFFFF9500)
                    }
                    Surface(
                        shape = RoundedCornerShape(999.dp),
                        color = gradeColor.copy(alpha = 0.14f)
                    ) {
                        Text(
                            text = "质量 ${r.dataQuality.grade.label}",
                            fontSize = 10.sp,
                            fontWeight = FontWeight.SemiBold,
                            color = gradeColor,
                            modifier = Modifier.padding(horizontal = 7.dp, vertical = 2.dp)
                        )
                    }
                    Text(
                        text = "${r.dataQuality.pointCount} 点${if (r.dataQuality.gapCount > 0) " · ${r.dataQuality.gapCount} 处断连" else ""}${if (r.manualMarkers.isNotEmpty()) " · ${r.manualMarkers.size} 个打点" else ""}",
                        fontSize = 10.5.sp,
                        fontFamily = FontFamily.Monospace,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                }
            }
        }
    }
}

@Composable
private fun RangeMetricCell(
    label: String,
    value: String,
    modifier: Modifier = Modifier
) {
    Surface(
        modifier = modifier,
        shape = RoundedCornerShape(10.dp),
        color = MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.48f)
    ) {
        Column(
            modifier = Modifier.padding(horizontal = 9.dp, vertical = 7.dp),
            verticalArrangement = Arrangement.spacedBy(2.dp)
        ) {
            Text(
                text = label,
                fontSize = 10.sp,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                maxLines = 1
            )
            Text(
                text = value,
                fontSize = 12.5.sp,
                fontWeight = FontWeight.Bold,
                fontFamily = FontFamily.Monospace,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis
            )
        }
    }
}
