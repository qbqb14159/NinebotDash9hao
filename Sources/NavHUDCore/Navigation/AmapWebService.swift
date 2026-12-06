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
        let snapshot: MapTileSnapshot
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

    public static func buildDirectionURL(
        from originGCJ02: GeoCoordinate,
        to destinationGCJ02: GeoCoordinate,
        mode: CyclingRouteMode,
        apiKey: String,
        alternativeRouteCount: Int = 1
    ) throws -> URL {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw AmapError.emptyKey }

        let endpoint = (mode == .electrobike)
            ? "https://restapi.amap.com/v5/direction/electrobike"
            : "https://restapi.amap.com/v5/direction/bicycling"

        var items = [
            URLQueryItem(name: "key", value: key),
            URLQueryItem(name: "origin", value: originGCJ02.amapString),
            URLQueryItem(name: "destination", value: destinationGCJ02.amapString)
        ]
        let clampedAlt = max(1, min(3, alternativeRouteCount))
        if clampedAlt > 1 {
            items.append(URLQueryItem(name: "alternative_route", value: "\(clampedAlt)"))
        }
        items.append(URLQueryItem(name: "show_fields", value: "cost,polyline,navi"))

        var components = URLComponents(string: endpoint)
        components?.queryItems = items
        guard let url = components?.url else { throw AmapError.invalidURL }
        return url
    }

    /// 规划最多 3 条候选路线（用于出发前选路），若接口返回 `20000` 参数错误则自动降级为单路线重试
    public func planRouteOptions(
        from originGCJ02: GeoCoordinate,
        to destinationGCJ02: GeoCoordinate,
        destinationName: String,
        mode: CyclingRouteMode,
        apiKey: String,
        maxAlternatives: Int = 3
    ) async throws -> [NavRoute] {
        let clampedMax = max(1, min(3, maxAlternatives))
        let url = try Self.buildDirectionURL(
            from: originGCJ02,
            to: destinationGCJ02,
            mode: mode,
            apiKey: apiKey,
            alternativeRouteCount: clampedMax
        )
        do {
            let data = try await fetchData(url: url)
            return try Self.parseRoutesV5JSON(
                data,
                destinationName: destinationName,
                destination: destinationGCJ02,
                mode: mode,
                maxRoutes: clampedMax
            )
        } catch let AmapError.apiError(code, _) where code == "20000" && clampedMax > 1 {
            let fallbackURL = try Self.buildDirectionURL(
                from: originGCJ02,
                to: destinationGCJ02,
                mode: mode,
                apiKey: apiKey,
                alternativeRouteCount: 1
            )
            let data = try await fetchData(url: fallbackURL)
            return try Self.parseRoutesV5JSON(
                data,
                destinationName: destinationName,
                destination: destinationGCJ02,
                mode: mode,
                maxRoutes: clampedMax
            )
        }
    }

    public func planRoute(
        from originGCJ02: GeoCoordinate,
        to destinationGCJ02: GeoCoordinate,
        destinationName: String,
        mode: CyclingRouteMode,
        apiKey: String
    ) async throws -> NavRoute {
        let routes = try await planRouteOptions(
            from: originGCJ02,
            to: destinationGCJ02,
            destinationName: destinationName,
            mode: mode,
            apiKey: apiKey,
            maxAlternatives: 1
        )
        guard let first = routes.first else { throw AmapError.emptyRoute }
        return first
    }

    public static func parseRouteV5JSON(
        _ data: Data,
        destinationName: String,
        destination: GeoCoordinate,
        mode: CyclingRouteMode
    ) throws -> NavRoute {
        let routes = try parseRoutesV5JSON(
            data,
            destinationName: destinationName,
            destination: destination,
            mode: mode,
            maxRoutes: 1
        )
        guard let first = routes.first else { throw AmapError.emptyRoute }
        return first
    }

    public static func parseRoutesV5JSON(
        _ data: Data,
        destinationName: String,
        destination: GeoCoordinate,
        mode: CyclingRouteMode,
        maxRoutes: Int = 3
    ) throws -> [NavRoute] {
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
        try validateAmapStatus(json)

        guard let routeDict = json["route"] as? [String: Any],
              let paths = routeDict["paths"] as? [[String: Any]],
              !paths.isEmpty else {
            throw AmapError.emptyRoute
        }

        let limit = max(1, min(3, maxRoutes))
        var routes: [NavRoute] = []
        routes.reserveCapacity(min(paths.count, limit))

        for pathDict in paths {
            if routes.count >= limit { break }
            guard let parsed = parseSinglePathV5(
                pathDict,
                destinationName: destinationName,
                destination: destination,
                mode: mode
            ) else { continue }

            let isDuplicate = routes.contains { existing in
                abs(existing.totalDistanceMeters - parsed.totalDistanceMeters) < 5.0
                    && abs(existing.totalDurationSeconds - parsed.totalDurationSeconds) < 5.0
                    && existing.viaRoads == parsed.viaRoads
                    && existing.steps.count == parsed.steps.count
            }
            if !isDuplicate {
                routes.append(parsed)
            }
        }

        guard !routes.isEmpty else { throw AmapError.emptyRoute }
        return routes
    }

    private static func parseSinglePathV5(
        _ pathDict: [String: Any],
        destinationName: String,
        destination: GeoCoordinate,
        mode: CyclingRouteMode
    ) -> NavRoute? {
        let totalDistance = parseDouble(pathDict["distance"]) ?? 0
        let pathCost = pathDict["cost"] as? [String: Any]
        var totalDuration = parseDouble(pathDict["duration"])
        if totalDuration == nil {
            totalDuration = parseDouble(pathCost?["duration"])
        }
        let rawStrategy = (pathDict["strategy"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let strategyLabel = (!rawStrategy.isEmpty && !rawStrategy.allSatisfy(\.isNumber)) ? rawStrategy : ""
        let pathLights = parseDouble(pathCost?["traffic_lights"]) ?? parseDouble(pathDict["traffic_lights"])

        let rawSteps = pathDict["steps"] as? [[String: Any]] ?? []
        var steps: [NavStep] = []
        var accumulatedDuration = 0.0
        var summedStepLights = 0
        var hasStepLights = false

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

            if let stepLights = parseDouble(stepCost?["traffic_lights"]) ?? parseDouble(stepDict["traffic_lights"]) {
                summedStepLights += Int(stepLights.rounded())
                hasStepLights = true
            }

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

        guard !steps.isEmpty else { return nil }

        let resolvedLights: Int?
        if let pathLights {
            resolvedLights = max(0, Int(pathLights.rounded()))
        } else if hasStepLights {
            resolvedLights = max(0, summedStepLights)
        } else {
            resolvedLights = nil
        }

        return NavRoute(
            destinationName: destinationName,
            destination: destination,
            mode: mode,
            totalDistanceMeters: totalDistance > 0 ? totalDistance : steps.reduce(0) { $0 + $1.distanceMeters },
            totalDurationSeconds: totalDuration ?? accumulatedDuration,
            steps: steps,
            strategyLabel: strategyLabel,
            trafficLightsCount: resolvedLights
        )
    }

    // MARK: - Dark Street Map Snapshot (Web Tile Stitched & Styled to Deep Navy HUD)

    /// 计算覆盖指定画布像素范围所需的全部瓦片坐标范围（避免 2x2 拼图边缘留白）
    public static func requiredTileRange(
        centerTileX: Double,
        centerTileY: Double,
        canvasSize: Int,
        tileSize: Double = 256.0
    ) -> (xRange: ClosedRange<Int>, yRange: ClosedRange<Int>) {
        let halfCanvas = Double(canvasSize) * 0.5
        let centerPxX = centerTileX * tileSize
        let centerPxY = centerTileY * tileSize
        let minTX = Int(floor((centerPxX - halfCanvas) / tileSize))
        let maxTX = Int(floor((centerPxX + halfCanvas - 1e-6) / tileSize))
        let minTY = Int(floor((centerPxY - halfCanvas) / tileSize))
        let maxTY = Int(floor((centerPxY + halfCanvas - 1e-6) / tileSize))
        return (minTX...maxTX, minTY...maxTY)
    }

    /// 抓取当前位置附近的街景底图瓦片（暗黑模式采用语义分层深蓝着色，日光模式保留清晰原生浅色路网）。
    /// 返回的 `MapTileSnapshot` 始终携带该合成图像素中心对应的真实 `centerGCJ02` 与安全平移半径。
    public func fetchDarkStreetSnapshot(
        centerGCJ02: GeoCoordinate,
        zoom: Int = 17,
        lightMode: Bool = false
    ) async -> MapTileSnapshot? {
        let tilePos = CoordinateTransform.tileCoordinates(for: centerGCJ02, zoom: zoom)
        guard tilePos.x.isFinite, tilePos.y.isFinite else { return nil }
        let qx = (tilePos.x * (256.0 / 96.0)).safeRoundedInt()
        let qy = (tilePos.y * (256.0 / 96.0)).safeRoundedInt()
        let snapKey = "\(lightMode ? "L" : "D")_\(zoom)_\(qx)_\(qy)"
        let now = ProcessInfo.processInfo.systemUptime

        if let cached = lookupSnapshotCache(key: snapKey, now: now) {
            return cached
        }
        if isCellInCooldown(key: snapKey, now: now) {
            return nil
        }

        let canvasSize = 512
        let tileSize = 256.0
        let ranges = Self.requiredTileRange(
            centerTileX: tilePos.x,
            centerTileY: tilePos.y,
            canvasSize: canvasSize,
            tileSize: tileSize
        )
        let expectedTileCount = ranges.xRange.count * ranges.yRange.count

        var fetched: [(tx: Int, ty: Int, image: CGImage)] = []
        await withTaskGroup(of: (Int, Int, CGImage?).self) { group in
            for tx in ranges.xRange {
                for ty in ranges.yRange {
                    group.addTask { [self] in
                        let img = await self.fetchSingleTile(x: tx, y: ty, z: zoom, lightMode: lightMode)
                        return (tx, ty, img)
                    }
                }
            }
            for await (tx, ty, img) in group {
                if let img { fetched.append((tx, ty, img)) }
            }
        }

        guard !fetched.isEmpty, fetched.count * 2 >= expectedTileCount else {
            markCellFailed(key: snapKey, until: ProcessInfo.processInfo.systemUptime + 8.0)
            return nil
        }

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
            : CGColor(red: 0.03, green: 0.05, blue: 0.09, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: canvasSize, height: canvasSize))

        let centerTilePixelX = tilePos.x * tileSize
        let centerTilePixelY = tilePos.y * tileSize

        for item in fetched {
            let txPx = Double(item.tx) * tileSize
            let tyPx = Double(item.ty) * tileSize
            let drawX = Double(canvasSize) * 0.5 + (txPx - centerTilePixelX)
            let topOffset = Double(canvasSize) * 0.5 + (tyPx - centerTilePixelY)
            let drawY = Double(canvasSize) - topOffset - tileSize
            ctx.draw(item.image, in: CGRect(x: drawX, y: drawY, width: tileSize, height: tileSize))
        }

        guard let stitched = ctx.makeImage() else { return nil }
        let mpp = CoordinateTransform.metersPerPixel(latitude: centerGCJ02.latitude, zoom: zoom)
        let safePanRadiusPx = max(32.0, Double(canvasSize) * 0.5 - 176.0)
        let snapshot = MapTileSnapshot(
            image: stitched,
            centerGCJ02: centerGCJ02,
            zoom: zoom,
            metersPerPixel: mpp,
            safePanRadiusMeters: safePanRadiusPx * mpp
        )
        if fetched.count == expectedTileCount {
            storeSnapshotCache(key: snapKey, snapshot: snapshot)
        }
        return snapshot
    }

    private func lookupSnapshotCache(key: String, now: TimeInterval) -> MapTileSnapshot? {
        cacheLock.withLock {
            guard let idx = snapshotLRU.firstIndex(where: { $0.key == key }) else { return nil }
            let hit = snapshotLRU.remove(at: idx)
            snapshotLRU.append(hit)
            return hit.snapshot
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

    private func storeSnapshotCache(key: String, snapshot: MapTileSnapshot) {
        cacheLock.withLock {
            snapshotLRU.removeAll { $0.key == key }
            snapshotLRU.append(SnapshotCacheEntry(key: key, snapshot: snapshot))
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

    /// 语义级暗黑路网重着色（零 GPU 滤镜依赖，锁屏后台绝对安全）：
    /// 水体深海蓝、绿地暗墨绿、主干道/高架亮蓝灰、次干道/支路中蓝灰、地块极暗底色，清晰区分道路层级
    private func stylizeToFighterDarkMap(_ image: CGImage) -> CGImage? {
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
                // 水体 -> 深海午夜蓝
                nr = 7; ng = 24; nb = 48
            } else if g > r + 10 && g >= b + 4 && lum > 150 {
                // 公园绿地 -> 暗墨绿
                nr = 10; ng = 30; nb = 26
            } else if r > b + 28 && g > b + 12 && r > 195 {
                // 主干道 / 快速路 / 高架（浅橙黄） -> 高亮蓝灰，主路一目了然
                nr = 58; ng = 92; nb = 128
            } else if lum >= 246 && sat <= 8 {
                // 次干道 / 辅路（纯白） -> 中亮蓝灰
                nr = 36; ng = 54; nb = 80
            } else if lum >= 218 && sat <= 14 {
                // 支路 / 街巷边缘
                nr = 22; ng = 34; nb = 52
            } else if lum < 140 {
                // 路名文字 / 轮廓线 -> 柔和灰蓝，不抢青色导航线
                nr = 74; ng = 94; nb = 116
            } else {
                // 建筑与背景地块 -> 极暗黑曜蓝
                nr = 10; ng = 15; nb = 24
            }
            buf[off] = nr
            buf[off + 1] = ng
            buf[off + 2] = nb
            buf[off + 3] = 255
        }
        return ctx.makeImage() ?? image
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
