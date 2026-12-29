// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.ui.custom

import android.content.Context
import android.content.Intent
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.Code
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.ExpandLess
import androidx.compose.material.icons.filled.ExpandMore
import androidx.compose.material.icons.filled.LocalOffer
import androidx.compose.material.icons.filled.LocationOff
import androidx.compose.material.icons.filled.Save
import androidx.compose.material.icons.filled.Share
import androidx.compose.material.icons.filled.Shield
import androidx.compose.material.icons.filled.TableChart
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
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
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.lerp
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.core.content.FileProvider
import com.zyfzsi.ninebotdash.core.custom.OdometerCalibrationAnalyzer
import com.zyfzsi.ninebotdash.core.custom.OdometerCalibrationReport
import com.zyfzsi.ninebotdash.custom.CustomFeatureStore
import com.zyfzsi.ninebotdash.custom.CustomTripArchiveSummary
import com.zyfzsi.ninebotdash.custom.RecordedTrip
import com.zyfzsi.ninebotdash.custom.TripGeoMath
import com.zyfzsi.ninebotdash.core.custom.RideAnalyticsTrackPoint
import com.zyfzsi.ninebotdash.core.custom.RidePlaybackEngine
import com.zyfzsi.ninebotdash.custom.recalculatingHistoryMetrics
import com.zyfzsi.ninebotdash.custom.toCoreTrip
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.File
import java.util.Locale
import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.max
import kotlin.math.roundToInt

internal class RouteProjection(
    private val minLat: Double, maxLat: Double, private val minLon: Double, maxLon: Double,
    private val cosLat: Double, val spanMeters: Double
) {
    private val spanX = max(1e-6, (maxLon - minLon) * cosLat).toFloat()
    private val spanY = max(1e-6, maxLat - minLat).toFloat()

    inner class Viewport(size: androidx.compose.ui.geometry.Size, pad: Float) {
        private val scale = minOf(
            (size.width - 2 * pad).coerceAtLeast(1f) / spanX,
            (size.height - 2 * pad).coerceAtLeast(1f) / spanY
        )
        private val left = (size.width - spanX * scale) / 2
        private val bottom = (size.height + spanY * scale) / 2

        fun offset(latitude: Double, longitude: Double) = Offset(
            left + ((longitude - minLon) * cosLat).toFloat() * scale,
            bottom - (latitude - minLat).toFloat() * scale
        )
    }
}

private class DetailRoute(val engine: RidePlaybackEngine, val summary: CustomTripArchiveSummary) {
    val segments = ArrayList<List<RideAnalyticsTrackPoint>>()
    var count = 0
        private set
    val projection: RouteProjection

    init {
        val points = engine.displayPoints
        var start = -1
        var minLat = 90.0
        var maxLat = -90.0
        var minLon = 180.0
        var maxLon = -180.0
        var sumLat = 0.0
        for ((i, point) in points.withIndex()) {
            val valid = point.hasValidCoordinate
            if (start >= 0 && (!valid || engine.startsNewSegment(i))) {
                segments.add(points.subList(start, i))
                start = -1
            }
            if (!valid) continue
            if (start < 0) start = i
            count++
            sumLat += point.latitude
            minLat = minOf(minLat, point.latitude)
            maxLat = maxOf(maxLat, point.latitude)
            minLon = minOf(minLon, point.longitude)
            maxLon = maxOf(maxLon, point.longitude)
        }
        if (start >= 0) segments.add(points.subList(start, points.size))
        val cosLat = cos(sumLat / max(1, count) * PI / 180.0).coerceAtLeast(0.1)
        val span = if (count == 0) 0.0 else TripGeoMath.haversineMeters(minLat, minLon, maxLat, maxLon)
        projection = RouteProjection(minLat, maxLat, minLon, maxLon, cosLat, max(10.0, span))
    }

    fun positionAt(timestamp: Double): RideAnalyticsTrackPoint? {
        val points = engine.displayPoints
        val index = points.binarySearchBy(timestamp) { it.timestamp }
        return points.getOrNull(index)?.takeIf { it.hasValidCoordinate }
    }
}

enum class TripHeatmapMode(val title: String) {
    SPEED("车速着色"),
    POWER("功率着色")
}

/**
 * 功能 #6：骑行黑匣子行程复盘详情页
 * - 等比墨卡托投影热力着色轨迹图（离线可用、支持车速 / 功率切换 + 起终点标 + 比例尺）
 * - 一键导出 GPX 1.1 / CSV / 无损 JSON（FileProvider + ACTION_SEND）
 * - 行程概览、能耗 / 电池极值、Schema v2 进阶维度分析与行程备注编辑
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun TripDetailScreen(
    trip: RecordedTrip,
    customStore: CustomFeatureStore,
    cellDeltaPeak: TripCellDeltaPeak? = null,
    onBack: () -> Unit
) {
    val context = LocalContext.current
    var currentTrip by remember(trip) { mutableStateOf(trip) }
    var route by remember(trip) { mutableStateOf<DetailRoute?>(null) }
    LaunchedEffect(trip) {
        route = withContext(Dispatchers.Default) {
            val history = trip.recalculatingHistoryMetrics()
            DetailRoute(RidePlaybackEngine(history.toCoreTrip()), history.summary)
        }
    }
    val loaded = route
    val summary = loaded?.summary ?: currentTrip.summary
    val peakPoint = remember(loaded, cellDeltaPeak) {
        cellDeltaPeak?.sample?.takeIf { it.hasValidCoordinate }?.let { sample ->
            loaded?.positionAt(sample.timestamp)?.takeIf { it.cellDeltaMv == sample.cellDeltaMv }
        }
    }
    val cursor = remember(loaded) { mutableStateOf<RideAnalyticsTrackPoint?>(null) }

    var heatmapMode by remember { mutableStateOf(TripHeatmapMode.SPEED) }
    var exportError by remember { mutableStateOf<String?>(null) }
    var confirmDelete by remember { mutableStateOf(false) }
    var showSharePoster by remember { mutableStateOf(false) }
    var showPrivacyZonesSheet by remember { mutableStateOf(false) }
    var maskStartEndForExport by remember { mutableStateOf(true) }
    val customState by customStore.uiState.collectAsState()
    val privacyZones by customStore.privacyZones.collectAsState()
    val privacyStorageState by customStore.privacyStorageState.collectAsState()
    val metadataRevision by customStore.metadataRevision.collectAsState()
    val manualMarkersRevision by customStore.manualMarkersRevision.collectAsState()
    val tripMarkers = remember(currentTrip.id, manualMarkersRevision) {
        customStore.manualMarkerStore.markersForTripId(currentTrip.id)
    }
    var highlightedRange by remember(trip.id) { mutableStateOf<Pair<Double, Double>?>(null) }
    var markerRangeRequest by remember(trip.id) { mutableStateOf<TripRangeExternalRequest?>(null) }
    var nextMarkerRangeRequestId by remember(trip.id) { mutableStateOf(0L) }
    val tripSidecarMeta = remember(currentTrip.id, metadataRevision) {
        customStore.tripMetadata(currentTrip.id)
    }
    val knownTags = remember(metadataRevision) { customStore.allKnownTripTags() }
    var expandTagsSnapshot by remember(trip.id) { mutableStateOf(false) }
    var customTagDraft by remember(trip.id) { mutableStateOf("") }
    var vehicleSnapshotDraft by remember(trip.id) { mutableStateOf(tripSidecarMeta.vehicleSnapshotName.orEmpty()) }
    var batterySnapshotDraft by remember(trip.id) { mutableStateOf(tripSidecarMeta.batterySnapshotLabel.orEmpty()) }
    var modTagDraft by remember(trip.id) { mutableStateOf(tripSidecarMeta.modTag.orEmpty()) }
    var snapshotFeedback by remember(trip.id) { mutableStateOf<String?>(null) }
    var noteDraft by remember(trip.id) { mutableStateOf(trip.summary.note.orEmpty()) }
    var isSavingNote by remember(trip.id) { mutableStateOf(false) }
    var noteFeedback by remember(trip.id) { mutableStateOf<String?>(null) }
    var v3Bundle by remember(trip) { mutableStateOf<RideV3TripDetailBundle?>(null) }
    var odometerReport by remember(trip.id) { mutableStateOf<OdometerCalibrationReport?>(null) }

    LaunchedEffect(loaded, customState.effectiveOdometerMultiplier, metadataRevision) {
        val engine = loaded?.engine ?: return@LaunchedEffect
        val sidecarMeta = customStore.rideSidecarStore.metadata(currentTrip.id)
        val bundle = computeRideV3TripDetailBundle(engine, sidecarMeta)
        v3Bundle = bundle
        odometerReport = kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.Default) {
            OdometerCalibrationAnalyzer.analyze(
                trip = bundle.coreTrip,
                snapshot = sidecarMeta.odometerSnapshot,
                currentEffectiveMultiplier = customState.effectiveOdometerMultiplier
            )
        }
    }

    val v2Cells = remember(summary) { buildExtendedV2Cells(summary) }

    Scaffold(
        containerColor = MaterialTheme.colorScheme.background,
        topBar = {
            TopAppBar(
                title = { Text("行程复盘", fontWeight = FontWeight.Bold, fontSize = 18.sp) },
                navigationIcon = {
                    IconButton(onClick = onBack) {
                        Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "返回")
                    }
                },
                actions = {
                    IconButton(onClick = { showSharePoster = true }) {
                        Icon(
                            Icons.Default.Share,
                            contentDescription = "隐私脱敏分享卡片"
                        )
                    }
                    IconButton(onClick = { confirmDelete = true }) {
                        Icon(
                            Icons.Default.Delete,
                            contentDescription = "删除行程",
                            tint = MaterialTheme.colorScheme.error
                        )
                    }
                },
                colors = TopAppBarDefaults.topAppBarColors(
                    containerColor = MaterialTheme.colorScheme.background
                )
            )
        }
    ) { innerPadding ->
        Column(
            modifier = Modifier
                .fillMaxSize()
                .padding(innerPadding)
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 16.dp, vertical = 10.dp),
            verticalArrangement = Arrangement.spacedBy(14.dp)
        ) {
            // 1. 热力轨迹复盘卡
            DetailSectionCard {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Text("热力轨迹复盘", fontWeight = FontWeight.SemiBold, fontSize = 15.sp, modifier = Modifier.weight(1f))
                    Text(
                        text = loaded?.let { "${it.count} 点" } ?: "加载中…",
                        fontSize = 12.sp,
                        fontFamily = FontFamily.Monospace,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                }
                Spacer(Modifier.height(8.dp))
                Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    TripHeatmapMode.entries.forEach { mode ->
                        FilterChip(
                            selected = heatmapMode == mode,
                            onClick = { heatmapMode = mode },
                            label = { Text(mode.title, fontSize = 12.sp) },
                            modifier = Modifier.weight(1f)
                        )
                    }
                }
                Spacer(Modifier.height(10.dp))

                if (cellDeltaPeak != null) {
                    Text("${cellDeltaPeak.title} · ${cellDeltaPeak.millivolts} mV", fontWeight = FontWeight.SemiBold)
                    Text(cellDeltaPeak.details, fontSize = 12.sp)
                    if (loaded != null && cellDeltaPeak.sample != null) {
                        Text(if (peakPoint == null) "无可靠定位，未标记峰值" else "紫色标记为峰值位置（纠偏后）", fontSize = 12.sp)
                    }
                    Spacer(Modifier.height(8.dp))
                }
                if (loaded == null) {
                    Spacer(Modifier.height(250.dp))
                } else if (loaded.count > 0) {
                    TripHeatmapCanvas(
                        route = loaded,
                        peak = peakPoint,
                        cursor = { cursor.value },
                        mode = heatmapMode,
                        maxSpeedKmh = max(20.0, summary.maxSpeedKmh),
                        peakPowerWatts = max(1200.0, summary.peakPowerWatts),
                        highlightedRange = highlightedRange,
                        modifier = Modifier
                            .fillMaxWidth()
                            .height(250.dp)
                    )
                    Spacer(Modifier.height(10.dp))
                    HeatmapLegendBar(
                        mode = heatmapMode,
                        maxSpeedKmh = max(20.0, summary.maxSpeedKmh),
                        peakPowerWatts = max(1200.0, summary.peakPowerWatts)
                    )
                } else {
                    Surface(
                        shape = RoundedCornerShape(12.dp),
                        color = MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.45f),
                        modifier = Modifier.fillMaxWidth()
                    ) {
                        Column(
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(horizontal = 20.dp, vertical = 32.dp),
                            horizontalAlignment = Alignment.CenterHorizontally,
                            verticalArrangement = Arrangement.spacedBy(8.dp)
                        ) {
                            Icon(
                                Icons.Default.LocationOff,
                                contentDescription = null,
                                tint = MaterialTheme.colorScheme.onSurfaceVariant,
                                modifier = Modifier.size(28.dp)
                            )
                            Text(
                                text = "本趟未采集到足够的 GPS 轨迹点，以下展示遥测统计摘要。",
                                fontSize = 12.sp,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                                textAlign = TextAlign.Center
                            )
                        }
                    }
                }
            }

            val activeV3 = v3Bundle
            if (activeV3 != null && loaded != null) {
                RideV3DualCurveCard(rows = activeV3.chartRows) { index ->
                    cursor.value = loaded.engine.displayPoints[index].takeIf { it.hasValidCoordinate }
                }
            }

            // 2. 一键导出 GPX / CSV（F06 隐私脱敏）/ JSON（无损私有备份）
            DetailSectionCard {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Text(
                        "导出数据（视频 HUD 叠加 / 跨端备份）",
                        fontWeight = FontWeight.SemiBold,
                        fontSize = 15.sp,
                        modifier = Modifier.weight(1f)
                    )
                    TextButton(onClick = { showPrivacyZonesSheet = true }) {
                        Icon(Icons.Default.Shield, contentDescription = null, modifier = Modifier.size(14.dp))
                        Spacer(Modifier.width(3.dp))
                        Text("隐私区 (${privacyZones.count { it.isEnabled }})", fontSize = 11.5.sp)
                    }
                }
                Text(
                    text = "GPX / CSV 导出自动应用起终点与自定义隐私区屏蔽（fail-closed）；无损 JSON 为私有备份，保留完整轨迹。",
                    fontSize = 12.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
                Spacer(Modifier.height(6.dp))
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Text("GPX / CSV 启用起终点 300m 脱敏", fontSize = 12.5.sp, modifier = Modifier.weight(1f))
                    Switch(checked = maskStartEndForExport, onCheckedChange = { maskStartEndForExport = it })
                }
                if (!privacyStorageState.isHealthy) {
                    Spacer(Modifier.height(6.dp))
                    Text(
                        text = privacyStorageState.failureMessage ?: "隐私区存储异常，已阻止 GPX / CSV 对外导出",
                        fontSize = 11.5.sp,
                        color = MaterialTheme.colorScheme.error
                    )
                }
                Spacer(Modifier.height(8.dp))
                Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Button(
                        enabled = privacyStorageState.isHealthy,
                        onClick = {
                            customStore.exportMaskedTripFile(
                                trip = currentTrip,
                                isGpx = true,
                                maskStartEndRegion = maskStartEndForExport
                            ).onSuccess { file ->
                                runCatching {
                                    shareExportedFile(context, file, "application/gpx+xml")
                                }.onFailure { exportError = it.localizedMessage ?: "分享 GPX 失败" }
                            }.onFailure { err ->
                                exportError = err.localizedMessage ?: "导出 GPX 失败"
                            }
                        },
                        modifier = Modifier.weight(1f),
                        shape = RoundedCornerShape(12.dp)
                    ) {
                        Icon(Icons.Default.Share, contentDescription = null, modifier = Modifier.size(15.dp))
                        Spacer(Modifier.width(4.dp))
                        Text("GPX", fontWeight = FontWeight.SemiBold, fontSize = 12.sp)
                    }
                    OutlinedButton(
                        enabled = privacyStorageState.isHealthy,
                        onClick = {
                            customStore.exportMaskedTripFile(
                                trip = currentTrip,
                                isGpx = false,
                                maskStartEndRegion = maskStartEndForExport
                            ).onSuccess { file ->
                                runCatching {
                                    shareExportedFile(context, file, "text/csv")
                                }.onFailure { exportError = it.localizedMessage ?: "分享 CSV 失败" }
                            }.onFailure { err ->
                                exportError = err.localizedMessage ?: "导出 CSV 失败"
                            }
                        },
                        modifier = Modifier.weight(1f),
                        shape = RoundedCornerShape(12.dp)
                    ) {
                        Icon(Icons.Default.TableChart, contentDescription = null, modifier = Modifier.size(15.dp))
                        Spacer(Modifier.width(4.dp))
                        Text("CSV", fontWeight = FontWeight.SemiBold, fontSize = 12.sp)
                    }
                    OutlinedButton(
                        onClick = {
                            runCatching {
                                val file = customStore.exportSingleTripJsonFile(currentTrip)
                                shareExportedFile(context, file, "application/json")
                            }.onFailure { exportError = it.localizedMessage ?: "导出 JSON 失败" }
                        },
                        modifier = Modifier.weight(1f),
                        shape = RoundedCornerShape(12.dp)
                    ) {
                        Icon(Icons.Default.Code, contentDescription = null, modifier = Modifier.size(15.dp))
                        Spacer(Modifier.width(4.dp))
                        Text("JSON", fontWeight = FontWeight.SemiBold, fontSize = 12.sp)
                    }
                }
            }

            // 3. 行程概览
            DetailSectionCard {
                Row(modifier = Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                    Text("行程概览", fontWeight = FontWeight.SemiBold, fontSize = 15.sp, modifier = Modifier.weight(1f))
                    Text(
                        text = TripFormatUtils.formatDateHeader(summary.startedAt),
                        fontSize = 12.sp,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                }
                Spacer(Modifier.height(10.dp))
                Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    DetailStatCell("校准总里程", String.format(Locale.US, "%.2f km", summary.distanceKm), Modifier.weight(1f))
                    DetailStatCell("骑行时长", TripFormatUtils.formatDuration(summary.durationSec), Modifier.weight(1f))
                }
                Spacer(Modifier.height(8.dp))
                Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    DetailStatCell("平均车速", String.format(Locale.US, "%.1f km/h", summary.avgSpeedKmh), Modifier.weight(1f))
                    DetailStatCell("最高极速", String.format(Locale.US, "%.1f km/h", summary.maxSpeedKmh), Modifier.weight(1f))
                }
            }

            // 4. 能耗与电池极值统计
            DetailSectionCard {
                Text("能耗与电池极值", fontWeight = FontWeight.SemiBold, fontSize = 15.sp)
                Spacer(Modifier.height(10.dp))
                Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    DetailStatCell(
                        "平均能耗",
                        summary.avgWhPerKm?.let { String.format(Locale.US, "%.1f Wh/km", it) } ?: "--",
                        Modifier.weight(1f)
                    )
                    DetailStatCell(
                        "消耗 / 回收",
                        String.format(Locale.US, "%.0f / %.0f Wh", summary.consumedWh, summary.regenWh),
                        Modifier.weight(1f)
                    )
                }
                Spacer(Modifier.height(8.dp))
                Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    DetailStatCell("峰值输出功率", "${summary.peakPowerWatts.roundToInt()} W", Modifier.weight(1f))
                    DetailStatCell("峰值回充功率", "${summary.peakRegenWatts.roundToInt()} W", Modifier.weight(1f))
                }
                Spacer(Modifier.height(8.dp))
                Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    DetailStatCell("最高压差", summary.maxCellDeltaMv?.let { "$it mV" } ?: "--", Modifier.weight(1f))
                    DetailStatCell(
                        "最高电芯 / MOS 温",
                        "${summary.maxCellTempC?.let { String.format(Locale.US, "%.0f°", it) } ?: "--"} / ${summary.maxMosTempC?.let { String.format(Locale.US, "%.0f°", it) } ?: "--"}",
                        Modifier.weight(1f)
                    )
                }
            }

            // 5. 进阶维度分析（Schema v2，按需展示非空维度）
            if (v2Cells.isNotEmpty()) {
                DetailSectionCard {
                    Text("进阶维度分析", fontWeight = FontWeight.SemiBold, fontSize = 15.sp)
                    Spacer(Modifier.height(10.dp))
                    val rows = v2Cells.chunked(2)
                    rows.forEachIndexed { rowIdx, pair ->
                        if (rowIdx > 0) Spacer(Modifier.height(8.dp))
                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            horizontalArrangement = Arrangement.spacedBy(8.dp)
                        ) {
                            DetailStatCell(pair[0].first, pair[0].second, Modifier.weight(1f))
                            if (pair.size > 1) {
                                DetailStatCell(pair[1].first, pair[1].second, Modifier.weight(1f))
                            } else {
                                Spacer(Modifier.weight(1f))
                            }
                        }
                    }
                }
            }

            // 5.5 F03 自定义区间分析、F04 手动打点管理 + Ride V3 深度分析面板
            if (activeV3 != null && loaded != null) {
                TripRangeAnalysisSection(
                    coreTrip = activeV3.coreTrip,
                    manualMarkers = tripMarkers,
                    externalRangeRequest = markerRangeRequest,
                    onSelectedRangeChanged = { highlightedRange = it }
                )
                TripManualMarkerDetailSection(
                    trip = currentTrip,
                    coreTrip = activeV3.coreTrip,
                    markers = tripMarkers,
                    customStore = customStore,
                    onAnalyzeRangeBetweenMarkers = { range ->
                        nextMarkerRangeRequestId += 1L
                        markerRangeRequest = TripRangeExternalRequest(
                            requestId = nextMarkerRangeRequestId,
                            startTimestamp = range.first,
                            endTimestamp = range.second
                        )
                    }
                )
                RideV3AnalyticsTabsCard(bundle = activeV3)
                odometerReport?.let { odoReport ->
                    RideV3OdometerCalibrationCard(
                        report = odoReport,
                        currentEffectiveMultiplier = customState.effectiveOdometerMultiplier,
                        onApplySuggestedMultiplier = { suggested ->
                            customStore.applySuggestedOdometerMultiplier(suggested)
                        }
                    )
                }
                RideV3OfflinePlaybackCard(loaded.engine, loaded.projection)
            }

            // 5.8 标签与车辆配置快照（与 iOS TripDetailView 1:1 对齐）
            DetailSectionCard {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .clickable { expandTagsSnapshot = !expandTagsSnapshot },
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Icon(
                        imageVector = Icons.Default.LocalOffer,
                        contentDescription = null,
                        tint = MaterialTheme.colorScheme.primary,
                        modifier = Modifier.size(18.dp)
                    )
                    Spacer(Modifier.width(6.dp))
                    Text(
                        text = "标签与车辆配置快照",
                        fontWeight = FontWeight.SemiBold,
                        fontSize = 15.sp,
                        modifier = Modifier.weight(1f)
                    )
                    if (tripSidecarMeta.tags.isNotEmpty()) {
                        Text(
                            text = tripSidecarMeta.tags.joinToString("·"),
                            fontSize = 11.5.sp,
                            color = MaterialTheme.colorScheme.primary,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                            modifier = Modifier.padding(end = 4.dp)
                        )
                    }
                    Icon(
                        imageVector = if (expandTagsSnapshot) Icons.Default.ExpandLess else Icons.Default.ExpandMore,
                        contentDescription = if (expandTagsSnapshot) "收起" else "展开",
                        tint = MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier.size(20.dp)
                    )
                }
                if (expandTagsSnapshot) {
                    Spacer(Modifier.height(10.dp))
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .horizontalScroll(rememberScrollState()),
                        horizontalArrangement = Arrangement.spacedBy(6.dp)
                    ) {
                        for (tag in knownTags) {
                            val selected = tripSidecarMeta.tags.contains(tag)
                            FilterChip(
                                selected = selected,
                                onClick = {
                                    customStore.toggleTripTag(currentTrip.id, tag)
                                    snapshotFeedback = null
                                },
                                label = { Text("#$tag", fontSize = 12.sp) }
                            )
                        }
                    }
                    Spacer(Modifier.height(8.dp))
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp)
                    ) {
                        OutlinedTextField(
                            value = customTagDraft,
                            onValueChange = { customTagDraft = it },
                            placeholder = { Text("自定义标签", fontSize = 12.5.sp) },
                            singleLine = true,
                            modifier = Modifier.weight(1f),
                            shape = RoundedCornerShape(12.dp)
                        )
                        OutlinedButton(
                            enabled = customTagDraft.trim().removePrefix("#").trim().isNotEmpty(),
                            onClick = {
                                customStore.addCustomTripTag(currentTrip.id, customTagDraft)
                                customTagDraft = ""
                                snapshotFeedback = "已添加标签"
                            }
                        ) {
                            Icon(Icons.Default.Add, contentDescription = null, modifier = Modifier.size(16.dp))
                            Spacer(Modifier.width(2.dp))
                            Text("添加", fontSize = 12.sp)
                        }
                    }
                    Spacer(Modifier.height(8.dp))
                    OutlinedTextField(
                        value = vehicleSnapshotDraft,
                        onValueChange = {
                            vehicleSnapshotDraft = it
                            snapshotFeedback = null
                        },
                        placeholder = { Text("车辆快照（如：九号 M95c）", fontSize = 12.5.sp) },
                        singleLine = true,
                        modifier = Modifier.fillMaxWidth(),
                        shape = RoundedCornerShape(12.dp)
                    )
                    Spacer(Modifier.height(6.dp))
                    OutlinedTextField(
                        value = batterySnapshotDraft,
                        onValueChange = {
                            batterySnapshotDraft = it
                            snapshotFeedback = null
                        },
                        placeholder = { Text("电池快照（如：72V50Ah 磷酸铁锂）", fontSize = 12.5.sp) },
                        singleLine = true,
                        modifier = Modifier.fillMaxWidth(),
                        shape = RoundedCornerShape(12.dp)
                    )
                    Spacer(Modifier.height(6.dp))
                    OutlinedTextField(
                        value = modTagDraft,
                        onValueChange = {
                            modTagDraft = it
                            snapshotFeedback = null
                        },
                        placeholder = { Text("改装对照标签（如：半热熔胎 / 原厂控）", fontSize = 12.5.sp) },
                        singleLine = true,
                        modifier = Modifier.fillMaxWidth(),
                        shape = RoundedCornerShape(12.dp)
                    )
                    Spacer(Modifier.height(8.dp))
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        if (!snapshotFeedback.isNullOrEmpty()) {
                            Text(
                                text = snapshotFeedback ?: "",
                                fontSize = 11.5.sp,
                                color = MaterialTheme.colorScheme.primary,
                                modifier = Modifier.weight(1f)
                            )
                        } else {
                            Spacer(Modifier.weight(1f))
                        }
                        FilledTonalButton(
                            onClick = {
                                customStore.updateTripConfigSnapshot(
                                    tripId = currentTrip.id,
                                    vehicleSnapshotName = vehicleSnapshotDraft,
                                    batterySnapshotLabel = batterySnapshotDraft,
                                    modTag = modTagDraft
                                )
                                snapshotFeedback = "已保存快照"
                            }
                        ) {
                            Icon(Icons.Default.Save, contentDescription = null, modifier = Modifier.size(16.dp))
                            Spacer(Modifier.width(4.dp))
                            Text("保存快照", fontSize = 12.sp)
                        }
                    }
                }
            }

            // 6. 行程备注编辑与保存
            DetailSectionCard {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Text("行程备注", fontWeight = FontWeight.SemiBold, fontSize = 15.sp, modifier = Modifier.weight(1f))
                    if (!noteFeedback.isNullOrEmpty()) {
                        Text(
                            text = noteFeedback ?: "",
                            fontSize = 11.5.sp,
                            color = MaterialTheme.colorScheme.primary
                        )
                    }
                }
                Spacer(Modifier.height(8.dp))
                OutlinedTextField(
                    value = noteDraft,
                    onValueChange = {
                        noteDraft = it
                        noteFeedback = null
                    },
                    placeholder = { Text("记录路况、胎压/改装状态或续航感受...", fontSize = 13.sp) },
                    minLines = 2,
                    maxLines = 4,
                    modifier = Modifier.fillMaxWidth(),
                    shape = RoundedCornerShape(12.dp)
                )
                Spacer(Modifier.height(8.dp))
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.End
                ) {
                    FilledTonalButton(
                        enabled = !isSavingNote,
                        onClick = {
                            isSavingNote = true
                            noteFeedback = null
                            customStore.updateRecordedTripNote(currentTrip.id, noteDraft) { result ->
                                isSavingNote = false
                                result.onSuccess { updated ->
                                    if (updated != null) {
                                        currentTrip = updated
                                        noteDraft = updated.summary.note.orEmpty()
                                        noteFeedback = "已保存并同步"
                                    } else {
                                        noteFeedback = "未找到行程文件"
                                    }
                                }.onFailure { err ->
                                    noteFeedback = "保存失败：${err.localizedMessage ?: "未知错误"}"
                                }
                            }
                        }
                    ) {
                        Icon(Icons.Default.Save, contentDescription = null, modifier = Modifier.size(16.dp))
                        Spacer(Modifier.width(4.dp))
                        Text(if (isSavingNote) "保存中..." else "保存备注", fontSize = 12.sp)
                    }
                }
            }

            Spacer(Modifier.height(10.dp))
        }
    }

    if (exportError != null) {
        AlertDialog(
            onDismissRequest = { exportError = null },
            title = { Text("导出失败", fontWeight = FontWeight.Bold) },
            text = { Text(exportError ?: "") },
            confirmButton = {
                TextButton(onClick = { exportError = null }) { Text("确定") }
            }
        )
    }

    val shareV3 = v3Bundle
    if (showSharePoster && shareV3 != null) {
        RideV3SharePosterDialog(
            coreTrip = shareV3.coreTrip,
            customStore = customStore,
            onDismiss = { showSharePoster = false }
        )
    }

    if (showPrivacyZonesSheet) {
        PrivacyZonesSheet(
            customStore = customStore,
            onDismiss = { showPrivacyZonesSheet = false }
        )
    }

    if (confirmDelete) {
        AlertDialog(
            onDismissRequest = { confirmDelete = false },
            title = { Text("删除这条骑行记录？", fontWeight = FontWeight.Bold) },
            text = { Text("删除后将无法恢复。") },
            confirmButton = {
                Button(
                    onClick = {
                        customStore.deleteRecordedTrip(currentTrip.id)
                        confirmDelete = false
                        onBack()
                    },
                    colors = ButtonDefaults.buttonColors(containerColor = MaterialTheme.colorScheme.error)
                ) {
                    Text("删除")
                }
            },
            dismissButton = {
                TextButton(onClick = { confirmDelete = false }) { Text("取消") }
            }
        )
    }
}

private fun buildExtendedV2Cells(s: CustomTripArchiveSummary): List<Pair<String, String>> {
    val cells = mutableListOf<Pair<String, String>>()
    s.movingDurationSec?.takeIf { it > 0.0 && it.isFinite() }?.let {
        cells.add("移动时长" to TripFormatUtils.formatDuration(it))
    }
    s.movingAvgSpeedKmh?.takeIf { it > 0.0 && it.isFinite() }?.let {
        cells.add("移动均速" to String.format(Locale.US, "%.1f km/h", it))
    }
    if (s.elevationGainMeters != null || s.elevationLossMeters != null) {
        val up = s.elevationGainMeters?.let { String.format(Locale.US, "+%.0f m", it) } ?: "--"
        val down = s.elevationLossMeters?.let { String.format(Locale.US, "-%.0f m", it) } ?: "--"
        cells.add("累计爬升 / 下降" to "$up / $down")
    }
    if (s.startSocPercent != null || s.endSocPercent != null) {
        val start = s.startSocPercent?.let { "$it%" } ?: "--"
        val end = s.endSocPercent?.let { "$it%" } ?: "--"
        cells.add("起止电量 (SOC)" to "$start → $end")
    }
    if (s.startVoltageV != null || s.endVoltageV != null) {
        val start = s.startVoltageV?.let { String.format(Locale.US, "%.1fV", it) } ?: "--"
        val end = s.endVoltageV?.let { String.format(Locale.US, "%.1fV", it) } ?: "--"
        cells.add("起止电压" to "$start → $end")
    }
    if (s.peakDischargeCurrentA != null || s.peakChargeCurrentA != null) {
        val dis = s.peakDischargeCurrentA?.let { String.format(Locale.US, "%.1f A", it) } ?: "--"
        val chg = s.peakChargeCurrentA?.let { String.format(Locale.US, "%.1f A", it) } ?: "--"
        cells.add("峰值放电 / 回充电流" to "$dis / $chg")
    }
    if (s.minFrontTireBar != null || s.minRearTireBar != null) {
        val f = s.minFrontTireBar?.let { String.format(Locale.US, "%.2f", it) } ?: "--"
        val r = s.minRearTireBar?.let { String.format(Locale.US, "%.2f", it) } ?: "--"
        cells.add("最低前 / 后胎压" to "$f / $r bar")
    }
    s.bmsConsumedAhDelta?.takeIf { it.isFinite() }?.let {
        cells.add("库仑计净耗电" to String.format(Locale.US, "%.2f Ah", it))
    }
    if (!s.weatherText.isNullOrBlank() || s.ambientTempC != null) {
        val w = s.weatherText?.takeIf { it.isNotBlank() } ?: "--"
        val t = s.ambientTempC?.let { String.format(Locale.US, "%.0f°C", it) } ?: "--"
        cells.add("骑行天气 / 气温" to "$w · $t")
    }
    return cells
}

@Composable
private fun TripHeatmapCanvas(
    route: DetailRoute,
    peak: RideAnalyticsTrackPoint?,
    cursor: () -> RideAnalyticsTrackPoint?,
    mode: TripHeatmapMode,
    maxSpeedKmh: Double,
    peakPowerWatts: Double,
    highlightedRange: Pair<Double, Double>? = null,
    modifier: Modifier = Modifier
) {
    val segments = route.segments
    val projection = route.projection

    Box(
        modifier = modifier
            .clip(RoundedCornerShape(12.dp))
            .background(Color(0xFF0D111A))
    ) {
        Canvas(modifier = Modifier.fillMaxSize().graphicsLayer()) {
            val viewport = projection.Viewport(size, 26.dp.toPx())

            val gridColor = Color.White.copy(alpha = 0.06f)
            for (i in 1..4) {
                val gx = size.width * (i / 5f)
                val gy = size.height * (i / 5f)
                drawLine(gridColor, Offset(gx, 0f), Offset(gx, size.height), strokeWidth = 1f)
                drawLine(gridColor, Offset(0f, gy), Offset(size.width, gy), strokeWidth = 1f)
            }

            fun toOffset(pt: RideAnalyticsTrackPoint) = viewport.offset(pt.latitude, pt.longitude)

            val strokePx = 4.dp.toPx()
            for (seg in segments) {
                for (i in 0 until seg.lastIndex) {
                    val p0 = seg[i]
                    val p1 = seg[i + 1]
                    val c = segmentHeatColor(
                        p0 = p0,
                        p1 = p1,
                        mode = mode,
                        maxSpeedKmh = maxSpeedKmh,
                        peakPowerWatts = peakPowerWatts
                    )
                    val inHighlight = highlightedRange == null ||
                        (p0.timestamp <= highlightedRange.second && p1.timestamp >= highlightedRange.first)
                    val startPt = toOffset(p0)
                    val endPt = toOffset(p1)
                    if (highlightedRange != null && !inHighlight) {
                        drawLine(
                            color = c.copy(alpha = 0.25f),
                            start = startPt,
                            end = endPt,
                            strokeWidth = strokePx * 0.85f,
                            cap = StrokeCap.Round
                        )
                    } else if (highlightedRange != null) {
                        drawLine(
                            color = Color(0xFF38BDF8).copy(alpha = 0.35f),
                            start = startPt,
                            end = endPt,
                            strokeWidth = strokePx * 2.1f,
                            cap = StrokeCap.Round
                        )
                        drawLine(
                            color = c,
                            start = startPt,
                            end = endPt,
                            strokeWidth = strokePx * 1.45f,
                            cap = StrokeCap.Round
                        )
                    } else {
                        drawLine(
                            color = c,
                            start = startPt,
                            end = endPt,
                            strokeWidth = strokePx,
                            cap = StrokeCap.Round
                        )
                    }
                }
            }

            if (segments.isNotEmpty()) {
                val startOff = toOffset(segments.first().first())
                val endOff = toOffset(segments.last().last())
                drawCircle(Color.White, radius = 7.dp.toPx(), center = startOff)
                drawCircle(Color(0xFF34C759), radius = 5.dp.toPx(), center = startOff)
                drawCircle(Color.White, radius = 7.dp.toPx(), center = endOff)
                drawCircle(Color(0xFFFF3B30), radius = 5.dp.toPx(), center = endOff)
            }
            peak?.let {
                drawCircle(Color.White, 9.dp.toPx(), toOffset(it))
                drawCircle(Color(0xFFAF52DE), 7.dp.toPx(), toOffset(it))
            }
        }

        Row(
            modifier = Modifier
                .align(Alignment.TopStart)
                .padding(8.dp)
                .clip(RoundedCornerShape(8.dp))
                .background(Color.Black.copy(alpha = 0.55f))
                .padding(horizontal = 8.dp, vertical = 4.dp),
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                Box(Modifier.size(7.dp).clip(CircleShape).background(Color(0xFF34C759)))
                Text("起点", fontSize = 10.sp, color = Color.White)
            }
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                Box(Modifier.size(7.dp).clip(CircleShape).background(Color(0xFFFF3B30)))
                Text("终点", fontSize = 10.sp, color = Color.White)
            }
        }

        // The cursor invalidates only this overlay; the full heatmap stays cached.
        Canvas(Modifier.fillMaxSize()) {
            val point = cursor() ?: return@Canvas
            val center = projection.Viewport(size, 26.dp.toPx()).offset(point.latitude, point.longitude)
            drawCircle(Color.White, 7.dp.toPx(), center)
            drawCircle(Color(0xFF0A84FF), 5.dp.toPx(), center)
        }

        val spanText = if (projection.spanMeters >= 1000.0) {
            String.format(Locale.US, "跨度 %.2f km", projection.spanMeters / 1000.0)
        } else {
            String.format(Locale.US, "跨度 %.0f m", projection.spanMeters)
        }
        Text(
            text = spanText,
            fontSize = 10.sp,
            fontFamily = FontFamily.Monospace,
            color = Color.White.copy(alpha = 0.78f),
            modifier = Modifier
                .align(Alignment.BottomEnd)
                .padding(8.dp)
                .clip(RoundedCornerShape(6.dp))
                .background(Color.Black.copy(alpha = 0.55f))
                .padding(horizontal = 7.dp, vertical = 3.dp)
        )
    }
}

private val speedStops = listOf(
    Color(0xFF0A84FF), Color(0xFF32D2FF), Color(0xFF34C759),
    Color(0xFFFFD60A), Color(0xFFFF9500), Color(0xFFFF3B30)
)
private val powerStops = listOf(Color(0xFF32D2FF), Color(0xFF0A84FF), Color(0xFFFF9500), Color(0xFFFF3B30))

private fun segmentHeatColor(
    p0: RideAnalyticsTrackPoint,
    p1: RideAnalyticsTrackPoint,
    mode: TripHeatmapMode,
    maxSpeedKmh: Double,
    peakPowerWatts: Double
): Color {
    return when (mode) {
        TripHeatmapMode.SPEED -> {
            val s0 = p0.speedKmh.takeIf { p0.hasValidSpeed }
            val s1 = p1.speedKmh.takeIf { p1.hasValidSpeed }
            val avgSpeed = when {
                s0 != null && s1 != null -> (s0 + s1) * 0.5
                s0 != null -> s0
                s1 != null -> s1
                else -> 0.0
            }
            val t = (avgSpeed / max(10.0, maxSpeedKmh)).coerceIn(0.0, 1.0).toFloat()
            interpolateGradient(t, speedStops)
        }
        TripHeatmapMode.POWER -> {
            val a = p0.powerWatts
            val b = p1.powerWatts
            val pwr = if (a != null && b != null) (a + b) * 0.5 else a ?: b ?: 0.0
            if (pwr < -15.0) {
                Color(0xFF34C759)
            } else {
                val t = (pwr / max(500.0, peakPowerWatts)).coerceIn(0.0, 1.0).toFloat()
                interpolateGradient(t, powerStops)
            }
        }
    }
}

private fun interpolateGradient(t: Float, stops: List<Color>): Color {
    if (stops.size <= 1) return stops.firstOrNull() ?: Color.Cyan
    val clamped = t.coerceIn(0f, 1f)
    val scaled = clamped * (stops.size - 1)
    val idx = scaled.toInt().coerceIn(0, stops.lastIndex - 1)
    val frac = scaled - idx
    return lerp(stops[idx], stops[idx + 1], frac)
}

@Composable
private fun HeatmapLegendBar(
    mode: TripHeatmapMode,
    maxSpeedKmh: Double,
    peakPowerWatts: Double
) {
    val colors = if (mode == TripHeatmapMode.SPEED) {
        listOf(
            Color(0xFF0A84FF),
            Color(0xFF32D2FF),
            Color(0xFF34C759),
            Color(0xFFFFD60A),
            Color(0xFFFF9500),
            Color(0xFFFF3B30)
        )
    } else {
        listOf(
            Color(0xFF34C759),
            Color(0xFF32D2FF),
            Color(0xFF0A84FF),
            Color(0xFFFF9500),
            Color(0xFFFF3B30)
        )
    }
    Row(
        modifier = Modifier.fillMaxWidth(),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp)
    ) {
        Text(
            text = if (mode == TripHeatmapMode.SPEED) "0 km/h" else "回充",
            fontSize = 11.sp,
            fontFamily = FontFamily.Monospace,
            color = MaterialTheme.colorScheme.onSurfaceVariant
        )
        Box(
            modifier = Modifier
                .weight(1f)
                .height(7.dp)
                .clip(RoundedCornerShape(999.dp))
                .background(Brush.horizontalGradient(colors))
        )
        Text(
            text = if (mode == TripHeatmapMode.SPEED) {
                String.format(Locale.US, "%.0f km/h", maxSpeedKmh)
            } else {
                String.format(Locale.US, "%.0f W", peakPowerWatts)
            },
            fontSize = 11.sp,
            fontFamily = FontFamily.Monospace,
            color = MaterialTheme.colorScheme.onSurfaceVariant
        )
    }
}

@Composable
private fun DetailSectionCard(content: @Composable () -> Unit) {
    Card(
        modifier = Modifier.fillMaxWidth(),
        shape = RoundedCornerShape(16.dp),
        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surface)
    ) {
        Column(modifier = Modifier.padding(14.dp)) {
            content()
        }
    }
}

@Composable
private fun DetailStatCell(title: String, value: String, modifier: Modifier = Modifier) {
    Surface(
        modifier = modifier,
        shape = RoundedCornerShape(12.dp),
        color = MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.45f)
    ) {
        Column(
            modifier = Modifier.padding(horizontal = 12.dp, vertical = 10.dp),
            verticalArrangement = Arrangement.spacedBy(2.dp)
        ) {
            Text(
                text = title,
                fontSize = 11.sp,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis
            )
            Text(
                text = value,
                fontSize = 15.sp,
                fontWeight = FontWeight.Bold,
                fontFamily = FontFamily.Monospace,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis
            )
        }
    }
}

private fun shareExportedFile(context: Context, file: File, mimeType: String) {
    val uri = FileProvider.getUriForFile(context, "${context.packageName}.fileprovider", file)
    val intent = Intent(Intent.ACTION_SEND).apply {
        type = mimeType
        putExtra(Intent.EXTRA_STREAM, uri)
        putExtra(Intent.EXTRA_SUBJECT, file.name)
        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
    }
    context.startActivity(Intent.createChooser(intent, "导出骑行轨迹 (${file.name})"))
}
