// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.core.custom

import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min

enum class RideMetricUnavailableReason(val rawValue: String) {
    NO_POWER_DATA("noPowerData"),
    NO_DISCHARGE_POWER("noDischargePower"),
    NO_CURRENT_DATA("noCurrentData"),
    INSUFFICIENT_CONTINUOUS_WINDOW("insufficientContinuousWindow"),
    INSUFFICIENT_COVERAGE("insufficientCoverage"),
    INSUFFICIENT_DISTANCE("insufficientDistance"),
    NO_VALID_TRACK_INTERVALS("noValidTrackIntervals"),
    NO_ELEVATION_DATA("noElevationData"),
    NO_VOLTAGE_DATA("noVoltageData"),
    NO_CELL_DELTA_DATA("noCellDeltaData"),
    NO_CONFIRMED_CAPACITY("noConfirmedCapacity"),
    NO_DISCHARGE_CURRENT("noDischargeCurrent")
}

data class RidePowerEnergyConfig(
    val maxPowerGapSec: Double,
    val powerDeadbandWatts: Double,
    val currentDeadbandAmps: Double,
    val highPowerThresholdWatts: Double,
    val sustainedPeakWindowsSec: List<Double>,
    val electricityPricePerKwh: Double,
    val chargingEfficiency: Double,
    val electricityCostEnabled: Boolean,
    val groupedEnergyMinCoverageRatio: Double,
    val minDistanceForEfficiencyKm: Double
) {
    companion object {
        val DEFAULT: RidePowerEnergyConfig = create()

        fun create(
            maxPowerGapSec: Double = EnergyCredibilityPolicy.MAX_POWER_SAMPLE_AGE_SEC,
            powerDeadbandWatts: Double = 15.0,
            currentDeadbandAmps: Double = 0.2,
            highPowerThresholdWatts: Double = 2000.0,
            sustainedPeakWindowsSec: List<Double> = listOf(5.0, 10.0, 30.0, 60.0),
            electricityPricePerKwh: Double = RideAnalyticsThresholds.DEFAULT.defaultElectricityPricePerKwh,
            chargingEfficiency: Double = RideAnalyticsThresholds.DEFAULT.defaultChargingEfficiency,
            electricityCostEnabled: Boolean = true,
            groupedEnergyMinCoverageRatio: Double = 0.85,
            minDistanceForEfficiencyKm: Double = 0.10
        ): RidePowerEnergyConfig {
            return RidePowerEnergyConfig(
                maxPowerGapSec = maxPowerGapSec,
                powerDeadbandWatts = powerDeadbandWatts,
                currentDeadbandAmps = currentDeadbandAmps,
                highPowerThresholdWatts = highPowerThresholdWatts,
                sustainedPeakWindowsSec = sustainedPeakWindowsSec,
                electricityPricePerKwh = max(0.0, if (electricityPricePerKwh.isFinite()) electricityPricePerKwh else 0.0),
                chargingEfficiency = min(1.0, max(0.1, if (chargingEfficiency.isFinite()) chargingEfficiency else 0.88)),
                electricityCostEnabled = electricityCostEnabled,
                groupedEnergyMinCoverageRatio = min(1.0, max(0.0, groupedEnergyMinCoverageRatio)),
                minDistanceForEfficiencyKm = max(0.0, minDistanceForEfficiencyKm)
            )
        }
    }
}

enum class RidePowerZone(val rawValue: String) {
    REGEN("regen"),
    IDLE("idle"),
    W_15_TO_500("w15to500"),
    W_500_TO_1000("w500to1000"),
    W_1000_TO_2000("w1000to2000"),
    W_2000_TO_3000("w2000to3000"),
    W_3000_PLUS("w3000Plus");

    companion object {
        fun classify(watts: Double): RidePowerZone {
            if (watts < -15.0) return REGEN
            if (watts <= 15.0) return IDLE
            if (watts <= 500.0) return W_15_TO_500
            if (watts <= 1000.0) return W_500_TO_1000
            if (watts <= 2000.0) return W_1000_TO_2000
            if (watts <= 3000.0) return W_2000_TO_3000
            return W_3000_PLUS
        }
    }
}

data class RidePowerZoneStat(
    val zone: RidePowerZone,
    val durationSec: Double,
    val timeRatio: Double
)

data class RideSustainedPowerPeak(
    val windowSec: Double,
    val averageWatts: Double?,
    val startTimestamp: Double?,
    val endTimestamp: Double?,
    val unavailableReason: RideMetricUnavailableReason?
)

data class RidePowerMetrics(
    val validPowerDurationSec: Double,
    val validPowerIntervalCount: Int,
    val powerGapCount: Int,
    val powerCoverageRatio: Double,
    val dischargeDurationSec: Double,
    val avgDischargePowerWatts: Double?,
    val avgNetPowerWatts: Double?,
    val peakDischargePowerWatts: Double?,
    val peakRegenPowerWatts: Double?,
    val highPowerThresholdWatts: Double,
    val highPowerDurationSec: Double,
    val highPowerRatio: Double?,
    val powerZones: List<RidePowerZoneStat>,
    val sustainedPeaks: List<RideSustainedPowerPeak>,
    val validCurrentDurationSec: Double,
    val dischargeCurrentDurationSec: Double,
    val avgDischargeCurrentA: Double?,
    val peakDischargeCurrentA: Double?,
    val unavailableReason: RideMetricUnavailableReason?
)

object RidePowerAnalyzer {

    internal data class TimedSample(val t: Double, val value: Double)

    private val powerZoneBoundaries = doubleArrayOf(-15.0, 15.0, 500.0, 1000.0, 2000.0, 3000.0)

    internal fun applyDeadband(value: Double, threshold: Double): Double =
        if (abs(value) > threshold) value else 0.0

    internal fun extractContinuousRuns(
        points: List<RideAnalyticsTrackPoint>,
        maxGapSec: Double,
        deadband: Double,
        extractor: (RideAnalyticsTrackPoint) -> Double?
    ): Triple<List<List<TimedSample>>, Int, Double> {
        val runs = ArrayList<List<TimedSample>>()
        var currentRun = ArrayList<TimedSample>()
        var gapCount = 0
        var hasSeenValidSample = false
        var lastTimestamp: Double? = null
        var firstTimestamp: Double? = null

        for (pt in points) {
            if (!pt.timestamp.isFinite()) continue
            val prevT = lastTimestamp
            if (prevT != null && pt.timestamp <= prevT) continue
            if (firstTimestamp == null) firstTimestamp = pt.timestamp
            lastTimestamp = pt.timestamp

            val raw = extractor(pt)
            if (raw != null && raw.isFinite()) {
                val sample = TimedSample(pt.timestamp, applyDeadband(raw, deadband))
                val lastInRun = currentRun.lastOrNull()
                if (lastInRun != null && sample.t - lastInRun.t <= maxGapSec) {
                    currentRun.add(sample)
                } else {
                    if (currentRun.size >= 2) runs.add(currentRun)
                    if (hasSeenValidSample) gapCount += 1
                    currentRun = ArrayList<TimedSample>().apply { add(sample) }
                }
                hasSeenValidSample = true
            } else {
                if (currentRun.size >= 2) runs.add(currentRun)
                currentRun = ArrayList()
            }
        }
        if (currentRun.size >= 2) runs.add(currentRun)

        val span = if (firstTimestamp != null && lastTimestamp != null) {
            max(0.0, lastTimestamp - firstTimestamp)
        } else {
            0.0
        }
        return Triple(runs, gapCount, span)
    }

    fun analyze(
        trip: RideAnalyticsTrip,
        config: RidePowerEnergyConfig = RidePowerEnergyConfig.DEFAULT
    ): RidePowerMetrics {
        val (powerRuns, powerGapCount, powerSpanSec) = extractContinuousRuns(
            points = trip.trackPoints,
            maxGapSec = config.maxPowerGapSec,
            deadband = config.powerDeadbandWatts,
            extractor = { it.powerWatts }
        )
        val (currentRuns, _, _) = extractContinuousRuns(
            points = trip.trackPoints,
            maxGapSec = config.maxPowerGapSec,
            deadband = config.currentDeadbandAmps,
            extractor = { it.currentA }
        )

        var validPowerDurationSec = 0.0
        var validPowerIntervalCount = 0
        var dischargeDurationSec = 0.0
        var dischargeWattSec = 0.0
        var totalNetWattSec = 0.0
        var highPowerDurationSec = 0.0
        var peakDischargePowerWatts: Double? = null
        var peakRegenPowerWatts: Double? = null
        val zoneDurations = HashMap<RidePowerZone, Double>().apply {
            RidePowerZone.entries.forEach { put(it, 0.0) }
        }

        for (run in powerRuns) {
            for (sample in run) {
                if (sample.value > 0.0) {
                    peakDischargePowerWatts = max(peakDischargePowerWatts ?: 0.0, sample.value)
                } else if (sample.value < 0.0) {
                    peakRegenPowerWatts = max(peakRegenPowerWatts ?: 0.0, -sample.value)
                }
            }
            for (i in 1 until run.size) {
                val p0 = run[i - 1].value
                val p1 = run[i].value
                val dt = run[i].t - run[i - 1].t
                if (dt <= 0.0) continue

                validPowerDurationSec += dt
                validPowerIntervalCount += 1
                totalNetWattSec += 0.5 * (p0 + p1) * dt

                val (posInt, posDur) = positiveIntegralAndDuration(p0, p1, dt)
                dischargeWattSec += posInt
                dischargeDurationSec += posDur

                highPowerDurationSec += durationAboveThreshold(p0, p1, dt, config.highPowerThresholdWatts)
                accumulatePowerZones(p0, p1, dt, zoneDurations)
            }
        }

        var validCurrentDurationSec = 0.0
        var dischargeCurrentDurationSec = 0.0
        var dischargeAmpSec = 0.0
        var peakDischargeCurrentA: Double? = null

        for (run in currentRuns) {
            for (sample in run) {
                if (sample.value < 0.0) {
                    peakDischargeCurrentA = max(peakDischargeCurrentA ?: 0.0, -sample.value)
                }
            }
            for (i in 1 until run.size) {
                val c0 = run[i - 1].value
                val c1 = run[i].value
                val dt = run[i].t - run[i - 1].t
                if (dt <= 0.0) continue
                validCurrentDurationSec += dt
                val (disInt, disDur) = positiveIntegralAndDuration(-c0, -c1, dt)
                dischargeAmpSec += disInt
                dischargeCurrentDurationSec += disDur
            }
        }

        val referenceDurationSec = max(trip.summary.durationSec, powerSpanSec)
        val powerCoverageRatio = if (referenceDurationSec > 0.0) {
            min(1.0, validPowerDurationSec / referenceDurationSec)
        } else {
            0.0
        }

        val powerZones = RidePowerZone.entries.map { zone ->
            val dur = zoneDurations[zone] ?: 0.0
            RidePowerZoneStat(
                zone = zone,
                durationSec = dur,
                timeRatio = if (validPowerDurationSec > 0.0) dur / validPowerDurationSec else 0.0
            )
        }
        val sustainedPeaks = config.sustainedPeakWindowsSec.map { w ->
            computeSustainedPeak(powerRuns, w)
        }

        return RidePowerMetrics(
            validPowerDurationSec = validPowerDurationSec,
            validPowerIntervalCount = validPowerIntervalCount,
            powerGapCount = powerGapCount,
            powerCoverageRatio = powerCoverageRatio,
            dischargeDurationSec = dischargeDurationSec,
            avgDischargePowerWatts = if (dischargeDurationSec > 0.0) dischargeWattSec / dischargeDurationSec else null,
            avgNetPowerWatts = if (validPowerDurationSec > 0.0) totalNetWattSec / validPowerDurationSec else null,
            peakDischargePowerWatts = peakDischargePowerWatts,
            peakRegenPowerWatts = peakRegenPowerWatts,
            highPowerThresholdWatts = config.highPowerThresholdWatts,
            highPowerDurationSec = highPowerDurationSec,
            highPowerRatio = if (validPowerDurationSec > 0.0) highPowerDurationSec / validPowerDurationSec else null,
            powerZones = powerZones,
            sustainedPeaks = sustainedPeaks,
            validCurrentDurationSec = validCurrentDurationSec,
            dischargeCurrentDurationSec = dischargeCurrentDurationSec,
            avgDischargeCurrentA = if (dischargeCurrentDurationSec > 0.0) dischargeAmpSec / dischargeCurrentDurationSec else null,
            peakDischargeCurrentA = peakDischargeCurrentA,
            unavailableReason = if (validPowerDurationSec > 0.0) null else RideMetricUnavailableReason.NO_POWER_DATA
        )
    }

    internal fun positiveIntegralAndDuration(v0: Double, v1: Double, dt: Double): Pair<Double, Double> {
        if (v0 <= 0.0 && v1 <= 0.0) return 0.0 to 0.0
        if (v0 >= 0.0 && v1 >= 0.0) return (0.5 * (v0 + v1) * dt) to dt
        val pos = max(v0, v1)
        val dtPos = dt * pos / (abs(v0) + abs(v1))
        return (0.5 * pos * dtPos) to dtPos
    }

    private fun durationAboveThreshold(v0: Double, v1: Double, dt: Double, threshold: Double): Double {
        if (v0 <= threshold && v1 <= threshold) return 0.0
        if (v0 > threshold && v1 > threshold) return dt
        if (v0 == v1) return if (v0 > threshold) dt else 0.0
        val uCross = (threshold - v0) / (v1 - v0)
        return if (v0 > threshold) dt * uCross else dt * (1.0 - uCross)
    }

    private fun accumulatePowerZones(
        p0: Double,
        p1: Double,
        dt: Double,
        durations: MutableMap<RidePowerZone, Double>
    ) {
        if (p0 == p1) {
            val z = RidePowerZone.classify(p0)
            durations[z] = (durations[z] ?: 0.0) + dt
            return
        }
        val delta = p1 - p0
        val lo = min(p0, p1)
        val hi = max(p0, p1)
        val splits = ArrayList<Double>(8)
        splits.add(0.0)
        splits.add(1.0)
        for (b in powerZoneBoundaries) {
            if (b > lo && b < hi) {
                splits.add((b - p0) / delta)
            }
        }
        splits.sort()
        for (k in 1 until splits.size) {
            val u0 = splits[k - 1]
            val u1 = splits[k]
            val du = u1 - u0
            if (du <= 0.0) continue
            val midVal = p0 + delta * (0.5 * (u0 + u1))
            val z = RidePowerZone.classify(midVal)
            durations[z] = (durations[z] ?: 0.0) + dt * du
        }
    }

    private fun computeSustainedPeak(
        runs: List<List<TimedSample>>,
        windowSec: Double
    ): RideSustainedPowerPeak {
        if (runs.isEmpty()) {
            return RideSustainedPowerPeak(
                windowSec = windowSec,
                averageWatts = null,
                startTimestamp = null,
                endTimestamp = null,
                unavailableReason = RideMetricUnavailableReason.NO_POWER_DATA
            )
        }
        if (windowSec <= 0.0) {
            return RideSustainedPowerPeak(
                windowSec = windowSec,
                averageWatts = null,
                startTimestamp = null,
                endTimestamp = null,
                unavailableReason = RideMetricUnavailableReason.INSUFFICIENT_CONTINUOUS_WINDOW
            )
        }

        var hasCompleteWindow = false
        var bestAvg: Double? = null
        var bestStart: Double? = null

        for (run in runs) {
            val tMin = run[0].t
            val tMax = run[run.size - 1].t
            if (tMax - tMin + 1e-12 < windowSec) continue
            hasCompleteWindow = true

            val prefix = DoubleArray(run.size)
            for (i in 1 until run.size) {
                prefix[i] = prefix[i - 1] + 0.5 * (run[i - 1].value + run[i].value) * (run[i].t - run[i - 1].t)
            }

            fun evalIntegral(time: Double, seg: Int): Double {
                val s0 = run[seg]
                val s1 = run[seg + 1]
                val d = time - s0.t
                val segDt = s1.t - s0.t
                val pAt = if (segDt > 0.0) s0.value + (s1.value - s0.value) * (d / segDt) else s0.value
                return prefix[seg] + 0.5 * (s0.value + pAt) * d
            }

            val maxA = tMax - windowSec
            var segL = 0
            var segR = 0
            var a = tMin

            fun consider(candA: Double, lIdx: Int, rIdx: Int) {
                val avg = (evalIntegral(candA + windowSec, rIdx) - evalIntegral(candA, lIdx)) / windowSec
                if (avg <= 1e-12) return
                val curBest = bestAvg
                if (curBest == null || avg > curBest + 1e-12) {
                    bestAvg = avg
                    bestStart = candA
                }
            }

            while (true) {
                while (segL + 1 < run.size - 1 && run[segL + 1].t <= a + 1e-12) segL += 1
                while (segR + 1 < run.size - 1 && run[segR + 1].t <= a + windowSec + 1e-12) segR += 1
                consider(a, segL, segR)
                if (a >= maxA - 1e-12) break

                val nextA = min(maxA, min(run[segL + 1].t, run[segR + 1].t - windowSec))
                if (nextA <= a + 1e-12) break
                val l0 = run[segL]
                val l1 = run[segL + 1]
                val r0 = run[segR]
                val r1 = run[segR + 1]
                val mL = (l1.value - l0.value) / (l1.t - l0.t)
                val mR = (r1.value - r0.value) / (r1.t - r0.t)
                val dm = mR - mL
                if (dm < -1e-12) {
                    val pLAtA = l0.value + mL * (a - l0.t)
                    val pRAtAW = r0.value + mR * (a + windowSec - r0.t)
                    val da = -(pRAtAW - pLAtA) / dm
                    if (da > 1e-12 && a + da < nextA - 1e-12) {
                        consider(a + da, segL, segR)
                    }
                }
                a = nextA
            }
        }

        val avg = bestAvg
        val start = bestStart
        if (avg == null || start == null) {
            return RideSustainedPowerPeak(
                windowSec = windowSec,
                averageWatts = null,
                startTimestamp = null,
                endTimestamp = null,
                unavailableReason = if (hasCompleteWindow) {
                    RideMetricUnavailableReason.NO_DISCHARGE_POWER
                } else {
                    RideMetricUnavailableReason.INSUFFICIENT_CONTINUOUS_WINDOW
                }
            )
        }
        return RideSustainedPowerPeak(
            windowSec = windowSec,
            averageWatts = avg,
            startTimestamp = start,
            endTimestamp = start + windowSec,
            unavailableReason = null
        )
    }
}

// MARK: - Batch 1B-2: Energy Integration, Grouped Energy & Electricity Cost

enum class RideEnergyBasis(val rawValue: String) {
    AUTHORITATIVE_SUMMARY("authoritativeSummary"),
    TRACK_DERIVED("trackDerived")
}

data class RideSpeedZoneEnergyStat(
    val zone: RideSpeedZone,
    val durationSec: Double,
    val distanceKm: Double,
    val consumedWh: Double,
    val regenWh: Double,
    val netWh: Double,
    val whPerKm: Double?
)

data class RideGearEnergyStat(
    val gearRaw: Int,
    val durationSec: Double,
    val distanceKm: Double,
    val consumedWh: Double,
    val regenWh: Double,
    val netWh: Double,
    val whPerKm: Double?
)

data class RideEnergyMetrics(
    val basis: RideEnergyBasis?,
    val consumedWh: Double?,
    val regenWh: Double?,
    val netWh: Double?,
    val trackConsumedWh: Double,
    val trackRegenWh: Double,
    val trackNetWh: Double,
    val whPerKm: Double?,
    val kwhPer100Km: Double?,
    val ahPerKm: Double?,
    val regenRatio: Double?,
    val regenEquivalentDistanceKm: Double?,
    val jointSpeedPowerDurationSec: Double,
    val jointSpeedPowerCoverageRatio: Double,
    val movingConsumedWh: Double?,
    val movingRegenWh: Double?,
    val movingNetWh: Double?,
    val stoppedConsumedWh: Double?,
    val stoppedRegenWh: Double?,
    val stoppedNetWh: Double?,
    val speedZoneEnergy: List<RideSpeedZoneEnergyStat>,
    val groupedEnergyUnavailableReason: RideMetricUnavailableReason?,
    val gearPowerCoverageRatio: Double,
    val gearEnergy: List<RideGearEnergyStat>,
    val efficiencyUnavailableReason: RideMetricUnavailableReason?,
    val unavailableReason: RideMetricUnavailableReason?
)

data class RideElectricityCostMetrics(
    val enabled: Boolean,
    val pricePerKwh: Double,
    val chargingEfficiency: Double,
    val basis: RideEnergyBasis?,
    val batterySideNetKwh: Double?,
    val gridSideKwh: Double?,
    val batterySideCost: Double?,
    val gridSideCost: Double?,
    val unavailableReason: RideMetricUnavailableReason?
)

data class RidePowerEnergyReport(
    val power: RidePowerMetrics,
    val energy: RideEnergyMetrics,
    val electricityCost: RideElectricityCostMetrics
)

object RidePowerEnergyAnalyzer {

    private class EnergyAccumulator {
        var durationSec: Double = 0.0
        var distanceKm: Double = 0.0
        var consumedWh: Double = 0.0
        var regenWh: Double = 0.0
        val netWh: Double get() = consumedWh - regenWh
    }

    fun analyze(
        trip: RideAnalyticsTrip,
        config: RidePowerEnergyConfig = RidePowerEnergyConfig.DEFAULT,
        thresholds: RideAnalyticsThresholds = RideAnalyticsThresholds.DEFAULT
    ): RidePowerEnergyReport {
        val power = RidePowerAnalyzer.analyze(trip, config)
        val points = trip.trackPoints
        val authDuration = if (trip.summary.durationSec.isFinite()) max(0.0, trip.summary.durationSec) else 0.0
        val authDistanceKm = if (trip.summary.distanceKm.isFinite()) max(0.0, trip.summary.distanceKm) else 0.0

        var firstTs: Double? = null
        var lastTs: Double? = null
        var lastValidPowerPt: RideAnalyticsTrackPoint? = null
        var lastValidCurrentPt: RideAnalyticsTrackPoint? = null
        var lastValidJointPt: RideAnalyticsTrackPoint? = null

        var trackConsumedWh = 0.0
        var trackRegenWh = 0.0
        var dischargeAmpSec = 0.0
        var chargeAmpSec = 0.0

        var jointSpeedPowerDurationSec = 0.0
        val movingAcc = EnergyAccumulator()
        val stoppedAcc = EnergyAccumulator()
        val speedZoneAcc = HashMap<RideSpeedZone, EnergyAccumulator>().apply {
            RideSpeedZone.entries.forEach { put(it, EnergyAccumulator()) }
        }
        var jointGearPowerDurationSec = 0.0
        val gearAcc = HashMap<Int, EnergyAccumulator>()

        for (pt in points) {
            if (!pt.timestamp.isFinite()) continue
            val prevT = lastTs
            if (prevT != null && pt.timestamp <= prevT) continue
            if (firstTs == null) firstTs = pt.timestamp
            lastTs = pt.timestamp

            val rawP = pt.powerWatts
            val powerValid = rawP != null && rawP.isFinite()
            val speedValid = pt.speedKmh.isFinite() && pt.speedKmh >= 0.0
            val rawC = pt.currentA
            val currentValid = rawC != null && rawC.isFinite()

            // 1. Track-derived power energy + gear-grouped energy
            if (powerValid && rawP != null) {
                val prev = lastValidPowerPt
                val prevRawP = prev?.powerWatts
                if (prev != null && prevRawP != null) {
                    val dt = pt.timestamp - prev.timestamp
                    if (dt > 0.0 && dt <= config.maxPowerGapSec) {
                        val p0 = RidePowerAnalyzer.applyDeadband(prevRawP, config.powerDeadbandWatts)
                        val p1 = RidePowerAnalyzer.applyDeadband(rawP, config.powerDeadbandWatts)
                        val step = EnergyCredibilityPolicy.trapezoidalEnergyWh(p0, p1, dt)
                        trackConsumedWh += step.dischargeWh
                        trackRegenWh += step.regenWh

                        val gearRaw = prev.gearRaw
                        if (gearRaw != null) {
                            jointGearPowerDurationSec += dt
                            val acc = gearAcc.getOrPut(gearRaw) { EnergyAccumulator() }
                            acc.durationSec += dt
                            acc.consumedWh += step.dischargeWh
                            acc.regenWh += step.regenWh
                            if (speedValid && prev.speedKmh.isFinite() && prev.speedKmh >= 0.0) {
                                acc.distanceKm += (0.5 * (prev.speedKmh + pt.speedKmh) * dt) / 3600.0
                            }
                        }
                    }
                }
                lastValidPowerPt = pt
            } else {
                lastValidPowerPt = null
            }

            // 2. Track-derived current integral (currentA < 0 is discharge, > 0 is charge/regen)
            if (currentValid && rawC != null) {
                val prev = lastValidCurrentPt
                val prevRawC = prev?.currentA
                if (prev != null && prevRawC != null) {
                    val dt = pt.timestamp - prev.timestamp
                    if (dt > 0.0 && dt <= config.maxPowerGapSec) {
                        val c0 = RidePowerAnalyzer.applyDeadband(prevRawC, config.currentDeadbandAmps)
                        val c1 = RidePowerAnalyzer.applyDeadband(rawC, config.currentDeadbandAmps)
                        val step = EnergyCredibilityPolicy.trapezoidalEnergyWh(-c0, -c1, dt)
                        dischargeAmpSec += step.dischargeWh * 3600.0
                        chargeAmpSec += step.regenWh * 3600.0
                    }
                }
                lastValidCurrentPt = pt
            } else {
                lastValidCurrentPt = null
            }

            // 3. Joint speed + power intervals
            if (powerValid && speedValid && rawP != null) {
                val prev = lastValidJointPt
                val prevRawP = prev?.powerWatts
                if (prev != null && prevRawP != null) {
                    val dt = pt.timestamp - prev.timestamp
                    if (dt > 0.0 && dt <= config.maxPowerGapSec) {
                        val p0 = RidePowerAnalyzer.applyDeadband(prevRawP, config.powerDeadbandWatts)
                        val p1 = RidePowerAnalyzer.applyDeadband(rawP, config.powerDeadbandWatts)
                        val step = EnergyCredibilityPolicy.trapezoidalEnergyWh(p0, p1, dt)
                        val avgSpeed = 0.5 * (prev.speedKmh + pt.speedKmh)
                        val distKm = (avgSpeed * dt) / 3600.0
                        jointSpeedPowerDurationSec += dt

                        val zone = RideSpeedZone.classify(
                            speedKmh = avgSpeed,
                            enterStopThresholdKmh = thresholds.enterStopSpeedKmh,
                            movingThresholdKmh = thresholds.movingSpeedThresholdKmh
                        )
                        if (zone != null) {
                            val zAcc = speedZoneAcc.getOrPut(zone) { EnergyAccumulator() }
                            zAcc.durationSec += dt
                            zAcc.distanceKm += distKm
                            zAcc.consumedWh += step.dischargeWh
                            zAcc.regenWh += step.regenWh

                            if (zone == RideSpeedZone.STATIONARY) {
                                stoppedAcc.durationSec += dt
                                stoppedAcc.distanceKm += distKm
                                stoppedAcc.consumedWh += step.dischargeWh
                                stoppedAcc.regenWh += step.regenWh
                            } else {
                                movingAcc.durationSec += dt
                                movingAcc.distanceKm += distKm
                                movingAcc.consumedWh += step.dischargeWh
                                movingAcc.regenWh += step.regenWh
                            }
                        }
                    }
                }
                lastValidJointPt = pt
            } else {
                lastValidJointPt = null
            }
        }

        val trackSpanSec = if (firstTs != null && lastTs != null) max(0.0, lastTs - firstTs) else 0.0
        val referenceDurationSec = max(authDuration, trackSpanSec)
        val jointSpeedPowerCoverageRatio = if (referenceDurationSec > 0.0) {
            min(1.0, jointSpeedPowerDurationSec / referenceDurationSec)
        } else {
            0.0
        }
        val gearPowerCoverageRatio = if (referenceDurationSec > 0.0) {
            min(1.0, jointGearPowerDurationSec / referenceDurationSec)
        } else {
            0.0
        }

        val summaryEnergyValid = trip.summary.consumedWh.isFinite() &&
            trip.summary.regenWh.isFinite() &&
            trip.summary.consumedWh >= 0.0 &&
            trip.summary.regenWh >= 0.0 &&
            (trip.summary.consumedWh > 0.0 || trip.summary.regenWh > 0.0)

        val basis: RideEnergyBasis?
        val consumedWh: Double?
        val regenWh: Double?
        val netWh: Double?
        if (summaryEnergyValid) {
            basis = RideEnergyBasis.AUTHORITATIVE_SUMMARY
            consumedWh = trip.summary.consumedWh
            regenWh = trip.summary.regenWh
            netWh = trip.summary.consumedWh - trip.summary.regenWh
        } else if (power.validPowerDurationSec > 0.0) {
            basis = RideEnergyBasis.TRACK_DERIVED
            consumedWh = trackConsumedWh
            regenWh = trackRegenWh
            netWh = trackConsumedWh - trackRegenWh
        } else {
            basis = null
            consumedWh = null
            regenWh = null
            netWh = null
        }

        val currentCoverageRatio = if (referenceDurationSec > 0.0) {
            min(1.0, power.validCurrentDurationSec / referenceDurationSec)
        } else {
            0.0
        }
        val trackPowerCoverageSufficient = basis != RideEnergyBasis.TRACK_DERIVED ||
            (power.powerCoverageRatio + 1e-12 >= config.groupedEnergyMinCoverageRatio)

        val whPerKm = if (consumedWh != null && netWh != null && trackPowerCoverageSufficient) {
            computeWhPerKm(consumedWh, netWh, authDistanceKm, config.minDistanceForEfficiencyKm)
        } else {
            null
        }
        val kwhPer100Km = whPerKm?.times(0.1)
        val ahPerKm = computeAhPerKm(
            summaryAhDelta = trip.summary.bmsConsumedAhDelta,
            validCurrentDurationSec = power.validCurrentDurationSec,
            currentCoverageRatio = currentCoverageRatio,
            minCoverageRatio = config.groupedEnergyMinCoverageRatio,
            dischargeAmpSec = dischargeAmpSec,
            chargeAmpSec = chargeAmpSec,
            distanceKm = authDistanceKm,
            minDistanceKm = config.minDistanceForEfficiencyKm
        )
        val regenRatio = if (consumedWh != null && regenWh != null && consumedWh > 0.0) {
            regenWh / consumedWh
        } else {
            null
        }
        val regenEquivalentDistanceKm = if (
            regenWh != null && regenWh >= 0.0 &&
            whPerKm != null && whPerKm > 0.0 &&
            authDistanceKm >= config.minDistanceForEfficiencyKm
        ) {
            regenWh / whPerKm
        } else {
            null
        }

        val efficiencyUnavailableReason = when {
            basis == null -> RideMetricUnavailableReason.NO_POWER_DATA
            authDistanceKm < config.minDistanceForEfficiencyKm -> RideMetricUnavailableReason.INSUFFICIENT_DISTANCE
            !trackPowerCoverageSufficient -> RideMetricUnavailableReason.INSUFFICIENT_COVERAGE
            whPerKm == null -> RideMetricUnavailableReason.NO_DISCHARGE_POWER
            else -> null
        }

        val groupedAvailable = jointSpeedPowerDurationSec > 0.0 &&
            jointSpeedPowerCoverageRatio + 1e-12 >= config.groupedEnergyMinCoverageRatio
        val speedZoneEnergy = if (groupedAvailable) {
            RideSpeedZone.entries.map { z ->
                val acc = speedZoneAcc[z] ?: EnergyAccumulator()
                RideSpeedZoneEnergyStat(
                    zone = z,
                    durationSec = acc.durationSec,
                    distanceKm = acc.distanceKm,
                    consumedWh = acc.consumedWh,
                    regenWh = acc.regenWh,
                    netWh = acc.netWh,
                    whPerKm = computeWhPerKm(acc.consumedWh, acc.netWh, acc.distanceKm, config.minDistanceForEfficiencyKm)
                )
            }
        } else {
            emptyList()
        }
        val groupedUnavailableReason = if (groupedAvailable) {
            null
        } else if (power.validPowerDurationSec > 0.0) {
            RideMetricUnavailableReason.INSUFFICIENT_COVERAGE
        } else {
            RideMetricUnavailableReason.NO_POWER_DATA
        }

        val gearEnergy = gearAcc.keys.sorted().map { g ->
            val acc = gearAcc[g]!!
            RideGearEnergyStat(
                gearRaw = g,
                durationSec = acc.durationSec,
                distanceKm = acc.distanceKm,
                consumedWh = acc.consumedWh,
                regenWh = acc.regenWh,
                netWh = acc.netWh,
                whPerKm = computeWhPerKm(acc.consumedWh, acc.netWh, acc.distanceKm, config.minDistanceForEfficiencyKm)
            )
        }

        val energy = RideEnergyMetrics(
            basis = basis,
            consumedWh = consumedWh,
            regenWh = regenWh,
            netWh = netWh,
            trackConsumedWh = trackConsumedWh,
            trackRegenWh = trackRegenWh,
            trackNetWh = trackConsumedWh - trackRegenWh,
            whPerKm = whPerKm,
            kwhPer100Km = kwhPer100Km,
            ahPerKm = ahPerKm,
            regenRatio = regenRatio,
            regenEquivalentDistanceKm = regenEquivalentDistanceKm,
            jointSpeedPowerDurationSec = jointSpeedPowerDurationSec,
            jointSpeedPowerCoverageRatio = jointSpeedPowerCoverageRatio,
            movingConsumedWh = if (groupedAvailable) movingAcc.consumedWh else null,
            movingRegenWh = if (groupedAvailable) movingAcc.regenWh else null,
            movingNetWh = if (groupedAvailable) movingAcc.netWh else null,
            stoppedConsumedWh = if (groupedAvailable) stoppedAcc.consumedWh else null,
            stoppedRegenWh = if (groupedAvailable) stoppedAcc.regenWh else null,
            stoppedNetWh = if (groupedAvailable) stoppedAcc.netWh else null,
            speedZoneEnergy = speedZoneEnergy,
            groupedEnergyUnavailableReason = groupedUnavailableReason,
            gearPowerCoverageRatio = gearPowerCoverageRatio,
            gearEnergy = gearEnergy,
            efficiencyUnavailableReason = efficiencyUnavailableReason,
            unavailableReason = if (basis == null) RideMetricUnavailableReason.NO_POWER_DATA else null
        )

        val cost = computeElectricityCost(basis, netWh, config)
        return RidePowerEnergyReport(power = power, energy = energy, electricityCost = cost)
    }

    private fun computeWhPerKm(
        consumedWh: Double,
        netWh: Double,
        distanceKm: Double,
        minDistanceKm: Double
    ): Double? {
        if (distanceKm < minDistanceKm || distanceKm <= 0.0) return null
        val positiveNetWh = max(0.0, netWh)
        if (positiveNetWh > 0.01) return positiveNetWh / distanceKm
        if (consumedWh > 0.01) return consumedWh / distanceKm
        return null
    }

    private fun computeAhPerKm(
        summaryAhDelta: Double?,
        validCurrentDurationSec: Double,
        currentCoverageRatio: Double,
        minCoverageRatio: Double,
        dischargeAmpSec: Double,
        chargeAmpSec: Double,
        distanceKm: Double,
        minDistanceKm: Double
    ): Double? {
        if (distanceKm < minDistanceKm || distanceKm <= 0.0) return null
        if (summaryAhDelta != null && summaryAhDelta.isFinite() && summaryAhDelta > 0.0) {
            return summaryAhDelta / distanceKm
        }
        if (validCurrentDurationSec <= 0.0 || currentCoverageRatio + 1e-12 < minCoverageRatio) return null
        val netAh = (dischargeAmpSec - chargeAmpSec) / 3600.0
        if (netAh > 1e-6) return netAh / distanceKm
        val disAh = dischargeAmpSec / 3600.0
        return if (disAh > 1e-6) disAh / distanceKm else null
    }

    private fun computeElectricityCost(
        basis: RideEnergyBasis?,
        netWh: Double?,
        config: RidePowerEnergyConfig
    ): RideElectricityCostMetrics {
        if (!config.electricityCostEnabled) {
            return RideElectricityCostMetrics(
                enabled = false,
                pricePerKwh = config.electricityPricePerKwh,
                chargingEfficiency = config.chargingEfficiency,
                basis = null,
                batterySideNetKwh = null,
                gridSideKwh = null,
                batterySideCost = null,
                gridSideCost = null,
                unavailableReason = null
            )
        }
        if (basis == null || netWh == null) {
            return RideElectricityCostMetrics(
                enabled = true,
                pricePerKwh = config.electricityPricePerKwh,
                chargingEfficiency = config.chargingEfficiency,
                basis = null,
                batterySideNetKwh = null,
                gridSideKwh = null,
                batterySideCost = null,
                gridSideCost = null,
                unavailableReason = RideMetricUnavailableReason.NO_POWER_DATA
            )
        }
        val billableWh = max(0.0, netWh)
        val batteryKwh = billableWh / 1000.0
        val gridKwh = batteryKwh / config.chargingEfficiency
        return RideElectricityCostMetrics(
            enabled = true,
            pricePerKwh = config.electricityPricePerKwh,
            chargingEfficiency = config.chargingEfficiency,
            basis = basis,
            batterySideNetKwh = batteryKwh,
            gridSideKwh = gridKwh,
            batterySideCost = batteryKwh * config.electricityPricePerKwh,
            gridSideCost = gridKwh * config.electricityPricePerKwh,
            unavailableReason = null
        )
    }
}
