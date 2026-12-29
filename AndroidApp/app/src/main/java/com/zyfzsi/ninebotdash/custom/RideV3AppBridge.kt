// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.custom

import android.content.SharedPreferences
import com.zyfzsi.ninebotdash.core.custom.RideAnalyticsBatteryPackProfile
import com.zyfzsi.ninebotdash.core.custom.RideAnalyticsSummary
import com.zyfzsi.ninebotdash.core.custom.RideAnalyticsTrackPoint
import com.zyfzsi.ninebotdash.core.custom.RideAnalyticsTrip
import com.zyfzsi.ninebotdash.core.custom.RideBatteryProfileTarget
import com.zyfzsi.ninebotdash.core.custom.RideSidecarKeyValueStorage

/**
 * SharedPreferences-backed storage adapter for `:core` [com.zyfzsi.ninebotdash.core.custom.RideTripSidecarStore].
 * Keeps V1/V2 trip JSON files 100% untouched (zero schema change).
 */
class SharedPreferencesRideSidecarStorage(
    private val prefs: SharedPreferences,
    private val onWrite: (() -> Unit)? = null
) : RideSidecarKeyValueStorage {
    override fun getString(key: String): String? = prefs.getString(key, null)

    override fun putString(key: String, value: String) {
        prefs.edit().putString(key, value).apply()
        onWrite?.invoke()
    }
}

fun CustomBatteryPackProfile.toCoreProfile(): RideAnalyticsBatteryPackProfile =
    RideAnalyticsBatteryPackProfile(
        nominalVoltageV = sanitizedNominalVoltageV,
        chemistry = chemistry,
        cellCount = sanitizedCellCount,
        capacityAh = sanitizedCapacityAh,
        isUserConfirmed = isUserConfirmed
    )

fun CustomBatteryProfileTarget.toCoreTarget(): RideBatteryProfileTarget = when (this) {
    is CustomBatteryProfileTarget.OnlineBMS -> RideBatteryProfileTarget.OnlineBMS(deviceId)
    is CustomBatteryProfileTarget.OnlineVehicleBLE -> RideBatteryProfileTarget.OnlineVehicleBLE(deviceId)
    is CustomBatteryProfileTarget.OfflinePreferredBMS -> RideBatteryProfileTarget.OfflinePreferredBMS(deviceId)
    CustomBatteryProfileTarget.GlobalDefault -> RideBatteryProfileTarget.GlobalDefault
}

fun TripTrackPoint.toCoreTrackPoint(): RideAnalyticsTrackPoint =
    RideAnalyticsTrackPoint(
        timestamp = timestamp,
        latitude = latitude,
        longitude = longitude,
        altitudeMeters = altitudeMeters,
        speedKmh = speedKmh,
        powerWatts = powerWatts,
        voltageV = voltageV,
        currentA = currentA,
        socPercent = socPercent,
        cellDeltaMv = cellDeltaMv,
        cellDeltaSampleTimestamp = cellDeltaSampleTimestamp,
        horizontalAccuracyMeters = horizontalAccuracyMeters,
        gearRaw = gearRaw
    )

fun CustomTripArchiveSummary.toCoreSummary(schemaVersion: Int? = null): RideAnalyticsSummary =
    RideAnalyticsSummary(
        id = id,
        startedAt = startedAt,
        endedAt = endedAt,
        durationSec = durationSec,
        distanceKm = distanceKm,
        avgSpeedKmh = avgSpeedKmh,
        maxSpeedKmh = maxSpeedKmh,
        consumedWh = consumedWh,
        regenWh = regenWh,
        avgWhPerKm = avgWhPerKm,
        peakPowerWatts = peakPowerWatts,
        peakRegenWatts = peakRegenWatts,
        maxCellDeltaMv = maxCellDeltaMv,
        maxCellTempC = maxCellTempC,
        maxMosTempC = maxMosTempC,
        archiveReason = archiveReason,
        schemaVersion = schemaVersion,
        movingDurationSec = movingDurationSec,
        movingAvgSpeedKmh = movingAvgSpeedKmh,
        elevationGainMeters = elevationGainMeters,
        elevationLossMeters = elevationLossMeters,
        startSocPercent = startSocPercent,
        endSocPercent = endSocPercent,
        startVoltageV = startVoltageV,
        endVoltageV = endVoltageV,
        peakDischargeCurrentA = peakDischargeCurrentA,
        peakChargeCurrentA = peakChargeCurrentA,
        minFrontTireBar = minFrontTireBar,
        minRearTireBar = minRearTireBar,
        bmsConsumedAhDelta = bmsConsumedAhDelta,
        weatherText = weatherText,
        ambientTempC = ambientTempC,
        note = note,
        updatedAt = updatedAt
    )

fun RecordedTrip.toCoreTrip(): RideAnalyticsTrip =
    RideAnalyticsTrip(
        summary = summary.toCoreSummary(schemaVersion = schemaVersion),
        trackPoints = trackPoints.map { it.toCoreTrackPoint() },
        segmentStartIndices = segments?.mapTo(mutableSetOf()) { it.pointStartIndex }.orEmpty()
    )
