// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.nav

import com.zyfzsi.ninebotdash.core.navigation.CyclingNavigationEngine
import com.zyfzsi.ninebotdash.core.navigation.GeoCoordMath
import com.zyfzsi.ninebotdash.core.navigation.NavigationGeoPoint
import com.zyfzsi.ninebotdash.core.navigation.NavigationManeuver
import com.zyfzsi.ninebotdash.core.navigation.NavigationRoute
import com.zyfzsi.ninebotdash.core.navigation.NavigationRouteStep
import com.zyfzsi.ninebotdash.core.navigation.NavigationTileAlignment
import com.zyfzsi.ninebotdash.core.navigation.NavigationTravelMode
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.concurrent.AbstractExecutorService
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.TimeUnit

class AndroidDarkMapTileManagerTest {

    @Test
    fun canResolveTilesRespectsApiKeyAndKeylessCustomTile() {
        assertFalse(
            AndroidDarkMapTileManager.canResolveTiles(
                apiKey = "",
                allowKeylessCustomTile = false,
                hasCustomTileFetcher = false
            )
        )
        assertFalse(
            AndroidDarkMapTileManager.canResolveTiles(
                apiKey = "   ",
                allowKeylessCustomTile = true,
                hasCustomTileFetcher = false
            )
        )
        assertFalse(
            AndroidDarkMapTileManager.canResolveTiles(
                apiKey = "",
                allowKeylessCustomTile = false,
                hasCustomTileFetcher = true
            )
        )
        assertTrue(
            AndroidDarkMapTileManager.canResolveTiles(
                apiKey = "",
                allowKeylessCustomTile = true,
                hasCustomTileFetcher = true
            )
        )
        assertTrue(
            AndroidDarkMapTileManager.canResolveTiles(
                apiKey = "amap-key-xyz",
                allowKeylessCustomTile = false,
                hasCustomTileFetcher = false
            )
        )
    }

    @Test
    fun custom2xTileRecordsLogicalSizePxWhileStaticMapUsesBitmapWidth() {
        // 2x custom HD minimap tile (1024x1024 physical for 512 logical) -> must record 512
        val minimapLogical = AndroidDarkMapTileManager.resolveCachedTileSizePx(
            fromCustomFetcher = true,
            requestedSizePx = AndroidDarkMapTileManager.TILE_SIZE_PX,
            bitmapWidth = 1024,
            bitmapHeight = 1024
        )
        assertEquals(AndroidDarkMapTileManager.TILE_SIZE_PX, minimapLogical)

        // 2x custom HD full-screen tile (2048x2048 physical for 1024 logical) -> must record 1024
        val fullScreenLogical = AndroidDarkMapTileManager.resolveCachedTileSizePx(
            fromCustomFetcher = true,
            requestedSizePx = AndroidDarkMapTileManager.FULL_SCREEN_TILE_SIZE_PX,
            bitmapWidth = 2048,
            bitmapHeight = 2048
        )
        assertEquals(AndroidDarkMapTileManager.FULL_SCREEN_TILE_SIZE_PX, fullScreenLogical)

        // Fallback scale=1 static map uses decoded bitmap width when square & >= 256
        val staticFallback = AndroidDarkMapTileManager.resolveCachedTileSizePx(
            fromCustomFetcher = false,
            requestedSizePx = AndroidDarkMapTileManager.TILE_SIZE_PX,
            bitmapWidth = 512,
            bitmapHeight = 512
        )
        assertEquals(512, staticFallback)
    }

    @Test
    fun cellMoveHoldsPreviousTileWhenLogicalTileSizeMatches() {
        val startPoint = NavigationGeoPoint(31.2304, 121.4737)
        val startCell = GeoCoordMath.quantizedTileCell(
            startPoint,
            AndroidDarkMapTileManager.TILE_ZOOM,
            AndroidDarkMapTileManager.GRID_STEP_PX
        )
        val movedWorld = GeoCoordMath.MercatorPixel(
            startCell.centerWorldPx.x + AndroidDarkMapTileManager.GRID_STEP_PX,
            startCell.centerWorldPx.y
        )
        val movedPoint = GeoCoordMath.worldPxToLatLng(movedWorld, AndroidDarkMapTileManager.TILE_ZOOM)
        val movedCell = GeoCoordMath.quantizedTileCell(
            movedPoint,
            AndroidDarkMapTileManager.TILE_ZOOM,
            AndroidDarkMapTileManager.GRID_STEP_PX
        )
        assertNotEquals(startCell.cacheKey, movedCell.cacheKey)

        // With fixed logical tileSizePx=512, previous tile is held smoothly across adjacent cell boundary
        assertTrue(
            AndroidDarkMapTileManager.canHoldPreviousTile(
                prevStyleMode = AndroidDarkMapTileManager.StyleMode.DARK_COCKPIT,
                reqStyleMode = AndroidDarkMapTileManager.StyleMode.DARK_COCKPIT,
                prevTileSizePx = AndroidDarkMapTileManager.TILE_SIZE_PX,
                reqSizePx = AndroidDarkMapTileManager.TILE_SIZE_PX,
                prevCell = startCell,
                gcjPoint = movedPoint,
                holdReachPx = 156.0
            )
        )

        // Regression guard: if physical 1024 were mistakenly stored for minimap reqSizePx=512, hold would fail
        assertFalse(
            AndroidDarkMapTileManager.canHoldPreviousTile(
                prevStyleMode = AndroidDarkMapTileManager.StyleMode.DARK_COCKPIT,
                reqStyleMode = AndroidDarkMapTileManager.StyleMode.DARK_COCKPIT,
                prevTileSizePx = 1024,
                reqSizePx = AndroidDarkMapTileManager.TILE_SIZE_PX,
                prevCell = startCell,
                gcjPoint = movedPoint,
                holdReachPx = 156.0
            )
        )
    }

    @Test
    fun partialTileFailureIsNotCachedPreservesPreviousValidTileAndRecoversOnRetry() {
        var nowSec = 10.0
        val startPoint = NavigationGeoPoint(31.2304, 121.4737)
        val startCell = GeoCoordMath.quantizedTileCell(
            startPoint,
            AndroidDarkMapTileManager.TILE_ZOOM,
            AndroidDarkMapTileManager.GRID_STEP_PX
        )
        // Move 70px east: crosses cell boundary (64px) into neighbor cell, while remaining inside HUD safe hold reach (>= 96px)
        val crossPoint = GeoCoordMath.worldPxToLatLng(
            GeoCoordMath.MercatorPixel(startCell.centerWorldPx.x + 70.0, startCell.centerWorldPx.y),
            AndroidDarkMapTileManager.TILE_ZOOM
        )
        val neighborCell = GeoCoordMath.quantizedTileCell(
            crossPoint,
            AndroidDarkMapTileManager.TILE_ZOOM,
            AndroidDarkMapTileManager.GRID_STEP_PX
        )
        assertNotEquals(startCell.cacheKey, neighborCell.cacheKey)

        var neighborNetworkRecovered = false
        var neighborAttempts = 0
        val core = AndroidDarkMapTileManager.DarkMapTileCacheCore<String>(
            executor = ImmediateExecutorService(),
            clockSec = { nowSec },
            retryCooldownSec = 8.0,
            fetcher = { cell, sizePx, _, _ ->
                if (cell.cacheKey == neighborCell.cacheKey) {
                    neighborAttempts++
                    if (!neighborNetworkRecovered) {
                        null // simulates partial tile failure rejected by AmapHDTileFetcher
                    } else {
                        AndroidDarkMapTileManager.FetchOutcome("tile_${cell.cacheKey}", sizePx)
                    }
                } else {
                    AndroidDarkMapTileManager.FetchOutcome("tile_${cell.cacheKey}", sizePx)
                }
            }
        )

        // Warm initial cell A
        core.resolveTile(startPoint, cleanKey = "", uptimeSec = nowSec)
        val tileA = core.resolveTile(startPoint, cleanKey = "", uptimeSec = nowSec)
        assertEquals(startCell.cacheKey, tileA?.cell?.cacheKey)
        assertEquals(1, core.cachedCount())
        assertEquals(0, core.inFlightCount())

        // Cross into neighbor cell while network drops a sub-tile -> must NOT cache incomplete tile,
        // and MUST preserve valid previous tile A within unified HUD hold reach
        val heldDuringFailure = core.resolveTile(crossPoint, cleanKey = "", uptimeSec = nowSec)
        assertEquals(startCell.cacheKey, heldDuringFailure?.cell?.cacheKey)
        assertEquals(1, core.cachedCount())
        assertEquals(0, core.inFlightCount())
        assertEquals(1, neighborAttempts)

        // Still inside cooldown -> does not hammer failed cell, keeps holding valid tile A
        nowSec += 3.0
        val heldDuringCooldown = core.resolveTile(crossPoint, cleanKey = "", uptimeSec = nowSec)
        assertEquals(startCell.cacheKey, heldDuringCooldown?.cell?.cacheKey)
        assertEquals(1, neighborAttempts)

        // Network recovers and cooldown expires -> retries automatically and caches complete neighbor tile
        neighborNetworkRecovered = true
        nowSec += 6.0
        core.resolveTile(crossPoint, cleanKey = "", uptimeSec = nowSec)
        val recoveredTile = core.resolveTile(crossPoint, cleanKey = "", uptimeSec = nowSec)
        assertEquals(neighborCell.cacheKey, recoveredTile?.cell?.cacheKey)
        assertEquals(2, neighborAttempts)
        assertEquals(2, core.cachedCount())
        assertEquals(0, core.inFlightCount())
    }

    @Test
    fun immediateCompletionAndClearCacheRaceNeverLeaksInFlightSlots() {
        // Part A: synchronous/immediate completion before caller re-acquires lock must never leak slots
        val fastCore = AndroidDarkMapTileManager.DarkMapTileCacheCore<String>(
            executor = ImmediateExecutorService(),
            clockSec = { 100.0 },
            fetcher = { cell, sizePx, _, _ ->
                AndroidDarkMapTileManager.FetchOutcome("fast_${cell.cacheKey}", sizePx)
            }
        )
        val originWorld = GeoCoordMath.latLngToWorldPx(
            NavigationGeoPoint(31.2304, 121.4737),
            AndroidDarkMapTileManager.TILE_ZOOM
        )
        for (i in 0 until 10) {
            val pt = GeoCoordMath.worldPxToLatLng(
                GeoCoordMath.MercatorPixel(
                    originWorld.x + i * AndroidDarkMapTileManager.GRID_STEP_PX,
                    originWorld.y
                ),
                AndroidDarkMapTileManager.TILE_ZOOM
            )
            fastCore.resolveTile(pt, cleanKey = "", uptimeSec = 100.0 + i)
            assertEquals("inFlight leaked at step $i", 0, fastCore.inFlightCount())
        }
        assertTrue("Expected >= 10 distinct cached tiles", fastCore.cachedCount() >= 10)

        // Part B: clearCache() while task 1 is in flight, then new task 2 reserved for same cell ->
        // completing old task 1 must NOT delete task 2's reservation or pollute cache
        val manualExec = ManualQueueExecutorService()
        var version = 1
        val raceCore = AndroidDarkMapTileManager.DarkMapTileCacheCore<String>(
            executor = manualExec,
            clockSec = { 200.0 },
            fetcher = { _, sizePx, _, _ ->
                AndroidDarkMapTileManager.FetchOutcome("v$version", sizePx)
            }
        )
        val pt = NavigationGeoPoint(31.2304, 121.4737)
        raceCore.resolveTile(pt, cleanKey = "", uptimeSec = 200.0)
        assertEquals(1, raceCore.inFlightCount())
        assertEquals(1, manualExec.queuedCount())

        // Invalidate generation while task 1 is still pending, then schedule fresh task 2 for same cell
        raceCore.clearCache()
        assertEquals(0, raceCore.inFlightCount())
        version = 2
        raceCore.resolveTile(pt, cleanKey = "", uptimeSec = 201.0)
        assertEquals(1, raceCore.inFlightCount())
        assertEquals(2, manualExec.queuedCount())

        // Execute stale task 1 first -> must NOT release task 2's slot or write "v1"
        manualExec.runNext()
        assertEquals(1, raceCore.inFlightCount())
        assertEquals(0, raceCore.cachedCount())

        // Execute task 2 -> cleanly releases slot and writes "v2"
        manualExec.runNext()
        assertEquals(0, raceCore.inFlightCount())
        assertEquals(1, raceCore.cachedCount())
        val finalTile = raceCore.resolveTile(pt, cleanKey = "", uptimeSec = 202.0)
        assertEquals("v2", finalTile?.payload)
    }

    @Test
    fun rejectedExecutionReleasesReservedSlotWithoutLeakingConcurrency() {
        val flakyExec = RejectingThenImmediateExecutorService(rejectCount = 2)
        val core = AndroidDarkMapTileManager.DarkMapTileCacheCore<String>(
            executor = flakyExec,
            clockSec = { 50.0 },
            fetcher = { cell, sizePx, _, _ ->
                AndroidDarkMapTileManager.FetchOutcome("ok_${cell.cacheKey}", sizePx)
            }
        )
        val pt = NavigationGeoPoint(31.2304, 121.4737)

        // First two attempts hit RejectedExecutionException -> slots must be released immediately
        core.resolveTile(pt, cleanKey = "", uptimeSec = 50.0)
        assertEquals(0, core.inFlightCount())
        core.resolveTile(pt, cleanKey = "", uptimeSec = 51.0)
        assertEquals(0, core.inFlightCount())

        // Third attempt succeeds cleanly because concurrency slots were never leaked
        core.resolveTile(pt, cleanKey = "", uptimeSec = 52.0)
        assertEquals(0, core.inFlightCount())
        assertEquals(1, core.cachedCount())
        val hit = core.resolveTile(pt, cleanKey = "", uptimeSec = 53.0)
        assertTrue(hit != null && hit.payload.startsWith("ok_"))
    }

    @Test
    fun crossGridMovementPrefetchesNeighborAndKeepsHudBackdropVisibleWithoutLooseningClipping() {
        // 1) Verify HUD clipping threshold is NOT loosened and stays 1:1 unified with tile hold reach
        val maxAllowedAt08 = CyclingNavigationEngine
            .maxTileBackdropOffsetPx(AndroidDarkMapTileManager.TILE_SIZE_PX, 0.8)
        assertEquals(119.875, maxAllowedAt08, 1e-3)
        assertEquals(
            maxAllowedAt08,
            AndroidDarkMapTileManager.computeHoldReachPx(AndroidDarkMapTileManager.TILE_SIZE_PX, 0.8),
            1e-6
        )

        // Confirm CyclingNavigationEngine STILL rejects a stale tile beyond maxAllowedOffset (no clipping hack)
        val strictEngine = CyclingNavigationEngine()
        val wgsOrigin = NavigationGeoPoint(31.2304, 121.4737)
        val gcjOrigin = GeoCoordMath.wgs84ToGcj02(wgsOrigin)
        val originWorld = GeoCoordMath.latLngToWorldPx(gcjOrigin, AndroidDarkMapTileManager.TILE_ZOOM)
        val farTileCenter = GeoCoordMath.MercatorPixel(originWorld.x - 165.0, originWorld.y)
        val rejectedHud = strictEngine.update(
            wgs84Point = wgsOrigin,
            gpsAccuracyMeters = 5.0,
            headingDegrees = 90.0,
            speedKmh = 45.0,
            uptime = 1.0,
            tileAlignment = NavigationTileAlignment(
                zoom = AndroidDarkMapTileManager.TILE_ZOOM,
                centerWorldPx = farTileCenter,
                token = 1,
                tileSizePx = AndroidDarkMapTileManager.TILE_SIZE_PX
            ),
            fixUptime = 1.0
        ).hudState
        assertFalse("Clipping threshold must not be loosened for out-of-range tiles", rejectedHud.hasMapBackdrop)

        // 2) Continuous movement across 3 grid boundaries with proactive prefetch: zero flash-white frames
        val engine = CyclingNavigationEngine()
        val core = AndroidDarkMapTileManager.DarkMapTileCacheCore<String>(
            executor = ImmediateExecutorService(),
            clockSec = { 10.0 },
            fetcher = { cell, sizePx, _, _ ->
                AndroidDarkMapTileManager.FetchOutcome("tile_${cell.cacheKey}", sizePx)
            }
        )

        val startCell = GeoCoordMath.quantizedTileCell(
            gcjOrigin,
            AndroidDarkMapTileManager.TILE_ZOOM,
            AndroidDarkMapTileManager.GRID_STEP_PX
        )
        // Warm start cell before ride begins
        core.resolveTile(
            gcjPoint = startCell.center,
            cleanKey = "",
            uptimeSec = 1.0,
            effectiveScale = engine.currentTileEffectiveScale(startCell.center.latitude, AndroidDarkMapTileManager.TILE_ZOOM)
        )

        var sawPrefetchBeforeCrossing = false
        val visitedCells = HashSet<String>()
        // Step east in 16px increments across 400px (>3 grid boundaries of 128px each)
        for (step in 0..25) {
            val offsetX = step * 16.0
            val gcjPt = GeoCoordMath.worldPxToLatLng(
                GeoCoordMath.MercatorPixel(startCell.centerWorldPx.x + offsetX, startCell.centerWorldPx.y),
                AndroidDarkMapTileManager.TILE_ZOOM
            )
            // Inverse approximate WGS-84 point whose wgs84ToGcj02 lands on gcjPt (within <1m)
            val delta = GeoCoordMath.wgs84ToGcj02(gcjPt)
            val approxWgs = NavigationGeoPoint(
                latitude = gcjPt.latitude - (delta.latitude - gcjPt.latitude),
                longitude = gcjPt.longitude - (delta.longitude - gcjPt.longitude)
            )
            val actualGcj = GeoCoordMath.wgs84ToGcj02(approxWgs)
            val curCell = GeoCoordMath.quantizedTileCell(
                actualGcj,
                AndroidDarkMapTileManager.TILE_ZOOM,
                AndroidDarkMapTileManager.GRID_STEP_PX
            )
            visitedCells.add(curCell.cacheKey)

            val effScale = engine.currentTileEffectiveScale(actualGcj.latitude, AndroidDarkMapTileManager.TILE_ZOOM)
            val resolved = core.resolveTile(
                gcjPoint = actualGcj,
                cleanKey = "",
                uptimeSec = 2.0 + step,
                effectiveScale = effScale
            )
            if (curCell.cacheKey == startCell.cacheKey && offsetX >= 40.0 && core.cachedCount() >= 2) {
                sawPrefetchBeforeCrossing = true
            }
            assertTrue("Expected valid tile at step $step (offsetX=$offsetX)", resolved != null)

            val out = engine.update(
                wgs84Point = approxWgs,
                gpsAccuracyMeters = 4.0,
                headingDegrees = 90.0,
                speedKmh = 30.0,
                uptime = 2.0 + step,
                tileAlignment = NavigationTileAlignment(
                    zoom = resolved!!.cell.zoom,
                    centerWorldPx = resolved.cell.centerWorldPx,
                    token = resolved.token,
                    tileSizePx = resolved.tileSizePx
                ),
                fixUptime = 2.0 + step
            )
            assertTrue(
                "HUD flashed white (hasMapBackdrop=false) at step=$step offsetX=$offsetX cell=${curCell.cacheKey}",
                out.hudState.hasMapBackdrop
            )
        }
        assertTrue("Expected proactive prefetch before crossing first cell boundary", sawPrefetchBeforeCrossing)
        assertTrue("Expected crossing >= 3 grid cells, visited=${visitedCells.size}", visitedCells.size >= 3)
    }

    @Test
    fun diagonalMovementReservesForegroundSlotPrioritizesDiagonalCellAndPromotesInFlightPrefetch() {
        val startPoint = NavigationGeoPoint(31.2304, 121.4737)
        val startCell = GeoCoordMath.quantizedTileCell(
            startPoint,
            AndroidDarkMapTileManager.TILE_ZOOM,
            AndroidDarkMapTileManager.GRID_STEP_PX
        )
        val diagPointInsideStart = GeoCoordMath.worldPxToLatLng(
            GeoCoordMath.MercatorPixel(startCell.centerWorldPx.x + 44.0, startCell.centerWorldPx.y + 44.0),
            AndroidDarkMapTileManager.TILE_ZOOM
        )
        val diagNeighborPoint = GeoCoordMath.worldPxToLatLng(
            GeoCoordMath.MercatorPixel(
                startCell.centerWorldPx.x + AndroidDarkMapTileManager.GRID_STEP_PX,
                startCell.centerWorldPx.y + AndroidDarkMapTileManager.GRID_STEP_PX
            ),
            AndroidDarkMapTileManager.TILE_ZOOM
        )
        val diagNeighborCell = GeoCoordMath.quantizedTileCell(
            diagNeighborPoint,
            AndroidDarkMapTileManager.TILE_ZOOM,
            AndroidDarkMapTileManager.GRID_STEP_PX
        )
        val farPrimaryPoint = GeoCoordMath.worldPxToLatLng(
            GeoCoordMath.MercatorPixel(
                startCell.centerWorldPx.x + AndroidDarkMapTileManager.GRID_STEP_PX * 3,
                startCell.centerWorldPx.y + AndroidDarkMapTileManager.GRID_STEP_PX * 3
            ),
            AndroidDarkMapTileManager.TILE_ZOOM
        )
        val farPrimaryCell = GeoCoordMath.quantizedTileCell(
            farPrimaryPoint,
            AndroidDarkMapTileManager.TILE_ZOOM,
            AndroidDarkMapTileManager.GRID_STEP_PX
        )

        // 1) Diagonal cell (stepX, stepY) must be prioritized FIRST in approaching prefetch candidates
        val candidates = AndroidDarkMapTileManager.computeApproachingPrefetchCells(
            diagPointInsideStart,
            startCell,
            AndroidDarkMapTileManager.GRID_STEP_PX
        )
        assertTrue("Expected at least 3 diagonal+orthogonal candidates", candidates.size >= 3)
        assertEquals("Diagonal cell must be prioritized first", diagNeighborCell.cacheKey, candidates.first().cacheKey)

        // 2) With maxConcurrentFetches=2, prefetch must consume at most 1 slot (leaving >=1 for foreground)
        val manualExec = ManualQueueExecutorService()
        val fetchedKeys = mutableListOf<String>()
        val core = AndroidDarkMapTileManager.DarkMapTileCacheCore<String>(
            executor = manualExec,
            clockSec = { 100.0 },
            maxConcurrentFetches = 2,
            fetcher = { cell, sizePx, _, _ ->
                fetchedKeys.add(cell.cacheKey)
                AndroidDarkMapTileManager.FetchOutcome("tile_${cell.cacheKey}", sizePx)
            }
        )

        // Warm start cell
        core.resolveTile(startCell.center, cleanKey = "", uptimeSec = 100.0)
        assertEquals(1, manualExec.queuedCount())
        manualExec.runNext()
        assertEquals(0, core.inFlightCount())
        assertEquals(1, core.cachedCount())

        // Move diagonally inside start cell -> schedules ONLY 1 prefetch (diagonal cell), reserving 1 foreground slot
        core.resolveTile(diagPointInsideStart, cleanKey = "", uptimeSec = 101.0)
        assertEquals("Prefetch must reserve at least 1 slot for foreground", 1, core.inFlightCount())
        assertEquals(1, manualExec.queuedCount())

        // 3) Rider crosses into the diagonal cell while its prefetch is still in flight ->
        //    must promote/reuse the in-flight prefetch without submitting a duplicate fetch
        core.resolveTile(diagNeighborPoint, cleanKey = "", uptimeSec = 102.0)
        assertEquals("Primary hit on in-flight prefetch must not duplicate fetch", 1, core.inFlightCount())
        assertEquals(1, manualExec.queuedCount())

        // Execute the promoted diagonal fetch -> must populate cache & become active tile with 0 in-flight leak
        manualExec.runNext()
        assertEquals(0, core.inFlightCount())
        assertEquals(diagNeighborCell.cacheKey, fetchedKeys.last())
        val diagResolved = core.resolveTile(diagNeighborPoint, cleanKey = "", uptimeSec = 103.0)
        assertEquals(diagNeighborCell.cacheKey, diagResolved?.cell?.cacheKey)

        // 4) Trigger a fresh prefetch (occupying the 1 prefetch slot), then issue a different primary request ->
        //    foreground primary request MUST still be accepted immediately via the reserved slot
        val diagPointInsideNeighbor = GeoCoordMath.worldPxToLatLng(
            GeoCoordMath.MercatorPixel(
                diagNeighborCell.centerWorldPx.x + 44.0,
                diagNeighborCell.centerWorldPx.y + 44.0
            ),
            AndroidDarkMapTileManager.TILE_ZOOM
        )
        core.resolveTile(diagPointInsideNeighbor, cleanKey = "", uptimeSec = 104.0)
        assertEquals(1, core.inFlightCount())
        assertEquals(1, manualExec.queuedCount())

        core.resolveTile(farPrimaryPoint, cleanKey = "", uptimeSec = 105.0)
        assertEquals("Foreground request must use reserved slot while prefetch is in flight", 2, core.inFlightCount())
        assertEquals(2, manualExec.queuedCount())

        // Drain both tasks -> zero leaked slots and far primary cell cached
        manualExec.runNext()
        manualExec.runNext()
        assertEquals(0, core.inFlightCount())
        val farResolved = core.resolveTile(farPrimaryPoint, cleanKey = "", uptimeSec = 106.0)
        assertEquals(farPrimaryCell.cacheKey, farResolved?.cell?.cacheKey)
    }

    @Test
    fun previewTileEffectiveScaleMatchesCurrentFrameUpdateWithoutLag() {
        val wgsOrigin = NavigationGeoPoint(31.2304, 121.4737)
        val gcjOrigin = GeoCoordMath.wgs84ToGcj02(wgsOrigin)
        val startCell = GeoCoordMath.quantizedTileCell(
            gcjOrigin,
            AndroidDarkMapTileManager.TILE_ZOOM,
            AndroidDarkMapTileManager.GRID_STEP_PX
        )
        val align = NavigationTileAlignment(
            zoom = AndroidDarkMapTileManager.TILE_ZOOM,
            centerWorldPx = startCell.centerWorldPx,
            token = 1,
            tileSizePx = AndroidDarkMapTileManager.TILE_SIZE_PX
        )

        // Part A: Free-ride (idle) mode speed jump from 15 km/h -> 55 km/h
        val freeRideEngine = CyclingNavigationEngine()
        freeRideEngine.update(
            wgs84Point = wgsOrigin,
            gpsAccuracyMeters = 4.0,
            headingDegrees = 90.0,
            speedKmh = 15.0,
            uptime = 1.0,
            tileAlignment = align,
            fixUptime = 1.0
        )
        val staleFreeRideScale = freeRideEngine.currentTileEffectiveScale(
            latitude = gcjOrigin.latitude,
            tileZoom = AndroidDarkMapTileManager.TILE_ZOOM
        )
        val previewFreeRideScale1 = freeRideEngine.previewTileEffectiveScale(
            latitude = gcjOrigin.latitude,
            speedKmh = 55.0,
            uptime = 1.5,
            tileZoom = AndroidDarkMapTileManager.TILE_ZOOM
        )
        val previewFreeRideScale2 = freeRideEngine.previewTileEffectiveScale(
            latitude = gcjOrigin.latitude,
            speedKmh = 55.0,
            uptime = 1.5,
            tileZoom = AndroidDarkMapTileManager.TILE_ZOOM
        )
        assertEquals("previewTileEffectiveScale must be read-only / idempotent", previewFreeRideScale1, previewFreeRideScale2, 1e-9)
        assertNotEquals("Pre-update scale lags behind speed jump", staleFreeRideScale, previewFreeRideScale1)

        val freeRideOut = freeRideEngine.update(
            wgs84Point = wgsOrigin,
            gpsAccuracyMeters = 4.0,
            headingDegrees = 90.0,
            speedKmh = 55.0,
            uptime = 1.5,
            tileAlignment = align,
            fixUptime = 1.5
        )
        assertTrue(freeRideOut.hudState.hasMapBackdrop)
        assertEquals(
            "previewTileEffectiveScale must match current-frame update() scale in free-ride mode",
            freeRideOut.hudState.mapBackdropScale,
            previewFreeRideScale1,
            1e-6
        )

        // Part B: Active-route mode speed jump from 15 km/h -> 70 km/h (with distToTurn > 110m)
        val routeEngine = CyclingNavigationEngine()
        val routeEndGcj = NavigationGeoPoint(gcjOrigin.latitude, gcjOrigin.longitude + 0.01)
        val route = NavigationRoute(
            travelMode = NavigationTravelMode.ELECTROBIKE,
            origin = gcjOrigin,
            destination = routeEndGcj,
            destinationName = "测试终点",
            totalDistanceMeters = 950.0,
            totalDurationSeconds = 120.0,
            steps = listOf(
                NavigationRouteStep(
                    instruction = "向东直行",
                    roadName = "测试路",
                    orientation = "东",
                    distanceMeters = 950.0,
                    durationSeconds = 120.0,
                    maneuver = NavigationManeuver.STRAIGHT,
                    rawAction = "直行",
                    polyline = listOf(gcjOrigin, routeEndGcj)
                )
            )
        )
        routeEngine.startRoute(route, uptime = 10.0)
        routeEngine.update(
            wgs84Point = wgsOrigin,
            gpsAccuracyMeters = 4.0,
            headingDegrees = 90.0,
            speedKmh = 15.0,
            uptime = 10.0,
            tileAlignment = align,
            fixUptime = 10.0
        )
        val staleRouteScale = routeEngine.currentTileEffectiveScale(
            latitude = gcjOrigin.latitude,
            tileZoom = AndroidDarkMapTileManager.TILE_ZOOM
        )
        val previewRouteScale = routeEngine.previewTileEffectiveScale(
            latitude = gcjOrigin.latitude,
            speedKmh = 70.0,
            uptime = 10.45,
            tileZoom = AndroidDarkMapTileManager.TILE_ZOOM
        )
        assertNotEquals("Pre-update active-route scale lags behind speed jump", staleRouteScale, previewRouteScale)

        val routeOut = routeEngine.update(
            wgs84Point = wgsOrigin,
            gpsAccuracyMeters = 4.0,
            headingDegrees = 90.0,
            speedKmh = 70.0,
            uptime = 10.45,
            tileAlignment = align,
            fixUptime = 10.45
        )
        assertTrue(routeOut.hudState.hasMapBackdrop)
        assertEquals(
            "previewTileEffectiveScale must match current-frame update() scale in active-route mode",
            routeOut.hudState.mapBackdropScale,
            previewRouteScale,
            1e-6
        )
    }

    @Test
    fun approachingTurnAutoZoomUsesSameFrameRouteMatchAndScaleWithoutDroppingBackdrop() {
        val originGcj = NavigationGeoPoint(31.2304, 121.4737)
        val tileMpp = GeoCoordMath.metersPerPixel(originGcj.latitude, AndroidDarkMapTileManager.TILE_ZOOM)
        val originWorld = GeoCoordMath.latLngToWorldPx(originGcj, AndroidDarkMapTileManager.TILE_ZOOM)

        // Straight 500 m eastbound leg followed by right turn south (200 m)
        val leg1Meters = 500.0
        val leg1Px = leg1Meters / tileMpp
        val turnGcj = GeoCoordMath.worldPxToLatLng(
            GeoCoordMath.MercatorPixel(originWorld.x + leg1Px, originWorld.y),
            AndroidDarkMapTileManager.TILE_ZOOM
        )
        val destGcj = GeoCoordMath.worldPxToLatLng(
            GeoCoordMath.MercatorPixel(originWorld.x + leg1Px, originWorld.y + 200.0 / tileMpp),
            AndroidDarkMapTileManager.TILE_ZOOM
        )
        val route = NavigationRoute(
            travelMode = NavigationTravelMode.ELECTROBIKE,
            origin = originGcj,
            destination = destGcj,
            destinationName = "测试转弯终点",
            totalDistanceMeters = 700.0,
            totalDurationSeconds = 70.0,
            steps = listOf(
                NavigationRouteStep(
                    instruction = "向东直行 500 米右转",
                    roadName = "测试东路",
                    orientation = "东",
                    distanceMeters = 500.0,
                    durationSeconds = 50.0,
                    maneuver = NavigationManeuver.RIGHT,
                    rawAction = "右转",
                    polyline = listOf(originGcj, turnGcj)
                ),
                NavigationRouteStep(
                    instruction = "向南直行 200 米到达终点",
                    roadName = "测试南路",
                    orientation = "南",
                    distanceMeters = 200.0,
                    durationSeconds = 20.0,
                    maneuver = NavigationManeuver.ARRIVE,
                    rawAction = "到达",
                    polyline = listOf(turnGcj, destGcj)
                )
            )
        )

        fun approxGcjToWgs(gcj: NavigationGeoPoint): NavigationGeoPoint {
            var wgs = gcj
            repeat(4) {
                val mapped = GeoCoordMath.wgs84ToGcj02(wgs)
                wgs = NavigationGeoPoint(
                    latitude = wgs.latitude - (mapped.latitude - gcj.latitude),
                    longitude = wgs.longitude - (mapped.longitude - gcj.longitude)
                )
            }
            return wgs
        }

        // Frame 1: ~112 m before turn (>= 110 m -> 45 km/h targetMpp = 2.30, effectiveScale ~0.89)
        val pos112Gcj = GeoCoordMath.worldPxToLatLng(
            GeoCoordMath.MercatorPixel(originWorld.x + (leg1Meters - 112.0) / tileMpp, originWorld.y),
            AndroidDarkMapTileManager.TILE_ZOOM
        )
        val pos112Wgs = approxGcjToWgs(pos112Gcj)

        // Frame 2: ~106 m before turn (< 110 m -> triggers turn auto-zoom targetMpp = 1.25)
        val pos106Gcj = GeoCoordMath.worldPxToLatLng(
            GeoCoordMath.MercatorPixel(originWorld.x + (leg1Meters - 106.0) / tileMpp, originWorld.y),
            AndroidDarkMapTileManager.TILE_ZOOM
        )
        val pos106Wgs = approxGcjToWgs(pos106Gcj)

        val engine = CyclingNavigationEngine()
        engine.startRoute(route, uptime = 800.0)

        var frame1Scale = 0.0
        val out1 = engine.update(
            wgs84Point = pos112Wgs,
            gpsAccuracyMeters = 4.0,
            headingDegrees = 90.0,
            speedKmh = 45.0,
            uptime = 801.0,
            tileZoom = AndroidDarkMapTileManager.TILE_ZOOM,
            fixUptime = 801.0,
            resolveTileAlignment = { query ->
                frame1Scale = query.effectiveScale
                val cell = GeoCoordMath.quantizedTileCell(
                    query.gcjPoint,
                    query.zoom,
                    AndroidDarkMapTileManager.GRID_STEP_PX
                )
                NavigationTileAlignment(
                    zoom = cell.zoom,
                    centerWorldPx = cell.centerWorldPx,
                    token = 1,
                    tileSizePx = AndroidDarkMapTileManager.TILE_SIZE_PX
                )
            }
        )
        assertTrue("Frame 1 must be > 110 m before turn", out1.hudState.nextTurnDistanceMeters > 110.0)
        assertEquals(out1.hudState.mapBackdropScale, frame1Scale, 1e-6)
        assertTrue(out1.hudState.hasMapBackdrop)

        // Warm an old tile whose center is strictly beyond stale Frame-1 maxSafeOffset (~133.6 px)
        // yet inside Frame-2 post-zoom maxSafeOffset (~171 px), with new cell fetch queued/in-flight.
        val pos106World = GeoCoordMath.latLngToWorldPx(pos106Gcj, AndroidDarkMapTileManager.TILE_ZOOM)
        val staleMaxSafe = CyclingNavigationEngine.maxTileBackdropOffsetPx(
            AndroidDarkMapTileManager.TILE_SIZE_PX,
            frame1Scale
        )
        val rawOldSeed = GeoCoordMath.worldPxToLatLng(
            GeoCoordMath.MercatorPixel(pos106World.x - 140.0, pos106World.y),
            AndroidDarkMapTileManager.TILE_ZOOM
        )
        val rawOldCell = GeoCoordMath.quantizedTileCell(
            rawOldSeed,
            AndroidDarkMapTileManager.TILE_ZOOM,
            AndroidDarkMapTileManager.GRID_STEP_PX
        )
        val warmWorld = if (kotlin.math.abs(pos106World.x - rawOldCell.centerWorldPx.x) > staleMaxSafe + 2.0) {
            rawOldCell.centerWorldPx
        } else {
            GeoCoordMath.MercatorPixel(
                rawOldCell.centerWorldPx.x - AndroidDarkMapTileManager.GRID_STEP_PX,
                rawOldCell.centerWorldPx.y
            )
        }
        val warmGcj = GeoCoordMath.worldPxToLatLng(warmWorld, AndroidDarkMapTileManager.TILE_ZOOM)

        val manualExec = ManualQueueExecutorService()
        val core = AndroidDarkMapTileManager.DarkMapTileCacheCore<String>(
            executor = manualExec,
            clockSec = { 801.5 },
            fetcher = { cell, sizePx, _, _ ->
                AndroidDarkMapTileManager.FetchOutcome("tile_${cell.cacheKey}", sizePx)
            }
        )
        core.resolveTile(warmGcj, cleanKey = "", uptimeSec = 801.0, effectiveScale = frame1Scale)
        manualExec.runNext()
        val oldTile = core.resolveTile(warmGcj, cleanKey = "", uptimeSec = 801.1, effectiveScale = frame1Scale)
        assertTrue("Expected warm old tile cached", oldTile != null)

        val actualOffsetPx = kotlin.math.abs(pos106World.x - oldTile!!.cell.centerWorldPx.x)
        assertTrue("Test geometry must exceed stale pre-zoom safe reach", actualOffsetPx > staleMaxSafe)

        // Frame 2 (45 km/h, distToTurn ~106 m < 110 m): single-frame pipeline resolves tile with post-zoom scale
        var frame2Scale = 0.0
        var frame2Camera: NavigationGeoPoint? = null
        var resolvedTokenFrame2: Int? = null
        val out2 = engine.update(
            wgs84Point = pos106Wgs,
            gpsAccuracyMeters = 4.0,
            headingDegrees = 90.0,
            speedKmh = 45.0,
            uptime = 801.5,
            tileZoom = AndroidDarkMapTileManager.TILE_ZOOM,
            fixUptime = 801.5,
            resolveTileAlignment = { query ->
                frame2Camera = query.gcjPoint
                frame2Scale = query.effectiveScale
                val tile = core.resolveTile(
                    gcjPoint = query.gcjPoint,
                    cleanKey = "",
                    uptimeSec = 801.5,
                    effectiveScale = query.effectiveScale
                )
                resolvedTokenFrame2 = tile?.token
                tile?.let {
                    NavigationTileAlignment(
                        zoom = it.cell.zoom,
                        centerWorldPx = it.cell.centerWorldPx,
                        token = it.token,
                        tileSizePx = it.tileSizePx
                    )
                }
            }
        )

        assertTrue("Frame 2 must cross 110 m turn auto-zoom threshold", out2.hudState.nextTurnDistanceMeters < 110.0)
        assertTrue("Frame 2 tile query must receive zoomed-in scale", frame2Scale > frame1Scale + 0.25)
        assertEquals(
            "Tile query effectiveScale must match same-frame HUD projection scale 1:1",
            out2.hudState.mapBackdropScale,
            frame2Scale,
            1e-6
        )
        assertTrue("Camera center must be passed to tile resolver", frame2Camera != null)
        assertEquals("Old tile must be preserved instead of prematurely discarded", oldTile.token, resolvedTokenFrame2)
        assertTrue("HUD must not drop map backdrop when approaching turn at 45 km/h", out2.hudState.hasMapBackdrop)
    }

    @Test
    fun fullScreenArrivalTransitionUsesFreeRideCameraAndScaleWithoutDroppingBackdrop() {
        val anchorGcj = NavigationGeoPoint(31.2304, 121.4737)
        val oldCell = GeoCoordMath.quantizedTileCell(
            anchorGcj,
            AndroidDarkMapTileManager.TILE_ZOOM,
            AndroidDarkMapTileManager.FULL_SCREEN_GRID_STEP_PX
        )
        val tileMpp = GeoCoordMath.metersPerPixel(oldCell.center.latitude, AndroidDarkMapTileManager.TILE_ZOOM)

        val zoomAlpha = 1.0 - kotlin.math.exp(-0.5 / 0.45)
        val expectedArrivedMpp = 1.25 + (1.6 - 1.25) * zoomAlpha
        val expectedArrivedScale = CyclingNavigationEngine.computeEffectiveScale(
            latitude = oldCell.center.latitude,
            tileZoom = AndroidDarkMapTileManager.TILE_ZOOM,
            metersPerPx = expectedArrivedMpp
        )
        val arrivedMaxSafe = CyclingNavigationEngine.maxTileBackdropOffsetPx(
            AndroidDarkMapTileManager.FULL_SCREEN_TILE_SIZE_PX,
            expectedArrivedScale
        )

        val riderArrivedWorld = GeoCoordMath.MercatorPixel(
            oldCell.centerWorldPx.x,
            oldCell.centerWorldPx.y - (arrivedMaxSafe - 0.8)
        )
        val destWorld = GeoCoordMath.MercatorPixel(
            oldCell.centerWorldPx.x,
            riderArrivedWorld.y - 1.6
        )
        val originWorld = GeoCoordMath.MercatorPixel(
            destWorld.x - 200.0 / tileMpp,
            destWorld.y
        )
        val riderFrame1World = GeoCoordMath.MercatorPixel(
            destWorld.x - 30.0 / tileMpp,
            riderArrivedWorld.y
        )

        fun approxGcjToWgs(gcj: NavigationGeoPoint): NavigationGeoPoint {
            var wgs = gcj
            repeat(4) {
                val mapped = GeoCoordMath.wgs84ToGcj02(wgs)
                wgs = NavigationGeoPoint(
                    latitude = wgs.latitude - (mapped.latitude - gcj.latitude),
                    longitude = wgs.longitude - (mapped.longitude - gcj.longitude)
                )
            }
            return wgs
        }

        val originGcj = GeoCoordMath.worldPxToLatLng(originWorld, AndroidDarkMapTileManager.TILE_ZOOM)
        val destGcj = GeoCoordMath.worldPxToLatLng(destWorld, AndroidDarkMapTileManager.TILE_ZOOM)
        val frame1Gcj = GeoCoordMath.worldPxToLatLng(riderFrame1World, AndroidDarkMapTileManager.TILE_ZOOM)
        val arrivedGcj = GeoCoordMath.worldPxToLatLng(riderArrivedWorld, AndroidDarkMapTileManager.TILE_ZOOM)
        val frame1Wgs = approxGcjToWgs(frame1Gcj)
        val arrivedWgs = approxGcjToWgs(arrivedGcj)

        val legDist = GeoCoordMath.haversineMeters(originGcj, destGcj)
        val route = NavigationRoute(
            travelMode = NavigationTravelMode.ELECTROBIKE,
            origin = originGcj,
            destination = destGcj,
            destinationName = "到达切换回归终点",
            totalDistanceMeters = legDist,
            totalDurationSeconds = 36.0,
            steps = listOf(
                NavigationRouteStep(
                    instruction = "向东直行到达终点",
                    roadName = "测试直路",
                    orientation = "东",
                    distanceMeters = legDist,
                    durationSeconds = 36.0,
                    maneuver = NavigationManeuver.ARRIVE,
                    rawAction = "到达",
                    polyline = listOf(originGcj, destGcj)
                )
            )
        )

        val manualExec = ManualQueueExecutorService()
        val core = AndroidDarkMapTileManager.DarkMapTileCacheCore<String>(
            executor = manualExec,
            clockSec = { 900.5 },
            fetcher = { cell, sizePx, _, _ ->
                AndroidDarkMapTileManager.FetchOutcome("tile_${cell.cacheKey}", sizePx)
            }
        )
        core.resolveTile(
            gcjPoint = oldCell.center,
            cleanKey = "",
            uptimeSec = 900.0,
            fullScreenCoverage = true,
            effectiveScale = expectedArrivedScale
        )
        manualExec.runNext()
        val oldTile = core.resolveTile(
            gcjPoint = oldCell.center,
            cleanKey = "",
            uptimeSec = 900.05,
            fullScreenCoverage = true,
            effectiveScale = expectedArrivedScale
        )
        assertTrue("Expected initial full-screen old tile cached", oldTile != null)
        assertEquals(AndroidDarkMapTileManager.FULL_SCREEN_TILE_SIZE_PX, oldTile!!.tileSizePx)

        // Sanity check: snapped navigation camera (destGcj) WOULD exceed arrivedMaxSafe and discard oldTile
        val snappedOutOfBounds = core.resolveTile(
            gcjPoint = destGcj,
            cleanKey = "",
            uptimeSec = 900.1,
            fullScreenCoverage = true,
            effectiveScale = expectedArrivedScale
        )
        assertTrue("Snapped navigation camera must exceed maxSafe and discard oldTile", snappedOutOfBounds == null)

        val engine = CyclingNavigationEngine()
        engine.startRoute(route, uptime = 900.0)

        // Frame 1: 30 m before destination, 3.2 m south of route -> initializes nav zoom (1.25) & full road snap (1.0)
        val out1 = engine.update(
            wgs84Point = frame1Wgs,
            gpsAccuracyMeters = 4.0,
            headingDegrees = 90.0,
            speedKmh = 20.0,
            uptime = 900.0,
            fixUptime = 900.0
        )
        assertEquals(com.zyfzsi.ninebotdash.core.navigation.NavigationStatus.NAVIGATING, out1.hudState.status)

        // Frame 2: Arrival frame! Must query tile with unsnapped free-ride GPS camera & free-ride scale
        var arrivalCamera: NavigationGeoPoint? = null
        var arrivalScale = 0.0
        var arrivalResolvedToken: Int? = null
        val arrivedOut = engine.update(
            wgs84Point = arrivedWgs,
            gpsAccuracyMeters = 4.0,
            headingDegrees = 90.0,
            speedKmh = 20.0,
            uptime = 900.5,
            tileZoom = AndroidDarkMapTileManager.TILE_ZOOM,
            fixUptime = 900.5,
            resolveTileAlignment = { query ->
                arrivalCamera = query.gcjPoint
                arrivalScale = query.effectiveScale
                val tile = core.resolveTile(
                    gcjPoint = query.gcjPoint,
                    cleanKey = "",
                    uptimeSec = 900.5,
                    fullScreenCoverage = true,
                    effectiveScale = query.effectiveScale
                )
                arrivalResolvedToken = tile?.token
                tile?.let {
                    NavigationTileAlignment(
                        zoom = it.cell.zoom,
                        centerWorldPx = it.cell.centerWorldPx,
                        token = it.token,
                        tileSizePx = it.tileSizePx
                    )
                }
            }
        )

        assertEquals(com.zyfzsi.ninebotdash.core.navigation.NavigationStatus.ARRIVED, arrivedOut.hudState.status)
        assertTrue(arrivalCamera != null)
        assertEquals(arrivedGcj.latitude, arrivalCamera!!.latitude, 1e-6)
        assertEquals(arrivedGcj.longitude, arrivalCamera!!.longitude, 1e-6)
        assertEquals(arrivedOut.hudState.mapBackdropScale, arrivalScale, 1e-6)
        assertEquals("Old full-screen tile must be preserved on arrival frame", oldTile.token, arrivalResolvedToken)
        assertTrue("Arrival frame must keep map backdrop visible", arrivedOut.hudState.hasMapBackdrop)

        // Immediate full-screen transition to free-ride idle HUD using unified single-frame pipeline
        engine.stopNavigation()
        var idleCamera: NavigationGeoPoint? = null
        var idleScale = 0.0
        var idleResolvedToken: Int? = null
        val idleOut = engine.update(
            wgs84Point = arrivedWgs,
            gpsAccuracyMeters = 4.0,
            headingDegrees = 90.0,
            speedKmh = 20.0,
            uptime = 900.5,
            tileZoom = AndroidDarkMapTileManager.TILE_ZOOM,
            fixUptime = 900.5,
            resolveTileAlignment = { query ->
                idleCamera = query.gcjPoint
                idleScale = query.effectiveScale
                val tile = core.resolveTile(
                    gcjPoint = query.gcjPoint,
                    cleanKey = "",
                    uptimeSec = 900.5,
                    fullScreenCoverage = true,
                    effectiveScale = query.effectiveScale
                )
                idleResolvedToken = tile?.token
                tile?.let {
                    NavigationTileAlignment(
                        zoom = it.cell.zoom,
                        centerWorldPx = it.cell.centerWorldPx,
                        token = it.token,
                        tileSizePx = it.tileSizePx
                    )
                }
            }
        )

        assertEquals(com.zyfzsi.ninebotdash.core.navigation.NavigationStatus.IDLE, idleOut.hudState.status)
        assertTrue(idleCamera != null)
        assertEquals(arrivedGcj.latitude, idleCamera!!.latitude, 1e-6)
        assertEquals(idleOut.hudState.mapBackdropScale, idleScale, 1e-6)
        assertEquals("Free-ride switch frame must keep old tile without blank flash", oldTile.token, idleResolvedToken)
        assertTrue(idleOut.hudState.hasMapBackdrop)
    }

    private class ImmediateExecutorService : AbstractExecutorService() {
        @Volatile
        private var shutdownFlag = false
        override fun shutdown() { shutdownFlag = true }
        override fun shutdownNow(): MutableList<Runnable> { shutdownFlag = true; return mutableListOf() }
        override fun isShutdown(): Boolean = shutdownFlag
        override fun isTerminated(): Boolean = shutdownFlag
        override fun awaitTermination(timeout: Long, unit: TimeUnit): Boolean = true
        override fun execute(command: Runnable) { command.run() }
    }

    private class ManualQueueExecutorService : AbstractExecutorService() {
        private val queue = ArrayDeque<Runnable>()
        @Volatile
        private var shutdownFlag = false
        fun queuedCount(): Int = queue.size
        fun runNext() { queue.removeFirstOrNull()?.run() }
        override fun shutdown() { shutdownFlag = true }
        override fun shutdownNow(): MutableList<Runnable> {
            shutdownFlag = true
            val remaining = queue.toMutableList()
            queue.clear()
            return remaining
        }
        override fun isShutdown(): Boolean = shutdownFlag
        override fun isTerminated(): Boolean = shutdownFlag && queue.isEmpty()
        override fun awaitTermination(timeout: Long, unit: TimeUnit): Boolean = true
        override fun execute(command: Runnable) { queue.addLast(command) }
    }

    private class RejectingThenImmediateExecutorService(
        private var rejectCount: Int
    ) : AbstractExecutorService() {
        @Volatile
        private var shutdownFlag = false
        override fun shutdown() { shutdownFlag = true }
        override fun shutdownNow(): MutableList<Runnable> { shutdownFlag = true; return mutableListOf() }
        override fun isShutdown(): Boolean = shutdownFlag
        override fun isTerminated(): Boolean = shutdownFlag
        override fun awaitTermination(timeout: Long, unit: TimeUnit): Boolean = true
        override fun execute(command: Runnable) {
            if (rejectCount > 0) {
                rejectCount--
                throw RejectedExecutionException("pool saturated")
            }
            command.run()
        }
    }
}
