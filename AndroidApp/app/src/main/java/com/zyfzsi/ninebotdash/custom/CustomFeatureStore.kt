// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.custom

import android.content.Context
import android.os.SystemClock
import com.zyfzsi.ninebotdash.core.custom.HallGPSSpeedCalibrator
import com.zyfzsi.ninebotdash.core.telemetry.TelemetrySnapshot
import com.zyfzsi.ninebotdash.nav.AndroidDarkMapTileManager
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import java.lang.ref.WeakReference
import kotlin.math.max

enum class CustomColorSchemePreference(val rawValue: String, val title: String) {
    SYSTEM("system", "跟随系统"),
    LIGHT("light", "浅色外观"),
    DARK("dark", "深色外观");

    companion object {
        fun fromRaw(raw: String?): CustomColorSchemePreference =
            entries.firstOrNull { it.rawValue == raw } ?: SYSTEM
    }
}

data class CustomFeatureUiState(
    val hallSpeedMultiplier: Double = 1.0,
    val hallAutoCalibrateEnabled: Boolean = true,
    val hallLeadCompensationEnabled: Boolean = false,
    val hallLeadSeconds: Double = 0.16,
    val mapTileProvider: MapTileProviderMode = MapTileProviderMode.AMAP_HD,
    val colorSchemePreference: CustomColorSchemePreference = CustomColorSchemePreference.SYSTEM,
    val dashboardLightModeEnabled: Boolean = false,
    val powerWaveformOverlayEnabled: Boolean = false,
    val pendingCalibrationSuggestion: HallGPSSpeedCalibrator.CalibrationSuggestion? = null
)

/**
 * Fork 独立增量功能状态中心（与上游 DashboardRuntime 解耦，最大化减少 rebase 冲突）：
 * 1. 霍尔/GPS 速度自动校准与手动倍率
 * 2. 高清高德 scale=2 瓦片 / 原版高德静态图 切换
 * 3. 自定义外观偏好（浅色 / 深色 / 跟随系统）
 */
class CustomFeatureStore private constructor(context: Context) {

    data class LiveCalibrationParams(
        val multiplier: Double,
        val leadEnabled: Boolean,
        val leadSeconds: Double,
        val autoEnabled: Boolean
    )

    private val appContext = context.applicationContext
    private val prefs = appContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
    private val lock = Any()
    private val calibrator = HallGPSSpeedCalibrator()
    private val amapHDFetcher = AmapHDTileFetcher(appContext)
    private var boundTileManagerRef: WeakReference<AndroidDarkMapTileManager>? = null

    @Volatile
    private var liveParams: LiveCalibrationParams

    @Volatile
    private var liveMapProvider: MapTileProviderMode

    @Volatile
    var onDashboardLightModeChanged: ((Boolean) -> Unit)? = null

    private val _uiState: MutableStateFlow<CustomFeatureUiState>
    val uiState: StateFlow<CustomFeatureUiState>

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
        val savedProvider = MapTileProviderMode.fromRaw(prefs.getString(KEY_MAP_TILE_PROVIDER, null))
        val savedScheme = CustomColorSchemePreference.fromRaw(prefs.getString(KEY_COLOR_SCHEME, null))
        val savedLightMode = prefs.getBoolean(KEY_DASHBOARD_LIGHT_MODE, false)
        GlobalDashboardLightMode.isEnabled = savedLightMode
        val savedWaveformOverlay = prefs.getBoolean(KEY_POWER_WAVEFORM_OVERLAY, false)
        GlobalPowerWaveformOverlay.isEnabled = savedWaveformOverlay

        liveParams = LiveCalibrationParams(
            multiplier = savedMult,
            leadEnabled = savedLead,
            leadSeconds = savedLeadSec,
            autoEnabled = savedAuto
        )
        liveMapProvider = savedProvider

        _uiState = MutableStateFlow(
            CustomFeatureUiState(
                hallSpeedMultiplier = savedMult,
                hallAutoCalibrateEnabled = savedAuto,
                hallLeadCompensationEnabled = savedLead,
                hallLeadSeconds = savedLeadSec,
                mapTileProvider = savedProvider,
                colorSchemePreference = savedScheme,
                dashboardLightModeEnabled = savedLightMode,
                powerWaveformOverlayEnabled = savedWaveformOverlay
            )
        )
        uiState = _uiState.asStateFlow()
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
        applyTileManagerBinding()
        boundTileManagerRef?.get()?.clearCache()
    }

    fun setColorSchemePreference(pref: CustomColorSchemePreference) {
        prefs.edit().putString(KEY_COLOR_SCHEME, pref.rawValue).apply()
        _uiState.update { it.copy(colorSchemePreference = pref) }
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

    fun bind(tileManager: AndroidDarkMapTileManager) {
        boundTileManagerRef = WeakReference(tileManager)
        applyTileManagerBinding()
    }

    private fun applyTileManagerBinding() {
        val manager = boundTileManagerRef?.get() ?: return
        when (liveMapProvider) {
            MapTileProviderMode.AMAP_STATIC -> {
                manager.allowKeylessCustomTile = false
                manager.customTileFetcher = null
            }
            MapTileProviderMode.AMAP_HD -> {
                manager.allowKeylessCustomTile = true
                manager.customTileFetcher = { cell, sizePx, styleMode ->
                    amapHDFetcher.fetchHDTile(cell, sizePx, styleMode)
                }
            }
        }
    }

    fun ingestLiveCalibrationSample(
        uptimeSec: Double,
        rawHallSpeedKmh: Double?,
        hallAgeSeconds: Double?,
        baseGpsSnapshot: TelemetrySnapshot
    ) {
        val p = liveParams
        if (!p.autoEnabled || rawHallSpeedKmh == null || hallAgeSeconds == null) return
        val sample = HallGPSSpeedCalibrator.PairedSample(
            uptime = uptimeSec,
            rawHallSpeedKmh = rawHallSpeedKmh,
            hallAgeSeconds = hallAgeSeconds,
            gpsSpeedKmh = baseGpsSnapshot.speedKmh,
            gpsLocked = baseGpsSnapshot.hasGPSFix,
            gpsHorizontalAccuracy = baseGpsSnapshot.gpsAccuracyMeters.takeIf { it > 0.0 },
            gpsSpeedAccuracy = null,
            gpsAgeSeconds = 0.25,
            longitudinalG = baseGpsSnapshot.longitudinalG,
            bumpIntensity = 0.0
        )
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

    private fun syncLiveParams() {
        val cur = _uiState.value
        liveParams = LiveCalibrationParams(
            multiplier = cur.hallSpeedMultiplier,
            leadEnabled = cur.hallLeadCompensationEnabled,
            leadSeconds = cur.hallLeadSeconds,
            autoEnabled = cur.hallAutoCalibrateEnabled
        )
    }

    private fun nowUptimeSec(): Double = SystemClock.elapsedRealtimeNanos() / 1_000_000_000.0

    companion object {
        private const val PREFS_NAME = "ninebotdash_custom_prefs"
        private const val KEY_HALL_MULTIPLIER = "custom.hallSpeedMultiplier"
        private const val KEY_HALL_AUTO_CALIBRATE = "custom.hallAutoCalibrateEnabled"
        private const val KEY_HALL_LEAD_ENABLED = "custom.hallLeadCompensationEnabled"
        private const val KEY_HALL_LEAD_SECONDS = "custom.hallLeadSeconds"
        private const val KEY_MAP_TILE_PROVIDER = "custom.mapTileProvider"
        private const val KEY_COLOR_SCHEME = "custom.colorSchemePreference"
        private const val KEY_DASHBOARD_LIGHT_MODE = "custom.dashboardLightModeEnabled"
        private const val KEY_POWER_WAVEFORM_OVERLAY = "custom.powerWaveformOverlayEnabled"

        @Volatile
        private var instance: CustomFeatureStore? = null

        fun get(context: Context): CustomFeatureStore =
            instance ?: synchronized(this) {
                instance ?: CustomFeatureStore(context).also { instance = it }
            }
    }
}
