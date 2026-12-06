package com.ninebotfighterhud.app.ui

import android.content.Intent
import android.net.Uri
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.HelpOutline
import androidx.compose.material.icons.automirrored.rounded.KeyboardArrowRight
import androidx.compose.material.icons.automirrored.rounded.OpenInNew
import androidx.compose.material.icons.rounded.Bluetooth
import androidx.compose.material.icons.rounded.MedicalServices
import androidx.compose.material.icons.rounded.Update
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
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SegmentedButton
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.material3.SingleChoiceSegmentedButtonRow
import androidx.compose.material3.Slider
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import com.ninebotfighterhud.app.BuildConfig
import com.ninebotfighterhud.app.core.diagnostics.AppUpdateChecker
import com.ninebotfighterhud.app.core.models.AccelerationUnit
import com.ninebotfighterhud.app.core.models.AppColorSchemePreference
import com.ninebotfighterhud.app.core.models.BumpFilterLevel
import com.ninebotfighterhud.app.core.models.DashboardScreenSize
import com.ninebotfighterhud.app.core.models.GPSLagPreset
import com.ninebotfighterhud.app.core.models.HUDSafeAreaMode
import com.ninebotfighterhud.app.core.models.MaxSpeedScale
import com.ninebotfighterhud.app.services.AppCoordinator
import com.ninebotfighterhud.app.services.ValidatedNetworkRouter
import com.ninebotfighterhud.app.services.NetworkInterfaceDiscovery
import java.util.Locale
import kotlin.math.roundToInt

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun SettingsScreen(
    coordinator: AppCoordinator,
    onOpenVehicleBLE: () -> Unit,
    onOpenDiagnostics: () -> Unit,
    onOpenUserGuide: () -> Unit
) {
    val ui by coordinator.uiState.collectAsState()
    val vBle by coordinator.vehicleBLEManager.state.collectAsState()
    val s = ui.settings
    val context = LocalContext.current
    var cachedWifiIP by remember { mutableStateOf<String?>(null) }
    var sliderFps by remember(s.effectiveFPS) { mutableFloatStateOf(s.effectiveFPS.toFloat()) }

    LaunchedEffect(ui.castTelemetry.localWiFiIP) {
        cachedWifiIP = ui.castTelemetry.localWiFiIP ?: withContext(Dispatchers.IO) {
            NetworkInterfaceDiscovery.wifiIPv4Address(context)
        }
    }

    Scaffold(
        topBar = { TopAppBar(title = { Text("设置", fontWeight = FontWeight.Bold) }) }
    ) { innerPadding ->
        LazyColumn(
            modifier = Modifier
                .fillMaxSize()
                .padding(innerPadding),
            contentPadding = PaddingValues(horizontal = 16.dp, vertical = 12.dp),
            verticalArrangement = Arrangement.spacedBy(14.dp)
        ) {
            // 1. 外观与诊断
            item("appearance_diag") {
                SectionCard("外观与诊断") {
                    Text("外观模式（Material You 动态取色）", style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    SingleChoiceSegmentedButtonRow(modifier = Modifier.fillMaxWidth()) {
                        AppColorSchemePreference.entries.forEachIndexed { idx, pref ->
                            SegmentedButton(
                                selected = s.appColorScheme == pref,
                                onClick = { coordinator.updateSettings { it.copy(appColorScheme = pref) } },
                                shape = SegmentedButtonDefaults.itemShape(idx, AppColorSchemePreference.entries.size)
                            ) { Text(pref.title) }
                        }
                    }
                    HorizontalDivider()
                    ListItem(
                        modifier = Modifier.clickable(onClick = onOpenDiagnostics),
                        colors = ListItemDefaults.colors(containerColor = Color.Transparent),
                        leadingContent = { Icon(Icons.Rounded.MedicalServices, null, tint = if (ui.diagnosticAlertCount > 0) MaterialTheme.colorScheme.error else Color(0xFF16A34A)) },
                        headlineContent = { Text("诊断日志与一键排障", fontWeight = FontWeight.SemiBold) },
                        supportingContent = { Text("自动体检根因、YYBMS HEX 与报告导出（${ui.diagnosticEntryCount} 条）") },
                        trailingContent = { Icon(Icons.AutoMirrored.Rounded.KeyboardArrowRight, null) }
                    )
                    HorizontalDivider()
                    ListItem(
                        modifier = Modifier.clickable(onClick = onOpenUserGuide),
                        colors = ListItemDefaults.colors(containerColor = Color.Transparent),
                        leadingContent = { Icon(Icons.AutoMirrored.Rounded.HelpOutline, null, tint = MaterialTheme.colorScheme.primary) },
                        headlineContent = { Text("使用指南与常见问题", fontWeight = FontWeight.SemiBold) },
                        supportingContent = { Text("车辆蓝牙联动、车速校准、高德 Key 避坑与 5012 冲突") },
                        trailingContent = { Icon(Icons.AutoMirrored.Rounded.KeyboardArrowRight, null) }
                    )
                }
            }

            // 2. 九号仪表无线投屏
            item("cast_settings") {
                SectionCard("九号仪表无线投屏") {
                    ListItem(
                        modifier = Modifier.clickable(onClick = onOpenVehicleBLE),
                        colors = ListItemDefaults.colors(containerColor = Color.Transparent),
                        leadingContent = { Icon(Icons.Rounded.Bluetooth, null, tint = if (vBle.connectionState.isAuthenticated) Color(0xFF16A34A) else MaterialTheme.colorScheme.primary) },
                        headlineContent = { Text("免九号出行开屏（车辆蓝牙）", fontWeight = FontWeight.SemiBold) },
                        supportingContent = { Text("V2 认证 · 0x23:0x71 唤醒 · 霍尔车速 3 位倍率校准") },
                        trailingContent = {
                            Row(verticalAlignment = Alignment.CenterVertically) {
                                Text(
                                    when {
                                        vBle.connectionState.isAuthenticated -> "已认证"
                                        vBle.credentials?.isConfigured == true -> "已配置"
                                        else -> "未配置"
                                    },
                                    style = MaterialTheme.typography.labelMedium,
                                    color = MaterialTheme.colorScheme.primary
                                )
                                Icon(Icons.AutoMirrored.Rounded.KeyboardArrowRight, null)
                            }
                        }
                    )
                    HorizontalDivider()
                    Text("仪表尺寸协议 · ${s.screenSize.protocolSubtitle}", style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    SingleChoiceSegmentedButtonRow(modifier = Modifier.fillMaxWidth()) {
                        DashboardScreenSize.entries.forEachIndexed { idx, sz ->
                            SegmentedButton(
                                selected = s.screenSize == sz,
                                onClick = { coordinator.updateSettings { it.copy(screenSize = sz) } },
                                shape = SegmentedButtonDefaults.itemShape(idx, DashboardScreenSize.entries.size)
                            ) { Text(sz.segmentedTitle) }
                        }
                    }

                    var draftTargetIP by remember(s.targetIP) { mutableStateOf(s.targetIP) }
                    var ipError by remember { mutableStateOf<String?>(null) }
                    val applyDraftIP = {
                        val trimmed = draftTargetIP.trim()
                        val parts = trimmed.split(".")
                        val valid = parts.size == 4 && parts.all { p ->
                            val n = p.toIntOrNull()
                            n != null && n in 0..255 && (n.toString() == p || p == "0")
                        }
                        if (valid) {
                            ipError = null
                            coordinator.updateSettings { it.copy(targetIP = trimmed) }
                        } else {
                            ipError = "请输入有效 IPv4 地址（例如 192.168.1.1）"
                        }
                    }
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp)
                    ) {
                        OutlinedTextField(
                            value = draftTargetIP,
                            onValueChange = { draftTargetIP = it; ipError = null },
                            label = { Text("仪表 IP 地址") },
                            isError = ipError != null,
                            supportingText = ipError?.let { err -> { Text(err) } },
                            singleLine = true,
                            shape = RoundedCornerShape(16.dp),
                            modifier = Modifier.weight(1f)
                        )
                        if (draftTargetIP.trim() != s.targetIP) {
                            FilledTonalButton(onClick = applyDraftIP) {
                                Text("应用")
                            }
                        }
                    }

                    val wifiIP = cachedWifiIP
                    if (wifiIP != null) {
                        val gw = NetworkInterfaceDiscovery.inferredGatewayIP(wifiIP)
                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.SpaceBetween
                        ) {
                            Text("当前 Wi-Fi：$wifiIP", style = MaterialTheme.typography.bodySmall, fontFamily = FontFamily.Monospace)
                            if (gw != null) {
                                FilledTonalButton(onClick = {
                                    draftTargetIP = gw
                                    ipError = null
                                    coordinator.updateSettings { it.copy(targetIP = gw) }
                                }) {
                                    Text("用 $gw")
                                }
                            }
                        }
                    }

                    val p2pState by coordinator.p2pManager.state.collectAsState()
                    val batteryUnrestricted = remember(context) { ValidatedNetworkRouter.isIgnoringBatteryOptimizations(context) }
                    HorizontalDivider()
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.SpaceBetween
                    ) {
                        Column(modifier = Modifier.weight(1f)) {
                            Text("Wi-Fi Direct 免切热点直连", style = MaterialTheme.typography.bodyMedium)
                            Text(p2pState.statusText, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                        FilledTonalButton(onClick = {
                            if (p2pState.isDiscovering || p2pState.isConnected) {
                                coordinator.p2pManager.stop()
                            } else {
                                coordinator.p2pManager.startDiscovery()
                            }
                        }) {
                            Text(if (p2pState.isDiscovering || p2pState.isConnected) "断开 P2P" else "扫描直连")
                        }
                    }
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp)
                    ) {
                        FilledTonalButton(
                            onClick = { ValidatedNetworkRouter.openBatteryOptimizationSettings(context) },
                            modifier = Modifier.weight(1f)
                        ) {
                            Text(if (batteryUnrestricted) "省电策略：已无限制" else "开启无限制省电")
                        }
                        if (ValidatedNetworkRouter.isXiaomiOrHyperOS()) {
                            FilledTonalButton(
                                onClick = { ValidatedNetworkRouter.openXiaomiAutoStartSettings(context) },
                                modifier = Modifier.weight(1f)
                            ) {
                                Text("澎湃 OS 自启动")
                            }
                        }
                    }

                    val displayedFps = ((sliderFps / 5f).roundToInt() * 5).coerceIn(5, s.screenSize.maxFPS)
                    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween, verticalAlignment = Alignment.CenterVertically) {
                        Text("推流帧率", style = MaterialTheme.typography.bodyMedium)
                        Text(
                            "$displayedFps FPS${if (displayedFps == s.screenSize.recommendedFPS) "（推荐）" else ""}",
                            fontFamily = FontFamily.Monospace,
                            color = MaterialTheme.colorScheme.primary
                        )
                    }
                    Slider(
                        value = sliderFps.coerceIn(5f, s.screenSize.maxFPS.toFloat()),
                        onValueChange = { v ->
                            sliderFps = ((v / 5f).roundToInt() * 5).coerceIn(5, s.screenSize.maxFPS).toFloat()
                        },
                        onValueChangeFinished = {
                            val snapped = ((sliderFps / 5f).roundToInt() * 5).coerceIn(5, s.screenSize.maxFPS)
                            if (snapped != s.effectiveFPS) {
                                coordinator.updateSettings { it.copy(targetFPS = snapped) }
                            }
                        },
                        valueRange = 5f..s.screenSize.maxFPS.toFloat(),
                        steps = ((s.screenSize.maxFPS - 5) / 5) - 1
                    )
                    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                        s.screenSize.fpsPresets.forEach { preset ->
                            val selected = s.effectiveFPS == preset
                            if (selected) {
                                FilledTonalButton(
                                    onClick = { coordinator.updateSettings { it.copy(targetFPS = preset) } },
                                    modifier = Modifier.weight(1f),
                                    contentPadding = PaddingValues(horizontal = 4.dp, vertical = 6.dp)
                                ) { Text("$preset", fontFamily = FontFamily.Monospace) }
                            } else {
                                OutlinedButton(
                                    onClick = { coordinator.updateSettings { it.copy(targetFPS = preset) } },
                                    modifier = Modifier.weight(1f),
                                    contentPadding = PaddingValues(horizontal = 4.dp, vertical = 6.dp)
                                ) { Text("$preset", fontFamily = FontFamily.Monospace) }
                            }
                        }
                    }

                    SwitchSettingRow("等红灯低帧排空（清车机缓冲防发糊）", s.idleLowFPSDrainEnabled) { checked ->
                        coordinator.updateSettings { it.copy(idleLowFPSDrainEnabled = checked) }
                    }
                    SwitchSettingRow("锁屏前台保活（熄屏放兜里不断流）", s.lockScreenKeepAlive) { checked ->
                        coordinator.updateSettings { it.copy(lockScreenKeepAlive = checked) }
                    }
                    val weatherDesc = if (ui.weatherState.liveWeather.isEmpty()) "复用高德 Key · 雨天顶部 12 秒渐隐横幅"
                    else "当前实况：${ui.weatherState.liveWeather}${ui.weatherState.temperatureC?.let { String.format(Locale.US, " %.0f°C", it) }.orEmpty()}"
                    SwitchSettingRow("高德天气与下雨提醒横幅", s.weatherAlertEnabled, weatherDesc) { checked ->
                        coordinator.updateSettings { it.copy(weatherAlertEnabled = checked) }
                    }
                }
            }

            // 3. 表盘刻度与速度融合
            item("gauge_fusion") {
                SectionCard("表盘刻度与速度融合") {
                    Text("最高表底刻度", style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    SingleChoiceSegmentedButtonRow(modifier = Modifier.fillMaxWidth()) {
                        MaxSpeedScale.entries.forEachIndexed { idx, sc ->
                            SegmentedButton(
                                selected = s.maxSpeedScale == sc,
                                onClick = { coordinator.updateSettings { it.copy(maxSpeedScale = sc) } },
                                shape = SegmentedButtonDefaults.itemShape(idx, MaxSpeedScale.entries.size)
                            ) { Text("${sc.kmh}") }
                        }
                    }

                    Text("加速度显示单位", style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    SingleChoiceSegmentedButtonRow(modifier = Modifier.fillMaxWidth()) {
                        AccelerationUnit.entries.forEachIndexed { idx, u ->
                            SegmentedButton(
                                selected = s.accelerationUnit == u,
                                onClick = { coordinator.updateSettings { it.copy(accelerationUnit = u) } },
                                shape = SegmentedButtonDefaults.itemShape(idx, AccelerationUnit.entries.size)
                            ) { Text(u.title) }
                        }
                    }

                    Text("安全避让模式", style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    SingleChoiceSegmentedButtonRow(modifier = Modifier.fillMaxWidth()) {
                        HUDSafeAreaMode.entries.forEachIndexed { idx, m ->
                            SegmentedButton(
                                selected = s.safeAreaMode == m,
                                onClick = { coordinator.updateSettings { it.copy(safeAreaMode = m) } },
                                shape = SegmentedButtonDefaults.itemShape(idx, HUDSafeAreaMode.entries.size)
                            ) { Text(m.shortTitle) }
                        }
                    }

                    Text("GPS 起步延迟补偿（Smith Predictor）", style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    SingleChoiceSegmentedButtonRow(modifier = Modifier.fillMaxWidth()) {
                        GPSLagPreset.entries.forEachIndexed { idx, p ->
                            SegmentedButton(
                                selected = s.gpsLagPreset == p,
                                onClick = { coordinator.updateSettings { it.copy(gpsLagPreset = p) } },
                                shape = SegmentedButtonDefaults.itemShape(idx, GPSLagPreset.entries.size)
                            ) { Text(p.title) }
                        }
                    }

                    Text("颠簸路面抗抖动", style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    SingleChoiceSegmentedButtonRow(modifier = Modifier.fillMaxWidth()) {
                        BumpFilterLevel.entries.forEachIndexed { idx, b ->
                            SegmentedButton(
                                selected = s.bumpFilterLevel == b,
                                onClick = { coordinator.updateSettings { it.copy(bumpFilterLevel = b) } },
                                shape = SegmentedButtonDefaults.itemShape(idx, BumpFilterLevel.entries.size)
                            ) { Text(b.title) }
                        }
                    }
                }
            }

            // 3.5 氮气加速特效（N₂O）
            item("nitro_boost") {
                SectionCard("氮气加速特效（N₂O）") {
                    SwitchSettingRow(
                        title = "开启氮气加速特效",
                        checked = s.nitroConfig.enabled,
                        subtitle = "支持三阶段全屏特效（左右爆闪 -> 曲速穿梭 -> 纯氮气）"
                    ) { checked ->
                        coordinator.updateSettings { it.copy(nitroConfig = it.nitroConfig.copy(enabled = checked)) }
                    }
                    if (s.nitroConfig.enabled) {
                        Text("触发方式", style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        SingleChoiceSegmentedButtonRow(modifier = Modifier.fillMaxWidth()) {
                            com.ninebotfighterhud.app.core.telemetry.NitroTriggerMode.entries.forEachIndexed { idx, m ->
                                SegmentedButton(
                                    selected = s.nitroConfig.mode == m,
                                    onClick = { coordinator.updateSettings { it.copy(nitroConfig = it.nitroConfig.copy(mode = m)) } },
                                    shape = SegmentedButtonDefaults.itemShape(idx, com.ninebotfighterhud.app.core.telemetry.NitroTriggerMode.entries.size)
                                ) { Text(m.shortTitle) }
                            }
                        }
                        Text(
                            s.nitroConfig.mode.title,
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant
                        )
                        if (s.nitroConfig.mode != com.ninebotfighterhud.app.core.telemetry.NitroTriggerMode.FACTORY_ONLY) {
                            Text("算法触发灵敏度", style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                            SingleChoiceSegmentedButtonRow(modifier = Modifier.fillMaxWidth()) {
                                com.ninebotfighterhud.app.core.telemetry.NitroSensitivity.entries.forEachIndexed { idx, sens ->
                                    SegmentedButton(
                                        selected = s.nitroConfig.sensitivity == sens,
                                        onClick = { coordinator.updateSettings { it.copy(nitroConfig = it.nitroConfig.copy(sensitivity = sens)) } },
                                        shape = SegmentedButtonDefaults.itemShape(idx, com.ninebotfighterhud.app.core.telemetry.NitroSensitivity.entries.size)
                                    ) { Text(sens.shortTitle) }
                                }
                            }
                            SwitchSettingRow(
                                title = "虚拟气罐冷却机制",
                                checked = s.nitroConfig.algorithmCooldownEnabled,
                                subtitle = "满罐约 12.8 秒，巡航慢充、动能回收快充"
                            ) { checked ->
                                coordinator.updateSettings { it.copy(nitroConfig = it.nitroConfig.copy(algorithmCooldownEnabled = checked)) }
                            }
                        }
                        Text("特效配色（8 选 1）", style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        val presets = com.ninebotfighterhud.app.core.telemetry.NitroColorPreset.entries
                        for (row in 0..1) {
                            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                                for (colIdx in 0..3) {
                                    val p = presets[row * 4 + colIdx]
                                    val sel = s.nitroConfig.colorPreset == p
                                    if (sel) {
                                        FilledTonalButton(
                                            onClick = { coordinator.updateSettings { it.copy(nitroConfig = it.nitroConfig.copy(colorPreset = p)) } },
                                            modifier = Modifier.weight(1f),
                                            contentPadding = PaddingValues(horizontal = 4.dp, vertical = 6.dp)
                                        ) { Text(p.title, style = MaterialTheme.typography.labelSmall) }
                                    } else {
                                        OutlinedButton(
                                            onClick = { coordinator.updateSettings { it.copy(nitroConfig = it.nitroConfig.copy(colorPreset = p)) } },
                                            modifier = Modifier.weight(1f),
                                            contentPadding = PaddingValues(horizontal = 4.dp, vertical = 6.dp)
                                        ) { Text(p.title, style = MaterialTheme.typography.labelSmall) }
                                    }
                                }
                            }
                        }
                    }
                }
            }

            // 4. 电池与续航估算参数
            item("battery_params") {
                SectionCard("电池与续航估算参数") {
                    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        listOf(48, 54, 60, 72).forEach { v ->
                            val sel = s.batteryNominalVoltage.roundToInt() == v
                            if (sel) {
                                FilledTonalButton(
                                    onClick = { coordinator.updateSettings { it.copy(batteryNominalVoltage = v.toDouble()) } },
                                    modifier = Modifier.weight(1f)
                                ) { Text("${v}V") }
                            } else {
                                OutlinedButton(
                                    onClick = { coordinator.updateSettings { it.copy(batteryNominalVoltage = v.toDouble()) } },
                                    modifier = Modifier.weight(1f)
                                ) { Text("${v}V") }
                            }
                        }
                    }
                    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
                        Text("额定电池容量", style = MaterialTheme.typography.bodyMedium)
                        Text("${s.batteryCapacityAh.roundToInt()} Ah", fontFamily = FontFamily.Monospace)
                    }
                    Slider(
                        value = s.batteryCapacityAh.toFloat(),
                        onValueChange = { v -> coordinator.updateSettings { it.copy(batteryCapacityAh = (v / 2f).roundToInt() * 2.0) } },
                        valueRange = 10f..200f
                    )
                    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
                        Text("平均能耗参考", style = MaterialTheme.typography.bodyMedium)
                        Text("${s.whPerKm.roundToInt()} Wh/km", fontFamily = FontFamily.Monospace)
                    }
                    Slider(
                        value = s.whPerKm.toFloat(),
                        onValueChange = { v -> coordinator.updateSettings { it.copy(whPerKm = v.roundToInt().toDouble()) } },
                        valueRange = 15f..60f
                    )
                }
            }

            // 5. 版本更新与关于
            item("about_update") {
                SectionCard("版本更新与关于") {
                    OutlinedButton(
                        onClick = { coordinator.openWhatsNew() },
                        modifier = Modifier.fillMaxWidth()
                    ) { Text("查看 v1.6.0 新版特性") }
                    HorizontalDivider()
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clickable(enabled = !ui.isCheckingUpdate) { coordinator.checkForUpdates(manual = true) }
                            .padding(vertical = 6.dp),
                        horizontalArrangement = Arrangement.SpaceBetween,
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            Icon(Icons.Rounded.Update, null, tint = MaterialTheme.colorScheme.primary)
                            Text("检查新版本", style = MaterialTheme.typography.bodyLarge)
                        }
                        Text(ui.updateCheckStatusText, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                    HorizontalDivider()
                    val url = ui.availableUpdate?.htmlUrl ?: AppUpdateChecker.RELEASES_PAGE_URL
                    OutlinedButton(
                        onClick = { runCatching { context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url))) } },
                        modifier = Modifier.fillMaxWidth()
                    ) {
                        Icon(Icons.AutoMirrored.Rounded.OpenInNew, null, modifier = Modifier.size(18.dp))
                        Spacer(Modifier.width(6.dp))
                        Text(if (ui.availableUpdate != null) "前往下载 v${ui.availableUpdate!!.latestVersion}" else "打开 GitHub Releases 发布页")
                    }
                    Text(
                        "九号骑行仪表g Android · v${BuildConfig.VERSION_NAME} (Build ${BuildConfig.VERSION_CODE}) · 仅作个人自用学习研究",
                        style = MaterialTheme.typography.labelSmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        textAlign = TextAlign.Center,
                        modifier = Modifier.fillMaxWidth()
                    )
                }
            }
        }
    }
}

@Composable
fun SectionCard(title: String, content: @Composable () -> Unit) {
    Card(
        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceContainerLow),
        shape = RoundedCornerShape(24.dp)
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp)
        ) {
            Text(title, style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.Bold, color = MaterialTheme.colorScheme.primary)
            content()
        }
    }
}

@Composable
fun SwitchSettingRow(
    title: String,
    checked: Boolean,
    subtitle: String? = null,
    onCheckedChange: (Boolean) -> Unit
) {
    Row(
        modifier = Modifier.fillMaxWidth(),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.SpaceBetween
    ) {
        Column(modifier = Modifier.weight(1f).padding(end = 12.dp)) {
            Text(title, style = MaterialTheme.typography.bodyMedium)
            if (subtitle != null) {
                Text(subtitle, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
        Switch(checked = checked, onCheckedChange = onCheckedChange)
    }
}
