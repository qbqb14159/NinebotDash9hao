// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.ui.custom

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.CheckCircle
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.ErrorOutline
import androidx.compose.material.icons.filled.Restore
import androidx.compose.material.icons.filled.Warning
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateMapOf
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
import com.zyfzsi.ninebotdash.custom.BackupConflictDecision
import com.zyfzsi.ninebotdash.custom.BackupPreviewCategory
import com.zyfzsi.ninebotdash.custom.BackupPreviewItem
import com.zyfzsi.ninebotdash.custom.BackupRestoreExecutionReport
import com.zyfzsi.ninebotdash.custom.BackupRestorePlan
import com.zyfzsi.ninebotdash.custom.BackupRestorePreviewReport
import com.zyfzsi.ninebotdash.custom.BackupRestoreProgress
import com.zyfzsi.ninebotdash.custom.CustomFeatureStore
import java.util.Locale

/**
 * F07: Backup / Import Preview & Transactional Restore sheet (1:1 parity with iOS).
 * Shows backup summary, 6-category breakdown chips, per-item conflict decision picker
 * (default safe insert-only), progress bar, and execution result.
 */
@OptIn(ExperimentalMaterial3Api::class, ExperimentalLayoutApi::class)
@Composable
fun BackupRestorePreviewSheet(
    preview: BackupRestorePreviewReport,
    customStore: CustomFeatureStore,
    onDismiss: () -> Unit,
    onRestoreFinished: (BackupRestoreExecutionReport) -> Unit
) {
    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)
    val decisions = remember(preview) {
        mutableStateMapOf<String, BackupConflictDecision>().apply {
            for (item in preview.newItems) {
                put(item.id, BackupConflictDecision.IMPORT_AS_NEW_ONLY)
            }
            for (item in preview.exactDuplicateItems + preview.idConflictItems +
                preview.suspectedDuplicateItems + preview.deletedLocallyItems) {
                put(item.id, BackupConflictDecision.SKIP)
            }
        }
    }

    var selectedFilter by remember { mutableStateOf<BackupPreviewCategory?>(null) }
    var isRestoring by remember { mutableStateOf(false) }
    var progress by remember { mutableStateOf<BackupRestoreProgress?>(null) }
    var executionResult by remember { mutableStateOf<BackupRestoreExecutionReport?>(null) }

    val displayedItems = remember(preview, selectedFilter) {
        val all = preview.allItems
        if (selectedFilter == null) all else all.filter { it.category == selectedFilter }
    }

    val pendingActionCount = remember(decisions.toMap(), preview) {
        decisions.count { (_, d) -> d != BackupConflictDecision.SKIP }
    }

    ModalBottomSheet(
        onDismissRequest = { if (!isRestoring) onDismiss() },
        sheetState = sheetState,
        containerColor = MaterialTheme.colorScheme.surface
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 16.dp)
                .padding(bottom = 24.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically
            ) {
                Icon(
                    imageVector = Icons.Default.Restore,
                    contentDescription = null,
                    tint = MaterialTheme.colorScheme.primary,
                    modifier = Modifier.size(22.dp)
                )
                Spacer(Modifier.width(8.dp))
                Column(modifier = Modifier.weight(1f)) {
                    Text(
                        text = "备份与导入预览",
                        fontWeight = FontWeight.Bold,
                        fontSize = 18.sp
                    )
                    Text(
                        text = formatSubtitle(preview),
                        fontSize = 11.5.sp,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis
                    )
                }
                IconButton(onClick = { if (!isRestoring) onDismiss() }, enabled = !isRestoring) {
                    Icon(Icons.Default.Close, contentDescription = "关闭")
                }
            }

            Surface(
                shape = RoundedCornerShape(14.dp),
                color = MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.55f),
                modifier = Modifier.fillMaxWidth()
            ) {
                Column(
                    modifier = Modifier.padding(12.dp),
                    verticalArrangement = Arrangement.spacedBy(6.dp)
                ) {
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.SpaceBetween
                    ) {
                        Text(
                            text = "行程 ${preview.totalTripCount} 条",
                            fontWeight = FontWeight.SemiBold,
                            fontSize = 13.sp
                        )
                        Text(
                            text = String.format(Locale.US, "%.2f km", preview.totalDistanceMeters / 1000.0),
                            fontWeight = FontWeight.SemiBold,
                            fontFamily = FontFamily.Monospace,
                            fontSize = 13.sp,
                            color = MaterialTheme.colorScheme.primary
                        )
                        Text(
                            text = "约 ${formatBytes(preview.estimatedAdditionalStorageBytes)}",
                            fontSize = 12.sp,
                            fontFamily = FontFamily.Monospace,
                            color = MaterialTheme.colorScheme.onSurfaceVariant
                        )
                    }
                    if (preview.dateRangeStart != null && preview.dateRangeEnd != null) {
                        Text(
                            text = "${TripFormatUtils.formatDateHeader(preview.dateRangeStart)} ~ ${TripFormatUtils.formatDateHeader(preview.dateRangeEnd)}",
                            fontSize = 11.5.sp,
                            color = MaterialTheme.colorScheme.onSurfaceVariant
                        )
                    }
                    val extras = buildList {
                        if (preview.sidecarsInBackup.isNotEmpty()) add("元数据 ${preview.sidecarsInBackup.size}")
                        if (preview.manualMarkersInBackup.isNotEmpty()) add("打点 ${preview.manualMarkersInBackup.size}")
                        if (preview.vehicleProfilesInBackup.isNotEmpty()) add("车辆档案 ${preview.vehicleProfilesInBackup.size}")
                    }
                    if (extras.isNotEmpty()) {
                        Text(
                            text = "附加数据：${extras.joinToString(" · ")}",
                            fontSize = 11.sp,
                            color = MaterialTheme.colorScheme.primary
                        )
                    }
                }
            }

            if (preview.associatedDataWarnings.isNotEmpty()) {
                Surface(
                    shape = RoundedCornerShape(12.dp),
                    color = Color(0xFFFF9500).copy(alpha = 0.14f),
                    border = BorderStroke(1.dp, Color(0xFFFF9500).copy(alpha = 0.45f)),
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Row(
                        modifier = Modifier.padding(10.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp)
                    ) {
                        Icon(
                            Icons.Default.Warning,
                            contentDescription = null,
                            tint = Color(0xFFFF9500),
                            modifier = Modifier.size(18.dp)
                        )
                        Text(
                            text = preview.associatedDataWarnings.take(2).joinToString("；"),
                            fontSize = 11.5.sp,
                            color = MaterialTheme.colorScheme.onSurface
                        )
                    }
                }
            }

            FlowRow(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(6.dp),
                verticalArrangement = Arrangement.spacedBy(4.dp)
            ) {
                CategoryFilterChip(
                    label = "全部 (${preview.allItems.size})",
                    selected = selectedFilter == null,
                    onClick = { selectedFilter = null }
                )
                CategoryFilterChip(
                    label = "可新增 (${preview.newItems.size})",
                    selected = selectedFilter == BackupPreviewCategory.NEW,
                    onClick = { selectedFilter = BackupPreviewCategory.NEW }
                )
                CategoryFilterChip(
                    label = "完全重复 (${preview.exactDuplicateItems.size})",
                    selected = selectedFilter == BackupPreviewCategory.EXACT_DUPLICATE,
                    onClick = { selectedFilter = BackupPreviewCategory.EXACT_DUPLICATE }
                )
                CategoryFilterChip(
                    label = "冲突 (${preview.idConflictItems.size})",
                    selected = selectedFilter == BackupPreviewCategory.ID_CONFLICT,
                    onClick = { selectedFilter = BackupPreviewCategory.ID_CONFLICT }
                )
                CategoryFilterChip(
                    label = "疑似重复 (${preview.suspectedDuplicateItems.size})",
                    selected = selectedFilter == BackupPreviewCategory.SUSPECTED_DUPLICATE,
                    onClick = { selectedFilter = BackupPreviewCategory.SUSPECTED_DUPLICATE }
                )
                CategoryFilterChip(
                    label = "已删除 (${preview.deletedLocallyItems.size})",
                    selected = selectedFilter == BackupPreviewCategory.DELETED_LOCALLY,
                    onClick = { selectedFilter = BackupPreviewCategory.DELETED_LOCALLY }
                )
                CategoryFilterChip(
                    label = "损坏 (${preview.corruptedOrUnsupportedItems.size})",
                    selected = selectedFilter == BackupPreviewCategory.CORRUPTED_OR_UNSUPPORTED,
                    onClick = { selectedFilter = BackupPreviewCategory.CORRUPTED_OR_UNSUPPORTED }
                )
            }

            val result = executionResult
            if (result != null) {
                Surface(
                    shape = RoundedCornerShape(12.dp),
                    color = if (result.committed) {
                        MaterialTheme.colorScheme.primaryContainer.copy(alpha = 0.6f)
                    } else {
                        MaterialTheme.colorScheme.errorContainer.copy(alpha = 0.7f)
                    },
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Row(
                        modifier = Modifier.padding(12.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp)
                    ) {
                        Icon(
                            imageVector = if (result.committed) Icons.Default.CheckCircle else Icons.Default.ErrorOutline,
                            contentDescription = null,
                            tint = if (result.committed) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.error,
                            modifier = Modifier.size(20.dp)
                        )
                        Column(modifier = Modifier.weight(1f)) {
                            Text(result.summaryText, fontWeight = FontWeight.SemiBold, fontSize = 13.sp)
                            if (result.errors.isNotEmpty()) {
                                Text(
                                    text = result.errors.take(2).joinToString("\n"),
                                    fontSize = 11.sp,
                                    color = MaterialTheme.colorScheme.error
                                )
                            }
                        }
                    }
                }
            }

            val uiState by customStore.uiState.collectAsState()
            val localTripsById = remember(uiState.recordedTrips) { uiState.recordedTrips.associateBy { it.id } }

            if (preview.isLocalStateUncertain) {
                Surface(
                    shape = RoundedCornerShape(12.dp),
                    color = MaterialTheme.colorScheme.errorContainer.copy(alpha = 0.75f),
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Text(
                        text = "本地删除或云同步状态读取失败，已阻止执行恢复以防止误复活。请排查存储后重新预览。",
                        fontSize = 11.5.sp,
                        color = MaterialTheme.colorScheme.onErrorContainer,
                        modifier = Modifier.padding(10.dp)
                    )
                }
            }

            LazyColumn(
                modifier = Modifier
                    .fillMaxWidth()
                    .heightIn(max = 300.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                items(displayedItems, key = { "${it.category.rawValue}_${it.indexInBackup}_${it.id}" }) { item ->
                    PreviewItemCard(
                        item = item,
                        localTrip = localTripsById[item.id],
                        selectedDecision = decisions[item.id] ?: defaultDecisionFor(item),
                        enabled = !isRestoring && executionResult == null && !preview.isLocalStateUncertain,
                        onSelectDecision = { d -> decisions[item.id] = d }
                    )
                }
            }

            val prog = progress
            if (isRestoring && prog != null) {
                Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    LinearProgressIndicator(
                        progress = { prog.fractionCompleted.toFloat() },
                        modifier = Modifier.fillMaxWidth()
                    )
                    Text(
                        text = "正在事务恢复 (${prog.completedItems}/${prog.totalItems})...",
                        fontSize = 11.5.sp,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                }
            }

            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(10.dp)
            ) {
                OutlinedButton(
                    onClick = onDismiss,
                    enabled = !isRestoring,
                    modifier = Modifier.weight(1f)
                ) {
                    Text(if (executionResult != null) "完成" else "取消")
                }
                if (executionResult == null) {
                    Button(
                        onClick = {
                            isRestoring = true
                            val plan = BackupRestorePlan(decisionsByTripId = HashMap(decisions))
                            customStore.executeBackupRestore(
                                preview = preview,
                                plan = plan,
                                onProgress = { p -> progress = p },
                                onComplete = { rep ->
                                    isRestoring = false
                                    executionResult = rep
                                    onRestoreFinished(rep)
                                }
                            )
                        },
                        enabled = !isRestoring && pendingActionCount > 0 && !preview.isLocalStateUncertain,
                        modifier = Modifier.weight(1.4f)
                    ) {
                        if (isRestoring) {
                            CircularProgressIndicator(
                                modifier = Modifier.size(16.dp),
                                strokeWidth = 2.dp,
                                color = MaterialTheme.colorScheme.onPrimary
                            )
                            Spacer(Modifier.width(6.dp))
                            Text("恢复中...")
                        } else {
                            Text("执行事务恢复 ($pendingActionCount)")
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun CategoryFilterChip(
    label: String,
    selected: Boolean,
    onClick: () -> Unit
) {
    FilterChip(
        selected = selected,
        onClick = onClick,
        label = { Text(label, fontSize = 11.sp, maxLines = 1) }
    )
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun PreviewItemCard(
    item: BackupPreviewItem,
    localTrip: com.zyfzsi.ninebotdash.custom.RecordedTrip?,
    selectedDecision: BackupConflictDecision,
    enabled: Boolean,
    onSelectDecision: (BackupConflictDecision) -> Unit
) {
    val badgeColor = when (item.category) {
        BackupPreviewCategory.NEW -> MaterialTheme.colorScheme.primary
        BackupPreviewCategory.EXACT_DUPLICATE -> MaterialTheme.colorScheme.onSurfaceVariant
        BackupPreviewCategory.ID_CONFLICT -> Color(0xFFFF9500)
        BackupPreviewCategory.SUSPECTED_DUPLICATE -> Color(0xFFFF9500)
        BackupPreviewCategory.DELETED_LOCALLY -> MaterialTheme.colorScheme.error
        BackupPreviewCategory.CORRUPTED_OR_UNSUPPORTED -> MaterialTheme.colorScheme.error
    }

    Card(
        modifier = Modifier.fillMaxWidth(),
        shape = RoundedCornerShape(12.dp),
        colors = CardDefaults.cardColors(
            containerColor = MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.35f)
        )
    ) {
        Column(
            modifier = Modifier.padding(10.dp),
            verticalArrangement = Arrangement.spacedBy(4.dp)
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp)
            ) {
                Surface(
                    shape = RoundedCornerShape(6.dp),
                    color = badgeColor.copy(alpha = 0.14f)
                ) {
                    Text(
                        text = item.category.displayName,
                        fontSize = 10.sp,
                        fontWeight = FontWeight.SemiBold,
                        color = badgeColor,
                        modifier = Modifier.padding(horizontal = 6.dp, vertical = 2.dp)
                    )
                }
                val titleText = item.trip?.let {
                    String.format(
                        Locale.US,
                        "%s · %.2f km",
                        TripFormatUtils.formatDateHeader(it.summary.startedAt),
                        it.summary.distanceKm
                    )
                } ?: item.id
                Text(
                    text = titleText,
                    fontSize = 12.5.sp,
                    fontWeight = FontWeight.Medium,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f)
                )
            }
            if (!item.reason.isNullOrBlank()) {
                Text(
                    text = item.reason,
                    fontSize = 11.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis
                )
            }
            // Group 7: Side-by-side Local vs Backup comparison for conflicts & duplicates
            if (localTrip != null && item.trip != null &&
                (item.category == BackupPreviewCategory.ID_CONFLICT ||
                    item.category == BackupPreviewCategory.SUSPECTED_DUPLICATE ||
                    item.category == BackupPreviewCategory.EXACT_DUPLICATE)
            ) {
                val ls = localTrip.summary
                val bs = item.trip.summary
                Surface(
                    shape = RoundedCornerShape(8.dp),
                    color = MaterialTheme.colorScheme.surface.copy(alpha = 0.75f),
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Row(
                        modifier = Modifier.padding(horizontal = 8.dp, vertical = 6.dp),
                        horizontalArrangement = Arrangement.spacedBy(8.dp)
                    ) {
                        Column(modifier = Modifier.weight(1f)) {
                            Text("本地记录", fontSize = 10.sp, fontWeight = FontWeight.SemiBold, color = MaterialTheme.colorScheme.primary)
                            Text(
                                text = String.format(Locale.US, "%.2f km · %s · %d点", ls.distanceKm, TripFormatUtils.formatDuration(ls.durationSec), localTrip.trackPoints.size),
                                fontSize = 10.5.sp,
                                fontFamily = FontFamily.Monospace
                            )
                        }
                        Column(modifier = Modifier.weight(1f)) {
                            Text("备份记录", fontSize = 10.sp, fontWeight = FontWeight.SemiBold, color = Color(0xFFFF9500))
                            Text(
                                text = String.format(Locale.US, "%.2f km · %s · %d点", bs.distanceKm, TripFormatUtils.formatDuration(bs.durationSec), item.trip.trackPoints.size),
                                fontSize = 10.5.sp,
                                fontFamily = FontFamily.Monospace
                            )
                        }
                    }
                }
            }

            val options = availableDecisionsFor(item.category)
            if (options.isNotEmpty()) {
                FlowRow(
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                    verticalArrangement = Arrangement.spacedBy(2.dp)
                ) {
                    options.forEach { option ->
                        FilterChip(
                            selected = selectedDecision == option,
                            enabled = enabled,
                            onClick = { onSelectDecision(option) },
                            label = { Text(option.displayName, fontSize = 10.5.sp, maxLines = 1) }
                        )
                    }
                }
            }
        }
    }
}

private fun availableDecisionsFor(category: BackupPreviewCategory): List<BackupConflictDecision> = when (category) {
    BackupPreviewCategory.NEW -> listOf(
        BackupConflictDecision.IMPORT_AS_NEW_ONLY,
        BackupConflictDecision.SKIP
    )
    BackupPreviewCategory.EXACT_DUPLICATE -> listOf(
        BackupConflictDecision.SKIP,
        BackupConflictDecision.IMPORT_AS_NEW_COPY
    )
    BackupPreviewCategory.ID_CONFLICT -> listOf(
        BackupConflictDecision.SKIP,
        BackupConflictDecision.OVERWRITE_LOCAL,
        BackupConflictDecision.IMPORT_AS_NEW_COPY
    )
    BackupPreviewCategory.SUSPECTED_DUPLICATE -> listOf(
        BackupConflictDecision.SKIP,
        BackupConflictDecision.IMPORT_AS_NEW_COPY
    )
    BackupPreviewCategory.DELETED_LOCALLY -> listOf(
        BackupConflictDecision.SKIP,
        BackupConflictDecision.RESTORE_IGNORING_LOCAL_DELETION
    )
    BackupPreviewCategory.CORRUPTED_OR_UNSUPPORTED -> emptyList()
}

private fun defaultDecisionFor(item: BackupPreviewItem): BackupConflictDecision =
    if (item.category == BackupPreviewCategory.NEW) {
        BackupConflictDecision.IMPORT_AS_NEW_ONLY
    } else {
        BackupConflictDecision.SKIP
    }

private fun formatSubtitle(preview: BackupRestorePreviewReport): String {
    val parts = mutableListOf<String>()
    parts.add(
        when (preview.detectedFormat) {
            "backup_bundle" -> "备份包"
            "single_trip" -> "单条行程 JSON"
            "gpx" -> "GPX 1.1"
            "csv" -> "CSV 轨迹"
            else -> "未知格式"
        }
    )
    preview.bundleVersion?.let { parts.add("v$it") }
    preview.sourcePlatform?.takeIf { it.isNotBlank() }?.let { parts.add(it.uppercase(Locale.US)) }
    return parts.joinToString(" · ")
}

private fun formatBytes(bytes: Int): String = when {
    bytes >= 1024 * 1024 -> String.format(Locale.US, "%.1f MB", bytes / (1024.0 * 1024.0))
    bytes >= 1024 -> String.format(Locale.US, "%.1f KB", bytes / 1024.0)
    else -> "$bytes B"
}
