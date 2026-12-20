// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.core.custom

import kotlin.math.max
import kotlin.math.min

enum class RideBatteryMetricBasis(val rawValue: String) {
    TRACK_DERIVED("trackDerived"),
    SUMMARY_FALLBACK("summaryFallback")
}

data class RideBatteryConfig(
    val confirmedCapacityAh: Double?,
    val minValidVoltageV: Double,
    val maxValidVoltageV: Double,
    val maxValidCellDeltaMv: Int,
    val minConfirmedCapacityAh: Double,
    val maxConfirmedCapacityAh: Double,
    val maxTelemetryGapSec: Double,
    val maxCurrentGapSec: Double,
    val currentDeadbandAmps: Double,
    val minCoverageRatio: Double
) {
    companion object {
        val DEFAULT: RideBatteryConfig = create()

        fun create(
            confirmedCapacityAh: Double? = null,
            minValidVoltageV: Double = 10.0,
            maxValidVoltageV: Double = 150.0,
            maxValidCellDeltaMv: Int = 5000,
            minConfirmedCapacityAh: Double = 5.0,
            maxConfirmedCapacityAh: Double = 300.0,
            maxTelemetryGapSec: Double = RideAnalyticsThresholds.DEFAULT.maxContinuousGapSec,
            maxCurrentGapSec: Double = EnergyCredibilityPolicy.MAX_POWER_SAMPLE_AGE_SEC,
            currentDeadbandAmps: Double = 0.2,
            minCoverageRatio: Double = 0.85
        ): RideBatteryConfig {
            val minCap = max(0.1, if (minConfirmedCapacityAh.isFinite()) minConfirmedCapacityAh else 5.0)
            val maxCap = max(minCap, if (maxConfirmedCapacityAh.isFinite()) maxConfirmedCapacityAh else 300.0)
            val confirmedCap = confirmedCapacityAh?.takeIf { it.isFinite() && it >= minCap && it <= maxCap }
            val minV = if (minValidVoltageV.isFinite()) max(0.1, minValidVoltageV) else 10.0
            val maxV = max(minV, if (maxValidVoltageV.isFinite()) maxValidVoltageV else 150.0)
            return RideBatteryConfig(
                confirmedCapacityAh = confirmedCap,
                minValidVoltageV = minV,
                maxValidVoltageV = maxV,
                maxValidCellDeltaMv = max(0, maxValidCellDeltaMv),
                minConfirmedCapacityAh = minCap,
                maxConfirmedCapacityAh = maxCap,
                maxTelemetryGapSec = max(0.1, if (maxTelemetryGapSec.isFinite()) maxTelemetryGapSec else 5.0),
                maxCurrentGapSec = max(0.1, if (maxCurrentGapSec.isFinite()) maxCurrentGapSec else 2.5),
                currentDeadbandAmps = max(0.0, if (currentDeadbandAmps.isFinite()) currentDeadbandAmps else 0.2),
                minCoverageRatio = min(1.0, max(0.0, if (minCoverageRatio.isFinite()) minCoverageRatio else 0.85))
            )
        }

        fun fromProfile(
            batteryProfile: RideAnalyticsBatteryPackProfile?,
            minValidVoltageV: Double = 10.0,
            maxValidVoltageV: Double = 150.0,
            maxValidCellDeltaMv: Int = 5000,
            maxTelemetryGapSec: Double = RideAnalyticsThresholds.DEFAULT.maxContinuousGapSec,
            maxCurrentGapSec: Double = EnergyCredibilityPolicy.MAX_POWER_SAMPLE_AGE_SEC,
            currentDeadbandAmps: Double = 0.2,
            minCoverageRatio: Double = 0.85
        ): RideBatteryConfig = create(
            confirmedCapacityAh = if (batteryProfile?.isUserConfirmed == true) batteryProfile.capacityAh else null,
            minValidVoltageV = minValidVoltageV,
            maxValidVoltageV = maxValidVoltageV,
            maxValidCellDeltaMv = maxValidCellDeltaMv,
            maxTelemetryGapSec = maxTelemetryGapSec,
            maxCurrentGapSec = maxCurrentGapSec,
            currentDeadbandAmps = currentDeadbandAmps,
            minCoverageRatio = minCoverageRatio
        )
    }
}

data class RideBatteryVoltageMetrics(
    val basis: RideBatteryMetricBasis?,
    val sampleCount: Int,
    val validDurationSec: Double,
    val coverageRatio: Double,
    val minVoltageV: Double?,
    val maxVoltageV: Double?,
    val voltageSpanV: Double?,
    val minVoltageTimestamp: Double?,
    val maxVoltageTimestamp: Double?,
    val avgVoltageV: Double?,
    val startVoltageV: Double?,
    val endVoltageV: Double?,
    val voltageDropV: Double?,
    val extremesUnavailableReason: RideMetricUnavailableReason?,
    val avgUnavailableReason: RideMetricUnavailableReason?,
    val voltageDropUnavailableReason: RideMetricUnavailableReason?,
    val unavailableReason: RideMetricUnavailableReason?
)

data class RideBatteryCellDeltaMetrics(
    val basis: RideBatteryMetricBasis?,
    val sampleCount: Int,
    val validDurationSec: Double,
    val coverageRatio: Double,
    val minCellDeltaMv: Int?,
    val maxCellDeltaMv: Int?,
    val maxCellDeltaTimestamp: Double?,
    val summaryMaxCellDeltaMv: Int?,
    val avgCellDeltaMv: Double?,
    val p95CellDeltaMv: Double?,
    val distributionUnavailableReason: RideMetricUnavailableReason?,
    val unavailableReason: RideMetricUnavailableReason?
)

data class RideBatteryCRateMetrics(
    val confirmedCapacityAh: Double?,
    val basis: RideBatteryMetricBasis?,
    val validCurrentDurationSec: Double,
    val dischargeCurrentDurationSec: Double,
    val currentCoverageRatio: Double,
    val avgDischargeCurrentA: Double?,
    val peakDischargeCurrentA: Double?,
    val avgDischargeCRate: Double?,
    val peakDischargeCRate: Double?,
    val avgUnavailableReason: RideMetricUnavailableReason?,
    val peakUnavailableReason: RideMetricUnavailableReason?
)

data class RideBatteryReport(
    val referenceDurationSec: Double,
    val voltage: RideBatteryVoltageMetrics,
    val cellDelta: RideBatteryCellDeltaMetrics,
    val cRate: RideBatteryCRateMetrics
)

object RideBatteryAnalyzer {

    /**
     * Exact continuous-time quantile over piecewise-linear segments `[(v0, v1, dt)]` (`p` in `[0, 1]`).
     * Completely invariant to non-uniform sampling density (e.g. 1 Hz vs 4 Hz).
     */
    fun timeWeightedPercentile(
        segments: List<Triple<Double, Double, Double>>,
        p: Double
    ): Double? {
        val valid = segments.filter { it.third > 0.0 && it.first.isFinite() && it.second.isFinite() }
        val totalDt = valid.sumOf { it.third }
        if (totalDt <= 0.0) return null
        val target = min(1.0, max(0.0, p)) * totalDt

        val breakpoints = ArrayList<Double>(valid.size * 2)
        for ((a, b, _) in valid) {
            breakpoints.add(a)
            breakpoints.add(b)
        }
        breakpoints.sort()
        val uniqueX = ArrayList<Double>(breakpoints.size)
        for (x in breakpoints) {
            if (uniqueX.isEmpty() || uniqueX[uniqueX.lastIndex] != x) {
                uniqueX.add(x)
            }
        }

        fun massAtOrBelow(x: Double): Double {
            var mass = 0.0
            for ((a, b, dt) in valid) {
                val lo = min(a, b)
                val hi = max(a, b)
                if (x >= hi) {
                    mass += dt
                } else if (x > lo) {
                    mass += dt * (x - lo) / (hi - lo)
                }
            }
            return mass
        }

        var prevX = uniqueX[0]
        var prevMass = massAtOrBelow(prevX)
        if (prevMass + 1e-12 >= target) return prevX

        for (k in 1 until uniqueX.size) {
            val x = uniqueX[k]
            val curMass = massAtOrBelow(x)
            if (curMass + 1e-12 >= target) {
                var rampMass = 0.0
                for ((a, b, dt) in valid) {
                    val lo = min(a, b)
                    val hi = max(a, b)
                    if (hi > lo && lo <= prevX && hi >= x) {
                        rampMass += dt * (x - prevX) / (hi - lo)
                    }
                }
                if (rampMass > 1e-12 && target <= prevMass + rampMass + 1e-12) {
                    return prevX + (x - prevX) * min(1.0, max(0.0, (target - prevMass) / rampMass))
                }
                return x
            }
            prevX = x
            prevMass = curMass
        }
        return uniqueX.lastOrNull()
    }

    fun analyze(
        trip: RideAnalyticsTrip,
        config: RideBatteryConfig = RideBatteryConfig.DEFAULT
    ): RideBatteryReport {
        val authDuration = if (trip.summary.durationSec.isFinite()) max(0.0, trip.summary.durationSec) else 0.0
        var firstTs: Double? = null
        var lastTs: Double? = null

        var vCount = 0
        var vArea = 0.0
        var vValidDur = 0.0
        var lastV: Pair<Double, Double>? = null
        var minV: Double? = null
        var maxV: Double? = null
        var minVTs: Double? = null
        var maxVTs: Double? = null
        var firstV: Double? = null
        var lastValidV: Double? = null

        var dCount = 0
        var dArea = 0.0
        var dValidDur = 0.0
        val dSegments = ArrayList<Triple<Double, Double, Double>>()
        var lastD: Pair<Double, Int>? = null
        var minD: Int? = null
        var maxD: Int? = null
        var maxDTs: Double? = null

        // R1C2-01: Independent scan of all valid finite currentA samples so isolated spikes preserve peak C-rate.
        var currentSampleCount = 0
        var observedPeakDischargeA: Double? = null

        for (pt in trip.trackPoints) {
            if (!pt.timestamp.isFinite()) continue
            val prevT = lastTs
            if (prevT != null && pt.timestamp <= prevT) continue
            if (firstTs == null) firstTs = pt.timestamp
            lastTs = pt.timestamp

            val v = validVoltage(pt.voltageV, config)
            if (v != null) {
                vCount += 1
                if (firstV == null) firstV = v
                lastValidV = v
                if (minV == null || v < minV) {
                    minV = v
                    minVTs = pt.timestamp
                }
                if (maxV == null || v > maxV) {
                    maxV = v
                    maxVTs = pt.timestamp
                }
                val prev = lastV
                if (prev != null) {
                    val dt = pt.timestamp - prev.first
                    if (dt > 0.0 && dt <= config.maxTelemetryGapSec) {
                        vValidDur += dt
                        vArea += 0.5 * (prev.second + v) * dt
                    }
                }
                lastV = pt.timestamp to v
            } else {
                lastV = null
            }

            val d = validCellDelta(pt.cellDeltaMv, config)
            if (d != null) {
                dCount += 1
                if (minD == null || d < minD) minD = d
                if (maxD == null || d > maxD) {
                    maxD = d
                    maxDTs = pt.timestamp
                }
                val prev = lastD
                if (prev != null) {
                    val dt = pt.timestamp - prev.first
                    if (dt > 0.0 && dt <= config.maxTelemetryGapSec) {
                        dValidDur += dt
                        dArea += 0.5 * (prev.second + d).toDouble() * dt
                        dSegments.add(Triple(prev.second.toDouble(), d.toDouble(), dt))
                    }
                }
                lastD = pt.timestamp to d
            } else {
                lastD = null
            }

            val rawC = pt.currentA
            if (rawC != null && rawC.isFinite()) {
                currentSampleCount += 1
                if (rawC < -config.currentDeadbandAmps) {
                    observedPeakDischargeA = max(observedPeakDischargeA ?: 0.0, -rawC)
                }
            }
        }

        val trackSpanSec = if (firstTs != null && lastTs != null) max(0.0, lastTs - firstTs) else 0.0
        val refDurationSec = max(authDuration, trackSpanSec)

        return RideBatteryReport(
            referenceDurationSec = refDurationSec,
            voltage = buildVoltageMetrics(
                summary = trip.summary,
                sampleCount = vCount,
                voltageArea = vArea,
                validDurationSec = vValidDur,
                referenceDurationSec = refDurationSec,
                minV = minV,
                maxV = maxV,
                minVTs = minVTs,
                maxVTs = maxVTs,
                firstV = firstV,
                lastV = lastValidV,
                config = config
            ),
            cellDelta = buildCellDeltaMetrics(
                summary = trip.summary,
                sampleCount = dCount,
                cellDeltaArea = dArea,
                segments = dSegments,
                validDurationSec = dValidDur,
                referenceDurationSec = refDurationSec,
                minDelta = minD,
                maxDelta = maxD,
                maxDeltaTs = maxDTs,
                config = config
            ),
            cRate = buildCRateMetrics(
                trip = trip,
                currentSampleCount = currentSampleCount,
                observedPeakDischargeA = observedPeakDischargeA,
                referenceDurationSec = refDurationSec,
                config = config
            )
        )
    }

    private fun validVoltage(value: Double?, config: RideBatteryConfig): Double? {
        if (value == null || !value.isFinite()) return null
        return if (value >= config.minValidVoltageV && value <= config.maxValidVoltageV) value else null
    }

    private fun validCellDelta(value: Int?, config: RideBatteryConfig): Int? {
        if (value == null) return null
        return if (value >= 0 && value <= config.maxValidCellDeltaMv) value else null
    }

    private fun buildVoltageMetrics(
        summary: RideAnalyticsSummary,
        sampleCount: Int,
        voltageArea: Double,
        validDurationSec: Double,
        referenceDurationSec: Double,
        minV: Double?,
        maxV: Double?,
        minVTs: Double?,
        maxVTs: Double?,
        firstV: Double?,
        lastV: Double?,
        config: RideBatteryConfig
    ): RideBatteryVoltageMetrics {
        val coverage = if (referenceDurationSec > 0.0) min(1.0, validDurationSec / referenceDurationSec) else 0.0
        val sumStart = validVoltage(summary.startVoltageV, config)
        val sumEnd = validVoltage(summary.endVoltageV, config)
        val hasSummaryEndpoints = (sumStart != null || sumEnd != null)
        val fullCoverage = validDurationSec > 0.0 && coverage + 1e-12 >= config.minCoverageRatio

        // R1C2-02: Prefer authoritative summary start/end; fallback to track start/end ONLY when coverage >= minCoverageRatio.
        val startV: Double?
        val endV: Double?
        val dropV: Double?
        val dropReason: RideMetricUnavailableReason?
        if (hasSummaryEndpoints) {
            startV = sumStart
            endV = sumEnd
            dropV = if (sumStart != null && sumEnd != null) (sumStart - sumEnd) else null
            dropReason = if (dropV == null) RideMetricUnavailableReason.NO_VOLTAGE_DATA else null
        } else if (sampleCount >= 2 && fullCoverage && firstV != null && lastV != null) {
            startV = firstV
            endV = lastV
            dropV = firstV - lastV
            dropReason = null
        } else {
            startV = null
            endV = null
            dropV = null
            dropReason = if (sampleCount > 0) RideMetricUnavailableReason.INSUFFICIENT_COVERAGE else RideMetricUnavailableReason.NO_VOLTAGE_DATA
        }

        if (sampleCount > 0 && minV != null && maxV != null) {
            return RideBatteryVoltageMetrics(
                basis = RideBatteryMetricBasis.TRACK_DERIVED,
                sampleCount = sampleCount,
                validDurationSec = validDurationSec,
                coverageRatio = coverage,
                minVoltageV = minV,
                maxVoltageV = maxV,
                voltageSpanV = maxV - minV,
                minVoltageTimestamp = minVTs,
                maxVoltageTimestamp = maxVTs,
                avgVoltageV = if (fullCoverage) (voltageArea / validDurationSec) else null,
                startVoltageV = startV,
                endVoltageV = endV,
                voltageDropV = dropV,
                extremesUnavailableReason = null,
                avgUnavailableReason = if (fullCoverage) null else RideMetricUnavailableReason.INSUFFICIENT_COVERAGE,
                voltageDropUnavailableReason = dropReason,
                unavailableReason = null
            )
        }
        return RideBatteryVoltageMetrics(
            basis = if (hasSummaryEndpoints) RideBatteryMetricBasis.SUMMARY_FALLBACK else null,
            sampleCount = 0,
            validDurationSec = 0.0,
            coverageRatio = 0.0,
            minVoltageV = null,
            maxVoltageV = null,
            voltageSpanV = null,
            minVoltageTimestamp = null,
            maxVoltageTimestamp = null,
            avgVoltageV = null,
            startVoltageV = startV,
            endVoltageV = endV,
            voltageDropV = dropV,
            extremesUnavailableReason = RideMetricUnavailableReason.NO_VOLTAGE_DATA,
            avgUnavailableReason = RideMetricUnavailableReason.NO_VOLTAGE_DATA,
            voltageDropUnavailableReason = dropReason,
            unavailableReason = if (hasSummaryEndpoints) null else RideMetricUnavailableReason.NO_VOLTAGE_DATA
        )
    }

    private fun buildCellDeltaMetrics(
        summary: RideAnalyticsSummary,
        sampleCount: Int,
        cellDeltaArea: Double,
        segments: List<Triple<Double, Double, Double>>,
        validDurationSec: Double,
        referenceDurationSec: Double,
        minDelta: Int?,
        maxDelta: Int?,
        maxDeltaTs: Double?,
        config: RideBatteryConfig
    ): RideBatteryCellDeltaMetrics {
        val coverage = if (referenceDurationSec > 0.0) min(1.0, validDurationSec / referenceDurationSec) else 0.0
        val summaryMax = validCellDelta(summary.maxCellDeltaMv, config)
        if (sampleCount > 0) {
            val distOk = validDurationSec > 0.0 && coverage + 1e-12 >= config.minCoverageRatio
            return RideBatteryCellDeltaMetrics(
                basis = RideBatteryMetricBasis.TRACK_DERIVED,
                sampleCount = sampleCount,
                validDurationSec = validDurationSec,
                coverageRatio = coverage,
                minCellDeltaMv = minDelta,
                maxCellDeltaMv = maxDelta,
                maxCellDeltaTimestamp = maxDeltaTs,
                summaryMaxCellDeltaMv = summaryMax,
                avgCellDeltaMv = if (distOk) (cellDeltaArea / validDurationSec) else null,
                p95CellDeltaMv = if (distOk) timeWeightedPercentile(segments, 0.95) else null,
                distributionUnavailableReason = if (distOk) null else RideMetricUnavailableReason.INSUFFICIENT_COVERAGE,
                unavailableReason = null
            )
        }
        return RideBatteryCellDeltaMetrics(
            basis = if (summaryMax != null) RideBatteryMetricBasis.SUMMARY_FALLBACK else null,
            sampleCount = 0,
            validDurationSec = 0.0,
            coverageRatio = 0.0,
            minCellDeltaMv = null,
            maxCellDeltaMv = summaryMax,
            maxCellDeltaTimestamp = null,
            summaryMaxCellDeltaMv = summaryMax,
            avgCellDeltaMv = null,
            p95CellDeltaMv = null,
            distributionUnavailableReason = RideMetricUnavailableReason.NO_CELL_DELTA_DATA,
            unavailableReason = if (summaryMax != null) null else RideMetricUnavailableReason.NO_CELL_DELTA_DATA
        )
    }

    private fun buildCRateMetrics(
        trip: RideAnalyticsTrip,
        currentSampleCount: Int,
        observedPeakDischargeA: Double?,
        referenceDurationSec: Double,
        config: RideBatteryConfig
    ): RideBatteryCRateMetrics {
        val power = RidePowerAnalyzer.analyze(
            trip = trip,
            config = RidePowerEnergyConfig.create(
                maxPowerGapSec = config.maxCurrentGapSec,
                currentDeadbandAmps = config.currentDeadbandAmps
            )
        )
        val validCurDur = power.validCurrentDurationSec
        val curCoverage = if (referenceDurationSec > 0.0) min(1.0, validCurDur / referenceDurationSec) else 0.0
        val summaryPeakA = trip.summary.peakDischargeCurrentA?.takeIf { it.isFinite() && it > config.currentDeadbandAmps }

        val basis: RideBatteryMetricBasis?
        val avgDisA: Double?
        val peakDisA: Double?
        if (currentSampleCount > 0) {
            basis = RideBatteryMetricBasis.TRACK_DERIVED
            avgDisA = if (validCurDur > 0.0) power.avgDischargeCurrentA else null
            peakDisA = observedPeakDischargeA
        } else if (summaryPeakA != null) {
            basis = RideBatteryMetricBasis.SUMMARY_FALLBACK
            avgDisA = null
            peakDisA = summaryPeakA
        } else {
            basis = null
            avgDisA = null
            peakDisA = null
        }

        val avgCRate: Double?
        val avgReason: RideMetricUnavailableReason?
        val peakCRate: Double?
        val peakReason: RideMetricUnavailableReason?
        val cap = config.confirmedCapacityAh
        if (cap != null) {
            if (currentSampleCount == 0) {
                avgCRate = null
                avgReason = RideMetricUnavailableReason.NO_CURRENT_DATA
            } else if (validCurDur <= 0.0 || curCoverage + 1e-12 < config.minCoverageRatio) {
                avgCRate = null
                avgReason = RideMetricUnavailableReason.INSUFFICIENT_COVERAGE
            } else if (avgDisA != null) {
                avgCRate = avgDisA / cap
                avgReason = null
            } else {
                avgCRate = null
                avgReason = RideMetricUnavailableReason.NO_DISCHARGE_CURRENT
            }

            if (basis == null) {
                peakCRate = null
                peakReason = RideMetricUnavailableReason.NO_CURRENT_DATA
            } else if (peakDisA != null) {
                peakCRate = peakDisA / cap
                peakReason = null
            } else {
                peakCRate = null
                peakReason = RideMetricUnavailableReason.NO_DISCHARGE_CURRENT
            }
        } else {
            avgCRate = null
            avgReason = RideMetricUnavailableReason.NO_CONFIRMED_CAPACITY
            peakCRate = null
            peakReason = RideMetricUnavailableReason.NO_CONFIRMED_CAPACITY
        }

        return RideBatteryCRateMetrics(
            confirmedCapacityAh = config.confirmedCapacityAh,
            basis = basis,
            validCurrentDurationSec = validCurDur,
            dischargeCurrentDurationSec = power.dischargeCurrentDurationSec,
            currentCoverageRatio = curCoverage,
            avgDischargeCurrentA = avgDisA,
            peakDischargeCurrentA = peakDisA,
            avgDischargeCRate = avgCRate,
            peakDischargeCRate = peakCRate,
            avgUnavailableReason = avgReason,
            peakUnavailableReason = peakReason
        )
    }
}
