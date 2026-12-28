// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.core.custom

import java.util.UUID
import kotlin.math.max
import kotlin.math.min

// MARK: - Manual Marker Models (1:1 parity with iOS TripManualMarkerStore.swift)

enum class TripManualMarkerKind(
    val rawValue: String,
    val displayName: String
) {
    GENERAL("general", "普通标记"),
    ROAD_HAZARD("road_hazard", "路况异常"),
    VEHICLE_ANOMALY("vehicle_anomaly", "车辆异常"),
    TEST_START("test_start", "测试起点"),
    TEST_END("test_end", "测试终点"),
    SCENIC("scenic", "风景地点");

    val label: String get() = displayName

    companion object {
        fun fromRaw(raw: String?): TripManualMarkerKind =
            entries.firstOrNull { it.rawValue == raw } ?: GENERAL

        fun fromRawValue(raw: String?): TripManualMarkerKind? =
            entries.firstOrNull { it.rawValue == raw }
    }
}

sealed class TripManualMarkerStorageState {
    data object Healthy : TripManualMarkerStorageState()
    data class ReadFailed(val detail: String) : TripManualMarkerStorageState()
    data class Corrupted(val detail: String) : TripManualMarkerStorageState()

    val isHealthy: Boolean
        get() = this is Healthy
}

sealed class TripManualMarkerStoreException(
    override val message: String
) : Exception(message) {
    class StorageReadFailed(val detail: String) :
        TripManualMarkerStoreException("手动打点文件读取失败，已阻止覆盖原文件：$detail")

    class StorageCorrupted(val detail: String) :
        TripManualMarkerStoreException("手动打点文件已损坏，已阻止覆盖原文件：$detail")

    class PersistenceFailed(val detail: String) :
        TripManualMarkerStoreException("手动打点保存失败：$detail")

    class InvalidInput(val detail: String) :
        TripManualMarkerStoreException("无效的打点参数：$detail")

    class Debounced :
        TripManualMarkerStoreException("操作过快，已防抖忽略")

    class MarkerNotFound(val markerId: String) :
        TripManualMarkerStoreException("未找到指定打点记录（${markerId.take(8)}）")
}

/**
 * A manual timestamped marker associated with a live ride session and/or archived trip.
 *
 * Invariants:
 * - When GPS is unavailable or invalid, `latitude` and `longitude` are strictly `null`
 *   (never `(0, 0)` or fabricated coordinates).
 * - Telemetry snapshot fields capture only valid finite readings at the moment of marking.
 */
data class TripManualMarker(
    val id: String = UUID.randomUUID().toString(),
    val tripId: String? = null,
    val rideSessionId: String? = null,
    val timestamp: Double,
    val kind: TripManualMarkerKind = TripManualMarkerKind.GENERAL,
    val elapsedSec: Double? = null,
    val latitude: Double? = null,
    val longitude: Double? = null,
    val altitudeMeters: Double? = null,
    val speedKmh: Double? = null,
    val powerWatts: Double? = null,
    val currentA: Double? = null,
    val voltageV: Double? = null,
    val socPercent: Int? = null,
    val note: String? = null,
    val isHistoricalManual: Boolean = false,
    val isUnassignedFromRevert: Boolean = false,
    val createdAt: Double = timestamp,
    val updatedAt: Double = createdAt
) {
    val hasValidCoordinate: Boolean
        get() = latitude != null && longitude != null &&
            RideAnalyticsGeoMath.isValidCoordinate(latitude, longitude)

    val isUnassigned: Boolean
        get() = tripId.isNullOrBlank() && rideSessionId.isNullOrBlank()

    companion object {
        fun createSanitized(
            id: String = UUID.randomUUID().toString(),
            tripId: String? = null,
            rideSessionId: String? = null,
            kind: TripManualMarkerKind = TripManualMarkerKind.GENERAL,
            timestamp: Double,
            createdAt: Double = timestamp,
            elapsedSec: Double? = null,
            latitude: Double? = null,
            longitude: Double? = null,
            altitudeMeters: Double? = null,
            speedKmh: Double? = null,
            powerWatts: Double? = null,
            currentA: Double? = null,
            voltageV: Double? = null,
            socPercent: Int? = null,
            note: String? = null,
            isHistoricalManual: Boolean = false,
            isUnassignedFromRevert: Boolean = false,
            updatedAt: Double? = null
        ): TripManualMarker {
            val cleanTripId = tripId?.trim()?.takeIf { it.isNotEmpty() }
            val cleanSessionId = rideSessionId?.trim()?.takeIf { it.isNotEmpty() }
            val safeTs = if (timestamp.isFinite()) timestamp else 0.0
            val safeCreatedAt = if (createdAt.isFinite()) createdAt else safeTs
            val safeElapsed = elapsedSec?.takeIf { it.isFinite() && it >= 0.0 }
            val validCoord = latitude != null && longitude != null &&
                RideAnalyticsGeoMath.isValidCoordinate(latitude, longitude)
            val cleanNote = note?.trim()?.takeIf { it.isNotEmpty() }
            val safeUpdatedAt = updatedAt?.takeIf { it.isFinite() } ?: safeCreatedAt

            return TripManualMarker(
                id = id,
                tripId = cleanTripId,
                rideSessionId = cleanSessionId,
                timestamp = safeTs,
                kind = kind,
                elapsedSec = safeElapsed,
                latitude = if (validCoord) latitude else null,
                longitude = if (validCoord) longitude else null,
                altitudeMeters = if (validCoord) altitudeMeters?.takeIf { it.isFinite() } else null,
                speedKmh = speedKmh?.takeIf { it.isFinite() && it >= 0.0 },
                powerWatts = powerWatts?.takeIf { it.isFinite() },
                currentA = currentA?.takeIf { it.isFinite() },
                voltageV = voltageV?.takeIf { it.isFinite() && it > 0.0 },
                socPercent = socPercent?.takeIf { it in 0..100 },
                note = cleanNote,
                isHistoricalManual = isHistoricalManual,
                isUnassignedFromRevert = isUnassignedFromRevert,
                createdAt = safeCreatedAt,
                updatedAt = safeUpdatedAt
            )
        }

        /**
         * Converts any two markers into an ordered `(startTimestamp, endTimestamp)` range suitable for
         * [TripRangeSelectionEngine]. Returns `null` if timestamps are invalid or identical (zero span).
         */
        fun rangeFromMarkers(
            a: TripManualMarker,
            b: TripManualMarker
        ): Pair<Double, Double>? {
            if (!a.timestamp.isFinite() || !b.timestamp.isFinite()) return null
            val start = min(a.timestamp, b.timestamp)
            val end = max(a.timestamp, b.timestamp)
            if (end - start <= 1e-6) return null
            return Pair(start, end)
        }
    }
}

data class TripManualMarkerBundle(
    val schemaVersion: Int = CURRENT_SCHEMA_VERSION,
    val exportedAt: Double = System.currentTimeMillis() / 1000.0,
    val markers: List<TripManualMarker>
) {
    companion object {
        const val CURRENT_SCHEMA_VERSION: Int = 1
    }
}

typealias TripManualMarkerExportBundle = TripManualMarkerBundle

data class TripManualMarkerImportSummary(
    val addedCount: Int,
    val updatedCount: Int,
    val skippedCount: Int
)
