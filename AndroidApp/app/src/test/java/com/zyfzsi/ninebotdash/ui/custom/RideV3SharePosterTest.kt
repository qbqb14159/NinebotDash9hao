// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.ui.custom

import com.zyfzsi.ninebotdash.core.navigation.GeoCoordMath
import com.zyfzsi.ninebotdash.custom.AmapHDTileFetcher
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.nio.file.Files
import kotlin.math.abs

class RideV3SharePosterTest {
    @Test
    fun posterRetriesOnlyMissingMapsAndStopsAfterFallback() = kotlinx.coroutines.runBlocking {
        val calls = mutableListOf<Pair<Int, Int>>()
        val fallback = RideV3SharePosterRenderer.loadBackdrop { width, height ->
            calls.add(width to height)
            if (width <= 640) "map" else null
        }
        assertEquals("map", fallback)
        assertEquals(listOf(960 to 540, 640 to 360), calls)
        calls.clear()
        assertNull(RideV3SharePosterRenderer.loadBackdrop<String> { w, h -> calls.add(w to h); null })
        assertEquals(2, calls.size)
        calls.clear()
        assertEquals("first", RideV3SharePosterRenderer.loadBackdrop { w, h -> calls.add(w to h); "first" })
        assertEquals(1, calls.size)
    }

    @Test
    fun computePosterBackdropPlanAlignsGcj02MercatorPoints1To1() {
        // Shanghai Pudong sample route in WGS-84
        val wgsCoords = listOf(
            31.2304 to 121.4737,
            31.2345 to 121.4820,
            31.2390 to 121.4910,
            31.2422 to 121.4995
        )
        val widthPx = 960
        val heightPx = 540
        val plan = AmapHDTileFetcher.computePosterBackdropPlan(
            wgsCoords = wgsCoords,
            widthPx = widthPx,
            heightPx = heightPx
        )
        assertNotNull(plan)
        plan!!

        assertEquals(wgsCoords.size, plan.alignedPoints.size)
        assertTrue("zoom=${plan.zoom} should be in [10, 17]", plan.zoom in 10..17)
        assertTrue(
            "tileCount=${plan.tileCoords.size} must be within OOM cap",
            plan.tileCoords.size in 1..AmapHDTileFetcher.MAX_POSTER_TILES
        )

        // Verify each aligned point matches WGS-84 -> GCJ-02 -> 2x Web Mercator pixel offset 1:1
        for (i in wgsCoords.indices) {
            val (wgsLat, wgsLon) = wgsCoords[i]
            val gcj = GeoCoordMath.wgs84ToGcj02(
                com.zyfzsi.ninebotdash.core.navigation.NavigationGeoPoint(wgsLat, wgsLon)
            )
            val worldPx = GeoCoordMath.latLngToWorldPx(gcj, plan.zoom)

            val expectedPxX = ((worldPx.x - plan.minWorldX) * plan.renderScale).toFloat()
            val expectedPxY = ((worldPx.y - plan.minWorldY) * plan.renderScale).toFloat()
            val (actualX, actualY) = plan.alignedPoints[i]

            assertEquals("Point $i X mismatch", expectedPxX, actualX, 0.05f)
            assertEquals("Point $i Y mismatch", expectedPxY, actualY, 0.05f)

            // Every point must lie cleanly inside the canvas with margin
            assertTrue("Point $i X=$actualX out of bounds", actualX in 0f..widthPx.toFloat())
            assertTrue("Point $i Y=$actualY out of bounds", actualY in 0f..heightPx.toFloat())
        }
    }

    @Test
    fun computePosterBackdropPlanRejectsInsufficientPointsInvalidCoordsAndOomDimensions() {
        // <2 points -> null (strictly zero network requests)
        assertNull(AmapHDTileFetcher.computePosterBackdropPlan(emptyList(), 640, 360))
        assertNull(AmapHDTileFetcher.computePosterBackdropPlan(listOf(31.23 to 121.47), 640, 360))

        val validRoute = listOf(31.2304 to 121.4737, 31.2390 to 121.4910)

        // Non-positive or oversized OOM dimensions -> null
        assertNull(AmapHDTileFetcher.computePosterBackdropPlan(validRoute, 0, 360))
        assertNull(AmapHDTileFetcher.computePosterBackdropPlan(validRoute, 640, -10))
        assertNull(AmapHDTileFetcher.computePosterBackdropPlan(validRoute, 2049, 540))
        assertNull(AmapHDTileFetcher.computePosterBackdropPlan(validRoute, 540, 2049))

        // Non-finite coordinates -> null
        assertNull(
            AmapHDTileFetcher.computePosterBackdropPlan(
                listOf(Double.NaN to 121.4737, 31.2390 to 121.4910),
                640,
                360
            )
        )
        assertNull(
            AmapHDTileFetcher.computePosterBackdropPlan(
                listOf(31.2304 to Double.POSITIVE_INFINITY, 31.2390 to 121.4910),
                640,
                360
            )
        )
    }

    @Test
    fun posterBackdropRequestGuardPreventsToggleRacesAndBlocksLessThanTwoPoints() {
        val guard = PosterBackdropRequestGuard()

        // <2 points or showMapBackdrop=false must not issue a request ID
        assertNull(guard.beginRequest(showMapBackdrop = true, coordsCount = 0))
        assertNull(guard.beginRequest(showMapBackdrop = true, coordsCount = 1))
        assertNull(guard.beginRequest(showMapBackdrop = false, coordsCount = 20))

        // First valid fetch starts
        val req1 = guard.beginRequest(showMapBackdrop = true, coordsCount = 20)
        assertNotNull(req1)
        assertTrue(guard.isCurrent(req1!!, showMapBackdrop = true, coordsCount = 20))

        // User toggles maskStartEnd -> new fetch starts, req1 becomes stale immediately
        val req2 = guard.beginRequest(showMapBackdrop = true, coordsCount = 12)
        assertNotNull(req2)
        assertFalse(guard.isCurrent(req1, showMapBackdrop = true, coordsCount = 12))
        assertTrue(guard.isCurrent(req2!!, showMapBackdrop = true, coordsCount = 12))

        // User toggles showMapBackdrop OFF while req2 is in flight -> req2 is rejected
        assertNull(guard.beginRequest(showMapBackdrop = false, coordsCount = 12))
        assertFalse(guard.isCurrent(req2, showMapBackdrop = false, coordsCount = 12))
        assertFalse(guard.isCurrent(req2, showMapBackdrop = true, coordsCount = 12))

        // Dialog dispose invalidates active request
        val req3 = guard.beginRequest(showMapBackdrop = true, coordsCount = 12)!!
        assertTrue(guard.isCurrent(req3, showMapBackdrop = true, coordsCount = 12))
        guard.invalidate()
        assertFalse(guard.isCurrent(req3, showMapBackdrop = true, coordsCount = 12))
    }

    @Test
    fun resolvePosterRenderModeHandlesOnlineOfflineLoadingAndPrivacyHidden() {
        // Online + backdrop ready -> MAP_BACKDROP
        assertEquals(
            PosterRenderMode.MAP_BACKDROP,
            RideV3SharePosterRenderer.resolvePosterRenderMode(
                showMapBackdrop = true,
                coordsCount = 10,
                hasReadyBackdrop = true
            )
        )

        // Offline or still loading -> immediate VECTOR_FALLBACK (never blocks)
        assertEquals(
            PosterRenderMode.VECTOR_FALLBACK,
            RideV3SharePosterRenderer.resolvePosterRenderMode(
                showMapBackdrop = true,
                coordsCount = 10,
                hasReadyBackdrop = false
            )
        )

        // User switched off basemap -> VECTOR_FALLBACK even if stale backdrop exists
        assertEquals(
            PosterRenderMode.VECTOR_FALLBACK,
            RideV3SharePosterRenderer.resolvePosterRenderMode(
                showMapBackdrop = false,
                coordsCount = 10,
                hasReadyBackdrop = true
            )
        )

        // Privacy masking left <2 points -> ROUTE_HIDDEN_PRIVACY regardless of backdrop state
        assertEquals(
            PosterRenderMode.ROUTE_HIDDEN_PRIVACY,
            RideV3SharePosterRenderer.resolvePosterRenderMode(
                showMapBackdrop = true,
                coordsCount = 1,
                hasReadyBackdrop = true
            )
        )
        assertEquals(
            PosterRenderMode.ROUTE_HIDDEN_PRIVACY,
            RideV3SharePosterRenderer.resolvePosterRenderMode(
                showMapBackdrop = false,
                coordsCount = 0,
                hasReadyBackdrop = false
            )
        )
    }

    @Test
    fun computeVectorRouteOffsetsMapsCoordinatesWithinPaddedBounds() {
        val coords = listOf(
            31.2300 to 121.4700,
            31.2350 to 121.4750,
            31.2400 to 121.4820
        )
        val left = 100f
        val top = 200f
        val width = 800f
        val height = 450f
        val pad = 40f

        val offsets = RideV3SharePosterRenderer.computeVectorRouteOffsets(
            coords = coords,
            rectLeft = left,
            rectTop = top,
            rectWidth = width,
            rectHeight = height,
            paddingPx = pad
        )
        assertEquals(coords.size, offsets.size)
        for ((x, y) in offsets) {
            assertTrue("x=$x out of padded bounds", x in (left + pad - 0.1f)..(left + width - pad + 0.1f))
            assertTrue("y=$y out of padded bounds", y in (top + pad - 0.1f)..(top + height - pad + 0.1f))
        }
        // Higher latitude should have smaller Y (screen Y grows downward)
        assertTrue(offsets.last().second < offsets.first().second)
        // Higher longitude should have larger X
        assertTrue(offsets.last().first > offsets.first().first)

        // <2 points -> empty
        assertTrue(
            RideV3SharePosterRenderer.computeVectorRouteOffsets(
                coords = listOf(31.23 to 121.47),
                rectLeft = left,
                rectTop = top,
                rectWidth = width,
                rectHeight = height,
                paddingPx = pad
            ).isEmpty()
        )
    }

    @Test
    fun cleanupOldPosterFilesKeepsLatestNAndPreservesOtherExports() {
        val tempDir = Files.createTempDirectory("poster_cleanup_test").toFile()
        try {
            val baseTime = 1_700_000_000_000L
            val posterFiles = (1..5).map { idx ->
                File(tempDir, "NinebotDash-Poster-trip-$idx.png").apply {
                    writeText("png-$idx")
                    setLastModified(baseTime + idx * 10_000L)
                }
            }
            val gpxFile = File(tempDir, "trip-1.gpx").apply {
                writeText("<gpx/>")
                setLastModified(baseTime)
            }

            RideV3SharePosterRenderer.cleanupOldPosterFiles(tempDir, keepCount = 3)

            // Oldest 2 poster files deleted, newest 3 kept
            assertFalse(posterFiles[0].exists())
            assertFalse(posterFiles[1].exists())
            assertTrue(posterFiles[2].exists())
            assertTrue(posterFiles[3].exists())
            assertTrue(posterFiles[4].exists())
            // Non-poster export file untouched
            assertTrue(gpxFile.exists())
        } finally {
            tempDir.deleteRecursively()
        }
    }

    @Test
    fun computeCoveredTileCoordsUsesHalfOpenBoundsAtExact256Multiples() {
        // Exact multiples [0, 512) x [256, 768) must cover strictly 2x2 = 4 tiles (not 3x3 = 9)
        val exact = AmapHDTileFetcher.computeCoveredTileCoords(
            minWorldX = 0.0,
            maxWorldX = 512.0,
            minWorldY = 256.0,
            maxWorldY = 768.0,
            zoom = 16
        )
        assertEquals(
            listOf(0 to 1, 1 to 1, 0 to 2, 1 to 2),
            exact
        )

        // Crossing past 512 into 522 requires 3 columns x 3 rows = 9 tiles
        val crossed = AmapHDTileFetcher.computeCoveredTileCoords(
            minWorldX = 10.0,
            maxWorldX = 522.0,
            minWorldY = 266.0,
            maxWorldY = 778.0,
            zoom = 16
        )
        assertEquals(9, crossed.size)
    }

    @Test
    fun collectCompleteTilesOrNullRejectsPartialFailureAndAcceptsCompleteSet() {
        val executor = java.util.concurrent.Executors.newFixedThreadPool(2)
        try {
            val coords = listOf(10 to 20, 11 to 20, 10 to 21, 11 to 21)

            // 1 of 4 tiles fails (simulating weak network center tile miss) -> must return null
            val partial = AmapHDTileFetcher.collectCompleteTilesOrNull(
                coords = coords,
                executor = executor,
                fetchOne = { tx, ty -> if (tx == 11 && ty == 20) null else "tile_${tx}_${ty}" }
            )
            assertNull("Partial tile set must never be treated as complete", partial)

            // All 4 tiles succeed -> returns complete 4-tile list
            val complete = AmapHDTileFetcher.collectCompleteTilesOrNull(
                coords = coords,
                executor = executor,
                fetchOne = { tx, ty -> "tile_${tx}_${ty}" }
            )
            assertNotNull(complete)
            assertEquals(4, complete!!.size)
        } finally {
            executor.shutdownNow()
        }
    }

    @Test
    fun computePosterBackdropPlanLowersZoomDynamicallyForLongDistanceRouteWithoutClipping() {
        // ~150 km intercity ride: Shanghai (31.23, 121.47) -> Jiaxing -> Hangzhou (30.25, 120.15)
        // Spans >1.0 deg lat and >1.3 deg lon, which previously overflowed and clipped at z=10
        val longRoute = listOf(
            31.2304 to 121.4737,
            30.9800 to 121.1200,
            30.7460 to 120.7550,
            30.5000 to 120.4200,
            30.2500 to 120.1500
        )
        val widthPx = 960
        val heightPx = 540
        val plan = AmapHDTileFetcher.computePosterBackdropPlan(
            wgsCoords = longRoute,
            widthPx = widthPx,
            heightPx = heightPx
        )
        assertNotNull("Long-distance ride should dynamically lower zoom to fit canvas", plan)
        plan!!
        assertTrue(
            "Expected dynamic zoom < 10 for 150km ride, got zoom=${plan.zoom}",
            plan.zoom in AmapHDTileFetcher.POSTER_MIN_ZOOM..9
        )
        assertTrue(
            "tileCount=${plan.tileCoords.size} must stay within MAX_POSTER_TILES",
            plan.tileCoords.size in 1..AmapHDTileFetcher.MAX_POSTER_TILES
        )
        assertTrue(
            "All aligned points must stay strictly inside poster canvas without clipping",
            RideV3SharePosterRenderer.areAlignedPointsWithinCanvas(
                widthPx = plan.widthPx,
                heightPx = plan.heightPx,
                alignedPoints = plan.alignedPoints
            )
        )
    }

    @Test
    fun extremeUltraLongRouteReturnsNullPlanAndFallsBackToUnclippedVectorMode() {
        // Extreme ultra-long route spanning >100 deg longitude (cannot fit even at z=3 inside 960x540)
        val extremeRoute = listOf(
            31.2304 to 75.0,
            35.0000 to 120.0,
            39.9042 to 175.0
        )
        val plan = AmapHDTileFetcher.computePosterBackdropPlan(
            wgsCoords = extremeRoute,
            widthPx = 960,
            heightPx = 540
        )
        assertNull("Ultra-long route exceeding min-zoom canvas must return null for vector fallback", plan)

        // Both dialog preview and PNG export resolve to VECTOR_FALLBACK when backdrop is null
        assertEquals(
            PosterRenderMode.VECTOR_FALLBACK,
            RideV3SharePosterRenderer.resolvePosterRenderMode(
                showMapBackdrop = true,
                coordsCount = extremeRoute.size,
                hasReadyBackdrop = false
            )
        )

        // Vector fallback maps the entire route cleanly inside padded hero bounds without clipping
        val offsets = RideV3SharePosterRenderer.computeVectorRouteOffsets(
            coords = extremeRoute,
            rectLeft = 0f,
            rectTop = 0f,
            rectWidth = 960f,
            rectHeight = 540f,
            paddingPx = 44f
        )
        assertEquals(extremeRoute.size, offsets.size)
        assertTrue(
            RideV3SharePosterRenderer.areAlignedPointsWithinCanvas(
                widthPx = 960,
                heightPx = 540,
                alignedPoints = offsets
            )
        )

        // Defensive guard rejects any clipped alignedPoints (e.g., negative or > canvas width/height)
        assertFalse(
            RideV3SharePosterRenderer.areAlignedPointsWithinCanvas(
                widthPx = 960,
                heightPx = 540,
                alignedPoints = listOf(-12f to 100f, 480f to 270f, 975f to 400f)
            )
        )
    }
}
