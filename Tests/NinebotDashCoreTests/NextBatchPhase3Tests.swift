// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

import CoreGraphics
import Foundation
import ImageIO
import SQLite3
import UniformTypeIdentifiers
import XCTest
@testable import NinebotDashCore

final class NextBatchPhase3Tests: XCTestCase {
    private var tempRoot: URL!

    override func setUp() {
        super.setUp()
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("NinebotDashPhase3Tests_\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: tempRoot)
        super.tearDown()
    }

    // MARK: - Helpers: Build Synthetic Isolated MBTiles Packs

    private func makeSolidPNGData(width: Int = 256, height: Int = 256, r: UInt8, g: UInt8, b: UInt8) -> Data {
        let bytesPerRow = width * 4
        var pixels = [UInt8](repeating: 0, count: bytesPerRow * height)
        for i in 0..<(width * height) {
            let off = i * 4
            pixels[off] = r
            pixels[off + 1] = g
            pixels[off + 2] = b
            pixels[off + 3] = 255
        }
        let cs = CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        let img = ctx.makeImage()!
        let mutable = NSMutableData()
        let dest = CGImageDestinationCreateWithData(mutable, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, img, nil)
        CGImageDestinationFinalize(dest)
        return mutable as Data
    }

    private func createMBTilesFile(
        named fileName: String,
        metadata: [String: String],
        tiles: [(z: Int, x: Int, row: Int, data: Data)]
    ) throws -> URL {
        let url = tempRoot.appendingPathComponent(fileName)
        try? FileManager.default.removeItem(at: url)
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }

        let schema = """
        CREATE TABLE metadata (name TEXT, value TEXT);
        CREATE TABLE tiles (zoom_level INTEGER, tile_column INTEGER, tile_row INTEGER, tile_data BLOB);
        """
        XCTAssertEqual(sqlite3_exec(db, schema, nil, nil, nil), SQLITE_OK)

        for (k, v) in metadata {
            var stmt: OpaquePointer?
            XCTAssertEqual(sqlite3_prepare_v2(db, "INSERT INTO metadata (name, value) VALUES (?1, ?2);", -1, &stmt, nil), SQLITE_OK)
            sqlite3_bind_text(stmt, 1, (k as NSString).utf8String, -1, nil)
            sqlite3_bind_text(stmt, 2, (v as NSString).utf8String, -1, nil)
            XCTAssertEqual(sqlite3_step(stmt), SQLITE_DONE)
            sqlite3_finalize(stmt)
        }

        for t in tiles {
            var stmt: OpaquePointer?
            XCTAssertEqual(sqlite3_prepare_v2(db, "INSERT INTO tiles (zoom_level, tile_column, tile_row, tile_data) VALUES (?1, ?2, ?3, ?4);", -1, &stmt, nil), SQLITE_OK)
            sqlite3_bind_int(stmt, 1, Int32(t.z))
            sqlite3_bind_int(stmt, 2, Int32(t.x))
            sqlite3_bind_int(stmt, 3, Int32(t.row))
            _ = t.data.withUnsafeBytes { rawBuf in
                sqlite3_bind_blob(stmt, 4, rawBuf.baseAddress, Int32(t.data.count), nil)
            }
            XCTAssertEqual(sqlite3_step(stmt), SQLITE_DONE)
            sqlite3_finalize(stmt)
        }
        return url
    }

    private func sampleCenterRGB(of image: CGImage) -> (r: UInt8, g: UInt8, b: UInt8) {
        let w = image.width
        let h = image.height
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        let cs = CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(
            data: &buf,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let off = ((h / 2) * w + (w / 2)) * 4
        return (buf[off], buf[off + 1], buf[off + 2])
    }

    // MARK: - 01. 三源 + 本地源能力与许可声明

    func testF08_01_ProviderCapabilitiesAndAppleNuancedPolicy() {
        let hd = MapTileProviderOfflineCapability.capability(for: .amapHD)
        let st = MapTileProviderOfflineCapability.capability(for: .amapStatic)
        let apple = MapTileProviderOfflineCapability.capability(for: .appleMaps)
        let local = MapTileProviderOfflineCapability.capability(for: .localMBTiles)

        XCTAssertFalse(hd.supportsPersistentOfflineCache)
        XCTAssertFalse(st.supportsPersistentOfflineCache)
        XCTAssertFalse(apple.supportsPersistentOfflineCache)
        XCTAssertTrue(local.supportsPersistentOfflineCache)
        XCTAssertFalse(local.requiresNetwork)
        XCTAssertFalse(local.allowsSilentNetworkFallback)

        // Apple 表述明确有限临时缓存，不全面允许持久化也不误称全面禁止缓存
        XCTAssertTrue(apple.licenseNotice.contains("有限临时缓存"))
        XCTAssertTrue(apple.offlineNavigationDisclaimer.contains("搜索目的地和偏航后重新规划路线需要联网"))
        XCTAssertTrue(local.licenseNotice.contains("只读取本地离线包"))
    }

    // MARK: - 02. 区分仪表热点与可用联网 Wi-Fi（零外部探测）

    func testF08_02_NetworkClassifierDistinguishesDashboardHotspotAndUnverifiedWifi() {
        // 1. 九号明确仪表热点子网 192.168.49.x：即便 NWPath.satisfied == true 也绝不能判为可用联网 Wi-Fi
        let hotspot49 = MapNetworkReachabilityClassifier.classify(
            MapNetworkPathSnapshot(
                pathSatisfied: true,
                usesWifi: true,
                usesCellular: false,
                wifiIPv4: "192.168.49.23",
                nowUptimeSec: 100
            )
        )
        XCTAssertTrue(hotspot49.isDashboardHotspot)
        XCTAssertFalse(hotspot49.isConfirmedInternetWifi)
        if case .dashboardHotspotNoInternet(let sub) = hotspot49 {
            XCTAssertEqual(sub, "192.168.49.1")
        } else {
            XCTFail("Expected dashboardHotspotNoInternet, got \(hotspot49)")
        }

        // 2. 仪表热点 + 蜂窝回落：仍不得视为可用联网 Wi-Fi
        let hotspotCellular = MapNetworkReachabilityClassifier.classify(
            MapNetworkPathSnapshot(
                pathSatisfied: true,
                usesWifi: true,
                usesCellular: true,
                wifiIPv4: "192.168.169.10",
                nowUptimeSec: 100
            )
        )
        XCTAssertTrue(hotspotCellular.isDashboardHotspot)
        XCTAssertFalse(hotspotCellular.isConfirmedInternetWifi)
        if case .dashboardHotspotWithCellularFallback(let sub) = hotspotCellular {
            XCTAssertEqual(sub, "192.168.169.1")
        } else {
            XCTFail("Expected dashboardHotspotWithCellularFallback")
        }

        // 3. 歧义子网 192.168.1.x：无投屏无 BLE 时按普通非仪表 Wi-Fi 处理；且仅 satisfied 不直接断言已确认联网
        let homeUnverified = MapNetworkReachabilityClassifier.classify(
            MapNetworkPathSnapshot(
                pathSatisfied: true,
                usesWifi: true,
                usesCellular: false,
                wifiIPv4: "192.168.1.88",
                isDashboardStreamActive: false,
                isVehicleBLEConnected: false,
                nowUptimeSec: 100
            )
        )
        XCTAssertEqual(homeUnverified, .wifiPendingVerification)
        XCTAssertFalse(homeUnverified.isConfirmedInternetWifi)
        XCTAssertFalse(homeUnverified.isDashboardHotspot)

        // 4. 同网段 192.168.1.x 但车辆 BLE 已连 -> 识别为仪表热点
        let dash1x = MapNetworkReachabilityClassifier.classify(
            MapNetworkPathSnapshot(
                pathSatisfied: true,
                usesWifi: true,
                usesCellular: false,
                wifiIPv4: "192.168.1.88",
                isDashboardStreamActive: false,
                isVehicleBLEConnected: true,
                nowUptimeSec: 100
            )
        )
        XCTAssertTrue(dash1x.isDashboardHotspot)
        XCTAssertFalse(dash1x.isConfirmedInternetWifi)

        // 5. 非仪表 Wi-Fi + 近期真实业务请求成功 -> 确认可用 Wi-Fi
        let wifiConfirmed = MapNetworkReachabilityClassifier.classify(
            MapNetworkPathSnapshot(
                pathSatisfied: true,
                usesWifi: true,
                usesCellular: false,
                wifiIPv4: "10.0.0.15",
                nowUptimeSec: 120,
                recentObservation: MapOnlineRequestObservation(succeeded: true, uptimeSec: 110),
                consecutiveOnlineFailures: 0
            )
        )
        XCTAssertEqual(wifiConfirmed, .wifiInternetConfirmed)
        XCTAssertTrue(wifiConfirmed.isConfirmedInternetWifi)

        // 6. 非仪表 Wi-Fi + 近期真实业务请求失败 -> 弱网/不可达
        let wifiDegraded = MapNetworkReachabilityClassifier.classify(
            MapNetworkPathSnapshot(
                pathSatisfied: true,
                usesWifi: true,
                usesCellular: false,
                wifiIPv4: "10.0.0.15",
                nowUptimeSec: 120,
                recentObservation: MapOnlineRequestObservation(succeeded: false, uptimeSec: 118, errorCategory: "network_timeout"),
                consecutiveOnlineFailures: 1
            )
        )
        XCTAssertFalse(wifiDegraded.isConfirmedInternetWifi)
        XCTAssertTrue(wifiDegraded.isOfflineOrDegraded)

        // 7. 完全离线
        let offline = MapNetworkReachabilityClassifier.classify(
            MapNetworkPathSnapshot(pathSatisfied: false, usesWifi: false, usesCellular: false)
        )
        XCTAssertEqual(offline, .offline)
    }

    // MARK: - 03. MBTiles 坏包、空包、矢量 PBF 包拒绝校验

    func testF08_03_RejectsCorruptedEmptyAndVectorMBTilesPacks() throws {
        let storeDir = tempRoot.appendingPathComponent("store_bad", isDirectory: true)
        let store = LocalMBTilesStore(directory: storeDir)

        // A. 非 SQLite 垃圾文件
        let junkURL = tempRoot.appendingPathComponent("junk.mbtiles")
        try Data("not a sqlite file at all".utf8).write(to: junkURL)
        if case .failure(.invalidSQLiteContainer) = store.importPack(from: junkURL) {
            // ok
        } else {
            XCTFail("Expected invalidSQLiteContainer for junk file")
        }

        // B. 矢量 PBF 包拒收
        let pbfURL = try createMBTilesFile(
            named: "vector.mbtiles",
            metadata: ["name": "VectorTest", "format": "pbf", "minzoom": "14", "maxzoom": "16"],
            tiles: [(16, 100, 100, Data([0x1F, 0x8B, 0x08, 0x00, 0x01]))]
        )
        if case .failure(.unsupportedTileFormat) = store.importPack(from: pbfURL) {
            // ok
        } else {
            XCTFail("Expected unsupportedTileFormat for PBF pack")
        }

        // C. 空瓦片包拒收
        let emptyURL = try createMBTilesFile(
            named: "empty.mbtiles",
            metadata: ["name": "EmptyPack", "format": "png"],
            tiles: []
        )
        if case .failure(.emptyPack) = store.importPack(from: emptyURL) {
            // ok
        } else {
            XCTFail("Expected emptyPack")
        }

        // D. 声明 PNG 但瓦片载荷损坏拒收
        let brokenTileURL = try createMBTilesFile(
            named: "broken_png.mbtiles",
            metadata: ["name": "BrokenPNG", "format": "png"],
            tiles: [(16, 100, 100, Data([0x89, 0x50, 0x4E, 0x47, 0x00, 0x00]))]
        )
        if case .failure(.corruptedTilePayload) = store.importPack(from: brokenTileURL) {
            // ok
        } else {
            XCTFail("Expected corruptedTilePayload")
        }

        // 确认失败后无任何残留包或 .tmp 文件
        XCTAssertTrue(store.allPacks().isEmpty)
        let managedDir = storeDir.appendingPathComponent("MBTiles", isDirectory: true)
        let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: managedDir.path)) ?? []
        XCTAssertTrue(leftovers.isEmpty, "Expected no leftover tmp files, found \(leftovers)")
    }

    // MARK: - 04. 导入、原包零修改、进度、取消、空间不足与重启恢复

    func testF08_04_ImportProgressCancelDiskSpaceQuotaAndRestartPersistence() throws {
        let png = makeSolidPNGData(r: 20, g: 180, b: 90)
        let sourceURL = try createMBTilesFile(
            named: "beijing_valid.mbtiles",
            metadata: [
                "name": "北京测试离线包",
                "format": "png",
                "scheme": "tms",
                "minzoom": "16",
                "maxzoom": "16",
                "bounds": "116.20,39.80,116.60,40.10"
            ],
            tiles: [(16, 53970, (1 << 16) - 1 - 24830, png)]
        )
        let originalBytesBefore = try Data(contentsOf: sourceURL)

        // A. 磁盘空间不足拒绝
        let lowDiskDir = tempRoot.appendingPathComponent("store_lowdisk", isDirectory: true)
        let lowDiskStore = LocalMBTilesStore(
            directory: lowDiskDir,
            minimumFreeDiskBufferBytes: 64 * 1024 * 1024,
            freeDiskSpaceProvider: { _ in 10 * 1024 * 1024 } // 仅 10MB 可用
        )
        if case .failure(.insufficientDiskSpace) = lowDiskStore.importPack(from: sourceURL) {
            // ok
        } else {
            XCTFail("Expected insufficientDiskSpace")
        }

        // B. 取消导入：清理临时文件且原包完整
        let cancelDir = tempRoot.appendingPathComponent("store_cancel", isDirectory: true)
        let cancelStore = LocalMBTilesStore(directory: cancelDir)
        let cancelRes = cancelStore.importPack(from: sourceURL, isCancelled: { true })
        if case .failure(.cancelled) = cancelRes {
            // ok
        } else {
            XCTFail("Expected cancelled, got \(cancelRes)")
        }
        XCTAssertTrue(cancelStore.allPacks().isEmpty)

        // C. 正常导入 + 进度回调 + 重启后依然可用
        let normalDir = tempRoot.appendingPathComponent("store_normal", isDirectory: true)
        let store1 = LocalMBTilesStore(directory: normalDir)
        var progressValues: [Double] = []
        let importRes = store1.importPack(from: sourceURL, progress: { progressValues.append($0) })
        let pack: LocalMBTilesPack
        switch importRes {
        case .success(let p): pack = p
        case .failure(let e): XCTFail("Unexpected import error: \(e)"); return
        }
        XCTAssertEqual(pack.displayName, "北京测试离线包")
        XCTAssertEqual(pack.format, .png)
        XCTAssertEqual(pack.scheme, .tms)
        XCTAssertEqual(pack.coordinateSystem, .wgs84WebMercator)
        XCTAssertEqual(progressValues.last, 1.0)
        XCTAssertEqual(store1.selectedPack()?.id, pack.id)

        // 原包零修改
        let originalBytesAfter = try Data(contentsOf: sourceURL)
        XCTAssertEqual(originalBytesBefore, originalBytesAfter)

        // 切换坐标系为 GCJ-02 并模拟重启
        XCTAssertNoThrow(try store1.updateCoordinateSystem(packId: pack.id, crs: .gcj02WebMercator).get())
        let storeAfterRestart = LocalMBTilesStore(directory: normalDir)
        XCTAssertEqual(storeAfterRestart.storageState, .healthy)
        XCTAssertEqual(storeAfterRestart.allPacks().count, 1)
        XCTAssertEqual(storeAfterRestart.selectedPack()?.id, pack.id)
        XCTAssertEqual(storeAfterRestart.selectedPack()?.coordinateSystem, .gcj02WebMercator)

        // 清理全部后原外部文件仍存在且受管空间归零
        XCTAssertNoThrow(try storeAfterRestart.clearAllPacks().get())
        XCTAssertTrue(storeAfterRestart.allPacks().isEmpty)
        XCTAssertEqual(storeAfterRestart.totalUsedBytes(), 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: sourceURL.path))
    }

    // MARK: - 05. 坐标对齐（WGS-84 ↔ GCJ-02）、TMS/XYZ 与日夜显示

    func testF08_05_CoordinateAlignmentTMSXYZAndDayNightRendering() throws {
        // 选取北京天安门附近 GCJ-02 坐标，其 WGS-84 与 GCJ-02 存在明显偏移（约 500m）
        let gcjPoint = NavigationGeoPoint(latitude: 39.9087, longitude: 116.3975)
        let cell = GeoCoordMath.quantizedTileCell(for: gcjPoint, zoom: 16, gridStepPx: 128.0)

        let wgsCenter = GeoCoordMath.gcj02ToWgs84(cell.center)
        let wgsWorld = GeoCoordMath.latLngToWorldPx(wgsCenter, zoom: 16)
        let wgsTx = Int(floor(wgsWorld.x / 256.0))
        let wgsTy = Int(floor(wgsWorld.y / 256.0))
        let wgsTmsRow = (1 << 16) - 1 - wgsTy

        let gcjWorld = GeoCoordMath.latLngToWorldPx(cell.center, zoom: 16)
        let gcjTx = Int(floor(gcjWorld.x / 256.0))
        let gcjTy = Int(floor(gcjWorld.y / 256.0))
        // 验证在 z16 下 WGS-84 与 GCJ-02 确实不在同一个瓦片格（证明坐标转换生效）
        XCTAssertTrue(wgsTx != gcjTx || wgsTy != gcjTy)

        // 仅在 WGS-84 对应格放置亮绿瓦片（r=40, g=220, b=60），在 GCJ-02 格不放瓦片
        let greenPNG = makeSolidPNGData(r: 40, g: 220, b: 60)
        let tmsPackURL = try createMBTilesFile(
            named: "wgs_tms.mbtiles",
            metadata: ["name": "WGS_TMS", "format": "png", "scheme": "tms", "minzoom": "16", "maxzoom": "16"],
            tiles: [(16, wgsTx, wgsTmsRow, greenPNG)]
        )
        let xyzPackURL = try createMBTilesFile(
            named: "wgs_xyz.mbtiles",
            metadata: ["name": "WGS_XYZ", "format": "png", "scheme": "xyz", "minzoom": "16", "maxzoom": "16"],
            tiles: [(16, wgsTx, wgsTy, greenPNG)]
        )

        let store = LocalMBTilesStore(directory: tempRoot.appendingPathComponent("store_crs", isDirectory: true))
        let tmsPack = try store.importPack(from: tmsPackURL).get()
        let xyzPack = try store.importPack(from: xyzPackURL).get()

        // 1. TMS + WGS-84 自动对齐 GCJ-02 命中日间底图
        let tmsDay = LocalMBTilesReader.renderTile(
            from: store.managedFileURL(for: tmsPack),
            pack: tmsPack,
            cell: cell,
            sizePx: 512,
            styleMode: .originalDaylight
        )
        guard case .hit(let dayImg, let srcZ, let fb, _) = tmsDay else {
            XCTFail("Expected TMS WGS-84 hit for China GCJ-02 cell")
            return
        }
        XCTAssertEqual(srcZ, 16)
        XCTAssertFalse(fb)
        let dayRGB = sampleCenterRGB(of: dayImg)
        XCTAssertGreaterThan(dayRGB.g, 180)

        // 2. 暗黑模式正确压暗高亮度底图
        let tmsDark = LocalMBTilesReader.renderTile(
            from: store.managedFileURL(for: tmsPack),
            pack: tmsPack,
            cell: cell,
            sizePx: 512,
            styleMode: .darkCockpit
        )
        guard case .hit(let darkImg, _, _, _) = tmsDark else {
            XCTFail("Expected dark mode hit")
            return
        }
        let darkRGB = sampleCenterRGB(of: darkImg)
        XCTAssertLessThan(darkRGB.g, dayRGB.g)

        // 3. XYZ scheme 同样正确命中
        let xyzDay = LocalMBTilesReader.renderTile(
            from: store.managedFileURL(for: xyzPack),
            pack: xyzPack,
            cell: cell,
            sizePx: 512,
            styleMode: .originalDaylight
        )
        if case .hit = xyzDay {
            // ok
        } else {
            XCTFail("Expected XYZ hit")
        }

        // 4. 若强行切换该包为 GCJ-02（不逆解），则因 GCJ-02 格无瓦片而返回缺图（进一步证实 WGS-84 转换确实起作用）
        let gcjSwitched = try store.updateCoordinateSystem(packId: tmsPack.id, crs: .gcj02WebMercator).get()
        let gcjMiss = LocalMBTilesReader.renderTile(
            from: store.managedFileURL(for: gcjSwitched),
            pack: gcjSwitched,
            cell: cell,
            sizePx: 512,
            styleMode: .originalDaylight
        )
        if case .missing = gcjMiss {
            // ok
        } else {
            XCTFail("Expected missing when WGS-84 tile is queried without conversion in China")
        }
    }

    // MARK: - 06. 离线源缺图严禁静默联网或外发位置（真实 DarkMapTileProcessor 投屏链）

    func testF08_06_OfflineSourceMissingTileNeverFallsBackToOnlineNetwork() throws {
        final class AtomicCounter: @unchecked Sendable {
            private let lock = NSLock()
            private var value = 0
            func inc() { lock.withLock { value += 1 } }
            func get() -> Int { lock.withLock { value } }
        }
        let counter = AtomicCounter()
        let mockClient = AmapWebServiceClient { _ in
            counter.inc()
            throw AmapNavigationError.networkUnavailable(diagnosticCode: "should_never_be_called")
        }

        let processor = DarkMapTileProcessor(client: mockClient)
        processor.failureCooldownSeconds = 1.0
        let outcomeSem = DispatchSemaphore(value: 0)
        processor.onFetchOutcome = { _, _, _, _, _, _ in
            outcomeSem.signal()
        }
        processor.setProviderConfiguration(
            DarkMapTileProcessor.TileProviderConfiguration(
                richCustomTileFetcher: { _, _, _ in
                    .missing(reason: "当前路段超出离线包覆盖范围，未联网")
                },
                allowKeylessCustomTile: true,
                disallowOnlineStaticFallback: true,
                isOfflineSource: true
            )
        )

        let testPoint = NavigationGeoPoint(latitude: 31.2304, longitude: 121.4737)
        // 即使提供了合法高德 API Key，本地离线源缺图时也严禁回退高德静态图联网
        let first = processor.resolveTile(
            for: testPoint,
            apiKey: "0123456789abcdef0123456789abcdef",
            enabled: true,
            uptime: 10.0,
            styleMode: .darkCockpit
        )
        XCTAssertNil(first)
        XCTAssertEqual(outcomeSem.wait(timeout: .now() + 2.0), .success)

        let calls = counter.get()
        XCTAssertEqual(calls, 0, "Offline source MUST NEVER fall back to online static map")
        XCTAssertGreaterThan(processor.runtimeStatus.offlineMissingCount, 0)
        XCTAssertNotNil(processor.runtimeStatus.lastOfflineMissingReason)
    }

    // MARK: - 07. 沿途走廊预热、偏航增量补充、LRU 淘汰与 TTL 过期

    func testF08_07_CorridorWarmupIncrementalRerouteLRUAndTTL() throws {
        // 构造一条覆盖 3 个相邻网格的短路线
        let p0 = NavigationGeoPoint(latitude: 39.9080, longitude: 116.3970)
        let p1 = NavigationGeoPoint(latitude: 39.9095, longitude: 116.3970)
        let p2 = NavigationGeoPoint(latitude: 39.9110, longitude: 116.3970)
        let p2Alt = NavigationGeoPoint(latitude: 39.9095, longitude: 116.3995)

        let routeA = NavigationRoute(
            travelMode: .electrobike,
            origin: p0,
            destination: p2,
            destinationName: "路线A",
            totalDistanceMeters: 350,
            totalDurationSeconds: 60,
            steps: [
                NavigationRouteStep(
                    instruction: "直行",
                    roadName: "测试路",
                    orientation: "北",
                    distanceMeters: 350,
                    durationSeconds: 60,
                    maneuver: .straight,
                    rawAction: "直行",
                    polyline: [p0, p1, p2]
                )
            ]
        )
        let routeB = NavigationRoute(
            travelMode: .electrobike,
            origin: p0,
            destination: p2Alt,
            destinationName: "偏航新路线B",
            totalDistanceMeters: 360,
            totalDurationSeconds: 65,
            steps: [
                NavigationRouteStep(
                    instruction: "直行后右转",
                    roadName: "测试路",
                    orientation: "东",
                    distanceMeters: 360,
                    durationSeconds: 65,
                    maneuver: .right,
                    rawAction: "右转",
                    polyline: [p0, p1, p2Alt]
                )
            ]
        )

        let cellsA = OfflineRouteCorridorWarmupEngine.computeCorridorCells(route: routeA, fullScreenCoverage: false, bufferSteps: 0)
        let cellsB = OfflineRouteCorridorWarmupEngine.computeCorridorCells(route: routeB, fullScreenCoverage: false, bufferSteps: 0)
        XCTAssertFalse(cellsA.isEmpty)
        XCTAssertFalse(cellsB.isEmpty)

        // 为路线 A + B 所有覆盖瓦片生成本地 MBTiles（z16, WGS-84, TMS）
        let tilePNG = makeSolidPNGData(r: 200, g: 210, b: 220)
        var uniqueTiles: [String: (Int, Int, Int)] = [:]
        for c in (cellsA + cellsB) {
            let wgs = GeoCoordMath.gcj02ToWgs84(c.center)
            let wPx = GeoCoordMath.latLngToWorldPx(wgs, zoom: 16)
            let coords = AmapHDTileFetcher.coveredTileCoordinates(centerWorldPx: wPx, zoom: 16, sizePx: 512)
            for (tx, ty) in coords {
                let row = (1 << 16) - 1 - ty
                uniqueTiles["\(tx)_\(row)"] = (tx, row, 16)
            }
        }
        let packURL = try createMBTilesFile(
            named: "corridor.mbtiles",
            metadata: ["name": "走廊包", "format": "png", "scheme": "tms", "minzoom": "16", "maxzoom": "16"],
            tiles: uniqueTiles.values.map { ($0.2, $0.0, $0.1, tilePNG) }
        )
        let store = LocalMBTilesStore(directory: tempRoot.appendingPathComponent("store_corridor", isDirectory: true))
        let pack = try store.importPack(from: packURL).get()
        let managedURL = store.managedFileURL(for: pack)

        final class FakeClock: @unchecked Sendable {
            private let lock = NSLock()
            private var now: Double = 1000.0
            func get() -> Double { lock.withLock { now } }
            func advance(by delta: Double) { lock.withLock { now += delta } }
        }
        let clock = FakeClock()
        let engine = OfflineRouteCorridorWarmupEngine(
            config: .init(maxCachedEntries: 64, maxCachedBytes: 64 * 1024 * 1024, ttlSeconds: 60.0, maxLookaheadCellsPerWindow: 64, corridorBufferSteps: 0),
            uptimeProvider: { clock.get() }
        )

        func awaitTask(_ task: Task<Void, Never>?) {
            guard let task else { return }
            let sem = DispatchSemaphore(value: 0)
            Task.detached {
                await task.value
                sem.signal()
            }
            XCTAssertEqual(sem.wait(timeout: .now() + 5.0), .success)
        }

        // 1. 首次预热路线 A
        let taskA = engine.startWarmup(
            route: routeA,
            pack: pack,
            packFileURL: managedURL,
            styleMode: .darkCockpit,
            fullScreenCoverage: false,
            isReroute: false
        )
        awaitTask(taskA)
        let stA = engine.status
        XCTAssertEqual(stA.phase, .completed)
        XCTAssertEqual(stA.missingCoverageCells, 0)
        XCTAssertGreaterThan(stA.warmedHitCells, 0)

        // 2. 偏航重算路线 B：共享前半段直接复用，无需重复解码
        let taskB = engine.startWarmup(
            route: routeB,
            pack: pack,
            packFileURL: managedURL,
            styleMode: .darkCockpit,
            fullScreenCoverage: false,
            isReroute: true
        )
        awaitTask(taskB)
        let stB = engine.status
        XCTAssertEqual(stB.phase, .completed)
        XCTAssertTrue(stB.isIncrementalReroute)
        XCTAssertGreaterThan(stB.skippedAlreadyCachedCells, 0, "Shared reroute cells should reuse existing cache")

        // 3. TTL 过期验证：推进时钟超过 60s，缓存自动失效归零
        clock.advance(by: 120.0)
        XCTAssertEqual(engine.cachedEntryCount(), 0)

        // 4. LRU 上限验证：收紧上限为 4 格，预热超过 4 格后缓存条目不超过 4
        engine.updateConfig(.init(maxCachedEntries: 4, maxCachedBytes: 64 * 1024 * 1024, ttlSeconds: 600.0, maxLookaheadCellsPerWindow: 64, corridorBufferSteps: 0))
        let taskLRU = engine.startWarmup(
            route: routeA,
            pack: pack,
            packFileURL: managedURL,
            styleMode: .darkCockpit,
            fullScreenCoverage: false,
            isReroute: false
        )
        awaitTask(taskLRU)
        XCTAssertLessThanOrEqual(engine.cachedEntryCount(), 4)

        // 5. 清理缓存归零
        engine.clearCacheAndCancel()
        XCTAssertEqual(engine.cachedEntryCount(), 0)
        XCTAssertEqual(engine.status.phase, .idle)
    }

    // MARK: - 08. 缩放回退适配与越界缺图提示

    func testF08_08_ZoomOverzoomFallbackAndOutOfRangeMissing() throws {
        let gcjPoint = NavigationGeoPoint(latitude: 39.9087, longitude: 116.3975)
        let cellZ16 = GeoCoordMath.quantizedTileCell(for: gcjPoint, zoom: 16, gridStepPx: 128.0)
        let wgs = GeoCoordMath.gcj02ToWgs84(cellZ16.center)
        let wPx14 = GeoCoordMath.latLngToWorldPx(wgs, zoom: 14)
        let tx14 = Int(floor(wPx14.x / 256.0))
        let ty14 = Int(floor(wPx14.y / 256.0))
        let row14 = (1 << 14) - 1 - ty14

        let png = makeSolidPNGData(r: 90, g: 140, b: 220)
        let z14URL = try createMBTilesFile(
            named: "z14_only.mbtiles",
            metadata: ["name": "Z14Pack", "format": "png", "scheme": "tms", "minzoom": "14", "maxzoom": "14"],
            tiles: [(14, tx14, row14, png)]
        )
        let z10URL = try createMBTilesFile(
            named: "z10_only.mbtiles",
            metadata: ["name": "Z10Pack", "format": "png", "scheme": "tms", "minzoom": "10", "maxzoom": "10"],
            tiles: [(10, tx14 >> 4, (1 << 10) - 1 - (ty14 >> 4), png)]
        )

        let store = LocalMBTilesStore(directory: tempRoot.appendingPathComponent("store_zoom", isDirectory: true))
        let z14Pack = try store.importPack(from: z14URL).get()
        let z10Pack = try store.importPack(from: z10URL).get()

        // z14 -> z16（差 2 级 <= 3）：允许 overzoom 适配
        let res14 = LocalMBTilesReader.renderTile(
            from: store.managedFileURL(for: z14Pack),
            pack: z14Pack,
            cell: cellZ16,
            sizePx: 512,
            styleMode: .originalDaylight
        )
        if case .hit(_, let srcZ, let fb, _) = res14 {
            XCTAssertEqual(srcZ, 14)
            XCTAssertTrue(fb)
        } else {
            XCTFail("Expected z14 overzoom fallback hit")
        }

        // z10 -> z16（差 6 级 > 3）：明确返回缺图提示，不盲目放大糊图
        let res10 = LocalMBTilesReader.renderTile(
            from: store.managedFileURL(for: z10Pack),
            pack: z10Pack,
            cell: cellZ16,
            sizePx: 512,
            styleMode: .originalDaylight
        )
        if case .missing(let reason) = res10 {
            XCTAssertTrue(reason.contains("超出离线包范围"))
        } else {
            XCTFail("Expected out-of-range missing for z10 -> z16")
        }
    }

    // MARK: - 09. 损坏索引清单保护（禁止静默覆盖）

    func testF08_09_CorruptedRegistryProtectsExistingFileFromOverwrite() throws {
        let dir = tempRoot.appendingPathComponent("store_corrupt_reg", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let regURL = dir.appendingPathComponent("mbtiles_registry.json")
        let corruptPayload = Data("{ invalid json".utf8)
        try corruptPayload.write(to: regURL)

        let store = LocalMBTilesStore(directory: dir)
        if case .corrupted = store.storageState {
            // ok
        } else {
            XCTFail("Expected .corrupted storageState")
        }

        let validURL = try createMBTilesFile(
            named: "valid_for_protected.mbtiles",
            metadata: ["name": "Valid", "format": "png"],
            tiles: [(16, 1, 1, makeSolidPNGData(r: 10, g: 20, b: 30))]
        )
        if case .failure(.storageProtected) = store.importPack(from: validURL) {
            // ok
        } else {
            XCTFail("Expected .storageProtected refusal")
        }

        // 原始损坏清单文件未被覆盖
        XCTAssertEqual(try Data(contentsOf: regURL), corruptPayload)
    }

    // MARK: - 10. 模拟 ENOSPC 写盘失败清理临时文件，故障解除后重试成功

    func testF08_10_ImportENOSPCRollsBackAndRetriesCleanly() throws {
        final class FaultyWriter: MBTilesStreamWriter {
            private let inner: DefaultMBTilesStreamWriter
            private let failOnSync: Bool
            init(url: URL, failOnSync: Bool) throws {
                self.inner = try DefaultMBTilesStreamWriter(url: url)
                self.failOnSync = failOnSync
            }
            func write(_ chunk: Data) throws { try inner.write(chunk) }
            func synchronizeAndClose() throws {
                if failOnSync {
                    inner.abortAndClose()
                    throw NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC), userInfo: nil)
                }
                try inner.synchronizeAndClose()
            }
            func abortAndClose() { inner.abortAndClose() }
        }
        final class FaultyWriterFactory: MBTilesStreamWriterFactory, @unchecked Sendable {
            private let lock = NSLock()
            var failOnSync = true
            func openWriter(at url: URL) throws -> MBTilesStreamWriter {
                try FaultyWriter(url: url, failOnSync: lock.withLock { failOnSync })
            }
        }

        let factory = FaultyWriterFactory()
        let dir = tempRoot.appendingPathComponent("store_enospc", isDirectory: true)
        let store = LocalMBTilesStore(directory: dir, streamWriterFactory: factory)

        let srcURL = try createMBTilesFile(
            named: "retry_pack.mbtiles",
            metadata: ["name": "RetryPack", "format": "png"],
            tiles: [(16, 100, 100, makeSolidPNGData(r: 80, g: 160, b: 240))]
        )

        // 1. 首次导入在生产流式 synchronizeAndClose 阶段遭遇 ENOSPC（绝不吞错）
        if case .failure(.insufficientDiskSpace) = store.importPack(from: srcURL) {
            // ok
        } else {
            XCTFail("Expected insufficientDiskSpace on production stream synchronizeAndClose ENOSPC")
        }
        XCTAssertTrue(store.allPacks().isEmpty)

        // 2. 解除故障后重试成功
        factory.failOnSync = false
        let retryPack = try store.importPack(from: srcURL).get()
        XCTAssertEqual(retryPack.displayName, "RetryPack")
        XCTAssertEqual(store.allPacks().count, 1)
    }

    // MARK: - 11. 在线源断网非阻塞降级与被动观测更新

    func testF08_11_OnlineSourceOfflineDegradesNonBlockingAndFeedsPassiveObservation() throws {
        let mockClient = AmapWebServiceClient { _ in
            throw AmapNavigationError.networkUnavailable(diagnosticCode: "offline_test")
        }
        let processor = DarkMapTileProcessor(client: mockClient)
        processor.failureCooldownSeconds = 30.0
        let sem = DispatchSemaphore(value: 0)
        final class ObsBox: @unchecked Sendable {
            private let lock = NSLock()
            var obs: MapOnlineRequestObservation?
            func set(_ v: MapOnlineRequestObservation) { lock.withLock { obs = v } }
            func get() -> MapOnlineRequestObservation? { lock.withLock { obs } }
        }
        let box = ObsBox()
        processor.onFetchOutcome = { ok, uptime, cat, isOffline, _, performedNet in
            XCTAssertFalse(isOffline)
            XCTAssertTrue(performedNet)
            box.set(MapOnlineRequestObservation(succeeded: ok, uptimeSec: uptime, errorCategory: cat))
            sem.signal()
        }

        let t0 = Date()
        let tile = processor.resolveTile(
            for: NavigationGeoPoint(latitude: 39.9087, longitude: 116.3975),
            apiKey: "0123456789abcdef0123456789abcdef",
            enabled: true,
            uptime: 50.0,
            styleMode: .darkCockpit
        )
        let elapsed = Date().timeIntervalSince(t0)
        XCTAssertNil(tile)
        XCTAssertLessThan(elapsed, 0.2, "resolveTile must never block rendering thread")
        XCTAssertEqual(sem.wait(timeout: .now() + 2.0), .success)

        let rt = processor.runtimeStatus
        XCTAssertEqual(rt.consecutiveFailures, 1)
        XCTAssertGreaterThan(rt.cooldownCellCount, 0)
        XCTAssertTrue(rt.isDegraded)

        // 被动观测喂给网络状态机 -> 即使 NWPath.satisfied == true 也识别为 Wi-Fi 弱网/不可达
        let netState = MapNetworkReachabilityClassifier.classify(
            MapNetworkPathSnapshot(
                pathSatisfied: true,
                usesWifi: true,
                usesCellular: false,
                wifiIPv4: "10.0.0.5",
                nowUptimeSec: 55.0,
                recentObservation: box.get(),
                consecutiveOnlineFailures: rt.consecutiveFailures
            )
        )
        XCTAssertFalse(netState.isConfirmedInternetWifi)
        XCTAssertTrue(netState.isOfflineOrDegraded)
    }

    // MARK: - 12. 投屏实时链端到端：本地 MBTiles 断网零 Key 命中与切源清理

    func testF08_12_EndToEndOfflineMBTilesHitsWithoutKeyAndWithoutNetwork() throws {
        let gcjPt = NavigationGeoPoint(latitude: 39.9087, longitude: 116.3975)
        let cell = GeoCoordMath.quantizedTileCell(for: gcjPt, zoom: 16, gridStepPx: 128.0)
        let wgs = GeoCoordMath.gcj02ToWgs84(cell.center)
        let wPx = GeoCoordMath.latLngToWorldPx(wgs, zoom: 16)
        let coords = AmapHDTileFetcher.coveredTileCoordinates(centerWorldPx: wPx, zoom: 16, sizePx: 512)
        let png = makeSolidPNGData(r: 50, g: 120, b: 220)
        let tiles = coords.map { (16, $0.tx, (1 << 16) - 1 - $0.ty, png) }

        let packURL = try createMBTilesFile(
            named: "e2e_offline.mbtiles",
            metadata: ["name": "E2EOffline", "format": "png", "scheme": "tms", "minzoom": "16", "maxzoom": "16"],
            tiles: tiles
        )
        let store = LocalMBTilesStore(directory: tempRoot.appendingPathComponent("store_e2e", isDirectory: true))
        let pack = try store.importPack(from: packURL).get()
        let fileURL = store.managedFileURL(for: pack)
        let warmupEngine = OfflineRouteCorridorWarmupEngine()

        let mockClient = AmapWebServiceClient { _ in
            XCTFail("Online client must never be invoked in localMBTiles mode")
            throw AmapNavigationError.networkUnavailable(diagnosticCode: "forbidden")
        }
        let processor = DarkMapTileProcessor(client: mockClient)
        processor.allowKeylessCustomTile = true
        processor.disallowOnlineStaticFallback = true
        let hitSem = DispatchSemaphore(value: 0)
        final class FirstOutcomeBox: @unchecked Sendable {
            private let lock = NSLock()
            var signaled = false
            func trySignal() -> Bool {
                lock.withLock {
                    if signaled { return false }
                    signaled = true
                    return true
                }
            }
        }
        let firstBox = FirstOutcomeBox()
        processor.onFetchOutcome = { ok, _, _, isOffline, _, performedNet in
            XCTAssertTrue(isOffline)
            XCTAssertFalse(performedNet)
            if firstBox.trySignal() {
                XCTAssertTrue(ok)
                hitSem.signal()
            }
        }
        processor.setProviderConfiguration(
            DarkMapTileProcessor.TileProviderConfiguration(
                richCustomTileFetcher: { c, sz, style in
                    switch warmupEngine.resolveRealtimeTile(
                        pack: pack,
                        packFileURL: fileURL,
                        cell: c,
                        sizePx: sz,
                        styleMode: style
                    ) {
                    case .hit(let img, _, _, let partial):
                        return .hit(image: img, partialMissingSubTiles: partial)
                    case .missing(let reason):
                        return .missing(reason: reason)
                    }
                },
                allowKeylessCustomTile: true,
                disallowOnlineStaticFallback: true,
                isOfflineSource: true
            )
        )

        // 无高德 API Key 也可解析本地离线底图
        XCTAssertTrue(processor.canResolveTiles(apiKey: ""))
        _ = processor.resolveTile(for: gcjPt, apiKey: "", enabled: true, uptime: 100.0, styleMode: .darkCockpit)
        XCTAssertEqual(hitSem.wait(timeout: .now() + 2.0), .success)

        // 第二次立即同步命中内存缓存
        let cached = processor.resolveTile(for: gcjPt, apiKey: "", enabled: true, uptime: 101.0, styleMode: .darkCockpit)
        XCTAssertNotNil(cached)
        XCTAssertEqual(processor.runtimeStatus.memoryCachedTileCount, 1)
        XCTAssertEqual(processor.runtimeStatus.offlineMissingCount, 0)

        // 清理缓存后内存格数归零
        processor.clearCache()
        XCTAssertEqual(processor.runtimeStatus.memoryCachedTileCount, 0)
    }

    // MARK: - 13. P1-① 双向切源与在途任务隔离（绝不回退联网或污染新源状态）

    func testF08_13_BidirectionalProviderSwitchIsolatesInFlightTasksAndZeroStaticFallback() throws {
        final class AtomicCounter: @unchecked Sendable {
            private let lock = NSLock()
            private var value = 0
            func inc() { lock.withLock { value += 1 } }
            func get() -> Int { lock.withLock { value } }
        }
        let onlineStaticHits = AtomicCounter()
        let mockClient = AmapWebServiceClient { _ in
            onlineStaticHits.inc()
            throw AmapNavigationError.networkUnavailable(diagnosticCode: "forbidden_stale_network")
        }

        let processor = DarkMapTileProcessor(client: mockClient)
        let enteredOfflineFetch = DispatchSemaphore(value: 0)
        let releaseOfflineFetch = DispatchSemaphore(value: 0)

        // 1. 先切到离线源并触发一个挂起中的离线缺图任务
        processor.setProviderConfiguration(
            DarkMapTileProcessor.TileProviderConfiguration(
                richCustomTileFetcher: { _, _, _ in
                    enteredOfflineFetch.signal()
                    _ = releaseOfflineFetch.wait(timeout: .now() + 2.0)
                    return .missing(reason: "stale_offline_missing")
                },
                allowKeylessCustomTile: true,
                disallowOnlineStaticFallback: true,
                isOfflineSource: true
            )
        )
        let pt = NavigationGeoPoint(latitude: 39.9087, longitude: 116.3975)
        _ = processor.resolveTile(for: pt, apiKey: "0123456789abcdef0123456789abcdef", enabled: true, uptime: 10.0)
        XCTAssertEqual(enteredOfflineFetch.wait(timeout: .now() + 2.0), .success)

        // 2. 在途期间立刻切到在线源（setProviderConfiguration 原子换代）
        processor.setProviderConfiguration(
            DarkMapTileProcessor.TileProviderConfiguration(
                customTileFetcher: nil,
                richCustomTileFetcher: nil,
                allowKeylessCustomTile: false,
                disallowOnlineStaticFallback: false,
                isOfflineSource: false
            )
        )
        // 放行旧离线任务：因旧任务绑定不可变离线配置且 generation 已过期，绝不触发在线回退、绝不污染新源状态
        releaseOfflineFetch.signal()
        Thread.sleep(forTimeInterval: 0.12)

        XCTAssertEqual(onlineStaticHits.get(), 0, "Stale offline task must never fall back to online static map after switch")
        XCTAssertEqual(processor.runtimeStatus.offlineMissingCount, 0)
        XCTAssertEqual(processor.runtimeStatus.consecutiveFailures, 0)

        // 3. 反向切源：在线源在途挂起 -> 立刻切到离线源 -> 放行旧在线任务，验证零静态图回退且不污染离线状态
        let enteredOnlineCustom = DispatchSemaphore(value: 0)
        let releaseOnlineCustom = DispatchSemaphore(value: 0)
        processor.setProviderConfiguration(
            DarkMapTileProcessor.TileProviderConfiguration(
                customTileFetcher: { _, _, _ in
                    enteredOnlineCustom.signal()
                    _ = releaseOnlineCustom.wait(timeout: .now() + 2.0)
                    return nil // 正常在线源会回退 static map，但切换后必须被代次守卫拦截！
                },
                allowKeylessCustomTile: true,
                disallowOnlineStaticFallback: false,
                isOfflineSource: false
            )
        )
        _ = processor.resolveTile(for: pt, apiKey: "0123456789abcdef0123456789abcdef", enabled: true, uptime: 20.0)
        XCTAssertEqual(enteredOnlineCustom.wait(timeout: .now() + 2.0), .success)

        processor.setProviderConfiguration(
            DarkMapTileProcessor.TileProviderConfiguration(
                richCustomTileFetcher: { _, _, _ in .missing(reason: "new_offline") },
                allowKeylessCustomTile: true,
                disallowOnlineStaticFallback: true,
                isOfflineSource: true
            )
        )
        releaseOnlineCustom.signal()
        Thread.sleep(forTimeInterval: 0.12)

        XCTAssertEqual(onlineStaticHits.get(), 0, "Stale online custom task must not fall back to static map after switching to offline")
        XCTAssertEqual(processor.runtimeStatus.consecutiveFailures, 0)
    }

    // MARK: - 14. P1-② 强退孤儿计费、删除失败重试、非法路径拦截与索引读错保护

    func testF08_14_OrphanAccountingDeleteFailureRetryPathTraversalAndReadErrorProtection() throws {
        final class ControlledDeleteFS: TripFileSystem, @unchecked Sendable {
            private let base = DefaultTripFileSystem()
            private let lock = NSLock()
            var failRemoveFileNames: Set<String> = []
            var failReadURLs: Set<String> = []
            func createDirectory(at url: URL, fileProtection: Bool) throws { try base.createDirectory(at: url, fileProtection: fileProtection) }
            func writeAtomic(_ data: Data, to url: URL, fileProtection: Bool) throws { try base.writeAtomic(data, to: url, fileProtection: fileProtection) }
            func appendAndSync(_ data: Data, to url: URL, fileProtection: Bool) throws { try base.appendAndSync(data, to: url, fileProtection: fileProtection) }
            func truncateFile(at url: URL, toLength length: UInt64) throws { try base.truncateFile(at: url, toLength: length) }
            func readData(from url: URL) throws -> Data {
                if lock.withLock({ failReadURLs.contains(url.lastPathComponent) }) {
                    throw NSError(domain: NSPOSIXErrorDomain, code: Int(EIO), userInfo: nil)
                }
                return try base.readData(from: url)
            }
            func contentsOfDirectory(at url: URL) throws -> [URL] { try base.contentsOfDirectory(at: url) }
            func fileExists(at url: URL) -> Bool { base.fileExists(at: url) }
            func removeItem(at url: URL) throws {
                if lock.withLock({ failRemoveFileNames.contains(url.lastPathComponent) }) {
                    throw NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES), userInfo: nil)
                }
                try base.removeItem(at: url)
            }
            func moveItem(from src: URL, to dst: URL) throws { try base.moveItem(from: src, to: dst) }
        }

        let dir = tempRoot.appendingPathComponent("store_orphan", isDirectory: true)
        let fs = ControlledDeleteFS()
        let store1 = LocalMBTilesStore(directory: dir, fileSystem: fs)
        let srcURL = try createMBTilesFile(
            named: "orphan_test.mbtiles",
            metadata: ["name": "OrphanPack", "format": "png"],
            tiles: [(16, 10, 10, makeSolidPNGData(r: 30, g: 60, b: 90))]
        )
        let pack = try store1.importPack(from: srcURL).get()
        let packBytes = pack.fileSizeBytes
        XCTAssertGreaterThan(packBytes, 0)

        // 1. 删除时磁盘文件删除失败 -> 保留在 pendingCleanupFiles 且仍计入 totalUsedBytes
        fs.failRemoveFileNames = [pack.managedFileName]
        if case .failure(.ioFailed) = store1.deletePack(id: pack.id) {
            // ok
        } else {
            XCTFail("Expected ioFailed when managed file deletion fails")
        }
        XCTAssertTrue(store1.pendingCleanupFiles().contains(pack.managedFileName))
        XCTAssertGreaterThanOrEqual(store1.totalUsedBytes(), packBytes)
        XCTAssertGreaterThanOrEqual(store1.reclaimablePendingCleanupBytes(), packBytes)

        // 2. 强退重启后另有一个未登记受管孤儿文件：解除删除故障后，重启自动清理并归零
        let orphanFile = dir.appendingPathComponent("MBTiles/mbt_0123456789abcdef.mbtiles")
        try Data(repeating: 0xAB, count: 4096).write(to: orphanFile)
        fs.failRemoveFileNames = []
        let store2 = LocalMBTilesStore(directory: dir, fileSystem: fs)
        XCTAssertTrue(store2.pendingCleanupFiles().isEmpty)
        XCTAssertEqual(store2.totalUsedBytes(), 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: orphanFile.path))

        // 3. 索引读取遇 EIO：进入 .readFailed 保护状态，绝不当空库、绝不误删正式包
        let store3 = LocalMBTilesStore(directory: dir, fileSystem: fs)
        let keptPack = try store3.importPack(from: srcURL).get()
        let keptManagedURL = store3.managedFileURL(for: keptPack)
        fs.failReadURLs = ["mbtiles_registry.json"]
        let storeReadFail = LocalMBTilesStore(directory: dir, fileSystem: fs)
        if case .readFailed = storeReadFail.storageState {
            // ok
        } else {
            XCTFail("Expected .readFailed when registry throws EIO")
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: keptManagedURL.path), "Must not delete formal pack when registry fails to read")

        // 4. 非法越界文件名（../escape.mbtiles）注入清单 -> 判定 .corrupted 且绝不删除外部文件
        let escapeDir = tempRoot.appendingPathComponent("store_escape", isDirectory: true)
        try FileManager.default.createDirectory(at: escapeDir.appendingPathComponent("MBTiles", isDirectory: true), withIntermediateDirectories: true)
        let outsideFile = escapeDir.appendingPathComponent("outside.mbtiles")
        try Data("precious".utf8).write(to: outsideFile)
        let badRegistry = """
        {
          "schemaVersion": 2,
          "pendingDeletionFileNames": ["../outside.mbtiles"],
          "packs": []
        }
        """
        try Data(badRegistry.utf8).write(to: escapeDir.appendingPathComponent("mbtiles_registry.json"))
        let escapeStore = LocalMBTilesStore(directory: escapeDir)
        if case .corrupted = escapeStore.storageState {
            // ok
        } else {
            XCTFail("Expected .corrupted for path traversal filename")
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: outsideFile.path), "Outside file must never be deleted")
    }

    // MARK: - 15. P1-③ 缺 tile_column/tile_row 列拒收 + 超大尺寸瓦片安全限制

    func testF08_15_InspectRejectsMissingColumnsAndOversizedTileDimensions() throws {
        // A. 缺 tile_column / tile_row 列
        let badSchemaURL = tempRoot.appendingPathComponent("missing_cols.mbtiles")
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(badSchemaURL.path, &db), SQLITE_OK)
        let sql = "CREATE TABLE tiles (zoom_level INTEGER, tile_data BLOB);"
        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)
        var stmt: OpaquePointer?
        let png = makeSolidPNGData(r: 10, g: 20, b: 30)
        XCTAssertEqual(sqlite3_prepare_v2(db, "INSERT INTO tiles (zoom_level, tile_data) VALUES (16, ?1);", -1, &stmt, nil), SQLITE_OK)
        _ = png.withUnsafeBytes { sqlite3_bind_blob(stmt, 1, $0.baseAddress, Int32(png.count), nil) }
        XCTAssertEqual(sqlite3_step(stmt), SQLITE_DONE)
        sqlite3_finalize(stmt)
        sqlite3_close(db)

        if case .failure(.missingRequiredTables) = LocalMBTilesReader.inspect(at: badSchemaURL) {
            // ok
        } else {
            XCTFail("Expected missingRequiredTables when tile_column/tile_row are absent")
        }

        // B. 超过 2048px 安全上限的巨型瓦片拒收
        let hugePNG = makeSolidPNGData(width: 2100, height: 2100, r: 100, g: 100, b: 100)
        let hugeURL = try createMBTilesFile(
            named: "huge_tile.mbtiles",
            metadata: ["name": "HugeTile", "format": "png"],
            tiles: [(16, 100, 100, hugePNG)]
        )
        if case .failure(.tileExceedsSafetyLimit) = LocalMBTilesReader.inspect(at: hugeURL) {
            // ok
        } else {
            XCTFail("Expected tileExceedsSafetyLimit for 2100x2100 tile")
        }
    }

    // MARK: - 16. P1-④ 有界滚动窗口不挤掉出发段 + 骑行推进滚动 + 部分缺图与邻格预取隔离

    func testF08_16_BoundedLookaheadPreservesStartPartialCoverageAndPrefetchIsolation() throws {
        // 1. 验证 48 MiB 全屏 1024px（每格 4 MiB）预算下窗口上限自动 <= 11 格，绝不挤掉出发段
        let fullScreenLimit = OfflineRouteCorridorWarmupEngine.effectiveWindowCellLimit(
            config: .init(maxCachedEntries: 96, maxCachedBytes: 48 * 1024 * 1024, maxLookaheadCellsPerWindow: 48),
            fullScreenCoverage: true
        )
        XCTAssertLessThanOrEqual(fullScreenLimit, 11)
        XCTAssertGreaterThanOrEqual(fullScreenLimit, 4)

        // 2. 构造一条长 4km 的直线路线，在全屏 1024px + 20 MiB（仅容 5 格）预算下预热
        let origin = NavigationGeoPoint(latitude: 39.9000, longitude: 116.3970)
        let mid = NavigationGeoPoint(latitude: 39.9180, longitude: 116.3970)
        let end = NavigationGeoPoint(latitude: 39.9360, longitude: 116.3970)
        let longRoute = NavigationRoute(
            travelMode: .electrobike,
            origin: origin,
            destination: end,
            destinationName: "长路线",
            totalDistanceMeters: 4000,
            totalDurationSeconds: 700,
            steps: [
                NavigationRouteStep(
                    instruction: "一路向北",
                    roadName: "中轴路",
                    orientation: "北",
                    distanceMeters: 4000,
                    durationSeconds: 700,
                    maneuver: .straight,
                    rawAction: "直行",
                    polyline: [origin, mid, end]
                )
            ]
        )

        let cellsStart = OfflineRouteCorridorWarmupEngine.computeCorridorCells(
            route: longRoute,
            currentPositionGcj02: origin,
            fullScreenCoverage: true,
            bufferSteps: 0,
            maxCells: 10
        )
        let cellsMid = OfflineRouteCorridorWarmupEngine.computeCorridorCells(
            route: longRoute,
            currentPositionGcj02: mid,
            fullScreenCoverage: true,
            bufferSteps: 0,
            maxCells: 10
        )
        // 独立量化 origin / mid / 稀疏段中点，验证确实按路段投影推进而非退回起点
        let originQuantized = GeoCoordMath.quantizedTileCell(for: origin, zoom: 16, gridStepPx: DarkMapTileProcessor.fullScreenGridStepPx)
        let midQuantized = GeoCoordMath.quantizedTileCell(for: mid, zoom: 16, gridStepPx: DarkMapTileProcessor.fullScreenGridStepPx)
        XCTAssertNotEqual(originQuantized.cacheKey, midQuantized.cacheKey)
        XCTAssertEqual(cellsStart.first?.cacheKey, originQuantized.cacheKey)
        XCTAssertEqual(cellsMid.first?.cacheKey, midQuantized.cacheKey)
        XCTAssertFalse(cellsMid.contains(where: { $0.cacheKey == originQuantized.cacheKey }), "Midpoint lookahead must not backtrack to origin")

        let quarterPt = NavigationGeoPoint(latitude: 39.9090, longitude: 116.3970)
        let quarterQuantized = GeoCoordMath.quantizedTileCell(for: quarterPt, zoom: 16, gridStepPx: DarkMapTileProcessor.fullScreenGridStepPx)
        let cellsQuarter = OfflineRouteCorridorWarmupEngine.computeCorridorCells(
            route: longRoute,
            currentPositionGcj02: quarterPt,
            fullScreenCoverage: true,
            bufferSteps: 0,
            maxCells: 10
        )
        XCTAssertEqual(cellsQuarter.first?.cacheKey, quarterQuantized.cacheKey)
        XCTAssertFalse(cellsQuarter.contains(where: { $0.cacheKey == originQuantized.cacheKey }), "Sparse segment midpoint must not backtrack to origin")
        let tilePNG = makeSolidPNGData(r: 120, g: 160, b: 200)
        var tileSet: [String: (Int, Int, Int)] = [:]
        for c in (cellsStart + cellsMid) {
            let wgs = GeoCoordMath.gcj02ToWgs84(c.center)
            let wPx = GeoCoordMath.latLngToWorldPx(wgs, zoom: 16)
            for (tx, ty) in AmapHDTileFetcher.coveredTileCoordinates(centerWorldPx: wPx, zoom: 16, sizePx: 1024) {
                let row = (1 << 16) - 1 - ty
                tileSet["\(tx)_\(row)"] = (tx, row, 16)
            }
        }
        let packURL = try createMBTilesFile(
            named: "rolling.mbtiles",
            metadata: ["name": "RollingPack", "format": "png", "scheme": "tms", "minzoom": "16", "maxzoom": "16"],
            tiles: tileSet.values.map { ($0.2, $0.0, $0.1, tilePNG) }
        )
        let store = LocalMBTilesStore(directory: tempRoot.appendingPathComponent("store_rolling", isDirectory: true))
        let pack = try store.importPack(from: packURL).get()
        let managedURL = store.managedFileURL(for: pack)

        let engine = OfflineRouteCorridorWarmupEngine(
            config: .init(maxCachedEntries: 16, maxCachedBytes: 20 * 1024 * 1024, ttlSeconds: 600.0, maxLookaheadCellsPerWindow: 48, corridorBufferSteps: 0, lookaheadAdvanceTriggerMeters: 300.0)
        )
        func waitTask(_ t: Task<Void, Never>?) {
            guard let t else { return }
            let sem = DispatchSemaphore(value: 0)
            Task.detached { await t.value; sem.signal() }
            XCTAssertEqual(sem.wait(timeout: .now() + 5.0), .success)
        }

        waitTask(engine.startWarmup(route: longRoute, currentPositionGcj02: origin, pack: pack, packFileURL: managedURL, styleMode: .darkCockpit, fullScreenCoverage: true, isReroute: false))
        // 出发第一格必须仍在缓存中，绝不能被顺序预热自己挤出！
        XCTAssertTrue(engine.isCellCached(pack: pack, cell: cellsStart[0], sizePx: 1024, styleMode: .darkCockpit))

        // 骑行推进至中段 mid -> 自动滚动预热前方窗口
        let rolledTask = engine.advanceLookaheadIfNeeded(currentPositionGcj02: mid)
        XCTAssertNotNil(rolledTask)
        waitTask(rolledTask)
        XCTAssertTrue(engine.isCellCached(pack: pack, cell: cellsMid[0], sizePx: 1024, styleMode: .darkCockpit))

        // 3. 部分缺图真实标记 + 邻格预取成功绝不清除实时部分缺图提示
        let proc = DarkMapTileProcessor()
        let sem1 = DispatchSemaphore(value: 0)
        let sem2 = DispatchSemaphore(value: 0)
        final class CallCounter: @unchecked Sendable {
            private let lock = NSLock()
            var n = 0
            func next() -> Int { lock.withLock { n += 1; return n } }
        }
        let cc = CallCounter()
        let dummyImg = CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithData(tilePNG as CFData, nil)!, 0, nil)!
        proc.setProviderConfiguration(
            DarkMapTileProcessor.TileProviderConfiguration(
                richCustomTileFetcher: { _, _, _ in
                    let idx = cc.next()
                    if idx == 1 {
                        // 第 1 次（实时当前格）：中心命中但边缘缺 2 块瓦片
                        return .hit(image: dummyImg, partialMissingSubTiles: 2)
                    } else {
                        // 第 2 次（邻格预取）：完整命中
                        return .hit(image: dummyImg, partialMissingSubTiles: 0)
                    }
                },
                allowKeylessCustomTile: true,
                disallowOnlineStaticFallback: true,
                isOfflineSource: true
            )
        )
        proc.onFetchOutcome = { _, _, _, _, _, _ in
            if cc.next() <= 4 {
                sem1.signal()
                sem2.signal()
            }
        }
        // 触发第 1 次实时加载
        let edgePoint = NavigationGeoPoint(latitude: 39.9087, longitude: 116.3975)
        _ = proc.resolveTile(for: edgePoint, apiKey: "", enabled: true, uptime: 10.0)
        XCTAssertEqual(sem1.wait(timeout: .now() + 2.0), .success)
        XCTAssertEqual(proc.runtimeStatus.lastPartialCoverageMissingSubTiles, 2)
        XCTAssertNotNil(proc.runtimeStatus.lastOfflineMissingReason)

        // 触发命中缓存 + 邻格预取（让 rider 偏离中心 > 32px 触发 adjacentPrefetchCell）
        let shiftedWorld = GeoCoordMath.MercatorPixel(
            x: GeoCoordMath.quantizedTileCell(for: edgePoint, zoom: 16, gridStepPx: 128.0).centerWorldPx.x + 45.0,
            y: GeoCoordMath.quantizedTileCell(for: edgePoint, zoom: 16, gridStepPx: 128.0).centerWorldPx.y
        )
        let shiftedGeo = GeoCoordMath.worldPxToLatLng(shiftedWorld, zoom: 16)
        _ = proc.resolveTile(for: shiftedGeo, apiKey: "", enabled: true, uptime: 11.0)
        Thread.sleep(forTimeInterval: 0.12)
        // 邻格预取成功后，当前实时格的部分缺图提示不得被清除！
        XCTAssertEqual(proc.runtimeStatus.lastPartialCoverageMissingSubTiles, 2)
        XCTAssertNotNil(proc.runtimeStatus.lastOfflineMissingReason)
    }

    // MARK: - 17. P2-⑤ 网络路径换代隔离：蜂窝成功不污染无网 Wi-Fi、缓存命中不伪证、过期与 BLE/投屏更新

    func testF08_17_NetworkTrackerEpochIsolationCacheHitNonProofExpiryAndDashboardLink() {
        let tracker = MapNetworkReachabilityTracker()

        // 1. 先在蜂窝网络下获得真实请求成功
        _ = tracker.updatePath(
            pathSatisfied: true,
            usesWifi: false,
            usesCellular: true,
            isExpensive: true,
            isConstrained: false,
            wifiIPv4: nil,
            configuredDashboardTargetIP: "192.168.1.1",
            isDashboardStreamActive: false,
            isVehicleBLEConnected: false,
            nowUptimeSec: 100.0
        )
        let cellularEpoch = tracker.currentPathEpoch
        let stCell = tracker.recordNetworkRequestOutcome(
            succeeded: true,
            uptimeSec: 101.0,
            errorCategory: nil,
            requestPathEpoch: cellularEpoch,
            performedRealNetworkRequest: true
        )
        XCTAssertEqual(stCell, .cellularOnly)

        // 2. 切换到无互联网的普通 Wi-Fi -> 路径换代必须清空蜂窝成功记录，绝不能判为 .wifiInternetConfirmed！
        let stNewWifi = tracker.updatePath(
            pathSatisfied: true,
            usesWifi: true,
            usesCellular: false,
            isExpensive: false,
            isConstrained: false,
            wifiIPv4: "192.168.1.50",
            configuredDashboardTargetIP: "192.168.1.1",
            isDashboardStreamActive: false,
            isVehicleBLEConnected: false,
            nowUptimeSec: 105.0
        )
        XCTAssertEqual(stNewWifi, .wifiPendingVerification)
        XCTAssertFalse(stNewWifi.isConfirmedInternetWifi)

        // 3. 旧蜂窝路径上的延迟回执到达 -> 因 epoch 不匹配被忽略
        let stStaleIgnored = tracker.recordNetworkRequestOutcome(
            succeeded: true,
            uptimeSec: 106.0,
            errorCategory: nil,
            requestPathEpoch: cellularEpoch,
            performedRealNetworkRequest: true
        )
        XCTAssertEqual(stStaleIgnored, .wifiPendingVerification)

        // 4. 缓存命中（performedRealNetworkRequest == false）也不得证明互联网可用
        let wifiEpoch = tracker.currentPathEpoch
        let stCacheHit = tracker.recordNetworkRequestOutcome(
            succeeded: true,
            uptimeSec: 107.0,
            errorCategory: nil,
            requestPathEpoch: wifiEpoch,
            performedRealNetworkRequest: false
        )
        XCTAssertEqual(stCacheHit, .wifiPendingVerification)

        // 5. 当前 Wi-Fi 路径真实请求成功 -> 确认可用；超过 180s 后自动过期回落为待验证
        let stConfirmed = tracker.recordNetworkRequestOutcome(
            succeeded: true,
            uptimeSec: 110.0,
            errorCategory: nil,
            requestPathEpoch: wifiEpoch,
            performedRealNetworkRequest: true
        )
        XCTAssertEqual(stConfirmed, .wifiInternetConfirmed)
        XCTAssertEqual(tracker.currentState(at: 310.0), .wifiPendingVerification)

        // 6. 同 192.168.1.x 下车辆 BLE 连上 -> 立即识别为仪表热点（非可联网 Wi-Fi）
        let stDashBLE = tracker.updateDashboardLinkState(
            isDashboardStreamActive: false,
            isVehicleBLEConnected: true,
            nowUptimeSec: 315.0
        )
        XCTAssertTrue(stDashBLE.isDashboardHotspot)
        XCTAssertFalse(stDashBLE.isConfirmedInternetWifi)
    }

    // MARK: - 18. P1 反例：索引写失败 + 清理删除也失败，限时返回绝不死锁且可重试清理

    func testF08_18_RegistryWriteAndCleanupDoubleFailureNeverDeadlocksAndIsRetryable() throws {
        final class DoubleFaultFS: TripFileSystem, @unchecked Sendable {
            private let base = DefaultTripFileSystem()
            private let lock = NSLock()
            var failRegistryWrite = true
            var failManagedRemove = true
            func createDirectory(at url: URL, fileProtection: Bool) throws { try base.createDirectory(at: url, fileProtection: fileProtection) }
            func writeAtomic(_ data: Data, to url: URL, fileProtection: Bool) throws {
                if lock.withLock({ failRegistryWrite }), url.lastPathComponent == "mbtiles_registry.json" {
                    throw NSError(domain: NSPOSIXErrorDomain, code: Int(EIO), userInfo: nil)
                }
                try base.writeAtomic(data, to: url, fileProtection: fileProtection)
            }
            func appendAndSync(_ data: Data, to url: URL, fileProtection: Bool) throws { try base.appendAndSync(data, to: url, fileProtection: fileProtection) }
            func truncateFile(at url: URL, toLength length: UInt64) throws { try base.truncateFile(at: url, toLength: length) }
            func readData(from url: URL) throws -> Data { try base.readData(from: url) }
            func contentsOfDirectory(at url: URL) throws -> [URL] { try base.contentsOfDirectory(at: url) }
            func fileExists(at url: URL) -> Bool { base.fileExists(at: url) }
            func removeItem(at url: URL) throws {
                if lock.withLock({ failManagedRemove }), url.pathExtension == "mbtiles" {
                    throw NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES), userInfo: nil)
                }
                try base.removeItem(at: url)
            }
            func moveItem(from src: URL, to dst: URL) throws { try base.moveItem(from: src, to: dst) }
        }

        let fs = DoubleFaultFS()
        let dir = tempRoot.appendingPathComponent("store_double_fault", isDirectory: true)
        let store = LocalMBTilesStore(directory: dir, fileSystem: fs)
        let srcURL = try createMBTilesFile(
            named: "double_fault.mbtiles",
            metadata: ["name": "DoubleFault", "format": "png"],
            tiles: [(16, 10, 10, makeSolidPNGData(r: 40, g: 80, b: 120))]
        )

        let finishedSem = DispatchSemaphore(value: 0)
        final class ResBox: @unchecked Sendable {
            private let lock = NSLock()
            var res: Result<LocalMBTilesPack, LocalMBTilesError>?
            func set(_ v: Result<LocalMBTilesPack, LocalMBTilesError>) { lock.withLock { res = v } }
            func get() -> Result<LocalMBTilesPack, LocalMBTilesError>? { lock.withLock { res } }
        }
        let box = ResBox()
        DispatchQueue.global(qos: .userInitiated).async {
            box.set(store.importPack(from: srcURL))
            finishedSem.signal()
        }

        // 必须在 2 秒内返回，绝不因 NSLock 不可重入而永久卡死！
        XCTAssertEqual(finishedSem.wait(timeout: .now() + 2.0), .success, "Double failure must not deadlock NSLock")
        guard case .failure(.ioFailed) = box.get() else {
            XCTFail("Expected .failure(.ioFailed), got \(String(describing: box.get()))")
            return
        }
        XCTAssertFalse(store.pendingCleanupFiles().isEmpty)
        XCTAssertGreaterThan(store.totalUsedBytes(), 0)

        // 解除故障后重试清理，残留文件彻底释放归零
        fs.failManagedRemove = false
        fs.failRegistryWrite = false
        let cleaned = try store.retryPendingCleanups().get()
        XCTAssertGreaterThanOrEqual(cleaned, 1)
        XCTAssertTrue(store.pendingCleanupFiles().isEmpty)
        XCTAssertEqual(store.totalUsedBytes(), 0)
    }

    // MARK: - 19. P1 反例：并发导入窗口保护（复制及注册窗口不被误删）+ fileExists 假阴性 EACCES 保护原包

    func testF08_19_ConcurrentCleanupProtectsInFlightImportAndFalseNegativeExistsProtectsFormalPack() throws {
        // A. 在 moveItem 完成、注册清单尚未完成窗口触发并发 retryPendingCleanups -> 绝不误删在途正式包
        final class HookedMoveFS: TripFileSystem, @unchecked Sendable {
            private let base = DefaultTripFileSystem()
            var onAfterMove: (() -> Void)?
            func createDirectory(at url: URL, fileProtection: Bool) throws { try base.createDirectory(at: url, fileProtection: fileProtection) }
            func writeAtomic(_ data: Data, to url: URL, fileProtection: Bool) throws { try base.writeAtomic(data, to: url, fileProtection: fileProtection) }
            func appendAndSync(_ data: Data, to url: URL, fileProtection: Bool) throws { try base.appendAndSync(data, to: url, fileProtection: fileProtection) }
            func truncateFile(at url: URL, toLength length: UInt64) throws { try base.truncateFile(at: url, toLength: length) }
            func readData(from url: URL) throws -> Data { try base.readData(from: url) }
            func contentsOfDirectory(at url: URL) throws -> [URL] { try base.contentsOfDirectory(at: url) }
            func fileExists(at url: URL) -> Bool { base.fileExists(at: url) }
            func removeItem(at url: URL) throws { try base.removeItem(at: url) }
            func moveItem(from src: URL, to dst: URL) throws {
                try base.moveItem(from: src, to: dst)
                onAfterMove?()
            }
        }

        let dirA = tempRoot.appendingPathComponent("store_inflight", isDirectory: true)
        let fsA = HookedMoveFS()
        let storeA = LocalMBTilesStore(directory: dirA, fileSystem: fsA)
        let srcURL = try createMBTilesFile(
            named: "inflight_pack.mbtiles",
            metadata: ["name": "InFlightPack", "format": "png"],
            tiles: [(16, 12, 12, makeSolidPNGData(r: 90, g: 180, b: 90))]
        )

        var cleanupRanDuringCopy = false
        var cleanupRanAfterMove = false
        fsA.onAfterMove = {
            _ = storeA.retryPendingCleanups()
            cleanupRanAfterMove = true
        }
        let importedPack = try storeA.importPack(
            from: srcURL,
            progress: { pct in
                if !cleanupRanDuringCopy && pct > 0.0 && pct < 0.9 {
                    _ = storeA.retryPendingCleanups()
                    cleanupRanDuringCopy = true
                }
            }
        ).get()
        XCTAssertTrue(cleanupRanDuringCopy)
        XCTAssertTrue(cleanupRanAfterMove)
        XCTAssertTrue(storeA.isPackFileAvailable(importedPack), "In-flight managed pack must not be deleted by concurrent cleanup")

        // B. fileExists 返回假阴性 false 且 readData 抛出 EACCES -> 绝不当空库、绝不误删既有正式包
        final class FalseNegativeExistsFS: TripFileSystem, @unchecked Sendable {
            private let base = DefaultTripFileSystem()
            func createDirectory(at url: URL, fileProtection: Bool) throws { try base.createDirectory(at: url, fileProtection: fileProtection) }
            func writeAtomic(_ data: Data, to url: URL, fileProtection: Bool) throws { try base.writeAtomic(data, to: url, fileProtection: fileProtection) }
            func appendAndSync(_ data: Data, to url: URL, fileProtection: Bool) throws { try base.appendAndSync(data, to: url, fileProtection: fileProtection) }
            func truncateFile(at url: URL, toLength length: UInt64) throws { try base.truncateFile(at: url, toLength: length) }
            func readData(from url: URL) throws -> Data {
                if url.lastPathComponent == "mbtiles_registry.json" {
                    throw NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES), userInfo: nil)
                }
                return try base.readData(from: url)
            }
            func contentsOfDirectory(at url: URL) throws -> [URL] { try base.contentsOfDirectory(at: url) }
            func fileExists(at url: URL) -> Bool {
                if url.lastPathComponent == "mbtiles_registry.json" {
                    return false // 模拟权限受限导致的 fileExists 假阴性
                }
                return base.fileExists(at: url)
            }
            func removeItem(at url: URL) throws { try base.removeItem(at: url) }
            func moveItem(from src: URL, to dst: URL) throws { try base.moveItem(from: src, to: dst) }
        }

        let managedURL = storeA.managedFileURL(for: importedPack)
        XCTAssertTrue(FileManager.default.fileExists(atPath: managedURL.path))
        let storeProtected = LocalMBTilesStore(directory: dirA, fileSystem: FalseNegativeExistsFS())
        if case .readFailed = storeProtected.storageState {
            // ok
        } else {
            XCTFail("Expected .readFailed when fileExists is false-negative and readData throws EACCES")
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: managedURL.path), "Formal pack must remain intact when registry read fails")
    }

    // MARK: - 20. P2 反例：真实 AmapHDTileFetcher / Apple 取消守卫 -> DarkMapTileProcessor -> Tracker 端到端验证

    func testF08_20_RealAmapHDInternalCacheHitAndAppleSnapshotDoNotFalselyVerifyWifi() throws {
        let tracker = MapNetworkReachabilityTracker()
        let dummyImg = CGImageSourceCreateImageAtIndex(
            CGImageSourceCreateWithData(makeSolidPNGData(r: 60, g: 120, b: 180) as CFData, nil)!,
            0,
            nil
        )!

        final class LoaderCounter: @unchecked Sendable {
            private let lock = NSLock()
            var count = 0
            func inc() { lock.withLock { count += 1 } }
            func get() -> Int { lock.withLock { count } }
        }
        let subTileCounter = LoaderCounter()
        let hdFetcher = AmapHDTileFetcher { _, _, _, _ in
            subTileCounter.inc()
            return dummyImg
        }

        let processor = DarkMapTileProcessor()
        processor.networkPathEpochProvider = { tracker.currentPathEpoch }
        let outcomeSem = DispatchSemaphore(value: 0)
        processor.onFetchOutcome = { ok, uptime, cat, isOffline, epoch, didNet in
            if !isOffline {
                _ = tracker.recordNetworkRequestOutcome(
                    succeeded: ok,
                    uptimeSec: uptime,
                    errorCategory: cat,
                    requestPathEpoch: epoch,
                    performedRealNetworkRequest: didNet
                )
            }
            outcomeSem.signal()
        }
        processor.setProviderConfiguration(
            DarkMapTileProcessor.TileProviderConfiguration(
                richCustomTileFetcher: { cell, sizePx, styleMode in
                    let (img, didNet) = await hdFetcher.fetchHDTileWithNetworkFact(cell: cell, sizePx: sizePx, styleMode: styleMode)
                    if let img {
                        return .hit(image: img, partialMissingSubTiles: 0, performedRealNetworkRequest: didNet)
                    }
                    return .missing(reason: nil, performedRealNetworkRequest: didNet)
                },
                allowKeylessCustomTile: true,
                disallowOnlineStaticFallback: false,
                isOfflineSource: false
            )
        )

        // 1. 在 Wi-Fi 路径 1 上首次加载 -> 真正触发子瓦片拉取 -> Wi-Fi 确认联网
        _ = tracker.updatePath(
            pathSatisfied: true,
            usesWifi: true,
            usesCellular: false,
            isExpensive: false,
            isConstrained: false,
            wifiIPv4: "10.0.0.10",
            configuredDashboardTargetIP: nil,
            isDashboardStreamActive: false,
            isVehicleBLEConnected: false,
            nowUptimeSec: 100.0
        )
        let pt = NavigationGeoPoint(latitude: 39.9087, longitude: 116.3975)
        _ = processor.resolveTile(for: pt, apiKey: "", enabled: true, uptime: 101.0)
        XCTAssertEqual(outcomeSem.wait(timeout: .now() + 2.0), .success)
        XCTAssertGreaterThan(subTileCounter.get(), 0)
        XCTAssertEqual(tracker.currentState(at: 102.0), .wifiInternetConfirmed)

        // 2. 切到新的无互联网 Wi-Fi 路径 2，清空 DarkMapTileProcessor 缓存但保留 AmapHDTileFetcher 内部子瓦片缓存
        _ = tracker.updatePath(
            pathSatisfied: true,
            usesWifi: true,
            usesCellular: false,
            isExpensive: false,
            isConstrained: false,
            wifiIPv4: "10.0.0.99",
            configuredDashboardTargetIP: nil,
            isDashboardStreamActive: false,
            isVehicleBLEConnected: false,
            nowUptimeSec: 110.0
        )
        XCTAssertEqual(tracker.currentState(at: 110.0), .wifiPendingVerification)
        processor.clearCache()
        let beforeSubCount = subTileCounter.get()

        // 再次请求同一点：AmapHDTileFetcher 内部子瓦片缓存命中（未发起网络），不得把新 Wi-Fi 误判为已验证！
        _ = processor.resolveTile(for: pt, apiKey: "", enabled: true, uptime: 111.0)
        XCTAssertEqual(outcomeSem.wait(timeout: .now() + 2.0), .success)
        XCTAssertEqual(subTileCounter.get(), beforeSubCount, "Expected AmapHD internal cache hit with zero new subtile loads")
        XCTAssertEqual(tracker.currentState(at: 112.0), .wifiPendingVerification, "AmapHD internal cache hit must not falsely verify new Wi-Fi")

        // 3. Apple 回退 HD 前取消检查：模拟 Apple 挂起期间切到离线源，唤醒后不得追加调用 HD 回退
        let enteredApple = DispatchSemaphore(value: 0)
        let releaseApple = DispatchSemaphore(value: 0)
        let fallbackCalled = LoaderCounter()
        processor.setProviderConfiguration(
            DarkMapTileProcessor.TileProviderConfiguration(
                richCustomTileFetcher: { _, _, _ in
                    enteredApple.signal()
                    _ = releaseApple.wait(timeout: .now() + 2.0)
                    guard !Task.isCancelled else {
                        return .missing(reason: nil, performedRealNetworkRequest: false)
                    }
                    fallbackCalled.inc()
                    return .missing(reason: nil, performedRealNetworkRequest: true)
                },
                allowKeylessCustomTile: true,
                disallowOnlineStaticFallback: false,
                isOfflineSource: false
            )
        )
        _ = processor.resolveTile(for: pt, apiKey: "", enabled: true, uptime: 120.0)
        XCTAssertEqual(enteredApple.wait(timeout: .now() + 2.0), .success)

        // 切换到离线源（原子取消在途任务）
        processor.setProviderConfiguration(
            DarkMapTileProcessor.TileProviderConfiguration(
                richCustomTileFetcher: { _, _, _ in .missing(reason: "offline", performedRealNetworkRequest: false) },
                allowKeylessCustomTile: true,
                disallowOnlineStaticFallback: true,
                isOfflineSource: true
            )
        )
        releaseApple.signal()
        Thread.sleep(forTimeInterval: 0.12)
        XCTAssertEqual(fallbackCalled.get(), 0, "Cancelled Apple tile task must not invoke HD fallback after switching to offline")
    }

    // MARK: - 21. 收尾 P1：快任务完成仍可再推进 + 渲染并发样本与取消/切包交叉绝不复活旧会话

    func testF08_21_FastCompletionAdvancesAgainAndConcurrentCancelOrSwitchNeverResurrectsOldSession() throws {
        let p0 = NavigationGeoPoint(latitude: 39.9000, longitude: 116.3970)
        let p1 = NavigationGeoPoint(latitude: 39.9100, longitude: 116.3970)
        let p2 = NavigationGeoPoint(latitude: 39.9200, longitude: 116.3970)
        let route = NavigationRoute(
            travelMode: .electrobike,
            origin: p0,
            destination: p2,
            destinationName: "快任务与并发路线",
            totalDistanceMeters: 2200,
            totalDurationSeconds: 400,
            steps: [
                NavigationRouteStep(
                    instruction: "直行",
                    roadName: "中轴路",
                    orientation: "北",
                    distanceMeters: 2200,
                    durationSeconds: 400,
                    maneuver: .straight,
                    rawAction: "直行",
                    polyline: [p0, p1, p2]
                )
            ]
        )

        let png = makeSolidPNGData(r: 50, g: 150, b: 200)
        var tiles: [String: (Int, Int, Int)] = [:]
        for pt in [p0, p1, p2] {
            let c = GeoCoordMath.quantizedTileCell(for: pt, zoom: 16, gridStepPx: 128.0)
            let wgs = GeoCoordMath.gcj02ToWgs84(c.center)
            let wPx = GeoCoordMath.latLngToWorldPx(wgs, zoom: 16)
            for (tx, ty) in AmapHDTileFetcher.coveredTileCoordinates(centerWorldPx: wPx, zoom: 16, sizePx: 512) {
                let row = (1 << 16) - 1 - ty
                tiles["\(tx)_\(row)"] = (tx, row, 16)
            }
        }
        let packAURL = try createMBTilesFile(
            named: "fast_pack_a.mbtiles",
            metadata: ["name": "PackA", "format": "png", "scheme": "tms", "minzoom": "16", "maxzoom": "16"],
            tiles: tiles.values.map { ($0.2, $0.0, $0.1, png) }
        )
        let packBURL = try createMBTilesFile(
            named: "fast_pack_b.mbtiles",
            metadata: ["name": "PackB", "format": "png", "scheme": "tms", "minzoom": "16", "maxzoom": "16"],
            tiles: tiles.values.map { ($0.2, $0.0, $0.1, png) }
        )
        let store = LocalMBTilesStore(directory: tempRoot.appendingPathComponent("store_fast_race", isDirectory: true))
        let packA = try store.importPack(from: packAURL).get()
        let packB = try store.importPack(from: packBURL).get()
        let urlA = store.managedFileURL(for: packA)
        let urlB = store.managedFileURL(for: packB)

        // 1. 快任务连续完成 10 次并立刻推进，绝不被已完成的旧句柄永久挡住
        let engine = OfflineRouteCorridorWarmupEngine(
            config: .init(maxCachedEntries: 32, maxCachedBytes: 32 * 1024 * 1024, ttlSeconds: 600.0, maxLookaheadCellsPerWindow: 4, corridorBufferSteps: 0, lookaheadAdvanceTriggerMeters: 200.0)
        )
        func waitTask(_ t: Task<Void, Never>?) {
            guard let t else { return }
            let sem = DispatchSemaphore(value: 0)
            Task.detached { await t.value; sem.signal() }
            XCTAssertEqual(sem.wait(timeout: .now() + 5.0), .success)
        }

        waitTask(engine.startWarmup(route: route, currentPositionGcj02: p0, pack: packA, packFileURL: urlA, styleMode: .darkCockpit, fullScreenCoverage: false, isReroute: false))
        XCTAssertFalse(engine.isTaskRunningForTesting, "Fast-completing task must clear runningTaskGeneration")

        let adv1 = engine.advanceLookaheadIfNeeded(currentPositionGcj02: p1)
        XCTAssertNotNil(adv1, "Advance must succeed immediately after fast task completion")
        waitTask(adv1)
        XCTAssertFalse(engine.isTaskRunningForTesting)

        let adv2 = engine.advanceLookaheadIfNeeded(currentPositionGcj02: p2)
        XCTAssertNotNil(adv2, "Second advance must also succeed cleanly")
        waitTask(adv2)

        // 2. 确定性并发屏障：渲染线程高频投递推进样本，同时主控线程执行停止/取消与切包
        let coordinator = OfflineWarmupSessionCoordinator(engine: engine)
        coordinator.syncProviderAndPack(providerMode: .localMBTiles, selectedPack: packA, selectedPackFileURL: urlA, clearEngineCache: true)
        waitTask(coordinator.handleRouteStartOrReroute(route: route, currentPositionGcj02: p0, fullScreenCoverage: false, isLightAppearance: false, isReroute: false))

        let group = DispatchGroup()
        let startBarrier = DispatchSemaphore(value: 0)
        group.enter()
        DispatchQueue.global(qos: .userInteractive).async {
            _ = startBarrier.wait(timeout: .now() + 2.0)
            for i in 0..<40 {
                let lat = 39.9000 + Double(i) * 0.0005
                coordinator.submitRenderProgressSample(
                    currentPositionGcj02: NavigationGeoPoint(latitude: lat, longitude: 116.3970),
                    fullScreenCoverage: false,
                    isLightAppearance: false
                )
            }
            group.leave()
        }
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            _ = startBarrier.wait(timeout: .now() + 2.0)
            coordinator.handleNavigationStopped()
            group.leave()
        }
        startBarrier.signal()
        startBarrier.signal()
        XCTAssertEqual(group.wait(timeout: .now() + 5.0), .success)
        coordinator.flushPendingSamplesForTesting()
        Thread.sleep(forTimeInterval: 0.08)

        XCTAssertNotEqual(engine.status.phase, .warming, "Stopped navigation must never be resurrected by stale render samples")

        // 3. 并发切包交叉：切到 packB 后绝不复活 packA 会话
        waitTask(coordinator.handleRouteStartOrReroute(route: route, currentPositionGcj02: p0, fullScreenCoverage: false, isLightAppearance: false, isReroute: false))
        coordinator.submitRenderProgressSample(currentPositionGcj02: p1, fullScreenCoverage: false, isLightAppearance: false)
        coordinator.syncProviderAndPack(providerMode: .localMBTiles, selectedPack: packB, selectedPackFileURL: urlB, clearEngineCache: true)
        coordinator.flushPendingSamplesForTesting()
        Thread.sleep(forTimeInterval: 0.12)
        XCTAssertEqual(engine.status.packId, packB.id, "After switching to packB, warmup must belong to packB and never packA")
    }

    // MARK: - 22. 收尾 P1：手动取消后同导航偏航保持取消，下一次全新导航重置允许预热

    func testF08_22_UserCancelPersistsAcrossSameNavRerouteAndResetsOnNextNewNavigation() throws {
        let p0 = NavigationGeoPoint(latitude: 39.9080, longitude: 116.3970)
        let p1 = NavigationGeoPoint(latitude: 39.9100, longitude: 116.3970)
        let route1 = NavigationRoute(
            travelMode: .electrobike,
            origin: p0,
            destination: p1,
            destinationName: "导航A",
            totalDistanceMeters: 300,
            totalDurationSeconds: 60,
            steps: [NavigationRouteStep(instruction: "直行", roadName: "路1", orientation: "北", distanceMeters: 300, durationSeconds: 60, maneuver: .straight, rawAction: "直行", polyline: [p0, p1])]
        )
        let rerouted1 = NavigationRoute(
            travelMode: .electrobike,
            origin: p0,
            destination: p1,
            destinationName: "导航A偏航",
            totalDistanceMeters: 320,
            totalDurationSeconds: 65,
            steps: [NavigationRouteStep(instruction: "直行", roadName: "路2", orientation: "北", distanceMeters: 320, durationSeconds: 65, maneuver: .straight, rawAction: "直行", polyline: [p0, p1])]
        )

        let png = makeSolidPNGData(r: 70, g: 140, b: 210)
        let c0 = GeoCoordMath.quantizedTileCell(for: p0, zoom: 16, gridStepPx: 128.0)
        let wgs = GeoCoordMath.gcj02ToWgs84(c0.center)
        let wPx = GeoCoordMath.latLngToWorldPx(wgs, zoom: 16)
        let coords = AmapHDTileFetcher.coveredTileCoordinates(centerWorldPx: wPx, zoom: 16, sizePx: 512)
        let packURL = try createMBTilesFile(
            named: "cancel_reroute.mbtiles",
            metadata: ["name": "CancelPack", "format": "png", "scheme": "tms", "minzoom": "16", "maxzoom": "16"],
            tiles: coords.map { (16, $0.tx, (1 << 16) - 1 - $0.ty, png) }
        )
        let store = LocalMBTilesStore(directory: tempRoot.appendingPathComponent("store_cancel_reroute", isDirectory: true))
        let pack = try store.importPack(from: packURL).get()
        let url = store.managedFileURL(for: pack)

        let engine = OfflineRouteCorridorWarmupEngine()
        let coordinator = OfflineWarmupSessionCoordinator(engine: engine)
        coordinator.syncProviderAndPack(providerMode: .localMBTiles, selectedPack: pack, selectedPackFileURL: url, clearEngineCache: true)

        func waitTask(_ t: Task<Void, Never>?) {
            guard let t else { return }
            let sem = DispatchSemaphore(value: 0)
            Task.detached { await t.value; sem.signal() }
            XCTAssertEqual(sem.wait(timeout: .now() + 5.0), .success)
        }

        // 1. 新导航 A 启动并手动取消
        waitTask(coordinator.handleRouteStartOrReroute(route: route1, currentPositionGcj02: p0, fullScreenCoverage: false, isLightAppearance: false, isReroute: false))
        coordinator.handleUserCancelledWarmup()
        XCTAssertTrue(coordinator.isUserCancelledForCurrentNavigation)

        // 2. 同导航偏航重算（isReroute == true）-> 绝不重置手动取消、不复活预热
        let rerouteTask = coordinator.handleRouteStartOrReroute(route: rerouted1, currentPositionGcj02: p0, fullScreenCoverage: false, isLightAppearance: false, isReroute: true)
        XCTAssertNil(rerouteTask, "Same-navigation reroute must honor user manual cancel")
        XCTAssertTrue(coordinator.isUserCancelledForCurrentNavigation)

        // 渲染推进亦不得复活
        coordinator.submitRenderProgressSample(currentPositionGcj02: p1, fullScreenCoverage: false, isLightAppearance: false)
        coordinator.flushPendingSamplesForTesting()
        XCTAssertNotEqual(engine.status.phase, .warming)

        // 3. 下一次全新导航（isReroute == false）-> 重置取消状态并正常预热
        let newNavTask = coordinator.handleRouteStartOrReroute(route: route1, currentPositionGcj02: p0, fullScreenCoverage: false, isLightAppearance: false, isReroute: false)
        XCTAssertFalse(coordinator.isUserCancelledForCurrentNavigation)
        XCTAssertNotNil(newNavTask)
        waitTask(newNavTask)
        XCTAssertEqual(engine.status.phase, .completed)
    }

    // MARK: - 23. 收尾 P1：在线切本地自动重建活跃导航预热 + 删除无关包不终止当前预热

    func testF08_23_OnlineToOfflineRebuildsWarmupAndDeletingUnrelatedPackPreservesActiveWarmup() throws {
        let p0 = NavigationGeoPoint(latitude: 39.9080, longitude: 116.3970)
        let p1 = NavigationGeoPoint(latitude: 39.9095, longitude: 116.3970)
        let route = NavigationRoute(
            travelMode: .electrobike,
            origin: p0,
            destination: p1,
            destinationName: "切源与删无关包测试",
            totalDistanceMeters: 200,
            totalDurationSeconds: 40,
            steps: [NavigationRouteStep(instruction: "直行", roadName: "路A", orientation: "北", distanceMeters: 200, durationSeconds: 40, maneuver: .straight, rawAction: "直行", polyline: [p0, p1])]
        )
        let png = makeSolidPNGData(r: 100, g: 180, b: 120)
        let c0 = GeoCoordMath.quantizedTileCell(for: p0, zoom: 16, gridStepPx: 128.0)
        let wgs = GeoCoordMath.gcj02ToWgs84(c0.center)
        let wPx = GeoCoordMath.latLngToWorldPx(wgs, zoom: 16)
        let coords = AmapHDTileFetcher.coveredTileCoordinates(centerWorldPx: wPx, zoom: 16, sizePx: 512)
        let pack1URL = try createMBTilesFile(
            named: "active_pack.mbtiles",
            metadata: ["name": "ActivePack", "format": "png", "scheme": "tms", "minzoom": "16", "maxzoom": "16"],
            tiles: coords.map { (16, $0.tx, (1 << 16) - 1 - $0.ty, png) }
        )
        let pack2URL = try createMBTilesFile(
            named: "unrelated_pack.mbtiles",
            metadata: ["name": "UnrelatedPack", "format": "png", "scheme": "tms", "minzoom": "16", "maxzoom": "16"],
            tiles: coords.map { (16, $0.tx, (1 << 16) - 1 - $0.ty, png) }
        )
        let store = LocalMBTilesStore(directory: tempRoot.appendingPathComponent("store_unrelated_del", isDirectory: true))
        let activePack = try store.importPack(from: pack1URL).get()
        let unrelatedPack = try store.importPack(from: pack2URL).get()
        try store.selectPack(id: activePack.id).get()
        let activeURL = store.managedFileURL(for: activePack)

        let engine = OfflineRouteCorridorWarmupEngine()
        let coordinator = OfflineWarmupSessionCoordinator(engine: engine)

        // 1. 先在在线源启动导航 -> 切到本地离线源 -> 自动重建当前导航预热
        coordinator.syncProviderAndPack(providerMode: .amapHD, selectedPack: activePack, selectedPackFileURL: activeURL, clearEngineCache: false)
        _ = coordinator.handleRouteStartOrReroute(route: route, currentPositionGcj02: p0, fullScreenCoverage: false, isLightAppearance: false, isReroute: false)
        XCTAssertEqual(engine.cachedEntryCount(), 0)

        coordinator.syncProviderAndPack(providerMode: .localMBTiles, selectedPack: activePack, selectedPackFileURL: activeURL, clearEngineCache: false)
        Thread.sleep(forTimeInterval: 0.2)
        XCTAssertGreaterThan(engine.cachedEntryCount(), 0, "Switching online -> localMBTiles during active nav must rebuild warmup")
        let cachedBefore = engine.cachedEntryCount()

        // 2. 删除无关包 unrelatedPack -> 不影响当前活跃包 activePack 的预热与缓存
        try store.deletePack(id: unrelatedPack.id).get()
        let affected = coordinator.handlePackDeleted(
            deletedPackId: unrelatedPack.id,
            newSelectedPack: store.selectedPack(),
            newSelectedPackFileURL: store.selectedPack().map { store.managedFileURL(for: $0) }
        )
        XCTAssertFalse(affected)
        XCTAssertEqual(engine.cachedEntryCount(), cachedBefore, "Deleting an unrelated pack must not clear active warmup cache")
    }
}
