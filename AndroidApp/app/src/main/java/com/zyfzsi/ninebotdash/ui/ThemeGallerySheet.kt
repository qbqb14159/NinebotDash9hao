// Copyright (c) 2026 Fancy (zyfzsi) <https://github.com/zyfzsi/NinebotDash>
// SPDX-License-Identifier: GPL-3.0-only
// Licensed under the GNU General Public License v3.0 with additional terms under Section 7 (see NOTICE).

package com.zyfzsi.ninebotdash.ui

import android.graphics.Bitmap
import android.util.LruCache
import androidx.activity.compose.BackHandler
import androidx.compose.animation.animateColorAsState
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.GridItemSpan
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.lazy.grid.rememberLazyGridState
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.KeyboardArrowLeft
import androidx.compose.material.icons.automirrored.filled.KeyboardArrowRight
import androidx.compose.material.icons.automirrored.filled.OpenInNew
import androidx.compose.material.icons.filled.ArrowDropDown
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.CheckCircle
import androidx.compose.material.icons.filled.Fullscreen
import androidx.compose.material.icons.filled.Person
import androidx.compose.material.icons.filled.Star
import androidx.compose.material.icons.filled.Warning
import androidx.compose.material.icons.outlined.Info
import androidx.compose.material.icons.outlined.StarBorder
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.scale
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import com.zyfzsi.ninebotdash.core.battery.BatterySourceKind
import com.zyfzsi.ninebotdash.core.navigation.NavigationHUDState
import com.zyfzsi.ninebotdash.core.navigation.NavigationManeuver
import com.zyfzsi.ninebotdash.core.navigation.NavigationMapPoint
import com.zyfzsi.ninebotdash.core.navigation.NavigationStatus
import com.zyfzsi.ninebotdash.core.navigation.NavigationTravelMode
import com.zyfzsi.ninebotdash.core.stream.NinebotDashboardModel
import com.zyfzsi.ninebotdash.core.telemetry.DashboardTheme
import com.zyfzsi.ninebotdash.core.telemetry.DemoRideSimulator
import com.zyfzsi.ninebotdash.core.telemetry.TelemetrySnapshot
import com.zyfzsi.ninebotdash.core.telemetry.TelemetrySource
import com.zyfzsi.ninebotdash.core.telemetry.ThemeFavorites
import com.zyfzsi.ninebotdash.core.telemetry.ThemeStyleTag
import com.zyfzsi.ninebotdash.core.telemetry.TirePressureReading
import com.zyfzsi.ninebotdash.core.telemetry.VehicleGearReading
import com.zyfzsi.ninebotdash.renderer.AndroidDashboardRenderer
import com.zyfzsi.ninebotdash.renderer.DashScreenProfile
import java.util.Calendar
import kotlin.math.max
import kotlin.math.roundToInt
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext

private enum class GalleryCategory(val label: String) {
    ALL("全部"),
    FAVORITES("收藏"),
    OFFICIAL("官方"),
    COMMUNITY("社区");

    fun themes(favorites: Set<DashboardTheme>): List<DashboardTheme> = when (this) {
        ALL -> DashboardTheme.entries
        FAVORITES -> ThemeFavorites.ordered(favorites)
        OFFICIAL -> DashboardTheme.officialThemes
        COMMUNITY -> DashboardTheme.communityThemes
    }
}

private enum class GalleryPreviewScenario(val label: String) {
    BLE_POWER("实车功率"),
    GPS_ONLY("手机测速"),
    NAVIGATION("高德导航");

    fun makeStaticSnapshot(nowMs: Long = System.currentTimeMillis()): TelemetrySnapshot = when (this) {
        BLE_POWER -> TelemetrySnapshot(
            speedKmh = 48.2,
            maxSpeedKmh = 64.5,
            avgSpeedKmh = 36.8,
            tripDistanceKm = 12.64,
            tripDurationSec = 1245.0,
            altitudeMeters = 42.0,
            headingDegrees = 128.0,
            gpsAccuracyMeters = 3.2,
            hasGPSFix = true,
            longitudinalG = 0.34,
            telemetrySource = TelemetrySource.VEHICLE_BLE,
            vehiclePowerWatts = 1480.0,
            peakPowerWatts = 2850.0,
            peakRegenWatts = -720.0,
            vehicleBatteryPercent = 84,
            vehicleBatteryVoltage = 79.4,
            batterySourceKind = BatterySourceKind.VEHICLE_BLE,
            batteryNominalVoltage = 72,
            vehicleRangeKm = 61.2,
            vehicleMainPowerOn = true,
            bleConnected = true,
            batteryLevel = 0.84,
            speedHistory = listOf(12.0, 22.0, 31.0, 38.0, 44.0, 48.0, 52.0, 49.0, 46.0, 48.2),
            timestampMs = nowMs,
            isSimulated = false,
            dashboardConnected = true,
            maxScaleKmh = 80.0,
            tirePressure = TirePressureReading.SAMPLE_PREVIEW,
            vehicleGear = VehicleGearReading.SAMPLE_PREVIEW
        )
        GPS_ONLY -> TelemetrySnapshot(
            speedKmh = 52.4,
            maxSpeedKmh = 61.8,
            avgSpeedKmh = 35.4,
            tripDistanceKm = 8.42,
            tripDurationSec = 856.0,
            altitudeMeters = 118.0,
            headingDegrees = 215.0,
            gpsAccuracyMeters = 4.2,
            hasGPSFix = true,
            longitudinalG = 0.36,
            telemetrySource = TelemetrySource.GPS_IMU,
            vehiclePowerWatts = null,
            peakPowerWatts = 0.0,
            peakRegenWatts = 0.0,
            vehicleBatteryPercent = null,
            vehicleRangeKm = null,
            vehicleMainPowerOn = null,
            bleConnected = false,
            batteryLevel = 0.88,
            speedHistory = listOf(18.0, 26.0, 35.0, 42.0, 49.0, 55.0, 51.0, 52.4),
            timestampMs = nowMs,
            isSimulated = false,
            dashboardConnected = true,
            maxScaleKmh = 80.0
        )
        NAVIGATION -> TelemetrySnapshot(
            speedKmh = 43.2,
            maxSpeedKmh = 62.4,
            avgSpeedKmh = 34.8,
            tripDistanceKm = 6.84,
            tripDurationSec = 720.0,
            altitudeMeters = 44.0,
            headingDegrees = 311.0,
            gpsAccuracyMeters = 3.4,
            hasGPSFix = true,
            longitudinalG = 0.24,
            telemetrySource = TelemetrySource.VEHICLE_BLE,
            vehiclePowerWatts = 1620.0,
            peakPowerWatts = 2940.0,
            peakRegenWatts = -640.0,
            vehicleBatteryPercent = 84,
            vehicleBatteryVoltage = 79.4,
            batterySourceKind = BatterySourceKind.VEHICLE_BLE,
            batteryNominalVoltage = 72,
            vehicleRangeKm = 56.4,
            vehicleMainPowerOn = true,
            bleConnected = true,
            batteryLevel = 0.86,
            speedHistory = listOf(18.0, 24.0, 30.0, 34.0, 39.0, 44.0, 41.0, 43.2),
            timestampMs = nowMs,
            isSimulated = false,
            dashboardConnected = true,
            maxScaleKmh = 80.0,
            navigation = NavigationHUDState(
                status = NavigationStatus.NAVIGATING,
                travelMode = NavigationTravelMode.ELECTROBIKE,
                destinationName = "王府井步行街",
                maneuver = NavigationManeuver.LEFT,
                nextTurnDistanceMeters = 120.0,
                nextRoadName = "阜荣街辅路",
                remainingDistanceMeters = 6400.0,
                remainingDurationSeconds = 1180.0,
                mapHeadingDeg = 311.0,
                upcomingPoints = listOf(
                    NavigationMapPoint(0.0, 0.0),
                    NavigationMapPoint(0.0, -56.0),
                    NavigationMapPoint(-58.0, -56.0)
                ),
                passedPoints = listOf(
                    NavigationMapPoint(0.0, 52.0),
                    NavigationMapPoint(0.0, 0.0)
                ),
                hasNextTurnPoint = true,
                nextTurnX = 0.0,
                nextTurnY = -56.0,
                simpleMode = false
            ),
            tirePressure = TirePressureReading.SAMPLE_PREVIEW,
            vehicleGear = VehicleGearReading.SAMPLE_PREVIEW
        )
    }

    fun makeSimulatedSnapshot(simulator: DemoRideSimulator, dtSec: Double): TelemetrySnapshot = when (this) {
        BLE_POWER -> simulator.advance(
            dt = dtSec,
            dashboardConnected = true,
            includeNavigation = false,
            includeTirePressure = true
        )
        GPS_ONLY -> simulator.advance(
            dt = dtSec,
            dashboardConnected = true,
            includeNavigation = false,
            includeTirePressure = false
        ).copy(
            telemetrySource = TelemetrySource.GPS_IMU,
            vehiclePowerWatts = null,
            peakPowerWatts = 0.0,
            peakRegenWatts = 0.0,
            vehicleBatteryPercent = null,
            vehicleBatteryVoltage = null,
            batterySourceKind = BatterySourceKind.NONE,
            batteryNominalVoltage = null,
            vehicleRangeKm = null,
            vehicleMainPowerOn = null,
            bleConnected = false
        )
        NAVIGATION -> simulator.advance(
            dt = dtSec,
            dashboardConnected = true,
            includeNavigation = true,
            includeTirePressure = true
        )
    }
}

private enum class GalleryPreviewScreen(
    val label: String,
    val subtitleLabel: String,
    val profile: DashScreenProfile
) {
    FIVE_INCH("九号 5\"", "5 寸仪表", DashScreenProfile.FIVE_INCH),
    FOUR_THREE_INCH("九号 4.3\"", "4.3 寸仪表", DashScreenProfile.FOUR_THREE_INCH),
    SEVEN_INCH("九号 7\"", "7 寸仪表", DashScreenProfile.SEVEN_INCH),
    ZEEHO_SIX_TWO_INCH("极核 6.2\"", "极核 6.2 寸", DashScreenProfile.ZEEHO_SIX_TWO_INCH),
    ZEEHO_AE3_FIVE_INCH("极核 AE3", "极核 AE3 5 寸", DashScreenProfile.ZEEHO_AE3_FIVE_INCH),
    ZEEHO_CLEAN("极核预适配", "极核预适配", DashScreenProfile.CLEAN_FULL_SCREEN);

    companion object {
        fun fromModel(model: NinebotDashboardModel): GalleryPreviewScreen = when (model) {
            NinebotDashboardModel.FIVE_INCH -> FIVE_INCH
            NinebotDashboardModel.FOUR_THREE_INCH -> FOUR_THREE_INCH
            NinebotDashboardModel.SEVEN_INCH -> SEVEN_INCH
            NinebotDashboardModel.ZEEHO_SIX_TWO_INCH -> ZEEHO_SIX_TWO_INCH
            NinebotDashboardModel.ZEEHO_AE3_FIVE_INCH -> ZEEHO_AE3_FIVE_INCH
        }
    }
}

private data class GalleryThumbnailKey(
    val theme: DashboardTheme,
    val screen: GalleryPreviewScreen,
    val scenario: GalleryPreviewScenario
)

/** Thread-safe bounded cache (~200 KB per RGB_565 entry) shared across tab switches and rotations. */
private val SharedGalleryThumbCache = LruCache<GalleryThumbnailKey, Bitmap>(48)

private fun referenceNoonMillis(): Long = Calendar.getInstance().apply {
    set(Calendar.HOUR_OF_DAY, 12)
    set(Calendar.MINUTE, 0)
    set(Calendar.SECOND, 0)
    set(Calendar.MILLISECOND, 0)
}.timeInMillis

/**
 * Top-level embedded Theme Gallery page (Issues #20 & #30).
 *
 * - Pinned top preview stage with preview-local `模拟骑行` (20 FPS `DemoRideSimulator`, never touches live casting).
 * - Two-layer filtering: source/favorites (`全部 / 收藏 / 官方 / 社区`) + visual style tags (`竞速 / 机械 / 科幻 / 极简 / 像素 / 导航`).
 * - 2-column rendered `RGB_565` thumbnail grid (~3 MB total for 15 themes) showing artwork, status, style & author.
 * - Wide windows (tablets, unfolded / landscape) automatically switch to a side-by-side layout.
 */
@Composable
fun ThemeGalleryPage(
    selectedTheme: DashboardTheme,
    favoriteThemes: Set<DashboardTheme>,
    currentDashboardModel: NinebotDashboardModel,
    isActiveTab: Boolean = true,
    onApplyTheme: (DashboardTheme) -> Unit,
    onToggleFavorite: (DashboardTheme) -> Unit,
    onOpenUrl: (String) -> Unit,
    modifier: Modifier = Modifier
) {
    val context = LocalContext.current
    val haptic = LocalHapticFeedback.current
    val lifecycleOwner = LocalLifecycleOwner.current

    val liveRenderer = remember(context) { AndroidDashboardRenderer(context.applicationContext) }
    val thumbRenderer = remember(context) {
        AndroidDashboardRenderer(context.applicationContext, spriteCacheByteLimit = 12 * 1024 * 1024)
    }
    val liveMutex = remember { Mutex() }
    val thumbMutex = remember { Mutex() }
    val simulator = remember { DemoRideSimulator() }
    val thumbCache = SharedGalleryThumbCache
    var thumbCacheTick by remember { mutableIntStateOf(0) }

    var inspectedTheme by remember { mutableStateOf(selectedTheme) }
    var selectedCategory by remember { mutableStateOf(GalleryCategory.ALL) }
    var selectedStyleTag by remember { mutableStateOf<ThemeStyleTag?>(null) }
    var previewScenario by remember { mutableStateOf(GalleryPreviewScenario.BLE_POWER) }
    var previewScreen by remember { mutableStateOf(GalleryPreviewScreen.fromModel(currentDashboardModel)) }
    var isSimulatingRide by remember { mutableStateOf(false) }
    var showKeepoutGuides by remember { mutableStateOf(false) }
    var previewBitmap by remember { mutableStateOf<Bitmap?>(null) }
    var showDetailSheet by remember { mutableStateOf(false) }
    var isZoomed by remember { mutableStateOf(false) }

    var isResumed by remember {
        mutableStateOf(lifecycleOwner.lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED))
    }
    DisposableEffect(lifecycleOwner) {
        val observer = LifecycleEventObserver { _, _ ->
            isResumed = lifecycleOwner.lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED)
        }
        lifecycleOwner.lifecycle.addObserver(observer)
        onDispose { lifecycleOwner.lifecycle.removeObserver(observer) }
    }

    LaunchedEffect(currentDashboardModel) {
        previewScreen = GalleryPreviewScreen.fromModel(currentDashboardModel)
    }

    LaunchedEffect(selectedTheme) {
        if (!isActiveTab) {
            inspectedTheme = selectedTheme
        }
    }

    // Live / static pinned preview renderer (strictly paused whenever tab is hidden or app paused).
    val shouldAnimate = isActiveTab && isSimulatingRide && isResumed
    LaunchedEffect(inspectedTheme, previewScenario, previewScreen, showKeepoutGuides, shouldAnimate, isActiveTab) {
        if (!isActiveTab) return@LaunchedEffect
        if (shouldAnimate) {
            var lastNs = System.nanoTime()
            while (isActive) {
                val nowNs = System.nanoTime()
                val dt = ((nowNs - lastNs) / 1_000_000_000.0).coerceIn(0.016, 0.12)
                lastNs = nowNs
                val rendered = withContext(Dispatchers.Default) {
                    liveMutex.withLock {
                        val snap = previewScenario.makeSimulatedSnapshot(simulator, dt)
                        liveRenderer.renderStandaloneBitmap(
                            snapshot = snap,
                            theme = inspectedTheme,
                            screenProfile = previewScreen.profile,
                            drawKeepoutGuides = showKeepoutGuides
                        )
                    }
                }
                previewBitmap = rendered
                delay(50L)
            }
        } else {
            val snap = previewScenario.makeStaticSnapshot()
            val rendered = withContext(Dispatchers.Default) {
                liveMutex.withLock {
                    liveRenderer.renderStandaloneBitmap(
                        snapshot = snap,
                        theme = inspectedTheme,
                        screenProfile = previewScreen.profile,
                        drawKeepoutGuides = showKeepoutGuides
                    )
                }
            }
            previewBitmap = rendered
        }
    }

    // Half-resolution RGB_565 static thumbnail warmer (~200 KB/theme, never re-runs during ride simulation).
    LaunchedEffect(previewScreen, previewScenario, isActiveTab) {
        if (!isActiveTab) return@LaunchedEffect
        val screen = previewScreen
        val scenario = previewScenario
        val missing = DashboardTheme.entries.filter {
            thumbCache.get(GalleryThumbnailKey(it, screen, scenario)) == null
        }
        if (missing.isEmpty()) return@LaunchedEffect
        val profile = screen.profile
        val thumbW = max(180, (profile.width * 0.5).roundToInt())
        val thumbH = max(100, (profile.height * 0.5).roundToInt())
        val refSnap = scenario.makeStaticSnapshot(nowMs = referenceNoonMillis())

        for (theme in missing) {
            if (!isActive) break
            val key = GalleryThumbnailKey(theme, screen, scenario)
            if (thumbCache.get(key) != null) continue
            val bmp = withContext(Dispatchers.Default) {
                thumbMutex.withLock {
                    val full = thumbRenderer.renderFrame(
                        snapshot = refSnap,
                        theme = theme,
                        screenProfile = profile,
                        drawKeepoutGuides = false
                    )
                    val scaled = Bitmap.createScaledBitmap(full, thumbW, thumbH, true)
                    val compact = scaled.copy(Bitmap.Config.RGB_565, false)
                    if (scaled !== full && scaled !== compact) {
                        scaled.recycle()
                    }
                    compact ?: scaled
                }
            }
            thumbCache.put(key, bmp)
            thumbCacheTick++
        }
    }

    val filteredThemes = remember(selectedCategory, selectedStyleTag, favoriteThemes) {
        val base = selectedCategory.themes(favoriteThemes)
        val tag = selectedStyleTag
        if (tag == null) base else base.filter { tag in it.styleTags }
    }
    val inspectedIndex = filteredThemes.indexOf(inspectedTheme)

    val alignInspection: (List<DashboardTheme>) -> Unit = { list ->
        if (list.isNotEmpty() && inspectedTheme !in list) {
            inspectedTheme = list.first()
        }
    }
    val stepTheme: (Int) -> Unit = { delta ->
        if (filteredThemes.isNotEmpty()) {
            val base = if (inspectedIndex >= 0) inspectedIndex else 0
            inspectedTheme = filteredThemes[(base + delta).mod(filteredThemes.size)]
        }
    }
    val selectCategory: (GalleryCategory) -> Unit = { cat ->
        selectedCategory = cat
        val base = cat.themes(favoriteThemes)
        val tag = selectedStyleTag
        alignInspection(if (tag == null) base else base.filter { tag in it.styleTags })
    }
    val selectStyleTag: (ThemeStyleTag?) -> Unit = { tag ->
        selectedStyleTag = tag
        val base = selectedCategory.themes(favoriteThemes)
        alignInspection(if (tag == null) base else base.filter { tag in it.styleTags })
    }
    val toggleFavorite: (DashboardTheme) -> Unit = { theme ->
        val before = filteredThemes
        val removing = theme in favoriteThemes
        onToggleFavorite(theme)
        if (selectedCategory == GalleryCategory.FAVORITES && removing && theme == inspectedTheme) {
            val idx = before.indexOf(theme)
            val after = before - theme
            if (idx >= 0 && after.isNotEmpty()) {
                inspectedTheme = after[minOf(idx, after.size - 1)]
            }
        }
    }

    val gridState = rememberLazyGridState(initialFirstVisibleItemIndex = inspectedIndex.coerceAtLeast(0))
    LaunchedEffect(inspectedTheme, selectedCategory, selectedStyleTag) {
        val idx = filteredThemes.indexOf(inspectedTheme)
        if (idx < 0) return@LaunchedEffect
        withFrameNanos { }
        val info = gridState.layoutInfo
        val item = info.visibleItemsInfo.firstOrNull { it.index == idx }
        val fullyVisible = item != null &&
            item.offset.y >= info.viewportStartOffset &&
            item.offset.y + item.size.height <= info.viewportEndOffset
        if (!fullyVisible) {
            gridState.animateScrollToItem(idx)
        }
    }

    BackHandler(enabled = isActiveTab && isZoomed) { isZoomed = false }

    val previewAspect = (previewScreen.profile.width / previewScreen.profile.height.coerceAtLeast(1.0)).toFloat()
    val isPreviewCovered = previewScreen.profile.isCoveredBy(inspectedTheme.compatibility)

    Box(
        modifier = modifier
            .fillMaxSize()
            .background(DashColors.BgObsidian)
    ) {
        BoxWithConstraints(modifier = Modifier.fillMaxSize()) {
            val isWide = maxWidth >= 600.dp && maxWidth > maxHeight
            val availableHeight = maxHeight

            val previewStage: @Composable (Dp) -> Unit = { maxPreviewHeight ->
                GalleryPreviewStage(
                    bitmap = previewBitmap,
                    aspect = previewAspect,
                    maxPreviewHeight = maxPreviewHeight,
                    theme = inspectedTheme,
                    isActive = inspectedTheme == selectedTheme,
                    isFavorite = inspectedTheme in favoriteThemes,
                    onToggleFavorite = { toggleFavorite(inspectedTheme) },
                    onShowDetails = { showDetailSheet = true },
                    isSimulatingRide = isSimulatingRide,
                    onToggleSimulateRide = { isSimulatingRide = it },
                    screen = previewScreen,
                    isScreenCovered = isPreviewCovered,
                    onSelectScreen = { previewScreen = it },
                    scenario = previewScenario,
                    onSelectScenario = { previewScenario = it },
                    showKeepoutGuides = showKeepoutGuides,
                    onToggleKeepout = { showKeepoutGuides = !showKeepoutGuides },
                    canStep = filteredThemes.size > 1,
                    onPrev = { stepTheme(-1) },
                    onNext = { stepTheme(1) },
                    onZoom = { isZoomed = true }
                )
            }

            val filterBar: @Composable (Dp) -> Unit = { horizontalPadding ->
                GalleryFilterSection(
                    selectedCategory = selectedCategory,
                    hasFavorites = favoriteThemes.isNotEmpty(),
                    selectedStyleTag = selectedStyleTag,
                    resultCount = filteredThemes.size,
                    horizontalPadding = horizontalPadding,
                    onSelectCategory = selectCategory,
                    onSelectStyleTag = selectStyleTag
                )
            }

            val themeGrid: @Composable (Modifier, PaddingValues) -> Unit = { gridMod, contentPadding ->
                // Observe thumbCacheTick so newly warmed thumbnails trigger smooth recomposition.
                val _tick = thumbCacheTick
                LazyVerticalGrid(
                    columns = GridCells.Fixed(2),
                    state = gridState,
                    modifier = gridMod.fillMaxWidth(),
                    contentPadding = contentPadding,
                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                    verticalArrangement = Arrangement.spacedBy(10.dp)
                ) {
                    if (filteredThemes.isEmpty()) {
                        item(span = { GridItemSpan(2) }) {
                            when {
                                selectedCategory == GalleryCategory.FAVORITES && favoriteThemes.isEmpty() -> {
                                    FavoritesEmptyCard()
                                }
                                selectedStyleTag != null -> {
                                    FilteredStyleEmptyCard(
                                        styleLabel = selectedStyleTag?.displayName.orEmpty(),
                                        onResetStyle = { selectStyleTag(null) }
                                    )
                                }
                                else -> {
                                    CommunityEmptyCard(onOpenUrl)
                                }
                            }
                        }
                    } else {
                        items(filteredThemes, key = { it.name }) { theme ->
                            val thumb = if (_tick >= 0) {
                                thumbCache.get(GalleryThumbnailKey(theme, previewScreen, previewScenario))
                            } else null
                            GalleryThemeGridCard(
                                theme = theme,
                                thumbnail = thumb,
                                aspect = previewAspect,
                                isInspected = theme == inspectedTheme,
                                isActive = theme == selectedTheme,
                                isFavorite = theme in favoriteThemes,
                                isCompatible = theme.compatibility.supports(currentDashboardModel),
                                onClick = { inspectedTheme = theme },
                                onToggleFavorite = { toggleFavorite(theme) }
                            )
                        }
                    }
                }
            }

            Column(modifier = Modifier.fillMaxSize().padding(top = 4.dp)) {
                if (isWide) {
                    Row(
                        modifier = Modifier
                            .weight(1f)
                            .fillMaxWidth()
                            .padding(horizontal = 16.dp),
                        horizontalArrangement = Arrangement.spacedBy(16.dp)
                    ) {
                        Column(
                            modifier = Modifier
                                .weight(1.1f)
                                .fillMaxHeight()
                                .verticalScroll(rememberScrollState())
                                .padding(bottom = 8.dp)
                        ) {
                            previewStage(availableHeight * 0.56f)
                        }
                        Column(modifier = Modifier.weight(1f).fillMaxHeight()) {
                            filterBar(0.dp)
                            Spacer(Modifier.height(8.dp))
                            themeGrid(Modifier.weight(1f), PaddingValues(top = 2.dp, bottom = 10.dp))
                        }
                    }
                } else {
                    Box(modifier = Modifier.padding(horizontal = 16.dp)) {
                        previewStage(availableHeight * 0.27f)
                    }
                    Spacer(Modifier.height(8.dp))
                    filterBar(16.dp)
                    Spacer(Modifier.height(8.dp))
                    themeGrid(Modifier.weight(1f), PaddingValues(start = 16.dp, end = 16.dp, top = 2.dp, bottom = 12.dp))
                }

                GalleryApplyBar(
                    inspectedTheme = inspectedTheme,
                    currentModel = currentDashboardModel,
                    isAlreadyActive = inspectedTheme == selectedTheme,
                    onApply = {
                        if (inspectedTheme != selectedTheme) {
                            haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                            onApplyTheme(inspectedTheme)
                        }
                    }
                )
            }
        }

        if (isZoomed) {
            GalleryZoomOverlay(
                bitmap = previewBitmap,
                themeName = inspectedTheme.displayName,
                positionLabel = if (inspectedIndex >= 0) "${inspectedIndex + 1} / ${filteredThemes.size}" else "",
                canStep = filteredThemes.size > 1,
                onPrev = { stepTheme(-1) },
                onNext = { stepTheme(1) },
                onClose = { isZoomed = false }
            )
        }
    }

    if (showDetailSheet) {
        ThemeDetailBottomSheet(
            theme = inspectedTheme,
            currentModel = currentDashboardModel,
            isFavorite = inspectedTheme in favoriteThemes,
            onToggleFavorite = { toggleFavorite(inspectedTheme) },
            onOpenUrl = onOpenUrl,
            onDismiss = { showDetailSheet = false }
        )
    }
}

/* -------------------------------------------------------------------------- */
/*  Pinned preview stage                                                       */
/* -------------------------------------------------------------------------- */

@Composable
private fun GalleryPreviewStage(
    bitmap: Bitmap?,
    aspect: Float,
    maxPreviewHeight: Dp,
    theme: DashboardTheme,
    isActive: Boolean,
    isFavorite: Boolean,
    onToggleFavorite: () -> Unit,
    onShowDetails: () -> Unit,
    isSimulatingRide: Boolean,
    onToggleSimulateRide: (Boolean) -> Unit,
    screen: GalleryPreviewScreen,
    isScreenCovered: Boolean,
    onSelectScreen: (GalleryPreviewScreen) -> Unit,
    scenario: GalleryPreviewScenario,
    onSelectScenario: (GalleryPreviewScenario) -> Unit,
    showKeepoutGuides: Boolean,
    onToggleKeepout: () -> Unit,
    canStep: Boolean,
    onPrev: () -> Unit,
    onNext: () -> Unit,
    onZoom: () -> Unit
) {
    Surface(
        color = DashColors.CardSurface,
        shape = DashShapes.Card,
        border = BorderStroke(1.dp, DashColors.CardBorder)
    ) {
        Column(
            modifier = Modifier.fillMaxWidth().padding(10.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            Box(modifier = Modifier.fillMaxWidth(), contentAlignment = Alignment.Center) {
                Box(
                    modifier = Modifier
                        .heightIn(max = maxPreviewHeight)
                        .aspectRatio(aspect)
                        .clip(DashShapes.Inner)
                        .background(Color.Black)
                        .then(rememberThemeSwipeModifier(enabled = canStep, onPrev = onPrev, onNext = onNext))
                        .clickable(onClick = onZoom),
                    contentAlignment = Alignment.Center
                ) {
                    if (bitmap != null) {
                        Image(
                            bitmap = bitmap.asImageBitmap(),
                            contentDescription = "主题画廊预览",
                            contentScale = ContentScale.Fit,
                            modifier = Modifier.fillMaxSize()
                        )
                    } else {
                        CircularProgressIndicator(
                            color = DashColors.Cyan,
                            strokeWidth = 2.dp,
                            modifier = Modifier.size(24.dp)
                        )
                    }

                    if (!isScreenCovered) {
                        val previewBrand = screen.profile.brand
                        val unsupportedText = if (previewBrand != null && !theme.compatibility.supports(previewBrand)) {
                            "不支持${previewBrand.displayName}"
                        } else {
                            "未声明适配此屏"
                        }
                        GalleryOverlayTag(
                            text = unsupportedText,
                            dotColor = DashColors.Amber,
                            modifier = Modifier.align(Alignment.TopStart).padding(8.dp)
                        )
                    }
                    GalleryOverlayTag(
                        text = if (showKeepoutGuides) "避让框：开" else "避让框",
                        dotColor = if (showKeepoutGuides) DashColors.Red else DashColors.TextTertiary,
                        modifier = Modifier
                            .align(Alignment.TopEnd)
                            .padding(8.dp)
                            .clip(DashShapes.Pill)
                            .clickable(onClick = onToggleKeepout)
                    )
                    Icon(
                        Icons.Default.Fullscreen,
                        contentDescription = "放大预览",
                        tint = Color.White.copy(alpha = 0.85f),
                        modifier = Modifier
                            .align(Alignment.BottomEnd)
                            .padding(8.dp)
                            .clip(CircleShape)
                            .background(Color.Black.copy(alpha = 0.55f))
                            .padding(4.dp)
                            .size(16.dp)
                    )
                    if (canStep) {
                        GalleryStepButton(
                            icon = Icons.AutoMirrored.Filled.KeyboardArrowLeft,
                            description = "上一个主题",
                            onClick = onPrev,
                            modifier = Modifier.align(Alignment.CenterStart).padding(start = 6.dp)
                        )
                        GalleryStepButton(
                            icon = Icons.AutoMirrored.Filled.KeyboardArrowRight,
                            description = "下一个主题",
                            onClick = onNext,
                            modifier = Modifier.align(Alignment.CenterEnd).padding(end = 6.dp)
                        )
                    }
                }
            }

            // Title + meta + preview-only Ride Simulation switch
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                Column(
                    modifier = Modifier.weight(1f),
                    verticalArrangement = Arrangement.spacedBy(2.dp)
                ) {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(5.dp)
                    ) {
                        Text(
                            theme.displayName,
                            color = DashColors.TextPrimary,
                            fontWeight = FontWeight.Bold,
                            fontSize = 17.sp,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                            modifier = Modifier.weight(1f, fill = false)
                        )
                        if (isActive) {
                            Pill("使用中", DashColors.Green)
                        }
                        GalleryFavoriteButton(
                            isFavorite = isFavorite,
                            themeName = theme.displayName,
                            onClick = onToggleFavorite,
                            size = 28.dp
                        )
                        Box(
                            modifier = Modifier
                                .size(26.dp)
                                .clip(CircleShape)
                                .clickable(onClick = onShowDetails),
                            contentAlignment = Alignment.Center
                        ) {
                            Icon(
                                Icons.Outlined.Info,
                                contentDescription = "查看主题简介与适配详情",
                                tint = DashColors.TextSecondary,
                                modifier = Modifier.size(17.dp)
                            )
                        }
                    }

                    Row(
                        modifier = Modifier.clickable(onClick = onShowDetails),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(3.dp)
                    ) {
                        Text(
                            "${screen.subtitleLabel} · ${theme.tier.shortBadge} · ${theme.author}",
                            color = DashColors.TextSecondary,
                            fontSize = 12.sp,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis
                        )
                        Icon(
                            Icons.AutoMirrored.Filled.KeyboardArrowRight,
                            contentDescription = null,
                            tint = DashColors.TextTertiary,
                            modifier = Modifier.size(14.dp)
                        )
                    }
                }

                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(4.dp)
                ) {
                    Text(
                        "模拟骑行",
                        color = if (isSimulatingRide) DashColors.Cyan else DashColors.TextSecondary,
                        fontSize = 12.5.sp,
                        fontWeight = FontWeight.Medium
                    )
                    Switch(
                        checked = isSimulatingRide,
                        onCheckedChange = onToggleSimulateRide,
                        modifier = Modifier.scale(0.84f),
                        colors = SwitchDefaults.colors(
                            checkedThumbColor = DashColors.OnCyan,
                            checkedTrackColor = DashColors.Cyan,
                            checkedBorderColor = DashColors.Cyan,
                            uncheckedThumbColor = DashColors.TextSecondary,
                            uncheckedTrackColor = DashColors.CardSurfaceHigh,
                            uncheckedBorderColor = Color(0x33FFFFFF)
                        )
                    )
                }
            }

            // Compact scenario + screen picker row
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                GallerySegmented(
                    options = GalleryPreviewScenario.entries.map { it to it.label },
                    selected = scenario,
                    onSelect = onSelectScenario,
                    modifier = Modifier.weight(1f)
                )
                GalleryScreenPicker(
                    selected = screen,
                    theme = theme,
                    isCovered = isScreenCovered,
                    onSelect = onSelectScreen
                )
            }
        }
    }
}

/* -------------------------------------------------------------------------- */
/*  Two-layer filter section                                                   */
/* -------------------------------------------------------------------------- */

@Composable
private fun GalleryFilterSection(
    selectedCategory: GalleryCategory,
    hasFavorites: Boolean,
    selectedStyleTag: ThemeStyleTag?,
    resultCount: Int,
    horizontalPadding: Dp = 0.dp,
    onSelectCategory: (GalleryCategory) -> Unit,
    onSelectStyleTag: (ThemeStyleTag?) -> Unit
) {
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Row(
            modifier = Modifier.fillMaxWidth().padding(horizontal = horizontalPadding + 2.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(18.dp)
        ) {
            GalleryCategory.entries.forEach { cat ->
                val isSel = cat == selectedCategory
                Column(
                    modifier = Modifier
                        .clip(RoundedCornerShape(6.dp))
                        .clickable { onSelectCategory(cat) }
                        .padding(top = 2.dp),
                    horizontalAlignment = Alignment.CenterHorizontally
                ) {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(3.dp)
                    ) {
                        if (cat == GalleryCategory.FAVORITES) {
                            Icon(
                                if (isSel || hasFavorites) Icons.Filled.Star else Icons.Outlined.StarBorder,
                                contentDescription = null,
                                tint = when {
                                    isSel -> DashColors.Cyan
                                    hasFavorites -> DashColors.Amber
                                    else -> DashColors.TextTertiary
                                },
                                modifier = Modifier.size(13.dp)
                            )
                        }
                        Text(
                            cat.label,
                            color = if (isSel) DashColors.Cyan else DashColors.TextSecondary,
                            fontWeight = if (isSel) FontWeight.Bold else FontWeight.Medium,
                            fontSize = 14.5.sp
                        )
                    }
                    Spacer(Modifier.height(4.dp))
                    Box(
                        modifier = Modifier
                            .width(22.dp)
                            .height(2.5.dp)
                            .clip(DashShapes.Pill)
                            .background(if (isSel) DashColors.Cyan else Color.Transparent)
                    )
                }
            }

            Spacer(Modifier.weight(1f))

            Text(
                "$resultCount 款",
                color = DashColors.TextTertiary,
                fontSize = 12.sp,
                fontFamily = FontFamily.Monospace
            )
        }

        LazyRow(
            contentPadding = PaddingValues(horizontal = horizontalPadding),
            horizontalArrangement = Arrangement.spacedBy(7.dp)
        ) {
            item(key = "all_styles") {
                GalleryStyleChip(
                    label = "全部风格",
                    selected = selectedStyleTag == null,
                    onClick = { onSelectStyleTag(null) }
                )
            }
            items(ThemeStyleTag.entries, key = { it.name }) { tag ->
                val isSel = selectedStyleTag == tag
                GalleryStyleChip(
                    label = tag.displayName,
                    selected = isSel,
                    onClick = { onSelectStyleTag(if (isSel) null else tag) }
                )
            }
        }
    }
}

@Composable
private fun GalleryStyleChip(
    label: String,
    selected: Boolean,
    onClick: () -> Unit
) {
    Surface(
        color = if (selected) DashColors.Cyan.copy(alpha = 0.18f) else DashColors.CardSurfaceHigh,
        shape = DashShapes.Pill,
        border = if (selected) BorderStroke(1.dp, DashColors.Cyan.copy(alpha = 0.48f)) else null,
        modifier = Modifier.clip(DashShapes.Pill).clickable(onClick = onClick)
    ) {
        Text(
            label,
            color = if (selected) DashColors.Cyan else DashColors.TextSecondary,
            fontSize = 12.sp,
            fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Medium,
            modifier = Modifier.padding(horizontal = 12.dp, vertical = 6.dp)
        )
    }
}

/* -------------------------------------------------------------------------- */
/*  2-column thumbnail grid card                                               */
/* -------------------------------------------------------------------------- */

@Composable
private fun GalleryThemeGridCard(
    theme: DashboardTheme,
    thumbnail: Bitmap?,
    aspect: Float,
    isInspected: Boolean,
    isActive: Boolean,
    isFavorite: Boolean,
    isCompatible: Boolean,
    onClick: () -> Unit,
    onToggleFavorite: () -> Unit
) {
    val borderColor by animateColorAsState(
        if (isInspected) DashColors.Cyan else DashColors.CardBorder,
        label = "galleryGridBorder"
    )
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .clip(DashShapes.Inner)
            .background(if (isInspected) DashColors.Cyan.copy(alpha = 0.08f) else DashColors.CardSurface)
            .border(if (isInspected) 1.8.dp else 1.dp, borderColor, DashShapes.Inner)
            .clickable(onClick = onClick)
    ) {
        Box(
            modifier = Modifier
                .fillMaxWidth()
                .padding(6.dp)
        ) {
            Box(
                modifier = Modifier
                    .fillMaxWidth()
                    .aspectRatio(aspect)
                    .clip(RoundedCornerShape(10.dp))
                    .background(Color.Black),
                contentAlignment = Alignment.Center
            ) {
                if (thumbnail != null) {
                    Image(
                        bitmap = thumbnail.asImageBitmap(),
                        contentDescription = theme.displayName,
                        contentScale = ContentScale.Fit,
                        modifier = Modifier.fillMaxSize()
                    )
                } else {
                    CircularProgressIndicator(
                        color = DashColors.Cyan,
                        strokeWidth = 1.8.dp,
                        modifier = Modifier.size(18.dp)
                    )
                }
            }

            Box(
                modifier = Modifier
                    .align(Alignment.TopEnd)
                    .padding(5.dp)
                    .size(24.dp)
                    .clip(CircleShape)
                    .background(Color.Black.copy(alpha = 0.55f))
                    .clickable(onClick = onToggleFavorite),
                contentAlignment = Alignment.Center
            ) {
                Icon(
                    if (isFavorite) Icons.Filled.Star else Icons.Outlined.StarBorder,
                    contentDescription = if (isFavorite) "取消收藏「${theme.displayName}」" else "收藏「${theme.displayName}」",
                    tint = if (isFavorite) DashColors.Amber else Color.White.copy(alpha = 0.85f),
                    modifier = Modifier.size(14.dp)
                )
            }
        }

        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(start = 10.dp, end = 10.dp, top = 2.dp, bottom = 10.dp),
            verticalArrangement = Arrangement.spacedBy(3.dp)
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(4.dp)
            ) {
                Text(
                    theme.displayName,
                    color = if (isInspected) DashColors.Cyan else DashColors.TextPrimary,
                    fontWeight = FontWeight.Bold,
                    fontSize = 14.sp,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f)
                )
                when {
                    isActive -> Text(
                        "使用中",
                        color = DashColors.Green,
                        fontSize = 11.sp,
                        fontWeight = FontWeight.SemiBold
                    )
                    isInspected -> Text(
                        "预览中",
                        color = DashColors.Cyan,
                        fontSize = 11.sp,
                        fontWeight = FontWeight.SemiBold
                    )
                    !isCompatible -> Icon(
                        Icons.Default.Warning,
                        contentDescription = "未声明适配当前尺寸",
                        tint = DashColors.Amber,
                        modifier = Modifier.size(13.dp)
                    )
                }
            }

            Text(
                "${theme.primaryStyleLabel} · ${theme.author}",
                color = DashColors.TextSecondary,
                fontSize = 11.5.sp,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis
            )
        }
    }
}

/* -------------------------------------------------------------------------- */
/*  Bottom CTA & Detail Bottom Sheet                                           */
/* -------------------------------------------------------------------------- */

@Composable
private fun GalleryApplyBar(
    inspectedTheme: DashboardTheme,
    currentModel: NinebotDashboardModel,
    isAlreadyActive: Boolean,
    onApply: () -> Unit
) {
    val isBlockedByBrand = inspectedTheme.capabilities.requiresNinebotBLE &&
        !inspectedTheme.compatibility.supports(currentModel.brand)
    val isDisabled = isAlreadyActive || isBlockedByBrand
    Box(
        modifier = Modifier
            .fillMaxWidth()
            .background(DashColors.BgObsidian)
            .navigationBarsPadding()
            .padding(horizontal = 16.dp, vertical = 10.dp)
    ) {
        Button(
            onClick = onApply,
            enabled = !isDisabled,
            modifier = Modifier.fillMaxWidth().height(54.dp),
            shape = RoundedCornerShape(18.dp),
            border = when {
                isBlockedByBrand -> BorderStroke(1.dp, DashColors.Amber.copy(alpha = 0.42f))
                isAlreadyActive -> BorderStroke(1.dp, DashColors.CardBorder)
                else -> null
            },
            colors = ButtonDefaults.buttonColors(
                containerColor = DashColors.Cyan,
                contentColor = DashColors.OnCyan,
                disabledContainerColor = DashColors.CardSurfaceHigh,
                disabledContentColor = if (isBlockedByBrand) DashColors.Amber else DashColors.TextSecondary
            )
        ) {
            if (isBlockedByBrand) {
                Icon(
                    Icons.Default.Warning,
                    contentDescription = null,
                    modifier = Modifier.size(18.dp)
                )
                Spacer(Modifier.width(8.dp))
            } else if (isAlreadyActive) {
                Icon(
                    Icons.Default.CheckCircle,
                    contentDescription = null,
                    modifier = Modifier.size(18.dp)
                )
                Spacer(Modifier.width(8.dp))
            }
            Text(
                when {
                    isBlockedByBrand -> "仅支持九号蓝牙车型，不支持${currentModel.brand.displayName}"
                    isAlreadyActive -> "当前已使用「${inspectedTheme.displayName}」"
                    else -> "应用「${inspectedTheme.displayName}」"
                },
                fontWeight = FontWeight.SemiBold,
                fontSize = 15.5.sp,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis
            )
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class, ExperimentalLayoutApi::class)
@Composable
private fun ThemeDetailBottomSheet(
    theme: DashboardTheme,
    currentModel: NinebotDashboardModel,
    isFavorite: Boolean,
    onToggleFavorite: () -> Unit,
    onOpenUrl: (String) -> Unit,
    onDismiss: () -> Unit
) {
    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
        containerColor = DashColors.CardSurface
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .navigationBarsPadding()
                .padding(start = 20.dp, end = 20.dp, bottom = 24.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                Text(
                    theme.displayName,
                    color = DashColors.TextPrimary,
                    fontWeight = FontWeight.Bold,
                    fontSize = 20.sp,
                    modifier = Modifier.weight(1f, fill = false)
                )
                Pill(theme.tier.displayName, if (theme.isCommunity) DashColors.Purple else DashColors.Cyan)
                Spacer(Modifier.weight(1f))
                GalleryFavoriteButton(
                    isFavorite = isFavorite,
                    themeName = theme.displayName,
                    onClick = onToggleFavorite
                )
            }

            Text(
                theme.themeDescription,
                color = DashColors.TextPrimary.copy(alpha = 0.92f),
                fontSize = 14.sp,
                lineHeight = 20.sp
            )

            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                Icon(
                    Icons.Default.Person,
                    contentDescription = null,
                    tint = DashColors.TextSecondary,
                    modifier = Modifier.size(16.dp)
                )
                Text(
                    "作者：${theme.author}",
                    color = DashColors.TextSecondary,
                    fontSize = 13.sp,
                    fontWeight = FontWeight.Medium
                )
                val githubUrl = theme.authorUrl
                if (githubUrl != null && githubUrl.startsWith("https://github.com/")) {
                    Row(
                        modifier = Modifier
                            .clip(DashShapes.Pill)
                            .background(DashColors.Cyan.copy(alpha = 0.14f))
                            .clickable { onOpenUrl(githubUrl) }
                            .padding(horizontal = 10.dp, vertical = 4.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(3.dp)
                    ) {
                        Text("GitHub 主页", color = DashColors.Cyan, fontSize = 11.5.sp, fontWeight = FontWeight.SemiBold)
                        Icon(
                            Icons.AutoMirrored.Filled.OpenInNew,
                            contentDescription = "打开 GitHub 主页",
                            tint = DashColors.Cyan,
                            modifier = Modifier.size(12.dp)
                        )
                    }
                }
            }

            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .clip(DashShapes.Inner)
                    .background(DashColors.BgObsidian.copy(alpha = 0.72f))
                    .padding(12.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                CompatibilityTagRow("视觉风格") {
                    if (theme.styleTags.isEmpty()) {
                        Pill(theme.shortTag, DashColors.Cyan)
                    } else {
                        theme.styleTags.forEach { tag ->
                            Pill(tag.displayName, DashColors.Cyan)
                        }
                    }
                }
                CompatibilityTagRow("适配品牌") {
                    theme.compatibility.brands.forEach { brand ->
                        Pill(brand.badgeLabel, if (brand.isCastingSupported) DashColors.Green else DashColors.Blue)
                    }
                    if (theme.compatibility.supportsAllBrands) {
                        Pill("全品牌自适应", DashColors.Cyan)
                    }
                }
                CompatibilityTagRow("适配尺寸") {
                    theme.compatibility.screens.forEach { sz ->
                        val isCur = sz == currentModel.screenSize
                        Pill(sz.displayName, if (isCur) DashColors.Cyan else DashColors.TextSecondary)
                    }
                    if (theme.compatibility.supportsAllScreens) {
                        Pill("全尺寸响应式", DashColors.Green)
                    }
                }
                CompatibilityTagRow("渲染特性") {
                    if (theme.capabilities.supportsNavigation) {
                        Pill("高德导航热插拔", DashColors.Cyan)
                    }
                    if (theme.isLightAppearance) {
                        Pill("强光浅色底", DashColors.Amber)
                    } else {
                        Pill("深色座舱", DashColors.TextSecondary)
                    }
                    if (theme.isContinuousDynamic) {
                        Pill("常驻动效", DashColors.Purple)
                    }
                    if (theme.capabilities.hasCustomNitroEffect) {
                        Pill("专属氮气特效", DashColors.Purple)
                    }
                    if (theme.capabilities.requiresNinebotBLE) {
                        Pill("需九号蓝牙凭证", DashColors.Amber)
                    }
                }
            }

            if (!theme.compatibility.supports(currentModel)) {
                val mismatchText = if (!theme.compatibility.supports(currentModel.brand)) {
                    "当前设置为「${currentModel.displayName}」，该主题仅支持${theme.compatibility.compactBrandsSummary}，不支持${currentModel.brand.displayName}。"
                } else {
                    "当前设置为「${currentModel.displayName}」，该主题未声明适配此尺寸，切换后将使用兜底缩放。"
                }
                Row(
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Icon(
                        Icons.Default.Warning,
                        contentDescription = null,
                        tint = DashColors.Amber,
                        modifier = Modifier.size(15.dp)
                    )
                    Text(
                        mismatchText,
                        color = DashColors.Amber,
                        fontSize = 12.sp,
                        lineHeight = 17.sp
                    )
                }
            } else if (theme.capabilities.requiresNinebotBLE) {
                Row(
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Icon(
                        Icons.Outlined.Info,
                        contentDescription = null,
                        tint = DashColors.Cyan,
                        modifier = Modifier.size(15.dp)
                    )
                    Text(
                        "此主题需配对九号原厂蓝牙凭证以读取实时档位，换挡瞬间触发居中巨字与全屏冲击波变色特效（未配对时可在模拟骑行预览）。",
                        color = DashColors.TextSecondary,
                        fontSize = 12.sp,
                        lineHeight = 17.sp
                    )
                }
            }
        }
    }
}

/* -------------------------------------------------------------------------- */
/*  Shared gallery controls & empty states                                     */
/* -------------------------------------------------------------------------- */

@Composable
private fun rememberThemeSwipeModifier(
    enabled: Boolean,
    onPrev: () -> Unit,
    onNext: () -> Unit
): Modifier {
    if (!enabled) return Modifier
    val currentPrev by rememberUpdatedState(onPrev)
    val currentNext by rememberUpdatedState(onNext)
    val threshold = with(LocalDensity.current) { 48.dp.toPx() }
    return Modifier.pointerInput(threshold) {
        var total = 0f
        detectHorizontalDragGestures(
            onDragStart = { total = 0f },
            onDragEnd = {
                when {
                    total <= -threshold -> currentNext()
                    total >= threshold -> currentPrev()
                }
                total = 0f
            },
            onDragCancel = { total = 0f }
        ) { change, dragAmount ->
            change.consume()
            total += dragAmount
        }
    }
}

@Composable
private fun GalleryStepButton(
    icon: androidx.compose.ui.graphics.vector.ImageVector,
    description: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier
) {
    Box(
        modifier = modifier
            .size(34.dp)
            .clip(CircleShape)
            .background(Color.Black.copy(alpha = 0.5f))
            .clickable(onClick = onClick),
        contentAlignment = Alignment.Center
    ) {
        Icon(icon, contentDescription = description, tint = Color.White.copy(alpha = 0.92f), modifier = Modifier.size(22.dp))
    }
}

@Composable
private fun GalleryScreenPicker(
    selected: GalleryPreviewScreen,
    theme: DashboardTheme,
    isCovered: Boolean,
    onSelect: (GalleryPreviewScreen) -> Unit
) {
    var expanded by remember { mutableStateOf(false) }
    Box {
        Row(
            modifier = Modifier
                .clip(DashShapes.Small)
                .background(DashColors.BgObsidian)
                .border(1.dp, DashColors.CardBorder, DashShapes.Small)
                .clickable { expanded = true }
                .padding(start = 10.dp, end = 4.dp, top = 7.dp, bottom = 7.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(5.dp)
        ) {
            Box(
                Modifier
                    .size(6.dp)
                    .clip(CircleShape)
                    .background(if (isCovered) DashColors.Green else DashColors.Amber)
            )
            Text(
                selected.label,
                color = DashColors.TextPrimary,
                fontSize = 12.sp,
                fontWeight = FontWeight.SemiBold,
                maxLines = 1
            )
            Icon(
                Icons.Default.ArrowDropDown,
                contentDescription = "切换预览屏幕",
                tint = DashColors.TextSecondary,
                modifier = Modifier.size(18.dp)
            )
        }
        DropdownMenu(
            expanded = expanded,
            onDismissRequest = { expanded = false },
            modifier = Modifier.background(DashColors.CardSurfaceHigh)
        ) {
            GalleryPreviewScreen.entries.forEach { option ->
                val covered = option.profile.isCoveredBy(theme.compatibility)
                DropdownMenuItem(
                    text = {
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(8.dp)
                        ) {
                            Text(
                                option.label,
                                color = if (option == selected) DashColors.Cyan else DashColors.TextPrimary,
                                fontSize = 14.sp,
                                fontWeight = if (option == selected) FontWeight.SemiBold else FontWeight.Normal
                            )
                            if (!covered) {
                                Text("未声明适配", color = DashColors.Amber, fontSize = 11.sp)
                            }
                        }
                    },
                    trailingIcon = {
                        if (option == selected) {
                            Icon(Icons.Default.Check, contentDescription = null, tint = DashColors.Cyan, modifier = Modifier.size(18.dp))
                        }
                    },
                    onClick = {
                        expanded = false
                        onSelect(option)
                    }
                )
            }
        }
    }
}

@Composable
private fun <T> GallerySegmented(
    options: List<Pair<T, String>>,
    selected: T,
    onSelect: (T) -> Unit,
    modifier: Modifier = Modifier
) {
    Row(
        modifier = modifier
            .clip(DashShapes.Small)
            .background(DashColors.BgObsidian)
            .border(1.dp, DashColors.CardBorder, DashShapes.Small)
            .padding(3.dp),
        horizontalArrangement = Arrangement.spacedBy(3.dp)
    ) {
        options.forEach { (value, label) ->
            val isSel = value == selected
            val bg by animateColorAsState(if (isSel) DashColors.CardSurfaceHigh else Color.Transparent, label = "gallerySeg")
            Box(
                modifier = Modifier
                    .weight(1f)
                    .clip(RoundedCornerShape(8.dp))
                    .background(bg)
                    .then(
                        if (isSel) Modifier.border(1.dp, DashColors.Cyan.copy(alpha = 0.45f), RoundedCornerShape(8.dp))
                        else Modifier
                    )
                    .clickable { onSelect(value) }
                    .padding(vertical = 5.dp, horizontal = 2.dp),
                contentAlignment = Alignment.Center
            ) {
                Text(
                    label,
                    color = if (isSel) DashColors.Cyan else DashColors.TextSecondary,
                    fontWeight = if (isSel) FontWeight.SemiBold else FontWeight.Medium,
                    fontSize = 12.sp,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis
                )
            }
        }
    }
}

@Composable
private fun GalleryZoomOverlay(
    bitmap: Bitmap?,
    themeName: String,
    positionLabel: String,
    canStep: Boolean,
    onPrev: () -> Unit,
    onNext: () -> Unit,
    onClose: () -> Unit
) {
    Box(
        modifier = Modifier
            .fillMaxSize()
            .background(Color.Black.copy(alpha = 0.95f))
            .then(rememberThemeSwipeModifier(enabled = canStep, onPrev = onPrev, onNext = onNext))
            .clickable(
                interactionSource = remember { MutableInteractionSource() },
                indication = null,
                onClick = onClose
            )
            .windowInsetsPadding(WindowInsets.safeDrawing)
            .padding(12.dp),
        contentAlignment = Alignment.Center
    ) {
        if (bitmap != null) {
            Image(
                bitmap = bitmap.asImageBitmap(),
                contentDescription = "主题全尺寸预览",
                contentScale = ContentScale.Fit,
                modifier = Modifier.fillMaxSize().padding(vertical = 36.dp)
            )
        }
        Row(
            modifier = Modifier.align(Alignment.TopCenter),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            Text(themeName, color = Color.White, fontWeight = FontWeight.Bold, fontSize = 16.sp)
            if (positionLabel.isNotEmpty()) {
                Text(positionLabel, color = Color.White.copy(alpha = 0.6f), fontSize = 12.sp, fontFamily = FontFamily.Monospace)
            }
        }
        Text(
            if (canStep) "左右滑动切换主题，轻点任意处返回" else "轻点任意处返回",
            color = Color.White.copy(alpha = 0.55f),
            fontSize = 12.sp,
            modifier = Modifier.align(Alignment.BottomCenter)
        )
        if (canStep) {
            GalleryStepButton(
                icon = Icons.AutoMirrored.Filled.KeyboardArrowLeft,
                description = "上一个主题",
                onClick = onPrev,
                modifier = Modifier.align(Alignment.CenterStart)
            )
            GalleryStepButton(
                icon = Icons.AutoMirrored.Filled.KeyboardArrowRight,
                description = "下一个主题",
                onClick = onNext,
                modifier = Modifier.align(Alignment.CenterEnd)
            )
        }
    }
}

@Composable
private fun GalleryFavoriteButton(
    isFavorite: Boolean,
    themeName: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    size: Dp = 34.dp
) {
    Box(
        modifier = modifier
            .size(size)
            .clip(CircleShape)
            .clickable(onClick = onClick),
        contentAlignment = Alignment.Center
    ) {
        Icon(
            if (isFavorite) Icons.Filled.Star else Icons.Outlined.StarBorder,
            contentDescription = if (isFavorite) "取消收藏「$themeName」" else "收藏「$themeName」",
            tint = if (isFavorite) DashColors.Amber else DashColors.TextTertiary,
            modifier = Modifier.size(19.dp)
        )
    }
}

@Composable
private fun FavoritesEmptyCard() {
    Surface(
        color = DashColors.CardSurface,
        shape = DashShapes.Card,
        border = BorderStroke(1.dp, DashColors.Amber.copy(alpha = 0.35f))
    ) {
        Column(
            modifier = Modifier.fillMaxWidth().padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                Icon(Icons.Outlined.StarBorder, null, tint = DashColors.Amber, modifier = Modifier.size(22.dp))
                Text(
                    "还没有收藏的主题",
                    color = DashColors.TextPrimary,
                    fontWeight = FontWeight.Bold,
                    fontSize = 16.sp
                )
            }
            Text(
                "点击任意主题卡片右上角的 ☆ 即可收藏。收藏的主题会集中显示在这里，并在「仪表」首页显示快捷切换条。",
                color = DashColors.TextSecondary,
                fontSize = 12.5.sp,
                lineHeight = 18.sp
            )
        }
    }
}

@Composable
private fun FilteredStyleEmptyCard(
    styleLabel: String,
    onResetStyle: () -> Unit
) {
    Surface(
        color = DashColors.CardSurface,
        shape = DashShapes.Card,
        border = BorderStroke(1.dp, DashColors.CardBorder)
    ) {
        Column(
            modifier = Modifier.fillMaxWidth().padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp)
        ) {
            Text(
                "该分类下暂无「$styleLabel」风格主题",
                color = DashColors.TextPrimary,
                fontWeight = FontWeight.SemiBold,
                fontSize = 15.sp
            )
            Surface(
                color = DashColors.Cyan.copy(alpha = 0.16f),
                shape = DashShapes.Pill,
                modifier = Modifier.clip(DashShapes.Pill).clickable(onClick = onResetStyle)
            ) {
                Text(
                    "查看全部风格",
                    color = DashColors.Cyan,
                    fontSize = 12.5.sp,
                    fontWeight = FontWeight.SemiBold,
                    modifier = Modifier.padding(horizontal = 14.dp, vertical = 7.dp)
                )
            }
        }
    }
}

@Composable
private fun CommunityEmptyCard(onOpenUrl: (String) -> Unit) {
    Surface(
        color = DashColors.CardSurface,
        shape = DashShapes.Card,
        border = BorderStroke(1.dp, DashColors.Purple.copy(alpha = 0.35f))
    ) {
        Column(
            modifier = Modifier.fillMaxWidth().padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            Text(
                "欢迎共创社区主题",
                color = DashColors.TextPrimary,
                fontWeight = FontWeight.Bold,
                fontSize = 16.sp
            )
            Text(
                "基于单文件矢量引擎，只需提交 1 个 Swift 主题文件即可自动同步 iOS / Android 双端。",
                color = DashColors.TextSecondary,
                fontSize = 12.5.sp,
                lineHeight = 18.sp
            )
            Button(
                onClick = { onOpenUrl("https://github.com/zyfzsi/NinebotDash") },
                modifier = Modifier.fillMaxWidth().height(42.dp),
                shape = DashShapes.Small,
                colors = ButtonDefaults.buttonColors(
                    containerColor = DashColors.Purple.copy(alpha = 0.20f),
                    contentColor = DashColors.Purple
                )
            ) {
                Icon(Icons.AutoMirrored.Filled.OpenInNew, null, modifier = Modifier.size(15.dp))
                Spacer(Modifier.width(6.dp))
                Text("前往 GitHub 了解投稿规范", fontWeight = FontWeight.SemiBold, fontSize = 13.5.sp)
            }
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun CompatibilityTagRow(label: String, content: @Composable () -> Unit) {
    Row(
        modifier = Modifier.fillMaxWidth(),
        verticalAlignment = Alignment.Top,
        horizontalArrangement = Arrangement.spacedBy(8.dp)
    ) {
        Text(
            label,
            color = DashColors.TextTertiary,
            fontSize = 11.5.sp,
            fontWeight = FontWeight.SemiBold,
            modifier = Modifier.width(56.dp).padding(top = 3.dp)
        )
        FlowRow(
            modifier = Modifier.weight(1f),
            horizontalArrangement = Arrangement.spacedBy(6.dp),
            verticalArrangement = Arrangement.spacedBy(6.dp)
        ) {
            content()
        }
    }
}

@Composable
private fun GalleryOverlayTag(text: String, dotColor: Color, modifier: Modifier = Modifier) {
    Row(
        modifier = modifier
            .clip(DashShapes.Pill)
            .background(Color.Black.copy(alpha = 0.62f))
            .padding(horizontal = 8.dp, vertical = 4.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(5.dp)
    ) {
        Box(Modifier.size(6.dp).clip(CircleShape).background(dotColor))
        Text(text, color = Color.White.copy(alpha = 0.92f), fontSize = 10.5.sp, fontWeight = FontWeight.SemiBold)
    }
}
