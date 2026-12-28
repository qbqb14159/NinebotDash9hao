// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.core.custom

import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.time.temporal.ChronoUnit
import java.time.temporal.WeekFields
import java.util.Locale
import java.util.TimeZone
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

// MARK: - Periodic Report Key & Calendar Utilities (ISO-8601 Monday-First Cross-Platform Parity)

enum class RideReportPeriodKind(val rawValue: String, val displayName: String) {
    WEEK("week", "周报"),
    MONTH("month", "月报"),
    YEAR("year", "年报");

    val id: String get() = rawValue
}

data class RideReportDateInterval(
    val startTimestamp: Double,
    val endTimestamp: Double
) {
    val durationSec: Double get() = max(0.0, endTimestamp - startTimestamp)
}

data class RideReportPeriodKey(
    val kind: RideReportPeriodKind,
    /** Calendar year (for MONTH/YEAR) or ISO week-numbering year (for WEEK). */
    val year: Int,
    /** 1..12 for MONTH, ISO week 1..53 for WEEK, 1 for YEAR. */
    val ordinal: Int
) : Comparable<RideReportPeriodKey> {

    val id: String
        get() = when (kind) {
            RideReportPeriodKind.WEEK -> String.format(Locale.US, "%04d-W%02d", year, ordinal)
            RideReportPeriodKind.MONTH -> String.format(Locale.US, "%04d-%02d", year, ordinal)
            RideReportPeriodKind.YEAR -> String.format(Locale.US, "%04d", year)
        }

    val title: String
        get() = when (kind) {
            RideReportPeriodKind.WEEK -> "$year 年第 $ordinal 周"
            RideReportPeriodKind.MONTH -> "$year 年 $ordinal 月"
            RideReportPeriodKind.YEAR -> "$year 年报"
        }

    override fun compareTo(other: RideReportPeriodKey): Int {
        if (year != other.year) return year.compareTo(other.year)
        return ordinal.compareTo(other.ordinal)
    }

    fun dateInterval(timeZone: TimeZone = TimeZone.getDefault()): RideReportDateInterval? {
        val zoneId = timeZone.toZoneId()
        return try {
            val (startDate, endDate) = when (kind) {
                RideReportPeriodKind.WEEK -> {
                    if (ordinal !in 1..53) return null
                    // Jan 4 is always in ISO week 1 of `year` (Monday-first, min 4 days in first week).
                    val isoWeek1Monday = LocalDate.of(year, 1, 4).with(WeekFields.ISO.dayOfWeek(), 1L)
                    val start = isoWeek1Monday.plusWeeks((ordinal - 1).toLong())
                    if (start.get(WeekFields.ISO.weekBasedYear()) != year ||
                        start.get(WeekFields.ISO.weekOfWeekBasedYear()) != ordinal
                    ) {
                        return null
                    }
                    Pair(start, start.plusDays(7))
                }
                RideReportPeriodKind.MONTH -> {
                    if (ordinal !in 1..12) return null
                    val start = LocalDate.of(year, ordinal, 1)
                    Pair(start, start.plusMonths(1))
                }
                RideReportPeriodKind.YEAR -> {
                    val start = LocalDate.of(year, 1, 1)
                    Pair(start, start.plusYears(1))
                }
            }
            val startSec = startDate.atStartOfDay(zoneId).toEpochSecond().toDouble()
            val endSec = endDate.atStartOfDay(zoneId).toEpochSecond().toDouble()
            RideReportDateInterval(startSec, endSec)
        } catch (_: Throwable) {
            null
        }
    }

    fun previousKey(timeZone: TimeZone = TimeZone.getDefault()): RideReportPeriodKey? {
        val interval = dateInterval(timeZone) ?: return null
        val zoneId = timeZone.toZoneId()
        val startDate = Instant.ofEpochSecond(interval.startTimestamp.toLong()).atZone(zoneId).toLocalDate()
        val prevDate = when (kind) {
            RideReportPeriodKind.WEEK -> startDate.minusDays(7)
            RideReportPeriodKind.MONTH -> startDate.minusMonths(1)
            RideReportPeriodKind.YEAR -> startDate.minusYears(1)
        }
        return from(prevDate.atStartOfDay(zoneId).toEpochSecond().toDouble(), kind, timeZone)
    }

    fun nextKey(timeZone: TimeZone = TimeZone.getDefault()): RideReportPeriodKey? {
        val interval = dateInterval(timeZone) ?: return null
        val zoneId = timeZone.toZoneId()
        val startDate = Instant.ofEpochSecond(interval.startTimestamp.toLong()).atZone(zoneId).toLocalDate()
        val nextDate = when (kind) {
            RideReportPeriodKind.WEEK -> startDate.plusDays(7)
            RideReportPeriodKind.MONTH -> startDate.plusMonths(1)
            RideReportPeriodKind.YEAR -> startDate.plusYears(1)
        }
        return from(nextDate.atStartOfDay(zoneId).toEpochSecond().toDouble(), kind, timeZone)
    }

    fun dateRangeText(timeZone: TimeZone = TimeZone.getDefault()): String {
        val interval = dateInterval(timeZone) ?: return id
        val zoneId = timeZone.toZoneId()
        val startZdt = Instant.ofEpochSecond(interval.startTimestamp.toLong()).atZone(zoneId)
        val inclusiveEndZdt = Instant.ofEpochSecond(interval.endTimestamp.toLong() - 1L).atZone(zoneId)
        val pattern = if (kind == RideReportPeriodKind.YEAR) "yyyy/MM/dd" else "MM/dd"
        val fmt = DateTimeFormatter.ofPattern(pattern, Locale.US)
        return "${fmt.format(startZdt)}–${fmt.format(inclusiveEndZdt)}"
    }

    companion object {
        fun from(
            timestampSec: Double,
            kind: RideReportPeriodKind,
            timeZone: TimeZone = TimeZone.getDefault()
        ): RideReportPeriodKey {
            val zoneId = timeZone.toZoneId()
            val zdt = Instant.ofEpochMilli((timestampSec * 1000.0).toLong()).atZone(zoneId)
            return when (kind) {
                RideReportPeriodKind.WEEK -> RideReportPeriodKey(
                    kind = RideReportPeriodKind.WEEK,
                    year = zdt.get(WeekFields.ISO.weekBasedYear()),
                    ordinal = zdt.get(WeekFields.ISO.weekOfWeekBasedYear())
                )
                RideReportPeriodKind.MONTH -> RideReportPeriodKey(
                    kind = RideReportPeriodKind.MONTH,
                    year = zdt.year,
                    ordinal = zdt.monthValue
                )
                RideReportPeriodKind.YEAR -> RideReportPeriodKey(
                    kind = RideReportPeriodKind.YEAR,
                    year = zdt.year,
                    ordinal = 1
                )
            }
        }
    }
}

// MARK: - Periodic Report Output Models

data class RidePeriodicReportIndexItem(
    val periodKey: RideReportPeriodKey,
    val dateRangeText: String,
    val tripCount: Int,
    val activeDays: Int,
    val totalDistanceKm: Double,
    val isCurrentPeriod: Boolean
) {
    val id: String get() = periodKey.id
}

enum class RideTimeOfDaySlot(val rawValue: String, val displayName: String) {
    MORNING_COMMUTE("morning", "早间 (06–10点)"),
    DAYTIME("daytime", "日间 (10–16点)"),
    EVENING_COMMUTE("evening", "晚间 (16–21点)"),
    NIGHT("night", "夜间 (21–06点)");

    val id: String get() = rawValue

    companion object {
        fun from(hour: Int): RideTimeOfDaySlot = when (hour) {
            in 6 until 10 -> MORNING_COMMUTE
            in 10 until 16 -> DAYTIME
            in 16 until 21 -> EVENING_COMMUTE
            else -> NIGHT
        }
    }
}

data class RideTimeOfDayBucket(
    val slot: RideTimeOfDaySlot,
    val tripCount: Int,
    val distanceKm: Double,
    val ratio: Double
) {
    val id: String get() = slot.rawValue
}

data class RidePeriodicEnergyCostSummary(
    val totalConsumedWh: Double,
    val totalRegenWh: Double,
    val totalNetWh: Double,
    val avgWhPerKm: Double?,
    val regenRatioPercent: Double?,
    val regenEquivalentKm: Double?,
    val batterySideCostYuan: Double?,
    val gridSideCostYuan: Double?,
    val electricityPricePerKwh: Double,
    val chargingEfficiency: Double
)

data class RidePeriodicComparison(
    val distanceDeltaRatio: Double?,
    val activeDaysDeltaRatio: Double?,
    val durationDeltaRatio: Double?,
    val tripCountDeltaRatio: Double?,
    val avgWhPerKmDeltaRatio: Double?,
    val regenWhDeltaRatio: Double?,
    val gridCostDeltaRatio: Double?
)

data class RideBatteryUsageEntry(
    val id: String,
    val label: String,
    val deviceUUID: String?,
    val isUnbound: Boolean,
    val tripCount: Int,
    val distanceKm: Double,
    val distanceShareRatio: Double,
    val dischargedWh: Double,
    val maxCellDeltaMv: Int?,
    val maxCellTempC: Double?,
    val maxMosTempC: Double?
)

data class RidePeriodicBatteryUsageSummary(
    val batteries: List<RideBatteryUsageEntry>,
    val maxCellDeltaMv: Int?,
    val maxCellTempC: Double?,
    val maxMosTempC: Double?,
    val weakCellAlertCount: Int,
    val cellDeltaSpikeCount: Int,
    val highTempAlertCount: Int,
    val equivalentFullCycles: Double?,
    val cycleNote: String
)

data class RidePeriodicPersonalRecord(
    val id: String,
    val title: String,
    val valueText: String,
    val numericValue: Double,
    val unit: String,
    val tripId: String?,
    val achievedAt: Double,
    val isAllTimePR: Boolean
)

data class RideFootprintCoord(
    val latitude: Double,
    val longitude: Double
)

data class RidePeriodicFootprintTrack(
    val tripId: String,
    /** REPORT-07: Disconnected visible polyline segments after privacy masking (never reconnected across masked regions). */
    val segments: List<List<RideFootprintCoord>>
) {
    val id: String get() = tripId

    val points: List<RideFootprintCoord>
        get() = segments.flatten()

    companion object {
        fun ofSegments(tripId: String, segments: List<List<RideFootprintCoord>>): RidePeriodicFootprintTrack =
            RidePeriodicFootprintTrack(tripId, segments.filter { it.size >= 2 })

        fun ofPoints(tripId: String, points: List<RideFootprintCoord>): RidePeriodicFootprintTrack =
            RidePeriodicFootprintTrack(tripId, if (points.size >= 2) listOf(points) else emptyList())
    }
}

data class RidePeriodicFootprintSummary(
    val tracks: List<RidePeriodicFootprintTrack>,
    val includedTripCount: Int,
    val privacyMaskedHiddenCount: Int,
    val minLatitude: Double?,
    val maxLatitude: Double?,
    val minLongitude: Double?,
    val maxLongitude: Double?
) {
    val totalPointCount: Int
        get() = tracks.sumOf { track -> track.segments.sumOf { it.size } }
}

data class RidePeriodicReport(
    val periodKey: RideReportPeriodKey,
    val dateRangeText: String,
    val startTimestamp: Double,
    val endTimestamp: Double,
    val totalDaysInPeriod: Int,
    val elapsedDaysInPeriod: Int,
    val isInProgress: Boolean,

    val summary: RidePeriodSummary,
    val previousSummary: RidePeriodSummary?,
    val activeRidingDays: Int,
    val previousActiveRidingDays: Int?,
    val longestStreakDays: Int,
    val timeOfDayBuckets: List<RideTimeOfDayBucket>,

    val energyAndCost: RidePeriodicEnergyCostSummary,
    val comparison: RidePeriodicComparison?,
    val calendarDays: List<RideCalendarDayBucket>,
    val trends: List<RideTrendBucket>,
    val batteryUsage: RidePeriodicBatteryUsageSummary,
    val personalRecords: List<RidePeriodicPersonalRecord>,
    val footprint: RidePeriodicFootprintSummary,
    val matchedTripIds: List<String>
)

// MARK: - Periodic Report Engine (1:1 with RidePeriodicReportEngine.swift)

object RidePeriodicReportEngine {
    const val MIN_DISTANCE_FOR_BEST_EFFICIENCY_PR_KM: Double = 3.0
    const val MAX_FOOTPRINT_TRACKS: Int = 40
    const val MAX_POINTS_PER_FOOTPRINT_TRACK: Int = 60

    /**
     * Enumerates all historical periods containing at least one matching trip (plus current period), newest first.
     * Strictly inspects lightweight `summary` metadata only (never touches `trackPoints`).
     */
    fun availablePeriods(
        trips: List<RideAnalyticsTrip>,
        kind: RideReportPeriodKind,
        filter: RideHistoryFilter = RideHistoryFilter.NONE,
        metadataByTripId: Map<String, RideTripSidecarMetadata> = emptyMap(),
        referenceTimestampSec: Double = System.currentTimeMillis() / 1000.0,
        timeZone: TimeZone = TimeZone.getDefault()
    ): List<RidePeriodicReportIndexItem> {
        val zoneId = timeZone.toZoneId()
        val filtered = deduplicateAndFilter(trips, filter, metadataByTripId)
        val currentKey = RideReportPeriodKey.from(referenceTimestampSec, kind, timeZone)
        val dayFmt = DateTimeFormatter.ofPattern("yyyy-MM-dd", Locale.US)

        data class Acc(var tripCount: Int = 0, val days: HashSet<String> = HashSet(), var distKm: Double = 0.0)
        val grouped = HashMap<RideReportPeriodKey, Acc>()

        for (t in filtered) {
            val ts = t.summary.startedAt
            val key = RideReportPeriodKey.from(ts, kind, timeZone)
            val dayStr = dayFmt.format(Instant.ofEpochMilli((ts * 1000.0).toLong()).atZone(zoneId))
            val dist = if (t.summary.distanceKm.isFinite() && t.summary.distanceKm > 0.0) t.summary.distanceKm else 0.0
            val acc = grouped.getOrPut(key) { Acc() }
            acc.tripCount += 1
            acc.days.add(dayStr)
            acc.distKm += dist
        }

        if (!grouped.containsKey(currentKey)) {
            grouped[currentKey] = Acc()
        }

        return grouped.keys.sortedDescending().map { key ->
            val stats = grouped[key] ?: Acc()
            RidePeriodicReportIndexItem(
                periodKey = key,
                dateRangeText = key.dateRangeText(timeZone),
                tripCount = stats.tripCount,
                activeDays = stats.days.count(),
                totalDistanceKm = stats.distKm,
                isCurrentPeriod = key == currentKey
            )
        }
    }

    /**
     * Generates a full local periodic report (week / month / year) reusing `RideHistoryAnalyzer` and `RideProAnalyzer`.
     */
    fun generateReport(
        trips: List<RideAnalyticsTrip>,
        periodKey: RideReportPeriodKey,
        filter: RideHistoryFilter = RideHistoryFilter.NONE,
        metadataByTripId: Map<String, RideTripSidecarMetadata> = emptyMap(),
        electricityPricePerKwh: Double = RideAnalyticsThresholds.DEFAULT.defaultElectricityPricePerKwh,
        chargingEfficiency: Double = RideAnalyticsThresholds.DEFAULT.defaultChargingEfficiency,
        enableElectricityCost: Boolean = true,
        includeFootprint: Boolean = true,
        maskFootprintStartEnd: Boolean = true,
        privacyPolicy: PrivacyMaskingPolicy? = null,
        referenceTimestampSec: Double = System.currentTimeMillis() / 1000.0,
        timeZone: TimeZone = TimeZone.getDefault()
    ): RidePeriodicReport {
        val zoneId = timeZone.toZoneId()
        val interval = periodKey.dateInterval(timeZone)
            ?: RideReportDateInterval(referenceTimestampSec, referenceTimestampSec + 86400.0)
        val startTs = interval.startTimestamp
        val endTs = interval.endTimestamp

        val filteredAll = deduplicateAndFilter(trips, filter, metadataByTripId)
        val curTrips = filteredAll.filter { it.summary.startedAt >= startTs && it.summary.startedAt < endTs }

        val prevInterval = periodKey.previousKey(timeZone)?.dateInterval(timeZone)
        val prevTrips: List<RideAnalyticsTrip>? = prevInterval?.let { pInt ->
            filteredAll.filter {
                it.summary.startedAt >= pInt.startTimestamp && it.summary.startedAt < pInt.endTimestamp
            }
        }

        val refMs = (referenceTimestampSec * 1000.0).toLong()
        val historyReport = RideHistoryAnalyzer.analyze(
            trips = curTrips,
            period = RideHistoryPeriod.Custom(startTs, endTs),
            referenceDateMs = refMs,
            timeZone = timeZone,
            filter = RideHistoryFilter.NONE,
            metadataByTripId = metadataByTripId,
            electricityPricePerKwh = if (enableElectricityCost) electricityPricePerKwh else 0.0,
            chargingEfficiency = chargingEfficiency
        )

        val prevHistoryReport: RideHistoryStatsReport? = prevTrips?.let { pt ->
            val pStart = prevInterval?.startTimestamp ?: (startTs - (endTs - startTs))
            val pEnd = prevInterval?.endTimestamp ?: startTs
            RideHistoryAnalyzer.analyze(
                trips = pt,
                period = RideHistoryPeriod.Custom(pStart, pEnd),
                referenceDateMs = refMs,
                timeZone = timeZone,
                filter = RideHistoryFilter.NONE,
                metadataByTripId = metadataByTripId,
                electricityPricePerKwh = if (enableElectricityCost) electricityPricePerKwh else 0.0,
                chargingEfficiency = chargingEfficiency
            )
        }

        val curSummary = historyReport.current
        val prevSummary = prevHistoryReport?.current

        val startLocalDate = Instant.ofEpochSecond(startTs.toLong()).atZone(zoneId).toLocalDate()
        val endLocalDate = Instant.ofEpochSecond(endTs.toLong()).atZone(zoneId).toLocalDate()
        val totalDays = max(1, ChronoUnit.DAYS.between(startLocalDate, endLocalDate).toInt())
        val isInProgress = referenceTimestampSec >= startTs && referenceTimestampSec < endTs
        val elapsedDays = when {
            referenceTimestampSec < startTs -> 0
            referenceTimestampSec >= endTs -> totalDays
            else -> {
                val refLocalDate = Instant.ofEpochMilli((referenceTimestampSec * 1000.0).toLong())
                    .atZone(zoneId).toLocalDate()
                val diff = ChronoUnit.DAYS.between(startLocalDate, refLocalDate).toInt()
                min(totalDays, max(1, diff + 1))
            }
        }

        val activeDays = historyReport.calendarDays.size
        val prevActiveDays = prevHistoryReport?.calendarDays?.size
        val longestStreak = computeLongestStreak(historyReport.calendarDays, zoneId)
        val timeBuckets = computeTimeOfDayBuckets(curTrips, zoneId)

        val energyCost = buildEnergyCostSummary(
            trips = curTrips,
            summary = curSummary,
            pricePerKwh = electricityPricePerKwh,
            chargingEfficiency = chargingEfficiency,
            enabled = enableElectricityCost
        )
        val prevEnergyCost = if (prevTrips != null && prevSummary != null) {
            buildEnergyCostSummary(
                trips = prevTrips,
                summary = prevSummary,
                pricePerKwh = electricityPricePerKwh,
                chargingEfficiency = chargingEfficiency,
                enabled = enableElectricityCost
            )
        } else {
            null
        }

        val comparison = prevSummary?.let { prev ->
            RidePeriodicComparison(
                distanceDeltaRatio = deltaRatio(curSummary.totalDistanceKm, prev.totalDistanceKm),
                activeDaysDeltaRatio = prevActiveDays?.let { deltaRatio(activeDays.toDouble(), it.toDouble()) },
                durationDeltaRatio = deltaRatio(curSummary.totalDurationSec, prev.totalDurationSec),
                tripCountDeltaRatio = deltaRatio(curSummary.tripCount.toDouble(), prev.tripCount.toDouble()),
                avgWhPerKmDeltaRatio = if (curSummary.avgWhPerKm != null && prev.avgWhPerKm != null) {
                    deltaRatio(curSummary.avgWhPerKm, prev.avgWhPerKm)
                } else {
                    null
                },
                regenWhDeltaRatio = deltaRatio(curSummary.totalRegenWh, prev.totalRegenWh),
                gridCostDeltaRatio = if (energyCost.gridSideCostYuan != null && prevEnergyCost?.gridSideCostYuan != null) {
                    deltaRatio(energyCost.gridSideCostYuan, prevEnergyCost.gridSideCostYuan)
                } else {
                    null
                }
            )
        }

        val trends = buildCompleteTrendBuckets(curTrips, periodKey, interval, zoneId)
        val batteryUsage = buildBatteryUsage(curTrips, metadataByTripId, filter.normalizedBatteryProfileId)
        val personalRecords = buildPersonalRecords(curTrips, filteredAll, historyReport.calendarDays, zoneId)

        val footprint = if (includeFootprint) {
            buildFootprint(curTrips, maskFootprintStartEnd, privacyPolicy)
        } else {
            RidePeriodicFootprintSummary(
                tracks = emptyList(),
                includedTripCount = 0,
                privacyMaskedHiddenCount = 0,
                minLatitude = null,
                maxLatitude = null,
                minLongitude = null,
                maxLongitude = null
            )
        }

        return RidePeriodicReport(
            periodKey = periodKey,
            dateRangeText = periodKey.dateRangeText(timeZone),
            startTimestamp = startTs,
            endTimestamp = endTs,
            totalDaysInPeriod = totalDays,
            elapsedDaysInPeriod = elapsedDays,
            isInProgress = isInProgress,
            summary = curSummary,
            previousSummary = prevSummary,
            activeRidingDays = activeDays,
            previousActiveRidingDays = prevActiveDays,
            longestStreakDays = longestStreak,
            timeOfDayBuckets = timeBuckets,
            energyAndCost = energyCost,
            comparison = comparison,
            calendarDays = historyReport.calendarDays,
            trends = trends,
            batteryUsage = batteryUsage,
            personalRecords = personalRecords,
            footprint = footprint,
            matchedTripIds = curTrips.map { it.id }
        )
    }

    // MARK: - Helpers

    private fun deduplicateAndFilter(
        trips: List<RideAnalyticsTrip>,
        filter: RideHistoryFilter,
        metadataByTripId: Map<String, RideTripSidecarMetadata>
    ): List<RideAnalyticsTrip> {
        val dedup = LinkedHashMap<String, RideAnalyticsTrip>()
        for (t in trips) {
            val existing = dedup[t.id]
            if (existing != null) {
                val existingTs = existing.summary.updatedAt ?: existing.summary.endedAt
                val incomingTs = t.summary.updatedAt ?: t.summary.endedAt
                if (incomingTs >= existingTs) dedup[t.id] = t
            } else {
                dedup[t.id] = t
            }
        }
        val strictTag = filter.normalizedTag
        val strictVehicle = filter.normalizedVehicleName
        val tagOrVehicle = filter.normalizedVehicleOrTag
        val batFilter = filter.normalizedBatteryProfileId

        return dedup.values.filter { trip ->
            val meta = metadataByTripId[trip.id]
            if (strictTag != null) {
                val tags = meta?.tags ?: emptyList()
                if (strictTag !in tags) return@filter false
            }
            if (strictVehicle != null) {
                if ((meta?.vehicleSnapshotName ?: "") != strictVehicle) return@filter false
            }
            if (tagOrVehicle != null) {
                val tags = meta?.tags ?: emptyList()
                val veh = meta?.vehicleSnapshotName ?: ""
                if (tagOrVehicle !in tags && veh != tagOrVehicle) return@filter false
            }
            if (batFilter != null) {
                val normLabel = RideBatterySnapshotResolver.normalizedLabel(meta?.batterySnapshotLabel)
                val normUUID = RideBatterySnapshotResolver.normalizedUUID(meta?.batteryDeviceUUID)
                if (normLabel != batFilter && normUUID != batFilter.uppercase(Locale.US)) return@filter false
            }
            true
        }.sortedByDescending { it.summary.startedAt }
    }

    private fun deltaRatio(cur: Double, prev: Double): Double? {
        if (!cur.isFinite() || !prev.isFinite() || prev <= 1e-6) return null
        return (cur - prev) / prev
    }

    private fun computeLongestStreak(calendarDays: List<RideCalendarDayBucket>, zoneId: ZoneId): Int {
        if (calendarDays.isEmpty()) return 0
        val sortedDates = calendarDays
            .map { Instant.ofEpochMilli((it.dayStartTimestamp * 1000.0).toLong()).atZone(zoneId).toLocalDate() }
            .distinct()
            .sorted()
        var best = 1
        var current = 1
        for (i in 1 until sortedDates.size) {
            val diff = ChronoUnit.DAYS.between(sortedDates[i - 1], sortedDates[i])
            if (diff == 1L) {
                current += 1
                best = max(best, current)
            } else if (diff > 1L) {
                current = 1
            }
        }
        return best
    }

    private fun computeTimeOfDayBuckets(trips: List<RideAnalyticsTrip>, zoneId: ZoneId): List<RideTimeOfDayBucket> {
        val counts = HashMap<RideTimeOfDaySlot, Int>()
        val dists = HashMap<RideTimeOfDaySlot, Double>()
        for (t in trips) {
            val hour = Instant.ofEpochMilli((t.summary.startedAt * 1000.0).toLong()).atZone(zoneId).hour
            val slot = RideTimeOfDaySlot.from(hour)
            counts[slot] = (counts[slot] ?: 0) + 1
            val dist = if (t.summary.distanceKm.isFinite() && t.summary.distanceKm > 0.0) t.summary.distanceKm else 0.0
            dists[slot] = (dists[slot] ?: 0.0) + dist
        }
        val total = max(1, trips.size)
        return RideTimeOfDaySlot.entries.map { slot ->
            val c = counts[slot] ?: 0
            RideTimeOfDayBucket(
                slot = slot,
                tripCount = c,
                distanceKm = dists[slot] ?: 0.0,
                ratio = if (trips.isEmpty()) 0.0 else c.toDouble() / total.toDouble()
            )
        }
    }

    private fun buildEnergyCostSummary(
        trips: List<RideAnalyticsTrip>,
        summary: RidePeriodSummary,
        pricePerKwh: Double,
        chargingEfficiency: Double,
        enabled: Boolean
    ): RidePeriodicEnergyCostSummary {
        val eff = min(1.0, max(0.1, if (chargingEfficiency.isFinite()) chargingEfficiency else 0.88))
        val price = max(0.0, if (pricePerKwh.isFinite()) pricePerKwh else 1.60)

        val regenRatio = if (summary.totalConsumedWh > 0.01) {
            (summary.totalRegenWh / summary.totalConsumedWh) * 100.0
        } else {
            null
        }
        val regenEqKm = if (summary.avgWhPerKm != null && summary.avgWhPerKm > 1.0 && summary.totalRegenWh > 0.01) {
            summary.totalRegenWh / summary.avgWhPerKm
        } else {
            null
        }

        var energyValidDist = 0.0
        var energyValidNetWh = 0.0
        for (t in trips) {
            val s = t.summary
            val dist = max(0.0, if (s.distanceKm.isFinite()) s.distanceKm else 0.0)
            val cons = max(0.0, if (s.consumedWh.isFinite()) s.consumedWh else 0.0)
            val reg = max(0.0, if (s.regenWh.isFinite()) s.regenWh else 0.0)
            if (dist >= 0.1 && (cons > 0.01 || reg > 0.01)) {
                energyValidDist += dist
                energyValidNetWh += (cons - reg)
            }
        }

        val batteryCost: Double?
        val gridCost: Double?
        if (enabled && energyValidDist > 0.0) {
            val netKwh = max(0.0, energyValidNetWh) / 1000.0
            batteryCost = netKwh * price
            gridCost = (netKwh / eff) * price
        } else {
            batteryCost = null
            gridCost = null
        }

        return RidePeriodicEnergyCostSummary(
            totalConsumedWh = summary.totalConsumedWh,
            totalRegenWh = summary.totalRegenWh,
            totalNetWh = summary.totalNetWh,
            avgWhPerKm = summary.avgWhPerKm,
            regenRatioPercent = regenRatio,
            regenEquivalentKm = regenEqKm,
            batterySideCostYuan = batteryCost,
            gridSideCostYuan = gridCost,
            electricityPricePerKwh = price,
            chargingEfficiency = eff
        )
    }

    private fun buildCompleteTrendBuckets(
        trips: List<RideAnalyticsTrip>,
        periodKey: RideReportPeriodKey,
        interval: RideReportDateInterval,
        zoneId: ZoneId
    ): List<RideTrendBucket> {
        fun summarizeBucket(list: List<RideAnalyticsTrip>): Triple<Double, Double, Double?> {
            var dist = 0.0
            var dur = 0.0
            var validDist = 0.0
            var validNet = 0.0
            for (t in list) {
                val s = t.summary
                val d = if (s.distanceKm.isFinite() && s.distanceKm > 0.0) s.distanceKm else 0.0
                val du = if (s.durationSec.isFinite() && s.durationSec > 0.0) s.durationSec else 0.0
                val cons = if (s.consumedWh.isFinite() && s.consumedWh > 0.0) s.consumedWh else 0.0
                val reg = if (s.regenWh.isFinite() && s.regenWh > 0.0) s.regenWh else 0.0
                dist += d
                dur += du
                if (d >= 0.1 && (cons > 0.01 || reg > 0.01)) {
                    validDist += d
                    validNet += (cons - reg)
                }
            }
            val wh = if (validDist >= 0.1 && validNet > 0.01) validNet / validDist else null
            return Triple(dist, dur, wh)
        }

        val startDate = Instant.ofEpochSecond(interval.startTimestamp.toLong()).atZone(zoneId).toLocalDate()
        val endDate = Instant.ofEpochSecond(interval.endTimestamp.toLong()).atZone(zoneId).toLocalDate()

        return when (periodKey.kind) {
            RideReportPeriodKind.WEEK -> {
                val weekdayLabels = listOf("周一", "周二", "周三", "周四", "周五", "周六", "周日")
                (0 until 7).map { dayOffset ->
                    val dStart = startDate.plusDays(dayOffset.toLong())
                    val lo = dStart.atStartOfDay(zoneId).toEpochSecond().toDouble()
                    val hi = dStart.plusDays(1).atStartOfDay(zoneId).toEpochSecond().toDouble()
                    val dayTrips = trips.filter { it.summary.startedAt >= lo && it.summary.startedAt < hi }
                    val (dist, dur, wh) = summarizeBucket(dayTrips)
                    RideTrendBucket(
                        id = "${periodKey.id}-D${dayOffset + 1}",
                        label = weekdayLabels[dayOffset],
                        startTimestamp = lo,
                        tripCount = dayTrips.size,
                        distanceKm = dist,
                        durationSec = dur,
                        avgWhPerKm = wh
                    )
                }
            }
            RideReportPeriodKind.MONTH -> {
                val totalDays = max(1, ChronoUnit.DAYS.between(startDate, endDate).toInt())
                (0 until totalDays).map { dayOffset ->
                    val dStart = startDate.plusDays(dayOffset.toLong())
                    val lo = dStart.atStartOfDay(zoneId).toEpochSecond().toDouble()
                    val hi = dStart.plusDays(1).atStartOfDay(zoneId).toEpochSecond().toDouble()
                    val dayTrips = trips.filter { it.summary.startedAt >= lo && it.summary.startedAt < hi }
                    val (dist, dur, wh) = summarizeBucket(dayTrips)
                    RideTrendBucket(
                        id = "${periodKey.id}-${String.format(Locale.US, "%02d", dayOffset + 1)}",
                        label = "${dayOffset + 1}日",
                        startTimestamp = lo,
                        tripCount = dayTrips.size,
                        distanceKm = dist,
                        durationSec = dur,
                        avgWhPerKm = wh
                    )
                }
            }
            RideReportPeriodKind.YEAR -> {
                (1..12).map { m ->
                    val mStart = LocalDate.of(periodKey.year, m, 1)
                    val lo = mStart.atStartOfDay(zoneId).toEpochSecond().toDouble()
                    val hi = mStart.plusMonths(1).atStartOfDay(zoneId).toEpochSecond().toDouble()
                    val monthTrips = trips.filter { it.summary.startedAt >= lo && it.summary.startedAt < hi }
                    val (dist, dur, wh) = summarizeBucket(monthTrips)
                    RideTrendBucket(
                        id = String.format(Locale.US, "%04d-%02d", periodKey.year, m),
                        label = "${m}月",
                        startTimestamp = lo,
                        tripCount = monthTrips.size,
                        distanceKm = dist,
                        durationSec = dur,
                        avgWhPerKm = wh
                    )
                }
            }
        }
    }

    private fun buildBatteryUsage(
        trips: List<RideAnalyticsTrip>,
        metadataByTripId: Map<String, RideTripSidecarMetadata>,
        selectedBatteryLabel: String?
    ): RidePeriodicBatteryUsageSummary {
        val longTerm = RideProAnalyzer.analyzeBatteryLongTermHealth(
            trips = trips,
            metadataByTripId = metadataByTripId,
            selectedBatteryLabel = selectedBatteryLabel
        )

        data class GroupAcc(
            val id: String,
            val label: String,
            val uuid: String?,
            val isUnbound: Boolean,
            var tripCount: Int = 0,
            var distanceKm: Double = 0.0,
            var dischargedWh: Double = 0.0,
            var maxDelta: Int? = null,
            var maxCellTemp: Double? = null,
            var maxMosTemp: Double? = null
        )

        val groups = LinkedHashMap<String, GroupAcc>()
        var overallMaxDelta: Int? = null
        var overallMaxCellTemp: Double? = null
        var overallMaxMosTemp: Double? = null
        var totalDistance = 0.0

        for (trip in trips) {
            val s = trip.summary
            val meta = metadataByTripId[trip.id]
            val dist = if (s.distanceKm.isFinite() && s.distanceKm > 0.0) s.distanceKm else 0.0
            val discharged = if (s.consumedWh.isFinite() && s.consumedWh > 0.0) s.consumedWh else 0.0
            totalDistance += dist

            s.maxCellDeltaMv?.let { d -> overallMaxDelta = max(overallMaxDelta ?: d, d) }
            s.maxCellTempC?.takeIf { it.isFinite() }?.let { ct -> overallMaxCellTemp = max(overallMaxCellTemp ?: ct, ct) }
            s.maxMosTempC?.takeIf { it.isFinite() }?.let { mt -> overallMaxMosTemp = max(overallMaxMosTemp ?: mt, mt) }

            val normUUID = RideBatterySnapshotResolver.normalizedUUID(meta?.batteryDeviceUUID)
            val normLabel = RideBatterySnapshotResolver.normalizedLabel(meta?.batterySnapshotLabel)
            val key: String
            val displayLabel: String
            val isUnbound: Boolean
            when {
                normUUID != null -> {
                    key = "uuid:$normUUID"
                    displayLabel = normLabel ?: "电池 · ${normUUID.take(8)}"
                    isUnbound = false
                }
                normLabel != null -> {
                    key = "label:$normLabel"
                    displayLabel = normLabel
                    isUnbound = false
                }
                else -> {
                    key = "unbound"
                    displayLabel = "未绑定电池记录"
                    isUnbound = true
                }
            }

            val acc = groups.getOrPut(key) { GroupAcc(key, displayLabel, normUUID, isUnbound) }
            acc.tripCount += 1
            acc.distanceKm += dist
            acc.dischargedWh += discharged
            s.maxCellDeltaMv?.let { d -> acc.maxDelta = max(acc.maxDelta ?: d, d) }
            s.maxCellTempC?.takeIf { it.isFinite() }?.let { ct -> acc.maxCellTemp = max(acc.maxCellTemp ?: ct, ct) }
            s.maxMosTempC?.takeIf { it.isFinite() }?.let { mt -> acc.maxMosTemp = max(acc.maxMosTemp ?: mt, mt) }
        }

        val entries = groups.values
            .sortedByDescending { it.distanceKm }
            .map { acc ->
                RideBatteryUsageEntry(
                    id = acc.id,
                    label = acc.label,
                    deviceUUID = acc.uuid,
                    isUnbound = acc.isUnbound,
                    tripCount = acc.tripCount,
                    distanceKm = acc.distanceKm,
                    distanceShareRatio = if (totalDistance > 0.0) acc.distanceKm / totalDistance else 0.0,
                    dischargedWh = acc.dischargedWh,
                    maxCellDeltaMv = acc.maxDelta,
                    maxCellTempC = acc.maxCellTemp,
                    maxMosTempC = acc.maxMosTemp
                )
            }

        return RidePeriodicBatteryUsageSummary(
            batteries = entries,
            maxCellDeltaMv = overallMaxDelta,
            maxCellTempC = overallMaxCellTemp,
            maxMosTempC = overallMaxMosTemp,
            weakCellAlertCount = longTerm.weakCellAlertCount,
            cellDeltaSpikeCount = longTerm.cellDeltaSpikeCount,
            highTempAlertCount = longTerm.highTempAlertCount,
            equivalentFullCycles = longTerm.equivalentFullCycles,
            cycleNote = longTerm.note
        )
    }

    private fun buildPersonalRecords(
        periodTrips: List<RideAnalyticsTrip>,
        allTrips: List<RideAnalyticsTrip>,
        calendarDays: List<RideCalendarDayBucket>,
        zoneId: ZoneId
    ): List<RidePeriodicPersonalRecord> {
        if (periodTrips.isEmpty()) return emptyList()

        fun tripEff(t: RideAnalyticsTrip): Double? {
            val s = t.summary
            if (s.distanceKm < MIN_DISTANCE_FOR_BEST_EFFICIENCY_PR_KM) return null
            val avg = s.avgWhPerKm
            if (avg != null && avg.isFinite() && avg in 10.0..150.0) return avg
            val net = s.consumedWh - max(0.0, s.regenWh)
            if (net <= 0.01) return null
            val rate = net / s.distanceKm
            return if (rate in 10.0..150.0) rate else null
        }

        // REPORT-04: Historical PR baseline MUST strictly use trips/days occurring BEFORE the record timestamp.
        // Strictly exceeding the prior best counts as NEW PR; ties do NOT count; future rides never erase historical PRs.
        fun priorTrips(before: Double, excludingId: String?): List<RideAnalyticsTrip> =
            allTrips.filter { t -> t.summary.startedAt < before && (excludingId == null || t.id != excludingId) }

        val allDayDistByStartTs = HashMap<Double, Double>()
        for (t in allTrips) {
            val dayStart = Instant.ofEpochMilli((t.summary.startedAt * 1000.0).toLong())
                .atZone(zoneId).toLocalDate().atStartOfDay(zoneId).toEpochSecond().toDouble()
            val d = if (t.summary.distanceKm.isFinite() && t.summary.distanceKm > 0.0) t.summary.distanceKm else 0.0
            allDayDistByStartTs[dayStart] = (allDayDistByStartTs[dayStart] ?: 0.0) + d
        }

        val records = mutableListOf<RidePeriodicPersonalRecord>()

        val longest = periodTrips.maxWithOrNull { a, b ->
            if (abs(a.summary.distanceKm - b.summary.distanceKm) > 1e-6) {
                a.summary.distanceKm.compareTo(b.summary.distanceKm)
            } else {
                b.summary.startedAt.compareTo(a.summary.startedAt)
            }
        }
        if (longest != null && longest.summary.distanceKm > 0.0) {
            val priorMax = priorTrips(longest.summary.startedAt, longest.id)
                .map { it.summary.distanceKm }
                .filter { it.isFinite() && it > 0.0 }
                .maxOrNull()
            val isPR = priorMax != null && longest.summary.distanceKm > priorMax + 1e-6
            records.add(
                RidePeriodicPersonalRecord(
                    id = "longest_distance",
                    title = "最长单次里程",
                    valueText = String.format(Locale.US, "%.2f km", longest.summary.distanceKm),
                    numericValue = longest.summary.distanceKm,
                    unit = "km",
                    tripId = longest.id,
                    achievedAt = longest.summary.startedAt,
                    isAllTimePR = isPR
                )
            )
        }

        val bestDay = calendarDays.maxWithOrNull { a, b ->
            if (abs(a.distanceKm - b.distanceKm) > 1e-6) {
                a.distanceKm.compareTo(b.distanceKm)
            } else {
                b.dayStartTimestamp.compareTo(a.dayStartTimestamp)
            }
        }
        if (bestDay != null && bestDay.distanceKm > 0.0) {
            val bestDayStart = Instant.ofEpochMilli((bestDay.dayStartTimestamp * 1000.0).toLong())
                .atZone(zoneId).toLocalDate().atStartOfDay(zoneId).toEpochSecond().toDouble()
            val priorDayMax = allDayDistByStartTs
                .filter { (k, v) -> k < bestDayStart && v > 0.0 }
                .values
                .maxOrNull()
            val isPR = priorDayMax != null && bestDay.distanceKm > priorDayMax + 1e-6
            records.add(
                RidePeriodicPersonalRecord(
                    id = "longest_day_distance",
                    title = "单日最远里程",
                    valueText = String.format(Locale.US, "%.2f km", bestDay.distanceKm),
                    numericValue = bestDay.distanceKm,
                    unit = "km",
                    tripId = null,
                    achievedAt = bestDay.dayStartTimestamp,
                    isAllTimePR = isPR
                )
            )
        }

        val fastest = periodTrips.maxWithOrNull { a, b ->
            if (abs(a.summary.maxSpeedKmh - b.summary.maxSpeedKmh) > 1e-6) {
                a.summary.maxSpeedKmh.compareTo(b.summary.maxSpeedKmh)
            } else {
                b.summary.startedAt.compareTo(a.summary.startedAt)
            }
        }
        if (fastest != null && fastest.summary.maxSpeedKmh > 0.0) {
            val priorMax = priorTrips(fastest.summary.startedAt, fastest.id)
                .map { it.summary.maxSpeedKmh }
                .filter { it.isFinite() && it > 0.0 }
                .maxOrNull()
            val isPR = priorMax != null && fastest.summary.maxSpeedKmh > priorMax + 1e-6
            records.add(
                RidePeriodicPersonalRecord(
                    id = "highest_speed",
                    title = "最高极速",
                    valueText = String.format(Locale.US, "%.1f km/h", fastest.summary.maxSpeedKmh),
                    numericValue = fastest.summary.maxSpeedKmh,
                    unit = "km/h",
                    tripId = fastest.id,
                    achievedAt = fastest.summary.startedAt,
                    isAllTimePR = isPR
                )
            )
        }

        val peakP = periodTrips.maxWithOrNull { a, b ->
            if (abs(a.summary.peakPowerWatts - b.summary.peakPowerWatts) > 1e-6) {
                a.summary.peakPowerWatts.compareTo(b.summary.peakPowerWatts)
            } else {
                b.summary.startedAt.compareTo(a.summary.startedAt)
            }
        }
        if (peakP != null && peakP.summary.peakPowerWatts > 0.0) {
            val priorMax = priorTrips(peakP.summary.startedAt, peakP.id)
                .map { it.summary.peakPowerWatts }
                .filter { it.isFinite() && it > 0.0 }
                .maxOrNull()
            val isPR = priorMax != null && peakP.summary.peakPowerWatts > priorMax + 1e-6
            records.add(
                RidePeriodicPersonalRecord(
                    id = "highest_power",
                    title = "最高输出功率",
                    valueText = "${peakP.summary.peakPowerWatts.roundToInt()} W",
                    numericValue = peakP.summary.peakPowerWatts,
                    unit = "W",
                    tripId = peakP.id,
                    achievedAt = peakP.summary.startedAt,
                    isAllTimePR = isPR
                )
            )
        }

        val effCandidates = periodTrips.mapNotNull { t -> tripEff(t)?.let { Pair(t, it) } }
        val bestEff = effCandidates.minWithOrNull { a, b ->
            if (abs(a.second - b.second) > 1e-6) {
                a.second.compareTo(b.second)
            } else {
                a.first.summary.startedAt.compareTo(b.first.summary.startedAt)
            }
        }
        if (bestEff != null) {
            val priorBestEff = priorTrips(bestEff.first.summary.startedAt, bestEff.first.id)
                .mapNotNull(::tripEff)
                .minOrNull()
            val isPR = priorBestEff != null && bestEff.second < priorBestEff - 1e-6
            records.add(
                RidePeriodicPersonalRecord(
                    id = "lowest_efficiency",
                    title = "最低单趟能耗 (≥3km)",
                    valueText = String.format(Locale.US, "%.1f Wh/km", bestEff.second),
                    numericValue = bestEff.second,
                    unit = "Wh/km",
                    tripId = bestEff.first.id,
                    achievedAt = bestEff.first.summary.startedAt,
                    isAllTimePR = isPR
                )
            )
        }

        return records
    }

    fun buildFootprint(
        trips: List<RideAnalyticsTrip>,
        maskStartEnd: Boolean,
        privacyPolicy: PrivacyMaskingPolicy? = null
    ): RidePeriodicFootprintSummary {
        val effectivePolicy = privacyPolicy ?: PrivacyMaskingPolicy(
            maskStartEndRegion = maskStartEnd,
            startEndRadiusMeters = 300.0,
            customZones = emptyList(),
            isStorageHealthy = true
        )
        val gpsCandidates = trips
            .filter { it.trackPoints.size >= 2 }
            .sortedWith { a, b ->
                if (abs(a.summary.distanceKm - b.summary.distanceKm) > 0.1) {
                    b.summary.distanceKm.compareTo(a.summary.distanceKm)
                } else {
                    b.summary.startedAt.compareTo(a.summary.startedAt)
                }
            }
            .take(MAX_FOOTPRINT_TRACKS)

        if (!effectivePolicy.isStorageHealthy) {
            val hidden = gpsCandidates.count { trip ->
                trip.trackPoints.count { RideAnalyticsGeoMath.isValidCoordinate(it.latitude, it.longitude) } >= 2
            }
            return RidePeriodicFootprintSummary(
                tracks = emptyList(),
                includedTripCount = 0,
                privacyMaskedHiddenCount = hidden,
                minLatitude = null,
                maxLatitude = null,
                minLongitude = null,
                maxLongitude = null
            )
        }

        val tracks = mutableListOf<RidePeriodicFootprintTrack>()
        var hiddenByPrivacy = 0
        var minLat = Double.MAX_VALUE
        var maxLat = -Double.MAX_VALUE
        var minLon = Double.MAX_VALUE
        var maxLon = -Double.MAX_VALUE

        for (trip in gpsCandidates) {
            val rawValid = trip.trackPoints.filter {
                RideAnalyticsGeoMath.isValidCoordinate(it.latitude, it.longitude)
            }
            if (rawValid.size < 2) continue

            val maskedResult = RideSharePrivacyHelper.maskedSegments(
                points = trip.trackPoints,
                policy = effectivePolicy
            )
            val maskedSegments = maskedResult.segments.map { seg ->
                seg.map { Pair(it.latitude, it.longitude) }
            }
            if (maskedSegments.isEmpty()) {
                if (effectivePolicy.hasActiveMasking) hiddenByPrivacy += 1
                continue
            }

            val privacyCirclesWithRadius = RideSharePrivacyHelper.buildCirclesForPolicy(
                policy = effectivePolicy,
                tripPointsForStartEnd = trip.trackPoints
            )

            val totalRawPoints = maskedSegments.sumOf { it.size }
            var remainingBudget = MAX_POINTS_PER_FOOTPRINT_TRACK
            val sampledSegments = ArrayList<List<RideFootprintCoord>>(maskedSegments.size)

            for ((segIndex, seg) in maskedSegments.withIndex()) {
                if (remainingBudget < 2) break
                val segmentsRemaining = maskedSegments.size - segIndex
                val maxForThisSegment = max(2, remainingBudget - max(0, (segmentsRemaining - 1) * 2))
                val proportionalBudget = if (totalRawPoints <= MAX_POINTS_PER_FOOTPRINT_TRACK) {
                    min(seg.size, maxForThisSegment)
                } else {
                    val share = seg.size.toDouble() / max(1, totalRawPoints).toDouble()
                    min(maxForThisSegment, max(2, (share * MAX_POINTS_PER_FOOTPRINT_TRACK.toDouble()).roundToInt()))
                }
                val safePieces = downsamplePrivacySafeSegmentWithRadii(
                    coords = seg,
                    maxPoints = proportionalBudget,
                    privacyCircles = privacyCirclesWithRadius
                )
                for (piece in safePieces) {
                    if (piece.size < 2) continue
                    for (pt in piece) {
                        minLat = min(minLat, pt.latitude)
                        maxLat = max(maxLat, pt.latitude)
                        minLon = min(minLon, pt.longitude)
                        maxLon = max(maxLon, pt.longitude)
                    }
                    sampledSegments.add(piece)
                    remainingBudget = max(0, remainingBudget - piece.size)
                }
            }
            if (sampledSegments.isEmpty()) {
                if (effectivePolicy.hasActiveMasking) hiddenByPrivacy += 1
                continue
            }
            tracks.add(RidePeriodicFootprintTrack.ofSegments(trip.id, sampledSegments))
        }

        return RidePeriodicFootprintSummary(
            tracks = tracks,
            includedTripCount = tracks.size,
            privacyMaskedHiddenCount = hiddenByPrivacy,
            minLatitude = if (tracks.isEmpty()) null else minLat,
            maxLatitude = if (tracks.isEmpty()) null else maxLat,
            minLongitude = if (tracks.isEmpty()) null else minLon,
            maxLongitude = if (tracks.isEmpty()) null else maxLon
        )
    }

    /**
     * Downsamples a visible polyline segment within `maxPoints` while guaranteeing that no
     * emitted chord `(a, b)` enters any 300m privacy circle (REPORT-08).
     */
    private fun downsamplePrivacySafeSegmentWithRadii(
        coords: List<Pair<Double, Double>>,
        maxPoints: Int,
        privacyCircles: List<Pair<Pair<Double, Double>, Double>>
    ): List<List<RideFootprintCoord>> {
        if (coords.size < 2 || maxPoints < 2) return emptyList()

        val indices = ArrayList<Int>(maxPoints)
        if (coords.size <= maxPoints) {
            for (i in coords.indices) indices.add(i)
        } else {
            val reserve = if (privacyCircles.isNotEmpty() && maxPoints >= 10) min(10, maxPoints / 5) else 0
            val initialCount = max(2, maxPoints - reserve)
            val lastIdx = (coords.size - 1).toDouble()
            val denom = (initialCount - 1).toDouble()
            for (i in 0 until initialCount) {
                val idx = min(coords.size - 1, ((i.toDouble() / denom) * lastIdx).roundToInt())
                if (indices.lastOrNull() != idx) {
                    indices.add(idx)
                }
            }
            if (indices.lastOrNull() != coords.size - 1) {
                indices.add(coords.size - 1)
            }
        }

        if (privacyCircles.isEmpty()) {
            val mapped = indices.map { RideFootprintCoord(coords[it].first, coords[it].second) }
            return if (mapped.size >= 2) listOf(mapped) else emptyList()
        }

        fun chordViolatesPrivacy(aIdx: Int, bIdx: Int): Boolean {
            val a = coords[aIdx]
            val b = coords[bIdx]
            for ((center, radius) in privacyCircles) {
                if (RideSharePrivacyHelper.segmentViolatesPrivacyCircle(
                        segStart = a,
                        segEnd = b,
                        center = center,
                        maskRadiusMeters = radius
                    )
                ) {
                    return true
                }
            }
            return false
        }

        var cursor = 0
        while (cursor + 1 < indices.size && indices.size < maxPoints) {
            val aIdx = indices[cursor]
            val bIdx = indices[cursor + 1]
            if (chordViolatesPrivacy(aIdx, bIdx) && bIdx - aIdx > 1) {
                val mid = (aIdx + bIdx) / 2
                indices.add(cursor + 1, mid)
            } else {
                cursor += 1
            }
        }

        val pieces = mutableListOf<List<RideFootprintCoord>>()
        var current = mutableListOf(RideFootprintCoord(coords[indices[0]].first, coords[indices[0]].second))
        for (i in 1 until indices.size) {
            val prevIdx = indices[i - 1]
            val nextIdx = indices[i]
            val nextCoord = RideFootprintCoord(coords[nextIdx].first, coords[nextIdx].second)
            if (chordViolatesPrivacy(prevIdx, nextIdx)) {
                if (current.size >= 2) {
                    pieces.add(current)
                }
                current = mutableListOf(nextCoord)
            } else {
                current.add(nextCoord)
            }
        }
        if (current.size >= 2) {
            pieces.add(current)
        }
        return pieces
    }
}
