// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

import CoreGraphics
import Foundation
import XCTest
@testable import NinebotDashCore

final class DarkMapTileProcessorTests: XCTestCase {

    private final class AtomicCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        func incrementAndGet() -> Int {
            lock.withLock {
                value += 1
                return value
            }
        }
        var current: Int {
            lock.withLock { value }
        }
    }

    private final class AtomicBool: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Bool
        init(_ initial: Bool) { self.value = initial }
        var current: Bool {
            get { lock.withLock { value } }
            set { lock.withLock { value = newValue } }
        }
    }

    private func makeTestCGImage(width: Int, height: Int) -> CGImage {
        let cs = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.noneSkipLast.rawValue
        let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: cs,
            bitmapInfo: bitmapInfo
        )!
        ctx.setFillColor(red: 0.1, green: 0.2, blue: 0.3, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()!
    }

    func testCanResolveTilesRespectsApiKeyAndKeylessCustomTile() {
        let processor = DarkMapTileProcessor()
        // Empty key, no custom fetcher, keyless disabled
        XCTAssertFalse(processor.canResolveTiles(apiKey: ""))
        XCTAssertFalse(processor.canResolveTiles(apiKey: "   "))

        // Non-empty key is always resolvable
        XCTAssertTrue(processor.canResolveTiles(apiKey: "test-amap-key-123"))

        // Keyless enabled without customTileFetcher must still return false
        processor.allowKeylessCustomTile = true
        XCTAssertFalse(processor.canResolveTiles(apiKey: ""))

        // Keyless enabled WITH customTileFetcher returns true
        let img = makeTestCGImage(width: 1024, height: 1024)
        processor.customTileFetcher = { _, _, _ in img }
        XCTAssertTrue(processor.canResolveTiles(apiKey: ""))

        // Keyless disabled even with customTileFetcher returns false for empty key
        processor.allowKeylessCustomTile = false
        XCTAssertFalse(processor.canResolveTiles(apiKey: ""))
    }

    func testCustom2xTileStoresLogicalTileSizePxAndHoldsPreviousTileOnCellChange() async throws {
        let processor = DarkMapTileProcessor()
        let hdImage = makeTestCGImage(width: 1024, height: 1024)
        let fetchCounter = AtomicCounter()

        processor.allowKeylessCustomTile = true
        processor.customTileFetcher = { _, _, _ in
            let current = fetchCounter.incrementAndGet()
            if current >= 2 {
                // Delay second cell fetch so we can verify previous tile is held without flicker
                try? await Task.sleep(nanoseconds: 250_000_000)
            }
            return hdImage
        }

        let startPoint = NavigationGeoPoint(latitude: 31.2304, longitude: 121.4737)
        let startCell = GeoCoordMath.quantizedTileCell(
            for: startPoint,
            zoom: DarkMapTileProcessor.tileZoom,
            gridStepPx: DarkMapTileProcessor.gridStepPx
        )

        // First resolve triggers async fetch
        _ = processor.resolveTile(
            for: startPoint,
            apiKey: "",
            enabled: true,
            uptime: 10.0,
            styleMode: .darkCockpit,
            fullScreenCoverage: false
        )

        // Poll until first 2x custom tile is cached
        var firstCached: DarkMapTileProcessor.CachedTile?
        for _ in 0..<50 {
            if let hit = processor.resolveTile(
                for: startPoint,
                apiKey: "",
                enabled: true,
                uptime: 10.1,
                styleMode: .darkCockpit,
                fullScreenCoverage: false
            ) {
                firstCached = hit
                break
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }

        let tile1 = try XCTUnwrap(firstCached, "Expected keyless 2x custom tile to resolve and cache")
        XCTAssertEqual(tile1.image.width, 1024, "Physical 2x bitmap resolution must be preserved")
        XCTAssertEqual(tile1.image.height, 1024)
        XCTAssertEqual(
            tile1.tileSizePx,
            DarkMapTileProcessor.tileSizePx,
            "Logical tileSizePx must stay 512 for minimap 2x custom tiles so scale & hold checks match"
        )

        // Move rider across boundary into adjacent quantized cell (70 world px > halfStep 64, within safe holdReach 96)
        let movedWorld = GeoCoordMath.MercatorPixel(
            x: startCell.centerWorldPx.x + 70.0,
            y: startCell.centerWorldPx.y
        )
        let movedPoint = GeoCoordMath.worldPxToLatLng(movedWorld, zoom: DarkMapTileProcessor.tileZoom)
        let movedCell = GeoCoordMath.quantizedTileCell(
            for: movedPoint,
            zoom: DarkMapTileProcessor.tileZoom,
            gridStepPx: DarkMapTileProcessor.gridStepPx
        )
        XCTAssertNotEqual(movedCell.cacheKey, startCell.cacheKey, "Moved point must land in an adjacent cell")

        // Immediately resolving movedPoint while new cell is in-flight must hold tile1 (no blank flicker)
        let heldTile = processor.resolveTile(
            for: movedPoint,
            apiKey: "",
            enabled: true,
            uptime: 10.2,
            styleMode: .darkCockpit,
            fullScreenCoverage: false
        )
        let held = try XCTUnwrap(heldTile, "Expected previous tile to be held during adjacent cell transition")
        XCTAssertEqual(held.token, tile1.token)
        XCTAssertEqual(held.tileSizePx, DarkMapTileProcessor.tileSizePx)

        processor.clearCache()
    }

    // MARK: - P1-1: 弱网/缺片场景回归测试

    func testCoveredTileCoordinatesUsesHalfOpenIntervalAt256Multiples() {
        // Center at (512, 512), sizePx = 512 -> [256, 768) x [256, 768)
        // Must cover ONLY tiles {1, 2} x {1, 2} = 4 tiles, NOT tile index 3 (outside canvas)
        let coords = AmapHDTileFetcher.coveredTileCoordinates(
            centerWorldPx: GeoCoordMath.MercatorPixel(x: 512.0, y: 512.0),
            zoom: 16,
            sizePx: 512
        )
        XCTAssertEqual(coords.count, 4)
        let xs = Set(coords.map(\.tx))
        let ys = Set(coords.map(\.ty))
        XCTAssertEqual(xs, Set([1, 2]))
        XCTAssertEqual(ys, Set([1, 2]))
    }

    func testWeakNetworkMissingCenterTileIsNotCachedAndRecoversWhilePreservingOldTile() async throws {
        let subTile = makeTestCGImage(width: 512, height: 512)
        let failCellBCenter = AtomicBool(true)
        let subTileCalls = AtomicCounter()

        let startPoint = NavigationGeoPoint(latitude: 31.2304, longitude: 121.4737)
        let cellA = GeoCoordMath.quantizedTileCell(
            for: startPoint,
            zoom: DarkMapTileProcessor.tileZoom,
            gridStepPx: DarkMapTileProcessor.gridStepPx
        )
        let movedWorld = GeoCoordMath.MercatorPixel(
            x: cellA.centerWorldPx.x + 70.0,
            y: cellA.centerWorldPx.y
        )
        let pointB = GeoCoordMath.worldPxToLatLng(movedWorld, zoom: DarkMapTileProcessor.tileZoom)
        let cellB = GeoCoordMath.quantizedTileCell(
            for: pointB,
            zoom: DarkMapTileProcessor.tileZoom,
            gridStepPx: DarkMapTileProcessor.gridStepPx
        )
        XCTAssertNotEqual(cellA.cacheKey, cellB.cacheKey)

        // Identify the exact center sub-tile of cellB (distinct from cellA's covered tiles)
        let coordsA = Set(
            AmapHDTileFetcher.coveredTileCoordinates(
                centerWorldPx: cellA.centerWorldPx,
                zoom: cellA.zoom,
                sizePx: DarkMapTileProcessor.tileSizePx
            ).map { "\($0.tx)_\($0.ty)" }
        )
        let coordsB = AmapHDTileFetcher.coveredTileCoordinates(
            centerWorldPx: cellB.centerWorldPx,
            zoom: cellB.zoom,
            sizePx: DarkMapTileProcessor.tileSizePx
        )
        // Pick a tile required by cellB that is NOT required by cellA (or fallback to cellB's center tile)
        let targetFailCoord = coordsB.first { !coordsA.contains("\($0.tx)_\($0.ty)") }
            ?? (tx: Int(floor(cellB.centerWorldPx.x / 256.0)), ty: Int(floor(cellB.centerWorldPx.y / 256.0)))

        let fetcher = AmapHDTileFetcher(subTileLoader: { x, y, _, _ in
            _ = subTileCalls.incrementAndGet()
            if failCellBCenter.current && x == targetFailCoord.tx && y == targetFailCoord.ty {
                return nil // Simulate missing tile while other corner tiles succeed
            }
            return subTile
        })

        // Direct fetcher check: partial success (missing 1 tile) MUST return nil, never a holey composite
        let partialResult = await fetcher.fetchHDTile(
            cell: cellB,
            sizePx: DarkMapTileProcessor.tileSizePx,
            styleMode: .darkCockpit
        )
        XCTAssertNil(partialResult, "Partial tile fetch with missing sub-tile must return nil")

        // End-to-end DarkMapTileProcessor check:
        let processor = DarkMapTileProcessor()
        processor.allowKeylessCustomTile = true
        processor.failureCooldownSeconds = 0.5
        processor.customTileFetcher = { cell, sizePx, styleMode in
            await fetcher.fetchHDTile(cell: cell, sizePx: sizePx, styleMode: styleMode)
        }

        // 1. Load cellA completely
        _ = processor.resolveTile(for: startPoint, apiKey: "", enabled: true, uptime: 100.0)
        var cachedA: DarkMapTileProcessor.CachedTile?
        for _ in 0..<50 {
            if let hit = processor.resolveTile(for: startPoint, apiKey: "", enabled: true, uptime: 100.05) {
                cachedA = hit
                break
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        let tileA = try XCTUnwrap(cachedA, "Cell A should load completely")

        // 2. Move into cellB while cellB has missing sub-tile -> must NOT cache broken cellB, and MUST keep returning valid tileA
        let duringFail = processor.resolveTile(for: pointB, apiKey: "", enabled: true, uptime: 100.1)
        XCTAssertEqual(duringFail?.token, tileA.token, "Valid old tile A must be preserved during cell B partial failure")
        try await Task.sleep(nanoseconds: 80_000_000)

        // Still failing -> must STILL return valid tileA (never a broken cached cellB)
        let afterFail = processor.resolveTile(for: pointB, apiKey: "", enabled: true, uptime: 100.2)
        XCTAssertEqual(afterFail?.token, tileA.token, "Broken partial cell B must never be cached as a hit")

        // 3. Network recovers and cooldown passes -> same cellB must retry and succeed with complete composite
        failCellBCenter.current = false
        _ = processor.resolveTile(for: pointB, apiKey: "", enabled: true, uptime: 101.0)
        var cachedB: DarkMapTileProcessor.CachedTile?
        for _ in 0..<50 {
            if let hit = processor.resolveTile(for: pointB, apiKey: "", enabled: true, uptime: 101.05),
               hit.cell.cacheKey == cellB.cacheKey {
                cachedB = hit
                break
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        let tileB = try XCTUnwrap(cachedB, "Cell B must retry and succeed after network recovery")
        XCTAssertNotEqual(tileB.token, tileA.token)
        XCTAssertEqual(tileB.tileSizePx, DarkMapTileProcessor.tileSizePx)
        XCTAssertEqual(tileB.image.width, 1024)

        processor.clearCache()
    }

    // MARK: - P1-2: 异步任务并发竞态回归测试

    func testImmediateCompletionAndCancellationNeverLeakConcurrencySlots() async throws {
        let processor = DarkMapTileProcessor()
        let img = makeTestCGImage(width: 1024, height: 1024)
        let shouldFail = AtomicBool(false)

        processor.allowKeylessCustomTile = true
        processor.failureCooldownSeconds = 0.0
        // Immediately-returning fetcher (no suspension) to maximize race between task completion and handle attachment
        processor.customTileFetcher = { _, _, _ in
            shouldFail.current ? nil : img
        }

        let base = NavigationGeoPoint(latitude: 31.2304, longitude: 121.4737)
        let baseCell = GeoCoordMath.quantizedTileCell(
            for: base,
            zoom: DarkMapTileProcessor.tileZoom,
            gridStepPx: DarkMapTileProcessor.gridStepPx
        )

        // Dispatch 6 distinct cells sequentially (> maxConcurrentFetches == 2); 3rd..6th must all schedule & cache
        for i in 0..<6 {
            let world = GeoCoordMath.MercatorPixel(
                x: baseCell.centerWorldPx.x + Double(i) * DarkMapTileProcessor.gridStepPx * 3.0,
                y: baseCell.centerWorldPx.y
            )
            let pt = GeoCoordMath.worldPxToLatLng(world, zoom: DarkMapTileProcessor.tileZoom)
            _ = processor.resolveTile(for: pt, apiKey: "", enabled: true, uptime: 200.0 + Double(i))

            var resolved: DarkMapTileProcessor.CachedTile?
            for _ in 0..<50 {
                if let hit = processor.resolveTile(for: pt, apiKey: "", enabled: true, uptime: 200.01 + Double(i)) {
                    resolved = hit
                    break
                }
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            XCTAssertNotNil(resolved, "Cell #\(i) must schedule and cache without concurrency slot leak")
        }
        XCTAssertEqual(processor.inFlightCountForTesting, 0, "All in-flight slots must be released cleanly")

        // Immediate failure + clearCache() stress test must also leave 0 leaked slots
        shouldFail.current = true
        processor.clearCache()
        for i in 0..<4 {
            let world = GeoCoordMath.MercatorPixel(
                x: baseCell.centerWorldPx.x + Double(i) * DarkMapTileProcessor.gridStepPx * 4.0,
                y: baseCell.centerWorldPx.y + DarkMapTileProcessor.gridStepPx * 4.0
            )
            let pt = GeoCoordMath.worldPxToLatLng(world, zoom: DarkMapTileProcessor.tileZoom)
            _ = processor.resolveTile(for: pt, apiKey: "", enabled: true, uptime: 300.0 + Double(i))
        }
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(processor.inFlightCountForTesting, 0, "Immediate failures must release all concurrency slots")

        // After failures, a 5th cell with recovery enabled must still schedule immediately
        shouldFail.current = false
        let recoveryWorld = GeoCoordMath.MercatorPixel(
            x: baseCell.centerWorldPx.x + 20.0 * DarkMapTileProcessor.gridStepPx,
            y: baseCell.centerWorldPx.y
        )
        let recoveryPt = GeoCoordMath.worldPxToLatLng(recoveryWorld, zoom: DarkMapTileProcessor.tileZoom)
        _ = processor.resolveTile(for: recoveryPt, apiKey: "", enabled: true, uptime: 310.0)
        var recovered: DarkMapTileProcessor.CachedTile?
        for _ in 0..<50 {
            if let hit = processor.resolveTile(for: recoveryPt, apiKey: "", enabled: true, uptime: 310.05) {
                recovered = hit
                break
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertNotNil(recovered, "Subsequent cell after fast failures must still schedule")
        XCTAssertEqual(processor.inFlightCountForTesting, 0)
        processor.clearCache()
    }

    // MARK: - P2-1: 跨网格 HUD 可见性与提前预取回归测试

    func testCrossGridPrefetchAndHudProjectionConsistencyWithoutRelaxingClipThreshold() async throws {
        // Verify clipping threshold is NOT relaxed (exact 119.875 px at effectiveScale=0.8 for 512px tile)
        let safeAt08 = CyclingNavigationEngine.maxSafeTileOffsetPx(tileSizePx: 512, effectiveScale: 0.8)
        XCTAssertEqual(safeAt08, 119.875, accuracy: 0.001, "Clipping threshold must not be relaxed")

        let processor = DarkMapTileProcessor()
        let img = makeTestCGImage(width: 1024, height: 1024)
        processor.allowKeylessCustomTile = true
        processor.customTileFetcher = { _, _, _ in img }

        let startGcj = NavigationGeoPoint(latitude: 31.2304, longitude: 121.4737)
        let cellA = GeoCoordMath.quantizedTileCell(
            for: startGcj,
            zoom: DarkMapTileProcessor.tileZoom,
            gridStepPx: DarkMapTileProcessor.gridStepPx
        )

        // 1. Load cell A
        _ = processor.resolveTile(for: startGcj, apiKey: "", enabled: true, uptime: 400.0, effectiveScale: 0.8)
        var tileA: DarkMapTileProcessor.CachedTile?
        for _ in 0..<50 {
            if let hit = processor.resolveTile(for: startGcj, apiKey: "", enabled: true, uptime: 400.05, effectiveScale: 0.8) {
                tileA = hit
                break
            }
            try await Task.sleep(nanoseconds: 15_000_000)
        }
        let cachedA = try XCTUnwrap(tileA)

        // 2. Approach cell boundary (+36 px >= trigger 32 px) -> returns cellA AND proactively prefetches cellB
        let approachWorld = GeoCoordMath.MercatorPixel(
            x: cellA.centerWorldPx.x + 36.0,
            y: cellA.centerWorldPx.y
        )
        let approachGcj = GeoCoordMath.worldPxToLatLng(approachWorld, zoom: DarkMapTileProcessor.tileZoom)
        let atApproach = processor.resolveTile(for: approachGcj, apiKey: "", enabled: true, uptime: 400.1, effectiveScale: 0.8)
        XCTAssertEqual(atApproach?.token, cachedA.token, "Must keep showing cell A while approaching boundary")

        // Give background prefetch a brief moment to complete before rider crosses boundary
        try await Task.sleep(nanoseconds: 100_000_000)

        // 3. Cross boundary (+68 px and +128 px) -> must immediately hit prefetched cellB and pass HUD projection check!
        let navEngine = CyclingNavigationEngine()
        for (idx, offsetPx) in [68.0, 128.0].enumerated() {
            let crossWorld = GeoCoordMath.MercatorPixel(
                x: cellA.centerWorldPx.x + offsetPx,
                y: cellA.centerWorldPx.y
            )
            let crossGcj = GeoCoordMath.worldPxToLatLng(crossWorld, zoom: DarkMapTileProcessor.tileZoom)
            let crossWgs = Self.approxGcj02ToWgs84(crossGcj)

            let resolved = processor.resolveTile(
                for: crossGcj,
                apiKey: "",
                enabled: true,
                uptime: 401.0 + Double(idx),
                effectiveScale: 0.8
            )
            let tile = try XCTUnwrap(resolved, "Prefetched adjacent cell must be ready immediately at offset \(offsetPx)px")
            XCTAssertNotEqual(tile.cell.cacheKey, cellA.cacheKey, "Should have switched cleanly to adjacent cell B")

            let align = NavigationTileAlignment(
                zoom: tile.cell.zoom,
                centerWorldPx: tile.cell.centerWorldPx,
                token: tile.token,
                tileSizePx: tile.tileSizePx
            )
            let navOut = navEngine.update(
                wgs84Point: crossWgs,
                gpsAccuracyMeters: 5.0,
                headingDegrees: 90.0,
                speedKmh: 28.0,
                uptime: 401.0 + Double(idx),
                tileAlignment: align,
                fixUptime: 401.0 + Double(idx),
                simpleMode: false,
                hasValidCourse: true,
                northUp: false
            )
            XCTAssertTrue(
                navOut.hudState.hasMapBackdrop,
                "HUD must keep map backdrop visible without blank flash at cross-grid offset \(offsetPx)px"
            )
        }

        // 4. Verify manager-HUD parity when NO prefetch exists and offset (128 px) exceeds safeAt08 (119.875 px)
        let processorNoPrefetch = DarkMapTileProcessor()
        processorNoPrefetch.allowKeylessCustomTile = true
        let blockSecond = AtomicBool(false)
        processorNoPrefetch.customTileFetcher = { _, _, _ in
            if blockSecond.current {
                try? await Task.sleep(nanoseconds: 300_000_000)
                return nil
            }
            return img
        }
        _ = processorNoPrefetch.resolveTile(for: startGcj, apiKey: "", enabled: true, uptime: 500.0, effectiveScale: 0.8)
        for _ in 0..<50 {
            if processorNoPrefetch.resolveTile(for: startGcj, apiKey: "", enabled: true, uptime: 500.05, effectiveScale: 0.8) != nil {
                break
            }
            try await Task.sleep(nanoseconds: 15_000_000)
        }
        blockSecond.current = true
        let farWorld = GeoCoordMath.MercatorPixel(x: cellA.centerWorldPx.x + 128.0, y: cellA.centerWorldPx.y)
        let farGcj = GeoCoordMath.worldPxToLatLng(farWorld, zoom: DarkMapTileProcessor.tileZoom)
        let farHeld = processorNoPrefetch.resolveTile(for: farGcj, apiKey: "", enabled: true, uptime: 500.1, effectiveScale: 0.8)
        XCTAssertNil(farHeld, "At effectiveScale=0.8 and 128px > 119.875px, manager must not hold a tile HUD would clip")

        processor.clearCache()
        processorNoPrefetch.clearCache()
    }

    // MARK: - P2-2: 骑行海报底图状态机与导出门控回归测试

    func testTripSharePosterBackdropStateMachineGenerationCancellationExportGateAndPrivacy() {
        var sm = TripSharePosterBackdropStateMachine()

        // 1. Begin request with map enabled & >= 2 masked coords -> loading blocks silent export
        let req1 = sm.beginRequest(showMapBackdrop: true, maskedCoordCount: 12)
        XCTAssertEqual(req1, 1)
        XCTAssertTrue(sm.isLoading)
        XCTAssertFalse(sm.canDisplayMapBackdrop)
        XCTAssertEqual(sm.exportReadiness, .loadingMap)

        // 2. Rapid toggle / newer request req2 supersedes req1
        let req2 = sm.beginRequest(showMapBackdrop: true, maskedCoordCount: 10)
        XCTAssertEqual(req2, 2)
        XCTAssertTrue(sm.isLoading)

        // 3. Stale req1 cancellation / success / failure MUST NOT overwrite req2's loading state
        sm.handleCancellation(requestID: 1)
        XCTAssertEqual(sm.phase, .loading(requestID: 2))
        XCTAssertFalse(sm.completeSuccess(requestID: 1))
        XCTAssertFalse(sm.completeFailure(requestID: 1, message: "stale error"))
        XCTAssertEqual(sm.phase, .loading(requestID: 2))
        XCTAssertEqual(sm.exportReadiness, .loadingMap)

        // 4. req2 fails -> exportReadiness is .mapFailed (never silently readyVectorOnly!)
        XCTAssertTrue(sm.completeFailure(requestID: 2, message: "网络超时"))
        XCTAssertFalse(sm.isLoading)
        XCTAssertFalse(sm.canDisplayMapBackdrop)
        XCTAssertEqual(sm.exportReadiness, .mapFailed(message: "网络超时"))

        // 5. Retry succeeds -> readyWithMap
        let req3 = sm.beginRequest(showMapBackdrop: true, maskedCoordCount: 10)
        XCTAssertEqual(req3, 3)
        XCTAssertTrue(sm.completeSuccess(requestID: 3))
        XCTAssertTrue(sm.canDisplayMapBackdrop)
        XCTAssertEqual(sm.exportReadiness, .readyWithMap)

        // 6. Explicitly disabling map backdrop -> readyVectorOnly without fetching
        XCTAssertNil(sm.beginRequest(showMapBackdrop: false, maskedCoordCount: 10))
        XCTAssertEqual(sm.phase, .disabled)
        XCTAssertFalse(sm.canDisplayMapBackdrop)
        XCTAssertEqual(sm.exportReadiness, .readyVectorOnly)

        // 7. Privacy masking protection: short trip (< 300m) masked down to < 2 points MUST NOT trigger map fetch
        let shortPoints = [
            TripTrackPoint(timestamp: 1000, latitude: 31.2304, longitude: 121.4737, speedKmh: 15, powerWatts: 300),
            TripTrackPoint(timestamp: 1010, latitude: 31.2310, longitude: 121.4740, speedKmh: 15, powerWatts: 300)
        ]
        let maskedShort = RideSharePrivacyHelper.maskedCoordinates(
            from: shortPoints,
            maskStartEndRegion: true,
            maskRadiusMeters: 300.0
        )
        XCTAssertLessThan(maskedShort.count, 2)
        XCTAssertNil(sm.beginRequest(showMapBackdrop: true, maskedCoordCount: maskedShort.count))
        XCTAssertEqual(sm.phase, .insufficientTrack)
        XCTAssertFalse(sm.canDisplayMapBackdrop)
        XCTAssertEqual(sm.exportReadiness, .readyVectorOnly)
    }

    // MARK: - P2: 实际渲染入口有效缩放比例透传回归测试

    func testComputeEffectiveScaleAndEngineCurrentEffectiveMapScaleBoundaries() {
        let shanghaiLat = 31.2304
        let tileMpp16 = GeoCoordMath.metersPerPixel(latitude: shanghaiLat, zoom: DarkMapTileProcessor.tileZoom)

        // Typical value (metersPerPx = 1.6 at Shanghai zoom 16 -> ~1.2788, strictly > 0.65 and < 2.2)
        let typical = CyclingNavigationEngine.computeEffectiveScale(
            latitude: shanghaiLat,
            zoom: DarkMapTileProcessor.tileZoom,
            metersPerPx: 1.6
        )
        XCTAssertEqual(typical, tileMpp16 / 1.6, accuracy: 0.0001)
        XCTAssertGreaterThan(typical, 1.0)
        XCTAssertLessThan(typical, 2.2)

        // Lower bound clamping to 0.65 for very large metersPerPx
        XCTAssertEqual(
            CyclingNavigationEngine.computeEffectiveScale(latitude: shanghaiLat, zoom: 16, metersPerPx: 10.0),
            0.65,
            accuracy: 0.0001
        )

        // Upper bound clamping to 2.2 for small / zero / negative / NaN metersPerPx (floored at 0.5)
        for edgeMpp in [0.5, 0.1, 0.0, -3.0, Double.nan, Double.infinity] {
            XCTAssertEqual(
                CyclingNavigationEngine.computeEffectiveScale(latitude: shanghaiLat, zoom: 16, metersPerPx: edgeMpp),
                min(2.2, max(0.65, tileMpp16 / 0.5)),
                accuracy: 0.0001,
                "Unexpected effectiveScale for edge metersPerPx=\(edgeMpp)"
            )
        }

        // Non-finite latitude falls back safely to 0.65
        XCTAssertEqual(
            CyclingNavigationEngine.computeEffectiveScale(latitude: Double.nan, zoom: 16, metersPerPx: 1.6),
            0.65,
            accuracy: 0.0001
        )

        // Latitude sensitivity: equator has larger tileMpp than high latitude at same zoom & metersPerPx
        let equatorScale = CyclingNavigationEngine.computeEffectiveScale(latitude: 0.0, zoom: 16, metersPerPx: 1.6)
        let highLatScale = CyclingNavigationEngine.computeEffectiveScale(latitude: 60.0, zoom: 16, metersPerPx: 1.6)
        XCTAssertGreaterThan(equatorScale, highLatScale)

        // Engine pre-init estimation reflects speedKmh threshold (<35 vs >=35), and post-update matches HUD mapBackdropScale
        let engine = CyclingNavigationEngine()
        let lowSpeedScale = engine.currentEffectiveMapScale(latitude: shanghaiLat, speedKmh: 20.0)
        let highSpeedScale = engine.currentEffectiveMapScale(latitude: shanghaiLat, speedKmh: 45.0)
        XCTAssertEqual(lowSpeedScale, tileMpp16 / 1.6, accuracy: 0.0001)
        XCTAssertEqual(highSpeedScale, tileMpp16 / 2.1, accuracy: 0.0001)
        XCTAssertGreaterThan(lowSpeedScale, highSpeedScale)

        let startGcj = NavigationGeoPoint(latitude: shanghaiLat, longitude: 121.4737)
        let startWgs = Self.approxGcj02ToWgs84(startGcj)
        let cell = GeoCoordMath.quantizedTileCell(
            for: startGcj,
            zoom: DarkMapTileProcessor.tileZoom,
            gridStepPx: DarkMapTileProcessor.gridStepPx
        )
        let align = NavigationTileAlignment(
            zoom: cell.zoom,
            centerWorldPx: cell.centerWorldPx,
            token: 42,
            tileSizePx: DarkMapTileProcessor.tileSizePx
        )
        let navOut = engine.update(
            wgs84Point: startWgs,
            gpsAccuracyMeters: 5.0,
            headingDegrees: 90.0,
            speedKmh: 20.0,
            uptime: 600.0,
            tileAlignment: align,
            fixUptime: 600.0,
            simpleMode: false,
            hasValidCourse: true,
            northUp: false
        )
        let postUpdateScale = engine.currentEffectiveMapScale(latitude: shanghaiLat, speedKmh: 45.0)
        XCTAssertEqual(postUpdateScale, navOut.hudState.mapBackdropScale, accuracy: 0.0001)
    }

    func testLargerEffectiveScalePreservesOldTileWhereDefault065DiscardsAndMatchesHudVisibility() async throws {
        let img = makeTestCGImage(width: 1024, height: 1024)
        let startGcj = NavigationGeoPoint(latitude: 31.2304, longitude: 121.4737)
        let cellA = GeoCoordMath.quantizedTileCell(
            for: startGcj,
            zoom: DarkMapTileProcessor.tileZoom,
            gridStepPx: DarkMapTileProcessor.gridStepPx
        )

        let navEngine = CyclingNavigationEngine()
        let realScale = navEngine.currentEffectiveMapScale(
            latitude: startGcj.latitude,
            zoom: DarkMapTileProcessor.tileZoom,
            speedKmh: 20.0
        )
        let defaultMaxSafe = CyclingNavigationEngine.maxSafeTileOffsetPx(
            tileSizePx: DarkMapTileProcessor.tileSizePx,
            effectiveScale: 0.65
        )
        let realMaxSafe = CyclingNavigationEngine.maxSafeTileOffsetPx(
            tileSizePx: DarkMapTileProcessor.tileSizePx,
            effectiveScale: realScale
        )
        XCTAssertEqual(defaultMaxSafe, 96.0, accuracy: 0.001)
        XCTAssertGreaterThan(realScale, 1.1)
        XCTAssertGreaterThan(realMaxSafe, 150.0)

        // Choose an offset strictly between defaultMaxSafe (96px) and realMaxSafe (~170px)
        let testOffsetPx = 115.0
        let movedWorld = GeoCoordMath.MercatorPixel(
            x: cellA.centerWorldPx.x + testOffsetPx,
            y: cellA.centerWorldPx.y
        )
        let movedGcj = GeoCoordMath.worldPxToLatLng(movedWorld, zoom: DarkMapTileProcessor.tileZoom)
        let movedWgs = Self.approxGcj02ToWgs84(movedGcj)

        // Helper that loads cellA and then stalls cellB fetch
        func makeProcessorWithCellACached() async throws -> (DarkMapTileProcessor, DarkMapTileProcessor.CachedTile) {
            let processor = DarkMapTileProcessor()
            processor.allowKeylessCustomTile = true
            let blockNext = AtomicBool(false)
            processor.customTileFetcher = { _, _, _ in
                if blockNext.current {
                    try? await Task.sleep(nanoseconds: 300_000_000)
                    return nil
                }
                return img
            }
            _ = processor.resolveTile(for: startGcj, apiKey: "", enabled: true, uptime: 700.0, effectiveScale: realScale)
            var cachedA: DarkMapTileProcessor.CachedTile?
            for _ in 0..<50 {
                if let hit = processor.resolveTile(for: startGcj, apiKey: "", enabled: true, uptime: 700.05, effectiveScale: realScale) {
                    cachedA = hit
                    break
                }
                try await Task.sleep(nanoseconds: 15_000_000)
            }
            let tileA = try XCTUnwrap(cachedA, "Expected initial cellA to cache")
            blockNext.current = true
            return (processor, tileA)
        }

        // 1. Default effectiveScale (0.65) prematurely discards cellA at 115px > 96px
        let (defaultProcessor, _) = try await makeProcessorWithCellACached()
        let resolvedWithDefault = defaultProcessor.resolveTile(
            for: movedGcj,
            apiKey: "",
            enabled: true,
            uptime: 700.1
        )
        XCTAssertNil(resolvedWithDefault, "Default effectiveScale=0.65 must discard old tile at 115px > 96px")
        defaultProcessor.clearCache()

        // 2. Real currentEffectiveMapScale preserves cellA AND matches CyclingNavigationEngine HUD visibility
        let (realProcessor, tileA) = try await makeProcessorWithCellACached()
        let resolvedWithReal = realProcessor.resolveTile(
            for: movedGcj,
            apiKey: "",
            enabled: true,
            uptime: 700.1,
            effectiveScale: realScale
        )
        let held = try XCTUnwrap(resolvedWithReal, "Real effectiveScale must preserve still-valid old tile at 115px")
        XCTAssertEqual(held.token, tileA.token)

        let align = NavigationTileAlignment(
            zoom: held.cell.zoom,
            centerWorldPx: held.cell.centerWorldPx,
            token: held.token,
            tileSizePx: held.tileSizePx
        )
        let navOut = navEngine.update(
            wgs84Point: movedWgs,
            gpsAccuracyMeters: 5.0,
            headingDegrees: 90.0,
            speedKmh: 20.0,
            uptime: 700.1,
            tileAlignment: align,
            fixUptime: 700.1,
            simpleMode: false,
            hasValidCourse: true,
            northUp: false
        )
        XCTAssertTrue(navOut.hudState.hasMapBackdrop, "HUD projection must agree the preserved tile is still visible")
        XCTAssertEqual(navOut.hudState.mapBackdropScale, realScale, accuracy: 0.001)
        realProcessor.clearCache()
    }

    // MARK: - P2: 临近转弯自动放大（45 km/h，距转弯 112 m -> 106 m）同帧底图同步回归测试

    func testApproachingTurnAutoZoomUsesSameFrameMatchAndScaleWithoutDroppingBackdrop() async throws {
        let img = makeTestCGImage(width: 1024, height: 1024)
        let originGcj = NavigationGeoPoint(latitude: 31.2304, longitude: 121.4737)
        let tileMpp = GeoCoordMath.metersPerPixel(latitude: originGcj.latitude, zoom: DarkMapTileProcessor.tileZoom)

        // Build a straight eastbound leg (~500 m) followed by a right turn south (~200 m).
        let originWorld = GeoCoordMath.latLngToWorldPx(originGcj, zoom: DarkMapTileProcessor.tileZoom)
        let leg1Meters = 500.0
        let leg1Px = leg1Meters / tileMpp
        let turnGcj = GeoCoordMath.worldPxToLatLng(
            GeoCoordMath.MercatorPixel(x: originWorld.x + leg1Px, y: originWorld.y),
            zoom: DarkMapTileProcessor.tileZoom
        )
        let destGcj = GeoCoordMath.worldPxToLatLng(
            GeoCoordMath.MercatorPixel(x: originWorld.x + leg1Px, y: originWorld.y + 200.0 / tileMpp),
            zoom: DarkMapTileProcessor.tileZoom
        )
        let route = NavigationRoute(
            travelMode: .electrobike,
            origin: originGcj,
            destination: destGcj,
            destinationName: "测试转弯终点",
            totalDistanceMeters: 700.0,
            totalDurationSeconds: 70.0,
            steps: [
                NavigationRouteStep(
                    instruction: "向东直行 500 米右转",
                    roadName: "测试东路",
                    orientation: "东",
                    distanceMeters: 500.0,
                    durationSeconds: 50.0,
                    maneuver: .right,
                    rawAction: "右转",
                    polyline: [originGcj, turnGcj]
                ),
                NavigationRouteStep(
                    instruction: "向南直行 200 米到达终点",
                    roadName: "测试南路",
                    orientation: "南",
                    distanceMeters: 200.0,
                    durationSeconds: 20.0,
                    maneuver: .arrive,
                    rawAction: "到达",
                    polyline: [turnGcj, destGcj]
                )
            ]
        )

        // Position 1: ~112 m before turn (>= 110 m threshold -> 45 km/h targetMpp = 2.30, effectiveScale ~0.89)
        let pos112Gcj = GeoCoordMath.worldPxToLatLng(
            GeoCoordMath.MercatorPixel(x: originWorld.x + (leg1Meters - 112.0) / tileMpp, y: originWorld.y),
            zoom: DarkMapTileProcessor.tileZoom
        )
        let pos112Wgs = Self.approxGcj02ToWgs84(pos112Gcj)

        // Position 2: ~106 m before turn (< 110 m threshold -> triggers turn auto-zoom targetMpp = 1.25)
        let pos106Gcj = GeoCoordMath.worldPxToLatLng(
            GeoCoordMath.MercatorPixel(x: originWorld.x + (leg1Meters - 106.0) / tileMpp, y: originWorld.y),
            zoom: DarkMapTileProcessor.tileZoom
        )
        let pos106Wgs = Self.approxGcj02ToWgs84(pos106Gcj)

        let engine = CyclingNavigationEngine()
        engine.startRoute(route, at: 800.0)

        // Frame 1 (first frame after init): verify tile query gets exact Frame-1 scale (not uninitialized 1.60)
        var frame1Query: NavigationTileQuery?
        let out1 = engine.update(
            wgs84Point: pos112Wgs,
            gpsAccuracyMeters: 4.0,
            headingDegrees: 90.0,
            speedKmh: 45.0,
            uptime: 801.0,
            tileZoom: DarkMapTileProcessor.tileZoom,
            fixUptime: 801.0,
            simpleMode: false,
            hasValidCourse: true,
            northUp: false
        ) { query in
            frame1Query = query
            let cell = GeoCoordMath.quantizedTileCell(
                for: query.gcjPoint,
                zoom: query.zoom,
                gridStepPx: DarkMapTileProcessor.gridStepPx
            )
            return NavigationTileAlignment(
                zoom: cell.zoom,
                centerWorldPx: cell.centerWorldPx,
                token: 1,
                tileSizePx: DarkMapTileProcessor.tileSizePx
            )
        }
        let q1 = try XCTUnwrap(frame1Query)
        XCTAssertGreaterThan(out1.hudState.nextTurnDistanceMeters, 110.0)
        XCTAssertEqual(q1.effectiveScale, out1.hudState.mapBackdropScale, accuracy: 1e-6)
        XCTAssertEqual(q1.effectiveScale, tileMpp / 2.30, accuracy: 0.01)
        XCTAssertTrue(out1.hudState.hasMapBackdrop)

        // Warm an old cached tile whose center is 140 px west of pos106:
        // At stale Frame-1 scale (~0.89), maxSafeTileOffsetPx ~133.6 px (< 140 px -> would prematurely discard!).
        // At true Frame-2 auto-zoomed scale (~1.28), maxSafeTileOffsetPx ~171 px (> 140 px -> must keep!).
        let pos106World = GeoCoordMath.latLngToWorldPx(pos106Gcj, zoom: DarkMapTileProcessor.tileZoom)
        let oldTileSeedGcj = GeoCoordMath.worldPxToLatLng(
            GeoCoordMath.MercatorPixel(x: pos106World.x - 140.0, y: pos106World.y),
            zoom: DarkMapTileProcessor.tileZoom
        )
        let oldTileCell = GeoCoordMath.quantizedTileCell(
            for: oldTileSeedGcj,
            zoom: DarkMapTileProcessor.tileZoom,
            gridStepPx: DarkMapTileProcessor.gridStepPx
        )
        let offsetToOldTilePx = abs(pos106World.x - oldTileCell.centerWorldPx.x)
        let staleMaxSafe = CyclingNavigationEngine.maxSafeTileOffsetPx(
            tileSizePx: DarkMapTileProcessor.tileSizePx,
            effectiveScale: q1.effectiveScale
        )
        // Adjust if quantization landed slightly under staleMaxSafe; pick cell 1 step further west if needed
        let warmSeedWorld = offsetToOldTilePx > staleMaxSafe + 2.0
            ? oldTileCell.centerWorldPx
            : GeoCoordMath.MercatorPixel(x: oldTileCell.centerWorldPx.x - DarkMapTileProcessor.gridStepPx, y: oldTileCell.centerWorldPx.y)
        let warmSeedGcj = GeoCoordMath.worldPxToLatLng(warmSeedWorld, zoom: DarkMapTileProcessor.tileZoom)

        let processor = DarkMapTileProcessor()
        processor.allowKeylessCustomTile = true
        let stallNewTile = AtomicBool(false)
        processor.customTileFetcher = { _, _, _ in
            if stallNewTile.current {
                try? await Task.sleep(nanoseconds: 300_000_000)
                return nil
            }
            return img
        }
        _ = processor.resolveTile(for: warmSeedGcj, apiKey: "", enabled: true, uptime: 801.0, effectiveScale: q1.effectiveScale)
        var cachedOld: DarkMapTileProcessor.CachedTile?
        for _ in 0..<50 {
            if let hit = processor.resolveTile(for: warmSeedGcj, apiKey: "", enabled: true, uptime: 801.05, effectiveScale: q1.effectiveScale) {
                cachedOld = hit
                break
            }
            try await Task.sleep(nanoseconds: 15_000_000)
        }
        let oldTile = try XCTUnwrap(cachedOld, "Expected warm old tile to cache")
        stallNewTile.current = true

        // Sanity check: stale Frame-1 scale WOULD have discarded oldTile at pos106
        let actualOffsetPx = abs(pos106World.x - oldTile.cell.centerWorldPx.x)
        XCTAssertGreaterThan(actualOffsetPx, staleMaxSafe, "Test geometry must exceed stale pre-zoom safe reach")

        // Frame 2 (45 km/h, distToTurn ~106 m < 110 m): single-frame pipeline passes post-zoom scale to resolveTile
        var frame2Query: NavigationTileQuery?
        var resolvedTokenFrame2: Int?
        let out2 = engine.update(
            wgs84Point: pos106Wgs,
            gpsAccuracyMeters: 4.0,
            headingDegrees: 90.0,
            speedKmh: 45.0,
            uptime: 801.5,
            tileZoom: DarkMapTileProcessor.tileZoom,
            fixUptime: 801.5,
            simpleMode: false,
            hasValidCourse: true,
            northUp: false
        ) { query in
            frame2Query = query
            let tile = processor.resolveTile(
                for: query.gcjPoint,
                apiKey: "",
                enabled: true,
                uptime: 801.5,
                styleMode: .darkCockpit,
                fullScreenCoverage: false,
                effectiveScale: query.effectiveScale
            )
            resolvedTokenFrame2 = tile?.token
            guard let tile else { return nil }
            return NavigationTileAlignment(
                zoom: tile.cell.zoom,
                centerWorldPx: tile.cell.centerWorldPx,
                token: tile.token,
                tileSizePx: tile.tileSizePx
            )
        }

        let q2 = try XCTUnwrap(frame2Query)
        XCTAssertLessThan(out2.hudState.nextTurnDistanceMeters, 110.0, "Frame 2 must cross 110 m turn auto-zoom threshold")
        XCTAssertGreaterThan(q2.effectiveScale, q1.effectiveScale + 0.25, "Frame 2 tile query must receive zoomed-in scale")
        XCTAssertEqual(q2.effectiveScale, out2.hudState.mapBackdropScale, accuracy: 1e-6, "Tile query scale must match HUD projection scale 1:1")
        XCTAssertEqual(resolvedTokenFrame2, oldTile.token, "Old tile must be preserved instead of prematurely discarded")
        XCTAssertTrue(out2.hudState.hasMapBackdrop, "HUD must not drop map backdrop when approaching turn at 45 km/h")
        processor.clearCache()
    }

    func testFullScreenArrivalTransitionUsesFreeRideCameraAndScaleWithoutDroppingBackdrop() async throws {
        let img = makeTestCGImage(width: 2048, height: 2048)
        let anchorGcj = NavigationGeoPoint(latitude: 31.2304, longitude: 121.4737)
        let oldCell = GeoCoordMath.quantizedTileCell(
            for: anchorGcj,
            zoom: DarkMapTileProcessor.tileZoom,
            gridStepPx: DarkMapTileProcessor.fullScreenGridStepPx
        )
        let tileMpp = GeoCoordMath.metersPerPixel(latitude: oldCell.center.latitude, zoom: DarkMapTileProcessor.tileZoom)

        // Expected free-ride smoothed scale on arrival frame (dt = 0.5s, from nav 1.25 -> free-ride 1.60 at 20 km/h)
        let zoomAlpha = 1.0 - exp(-0.5 / 0.45)
        let expectedArrivedMpp = 1.25 + (1.6 - 1.25) * zoomAlpha
        let expectedArrivedScale = CyclingNavigationEngine.computeEffectiveScale(
            latitude: oldCell.center.latitude,
            zoom: DarkMapTileProcessor.tileZoom,
            metersPerPx: expectedArrivedMpp
        )
        let arrivedMaxSafe = CyclingNavigationEngine.maxSafeTileOffsetPx(
            tileSizePx: DarkMapTileProcessor.fullScreenTileSizePx,
            effectiveScale: expectedArrivedScale
        )

        // Place free-ride GPS point 0.8 px INSIDE arrivedMaxSafe north of oldCell center,
        // and place route centerline 1.6 px (~3.2 m) further north -> snapped nav camera would be 0.8 px OUTSIDE arrivedMaxSafe!
        let riderArrivedWorld = GeoCoordMath.MercatorPixel(
            x: oldCell.centerWorldPx.x,
            y: oldCell.centerWorldPx.y - (arrivedMaxSafe - 0.8)
        )
        let destWorld = GeoCoordMath.MercatorPixel(
            x: oldCell.centerWorldPx.x,
            y: riderArrivedWorld.y - 1.6
        )
        let originWorld = GeoCoordMath.MercatorPixel(
            x: destWorld.x - 200.0 / tileMpp,
            y: destWorld.y
        )
        let riderFrame1World = GeoCoordMath.MercatorPixel(
            x: destWorld.x - 30.0 / tileMpp,
            y: riderArrivedWorld.y
        )

        let originGcj = GeoCoordMath.worldPxToLatLng(originWorld, zoom: DarkMapTileProcessor.tileZoom)
        let destGcj = GeoCoordMath.worldPxToLatLng(destWorld, zoom: DarkMapTileProcessor.tileZoom)
        let frame1Gcj = GeoCoordMath.worldPxToLatLng(riderFrame1World, zoom: DarkMapTileProcessor.tileZoom)
        let arrivedGcj = GeoCoordMath.worldPxToLatLng(riderArrivedWorld, zoom: DarkMapTileProcessor.tileZoom)
        let frame1Wgs = Self.approxGcj02ToWgs84(frame1Gcj)
        let arrivedWgs = Self.approxGcj02ToWgs84(arrivedGcj)

        let legDist = GeoCoordMath.haversineMeters(originGcj, destGcj)
        let route = NavigationRoute(
            travelMode: .electrobike,
            origin: originGcj,
            destination: destGcj,
            destinationName: "到达切换回归终点",
            totalDistanceMeters: legDist,
            totalDurationSeconds: 36.0,
            steps: [
                NavigationRouteStep(
                    instruction: "向东直行到达终点",
                    roadName: "测试直路",
                    orientation: "东",
                    distanceMeters: legDist,
                    durationSeconds: 36.0,
                    maneuver: .arrive,
                    rawAction: "到达",
                    polyline: [originGcj, destGcj]
                )
            ]
        )

        // Warm old full-screen tile at oldCell and stall subsequent fetches
        let processor = DarkMapTileProcessor()
        processor.allowKeylessCustomTile = true
        let stallNewTile = AtomicBool(false)
        processor.customTileFetcher = { _, _, _ in
            if stallNewTile.current {
                try? await Task.sleep(nanoseconds: 300_000_000)
                return nil
            }
            return img
        }
        _ = processor.resolveTile(
            for: oldCell.center,
            apiKey: "",
            enabled: true,
            uptime: 900.0,
            styleMode: .darkCockpit,
            fullScreenCoverage: true,
            effectiveScale: expectedArrivedScale
        )
        var cachedOld: DarkMapTileProcessor.CachedTile?
        for _ in 0..<50 {
            if let hit = processor.resolveTile(
                for: oldCell.center,
                apiKey: "",
                enabled: true,
                uptime: 900.05,
                styleMode: .darkCockpit,
                fullScreenCoverage: true,
                effectiveScale: expectedArrivedScale
            ) {
                cachedOld = hit
                break
            }
            try await Task.sleep(nanoseconds: 15_000_000)
        }
        let oldTile = try XCTUnwrap(cachedOld, "Expected initial full-screen old tile to cache")
        XCTAssertEqual(oldTile.tileSizePx, DarkMapTileProcessor.fullScreenTileSizePx)
        stallNewTile.current = true

        // Sanity check: snapped navigation camera (destGcj) WOULD discard oldTile at arrivedScale
        let snappedOutOfBounds = processor.resolveTile(
            for: destGcj,
            apiKey: "",
            enabled: true,
            uptime: 900.1,
            styleMode: .darkCockpit,
            fullScreenCoverage: true,
            effectiveScale: expectedArrivedScale
        )
        XCTAssertNil(snappedOutOfBounds, "Snapped navigation camera must exceed maxSafe and discard oldTile")

        let engine = CyclingNavigationEngine()
        engine.startRoute(route, at: 900.0)

        // Frame 1: 30 m before destination, 3.2 m south of route -> initializes nav zoom (1.25) & full road snap (1.0)
        let out1 = engine.update(
            wgs84Point: frame1Wgs,
            gpsAccuracyMeters: 4.0,
            headingDegrees: 90.0,
            speedKmh: 20.0,
            uptime: 900.0,
            fixUptime: 900.0,
            simpleMode: false,
            hasValidCourse: true,
            northUp: false
        )
        XCTAssertEqual(out1.hudState.status, .navigating)

        // Frame 2: Arrival frame! Must query tile with unsnapped free-ride GPS camera & free-ride scale
        var arrivalQuery: NavigationTileQuery?
        var arrivalResolvedToken: Int?
        let arrivedOut = engine.update(
            wgs84Point: arrivedWgs,
            gpsAccuracyMeters: 4.0,
            headingDegrees: 90.0,
            speedKmh: 20.0,
            uptime: 900.5,
            tileZoom: DarkMapTileProcessor.tileZoom,
            fixUptime: 900.5,
            simpleMode: false,
            hasValidCourse: true,
            northUp: false
        ) { query in
            arrivalQuery = query
            let tile = processor.resolveTile(
                for: query.gcjPoint,
                apiKey: "",
                enabled: true,
                uptime: 900.5,
                styleMode: .darkCockpit,
                fullScreenCoverage: true,
                effectiveScale: query.effectiveScale
            )
            arrivalResolvedToken = tile?.token
            guard let tile else { return nil }
            return NavigationTileAlignment(
                zoom: tile.cell.zoom,
                centerWorldPx: tile.cell.centerWorldPx,
                token: tile.token,
                tileSizePx: tile.tileSizePx
            )
        }

        let qArrived = try XCTUnwrap(arrivalQuery)
        XCTAssertEqual(arrivedOut.hudState.status, .arrived)
        XCTAssertEqual(qArrived.gcjPoint.latitude, arrivedGcj.latitude, accuracy: 1e-6, "Arrival tile query must use free-ride GPS latitude, not snapped route centerline")
        XCTAssertEqual(qArrived.gcjPoint.longitude, arrivedGcj.longitude, accuracy: 1e-6)
        XCTAssertEqual(qArrived.effectiveScale, arrivedOut.hudState.mapBackdropScale, accuracy: 1e-6)
        XCTAssertEqual(arrivalResolvedToken, oldTile.token, "Old full-screen tile must be preserved on arrival frame")
        XCTAssertTrue(arrivedOut.hudState.hasMapBackdrop, "Arrival frame must keep map backdrop visible")

        // Immediate full-screen transition to free-ride idle HUD using unified single-frame pipeline
        engine.stopNavigation()
        var idleQuery: NavigationTileQuery?
        var idleResolvedToken: Int?
        let idleOut = engine.update(
            wgs84Point: arrivedWgs,
            gpsAccuracyMeters: 4.0,
            headingDegrees: 90.0,
            speedKmh: 20.0,
            uptime: 900.5,
            tileZoom: DarkMapTileProcessor.tileZoom,
            fixUptime: 900.5,
            simpleMode: false,
            hasValidCourse: true,
            northUp: false
        ) { query in
            idleQuery = query
            let tile = processor.resolveTile(
                for: query.gcjPoint,
                apiKey: "",
                enabled: true,
                uptime: 900.5,
                styleMode: .darkCockpit,
                fullScreenCoverage: true,
                effectiveScale: query.effectiveScale
            )
            idleResolvedToken = tile?.token
            guard let tile else { return nil }
            return NavigationTileAlignment(
                zoom: tile.cell.zoom,
                centerWorldPx: tile.cell.centerWorldPx,
                token: tile.token,
                tileSizePx: tile.tileSizePx
            )
        }

        let qIdle = try XCTUnwrap(idleQuery)
        XCTAssertEqual(idleOut.hudState.status, .idle)
        XCTAssertEqual(qIdle.gcjPoint.latitude, arrivedGcj.latitude, accuracy: 1e-6)
        XCTAssertEqual(qIdle.effectiveScale, idleOut.hudState.mapBackdropScale, accuracy: 1e-6)
        XCTAssertEqual(idleResolvedToken, oldTile.token, "Free-ride switch frame must keep old tile without blank flash")
        XCTAssertTrue(idleOut.hudState.hasMapBackdrop)
        processor.clearCache()
    }

    private static func approxGcj02ToWgs84(_ gcj: NavigationGeoPoint) -> NavigationGeoPoint {
        var wgs = gcj
        for _ in 0..<4 {
            let mapped = GeoCoordMath.wgs84ToGcj02(wgs)
            wgs = NavigationGeoPoint(
                latitude: wgs.latitude - (mapped.latitude - gcj.latitude),
                longitude: wgs.longitude - (mapped.longitude - gcj.longitude)
            )
        }
        return wgs
    }
}
