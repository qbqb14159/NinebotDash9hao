// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.core.custom

import java.text.SimpleDateFormat
import java.util.Calendar
import java.util.Date
import java.util.Locale
import java.util.TimeZone
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

// MARK: - Phase 3: History Statistics & Common Route Analytics (1:1 with RideHistoryAnalytics.swift)

sealed class RideHistoryPeriod {
    data object Week : RideHistoryPeriod()
    data object Month : RideHistoryPeriod()
    data object Year : RideHistoryPeriod()
    data object All : RideHistoryPeriod()
    data class Custom(val startSec: Double, val endSec: Double) : RideHistoryPeriod()

    val displayName: String
        get() = when (this) {
            Week -> "本周"
            Month -> "本月"
            Year -> "今年"
            All -> "全部"
            is Custom -> "自定义"
        }
}

data class RideHistoryFilter(
    val vehicleOrTag: String? = null,
    val batteryProfileId: String? = null,
    val tag: String? = null,
    val vehicleName: String? = null
) {
    val normalizedVehicleOrTag: String? = vehicleOrTag?.trim()?.takeIf { it.isNotEmpty() }
    val normalizedBatteryProfileId: String? = batteryProfileId?.trim()?.takeIf { it.isNotEmpty() }
    val normalizedTag: String? = tag?.trim()?.takeIf { it.isNotEmpty() }
    val normalizedVehicleName: String? = vehicleName?.trim()?.takeIf { it.isNotEmpty() }

    companion object {
        val NONE = RideHistoryFilter()
    }
}

data class RidePeriodSummary(
    val tripCount: Int,
    val totalDistanceKm: Double,
    val totalDurationSec: Double,
    val totalConsumedWh: Double,
    val totalRegenWh: Double,
    val totalNetWh: Double,
    /** Aggregate Wh/km computed strictly from trips with valid energy (`sum(validNetWh) / sum(validDistanceKm)`). */
    val avgWhPerKm: Double?,
    val avgSpeedKmh: Double?,
    val maxSpeedKmh: Double?,
    val totalElevationGainMeters: Double,
    val estimatedElectricityCostYuan: Double?
)

data class RidePeriodComparison(
    val distanceDeltaRatio: Double?,
    val durationDeltaRatio: Double?,
    val tripCountDeltaRatio: Double?,
    val avgWhPerKmDeltaRatio: Double?
)

data class RideCalendarDayBucket(
    /** Local calendar day key (`yyyy-MM-dd`). */
    val dayKey: String,
    val dayStartTimestamp: Double,
    val tripCount: Int,
    val distanceKm: Double,
    val durationSec: Double,
    val avgWhPerKm: Double?
) {
    val id: String get() = dayKey
}

data class RideTrendBucket(
    val id: String,
    val label: String,
    val startTimestamp: Double,
    val tripCount: Int,
    val distanceKm: Double,
    val durationSec: Double,
    val avgWhPerKm: Double?
)

data class RidePersonalRecord(
    val id: String,
    val title: String,
    val valueText: String,
    val numericValue: Double,
    val unit: String,
    val tripId: String,
    val achievedAt: Double
)

data class RideHistoryStatsReport(
    val current: RidePeriodSummary,
    val previous: RidePeriodSummary?,
    val comparison: RidePeriodComparison?,
    val calendarDays: List<RideCalendarDayBucket>,
    val trends: List<RideTrendBucket>,
    val personalRecords: List<RidePersonalRecord>,
    val matchedTripIds: List<String>
)

// MARK: - Common Routes (Manual + Auto-Matched)

enum class RideRouteDirection(val rawValue: String) {
    FORWARD("forward"),
    REVERSE("reverse")
}

data class RideRouteComparisonEntry(
    val tripId: String,
    val startedAt: Double,
    val direction: RideRouteDirection,
    val overlapRatio: Double,
    val distanceKm: Double,
    val durationSec: Double,
    val avgSpeedKmh: Double,
    val avgWhPerKm: Double?,
    val stopCount: Int?,
    val weatherText: String?,
    val ambientTempC: Double?,
    val configTag: String?
) {
    val id: String get() = tripId
}

data class RideCommonRouteCluster(
    val id: String,
    val name: String,
    val isManual: Boolean,
    val representativeTripId: String,
    val startLatitude: Double,
    val startLongitude: Double,
    val endLatitude: Double,
    val endLongitude: Double,
    val medianDistanceKm: Double,
    val entries: List<RideRouteComparisonEntry>
) {
    val rideCount: Int get() = entries.size
    val fastestDurationSec: Double? get() = entries.minOfOrNull { it.durationSec }
    val bestWhPerKm: Double? get() = entries.mapNotNull { it.avgWhPerKm }.minOrNull()
}

/** Read the archived samples in place without copying telemetry into analytics models. */
interface RideHistorySample {
    val timestamp: Double
    val speedKmh: Double
    val altitudeMeters: Double
}

data class RideHistoryMetrics(
    val maxSpeedKmh: Double,
    val elevationGainMeters: Double?,
    val elevationLossMeters: Double?
) {
    companion object {
        private const val SPEED_JUMP_KMH = 15.0
        private const val BAND = RideElevationAccumulator.DEFAULT_ELEVATION_HYSTERESIS_METERS
        private const val EXCURSION = 2 * BAND

        fun analyze(
            points: List<RideHistorySample>,
            segmentStarts: Set<Int>,
            archivedPeak: Double,
            archivedGain: Double?,
            archivedLoss: Double?
        ): RideHistoryMetrics {
            val elevation = RideElevationAccumulator()
            var hasElevationInterval = false
            var peak = 0.0
            var hasSpeedWindow = false
            var rejectedSpeed = false

            // Preserve archive order. Pauses, edits and repeated timestamps end a run.
            var start = 0
            while (start < points.size) {
                var end = start
                while (end < points.lastIndex) {
                    val dt = points[end + 1].timestamp - points[end].timestamp
                    if (!(dt > 0 && dt <= RideElevationAccumulator.DEFAULT_MAX_CONTINUOUS_GAP_SEC) ||
                        (segmentStarts.isNotEmpty() && end + 1 in segmentStarts)
                    ) break
                    end++
                }
                elevation.breakContinuity()
                var lastAltitude: Double? = null
                for (i in start..end) {
                    val point = points[i]
                    if (!point.timestamp.isFinite()) continue
                    // At a boundary both witnesses must come from the same side.
                    val first = if (i == start) i + 1 else i - 1
                    val second = when (i) {
                        start -> i + 2
                        end -> i - 2
                        else -> i + 1
                    }
                    val a = if (end - start >= 2) points[first] else null
                    val b = if (end - start >= 2) points[second] else null
                    var speed = point.speedKmh
                    if (speed.isFinite() && speed >= 0) {
                        if (a != null && b != null && a.speedKmh.isFinite() && a.speedKmh >= 0 &&
                            b.speedKmh.isFinite() && b.speedKmh >= 0
                        ) {
                            hasSpeedWindow = true
                            val supported = max(a.speedKmh, b.speedKmh)
                            if (speed - supported > SPEED_JUMP_KMH) {
                                rejectedSpeed = true
                                speed = supported
                            }
                        }
                        peak = max(peak, speed)
                    }

                    var altitude = point.altitudeMeters
                    if (!RideElevationAccumulator.isValidAltitude(altitude)) {
                        elevation.breakContinuity()
                        lastAltitude = null
                        continue
                    }
                    val left = if (i == start) a?.altitudeMeters else lastAltitude
                    val right = b?.altitudeMeters
                    if (left != null && right != null &&
                        RideElevationAccumulator.isValidAltitude(left) && RideElevationAccumulator.isValidAltitude(right) &&
                        abs(altitude - left) >= EXCURSION && abs(altitude - right) >= EXCURSION &&
                        (altitude - left) * (altitude - right) > 0 &&
                        ((i != start && i != end) || abs(left - right) <= BAND)
                    ) altitude = left
                    if (lastAltitude != null) {
                        if (abs(altitude - lastAltitude) > 2 * EXCURSION) elevation.breakContinuity()
                        else hasElevationInterval = true
                    }
                    elevation.ingest(altitude, speedKmh = speed, timestamp = point.timestamp)
                    lastAltitude = altitude
                }
                start = end + 1
            }

            // Preserve plausible live peaks lost to downsampling, and unsupported archive fields.
            val replacePeak = hasSpeedWindow &&
                (rejectedSpeed || archivedPeak - peak > SPEED_JUMP_KMH || peak > archivedPeak)
            return RideHistoryMetrics(
                if (replacePeak) peak else archivedPeak,
                if (hasElevationInterval) elevation.gainMeters else archivedGain,
                if (hasElevationInterval) elevation.lossMeters else archivedLoss
            )
        }
    }
}

// MARK: - Analyzer

object RideHistoryAnalyzer {

    private data class TimeWindow(val lowerBound: Double, val upperBound: Double)

    fun analyze(
        trips: List<RideAnalyticsTrip>,
        period: RideHistoryPeriod = RideHistoryPeriod.All,
        referenceDateMs: Long = System.currentTimeMillis(),
        timeZone: TimeZone = TimeZone.getDefault(),
        filter: RideHistoryFilter = RideHistoryFilter.NONE,
        metadataByTripId: Map<String, RideTripSidecarMetadata> = emptyMap(),
        electricityPricePerKwh: Double = RideAnalyticsThresholds.DEFAULT.defaultElectricityPricePerKwh,
        chargingEfficiency: Double = RideAnalyticsThresholds.DEFAULT.defaultChargingEfficiency
    ): RideHistoryStatsReport {
        // Deduplicate by trip id, keeping latest updatedAt/endedAt
        val dedup = LinkedHashMap<String, RideAnalyticsTrip>()
        for (t in trips) {
            val existing = dedup[t.id]
            if (existing != null) {
                val existingTs = existing.summary.updatedAt ?: existing.summary.endedAt
                val incomingTs = t.summary.updatedAt ?: t.summary.endedAt
                if (incomingTs >= existingTs) {
                    dedup[t.id] = t
                }
            } else {
                dedup[t.id] = t
            }
        }

        val strictTag = filter.normalizedTag
        val strictVehicle = filter.normalizedVehicleName
        val tagFilter = filter.normalizedVehicleOrTag
        val batFilter = filter.normalizedBatteryProfileId

        val filteredAll = dedup.values.filter { trip ->
            val meta = metadataByTripId[trip.id]
            if (strictTag != null) {
                val tags = meta?.tags ?: emptyList()
                if (strictTag !in tags) return@filter false
            }
            if (strictVehicle != null) {
                if ((meta?.vehicleSnapshotName ?: "") != strictVehicle) return@filter false
            }
            if (tagFilter != null) {
                val tags = meta?.tags ?: emptyList()
                val veh = meta?.vehicleSnapshotName ?: ""
                if (tagFilter !in tags && veh != tagFilter) return@filter false
            }
            if (batFilter != null) {
                val normLabel = RideBatterySnapshotResolver.normalizedLabel(meta?.batterySnapshotLabel)
                val normUUID = RideBatterySnapshotResolver.normalizedUUID(meta?.batteryDeviceUUID)
                if (normLabel != batFilter && normUUID != batFilter.uppercase(Locale.US)) return@filter false
            }
            true
        }.sortedByDescending { it.summary.startedAt }

        val (curRange, prevRange) = resolveDateRanges(period, referenceDateMs, timeZone)
        val curTrips = if (curRange != null) {
            filteredAll.filter { it.summary.startedAt >= curRange.lowerBound && it.summary.startedAt < curRange.upperBound }
        } else {
            filteredAll
        }
        val prevTrips = prevRange?.let { r ->
            filteredAll.filter { it.summary.startedAt >= r.lowerBound && it.summary.startedAt < r.upperBound }
        }

        val currentSummary = summarize(curTrips, electricityPricePerKwh, chargingEfficiency)
        val prevSummary = prevTrips?.let { summarize(it, electricityPricePerKwh, chargingEfficiency) }
        val comparison = prevSummary?.let { compare(currentSummary, it) }

        return RideHistoryStatsReport(
            current = currentSummary,
            previous = prevSummary,
            comparison = comparison,
            calendarDays = buildCalendarBuckets(curTrips, timeZone),
            trends = buildTrendBuckets(curTrips, period, timeZone),
            personalRecords = buildPersonalRecords(curTrips),
            matchedTripIds = curTrips.map { it.id }
        )
    }

    fun matchCommonRoutes(
        trips: List<RideAnalyticsTrip>,
        manualRoutes: List<RideManualRouteDefinition> = emptyList(),
        metadataByTripId: Map<String, RideTripSidecarMetadata> = emptyMap(),
        endpointToleranceMeters: Double = 300.0,
        corridorToleranceMeters: Double = 150.0,
        minOverlapRatio: Double = 0.65
    ): List<RideCommonRouteCluster> {
        data class PreparedTrack(
            val trip: RideAnalyticsTrip,
            val coords: List<Pair<Double, Double>>
        )

        val prepared = trips.mapNotNull { trip ->
            val valid = trip.trackPoints.filter { RideAnalyticsGeoMath.isValidCoordinate(it.latitude, it.longitude) }
            if (valid.size < 4 || trip.summary.distanceKm < 0.3) return@mapNotNull null
            PreparedTrack(trip, resampleCoords(valid, 36))
        }.sortedByDescending { it.trip.summary.startedAt }

        val assignedTripIds = HashSet<String>()
        val clusters = mutableListOf<RideCommonRouteCluster>()

        fun makeEntry(trip: RideAnalyticsTrip, dir: RideRouteDirection, overlap: Double): RideRouteComparisonEntry {
            val s = trip.summary
            return RideRouteComparisonEntry(
                tripId = trip.id,
                startedAt = s.startedAt,
                direction = dir,
                overlapRatio = overlap,
                distanceKm = s.distanceKm,
                durationSec = s.durationSec,
                avgSpeedKmh = s.avgSpeedKmh,
                avgWhPerKm = validEnergyRate(s),
                stopCount = null,
                weatherText = s.weatherText,
                ambientTempC = s.ambientTempC,
                configTag = metadataByTripId[trip.id]?.modTag
            )
        }

        // 1. Manual routes first
        for (manual in manualRoutes) {
            val anchor = prepared.firstOrNull { it.trip.id == manual.representativeTripId } ?: continue
            val entries = mutableListOf<RideRouteComparisonEntry>()
            for (cand in prepared) {
                if (cand.trip.id == anchor.trip.id) {
                    entries.add(makeEntry(cand.trip, RideRouteDirection.FORWARD, 1.0))
                    assignedTripIds.add(cand.trip.id)
                } else {
                    val matched = matchPair(
                        anchor = anchor.coords,
                        candidate = cand.coords,
                        endpointTol = endpointToleranceMeters,
                        corridorTol = corridorToleranceMeters,
                        minOverlap = minOverlapRatio
                    )
                    if (matched != null) {
                        entries.add(makeEntry(cand.trip, matched.first, matched.second))
                        assignedTripIds.add(cand.trip.id)
                    }
                }
            }
            if (entries.isNotEmpty()) {
                clusters.add(
                    buildCluster(
                        id = manual.id,
                        name = manual.name,
                        isManual = true,
                        anchor = anchor.trip,
                        anchorCoords = anchor.coords,
                        entries = entries
                    )
                )
            }
        }

        // 2. Automatic clustering for remaining unassigned trips (>= 2 matched rides)
        var autoIndex = 1
        for (anchor in prepared) {
            if (anchor.trip.id in assignedTripIds) continue
            val entries = mutableListOf(makeEntry(anchor.trip, RideRouteDirection.FORWARD, 1.0))
            val matchedIds = mutableListOf(anchor.trip.id)
            for (cand in prepared) {
                if (cand.trip.id == anchor.trip.id || cand.trip.id in assignedTripIds) continue
                val matched = matchPair(
                    anchor = anchor.coords,
                    candidate = cand.coords,
                    endpointTol = endpointToleranceMeters,
                    corridorTol = corridorToleranceMeters,
                    minOverlap = minOverlapRatio
                )
                if (matched != null) {
                    entries.add(makeEntry(cand.trip, matched.first, matched.second))
                    matchedIds.add(cand.trip.id)
                }
            }
            if (entries.size >= 2) {
                assignedTripIds.addAll(matchedIds)
                val distStr = String.format(Locale.US, "%.1f km", anchor.trip.summary.distanceKm)
                clusters.add(
                    buildCluster(
                        id = "auto-route-${anchor.trip.id}",
                        name = "常用路线 #$autoIndex（$distStr）",
                        isManual = false,
                        anchor = anchor.trip,
                        anchorCoords = anchor.coords,
                        entries = entries
                    )
                )
                autoIndex += 1
            }
        }

        return clusters.sortedByDescending { it.rideCount }
    }

    // MARK: - Helpers

    private fun resolveDateRanges(
        period: RideHistoryPeriod,
        referenceDateMs: Long,
        timeZone: TimeZone
    ): Pair<TimeWindow?, TimeWindow?> {
        return when (period) {
            RideHistoryPeriod.All -> Pair(null, null)
            RideHistoryPeriod.Week -> {
                val cal = Calendar.getInstance(timeZone)
                cal.timeInMillis = referenceDateMs
                cal.set(Calendar.DAY_OF_WEEK, cal.firstDayOfWeek)
                zeroOutTime(cal)
                val curStart = cal.timeInMillis / 1000.0
                cal.add(Calendar.WEEK_OF_YEAR, 1)
                val curEnd = cal.timeInMillis / 1000.0
                cal.add(Calendar.WEEK_OF_YEAR, -2)
                val prevStart = cal.timeInMillis / 1000.0
                Pair(TimeWindow(curStart, curEnd), TimeWindow(prevStart, curStart))
            }
            RideHistoryPeriod.Month -> {
                val cal = Calendar.getInstance(timeZone)
                cal.timeInMillis = referenceDateMs
                cal.set(Calendar.DAY_OF_MONTH, 1)
                zeroOutTime(cal)
                val curStart = cal.timeInMillis / 1000.0
                cal.add(Calendar.MONTH, 1)
                val curEnd = cal.timeInMillis / 1000.0
                cal.add(Calendar.MONTH, -2)
                val prevStart = cal.timeInMillis / 1000.0
                Pair(TimeWindow(curStart, curEnd), TimeWindow(prevStart, curStart))
            }
            RideHistoryPeriod.Year -> {
                val cal = Calendar.getInstance(timeZone)
                cal.timeInMillis = referenceDateMs
                cal.set(Calendar.MONTH, Calendar.JANUARY)
                cal.set(Calendar.DAY_OF_MONTH, 1)
                zeroOutTime(cal)
                val curStart = cal.timeInMillis / 1000.0
                cal.add(Calendar.YEAR, 1)
                val curEnd = cal.timeInMillis / 1000.0
                cal.add(Calendar.YEAR, -2)
                val prevStart = cal.timeInMillis / 1000.0
                Pair(TimeWindow(curStart, curEnd), TimeWindow(prevStart, curStart))
            }
            is RideHistoryPeriod.Custom -> {
                val lo = min(period.startSec, period.endSec)
                val hi = max(period.startSec, period.endSec)
                val span = max(1.0, hi - lo)
                Pair(TimeWindow(lo, hi), TimeWindow(lo - span, lo))
            }
        }
    }

    private fun zeroOutTime(cal: Calendar) {
        cal.set(Calendar.HOUR_OF_DAY, 0)
        cal.set(Calendar.MINUTE, 0)
        cal.set(Calendar.SECOND, 0)
        cal.set(Calendar.MILLISECOND, 0)
    }

    private fun validEnergyRate(s: RideAnalyticsSummary): Double? {
        val avg = s.avgWhPerKm
        if (avg != null && avg.isFinite() && avg > 0.0) return avg
        if (s.distanceKm < 0.1) return null
        val net = max(0.0, s.consumedWh - s.regenWh)
        if (net > 0.01) return net / s.distanceKm
        if (s.consumedWh > 0.01) return s.consumedWh / s.distanceKm
        return null
    }

    private fun summarize(
        trips: List<RideAnalyticsTrip>,
        pricePerKwh: Double,
        efficiency: Double
    ): RidePeriodSummary {
        var totalDist = 0.0
        var totalDur = 0.0
        var totalCons = 0.0
        var totalRegen = 0.0
        var totalElev = 0.0
        var energyValidDist = 0.0
        var energyValidNetWh = 0.0
        var maxSpd: Double? = null

        for (t in trips) {
            val s = t.summary
            val dist = max(0.0, if (s.distanceKm.isFinite()) s.distanceKm else 0.0)
            val dur = max(0.0, if (s.durationSec.isFinite()) s.durationSec else 0.0)
            val cons = max(0.0, if (s.consumedWh.isFinite()) s.consumedWh else 0.0)
            val reg = max(0.0, if (s.regenWh.isFinite()) s.regenWh else 0.0)
            totalDist += dist
            totalDur += dur
            totalCons += cons
            totalRegen += reg
            val g = s.elevationGainMeters
            if (g != null && g.isFinite() && g > 0.0) totalElev += g
            if (s.maxSpeedKmh.isFinite() && s.maxSpeedKmh > 0.0) {
                maxSpd = max(maxSpd ?: 0.0, s.maxSpeedKmh)
            }
            // V3-04: accumulate signed net energy (cons - reg) across all energy-valid trips before dividing
            if (dist >= 0.1 && (cons > 0.01 || reg > 0.01)) {
                energyValidDist += dist
                energyValidNetWh += (cons - reg)
            }
        }
        val totalNet = totalCons - totalRegen
        val avgWhPerKm = if (energyValidDist >= 0.1 && energyValidNetWh > 0.01) {
            energyValidNetWh / energyValidDist
        } else {
            null
        }
        val avgSpd = if (totalDur > 0.0) totalDist / (totalDur / 3600.0) else null
        val eff = min(1.0, max(0.1, if (efficiency.isFinite()) efficiency else 0.88))
        val cost = if (energyValidDist > 0.0) {
            (max(0.0, energyValidNetWh) / 1000.0) / eff * max(0.0, pricePerKwh)
        } else {
            null
        }

        return RidePeriodSummary(
            tripCount = trips.size,
            totalDistanceKm = totalDist,
            totalDurationSec = totalDur,
            totalConsumedWh = totalCons,
            totalRegenWh = totalRegen,
            totalNetWh = totalNet,
            avgWhPerKm = avgWhPerKm,
            avgSpeedKmh = avgSpd,
            maxSpeedKmh = maxSpd,
            totalElevationGainMeters = totalElev,
            estimatedElectricityCostYuan = cost
        )
    }

    private fun compare(current: RidePeriodSummary, previous: RidePeriodSummary): RidePeriodComparison {
        fun ratio(cur: Double, prev: Double): Double? = if (prev > 1e-6) (cur - prev) / prev else null
        val whRatio = if (current.avgWhPerKm != null && previous.avgWhPerKm != null && previous.avgWhPerKm > 1e-6) {
            (current.avgWhPerKm - previous.avgWhPerKm) / previous.avgWhPerKm
        } else {
            null
        }
        return RidePeriodComparison(
            distanceDeltaRatio = ratio(current.totalDistanceKm, previous.totalDistanceKm),
            durationDeltaRatio = ratio(current.totalDurationSec, previous.totalDurationSec),
            tripCountDeltaRatio = ratio(current.tripCount.toDouble(), previous.tripCount.toDouble()),
            avgWhPerKmDeltaRatio = whRatio
        )
    }

    private fun buildCalendarBuckets(
        trips: List<RideAnalyticsTrip>,
        timeZone: TimeZone
    ): List<RideCalendarDayBucket> {
        val df = SimpleDateFormat("yyyy-MM-dd", Locale.US).apply { this.timeZone = timeZone }
        val grouped = LinkedHashMap<String, MutableList<RideAnalyticsTrip>>()
        for (t in trips) {
            val key = df.format(Date((t.summary.startedAt * 1000.0).toLong()))
            grouped.getOrPut(key) { mutableListOf() }.add(t)
        }
        val cal = Calendar.getInstance(timeZone)
        return grouped.mapNotNull { (key, list) ->
            val first = list.firstOrNull() ?: return@mapNotNull null
            cal.timeInMillis = (first.summary.startedAt * 1000.0).toLong()
            zeroOutTime(cal)
            val dayStart = cal.timeInMillis / 1000.0
            val sum = summarize(list, 0.0, 0.88)
            RideCalendarDayBucket(
                dayKey = key,
                dayStartTimestamp = dayStart,
                tripCount = list.size,
                distanceKm = sum.totalDistanceKm,
                durationSec = sum.totalDurationSec,
                avgWhPerKm = sum.avgWhPerKm
            )
        }.sortedBy { it.dayStartTimestamp }
    }

    private fun buildTrendBuckets(
        trips: List<RideAnalyticsTrip>,
        period: RideHistoryPeriod,
        timeZone: TimeZone
    ): List<RideTrendBucket> {
        val byMonth = (period == RideHistoryPeriod.Year || period == RideHistoryPeriod.All)
        val df = SimpleDateFormat(if (byMonth) "yyyy-MM" else "MM-dd", Locale.US).apply { this.timeZone = timeZone }
        val keyDf = SimpleDateFormat(if (byMonth) "yyyy-MM" else "yyyy-MM-dd", Locale.US).apply { this.timeZone = timeZone }
        val cal = Calendar.getInstance(timeZone)

        data class GroupAcc(val label: String, val ts: Double, val list: MutableList<RideAnalyticsTrip>)
        val grouped = LinkedHashMap<String, GroupAcc>()
        for (t in trips) {
            val date = Date((t.summary.startedAt * 1000.0).toLong())
            val k = keyDf.format(date)
            val existing = grouped[k]
            if (existing != null) {
                existing.list.add(t)
            } else {
                cal.timeInMillis = date.time
                zeroOutTime(cal)
                grouped[k] = GroupAcc(df.format(date), cal.timeInMillis / 1000.0, mutableListOf(t))
            }
        }
        return grouped.map { (k, v) ->
            val sum = summarize(v.list, 0.0, 0.88)
            RideTrendBucket(
                id = k,
                label = v.label,
                startTimestamp = v.ts,
                tripCount = v.list.size,
                distanceKm = sum.totalDistanceKm,
                durationSec = sum.totalDurationSec,
                avgWhPerKm = sum.avgWhPerKm
            )
        }.sortedBy { it.startTimestamp }
    }

    private fun buildPersonalRecords(trips: List<RideAnalyticsTrip>): List<RidePersonalRecord> {
        if (trips.isEmpty()) return emptyList()
        val records = mutableListOf<RidePersonalRecord>()

        trips.maxByOrNull { it.summary.distanceKm }?.takeIf { it.summary.distanceKm > 0.0 }?.let { longest ->
            records.add(
                RidePersonalRecord(
                    id = "longest_distance",
                    title = "最长单次里程",
                    valueText = String.format(Locale.US, "%.2f km", longest.summary.distanceKm),
                    numericValue = longest.summary.distanceKm,
                    unit = "km",
                    tripId = longest.id,
                    achievedAt = longest.summary.startedAt
                )
            )
        }
        trips.maxByOrNull { it.summary.maxSpeedKmh }?.takeIf { it.summary.maxSpeedKmh > 0.0 }?.let { fastest ->
            records.add(
                RidePersonalRecord(
                    id = "highest_speed",
                    title = "历史最高极速",
                    valueText = String.format(Locale.US, "%.1f km/h", fastest.summary.maxSpeedKmh),
                    numericValue = fastest.summary.maxSpeedKmh,
                    unit = "km/h",
                    tripId = fastest.id,
                    achievedAt = fastest.summary.startedAt
                )
            )
        }
        trips.maxByOrNull { it.summary.peakPowerWatts }?.takeIf { it.summary.peakPowerWatts > 0.0 }?.let { peakP ->
            records.add(
                RidePersonalRecord(
                    id = "highest_power",
                    title = "最高输出功率",
                    valueText = "${peakP.summary.peakPowerWatts.roundToInt()} W",
                    numericValue = peakP.summary.peakPowerWatts,
                    unit = "W",
                    tripId = peakP.id,
                    achievedAt = peakP.summary.startedAt
                )
            )
        }
        val energyQualified = trips.mapNotNull { t ->
            if (t.summary.distanceKm < 1.0) return@mapNotNull null
            val wh = validEnergyRate(t.summary) ?: return@mapNotNull null
            Pair(t, wh)
        }
        energyQualified.minByOrNull { it.second }?.let { (trip, wh) ->
            records.add(
                RidePersonalRecord(
                    id = "lowest_wh_per_km",
                    title = "最低百米/公里能耗 (≥1km)",
                    valueText = String.format(Locale.US, "%.1f Wh/km", wh),
                    numericValue = wh,
                    unit = "Wh/km",
                    tripId = trip.id,
                    achievedAt = trip.summary.startedAt
                )
            )
        }
        trips.maxByOrNull { it.summary.durationSec }?.takeIf { it.summary.durationSec > 0.0 }?.let { longestDur ->
            val mins = (longestDur.summary.durationSec / 60.0).roundToInt()
            records.add(
                RidePersonalRecord(
                    id = "longest_duration",
                    title = "最长骑行时长",
                    valueText = "$mins 分钟",
                    numericValue = longestDur.summary.durationSec,
                    unit = "s",
                    tripId = longestDur.id,
                    achievedAt = longestDur.summary.startedAt
                )
            )
        }
        trips.mapNotNull { t ->
            val g = t.summary.elevationGainMeters ?: return@mapNotNull null
            if (g > 0.0) Pair(t, g) else null
        }.maxByOrNull { it.second }?.let { (trip, gain) ->
            records.add(
                RidePersonalRecord(
                    id = "max_elevation_gain",
                    title = "最大单次爬升",
                    valueText = String.format(Locale.US, "+%.0f m", gain),
                    numericValue = gain,
                    unit = "m",
                    tripId = trip.id,
                    achievedAt = trip.summary.startedAt
                )
            )
        }
        return records
    }

    private fun resampleCoords(points: List<RideAnalyticsTrackPoint>, targetCount: Int): List<Pair<Double, Double>> {
        if (points.size <= targetCount) return points.map { Pair(it.latitude, it.longitude) }
        val n = points.size
        return (0 until targetCount).map { i ->
            val idx = min(n - 1, (i.toDouble() * (n - 1).toDouble() / (targetCount - 1).toDouble()).toInt())
            Pair(points[idx].latitude, points[idx].longitude)
        }
    }

    private fun matchPair(
        anchor: List<Pair<Double, Double>>,
        candidate: List<Pair<Double, Double>>,
        endpointTol: Double,
        corridorTol: Double,
        minOverlap: Double
    ): Pair<RideRouteDirection, Double>? {
        val aStart = anchor.firstOrNull() ?: return null
        val aEnd = anchor.lastOrNull() ?: return null
        val cStart = candidate.firstOrNull() ?: return null
        val cEnd = candidate.lastOrNull() ?: return null

        val fwdStart = RideAnalyticsGeoMath.haversineMeters(aStart.first, aStart.second, cStart.first, cStart.second)
        val fwdEnd = RideAnalyticsGeoMath.haversineMeters(aEnd.first, aEnd.second, cEnd.first, cEnd.second)
        val revStart = RideAnalyticsGeoMath.haversineMeters(aStart.first, aStart.second, cEnd.first, cEnd.second)
        val revEnd = RideAnalyticsGeoMath.haversineMeters(aEnd.first, aEnd.second, cStart.first, cStart.second)

        val dir = when {
            fwdStart <= endpointTol && fwdEnd <= endpointTol -> RideRouteDirection.FORWARD
            revStart <= endpointTol && revEnd <= endpointTol -> RideRouteDirection.REVERSE
            else -> return null
        }

        fun coverage(src: List<Pair<Double, Double>>, dst: List<Pair<Double, Double>>): Double {
            if (src.isEmpty()) return 0.0
            var hits = 0
            for (p in src) {
                if (dst.any { RideAnalyticsGeoMath.haversineMeters(p.first, p.second, it.first, it.second) <= corridorTol }) {
                    hits += 1
                }
            }
            return hits.toDouble() / src.size.toDouble()
        }

        val overlap = min(coverage(anchor, candidate), coverage(candidate, anchor))
        return if (overlap >= minOverlap) Pair(dir, overlap) else null
    }

    private fun buildCluster(
        id: String,
        name: String,
        isManual: Boolean,
        anchor: RideAnalyticsTrip,
        anchorCoords: List<Pair<Double, Double>>,
        entries: List<RideRouteComparisonEntry>
    ): RideCommonRouteCluster {
        val sortedDists = entries.map { it.distanceKm }.sorted()
        val median = sortedDists[sortedDists.size / 2]
        return RideCommonRouteCluster(
            id = id,
            name = name,
            isManual = isManual,
            representativeTripId = anchor.id,
            startLatitude = anchorCoords.firstOrNull()?.first ?: 0.0,
            startLongitude = anchorCoords.firstOrNull()?.second ?: 0.0,
            endLatitude = anchorCoords.lastOrNull()?.first ?: 0.0,
            endLongitude = anchorCoords.lastOrNull()?.second ?: 0.0,
            medianDistanceKm = median,
            entries = entries.sortedByDescending { it.startedAt }
        )
    }
}
