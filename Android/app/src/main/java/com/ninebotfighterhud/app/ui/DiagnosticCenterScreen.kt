package com.ninebotfighterhud.app.ui

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.widget.Toast
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowBack
import androidx.compose.material.icons.rounded.ContentCopy
import androidx.compose.material.icons.rounded.DeleteOutline
import androidx.compose.material.icons.rounded.Share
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
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.core.content.FileProvider
import com.ninebotfighterhud.app.core.diagnostics.DiagnosticCategory
import com.ninebotfighterhud.app.core.diagnostics.DiagnosticSeverity
import com.ninebotfighterhud.app.services.AppCoordinator
import java.io.File
import java.text.SimpleDateFormat
import java.util.Locale

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun DiagnosticCenterScreen(
    coordinator: AppCoordinator,
    onBack: () -> Unit
) {
    val ui by coordinator.uiState.collectAsState()
    val context = LocalContext.current
    var selectedCategory by remember { mutableStateOf<DiagnosticCategory?>(null) }

    val snapshot = remember(ui.diagnosticRevision, ui.castTelemetry, ui.isNavigating) {
        coordinator.currentHealthSnapshot()
    }
    val findings = remember(snapshot) { coordinator.currentFindings() }
    val entries = remember(ui.diagnosticRevision, selectedCategory) {
        coordinator.diagnosticStore.filteredEntries(category = selectedCategory, newestFirst = true).take(120)
    }
    val timeFmt = remember { SimpleDateFormat("HH:mm:ss.SSS", Locale.US) }

    fun shareFile(file: File?, mime: String) {
        if (file == null || !file.exists()) {
            Toast.makeText(context, "导出文件失败", Toast.LENGTH_SHORT).show()
            return
        }
        runCatching {
            val uri = FileProvider.getUriForFile(context, "${context.packageName}.fileprovider", file)
            val intent = Intent(Intent.ACTION_SEND).apply {
                type = mime
                putExtra(Intent.EXTRA_STREAM, uri)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
            context.startActivity(Intent.createChooser(intent, "分享诊断报告"))
        }.onFailure {
            Toast.makeText(context, "未找到可用的分享应用", Toast.LENGTH_SHORT).show()
        }
    }

    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text("智能诊断中心", fontWeight = FontWeight.Bold) },
                navigationIcon = {
                    IconButton(onClick = onBack) {
                        Icon(Icons.AutoMirrored.Rounded.ArrowBack, contentDescription = "返回")
                    }
                }
            )
        }
    ) { innerPadding ->
        LazyColumn(
            modifier = Modifier
                .fillMaxSize()
                .padding(innerPadding),
            contentPadding = PaddingValues(horizontal = 16.dp, vertical = 12.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            // 1. 导出操作栏
            item("diag_actions") {
                SectionCard("一键导出（已自动脱敏密钥 / MAC / SN）") {
                    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        FilledTonalButton(
                            onClick = {
                                val md = coordinator.buildDiagnosticMarkdown()
                                val cm = context.getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager
                                cm?.setPrimaryClip(ClipData.newPlainText("NinebotHUD-Diag", md))
                                Toast.makeText(context, "已复制脱敏诊断摘要", Toast.LENGTH_SHORT).show()
                            },
                            modifier = Modifier.weight(1f)
                        ) {
                            Icon(Icons.Rounded.ContentCopy, null)
                            Spacer(Modifier.width(4.dp))
                            Text("复制摘要")
                        }
                        FilledTonalButton(
                            onClick = { shareFile(coordinator.exportDiagnosticReportFile(), "text/plain") },
                            modifier = Modifier.weight(1f)
                        ) {
                            Icon(Icons.Rounded.Share, null)
                            Spacer(Modifier.width(4.dp))
                            Text("导出 TXT")
                        }
                    }
                    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        OutlinedButton(
                            onClick = { shareFile(coordinator.exportDiagnosticJSONFile(), "application/json") },
                            modifier = Modifier.weight(1f)
                        ) { Text("导出全量 JSON") }
                        OutlinedButton(
                            onClick = { coordinator.clearDiagnosticLogs() },
                            colors = ButtonDefaults.outlinedButtonColors(contentColor = MaterialTheme.colorScheme.error)
                        ) {
                            Icon(Icons.Rounded.DeleteOutline, null)
                            Spacer(Modifier.width(4.dp))
                            Text("清空")
                        }
                    }
                }
            }

            // 2. 自动体检结论
            item("diag_findings") {
                SectionCard("自动体检结论") {
                    findings.forEach { f ->
                        val tint = when (f.severity) {
                            DiagnosticSeverity.CRITICAL -> MaterialTheme.colorScheme.error
                            DiagnosticSeverity.WARNING -> Color(0xFFD97706)
                            DiagnosticSeverity.INFO -> MaterialTheme.colorScheme.primary
                            DiagnosticSeverity.OK -> Color(0xFF16A34A)
                        }
                        Card(
                            colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceContainerHigh),
                            shape = RoundedCornerShape(14.dp)
                        ) {
                            Column(Modifier.fillMaxWidth().padding(12.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                                Text("[${f.severity.chineseLabel}][${f.category.displayName}] ${f.title}", color = tint, fontWeight = FontWeight.Bold)
                                Text(f.detail, style = MaterialTheme.typography.bodySmall)
                                Text("建议：${f.suggestedFix}", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                            }
                        }
                    }
                }
            }

            // 3. 实时链路快照
            item("diag_counters") {
                SectionCard("实时链路计数器") {
                    Text(
                        "• 九号投屏：${snapshot.castStatusText} | Wi-Fi ${snapshot.localWiFiIP ?: "无"} -> ${snapshot.targetIP} | 实测 ${String.format(Locale.US, "%.1f", snapshot.actualFPS)}/${snapshot.targetFPS}fps | 编码 ${String.format(Locale.US, "%.1f", snapshot.framePipelineMs)}ms | RTT ${snapshot.rttMilliseconds?.let { "${it}ms" } ?: "--"} | L${snapshot.congestionLevel} ${snapshot.effectiveBitrateKbps}k | 已发 ${snapshot.sentFrames} 帧",
                        style = MaterialTheme.typography.bodySmall,
                        fontFamily = FontFamily.Monospace
                    )
                    Text(
                        "• 九号车辆蓝牙：${snapshot.vehicleBLEStatus} | 开屏=${snapshot.vehicleBLEProjectionStatus} | 倍率=${String.format(Locale.US, "%.3f×", snapshot.vehicleBLEHallMultiplier)}",
                        style = MaterialTheme.typography.bodySmall,
                        fontFamily = FontFamily.Monospace
                    )
                    Text(
                        "• 彦阳保护板：${snapshot.bmsPhase} | 协议=${snapshot.bmsProtocolName ?: "--"} | 收包=${snapshot.bmsPacketsReceived} | CRC错=${snapshot.bmsCRCErrorCount}",
                        style = MaterialTheme.typography.bodySmall,
                        fontFamily = FontFamily.Monospace
                    )
                    Text(
                        "• 定位与惯导：权限=${snapshot.locationAuthStatus} | GPS锁=${snapshot.gpsLocked} | IMU=${snapshot.imuActive} | 颠簸=${(snapshot.bumpIntensity * 100).toInt()}%",
                        style = MaterialTheme.typography.bodySmall,
                        fontFamily = FontFamily.Monospace
                    )
                }
            }

            // 4. YYBMS 最近原始 HEX
            if (snapshot.bmsRecentHexFrames.isNotEmpty()) {
                item("diag_hex") {
                    SectionCard("YYBMS 最近原始报文 HEX") {
                        snapshot.bmsRecentHexFrames.takeLast(8).forEach { hex ->
                            Text(hex, style = MaterialTheme.typography.labelSmall, fontFamily = FontFamily.Monospace)
                        }
                    }
                }
            }

            // 5. 时间线过滤
            item("diag_filter") {
                LazyRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    item("all") {
                        FilterChip(
                            selected = selectedCategory == null,
                            onClick = { selectedCategory = null },
                            label = { Text("全部 (${ui.diagnosticEntryCount})") }
                        )
                    }
                    items(DiagnosticCategory.entries) { cat ->
                        FilterChip(
                            selected = selectedCategory == cat,
                            onClick = { selectedCategory = if (selectedCategory == cat) null else cat },
                            label = { Text(cat.displayName) }
                        )
                    }
                }
            }

            items(entries, key = { it.id }) { entry ->
                Text(
                    entry.formattedLine(timeFmt),
                    style = MaterialTheme.typography.labelSmall,
                    fontFamily = FontFamily.Monospace,
                    color = when {
                        entry.level.rank >= 3 -> MaterialTheme.colorScheme.error
                        entry.level.rank == 2 -> Color(0xFFD97706)
                        else -> MaterialTheme.colorScheme.onSurfaceVariant
                    }
                )
            }
        }
    }
}
