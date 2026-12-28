// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.ui.custom

import android.content.Context
import android.content.Intent
import android.net.Uri
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.drawscope.Stroke
import kotlin.math.cos
import kotlin.math.sin
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.AddLocationAlt
import androidx.compose.material.icons.filled.DeleteOutline
import androidx.compose.material.icons.filled.DirectionsWalk
import androidx.compose.material.icons.filled.LocalParking
import androidx.compose.material.icons.filled.Warning
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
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
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.zyfzsi.ninebotdash.core.custom.ParkingLocationCaptureEngine
import com.zyfzsi.ninebotdash.core.custom.ParkingLocationRecord
import com.zyfzsi.ninebotdash.core.custom.ParkingLocationSource
import com.zyfzsi.ninebotdash.core.custom.ParkingLocationStorageState
import com.zyfzsi.ninebotdash.custom.CustomFeatureStore
import java.util.Locale
import kotlin.math.roundToInt

/**
 * F05: 停车位置自动记录与寻车导航弹窗。
 * - 自动记录来源：行程归档尾段有效 GPS / 熄火断连确认。
 * - 支持手动标记（含楼层/备注）、室内漂移低置信度提示、步行寻车（高德优先 + `geo:` 回退）。
 * - 存储异常时 fail-closed 展示错误横幅。
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ParkingLocationSheet(
    customStore: CustomFeatureStore,
    onDismiss: () -> Unit
) {
    val context = LocalContext.current
    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)
    val records by customStore.parkingLocations.collectAsState()
    val storageState by customStore.parkingStorageState.collectAsState()

    var showManualDialog by remember { mutableStateOf(false) }
    var statusMessage by remember { mutableStateOf<String?>(null) }
    var currentLoc by remember { mutableStateOf(customStore.currentFreshLocationForParkingFinder()) }

    LaunchedEffect(Unit) {
        customStore.reloadParkingLocations()
        currentLoc = customStore.currentFreshLocationForParkingFinder()
    }

    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = sheetState,
        containerColor = MaterialTheme.colorScheme.background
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
                    imageVector = Icons.Default.LocalParking,
                    contentDescription = null,
                    tint = MaterialTheme.colorScheme.primary,
                    modifier = Modifier.size(22.dp)
                )
                Spacer(Modifier.width(8.dp))
                Column(modifier = Modifier.weight(1f)) {
                    Text(
                        text = "停车定位与寻车",
                        fontWeight = FontWeight.Bold,
                        fontSize = 18.sp
                    )
                    Text(
                        text = "行程归档或熄火断连后自动保存，仅存本地不导出",
                        fontSize = 11.5.sp,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                }
                FilledTonalButton(
                    onClick = { showManualDialog = true },
                    enabled = storageState.isHealthy
                ) {
                    Icon(Icons.Default.AddLocationAlt, contentDescription = null, modifier = Modifier.size(16.dp))
                    Spacer(Modifier.width(4.dp))
                    Text("手动标记", fontSize = 12.sp)
                }
            }

            if (!storageState.isHealthy) {
                Surface(
                    shape = RoundedCornerShape(12.dp),
                    color = MaterialTheme.colorScheme.errorContainer.copy(alpha = 0.75f),
                    border = BorderStroke(1.dp, MaterialTheme.colorScheme.error.copy(alpha = 0.5f)),
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Row(
                        modifier = Modifier.padding(12.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp)
                    ) {
                        Icon(Icons.Default.Warning, contentDescription = null, tint = MaterialTheme.colorScheme.error)
                        val storageErrMsg = when (val st = storageState) {
                            is com.zyfzsi.ninebotdash.core.custom.ParkingLocationStorageState.ReadFailed -> st.reason
                            is com.zyfzsi.ninebotdash.core.custom.ParkingLocationStorageState.Corrupted -> st.reason
                            else -> "停车位置存储不可用（已启用写保护）"
                        }
                        Text(
                            text = storageErrMsg,
                            fontSize = 12.sp,
                            color = MaterialTheme.colorScheme.onErrorContainer
                        )
                    }
                }
            }

            statusMessage?.let { msg ->
                Surface(
                    shape = RoundedCornerShape(10.dp),
                    color = MaterialTheme.colorScheme.secondaryContainer.copy(alpha = 0.7f),
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Text(
                        text = msg,
                        fontSize = 12.sp,
                        color = MaterialTheme.colorScheme.onSecondaryContainer,
                        modifier = Modifier.padding(horizontal = 12.dp, vertical = 8.dp)
                    )
                }
            }

            if (records.isEmpty()) {
                Card(
                    modifier = Modifier.fillMaxWidth(),
                    shape = RoundedCornerShape(16.dp),
                    colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surface)
                ) {
                    Column(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(24.dp),
                        horizontalAlignment = Alignment.CenterHorizontally,
                        verticalArrangement = Arrangement.spacedBy(8.dp)
                    ) {
                        Text("暂无停车位置记录", fontWeight = FontWeight.SemiBold, fontSize = 15.sp)
                        Text(
                            text = "完成一趟骑行或点击右上角「手动标记」即可记录爱车停放位置，支持一键高德步行寻车。",
                            fontSize = 12.sp,
                            color = MaterialTheme.colorScheme.onSurfaceVariant
                        )
                    }
                }
            } else {
                LazyColumn(
                    verticalArrangement = Arrangement.spacedBy(10.dp),
                    modifier = Modifier.fillMaxWidth()
                ) {
                    items(records, key = { it.vehicleKey }) { record ->
                        ParkingLocationRecordCard(
                            record = record,
                            currentLoc = currentLoc,
                            onNavigate = {
                                launchWalkingFinderIntent(context, record) { err ->
                                    statusMessage = err
                                }
                            },
                            onDelete = {
                                customStore.deleteParkingLocation(record.vehicleKey) { res ->
                                    res.onFailure { e ->
                                        statusMessage = "删除失败：${e.localizedMessage ?: "未知错误"}"
                                    }
                                }
                            }
                        )
                    }
                }
            }
        }
    }

    if (showManualDialog) {
        var floorInput by remember { mutableStateOf("") }
        var noteInput by remember { mutableStateOf("") }
        AlertDialog(
            onDismissRequest = { showManualDialog = false },
            title = { Text("手动标记停车位", fontWeight = FontWeight.Bold) },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text(
                        text = "使用当前实时 GPS 位置覆盖当前车辆的停车记录。",
                        fontSize = 12.sp,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                    OutlinedTextField(
                        value = floorInput,
                        onValueChange = { floorInput = it },
                        label = { Text("楼层 / 区域（可选，如 B2-C区）") },
                        singleLine = true,
                        modifier = Modifier.fillMaxWidth()
                    )
                    OutlinedTextField(
                        value = noteInput,
                        onValueChange = { noteInput = it },
                        label = { Text("备注（可选，如 靠近3号电梯）") },
                        singleLine = true,
                        modifier = Modifier.fillMaxWidth()
                    )
                }
            },
            confirmButton = {
                Button(
                    onClick = {
                        showManualDialog = false
                        customStore.recordManualParkingLocation(
                            note = noteInput.trim().takeIf { it.isNotEmpty() },
                            floorHint = floorInput.trim().takeIf { it.isNotEmpty() }
                        ) { res ->
                            res.onSuccess {
                                statusMessage = "已更新当前车辆停车位置"
                                currentLoc = customStore.currentFreshLocationForParkingFinder()
                            }.onFailure { err ->
                                statusMessage = err.localizedMessage ?: "记录停车位失败"
                            }
                        }
                    }
                ) {
                    Text("保存")
                }
            },
            dismissButton = {
                TextButton(onClick = { showManualDialog = false }) {
                    Text("取消")
                }
            }
        )
    }
}

@Composable
private fun ParkingLocationRecordCard(
    record: ParkingLocationRecord,
    currentLoc: Triple<Double, Double, Double>?,
    onNavigate: () -> Unit,
    onDelete: () -> Unit
) {
    val metrics = remember(record, currentLoc) {
        currentLoc?.let { (lat, lon, _) ->
            ParkingLocationCaptureEngine.finderMetrics(lat, lon, record.latitudeWGS84, record.longitudeWGS84)
        }
    }
    val sourceLabel = when (record.source) {
        ParkingLocationSource.MANUAL_OVERRIDE -> "手动标记"
        ParkingLocationSource.RIDE_ARCHIVE_CONFIRMED -> "行程归档自动记录"
        ParkingLocationSource.POWER_OFF_CONFIRMED -> "熄火/断连自动记录"
    }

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
                verticalAlignment = Alignment.CenterVertically
            ) {
                Column(modifier = Modifier.weight(1f)) {
                    Text(
                        text = record.vehicleName?.takeIf { it.isNotBlank() } ?: "我的九号电动车",
                        fontWeight = FontWeight.SemiBold,
                        fontSize = 15.sp
                    )
                    Text(
                        text = "${TripFormatUtils.formatDateHeader(record.parkedAt)} · $sourceLabel",
                        fontSize = 11.5.sp,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                }
                if (record.isUncertain) {
                    Surface(
                        shape = RoundedCornerShape(999.dp),
                        color = Color(0xFFFF9500).copy(alpha = 0.18f)
                    ) {
                        Text(
                            text = "精度不足·不确定范围",
                            fontSize = 10.sp,
                            color = Color(0xFFFF9500),
                            modifier = Modifier.padding(horizontal = 8.dp, vertical = 3.dp)
                        )
                    }
                }
                IconButton(onClick = onDelete, modifier = Modifier.size(32.dp)) {
                    Icon(
                        Icons.Default.DeleteOutline,
                        contentDescription = "删除停车记录",
                        tint = MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier.size(18.dp)
                    )
                }
            }

            Text(
                text = String.format(
                    Locale.US,
                    "WGS-84: %.6f, %.6f · 精度 ±%.0fm",
                    record.latitudeWGS84,
                    record.longitudeWGS84,
                    record.horizontalAccuracyMeters
                ),
                fontSize = 11.5.sp,
                fontFamily = FontFamily.Monospace,
                color = MaterialTheme.colorScheme.onSurfaceVariant
            )

            // F05: Local offline parking uncertainty circle & bearing radar (no private upload, no real-time vehicle claim)
            Surface(
                shape = RoundedCornerShape(12.dp),
                color = MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.35f),
                border = BorderStroke(0.5.dp, MaterialTheme.colorScheme.outline.copy(alpha = 0.35f)),
                modifier = Modifier
                    .fillMaxWidth()
                    .height(110.dp)
            ) {
                val pinColor = if (record.isUncertain) Color(0xFFFF9500) else MaterialTheme.colorScheme.primary
                val userColor = Color(0xFF34C759)
                val ringColor = MaterialTheme.colorScheme.outline.copy(alpha = 0.3f)
                Box(modifier = Modifier.fillMaxWidth()) {
                    Canvas(modifier = Modifier.fillMaxWidth().height(110.dp)) {
                        val cx = size.width / 2f
                        val cy = size.height / 2f
                        val center = Offset(cx, cy)
                        val maxR = minOf(size.width, size.height) * 0.40f
                        // Accuracy uncertainty ring scaled to horizontalAccuracyMeters (5m..100m)
                        val accFrac = ((record.horizontalAccuracyMeters.toFloat() - 5f) / 95f).coerceIn(0.18f, 1.0f)
                        val accR = maxR * accFrac
                        drawCircle(color = ringColor, radius = maxR, center = center, style = Stroke(width = 1f))
                        drawCircle(color = pinColor.copy(alpha = 0.16f), radius = accR, center = center)
                        drawCircle(color = pinColor, radius = accR, center = center, style = Stroke(width = 2f))
                        drawCircle(color = pinColor, radius = 6f, center = center)
                        if (metrics != null) {
                            val rad = Math.toRadians(metrics.bearingDegrees)
                            val ux = cx - (sin(rad).toFloat() * maxR * 0.85f)
                            val uy = cy + (cos(rad).toFloat() * maxR * 0.85f)
                            val userOffset = Offset(ux, uy)
                            drawLine(color = userColor, start = userOffset, end = center, strokeWidth = 2.5f)
                            drawCircle(color = userColor, radius = 5f, center = userOffset)
                        }
                    }
                    Text(
                        text = "停车时定位精度约 ±${record.horizontalAccuracyMeters.roundToInt()} 米。停车位置仅保存在本机，不会上传云端；显示位置为停车瞬间记录，非车辆实时位置。",
                        fontSize = 9.5.sp,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier
                            .align(Alignment.BottomStart)
                            .padding(6.dp)
                    )
                }
            }

            if (metrics != null) {
                val distText = if (metrics.distanceMeters >= 1000.0) {
                    String.format(Locale.US, "%.2f km", metrics.distanceMeters / 1000.0)
                } else {
                    "${metrics.distanceMeters.roundToInt()} m"
                }
                val walkMinutes = kotlin.math.max(1, (metrics.distanceMeters / 80.0).roundToInt())
                Text(
                    text = "直线距离 $distText · 方向 ${metrics.cardinalDirection}（${metrics.bearingDegrees.roundToInt()}°）· 步行约 $walkMinutes 分钟",
                    fontSize = 12.sp,
                    color = MaterialTheme.colorScheme.primary,
                    fontWeight = FontWeight.Medium
                )
            }

            record.note?.takeIf { it.isNotBlank() }?.let { noteText ->
                Text(
                    text = "备注：$noteText",
                    fontSize = 12.sp,
                    color = MaterialTheme.colorScheme.onSurface
                )
            }

            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.End
            ) {
                Button(onClick = onNavigate) {
                    Icon(Icons.Default.DirectionsWalk, contentDescription = null, modifier = Modifier.size(16.dp))
                    Spacer(Modifier.width(6.dp))
                    Text("步行去寻车", fontSize = 12.5.sp)
                }
            }
        }
    }
}

private fun launchWalkingFinderIntent(
    context: Context,
    record: ParkingLocationRecord,
    onError: (String) -> Unit
) {
    val amapUri = Uri.parse(ParkingLocationCaptureEngine.amapWalkingUri(record))
    val amapIntent = Intent(Intent.ACTION_VIEW, amapUri).apply {
        addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
    }
    if (amapIntent.resolveActivity(context.packageManager) != null) {
        runCatching { context.startActivity(amapIntent) }
            .onFailure { onError("无法拉起高德地图，请检查是否已安装") }
        return
    }
    val geoUri = Uri.parse(ParkingLocationCaptureEngine.geoFallbackUri(record))
    val geoIntent = Intent(Intent.ACTION_VIEW, geoUri).apply {
        addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
    }
    runCatching { context.startActivity(geoIntent) }
        .onFailure { onError("未找到可用的地图导航应用") }
}
