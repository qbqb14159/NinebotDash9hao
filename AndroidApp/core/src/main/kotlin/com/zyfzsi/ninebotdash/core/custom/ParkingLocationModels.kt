// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.core.custom

import com.zyfzsi.ninebotdash.core.navigation.GeoCoordMath
import com.zyfzsi.ninebotdash.core.navigation.NavigationGeoPoint
import java.net.URLEncoder
import java.util.Locale
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.atan2
import kotlin.math.cos
import kotlin.math.sin
import kotlin.math.sqrt

/**
 * Source of a persisted parking location record (1:1 aligned with iOS `ParkingLocationSource`).
 */
enum class ParkingLocationSource(val rawValue: String, val displayLabel: String) {
    RIDE_ARCHIVE_CONFIRMED("ride_archive_confirmed", "行程归档自动记录"),
    POWER_OFF_CONFIRMED("power_off_confirmed", "熄火断电自动记录"),
    MANUAL_OVERRIDE("manual_override", "手动标记停车位");

    companion object {
        fun fromRaw(raw: String?): ParkingLocationSource? =
            entries.firstOrNull { it.rawValue == raw }
    }
}

/**
 * Trigger events evaluated by [ParkingLocationCaptureEngine].
 * Non-terminal events (`TEMPORARY_DISCONNECT`, `BRIEF_STOP`, `APP_BACKGROUNDED`) are strictly rejected.
 */
enum class ParkingCaptureTrigger(val rawValue: String) {
    RIDE_ARCHIVED("ride_archived"),
    IGNITION_POWER_OFF("ignition_power_off"),
    TEMPORARY_DISCONNECT("temporary_disconnect"),
    BRIEF_STOP("brief_stop"),
    APP_BACKGROUNDED("app_backgrounded");

    val isTerminalTrigger: Boolean
        get() = this == RIDE_ARCHIVED || this == IGNITION_POWER_OFF

    val mappedSource: ParkingLocationSource?
        get() = when (this) {
            RIDE_ARCHIVED -> ParkingLocationSource.RIDE_ARCHIVE_CONFIRMED
            IGNITION_POWER_OFF -> ParkingLocationSource.POWER_OFF_CONFIRMED
            TEMPORARY_DISCONNECT, BRIEF_STOP, APP_BACKGROUNDED -> null
        }
}

/**
 * GPS fix sample used for indoor-drift cross-checks before recording a parking spot.
 */
data class ParkingCaptureFixSample(
    val latitude: Double,
    val longitude: Double,
    val horizontalAccuracyMeters: Double,
    val timestamp: Double,
    val speedKmh: Double? = null
)

/**
 * Candidate parking event submitted to [ParkingLocationCaptureEngine.evaluate].
 */
data class ParkingCaptureCandidate(
    val vehicleKey: String,
    val vehicleName: String? = null,
    val latitude: Double,
    val longitude: Double,
    val horizontalAccuracyMeters: Double?,
    val capturedAt: Double,
    val fixTimestamp: Double,
    val tripId: String? = null,
    val tripDistanceMeters: Double? = null,
    val tripDurationSec: Double? = null,
    val speedKmh: Double? = null,
    val previousSample: ParkingCaptureFixSample? = null
)

/**
 * Persisted parking location for a specific vehicle key.
 * Stored strictly locally (NEVER exported into cloud sync or `.ndtrips.json` backups).
 */
data class ParkingLocationRecord(
    val vehicleKey: String,
    val vehicleName: String? = null,
    val latitudeWGS84: Double,
    val longitudeWGS84: Double,
    val horizontalAccuracyMeters: Double,
    val parkedAt: Double,
    val source: ParkingLocationSource,
    val isUncertain: Boolean,
    val sourceTripId: String? = null,
    val note: String? = null
) {
    val isValidCoordinate: Boolean
        get() = ParkingLocationCaptureEngine.isValidCoordinate(latitudeWGS84, longitudeWGS84)

    val gcj02Coordinate: NavigationGeoPoint
        get() = GeoCoordMath.wgs84ToGcj02(NavigationGeoPoint(latitudeWGS84, longitudeWGS84))

    fun ageSeconds(now: Double): Double = maxOf(0.0, now - parkedAt)
}

/**
 * Configurable thresholds for [ParkingLocationCaptureEngine].
 */
data class ParkingLocationSettings(
    val autoRecordEnabled: Boolean = true,
    val maxAcceptableAccuracyMeters: Double = 65.0,
    val uncertaintyThresholdMeters: Double = 35.0,
    val maxFixAgeSec: Double = 120.0,
    val minTripDistanceMeters: Double = 50.0,
    val minTripDurationSec: Double = 15.0
)

enum class ParkingCaptureRejectionReason(val rawValue: String) {
    AUTO_RECORD_DISABLED("auto_record_disabled"),
    NON_TERMINAL_TRIGGER("non_terminal_trigger"),
    INVALID_COORDINATE("invalid_coordinate"),
    MISSING_ACCURACY("missing_accuracy"),
    STALE_FIX("stale_fix"),
    POOR_ACCURACY("poor_accuracy"),
    INDOOR_DRIFT("indoor_drift"),
    SHORT_TRIP("short_trip"),
    VEHICLE_STILL_MOVING("vehicle_still_moving")
}

sealed class ParkingCaptureDecision {
    data class Accepted(val record: ParkingLocationRecord) : ParkingCaptureDecision()
    data class Rejected(val reason: ParkingCaptureRejectionReason) : ParkingCaptureDecision()
}

data class ParkingFinderMetrics(
    val distanceMeters: Double,
    val bearingDegrees: Double,
    val cardinalDirection: String
)

/**
 * Fail-closed storage health state for `ParkingLocationStore`.
 */
sealed class ParkingLocationStorageState {
    data object Healthy : ParkingLocationStorageState()
    data class ReadFailed(val reason: String) : ParkingLocationStorageState()
    data class Corrupted(val reason: String) : ParkingLocationStorageState()

    val isHealthy: Boolean get() = this is Healthy
}

/**
 * Pure Kotlin parking location capture, drift-rejection, and finder-metrics engine.
 * 1:1 aligned with iOS `ParkingLocationCaptureEngine`.
 */
object ParkingLocationCaptureEngine {
    const val DEFAULT_VEHICLE_KEY: String = "DEFAULT"
    const val MAX_STATIONARY_SPEED_KMH: Double = 5.0

    fun normalizeVehicleKey(raw: String?): String {
        val trimmed = raw?.trim()?.uppercase(Locale.US).orEmpty()
        return if (trimmed.isEmpty()) DEFAULT_VEHICLE_KEY else trimmed
    }

    fun isValidCoordinate(latitude: Double, longitude: Double): Boolean {
        if (!latitude.isFinite() || !longitude.isFinite()) return false
        if (latitude < -90.0 || latitude > 90.0 || longitude < -180.0 || longitude > 180.0) return false
        if (abs(latitude) < 1e-6 && abs(longitude) < 1e-6) return false
        return true
    }

    fun evaluate(
        trigger: ParkingCaptureTrigger,
        candidate: ParkingCaptureCandidate,
        settings: ParkingLocationSettings = ParkingLocationSettings(),
        now: Double = candidate.capturedAt
    ): ParkingCaptureDecision {
        if (!settings.autoRecordEnabled) {
            return ParkingCaptureDecision.Rejected(ParkingCaptureRejectionReason.AUTO_RECORD_DISABLED)
        }
        val mappedSource = trigger.mappedSource
            ?: return ParkingCaptureDecision.Rejected(ParkingCaptureRejectionReason.NON_TERMINAL_TRIGGER)

        if (!isValidCoordinate(candidate.latitude, candidate.longitude)) {
            return ParkingCaptureDecision.Rejected(ParkingCaptureRejectionReason.INVALID_COORDINATE)
        }
        val accuracy = candidate.horizontalAccuracyMeters
        if (accuracy == null || !accuracy.isFinite() || accuracy < 0.0) {
            return ParkingCaptureDecision.Rejected(ParkingCaptureRejectionReason.MISSING_ACCURACY)
        }
        if (!candidate.capturedAt.isFinite() || !candidate.fixTimestamp.isFinite() || !now.isFinite()) {
            return ParkingCaptureDecision.Rejected(ParkingCaptureRejectionReason.STALE_FIX)
        }
        val fixAge = candidate.capturedAt - candidate.fixTimestamp
        if (fixAge < -5.0 || fixAge > settings.maxFixAgeSec) {
            return ParkingCaptureDecision.Rejected(ParkingCaptureRejectionReason.STALE_FIX)
        }
        if (accuracy > settings.maxAcceptableAccuracyMeters) {
            return ParkingCaptureDecision.Rejected(ParkingCaptureRejectionReason.POOR_ACCURACY)
        }
        if (trigger == ParkingCaptureTrigger.RIDE_ARCHIVED) {
            val dist = candidate.tripDistanceMeters
            val dur = candidate.tripDurationSec
            if ((dist != null && dist < settings.minTripDistanceMeters) ||
                (dur != null && dur < settings.minTripDurationSec)
            ) {
                return ParkingCaptureDecision.Rejected(ParkingCaptureRejectionReason.SHORT_TRIP)
            }
        }
        if (trigger == ParkingCaptureTrigger.IGNITION_POWER_OFF) {
            val spd = candidate.speedKmh
            if (spd != null && spd.isFinite() && spd > MAX_STATIONARY_SPEED_KMH) {
                return ParkingCaptureDecision.Rejected(ParkingCaptureRejectionReason.VEHICLE_STILL_MOVING)
            }
        }
        val prev = candidate.previousSample
        if (prev != null) {
            val currentSample = ParkingCaptureFixSample(
                latitude = candidate.latitude,
                longitude = candidate.longitude,
                horizontalAccuracyMeters = accuracy,
                timestamp = candidate.fixTimestamp,
                speedKmh = candidate.speedKmh
            )
            if (isIndoorDrift(prev = prev, current = currentSample)) {
                return ParkingCaptureDecision.Rejected(ParkingCaptureRejectionReason.INDOOR_DRIFT)
            }
        }

        val normalizedKey = normalizeVehicleKey(candidate.vehicleKey)
        val record = ParkingLocationRecord(
            vehicleKey = normalizedKey,
            vehicleName = candidate.vehicleName?.trim()?.takeIf { it.isNotEmpty() },
            latitudeWGS84 = candidate.latitude,
            longitudeWGS84 = candidate.longitude,
            horizontalAccuracyMeters = accuracy,
            parkedAt = candidate.capturedAt,
            source = mappedSource,
            isUncertain = accuracy > settings.uncertaintyThresholdMeters,
            sourceTripId = candidate.tripId?.trim()?.takeIf { it.isNotEmpty() },
            note = null
        )
        return ParkingCaptureDecision.Accepted(record)
    }

    /**
     * Detects stationary indoor GPS multipath drift jumps:
     * when both samples are near-stationary (`speed <= 2.5 km/h`) within `0 < dt <= 45s`,
     * rejects sudden jumps (`>= 35m` at implied `>= 4.0 m/s`, or `>= 60m`, or accuracy blowup `>= 2.2x` with `>= 25m` jump).
     */
    fun isIndoorDrift(
        prev: ParkingCaptureFixSample,
        current: ParkingCaptureFixSample
    ): Boolean {
        if (!isValidCoordinate(prev.latitude, prev.longitude) ||
            !isValidCoordinate(current.latitude, current.longitude)
        ) {
            return false
        }
        val prevSpd = prev.speedKmh ?: 0.0
        val currSpd = current.speedKmh ?: 0.0
        if (!prevSpd.isFinite() || !currSpd.isFinite()) return false
        if (prevSpd > 2.5 || currSpd > 2.5) return false

        val dt = current.timestamp - prev.timestamp
        if (!dt.isFinite() || dt <= 0.0 || dt > 45.0) return false

        val jumpMeters = haversineMeters(prev.latitude, prev.longitude, current.latitude, current.longitude)
        val impliedSpeedMps = jumpMeters / dt
        if (jumpMeters >= 35.0 && impliedSpeedMps >= 4.0) return true
        if (jumpMeters >= 60.0) return true
        if (prev.horizontalAccuracyMeters.isFinite() &&
            prev.horizontalAccuracyMeters > 0.0 &&
            current.horizontalAccuracyMeters.isFinite() &&
            current.horizontalAccuracyMeters >= prev.horizontalAccuracyMeters * 2.2 &&
            jumpMeters >= 25.0
        ) {
            return true
        }
        return false
    }

    fun finderMetrics(
        fromLat: Double,
        fromLon: Double,
        toLat: Double,
        toLon: Double
    ): ParkingFinderMetrics? {
        if (!isValidCoordinate(fromLat, fromLon) || !isValidCoordinate(toLat, toLon)) return null
        val dist = haversineMeters(fromLat, fromLon, toLat, toLon)
        val bearing = bearingDegrees(fromLat, fromLon, toLat, toLon)
        return ParkingFinderMetrics(
            distanceMeters = dist,
            bearingDegrees = bearing,
            cardinalDirection = cardinalDirection(bearing)
        )
    }

    fun haversineMeters(lat1: Double, lon1: Double, lat2: Double, lon2: Double): Double {
        val r = 6371000.0
        val dLat = (lat2 - lat1) * PI / 180.0
        val dLon = (lon2 - lon1) * PI / 180.0
        val radLat1 = lat1 * PI / 180.0
        val radLat2 = lat2 * PI / 180.0
        val a = sin(dLat / 2.0) * sin(dLat / 2.0) +
            cos(radLat1) * cos(radLat2) * sin(dLon / 2.0) * sin(dLon / 2.0)
        val c = 2.0 * atan2(sqrt(a), sqrt(maxOf(0.0, 1.0 - a)))
        return r * c
    }

    fun bearingDegrees(lat1: Double, lon1: Double, lat2: Double, lon2: Double): Double {
        val phi1 = lat1 * PI / 180.0
        val phi2 = lat2 * PI / 180.0
        val dLambda = (lon2 - lon1) * PI / 180.0
        val y = sin(dLambda) * cos(phi2)
        val x = cos(phi1) * sin(phi2) - sin(phi1) * cos(phi2) * cos(dLambda)
        val deg = atan2(y, x) * 180.0 / PI
        return (deg + 360.0) % 360.0
    }

    fun cardinalDirection(bearingDegrees: Double): String {
        val norm = ((bearingDegrees % 360.0) + 360.0) % 360.0
        return when {
            norm < 22.5 || norm >= 337.5 -> "正北"
            norm < 67.5 -> "东北"
            norm < 112.5 -> "正东"
            norm < 157.5 -> "东南"
            norm < 202.5 -> "正南"
            norm < 247.5 -> "西南"
            norm < 292.5 -> "正西"
            else -> "西北"
        }
    }

    /**
     * Builds an Android Amap walking navigation URI using GCJ-02 coordinates (`dev=0`, `t=2` walking).
     */
    fun amapWalkingUri(record: ParkingLocationRecord, label: String? = null): String {
        val gcj = record.gcj02Coordinate
        val name = (label ?: record.vehicleName ?: "我的停车位置").trim().ifEmpty { "我的停车位置" }
        val encodedName = URLEncoder.encode(name, "UTF-8")
        return String.format(
            Locale.US,
            "androidamap://route/plan/?sourceApplication=NinebotDash9hao&dlat=%.6f&dlon=%.6f&dname=%s&dev=0&t=2",
            gcj.latitude,
            gcj.longitude,
            encodedName
        )
    }

    /**
     * Builds a standard Android `geo:` fallback URI when Amap is not installed.
     */
    fun geoFallbackUri(record: ParkingLocationRecord, label: String? = null): String {
        val name = (label ?: record.vehicleName ?: "我的停车位置").trim().ifEmpty { "我的停车位置" }
        val encodedName = URLEncoder.encode(name, "UTF-8")
        return String.format(
            Locale.US,
            "geo:%.6f,%.6f?q=%.6f,%.6f(%s)",
            record.latitudeWGS84,
            record.longitudeWGS84,
            record.latitudeWGS84,
            record.longitudeWGS84,
            encodedName
        )
    }
}
