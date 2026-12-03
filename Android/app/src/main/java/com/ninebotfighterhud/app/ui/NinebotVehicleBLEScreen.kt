package com.ninebotfighterhud.app.ui

import androidx.compose.foundation.clickable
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
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowBack
import androidx.compose.material.icons.automirrored.rounded.BluetoothSearching
import androidx.compose.material.icons.rounded.Info
import androidx.compose.material.icons.rounded.Key
import androidx.compose.material.icons.rounded.TouchApp
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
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
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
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
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import com.ninebotfighterhud.app.core.ble.NinebotTFTProjectionMode
import com.ninebotfighterhud.app.core.ble.NinebotV2ReadOnlySession
import com.ninebotfighterhud.app.core.telemetry.HallGPSSpeedCalibrator
import com.ninebotfighterhud.app.services.AppCoordinator
import java.util.Locale
import kotlin.math.abs
import kotlin.math.roundToInt

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun NinebotVehicleBLEScreen(
    coordinator: AppCoordinator,
    onBack: () -> Unit
) {
    val ui by coordinator.uiState.collectAsState()
    val ble by coordinator.vehicleBLEManager.state.collectAsState()
    val s = ui.settings

    var snInput by remember { mutableStateOf(ble.credentials?.sn.orEmpty()) }
    var keyInput by remember { mutableStateOf("") }
    var isEditingKey by remember { mutableStateOf(ble.credentials?.isConfigured != true) }
    var feedbackMsg by remember { mutableStateOf<String?>(null) }
    var feedbackError by remember { mutableStateOf(false) }
    var showPrivacyDialog by remember { mutableStateOf(false) }
    var showPButtonConfirm by remember { mutableStateOf(false) }
    var multiplierText by remember { mutableStateOf(String.format(Locale.US, "%.3f", s.hallSpeedMultiplier)) }

    LaunchedEffect(s.hallSpeedMultiplier) {
        multiplierText = String.format(Locale.US, "%.3f", s.hallSpeedMultiplier)
    }

    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text("免九号出行开屏（车辆蓝牙）", fontWeight = FontWeight.Bold) },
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
            verticalArrangement = Arrangement.spacedBy(14.dp)
        ) {
            if (ble.isWaitingForPButton) {
                item("p_btn_banner") {
                    Card(
                        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.primary),
                        shape = RoundedCornerShape(20.dp)
                    ) {
                        Row(
                            modifier = Modifier.padding(16.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(12.dp)
                        ) {
                            Icon(Icons.Rounded.TouchApp, null, tint = MaterialTheme.colorScheme.onPrimary)
                            Column {
                                Text("车机已进入配对状态！", color = MaterialTheme.colorScheme.onPrimary, fontWeight = FontWeight.Bold)
                                Text("请现在短按车把上的 P 键确认配对，成功后自动加密保存。", color = MaterialTheme.colorScheme.onPrimary.copy(alpha = 0.9f), style = MaterialTheme.typography.bodySmall)
                            }
                        }
                    }
                }
            }

            // 1. 实时状态
            item("ble_status") {
                SectionCard("车辆蓝牙与开屏状态") {
                    StatusLine("蓝牙会话", ble.connectionState.summaryText, ble.connectionState.isAuthenticated)
                    StatusLine("仪表开屏 (0x23:0x71)", ble.projectionState.statusText, false)
                    val rawSpd = coordinator.vehicleBLEManager.freshVehicleSpeedKmh
                    if (rawSpd != null) {
                        val cal = HallGPSSpeedCalibrator.calibratedDisplaySpeed(rawSpd, s.hallSpeedMultiplier)
                        StatusLine("原车霍尔车速（原始/校准）", String.format(Locale.US, "%.1f / %.1f km/h", rawSpd, cal), true)
                    }
                    val tp = coordinator.vehicleBLEManager.freshTirePressure
                    if (tp != null) {
                        val parts = buildList {
                            tp.frontPressureBar?.let { add(String.format(Locale.US, "前 %.1fbar", it)) }
                            tp.rearPressureBar?.let { add(String.format(Locale.US, "后 %.1fbar", it)) }
                        }.joinToString(" · ")
                        StatusLine("原厂胎压", parts, !tp.hasPressureOrTempAlert)
                    }
                    ble.credentials?.takeIf { it.isConfigured }?.let {
                        StatusLine("已绑定蓝牙名", it.effectiveBLEName, false)
                    }
                }
            }

            // 2. 自动联动
            item("auto_link") {
                SectionCard("自动联动（15–18Hz 单在途闭环车速）") {
                    SwitchSettingRow("投屏时自动蓝牙开屏", s.ninebotBLEAutoWakeEnabled) { checked ->
                        coordinator.updateSettings { it.copy(ninebotBLEAutoWakeEnabled = checked) }
                    }
                    SingleChoiceSegmentedButtonRow(modifier = Modifier.fillMaxWidth()) {
                        NinebotTFTProjectionMode.entries.forEachIndexed { idx, mode ->
                            SegmentedButton(
                                selected = s.ninebotTFTProjectionMode == mode,
                                onClick = { coordinator.updateSettings { it.copy(ninebotTFTProjectionMode = mode) } },
                                shape = SegmentedButtonDefaults.itemShape(idx, NinebotTFTProjectionMode.entries.size)
                            ) { Text(mode.shortName) }
                        }
                    }
                    SwitchSettingRow("优先显示原车蓝牙霍尔车速", s.preferNinebotBLESpeed) { checked ->
                        coordinator.updateSettings { it.copy(preferNinebotBLESpeed = checked) }
                    }
                    SwitchSettingRow("读取原厂胎压与胎温 (0x04:0x8A)", s.ninebotTirePressureEnabled) { checked ->
                        coordinator.updateSettings { it.copy(ninebotTirePressureEnabled = checked) }
                    }
                }
            }

            // 2.5 霍尔车速倍率校准 & IMU 超前补偿
            item("hall_calibration") {
                SectionCard("霍尔车速校准与低延迟") {
                    SwitchSettingRow("稳态巡航自动检测霍尔/GPS 偏差", s.hallAutoCalibrateEnabled) { checked ->
                        coordinator.updateSettings { it.copy(hallAutoCalibrateEnabled = checked) }
                    }

                    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween, verticalAlignment = Alignment.CenterVertically) {
                        Text("霍尔速度倍率（精确到 0.001×）", style = MaterialTheme.typography.bodyMedium)
                        Text(
                            String.format(Locale.US, "%.3f×", s.hallSpeedMultiplier),
                            fontFamily = FontFamily.Monospace,
                            fontWeight = FontWeight.Bold,
                            color = MaterialTheme.colorScheme.primary
                        )
                    }
                    Slider(
                        value = s.hallSpeedMultiplier.toFloat(),
                        onValueChange = { v ->
                            val snapped = ((v / 0.005f).roundToInt() * 0.005).coerceIn(HallGPSSpeedCalibrator.MIN_MULTIPLIER, HallGPSSpeedCalibrator.MAX_MULTIPLIER)
                            coordinator.setHallSpeedMultiplier(snapped)
                        },
                        valueRange = HallGPSSpeedCalibrator.MIN_MULTIPLIER.toFloat()..HallGPSSpeedCalibrator.MAX_MULTIPLIER.toFloat()
                    )

                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp)
                    ) {
                        OutlinedTextField(
                            value = multiplierText,
                            onValueChange = { multiplierText = it },
                            label = { Text("精确倍率") },
                            singleLine = true,
                            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Decimal),
                            shape = RoundedCornerShape(14.dp),
                            modifier = Modifier.width(126.dp)
                        )
                        FilledTonalButton(onClick = {
                            multiplierText.replace(",", ".").toDoubleOrNull()?.let {
                                coordinator.setHallSpeedMultiplier(it)
                            }
                        }) { Text("应用") }
                        Spacer(Modifier.weight(1f))
                        OutlinedButton(
                            onClick = { coordinator.setHallSpeedMultiplier(1.000) },
                            enabled = abs(s.hallSpeedMultiplier - 1.0) >= 0.0005
                        ) { Text("1.000×") }
                    }

                    HorizontalDivider()
                    SwitchSettingRow("加速超前延迟补偿（IMU 对齐原表）", s.hallLeadCompensationEnabled) { checked ->
                        coordinator.updateSettings { it.copy(hallLeadCompensationEnabled = checked) }
                    }
                    if (s.hallLeadCompensationEnabled) {
                        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
                            Text("超前补偿时间", style = MaterialTheme.typography.bodyMedium)
                            Text("${(s.hallLeadSeconds * 1000.0).roundToInt()} ms", fontFamily = FontFamily.Monospace)
                        }
                        Slider(
                            value = s.hallLeadSeconds.toFloat(),
                            onValueChange = { v ->
                                val snapped = ((v / 0.02f).roundToInt() * 0.02).coerceIn(0.04, 0.30)
                                coordinator.updateSettings { it.copy(hallLeadSeconds = snapped) }
                            },
                            valueRange = 0.04f..0.30f
                        )
                    }
                    Text(
                        "公式：显示速度 = 原始霍尔 × 倍率（推荐倍率 = GPS / 原始霍尔）。加速超前补偿利用 50Hz 惯导在明显加减速时抵消蓝牙与投屏编解码往返耗时，匀速自动归零。",
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                }
            }

            // 3. 离线凭证配置（仅本机加密存储，纯中性边界）
            item("ble_creds") {
                SectionCard("离线蓝牙凭证（本机加密存储）") {
                    OutlinedTextField(
                        value = snInput,
                        onValueChange = { snInput = it.uppercase(Locale.US) },
                        label = { Text("车辆 SN / 蓝牙名") },
                        singleLine = true,
                        shape = RoundedCornerShape(14.dp),
                        modifier = Modifier.fillMaxWidth()
                    )

                    val creds = ble.credentials
                    if (creds != null && creds.isConfigured && !isEditingKey) {
                        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.SpaceBetween) {
                            Text("密钥：${creds.maskedBLEKey}", fontFamily = FontFamily.Monospace)
                            TextButton(onClick = { keyInput = ""; isEditingKey = true }) { Text("修改") }
                        }
                    } else {
                        OutlinedTextField(
                            value = keyInput,
                            onValueChange = { keyInput = it },
                            label = { Text("32 位（或 64 位）Hex 离线密钥") },
                            singleLine = true,
                            shape = RoundedCornerShape(14.dp),
                            modifier = Modifier.fillMaxWidth()
                        )
                    }

                    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        Button(
                            onClick = {
                                val effKey = if (isEditingKey || ble.credentials?.bleKeyHex.isNullOrEmpty()) keyInput else ble.credentials!!.bleKeyHex
                                runCatching {
                                    coordinator.vehicleBLEManager.saveCredentials(snInput, effKey)
                                    isEditingKey = false
                                    keyInput = ""
                                    feedbackMsg = "凭证已加密保存，正在连接并验证车辆蓝牙…"
                                    feedbackError = false
                                    coordinator.vehicleBLEManager.connectIfConfigured()
                                }.onFailure { e ->
                                    feedbackMsg = e.localizedMessage
                                    feedbackError = true
                                }
                            },
                            modifier = Modifier.weight(1f),
                            enabled = snInput.isNotBlank() && (!isEditingKey || keyInput.isNotBlank())
                        ) { Text("保存凭证并连接") }

                        TextButton(onClick = { showPrivacyDialog = true }) {
                            Icon(Icons.Rounded.Info, null)
                            Spacer(Modifier.width(4.dp))
                            Text("隐私说明")
                        }
                    }

                    feedbackMsg?.let { msg ->
                        Text(msg, style = MaterialTheme.typography.bodySmall, color = if (feedbackError) MaterialTheme.colorScheme.error else Color(0xFF16A34A))
                    }
                    ble.pairingNotice?.let { notice ->
                        Text(notice, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.primary)
                    }

                    if (ble.credentials?.isConfigured == true) {
                        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            FilledTonalButton(
                                onClick = {
                                    if (ble.connectionState.isAuthenticated) coordinator.vehicleBLEManager.disconnect()
                                    else coordinator.vehicleBLEManager.connectIfConfigured()
                                },
                                modifier = Modifier.weight(1f)
                            ) { Text(if (ble.connectionState.isAuthenticated) "断开蓝牙" else "连接车辆蓝牙") }

                            OutlinedButton(
                                onClick = {
                                    coordinator.vehicleBLEManager.clearCredentials()
                                    snInput = ""; keyInput = ""; isEditingKey = true
                                    feedbackMsg = "已清除本地凭证"; feedbackError = false
                                },
                                colors = ButtonDefaults.outlinedButtonColors(contentColor = MaterialTheme.colorScheme.error)
                            ) { Text("清除凭证") }
                        }
                    }
                }
            }

            // 4. 扫描附近九号车辆
            item("ble_scan") {
                SectionCard("车辆蓝牙扫描绑定") {
                    FilledTonalButton(
                        onClick = {
                            if (ble.isScanning) coordinator.vehicleBLEManager.stopScan()
                            else coordinator.vehicleBLEManager.startScanForBinding()
                        },
                        modifier = Modifier.fillMaxWidth()
                    ) {
                        Icon(Icons.AutoMirrored.Rounded.BluetoothSearching, null)
                        Spacer(Modifier.width(6.dp))
                        Text(if (ble.isScanning) "停止扫描附近车辆" else "扫描附近九号车辆（自动获取蓝牙名）")
                    }
                    ble.discoveredVehicles.forEach { dev ->
                        ListItem(
                            modifier = Modifier.clickable {
                                snInput = dev.name.uppercase(Locale.US)
                                coordinator.vehicleBLEManager.bindDiscoveredVehicle(dev)
                                feedbackMsg = "已选中车辆蓝牙：${dev.name}"
                                feedbackError = false
                            },
                            colors = ListItemDefaults.colors(containerColor = Color.Transparent),
                            headlineContent = { Text(dev.name, fontWeight = FontWeight.Medium) },
                            supportingContent = { Text(if (dev.hasNUSService) "九号标准 NUS 通道 · ${dev.address}" else dev.address) },
                            trailingContent = { Text("${dev.rssi} dBm", fontFamily = FontFamily.Monospace) }
                        )
                    }
                }
            }

            // 5. 可选本机按 P 键配对 & 实车开屏测试
            item("p_pair_and_test") {
                SectionCard("本机按 P 键配对（可选）与开屏测试") {
                    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        OutlinedButton(
                            onClick = {
                                keyInput = NinebotV2ReadOnlySession.generateRandom16ByteKeyHex()
                                isEditingKey = true
                                feedbackMsg = "已本地生成 32 位随机新密钥，可按车把 P 键配对"
                                feedbackError = false
                            },
                            modifier = Modifier.weight(1f)
                        ) {
                            Icon(Icons.Rounded.Key, null)
                            Spacer(Modifier.width(4.dp))
                            Text("生成随机密钥")
                        }
                        Button(
                            onClick = { showPButtonConfirm = true },
                            colors = ButtonDefaults.buttonColors(containerColor = MaterialTheme.colorScheme.error),
                            enabled = snInput.isNotBlank() && (!isEditingKey || keyInput.isNotBlank()),
                            modifier = Modifier.weight(1f)
                        ) { Text("按 P 键配对 (0x5C)") }
                    }
                    if (ble.credentials?.isConfigured == true) {
                        HorizontalDivider()
                        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            FilledTonalButton(
                                onClick = { coordinator.vehicleBLEManager.requestProjectionStart(s.ninebotTFTProjectionMode, allowAfterDashboardExit = true) },
                                modifier = Modifier.weight(1f)
                            ) { Text("立即唤醒开屏") }
                            OutlinedButton(
                                onClick = { coordinator.vehicleBLEManager.requestProjectionStop() },
                                modifier = Modifier.weight(1f)
                            ) { Text("发送优雅退屏") }
                        }
                    }
                }
            }
        }
    }

    if (showPButtonConfirm) {
        AlertDialog(
            onDismissRequest = { showPButtonConfirm = false },
            title = { Text("确认下发新密钥（0x5C）？") },
            text = { Text("该操作会通过 0x5C 将上方 32 位密钥写入车机（需短按车把 P 键确认），将覆盖车端原有蓝牙密码。请仅用于本人名下车辆测试。") },
            confirmButton = {
                TextButton(onClick = {
                    showPButtonConfirm = false
                    val effKey = if (isEditingKey || ble.credentials?.bleKeyHex.isNullOrEmpty()) keyInput else ble.credentials!!.bleKeyHex
                    runCatching {
                        coordinator.vehicleBLEManager.startExplicitPButtonPairing(snInput, effKey)
                        feedbackMsg = null
                    }.onFailure { e ->
                        feedbackMsg = e.localizedMessage
                        feedbackError = true
                    }
                }) { Text("确认配对", color = MaterialTheme.colorScheme.error) }
            },
            dismissButton = { TextButton(onClick = { showPButtonConfirm = false }) { Text("取消") } }
        )
    }

    if (showPrivacyDialog) {
        AlertDialog(
            onDismissRequest = { showPrivacyDialog = false },
            title = { Text("离线蓝牙凭证与隐私说明") },
            text = {
                Text(
                    "1. 本页面仅提供本地蓝牙 V2 通讯凭证录入与加密保存能力，面向已合法持有本人车辆离线凭证的个人开发者测试使用。\n\n" +
                        "2. 凭证仅加密存储于本机 Android Keystore（EncryptedSharedPreferences），绝不上传任何服务器，导出诊断日志时也会自动掩码脱敏。\n\n" +
                        "3. 日常连接仅发送只读遥测与白名单投屏指令（0x23:0x71），绝不自动修改车辆参数或发送控车指令。"
                )
            },
            confirmButton = { TextButton(onClick = { showPrivacyDialog = false }) { Text("我知道了") } }
        )
    }
}

@Composable
private fun StatusLine(label: String, value: String, highlight: Boolean) {
    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
        Text(label, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
        Text(
            value,
            style = MaterialTheme.typography.bodyMedium,
            fontFamily = FontFamily.Monospace,
            color = if (highlight) Color(0xFF16A34A) else MaterialTheme.colorScheme.onSurface
        )
    }
}
