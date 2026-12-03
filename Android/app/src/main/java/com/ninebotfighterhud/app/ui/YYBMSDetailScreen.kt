package com.ninebotfighterhud.app.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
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
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.BluetoothSearching
import androidx.compose.material.icons.rounded.CheckCircle
import androidx.compose.material.icons.rounded.LinkOff
import androidx.compose.material.icons.rounded.Refresh
import androidx.compose.material.icons.rounded.Stop
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.ListItem
import androidx.compose.material3.ListItemDefaults
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SegmentedButton
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.material3.SingleChoiceSegmentedButtonRow
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import com.ninebotfighterhud.app.core.models.YYBMSCurrentPolarity
import com.ninebotfighterhud.app.services.AppCoordinator
import java.util.Locale

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun YYBMSDetailScreen(coordinator: AppCoordinator) {
    val ui by coordinator.uiState.collectAsState()
    val bms by coordinator.bmsManager.state.collectAsState()
    val metrics by coordinator.metrics.collectAsState()
    val reading = metrics.activeBMSReading ?: bms.latestSample?.reading
    var showUnbindConfirm by remember { mutableStateOf(false) }

    Scaffold(
        topBar = {
            TopAppBar(title = { Text("电池 · 彦阳保护板", fontWeight = FontWeight.Bold) })
        }
    ) { innerPadding ->
        LazyColumn(
            modifier = Modifier
                .fillMaxSize()
                .padding(innerPadding),
            contentPadding = PaddingValues(horizontal = 16.dp, vertical = 12.dp),
            verticalArrangement = Arrangement.spacedBy(14.dp)
        ) {
            // 连接状态与操作
            item("bms_conn") {
                Card(
                    colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceContainerLow),
                    shape = RoundedCornerShape(24.dp)
                ) {
                    Column(modifier = Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween, verticalAlignment = Alignment.CenterVertically) {
                            Text(
                                if (bms.boundDeviceAddress != null) bms.boundDeviceName else "未绑定彦阳保护板",
                                style = MaterialTheme.typography.titleMedium,
                                fontWeight = FontWeight.SemiBold,
                                color = if (bms.boundDeviceAddress != null) MaterialTheme.colorScheme.onSurface else MaterialTheme.colorScheme.onSurfaceVariant
                            )
                            Text(
                                bms.phase.displayName,
                                style = MaterialTheme.typography.labelMedium,
                                color = MaterialTheme.colorScheme.primary
                            )
                        }
                        Text(bms.statusText, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        Text(
                            "严格只读 Modbus FC03 · 收包 ${coordinator.bmsManager.packetsReceivedCount} · CRC错 ${coordinator.bmsManager.crcErrorCount}",
                            style = MaterialTheme.typography.labelSmall,
                            fontFamily = FontFamily.Monospace,
                            color = MaterialTheme.colorScheme.onSurfaceVariant
                        )
                        Button(
                            onClick = {
                                if (bms.isScanning) coordinator.bmsManager.stopScan()
                                else coordinator.bmsManager.startScan()
                            },
                            modifier = Modifier.fillMaxWidth()
                        ) {
                            Icon(
                                if (bms.isScanning) Icons.Rounded.Stop else Icons.AutoMirrored.Rounded.BluetoothSearching,
                                null
                            )
                            Spacer(Modifier.width(6.dp))
                            Text(if (bms.isScanning) "停止扫描保护板" else "扫描附近彦阳保护板")
                        }
                        if (bms.boundDeviceAddress != null) {
                            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                                FilledTonalButton(
                                    onClick = { coordinator.bmsManager.retryConnect() },
                                    modifier = Modifier.weight(1f)
                                ) {
                                    Icon(Icons.Rounded.Refresh, null)
                                    Spacer(Modifier.width(6.dp))
                                    Text("立即重连")
                                }
                                OutlinedButton(
                                    onClick = { showUnbindConfirm = true },
                                    colors = ButtonDefaults.outlinedButtonColors(contentColor = MaterialTheme.colorScheme.error),
                                    modifier = Modifier.weight(1f)
                                ) {
                                    Icon(Icons.Rounded.LinkOff, null)
                                    Spacer(Modifier.width(6.dp))
                                    Text("解绑保护板")
                                }
                            }
                        }
                    }
                }
            }

            // 电流方向极性
            item("bms_polarity") {
                Card(
                    colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceContainerLow),
                    shape = RoundedCornerShape(24.dp)
                ) {
                    Column(modifier = Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        Text("彦阳电流方向极性", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
                        SingleChoiceSegmentedButtonRow(modifier = Modifier.fillMaxWidth()) {
                            YYBMSCurrentPolarity.entries.forEachIndexed { idx, p ->
                                SegmentedButton(
                                    selected = ui.settings.bmsCurrentPolarity == p,
                                    onClick = { coordinator.updateSettings { it.copy(bmsCurrentPolarity = p) } },
                                    shape = SegmentedButtonDefaults.itemShape(idx, YYBMSCurrentPolarity.entries.size)
                                ) { Text(p.title) }
                            }
                        }
                        Text(
                            "加速输出应为正功率、动能回收应为负功率；若正负号相反，切换「反向取反」即刻生效。",
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant
                        )
                    }
                }
            }

            // 实时电包指标
            if (reading != null) {
                item("bms_live") {
                    Card(
                        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceContainerLow),
                        shape = RoundedCornerShape(24.dp)
                    ) {
                        Column(modifier = Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                            Text("电池包实时遥测（${reading.variant.displayName}）", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
                            KeyValRow("总电压", String.format(Locale.US, "%.2f V", reading.voltage))
                            KeyValRow("实时电流", reading.current?.let { String.format(Locale.US, "%+.2f A", it) } ?: "--")
                            KeyValRow("实时功率", reading.power?.let { "${if (it > 0) "+" else ""}$it W" } ?: "--")
                            KeyValRow("剩余电量 SOC", reading.soc?.let { "$it%" } ?: "--")
                            KeyValRow("MOS 温度", reading.mosTemperature?.let { String.format(Locale.US, "%.1f °C", it) } ?: "--")
                            KeyValRow("最高电芯温度", reading.maxBatteryTemperature?.let { String.format(Locale.US, "%.1f °C", it) } ?: "--")
                            KeyValRow("单体压差 ΔV", reading.cellDelta?.let { String.format(Locale.US, "%.3f V", it) } ?: "--")
                            if (reading.hasAlarm) {
                                Text(
                                    "⚠️ ${reading.alarmSummary}",
                                    color = MaterialTheme.colorScheme.error,
                                    fontWeight = FontWeight.Bold
                                )
                            }
                        }
                    }
                }

                // 逐串单体电压柱状图
                val validCells = reading.cells.mapIndexedNotNull { idx, v -> v?.let { idx + 1 to it } }
                if (validCells.isNotEmpty()) {
                    item("bms_cells") {
                        val minV = validCells.minOf { it.second }
                        val maxV = validCells.maxOf { it.second }
                        Card(
                            colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceContainerLow),
                            shape = RoundedCornerShape(24.dp)
                        ) {
                            Column(modifier = Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                                Text("逐串单体电压（${validCells.size} 串）", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
                                validCells.forEach { (idx, v) ->
                                    val ratio = ((v - 2.8) / 1.45).coerceIn(0.05, 1.0).toFloat()
                                    val barColor = when {
                                        v == maxV -> Color(0xFF0EA5E9)
                                        v == minV -> Color(0xFFF59E0B)
                                        else -> Color(0xFF22C55E)
                                    }
                                    Row(
                                        modifier = Modifier.fillMaxWidth(),
                                        verticalAlignment = Alignment.CenterVertically,
                                        horizontalArrangement = Arrangement.spacedBy(8.dp)
                                    ) {
                                        Text(
                                            String.format(Locale.US, "#%02d", idx),
                                            style = MaterialTheme.typography.labelSmall,
                                            fontFamily = FontFamily.Monospace,
                                            modifier = Modifier.width(30.dp)
                                        )
                                        Box(
                                            modifier = Modifier
                                                .weight(1f)
                                                .height(10.dp)
                                                .clip(RoundedCornerShape(5.dp))
                                                .background(MaterialTheme.colorScheme.surfaceContainerHighest)
                                        ) {
                                            Box(
                                                modifier = Modifier
                                                    .fillMaxWidth(ratio)
                                                    .height(10.dp)
                                                    .clip(RoundedCornerShape(5.dp))
                                                    .background(barColor)
                                            )
                                        }
                                        Text(
                                            String.format(Locale.US, "%.3fV", v),
                                            style = MaterialTheme.typography.labelSmall,
                                            fontFamily = FontFamily.Monospace,
                                            modifier = Modifier.width(52.dp)
                                        )
                                    }
                                }
                            }
                        }
                    }
                }
            }

            // 扫描到的设备列表
            if (bms.discoveredDevices.isNotEmpty()) {
                item("bms_devices") {
                    Card(
                        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceContainerLow),
                        shape = RoundedCornerShape(24.dp)
                    ) {
                        Column(modifier = Modifier.padding(vertical = 8.dp)) {
                            Text(
                                "附近保护板设备（点击绑定）",
                                style = MaterialTheme.typography.titleSmall,
                                fontWeight = FontWeight.SemiBold,
                                modifier = Modifier.padding(horizontal = 16.dp, vertical = 6.dp)
                            )
                            bms.discoveredDevices.forEachIndexed { idx, dev ->
                                val isBound = bms.boundDeviceAddress == dev.address
                                ListItem(
                                    modifier = Modifier.clickable { coordinator.bmsManager.bindAndConnect(dev.address) },
                                    colors = ListItemDefaults.colors(containerColor = Color.Transparent),
                                    headlineContent = { Text(dev.name, fontWeight = if (dev.isLikelyYanyang) FontWeight.Bold else FontWeight.Normal) },
                                    supportingContent = { Text("${dev.address}${if (dev.isLikelyYanyang) " · 疑似彦阳保护板" else ""}") },
                                    trailingContent = {
                                        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                                            Text("${dev.rssi} dBm", style = MaterialTheme.typography.labelSmall, fontFamily = FontFamily.Monospace)
                                            if (isBound) {
                                                Icon(Icons.Rounded.CheckCircle, contentDescription = "已绑定", tint = Color(0xFF16A34A))
                                            }
                                        }
                                    }
                                )
                                if (idx < bms.discoveredDevices.lastIndex) {
                                    HorizontalDivider(modifier = Modifier.padding(horizontal = 16.dp))
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    if (showUnbindConfirm) {
        AlertDialog(
            onDismissRequest = { showUnbindConfirm = false },
            title = { Text("确认解绑「${bms.boundDeviceName}」？") },
            text = { Text("解绑后会立即断开当前连接并停止自动回连，可随时重新扫描绑定。") },
            confirmButton = {
                TextButton(onClick = {
                    showUnbindConfirm = false
                    coordinator.bmsManager.unbindDevice()
                }) {
                    Text("解绑", color = MaterialTheme.colorScheme.error)
                }
            },
            dismissButton = {
                TextButton(onClick = { showUnbindConfirm = false }) { Text("取消") }
            }
        )
    }
}

@Composable
private fun KeyValRow(label: String, value: String) {
    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
        Text(label, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
        Text(value, style = MaterialTheme.typography.bodyMedium, fontFamily = FontFamily.Monospace, fontWeight = FontWeight.SemiBold)
    }
}
