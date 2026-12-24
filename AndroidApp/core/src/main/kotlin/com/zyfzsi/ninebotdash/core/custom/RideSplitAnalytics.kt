// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.core.custom

import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min

enum class RideSplitLengthPreset(val km: Double) {
    M500(0.5),
    KM1(1.0),
    KM2(2.0),
    KM5(5.0)
}

data class RideSplitConfig(
    val splitLengthKm: Double,
    val thresholds: RideAnalyticsThresholds,
    val powerEnergyConfig: RidePowerEnergyConfig,
    val elevationHysteresisMeters: Double,
    val minCoverageRatio: Double,
    val minDistanceForEfficiencyKm: Double
) {
    companion object {
        val DEFAULT: RideSplitConfig = create()

        fun create(
            splitLengthKm: Double = RideSplitLengthPreset.KM1.km,
            thresholds: RideAnalyticsThresholds = RideAnalyticsThresholds.DEFAULT,
            powerEnergyConfig: RidePowerEnergyConfig = RidePowerEnergyConfig.DEFAULT,
            elevationHysteresisMeters: Double = RideElevationAccumulator.DEFAULT_ELEVATION_HYSTERESIS_METERS,
            minCoverageRatio: Double = 0.85,
            minDistanceForEfficiencyKm: Double = 0.10
        ): RideSplitConfig {
            return RideSplitConfig(
                splitLengthKm = max(0.05, if (splitLengthKm.isFinite()) splitLengthKm else 1.0),
                thresholds = thresholds,
                powerEnergyConfig = powerEnergyConfig,
                elevationHysteresisMeters = max(
                    0.0,
                    if (elevationHysteresisMeters.isFinite()) elevationHysteresisMeters else RideElevationAccumulator.DEFAULT_ELEVATION_HYSTERESIS_METERS
                ),
                minCoverageRatio = min(1.0, max(0.0, minCoverageRatio)),
                minDistanceForEfficiencyKm = max(0.0, minDistanceForEfficiencyKm)
            )
        }

        fun fromPreset(
            preset: RideSplitLengthPreset,
            thresholds: RideAnalyticsThresholds = RideAnalyticsThresholds.DEFAULT
        ): RideSplitConfig = create(splitLengthKm = preset.km, thresholds = thresholds)
    }
}

data class RideSplitSegment(
    val index: Int,
    val startDistanceKm: Double,
    val endDistanceKm: Double,
    val targetDistanceKm: Double,
    val actualDistanceKm: Double,
    val isPartialTail: Boolean,
    val startTimestamp: Double,
    val endTimestamp: Double,
    val validDurationSec: Double,
    val movingDurationSec: Double,
    val stoppedDurationSec: Double,
    val grayZoneDurationSec: Double,
    val avgSpeedKmh: Double?,
    val movingAvgSpeedKmh: Double?,
    val maxSpeedKmh: Double,
    val validPowerDurationSec: Double,
    val powerCoverageRatio: Double,
    val avgDischargePowerWatts: Double?,
    val avgNetPowerWatts: Double?,
    val consumedWh: Double?,
    val regenWh: Double?,
    val netWh: Double?,
    val whPerKm: Double?,
    val powerUnavailableReason: RideMetricUnavailableReason?,
    val efficiencyUnavailableReason: RideMetricUnavailableReason?,
    val elevationCoverageRatio: Double,
    val elevationGainMeters: Double?,
    val elevationLossMeters: Double?,
    val elevationUnavailableReason: RideMetricUnavailableReason?,
    val stopCount: Int,
    val startSocPercent: Int?,
    val endSocPercent: Int?,
    val socDeltaPercent: Int?
)

data class RideSplitTotalsCheck(
    val trackDistanceKm: Double,
    val splitsDistanceKm: Double,
    val trackValidDurationSec: Double,
    val splitsValidDurationSec: Double,
    val trackMovingDurationSec: Double,
    val splitsMovingDurationSec: Double,
    val trackStoppedDurationSec: Double,
    val splitsStoppedDurationSec: Double,
    val trackConsumedWh: Double,
    val splitsConsumedWh: Double,
    val trackRegenWh: Double,
    val splitsRegenWh: Double,
    val trackElevationGainMeters: Double,
    val splitsElevationGainMeters: Double,
    val trackElevationLossMeters: Double,
    val splitsElevationLossMeters: Double,
    val trackStopCount: Int,
    val splitsStopCount: Int
)

data class RideSplitReport(
    val splitLengthKm: Double,
    val segments: List<RideSplitSegment>,
    val totalsCheck: RideSplitTotalsCheck,
    val unavailableReason: RideMetricUnavailableReason?
)

object RideSplitAnalyzer {

    private class SegmentBuilder(
        val index: Int,
        val startDistanceKm: Double,
        val targetDistanceKm: Double
    ) {
        var distanceKm = 0.0
        var startTimestamp: Double? = null
        var endTimestamp: Double? = null
        var validDurationSec = 0.0
        var movingDurationSec = 0.0
        var stoppedDurationSec = 0.0
        var grayZoneDurationSec = 0.0
        var movingDistanceKm = 0.0
        var maxSpeedKmh = 0.0
        var validPowerDurationSec = 0.0
        var dischargeDurationSec = 0.0
        var dischargeWattSec = 0.0
        var netWattSec = 0.0
        var consumedWh = 0.0
        var regenWh = 0.0
        var validElevationDurationSec = 0.0
        var elevationGainMeters = 0.0
        var elevationLossMeters = 0.0
        var stopCount = 0
        var startSocPercent: Int? = null
        var endSocPercent: Int? = null

        fun recordSoc(raw: Int?) {
            if (raw == null || raw !in 0..100) return
            if (startSocPercent == null) startSocPercent = raw
            endSocPercent = raw
        }
    }

    fun analyze(
        trip: RideAnalyticsTrip,
        config: RideSplitConfig = RideSplitConfig.DEFAULT
    ): RideSplitReport {
        val points = trip.trackPoints
        val intervals = RideBehaviorAnalyzer.extractValidIntervals(points, config.thresholds).intervals
        val splitLen = config.splitLengthKm

        if (intervals.isEmpty()) {
            val zero = RideSplitTotalsCheck(
                trackDistanceKm = 0.0, splitsDistanceKm = 0.0,
                trackValidDurationSec = 0.0, splitsValidDurationSec = 0.0,
                trackMovingDurationSec = 0.0, splitsMovingDurationSec = 0.0,
                trackStoppedDurationSec = 0.0, splitsStoppedDurationSec = 0.0,
                trackConsumedWh = 0.0, splitsConsumedWh = 0.0,
                trackRegenWh = 0.0, splitsRegenWh = 0.0,
                trackElevationGainMeters = 0.0, splitsElevationGainMeters = 0.0,
                trackElevationLossMeters = 0.0, splitsElevationLossMeters = 0.0,
                trackStopCount = 0, splitsStopCount = 0
            )
            return RideSplitReport(
                splitLengthKm = splitLen,
                segments = emptyList(),
                totalsCheck = zero,
                unavailableReason = RideMetricUnavailableReason.NO_VALID_TRACK_INTERVALS
            )
        }

        val behavior = RideBehaviorAnalyzer.analyze(trip, config.thresholds)
        val pCfg = config.powerEnergyConfig
        val thr = config.thresholds
        val builders = ArrayList<SegmentBuilder>()
        var active = SegmentBuilder(index = 1, startDistanceKm = 0.0, targetDistanceKm = splitLen)

        var trackDistanceKm = 0.0
        var trackValidDur = 0.0
        var trackMovingDur = 0.0
        var trackStoppedDur = 0.0
        var trackConsumedWh = 0.0
        var trackRegenWh = 0.0
        var trackElevGain = 0.0
        var trackElevLoss = 0.0
        var prevEndIdx: Int? = null
        val elevAccumulator = RideElevationAccumulator(
            hysteresisOverrideMeters = config.elevationHysteresisMeters,
            minMovingSpeedKmh = RideElevationAccumulator.DEFAULT_MIN_MOVING_SPEED_KMH,
            maxContinuousGapSec = config.thresholds.maxContinuousGapSec
        )

        fun advanceSegmentIfFull() {
            if (active.distanceKm + 1e-12 >= splitLen) {
                builders.add(active)
                val nextIdx = builders.size + 1
                active = SegmentBuilder(
                    index = nextIdx,
                    startDistanceKm = (nextIdx - 1).toDouble() * splitLen,
                    targetDistanceKm = splitLen
                )
            }
        }

        for (iv in intervals) {
            if (prevEndIdx != null && iv.startIndex != prevEndIdx) {
                elevAccumulator.breakContinuity()
            }
            prevEndIdx = iv.endIndex

            val p0 = points[iv.startIndex]
            val p1 = points[iv.endIndex]
            val isMoving = iv.avgSpeedKmh >= thr.movingSpeedThresholdKmh
            val isStopped = iv.avgSpeedKmh < thr.enterStopSpeedKmh

            trackDistanceKm += iv.distanceKm
            trackValidDur += iv.dtSec
            if (isMoving) trackMovingDur += iv.dtSec else if (isStopped) trackStoppedDur += iv.dtSec

            val p0Power = p0.powerWatts
            val p1Power = p1.powerWatts
            val powerValid = iv.dtSec <= pCfg.maxPowerGapSec &&
                p0Power != null && p0Power.isFinite() &&
                p1Power != null && p1Power.isFinite()
            val p0Db = if (powerValid && p0Power != null) RidePowerAnalyzer.applyDeadband(p0Power, pCfg.powerDeadbandWatts) else 0.0
            val p1Db = if (powerValid && p1Power != null) RidePowerAnalyzer.applyDeadband(p1Power, pCfg.powerDeadbandWatts) else 0.0
            if (powerValid) {
                val fullStep = EnergyCredibilityPolicy.trapezoidalEnergyWh(p0Db, p1Db, iv.dtSec)
                trackConsumedWh += fullStep.dischargeWh
                trackRegenWh += fullStep.regenWh
            }

            // Unified 3.0m elevation hysteresis & low-speed freeze evaluated strictly once per raw interval
            // (invariant across split presets and identical to live CustomRideSessionHub accumulation).
            val elevValid = RideElevationAccumulator.isValidAltitude(p0.altitudeMeters, treatZeroAsInvalid = true) &&
                RideElevationAccumulator.isValidAltitude(p1.altitudeMeters, treatZeroAsInvalid = true)
            var ivElevGain = 0.0
            var ivElevLoss = 0.0
            if (elevValid) {
                if (elevAccumulator.anchorAltitudeMeters == null) {
                    elevAccumulator.ingest(
                        altitudeMeters = p0.altitudeMeters,
                        source = RideAltitudeSource.GPS,
                        speedKmh = iv.avgSpeedKmh,
                        timestamp = iv.startTimestamp,
                        treatZeroAsInvalid = true
                    )
                }
                val stepElev = elevAccumulator.ingest(
                    altitudeMeters = p1.altitudeMeters,
                    source = RideAltitudeSource.GPS,
                    speedKmh = iv.avgSpeedKmh,
                    timestamp = iv.endTimestamp,
                    treatZeroAsInvalid = true
                )
                ivElevGain = stepElev.gainDelta
                ivElevLoss = stepElev.lossDelta
                trackElevGain += ivElevGain
                trackElevLoss += ivElevLoss
            } else {
                elevAccumulator.breakContinuity()
            }

            fun accumulate(
                t0: Double, t1: Double, subDt: Double, subDist: Double,
                v0: Double, v1: Double, pw0: Double, pw1: Double,
                subElevGain: Double, subElevLoss: Double, atStart: Boolean, atEnd: Boolean
            ) {
                if (active.startTimestamp == null) active.startTimestamp = t0
                active.endTimestamp = t1
                active.distanceKm += subDist
                active.validDurationSec += subDt
                if (isMoving) {
                    active.movingDurationSec += subDt
                    active.movingDistanceKm += subDist
                } else if (isStopped) {
                    active.stoppedDurationSec += subDt
                } else {
                    active.grayZoneDurationSec += subDt
                }
                active.maxSpeedKmh = max(active.maxSpeedKmh, max(v0, v1))

                if (powerValid) {
                    val step = EnergyCredibilityPolicy.trapezoidalEnergyWh(pw0, pw1, subDt)
                    active.validPowerDurationSec += subDt
                    active.consumedWh += step.dischargeWh
                    active.regenWh += step.regenWh
                    active.netWattSec += 0.5 * (pw0 + pw1) * subDt
                    val (posInt, posDur) = RidePowerAnalyzer.positiveIntegralAndDuration(pw0, pw1, subDt)
                    active.dischargeWattSec += posInt
                    active.dischargeDurationSec += posDur
                }

                if (elevValid) {
                    active.validElevationDurationSec += subDt
                    active.elevationGainMeters += subElevGain
                    active.elevationLossMeters += subElevLoss
                }
                if (atStart) active.recordSoc(p0.socPercent)
                if (atEnd) active.recordSoc(p1.socPercent)
            }

            if (iv.distanceKm <= 1e-12) {
                accumulate(
                    t0 = iv.startTimestamp, t1 = iv.endTimestamp, subDt = iv.dtSec, subDist = 0.0,
                    v0 = p0.speedKmh, v1 = p1.speedKmh, pw0 = p0Db, pw1 = p1Db,
                    subElevGain = ivElevGain, subElevLoss = ivElevLoss, atStart = true, atEnd = true
                )
                continue
            }

            var remDist = iv.distanceKm
            var remDt = iv.dtSec
            var remGain = ivElevGain
            var remLoss = ivElevLoss
            var curT = iv.startTimestamp
            var curV = p0.speedKmh
            var curP = p0Db
            var isFirstSub = true
            while (remDist > 1e-12) {
                advanceSegmentIfFull()
                val room = max(0.0, splitLen - active.distanceKm)
                val takeAll = remDist <= room + 1e-12
                val u = if (takeAll) 1.0 else min(1.0, room / remDist)
                val subDist = if (takeAll) remDist else room
                val subDt = remDt * u
                val subGain = if (takeAll) remGain else remGain * u
                val subLoss = if (takeAll) remLoss else remLoss * u
                val nextT = if (takeAll) iv.endTimestamp else (curT + subDt)
                val nextV = if (takeAll) p1.speedKmh else (curV + (p1.speedKmh - curV) * u)
                val nextP = if (takeAll) p1Db else (curP + (p1Db - curP) * u)

                accumulate(
                    t0 = curT, t1 = nextT, subDt = subDt, subDist = subDist,
                    v0 = curV, v1 = nextV, pw0 = curP, pw1 = nextP,
                    subElevGain = subGain, subElevLoss = subLoss, atStart = isFirstSub, atEnd = takeAll
                )
                remDist = if (takeAll) 0.0 else max(0.0, remDist - subDist)
                remDt = if (takeAll) 0.0 else max(0.0, remDt - subDt)
                remGain = if (takeAll) 0.0 else max(0.0, remGain - subGain)
                remLoss = if (takeAll) 0.0 else max(0.0, remLoss - subLoss)
                curT = nextT
                curV = nextV
                curP = nextP
                isFirstSub = false
            }
        }

        if (active.validDurationSec > 0.0 || builders.isEmpty()) {
            builders.add(active)
        }

        for (stop in behavior.stopEvents) {
            val idx = builders.indexOfLast {
                (it.startTimestamp ?: Double.POSITIVE_INFINITY) <= stop.startTimestamp + 1e-9
            }.let { if (it >= 0) it else 0 }
            builders[idx].stopCount += 1
        }

        var splitsDist = 0.0
        var splitsValid = 0.0
        var splitsMoving = 0.0
        var splitsStopped = 0.0
        var splitsConsumed = 0.0
        var splitsRegen = 0.0
        var splitsElevGain = 0.0
        var splitsElevLoss = 0.0
        var splitsStops = 0

        val segments = builders.map { b ->
            splitsDist += b.distanceKm
            splitsValid += b.validDurationSec
            splitsMoving += b.movingDurationSec
            splitsStopped += b.stoppedDurationSec
            splitsConsumed += b.consumedWh
            splitsRegen += b.regenWh
            splitsElevGain += b.elevationGainMeters
            splitsElevLoss += b.elevationLossMeters
            splitsStops += b.stopCount

            val powerCov = if (b.validDurationSec > 0.0) min(1.0, b.validPowerDurationSec / b.validDurationSec) else 0.0
            val hasPower = b.validPowerDurationSec > 0.0
            val (whPerKm, effReason) = segmentEfficiency(
                hasPower = hasPower,
                distanceKm = b.distanceKm,
                powerCov = powerCov,
                consumedWh = b.consumedWh,
                regenWh = b.regenWh,
                config = config
            )
            val elevCov = if (b.validDurationSec > 0.0) min(1.0, b.validElevationDurationSec / b.validDurationSec) else 0.0
            val elevAvailable = b.validElevationDurationSec > 0.0 && elevCov + 1e-12 >= config.minCoverageRatio
            val elevReason = when {
                elevAvailable -> null
                b.validElevationDurationSec <= 0.0 -> RideMetricUnavailableReason.NO_ELEVATION_DATA
                else -> RideMetricUnavailableReason.INSUFFICIENT_COVERAGE
            }

            RideSplitSegment(
                index = b.index,
                startDistanceKm = b.startDistanceKm,
                endDistanceKm = b.startDistanceKm + b.distanceKm,
                targetDistanceKm = b.targetDistanceKm,
                actualDistanceKm = b.distanceKm,
                isPartialTail = b.distanceKm < splitLen - 1e-9,
                startTimestamp = b.startTimestamp ?: intervals[0].startTimestamp,
                endTimestamp = b.endTimestamp ?: intervals[0].endTimestamp,
                validDurationSec = b.validDurationSec,
                movingDurationSec = b.movingDurationSec,
                stoppedDurationSec = b.stoppedDurationSec,
                grayZoneDurationSec = b.grayZoneDurationSec,
                avgSpeedKmh = if (b.validDurationSec > 0.0) (b.distanceKm / (b.validDurationSec / 3600.0)) else null,
                movingAvgSpeedKmh = if (b.movingDurationSec > 0.0) (b.movingDistanceKm / (b.movingDurationSec / 3600.0)) else null,
                maxSpeedKmh = b.maxSpeedKmh,
                validPowerDurationSec = b.validPowerDurationSec,
                powerCoverageRatio = powerCov,
                avgDischargePowerWatts = if (b.dischargeDurationSec > 0.0) (b.dischargeWattSec / b.dischargeDurationSec) else null,
                avgNetPowerWatts = if (hasPower) (b.netWattSec / b.validPowerDurationSec) else null,
                consumedWh = if (hasPower) b.consumedWh else null,
                regenWh = if (hasPower) b.regenWh else null,
                netWh = if (hasPower) (b.consumedWh - b.regenWh) else null,
                whPerKm = whPerKm,
                powerUnavailableReason = if (hasPower) null else RideMetricUnavailableReason.NO_POWER_DATA,
                efficiencyUnavailableReason = effReason,
                elevationCoverageRatio = elevCov,
                elevationGainMeters = if (elevAvailable) b.elevationGainMeters else null,
                elevationLossMeters = if (elevAvailable) b.elevationLossMeters else null,
                elevationUnavailableReason = elevReason,
                stopCount = b.stopCount,
                startSocPercent = b.startSocPercent,
                endSocPercent = b.endSocPercent,
                socDeltaPercent = if (b.startSocPercent != null && b.endSocPercent != null) {
                    b.startSocPercent!! - b.endSocPercent!!
                } else {
                    null
                }
            )
        }

        val totals = RideSplitTotalsCheck(
            trackDistanceKm = trackDistanceKm,
            splitsDistanceKm = splitsDist,
            trackValidDurationSec = trackValidDur,
            splitsValidDurationSec = splitsValid,
            trackMovingDurationSec = trackMovingDur,
            splitsMovingDurationSec = splitsMoving,
            trackStoppedDurationSec = trackStoppedDur,
            splitsStoppedDurationSec = splitsStopped,
            trackConsumedWh = trackConsumedWh,
            splitsConsumedWh = splitsConsumed,
            trackRegenWh = trackRegenWh,
            splitsRegenWh = splitsRegen,
            trackElevationGainMeters = trackElevGain,
            splitsElevationGainMeters = splitsElevGain,
            trackElevationLossMeters = trackElevLoss,
            splitsElevationLossMeters = splitsElevLoss,
            trackStopCount = behavior.stopCount,
            splitsStopCount = splitsStops
        )
        return RideSplitReport(
            splitLengthKm = splitLen,
            segments = segments,
            totalsCheck = totals,
            unavailableReason = null
        )
    }

    private fun segmentEfficiency(
        hasPower: Boolean,
        distanceKm: Double,
        powerCov: Double,
        consumedWh: Double,
        regenWh: Double,
        config: RideSplitConfig
    ): Pair<Double?, RideMetricUnavailableReason?> {
        if (!hasPower) return null to RideMetricUnavailableReason.NO_POWER_DATA
        if (distanceKm + 1e-12 < config.minDistanceForEfficiencyKm) return null to RideMetricUnavailableReason.INSUFFICIENT_DISTANCE
        if (powerCov + 1e-12 < config.minCoverageRatio) return null to RideMetricUnavailableReason.INSUFFICIENT_COVERAGE
        val posNet = max(0.0, consumedWh - regenWh)
        if (posNet > 0.01) return (posNet / distanceKm) to null
        if (consumedWh > 0.01) return (consumedWh / distanceKm) to null
        return null to RideMetricUnavailableReason.NO_DISCHARGE_POWER
    }
}
