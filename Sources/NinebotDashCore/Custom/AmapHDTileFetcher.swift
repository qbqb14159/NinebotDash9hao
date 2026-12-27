// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

import CoreGraphics
import Foundation
import ImageIO

/// 底图数据源偏好（iOS 支持高清高德 / Apple 地图 / 原版高德静态图 / 本地 MBTiles 离线包切换）
public enum MapTileProviderMode: String, CaseIterable, Identifiable, Sendable {
    case amapHD
    case appleMaps
    case amapStatic
    case localMBTiles

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .amapHD: return "高清高德瓦片 (2x)"
        case .appleMaps: return "Apple 地图 (MapKit)"
        case .amapStatic: return "高德静态图 (原版)"
        case .localMBTiles: return "本地离线包 (MBTiles)"
        }
    }

    public var shortTitle: String {
        switch self {
        case .amapHD: return "高清高德"
        case .appleMaps: return "Apple 地图"
        case .amapStatic: return "原版静态"
        case .localMBTiles: return "本地离线"
        }
    }
}

/// 基于高德 `webrd0{1-4}` `scale=2`（512px 视网膜瓦片）的高清路网底图拼接器。
/// 输出 `sizePx * 2` 高清 CGImage（中心严格对齐 `QuantizedTileCell.centerWorldPx`），
/// 在不改上游导航坐标公式的前提下提供 2× 清晰度，且免高德静态图配额。
public final class AmapHDTileFetcher: @unchecked Sendable {
    public typealias SubTileLoader = @Sendable (
        _ x: Int,
        _ y: Int,
        _ z: Int,
        _ styleMode: MapTileStyleMode
    ) async -> CGImage?

    private let session: URLSession
    private let subTileLoader: SubTileLoader?
    private let lock = NSLock()
    private var tileCache: [String: CGImage] = [:]
    private var tileOrder: [String] = []
    private let maxTileCache = 64

    public init(session: URLSession? = nil, subTileLoader: SubTileLoader? = nil) {
        self.subTileLoader = subTileLoader
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.default
            config.timeoutIntervalForRequest = 6.0
            config.timeoutIntervalForResource = 10.0
            config.urlCache = nil
            self.session = URLSession(configuration: config)
        }
    }

    /// 按半开区间 `[minWorld, maxWorld)` 计算覆盖画布所需的全部瓦片坐标，
    /// 避免边界恰落在 256 整数倍时多取画布外的一列或一行瓦片。
    public static func coveredTileCoordinates(
        centerWorldPx: GeoCoordMath.MercatorPixel,
        zoom: Int,
        sizePx: Int
    ) -> [(tx: Int, ty: Int)] {
        guard sizePx > 0, zoom >= 0 else { return [] }
        let halfLogic = Double(sizePx) * 0.5
        let minWorldX = centerWorldPx.x - halfLogic
        let maxWorldX = centerWorldPx.x + halfLogic
        let minWorldY = centerWorldPx.y - halfLogic
        let maxWorldY = centerWorldPx.y + halfLogic

        let maxTileIndex = (1 << zoom) - 1
        let txMin = max(0, Int(floor(minWorldX / 256.0)))
        let txMax = min(maxTileIndex, Int(ceil(maxWorldX / 256.0)) - 1)
        let tyMin = max(0, Int(floor(minWorldY / 256.0)))
        let tyMax = min(maxTileIndex, Int(ceil(maxWorldY / 256.0)) - 1)
        guard txMin <= txMax, tyMin <= tyMax else { return [] }

        var coords: [(Int, Int)] = []
        coords.reserveCapacity((txMax - txMin + 1) * (tyMax - tyMin + 1))
        for ty in tyMin...tyMax {
            for tx in txMin...txMax {
                coords.append((tx, ty))
            }
        }
        return coords
    }

    /// 拉取并拼接覆盖 `cell` 的高清 2x 瓦片图，并同时返回是否真正发起了网络请求（内部子瓦片全命中内存缓存时为 false）。
    public func fetchHDTileWithNetworkFact(
        cell: GeoCoordMath.QuantizedTileCell,
        sizePx: Int,
        styleMode: MapTileStyleMode
    ) async -> (image: CGImage?, performedNetworkRequest: Bool) {
        let z = cell.zoom
        let centerX = cell.centerWorldPx.x
        let centerY = cell.centerWorldPx.y
        let halfLogic = Double(sizePx) * 0.5
        let minWorldX = centerX - halfLogic
        let minWorldY = centerY - halfLogic

        let coords = Self.coveredTileCoordinates(centerWorldPx: cell.centerWorldPx, zoom: z, sizePx: sizePx)
        guard !coords.isEmpty else { return (nil, false) }

        // 并发拉取所需瓦片并追踪是否至少有一片真正发起网络请求
        let fetched: [(Int, Int, CGImage?, Bool)] = await withTaskGroup(of: (Int, Int, CGImage?, Bool).self) { group in
            for (tx, ty) in coords {
                group.addTask { [weak self] in
                    guard let self else { return (tx, ty, nil, false) }
                    let (img, didNet) = await self.fetchSingleScale2TileWithNetworkFact(x: tx, y: ty, z: z, styleMode: styleMode)
                    return (tx, ty, img, didNet)
                }
            }
            var list: [(Int, Int, CGImage?, Bool)] = []
            for await item in group {
                list.append(item)
            }
            return list
        }

        let anyNetworkRequest = fetched.contains { $0.3 }
        let succeededTiles: [(Int, Int, CGImage)] = fetched.compactMap { item in
            guard let img = item.2 else { return nil }
            return (item.0, item.1, img)
        }

        // 必须全部覆盖瓦片成功才返回，禁止将缺片/纯色洞底图当作完整成功结果缓存
        guard succeededTiles.count == coords.count else { return (nil, anyNetworkRequest) }

        // 输出 2x 高清画布（如 512 -> 1024px，1024 -> 2048px）
        let renderScale = 2.0
        let outPx = sizePx * 2
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: outPx,
            height: outPx,
            bitsPerComponent: 8,
            bytesPerRow: outPx * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return (nil, anyNetworkRequest)
        }

        if styleMode == .darkCockpit {
            ctx.setFillColor(CGColor(red: 0.035, green: 0.05, blue: 0.08, alpha: 1.0))
        } else {
            ctx.setFillColor(CGColor(red: 0.94, green: 0.95, blue: 0.96, alpha: 1.0))
        }
        ctx.fill(CGRect(x: 0, y: 0, width: outPx, height: outPx))
        ctx.interpolationQuality = .high

        // CoreGraphics 原点在左下，Web Mercator Y 轴向下 -> 翻转 Y 对齐
        for (tx, ty, tileImg) in succeededTiles {
            let worldLeft = Double(tx) * 256.0
            let worldTop = Double(ty) * 256.0
            let drawX = (worldLeft - minWorldX) * renderScale
            let topDownY = (worldTop - minWorldY) * renderScale
            let tileDrawSize = 256.0 * renderScale
            let cgY = Double(outPx) - topDownY - tileDrawSize
            ctx.draw(tileImg, in: CGRect(x: drawX, y: cgY, width: tileDrawSize, height: tileDrawSize))
        }

        return (ctx.makeImage(), anyNetworkRequest)
    }

    /// 拉取并拼接覆盖 `cell` 的高清 2x 瓦片图（逻辑覆盖 `sizePx` 个 Web Mercator 像素，输出像素为 `sizePx * 2`）。
    public func fetchHDTile(
        cell: GeoCoordMath.QuantizedTileCell,
        sizePx: Int,
        styleMode: MapTileStyleMode
    ) async -> CGImage? {
        await fetchHDTileWithNetworkFact(cell: cell, sizePx: sizePx, styleMode: styleMode).image
    }

    private let tileErrorAggregator = CustomDiagnosticAggregator(
        module: .navTile,
        eventName: "amap_tile_fetch_errors",
        level: .warn,
        windowSec: 30.0
    )

    private func fetchSingleScale2TileWithNetworkFact(
        x: Int,
        y: Int,
        z: Int,
        styleMode: MapTileStyleMode
    ) async -> (image: CGImage?, performedNetworkRequest: Bool) {
        let key = "\(styleMode.rawValue)_\(z)_\(x)_\(y)"
        if let hit = lookupTile(key) {
            // 内部内存缓存命中：未发起真实网络请求
            return (hit, false)
        }
        if Task.isCancelled {
            return (nil, false)
        }
        if let loader = subTileLoader {
            // 注入自定义加载器时视为非内存缓存的外部拉取
            guard let img = await loader(x, y, z, styleMode) else {
                return (nil, true)
            }
            storeTile(key, image: img)
            return (img, true)
        }
        let shard = ((abs(x) + abs(y)) % 4) + 1
        guard let url = URL(string: "https://webrd0\(shard).is.autonavi.com/appmaptile?lang=zh_cn&size=1&scale=2&style=8&x=\(x)&y=\(y)&z=\(z)") else {
            return (nil, false)
        }
        var req = URLRequest(url: url)
        req.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        do {
            let (data, resp) = try await session.data(for: req)
            let statusCode = (resp as? HTTPURLResponse)?.statusCode ?? -1
            guard statusCode == 200 else {
                tileErrorAggregator.recordError(category: "http_\(statusCode)")
                return (nil, true)
            }
            guard let src = CGImageSourceCreateWithData(data as CFData, nil),
                  let raw = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
                tileErrorAggregator.recordError(category: "image_decode_failed")
                return (nil, true)
            }
            let styled: CGImage
            switch styleMode {
            case .darkCockpit:
                styled = Self.stylizeDarkCockpit(raw) ?? raw
            case .originalDaylight:
                styled = raw
            }
            storeTile(key, image: styled)
            return (styled, true)
        } catch {
            let nsErr = error as NSError
            tileErrorAggregator.recordError(category: "\(nsErr.domain)_\(nsErr.code)")
            return (nil, true)
        }
    }

    private func lookupTile(_ key: String) -> CGImage? {
        lock.withLock {
            guard let img = tileCache[key] else { return nil }
            if let idx = tileOrder.firstIndex(of: key) {
                tileOrder.remove(at: idx)
            }
            tileOrder.append(key)
            return img
        }
    }

    private func storeTile(_ key: String, image: CGImage) {
        lock.withLock {
            tileCache[key] = image
            if let idx = tileOrder.firstIndex(of: key) {
                tileOrder.remove(at: idx)
            }
            tileOrder.append(key)
            while tileOrder.count > maxTileCache {
                let oldest = tileOrder.removeFirst()
                tileCache.removeValue(forKey: oldest)
            }
        }
    }

    /// 语义级暗黑路网重着色（零 GPU 滤镜，锁屏安全，主干道/次干道/水体/绿地清晰分层）
    public static func stylizeDarkCockpit(_ image: CGImage) -> CGImage? {
        let w = image.width
        let h = image.height
        guard w > 0, h > 0 else { return image }
        let bytesPerRow = w * 4
        var buf = [UInt8](repeating: 0, count: bytesPerRow * h)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &buf,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return image }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))

        let pixelCount = w * h
        for i in 0..<pixelCount {
            let off = i * 4
            let r = Int(buf[off])
            let g = Int(buf[off + 1])
            let b = Int(buf[off + 2])
            let maxC = max(r, max(g, b))
            let minC = min(r, min(g, b))
            let sat = maxC - minC
            let lum = (r * 77 + g * 150 + b * 29) >> 8

            let nr: UInt8
            let ng: UInt8
            let nb: UInt8
            if b > r + 18 && b > 175 && sat > 18 {
                nr = 7; ng = 24; nb = 48
            } else if g > r + 10 && g >= b + 4 && lum > 150 {
                nr = 10; ng = 30; nb = 26
            } else if r > b + 28 && g > b + 12 && r > 195 {
                nr = 58; ng = 92; nb = 128
            } else if lum >= 246 && sat <= 8 {
                nr = 36; ng = 54; nb = 80
            } else if lum >= 218 && sat <= 14 {
                nr = 22; ng = 34; nb = 52
            } else if lum < 140 {
                nr = 74; ng = 94; nb = 116
            } else {
                nr = 9; ng = 14; nb = 24
            }
            buf[off] = nr
            buf[off + 1] = ng
            buf[off + 2] = nb
            buf[off + 3] = 255
        }
        return ctx.makeImage()
    }
}
