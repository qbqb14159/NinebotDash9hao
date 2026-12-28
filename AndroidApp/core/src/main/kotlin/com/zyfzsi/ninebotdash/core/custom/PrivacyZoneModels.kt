// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.core.custom

import java.util.UUID
import kotlin.math.abs

/**
 * F06: User-configured local-only privacy zone (e.g. Home / Company).
 * Strictly local-only: NEVER exported in backups, NEVER synced to cloud folders,
 * and NEVER rendered (neither name nor center coordinates) onto share posters.
 * 1:1 aligned with iOS `PrivacyZone`.
 */
data class PrivacyZone(
    val id: String = UUID.randomUUID().toString(),
    val name: String,
    val centerLatitude: Double,
    val centerLongitude: Double,
    val radiusMeters: Double = DEFAULT_RADIUS_METERS,
    val isEnabled: Boolean = true,
    val createdAt: Double = System.currentTimeMillis() / 1000.0,
    val updatedAt: Double = createdAt
) {
    val sanitizedName: String
        get() = name.trim().ifEmpty { "隐私区域" }

    val sanitizedRadiusMeters: Double
        get() = if (radiusMeters.isFinite()) {
            radiusMeters.coerceIn(MIN_RADIUS_METERS, MAX_RADIUS_METERS)
        } else {
            DEFAULT_RADIUS_METERS
        }

    val hasValidCoordinate: Boolean
        get() = RideAnalyticsGeoMath.isValidCoordinate(centerLatitude, centerLongitude)

    fun contains(
        latitude: Double,
        longitude: Double,
        epsilonMeters: Double = RideSharePrivacyHelper.BOUNDARY_SAFETY_EPSILON_METERS
    ): Boolean {
        if (!hasValidCoordinate || !RideAnalyticsGeoMath.isValidCoordinate(latitude, longitude)) {
            return false
        }
        val dist = RideAnalyticsGeoMath.haversineMeters(
            centerLatitude,
            centerLongitude,
            latitude,
            longitude
        )
        return dist <= sanitizedRadiusMeters + epsilonMeters
    }

    companion object {
        const val MIN_RADIUS_METERS: Double = 50.0
        const val MAX_RADIUS_METERS: Double = 5_000.0
        const val DEFAULT_RADIUS_METERS: Double = 300.0
    }
}

/**
 * F06: Fail-closed storage health state for `privacy_zones.json`.
 */
sealed class PrivacyZoneStorageState {
    data object Healthy : PrivacyZoneStorageState()
    data class Corrupted(val detail: String) : PrivacyZoneStorageState()
    data class IOFailure(val detail: String) : PrivacyZoneStorageState()

    val isHealthy: Boolean
        get() = this is Healthy

    val failureMessage: String?
        get() = when (this) {
            Healthy -> null
            is Corrupted -> "隐私区域文件损坏（已阻止对外分享/导出以防泄露隐私）：$detail"
            is IOFailure -> "隐私区域文件读写异常（已阻止对外分享/导出以防泄露隐私）：$detail"
        }
}

/**
 * F06: Unified privacy masking policy applied across ALL share posters, periodic footprints,
 * and external GPX / CSV exports (private `.ndtrips.json` backups stay unmasked).
 *
 * Fail-closed contract: when [isStorageHealthy] is `false`, masking MUST hide all geometry
 * and external export MUST fail with [PrivacyMaskedExportError.StorageUnavailable].
 */
data class PrivacyMaskingPolicy(
    val maskStartEndRegion: Boolean = false,
    val startEndRadiusMeters: Double = PrivacyZone.DEFAULT_RADIUS_METERS,
    val customZones: List<PrivacyZone> = emptyList(),
    val isStorageHealthy: Boolean = true,
    val storageFailureReason: String? = null
) {
    val activeCustomZones: List<PrivacyZone>
        get() = if (isStorageHealthy) {
            customZones.filter { it.isEnabled && it.hasValidCoordinate }
        } else {
            emptyList()
        }

    val effectiveStartEndRadiusMeters: Double
        get() = if (startEndRadiusMeters.isFinite() && startEndRadiusMeters > 0.0) {
            startEndRadiusMeters.coerceIn(PrivacyZone.MIN_RADIUS_METERS, PrivacyZone.MAX_RADIUS_METERS)
        } else {
            PrivacyZone.DEFAULT_RADIUS_METERS
        }

    val hasActiveMasking: Boolean
        get() = !isStorageHealthy || maskStartEndRegion || activeCustomZones.isNotEmpty()

    companion object {
        val NONE = PrivacyMaskingPolicy(
            maskStartEndRegion = false,
            customZones = emptyList(),
            isStorageHealthy = true
        )

        fun unavailable(reason: String): PrivacyMaskingPolicy = PrivacyMaskingPolicy(
            maskStartEndRegion = true,
            customZones = emptyList(),
            isStorageHealthy = false,
            storageFailureReason = reason
        )
    }
}

/**
 * F06: Result of masking a trajectory under a [PrivacyMaskingPolicy].
 */
data class PrivacyMaskedTrackResult<T>(
    val segments: List<List<T>>,
    val removedPointCount: Int,
    val totalValidPointCount: Int,
    val appliedStartEndMask: Boolean,
    val appliedCustomZoneCount: Int,
    val blockedByStorageFailure: Boolean = false
) {
    val survivingPointCount: Int
        get() = segments.sumOf { it.size }

    val isEntirelyHidden: Boolean
        get() = segments.isEmpty() && (totalValidPointCount > 0 || blockedByStorageFailure)
}

/**
 * F06: Fail-closed error returned by masked GPX / CSV export paths.
 */
sealed class PrivacyMaskedExportError(val userFacingMessage: String) : Exception(userFacingMessage) {
    data class StorageUnavailable(val reason: String) : PrivacyMaskedExportError(
        "隐私区域存储异常，为防止泄露敏感位置已阻止导出：$reason"
    )

    data object NoValidTrackPoints : PrivacyMaskedExportError(
        "该行程不包含有效的 GPS 轨迹点，无法导出轨迹文件"
    )

    data object EntireRouteHidden : PrivacyMaskedExportError(
        "整段行程轨迹均落入隐私屏蔽区域内，已按隐私保护策略阻止导出"
    )
}
