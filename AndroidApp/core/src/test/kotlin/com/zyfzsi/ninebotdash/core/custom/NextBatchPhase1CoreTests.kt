// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.core.custom

import com.zyfzsi.ninebotdash.core.navigation.NavigationHUDState
import com.zyfzsi.ninebotdash.core.navigation.NavigationStatus
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.abs

class NextBatchPhase1CoreTests {

    private fun buildSteadyTrip(
        id: String,
        startTs: Double = 1_760_000_000.0,
        segments: List<Triple<Int, Double, Double>>, // (durationSec, speedKmh, powerWatts)
        altitudeStart: Double = 10.0,
        altitudeSlopePerSec: Double = 0.0,
        validGps: Boolean = true,
        updatedAt: Double? = null
    ): RideAnalyticsTrip {
        val pts = mutableListOf<RideAnalyticsTrackPoint>()
        var t = startTs
        var alt = altitudeStart
        var lat = 31.2300
        var lon = 121.4700
        var totalDistKm = 0.0
        var totalConsumedWh = 0.0
        var maxSpd = 0.0

        for ((durSec, spd, pwr) in segments) {
            for (s in 0 until durSec) {
                pts.add(
                    RideAnalyticsTrackPoint(
                        timestamp = t,
                        latitude = if (validGps) lat else 0.0,
                        longitude = if (validGps) lon else 0.0,
                        altitudeMeters = if (validGps) alt else 0.0,
                        speedKmh = spd,
                        powerWatts = pwr,
                        voltageV = 72.0 - (t - startTs) * 0.005,
                        currentA = -(pwr / 72.0),
                        socPercent = (90 - ((t - startTs) / 60.0).toInt()).coerceIn(10, 100),
                        cellDeltaMv = 18
                    )
                )
                if (s > 0) {
                    totalDistKm += spd / 3600.0
                    if (pwr > 15.0) totalConsumedWh += pwr / 3600.0
                }
                if (spd > maxSpd) maxSpd = spd
                t += 1.0
                alt += altitudeSlopePerSec
                lat += 0.00005
                lon += 0.00005
            }
        }
        val endTs = pts.lastOrNull()?.timestamp ?: startTs
        val dur = (endTs - startTs).coerceAtLeast(1.0)
        val summary = RideAnalyticsSummary(
            id = id,
            startedAt = startTs,
            endedAt = endTs,
            durationSec = dur,
            distanceKm = totalDistKm,
            avgSpeedKmh = totalDistKm / (dur / 3600.0),
            maxSpeedKmh = maxSpd,
            consumedWh = totalConsumedWh,
            regenWh = 0.0,
            avgWhPerKm = if (totalDistKm > 0.05) totalConsumedWh / totalDistKm else null,
            peakPowerWatts = segments.maxOfOrNull { it.third } ?: 0.0,
            peakRegenWatts = 0.0,
            maxCellDeltaMv = 18,
            archiveReason = "manual",
            updatedAt = updatedAt ?: endTs
        )
        return RideAnalyticsTrip(summary = summary, trackPoints = pts)
    }

    // =========================================================================
    // F01: EcoSpeedAnalyticsEngine & EcoSpeedAnalyticsCache
    // =========================================================================

    @Test
    fun f01_ecoSpeedOptimalBinSteepRiseAndRecommendationWithSpeedLimit() {
        // 22.5 km/h @ 450W => 20.0 Wh/km (bin 20-25, idx=3)
        // 32.5 km/h @ 780W => 24.0 Wh/km (bin 30-35, idx=5)
        // 42.5 km/h @ 1445W => 34.0 Wh/km (bin 40-45, idx=7 -> steep rise!)
        val trip = buildSteadyTrip(
            id = "eco-trip-1",
            segments = listOf(
                Triple(200, 22.5, 450.0),
                Triple(160, 32.5, 780.0),
                Triple(120, 42.5, 1445.0)
            ),
            altitudeStart = 12.0,
            altitudeSlopePerSec = 0.0 // flat
        )

        val report = EcoSpeedAnalyticsEngine.analyze(listOf(trip))
        assertNull("Should have sufficient data", report.insufficientDataReason)
        assertFalse(report.hasMixedProfiles)
        assertTrue("Flat curve should be selected when >=2 credible flat bins exist", report.usesFlatMainCurve)

        val opt = report.optimalBin
        assertNotNull(opt)
        assertEquals(20.0, opt!!.minSpeedKmh, 1e-6)
        assertEquals(25.0, opt.maxSpeedKmh!!, 1e-6)
        assertEquals(20.0, opt.avgWhPerKm!!, 0.2)
        assertTrue(opt.confidence.isCredible)

        // Steep rise detected at 40 km/h bin (34 Wh/km vs 24 Wh/km = +41.7% & +10 Wh/km)
        assertNotNull(report.steepRiseStartSpeedKmh)
        assertEquals(40.0, report.steepRiseStartSpeedKmh!!, 1e-6)

        // Recommendation for budget <= 26 Wh/km without speed limit
        val rec = report.recommendEcoSpeedRange(targetMaxWhPerKm = 26.0, speedLimitKmh = null)
        assertNotNull(rec)
        assertEquals(20.0, rec!!.minSpeedKmh, 1e-6)
        assertEquals(25.0, rec.maxSpeedKmh, 1e-6)
        assertFalse(rec.isClampedBySpeedLimit)

        // Recommendation clamped by road speed limit 23 km/h
        val clamped = report.recommendEcoSpeedRange(targetMaxWhPerKm = 26.0, speedLimitKmh = 23.0)
        assertNotNull(clamped)
        assertEquals(23.0, clamped!!.maxSpeedKmh, 1e-6)
        assertTrue(clamped.isClampedBySpeedLimit)

        // Impossible budget below all observed bins -> returns null (never extrapolates)
        assertNull(report.recommendEcoSpeedRange(targetMaxWhPerKm = 12.0))
    }

    @Test
    fun f01_mixedVehicleOrBatteryProfilesAreIsolatedAndNeverBlended() {
        val tripA = buildSteadyTrip(id = "veh-a", segments = listOf(Triple(150, 22.5, 450.0)))
        val tripB = buildSteadyTrip(id = "veh-b", segments = listOf(Triple(150, 32.5, 975.0)))
        val meta = mapOf(
            "veh-a" to RideTripSidecarMetadata(vehicleSnapshotName = "M95c", batterySnapshotLabel = "72V50Ah"),
            "veh-b" to RideTripSidecarMetadata(vehicleSnapshotName = "E300P", batterySnapshotLabel = "72V80Ah")
        )

        val unfiltered = EcoSpeedAnalyticsEngine.analyze(listOf(tripA, tripB), metadataByTripId = meta)
        assertTrue(unfiltered.hasMixedProfiles)
        assertEquals(2, unfiltered.detectedProfiles.size)
        assertEquals(EcoSpeedInsufficientDataReason.MIXED_VEHICLE_OR_BATTERY_PROFILES, unfiltered.insufficientDataReason)
        assertNull(unfiltered.optimalBin)
        assertNull(unfiltered.recommendEcoSpeedRange(targetMaxWhPerKm = 50.0))

        // Filtering to M95c succeeds cleanly
        val filtered = EcoSpeedAnalyticsEngine.analyze(
            trips = listOf(tripA, tripB),
            metadataByTripId = meta,
            filter = EcoSpeedFilter(vehicleSnapshotName = "M95c")
        )
        assertFalse(filtered.hasMixedProfiles)
        assertNull(filtered.insufficientDataReason)
        assertEquals(1, filtered.analyzedTripCount)
        assertEquals(20.0, filtered.optimalBin!!.avgWhPerKm!!, 0.2)
    }

    @Test
    fun f01_cacheInvalidatesOnConfigChangeSidecarChangeUpdatedAtAndDeletion() {
        val cache = EcoSpeedAnalyticsCache()
        val trip1 = buildSteadyTrip(id = "t1", segments = listOf(Triple(150, 22.5, 450.0)), updatedAt = 1000.0)
        val trip2 = buildSteadyTrip(id = "t2", segments = listOf(Triple(150, 32.5, 975.0)), updatedAt = 1000.0)

        val r1 = cache.analyze(listOf(trip1, trip2), storeMutationRevision = 1L)
        assertEquals(2, cache.cachedTripCount)
        assertEquals(2, r1.analyzedTripCount)

        // Delete trip2 -> cache prunes deleted entry
        val r2 = cache.analyze(listOf(trip1), storeMutationRevision = 2L)
        assertEquals(1, cache.cachedTripCount)
        assertEquals(1, r2.analyzedTripCount)

        // Change config -> recomputes cleanly
        val strictCfg = EcoSpeedAnalysisConfig(lowConfidenceMinDistanceKm = 50.0)
        val r3 = cache.analyze(listOf(trip1), storeMutationRevision = 2L, config = strictCfg)
        assertEquals(EcoSpeedInsufficientDataReason.INSUFFICIENT_STEADY_SAMPLES, r3.insufficientDataReason)

        // Sidecar metadata change -> profile signature updates
        val meta1 = mapOf("t1" to RideTripSidecarMetadata(vehicleSnapshotName = "M95c"))
        val r4 = cache.analyze(listOf(trip1), storeMutationRevision = 3L, metadataByTripId = meta1)
        assertEquals("M95c", r4.detectedProfiles.first().vehicleName)
    }

    // =========================================================================
    // F02: NavigationTargetSocSolver, Smoother & Global Overlay
    // =========================================================================

    @Test
    fun f02_targetSocSolverAllFiveStatusesAndEcoSpeedCoupling() {
        // 72V 50Ah = 3600 Wh pack; 80% SOC => 2880 Wh remaining
        val battery = LiveBatteryEnergyInput(
            bmsConnected = true,
            bmsIsFresh = true,
            bmsSocPercent = 80,
            bmsRemainingAh = 40.0,
            bmsDesignAh = 50.0,
            bmsNominalVoltageV = 72.0
        )
        val baseline = HistoricalEnergyBaseline(
            scope = NavigationEnergyBaselineScope.EXACT_UUID,
            weightedWhPerKm = 30.0,
            p25WhPerKm = 28.0,
            p75WhPerKm = 32.0,
            sampleTripCount = 4,
            sampleDistanceKm = 25.0
        )
        val ecoTrip = buildSteadyTrip(
            id = "eco-for-f02",
            segments = listOf(
                Triple(200, 22.5, 450.0), // 20 Wh/km
                Triple(160, 32.5, 780.0)  // 24 Wh/km
            )
        )
        val ecoReport = EcoSpeedAnalyticsEngine.analyze(listOf(ecoTrip))

        // 1. NORMAL: target 20% (720 Wh reserve -> 2160 Wh available), 40 km => allowed 54 Wh/km vs actual 30 Wh/km
        val evNormal = NavigationTargetSocSolver.solve(
            battery = battery,
            liveEnergy = LiveEnergyConsumptionInput(),
            baseline = baseline,
            prediction = null,
            targetArrivalSocPercent = 20.0,
            remainingDistanceMeters = 40_000.0,
            ecoSpeedReport = ecoReport
        )
        assertEquals(NavigationTargetSocStatus.NORMAL, evNormal.status)
        assertEquals(54.0, evNormal.allowedWhPerKm!!, 0.1)
        assertNotNull(evNormal.suggestedEcoSpeedRange)

        // 2. NEAR_BUDGET: target 20% (2160 Wh available), 68 km => allowed 31.76 Wh/km vs actual 30 Wh/km (usage 94.4% >= 90%)
        val evNear = NavigationTargetSocSolver.solve(
            battery = battery,
            liveEnergy = LiveEnergyConsumptionInput(),
            baseline = baseline,
            prediction = null,
            targetArrivalSocPercent = 20.0,
            remainingDistanceMeters = 68_000.0,
            ecoSpeedReport = ecoReport
        )
        assertEquals(NavigationTargetSocStatus.NEAR_BUDGET, evNear.status)

        // 3. OVER_BUDGET: target 20% (2160 Wh available), 90 km => allowed 24.0 Wh/km vs actual 30 Wh/km
        val evOver = NavigationTargetSocSolver.solve(
            battery = battery,
            liveEnergy = LiveEnergyConsumptionInput(),
            baseline = baseline,
            prediction = null,
            targetArrivalSocPercent = 20.0,
            remainingDistanceMeters = 90_000.0,
            ecoSpeedReport = ecoReport
        )
        assertEquals(NavigationTargetSocStatus.OVER_BUDGET, evOver.status)
        assertEquals(24.0, evOver.allowedWhPerKm!!, 0.1)
        assertTrue(evOver.budgetDeltaWhPerKm!! > 5.0)
        // Eco speed range should suggest observed bin <= 24 Wh/km
        assertNotNull(evOver.suggestedEcoSpeedRange)

        // 4a. UNREACHABLE: current SOC (80%) <= target SOC (85%)
        val evUnreachSoc = NavigationTargetSocSolver.solve(
            battery = battery,
            liveEnergy = LiveEnergyConsumptionInput(),
            baseline = baseline,
            prediction = null,
            targetArrivalSocPercent = 85.0,
            remainingDistanceMeters = 10_000.0
        )
        assertEquals(NavigationTargetSocStatus.UNREACHABLE, evUnreachSoc.status)

        // 4b. UNREACHABLE: physical lower bound (2160 Wh / 300 km = 7.2 Wh/km < 8.0 Wh/km)
        val evUnreachPhys = NavigationTargetSocSolver.solve(
            battery = battery,
            liveEnergy = LiveEnergyConsumptionInput(),
            baseline = baseline,
            prediction = null,
            targetArrivalSocPercent = 20.0,
            remainingDistanceMeters = 300_000.0
        )
        assertEquals(NavigationTargetSocStatus.UNREACHABLE, evUnreachPhys.status)

        // 5. INSUFFICIENT_DATA: demo mode
        val evDemo = NavigationTargetSocSolver.solve(
            battery = battery.copy(isDemoOrPreview = true),
            liveEnergy = LiveEnergyConsumptionInput(),
            baseline = baseline,
            prediction = null,
            targetArrivalSocPercent = 20.0,
            remainingDistanceMeters = 10_000.0
        )
        assertEquals(NavigationTargetSocStatus.INSUFFICIENT_DATA, evDemo.status)
    }

    @Test
    fun f02_smootherThrottleHysteresisAndOverlayWiring() {
        val battery = LiveBatteryEnergyInput(
            bmsConnected = true,
            bmsIsFresh = true,
            bmsSocPercent = 80,
            bmsRemainingAh = 40.0,
            bmsDesignAh = 50.0,
            bmsNominalVoltageV = 72.0
        )
        val baseline = HistoricalEnergyBaseline(
            scope = NavigationEnergyBaselineScope.EXACT_UUID,
            weightedWhPerKm = 30.0,
            sampleTripCount = 4,
            sampleDistanceKm = 20.0
        )
        val smoother = NavigationTargetSocSmoother()

        // First evaluation at t=100s -> NORMAL
        val e1 = smoother.update(
            contextRevision = 1L,
            routeKey = "route-A",
            uptimeSec = 100.0,
            isRerouting = false,
            battery = battery,
            liveEnergy = LiveEnergyConsumptionInput(),
            baseline = baseline,
            prediction = null,
            targetArrivalSocPercent = 20.0,
            remainingDistanceMeters = 60_000.0
        )
        assertEquals(NavigationTargetSocStatus.NORMAL, e1.status)

        // Within 2s throttle & <50m delta -> returns cached evaluation immediately
        val eThrottled = smoother.update(
            contextRevision = 1L,
            routeKey = "route-A",
            uptimeSec = 100.5,
            isRerouting = false,
            battery = battery,
            liveEnergy = LiveEnergyConsumptionInput(),
            baseline = baseline,
            prediction = null,
            targetArrivalSocPercent = 20.0,
            remainingDistanceMeters = 59_980.0
        )
        assertEquals(e1, eThrottled)

        // Target SOC changed -> resets immediately even within 2s
        val eTargetChanged = smoother.update(
            contextRevision = 1L,
            routeKey = "route-A",
            uptimeSec = 100.8,
            isRerouting = false,
            battery = battery,
            liveEnergy = LiveEnergyConsumptionInput(),
            baseline = baseline,
            prediction = null,
            targetArrivalSocPercent = 85.0,
            remainingDistanceMeters = 59_980.0
        )
        assertEquals(NavigationTargetSocStatus.UNREACHABLE, eTargetChanged.status)

        // Global overlay pill layout & evaluation
        GlobalNavigationEnergyOverlay.resetNavigationSessionBaseline()
        GlobalNavigationEnergyOverlay.isEnabled = true
        GlobalNavigationEnergyOverlay.cachedBaseline = baseline
        GlobalNavigationTargetSocOverlay.isEnabled = true
        GlobalNavigationTargetSocOverlay.targetArrivalSocPercent = 20.0

        val overlay = NavigationEnergyOverlayState()
        val hud = NavigationHUDState(
            status = NavigationStatus.NAVIGATING,
            destinationName = "世纪公园",
            remainingDistanceMeters = 15_000.0
        )
        val pred = overlay.evaluatePrediction(hud, battery, LiveEnergyConsumptionInput(), 200.0)
        assertNotNull(pred)
        val eval = overlay.evaluateTargetSoc(hud, battery, LiveEnergyConsumptionInput(), pred, 200.0)
        assertNotNull(eval)
        assertEquals(NavigationTargetSocStatus.NORMAL, eval!!.status)
        assertNotNull(eval.compactDashboardHint)

        val pill = GlobalNavigationTargetSocOverlay.compactPillText(eval)
        assertTrue(pill.text.isNotEmpty())

        GlobalNavigationTargetSocOverlay.reset()
        GlobalNavigationEnergyOverlay.resetNavigationSessionBaseline()
    }

    // =========================================================================
    // F03: TripRangeSelectionEngine & TripRangePrefixIndex + F04 Timeline Merge
    // =========================================================================

    @Test
    fun f03_rangeSelectionHonorsRecordedSegmentBreakWithinInterpolationWindow() {
        val trip = buildSteadyTrip(
            id = "range-short-break",
            startTs = 1_000.0,
            segments = listOf(Triple(11, 36.0, 720.0))
        ).copy(segmentStartIndices = setOf(0, 5))

        val report = TripRangeSelectionEngine.analyze(trip, 1_002.0, 1_008.0)
        assertEquals(2, report.dataQuality.segmentCount)
        assertEquals(1.0, report.betweenSegmentStopDurationSec, 1e-6)
        assertEquals(0.05, report.distanceKm, 1e-6)
        assertEquals(1.0, report.consumedWh, 1e-6)

        val gap = TripRangeSelectionEngine.analyze(trip, 1_004.25, 1_004.75)
        assertEquals(0, gap.dataQuality.pointCount)
    }

    @Test
    fun f03_rangeSelectionExactMetricsSwapClampAndPrefixPreviewConsistency() {
        // 100s at 36 km/h (10 m/s -> 1.0 km total) @ 720W (20 Wh total -> 20 Wh/km)
        val trip = buildSteadyTrip(
            id = "range-trip-1",
            startTs = 1_000.0,
            segments = listOf(Triple(101, 36.0, 720.0))
        )

        // Select middle [1020, 1080] (60s -> 0.6 km, 12 Wh, 20 Wh/km)
        val report = TripRangeSelectionEngine.analyze(trip, startTimestamp = 1_020.0, endTimestamp = 1_080.0)
        assertEquals(60.0, report.elapsedDurationSec, 1e-6)
        assertEquals(0.6, report.distanceKm, 0.01)
        assertEquals(12.0, report.consumedWh, 0.2)
        assertEquals(20.0, report.avgWhPerKm!!, 0.3)
        assertFalse(report.selection.wasSwapped)
        assertFalse(report.selection.wasClamped)
        assertNull("TrackPoint has no batteryTempC -> must never fabricate", report.startBatteryTempC)

        // Quick preview matches full analyze
        val prefix = TripRangeSelectionEngine.buildPrefixIndex(trip)
        val preview = prefix.quickPreview(1_020.0, 1_080.0)
        assertEquals(report.distanceKm, preview.distanceKm, 1e-4)
        assertEquals(report.consumedWh, preview.consumedWh, 1e-4)
        assertEquals(report.avgWhPerKm!!, preview.avgWhPerKm!!, 0.05)

        // Reversed & out-of-bounds timestamps auto-swap and clamp
        val swapped = TripRangeSelectionEngine.analyze(trip, startTimestamp = 2_000.0, endTimestamp = 500.0)
        assertTrue(swapped.selection.wasSwapped)
        assertTrue(swapped.selection.wasClamped)
        assertEquals(1_000.0, swapped.startTimestamp, 1e-6)
        assertEquals(1_100.0, swapped.endTimestamp, 1e-6)
    }

    @Test
    fun f03_gapAndMultiSegmentBoundaryNeverFabricatesDistanceOrEnergy() {
        // Segment 1: t=1000..1020 (20s @ 36 km/h, 720W -> 0.2 km, 4 Wh)
        // Explicit segment break: 600s pause!
        // Segment 2: t=1620..1640 (20s @ 36 km/h, 720W -> 0.2 km, 4 Wh)
        val pts = mutableListOf<RideAnalyticsTrackPoint>()
        for (i in 0..20) {
            pts.add(
                RideAnalyticsTrackPoint(
                    timestamp = 1_000.0 + i,
                    latitude = 31.23 + i * 0.0001,
                    longitude = 121.47,
                    altitudeMeters = 10.0,
                    speedKmh = 36.0,
                    powerWatts = 720.0
                )
            )
        }
        for (i in 0..20) {
            pts.add(
                RideAnalyticsTrackPoint(
                    timestamp = 1_620.0 + i,
                    latitude = 31.24 + i * 0.0001,
                    longitude = 121.48,
                    altitudeMeters = 10.0,
                    speedKmh = 36.0,
                    powerWatts = 720.0
                )
            )
        }
        val summary = RideAnalyticsSummary(
            id = "merged-trip",
            startedAt = 1_000.0,
            endedAt = 1_640.0,
            durationSec = 640.0,
            distanceKm = 0.4,
            avgSpeedKmh = 2.25,
            maxSpeedKmh = 36.0,
            consumedWh = 8.0,
            regenWh = 0.0,
            avgWhPerKm = 20.0,
            peakPowerWatts = 720.0,
            peakRegenWatts = 0.0,
            maxCellDeltaMv = null,
            archiveReason = "manual"
        )
        val trip = RideAnalyticsTrip(summary = summary, trackPoints = pts)
        val segs = listOf(
            TripRangeSegmentBoundary(pointStartIndex = 0, pointCount = 21, sourceTripId = "src-1"),
            TripRangeSegmentBoundary(pointStartIndex = 21, pointCount = 21, sourceTripId = "src-2")
        )

        val report = TripRangeSelectionEngine.analyze(trip, 1_000.0, 1_640.0, segments = segs)
        assertTrue(report.dataQuality.crossesSegmentBoundary)
        assertEquals(2, report.dataQuality.segmentCount)
        assertEquals(0.4, report.distanceKm, 0.01)
        assertEquals(8.0, report.consumedWh, 0.1)
        assertEquals(600.0, report.betweenSegmentStopDurationSec, 1e-6)
        assertEquals(40.0, report.movingDurationSec, 0.5)

        // Selecting purely inside the 600s segment gap (t=1200..1400) must NOT interpolate!
        val insideGap = TripRangeSelectionEngine.analyze(trip, 1_200.0, 1_400.0, segments = segs)
        assertEquals(0.0, insideGap.distanceKm, 1e-6)
        assertEquals(0.0, insideGap.consumedWh, 1e-6)
    }

    @Test
    fun f03AndF04_manualMarkersMergeIntoRangeTimelineAndDualMarkerRangeHelper() {
        val trip = buildSteadyTrip(
            id = "marker-range-trip",
            startTs = 2_000.0,
            segments = listOf(Triple(120, 36.0, 720.0)),
            validGps = false // verify no-GPS trip still works cleanly!
        )
        val m1 = TripManualMarker(
            id = "m-1",
            tripId = "marker-range-trip",
            timestamp = 2_020.0,
            kind = TripManualMarkerKind.TEST_START,
            note = "开始爬坡"
        )
        val m2 = TripManualMarker(
            id = "m-2",
            tripId = "marker-range-trip",
            timestamp = 2_080.0,
            kind = TripManualMarkerKind.TEST_END,
            note = "坡顶休息"
        )
        val mOutside = TripManualMarker(
            id = "m-3",
            tripId = "marker-range-trip",
            timestamp = 2_110.0,
            kind = TripManualMarkerKind.SCENIC
        )

        val rangePair = TripManualMarker.rangeFromMarkers(m2, m1) // intentionally reversed order
        assertNotNull(rangePair)
        assertEquals(2_020.0, rangePair!!.first, 1e-6)
        assertEquals(2_080.0, rangePair.second, 1e-6)

        val report = TripRangeSelectionEngine.analyze(
            trip = trip,
            startTimestamp = rangePair.first,
            endTimestamp = rangePair.second,
            manualMarkers = listOf(m1, m2, mOutside)
        )
        assertEquals(0.0, report.dataQuality.validGpsRatio, 1e-6)
        assertEquals(0.6, report.distanceKm, 0.02)
        assertEquals(2, report.manualMarkers.size)
        assertEquals(listOf("m-1", "m-2"), report.manualMarkers.map { it.id })

        val manualTimelineEvents = report.timelineEvents.filter { it.category == RideTimelineEvent.Category.MANUAL_MARKER }
        assertEquals(2, manualTimelineEvents.size)
        assertTrue(manualTimelineEvents[0].title.contains(TripManualMarkerKind.TEST_START.displayName))
        assertTrue(manualTimelineEvents[0].detail.contains("开始爬坡"))
    }

    // =========================================================================
    // QA Regression: F02 Cross-Platform Parity (Live Rolling > Fused Prediction)
    // =========================================================================

    @Test
    fun f02_qaParity_liveRollingExceedsAllowedReportsOverBudgetEvenWhenFusedIsLower() {
        // Exact QA counterexample:
        // Battery 50% of 1000Wh = 500Wh; target 20% = 200Wh -> available 300Wh over 15km -> allowed = 20 Wh/km.
        // Live rolling actual = 25 Wh/km (valid window 1.2 km >= 0.3 km), fused prediction = 16 Wh/km,
        // predictedArrivalSoc = 25% (5% above target 20%).
        // Both iOS (Swift:215) and Android MUST prefer credible live rolling (25 Wh/km) and report OVER_BUDGET!
        val battery = LiveBatteryEnergyInput(
            bmsConnected = true,
            bmsIsFresh = true,
            bmsSocPercent = 50,
            bmsRemainingAh = 10.0,
            bmsDesignAh = 20.0,
            bmsNominalVoltageV = 50.0,
            confirmedProfilePackWh = 1000.0
        )
        val liveOverBudget = LiveEnergyConsumptionInput(
            rollingWhPerKm = 25.0,
            rollingWindowKm = 1.2
        )
        val baseline = HistoricalEnergyBaseline(
            scope = NavigationEnergyBaselineScope.EXACT_UUID,
            weightedWhPerKm = 16.0,
            sampleTripCount = 10,
            sampleDistanceKm = 120.0
        )
        val fusedPrediction = NavigationEnergyPrediction(
            isAvailable = true,
            isArrived = false,
            unavailableReason = null,
            confidence = NavigationEnergyConfidence.HIGH,
            batterySource = NavigationEnergyBatterySource.YANYANG_BMS_AH,
            baselineScope = NavigationEnergyBaselineScope.EXACT_UUID,
            currentSocPercent = 50.0,
            currentRemainingWh = 500.0,
            packTotalWh = 1000.0,
            effectiveWhPerKm = 16.0,
            liveBlendWeight = 0.25,
            routeAdjustmentFactor = 1.0,
            remainingDistanceKm = 15.0,
            estimatedConsumptionWh = 240.0,
            arrivalSocPercent = 25.0,
            arrivalSocLowPercent = 22.0,
            arrivalSocHighPercent = 28.0,
            arrivalRemainingWh = 250.0,
            canReachDestination = true,
            shortfallWh = null,
            shortfallKm = null,
            roundTripDistanceKm = 30.0,
            roundTripEstimatedConsumptionWh = 480.0,
            roundTripArrivalSocPercent = 2.0,
            roundTripArrivalRemainingWh = 20.0,
            canCompleteRoundTrip = true,
            roundTripEstimatedByDoubleRemaining = false,
            roundTripMode = NavigationRoundTripMode.EXACT_INITIAL_ROUTE,
            roundTripNotice = null,
            notices = emptyList()
        )
        val eval = NavigationTargetSocSolver.solve(
            battery = battery,
            liveEnergy = liveOverBudget,
            baseline = baseline,
            prediction = fusedPrediction,
            targetArrivalSocPercent = 20.0,
            remainingDistanceMeters = 15_000.0
        )
        assertEquals(NavigationTargetSocStatus.OVER_BUDGET, eval.status)
        assertEquals(20.0, eval.allowedWhPerKm!!, 1e-3)
        assertEquals(25.0, eval.recentActualWhPerKm!!, 1e-3)
        assertEquals(5.0, eval.budgetDeltaWhPerKm!!, 1e-3)
        val pill = GlobalNavigationTargetSocOverlay.compactPillText(eval)
        assertEquals(NavigationEnergyOverlayState.PillTone.WARNING, pill.tone)

        // Also test with real NavigationEnergyPredictor.predict() fused output
        val realFusedPred = NavigationEnergyPredictor.predict(
            battery = battery,
            liveEnergy = liveOverBudget,
            baseline = baseline,
            target = NavigationRouteEnergyTarget(
                isNavigating = true,
                remainingDistanceMeters = 15_000.0,
                routeTotalDistanceMeters = 15_000.0
            )
        )
        assertTrue(realFusedPred.isAvailable)
        val evalWithRealFused = NavigationTargetSocSolver.solve(
            battery = battery,
            liveEnergy = liveOverBudget,
            baseline = baseline,
            prediction = realFusedPred,
            targetArrivalSocPercent = 20.0,
            remainingDistanceMeters = 15_000.0
        )
        assertEquals(NavigationTargetSocStatus.OVER_BUDGET, evalWithRealFused.status)
        assertEquals(25.0, evalWithRealFused.recentActualWhPerKm!!, 1e-3)

        // When live rolling window is insufficient (< minLiveWindowKmForBlend), fall back to fused 16 Wh/km -> NORMAL
        val evalFallback = NavigationTargetSocSolver.solve(
            battery = battery,
            liveEnergy = LiveEnergyConsumptionInput(rollingWhPerKm = 25.0, rollingWindowKm = 0.05),
            baseline = baseline,
            prediction = fusedPrediction,
            targetArrivalSocPercent = 20.0,
            remainingDistanceMeters = 15_000.0
        )
        assertEquals(NavigationTargetSocStatus.NORMAL, evalFallback.status)
        assertEquals(16.0, evalFallback.recentActualWhPerKm!!, 1e-3)

        // Boundary: predictedArrivalSoc within nearBudgetSocMarginPercent (22% vs target 20% = 2% <= 3%) -> NEAR_BUDGET
        val nearPred = fusedPrediction.copy(arrivalSocPercent = 22.0, effectiveWhPerKm = 16.0)
        val evalNear = NavigationTargetSocSolver.solve(
            battery = battery,
            liveEnergy = LiveEnergyConsumptionInput(),
            baseline = baseline,
            prediction = nearPred,
            targetArrivalSocPercent = 20.0,
            remainingDistanceMeters = 15_000.0
        )
        assertEquals(NavigationTargetSocStatus.NEAR_BUDGET, evalNear.status)

        // Boundary: predictedArrivalSoc strictly below target (19% < 20%) even if rate is under -> OVER_BUDGET
        val underTargetPred = fusedPrediction.copy(arrivalSocPercent = 19.0, effectiveWhPerKm = 16.0)
        val evalUnderTarget = NavigationTargetSocSolver.solve(
            battery = battery,
            liveEnergy = LiveEnergyConsumptionInput(),
            baseline = baseline,
            prediction = underTargetPred,
            targetArrivalSocPercent = 20.0,
            remainingDistanceMeters = 15_000.0
        )
        assertEquals(NavigationTargetSocStatus.OVER_BUDGET, evalUnderTarget.status)
    }

    // =========================================================================
    // QA Regression: F01 Exact Signature Isolation (Same Vehicle, Capacity-Only Diff) + Time Window
    // =========================================================================

    @Test
    fun f01_qaParity_sameVehicleDifferentCapacityWithoutUuidOrLabelIsIsolatedByFullSignatureAndTimeWindow() {
        val nowSec = 100_000_000.0
        val recentTripSmallBat = buildSteadyTrip(
            id = "veh-small-recent",
            startTs = nowSec - 10 * 86_400.0, // 10 days ago
            segments = listOf(Triple(120, 27.0, 540.0)) // 20 Wh/km
        )
        val recentTripBigBat = buildSteadyTrip(
            id = "veh-big-recent",
            startTs = nowSec - 20 * 86_400.0, // 20 days ago
            segments = listOf(Triple(120, 27.0, 810.0)) // 30 Wh/km
        )
        val oldTripSmallBat = buildSteadyTrip(
            id = "veh-small-old",
            startTs = nowSec - 120 * 86_400.0, // 120 days ago (outside 90d window)
            segments = listOf(Triple(120, 27.0, 405.0)) // 15 Wh/km
        )
        val defaultMetaTrip = buildSteadyTrip(
            id = "veh-default-meta",
            startTs = nowSec - 5 * 86_400.0,
            segments = listOf(Triple(120, 27.0, 675.0)) // 25 Wh/km
        )

        val metaSmall = RideTripSidecarMetadata(
            vehicleSnapshotName = "九号 E110L",
            batteryDeviceUUID = null,
            batterySnapshotLabel = null,
            batteryNominalWh = 2400.0
        )
        val metaBig = RideTripSidecarMetadata(
            vehicleSnapshotName = "九号 E110L",
            batteryDeviceUUID = null,
            batterySnapshotLabel = null,
            batteryNominalWh = 3600.0
        )
        val metaMap = mapOf(
            recentTripSmallBat.id to metaSmall,
            recentTripBigBat.id to metaBig,
            oldTripSmallBat.id to metaSmall
        )

        val allTrips = listOf(recentTripSmallBat, recentTripBigBat, oldTripSmallBat, defaultMetaTrip)

        // 1. Filtering by vehicleSnapshotName alone STILL mixes 2400Wh and 3600Wh -> MUST flag hasMixedProfiles = true!
        val vehOnlyReport = EcoSpeedAnalyticsEngine.analyze(
            trips = allTrips,
            metadataByTripId = metaMap,
            filter = EcoSpeedFilter(vehicleSnapshotName = "九号 E110L")
        )
        assertTrue(vehOnlyReport.hasMixedProfiles)
        assertEquals(2, vehOnlyReport.detectedProfiles.size)

        // 2. Default/untagged trips have their own isolated signature distinct from named vehicle packs
        val defaultSig = EcoSpeedAnalyticsEngine.profileSignature(null)
        val smallSig = EcoSpeedAnalyticsEngine.profileSignature(metaSmall)
        val bigSig = EcoSpeedAnalyticsEngine.profileSignature(metaBig)
        assertTrue(smallSig != bigSig)
        assertTrue(defaultSig != smallSig)

        val isolatedDefault = EcoSpeedAnalyticsEngine.analyze(
            trips = allTrips,
            metadataByTripId = metaMap,
            filter = EcoSpeedFilter(profileSignature = defaultSig)
        )
        assertFalse(isolatedDefault.hasMixedProfiles)
        assertEquals(1, isolatedDefault.analyzedTripCount)
        assertEquals(25.0, isolatedDefault.mainBins.first { it.minSpeedKmh == 25.0 }.avgWhPerKm!!, 0.5)

        // 3. Filtering by exact profileSignature + 90-day time window isolates ONLY recentTripSmallBat (20 Wh/km)
        val isolated90d = EcoSpeedAnalyticsEngine.analyze(
            trips = allTrips,
            metadataByTripId = metaMap,
            filter = EcoSpeedFilter(
                profileSignature = smallSig,
                minTimestamp = nowSec - 90 * 86_400.0
            )
        )
        assertFalse(isolated90d.hasMixedProfiles)
        assertEquals(1, isolated90d.analyzedTripCount)
        val bin25 = isolated90d.mainBins.first { it.minSpeedKmh == 25.0 }
        assertEquals(20.0, bin25.avgWhPerKm!!, 0.5)

        // 4. Time window + stricter config overlay (e.g., 30d window + high min distance -> insufficient samples)
        val strictOverlay = EcoSpeedAnalyticsEngine.analyze(
            trips = allTrips,
            metadataByTripId = metaMap,
            filter = EcoSpeedFilter(
                profileSignature = smallSig,
                minTimestamp = nowSec - 30 * 86_400.0
            ),
            config = EcoSpeedAnalysisConfig(lowConfidenceMinDistanceKm = 50.0)
        )
        assertEquals(EcoSpeedInsufficientDataReason.INSUFFICIENT_STEADY_SAMPLES, strictOverlay.insufficientDataReason)

        // 5. Expanding to all-time includes oldTripSmallBat (15 Wh/km) alongside recentTripSmallBat (20 Wh/km) -> ~17.5 Wh/km
        val isolatedAll = EcoSpeedAnalyticsEngine.analyze(
            trips = allTrips,
            metadataByTripId = metaMap,
            filter = EcoSpeedFilter(profileSignature = smallSig)
        )
        assertFalse(isolatedAll.hasMixedProfiles)
        assertEquals(2, isolatedAll.analyzedTripCount)
        val bin25All = isolatedAll.mainBins.first { it.minSpeedKmh == 25.0 }
        assertEquals(17.5, bin25All.avgWhPerKm!!, 0.6)
    }
}
