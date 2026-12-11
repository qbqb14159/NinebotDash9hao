// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.ui.custom

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.BatteryChargingFull
import androidx.compose.material.icons.filled.Tune
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.zyfzsi.ninebotdash.core.bms.BMSTelemetry
import com.zyfzsi.ninebotdash.custom.CustomFeatureUiState
import com.zyfzsi.ninebotdash.custom.CustomRideSessionHub
import com.zyfzsi.ninebotdash.service.DashboardUiState
import java.util.Locale
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.roundToInt

/**
 * 功能 #5：彦阳 YYBMS 专属深度健康页（严格只读）
 * - 顶部大字实时压差 + 核心电参 6 宫格
 * - 逐串电芯电压柱状图（红/蓝高亮最高串与最低串 + 均值虚线）
 * - 本趟极值统计卡片（最高压差、最高电芯/MOS 温、峰值输出/回充功率、峰值充/放电电流）
 * - 保护与均衡状态明细 + 各路温感与设备信息
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun YYBMSHealthDetailScreen(
    state: DashboardUiState,
    customState: CustomFeatureUiState,
    onBack: () -> Unit,
    onOpenBatterySettings: () -> Unit
) {
    val bms = state.bmsTelemetry
    val isConnected = state.bmsState.isConnected
    val extremes = remember(bms, isConnected) {
        CustomRideSessionHub.shared.currentSessionBMSExtremes()
    }

    val validCells = remember(bms.cellVoltagesVolts) {
        bms.cellVoltagesVolts.mapIndexedNotNull { idx, v ->
            if (v.isFinite() && v > 0.5 && v < 5.5) (idx + 1) to v else null
        }
    }

    val liveDeltaMv: Int? = remember(bms.deltaCellMillivolts, validCells) {
        bms.deltaCellMillivolts?.takeIf { it >= 0 } ?: run {
            val lo = validCells.minOfOrNull { it.second }
            val hi = validCells.maxOfOrNull { it.second }
            if (lo != null && hi != null) max(0, ((hi - lo) * 1000.0).roundToInt()) else null
        }
    }

    val deltaTint = when {
        liveDeltaMv == null -> MaterialTheme.colorScheme.onSurfaceVariant
        liveDeltaMv >= customState.safetyCellDeltaThresholdMv -> Color(0xFFFF3B30)
        liveDeltaMv >= (customState.safetyCellDeltaThresholdMv * 0.7).roundToInt() -> Color(0xFFFF9500)
        else -> Color(0xFF34C759)
    }

    Scaffold(
        containerColor = MaterialTheme.colorScheme.background,
        topBar = {
            TopAppBar(
                title = { Text("彦阳 YYBMS 健康", fontWeight = FontWeight.Bold, fontSize = 18.sp) },
                navigationIcon = {
                    IconButton(onClick = onBack) {
                        Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "返回")
                    }
                },
                actions = {
                    IconButton(onClick = onOpenBatterySettings) {
                        Icon(Icons.Default.Tune, contentDescription = "电池与 BMS 设置")
                    }
                },
                colors = TopAppBarDefaults.topAppBarColors(
                    containerColor = MaterialTheme.colorScheme.background
                )
            )
        }
    ) { innerPadding ->
        Column(
            modifier = Modifier
                .fillMaxSize()
                .padding(innerPadding)
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 16.dp, vertical = 10.dp),
            verticalArrangement = Arrangement.spacedBy(14.dp)
        ) {
            // 1. 顶部实时压差 Hero + 核心电参总览
            HealthSectionCard {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Box(
                        modifier = Modifier
                            .size(8.dp)
                            .clip(CircleShape)
                            .background(if (isConnected) Color(0xFF34C759) else Color.Gray)
                    )
                    Spacer(Modifier.width(6.dp))
                    Text(
                        text = state.bmsState.statusText,
                        fontSize = 12.sp,
                        fontWeight = FontWeight.SemiBold,
                        color = if (isConnected) MaterialTheme.colorScheme.onSurface else MaterialTheme.colorScheme.onSurfaceVariant,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.weight(1f)
                    )
                    Surface(
                        shape = RoundedCornerShape(999.dp),
                        color = MaterialTheme.colorScheme.primary.copy(alpha = 0.14f)
                    ) {
                        Text(
                            text = "只读监测",
                            fontSize = 11.sp,
                            fontWeight = FontWeight.SemiBold,
                            color = MaterialTheme.colorScheme.primary,
                            modifier = Modifier.padding(horizontal = 8.dp, vertical = 3.dp)
                        )
                    }
                }

                Spacer(Modifier.height(12.dp))

                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.Bottom
                ) {
                    Column(modifier = Modifier.weight(1f)) {
                        Text(
                            text = "实时单体压差",
                            fontSize = 12.sp,
                            color = MaterialTheme.colorScheme.onSurfaceVariant
                        )
                        Row(verticalAlignment = Alignment.Bottom) {
                            Text(
                                text = liveDeltaMv?.toString() ?: "--",
                                fontSize = 44.sp,
                                fontWeight = FontWeight.Bold,
                                fontFamily = FontFamily.Monospace,
                                color = deltaTint
                            )
                            Spacer(Modifier.width(4.dp))
                            Text(
                                text = "mV",
                                fontSize = 16.sp,
                                fontWeight = FontWeight.SemiBold,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                                modifier = Modifier.padding(bottom = 8.dp)
                            )
                        }
                    }
                    Column(horizontalAlignment = Alignment.End) {
                        Text(
                            text = "告警阈值 ${customState.safetyCellDeltaThresholdMv} mV",
                            fontSize = 11.sp,
                            fontFamily = FontFamily.Monospace,
                            color = MaterialTheme.colorScheme.onSurfaceVariant
                        )
                        val soc = bms.socPercent
                        Text(
                            text = if (soc != null) "SOC $soc%" else "SOC --",
                            fontSize = 18.sp,
                            fontWeight = FontWeight.Bold,
                            fontFamily = FontFamily.Monospace,
                            color = when {
                                soc == null -> MaterialTheme.colorScheme.onSurfaceVariant
                                soc <= 20 -> Color(0xFFFF9500)
                                else -> Color(0xFF34C759)
                            }
                        )
                        bms.cycleCount?.let { cycles ->
                            Text(
                                text = "循环 $cycles 次",
                                fontSize = 11.sp,
                                fontFamily = FontFamily.Monospace,
                                color = MaterialTheme.colorScheme.onSurfaceVariant
                            )
                        }
                    }
                }

                Spacer(Modifier.height(12.dp))
                HorizontalDivider(color = MaterialTheme.colorScheme.outline.copy(alpha = 0.35f))
                Spacer(Modifier.height(12.dp))

                val cellCountText = when {
                    validCells.isNotEmpty() -> "${validCells.size} S"
                    (bms.cellCount ?: 0) > 0 -> "${bms.cellCount} S"
                    else -> "--"
                }

                Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    CompactMetricBox(
                        title = "总电压",
                        value = bms.packVoltageVolts?.let { String.format(Locale.US, "%.2f V", it) } ?: "--",
                        modifier = Modifier.weight(1f)
                    )
                    CompactMetricBox(
                        title = "实时电流",
                        value = bms.currentAmps?.let { String.format(Locale.US, "%+.1f A", it) } ?: "--",
                        valueColor = currentColor(bms.currentAmps),
                        modifier = Modifier.weight(1f)
                    )
                    CompactMetricBox(
                        title = "实时功率",
                        value = bms.dischargePowerWatts?.let { "${it.roundToInt()} W" } ?: "--",
                        valueColor = powerColor(bms.dischargePowerWatts),
                        modifier = Modifier.weight(1f)
                    )
                }
                Spacer(Modifier.height(8.dp))
                Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    CompactMetricBox(
                        title = "剩余容量",
                        value = bms.remainingCapacityAh?.let { String.format(Locale.US, "%.1f Ah", it) } ?: "--",
                        modifier = Modifier.weight(1f)
                    )
                    CompactMetricBox(
                        title = "标称容量",
                        value = bms.designCapacityAh?.let { String.format(Locale.US, "%.1f Ah", it) } ?: "--",
                        modifier = Modifier.weight(1f)
                    )
                    CompactMetricBox(
                        title = "电芯串数",
                        value = cellCountText,
                        modifier = Modifier.weight(1f)
                    )
                }
            }

            // 2. 逐串电芯电压柱状图
            CellVoltageBarChartCard(
                cells = validCells,
                isConnected = isConnected
            )

            // 3. 本趟极值统计卡
            val liveMaxCellT = bms.temperaturesC.filter { it.isFinite() && it > -40.0 && it < 150.0 }.maxOrNull()
            val maxDelta = maxOptInt(extremes.maxCellDeltaMv, liveDeltaMv)
            val maxCellT = maxOptDouble(extremes.maxCellTempC, liveMaxCellT)
            val maxMosT = maxOptDouble(extremes.maxMosTempC, bms.mosfetTempC)
            val peakOutW = max(extremes.peakPowerWatts, bms.peakPowerWatts)
            val peakRegenW = max(extremes.peakRegenWatts, bms.peakRegenWatts)
            val peakDisA = max(
                extremes.peakDischargeCurrentA,
                bms.currentAmps?.let { if (it < 0) abs(it) else 0.0 } ?: 0.0
            )
            val peakChgA = max(
                extremes.peakChargeCurrentA,
                bms.currentAmps?.let { if (it > 0) it else 0.0 } ?: 0.0
            )

            HealthSectionCard {
                Text("本趟极值统计", fontWeight = FontWeight.SemiBold, fontSize = 15.sp)
                Spacer(Modifier.height(10.dp))
                Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    CompactMetricBox(
                        title = "最高压差",
                        value = maxDelta?.let { "$it mV" } ?: "--",
                        valueColor = if ((maxDelta ?: 0) >= customState.safetyCellDeltaThresholdMv) Color(0xFFFF3B30) else MaterialTheme.colorScheme.onSurface,
                        modifier = Modifier.weight(1f)
                    )
                    CompactMetricBox(
                        title = "最高电芯温",
                        value = maxCellT?.let { String.format(Locale.US, "%.1f °C", it) } ?: "--",
                        valueColor = if ((maxCellT ?: 0.0) >= customState.safetyCellTempThresholdC) Color(0xFFFF3B30) else MaterialTheme.colorScheme.onSurface,
                        modifier = Modifier.weight(1f)
                    )
                }
                Spacer(Modifier.height(8.dp))
                Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    CompactMetricBox(
                        title = "最高 MOS 温",
                        value = maxMosT?.let { String.format(Locale.US, "%.1f °C", it) } ?: "--",
                        valueColor = if ((maxMosT ?: 0.0) >= customState.safetyMosTempThresholdC) Color(0xFFFF3B30) else MaterialTheme.colorScheme.onSurface,
                        modifier = Modifier.weight(1f)
                    )
                    CompactMetricBox(
                        title = "峰值输出 / 回充",
                        value = "${peakOutW.roundToInt()}W / ${peakRegenW.roundToInt()}W",
                        modifier = Modifier.weight(1f)
                    )
                }
                Spacer(Modifier.height(8.dp))
                Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    CompactMetricBox(
                        title = "峰值放电电流",
                        value = String.format(Locale.US, "%.1f A", peakDisA),
                        valueColor = Color(0xFFFF9500),
                        modifier = Modifier.weight(1f)
                    )
                    CompactMetricBox(
                        title = "峰值回充/充电电流",
                        value = String.format(Locale.US, "%.1f A", peakChgA),
                        valueColor = Color(0xFF34C759),
                        modifier = Modifier.weight(1f)
                    )
                }
            }

            // 4. 保护与均衡状态明细（只读）
            HealthSectionCard {
                Text("保护与均衡状态（只读）", fontWeight = FontWeight.SemiBold, fontSize = 15.sp)
                Spacer(Modifier.height(8.dp))
                val hasFault = bms.faultCode != 0L || !bms.faultSummary.isNullOrBlank()
                StatusDetailRow(
                    label = "保护板告警位",
                    value = if (hasFault) {
                        bms.faultSummary?.takeIf { it.isNotBlank() } ?: "故障码 0x${bms.faultCode.toString(16).uppercase()}"
                    } else {
                        "正常（无保护触发）"
                    },
                    tint = if (hasFault) Color(0xFFFF3B30) else Color(0xFF34C759)
                )
                HorizontalDivider(color = MaterialTheme.colorScheme.outline.copy(alpha = 0.3f))
                StatusDetailRow(
                    label = "充电 MOS",
                    value = mosStateText(bms.chargeMosfetOn),
                    tint = mosStateColor(bms.chargeMosfetOn)
                )
                HorizontalDivider(color = MaterialTheme.colorScheme.outline.copy(alpha = 0.3f))
                StatusDetailRow(
                    label = "放电 MOS",
                    value = mosStateText(bms.dischargeMosfetOn),
                    tint = mosStateColor(bms.dischargeMosfetOn)
                )
                HorizontalDivider(color = MaterialTheme.colorScheme.outline.copy(alpha = 0.3f))
                StatusDetailRow(
                    label = "电芯均衡状态",
                    value = when (bms.balancingActive) {
                        true -> "均衡中"
                        false -> "未激活"
                        null -> "--"
                    },
                    tint = when (bms.balancingActive) {
                        true -> Color(0xFF0A84FF)
                        false -> MaterialTheme.colorScheme.onSurfaceVariant
                        null -> MaterialTheme.colorScheme.onSurfaceVariant
                    }
                )
            }

            // 5. 各路温感与设备信息
            HealthSectionCard {
                Text("各路温感与设备信息", fontWeight = FontWeight.SemiBold, fontSize = 15.sp)
                Spacer(Modifier.height(8.dp))
                val validTemps = bms.temperaturesC.filter { it.isFinite() && it > -40.0 && it < 150.0 }
                if (validTemps.isNotEmpty()) {
                    val tempsText = validTemps.mapIndexed { i, t ->
                        "T${i + 1}: ${String.format(Locale.US, "%.1f°C", t)}"
                    }.joinToString("  ·  ")
                    StatusDetailRow(label = "电芯温感", value = tempsText)
                    HorizontalDivider(color = MaterialTheme.colorScheme.outline.copy(alpha = 0.3f))
                }
                StatusDetailRow(
                    label = "MOS 管温度",
                    value = bms.mosfetTempC?.takeIf { it.isFinite() }?.let { String.format(Locale.US, "%.1f °C", it) } ?: "--"
                )
                HorizontalDivider(color = MaterialTheme.colorScheme.outline.copy(alpha = 0.3f))
                StatusDetailRow(
                    label = "BMS 协议",
                    value = bms.detectedProtocolLabel ?: "彦阳 YYBMS（已锁定）"
                )
                if (!bms.deviceModel.isNullOrBlank()) {
                    HorizontalDivider(color = MaterialTheme.colorScheme.outline.copy(alpha = 0.3f))
                    StatusDetailRow(label = "设备型号", value = bms.deviceModel ?: "--")
                }
                if (!bms.firmwareVersion.isNullOrBlank()) {
                    HorizontalDivider(color = MaterialTheme.colorScheme.outline.copy(alpha = 0.3f))
                    StatusDetailRow(label = "固件版本", value = bms.firmwareVersion ?: "--")
                }
            }

            Spacer(Modifier.height(10.dp))
        }
    }
}

@Composable
private fun CellVoltageBarChartCard(
    cells: List<Pair<Int, Double>>,
    isConnected: Boolean
) {
    val minItem = cells.minByOrNull { it.second }
    val maxItem = cells.maxByOrNull { it.second }
    val avgVolts = if (cells.isNotEmpty()) cells.sumOf { it.second } / cells.size else null

    HealthSectionCard {
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically
        ) {
            Text("逐串电芯电压", fontWeight = FontWeight.SemiBold, fontSize = 15.sp, modifier = Modifier.weight(1f))
            Text(
                text = if (cells.isEmpty()) "等待采样" else "${cells.size} 串 · 均值 ${String.format(Locale.US, "%.3fV", avgVolts ?: 0.0)}",
                fontSize = 12.sp,
                fontFamily = FontFamily.Monospace,
                color = MaterialTheme.colorScheme.onSurfaceVariant
            )
        }
        Spacer(Modifier.height(10.dp))

        if (cells.isEmpty()) {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(vertical = 24.dp),
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                Icon(
                    Icons.Default.BatteryChargingFull,
                    contentDescription = null,
                    tint = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.size(28.dp)
                )
                Text(
                    text = if (isConnected) "等待保护板回传逐串电芯电压…" else "连接彦阳 YYBMS 后将实时显示逐串电芯柱状图",
                    fontSize = 12.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    textAlign = TextAlign.Center
                )
            }
        } else {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(14.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                if (maxItem != null) {
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                        Box(Modifier.size(7.dp).clip(CircleShape).background(Color(0xFFFF3B30)))
                        Text(
                            text = String.format(Locale.US, "最高 #%d  %.3fV", maxItem.first, maxItem.second),
                            fontSize = 11.sp,
                            fontFamily = FontFamily.Monospace,
                            fontWeight = FontWeight.SemiBold,
                            color = Color(0xFFFF3B30)
                        )
                    }
                }
                if (minItem != null) {
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                        Box(Modifier.size(7.dp).clip(CircleShape).background(Color(0xFF0A84FF)))
                        Text(
                            text = String.format(Locale.US, "最低 #%d  %.3fV", minItem.first, minItem.second),
                            fontSize = 11.sp,
                            fontFamily = FontFamily.Monospace,
                            fontWeight = FontWeight.SemiBold,
                            color = Color(0xFF0A84FF)
                        )
                    }
                }
            }

            Spacer(Modifier.height(10.dp))

            val loV = minItem?.second ?: 3.0
            val hiV = maxItem?.second ?: 4.2
            val span = max(0.05, hiV - loV)
            val chartFloor = max(0.0, loV - span * 0.35)
            val chartCeil = hiV + span * 0.25
            val chartRange = max(0.02, chartCeil - chartFloor)
            val barMaxHeightDp = 112.dp
            val avgRatio = avgVolts?.let { ((it - chartFloor) / chartRange).coerceIn(0.0, 1.0).toFloat() }
            val dashColor = MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = 0.45f)

            Box(
                modifier = Modifier
                    .fillMaxWidth()
                    .height(162.dp)
                    .horizontalScroll(rememberScrollState())
            ) {
                // 平均电压虚线参考线
                if (avgRatio != null) {
                    Canvas(
                        modifier = Modifier
                            .matchParentSize()
                            .padding(top = 18.dp, bottom = 22.dp)
                    ) {
                        val y = size.height * (1f - avgRatio)
                        drawLine(
                            color = dashColor,
                            start = Offset(0f, y),
                            end = Offset(size.width, y),
                            strokeWidth = 2f,
                            pathEffect = PathEffect.dashPathEffect(floatArrayOf(10f, 8f), 0f)
                        )
                    }
                }

                Row(
                    modifier = Modifier
                        .fillMaxHeight()
                        .padding(horizontal = 4.dp),
                    verticalAlignment = Alignment.Bottom,
                    horizontalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    for ((index, volts) in cells) {
                        val isMax = index == maxItem?.first && (hiV - loV > 0.0005)
                        val isMin = index == minItem?.first && (hiV - loV > 0.0005)
                        val ratio = ((volts - chartFloor) / chartRange).coerceIn(0.08, 1.0).toFloat()
                        val barColor = when {
                            isMax -> Color(0xFFFF3B30)
                            isMin -> Color(0xFF0A84FF)
                            else -> Color(0xFF00B894)
                        }

                        Column(
                            modifier = Modifier.width(36.dp),
                            horizontalAlignment = Alignment.CenterHorizontally,
                            verticalArrangement = Arrangement.Bottom
                        ) {
                            Text(
                                text = String.format(Locale.US, "%.3f", volts),
                                fontSize = 9.sp,
                                fontFamily = FontFamily.Monospace,
                                fontWeight = if (isMax || isMin) FontWeight.Bold else FontWeight.Medium,
                                color = if (isMax || isMin) barColor else MaterialTheme.colorScheme.onSurfaceVariant,
                                maxLines = 1
                            )
                            Spacer(Modifier.height(4.dp))
                            Box(
                                modifier = Modifier
                                    .width(22.dp)
                                    .height((barMaxHeightDp.value * ratio).coerceAtLeast(12f).dp)
                                    .clip(RoundedCornerShape(topStart = 5.dp, topEnd = 5.dp, bottomStart = 3.dp, bottomEnd = 3.dp))
                                    .background(
                                        Brush.verticalGradient(
                                            colors = listOf(barColor, barColor.copy(alpha = 0.65f))
                                        )
                                    )
                            )
                            Spacer(Modifier.height(4.dp))
                            Text(
                                text = "#$index",
                                fontSize = 10.sp,
                                fontFamily = FontFamily.Monospace,
                                fontWeight = if (isMax || isMin) FontWeight.Bold else FontWeight.Normal,
                                color = if (isMax || isMin) barColor else MaterialTheme.colorScheme.onSurfaceVariant
                            )
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun HealthSectionCard(content: @Composable () -> Unit) {
    Card(
        modifier = Modifier.fillMaxWidth(),
        shape = RoundedCornerShape(16.dp),
        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surface)
    ) {
        Column(modifier = Modifier.padding(14.dp)) {
            content()
        }
    }
}

@Composable
private fun CompactMetricBox(
    title: String,
    value: String,
    modifier: Modifier = Modifier,
    valueColor: Color = MaterialTheme.colorScheme.onSurface
) {
    Surface(
        modifier = modifier,
        shape = RoundedCornerShape(12.dp),
        color = MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.45f)
    ) {
        Column(
            modifier = Modifier.padding(horizontal = 10.dp, vertical = 9.dp),
            verticalArrangement = Arrangement.spacedBy(2.dp)
        ) {
            Text(
                text = title,
                fontSize = 11.sp,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis
            )
            Text(
                text = value,
                fontSize = 14.sp,
                fontWeight = FontWeight.Bold,
                fontFamily = FontFamily.Monospace,
                color = valueColor,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis
            )
        }
    }
}

@Composable
private fun StatusDetailRow(
    label: String,
    value: String,
    tint: Color = MaterialTheme.colorScheme.onSurface
) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .padding(vertical = 9.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Text(
            text = label,
            fontSize = 13.sp,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            modifier = Modifier.weight(1f)
        )
        Text(
            text = value,
            fontSize = 13.sp,
            fontWeight = FontWeight.SemiBold,
            color = tint,
            textAlign = TextAlign.End
        )
    }
}

@Composable
private fun currentColor(amps: Double?): Color = when {
    amps == null || !amps.isFinite() -> MaterialTheme.colorScheme.onSurface
    amps < -1.0 -> Color(0xFFFF9500)
    amps > 1.0 -> Color(0xFF34C759)
    else -> MaterialTheme.colorScheme.onSurface
}

@Composable
private fun powerColor(watts: Double?): Color = when {
    watts == null || !watts.isFinite() -> MaterialTheme.colorScheme.onSurface
    watts > 20.0 -> Color(0xFFFF9500)
    watts < -20.0 -> Color(0xFF34C759)
    else -> MaterialTheme.colorScheme.onSurface
}

private fun mosStateText(on: Boolean?): String = when (on) {
    true -> "开启"
    false -> "关闭"
    null -> "--"
}

@Composable
private fun mosStateColor(on: Boolean?): Color = when (on) {
    true -> Color(0xFF34C759)
    false -> Color(0xFFFF3B30)
    null -> MaterialTheme.colorScheme.onSurfaceVariant
}

private fun maxOptInt(a: Int?, b: Int?): Int? = when {
    a != null && b != null -> max(a, b)
    a != null -> a
    else -> b
}

private fun maxOptDouble(a: Double?, b: Double?): Double? = when {
    a != null && b != null -> max(a, b)
    a != null -> a
    else -> b
}
