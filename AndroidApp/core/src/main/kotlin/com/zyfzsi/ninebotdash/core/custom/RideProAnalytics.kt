// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.core.custom

import java.util.Locale
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min

// MARK: - Phase 5: Professional Ride Analytics (1:1 with RideProAnalytics.swift)

data class RideAccelerationSplit(
    val id: String,
    val fromSpeedKmh: Double,
    val toSpeedKmh: Double,
    val bestTimeSec: Double?,
    val startTimestamp: Double?,
    val endTimestamp: Double?,
    val unavailableReason: RideMetricUnavailableReason?
)

data class RideHarshEvent(
    val id: String,
    val kind: Kind,
    val timestamp: Double,
    val accelerationMps2: Double,
    val speedKmh: Double,
    val latitude: Double,
    val longitude: Double
) {
    enum class Kind(val rawValue: String) {
        HARSH_ACCELERATION("harshAcceleration"),
        HARSH_BRAKING("harshBraking")
    }
}

data class RidePowerSpeedBin(
    val minSpeedKmh: Double,
    val maxSpeedKmh: Double,
    val durationSec: Double,
    val avgPowerWatts: Double
) {
    val id: String get() = "${minSpeedKmh.toInt()}-${maxSpeedKmh.toInt()}"
}

data class RideCruiseRangeAnalysis(
    val stableCruiseDurationSec: Double,
    val stableCruiseDistanceKm: Double,
    val stableCruiseAvgSpeedKmh: Double?,
    val stableCruiseWhPerKm: Double?,
    val kmPerOnePercentSoc: Double?,
    val fullChargeRangeEstimateKm: Double?,
    val limitationsNote: String,
    val unavailableReason: RideMetricUnavailableReason?
)

data class RideInternalResistanceEstimate(
    val pairedTransitionCount: Int,
    val maxTransientSagV: Double?,
    /** Estimated pack internal resistance (mΩ), strictly bounded & paired; null when synchronization/samples insufficient. */
    val estimatedResistanceMilliOhm: Double?,
    val resistanceRangeLowMilliOhm: Double?,
    val resistanceRangeHighMilliOhm: Double?,
    val disclaimer: String,
    val unavailableReason: RideMetricUnavailableReason?
)

enum class RideCellDeltaCategory { NONE, SPIKE, SUSTAINED }

data class RideProAnalyticsReport(
    val medianSampleIntervalSec: Double?,
    val accelerationSplits: List<RideAccelerationSplit>,
    val harshEvents: List<RideHarshEvent>,
    val powerSpeedCurve: List<RidePowerSpeedBin>,
    val cruiseRange: RideCruiseRangeAnalysis,
    val internalResistance: RideInternalResistanceEstimate,
    val cellDeltaCategory: RideCellDeltaCategory
)

data class RideBatteryLongTermHealthPoint(
    val tripId: String,
    val startedAt: Double,
    val maxCellDeltaMv: Int?,
    val cellDeltaCategory: RideCellDeltaCategory,
    val maxCellTempC: Double?,
    val avgWhPerKm: Double?,
    val estimatedResistanceMilliOhm: Double?
) {
    val id: String get() = tripId
}

data class RideBatteryLongTermHealthSummary(
    val tripCount: Int,
    val equivalentFullCycles: Double?,
    val weakCellAlertCount: Int,
    val cellDeltaSpikeCount: Int,
    val highTempAlertCount: Int,
    val points: List<RideBatteryLongTermHealthPoint>,
    val note: String
)

object RideProAnalyzer {
    private const val CELL_DELTA_THRESHOLD_MV = 50
    private const val MAX_CELL_SAMPLE_GAP_SEC = 12.0

    // Preserve recording order: sorting or sanitizing speed here could hide a break in the evidence.
    private fun assessCellDelta(trip: RideAnalyticsTrip, thresholdMv: Int): RideCellDeltaCategory {
        val peak = trip.summary.maxCellDeltaMv
        if (peak == null || peak < thresholdMv) return RideCellDeltaCategory.NONE
        var count = 0
        var firstSample = 0.0
        var lastSample = 0.0
        var previousTrackTime = 0.0
        var lastDelta = 0
        var timestamped = false
        val segmented = trip.segmentStartIndices.isNotEmpty()
        for ((index, point) in trip.trackPoints.withIndex()) {
            val delta = point.cellDeltaMv
            val trackTime = point.timestamp
            val frameTime = point.cellDeltaSampleTimestamp
            val sample = frameTime ?: trackTime
            if (delta == null || delta !in thresholdMv..5000 ||
                !trackTime.isFinite() || trackTime <= 0.0 || !sample.isFinite() || sample <= 0.0) {
                count = 0
                continue
            }
            if (count > 0 && ((segmented && index in trip.segmentStartIndices) ||
                    trackTime <= previousTrackTime || trackTime - previousTrackTime > MAX_CELL_SAMPLE_GAP_SEC ||
                    timestamped != (frameTime != null) || sample < lastSample)) {
                count = 0
            }
            previousTrackTime = trackTime
            // A cached frame is not a new measurement. Legacy tracks have only changes as evidence.
            if (count > 0 && (sample == lastSample || (frameTime == null && delta == lastDelta))) continue
            if (sample - lastSample > MAX_CELL_SAMPLE_GAP_SEC) {
                count = 0
            }
            if (count == 0) firstSample = sample
            count++
            lastSample = sample
            lastDelta = delta
            timestamped = frameTime != null
            if (count >= 3 && sample - firstSample >= 4.0) return RideCellDeltaCategory.SUSTAINED
        }
        return RideCellDeltaCategory.SPIKE
    }

    fun analyze(
        trip: RideAnalyticsTrip,
        nominalPackWh: Double? = null,
        maxAccelerationSampleDtSec: Double = 1.25
    ): RideProAnalyticsReport {
        val pts = sanitizePoints(trip.trackPoints)
        val dts = mutableListOf<Double>()
        for (i in 1 until pts.size) {
            val dt = pts[i].timestamp - pts[i - 1].timestamp
            if (dt > 0.0 && dt <= 5.0) dts.add(dt)
        }
        dts.sort()
        val medianDt = if (dts.isEmpty()) null else dts[dts.size / 2]

        return RideProAnalyticsReport(
            medianSampleIntervalSec = medianDt,
            accelerationSplits = computeAccelerationSplits(pts, maxAccelerationSampleDtSec),
            harshEvents = detectHarshEvents(pts),
            powerSpeedCurve = computePowerSpeedCurve(pts),
            cruiseRange = computeCruiseRange(trip, pts, nominalPackWh),
            internalResistance = estimateInternalResistance(pts),
            cellDeltaCategory = assessCellDelta(trip, CELL_DELTA_THRESHOLD_MV)
        )
    }

    fun analyzeBatteryLongTermHealth(
        trips: List<RideAnalyticsTrip>,
        nominalPackWh: Double? = null,
        metadataByTripId: Map<String, RideTripSidecarMetadata> = emptyMap(),
        selectedBatteryLabel: String? = null,
        weakCellThresholdMv: Int = CELL_DELTA_THRESHOLD_MV,
        highTempThresholdC: Double = 55.0
    ): RideBatteryLongTermHealthSummary {
        @Suppress("UNUSED_VARIABLE")
        val ignoredFallback = nominalPackWh // Explicitly never used as silent fallback for historical trips (V3-03 Rev 2).
        val activeFilter = selectedBatteryLabel?.trim()?.takeIf { it.isNotEmpty() }

        val filtered = trips.filter { trip ->
            if (activeFilter == null) return@filter true
            val meta = metadataByTripId[trip.id]
            val label = RideBatterySnapshotResolver.normalizedLabel(meta?.batterySnapshotLabel)
            if (label == activeFilter) return@filter true
            val uuid = RideBatterySnapshotResolver.normalizedUUID(meta?.batteryDeviceUUID)
            if (uuid == activeFilter.uppercase(Locale.US)) return@filter true
            false
        }.sortedBy { it.summary.startedAt }

        val distinctIdentities = HashSet<String>()
        val distinctUUIDs = HashSet<String>()
        var hasUnboundTrip = false
        var hasMissingHistoricalCapacity = false
        var minBoundWh: Double? = null
        var maxBoundWh: Double? = null

        var totalDischargedWh = 0.0
        var accumulatedCycleFraction = 0.0
        var weakCount = 0
        var spikeCount = 0
        var highTempCount = 0
        val points = mutableListOf<RideBatteryLongTermHealthPoint>()

        for (trip in filtered) {
            val s = trip.summary
            val meta = metadataByTripId[trip.id]
            val discharged = if (s.consumedWh.isFinite() && s.consumedWh > 0.0) s.consumedWh else 0.0
            totalDischargedWh += discharged

            val idKey = RideBatterySnapshotResolver.effectiveIdentityKey(meta)
            if (idKey != null) {
                distinctIdentities.add(idKey)
            } else {
                hasUnboundTrip = true
            }
            RideBatterySnapshotResolver.normalizedUUID(meta?.batteryDeviceUUID)?.let {
                distinctUUIDs.add(it)
            }

            val cap = RideBatterySnapshotResolver.resolvedHistoricalCapacity(meta)
            if (cap != null) {
                minBoundWh = minBoundWh?.let { min(it, cap.nominalWh) } ?: cap.nominalWh
                maxBoundWh = maxBoundWh?.let { max(it, cap.nominalWh) } ?: cap.nominalWh
                accumulatedCycleFraction += discharged / cap.nominalWh
            } else {
                hasMissingHistoricalCapacity = true
            }

            val category = assessCellDelta(trip, weakCellThresholdMv)
            when (category) {
                RideCellDeltaCategory.SUSTAINED -> weakCount++
                RideCellDeltaCategory.SPIKE -> spikeCount++
                RideCellDeltaCategory.NONE -> Unit
            }
            if (s.maxCellTempC != null && s.maxCellTempC >= highTempThresholdC) highTempCount += 1
            val rEst = estimateInternalResistance(sanitizePoints(trip.trackPoints)).estimatedResistanceMilliOhm
            points.add(
                RideBatteryLongTermHealthPoint(
                    tripId = trip.id,
                    startedAt = s.startedAt,
                    maxCellDeltaMv = s.maxCellDeltaMv,
                    cellDeltaCategory = category,
                    maxCellTempC = s.maxCellTempC,
                    avgWhPerKm = s.avgWhPerKm,
                    estimatedResistanceMilliOhm = rEst
                )
            )
        }

        val hasCapacityConflict = if (minBoundWh != null && maxBoundWh != null) {
            (maxBoundWh - minBoundWh) > max(10.0, minBoundWh * 0.02)
        } else {
            false
        }
        val hasMixedIdentities = distinctIdentities.size >= 2 || distinctUUIDs.size >= 2
        val hasMixedBoundAndUnbound = distinctIdentities.isNotEmpty() && hasUnboundTrip

        val cycles: Double?
        val note: String
        when {
            filtered.isEmpty() -> {
                cycles = null
                note = "暂无符合条件的骑行记录。"
            }
            hasMixedIdentities -> {
                cycles = null
                note = "检测到多块不同电池记录，已自动隔离防混算；请先筛选单一电池后再查看等效满循环。"
            }
            hasMixedBoundAndUnbound -> {
                cycles = null
                note = "包含未绑定电池身份的历史记录，禁止与已知电池混算；请先筛选单一电池。"
            }
            hasUnboundTrip -> {
                cycles = null
                note = "历史记录未绑定可信电池身份与容量快照，无法估算等效满循环。"
            }
            hasCapacityConflict -> {
                cycles = null
                note = "同名电池记录存在容量规格冲突，已拒绝按同一电池合并计算等效满循环。"
            }
            hasMissingHistoricalCapacity -> {
                cycles = null
                note = "部分或全部历史记录缺少绑定容量快照（禁止回退当前电池配置），无法计算等效满循环。"
            }
            totalDischargedWh > 0.0 && accumulatedCycleFraction > 0.0 -> {
                cycles = accumulatedCycleFraction
                note = "等效循环按每趟行程保存的电池容量估算，用于跟踪累计使用量。更换配置后，历史数值保持不变。"
            }
            else -> {
                cycles = null
                note = "暂无有效放电量用于估算等效满循环。"
            }
        }

        return RideBatteryLongTermHealthSummary(
            tripCount = filtered.size,
            equivalentFullCycles = cycles,
            weakCellAlertCount = weakCount,
            cellDeltaSpikeCount = spikeCount,
            highTempAlertCount = highTempCount,
            points = points,
            note = note
        )
    }

    // MARK: - Sub-Analyzers

    private fun sanitizePoints(raw: List<RideAnalyticsTrackPoint>): List<RideAnalyticsTrackPoint> {
        val result = ArrayList<RideAnalyticsTrackPoint>(raw.size)
        var lastTs: Double? = null
        for (p in raw) {
            if (!p.timestamp.isFinite() || !p.speedKmh.isFinite() || p.speedKmh < 0.0) continue
            if (lastTs != null && p.timestamp <= lastTs) continue
            lastTs = p.timestamp
            result.add(p)
        }
        return result
    }

    private fun computeAccelerationSplits(
        pts: List<RideAnalyticsTrackPoint>,
        maxDt: Double
    ): List<RideAccelerationSplit> {
        val targets = listOf(
            Triple("0-30", 0.0, 30.0),
            Triple("0-40", 0.0, 40.0),
            Triple("0-50", 0.0, 50.0),
            Triple("30-60", 30.0, 60.0)
        )
        if (pts.size < 3) {
            return targets.map {
                RideAccelerationSplit(
                    id = it.first,
                    fromSpeedKmh = it.second,
                    toSpeedKmh = it.third,
                    bestTimeSec = null,
                    startTimestamp = null,
                    endTimestamp = null,
                    unavailableReason = RideMetricUnavailableReason.INSUFFICIENT_COVERAGE
                )
            }
        }

        val runs = mutableListOf<List<RideAnalyticsTrackPoint>>()
        var cur = mutableListOf(pts[0])
        for (i in 1 until pts.size) {
            val dt = pts[i].timestamp - pts[i - 1].timestamp
            if (dt > 0.0 && dt <= maxDt) {
                cur.add(pts[i])
            } else {
                if (cur.size >= 2) runs.add(cur)
                cur = mutableListOf(pts[i])
            }
        }
        if (cur.size >= 2) runs.add(cur)
        if (runs.isEmpty()) {
            return targets.map {
                RideAccelerationSplit(
                    id = it.first,
                    fromSpeedKmh = it.second,
                    toSpeedKmh = it.third,
                    bestTimeSec = null,
                    startTimestamp = null,
                    endTimestamp = null,
                    unavailableReason = RideMetricUnavailableReason.INSUFFICIENT_COVERAGE
                )
            }
        }

        return targets.map { (id, fromSpd, toSpd) ->
            var bestDur: Double? = null
            var bestStart: Double? = null
            var bestEnd: Double? = null
            val startGate = if (fromSpd <= 0.1) 1.5 else fromSpd

            for (run in runs) {
                var activeStart: Double? = null
                for (i in 0 until run.size - 1) {
                    val a = run[i]
                    val b = run[i + 1]
                    if (a.speedKmh <= startGate && b.speedKmh > startGate) {
                        val frac = (startGate - a.speedKmh) / max(1e-6, b.speedKmh - a.speedKmh)
                        activeStart = a.timestamp + (b.timestamp - a.timestamp) * min(1.0, max(0.0, frac))
                    } else if (b.speedKmh < max(0.0, startGate - 3.0)) {
                        activeStart = null
                    }
                    val sTs = activeStart
                    if (sTs != null && b.speedKmh >= toSpd) {
                        val frac = (toSpd - a.speedKmh) / max(1e-6, b.speedKmh - a.speedKmh)
                        val endTs = if (a.speedKmh >= toSpd) {
                            a.timestamp
                        } else {
                            a.timestamp + (b.timestamp - a.timestamp) * min(1.0, max(0.0, frac))
                        }
                        val dur = endTs - sTs
                        if (dur in 0.4..30.0) {
                            if (bestDur == null || dur < bestDur) {
                                bestDur = dur
                                bestStart = sTs
                                bestEnd = endTs
                            }
                        }
                        activeStart = null
                    }
                }
            }
            RideAccelerationSplit(
                id = id,
                fromSpeedKmh = fromSpd,
                toSpeedKmh = toSpd,
                bestTimeSec = bestDur,
                startTimestamp = bestStart,
                endTimestamp = bestEnd,
                unavailableReason = if (bestDur == null) RideMetricUnavailableReason.INSUFFICIENT_DISTANCE else null
            )
        }
    }

    private fun detectHarshEvents(pts: List<RideAnalyticsTrackPoint>): List<RideHarshEvent> {
        if (pts.size < 2) return emptyList()
        val events = mutableListOf<RideHarshEvent>()
        var lastEventTs = -Double.MAX_VALUE
        for (i in 1 until pts.size) {
            val a = pts[i - 1]
            val b = pts[i]
            val dt = b.timestamp - a.timestamp
            if (dt < 0.2 || dt > 2.5) continue
            val accel = ((b.speedKmh - a.speedKmh) / 3.6) / dt
            if (abs(accel) > 12.0) continue // Reject GPS glitch spikes
            if (accel >= 2.5 && (b.timestamp - lastEventTs) >= 3.0) {
                events.add(
                    RideHarshEvent(
                        id = "ha-${b.timestamp.toLong()}",
                        kind = RideHarshEvent.Kind.HARSH_ACCELERATION,
                        timestamp = b.timestamp,
                        accelerationMps2 = accel,
                        speedKmh = b.speedKmh,
                        latitude = b.latitude,
                        longitude = b.longitude
                    )
                )
                lastEventTs = b.timestamp
            } else if (accel <= -3.0 && a.speedKmh >= 10.0 && (b.timestamp - lastEventTs) >= 3.0) {
                events.add(
                    RideHarshEvent(
                        id = "hb-${b.timestamp.toLong()}",
                        kind = RideHarshEvent.Kind.HARSH_BRAKING,
                        timestamp = b.timestamp,
                        accelerationMps2 = accel,
                        speedKmh = b.speedKmh,
                        latitude = b.latitude,
                        longitude = b.longitude
                    )
                )
                lastEventTs = b.timestamp
            }
        }
        return events
    }

    private fun computePowerSpeedCurve(pts: List<RideAnalyticsTrackPoint>): List<RidePowerSpeedBin> {
        if (pts.size < 2) return emptyList()
        val binDur = HashMap<Int, Double>()
        val binEnergyWsec = HashMap<Int, Double>()
        for (i in 1 until pts.size) {
            val a = pts[i - 1]
            val b = pts[i]
            val dt = b.timestamp - a.timestamp
            val pA = a.powerWatts
            val pB = b.powerWatts
            if (dt <= 0.0 || dt > EnergyCredibilityPolicy.MAX_POWER_SAMPLE_AGE_SEC ||
                pA == null || pB == null || !pA.isFinite() || !pB.isFinite()
            ) continue
            val avgSpd = 0.5 * (a.speedKmh + b.speedKmh)
            if (avgSpd < 2.0) continue
            val binIdx = min(10, (avgSpd / 10.0).toInt())
            binDur[binIdx] = (binDur[binIdx] ?: 0.0) + dt
            binEnergyWsec[binIdx] = (binEnergyWsec[binIdx] ?: 0.0) + 0.5 * (pA + pB) * dt
        }
        return binDur.keys.sorted().mapNotNull { idx ->
            val dur = binDur[idx] ?: 0.0
            if (dur < 2.0) return@mapNotNull null
            RidePowerSpeedBin(
                minSpeedKmh = (idx * 10).toDouble(),
                maxSpeedKmh = ((idx + 1) * 10).toDouble(),
                durationSec = dur,
                avgPowerWatts = (binEnergyWsec[idx] ?: 0.0) / dur
            )
        }
    }

    private fun computeCruiseRange(
        trip: RideAnalyticsTrip,
        pts: List<RideAnalyticsTrackPoint>,
        nominalPackWh: Double?
    ): RideCruiseRangeAnalysis {
        var cruiseDur = 0.0
        var cruiseDistKm = 0.0
        var cruiseNetWh = 0.0
        var runDur = 0.0
        var runDist = 0.0
        var runWh = 0.0
        var runMinS = Double.MAX_VALUE
        var runMaxS = 0.0

        fun flushRun() {
            if (runDur >= 15.0) {
                cruiseDur += runDur
                cruiseDistKm += runDist
                cruiseNetWh += runWh
            }
            runDur = 0.0
            runDist = 0.0
            runWh = 0.0
            runMinS = Double.MAX_VALUE
            runMaxS = 0.0
        }

        // V3-01: explicit pts.size >= 2 guard
        if (pts.size >= 2) {
            for (i in 1 until pts.size) {
                val a = pts[i - 1]
                val b = pts[i]
                val dt = b.timestamp - a.timestamp
                val pA = a.powerWatts
                val pB = b.powerWatts
                if (dt <= 0.0 || dt > EnergyCredibilityPolicy.MAX_POWER_SAMPLE_AGE_SEC ||
                    pA == null || pB == null || !pA.isFinite() || !pB.isFinite() ||
                    a.speedKmh < 12.0 || b.speedKmh < 12.0
                ) {
                    flushRun()
                    continue
                }
                val nextMin = min(runMinS, min(a.speedKmh, b.speedKmh))
                val nextMax = max(runMaxS, max(a.speedKmh, b.speedKmh))
                if ((nextMax - nextMin) <= 6.0) {
                    runMinS = nextMin
                    runMaxS = nextMax
                    runDur += dt
                    runDist += 0.5 * (a.speedKmh + b.speedKmh) / 3600.0 * dt
                    runWh += 0.5 * (pA + pB) * dt / 3600.0
                } else {
                    flushRun()
                }
            }
        }
        flushRun()

        val cruiseAvgSpd = if (cruiseDur > 0.0) cruiseDistKm / (cruiseDur / 3600.0) else null
        val cruiseWhPerKm = if (cruiseDistKm >= 0.1 && cruiseNetWh > 0.01) cruiseNetWh / cruiseDistKm else null

        val kmPerSoc = run {
            val s0 = trip.summary.startSocPercent
            val s1 = trip.summary.endSocPercent
            if (s0 != null && s1 != null && (s0 - s1) >= 3 && trip.summary.distanceKm >= 0.5) {
                trip.summary.distanceKm / (s0 - s1).toDouble()
            } else {
                null
            }
        }

        val fullRangeKm = run {
            if (kmPerSoc != null) return@run kmPerSoc * 100.0
            val whKm = cruiseWhPerKm ?: trip.summary.avgWhPerKm
            if (nominalPackWh != null && nominalPackWh > 100.0 && whKm != null && whKm > 1.0) {
                nominalPackWh / whKm
            } else {
                null
            }
        }

        val notes = mutableListOf(String.format(Locale.US, "样本里程 %.2f km", trip.summary.distanceKm))
        trip.summary.ambientTempC?.let { notes.add(String.format(Locale.US, "气温 %.0f℃", it)) }
        trip.summary.elevationGainMeters?.takeIf { it > 0.0 }?.let { notes.add(String.format(Locale.US, "爬升 +%.0f m", it)) }
        notes.add("续航估算受风阻、坡度与温度影响")

        val reason = if (cruiseWhPerKm == null && kmPerSoc == null && fullRangeKm == null) {
            RideMetricUnavailableReason.INSUFFICIENT_COVERAGE
        } else {
            null
        }
        return RideCruiseRangeAnalysis(
            stableCruiseDurationSec = cruiseDur,
            stableCruiseDistanceKm = cruiseDistKm,
            stableCruiseAvgSpeedKmh = cruiseAvgSpd,
            stableCruiseWhPerKm = cruiseWhPerKm,
            kmPerOnePercentSoc = kmPerSoc,
            fullChargeRangeEstimateKm = fullRangeKm,
            limitationsNote = notes.joinToString(" · "),
            unavailableReason = reason
        )
    }

    private fun estimateInternalResistance(pts: List<RideAnalyticsTrackPoint>): RideInternalResistanceEstimate {
        val disclaimer = "内阻根据电压和电流的同步变化估算。请在温度和电量相近时比较，排查电芯故障还需结合保护板告警和检测结果。"
        if (pts.size < 2) {
            return RideInternalResistanceEstimate(
                pairedTransitionCount = 0,
                maxTransientSagV = null,
                estimatedResistanceMilliOhm = null,
                resistanceRangeLowMilliOhm = null,
                resistanceRangeHighMilliOhm = null,
                disclaimer = disclaimer,
                unavailableReason = RideMetricUnavailableReason.INSUFFICIENT_COVERAGE
            )
        }
        val rSamples = mutableListOf<Double>()
        var maxSagV: Double? = null

        for (i in 1 until pts.size) {
            val a = pts[i - 1]
            val b = pts[i]
            val dt = b.timestamp - a.timestamp
            val vA = a.voltageV
            val vB = b.voltageV
            val cA = a.currentA
            val cB = b.currentA
            if (dt <= 0.0 || dt > EnergyCredibilityPolicy.MAX_POWER_SAMPLE_AGE_SEC ||
                vA == null || vB == null || cA == null || cB == null ||
                !vA.isFinite() || !vB.isFinite() || vA < 10.0 || vB < 10.0 ||
                !cA.isFinite() || !cB.isFinite()
            ) continue
            val dI = cA - cB
            val dV = vA - vB
            if (abs(dI) >= 10.0 && (dV * dI) > 0.0) {
                val rMilli = (dV / dI) * 1000.0
                if (rMilli in 5.0..500.0) {
                    rSamples.add(rMilli)
                    if (dI > 0.0) maxSagV = max(maxSagV ?: 0.0, dV)
                }
            }
        }
        if (rSamples.size < 3) {
            return RideInternalResistanceEstimate(
                pairedTransitionCount = rSamples.size,
                maxTransientSagV = maxSagV,
                estimatedResistanceMilliOhm = null,
                resistanceRangeLowMilliOhm = null,
                resistanceRangeHighMilliOhm = null,
                disclaimer = disclaimer,
                unavailableReason = RideMetricUnavailableReason.INSUFFICIENT_COVERAGE
            )
        }
        val sorted = rSamples.sorted()
        val med = sorted[sorted.size / 2]
        val p25 = sorted[sorted.size / 4]
        val p75 = sorted[min(sorted.size - 1, (sorted.size * 3) / 4)]
        return RideInternalResistanceEstimate(
            pairedTransitionCount = rSamples.size,
            maxTransientSagV = maxSagV,
            estimatedResistanceMilliOhm = med,
            resistanceRangeLowMilliOhm = p25,
            resistanceRangeHighMilliOhm = p75,
            disclaimer = disclaimer,
            unavailableReason = null
        )
    }
}
