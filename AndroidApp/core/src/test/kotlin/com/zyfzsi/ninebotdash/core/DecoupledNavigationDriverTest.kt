// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.core

import com.zyfzsi.ninebotdash.core.navigation.CyclingNavigationEngine
import com.zyfzsi.ninebotdash.core.navigation.DecoupledNavigationDriver
import com.zyfzsi.ninebotdash.core.navigation.GeoCoordMath
import com.zyfzsi.ninebotdash.core.navigation.NavigationGeoPoint
import com.zyfzsi.ninebotdash.core.navigation.NavigationManeuver
import com.zyfzsi.ninebotdash.core.navigation.NavigationRoute
import com.zyfzsi.ninebotdash.core.navigation.NavigationRouteStep
import com.zyfzsi.ninebotdash.core.navigation.NavigationStatus
import com.zyfzsi.ninebotdash.core.navigation.NavigationTileAlignment
import com.zyfzsi.ninebotdash.core.navigation.NavigationTravelMode
import com.zyfzsi.ninebotdash.core.stream.BackgroundPowerPolicy
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test

class DecoupledNavigationDriverTest {

    private fun buildNorthboundRoute(): Pair<NavigationRoute, List<NavigationGeoPoint>> {
        // Straight 1.0 km northbound route in WGS84 converted to GCJ-02 for CyclingNavigationEngine.
        val wgsWaypoints = (0..10).map { i ->
            NavigationGeoPoint(latitude = 31.2300 + i * 0.0009, longitude = 121.4700)
        }
        val gcjWaypoints = wgsWaypoints.map { GeoCoordMath.wgs84ToGcj02(it) }
        val step1 = NavigationRouteStep(
            instruction = "沿世纪大道向北骑行 500 米后左转",
            roadName = "世纪大道",
            orientation = "北",
            distanceMeters = 500.0,
            durationSeconds = 120.0,
            maneuver = NavigationManeuver.LEFT,
            rawAction = "左转",
            polyline = gcjWaypoints.subList(0, 6)
        )
        val step2 = NavigationRouteStep(
            instruction = "继续前行 500 米到达目的地",
            roadName = "张杨路",
            orientation = "北",
            distanceMeters = 500.0,
            durationSeconds = 120.0,
            maneuver = NavigationManeuver.ARRIVE,
            rawAction = "到达",
            polyline = gcjWaypoints.subList(5, gcjWaypoints.size)
        )
        val route = NavigationRoute(
            travelMode = NavigationTravelMode.ELECTROBIKE,
            origin = gcjWaypoints.first(),
            destination = gcjWaypoints.last(),
            destinationName = "测试终点站",
            totalDistanceMeters = 1000.0,
            totalDurationSeconds = 240.0,
            steps = listOf(step1, step2)
        )
        return route to wgsWaypoints
    }

    @Test
    fun p101LockScreenAutoCastMidRideDropAndRecoverySequence() {
        val (route, wgsPoints) = buildNorthboundRoute()
        val engine = CyclingNavigationEngine()
        val diagLogs = mutableListOf<String>()
        val driver = DecoupledNavigationDriver(navEngine = engine) { msg -> diagLogs.add(msg) }
        val voiceHudSnapshots = mutableListOf<Double>()
        var tileResolveCalls = 0

        // 1. Confirm navigation in foreground (before lock screen).
        driver.resetSessionState()
        engine.startRoute(route, uptime = 10.0, isReroute = false)
        assertTrue(
            BackgroundPowerPolicy.shouldRunRenderLoop(
                appForeground = true,
                isStreaming = false,
                streamerAcceptsVideoFrames = false,
                hasHttpStreamClients = false
            )
        )
        assertFalse(
            BackgroundPowerPolicy.shouldRunBackgroundNavigationCompute(
                navigationActive = true,
                isDemoMode = false,
                shouldRunRenderLoop = true
            )
        )

        val fgStep = driver.step(
            input = DecoupledNavigationDriver.StepInput(
                mode = DecoupledNavigationDriver.ComputeMode.RENDER_ATTACHED,
                wgs84Point = wgsPoints[0],
                gpsAccuracyMeters = 8.0,
                headingDegrees = 0.0,
                speedKmh = 20.0,
                uptimeSec = 11.0,
                tileZoom = 16,
                fixUptimeSec = 11.0,
                simpleMode = false,
                hasValidCourse = true,
                northUp = false,
                activeSessionId = 1L
            ),
            resolveTileAlignment = {
                tileResolveCalls += 1
                NavigationTileAlignment(zoom = 16, centerWorldPx = GeoCoordMath.MercatorPixel(0.0, 0.0), token = 1, tileSizePx = 512)
            }
        )
        assertTrue(fgStep.consumedFreshFix)
        assertFalse(fgStep.duplicateFixSkipped)
        assertEquals(NavigationStatus.NAVIGATING, fgStep.updateOutput.hudState.status)
        assertEquals(1, tileResolveCalls)
        val initialRemaining = fgStep.updateOutput.hudState.remainingDistanceMeters

        // 2. Lock screen BEFORE vehicle unlocks (no video stream yet).
        // Render loop MUST pause; background 1 Hz navigation compute MUST take over with zero tile/Canvas calls.
        val needRenderLocked = BackgroundPowerPolicy.shouldRunRenderLoop(
            appForeground = false,
            isStreaming = false,
            streamerAcceptsVideoFrames = false,
            hasHttpStreamClients = false
        )
        assertFalse(needRenderLocked)
        assertTrue(
            BackgroundPowerPolicy.shouldRunBackgroundNavigationCompute(
                navigationActive = true,
                isDemoMode = false,
                shouldRunRenderLoop = needRenderLocked
            )
        )

        val bgStep1 = driver.step(
            input = DecoupledNavigationDriver.StepInput(
                mode = DecoupledNavigationDriver.ComputeMode.BACKGROUND_LOW_FREQ,
                wgs84Point = wgsPoints[2],
                gpsAccuracyMeters = 8.0,
                headingDegrees = 0.0,
                speedKmh = 22.0,
                uptimeSec = 20.0,
                tileZoom = 16,
                fixUptimeSec = 20.0,
                simpleMode = false,
                hasValidCourse = true,
                northUp = false,
                activeSessionId = 1L
            ),
            resolveTileAlignment = {
                tileResolveCalls += 1
                NavigationTileAlignment(zoom = 16, centerWorldPx = GeoCoordMath.MercatorPixel(0.0, 0.0), token = 2, tileSizePx = 512)
            }
        )
        voiceHudSnapshots.add(bgStep1.updateOutput.hudState.remainingDistanceMeters)
        assertTrue(bgStep1.consumedFreshFix)
        assertTrue(bgStep1.shouldPublishHud)
        assertTrue(
            "Background 1Hz nav must advance remaining distance while screen is locked",
            bgStep1.updateOutput.hudState.remainingDistanceMeters < initialRemaining - 120.0
        )
        assertEquals("Background 1Hz nav must NEVER invoke tile/Canvas rendering", 1, tileResolveCalls)
        assertTrue(diagLogs.any { it.contains("1Hz 后台独立驱动") })

        // 3. Delayed vehicle unlock -> auto-cast starts! Render loop resumes.
        // First render frame sees the SAME fixUptimeSec=20.0 already consumed in background -> MUST NOT double-consume.
        val needRenderAutoCast = BackgroundPowerPolicy.shouldRunRenderLoop(
            appForeground = false,
            isStreaming = true,
            streamerAcceptsVideoFrames = true,
            hasHttpStreamClients = false
        )
        assertTrue(needRenderAutoCast)
        assertFalse(
            BackgroundPowerPolicy.shouldRunBackgroundNavigationCompute(
                navigationActive = true,
                isDemoMode = false,
                shouldRunRenderLoop = needRenderAutoCast
            )
        )

        val resumeSameFix = driver.step(
            input = DecoupledNavigationDriver.StepInput(
                mode = DecoupledNavigationDriver.ComputeMode.RENDER_ATTACHED,
                wgs84Point = wgsPoints[2],
                gpsAccuracyMeters = 8.0,
                headingDegrees = 0.0,
                speedKmh = 22.0,
                uptimeSec = 20.2,
                tileZoom = 16,
                fixUptimeSec = 20.0,
                simpleMode = false,
                hasValidCourse = true,
                northUp = false,
                activeSessionId = 1L
            ),
            resolveTileAlignment = {
                tileResolveCalls += 1
                NavigationTileAlignment(zoom = 16, centerWorldPx = GeoCoordMath.MercatorPixel(0.0, 0.0), token = 3, tileSizePx = 512)
            }
        )
        assertFalse("Resuming render with same fixUptime must not consume duplicate fix", resumeSameFix.consumedFreshFix)
        assertTrue(resumeSameFix.duplicateFixSkipped)
        assertEquals(2, tileResolveCalls)

        // Fresh fix after auto-cast resumes advances seamlessly.
        val resumeNewFix = driver.step(
            input = DecoupledNavigationDriver.StepInput(
                mode = DecoupledNavigationDriver.ComputeMode.RENDER_ATTACHED,
                wgs84Point = wgsPoints[4],
                gpsAccuracyMeters = 8.0,
                headingDegrees = 0.0,
                speedKmh = 22.0,
                uptimeSec = 25.0,
                tileZoom = 16,
                fixUptimeSec = 25.0,
                simpleMode = false,
                hasValidCourse = true,
                northUp = false,
                activeSessionId = 1L
            ),
            resolveTileAlignment = {
                tileResolveCalls += 1
                NavigationTileAlignment(zoom = 16, centerWorldPx = GeoCoordMath.MercatorPixel(0.0, 0.0), token = 4, tileSizePx = 512)
            }
        )
        assertTrue(resumeNewFix.consumedFreshFix)
        assertTrue(
            resumeNewFix.updateOutput.hudState.remainingDistanceMeters <
                bgStep1.updateOutput.hudState.remainingDistanceMeters - 120.0
        )

        // 4. Mid-ride stream drop while screen remains locked -> streamerAcceptsVideoFrames=false.
        // Background 1 Hz nav compute resumes and MUST still detect off-route & trigger reroute.
        val needRenderDropped = BackgroundPowerPolicy.shouldRunRenderLoop(
            appForeground = false,
            isStreaming = true,
            streamerAcceptsVideoFrames = false,
            hasHttpStreamClients = false
        )
        assertFalse(needRenderDropped)
        assertTrue(
            BackgroundPowerPolicy.shouldRunBackgroundNavigationCompute(
                navigationActive = true,
                isDemoMode = false,
                shouldRunRenderLoop = needRenderDropped
            )
        )

        val tileCallsBeforeDrop = tileResolveCalls
        var triggeredReroute = false
        // Feed 6 consecutive 1 Hz off-route fixes (~150 m east of route) while stream is down.
        for (i in 0 until 6) {
            val t = 30.0 + i * 1.0
            val offRoutePt = NavigationGeoPoint(latitude = wgsPoints[4].latitude + i * 0.0001, longitude = 121.4718)
            val step = driver.step(
                input = DecoupledNavigationDriver.StepInput(
                    mode = DecoupledNavigationDriver.ComputeMode.BACKGROUND_LOW_FREQ,
                    wgs84Point = offRoutePt,
                    gpsAccuracyMeters = 8.0,
                    headingDegrees = 90.0,
                    speedKmh = 20.0,
                    uptimeSec = t,
                    tileZoom = 16,
                    fixUptimeSec = t,
                    simpleMode = false,
                    hasValidCourse = true,
                    northUp = false,
                    activeSessionId = 1L
                ),
                resolveTileAlignment = {
                    tileResolveCalls += 1
                    NavigationTileAlignment(zoom = 16, centerWorldPx = GeoCoordMath.MercatorPixel(0.0, 0.0), token = 99, tileSizePx = 512)
                }
            )
            if (step.rerouteOriginGcj != null) {
                triggeredReroute = true
            }
        }
        assertTrue("Off-route during mid-ride stream drop MUST trigger reroute on 1Hz background path", triggeredReroute)
        assertEquals("Zero tile/Canvas work while stream is dropped", tileCallsBeforeDrop, tileResolveCalls)

        // 5. Stream recovers -> render channel resumes seamlessly without double-consuming t=35.0.
        val recoveredStep = driver.step(
            input = DecoupledNavigationDriver.StepInput(
                mode = DecoupledNavigationDriver.ComputeMode.RENDER_ATTACHED,
                wgs84Point = NavigationGeoPoint(latitude = wgsPoints[4].latitude + 5 * 0.0001, longitude = 121.4718),
                gpsAccuracyMeters = 8.0,
                headingDegrees = 90.0,
                speedKmh = 20.0,
                uptimeSec = 35.1,
                tileZoom = 16,
                fixUptimeSec = 35.0,
                simpleMode = false,
                hasValidCourse = true,
                northUp = false,
                activeSessionId = 1L
            ),
            resolveTileAlignment = {
                tileResolveCalls += 1
                NavigationTileAlignment(zoom = 16, centerWorldPx = GeoCoordMath.MercatorPixel(0.0, 0.0), token = 5, tileSizePx = 512)
            }
        )
        assertFalse(recoveredStep.consumedFreshFix)
        assertTrue(recoveredStep.duplicateFixSkipped)
        assertEquals(tileCallsBeforeDrop + 1, tileResolveCalls)

        val diag = driver.diagnostics()
        assertEquals(7L, diag.backgroundComputeTicks)
        assertEquals(4L, diag.renderComputeTicks)
        assertEquals(2L, diag.duplicateFixSkipCount)
        assertNotNull(voiceHudSnapshots.firstOrNull())
    }
}
