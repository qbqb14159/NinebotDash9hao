// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.core.custom

import com.zyfzsi.ninebotdash.core.hottheme.MiniJson
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.util.SimpleTimeZone
import java.util.TimeZone
import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.sin

class RidePeriodicReportTest {

    private fun resolveVectorFile(filename: String): File {
        val candidates = listOf(
            File("Custom/test_vectors/$filename"),
            File("../Custom/test_vectors/$filename"),
            File("../../Custom/test_vectors/$filename")
        )
        return candidates.firstOrNull { it.exists() }
            ?: error("Could not locate test vector file: $filename from ${File(".").absolutePath}")
    }

    private fun makeTrip(
        id: String,
        startedAt: Double,
        durationSec: Double,
        distanceKm: Double,
        consumedWh: Double,
        regenWh: Double = 0.0,
        maxSpeedKmh: Double = 40.0,
        peakPowerWatts: Double = 2000.0,
        maxCellDeltaMv: Int? = null,
        maxCellTempC: Double? = null,
        trackPoints: List<RideAnalyticsTrackPoint> = emptyList()
    ): RideAnalyticsTrip {
        val avgSpd = if (durationSec > 0.0) distanceKm / (durationSec / 3600.0) else 0.0
        val netWh = consumedWh - regenWh
        val avgWh = if (distanceKm >= 0.1 && netWh > 0.01) netWh / distanceKm else null
        return RideAnalyticsTrip(
            summary = RideAnalyticsSummary(
                id = id,
                startedAt = startedAt,
                endedAt = startedAt + durationSec,
                durationSec = durationSec,
                distanceKm = distanceKm,
                avgSpeedKmh = avgSpd,
                maxSpeedKmh = maxSpeedKmh,
                consumedWh = consumedWh,
                regenWh = regenWh,
                avgWhPerKm = avgWh,
                peakPowerWatts = peakPowerWatts,
                maxCellDeltaMv = maxCellDeltaMv,
                maxCellTempC = maxCellTempC
            ),
            trackPoints = trackPoints
        )
    }

    private fun cellPoint(time: Double, delta: Int? = 50, frame: Double? = time) =
        RideAnalyticsTrackPoint(timestamp = time, cellDeltaMv = delta, cellDeltaSampleTimestamp = frame)

    @Test
    fun cellDeltaSeparatesSustainedTripsFromUnconfirmedPeaks() {
        val tz = TimeZone.getTimeZone("UTC")
        val start = 1798387200.0
        fun trip(id: String, peak: Int?, vararg points: RideAnalyticsTrackPoint) =
            makeTrip(id, start, 60.0, 1.0, 20.0, maxCellDeltaMv = peak, trackPoints = points.toList())
        val trips = listOf(
            trip("fresh", 95, cellPoint(start), cellPoint(start + 2), cellPoint(start + 4),
                cellPoint(start + 5, 10), cellPoint(start + 7, 95)),
            trip("legacy", 60, cellPoint(start, 50, null), cellPoint(start + 12, 51, null),
                cellPoint(start + 24, 52, null)),
            trip("summary", 80),
            trip("cached", 55, cellPoint(start), cellPoint(start + 2, frame = start), cellPoint(start + 4)),
            trip("normal", 49, cellPoint(start, 49)),
            trip("noPeak", null, cellPoint(start), cellPoint(start + 2), cellPoint(start + 4))
        )
        val health = RideProAnalyzer.analyzeBatteryLongTermHealth(trips)
        assertEquals(2, health.weakCellAlertCount)
        assertEquals(2, health.cellDeltaSpikeCount)
        val usage = RidePeriodicReportEngine.generateReport(
            trips, RideReportPeriodKey.from(start, RideReportPeriodKind.MONTH, tz),
            includeFootprint = false, referenceTimestampSec = start + 120, timeZone = tz
        ).batteryUsage
        assertEquals(2, usage.weakCellAlertCount)
        assertEquals(2, usage.cellDeltaSpikeCount)
        assertEquals(95, usage.maxCellDeltaMv)
        assertEquals(95, usage.batteries.single().maxCellDeltaMv)
    }

    @Test
    fun cellDeltaDoesNotBridgeInterruptionsOrCountStaleSamples() {
        fun assertSpike(vararg points: RideAnalyticsTrackPoint, segments: Set<Int> = emptySet()) {
            val trip = RideAnalyticsTrip(RideAnalyticsSummary(maxCellDeltaMv = 60), points.toList(), segmentStartIndices = segments)
            assertEquals(RideCellDeltaCategory.SPIKE, RideProAnalyzer.analyze(trip).cellDeltaCategory)
        }
        val first = cellPoint(10.0)
        val second = cellPoint(12.0)
        val third = cellPoint(14.0)
        assertSpike(first, second, third, segments = setOf(0, 2))
        assertSpike(first, second, cellPoint(13.0, 49), third)
        assertSpike(first, second, cellPoint(13.0, null), third)
        assertSpike(first, second, cellPoint(13.0, 5001), third)
        assertSpike(first, second, cellPoint(14.0, frame = null))
        assertSpike(first, second, cellPoint(16.0, frame = 13.99))
        assertSpike(first, second, cellPoint(14.0, frame = 11.0), cellPoint(16.0))
        assertSpike(first, second, cellPoint(11.0, frame = 13.0), third)
        assertSpike(first, second, cellPoint(12.0, frame = 14.0))
        assertSpike(first, second, cellPoint(25.0, frame = 14.0))
        assertSpike(cellPoint(0.0), cellPoint(2.0), cellPoint(4.0))
        assertSpike(cellPoint(10.0, frame = 0.0), cellPoint(12.0, frame = 2.0), cellPoint(14.0, frame = 4.0))
        assertSpike(cellPoint(20.0, frame = 1.0), cellPoint(22.0, frame = 3.0), cellPoint(24.0, frame = 16.0))
        assertSpike(cellPoint(10.0, 55, null), cellPoint(12.0, 55, null), cellPoint(14.0, 56, null))
        assertSpike(cellPoint(10.0, 55, null), cellPoint(22.0, 55, null),
            cellPoint(25.0, 56, null), cellPoint(27.0, 57, null))
    }

    @Test
    fun goldenVectorMonthlyPeriodicReportParity() {
        val file = resolveVectorFile("periodic_ride_report_vectors.json")
        val root = MiniJson.parseObject(file.readText())
        val tol = (root["tolerance"] as Number).toDouble()
        val tzOffsetSec = (root["timeZoneSecondsFromGMT"] as Number).toInt()
        val tz = SimpleTimeZone(tzOffsetSec * 1000, "GMT+8")
        val price = (root["electricityPricePerKwh"] as Number).toDouble()
        val eff = (root["chargingEfficiency"] as Number).toDouble()
        val refTs = (root["referenceTimestamp"] as Number).toDouble()

        val trips = mutableListOf<RideAnalyticsTrip>()
        val metaMap = LinkedHashMap<String, RideTripSidecarMetadata>()

        @Suppress("UNCHECKED_CAST")
        val rawTrips = root["trips"] as List<Map<String, Any?>>
        for (raw in rawTrips) {
            val id = raw["id"] as String
            val startedAt = (raw["startedAt"] as Number).toDouble()
            val dur = (raw["durationSec"] as Number).toDouble()
            val dist = (raw["distanceKm"] as Number).toDouble()
            val cons = (raw["consumedWh"] as Number).toDouble()
            val regen = (raw["regenWh"] as Number).toDouble()
            val maxSpd = (raw["maxSpeedKmh"] as Number).toDouble()
            val peakP = (raw["peakPowerWatts"] as Number).toDouble()
            val maxDelta = (raw["maxCellDeltaMv"] as? Number)?.toInt()
            val maxTemp = (raw["maxCellTempC"] as? Number)?.toDouble()

            trips.add(
                makeTrip(
                    id = id,
                    startedAt = startedAt,
                    durationSec = dur,
                    distanceKm = dist,
                    consumedWh = cons,
                    regenWh = regen,
                    maxSpeedKmh = maxSpd,
                    peakPowerWatts = peakP,
                    maxCellDeltaMv = maxDelta,
                    maxCellTempC = maxTemp
                )
            )
            metaMap[id] = RideTripSidecarMetadata(
                batteryDeviceUUID = raw["batteryUUID"] as? String,
                batterySnapshotLabel = raw["batteryLabel"] as? String,
                batteryNominalWh = (raw["batteryNominalWh"] as? Number)?.toDouble()
            )
        }

        val key = RideReportPeriodKey(RideReportPeriodKind.MONTH, 2026, 12)
        val report = RidePeriodicReportEngine.generateReport(
            trips = trips,
            periodKey = key,
            metadataByTripId = metaMap,
            electricityPricePerKwh = price,
            chargingEfficiency = eff,
            enableElectricityCost = true,
            includeFootprint = false,
            referenceTimestampSec = refTs,
            timeZone = tz
        )

        @Suppress("UNCHECKED_CAST")
        val exp = root["expectedDec2026Monthly"] as Map<String, Any?>
        assertEquals(exp["periodId"], report.periodKey.id)
        assertEquals((exp["tripCount"] as Number).toInt(), report.summary.tripCount)
        assertEquals((exp["activeRidingDays"] as Number).toInt(), report.activeRidingDays)
        assertEquals((exp["longestStreakDays"] as Number).toInt(), report.longestStreakDays)
        assertEquals((exp["totalDistanceKm"] as Number).toDouble(), report.summary.totalDistanceKm, tol)
        assertEquals((exp["totalDurationSec"] as Number).toDouble(), report.summary.totalDurationSec, tol)
        assertEquals((exp["totalConsumedWh"] as Number).toDouble(), report.energyAndCost.totalConsumedWh, tol)
        assertEquals((exp["totalRegenWh"] as Number).toDouble(), report.energyAndCost.totalRegenWh, tol)
        assertEquals((exp["totalNetWh"] as Number).toDouble(), report.energyAndCost.totalNetWh, tol)
        assertEquals((exp["avgWhPerKm"] as Number).toDouble(), report.energyAndCost.avgWhPerKm!!, tol)
        assertEquals((exp["regenRatioPercent"] as Number).toDouble(), report.energyAndCost.regenRatioPercent!!, tol)
        assertEquals((exp["regenEquivalentKm"] as Number).toDouble(), report.energyAndCost.regenEquivalentKm!!, tol)
        assertEquals((exp["batterySideCostYuan"] as Number).toDouble(), report.energyAndCost.batterySideCostYuan!!, tol)
        assertEquals((exp["gridSideCostYuan"] as Number).toDouble(), report.energyAndCost.gridSideCostYuan!!, tol)

        val comp = report.comparison!!
        assertEquals((exp["distanceDeltaRatio"] as Number).toDouble(), comp.distanceDeltaRatio!!, tol)
        assertEquals((exp["activeDaysDeltaRatio"] as Number).toDouble(), comp.activeDaysDeltaRatio!!, tol)
        assertEquals((exp["avgWhPerKmDeltaRatio"] as Number).toDouble(), comp.avgWhPerKmDeltaRatio!!, tol)
        assertEquals((exp["regenWhDeltaRatio"] as Number).toDouble(), comp.regenWhDeltaRatio!!, tol)

        assertEquals((exp["maxCellDeltaMv"] as Number).toInt(), report.batteryUsage.maxCellDeltaMv)
        assertEquals((exp["weakCellAlertCount"] as Number).toInt(), report.batteryUsage.weakCellAlertCount)
        assertEquals((exp["cellDeltaSpikeCount"] as Number).toInt(), report.batteryUsage.cellDeltaSpikeCount)
        assertEquals((exp["equivalentFullCycles"] as Number).toDouble(), report.batteryUsage.equivalentFullCycles!!, tol)
    }

    @Test
    fun report01And02And03And05_isoWeekFilterAndElectricityDisabled() {
        val tz = TimeZone.getTimeZone("GMT+8")
        // 2026-12-28 is Monday of 2026-W53; 2027-01-03 is Sunday of 2026-W53; 2027-01-04 is Monday of 2027-W01
        val dec28 = 1798387200.0 + 3600.0 * 9 // 2026-12-28 09:00 GMT+8
        val jan03 = dec28 + 6 * 86400.0       // 2027-01-03 09:00 GMT+8
        val jan04 = dec28 + 7 * 86400.0       // 2027-01-04 09:00 GMT+8

        val k1 = RideReportPeriodKey.from(dec28, RideReportPeriodKind.WEEK, tz)
        val k2 = RideReportPeriodKey.from(jan03, RideReportPeriodKind.WEEK, tz)
        val k3 = RideReportPeriodKey.from(jan04, RideReportPeriodKind.WEEK, tz)
        assertEquals("2026-W53", k1.id)
        assertEquals("2026-W53", k2.id)
        assertEquals("2027-W01", k3.id)
        assertEquals(k1, k3.previousKey(tz))
        assertEquals(k3, k1.nextKey(tz))

        // REPORT-05: Independent tag & vehicleName filtering
        val t1 = makeTrip("t1", dec28, 1000.0, 10.0, 300.0)
        val t2 = makeTrip("t2", dec28 + 3600.0, 1000.0, 12.0, 360.0)
        val meta = mapOf(
            "t1" to RideTripSidecarMetadata(tags = listOf("通勤"), vehicleSnapshotName = "九号E300P"),
            "t2" to RideTripSidecarMetadata(tags = listOf("通勤"), vehicleSnapshotName = "九号M95C")
        )
        val report = RidePeriodicReportEngine.generateReport(
            trips = listOf(t1, t2),
            periodKey = k1,
            filter = RideHistoryFilter(tag = "通勤", vehicleName = "九号E300P"),
            metadataByTripId = meta,
            enableElectricityCost = false,
            includeFootprint = false,
            referenceTimestampSec = jan03,
            timeZone = tz
        )
        assertEquals(1, report.summary.tripCount)
        assertEquals(listOf("t1"), report.matchedTripIds)
        // REPORT-03: enableElectricityCost = false -> both cost fields MUST be null
        assertNull(report.energyAndCost.batterySideCostYuan)
        assertNull(report.energyAndCost.gridSideCostYuan)
        assertEquals(7, report.trends.size)
        assertEquals("周一", report.trends.first().label)
        assertEquals("周日", report.trends.last().label)
    }

    @Test
    fun report04_personalRecordsStrictBeforeNoTieNoFutureErasure() {
        val tz = TimeZone.getTimeZone("GMT+8")
        val nov10 = 1794268800.0 // 2026-11-10 GMT+8
        val dec10 = 1796860800.0 // 2026-12-10 GMT+8
        val dec12 = dec10 + 2 * 86400.0
        val jan10 = dec10 + 31 * 86400.0

        val priorTrip = makeTrip("prior", nov10, 1200.0, 15.0, 450.0, maxSpeedKmh = 50.0, peakPowerWatts = 3000.0)
        val decTripNewDistTieSpeed = makeTrip("dec1", dec10, 1500.0, 20.0, 500.0, maxSpeedKmh = 50.0, peakPowerWatts = 3500.0)
        val decTripLowEff = makeTrip("dec2", dec12, 900.0, 10.0, 220.0, maxSpeedKmh = 45.0, peakPowerWatts = 2500.0)
        // Future trip with huge distance/speed MUST NOT erase December's historical PR badges!
        val futureTrip = makeTrip("future", jan10, 2000.0, 40.0, 600.0, maxSpeedKmh = 80.0, peakPowerWatts = 8000.0)

        val report = RidePeriodicReportEngine.generateReport(
            trips = listOf(priorTrip, decTripNewDistTieSpeed, decTripLowEff, futureTrip),
            periodKey = RideReportPeriodKey(RideReportPeriodKind.MONTH, 2026, 12),
            includeFootprint = false,
            referenceTimestampSec = jan10 + 86400.0,
            timeZone = tz
        )

        val byId = report.personalRecords.associateBy { it.id }
        assertTrue("20km strictly beats prior 15km despite future 40km", byId["longest_distance"]!!.isAllTimePR)
        assertFalse("50 km/h ties prior 50 km/h so NOT a new PR", byId["highest_speed"]!!.isAllTimePR)
        assertTrue("3500W strictly beats prior 3000W", byId["highest_power"]!!.isAllTimePR)
        assertTrue("22 Wh/km strictly beats prior 30 Wh/km", byId["lowest_efficiency"]!!.isAllTimePR)
    }

    @Test
    fun report07To12_privacyGeometryDownsamplingAntimeridianAndBackdropStateMachine() {
        // Build a long >120-point horseshoe track wrapping tightly around the 300m start/end privacy circle
        val startLat = 31.2304
        val startLon = 121.4737
        val pts = mutableListOf<RideAnalyticsTrackPoint>()
        var ts = 1796860800.0
        // Start inside circle, go north 400m, arc 270 deg at 360m radius, return to start
        pts.add(RideAnalyticsTrackPoint(timestamp = ts, latitude = startLat, longitude = startLon, speedKmh = 10.0))
        val metersPerDegLat = 111_320.0
        val metersPerDegLon = 111_320.0 * cos(startLat * PI / 180.0)
        for (i in 1..140) {
            ts += 2.0
            val angle = (i.toDouble() / 140.0) * (1.8 * PI)
            val r = if (i < 5 || i > 135) 100.0 else 360.0
            val lat = startLat + (r * cos(angle)) / metersPerDegLat
            val lon = startLon + (r * sin(angle)) / metersPerDegLon
            pts.add(RideAnalyticsTrackPoint(timestamp = ts, latitude = lat, longitude = lon, speedKmh = 25.0))
        }
        pts.add(RideAnalyticsTrackPoint(timestamp = ts + 2.0, latitude = startLat, longitude = startLon, speedKmh = 0.0))

        val trip = makeTrip("arc", 1796860800.0, 300.0, 5.0, 150.0, trackPoints = pts)
        val fp = RidePeriodicReportEngine.buildFootprint(listOf(trip), maskStartEnd = true)
        assertEquals(1, fp.includedTripCount)
        assertTrue(fp.totalPointCount <= RidePeriodicReportEngine.MAX_POINTS_PER_FOOTPRINT_TRACK)

        // Verify ZERO chords in any emitted footprint segment violate the 300m start/end privacy circle
        val center = Pair(startLat, startLon)
        for (track in fp.tracks) {
            for (seg in track.segments) {
                for (i in 1 until seg.size) {
                    val a = Pair(seg[i - 1].latitude, seg[i - 1].longitude)
                    val b = Pair(seg[i].latitude, seg[i].longitude)
                    assertFalse(
                        "Emitted chord must never enter 300m privacy circle",
                        RideSharePrivacyHelper.segmentViolatesPrivacyCircle(a, b, center, 300.0)
                    )
                }
            }
        }

        // Antimeridian unwrap & snapshot region normalization
        val antiSegs = listOf(listOf(Pair(10.0, 179.9), Pair(10.0, -179.9)))
        val unwrapped = RideSharePrivacyHelper.unwrapSegmentsForPlanarCanvas(antiSegs)
        assertEquals(0.2, unwrapped[0][1].second - unwrapped[0][0].second, 1e-6)
        val region = RideSharePrivacyHelper.computeMapSnapshotRegion(antiSegs)
        assertNotNull(region)
        assertEquals(180.0, region!!.centerLongitude, 1e-6)

        // Liang-Barsky segmentIntersectsRect & validateProjectedMapSegments
        assertTrue(RideSharePrivacyHelper.segmentIntersectsRect(Pair(-10.0, 50.0), Pair(110.0, 50.0), 0.0, 100.0, 0.0, 100.0))
        assertFalse(RideSharePrivacyHelper.segmentIntersectsRect(Pair(-10.0, -10.0), Pair(-5.0, -5.0), 0.0, 100.0, 0.0, 100.0))

        val validProj = RideSharePrivacyHelper.validateProjectedMapSegments(
            geoSegments = listOf(listOf(Pair(31.23, 121.47), Pair(31.24, 121.48))),
            projectedSegments = listOf(listOf(Pair(20.0, 20.0), Pair(80.0, 80.0))),
            canvasWidth = 200.0,
            canvasHeight = 200.0,
            projectedPrivacyCircles = listOf(RideSharePrivacyHelper.ProjectedPrivacyCircle(150.0, 150.0, 20.0))
        )
        assertTrue(validProj)

        // Backdrop state machine stale request guard
        val sm = TripSharePosterBackdropStateMachine()
        val req1 = sm.beginRequest(showMapBackdrop = true, maskedCoordCount = 10)!!
        val req2 = sm.beginRequest(showMapBackdrop = true, maskedCoordCount = 10)!!
        assertFalse(sm.completeSuccess(req1))
        assertTrue(sm.completeSuccess(req2))
        assertTrue(sm.canDisplayMapBackdrop)
        assertEquals(TripSharePosterBackdropStateMachine.ExportReadiness.ReadyWithMap, sm.exportReadiness)
    }

    @Test
    fun p204_footprintPrioritizesLongestTop40OutOf45AndEnforcesMatchedTripsIsolation() {
        val baseTs = 1796860800.0
        val trips = mutableListOf<RideAnalyticsTrip>()
        // First 40 trips are short (1.0 km..4.9 km), chronologically earlier
        for (i in 0 until 40) {
            val latOffset = i * 0.01
            val pts = listOf(
                RideAnalyticsTrackPoint(baseTs + i * 600.0, 31.0 + latOffset, 121.0, speedKmh = 20.0),
                RideAnalyticsTrackPoint(baseTs + i * 600.0 + 20.0, 31.0 + latOffset + 0.004, 121.0, speedKmh = 20.0),
                RideAnalyticsTrackPoint(baseTs + i * 600.0 + 40.0, 31.0 + latOffset + 0.008, 121.0, speedKmh = 20.0),
                RideAnalyticsTrackPoint(baseTs + i * 600.0 + 60.0, 31.0 + latOffset + 0.012, 121.0, speedKmh = 20.0)
            )
            trips.add(
                makeTrip(
                    id = "short-$i",
                    startedAt = baseTs + i * 600.0,
                    durationSec = 300.0,
                    distanceKm = 1.0 + i * 0.1,
                    consumedWh = 30.0,
                    trackPoints = pts
                )
            )
        }
        // Last 5 trips are long (50.0 km..54.0 km), chronologically later
        for (j in 0 until 5) {
            val latOffset = (40 + j) * 0.01
            val pts = listOf(
                RideAnalyticsTrackPoint(baseTs + (40 + j) * 600.0, 31.0 + latOffset, 121.0, speedKmh = 35.0),
                RideAnalyticsTrackPoint(baseTs + (40 + j) * 600.0 + 40.0, 31.0 + latOffset + 0.006, 121.0, speedKmh = 35.0),
                RideAnalyticsTrackPoint(baseTs + (40 + j) * 600.0 + 80.0, 31.0 + latOffset + 0.014, 121.0, speedKmh = 35.0),
                RideAnalyticsTrackPoint(baseTs + (40 + j) * 600.0 + 120.0, 31.0 + latOffset + 0.020, 121.0, speedKmh = 35.0)
            )
            trips.add(
                makeTrip(
                    id = "long-$j",
                    startedAt = baseTs + (40 + j) * 600.0,
                    durationSec = 1800.0,
                    distanceKm = 50.0 + j.toDouble(),
                    consumedWh = 1200.0,
                    trackPoints = pts
                )
            )
        }

        val footprint = RidePeriodicReportEngine.buildFootprint(trips, maskStartEnd = true)
        assertEquals(RidePeriodicReportEngine.MAX_FOOTPRINT_TRACKS, footprint.includedTripCount)
        assertEquals(RidePeriodicReportEngine.MAX_FOOTPRINT_TRACKS, footprint.tracks.size)
        val includedIds = footprint.tracks.map { it.tripId }.toSet()
        // All 5 long trips MUST be included and ranked at the very front
        for (j in 0 until 5) {
            assertTrue("Expected long-$j in Top-40 footprint", includedIds.contains("long-$j"))
        }
        assertEquals(listOf("long-4", "long-3", "long-2", "long-1", "long-0"), footprint.tracks.take(5).map { it.tripId })
        // The 5 shortest trips (short-0..short-4) MUST be excluded
        for (i in 0 until 5) {
            assertFalse("Expected short-$i excluded from Top-40 footprint", includedIds.contains("short-$i"))
        }
    }
}
