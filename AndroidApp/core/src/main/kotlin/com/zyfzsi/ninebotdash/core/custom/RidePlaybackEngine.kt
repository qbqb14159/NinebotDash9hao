// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.core.custom

import com.zyfzsi.ninebotdash.core.battery.BatterySourceKind
import com.zyfzsi.ninebotdash.core.telemetry.TelemetrySnapshot
import com.zyfzsi.ninebotdash.core.telemetry.TelemetrySource
import com.zyfzsi.ninebotdash.core.telemetry.VehicleGearReading
import kotlin.math.abs
import kotlin.math.atan2
import kotlin.math.cos
import kotlin.math.sin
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
    val nearestTrackIndex: Int,
    val isSegmentBreak: Boolean = false,
    val hasValidAltitude: Boolean = false,
    val headingDegrees: Double = 0.0,
    val longitudinalG: Double = 0.0
)

class RidePlaybackEngine(val trip: RideAnalyticsTrip) {
    val startTimestamp: Double
    val endTimestamp: Double
    val totalDurationSec: Double
    val cumulativeDistancesKm: List<Double>
    /** Continuous GPS polyline segments split at telemetry gaps (> 5s) or invalid coordinates (V3-05 Rev 2). */
    val routeCoordinateSegments: List<List<Pair<Double, Double>>>

    companion object {
        const val MAX_SINGLE_FIELD_CARRY_GAP_SEC = 2.5
    }

    private val segmentStarts = mutableSetOf<Int>()
    private val sortedPoints: List<RideAnalyticsTrackPoint>
    private val lastValidCoordAtOrBefore: List<Pair<Double, Double>?>

    init {
        val valid = ArrayList<RideAnalyticsTrackPoint>(trip.trackPoints.size)
        var lastTs: Double? = null
        var pendingBreak = false
        for ((index, p) in trip.trackPoints.withIndex()) {
            if (index in trip.segmentStartIndices) pendingBreak = true
            if (!p.timestamp.isFinite()) continue
            if (lastTs != null && p.timestamp <= lastTs) continue
            if (pendingBreak && valid.isNotEmpty()) segmentStarts.add(valid.size)
            pendingBreak = false
            lastTs = p.timestamp
            valid.add(p)
        }
        sortedPoints = RideTrackCorrection.corrected(valid, segmentStarts, separateRuns = false)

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
            val display = sortedPoints[i]
            if (i > 0) {
                val prev = valid[i - 1]
                val dt = p.timestamp - prev.timestamp
                if (i !in segmentStarts && dt <= maxGap) {
                    if (prev.hasValidSpeed && p.hasValidSpeed) {
                        acc += (prev.speedKmh + p.speedKmh) * dt / 7200.0
                    } else if (prev.hasValidCoordinate && p.hasValidCoordinate) {
                        val step = RideAnalyticsGeoMath.haversineMeters(prev.latitude, prev.longitude, p.latitude, p.longitude)
                        if (step * 3.6 <= dt * 160) acc += step / 1000.0
                    }
                } else {
                    if (currentSeg.size >= 2) segments.add(currentSeg)
                    currentSeg = mutableListOf()
                }
            }
            if (display.hasValidCoordinate) {
                val c = Pair(display.latitude, display.longitude)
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

    /** Same sample order as the chart, but positions are for on-device display only. */
    val displayPoints: List<RideAnalyticsTrackPoint> get() = sortedPoints

    fun startsNewSegment(index: Int): Boolean = index in segmentStarts ||
        (index > 0 && sortedPoints[index].timestamp - sortedPoints[index - 1].timestamp >
            RideAnalyticsThresholds.DEFAULT.maxContinuousGapSec)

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
        if (hi in segmentStarts || dt > maxGap) {
            return makeGapFrame(
                elapsedSec = clampedElapsed,
                targetTs = targetTs,
                distanceKm = cumulativeDistancesKm[lo],
                gapDurationSec = dt,
                isSegmentBreak = hi in segmentStarts,
                lastKnown = lastValidCoordAtOrBefore[lo],
                altitudeMeters = a.altitudeMeters,
                nearestTrackIndex = lo
            )
        }

        val frac = if (dt > 0.0) min(1.0, max(0.0, (targetTs - a.timestamp) / dt)) else 0.0
        fun lerp(x: Double, y: Double): Double = x + (y - x) * frac
        fun lerpOpt(x: Double?, y: Double?): Double? = when {
            x != null && y != null && x.isFinite() && y.isFinite() -> lerp(x, y)
            dt > MAX_SINGLE_FIELD_CARRY_GAP_SEC -> null
            else -> (if (frac < 0.5) x else y)?.takeIf { it.isFinite() }
        }
        fun pick(x: Int?, y: Int?): Int? = when {
            dt > MAX_SINGLE_FIELD_CARRY_GAP_SEC && (x == null || y == null) -> null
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
            dt > MAX_SINGLE_FIELD_CARRY_GAP_SEC -> 0.0
            aSpeedValid && frac < 0.5 -> a.speedKmh
            bSpeedValid && frac >= 0.5 -> b.speedKmh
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
            socPercent = pick(a.socPercent, b.socPercent),
            cellDeltaMv = pick(a.cellDeltaMv, b.cellDeltaMv),
            altitudeMeters = resolvedAlt,
            hasValidAltitude = aAltValid || bAltValid,
            headingDegrees = if (validCoord) bearing(a, b) else 0.0,
            longitudinalG = acceleration(a, b),
            gearRaw = pick(a.gearRaw, b.gearRaw),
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
            hasValidAltitude = frame.hasValidAltitude,
            headingDegrees = frame.headingDegrees,
            longitudinalG = frame.longitudinalG,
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
            speedHistory = if (frame.isTelemetryGap) emptyList() else speedHistoryWindow(frame.elapsedSec),
            timestampMs = (frame.timestamp * 1000.0).toLong(),
            isSimulated = true,
            dashboardConnected = false,
            maxScaleKmh = max(60.0, min(160.0, ceil(max(60.0, trip.summary.maxSpeedKmh) / 20.0) * 20.0)),
            vehicleGear = gear
        )
    }

    private fun makeExactFrame(index: Int, elapsedSec: Double, playbackTs: Double): RidePlaybackFrame {
        val p = sortedPoints[index]
        val previous = sortedPoints.getOrNull(index - 1)?.takeIf {
            index !in segmentStarts && p.timestamp - it.timestamp > 0.05 &&
                p.timestamp - it.timestamp <= RideAnalyticsThresholds.DEFAULT.maxContinuousGapSec
        }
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
            hasValidAltitude = p.hasValidAltitude,
            headingDegrees = if (previous != null && previous.hasValidCoordinate && validCoord) bearing(previous, p) else 0.0,
            longitudinalG = if (previous != null) acceleration(previous, p) else 0.0,
            nearestTrackIndex = index
        )
    }

    fun powerWaveformWindow(
        endingAtElapsed: Double, windowSec: Double = 15.0, sampleStepSec: Double = 0.25
    ): List<Double> = historyWindow(endingAtElapsed, 60, sampleStepSec, windowSec) {
        it.powerWatts?.takeIf(Double::isFinite)
    }

    fun speedHistoryWindow(
        endingAtElapsed: Double, maxCount: Int = 60, sampleStepSec: Double = 0.5
    ): List<Double> = historyWindow(endingAtElapsed, maxCount.coerceIn(1, 60), sampleStepSec, Double.MAX_VALUE) {
        it.speedKmh
    }

    private inline fun historyWindow(
        elapsed: Double, limit: Int, interval: Double, window: Double, value: (RidePlaybackFrame) -> Double?
    ): List<Double> {
        val end = frame(elapsed)
        if (end.isTelemetryGap) return emptyList()
        val step = interval.coerceAtLeast(0.1)
        val samples = ArrayList<Double>(limit)
        var later = end
        for (i in 0 until limit) {
            val offset = i * step
            if (offset > end.elapsedSec || offset > max(0.0, window) + 1e-6) break
            val sample = if (i == 0) end else frame(end.elapsedSec - offset)
            if (sample.isTelemetryGap) break
            // A large step may skip a whole gap, including a short explicit break.
            for (j in sample.nearestTrackIndex + 1..later.nearestTrackIndex) {
                if (j in segmentStarts || sortedPoints[j].timestamp - sortedPoints[j - 1].timestamp >
                    RideAnalyticsThresholds.DEFAULT.maxContinuousGapSec) {
                    samples.reverse()
                    return samples
                }
            }
            samples.add(value(sample) ?: break)
            later = sample
        }
        samples.reverse()
        return samples
    }

    private fun bearing(a: RideAnalyticsTrackPoint, b: RideAnalyticsTrackPoint): Double {
        val from = Math.toRadians(a.latitude)
        val to = Math.toRadians(b.latitude)
        val delta = Math.toRadians(b.longitude - a.longitude)
        val y = sin(delta) * cos(to)
        val x = cos(from) * sin(to) - sin(from) * cos(to) * cos(delta)
        return (Math.toDegrees(atan2(y, x)) + 360.0) % 360.0
    }

    private fun acceleration(a: RideAnalyticsTrackPoint, b: RideAnalyticsTrackPoint): Double {
        val dt = b.timestamp - a.timestamp
        if (!a.hasValidSpeed || !b.hasValidSpeed || dt <= 0.05) return 0.0
        return ((b.speedKmh - a.speedKmh) / 3.6 / dt / 9.80665).coerceIn(-1.0, 1.0)
    }

    private fun makeGapFrame(
        elapsedSec: Double,
        targetTs: Double,
        distanceKm: Double,
        gapDurationSec: Double?,
        lastKnown: Pair<Double, Double>?,
        altitudeMeters: Double,
        nearestTrackIndex: Int,
        isSegmentBreak: Boolean = false
    ): RidePlaybackFrame = RidePlaybackFrame(
        isSegmentBreak = isSegmentBreak,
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
