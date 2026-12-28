// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.ui.custom

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.gestures.detectTapGestures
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
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.AddLocationAlt
import androidx.compose.material.icons.filled.DeleteOutline
import androidx.compose.material.icons.filled.Edit
import androidx.compose.material.icons.filled.MyLocation
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material.icons.filled.Shield
import androidx.compose.material.icons.filled.Warning
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.input.pointer.pointerInput
import kotlin.math.cos
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Slider
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import com.zyfzsi.ninebotdash.core.custom.PrivacyZone
import com.zyfzsi.ninebotdash.custom.CustomFeatureStore
import java.util.Locale
import kotlin.math.roundToInt

/**
 * F06: Custom Privacy Zones Management Sheet (1:1 aligned with iOS `PrivacyZonesView`).
 * - Strictly local-only (`privacy_zones.json`), never exported into backups or cloud sync.
 * - Fail-closed banner when storage is corrupted/unreadable.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun PrivacyZonesSheet(
    customStore: CustomFeatureStore,
    onDismiss: () -> Unit
) {
    val zones by customStore.privacyZones.collectAsState()
    val storageState by customStore.privacyStorageState.collectAsState()

    var editingZoneId by remember { mutableStateOf<String?>(null) }
    var nameDraft by remember { mutableStateOf("") }
    var latDraft by remember { mutableStateOf("") }
    var lonDraft by remember { mutableStateOf("") }
    var radiusMeters by remember { mutableFloatStateOf(PrivacyZone.DEFAULT_RADIUS_METERS.toFloat()) }
    var feedback by remember { mutableStateOf<String?>(null) }
    var feedbackIsError by remember { mutableStateOf(false) }

    LaunchedEffect(Unit) {
        customStore.reloadPrivacyZones()
    }

    Dialog(
        onDismissRequest = onDismiss,
        properties = DialogProperties(usePlatformDefaultWidth = false)
    ) {
        Surface(
            modifier = Modifier.fillMaxSize(),
            color = MaterialTheme.colorScheme.background
        ) {
            Scaffold(
                containerColor = MaterialTheme.colorScheme.background,
                topBar = {
                    TopAppBar(
                        title = { Text("自定义隐私区域", fontWeight = FontWeight.Bold, fontSize = 18.sp) },
                        navigationIcon = {
                            IconButton(onClick = onDismiss) {
                                Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "返回")
                            }
                        },
                        actions = {
                            IconButton(onClick = { customStore.reloadPrivacyZones() }) {
                                Icon(Icons.Default.Refresh, contentDescription = "重新加载")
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
                    item(key = "privacy_info") {
                        Surface(
                            shape = RoundedCornerShape(14.dp),
                            color = MaterialTheme.colorScheme.primaryContainer.copy(alpha = 0.45f),
                            modifier = Modifier.fillMaxWidth()
                        ) {
                            Row(
                                modifier = Modifier.padding(12.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(10.dp)
                            ) {
                                Icon(
                                    Icons.Default.Shield,
                                    contentDescription = null,
                                    tint = MaterialTheme.colorScheme.primary,
                                    modifier = Modifier.size(20.dp)
                                )
                                Text(
                                    text = "所有启用的隐私区域将自动屏蔽对外分享海报、周期足迹及 GPX / CSV 导出轨迹（私有 .ndtrips.json 备份保持完整无损）。隐私区域仅保存在本机，永不上传同步或写入备份。",
                                    fontSize = 12.sp,
                                    color = MaterialTheme.colorScheme.onPrimaryContainer
                                )
                            }
                        }
                    }

                    if (!storageState.isHealthy) {
                        item(key = "storage_unhealthy_banner") {
                            Surface(
                                shape = RoundedCornerShape(14.dp),
                                color = MaterialTheme.colorScheme.errorContainer.copy(alpha = 0.75f),
                                border = BorderStroke(1.dp, MaterialTheme.colorScheme.error.copy(alpha = 0.5f)),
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
                                        text = storageState.failureMessage ?: "隐私区存储异常，已阻止所有对外导出与分享。",
                                        fontSize = 12.sp,
                                        color = MaterialTheme.colorScheme.onErrorContainer,
                                        modifier = Modifier.weight(1f)
                                    )
                                }
                            }
                        }
                    }

                    item(key = "add_zone_card") {
                        Card(
                            modifier = Modifier.fillMaxWidth(),
                            shape = RoundedCornerShape(16.dp),
                            colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surface)
                        ) {
                            Column(
                                modifier = Modifier.padding(14.dp),
                                verticalArrangement = Arrangement.spacedBy(10.dp)
                            ) {
                                Row(
                                    modifier = Modifier.fillMaxWidth(),
                                    verticalAlignment = Alignment.CenterVertically
                                ) {
                                    Icon(
                                        Icons.Default.AddLocationAlt,
                                        contentDescription = null,
                                        tint = MaterialTheme.colorScheme.primary,
                                        modifier = Modifier.size(18.dp)
                                    )
                                    Spacer(Modifier.width(6.dp))
                                    Text("添加隐私区域", fontWeight = FontWeight.SemiBold, fontSize = 15.sp)
                                }

                                OutlinedTextField(
                                    value = nameDraft,
                                    onValueChange = { nameDraft = it },
                                    label = { Text("区域名称（如：家 / 公司）", fontSize = 12.sp) },
                                    singleLine = true,
                                    modifier = Modifier.fillMaxWidth(),
                                    shape = RoundedCornerShape(12.dp)
                                )

                                Row(
                                    modifier = Modifier.fillMaxWidth(),
                                    horizontalArrangement = Arrangement.spacedBy(8.dp)
                                ) {
                                    OutlinedTextField(
                                        value = latDraft,
                                        onValueChange = { latDraft = it },
                                        label = { Text("纬度 (WGS-84)", fontSize = 11.5.sp) },
                                        singleLine = true,
                                        modifier = Modifier.weight(1f),
                                        shape = RoundedCornerShape(12.dp)
                                    )
                                    OutlinedTextField(
                                        value = lonDraft,
                                        onValueChange = { lonDraft = it },
                                        label = { Text("经度 (WGS-84)", fontSize = 11.5.sp) },
                                        singleLine = true,
                                        modifier = Modifier.weight(1f),
                                        shape = RoundedCornerShape(12.dp)
                                    )
                                }

                                Row(
                                    modifier = Modifier.fillMaxWidth(),
                                    verticalAlignment = Alignment.CenterVertically
                                ) {
                                    Text(
                                        text = "屏蔽半径：${radiusMeters.roundToInt()} m",
                                        fontSize = 12.5.sp,
                                        fontFamily = FontFamily.Monospace,
                                        modifier = Modifier.weight(1f)
                                    )
                                    OutlinedButton(
                                        onClick = {
                                            val fresh = customStore.currentFreshLocationForParkingFinder()
                                            if (fresh != null) {
                                                latDraft = String.format(Locale.US, "%.6f", fresh.first)
                                                lonDraft = String.format(Locale.US, "%.6f", fresh.second)
                                                feedback = "已填入当前 GPS 坐标（精度 ±${fresh.third.roundToInt()}m）"
                                                feedbackIsError = false
                                            } else {
                                                feedback = "当前无有效 GPS 定位，请手动输入坐标或在室外重试"
                                                feedbackIsError = true
                                            }
                                        }
                                    ) {
                                        Icon(Icons.Default.MyLocation, contentDescription = null, modifier = Modifier.size(15.dp))
                                        Spacer(Modifier.width(4.dp))
                                        Text("用当前定位", fontSize = 11.5.sp)
                                    }
                                }

                                // F06: Offline local map-grid circle picker with UNIFORM meters/pixel X&Y projection
                                // anchored strictly to real local coordinates (draft -> fresh GPS -> local recorded trips).
                                // NEVER fabricates a fake city anchor; ZERO network upload of private coords.
                                val uiState by customStore.uiState.collectAsState()
                                val parsedLat = latDraft.trim().toDoubleOrNull()?.takeIf { it.isFinite() && it in -90.0..90.0 }
                                val parsedLon = lonDraft.trim().toDoubleOrNull()?.takeIf { it.isFinite() && it in -180.0..180.0 }
                                val freshGpsAnchor = customStore.currentFreshLocationForParkingFinder()
                                val localTripAnchor = remember(uiState.recordedTrips) {
                                    uiState.recordedTrips.asSequence()
                                        .flatMap { it.trackPoints.asSequence() }
                                        .firstOrNull {
                                            com.zyfzsi.ninebotdash.custom.TripGeoMath
                                                .isValidCoordinate(it.latitude, it.longitude)
                                        }
                                        ?.let { it.latitude to it.longitude }
                                }
                                val anchorLatLon: Pair<Double, Double>? = when {
                                    parsedLat != null && parsedLon != null -> parsedLat to parsedLon
                                    freshGpsAnchor != null -> freshGpsAnchor.first to freshGpsAnchor.second
                                    localTripAnchor != null -> localTripAnchor
                                    else -> null
                                }
                                Surface(
                                    shape = RoundedCornerShape(12.dp),
                                    color = MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.4f),
                                    border = BorderStroke(0.5.dp, MaterialTheme.colorScheme.outline.copy(alpha = 0.4f)),
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .height(156.dp)
                                ) {
                                    val circleColor = MaterialTheme.colorScheme.primary
                                    val gridColor = MaterialTheme.colorScheme.outline.copy(alpha = 0.25f)
                                    val trackRefColor = MaterialTheme.colorScheme.tertiary.copy(alpha = 0.55f)
                                    Box(modifier = Modifier.fillMaxSize()) {
                                        if (anchorLatLon == null) {
                                            Text(
                                                text = "暂无本地坐标参照（请先开启定位、手动输入经纬度或完成一次本地骑行；本页绝不伪造默认城市坐标，也不联网）",
                                                fontSize = 11.sp,
                                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                                                modifier = Modifier
                                                    .align(Alignment.Center)
                                                    .padding(12.dp)
                                            )
                                        } else {
                                            val anchorLat = anchorLatLon.first
                                            val anchorLon = anchorLatLon.second
                                            val localReferencePoints = remember(uiState.recordedTrips, anchorLat, anchorLon) {
                                                uiState.recordedTrips.asSequence()
                                                    .take(8)
                                                    .flatMap { it.trackPoints.asSequence().filterIndexed { idx, _ -> idx % 3 == 0 } }
                                                    .filter {
                                                        com.zyfzsi.ninebotdash.custom.TripGeoMath
                                                            .isValidCoordinate(it.latitude, it.longitude)
                                                    }
                                                    .take(600)
                                                    .map { it.latitude to it.longitude }
                                                    .toList()
                                            }
                                            Canvas(
                                                modifier = Modifier
                                                    .fillMaxSize()
                                                    .pointerInput(anchorLat, anchorLon, radiusMeters) {
                                                        detectTapGestures { tap ->
                                                            val minDim = minOf(size.width, size.height).toDouble().coerceAtLeast(1.0)
                                                            val metersPerPixel = maxOf(radiusMeters.toDouble() * 2.6, 400.0) / minDim
                                                            val dxMeters = (tap.x - size.width / 2f) * metersPerPixel
                                                            val dyMeters = -(tap.y - size.height / 2f) * metersPerPixel
                                                            val dLat = dyMeters / 111_320.0
                                                            val cosLat = cos(Math.toRadians(anchorLat)).coerceAtLeast(0.1)
                                                            val dLon = dxMeters / (111_320.0 * cosLat)
                                                            latDraft = String.format(Locale.US, "%.6f", (anchorLat + dLat).coerceIn(-90.0, 90.0))
                                                            lonDraft = String.format(Locale.US, "%.6f", (anchorLon + dLon).coerceIn(-180.0, 180.0))
                                                            feedback = "已通过等比例本地网格点选中心位置"
                                                            feedbackIsError = false
                                                        }
                                                    }
                                            ) {
                                                val w = size.width
                                                val h = size.height
                                                val cx = w / 2f
                                                val cy = h / 2f
                                                val minDim = minOf(w, h).toDouble().coerceAtLeast(1.0)
                                                val metersPerPixel = maxOf(radiusMeters.toDouble() * 2.6, 400.0) / minDim
                                                val cosLat = cos(Math.toRadians(anchorLat)).coerceAtLeast(0.1)

                                                // Uniform scale grid lines
                                                for (i in 1..3) {
                                                    drawLine(gridColor, Offset(w * i / 4f, 0f), Offset(w * i / 4f, h), strokeWidth = 1f)
                                                    drawLine(gridColor, Offset(0f, h * i / 4f), Offset(w, h * i / 4f), strokeWidth = 1f)
                                                }
                                                // Draw nearby local trip points in identical metersPerPixel projection (offline geographic ref)
                                                for ((pLat, pLon) in localReferencePoints) {
                                                    val dxM = (pLon - anchorLon) * 111_320.0 * cosLat
                                                    val dyM = (pLat - anchorLat) * 111_320.0
                                                    val px = (cx + dxM / metersPerPixel).toFloat()
                                                    val py = (cy - dyM / metersPerPixel).toFloat()
                                                    if (px in 0f..w && py in 0f..h) {
                                                        drawCircle(color = trackRefColor, radius = 2.2f, center = Offset(px, py))
                                                    }
                                                }
                                                // Circle radius drawn using the EXACT same metersPerPixel as tap conversion
                                                val rPx = (radiusMeters.toDouble() / metersPerPixel).toFloat()
                                                val center = Offset(cx, cy)
                                                drawCircle(color = circleColor.copy(alpha = 0.18f), radius = rPx, center = center)
                                                drawCircle(color = circleColor, radius = rPx, center = center, style = Stroke(width = 2.5f))
                                                drawCircle(color = circleColor, radius = 5f, center = center)
                                            }
                                            Text(
                                                text = "本地等比例离线参照（点击微调中心 · 半径 ${radiusMeters.roundToInt()}m · 不联网上传）",
                                                fontSize = 10.sp,
                                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                                                modifier = Modifier
                                                    .align(Alignment.BottomStart)
                                                    .padding(6.dp)
                                            )
                                        }
                                    }
                                }

                                Slider(
                                    value = radiusMeters,
                                    onValueChange = { radiusMeters = it },
                                    valueRange = PrivacyZone.MIN_RADIUS_METERS.toFloat()..PrivacyZone.MAX_RADIUS_METERS.toFloat()
                                )

                                Row(
                                    modifier = Modifier.fillMaxWidth(),
                                    horizontalArrangement = Arrangement.spacedBy(8.dp)
                                ) {
                                    if (editingZoneId != null) {
                                        OutlinedButton(
                                            onClick = {
                                                editingZoneId = null
                                                nameDraft = ""
                                                latDraft = ""
                                                lonDraft = ""
                                                radiusMeters = PrivacyZone.DEFAULT_RADIUS_METERS.toFloat()
                                            },
                                            modifier = Modifier.weight(1f),
                                            shape = RoundedCornerShape(12.dp)
                                        ) {
                                            Text("取消编辑")
                                        }
                                    }
                                    Button(
                                        enabled = storageState.isHealthy,
                                        onClick = {
                                            val lat = latDraft.trim().toDoubleOrNull()
                                            val lon = lonDraft.trim().toDoubleOrNull()
                                            if (nameDraft.trim().isEmpty()) {
                                                feedback = "请输入隐私区域名称"
                                                feedbackIsError = true
                                                return@Button
                                            }
                                            if (lat == null || lon == null) {
                                                feedback = "请输入有效的经纬度数值"
                                                feedbackIsError = true
                                                return@Button
                                            }
                                            val nowSec = System.currentTimeMillis() / 1000.0
                                            val existing = editingZoneId?.let { id -> zones.firstOrNull { it.id == id } }
                                            val zone = if (existing != null) {
                                                existing.copy(
                                                    name = nameDraft.trim(),
                                                    centerLatitude = lat,
                                                    centerLongitude = lon,
                                                    radiusMeters = radiusMeters.toDouble(),
                                                    updatedAt = nowSec
                                                )
                                            } else {
                                                PrivacyZone(
                                                    name = nameDraft.trim(),
                                                    centerLatitude = lat,
                                                    centerLongitude = lon,
                                                    radiusMeters = radiusMeters.toDouble(),
                                                    isEnabled = true,
                                                    createdAt = nowSec,
                                                    updatedAt = nowSec
                                                )
                                            }
                                            customStore.upsertPrivacyZone(zone) { result ->
                                                result.onSuccess {
                                                    editingZoneId = null
                                                    nameDraft = ""
                                                    latDraft = ""
                                                    lonDraft = ""
                                                    feedback = "已保存隐私区域「${it.sanitizedName}」"
                                                    feedbackIsError = false
                                                }.onFailure { err ->
                                                    feedback = err.localizedMessage ?: "保存隐私区域失败"
                                                    feedbackIsError = true
                                                }
                                            }
                                        },
                                        modifier = Modifier.weight(1.4f),
                                        shape = RoundedCornerShape(12.dp)
                                    ) {
                                        Text(if (editingZoneId != null) "保存修改" else "添加隐私区域", fontWeight = FontWeight.SemiBold)
                                    }
                                }

                                feedback?.let { msg ->
                                    Text(
                                        text = msg,
                                        fontSize = 12.sp,
                                        color = if (feedbackIsError) MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.primary
                                    )
                                }
                            }
                        }
                    }

                    if (zones.isEmpty()) {
                        item(key = "empty_zones") {
                            Card(
                                modifier = Modifier.fillMaxWidth(),
                                shape = RoundedCornerShape(16.dp),
                                colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surface)
                            ) {
                                Text(
                                    text = "暂未添加自定义隐私区域。可添加家、公司等常用地点，分享与导出时将自动剔除圈内轨迹点。",
                                    fontSize = 12.5.sp,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                    modifier = Modifier.padding(20.dp)
                                )
                            }
                        }
                    } else {
                        items(zones, key = { it.id }) { zone ->
                            Card(
                                modifier = Modifier.fillMaxWidth(),
                                shape = RoundedCornerShape(14.dp),
                                colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surface)
                            ) {
                                Row(
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .padding(horizontal = 14.dp, vertical = 12.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(8.dp)
                                ) {
                                    Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                                        Text(zone.sanitizedName, fontWeight = FontWeight.SemiBold, fontSize = 14.5.sp)
                                        Text(
                                            text = String.format(
                                                Locale.US,
                                                "半径 %.0f m · %.5f, %.5f",
                                                zone.sanitizedRadiusMeters,
                                                zone.centerLatitude,
                                                zone.centerLongitude
                                            ),
                                            fontSize = 11.5.sp,
                                            fontFamily = FontFamily.Monospace,
                                            color = MaterialTheme.colorScheme.onSurfaceVariant
                                        )
                                    }
                                    Switch(
                                        checked = zone.isEnabled,
                                        enabled = storageState.isHealthy,
                                        onCheckedChange = { enabled ->
                                            customStore.setPrivacyZoneEnabled(zone.id, enabled)
                                        }
                                    )
                                    IconButton(
                                        enabled = storageState.isHealthy,
                                        onClick = {
                                            editingZoneId = zone.id
                                            nameDraft = zone.sanitizedName
                                            latDraft = String.format(Locale.US, "%.6f", zone.centerLatitude)
                                            lonDraft = String.format(Locale.US, "%.6f", zone.centerLongitude)
                                            radiusMeters = zone.sanitizedRadiusMeters.toFloat()
                                            feedback = "正在编辑「${zone.sanitizedName}」"
                                            feedbackIsError = false
                                        }
                                    ) {
                                        Icon(
                                            Icons.Default.Edit,
                                            contentDescription = "编辑隐私区域",
                                            tint = MaterialTheme.colorScheme.primary
                                        )
                                    }
                                    IconButton(
                                        enabled = storageState.isHealthy,
                                        onClick = {
                                            if (editingZoneId == zone.id) editingZoneId = null
                                            customStore.deletePrivacyZone(zone.id)
                                        }
                                    ) {
                                        Icon(
                                            Icons.Default.DeleteOutline,
                                            contentDescription = "删除隐私区域",
                                            tint = MaterialTheme.colorScheme.error
                                        )
                                    }
                                }
                            }
                        }
                    }

                    item(key = "bottom_pad") {
                        Spacer(Modifier.height(16.dp))
                    }
                }
            }
        }
    }
}
