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


// MARK: - Amap Navigation & Weather

fun AppCoordinator.saveAndVerifyAmapKey(rawKey: String) {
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

fun AppCoordinator.performPOISearch(query: String) {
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

fun AppCoordinator.previewNavigationRoutes(tip: POITip) {
    val recent = RecentDestination(
        name = tip.name,
        address = tip.address.ifEmpty { tip.district },
        location = tip.location
    )
    previewNavigationRoutes(recent)
}

fun AppCoordinator.previewNavigationRoutes(recent: RecentDestination) {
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
    _uiState.value = _uiState.value.copy(
        pendingDestination = recent,
        candidateRoutes = emptyList(),
        selectedCandidateRouteIndex = 0,
        isLoadingCandidateRoutes = true,
        navStatusBanner = "正在规划${mode.title}路线（最多 3 条方案）…"
    )

    routeJob?.cancel()
    routeJob = viewModelScope.launch {
        runCatching {
            amapService.planRouteOptions(
                originGCJ02 = originGCJ02,
                destinationGCJ02 = recent.location,
                destinationName = recent.name,
                mode = mode,
                apiKey = key,
                maxAlternatives = 3
            )
        }.onSuccess { routes ->
            _uiState.value = _uiState.value.copy(
                isLoadingCandidateRoutes = false,
                candidateRoutes = routes,
                selectedCandidateRouteIndex = 0,
                navStatusBanner = if (routes.size > 1) {
                    "已规划 ${routes.size} 条${mode.title}备选方案，请选择后出发"
                } else {
                    "已规划${mode.title}路线，确认后即可出发"
                }
            )
        }.onFailure { e ->
            if (e is kotlinx.coroutines.CancellationException) return@launch
            _uiState.value = _uiState.value.copy(
                isLoadingCandidateRoutes = false,
                candidateRoutes = emptyList(),
                navStatusBanner = e.localizedMessage
            )
            recordAmapFailure(e, "备选路线规划")
        }
    }
}

fun AppCoordinator.refreshCandidateRoutesForCurrentMode() {
    val target = _uiState.value.pendingDestination ?: return
    previewNavigationRoutes(target)
}

fun AppCoordinator.selectCandidateRoute(index: Int) {
    val routes = _uiState.value.candidateRoutes
    if (index !in routes.indices) return
    _uiState.value = _uiState.value.copy(selectedCandidateRouteIndex = index)
}

fun AppCoordinator.clearNavigationCandidates() {
    routeJob?.cancel()
    routeJob = null
    _uiState.value = _uiState.value.copy(
        pendingDestination = null,
        candidateRoutes = emptyList(),
        selectedCandidateRouteIndex = 0,
        isLoadingCandidateRoutes = false,
        navStatusBanner = if (_uiState.value.isNavigating) _uiState.value.navStatusBanner else null
    )
}

fun AppCoordinator.confirmCandidateRouteSelection(): Boolean {
    val state = _uiState.value
    val routes = state.candidateRoutes
    if (routes.isEmpty()) return false
    val idx = state.selectedCandidateRouteIndex.coerceIn(0, routes.lastIndex)
    val chosen = routes[idx]
    state.pendingDestination?.let { recordRecentDestination(it) }
    val live = telemetryManager.currentSnapshot().lastCoordinateWGS84 ?: if (state.settings.mockModeEnabled) {
        GeoCoordinate(39.9985, 116.4720)
    } else null

    navEngine.startNavigation(chosen)
    _uiState.value = _uiState.value.copy(
        pendingDestination = null,
        candidateRoutes = emptyList(),
        selectedCandidateRouteIndex = 0,
        isLoadingCandidateRoutes = false,
        isNavigating = true,
        activeRouteDestinationName = chosen.destinationName,
        navStatusBanner = "导航中：前往 ${chosen.destinationName}（${String.format(Locale.US, "%.1f", chosen.totalDistanceMeters / 1000.0)} km）"
    )
    recordAmapSuccess(
        "AMAP_ROUTE_OK",
        "已开航（方案 ${idx + 1}）：${chosen.destinationName} · ${chosen.mode.title}（${String.format(Locale.US, "%.1f", chosen.totalDistanceMeters / 1000.0)} km）"
    )
    if (live != null) {
        maybeRefreshDarkMapSnapshot(live, uptimeSec(), force = true)
    }
    scheduleImmediateFrameRender()
    return true
}

fun AppCoordinator.startNavigation(tip: POITip) {
    recordRecentDestination(RecentDestination(name = tip.name, address = tip.address.ifEmpty { tip.district }, location = tip.location))
    startNavigation(tip.location, tip.name)
}

fun AppCoordinator.startNavigation(recent: RecentDestination) {
    recordRecentDestination(recent)
    startNavigation(recent.location, recent.name)
}

fun AppCoordinator.startNavigation(destinationGCJ02: GeoCoordinate, name: String) {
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

fun AppCoordinator.stopNavigation() {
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
    if (_uiState.value.settings.themeStyle == HUDThemeStyle.PURE_MAP) {
        telemetryManager.currentSnapshot().lastCoordinateWGS84?.let { coord ->
            maybeRefreshDarkMapSnapshot(coord, uptimeSec(), force = true)
        }
    }
    scheduleImmediateFrameRender()
}

internal fun AppCoordinator.triggerAutoReroute(trigger: NavigationEngine.RerouteTrigger) {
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

internal fun AppCoordinator.maybeRefreshDarkMapSnapshot(wgs84: GeoCoordinate, uptime: Double, force: Boolean = false) {
    val s = _uiState.value.settings
    val isPureMap = s.themeStyle == HUDThemeStyle.PURE_MAP
    val wantsStreetMap = isPureMap ||
        (s.navDisplayMode == NavDisplayMode.DARK_STREET_MAP && s.navWindowMode != HUDNavWindowMode.OFF && _uiState.value.isNavigating)
    if (!wantsStreetMap || (isFetchingMap && !force)) return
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
    val currentJob = viewModelScope.launch(Dispatchers.IO) {
        try {
            val snap = amapService.fetchDarkStreetSnapshot(gcj, 17, lightMode)
            mainHandler.post {
                val stillWants = _uiState.value.settings.themeStyle == HUDThemeStyle.PURE_MAP || _uiState.value.isNavigating
                if (!stillWants) return@post
                if (snap != null) {
                    navEngine.updateMapSnapshot(
                        bitmap = snap.bitmap,
                        centerGCJ02 = snap.centerGCJ02,
                        metersPerPixel = snap.metersPerPixel,
                        safePanRadiusMeters = snap.safePanRadiusMeters,
                        isWeakNetwork = false
                    )
                    scheduleImmediateFrameRender()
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
            mainHandler.post {
                if (mapFetchJob?.isActive != true) {
                    isFetchingMap = false
                }
            }
        }
    }
    mapFetchJob = currentJob
}

internal fun AppCoordinator.maybeRefreshWeather(wgs84: GeoCoordinate, uptime: Double, force: Boolean = false) {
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

internal fun AppCoordinator.recordRecentDestination(item: RecentDestination) {
    val next = listOf(item) + _uiState.value.recentDestinations.filter { it.name != item.name }.take(9)
    _uiState.value = _uiState.value.copy(recentDestinations = next)
    storage.saveRecentDestinations(next)
}

