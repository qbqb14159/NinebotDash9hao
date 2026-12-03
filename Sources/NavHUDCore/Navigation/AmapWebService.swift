import CoreGraphics
import CoreImage
import Foundation
import ImageIO

public enum AmapError: LocalizedError, Sendable {
    case emptyKey
    case invalidURL
    case httpStatus(Int)
    case apiError(code: String, message: String)
    case emptyRoute
    case networkUnavailable(String)

    public var errorDescription: String? {
        switch self {
        case .emptyKey:
            return "请先在高德开放平台申请「Web服务」Key 并填入"
        case .invalidURL:
            return "高德请求地址构造失败"
        case .httpStatus(let code):
            return "高德服务响应异常（HTTP \(code)）"
        case .apiError(let code, let message):
            if code == "10001" { return "高德 Key 无效，请核对是否复制完整" }
            if code == "10009" { return "高德 Key 平台不匹配：必须选择「Web服务」平台，而非 iOS/JS 平台" }
            return "高德接口错误（\(code)）：\(message)"
        case .emptyRoute:
            return "未规划出可用骑行路线"
        case .networkUnavailable(let detail):
            return "网络暂不可用（已自动回退雷达视图）：\(detail)"
        }
    }
}

/// 高德「Web服务」轻量客户端：
/// - 无需地图 SDK，支持在连接九号无网热点时自动走蜂窝移动数据（allowsCellularAccess = true）
/// - 支持 Key 校验、地点联想（inputtips）、电动车/自行车路径规划（v5 electrobike / v5 bicycling）
/// - 支持暗黑街景底图瓦片合成（自动着色为战机深蓝暗黑街景风格，失败无缝退回雷达）
public final class AmapWebService: @unchecked Sendable {
    private struct SnapshotCacheEntry {
        let key: String
        let image: CGImage
        let metersPerPixel: Double
    }

    private let session: URLSession
    private let tileCache = NSCache<NSString, CGImage>()
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])
    private let cacheLock = NSLock()
    private var snapshotLRU: [SnapshotCacheEntry] = []
    private var failedCellCooldown: [String: TimeInterval] = [:]
    private let maxSnapshotCacheCount = 24

    public init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.allowsCellularAccess = true
            config.waitsForConnectivity = false
            config.timeoutIntervalForRequest = 8
            config.timeoutIntervalForResource = 12
            self.session = URLSession(configuration: config)
        }
        tileCache.countLimit = 64
    }

    // MARK: - Key Verification

    public func verifyKey(_ apiKey: String) async throws -> String {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw AmapError.emptyKey }
        let tips = try await searchInputTips(keywords: "天安门", nearGCJ02: nil, apiKey: key)
        return tips.isEmpty ? "Key 校验通过（Web服务可用）" : "Key 校验通过，已连通高德 Web 服务"
    }

    // MARK: - POI Input Tips

    public func searchInputTips(
        keywords: String,
        nearGCJ02: GeoCoordinate?,
        apiKey: String
    ) async throws -> [POITip] {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let query = keywords.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw AmapError.emptyKey }
        guard !query.isEmpty else { return [] }

        var components = URLComponents(string: "https://restapi.amap.com/v3/assistant/inputtips")
        var items = [
            URLQueryItem(name: "key", value: key),
            URLQueryItem(name: "keywords", value: query),
            URLQueryItem(name: "datatype", value: "all")
        ]
        if let nearGCJ02, nearGCJ02.isValid {
            items.append(URLQueryItem(name: "location", value: nearGCJ02.amapString))
        }
        components?.queryItems = items
        guard let url = components?.url else { throw AmapError.invalidURL }

        let data = try await fetchData(url: url)
        return try Self.parseInputTipsJSON(data)
    }

    public static func parseInputTipsJSON(_ data: Data) throws -> [POITip] {
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
        try validateAmapStatus(json)

        guard let tips = json["tips"] as? [[String: Any]] else { return [] }
        var result: [POITip] = []
        for (index, item) in tips.enumerated() {
            guard let name = item["name"] as? String, !name.isEmpty,
                  let locString = item["location"] as? String,
                  let coord = parseCoordinate(locString) else { continue }
            let id = (item["id"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "tip_\(index)_\(name)"
            let district = item["district"] as? String ?? ""
            let address = (item["address"] as? String) ?? ""
            result.append(POITip(id: id, name: name, district: district, address: address, location: coord))
        }
        return result
    }

    // MARK: - Electrobike / Bicycling Route Planning

    public func planRoute(
        from originGCJ02: GeoCoordinate,
        to destinationGCJ02: GeoCoordinate,
        destinationName: String,
        mode: CyclingRouteMode,
        apiKey: String
    ) async throws -> NavRoute {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw AmapError.emptyKey }

        let endpoint = (mode == .electrobike)
            ? "https://restapi.amap.com/v5/direction/electrobike"
            : "https://restapi.amap.com/v5/direction/bicycling"

        var components = URLComponents(string: endpoint)
        components?.queryItems = [
            URLQueryItem(name: "key", value: key),
            URLQueryItem(name: "origin", value: originGCJ02.amapString),
            URLQueryItem(name: "destination", value: destinationGCJ02.amapString),
            URLQueryItem(name: "show_fields", value: "cost,polyline,navi")
        ]
        guard let url = components?.url else { throw AmapError.invalidURL }

        let data = try await fetchData(url: url)
        return try Self.parseRouteV5JSON(
            data,
            destinationName: destinationName,
            destination: destinationGCJ02,
            mode: mode
        )
    }

    public static func parseRouteV5JSON(
        _ data: Data,
        destinationName: String,
        destination: GeoCoordinate,
        mode: CyclingRouteMode
    ) throws -> NavRoute {
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
        try validateAmapStatus(json)

        guard let routeDict = json["route"] as? [String: Any],
              let paths = routeDict["paths"] as? [[String: Any]],
              let firstPath = paths.first else {
            throw AmapError.emptyRoute
        }

        let totalDistance = parseDouble(firstPath["distance"]) ?? 0
        var totalDuration = parseDouble(firstPath["duration"])
        if totalDuration == nil, let cost = firstPath["cost"] as? [String: Any] {
            totalDuration = parseDouble(cost["duration"])
        }

        let rawSteps = firstPath["steps"] as? [[String: Any]] ?? []
        var steps: [NavStep] = []
        var accumulatedDuration = 0.0

        for stepDict in rawSteps {
            let instruction = stepDict["instruction"] as? String ?? "继续骑行"
            let roadName = (stepDict["road_name"] as? String ?? stepDict["road"] as? String ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let navi = stepDict["navi"] as? [String: Any]
            let action = (navi?["action"] as? String) ?? (stepDict["action"] as? String) ?? ""
            let distance = parseDouble(stepDict["step_distance"]) ?? parseDouble(stepDict["distance"]) ?? 0
            let stepCost = stepDict["cost"] as? [String: Any]
            let duration = parseDouble(stepCost?["duration"]) ?? parseDouble(stepDict["duration"]) ?? (distance / 4.8)
            accumulatedDuration += duration

            let polylineStr = stepDict["polyline"] as? String ?? ""
            let polyline = parsePolyline(polylineStr)
            let maneuver = ManeuverType.fromAmapAction(action, instruction: instruction)

            steps.append(NavStep(
                instruction: instruction,
                roadName: roadName.isEmpty ? extractRoadName(from: instruction) : roadName,
                action: action.isEmpty ? maneuver.chineseVerb : action,
                maneuver: maneuver,
                distanceMeters: distance,
                durationSeconds: duration,
                polyline: polyline
            ))
        }

        guard !steps.isEmpty else { throw AmapError.emptyRoute }

        return NavRoute(
            destinationName: destinationName,
            destination: destination,
            mode: mode,
            totalDistanceMeters: totalDistance > 0 ? totalDistance : steps.reduce(0) { $0 + $1.distanceMeters },
            totalDurationSeconds: totalDuration ?? accumulatedDuration,
            steps: steps
        )
    }

    // MARK: - Dark Street Map Snapshot (Web Tile Stitched & Styled to Deep Navy HUD)

    /// 抓取当前位置附近的街景底图瓦片（暗黑模式自动深蓝着色，日光模式保留清晰原生浅色路网）。
    public func fetchDarkStreetSnapshot(
        centerGCJ02: GeoCoordinate,
        zoom: Int = 17,
        lightMode: Bool = false
    ) async -> (image: CGImage, metersPerPixel: Double)? {
        let tilePos = CoordinateTransform.tileCoordinates(for: centerGCJ02, zoom: zoom)
        guard tilePos.x.isFinite, tilePos.y.isFinite else { return nil }
        // 网格量化（每 128px 为一格）+ 24 张 LRU 合成图缓存 + 8 秒失败冷却，消除转弯闪烁并省配额
        let qx = (tilePos.x * 2.0).safeRoundedInt()
        let qy = (tilePos.y * 2.0).safeRoundedInt()
        let snapKey = "\(lightMode ? "L" : "D")_\(zoom)_\(qx)_\(qy)"
        let now = ProcessInfo.processInfo.systemUptime

        if let cached = lookupSnapshotCache(key: snapKey, now: now) {
            return cached
        }
        if isCellInCooldown(key: snapKey, now: now) {
            return nil
        }

        let baseX = Int(floor(tilePos.x))
        let baseY = Int(floor(tilePos.y))
        let fracX = tilePos.x - Double(baseX)
        let fracY = tilePos.y - Double(baseY)

        // 加载 3x3 邻域中靠近中心的 2x2 瓦片，覆盖旋转后的导航视口
        let dxRange = fracX < 0.5 ? [-1, 0] : [0, 1]
        let dyRange = fracY < 0.5 ? [-1, 0] : [0, 1]

        var fetched: [(dx: Int, dy: Int, image: CGImage)] = []
        await withTaskGroup(of: (Int, Int, CGImage?).self) { group in
            for dx in dxRange {
                for dy in dyRange {
                    let tx = baseX + dx
                    let ty = baseY + dy
                    group.addTask { [self] in
                        let img = await self.fetchSingleTile(x: tx, y: ty, z: zoom, lightMode: lightMode)
                        return (dx, dy, img)
                    }
                }
            }
            for await (dx, dy, img) in group {
                if let img { fetched.append((dx, dy, img)) }
            }
        }

        guard !fetched.isEmpty else {
            markCellFailed(key: snapKey, until: ProcessInfo.processInfo.systemUptime + 8.0)
            return nil
        }

        // 合成为以 centerGCJ02 为中心的 360x360 正方形底图，方便 HUD 航向朝上旋转裁剪
        let canvasSize = 360
        let tileSize = 256.0
        guard let ctx = CGContext(
            data: nil,
            width: canvasSize,
            height: canvasSize,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        ctx.setFillColor(lightMode
            ? CGColor(red: 0.94, green: 0.96, blue: 0.98, alpha: 1)
            : CGColor(red: 0.02, green: 0.04, blue: 0.09, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: canvasSize, height: canvasSize))

        let centerTilePixelX = (Double(baseX) + fracX) * tileSize
        let centerTilePixelY = (Double(baseY) + fracY) * tileSize

        for item in fetched {
            let tx = Double(baseX + item.dx) * tileSize
            let ty = Double(baseY + item.dy) * tileSize
            let drawX = Double(canvasSize) * 0.5 + (tx - centerTilePixelX)
            // CoreGraphics Y 轴向上，瓦片 Y 轴向下，需要翻转绘制坐标
            let topOffset = Double(canvasSize) * 0.5 + (ty - centerTilePixelY)
            let drawY = Double(canvasSize) - topOffset - tileSize
            ctx.draw(item.image, in: CGRect(x: drawX, y: drawY, width: tileSize, height: tileSize))
        }

        guard let stitched = ctx.makeImage() else { return nil }
        let mpp = CoordinateTransform.metersPerPixel(latitude: centerGCJ02.latitude, zoom: zoom)
        storeSnapshotCache(key: snapKey, image: stitched, metersPerPixel: mpp)
        return (stitched, mpp)
    }

    private func lookupSnapshotCache(key: String, now: TimeInterval) -> (image: CGImage, metersPerPixel: Double)? {
        cacheLock.withLock {
            guard let idx = snapshotLRU.firstIndex(where: { $0.key == key }) else { return nil }
            let hit = snapshotLRU.remove(at: idx)
            snapshotLRU.append(hit)
            return (hit.image, hit.metersPerPixel)
        }
    }

    private func isCellInCooldown(key: String, now: TimeInterval) -> Bool {
        cacheLock.withLock {
            if let until = failedCellCooldown[key], now < until { return true }
            return false
        }
    }

    private func markCellFailed(key: String, until: TimeInterval) {
        cacheLock.withLock {
            failedCellCooldown[key] = until
            if failedCellCooldown.count > 64 { failedCellCooldown.removeAll(keepingCapacity: true) }
        }
    }

    private func storeSnapshotCache(key: String, image: CGImage, metersPerPixel: Double) {
        cacheLock.withLock {
            snapshotLRU.removeAll { $0.key == key }
            snapshotLRU.append(SnapshotCacheEntry(key: key, image: image, metersPerPixel: metersPerPixel))
            if snapshotLRU.count > maxSnapshotCacheCount {
                snapshotLRU.removeFirst(snapshotLRU.count - maxSnapshotCacheCount)
            }
            failedCellCooldown.removeValue(forKey: key)
        }
    }

    private func fetchSingleTile(x: Int, y: Int, z: Int, lightMode: Bool) async -> CGImage? {
        let key = "\(lightMode ? "L" : "D")_\(z)_\(x)_\(y)" as NSString
        if let cached = tileCache.object(forKey: key) {
            return cached
        }
        let shard = ((abs(x) + abs(y)) % 4) + 1
        guard let url = URL(string: "https://webrd0\(shard).is.autonavi.com/appmaptile?lang=zh_cn&size=1&scale=1&style=8&x=\(x)&y=\(y)&z=\(z)") else {
            return nil
        }
        var request = URLRequest(url: url)
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        do {
            let (data, response) = try await session.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200,
                  let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let rawImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
                return nil
            }
            let finalImage = lightMode ? rawImage : (stylizeToFighterDarkMap(rawImage) ?? rawImage)
            tileCache.setObject(finalImage, forKey: key)
            return finalImage
        } catch {
            return nil
        }
    }

    /// 将浅色标准路网瓦片转换为战机 HUD 深邃午夜蓝街景风格（低干扰高对比，衬托青色电光路线）
    private func stylizeToFighterDarkMap(_ image: CGImage) -> CGImage? {
        let input = CIImage(cgImage: image)
        guard let invert = CIFilter(name: "CIColorInvert") else { return image }
        invert.setValue(input, forKey: kCIInputImageKey)
        guard let inverted = invert.outputImage,
              let colorMatrix = CIFilter(name: "CIColorMatrix") else {
            return image
        }
        colorMatrix.setValue(inverted, forKey: kCIInputImageKey)
        // 将反转后的灰白路网压暗并染成深海蓝青色调（参考 navhud.jpg 暗黑街景质感）
        colorMatrix.setValue(CIVector(x: 0.20, y: 0.04, z: 0.04, w: 0), forKey: "inputRVector")
        colorMatrix.setValue(CIVector(x: 0.06, y: 0.28, z: 0.10, w: 0), forKey: "inputGVector")
        colorMatrix.setValue(CIVector(x: 0.10, y: 0.16, z: 0.44, w: 0), forKey: "inputBVector")
        colorMatrix.setValue(CIVector(x: 0.01, y: 0.03, z: 0.07, w: 0), forKey: "inputBiasVector")
        guard let output = colorMatrix.outputImage else { return image }
        return ciContext.createCGImage(output, from: input.extent)
    }

    // MARK: - Private Helpers

    private func fetchData(url: URL) async throws -> Data {
        do {
            let (data, response) = try await session.data(from: url)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                throw AmapError.httpStatus(http.statusCode)
            }
            return data
        } catch let error as AmapError {
            throw error
        } catch {
            throw AmapError.networkUnavailable(error.localizedDescription)
        }
    }

    private static func validateAmapStatus(_ json: [String: Any]) throws {
        let status = (json["status"] as? String) ?? String(describing: json["status"] ?? "")
        if status != "1" {
            let code = (json["infocode"] as? String) ?? "unknown"
            let info = (json["info"] as? String) ?? "请求被拒绝"
            throw AmapError.apiError(code: code, message: info)
        }
    }

    public static func parseCoordinate(_ raw: String) -> GeoCoordinate? {
        let parts = raw.split(separator: ",")
        guard parts.count == 2,
              let lng = Double(parts[0].trimmingCharacters(in: .whitespaces)),
              let lat = Double(parts[1].trimmingCharacters(in: .whitespaces)) else { return nil }
        let coord = GeoCoordinate(latitude: lat, longitude: lng)
        return coord.isValid ? coord : nil
    }

    public static func parsePolyline(_ raw: String) -> [GeoCoordinate] {
        raw.split(separator: ";").compactMap { parseCoordinate(String($0)) }
    }

    private static func parseDouble(_ value: Any?) -> Double? {
        if let num = value as? Double { return num.isFinite ? num : nil }
        if let num = value as? Int { return Double(num) }
        if let str = value as? String, let parsed = Double(str), parsed.isFinite { return parsed }
        return nil
    }

    private static func extractRoadName(from instruction: String) -> String {
        for marker in ["进入", "沿", "至"] {
            if let range = instruction.range(of: marker) {
                let tail = instruction[range.upperBound...]
                let stopChars = CharacterSet(charactersIn: "，,。 向骑行")
                if let end = tail.rangeOfCharacter(from: stopChars) {
                    let candidate = String(tail[..<end.lowerBound]).trimmingCharacters(in: .whitespaces)
                    if !candidate.isEmpty { return candidate }
                } else {
                    let candidate = String(tail).trimmingCharacters(in: .whitespaces)
                    if !candidate.isEmpty { return candidate }
                }
            }
        }
        return ""
    }
}
