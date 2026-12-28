// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.custom

import android.content.Context
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.provider.OpenableColumns
import com.zyfzsi.ninebotdash.core.battery.BatteryChemistry
import com.zyfzsi.ninebotdash.core.battery.BatterySettingsConfig
import com.zyfzsi.ninebotdash.core.battery.BatteryVoltagePlatform
import com.zyfzsi.ninebotdash.core.custom.GlobalNavigationEnergyOverlay
import com.zyfzsi.ninebotdash.core.custom.HallGPSSpeedCalibrator
import com.zyfzsi.ninebotdash.core.custom.HistoricalEnergyBaseline
import com.zyfzsi.ninebotdash.core.custom.NavigationEnergyPredictor
import com.zyfzsi.ninebotdash.core.custom.OdometerCalibrationConfig
import com.zyfzsi.ninebotdash.core.custom.OdometerCalibrationConstants
import com.zyfzsi.ninebotdash.core.custom.RideTripSidecarMetadata
import com.zyfzsi.ninebotdash.core.custom.RideTripSidecarStore
import com.zyfzsi.ninebotdash.core.telemetry.TelemetrySnapshot
import com.zyfzsi.ninebotdash.nav.AndroidDarkMapTileManager
import com.zyfzsi.ninebotdash.sensor.AndroidLocationMotionProvider
import com.zyfzsi.ninebotdash.service.DashboardRuntime
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import org.json.JSONObject
import java.io.File
import java.lang.ref.WeakReference
import java.util.Locale
import java.util.concurrent.atomic.AtomicLong
import kotlin.math.max
import kotlin.math.roundToInt

enum class CustomColorSchemePreference(val rawValue: String, val title: String) {
    SYSTEM("system", "跟随系统"),
    LIGHT("light", "浅色外观"),
    DARK("dark", "深色外观");

    companion object {
        fun fromRaw(raw: String?): CustomColorSchemePreference =
            entries.firstOrNull { it.rawValue == raw } ?: SYSTEM
    }
}

enum class CustomUiStyleMode(val rawValue: String, val title: String) {
    LIQUID_GLASS("liquid_glass", "液态玻璃"),
    FROSTED_LITE("frosted_lite", "纯色悬浮"),
    MATERIAL_ANDROID("material_android", "安卓原生");

    companion object {
        fun fromRaw(raw: String?): CustomUiStyleMode =
            entries.firstOrNull { it.rawValue == raw } ?: LIQUID_GLASS
    }
}

data class CustomFeatureUiState(
    val hallSpeedMultiplier: Double = 1.0,
    val hallAutoCalibrateEnabled: Boolean = true,
    val hallLeadCompensationEnabled: Boolean = false,
    val hallLeadSeconds: Double = 0.16,
    val odometerFollowsHallMultiplier: Boolean = true,
    val odometerCustomMultiplier: Double = OdometerCalibrationConstants.DEFAULT_MULTIPLIER,
    val mapTileProvider: MapTileProviderMode = MapTileProviderMode.AMAP_HD,
    val colorSchemePreference: CustomColorSchemePreference = CustomColorSchemePreference.SYSTEM,
    val uiStyleMode: CustomUiStyleMode = CustomUiStyleMode.LIQUID_GLASS,
    val liquidGlassSolidDockEnabled: Boolean = false,
    val dashboardLightModeEnabled: Boolean = false,
    val powerWaveformOverlayEnabled: Boolean = false,
    val navigationEnergyOverlayEnabled: Boolean = true,
    val navigationTargetSocEnabled: Boolean = false,
    val navigationTargetSocPercent: Double = 20.0,
    val electricityCostEnabled: Boolean = true,
    val electricityUnitPriceCny: Double = 0.6,
    val safetyGuardianEnabled: Boolean = true,
    val safetyCellDeltaThresholdMv: Int = 50,
    val safetyCellTempThresholdC: Double = 55.0,
    val safetyMosTempThresholdC: Double = 75.0,
    val safetyTireLowBar: Double = 1.8,
    val safetyTireHighBar: Double = 3.2,
    val autoStopOnPowerOffEnabled: Boolean = true,
    val lastNon25MaxScaleKmh: Double = 80.0,
    val lastAutoArchivedTrip: CustomTripArchiveSummary? = null,
    val recordedTrips: List<RecordedTrip> = emptyList(),
    val recoverableTripDrafts: List<RecoverableTripDraft> = emptyList(),
    val pendingFailedTrips: List<PendingRetryTripRecord> = emptyList(),
    val tripPersistenceErrorMessage: String? = null,
    val pendingCalibrationSuggestion: HallGPSSpeedCalibrator.CalibrationSuggestion? = null,
    val batteryConfigChemistry: BatteryChemistry? = null,
    val batteryConfigCellCount: Int = 0,
    val batteryConfigNominalVoltage: Double = 0.0,
    val batteryConfigCapacityAh: Double = 0.0,
    val batteryConfigIsUserConfirmed: Boolean = false,
    val activeBatteryProfileTarget: CustomBatteryProfileTarget = CustomBatteryProfileTarget.GlobalDefault,
    val activeBatteryProfileDeviceId: String? = null
) {
    val effectiveOdometerMultiplier: Double
        get() = OdometerCalibrationConfig(
            followHallSpeedMultiplier = odometerFollowsHallMultiplier,
            independentMultiplier = odometerCustomMultiplier
        ).effectiveMultiplier(hallSpeedMultiplier)
}

/**
 * Fork 独立增量功能状态中心（与上游 DashboardRuntime 解耦，最大化减少 rebase 冲突）：
 * 1. 霍尔/GPS 速度自动校准与手动倍率
 * 2. 高清高德 scale=2 瓦片 / 原版高德静态图 切换
 * 3. 自定义外观偏好（浅色 / 深色 / 跟随系统）
 */
class CustomFeatureStore internal constructor(
    context: Context,
    prefsName: String = PREFS_NAME,
    tripsDir: File = File(context.applicationContext.filesDir, "CustomTrips"),
    private val startBackgroundManagers: Boolean = true
) {

    data class LiveCalibrationParams(
        val multiplier: Double,
        val leadEnabled: Boolean,
        val leadSeconds: Double,
        val autoEnabled: Boolean
    )

    private val appContext = context.applicationContext
    private val prefs = appContext.getSharedPreferences(prefsName, Context.MODE_PRIVATE)

    private val _navigationEnergyOverlayEnabled = MutableStateFlow(true)
    val navigationEnergyOverlayEnabled: StateFlow<Boolean> = _navigationEnergyOverlayEnabled.asStateFlow()

    private val _cachedNavEnergyBaseline = MutableStateFlow<HistoricalEnergyBaseline?>(null)
    val cachedNavEnergyBaseline: StateFlow<HistoricalEnergyBaseline?> = _cachedNavEnergyBaseline.asStateFlow()

    private val _tripsContentRevision = MutableStateFlow(0L)
    val tripsContentRevision: StateFlow<Long> = _tripsContentRevision.asStateFlow()

    private val _metadataRevision = MutableStateFlow(0L)
    val metadataRevision: StateFlow<Long> = _metadataRevision.asStateFlow()

    private val _manualMarkersRevision = MutableStateFlow(0L)
    val manualMarkersRevision: StateFlow<Long> = _manualMarkersRevision.asStateFlow()

    private val _parkingLocations = MutableStateFlow<List<com.zyfzsi.ninebotdash.core.custom.ParkingLocationRecord>>(emptyList())
    val parkingLocations: StateFlow<List<com.zyfzsi.ninebotdash.core.custom.ParkingLocationRecord>> = _parkingLocations.asStateFlow()

    private val _parkingStorageState = MutableStateFlow<com.zyfzsi.ninebotdash.core.custom.ParkingLocationStorageState>(
        com.zyfzsi.ninebotdash.core.custom.ParkingLocationStorageState.Healthy
    )
    val parkingStorageState: StateFlow<com.zyfzsi.ninebotdash.core.custom.ParkingLocationStorageState> = _parkingStorageState.asStateFlow()

    private val _privacyZones = MutableStateFlow<List<com.zyfzsi.ninebotdash.core.custom.PrivacyZone>>(emptyList())
    val privacyZones: StateFlow<List<com.zyfzsi.ninebotdash.core.custom.PrivacyZone>> = _privacyZones.asStateFlow()

    private val _privacyStorageState = MutableStateFlow<com.zyfzsi.ninebotdash.core.custom.PrivacyZoneStorageState>(
        com.zyfzsi.ninebotdash.core.custom.PrivacyZoneStorageState.Healthy
    )
    val privacyStorageState: StateFlow<com.zyfzsi.ninebotdash.core.custom.PrivacyZoneStorageState> = _privacyStorageState.asStateFlow()

    val ecoSpeedAnalyticsCache: com.zyfzsi.ninebotdash.core.custom.EcoSpeedAnalyticsCache =
        com.zyfzsi.ninebotdash.core.custom.EcoSpeedAnalyticsCache()

    private val _backupStartupRecoveryReport = MutableStateFlow<RestoreStartupRecoveryReport?>(null)
    val backupStartupRecoveryReport: StateFlow<RestoreStartupRecoveryReport?> = _backupStartupRecoveryReport.asStateFlow()

    // =========================================================================
    // F08: Local MBTiles Offline Map Store, Corridor Warmup & Passive Network Tracker
    // =========================================================================

    sealed class OfflineMapImportState {
        object Idle : OfflineMapImportState()
        data class Importing(
            val fileName: String,
            val copiedBytes: Long,
            val totalBytes: Long?
        ) : OfflineMapImportState() {
            val progress: Float
                get() = if (totalBytes != null && totalBytes > 0L) {
                    (copiedBytes.toDouble() / totalBytes.toDouble()).coerceIn(0.0, 1.0).toFloat()
                } else 0f
        }
        data class Succeeded(val packName: String) : OfflineMapImportState()
        data class Failed(val message: String, val canRetry: Boolean) : OfflineMapImportState()
    }

    val localMBTilesStore: LocalMBTilesStore = LocalMBTilesStore(
        managedDir = File(appContext.filesDir, "OfflineMapPacks")
    )
    val mapNetworkReceiptTracker: com.zyfzsi.ninebotdash.core.custom.MapTileNetworkReceiptTracker =
        com.zyfzsi.ninebotdash.core.custom.MapTileNetworkReceiptTracker()

    val offlineCorridorWarmupEngine: OfflineRouteCorridorWarmupCore<android.graphics.Bitmap> =
        OfflineRouteCorridorWarmupCore(
            isPayloadUsable = { !it.isRecycled },
            estimateBytes = { bmp, _ -> bmp.allocationByteCount.toLong() },
            tileLoader = { pack, cell, sizePx, styleMode ->
                localMBTilesStore.renderTileForCell(pack, cell, sizePx, styleMode)
            }
        ).apply {
            onStatusChange = { st -> _offlineCorridorWarmupStatus.value = st }
        }

    private val _offlineMapPacks = MutableStateFlow<List<com.zyfzsi.ninebotdash.core.custom.LocalMBTilesPack>>(emptyList())
    val offlineMapPacks: StateFlow<List<com.zyfzsi.ninebotdash.core.custom.LocalMBTilesPack>> = _offlineMapPacks.asStateFlow()

    private val _activeOfflineMapPack = MutableStateFlow<com.zyfzsi.ninebotdash.core.custom.LocalMBTilesPack?>(null)
    val activeOfflineMapPack: StateFlow<com.zyfzsi.ninebotdash.core.custom.LocalMBTilesPack?> = _activeOfflineMapPack.asStateFlow()

    private val _offlineMapStorageState = MutableStateFlow<com.zyfzsi.ninebotdash.core.custom.LocalMBTilesStorageState>(
        com.zyfzsi.ninebotdash.core.custom.LocalMBTilesStorageState.Healthy
    )
    val offlineMapStorageState: StateFlow<com.zyfzsi.ninebotdash.core.custom.LocalMBTilesStorageState> = _offlineMapStorageState.asStateFlow()

    private val _offlineMapUsedBytes = MutableStateFlow(0L)
    val offlineMapUsedBytes: StateFlow<Long> = _offlineMapUsedBytes.asStateFlow()

    private val _offlineMapPendingCleanups = MutableStateFlow(0)
    val offlineMapPendingCleanups: StateFlow<Int> = _offlineMapPendingCleanups.asStateFlow()

    private val _offlineCorridorWarmupStatus = MutableStateFlow(
        com.zyfzsi.ninebotdash.core.custom.OfflineCorridorWarmupStatus()
    )
    val offlineCorridorWarmupStatus: StateFlow<com.zyfzsi.ninebotdash.core.custom.OfflineCorridorWarmupStatus> =
        _offlineCorridorWarmupStatus.asStateFlow()

    private val _mapNetworkConnectivityState = MutableStateFlow<com.zyfzsi.ninebotdash.core.custom.MapNetworkConnectivityState>(
        com.zyfzsi.ninebotdash.core.custom.MapNetworkConnectivityState.Offline
    )
    val mapNetworkConnectivityState: StateFlow<com.zyfzsi.ninebotdash.core.custom.MapNetworkConnectivityState> =
        _mapNetworkConnectivityState.asStateFlow()

    private val _offlineMapImportState = MutableStateFlow<OfflineMapImportState>(OfflineMapImportState.Idle)
    val offlineMapImportState: StateFlow<OfflineMapImportState> = _offlineMapImportState.asStateFlow()

    private val _realtimeOfflineTileMissingReason = MutableStateFlow<String?>(null)
    val realtimeOfflineTileMissingReason: StateFlow<String?> = _realtimeOfflineTileMissingReason.asStateFlow()

    private val importCancelFlag = java.util.concurrent.atomic.AtomicBoolean(false)
    @Volatile
    private var lastImportSourceUri: android.net.Uri? = null
    @Volatile
    private var lastImportFileName: String? = null
    @Volatile
    private var lastImportExpectedBytes: Long? = null
    @Volatile
    private var lastKnownNavRoute: com.zyfzsi.ninebotdash.core.navigation.NavigationRoute? = null
    @Volatile
    private var lastKnownNavFullScreen: Boolean = false
    @Volatile
    private var lastKnownNavStyle: AndroidDarkMapTileManager.StyleMode = AndroidDarkMapTileManager.StyleMode.DARK_COCKPIT

    @Volatile
    private var startupContinuationCompleted = false

    private fun runStartupRecoveryChainOnIO(): RestoreStartupRecoveryReport {
        val backupRecovery = BackupRestorePreviewEngine.performStartupRecovery(
            store = tripRecorderStore,
            sidecarStore = rideSidecarStore,
            manualMarkerStore = manualMarkerStore,
            vehicleProfileStore = vehicleProfileRegistryStore
        )
        _backupStartupRecoveryReport.value = backupRecovery
        if (backupRecovery.blockedTxIds.isNotEmpty() || backupRecovery.errors.isNotEmpty()) {
            // Group 2: Halt startup continuation until unresolved backup recovery is cleared!
            reloadRecordedTrips()
            reloadParkingLocations()
            reloadPrivacyZones()
            return backupRecovery
        }
        if (!startupContinuationCompleted) {
            startupContinuationCompleted = true
            tripDraftCoordinator.performStartupRecoveryWithMarkersSync(manualMarkerStore)
            reloadRecordedTrips()
            reloadParkingLocations()
            reloadPrivacyZones()
            tripCloudFolderManager.start()
        } else {
            reloadRecordedTrips()
        }
        return backupRecovery
    }

    fun retryBackupStartupRecovery(onComplete: ((RestoreStartupRecoveryReport) -> Unit)? = null) {
        storeScope.launch(Dispatchers.IO) {
            val report = runStartupRecoveryChainOnIO()
            onComplete?.let { cb -> postToMain { cb(report) } }
        }
    }

    val manualMarkerStore: TripManualMarkerStore = TripManualMarkerStore(tripsDir)
    val parkingLocationStore: ParkingLocationStore = ParkingLocationStore(tripsDir)
    val privacyZoneStore: PrivacyZoneStore = PrivacyZoneStore(tripsDir)
    val vehicleProfileRegistryStore: VehicleProfileRegistryStore = VehicleProfileRegistryStore(tripsDir)

    private val navEnergyBaselineGeneration = AtomicLong(0L)
    private var navEnergyBaselineJob: Job? = null
    @Volatile
    private var isInitialized = false

    val rideSidecarStore: RideTripSidecarStore = RideTripSidecarStore(
        SharedPreferencesRideSidecarStorage(prefs, onWrite = {
            if (isInitialized) {
                bumpMetadataRevision()
            }
        })
    )
    val tripRecorderStore: TripRecorderStore = TripRecorderStore(tripsDir)
    val tripDraftCoordinator: TripDraftCoordinator = TripDraftCoordinator(
        sessionHub = CustomRideSessionHub.shared,
        recorderStore = tripRecorderStore
    )
    val tripCloudFolderManager: TripCloudFolderManager = TripCloudFolderManager(
        context = appContext,
        tripRecorderStore = tripRecorderStore,
        onLocalTripsChanged = { reloadRecordedTrips() }
    )
    private val mainHandler: Handler? = runCatching { Looper.getMainLooper()?.let(::Handler) }.getOrNull()
    private fun postToMain(block: () -> Unit) {
        val h = mainHandler
        if (h != null) h.post(block) else block()
    }
    private val lock = Any()
    private val calibrator = HallGPSSpeedCalibrator()
    private val amapHDFetcher = AmapHDTileFetcher(appContext)
    private var boundTileManagerRef: WeakReference<AndroidDarkMapTileManager>? = null
    private val storeScope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    private var boundRuntimeRef: WeakReference<DashboardRuntime>? = null
    private var runtimeObserverJob: Job? = null
    private var powerOffWatchdogJob: Job? = null
    private val deviceBatteryProfiles = HashMap<String, CustomBatteryPackProfile>()
    private var defaultBatteryProfile: CustomBatteryPackProfile? = null

    @Volatile
    private var liveParams: LiveCalibrationParams

    @Volatile
    private var liveMapProvider: MapTileProviderMode

    @Volatile
    var onDashboardLightModeChanged: ((Boolean) -> Unit)? = null

    private val _uiState: MutableStateFlow<CustomFeatureUiState>
    val uiState: StateFlow<CustomFeatureUiState>

    val effectiveOdometerMultiplier: Double
        get() = _uiState.value.effectiveOdometerMultiplier

    init {
        val savedMult = if (prefs.contains(KEY_HALL_MULTIPLIER)) {
            HallGPSSpeedCalibrator.clampMultiplier(prefs.getFloat(KEY_HALL_MULTIPLIER, 1.0f).toDouble())
        } else {
            1.0
        }
        val savedAuto = prefs.getBoolean(KEY_HALL_AUTO_CALIBRATE, true)
        val savedLead = prefs.getBoolean(KEY_HALL_LEAD_ENABLED, false)
        val savedLeadSec = prefs.getFloat(KEY_HALL_LEAD_SECONDS, 0.16f).toDouble()
            .coerceIn(0.0, HallGPSSpeedCalibrator.MAX_LEAD_SECONDS)
        val savedOdoFollowsHall = prefs.getBoolean(KEY_ODOMETER_FOLLOWS_HALL, true)
        val savedOdoCustomMult = if (prefs.contains(KEY_ODOMETER_CUSTOM_MULTIPLIER)) {
            OdometerCalibrationConstants.clampMultiplier(
                prefs.getFloat(KEY_ODOMETER_CUSTOM_MULTIPLIER, 1.0f).toDouble()
            )
        } else {
            OdometerCalibrationConstants.DEFAULT_MULTIPLIER
        }
        val savedProvider = MapTileProviderMode.fromRaw(prefs.getString(KEY_MAP_TILE_PROVIDER, null))
        val savedScheme = CustomColorSchemePreference.fromRaw(prefs.getString(KEY_COLOR_SCHEME, null))
        val savedUiStyleMode = CustomUiStyleMode.fromRaw(prefs.getString(KEY_UI_STYLE_MODE, null))
        val savedSolidDock = prefs.getBoolean(KEY_LIQUID_GLASS_SOLID_DOCK, false)
        val savedLightMode = prefs.getBoolean(KEY_DASHBOARD_LIGHT_MODE, false)
        GlobalDashboardLightMode.isEnabled = savedLightMode
        val savedWaveformOverlay = prefs.getBoolean(KEY_POWER_WAVEFORM_OVERLAY, false)
        GlobalPowerWaveformOverlay.isEnabled = savedWaveformOverlay
        val savedNavEnergyOverlay = prefs.getBoolean(KEY_NAV_ENERGY_OVERLAY_ENABLED, true)
        _navigationEnergyOverlayEnabled.value = savedNavEnergyOverlay
        GlobalNavigationEnergyOverlay.isEnabled = savedNavEnergyOverlay
        val savedNavTargetSocEnabled = prefs.getBoolean(KEY_NAV_TARGET_SOC_ENABLED, false)
        val savedNavTargetSocPercent = prefs.getFloat(KEY_NAV_TARGET_SOC_PERCENT, 20.0f).toDouble()
            .coerceIn(5.0, 90.0)
        com.zyfzsi.ninebotdash.core.custom.GlobalNavigationTargetSocOverlay.isEnabled = savedNavTargetSocEnabled
        com.zyfzsi.ninebotdash.core.custom.GlobalNavigationTargetSocOverlay.targetArrivalSocPercent = savedNavTargetSocPercent
        val savedElectricityCostEnabled = prefs.getBoolean(KEY_ELECTRICITY_COST_ENABLED, true)
        val savedElectricityUnitPrice = prefs.getFloat(KEY_ELECTRICITY_UNIT_PRICE_CNY, 0.6f).toDouble()
            .coerceIn(0.1, 5.0)
        val savedSafetyEnabled = prefs.getBoolean(KEY_SAFETY_GUARDIAN_ENABLED, true)
        val savedCellDelta = prefs.getInt(KEY_SAFETY_CELL_DELTA_MV, 50).coerceIn(20, 300)
        val savedCellTemp = prefs.getFloat(KEY_SAFETY_CELL_TEMP_C, 55.0f).toDouble().coerceIn(35.0, 85.0)
        val savedMosTemp = prefs.getFloat(KEY_SAFETY_MOS_TEMP_C, 75.0f).toDouble().coerceIn(45.0, 110.0)
        val savedTireLow = prefs.getFloat(KEY_SAFETY_TIRE_LOW_BAR, 1.8f).toDouble().coerceIn(1.0, 2.5)
        val savedTireHigh = prefs.getFloat(KEY_SAFETY_TIRE_HIGH_BAR, 3.2f).toDouble().coerceIn(2.4, 4.5)
        val savedAutoStop = prefs.getBoolean(KEY_AUTO_STOP_ON_POWER_OFF, true)
        val savedLastNon25Scale = if (prefs.contains(KEY_LAST_NON25_MAX_SCALE_KMH)) {
            clampNon25MaxScaleKmh(prefs.getFloat(KEY_LAST_NON25_MAX_SCALE_KMH, 80.0f).toDouble())
        } else {
            80.0
        }

        liveParams = LiveCalibrationParams(
            multiplier = savedMult,
            leadEnabled = savedLead,
            leadSeconds = savedLeadSec,
            autoEnabled = savedAuto
        )
        liveMapProvider = savedProvider

        val loadedProfiles = loadDeviceBatteryProfilesFromPrefs()
        deviceBatteryProfiles.putAll(loadedProfiles)
        val loadedDefault = loadDefaultBatteryProfileFromPrefs()
        defaultBatteryProfile = loadedDefault

        CustomRideSessionHub.shared.setPersistedBatteryProfiles(deviceBatteryProfiles)
        CustomRideSessionHub.shared.setOnDeviceBatteryProfileUpdated { devId, profile ->
            synchronized(lock) {
                val normId = devId.trim().uppercase(Locale.US)
                if (profile != null && profile.isUserConfirmed) {
                    deviceBatteryProfiles[normId] = profile
                } else {
                    deviceBatteryProfiles.remove(normId)
                }
                persistDeviceBatteryProfilesToPrefs()
            }
        }

        _uiState = MutableStateFlow(
            CustomFeatureUiState(
                hallSpeedMultiplier = savedMult,
                hallAutoCalibrateEnabled = savedAuto,
                hallLeadCompensationEnabled = savedLead,
                hallLeadSeconds = savedLeadSec,
                odometerFollowsHallMultiplier = savedOdoFollowsHall,
                odometerCustomMultiplier = savedOdoCustomMult,
                mapTileProvider = savedProvider,
                colorSchemePreference = savedScheme,
                uiStyleMode = savedUiStyleMode,
                liquidGlassSolidDockEnabled = savedSolidDock,
                dashboardLightModeEnabled = savedLightMode,
                powerWaveformOverlayEnabled = savedWaveformOverlay,
                navigationEnergyOverlayEnabled = savedNavEnergyOverlay,
                navigationTargetSocEnabled = savedNavTargetSocEnabled,
                navigationTargetSocPercent = savedNavTargetSocPercent,
                electricityCostEnabled = savedElectricityCostEnabled,
                electricityUnitPriceCny = savedElectricityUnitPrice,
                safetyGuardianEnabled = savedSafetyEnabled,
                safetyCellDeltaThresholdMv = savedCellDelta,
                safetyCellTempThresholdC = savedCellTemp,
                safetyMosTempThresholdC = savedMosTemp,
                safetyTireLowBar = savedTireLow,
                safetyTireHighBar = savedTireHigh,
                autoStopOnPowerOffEnabled = savedAutoStop,
                lastNon25MaxScaleKmh = savedLastNon25Scale,
                batteryConfigChemistry = loadedDefault?.chemistry,
                batteryConfigCellCount = loadedDefault?.sanitizedCellCount ?: 0,
                batteryConfigNominalVoltage = loadedDefault?.sanitizedNominalVoltageV ?: 0.0,
                batteryConfigCapacityAh = loadedDefault?.sanitizedCapacityAh ?: 0.0,
                batteryConfigIsUserConfirmed = loadedDefault?.isUserConfirmed == true,
                activeBatteryProfileTarget = CustomBatteryProfileTarget.GlobalDefault,
                activeBatteryProfileDeviceId = null
            )
        )
        uiState = _uiState.asStateFlow()
        isInitialized = true
        runCatching {
            com.zyfzsi.ninebotdash.core.custom.CustomDiagnosticLogStore.shared.configure(
                directory = File(appContext.filesDir, "CustomDiagnostics"),
                persistence = SharedPrefsCustomDiagPersistence(prefs)
            )
            com.zyfzsi.ninebotdash.core.custom.CustomDiagnosticLogStore.shared.setActiveSessionId(
                CustomRideSessionHub.shared.currentSessionId
            )
        }
        syncSafetyGuardianConfig()
        syncRideSessionConfig()
        syncOdometerCalibrationToHub()
        tripDraftCoordinator.setOnStateChanged { coordinatorState ->
            _uiState.update {
                it.copy(
                    recoverableTripDrafts = coordinatorState.recoverableDrafts,
                    pendingFailedTrips = coordinatorState.pendingFailedTrips,
                    tripPersistenceErrorMessage = coordinatorState.lastErrorMessage
                )
            }
        }
        manualMarkerStore.onRevisionChanged = { rev ->
            _manualMarkersRevision.value = rev
        }
        tripDraftCoordinator.setOnTripSaved { savedTrip ->
            CustomRideSessionHub.shared.batterySnapshotCoordinator.consumeAndBindIfEligible(
                sessionId = savedTrip.id,
                into = rideSidecarStore
            )
            bindFrozenOdometerSnapshotIfAbsent(savedTrip.id)
            // F04: Bind live manual markers strictly AFTER formal trip archive succeeds, serialized behind live writes.
            manualMarkerStore.bindRideSessionBarrier(savedTrip.id, savedTrip.id)
            // F05: Auto-record parking location from archived trip's tail valid GPS points (real horizontalAccuracyMeters only).
            recordParkingFromArchivedTripAsync(savedTrip)
            _uiState.update { it.copy(lastAutoArchivedTrip = savedTrip.summary) }
            reloadRecordedTrips()
        }
        tripDraftCoordinator.setMarkerDetachHook { discardedSessionId ->
            manualMarkerStore.detachMarkersForDiscardedSessionBarrier(discardedSessionId)
        }
        if (startBackgroundManagers) {
            tripCloudFolderManager.attachDraftCoordinator(tripDraftCoordinator)
            tripDraftCoordinator.startMonitoring()
            // Group 2: Single serialized startup chain; halts before draft recovery/cloud sync if backup recovery fails,
            // and resumes through the exact same chain once `retryBackupStartupRecovery()` succeeds!
            storeScope.launch(Dispatchers.IO) {
                runStartupRecoveryChainOnIO()
            }
        }
    }

    fun liveCalibrationParams(): LiveCalibrationParams = liveParams

    fun computeNinebotLeadDeltaKmh(rawHallSpeedKmh: Double?, longitudinalG: Double): Double {
        val p = liveParams
        if (!p.leadEnabled || rawHallSpeedKmh == null) return 0.0
        val calWithLead = HallGPSSpeedCalibrator.calibratedDisplaySpeed(
            rawHallSpeedKmh = rawHallSpeedKmh,
            multiplier = p.multiplier,
            longitudinalG = longitudinalG,
            bumpIntensity = 0.0,
            leadCompensationEnabled = true,
            leadSeconds = p.leadSeconds
        )
        val base = max(0.0, rawHallSpeedKmh) * p.multiplier
        return calWithLead - base
    }

    fun setHallSpeedMultiplier(raw: Double) {
        val clamped = HallGPSSpeedCalibrator.clampMultiplier(raw)
        prefs.edit().putFloat(KEY_HALL_MULTIPLIER, clamped.toFloat()).apply()
        synchronized(lock) {
            calibrator.resetWindow()
        }
        _uiState.update { it.copy(hallSpeedMultiplier = clamped) }
        syncLiveParams()
        syncOdometerCalibrationToHub()
    }

    fun setOdometerCalibration(followsHall: Boolean, customMultiplier: Double) {
        val clamped = OdometerCalibrationConstants.clampMultiplier(customMultiplier)
        prefs.edit()
            .putBoolean(KEY_ODOMETER_FOLLOWS_HALL, followsHall)
            .putFloat(KEY_ODOMETER_CUSTOM_MULTIPLIER, clamped.toFloat())
            .apply()
        _uiState.update {
            it.copy(
                odometerFollowsHallMultiplier = followsHall,
                odometerCustomMultiplier = clamped
            )
        }
        syncOdometerCalibrationToHub()
    }

    fun setOdometerFollowsHallMultiplier(followsHall: Boolean) {
        setOdometerCalibration(followsHall, _uiState.value.odometerCustomMultiplier)
    }

    fun setOdometerCustomMultiplier(customMultiplier: Double) {
        setOdometerCalibration(_uiState.value.odometerFollowsHallMultiplier, customMultiplier)
    }

    fun resetOdometerCalibrationToDefault() {
        setOdometerCalibration(true, OdometerCalibrationConstants.DEFAULT_MULTIPLIER)
    }

    fun applySuggestedOdometerMultiplier(suggested: Double) {
        setOdometerCalibration(followsHall = false, customMultiplier = suggested)
    }

    private fun syncOdometerCalibrationToHub() {
        val cur = _uiState.value
        CustomRideSessionHub.shared.updateOdometerCalibrationSetting(
            effectiveMultiplier = cur.effectiveOdometerMultiplier,
            followsHall = cur.odometerFollowsHallMultiplier
        )
    }

    fun setHallAutoCalibrateEnabled(enabled: Boolean) {
        prefs.edit().putBoolean(KEY_HALL_AUTO_CALIBRATE, enabled).apply()
        if (!enabled) {
            synchronized(lock) { calibrator.resetWindow() }
        }
        _uiState.update { it.copy(hallAutoCalibrateEnabled = enabled) }
        syncLiveParams()
    }

    fun setHallLeadCompensationEnabled(enabled: Boolean) {
        prefs.edit().putBoolean(KEY_HALL_LEAD_ENABLED, enabled).apply()
        _uiState.update { it.copy(hallLeadCompensationEnabled = enabled) }
        syncLiveParams()
    }

    fun setHallLeadSeconds(seconds: Double) {
        val clamped = seconds.coerceIn(0.0, HallGPSSpeedCalibrator.MAX_LEAD_SECONDS)
        prefs.edit().putFloat(KEY_HALL_LEAD_SECONDS, clamped.toFloat()).apply()
        _uiState.update { it.copy(hallLeadSeconds = clamped) }
        syncLiveParams()
    }

    fun setMapTileProvider(mode: MapTileProviderMode) {
        prefs.edit().putString(KEY_MAP_TILE_PROVIDER, mode.rawValue).apply()
        liveMapProvider = mode
        _uiState.update { it.copy(mapTileProvider = mode) }
        _realtimeOfflineTileMissingReason.value = null
        // Synchronously invalidate cache epoch BEFORE rebinding tile manager so in-flight tiles never pollute cache!
        offlineCorridorWarmupEngine.invalidateCacheSynchronously()
        applyTileManagerBinding()
        if (mode == MapTileProviderMode.LOCAL_MBTILES) {
            val active = localMBTilesStore.activePack()
            val curRoute = lastKnownNavRoute
            if (curRoute != null) {
                val curPos = boundRuntimeRef?.get()?.currentFreshLocationForParking()?.let {
                    com.zyfzsi.ninebotdash.core.navigation.GeoCoordMath.wgs84ToGcj02(
                        com.zyfzsi.ninebotdash.core.navigation.NavigationGeoPoint(it.latitude, it.longitude)
                    )
                }
                // Switch provider within the SAME navigation: MUST preserve manual cancel flag!
                offlineCorridorWarmupEngine.onProviderSwitchedToLocal(
                    routeLabel = curRoute.destinationName,
                    polylineGcj02 = extractRoutePolyline(curRoute),
                    pack = active,
                    currentPositionGcj02 = curPos,
                    styleMode = lastKnownNavStyle,
                    fullScreenCoverage = lastKnownNavFullScreen
                )
            }
        } else {
            // Pause warmup while preserving active nav session & manual cancel state!
            offlineCorridorWarmupEngine.pauseForOnlineProvider()
        }
    }

    fun setColorSchemePreference(pref: CustomColorSchemePreference) {
        prefs.edit().putString(KEY_COLOR_SCHEME, pref.rawValue).apply()
        _uiState.update { it.copy(colorSchemePreference = pref) }
    }

    fun setUiStyleMode(mode: CustomUiStyleMode) {
        prefs.edit().putString(KEY_UI_STYLE_MODE, mode.rawValue).apply()
        _uiState.update { it.copy(uiStyleMode = mode) }
    }

    fun setLiquidGlassSolidDockEnabled(enabled: Boolean) {
        prefs.edit().putBoolean(KEY_LIQUID_GLASS_SOLID_DOCK, enabled).apply()
        _uiState.update { it.copy(liquidGlassSolidDockEnabled = enabled) }
    }

    fun setDashboardLightModeEnabled(enabled: Boolean) {
        prefs.edit().putBoolean(KEY_DASHBOARD_LIGHT_MODE, enabled).apply()
        GlobalDashboardLightMode.isEnabled = enabled
        _uiState.update { it.copy(dashboardLightModeEnabled = enabled) }
        onDashboardLightModeChanged?.invoke(enabled)
    }

    fun setPowerWaveformOverlayEnabled(enabled: Boolean) {
        prefs.edit().putBoolean(KEY_POWER_WAVEFORM_OVERLAY, enabled).apply()
        GlobalPowerWaveformOverlay.isEnabled = enabled
        _uiState.update { it.copy(powerWaveformOverlayEnabled = enabled) }
    }

    fun setNavigationEnergyOverlayEnabled(enabled: Boolean) {
        prefs.edit().putBoolean(KEY_NAV_ENERGY_OVERLAY_ENABLED, enabled).apply()
        _navigationEnergyOverlayEnabled.value = enabled
        GlobalNavigationEnergyOverlay.isEnabled = enabled
        _uiState.update { it.copy(navigationEnergyOverlayEnabled = enabled) }
    }

    fun setNavigationTargetSocEnabled(enabled: Boolean) {
        prefs.edit().putBoolean(KEY_NAV_TARGET_SOC_ENABLED, enabled).apply()
        com.zyfzsi.ninebotdash.core.custom.GlobalNavigationTargetSocOverlay.isEnabled = enabled
        _uiState.update { it.copy(navigationTargetSocEnabled = enabled) }
    }

    fun setNavigationTargetSocPercent(percent: Double) {
        val clamped = if (percent.isFinite()) percent.coerceIn(5.0, 90.0) else 20.0
        prefs.edit().putFloat(KEY_NAV_TARGET_SOC_PERCENT, clamped.toFloat()).apply()
        com.zyfzsi.ninebotdash.core.custom.GlobalNavigationTargetSocOverlay.targetArrivalSocPercent = clamped
        _uiState.update { it.copy(navigationTargetSocPercent = clamped) }
    }

    fun setElectricityCostEnabled(enabled: Boolean) {
        prefs.edit().putBoolean(KEY_ELECTRICITY_COST_ENABLED, enabled).apply()
        _uiState.update { it.copy(electricityCostEnabled = enabled) }
        bumpMetadataRevision()
    }

    fun setElectricityUnitPriceCny(price: Double) {
        val clamped = if (price.isFinite()) price.coerceIn(0.1, 5.0) else 0.6
        prefs.edit().putFloat(KEY_ELECTRICITY_UNIT_PRICE_CNY, clamped.toFloat()).apply()
        _uiState.update { it.copy(electricityUnitPriceCny = clamped) }
        bumpMetadataRevision()
    }

    fun setSafetyGuardianEnabled(enabled: Boolean) {
        prefs.edit().putBoolean(KEY_SAFETY_GUARDIAN_ENABLED, enabled).apply()
        _uiState.update { it.copy(safetyGuardianEnabled = enabled) }
        syncSafetyGuardianConfig()
    }

    fun setSafetyCellDeltaThresholdMv(mv: Int) {
        val clamped = mv.coerceIn(20, 300)
        prefs.edit().putInt(KEY_SAFETY_CELL_DELTA_MV, clamped).apply()
        _uiState.update { it.copy(safetyCellDeltaThresholdMv = clamped) }
        syncSafetyGuardianConfig()
    }

    fun setSafetyCellTempThresholdC(tempC: Double) {
        val clamped = tempC.coerceIn(35.0, 85.0)
        prefs.edit().putFloat(KEY_SAFETY_CELL_TEMP_C, clamped.toFloat()).apply()
        _uiState.update { it.copy(safetyCellTempThresholdC = clamped) }
        syncSafetyGuardianConfig()
    }

    fun setSafetyMosTempThresholdC(tempC: Double) {
        val clamped = tempC.coerceIn(45.0, 110.0)
        prefs.edit().putFloat(KEY_SAFETY_MOS_TEMP_C, clamped.toFloat()).apply()
        _uiState.update { it.copy(safetyMosTempThresholdC = clamped) }
        syncSafetyGuardianConfig()
    }

    fun setSafetyTireLowBar(bar: Double) {
        val clamped = bar.coerceIn(1.0, 2.5)
        prefs.edit().putFloat(KEY_SAFETY_TIRE_LOW_BAR, clamped.toFloat()).apply()
        _uiState.update { it.copy(safetyTireLowBar = clamped) }
        syncSafetyGuardianConfig()
    }

    fun setSafetyTireHighBar(bar: Double) {
        val clamped = bar.coerceIn(2.4, 4.5)
        prefs.edit().putFloat(KEY_SAFETY_TIRE_HIGH_BAR, clamped.toFloat()).apply()
        _uiState.update { it.copy(safetyTireHighBar = clamped) }
        syncSafetyGuardianConfig()
    }

    fun setAutoStopOnPowerOffEnabled(enabled: Boolean) {
        prefs.edit().putBoolean(KEY_AUTO_STOP_ON_POWER_OFF, enabled).apply()
        _uiState.update { it.copy(autoStopOnPowerOffEnabled = enabled) }
        syncRideSessionConfig()
    }

    fun rememberNon25MaxScaleKmh(scale: Double) {
        if (scale == 25.0 || !scale.isFinite()) return
        val clamped = clampNon25MaxScaleKmh(scale)
        prefs.edit().putFloat(KEY_LAST_NON25_MAX_SCALE_KMH, clamped.toFloat()).apply()
        _uiState.update { it.copy(lastNon25MaxScaleKmh = clamped) }
    }

    fun toggled25ModeScale(currentMaxScaleKmh: Double): Double {
        if (currentMaxScaleKmh == 25.0) {
            return clampNon25MaxScaleKmh(_uiState.value.lastNon25MaxScaleKmh)
        }
        rememberNon25MaxScaleKmh(currentMaxScaleKmh)
        return 25.0
    }

    private fun syncSafetyGuardianConfig() {
        val cur = _uiState.value
        GlobalSafetyGuardian.config = GlobalSafetyGuardian.config.copy(
            isEnabled = cur.safetyGuardianEnabled,
            cellDeltaThresholdMv = cur.safetyCellDeltaThresholdMv,
            cellTempThresholdC = cur.safetyCellTempThresholdC,
            mosTempThresholdC = cur.safetyMosTempThresholdC,
            tireLowBar = cur.safetyTireLowBar,
            tireHighBar = cur.safetyTireHighBar
        )
    }

    private fun syncRideSessionConfig() {
        val cur = _uiState.value
        val activeDefault = synchronized(lock) { defaultBatteryProfile?.takeIf { it.isUserConfirmed } }
        CustomRideSessionHub.shared.config = CustomRideSessionHub.shared.config.copy(
            autoStopOnPowerOffEnabled = cur.autoStopOnPowerOffEnabled,
            defaultBatteryProfile = activeDefault
        )
    }

    fun setBatteryConfigChemistry(chemistry: BatteryChemistry?) {
        _uiState.update {
            it.copy(
                batteryConfigChemistry = chemistry,
                batteryConfigIsUserConfirmed = false
            )
        }
    }

    fun setBatteryConfigCellCount(cellCount: Int) {
        val clamped = if (cellCount <= 0) 0 else cellCount.coerceIn(6, 36)
        _uiState.update {
            it.copy(
                batteryConfigCellCount = clamped,
                batteryConfigIsUserConfirmed = false
            )
        }
    }

    fun setBatteryConfigNominalVoltage(voltage: Double) {
        val clamped = if (voltage <= 0.0 || !voltage.isFinite()) 0.0 else voltage.coerceIn(24.0, 120.0)
        _uiState.update {
            it.copy(
                batteryConfigNominalVoltage = clamped,
                batteryConfigIsUserConfirmed = false
            )
        }
    }

    fun setBatteryConfigCapacityAh(capacityAh: Double) {
        val clamped = if (capacityAh <= 0.0 || !capacityAh.isFinite()) 0.0 else capacityAh.coerceIn(5.0, 300.0)
        _uiState.update {
            it.copy(
                batteryConfigCapacityAh = clamped,
                batteryConfigIsUserConfirmed = false
            )
        }
    }

    fun saveUserConfirmedBatteryProfile(): CustomBatteryPackProfile {
        val cur = _uiState.value
        val target = cur.activeBatteryProfileTarget
        val profile = CustomBatteryPackProfile(
            nominalVoltageV = cur.batteryConfigNominalVoltage.takeIf { it in 24.0..120.0 },
            chemistry = cur.batteryConfigChemistry,
            cellCount = cur.batteryConfigCellCount.takeIf { it in 6..36 },
            capacityAh = cur.batteryConfigCapacityAh.takeIf { it in 5.0..300.0 },
            isUserConfirmed = true
        )
        val targetDeviceId = target.deviceIdOrNull
        if (targetDeviceId != null) {
            CustomRideSessionHub.shared.setUserConfirmedBatteryProfile(
                profile = profile,
                forDeviceId = targetDeviceId,
                allowActiveSessionBackfill = (target is CustomBatteryProfileTarget.OnlineBMS)
            )
        } else {
            synchronized(lock) {
                defaultBatteryProfile = profile
                persistDefaultBatteryProfileToPrefs(profile)
            }
            syncRideSessionConfig()
        }
        _uiState.update {
            it.copy(
                batteryConfigChemistry = profile.chemistry,
                batteryConfigCellCount = profile.sanitizedCellCount ?: 0,
                batteryConfigNominalVoltage = profile.sanitizedNominalVoltageV ?: 0.0,
                batteryConfigCapacityAh = profile.sanitizedCapacityAh ?: 0.0,
                batteryConfigIsUserConfirmed = true
            )
        }
        refreshNavEnergyBaselineAsync(clearExisting = false)
        return profile
    }

    fun syncBatteryProfileTarget(
        onlineBmsDeviceId: String?,
        onlineVehicleBleDeviceId: String?,
        preferredBmsDeviceId: String?
    ) {
        val target = CustomRideSessionHub.resolveBatteryProfileTarget(
            onlineBMSDeviceId = onlineBmsDeviceId,
            onlineVehicleBLEDeviceId = onlineVehicleBleDeviceId,
            preferredBMSDeviceId = preferredBmsDeviceId
        )
        val cur = _uiState.value
        if (cur.activeBatteryProfileTarget == target) return

        val profile = synchronized(lock) {
            val devId = target.deviceIdOrNull
            if (devId != null) deviceBatteryProfiles[devId] else defaultBatteryProfile
        }
        _uiState.update {
            it.copy(
                activeBatteryProfileTarget = target,
                activeBatteryProfileDeviceId = target.deviceIdOrNull,
                batteryConfigChemistry = profile?.chemistry,
                batteryConfigCellCount = profile?.sanitizedCellCount ?: 0,
                batteryConfigNominalVoltage = profile?.sanitizedNominalVoltageV ?: 0.0,
                batteryConfigCapacityAh = profile?.sanitizedCapacityAh ?: 0.0,
                batteryConfigIsUserConfirmed = profile?.isUserConfirmed == true
            )
        }
        // NAV-01/06: Clear stale baseline immediately on device/battery target switch to prevent cross-battery contamination.
        refreshNavEnergyBaselineAsync(clearExisting = true)
    }

    fun bindFrozenOdometerSnapshotIfAbsent(sessionId: String): Boolean {
        val frozen = CustomRideSessionHub.shared.consumeFrozenOdometerSnapshot(sessionId) ?: return false
        val existing = rideSidecarStore.metadata(sessionId)
        if (existing.odometerSnapshot != null) return false
        rideSidecarStore.updateMetadata(sessionId) { meta ->
            if (meta.odometerSnapshot == null) meta.copy(odometerSnapshot = frozen) else meta
        }
        return true
    }

    fun applyReloadedTrips(loaded: List<RecordedTrip>) {
        _uiState.update { it.copy(recordedTrips = loaded) }
        _tripsContentRevision.update { it + 1L }
        refreshNavEnergyBaselineAsync(clearExisting = false)
    }

    fun bumpMetadataRevision() {
        _metadataRevision.update { it + 1L }
        refreshNavEnergyBaselineAsync(clearExisting = false)
    }

    /** Returns preset tags (通勤/跑山/夜骑/长途/测试) merged with deduplicated historical tags. */
    fun allKnownTripTags(): List<String> {
        val merged = LinkedHashSet<String>(PRESET_TRIP_TAGS)
        for (meta in rideSidecarStore.allMetadata().values) {
            for (tag in meta.tags) {
                val cleaned = sanitizeTripTag(tag)
                if (cleaned != null) merged.add(cleaned)
            }
        }
        return merged.toList()
    }

    /** Returns current sidecar metadata for [tripId]. */
    fun tripMetadata(tripId: String): RideTripSidecarMetadata = rideSidecarStore.metadata(tripId)

    /** Toggles [tag] on [tripId], persists to sidecar, bumps metadataRevision, and refreshes baseline. */
    fun toggleTripTag(tripId: String, tag: String): RideTripSidecarMetadata {
        val cleaned = sanitizeTripTag(tag) ?: return rideSidecarStore.metadata(tripId)
        return rideSidecarStore.updateMetadata(forTripId = tripId) { meta ->
            val nextTags = if (meta.tags.contains(cleaned)) {
                meta.tags.filterNot { it == cleaned }
            } else {
                meta.tags + cleaned
            }
            meta.copy(tags = nextTags)
        }
    }

    /** Adds a custom tag to [tripId] (idempotent), persists to sidecar, bumps metadataRevision, and refreshes baseline. */
    fun addCustomTripTag(tripId: String, rawTag: String): RideTripSidecarMetadata {
        val cleaned = sanitizeTripTag(rawTag) ?: return rideSidecarStore.metadata(tripId)
        return rideSidecarStore.updateMetadata(forTripId = tripId) { meta ->
            if (meta.tags.contains(cleaned)) meta else meta.copy(tags = meta.tags + cleaned)
        }
    }

    /** Sets or clears the modification comparison tag (`modTag`) for [tripId]. */
    fun setTripModificationTag(tripId: String, rawModTag: String?): RideTripSidecarMetadata {
        val cleaned = rawModTag?.trim()?.takeIf { it.isNotEmpty() }
        return rideSidecarStore.updateMetadata(forTripId = tripId) { meta ->
            meta.copy(modTag = cleaned)
        }
    }

    /** Atomically updates vehicle, battery, and modification snapshots for [tripId]. */
    fun updateTripConfigSnapshot(
        tripId: String,
        vehicleSnapshotName: String?,
        batterySnapshotLabel: String?,
        modTag: String?
    ): RideTripSidecarMetadata {
        val cleanVehicle = vehicleSnapshotName?.trim()?.takeIf { it.isNotEmpty() }
        val cleanBattery = batterySnapshotLabel?.trim()?.takeIf { it.isNotEmpty() }
        val cleanMod = modTag?.trim()?.takeIf { it.isNotEmpty() }
        return rideSidecarStore.updateMetadata(forTripId = tripId) { meta ->
            meta.copy(
                vehicleSnapshotName = cleanVehicle,
                batterySnapshotLabel = cleanBattery,
                modTag = cleanMod
            )
        }
    }

    private fun sanitizeTripTag(raw: String): String? {
        val cleaned = raw.trim().removePrefix("#").trim()
        return cleaned.takeIf { it.isNotEmpty() }
    }

    fun refreshNavEnergyBaselineAsync(clearExisting: Boolean = false): Job {
        val gen = navEnergyBaselineGeneration.incrementAndGet()
        if (clearExisting) {
            _cachedNavEnergyBaseline.value = null
            GlobalNavigationEnergyOverlay.cachedBaseline = HistoricalEnergyBaseline()
        }
        val stateSnapshot = _uiState.value
        val tripsSnapshot = stateSnapshot.recordedTrips
        val metadataSnapshot = rideSidecarStore.allMetadata()
        val activeDeviceId = stateSnapshot.activeBatteryProfileDeviceId
        val activeBatteryLabel = buildActiveBatteryLabel(stateSnapshot)
        val job = storeScope.launch(Dispatchers.Default) {
            val coreTrips = tripsSnapshot.map { it.toCoreTrip() }
            val computed = NavigationEnergyPredictor.buildHistoricalBaseline(
                trips = coreTrips,
                metadataByTripId = metadataSnapshot,
                activeDeviceUUID = activeDeviceId,
                activeBatteryLabel = activeBatteryLabel
            )
            val ecoReport = ecoSpeedAnalyticsCache.analyze(
                trips = coreTrips,
                storeMutationRevision = _tripsContentRevision.value * 1_000_000L + _metadataRevision.value,
                metadataByTripId = metadataSnapshot,
                config = com.zyfzsi.ninebotdash.core.custom.EcoSpeedAnalysisConfig.DEFAULT
            )
            if (gen == navEnergyBaselineGeneration.get()) {
                _cachedNavEnergyBaseline.value = computed
                GlobalNavigationEnergyOverlay.cachedBaseline = computed
                com.zyfzsi.ninebotdash.core.custom.GlobalNavigationTargetSocOverlay.cachedEcoSpeedReport = ecoReport
            }
        }
        synchronized(lock) {
            navEnergyBaselineJob = job
        }
        return job
    }

    private fun buildActiveBatteryLabel(state: CustomFeatureUiState): String? {
        if (!state.batteryConfigIsUserConfirmed) return null
        val parts = mutableListOf<String>()
        if (state.batteryConfigNominalVoltage in 24.0..120.0) {
            parts.add("${state.batteryConfigNominalVoltage.roundToInt()}V")
        }
        if (state.batteryConfigCapacityAh in 5.0..300.0) {
            parts.add("${state.batteryConfigCapacityAh.roundToInt()}Ah")
        }
        state.batteryConfigChemistry?.let { parts.add(it.displayName) }
        return parts.takeIf { it.isNotEmpty() }?.joinToString(" ")
    }

    /**
     * 单向观察上游 [DashboardRuntime] 的已发布遥测与连接态（零侵入上游 Core/Runtime）：
     * - 同步彦阳 YYBMS 实时数据到 [CustomRideSessionHub]（供 #2 安全告警条与 #4 动态续航使用）
     * - 监听九号原车 BLE 断连或熄火状态，执行 #10 熄火 5 秒防抖停流与行程归档（绝不做上车自动拉起投屏）
     */
    fun bindRuntime(runtime: DashboardRuntime) {
        synchronized(lock) {
            if (boundRuntimeRef?.get() === runtime && runtimeObserverJob?.isActive == true) {
                return
            }
            boundRuntimeRef = WeakReference(runtime)
            runtimeObserverJob?.cancel()
            powerOffWatchdogJob?.cancel()

            runtimeObserverJob = storeScope.launch {
                var wasStreaming = false
                var prevBmsConnected = false
                var prevBmsDeviceId: String? = null
                var bmsConnectionGeneration = 0L
                var prevNetContextKey: String? = null
                runtime.uiState.collect { ui ->
                    val netContextKey = "${ui.isStreamingToNinebot}|${ui.bleState.isConnected}|${ui.activeStreamTargetIP ?: ui.manualTargetIp}"
                    if (netContextKey != prevNetContextKey) {
                        prevNetContextKey = netContextKey
                        refreshMapNetworkConnectivity()
                    }
                    val curBmsConnected = ui.bmsState.isConnected
                    val curBmsDeviceId = if (curBmsConnected) runtime.connectedBmsDeviceId else null
                    if (curBmsConnected && (!prevBmsConnected || curBmsDeviceId != prevBmsDeviceId)) {
                        bmsConnectionGeneration += 1L
                    }
                    prevBmsConnected = curBmsConnected
                    prevBmsDeviceId = curBmsDeviceId
                    CustomRideSessionHub.shared.updateBMSTelemetry(
                        telemetry = ui.bmsTelemetry,
                        connected = curBmsConnected,
                        atTimestampSec = System.currentTimeMillis() / 1000.0,
                        monotonicUptimeSec = ui.bmsTelemetry.lastUpdatedUptimeSec ?: nowUptimeSec(),
                        deviceId = curBmsDeviceId,
                        connectionGeneration = if (bmsConnectionGeneration > 0L) bmsConnectionGeneration else null
                    )
                    syncBatteryProfileTarget(
                        onlineBmsDeviceId = runtime.connectedBmsDeviceId,
                        onlineVehicleBleDeviceId = runtime.connectedVehicleBleDeviceId,
                        preferredBmsDeviceId = ui.bmsConfig.preferredDeviceID
                    )
                    if (wasStreaming && !ui.isStreamingToNinebot && !ui.isDemoMode) {
                        if (CustomRideSessionHub.shared.shouldArchiveOnStopStreaming) {
                            archiveCurrentRideNow(reason = "stop_streaming")
                        }
                    }
                    wasStreaming = ui.isStreamingToNinebot
                    evaluatePowerOffAutoStop(
                        runtime = runtime,
                        isStreaming = ui.isStreamingToNinebot,
                        bleConnected = ui.bleState.isConnected,
                        vehicleMainPowerOn = ui.bleTelemetry.effectiveVehiclePoweredOn,
                        externalControllerConnected = ui.controllerState.isConnected,
                        bmsConnected = ui.bmsState.isConnected,
                        hasValidVehicleSpeed = ui.bleState.isConnected && ui.bleTelemetry.speedKmh != null,
                        isSimulated = ui.isDemoMode
                    )
                }
            }

            // 1 Hz watchdog to complete the 5-second debounce even when no new BLE events arrive after disconnect.
            powerOffWatchdogJob = storeScope.launch {
                while (isActive) {
                    delay(1000L)
                    if (!CustomRideSessionHub.shared.isPowerOffCountdownActive) continue
                    val ui = runtime.uiState.value
                    evaluatePowerOffAutoStop(
                        runtime = runtime,
                        isStreaming = ui.isStreamingToNinebot,
                        bleConnected = ui.bleState.isConnected,
                        vehicleMainPowerOn = ui.bleTelemetry.effectiveVehiclePoweredOn,
                        externalControllerConnected = ui.controllerState.isConnected,
                        bmsConnected = ui.bmsState.isConnected,
                        hasValidVehicleSpeed = ui.bleState.isConnected && ui.bleTelemetry.speedKmh != null,
                        isSimulated = ui.isDemoMode
                    )
                }
            }
        }
    }

    private fun evaluatePowerOffAutoStop(
        runtime: DashboardRuntime,
        isStreaming: Boolean,
        bleConnected: Boolean,
        vehicleMainPowerOn: Boolean?,
        externalControllerConnected: Boolean = false,
        bmsConnected: Boolean = false,
        hasValidVehicleSpeed: Boolean = false,
        isSimulated: Boolean
    ) {
        val now = System.currentTimeMillis() / 1000.0
        val action = CustomRideSessionHub.shared.evaluatePowerOffAutoStop(
            isStreaming = isStreaming,
            bleConnected = bleConnected,
            vehicleMainPowerOn = vehicleMainPowerOn,
            externalControllerConnected = externalControllerConnected,
            bmsConnected = bmsConnected,
            hasValidVehicleSpeed = hasValidVehicleSpeed,
            isSimulated = isSimulated,
            atTimestampSec = now
        ) ?: return

        if (action.shouldStopStreaming && runtime.uiState.value.isStreamingToNinebot) {
            runtime.stopNinebotStreaming(
                sendBleStop = true,
                recordManualStop = false,
                fromDashboardExit = false
            )
            runtime.appendLog(
                "检测到${action.reason.displayText}已持续 5 秒，已自动停止投屏并归档本趟骑行",
                "CUSTOM"
            )
        } else if (action.archivedTrip != null) {
            runtime.appendLog(
                "检测到${action.reason.displayText}已持续 5 秒，已自动归档本趟骑行",
                "CUSTOM"
            )
        }
        runtime.refreshBackgroundRidePolicy()

        val frozenPacket = action.frozenPacket
        val recorded = action.recordedTrip
        val archived = action.archivedTrip
        if (frozenPacket != null) {
            _uiState.update { it.copy(lastAutoArchivedTrip = frozenPacket.summary) }
            tripDraftCoordinator.archiveFrozenPacketAsync(frozenPacket)
        } else if (recorded != null) {
            _uiState.update { it.copy(lastAutoArchivedTrip = recorded.summary) }
            persistRecordedTripAsync(recorded)
        } else if (archived != null) {
            _uiState.update { it.copy(lastAutoArchivedTrip = archived) }
            persistRecordedTripAsync(RecordedTrip(summary = archived, trackPoints = emptyList()))
        } else {
            // F05: Confirmed power-off / BLE disconnect without an archived trip still attempts parking capture
            // using real fresh GPS coordinates & accuracy.
            recordParkingFromConfirmedPowerOffAsync(runtime, action.reason)
        }
    }

    /** F05: Reloads persisted parking locations and storage health state on IO. */
    fun reloadParkingLocations() {
        storeScope.launch(Dispatchers.IO) {
            val records = parkingLocationStore.allRecords()
            val state = parkingLocationStore.storageState
            _parkingLocations.value = records
            _parkingStorageState.value = state
        }
    }

    /**
     * F05: Auto-records parking location from an archived trip on IO (real horizontalAccuracyMeters only).
     * Uses persisted FROZEN real Vehicle BLE identity from `trip.summary.vehicleKey` (populated at ride
     * session start and preserved across drafts, pending retries, and process restarts — NEVER falls back
     * to vehicleName or whichever vehicle is currently connected at delayed retry time), and rejects
     * unconfirmed `ble_disconnected` triggers.
     */
    fun recordParkingFromArchivedTripAsync(trip: RecordedTrip) {
        storeScope.launch(Dispatchers.IO) {
            val meta = rideSidecarStore.metadata(trip.id)
            val resolvedKey = com.zyfzsi.ninebotdash.core.custom.ParkingLocationCaptureEngine
                .normalizeVehicleKey(trip.summary.vehicleKey)
            val resolvedName = meta.vehicleSnapshotName?.takeIf { it.isNotBlank() }
            val trigger = when (trip.summary.archiveReason) {
                "vehicle_powered_off" -> com.zyfzsi.ninebotdash.core.custom.ParkingCaptureTrigger.IGNITION_POWER_OFF
                "ble_disconnected" -> com.zyfzsi.ninebotdash.core.custom.ParkingCaptureTrigger.TEMPORARY_DISCONNECT
                else -> com.zyfzsi.ninebotdash.core.custom.ParkingCaptureTrigger.RIDE_ARCHIVED
            }
            val candidate = parkingCaptureCandidateFromRecordedTrip(
                trip = trip,
                vehicleKey = resolvedKey,
                vehicleName = resolvedName
            ) ?: return@launch
            runCatching {
                parkingLocationStore.recordFromCandidate(trigger = trigger, candidate = candidate)
            }
            _parkingLocations.value = parkingLocationStore.allRecords()
            _parkingStorageState.value = parkingLocationStore.storageState
        }
    }

    private fun recordParkingFromConfirmedPowerOffAsync(
        runtime: DashboardRuntime,
        reason: PowerOffAutoStopReason
    ) {
        // Group 6: Unconfirmed BLE_DISCONNECTED MUST NEVER overwrite real parking location!
        val trigger = when (reason) {
            PowerOffAutoStopReason.VEHICLE_POWERED_OFF ->
                com.zyfzsi.ninebotdash.core.custom.ParkingCaptureTrigger.IGNITION_POWER_OFF
            PowerOffAutoStopReason.BLE_DISCONNECTED ->
                com.zyfzsi.ninebotdash.core.custom.ParkingCaptureTrigger.TEMPORARY_DISCONNECT
        }
        val fresh = runtime.currentFreshLocationForParking(maxAgeSec = 60.0) ?: return
        val (rawVehicleId, vehicleName) = runtime.currentVehicleParkingIdentity()
        val vehicleId = com.zyfzsi.ninebotdash.core.custom.ParkingLocationCaptureEngine.normalizeVehicleKey(rawVehicleId)
        val nowSec = System.currentTimeMillis() / 1000.0
        val activeMeta = CustomRideSessionHub.shared.captureActiveDraftSnapshot()
        val candidate = com.zyfzsi.ninebotdash.core.custom.ParkingCaptureCandidate(
            vehicleKey = vehicleId,
            vehicleName = vehicleName,
            latitude = fresh.latitude,
            longitude = fresh.longitude,
            horizontalAccuracyMeters = fresh.horizontalAccuracyMeters,
            capturedAt = nowSec,
            fixTimestamp = fresh.fixTimestampSec,
            tripDistanceMeters = (activeMeta?.distanceKm ?: 0.0) * 1000.0,
            tripDurationSec = activeMeta?.accumulatedActiveDurationSec ?: 0.0,
            speedKmh = fresh.speedKmh
        )
        storeScope.launch(Dispatchers.IO) {
            runCatching {
                parkingLocationStore.recordFromCandidate(trigger = trigger, candidate = candidate)
            }
            _parkingLocations.value = parkingLocationStore.allRecords()
            _parkingStorageState.value = parkingLocationStore.storageState
        }
    }

    /** F05: Manually records or overrides the current vehicle's parking location. */
    fun recordManualParkingLocation(
        note: String? = null,
        floorHint: String? = null,
        onComplete: ((Result<com.zyfzsi.ninebotdash.core.custom.ParkingLocationRecord>) -> Unit)? = null
    ) {
        val rt = boundRuntimeRef?.get()
        val fresh = rt?.currentFreshLocationForParking(maxAgeSec = 60.0)
        if (fresh == null) {
            val err = IllegalStateException("当前无有效 GPS 定位或精度不可用，无法手动记录停车位")
            onComplete?.let { cb -> postToMain { cb(Result.failure(err)) } }
            return
        }
        val (rawVehicleId, vehicleName) = rt.currentVehicleParkingIdentity()
        val vehicleId = com.zyfzsi.ninebotdash.core.custom.ParkingLocationCaptureEngine.normalizeVehicleKey(rawVehicleId)
        val nowSec = System.currentTimeMillis() / 1000.0
        val mergedNote = listOfNotNull(
            floorHint?.trim()?.takeIf { it.isNotEmpty() }?.let { "[$it]" },
            note?.trim()?.takeIf { it.isNotEmpty() }
        ).joinToString(" ").takeIf { it.isNotEmpty() }
        storeScope.launch(Dispatchers.IO) {
            val res = runCatching {
                parkingLocationStore.saveManualOverride(
                    vehicleKey = vehicleId,
                    vehicleName = vehicleName,
                    latitudeWGS84 = fresh.latitude,
                    longitudeWGS84 = fresh.longitude,
                    horizontalAccuracyMeters = fresh.horizontalAccuracyMeters,
                    parkedAt = nowSec,
                    note = mergedNote
                )
            }
            _parkingLocations.value = parkingLocationStore.allRecords()
            _parkingStorageState.value = parkingLocationStore.storageState
            onComplete?.let { cb -> postToMain { cb(res) } }
        }
    }

    /** F05: Deletes a saved parking record by vehicleId. */
    fun deleteParkingLocation(
        vehicleId: String,
        onComplete: ((Result<Unit>) -> Unit)? = null
    ) {
        storeScope.launch(Dispatchers.IO) {
            val res = runCatching {
                parkingLocationStore.deleteRecord(vehicleId)
                Unit
            }
            _parkingLocations.value = parkingLocationStore.allRecords()
            _parkingStorageState.value = parkingLocationStore.storageState
            onComplete?.let { cb -> postToMain { cb(res) } }
        }
    }

    /** F05: Returns current fresh WGS-84 coordinate for finder distance/bearing calculation. */
    fun currentFreshLocationForParkingFinder(): Triple<Double, Double, Double>? =
        boundRuntimeRef?.get()?.currentFreshLocationForParking(maxAgeSec = 60.0)?.let {
            Triple(it.latitude, it.longitude, it.horizontalAccuracyMeters)
        }

    /** Non-blocking lifecycle hook: flushes active ride draft on background/pause. */
    fun flushActiveTripDraftAsync() {
        tripDraftCoordinator.flushActiveDraftAsync()
    }

    /**
     * Best-effort bounded-timeout lifecycle flush for Foreground Service teardown
     * (`onTaskRemoved` / `onDestroy`). Deduplicates rapid repeated triggers and
     * bounds main-thread wait so service teardown never ANRs.
     */
    fun flushActiveTripDraftForLifecycleExit(
        timeoutMs: Long = TripDraftCoordinator.DEFAULT_LIFECYCLE_FLUSH_TIMEOUT_MS
    ): LifecycleFlushResult = tripDraftCoordinator.flushActiveDraftBestEffort(timeoutMs = timeoutMs)

    /** Reloads all persisted trips from `filesDir/CustomTrips/` on an IO thread. */
    fun reloadRecordedTrips() {
        storeScope.launch(Dispatchers.IO) {
            val loaded = runCatching { tripRecorderStore.loadAll() }.getOrDefault(emptyList())
            applyReloadedTrips(loaded)
        }
    }

    /** Manually archives the active ride session (if >= 0.10 km) via [tripDraftCoordinator]. */
    fun archiveCurrentRideNow(reason: String = "manual"): FrozenTripArchivePacket? {
        val packet = CustomRideSessionHub.shared.freezeAndDetachActiveSessionForArchive(reason = reason)
        boundRuntimeRef?.get()?.refreshBackgroundRidePolicy()
        if (packet == null) return null
        _uiState.update { it.copy(lastAutoArchivedTrip = packet.summary) }
        tripDraftCoordinator.archiveFrozenPacketAsync(packet)
        return packet
    }

    /** Deletes a persisted trip by id through unified Tombstone-first coordinator transaction. */
    fun deleteRecordedTrip(tripId: String) {
        tripDraftCoordinator.deleteFormalTripAsync(tripId) { result ->
            reloadRecordedTrips()
            result.onSuccess { outcome ->
                val auxErr = outcome.auxiliaryCleanupError
                if (auxErr != null) {
                    val banner = if (outcome.tombstonePersisted) {
                        "行程已从列表删除，但残余草稿/重试文件清理失败（已标记防恢复，重启或权限恢复后将自动清理）：${TripDraftCoordinator.deletionErrorDetail(auxErr)}"
                    } else {
                        "行程已从列表删除，但残余草稿/重试文件清理失败且删除标记未能写入，请清理空间或检查权限后重试：${TripDraftCoordinator.deletionErrorDetail(auxErr)}"
                    }
                    _uiState.update { it.copy(tripPersistenceErrorMessage = banner) }
                }
            }.onFailure { err ->
                val pErr = TripPersistenceError.classify(err)
                _uiState.update {
                    it.copy(tripPersistenceErrorMessage = "删除行程失败：${TripDraftCoordinator.deletionErrorDetail(pErr)}")
                }
            }
        }
    }

    fun recoverTripDraft(sessionId: String) {
        tripDraftCoordinator.recoverDraftAsync(sessionId) {
            reloadRecordedTrips()
        }
    }

    fun discardTripDraft(sessionId: String, forceDiscardWholeTrip: Boolean = false) {
        CustomRideSessionHub.shared.batterySnapshotCoordinator.discardSession(sessionId)
        tripDraftCoordinator.discardDraftAsync(sessionId, forceDiscardWholeTrip = forceDiscardWholeTrip) { res ->
            res.onFailure { err ->
                val pErr = TripPersistenceError.classify(err)
                _uiState.update {
                    it.copy(tripPersistenceErrorMessage = "放弃行程失败：${TripDraftCoordinator.deletionErrorDetail(pErr)}")
                }
            }
            reloadRecordedTrips()
        }
    }

    /**
     * F04: Creates a live manual marker bound to the active `rideSessionId` (never pre-bound to `tripId`).
     * Captures current telemetry/GPS snapshot when available.
     */
    fun addLiveManualMarker(
        kind: com.zyfzsi.ninebotdash.core.custom.TripManualMarkerKind,
        note: String? = null,
        snapshot: TelemetrySnapshot? = null,
        completion: ((Result<com.zyfzsi.ninebotdash.core.custom.TripManualMarker>) -> Unit)? = null
    ) {
        val sessionId = CustomRideSessionHub.shared.currentSessionId
        if (sessionId.isNullOrBlank()) {
            val err = TripManualMarkerStore.MarkerStoreError.InvalidArgument("当前未在记录骑行行程，无法实时打点")
            completion?.let { cb -> postToMain { cb(Result.failure(err)) } }
            return
        }
        val rt = boundRuntimeRef?.get()
        val snap = snapshot ?: rt?.currentTelemetrySnapshot()
        val overlay = CustomRideSessionHub.shared.currentOverlaySnapshot(atMonotonicUptimeSec = nowUptimeSec())
        val bms = if (overlay.bmsIsFresh && overlay.bmsConnected) overlay.bmsTelemetry else null
        val coord = rt?.currentValidWgs84Coordinate()
        val lat = coord?.first
        val lon = coord?.second
        val alt = snap?.altitudeMeters?.takeIf { it.isFinite() && snap.hasGPSFix }
        val speedKmh = snap?.speedKmh?.takeIf { it.isFinite() && it >= 0.0 }
        val voltageV = bms?.packVoltageVolts?.takeIf { it.isFinite() && it > 10.0 }
            ?: snap?.vehicleBatteryVoltage?.takeIf { it.isFinite() && it > 10.0 }
        val currentA = bms?.currentAmps?.takeIf { it.isFinite() }
        val powerW = bms?.dischargePowerWatts?.takeIf { it.isFinite() }
            ?: if (voltageV != null && currentA != null) {
                voltageV * currentA
            } else {
                snap?.vehiclePowerWatts?.takeIf { it.isFinite() }
            }
        val socPct = bms?.socPercent ?: snap?.vehicleBatteryPercent

        manualMarkerStore.addLiveMarkerAsync(
            rideSessionId = sessionId,
            kind = kind,
            note = note,
            latitude = lat,
            longitude = lon,
            speedKmh = speedKmh,
            powerWatts = powerW,
            socPercent = socPct,
            voltageV = voltageV,
            currentA = currentA,
            altitudeMeters = alt
        ) { result ->
            completion?.let { cb -> postToMain { cb(result) } }
        }
    }

    fun retryFailedTrip(sessionId: String) {
        tripDraftCoordinator.retryFailedTripAsync(sessionId) {
            reloadRecordedTrips()
        }
    }

    fun dismissTripPersistenceError() {
        tripDraftCoordinator.dismissErrorBanner()
    }

    /** Updates a recorded trip's user note and triggers Plan B folder sync automatically. */
    fun updateRecordedTripNote(
        tripId: String,
        note: String?,
        onComplete: ((Result<RecordedTrip?>) -> Unit)? = null
    ) {
        storeScope.launch(Dispatchers.IO) {
            val result = runCatching { tripRecorderStore.updateNote(tripId, note) }
            if (result.isSuccess) {
                reloadRecordedTrips()
            }
            if (onComplete != null) {
                postToMain { onComplete(result) }
            }
        }
    }

    /** F06: Reloads local-only privacy zones and storage health state on IO. */
    fun reloadPrivacyZones() {
        storeScope.launch(Dispatchers.IO) {
            privacyZoneStore.reload()
            _privacyZones.value = privacyZoneStore.allZones()
            _privacyStorageState.value = privacyZoneStore.storageState
        }
    }

    /** F06: Builds a fail-closed [PrivacyMaskingPolicy] reflecting current privacy zones & storage health. */
    fun currentPrivacyPolicy(
        maskStartEndRegion: Boolean = true,
        startEndRadiusMeters: Double = com.zyfzsi.ninebotdash.core.custom.PrivacyZone.DEFAULT_RADIUS_METERS
    ): com.zyfzsi.ninebotdash.core.custom.PrivacyMaskingPolicy {
        return privacyZoneStore.makePolicy(
            maskStartEndRegion = maskStartEndRegion,
            startEndRadiusMeters = startEndRadiusMeters
        )
    }

    /** F06: Creates or updates a local privacy zone on IO. */
    fun upsertPrivacyZone(
        zone: com.zyfzsi.ninebotdash.core.custom.PrivacyZone,
        onComplete: ((Result<com.zyfzsi.ninebotdash.core.custom.PrivacyZone>) -> Unit)? = null
    ) {
        storeScope.launch(Dispatchers.IO) {
            val res = runCatching { privacyZoneStore.upsertZone(zone) }
            _privacyZones.value = privacyZoneStore.allZones()
            _privacyStorageState.value = privacyZoneStore.storageState
            onComplete?.let { cb -> postToMain { cb(res) } }
        }
    }

    /** F06: Toggles enabled state of a local privacy zone on IO. */
    fun setPrivacyZoneEnabled(
        zoneId: String,
        enabled: Boolean,
        onComplete: ((Result<com.zyfzsi.ninebotdash.core.custom.PrivacyZone?>) -> Unit)? = null
    ) {
        storeScope.launch(Dispatchers.IO) {
            val res = runCatching { privacyZoneStore.setZoneEnabled(zoneId, enabled) }
            _privacyZones.value = privacyZoneStore.allZones()
            _privacyStorageState.value = privacyZoneStore.storageState
            onComplete?.let { cb -> postToMain { cb(res) } }
        }
    }

    /** F06: Deletes a local privacy zone on IO. */
    fun deletePrivacyZone(
        zoneId: String,
        onComplete: ((Result<Boolean>) -> Unit)? = null
    ) {
        storeScope.launch(Dispatchers.IO) {
            val res = runCatching { privacyZoneStore.deleteZone(zoneId) }
            _privacyZones.value = privacyZoneStore.allZones()
            _privacyStorageState.value = privacyZoneStore.storageState
            onComplete?.let { cb -> postToMain { cb(res) } }
        }
    }

    /** F06: Fail-closed privacy-masked GPX / CSV export to `cacheDir/exports/` for FileProvider sharing. */
    fun exportMaskedTripFile(
        trip: RecordedTrip,
        isGpx: Boolean,
        maskStartEndRegion: Boolean = true
    ): Result<File> {
        val exportDir = File(appContext.cacheDir, "exports")
        val policy = currentPrivacyPolicy(maskStartEndRegion = maskStartEndRegion)
        return if (isGpx) {
            tripRecorderStore.exportMaskedGPXFile(trip, policy, exportDir)
        } else {
            tripRecorderStore.exportMaskedCSVFile(trip, policy, exportDir)
        }
    }

    /** Exports a trip to `cacheDir/exports/` (covered by `file_paths.xml`) for FileProvider sharing. */
    fun exportTripFile(trip: RecordedTrip, isGpx: Boolean): File {
        val exportDir = File(appContext.cacheDir, "exports")
        return if (isGpx) {
            tripRecorderStore.exportGPXFile(trip, exportDir)
        } else {
            tripRecorderStore.exportCSVFile(trip, exportDir)
        }
    }

    /** Exports a single trip as lossless cross-platform JSON (`cacheDir/exports/`). */
    fun exportSingleTripJsonFile(trip: RecordedTrip): File {
        val exportDir = File(appContext.cacheDir, "exports")
        return TripArchiveTransfer.exportSingleTripFile(trip, exportDir)
    }

    /** Exports all recorded trips + tombstones + sidecars + manual markers as `.ndtrips.json` backup bundle (`cacheDir/exports/`). */
    fun exportBackupBundleFile(): File {
        val exportDir = File(appContext.cacheDir, "exports")
        return TripArchiveTransfer.exportBackupBundleFile(
            store = tripRecorderStore,
            exportDir = exportDir,
            sidecarStore = rideSidecarStore,
            manualMarkerStore = manualMarkerStore,
            vehicleProfiles = vehicleProfileRegistryStore.allProfiles(),
            bundleVersion = ExtendedTripBackupBundle.MAX_SUPPORTED_BUNDLE_VERSION
        )
    }

    /** F07: Read-only backup inspection from a SAF content [Uri] (JSON / `.ndtrips.json` / GPX / CSV). */
    fun inspectBackupFromUri(
        uri: Uri,
        onComplete: (BackupRestorePreviewReport) -> Unit
    ) {
        storeScope.launch(Dispatchers.IO) {
            val report = try {
                val fileName = resolveContentDisplayName(uri)
                val bytes = appContext.contentResolver.openInputStream(uri)?.use { it.readBytes() }
                if (bytes == null) {
                    BackupRestorePreviewEngine.inspectBackup(
                        data = ByteArray(0),
                        fileName = fileName,
                        store = tripRecorderStore,
                        sidecarStore = rideSidecarStore,
                        manualMarkerStore = manualMarkerStore,
                        outboxStore = tripCloudFolderManager.syncOutboxStore,
                        activeSyncScopeId = tripCloudFolderManager.bindingState.currentScopeId()
                    )
                } else {
                    BackupRestorePreviewEngine.inspectBackup(
                        data = bytes,
                        fileName = fileName,
                        store = tripRecorderStore,
                        sidecarStore = rideSidecarStore,
                        manualMarkerStore = manualMarkerStore,
                        outboxStore = tripCloudFolderManager.syncOutboxStore,
                        activeSyncScopeId = tripCloudFolderManager.bindingState.currentScopeId()
                    )
                }
            } catch (ce: CancellationException) {
                throw ce
            } catch (t: Throwable) {
                BackupRestorePreviewEngine.inspectBackup(
                    data = ByteArray(0),
                    fileName = null,
                    store = tripRecorderStore,
                    sidecarStore = rideSidecarStore,
                    manualMarkerStore = manualMarkerStore
                )
            }
            postToMain { onComplete(report) }
        }
    }

    /** F07: Executes transactional restore for a previously inspected [BackupRestorePreviewReport]. */
    fun executeBackupRestore(
        preview: BackupRestorePreviewReport,
        plan: BackupRestorePlan = BackupRestorePlan.DEFAULT_SAFE,
        onProgress: ((BackupRestoreProgress) -> Unit)? = null,
        onComplete: (BackupRestoreExecutionReport) -> Unit
    ) {
        storeScope.launch(Dispatchers.IO) {
            val report = BackupRestorePreviewEngine.executeRestore(
                preview = preview,
                plan = plan,
                store = tripRecorderStore,
                sidecarStore = rideSidecarStore,
                manualMarkerStore = manualMarkerStore,
                vehicleProfileStore = vehicleProfileRegistryStore,
                outboxStore = tripCloudFolderManager.syncOutboxStore,
                activeSyncScopeId = tripCloudFolderManager.bindingState.currentScopeId(),
                onProgress = onProgress?.let { cb ->
                    { progress -> postToMain { cb(progress) } }
                }
            )
            if (report.committed) {
                reloadRecordedTrips()
                bumpMetadataRevision()
            }
            postToMain { onComplete(report) }
        }
    }

    /** Imports single JSON / `.ndtrips.json` backup bundle / GPX 1.1 from a SAF content [Uri]. */
    fun importTripsFromUri(
        uri: Uri,
        allowOverwrite: Boolean = false,
        onComplete: (TripImportReport) -> Unit
    ) {
        storeScope.launch(Dispatchers.IO) {
            val report = try {
                val fileName = resolveContentDisplayName(uri)
                val bytes = appContext.contentResolver.openInputStream(uri)?.use { it.readBytes() }
                if (bytes == null) {
                    postToMain {
                        onComplete(
                            TripImportReport(
                                detectedFormat = "unknown",
                                failedCount = 1,
                                errors = listOf("无法读取所选文件内容")
                            )
                        )
                    }
                    return@launch
                }
                TripArchiveTransfer.importData(
                    data = bytes,
                    fileName = fileName,
                    store = tripRecorderStore,
                    allowOverwrite = allowOverwrite,
                    bindingState = tripCloudFolderManager.bindingState,
                    outboxStore = tripCloudFolderManager.syncOutboxStore
                )
            } catch (ce: CancellationException) {
                throw ce
            } catch (t: Throwable) {
                TripImportReport(
                    detectedFormat = "unknown",
                    failedCount = 1,
                    errors = listOf("导入失败：${t.message ?: t.javaClass.simpleName}")
                )
            }
            if (report.importedCount > 0 || report.updatedCount > 0) {
                reloadRecordedTrips()
            }
            postToMain { onComplete(report) }
        }
    }

    private fun resolveContentDisplayName(uri: Uri): String? {
        runCatching {
            appContext.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { c ->
                if (c.moveToFirst()) {
                    val idx = c.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                    if (idx >= 0) return c.getString(idx)
                }
            }
        }
        return uri.lastPathSegment
    }

    private fun persistRecordedTripAsync(trip: RecordedTrip) {
        storeScope.launch(Dispatchers.IO) {
            runCatching { tripRecorderStore.save(trip) }
            CustomRideSessionHub.shared.batterySnapshotCoordinator.consumeAndBindIfEligible(
                sessionId = trip.id,
                into = rideSidecarStore
            )
            bindFrozenOdometerSnapshotIfAbsent(trip.id)
            val loaded = runCatching { tripRecorderStore.loadAll() }.getOrDefault(emptyList())
            applyReloadedTrips(loaded)
        }
    }

    private val networkCallbackRegistered = java.util.concurrent.atomic.AtomicBoolean(false)

    private fun ensureNetworkPathCallbackRegistered() {
        if (!networkCallbackRegistered.compareAndSet(false, true)) return
        val cm = appContext.getSystemService(Context.CONNECTIVITY_SERVICE) as? android.net.ConnectivityManager ?: return
        runCatching {
            cm.registerDefaultNetworkCallback(object : android.net.ConnectivityManager.NetworkCallback() {
                override fun onAvailable(network: android.net.Network) {
                    refreshMapNetworkConnectivity()
                }

                override fun onLost(network: android.net.Network) {
                    refreshMapNetworkConnectivity()
                }

                override fun onCapabilitiesChanged(
                    network: android.net.Network,
                    networkCapabilities: android.net.NetworkCapabilities
                ) {
                    refreshMapNetworkConnectivity()
                }

                override fun onLinkPropertiesChanged(
                    network: android.net.Network,
                    linkProperties: android.net.LinkProperties
                ) {
                    refreshMapNetworkConnectivity()
                }
            })
        }
    }

    fun bind(tileManager: AndroidDarkMapTileManager) {
        boundTileManagerRef = WeakReference(tileManager)
        tileManager.pathGenerationProvider = {
            mapNetworkReceiptTracker.currentPathGeneration()
        }
        tileManager.onFetchReceipt = { receipt ->
            handleTileFetchReceipt(receipt)
        }
        ensureNetworkPathCallbackRegistered()
        refreshMapNetworkConnectivity()
        applyTileManagerBinding()
        reloadOfflineMapPacks()
    }

    fun ensurePreinstalledThemes(hotThemeStore: com.zyfzsi.ninebotdash.renderer.hottheme.AndroidHotThemeStore) {
        CustomPreinstalledThemeInstaller.installBundledIfNeeded(
            context = appContext,
            store = hotThemeStore,
            prefs = prefs
        )
    }

    private fun applyTileManagerBinding() {
        val manager = boundTileManagerRef?.get() ?: return
        when (liveMapProvider) {
            MapTileProviderMode.AMAP_STATIC -> {
                manager.updateProviderConfig(
                    allowKeylessCustomTile = false,
                    forbidNetworkFallback = false,
                    customFetcher = null
                )
            }
            MapTileProviderMode.AMAP_HD -> {
                manager.updateProviderConfig(
                    allowKeylessCustomTile = true,
                    forbidNetworkFallback = false,
                    customFetcher = { cell, sizePx, styleMode ->
                        val res = amapHDFetcher.fetchHDTileWithReceipt(cell, sizePx, styleMode)
                        AndroidDarkMapTileManager.CustomFetchResult(
                            payload = res.bitmap,
                            performedRealNetworkRequest = res.performedRealNetworkRequest,
                            errorCategory = res.errorCategory,
                            networkAttribution = res.networkAttribution
                        )
                    }
                )
            }
            MapTileProviderMode.LOCAL_MBTILES -> {
                val activePack = localMBTilesStore.activePack()
                manager.updateProviderConfig(
                    allowKeylessCustomTile = true,
                    forbidNetworkFallback = true,
                    customFetcher = { cell, sizePx, styleMode ->
                        if (activePack == null) {
                            AndroidDarkMapTileManager.CustomFetchResult(
                                payload = null,
                                performedRealNetworkRequest = false,
                                missingReason = "未选择本地 MBTiles 离线地图包（已禁止静默联网）",
                                errorCategory = "no_active_pack"
                            )
                        } else {
                            // 1. Capture cache epoch BEFORE lookup/read so a mid-flight CRS/pack switch rejects stale write-back!
                            val epochBeforeFetch = offlineCorridorWarmupEngine.currentCacheEpoch()
                            // 2. Check warmed LRU/TTL cache first (0ms hit; key includes coordinateSystem!)
                            val cached = offlineCorridorWarmupEngine.lookupCachedTile(
                                packId = activePack.id,
                                coordinateSystem = activePack.coordinateSystem,
                                cell = cell,
                                sizePx = sizePx,
                                styleMode = styleMode
                            )
                            if (cached != null) {
                                AndroidDarkMapTileManager.CustomFetchResult(
                                    payload = cached.payload,
                                    performedRealNetworkRequest = false,
                                    partialMissingSubTiles = cached.partialMissingSubTiles
                                )
                            } else {
                                // 3. Real-time local SQLite render (preempts background corridor warmup)
                                offlineCorridorWarmupEngine.beginRealtimeFetch()
                                try {
                                    when (val r = localMBTilesStore.renderTileForCell(activePack, cell, sizePx, styleMode)) {
                                        is LocalMBTilesRenderResult.Hit -> {
                                            offlineCorridorWarmupEngine.storeRealtimeTile(
                                                packId = activePack.id,
                                                coordinateSystem = activePack.coordinateSystem,
                                                cell = cell,
                                                sizePx = sizePx,
                                                styleMode = styleMode,
                                                hit = r,
                                                expectedCacheEpoch = epochBeforeFetch
                                            )
                                            AndroidDarkMapTileManager.CustomFetchResult(
                                                payload = r.payload,
                                                performedRealNetworkRequest = false,
                                                partialMissingSubTiles = r.partialMissingSubTiles
                                            )
                                        }
                                        is LocalMBTilesRenderResult.Missing -> {
                                            AndroidDarkMapTileManager.CustomFetchResult(
                                                payload = null,
                                                performedRealNetworkRequest = false,
                                                missingReason = r.reason,
                                                errorCategory = "offline_missing"
                                            )
                                        }
                                    }
                                } finally {
                                    offlineCorridorWarmupEngine.endRealtimeFetch()
                                }
                            }
                        }
                    }
                )
            }
        }
    }

    private fun handleTileFetchReceipt(receipt: AndroidDarkMapTileManager.TileFetchReceipt) {
        if (receipt.performedRealNetworkRequest) {
            // Strictly use the pathGeneration captured at REQUEST INITIATION time AND the actual OS Network attribution
            // (so cellular fallback while on unverified Wi-Fi NEVER falsely verifies Wi-Fi!).
            val updated = mapNetworkReceiptTracker.recordRealNetworkReceipt(
                succeeded = receipt.hit,
                uptimeSec = receipt.uptimeSec,
                forPathGeneration = receipt.requestPathGeneration,
                errorCategory = receipt.errorCategory,
                actualNetworkAttribution = receipt.networkAttribution
            )
            _mapNetworkConnectivityState.value = updated
        }
        // Strictly update realtime missing banner ONLY from realtime (non-prefetch) receipts!
        if (receipt.isRealtime) {
            if (liveMapProvider == MapTileProviderMode.LOCAL_MBTILES) {
                _realtimeOfflineTileMissingReason.value = when {
                    !receipt.hit -> receipt.missingReason ?: "本地离线包缺少当前区域瓦片"
                    receipt.partialMissingSubTiles > 0 -> "当前区域存在 ${receipt.partialMissingSubTiles} 块边缘离线瓦片缺失"
                    else -> null
                }
            } else {
                _realtimeOfflineTileMissingReason.value = null
            }
        }
    }

    // --- F08: Offline MBTiles Pack Management & Navigation Lifecycle ---

    fun reloadOfflineMapPacks() {
        storeScope.launch(Dispatchers.IO) {
            localMBTilesStore.retryPendingCleanups()
            val state = localMBTilesStore.reloadFromDisk()
            _offlineMapStorageState.value = state
            _offlineMapPacks.value = localMBTilesStore.allPacks()
            _activeOfflineMapPack.value = localMBTilesStore.activePack()
            _offlineMapUsedBytes.value = localMBTilesStore.usedManagedBytes()
            _offlineMapPendingCleanups.value = localMBTilesStore.pendingCleanupCount()
            if (liveMapProvider == MapTileProviderMode.LOCAL_MBTILES) {
                applyTileManagerBinding()
            }
        }
    }

    fun importOfflineMapPackFromUri(uri: android.net.Uri, fileName: String, expectedSizeBytes: Long?) {
        lastImportSourceUri = uri
        lastImportFileName = fileName
        lastImportExpectedBytes = expectedSizeBytes
        importCancelFlag.set(false)
        _offlineMapImportState.value = OfflineMapImportState.Importing(fileName, 0L, expectedSizeBytes)
        storeScope.launch(Dispatchers.IO) {
            val result = runCatching {
                appContext.contentResolver.openInputStream(uri)
                    ?: throw com.zyfzsi.ninebotdash.core.custom.LocalMBTilesError.SourceFileNotFound
            }.fold(
                onSuccess = { stream ->
                    stream.use { inp ->
                        localMBTilesStore.importPack(
                            inputStream = inp,
                            originalFileName = fileName,
                            expectedSizeBytes = expectedSizeBytes,
                            isCancelled = { importCancelFlag.get() },
                            onProgress = { copied, total ->
                                _offlineMapImportState.value = OfflineMapImportState.Importing(fileName, copied, total)
                            }
                        )
                    }
                },
                onFailure = { Result.failure(it) }
            )
            _offlineMapStorageState.value = localMBTilesStore.storageState
            _offlineMapPacks.value = localMBTilesStore.allPacks()
            _activeOfflineMapPack.value = localMBTilesStore.activePack()
            _offlineMapUsedBytes.value = localMBTilesStore.usedManagedBytes()
            _offlineMapPendingCleanups.value = localMBTilesStore.pendingCleanupCount()
            result.fold(
                onSuccess = { pack ->
                    _offlineMapImportState.value = OfflineMapImportState.Succeeded(pack.displayName)
                    if (liveMapProvider == MapTileProviderMode.LOCAL_MBTILES) {
                        applyTileManagerBinding()
                        offlineCorridorWarmupEngine.onActivePackOrSettingsChanged(localMBTilesStore.activePack())
                    }
                },
                onFailure = { err ->
                    val canRetry = err !is com.zyfzsi.ninebotdash.core.custom.LocalMBTilesError.UnsupportedTileFormat &&
                        err !is com.zyfzsi.ninebotdash.core.custom.LocalMBTilesError.InvalidSQLiteContainer
                    _offlineMapImportState.value = OfflineMapImportState.Failed(
                        message = err.message ?: "导入失败",
                        canRetry = canRetry
                    )
                }
            )
        }
    }

    fun cancelOfflinePackImport() {
        importCancelFlag.set(true)
    }

    fun retryLastOfflinePackImport() {
        val uri = lastImportSourceUri ?: return
        val name = lastImportFileName ?: "map.mbtiles"
        importOfflineMapPackFromUri(uri, name, lastImportExpectedBytes)
    }

    fun selectActiveOfflineMapPack(packId: String, onError: ((String) -> Unit)? = null) {
        storeScope.launch(Dispatchers.IO) {
            val res = localMBTilesStore.selectActivePack(packId)
            _activeOfflineMapPack.value = localMBTilesStore.activePack()
            _offlineMapPacks.value = localMBTilesStore.allPacks()
            res.fold(
                onSuccess = { pack ->
                    _realtimeOfflineTileMissingReason.value = null
                    if (liveMapProvider == MapTileProviderMode.LOCAL_MBTILES) {
                        offlineCorridorWarmupEngine.invalidateCacheSynchronously()
                        applyTileManagerBinding()
                        offlineCorridorWarmupEngine.onActivePackOrSettingsChanged(pack)
                    }
                },
                onFailure = { err -> onError?.let { cb -> postToMain { cb(err.message ?: "切换失败") } } }
            )
        }
    }

    fun updateOfflineMapPackCrs(
        packId: String,
        crs: com.zyfzsi.ninebotdash.core.custom.MBTilesCoordinateSystem,
        onError: ((String) -> Unit)? = null
    ) {
        storeScope.launch(Dispatchers.IO) {
            val res = localMBTilesStore.updateCoordinateSystem(packId, crs)
            _activeOfflineMapPack.value = localMBTilesStore.activePack()
            _offlineMapPacks.value = localMBTilesStore.allPacks()
            res.fold(
                onSuccess = { updated ->
                    if (liveMapProvider == MapTileProviderMode.LOCAL_MBTILES && localMBTilesStore.activePack()?.id == updated.id) {
                        // Synchronously bump cache epoch & clear stale CRS tiles BEFORE rebinding tile manager!
                        offlineCorridorWarmupEngine.invalidateCacheSynchronously()
                        applyTileManagerBinding()
                        offlineCorridorWarmupEngine.onActivePackOrSettingsChanged(updated)
                    }
                },
                onFailure = { err -> onError?.let { cb -> postToMain { cb(err.message ?: "修改坐标系失败") } } }
            )
        }
    }

    fun deleteOfflineMapPack(packId: String, onResult: ((Result<Unit>) -> Unit)? = null) {
        storeScope.launch(Dispatchers.IO) {
            val res = localMBTilesStore.deletePack(packId)
            val nextActive = localMBTilesStore.activePack()
            _activeOfflineMapPack.value = nextActive
            _offlineMapPacks.value = localMBTilesStore.allPacks()
            _offlineMapUsedBytes.value = localMBTilesStore.usedManagedBytes()
            _offlineMapPendingCleanups.value = localMBTilesStore.pendingCleanupCount()
            offlineCorridorWarmupEngine.onPackDeleted(packId, nextActive)
            if (liveMapProvider == MapTileProviderMode.LOCAL_MBTILES) {
                applyTileManagerBinding()
            }
            onResult?.let { cb -> postToMain { cb(res) } }
        }
    }

    fun retryOfflineMapPendingCleanups() {
        storeScope.launch(Dispatchers.IO) {
            localMBTilesStore.retryPendingCleanups()
            _offlineMapUsedBytes.value = localMBTilesStore.usedManagedBytes()
            _offlineMapPendingCleanups.value = localMBTilesStore.pendingCleanupCount()
        }
    }

    fun cancelOfflineCorridorWarmup() {
        offlineCorridorWarmupEngine.cancelManualWarmup()
    }

    private fun extractRoutePolyline(
        route: com.zyfzsi.ninebotdash.core.navigation.NavigationRoute
    ): List<com.zyfzsi.ninebotdash.core.navigation.NavigationGeoPoint> {
        val pts = ArrayList<com.zyfzsi.ninebotdash.core.navigation.NavigationGeoPoint>()
        for (step in route.steps) {
            for (pt in step.polyline) {
                val last = pts.lastOrNull()
                if (last == null || kotlin.math.abs(last.latitude - pt.latitude) >= 1e-6 || kotlin.math.abs(last.longitude - pt.longitude) >= 1e-6) {
                    pts.add(pt)
                }
            }
        }
        return if (pts.size >= 2) pts else listOf(route.origin, route.destination)
    }

    fun onNavigationRouteStarted(
        route: com.zyfzsi.ninebotdash.core.navigation.NavigationRoute,
        currentGcj02: com.zyfzsi.ninebotdash.core.navigation.NavigationGeoPoint?,
        fullScreenCoverage: Boolean,
        isLightAppearance: Boolean
    ) {
        val style = if (fullScreenCoverage && isLightAppearance) {
            AndroidDarkMapTileManager.StyleMode.ORIGINAL_DAYLIGHT
        } else {
            AndroidDarkMapTileManager.StyleMode.DARK_COCKPIT
        }
        lastKnownNavRoute = route
        lastKnownNavFullScreen = fullScreenCoverage
        lastKnownNavStyle = style
        if (liveMapProvider == MapTileProviderMode.LOCAL_MBTILES) {
            offlineCorridorWarmupEngine.startNavigationWarmup(
                routeLabel = route.destinationName,
                polylineGcj02 = extractRoutePolyline(route),
                pack = localMBTilesStore.activePack(),
                currentPositionGcj02 = currentGcj02,
                styleMode = style,
                fullScreenCoverage = fullScreenCoverage
            )
        }
    }

    fun onNavigationRerouted(
        route: com.zyfzsi.ninebotdash.core.navigation.NavigationRoute,
        currentGcj02: com.zyfzsi.ninebotdash.core.navigation.NavigationGeoPoint?
    ) {
        lastKnownNavRoute = route
        if (liveMapProvider == MapTileProviderMode.LOCAL_MBTILES) {
            offlineCorridorWarmupEngine.updateReroute(
                routeLabel = route.destinationName,
                polylineGcj02 = extractRoutePolyline(route),
                currentPositionGcj02 = currentGcj02
            )
        }
    }

    /** Lock-free coalesced position submission from dashboard render frames (NEVER blocks rendering). */
    fun onRenderFrameNavigationPosition(
        gcj02: com.zyfzsi.ninebotdash.core.navigation.NavigationGeoPoint,
        styleMode: AndroidDarkMapTileManager.StyleMode,
        fullScreenCoverage: Boolean
    ) {
        lastKnownNavStyle = styleMode
        lastKnownNavFullScreen = fullScreenCoverage
        if (liveMapProvider == MapTileProviderMode.LOCAL_MBTILES) {
            offlineCorridorWarmupEngine.submitRenderPositionSample(gcj02, styleMode, fullScreenCoverage)
        }
    }

    fun onNavigationStopped() {
        lastKnownNavRoute = null
        _realtimeOfflineTileMissingReason.value = null
        offlineCorridorWarmupEngine.stopNavigation()
    }

    /** Pure local clock expiry re-evaluation (ZERO network probes; ensures visible screen expires 180s receipts). */
    fun refreshMapNetworkConnectivityExpiry() {
        val nowSec = android.os.SystemClock.elapsedRealtimeNanos() / 1_000_000_000.0
        _mapNetworkConnectivityState.value = mapNetworkReceiptTracker.currentState(nowSec)
    }

    /** Passively refreshes network/hotspot state from ConnectivityManager activeNetwork (ZERO external probe requests). */
    fun refreshMapNetworkConnectivity() {
        storeScope.launch(Dispatchers.IO) {
            val cm = appContext.getSystemService(Context.CONNECTIVITY_SERVICE) as? android.net.ConnectivityManager
            var hasWifi = false
            var hasCellular = false
            var satisfied = false
            var isExpensive = false
            var isConstrained = false
            var wifiIPv4: String? = null
            var activeNetworkId: String? = null
            if (cm != null) {
                runCatching {
                    val activeNet = cm.activeNetwork
                    val activeCaps = activeNet?.let { cm.getNetworkCapabilities(it) }
                    if (activeNet != null && activeCaps != null) {
                        activeNetworkId = activeNet.networkHandle.toString()
                        val activeIsWifi = activeCaps.hasTransport(android.net.NetworkCapabilities.TRANSPORT_WIFI)
                        val activeIsCell = activeCaps.hasTransport(android.net.NetworkCapabilities.TRANSPORT_CELLULAR)
                        hasWifi = activeIsWifi
                        hasCellular = activeIsCell
                        if (activeIsWifi) {
                            val lp = cm.getLinkProperties(activeNet)
                            wifiIPv4 = lp?.linkAddresses
                                ?.mapNotNull { it.address as? java.net.Inet4Address }
                                ?.firstOrNull { !it.isLoopbackAddress }
                                ?.hostAddress
                        }
                        satisfied = activeCaps.hasCapability(android.net.NetworkCapabilities.NET_CAPABILITY_INTERNET)
                        isExpensive = !activeCaps.hasCapability(android.net.NetworkCapabilities.NET_CAPABILITY_NOT_METERED)
                        isConstrained = !activeCaps.hasCapability(android.net.NetworkCapabilities.NET_CAPABILITY_NOT_CONGESTED)

                        // When active default route is Wi-Fi, only mark cellular fallback if an independent
                        // validated cellular internet network is actually available (never blindly merge allNetworks).
                        if (activeIsWifi && !hasCellular) {
                            @Suppress("DEPRECATION")
                            for (net in cm.allNetworks) {
                                if (net == activeNet) continue
                                val caps = cm.getNetworkCapabilities(net) ?: continue
                                if (caps.hasTransport(android.net.NetworkCapabilities.TRANSPORT_CELLULAR) &&
                                    caps.hasCapability(android.net.NetworkCapabilities.NET_CAPABILITY_INTERNET) &&
                                    caps.hasCapability(android.net.NetworkCapabilities.NET_CAPABILITY_VALIDATED)
                                ) {
                                    hasCellular = true
                                    break
                                }
                            }
                        }
                    }
                }
            }
            val rt = boundRuntimeRef?.get()
            val rtState = rt?.uiState?.value
            val snap = com.zyfzsi.ninebotdash.core.custom.MapNetworkPathSnapshot(
                pathSatisfied = satisfied,
                usesWifi = hasWifi,
                usesCellular = hasCellular,
                isExpensive = isExpensive,
                isConstrained = isConstrained,
                wifiIPv4 = wifiIPv4,
                configuredDashboardTargetIP = rtState?.activeStreamTargetIP ?: rtState?.manualTargetIp,
                activeNetworkId = activeNetworkId,
                isDashboardStreamActive = rtState?.isStreamingToNinebot == true,
                isVehicleBLEConnected = rtState?.bleState?.isConnected == true,
                nowUptimeSec = android.os.SystemClock.elapsedRealtimeNanos() / 1_000_000_000.0
            )
            _mapNetworkConnectivityState.value = mapNetworkReceiptTracker.updatePath(snap)
        }
    }

    fun recordRawHallSpeed(
        uptimeSec: Double,
        rawHallSpeedKmh: Double?,
        hallAgeSeconds: Double?
    ) {
        val raw = rawHallSpeedKmh ?: return
        val age = hallAgeSeconds ?: return
        synchronized(lock) {
            calibrator.recordRawHallSpeed(
                uptime = uptimeSec,
                rawHallSpeedKmh = raw,
                hallAgeSeconds = age
            )
        }
    }

    /** 清空本段霍尔历史与稳态窗口（切离原车 BLE / BLE 断连 / 进入模拟模式时调用）。 */
    fun resetCalibrationSamplingSession() {
        synchronized(lock) {
            calibrator.resetSamplingSession()
        }
    }

    fun calibrationDiagnostics(): HallGPSSpeedCalibrator.Diagnostics = synchronized(lock) {
        calibrator.diagnostics
    }

    fun ingestLiveCalibrationSample(
        uptimeSec: Double,
        rawHallSpeedKmh: Double?,
        hallAgeSeconds: Double?,
        baseGpsSnapshot: TelemetrySnapshot,
        gpsSample: AndroidLocationMotionProvider.LatestGpsSampleMetadata? = null
    ) {
        val p = liveParams
        if (!p.autoEnabled) return
        val sample = buildLiveCalibrationSample(
            uptimeSec = uptimeSec,
            rawHallSpeedKmh = rawHallSpeedKmh,
            hallAgeSeconds = hallAgeSeconds,
            baseGpsSnapshot = baseGpsSnapshot,
            gpsSample = gpsSample
        ) ?: return
        val suggestion = synchronized(lock) {
            calibrator.ingest(sample, p.multiplier)
        }
        if (suggestion != null && _uiState.value.pendingCalibrationSuggestion == null) {
            _uiState.update { it.copy(pendingCalibrationSuggestion = suggestion) }
        }
    }

    fun applyCalibrationSuggestion() {
        val suggestion = _uiState.value.pendingCalibrationSuggestion ?: return
        setHallSpeedMultiplier(suggestion.suggestedMultiplier)
        synchronized(lock) {
            calibrator.markApplied(nowUptimeSec())
        }
        _uiState.update { it.copy(pendingCalibrationSuggestion = null) }
    }

    fun snoozeCalibrationSuggestion() {
        synchronized(lock) {
            calibrator.snooze(nowUptimeSec())
        }
        _uiState.update { it.copy(pendingCalibrationSuggestion = null) }
    }

    fun ignoreCalibrationSuggestion() {
        val suggestion = _uiState.value.pendingCalibrationSuggestion
        if (suggestion != null) {
            synchronized(lock) {
                calibrator.markIgnored(suggestion.suggestedMultiplier, nowUptimeSec())
            }
        }
        _uiState.update { it.copy(pendingCalibrationSuggestion = null) }
    }

    fun resetCalibrationMultiplier() {
        setHallSpeedMultiplier(1.0)
        synchronized(lock) {
            calibrator.resetAll()
        }
        _uiState.update { it.copy(pendingCalibrationSuggestion = null) }
    }

    fun buildCustomDiagnosticManifestContext(
        runtime: DashboardRuntime? = boundRuntimeRef?.get()
    ): com.zyfzsi.ninebotdash.core.custom.CustomDiagnosticManifestContext {
        val state = _uiState.value
        val tombstoneCount = runCatching {
            tripDraftCoordinator.deletedMarkersRootDir.listFiles()?.count { it.isFile } ?: 0
        }.getOrDefault(0)
        val flags = linkedMapOf(
            "releaseTag" to com.zyfzsi.ninebotdash.BuildConfig.CUSTOM_RELEASE_TAG.trim(),
            "autoStopOnPowerOff" to state.autoStopOnPowerOffEnabled.toString(),
            "safetyGuardian" to state.safetyGuardianEnabled.toString(),
            "hallAutoCalibrate" to state.hallAutoCalibrateEnabled.toString(),
            "odometerFollowsHall" to state.odometerFollowsHallMultiplier.toString(),
            "mapTileProvider" to state.mapTileProvider.rawValue,
            "uiStyleMode" to state.uiStyleMode.rawValue,
            "redactLogs" to (runtime?.uiState?.value?.redactDiagnosticLogs?.toString() ?: "true")
        )
        return com.zyfzsi.ninebotdash.core.custom.CustomDiagnosticManifestContext(
            appVersion = com.zyfzsi.ninebotdash.BuildConfig.VERSION_NAME,
            buildNumber = com.zyfzsi.ninebotdash.BuildConfig.VERSION_CODE.toString(),
            deviceModel = "${android.os.Build.MANUFACTURER} ${android.os.Build.MODEL}".trim(),
            osVersion = "Android ${android.os.Build.VERSION.RELEASE} (API ${android.os.Build.VERSION.SDK_INT})",
            activeDraftCount = state.recoverableTripDrafts.size,
            pendingRetryCount = state.pendingFailedTrips.size,
            tombstoneCount = tombstoneCount,
            featureFlags = flags
        )
    }

    fun exportCustomDiagnosticZipFile(runtime: DashboardRuntime): File? {
        return try {
            val exportDir = File(appContext.cacheDir, "exports").apply { mkdirs() }
            val context = buildCustomDiagnosticManifestContext(runtime)
            val file = com.zyfzsi.ninebotdash.core.custom.CustomDiagnosticBundleExporter.exportZipBundle(
                exportDir = exportDir,
                store = com.zyfzsi.ninebotdash.core.custom.CustomDiagnosticLogStore.shared,
                context = context,
                upstreamLogStore = runtime.upstreamLogStoreForCustomDiag,
                upstreamMetadata = runtime.upstreamExportMetadataForCustomDiag(),
                redacted = runtime.uiState.value.redactDiagnosticLogs
            )
            com.zyfzsi.ninebotdash.core.custom.CustomDiagnosticLogStore.shared.info(
                module = com.zyfzsi.ninebotdash.core.custom.CustomDiagModule.THEME_EXT,
                event = "custom_diag_zip_exported",
                message = "已导出定制诊断日志压缩包",
                kv = mapOf("file" to file.name, "bytes" to file.length().toString())
            )
            file
        } catch (t: Throwable) {
            com.zyfzsi.ninebotdash.core.custom.CustomDiagnosticLogStore.shared.warn(
                module = com.zyfzsi.ninebotdash.core.custom.CustomDiagModule.THEME_EXT,
                event = "custom_diag_zip_export_failed",
                message = "导出定制诊断日志压缩包失败",
                kv = mapOf("error" to (t.message ?: t.javaClass.simpleName))
            )
            null
        }
    }

    fun buildCustomDiagnosticReadableText(runtime: DashboardRuntime): String {
        val context = buildCustomDiagnosticManifestContext(runtime)
        return com.zyfzsi.ninebotdash.core.custom.CustomDiagnosticBundleExporter.buildReadableText(
            store = com.zyfzsi.ninebotdash.core.custom.CustomDiagnosticLogStore.shared,
            context = context,
            redacted = runtime.uiState.value.redactDiagnosticLogs
        )
    }

    private class SharedPrefsCustomDiagPersistence(
        private val prefs: android.content.SharedPreferences
    ) : com.zyfzsi.ninebotdash.core.custom.CustomDiagPersistence {
        override fun getString(key: String): String? = prefs.getString(key, null)

        override fun putString(key: String, value: String) {
            prefs.edit().putString(key, value).apply()
        }

        override fun getDouble(key: String): Double? {
            if (!prefs.contains(key)) return null
            return runCatching {
                prefs.getString(key, null)?.toDoubleOrNull()
                    ?: java.lang.Double.longBitsToDouble(prefs.getLong(key, 0L))
            }.getOrNull()
        }

        override fun putDouble(key: String, value: Double) {
            prefs.edit().putString(key, value.toString()).apply()
        }

        override fun remove(key: String) {
            prefs.edit().remove(key).apply()
        }
    }

    private fun syncLiveParams() {
        val cur = _uiState.value
        liveParams = LiveCalibrationParams(
            multiplier = cur.hallSpeedMultiplier,
            leadEnabled = cur.hallLeadCompensationEnabled,
            leadSeconds = cur.hallLeadSeconds,
            autoEnabled = cur.hallAutoCalibrateEnabled
        )
    }

    private fun nowUptimeSec(): Double = AndroidTelemetryClock.nowUptimeSec()

    private fun encodeProfileJson(profile: CustomBatteryPackProfile): JSONObject = JSONObject().apply {
        profile.sanitizedNominalVoltageV?.let { put("nominalVoltageV", it) }
        profile.chemistry?.let { put("chemistry", it.rawValue) }
        profile.sanitizedCellCount?.let { put("cellCount", it) }
        profile.sanitizedCapacityAh?.let { put("capacityAh", it) }
        put("isUserConfirmed", profile.isUserConfirmed)
    }

    private fun decodeProfileJson(obj: JSONObject?): CustomBatteryPackProfile? {
        if (obj == null) return null
        val isConfirmed = obj.optBoolean("isUserConfirmed", false)
        if (!isConfirmed) return null
        val chemRaw = obj.optString("chemistry", "").takeIf { it.isNotBlank() }
        val chem = chemRaw?.let { raw -> BatteryChemistry.entries.firstOrNull { it.rawValue == raw } }
        val nomV = if (obj.has("nominalVoltageV")) obj.optDouble("nominalVoltageV").takeIf { it.isFinite() } else null
        val cells = if (obj.has("cellCount")) obj.optInt("cellCount").takeIf { it in 6..36 } else null
        val ah = if (obj.has("capacityAh")) obj.optDouble("capacityAh").takeIf { it.isFinite() } else null
        return CustomBatteryPackProfile(
            nominalVoltageV = nomV,
            chemistry = chem,
            cellCount = cells,
            capacityAh = ah,
            isUserConfirmed = true
        )
    }

    private fun loadDeviceBatteryProfilesFromPrefs(): Map<String, CustomBatteryPackProfile> {
        val raw = prefs.getString(KEY_DEVICE_BATTERY_PROFILES, null) ?: return emptyMap()
        val result = HashMap<String, CustomBatteryPackProfile>()
        runCatching {
            val root = JSONObject(raw)
            val keys = root.keys()
            while (keys.hasNext()) {
                val k = keys.next()
                if (!CustomRideSessionHub.isValidStableDeviceUUID(k)) continue
                val profile = decodeProfileJson(root.optJSONObject(k)) ?: continue
                result[k.trim().uppercase(Locale.US)] = profile
            }
        }
        return result
    }

    private fun persistDeviceBatteryProfilesToPrefs() {
        val root = JSONObject()
        for ((k, profile) in deviceBatteryProfiles) {
            if (CustomRideSessionHub.isValidStableDeviceUUID(k) && profile.isUserConfirmed) {
                root.put(k, encodeProfileJson(profile))
            }
        }
        prefs.edit().putString(KEY_DEVICE_BATTERY_PROFILES, root.toString()).apply()
    }

    private fun loadDefaultBatteryProfileFromPrefs(): CustomBatteryPackProfile? {
        val raw = prefs.getString(KEY_DEFAULT_BATTERY_PROFILE, null) ?: return null
        return runCatching { decodeProfileJson(JSONObject(raw)) }.getOrNull()
    }

    private fun persistDefaultBatteryProfileToPrefs(profile: CustomBatteryPackProfile?) {
        if (profile == null || !profile.isUserConfirmed) {
            prefs.edit().remove(KEY_DEFAULT_BATTERY_PROFILE).apply()
        } else {
            prefs.edit().putString(KEY_DEFAULT_BATTERY_PROFILE, encodeProfileJson(profile).toString()).apply()
        }
    }

    companion object {
        val PRESET_TRIP_TAGS: List<String> = listOf("通勤", "跑山", "夜骑", "长途", "测试")
        private const val PREFS_NAME = "ninebotdash_custom_prefs"
        private const val KEY_HALL_MULTIPLIER = "custom.hallSpeedMultiplier"
        private const val KEY_HALL_AUTO_CALIBRATE = "custom.hallAutoCalibrateEnabled"
        private const val KEY_HALL_LEAD_ENABLED = "custom.hallLeadCompensationEnabled"
        private const val KEY_HALL_LEAD_SECONDS = "custom.hallLeadSeconds"
        private const val KEY_ODOMETER_FOLLOWS_HALL = "custom.odometerFollowsHallMultiplier"
        private const val KEY_ODOMETER_CUSTOM_MULTIPLIER = "custom.odometerCustomMultiplier"
        private const val KEY_MAP_TILE_PROVIDER = "custom.mapTileProvider"
        private const val KEY_COLOR_SCHEME = "custom.colorSchemePreference"
        private const val KEY_UI_STYLE_MODE = "custom.uiStyleMode"
        private const val KEY_LIQUID_GLASS_SOLID_DOCK = "custom.liquidGlassSolidDockEnabled"
        private const val KEY_DASHBOARD_LIGHT_MODE = "custom.dashboardLightModeEnabled"
        private const val KEY_POWER_WAVEFORM_OVERLAY = "custom.powerWaveformOverlayEnabled"
        private const val KEY_NAV_ENERGY_OVERLAY_ENABLED = "custom.navigationEnergyOverlayEnabled"
        private const val KEY_NAV_TARGET_SOC_ENABLED = "custom.navigationTargetSocEnabled"
        private const val KEY_NAV_TARGET_SOC_PERCENT = "custom.navigationTargetSocPercent"
        private const val KEY_ELECTRICITY_COST_ENABLED = "custom.electricityCostEnabled"
        private const val KEY_ELECTRICITY_UNIT_PRICE_CNY = "custom.electricityUnitPriceCny"
        private const val KEY_SAFETY_GUARDIAN_ENABLED = "custom.safetyGuardianEnabled"
        private const val KEY_SAFETY_CELL_DELTA_MV = "custom.safetyCellDeltaThresholdMv"
        private const val KEY_SAFETY_CELL_TEMP_C = "custom.safetyCellTempThresholdC"
        private const val KEY_SAFETY_MOS_TEMP_C = "custom.safetyMosTempThresholdC"
        private const val KEY_SAFETY_TIRE_LOW_BAR = "custom.safetyTireLowBar"
        private const val KEY_SAFETY_TIRE_HIGH_BAR = "custom.safetyTireHighBar"
        private const val KEY_AUTO_STOP_ON_POWER_OFF = "custom.autoStopOnPowerOffEnabled"
        private const val KEY_LAST_NON25_MAX_SCALE_KMH = "custom.last_non25_max_scale_kmh"
        private const val KEY_DEVICE_BATTERY_PROFILES = "custom.deviceBatteryProfilesJson"
        private const val KEY_DEFAULT_BATTERY_PROFILE = "custom.defaultBatteryProfileJson"

        fun clampNon25MaxScaleKmh(value: Double): Double {
            if (!value.isFinite()) return 80.0
            return value.coerceIn(60.0, 160.0)
        }

        @Volatile
        private var instance: CustomFeatureStore? = null

        fun get(context: Context): CustomFeatureStore =
            instance ?: synchronized(this) {
                instance ?: CustomFeatureStore(context).also { instance = it }
            }

        /**
         * Builds a strictly validated Hall-vs-GPS paired sample (1:1 aligned with iOS).
         * Rejects calibration whenever real GPS metadata, fix validity, raw GPS speed,
         * or timestamps are missing — never fabricates a fallback age or uses fused speed.
         */
        internal fun buildLiveCalibrationSample(
            uptimeSec: Double,
            rawHallSpeedKmh: Double?,
            hallAgeSeconds: Double?,
            baseGpsSnapshot: TelemetrySnapshot,
            gpsSample: AndroidLocationMotionProvider.LatestGpsSampleMetadata?
        ): HallGPSSpeedCalibrator.PairedSample? {
            if (gpsSample == null ||
                !gpsSample.hasValidFix ||
                !gpsSample.sampleTimestampSec.isFinite() ||
                !gpsSample.receivedUptimeSec.isFinite() ||
                !gpsSample.initialFixAgeSec.isFinite()
            ) {
                return null
            }
            val trueGpsAge = gpsSample.ageSeconds(uptimeSec)
            return HallGPSSpeedCalibrator.makeRawGPSPairedSample(
                uptime = uptimeSec,
                rawHallSpeedKmh = rawHallSpeedKmh,
                hallAgeSeconds = hallAgeSeconds,
                rawGPSSpeedKmh = gpsSample.speedKmh,
                gpsLocked = gpsSample.hasValidFix && baseGpsSnapshot.hasGPSFix,
                gpsHorizontalAccuracy = gpsSample.horizontalAccuracyMeters.takeIf { it > 0.0 && it.isFinite() },
                gpsSpeedAccuracy = gpsSample.speedAccuracyMps?.takeIf { it.isFinite() },
                gpsAgeSeconds = trueGpsAge,
                gpsSampleTimestamp = gpsSample.sampleTimestampSec,
                longitudinalG = baseGpsSnapshot.longitudinalG,
                bumpIntensity = 0.0
            )
        }

        /**
         * Synchronizes a user-confirmed [CustomBatteryPackProfile] into upstream [BatterySettingsConfig]
         * (1:1 aligned with iOS `CustomRootView`):
         * - 48 / 60 / 72V sync to explicit `V48` / `V60` / `V72` platforms
         * - 84 / 96 / 108V (and other custom high-voltage packs) reset upstream platform to `AUTO_48_OR_72`
         * - chemistry and capacityAh sync when specified
         */
        fun syncUpstreamBatterySettings(
            current: BatterySettingsConfig,
            profile: CustomBatteryPackProfile
        ): BatterySettingsConfig {
            val updatedChemistry = profile.chemistry ?: current.batteryChemistry
            val updatedCapacityAh = profile.sanitizedCapacityAh ?: current.batteryCapacityAh
            val updatedPlatform = when (profile.effectiveNominalVoltageV?.roundToInt()) {
                48 -> BatteryVoltagePlatform.V48
                60 -> BatteryVoltagePlatform.V60
                72 -> BatteryVoltagePlatform.V72
                null -> current.voltagePlatform
                else -> BatteryVoltagePlatform.AUTO_48_OR_72
            }
            return current.copy(
                voltagePlatform = updatedPlatform,
                batteryChemistry = updatedChemistry,
                batteryCapacityAh = updatedCapacityAh
            ).normalized()
        }
    }
}
