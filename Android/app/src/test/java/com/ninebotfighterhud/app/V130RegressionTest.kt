package com.ninebotfighterhud.app

import com.ninebotfighterhud.app.core.models.CyclingRouteMode
import com.ninebotfighterhud.app.core.models.GeoCoordinate
import com.ninebotfighterhud.app.core.models.ManeuverType
import com.ninebotfighterhud.app.core.models.NavRoute
import com.ninebotfighterhud.app.core.models.NavStep
import com.ninebotfighterhud.app.core.navigation.AmapWebService
import com.ninebotfighterhud.app.core.navigation.NavigationEngine
import com.ninebotfighterhud.app.core.telemetry.GPSSample
import com.ninebotfighterhud.app.core.telemetry.TelemetryFusionEngine
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class V130RegressionTest {
    @Test
    fun requiredTileRangeCoversFull512Canvas() {
        val canvasSize = 512
        val tileSize = 256.0
        val half = canvasSize * 0.5
        for (ix in 1..99 step 7) {
            for (iy in 1..99 step 7) {
                val cx = 109750.0 + ix / 100.0
                val cy = 53420.0 + iy / 100.0
                val (xr, yr) = AmapWebService.requiredTileRange(cx, cy, canvasSize, tileSize)
                assertTrue(xr.first * tileSize <= cx * tileSize - half + 1e-6)
                assertTrue((xr.last + 1) * tileSize >= cx * tileSize + half - 1e-6)
                assertTrue(yr.first * tileSize <= cy * tileSize - half + 1e-6)
                assertTrue((yr.last + 1) * tileSize >= cy * tileSize + half - 1e-6)
            }
        }
    }

    @Test
    fun parallelRoadBounceDoesNotSkipLeftTurn() {
        val p0 = GeoCoordinate(31.23000, 121.47000)
        val p1 = GeoCoordinate(31.23108, 121.47000)
        val p2 = GeoCoordinate(31.23108, 121.46984)
        val p3 = GeoCoordinate(31.23000, 121.46984)
        val route = NavRoute(
            destinationName = "目标路口",
            destination = p3,
            mode = CyclingRouteMode.ELECTROBIKE,
            totalDistanceMeters = 255.0,
            totalDurationSeconds = 50.0,
            steps = listOf(
                NavStep("向北直行左转", "主路", "左转", ManeuverType.TURN_LEFT, 120.0, 24.0, listOf(p0, p1)),
                NavStep("向西短穿", "横街", "左转", ManeuverType.TURN_LEFT, 15.0, 4.0, listOf(p1, p2)),
                NavStep("沿平行辅路向南", "辅路", "直行", ManeuverType.STRAIGHT, 120.0, 22.0, listOf(p2, p3))
            )
        )
        val engine = NavigationEngine()
        engine.startNavigation(route)
        engine.updateLocation(GeoCoordinate(31.23045, 121.47000), 28.0, 10.0, alreadyGCJ02 = true, courseDegrees = 0.0, horizontalAccuracy = 8.0)
        assertEquals(0, engine.currentStepIndex)
        engine.updateLocation(GeoCoordinate(31.23050, 121.46985), 28.0, 11.0, alreadyGCJ02 = true, courseDegrees = 0.0, horizontalAccuracy = 12.0)
        assertEquals(0, engine.currentStepIndex)
        assertEquals(ManeuverType.TURN_LEFT, engine.hudState.maneuver)
    }

    @Test
    fun exitRoundaboutParsesDistinctly() {
        assertEquals(ManeuverType.EXIT_ROUNDABOUT, ManeuverType.fromAmapAction("驶出环岛"))
        assertEquals(ManeuverType.ROUNDABOUT, ManeuverType.fromAmapAction("进入环岛"))
        assertEquals("驶出环岛", ManeuverType.EXIT_ROUNDABOUT.chineseVerb)
    }

    @Test
    fun tripDistanceRecoversAfterGPSJump() {
        val fusion = TelemetryFusionEngine()
        fusion.ingestGPS(GPSSample(GeoCoordinate(31.2300, 121.4700), 8.0, 1.0, 0.0, 10.0, 8.0, 0.1, 10.0))
        fusion.ingestGPS(GPSSample(GeoCoordinate(31.2354, 121.4700), 10.0, 1.0, 0.0, 10.0, 8.0, 0.1, 11.0))
        fusion.ingestGPS(GPSSample(GeoCoordinate(31.2355, 121.4700), 10.0, 1.0, 0.0, 10.0, 8.0, 0.1, 12.0))
        fusion.ingestGPS(GPSSample(GeoCoordinate(31.2356, 121.4700), 10.0, 1.0, 0.0, 10.0, 8.0, 0.1, 13.0))
        val snap = fusion.ingestGPS(GPSSample(GeoCoordinate(31.2357, 121.4700), 10.0, 1.0, 0.0, 10.0, 8.0, 0.1, 14.0))
        assertTrue(snap.tripDistanceKm > 0.005)
        assertTrue(snap.tripDistanceKm < 0.2)
    }
}
