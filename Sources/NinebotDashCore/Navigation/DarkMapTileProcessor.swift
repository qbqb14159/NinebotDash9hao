// Copyright (c) 2026 Fancy (zyfzsi) <https://github.com/zyfzsi/NinebotDash>
// SPDX-License-Identifier: GPL-3.0-only
// Licensed under the GNU General Public License v3.0 with additional terms under Section 7 (see NOTICE).

import CoreGraphics
import Foundation
import ImageIO

/// Visual styling mode applied to fetched Amap static map tiles.
public enum MapTileStyleMode: String, Equatable, Sendable {
    case darkCockpit
    case originalDaylight
}

/// Fetches, styles (dark cockpit or original Amap daylight), and LRU-caches quantized Amap static map tiles
/// for crisp lock-screen-safe street backdrops.
public final class DarkMapTileProcessor {
    public struct CachedTile {
        public let cell: GeoCoordMath.QuantizedTileCell
        public let image: CGImage
        public let token: Int
        public let tileSizePx: Int
        public let styleMode: MapTileStyleMode
    }

    public static let tileZoom = 16
    public static let tileSizePx = 512
    public static let fullScreenTileSizePx = 1024
    public static let gridStepPx = 128.0
    public static let fullScreenGridStepPx = 192.0
    private static let maxCachedTiles = 24
    private static let maxFailedCells = 64
    private static let maxConcurrentFetches = 2

    /// 富语义自定义底图返回结果：携带缺图原因、部分缺图子瓦片数与是否真正发起了可证实的网络请求（默认 false，来源不明按未验证处理）。
    public enum CustomTileFetchResult: Sendable {
        case hit(image: CGImage, partialMissingSubTiles: Int = 0, performedRealNetworkRequest: Bool = false)
        case missing(reason: String?, performedRealNetworkRequest: Bool = false)
    }

    /// 不可变底图源配置快照：在锁内原子切换并换代，预留任务绑定创建时的快照，杜绝切源竞态。
    public struct TileProviderConfiguration: Sendable {
        public let customTileFetcher: CustomTileFetcher?
        public let richCustomTileFetcher: RichCustomTileFetcher?
        public let allowKeylessCustomTile: Bool
        public let disallowOnlineStaticFallback: Bool
        public let isOfflineSource: Bool

        public init(
            customTileFetcher: CustomTileFetcher? = nil,
            richCustomTileFetcher: RichCustomTileFetcher? = nil,
            allowKeylessCustomTile: Bool = false,
            disallowOnlineStaticFallback: Bool = false,
            isOfflineSource: Bool = false
        ) {
            self.customTileFetcher = customTileFetcher
            self.richCustomTileFetcher = richCustomTileFetcher
            self.allowKeylessCustomTile = allowKeylessCustomTile
            self.disallowOnlineStaticFallback = disallowOnlineStaticFallback
            self.isOfflineSource = isOfflineSource
        }

        public var hasCustomFetcher: Bool {
            richCustomTileFetcher != nil || customTileFetcher != nil
        }
    }

    private struct InFlightRequest {
        let requestID: UInt64
        var task: Task<Void, Never>?
    }

    private struct ReservedFetch {
        let cacheKey: String
        let cell: GeoCoordMath.QuantizedTileCell
        let generation: UInt64
        let requestID: UInt64
        let isPrefetch: Bool
        let config: TileProviderConfiguration
        let pathEpoch: UInt64
    }

    private let lock = NSLock()
    private let client: AmapWebServiceClient
    private var cache: [String: CachedTile] = [:]
    private var lruOrder: [String] = []
    private var inFlightRequests: [String: InFlightRequest] = [:]
    private var failedCooldownUntil: [String: Double] = [:]
    private var nextToken: Int = 1
    private var nextRequestID: UInt64 = 1
    private var generation: UInt64 = 1
    private var lastApiKeyHash: Int = 0
    private var activeTile: CachedTile?
    private var consecutiveFailures: Int = 0
    private var lastSuccessUptime: Double?
    private var lastFailureUptime: Double?
    private var lastFailureCategory: String?
    private var offlineMissingCount: Int = 0
    private var prefetchOfflineMissingCount: Int = 0
    private var lastOfflineMissingReason: String?
    private var lastPartialCoverageMissingSubTiles: Int = 0
    private var providerConfig = TileProviderConfiguration()

    public var onLog: ((String) -> Void)?
    /// 失败冷却秒数（默认 20s；测试可覆盖）
    public var failureCooldownSeconds: Double = 20.0
    /// 可选自定义高清底图拉取器（高清高德 scale=2 瓦片 / iOS Apple Maps）
    public typealias CustomTileFetcher = @Sendable (
        _ cell: GeoCoordMath.QuantizedTileCell,
        _ sizePx: Int,
        _ styleMode: MapTileStyleMode
    ) async -> CGImage?
    /// 富语义自定义底图拉取器（推荐用于本地 MBTiles 离线包，携带缺图原因与部分缺图计数）。
    public typealias RichCustomTileFetcher = @Sendable (
        _ cell: GeoCoordMath.QuantizedTileCell,
        _ sizePx: Int,
        _ styleMode: MapTileStyleMode
    ) async -> CustomTileFetchResult

    public var customTileFetcher: CustomTileFetcher? {
        get { lock.withLock { providerConfig.customTileFetcher } }
        set {
            let old = lock.withLock { providerConfig }
            setProviderConfiguration(
                TileProviderConfiguration(
                    customTileFetcher: newValue,
                    richCustomTileFetcher: nil,
                    allowKeylessCustomTile: old.allowKeylessCustomTile,
                    disallowOnlineStaticFallback: old.disallowOnlineStaticFallback,
                    isOfflineSource: old.isOfflineSource
                )
            )
        }
    }

    public var allowKeylessCustomTile: Bool {
        get { lock.withLock { providerConfig.allowKeylessCustomTile } }
        set {
            let old = lock.withLock { providerConfig }
            setProviderConfiguration(
                TileProviderConfiguration(
                    customTileFetcher: old.customTileFetcher,
                    richCustomTileFetcher: old.richCustomTileFetcher,
                    allowKeylessCustomTile: newValue,
                    disallowOnlineStaticFallback: old.disallowOnlineStaticFallback,
                    isOfflineSource: old.isOfflineSource
                )
            )
        }
    }

    /// 为 true 时（如本地 MBTiles 离线模式），customTileFetcher 未命中时严禁静默回退高德在线静态图。
    public var disallowOnlineStaticFallback: Bool {
        get { lock.withLock { providerConfig.disallowOnlineStaticFallback } }
        set {
            let old = lock.withLock { providerConfig }
            setProviderConfiguration(
                TileProviderConfiguration(
                    customTileFetcher: old.customTileFetcher,
                    richCustomTileFetcher: old.richCustomTileFetcher,
                    allowKeylessCustomTile: old.allowKeylessCustomTile,
                    disallowOnlineStaticFallback: newValue,
                    isOfflineSource: newValue
                )
            )
        }
    }

    /// 原子切换底图源配置：单锁内更新配置、递增 generation、取消全部在途任务并清空旧缓存与状态。
    public func setProviderConfiguration(_ config: TileProviderConfiguration) {
        let tasksToCancel: [Task<Void, Never>] = lock.withLock {
            providerConfig = config
            generation &+= 1
            let tasks = inFlightRequests.values.compactMap(\.task)
            inFlightRequests.removeAll()
            cache.removeAll()
            lruOrder.removeAll()
            failedCooldownUntil.removeAll()
            activeTile = nil
            consecutiveFailures = 0
            offlineMissingCount = 0
            prefetchOfflineMissingCount = 0
            lastOfflineMissingReason = nil
            lastPartialCoverageMissingSubTiles = 0
            return tasks
        }
        for t in tasksToCancel {
            t.cancel()
        }
    }

    /// 可选路径代次提供器（用于把真实网络请求回执与发起时的网络路径绑定，防止跨路径污染）。
    public var networkPathEpochProvider: (@Sendable () -> UInt64)?

    /// 被动观测真实底图请求结果（供网络连通状态机使用，零额外外部探测）。
    /// `performedRealNetworkRequest`: 仅在线源真正发起网络调用时为 true；本地离线源或内存缓存命中为 false。
    public var onFetchOutcome: (@Sendable (
        _ succeeded: Bool,
        _ uptimeSec: Double,
        _ errorCategory: String?,
        _ isOfflineSource: Bool,
        _ requestPathEpoch: UInt64,
        _ performedRealNetworkRequest: Bool
    ) -> Void)?

    public var runtimeStatus: MapTileProcessorRuntimeStatus {
        lock.withLock {
            MapTileProcessorRuntimeStatus(
                memoryCachedTileCount: cache.count,
                inFlightRequestCount: inFlightRequests.count,
                cooldownCellCount: failedCooldownUntil.count,
                consecutiveFailures: consecutiveFailures,
                lastSuccessUptime: lastSuccessUptime,
                lastFailureUptime: lastFailureUptime,
                lastFailureCategory: lastFailureCategory,
                offlineMissingCount: offlineMissingCount,
                prefetchOfflineMissingCount: prefetchOfflineMissingCount,
                lastOfflineMissingReason: lastOfflineMissingReason,
                lastPartialCoverageMissingSubTiles: lastPartialCoverageMissingSubTiles
            )
        }
    }

    internal var inFlightCountForTesting: Int {
        lock.withLock { inFlightRequests.count }
    }

    public init(client: AmapWebServiceClient = AmapWebServiceClient()) {
        self.client = client
    }

    public func clearCache() {
        let tasksToCancel: [Task<Void, Never>] = lock.withLock {
            generation &+= 1
            let tasks = inFlightRequests.values.compactMap(\.task)
            inFlightRequests.removeAll()
            cache.removeAll()
            lruOrder.removeAll()
            failedCooldownUntil.removeAll()
            activeTile = nil
            consecutiveFailures = 0
            offlineMissingCount = 0
            prefetchOfflineMissingCount = 0
            lastOfflineMissingReason = nil
            lastPartialCoverageMissingSubTiles = 0
            return tasks
        }
        for t in tasksToCancel {
            t.cancel()
        }
    }

    /// Returns whether this processor can resolve tiles for the given Amap API key
    /// (either via a non-empty API key or via a keyless custom tile fetcher).
    public func canResolveTiles(apiKey: String) -> Bool {
        let cfg = lock.withLock { providerConfig }
        if cfg.allowKeylessCustomTile && cfg.hasCustomFetcher {
            return true
        }
        if cfg.disallowOnlineStaticFallback {
            return false
        }
        let cleanKey = AmapWebServiceClient.normalizedKey(apiKey)
        return !cleanKey.isEmpty
    }

    private func makeCacheKey(
        cell: GeoCoordMath.QuantizedTileCell,
        styleMode: MapTileStyleMode,
        reqSizePx: Int,
        fullScreenCoverage: Bool
    ) -> String {
        (styleMode == .darkCockpit && !fullScreenCoverage)
            ? cell.cacheKey
            : "\(styleMode.rawValue)_\(reqSizePx)_\(cell.cacheKey)"
    }

    /// 当骑手接近当前网格边缘（超过半格的 50%）时，计算应提前预取的相邻目标网格。
    private func adjacentPrefetchCell(
        for riderWorld: GeoCoordMath.MercatorPixel,
        currentCell: GeoCoordMath.QuantizedTileCell,
        gridStepPx: Double
    ) -> GeoCoordMath.QuantizedTileCell? {
        let dx = riderWorld.x - currentCell.centerWorldPx.x
        let dy = riderWorld.y - currentCell.centerWorldPx.y
        let triggerPx = gridStepPx * 0.25
        guard abs(dx) >= triggerPx || abs(dy) >= triggerPx else { return nil }

        let nextX: Double
        let nextY: Double
        if abs(dx) >= abs(dy) {
            nextX = currentCell.centerWorldPx.x + (dx >= 0 ? gridStepPx : -gridStepPx)
            nextY = currentCell.centerWorldPx.y
        } else {
            nextX = currentCell.centerWorldPx.x
            nextY = currentCell.centerWorldPx.y + (dy >= 0 ? gridStepPx : -gridStepPx)
        }
        let nextGeo = GeoCoordMath.worldPxToLatLng(
            GeoCoordMath.MercatorPixel(x: nextX, y: nextY),
            zoom: currentCell.zoom
        )
        let candidate = GeoCoordMath.quantizedTileCell(
            for: nextGeo,
            zoom: currentCell.zoom,
            gridStepPx: gridStepPx
        )
        return candidate.cacheKey == currentCell.cacheKey ? nil : candidate
    }

    /// Returns the best currently cached tile covering `gcjPoint` (and triggers a generation-scoped async fetch/prefetch if needed).
    public func resolveTile(
        for gcjPoint: NavigationGeoPoint,
        apiKey: String,
        enabled: Bool,
        uptime: Double,
        styleMode: MapTileStyleMode = .darkCockpit,
        fullScreenCoverage: Bool = false,
        effectiveScale: Double = 0.65
    ) -> CachedTile? {
        guard enabled, canResolveTiles(apiKey: apiKey) else {
            return nil
        }
        let cleanKey = AmapWebServiceClient.normalizedKey(apiKey)

        let reqSizePx = fullScreenCoverage ? Self.fullScreenTileSizePx : Self.tileSizePx
        let reqGridStep = fullScreenCoverage ? Self.fullScreenGridStepPx : Self.gridStepPx
        let targetCell = GeoCoordMath.quantizedTileCell(
            for: gcjPoint,
            zoom: Self.tileZoom,
            gridStepPx: reqGridStep
        )
        let key = makeCacheKey(
            cell: targetCell,
            styleMode: styleMode,
            reqSizePx: reqSizePx,
            fullScreenCoverage: fullScreenCoverage
        )
        let keyHash = cleanKey.hashValue
        // 与 CyclingNavigationEngine.computeTileProjection 使用完全一致的安全投影偏移公式，不放宽裁切限制
        let holdReachPx = CyclingNavigationEngine.maxSafeTileOffsetPx(
            tileSizePx: reqSizePx,
            effectiveScale: effectiveScale
        )
        let riderWorld = GeoCoordMath.latLngToWorldPx(gcjPoint, zoom: Self.tileZoom)

        var reservedFetches: [ReservedFetch] = []
        var cancelledOldTasks: [Task<Void, Never>] = []
        let bestCached: CachedTile? = lock.withLock {
            if lastApiKeyHash != 0 && lastApiKeyHash != keyHash {
                generation &+= 1
                cancelledOldTasks = inFlightRequests.values.compactMap(\.task)
                inFlightRequests.removeAll()
                cache.removeAll()
                lruOrder.removeAll()
                failedCooldownUntil.removeAll()
                activeTile = nil
            }
            lastApiKeyHash = keyHash

            func reserveIfEligible(
                cacheKey: String,
                cell: GeoCoordMath.QuantizedTileCell,
                isPrefetch: Bool
            ) {
                guard cache[cacheKey] == nil else { return }
                let cooldownUntil = failedCooldownUntil[cacheKey] ?? 0.0
                guard inFlightRequests[cacheKey] == nil,
                      inFlightRequests.count < Self.maxConcurrentFetches,
                      uptime >= cooldownUntil else {
                    return
                }
                let reqID = nextRequestID
                nextRequestID &+= 1
                inFlightRequests[cacheKey] = InFlightRequest(requestID: reqID, task: nil)
                let epoch = networkPathEpochProvider?() ?? 0
                reservedFetches.append(
                    ReservedFetch(
                        cacheKey: cacheKey,
                        cell: cell,
                        generation: generation,
                        requestID: reqID,
                        isPrefetch: isPrefetch,
                        config: providerConfig,
                        pathEpoch: epoch
                    )
                )
            }

            if let hit = cache[key] {
                touchLRULocked(key)
                activeTile = hit
                if let nextCell = adjacentPrefetchCell(for: riderWorld, currentCell: targetCell, gridStepPx: reqGridStep) {
                    let nextKey = makeCacheKey(
                        cell: nextCell,
                        styleMode: styleMode,
                        reqSizePx: reqSizePx,
                        fullScreenCoverage: fullScreenCoverage
                    )
                    reserveIfEligible(cacheKey: nextKey, cell: nextCell, isPrefetch: true)
                }
                return hit
            }

            reserveIfEligible(cacheKey: key, cell: targetCell, isPrefetch: false)

            // Keep showing previously cached matching-style tile only while rider stays safely within HUD projection bounds
            if let prev = activeTile, prev.styleMode == styleMode, prev.tileSizePx == reqSizePx {
                let prevWorld = GeoCoordMath.latLngToWorldPx(gcjPoint, zoom: prev.cell.zoom)
                let dx = abs(prevWorld.x - prev.cell.centerWorldPx.x)
                let dy = abs(prevWorld.y - prev.cell.centerWorldPx.y)
                if dx <= holdReachPx && dy <= holdReachPx {
                    return prev
                }
            }
            return nil
        }

        for t in cancelledOldTasks {
            t.cancel()
        }

        for reserved in reservedFetches {
            let task = Task<Void, Never>.detached(priority: .utility) { [weak self] in
                guard let self else { return }
                await self.fetchAndStyleTile(
                    cacheKey: reserved.cacheKey,
                    cell: reserved.cell,
                    sizePx: reqSizePx,
                    styleMode: styleMode,
                    apiKey: cleanKey,
                    requestUptime: uptime,
                    expectedGeneration: reserved.generation,
                    requestID: reserved.requestID,
                    isPrefetch: reserved.isPrefetch,
                    boundConfig: reserved.config,
                    requestPathEpoch: reserved.pathEpoch
                )
            }
            let shouldCancelImmediately: Bool = lock.withLock {
                guard generation == reserved.generation,
                      var entry = inFlightRequests[reserved.cacheKey],
                      entry.requestID == reserved.requestID else {
                    return generation != reserved.generation
                }
                entry.task = task
                inFlightRequests[reserved.cacheKey] = entry
                return false
            }
            if shouldCancelImmediately {
                task.cancel()
            }
        }
        return bestCached
    }

    private func releaseInFlightLocked(key: String, requestID: UInt64) {
        if inFlightRequests[key]?.requestID == requestID {
            inFlightRequests.removeValue(forKey: key)
        }
    }

    private struct OfflineTileMissingError: Error {
        let reason: String
    }

    private func fetchAndStyleTile(
        cacheKey key: String,
        cell: GeoCoordMath.QuantizedTileCell,
        sizePx: Int,
        styleMode: MapTileStyleMode,
        apiKey: String,
        requestUptime: Double,
        expectedGeneration: UInt64,
        requestID: UInt64,
        isPrefetch: Bool,
        boundConfig: TileProviderConfiguration,
        requestPathEpoch: UInt64
    ) async {
        // 发起任何网络/磁盘操作前先核对代次，过期请求直接退出不发请求、不污染状态
        let stillValidBeforeFetch: Bool = lock.withLock {
            guard generation == expectedGeneration else {
                releaseInFlightLocked(key: key, requestID: requestID)
                return false
            }
            return true
        }
        guard stillValidBeforeFetch else { return }

        let noOnlineFallback = boundConfig.disallowOnlineStaticFallback
        let isOfflineSource = boundConfig.isOfflineSource || noOnlineFallback
        var performedRealNetworkRequest = false

        do {
            try Task.checkCancellation()
            let styled: CGImage
            let fromCustomFetcher: Bool
            var partialMissingSubTiles = 0

            if let richFetcher = boundConfig.richCustomTileFetcher {
                let result = await richFetcher(cell, sizePx, styleMode)
                try Task.checkCancellation()
                switch result {
                case .hit(let img, let partial, let didRealNet):
                    styled = img
                    fromCustomFetcher = true
                    partialMissingSubTiles = max(0, partial)
                    performedRealNetworkRequest = !isOfflineSource && didRealNet
                case .missing(let reason, let didRealNet):
                    performedRealNetworkRequest = !isOfflineSource && didRealNet
                    if noOnlineFallback {
                        throw OfflineTileMissingError(
                            reason: reason ?? "当前区域缺少本地离线瓦片，已降级为矢量路线（未联网）"
                        )
                    }
                    // 仅允许在线源在未过期且未禁止回退时尝试静态图回退
                    guard lock.withLock({ generation == expectedGeneration }) else {
                        throw CancellationError()
                    }
                    guard !apiKey.isEmpty else {
                        throw AmapNavigationError.invalidResponse
                    }
                    performedRealNetworkRequest = true
                    let data = try await client.fetchStaticMapPNG(
                        key: apiKey,
                        centerGcj02: cell.center,
                        zoom: cell.zoom,
                        sizePx: sizePx
                    )
                    try Task.checkCancellation()
                    let decoded: CGImage?
                    switch styleMode {
                    case .darkCockpit:
                        decoded = Self.decodeAndDarkStyle(pngData: data)
                    case .originalDaylight:
                        decoded = Self.decodeOriginalDaylight(pngData: data)
                    }
                    guard let img = decoded else {
                        throw AmapNavigationError.invalidResponse
                    }
                    styled = img
                    fromCustomFetcher = false
                }
            } else if let customFetcher = boundConfig.customTileFetcher {
                // 旧版简单闭包无法区分内部缓存命中与真实联网，来源不明一律按 performedRealNetworkRequest = false 处理
                if let customImg = await customFetcher(cell, sizePx, styleMode) {
                    styled = customImg
                    fromCustomFetcher = true
                } else if noOnlineFallback {
                    throw OfflineTileMissingError(reason: "当前区域缺少本地离线瓦片，已降级为矢量路线（未联网）")
                } else {
                    guard lock.withLock({ generation == expectedGeneration }) else {
                        throw CancellationError()
                    }
                    guard !apiKey.isEmpty else {
                        throw AmapNavigationError.invalidResponse
                    }
                    performedRealNetworkRequest = true
                    let data = try await client.fetchStaticMapPNG(
                        key: apiKey,
                        centerGcj02: cell.center,
                        zoom: cell.zoom,
                        sizePx: sizePx
                    )
                    try Task.checkCancellation()
                    let decoded: CGImage?
                    switch styleMode {
                    case .darkCockpit:
                        decoded = Self.decodeAndDarkStyle(pngData: data)
                    case .originalDaylight:
                        decoded = Self.decodeOriginalDaylight(pngData: data)
                    }
                    guard let img = decoded else {
                        throw AmapNavigationError.invalidResponse
                    }
                    styled = img
                    fromCustomFetcher = false
                }
            } else {
                guard !noOnlineFallback, !apiKey.isEmpty else {
                    throw noOnlineFallback
                        ? OfflineTileMissingError(reason: "尚未配置本地离线底图源（未联网）") as Error
                        : AmapNavigationError.invalidResponse
                }
                performedRealNetworkRequest = true
                let data = try await client.fetchStaticMapPNG(
                    key: apiKey,
                    centerGcj02: cell.center,
                    zoom: cell.zoom,
                    sizePx: sizePx
                )
                try Task.checkCancellation()
                let decoded: CGImage?
                switch styleMode {
                case .darkCockpit:
                    decoded = Self.decodeAndDarkStyle(pngData: data)
                case .originalDaylight:
                    decoded = Self.decodeOriginalDaylight(pngData: data)
                }
                guard let img = decoded else {
                    throw AmapNavigationError.invalidResponse
                }
                styled = img
                fromCustomFetcher = false
            }

            let outcomeCallback: (@Sendable (Bool, Double, String?, Bool, UInt64, Bool) -> Void)? = lock.withLock {
                releaseInFlightLocked(key: key, requestID: requestID)
                guard generation == expectedGeneration else { return nil }
                failedCooldownUntil.removeValue(forKey: key)
                if !isOfflineSource {
                    consecutiveFailures = 0
                }
                lastSuccessUptime = requestUptime
                lastFailureCategory = nil
                // 仅实时请求（!isPrefetch）才更新实时缺图/部分缺图状态；邻格预取成功绝不误清实时缺图提示
                if isOfflineSource && !isPrefetch {
                    lastPartialCoverageMissingSubTiles = partialMissingSubTiles
                    if partialMissingSubTiles > 0 {
                        lastOfflineMissingReason = "离线包边缘缺 \(partialMissingSubTiles) 块子瓦片，已保留中心底图（未联网）"
                    } else {
                        lastOfflineMissingReason = nil
                    }
                }
                let tok = nextToken
                nextToken += 1
                let actualTilePx = fromCustomFetcher
                    ? sizePx
                    : ((styled.width == styled.height && styled.width >= 256) ? styled.width : sizePx)
                let entry = CachedTile(cell: cell, image: styled, token: tok, tileSizePx: actualTilePx, styleMode: styleMode)
                cache[key] = entry
                touchLRULocked(key)
                evictIfNeededLocked()
                if !isPrefetch || activeTile == nil {
                    activeTile = entry
                }
                return onFetchOutcome
            }
            outcomeCallback?(true, requestUptime, nil, isOfflineSource, requestPathEpoch, performedRealNetworkRequest)
        } catch is CancellationError {
            lock.withLock {
                releaseInFlightLocked(key: key, requestID: requestID)
            }
        } catch {
            let cooldown = max(0.0, failureCooldownSeconds)
            let category: String = isOfflineSource
                ? "offline_tile_missing"
                : ((error as? AmapNavigationError)?.diagnosticCategory ?? "tile_error")
            let missingMsg = (error as? OfflineTileMissingError)?.reason
                ?? "当前区域缺少本地离线瓦片，已降级为矢量路线（未联网）"
            let (shouldLog, outcomeCallback): (Bool, (@Sendable (Bool, Double, String?, Bool, UInt64, Bool) -> Void)?) = lock.withLock {
                releaseInFlightLocked(key: key, requestID: requestID)
                guard generation == expectedGeneration else { return (false, nil) }
                failedCooldownUntil[key] = requestUptime + cooldown
                trimFailedCooldownsLocked(now: requestUptime)
                if isOfflineSource {
                    if isPrefetch {
                        prefetchOfflineMissingCount += 1
                    } else {
                        offlineMissingCount += 1
                        lastOfflineMissingReason = missingMsg
                        lastPartialCoverageMissingSubTiles = 0
                    }
                } else {
                    consecutiveFailures += 1
                }
                lastFailureUptime = requestUptime
                lastFailureCategory = category
                return (true, onFetchOutcome)
            }
            outcomeCallback?(false, requestUptime, category, isOfflineSource, requestPathEpoch, performedRealNetworkRequest)
            if shouldLog {
                if isOfflineSource {
                    onLog?("本地离线底图\(isPrefetch ? "邻格预取" : "")缺瓦片降级（cell=\(key)，未联网）")
                } else {
                    onLog?("暗黑街道底图加载降级（cell=\(key), code=\(category)）")
                }
            }
        }
    }

    private func touchLRULocked(_ key: String) {
        if let idx = lruOrder.firstIndex(of: key) {
            lruOrder.remove(at: idx)
        }
        lruOrder.append(key)
    }

    private func evictIfNeededLocked() {
        while lruOrder.count > Self.maxCachedTiles {
            let oldest = lruOrder.removeFirst()
            cache.removeValue(forKey: oldest)
        }
    }

    private func trimFailedCooldownsLocked(now: Double) {
        if failedCooldownUntil.count <= Self.maxFailedCells { return }
        failedCooldownUntil = failedCooldownUntil.filter { $0.value > now }
        while failedCooldownUntil.count > Self.maxFailedCells {
            if let earliest = failedCooldownUntil.min(by: { $0.value < $1.value })?.key {
                failedCooldownUntil.removeValue(forKey: earliest)
            } else {
                break
            }
        }
    }

    /// Eagerly decodes Amap's original daylight static map PNG into an uncompressed opaque RGB `CGImage`.
    public static func decodeOriginalDaylight(pngData: Data) -> CGImage? {
        guard let src = CGImageSourceCreateWithData(pngData as CFData, nil),
              let raw = CGImageSourceCreateImageAtIndex(src, 0, nil),
              raw.width > 0, raw.height > 0 else {
            return nil
        }
        let w = raw.width
        let h = raw.height
        let bytesPerRow = w * 4
        let cs = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.noneSkipLast.rawValue
        guard let ctx = CGContext(
            data: nil,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: cs,
            bitmapInfo: bitmapInfo
        ) else {
            return raw
        }
        ctx.draw(raw, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage() ?? raw
    }

    /// Converts Amap's daylight static map PNG into a sleek high-contrast dark cockpit street map.
    /// Pure CoreGraphics CPU pass (~4 ms for 512x512).
    public static func decodeAndDarkStyle(pngData: Data) -> CGImage? {
        guard let src = CGImageSourceCreateWithData(pngData as CFData, nil),
              let raw = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
            return nil
        }
        let w = raw.width
        let h = raw.height
        guard w > 0, h > 0 else { return nil }

        let bytesPerRow = w * 4
        var pixels = [UInt8](repeating: 0, count: bytesPerRow * h)
        let cs = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue

        guard let ctx = CGContext(
            data: &pixels,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: cs,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }
        ctx.draw(raw, in: CGRect(x: 0, y: 0, width: w, height: h))

        let count = w * h
        for i in 0..<count {
            let off = i * 4
            let r = Int(pixels[off])
            let g = Int(pixels[off + 1])
            let b = Int(pixels[off + 2])

            let (nr, ng, nb) = transformDaylightMapPixel(r: r, g: g, b: b)
            pixels[off] = nr
            pixels[off + 1] = ng
            pixels[off + 2] = nb
            pixels[off + 3] = 255
        }

        return ctx.makeImage()
    }

    /// Deterministic daylight-to-dark-cockpit pixel shader shared algorithmically with Android `AndroidDarkMapTileManager`.
    public static func transformDaylightMapPixel(r: Int, g: Int, b: Int) -> (UInt8, UInt8, UInt8) {
        let maxC = max(r, max(g, b))
        let minC = min(r, min(g, b))
        let sat = maxC - minC
        let lum = (r * 77 + g * 150 + b * 29) >> 8

        if b > r + 18 && b > 175 && sat > 18 {
            return (7, 24, 48)
        }
        if g > r + 10 && g >= b + 4 && lum > 150 {
            return (10, 30, 26)
        }
        if r > b + 28 && g > b + 12 && r > 200 {
            return (54, 84, 118)
        }
        if lum >= 249 && sat <= 6 {
            return (34, 50, 74)
        }
        if lum >= 224 && sat <= 18 {
            return (9, 14, 24)
        }
        if lum >= 186 {
            let k = max(0, min(255, 245 - lum))
            let cr = min(255, 16 + (k * 3) / 5)
            let cg = min(255, 24 + (k * 4) / 5)
            let cb = min(255, 38 + k)
            return (UInt8(cr), UInt8(cg), UInt8(cb))
        }
        let inv = max(0, min(255, 215 - lum))
        let cr = min(130, 28 + inv / 3)
        let cg = min(168, 44 + (inv * 2) / 5)
        let cb = min(204, 64 + inv / 2)
        return (UInt8(cr), UInt8(cg), UInt8(cb))
    }
}
