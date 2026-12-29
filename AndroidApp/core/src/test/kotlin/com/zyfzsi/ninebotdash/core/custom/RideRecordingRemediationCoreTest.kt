// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.core.custom

import com.zyfzsi.ninebotdash.core.navigation.BackgroundGPSStallReason
import com.zyfzsi.ninebotdash.core.navigation.BackgroundGPSWatchdogState
import com.zyfzsi.ninebotdash.core.stream.BackgroundPowerPolicy
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.cos
import kotlin.math.sin

/**
 * 1:1 Android `:core` remediation tests aligned with iOS `.handoff.md` §35 (`RideRecordingRemediationTests.swift`):
 * - Flat-road vertical noise denoising + 3.0m hysteresis
 * - Stop recovery, altitude source switch, and GPS fix recovery anchor rebuild
 * - Background power policy (active ride / navigation vs. locked standby)
 * - Coordinate-less `(0,0)` & `-1.0` missing-speed sentinel handling in privacy masking, chart downsampler,
 *   playback engine, data quality, and odometer calibration
 * - Watchdog 3-tier protection + `15s -> 45s -> 90s` tiered backoff + valid-recovery reset + `consumeRecoveryLog`
 */
class RideRecordingRemediationCoreTest {

    // MARK: - Suite 1 (Core): 1.57km Flat Road Vertical Noise Suppression

    @Test
    fun replayFlatRoad1570mVerticalNoiseSuppressesFakeClimb() {
        val filter = AltitudeFusionFilter()
        val acc = RideElevationAccumulator()

        val baseTs = 1_766_500_000.0
        for (sec in 0 until 177) {
            val t = baseTs + sec.toDouble()
            val isBadSpike = (sec % 17 == 0)
            val rawAlt = if (isBadSpike) {
                42.0
            } else {
                12.0 + sin(sec * 0.7) * 3.8 + cos(sec * 1.9) * 1.4
            }
            val vAcc = if (isBadSpike) 35.0 else 8.0
            val out = filter.ingestGPS(altitudeMeters = rawAlt, verticalAccuracyMeters = vAcc, timestamp = t)
            acc.ingest(
                altitudeMeters = if (out.isValid) out.altitudeMeters else null,
                source = out.source,
                speedKmh = 32.0,
                timestamp = t
            )
        }

        assertTrue("Expected flat-road gain <= 5.0m, got ${acc.gainMeters}", acc.gainMeters <= 5.0)
        assertTrue("Expected flat-road loss <= 5.0m, got ${acc.lossMeters}", acc.lossMeters <= 5.0)
    }

    // MARK: - Suite 4 (Core): Stop Recovery, Source Switch & Fix Recovery

    @Test
    fun stopRecoverySourceSwitchAndFixRecoveryRebuildAnchorWithoutJump() {
        val acc = RideElevationAccumulator()

        // 1. Moving climb (+6m in barometric mode, unified 3.0m hysteresis)
        acc.ingest(altitudeMeters = 20.0, source = RideAltitudeSource.BAROMETRIC, speedKmh = 25.0, timestamp = 1.0)
        acc.ingest(altitudeMeters = 26.0, source = RideAltitudeSource.BAROMETRIC, speedKmh = 25.0, timestamp = 2.0)
        assertEquals(6.0, acc.gainMeters, 1e-6)

        // 2. Stationary freeze (< 2.0 km/h): drift +8m while stopped must NOT accumulate
        acc.ingest(altitudeMeters = 30.0, source = RideAltitudeSource.BAROMETRIC, speedKmh = 0.5, timestamp = 3.0)
        acc.ingest(altitudeMeters = 34.0, source = RideAltitudeSource.BAROMETRIC, speedKmh = 0.0, timestamp = 4.0)
        assertEquals(6.0, acc.gainMeters, 1e-6)

        // 3. Stop recovery: resuming movement rebuilds anchor at 34.0m (zero jump!)
        acc.ingest(altitudeMeters = 34.0, source = RideAltitudeSource.BAROMETRIC, speedKmh = 15.0, timestamp = 5.0)
        assertEquals(6.0, acc.gainMeters, 1e-6)

        // 4. Source switch (barometric -> gps) with 12m inter-sensor offset rebuilds anchor (zero jump!)
        acc.ingest(altitudeMeters = 46.0, source = RideAltitudeSource.GPS, speedKmh = 25.0, timestamp = 6.0)
        assertEquals(6.0, acc.gainMeters, 1e-6)

        // 5. GPS fix loss (invalid null) followed by fix recovery at 60m rebuilds anchor (zero jump!)
        acc.ingest(altitudeMeters = null, source = RideAltitudeSource.UNKNOWN, speedKmh = 25.0, timestamp = 7.0)
        acc.ingest(altitudeMeters = 60.0, source = RideAltitudeSource.GPS, speedKmh = 25.0, timestamp = 8.0)
        assertEquals(6.0, acc.gainMeters, 1e-6)
    }

    // MARK: - Suite 12 (Core): Unified 3.0m Hysteresis Defaults

    @Test
    fun unified3mHysteresisDefaultsAlignedAcrossAccumulatorAndSplitConfig() {
        assertEquals(3.0, RideElevationAccumulator.DEFAULT_ELEVATION_HYSTERESIS_METERS, 1e-9)
        assertEquals(3.0, RideElevationAccumulator.DEFAULT_BAROMETRIC_HYSTERESIS_METERS, 1e-9)
        assertEquals(3.0, RideElevationAccumulator.DEFAULT_GPS_HYSTERESIS_METERS, 1e-9)
        assertEquals(3.0, RideSplitConfig.DEFAULT.elevationHysteresisMeters, 1e-9)
    }

    // MARK: - Suite 6: Background Power Policy

    @Test
    fun backgroundPowerPolicyActiveRideVsLockedStandby() {
        // 1. Active vehicle ride in background (not streaming, not navigating) -> NO standby, NO sensor pause
        assertFalse(
            BackgroundPowerPolicy.shouldUseBleBackgroundStandby(
                appForeground = false,
                isStreaming = false,
                hasHttpStreamClients = false,
                powerSavingEnabled = true,
                isNavigationActive = false,
                isVehicleRideActive = true
            )
        )
        assertFalse(
            BackgroundPowerPolicy.shouldPauseSensorsInBackground(
                appForeground = false,
                isStreaming = false,
                hasHttpStreamClients = false,
                powerSavingEnabled = true,
                isNavigationActive = false,
                isVehicleRideActive = true
            )
        )

        // 2. Active navigation in background -> NO standby, NO sensor pause
        assertFalse(
            BackgroundPowerPolicy.shouldUseBleBackgroundStandby(
                appForeground = false,
                isStreaming = false,
                hasHttpStreamClients = false,
                powerSavingEnabled = true,
                isNavigationActive = true,
                isVehicleRideActive = false
            )
        )

        // 3. Locked / idle in background (not streaming, not navigating, vehicle inactive) -> standby + pause sensors
        assertTrue(
            BackgroundPowerPolicy.shouldUseBleBackgroundStandby(
                appForeground = false,
                isStreaming = false,
                hasHttpStreamClients = false,
                powerSavingEnabled = true,
                isNavigationActive = false,
                isVehicleRideActive = false
            )
        )
        assertTrue(
            BackgroundPowerPolicy.shouldPauseSensorsInBackground(
                appForeground = false,
                isStreaming = false,
                hasHttpStreamClients = false,
                powerSavingEnabled = true,
                isNavigationActive = false,
                isVehicleRideActive = false
            )
        )
    }

    // MARK: - Suite 7 (Core): Coordinate-less (0,0) & Missing Speed (-1.0) in Core Analytics

    @Test
    fun coordinateLessZeroZeroAndMissingSpeedHandledAcrossCoreAnalytics() {
        val baseTs = 1_766_590_000.0
        val points = listOf(
            // Leading (0,0)
            RideAnalyticsTrackPoint(timestamp = baseTs + 0, latitude = 0.0, longitude = 0.0, altitudeMeters = 0.0, speedKmh = 20.0, powerWatts = 800.0, voltageV = 74.0),
            // Segment 1
            RideAnalyticsTrackPoint(timestamp = baseTs + 1, latitude = 31.2300, longitude = 121.4700, altitudeMeters = 12.0, speedKmh = 30.0, powerWatts = 1000.0, voltageV = 74.0),
            RideAnalyticsTrackPoint(timestamp = baseTs + 2, latitude = 31.2350, longitude = 121.4700, altitudeMeters = 12.5, speedKmh = 32.0, powerWatts = 1100.0, voltageV = 73.9),
            RideAnalyticsTrackPoint(timestamp = baseTs + 3, latitude = 31.2380, longitude = 121.4700, altitudeMeters = 13.0, speedKmh = 34.0, powerWatts = 1150.0, voltageV = 73.8),
            // Mid-track (0,0) with missing speed (-1.0)
            RideAnalyticsTrackPoint(timestamp = baseTs + 4, latitude = 0.0, longitude = 0.0, altitudeMeters = 0.0, speedKmh = -1.0, powerWatts = 1200.0, voltageV = 73.7),
            RideAnalyticsTrackPoint(timestamp = baseTs + 5, latitude = 0.0, longitude = 0.0, altitudeMeters = 0.0, speedKmh = 36.0, powerWatts = 1250.0, voltageV = 73.6),
            // Segment 2
            RideAnalyticsTrackPoint(timestamp = baseTs + 6, latitude = 31.2420, longitude = 121.4700, altitudeMeters = 14.0, speedKmh = 35.0, powerWatts = 1100.0, voltageV = 73.5),
            RideAnalyticsTrackPoint(timestamp = baseTs + 7, latitude = 31.2460, longitude = 121.4700, altitudeMeters = 14.5, speedKmh = 33.0, powerWatts = 1050.0, voltageV = 73.4),
            RideAnalyticsTrackPoint(timestamp = baseTs + 8, latitude = 31.2510, longitude = 121.4700, altitudeMeters = 15.0, speedKmh = 30.0, powerWatts = 950.0, voltageV = 73.3),
            // Trailing (0,0)
            RideAnalyticsTrackPoint(timestamp = baseTs + 9, latitude = 0.0, longitude = 0.0, altitudeMeters = 0.0, speedKmh = 0.0, powerWatts = 50.0, voltageV = 73.2)
        )

        // 1. Privacy masking anchors to first/last VALID GPS and splits on mid-track (0,0)
        val masked = RideSharePrivacyHelper.maskedSegments(points, maskStartEndRegion = true, maskRadiusMeters = 300.0)
        assertEquals(2, masked.size)
        for (seg in masked) {
            for (pt in seg) {
                assertTrue(RideAnalyticsGeoMath.haversineMeters(pt.first, pt.second, 31.2300, 121.4700) > 300.0)
                assertTrue(RideAnalyticsGeoMath.haversineMeters(pt.first, pt.second, 31.2510, 121.4700) > 300.0)
            }
        }
        // Unmasked mode MUST still split on mid-track (0,0)
        val unmasked = RideSharePrivacyHelper.maskedSegments(points, maskStartEndRegion = false)
        assertEquals(2, unmasked.size)

        // 2. Chart downsampler omits missing speed & (0,0) altitude instead of fake 0.0
        val chartRows = RideChartDownsampler.buildRows(points)
        assertNull(chartRows[4].values[RideChartMetricKind.SPEED])
        assertNull(chartRows[4].values[RideChartMetricKind.ALTITUDE])
        assertEquals(36.0, chartRows[5].values[RideChartMetricKind.SPEED]!!, 1e-6)
        assertNull(chartRows[5].values[RideChartMetricKind.ALTITUDE])

        // 3. Playback engine splits routeCoordinateSegments into 2 segments & handles missing speed safely
        val trip = RideAnalyticsTrip(
            summary = RideAnalyticsSummary(
                id = "zero-zero-core-001",
                startedAt = baseTs,
                endedAt = baseTs + 9,
                durationSec = 9.0,
                distanceKm = 0.25,
                maxSpeedKmh = 36.0,
                avgSpeedKmh = 30.0
            ),
            trackPoints = points
        )
        val playback = RidePlaybackEngine(trip)
        // The privacy fixture jumps hundreds of metres per second within both runs.
        assertTrue(playback.routeCoordinateSegments.isEmpty())
        val realistic = points.mapIndexed { index, point ->
            if (point.hasValidCoordinate) point.copy(latitude = 31.23 + index * 0.00008) else point
        }
        val route = RidePlaybackEngine(trip.copy(trackPoints = realistic)).routeCoordinateSegments
        assertEquals(listOf(3, 3), route.map { it.size })
        val exactMissing = playback.frame(atElapsed = 4.0)
        assertEquals(0.0, exactMissing.speedKmh, 1e-6)
        val interpAcrossMissing = playback.frame(atElapsed = 4.5)
        assertEquals(36.0, interpAcrossMissing.speedKmh, 1e-6)

        // 4. Data quality reflects 60% valid GPS and >95% power/voltage coverage
        val dq = RideDataQualityAnalyzer.analyze(trip)
        assertEquals(0.6, dq.validGpsRatio, 0.01)
        assertTrue(dq.powerCoverageRatio > 0.95)
        assertTrue(dq.voltageCoverageRatio > 0.95)
    }

    // MARK: - Suite 8: Watchdog 3-Tier Protection + Tiered Backoff (15s -> 45s -> 90s) + Valid-Recovery Reset

    @Test
    fun watchdogThreeTiersBackoffAndValidRecoveryReset() {
        val wd = BackgroundGPSWatchdogState()
        wd.reset(atNow = 100.0)

        // 1. Initial 15s stall in non-nav background mode -> 1st restart (Tier 1, next cooldown 45s)
        val d1 = wd.evaluate(
            atNow = 116.0,
            backgroundLocationEnabled = true,
            isLocationUpdating = true,
            isNavigationActive = false,
            isVehicleMoving = true
        )
        assertTrue(d1.shouldRestartLocation)
        assertEquals(BackgroundGPSStallReason.NO_SYSTEM_CALLBACK, d1.stallReason)
        assertEquals(1, d1.backoffTier)
        assertEquals(45.0, d1.nextRestartCooldownSec, 1e-6)
        assertTrue(d1.diagnosticLog?.contains("待验证假设") == true)
        assertFalse(d1.diagnosticLog?.contains("31.") == true)

        // 2. 30s after 1st restart (< 45s cooldown) -> suppressed
        val dCooldown1 = wd.evaluate(
            atNow = 146.0,
            backgroundLocationEnabled = true,
            isLocationUpdating = true,
            isNavigationActive = false,
            isVehicleMoving = true
        )
        assertFalse(dCooldown1.shouldRestartLocation)
        assertEquals(1, dCooldown1.backoffTier)

        // 3. 46s after 1st restart (>= 45s) -> 2nd restart (Tier 2, next cooldown 90s)
        val d2 = wd.evaluate(
            atNow = 162.0,
            backgroundLocationEnabled = true,
            isLocationUpdating = true,
            isNavigationActive = false,
            isVehicleMoving = true
        )
        assertTrue(d2.shouldRestartLocation)
        assertEquals(2, d2.backoffTier)
        assertEquals(90.0, d2.nextRestartCooldownSec, 1e-6)

        // 4. 60s after 2nd restart (< 90s cooldown) -> suppressed
        val dCooldown2 = wd.evaluate(
            atNow = 222.0,
            backgroundLocationEnabled = true,
            isLocationUpdating = true,
            isNavigationActive = false,
            isVehicleMoving = true
        )
        assertFalse(dCooldown2.shouldRestartLocation)
        assertEquals(2, dCooldown2.backoffTier)

        // 5. 91s after 2nd restart (>= 90s) -> 3rd restart (still capped at 90s)
        val d3 = wd.evaluate(
            atNow = 253.0,
            backgroundLocationEnabled = true,
            isLocationUpdating = true,
            isNavigationActive = false,
            isVehicleMoving = true
        )
        assertTrue(d3.shouldRestartLocation)
        assertEquals(90.0, d3.nextRestartCooldownSec, 1e-6)

        // 6. Valid fix arrives -> valid-recovery reset clears backoffTier & consecutiveRestartCount
        val recoveryLog = wd.recordLocationCallback(receivedAtUptime = 260.0, accuracyMeters = 12.0, fixAgeSeconds = 0.3)
        assertNotNull(recoveryLog)
        assertTrue(recoveryLog!!.contains("已恢复"))
        assertTrue(recoveryLog.contains("待验证假设"))
        assertEquals(0, wd.backoffTier)
        assertEquals(0, wd.consecutiveRestartCount)

        val dPostRecovery = wd.evaluate(
            atNow = 260.5,
            backgroundLocationEnabled = true,
            isLocationUpdating = true,
            isNavigationActive = false,
            isVehicleMoving = true
        )
        assertTrue(dPostRecovery.didRecover)
        assertFalse(dPostRecovery.shouldRestartLocation)
        assertEquals(0, dPostRecovery.backoffTier)

        // 7. consumeRecoveryLog = true prevents duplicate recovery log on subsequent evaluate()
        wd.evaluate(
            atNow = 280.0,
            backgroundLocationEnabled = true,
            isLocationUpdating = true,
            isNavigationActive = false,
            isVehicleMoving = true
        )
        val consumedLog = wd.recordLocationCallback(
            receivedAtUptime = 285.0,
            accuracyMeters = 10.0,
            fixAgeSeconds = 0.2,
            consumeRecoveryLog = true
        )
        assertNotNull(consumedLog)
        val dNoDup = wd.evaluate(
            atNow = 285.5,
            backgroundLocationEnabled = true,
            isLocationUpdating = true,
            isNavigationActive = false,
            isVehicleMoving = true
        )
        assertFalse(dNoDup.didRecover)
        assertNull(dNoDup.diagnosticLog)
    }
}
