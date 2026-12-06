package com.ninebotfighterhud.app.services

import android.app.Application
import android.graphics.Bitmap
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import com.ninebotfighterhud.app.BuildConfig
import com.ninebotfighterhud.app.core.bms.YYBMSPeakTracker
import com.ninebotfighterhud.app.core.diagnostics.AppReleaseUpdateInfo
import com.ninebotfighterhud.app.core.diagnostics.AppUpdateChecker
import com.ninebotfighterhud.app.core.diagnostics.DiagnosticCategory
import com.ninebotfighterhud.app.core.diagnostics.DiagnosticDoctor
import com.ninebotfighterhud.app.core.diagnostics.DiagnosticFinding
import com.ninebotfighterhud.app.core.diagnostics.DiagnosticHealthSnapshot
import com.ninebotfighterhud.app.core.diagnostics.DiagnosticLevel
import com.ninebotfighterhud.app.core.diagnostics.DiagnosticSeverity
import com.ninebotfighterhud.app.core.diagnostics.DiagnosticStore
import com.ninebotfighterhud.app.core.models.AppSettings
import com.ninebotfighterhud.app.core.models.GeoCoordinate
import com.ninebotfighterhud.app.core.models.HUDRenderState
import com.ninebotfighterhud.app.core.models.HUDThemeStyle
import com.ninebotfighterhud.app.core.models.NavDisplayMode
import com.ninebotfighterhud.app.core.models.HUDNavWindowMode
import com.ninebotfighterhud.app.core.models.POITip
import com.ninebotfighterhud.app.core.models.RecentDestination
import com.ninebotfighterhud.app.core.models.TelemetrySourceBadge
import com.ninebotfighterhud.app.core.models.YYBMSReading
import com.ninebotfighterhud.app.core.navigation.AmapException
import com.ninebotfighterhud.app.core.navigation.AmapWebService
import com.ninebotfighterhud.app.core.navigation.CoordinateTransform
import com.ninebotfighterhud.app.core.navigation.NavigationEngine
import com.ninebotfighterhud.app.core.rendering.FighterHUDRenderer
import com.ninebotfighterhud.app.core.telemetry.DisplayTelemetryAnimator
import com.ninebotfighterhud.app.core.telemetry.HallGPSSpeedCalibrator
import com.ninebotfighterhud.app.core.telemetry.MockRideSimulator
import com.ninebotfighterhud.app.core.telemetry.NitroBoostEngine
import com.ninebotfighterhud.app.core.weather.AmapWeatherService
import com.ninebotfighterhud.app.core.weather.WeatherHUDState
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import java.io.File
import java.util.Locale
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.math.max
import kotlin.math.min
import kotlin.math.round
import kotlin.math.roundToInt

data class LiveMetrics(
    val powerWatts: Int? = null,
    val peakPowerWatts: Int = 0,
    val peakRegenWatts: Int = 0,
    val longitudinalG: Double = 0.0,
    val socPercent: Int? = null,
    val voltageVolts: Double? = null,
    val tripDistanceKm: Double = 0.0,
    val maxSpeedKmh: Double = 0.0,
    val bmsHasAlarm: Boolean = false,
    val activeBMSReading: YYBMSReading? = null,
    val navTurnSummary: String = "",
    val navRemainingSummary: String = "",
    val navETASummary: String = "",
    val speedKmh: Double = 0.0,
    val sourceBadge: TelemetrySourceBadge = TelemetrySourceBadge.GPS_ONLY
)

data class AppCoordinatorUiState(
    val settings: AppSettings = AppSettings(),
    val amapKeyStatus: String = "未配置高德 Web 服务 Key",
    val isVerifyingKey: Boolean = false,
    val searchResults: List<POITip> = emptyList(),
    val isSearchingPOI: Boolean = false,
    val recentDestinations: List<RecentDestination> = emptyList(),
    val navStatusBanner: String? = null,
    val isNavigating: Boolean = false,
    val activeRouteDestinationName: String? = null,
    val castTelemetry: NinebotCastEngine.CastTelemetry = NinebotCastEngine.CastTelemetry(),
    val diagnosticAlertCount: Int = 0,
    val diagnosticEntryCount: Int = 0,
    val diagnosticRevision: Long = 0L,
    val availableUpdate: AppReleaseUpdateInfo? = null,
    val dismissedUpdateVersion: String? = null,
    val isCheckingUpdate: Boolean = false,
    val updateCheckStatusText: String = "尚未检查",
    val weatherState: WeatherHUDState = WeatherHUDState(),
    val pendingCalibrationSuggestion: HallGPSSpeedCalibrator.CalibrationSuggestion? = null,
    val showWhatsNewSheet: Boolean = false
) {
    val shouldShowUpdateBanner: Boolean
        get() = availableUpdate != null && dismissedUpdateVersion != availableUpdate.latestVersion
}

class AppCoordinator(application: Application) : AndroidViewModel(application) {
    val storage = SecureStorage(application)
    val diagnosticStore: DiagnosticStore = DiagnosticStore(
        maxEntries = 1500,
        persistenceFile = File(File(application.filesDir, "Diagnostics"), "session-latest.jsonl"),
        loadAsync = true
    )
    val bmsManager = YYBMSBluetoothManager(application, storage)
    val vehicleBLEManager = NinebotVehicleBLEManager(application, storage)
    val telemetryManager = LiveTelemetryManager(application)

    private val amapService = AmapWebService(application)
    private val weatherService = AmapWeatherService(application)
    val p2pManager = NinebotP2pManager(application)
    private val navEngine = NavigationEngine()
    private val castEngine = NinebotCastEngine(application)
    private val previewRenderer = FighterHUDRenderer()
    private val mockSimulator = MockRideSimulator()
    private val displayAnimator = DisplayTelemetryAnimator()
    private val hallCalibrator = HallGPSSpeedCalibrator()
    private val peakTracker = YYBMSPeakTracker()
    private val nitroEngine = NitroBoostEngine()

    private val _uiState = MutableStateFlow(AppCoordinatorUiState())
    val uiState: StateFlow<AppCoordinatorUiState> = _uiState.asStateFlow()

    private val _metrics = MutableStateFlow(LiveMetrics())
    val metrics: StateFlow<LiveMetrics> = _metrics.asStateFlow()

    private val _previewBitmap = MutableStateFlow<Bitmap?>(null)
    val previewBitmap: StateFlow<Bitmap?> = _previewBitmap.asStateFlow()

    private val mainHandler = Handler(Looper.getMainLooper())
    private val previewExecutor = Executors.newSingleThreadExecutor { r ->
        Thread(r, "NinebotHUD-Preview").apply { isDaemon = true }
    }
    private val previewInFlight = AtomicBoolean(false)
    private val previewBitmapRing = arrayOfNulls<Bitmap>(3)
    private var previewBitmapIndex = 0
    @Volatile
    private var cachedWifiIP: String? = null
    private var searchJob: Job? = null
    private var routeJob: Job? = null
    private var mapFetchJob: Job? = null

    var activeTabIndex: Int = 0
        set(value) {
            field = value
            if (value == 0 || value == 2) scheduleImmediateFrameRender()
        }
    var isFullScreenPresented: Boolean = false
        set(value) {
            field = value
            if (value) scheduleImmediateFrameRender()
        }
    var isThemeGalleryPresented: Boolean = false
        set(value) {
            field = value
            if (value) scheduleImmediateFrameRender()
        }

    private var cachedAmapKey: String = ""
    private var latestMockReading: YYBMSReading? = null
    private var lastFrameTickUptime = 0.0
    private var lastMetricsPublishedAt = 0.0
    private var lastPreviewRenderedAt = 0.0
    private var lastMapFetchLocation: GeoCoordinate? = null
    private var lastMapFetchAt = 0.0
    private var isFetchingMap = false
    private var isRerouting = false
    private val animStartUptime = uptimeSec()
    private var lastHealthAuditAt = 0.0
    private var avgPreviewRenderMs = 0.0
    private var amapRequestSuccessCount = 0
    private var amapRequestFailCount = 0
    private var amapLastErrorCode: String? = null
    private var amapLastErrorMessage: String? = null
    private var lastWeatherFetchAt = 0.0
    private var lastWeatherFetchSucceeded = false
    private var lastRegeoCoord: GeoCoordinate? = null
    private var cachedAdcode: String? = null
    private var isFetchingWeather = false
    private var mockRainPreviewSinceUptime = 0.0
    private var tripMaxSpeedKmh = 0.0
    private var vehicleTripBaseOffsetKm: Double? = null
    private var isAppInBackground = false
    private var renderAnomalyCount = 0
    private var lastRenderAnomaly: String? = null
    private var lastRenderAnomalyLogAt = 0.0
    private var lastBMSTelemetryLogAt = 0.0
    private val powerHistoryWatts = ArrayDeque<Int>()
    private var lastPowerSampleAt = 0.0
    private var gaugeSweepStartUptime = 0.0

    private var frameSchedulerRunning = false
    private val frameTickRunnable = object : Runnable {
        override fun run() {
            if (!frameSchedulerRunning) return
            onFrameTick(forceMetrics = false)
            val delayMs = if (_uiState.value.castTelemetry.isCasting && _uiState.value.settings.effectiveFPS >= 25) 16L else 33L
            mainHandler.postDelayed(this, delayMs)
        }
    }

    init {
        val rawLoaded = storage.loadSettings()
        val loadedSettings = rawLoaded.normalized().copy(mockNitroPreviewEnabled = false)
        if (loadedSettings != rawLoaded) {
            storage.saveSettings(loadedSettings)
        }
        val loadedRecents = storage.loadRecentDestinations()
        cachedAmapKey = storage.loadAmapKey()
        _uiState.value = _uiState.value.copy(
            settings = loadedSettings,
            recentDestinations = loadedRecents,
            amapKeyStatus = if (cachedAmapKey.isNotEmpty()) "已安全保存高德 Web 服务 Key（加密存储）" else "未配置高德 Web 服务 Key",
            showWhatsNewSheet = loadedSettings.lastSeenWhatsNewVersion != BuildConfig.VERSION_NAME
        )

        setupCallbacks()
        bmsManager.setCurrentPolarity(loadedSettings.bmsCurrentPolarity)
        vehicleBLEManager.tirePressureEnabled = loadedSettings.ninebotTirePressureEnabled
        telemetryManager.updateFusionConfig(loadedSettings.gpsLagPreset, loadedSettings.bumpFilterLevel)

        recordDiagnostic(
            level = DiagnosticLevel.INFO,
            category = DiagnosticCategory.SYSTEM,
            code = "APP_LAUNCH",
            message = "九号骑行仪表g Android 启动完成",
            metadata = mapOf(
                "version" to BuildConfig.VERSION_NAME,
                "theme" to loadedSettings.themeStyle.rawValue,
                "screen" to loadedSettings.screenSize.rawValue,
                "mock" to if (loadedSettings.mockModeEnabled) "1" else "0"
            )
        )

        startFrameScheduler()
        if (!loadedSettings.mockModeEnabled) {
            telemetryManager.start()
            if (bmsManager.state.value.boundDeviceAddress != null) bmsManager.start()
            if (vehicleBLEManager.state.value.credentials?.isConfigured == true) vehicleBLEManager.connectIfConfigured()
        }
        refreshDiagnosticBadge()
        scheduleImmediateFrameRender()

        CastForegroundService.onStopRequested = {
            mainHandler.post { if (_uiState.value.castTelemetry.isCasting) toggleCasting() }
        }

        viewModelScope.launch {
            delay(2500L)
            checkForUpdates(manual = false)
        }
    }

    fun currentAmapKey(): String = cachedAmapKey

    fun onPermissionsGranted() {
        val s = _uiState.value.settings
        if (!s.mockModeEnabled) {
            telemetryManager.start()
            if (bmsManager.state.value.boundDeviceAddress != null) bmsManager.start()
            if (vehicleBLEManager.state.value.credentials?.isConfigured == true) vehicleBLEManager.connectIfConfigured()
        }
        refreshDiagnosticBadge()
    }

    private fun setupCallbacks() {
        val anomalyHandler: (String, String) -> Unit = { themeTag, rawText ->
            mainHandler.post {
                renderAnomalyCount += 1
                lastRenderAnomaly = "[$themeTag] $rawText"
                val now = uptimeSec()
                if (now - lastRenderAnomalyLogAt >= 5.0) {
                    lastRenderAnomalyLogAt = now
                    recordDiagnostic(
                        DiagnosticLevel.WARN,
                        DiagnosticCategory.SYSTEM,
                        "HUD_RENDER_ANOMALY",
                        "HUD 渲染哨兵拦截异常文本（已自动替换为 --）：[$themeTag] $rawText",
                        mapOf("theme" to themeTag, "count" to renderAnomalyCount.toString())
                    )
                    refreshDiagnosticBadge()
                }
            }
        }
        previewRenderer.onRenderAnomaly = anomalyHandler
        castEngine.onRenderAnomaly = anomalyHandler

        bmsManager.onReading = { reading ->
            if (!_uiState.value.settings.mockModeEnabled) {
                peakTracker.ingest(reading)
                val now = uptimeSec()
                if (lastBMSTelemetryLogAt == 0.0 || (_uiState.value.castTelemetry.isCasting && now - lastBMSTelemetryLogAt >= 60.0)) {
                    lastBMSTelemetryLogAt = now
                    val aStr = reading.current?.let { String.format(Locale.US, "%+.1fA", it) } ?: "--A"
                    val wStr = reading.power?.let { "${it}W" } ?: "--W"
                    val socStr = reading.soc?.let { "$it%" } ?: "--%"
                    recordDiagnostic(
                        DiagnosticLevel.INFO,
                        DiagnosticCategory.BMS,
                        "BMS_TELEMETRY",
                        "彦阳遥测采样：${String.format(Locale.US, "%.1fV", reading.voltage)} · $aStr · $wStr · SOC $socStr（方向=${_uiState.value.settings.bmsCurrentPolarity.title}）"
                    )
                }
            }
        }
        bmsManager.onUnbound = {
            peakTracker.reset()
            lastBMSTelemetryLogAt = 0.0
            scheduleImmediateFrameRender()
        }
        bmsManager.onLog = { msg ->
            val lvl = if (msg.contains("失败") || msg.contains("超时") || msg.contains("未授权") || msg.contains("关闭")) DiagnosticLevel.WARN else DiagnosticLevel.INFO
            recordDiagnostic(lvl, DiagnosticCategory.BMS, "BMS_STATE", msg)
        }
        vehicleBLEManager.onLog = { msg ->
            val lvl = if (msg.contains("失败") || msg.contains("超时") || msg.contains("拒绝") || msg.contains("无应答")) DiagnosticLevel.WARN else DiagnosticLevel.INFO
            recordDiagnostic(lvl, DiagnosticCategory.CAST, "NB_BLE", msg)
        }
        vehicleBLEManager.onSpeedUpdate = { _, _ ->
            val s = _uiState.value.settings
            if (!s.mockModeEnabled && s.preferNinebotBLESpeed && _uiState.value.castTelemetry.isCasting) {
                if (Looper.myLooper() == Looper.getMainLooper()) {
                    onFrameTick(forceMetrics = false)
                } else {
                    mainHandler.post { onFrameTick(forceMetrics = false) }
                }
            }
        }
        vehicleBLEManager.onDashboardRequestedStop = {
            if (_uiState.value.castTelemetry.isCasting) {
                castEngine.stop()
                telemetryManager.setBackgroundKeepAliveEnabled(false)
                if (isAppInBackground) stopFrameScheduler()
                recordDiagnostic(DiagnosticLevel.INFO, DiagnosticCategory.CAST, "CAST_STOP_BY_DASH", "车机主动退屏（0x71/0xFF），已联动停止 UDP 推流与后台保活")
            }
        }
        p2pManager.onGroupOwnerConnected = { goIp ->
            mainHandler.post {
                updateSettings { it.copy(targetIP = goIp) }
                appendLog("Wi-Fi Direct 已直连车机：$goIp")
            }
        }
        telemetryManager.onGPSLocationUpdate = { coord, speedKmh, courseDeg, hAcc ->
            if (!_uiState.value.settings.mockModeEnabled) {
                val uptime = uptimeSec()
                navEngine.updateLocation(
                    wgs84 = coord,
                    speedKmh = speedKmh,
                    uptime = uptime,
                    courseDegrees = courseDeg,
                    horizontalAccuracy = hAcc
                )?.let { triggerAutoReroute(it) }
                if (navEngine.didAutoArrive && _uiState.value.isNavigating) {
                    _uiState.value = _uiState.value.copy(
                        isNavigating = false,
                        activeRouteDestinationName = null,
                        navStatusBanner = "已到达目的地，导航已自动结束"
                    )
                    appendLog("已抵达目的地（≤25m 保持 3 秒），自动结束导航")
                    scheduleImmediateFrameRender()
                }
                evaluateHallGPSCalibration(uptime)
                maybeRefreshDarkMapSnapshot(coord, uptime)
                maybeRefreshWeather(coord, uptime)
            }
        }
        telemetryManager.onDiagnosticEvent = { lvl, code, msg, meta ->
            mainHandler.post { recordDiagnostic(lvl, DiagnosticCategory.TELEMETRY, code, msg, meta) }
        }
        castEngine.onTelemetryUpdate = { tel ->
            val prev = _uiState.value.castTelemetry
            if (prev != tel) {
                if (tel.localWiFiIP != null) cachedWifiIP = tel.localWiFiIP
                _uiState.value = _uiState.value.copy(castTelemetry = tel)
                if (prev.isCasting && !tel.isCasting) {
                    // 异步推流失败/结束时同步释放后台定位保活与后台调度器，杜绝常驻耗电
                    telemetryManager.setBackgroundKeepAliveEnabled(false)
                    if (isAppInBackground) stopFrameScheduler()
                }
                if (tel.portOccupiedWarning && !prev.portOccupiedWarning) {
                    recordDiagnostic(DiagnosticLevel.ERROR, DiagnosticCategory.CAST, "CAST_PORT_BUSY", "检测到 5012/5013 端口被占用")
                }
                if (tel.instrumentConnected != prev.instrumentConnected) {
                    recordDiagnostic(
                        if (tel.instrumentConnected) DiagnosticLevel.INFO else DiagnosticLevel.WARN,
                        DiagnosticCategory.CAST,
                        if (tel.instrumentConnected) "CAST_LINK_UP" else "CAST_LINK_WAIT",
                        if (tel.instrumentConnected) "九号仪表 5013 心跳握手成功" else "九号仪表心跳中断，等待重新握手",
                        tel.rttMilliseconds?.let { mapOf("rttMs" to it.toString()) } ?: emptyMap()
                    )
                }
            }
        }
        castEngine.onLog = { msg ->
            val lvl = if (msg.contains("异常") || msg.contains("失败") || msg.contains("重建") || msg.contains("占用")) DiagnosticLevel.WARN else DiagnosticLevel.INFO
            recordDiagnostic(lvl, DiagnosticCategory.CAST, "CAST_EVENT", msg)
        }
        castEngine.onPerfDiagnostic = { code, msg, meta ->
            recordDiagnostic(DiagnosticLevel.INFO, DiagnosticCategory.CAST, code, msg, meta)
        }
        diagnosticStore.onEntriesChanged = {
            mainHandler.post {
                val count = diagnosticStore.entryCount
                val rev = diagnosticStore.revision
                if (_uiState.value.diagnosticEntryCount != count || _uiState.value.diagnosticRevision != rev) {
                    _uiState.value = _uiState.value.copy(diagnosticEntryCount = count, diagnosticRevision = rev)
                }
            }
        }
    }

    fun updateSettings(transform: (AppSettings) -> AppSettings) {
        val old = _uiState.value.settings
        var next = transform(old).normalized()
        if (old.screenSize != next.screenSize) {
            next = next.copy(
                targetIP = next.screenSize.defaultTargetIP,
                targetFPS = next.screenSize.recommendedFPS
            )
        }
        if (next == old) return
        _uiState.value = _uiState.value.copy(settings = next)
        storage.saveSettings(next)

        if (old.mockModeEnabled != next.mockModeEnabled) handleMockModeToggle(next.mockModeEnabled)
        if (old.gpsLagPreset != next.gpsLagPreset || old.bumpFilterLevel != next.bumpFilterLevel) {
            telemetryManager.updateFusionConfig(next.gpsLagPreset, next.bumpFilterLevel)
        }
        if (old.bmsCurrentPolarity != next.bmsCurrentPolarity) {
            bmsManager.setCurrentPolarity(next.bmsCurrentPolarity)
            appendLog("彦阳电流方向模式已切换：${next.bmsCurrentPolarity.title}")
        }
        if (old.ninebotTirePressureEnabled != next.ninebotTirePressureEnabled) {
            vehicleBLEManager.tirePressureEnabled = next.ninebotTirePressureEnabled
            appendLog("九号原厂胎压/胎温读取已${if (next.ninebotTirePressureEnabled) "开启" else "关闭"}")
        }
        if (old.mockRainPreviewEnabled != next.mockRainPreviewEnabled && next.mockRainPreviewEnabled) {
            mockRainPreviewSinceUptime = uptimeSec()
        }
        if (old.weatherAlertEnabled != next.weatherAlertEnabled) {
            if (!next.weatherAlertEnabled) {
                _uiState.value = _uiState.value.copy(weatherState = WeatherHUDState())
            } else {
                telemetryManager.currentSnapshot().lastCoordinateWGS84?.let {
                    maybeRefreshWeather(it, uptimeSec(), force = true)
                }
            }
        }
        val oldLight = old.hudAppearanceMode == com.ninebotfighterhud.app.core.models.HUDAppearanceMode.LIGHT || old.themeStyle.prefersLightMap
        val newLight = next.hudAppearanceMode == com.ninebotfighterhud.app.core.models.HUDAppearanceMode.LIGHT || next.themeStyle.prefersLightMap
        if (oldLight != newLight || (old.themeStyle != next.themeStyle && next.themeStyle == HUDThemeStyle.PURE_MAP)) {
            telemetryManager.currentSnapshot().lastCoordinateWGS84?.let {
                maybeRefreshDarkMapSnapshot(it, uptimeSec(), force = true)
            }
        }
        if (old.themeStyle != next.themeStyle) {
            recordDiagnostic(
                DiagnosticLevel.INFO,
                DiagnosticCategory.SYSTEM,
                "THEME_CHANGE",
                "切换仪表皮肤：${old.themeStyle.title} -> ${next.themeStyle.title}",
                mapOf("theme" to next.themeStyle.id)
            )
        }
        if (old.themeStyle != next.themeStyle ||
            old.hudAppearanceMode != next.hudAppearanceMode ||
            old.safeAreaMode != next.safeAreaMode ||
            old.navWindowMode != next.navWindowMode ||
            old.navDisplayMode != next.navDisplayMode ||
            old.powerWaveformOverlayEnabled != next.powerWaveformOverlayEnabled ||
            old.nitroConfig != next.nitroConfig ||
            old.mockNitroPreviewEnabled != next.mockNitroPreviewEnabled
        ) {
            if (old.themeStyle != next.themeStyle && next.themeStyle == HUDThemeStyle.CLASSIC_TWIN_DIAL) {
                triggerGaugeSweep()
            }
            castEngine.requestImmediateFrame(forceKeyframe = old.themeStyle != next.themeStyle)
        }
        val castTransportChanged = old.effectiveFPS != next.effectiveFPS ||
            old.screenSize != next.screenSize ||
            old.targetIP != next.targetIP ||
            old.idleLowFPSDrainEnabled != next.idleLowFPSDrainEnabled ||
            old.lockScreenKeepAlive != next.lockScreenKeepAlive
        if (castTransportChanged && _uiState.value.castTelemetry.isCasting) {
            appendLog("投屏参数已更新（${next.screenSize.shortTitle} · ${next.effectiveFPS} FPS · ${next.targetIP}），正在无缝重启推流…")
            castEngine.start(next)
        }
        scheduleImmediateFrameRender()
    }

    fun triggerGaugeSweep() {
        gaugeSweepStartUptime = uptimeSec()
    }

    fun dismissWhatsNew() {
        _uiState.value = _uiState.value.copy(showWhatsNewSheet = false)
        if (_uiState.value.settings.lastSeenWhatsNewVersion != BuildConfig.VERSION_NAME) {
            updateSettings { it.copy(lastSeenWhatsNewVersion = BuildConfig.VERSION_NAME) }
        }
    }

    fun openWhatsNew() {
        _uiState.value = _uiState.value.copy(showWhatsNewSheet = true)
    }

    fun toggleFavoriteTheme(style: HUDThemeStyle) {
        updateSettings { s ->
            val nextFavs = if (style.rawValue in s.favoriteThemeIDs) {
                s.favoriteThemeIDs.filterNot { it == style.rawValue }
            } else {
                listOf(style.rawValue) + s.favoriteThemeIDs
            }
            s.copy(favoriteThemeIDs = nextFavs)
        }
    }

    fun orderedThemes(settings: AppSettings = _uiState.value.settings): List<HUDThemeStyle> {
        val favSet = settings.favoriteThemeIDs.toSet()
        val favs = HUDThemeStyle.entries.filter { it.rawValue in favSet }
        val rest = HUDThemeStyle.entries.filter { it.rawValue !in favSet }
        return favs + rest
    }

    private fun startFrameScheduler() {
        if (frameSchedulerRunning) return
        frameSchedulerRunning = true
        mainHandler.post(frameTickRunnable)
    }

    private fun stopFrameScheduler() {
        frameSchedulerRunning = false
        mainHandler.removeCallbacks(frameTickRunnable)
    }

    fun scheduleImmediateFrameRender() {
        onFrameTick(forceMetrics = true)
    }

    private fun onFrameTick(forceMetrics: Boolean) {
        val nowMillis = System.currentTimeMillis()
        val uptime = uptimeSec()
        val tickDt = if (lastFrameTickUptime > 0.0) (uptime - lastFrameTickUptime).coerceIn(0.002, 0.15) else (1.0 / 30.0)
        lastFrameTickUptime = uptime
        val elapsed = uptime - animStartUptime
        val settings = _uiState.value.settings

        val effectiveWeather = when {
            settings.mockModeEnabled && settings.mockRainPreviewEnabled -> {
                if (mockRainPreviewSinceUptime <= 0.0) mockRainPreviewSinceUptime = uptime
                WeatherHUDState.sampleRainPreview(mockRainPreviewSinceUptime)
            }
            settings.weatherAlertEnabled -> _uiState.value.weatherState
            else -> WeatherHUDState()
        }

        val activeBMS: YYBMSReading?
        var state: HUDRenderState
        if (settings.mockModeEnabled) {
            val mock = mockSimulator.step(tickDt, settings.maxSpeedScale, includeDemoNavigation = !_uiState.value.isNavigating)
            latestMockReading = mock.bmsReading
            peakTracker.ingest(mock.bmsReading)
            activeBMS = mock.bmsReading
            val rangeKm = YYBMSPeakTracker.estimateRangeKm(mock.bmsReading, settings.batteryNominalVoltage, settings.batteryCapacityAh, settings.whPerKm)
            val animated = displayAnimator.step(mock.speedKmh, mock.longitudinalG, mock.bmsReading.power, tickDt)
            state = HUDRenderState(
                themeStyle = settings.themeStyle,
                appearanceMode = settings.hudAppearanceMode,
                timestampMillis = nowMillis,
                speedKmh = animated.speedKmh,
                maxSpeedScale = settings.maxSpeedScale,
                longitudinalG = animated.longitudinalG,
                accelerationUnit = settings.accelerationUnit,
                powerWatts = animated.powerWatts,
                peakPowerWatts = peakTracker.peakOutputWatts,
                peakRegenWatts = peakTracker.peakRegenWatts,
                maxPowerWatts = settings.maxPowerWatts,
                maxRegenWatts = settings.maxRegenWatts,
                tripDistanceKm = mock.tripDistanceKm,
                maxSpeedKmh = mock.maxSpeedKmh,
                avgSpeedKmh = mock.avgSpeedKmh,
                rideDurationSeconds = mock.rideDurationSeconds,
                socPercent = mock.bmsReading.soc,
                voltageVolts = mock.bmsReading.voltage,
                currentAmps = mock.bmsReading.current,
                estimatedRangeKm = rangeKm,
                mosTemperatureC = mock.bmsReading.mosTemperature,
                maxBatteryTemperatureC = mock.bmsReading.maxBatteryTemperature,
                cellDeltaVolts = mock.bmsReading.cellDelta,
                bmsHasAlarm = mock.bmsReading.hasAlarm,
                bmsAlarmSummary = mock.bmsReading.alarmSummary,
                bmsConnected = true,
                gpsLocked = true,
                sourceBadge = TelemetrySourceBadge.MOCK,
                headingDegrees = mock.headingDegrees,
                navState = if (_uiState.value.isNavigating) navEngine.hudState else mock.navState,
                navDisplayMode = settings.navDisplayMode,
                navWindowMode = settings.navWindowMode,
                cyclingRouteMode = settings.cyclingRouteMode,
                safeAreaMode = settings.safeAreaMode,
                weatherState = effectiveWeather,
                nowUptime = uptime,
                animationTime = elapsed
            )
        } else {
            val telemetry = telemetryManager.currentSnapshot()
            val bms = bmsManager.freshReading
            val rawHallKmh = if (settings.preferNinebotBLESpeed) vehicleBLEManager.freshVehicleSpeedKmh else null
            val usingBLEHall = rawHallKmh != null
            val resolvedSpeedKmh = if (rawHallKmh != null) {
                HallGPSSpeedCalibrator.calibratedDisplaySpeed(
                    rawHallSpeedKmh = rawHallKmh,
                    multiplier = settings.hallSpeedMultiplier,
                    longitudinalG = telemetry.longitudinalG,
                    bumpIntensity = telemetry.bumpIntensity,
                    leadCompensationEnabled = settings.hallLeadCompensationEnabled,
                    leadSeconds = settings.hallLeadSeconds
                )
            } else {
                telemetry.displaySpeedKmh
            }

            val rawVehicleTrip = vehicleBLEManager.freshVehicleTripDistanceKm
            val resolvedTripKm = if (rawVehicleTrip != null) {
                val offset = vehicleTripBaseOffsetKm
                if (offset != null) {
                    if (rawVehicleTrip + 0.05 < offset) {
                        vehicleTripBaseOffsetKm = null
                        rawVehicleTrip
                    } else max(0.0, rawVehicleTrip - offset)
                } else rawVehicleTrip
            } else telemetry.tripDistanceKm

            val rawCalNoLead = rawHallKmh?.let {
                HallGPSSpeedCalibrator.calibratedDisplaySpeed(it, settings.hallSpeedMultiplier)
            } ?: telemetry.speedKmh
            if (rawCalNoLead > tripMaxSpeedKmh) tripMaxSpeedKmh = rawCalNoLead
            val resolvedMaxSpeedKmh = max(tripMaxSpeedKmh, telemetry.maxSpeedKmh)
            val resolvedAvgSpeedKmh = if (telemetry.rideDurationSeconds >= 10.0 && resolvedTripKm > 0.0) {
                resolvedTripKm / (telemetry.rideDurationSeconds / 3600.0)
            } else telemetry.avgSpeedKmh

            activeBMS = bms
            val rangeKm = YYBMSPeakTracker.estimateRangeKm(bms, settings.batteryNominalVoltage, settings.batteryCapacityAh, settings.whPerKm)
            val animated = displayAnimator.step(
                targetSpeedKmh = resolvedSpeedKmh,
                targetLongitudinalG = telemetry.longitudinalG,
                targetPowerWatts = bms?.power,
                dtRaw = tickDt,
                speedSpringOmegaOverride = if (usingBLEHall) 60.0 else null
            )

            state = HUDRenderState(
                themeStyle = settings.themeStyle,
                appearanceMode = settings.hudAppearanceMode,
                timestampMillis = nowMillis,
                speedKmh = animated.speedKmh,
                maxSpeedScale = settings.maxSpeedScale,
                longitudinalG = animated.longitudinalG,
                accelerationUnit = settings.accelerationUnit,
                powerWatts = animated.powerWatts,
                peakPowerWatts = peakTracker.peakOutputWatts,
                peakRegenWatts = peakTracker.peakRegenWatts,
                maxPowerWatts = settings.maxPowerWatts,
                maxRegenWatts = settings.maxRegenWatts,
                tripDistanceKm = resolvedTripKm,
                maxSpeedKmh = resolvedMaxSpeedKmh,
                avgSpeedKmh = resolvedAvgSpeedKmh,
                rideDurationSeconds = telemetry.rideDurationSeconds,
                socPercent = bms?.soc,
                voltageVolts = bms?.voltage,
                currentAmps = bms?.current,
                estimatedRangeKm = rangeKm,
                mosTemperatureC = bms?.mosTemperature,
                maxBatteryTemperatureC = bms?.maxBatteryTemperature,
                cellDeltaVolts = bms?.cellDelta,
                bmsHasAlarm = bms?.hasAlarm ?: false,
                bmsAlarmSummary = bms?.alarmSummary,
                bmsConnected = bms != null,
                gpsLocked = telemetry.gpsLocked,
                sourceBadge = if (bms != null) TelemetrySourceBadge.YYBMS else TelemetrySourceBadge.GPS_ONLY,
                tirePressure = if (settings.ninebotTirePressureEnabled) vehicleBLEManager.freshTirePressure else null,
                headingDegrees = telemetry.headingDegrees,
                navState = navEngine.hudState,
                navDisplayMode = settings.navDisplayMode,
                navWindowMode = settings.navWindowMode,
                cyclingRouteMode = settings.cyclingRouteMode,
                safeAreaMode = settings.safeAreaMode,
                weatherState = effectiveWeather,
                nowUptime = uptime,
                animationTime = elapsed
            )
        }

        // 0.5 实时功率波形 4Hz 环形采样（近 15 秒 60 点）与复古双盘 1.4s 满格扫表相位
        if (uptime - lastPowerSampleAt >= 0.25) {
            lastPowerSampleAt = uptime
            powerHistoryWatts.addLast(state.powerWatts ?: 0)
            while (powerHistoryWatts.size > 60) {
                powerHistoryWatts.removeFirst()
            }
        }
        val sweepProg = if (gaugeSweepStartUptime > 0.0) {
            val sweepElapsed = uptime - gaugeSweepStartUptime
            if (sweepElapsed < 1.4) (sweepElapsed / 1.4).coerceIn(0.0, 1.0)
            else {
                gaugeSweepStartUptime = 0.0
                1.0
            }
        } else 1.0
        val nitroState = nitroEngine.step(
            uptime = uptime,
            config = settings.nitroConfig,
            speedKmh = state.speedKmh,
            powerWatts = state.powerWatts,
            voltageVolts = state.voltageVolts,
            longitudinalG = state.longitudinalG,
            factoryNosPercent = null,
            demoForceActive = settings.mockNitroPreviewEnabled
        )
        state = state.copy(
            powerHistoryWatts = powerHistoryWatts.toList(),
            showPowerWaveformCard = settings.powerWaveformOverlayEnabled,
            sweepProgress = sweepProg,
            nitroState = nitroState
        )

        // 1. 推给后台投屏引擎
        castEngine.updateHUDState(state)

        // 2. 4Hz 节流刷新遥测数字卡片
        if (forceMetrics || (uptime - lastMetricsPublishedAt) >= 0.25) {
            lastMetricsPublishedAt = uptime
            val nav = state.navState
            val nextMetrics = LiveMetrics(
                powerWatts = state.powerWatts,
                peakPowerWatts = state.peakPowerWatts,
                peakRegenWatts = state.peakRegenWatts,
                longitudinalG = round(state.longitudinalG * 100.0) / 100.0,
                socPercent = state.socPercent,
                voltageVolts = state.voltageVolts?.let { round(it * 10.0) / 10.0 },
                tripDistanceKm = round(state.tripDistanceKm * 10.0) / 10.0,
                maxSpeedKmh = round(state.maxSpeedKmh * 10.0) / 10.0,
                bmsHasAlarm = state.bmsHasAlarm,
                activeBMSReading = if (activeTabIndex == 2) activeBMS else null,
                navTurnSummary = if (nav.isNavigating) "${nav.formattedTurnDistance} · ${nav.maneuver.chineseVerb} ${nav.roadName}" else "",
                navRemainingSummary = if (nav.isNavigating) nav.formattedRemainingDistance else "",
                navETASummary = if (nav.isNavigating) nav.formattedETA else "",
                speedKmh = round(state.speedKmh * 10.0) / 10.0,
                sourceBadge = state.sourceBadge
            )
            if (_metrics.value != nextMetrics) _metrics.value = nextMetrics
        }

        // 2.5 后台锁屏投屏时跳过前台体检与离屏预览渲染，零后台浪费
        if (isAppInBackground) return

        // 每 2 秒静默体检（Wi-Fi IP 改由异步 IO 刷新，不阻塞主线程）
        if (uptime - lastHealthAuditAt >= 2.0) {
            lastHealthAuditAt = uptime
            viewModelScope.launch(Dispatchers.IO) {
                cachedWifiIP = NetworkInterfaceDiscovery.wifiIPv4Address(getApplication())
            }
            refreshDiagnosticBadge()
        }

        // 3. 后台线程离屏预览渲染（3-Bitmap 环形复用零 GC 抖动 + 投屏期降频 5Hz 避让编码线程）
        val shouldRenderPreview = isFullScreenPresented || isThemeGalleryPresented || activeTabIndex == 0
        if (!shouldRenderPreview) return
        val previewMinInterval = if (_uiState.value.castTelemetry.isCasting && !isFullScreenPresented) 0.20 else 0.064
        if (!forceMetrics && (uptime - lastPreviewRenderedAt) < previewMinInterval) return
        if (!previewInFlight.compareAndSet(false, true)) return
        lastPreviewRenderedAt = uptime

        val targetW: Int
        val targetH: Int
        if (isFullScreenPresented) {
            targetW = settings.screenSize.pixelWidth
            targetH = settings.screenSize.pixelHeight
        } else {
            val ratio = settings.screenSize.pixelWidth.toDouble() / settings.screenSize.pixelHeight.toDouble()
            targetW = min(settings.screenSize.pixelWidth, 640)
            targetH = max(200, (targetW / ratio).roundToInt())
        }

        val slot = previewBitmapIndex
        previewBitmapIndex = (previewBitmapIndex + 1) % previewBitmapRing.size
        val reusableBmp = previewBitmapRing[slot]

        val submitted = runCatching {
            previewExecutor.execute {
                var bmp: Bitmap? = null
                var ms = 0.0
                try {
                    val t0 = SystemClock.elapsedRealtimeNanos()
                    bmp = previewRenderer.renderBitmap(state, targetW, targetH, reusable = reusableBmp)
                    ms = (SystemClock.elapsedRealtimeNanos() - t0) / 1_000_000.0
                } finally {
                    val rendered = bmp
                    mainHandler.post {
                        previewInFlight.set(false)
                        if (rendered != null) {
                            previewBitmapRing[slot] = rendered
                            avgPreviewRenderMs = if (avgPreviewRenderMs <= 0.1) ms else avgPreviewRenderMs * 0.85 + ms * 0.15
                            _previewBitmap.value = rendered
                        }
                    }
                }
            }
        }.isSuccess
        if (!submitted) {
            previewInFlight.set(false)
        }
    }

    private fun handleMockModeToggle(enabled: Boolean) {
        if (enabled) {
            telemetryManager.pauseForBackground()
            appendLog("已开启模拟骑行与彦阳模拟功率模式（无车调试）")
        } else {
            latestMockReading = null
            telemetryManager.start()
            if (bmsManager.state.value.boundDeviceAddress != null) bmsManager.start()
            if (vehicleBLEManager.state.value.credentials?.isConfigured == true) vehicleBLEManager.connectIfConfigured()
            appendLog("已切回实车 GPS + IMU + 彦阳保护板实时遥测")
        }
    }

    // MARK: - Hall vs GPS Auto Calibration

    private fun evaluateHallGPSCalibration(uptime: Double) {
        val s = _uiState.value.settings
        if (!s.preferNinebotBLESpeed || !s.hallAutoCalibrateEnabled || _uiState.value.pendingCalibrationSuggestion != null) return
        val rawHall = vehicleBLEManager.freshVehicleSpeedKmh
        val hallAge = vehicleBLEManager.freshVehicleSpeedAgeSeconds
        val rawGPS = telemetryManager.latestRawGPSFix()
        if (rawHall == null || hallAge == null || rawGPS == null) {
            hallCalibrator.resetWindow()
            return
        }
        val snap = telemetryManager.currentSnapshot()
        val sample = HallGPSSpeedCalibrator.PairedSample(
            uptime = uptime,
            rawHallSpeedKmh = rawHall,
            hallAgeSeconds = hallAge,
            gpsSpeedKmh = rawGPS.speedKmh,
            gpsLocked = snap.gpsLocked,
            gpsHorizontalAccuracy = rawGPS.horizontalAccuracy,
            gpsSpeedAccuracy = rawGPS.speedAccuracy,
            gpsAgeSeconds = max(0.0, uptime - rawGPS.uptime) + rawGPS.fixAgeSeconds,
            longitudinalG = snap.longitudinalG,
            bumpIntensity = snap.bumpIntensity
        )
        val suggestion = hallCalibrator.ingest(sample, s.hallSpeedMultiplier)
        if (suggestion != null) {
            _uiState.value = _uiState.value.copy(pendingCalibrationSuggestion = suggestion)
            recordDiagnostic(
                DiagnosticLevel.INFO,
                DiagnosticCategory.TELEMETRY,
                "HALL_CAL_SUGGEST",
                "稳态巡航检测到霍尔/GPS 偏差：GPS ${String.format(Locale.US, "%.1f", suggestion.medianGPSKmh)} / 原始霍尔 ${String.format(Locale.US, "%.1f", suggestion.medianRawHallKmh)} km/h -> 建议倍率 ${suggestion.formattedSuggestedMultiplier}×"
            )
        }
    }

    fun applyCalibrationSuggestion() {
        val suggestion = _uiState.value.pendingCalibrationSuggestion ?: return
        val clamped = HallGPSSpeedCalibrator.clampMultiplier(suggestion.suggestedMultiplier)
        updateSettings { it.copy(hallSpeedMultiplier = clamped) }
        _uiState.value = _uiState.value.copy(pendingCalibrationSuggestion = null)
        hallCalibrator.markApplied(uptimeSec())
        appendLog("已应用霍尔车速校准倍率：${String.format(Locale.US, "%.3f", clamped)}×")
    }

    fun snoozeCalibrationSuggestion() {
        _uiState.value = _uiState.value.copy(pendingCalibrationSuggestion = null)
        hallCalibrator.snooze(uptimeSec())
    }

    fun ignoreCalibrationSuggestion() {
        _uiState.value.pendingCalibrationSuggestion?.let {
            hallCalibrator.markIgnored(it.suggestedMultiplier, uptimeSec())
        }
        _uiState.value = _uiState.value.copy(pendingCalibrationSuggestion = null)
    }

    fun setHallSpeedMultiplier(value: Double) {
        updateSettings { it.copy(hallSpeedMultiplier = HallGPSSpeedCalibrator.clampMultiplier(value)) }
        hallCalibrator.resetWindow()
    }

    // MARK: - Lifecycle & Casting

    fun onAppBackgrounded() {
        isAppInBackground = true
        if (!_uiState.value.castTelemetry.isCasting) {
            if (!_uiState.value.settings.mockModeEnabled) telemetryManager.pauseForBackground()
            stopFrameScheduler()
        }
    }

    fun onAppForegrounded() {
        isAppInBackground = false
        startFrameScheduler()
        if (!_uiState.value.settings.mockModeEnabled) {
            telemetryManager.resumeFromBackgroundIfNeeded()
            bmsManager.ensureConnectedOnForeground()
            vehicleBLEManager.ensureConnectedOnForeground()
        }
        scheduleImmediateFrameRender()
    }

    fun toggleCasting() {
        val s = _uiState.value.settings
        if (_uiState.value.castTelemetry.isCasting) {
            if (s.ninebotBLEAutoWakeEnabled && vehicleBLEManager.state.value.credentials?.isConfigured == true) {
                vehicleBLEManager.requestProjectionStop()
            }
            castEngine.stop()
            telemetryManager.setBackgroundKeepAliveEnabled(false)
            if (isAppInBackground) stopFrameScheduler()
        } else {
            if (s.themeStyle == HUDThemeStyle.CLASSIC_TWIN_DIAL) {
                triggerGaugeSweep()
            }
            startFrameScheduler()
            val wifiIP = NetworkInterfaceDiscovery.wifiIPv4Address()
            if (wifiIP == null) {
                recordDiagnostic(
                    DiagnosticLevel.WARN,
                    DiagnosticCategory.CAST,
                    "CAST_NO_WIFI",
                    "启动投屏时未检测到 Wi-Fi 连接（目标仪表 ${s.targetIP}），请先连接九号热点"
                )
            } else {
                NetworkInterfaceDiscovery.inferredGatewayIP(wifiIP)?.let { gw ->
                    if (gw in setOf("192.168.169.1", "192.168.1.1", "192.168.49.1")) {
                        appendLog("检测到仪表 Wi-Fi 网卡：$wifiIP（建议仪表 IP：$gw）")
                    } else if (!NetworkInterfaceDiscovery.isSameSubnet(wifiIP, s.targetIP)) {
                        recordDiagnostic(
                            DiagnosticLevel.WARN,
                            DiagnosticCategory.CAST,
                            "CAST_SUBNET_MISMATCH",
                            "当前 Wi-Fi（$wifiIP）与目标仪表 ${s.targetIP} 不在同网段，可能尚未切换至九号热点"
                        )
                    }
                }
            }
            if (!s.mockModeEnabled) telemetryManager.setBackgroundKeepAliveEnabled(true)
            castEngine.start(s)
            if (s.ninebotBLEAutoWakeEnabled && vehicleBLEManager.state.value.credentials?.isConfigured == true) {
                vehicleBLEManager.requestProjectionStart(s.ninebotTFTProjectionMode)
            }
        }
    }

    fun resetTrip() {
        telemetryManager.resetTrip()
        mockSimulator.resetTrip()
        peakTracker.reset()
        powerHistoryWatts.clear()
        tripMaxSpeedKmh = 0.0
        vehicleTripBaseOffsetKm = vehicleBLEManager.freshVehicleTripDistanceKm
        appendLog("单次行程数据、极速与峰值功率已清零")
        scheduleImmediateFrameRender()
    }

    fun cycleNextTheme() {
        val all = HUDThemeStyle.entries
        val idx = all.indexOf(_uiState.value.settings.themeStyle).coerceAtLeast(0)
        val next = all[(idx + 1) % all.size]
        updateSettings { it.copy(themeStyle = next) }
        appendLog("已切换仪表主题：${next.title}（${next.englishTag}）")
    }

    // MARK: - Updates

    fun dismissCurrentUpdateBanner() {
        val ver = _uiState.value.availableUpdate?.latestVersion ?: return
        _uiState.value = _uiState.value.copy(dismissedUpdateVersion = ver)
    }

    fun checkForUpdates(manual: Boolean) {
        if (_uiState.value.isCheckingUpdate) return
        _uiState.value = _uiState.value.copy(
            isCheckingUpdate = true,
            updateCheckStatusText = if (manual) "正在检查 GitHub 最新版本…" else _uiState.value.updateCheckStatusText
        )
        viewModelScope.launch {
            val currentVer = BuildConfig.VERSION_NAME
            runCatching {
                AppUpdateChecker.fetchUpdateIfAvailable(currentVer)
            }.onSuccess { info ->
                if (info != null) {
                    _uiState.value = _uiState.value.copy(
                        isCheckingUpdate = false,
                        availableUpdate = info,
                        dismissedUpdateVersion = if (manual) null else _uiState.value.dismissedUpdateVersion,
                        updateCheckStatusText = "发现新版本 v${info.latestVersion}"
                    )
                    recordDiagnostic(DiagnosticLevel.INFO, DiagnosticCategory.SYSTEM, "APP_UPDATE_FOUND", "检测到 GitHub 新版本：v${info.latestVersion}（当前 v$currentVer）")
                } else {
                    _uiState.value = _uiState.value.copy(
                        isCheckingUpdate = false,
                        availableUpdate = null,
                        updateCheckStatusText = "当前已是最新版（v$currentVer）"
                    )
                }
            }.onFailure {
                _uiState.value = _uiState.value.copy(
                    isCheckingUpdate = false,
                    updateCheckStatusText = if (manual) "检查失败（请确认当前可访问互联网）" else _uiState.value.updateCheckStatusText
                )
            }
        }
    }

    // MARK: - Amap Navigation & Weather

    fun saveAndVerifyAmapKey(rawKey: String) {
        val trimmed = rawKey.trim()
        storage.saveAmapKey(trimmed)
        cachedAmapKey = trimmed
        if (trimmed.isEmpty()) {
            _uiState.value = _uiState.value.copy(amapKeyStatus = "已清除高德 Key")
            return
        }
        _uiState.value = _uiState.value.copy(isVerifyingKey = true, amapKeyStatus = "正在验证高德 Web 服务 Key…")
        viewModelScope.launch {
            runCatching { amapService.verifyKey(trimmed) }
                .onSuccess { msg ->
                    _uiState.value = _uiState.value.copy(isVerifyingKey = false, amapKeyStatus = msg)
                    recordAmapSuccess("AMAP_KEY_OK", "高德 Web 服务 Key 校验通过")
                }
                .onFailure { e ->
                    _uiState.value = _uiState.value.copy(isVerifyingKey = false, amapKeyStatus = e.localizedMessage ?: "校验失败")
                    recordAmapFailure(e, "Key 校验")
                }
        }
    }

    fun performPOISearch(query: String) {
        val q = query.trim()
        if (q.isEmpty()) {
            _uiState.value = _uiState.value.copy(searchResults = emptyList())
            return
        }
        val key = cachedAmapKey
        val nearGCJ02 = telemetryManager.currentSnapshot().lastCoordinateWGS84?.let(CoordinateTransform::wgs84ToGCJ02)
        _uiState.value = _uiState.value.copy(isSearchingPOI = true)
        searchJob?.cancel()
        searchJob = viewModelScope.launch {
            runCatching { amapService.searchInputTips(q, nearGCJ02, key) }
                .onSuccess { tips ->
                    _uiState.value = _uiState.value.copy(
                        isSearchingPOI = false,
                        searchResults = tips,
                        navStatusBanner = if (tips.isEmpty()) "未找到匹配地点" else null
                    )
                    recordAmapSuccess("AMAP_POI_OK", "目的地联想命中 ${tips.size} 条结果")
                }
                .onFailure { e ->
                    if (e is kotlinx.coroutines.CancellationException) return@launch
                    _uiState.value = _uiState.value.copy(isSearchingPOI = false, navStatusBanner = e.localizedMessage)
                    recordAmapFailure(e, "目的地搜索")
                }
        }
    }

    fun startNavigation(tip: POITip) {
        recordRecentDestination(RecentDestination(name = tip.name, address = tip.address.ifEmpty { tip.district }, location = tip.location))
        startNavigation(tip.location, tip.name)
    }

    fun startNavigation(recent: RecentDestination) {
        recordRecentDestination(recent)
        startNavigation(recent.location, recent.name)
    }

    fun startNavigation(destinationGCJ02: GeoCoordinate, name: String) {
        val key = cachedAmapKey
        if (key.isEmpty()) {
            _uiState.value = _uiState.value.copy(navStatusBanner = "请先配置并保存高德「Web服务」Key")
            return
        }
        val live = telemetryManager.currentSnapshot().lastCoordinateWGS84 ?: if (_uiState.value.settings.mockModeEnabled) {
            GeoCoordinate(39.9985, 116.4720)
        } else null
        if (live == null) {
            _uiState.value = _uiState.value.copy(navStatusBanner = "正在等待手机 GPS 定位锁定，请移至室外或开启模拟模式")
            return
        }
        val originGCJ02 = CoordinateTransform.wgs84ToGCJ02(live)
        val mode = _uiState.value.settings.cyclingRouteMode
        _uiState.value = _uiState.value.copy(navStatusBanner = "正在规划${mode.title}路线…")

        routeJob?.cancel()
        routeJob = viewModelScope.launch {
            runCatching { amapService.planRoute(originGCJ02, destinationGCJ02, name, mode, key) }
                .onSuccess { route ->
                    navEngine.startNavigation(route)
                    _uiState.value = _uiState.value.copy(
                        isNavigating = true,
                        activeRouteDestinationName = route.destinationName,
                        navStatusBanner = "导航中：前往 $name（${String.format(Locale.US, "%.1f", route.totalDistanceMeters / 1000.0)} km）"
                    )
                    recordAmapSuccess("AMAP_ROUTE_OK", "已开航：$name · ${mode.title}（${String.format(Locale.US, "%.1f", route.totalDistanceMeters / 1000.0)} km）")
                    maybeRefreshDarkMapSnapshot(live, uptimeSec(), force = true)
                    scheduleImmediateFrameRender()
                }
                .onFailure { e ->
                    if (e is kotlinx.coroutines.CancellationException) return@launch
                    _uiState.value = _uiState.value.copy(navStatusBanner = e.localizedMessage)
                    recordAmapFailure(e, "路线规划")
                }
        }
    }

    fun stopNavigation() {
        routeJob?.cancel()
        routeJob = null
        mapFetchJob?.cancel()
        mapFetchJob = null
        isRerouting = false
        isFetchingMap = false
        navEngine.stopNavigation()
        _uiState.value = _uiState.value.copy(
            isNavigating = false,
            activeRouteDestinationName = null,
            navStatusBanner = "已结束导航，切回自由巡航战术雷达"
        )
        appendLog("已停止导航")
        scheduleImmediateFrameRender()
    }

    private fun triggerAutoReroute(trigger: NavigationEngine.RerouteTrigger) {
        if (isRerouting || cachedAmapKey.isEmpty()) return
        isRerouting = true
        _uiState.value = _uiState.value.copy(navStatusBanner = "检测到偏航，正在自动重算路线…")
        appendLog("触发偏航自动重算")
        routeJob?.cancel()
        routeJob = viewModelScope.launch {
            try {
                val route = amapService.planRoute(trigger.originGCJ02, trigger.destinationGCJ02, trigger.destinationName, trigger.mode, cachedAmapKey)
                if (!_uiState.value.isNavigating) return@launch
                navEngine.startNavigation(route)
                _uiState.value = _uiState.value.copy(navStatusBanner = "偏航重算完成：继续前往 ${trigger.destinationName}")
                recordAmapSuccess("AMAP_REROUTE_OK", "偏航自动重算完成")
            } catch (e: kotlinx.coroutines.CancellationException) {
                throw e
            } catch (e: Exception) {
                if (_uiState.value.isNavigating) {
                    _uiState.value = _uiState.value.copy(navStatusBanner = "偏航重算暂不可用，保持雷达引导")
                    recordAmapFailure(e, "偏航重算")
                }
            } finally {
                isRerouting = false
            }
        }
    }

    private fun maybeRefreshDarkMapSnapshot(wgs84: GeoCoordinate, uptime: Double, force: Boolean = false) {
        val s = _uiState.value.settings
        if (s.navDisplayMode != NavDisplayMode.DARK_STREET_MAP ||
            (s.navWindowMode == HUDNavWindowMode.OFF && s.themeStyle != HUDThemeStyle.PURE_MAP) ||
            !_uiState.value.isNavigating ||
            (isFetchingMap && !force)
        ) return
        val gcj = CoordinateTransform.wgs84ToGCJ02(wgs84)
        val existing = navEngine.hudState
        val distFromCenter = if (existing.mapSnapshotBitmap != null && existing.mapCenterGCJ02 != null) {
            CoordinateTransform.distanceMeters(existing.mapCenterGCJ02, gcj)
        } else {
            Double.MAX_VALUE
        }
        val prefetchThreshold = if (existing.mapSafePanRadiusMeters > 0.0) {
            kotlin.math.max(28.0, existing.mapSafePanRadiusMeters * 0.72)
        } else 35.0
        val needPrefetch = existing.mapSnapshotBitmap == null || distFromCenter >= prefetchThreshold
        if (!force && (!needPrefetch || uptime - lastMapFetchAt < 1.2)) return
        isFetchingMap = true
        lastMapFetchAt = uptime
        lastMapFetchLocation = gcj
        val lightMode = s.hudAppearanceMode == com.ninebotfighterhud.app.core.models.HUDAppearanceMode.LIGHT || s.themeStyle.prefersLightMap
        mapFetchJob?.cancel()
        mapFetchJob = viewModelScope.launch(Dispatchers.IO) {
            try {
                val snap = amapService.fetchDarkStreetSnapshot(gcj, 17, lightMode)
                mainHandler.post {
                    if (!_uiState.value.isNavigating) return@post
                    if (snap != null) {
                        navEngine.updateMapSnapshot(
                            bitmap = snap.bitmap,
                            centerGCJ02 = snap.centerGCJ02,
                            metersPerPixel = snap.metersPerPixel,
                            safePanRadiusMeters = snap.safePanRadiusMeters,
                            isWeakNetwork = false
                        )
                    } else {
                        val cur = navEngine.hudState
                        val stillCovered = cur.mapSnapshotBitmap != null &&
                            cur.mapCenterGCJ02 != null &&
                            cur.mapSafePanRadiusMeters > 0.0 &&
                            CoordinateTransform.distanceMeters(cur.mapCenterGCJ02, gcj) <= cur.mapSafePanRadiusMeters
                        navEngine.updateMapSnapshot(
                            bitmap = cur.mapSnapshotBitmap,
                            centerGCJ02 = cur.mapCenterGCJ02 ?: gcj,
                            metersPerPixel = cur.mapMetersPerPixel,
                            safePanRadiusMeters = cur.mapSafePanRadiusMeters,
                            isWeakNetwork = !stillCovered
                        )
                    }
                }
            } finally {
                mainHandler.post { isFetchingMap = false }
            }
        }
    }

    private fun maybeRefreshWeather(wgs84: GeoCoordinate, uptime: Double, force: Boolean = false) {
        val s = _uiState.value.settings
        if (!s.weatherAlertEnabled || isFetchingWeather || cachedAmapKey.isEmpty()) return
        val interval = if (lastWeatherFetchSucceeded) AmapWeatherService.REFRESH_INTERVAL_SECONDS else AmapWeatherService.FAILURE_RETRY_SECONDS
        if (!force && lastWeatherFetchAt > 0.0 && (uptime - lastWeatherFetchAt) < interval) return

        val gcj = CoordinateTransform.wgs84ToGCJ02(wgs84)
        val needRegeo = cachedAdcode == null ||
            (lastRegeoCoord?.let { CoordinateTransform.distanceMeters(it, gcj) >= AmapWeatherService.REGEO_MOVE_THRESHOLD_METERS } ?: true)
        isFetchingWeather = true
        lastWeatherFetchAt = uptime
        val prevWeather = _uiState.value.weatherState
        val key = cachedAmapKey

        viewModelScope.launch {
            try {
                var adcode = cachedAdcode
                if (needRegeo) {
                    val resolved = weatherService.fetchAdcode(gcj, key)
                    if (resolved != null) {
                        adcode = resolved
                        cachedAdcode = resolved
                        lastRegeoCoord = gcj
                    }
                }
                val finalAdcode = adcode
                if (finalAdcode == null) {
                    lastWeatherFetchSucceeded = false
                    return@launch
                }
                val (live, forecast) = weatherService.fetchWeather(finalAdcode, key)
                if (live == null && forecast == null) {
                    lastWeatherFetchSucceeded = false
                    return@launch
                }
                val next = AmapWeatherService.buildHUDState(live, forecast, prevWeather, uptimeSec())
                _uiState.value = _uiState.value.copy(weatherState = next)
                lastWeatherFetchSucceeded = true
                if (next.rainAlertActive && next.alertText != prevWeather.alertText) {
                    appendLog("高德天气提醒：${next.alertText}")
                }
            } finally {
                isFetchingWeather = false
            }
        }
    }

    private fun recordRecentDestination(item: RecentDestination) {
        val next = listOf(item) + _uiState.value.recentDestinations.filter { it.name != item.name }.take(9)
        _uiState.value = _uiState.value.copy(recentDestinations = next)
        storage.saveRecentDestinations(next)
    }

    // MARK: - Diagnostics

    fun appendLog(msg: String) {
        recordDiagnostic(DiagnosticLevel.INFO, DiagnosticCategory.SYSTEM, "EVENT", msg)
    }

    fun recordDiagnostic(
        level: DiagnosticLevel = DiagnosticLevel.INFO,
        category: DiagnosticCategory,
        code: String,
        message: String,
        metadata: Map<String, String> = emptyMap()
    ) {
        diagnosticStore.record(level, category, code, message, metadata)
        val count = diagnosticStore.entryCount
        val rev = diagnosticStore.revision
        if (_uiState.value.diagnosticEntryCount != count || _uiState.value.diagnosticRevision != rev) {
            _uiState.value = _uiState.value.copy(diagnosticEntryCount = count, diagnosticRevision = rev)
        }
        if (level.rank >= DiagnosticLevel.WARN.rank) refreshDiagnosticBadge()
    }

    private fun recordAmapSuccess(code: String, message: String) {
        amapRequestSuccessCount += 1
        amapLastErrorCode = null
        amapLastErrorMessage = null
        recordDiagnostic(DiagnosticLevel.INFO, DiagnosticCategory.NAV, code, message)
        refreshDiagnosticBadge()
    }

    private fun recordAmapFailure(e: Throwable, action: String) {
        amapRequestFailCount += 1
        when (e) {
            is AmapException.ApiError -> {
                amapLastErrorCode = e.code
                amapLastErrorMessage = e.info
                recordDiagnostic(DiagnosticLevel.ERROR, DiagnosticCategory.NAV, "AMAP_${e.code}", "${action}失败：${e.localizedMessage}", mapOf("infocode" to e.code))
            }
            is AmapException.HttpStatus -> {
                amapLastErrorCode = "HTTP_${e.code}"
                amapLastErrorMessage = "HTTP ${e.code}"
                recordDiagnostic(DiagnosticLevel.ERROR, DiagnosticCategory.NAV, "AMAP_HTTP_${e.code}", "${action}返回 HTTP ${e.code}")
            }
            else -> {
                amapLastErrorCode = "NET"
                amapLastErrorMessage = e.localizedMessage
                recordDiagnostic(DiagnosticLevel.WARN, DiagnosticCategory.NAV, "AMAP_NET", "${action}网络受阻：${e.localizedMessage}")
            }
        }
        refreshDiagnosticBadge()
    }

    fun currentHealthSnapshot(): DiagnosticHealthSnapshot {
        val ui = _uiState.value
        val s = ui.settings
        val cast = ui.castTelemetry
        val bmsState = bmsManager.state.value
        val vBle = vehicleBLEManager.state.value
        val tel = telemetryManager.diagnosticInfo()

        val activeBMS = if (s.mockModeEnabled) latestMockReading else bmsManager.freshReading
        val liveMetrics = _metrics.value

        return DiagnosticHealthSnapshot(
            appVersion = BuildConfig.VERSION_NAME,
            buildNumber = BuildConfig.VERSION_CODE.toString(),
            deviceModel = "${Build.MANUFACTURER} ${Build.MODEL}",
            osVersion = "Android ${Build.VERSION.RELEASE} (API ${Build.VERSION.SDK_INT})",
            screenSizeTitle = s.screenSize.title,
            themeTitle = "${s.themeStyle.title} (${s.themeStyle.englishTag})",
            currentThemeId = s.themeStyle.id,
            mockModeEnabled = s.mockModeEnabled,
            isCasting = cast.isCasting,
            castStatusText = cast.statusText,
            instrumentConnected = cast.instrumentConnected,
            localWiFiIP = cast.localWiFiIP ?: cachedWifiIP,
            targetIP = s.targetIP,
            targetFPS = s.effectiveFPS,
            actualFPS = cast.actualFPS,
            framePipelineMs = cast.framePipelineMs,
            rttMilliseconds = cast.rttMilliseconds,
            sentFrames = cast.sentFrames,
            encoderErrorCount = cast.encoderErrorCount,
            congestionLevel = cast.congestionLevel,
            effectiveBitrateKbps = cast.effectiveBitrateKbps,
            portOccupiedWarning = cast.portOccupiedWarning,
            avgPreviewRenderMs = avgPreviewRenderMs,
            renderAnomalyCount = renderAnomalyCount,
            lastRenderAnomaly = lastRenderAnomaly,
            bmsPhase = bmsState.phase.displayName,
            bmsBoundName = bmsState.boundDeviceName,
            bmsActiveChannel = bmsManager.activeChannelDescription,
            bmsProtocolName = bmsManager.activeProtocolName,
            bmsPacketsReceived = bmsManager.packetsReceivedCount,
            bmsCRCErrorCount = bmsManager.crcErrorCount,
            bmsHasAlarm = activeBMS?.hasAlarm ?: false,
            bmsAlarmSummary = activeBMS?.alarmSummary,
            bmsLastValidAgeSeconds = bmsManager.lastValidAgeSeconds,
            bmsVoltageVolts = activeBMS?.voltage,
            bmsCurrentAmps = activeBMS?.current,
            bmsPowerWatts = activeBMS?.power,
            bmsSocPercent = activeBMS?.soc,
            bmsDirectionMode = s.bmsCurrentPolarity.title,
            bmsRecentHexFrames = bmsManager.recentRawHexFrames.toList(),
            amapKeyConfigured = cachedAmapKey.isNotEmpty(),
            amapKeyMasked = DiagnosticDoctor.maskKey(cachedAmapKey),
            amapKeyStatus = ui.amapKeyStatus,
            amapRequestSuccessCount = amapRequestSuccessCount,
            amapRequestFailCount = amapRequestFailCount,
            amapLastErrorCode = amapLastErrorCode,
            amapLastErrorMessage = amapLastErrorMessage,
            isNavigating = ui.isNavigating,
            vehicleBLEConfigured = vBle.credentials?.isConfigured == true,
            vehicleBLEStatus = vBle.connectionState.summaryText,
            vehicleBLEAuthenticated = vBle.connectionState.isAuthenticated,
            vehicleBLEProjectionStatus = vBle.projectionState.statusText,
            vehicleBLEHallSpeedKmh = vehicleBLEManager.freshVehicleSpeedKmh,
            vehicleBLEHallMultiplier = s.hallSpeedMultiplier,
            vehicleBLEAuthTimeoutHalted = vBle.authTimeoutHalted,
            locationAuthStatus = tel.locationAuthStatus,
            gpsLocked = tel.gpsLocked,
            gpsHorizontalAccuracy = tel.horizontalAccuracy,
            gpsSpeedAccuracy = tel.speedAccuracy,
            imuActive = tel.imuActive,
            imuForwardBiasG = tel.imuForwardBiasG,
            isStationaryLocked = tel.isStationaryLocked,
            bumpIntensity = tel.bumpIntensity,
            effectiveLagSec = tel.effectiveLagSec,
            liveSpeedKmh = liveMetrics.speedKmh,
            liveSpeedSource = liveMetrics.sourceBadge.label
        )
    }

    fun currentFindings(): List<DiagnosticFinding> = DiagnosticDoctor.evaluate(currentHealthSnapshot())

    fun refreshDiagnosticBadge() {
        val count = currentFindings().count { it.severity.rank >= DiagnosticSeverity.WARNING.rank }
        if (_uiState.value.diagnosticAlertCount != count) {
            _uiState.value = _uiState.value.copy(diagnosticAlertCount = count)
        }
    }

    fun buildDiagnosticMarkdown(): String = diagnosticStore.buildMarkdownSummary(currentHealthSnapshot())

    fun exportDiagnosticReportFile(): File? = runCatching {
        val dir = File(getApplication<Application>().cacheDir, "NinebotDiagExports")
        diagnosticStore.exportFullReportFile(currentHealthSnapshot(), dir)
    }.getOrNull()

    fun exportDiagnosticJSONFile(): File? = runCatching {
        val dir = File(getApplication<Application>().cacheDir, "NinebotDiagExports")
        diagnosticStore.exportJSONBundleFile(currentHealthSnapshot(), dir)
    }.getOrNull()

    fun clearDiagnosticLogs() {
        diagnosticStore.clear()
        _uiState.value = _uiState.value.copy(diagnosticEntryCount = 0)
        recordDiagnostic(DiagnosticLevel.INFO, DiagnosticCategory.SYSTEM, "LOG_CLEARED", "已清空历史诊断日志")
    }

    override fun onCleared() {
        CastForegroundService.onStopRequested = null
        stopFrameScheduler()
        castEngine.shutdown()
        telemetryManager.shutdown()
        bmsManager.stop()
        vehicleBLEManager.disconnect()
        previewExecutor.shutdownNow()
        super.onCleared()
    }

    private fun uptimeSec(): Double = SystemClock.elapsedRealtime() / 1000.0
}
