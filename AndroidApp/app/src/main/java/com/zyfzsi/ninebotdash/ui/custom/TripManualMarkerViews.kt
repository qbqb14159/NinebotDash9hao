// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.ui.custom

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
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
import androidx.compose.material.icons.filled.AddLocationAlt
import androidx.compose.material.icons.filled.BookmarkAdded
import androidx.compose.material.icons.filled.DeleteOutline
import androidx.compose.material.icons.filled.Edit
import androidx.compose.material.icons.filled.Flag
import androidx.compose.material.icons.filled.Timeline
import androidx.compose.material.icons.filled.Warning
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.FilterChip
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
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
import com.zyfzsi.ninebotdash.core.custom.TripManualMarkerKind
import com.zyfzsi.ninebotdash.custom.CustomFeatureStore
import com.zyfzsi.ninebotdash.custom.CustomRideSessionHub
import com.zyfzsi.ninebotdash.custom.RecordedTrip
import com.zyfzsi.ninebotdash.service.DashboardUiState
import java.util.Locale
import kotlin.math.max
import kotlin.math.roundToInt

/**
 * F04-1: 仪表页骑行中一键打点与 6 类快捷预设条（挂载在 CockpitTabContent）
 */
@Composable
fun LiveManualMarkerBar(
    state: DashboardUiState,
    customStore: CustomFeatureStore,
    modifier: Modifier = Modifier
) {
    val markersRev by customStore.manualMarkersRevision.collectAsState()
    val activeSessionId = CustomRideSessionHub.shared.currentSessionId
    val sessionMarkers = remember(activeSessionId, markersRev) {
        if (activeSessionId.isNullOrBlank()) emptyList()
        else customStore.manualMarkerStore.markersForRideSessionId(activeSessionId)
    }

    var feedbackText by remember { mutableStateOf<String?>(null) }
    var feedbackIsError by remember { mutableStateOf(false) }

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
                    imageVector = Icons.Default.AddLocationAlt,
                    contentDescription = null,
                    tint = MaterialTheme.colorScheme.primary,
                    modifier = Modifier.size(18.dp)
                )
                Spacer(Modifier.width(6.dp))
                Text(
                    text = "骑行中手动打点",
                    fontWeight = FontWeight.SemiBold,
                    fontSize = 15.sp,
                    modifier = Modifier.weight(1f)
                )
                Text(
                    text = if (activeSessionId != null) {
                        "本趟已打 ${sessionMarkers.size} 点"
                    } else {
                        "未在记录中"
                    },
                    fontSize = 11.5.sp,
                    fontFamily = FontFamily.Monospace,
                    color = if (activeSessionId != null) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurfaceVariant
                )
            }

            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .horizontalScroll(rememberScrollState()),
                horizontalArrangement = Arrangement.spacedBy(6.dp)
            ) {
                TripManualMarkerKind.entries.forEach { kind ->
                    FilledTonalButton(
                        enabled = activeSessionId != null,
                        onClick = {
                            customStore.addLiveManualMarker(
                                kind = kind,
                                snapshot = null
                            ) { res ->
                                res.onSuccess {
                                    feedbackIsError = false
                                    feedbackText = "已记录「${kind.displayName}」"
                                }.onFailure { err ->
                                    feedbackIsError = true
                                    feedbackText = err.message ?: "打点失败"
                                }
                            }
                        },
                        shape = RoundedCornerShape(10.dp)
                    ) {
                        Text(kind.displayName, fontSize = 12.sp, maxLines = 1)
                    }
                }
            }

            if (!feedbackText.isNullOrBlank()) {
                Text(
                    text = feedbackText!!,
                    fontSize = 11.5.sp,
                    color = if (feedbackIsError) Color(0xFFFF9500) else Color(0xFF00B894)
                )
            } else if (activeSessionId == null) {
                Text(
                    text = "开始骑行或投屏记录后，可一键记录路况异常、车辆异常、测试起终点与风景地点，归档后自动绑定。",
                    fontSize = 11.5.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
            }
        }
    }
}

/**
 * F04-2: 行程详情页手动打点卡片（挂载在 TripDetailScreen）
 * - 支持补录历史打点、编辑类型与备注、删除打点
 * - 支持点击任意 2 个打点一键送入 F03 自定义区间分析 (`TripManualMarker.rangeFromMarkers`)
 */
@Composable
fun TripManualMarkerDetailSection(
    trip: RecordedTrip,
    coreTrip: RideAnalyticsTrip,
    markers: List<TripManualMarker>,
    customStore: CustomFeatureStore,
    onAnalyzeRangeBetweenMarkers: (Pair<Double, Double>) -> Unit,
    modifier: Modifier = Modifier
) {
    var selectedForRange by remember(trip.id) { mutableStateOf<List<String>>(emptyList()) }
    var showAddDialog by remember { mutableStateOf(false) }
    var editingMarker by remember { mutableStateOf<TripManualMarker?>(null) }

    val selectedMarkers = remember(markers, selectedForRange) {
        selectedForRange.mapNotNull { id -> markers.firstOrNull { it.id == id } }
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
                    imageVector = Icons.Default.Flag,
                    contentDescription = null,
                    tint = MaterialTheme.colorScheme.primary,
                    modifier = Modifier.size(18.dp)
                )
                Spacer(Modifier.width(6.dp))
                Text(
                    text = "手动打点记录 (${markers.size})",
                    fontWeight = FontWeight.SemiBold,
                    fontSize = 15.sp,
                    modifier = Modifier.weight(1f)
                )
                TextButton(onClick = { showAddDialog = true }) {
                    Text("+ 补录打点", fontSize = 12.sp, fontWeight = FontWeight.SemiBold)
                }
            }

            if (selectedMarkers.size == 2) {
                val range = TripManualMarker.rangeFromMarkers(selectedMarkers[0], selectedMarkers[1])
                if (range != null) {
                    Button(
                        onClick = { onAnalyzeRangeBetweenMarkers(range) },
                        modifier = Modifier.fillMaxWidth(),
                        shape = RoundedCornerShape(10.dp)
                    ) {
                        Icon(Icons.Default.Timeline, contentDescription = null, modifier = Modifier.size(16.dp))
                        Spacer(Modifier.width(6.dp))
                        Text("分析所选 2 个打点之间的区间 (A → B)", fontSize = 12.5.sp, fontWeight = FontWeight.SemiBold)
                    }
                }
            } else if (markers.size >= 2) {
                Text(
                    text = "提示：勾选任意 2 个打点可一键联动上方「自定义区间分析 (A → B)」。",
                    fontSize = 11.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
            }

            if (markers.isEmpty()) {
                Text(
                    text = "本趟暂无手动打点记录，可点击右上角「+ 补录打点」添加标记。",
                    fontSize = 12.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
            } else {
                val tripStartTs = coreTrip.trackPoints.firstOrNull()?.timestamp ?: trip.summary.startedAt
                markers.forEachIndexed { idx, marker ->
                    if (idx > 0) HorizontalDivider(color = MaterialTheme.colorScheme.outline.copy(alpha = 0.28f))
                    val isSelected = selectedForRange.contains(marker.id)
                    val elapsed = max(0.0, marker.timestamp - tripStartTs)
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clickable {
                                selectedForRange = when {
                                    isSelected -> selectedForRange - marker.id
                                    selectedForRange.size >= 2 -> listOf(selectedForRange.last(), marker.id)
                                    else -> selectedForRange + marker.id
                                }
                            }
                            .padding(vertical = 6.dp),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Surface(
                            shape = RoundedCornerShape(8.dp),
                            color = if (isSelected) {
                                MaterialTheme.colorScheme.primary
                            } else {
                                MaterialTheme.colorScheme.primary.copy(alpha = 0.12f)
                            }
                        ) {
                            Text(
                                text = marker.kind.displayName,
                                fontSize = 10.5.sp,
                                fontWeight = FontWeight.SemiBold,
                                color = if (isSelected) MaterialTheme.colorScheme.onPrimary else MaterialTheme.colorScheme.primary,
                                modifier = Modifier.padding(horizontal = 7.dp, vertical = 3.dp)
                            )
                        }
                        Spacer(Modifier.width(8.dp))
                        Column(modifier = Modifier.weight(1f)) {
                            val telemetryLine = buildList {
                                add("+${TripFormatUtils.formatDuration(elapsed)}")
                                marker.speedKmh?.let { add(String.format(Locale.US, "%.1f km/h", it)) }
                                marker.powerWatts?.let { add("${it.roundToInt()} W") }
                                marker.socPercent?.let { add("$it%") }
                            }.joinToString(" · ")
                            Text(
                                text = telemetryLine,
                                fontSize = 11.5.sp,
                                fontFamily = FontFamily.Monospace,
                                fontWeight = FontWeight.Medium
                            )
                            if (!marker.note.isNullOrBlank()) {
                                Text(
                                    text = marker.note!!,
                                    fontSize = 11.5.sp,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                    maxLines = 2,
                                    overflow = TextOverflow.Ellipsis
                                )
                            }
                        }
                        IconButton(
                            onClick = { editingMarker = marker },
                            modifier = Modifier.size(30.dp)
                        ) {
                            Icon(Icons.Default.Edit, contentDescription = "编辑打点", modifier = Modifier.size(16.dp))
                        }
                        IconButton(
                            onClick = {
                                selectedForRange = selectedForRange - marker.id
                                customStore.manualMarkerStore.deleteMarkerAsync(marker.id)
                            },
                            modifier = Modifier.size(30.dp)
                        ) {
                            Icon(
                                Icons.Default.DeleteOutline,
                                contentDescription = "删除打点",
                                tint = MaterialTheme.colorScheme.error,
                                modifier = Modifier.size(16.dp)
                            )
                        }
                    }
                }
            }
        }
    }

    if (showAddDialog) {
        var selectedKind by remember { mutableStateOf(TripManualMarkerKind.GENERAL) }
        var noteDraft by remember { mutableStateOf("") }
        val midPoint = remember(coreTrip) {
            coreTrip.trackPoints.getOrNull(coreTrip.trackPoints.size / 2)
        }
        AlertDialog(
            onDismissRequest = { showAddDialog = false },
            title = { Text("补录历史打点", fontWeight = FontWeight.Bold) },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .horizontalScroll(rememberScrollState()),
                        horizontalArrangement = Arrangement.spacedBy(6.dp)
                    ) {
                        TripManualMarkerKind.entries.forEach { k ->
                            FilterChip(
                                selected = selectedKind == k,
                                onClick = { selectedKind = k },
                                label = { Text(k.displayName, fontSize = 11.5.sp) }
                            )
                        }
                    }
                    OutlinedTextField(
                        value = noteDraft,
                        onValueChange = { noteDraft = it },
                        placeholder = { Text("备注（可选）", fontSize = 13.sp) },
                        singleLine = true,
                        modifier = Modifier.fillMaxWidth()
                    )
                }
            },
            confirmButton = {
                Button(
                    onClick = {
                        val ts = midPoint?.timestamp ?: ((trip.summary.startedAt + trip.summary.endedAt) * 0.5)
                        customStore.manualMarkerStore.addHistoricalMarkerAsync(
                            tripId = trip.id,
                            kind = selectedKind,
                            timestamp = ts,
                            note = noteDraft,
                            latitude = midPoint?.latitude,
                            longitude = midPoint?.longitude,
                            speedKmh = midPoint?.speedKmh,
                            powerWatts = midPoint?.powerWatts,
                            socPercent = midPoint?.socPercent,
                            voltageV = midPoint?.voltageV,
                            currentA = midPoint?.currentA,
                            altitudeMeters = midPoint?.altitudeMeters,
                            elapsedSec = (ts - trip.summary.startedAt).takeIf { it.isFinite() && it >= 0.0 }
                        )
                        showAddDialog = false
                    }
                ) {
                    Text("保存")
                }
            },
            dismissButton = {
                TextButton(onClick = { showAddDialog = false }) { Text("取消") }
            }
        )
    }

    val toEdit = editingMarker
    if (toEdit != null) {
        var kindDraft by remember(toEdit.id) { mutableStateOf(toEdit.kind) }
        var noteDraft by remember(toEdit.id) { mutableStateOf(toEdit.note.orEmpty()) }
        AlertDialog(
            onDismissRequest = { editingMarker = null },
            title = { Text("编辑打点", fontWeight = FontWeight.Bold) },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .horizontalScroll(rememberScrollState()),
                        horizontalArrangement = Arrangement.spacedBy(6.dp)
                    ) {
                        TripManualMarkerKind.entries.forEach { k ->
                            FilterChip(
                                selected = kindDraft == k,
                                onClick = { kindDraft = k },
                                label = { Text(k.displayName, fontSize = 11.5.sp) }
                            )
                        }
                    }
                    OutlinedTextField(
                        value = noteDraft,
                        onValueChange = { noteDraft = it },
                        placeholder = { Text("备注（留空可清除）", fontSize = 13.sp) },
                        singleLine = true,
                        modifier = Modifier.fillMaxWidth()
                    )
                }
            },
            confirmButton = {
                Button(
                    onClick = {
                        customStore.manualMarkerStore.updateMarkerAsync(
                            markerId = toEdit.id,
                            kind = kindDraft,
                            note = noteDraft,
                            clearNote = noteDraft.isBlank()
                        )
                        editingMarker = null
                    }
                ) {
                    Text("更新")
                }
            },
            dismissButton = {
                TextButton(onClick = { editingMarker = null }) { Text("取消") }
            }
        )
    }
}

/**
 * F04-3: 未归属手动打点管理横幅与弹窗（挂载在 TripHistoryScreen 历史行程顶部）
 * - 用于管理草稿放弃、撤回合并/拆分后脱离原行程的手动打点，支持重新归属至任意正式行程或删除
 */
@Composable
fun UnassignedManualMarkersBanner(
    unassignedMarkers: List<TripManualMarker>,
    trips: List<RecordedTrip>,
    customStore: CustomFeatureStore,
    modifier: Modifier = Modifier
) {
    if (unassignedMarkers.isEmpty()) return
    var showManageDialog by remember { mutableStateOf(false) }

    Surface(
        modifier = modifier.fillMaxWidth(),
        shape = RoundedCornerShape(14.dp),
        color = Color(0xFFFF9500).copy(alpha = 0.13f),
        border = BorderStroke(1.dp, Color(0xFFFF9500).copy(alpha = 0.4f))
    ) {
        Row(
            modifier = Modifier.padding(12.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(10.dp)
        ) {
            Icon(
                imageVector = Icons.Default.BookmarkAdded,
                contentDescription = null,
                tint = Color(0xFFFF9500),
                modifier = Modifier.size(20.dp)
            )
            Column(modifier = Modifier.weight(1f)) {
                Text(
                    text = "有 ${unassignedMarkers.size} 条未归属手动打点",
                    fontWeight = FontWeight.SemiBold,
                    fontSize = 13.5.sp
                )
                Text(
                    text = "草稿放弃或撤回拆分后的打点已安全保留，可重新归属至历史行程或清理。",
                    fontSize = 11.5.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
            }
            FilledTonalButton(onClick = { showManageDialog = true }) {
                Text("管理", fontSize = 12.sp)
            }
        }
    }

    if (showManageDialog) {
        var reassignTargetMarker by remember { mutableStateOf<TripManualMarker?>(null) }
        AlertDialog(
            onDismissRequest = { showManageDialog = false },
            title = { Text("未归属手动打点 (${unassignedMarkers.size})", fontWeight = FontWeight.Bold) },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    unassignedMarkers.take(8).forEach { m ->
                        Surface(
                            shape = RoundedCornerShape(10.dp),
                            color = MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.5f),
                            modifier = Modifier.fillMaxWidth()
                        ) {
                            Row(
                                modifier = Modifier.padding(8.dp),
                                verticalAlignment = Alignment.CenterVertically
                            ) {
                                Column(modifier = Modifier.weight(1f)) {
                                    Text(
                                        text = "${m.kind.displayName} · ${TripFormatUtils.formatDateHeader(m.timestamp)}",
                                        fontSize = 12.sp,
                                        fontWeight = FontWeight.SemiBold
                                    )
                                    if (!m.note.isNullOrBlank()) {
                                        Text(
                                            text = m.note!!,
                                            fontSize = 11.sp,
                                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                                            maxLines = 1,
                                            overflow = TextOverflow.Ellipsis
                                        )
                                    }
                                }
                                if (trips.isNotEmpty()) {
                                    TextButton(onClick = { reassignTargetMarker = m }) {
                                        Text("归属", fontSize = 11.5.sp)
                                    }
                                }
                                IconButton(
                                    onClick = { customStore.manualMarkerStore.deleteMarkerAsync(m.id) },
                                    modifier = Modifier.size(28.dp)
                                ) {
                                    Icon(
                                        Icons.Default.DeleteOutline,
                                        contentDescription = "删除",
                                        tint = MaterialTheme.colorScheme.error,
                                        modifier = Modifier.size(16.dp)
                                    )
                                }
                            }
                        }
                    }
                }
            },
            confirmButton = {
                TextButton(onClick = { showManageDialog = false }) { Text("完成") }
            }
        )

        val markerToAssign = reassignTargetMarker
        if (markerToAssign != null) {
            AlertDialog(
                onDismissRequest = { reassignTargetMarker = null },
                title = { Text("选择归属行程", fontWeight = FontWeight.Bold) },
                text = {
                    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                        trips.take(6).forEach { trip ->
                            OutlinedButton(
                                onClick = {
                                    customStore.manualMarkerStore.reassignMarkerAsync(markerToAssign.id, trip.id)
                                    reassignTargetMarker = null
                                },
                                modifier = Modifier.fillMaxWidth()
                            ) {
                                Text(
                                    text = String.format(
                                        Locale.US,
                                        "%s · %.2f km",
                                        TripFormatUtils.formatDateHeader(trip.summary.startedAt),
                                        trip.summary.distanceKm
                                    ),
                                    fontSize = 12.sp
                                )
                            }
                        }
                    }
                },
                confirmButton = {
                    TextButton(onClick = { reassignTargetMarker = null }) { Text("取消") }
                }
            )
        }
    }
}
