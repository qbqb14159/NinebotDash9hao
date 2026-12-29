// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.core.custom

import com.zyfzsi.ninebotdash.core.battery.BatteryChemistry
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.asin
import kotlin.math.cos
import kotlin.math.roundToLong
import kotlin.math.sin
import kotlin.math.sqrt

/**
 * Pure-JVM geo helpers for offline Ride V3 analytics (1:1 with `TripGeoMath`).
 */
object RideAnalyticsGeoMath {
    private const val EARTH_RADIUS_METERS = 6_371_000.0

    fun isValidCoordinate(latitude: Double, longitude: Double): Boolean {
        if (!latitude.isFinite() || !longitude.isFinite()) return false
        if (latitude < -90.0 || latitude > 90.0 || longitude < -180.0 || longitude > 180.0) return false
        if (abs(latitude) < 1e-6 && abs(longitude) < 1e-6) return false
        return true
    }

    fun haversineMeters(lat1: Double, lon1: Double, lat2: Double, lon2: Double): Double {
        if (!isValidCoordinate(lat1, lon1) || !isValidCoordinate(lat2, lon2)) return 0.0
        val dLat = (lat2 - lat1) * PI / 180.0
        val dLon = (lon2 - lon1) * PI / 180.0
        val a = sin(dLat * 0.5) * sin(dLat * 0.5) +
            cos(lat1 * PI / 180.0) * cos(lat2 * PI / 180.0) *
            sin(dLon * 0.5) * sin(dLon * 0.5)
        val c = 2.0 * asin(sqrt(a.coerceIn(0.0, 1.0)))
        return EARTH_RADIUS_METERS * c
    }
}

/**
 * Pure-JVM stable device ID validator matching Android `CustomRideSessionHub.isValidStableDeviceId`
 * (accepts both standard UUIDs and Android BLE MAC addresses; strictly rejects mutable names).
 */
object RideAnalyticsDeviceId {
    private val MAC_REGEX = Regex("^([0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}$")
    private val UUID_REGEX = Regex("^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}$")

    fun isValidStableDeviceUUID(deviceId: String?): Boolean {
        val raw = deviceId?.trim() ?: return false
        if (raw.isEmpty()) return false
        return MAC_REGEX.matches(raw) || UUID_REGEX.matches(raw)
    }

    fun nominalVoltageForSpec(cellCount: Int, chemistry: BatteryChemistry): Double? {
        if (cellCount !in 6..36) return null
        val perCellNominal = when (chemistry) {
            BatteryChemistry.LFP -> 3.2
            BatteryChemistry.TERNARY_LITHIUM -> 3.65
            BatteryChemistry.LEAD_ACID -> 2.0
        }
        val rawNominal = cellCount.toDouble() * perCellNominal
        val standardTiers = listOf(36.0, 48.0, 60.0, 72.0, 84.0, 96.0, 108.0, 120.0)
        val nearest = standardTiers.minByOrNull { abs(it - rawNominal) }
        if (nearest != null && abs(nearest - rawNominal) <= 8.0) {
            return nearest
        }
        return rawNominal.roundToLong().toDouble()
    }
}

/**
 * Pure-JVM mirror of `CustomBatteryProfileTarget` for `:core` battery snapshot resolution.
 */
sealed class RideBatteryProfileTarget {
    data class OnlineBMS(val deviceUUID: String) : RideBatteryProfileTarget()
    data class OnlineVehicleBLE(val deviceUUID: String) : RideBatteryProfileTarget()
    data class OfflinePreferredBMS(val deviceUUID: String) : RideBatteryProfileTarget()
    data object GlobalDefault : RideBatteryProfileTarget()

    val deviceUUIDOrNull: String?
        get() = when (this) {
            is OnlineBMS -> deviceUUID
            is OnlineVehicleBLE -> deviceUUID
            is OfflinePreferredBMS -> deviceUUID
            GlobalDefault -> null
        }

    val isOnline: Boolean
        get() = this is OnlineBMS || this is OnlineVehicleBLE
}

/**
 * Pure-JVM track point model mirroring `TripTrackPoint` (V1/V2 schema zero-change).
 */
data class RideAnalyticsTrackPoint(
    val timestamp: Double,
    val latitude: Double = 0.0,
    val longitude: Double = 0.0,
    val altitudeMeters: Double = 0.0,
    val speedKmh: Double = 0.0,
    val powerWatts: Double? = null,
    val voltageV: Double? = null,
    val currentA: Double? = null,
    val socPercent: Int? = null,
    val cellDeltaMv: Int? = null,
    val maxCellTempC: Double? = null,
    val mosTempC: Double? = null,
    val frontTireBar: Double? = null,
    val rearTireBar: Double? = null,
    val gearRaw: Int? = null,
    val cellDeltaSampleTimestamp: Double? = null,
    val horizontalAccuracyMeters: Double? = null
) {
    val hasValidCoordinate: Boolean get() = RideAnalyticsGeoMath.isValidCoordinate(latitude, longitude)
    val hasValidSpeed: Boolean get() = speedKmh.isFinite() && speedKmh >= 0.0
    val hasValidAltitude: Boolean get() = hasValidCoordinate && altitudeMeters.isFinite() && abs(altitudeMeters) > 0.01
}

/**
 * Pure-JVM summary model mirroring `CustomTripArchiveSummary` (V1/V2 schema zero-change).
 */
data class RideAnalyticsSummary(
    val id: String = "trip",
    val startedAt: Double = 0.0,
    val endedAt: Double = 0.0,
    val durationSec: Double = 0.0,
    val distanceKm: Double = 0.0,
    val avgSpeedKmh: Double = 0.0,
    val maxSpeedKmh: Double = 0.0,
    val consumedWh: Double = 0.0,
    val regenWh: Double = 0.0,
    val avgWhPerKm: Double? = null,
    val peakPowerWatts: Double = 0.0,
    val peakRegenWatts: Double = 0.0,
    val maxCellDeltaMv: Int? = null,
    val maxCellTempC: Double? = null,
    val maxMosTempC: Double? = null,
    val archiveReason: String = "manual",
    val schemaVersion: Int? = null,
    val movingDurationSec: Double? = null,
    val movingAvgSpeedKmh: Double? = null,
    val elevationGainMeters: Double? = null,
    val elevationLossMeters: Double? = null,
    val startSocPercent: Int? = null,
    val endSocPercent: Int? = null,
    val startVoltageV: Double? = null,
    val endVoltageV: Double? = null,
    val peakDischargeCurrentA: Double? = null,
    val peakChargeCurrentA: Double? = null,
    val minFrontTireBar: Double? = null,
    val minRearTireBar: Double? = null,
    val bmsConsumedAhDelta: Double? = null,
    val weatherText: String? = null,
    val ambientTempC: Double? = null,
    val note: String? = null,
    val updatedAt: Double? = null
)

/**
 * Pure-JVM recorded trip container mirroring `RecordedTrip`.
 */
data class RideAnalyticsTrip(
    val summary: RideAnalyticsSummary,
    val trackPoints: List<RideAnalyticsTrackPoint> = emptyList(),
    val segmentStartIndices: Set<Int> = emptySet()
) {
    val id: String get() = summary.id
}

/**
 * Pure-JVM mirror of `CustomBatteryPackProfile` for `:core` battery analytics & Sidecar resolution.
 */
data class RideAnalyticsBatteryPackProfile(
    val nominalVoltageV: Double? = null,
    val chemistry: BatteryChemistry? = null,
    val cellCount: Int? = null,
    val capacityAh: Double? = null,
    val isUserConfirmed: Boolean = false
) {
    val sanitizedCapacityAh: Double?
        get() = capacityAh?.takeIf { it.isFinite() && it in 5.0..300.0 }

    val sanitizedNominalVoltageV: Double?
        get() = nominalVoltageV?.takeIf { it.isFinite() && it in 24.0..120.0 }

    val sanitizedCellCount: Int?
        get() = cellCount?.takeIf { it in 6..36 }

    val effectiveNominalVoltageV: Double?
        get() {
            sanitizedNominalVoltageV?.let { return it }
            val chem = chemistry
            val cells = sanitizedCellCount
            if (chem != null && cells != null) {
                return RideAnalyticsDeviceId.nominalVoltageForSpec(cells, chem)
            }
            return null
        }

    val effectivePackWh: Double?
        get() {
            val ah = sanitizedCapacityAh ?: return null
            val v = effectiveNominalVoltageV ?: return null
            if (ah <= 1.0 || v < 24.0) return null
            return ah * v
        }
}
