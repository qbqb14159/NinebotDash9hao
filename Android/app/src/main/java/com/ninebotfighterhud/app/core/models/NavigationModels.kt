package com.ninebotfighterhud.app.core.models

import android.graphics.Bitmap
import java.util.Locale
import java.util.UUID
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/** 经纬度坐标（明确区分 WGS-84 与 GCJ-02） */
data class GeoCoordinate(
    val latitude: Double,
    val longitude: Double
) {
    val isValid: Boolean
        get() = latitude in -90.0..90.0 && longitude in -180.0..180.0 && !(latitude == 0.0 && longitude == 0.0)

    val amapString: String
        get() = String.format(Locale.US, "%.6f,%.6f", longitude, latitude)
}

enum class ManeuverType(val rawValue: String, val chineseVerb: String) {
    STRAIGHT("straight", "直行"),
    TURN_LEFT("turnLeft", "左转"),
    TURN_RIGHT("turnRight", "右转"),
    SLIGHT_LEFT("slightLeft", "左前方"),
    SLIGHT_RIGHT("slightRight", "右前方"),
    SHARP_LEFT("sharpLeft", "左后转"),
    SHARP_RIGHT("sharpRight", "右后转"),
    U_TURN("uTurn", "掉头"),
    ROUNDABOUT("roundabout", "进环岛"),
    EXIT_ROUNDABOUT("exitRoundabout", "驶出环岛"),
    DESTINATION("destination", "到达终点"),
    FREE_CRUISE("freeCruise", "自由巡航");

    companion object {
        fun fromAmapAction(action: String, instruction: String = ""): ManeuverType {
            val text = action.ifEmpty { instruction }
            return when {
                text.contains("到达") || text.contains("终点") -> DESTINATION
                text.contains("掉头") || text.contains("调头") -> U_TURN
                text.contains("驶出环岛") || text.contains("出环岛") -> EXIT_ROUNDABOUT
                text.contains("环岛") -> ROUNDABOUT
                text.contains("左后") -> SHARP_LEFT
                text.contains("右后") -> SHARP_RIGHT
                text.contains("左前") || text.contains("靠左") || text.contains("偏左") -> SLIGHT_LEFT
                text.contains("右前") || text.contains("靠右") || text.contains("偏右") -> SLIGHT_RIGHT
                text.contains("左转") || text.contains("向左") -> TURN_LEFT
                text.contains("右转") || text.contains("向右") -> TURN_RIGHT
                else -> STRAIGHT
            }
        }
    }
}

data class NavStep(
    val instruction: String,
    val roadName: String,
    val action: String,
    val maneuver: ManeuverType,
    val distanceMeters: Double,
    val durationSeconds: Double,
    val polyline: List<GeoCoordinate>
)

data class NavRoute(
    val destinationName: String,
    val destination: GeoCoordinate,
    val mode: CyclingRouteMode,
    val totalDistanceMeters: Double,
    val totalDurationSeconds: Double,
    val steps: List<NavStep>,
    val strategyLabel: String = "",
    val trafficLightsCount: Int? = null,
    val viaRoads: List<String> = extractMajorViaRoads(steps)
) {
    val viaRoadsSummary: String
        get() = viaRoads.joinToString(" → ")

    val fullPolyline: List<GeoCoordinate> = buildList {
        for (step in steps) {
            for (pt in step.polyline) {
                if (lastOrNull() != pt) add(pt)
            }
        }
    }

    /** 将整条路线降采样为不超过 `maxPoints` 个点（保留首尾），用于出发前矢量路线对比图 */
    fun sampledOverviewPoints(maxPoints: Int = 140): List<GeoCoordinate> {
        val cap = max(8, maxPoints)
        if (fullPolyline.size <= cap) return fullPolyline
        val out = ArrayList<GeoCoordinate>(cap)
        val denom = (cap - 1).toDouble()
        val maxIdx = (fullPolyline.size - 1).toDouble()
        for (i in 0 until cap) {
            val idx = min(fullPolyline.size - 1, ((i.toDouble() / denom) * maxIdx).roundToInt())
            out.add(fullPolyline[idx])
        }
        return out
    }

    companion object {
        /** 提取路线中累计距离最长的最多 `limit` 条有名道路，并按首次出现顺序返回 */
        fun extractMajorViaRoads(steps: List<NavStep>, limit: Int = 3): List<String> {
            if (limit <= 0 || steps.isEmpty()) return emptyList()
            val totals = HashMap<String, Double>()
            val firstOrder = HashMap<String, Int>()
            steps.forEachIndexed { idx, step ->
                val name = step.roadName.trim()
                if (name.isEmpty() || name == "无名道路" || name == "内部道路" || name == "无名路") {
                    return@forEachIndexed
                }
                totals[name] = (totals[name] ?: 0.0) + max(0.0, step.distanceMeters)
                if (!firstOrder.containsKey(name)) {
                    firstOrder[name] = idx
                }
            }
            val ranked = totals.entries.sortedWith { lhs, rhs ->
                if (abs(lhs.value - rhs.value) > 1.0) {
                    rhs.value.compareTo(lhs.value)
                } else {
                    (firstOrder[lhs.key] ?: 0).compareTo(firstOrder[rhs.key] ?: 0)
                }
            }
            return ranked.take(limit)
                .sortedBy { firstOrder[it.key] ?: 0 }
                .map { it.key }
        }

        /** 为 1~3 条候选路线分配简洁、不重复的中文对比标签 */
        fun assignCandidateLabels(routes: List<NavRoute>): List<String> {
            if (routes.isEmpty()) return emptyList()
            val minDuration = routes.minOf { it.totalDurationSeconds }
            val minDistance = routes.minOf { it.totalDistanceMeters }
            val lightValues = routes.mapNotNull { it.trafficLightsCount }
            val minLights = if (lightValues.size >= 2) lightValues.minOrNull() else null

            val labels = ArrayList<String>(routes.size)
            val usedTags = HashSet<String>()

            routes.forEachIndexed { idx, route ->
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

data class POITip(
    val id: String,
    val name: String,
    val district: String,
    val address: String,
    val location: GeoCoordinate
)

data class RecentDestination(
    val id: String = UUID.randomUUID().toString(),
    val name: String,
    val address: String,
    val location: GeoCoordinate,
    val lastUsedAtMillis: Long = System.currentTimeMillis()
)

data class NavHUDState(
    val isNavigating: Boolean = false,
    val maneuver: ManeuverType = ManeuverType.FREE_CRUISE,
    val distanceToTurnMeters: Double = 0.0,
    val roadName: String = "",
    val actionText: String = "",
    val remainingDistanceMeters: Double = 0.0,
    val remainingDurationSeconds: Double = 0.0,
    val isOffRoute: Boolean = false,
    val isWeakNetwork: Boolean = false,
    val currentLocationGCJ02: GeoCoordinate? = null,
    val matchedLocationGCJ02: GeoCoordinate? = null,
    val isLocationSnapped: Boolean = false,
    val upcomingPolylineGCJ02: List<GeoCoordinate> = emptyList(),
    val mapSnapshotBitmap: Bitmap? = null,
    val mapCenterGCJ02: GeoCoordinate? = null,
    val mapMetersPerPixel: Double = 1.2,
    val mapSafePanRadiusMeters: Double = 0.0
) {
    val formattedTurnDistance: String
        get() {
            val d = if (distanceToTurnMeters.isFinite()) distanceToTurnMeters else 0.0
            return when {
                d < 10.0 -> "前方"
                d < 1000.0 -> {
                    val rounded = ((d / 5.0).roundToInt()) * 5
                    "${max(5, rounded)}米"
                }
                else -> String.format(Locale.US, "%.1f公里", d / 1000.0)
            }
        }

    val formattedRemainingDistance: String
        get() {
            val d = if (remainingDistanceMeters.isFinite()) max(0.0, remainingDistanceMeters) else 0.0
            return if (d < 1000.0) {
                "余 ${d.roundToInt()}m"
            } else {
                String.format(Locale.US, "余 %.1fkm", d / 1000.0)
            }
        }

    val formattedETA: String
        get() {
            val sec = if (remainingDurationSeconds.isFinite()) max(0.0, remainingDurationSeconds) else 0.0
            val minutes = max(1, (sec / 60.0).roundToInt())
            return if (minutes < 60) {
                "约${minutes}分"
            } else {
                val h = minutes / 60
                val m = minutes % 60
                if (m == 0) "约${h}小时" else "约${h}时${m}分"
            }
        }

    companion object {
        fun freeCruise(): NavHUDState = NavHUDState(isNavigating = false, maneuver = ManeuverType.FREE_CRUISE)
    }
}
