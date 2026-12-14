// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.ui.custom

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.automirrored.filled.KeyboardArrowRight
import androidx.compose.material.icons.filled.DeleteOutline
import androidx.compose.material.icons.filled.History
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material.icons.filled.Restore
import androidx.compose.material.icons.filled.Save
import androidx.compose.material.icons.filled.Warning
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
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
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.zyfzsi.ninebotdash.custom.CustomFeatureStore
import com.zyfzsi.ninebotdash.custom.CustomFeatureUiState
import com.zyfzsi.ninebotdash.custom.CustomRideSessionHub
import com.zyfzsi.ninebotdash.custom.PendingRetryTripRecord
import com.zyfzsi.ninebotdash.custom.RecordedTrip
import com.zyfzsi.ninebotdash.custom.RecoverableTripDraft
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import kotlin.math.roundToInt

/**
 * 功能 #6：骑行黑匣子历史行程列表页
 * - 持久化错误横幅（带关闭按钮）
 * - 待重试保存队列卡片（支持手动立即重试）
 * - 崩溃未归档草稿恢复卡片（支持恢复归档 / 放弃确认）
 * - 累计里程 / 趟数 / 总时长汇总卡
 * - 进行中行程「保存归档」横幅
 * - 历史行程卡片列表（点击进入热力轨迹复盘，支持删除确认）
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun TripHistoryScreen(
    customState: CustomFeatureUiState,
    customStore: CustomFeatureStore,
    onBack: () -> Unit,
    onSelectTrip: (RecordedTrip) -> Unit
) {
    val trips = customState.recordedTrips
    val pendingRetries = customState.pendingFailedTrips
    val recoverableDrafts = customState.recoverableTripDrafts
    val persistenceError = customState.tripPersistenceErrorMessage

    var pendingDeleteTrip by remember { mutableStateOf<RecordedTrip?>(null) }
    var pendingDiscardDraft by remember { mutableStateOf<RecoverableTripDraft?>(null) }
    var activeDistanceKm by remember { mutableStateOf(CustomRideSessionHub.shared.currentSessionDistanceKm) }
    var activeTrackCount by remember { mutableStateOf(CustomRideSessionHub.shared.currentSessionTrackPointCount) }

    LaunchedEffect(Unit) {
        customStore.reloadRecordedTrips()
        activeDistanceKm = CustomRideSessionHub.shared.currentSessionDistanceKm
        activeTrackCount = CustomRideSessionHub.shared.currentSessionTrackPointCount
    }

    val totalDistanceKm = remember(trips) { trips.sumOf { it.summary.distanceKm } }
    val totalDurationSec = remember(trips) { trips.sumOf { it.summary.durationSec } }

    Scaffold(
        containerColor = MaterialTheme.colorScheme.background,
        topBar = {
            TopAppBar(
                title = { Text("骑行记录（黑匣子）", fontWeight = FontWeight.Bold, fontSize = 18.sp) },
                navigationIcon = {
                    IconButton(onClick = onBack) {
                        Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "返回")
                    }
                },
                colors = TopAppBarDefaults.topAppBarColors(
                    containerColor = MaterialTheme.colorScheme.background
                )
            )
        }
    ) { innerPadding ->
        LazyColumn(
            modifier = Modifier
                .fillMaxSize()
                .padding(innerPadding)
                .padding(horizontal = 16.dp, vertical = 10.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            // 0. 持久化/删除异常横幅
            if (!persistenceError.isNullOrBlank()) {
                item(key = "persistence_error_banner") {
                    Surface(
                        shape = RoundedCornerShape(14.dp),
                        color = MaterialTheme.colorScheme.errorContainer.copy(alpha = 0.7f),
                        border = BorderStroke(1.dp, MaterialTheme.colorScheme.error.copy(alpha = 0.45f)),
                        modifier = Modifier.fillMaxWidth()
                    ) {
                        Row(
                            modifier = Modifier.padding(12.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(10.dp)
                        ) {
                            Icon(
                                Icons.Default.Warning,
                                contentDescription = null,
                                tint = MaterialTheme.colorScheme.error,
                                modifier = Modifier.size(20.dp)
                            )
                            Text(
                                text = persistenceError,
                                fontSize = 12.sp,
                                color = MaterialTheme.colorScheme.onErrorContainer,
                                modifier = Modifier.weight(1f)
                            )
                            TextButton(onClick = { customStore.dismissTripPersistenceError() }) {
                                Text("关闭", fontSize = 12.sp)
                            }
                        }
                    }
                }
            }

            // 1. 累计统计卡
            item(key = "stats") {
                Card(
                    modifier = Modifier.fillMaxWidth(),
                    shape = RoundedCornerShape(16.dp),
                    colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surface)
                ) {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(16.dp),
                        horizontalArrangement = Arrangement.SpaceEvenly
                    ) {
                        SummaryStatColumn(
                            label = "累计里程",
                            value = String.format(Locale.US, "%.1f km", totalDistanceKm)
                        )
                        SummaryStatColumn(
                            label = "归档趟数",
                            value = "${trips.size} 趟"
                        )
                        SummaryStatColumn(
                            label = "累计时长",
                            value = TripFormatUtils.formatDuration(totalDurationSec)
                        )
                    }
                }
            }

            // 1.5 待重试保存行程卡片
            if (pendingRetries.isNotEmpty()) {
                items(pendingRetries, key = { "retry_${it.id}" }) { record ->
                    PendingRetryCard(
                        record = record,
                        onRetry = { customStore.retryFailedTrip(record.id) }
                    )
                }
            }

            // 1.6 崩溃未归档草稿恢复卡片
            if (recoverableDrafts.isNotEmpty()) {
                items(recoverableDrafts, key = { "draft_${it.sessionId}" }) { draft ->
                    RecoverableDraftCard(
                        draft = draft,
                        onRecover = { customStore.recoverTripDraft(draft.sessionId) },
                        onDiscard = { pendingDiscardDraft = draft }
                    )
                }
            }

            // 2. 进行中行程手动保存横幅
            if (activeDistanceKm >= CustomRideSessionHub.MIN_ARCHIVE_DISTANCE_KM) {
                item(key = "active_banner") {
                    Surface(
                        shape = RoundedCornerShape(14.dp),
                        color = MaterialTheme.colorScheme.primaryContainer.copy(alpha = 0.55f),
                        modifier = Modifier.fillMaxWidth()
                    ) {
                        Row(
                            modifier = Modifier.padding(14.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(10.dp)
                        ) {
                            Column(modifier = Modifier.weight(1f)) {
                                Text("当前有未归档行程", fontWeight = FontWeight.SemiBold, fontSize = 14.sp)
                                Text(
                                    text = String.format(
                                        Locale.US,
                                        "已骑行 %.2f km · 已采集 %d 个轨迹点",
                                        activeDistanceKm,
                                        activeTrackCount
                                    ),
                                    fontSize = 12.sp,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant
                                )
                            }
                            FilledTonalButton(
                                onClick = {
                                    customStore.archiveCurrentRideNow("manual")
                                    activeDistanceKm = CustomRideSessionHub.shared.currentSessionDistanceKm
                                    activeTrackCount = CustomRideSessionHub.shared.currentSessionTrackPointCount
                                }
                            ) {
                                Icon(Icons.Default.Save, contentDescription = null, modifier = Modifier.size(16.dp))
                                Spacer(Modifier.width(4.dp))
                                Text("保存归档", fontSize = 12.sp)
                            }
                        }
                    }
                }
            }

            // 3. 空态或列表
            if (trips.isEmpty()) {
                item(key = "empty") {
                    Card(
                        modifier = Modifier.fillMaxWidth(),
                        shape = RoundedCornerShape(16.dp),
                        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surface)
                    ) {
                        Column(
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(horizontal = 24.dp, vertical = 40.dp),
                            horizontalAlignment = Alignment.CenterHorizontally,
                            verticalArrangement = Arrangement.spacedBy(10.dp)
                        ) {
                            Icon(
                                Icons.Default.History,
                                contentDescription = null,
                                tint = MaterialTheme.colorScheme.onSurfaceVariant,
                                modifier = Modifier.size(36.dp)
                            )
                            Text("暂无骑行记录", fontWeight = FontWeight.SemiBold, fontSize = 16.sp)
                            Text(
                                text = "骑行里程 ≥ 100 米时，停止投屏、熄火 5 秒自动停流或清零行程时会自动归档，支持热力轨迹复盘与 GPX / CSV 导出。",
                                fontSize = 12.sp,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                                textAlign = TextAlign.Center
                            )
                        }
                    }
                }
            } else {
                items(trips, key = { it.id }) { trip ->
                    TripRowCard(
                        trip = trip,
                        onClick = { onSelectTrip(trip) },
                        onRequestDelete = { pendingDeleteTrip = trip }
                    )
                }
            }

            item(key = "bottom_spacer") {
                Spacer(Modifier.height(12.dp))
            }
        }
    }

    val toDelete = pendingDeleteTrip
    if (toDelete != null) {
        AlertDialog(
            onDismissRequest = { pendingDeleteTrip = null },
            title = { Text("删除这条骑行记录？", fontWeight = FontWeight.Bold) },
            text = {
                Text(
                    String.format(
                        Locale.US,
                        "%s · %.2f km（删除后无法恢复）",
                        TripFormatUtils.formatDateHeader(toDelete.summary.startedAt),
                        toDelete.summary.distanceKm
                    )
                )
            },
            confirmButton = {
                Button(
                    onClick = {
                        customStore.deleteRecordedTrip(toDelete.id)
                        pendingDeleteTrip = null
                    },
                    colors = ButtonDefaults.buttonColors(containerColor = MaterialTheme.colorScheme.error)
                ) {
                    Text("删除")
                }
            },
            dismissButton = {
                TextButton(onClick = { pendingDeleteTrip = null }) {
                    Text("取消")
                }
            }
        )
    }

    val toDiscard = pendingDiscardDraft
    if (toDiscard != null) {
        AlertDialog(
            onDismissRequest = { pendingDiscardDraft = null },
            title = { Text("放弃未归档草稿？", fontWeight = FontWeight.Bold) },
            text = {
                Text(
                    String.format(
                        Locale.US,
                        "%s · %.2f km · %d 个轨迹点（放弃后草稿将被永久清理，无法恢复）",
                        TripFormatUtils.formatDateHeader(toDiscard.startedAt),
                        toDiscard.distanceKm,
                        toDiscard.trackPointCount
                    )
                )
            },
            confirmButton = {
                Button(
                    onClick = {
                        customStore.discardTripDraft(toDiscard.sessionId, forceDiscardWholeTrip = false)
                        pendingDiscardDraft = null
                    },
                    colors = ButtonDefaults.buttonColors(containerColor = MaterialTheme.colorScheme.error)
                ) {
                    Text("确认放弃")
                }
            },
            dismissButton = {
                TextButton(onClick = { pendingDiscardDraft = null }) {
                    Text("取消")
                }
            }
        )
    }
}

@Composable
private fun PendingRetryCard(
    record: PendingRetryTripRecord,
    onRetry: () -> Unit
) {
    val summary = record.frozenPacket?.summary ?: record.trip.summary
    Surface(
        shape = RoundedCornerShape(14.dp),
        color = Color(0xFFFF9500).copy(alpha = 0.14f),
        border = BorderStroke(1.dp, Color(0xFFFF9500).copy(alpha = 0.45f)),
        modifier = Modifier.fillMaxWidth()
    ) {
        Column(modifier = Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth()) {
                Icon(Icons.Default.Warning, contentDescription = null, tint = Color(0xFFFF9500), modifier = Modifier.size(18.dp))
                Spacer(Modifier.width(6.dp))
                Text(
                    text = "待重试保存的行程",
                    fontWeight = FontWeight.SemiBold,
                    fontSize = 14.sp,
                    modifier = Modifier.weight(1f)
                )
                Text(
                    text = "已重试 ${record.retryCount} 次",
                    fontSize = 11.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
            }
            Text(
                text = String.format(
                    Locale.US,
                    "%s · %.2f km · %s",
                    TripFormatUtils.formatDateHeader(summary.startedAt),
                    summary.distanceKm,
                    TripFormatUtils.formatDuration(summary.durationSec)
                ),
                fontSize = 12.sp,
                fontFamily = FontFamily.Monospace
            )
            Text(
                text = record.lastErrorMessage,
                fontSize = 11.5.sp,
                color = MaterialTheme.colorScheme.onSurfaceVariant
            )
            Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.End) {
                FilledTonalButton(onClick = onRetry) {
                    Icon(Icons.Default.Refresh, contentDescription = null, modifier = Modifier.size(16.dp))
                    Spacer(Modifier.width(4.dp))
                    Text("立即重试保存", fontSize = 12.sp)
                }
            }
        }
    }
}

@Composable
private fun RecoverableDraftCard(
    draft: RecoverableTripDraft,
    onRecover: () -> Unit,
    onDiscard: () -> Unit
) {
    Surface(
        shape = RoundedCornerShape(14.dp),
        color = MaterialTheme.colorScheme.secondaryContainer.copy(alpha = 0.55f),
        border = BorderStroke(1.dp, MaterialTheme.colorScheme.primary.copy(alpha = 0.35f)),
        modifier = Modifier.fillMaxWidth()
    ) {
        Column(modifier = Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth()) {
                Icon(Icons.Default.Restore, contentDescription = null, tint = MaterialTheme.colorScheme.primary, modifier = Modifier.size(18.dp))
                Spacer(Modifier.width(6.dp))
                Text(
                    text = "发现未归档骑行草稿",
                    fontWeight = FontWeight.SemiBold,
                    fontSize = 14.sp,
                    modifier = Modifier.weight(1f)
                )
                if (draft.hadCorruptedTrackTail) {
                    Surface(
                        shape = RoundedCornerShape(999.dp),
                        color = Color(0xFFFF9500).copy(alpha = 0.2f)
                    ) {
                        Text(
                            text = "尾部已修复",
                            fontSize = 10.sp,
                            color = Color(0xFFFF9500),
                            modifier = Modifier.padding(horizontal = 6.dp, vertical = 2.dp)
                        )
                    }
                }
            }
            Text(
                text = String.format(
                    Locale.US,
                    "%s · %.2f km · %s · %d 个轨迹点",
                    TripFormatUtils.formatDateHeader(draft.startedAt),
                    draft.distanceKm,
                    TripFormatUtils.formatDuration(draft.durationSec),
                    draft.trackPointCount
                ),
                fontSize = 12.sp,
                fontFamily = FontFamily.Monospace
            )
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(8.dp, Alignment.End)
            ) {
                OutlinedButton(onClick = onDiscard) {
                    Text("放弃", fontSize = 12.sp)
                }
                Button(onClick = onRecover) {
                    Icon(Icons.Default.Restore, contentDescription = null, modifier = Modifier.size(16.dp))
                    Spacer(Modifier.width(4.dp))
                    Text("恢复归档", fontSize = 12.sp)
                }
            }
        }
    }
}

@Composable
private fun SummaryStatColumn(label: String, value: String) {
    Column(horizontalAlignment = Alignment.CenterHorizontally) {
        Text(
            text = value,
            fontSize = 17.sp,
            fontWeight = FontWeight.Bold,
            fontFamily = FontFamily.Monospace
        )
        Spacer(Modifier.height(2.dp))
        Text(
            text = label,
            fontSize = 11.sp,
            color = MaterialTheme.colorScheme.onSurfaceVariant
        )
    }
}

@Composable
private fun TripRowCard(
    trip: RecordedTrip,
    onClick: () -> Unit,
    onRequestDelete: () -> Unit
) {
    val s = trip.summary
    Card(
        modifier = Modifier
            .fillMaxWidth()
            .clickable { onClick() },
        shape = RoundedCornerShape(16.dp),
        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surface)
    ) {
        Column(modifier = Modifier.padding(14.dp)) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically
            ) {
                Text(
                    text = TripFormatUtils.formatDateHeader(s.startedAt),
                    fontWeight = FontWeight.SemiBold,
                    fontSize = 14.sp,
                    modifier = Modifier.weight(1f)
                )
                Surface(
                    shape = RoundedCornerShape(999.dp),
                    color = MaterialTheme.colorScheme.secondaryContainer.copy(alpha = 0.7f)
                ) {
                    Text(
                        text = TripFormatUtils.archiveReasonLabel(s.archiveReason),
                        fontSize = 10.sp,
                        fontWeight = FontWeight.Medium,
                        color = MaterialTheme.colorScheme.onSecondaryContainer,
                        modifier = Modifier.padding(horizontal = 8.dp, vertical = 3.dp)
                    )
                }
                IconButton(
                    onClick = onRequestDelete,
                    modifier = Modifier.size(32.dp)
                ) {
                    Icon(
                        Icons.Default.DeleteOutline,
                        contentDescription = "删除记录",
                        tint = MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier.size(18.dp)
                    )
                }
            }

            Spacer(Modifier.height(8.dp))

            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.Bottom
            ) {
                Text(
                    text = String.format(Locale.US, "%.2f", s.distanceKm),
                    fontSize = 26.sp,
                    fontWeight = FontWeight.Bold,
                    fontFamily = FontFamily.Monospace,
                    color = MaterialTheme.colorScheme.primary
                )
                Text(
                    text = " km",
                    fontSize = 13.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.padding(bottom = 3.dp)
                )
                Spacer(Modifier.weight(1f))
                Text(
                    text = "${TripFormatUtils.formatDuration(s.durationSec)} · 均速 ${String.format(Locale.US, "%.1f", s.avgSpeedKmh)} km/h",
                    fontSize = 12.sp,
                    fontFamily = FontFamily.Monospace,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.padding(bottom = 3.dp)
                )
            }

            Spacer(Modifier.height(6.dp))

            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically
            ) {
                val whText = s.avgWhPerKm?.let { "${it.roundToInt()} Wh/km" } ?: "-- Wh/km"
                val trackText = if (trip.trackPoints.size >= 2) "${trip.trackPoints.size} 个轨迹点" else "仅统计摘要"
                Text(
                    text = "能耗 $whText · 极速 ${String.format(Locale.US, "%.1f", s.maxSpeedKmh)} km/h · $trackText",
                    fontSize = 11.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.weight(1f)
                )
                Icon(
                    Icons.AutoMirrored.Filled.KeyboardArrowRight,
                    contentDescription = null,
                    tint = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.size(18.dp)
                )
            }
        }
    }
}

internal object TripFormatUtils {
    fun formatDateHeader(timestampSec: Double): String {
        val ms = if (timestampSec.isFinite()) (timestampSec * 1000.0).toLong() else 0L
        val fmt = SimpleDateFormat("MM月dd日 HH:mm", Locale.CHINA)
        return fmt.format(Date(ms))
    }

    fun formatDuration(durationSec: Double): String {
        val total = durationSec.roundToInt().coerceAtLeast(0)
        val hours = total / 3600
        val minutes = (total % 3600) / 60
        val seconds = total % 60
        return when {
            hours > 0 -> String.format(Locale.US, "%dh %02dm", hours, minutes)
            minutes > 0 -> String.format(Locale.US, "%dm %02ds", minutes, seconds)
            else -> "${seconds}s"
        }
    }

    fun archiveReasonLabel(reason: String): String = when (reason) {
        "vehicle_powered_off" -> "熄火自动归档"
        "ble_disconnected" -> "断连自动归档"
        "stop_streaming" -> "停流自动归档"
        "reset_trip" -> "清零前归档"
        "crash_recovery" -> "崩溃恢复归档"
        "manual" -> "手动归档"
        else -> reason
    }
}
