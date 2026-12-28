// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.core.custom

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Android Batch 2 (`:core`) verification tests for F05 (Parking Location Engine) & F06 (Privacy Zone Masking Engine).
 * Uses strictly isolated synthetic coordinates and trips.
 */
class NextBatchPhase2CoreTests {

    // =========================================================================
    // F05: ParkingLocationCaptureEngine
    // =========================================================================

    @Test
    fun f05_rejectsNonTerminalTriggersStaleFixPoorAccuracyAndIndoorDrift() {
        val baseCandidate = ParkingCaptureCandidate(
            vehicleKey = "ninebot-m95c-01",
            vehicleName = "九号 M95c",
            latitude = 31.2304,
            longitude = 121.4737,
            horizontalAccuracyMeters = 8.0,
            capturedAt = 1_700_000_000.0,
            fixTimestamp = 1_699_999_995.0,
            tripId = "trip-1",
            tripDistanceMeters = 1200.0,
            tripDurationSec = 180.0,
            speedKmh = 0.5
        )

        // 1. Non-terminal triggers MUST be rejected
        for (nonTerminal in listOf(
            ParkingCaptureTrigger.TEMPORARY_DISCONNECT,
            ParkingCaptureTrigger.BRIEF_STOP,
            ParkingCaptureTrigger.APP_BACKGROUNDED
        )) {
            val dec = ParkingLocationCaptureEngine.evaluate(nonTerminal, baseCandidate)
            assertTrue("Trigger $nonTerminal must be rejected", dec is ParkingCaptureDecision.Rejected)
        }

        // 2. Missing / negative / excessive horizontal accuracy MUST be rejected
        assertTrue(
            ParkingLocationCaptureEngine.evaluate(
                ParkingCaptureTrigger.RIDE_ARCHIVED,
                baseCandidate.copy(horizontalAccuracyMeters = null)
            ) is ParkingCaptureDecision.Rejected
        )
        assertTrue(
            ParkingLocationCaptureEngine.evaluate(
                ParkingCaptureTrigger.RIDE_ARCHIVED,
                baseCandidate.copy(horizontalAccuracyMeters = -1.0)
            ) is ParkingCaptureDecision.Rejected
        )
        assertTrue(
            ParkingLocationCaptureEngine.evaluate(
                ParkingCaptureTrigger.RIDE_ARCHIVED,
                baseCandidate.copy(horizontalAccuracyMeters = 250.0)
            ) is ParkingCaptureDecision.Rejected
        )

        // 3. Stale fix (> maxFixAgeSec) MUST be rejected
        assertTrue(
            ParkingLocationCaptureEngine.evaluate(
                ParkingCaptureTrigger.IGNITION_POWER_OFF,
                baseCandidate.copy(fixTimestamp = baseCandidate.capturedAt - 300.0)
            ) is ParkingCaptureDecision.Rejected
        )

        // 4. Invalid (0,0) and NaN coordinates MUST be rejected
        assertTrue(
            ParkingLocationCaptureEngine.evaluate(
                ParkingCaptureTrigger.RIDE_ARCHIVED,
                baseCandidate.copy(latitude = 0.0, longitude = 0.0)
            ) is ParkingCaptureDecision.Rejected
        )
        assertTrue(
            ParkingLocationCaptureEngine.evaluate(
                ParkingCaptureTrigger.RIDE_ARCHIVED,
                baseCandidate.copy(latitude = Double.NaN)
            ) is ParkingCaptureDecision.Rejected
        )

        // 5. Stationary indoor GPS multipath drift jump (>= 60m in 5s at 0 km/h) MUST be rejected
        val driftPrev = ParkingCaptureFixSample(
            latitude = 31.2304,
            longitude = 121.4737,
            horizontalAccuracyMeters = 10.0,
            timestamp = baseCandidate.fixTimestamp - 5.0,
            speedKmh = 0.0
        )
        val driftDec = ParkingLocationCaptureEngine.evaluate(
            ParkingCaptureTrigger.IGNITION_POWER_OFF,
            baseCandidate.copy(
                latitude = 31.2312, // ~89m jump
                longitude = 121.4737,
                speedKmh = 0.0,
                previousSample = driftPrev
            )
        )
        assertEquals(
            ParkingCaptureDecision.Rejected(ParkingCaptureRejectionReason.INDOOR_DRIFT),
            driftDec
        )
    }

    @Test
    fun f05_acceptsTerminalTriggerSetsUncertaintyFlagAndComputesFinderMetricsAndAmapGcj02Uri() {
        val settings = ParkingLocationSettings(
            autoRecordEnabled = true,
            maxAcceptableAccuracyMeters = 100.0,
            uncertaintyThresholdMeters = 35.0
        )
        val candidate = ParkingCaptureCandidate(
            vehicleKey = "veh-e110l",
            vehicleName = "九号 E110L",
            latitude = 31.2304,
            longitude = 121.4737,
            horizontalAccuracyMeters = 50.0, // > 35m uncertainty threshold, <= 100m max acceptable
            capturedAt = 1_700_000_100.0,
            fixTimestamp = 1_700_000_098.0,
            tripId = "trip-park-1",
            tripDistanceMeters = 3500.0,
            tripDurationSec = 420.0,
            speedKmh = 0.0
        )
        val decision = ParkingLocationCaptureEngine.evaluate(
            trigger = ParkingCaptureTrigger.RIDE_ARCHIVED,
            candidate = candidate,
            settings = settings
        )
        assertTrue(decision is ParkingCaptureDecision.Accepted)
        val rec = (decision as ParkingCaptureDecision.Accepted).record
        assertEquals("VEH-E110L", rec.vehicleKey)
        assertEquals(ParkingLocationSource.RIDE_ARCHIVE_CONFIRMED, rec.source)
        assertTrue("Accuracy 50m > 35m must flag isUncertain", rec.isUncertain)

        // Finder metrics from ~111m south -> bearing ~0° (北)
        val metrics = ParkingLocationCaptureEngine.finderMetrics(
            fromLat = 31.2294,
            fromLon = 121.4737,
            toLat = rec.latitudeWGS84,
            toLon = rec.longitudeWGS84
        )
        assertNotNull(metrics)
        assertTrue(metrics!!.distanceMeters in 100.0..125.0)
        assertEquals("正北", metrics.cardinalDirection)

        // Amap URI uses GCJ-02 conversion for mainland China (must differ from raw WGS-84)
        val amapUri = ParkingLocationCaptureEngine.amapWalkingUri(rec)
        assertTrue(amapUri.startsWith("androidamap://route/plan/"))
        assertTrue(amapUri.contains("t=2")) // walking mode
        assertFalse("Mainland China Amap URI must apply GCJ-02 offset", amapUri.contains("dlat=31.230400"))

        val geoUri = ParkingLocationCaptureEngine.geoFallbackUri(rec)
        assertTrue(geoUri.startsWith("geo:"))
    }

    // =========================================================================
    // F06: PrivacyMaskingPolicy, Multi-Circle Splitting, Marker/Event/Parking Filtering & Fail-Closed
    // =========================================================================

    private fun buildLinearTrack(pointCount: Int = 50): List<RideAnalyticsTrackPoint> {
        // Straight line heading north from 31.2000 to ~31.2490 (~5.45 km total, ~111m per step)
        return (0 until pointCount).map { i ->
            RideAnalyticsTrackPoint(
                timestamp = 1_700_000_000.0 + i * 10.0,
                latitude = 31.2000 + i * 0.0010,
                longitude = 121.4700,
                altitudeMeters = 10.0,
                speedKmh = 36.0,
                powerWatts = 700.0
            )
        }
    }

    @Test
    fun f06_multiCircleStackedWithStartEnd300mSplitsTrackWithoutCrossingLineAndFiltersAssociatedEntities() {
        val pts = buildLinearTrack(50) // 31.2000 .. 31.2490
        // Custom privacy zone centered around midpoint 31.2250 with 500m radius + disabled zone at 31.2120
        val midZone = PrivacyZone(
            id = "zone-mid",
            name = "公司园区",
            centerLatitude = 31.2250,
            centerLongitude = 121.4700,
            radiusMeters = 500.0,
            isEnabled = true
        )
        val disabledZone = PrivacyZone(
            id = "zone-off",
            name = "停用区",
            centerLatitude = 31.2120,
            centerLongitude = 121.4700,
            radiusMeters = 500.0,
            isEnabled = false
        )
        val policy = PrivacyMaskingPolicy(
            maskStartEndRegion = true,
            startEndRadiusMeters = 300.0,
            customZones = listOf(midZone, disabledZone),
            isStorageHealthy = true
        )

        val result = RideSharePrivacyHelper.maskedSegments(pts, policy)
        assertFalse(result.blockedByStorageFailure)
        assertTrue(result.appliedStartEndMask)
        assertEquals(1, result.appliedCustomZoneCount)
        // Must split into at least 2 disjoint segments (before midZone and after midZone), NEVER connecting across midZone!
        assertEquals(2, result.segments.size)

        val allSurviving = result.segments.flatten()
        assertTrue(allSurviving.isNotEmpty())
        for (p in allSurviving) {
            assertFalse("Mid custom zone point leaked!", midZone.contains(p.latitude, p.longitude))
            assertTrue(
                "Start 300m point leaked!",
                RideAnalyticsGeoMath.haversineMeters(p.latitude, p.longitude, pts.first().latitude, pts.first().longitude) > 300.0
            )
            assertTrue(
                "End 300m point leaked!",
                RideAnalyticsGeoMath.haversineMeters(p.latitude, p.longitude, pts.last().latitude, pts.last().longitude) > 300.0
            )
        }
        // Disabled zone at 31.2120 must NOT mask points
        assertTrue(allSurviving.any { kotlin.math.abs(it.latitude - 31.2120) < 1e-5 })

        // Filter manual markers, events, and parking records
        val markers = listOf(
            TripManualMarker(id = "m-in-mid", tripId = "t1", timestamp = 100.0, kind = TripManualMarkerKind.GENERAL, latitude = 31.2250, longitude = 121.4700),
            TripManualMarker(id = "m-in-start", tripId = "t1", timestamp = 101.0, kind = TripManualMarkerKind.GENERAL, latitude = 31.2005, longitude = 121.4700),
            TripManualMarker(id = "m-safe", tripId = "t1", timestamp = 102.0, kind = TripManualMarkerKind.SCENIC, latitude = 31.2150, longitude = 121.4700)
        )
        val keptMarkers = RideSharePrivacyHelper.filterMarkers(markers, policy, tripPointsForStartEnd = pts)
        assertEquals(listOf("m-safe"), keptMarkers.map { it.id })

        val events = listOf(
            RideTimelineEvent(id = "e-in", category = RideTimelineEvent.Category.PEAK_POWER, title = "峰值", detail = "", timestamp = 100.0, elapsedSec = 10.0, latitude = 31.2250, longitude = 121.4700),
            RideTimelineEvent(id = "e-out", category = RideTimelineEvent.Category.PEAK_SPEED, title = "极速", detail = "", timestamp = 101.0, elapsedSec = 11.0, latitude = 31.2380, longitude = 121.4700)
        )
        val keptEvents = RideSharePrivacyHelper.filterEvents(events, policy, tripPointsForStartEnd = pts)
        assertEquals(listOf("e-out"), keptEvents.map { it.id })

        val parkingRecs = listOf(
            ParkingLocationRecord("v1", "车1", 31.2250, 121.4700, 10.0, 1000.0, ParkingLocationSource.RIDE_ARCHIVE_CONFIRMED, false),
            ParkingLocationRecord("v2", "车2", 31.2380, 121.4700, 10.0, 1000.0, ParkingLocationSource.RIDE_ARCHIVE_CONFIRMED, false)
        )
        val keptParking = RideSharePrivacyHelper.filterParkingRecords(parkingRecs, policy)
        assertEquals(listOf("v2"), keptParking.map { it.vehicleKey })
    }

    @Test
    fun f06_failClosedOnUnhealthyPrivacyStorageBlocksTrackMarkersEventsParkingAndPeriodicFootprints() {
        val pts = buildLinearTrack(20)
        val unhealthyPolicy = PrivacyMaskingPolicy(
            maskStartEndRegion = true,
            startEndRadiusMeters = 300.0,
            customZones = emptyList(),
            isStorageHealthy = false
        )
        val masked = RideSharePrivacyHelper.maskedSegments(pts, unhealthyPolicy)
        assertTrue(masked.blockedByStorageFailure)
        assertTrue("Unhealthy storage MUST fail-closed with empty segments", masked.segments.isEmpty())

        val markers = listOf(
            TripManualMarker(id = "m1", tripId = "t1", timestamp = 100.0, kind = TripManualMarkerKind.GENERAL, latitude = 31.2100, longitude = 121.4700)
        )
        assertTrue(RideSharePrivacyHelper.filterMarkers(markers, unhealthyPolicy, pts).isEmpty())

        val trip = RideAnalyticsTrip(
            summary = RideAnalyticsSummary(
                id = "t-periodic-fc",
                startedAt = 1_700_000_000.0,
                endedAt = 1_700_000_200.0,
                durationSec = 200.0,
                distanceKm = 2.0,
                avgSpeedKmh = 36.0,
                maxSpeedKmh = 40.0,
                consumedWh = 40.0,
                regenWh = 0.0,
                avgWhPerKm = 20.0,
                peakPowerWatts = 800.0,
                peakRegenWatts = 0.0,
                maxCellDeltaMv = null,
                archiveReason = "manual"
            ),
            trackPoints = pts
        )
        val periodic = RidePeriodicReportEngine.generateReport(
            trips = listOf(trip),
            periodKey = RideReportPeriodKey(RideReportPeriodKind.MONTH, 2023, 11),
            privacyPolicy = unhealthyPolicy,
            referenceTimestampSec = 1_700_000_200.0
        )
        assertTrue(
            "Periodic footprint tracks MUST fail-closed when privacy storage is unhealthy",
            periodic.footprint.tracks.isEmpty()
        )
    }
}
