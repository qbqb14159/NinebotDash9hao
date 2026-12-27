// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

import CoreGraphics
import Foundation
import ImageIO
import SQLite3

/// MBTiles 瓦片行号约定（MBTiles 1.3 标准默认为 TMS，也兼容显式声明 XYZ 的包）。
public enum MBTilesScheme: String, Codable, Equatable, Sendable {
    case tms
    case xyz
}

/// MBTiles 栅格瓦片编码格式（仅支持栅格格式，拒绝 PBF/MVT 矢量包）。
public enum MBTilesRasterFormat: String, Codable, Equatable, Sendable {
    case png
    case jpg
    case jpeg
    case webp

    public var displayName: String {
        switch self {
        case .png: return "PNG"
        case .jpg, .jpeg: return "JPEG"
        case .webp: return "WebP"
        }
    }

    public static func parse(_ raw: String?) -> MBTilesRasterFormat? {
        guard let raw else { return nil }
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "png": return .png
        case "jpg": return .jpg
        case "jpeg": return .jpeg
        case "webp": return .webp
        default: return nil
        }
    }
}

/// MBTiles 坐标系约定：国际标准 MBTiles 为 WGS-84 Web Mercator；支持单包切换 GCJ-02 以兼容国内自制包。
public enum MBTilesCoordinateSystem: String, Codable, CaseIterable, Equatable, Sendable {
    case wgs84WebMercator
    case gcj02WebMercator

    public var title: String {
        switch self {
        case .wgs84WebMercator: return "WGS-84（标准 MBTiles，国内自动对齐 GCJ-02）"
        case .gcj02WebMercator: return "GCJ-02（国内火星坐标系，不二次转换）"
        }
    }

    public var shortTitle: String {
        switch self {
        case .wgs84WebMercator: return "WGS-84"
        case .gcj02WebMercator: return "GCJ-02"
        }
    }
}

/// MBTiles 经纬度边界框（与包自身坐标系一致）。
public struct MBTilesBounds: Codable, Equatable, Sendable {
    public let minLon: Double
    public let minLat: Double
    public let maxLon: Double
    public let maxLat: Double

    public init(minLon: Double, minLat: Double, maxLon: Double, maxLat: Double) {
        self.minLon = minLon
        self.minLat = minLat
        self.maxLon = maxLon
        self.maxLat = maxLat
    }

    public func contains(lat: Double, lon: Double, marginDegrees: Double = 0.0) -> Bool {
        lon >= (minLon - marginDegrees)
            && lon <= (maxLon + marginDegrees)
            && lat >= (minLat - marginDegrees)
            && lat <= (maxLat + marginDegrees)
    }

    public static func parse(_ raw: String?) -> MBTilesBounds? {
        guard let raw else { return nil }
        let parts = raw
            .split(separator: ",")
            .compactMap { Double($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        guard parts.count == 4, parts.allSatisfy(\.isFinite) else { return nil }
        let (minLon, minLat, maxLon, maxLat) = (parts[0], parts[1], parts[2], parts[3])
        guard minLon >= -180.0, maxLon <= 180.0, minLon <= maxLon,
              minLat >= -85.05113, maxLat <= 85.05113, minLat <= maxLat else {
            return nil
        }
        return MBTilesBounds(minLon: minLon, minLat: minLat, maxLon: maxLon, maxLat: maxLat)
    }

    public var summaryText: String {
        String(format: "%.3f°~%.3f°N, %.3f°~%.3f°E", minLat, maxLat, minLon, maxLon)
    }
}

/// 已导入受管目录的本地 MBTiles 离线底图包元数据。
public struct LocalMBTilesPack: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public var displayName: String
    public let managedFileName: String
    public let originalFileName: String
    public let fileSizeBytes: Int64
    public let format: MBTilesRasterFormat
    public let scheme: MBTilesScheme
    public var coordinateSystem: MBTilesCoordinateSystem
    public let minZoom: Int
    public let maxZoom: Int
    public let tileCount: Int
    public let bounds: MBTilesBounds?
    public let importedAt: Date

    public init(
        id: String,
        displayName: String,
        managedFileName: String,
        originalFileName: String,
        fileSizeBytes: Int64,
        format: MBTilesRasterFormat,
        scheme: MBTilesScheme,
        coordinateSystem: MBTilesCoordinateSystem,
        minZoom: Int,
        maxZoom: Int,
        tileCount: Int,
        bounds: MBTilesBounds?,
        importedAt: Date
    ) {
        self.id = id
        self.displayName = displayName
        self.managedFileName = managedFileName
        self.originalFileName = originalFileName
        self.fileSizeBytes = fileSizeBytes
        self.format = format
        self.scheme = scheme
        self.coordinateSystem = coordinateSystem
        self.minZoom = minZoom
        self.maxZoom = maxZoom
        self.tileCount = tileCount
        self.bounds = bounds
        self.importedAt = importedAt
    }

    public var zoomRangeSummary: String {
        "z\(minZoom)–z\(maxZoom)"
    }
}

/// 本地 MBTiles 存储健康状态（严格区分空库与损坏/读错，损坏时禁止静默覆盖原清单或误删受管文件）。
public enum LocalMBTilesStorageState: Equatable, Sendable {
    case healthy
    case corrupted(detail: String)
    case readFailed(detail: String)
}

/// 本地 MBTiles 操作错误类型（面向 UI 清晰提示）。
public enum LocalMBTilesError: LocalizedError, Equatable, Sendable {
    case sourceFileNotFound
    case invalidSQLiteContainer(detail: String)
    case missingRequiredTables(detail: String)
    case unsupportedTileFormat(rawFormat: String)
    case emptyPack
    case corruptedTilePayload(detail: String)
    case tileExceedsSafetyLimit(detail: String)
    case storageQuotaExceeded(requiredBytes: Int64, quotaBytes: Int64, currentUsedBytes: Int64)
    case insufficientDiskSpace(requiredBytes: Int64, availableBytes: Int64)
    case cancelled
    case storageProtected(detail: String)
    case packNotFound(id: String)
    case ioFailed(detail: String)

    public var errorDescription: String? {
        switch self {
        case .sourceFileNotFound:
            return "未找到要导入的 MBTiles 文件，请确认文件仍在本地可用。"
        case .invalidSQLiteContainer(let detail):
            return "文件不是有效的 MBTiles（SQLite）地图包：\(detail)"
        case .missingRequiredTables(let detail):
            return "MBTiles 缺少必需的数据表或列：\(detail)"
        case .unsupportedTileFormat(let raw):
            return "暂不支持该瓦片格式（\(raw)）；仅支持 PNG / JPEG / WebP 栅格 MBTiles 包，不支持 PBF/MVT 矢量包。"
        case .emptyPack:
            return "该 MBTiles 包不包含任何可用瓦片，已拒绝导入。"
        case .corruptedTilePayload(let detail):
            return "MBTiles 内瓦片图像数据损坏或无法解码：\(detail)"
        case .tileExceedsSafetyLimit(let detail):
            return "单张瓦片超出安全内存限制，已拒绝以防内存失控：\(detail)"
        case .storageQuotaExceeded(let req, let quota, let used):
            let reqMB = Double(req) / (1024.0 * 1024.0)
            let freeQuotaMB = Double(max(0, quota - used)) / (1024.0 * 1024.0)
            return String(format: "超出离线地图容量上限：当前包需 %.1f MB，剩余配额仅 %.1f MB，请先清理旧包或残留文件。", reqMB, freeQuotaMB)
        case .insufficientDiskSpace(let req, let avail):
            let reqMB = Double(req) / (1024.0 * 1024.0)
            let availMB = Double(max(0, avail)) / (1024.0 * 1024.0)
            return String(format: "设备可用存储空间不足：导入至少需 %.1f MB（含安全余量），当前仅剩 %.1f MB。", reqMB, availMB)
        case .cancelled:
            return "已取消导入，临时文件已清理，原始地图包未受影响。"
        case .storageProtected(let detail):
            return "离线包索引文件处于异常保护状态，为防止覆盖已有记录已中止写入：\(detail)"
        case .packNotFound(let id):
            return "未找到指定的离线地图包（\(id)）。"
        case .ioFailed(let detail):
            return "本地离线包读写失败：\(detail)"
        }
    }
}

/// 单次离线底图瓦片解析结果（明确区分完整命中、部分缺图、缩放适配与完全缺图）。
public enum LocalMBTilesRenderResult: Sendable {
    case hit(image: CGImage, sourceZoom: Int, usedZoomFallback: Bool, partialMissingSubTiles: Int)
    case missing(reason: String)
}

/// 只读 MBTiles 校验结果。
public struct LocalMBTilesInspection: Equatable, Sendable {
    public let name: String
    public let format: MBTilesRasterFormat
    public let scheme: MBTilesScheme
    public let coordinateSystem: MBTilesCoordinateSystem
    public let minZoom: Int
    public let maxZoom: Int
    public let tileCount: Int
    public let bounds: MBTilesBounds?
}

/// 统一生产流式写入协议（无测试旁路：测试可直接注入 ENOSPC/EIO 到写入、synchronize 或 close 阶段）。
public protocol MBTilesStreamWriter: AnyObject {
    func write(_ chunk: Data) throws
    func synchronizeAndClose() throws
    func abortAndClose()
}

public protocol MBTilesStreamWriterFactory: Sendable {
    func openWriter(at url: URL) throws -> MBTilesStreamWriter
}

public final class DefaultMBTilesStreamWriter: MBTilesStreamWriter {
    private let handle: FileHandle
    private var closed = false

    public init(url: URL) throws {
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(EIO), userInfo: [NSLocalizedDescriptionKey: "无法创建受管临时文件"])
        }
        self.handle = try FileHandle(forWritingTo: url)
    }

    public func write(_ chunk: Data) throws {
        try handle.write(contentsOf: chunk)
    }

    /// 严格同步刷盘并关闭，绝不使用 `try?` 吞掉 ENOSPC 或 EIO。
    public func synchronizeAndClose() throws {
        guard !closed else { return }
        closed = true
        do {
            try handle.synchronize()
        } catch {
            try? handle.close()
            throw error
        }
        try handle.close()
    }

    public func abortAndClose() {
        guard !closed else { return }
        closed = true
        try? handle.close()
    }
}

public struct DefaultMBTilesStreamWriterFactory: MBTilesStreamWriterFactory {
    public init() {}
    public func openWriter(at url: URL) throws -> MBTilesStreamWriter {
        try DefaultMBTilesStreamWriter(url: url)
    }
}

/// 纯只读 SQLite MBTiles 解析与栅格拼接器（绝不写入或修改任何 .mbtiles 文件）。
public enum LocalMBTilesReader {
    private static let sqliteMagic = Data("SQLite format 3\0".utf8)
    /// 允许在包最大缩放不足时向上最多插值 3 级（如 z13 -> z16），超出则返回缺图提示。
    public static let maxZoomOverzoomDelta = 3
    /// 单张瓦片最大压缩体积上限（4 MiB），防止异常/恶意大瓦片导致内存峰值失控。
    public static let maxSingleTileBytes = 4 * 1024 * 1024
    /// 单张瓦片解码前最大像素宽高上限（2048 px），防止解码膨胀 OOM。
    public static let maxSingleTileDimensionPx = 2048

    /// 只读校验本地 `.mbtiles` 文件完整性、必需表与四列真实可查性、栅格格式、单瓦片安全限制与样本解码。
    public static func inspect(at fileURL: URL) -> Result<LocalMBTilesInspection, LocalMBTilesError> {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return .failure(.sourceFileNotFound)
        }
        guard let handle = try? FileHandle(forReadingFrom: fileURL) else {
            return .failure(.ioFailed(detail: "无法以只读方式打开文件"))
        }
        let header: Data
        do {
            header = try handle.read(upToCount: 16) ?? Data()
            try handle.close()
        } catch {
            try? handle.close()
            return .failure(.ioFailed(detail: error.localizedDescription))
        }
        guard header.count == 16, header == sqliteMagic else {
            return .failure(.invalidSQLiteContainer(detail: "文件头不符合 SQLite3 规范或文件已损坏"))
        }

        var db: OpaquePointer?
        let openRC = sqlite3_open_v2(fileURL.path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil)
        guard openRC == SQLITE_OK, let db else {
            let msg = db.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "rc=\(openRC)"
            if let db { sqlite3_close(db) }
            return .failure(.invalidSQLiteContainer(detail: msg))
        }
        defer { sqlite3_close(db) }

        // 1. 检查 tiles 表/视图存在
        let tables = queryObjectNames(db: db)
        guard tables.contains("tiles") else {
            return .failure(.missingRequiredTables(detail: "缺少 tiles 表或视图"))
        }

        // 2. 读取 metadata（如存在）
        let metadata: [String: String] = tables.contains("metadata") ? queryMetadata(db: db) : [:]
        let rawFormat = metadata["format"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !rawFormat.isEmpty {
            let lower = rawFormat.lowercased()
            if lower == "pbf" || lower == "mvt" || lower == "vector" {
                return .failure(.unsupportedTileFormat(rawFormat: rawFormat))
            }
            if MBTilesRasterFormat.parse(lower) == nil {
                return .failure(.unsupportedTileFormat(rawFormat: rawFormat))
            }
        }

        // 3. 校验真实瓦片查询四列（zoom_level / tile_column / tile_row / tile_data）均存在且可查
        guard verifyTilesSchemaColumns(db: db) else {
            return .failure(.missingRequiredTables(detail: "tiles 缺少 zoom_level / tile_column / tile_row / tile_data 必需列"))
        }

        // 4. 统计实际瓦片数量、缩放范围与最大瓦片体积
        guard let stats = queryTileStats(db: db) else {
            return .failure(.invalidSQLiteContainer(detail: "tiles 表结构无效或数据库已损坏"))
        }
        guard stats.count > 0 else {
            return .failure(.emptyPack)
        }
        if stats.maxTileBytes > maxSingleTileBytes {
            return .failure(
                .tileExceedsSafetyLimit(
                    detail: "包内最大单瓦片体积 \(stats.maxTileBytes) 字节超过上限 \(maxSingleTileBytes) 字节"
                )
            )
        }

        // 5. 按真实渲染查询路径抽样读取一条瓦片并校验尺寸与栅格解码
        guard let sample = querySampleTileRecord(db: db), !sample.data.isEmpty else {
            return .failure(.corruptedTilePayload(detail: "未能通过四列查询读取到有效瓦片数据"))
        }
        if sample.data.count > maxSingleTileBytes {
            return .failure(.tileExceedsSafetyLimit(detail: "样本瓦片体积超限（\(sample.data.count) 字节）"))
        }
        let detectedFormat = detectRasterFormat(from: sample.data)
        guard let resolvedFormat = MBTilesRasterFormat.parse(rawFormat) ?? detectedFormat else {
            let tag = rawFormat.isEmpty ? "非栅格/未知格式" : rawFormat
            return .failure(.unsupportedTileFormat(rawFormat: tag))
        }
        switch decodeSafeCGImage(from: sample.data) {
        case .success:
            break
        case .failure(let err):
            return .failure(err)
        }

        // 6. 用样本的实际 (z, col, row) 再做一次与 renderTile 同构的条件点查验证
        guard verifyPointLookup(db: db, zoom: sample.zoom, col: sample.col, row: sample.row) else {
            return .failure(.invalidSQLiteContainer(detail: "tiles 索引点查验证失败"))
        }

        let scheme: MBTilesScheme = (metadata["scheme"]?.lowercased() == "xyz") ? .xyz : .tms
        let crsRaw = (metadata["crs"] ?? metadata["coord_system"] ?? metadata["coordinate_system"] ?? "").lowercased()
        let crs: MBTilesCoordinateSystem = crsRaw.contains("gcj") ? .gcj02WebMercator : .wgs84WebMercator

        let metaMinZoom = metadata["minzoom"].flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        let metaMaxZoom = metadata["maxzoom"].flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        let minZoom = max(0, min(stats.minZoom, metaMinZoom ?? stats.minZoom))
        let maxZoom = max(minZoom, max(stats.maxZoom, metaMaxZoom ?? stats.maxZoom))
        let bounds = MBTilesBounds.parse(metadata["bounds"])
        let nameCandidate = metadata["name"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let resolvedName = nameCandidate.isEmpty
            ? fileURL.deletingPathExtension().lastPathComponent
            : nameCandidate

        return .success(
            LocalMBTilesInspection(
                name: resolvedName,
                format: resolvedFormat,
                scheme: scheme,
                coordinateSystem: crs,
                minZoom: minZoom,
                maxZoom: maxZoom,
                tileCount: stats.count,
                bounds: bounds
            )
        )
    }

    /// 将 GCJ-02 投屏网格 `cell` 映射到包坐标系，按 TMS/XYZ 读取本地 MBTiles 瓦片并拼接成对齐 `cell.center` 的栅格底图。
    /// 纯本地只读，零网络请求。
    public static func renderTile(
        from fileURL: URL,
        pack: LocalMBTilesPack,
        cell: GeoCoordMath.QuantizedTileCell,
        sizePx: Int,
        styleMode: MapTileStyleMode
    ) -> LocalMBTilesRenderResult {
        guard sizePx > 0 else {
            return .missing(reason: "无效底图尺寸")
        }
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return .missing(reason: "离线包文件不存在或已被清理")
        }

        let targetZoom = cell.zoom
        let sampleZoom: Int
        let usedZoomFallback: Bool
        if targetZoom >= pack.minZoom && targetZoom <= pack.maxZoom {
            sampleZoom = targetZoom
            usedZoomFallback = false
        } else if targetZoom > pack.maxZoom && (targetZoom - pack.maxZoom) <= maxZoomOverzoomDelta {
            sampleZoom = pack.maxZoom
            usedZoomFallback = true
        } else {
            return .missing(
                reason: "当前投屏缩放 z\(targetZoom) 超出离线包范围（\(pack.zoomRangeSummary)），已降级为矢量路线（未联网）"
            )
        }

        let sampleCenter: NavigationGeoPoint = {
            switch pack.coordinateSystem {
            case .gcj02WebMercator:
                return cell.center
            case .wgs84WebMercator:
                if GeoCoordMath.isOutOfChina(lat: cell.center.latitude, lng: cell.center.longitude) {
                    return cell.center
                }
                return GeoCoordMath.gcj02ToWgs84(cell.center)
            }
        }()

        if let bounds = pack.bounds,
           !bounds.contains(lat: sampleCenter.latitude, lon: sampleCenter.longitude, marginDegrees: 0.05) {
            return .missing(reason: "当前位置超出离线包「\(pack.displayName)」覆盖范围，已降级为矢量路线（未联网）")
        }

        let zoomDelta = targetZoom - sampleZoom
        let overzoomScale = pow(2.0, Double(zoomDelta))
        let sampleSpanPx = Double(sizePx) / overzoomScale
        let sampleCenterWorldPx = GeoCoordMath.latLngToWorldPx(sampleCenter, zoom: sampleZoom)

        let halfSpan = sampleSpanPx * 0.5
        let minWorldX = sampleCenterWorldPx.x - halfSpan
        let maxWorldX = sampleCenterWorldPx.x + halfSpan
        let minWorldY = sampleCenterWorldPx.y - halfSpan
        let maxWorldY = sampleCenterWorldPx.y + halfSpan

        let maxTileIdx = (1 << sampleZoom) - 1
        let txMin = max(0, Int(floor(minWorldX / 256.0)))
        let txMax = min(maxTileIdx, Int(ceil(maxWorldX / 256.0)) - 1)
        let tyMin = max(0, Int(floor(minWorldY / 256.0)))
        let tyMax = min(maxTileIdx, Int(ceil(maxWorldY / 256.0)) - 1)
        guard txMin <= txMax, tyMin <= tyMax else {
            return .missing(reason: "当前区域瓦片坐标越界，已降级为矢量路线（未联网）")
        }

        let centerTx = max(0, min(maxTileIdx, Int(floor(sampleCenterWorldPx.x / 256.0))))
        let centerTy = max(0, min(maxTileIdx, Int(floor(sampleCenterWorldPx.y / 256.0))))

        var db: OpaquePointer?
        let openRC = sqlite3_open_v2(fileURL.path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil)
        guard openRC == SQLITE_OK, let db else {
            if let db { sqlite3_close(db) }
            return .missing(reason: "离线包只读打开失败，已降级为矢量路线（未联网）")
        }
        defer { sqlite3_close(db) }

        let sql = "SELECT tile_data FROM tiles WHERE zoom_level = ?1 AND tile_column = ?2 AND tile_row = ?3 LIMIT 1;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return .missing(reason: "离线包瓦片查询失败，已降级为矢量路线（未联网）")
        }
        defer { sqlite3_finalize(stmt) }

        var decodedTiles: [(tx: Int, ty: Int, image: CGImage)] = []
        var missingCount = 0
        var hasCenterTile = false

        for ty in tyMin...tyMax {
            for tx in txMin...txMax {
                let dbRow = Self.tileRow(xyzY: ty, zoom: sampleZoom, scheme: pack.scheme)
                sqlite3_reset(stmt)
                sqlite3_clear_bindings(stmt)
                sqlite3_bind_int(stmt, 1, Int32(sampleZoom))
                sqlite3_bind_int(stmt, 2, Int32(tx))
                sqlite3_bind_int(stmt, 3, Int32(dbRow))

                if sqlite3_step(stmt) == SQLITE_ROW,
                   let bytes = sqlite3_column_blob(stmt, 0) {
                    let count = Int(sqlite3_column_bytes(stmt, 0))
                    if count > 0, count <= maxSingleTileBytes {
                        let data = Data(bytes: bytes, count: count)
                        if case .success(let cgImg) = decodeSafeCGImage(from: data) {
                            decodedTiles.append((tx, ty, cgImg))
                            if tx == centerTx && ty == centerTy {
                                hasCenterTile = true
                            }
                            continue
                        }
                    }
                }
                missingCount += 1
            }
        }

        guard hasCenterTile, !decodedTiles.isEmpty else {
            return .missing(reason: "当前路段在离线包「\(pack.displayName)」中缺少瓦片，已降级为矢量路线（未联网）")
        }

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: sizePx,
            height: sizePx,
            bitsPerComponent: 8,
            bytesPerRow: sizePx * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return .missing(reason: "离线底图画布分配失败")
        }

        if styleMode == .darkCockpit {
            ctx.setFillColor(CGColor(red: 0.035, green: 0.05, blue: 0.08, alpha: 1.0))
        } else {
            ctx.setFillColor(CGColor(red: 0.94, green: 0.95, blue: 0.96, alpha: 1.0))
        }
        ctx.fill(CGRect(x: 0, y: 0, width: sizePx, height: sizePx))
        ctx.interpolationQuality = .high

        let scaleToCanvas = Double(sizePx) / sampleSpanPx
        for (tx, ty, tileImg) in decodedTiles {
            let worldLeft = Double(tx) * 256.0
            let worldTop = Double(ty) * 256.0
            let drawX = (worldLeft - minWorldX) * scaleToCanvas
            let topDownY = (worldTop - minWorldY) * scaleToCanvas
            let tileDrawSize = 256.0 * scaleToCanvas
            let cgY = Double(sizePx) - topDownY - tileDrawSize
            ctx.draw(tileImg, in: CGRect(x: drawX, y: cgY, width: tileDrawSize, height: tileDrawSize))
        }

        guard let composed = ctx.makeImage() else {
            return .missing(reason: "离线底图合成失败")
        }

        let finalImage: CGImage
        switch styleMode {
        case .originalDaylight:
            finalImage = composed
        case .darkCockpit:
            finalImage = AmapHDTileFetcher.stylizeDarkCockpit(composed) ?? composed
        }

        return .hit(
            image: finalImage,
            sourceZoom: sampleZoom,
            usedZoomFallback: usedZoomFallback,
            partialMissingSubTiles: missingCount
        )
    }

    public static func tileRow(xyzY: Int, zoom: Int, scheme: MBTilesScheme) -> Int {
        switch scheme {
        case .xyz:
            return xyzY
        case .tms:
            return (1 << zoom) - 1 - xyzY
        }
    }

    // MARK: - Private SQLite & Safe Image Decoding Helpers

    private static func queryObjectNames(db: OpaquePointer) -> Set<String> {
        var names: Set<String> = []
        let sql = "SELECT LOWER(name) FROM sqlite_master WHERE type IN ('table', 'view');"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return names }
        defer { sqlite3_finalize(stmt) }
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let cStr = sqlite3_column_text(stmt, 0) {
                names.insert(String(cString: cStr))
            }
        }
        return names
    }

    private static func verifyTilesSchemaColumns(db: OpaquePointer) -> Bool {
        let sql = "SELECT zoom_level, tile_column, tile_row, tile_data FROM tiles LIMIT 0;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return false
        }
        sqlite3_finalize(stmt)
        return true
    }

    private static func queryMetadata(db: OpaquePointer) -> [String: String] {
        var map: [String: String] = [:]
        let sql = "SELECT name, value FROM metadata;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return map }
        defer { sqlite3_finalize(stmt) }
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let kPtr = sqlite3_column_text(stmt, 0),
               let vPtr = sqlite3_column_text(stmt, 1) {
                let k = String(cString: kPtr).lowercased()
                let v = String(cString: vPtr)
                map[k] = v
            }
        }
        return map
    }

    private static func queryTileStats(db: OpaquePointer) -> (minZoom: Int, maxZoom: Int, count: Int, maxTileBytes: Int)? {
        let sql = "SELECT MIN(zoom_level), MAX(zoom_level), COUNT(*), COALESCE(MAX(LENGTH(tile_data)), 0) FROM tiles;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return nil }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        let count = Int(sqlite3_column_int64(stmt, 2))
        if count == 0 {
            return (0, 0, 0, 0)
        }
        let minZ = Int(sqlite3_column_int(stmt, 0))
        let maxZ = Int(sqlite3_column_int(stmt, 1))
        let maxBytes = Int(sqlite3_column_int64(stmt, 3))
        return (minZ, maxZ, count, maxBytes)
    }

    private static func querySampleTileRecord(db: OpaquePointer) -> (zoom: Int, col: Int, row: Int, data: Data)? {
        let sql = "SELECT zoom_level, tile_column, tile_row, tile_data FROM tiles WHERE tile_data IS NOT NULL LIMIT 1;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return nil }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW,
              let bytes = sqlite3_column_blob(stmt, 3) else {
            return nil
        }
        let count = Int(sqlite3_column_bytes(stmt, 3))
        guard count > 0 else { return nil }
        let z = Int(sqlite3_column_int(stmt, 0))
        let col = Int(sqlite3_column_int(stmt, 1))
        let row = Int(sqlite3_column_int(stmt, 2))
        return (z, col, row, Data(bytes: bytes, count: count))
    }

    private static func verifyPointLookup(db: OpaquePointer, zoom: Int, col: Int, row: Int) -> Bool {
        let sql = "SELECT 1 FROM tiles WHERE zoom_level = ?1 AND tile_column = ?2 AND tile_row = ?3 LIMIT 1;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return false }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int(stmt, 1, Int32(zoom))
        sqlite3_bind_int(stmt, 2, Int32(col))
        sqlite3_bind_int(stmt, 3, Int32(row))
        return sqlite3_step(stmt) == SQLITE_ROW
    }

    private static func detectRasterFormat(from data: Data) -> MBTilesRasterFormat? {
        if data.count >= 8,
           data[0] == 0x89, data[1] == 0x50, data[2] == 0x4E, data[3] == 0x47 {
            return .png
        }
        if data.count >= 3,
           data[0] == 0xFF, data[1] == 0xD8, data[2] == 0xFF {
            return .jpeg
        }
        if data.count >= 12,
           data[0] == 0x52, data[1] == 0x49, data[2] == 0x46, data[3] == 0x46,
           data[8] == 0x57, data[9] == 0x45, data[10] == 0x42, data[11] == 0x50 {
            return .webp
        }
        return nil
    }

    /// 先检查图像元数据像素宽高（不分配全尺寸像素缓冲），超限立即拒绝防 OOM，再安全解码。
    private static func decodeSafeCGImage(from data: Data) -> Result<CGImage, LocalMBTilesError> {
        guard data.count <= maxSingleTileBytes else {
            return .failure(.tileExceedsSafetyLimit(detail: "单瓦片字节数 \(data.count) 超出上限"))
        }
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else {
            return .failure(.corruptedTilePayload(detail: "无法识别瓦片图像容器"))
        }
        if let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] {
            let pw = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
            let ph = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
            if pw > maxSingleTileDimensionPx || ph > maxSingleTileDimensionPx {
                return .failure(
                    .tileExceedsSafetyLimit(
                        detail: "单瓦片尺寸 \(pw)×\(ph) 超过上限 \(maxSingleTileDimensionPx)×\(maxSingleTileDimensionPx)"
                    )
                )
            }
        }
        guard let img = CGImageSourceCreateImageAtIndex(src, 0, nil),
              img.width > 0, img.height > 0 else {
            return .failure(.corruptedTilePayload(detail: "瓦片图像解码失败"))
        }
        if img.width > maxSingleTileDimensionPx || img.height > maxSingleTileDimensionPx {
            return .failure(
                .tileExceedsSafetyLimit(
                    detail: "解码后尺寸 \(img.width)×\(img.height) 超过上限 \(maxSingleTileDimensionPx)"
                )
            )
        }
        return .success(img)
    }
}

/// 本地 MBTiles 离线包受管存储：
/// - 统一生产流式复制导入（绝不改原包，不吞 synchronize/close 错误，按实际字节校验）；
/// - 严格受管文件名/ID 白名单校验（防路径越界误删）；
/// - 可恢复受管清理（pendingDeletionFileNames + 孤儿文件扫描计入配额、支持重试清理）；
/// - 索引损坏/读错保护（绝不当空库、绝不误删正式包）。
public final class LocalMBTilesStore: @unchecked Sendable {
    public static let shared = LocalMBTilesStore()
    public static let defaultMaxTotalStorageBytes: Int64 = 2 * 1024 * 1024 * 1024 // 2 GB
    public static let defaultMinimumFreeDiskBufferBytes: Int64 = 64 * 1024 * 1024 // 64 MB

    private struct RegistryEnvelope: Codable {
        let schemaVersion: Int
        var selectedPackId: String?
        var packs: [LocalMBTilesPack]
        var pendingDeletionFileNames: [String]?
    }

    private let lock = NSLock()
    private let baseDirectory: URL
    private let packsDirectory: URL
    private let registryURL: URL
    private let fs: TripFileSystem
    private let streamWriterFactory: MBTilesStreamWriterFactory
    private let freeDiskSpaceProvider: @Sendable (URL) -> Int64?

    public var maxTotalStorageBytes: Int64
    public var minimumFreeDiskBufferBytes: Int64

    private var _storageState: LocalMBTilesStorageState = .healthy
    private var packsById: [String: LocalMBTilesPack] = [:]
    private var selectedPackIdValue: String?
    /// 尚未彻底从磁盘清理掉的受管文件（含删失败的包和强退残留孤儿），统一计入配额并支持重试清理。
    private var pendingCleanupFileNames: Set<String> = []
    /// 正在导入中的受管文件名（含 .tmp 与目标 .mbtiles），防止并发 retryPendingCleanups 误当作孤儿删除。
    private var inFlightManagedFileNames: Set<String> = []

    public init(
        directory: URL? = nil,
        fileSystem: TripFileSystem = DefaultTripFileSystem(),
        streamWriterFactory: MBTilesStreamWriterFactory = DefaultMBTilesStreamWriterFactory(),
        maxTotalStorageBytes: Int64 = LocalMBTilesStore.defaultMaxTotalStorageBytes,
        minimumFreeDiskBufferBytes: Int64 = LocalMBTilesStore.defaultMinimumFreeDiskBufferBytes,
        freeDiskSpaceProvider: (@Sendable (URL) -> Int64?)? = nil
    ) {
        let root: URL
        if let directory {
            root = directory
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            root = appSupport.appendingPathComponent("NinebotDash9hao/OfflineMaps", isDirectory: true)
        }
        self.baseDirectory = root
        self.packsDirectory = root.appendingPathComponent("MBTiles", isDirectory: true)
        self.registryURL = root.appendingPathComponent("mbtiles_registry.json")
        self.fs = fileSystem
        self.streamWriterFactory = streamWriterFactory
        self.maxTotalStorageBytes = max(1 * 1024 * 1024, maxTotalStorageBytes)
        self.minimumFreeDiskBufferBytes = max(0, minimumFreeDiskBufferBytes)
        self.freeDiskSpaceProvider = freeDiskSpaceProvider ?? { url in
            let probeURL = FileManager.default.fileExists(atPath: url.path) ? url : url.deletingLastPathComponent()
            if let values = try? probeURL.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
               let cap = values.volumeAvailableCapacityForImportantUsage {
                return cap
            }
            if let attrs = try? FileManager.default.attributesOfFileSystem(forPath: probeURL.path),
               let free = attrs[.systemFreeSize] as? NSNumber {
                return free.int64Value
            }
            return nil
        }

        loadRegistryFromDisk()
        // 仅当索引健康时扫描受管目录清理孤儿与待删残留；索引读错/损坏时绝不误删任何文件！
        if case .healthy = storageState {
            _ = retryPendingCleanups()
        }
    }

    // MARK: - Strict Managed Name & Path Validation

    public static func isValidManagedPackId(_ id: String) -> Bool {
        guard id.hasPrefix("mbt_"), id.count == 20 else { return false }
        return id.dropFirst(4).allSatisfy { ($0 >= "0" && $0 <= "9") || ($0 >= "a" && $0 <= "f") }
    }

    public static func isValidManagedFileName(_ name: String) -> Bool {
        guard !name.isEmpty, !name.contains("/"), !name.contains("\\"), !name.contains("..") else {
            return false
        }
        if name.hasSuffix(".mbtiles") {
            let stem = String(name.dropLast(".mbtiles".count))
            return isValidManagedPackId(stem)
        }
        if name.hasSuffix(".mbtiles.tmp") {
            let stem = String(name.dropLast(".mbtiles.tmp".count))
            return isValidManagedPackId(stem)
        }
        return false
    }

    private func validatedManagedURL(forFileName name: String) -> URL? {
        guard Self.isValidManagedFileName(name) else { return nil }
        let candidate = packsDirectory.appendingPathComponent(name).standardizedFileURL
        let parent = packsDirectory.standardizedFileURL
        guard candidate.deletingLastPathComponent().path == parent.path else {
            return nil
        }
        return candidate
    }

    // MARK: - Read APIs & Accurate Quota Accounting

    public var storageState: LocalMBTilesStorageState {
        lock.withLock { _storageState }
    }

    public func allPacks() -> [LocalMBTilesPack] {
        lock.withLock {
            packsById.values.sorted { lhs, rhs in
                if lhs.importedAt != rhs.importedAt { return lhs.importedAt > rhs.importedAt }
                return lhs.id < rhs.id
            }
        }
    }

    public func selectedPack() -> LocalMBTilesPack? {
        lock.withLock {
            if let sid = selectedPackIdValue, let p = packsById[sid] {
                return p
            }
            return nil
        }
    }

    public func pendingCleanupFiles() -> [String] {
        lock.withLock { Array(pendingCleanupFileNames).sorted() }
    }

    /// 计算受管目录真实磁盘占用（包含已登记包 + 未删净的孤儿/待清理受管文件），确保配额计费真实准确。
    public func totalUsedBytes() -> Int64 {
        lock.withLock {
            computeTotalUsedBytesLocked()
        }
    }

    /// 可通过重试清理释放的残留受管文件字节数。
    public func reclaimablePendingCleanupBytes() -> Int64 {
        lock.withLock {
            var total: Int64 = 0
            for name in pendingCleanupFileNames {
                if let url = validatedManagedURL(forFileName: name) {
                    total += diskFileSizeBytes(at: url)
                }
            }
            return total
        }
    }

    public func managedFileURL(for pack: LocalMBTilesPack) -> URL {
        packsDirectory.appendingPathComponent(pack.managedFileName)
    }

    public func isPackFileAvailable(_ pack: LocalMBTilesPack) -> Bool {
        guard let url = validatedManagedURL(forFileName: pack.managedFileName) else { return false }
        return fs.fileExists(at: url)
    }

    private func diskFileSizeBytes(at url: URL) -> Int64 {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let num = attrs[.size] as? NSNumber else {
            return 0
        }
        return max(0, num.int64Value)
    }

    private func computeTotalUsedBytesLocked() -> Int64 {
        var countedNames: Set<String> = []
        var total: Int64 = 0
        for pack in packsById.values {
            countedNames.insert(pack.managedFileName)
            if let url = validatedManagedURL(forFileName: pack.managedFileName), fs.fileExists(at: url) {
                total += diskFileSizeBytes(at: url)
            } else {
                total += max(0, pack.fileSizeBytes)
            }
        }
        for name in pendingCleanupFileNames where !countedNames.contains(name) {
            countedNames.insert(name)
            if let url = validatedManagedURL(forFileName: name), fs.fileExists(at: url) {
                total += diskFileSizeBytes(at: url)
            }
        }
        if let items = try? fs.contentsOfDirectory(at: packsDirectory) {
            for url in items {
                let name = url.lastPathComponent
                guard Self.isValidManagedFileName(name), !countedNames.contains(name) else { continue }
                countedNames.insert(name)
                total += diskFileSizeBytes(at: url)
            }
        }
        return total
    }

    // MARK: - Import (Unified Production Streaming Path, Zero Bypass)

    public func importPack(
        from sourceURL: URL,
        preferredDisplayName: String? = nil,
        chunkSizeBytes: Int = 256 * 1024,
        progress: ((Double) -> Void)? = nil,
        isCancelled: (() -> Bool)? = nil
    ) -> Result<LocalMBTilesPack, LocalMBTilesError> {
        let stateCheck: LocalMBTilesStorageState = lock.withLock { _storageState }
        if case .corrupted(let detail) = stateCheck {
            return .failure(.storageProtected(detail: detail))
        }
        if case .readFailed(let detail) = stateCheck {
            return .failure(.storageProtected(detail: detail))
        }

        guard FileManager.default.fileExists(atPath: sourceURL.path) else {
            return .failure(.sourceFileNotFound)
        }
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: sourceURL.path),
              let fileSizeNum = attrs[.size] as? NSNumber else {
            return .failure(.ioFailed(detail: "无法读取源地图包大小"))
        }
        let fileSize = fileSizeNum.int64Value
        guard fileSize > 0 else {
            return .failure(.invalidSQLiteContainer(detail: "文件为空（0 字节）"))
        }

        let currentUsed = totalUsedBytes()
        if currentUsed + fileSize > maxTotalStorageBytes {
            return .failure(
                .storageQuotaExceeded(
                    requiredBytes: fileSize,
                    quotaBytes: maxTotalStorageBytes,
                    currentUsedBytes: currentUsed
                )
            )
        }

        do {
            try fs.createDirectory(at: packsDirectory, fileProtection: true)
        } catch {
            return .failure(.ioFailed(detail: error.localizedDescription))
        }

        let requiredDisk = fileSize + minimumFreeDiskBufferBytes
        if let availDisk = freeDiskSpaceProvider(packsDirectory), availDisk < requiredDisk {
            return .failure(.insufficientDiskSpace(requiredBytes: requiredDisk, availableBytes: availDisk))
        }

        let packId = "mbt_\(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(16).lowercased())"
        let managedFileName = "\(packId).mbtiles"
        let tempFileName = "\(packId).mbtiles.tmp"
        guard let tempURL = validatedManagedURL(forFileName: tempFileName),
              let finalURL = validatedManagedURL(forFileName: managedFileName) else {
            return .failure(.ioFailed(detail: "受管目标路径校验失败"))
        }

        // 先登记在途受管文件名（含 .tmp 与目标 .mbtiles），防止并发 retryPendingCleanups 误当作孤儿删除
        lock.withLock {
            inFlightManagedFileNames.insert(tempFileName)
            inFlightManagedFileNames.insert(managedFileName)
        }
        defer {
            lock.withLock {
                inFlightManagedFileNames.remove(tempFileName)
                inFlightManagedFileNames.remove(managedFileName)
            }
        }

        // 锁外清理辅助：仅在未持有 lock 时调用；删除失败再持锁记入 pendingCleanupFileNames
        func cleanupFileUnlocked(_ url: URL, fileName: String) {
            if fs.fileExists(at: url) {
                do {
                    try fs.removeItem(at: url)
                } catch {
                    lock.withLock {
                        _ = pendingCleanupFileNames.insert(fileName)
                    }
                }
            }
        }

        // 锁内清理辅助：调用方已持有 lock，绝不再重入 lock（杜绝 NSLock 永久死锁）
        func cleanupFileLocked(_ url: URL, fileName: String) {
            if fs.fileExists(at: url) {
                do {
                    try fs.removeItem(at: url)
                } catch {
                    _ = pendingCleanupFileNames.insert(fileName)
                }
            }
        }

        guard let readHandle = try? FileHandle(forReadingFrom: sourceURL) else {
            return .failure(.ioFailed(detail: "无法读取源地图包（权限不足或文件不可读）"))
        }
        defer { try? readHandle.close() }

        let writer: MBTilesStreamWriter
        do {
            writer = try streamWriterFactory.openWriter(at: tempURL)
        } catch {
            return .failure(mapStreamError(error, requiredDisk: requiredDisk))
        }

        let safeChunk = max(16 * 1024, chunkSizeBytes)
        var actualWrittenBytes: Int64 = 0
        progress?(0.0)

        while true {
            if isCancelled?() == true || Task.isCancelled {
                writer.abortAndClose()
                cleanupFileUnlocked(tempURL, fileName: tempFileName)
                return .failure(.cancelled)
            }
            let chunk: Data
            do {
                chunk = try readHandle.read(upToCount: safeChunk) ?? Data()
            } catch {
                writer.abortAndClose()
                cleanupFileUnlocked(tempURL, fileName: tempFileName)
                return .failure(.ioFailed(detail: error.localizedDescription))
            }
            if chunk.isEmpty { break }
            do {
                try writer.write(chunk)
            } catch {
                writer.abortAndClose()
                cleanupFileUnlocked(tempURL, fileName: tempFileName)
                return .failure(mapStreamError(error, requiredDisk: requiredDisk))
            }
            actualWrittenBytes += Int64(chunk.count)
            progress?(min(0.85, Double(actualWrittenBytes) / Double(fileSize) * 0.85))
        }

        // 严禁吞掉 synchronize/close 错误（ENOSPC 常在 flush/close 暴露）
        do {
            try writer.synchronizeAndClose()
        } catch {
            cleanupFileUnlocked(tempURL, fileName: tempFileName)
            return .failure(mapStreamError(error, requiredDisk: requiredDisk))
        }

        // 按实际写入字节数与落盘文件大小双重校验
        let diskSizeAfterWrite = diskFileSizeBytes(at: tempURL)
        guard actualWrittenBytes == fileSize, diskSizeAfterWrite == fileSize else {
            cleanupFileUnlocked(tempURL, fileName: tempFileName)
            return .failure(.ioFailed(detail: "写入字节校验不一致（期望 \(fileSize)，实际写入 \(actualWrittenBytes)，落盘 \(diskSizeAfterWrite)）"))
        }

        if isCancelled?() == true || Task.isCancelled {
            cleanupFileUnlocked(tempURL, fileName: tempFileName)
            return .failure(.cancelled)
        }

        progress?(0.90)
        let inspection: LocalMBTilesInspection
        switch LocalMBTilesReader.inspect(at: tempURL) {
        case .success(let info):
            inspection = info
        case .failure(let err):
            cleanupFileUnlocked(tempURL, fileName: tempFileName)
            return .failure(err)
        }

        if isCancelled?() == true || Task.isCancelled {
            cleanupFileUnlocked(tempURL, fileName: tempFileName)
            return .failure(.cancelled)
        }

        do {
            try fs.moveItem(from: tempURL, to: finalURL)
        } catch {
            cleanupFileUnlocked(tempURL, fileName: tempFileName)
            return .failure(mapStreamError(error, requiredDisk: requiredDisk))
        }

        let trimmedName = preferredDisplayName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let pack = LocalMBTilesPack(
            id: packId,
            displayName: trimmedName.isEmpty ? inspection.name : trimmedName,
            managedFileName: managedFileName,
            originalFileName: sourceURL.lastPathComponent,
            fileSizeBytes: diskSizeAfterWrite,
            format: inspection.format,
            scheme: inspection.scheme,
            coordinateSystem: inspection.coordinateSystem,
            minZoom: inspection.minZoom,
            maxZoom: inspection.maxZoom,
            tileCount: inspection.tileCount,
            bounds: inspection.bounds,
            importedAt: Date()
        )

        let persistResult: Result<LocalMBTilesPack, LocalMBTilesError> = lock.withLock {
            if case .corrupted(let detail) = _storageState {
                cleanupFileLocked(finalURL, fileName: managedFileName)
                return .failure(.storageProtected(detail: detail))
            }
            if case .readFailed(let detail) = _storageState {
                cleanupFileLocked(finalURL, fileName: managedFileName)
                return .failure(.storageProtected(detail: detail))
            }
            var nextPacks = packsById
            nextPacks[pack.id] = pack
            let nextSelected = selectedPackIdValue ?? pack.id

            do {
                try persistRegistryLocked(packs: nextPacks, selectedId: nextSelected, pendingDeletions: pendingCleanupFileNames)
                packsById = nextPacks
                selectedPackIdValue = nextSelected
                return .success(pack)
            } catch {
                // 索引写盘失败：锁内直接调用 cleanupFileLocked（不重入锁），删除也失败时记入 pendingCleanupFileNames 并返回错误
                cleanupFileLocked(finalURL, fileName: managedFileName)
                return .failure(mapStreamError(error, requiredDisk: requiredDisk))
            }
        }

        if case .success = persistResult {
            progress?(1.0)
        }
        return persistResult
    }

    private func mapStreamError(_ error: Error, requiredDisk: Int64) -> LocalMBTilesError {
        let nsErr = error as NSError
        if (nsErr.domain == NSPOSIXErrorDomain && nsErr.code == Int(ENOSPC))
            || (nsErr.domain == NSCocoaErrorDomain && nsErr.code == NSFileWriteOutOfSpaceError) {
            return .insufficientDiskSpace(requiredBytes: requiredDisk, availableBytes: 0)
        }
        return .ioFailed(detail: error.localizedDescription)
    }

    // MARK: - Selection, CRS Update, Recoverable Delete & Cleanup Retry

    public func selectPack(id: String?) -> Result<Void, LocalMBTilesError> {
        lock.withLock {
            if case .corrupted(let d) = _storageState { return .failure(.storageProtected(detail: d)) }
            if case .readFailed(let d) = _storageState { return .failure(.storageProtected(detail: d)) }
            if let id, packsById[id] == nil {
                return .failure(.packNotFound(id: id))
            }
            do {
                try persistRegistryLocked(packs: packsById, selectedId: id, pendingDeletions: pendingCleanupFileNames)
                selectedPackIdValue = id
                return .success(())
            } catch {
                return .failure(.ioFailed(detail: error.localizedDescription))
            }
        }
    }

    public func updateCoordinateSystem(packId: String, crs: MBTilesCoordinateSystem) -> Result<LocalMBTilesPack, LocalMBTilesError> {
        lock.withLock {
            if case .corrupted(let d) = _storageState { return .failure(.storageProtected(detail: d)) }
            if case .readFailed(let d) = _storageState { return .failure(.storageProtected(detail: d)) }
            guard var pack = packsById[packId] else {
                return .failure(.packNotFound(id: packId))
            }
            pack.coordinateSystem = crs
            var next = packsById
            next[packId] = pack
            do {
                try persistRegistryLocked(packs: next, selectedId: selectedPackIdValue, pendingDeletions: pendingCleanupFileNames)
                packsById = next
                return .success(pack)
            } catch {
                return .failure(.ioFailed(detail: error.localizedDescription))
            }
        }
    }

    /// 可恢复删除：先将待删文件记入 `pendingDeletionFileNames` 并持久化，再删除磁盘文件；
    /// 若磁盘文件删除失败，明确保留在待清理集合中（计入配额且可重试），绝不假装释放空间。
    public func deletePack(id: String) -> Result<Void, LocalMBTilesError> {
        lock.withLock {
            if case .corrupted(let d) = _storageState { return .failure(.storageProtected(detail: d)) }
            if case .readFailed(let d) = _storageState { return .failure(.storageProtected(detail: d)) }
            guard let pack = packsById[id] else {
                return .failure(.packNotFound(id: id))
            }
            guard let fileURL = validatedManagedURL(forFileName: pack.managedFileName) else {
                return .failure(.storageProtected(detail: "受管文件名非法：\(pack.managedFileName)"))
            }

            var nextPacks = packsById
            nextPacks.removeValue(forKey: id)
            let nextSelected: String? = (selectedPackIdValue == id)
                ? nextPacks.values.sorted(by: { $0.importedAt > $1.importedAt }).first?.id
                : selectedPackIdValue
            var nextPending = pendingCleanupFileNames
            nextPending.insert(pack.managedFileName)

            do {
                try persistRegistryLocked(packs: nextPacks, selectedId: nextSelected, pendingDeletions: nextPending)
                packsById = nextPacks
                selectedPackIdValue = nextSelected
                pendingCleanupFileNames = nextPending
            } catch {
                return .failure(.ioFailed(detail: error.localizedDescription))
            }

            if fs.fileExists(at: fileURL) {
                do {
                    try fs.removeItem(at: fileURL)
                } catch {
                    return .failure(.ioFailed(detail: "已停止使用该包，但受管文件删除失败（已记入残留待清理，可重试）：\(error.localizedDescription)"))
                }
            }

            pendingCleanupFileNames.remove(pack.managedFileName)
            try? persistRegistryLocked(packs: packsById, selectedId: selectedPackIdValue, pendingDeletions: pendingCleanupFileNames)
            return .success(())
        }
    }

    public func clearAllPacks() -> Result<Void, LocalMBTilesError> {
        lock.withLock {
            if case .corrupted(let d) = _storageState { return .failure(.storageProtected(detail: d)) }
            if case .readFailed(let d) = _storageState { return .failure(.storageProtected(detail: d)) }
            let existing = Array(packsById.values)
            var nextPending = pendingCleanupFileNames
            for pack in existing where Self.isValidManagedFileName(pack.managedFileName) {
                nextPending.insert(pack.managedFileName)
            }
            do {
                try persistRegistryLocked(packs: [:], selectedId: nil, pendingDeletions: nextPending)
                packsById = [:]
                selectedPackIdValue = nil
                pendingCleanupFileNames = nextPending
            } catch {
                return .failure(.ioFailed(detail: error.localizedDescription))
            }

            let err = sweepPendingAndOrphansLocked()
            if let err {
                return .failure(err)
            }
            return .success(())
        }
    }

    /// 扫描受管目录中的未登记孤儿（如强退残留）与 `pendingCleanupFileNames` 并尝试清理；
    /// 清理失败的条目保留在 `pendingCleanupFileNames` 中计入配额并允许随时重试。
    public func retryPendingCleanups() -> Result<Int, LocalMBTilesError> {
        lock.withLock {
            if case .corrupted(let d) = _storageState { return .failure(.storageProtected(detail: d)) }
            if case .readFailed(let d) = _storageState { return .failure(.storageProtected(detail: d)) }
            let beforeCount = pendingCleanupFileNames.count
            let protectedNames = Set(packsById.values.map(\.managedFileName)).union(inFlightManagedFileNames)
            if let items = try? fs.contentsOfDirectory(at: packsDirectory) {
                for url in items {
                    let name = url.lastPathComponent
                    if Self.isValidManagedFileName(name), !protectedNames.contains(name) {
                        pendingCleanupFileNames.insert(name)
                    }
                }
            }
            let totalBeforeSweep = max(beforeCount, pendingCleanupFileNames.count)
            let err = sweepPendingAndOrphansLocked()
            let cleaned = max(0, totalBeforeSweep - pendingCleanupFileNames.count)
            if let err {
                return .failure(err)
            }
            return .success(cleaned)
        }
    }

    private func sweepPendingAndOrphansLocked() -> LocalMBTilesError? {
        var stillPending: Set<String> = []
        var firstError: Error?
        let protectedNames = Set(packsById.values.map(\.managedFileName)).union(inFlightManagedFileNames)
        for name in pendingCleanupFileNames {
            if protectedNames.contains(name) { continue }
            guard let url = validatedManagedURL(forFileName: name) else { continue }
            if fs.fileExists(at: url) {
                do {
                    try fs.removeItem(at: url)
                } catch {
                    stillPending.insert(name)
                    if firstError == nil { firstError = error }
                }
            }
        }
        pendingCleanupFileNames = stillPending
        if fs.fileExists(at: registryURL) || !packsById.isEmpty || !pendingCleanupFileNames.isEmpty {
            try? persistRegistryLocked(packs: packsById, selectedId: selectedPackIdValue, pendingDeletions: pendingCleanupFileNames)
        }
        if let firstError {
            return .ioFailed(detail: "部分残留受管文件删除失败（共 \(stillPending.count) 个，可稍后重试清理）：\(firstError.localizedDescription)")
        }
        return nil
    }

    // MARK: - Persistence Internals

    private func persistRegistryLocked(
        packs: [String: LocalMBTilesPack],
        selectedId: String?,
        pendingDeletions: Set<String>
    ) throws {
        try fs.createDirectory(at: baseDirectory, fileProtection: true)
        let sorted = packs.values.sorted { $0.id < $1.id }
        let pendingSorted = Array(pendingDeletions).sorted()
        let envelope = RegistryEnvelope(
            schemaVersion: 2,
            selectedPackId: selectedId,
            packs: sorted,
            pendingDeletionFileNames: pendingSorted.isEmpty ? nil : pendingSorted
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(envelope)
        try fs.writeAtomic(data, to: registryURL, fileProtection: true)
    }

    private static func isTrueENOENT(_ error: Error) -> Bool {
        let nsErr = error as NSError
        if nsErr.domain == NSPOSIXErrorDomain {
            return nsErr.code == Int(ENOENT)
        }
        if nsErr.domain == NSCocoaErrorDomain,
           (nsErr.code == NSFileReadNoSuchFileError || nsErr.code == NSFileNoSuchFileError) {
            if let underlying = nsErr.userInfo[NSUnderlyingErrorKey] as? NSError {
                return underlying.domain == NSPOSIXErrorDomain && underlying.code == Int(ENOENT)
            }
            return true
        }
        return false
    }

    private func loadRegistryFromDisk() {
        lock.withLock {
            // 严禁先用 fileExists == false 当空库（权限/IO 故障会导致假阴性并触发误删受管包）；
            // 直接 readData，仅确认真实 ENOENT 才视为空库。
            let data: Data
            do {
                data = try fs.readData(from: registryURL)
            } catch {
                if Self.isTrueENOENT(error) {
                    _storageState = .healthy
                    packsById = [:]
                    selectedPackIdValue = nil
                    pendingCleanupFileNames = []
                } else {
                    _storageState = .readFailed(detail: error.localizedDescription)
                    packsById = [:]
                    selectedPackIdValue = nil
                    pendingCleanupFileNames = []
                }
                return
            }
            if data.isEmpty {
                _storageState = .corrupted(detail: "索引文件为空（0 字节）")
                packsById = [:]
                selectedPackIdValue = nil
                pendingCleanupFileNames = []
                return
            }
            do {
                let decoder = JSONDecoder()
                decoder.dateDecodingStrategy = .iso8601
                let env = try decoder.decode(RegistryEnvelope.self, from: data)
                var map: [String: LocalMBTilesPack] = [:]
                for pack in env.packs {
                    guard Self.isValidManagedPackId(pack.id),
                          Self.isValidManagedFileName(pack.managedFileName),
                          pack.managedFileName == "\(pack.id).mbtiles" else {
                        _storageState = .corrupted(detail: "索引包含非法受管文件名或 ID：\(pack.managedFileName)")
                        packsById = [:]
                        selectedPackIdValue = nil
                        pendingCleanupFileNames = []
                        return
                    }
                    if map[pack.id] != nil {
                        _storageState = .corrupted(detail: "索引包含重复离线包 ID：\(pack.id)")
                        packsById = [:]
                        selectedPackIdValue = nil
                        pendingCleanupFileNames = []
                        return
                    }
                    map[pack.id] = pack
                }
                var pendingSet: Set<String> = []
                for name in env.pendingDeletionFileNames ?? [] {
                    guard Self.isValidManagedFileName(name) else {
                        _storageState = .corrupted(detail: "索引包含非法待清理文件名：\(name)")
                        packsById = [:]
                        selectedPackIdValue = nil
                        pendingCleanupFileNames = []
                        return
                    }
                    pendingSet.insert(name)
                }
                packsById = map
                pendingCleanupFileNames = pendingSet
                if let sel = env.selectedPackId, map[sel] != nil {
                    selectedPackIdValue = sel
                } else {
                    selectedPackIdValue = map.values.sorted(by: { $0.importedAt > $1.importedAt }).first?.id
                }
                _storageState = .healthy
            } catch {
                _storageState = .corrupted(detail: error.localizedDescription)
                packsById = [:]
                selectedPackIdValue = nil
                pendingCleanupFileNames = []
            }
        }
    }
}
