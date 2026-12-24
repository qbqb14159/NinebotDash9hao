// Copyright (c) 2026 Fancy (zyfzsi) <https://github.com/zyfzsi/NinebotDash>
// SPDX-License-Identifier: GPL-3.0-only
// Licensed under the GNU General Public License v3.0 with additional terms under Section 7 (see NOTICE).

package com.zyfzsi.ninebotdash.core.navigation

import java.util.Locale
import kotlin.math.abs

enum class NavigationTravelMode(
    val rawValue: String,
    val displayName: String,
    val shortLabel: String
) {
    ELECTROBIKE("electrobike", "电动车骑行", "电动车"),
    MOTORCYCLE("motorcycle", "摩托车导航", "摩托车"),
    BICYCLING("bicycling", "自行车骑行", "自行车");

    companion object {
        fun fromRaw(raw: String?): NavigationTravelMode =
            entries.firstOrNull { it.rawValue == raw } ?: ELECTROBIKE
    }
}

enum class NavigationStatus(val rawValue: String) {
    IDLE("idle"),
    PLANNING("planning"),
    NAVIGATING("navigating"),
    REROUTING("rerouting"),
    ARRIVED("arrived"),
    ERROR("error")
}

enum class NavigationManeuver(val rawValue: String, val shortChineseAction: String) {
    STRAIGHT("straight", "直行"),
    LEFT("left", "左转"),
    RIGHT("right", "右转"),
    SLIGHT_LEFT("slight_left", "左前方"),
    SLIGHT_RIGHT("slight_right", "右前方"),
    SHARP_LEFT("sharp_left", "向左后转"),
    SHARP_RIGHT("sharp_right", "向右后转"),
    U_TURN("u_turn", "掉头"),
    ROUNDABOUT("roundabout", "环岛"),
    ARRIVE("arrive", "到达"),
    UNKNOWN("unknown", "沿路前行");

    companion object {
        fun fromAmapAction(action: String, assistantAction: String = "", instruction: String = ""): NavigationManeuver {
            val combined = "$action $assistantAction".trim()
            matchKeyword(combined)?.let { return it }
            matchKeyword(instruction)?.let { return it }
            return STRAIGHT
        }

        private fun matchKeyword(source: String): NavigationManeuver? {
            if (source.isEmpty()) return null
            return when {
                source.contains("到达") || source.contains("目的地") -> ARRIVE
                source.contains("掉头") || source.contains("调头") -> U_TURN
                source.contains("环岛") -> ROUNDABOUT
                source.contains("左后") -> SHARP_LEFT
                source.contains("右后") -> SHARP_RIGHT
                source.contains("向左前方") || source.contains("左前方") || source.contains("靠左") || source.contains("靠最左") || source.contains("微左") -> SLIGHT_LEFT
                source.contains("向右前方") || source.contains("右前方") || source.contains("靠右") || source.contains("靠最右") || source.contains("微右") -> SLIGHT_RIGHT
                source.contains("左转") -> LEFT
                source.contains("右转") -> RIGHT
                source.contains("直行") -> STRAIGHT
                else -> null
            }
        }
    }
}

data class NavigationGeoPoint(
    val latitude: Double,
    val longitude: Double
) {
    val amapLngLatString: String
        get() = String.format(Locale.US, "%.6f,%.6f", longitude, latitude)

    companion object {
        fun parseAmapLngLat(raw: String): NavigationGeoPoint? {
            val parts = raw.trim().split(',')
            if (parts.size != 2) return null
            val lng = parts[0].trim().toDoubleOrNull() ?: return null
            val lat = parts[1].trim().toDoubleOrNull() ?: return null
            if (!lat.isFinite() || !lng.isFinite() || abs(lat) > 90.0 || abs(lng) > 180.0) return null
            return NavigationGeoPoint(latitude = lat, longitude = lng)
        }
    }
}

/** Ordered intermediate stop along a multi-waypoint route (GCJ-02 inside Amap routing & engine). */
data class NavigationWaypoint(
    val name: String,
    val coordinate: NavigationGeoPoint
) {
    fun displayName(index: Int): String {
        val trimmed = name.trim()
        return if (trimmed.isEmpty()) "途经点 ${index + 1}" else trimmed
    }
}

/** Structured route imported from an external source (Amap share URL, GPX, or KML file). */
data class ImportedRoutePlan(
    val sourceLabel: String,
    val origin: NavigationWaypoint? = null,
    val waypoints: List<NavigationWaypoint> = emptyList(),
    val destination: NavigationWaypoint,
    val suggestedTravelMode: NavigationTravelMode? = null
)

data class NavigationPOI(
    val id: String,
    val name: String,
    val address: String,
    val district: String,
    val coordinate: NavigationGeoPoint,
    val distanceMeters: Double? = null
) {
    val subtitle: String
        get() {
            val parts = listOf(district, address).filter { it.isNotEmpty() }
            return if (parts.isEmpty()) "目的地" else parts.joinToString(" · ")
        }
}

data class NavigationRouteStep(
    val instruction: String,
    val roadName: String,
    val orientation: String,
    val distanceMeters: Double,
    val durationSeconds: Double,
    val maneuver: NavigationManeuver,
    val rawAction: String,
    val polyline: List<NavigationGeoPoint>
)

data class NavigationRoute(
    val travelMode: NavigationTravelMode,
    val origin: NavigationGeoPoint,
    val destination: NavigationGeoPoint,
    val destinationName: String,
    val totalDistanceMeters: Double,
    val totalDurationSeconds: Double,
    val steps: List<NavigationRouteStep>,
    val usedLongDistanceFallback: Boolean = false,
    val strategyLabel: String = "",
    val trafficLightsCount: Int? = null,
    val tollsYuan: Double? = null,
    val viaRoads: List<String> = extractMajorViaRoads(steps),
    val waypoints: List<NavigationWaypoint> = emptyList()
) {
    val viaRoadsSummary: String
        get() = viaRoads.joinToString(" → ")

    fun sampledOverviewPoints(maxPoints: Int = 140): List<NavigationGeoPoint> {
        val cap = maxOf(8, maxPoints)
        val all = ArrayList<NavigationGeoPoint>()
        for (step in steps) {
            for (pt in step.polyline) {
                val last = all.lastOrNull()
                if (last != null && abs(last.latitude - pt.latitude) < 1e-6 && abs(last.longitude - pt.longitude) < 1e-6) {
                    continue
                }
                all.add(pt)
            }
        }
        if (all.size <= cap) return all
        val out = ArrayList<NavigationGeoPoint>(cap)
        val denom = (cap - 1).toDouble()
        val maxIdx = (all.size - 1).toDouble()
        for (i in 0 until cap) {
            val idx = minOf(all.size - 1, Math.round(i / denom * maxIdx).toInt())
            out.add(all[idx])
        }
        return out
    }

    companion object {
        fun extractMajorViaRoads(steps: List<NavigationRouteStep>, limit: Int = 3): List<String> {
            if (limit <= 0 || steps.isEmpty()) return emptyList()
            val totals = LinkedHashMap<String, Double>()
            val firstOrder = LinkedHashMap<String, Int>()
            for ((idx, step) in steps.withIndex()) {
                val name = step.roadName.trim()
                if (name.isEmpty() || name == "无名道路" || name == "内部道路" || name == "无名路") {
                    continue
                }
                totals[name] = (totals[name] ?: 0.0) + maxOf(0.0, step.distanceMeters)
                if (!firstOrder.containsKey(name)) {
                    firstOrder[name] = idx
                }
            }
            return totals.entries
                .sortedWith(compareByDescending<Map.Entry<String, Double>> { it.value }.thenBy { firstOrder[it.key] ?: 0 })
                .take(limit)
                .sortedBy { firstOrder[it.key] ?: 0 }
                .map { it.key }
        }

        fun assignCandidateLabels(routes: List<NavigationRoute>): List<String> {
            if (routes.isEmpty()) return emptyList()
            val minDuration = routes.minOf { it.totalDurationSeconds }
            val minDistance = routes.minOf { it.totalDistanceMeters }
            val lightValues = routes.mapNotNull { it.trafficLightsCount }
            val minLights = if (lightValues.size >= 2) lightValues.minOrNull() else null

            val labels = ArrayList<String>(routes.size)
            val usedTags = HashSet<String>()
            for ((idx, route) in routes.withIndex()) {
                val rawStrat = route.strategyLabel.trim()
                val candidate = when {
                    idx == 0 -> rawStrat.ifEmpty { "推荐路线" }
                    rawStrat.isNotEmpty() && !usedTags.contains(rawStrat) -> rawStrat
                    routes.size > 1 &&
                        route.totalDistanceMeters <= minDistance + 5.0 &&
                        routes.any { it.totalDistanceMeters > minDistance + 80.0 } &&
                        !usedTags.contains("距离最短") -> "距离最短"
                    minLights != null &&
                        route.trafficLightsCount == minLights &&
                        routes.any { (it.trafficLightsCount ?: minLights) > minLights } &&
                        !usedTags.contains("红绿灯最少") -> "红绿灯最少"
                    routes.size > 1 &&
                        route.totalDurationSeconds <= minDuration + 5.0 &&
                        routes.any { it.totalDurationSeconds > minDuration + 30.0 } &&
                        !usedTags.contains("耗时最短") -> "耗时最短"
                    else -> "备选方案 ${idx + 1}"
                }
                usedTags.add(candidate)
                labels.add(candidate)
            }
            return labels
        }
    }
}

data class NavigationMapPoint(
    val x: Double,
    val y: Double
)

/**
 * Render-ready immutable navigation HUD state carried inside `TelemetrySnapshot`.
 * Property names strictly match Swift `NavigationHUDState` for `Tools/sync_themes.py`.
 */
data class NavigationHUDState(
    val status: NavigationStatus = NavigationStatus.IDLE,
    val travelMode: NavigationTravelMode = NavigationTravelMode.ELECTROBIKE,
    val destinationName: String = "",
    val maneuver: NavigationManeuver = NavigationManeuver.STRAIGHT,
    val nextTurnDistanceMeters: Double = 0.0,
    val nextRoadName: String = "",
    val instructionText: String = "",
    val remainingDistanceMeters: Double = 0.0,
    val remainingDurationSeconds: Double = 0.0,
    val routeProgress: Double = 0.0,
    val offRouteMeters: Double = 0.0,
    val hasMapBackdrop: Boolean = false,
    val mapBackdropOffsetX: Double = 0.0,
    val mapBackdropOffsetY: Double = 0.0,
    val mapBackdropScale: Double = 1.0,
    val mapBackdropTilePx: Double = 512.0,
    val mapBackdropToken: Int = 0,
    val mapHeadingDeg: Double = 0.0,
    val riderHeadingDeg: Double = mapHeadingDeg,
    val isNorthUp: Boolean = false,
    val mapScaleMetersPerPx: Double = 1.8,
    val upcomingPoints: List<NavigationMapPoint> = emptyList(),
    val passedPoints: List<NavigationMapPoint> = emptyList(),
    val hasNextTurnPoint: Boolean = false,
    val nextTurnX: Double = 0.0,
    val nextTurnY: Double = 0.0,
    val hasDestPoint: Boolean = false,
    val destX: Double = 0.0,
    val destY: Double = 0.0,
    val isDemoRoute: Boolean = false,
    val simpleMode: Boolean = false
)

object AmapKeyRedactor {
    fun mask(key: String): String {
        val trimmed = key.trim()
        if (trimmed.isEmpty()) return "(未配置)"
        if (trimmed.length <= 8) return "****"
        return "${trimmed.take(4)}****${trimmed.takeLast(4)}"
    }
}

enum class BackgroundGPSStallReason(
    val rawValue: String,
    val chineseDescription: String
) {
    NO_SYSTEM_CALLBACK("no_system_callback", "无系统定位回调"),
    INVALID_ACCURACY_OVER_65M("invalid_accuracy_over_65m", "持续低精度(acc>65m)"),
    DEGRADED_ACCURACY_FOR_NAV("degraded_accuracy_for_nav", "精度不足导航门槛(35m<acc≤65m)"),
    STALE_FIX_AGE_FOR_NAV("stale_fix_age_for_nav", "持续过期定位(fixAge>5s)")
}

data class BackgroundGPSWatchdogDecision(
    val shouldRestartLocation: Boolean = false,
    val diagnosticLog: String? = null,
    val stallReason: BackgroundGPSStallReason? = null,
    val backoffTier: Int = 0,
    val nextRestartCooldownSec: Double = 0.0,
    val stallDurationSec: Double = 0.0,
    val didRecover: Boolean = false
)

/**
 * Pure, time-injected watchdog state tracking three independent GPS freshness tiers:
 * 1. System callback (`onLocationChanged`)
 * 2. Valid speed/general fix (`0 <= acc <= 65m`)
 * 3. Navigation-usable fix (`0 <= acc <= 35m` and `-1s <= fixAge <= 5s`)
 *
 * Unverified hypothesis note:
 * Background GPS dropout root cause (OS background throttling/suspension vs. temporary sky-view
 * occlusion / baseband re-acquisition) is treated as an unverified hypothesis. This watchdog
 * mitigates prolonged stalls via tiered backoff (`15s` initial threshold -> `45s` -> `90s` restart
 * cooldowns) and resets cleanly upon valid-fix recovery.
 *
 * Exact 1:1 Kotlin port of iOS `BackgroundGPSWatchdogState`.
 */
class BackgroundGPSWatchdogState(
    var stallThresholdSec: Double = 15.0,
    var movingSustainSec: Double = 10.0,
    var restartCooldownSec: Double = 45.0,
    restartBackoffCooldownsSec: List<Double> = DEFAULT_BACKOFF_COOLDOWNS_SEC,
    var diagnosticLogCooldownSec: Double = 15.0
) {
    companion object {
        const val VALID_FIX_MAX_ACCURACY_METERS: Double = 65.0
        const val NAV_USABLE_MAX_ACCURACY_METERS: Double = 35.0
        const val NAV_USABLE_MAX_FIX_AGE_SEC: Double = 5.0
        val DEFAULT_BACKOFF_COOLDOWNS_SEC: List<Double> = listOf(45.0, 90.0)
    }

    var restartBackoffCooldownsSec: List<Double> = if (restartBackoffCooldownsSec.isEmpty()) {
        listOf(maxOf(15.0, restartCooldownSec))
    } else {
        restartBackoffCooldownsSec
    }

    var lastSystemCallbackUptime: Double = 0.0
        private set
    var lastValidFixUptime: Double = 0.0
        private set
    var lastNavUsableFixUptime: Double = 0.0
        private set
    var lastObservedAccuracyMeters: Double? = null
        private set
    var lastObservedFixAgeSec: Double? = null
        private set
    var lastRestartUptime: Double = Double.NEGATIVE_INFINITY
        private set
    var lastDiagnosticLogUptime: Double = Double.NEGATIVE_INFINITY
        private set
    var movingWithoutNavFixSinceUptime: Double? = null
        private set

    var consecutiveRestartCount: Int = 0
        private set
    var backoffTier: Int = 0
        private set

    private var activeStallStartUptime: Double? = null
    private var activeStallWasNavigationMode: Boolean = false
    private var pendingRecoveryDiagnosticLog: String? = null

    val currentRestartCooldownSec: Double
        get() {
            if (consecutiveRestartCount <= 0) return 0.0
            val idx = minOf(consecutiveRestartCount - 1, restartBackoffCooldownsSec.size - 1)
            return maxOf(restartCooldownSec, restartBackoffCooldownsSec[idx])
        }

    fun reset(atNow: Double) {
        lastSystemCallbackUptime = atNow
        lastValidFixUptime = atNow
        lastNavUsableFixUptime = atNow
        lastObservedAccuracyMeters = null
        lastObservedFixAgeSec = null
        lastRestartUptime = Double.NEGATIVE_INFINITY
        movingWithoutNavFixSinceUptime = null
        consecutiveRestartCount = 0
        backoffTier = 0
        activeStallStartUptime = null
        activeStallWasNavigationMode = false
        pendingRecoveryDiagnosticLog = null
    }

    fun recordLocationCallback(
        receivedAtUptime: Double,
        accuracyMeters: Double,
        fixAgeSeconds: Double,
        consumeRecoveryLog: Boolean = false
    ): String? {
        if (!receivedAtUptime.isFinite()) return null
        lastSystemCallbackUptime = maxOf(lastSystemCallbackUptime, receivedAtUptime)
        lastObservedAccuracyMeters = if (accuracyMeters.isFinite()) accuracyMeters else null
        lastObservedFixAgeSec = if (fixAgeSeconds.isFinite()) fixAgeSeconds else null

        val isValidFix = accuracyMeters.isFinite() &&
            accuracyMeters >= 0.0 &&
            accuracyMeters <= VALID_FIX_MAX_ACCURACY_METERS
        if (isValidFix) {
            lastValidFixUptime = maxOf(lastValidFixUptime, receivedAtUptime)
        }

        val isNavUsableFix = accuracyMeters.isFinite() &&
            accuracyMeters >= 0.0 &&
            accuracyMeters <= NAV_USABLE_MAX_ACCURACY_METERS &&
            fixAgeSeconds.isFinite() &&
            fixAgeSeconds >= -1.0 &&
            fixAgeSeconds <= NAV_USABLE_MAX_FIX_AGE_SEC
        if (isNavUsableFix) {
            lastNavUsableFixUptime = maxOf(lastNavUsableFixUptime, receivedAtUptime)
            movingWithoutNavFixSinceUptime = null
        }

        val recovered = if (consecutiveRestartCount > 0 || activeStallStartUptime != null) {
            if (activeStallWasNavigationMode) isNavUsableFix else isValidFix
        } else {
            false
        }

        if (recovered) {
            val priorTier = backoffTier
            val priorRestarts = consecutiveRestartCount
            val stallDur = activeStallStartUptime?.let { maxOf(0.0, receivedAtUptime - it) } ?: 0.0
            consecutiveRestartCount = 0
            backoffTier = 0
            lastRestartUptime = Double.NEGATIVE_INFINITY
            activeStallStartUptime = null
            activeStallWasNavigationMode = false
            val recoveryMsg = String.format(
                Locale.US,
                "定位Watchdog已恢复有效回调（恢复状态=已恢复 | 断流时长=%.1fs | 原退避档位=T%d | 累计重启=%d次 | 注：根因属待验证假设）",
                stallDur,
                priorTier,
                priorRestarts
            )
            pendingRecoveryDiagnosticLog = if (consumeRecoveryLog) null else recoveryMsg
            return recoveryMsg
        }

        return null
    }

    fun evaluate(
        atNow: Double,
        backgroundLocationEnabled: Boolean,
        isLocationUpdating: Boolean,
        isNavigationActive: Boolean,
        isVehicleMoving: Boolean
    ): BackgroundGPSWatchdogDecision {
        if (!atNow.isFinite() || !isLocationUpdating) {
            movingWithoutNavFixSinceUptime = null
            return BackgroundGPSWatchdogDecision(backoffTier = backoffTier)
        }

        if (lastSystemCallbackUptime <= 0.0) lastSystemCallbackUptime = atNow
        if (lastValidFixUptime <= 0.0) lastValidFixUptime = atNow
        if (lastNavUsableFixUptime <= 0.0) lastNavUsableFixUptime = atNow

        pendingRecoveryDiagnosticLog?.let { pending ->
            pendingRecoveryDiagnosticLog = null
            lastDiagnosticLogUptime = atNow
            return BackgroundGPSWatchdogDecision(
                shouldRestartLocation = false,
                diagnosticLog = pending,
                stallReason = null,
                backoffTier = 0,
                nextRestartCooldownSec = 0.0,
                stallDurationSec = 0.0,
                didRecover = true
            )
        }

        // Never restart repeatedly during normal stationary stops.
        if (!isVehicleMoving) {
            movingWithoutNavFixSinceUptime = null
            return BackgroundGPSWatchdogDecision(backoffTier = backoffTier)
        }

        val callbackAge = maxOf(0.0, atNow - lastSystemCallbackUptime)
        val validFixAge = maxOf(0.0, atNow - lastValidFixUptime)
        val navFixAge = maxOf(0.0, atNow - lastNavUsableFixUptime)

        // Mode 1: Active navigation while moving — monitor all three tiers (callback / <=65m valid / <=35m & <=5s nav-usable).
        if (isNavigationActive) {
            if (navFixAge <= stallThresholdSec) {
                movingWithoutNavFixSinceUptime = null
                return BackgroundGPSWatchdogDecision(backoffTier = backoffTier)
            }

            if (movingWithoutNavFixSinceUptime == null) {
                movingWithoutNavFixSinceUptime = atNow
            }
            val movingStalledDur = atNow - (movingWithoutNavFixSinceUptime ?: atNow)
            if (movingStalledDur < movingSustainSec) {
                return BackgroundGPSWatchdogDecision(backoffTier = backoffTier, stallDurationSec = navFixAge)
            }

            if (activeStallStartUptime == null) {
                activeStallStartUptime = maxOf(0.0, atNow - navFixAge)
                activeStallWasNavigationMode = true
            }
            val reason = classifyNavStallReason(
                callbackAge = callbackAge,
                validFixAge = validFixAge
            )
            val requiredCooldown = currentRestartCooldownSec
            val canRestart = consecutiveRestartCount == 0 ||
                !lastRestartUptime.isFinite() ||
                (atNow - lastRestartUptime) >= requiredCooldown
            val canLog = !lastDiagnosticLogUptime.isFinite() || (atNow - lastDiagnosticLogUptime) >= diagnosticLogCooldownSec

            if (canRestart) {
                consecutiveRestartCount += 1
                backoffTier = minOf(consecutiveRestartCount, restartBackoffCooldownsSec.size)
                val nextCooldown = currentRestartCooldownSec
                lastRestartUptime = atNow
                lastDiagnosticLogUptime = atNow
                movingWithoutNavFixSinceUptime = atNow
                val msg = formatDiagnosticMessage(
                    prefix = "导航移动中定位异常，自动重启位置更新",
                    reason = reason,
                    callbackAge = callbackAge,
                    validFixAge = validFixAge,
                    navFixAge = navFixAge,
                    backoffTier = backoffTier,
                    nextCooldownSec = nextCooldown
                )
                return BackgroundGPSWatchdogDecision(
                    shouldRestartLocation = true,
                    diagnosticLog = msg,
                    stallReason = reason,
                    backoffTier = backoffTier,
                    nextRestartCooldownSec = nextCooldown,
                    stallDurationSec = navFixAge
                )
            }

            if (canLog) {
                lastDiagnosticLogUptime = atNow
                val msg = formatDiagnosticMessage(
                    prefix = "导航移动中持续无可用定位（冷却中暂不重启）",
                    reason = reason,
                    callbackAge = callbackAge,
                    validFixAge = validFixAge,
                    navFixAge = navFixAge,
                    backoffTier = backoffTier,
                    nextCooldownSec = requiredCooldown
                )
                return BackgroundGPSWatchdogDecision(
                    shouldRestartLocation = false,
                    diagnosticLog = msg,
                    stallReason = reason,
                    backoffTier = backoffTier,
                    nextRestartCooldownSec = requiredCooldown,
                    stallDurationSec = navFixAge
                )
            }

            return BackgroundGPSWatchdogDecision(
                shouldRestartLocation = false,
                diagnosticLog = null,
                stallReason = reason,
                backoffTier = backoffTier,
                nextRestartCooldownSec = requiredCooldown,
                stallDurationSec = navFixAge
            )
        }

        // Mode 2: Non-navigation background projection/ride while moving — monitor complete system callback stall.
        movingWithoutNavFixSinceUptime = null
        if (!backgroundLocationEnabled || callbackAge <= stallThresholdSec) {
            return BackgroundGPSWatchdogDecision(backoffTier = backoffTier)
        }

        if (activeStallStartUptime == null) {
            activeStallStartUptime = maxOf(0.0, atNow - callbackAge)
            activeStallWasNavigationMode = false
        }
        val requiredCooldown = currentRestartCooldownSec
        val canRestart = consecutiveRestartCount == 0 ||
            !lastRestartUptime.isFinite() ||
            (atNow - lastRestartUptime) >= requiredCooldown
        val canLog = !lastDiagnosticLogUptime.isFinite() || (atNow - lastDiagnosticLogUptime) >= diagnosticLogCooldownSec

        if (!canRestart) {
            var cooldownMsg: String? = null
            if (canLog) {
                lastDiagnosticLogUptime = atNow
                cooldownMsg = String.format(
                    Locale.US,
                    "后台定位持续无回调（断流=%.1fs | 退避档位=T%d 冷却%.0fs中暂不重启 | 状态=断流中 | 注：根因属待验证假设）",
                    callbackAge,
                    backoffTier,
                    requiredCooldown
                )
            }
            return BackgroundGPSWatchdogDecision(
                shouldRestartLocation = false,
                diagnosticLog = cooldownMsg,
                stallReason = BackgroundGPSStallReason.NO_SYSTEM_CALLBACK,
                backoffTier = backoffTier,
                nextRestartCooldownSec = requiredCooldown,
                stallDurationSec = callbackAge
            )
        }

        consecutiveRestartCount += 1
        backoffTier = minOf(consecutiveRestartCount, restartBackoffCooldownsSec.size)
        val nextCooldown = currentRestartCooldownSec
        lastRestartUptime = atNow
        lastDiagnosticLogUptime = atNow
        val msg = String.format(
            Locale.US,
            "后台定位疑似断流（断流=%.1fs 无回调 | 退避档位=T%d 下次冷却=%.0fs | 状态=触发重启 | 注：根因属待验证假设），自动重启位置更新",
            callbackAge,
            backoffTier,
            nextCooldown
        )
        return BackgroundGPSWatchdogDecision(
            shouldRestartLocation = true,
            diagnosticLog = msg,
            stallReason = BackgroundGPSStallReason.NO_SYSTEM_CALLBACK,
            backoffTier = backoffTier,
            nextRestartCooldownSec = nextCooldown,
            stallDurationSec = callbackAge
        )
    }

    private fun classifyNavStallReason(
        callbackAge: Double,
        validFixAge: Double
    ): BackgroundGPSStallReason {
        if (callbackAge > stallThresholdSec) {
            return BackgroundGPSStallReason.NO_SYSTEM_CALLBACK
        }
        if (validFixAge > stallThresholdSec) {
            return BackgroundGPSStallReason.INVALID_ACCURACY_OVER_65M
        }
        val age = lastObservedFixAgeSec
        if (age != null && age > NAV_USABLE_MAX_FIX_AGE_SEC) {
            return BackgroundGPSStallReason.STALE_FIX_AGE_FOR_NAV
        }
        val acc = lastObservedAccuracyMeters
        if (acc != null && acc > NAV_USABLE_MAX_ACCURACY_METERS) {
            return BackgroundGPSStallReason.DEGRADED_ACCURACY_FOR_NAV
        }
        return BackgroundGPSStallReason.STALE_FIX_AGE_FOR_NAV
    }

    private fun formatDiagnosticMessage(
        prefix: String,
        reason: BackgroundGPSStallReason,
        callbackAge: Double,
        validFixAge: Double,
        navFixAge: Double,
        backoffTier: Int,
        nextCooldownSec: Double
    ): String {
        val accStr = lastObservedAccuracyMeters?.let { String.format(Locale.US, "%.1fm", it) } ?: "--"
        val fixAgeStr = lastObservedFixAgeSec?.let { String.format(Locale.US, "%.1fs", it) } ?: "--"
        return String.format(
            Locale.US,
            "%s：原因=%s | 回调=%.1fs前 有效=%.1fs前 导航可用=%.1fs前 | 退避=T%d(%.0fs) | 最近acc=%s fixAge=%s | 注：根因属待验证假设",
            prefix,
            reason.chineseDescription,
            callbackAge,
            validFixAge,
            navFixAge,
            backoffTier,
            nextCooldownSec,
            accStr,
            fixAgeStr
        )
    }
}
