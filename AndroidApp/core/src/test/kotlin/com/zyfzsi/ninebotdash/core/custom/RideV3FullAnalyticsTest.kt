// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.core.custom

import com.zyfzsi.ninebotdash.core.battery.BatteryChemistry
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.TimeZone
import java.util.concurrent.Callable
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import kotlin.math.abs

class RideV3FullAnalyticsTest {

    private val bmsUuidA = "11111111-2222-3333-4444-555555555555"
    private val bmsUuidB = "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE"
    private val bmsMacA = "AA:BB:CC:DD:EE:01"

    private val confirmed72V50Ah = RideAnalyticsBatteryPackProfile(
        nominalVoltageV = 72.0,
        chemistry = BatteryChemistry.TERNARY_LITHIUM,
        cellCount = 20,
        capacityAh = 50.0,
        isUserConfirmed = true
    )

    private val confirmed60V30Ah = RideAnalyticsBatteryPackProfile(
        nominalVoltageV = 60.0,
        chemistry = BatteryChemistry.LFP,
        cellCount = 19,
        capacityAh = 30.0,
        isUserConfirmed = true
    )

    private val unconfirmedProfile = RideAnalyticsBatteryPackProfile(
        nominalVoltageV = 72.0,
        capacityAh = 50.0,
        isUserConfirmed = false
    )

    // MARK: - V3-01: Pro Analytics Empty / Single-Point Zero-Crash & Core Metrics

    @Test
    fun v301_proAnalyzerHandlesEmptyAndSinglePointTracksWithoutCrash() {
        val emptyTrip = RideAnalyticsTrip(
            summary = RideAnalyticsSummary(id = "empty", startedAt = 1000.0, endedAt = 1100.0, durationSec = 100.0),
            trackPoints = emptyList()
        )
        val emptyReport = RideProAnalyzer.analyze(emptyTrip)
        assertNull(emptyReport.medianSampleIntervalSec)
        assertEquals(4, emptyReport.accelerationSplits.size)
        assertTrue(emptyReport.accelerationSplits.all { it.bestTimeSec == null })
        assertTrue(emptyReport.harshEvents.isEmpty())
        assertTrue(emptyReport.powerSpeedCurve.isEmpty())
        assertNull(emptyReport.internalResistance.estimatedResistanceMilliOhm)

        val singleTrip = RideAnalyticsTrip(
            summary = RideAnalyticsSummary(id = "single", startedAt = 1000.0, endedAt = 1001.0, durationSec = 1.0),
            trackPoints = listOf(RideAnalyticsTrackPoint(timestamp = 1000.0, speedKmh = 25.0, powerWatts = 800.0))
        )
        val singleReport = RideProAnalyzer.analyze(singleTrip)
        assertNull(singleReport.medianSampleIntervalSec)
        assertTrue(singleReport.harshEvents.isEmpty())
        assertTrue(singleReport.powerSpeedCurve.isEmpty())
        assertEquals(0.0, singleReport.cruiseRange.stableCruiseDurationSec, 1e-6)
        assertNull(singleReport.internalResistance.estimatedResistanceMilliOhm)
    }

    @Test
    fun v301_proAnalyzerComputesAccelHarshCruiseAndInternalResistance() {
        val pts = mutableListOf<RideAnalyticsTrackPoint>()
        // 0..10s: accelerate 0 -> 50 km/h (5 km/h per sec), with voltage/current steps
        for (i in 0..10) {
            val spd = i * 5.0
            val cur = if (i % 2 == 0) -5.0 else -25.0
            val volt = if (i % 2 == 0) 76.0 else 74.0 // dV=2V, dI=20A -> 100 mOhm
            pts.add(
                RideAnalyticsTrackPoint(
                    timestamp = 1000.0 + i,
                    latitude = 31.23 + i * 0.0001,
                    longitude = 121.47,
                    speedKmh = spd,
                    powerWatts = 1200.0,
                    voltageV = volt,
                    currentA = cur
                )
            )
        }
        // 11..35s: steady cruise at 30 km/h (25s >= 15s)
        for (i in 11..35) {
            pts.add(
                RideAnalyticsTrackPoint(
                    timestamp = 1000.0 + i,
                    latitude = 31.231 + (i - 10) * 0.0001,
                    longitude = 121.47,
                    speedKmh = 30.0,
                    powerWatts = 600.0,
                    voltageV = 75.0,
                    currentA = -8.0
                )
            )
        }
        // Harsh brake at t=36s: 30 -> 15 km/h in 1s (-4.17 m/s^2)
        pts.add(
            RideAnalyticsTrackPoint(
                timestamp = 1036.0,
                latitude = 31.234,
                longitude = 121.47,
                speedKmh = 15.0,
                powerWatts = -400.0,
                voltageV = 75.5,
                currentA = 5.0
            )
        )

        val trip = RideAnalyticsTrip(
            summary = RideAnalyticsSummary(
                id = "pro-1",
                startedAt = 1000.0,
                endedAt = 1036.0,
                durationSec = 36.0,
                distanceKm = 2.0,
                startSocPercent = 90,
                endSocPercent = 85
            ),
            trackPoints = pts
        )
        val report = RideProAnalyzer.analyze(trip, nominalPackWh = 3600.0)
        assertNotNull(report.accelerationSplits.first { it.id == "0-30" }.bestTimeSec)
        assertTrue(report.harshEvents.any { it.kind == RideHarshEvent.Kind.HARSH_BRAKING })
        assertTrue(report.powerSpeedCurve.isNotEmpty())
        assertTrue(report.cruiseRange.stableCruiseDurationSec >= 15.0)
        assertNotNull(report.cruiseRange.fullChargeRangeEstimateKm)
        assertEquals(100.0, report.internalResistance.estimatedResistanceMilliOhm ?: -1.0, 1.0)
    }

    // MARK: - V3-02: Share Poster Privacy Masking (Zero Fallback on Short Trips)

    @Test
    fun v302_sharePrivacyMaskingHidesShortRouteWithoutFallback() {
        // Short ~200m track: all points within 300m of start or end
        val shortPts = (0..10).map { i ->
            RideAnalyticsTrackPoint(
                timestamp = 1000.0 + i,
                latitude = 31.2300 + i * 0.00018, // ~20m per step, total ~200m
                longitude = 121.4700
            )
        }
        val unmasked = RideSharePrivacyHelper.maskedCoordinates(shortPts, maskStartEndRegion = false)
        assertEquals(11, unmasked.size)

        val masked = RideSharePrivacyHelper.maskedCoordinates(shortPts, maskStartEndRegion = true, maskRadiusMeters = 300.0)
        assertTrue("V3-02: Short trip masked route must be empty (never fallback to raw)", masked.isEmpty())

        // Long ~2km track: middle segment survives 300m start/end trim
        val longPts = (0..20).map { i ->
            RideAnalyticsTrackPoint(
                timestamp = 1000.0 + i,
                latitude = 31.2300 + i * 0.0009, // ~100m per step, total ~2000m
                longitude = 121.4700
            )
        }
        val longMasked = RideSharePrivacyHelper.maskedCoordinates(longPts, maskStartEndRegion = true, maskRadiusMeters = 300.0)
        assertTrue(longMasked.size >= 10)
        assertTrue(longMasked.size < longPts.size)
    }

    // MARK: - V3-04: History Signed Net Energy Aggregation & Common Routes

    @Test
    fun v304_historyAnalyzerAggregatesSignedNetEnergyBeforeAvgWhPerKm() {
        // Trip A: 5 km, consumed 100 Wh, regen 150 Wh -> signed net = -50 Wh
        // Trip B: 5 km, consumed 250 Wh, regen 0 Wh -> signed net = +250 Wh
        // Combined signed net = +200 Wh over 10 km -> avgWhPerKm = 20.0 (NOT (0+250)/10 = 25.0)
        val tripA = RideAnalyticsTrip(
            summary = RideAnalyticsSummary(
                id = "tA",
                startedAt = 1_700_000_000.0,
                endedAt = 1_700_000_600.0,
                durationSec = 600.0,
                distanceKm = 5.0,
                consumedWh = 100.0,
                regenWh = 150.0,
                maxSpeedKmh = 40.0
            )
        )
        val tripB = RideAnalyticsTrip(
            summary = RideAnalyticsSummary(
                id = "tB",
                startedAt = 1_700_001_000.0,
                endedAt = 1_700_001_600.0,
                durationSec = 600.0,
                distanceKm = 5.0,
                consumedWh = 250.0,
                regenWh = 0.0,
                maxSpeedKmh = 45.0
            )
        )
        val report = RideHistoryAnalyzer.analyze(
            trips = listOf(tripA, tripB),
            period = RideHistoryPeriod.All,
            timeZone = TimeZone.getTimeZone("UTC"),
            electricityPricePerKwh = 0.6,
            chargingEfficiency = 0.88
        )
        assertEquals(2, report.current.tripCount)
        assertEquals(10.0, report.current.totalDistanceKm, 1e-6)
        assertEquals(200.0, report.current.totalNetWh, 1e-6)
        assertEquals(20.0, report.current.avgWhPerKm ?: -1.0, 1e-6)
        val expectedCost = (200.0 / 1000.0) / 0.88 * 0.6
        assertEquals(expectedCost, report.current.estimatedElectricityCostYuan ?: -1.0, 1e-6)
    }

    @Test
    fun v304_commonRouteMatcherDetectsForwardAndReverseClusters() {
        fun makeTrack(reverse: Boolean): List<RideAnalyticsTrackPoint> {
            val base = (0..10).map { i ->
                RideAnalyticsTrackPoint(
                    timestamp = 1000.0 + i * 10.0,
                    latitude = 31.2300 + i * 0.001,
                    longitude = 121.4700
                )
            }
            return if (reverse) base.reversed().mapIndexed { idx, p -> p.copy(timestamp = 2000.0 + idx * 10.0) } else base
        }

        val t1 = RideAnalyticsTrip(
            summary = RideAnalyticsSummary(id = "r1", startedAt = 1000.0, endedAt = 1100.0, durationSec = 100.0, distanceKm = 1.2, avgSpeedKmh = 43.2),
            trackPoints = makeTrack(false)
        )
        val t2 = RideAnalyticsTrip(
            summary = RideAnalyticsSummary(id = "r2", startedAt = 2000.0, endedAt = 2110.0, durationSec = 110.0, distanceKm = 1.2, avgSpeedKmh = 39.2),
            trackPoints = makeTrack(true)
        )
        val clusters = RideHistoryAnalyzer.matchCommonRoutes(listOf(t1, t2))
        assertEquals(1, clusters.size)
        assertEquals(2, clusters[0].rideCount)
        assertTrue(clusters[0].entries.any { it.direction == RideRouteDirection.FORWARD })
        assertTrue(clusters[0].entries.any { it.direction == RideRouteDirection.REVERSE })
    }

    // MARK: - V3-05: Independent-Clock Playback Engine

    @Test
    fun v305_playbackEngineIndependentClockExactHitsAndGapTruncation() {
        val pts = listOf(
            RideAnalyticsTrackPoint(timestamp = 1010.0, latitude = 31.230, longitude = 121.470, speedKmh = 20.0, powerWatts = 500.0, socPercent = 80),
            RideAnalyticsTrackPoint(timestamp = 1012.0, latitude = 31.23012, longitude = 121.470, speedKmh = 30.0, powerWatts = 800.0, socPercent = 79),
            // 20-second interior gap (> 5s)
            RideAnalyticsTrackPoint(timestamp = 1032.0, latitude = 31.235, longitude = 121.470, speedKmh = 25.0, powerWatts = 600.0, socPercent = 78),
            RideAnalyticsTrackPoint(timestamp = 1034.0, latitude = 31.23512, longitude = 121.470, speedKmh = 25.0, powerWatts = 600.0, socPercent = 78)
        )
        val trip = RideAnalyticsTrip(
            summary = RideAnalyticsSummary(id = "pb-1", startedAt = 1000.0, endedAt = 1044.0, durationSec = 44.0, maxSpeedKmh = 30.0),
            trackPoints = pts
        )
        val engine = RidePlaybackEngine(trip)
        assertEquals(1000.0, engine.startTimestamp, 1e-6)
        assertEquals(1044.0, engine.endTimestamp, 1e-6)
        assertEquals(44.0, engine.totalDurationSec, 1e-6)
        // Route segments split at the 20s interior gap -> 2 segments
        assertEquals(2, engine.routeCoordinateSegments.size)

        // Leading gap (t=1005)
        val leadGap = engine.frame(atElapsed = 5.0)
        assertTrue(leadGap.isTelemetryGap)
        assertNull(leadGap.sampleTimestamp)
        assertEquals(0.0, leadGap.speedKmh, 1e-6)
        assertNull(leadGap.powerWatts)
        assertFalse(leadGap.hasValidCoordinate)

        // Exact hit on first point (t=1010)
        val exactFirst = engine.frame(atElapsed = 10.0)
        assertFalse(exactFirst.isTelemetryGap)
        assertEquals(1010.0, exactFirst.sampleTimestamp ?: -1.0, 1e-6)
        assertEquals(20.0, exactFirst.speedKmh, 1e-6)

        // Exact hit on gap-start endpoint (t=1012) MUST be real sample
        val exactGapStart = engine.frame(atElapsed = 12.0)
        assertFalse(exactGapStart.isTelemetryGap)
        assertEquals(30.0, exactGapStart.speedKmh, 1e-6)

        // Interior gap (t=1020)
        val midGap = engine.frame(atElapsed = 20.0)
        assertTrue(midGap.isTelemetryGap)
        assertNull(midGap.sampleTimestamp)
        assertEquals(0.0, midGap.speedKmh, 1e-6)
        assertNull(midGap.powerWatts)
        assertEquals(31.23012, midGap.lastKnownLatitude ?: 0.0, 1e-6)
        val snapGap = engine.makeTelemetrySnapshot(midGap)
        assertTrue(snapGap.isSimulated)
        assertFalse(snapGap.bleConnected)
        assertFalse(snapGap.dashboardConnected)
        assertNull(snapGap.vehiclePowerWatts)

        // Exact hit on gap-end endpoint (t=1032) MUST be real sample
        val exactGapEnd = engine.frame(atElapsed = 32.0)
        assertFalse(exactGapEnd.isTelemetryGap)
        assertEquals(25.0, exactGapEnd.speedKmh, 1e-6)

        // Trailing gap (t=1040)
        val trailGap = engine.frame(atElapsed = 40.0)
        assertTrue(trailGap.isTelemetryGap)
        assertNull(trailGap.sampleTimestamp)
        assertEquals(31.23512, trailGap.lastKnownLatitude ?: 0.0, 1e-6)
    }

    // MARK: - V3-06: Dual-Curve Extrema & Gap-Break Preserving Downsampler

    @Test
    fun v306_downsamplerPreservesExtremaAndPropagatesGapBreaks() {
        val raw = mutableListOf<RideAnalyticsTrackPoint>()
        for (i in 0 until 100) {
            val ts = if (i < 50) 1000.0 + i else 1000.0 + i + 20.0 // 20s gap between 49 and 50
            val pwr = when (i) {
                23 -> 4200.0 // sharp spike
                77 -> -1500.0 // sharp regen dip
                else -> 500.0
            }
            raw.add(RideAnalyticsTrackPoint(timestamp = ts, speedKmh = 30.0, powerWatts = pwr))
        }
        val rows = RideChartDownsampler.buildRows(raw)
        val sampled = RideChartDownsampler.downsamplePreservingExtrema(rows, RideChartMetricKind.POWER, maxPoints = 20)
        assertTrue(sampled.size <= 20)
        assertTrue("Peak 4200W must be preserved", sampled.any { abs((it.values[RideChartMetricKind.POWER] ?: 0.0) - 4200.0) < 1e-6 })
        assertTrue("Min -1500W must be preserved", sampled.any { abs((it.values[RideChartMetricKind.POWER] ?: 0.0) - (-1500.0)) < 1e-6 })
        assertTrue("Gap break must propagate across downsampled boundary", sampled.any { it.isGapBreakBefore })
    }

    // MARK: - V3-03 Rev 4-7: Sidecar & Coordinator Invariants

    @Test
    fun v303_resolverAndSidecarStoreEnforceCredibilityAndImmutability() {
        // Only OnlineBMS is credible
        assertTrue(RideBatterySnapshotResolver.isCredibleHistoricalBatteryTarget(RideBatteryProfileTarget.OnlineBMS(bmsUuidA)))
        assertTrue(RideBatterySnapshotResolver.isCredibleHistoricalBatteryTarget(RideBatteryProfileTarget.OnlineBMS(bmsMacA)))
        assertFalse(RideBatterySnapshotResolver.isCredibleHistoricalBatteryTarget(RideBatteryProfileTarget.OnlineVehicleBLE(bmsUuidA)))
        assertFalse(RideBatterySnapshotResolver.isCredibleHistoricalBatteryTarget(RideBatteryProfileTarget.OfflinePreferredBMS(bmsUuidA)))
        assertFalse(RideBatterySnapshotResolver.isCredibleHistoricalBatteryTarget(RideBatteryProfileTarget.GlobalDefault))
        assertFalse(RideBatterySnapshotResolver.isCredibleHistoricalBatteryTarget(RideBatteryProfileTarget.OnlineBMS("YYBMS-MutableName")))

        // Unconfirmed profile rejected
        assertNull(
            RideBatterySnapshotResolver.makeConfirmedHistoricalSnapshot(
                RideBatteryProfileTarget.OnlineBMS(bmsUuidA),
                unconfirmedProfile
            )
        )

        val storage = InMemoryRideSidecarStorage()
        val store = RideTripSidecarStore(storage)
        assertTrue(store.bindConfirmedBatterySnapshotIfAbsent("trip-1", bmsUuidA, confirmed72V50Ah))
        // Second bind must be rejected (immutability)
        assertFalse(store.bindConfirmedBatterySnapshotIfAbsent("trip-1", bmsUuidB, confirmed60V30Ah))

        // Reload from storage to verify MiniJson persistence round-trip
        val reloaded = RideTripSidecarStore(storage)
        val meta = reloaded.metadata("trip-1")
        assertEquals(bmsUuidA, meta.batteryDeviceUUID)
        assertEquals(3600.0, meta.batteryNominalWh ?: -1.0, 1e-6)
    }

    @Test
    fun v303_longTermBatteryHealthIsolatesIdentitiesAndRejectsFallback() {
        val t1 = RideAnalyticsTrip(summary = RideAnalyticsSummary(id = "t1", startedAt = 100.0, consumedWh = 1800.0))
        val t2 = RideAnalyticsTrip(summary = RideAnalyticsSummary(id = "t2", startedAt = 200.0, consumedWh = 1800.0))

        // Unbound trips must NOT fall back to nominalPackWh
        val unbound = RideProAnalyzer.analyzeBatteryLongTermHealth(listOf(t1, t2), nominalPackWh = 3600.0)
        assertNull(unbound.equivalentFullCycles)

        val metaA = RideTripSidecarMetadata(
            batteryDeviceUUID = bmsUuidA,
            batterySnapshotLabel = "PackA",
            batteryCapacityAh = 50.0,
            batteryNominalVoltageV = 72.0,
            batteryNominalWh = 3600.0
        )
        val metaB = RideTripSidecarMetadata(
            batteryDeviceUUID = bmsUuidB,
            batterySnapshotLabel = "PackB",
            batteryCapacityAh = 30.0,
            batteryNominalVoltageV = 60.0,
            batteryNominalWh = 1800.0
        )

        // Mixed batteries rejected
        val mixed = RideProAnalyzer.analyzeBatteryLongTermHealth(
            listOf(t1, t2),
            metadataByTripId = mapOf("t1" to metaA, "t2" to metaB)
        )
        assertNull(mixed.equivalentFullCycles)

        // Single battery filtered -> exact 1.0 full cycle (3600 / 3600)
        val single = RideProAnalyzer.analyzeBatteryLongTermHealth(
            listOf(t1, t2),
            metadataByTripId = mapOf("t1" to metaA, "t2" to metaA),
            selectedBatteryLabel = "PackA"
        )
        assertEquals(1.0, single.equivalentFullCycles ?: -1.0, 1e-6)

        // Same label with capacity conflict rejected
        val conflict = RideProAnalyzer.analyzeBatteryLongTermHealth(
            listOf(t1, t2),
            metadataByTripId = mapOf(
                "t1" to metaA,
                "t2" to metaA.copy(batteryCapacityAh = 60.0, batteryNominalWh = 4320.0)
            )
        )
        assertNull(conflict.equivalentFullCycles)
    }

    @Test
    fun v303_coordinatorRev4To7OrderingRollbackChainedRevocationAndConflictPrecedence() {
        val store = RideTripSidecarStore()

        // 1. Same-gen wall-clock rollback revocation still takes effect, and pure new-gen recovers independently
        run {
            val coord = RideSessionBatterySnapshotCoordinator()
            val sid = "s-rollback-newgen"
            coord.recordObservedTarget(
                sessionId = sid,
                target = RideBatteryProfileTarget.OnlineBMS(bmsUuidA),
                confirmedProfile = null,
                eventUptime = 100.0,
                wallTimestamp = 2000.0,
                connectionGeneration = 1L
            )
            // Same-gen wall-only revocation with rolled-back wall clock (1500 < 2000)
            coord.revokeBackfillEligibility(
                sessionId = sid,
                eventUptime = null,
                wallTimestamp = 1500.0,
                connectionGeneration = 1L
            )
            // Backfill must be blocked while revoked
            coord.updateConfirmedProfileIfObserved(sid, bmsUuidA, confirmed72V50Ah)
            assertNull(coord.pendingSnapshot(sid))

            // Pure new-gen (gen=2, no mono) recovers when no active monotonic revocation exists
            coord.recordObservedTarget(
                sessionId = sid,
                target = RideBatteryProfileTarget.OnlineBMS(bmsUuidA),
                confirmedProfile = null,
                eventUptime = null,
                wallTimestamp = 1510.0,
                connectionGeneration = 2L
            )
            coord.updateConfirmedProfileIfObserved(sid, bmsUuidA, confirmed72V50Ah)
            assertNotNull(coord.pendingSnapshot(sid))
            coord.freezeSession(sid)
            assertTrue(coord.consumeAndBindIfEligible(sid, store))
            // Idempotent second consume returns false
            assertFalse(coord.consumeAndBindIfEligible(sid, store))
        }

        // 2. Chained revocations: gen=1 revocation followed by generationless revocation cannot be bypassed by gen=2
        run {
            val coord = RideSessionBatterySnapshotCoordinator()
            val sid = "s-chained-genless"
            coord.recordObservedTarget(
                sessionId = sid,
                target = RideBatteryProfileTarget.OnlineBMS(bmsUuidA),
                confirmedProfile = null,
                eventUptime = 100.0,
                wallTimestamp = 2000.0,
                connectionGeneration = 1L
            )
            coord.revokeBackfillEligibility(sid, eventUptime = null, wallTimestamp = 2005.0, connectionGeneration = 1L)
            coord.revokeBackfillEligibility(sid, eventUptime = null, wallTimestamp = 2006.0, connectionGeneration = null)

            // Non-authoritative gen=2 cannot bypass the unproven generationless revocation
            coord.recordObservedTarget(
                sessionId = sid,
                target = RideBatteryProfileTarget.OnlineBMS(bmsUuidA),
                confirmedProfile = null,
                eventUptime = null,
                wallTimestamp = 2010.0,
                connectionGeneration = 2L,
                isAuthoritativeLiveSample = false
            )
            coord.updateConfirmedProfileIfObserved(sid, bmsUuidA, confirmed72V50Ah)
            assertNull(coord.pendingSnapshot(sid))

            // Authoritative live sample with newer monotonic time clears it
            coord.recordObservedTarget(
                sessionId = sid,
                target = RideBatteryProfileTarget.OnlineBMS(bmsUuidA),
                confirmedProfile = confirmed72V50Ah,
                eventUptime = 110.0,
                wallTimestamp = 2015.0,
                connectionGeneration = 2L,
                isAuthoritativeLiveSample = true
            )
            assertNotNull(coord.pendingSnapshot(sid))
        }

        // 3. Multi-battery conflict precedence + discardUnfrozen preserves frozen
        run {
            val coord = RideSessionBatterySnapshotCoordinator()
            val sFrozen = "s-frozen"
            val sConflict = "s-conflict"
            coord.recordObservedTarget(sFrozen, RideBatteryProfileTarget.OnlineBMS(bmsUuidA), confirmed72V50Ah, eventUptime = 10.0)
            coord.freezeSession(sFrozen)
            coord.discardUnfrozenSession(sFrozen) // Must NOT drop already-frozen session
            assertNotNull(coord.pendingSnapshot(sFrozen))

            coord.recordObservedTarget(sConflict, RideBatteryProfileTarget.OnlineBMS(bmsUuidA), confirmed72V50Ah, eventUptime = 10.0)
            // Even a late allowSnapshotCapture=false observation of Battery B triggers conflict
            coord.recordObservedTarget(
                sessionId = sConflict,
                target = RideBatteryProfileTarget.OnlineBMS(bmsUuidB),
                confirmedProfile = null,
                eventUptime = 9.0,
                allowSnapshotCapture = false
            )
            assertNull(coord.pendingSnapshot(sConflict))
            coord.freezeSession(sConflict)
            assertFalse(coord.consumeAndBindIfEligible(sConflict, store))
        }
    }

    @Test
    fun v303_coordinator20RoundConcurrencyAndTimingStressTest() {
        val executor = Executors.newFixedThreadPool(4)
        try {
            for (round in 1..20) {
                val coord = RideSessionBatterySnapshotCoordinator()
                val store = RideTripSidecarStore()
                val sid = "stress-round-$round"
                val startLatch = CountDownLatch(1)

                val tasks = listOf(
                    Callable {
                        startLatch.await()
                        for (i in 1..40) {
                            coord.recordObservedTarget(
                                sessionId = sid,
                                target = RideBatteryProfileTarget.OnlineBMS(bmsUuidA),
                                confirmedProfile = if (i % 5 == 0) confirmed72V50Ah else null,
                                eventUptime = i.toDouble(),
                                wallTimestamp = 1000.0 + i,
                                connectionGeneration = (i / 10 + 1).toLong(),
                                isAuthoritativeLiveSample = (i % 4 == 0)
                            )
                        }
                    },
                    Callable {
                        startLatch.await()
                        for (i in 1..20) {
                            coord.revokeBackfillEligibility(
                                sessionId = sid,
                                eventUptime = if (i % 2 == 0) (i * 2).toDouble() else null,
                                wallTimestamp = 1000.0 + i * 2 - 5.0,
                                connectionGeneration = if (i % 3 == 0) null else (i / 5 + 1).toLong()
                            )
                        }
                    },
                    Callable {
                        startLatch.await()
                        for (i in 1..30) {
                            coord.updateConfirmedProfileIfObserved(sid, bmsUuidA, confirmed72V50Ah)
                        }
                    },
                    Callable {
                        startLatch.await()
                        Thread.sleep(2)
                        coord.freezeSession(sid)
                        val first = coord.consumeAndBindIfEligible(sid, store)
                        val second = coord.consumeAndBindIfEligible(sid, store)
                        assertFalse("Second consume must always be idempotent false", second)
                        first
                    }
                )

                val futures = tasks.map { executor.submit(it) }
                startLatch.countDown()
                for (f in futures) {
                    f.get(5, TimeUnit.SECONDS)
                }

                // After freeze + consume, store either bound Battery A (3600Wh) or stayed cleanly unbound
                val meta = store.metadata(sid)
                if (meta.batteryDeviceUUID != null) {
                    assertEquals(bmsUuidA, meta.batteryDeviceUUID)
                    assertEquals(3600.0, meta.batteryNominalWh ?: -1.0, 1e-6)
                }
            }
        } finally {
            executor.shutdownNow()
        }
    }
}
