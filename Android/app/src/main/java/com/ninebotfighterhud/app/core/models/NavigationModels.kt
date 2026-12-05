package com.ninebotfighterhud.app.core.models

import android.graphics.Bitmap
import java.util.Locale
import java.util.UUID
import kotlin.math.max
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
    val steps: List<NavStep>
) {
    val fullPolyline: List<GeoCoordinate> = buildList {
        for (step in steps) {
            for (pt in step.polyline) {
                if (lastOrNull() != pt) add(pt)
            }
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
