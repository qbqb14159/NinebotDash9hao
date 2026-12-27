// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

import CoreGraphics
import Foundation

/// 沿途本地离线底图有界滚动预热状态（仅面向本地 MBTiles 离线包，绝不触发在线下载）。
public struct OfflineCorridorWarmupStatus: Equatable, Sendable {
    public enum Phase: String, Equatable, Sendable {
        case idle
        case warming
        case completed
        case cancelled
        case noActivePack
    }

    public let phase: Phase
    public let packId: String?
    public let packName: String?
    public let routeLabel: String
    public let totalCorridorCells: Int
    public let processedCells: Int
    /// 完整命中（无边缘子瓦片缺失）的预热格数。
    public let warmedHitCells: Int
    /// 中心命中但存在边缘子瓦片缺失的部分覆盖格数（不混充完整命中）。
    public let partialCoverageCells: Int
    public let skippedAlreadyCachedCells: Int
    public let missingCoverageCells: Int
    public let cachedEntryCount: Int
    public let estimatedCacheBytes: Int64
    public let isIncrementalReroute: Bool
    public let lastMissingReason: String?

    public init(
        phase: Phase = .idle,
        packId: String? = nil,
        packName: String? = nil,
        routeLabel: String = "",
        totalCorridorCells: Int = 0,
        processedCells: Int = 0,
        warmedHitCells: Int = 0,
        partialCoverageCells: Int = 0,
        skippedAlreadyCachedCells: Int = 0,
        missingCoverageCells: Int = 0,
        cachedEntryCount: Int = 0,
        estimatedCacheBytes: Int64 = 0,
        isIncrementalReroute: Bool = false,
        lastMissingReason: String? = nil
    ) {
        self.phase = phase
        self.packId = packId
        self.packName = packName
        self.routeLabel = routeLabel
        self.totalCorridorCells = totalCorridorCells
        self.processedCells = processedCells
        self.warmedHitCells = warmedHitCells
        self.partialCoverageCells = partialCoverageCells
        self.skippedAlreadyCachedCells = skippedAlreadyCachedCells
        self.missingCoverageCells = missingCoverageCells
        self.cachedEntryCount = cachedEntryCount
        self.estimatedCacheBytes = estimatedCacheBytes
        self.isIncrementalReroute = isIncrementalReroute
        self.lastMissingReason = lastMissingReason
    }

    public var progress: Double {
        guard totalCorridorCells > 0 else { return phase == .completed ? 1.0 : 0.0 }
        return min(1.0, max(0.0, Double(processedCells) / Double(totalCorridorCells)))
    }

    public var hasMissingCoverage: Bool {
        missingCoverageCells > 0 || partialCoverageCells > 0
    }
}

/// 本地 MBTiles 沿途有界滚动预热与 LRU/TTL 内存缓存引擎：
/// - 全路线展开全部在后台 Task 执行，不阻塞主线程；
/// - 按当前位置计算有界前方窗口，窗口严格受缓存条目与字节预算约束（避免顺序预热把出发段/当前段挤出 LRU）；
/// - 骑行推进时自动按移动阈值滚动增量预热前方新路段；
/// - 实时投屏请求无条件优先（后台预热主动让出），绝不发起任何网络请求或外发位置。
public final class OfflineRouteCorridorWarmupEngine: @unchecked Sendable {
    public static let shared = OfflineRouteCorridorWarmupEngine()

    public struct Config: Equatable, Sendable {
        public var maxCachedEntries: Int
        public var maxCachedBytes: Int64
        public var ttlSeconds: Double
        public var maxLookaheadCellsPerWindow: Int
        public var corridorBufferSteps: Int
        public var lookaheadAdvanceTriggerMeters: Double

        public init(
            maxCachedEntries: Int = 96,
            maxCachedBytes: Int64 = 48 * 1024 * 1024,
            ttlSeconds: Double = 30 * 60,
            maxLookaheadCellsPerWindow: Int = 48,
            corridorBufferSteps: Int = 1,
            lookaheadAdvanceTriggerMeters: Double = 350.0
        ) {
            self.maxCachedEntries = max(4, maxCachedEntries)
            self.maxCachedBytes = max(1 * 1024 * 1024, maxCachedBytes)
            self.ttlSeconds = max(5.0, ttlSeconds)
            self.maxLookaheadCellsPerWindow = max(4, maxLookaheadCellsPerWindow)
            self.corridorBufferSteps = max(0, min(2, corridorBufferSteps))
            self.lookaheadAdvanceTriggerMeters = max(100.0, lookaheadAdvanceTriggerMeters)
        }
    }

    private struct CacheEntry {
        let key: String
        let packId: String
        let image: CGImage
        let estimatedBytes: Int64
        let insertedAtUptime: Double
        let sourceZoom: Int
        let usedZoomFallback: Bool
        let partialMissingSubTiles: Int
    }

    private struct ActiveSessionContext {
        let route: NavigationRoute
        let pack: LocalMBTilesPack
        let packFileURL: URL
        var styleMode: MapTileStyleMode
        var fullScreenCoverage: Bool
        var lastAnchorGcj02: NavigationGeoPoint?
    }

    private let lock = NSLock()
    private var config: Config
    private var cache: [String: CacheEntry] = [:]
    private var lruOrder: [String] = []
    private var totalEstimatedBytes: Int64 = 0
    private var generation: UInt64 = 0
    /// 权威运行态代次：在派发 Task 前的同一把锁内设置，任务结束时仅匹配本代次才清零，
    /// 彻底杜绝快任务先完成再登记旧句柄导致永远挡住后续滚动的竞态。
    private var runningTaskGeneration: UInt64?
    private var activeWarmupTask: Task<Void, Never>?
    private var activeRealtimeCount: Int = 0
    private var activeSession: ActiveSessionContext?
    private var _status: OfflineCorridorWarmupStatus = OfflineCorridorWarmupStatus()
    private let uptimeProvider: @Sendable () -> Double

    public var onStatusChange: (@Sendable (OfflineCorridorWarmupStatus) -> Void)?

    public init(
        config: Config = Config(),
        uptimeProvider: (@Sendable () -> Double)? = nil
    ) {
        self.config = config
        self.uptimeProvider = uptimeProvider ?? { ProcessInfo.processInfo.systemUptime }
    }

    public var status: OfflineCorridorWarmupStatus {
        lock.withLock { _status }
    }

    public func updateConfig(_ newConfig: Config) {
        lock.withLock {
            config = newConfig
            evictExpiredLocked(now: uptimeProvider())
            evictToLimitsLocked()
            refreshCacheMetricsLocked()
        }
    }

    /// 计算当前视口尺寸下不会挤掉刚预热出发段的安全窗口格数上限。
    public static func effectiveWindowCellLimit(
        config: Config,
        fullScreenCoverage: Bool
    ) -> Int {
        let sizePx = fullScreenCoverage
            ? DarkMapTileProcessor.fullScreenTileSizePx
            : DarkMapTileProcessor.tileSizePx
        let bytesPerCell = Int64(sizePx * sizePx * 4)
        let byBytes = max(1, Int(config.maxCachedBytes / max(1, bytesPerCell)))
        // 预留至少 1 格实时裕量（当容量 > 2 时），确保顺序预热完一个窗口后，窗口第一格（当前/出发段）仍在 LRU 中！
        let safeByBytes = byBytes > 2 ? (byBytes - 1) : byBytes
        let safeByEntries = config.maxCachedEntries > 2 ? (config.maxCachedEntries - 1) : config.maxCachedEntries
        return max(1, min(config.maxLookaheadCellsPerWindow, min(safeByBytes, safeByEntries)))
    }

    // MARK: - Bounded Lookahead Corridor Calculation (Always Called Off Main Thread)

    /// 按当前骑行位置 `currentPositionGcj02` 投影到路线最近点，沿路线向前提取有界去重走廊网格（由近及远）。
    public static func computeLookaheadCorridorCells(
        polylineGcj02: [NavigationGeoPoint],
        currentPositionGcj02: NavigationGeoPoint? = nil,
        fullScreenCoverage: Bool,
        zoom: Int = DarkMapTileProcessor.tileZoom,
        bufferSteps: Int = 1,
        maxCells: Int = 48
    ) -> [GeoCoordMath.QuantizedTileCell] {
        guard !polylineGcj02.isEmpty, maxCells > 0 else { return [] }
        let gridStepPx = fullScreenCoverage
            ? DarkMapTileProcessor.fullScreenGridStepPx
            : DarkMapTileProcessor.gridStepPx
        let clampedBuffer = max(0, min(2, bufferSteps))

        // 按路段垂足投影定位当前骑行位置在折线上的精确进度 (bestSegIdx, bestT ∈ [0, 1])，
        // 避免稀疏长折线用“最近顶点减一”时倒退回起点。
        let worldPolyline: [GeoCoordMath.MercatorPixel] = polylineGcj02.map {
            GeoCoordMath.latLngToWorldPx($0, zoom: zoom)
        }
        var startSegIndex = 0
        var startSegT = 0.0
        if let cur = currentPositionGcj02, worldPolyline.count >= 2 {
            let curW = GeoCoordMath.latLngToWorldPx(cur, zoom: zoom)
            var bestDistSq = Double.greatestFiniteMagnitude
            for idx in 0..<(worldPolyline.count - 1) {
                let a = worldPolyline[idx]
                let b = worldPolyline[idx + 1]
                let abX = b.x - a.x
                let abY = b.y - a.y
                let abLenSq = abX * abX + abY * abY
                let t: Double
                if abLenSq > 1e-9 {
                    let rawT = ((curW.x - a.x) * abX + (curW.y - a.y) * abY) / abLenSq
                    t = min(1.0, max(0.0, rawT))
                } else {
                    t = 0.0
                }
                let projX = a.x + abX * t
                let projY = a.y + abY * t
                let distSq = (curW.x - projX) * (curW.x - projX) + (curW.y - projY) * (curW.y - projY)
                if distSq < bestDistSq {
                    bestDistSq = distSq
                    startSegIndex = idx
                    startSegT = t
                }
            }
        }

        var seen: Set<String> = []
        var ordered: [GeoCoordMath.QuantizedTileCell] = []
        ordered.reserveCapacity(min(maxCells, 64))

        func appendCell(_ cell: GeoCoordMath.QuantizedTileCell) {
            guard ordered.count < maxCells else { return }
            if seen.insert(cell.cacheKey).inserted {
                ordered.append(cell)
            }
        }

        // 若传入当前实时位置，优先把当前位置所在格放在最前（确保出发/当前格最先就绪且优先级最高）
        if let cur = currentPositionGcj02 {
            appendCell(GeoCoordMath.quantizedTileCell(for: cur, zoom: zoom, gridStepPx: gridStepPx))
        }

        func appendPointWithBuffer(_ world: GeoCoordMath.MercatorPixel, headingDir: (dx: Double, dy: Double)?) {
            guard ordered.count < maxCells else { return }
            let geo = GeoCoordMath.worldPxToLatLng(world, zoom: zoom)
            let centerCell = GeoCoordMath.quantizedTileCell(for: geo, zoom: zoom, gridStepPx: gridStepPx)
            appendCell(centerCell)
            guard clampedBuffer > 0, ordered.count < maxCells else { return }

            if let dir = headingDir {
                let perpX = -dir.dy
                let perpY = dir.dx
                for step in 1...clampedBuffer {
                    let offset = Double(step) * gridStepPx
                    let leftWorld = GeoCoordMath.MercatorPixel(
                        x: centerCell.centerWorldPx.x + perpX * offset,
                        y: centerCell.centerWorldPx.y + perpY * offset
                    )
                    let rightWorld = GeoCoordMath.MercatorPixel(
                        x: centerCell.centerWorldPx.x - perpX * offset,
                        y: centerCell.centerWorldPx.y - perpY * offset
                    )
                    appendCell(
                        GeoCoordMath.quantizedTileCell(
                            for: GeoCoordMath.worldPxToLatLng(leftWorld, zoom: zoom),
                            zoom: zoom,
                            gridStepPx: gridStepPx
                        )
                    )
                    appendCell(
                        GeoCoordMath.quantizedTileCell(
                            for: GeoCoordMath.worldPxToLatLng(rightWorld, zoom: zoom),
                            zoom: zoom,
                            gridStepPx: gridStepPx
                        )
                    )
                }
            }
        }

        let sampleSpacingPx = max(32.0, gridStepPx * 0.5)
        if worldPolyline.count == 1 {
            appendPointWithBuffer(worldPolyline[0], headingDir: nil)
            return ordered
        }

        for idx in startSegIndex..<(worldPolyline.count - 1) {
            if ordered.count >= maxCells { break }
            let segStart = worldPolyline[idx]
            let wB = worldPolyline[idx + 1]
            let wA: GeoCoordMath.MercatorPixel
            if idx == startSegIndex && startSegT > 0.0 {
                wA = GeoCoordMath.MercatorPixel(
                    x: segStart.x + (wB.x - segStart.x) * startSegT,
                    y: segStart.y + (wB.y - segStart.y) * startSegT
                )
            } else {
                wA = segStart
            }
            let dx = wB.x - wA.x
            let dy = wB.y - wA.y
            let segLen = hypot(dx, dy)
            let dir: (Double, Double)? = segLen > 1e-6 ? (dx / segLen, dy / segLen) : nil
            let steps = max(1, Int(ceil(segLen / sampleSpacingPx)))
            for s in 0...steps {
                if ordered.count >= maxCells { break }
                let t = Double(s) / Double(steps)
                let pt = GeoCoordMath.MercatorPixel(x: wA.x + dx * t, y: wA.y + dy * t)
                appendPointWithBuffer(pt, headingDir: dir)
            }
        }

        return ordered
    }

    public static func computeCorridorCells(
        route: NavigationRoute,
        currentPositionGcj02: NavigationGeoPoint? = nil,
        fullScreenCoverage: Bool,
        zoom: Int = DarkMapTileProcessor.tileZoom,
        bufferSteps: Int = 1,
        maxCells: Int = 48
    ) -> [GeoCoordMath.QuantizedTileCell] {
        var pts = route.steps.flatMap(\.polyline)
        if pts.isEmpty {
            pts = [route.origin, route.destination]
        }
        return computeLookaheadCorridorCells(
            polylineGcj02: pts,
            currentPositionGcj02: currentPositionGcj02,
            fullScreenCoverage: fullScreenCoverage,
            zoom: zoom,
            bufferSteps: bufferSteps,
            maxCells: maxCells
        )
    }

    // MARK: - Realtime-First Lookup & Rendering

    public func resolveRealtimeTile(
        pack: LocalMBTilesPack,
        packFileURL: URL,
        cell: GeoCoordMath.QuantizedTileCell,
        sizePx: Int,
        styleMode: MapTileStyleMode
    ) -> LocalMBTilesRenderResult {
        let now = uptimeProvider()
        let key = Self.cacheKey(packId: pack.id, crs: pack.coordinateSystem, cell: cell, sizePx: sizePx, styleMode: styleMode)

        if let hit = lookupCacheEntry(key: key, now: now) {
            return .hit(
                image: hit.image,
                sourceZoom: hit.sourceZoom,
                usedZoomFallback: hit.usedZoomFallback,
                partialMissingSubTiles: hit.partialMissingSubTiles
            )
        }

        lock.withLock { activeRealtimeCount += 1 }
        defer { lock.withLock { activeRealtimeCount = max(0, activeRealtimeCount - 1) } }

        let rendered = LocalMBTilesReader.renderTile(
            from: packFileURL,
            pack: pack,
            cell: cell,
            sizePx: sizePx,
            styleMode: styleMode
        )
        if case .hit(let img, let srcZ, let fb, let partial) = rendered {
            storeCacheEntry(
                key: key,
                packId: pack.id,
                image: img,
                sourceZoom: srcZ,
                usedZoomFallback: fb,
                partialMissingSubTiles: partial,
                now: uptimeProvider()
            )
        }
        return rendered
    }

    // MARK: - Background Bounded Lookahead Warmup (Off Main Thread, Rolling on Progress)

    /// 路线规划完成或偏航重算后，在后台低优先级计算并预热「当前位置 + 前方有界窗口」本地 MBTiles 网格。
    /// 调用线程零全路线展开开销。
    @discardableResult
    public func startWarmup(
        route: NavigationRoute,
        currentPositionGcj02: NavigationGeoPoint? = nil,
        pack: LocalMBTilesPack?,
        packFileURL: URL?,
        styleMode: MapTileStyleMode,
        fullScreenCoverage: Bool,
        isReroute: Bool
    ) -> Task<Void, Never>? {
        let launchPlan: (prevTask: Task<Void, Never>?, initStatus: OfflineCorridorWarmupStatus, callback: (@Sendable (OfflineCorridorWarmupStatus) -> Void)?, runSpec: (gen: UInt64, cfg: Config, anchor: NavigationGeoPoint, pack: LocalMBTilesPack, fileURL: URL)?) = lock.withLock {
            generation &+= 1
            let myGen = generation
            let old = activeWarmupTask
            activeWarmupTask = nil
            runningTaskGeneration = nil

            guard let pack, let packFileURL else {
                activeSession = nil
                _status = OfflineCorridorWarmupStatus(
                    phase: .noActivePack,
                    routeLabel: route.destinationName,
                    cachedEntryCount: cache.count,
                    estimatedCacheBytes: totalEstimatedBytes,
                    isIncrementalReroute: isReroute,
                    lastMissingReason: "尚未导入或选中本地 MBTiles 离线包，离线底图暂不可用。"
                )
                return (old, _status, onStatusChange, nil)
            }

            let anchor = currentPositionGcj02 ?? route.origin
            activeSession = ActiveSessionContext(
                route: route,
                pack: pack,
                packFileURL: packFileURL,
                styleMode: styleMode,
                fullScreenCoverage: fullScreenCoverage,
                lastAnchorGcj02: anchor
            )
            if !isReroute {
                evictEntriesNotMatchingLocked(packId: pack.id)
            }
            evictExpiredLocked(now: uptimeProvider())
            runningTaskGeneration = myGen
            _status = OfflineCorridorWarmupStatus(
                phase: .warming,
                packId: pack.id,
                packName: pack.displayName,
                routeLabel: route.destinationName,
                totalCorridorCells: 0,
                processedCells: 0,
                warmedHitCells: 0,
                partialCoverageCells: 0,
                skippedAlreadyCachedCells: 0,
                missingCoverageCells: 0,
                cachedEntryCount: cache.count,
                estimatedCacheBytes: totalEstimatedBytes,
                isIncrementalReroute: isReroute,
                lastMissingReason: nil
            )
            return (old, _status, onStatusChange, (myGen, config, anchor, pack, packFileURL))
        }

        launchPlan.prevTask?.cancel()
        launchPlan.callback?(launchPlan.initStatus)

        guard let spec = launchPlan.runSpec else { return nil }
        return spawnWarmupTask(
            gen: spec.gen,
            config: spec.cfg,
            route: route,
            anchor: spec.anchor,
            pack: spec.pack,
            packFileURL: spec.fileURL,
            styleMode: styleMode,
            fullScreenCoverage: fullScreenCoverage,
            isReroute: isReroute
        )
    }

    private func spawnWarmupTask(
        gen myGen: UInt64,
        config currentCfg: Config,
        route: NavigationRoute,
        anchor: NavigationGeoPoint,
        pack: LocalMBTilesPack,
        packFileURL: URL,
        styleMode: MapTileStyleMode,
        fullScreenCoverage: Bool,
        isReroute: Bool
    ) -> Task<Void, Never> {
        let sizePx = fullScreenCoverage
            ? DarkMapTileProcessor.fullScreenTileSizePx
            : DarkMapTileProcessor.tileSizePx
        let windowLimit = Self.effectiveWindowCellLimit(config: currentCfg, fullScreenCoverage: fullScreenCoverage)

        let task = Task<Void, Never>.detached(priority: .utility) { [weak self] in
            guard let self else { return }
            let cells = Self.computeCorridorCells(
                route: route,
                currentPositionGcj02: anchor,
                fullScreenCoverage: fullScreenCoverage,
                zoom: DarkMapTileProcessor.tileZoom,
                bufferSteps: currentCfg.corridorBufferSteps,
                maxCells: windowLimit
            )
            if Task.isCancelled || !self.isCurrentGeneration(myGen) {
                self.markCancelledIfGeneration(myGen)
                return
            }

            if cells.isEmpty {
                self.publishProgressIfGeneration(
                    myGen,
                    phase: .completed,
                    packId: pack.id,
                    packName: pack.displayName,
                    routeLabel: route.destinationName,
                    total: 0,
                    processed: 0,
                    hits: 0,
                    partialHits: 0,
                    skippedCached: 0,
                    missing: 0,
                    isReroute: isReroute,
                    lastMissingReason: nil
                )
                return
            }

            var processed = 0
            var hitCount = 0
            var partialCount = 0
            var skippedCached = 0
            var missingCount = 0
            var lastMissing: String?

            for cell in cells {
                if Task.isCancelled || !self.isCurrentGeneration(myGen) {
                    self.markCancelledIfGeneration(myGen)
                    return
                }

                while self.hasActiveRealtimeRequest() {
                    if Task.isCancelled || !self.isCurrentGeneration(myGen) {
                        self.markCancelledIfGeneration(myGen)
                        return
                    }
                    await Task.yield()
                    try? await Task.sleep(nanoseconds: 15_000_000)
                }

                let now = self.uptimeProvider()
                let key = Self.cacheKey(
                    packId: pack.id,
                    crs: pack.coordinateSystem,
                    cell: cell,
                    sizePx: sizePx,
                    styleMode: styleMode
                )

                if let existing = self.lookupCacheEntry(key: key, now: now) {
                    skippedCached += 1
                    if existing.partialMissingSubTiles > 0 {
                        partialCount += 1
                    }
                    processed += 1
                } else {
                    let res = LocalMBTilesReader.renderTile(
                        from: packFileURL,
                        pack: pack,
                        cell: cell,
                        sizePx: sizePx,
                        styleMode: styleMode
                    )
                    if Task.isCancelled || !self.isCurrentGeneration(myGen) {
                        self.markCancelledIfGeneration(myGen)
                        return
                    }
                    switch res {
                    case .hit(let img, let srcZ, let fb, let partial):
                        self.storeCacheEntry(
                            key: key,
                            packId: pack.id,
                            image: img,
                            sourceZoom: srcZ,
                            usedZoomFallback: fb,
                            partialMissingSubTiles: partial,
                            now: self.uptimeProvider()
                        )
                        if partial > 0 {
                            partialCount += 1
                            if lastMissing == nil {
                                lastMissing = "沿途部分网格边缘缺瓦片（未联网）"
                            }
                        } else {
                            hitCount += 1
                        }
                    case .missing(let reason):
                        missingCount += 1
                        if lastMissing == nil {
                            lastMissing = reason
                        }
                    }
                    processed += 1
                }

                self.publishProgressIfGeneration(
                    myGen,
                    phase: .warming,
                    packId: pack.id,
                    packName: pack.displayName,
                    routeLabel: route.destinationName,
                    total: cells.count,
                    processed: processed,
                    hits: hitCount,
                    partialHits: partialCount,
                    skippedCached: skippedCached,
                    missing: missingCount,
                    isReroute: isReroute,
                    lastMissingReason: lastMissing
                )
                await Task.yield()
            }

            if let firstCell = cells.first {
                let firstKey = Self.cacheKey(
                    packId: pack.id,
                    crs: pack.coordinateSystem,
                    cell: firstCell,
                    sizePx: sizePx,
                    styleMode: styleMode
                )
                _ = self.lookupCacheEntry(key: firstKey, now: self.uptimeProvider())
            }

            self.publishProgressIfGeneration(
                myGen,
                phase: .completed,
                packId: pack.id,
                packName: pack.displayName,
                routeLabel: route.destinationName,
                total: cells.count,
                processed: processed,
                hits: hitCount,
                partialHits: partialCount,
                skippedCached: skippedCached,
                missing: missingCount,
                isReroute: isReroute,
                lastMissingReason: lastMissing
            )
        }

        // 仅当本代次仍处于运行态（快任务尚未提前结束）时才登记句柄；若快任务已结束绝不登记旧句柄！
        let cancelImmediately: Bool = lock.withLock {
            guard generation == myGen else { return true }
            guard runningTaskGeneration == myGen else { return false }
            activeWarmupTask = task
            return false
        }
        if cancelImmediately {
            task.cancel()
        }
        return task
    }

    /// 随骑行位置推进自动滚动预热下一段前方有界窗口（单锁内原子判定并换代，绝不放锁后重启已取消/切换的旧会话）。
    @discardableResult
    public func advanceLookaheadIfNeeded(currentPositionGcj02: NavigationGeoPoint) -> Task<Void, Never>? {
        let launch: (gen: UInt64, cfg: Config, session: ActiveSessionContext, initStatus: OfflineCorridorWarmupStatus, callback: (@Sendable (OfflineCorridorWarmupStatus) -> Void)?)? = lock.withLock {
            guard var session = activeSession, runningTaskGeneration == nil else { return nil }
            let threshold = session.fullScreenCoverage
                ? max(config.lookaheadAdvanceTriggerMeters, 550.0)
                : config.lookaheadAdvanceTriggerMeters
            if let lastAnchor = session.lastAnchorGcj02,
               GeoCoordMath.haversineMeters(lastAnchor, currentPositionGcj02) < threshold {
                return nil
            }
            generation &+= 1
            let myGen = generation
            session.lastAnchorGcj02 = currentPositionGcj02
            activeSession = session
            runningTaskGeneration = myGen
            evictExpiredLocked(now: uptimeProvider())
            _status = OfflineCorridorWarmupStatus(
                phase: .warming,
                packId: session.pack.id,
                packName: session.pack.displayName,
                routeLabel: session.route.destinationName,
                totalCorridorCells: 0,
                processedCells: 0,
                warmedHitCells: 0,
                partialCoverageCells: 0,
                skippedAlreadyCachedCells: 0,
                missingCoverageCells: 0,
                cachedEntryCount: cache.count,
                estimatedCacheBytes: totalEstimatedBytes,
                isIncrementalReroute: true,
                lastMissingReason: nil
            )
            return (myGen, config, session, _status, onStatusChange)
        }
        guard let launch else { return nil }
        launch.callback?(launch.initStatus)
        return spawnWarmupTask(
            gen: launch.gen,
            config: launch.cfg,
            route: launch.session.route,
            anchor: currentPositionGcj02,
            pack: launch.session.pack,
            packFileURL: launch.session.packFileURL,
            styleMode: launch.session.styleMode,
            fullScreenCoverage: launch.session.fullScreenCoverage,
            isReroute: true
        )
    }

    /// 主题切换导致全屏模式或日夜样式变化时，单锁内原子更新会话样式并重启当前前方窗口预热。
    @discardableResult
    public func updateDisplayModeIfActive(fullScreenCoverage: Bool, styleMode: MapTileStyleMode) -> Task<Void, Never>? {
        let launch: (prevTask: Task<Void, Never>?, gen: UInt64, cfg: Config, session: ActiveSessionContext, initStatus: OfflineCorridorWarmupStatus, callback: (@Sendable (OfflineCorridorWarmupStatus) -> Void)?)? = lock.withLock {
            guard var cur = activeSession else { return nil }
            guard cur.fullScreenCoverage != fullScreenCoverage || cur.styleMode != styleMode else { return nil }
            generation &+= 1
            let myGen = generation
            let old = activeWarmupTask
            activeWarmupTask = nil
            cur.fullScreenCoverage = fullScreenCoverage
            cur.styleMode = styleMode
            activeSession = cur
            runningTaskGeneration = myGen
            evictExpiredLocked(now: uptimeProvider())
            _status = OfflineCorridorWarmupStatus(
                phase: .warming,
                packId: cur.pack.id,
                packName: cur.pack.displayName,
                routeLabel: cur.route.destinationName,
                totalCorridorCells: 0,
                processedCells: 0,
                warmedHitCells: 0,
                partialCoverageCells: 0,
                skippedAlreadyCachedCells: 0,
                missingCoverageCells: 0,
                cachedEntryCount: cache.count,
                estimatedCacheBytes: totalEstimatedBytes,
                isIncrementalReroute: false,
                lastMissingReason: nil
            )
            return (old, myGen, config, cur, _status, onStatusChange)
        }
        guard let launch else { return nil }
        launch.prevTask?.cancel()
        launch.callback?(launch.initStatus)
        return spawnWarmupTask(
            gen: launch.gen,
            config: launch.cfg,
            route: launch.session.route,
            anchor: launch.session.lastAnchorGcj02 ?? launch.session.route.origin,
            pack: launch.session.pack,
            packFileURL: launch.session.packFileURL,
            styleMode: launch.session.styleMode,
            fullScreenCoverage: launch.session.fullScreenCoverage,
            isReroute: false
        )
    }

    public func cancelWarmup(clearActiveSession: Bool = false) {
        let (task, st, cb): (Task<Void, Never>?, OfflineCorridorWarmupStatus, (@Sendable (OfflineCorridorWarmupStatus) -> Void)?) = lock.withLock {
            generation &+= 1
            let old = activeWarmupTask
            activeWarmupTask = nil
            runningTaskGeneration = nil
            if clearActiveSession {
                activeSession = nil
            }
            if _status.phase == .warming {
                _status = OfflineCorridorWarmupStatus(
                    phase: .cancelled,
                    packId: _status.packId,
                    packName: _status.packName,
                    routeLabel: _status.routeLabel,
                    totalCorridorCells: _status.totalCorridorCells,
                    processedCells: _status.processedCells,
                    warmedHitCells: _status.warmedHitCells,
                    partialCoverageCells: _status.partialCoverageCells,
                    skippedAlreadyCachedCells: _status.skippedAlreadyCachedCells,
                    missingCoverageCells: _status.missingCoverageCells,
                    cachedEntryCount: cache.count,
                    estimatedCacheBytes: totalEstimatedBytes,
                    isIncrementalReroute: _status.isIncrementalReroute,
                    lastMissingReason: _status.lastMissingReason
                )
            }
            return (old, _status, onStatusChange)
        }
        task?.cancel()
        cb?(st)
    }

    public func clearCacheAndCancel() {
        let (task, st, cb): (Task<Void, Never>?, OfflineCorridorWarmupStatus, (@Sendable (OfflineCorridorWarmupStatus) -> Void)?) = lock.withLock {
            generation &+= 1
            let old = activeWarmupTask
            activeWarmupTask = nil
            runningTaskGeneration = nil
            activeSession = nil
            cache.removeAll()
            lruOrder.removeAll()
            totalEstimatedBytes = 0
            _status = OfflineCorridorWarmupStatus(phase: .idle)
            return (old, _status, onStatusChange)
        }
        task?.cancel()
        cb?(st)
    }

    public func cachedEntryCount() -> Int {
        lock.withLock {
            evictExpiredLocked(now: uptimeProvider())
            return cache.count
        }
    }

    public func isCellCached(
        pack: LocalMBTilesPack,
        cell: GeoCoordMath.QuantizedTileCell,
        sizePx: Int,
        styleMode: MapTileStyleMode
    ) -> Bool {
        let key = Self.cacheKey(packId: pack.id, crs: pack.coordinateSystem, cell: cell, sizePx: sizePx, styleMode: styleMode)
        return lock.withLock {
            evictExpiredLocked(now: uptimeProvider())
            return cache[key] != nil
        }
    }

    public func estimatedCacheBytes() -> Int64 {
        lock.withLock {
            evictExpiredLocked(now: uptimeProvider())
            return totalEstimatedBytes
        }
    }

    // MARK: - Internal Cache Helpers

    public static func cacheKey(
        packId: String,
        crs: MBTilesCoordinateSystem,
        cell: GeoCoordMath.QuantizedTileCell,
        sizePx: Int,
        styleMode: MapTileStyleMode
    ) -> String {
        "\(packId)|\(crs.rawValue)|\(styleMode.rawValue)|\(sizePx)|\(cell.cacheKey)"
    }

    private func isCurrentGeneration(_ gen: UInt64) -> Bool {
        lock.withLock { generation == gen }
    }

    private func hasActiveRealtimeRequest() -> Bool {
        lock.withLock { activeRealtimeCount > 0 }
    }

    private func markCancelledIfGeneration(_ gen: UInt64) {
        let (st, cb): (OfflineCorridorWarmupStatus?, (@Sendable (OfflineCorridorWarmupStatus) -> Void)?) = lock.withLock {
            guard generation == gen else { return (nil, nil) }
            if runningTaskGeneration == gen {
                runningTaskGeneration = nil
                activeWarmupTask = nil
            }
            _status = OfflineCorridorWarmupStatus(
                phase: .cancelled,
                packId: _status.packId,
                packName: _status.packName,
                routeLabel: _status.routeLabel,
                totalCorridorCells: _status.totalCorridorCells,
                processedCells: _status.processedCells,
                warmedHitCells: _status.warmedHitCells,
                partialCoverageCells: _status.partialCoverageCells,
                skippedAlreadyCachedCells: _status.skippedAlreadyCachedCells,
                missingCoverageCells: _status.missingCoverageCells,
                cachedEntryCount: cache.count,
                estimatedCacheBytes: totalEstimatedBytes,
                isIncrementalReroute: _status.isIncrementalReroute,
                lastMissingReason: _status.lastMissingReason
            )
            return (_status, onStatusChange)
        }
        if let st { cb?(st) }
    }

    private func publishProgressIfGeneration(
        _ gen: UInt64,
        phase: OfflineCorridorWarmupStatus.Phase,
        packId: String,
        packName: String,
        routeLabel: String,
        total: Int,
        processed: Int,
        hits: Int,
        partialHits: Int,
        skippedCached: Int,
        missing: Int,
        isReroute: Bool,
        lastMissingReason: String?
    ) {
        let (st, cb): (OfflineCorridorWarmupStatus?, (@Sendable (OfflineCorridorWarmupStatus) -> Void)?) = lock.withLock {
            guard generation == gen else { return (nil, nil) }
            if phase == .completed, runningTaskGeneration == gen {
                runningTaskGeneration = nil
                activeWarmupTask = nil
            }
            _status = OfflineCorridorWarmupStatus(
                phase: phase,
                packId: packId,
                packName: packName,
                routeLabel: routeLabel,
                totalCorridorCells: total,
                processedCells: processed,
                warmedHitCells: hits,
                partialCoverageCells: partialHits,
                skippedAlreadyCachedCells: skippedCached,
                missingCoverageCells: missing,
                cachedEntryCount: cache.count,
                estimatedCacheBytes: totalEstimatedBytes,
                isIncrementalReroute: isReroute,
                lastMissingReason: lastMissingReason
            )
            return (_status, onStatusChange)
        }
        if let st { cb?(st) }
    }

    private func lookupCacheEntry(key: String, now: Double) -> CacheEntry? {
        lock.withLock {
            evictExpiredLocked(now: now)
            guard let entry = cache[key] else { return nil }
            touchLRULocked(key)
            return entry
        }
    }

    private func storeCacheEntry(
        key: String,
        packId: String,
        image: CGImage,
        sourceZoom: Int,
        usedZoomFallback: Bool,
        partialMissingSubTiles: Int,
        now: Double
    ) {
        let estBytes = Int64(max(1, image.width) * max(1, image.height) * 4)
        lock.withLock {
            evictExpiredLocked(now: now)
            if let old = cache.removeValue(forKey: key) {
                totalEstimatedBytes = max(0, totalEstimatedBytes - old.estimatedBytes)
            }
            let entry = CacheEntry(
                key: key,
                packId: packId,
                image: image,
                estimatedBytes: estBytes,
                insertedAtUptime: now,
                sourceZoom: sourceZoom,
                usedZoomFallback: usedZoomFallback,
                partialMissingSubTiles: partialMissingSubTiles
            )
            cache[key] = entry
            totalEstimatedBytes += estBytes
            touchLRULocked(key)
            evictToLimitsLocked()
            refreshCacheMetricsLocked()
        }
    }

    private func touchLRULocked(_ key: String) {
        if let idx = lruOrder.firstIndex(of: key) {
            lruOrder.remove(at: idx)
        }
        lruOrder.append(key)
    }

    private func evictExpiredLocked(now: Double) {
        let ttl = config.ttlSeconds
        guard ttl > 0 else { return }
        var expiredKeys: [String] = []
        for (k, v) in cache {
            if now - v.insertedAtUptime >= ttl {
                expiredKeys.append(k)
            }
        }
        for k in expiredKeys {
            if let removed = cache.removeValue(forKey: k) {
                totalEstimatedBytes = max(0, totalEstimatedBytes - removed.estimatedBytes)
            }
            if let idx = lruOrder.firstIndex(of: k) {
                lruOrder.remove(at: idx)
            }
        }
    }

    private func evictToLimitsLocked() {
        while lruOrder.count > config.maxCachedEntries || (totalEstimatedBytes > config.maxCachedBytes && lruOrder.count > 1) {
            let oldest = lruOrder.removeFirst()
            if let removed = cache.removeValue(forKey: oldest) {
                totalEstimatedBytes = max(0, totalEstimatedBytes - removed.estimatedBytes)
            }
        }
    }

    private func evictEntriesNotMatchingLocked(packId: String) {
        let toRemove = cache.filter { $0.value.packId != packId }.map(\.key)
        for k in toRemove {
            if let removed = cache.removeValue(forKey: k) {
                totalEstimatedBytes = max(0, totalEstimatedBytes - removed.estimatedBytes)
            }
            if let idx = lruOrder.firstIndex(of: k) {
                lruOrder.remove(at: idx)
            }
        }
    }

    private func refreshCacheMetricsLocked() {
        _status = OfflineCorridorWarmupStatus(
            phase: _status.phase,
            packId: _status.packId,
            packName: _status.packName,
            routeLabel: _status.routeLabel,
            totalCorridorCells: _status.totalCorridorCells,
            processedCells: _status.processedCells,
            warmedHitCells: _status.warmedHitCells,
            partialCoverageCells: _status.partialCoverageCells,
            skippedAlreadyCachedCells: _status.skippedAlreadyCachedCells,
            missingCoverageCells: _status.missingCoverageCells,
            cachedEntryCount: cache.count,
            estimatedCacheBytes: totalEstimatedBytes,
            isIncrementalReroute: _status.isIncrementalReroute,
            lastMissingReason: _status.lastMissingReason
        )
    }

    internal var isTaskRunningForTesting: Bool {
        lock.withLock { runningTaskGeneration != nil }
    }
}

/// 跨队列预热会话协调器（生产与 Core 回归共用同一实现）：
/// - 所有会话生命周期写操作（新导航、偏航、停导航、手动取消、切源、切包/改 CRS、删包）串行受单一 `stateLock` 保护；
/// - 渲染队列（如 `NinebotDash.render`）逐帧调用 `submitRenderProgressSample` 时，仅 O(1) 合并覆盖最新样本并绑定当前 `navSessionEpoch`，
///   通过单次异步 drain 在后台串行队列消费，绝不等待、绝不逐帧积压、绝不无锁读写路线数组；
/// - 偏航（`isReroute == true`）属于同一导航，保留用户手动取消状态；仅下一次全新导航（`isReroute == false`）才重置手动取消；
/// - 删除非当前选中包不终止正在进行的预热。
public final class OfflineWarmupSessionCoordinator: @unchecked Sendable {
    private struct ActiveRouteState {
        var route: NavigationRoute
        var fullScreenCoverage: Bool
        var isLightAppearance: Bool
        var lastPositionGcj02: NavigationGeoPoint?
    }

    private struct CoalescedRenderSample {
        let positionGcj02: NavigationGeoPoint
        let fullScreenCoverage: Bool
        let isLightAppearance: Bool
        let capturedNavEpoch: UInt64
    }

    private let engine: OfflineRouteCorridorWarmupEngine
    private let stateLock = NSLock()
    private let drainQueue = DispatchQueue(label: "com.ninebotdash9hao.offline.warmup.drain", qos: .utility)

    private var currentProviderMode: MapTileProviderMode = .amapHD
    private var activePack: LocalMBTilesPack?
    private var activePackFileURL: URL?
    private var activeRoute: ActiveRouteState?
    private var navSessionEpoch: UInt64 = 0
    private var userCancelledForCurrentNav: Bool = false

    private var pendingSample: CoalescedRenderSample?
    private var isDrainScheduled: Bool = false

    public init(engine: OfflineRouteCorridorWarmupEngine = .shared) {
        self.engine = engine
    }

    /// 供测试或诊断读取当前是否处于手动取消状态。
    public var isUserCancelledForCurrentNavigation: Bool {
        stateLock.withLock { userCancelledForCurrentNav }
    }

    public var currentNavigationEpoch: UInt64 {
        stateLock.withLock { navSessionEpoch }
    }

    public func syncProviderAndPack(
        providerMode: MapTileProviderMode,
        selectedPack: LocalMBTilesPack?,
        selectedPackFileURL: URL?,
        clearEngineCache: Bool
    ) {
        let shouldRebuild: (route: ActiveRouteState, pack: LocalMBTilesPack?, fileURL: URL?)? = stateLock.withLock {
            let modeChanged = (currentProviderMode != providerMode)
            let packChanged = (activePack?.id != selectedPack?.id)
                || (activePack?.coordinateSystem != selectedPack?.coordinateSystem)
                || (activePackFileURL != selectedPackFileURL)
            currentProviderMode = providerMode
            activePack = selectedPack
            activePackFileURL = selectedPackFileURL

            guard modeChanged || packChanged || clearEngineCache else { return nil }
            pendingSample = nil
            if providerMode != .localMBTiles {
                return nil
            }
            guard let route = activeRoute, !userCancelledForCurrentNav else { return nil }
            return (route, selectedPack, selectedPackFileURL)
        }

        if clearEngineCache {
            engine.clearCacheAndCancel()
        } else if providerMode != .localMBTiles {
            engine.cancelWarmup(clearActiveSession: true)
        }

        if let rebuild = shouldRebuild {
            let styleMode: MapTileStyleMode = (rebuild.route.fullScreenCoverage && rebuild.route.isLightAppearance)
                ? .originalDaylight
                : .darkCockpit
            _ = engine.startWarmup(
                route: rebuild.route.route,
                currentPositionGcj02: rebuild.route.lastPositionGcj02,
                pack: rebuild.pack,
                packFileURL: rebuild.fileURL,
                styleMode: styleMode,
                fullScreenCoverage: rebuild.route.fullScreenCoverage,
                isReroute: false
            )
        }
    }

    /// 新导航开始或同导航偏航重算：
    /// - `isReroute == false`（新导航）：递增 `navSessionEpoch` 并重置 `userCancelledForCurrentNav = false`；
    /// - `isReroute == true`（同导航偏航）：保留 `userCancelledForCurrentNav`，若用户本趟已手动取消则不复活预热！
    @discardableResult
    public func handleRouteStartOrReroute(
        route: NavigationRoute,
        currentPositionGcj02: NavigationGeoPoint?,
        fullScreenCoverage: Bool,
        isLightAppearance: Bool,
        isReroute: Bool
    ) -> Task<Void, Never>? {
        let action: (shouldStart: Bool, pack: LocalMBTilesPack?, fileURL: URL?, anchor: NavigationGeoPoint) = stateLock.withLock {
            if !isReroute {
                navSessionEpoch &+= 1
                userCancelledForCurrentNav = false
            }
            pendingSample = nil
            let anchor = currentPositionGcj02 ?? route.origin
            activeRoute = ActiveRouteState(
                route: route,
                fullScreenCoverage: fullScreenCoverage,
                isLightAppearance: isLightAppearance,
                lastPositionGcj02: anchor
            )
            let canStart = (currentProviderMode == .localMBTiles) && !userCancelledForCurrentNav
            return (canStart, activePack, activePackFileURL, anchor)
        }

        guard action.shouldStart else {
            engine.cancelWarmup(clearActiveSession: true)
            return nil
        }

        let styleMode: MapTileStyleMode = (fullScreenCoverage && isLightAppearance) ? .originalDaylight : .darkCockpit
        return engine.startWarmup(
            route: route,
            currentPositionGcj02: action.anchor,
            pack: action.pack,
            packFileURL: action.fileURL,
            styleMode: styleMode,
            fullScreenCoverage: fullScreenCoverage,
            isReroute: isReroute
        )
    }

    /// 导航结束或到达终点：递增 `navSessionEpoch` 使所有在途渲染样本失效，清空活跃路线并停止预热。
    public func handleNavigationStopped() {
        stateLock.withLock {
            navSessionEpoch &+= 1
            activeRoute = nil
            userCancelledForCurrentNav = false
            pendingSample = nil
        }
        engine.cancelWarmup(clearActiveSession: true)
    }

    /// 用户主动取消本趟导航的沿途预热：当前导航内（含偏航与后续骑行推进）绝不复活，直到下一次新导航。
    public func handleUserCancelledWarmup() {
        stateLock.withLock {
            userCancelledForCurrentNav = true
            pendingSample = nil
        }
        engine.cancelWarmup(clearActiveSession: true)
    }

    /// 删除离线包时调用：仅当删除的是当前选中包（或包切换了）才清理当前预热，删除无关包绝不中断当前预热！
    public func handlePackDeleted(
        deletedPackId: String,
        newSelectedPack: LocalMBTilesPack?,
        newSelectedPackFileURL: URL?
    ) -> Bool {
        let affectedActive: Bool = stateLock.withLock {
            let wasActive = (activePack?.id == deletedPackId)
            if wasActive {
                activePack = newSelectedPack
                activePackFileURL = newSelectedPackFileURL
                pendingSample = nil
            }
            return wasActive
        }
        guard affectedActive else { return false }

        engine.clearCacheAndCancel()
        let rebuild: (route: ActiveRouteState, pack: LocalMBTilesPack?, fileURL: URL?)? = stateLock.withLock {
            guard currentProviderMode == .localMBTiles,
                  let route = activeRoute,
                  !userCancelledForCurrentNav,
                  let pack = activePack,
                  let url = activePackFileURL else {
                return nil
            }
            return (route, pack, url)
        }
        if let rebuild {
            let styleMode: MapTileStyleMode = (rebuild.route.fullScreenCoverage && rebuild.route.isLightAppearance)
                ? .originalDaylight
                : .darkCockpit
            _ = engine.startWarmup(
                route: rebuild.route.route,
                currentPositionGcj02: rebuild.route.lastPositionGcj02,
                pack: rebuild.pack,
                packFileURL: rebuild.fileURL,
                styleMode: styleMode,
                fullScreenCoverage: rebuild.route.fullScreenCoverage,
                isReroute: false
            )
        }
        return true
    }

    /// 供渲染队列逐帧调用：O(1) 合并覆写最新样本，绝不等待、绝不逐帧积压、绝不直接读写路线数组。
    public func submitRenderProgressSample(
        currentPositionGcj02: NavigationGeoPoint,
        fullScreenCoverage: Bool,
        isLightAppearance: Bool
    ) {
        let shouldSchedule: Bool = stateLock.withLock {
            guard currentProviderMode == .localMBTiles,
                  activeRoute != nil,
                  !userCancelledForCurrentNav else {
                return false
            }
            pendingSample = CoalescedRenderSample(
                positionGcj02: currentPositionGcj02,
                fullScreenCoverage: fullScreenCoverage,
                isLightAppearance: isLightAppearance,
                capturedNavEpoch: navSessionEpoch
            )
            if isDrainScheduled {
                return false
            }
            isDrainScheduled = true
            return true
        }
        if shouldSchedule {
            drainQueue.async { [weak self] in
                self?.drainCoalescedSample()
            }
        }
    }

    /// 供测试同步排空已投递样本。
    public func flushPendingSamplesForTesting() {
        drainQueue.sync {
            self.drainCoalescedSample()
        }
    }

    private func drainCoalescedSample() {
        let sampleToApply: CoalescedRenderSample? = stateLock.withLock {
            isDrainScheduled = false
            guard let sample = pendingSample else { return nil }
            pendingSample = nil
            // 陈旧样本跨会话直接丢弃，绝不复活已停止/已取消/已切源的旧会话
            guard sample.capturedNavEpoch == navSessionEpoch,
                  currentProviderMode == .localMBTiles,
                  !userCancelledForCurrentNav,
                  activeRoute != nil else {
                return nil
            }
            activeRoute?.lastPositionGcj02 = sample.positionGcj02
            activeRoute?.fullScreenCoverage = sample.fullScreenCoverage
            activeRoute?.isLightAppearance = sample.isLightAppearance
            return sample
        }
        guard let sample = sampleToApply else { return }
        let styleMode: MapTileStyleMode = (sample.fullScreenCoverage && sample.isLightAppearance)
            ? .originalDaylight
            : .darkCockpit
        if engine.updateDisplayModeIfActive(fullScreenCoverage: sample.fullScreenCoverage, styleMode: styleMode) == nil {
            _ = engine.advanceLookaheadIfNeeded(currentPositionGcj02: sample.positionGcj02)
        }
    }
}

