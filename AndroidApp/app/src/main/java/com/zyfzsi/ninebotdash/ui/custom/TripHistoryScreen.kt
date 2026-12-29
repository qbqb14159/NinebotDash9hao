// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.ui.custom

import android.content.Context
import android.content.Intent
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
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
import androidx.compose.material.icons.filled.CloudDone
import androidx.compose.material.icons.filled.CloudOff
import androidx.compose.material.icons.filled.DeleteOutline
import androidx.compose.material.icons.filled.Download
import androidx.compose.material.icons.filled.FolderOpen
import androidx.compose.material.icons.filled.History
import androidx.compose.material.icons.filled.LinkOff
import androidx.compose.material.icons.filled.LocalParking
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material.icons.filled.Restore
import androidx.compose.material.icons.filled.Save
import androidx.compose.material.icons.filled.Shield
import androidx.compose.material.icons.filled.Sync
import androidx.compose.material.icons.filled.UploadFile
import androidx.compose.material.icons.filled.Warning
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Scaffold
import androidx.compose.material3.ScaffoldDefaults
import androidx.compose.material3.Surface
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
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.core.content.FileProvider
import com.zyfzsi.ninebotdash.custom.CustomFeatureStore
import com.zyfzsi.ninebotdash.custom.CustomFeatureUiState
import com.zyfzsi.ninebotdash.custom.CustomRideSessionHub
import com.zyfzsi.ninebotdash.custom.CustomTripArchiveSummary
import com.zyfzsi.ninebotdash.custom.PendingRetryTripRecord
import com.zyfzsi.ninebotdash.custom.RecordedTrip
import com.zyfzsi.ninebotdash.custom.RecoverableTripDraft
import com.zyfzsi.ninebotdash.custom.TripCloudFolderState
import com.zyfzsi.ninebotdash.custom.TripImportReport
import com.zyfzsi.ninebotdash.custom.recalculatingHistoryMetrics
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext
import java.io.File
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import kotlin.math.roundToInt

private enum class RideTopSection(val label: String) {
    HISTORY("历史行程"),
    STATS("数据统计"),
    VEHICLE("车辆分析")
}

/**
 * 骑行 Tab 主页（历史行程 / 数据统计 / 车辆分析 顶部切换）：
 * - 支持独立作为一级 Tab（showBackButton = false）或二级页（showBackButton = true）
 * - 顶部直接切换 V3「历史行程 / 数据统计 / 车辆分析」，无需套二级页面
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun TripHistoryScreen(
    customState: CustomFeatureUiState,
    customStore: CustomFeatureStore,
    onBack: () -> Unit,
    onSelectTrip: (RecordedTrip) -> Unit,
    onSelectPeak: (RecordedTrip, TripCellDeltaPeak) -> Unit,
    showBackButton: Boolean = true,
    applyStatusBarInsets: Boolean = false,
    bottomContentPadding: Dp = 0.dp
) {
    val context = LocalContext.current
    val trips = customState.recordedTrips
    val pendingRetries = customState.pendingFailedTrips
    val recoverableDrafts = customState.recoverableTripDrafts
    val persistenceError = customState.tripPersistenceErrorMessage
    val syncState by customStore.tripCloudFolderManager.state.collectAsState()
    val manualMarkersRevision by customStore.manualMarkersRevision.collectAsState()
    val unassignedMarkers = remember(manualMarkersRevision) {
        customStore.manualMarkerStore.unassignedMarkers()
    }

    var selectedSection by remember { mutableStateOf(RideTopSection.HISTORY) }
    var pendingDeleteTrip by remember { mutableStateOf<RecordedTrip?>(null) }
    var pendingDiscardDraft by remember { mutableStateOf<RecoverableTripDraft?>(null) }
    var showOverflowMenu by remember { mutableStateOf(false) }
    var showParkingSheet by remember { mutableStateOf(false) }
    var showPrivacyZonesSheet by remember { mutableStateOf(false) }
    var previewReport by remember { mutableStateOf<com.zyfzsi.ninebotdash.custom.BackupRestorePreviewReport?>(null) }
    var importResultReport by remember { mutableStateOf<TripImportReport?>(null) }
    var exportErrorMessage by remember { mutableStateOf<String?>(null) }
    var activeDistanceKm by remember { mutableStateOf(CustomRideSessionHub.shared.currentSessionDistanceKm) }
    var activeTrackCount by remember { mutableStateOf(CustomRideSessionHub.shared.currentSessionTrackPointCount) }

    val folderPickerLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.OpenDocumentTree()
    ) { uri ->
        if (uri != null) {
            customStore.tripCloudFolderManager.bindFolder(uri)
        }
    }

    val importDocumentLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.OpenDocument()
    ) { uri ->
        if (uri != null) {
            customStore.inspectBackupFromUri(uri) { preview ->
                previewReport = preview
            }
        }
    }

    // Startup and archive mutations already refresh the store. Reopening this tab must
    // not rescan every file. Keep original trips for navigation, edits and exports.
    var historyTrips by remember(trips) { mutableStateOf<List<RecordedTrip>?>(null) }
    LaunchedEffect(trips) {
        historyTrips = withContext(Dispatchers.Default) {
            trips.map {
                ensureActive()
                it.recalculatingHistoryMetrics()
            }
        }
    }

    val totalDistanceKm = remember(trips) { trips.sumOf { it.summary.distanceKm } }
    val totalDurationSec = remember(trips) { trips.sumOf { it.summary.durationSec } }

    Scaffold(
        containerColor = MaterialTheme.colorScheme.background,
        contentWindowInsets = if (showBackButton) ScaffoldDefaults.contentWindowInsets else WindowInsets(0, 0, 0, 0),
        topBar = {
            TopAppBar(
                windowInsets = if (showBackButton || applyStatusBarInsets) TopAppBarDefaults.windowInsets else WindowInsets(0, 0, 0, 0),
                title = {
                    Text(
                        text = if (showBackButton) "骑行记录（黑匣子）" else "骑行",
                        fontWeight = FontWeight.Bold,
                        fontSize = if (showBackButton) 18.sp else 22.sp
                    )
                },
                navigationIcon = {
                    if (showBackButton) {
                        IconButton(onClick = onBack) {
                            Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "返回")
                        }
                    }
                },
                actions = {
                    IconButton(onClick = { showParkingSheet = true }) {
                        Icon(Icons.Default.LocalParking, contentDescription = "停车定位与寻车")
                    }
                    Box {
                        IconButton(onClick = { showOverflowMenu = true }) {
                            Icon(Icons.Default.MoreVert, contentDescription = "更多操作")
                        }
                        DropdownMenu(
                            expanded = showOverflowMenu,
                            onDismissRequest = { showOverflowMenu = false }
                        ) {
                            DropdownMenuItem(
                                text = { Text("导出全部备份 (.ndtrips.json)") },
                                leadingIcon = {
                                    Icon(Icons.Default.Download, contentDescription = null, modifier = Modifier.size(18.dp))
                                },
                                onClick = {
                                    showOverflowMenu = false
                                    runCatching {
                                        val file = customStore.exportBackupBundleFile()
                                        shareHistoryExportFile(context, file, "application/json")
                                    }.onFailure { err ->
                                        exportErrorMessage = err.localizedMessage ?: "导出全部备份失败"
                                    }
                                }
                            )
                            DropdownMenuItem(
                                text = { Text("导入与恢复预览 (JSON / GPX / CSV)") },
                                leadingIcon = {
                                    Icon(Icons.Default.UploadFile, contentDescription = null, modifier = Modifier.size(18.dp))
                                },
                                onClick = {
                                    showOverflowMenu = false
                                    importDocumentLauncher.launch(
                                        arrayOf(
                                            "application/json",
                                            "application/gpx+xml",
                                            "application/xml",
                                            "text/xml",
                                            "text/csv",
                                            "text/comma-separated-values",
                                            "*/*"
                                        )
                                    )
                                }
                            )
                            HorizontalDivider()
                            DropdownMenuItem(
                                text = { Text("自定义隐私区域 (${customStore.privacyZones.collectAsState().value.count { it.isEnabled }})") },
                                leadingIcon = {
                                    Icon(Icons.Default.Shield, contentDescription = null, modifier = Modifier.size(18.dp))
                                },
                                onClick = {
                                    showOverflowMenu = false
                                    showPrivacyZonesSheet = true
                                }
                            )
                            HorizontalDivider()
                            DropdownMenuItem(
                                text = { Text(if (syncState.isBound) "更换同步文件夹" else "绑定同步文件夹") },
                                leadingIcon = {
                                    Icon(Icons.Default.FolderOpen, contentDescription = null, modifier = Modifier.size(18.dp))
                                },
                                onClick = {
                                    showOverflowMenu = false
                                    folderPickerLauncher.launch(null)
                                }
                            )
                            if (syncState.isBound) {
                                DropdownMenuItem(
                                    text = { Text("立即双向同步") },
                                    leadingIcon = {
                                        Icon(Icons.Default.Sync, contentDescription = null, modifier = Modifier.size(18.dp))
                                    },
                                    onClick = {
                                        showOverflowMenu = false
                                        customStore.tripCloudFolderManager.syncNow()
                                    }
                                )
                                DropdownMenuItem(
                                    text = { Text("解除文件夹绑定", color = MaterialTheme.colorScheme.error) },
                                    leadingIcon = {
                                        Icon(
                                            Icons.Default.LinkOff,
                                            contentDescription = null,
                                            tint = MaterialTheme.colorScheme.error,
                                            modifier = Modifier.size(18.dp)
                                        )
                                    },
                                    onClick = {
                                        showOverflowMenu = false
                                        customStore.tripCloudFolderManager.unbindFolder()
                                    }
                                )
                            }
                        }
                    }
                },
                colors = TopAppBarDefaults.topAppBarColors(
                    containerColor = MaterialTheme.colorScheme.background
                )
            )
        }
    ) { innerPadding ->
        val backupStartupReport by customStore.backupStartupRecoveryReport.collectAsState()
        LazyColumn(
            modifier = Modifier
                .fillMaxSize()
                .padding(innerPadding)
                .padding(horizontal = 16.dp, vertical = 10.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            val startupErr = backupStartupReport
            if (startupErr != null && (startupErr.blockedTxIds.isNotEmpty() || startupErr.errors.isNotEmpty())) {
                item(key = "backup_startup_recovery_banner") {
                    Surface(
                        shape = RoundedCornerShape(14.dp),
                        color = MaterialTheme.colorScheme.errorContainer.copy(alpha = 0.8f),
                        modifier = Modifier.fillMaxWidth()
                    ) {
                        Column(
                            modifier = Modifier.padding(12.dp),
                            verticalArrangement = Arrangement.spacedBy(6.dp)
                        ) {
                            Text(
                                text = "检测到未完成的备份恢复事务（已暂停云同步保护数据）",
                                fontWeight = FontWeight.SemiBold,
                                fontSize = 13.sp,
                                color = MaterialTheme.colorScheme.onErrorContainer
                            )
                            Text(
                                text = startupErr.errors.take(2).joinToString("\n").ifBlank { "存在未决事务：${startupErr.blockedTxIds.joinToString()}" },
                                fontSize = 11.5.sp,
                                color = MaterialTheme.colorScheme.onErrorContainer
                            )
                            Row(horizontalArrangement = Arrangement.End, modifier = Modifier.fillMaxWidth()) {
                                TextButton(onClick = { customStore.retryBackupStartupRecovery() }) {
                                    Text("重试启动恢复", fontWeight = FontWeight.SemiBold)
                                }
                            }
                        }
                    }
                }
            }
            // 顶部三级分段切换：历史行程 / 数据统计 / 车辆分析（Android Material 3 风格）
            item(key = "ride_top_switcher") {
                Surface(
                    shape = RoundedCornerShape(14.dp),
                    color = MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.6f),
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(4.dp),
                        horizontalArrangement = Arrangement.spacedBy(4.dp)
                    ) {
                        RideTopSection.entries.forEach { section ->
                            val selected = selectedSection == section
                            Surface(
                                shape = RoundedCornerShape(10.dp),
                                color = if (selected) MaterialTheme.colorScheme.surface else Color.Transparent,
                                shadowElevation = if (selected) 1.dp else 0.dp,
                                modifier = Modifier
                                    .weight(1f)
                                    .clickable { selectedSection = section }
                            ) {
                                Box(
                                    contentAlignment = Alignment.Center,
                                    modifier = Modifier.padding(vertical = 8.dp)
                                ) {
                                    Text(
                                        text = section.label,
                                        fontSize = 13.sp,
                                        fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Medium,
                                        color = if (selected) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurfaceVariant,
                                        maxLines = 1
                                    )
                                }
                            }
                        }
                    }
                }
            }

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

            when (selectedSection) {
                RideTopSection.STATS -> {
                    item(key = "stats_overview") {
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
                    if (trips.isEmpty()) {
                        item(key = "stats_empty") {
                            Card(
                                modifier = Modifier.fillMaxWidth(),
                                shape = RoundedCornerShape(16.dp),
                                colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surface)
                            ) {
                                Text(
                                    text = "暂无已归档行程，完成至少一趟骑行后即可查看周期统计、个人纪录与常用路线聚类。",
                                    fontSize = 12.5.sp,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                    textAlign = TextAlign.Center,
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .padding(24.dp)
                                )
                            }
                        }
                    } else {
                        item(key = "v3_stats_panel") {
                            val analyzed = historyTrips
                            if (analyzed == null) {
                                Text("正在分析历史行程…")
                            } else {
                                RideV3HistoryStatsPanel(
                                    trips = analyzed,
                                    customStore = customStore
                                )
                            }
                        }
                        item(key = "f01_eco_speed_panel") {
                            EcoSpeedAnalyticsPanel(
                                trips = trips,
                                customStore = customStore
                            )
                        }
                    }
                }

                RideTopSection.VEHICLE -> {
                    if (trips.isEmpty()) {
                        item(key = "vehicle_empty") {
                            Card(
                                modifier = Modifier.fillMaxWidth(),
                                shape = RoundedCornerShape(16.dp),
                                colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surface)
                            ) {
                                Text(
                                    text = "暂无车辆分析数据，连接彦阳 BMS 并归档骑行后将自动聚合单电池循环、压差与温升趋势。",
                                    fontSize = 12.5.sp,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                    textAlign = TextAlign.Center,
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .padding(24.dp)
                                )
                            }
                        }
                    } else {
                        item(key = "v3_vehicle_panel") {
                            RideV3VehicleAnalysisPanel(
                                trips = trips,
                                customStore = customStore,
                                onSelectPeak = onSelectPeak
                            )
                        }
                    }
                }

                RideTopSection.HISTORY -> {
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

                    // 1.2 方案 B 文件夹自动同步卡片
                    item(key = "cloud_sync_card") {
                        CloudSyncFolderCard(
                            syncState = syncState,
                            onPickFolder = { folderPickerLauncher.launch(null) },
                            onSyncNow = { customStore.tripCloudFolderManager.syncNow() },
                            onUnbind = { customStore.tripCloudFolderManager.unbindFolder() }
                        )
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

                    // 1.7 F04 未归属手动打点管理横幅
                    if (unassignedMarkers.isNotEmpty()) {
                        item(key = "unassigned_manual_markers") {
                            UnassignedManualMarkersBanner(
                                unassignedMarkers = unassignedMarkers,
                                trips = trips,
                                customStore = customStore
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
                                        text = "骑行里程 ≥ 100 米时，停止投屏、熄火 5 秒自动停流或清零行程时会自动归档，支持热力轨迹复盘、文件夹双向同步与 GPX / CSV / JSON 导入导出。",
                                        fontSize = 12.sp,
                                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                                        textAlign = TextAlign.Center
                                    )
                                }
                            }
                        }
                    } else {
                        items(trips.size, key = { trips[it].id }, contentType = { "trip" }) { index ->
                            val trip = trips[index]
                            TripRowCard(
                                s = historyTrips?.get(index)?.summary ?: trip.summary,
                                pointCount = trip.trackPoints.size,
                                analyzing = historyTrips == null && trip.trackPoints.size >= 2,
                                onClick = { onSelectTrip(trip) },
                                onRequestDelete = { pendingDeleteTrip = trip }
                            )
                        }
                    }
                }
            }

            item(key = "bottom_spacer") {
                Spacer(Modifier.height(12.dp + bottomContentPadding))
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

    val report = importResultReport
    if (report != null) {
        AlertDialog(
            onDismissRequest = { importResultReport = null },
            title = { Text("导入结果", fontWeight = FontWeight.Bold) },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    Text(report.summaryText, fontWeight = FontWeight.Medium)
                    if (report.errors.isNotEmpty()) {
                        Text(
                            text = report.errors.take(3).joinToString("\n"),
                            fontSize = 12.sp,
                            color = MaterialTheme.colorScheme.error
                        )
                    }
                }
            },
            confirmButton = {
                TextButton(onClick = { importResultReport = null }) {
                    Text("确定")
                }
            }
        )
    }

    val expErr = exportErrorMessage
    if (expErr != null) {
        AlertDialog(
            onDismissRequest = { exportErrorMessage = null },
            title = { Text("导出失败", fontWeight = FontWeight.Bold) },
            text = { Text(expErr) },
            confirmButton = {
                TextButton(onClick = { exportErrorMessage = null }) {
                    Text("确定")
                }
            }
        )
    }

    if (showParkingSheet) {
        ParkingLocationSheet(
            customStore = customStore,
            onDismiss = { showParkingSheet = false }
        )
    }

    if (showPrivacyZonesSheet) {
        PrivacyZonesSheet(
            customStore = customStore,
            onDismiss = { showPrivacyZonesSheet = false }
        )
    }

    val currentPreview = previewReport
    if (currentPreview != null) {
        BackupRestorePreviewSheet(
            preview = currentPreview,
            customStore = customStore,
            onDismiss = { previewReport = null },
            onRestoreFinished = {
                customStore.reloadRecordedTrips()
            }
        )
    }
}

@Composable
private fun CloudSyncFolderCard(
    syncState: TripCloudFolderState,
    onPickFolder: () -> Unit,
    onSyncNow: () -> Unit,
    onUnbind: () -> Unit
) {
    Card(
        modifier = Modifier.fillMaxWidth(),
        shape = RoundedCornerShape(16.dp),
        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surface)
    ) {
        Column(
            modifier = Modifier.padding(14.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                Icon(
                    imageVector = if (syncState.isBound) Icons.Default.CloudDone else Icons.Default.CloudOff,
                    contentDescription = null,
                    tint = if (syncState.isBound) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.size(20.dp)
                )
                Column(modifier = Modifier.weight(1f)) {
                    Text(
                        text = if (syncState.isBound) "文件夹自动同步已启用" else "文件夹自动同步（未绑定）",
                        fontWeight = FontWeight.SemiBold,
                        fontSize = 14.sp
                    )
                    Text(
                        text = if (syncState.isBound) {
                            syncState.folderDisplayName ?: "已授权目录"
                        } else {
                            "选择本地 / 网盘同步目录，自动双向同步骑行记录（与 iOS 100% 互通）"
                        },
                        fontSize = 11.5.sp,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        maxLines = 2,
                        overflow = TextOverflow.Ellipsis
                    )
                }
                if (syncState.isSyncing) {
                    CircularProgressIndicator(
                        modifier = Modifier.size(18.dp),
                        strokeWidth = 2.dp
                    )
                }
            }

            if (syncState.isBound) {
                val statusLine = buildString {
                    syncState.lastSyncedAtSec?.let {
                        append("上次同步 ")
                        append(TripFormatUtils.formatDateHeader(it))
                    }
                    syncState.lastSyncSummary?.takeIf { it.isNotBlank() }?.let {
                        if (isNotEmpty()) append(" · ")
                        append(it)
                    }
                }
                if (statusLine.isNotEmpty()) {
                    Text(
                        text = statusLine,
                        fontSize = 11.sp,
                        fontFamily = FontFamily.Monospace,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                }
                if (!syncState.lastSyncError.isNullOrBlank()) {
                    Text(
                        text = syncState.lastSyncError,
                        fontSize = 11.sp,
                        color = MaterialTheme.colorScheme.error
                    )
                }
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(8.dp, Alignment.End)
                ) {
                    OutlinedButton(
                        onClick = onUnbind,
                        enabled = !syncState.isSyncing
                    ) {
                        Text("解绑", fontSize = 12.sp)
                    }
                    FilledTonalButton(
                        onClick = onSyncNow,
                        enabled = !syncState.isSyncing
                    ) {
                        Icon(Icons.Default.Sync, contentDescription = null, modifier = Modifier.size(15.dp))
                        Spacer(Modifier.width(4.dp))
                        Text(if (syncState.isSyncing) "同步中..." else "立即同步", fontSize = 12.sp)
                    }
                }
            } else {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.End
                ) {
                    FilledTonalButton(onClick = onPickFolder) {
                        Icon(Icons.Default.FolderOpen, contentDescription = null, modifier = Modifier.size(15.dp))
                        Spacer(Modifier.width(4.dp))
                        Text("选择同步文件夹", fontSize = 12.sp)
                    }
                }
            }
        }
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
    s: CustomTripArchiveSummary,
    pointCount: Int,
    analyzing: Boolean,
    onClick: () -> Unit,
    onRequestDelete: () -> Unit
) {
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
                    text = remember(s.startedAt) { TripFormatUtils.formatDateHeader(s.startedAt) },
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
                    text = remember(s.distanceKm) { String.format(Locale.US, "%.2f", s.distanceKm) },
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
                    text = remember(s.durationSec, s.avgSpeedKmh) {
                        "${TripFormatUtils.formatDuration(s.durationSec)} · 均速 ${String.format(Locale.US, "%.1f", s.avgSpeedKmh)} km/h"
                    },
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
                Text(
                    text = remember(s, pointCount, analyzing) {
                        val whText = s.avgWhPerKm?.let { "${it.roundToInt()} Wh/km" } ?: "-- Wh/km"
                        val trackText = if (pointCount >= 2) "$pointCount 个轨迹点" else "仅统计摘要"
                        val peak = if (analyzing) "--" else String.format(Locale.US, "%.1f", s.maxSpeedKmh)
                        "能耗 $whText · 极速 $peak km/h · $trackText"
                    },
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

            val notePreview = s.note?.trim().orEmpty()
            if (notePreview.isNotEmpty()) {
                Spacer(Modifier.height(6.dp))
                Text(
                    text = "备注：$notePreview",
                    fontSize = 11.5.sp,
                    color = MaterialTheme.colorScheme.primary.copy(alpha = 0.85f),
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis
                )
            }
        }
    }
}

private fun shareHistoryExportFile(context: Context, file: File, mimeType: String) {
    val uri = FileProvider.getUriForFile(context, "${context.packageName}.fileprovider", file)
    val intent = Intent(Intent.ACTION_SEND).apply {
        type = mimeType
        putExtra(Intent.EXTRA_STREAM, uri)
        putExtra(Intent.EXTRA_SUBJECT, file.name)
        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
    }
    context.startActivity(Intent.createChooser(intent, "导出骑行备份 (${file.name})"))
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
        "gpx_import" -> "GPX 导入"
        "manual" -> "手动归档"
        else -> reason
    }
}
