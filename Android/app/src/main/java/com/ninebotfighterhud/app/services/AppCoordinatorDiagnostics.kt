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


// MARK: - Diagnostics

fun AppCoordinator.appendLog(msg: String) {
    recordDiagnostic(DiagnosticLevel.INFO, DiagnosticCategory.SYSTEM, "EVENT", msg)
}

fun AppCoordinator.recordDiagnostic(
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

internal fun AppCoordinator.recordAmapSuccess(code: String, message: String) {
    amapRequestSuccessCount += 1
    amapLastErrorCode = null
    amapLastErrorMessage = null
    recordDiagnostic(DiagnosticLevel.INFO, DiagnosticCategory.NAV, code, message)
    refreshDiagnosticBadge()
}

internal fun AppCoordinator.recordAmapFailure(e: Throwable, action: String) {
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

fun AppCoordinator.currentHealthSnapshot(): DiagnosticHealthSnapshot {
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

fun AppCoordinator.currentFindings(): List<DiagnosticFinding> = DiagnosticDoctor.evaluate(currentHealthSnapshot())

fun AppCoordinator.refreshDiagnosticBadge() {
    val count = currentFindings().count { it.severity.rank >= DiagnosticSeverity.WARNING.rank }
    if (_uiState.value.diagnosticAlertCount != count) {
        _uiState.value = _uiState.value.copy(diagnosticAlertCount = count)
    }
}

fun AppCoordinator.buildDiagnosticMarkdown(): String = diagnosticStore.buildMarkdownSummary(currentHealthSnapshot())

fun AppCoordinator.exportDiagnosticReportFile(): File? = runCatching {
    val dir = File(getApplication<Application>().cacheDir, "NinebotDiagExports")
    diagnosticStore.exportFullReportFile(currentHealthSnapshot(), dir)
}.getOrNull()

fun AppCoordinator.exportDiagnosticJSONFile(): File? = runCatching {
    val dir = File(getApplication<Application>().cacheDir, "NinebotDiagExports")
    diagnosticStore.exportJSONBundleFile(currentHealthSnapshot(), dir)
}.getOrNull()

fun AppCoordinator.clearDiagnosticLogs() {
    diagnosticStore.clear()
    _uiState.value = _uiState.value.copy(diagnosticEntryCount = 0)
    recordDiagnostic(DiagnosticLevel.INFO, DiagnosticCategory.SYSTEM, "LOG_CLEARED", "已清空历史诊断日志")
}

