import CoreGraphics
import Foundation

/// 经纬度坐标（明确区分 WGS-84 与 GCJ-02）
public struct GeoCoordinate: Codable, Equatable, Hashable, Sendable {
    public var latitude: Double
    public var longitude: Double

    public init(latitude: Double, longitude: Double) {
        self.latitude = latitude
        self.longitude = longitude
    }

    public var isValid: Bool {
        latitude >= -90 && latitude <= 90 && longitude >= -180 && longitude <= 180 && !(latitude == 0 && longitude == 0)
    }

    /// 高德接口格式："lng,lat"
    public var amapString: String {
        String(format: "%.6f,%.6f", longitude, latitude)
    }
}

/// 转向动作图标类型
public enum ManeuverType: String, Codable, Equatable, Sendable {
    case straight
    case turnLeft
    case turnRight
    case slightLeft
    case slightRight
    case sharpLeft
    case sharpRight
    case uTurn
    case roundabout
    case exitRoundabout
    case destination
    case freeCruise

    public static func fromAmapAction(_ action: String, instruction: String = "") -> ManeuverType {
        let text = action.isEmpty ? instruction : action
        if text.contains("到达") || text.contains("终点") { return .destination }
        if text.contains("掉头") || text.contains("调头") { return .uTurn }
        if text.contains("驶出环岛") || text.contains("出环岛") { return .exitRoundabout }
        if text.contains("环岛") { return .roundabout }
        if text.contains("左后") { return .sharpLeft }
        if text.contains("右后") { return .sharpRight }
        if text.contains("左前") || text.contains("靠左") || text.contains("偏左") { return .slightLeft }
        if text.contains("右前") || text.contains("靠右") || text.contains("偏右") { return .slightRight }
        if text.contains("左转") || text.contains("向左") { return .turnLeft }
        if text.contains("右转") || text.contains("向右") { return .turnRight }
        return .straight
    }

    public var chineseVerb: String {
        switch self {
        case .straight: return "直行"
        case .turnLeft: return "左转"
        case .turnRight: return "右转"
        case .slightLeft: return "左前方"
        case .slightRight: return "右前方"
        case .sharpLeft: return "左后转"
        case .sharpRight: return "右后转"
        case .uTurn: return "掉头"
        case .roundabout: return "进环岛"
        case .exitRoundabout: return "驶出环岛"
        case .destination: return "到达终点"
        case .freeCruise: return "自由巡航"
        }
    }
}

/// 单段导航指令
public struct NavStep: Codable, Equatable, Sendable {
    public let instruction: String
    public let roadName: String
    public let action: String
    public let maneuver: ManeuverType
    public let distanceMeters: Double
    public let durationSeconds: Double
    /// GCJ-02 轨迹点列
    public let polyline: [GeoCoordinate]

    public init(
        instruction: String,
        roadName: String,
        action: String,
        maneuver: ManeuverType,
        distanceMeters: Double,
        durationSeconds: Double,
        polyline: [GeoCoordinate]
    ) {
        self.instruction = instruction
        self.roadName = roadName
        self.action = action
        self.maneuver = maneuver
        self.distanceMeters = distanceMeters
        self.durationSeconds = durationSeconds
        self.polyline = polyline
    }
}

/// 完整导航路线
public struct NavRoute: Codable, Equatable, Sendable {
    public let destinationName: String
    public let destination: GeoCoordinate
    public let mode: CyclingRouteMode
    public let totalDistanceMeters: Double
    public let totalDurationSeconds: Double
    public let steps: [NavStep]
    /// 展平后的完整 GCJ-02 路线点列
    public let fullPolyline: [GeoCoordinate]
    /// 高德策略标签（如「速度最快」「距离最短」，可能为空）
    public let strategyLabel: String
    /// 途经红绿灯数量（高德未返回时为 nil）
    public let trafficLightsCount: Int?
    /// 按累计距离提取的最多 3 条主要途经道路（按首次出现顺序）
    public let viaRoads: [String]

    public var viaRoadsSummary: String {
        viaRoads.joined(separator: " → ")
    }

    public init(
        destinationName: String,
        destination: GeoCoordinate,
        mode: CyclingRouteMode,
        totalDistanceMeters: Double,
        totalDurationSeconds: Double,
        steps: [NavStep],
        strategyLabel: String = "",
        trafficLightsCount: Int? = nil,
        viaRoads: [String]? = nil
    ) {
        self.destinationName = destinationName
        self.destination = destination
        self.mode = mode
        self.totalDistanceMeters = totalDistanceMeters
        self.totalDurationSeconds = totalDurationSeconds
        self.steps = steps
        self.strategyLabel = strategyLabel
        self.trafficLightsCount = trafficLightsCount
        self.viaRoads = viaRoads ?? Self.extractMajorViaRoads(from: steps)
        var merged: [GeoCoordinate] = []
        for step in steps {
            for pt in step.polyline {
                if merged.last != pt {
                    merged.append(pt)
                }
            }
        }
        self.fullPolyline = merged
    }

    /// 将整条路线降采样为不超过 `maxPoints` 个点（保留首尾），用于出发前矢量路线对比图
    public func sampledOverviewPoints(maxPoints: Int = 140) -> [GeoCoordinate] {
        let cap = max(8, maxPoints)
        guard fullPolyline.count > cap else { return fullPolyline }
        var out: [GeoCoordinate] = []
        out.reserveCapacity(cap)
        let denom = Double(cap - 1)
        let maxIdx = Double(fullPolyline.count - 1)
        for i in 0..<cap {
            let idx = min(fullPolyline.count - 1, Int((Double(i) / denom * maxIdx).rounded()))
            out.append(fullPolyline[idx])
        }
        return out
    }

    /// 提取路线中累计距离最长的最多 `limit` 条有名道路，并按首次出现顺序返回
    public static func extractMajorViaRoads(from steps: [NavStep], limit: Int = 3) -> [String] {
        guard limit > 0, !steps.isEmpty else { return [] }
        var totals: [String: Double] = [:]
        var firstOrder: [String: Int] = [:]
        for (idx, step) in steps.enumerated() {
            let name = step.roadName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty,
                  name != "无名道路",
                  name != "内部道路",
                  name != "无名路" else {
                continue
            }
            totals[name, default: 0.0] += max(0.0, step.distanceMeters)
            if firstOrder[name] == nil {
                firstOrder[name] = idx
            }
        }
        let ranked = totals.sorted { lhs, rhs in
            if abs(lhs.value - rhs.value) > 1.0 {
                return lhs.value > rhs.value
            }
            return (firstOrder[lhs.key] ?? 0) < (firstOrder[rhs.key] ?? 0)
        }
        return ranked.prefix(limit)
            .sorted { (firstOrder[$0.key] ?? 0) < (firstOrder[$1.key] ?? 0) }
            .map(\.key)
    }

    /// 为 1~3 条候选路线分配简洁、不重复的中文对比标签
    public static func assignCandidateLabels(for routes: [NavRoute]) -> [String] {
        guard !routes.isEmpty else { return [] }
        let minDuration = routes.map(\.totalDurationSeconds).min() ?? 0.0
        let minDistance = routes.map(\.totalDistanceMeters).min() ?? 0.0
        let lightValues = routes.compactMap(\.trafficLightsCount)
        let minLights = lightValues.count >= 2 ? lightValues.min() : nil

        var labels: [String] = []
        labels.reserveCapacity(routes.count)
        var usedTags: Set<String> = []

        for (idx, route) in routes.enumerated() {
            let rawStrat = route.strategyLabel.trimmingCharacters(in: .whitespacesAndNewlines)
            let candidate: String
            if idx == 0 {
                candidate = rawStrat.isEmpty ? "推荐路线" : rawStrat
            } else if !rawStrat.isEmpty && !usedTags.contains(rawStrat) {
                candidate = rawStrat
            } else if routes.count > 1,
                      route.totalDistanceMeters <= minDistance + 5.0,
                      routes.contains(where: { $0.totalDistanceMeters > minDistance + 80.0 }),
                      !usedTags.contains("距离最短") {
                candidate = "距离最短"
            } else if let ml = minLights,
                      let lights = route.trafficLightsCount,
                      lights == ml,
                      routes.contains(where: { ($0.trafficLightsCount ?? ml) > ml }),
                      !usedTags.contains("红绿灯最少") {
                candidate = "红绿灯最少"
            } else if routes.count > 1,
                      route.totalDurationSeconds <= minDuration + 5.0,
                      routes.contains(where: { $0.totalDurationSeconds > minDuration + 30.0 }),
                      !usedTags.contains("耗时最短") {
                candidate = "耗时最短"
            } else {
                candidate = "备选方案 \(idx + 1)"
            }
            usedTags.insert(candidate)
            labels.append(candidate)
        }
        return labels
    }
}

/// 高德地点联想搜索结果
public struct POITip: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let district: String
    public let address: String
    public let location: GeoCoordinate // GCJ-02

    public init(id: String, name: String, district: String, address: String, location: GeoCoordinate) {
        self.id = id
        self.name = name
        self.district = district
        self.address = address
        self.location = location
    }
}

/// 最近目的地记录
public struct RecentDestination: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let address: String
    public let location: GeoCoordinate // GCJ-02
    public let lastUsedAt: Date

    public init(id: String = UUID().uuidString, name: String, address: String, location: GeoCoordinate, lastUsedAt: Date = Date()) {
        self.id = id
        self.name = name
        self.address = address
        self.location = location
        self.lastUsedAt = lastUsedAt
    }
}

/// 拼接后的高德路网底图快照（携带真实地理中心与安全平移半径）
public struct MapTileSnapshot: @unchecked Sendable {
    public let image: CGImage
    /// 该合成图像素中心对应的真实 GCJ-02 坐标（缓存命中时保持原图真实中心）
    public let centerGCJ02: GeoCoordinate
    public let zoom: Int
    public let metersPerPixel: Double
    /// 在旋转与前视偏移下，车标相对 `centerGCJ02` 仍能完整覆盖视窗而不露白边的安全半径（米）
    public let safePanRadiusMeters: Double

    public init(
        image: CGImage,
        centerGCJ02: GeoCoordinate,
        zoom: Int,
        metersPerPixel: Double,
        safePanRadiusMeters: Double
    ) {
        self.image = image
        self.centerGCJ02 = centerGCJ02
        self.zoom = zoom
        self.metersPerPixel = metersPerPixel
        self.safePanRadiusMeters = safePanRadiusMeters
    }
}

/// 供 HUD 渲染器消费的轻量导航快照
public struct NavHUDState: Sendable {
    public var isNavigating: Bool
    public var maneuver: ManeuverType
    public var distanceToTurnMeters: Double
    public var roadName: String
    public var actionText: String
    public var remainingDistanceMeters: Double
    public var remainingDurationSeconds: Double
    public var isOffRoute: Bool
    public var isWeakNetwork: Bool
    /// 当前位置（GCJ-02 原始点）
    public var currentLocationGCJ02: GeoCoordinate?
    /// 吸附到匹配路段上的位置（定位可信时非空，用于车标贴路与平滑滚动）
    public var matchedLocationGCJ02: GeoCoordinate?
    /// 定位是否可信吸附在规划路线上
    public var isLocationSnapped: Bool
    /// 前方局部路线点（GCJ-02，起点为道路投影点而非飘移原始点）
    public var upcomingPolylineGCJ02: [GeoCoordinate]
    /// 缓存的暗黑街景底图（CGImage 不可变且线程安全）
    public var mapSnapshotImage: CGImage?
    /// 底图真实中心与缩放元数据，用于将矢量青色电光路线与底图逐帧精准对齐
    public var mapCenterGCJ02: GeoCoordinate?
    public var mapMetersPerPixel: Double
    /// 当前缓存底图可安全覆盖视窗的平移半径（米）
    public var mapSafePanRadiusMeters: Double

    public init(
        isNavigating: Bool = false,
        maneuver: ManeuverType = .freeCruise,
        distanceToTurnMeters: Double = 0,
        roadName: String = "",
        actionText: String = "",
        remainingDistanceMeters: Double = 0,
        remainingDurationSeconds: Double = 0,
        isOffRoute: Bool = false,
        isWeakNetwork: Bool = false,
        currentLocationGCJ02: GeoCoordinate? = nil,
        matchedLocationGCJ02: GeoCoordinate? = nil,
        isLocationSnapped: Bool = false,
        upcomingPolylineGCJ02: [GeoCoordinate] = [],
        mapSnapshotImage: CGImage? = nil,
        mapCenterGCJ02: GeoCoordinate? = nil,
        mapMetersPerPixel: Double = 1.2,
        mapSafePanRadiusMeters: Double = 0
    ) {
        self.isNavigating = isNavigating
        self.maneuver = maneuver
        self.distanceToTurnMeters = distanceToTurnMeters
        self.roadName = roadName
        self.actionText = actionText
        self.remainingDistanceMeters = remainingDistanceMeters
        self.remainingDurationSeconds = remainingDurationSeconds
        self.isOffRoute = isOffRoute
        self.isWeakNetwork = isWeakNetwork
        self.currentLocationGCJ02 = currentLocationGCJ02
        self.matchedLocationGCJ02 = matchedLocationGCJ02
        self.isLocationSnapped = isLocationSnapped
        self.upcomingPolylineGCJ02 = upcomingPolylineGCJ02
        self.mapSnapshotImage = mapSnapshotImage
        self.mapCenterGCJ02 = mapCenterGCJ02
        self.mapMetersPerPixel = mapMetersPerPixel
        self.mapSafePanRadiusMeters = mapSafePanRadiusMeters
    }

    public static func freeCruise() -> NavHUDState {
        NavHUDState(isNavigating: false, maneuver: .freeCruise)
    }

    public var formattedTurnDistance: String {
        let d = distanceToTurnMeters.finiteOr(0)
        if d < 10 {
            return "前方"
        } else if d < 1000 {
            let rounded = (d / 5.0).safeRoundedInt() * 5
            return "\(max(5, rounded))米"
        } else {
            return String(format: "%.1f公里", d / 1000.0)
        }
    }

    public var formattedRemainingDistance: String {
        let d = max(0, remainingDistanceMeters.finiteOr(0))
        if d < 1000 {
            return "余 \(d.safeRoundedInt())m"
        } else {
            return String(format: "余 %.1fkm", d / 1000.0)
        }
    }

    public var formattedETA: String {
        let sec = max(0, remainingDurationSeconds.finiteOr(0))
        let minutes = max(1, (sec / 60.0).safeRoundedInt())
        if minutes < 60 {
            return "约\(minutes)分"
        } else {
            let h = minutes / 60
            let m = minutes % 60
            return m == 0 ? "约\(h)小时" : "约\(h)时\(m)分"
        }
    }
}
