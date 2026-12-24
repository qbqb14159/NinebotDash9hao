// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.ui.custom

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.asPaddingValues
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.foundation.layout.statusBars
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.consumeWindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.KeyboardArrowRight
import androidx.compose.material.icons.filled.BatteryChargingFull
import androidx.compose.material.icons.filled.Bluetooth
import androidx.compose.material.icons.filled.Bolt
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.ContentCopy
import androidx.compose.material.icons.filled.DarkMode
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.Description
import androidx.compose.material.icons.filled.ExpandLess
import androidx.compose.material.icons.filled.ExpandMore
import androidx.compose.material.icons.filled.Fullscreen
import androidx.compose.material.icons.filled.History
import androidx.compose.material.icons.filled.LightMode
import androidx.compose.material.icons.filled.Map
import androidx.compose.material.icons.filled.Navigation
import androidx.compose.material.icons.filled.Palette
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material.icons.filled.RestartAlt
import androidx.compose.material.icons.filled.Search
import androidx.compose.material.icons.filled.Settings
import androidx.compose.material.icons.filled.Share
import androidx.compose.material.icons.filled.Speed
import androidx.compose.material.icons.filled.Stop
import androidx.compose.material.icons.filled.Warning
import androidx.compose.material.icons.filled.WifiTethering
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilterChip
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.NavigationBar
import androidx.compose.material3.NavigationBarItem
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Slider
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import com.zyfzsi.ninebotdash.ble.AndroidBleTransport
import com.zyfzsi.ninebotdash.core.battery.BatteryChemistry
import com.zyfzsi.ninebotdash.core.battery.BatteryVoltagePlatform
import com.zyfzsi.ninebotdash.core.bms.BMSKind
import com.zyfzsi.ninebotdash.core.custom.HallGPSSpeedCalibrator
import com.zyfzsi.ninebotdash.core.custom.OdometerCalibrationConstants
import com.zyfzsi.ninebotdash.core.navigation.NavigationStatus
import com.zyfzsi.ninebotdash.core.navigation.NavigationTravelMode
import com.zyfzsi.ninebotdash.core.stream.NinebotDashboardModel
import com.zyfzsi.ninebotdash.core.telemetry.DashboardBrand
import com.zyfzsi.ninebotdash.core.telemetry.DashboardTheme
import com.zyfzsi.ninebotdash.core.telemetry.NitroBoostConfig
import com.zyfzsi.ninebotdash.core.telemetry.dashboardDisplaySpeedKmh
import com.zyfzsi.ninebotdash.core.hottheme.ThemeSelection
import com.zyfzsi.ninebotdash.custom.CustomBatteryPackProfile
import com.zyfzsi.ninebotdash.custom.CustomColorSchemePreference
import com.zyfzsi.ninebotdash.custom.CustomFeatureStore
import com.zyfzsi.ninebotdash.custom.CustomFeatureUiState
import com.zyfzsi.ninebotdash.custom.CustomUiStyleMode
import com.zyfzsi.ninebotdash.custom.MapTileProviderMode
import com.zyfzsi.ninebotdash.custom.RecordedTrip
import com.zyfzsi.ninebotdash.renderer.DashScreenProfile
import com.zyfzsi.ninebotdash.service.DashboardRuntime
import com.zyfzsi.ninebotdash.service.DashboardUiState
import com.zyfzsi.ninebotdash.stream.LinkMode
import com.zyfzsi.ninebotdash.stream.NinebotP2pManager
import com.zyfzsi.ninebotdash.ui.BatterySettingsSheet
import com.zyfzsi.ninebotdash.ui.BleSettingsSheet
import com.zyfzsi.ninebotdash.ui.CustomWallpaperEditorSheet
import com.zyfzsi.ninebotdash.ui.NavigationSheet
import com.zyfzsi.ninebotdash.ui.PhoneFullScreenDashboard
import com.zyfzsi.ninebotdash.ui.P2pScannerSheet
import com.zyfzsi.ninebotdash.ui.ThemeGalleryPage
import java.util.Locale
import kotlin.math.abs
import kotlin.math.roundToInt

private enum class CustomTab(val label: String, val icon: ImageVector) {
    COCKPIT("仪表", Icons.Default.Speed),
    RIDES("骑行", Icons.Default.History),
    NAVIGATION("导航", Icons.Default.Navigation),
    SETTINGS("设置", Icons.Default.Settings)
}

/**
 * 自有原生 Android Material 3 4-Tab 根视图（仪表 / 骑行 / 导航 / 设置）：
 * - 设备连接（九号原车蓝牙 + 彦阳 BMS）收口至仪表页顶部状态胶囊与设置页最顶部主入口
 * - 骑行 Tab 独立承载 Ride V3「历史行程 / 数据统计 / 车辆分析」顶部切换
 * - 仪表渲染与全部主题 100% 复用上游核心与渲染器，隐藏外接控制器 UI 入口
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun CustomRootScreen(
    runtime: DashboardRuntime,
    onRequestP2pPermissions: () -> Unit,
    onRequestBlePermissions: () -> Unit,
    onRequestLocationPermissions: () -> Unit,
    onRequestBackgroundLocation: () -> Unit,
    onCopyText: (String, String) -> Unit,
    onOpenUrl: (String) -> Unit,
    onShareLogsFile: () -> Unit,
    onOpenBatteryOptimization: () -> Unit
) {
    val context = LocalContext.current
    val customStore = remember(context) { CustomFeatureStore.get(context) }
    val state by runtime.uiState.collectAsState()
    val customState by customStore.uiState.collectAsState()

    var selectedTabIndex by rememberSaveable { mutableIntStateOf(0) }
    var showFullScreenHud by remember { mutableStateOf(false) }
    var showThemeGallery by remember { mutableStateOf(false) }
    var showWallpaperEditor by remember { mutableStateOf(false) }
    var wallpaperEditorSelection by remember { mutableStateOf<ThemeSelection>(ThemeSelection.Builtin(DashboardTheme.CYBER_SPORT)) }
    var wallpaperEditorProfile by remember { mutableStateOf<DashScreenProfile?>(null) }
    var showBleSettings by remember { mutableStateOf(false) }
    var showBatterySettings by remember { mutableStateOf(false) }
    var showNavigationSheet by remember { mutableStateOf(false) }
    var showP2pScanner by remember { mutableStateOf(false) }
    var showDeviceConnections by remember { mutableStateOf(false) }
    var showYYBMSHealth by remember { mutableStateOf(false) }
    var selectedTrip by remember { mutableStateOf<RecordedTrip?>(null) }
    var confirmResetTrip by remember { mutableStateOf(false) }

    val selectedTab = CustomTab.entries[selectedTabIndex.coerceIn(0, CustomTab.entries.lastIndex)]
    val isZeeho = state.dashboardModel.brand == DashboardBrand.ZEEHO

    // 单向绑定 DashboardRuntime 遥测与连接态（驱动 #2 安全告警、#4 动态续航与 #10 熄火 5s 自动停流归档）
    LaunchedEffect(runtime) {
        customStore.bindRuntime(runtime)
    }

    // 启动即锁定彦阳 BMS 协议，避免旧配置残留其他协议导致扫描/解析不匹配
    LaunchedEffect(state.bmsConfig.kind) {
        if (state.bmsConfig.kind != BMSKind.YANYANG) {
            runtime.updateBmsConfig(state.bmsConfig.copy(kind = BMSKind.YANYANG))
        }
    }

    // 响应外部 Intent / URL 导入（高德分享链接、GPX/KML 路线文件）自动打开导航弹窗
    LaunchedEffect(state.pendingOpenNavigationSheet) {
        if (state.pendingOpenNavigationSheet) {
            runtime.consumePendingOpenNavigationSheet()
            showFullScreenHud = false
            showThemeGallery = false
            showWallpaperEditor = false
            showBleSettings = false
            showBatterySettings = false
            showP2pScanner = false
            showDeviceConnections = false
            showYYBMSHealth = false
            selectedTrip = null
            confirmResetTrip = false
            selectedTabIndex = CustomTab.NAVIGATION.ordinal
            showNavigationSheet = true
        }
    }

    val onOpenPhoneFullScreen: () -> Unit = {
        if (!state.isDemoMode && !state.hasFineLocationPermission) {
            onRequestLocationPermissions()
        }
        runtime.setPhoneDashboardActive(true)
    }

    BackHandler(
        enabled = selectedTrip != null ||
            showYYBMSHealth ||
            showDeviceConnections ||
            showThemeGallery ||
            state.isPhoneDashboardActive ||
            selectedTabIndex != CustomTab.COCKPIT.ordinal
    ) {
        when {
            state.isPhoneDashboardActive -> runtime.setPhoneDashboardActive(false)
            selectedTrip != null -> selectedTrip = null
            showYYBMSHealth -> showYYBMSHealth = false
            showDeviceConnections -> showDeviceConnections = false
            showThemeGallery -> showThemeGallery = false
            selectedTabIndex != CustomTab.COCKPIT.ordinal -> selectedTabIndex = CustomTab.COCKPIT.ordinal
        }
    }

    CustomAppTheme(preference = customState.colorSchemePreference) {
        val uiStyleMode = customState.uiStyleMode
        val useLiquidGlass = uiStyleMode != CustomUiStyleMode.MATERIAL_ANDROID
        val backdropState = rememberLiquidGlassBackdropState()
        val navItems = remember {
            CustomTab.entries.map { LiquidGlassNavItem(label = it.label, icon = it.icon) }
        }
        val cockpitActions: @Composable androidx.compose.foundation.layout.RowScope.() -> Unit = {
            IconButton(
                onClick = {
                    customStore.setDashboardLightModeEnabled(!customState.dashboardLightModeEnabled)
                }
            ) {
                Icon(
                    imageVector = if (customState.dashboardLightModeEnabled) {
                        Icons.Default.LightMode
                    } else {
                        Icons.Default.DarkMode
                    },
                    contentDescription = "日间白底模式",
                    tint = if (customState.dashboardLightModeEnabled) {
                        Color(0xFFFF9500)
                    } else {
                        MaterialTheme.colorScheme.onSurfaceVariant
                    }
                )
            }
            IconButton(onClick = { showDeviceConnections = true }) {
                Icon(
                    imageVector = Icons.Default.Bluetooth,
                    contentDescription = "设备连接",
                    tint = if (state.bleState.isConnected || state.bmsState.isConnected) {
                        MaterialTheme.colorScheme.tertiary
                    } else {
                        MaterialTheme.colorScheme.onSurfaceVariant
                    }
                )
            }
            IconButton(onClick = onOpenPhoneFullScreen) {
                Icon(
                    imageVector = Icons.Default.Fullscreen,
                    contentDescription = "横屏全屏仪表",
                    tint = MaterialTheme.colorScheme.onBackground
                )
            }
        }

        val renderTabBody: @Composable (PaddingValues, Boolean, androidx.compose.ui.unit.Dp) -> Unit = { tabPadding, applyRideStatusInsets, rideBottomPadding ->
            when (selectedTab) {
                CustomTab.COCKPIT -> CockpitTabContent(
                    runtime = runtime,
                    state = state,
                    customState = customState,
                    customStore = customStore,
                    isZeeho = isZeeho,
                    contentPadding = tabPadding,
                    onOpenFullScreen = onOpenPhoneFullScreen,
                    onOpenThemeGallery = { showThemeGallery = true },
                    onOpenDeviceConnections = { showDeviceConnections = true },
                    onOpenBleSettings = { showBleSettings = true },
                    onOpenP2pScanner = {
                        if (!NinebotP2pManager.hasPermissions(context)) {
                            onRequestP2pPermissions()
                        } else {
                            showP2pScanner = true
                        }
                    },
                    onRequestP2pPermissions = onRequestP2pPermissions,
                    onRequestLocation = onRequestLocationPermissions,
                    onOpenRidesTab = { selectedTabIndex = CustomTab.RIDES.ordinal },
                    onConfirmResetTrip = { confirmResetTrip = true }
                )

                CustomTab.RIDES -> TripHistoryScreen(
                    customState = customState,
                    customStore = customStore,
                    onBack = {},
                    onSelectTrip = { selectedTrip = it },
                    showBackButton = false,
                    applyStatusBarInsets = applyRideStatusInsets,
                    bottomContentPadding = rideBottomPadding
                )

                CustomTab.NAVIGATION -> NavigationTabContent(
                    runtime = runtime,
                    state = state,
                    customState = customState,
                    customStore = customStore,
                    contentPadding = tabPadding,
                    onOpenNavigationSheet = { showNavigationSheet = true },
                    onRequestLocation = onRequestLocationPermissions
                )

                CustomTab.SETTINGS -> SettingsTabContent(
                    runtime = runtime,
                    state = state,
                    customState = customState,
                    customStore = customStore,
                    isZeeho = isZeeho,
                    contentPadding = tabPadding,
                    onOpenDeviceConnections = { showDeviceConnections = true },
                    onOpenBleSettings = { showBleSettings = true },
                    onRequestBackgroundLocation = onRequestBackgroundLocation,
                    onOpenBatteryOptimization = onOpenBatteryOptimization,
                    onCopyText = onCopyText,
                    onShareLogsFile = onShareLogsFile
                )
            }
        }

        if (useLiquidGlass) {
            val statusBarTop = WindowInsets.statusBars.asPaddingValues().calculateTopPadding()
            val navBarBottom = WindowInsets.navigationBars.asPaddingValues().calculateBottomPadding()
            val floatingTopClearance = statusBarTop + 68.dp
            val floatingBottomClearance = navBarBottom + 94.dp
            val glassTabPadding = PaddingValues(
                start = 16.dp,
                end = 16.dp,
                top = floatingTopClearance,
                bottom = floatingBottomClearance
            )

            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .background(MaterialTheme.colorScheme.background)
            ) {
                LiquidGlassBackdropContainer(
                    state = backdropState,
                    enabled = true,
                    modifier = Modifier
                        .fillMaxSize()
                        .background(MaterialTheme.colorScheme.background)
                ) {
                    renderTabBody(glassTabPadding, true, floatingBottomClearance)
                }

                if (selectedTab != CustomTab.RIDES) {
                    LiquidGlassTopBar(
                        title = selectedTab.label,
                        backdropState = backdropState,
                        mode = uiStyleMode,
                        modifier = Modifier.align(Alignment.TopCenter),
                        actions = if (selectedTab == CustomTab.COCKPIT) cockpitActions else null
                    )
                }

                LiquidGlassBottomBar(
                    items = navItems,
                    selectedIndex = selectedTabIndex,
                    onSelect = { selectedTabIndex = it },
                    backdropState = backdropState,
                    mode = uiStyleMode,
                    modifier = Modifier.align(Alignment.BottomCenter),
                    solidDockBackground = customState.liquidGlassSolidDockEnabled
                )
            }
        } else {
            Scaffold(
                containerColor = MaterialTheme.colorScheme.background,
                topBar = {
                    if (selectedTab != CustomTab.RIDES) {
                        TopAppBar(
                            title = {
                                Text(
                                    text = selectedTab.label,
                                    fontWeight = FontWeight.Bold,
                                    fontSize = 22.sp
                                )
                            },
                            colors = TopAppBarDefaults.topAppBarColors(
                                containerColor = MaterialTheme.colorScheme.background,
                                titleContentColor = MaterialTheme.colorScheme.onBackground
                            ),
                            actions = {
                                if (selectedTab == CustomTab.COCKPIT) {
                                    cockpitActions()
                                }
                            }
                        )
                    }
                },
                bottomBar = {
                    NavigationBar(
                        containerColor = MaterialTheme.colorScheme.surface
                    ) {
                        CustomTab.entries.forEachIndexed { index, tab ->
                            NavigationBarItem(
                                selected = selectedTabIndex == index,
                                onClick = { selectedTabIndex = index },
                                icon = { Icon(tab.icon, contentDescription = tab.label) },
                                label = { Text(tab.label, fontWeight = FontWeight.Medium) }
                            )
                        }
                    }
                }
            ) { innerPadding ->
                Box(
                    modifier = Modifier
                        .fillMaxSize()
                        .padding(innerPadding)
                        .consumeWindowInsets(innerPadding)
                ) {
                    renderTabBody(PaddingValues(horizontal = 16.dp, vertical = 10.dp), false, 0.dp)
                }
            }
        }

        // 霍尔/GPS 稳态速度偏差自动校准弹窗
        val suggestion = customState.pendingCalibrationSuggestion
        if (suggestion != null) {
            AlertDialog(
                onDismissRequest = { customStore.snoozeCalibrationSuggestion() },
                title = { Text("建议校准霍尔车速倍率", fontWeight = FontWeight.Bold) },
                text = {
                    Text(
                        String.format(
                            Locale.US,
                            "稳态巡航检测到 GPS 约 %.1f km/h，原始霍尔约 %.1f km/h。\n" +
                                "建议将霍尔车速倍率由 %.3f× 调整为 %s×（显示 = 原始霍尔 × %s）。",
                            suggestion.medianGPSKmh,
                            suggestion.medianRawHallKmh,
                            suggestion.currentMultiplier,
                            suggestion.formattedSuggestedMultiplier,
                            suggestion.formattedSuggestedMultiplier
                        )
                    )
                },
                confirmButton = {
                    Button(onClick = { customStore.applyCalibrationSuggestion() }) {
                        Text("应用 ${suggestion.formattedSuggestedMultiplier}×")
                    }
                },
                dismissButton = {
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        TextButton(onClick = { customStore.ignoreCalibrationSuggestion() }) {
                            Text("本次忽略")
                        }
                        TextButton(onClick = { customStore.snoozeCalibrationSuggestion() }) {
                            Text("稍后提醒")
                        }
                    }
                }
            )
        }

        // 清零行程确认
        if (confirmResetTrip) {
            AlertDialog(
                onDismissRequest = { confirmResetTrip = false },
                title = { Text("清零本次行程？", fontWeight = FontWeight.Bold) },
                text = { Text("将重置本次骑行的里程、极速与功率峰值（满 100 米的骑行将自动保存至骑行记录）。") },
                confirmButton = {
                    Button(
                        onClick = {
                            runtime.resetTrip()
                            confirmResetTrip = false
                        },
                        colors = ButtonDefaults.buttonColors(containerColor = MaterialTheme.colorScheme.error)
                    ) {
                        Text("清零")
                    }
                },
                dismissButton = {
                    TextButton(onClick = { confirmResetTrip = false }) {
                        Text("取消")
                    }
                }
            )
        }

        // 设备连接 Sheet（九号原车蓝牙 + 彦阳 BMS；原生 Android Material 3）
        if (showDeviceConnections) {
            Surface(modifier = Modifier.fillMaxSize(), color = MaterialTheme.colorScheme.background) {
                Scaffold(
                    containerColor = MaterialTheme.colorScheme.background,
                    topBar = {
                        TopAppBar(
                            title = { Text("设备连接", fontWeight = FontWeight.Bold, fontSize = 20.sp) },
                            actions = {
                                TextButton(onClick = { showDeviceConnections = false }) {
                                    Text("完成", fontWeight = FontWeight.SemiBold)
                                }
                            },
                            colors = TopAppBarDefaults.topAppBarColors(
                                containerColor = MaterialTheme.colorScheme.background,
                                titleContentColor = MaterialTheme.colorScheme.onBackground
                            )
                        )
                    }
                ) { sheetPadding ->
                    Box(
                        modifier = Modifier
                            .fillMaxSize()
                            .padding(sheetPadding)
                    ) {
                        ConnectTabContent(
                            runtime = runtime,
                            state = state,
                            isZeeho = isZeeho,
                            onOpenBleSettings = { showBleSettings = true },
                            onToggleBle = {
                                if (!AndroidBleTransport.hasPermissions(context)) {
                                    onRequestBlePermissions()
                                } else {
                                    runtime.toggleBleConnection()
                                }
                            },
                            onOpenBatterySettings = { showBatterySettings = true },
                            onOpenYYBMSHealth = { showYYBMSHealth = true },
                            onToggleBms = {
                                if (!state.isBmsActive && !AndroidBleTransport.hasPermissions(context)) {
                                    onRequestBlePermissions()
                                } else {
                                    runtime.toggleBmsConnection()
                                }
                            }
                        )
                    }
                }
            }
        }

        // 彦阳 YYBMS 专属深度健康页 (#5)
        if (showYYBMSHealth) {
            Surface(modifier = Modifier.fillMaxSize(), color = MaterialTheme.colorScheme.background) {
                YYBMSHealthDetailScreen(
                    state = state,
                    customState = customState,
                    onBack = { showYYBMSHealth = false },
                    onOpenBatterySettings = { showBatterySettings = true }
                )
            }
        }

        // 骑行复盘详情页 (#6)
        val activeTrip = selectedTrip
        if (activeTrip != null) {
            Surface(modifier = Modifier.fillMaxSize(), color = MaterialTheme.colorScheme.background) {
                TripDetailScreen(
                    trip = activeTrip,
                    customStore = customStore,
                    onBack = { selectedTrip = null }
                )
            }
        }

        // 横屏手机全屏仪表（复用上游 v1.6.8 PhoneFullScreenDashboard）
        if (state.isPhoneDashboardActive) {
            PhoneFullScreenDashboard(
                runtime = runtime,
                state = state,
                navigationSheetOpen = showNavigationSheet,
                onOpenNavigation = { showNavigationSheet = true },
                onExit = { runtime.setPhoneDashboardActive(false) }
            )
        }

        // 完整主题画廊全屏覆盖层（复用上游 ThemeGalleryPage；使用 Activity 内全屏 Surface 避免 Dialog 窗口裁切底部确认按钮）
        if (showThemeGallery) {
            Surface(
                modifier = Modifier.fillMaxSize(),
                color = Color(0xFF0A0D14)
            ) {
                Column(modifier = Modifier.fillMaxSize().statusBarsPadding()) {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(horizontal = 16.dp, vertical = 10.dp),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Text(
                            text = "主题画廊",
                            color = Color.White,
                            fontWeight = FontWeight.Bold,
                            fontSize = 18.sp,
                            modifier = Modifier.weight(1f)
                        )
                        TextButton(onClick = { showThemeGallery = false }) {
                            Text("完成", color = Color(0xFF38BDF8), fontWeight = FontWeight.SemiBold)
                        }
                    }
                    ThemeGalleryPage(
                        runtime = runtime,
                        activeSelection = state.activeThemeSelection,
                        allDescriptors = state.allThemeDescriptors,
                        favoriteThemeIds = state.favoriteThemeIds,
                        availableHotThemeUpdates = state.availableHotThemeUpdates,
                        hotThemeChangeCounter = state.hotThemeChangeCounter,
                        currentDashboardModel = state.dashboardModel,
                        maxScaleKmh = state.maxScaleKmh,
                        wallpaperStore = runtime.wallpaperStore,
                        wallpaperThemeIdsWithImage = state.wallpaperThemeIdsWithImage,
                        wallpaperConfigsById = state.wallpaperConfigsById,
                        wallpaperChangeCounter = state.wallpaperChangeCounter,
                        isActiveTab = true,
                        onApplySelection = { runtime.selectThemeSelection(it) },
                        onToggleFavoriteId = { runtime.toggleFavoriteThemeId(it) },
                        onEditWallpaper = { selection, profile ->
                            wallpaperEditorSelection = selection
                            wallpaperEditorProfile = profile
                            showWallpaperEditor = true
                        },
                        onOpenUrl = onOpenUrl,
                        modifier = Modifier.weight(1f)
                    )
                }
            }
        }

        if (showWallpaperEditor) {
            CustomWallpaperEditorSheet(
                runtime = runtime,
                initialSelection = wallpaperEditorSelection,
                initialScreenProfile = wallpaperEditorProfile,
                allowThemeSwitching = false,
                onDismiss = { showWallpaperEditor = false }
            )
        }

        // 原车蓝牙设置（复用上游 BleSettingsSheet）
        if (showBleSettings && !isZeeho) {
            BleSettingsSheet(
                state = state,
                openPairingScannerInitially = false,
                onDismiss = {
                    runtime.stopBleScan()
                    runtime.cancelBlePairing()
                    runtime.setBleGearDiagnosticProbeActive(false)
                    showBleSettings = false
                },
                onToggleBle = {
                    if (!AndroidBleTransport.hasPermissions(context)) {
                        onRequestBlePermissions()
                    } else {
                        runtime.toggleBleConnection()
                    }
                },
                onStartOneClickPair = { device ->
                    if (!AndroidBleTransport.hasPermissions(context)) {
                        onRequestBlePermissions()
                    } else {
                        runtime.startOneClickBlePairing(device)
                    }
                },
                onRePairSavedVehicle = {
                    if (!AndroidBleTransport.hasPermissions(context)) {
                        onRequestBlePermissions()
                    } else {
                        runtime.rePairSavedBleVehicle()
                    }
                },
                onCancelPairing = { runtime.cancelBlePairing() },
                onPreferBleChange = { runtime.setPreferBleTelemetry(it) },
                onBleProjectionTriggerChange = { runtime.setBleProjectionTriggerEnabled(it) },
                onBleProjectionModeChange = { runtime.setBleProjectionMode(it) },
                onBleTFTNaviThemeModeChange = { runtime.setBleTFTNaviThemeMode(it) },
                onManualTftNaviThemeSync = { runtime.triggerTFTNaviThemeSyncNow() },
                onManualTftStart = { runtime.triggerTFTProjectionStartNow() },
                onManualTftStop = { runtime.triggerTFTProjectionStopNow() },
                onSaveCredentials = { runtime.saveBleCredentials(it) },
                onClearCredentials = { runtime.clearBleCredentials() },
                onClearPairedCredentials = { runtime.clearPairedBleCredentials() },
                onUpdateProfile = { runtime.updateVehicleProfile(it) },
                onStartScan = {
                    if (!AndroidBleTransport.hasPermissions(context)) {
                        onRequestBlePermissions()
                    } else {
                        runtime.startBleScan()
                    }
                },
                onStopScan = { runtime.stopBleScan() },
                onGearDiagnosticProbeChange = { runtime.setBleGearDiagnosticProbeActive(it) }
            )
        }

        // 彦阳智能 BMS / 电池设置弹窗（复用上游 BatterySettingsSheet；不暴露外接控制器入口）
        if (showBatterySettings) {
            BatterySettingsSheet(
                state = state,
                onDismiss = { showBatterySettings = false },
                onUpdateSettings = { cfg, reset ->
                    if (cfg.xiaohaEnabled && !AndroidBleTransport.hasPermissions(context)) {
                        onRequestBlePermissions()
                    }
                    runtime.updateBatterySettings(cfg, reset)
                },
                onBindXiaoha = { runtime.bindXiaohaBattery(it) },
                onUnbindXiaoha = { runtime.unbindXiaohaBattery() },
                onTriggerXiaohaScanNow = {
                    if (!AndroidBleTransport.hasPermissions(context)) {
                        onRequestBlePermissions()
                    } else {
                        runtime.triggerXiaohaScanNow()
                    }
                },
                onStartScan = {
                    if (!AndroidBleTransport.hasPermissions(context)) {
                        onRequestBlePermissions()
                    } else {
                        runtime.startBleScan()
                    }
                },
                onStopScan = { runtime.stopBleScan() },
                onUpdateBmsConfig = { bmsCfg ->
                    if (bmsCfg.enabled && !AndroidBleTransport.hasPermissions(context)) {
                        onRequestBlePermissions()
                    }
                    runtime.updateBmsConfig(bmsCfg)
                },
                onSelectBmsDevice = { runtime.selectBmsDevice(it) },
                onToggleBmsConnection = {
                    if (!state.isBmsActive && !AndroidBleTransport.hasPermissions(context)) {
                        onRequestBlePermissions()
                    } else {
                        runtime.toggleBmsConnection()
                    }
                },
                onDisconnectBms = { runtime.disconnectBms() },
                onStartBmsScan = {
                    if (!AndroidBleTransport.hasPermissions(context)) {
                        onRequestBlePermissions()
                    } else {
                        runtime.startBmsScan()
                    }
                },
                onStopBmsScan = { runtime.stopBmsScan() },
                lockedBmsKind = BMSKind.YANYANG
            )
        }

        // 高德导航搜索与路线规划弹窗（复用上游 NavigationSheet）
        if (showNavigationSheet) {
            NavigationSheet(
                state = state,
                onDismiss = {
                    runtime.clearNavigationMessages()
                    showNavigationSheet = false
                },
                onSaveAndValidateKey = { key, done -> runtime.saveAndValidateAmapKey(key, done) },
                onClearKey = { runtime.clearAmapKey() },
                onTravelModeChange = { runtime.setNavTravelMode(it) },
                onMotorcycleAvoidHighwayChange = { runtime.setNavMotorcycleAvoidHighway(it) },
                onSimpleModeChange = { runtime.setNavSimpleModeEnabled(it) },
                onDarkMapBackdropChange = { runtime.setNavDarkMapBackdropEnabled(it) },
                onNorthUpChange = { runtime.setNavNorthUpEnabled(it) },
                onDemoNavigationChange = { runtime.setDemoNavigationEnabled(it) },
                onSearchSuggestions = { runtime.searchNavigationSuggestions(it) },
                onSearchPlaces = { runtime.searchNavigationPlaces(it) },
                onClearSearch = { clearResults -> runtime.cancelNavigationSearch(clearResults) },
                onPreviewRoutes = { poi ->
                    if (!state.hasFineLocationPermission) onRequestLocationPermissions()
                    runtime.previewNavigationRoutes(poi)
                },
                onSelectCandidateRoute = { idx -> runtime.selectCandidateRoute(idx) },
                onRemoveCandidateWaypoint = { idx -> runtime.removeCandidateWaypoint(idx) },
                onIncludeImportedOriginAsWaypoint = { runtime.includeImportedOriginAsFirstWaypoint() },
                onImportRouteText = { text ->
                    if (!state.hasFineLocationPermission) onRequestLocationPermissions()
                    runtime.importExternalRouteText(text)
                },
                onImportRouteFile = { bytes, fileName ->
                    if (!state.hasFineLocationPermission) onRequestLocationPermissions()
                    runtime.importExternalRouteFile(bytes, fileName)
                },
                onClearCandidateRoutes = { runtime.clearNavigationCandidates() },
                onConfirmCandidateRoute = {
                    if (!state.hasFineLocationPermission) onRequestLocationPermissions()
                    runtime.confirmCandidateRouteSelection(autoSwitchTheme = true)
                },
                onStartNavigation = { poi, autoSwitch ->
                    if (!state.hasFineLocationPermission) onRequestLocationPermissions()
                    runtime.startNavigation(poi, autoSwitch)
                },
                onStopNavigation = { runtime.stopNavigation() },
                onClearRecentDestinations = { runtime.clearRecentNavDestinations() },
                onVoiceEnabledChange = { runtime.setNavVoiceEnabled(it) },
                onVoiceVolumeChange = { runtime.setNavVoiceVolume(it) },
                onVoiceRateChange = { runtime.setNavVoiceRate(it) },
                onVoiceDensityChange = { runtime.setNavVoiceDensity(it) },
                onPlayVoiceSample = { runtime.playNavVoiceSample() },
                onSwitchToNavTheme = { runtime.selectTheme(DashboardTheme.NAV_HUD) },
                onOpenAmapConsole = { onOpenUrl("https://console.amap.com/dev/key/app") }
            )
        }

        // Wi-Fi Direct P2P 扫描弹窗（复用上游 P2pScannerSheet）
        if (showP2pScanner) {
            P2pScannerSheet(
                p2pState = state.p2pState,
                onDismiss = {
                    runtime.stopP2pDiscovery()
                    showP2pScanner = false
                },
                onStartScan = {
                    if (!NinebotP2pManager.hasPermissions(context)) {
                        onRequestP2pPermissions()
                    } else {
                        runtime.startP2pDiscovery()
                    }
                },
                onToggleShowAll = { runtime.setP2pShowAll(it) },
                onSelectPeer = { peer ->
                    runtime.connectP2pPeer(peer)
                    showP2pScanner = false
                }
            )
        }

        // Android 专属：Wi-Fi Direct / P2P 已有其他设备直连时的冲突决策弹窗
        val p2pConflict = state.p2pState.pendingGroupConflict
        if (p2pConflict != null) {
            AlertDialog(
                onDismissRequest = { runtime.dismissP2pConflict() },
                title = { Text("检测到已有其他设备直连", fontWeight = FontWeight.Bold) },
                text = {
                    Text(
                        "当前手机正连接到「${p2pConflict.existingOwnerName}」。\n\n" +
                            "是否断开旧连接并切换到九号仪表「${p2pConflict.targetPeer.deviceName}」？"
                    )
                },
                confirmButton = {
                    Button(
                        onClick = { runtime.connectP2pPeer(p2pConflict.targetPeer, forceReplaceGroup = true) }
                    ) {
                        Text("切换连接仪表")
                    }
                },
                dismissButton = {
                    TextButton(onClick = { runtime.dismissP2pConflict() }) {
                        Text("保留现有连接")
                    }
                }
            )
        }
    }
}

// ============================================================================
// Tab 1: 仪表首页
// ============================================================================

@Composable
private fun CockpitTabContent(
    runtime: DashboardRuntime,
    state: DashboardUiState,
    customState: CustomFeatureUiState,
    customStore: CustomFeatureStore,
    isZeeho: Boolean,
    contentPadding: PaddingValues = PaddingValues(horizontal = 16.dp, vertical = 10.dp),
    onOpenFullScreen: () -> Unit,
    onOpenThemeGallery: () -> Unit,
    onOpenDeviceConnections: () -> Unit,
    onOpenBleSettings: () -> Unit,
    onOpenP2pScanner: () -> Unit,
    onRequestP2pPermissions: () -> Unit,
    onRequestLocation: () -> Unit,
    onOpenRidesTab: () -> Unit,
    onConfirmResetTrip: () -> Unit
) {
    val context = LocalContext.current
    val previewBmp by runtime.previewBitmap.collectAsState()
    val aspectRatio = remember(state.dashboardModel) {
        state.dashboardModel.width.toFloat() / state.dashboardModel.height.coerceAtLeast(1).toFloat()
    }
    // UI-01: 首页快捷主题栏支持热加载主题收藏与当前激活项直达
    val quickThemeDescriptors = remember(state.allThemeDescriptors, state.favoriteThemeIds, state.activeThemeSelection) {
        val all = state.allThemeDescriptors
        val favs = all.filter { state.favoriteThemeIds.contains(it.id) }
        val result = favs.take(8).toMutableList()
        if (result.size < 8) {
            for (d in all) {
                if (result.none { it.id == d.id }) {
                    result.add(d)
                    if (result.size >= 8) break
                }
            }
        }
        val activeDesc = all.firstOrNull { it.selection == state.activeThemeSelection }
        if (activeDesc != null && result.none { it.id == activeDesc.id }) {
            if (result.size >= 8) result[result.lastIndex] = activeDesc else result.add(activeDesc)
        }
        result.toList()
    }

    Column(
        modifier = Modifier
            .fillMaxSize()
            .verticalScroll(rememberScrollState())
            .padding(contentPadding),
        verticalArrangement = Arrangement.spacedBy(14.dp)
    ) {
        // 顶部设备连接状态胶囊（原车 BLE + 彦阳 BMS，点一下直达连接/电芯详情 Sheet）
        DeviceConnectionStatusCapsule(
            state = state,
            isZeeho = isZeeho,
            onClick = onOpenDeviceConnections
        )

        if (state.isStreamingToNinebot && state.streamStats.portConflictDetected) {
            Surface(
                shape = RoundedCornerShape(14.dp),
                color = Color(0xFFFF9500).copy(alpha = 0.14f),
                border = BorderStroke(1.dp, Color(0xFFFF9500).copy(alpha = 0.4f)),
                modifier = Modifier.fillMaxWidth()
            ) {
                Column(modifier = Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(10.dp)
                    ) {
                        Icon(Icons.Default.Warning, contentDescription = null, tint = Color(0xFFFF9500))
                        Column(modifier = Modifier.weight(1f)) {
                            Text("检测到投屏端口被占用", fontWeight = FontWeight.SemiBold, fontSize = 14.sp)
                            Text(
                                state.streamStats.portConflictMessage ?: "请彻底关闭后台官方「九号出行」App 后再重试。",
                                fontSize = 12.sp,
                                color = MaterialTheme.colorScheme.onSurfaceVariant
                            )
                        }
                    }
                    Button(
                        onClick = { runtime.retryExclusivePortRebind() },
                        colors = ButtonDefaults.buttonColors(containerColor = Color(0xFFFF9500)),
                        shape = RoundedCornerShape(10.dp),
                        modifier = Modifier.fillMaxWidth()
                    ) {
                        Text("一键重接管 5012/5013 端口", fontSize = 13.sp, fontWeight = FontWeight.SemiBold, color = Color.White)
                    }
                }
            }
        }

        if (state.isStreamingToNinebot && state.streamStats.unsupportedDashboardDetected) {
            val suggested = state.streamStats.suggestedDashboardModel
            Surface(
                shape = RoundedCornerShape(14.dp),
                color = MaterialTheme.colorScheme.error.copy(alpha = 0.14f),
                border = BorderStroke(1.dp, MaterialTheme.colorScheme.error.copy(alpha = 0.45f)),
                modifier = Modifier.fillMaxWidth()
            ) {
                Column(modifier = Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(10.dp)
                    ) {
                        Icon(Icons.Default.Warning, contentDescription = null, tint = MaterialTheme.colorScheme.error)
                        Column(modifier = Modifier.weight(1f)) {
                            Text("仪表尺寸不匹配", fontWeight = FontWeight.SemiBold, fontSize = 14.sp)
                            Text(
                                text = state.streamStats.unsupportedDashboardMessage
                                    ?: "检测到当前连接的仪表尺寸与所选型号不一致，请切换正确型号后继续投屏。",
                                fontSize = 12.sp,
                                color = MaterialTheme.colorScheme.onSurfaceVariant
                            )
                        }
                    }
                    if (suggested != null) {
                        Button(
                            onClick = { runtime.setDashboardModel(suggested) },
                            colors = ButtonDefaults.buttonColors(containerColor = MaterialTheme.colorScheme.error),
                            shape = RoundedCornerShape(10.dp),
                            modifier = Modifier.fillMaxWidth()
                        ) {
                            Text("一键切换为 ${suggested.displayName}", fontSize = 13.sp, fontWeight = FontWeight.SemiBold)
                        }
                    }
                }
            }
        }

        // 1. 实时仪表离屏渲染预览卡
        CustomSectionCard {
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically
            ) {
                Text(
                    text = "实时仪表预览",
                    fontWeight = FontWeight.SemiBold,
                    fontSize = 15.sp,
                    modifier = Modifier.weight(1f)
                )
                Text(
                    text = if (state.isStreamingToNinebot) {
                        String.format(Locale.US, "%.0f FPS · %.0f kbps", state.streamStats.currentFps, state.streamStats.currentKbps)
                    } else {
                        state.dashboardModel.displayName
                    },
                    fontSize = 12.sp,
                    color = if (state.isStreamingToNinebot) MaterialTheme.colorScheme.tertiary else MaterialTheme.colorScheme.primary,
                    fontFamily = FontFamily.Monospace
                )
            }
            Spacer(Modifier.height(10.dp))
            Box(
                modifier = Modifier
                    .fillMaxWidth()
                    .aspectRatio(aspectRatio)
                    .clip(RoundedCornerShape(12.dp))
                    .background(Color.Black)
                    .clickable { onOpenFullScreen() }
            ) {
                val bmp = previewBmp
                if (bmp != null && !bmp.isRecycled) {
                    Image(
                        bitmap = bmp.asImageBitmap(),
                        contentDescription = "仪表预览",
                        contentScale = ContentScale.Fit,
                        modifier = Modifier.fillMaxSize()
                    )
                }
                Row(
                    modifier = Modifier
                        .align(Alignment.TopStart)
                        .padding(8.dp)
                        .clip(CircleShape)
                        .background(Color.Black.copy(alpha = 0.6f))
                        .padding(horizontal = 9.dp, vertical = 4.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp)
                ) {
                    Box(
                        modifier = Modifier
                            .size(7.dp)
                            .clip(CircleShape)
                            .background(if (state.isStreamingToNinebot) Color(0xFF34C759) else Color.Gray)
                    )
                    Text(
                        text = if (state.isStreamingToNinebot) state.streamStats.statusText else "待机预览",
                        color = Color.White,
                        fontSize = 11.sp,
                        fontWeight = FontWeight.SemiBold,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis
                    )
                }
            }
        }

        // 2. 仪表主题快捷切换 + 全部画廊
        CustomSectionCard {
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically
            ) {
                Icon(
                    Icons.Default.Palette,
                    contentDescription = null,
                    tint = MaterialTheme.colorScheme.secondary,
                    modifier = Modifier.size(18.dp)
                )
                Spacer(Modifier.width(6.dp))
                Text("仪表主题", fontWeight = FontWeight.SemiBold, fontSize = 15.sp, modifier = Modifier.weight(1f))
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    modifier = Modifier.clickable { onOpenThemeGallery() }
                ) {
                    Text("全部画廊", fontSize = 13.sp, color = MaterialTheme.colorScheme.primary, fontWeight = FontWeight.Medium)
                    Icon(
                        Icons.AutoMirrored.Filled.KeyboardArrowRight,
                        contentDescription = null,
                        tint = MaterialTheme.colorScheme.primary,
                        modifier = Modifier.size(18.dp)
                    )
                }
            }
            Spacer(Modifier.height(10.dp))
            LazyRow(
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                contentPadding = PaddingValues(end = 4.dp)
            ) {
                items(quickThemeDescriptors, key = { it.id }) { desc ->
                    val selected = state.activeThemeSelection == desc.selection
                    FilterChip(
                        selected = selected,
                        onClick = { runtime.selectThemeSelection(desc.selection) },
                        label = {
                            Text(
                                text = desc.displayName,
                                fontSize = 12.sp,
                                fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Normal
                            )
                        }
                    )
                }
            }
            Spacer(Modifier.height(6.dp))
            HorizontalDivider(color = MaterialTheme.colorScheme.outline.copy(alpha = 0.35f))
            CustomToggleRow(
                title = "日间白底模式（全局画布）",
                checked = customState.dashboardLightModeEnabled,
                onCheckedChange = { customStore.setDashboardLightModeEnabled(it) }
            )
        }

        // 3. 一键投屏主按钮 + 连接方式切换与链接扫描
        val isAutoConnectingP2p = state.isAutoConnectingP2p && !state.isStreamingToNinebot
        val needsNinebotP2pSetup = !isZeeho &&
            state.linkMode == LinkMode.WIFI_DIRECT_P2P &&
            !state.p2pState.isGroupFormed
        Button(
            onClick = {
                if (state.isStreamingToNinebot || isAutoConnectingP2p) {
                    runtime.toggleNinebotStreaming()
                    return@Button
                }
                if (!state.hasFineLocationPermission) {
                    onRequestLocation()
                }
                if (needsNinebotP2pSetup) {
                    if (!NinebotP2pManager.hasPermissions(context)) {
                        onRequestP2pPermissions()
                        return@Button
                    }
                    if (state.p2pState.savedDashboard == null) {
                        onOpenP2pScanner()
                        return@Button
                    }
                }
                runtime.toggleNinebotStreaming()
            },
            modifier = Modifier
                .fillMaxWidth()
                .height(54.dp),
            shape = RoundedCornerShape(16.dp),
            colors = ButtonDefaults.buttonColors(
                containerColor = when {
                    state.isStreamingToNinebot -> MaterialTheme.colorScheme.error
                    isAutoConnectingP2p -> Color(0xFFFF9500)
                    else -> MaterialTheme.colorScheme.primary
                }
            )
        ) {
            if (isAutoConnectingP2p) {
                CircularProgressIndicator(
                    color = Color.White,
                    strokeWidth = 2.dp,
                    modifier = Modifier.size(18.dp)
                )
                Spacer(Modifier.width(8.dp))
                Text(
                    text = "正在连接仪表…（点击取消）",
                    fontSize = 15.sp,
                    fontWeight = FontWeight.SemiBold,
                    color = Color.White
                )
            } else {
                Icon(
                    imageVector = if (state.isStreamingToNinebot) Icons.Default.Stop else Icons.Default.PlayArrow,
                    contentDescription = null
                )
                Spacer(Modifier.width(8.dp))
                Text(
                    text = if (state.isStreamingToNinebot) "停止投屏" else "开始投屏到仪表",
                    fontSize = 16.sp,
                    fontWeight = FontWeight.SemiBold
                )
            }
        }

        if (!isZeeho) {
            CustomSectionCard {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Text("投屏连接方式", fontWeight = FontWeight.SemiBold, fontSize = 14.sp, modifier = Modifier.weight(1f))
                    Text(
                        text = when {
                            state.linkMode == LinkMode.WIFI_MANUAL_IP -> "目标 ${state.manualTargetIp.ifBlank { "192.168.1.1" }}"
                            state.p2pState.isGroupFormed -> "已直连 ${state.p2pState.connectedDeviceName ?: "仪表"}"
                            state.p2pState.savedDashboard != null -> "待重连 ${state.p2pState.savedDashboard.name}"
                            else -> "未配对直连仪表"
                        },
                        fontSize = 11.5.sp,
                        color = if (state.linkMode == LinkMode.WIFI_MANUAL_IP || state.p2pState.isGroupFormed) {
                            MaterialTheme.colorScheme.tertiary
                        } else {
                            MaterialTheme.colorScheme.onSurfaceVariant
                        }
                    )
                }
                Spacer(Modifier.height(8.dp))
                Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    LinkMode.entries.forEach { mode ->
                        FilterChip(
                            selected = state.linkMode == mode,
                            onClick = { runtime.setLinkMode(mode) },
                            label = { Text(mode.displayName, fontSize = 12.sp, maxLines = 1) },
                            modifier = Modifier.weight(1f)
                        )
                    }
                }
                if (state.linkMode == LinkMode.WIFI_DIRECT_P2P) {
                    Spacer(Modifier.height(8.dp))
                    OutlinedButton(
                        onClick = onOpenP2pScanner,
                        modifier = Modifier.fillMaxWidth(),
                        shape = RoundedCornerShape(12.dp)
                    ) {
                        Icon(Icons.Default.WifiTethering, contentDescription = null, modifier = Modifier.size(18.dp))
                        Spacer(Modifier.width(6.dp))
                        Text(
                            text = if (state.p2pState.connectedDeviceName != null) {
                                "已连仪表 P2P：${state.p2pState.connectedDeviceName}（重扫）"
                            } else {
                                "扫描附近九号仪表（Wi-Fi Direct）"
                            },
                            fontSize = 13.sp
                        )
                    }
                    if (state.p2pState.isGroupFormed && !state.p2pState.isVerifiedNinebotGo) {
                        Spacer(Modifier.height(6.dp))
                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            verticalAlignment = Alignment.CenterVertically
                        ) {
                            Text(
                                text = "当前 P2P 设备未识别为九号仪表，请确认后点击信任。",
                                fontSize = 11.5.sp,
                                color = Color(0xFFFF9500),
                                modifier = Modifier.weight(1f)
                            )
                            TextButton(onClick = { runtime.trustCurrentP2pGroup() }) {
                                Text("信任并允许推流", fontSize = 12.sp, fontWeight = FontWeight.SemiBold)
                            }
                        }
                    }
                } else {
                    Spacer(Modifier.height(4.dp))
                    Text(
                        text = "请先在系统 Wi-Fi 中连接仪表热点，再点上方「开始投屏到仪表」。",
                        fontSize = 11.5.sp,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                }
            }
        }

        // 4. 4 宫格状态与遥测总览
        val speedText = when {
            state.bleState.isConnected && state.bleTelemetry.speedKmh != null -> {
                val calibrated = (state.bleTelemetry.speedKmh ?: 0.0) * customState.hallSpeedMultiplier
                String.format(Locale.US, "%.1f", dashboardDisplaySpeedKmh(calibrated, state.maxScaleKmh))
            }
            state.isDemoMode -> "模拟中"
            else -> "--"
        }
        val powerText = if (state.bleState.isConnected && state.bleTelemetry.powerWatts != null) {
            "${(state.bleTelemetry.powerWatts ?: 0.0).roundToInt()} W"
        } else {
            "--"
        }
        val sourceText = when {
            state.isDemoMode -> "模拟骑行"
            state.bleState.isConnected && state.preferBleTelemetry ->
                String.format(Locale.US, "原车霍尔 ×%.3f", customState.hallSpeedMultiplier)
            else -> "GPS + IMU"
        }

        Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            MetricTileCard(
                title = "当前车速",
                value = speedText,
                unit = "km/h",
                icon = Icons.Default.Speed,
                tint = MaterialTheme.colorScheme.primary,
                modifier = Modifier.weight(1f)
            )
            MetricTileCard(
                title = "实时功率",
                value = powerText,
                unit = "",
                icon = Icons.Default.Bolt,
                tint = Color(0xFFFF9500),
                modifier = Modifier.weight(1f)
            )
        }
        Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            MetricTileCard(
                title = "测速来源",
                value = sourceText,
                unit = "",
                icon = Icons.Default.Navigation,
                tint = Color(0xFF00B894),
                modifier = Modifier.weight(1f)
            )
            MetricTileCard(
                title = "底图源",
                value = customState.mapTileProvider.shortTitle,
                unit = "",
                icon = Icons.Default.Map,
                tint = MaterialTheme.colorScheme.secondary,
                modifier = Modifier.weight(1f)
            )
        }

        // 5. 骑行记录异常/待恢复提示卡（常规入口已移至底栏「骑行」Tab，仅在有待恢复草稿或保存异常时显示）
        val pendingRecoveryCount = customState.recoverableTripDrafts.size + customState.pendingFailedTrips.size
        if (pendingRecoveryCount > 0 || customState.tripPersistenceErrorMessage != null) {
            Card(
                modifier = Modifier
                    .fillMaxWidth()
                    .clickable { onOpenRidesTab() },
                shape = RoundedCornerShape(16.dp),
                colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surface)
            ) {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(14.dp),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Icon(
                        Icons.Default.History,
                        contentDescription = null,
                        tint = Color(0xFFFF9500),
                        modifier = Modifier.size(22.dp)
                    )
                    Spacer(Modifier.width(10.dp))
                    Column(modifier = Modifier.weight(1f)) {
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(8.dp)
                        ) {
                            Text("骑行记录待处理", fontWeight = FontWeight.SemiBold, fontSize = 15.sp)
                            if (pendingRecoveryCount > 0) {
                                Surface(
                                    shape = RoundedCornerShape(999.dp),
                                    color = Color(0xFFFF9500).copy(alpha = 0.18f)
                                ) {
                                    Text(
                                        text = "$pendingRecoveryCount 项待处理",
                                        fontSize = 10.sp,
                                        fontWeight = FontWeight.SemiBold,
                                        color = Color(0xFFFF9500),
                                        modifier = Modifier.padding(horizontal = 7.dp, vertical = 2.dp)
                                    )
                                }
                            }
                        }
                        Text(
                            text = if (pendingRecoveryCount > 0) {
                                "发现 ${customState.recoverableTripDrafts.size} 条可恢复草稿、${customState.pendingFailedTrips.size} 条待重试保存行程，点击查看"
                            } else {
                                customState.tripPersistenceErrorMessage ?: "行程存储异常，点击前往「骑行」查看"
                            },
                            fontSize = 12.sp,
                            color = Color(0xFFFF9500)
                        )
                    }
                    Icon(
                        Icons.AutoMirrored.Filled.KeyboardArrowRight,
                        contentDescription = null,
                        tint = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                }
            }
        }

        // 5. 快捷控制分组卡
        val is25Mode = state.maxScaleKmh == 25.0
        val displayDelaySec = NitroBoostConfig.clampStrobeDelay(state.nitroStrobeDelaySec)
        val strobeBadge = when {
            NitroBoostConfig.isInfiniteStrobeDelay(displayDelaySec) -> "仅爆闪 ∞"
            displayDelaySec <= 0.01 -> "0s 瞬入"
            else -> String.format(Locale.US, "%.1fs", displayDelaySec)
        }
        val strobePresets = listOf(
            "0s 瞬入" to 0.0,
            "1.0s" to 1.0,
            "2.0s" to 2.0,
            "仅爆闪 ∞" to NitroBoostConfig.INFINITE_STROBE_DELAY_SEC
        )
        CustomSectionCard {
            Text("快捷控制", fontWeight = FontWeight.SemiBold, fontSize = 15.sp)
            Spacer(Modifier.height(8.dp))
            CustomToggleRow(
                title = "模拟骑行预览",
                checked = state.isDemoMode,
                onCheckedChange = { runtime.setDemoMode(it) }
            )
            HorizontalDivider(color = MaterialTheme.colorScheme.outline.copy(alpha = 0.4f))
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(vertical = 8.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                Text("25 码模式", fontSize = 14.sp, modifier = Modifier.weight(1f))
                Surface(
                    shape = RoundedCornerShape(999.dp),
                    color = if (is25Mode) Color(0xFFFF9500) else MaterialTheme.colorScheme.surfaceVariant,
                    modifier = Modifier
                        .clip(RoundedCornerShape(999.dp))
                        .clickable {
                            runtime.setMaxScaleKmh(customStore.toggled25ModeScale(state.maxScaleKmh))
                        }
                ) {
                    Text(
                        text = if (is25Mode) "25 码封顶" else "常规 (${state.maxScaleKmh.roundToInt()} km/h)",
                        fontSize = 12.sp,
                        fontWeight = FontWeight.SemiBold,
                        fontFamily = FontFamily.Monospace,
                        color = if (is25Mode) Color.White else MaterialTheme.colorScheme.onSurface,
                        modifier = Modifier.padding(horizontal = 12.dp, vertical = 6.dp)
                    )
                }
            }
            HorizontalDivider(color = MaterialTheme.colorScheme.outline.copy(alpha = 0.4f))
            CustomToggleRow(
                title = "氮气加速特效",
                checked = state.nitroEnabled,
                onCheckedChange = { runtime.setNitroEnabled(it) }
            )
            Spacer(Modifier.height(4.dp))
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically
            ) {
                Text(
                    text = "爆闪延迟",
                    fontSize = 12.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.weight(1f)
                )
                StatusPill(
                    text = strobeBadge,
                    tint = if (state.nitroEnabled) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurfaceVariant
                )
            }
            Spacer(Modifier.height(6.dp))
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(6.dp)
            ) {
                strobePresets.forEach { (label, presetValue) ->
                    val isInfinitePreset = NitroBoostConfig.isInfiniteStrobeDelay(presetValue)
                    val isSelected = state.nitroEnabled && if (isInfinitePreset) {
                        NitroBoostConfig.isInfiniteStrobeDelay(displayDelaySec)
                    } else {
                        !NitroBoostConfig.isInfiniteStrobeDelay(displayDelaySec) && abs(displayDelaySec - presetValue) < 0.05
                    }
                    Surface(
                        shape = RoundedCornerShape(999.dp),
                        color = if (isSelected) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.surfaceVariant,
                        modifier = Modifier
                            .weight(1f)
                            .clip(RoundedCornerShape(999.dp))
                            .clickable {
                                if (!state.nitroEnabled) {
                                    runtime.setNitroEnabled(true)
                                }
                                runtime.setNitroStrobeDelaySec(presetValue)
                            }
                    ) {
                        Box(
                            contentAlignment = Alignment.Center,
                            modifier = Modifier.padding(vertical = 7.dp, horizontal = 4.dp)
                        ) {
                            Text(
                                text = label,
                                fontSize = 11.sp,
                                fontWeight = if (isSelected) FontWeight.SemiBold else FontWeight.Medium,
                                color = if (isSelected) MaterialTheme.colorScheme.onPrimary else MaterialTheme.colorScheme.onSurface,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis
                            )
                        }
                    }
                }
            }
            Spacer(Modifier.height(10.dp))
            Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                if (!isZeeho) {
                    OutlinedButton(
                        onClick = onOpenBleSettings,
                        modifier = Modifier.weight(1f),
                        shape = RoundedCornerShape(10.dp)
                    ) {
                        Icon(Icons.Default.Bluetooth, contentDescription = null, modifier = Modifier.size(16.dp))
                        Spacer(Modifier.width(4.dp))
                        Text("原车蓝牙", fontSize = 13.sp)
                    }
                }
                OutlinedButton(
                    onClick = onConfirmResetTrip,
                    modifier = Modifier.weight(1f),
                    shape = RoundedCornerShape(10.dp)
                ) {
                    Icon(Icons.Default.RestartAlt, contentDescription = null, modifier = Modifier.size(16.dp))
                    Spacer(Modifier.width(4.dp))
                    Text("清零行程", fontSize = 13.sp)
                }
            }
        }
        Spacer(Modifier.height(8.dp))
    }
}

// ============================================================================
// Tab 2: 导航（高清高德 scale=2 瓦片底图切换 + 上游导航入口）
// ============================================================================

@Composable
private fun NavigationTabContent(
    runtime: DashboardRuntime,
    state: DashboardUiState,
    customState: CustomFeatureUiState,
    customStore: CustomFeatureStore,
    contentPadding: PaddingValues = PaddingValues(horizontal = 16.dp, vertical = 10.dp),
    onOpenNavigationSheet: () -> Unit,
    onRequestLocation: () -> Unit
) {
    val navActive = state.navHudState.status == NavigationStatus.NAVIGATING ||
        state.navHudState.status == NavigationStatus.PLANNING ||
        state.navHudState.status == NavigationStatus.REROUTING

    Column(
        modifier = Modifier
            .fillMaxSize()
            .verticalScroll(rememberScrollState())
            .padding(contentPadding),
        verticalArrangement = Arrangement.spacedBy(14.dp)
    ) {
        // 0. 导航到达电量预测卡（零侵入挂载在导航 Tab 顶部，不改动上游 NavigationSheet）
        NavigationEnergyCard(
            state = state,
            customStore = customStore
        )

        // 1. 高清底图源切换卡
        CustomSectionCard {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Icon(Icons.Default.Map, contentDescription = null, tint = MaterialTheme.colorScheme.primary, modifier = Modifier.size(18.dp))
                Spacer(Modifier.width(6.dp))
                Text("高清导航底图方案", fontWeight = FontWeight.SemiBold, fontSize = 15.sp)
            }
            Spacer(Modifier.height(8.dp))
            Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                MapTileProviderMode.entries.forEach { mode ->
                    val selected = customState.mapTileProvider == mode
                    FilterChip(
                        selected = selected,
                        onClick = { customStore.setMapTileProvider(mode) },
                        label = { Text(mode.title, fontSize = 12.sp) },
                        modifier = Modifier.weight(1f)
                    )
                }
            }
            Spacer(Modifier.height(6.dp))
            Text(
                text = "「高清高德瓦片 (2x)」采用 512px 视网膜瓦片拼接，2× 清晰度且免高德静态图配额；拉取失败时自动回退原版静态图。",
                fontSize = 12.sp,
                color = MaterialTheme.colorScheme.onSurfaceVariant
            )
        }

        // 2. 目的地搜索与导航控制卡
        CustomSectionCard {
            Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth()) {
                Text("高德骑行导航", fontWeight = FontWeight.SemiBold, fontSize = 15.sp, modifier = Modifier.weight(1f))
                Text(
                    text = if (state.amapKeyConfigured) "Key 已就绪" else "需配置高德 Key",
                    fontSize = 12.sp,
                    color = if (state.amapKeyConfigured) MaterialTheme.colorScheme.tertiary else Color(0xFFFF9500)
                )
            }
            Spacer(Modifier.height(10.dp))
            Button(
                onClick = onOpenNavigationSheet,
                modifier = Modifier.fillMaxWidth(),
                shape = RoundedCornerShape(12.dp)
            ) {
                Icon(Icons.Default.Search, contentDescription = null)
                Spacer(Modifier.width(8.dp))
                Text(if (navActive) "查看路线 / 更改目的地" else "搜索目的地与路线规划", fontWeight = FontWeight.SemiBold)
            }

            if (navActive) {
                Spacer(Modifier.height(10.dp))
                Surface(
                    shape = RoundedCornerShape(10.dp),
                    color = MaterialTheme.colorScheme.primaryContainer.copy(alpha = 0.45f),
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Column(modifier = Modifier.padding(12.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                        Text(
                            text = "正在前往：${state.navHudState.destinationName.ifBlank { "目的地" }}",
                            fontWeight = FontWeight.SemiBold,
                            fontSize = 14.sp
                        )
                        Text(
                            text = state.navHudState.instructionText.ifBlank { "按当前路线骑行" },
                            fontSize = 12.sp,
                            color = MaterialTheme.colorScheme.onSurfaceVariant
                        )
                    }
                }
                Spacer(Modifier.height(8.dp))
                Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    OutlinedButton(
                        onClick = { runtime.selectTheme(DashboardTheme.NAV_HUD) },
                        modifier = Modifier.weight(1f)
                    ) {
                        Text("切换导航主题", fontSize = 12.sp)
                    }
                    Button(
                        onClick = { runtime.stopNavigation() },
                        colors = ButtonDefaults.buttonColors(containerColor = MaterialTheme.colorScheme.error),
                        modifier = Modifier.weight(1f)
                    ) {
                        Text("结束导航", fontSize = 12.sp)
                    }
                }
            }
        }

        // 3. 导航偏好设置卡
        CustomSectionCard {
            Text("导航显示与出行方式", fontWeight = FontWeight.SemiBold, fontSize = 15.sp)
            Spacer(Modifier.height(8.dp))
            Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                NavigationTravelMode.entries.forEach { mode ->
                    FilterChip(
                        selected = state.navTravelMode == mode,
                        onClick = { runtime.setNavTravelMode(mode) },
                        label = { Text(mode.shortLabel, fontSize = 12.sp) },
                        modifier = Modifier.weight(1f)
                    )
                }
            }
            Spacer(Modifier.height(6.dp))
            CustomToggleRow(
                title = "导航暗黑路网底图",
                checked = state.navDarkMapBackdropEnabled,
                onCheckedChange = { runtime.setNavDarkMapBackdropEnabled(it) }
            )
            HorizontalDivider(color = MaterialTheme.colorScheme.outline.copy(alpha = 0.4f))
            CustomToggleRow(
                title = "简洁转向导航模式",
                checked = state.navSimpleModeEnabled,
                onCheckedChange = { runtime.setNavSimpleModeEnabled(it) }
            )
        }

        // 4. 最近目的地快捷发起
        if (state.navRecentDestinations.isNotEmpty()) {
            CustomSectionCard {
                Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth()) {
                    Text("最近目的地", fontWeight = FontWeight.SemiBold, fontSize = 15.sp, modifier = Modifier.weight(1f))
                    TextButton(onClick = { runtime.clearRecentNavDestinations() }) {
                        Text("清空", fontSize = 12.sp)
                    }
                }
                state.navRecentDestinations.take(5).forEachIndexed { idx, poi ->
                    if (idx > 0) HorizontalDivider(color = MaterialTheme.colorScheme.outline.copy(alpha = 0.35f))
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clickable {
                                if (!state.hasFineLocationPermission) onRequestLocation()
                                runtime.startNavigation(poi, autoSwitchTheme = true)
                            }
                            .padding(vertical = 10.dp),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Column(modifier = Modifier.weight(1f)) {
                            Text(poi.name, fontWeight = FontWeight.Medium, fontSize = 14.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
                            if (poi.address.isNotBlank()) {
                                Text(poi.address, fontSize = 12.sp, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1, overflow = TextOverflow.Ellipsis)
                            }
                        }
                        Icon(
                            Icons.AutoMirrored.Filled.KeyboardArrowRight,
                            contentDescription = null,
                            tint = MaterialTheme.colorScheme.onSurfaceVariant
                        )
                    }
                }
            }
        }
        Spacer(Modifier.height(8.dp))
    }
}

// ============================================================================
// Tab 3: 连接（九号原车蓝牙 + 彦阳智能 BMS；隐藏外接控制器入口）
// ============================================================================

@Composable
private fun ConnectTabContent(
    runtime: DashboardRuntime,
    state: DashboardUiState,
    isZeeho: Boolean,
    onOpenBleSettings: () -> Unit,
    onToggleBle: () -> Unit,
    onOpenBatterySettings: () -> Unit,
    onOpenYYBMSHealth: () -> Unit,
    onToggleBms: () -> Unit
) {
    Column(
        modifier = Modifier
            .fillMaxSize()
            .verticalScroll(rememberScrollState())
            .padding(horizontal = 16.dp, vertical = 10.dp),
        verticalArrangement = Arrangement.spacedBy(14.dp)
    ) {
        if (!isZeeho) {
            CustomSectionCard {
                Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth()) {
                    Icon(
                        Icons.Default.Bluetooth,
                        contentDescription = null,
                        tint = if (state.bleState.isConnected) MaterialTheme.colorScheme.tertiary else MaterialTheme.colorScheme.primary
                    )
                    Spacer(Modifier.width(8.dp))
                    Column(modifier = Modifier.weight(1f)) {
                        Text("九号原车蓝牙", fontWeight = FontWeight.SemiBold, fontSize = 16.sp)
                        Text(
                            text = state.bleState.statusText,
                            fontSize = 12.sp,
                            color = if (state.bleState.isConnected) MaterialTheme.colorScheme.tertiary else MaterialTheme.colorScheme.onSurfaceVariant
                        )
                    }
                    StatusPill(
                        text = if (state.bleState.isConnected) "已连接" else if (state.isBleActive) "连接中" else "未连接",
                        tint = if (state.bleState.isConnected) MaterialTheme.colorScheme.tertiary else MaterialTheme.colorScheme.onSurfaceVariant
                    )
                }
                Spacer(Modifier.height(10.dp))
                val bleCredsSummary = state.bleCredentials?.let {
                    "已保存 SN：${it.normalizedSN}（${it.protocolKind.name}）"
                } ?: "尚未绑定九号车辆（支持一键配对或离线 Hex 密钥）"
                Text(
                    text = bleCredsSummary,
                    fontSize = 12.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
                Spacer(Modifier.height(10.dp))
                Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    Button(
                        onClick = onToggleBle,
                        modifier = Modifier.weight(1f),
                        colors = ButtonDefaults.buttonColors(
                            containerColor = if (state.isBleActive) MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.primary
                        )
                    ) {
                        Text(if (state.isBleActive) "断开蓝牙" else "连接九号蓝牙", fontSize = 13.sp)
                    }
                    OutlinedButton(
                        onClick = onOpenBleSettings,
                        modifier = Modifier.weight(1f)
                    ) {
                        Text("配对与密钥设置", fontSize = 13.sp)
                    }
                }
            }
        }

        // 彦阳智能 BMS / 电池管理
        CustomSectionCard {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .clickable { onOpenYYBMSHealth() }
            ) {
                Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth()) {
                    Icon(
                        Icons.Default.BatteryChargingFull,
                        contentDescription = null,
                        tint = if (state.bmsState.isConnected) Color(0xFF00B894) else MaterialTheme.colorScheme.primary
                    )
                    Spacer(Modifier.width(8.dp))
                    Column(modifier = Modifier.weight(1f)) {
                        Text("彦阳 BMS 智能电池", fontWeight = FontWeight.SemiBold, fontSize = 16.sp)
                        Text(
                            text = state.bmsState.statusText,
                            fontSize = 12.sp,
                            color = if (state.bmsState.isConnected) Color(0xFF00B894) else MaterialTheme.colorScheme.onSurfaceVariant
                        )
                    }
                    StatusPill(
                        text = if (state.bmsState.isConnected) "已连接" else if (state.isBmsActive) "连接中" else "未连接",
                        tint = if (state.bmsState.isConnected) Color(0xFF00B894) else MaterialTheme.colorScheme.onSurfaceVariant
                    )
                    Spacer(Modifier.width(4.dp))
                    Icon(
                        Icons.AutoMirrored.Filled.KeyboardArrowRight,
                        contentDescription = "查看健康详情",
                        tint = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                }
                Spacer(Modifier.height(10.dp))
                val bmsTel = state.bmsTelemetry
                val bmsSummary = if (state.bmsState.isConnected && bmsTel.packVoltageVolts != null) {
                    val socStr = bmsTel.socPercent?.let { "$it%" } ?: "--%"
                    val voltStr = String.format(Locale.US, "%.1fV", bmsTel.packVoltageVolts)
                    val deltaStr = bmsTel.deltaCellMillivolts?.let { "压差 ${it}mV" } ?: "点击查看逐串压差"
                    "电量 $socStr · 电压 $voltStr · $deltaStr（点击进入深度健康页）"
                } else {
                    "协议已锁定：彦阳 BMS · 点击查看逐串电芯电压、实时压差、温感与本趟极值"
                }
                Text(
                    text = bmsSummary,
                    fontSize = 12.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
            }
            Spacer(Modifier.height(10.dp))
            Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                Button(
                    onClick = onToggleBms,
                    modifier = Modifier.weight(1f),
                    colors = ButtonDefaults.buttonColors(
                        containerColor = if (state.isBmsActive) MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.primary
                    )
                ) {
                    Text(if (state.isBmsActive) "断开 BMS" else "连接彦阳 BMS", fontSize = 13.sp)
                }
                OutlinedButton(
                    onClick = onOpenBatterySettings,
                    modifier = Modifier.weight(1f)
                ) {
                    Text("扫描与电池设置", fontSize = 13.sp)
                }
            }
        }
        Spacer(Modifier.height(8.dp))
    }
}

@Composable
private fun StatusPill(text: String, tint: Color) {
    Surface(
        shape = RoundedCornerShape(999.dp),
        color = tint.copy(alpha = 0.14f)
    ) {
        Text(
            text = text,
            fontSize = 11.sp,
            fontWeight = FontWeight.SemiBold,
            color = tint,
            modifier = Modifier.padding(horizontal = 10.dp, vertical = 4.dp)
        )
    }
}

@Composable
private fun DeviceConnectionStatusCapsule(
    state: DashboardUiState,
    isZeeho: Boolean,
    onClick: () -> Unit
) {
    val bleConnected = state.bleState.isConnected
    val bmsConnected = state.bmsState.isConnected
    val anyConnected = (!isZeeho && bleConnected) || bmsConnected
    val bmsSoc = state.bmsTelemetry.socPercent
    val connectedGreen = Color(0xFF00B894)
    val connectingOrange = Color(0xFFFF9500)
    val idleGray = MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = 0.55f)
    val bleDotColor = when {
        bleConnected -> connectedGreen
        state.isBleActive -> connectingOrange
        else -> idleGray
    }
    val bleLabel = when {
        bleConnected -> "原车蓝牙已连"
        state.isBleActive -> "原车蓝牙连接中"
        else -> "原车蓝牙未连"
    }
    val bmsDotColor = when {
        bmsConnected -> connectedGreen
        state.isBmsActive -> connectingOrange
        else -> idleGray
    }
    val bmsLabel = when {
        bmsConnected && bmsSoc != null -> "彦阳 BMS ${bmsSoc}%"
        bmsConnected -> "彦阳 BMS 在线"
        state.isBmsActive -> "彦阳 BMS 连接中"
        else -> "彦阳 BMS 未连"
    }
    val fontScale = LocalDensity.current.fontScale.coerceAtLeast(1f)

    Surface(
        onClick = onClick,
        shape = RoundedCornerShape(20.dp),
        color = MaterialTheme.colorScheme.surface,
        tonalElevation = 1.dp,
        border = BorderStroke(
            width = 1.dp,
            color = if (anyConnected) {
                connectedGreen.copy(alpha = 0.45f)
            } else {
                MaterialTheme.colorScheme.outline.copy(alpha = 0.45f)
            }
        ),
        modifier = Modifier.fillMaxWidth()
    ) {
        BoxWithConstraints(modifier = Modifier.fillMaxWidth()) {
            val effectiveWidthDp = maxWidth.value / fontScale
            val useTwoLineLayout = !isZeeho && (maxWidth < 340.dp || fontScale > 1.1f || effectiveWidthDp < 340f)

            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 14.dp, vertical = 10.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(10.dp)
            ) {
                if (useTwoLineLayout) {
                    Column(
                        modifier = Modifier.weight(1f),
                        verticalArrangement = Arrangement.spacedBy(4.dp)
                    ) {
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(6.dp)
                        ) {
                            Box(
                                modifier = Modifier
                                    .size(8.dp)
                                    .clip(CircleShape)
                                    .background(bleDotColor)
                            )
                            Text(
                                text = bleLabel,
                                fontSize = 12.sp,
                                fontWeight = FontWeight.Medium,
                                color = if (bleConnected) MaterialTheme.colorScheme.onSurface else MaterialTheme.colorScheme.onSurfaceVariant,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis
                            )
                        }
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(6.dp)
                        ) {
                            Box(
                                modifier = Modifier
                                    .size(8.dp)
                                    .clip(CircleShape)
                                    .background(bmsDotColor)
                            )
                            Text(
                                text = bmsLabel,
                                fontSize = 12.sp,
                                fontWeight = FontWeight.Medium,
                                color = if (bmsConnected) MaterialTheme.colorScheme.onSurface else MaterialTheme.colorScheme.onSurfaceVariant,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis
                            )
                        }
                    }
                } else {
                    if (!isZeeho) {
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(5.dp)
                        ) {
                            Box(
                                modifier = Modifier
                                    .size(8.dp)
                                    .clip(CircleShape)
                                    .background(bleDotColor)
                            )
                            Text(
                                text = bleLabel,
                                fontSize = 12.sp,
                                fontWeight = FontWeight.Medium,
                                color = if (bleConnected) MaterialTheme.colorScheme.onSurface else MaterialTheme.colorScheme.onSurfaceVariant,
                                maxLines = 1,
                                softWrap = false
                            )
                        }
                        Text(
                            text = "·",
                            fontSize = 12.sp,
                            color = MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = 0.5f)
                        )
                    }

                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(5.dp),
                        modifier = Modifier.weight(1f)
                    ) {
                        Box(
                            modifier = Modifier
                                .size(8.dp)
                                .clip(CircleShape)
                                .background(bmsDotColor)
                        )
                        Text(
                            text = bmsLabel,
                            fontSize = 12.sp,
                            fontWeight = FontWeight.Medium,
                            color = if (bmsConnected) MaterialTheme.colorScheme.onSurface else MaterialTheme.colorScheme.onSurfaceVariant,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis
                        )
                    }
                }

                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(2.dp)
                ) {
                    Text(
                        text = "设备连接",
                        fontSize = 12.sp,
                        fontWeight = FontWeight.SemiBold,
                        color = MaterialTheme.colorScheme.primary,
                        maxLines = 1,
                        softWrap = false
                    )
                    Icon(
                        imageVector = Icons.AutoMirrored.Filled.KeyboardArrowRight,
                        contentDescription = "打开设备连接",
                        tint = MaterialTheme.colorScheme.primary,
                        modifier = Modifier.size(16.dp)
                    )
                }
            }
        }
    }
}

// ============================================================================
// Tab 4: 设置（设备连接主入口 / 外观与白底 / 速度矫正 / 地图清晰度 / 投屏与蓝牙）
// ============================================================================

@Composable
private fun SettingsTabContent(
    runtime: DashboardRuntime,
    state: DashboardUiState,
    customState: CustomFeatureUiState,
    customStore: CustomFeatureStore,
    isZeeho: Boolean,
    contentPadding: PaddingValues = PaddingValues(horizontal = 16.dp, vertical = 10.dp),
    onOpenDeviceConnections: () -> Unit,
    onOpenBleSettings: () -> Unit,
    onRequestBackgroundLocation: () -> Unit,
    onOpenBatteryOptimization: () -> Unit,
    onCopyText: (String, String) -> Unit,
    onShareLogsFile: () -> Unit
) {
    var showDiagnosticLogs by rememberSaveable { mutableStateOf(false) }
    Column(
        modifier = Modifier
            .fillMaxSize()
            .verticalScroll(rememberScrollState())
            .padding(contentPadding),
        verticalArrangement = Arrangement.spacedBy(14.dp)
    ) {
        // 0. 设备连接主入口（原车蓝牙 / 彦阳 BMS）
        Card(
            modifier = Modifier
                .fillMaxWidth()
                .clickable { onOpenDeviceConnections() },
            shape = RoundedCornerShape(16.dp),
            colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surface),
            elevation = CardDefaults.cardElevation(defaultElevation = 0.dp),
            border = BorderStroke(1.dp, MaterialTheme.colorScheme.primary.copy(alpha = 0.35f))
        ) {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(14.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                Surface(
                    shape = CircleShape,
                    color = MaterialTheme.colorScheme.primary.copy(alpha = 0.14f),
                    modifier = Modifier.size(40.dp)
                ) {
                    Box(contentAlignment = Alignment.Center) {
                        Icon(
                            imageVector = Icons.Default.Bluetooth,
                            contentDescription = null,
                            tint = MaterialTheme.colorScheme.primary,
                            modifier = Modifier.size(22.dp)
                        )
                    }
                }
                Spacer(Modifier.width(12.dp))
                Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                    Text("原车蓝牙与彦阳 BMS", fontWeight = FontWeight.SemiBold, fontSize = 16.sp)
                    val bleLabel = when {
                        isZeeho -> null
                        state.bleState.isConnected -> "原车蓝牙已连"
                        state.isBleActive -> "原车蓝牙连接中"
                        else -> "原车蓝牙未连"
                    }
                    val bmsLabel = when {
                        state.bmsState.isConnected -> {
                            val soc = state.bmsTelemetry.socPercent?.let { " $it%" } ?: " 在线"
                            "彦阳 BMS$soc"
                        }
                        state.isBmsActive -> "彦阳 BMS 连接中"
                        else -> "彦阳 BMS 未连"
                    }
                    Text(
                        text = listOfNotNull(bleLabel, bmsLabel).joinToString(" · "),
                        fontSize = 12.sp,
                        color = if (state.bleState.isConnected || state.bmsState.isConnected) {
                            Color(0xFF00B894)
                        } else {
                            MaterialTheme.colorScheme.onSurfaceVariant
                        }
                    )
                    Text(
                        text = "配对车辆、修改密钥、连接彦阳 BMS 与查看逐串电芯详情",
                        fontSize = 11.5.sp,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                }
                Icon(
                    imageVector = Icons.AutoMirrored.Filled.KeyboardArrowRight,
                    contentDescription = "进入设备连接",
                    tint = MaterialTheme.colorScheme.onSurfaceVariant
                )
            }
        }

        // 1. 外观与仪表
        CustomSectionCard {
            Text("外观与仪表", fontWeight = FontWeight.SemiBold, fontSize = 15.sp)
            Spacer(Modifier.height(8.dp))
            CustomToggleRow(
                title = "日间白底模式（全部主题全局生效）",
                checked = customState.dashboardLightModeEnabled,
                onCheckedChange = { customStore.setDashboardLightModeEnabled(it) }
            )
            Text(
                text = "开启后 27 套暗色主题自动切换高对比度日间白底，并同步切换九号 TFT 状态栏字体为深色。",
                fontSize = 12.sp,
                color = MaterialTheme.colorScheme.onSurfaceVariant
            )
            Spacer(Modifier.height(6.dp))
            HorizontalDivider(color = MaterialTheme.colorScheme.outline.copy(alpha = 0.35f))
            CustomToggleRow(
                title = "实时功率波形与能耗浮窗",
                checked = customState.powerWaveformOverlayEnabled,
                onCheckedChange = { customStore.setPowerWaveformOverlayEnabled(it) }
            )
            Text(
                text = "在所有主题右下安全区叠加近 15 秒功率波形、滑动 Wh/km 与动态续航，0 改动主题源码。",
                fontSize = 12.sp,
                color = MaterialTheme.colorScheme.onSurfaceVariant
            )
            Spacer(Modifier.height(6.dp))
            HorizontalDivider(color = MaterialTheme.colorScheme.outline.copy(alpha = 0.35f))
            CustomToggleRow(
                title = "投屏显示导航到达电量",
                checked = customState.navigationEnergyOverlayEnabled,
                onCheckedChange = { customStore.setNavigationEnergyOverlayEnabled(it) }
            )
            Text(
                text = "导航进行中在仪表右上安全区叠加预计到达剩余电量胶囊，关闭后仅在手机导航页展示。",
                fontSize = 12.sp,
                color = MaterialTheme.colorScheme.onSurfaceVariant
            )
            Spacer(Modifier.height(6.dp))
            HorizontalDivider(color = MaterialTheme.colorScheme.outline.copy(alpha = 0.35f))
            CustomToggleRow(
                title = "电池 & 胎压主动安全告警条",
                checked = customState.safetyGuardianEnabled,
                onCheckedChange = { customStore.setSafetyGuardianEnabled(it) }
            )
            Text(
                text = "平时 0 占位；仅在压差/高温/保护位/胎压异常时顶部弹出 5 秒防抖告警胶囊。",
                fontSize = 12.sp,
                color = MaterialTheme.colorScheme.onSurfaceVariant
            )
            Spacer(Modifier.height(6.dp))
            HorizontalDivider(color = MaterialTheme.colorScheme.outline.copy(alpha = 0.35f))
            CustomToggleRow(
                title = "熄火 / 断连自动停流并归档",
                checked = customState.autoStopOnPowerOffEnabled,
                onCheckedChange = { customStore.setAutoStopOnPowerOffEnabled(it) }
            )
            Text(
                text = "九号原车 BLE 断连或熄火持续 5 秒后自动停止投屏并归档行程（不做上车自动拉起）。",
                fontSize = 12.sp,
                color = MaterialTheme.colorScheme.onSurfaceVariant
            )
            Spacer(Modifier.height(8.dp))
            HorizontalDivider(color = MaterialTheme.colorScheme.outline.copy(alpha = 0.35f))
            Spacer(Modifier.height(8.dp))
            Text("界面外观", fontSize = 12.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
            Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                CustomColorSchemePreference.entries.forEach { pref ->
                    FilterChip(
                        selected = customState.colorSchemePreference == pref,
                        onClick = { customStore.setColorSchemePreference(pref) },
                        label = { Text(pref.title, fontSize = 12.sp) },
                        modifier = Modifier.weight(1f)
                    )
                }
            }
            Spacer(Modifier.height(8.dp))
            Text("界面风格", fontSize = 12.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
            Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                CustomUiStyleMode.entries.forEach { styleMode ->
                    FilterChip(
                        selected = customState.uiStyleMode == styleMode,
                        onClick = { customStore.setUiStyleMode(styleMode) },
                        label = { Text(styleMode.title, fontSize = 12.sp, maxLines = 1) },
                        modifier = Modifier.weight(1f)
                    )
                }
            }
            Text(
                text = liquidGlassCapabilityHint(customState.uiStyleMode),
                fontSize = 11.5.sp,
                color = MaterialTheme.colorScheme.onSurfaceVariant
            )
            if (customState.uiStyleMode == CustomUiStyleMode.LIQUID_GLASS) {
                Spacer(Modifier.height(6.dp))
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.SpaceBetween
                ) {
                    Column(modifier = Modifier.weight(1f).padding(end = 12.dp)) {
                        Text(
                            text = "底栏白底 / 黑底",
                            fontSize = 14.sp,
                            fontWeight = FontWeight.Medium,
                            color = MaterialTheme.colorScheme.onSurface
                        )
                        Text(
                            text = "底栏透明度与纯色悬浮一致（浅色纯白、深色纯黑），其余玻璃折射与拖拽透镜不变",
                            fontSize = 11.5.sp,
                            color = MaterialTheme.colorScheme.onSurfaceVariant
                        )
                    }
                    Switch(
                        checked = customState.liquidGlassSolidDockEnabled,
                        onCheckedChange = { customStore.setLiquidGlassSolidDockEnabled(it) }
                    )
                }
            }
            Spacer(Modifier.height(8.dp))
            Text("仪表型号", fontSize = 12.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
            LazyRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                items(NinebotDashboardModel.entries) { model ->
                    FilterChip(
                        selected = state.dashboardModel == model,
                        onClick = { runtime.setDashboardModel(model) },
                        label = { Text(model.displayName, fontSize = 12.sp) }
                    )
                }
            }
            Spacer(Modifier.height(8.dp))
            Text("目标帧率 (FPS)", fontSize = 12.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
            LazyRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                items(state.dashboardModel.availableFpsOptions) { fps ->
                    FilterChip(
                        selected = state.targetFps == fps,
                        onClick = { runtime.setTargetFps(fps) },
                        label = { Text("$fps FPS", fontSize = 12.sp) }
                    )
                }
            }
            Spacer(Modifier.height(8.dp))
            Text("表盘满量程 (km/h)", fontSize = 12.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
            LazyRow(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                items(listOf(25.0, 60.0, 80.0, 100.0, 120.0, 160.0)) { scale ->
                    FilterChip(
                        selected = state.maxScaleKmh.roundToInt() == scale.roundToInt(),
                        onClick = {
                            if (scale != 25.0) {
                                customStore.rememberNon25MaxScaleKmh(scale)
                            }
                            runtime.setMaxScaleKmh(scale)
                        },
                        label = { Text("${scale.roundToInt()}", fontSize = 12.sp) }
                    )
                }
            }
            if (state.nitroEnabled) {
                val displayDelay = NitroBoostConfig.clampStrobeDelay(state.nitroStrobeDelaySec)
                val delayLabel = when {
                    NitroBoostConfig.isInfiniteStrobeDelay(displayDelay) -> "无限（仅爆闪）"
                    displayDelay <= 0.01 -> "0.0s（立即进入）"
                    else -> String.format(Locale.US, "%.1f 秒", displayDelay)
                }
                Spacer(Modifier.height(8.dp))
                HorizontalDivider(color = MaterialTheme.colorScheme.outline.copy(alpha = 0.35f))
                Spacer(Modifier.height(8.dp))
                Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth()) {
                    Text("氮气爆闪延迟", fontSize = 14.sp, modifier = Modifier.weight(1f))
                    Text(
                        text = delayLabel,
                        fontFamily = FontFamily.Monospace,
                        fontWeight = FontWeight.Bold,
                        fontSize = 12.sp,
                        color = MaterialTheme.colorScheme.primary
                    )
                }
                Slider(
                    value = displayDelay.toFloat(),
                    onValueChange = { raw ->
                        val snapped = NitroBoostConfig.clampStrobeDelay((raw * 10.0).roundToInt() / 10.0)
                        runtime.setNitroStrobeDelaySec(snapped)
                    },
                    valueRange = NitroBoostConfig.MIN_STROBE_DELAY_SEC.toFloat()..NitroBoostConfig.MAX_STROBE_DELAY_SEC.toFloat(),
                    steps = 30
                )
            }
        }

        // 2. 速度矫正（霍尔 vs GPS）
        CustomSectionCard {
            Text("速度矫正（霍尔 vs GPS）", fontWeight = FontWeight.SemiBold, fontSize = 15.sp)
            Spacer(Modifier.height(8.dp))
            Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth()) {
                Text("霍尔车速倍率", fontSize = 14.sp, modifier = Modifier.weight(1f))
                Text(
                    text = String.format(Locale.US, "%.3f×", customState.hallSpeedMultiplier),
                    fontFamily = FontFamily.Monospace,
                    fontWeight = FontWeight.Bold,
                    color = MaterialTheme.colorScheme.primary
                )
            }
            Slider(
                value = customState.hallSpeedMultiplier.toFloat(),
                onValueChange = { customStore.setHallSpeedMultiplier(it.toDouble()) },
                valueRange = HallGPSSpeedCalibrator.MIN_MULTIPLIER.toFloat()..HallGPSSpeedCalibrator.MAX_MULTIPLIER.toFloat(),
                steps = 99
            )
            CustomToggleRow(
                title = "稳态巡航自动检测偏差",
                checked = customState.hallAutoCalibrateEnabled,
                onCheckedChange = { customStore.setHallAutoCalibrateEnabled(it) }
            )
            HorizontalDivider(color = MaterialTheme.colorScheme.outline.copy(alpha = 0.4f))
            CustomToggleRow(
                title = "IMU 加速超前延迟补偿",
                checked = customState.hallLeadCompensationEnabled,
                onCheckedChange = { customStore.setHallLeadCompensationEnabled(it) }
            )
            if (customState.hallLeadCompensationEnabled) {
                Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth()) {
                    Text("超前补偿窗口", fontSize = 13.sp, color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.weight(1f))
                    Text(
                        text = String.format(Locale.US, "%.2f s", customState.hallLeadSeconds),
                        fontFamily = FontFamily.Monospace,
                        fontSize = 12.sp,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                }
                Slider(
                    value = customState.hallLeadSeconds.toFloat(),
                    onValueChange = { customStore.setHallLeadSeconds(it.toDouble()) },
                    valueRange = 0.04f..HallGPSSpeedCalibrator.MAX_LEAD_SECONDS.toFloat(),
                    steps = 12
                )
            }
            TextButton(
                onClick = { customStore.resetCalibrationMultiplier() },
                contentPadding = PaddingValues(0.dp)
            ) {
                Text("恢复默认 1.000×", color = Color(0xFFFF9500), fontWeight = FontWeight.Medium)
            }
            Text(
                text = "显示车速 = 原始霍尔车速 × 倍率。稳态巡航检测到霍尔与 GPS 存在持续偏差时自动弹窗提示一键校准。",
                fontSize = 12.sp,
                color = MaterialTheme.colorScheme.onSurfaceVariant
            )
            Spacer(Modifier.height(10.dp))
            HorizontalDivider(color = MaterialTheme.colorScheme.outline.copy(alpha = 0.4f))
            Spacer(Modifier.height(8.dp))
            Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth()) {
                Text("独立仪表里程倍率校准", fontWeight = FontWeight.SemiBold, fontSize = 14.sp, modifier = Modifier.weight(1f))
                Text(
                    text = String.format(Locale.US, "生效 %.3f×", customState.effectiveOdometerMultiplier),
                    fontFamily = FontFamily.Monospace,
                    fontWeight = FontWeight.Bold,
                    fontSize = 12.sp,
                    color = MaterialTheme.colorScheme.primary
                )
            }
            CustomToggleRow(
                title = "跟随霍尔车速倍率",
                checked = customState.odometerFollowsHallMultiplier,
                onCheckedChange = { customStore.setOdometerFollowsHallMultiplier(it) }
            )
            if (!customState.odometerFollowsHallMultiplier) {
                Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth()) {
                    Text("自定义里程倍率", fontSize = 13.sp, color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.weight(1f))
                    Text(
                        text = String.format(Locale.US, "%.3f×", customState.odometerCustomMultiplier),
                        fontFamily = FontFamily.Monospace,
                        fontSize = 12.sp,
                        fontWeight = FontWeight.Bold,
                        color = MaterialTheme.colorScheme.primary
                    )
                }
                Slider(
                    value = customState.odometerCustomMultiplier.toFloat(),
                    onValueChange = { customStore.setOdometerCustomMultiplier(it.toDouble()) },
                    valueRange = OdometerCalibrationConstants.MIN_MULTIPLIER.toFloat()..OdometerCalibrationConstants.MAX_MULTIPLIER.toFloat(),
                    steps = 99
                )
            }
            TextButton(
                onClick = { customStore.resetOdometerCalibrationToDefault() },
                contentPadding = PaddingValues(0.dp)
            ) {
                Text("恢复里程倍率默认（跟随霍尔 / 1.000×）", color = Color(0xFFFF9500), fontWeight = FontWeight.Medium, fontSize = 13.sp)
            }
            Text(
                text = "仅影响后续新骑行的原车仪表累计里程修正，绝不改写历史已归档行程里程。",
                fontSize = 12.sp,
                color = MaterialTheme.colorScheme.onSurfaceVariant
            )
        }

        // 2.5 GPS + IMU 备用测速（未连蓝牙时生效）
        CustomSectionCard {
            Text("GPS + IMU 备用测速（未连蓝牙时生效）", fontWeight = FontWeight.SemiBold, fontSize = 15.sp)
            Spacer(Modifier.height(6.dp))
            CustomToggleRow(
                title = "启用 GPS + IMU 惯导融合测速",
                checked = state.imuFusionEnabled,
                onCheckedChange = { runtime.setImuFusionEnabled(it) }
            )
            if (state.imuFusionEnabled) {
                val lagPresets = listOf(0.8 to "0.8s 敏捷", 1.4 to "1.4s 均衡", 2.0 to "2.0s 强补偿")
                val nearestPreset = lagPresets.minByOrNull { abs(it.first - state.gpsLagCompensationSec) }?.first ?: 1.4
                Spacer(Modifier.height(6.dp))
                Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth()) {
                    Text("GPS 延迟补偿窗口", fontSize = 13.sp, color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.weight(1f))
                    Text(
                        text = String.format(Locale.US, "%.1f s", state.gpsLagCompensationSec),
                        fontFamily = FontFamily.Monospace,
                        fontSize = 12.sp,
                        color = MaterialTheme.colorScheme.primary
                    )
                }
                Spacer(Modifier.height(6.dp))
                Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    lagPresets.forEach { (sec, label) ->
                        FilterChip(
                            selected = abs(nearestPreset - sec) < 0.01,
                            onClick = { runtime.setGpsLagCompensation(sec) },
                            label = { Text(label, fontSize = 12.sp) },
                            modifier = Modifier.weight(1f)
                        )
                    }
                }
            }
            Spacer(Modifier.height(4.dp))
            Text(
                text = "仅在未连接原车蓝牙或蓝牙测速超时时生效；已连接原车蓝牙时仍严格使用原车霍尔测速。",
                fontSize = 12.sp,
                color = MaterialTheme.colorScheme.onSurfaceVariant
            )
        }

        // 3. 导航底图清晰度
        CustomSectionCard {
            Text("导航底图", fontWeight = FontWeight.SemiBold, fontSize = 15.sp)
            Spacer(Modifier.height(8.dp))
            Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                MapTileProviderMode.entries.forEach { mode ->
                    FilterChip(
                        selected = customState.mapTileProvider == mode,
                        onClick = { customStore.setMapTileProvider(mode) },
                        label = { Text(mode.title, fontSize = 12.sp) },
                        modifier = Modifier.weight(1f)
                    )
                }
            }
        }

        // 3.5 电池规格与动态续航
        CustomSectionCard {
            Text("电池规格与动态续航", fontWeight = FontWeight.SemiBold, fontSize = 15.sp)
            Spacer(Modifier.height(6.dp))
            val targetLabel = buildString {
                append(customState.activeBatteryProfileTarget.displayLabel)
                customState.activeBatteryProfileDeviceId?.let { append(" ($it)") }
            }
            Text(
                text = "当前绑定目标：$targetLabel",
                fontSize = 12.sp,
                color = MaterialTheme.colorScheme.primary
            )
            if (!customState.batteryConfigIsUserConfirmed) {
                Spacer(Modifier.height(6.dp))
                Surface(
                    shape = RoundedCornerShape(10.dp),
                    color = Color(0xFFFF9500).copy(alpha = 0.14f),
                    border = BorderStroke(1.dp, Color(0xFFFF9500).copy(alpha = 0.4f)),
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Text(
                        text = "当前电池规格尚未确认保存，动态续航将按保守策略抑制或仅作参考。",
                        fontSize = 12.sp,
                        color = Color(0xFFFF9500),
                        modifier = Modifier.padding(horizontal = 10.dp, vertical = 8.dp)
                    )
                }
            }
            Spacer(Modifier.height(8.dp))
            Text("电芯化学体系", fontSize = 12.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
            LazyRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                item {
                    FilterChip(
                        selected = customState.batteryConfigChemistry == null,
                        onClick = { customStore.setBatteryConfigChemistry(null) },
                        label = { Text("未指定", fontSize = 12.sp) }
                    )
                }
                items(BatteryChemistry.entries) { chem ->
                    FilterChip(
                        selected = customState.batteryConfigChemistry == chem,
                        onClick = { customStore.setBatteryConfigChemistry(chem) },
                        label = { Text(chem.displayName, fontSize = 12.sp) }
                    )
                }
            }
            Spacer(Modifier.height(8.dp))
            Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth()) {
                Text("串联串数 (S)", fontSize = 14.sp, modifier = Modifier.weight(1f))
                OutlinedButton(
                    onClick = {
                        val cur = customState.batteryConfigCellCount
                        val next = if (cur <= 6) 0 else cur - 1
                        customStore.setBatteryConfigCellCount(next)
                    },
                    contentPadding = PaddingValues(horizontal = 12.dp, vertical = 4.dp)
                ) { Text("-", fontWeight = FontWeight.Bold) }
                Spacer(Modifier.width(10.dp))
                Text(
                    text = if (customState.batteryConfigCellCount in 6..36) "${customState.batteryConfigCellCount}S" else "未指定",
                    fontFamily = FontFamily.Monospace,
                    fontWeight = FontWeight.SemiBold,
                    fontSize = 14.sp
                )
                Spacer(Modifier.width(10.dp))
                OutlinedButton(
                    onClick = {
                        val cur = customState.batteryConfigCellCount
                        val next = if (cur < 6) 16 else (cur + 1).coerceAtMost(36)
                        customStore.setBatteryConfigCellCount(next)
                    },
                    contentPadding = PaddingValues(horizontal = 12.dp, vertical = 4.dp)
                ) { Text("+", fontWeight = FontWeight.Bold) }
            }
            Spacer(Modifier.height(8.dp))
            Text("标称电压平台 (V)", fontSize = 12.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
            LazyRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                val voltageOptions = listOf(0.0, 48.0, 60.0, 72.0, 84.0, 96.0, 108.0)
                items(voltageOptions) { v ->
                    val selected = kotlin.math.abs(customState.batteryConfigNominalVoltage - v) < 0.5
                    FilterChip(
                        selected = selected,
                        onClick = { customStore.setBatteryConfigNominalVoltage(v) },
                        label = { Text(if (v <= 0.0) "自动" else "${v.roundToInt()}V", fontSize = 12.sp) }
                    )
                }
            }
            val effectiveSelectedNominalVoltage = CustomBatteryPackProfile(
                nominalVoltageV = customState.batteryConfigNominalVoltage.takeIf { it in 24.0..120.0 },
                chemistry = customState.batteryConfigChemistry,
                cellCount = customState.batteryConfigCellCount.takeIf { it in 6..36 },
                capacityAh = customState.batteryConfigCapacityAh.takeIf { it in 5.0..300.0 },
                isUserConfirmed = true
            ).effectiveNominalVoltageV ?: 0.0
            if (effectiveSelectedNominalVoltage >= 84.0) {
                Spacer(Modifier.height(6.dp))
                Text(
                    text = "84/96/108V 规格由定制动态续航与 BMS 独立生效；上游电压估算平台仅支持 48/60/72V，保存时将自动切回「自动」以避免档位冲突。",
                    fontSize = 11.5.sp,
                    color = Color(0xFFFF9500)
                )
            }
            Spacer(Modifier.height(8.dp))
            Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth()) {
                Text("电池容量 (Ah)", fontSize = 14.sp, modifier = Modifier.weight(1f))
                Text(
                    text = if (customState.batteryConfigCapacityAh >= 5.0) {
                        String.format(Locale.US, "%.0f Ah", customState.batteryConfigCapacityAh)
                    } else {
                        "未指定"
                    },
                    fontFamily = FontFamily.Monospace,
                    fontWeight = FontWeight.Bold,
                    color = MaterialTheme.colorScheme.primary
                )
            }
            Slider(
                value = customState.batteryConfigCapacityAh.toFloat().coerceIn(0f, 200f),
                onValueChange = { raw ->
                    val rounded = raw.roundToInt().toDouble()
                    customStore.setBatteryConfigCapacityAh(if (rounded < 5.0) 0.0 else rounded)
                },
                valueRange = 0f..200f
            )
            Button(
                onClick = {
                    val profile = customStore.saveUserConfirmedBatteryProfile()
                    val updatedBat = CustomFeatureStore.syncUpstreamBatterySettings(
                        current = state.batterySettings,
                        profile = profile
                    )
                    runtime.updateBatterySettings(updatedBat, resetEstimator = false)
                },
                modifier = Modifier.fillMaxWidth(),
                shape = RoundedCornerShape(12.dp)
            ) {
                Text("确认并保存电池规格", fontWeight = FontWeight.SemiBold)
            }
        }

        // 4. 投屏与原车蓝牙（无电池/第三方控制器入口）
        CustomSectionCard {
            Text("投屏与原车蓝牙", fontWeight = FontWeight.SemiBold, fontSize = 15.sp)
            Spacer(Modifier.height(8.dp))
            // QA-F1-04: 目标仪表 IP 草稿态 + 严格 IPv4 校验 + 显式保存/恢复默认 + 投屏运行中锁定
            var targetIpDraft by rememberSaveable(state.dashboardModel.rawValue) { mutableStateOf(state.manualTargetIp) }
            var targetIpError by remember { mutableStateOf<String?>(null) }
            var targetIpSavedNotice by remember { mutableStateOf<String?>(null) }
            LaunchedEffect(state.manualTargetIp) {
                targetIpDraft = state.manualTargetIp
            }
            Text("目标仪表 IP（手动 Wi-Fi 热点模式）", fontSize = 12.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
            Spacer(Modifier.height(6.dp))
            if (state.isStreamingToNinebot) {
                val activeIpDisplay = state.activeStreamTargetIP
                    ?: state.streamStats.targetIP.takeIf { it.isNotBlank() }
                    ?: if (isZeeho) "自动发现" else state.dashboardModel.defaultIp
                Surface(
                    shape = RoundedCornerShape(10.dp),
                    color = MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.6f),
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Column(modifier = Modifier.padding(10.dp), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                        Text(
                            text = "当前投屏目标：$activeIpDisplay",
                            fontFamily = FontFamily.Monospace,
                            fontWeight = FontWeight.SemiBold,
                            fontSize = 13.sp
                        )
                        Text(
                            text = "投屏运行中已锁定目标 IP，请先停止投屏后再修改。",
                            fontSize = 11.5.sp,
                            color = MaterialTheme.colorScheme.onSurfaceVariant
                        )
                    }
                }
            } else {
                OutlinedTextField(
                    value = targetIpDraft,
                    onValueChange = {
                        targetIpDraft = it
                        targetIpError = null
                        targetIpSavedNotice = null
                    },
                    singleLine = true,
                    isError = targetIpError != null,
                    placeholder = {
                        Text(
                            text = if (isZeeho) "留空自动发现，或输入 IPv4" else "默认 ${state.dashboardModel.defaultIp}",
                            fontSize = 13.sp
                        )
                    },
                    modifier = Modifier.fillMaxWidth()
                )
                if (targetIpError != null) {
                    Spacer(Modifier.height(4.dp))
                    Text(targetIpError!!, fontSize = 11.5.sp, color = MaterialTheme.colorScheme.error)
                } else if (targetIpSavedNotice != null) {
                    Spacer(Modifier.height(4.dp))
                    Text(targetIpSavedNotice!!, fontSize = 11.5.sp, color = MaterialTheme.colorScheme.tertiary)
                }
                Spacer(Modifier.height(6.dp))
                Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Button(
                        onClick = {
                            when (val res = runtime.applyTargetIPInput(targetIpDraft)) {
                                is com.zyfzsi.ninebotdash.core.custom.DashboardTargetIPValidationResult.Valid -> {
                                    targetIpDraft = res.normalizedIP
                                    targetIpError = null
                                    targetIpSavedNotice = if (res.normalizedIP.isEmpty()) "已保存：自动发现模式" else "已保存：${res.normalizedIP}"
                                }
                                is com.zyfzsi.ninebotdash.core.custom.DashboardTargetIPValidationResult.EmptyRequiresDefault -> {
                                    targetIpError = "九号仪表 IP 不能为空，可点右侧「恢复默认」(${res.defaultIP})"
                                    targetIpSavedNotice = null
                                }
                                is com.zyfzsi.ninebotdash.core.custom.DashboardTargetIPValidationResult.Invalid -> {
                                    targetIpError = res.message
                                    targetIpSavedNotice = null
                                }
                            }
                        },
                        modifier = Modifier.weight(1f),
                        shape = RoundedCornerShape(10.dp)
                    ) {
                        Text("保存 IP", fontSize = 12.sp, fontWeight = FontWeight.SemiBold)
                    }
                    OutlinedButton(
                        onClick = {
                            runtime.restoreDefaultTargetIP()
                            targetIpDraft = state.dashboardModel.defaultIp
                            targetIpError = null
                            targetIpSavedNotice = "已恢复默认：${state.dashboardModel.defaultIp.ifEmpty { "自动发现" }}"
                        },
                        modifier = Modifier.weight(1f),
                        shape = RoundedCornerShape(10.dp)
                    ) {
                        Text("恢复默认", fontSize = 12.sp)
                    }
                }
            }
            Spacer(Modifier.height(8.dp))
            HorizontalDivider(color = MaterialTheme.colorScheme.outline.copy(alpha = 0.4f))
            if (!isZeeho) {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .clickable { onOpenBleSettings() }
                        .padding(vertical = 10.dp),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Icon(Icons.Default.Bluetooth, contentDescription = null, tint = MaterialTheme.colorScheme.primary, modifier = Modifier.size(18.dp))
                    Spacer(Modifier.width(8.dp))
                    Text("原车蓝牙连接与凭证", fontSize = 14.sp, modifier = Modifier.weight(1f))
                    Text(
                        text = if (state.bleState.isConnected) "已连接" else "未连接",
                        fontSize = 12.sp,
                        color = if (state.bleState.isConnected) MaterialTheme.colorScheme.tertiary else MaterialTheme.colorScheme.onSurfaceVariant
                    )
                    Icon(Icons.AutoMirrored.Filled.KeyboardArrowRight, contentDescription = null, tint = MaterialTheme.colorScheme.onSurfaceVariant)
                }
                HorizontalDivider(color = MaterialTheme.colorScheme.outline.copy(alpha = 0.4f))
                CustomToggleRow(
                    title = "优先使用原车蓝牙车速",
                    checked = state.preferBleTelemetry,
                    onCheckedChange = { runtime.setPreferBleTelemetry(it) }
                )
                HorizontalDivider(color = MaterialTheme.colorScheme.outline.copy(alpha = 0.4f))
            }
            CustomToggleRow(
                title = "连上仪表 Wi-Fi 自动投屏",
                checked = state.autoConnectAndCastOnP2p,
                onCheckedChange = { runtime.setAutoConnectAndCastOnP2p(it) }
            )
            HorizontalDivider(color = MaterialTheme.colorScheme.outline.copy(alpha = 0.4f))
            CustomToggleRow(
                title = "后台防挂起保活",
                checked = state.keepAliveEnabled,
                onCheckedChange = { runtime.setKeepAliveEnabled(it) }
            )
            HorizontalDivider(color = MaterialTheme.colorScheme.outline.copy(alpha = 0.4f))
            CustomToggleRow(
                title = "省电模式",
                checked = state.powerSavingEnabled,
                onCheckedChange = { runtime.setPowerSavingEnabled(it) }
            )
            HorizontalDivider(color = MaterialTheme.colorScheme.outline.copy(alpha = 0.4f))
            CustomToggleRow(
                title = "防官方 App 抢占",
                checked = state.antiPreemptKeepalive,
                onCheckedChange = { runtime.setAntiPreemptKeepalive(it) }
            )
            HorizontalDivider(color = MaterialTheme.colorScheme.outline.copy(alpha = 0.4f))
            CustomToggleRow(
                title = "天气预警横幅",
                checked = state.weatherAlertEnabled,
                onCheckedChange = { runtime.setWeatherAlertEnabled(it) }
            )
            Spacer(Modifier.height(8.dp))
            Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                OutlinedButton(
                    onClick = onRequestBackgroundLocation,
                    modifier = Modifier.weight(1f),
                    shape = RoundedCornerShape(10.dp)
                ) {
                    Text(if (state.hasBackgroundLocationPermission) "后台定位已开" else "开启后台定位", fontSize = 12.sp)
                }
                OutlinedButton(
                    onClick = onOpenBatteryOptimization,
                    modifier = Modifier.weight(1f),
                    shape = RoundedCornerShape(10.dp)
                ) {
                    Text(if (state.ignoringBatteryOptimizations) "无限制已开" else "省电策略", fontSize = 12.sp)
                }
            }
        }

        // 5. 诊断与反馈（对照原版：可折叠诊断日志 + 隐私脱敏 + 导出分享 + 复制 + 清空 + 日志预览）
        CustomSectionCard {
            Text("诊断与反馈", fontWeight = FontWeight.SemiBold, fontSize = 15.sp)
            Spacer(Modifier.height(6.dp))
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .clickable { showDiagnosticLogs = !showDiagnosticLogs }
                    .padding(vertical = 6.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                Icon(
                    imageVector = Icons.Default.Description,
                    contentDescription = null,
                    tint = MaterialTheme.colorScheme.primary,
                    modifier = Modifier.size(20.dp)
                )
                Spacer(Modifier.width(10.dp))
                Column(modifier = Modifier.weight(1f)) {
                    Text("诊断日志", fontWeight = FontWeight.Medium, fontSize = 14.sp)
                    Text(
                        text = "${state.logs.size} 条记录，${if (state.redactDiagnosticLogs) "已默认脱敏，可直接导出提交" else "已关闭脱敏，请勿公开分享"}",
                        fontSize = 11.5.sp,
                        color = if (state.redactDiagnosticLogs) MaterialTheme.colorScheme.onSurfaceVariant else Color(0xFFFF9500)
                    )
                }
                Icon(
                    imageVector = if (showDiagnosticLogs) Icons.Default.ExpandLess else Icons.Default.ExpandMore,
                    contentDescription = if (showDiagnosticLogs) "收起诊断日志" else "展开诊断日志",
                    tint = MaterialTheme.colorScheme.onSurfaceVariant
                )
            }

            if (showDiagnosticLogs) {
                HorizontalDivider(
                    modifier = Modifier.padding(vertical = 8.dp),
                    color = MaterialTheme.colorScheme.outline.copy(alpha = 0.4f)
                )
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Column(modifier = Modifier.weight(1f).padding(end = 8.dp)) {
                        Text("隐私脱敏（默认开启）", fontSize = 14.sp)
                        Text(
                            text = if (state.redactDiagnosticLogs) {
                                "自动隐藏 SN / MAC / 目的地 / IP，方便直接提交反馈"
                            } else {
                                "已关闭脱敏，请勿直接公开分享或提交"
                            },
                            fontSize = 11.5.sp,
                            color = if (state.redactDiagnosticLogs) MaterialTheme.colorScheme.onSurfaceVariant else Color(0xFFFF9500)
                        )
                    }
                    Switch(
                        checked = state.redactDiagnosticLogs,
                        onCheckedChange = { runtime.setRedactDiagnosticLogs(it) }
                    )
                }
                Spacer(Modifier.height(10.dp))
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
                            .height(200.dp)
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
        }

        // 6. 关于与开源声明
        CustomSectionCard {
            val aboutContext = androidx.compose.ui.platform.LocalContext.current
            val customReleaseTag = androidx.compose.runtime.remember(aboutContext) {
                runCatching {
                    aboutContext.assets.open("custom_release_meta.json").bufferedReader().use { reader ->
                        org.json.JSONObject(reader.readText()).optString("custom_release_tag", "").trim()
                    }
                }.getOrNull()?.takeIf { it.isNotEmpty() }
                    ?: com.zyfzsi.ninebotdash.BuildConfig.CUSTOM_RELEASE_TAG.trim()
            }
            val aboutVersionLabel = if (customReleaseTag.isNotEmpty()) {
                "$customReleaseTag (Build ${com.zyfzsi.ninebotdash.BuildConfig.VERSION_CODE})"
            } else {
                state.appVersionLabel
            }
            Text("关于与开源声明", fontWeight = FontWeight.SemiBold, fontSize = 15.sp)
            Spacer(Modifier.height(6.dp))
            Text("基于 zyfzsi/NinebotDash (GPL-3.0) 二次定制", fontWeight = FontWeight.Medium, fontSize = 13.sp)
            Spacer(Modifier.height(2.dp))
            Text(
                text = "仪表核心与主题引擎遵循上游单一真源，保留原项目 LICENSE 与 NOTICE 署名。版本：$aboutVersionLabel",
                fontSize = 12.sp,
                color = MaterialTheme.colorScheme.onSurfaceVariant
            )
        }
        Spacer(Modifier.height(8.dp))
    }
}

// ============================================================================
// 通用原生分组卡片与组件
// ============================================================================

@Composable
private fun CustomSectionCard(
    content: @Composable () -> Unit
) {
    Card(
        modifier = Modifier.fillMaxWidth(),
        shape = RoundedCornerShape(16.dp),
        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surface),
        elevation = CardDefaults.cardElevation(defaultElevation = 0.dp),
        border = BorderStroke(0.5.dp, MaterialTheme.colorScheme.outline.copy(alpha = 0.45f))
    ) {
        Column(modifier = Modifier.fillMaxWidth().padding(14.dp)) {
            content()
        }
    }
}

@Composable
private fun MetricTileCard(
    title: String,
    value: String,
    unit: String,
    icon: ImageVector,
    tint: Color,
    modifier: Modifier = Modifier
) {
    Card(
        modifier = modifier,
        shape = RoundedCornerShape(14.dp),
        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surface),
        elevation = CardDefaults.cardElevation(defaultElevation = 0.dp),
        border = BorderStroke(0.5.dp, MaterialTheme.colorScheme.outline.copy(alpha = 0.45f))
    ) {
        Column(modifier = Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp)) {
                Icon(icon, contentDescription = null, tint = tint, modifier = Modifier.size(15.dp))
                Text(title, fontSize = 12.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            Row(verticalAlignment = Alignment.Bottom, horizontalArrangement = Arrangement.spacedBy(3.dp)) {
                Text(
                    text = value,
                    fontSize = 16.sp,
                    fontWeight = FontWeight.SemiBold,
                    fontFamily = FontFamily.Monospace,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis
                )
                if (unit.isNotEmpty()) {
                    Text(unit, fontSize = 11.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
            }
        }
    }
}

@Composable
private fun CustomToggleRow(
    title: String,
    checked: Boolean,
    onCheckedChange: (Boolean) -> Unit
) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .padding(vertical = 4.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Text(title, fontSize = 14.sp, modifier = Modifier.weight(1f))
        Switch(checked = checked, onCheckedChange = onCheckedChange)
    }
}

@Composable
private fun FullScreenHudDialog(
    runtime: DashboardRuntime,
    model: NinebotDashboardModel,
    onDismiss: () -> Unit
) {
    val bmp by runtime.previewBitmap.collectAsState()
    val aspectRatio = model.width.toFloat() / model.height.coerceAtLeast(1).toFloat()
    Dialog(
        onDismissRequest = onDismiss,
        properties = DialogProperties(usePlatformDefaultWidth = false)
    ) {
        Box(
            modifier = Modifier
                .fillMaxSize()
                .background(Color.Black)
        ) {
            val frame = bmp
            if (frame != null && !frame.isRecycled) {
                Image(
                    bitmap = frame.asImageBitmap(),
                    contentDescription = "全屏仪表",
                    contentScale = ContentScale.Fit,
                    modifier = Modifier
                        .align(Alignment.Center)
                        .fillMaxWidth()
                        .aspectRatio(aspectRatio)
                )
            }
            IconButton(
                onClick = onDismiss,
                modifier = Modifier
                    .align(Alignment.TopEnd)
                    .statusBarsPadding()
                    .padding(12.dp)
                    .clip(CircleShape)
                    .background(Color.Black.copy(alpha = 0.55f))
            ) {
                Icon(Icons.Default.Close, contentDescription = "关闭", tint = Color.White)
            }
        }
    }
}
