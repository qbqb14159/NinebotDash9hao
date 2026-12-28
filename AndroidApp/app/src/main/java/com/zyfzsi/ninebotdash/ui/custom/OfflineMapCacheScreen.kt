// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.ui.custom

import android.net.Uri
import android.provider.OpenableColumns
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.BorderStroke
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
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.CheckCircle
import androidx.compose.material.icons.filled.DeleteOutline
import androidx.compose.material.icons.filled.Map
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material.icons.filled.Warning
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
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
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import com.zyfzsi.ninebotdash.core.custom.LocalMBTilesPack
import com.zyfzsi.ninebotdash.core.custom.LocalMBTilesStorageState
import com.zyfzsi.ninebotdash.core.custom.MBTilesCoordinateSystem
import com.zyfzsi.ninebotdash.core.custom.MapTileProviderCapabilityKey
import com.zyfzsi.ninebotdash.core.custom.MapTileProviderOfflineCapability
import com.zyfzsi.ninebotdash.core.custom.OfflineCorridorWarmupStatus
import com.zyfzsi.ninebotdash.custom.CustomFeatureStore
import com.zyfzsi.ninebotdash.custom.MapTileProviderMode
import java.util.Locale

/**
 * F08: Local Raster MBTiles Offline Map Management Sheet (1:1 aligned with iOS `OfflineMapCacheView`).
 * - Strictly user-supplied legal local raster MBTiles (PNG/JPEG/WebP); ZERO online tile downloading.
 * - Supports SAF import with real progress/cancel/retry, managed quota & cleanup, CRS switch,
 *   active pack selection, corridor warmup status/cancel, and passive network/hotspot status.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun OfflineMapCacheDialog(
    customStore: CustomFeatureStore,
    onDismiss: () -> Unit
) {
    val context = LocalContext.current
    val customState by customStore.uiState.collectAsState()
    val packs by customStore.offlineMapPacks.collectAsState()
    val activePack by customStore.activeOfflineMapPack.collectAsState()
    val storageState by customStore.offlineMapStorageState.collectAsState()
    val usedBytes by customStore.offlineMapUsedBytes.collectAsState()
    val pendingCleanups by customStore.offlineMapPendingCleanups.collectAsState()
    val warmupStatus by customStore.offlineCorridorWarmupStatus.collectAsState()
    val netState by customStore.mapNetworkConnectivityState.collectAsState()
    val importState by customStore.offlineMapImportState.collectAsState()
    val realtimeMissing by customStore.realtimeOfflineTileMissingReason.collectAsState()

    var actionFeedback by remember { mutableStateOf<String?>(null) }

    val openDocLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.OpenDocument()
    ) { uri: Uri? ->
        if (uri != null) {
            var fileName = "map.mbtiles"
            var fileSize: Long? = null
            runCatching {
                context.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE), null, null, null)?.use { c ->
                    if (c.moveToFirst()) {
                        val nIdx = c.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                        if (nIdx >= 0) c.getString(nIdx)?.takeIf { it.isNotBlank() }?.let { fileName = it }
                        val sIdx = c.getColumnIndex(OpenableColumns.SIZE)
                        if (sIdx >= 0 && !c.isNull(sIdx)) fileSize = c.getLong(sIdx).takeIf { it > 0L }
                    }
                }
            }
            customStore.importOfflineMapPackFromUri(uri, fileName, fileSize)
        }
    }

    LaunchedEffect(Unit) {
        customStore.reloadOfflineMapPacks()
        customStore.refreshMapNetworkConnectivity()
        // Pure local clock expiry refresh while dialog stays visible (ZERO external network probes!)
        while (true) {
            kotlinx.coroutines.delay(15_000L)
            customStore.refreshMapNetworkConnectivityExpiry()
        }
    }

    val cap = MapTileProviderOfflineCapability.forProvider(
        MapTileProviderCapabilityKey.fromRaw(customState.mapTileProvider.rawValue)
    )
    val quotaBytes = customStore.localMBTilesStore.quotaBytes.coerceAtLeast(1L)

    Dialog(
        onDismissRequest = onDismiss,
        properties = DialogProperties(usePlatformDefaultWidth = false)
    ) {
        Scaffold(
            topBar = {
                TopAppBar(
                    title = { Text("本地离线底图 (MBTiles)", fontWeight = FontWeight.SemiBold, fontSize = 17.sp) },
                    navigationIcon = {
                        IconButton(onClick = onDismiss) {
                            Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "返回")
                        }
                    },
                    actions = {
                        IconButton(onClick = {
                            customStore.reloadOfflineMapPacks()
                            customStore.refreshMapNetworkConnectivity()
                        }) {
                            Icon(Icons.Default.Refresh, contentDescription = "刷新")
                        }
                    },
                    colors = TopAppBarDefaults.topAppBarColors(containerColor = MaterialTheme.colorScheme.surface)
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
                // 1. Provider & Network / Dashboard Hotspot Status Card
                item(key = "provider_and_network") {
                    Card(
                        shape = RoundedCornerShape(14.dp),
                        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.45f))
                    ) {
                        Column(modifier = Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                            Row(verticalAlignment = Alignment.CenterVertically) {
                                Icon(Icons.Default.Map, contentDescription = null, tint = MaterialTheme.colorScheme.primary, modifier = Modifier.size(18.dp))
                                Spacer(Modifier.width(6.dp))
                                Text("当前底图源：${customState.mapTileProvider.title}", fontWeight = FontWeight.SemiBold, fontSize = 14.sp)
                            }
                            Text(cap.badgeText, fontSize = 12.sp, fontWeight = FontWeight.Medium, color = MaterialTheme.colorScheme.primary)
                            Text(cap.licenseNotice, fontSize = 11.5.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
                            Text(
                                text = MapTileProviderOfflineCapability.STANDARD_OFFLINE_NAV_DISCLAIMER,
                                fontSize = 11.5.sp,
                                color = MaterialTheme.colorScheme.onSurfaceVariant
                            )
                            Surface(
                                shape = RoundedCornerShape(10.dp),
                                color = MaterialTheme.colorScheme.surface.copy(alpha = 0.7f),
                                modifier = Modifier.fillMaxWidth()
                            ) {
                                Column(modifier = Modifier.padding(10.dp), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                                    Text("网络与仪表热点状态：${netState.shortLabel}", fontSize = 12.sp, fontWeight = FontWeight.SemiBold)
                                    Text(netState.detailDescription, fontSize = 11.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
                                }
                            }
                            if (customState.mapTileProvider != MapTileProviderMode.LOCAL_MBTILES && packs.isNotEmpty()) {
                                OutlinedButton(
                                    onClick = { customStore.setMapTileProvider(MapTileProviderMode.LOCAL_MBTILES) },
                                    modifier = Modifier.fillMaxWidth()
                                ) {
                                    Text("切换投屏底图为本地 MBTiles 离线包", fontSize = 12.sp)
                                }
                            }
                        }
                    }
                }

                // 2. Realtime Missing Tile Banner (if active)
                if (!realtimeMissing.isNullOrBlank()) {
                    item(key = "realtime_missing") {
                        Surface(
                            shape = RoundedCornerShape(12.dp),
                            color = MaterialTheme.colorScheme.errorContainer.copy(alpha = 0.75f),
                            modifier = Modifier.fillMaxWidth()
                        ) {
                            Row(modifier = Modifier.padding(12.dp), verticalAlignment = Alignment.CenterVertically) {
                                Icon(Icons.Default.Warning, contentDescription = null, tint = MaterialTheme.colorScheme.error, modifier = Modifier.size(18.dp))
                                Spacer(Modifier.width(8.dp))
                                Text(realtimeMissing!!, fontSize = 12.sp, color = MaterialTheme.colorScheme.onErrorContainer)
                            }
                        }
                    }
                }

                // 3. Storage Health, Quota & Import Controls
                item(key = "storage_and_import") {
                    Card(
                        shape = RoundedCornerShape(14.dp),
                        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.45f))
                    ) {
                        Column(modifier = Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                            val usedMB = usedBytes / (1024.0 * 1024.0)
                            val quotaMB = quotaBytes / (1024.0 * 1024.0)
                            Text(
                                text = String.format(Locale.US, "受管离线包占用：%.1f MB / %.0f MB", usedMB, quotaMB),
                                fontWeight = FontWeight.SemiBold,
                                fontSize = 13.5.sp
                            )
                            LinearProgressIndicator(
                                progress = { (usedBytes.toDouble() / quotaBytes.toDouble()).coerceIn(0.0, 1.0).toFloat() },
                                modifier = Modifier.fillMaxWidth()
                            )

                            if (!storageState.isHealthy) {
                                val detail = when (val s = storageState) {
                                    is LocalMBTilesStorageState.Corrupted -> s.detail
                                    is LocalMBTilesStorageState.ReadFailed -> s.detail
                                    else -> ""
                                }
                                Text(
                                    text = "离线包索引处于保护状态（已禁止覆盖写入与误删）：$detail",
                                    fontSize = 11.5.sp,
                                    color = MaterialTheme.colorScheme.error
                                )
                            }

                            if (pendingCleanups > 0) {
                                Row(
                                    modifier = Modifier.fillMaxWidth(),
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.SpaceBetween
                                ) {
                                    Text("有 $pendingCleanups 个残留文件待清理（已计入配额）", fontSize = 11.5.sp, color = MaterialTheme.colorScheme.error)
                                    TextButton(onClick = { customStore.retryOfflineMapPendingCleanups() }) {
                                        Text("重试清理", fontSize = 12.sp)
                                    }
                                }
                            }

                            when (val imp = importState) {
                                is CustomFeatureStore.OfflineMapImportState.Importing -> {
                                    Text("正在导入：${imp.fileName}", fontSize = 12.sp, fontWeight = FontWeight.Medium)
                                    if (imp.totalBytes != null && imp.totalBytes > 0L) {
                                        LinearProgressIndicator(progress = { imp.progress }, modifier = Modifier.fillMaxWidth())
                                    } else {
                                        LinearProgressIndicator(modifier = Modifier.fillMaxWidth())
                                    }
                                    OutlinedButton(
                                        onClick = { customStore.cancelOfflinePackImport() },
                                        modifier = Modifier.fillMaxWidth()
                                    ) {
                                        Text("取消导入（清理临时文件，不修改原包）", fontSize = 12.sp)
                                    }
                                }
                                is CustomFeatureStore.OfflineMapImportState.Failed -> {
                                    Text(imp.message, fontSize = 12.sp, color = MaterialTheme.colorScheme.error)
                                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.fillMaxWidth()) {
                                        if (imp.canRetry) {
                                            OutlinedButton(
                                                onClick = { customStore.retryLastOfflinePackImport() },
                                                modifier = Modifier.weight(1f)
                                            ) { Text("重试导入", fontSize = 12.sp) }
                                        }
                                        Button(
                                            enabled = storageState.isHealthy,
                                            onClick = { openDocLauncher.launch(arrayOf("*/*")) },
                                            modifier = Modifier.weight(1f)
                                        ) {
                                            Icon(Icons.Default.Add, contentDescription = null, modifier = Modifier.size(16.dp))
                                            Spacer(Modifier.width(4.dp))
                                            Text("选择 MBTiles 包", fontSize = 12.sp)
                                        }
                                    }
                                }
                                else -> {
                                    if (imp is CustomFeatureStore.OfflineMapImportState.Succeeded) {
                                        Text("已导入离线包：${imp.packName}", fontSize = 12.sp, color = MaterialTheme.colorScheme.primary)
                                    }
                                    Button(
                                        enabled = storageState.isHealthy,
                                        onClick = { openDocLauncher.launch(arrayOf("*/*")) },
                                        modifier = Modifier.fillMaxWidth()
                                    ) {
                                        Icon(Icons.Default.Add, contentDescription = null, modifier = Modifier.size(16.dp))
                                        Spacer(Modifier.width(6.dp))
                                        Text("从本地导入合法 MBTiles 栅格包", fontSize = 13.sp)
                                    }
                                }
                            }
                        }
                    }
                }

                // 4. Corridor Warmup Status Card
                if (warmupStatus.phase != OfflineCorridorWarmupStatus.Phase.IDLE) {
                    item(key = "warmup_status") {
                        Card(
                            shape = RoundedCornerShape(14.dp),
                            colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.45f))
                        ) {
                            Column(modifier = Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                                Row(
                                    modifier = Modifier.fillMaxWidth(),
                                    horizontalArrangement = Arrangement.SpaceBetween,
                                    verticalAlignment = Alignment.CenterVertically
                                ) {
                                    Text(
                                        text = "沿途本地预热（${warmupStatus.phase.rawValue}）",
                                        fontWeight = FontWeight.SemiBold,
                                        fontSize = 13.5.sp
                                    )
                                    if (warmupStatus.phase == OfflineCorridorWarmupStatus.Phase.WARMING) {
                                        TextButton(onClick = { customStore.cancelOfflineCorridorWarmup() }) {
                                            Text("取消预热", fontSize = 12.sp)
                                        }
                                    }
                                }
                                LinearProgressIndicator(
                                    progress = { warmupStatus.progress.toFloat() },
                                    modifier = Modifier.fillMaxWidth()
                                )
                                Text(
                                    text = "已处理 ${warmupStatus.processedCells}/${warmupStatus.totalCorridorCells} · 完整命中 ${warmupStatus.warmedHitCells} · 部分覆盖 ${warmupStatus.partialCoverageCells} · 缺图 ${warmupStatus.missingCoverageCells} · 缓存 ${warmupStatus.cachedEntryCount} 格",
                                    fontSize = 11.5.sp,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant
                                )
                                warmupStatus.lastMissingReason?.let { reason ->
                                    Text(reason, fontSize = 11.5.sp, color = MaterialTheme.colorScheme.error)
                                }
                            }
                        }
                    }
                }

                // 5. Action feedback
                if (!actionFeedback.isNullOrBlank()) {
                    item(key = "feedback") {
                        Text(actionFeedback!!, fontSize = 12.sp, color = MaterialTheme.colorScheme.error)
                    }
                }

                // 6. Imported Packs List
                if (packs.isEmpty()) {
                    item(key = "empty_packs") {
                        Surface(
                            shape = RoundedCornerShape(12.dp),
                            color = MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.3f),
                            modifier = Modifier.fillMaxWidth()
                        ) {
                            Text(
                                text = "尚未导入任何本地 MBTiles 栅格离线包。支持您自行准备的合法 PNG/JPEG/WebP 栅格 MBTiles 文件，不支持矢量 PBF/MVT，不提供在线抓取下载。",
                                fontSize = 12.sp,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                                modifier = Modifier.padding(14.dp)
                            )
                        }
                    }
                } else {
                    items(packs, key = { it.id }) { pack ->
                        OfflineMBTilesPackCard(
                            pack = pack,
                            isActive = activePack?.id == pack.id,
                            onSelect = {
                                actionFeedback = null
                                customStore.selectActiveOfflineMapPack(pack.id) { err -> actionFeedback = err }
                            },
                            onChangeCrs = { crs ->
                                actionFeedback = null
                                customStore.updateOfflineMapPackCrs(pack.id, crs) { err -> actionFeedback = err }
                            },
                            onDelete = {
                                actionFeedback = null
                                customStore.deleteOfflineMapPack(pack.id) { res ->
                                    res.onFailure { err -> actionFeedback = err.message ?: "删除失败" }
                                }
                            }
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun OfflineMBTilesPackCard(
    pack: LocalMBTilesPack,
    isActive: Boolean,
    onSelect: () -> Unit,
    onChangeCrs: (MBTilesCoordinateSystem) -> Unit,
    onDelete: () -> Unit
) {
    Surface(
        shape = RoundedCornerShape(14.dp),
        color = if (isActive) {
            MaterialTheme.colorScheme.primaryContainer.copy(alpha = 0.35f)
        } else {
            MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.4f)
        },
        border = if (isActive) BorderStroke(1.2.dp, MaterialTheme.colorScheme.primary) else null,
        modifier = Modifier.fillMaxWidth()
    ) {
        Column(modifier = Modifier.padding(12.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth()) {
                Column(modifier = Modifier.weight(1f)) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Text(pack.displayName, fontWeight = FontWeight.SemiBold, fontSize = 14.sp)
                        if (isActive) {
                            Spacer(Modifier.width(6.dp))
                            Icon(Icons.Default.CheckCircle, contentDescription = "当前激活", tint = MaterialTheme.colorScheme.primary, modifier = Modifier.size(16.dp))
                        }
                    }
                    val mb = pack.fileSizeBytes / (1024.0 * 1024.0)
                    Text(
                        text = String.format(
                            Locale.US,
                            "%s · %s · %s · %d 瓦片 · %.1f MB",
                            pack.format.displayName,
                            pack.scheme.rawValue.uppercase(Locale.US),
                            pack.zoomRangeSummary,
                            pack.tileCount,
                            mb
                        ),
                        fontSize = 11.5.sp,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                    pack.bounds?.let { b ->
                        Text("覆盖范围：${b.summaryText}", fontSize = 11.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                }
                IconButton(onClick = onDelete) {
                    Icon(Icons.Default.DeleteOutline, contentDescription = "删除包", tint = MaterialTheme.colorScheme.error)
                }
            }
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                if (!isActive) {
                    OutlinedButton(onClick = onSelect) {
                        Text("设为当前离线包", fontSize = 11.5.sp)
                    }
                }
                MBTilesCoordinateSystem.entries.forEach { crs ->
                    FilterChip(
                        selected = pack.coordinateSystem == crs,
                        onClick = { onChangeCrs(crs) },
                        label = { Text(crs.shortTitle, fontSize = 11.sp) }
                    )
                }
            }
        }
    }
}
