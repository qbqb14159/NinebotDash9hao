package com.ninebotfighterhud.app.ui

import android.content.Intent
import android.net.Uri
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Bolt
import androidx.compose.material.icons.rounded.Cast
import androidx.compose.material.icons.rounded.CastConnected
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.DarkMode
import androidx.compose.material.icons.rounded.Download
import androidx.compose.material.icons.rounded.Fullscreen
import androidx.compose.material.icons.rounded.LightMode
import androidx.compose.material.icons.rounded.Map
import androidx.compose.material.icons.rounded.MedicalServices
import androidx.compose.material.icons.rounded.Palette
import androidx.compose.material.icons.rounded.Refresh
import androidx.compose.material.icons.rounded.Speed
import androidx.compose.material.icons.rounded.Star
import androidx.compose.material.icons.rounded.Warning
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Badge
import androidx.compose.material3.BadgedBox
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.ninebotfighterhud.app.core.models.AccelerationUnit
import com.ninebotfighterhud.app.core.models.HUDAppearanceMode
import com.ninebotfighterhud.app.core.models.HUDThemeStyle
import com.ninebotfighterhud.app.services.AppCoordinator
import java.util.Locale
import kotlin.math.abs

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun CockpitHomeScreen(
    coordinator: AppCoordinator,
    onOpenFullScreen: () -> Unit,
    onOpenThemeGallery: () -> Unit,
    onOpenDiagnostics: () -> Unit
) {
    val ui by coordinator.uiState.collectAsState()
    val metrics by coordinator.metrics.collectAsState()
    val previewBmp by coordinator.previewBitmap.collectAsState()
    val bmsState by coordinator.bmsManager.state.collectAsState()
    val context = LocalContext.current

    Scaffold(
        topBar = {
            TopAppBar(
                title = {
                    Column {
                        Text("仪表", fontWeight = FontWeight.Bold)
                        Text(
                            "${ui.settings.screenSize.shortTitle} · ${ui.settings.effectiveFPS} FPS · ${ui.settings.themeStyle.title}",
                            style = MaterialTheme.typography.labelSmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant
                        )
                    }
                },
                actions = {
                    IconButton(onClick = onOpenDiagnostics) {
                        BadgedBox(
                            badge = {
                                if (ui.diagnosticAlertCount > 0) {
                                    Badge { Text(ui.diagnosticAlertCount.toString()) }
                                }
                            }
                        ) {
                            Icon(
                                imageVector = if (ui.diagnosticAlertCount > 0) Icons.Rounded.Warning else Icons.Rounded.MedicalServices,
                                contentDescription = "诊断中心",
                                tint = if (ui.diagnosticAlertCount > 0) MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.onSurfaceVariant
                            )
                        }
                    }
                    IconButton(onClick = onOpenFullScreen) {
                        Icon(Icons.Rounded.Fullscreen, contentDescription = "全屏仪表")
                    }
                },
                colors = TopAppBarDefaults.topAppBarColors(containerColor = MaterialTheme.colorScheme.surface)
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
            if (ui.shouldShowUpdateBanner && ui.availableUpdate != null) {
                val update = ui.availableUpdate!!
                item("update_banner") {
                    Card(
                        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.primaryContainer),
                        shape = RoundedCornerShape(20.dp)
                    ) {
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(14.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(12.dp)
                        ) {
                            Icon(Icons.Rounded.Download, null, tint = MaterialTheme.colorScheme.onPrimaryContainer)
                            Column(Modifier.weight(1f)) {
                                Text("发现新版本 v${update.latestVersion}", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
                                Text("点击前往 GitHub Releases 下载最新 APK", style = MaterialTheme.typography.bodySmall)
                            }
                            FilledTonalButton(onClick = {
                                runCatching { context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(update.htmlUrl))) }
                            }) { Text("下载") }
                            IconButton(onClick = { coordinator.dismissCurrentUpdateBanner() }) {
                                Icon(Icons.Rounded.Close, contentDescription = "关闭")
                            }
                        }
                    }
                }
            }

            if (ui.castTelemetry.portOccupiedWarning) {
                item("port_warning") {
                    Card(
                        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.errorContainer),
                        shape = RoundedCornerShape(20.dp)
                    ) {
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(14.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(12.dp)
                        ) {
                            Icon(Icons.Rounded.Warning, null, tint = MaterialTheme.colorScheme.onErrorContainer)
                            Column {
                                Text("检测到 5012/5013 端口被占用", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.Bold)
                                Text("请彻底关闭后台其他九号投屏应用后再重新开始投屏。", style = MaterialTheme.typography.bodySmall)
                            }
                        }
                    }
                }
            }

            // 1. 实时离屏渲染仪表预览卡
            item("hud_preview") {
                Card(
                    colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceContainerLow),
                    border = BorderStroke(0.8.dp, MaterialTheme.colorScheme.outlineVariant),
                    shape = RoundedCornerShape(24.dp)
                ) {
                    Column(
                        modifier = Modifier.padding(14.dp),
                        verticalArrangement = Arrangement.spacedBy(10.dp)
                    ) {
                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.SpaceBetween
                        ) {
                            Text(
                                "实时推流预览 · ${ui.settings.screenSize.shortTitle}",
                                style = MaterialTheme.typography.titleSmall,
                                fontWeight = FontWeight.SemiBold
                            )
                            Text(
                                "${ui.settings.screenSize.pixelWidth}×${ui.settings.screenSize.pixelHeight} · ${ui.settings.effectiveFPS} FPS",
                                style = MaterialTheme.typography.labelSmall,
                                fontFamily = FontFamily.Monospace,
                                color = MaterialTheme.colorScheme.primary
                            )
                        }

                        val ratio = ui.settings.screenSize.pixelWidth.toFloat() / ui.settings.screenSize.pixelHeight.toFloat()
                        Box(
                            modifier = Modifier
                                .fillMaxWidth()
                                .aspectRatio(ratio)
                                .clip(RoundedCornerShape(16.dp))
                                .background(Color.Black)
                                .clickable(onClick = onOpenFullScreen),
                            contentAlignment = Alignment.Center
                        ) {
                            val bmp = previewBmp
                            if (bmp != null) {
                                Image(
                                    bitmap = bmp.asImageBitmap(),
                                    contentDescription = "实时仪表预览",
                                    modifier = Modifier.fillMaxSize(),
                                    contentScale = ContentScale.Fit
                                )
                            } else {
                                Text("正在初始化 HUD 渲染引擎…", color = Color.Gray, style = MaterialTheme.typography.bodySmall)
                            }
                        }

                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(8.dp)
                        ) {
                            val dotColor = when {
                                ui.castTelemetry.instrumentConnected -> Color(0xFF22C55E)
                                ui.castTelemetry.isCasting -> Color(0xFFF59E0B)
                                else -> MaterialTheme.colorScheme.outline
                            }
                            Box(
                                modifier = Modifier
                                    .size(9.dp)
                                    .clip(CircleShape)
                                    .background(dotColor)
                            )
                            Text(
                                ui.castTelemetry.statusText,
                                style = MaterialTheme.typography.bodySmall,
                                color = if (ui.castTelemetry.instrumentConnected) Color(0xFF16A34A) else MaterialTheme.colorScheme.onSurfaceVariant,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                                modifier = Modifier.weight(1f)
                            )
                            val rtt = ui.castTelemetry.rttMilliseconds
                            if (rtt != null && ui.castTelemetry.isCasting) {
                                Surface(
                                    color = MaterialTheme.colorScheme.primaryContainer,
                                    shape = CircleShape
                                ) {
                                    Text(
                                        "RTT ${rtt}ms",
                                        style = MaterialTheme.typography.labelSmall,
                                        fontFamily = FontFamily.Monospace,
                                        color = MaterialTheme.colorScheme.onPrimaryContainer,
                                        modifier = Modifier.padding(horizontal = 8.dp, vertical = 3.dp)
                                    )
                                }
                            }
                        }
                    }
                }
            }

            // 2. 21 套主题快捷横向选择条
            item("theme_strip") {
                Card(
                    colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceContainerLow),
                    border = BorderStroke(0.8.dp, MaterialTheme.colorScheme.outlineVariant),
                    shape = RoundedCornerShape(24.dp)
                ) {
                    Column(
                        modifier = Modifier.padding(vertical = 12.dp),
                        verticalArrangement = Arrangement.spacedBy(10.dp)
                    ) {
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(horizontal = 14.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.SpaceBetween
                        ) {
                            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                                Icon(Icons.Rounded.Palette, null, tint = MaterialTheme.colorScheme.primary, modifier = Modifier.size(18.dp))
                                Text("仪表皮肤（${HUDThemeStyle.entries.size} 套）", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
                            }
                            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                                val isLightMode = ui.settings.hudAppearanceMode == HUDAppearanceMode.LIGHT
                                Surface(
                                    onClick = {
                                        val next = if (isLightMode) HUDAppearanceMode.DARK else HUDAppearanceMode.LIGHT
                                        coordinator.updateSettings { it.copy(hudAppearanceMode = next) }
                                    },
                                    shape = CircleShape,
                                    color = if (isLightMode) Color(0xFFFFF7ED) else MaterialTheme.colorScheme.secondaryContainer
                                ) {
                                    Row(
                                        modifier = Modifier.padding(horizontal = 10.dp, vertical = 5.dp),
                                        verticalAlignment = Alignment.CenterVertically,
                                        horizontalArrangement = Arrangement.spacedBy(4.dp)
                                    ) {
                                        Icon(
                                            imageVector = if (isLightMode) Icons.Rounded.LightMode else Icons.Rounded.DarkMode,
                                            contentDescription = null,
                                            modifier = Modifier.size(14.dp),
                                            tint = if (isLightMode) Color(0xFFEA580C) else MaterialTheme.colorScheme.onSecondaryContainer
                                        )
                                        Text(
                                            ui.settings.hudAppearanceMode.title,
                                            style = MaterialTheme.typography.labelSmall,
                                            fontWeight = FontWeight.SemiBold,
                                            color = if (isLightMode) Color(0xFFEA580C) else MaterialTheme.colorScheme.onSecondaryContainer
                                        )
                                    }
                                }
                                TextButton(onClick = onOpenThemeGallery) {
                                    Text("全部主题")
                                }
                            }
                        }

                        val favSet = ui.settings.favoriteThemeIDs.toSet()
                        LazyRow(
                            contentPadding = PaddingValues(horizontal = 14.dp),
                            horizontalArrangement = Arrangement.spacedBy(10.dp)
                        ) {
                            items(coordinator.orderedThemes(ui.settings), key = { it.rawValue }) { theme ->
                                val selected = ui.settings.themeStyle == theme
                                val isFav = theme.rawValue in favSet
                                val accent = Color(theme.accentHex)
                                Surface(
                                    onClick = { coordinator.updateSettings { it.copy(themeStyle = theme) } },
                                    shape = RoundedCornerShape(16.dp),
                                    color = if (selected) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.surfaceContainerHigh,
                                    border = if (selected) null else BorderStroke(0.8.dp, MaterialTheme.colorScheme.outlineVariant)
                                ) {
                                    Column(modifier = Modifier.padding(horizontal = 14.dp, vertical = 10.dp)) {
                                        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp)) {
                                            Icon(
                                                imageVector = if (isFav) Icons.Rounded.Star else (if (theme.hasMiniMap) Icons.Rounded.Map else Icons.Rounded.Speed),
                                                contentDescription = null,
                                                modifier = Modifier.size(14.dp),
                                                tint = if (isFav) (if (selected) Color(0xFFFDE047) else Color(0xFFF59E0B)) else (if (selected) MaterialTheme.colorScheme.onPrimary else accent)
                                            )
                                            Text(
                                                theme.title,
                                                style = MaterialTheme.typography.labelLarge,
                                                color = if (selected) MaterialTheme.colorScheme.onPrimary else MaterialTheme.colorScheme.onSurface
                                            )
                                        }
                                        Text(
                                            theme.englishTag,
                                            style = MaterialTheme.typography.labelSmall,
                                            fontFamily = FontFamily.Monospace,
                                            color = if (selected) MaterialTheme.colorScheme.onPrimary.copy(alpha = 0.85f) else MaterialTheme.colorScheme.onSurfaceVariant
                                        )
                                    }
                                }
                            }
                        }
                    }
                }
            }

            // 3. 主操作按钮：一键开始 / 停止九号投屏
            item("cast_cta") {
                val casting = ui.castTelemetry.isCasting
                Button(
                    onClick = { coordinator.toggleCasting() },
                    modifier = Modifier
                        .fillMaxWidth()
                        .height(56.dp),
                    shape = RoundedCornerShape(28.dp),
                    colors = ButtonDefaults.buttonColors(
                        containerColor = if (casting) MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.primary
                    )
                ) {
                    Icon(
                        imageVector = if (casting) Icons.Rounded.CastConnected else Icons.Rounded.Cast,
                        contentDescription = null
                    )
                    Spacer(Modifier.width(10.dp))
                    Text(
                        if (casting) "停止九号无线投屏" else "开始九号无线投屏",
                        style = MaterialTheme.typography.titleMedium,
                        fontWeight = FontWeight.Bold
                    )
                }
            }

            // 4. 4 宫格实时遥测卡片
            item("metrics_grid") {
                Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                        MetricTileCard(
                            modifier = Modifier.weight(1f),
                            label = "电机实时功率",
                            value = metrics.powerWatts?.let { "${if (it > 0) "+" else ""}$it W" } ?: "-- W",
                            sub = "峰值 ${metrics.peakPowerWatts}W · 回收 ${metrics.peakRegenWatts}W",
                            accent = if ((metrics.powerWatts ?: 0) < -30) Color(0xFF10B981) else MaterialTheme.colorScheme.primary
                        )
                        val accelText = when (ui.settings.accelerationUnit) {
                            AccelerationUnit.G_FORCE -> String.format(Locale.US, "%+.2f G", metrics.longitudinalG)
                            AccelerationUnit.METERS_PER_SECOND_SQUARED -> String.format(Locale.US, "%+.1f m/s²", metrics.longitudinalG * 9.80665)
                        }
                        MetricTileCard(
                            modifier = Modifier.weight(1f),
                            label = "纵向加减速",
                            value = accelText,
                            sub = if (abs(metrics.longitudinalG) < 0.04) "平稳巡航" else if (metrics.longitudinalG > 0) "加速推背" else "刹车减速",
                            accent = MaterialTheme.colorScheme.tertiary
                        )
                    }
                    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                        MetricTileCard(
                            modifier = Modifier.weight(1f),
                            label = "电池电量 / 总压",
                            value = metrics.socPercent?.let { "$it%" } ?: "--%",
                            sub = metrics.voltageVolts?.let { String.format(Locale.US, "%.1f V · %s", it, if (ui.settings.mockModeEnabled) "模拟" else bmsState.phase.displayName) }
                                ?: bmsState.phase.displayName,
                            accent = if (metrics.bmsHasAlarm) MaterialTheme.colorScheme.error else Color(0xFF22C55E)
                        )
                        MetricTileCard(
                            modifier = Modifier.weight(1f),
                            label = "本程里程 / 极速",
                            value = String.format(Locale.US, "%.1f km", metrics.tripDistanceKm),
                            sub = String.format(Locale.US, "极速 %.1f km/h", metrics.maxSpeedKmh),
                            accent = MaterialTheme.colorScheme.secondary
                        )
                    }
                }
            }

            // 5. 快捷驾驶控制卡
            item("quick_actions") {
                Card(
                    colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceContainerLow),
                    border = BorderStroke(0.8.dp, MaterialTheme.colorScheme.outlineVariant),
                    shape = RoundedCornerShape(24.dp)
                ) {
                    Column(
                        modifier = Modifier.padding(16.dp),
                        verticalArrangement = Arrangement.spacedBy(12.dp)
                    ) {
                        Text("快捷驾驶控制", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)

                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.SpaceBetween
                        ) {
                            Column(Modifier.weight(1f)) {
                                Text("实时功率波形浮窗", style = MaterialTheme.typography.bodyMedium, fontWeight = FontWeight.Medium)
                                Text("在右上安全区下方显示近 15 秒功率与动能回收曲线", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                            }
                            Switch(
                                checked = ui.settings.powerWaveformOverlayEnabled,
                                onCheckedChange = { checked -> coordinator.updateSettings { it.copy(powerWaveformOverlayEnabled = checked) } }
                            )
                        }

                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.SpaceBetween
                        ) {
                            Column(Modifier.weight(1f)) {
                                Text("无车模拟骑行调试", style = MaterialTheme.typography.bodyMedium, fontWeight = FontWeight.Medium)
                                Text("生成动态速度、G 值、彦阳功率与示范导航", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                            }
                            Switch(
                                checked = ui.settings.mockModeEnabled,
                                onCheckedChange = { checked -> coordinator.updateSettings { it.copy(mockModeEnabled = checked) } }
                            )
                        }

                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.SpaceBetween
                        ) {
                            Column(Modifier.weight(1f)) {
                                Text("氮气加速三阶段特效演示", style = MaterialTheme.typography.bodyMedium, fontWeight = FontWeight.Medium)
                                Text("无需实车满把，一键预览爆闪 -> 穿梭 -> 纯氮气", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                            }
                            Switch(
                                checked = ui.settings.mockNitroPreviewEnabled,
                                onCheckedChange = { checked -> coordinator.updateSettings { it.copy(mockNitroPreviewEnabled = checked) } }
                            )
                        }

                        if (ui.settings.mockModeEnabled) {
                            Row(
                                modifier = Modifier.fillMaxWidth(),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.SpaceBetween
                            ) {
                                Text("预览下雨提醒横幅（12 秒渐隐）", style = MaterialTheme.typography.bodyMedium)
                                Switch(
                                    checked = ui.settings.mockRainPreviewEnabled,
                                    onCheckedChange = { checked -> coordinator.updateSettings { it.copy(mockRainPreviewEnabled = checked) } }
                                )
                            }
                        }

                        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                            OutlinedButton(
                                onClick = { coordinator.resetTrip() },
                                modifier = Modifier.weight(1f)
                            ) {
                                Icon(Icons.Rounded.Refresh, null, modifier = Modifier.size(18.dp))
                                Spacer(Modifier.width(6.dp))
                                Text("单程清零")
                            }
                            FilledTonalButton(
                                onClick = { coordinator.cycleNextTheme() },
                                modifier = Modifier.weight(1f)
                            ) {
                                Icon(Icons.Rounded.Bolt, null, modifier = Modifier.size(18.dp))
                                Spacer(Modifier.width(6.dp))
                                Text("切换下套皮肤")
                            }
                        }
                    }
                }
            }
        }
    }

    if (ui.showWhatsNewSheet) {
        AlertDialog(
            onDismissRequest = { coordinator.dismissWhatsNew() },
            title = { Text("九号骑行仪表g v1.5.0 新版特性", fontWeight = FontWeight.Bold) },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text("• 全局三阶段氮气加速特效：原厂 0x5E / 功率算法双触发、虚拟气罐冷却与 8 套配色（含幻彩光）", style = MaterialTheme.typography.bodySmall)
                    Text("• 新增 3 套创意皮肤（共 25 套）：极光弦澜、萤火微光、功率动效，全系支持深色/白色双版", style = MaterialTheme.typography.bodySmall)
                    Text("• 主题星标收藏与首页置顶：常用皮肤在首页快捷栏自动排最前", style = MaterialTheme.typography.bodySmall)
                    Text("• 全屏地图暗色瓦片联动：切换深色/白色版实时刷新暗黑/亮色街景底图", style = MaterialTheme.typography.bodySmall)
                }
            },
            confirmButton = {
                Button(onClick = { coordinator.dismissWhatsNew() }) { Text("开始体验") }
            }
        )
    }
}

@Composable
private fun MetricTileCard(
    modifier: Modifier,
    label: String,
    value: String,
    sub: String,
    accent: Color
) {
    Card(
        modifier = modifier,
        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceContainerLow),
        border = BorderStroke(0.8.dp, MaterialTheme.colorScheme.outlineVariant),
        shape = RoundedCornerShape(20.dp)
    ) {
        Column(modifier = Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Text(label, style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
            Text(
                value,
                style = MaterialTheme.typography.headlineSmall,
                fontWeight = FontWeight.Bold,
                fontFamily = FontFamily.Monospace,
                color = accent,
                maxLines = 1
            )
            Text(
                sub,
                style = MaterialTheme.typography.labelSmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis
            )
        }
    }
}
