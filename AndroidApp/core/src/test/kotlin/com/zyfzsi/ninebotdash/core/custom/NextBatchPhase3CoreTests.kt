// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.core.custom

import com.zyfzsi.ninebotdash.core.navigation.GeoCoordMath
import com.zyfzsi.ninebotdash.core.navigation.NavigationGeoPoint
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import java.io.ByteArrayOutputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder

class NextBatchPhase3CoreTests {

    @Test
    fun t01_providerCapabilitiesAndLegalBoundaries() {
        val amapHd = MapTileProviderOfflineCapability.forProvider(MapTileProviderCapabilityKey.AMAP_HD)
        assertFalse(amapHd.supportsPersistentOfflineCache)
        assertTrue(amapHd.requiresNetwork)
        assertFalse(amapHd.allowsSilentNetworkFallback)

        val amapStatic = MapTileProviderOfflineCapability.forProvider(MapTileProviderCapabilityKey.AMAP_STATIC)
        assertFalse(amapStatic.supportsPersistentOfflineCache)
        assertTrue(amapStatic.requiresNetwork)
        assertFalse(amapStatic.allowsSilentNetworkFallback)

        val local = MapTileProviderOfflineCapability.forProvider(MapTileProviderCapabilityKey.LOCAL_MBTILES)
        assertTrue(local.supportsPersistentOfflineCache)
        assertFalse(local.requiresNetwork)
        assertFalse(local.allowsSilentNetworkFallback)
        assertTrue(local.offlineNavigationDisclaimer.contains("搜索目的地和偏航后重新规划路线需要联网"))
    }

    @Test
    fun t02_networkHotspotClassifierAndReceiptTracker() {
        val tracker = MapTileNetworkReceiptTracker()

        // 1. Dashboard hotspot Wi-Fi (192.168.1.x + streaming active, no cellular) with pathSatisfied=true
        // MUST NOT falsely assert WifiInternetConfirmed!
        val hotspotSnap = MapNetworkPathSnapshot(
            pathSatisfied = true,
            usesWifi = true,
            usesCellular = false,
            isExpensive = false,
            isConstrained = false,
            wifiIPv4 = "192.168.1.105",
            configuredDashboardTargetIP = "192.168.1.1",
            isDashboardStreamActive = true,
            isVehicleBLEConnected = true,
            nowUptimeSec = 100.0
        )
        val hotspotState = tracker.updatePath(hotspotSnap)
        assertTrue("Expected DashboardHotspotNoInternet, got $hotspotState", hotspotState is MapNetworkConnectivityState.DashboardHotspotNoInternet)
        assertFalse(hotspotState.isConfirmedInternetWifi)

        // 2. Non-hotspot Wi-Fi with pathSatisfied=true but NO real network receipt -> WifiPendingVerification (NOT confirmed!)
        val wifiSnap = MapNetworkPathSnapshot(
            pathSatisfied = true,
            usesWifi = true,
            usesCellular = false,
            wifiIPv4 = "10.0.0.15",
            configuredDashboardTargetIP = "192.168.1.1",
            activeNetworkId = "wifi-net-1",
            isDashboardStreamActive = false,
            isVehicleBLEConnected = false,
            nowUptimeSec = 105.0
        )
        val wifiPending = tracker.updatePath(wifiSnap)
        assertEquals(MapNetworkConnectivityState.WifiPendingVerification, wifiPending)
        val wifiGen = tracker.currentPathGeneration()

        // 2b. Unattributed or cellular-attributed receipt MUST NOT verify Wi-Fi!
        assertEquals(
            MapNetworkConnectivityState.WifiPendingVerification,
            tracker.recordRealNetworkReceipt(succeeded = true, uptimeSec = 106.0, forPathGeneration = wifiGen, actualNetworkAttribution = null)
        )
        assertEquals(
            MapNetworkConnectivityState.WifiPendingVerification,
            tracker.recordRealNetworkReceipt(
                succeeded = true,
                uptimeSec = 107.0,
                forPathGeneration = wifiGen,
                actualNetworkAttribution = MapRequestNetworkAttribution(MapNetworkTransportKind.CELLULAR, "cell-1")
            )
        )

        // 3. Real network success provably on this exact Wi-Fi Network -> WifiInternetConfirmed
        val wifiConfirmed = tracker.recordRealNetworkReceipt(
            succeeded = true,
            uptimeSec = 108.0,
            forPathGeneration = wifiGen,
            actualNetworkAttribution = MapRequestNetworkAttribution(MapNetworkTransportKind.WIFI, "wifi-net-1")
        )
        assertEquals(MapNetworkConnectivityState.WifiInternetConfirmed, wifiConfirmed)

        // 3b. Same Wi-Fi IPv4 ("10.0.0.15") on a DIFFERENT OS Network handle ("wifi-net-2") MUST invalidate prior confirmation!
        val sameIpNewNet = wifiSnap.copy(activeNetworkId = "wifi-net-2", nowUptimeSec = 110.0)
        assertEquals(MapNetworkConnectivityState.WifiPendingVerification, tracker.updatePath(sameIpNewNet))
        assertTrue(tracker.currentPathGeneration() > wifiGen)

        // 4. Switch to cellular, then back to a different Wi-Fi -> MUST invalidate prior Wi-Fi receipt!
        val cellSnap = wifiSnap.copy(usesWifi = false, usesCellular = true, wifiIPv4 = null, activeNetworkId = "cell-1", nowUptimeSec = 112.0)
        assertEquals(MapNetworkConnectivityState.CellularOnly, tracker.updatePath(cellSnap))
        val cellGen = tracker.currentPathGeneration()
        tracker.recordRealNetworkReceipt(
            succeeded = true,
            uptimeSec = 113.0,
            forPathGeneration = cellGen,
            actualNetworkAttribution = MapRequestNetworkAttribution(MapNetworkTransportKind.CELLULAR, "cell-1")
        )

        val unverifiedWifi2 = wifiSnap.copy(wifiIPv4 = "10.0.0.22", activeNetworkId = "wifi-net-3", nowUptimeSec = 115.0)
        val afterSwitch = tracker.updatePath(unverifiedWifi2)
        assertEquals(MapNetworkConnectivityState.WifiPendingVerification, afterSwitch)

        // 5. Stale receipt from old cellular generation MUST NOT verify new Wi-Fi!
        val afterStaleReceipt = tracker.recordRealNetworkReceipt(
            succeeded = true,
            uptimeSec = 116.0,
            forPathGeneration = cellGen,
            actualNetworkAttribution = MapRequestNetworkAttribution(MapNetworkTransportKind.WIFI, "wifi-net-3")
        )
        assertEquals(MapNetworkConnectivityState.WifiPendingVerification, afterStaleReceipt)

        // 6. Real network failure on current Wi-Fi -> WifiDegradedOrUnreachable
        val afterNetFail = tracker.recordRealNetworkReceipt(
            succeeded = false,
            uptimeSec = 118.0,
            forPathGeneration = tracker.currentPathGeneration(),
            errorCategory = "timeout",
            actualNetworkAttribution = MapRequestNetworkAttribution(MapNetworkTransportKind.WIFI, "wifi-net-3")
        )
        assertTrue(afterNetFail is MapNetworkConnectivityState.WifiDegradedOrUnreachable)

        // 6b. 180s observation expiry without further callbacks returns WifiPendingVerification
        assertEquals(
            MapNetworkConnectivityState.WifiPendingVerification,
            tracker.currentState(nowUptimeSec = 118.0 + MapNetworkReachabilityClassifier.OBSERVATION_FRESH_WINDOW_SEC + 1.0)
        )

        // 7. True offline (pathSatisfied=false) -> Offline
        val offlineState = tracker.updatePath(
            unverifiedWifi2.copy(pathSatisfied = false, usesWifi = false, activeNetworkId = null, nowUptimeSec = 120.0)
        )
        assertEquals(MapNetworkConnectivityState.Offline, offlineState)
    }

    @Test
    fun t03_rasterHeaderInspectorValidatesFormatsAndCaps() {
        val png256 = buildSyntheticPngHeader(256, 256)
        val info = MBTilesRasterHeaderInspector.inspectAndValidate(png256)
        assertEquals(MBTilesRasterFormat.PNG, info.format)
        assertEquals(256, info.widthPx)
        assertEquals(256, info.heightPx)

        // Oversized dimension PNG (> 2048px) rejected BEFORE bitmap allocation
        val hugePng = buildSyntheticPngHeader(4096, 4096)
        try {
            MBTilesRasterHeaderInspector.inspectAndValidate(hugePng)
            fail("Expected TileExceedsSafetyLimit for 4096x4096 PNG")
        } catch (_: LocalMBTilesError.TileExceedsSafetyLimit) {
            // expected
        }

        // Oversized byte count (> 4 MiB) rejected
        val hugeBytes = ByteArray(MBTilesRasterHeaderInspector.MAX_SINGLE_TILE_BYTES + 1)
        System.arraycopy(png256, 0, hugeBytes, 0, png256.size)
        try {
            MBTilesRasterHeaderInspector.inspectAndValidate(hugeBytes)
            fail("Expected TileExceedsSafetyLimit for >4MiB tile")
        } catch (_: LocalMBTilesError.TileExceedsSafetyLimit) {
            // expected
        }

        // Empty payload -> CorruptedTilePayload
        try {
            MBTilesRasterHeaderInspector.inspectAndValidate(ByteArray(0))
            fail("Expected CorruptedTilePayload for empty bytes")
        } catch (_: LocalMBTilesError.CorruptedTilePayload) {
            // expected
        }

        // Gzip / PBF vector magic rejected
        val pbfBytes = byteArrayOf(0x1F, 0x8B.toByte(), 0x08, 0x00, 0x01, 0x02, 0x03, 0x04)
        try {
            MBTilesRasterHeaderInspector.inspectAndValidate(pbfBytes)
            fail("Expected rejection for gzip/PBF vector bytes")
        } catch (e: LocalMBTilesError) {
            assertTrue(e is LocalMBTilesError.UnsupportedTileFormat || e is LocalMBTilesError.CorruptedTilePayload)
        }
    }

    @Test
    fun t04_corridorPlannerSegmentProjectionAdvancesOnSparseLongRoute() {
        // Sparse 2-vertex straight route (~10 km in Shanghai) — NO intermediate vertices!
        val origin = NavigationGeoPoint(31.2304, 121.4737)
        val end = NavigationGeoPoint(31.2304, 121.5800)
        val mid = NavigationGeoPoint(31.2304, 121.5270)
        val sparseRoute = listOf(origin, end)
        val zoom = OfflineCorridorPlanner.DEFAULT_TILE_ZOOM

        val cellsStart = OfflineCorridorPlanner.computeLookaheadCorridorCells(
            polylineGcj02 = sparseRoute,
            currentPositionGcj02 = origin,
            fullScreenCoverage = false,
            zoom = zoom,
            bufferSteps = 1,
            maxCells = 12
        )
        val cellsMid = OfflineCorridorPlanner.computeLookaheadCorridorCells(
            polylineGcj02 = sparseRoute,
            currentPositionGcj02 = mid,
            fullScreenCoverage = false,
            zoom = zoom,
            bufferSteps = 1,
            maxCells = 12
        )

        assertTrue(cellsStart.isNotEmpty())
        assertTrue(cellsMid.isNotEmpty())
        assertTrue(cellsStart.size <= 12)
        assertTrue(cellsMid.size <= 12)

        // CRITICAL anti-regression assertion (matches iOS QA Round 2 Test 16):
        // With segment projection, cellsMid[0] MUST match mid's quantized cell and MUST NOT stay at origin!
        val expectedMidCell = GeoCoordMath.quantizedTileCell(mid, zoom, OfflineCorridorPlanner.DEFAULT_GRID_STEP_PX)
        assertEquals(expectedMidCell.cacheKey, cellsMid.first().cacheKey)
        assertNotEquals(cellsStart.first().cacheKey, cellsMid.first().cacheKey)

        // Deduplication check
        assertEquals(cellsMid.size, cellsMid.map { it.cacheKey }.toSet().size)
    }

    @Test
    fun t05_gcj02ToWgs84RoundTripAccuracyAndOutOfChinaIdentity() {
        val shanghaiWgs = NavigationGeoPoint(31.230416, 121.473701)
        val gcj = GeoCoordMath.wgs84ToGcj02(shanghaiWgs)
        val backWgs = MBTilesCoordConverter.gcj02ToWgs84(gcj)
        val errMeters = GeoCoordMath.haversineMeters(shanghaiWgs, backWgs)
        assertTrue("Expected <0.5m round-trip error, got ${errMeters}m", errMeters < 0.5)

        val tokyo = NavigationGeoPoint(35.6762, 139.6503)
        val backTokyo = MBTilesCoordConverter.gcj02ToWgs84(tokyo)
        assertEquals(tokyo.latitude, backTokyo.latitude, 1e-7)
        assertEquals(tokyo.longitude, backTokyo.longitude, 1e-7)
    }

    companion object {
        fun buildSyntheticPngHeader(width: Int, height: Int): ByteArray {
            val out = ByteArrayOutputStream()
            out.write(byteArrayOf(0x89.toByte(), 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A))
            out.write(byteArrayOf(0x00, 0x00, 0x00, 0x0D))
            out.write("IHDR".toByteArray(Charsets.US_ASCII))
            val ihdr = ByteBuffer.allocate(13).order(ByteOrder.BIG_ENDIAN)
            ihdr.putInt(width)
            ihdr.putInt(height)
            ihdr.put(8)
            ihdr.put(2)
            ihdr.put(0)
            ihdr.put(0)
            ihdr.put(0)
            out.write(ihdr.array())
            out.write(byteArrayOf(0x00, 0x00, 0x00, 0x00))
            return out.toByteArray()
        }
    }
}
