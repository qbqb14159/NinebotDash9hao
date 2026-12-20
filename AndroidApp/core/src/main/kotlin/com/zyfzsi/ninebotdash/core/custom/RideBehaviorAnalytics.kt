// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.core.custom

import kotlin.math.max
import kotlin.math.min

/**
 * Centralized, cross-platform thresholds for V3 ride analytics (Phase 1A+).
 * Every constant is mirrored 1:1 in `Custom/test_vectors/v3_behavior_and_stops_vectors.json`.
 */
data class RideAnalyticsThresholds(
    val maxContinuousGapSec: Double,
    val movingSpeedThresholdKmh: Double,
    val enterStopSpeedKmh: Double,
    val exitStopSpeedKmh: Double,
    val minStopDurationSec: Double,
    val exitStopMinDurationSec: Double,
    val exitStopMinDisplacementMeters: Double,
    val defaultElectricityPricePerKwh: Double,
    val defaultChargingEfficiency: Double,
    val highConfidenceCoverageThreshold: Double,
    val mediumConfidenceCoverageThreshold: Double,
    val insufficientConfidenceCoverageThreshold: Double
) {
    companion object {
        val DEFAULT: RideAnalyticsThresholds = create()

        fun create(
            maxContinuousGapSec: Double = 5.0,
            movingSpeedThresholdKmh: Double = 2.0,
            enterStopSpeedKmh: Double = 1.5,
            exitStopSpeedKmh: Double = 2.5,
            minStopDurationSec: Double = 5.0,
            exitStopMinDurationSec: Double = 2.0,
            exitStopMinDisplacementMeters: Double = 8.0,
            defaultElectricityPricePerKwh: Double = 1.60,
            defaultChargingEfficiency: Double = 0.88,
            highConfidenceCoverageThreshold: Double = 0.85,
            mediumConfidenceCoverageThreshold: Double = 0.50,
            insufficientConfidenceCoverageThreshold: Double = 0.20
        ): RideAnalyticsThresholds {
            val moving = max(0.1, movingSpeedThresholdKmh)
            val high = min(1.0, max(0.5, highConfidenceCoverageThreshold))
            val medium = min(high, max(0.2, mediumConfidenceCoverageThreshold))
            val insufficient = min(medium, max(0.0, insufficientConfidenceCoverageThreshold))
            return RideAnalyticsThresholds(
                maxContinuousGapSec = max(0.5, maxContinuousGapSec),
                movingSpeedThresholdKmh = moving,
                enterStopSpeedKmh = max(0.0, min(enterStopSpeedKmh, moving)),
                exitStopSpeedKmh = max(moving, exitStopSpeedKmh),
                minStopDurationSec = max(1.0, minStopDurationSec),
                exitStopMinDurationSec = max(0.5, exitStopMinDurationSec),
                exitStopMinDisplacementMeters = max(1.0, exitStopMinDisplacementMeters),
                defaultElectricityPricePerKwh = max(0.0, defaultElectricityPricePerKwh),
                defaultChargingEfficiency = min(1.0, max(0.1, defaultChargingEfficiency)),
                highConfidenceCoverageThreshold = high,
                mediumConfidenceCoverageThreshold = medium,
                insufficientConfidenceCoverageThreshold = insufficient
            )
        }
    }
}

enum class RideAnalyticsConfidence(val rawValue: String) {
    HIGH("high"),
    MEDIUM("medium"),
    LOW("low"),
    INSUFFICIENT("insufficient")
}

enum class RideSpeedZone(val rawValue: String) {
    STATIONARY("stationary"),
    KMH_0_TO_10("kmh0to10"),
    KMH_10_TO_20("kmh10to20"),
    KMH_20_TO_30("kmh20to30"),
    KMH_30_TO_40("kmh30to40"),
    KMH_40_TO_50("kmh40to50"),
    KMH_50_TO_60("kmh50to60"),
    KMH_60_PLUS("kmh60Plus");

    companion object {
        fun classify(
            speedKmh: Double,
            enterStopThresholdKmh: Double,
            movingThresholdKmh: Double
        ): RideSpeedZone? {
            if (speedKmh < enterStopThresholdKmh) return STATIONARY
            if (speedKmh < movingThresholdKmh) return null
            if (speedKmh < 10.0) return KMH_0_TO_10
            if (speedKmh < 20.0) return KMH_10_TO_20
            if (speedKmh < 30.0) return KMH_20_TO_30
            if (speedKmh < 40.0) return KMH_30_TO_40
            if (speedKmh < 50.0) return KMH_40_TO_50
            if (speedKmh < 60.0) return KMH_50_TO_60
            return KMH_60_PLUS
        }

        fun classify(speedKmh: Double, movingThresholdKmh: Double): RideSpeedZone =
            classify(speedKmh, enterStopThresholdKmh = movingThresholdKmh, movingThresholdKmh = movingThresholdKmh)
                ?: STATIONARY
    }
}

data class RideSpeedZoneStat(
    val zone: RideSpeedZone,
    val durationSec: Double,
    val timeRatio: Double,
    val distanceKm: Double,
    val distanceRatio: Double
)

data class RideGearStat(
    val gearRaw: Int,
    val durationSec: Double,
    val timeRatio: Double,
    val distanceKm: Double,
    val distanceRatio: Double
)

data class RideStopEvent(
    val startTimestamp: Double,
    val endTimestamp: Double,
    val durationSec: Double,
    val latitude: Double?,
    val longitude: Double?
)

data class RideValidInterval(
    val startIndex: Int,
    val endIndex: Int,
    val startTimestamp: Double,
    val endTimestamp: Double,
    val dtSec: Double,
    val avgSpeedKmh: Double,
    val distanceKm: Double,
    val gearRaw: Int?
)

data class RideExtractedIntervals(
    val intervals: List<RideValidInterval>,
    val gapCount: Int,
    val gapDurationSec: Double,
    val invalidTimestampPairCount: Int
)

data class RideBehaviorAnalysis(
    val authoritativeSummaryDurationSec: Double,
    val authoritativeSummaryDistanceKm: Double,
    val authoritativeSummaryMovingDurationSec: Double?,
    val validIntervalCount: Int,
    val gapCount: Int,
    val invalidTimestampPairCount: Int,
    val referenceDurationSec: Double,
    val observedValidDurationSec: Double,
    val effectiveMovingDurationSec: Double,
    val effectiveStoppedDurationSec: Double,
    val unknownDurationSec: Double,
    val dataCoverageRatio: Double,
    val movingRatio: Double?,
    val confidence: RideAnalyticsConfidence,
    val stopEvents: List<RideStopEvent>,
    val stopCount: Int,
    val totalConfirmedStopDurationSec: Double,
    val averageStopDurationSec: Double?,
    val longestStopDurationSec: Double?,
    val stopsPerKm: Double?,
    val longestContinuousRideDurationSec: Double,
    val longestContinuousRideDistanceKm: Double,
    val speedP50Kmh: Double?,
    val speedP85Kmh: Double?,
    val speedP95Kmh: Double?,
    val speedZones: List<RideSpeedZoneStat>,
    val gearDistribution: List<RideGearStat>,
    val knownGearDurationSec: Double,
    val gearCoverageRatio: Double
)

/**
 * Pure, stateless, offline analyzer for Phase 1A ride behavior & valid-interval infrastructure.
 * 1:1 port of Swift `RideBehaviorAnalyzer`.
 */
object RideBehaviorAnalyzer {

    fun extractValidIntervals(
        points: List<RideAnalyticsTrackPoint>,
        thresholds: RideAnalyticsThresholds = RideAnalyticsThresholds.DEFAULT
    ): RideExtractedIntervals {
        if (points.size < 2) {
            return RideExtractedIntervals(emptyList(), 0, 0.0, 0)
        }
        val intervals = ArrayList<RideValidInterval>(points.size - 1)
        var gapCount = 0
        var gapDurationSec = 0.0
        var invalidPairs = 0

        var lastGoodIdx: Int? = null
        var lastMonotonicTimestamp: Double? = null
        var inBrokenSpan = false

        for (idx in points.indices) {
            val curr = points[idx]
            if (!curr.timestamp.isFinite()) {
                invalidPairs += 1
                lastGoodIdx = null
                continue
            }
            val prevTime = lastMonotonicTimestamp
            if (prevTime != null && curr.timestamp <= prevTime) {
                invalidPairs += 1
                continue
            }

            val speedValid = curr.speedKmh.isFinite() && curr.speedKmh >= 0.0
            if (!speedValid) {
                invalidPairs += 1
                if (prevTime != null) {
                    gapDurationSec += (curr.timestamp - prevTime)
                    if (!inBrokenSpan) {
                        gapCount += 1
                        inBrokenSpan = true
                    }
                }
                lastMonotonicTimestamp = curr.timestamp
                lastGoodIdx = null
                continue
            }

            val prevIdx = lastGoodIdx
            if (prevIdx != null) {
                val prev = points[prevIdx]
                val dt = curr.timestamp - prev.timestamp
                if (dt > thresholds.maxContinuousGapSec) {
                    gapCount += 1
                    gapDurationSec += dt
                } else {
                    val avgSpeed = (prev.speedKmh + curr.speedKmh) * 0.5
                    val distKm = (avgSpeed * dt) / 3600.0
                    intervals.add(
                        RideValidInterval(
                            startIndex = prevIdx,
                            endIndex = idx,
                            startTimestamp = prev.timestamp,
                            endTimestamp = curr.timestamp,
                            dtSec = dt,
                            avgSpeedKmh = avgSpeed,
                            distanceKm = distKm,
                            gearRaw = prev.gearRaw
                        )
                    )
                }
            } else if (prevTime != null) {
                gapDurationSec += (curr.timestamp - prevTime)
                if (!inBrokenSpan) {
                    gapCount += 1
                }
                inBrokenSpan = false
            }
            lastMonotonicTimestamp = curr.timestamp
            lastGoodIdx = idx
        }
        return RideExtractedIntervals(intervals, gapCount, gapDurationSec, invalidPairs)
    }

    fun analyze(
        trip: RideAnalyticsTrip,
        thresholds: RideAnalyticsThresholds = RideAnalyticsThresholds.DEFAULT
    ): RideBehaviorAnalysis {
        val points = trip.trackPoints
        val authDuration = if (trip.summary.durationSec.isFinite()) max(0.0, trip.summary.durationSec) else 0.0
        val authDistance = if (trip.summary.distanceKm.isFinite()) max(0.0, trip.summary.distanceKm) else 0.0
        val authMoving = trip.summary.movingDurationSec?.takeIf { it.isFinite() && it >= 0.0 }

        val extracted = extractValidIntervals(points, thresholds)
        val intervals = extracted.intervals

        var observedValidDur = 0.0
        var knownClassifiedDist = 0.0
        var effectiveMovingDur = 0.0
        var effectiveStoppedDur = 0.0
        var ambiguousTransitionDur = 0.0

        val zoneDur = HashMap<RideSpeedZone, Double>()
        val zoneDist = HashMap<RideSpeedZone, Double>()
        val gearDur = HashMap<Int, Double>()
        val gearDist = HashMap<Int, Double>()
        var knownGearDur = 0.0
        var knownGearDist = 0.0
        val movingSpeedSamples = ArrayList<Pair<Double, Double>>(intervals.size)

        for (iv in intervals) {
            observedValidDur += iv.dtSec

            if (iv.avgSpeedKmh >= thresholds.movingSpeedThresholdKmh) {
                effectiveMovingDur += iv.dtSec
                movingSpeedSamples.add(iv.avgSpeedKmh to iv.dtSec)
            } else if (iv.avgSpeedKmh < thresholds.enterStopSpeedKmh) {
                effectiveStoppedDur += iv.dtSec
            } else {
                ambiguousTransitionDur += iv.dtSec
            }

            val zone = RideSpeedZone.classify(
                speedKmh = iv.avgSpeedKmh,
                enterStopThresholdKmh = thresholds.enterStopSpeedKmh,
                movingThresholdKmh = thresholds.movingSpeedThresholdKmh
            )
            if (zone != null) {
                zoneDur[zone] = (zoneDur[zone] ?: 0.0) + iv.dtSec
                zoneDist[zone] = (zoneDist[zone] ?: 0.0) + iv.distanceKm
                knownClassifiedDist += iv.distanceKm
            }

            val g = iv.gearRaw
            if (g != null) {
                gearDur[g] = (gearDur[g] ?: 0.0) + iv.dtSec
                gearDist[g] = (gearDist[g] ?: 0.0) + iv.distanceKm
                knownGearDur += iv.dtSec
                knownGearDist += iv.distanceKm
            }
        }

        val (stops, longestRideDur, longestRideDist) = detectStopsAndContinuousRide(
            intervals = intervals,
            points = points,
            thresholds = thresholds
        )

        val totalTrackSpan = observedValidDur + extracted.gapDurationSec
        val refDuration = max(authDuration, totalTrackSpan)
        val uncoveredBoundary = max(0.0, refDuration - totalTrackSpan)
        val unknownDur = extracted.gapDurationSec + ambiguousTransitionDur + uncoveredBoundary
        val knownClassifiedDur = effectiveMovingDur + effectiveStoppedDur
        val coverageRatio = if (refDuration > 0.0) min(1.0, max(0.0, knownClassifiedDur / refDuration)) else 0.0
        val movingRatio = if (knownClassifiedDur > 0.0) (effectiveMovingDur / knownClassifiedDur) else null

        val confidence = when {
            intervals.isEmpty() || coverageRatio < thresholds.insufficientConfidenceCoverageThreshold ->
                RideAnalyticsConfidence.INSUFFICIENT
            coverageRatio < thresholds.mediumConfidenceCoverageThreshold ->
                RideAnalyticsConfidence.LOW
            coverageRatio < thresholds.highConfidenceCoverageThreshold ->
                RideAnalyticsConfidence.MEDIUM
            else ->
                RideAnalyticsConfidence.HIGH
        }

        val totalConfirmedStopDur = stops.sumOf { it.durationSec }
        val avgStopDur = if (stops.isEmpty()) null else (totalConfirmedStopDur / stops.size.toDouble())
        val longestStopDur = stops.maxOfOrNull { it.durationSec }
        val stopsPerKm = if (authDistance >= 0.5) (stops.size.toDouble() / authDistance) else null

        val speedZones = RideSpeedZone.entries.map { z ->
            val d = zoneDur[z] ?: 0.0
            val dist = zoneDist[z] ?: 0.0
            RideSpeedZoneStat(
                zone = z,
                durationSec = d,
                timeRatio = if (knownClassifiedDur > 0.0) (d / knownClassifiedDur) else 0.0,
                distanceKm = dist,
                distanceRatio = if (knownClassifiedDist > 0.0) (dist / knownClassifiedDist) else 0.0
            )
        }

        val gearStats = gearDur.keys.sorted().map { g ->
            val d = gearDur[g] ?: 0.0
            val dist = gearDist[g] ?: 0.0
            RideGearStat(
                gearRaw = g,
                durationSec = d,
                timeRatio = if (knownGearDur > 0.0) (d / knownGearDur) else 0.0,
                distanceKm = dist,
                distanceRatio = if (knownGearDist > 0.0) (dist / knownGearDist) else 0.0
            )
        }

        return RideBehaviorAnalysis(
            authoritativeSummaryDurationSec = authDuration,
            authoritativeSummaryDistanceKm = authDistance,
            authoritativeSummaryMovingDurationSec = authMoving,
            validIntervalCount = intervals.size,
            gapCount = extracted.gapCount,
            invalidTimestampPairCount = extracted.invalidTimestampPairCount,
            referenceDurationSec = refDuration,
            observedValidDurationSec = observedValidDur,
            effectiveMovingDurationSec = effectiveMovingDur,
            effectiveStoppedDurationSec = effectiveStoppedDur,
            unknownDurationSec = unknownDur,
            dataCoverageRatio = coverageRatio,
            movingRatio = movingRatio,
            confidence = confidence,
            stopEvents = stops,
            stopCount = stops.size,
            totalConfirmedStopDurationSec = totalConfirmedStopDur,
            averageStopDurationSec = avgStopDur,
            longestStopDurationSec = longestStopDur,
            stopsPerKm = stopsPerKm,
            longestContinuousRideDurationSec = longestRideDur,
            longestContinuousRideDistanceKm = longestRideDist,
            speedP50Kmh = weightedQuantile(movingSpeedSamples, 0.50),
            speedP85Kmh = weightedQuantile(movingSpeedSamples, 0.85),
            speedP95Kmh = weightedQuantile(movingSpeedSamples, 0.95),
            speedZones = speedZones,
            gearDistribution = gearStats,
            knownGearDurationSec = knownGearDur,
            gearCoverageRatio = if (observedValidDur > 0.0) (knownGearDur / observedValidDur) else 0.0
        )
    }

    private sealed interface StopState {
        data object Riding : StopState
        data class Candidate(
            val start: Double,
            val end: Double,
            val dur: Double,
            val lat: Double?,
            val lon: Double?
        ) : StopState

        data class Stopped(
            val start: Double,
            val end: Double,
            val stopDur: Double,
            val pendingMoveDur: Double,
            val pendingMoveDist: Double,
            val pendingFastExitDur: Double,
            val lat: Double?,
            val lon: Double?
        ) : StopState
    }

    private fun detectStopsAndContinuousRide(
        intervals: List<RideValidInterval>,
        points: List<RideAnalyticsTrackPoint>,
        thresholds: RideAnalyticsThresholds
    ): Triple<List<RideStopEvent>, Double, Double> {
        val stops = ArrayList<RideStopEvent>()
        var state: StopState = StopState.Riding
        var curRideDur = 0.0
        var curRideDist = 0.0
        var maxRideDur = 0.0
        var maxRideDist = 0.0
        var prevEndIdx: Int? = null

        fun flushActiveStop() {
            val cur = state
            if (cur is StopState.Stopped && cur.stopDur >= thresholds.minStopDurationSec) {
                stops.add(
                    RideStopEvent(
                        startTimestamp = cur.start,
                        endTimestamp = cur.end,
                        durationSec = cur.stopDur,
                        latitude = cur.lat,
                        longitude = cur.lon
                    )
                )
            }
            state = StopState.Riding
        }

        fun validCoord(idx: Int): Pair<Double?, Double?> {
            val p = points[idx]
            return if (RideAnalyticsGeoMath.isValidCoordinate(p.latitude, p.longitude)) {
                p.latitude to p.longitude
            } else {
                null to null
            }
        }

        fun hasMovedFarEnough(anchorLat: Double?, anchorLon: Double?, toIndex: Int): Boolean {
            if (anchorLat == null || anchorLon == null) return false
            val (cLat, cLon) = validCoord(toIndex)
            if (cLat == null || cLon == null) return false
            return RideAnalyticsGeoMath.haversineMeters(anchorLat, anchorLon, cLat, cLon) >= thresholds.exitStopMinDisplacementMeters
        }

        fun startStopCandidate(iv: RideValidInterval) {
            val (lat, lon) = validCoord(iv.startIndex)
            if (iv.dtSec >= thresholds.minStopDurationSec) {
                state = StopState.Stopped(
                    start = iv.startTimestamp,
                    end = iv.endTimestamp,
                    stopDur = iv.dtSec,
                    pendingMoveDur = 0.0,
                    pendingMoveDist = 0.0,
                    pendingFastExitDur = 0.0,
                    lat = lat,
                    lon = lon
                )
                curRideDur = 0.0
                curRideDist = 0.0
            } else {
                state = StopState.Candidate(
                    start = iv.startTimestamp,
                    end = iv.endTimestamp,
                    dur = iv.dtSec,
                    lat = lat,
                    lon = lon
                )
            }
        }

        for (iv in intervals) {
            val lastEnd = prevEndIdx
            if (lastEnd != null && iv.startIndex != lastEnd) {
                flushActiveStop()
                curRideDur = 0.0
                curRideDist = 0.0
            }
            prevEndIdx = iv.endIndex

            val isClearStop = iv.avgSpeedKmh < thresholds.enterStopSpeedKmh
            val isGrayZone = !isClearStop && iv.avgSpeedKmh < thresholds.movingSpeedThresholdKmh
            val isAboveExit = iv.avgSpeedKmh >= thresholds.exitStopSpeedKmh
            val isLowMoving = !isClearStop && !isGrayZone && !isAboveExit

            when (val cur = state) {
                is StopState.Riding -> {
                    if (isClearStop) {
                        startStopCandidate(iv)
                    } else if (isLowMoving || isAboveExit) {
                        curRideDur += iv.dtSec
                        curRideDist += iv.distanceKm
                        maxRideDur = max(maxRideDur, curRideDur)
                        maxRideDist = max(maxRideDist, curRideDist)
                    }
                }

                is StopState.Candidate -> {
                    if (isClearStop) {
                        val newDur = cur.dur + iv.dtSec
                        if (newDur >= thresholds.minStopDurationSec) {
                            state = StopState.Stopped(
                                start = cur.start,
                                end = iv.endTimestamp,
                                stopDur = newDur,
                                pendingMoveDur = 0.0,
                                pendingMoveDist = 0.0,
                                pendingFastExitDur = 0.0,
                                lat = cur.lat,
                                lon = cur.lon
                            )
                            curRideDur = 0.0
                            curRideDist = 0.0
                        } else {
                            state = cur.copy(end = iv.endTimestamp, dur = newDur)
                        }
                    } else if (isGrayZone) {
                        state = StopState.Riding
                    } else {
                        state = StopState.Riding
                        curRideDur += iv.dtSec
                        curRideDist += iv.distanceKm
                        maxRideDur = max(maxRideDur, curRideDur)
                        maxRideDist = max(maxRideDist, curRideDist)
                    }
                }

                is StopState.Stopped -> {
                    if (isClearStop) {
                        state = StopState.Stopped(
                            start = cur.start,
                            end = iv.endTimestamp,
                            stopDur = cur.stopDur + iv.dtSec,
                            pendingMoveDur = 0.0,
                            pendingMoveDist = 0.0,
                            pendingFastExitDur = 0.0,
                            lat = cur.lat,
                            lon = cur.lon
                        )
                    } else if (isGrayZone) {
                        flushActiveStop()
                    } else if (isLowMoving) {
                        val nextMoveDur = cur.pendingMoveDur + iv.dtSec
                        val nextMoveDist = cur.pendingMoveDist + iv.distanceKm
                        if (hasMovedFarEnough(cur.lat, cur.lon, iv.endIndex)) {
                            flushActiveStop()
                            curRideDur = nextMoveDur
                            curRideDist = nextMoveDist
                            maxRideDur = max(maxRideDur, curRideDur)
                            maxRideDist = max(maxRideDist, curRideDist)
                        } else {
                            state = cur.copy(
                                pendingMoveDur = nextMoveDur,
                                pendingMoveDist = nextMoveDist,
                                pendingFastExitDur = 0.0
                            )
                        }
                    } else {
                        val nextMoveDur = cur.pendingMoveDur + iv.dtSec
                        val nextMoveDist = cur.pendingMoveDist + iv.distanceKm
                        val nextFastExitDur = cur.pendingFastExitDur + iv.dtSec
                        if (nextFastExitDur >= thresholds.exitStopMinDurationSec ||
                            hasMovedFarEnough(cur.lat, cur.lon, iv.endIndex)
                        ) {
                            flushActiveStop()
                            curRideDur = nextMoveDur
                            curRideDist = nextMoveDist
                            maxRideDur = max(maxRideDur, curRideDur)
                            maxRideDist = max(maxRideDist, curRideDist)
                        } else {
                            state = cur.copy(
                                pendingMoveDur = nextMoveDur,
                                pendingMoveDist = nextMoveDist,
                                pendingFastExitDur = nextFastExitDur
                            )
                        }
                    }
                }
            }
        }
        flushActiveStop()
        return Triple(stops, maxRideDur, maxRideDist)
    }

    private fun weightedQuantile(
        samples: List<Pair<Double, Double>>,
        quantile: Double
    ): Double? {
        val totalWeight = samples.sumOf { it.second }
        if (totalWeight <= 0.0) return null
        val sorted = samples.sortedBy { it.first }
        val target = min(1.0, max(0.0, quantile)) * totalWeight
        var cumulative = 0.0
        for (item in sorted) {
            cumulative += item.second
            if (cumulative + 1e-12 >= target) {
                return item.first
            }
        }
        return sorted.lastOrNull()?.first
    }
}
