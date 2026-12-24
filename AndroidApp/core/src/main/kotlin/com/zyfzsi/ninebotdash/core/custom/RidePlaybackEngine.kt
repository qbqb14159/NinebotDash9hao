// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.core.custom

import com.zyfzsi.ninebotdash.core.battery.BatterySourceKind
import com.zyfzsi.ninebotdash.core.telemetry.TelemetrySnapshot
import com.zyfzsi.ninebotdash.core.telemetry.TelemetrySource
import com.zyfzsi.ninebotdash.core.telemetry.VehicleGearReading
import kotlin.math.abs
import kotlin.math.ceil
import kotlin.math.max
import kotlin.math.min

// MARK: - Phase 6: Offline Ride Playback Engine (1:1 with RidePlaybackEngine.swift, V3-05)

data class RidePlaybackFrame(
    val elapsedSec: Double,
    val totalDurationSec: Double,
    /** Playback timeline timestamp (`startTimestamp + elapsedSec`), strictly separated from sample timestamp. */
    val timestamp: Double,
    /** Underlying real sample timestamp when matched/interpolated (`null` inside telemetry gaps). */
    val sampleTimestamp: Double?,
    val distanceKm: Double,
    val latitude: Double,
    val longitude: Double,
    val hasValidCoordinate: Boolean,
    val lastKnownLatitude: Double?,
    val lastKnownLongitude: Double?,
    val isTelemetryGap: Boolean,
    val gapDurationSec: Double?,
    val speedKmh: Double,
    val powerWatts: Double?,
    val voltageV: Double?,
    val currentA: Double?,
    val socPercent: Int?,
    val cellDeltaMv: Int?,
    val altitudeMeters: Double,
    val gearRaw: Int?,
    val nearestTrackIndex: Int
)

class RidePlaybackEngine(val trip: RideAnalyticsTrip) {
    val startTimestamp: Double
    val endTimestamp: Double
    val totalDurationSec: Double
    val cumulativeDistancesKm: List<Double>
    /** Continuous GPS polyline segments split at telemetry gaps (> 5s) or invalid coordinates (V3-05 Rev 2). */
    val routeCoordinateSegments: List<List<Pair<Double, Double>>>

    private val sortedPoints: List<RideAnalyticsTrackPoint>
    private val lastValidCoordAtOrBefore: List<Pair<Double, Double>?>

    init {
        val valid = ArrayList<RideAnalyticsTrackPoint>(trip.trackPoints.size)
        var lastTs: Double? = null
        for (p in trip.trackPoints) {
            if (!p.timestamp.isFinite()) continue
            if (lastTs != null && p.timestamp <= lastTs) continue
            lastTs = p.timestamp
            valid.add(p)
        }
        sortedPoints = valid

        val summaryStart = trip.summary.startedAt.takeIf { it.isFinite() }
        val summaryDur = if (trip.summary.durationSec.isFinite() && trip.summary.durationSec > 0.0) {
            trip.summary.durationSec
        } else {
            0.0
        }
        val summaryEnd = trip.summary.endedAt.takeIf { it.isFinite() }

        val firstPointTs = valid.firstOrNull()?.timestamp
        val lastPointTs = valid.lastOrNull()?.timestamp

        val resolvedStart = if (summaryStart != null && firstPointTs != null) {
            min(summaryStart, firstPointTs)
        } else {
            summaryStart ?: firstPointTs ?: 0.0
        }

        val candidateEnds = listOf(
            resolvedStart + summaryDur,
            summaryEnd ?: resolvedStart,
            lastPointTs ?: resolvedStart
        )
        val resolvedEnd = max(resolvedStart, candidateEnds.maxOrNull() ?: resolvedStart)

        startTimestamp = resolvedStart
        endTimestamp = resolvedEnd
        totalDurationSec = max(0.0, resolvedEnd - resolvedStart)

        val maxGap = RideAnalyticsThresholds.DEFAULT.maxContinuousGapSec
        val dists = ArrayList<Double>(valid.size)
        val lastCoords = ArrayList<Pair<Double, Double>?>(valid.size)
        val segments = mutableListOf<List<Pair<Double, Double>>>()
        var currentSeg = mutableListOf<Pair<Double, Double>>()

        var acc = 0.0
        var latestValidCoord: Pair<Double, Double>? = null

        for (i in valid.indices) {
            val p = valid[i]
            val coordValid = RideAnalyticsGeoMath.isValidCoordinate(p.latitude, p.longitude)
            if (i > 0) {
                val prev = valid[i - 1]
                val dt = p.timestamp - prev.timestamp
                if (dt > 0.0 && dt <= maxGap) {
                    if (prev.speedKmh.isFinite() && prev.speedKmh >= 0.0 && p.speedKmh.isFinite() && p.speedKmh >= 0.0) {
                        acc += max(0.0, 0.5 * (prev.speedKmh + p.speedKmh) / 3600.0 * dt)
                    }
                } else {
                    if (currentSeg.size >= 2) segments.add(currentSeg)
                    currentSeg = mutableListOf()
                }
            }
            if (coordValid) {
                val c = Pair(p.latitude, p.longitude)
                latestValidCoord = c
                currentSeg.add(c)
            } else {
                if (currentSeg.size >= 2) segments.add(currentSeg)
                currentSeg = mutableListOf()
            }
            dists.add(acc)
            lastCoords.add(latestValidCoord)
        }
        if (currentSeg.size >= 2) segments.add(currentSeg)

        cumulativeDistancesKm = dists
        lastValidCoordAtOrBefore = lastCoords
        routeCoordinateSegments = segments
    }

    val isPlayable: Boolean get() = sortedPoints.isNotEmpty() && totalDurationSec > 0.0

    fun frame(atElapsed: Double): RidePlaybackFrame {
        val clampedElapsed = min(totalDurationSec, max(0.0, if (atElapsed.isFinite()) atElapsed else 0.0))
        val targetTs = startTimestamp + clampedElapsed
        val maxGap = RideAnalyticsThresholds.DEFAULT.maxContinuousGapSec
        val hitEps = 1e-6

        if (sortedPoints.isEmpty()) {
            return makeGapFrame(
                elapsedSec = clampedElapsed,
                targetTs = targetTs,
                distanceKm = 0.0,
                gapDurationSec = if (totalDurationSec > 0.0) totalDurationSec else null,
                lastKnown = null,
                altitudeMeters = 0.0,
                nearestTrackIndex = 0
            )
        }

        val first = sortedPoints[0]
        val lastIndex = sortedPoints.size - 1
        val last = sortedPoints[lastIndex]

        // 1. Exact hit on first or last sample point always wins.
        if (abs(targetTs - first.timestamp) <= hitEps) {
            return makeExactFrame(0, clampedElapsed, targetTs)
        }
        if (abs(targetTs - last.timestamp) <= hitEps) {
            return makeExactFrame(lastIndex, clampedElapsed, targetTs)
        }

        // 2. Leading missing region (summary start -> first sample point).
        if (targetTs < first.timestamp - hitEps) {
            val leadingSpan = max(first.timestamp - startTimestamp, first.timestamp - targetTs)
            return makeGapFrame(
                elapsedSec = clampedElapsed,
                targetTs = targetTs,
                distanceKm = 0.0,
                gapDurationSec = leadingSpan,
                lastKnown = null,
                altitudeMeters = 0.0,
                nearestTrackIndex = 0
            )
        }

        // 3. Trailing missing region (last sample point -> summary end).
        if (targetTs > last.timestamp + hitEps) {
            val trailingSpan = max(endTimestamp - last.timestamp, targetTs - last.timestamp)
            return makeGapFrame(
                elapsedSec = clampedElapsed,
                targetTs = targetTs,
                distanceKm = cumulativeDistancesKm[lastIndex],
                gapDurationSec = trailingSpan,
                lastKnown = lastValidCoordAtOrBefore[lastIndex],
                altitudeMeters = last.altitudeMeters,
                nearestTrackIndex = lastIndex
            )
        }

        // 4. Binary search for interior segment [lo, hi] where sortedPoints[lo].timestamp <= targetTs <= sortedPoints[hi].timestamp
        var lo = 0
        var hi = lastIndex
        while (lo + 1 < hi) {
            val mid = (lo + hi) / 2
            if (sortedPoints[mid].timestamp <= targetTs) lo = mid else hi = mid
        }
        val a = sortedPoints[lo]
        val b = sortedPoints[hi]

        // Exact hit on either endpoint of a segment ALWAYS returns the real sample frame (never misclassified as gap).
        if (abs(targetTs - a.timestamp) <= hitEps) {
            return makeExactFrame(lo, clampedElapsed, targetTs)
        }
        if (abs(targetTs - b.timestamp) <= hitEps) {
            return makeExactFrame(hi, clampedElapsed, targetTs)
        }

        // Strictly inside open interval (a.timestamp, b.timestamp)
        val dt = b.timestamp - a.timestamp
        if (dt > maxGap) {
            return makeGapFrame(
                elapsedSec = clampedElapsed,
                targetTs = targetTs,
                distanceKm = cumulativeDistancesKm[lo],
                gapDurationSec = dt,
                lastKnown = lastValidCoordAtOrBefore[lo],
                altitudeMeters = a.altitudeMeters,
                nearestTrackIndex = lo
            )
        }

        val frac = if (dt > 0.0) min(1.0, max(0.0, (targetTs - a.timestamp) / dt)) else 0.0
        fun lerp(x: Double, y: Double): Double = x + (y - x) * frac
        fun lerpOpt(x: Double?, y: Double?): Double? = when {
            x != null && y != null -> lerp(x, y)
            frac < 0.5 -> x
            else -> y
        }

        val aCoordValid = RideAnalyticsGeoMath.isValidCoordinate(a.latitude, a.longitude)
        val bCoordValid = RideAnalyticsGeoMath.isValidCoordinate(b.latitude, b.longitude)
        val validCoord = aCoordValid && bCoordValid
        val lat = if (validCoord) lerp(a.latitude, b.latitude) else 0.0
        val lon = if (validCoord) lerp(a.longitude, b.longitude) else 0.0
        val lastKnown = if (validCoord) Pair(lat, lon) else lastValidCoordAtOrBefore[lo]
        val dist = lerp(cumulativeDistancesKm[lo], cumulativeDistancesKm[hi])
        val nearestIdx = if (frac < 0.5) lo else hi

        val aSpeedValid = a.speedKmh.isFinite() && a.speedKmh >= 0.0
        val bSpeedValid = b.speedKmh.isFinite() && b.speedKmh >= 0.0
        val resolvedSpeed = when {
            aSpeedValid && bSpeedValid -> max(0.0, lerp(a.speedKmh, b.speedKmh))
            aSpeedValid -> a.speedKmh
            bSpeedValid -> b.speedKmh
            else -> 0.0
        }
        val aAltValid = aCoordValid && a.altitudeMeters.isFinite() && abs(a.altitudeMeters) > 0.01
        val bAltValid = bCoordValid && b.altitudeMeters.isFinite() && abs(b.altitudeMeters) > 0.01
        val resolvedAlt = when {
            aAltValid && bAltValid -> lerp(a.altitudeMeters, b.altitudeMeters)
            aAltValid -> a.altitudeMeters
            bAltValid -> b.altitudeMeters
            else -> 0.0
        }

        return RidePlaybackFrame(
            elapsedSec = clampedElapsed,
            totalDurationSec = totalDurationSec,
            timestamp = targetTs,
            sampleTimestamp = targetTs,
            distanceKm = dist,
            latitude = lat,
            longitude = lon,
            hasValidCoordinate = validCoord,
            lastKnownLatitude = lastKnown?.first,
            lastKnownLongitude = lastKnown?.second,
            isTelemetryGap = false,
            gapDurationSec = null,
            speedKmh = resolvedSpeed,
            powerWatts = lerpOpt(a.powerWatts, b.powerWatts),
            voltageV = lerpOpt(a.voltageV, b.voltageV),
            currentA = lerpOpt(a.currentA, b.currentA),
            socPercent = if (frac < 0.5) a.socPercent else (b.socPercent ?: a.socPercent),
            cellDeltaMv = if (frac < 0.5) a.cellDeltaMv else (b.cellDeltaMv ?: a.cellDeltaMv),
            altitudeMeters = resolvedAlt,
            gearRaw = if (frac < 0.5) a.gearRaw else (b.gearRaw ?: a.gearRaw),
            nearestTrackIndex = nearestIdx
        )
    }

    /**
     * Builds a read-only [TelemetrySnapshot] for offline playback numeric preview.
     * Explicitly sets `isSimulated = true`, `bleConnected = false`, `dashboardConnected = false`.
     */
    fun makeTelemetrySnapshot(frame: RidePlaybackFrame): TelemetrySnapshot {
        val gear = (if (!frame.isTelemetryGap) frame.gearRaw else null)
            ?.let { VehicleGearReading.fromNinebotRaw(it) } ?: VehicleGearReading()
        val avgSpd = if (frame.elapsedSec > 1.0) {
            frame.distanceKm / (frame.elapsedSec / 3600.0)
        } else {
            frame.speedKmh
        }
        return TelemetrySnapshot(
            speedKmh = if (frame.isTelemetryGap) 0.0 else frame.speedKmh,
            maxSpeedKmh = max(frame.speedKmh, trip.summary.maxSpeedKmh),
            avgSpeedKmh = avgSpd,
            tripDistanceKm = frame.distanceKm,
            tripDurationSec = frame.elapsedSec,
            altitudeMeters = frame.altitudeMeters,
            hasGPSFix = !frame.isTelemetryGap && frame.hasValidCoordinate,
            telemetrySource = TelemetrySource.DEMO,
            vehiclePowerWatts = if (frame.isTelemetryGap) null else frame.powerWatts,
            peakPowerWatts = trip.summary.peakPowerWatts,
            peakRegenWatts = trip.summary.peakRegenWatts,
            vehicleBatteryPercent = if (frame.isTelemetryGap) null else frame.socPercent,
            vehicleBatteryVoltage = if (frame.isTelemetryGap) null else frame.voltageV,
            batterySourceKind = if (!frame.isTelemetryGap && frame.socPercent != null) {
                BatterySourceKind.VEHICLE_BLE
            } else {
                BatterySourceKind.NONE
            },
            bleConnected = false,
            timestampMs = (frame.timestamp * 1000.0).toLong(),
            isSimulated = true,
            dashboardConnected = false,
            maxScaleKmh = max(60.0, min(160.0, ceil(max(60.0, trip.summary.maxSpeedKmh) / 20.0) * 20.0)),
            vehicleGear = gear
        )
    }

    private fun makeExactFrame(index: Int, elapsedSec: Double, playbackTs: Double): RidePlaybackFrame {
        val p = sortedPoints[index]
        val validCoord = RideAnalyticsGeoMath.isValidCoordinate(p.latitude, p.longitude)
        val lastKnown = if (validCoord) Pair(p.latitude, p.longitude) else lastValidCoordAtOrBefore[index]
        return RidePlaybackFrame(
            elapsedSec = elapsedSec,
            totalDurationSec = totalDurationSec,
            timestamp = playbackTs,
            sampleTimestamp = p.timestamp,
            distanceKm = cumulativeDistancesKm[index],
            latitude = if (validCoord) p.latitude else 0.0,
            longitude = if (validCoord) p.longitude else 0.0,
            hasValidCoordinate = validCoord,
            lastKnownLatitude = lastKnown?.first,
            lastKnownLongitude = lastKnown?.second,
            isTelemetryGap = false,
            gapDurationSec = null,
            speedKmh = if (p.speedKmh.isFinite() && p.speedKmh >= 0.0) p.speedKmh else 0.0,
            powerWatts = p.powerWatts,
            voltageV = p.voltageV,
            currentA = p.currentA,
            socPercent = p.socPercent,
            cellDeltaMv = p.cellDeltaMv,
            altitudeMeters = p.altitudeMeters,
            gearRaw = p.gearRaw,
            nearestTrackIndex = index
        )
    }

    private fun makeGapFrame(
        elapsedSec: Double,
        targetTs: Double,
        distanceKm: Double,
        gapDurationSec: Double?,
        lastKnown: Pair<Double, Double>?,
        altitudeMeters: Double,
        nearestTrackIndex: Int
    ): RidePlaybackFrame = RidePlaybackFrame(
        elapsedSec = elapsedSec,
        totalDurationSec = totalDurationSec,
        timestamp = targetTs,
        sampleTimestamp = null,
        distanceKm = distanceKm,
        latitude = lastKnown?.first ?: 0.0,
        longitude = lastKnown?.second ?: 0.0,
        hasValidCoordinate = false,
        lastKnownLatitude = lastKnown?.first,
        lastKnownLongitude = lastKnown?.second,
        isTelemetryGap = true,
        gapDurationSec = gapDurationSec,
        speedKmh = 0.0,
        powerWatts = null,
        voltageV = null,
        currentA = null,
        socPercent = null,
        cellDeltaMv = null,
        altitudeMeters = altitudeMeters,
        gearRaw = null,
        nearestTrackIndex = nearestTrackIndex
    )
}
