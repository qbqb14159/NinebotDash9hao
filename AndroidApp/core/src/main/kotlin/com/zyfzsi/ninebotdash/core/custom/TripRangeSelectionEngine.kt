// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.core.custom

import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

// MARK: - Custom Range Selection Models (1:1 parity with iOS TripRangeSelectionEngine.swift)

data class TripRangeSelection(
    val startTimestamp: Double,
    val endTimestamp: Double,
    val startIndex: Int,
    val endIndex: Int,
    val wasSwapped: Boolean = false,
    val wasClamped: Boolean = false,
    val isInterpolatedStart: Boolean = false,
    val isInterpolatedEnd: Boolean = false
)

data class TripRangeQuickPreview(
    val selection: TripRangeSelection,
    val elapsedDurationSec: Double,
    val distanceKm: Double,
    val avgSpeedKmh: Double,
    val consumedWh: Double,
    val regenWh: Double,
    val netWh: Double,
    val avgWhPerKm: Double?,
    val pointCount: Int,
    val gapCount: Int,
    val crossesSegmentBoundary: Boolean
)

data class TripRangeDataQualitySummary(
    val grade: RideDataQualityGrade,
    val pointCount: Int,
    val validGpsRatio: Double,
    val powerCoverageRatio: Double,
    val voltageCoverageRatio: Double,
    val currentCoverageRatio: Double,
    val gapCount: Int,
    val crossesSegmentBoundary: Boolean,
    val segmentCount: Int,
    val notes: List<String>
)

data class TripRangeAnalysisReport(
    val tripId: String,
    val selection: TripRangeSelection,

    // Time
    val startTimestamp: Double,
    val endTimestamp: Double,
    val elapsedDurationSec: Double,
    val movingDurationSec: Double,
    val inSegmentStopDurationSec: Double,
    val betweenSegmentStopDurationSec: Double,
    val totalStopDurationSec: Double,

    // Distance & speed
    val distanceKm: Double,
    val avgSpeedKmh: Double,
    val movingAvgSpeedKmh: Double?,
    val maxSpeedKmh: Double,

    // Elevation
    val elevationGainMeters: Double?,
    val elevationLossMeters: Double?,
    val effectiveGradePercent: Double?,

    // Power & energy
    val avgPowerWatts: Double?,
    val avgDischargePowerWatts: Double?,
    val peakDischargePowerWatts: Double,
    val peakRegenPowerWatts: Double,
    val consumedWh: Double,
    val regenWh: Double,
    val netWh: Double,
    val avgWhPerKm: Double?,

    // Battery & electrical
    val startSocPercent: Int?,
    val endSocPercent: Int?,
    val socDeltaPercent: Int?,
    val startVoltageV: Double?,
    val endVoltageV: Double?,
    val minVoltageV: Double?,
    val avgVoltageV: Double?,
    val voltageDropV: Double?,
    val maxVoltageDropV: Double?,
    val avgDischargeCurrentA: Double?,
    val peakDischargeCurrentA: Double?,
    val peakChargeCurrentA: Double?,
    val maxCellDeltaMv: Int?,

    // Temperature (TrackPoint carries no per-point battery temp; strictly null — never fabricated)
    val startBatteryTempC: Double? = null,
    val endBatteryTempC: Double? = null,
    val batteryTempDeltaC: Double? = null,

    // Events, markers & data quality
    val timelineEvents: List<RideTimelineEvent>,
    val manualMarkers: List<TripManualMarker>,
    val dataQuality: TripRangeDataQualitySummary
)

/**
 * Optional explicit segment boundary descriptor for merged trips (when present).
 */
data class TripRangeSegmentBoundary(
    val pointStartIndex: Int,
    val pointCount: Int,
    val sourceTripId: String? = null
)

// MARK: - Normalized Track Representation

internal data class NormalizedTrackData(
    val points: List<RideAnalyticsTrackPoint>,
    val segmentIds: IntArray,
    val segmentSourceIds: List<String?>,
    val hasExplicitMultipleSegments: Boolean
)

// MARK: - O(log N) Prefix Sum Index for 60fps Dragging

class TripRangePrefixIndex(
    trip: RideAnalyticsTrip,
    segments: List<TripRangeSegmentBoundary>? = null,
    maxContinuousGapSec: Double = RideAnalyticsThresholds.DEFAULT.maxContinuousGapSec
) {
    val tripId: String = trip.id
    val pointCount: Int
    val minTimestamp: Double
    val maxTimestamp: Double

    private val timestamps: DoubleArray
    private val segmentIds: IntArray
    private val prefixDistanceKm: DoubleArray
    private val prefixConsumedWh: DoubleArray
    private val prefixRegenWh: DoubleArray
    private val prefixGapCount: IntArray
    private val edgeContinuous: BooleanArray
    private val maxGapSec: Double = max(0.5, if (maxContinuousGapSec.isFinite()) maxContinuousGapSec else 5.0)

    init {
        val norm = TripRangeSelectionEngine.normalizeTrack(trip, segments)
        val pts = norm.points
        pointCount = pts.size
        timestamps = DoubleArray(pts.size) { pts[it].timestamp }
        segmentIds = norm.segmentIds
        minTimestamp = pts.firstOrNull()?.timestamp ?: trip.summary.startedAt
        maxTimestamp = pts.lastOrNull()?.timestamp ?: trip.summary.endedAt

        val pDist = DoubleArray(pts.size)
        val pCons = DoubleArray(pts.size)
        val pRegen = DoubleArray(pts.size)
        val pGap = IntArray(pts.size)
        val eCont = BooleanArray(max(0, pts.size - 1))

        if (pts.size >= 2) {
            for (i in 1 until pts.size) {
                val prev = pts[i - 1]
                val curr = pts[i]
                val dt = curr.timestamp - prev.timestamp
                val sameSeg = norm.segmentIds[i] == norm.segmentIds[i - 1]
                val isCont = sameSeg && dt > 0.0 && dt <= maxGapSec
                eCont[i - 1] = isCont

                var stepDist = 0.0
                var stepCons = 0.0
                var stepRegen = 0.0
                var stepGap = 0

                if (isCont) {
                    if (isValidSpeed(prev.speedKmh) && isValidSpeed(curr.speedKmh)) {
                        stepDist = max(0.0, 0.5 * (prev.speedKmh + curr.speedKmh) / 3600.0 * dt)
                    } else if (RideAnalyticsGeoMath.isValidCoordinate(prev.latitude, prev.longitude) &&
                        RideAnalyticsGeoMath.isValidCoordinate(curr.latitude, curr.longitude)
                    ) {
                        val stepM = RideAnalyticsGeoMath.haversineMeters(
                            prev.latitude, prev.longitude, curr.latitude, curr.longitude
                        )
                        if (stepM.isFinite() && (stepM / dt) * 3.6 <= 160.0) {
                            stepDist = stepM / 1000.0
                        }
                    }

                    val p1 = prev.powerWatts
                    val p2 = curr.powerWatts
                    if (p1 != null && p2 != null && p1.isFinite() && p2.isFinite()) {
                        val avgP = 0.5 * (p1 + p2)
                        if (abs(avgP) >= 15.0) {
                            val wh = abs(avgP) * dt / 3600.0
                            if (avgP > 0.0) stepCons = wh else stepRegen = wh
                        }
                    }
                } else {
                    if (sameSeg && dt > maxGapSec) {
                        stepGap = 1
                    }
                }

                pDist[i] = pDist[i - 1] + stepDist
                pCons[i] = pCons[i - 1] + stepCons
                pRegen[i] = pRegen[i - 1] + stepRegen
                pGap[i] = pGap[i - 1] + stepGap
            }
        }

        prefixDistanceKm = pDist
        prefixConsumedWh = pCons
        prefixRegenWh = pRegen
        prefixGapCount = pGap
        edgeContinuous = eCont
    }

    fun quickPreview(
        startTimestamp: Double,
        endTimestamp: Double
    ): TripRangeQuickPreview {
        if (pointCount == 0) {
            val sel = TripRangeSelection(
                startTimestamp = minTimestamp,
                endTimestamp = maxTimestamp,
                startIndex = -1,
                endIndex = -1
            )
            return TripRangeQuickPreview(
                selection = sel,
                elapsedDurationSec = 0.0,
                distanceKm = 0.0,
                avgSpeedKmh = 0.0,
                consumedWh = 0.0,
                regenWh = 0.0,
                netWh = 0.0,
                avgWhPerKm = null,
                pointCount = 0,
                gapCount = 0,
                crossesSegmentBoundary = false
            )
        }

        val norm = normalizeBounds(startTimestamp, endTimestamp)
        val sT = norm.startTimestamp
        val eT = norm.endTimestamp

        if (pointCount == 1 || eT <= sT) {
            val idx = min(pointCount - 1, max(0, lowerBound(sT)))
            val sel = TripRangeSelection(
                startTimestamp = sT,
                endTimestamp = eT,
                startIndex = idx,
                endIndex = idx,
                wasSwapped = norm.wasSwapped,
                wasClamped = norm.wasClamped
            )
            return TripRangeQuickPreview(
                selection = sel,
                elapsedDurationSec = max(0.0, eT - sT),
                distanceKm = 0.0,
                avgSpeedKmh = 0.0,
                consumedWh = 0.0,
                regenWh = 0.0,
                netWh = 0.0,
                avgWhPerKm = null,
                pointCount = 1,
                gapCount = 0,
                crossesSegmentBoundary = false
            )
        }

        val startSample = prefixValues(at = sT, isStartBoundary = true)
        val endSample = prefixValues(at = eT, isStartBoundary = false)

        val distKm = max(0.0, endSample.dist - startSample.dist)
        val consWh = max(0.0, endSample.cons - startSample.cons)
        val regenWh = max(0.0, endSample.regen - startSample.regen)
        val netWh = max(0.0, consWh - regenWh)

        val effectiveStartIdx = min(pointCount - 1, max(0, startSample.anchorIndex))
        val effectiveEndIdx = min(pointCount - 1, max(effectiveStartIdx, endSample.anchorIndex))
        val gaps = max(0, prefixGapCount[effectiveEndIdx] - prefixGapCount[effectiveStartIdx])
        val crossesSeg = segmentIds[effectiveEndIdx] != segmentIds[effectiveStartIdx]

        val elapsed = max(0.0, eT - sT)
        val avgSpd = if (elapsed > 0.0) distKm / (elapsed / 3600.0) else 0.0
        val avgWhPerKm: Double? = if (distKm >= 0.05) {
            when {
                netWh > 0.01 -> netWh / distKm
                consWh > 0.01 -> consWh / distKm
                else -> null
            }
        } else {
            null
        }

        val firstInside = lowerBound(sT)
        val firstAfter = upperBound(eT)
        val discreteCount = max(0, firstAfter - firstInside)
        val totalPts = discreteCount + (if (startSample.interpolated) 1 else 0) + (if (endSample.interpolated) 1 else 0)

        val sel = TripRangeSelection(
            startTimestamp = sT,
            endTimestamp = eT,
            startIndex = effectiveStartIdx,
            endIndex = effectiveEndIdx,
            wasSwapped = norm.wasSwapped,
            wasClamped = norm.wasClamped,
            isInterpolatedStart = startSample.interpolated,
            isInterpolatedEnd = endSample.interpolated
        )

        return TripRangeQuickPreview(
            selection = sel,
            elapsedDurationSec = elapsed,
            distanceKm = distKm,
            avgSpeedKmh = avgSpd,
            consumedWh = consWh,
            regenWh = regenWh,
            netWh = netWh,
            avgWhPerKm = avgWhPerKm,
            pointCount = totalPts,
            gapCount = gaps,
            crossesSegmentBoundary = crossesSeg
        )
    }

    private data class BoundResult(
        val startTimestamp: Double,
        val endTimestamp: Double,
        val wasSwapped: Boolean,
        val wasClamped: Boolean
    )

    private data class PrefixSample(
        val dist: Double,
        val cons: Double,
        val regen: Double,
        val anchorIndex: Int,
        val interpolated: Boolean
    )

    private fun normalizeBounds(rawStart: Double, rawEnd: Double): BoundResult {
        var s = if (rawStart.isFinite()) rawStart else minTimestamp
        var e = if (rawEnd.isFinite()) rawEnd else maxTimestamp
        var swapped = false
        if (s > e) {
            val tmp = s; s = e; e = tmp
            swapped = true
        }
        val clampedS = min(maxTimestamp, max(minTimestamp, s))
        val clampedE = min(maxTimestamp, max(minTimestamp, e))
        val clamped = abs(clampedS - s) > 1e-9 || abs(clampedE - e) > 1e-9
        return BoundResult(clampedS, clampedE, swapped, clamped)
    }

    private fun prefixValues(at: Double, isStartBoundary: Boolean): PrefixSample {
        val idx = lowerBound(at)
        if (idx <= 0) {
            return PrefixSample(prefixDistanceKm[0], prefixConsumedWh[0], prefixRegenWh[0], 0, false)
        }
        if (idx >= pointCount) {
            val last = pointCount - 1
            return PrefixSample(prefixDistanceKm[last], prefixConsumedWh[last], prefixRegenWh[last], last, false)
        }
        if (abs(timestamps[idx] - at) <= 1e-9) {
            return PrefixSample(prefixDistanceKm[idx], prefixConsumedWh[idx], prefixRegenWh[idx], idx, false)
        }
        val left = idx - 1
        val right = idx
        return if (edgeContinuous[left]) {
            val span = timestamps[right] - timestamps[left]
            val frac = if (span > 0.0) min(1.0, max(0.0, (at - timestamps[left]) / span)) else 0.0
            val dist = prefixDistanceKm[left] + (prefixDistanceKm[right] - prefixDistanceKm[left]) * frac
            val cons = prefixConsumedWh[left] + (prefixConsumedWh[right] - prefixConsumedWh[left]) * frac
            val regen = prefixRegenWh[left] + (prefixRegenWh[right] - prefixRegenWh[left]) * frac
            PrefixSample(dist, cons, regen, if (isStartBoundary) left else right, true)
        } else {
            val snapIdx = if (isStartBoundary) right else left
            PrefixSample(prefixDistanceKm[snapIdx], prefixConsumedWh[snapIdx], prefixRegenWh[snapIdx], snapIdx, false)
        }
    }

    private fun lowerBound(target: Double): Int {
        var lo = 0
        var hi = pointCount
        while (lo < hi) {
            val mid = lo + (hi - lo) / 2
            if (timestamps[mid] < target) lo = mid + 1 else hi = mid
        }
        return lo
    }

    private fun upperBound(target: Double): Int {
        var lo = 0
        var hi = pointCount
        while (lo < hi) {
            val mid = lo + (hi - lo) / 2
            if (timestamps[mid] <= target) lo = mid + 1 else hi = mid
        }
        return lo
    }

    companion object {
        private fun isValidSpeed(speedKmh: Double): Boolean = speedKmh.isFinite() && speedKmh >= 0.0
    }
}

// MARK: - Custom Range Selection Engine

object TripRangeSelectionEngine {
    const val MIN_DISTANCE_FOR_GRADE_KM: Double = 0.05
    const val MISSING_SPEED_SENTINEL: Double = -1.0

    fun buildPrefixIndex(
        trip: RideAnalyticsTrip,
        segments: List<TripRangeSegmentBoundary>? = null,
        maxContinuousGapSec: Double = RideAnalyticsThresholds.DEFAULT.maxContinuousGapSec
    ): TripRangePrefixIndex = TripRangePrefixIndex(trip, segments, maxContinuousGapSec)

    fun quickPreview(
        trip: RideAnalyticsTrip,
        startTimestamp: Double,
        endTimestamp: Double,
        segments: List<TripRangeSegmentBoundary>? = null
    ): TripRangeQuickPreview = buildPrefixIndex(trip, segments).quickPreview(startTimestamp, endTimestamp)

    fun fullRangeSelection(
        trip: RideAnalyticsTrip,
        segments: List<TripRangeSegmentBoundary>? = null
    ): TripRangeSelection {
        val norm = normalizeTrack(trip, segments)
        val first = norm.points.firstOrNull()
        val last = norm.points.lastOrNull()
        if (first == null || last == null) {
            return TripRangeSelection(
                startTimestamp = trip.summary.startedAt,
                endTimestamp = trip.summary.endedAt,
                startIndex = -1,
                endIndex = -1
            )
        }
        return TripRangeSelection(
            startTimestamp = first.timestamp,
            endTimestamp = last.timestamp,
            startIndex = 0,
            endIndex = norm.points.size - 1
        )
    }

    fun analyzeByIndex(
        trip: RideAnalyticsTrip,
        startIndex: Int,
        endIndex: Int,
        segments: List<TripRangeSegmentBoundary>? = null,
        manualMarkers: List<TripManualMarker> = emptyList(),
        batteryConfig: RideBatteryConfig = RideBatteryConfig.DEFAULT,
        powerConfig: RidePowerEnergyConfig = RidePowerEnergyConfig.DEFAULT
    ): TripRangeAnalysisReport {
        val norm = normalizeTrack(trip, segments)
        if (norm.points.isEmpty()) {
            return analyze(
                trip = trip,
                startTimestamp = trip.summary.startedAt,
                endTimestamp = trip.summary.endedAt,
                segments = segments,
                manualMarkers = manualMarkers,
                batteryConfig = batteryConfig,
                powerConfig = powerConfig
            )
        }
        var lo = startIndex
        var hi = endIndex
        var wasSwapped = false
        if (lo > hi) {
            val tmp = lo; lo = hi; hi = tmp
            wasSwapped = true
        }
        val maxIdx = norm.points.size - 1
        val clampedLo = min(maxIdx, max(0, lo))
        val clampedHi = min(maxIdx, max(0, hi))
        val wasClamped = (clampedLo != lo) || (clampedHi != hi)

        return analyzeNormalized(
            trip = trip,
            norm = norm,
            rawStart = norm.points[clampedLo].timestamp,
            rawEnd = norm.points[clampedHi].timestamp,
            forceSwapped = wasSwapped,
            forceClamped = wasClamped,
            manualMarkers = manualMarkers,
            batteryConfig = batteryConfig,
            powerConfig = powerConfig
        )
    }

    fun analyze(
        trip: RideAnalyticsTrip,
        startTimestamp: Double,
        endTimestamp: Double,
        segments: List<TripRangeSegmentBoundary>? = null,
        manualMarkers: List<TripManualMarker> = emptyList(),
        batteryConfig: RideBatteryConfig = RideBatteryConfig.DEFAULT,
        powerConfig: RidePowerEnergyConfig = RidePowerEnergyConfig.DEFAULT
    ): TripRangeAnalysisReport {
        val norm = normalizeTrack(trip, segments)
        return analyzeNormalized(
            trip = trip,
            norm = norm,
            rawStart = startTimestamp,
            rawEnd = endTimestamp,
            forceSwapped = false,
            forceClamped = false,
            manualMarkers = manualMarkers,
            batteryConfig = batteryConfig,
            powerConfig = powerConfig
        )
    }

    // MARK: - Core Exact Analysis Pipeline

    private data class RecomputedSubTrip(
        val summary: RideAnalyticsSummary,
        val inSegmentStopDurationSec: Double,
        val betweenSegmentStopDurationSec: Double
    )

    private fun analyzeNormalized(
        trip: RideAnalyticsTrip,
        norm: NormalizedTrackData,
        rawStart: Double,
        rawEnd: Double,
        forceSwapped: Boolean,
        forceClamped: Boolean,
        manualMarkers: List<TripManualMarker>,
        batteryConfig: RideBatteryConfig,
        powerConfig: RidePowerEnergyConfig
    ): TripRangeAnalysisReport {
        val maxGap = RideAnalyticsThresholds.DEFAULT.maxContinuousGapSec
        val pts = norm.points
        if (pts.isEmpty()) {
            return emptyReport(trip, trip.summary.startedAt, trip.summary.endedAt)
        }

        val minT = pts.first().timestamp
        val maxT = pts.last().timestamp

        var s = if (rawStart.isFinite()) rawStart else minT
        var e = if (rawEnd.isFinite()) rawEnd else maxT
        var wasSwapped = forceSwapped
        if (s > e) {
            val tmp = s; s = e; e = tmp
            wasSwapped = true
        }
        val clampedS = min(maxT, max(minT, s))
        val clampedE = min(maxT, max(minT, e))
        val wasClamped = forceClamped || abs(clampedS - s) > 1e-9 || abs(clampedE - e) > 1e-9

        val slicedPoints = mutableListOf<RideAnalyticsTrackPoint>()
        val slicedSegIds = mutableListOf<Int>()
        var isInterpolatedStart = false
        var isInterpolatedEnd = false

        val startPos = lowerBound(pts, clampedS)
        val endPos = upperBound(pts, clampedE)

        // Optional interpolated start point strictly inside a continuous edge
        if (startPos > 0 && startPos < pts.size && abs(pts[startPos].timestamp - clampedS) > 1e-9) {
            val leftIdx = startPos - 1
            val rightIdx = startPos
            val dt = pts[rightIdx].timestamp - pts[leftIdx].timestamp
            val sameSeg = norm.segmentIds[leftIdx] == norm.segmentIds[rightIdx]
            if (sameSeg && dt > 0.0 && dt <= maxGap) {
                val frac = (clampedS - pts[leftIdx].timestamp) / dt
                slicedPoints.add(interpolatePoint(pts[leftIdx], pts[rightIdx], clampedS, frac))
                slicedSegIds.add(norm.segmentIds[leftIdx])
                isInterpolatedStart = true
            }
        }

        // All discrete points strictly within [clampedS, clampedE]
        for (i in startPos until endPos) {
            slicedPoints.add(pts[i])
            slicedSegIds.add(norm.segmentIds[i])
        }

        // Optional interpolated end point strictly inside a continuous edge
        if (clampedE > clampedS + 1e-9 && endPos > 0 && endPos < pts.size) {
            val leftIdx = endPos - 1
            val rightIdx = endPos
            if (abs(pts[leftIdx].timestamp - clampedE) > 1e-9) {
                val dt = pts[rightIdx].timestamp - pts[leftIdx].timestamp
                val sameSeg = norm.segmentIds[leftIdx] == norm.segmentIds[rightIdx]
                if (sameSeg && dt > 0.0 && dt <= maxGap) {
                    val frac = (clampedE - pts[leftIdx].timestamp) / dt
                    val interp = interpolatePoint(pts[leftIdx], pts[rightIdx], clampedE, frac)
                    val lastAdded = slicedPoints.lastOrNull()
                    if (lastAdded == null || abs(lastAdded.timestamp - interp.timestamp) > 1e-9) {
                        slicedPoints.add(interp)
                        slicedSegIds.add(norm.segmentIds[leftIdx])
                        isInterpolatedEnd = true
                    }
                }
            }
        }

        val startIndexInNorm = min(pts.size - 1, max(0, if (isInterpolatedStart) max(0, startPos - 1) else startPos))
        val endIndexInNorm = min(
            pts.size - 1,
            max(startIndexInNorm, if (isInterpolatedEnd) min(pts.size - 1, endPos) else max(0, endPos - 1))
        )

        val selection = TripRangeSelection(
            startTimestamp = clampedS,
            endTimestamp = clampedE,
            startIndex = startIndexInNorm,
            endIndex = endIndexInNorm,
            wasSwapped = wasSwapped,
            wasClamped = wasClamped,
            isInterpolatedStart = isInterpolatedStart,
            isInterpolatedEnd = isInterpolatedEnd
        )

        if (slicedPoints.isEmpty()) {
            return emptyReport(trip, selection)
        }

        // Partition slicedPoints into contiguous segment ranges
        val segmentRanges = mutableListOf<IntRange>()
        var runStart = 0
        for (i in 1 until slicedPoints.size) {
            if (slicedSegIds[i] != slicedSegIds[i - 1]) {
                segmentRanges.add(runStart until i)
                runStart = i
            }
        }
        segmentRanges.add(runStart until slicedPoints.size)

        // 1. Recompute exact core metrics mirroring iOS TripMetricsRecomputer.recompute(...)
        val recomputed = recomputeSubTrip(
            tripId = trip.id,
            trackPoints = slicedPoints,
            segmentRanges = segmentRanges,
            maxGapSec = maxGap,
            updatedAt = clampedE
        )
        val summary = recomputed.summary

        // 2. Build transient in-memory sub-trip (original trip strictly untouched)
        val subTrip = RideAnalyticsTrip(
            summary = summary,
            trackPoints = slicedPoints,
            segmentStartIndices = if (segmentRanges.size > 1) segmentRanges.mapTo(mutableSetOf()) { it.first } else emptySet()
        )

        // 3. Reuse existing ride analyzers
        val batteryReport = RideBatteryAnalyzer.analyze(subTrip, config = batteryConfig)
        val powerReport = RidePowerEnergyAnalyzer.analyze(subTrip, config = powerConfig)
        val behaviorReport = RideBehaviorAnalyzer.analyze(subTrip)
        val proReport = RideProAnalyzer.analyze(subTrip)
        val qualityReport = RideDataQualityAnalyzer.analyze(
            trip = subTrip,
            powerReport = powerReport,
            batteryReport = batteryReport
        )

        // 4. Filter manual markers inside [clampedS, clampedE] and merge into timeline
        val inRangeMarkers = manualMarkers
            .filter { it.timestamp.isFinite() && it.timestamp >= clampedS - 1e-6 && it.timestamp <= clampedE + 1e-6 }
            .sortedWith(compareBy<TripManualMarker> { it.timestamp }.thenBy { it.id })
        val baseTimeline = RideEventTimelineBuilder.build(
            trip = subTrip,
            behavior = behaviorReport,
            power = powerReport,
            battery = batteryReport,
            pro = proReport
        )
        val mergedTimeline = RideEventTimelineBuilder.mergeManualMarkers(
            events = baseTimeline,
            markers = inRangeMarkers,
            tripStartTimestamp = summary.startedAt
        )

        // 5. Effective grade (%) only when endpoints have valid altitude and distance >= 50m
        val effectiveGrade: Double? = run {
            if (summary.distanceKm < MIN_DISTANCE_FOR_GRADE_KM) return@run null
            val validAlts = slicedPoints.filter { hasValidAltitude(it) }
            if (validAlts.size < 2) return@run null
            val altCoverage = validAlts.size.toDouble() / slicedPoints.size.toDouble()
            if (altCoverage < 0.5) return@run null
            val grade = ((validAlts.last().altitudeMeters - validAlts.first().altitudeMeters) / (summary.distanceKm * 1000.0)) * 100.0
            if (grade.isFinite() && abs(grade) <= 40.0) grade else null
        }

        // 6. Electrical extremes & voltage drops
        val startSoc = summary.startSocPercent
        val endSoc = summary.endSocPercent
        val socDelta: Int? = if (startSoc != null && endSoc != null) startSoc - endSoc else null

        val startV = summary.startVoltageV ?: batteryReport.voltage.startVoltageV
        val endV = summary.endVoltageV ?: batteryReport.voltage.endVoltageV
        val minV = batteryReport.voltage.minVoltageV
        val avgV = batteryReport.voltage.avgVoltageV
        val voltageDropV: Double? = if (startV != null && endV != null) startV - endV else batteryReport.voltage.voltageDropV
        val maxVoltageDropV: Double? = when {
            batteryReport.voltage.maxVoltageV != null && minV != null -> max(0.0, batteryReport.voltage.maxVoltageV - minV)
            startV != null && minV != null -> max(0.0, startV - minV)
            else -> null
        }

        val peakDischargeA = batteryReport.cRate.peakDischargeCurrentA ?: summary.peakDischargeCurrentA
        val peakChargeA: Double? = slicedPoints.mapNotNull { it.currentA }
            .filter { it.isFinite() && it > 0.2 }
            .maxOrNull() ?: summary.peakChargeCurrentA

        val netWh = max(0.0, summary.consumedWh - summary.regenWh)
        val crossesSeg = segmentRanges.size > 1

        val qualityNotes = qualityReport.notes.toMutableList()
        if (crossesSeg) {
            qualityNotes.add("选区跨越 ${segmentRanges.size} 个分段边界（段间不虚构里程与能耗）")
        }

        val rangeQuality = TripRangeDataQualitySummary(
            grade = qualityReport.grade,
            pointCount = slicedPoints.size,
            validGpsRatio = qualityReport.validGpsRatio,
            powerCoverageRatio = qualityReport.powerCoverageRatio,
            voltageCoverageRatio = qualityReport.voltageCoverageRatio,
            currentCoverageRatio = qualityReport.currentCoverageRatio,
            gapCount = qualityReport.telemetryGapCount,
            crossesSegmentBoundary = crossesSeg,
            segmentCount = segmentRanges.size,
            notes = qualityNotes
        )

        return TripRangeAnalysisReport(
            tripId = trip.id,
            selection = selection,
            startTimestamp = summary.startedAt,
            endTimestamp = summary.endedAt,
            elapsedDurationSec = summary.durationSec,
            movingDurationSec = summary.movingDurationSec ?: 0.0,
            inSegmentStopDurationSec = recomputed.inSegmentStopDurationSec,
            betweenSegmentStopDurationSec = recomputed.betweenSegmentStopDurationSec,
            totalStopDurationSec = recomputed.inSegmentStopDurationSec + recomputed.betweenSegmentStopDurationSec,
            distanceKm = summary.distanceKm,
            avgSpeedKmh = summary.avgSpeedKmh,
            movingAvgSpeedKmh = summary.movingAvgSpeedKmh,
            maxSpeedKmh = summary.maxSpeedKmh,
            elevationGainMeters = summary.elevationGainMeters,
            elevationLossMeters = summary.elevationLossMeters,
            effectiveGradePercent = effectiveGrade,
            avgPowerWatts = powerReport.power.avgNetPowerWatts,
            avgDischargePowerWatts = powerReport.power.avgDischargePowerWatts,
            peakDischargePowerWatts = summary.peakPowerWatts,
            peakRegenPowerWatts = summary.peakRegenWatts,
            consumedWh = summary.consumedWh,
            regenWh = summary.regenWh,
            netWh = netWh,
            avgWhPerKm = summary.avgWhPerKm,
            startSocPercent = startSoc,
            endSocPercent = endSoc,
            socDeltaPercent = socDelta,
            startVoltageV = startV,
            endVoltageV = endV,
            minVoltageV = minV,
            avgVoltageV = avgV,
            voltageDropV = voltageDropV,
            maxVoltageDropV = maxVoltageDropV,
            avgDischargeCurrentA = batteryReport.cRate.avgDischargeCurrentA,
            peakDischargeCurrentA = peakDischargeA,
            peakChargeCurrentA = peakChargeA,
            maxCellDeltaMv = summary.maxCellDeltaMv ?: batteryReport.cellDelta.maxCellDeltaMv,
            startBatteryTempC = null,
            endBatteryTempC = null,
            batteryTempDeltaC = null,
            timelineEvents = mergedTimeline,
            manualMarkers = inRangeMarkers,
            dataQuality = rangeQuality
        )
    }

    /**
     * Exact sub-trip metrics recomputation matching iOS `TripMetricsRecomputer.recompute(...)`:
     * - Per-segment distance (speed trapezoidal preferred, haversine fallback <= 160 km/h), zero integration across gaps/segment breaks.
     * - Per-segment energy (±15W deadband trapezoidal).
     * - Moving duration (`avgSpeed >= 2.0 km/h`) vs in-segment stop vs between-segment stop.
     * - Unified `RideElevationAccumulator` per segment.
     */
    private fun recomputeSubTrip(
        tripId: String,
        trackPoints: List<RideAnalyticsTrackPoint>,
        segmentRanges: List<IntRange>,
        maxGapSec: Double,
        updatedAt: Double
    ): RecomputedSubTrip {
        val startedAt = trackPoints.first().timestamp
        val endedAt = trackPoints.last().timestamp
        val elapsedSec = max(0.0, endedAt - startedAt)

        var totalDistKm = 0.0
        var totalMovingSec = 0.0
        var inSegmentStopSec = 0.0
        var betweenSegmentStopSec = 0.0
        var maxSpeedKmh = 0.0
        var consumedWh = 0.0
        var regenWh = 0.0
        var peakPowerW = 0.0
        var peakRegenW = 0.0
        var maxCellDeltaMv: Int? = null
        var startSoc: Int? = null
        var endSoc: Int? = null
        var startVoltageV: Double? = null
        var endVoltageV: Double? = null
        var peakDischargeA: Double? = null
        var peakChargeA: Double? = null

        var totalElevGain = 0.0
        var totalElevLoss = 0.0
        var hasElevation = false

        var prevSegEndTs: Double? = null

        for (range in segmentRanges) {
            if (range.isEmpty()) continue
            val segStartTs = trackPoints[range.first].timestamp
            if (prevSegEndTs != null) {
                betweenSegmentStopSec += max(0.0, segStartTs - prevSegEndTs)
            }
            prevSegEndTs = trackPoints[range.last].timestamp

            val elevAcc = RideElevationAccumulator()

            for (i in range) {
                val pt = trackPoints[i]
                if (isValidSpeed(pt.speedKmh)) {
                    maxSpeedKmh = max(maxSpeedKmh, pt.speedKmh)
                }
                val pw = pt.powerWatts
                if (pw != null && pw.isFinite()) {
                    if (pw > 15.0) peakPowerW = max(peakPowerW, pw)
                    else if (pw < -15.0) peakRegenW = max(peakRegenW, abs(pw))
                }
                val cd = pt.cellDeltaMv
                if (cd != null && cd >= 0) {
                    maxCellDeltaMv = maxCellDeltaMv?.let { max(it, cd) } ?: cd
                }
                val soc = pt.socPercent
                if (soc != null && soc in 0..100) {
                    if (startSoc == null) startSoc = soc
                    endSoc = soc
                }
                val v = pt.voltageV
                if (v != null && v.isFinite() && v >= 10.0) {
                    if (startVoltageV == null) startVoltageV = v
                    endVoltageV = v
                }
                val cur = pt.currentA
                if (cur != null && cur.isFinite()) {
                    if (cur < -0.2) {
                        peakDischargeA = peakDischargeA?.let { max(it, -cur) } ?: -cur
                    } else if (cur > 0.2) {
                        peakChargeA = peakChargeA?.let { max(it, cur) } ?: cur
                    }
                }

                val altValid = hasValidAltitude(pt)
                elevAcc.ingest(
                    altitudeMeters = if (altValid) pt.altitudeMeters else null,
                    source = if (altValid) RideAltitudeSource.GPS else RideAltitudeSource.UNKNOWN,
                    speedKmh = if (isValidSpeed(pt.speedKmh)) pt.speedKmh else null,
                    timestamp = pt.timestamp,
                    treatZeroAsInvalid = true
                )

                if (i > range.first) {
                    val prev = trackPoints[i - 1]
                    val dt = pt.timestamp - prev.timestamp
                    if (dt > 0.0 && dt <= maxGapSec) {
                        val prevSpdOk = isValidSpeed(prev.speedKmh)
                        val currSpdOk = isValidSpeed(pt.speedKmh)
                        if (prevSpdOk && currSpdOk) {
                            val avgSpd = 0.5 * (prev.speedKmh + pt.speedKmh)
                            totalDistKm += max(0.0, avgSpd / 3600.0 * dt)
                            if (avgSpd >= 2.0) {
                                totalMovingSec += dt
                            } else {
                                inSegmentStopSec += dt
                            }
                        } else if (RideAnalyticsGeoMath.isValidCoordinate(prev.latitude, prev.longitude) &&
                            RideAnalyticsGeoMath.isValidCoordinate(pt.latitude, pt.longitude)
                        ) {
                            val stepM = RideAnalyticsGeoMath.haversineMeters(
                                prev.latitude, prev.longitude, pt.latitude, pt.longitude
                            )
                            if (stepM.isFinite() && (stepM / dt) * 3.6 <= 160.0) {
                                totalDistKm += stepM / 1000.0
                                if ((stepM / dt) * 3.6 >= 2.0) {
                                    totalMovingSec += dt
                                } else {
                                    inSegmentStopSec += dt
                                }
                            } else {
                                inSegmentStopSec += dt
                            }
                        } else {
                            inSegmentStopSec += dt
                        }

                        val p1 = prev.powerWatts
                        val p2 = pt.powerWatts
                        if (p1 != null && p2 != null && p1.isFinite() && p2.isFinite()) {
                            val avgP = 0.5 * (p1 + p2)
                            if (abs(avgP) >= 15.0) {
                                val wh = abs(avgP) * dt / 3600.0
                                if (avgP > 0.0) consumedWh += wh else regenWh += wh
                            }
                        }
                    } else if (dt > maxGapSec) {
                        inSegmentStopSec += dt
                    }
                }
            }

            if (elevAcc.validSampleCount > 0) {
                hasElevation = true
                totalElevGain += elevAcc.gainMeters
                totalElevLoss += elevAcc.lossMeters
            }
        }

        val avgSpeedKmh = if (elapsedSec > 0.0) totalDistKm / (elapsedSec / 3600.0) else 0.0
        val movingAvgSpeedKmh = if (totalMovingSec >= 1.0) totalDistKm / (totalMovingSec / 3600.0) else null
        val netWh = max(0.0, consumedWh - regenWh)
        val avgWhPerKm: Double? = if (totalDistKm >= 0.05) {
            when {
                netWh > 0.01 -> netWh / totalDistKm
                consumedWh > 0.01 -> consumedWh / totalDistKm
                else -> null
            }
        } else {
            null
        }

        val summary = RideAnalyticsSummary(
            id = tripId,
            startedAt = startedAt,
            endedAt = endedAt,
            durationSec = elapsedSec,
            distanceKm = totalDistKm,
            avgSpeedKmh = avgSpeedKmh,
            maxSpeedKmh = maxSpeedKmh,
            consumedWh = consumedWh,
            regenWh = regenWh,
            avgWhPerKm = avgWhPerKm,
            peakPowerWatts = peakPowerW,
            peakRegenWatts = peakRegenW,
            maxCellDeltaMv = maxCellDeltaMv,
            archiveReason = "range_selection",
            movingDurationSec = totalMovingSec,
            movingAvgSpeedKmh = movingAvgSpeedKmh,
            elevationGainMeters = if (hasElevation) totalElevGain else null,
            elevationLossMeters = if (hasElevation) totalElevLoss else null,
            startSocPercent = startSoc,
            endSocPercent = endSoc,
            startVoltageV = startVoltageV,
            endVoltageV = endVoltageV,
            peakDischargeCurrentA = peakDischargeA,
            peakChargeCurrentA = peakChargeA,
            updatedAt = updatedAt
        )
        return RecomputedSubTrip(
            summary = summary,
            inSegmentStopDurationSec = inSegmentStopSec,
            betweenSegmentStopDurationSec = betweenSegmentStopSec
        )
    }

    internal fun normalizeTrack(
        trip: RideAnalyticsTrip,
        segments: List<TripRangeSegmentBoundary>? = null
    ): NormalizedTrackData {
        val raw = trip.trackPoints
        if (raw.isEmpty()) {
            return NormalizedTrackData(emptyList(), IntArray(0), emptyList(), false)
        }

        data class RawItem(val index: Int, val point: RideAnalyticsTrackPoint, val segId: Int)

        val segs = if (segments != null && segments.size > 1) segments else null
        val segSourceIds: List<String?>
        val rawWithSeg = ArrayList<RawItem>(raw.size)

        if (segs != null) {
            segSourceIds = segs.map { it.sourceTripId ?: trip.id }
            val segLookup = IntArray(raw.size)
            segs.forEachIndexed { sIdx, seg ->
                val lo = max(0, min(raw.size, seg.pointStartIndex))
                val hi = max(lo, min(raw.size, seg.pointStartIndex + seg.pointCount))
                for (idx in lo until hi) {
                    segLookup[idx] = sIdx
                }
            }
            for (i in raw.indices) {
                val pt = raw[i]
                if (pt.timestamp.isFinite()) {
                    rawWithSeg.add(RawItem(i, pt, segLookup[i]))
                }
            }
        } else {
            var segment = 0
            for (i in raw.indices) {
                if (i > 0 && i in trip.segmentStartIndices) segment += 1
                val pt = raw[i]
                if (pt.timestamp.isFinite()) {
                    rawWithSeg.add(RawItem(i, pt, segment))
                }
            }
            segSourceIds = List(segment + 1) { trip.id }
        }

        rawWithSeg.sortWith(compareBy<RawItem> { it.point.timestamp }.thenBy { it.index })

        val points = ArrayList<RideAnalyticsTrackPoint>(rawWithSeg.size)
        val segIdsList = ArrayList<Int>(rawWithSeg.size)
        var lastTs: Double? = null
        for (item in rawWithSeg) {
            if (lastTs != null && item.point.timestamp <= lastTs) continue
            lastTs = item.point.timestamp
            points.add(item.point)
            segIdsList.add(item.segId)
        }

        return NormalizedTrackData(
            points = points,
            segmentIds = segIdsList.toIntArray(),
            segmentSourceIds = segSourceIds,
            hasExplicitMultipleSegments = segSourceIds.size > 1
        )
    }

    private fun interpolatePoint(
        a: RideAnalyticsTrackPoint,
        b: RideAnalyticsTrackPoint,
        timestamp: Double,
        rawFrac: Double
    ): RideAnalyticsTrackPoint {
        val f = min(1.0, max(0.0, rawFrac))
        fun lerp(x: Double, y: Double): Double = x + (y - x) * f
        fun lerpOpt(x: Double?, y: Double?): Double? =
            if (x != null && y != null && x.isFinite() && y.isFinite()) lerp(x, y) else null

        val coordValid = RideAnalyticsGeoMath.isValidCoordinate(a.latitude, a.longitude) &&
            RideAnalyticsGeoMath.isValidCoordinate(b.latitude, b.longitude)
        val lat = if (coordValid) lerp(a.latitude, b.latitude) else 0.0
        val lon = if (coordValid) lerp(a.longitude, b.longitude) else 0.0
        val alt = if (hasValidAltitude(a) && hasValidAltitude(b)) lerp(a.altitudeMeters, b.altitudeMeters) else 0.0
        val spd = if (isValidSpeed(a.speedKmh) && isValidSpeed(b.speedKmh)) max(0.0, lerp(a.speedKmh, b.speedKmh)) else MISSING_SPEED_SENTINEL
        val soc = if (a.socPercent != null && b.socPercent != null) lerp(a.socPercent.toDouble(), b.socPercent.toDouble()).roundToInt() else null
        val cellDelta = if (a.cellDeltaMv != null && b.cellDeltaMv != null) lerp(a.cellDeltaMv.toDouble(), b.cellDeltaMv.toDouble()).roundToInt() else null

        return RideAnalyticsTrackPoint(
            timestamp = timestamp,
            latitude = lat,
            longitude = lon,
            altitudeMeters = alt,
            speedKmh = spd,
            powerWatts = lerpOpt(a.powerWatts, b.powerWatts),
            voltageV = lerpOpt(a.voltageV, b.voltageV),
            currentA = lerpOpt(a.currentA, b.currentA),
            socPercent = soc,
            cellDeltaMv = cellDelta,
            cellDeltaSampleTimestamp = a.cellDeltaSampleTimestamp?.takeIf {
                cellDelta != null && it == b.cellDeltaSampleTimestamp
            },
            gearRaw = a.gearRaw ?: b.gearRaw
        )
    }

    private fun isValidSpeed(speedKmh: Double): Boolean = speedKmh.isFinite() && speedKmh >= 0.0

    private fun hasValidAltitude(pt: RideAnalyticsTrackPoint): Boolean =
        RideAnalyticsGeoMath.isValidCoordinate(pt.latitude, pt.longitude) &&
            pt.altitudeMeters.isFinite() &&
            abs(pt.altitudeMeters) > 0.01

    private fun lowerBound(pts: List<RideAnalyticsTrackPoint>, target: Double): Int {
        var lo = 0
        var hi = pts.size
        while (lo < hi) {
            val mid = lo + (hi - lo) / 2
            if (pts[mid].timestamp < target) lo = mid + 1 else hi = mid
        }
        return lo
    }

    private fun upperBound(pts: List<RideAnalyticsTrackPoint>, target: Double): Int {
        var lo = 0
        var hi = pts.size
        while (lo < hi) {
            val mid = lo + (hi - lo) / 2
            if (pts[mid].timestamp <= target) lo = mid + 1 else hi = mid
        }
        return lo
    }

    private fun emptyReport(
        trip: RideAnalyticsTrip,
        startTimestamp: Double,
        endTimestamp: Double
    ): TripRangeAnalysisReport = emptyReport(
        trip,
        TripRangeSelection(
            startTimestamp = startTimestamp,
            endTimestamp = endTimestamp,
            startIndex = -1,
            endIndex = -1
        )
    )

    private fun emptyReport(
        trip: RideAnalyticsTrip,
        selection: TripRangeSelection
    ): TripRangeAnalysisReport = TripRangeAnalysisReport(
        tripId = trip.id,
        selection = selection,
        startTimestamp = selection.startTimestamp,
        endTimestamp = selection.endTimestamp,
        elapsedDurationSec = max(0.0, selection.endTimestamp - selection.startTimestamp),
        movingDurationSec = 0.0,
        inSegmentStopDurationSec = 0.0,
        betweenSegmentStopDurationSec = 0.0,
        totalStopDurationSec = 0.0,
        distanceKm = 0.0,
        avgSpeedKmh = 0.0,
        movingAvgSpeedKmh = null,
        maxSpeedKmh = 0.0,
        elevationGainMeters = null,
        elevationLossMeters = null,
        effectiveGradePercent = null,
        avgPowerWatts = null,
        avgDischargePowerWatts = null,
        peakDischargePowerWatts = 0.0,
        peakRegenPowerWatts = 0.0,
        consumedWh = 0.0,
        regenWh = 0.0,
        netWh = 0.0,
        avgWhPerKm = null,
        startSocPercent = null,
        endSocPercent = null,
        socDeltaPercent = null,
        startVoltageV = null,
        endVoltageV = null,
        minVoltageV = null,
        avgVoltageV = null,
        voltageDropV = null,
        maxVoltageDropV = null,
        avgDischargeCurrentA = null,
        peakDischargeCurrentA = null,
        peakChargeCurrentA = null,
        maxCellDeltaMv = null,
        timelineEvents = emptyList(),
        manualMarkers = emptyList(),
        dataQuality = TripRangeDataQualitySummary(
            grade = RideDataQualityGrade.D,
            pointCount = 0,
            validGpsRatio = 0.0,
            powerCoverageRatio = 0.0,
            voltageCoverageRatio = 0.0,
            currentCoverageRatio = 0.0,
            gapCount = 0,
            crossesSegmentBoundary = false,
            segmentCount = 0,
            notes = listOf("所选区间内无有效轨迹点")
        )
    )
}
