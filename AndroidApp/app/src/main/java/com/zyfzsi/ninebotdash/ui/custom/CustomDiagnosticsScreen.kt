package com.zyfzsi.ninebotdash.ui.custom

import android.content.Intent
import android.widget.Toast
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.ContentCopy
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material.icons.filled.Share
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.FilterChip
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.core.content.FileProvider
import com.zyfzsi.ninebotdash.core.custom.CustomDiagEvent
import com.zyfzsi.ninebotdash.core.custom.CustomDiagLevel
import com.zyfzsi.ninebotdash.core.custom.CustomDiagModule
import com.zyfzsi.ninebotdash.core.custom.CustomDiagnosticLogStore
import com.zyfzsi.ninebotdash.custom.CustomFeatureStore
import com.zyfzsi.ninebotdash.service.DashboardRuntime
import com.zyfzsi.ninebotdash.service.DashboardUiState
import java.util.Locale
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * 定制模块专属诊断日志面板（与 iOS `CustomDiagnosticsView.swift` 1:1 对齐）：
 * - 分段切换「定制诊断 / 原版日志」
 * - 共享隐私脱敏总开关（联动 `DashboardRuntime.setRedactDiagnosticLogs` 与 `CustomDiagnosticLogStore.shared`）
 * - `INFO / DEBUG (24h)` 级别切换与 24h 剩余倒计时
 * - 横向滚动模块筛选（全部 + 10 大定制模块）
 * - 磁盘占用与丢弃计数状态栏
 * - 一键导出三件套 ZIP（复用 `cacheDir/exports` 与现有 `${packageName}.fileprovider`）
 * - 一键复制可读摘要文本与清空日志
 */
@Composable
internal fun CustomDiagnosticsPanel(
    runtime: DashboardRuntime,
    state: DashboardUiState,
    customStore: CustomFeatureStore,
    onCopyText: (String, String) -> Unit,
    onShareLogsFile: () -> Unit
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val store = CustomDiagnosticLogStore.shared

    // 0 = 定制诊断, 1 = 原版日志
    var selectedSegment by rememberSaveable { mutableIntStateOf(0) }
    var selectedModuleWireName by rememberSaveable { mutableStateOf<String?>(null) }
    var isDebugEnabled by remember { mutableStateOf(store.minLevel == CustomDiagLevel.DEBUG) }
    var debugRemainingSec by remember { mutableLongStateOf(computeDebugRemainingSec(store)) }
    var customEvents by remember { mutableStateOf<List<CustomDiagEvent>>(emptyList()) }
    var diskUsageBytes by remember { mutableLongStateOf(0L) }
    var droppedDebug by remember { mutableLongStateOf(0L) }
    var droppedNonDebug by remember { mutableLongStateOf(0L) }
    var isExportingZip by remember { mutableStateOf(false) }
    var showClearConfirm by remember { mutableStateOf(false) }
    var refreshNonce by remember { mutableIntStateOf(0) }

    val selectedModule = remember(selectedModuleWireName) {
        selectedModuleWireName?.let { wire ->
            CustomDiagModule.entries.firstOrNull { it.wireName == wire }
        }
    }

    fun reloadCustomSnapshot() {
        scope.launch {
            val snap = withContext(Dispatchers.IO) {
                val events = store.recentEvents(
                    module = selectedModule,
                    minLevel = null,
                    keyword = null,
                    limit = 300,
                    redacted = state.redactDiagnosticLogs
                )
                val bytes = store.diskUsageBytes()
                val levelIsDebug = store.minLevel == CustomDiagLevel.DEBUG
                val rem = computeDebugRemainingSec(store)
                CustomDiagSnapshot(
                    events = events,
                    diskBytes = bytes,
                    isDebug = levelIsDebug,
                    debugRemainingSec = rem,
                    droppedDebug = store.droppedDebugCount,
                    droppedNonDebug = store.droppedNonDebugCount
                )
            }
            customEvents = snap.events
            diskUsageBytes = snap.diskBytes
            isDebugEnabled = snap.isDebug
            debugRemainingSec = snap.debugRemainingSec
            droppedDebug = snap.droppedDebug
            droppedNonDebug = snap.droppedNonDebug
        }
    }

    LaunchedEffect(selectedSegment, selectedModuleWireName, state.redactDiagnosticLogs, refreshNonce) {
        if (selectedSegment == 0) {
            reloadCustomSnapshot()
        }
    }

    // 面板展开且处于「定制诊断」分页时，每 3 秒轻量刷新最新事件与 DEBUG 24h 倒计时
    LaunchedEffect(selectedSegment, selectedModuleWireName, state.redactDiagnosticLogs) {
        if (selectedSegment != 0) return@LaunchedEffect
        while (true) {
            delay(3_000L)
            reloadCustomSnapshot()
        }
    }

    HorizontalDivider(
        modifier = Modifier.padding(vertical = 8.dp),
        color = MaterialTheme.colorScheme.outline.copy(alpha = 0.4f)
    )

    // 1. 分段切换：定制诊断 / 原版日志
    Surface(
        modifier = Modifier.fillMaxWidth(),
        shape = RoundedCornerShape(10.dp),
        color = MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.65f)
    ) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(3.dp),
            horizontalArrangement = Arrangement.spacedBy(4.dp)
        ) {
            SegmentTabButton(
                title = "定制诊断",
                selected = selectedSegment == 0,
                modifier = Modifier.weight(1f),
                onClick = { selectedSegment = 0 }
            )
            SegmentTabButton(
                title = "原版日志 (${state.logs.size})",
                selected = selectedSegment == 1,
                modifier = Modifier.weight(1f),
                onClick = { selectedSegment = 1 }
            )
        }
    }

    Spacer(Modifier.height(10.dp))

    // 2. 共享隐私脱敏总开关
    Row(
        modifier = Modifier.fillMaxWidth(),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Column(modifier = Modifier.weight(1f).padding(end = 8.dp)) {
            Text("隐私脱敏（默认开启）", fontSize = 14.sp)
            Text(
                text = if (state.redactDiagnosticLogs) {
                    "自动隐藏 SN / MAC / 目的地 / IP / 本地路径，方便直接提交反馈"
                } else {
                    "已关闭脱敏，请勿直接公开分享或提交"
                },
                fontSize = 11.5.sp,
                color = if (state.redactDiagnosticLogs) {
                    MaterialTheme.colorScheme.onSurfaceVariant
                } else {
                    Color(0xFFFF9500)
                }
            )
        }
        Switch(
            checked = state.redactDiagnosticLogs,
            onCheckedChange = { runtime.setRedactDiagnosticLogs(it) }
        )
    }

    Spacer(Modifier.height(8.dp))

    if (selectedSegment == 0) {
        // 3. INFO / DEBUG (24h) 级别切换
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically
        ) {
            Column(modifier = Modifier.weight(1f).padding(end = 8.dp)) {
                Text("DEBUG 详细采样（24h 自动退回）", fontSize = 13.5.sp)
                Text(
                    text = if (isDebugEnabled) {
                        if (debugRemainingSec > 0L) {
                            "当前级别：DEBUG（剩余 ${formatDurationShort(debugRemainingSec)} 后自动恢复 INFO）"
                        } else {
                            "当前级别：DEBUG（即将自动恢复 INFO）"
                        }
                    } else {
                        "当前级别：INFO（常驻零卡顿；排查疑难时可临时开启）"
                    },
                    fontSize = 11.5.sp,
                    color = if (isDebugEnabled) Color(0xFFFF9500) else MaterialTheme.colorScheme.onSurfaceVariant
                )
            }
            Switch(
                checked = isDebugEnabled,
                onCheckedChange = { enabled ->
                    val target = if (enabled) CustomDiagLevel.DEBUG else CustomDiagLevel.INFO
                    store.setMinLevel(target)
                    isDebugEnabled = store.minLevel == CustomDiagLevel.DEBUG
                    debugRemainingSec = computeDebugRemainingSec(store)
                    refreshNonce++
                }
            )
        }

        Spacer(Modifier.height(8.dp))

        // 4. 模块筛选条（横向滚动：全部 + 10 大定制模块）
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .horizontalScroll(rememberScrollState()),
            horizontalArrangement = Arrangement.spacedBy(6.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            FilterChip(
                selected = selectedModuleWireName == null,
                onClick = { selectedModuleWireName = null },
                label = { Text("全部", fontSize = 11.5.sp) }
            )
            CustomDiagModule.entries.forEach { mod ->
                FilterChip(
                    selected = selectedModuleWireName == mod.wireName,
                    onClick = {
                        selectedModuleWireName = if (selectedModuleWireName == mod.wireName) null else mod.wireName
                    },
                    label = { Text(mod.displayName, fontSize = 11.5.sp) }
                )
            }
        }

        Spacer(Modifier.height(6.dp))

        // 5. 状态栏（记录数 / 磁盘占用 / 丢弃计数 + 刷新按钮）
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically
        ) {
            val dropSummary = if (droppedDebug > 0L || droppedNonDebug > 0L) {
                " · 丢弃 D:$droppedDebug/N:$droppedNonDebug"
            } else {
                ""
            }
            Text(
                text = "展示 ${customEvents.size} 条 · 磁盘 ${formatByteSize(diskUsageBytes)} / 2.5 MB$dropSummary",
                fontSize = 11.sp,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.weight(1f),
                maxLines = 1,
                overflow = TextOverflow.Ellipsis
            )
            IconButton(
                onClick = { refreshNonce++ },
                modifier = Modifier.size(28.dp)
            ) {
                Icon(
                    imageVector = Icons.Default.Refresh,
                    contentDescription = "刷新定制诊断日志",
                    modifier = Modifier.size(16.dp),
                    tint = MaterialTheme.colorScheme.onSurfaceVariant
                )
            }
        }

        Spacer(Modifier.height(6.dp))

        // 6. 操作栏：导出 ZIP / 复制文本 / 清空
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            Button(
                onClick = {
                    if (isExportingZip) return@Button
                    isExportingZip = true
                    scope.launch {
                        val file = withContext(Dispatchers.IO) {
                            customStore.exportCustomDiagnosticZipFile(runtime)
                        }
                        isExportingZip = false
                        if (file == null) {
                            Toast.makeText(context, "导出定制诊断 ZIP 失败", Toast.LENGTH_SHORT).show()
                        } else {
                            runCatching {
                                val uri = FileProvider.getUriForFile(
                                    context,
                                    "${context.packageName}.fileprovider",
                                    file
                                )
                                val shareIntent = Intent(Intent.ACTION_SEND).apply {
                                    type = "application/zip"
                                    putExtra(Intent.EXTRA_STREAM, uri)
                                    putExtra(Intent.EXTRA_SUBJECT, "NinebotDash 定制诊断日志包")
                                    addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                                }
                                context.startActivity(
                                    Intent.createChooser(shareIntent, "导出 NinebotDash 定制诊断日志 (.zip)")
                                )
                            }.onFailure {
                                Toast.makeText(context, "无法拉起系统分享面板", Toast.LENGTH_SHORT).show()
                            }
                            refreshNonce++
                        }
                    }
                },
                enabled = !isExportingZip,
                modifier = Modifier.weight(1.3f),
                shape = RoundedCornerShape(10.dp),
                contentPadding = PaddingValues(horizontal = 10.dp, vertical = 8.dp)
            ) {
                Icon(Icons.Default.Share, contentDescription = null, modifier = Modifier.size(16.dp))
                Spacer(Modifier.width(5.dp))
                Text(if (isExportingZip) "打包中..." else "导出 ZIP", fontSize = 13.sp, maxLines = 1)
            }
            OutlinedButton(
                onClick = {
                    scope.launch {
                        val text = withContext(Dispatchers.IO) {
                            customStore.buildCustomDiagnosticReadableText(runtime)
                        }
                        onCopyText("定制诊断日志", text)
                    }
                },
                modifier = Modifier.weight(1.05f),
                shape = RoundedCornerShape(10.dp),
                contentPadding = PaddingValues(horizontal = 8.dp, vertical = 8.dp)
            ) {
                Icon(Icons.Default.ContentCopy, contentDescription = null, modifier = Modifier.size(15.dp))
                Spacer(Modifier.width(4.dp))
                Text("复制文本", fontSize = 13.sp, maxLines = 1)
            }
            OutlinedButton(
                onClick = { showClearConfirm = true },
                modifier = Modifier.weight(0.9f),
                shape = RoundedCornerShape(10.dp),
                colors = ButtonDefaults.outlinedButtonColors(contentColor = MaterialTheme.colorScheme.error),
                contentPadding = PaddingValues(horizontal = 8.dp, vertical = 8.dp)
            ) {
                Icon(Icons.Default.Delete, contentDescription = null, modifier = Modifier.size(15.dp))
                Spacer(Modifier.width(4.dp))
                Text("清空", fontSize = 13.sp, maxLines = 1)
            }
        }

        Spacer(Modifier.height(10.dp))

        // 7. 实时预览区（等宽字体，支持文本选择）
        val customListState = rememberLazyListState()
        LaunchedEffect(customEvents.size, selectedModuleWireName) {
            if (customEvents.isNotEmpty()) {
                customListState.scrollToItem(customEvents.lastIndex)
            }
        }
        SelectionContainer {
            Box(
                modifier = Modifier
                    .fillMaxWidth()
                    .height(220.dp)
                    .clip(RoundedCornerShape(10.dp))
                    .background(MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.55f))
                    .padding(10.dp)
            ) {
                if (customEvents.isEmpty()) {
                    Text(
                        text = if (selectedModule == null) {
                            "暂无定制诊断日志"
                        } else {
                            "当前模块（${selectedModule.displayName}）暂无日志"
                        },
                        fontSize = 11.sp,
                        fontFamily = FontFamily.Monospace,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                } else {
                    LazyColumn(
                        state = customListState,
                        modifier = Modifier.fillMaxSize(),
                        verticalArrangement = Arrangement.spacedBy(5.dp)
                    ) {
                        itemsIndexed(customEvents, key = { idx, ev -> "${ev.id}_$idx" }) { _, ev ->
                            CustomDiagEventLine(ev)
                        }
                    }
                }
            }
        }
    } else {
        // 原版日志分支：完全保留原有导出/复制/清空与实时预览行为
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            Button(
                onClick = onShareLogsFile,
                modifier = Modifier.weight(1.25f),
                shape = RoundedCornerShape(10.dp),
                contentPadding = PaddingValues(horizontal = 10.dp, vertical = 8.dp)
            ) {
                Icon(Icons.Default.Share, contentDescription = null, modifier = Modifier.size(16.dp))
                Spacer(Modifier.width(5.dp))
                Text("导出分享", fontSize = 13.sp, maxLines = 1)
            }
            OutlinedButton(
                onClick = { onCopyText("完整诊断日志", runtime.exportDiagnosticText()) },
                modifier = Modifier.weight(1f),
                shape = RoundedCornerShape(10.dp),
                contentPadding = PaddingValues(horizontal = 8.dp, vertical = 8.dp)
            ) {
                Icon(Icons.Default.ContentCopy, contentDescription = null, modifier = Modifier.size(15.dp))
                Spacer(Modifier.width(4.dp))
                Text("复制", fontSize = 13.sp, maxLines = 1)
            }
            OutlinedButton(
                onClick = { runtime.clearLogs() },
                modifier = Modifier.weight(0.95f),
                shape = RoundedCornerShape(10.dp),
                colors = ButtonDefaults.outlinedButtonColors(contentColor = MaterialTheme.colorScheme.error),
                contentPadding = PaddingValues(horizontal = 8.dp, vertical = 8.dp)
            ) {
                Icon(Icons.Default.Delete, contentDescription = null, modifier = Modifier.size(15.dp))
                Spacer(Modifier.width(4.dp))
                Text("清空", fontSize = 13.sp, maxLines = 1)
            }
        }
        Spacer(Modifier.height(10.dp))
        val logListState = rememberLazyListState()
        LaunchedEffect(state.logs.size) {
            if (state.logs.isNotEmpty()) {
                logListState.scrollToItem(state.logs.lastIndex)
            }
        }
        SelectionContainer {
            Box(
                modifier = Modifier
                    .fillMaxWidth()
                    .height(220.dp)
                    .clip(RoundedCornerShape(10.dp))
                    .background(MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.55f))
                    .padding(10.dp)
            ) {
                if (state.logs.isEmpty()) {
                    Text(
                        text = "暂无诊断日志",
                        fontSize = 11.sp,
                        fontFamily = FontFamily.Monospace,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                } else {
                    LazyColumn(
                        state = logListState,
                        modifier = Modifier.fillMaxSize(),
                        verticalArrangement = Arrangement.spacedBy(4.dp)
                    ) {
                        itemsIndexed(state.logs) { _, line ->
                            Text(
                                text = line,
                                fontSize = 10.5.sp,
                                lineHeight = 14.sp,
                                fontFamily = FontFamily.Monospace,
                                color = MaterialTheme.colorScheme.onSurface
                            )
                        }
                    }
                }
            }
        }
    }

    if (showClearConfirm) {
        AlertDialog(
            onDismissRequest = { showClearConfirm = false },
            title = { Text("清空定制诊断日志？", fontWeight = FontWeight.SemiBold) },
            text = { Text("将清除本地 CustomDiagnostics 目录中的所有滚动诊断日志，不影响已保存的骑行记录。") },
            confirmButton = {
                TextButton(
                    onClick = {
                        showClearConfirm = false
                        scope.launch {
                            withContext(Dispatchers.IO) { store.clearAll() }
                            refreshNonce++
                        }
                    }
                ) {
                    Text("确认清空", color = MaterialTheme.colorScheme.error)
                }
            },
            dismissButton = {
                TextButton(onClick = { showClearConfirm = false }) {
                    Text("取消")
                }
            }
        )
    }
}

@Composable
private fun SegmentTabButton(
    title: String,
    selected: Boolean,
    modifier: Modifier = Modifier,
    onClick: () -> Unit
) {
    val bgColor = if (selected) MaterialTheme.colorScheme.surface else Color.Transparent
    val textColor = if (selected) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurfaceVariant
    Box(
        modifier = modifier
            .clip(RoundedCornerShape(8.dp))
            .background(bgColor)
            .clickable(onClick = onClick)
            .padding(vertical = 7.dp, horizontal = 8.dp),
        contentAlignment = Alignment.Center
    ) {
        Text(
            text = title,
            fontSize = 12.5.sp,
            fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Normal,
            color = textColor,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis
        )
    }
}

@Composable
private fun CustomDiagEventLine(event: CustomDiagEvent) {
    val levelColor = when (event.lvl) {
        CustomDiagLevel.ERROR -> Color(0xFFFF3B30)
        CustomDiagLevel.WARN -> Color(0xFFFF9500)
        CustomDiagLevel.INFO -> MaterialTheme.colorScheme.primary
        CustomDiagLevel.DEBUG -> MaterialTheme.colorScheme.onSurfaceVariant
    }
    val shortTs = remember(event.ts) {
        val tIdx = event.ts.indexOf('T')
        if (tIdx >= 0 && event.ts.length > tIdx + 9) {
            event.ts.substring(tIdx + 1, minOf(event.ts.length, tIdx + 13))
        } else {
            event.ts
        }
    }
    val detailLine = remember(event.msg, event.kv) {
        val kvText = event.kv?.takeIf { it.isNotEmpty() }
            ?.entries
            ?.sortedBy { it.key }
            ?.joinToString(" ") { "${it.key}=${it.value}" }
            .orEmpty()
        when {
            event.msg.isNotEmpty() && kvText.isNotEmpty() -> "${event.msg} | $kvText"
            event.msg.isNotEmpty() -> event.msg
            else -> kvText
        }
    }
    Column(modifier = Modifier.fillMaxWidth()) {
        Text(
            text = "$shortTs [${event.lvl.wireName}][${event.mod.wireName}] ${event.evt}",
            fontSize = 10.sp,
            lineHeight = 13.sp,
            fontFamily = FontFamily.Monospace,
            fontWeight = FontWeight.SemiBold,
            color = levelColor
        )
        if (detailLine.isNotEmpty()) {
            Text(
                text = detailLine,
                fontSize = 10.5.sp,
                lineHeight = 14.sp,
                fontFamily = FontFamily.Monospace,
                color = MaterialTheme.colorScheme.onSurface
            )
        }
    }
}

private data class CustomDiagSnapshot(
    val events: List<CustomDiagEvent>,
    val diskBytes: Long,
    val isDebug: Boolean,
    val debugRemainingSec: Long,
    val droppedDebug: Long,
    val droppedNonDebug: Long
)

private fun computeDebugRemainingSec(store: CustomDiagnosticLogStore): Long {
    if (store.minLevel != CustomDiagLevel.DEBUG) return 0L
    val enabledAt = store.debugEnabledAtEpochSec ?: return 0L
    val nowSec = System.currentTimeMillis() / 1000.0
    val rem = (enabledAt + store.debugTTLSeconds - nowSec).toLong()
    return rem.coerceAtLeast(0L)
}

private fun formatDurationShort(totalSec: Long): String {
    val hours = totalSec / 3600L
    val mins = (totalSec % 3600L) / 60L
    return if (hours > 0L) {
        "${hours}h${mins}m"
    } else {
        "${mins.coerceAtLeast(1L)}m"
    }
}

private fun formatByteSize(bytes: Long): String {
    return when {
        bytes < 1024L -> "$bytes B"
        bytes < 1024L * 1024L -> String.format(Locale.US, "%.1f KB", bytes / 1024.0)
        else -> String.format(Locale.US, "%.2f MB", bytes / (1024.0 * 1024.0))
    }
}
