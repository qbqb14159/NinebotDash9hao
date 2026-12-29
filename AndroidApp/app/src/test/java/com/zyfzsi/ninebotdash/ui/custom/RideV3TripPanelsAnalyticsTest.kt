// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.ui.custom

import com.zyfzsi.ninebotdash.core.custom.RideCellDeltaCategory
import com.zyfzsi.ninebotdash.core.custom.RideHistoryPeriod
import com.zyfzsi.ninebotdash.core.custom.RideTripSidecarMetadata
import com.zyfzsi.ninebotdash.custom.CustomTripArchiveSummary
import com.zyfzsi.ninebotdash.custom.RecordedTrip
import com.zyfzsi.ninebotdash.custom.TripTrackPoint
import com.zyfzsi.ninebotdash.custom.toCoreTrip
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.Calendar
import java.util.TimeZone

class RideV3TripPanelsAnalyticsTest {

    private fun makeSummary(
        id: String,
        startedAt: Double = 1_700_000_000.0,
        distanceKm: Double = 4.2,
        maxCellDeltaMv: Int? = null,
        maxCellTempC: Double? = null,
        maxMosTempC: Double? = null,
        startSocPercent: Int? = null,
        endSocPercent: Int? = null,
        startVoltageV: Double? = null,
        endVoltageV: Double? = null,
        peakDischargeCurrentA: Double? = null,
        peakChargeCurrentA: Double? = null,
        bmsConsumedAhDelta: Double? = null
    ): CustomTripArchiveSummary = CustomTripArchiveSummary(
        id = id,
        startedAt = startedAt,
        endedAt = startedAt + 600.0,
        distanceKm = distanceKm,
        durationSec = 600.0,
        maxSpeedKmh = 42.0,
        avgSpeedKmh = 25.2,
        peakPowerWatts = 1200.0,
        peakRegenWatts = 200.0,
        consumedWh = 120.0,
        regenWh = 10.0,
        avgWhPerKm = 26.2,
        maxCellDeltaMv = maxCellDeltaMv,
        maxCellTempC = maxCellTempC,
        maxMosTempC = maxMosTempC,
        archiveReason = "manual",
        startSocPercent = startSocPercent,
        endSocPercent = endSocPercent,
        startVoltageV = startVoltageV,
        endVoltageV = endVoltageV,
        peakDischargeCurrentA = peakDischargeCurrentA,
        peakChargeCurrentA = peakChargeCurrentA,
        bmsConsumedAhDelta = bmsConsumedAhDelta
    )

    private fun makeCorridorTrack(
        startedAt: Double,
        startLat: Double,
        startLon: Double,
        latStep: Double = 0.002,
        lonStep: Double = 0.002,
        pointCount: Int = 8
    ): List<TripTrackPoint> = (0 until pointCount).map { idx ->
        TripTrackPoint(
            timestamp = startedAt + idx * 60.0,
            latitude = startLat + idx * latStep,
            longitude = startLon + idx * lonStep,
            altitudeMeters = 10.0,
            speedKmh = 25.0,
            powerWatts = 600.0
        )
    }

    @Test
    fun bmsTripCountExcludesVehicleBleFallbackVoltageAndIncludesBmsExclusiveEvidence() {
        val vehicleBleOnlyTrip = RecordedTrip(
            summary = makeSummary(
                id = "trip-ble-only",
                startSocPercent = 90,
                endSocPercent = 82,
                startVoltageV = 73.2,
                endVoltageV = 71.0
            ),
            trackPoints = listOf(
                TripTrackPoint(
                    timestamp = 1_700_000_010.0,
                    latitude = 31.2304,
                    longitude = 121.4737,
                    speedKmh = 28.0,
                    powerWatts = 800.0,
                    voltageV = 72.5,
                    socPercent = 88,
                    cellDeltaMv = null,
                    currentA = null
                )
            )
        )

        val gpsOnlyTrip = RecordedTrip(
            summary = makeSummary(id = "trip-gps-only"),
            trackPoints = emptyList()
        )

        val cellTempOnlyBmsTrip = RecordedTrip(
            summary = makeSummary(
                id = "trip-bms-cell-temp",
                maxCellTempC = 34.5
            ),
            trackPoints = emptyList()
        )

        val cellDeltaOnlyBmsTrip = RecordedTrip(
            summary = makeSummary(
                id = "trip-bms-cell-delta",
                maxCellDeltaMv = 16
            ),
            trackPoints = emptyList()
        )

        val mosTempOnlyBmsTrip = RecordedTrip(
            summary = makeSummary(
                id = "trip-bms-mos-temp",
                maxMosTempC = 42.0
            ),
            trackPoints = emptyList()
        )

        val dischargeCurrentOnlyBmsTrip = RecordedTrip(
            summary = makeSummary(
                id = "trip-bms-discharge-current",
                peakDischargeCurrentA = 38.5
            ),
            trackPoints = emptyList()
        )

        val ahDeltaOnlyBmsTrip = RecordedTrip(
            summary = makeSummary(
                id = "trip-bms-ah-delta",
                bmsConsumedAhDelta = 2.4
            ),
            trackPoints = emptyList()
        )

        val trackPointCurrentOnlyBmsTrip = RecordedTrip(
            summary = makeSummary(id = "trip-bms-track-current"),
            trackPoints = listOf(
                TripTrackPoint(
                    timestamp = 1_700_000_020.0,
                    latitude = 31.2310,
                    longitude = 121.4740,
                    speedKmh = 24.0,
                    currentA = -12.3
                )
            )
        )

        assertFalse(hasBmsTelemetryEvidence(vehicleBleOnlyTrip))
        assertFalse(hasBmsTelemetryEvidence(gpsOnlyTrip))
        assertTrue(hasBmsTelemetryEvidence(cellTempOnlyBmsTrip))
        assertTrue(hasBmsTelemetryEvidence(cellDeltaOnlyBmsTrip))
        assertTrue(hasBmsTelemetryEvidence(mosTempOnlyBmsTrip))
        assertTrue(hasBmsTelemetryEvidence(dischargeCurrentOnlyBmsTrip))
        assertTrue(hasBmsTelemetryEvidence(ahDeltaOnlyBmsTrip))
        assertTrue(hasBmsTelemetryEvidence(trackPointCurrentOnlyBmsTrip))

        val allTrips = listOf(
            vehicleBleOnlyTrip,
            gpsOnlyTrip,
            cellTempOnlyBmsTrip,
            cellDeltaOnlyBmsTrip,
            mosTempOnlyBmsTrip,
            dischargeCurrentOnlyBmsTrip,
            ahDeltaOnlyBmsTrip,
            trackPointCurrentOnlyBmsTrip
        )
        assertEquals(6, countTripsWithBmsTelemetry(allTrips))
    }

    @Test
    fun batteryFilterKeepsAlertsAndVehicleStatisticsOnTheSameOriginalTrips() {
        val start = 1_700_000_000.0
        val samples = (0..2).map { index ->
            val time = start + index * 2.0
            TripTrackPoint(time, 31.0 + index * 0.001, 121.0, speedKmh = 20.0,
                cellDeltaMv = if (index == 0) 50 else 70, cellDeltaSampleTimestamp = time)
        }
        val sustained = RecordedTrip(
            summary = makeSummary("sustained", start, maxCellDeltaMv = 70),
            trackPoints = samples
        )
        fun spike(id: String, offset: Double, peak: Int) = RecordedTrip(
            summary = makeSummary(id, start + offset, maxCellDeltaMv = peak),
            trackPoints = emptyList()
        )
        val trips = listOf(spike("older", 700.0, 50), sustained, spike("other", 1400.0, 95),
            spike("newer", 2100.0, 60), spike("unbound", 2800.0, 100))
        val metadata = listOf("older", "newer", "sustained").associateWith {
            RideTripSidecarMetadata(batterySnapshotLabel = " A ")
        } + ("other" to RideTripSidecarMetadata(batterySnapshotLabel = "B"))
        val filtered = computeVehicleAnalysis(trips, metadata, "A")
        assertEquals(listOf("A", "B"), filtered.availableBatteries)
        assertEquals(3, filtered.tripsWithBmsCount)
        assertEquals(70, filtered.maxCellDeltaObservedMv)
        assertEquals(listOf("newer", "older"), filtered.alerts.getValue(RideCellDeltaCategory.SPIKE).map { it.trip.id })
        val alert = filtered.alerts.getValue(RideCellDeltaCategory.SUSTAINED).single()
        assertSame(sustained, alert.trip)
        assertSame(samples[1], alert.peak.sample)
        val all = computeVehicleAnalysis(trips, metadata, null)
        assertEquals(listOf("unbound", "newer", "other", "older"),
            all.alerts.getValue(RideCellDeltaCategory.SPIKE).map { it.trip.id })
    }

    @Test
    fun missingPeakOrLocationNeverBorrowsAnotherSamplesCoordinates() {
        val start = 1_700_000_000.0
        val nearby = TripTrackPoint(start, 31.0, 121.0, speedKmh = 20.0, cellDeltaMv = 55)
        val noGps = nearby.copy(timestamp = start + 2, latitude = 0.0, longitude = 0.0, cellDeltaMv = 65)
        val trip = RecordedTrip(
            summary = makeSummary("no-gps", start, maxCellDeltaMv = 65),
            trackPoints = listOf(nearby, noGps, nearby.copy(timestamp = start + 4, cellDeltaMv = 65))
        )
        val missing = trip.copy(
            summary = makeSummary("missing", start + 700, maxCellDeltaMv = 80),
            trackPoints = listOf(nearby.copy(timestamp = 0.0, cellDeltaMv = 80), nearby.copy(timestamp = start + 701))
        )
        val alerts = computeVehicleAnalysis(listOf(trip, missing), emptyMap(), null)
            .alerts.getValue(RideCellDeltaCategory.SPIKE)
        assertEquals(80, alerts.first().peak.millivolts)
        assertNull(alerts.first().peak.sample)
        assertSame(noGps, alerts.last().peak.sample)
        assertTrue(alerts.last().peak.details.contains("无定位"))
    }

    @Test
    fun frequentRoutesRespectsActiveHistoryPeriodMatchedTripIds() {
        val utc = TimeZone.getTimeZone("UTC")
        // Fixed reference: Wednesday 2026-06-10 12:00:00 UTC
        val refCal = Calendar.getInstance(utc).apply {
            set(2026, Calendar.JUNE, 10, 12, 0, 0)
            set(Calendar.MILLISECOND, 0)
        }
        val refMs = refCal.timeInMillis
        val weekTrip1Ts = (refMs / 1000.0) - 3600.0 * 4 // Same week (earlier today)
        val weekTrip2Ts = (refMs / 1000.0) - 3600.0 * 24 // Same week (Tuesday)
        val oldTrip1Ts = (refMs / 1000.0) - 86400.0 * 45 // Previous month (April)
        val oldTrip2Ts = (refMs / 1000.0) - 86400.0 * 44 // Previous month (April)

        // Corridor A: 2 rides in current week
        val weekA1 = RecordedTrip(
            summary = makeSummary(id = "week-a-1", startedAt = weekTrip1Ts),
            trackPoints = makeCorridorTrack(weekTrip1Ts, startLat = 31.2300, startLon = 121.4700)
        ).toCoreTrip()
        val weekA2 = RecordedTrip(
            summary = makeSummary(id = "week-a-2", startedAt = weekTrip2Ts),
            trackPoints = makeCorridorTrack(weekTrip2Ts, startLat = 31.2300, startLon = 121.4700)
        ).toCoreTrip()

        // Corridor B: 2 rides 45 days ago (outside current week and current month)
        val oldB1 = RecordedTrip(
            summary = makeSummary(id = "old-b-1", startedAt = oldTrip1Ts),
            trackPoints = makeCorridorTrack(oldTrip1Ts, startLat = 31.3000, startLon = 121.5500)
        ).toCoreTrip()
        val oldB2 = RecordedTrip(
            summary = makeSummary(id = "old-b-2", startedAt = oldTrip2Ts),
            trackPoints = makeCorridorTrack(oldTrip2Ts, startLat = 31.3000, startLon = 121.5500)
        ).toCoreTrip()

        // Corridor C: split across periods (1 ride this week, 1 ride 45 days ago)
        val splitCWeek = RecordedTrip(
            summary = makeSummary(id = "split-c-week", startedAt = weekTrip1Ts - 1800.0),
            trackPoints = makeCorridorTrack(weekTrip1Ts - 1800.0, startLat = 31.1500, startLon = 121.3800)
        ).toCoreTrip()
        val splitCOld = RecordedTrip(
            summary = makeSummary(id = "split-c-old", startedAt = oldTrip1Ts - 1800.0),
            trackPoints = makeCorridorTrack(oldTrip1Ts - 1800.0, startLat = 31.1500, startLon = 121.3800)
        ).toCoreTrip()

        val allCoreTrips = listOf(weekA1, weekA2, oldB1, oldB2, splitCWeek, splitCOld)

        // Under Week filter: only weekA1 + weekA2 cluster; oldB and cross-period splitC MUST NOT cluster
        val weekResult = computeRideV3HistoryStats(
            coreTrips = allCoreTrips,
            period = RideHistoryPeriod.Week,
            referenceDateMs = refMs,
            timeZone = utc
        )
        assertEquals(setOf("week-a-1", "week-a-2", "split-c-week"), weekResult.stats.matchedTripIds.toSet())
        assertEquals(1, weekResult.routes.size)
        assertEquals(setOf("week-a-1", "week-a-2"), weekResult.routes.first().entries.map { it.tripId }.toSet())

        // Under All filter: all 3 corridors cluster cleanly
        val allResult = computeRideV3HistoryStats(
            coreTrips = allCoreTrips,
            period = RideHistoryPeriod.All,
            referenceDateMs = refMs,
            timeZone = utc
        )
        assertEquals(6, allResult.stats.matchedTripIds.size)
        assertEquals(3, allResult.routes.size)
    }
}
