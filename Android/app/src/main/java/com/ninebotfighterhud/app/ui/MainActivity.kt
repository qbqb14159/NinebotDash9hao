package com.ninebotfighterhud.app.ui

import android.Manifest
import android.os.Build
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.BackHandler
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.activity.viewModels
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.BatteryChargingFull
import androidx.compose.material.icons.rounded.Navigation
import androidx.compose.material.icons.rounded.Settings
import androidx.compose.material.icons.rounded.Speed
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Badge
import androidx.compose.material3.BadgedBox
import androidx.compose.material3.Button
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.NavigationBar
import androidx.compose.material3.NavigationBarItem
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import com.ninebotfighterhud.app.services.AppCoordinator
import com.ninebotfighterhud.app.ui.theme.NinebotHUDTheme
import java.util.Locale

private enum class SubScreen {
    NONE,
    FULL_SCREEN_HUD,
    THEME_GALLERY,
    VEHICLE_BLE,
    DIAGNOSTICS,
    USER_GUIDE
}

class MainActivity : ComponentActivity() {
    private val coordinator: AppCoordinator by viewModels()

    private val permissionLauncher = registerForActivityResult(
        ActivityResultContracts.RequestMultiplePermissions()
    ) {
        coordinator.onPermissionsGranted()
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        requestRuntimePermissions()

        setContent {
            val ui by coordinator.uiState.collectAsState()
            NinebotHUDTheme(preference = ui.settings.appColorScheme) {
                NinebotHUDAppRoot(coordinator = coordinator)
            }
        }
    }

    override fun onStart() {
        super.onStart()
        coordinator.onAppForegrounded()
    }

    override fun onStop() {
        super.onStop()
        coordinator.onAppBackgrounded()
    }

    private fun requestRuntimePermissions() {
        val perms = mutableListOf(
            Manifest.permission.ACCESS_FINE_LOCATION,
            Manifest.permission.ACCESS_COARSE_LOCATION
        )
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            perms.add(Manifest.permission.BLUETOOTH_SCAN)
            perms.add(Manifest.permission.BLUETOOTH_CONNECT)
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            perms.add(Manifest.permission.POST_NOTIFICATIONS)
        }
        val missing = perms.filter {
            androidx.core.content.ContextCompat.checkSelfPermission(this, it) != android.content.pm.PackageManager.PERMISSION_GRANTED
        }
        if (missing.isNotEmpty()) {
            permissionLauncher.launch(missing.toTypedArray())
        }
    }
}

@Composable
private fun NinebotHUDAppRoot(coordinator: AppCoordinator) {
    val ui by coordinator.uiState.collectAsState()
    var selectedTab by remember { mutableIntStateOf(0) }
    var subScreen by remember { mutableStateOf(SubScreen.NONE) }

    BackHandler(enabled = subScreen != SubScreen.NONE) {
        subScreen = SubScreen.NONE
    }

    when (subScreen) {
        SubScreen.FULL_SCREEN_HUD -> {
            FullScreenHUDScreen(coordinator = coordinator, onClose = { subScreen = SubScreen.NONE })
        }
        SubScreen.THEME_GALLERY -> {
            ThemeGalleryScreen(coordinator = coordinator, onBack = { subScreen = SubScreen.NONE })
        }
        SubScreen.VEHICLE_BLE -> {
            NinebotVehicleBLEScreen(coordinator = coordinator, onBack = { subScreen = SubScreen.NONE })
        }
        SubScreen.DIAGNOSTICS -> {
            DiagnosticCenterScreen(coordinator = coordinator, onBack = { subScreen = SubScreen.NONE })
        }
        SubScreen.USER_GUIDE -> {
            UserGuideScreen(onBack = { subScreen = SubScreen.NONE })
        }
        SubScreen.NONE -> {
            Scaffold(
                bottomBar = {
                    NavigationBar {
                        NavigationBarItem(
                            selected = selectedTab == 0,
                            onClick = { selectedTab = 0; coordinator.activeTabIndex = 0 },
                            icon = { Icon(Icons.Rounded.Speed, contentDescription = "仪表") },
                            label = { Text("仪表") }
                        )
                        NavigationBarItem(
                            selected = selectedTab == 1,
                            onClick = { selectedTab = 1; coordinator.activeTabIndex = 1 },
                            icon = { Icon(Icons.Rounded.Navigation, contentDescription = "导航") },
                            label = { Text("导航") }
                        )
                        NavigationBarItem(
                            selected = selectedTab == 2,
                            onClick = { selectedTab = 2; coordinator.activeTabIndex = 2 },
                            icon = { Icon(Icons.Rounded.BatteryChargingFull, contentDescription = "电池") },
                            label = { Text("电池") }
                        )
                        NavigationBarItem(
                            selected = selectedTab == 3,
                            onClick = { selectedTab = 3; coordinator.activeTabIndex = 3 },
                            icon = {
                                BadgedBox(
                                    badge = {
                                        if (ui.diagnosticAlertCount > 0) {
                                            Badge { Text(ui.diagnosticAlertCount.toString()) }
                                        }
                                    }
                                ) {
                                    Icon(Icons.Rounded.Settings, contentDescription = "设置")
                                }
                            },
                            label = { Text("设置") }
                        )
                    }
                }
            ) { innerPadding ->
                Box(
                    modifier = Modifier
                        .fillMaxSize()
                        .padding(bottom = innerPadding.calculateBottomPadding())
                ) {
                    when (selectedTab) {
                        0 -> CockpitHomeScreen(
                            coordinator = coordinator,
                            onOpenFullScreen = { subScreen = SubScreen.FULL_SCREEN_HUD },
                            onOpenThemeGallery = { subScreen = SubScreen.THEME_GALLERY },
                            onOpenDiagnostics = { subScreen = SubScreen.DIAGNOSTICS }
                        )
                        1 -> NavigationSearchScreen(coordinator = coordinator)
                        2 -> YYBMSDetailScreen(coordinator = coordinator)
                        else -> SettingsScreen(
                            coordinator = coordinator,
                            onOpenVehicleBLE = { subScreen = SubScreen.VEHICLE_BLE },
                            onOpenDiagnostics = { subScreen = SubScreen.DIAGNOSTICS },
                            onOpenUserGuide = { subScreen = SubScreen.USER_GUIDE }
                        )
                    }
                }
            }
        }
    }

    // 全局霍尔 vs GPS 稳态速度倍率校准提醒弹窗（保留 3 位小数）
    val suggestion = ui.pendingCalibrationSuggestion
    if (suggestion != null) {
        AlertDialog(
            onDismissRequest = { coordinator.snoozeCalibrationSuggestion() },
            title = { Text("建议校准霍尔车速倍率") },
            text = {
                Text(
                    "稳态巡航检测到 GPS 约 ${String.format(Locale.US, "%.1f", suggestion.medianGPSKmh)} km/h，" +
                        "原始霍尔约 ${String.format(Locale.US, "%.1f", suggestion.medianRawHallKmh)} km/h。\n\n" +
                        "建议将霍尔车速倍率由 ${String.format(Locale.US, "%.3f", suggestion.currentMultiplier)}× " +
                        "调整为 ${suggestion.formattedSuggestedMultiplier}×（显示 = 原始霍尔 × ${suggestion.formattedSuggestedMultiplier}）。"
                )
            },
            confirmButton = {
                TextButton(onClick = { coordinator.applyCalibrationSuggestion() }) {
                    Text("应用 ${suggestion.formattedSuggestedMultiplier}×")
                }
            },
            dismissButton = {
                TextButton(onClick = { coordinator.ignoreCalibrationSuggestion() }) {
                    Text("本次骑行忽略")
                }
            }
        )
    }

    if (ui.showWhatsNewSheet) {
        AlertDialog(
            onDismissRequest = { coordinator.dismissWhatsNew() },
            title = { Text("九号骑行仪表g v1.6.0 新版特性", fontWeight = FontWeight.Bold) },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text("• 出发前最多 3 条备选路线挑选：点选目的地先进入路线对比页，支持最多 3 条高德骑行方案矢量对比图、红绿灯数与主要途经路查看，选定再出发", style = MaterialTheme.typography.bodySmall)
                    Text("• 九号原厂氮气（0x5E）直读：支持读取原车 DIS 0x01:0x5E 氮气余量与开关状态，无氮气车型自动降频零负担", style = MaterialTheme.typography.bodySmall)
                    Text("• 氮气算法 1:1 精准调校：支持「自动 / 原厂 / 算法」三模式，双级爬升率平滑防巡航误触，自动兼容旧配置", style = MaterialTheme.typography.bodySmall)
                    Text("• 高清 2x 地图底图升级：升级高德 2x 高清瓦片与连续平滑暗黑着色，保留道路与路名抗锯齿，360° 旋转零露边", style = MaterialTheme.typography.bodySmall)
                    Text("• 全屏地图巡航真底图与立体路线：未开启导航也可实时加载真底图，统一叠加带动态前进箭头的立体路线", style = MaterialTheme.typography.bodySmall)
                }
            },
            confirmButton = {
                Button(onClick = { coordinator.dismissWhatsNew() }) { Text("开始体验") }
            }
        )
    }
}
