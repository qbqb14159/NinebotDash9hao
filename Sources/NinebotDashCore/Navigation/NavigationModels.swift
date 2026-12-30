// Copyright (c) 2026 Fancy (zyfzsi) <https://github.com/zyfzsi/NinebotDash>
// SPDX-License-Identifier: GPL-3.0-only
// Licensed under the GNU General Public License v3.0 with additional terms under Section 7 (see NOTICE).

import Foundation

/// Route preference matching Amap v5 `electrobike`, `driving` (motorcycle), and `bicycling` endpoints.
public enum NavigationTravelMode: String, CaseIterable, Codable, Sendable, Identifiable {
    case electrobike = "electrobike"
    case motorcycle = "motorcycle"
    case bicycling = "bicycling"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .electrobike: return "电动车骑行"
        case .motorcycle: return "摩托车导航"
        case .bicycling: return "自行车骑行"
        }
    }

    public var shortLabel: String {
        switch self {
        case .electrobike: return "电动车"
        case .motorcycle: return "摩托车"
        case .bicycling: return "自行车"
        }
    }
}

/// High-level navigation session state consumed by both App UI and DashCanvas themes.
public enum NavigationStatus: String, Codable, Sendable {
    case idle = "idle"
    case planning = "planning"
    case navigating = "navigating"
    case rerouting = "rerouting"
    case arrived = "arrived"
    case error = "error"
}

/// Turn-by-turn maneuver classification rendered as crisp high-contrast vector arrows.
public enum NavigationManeuver: String, Codable, Sendable {
    case straight = "straight"
    case left = "left"
    case right = "right"
    case slightLeft = "slight_left"
    case slightRight = "slight_right"
    case sharpLeft = "sharp_left"
    case sharpRight = "sharp_right"
    case uTurn = "u_turn"
    case roundabout = "roundabout"
    case arrive = "arrive"
    case unknown = "unknown"

    public var shortChineseAction: String {
        switch self {
        case .straight: return "直行"
        case .left: return "左转"
        case .right: return "右转"
        case .slightLeft: return "左前方"
        case .slightRight: return "右前方"
        case .sharpLeft: return "向左后转"
        case .sharpRight: return "向右后转"
        case .uTurn: return "掉头"
        case .roundabout: return "环岛"
        case .arrive: return "到达"
        case .unknown: return "沿路前行"
        }
    }

    /// Parses Amap `navi.action` / `assistant_action` / `instruction` text into a canonical maneuver icon.
    public static func fromAmapAction(_ action: String, assistantAction: String = "", instruction: String = "") -> NavigationManeuver {
        let combined = "\(action) \(assistantAction)".trimmingCharacters(in: .whitespacesAndNewlines)
        if let matched = matchKeyword(combined) {
            return matched
        }
        if let fallback = matchKeyword(instruction) {
            return fallback
        }
        return .straight
    }

    private static func matchKeyword(_ source: String) -> NavigationManeuver? {
        guard !source.isEmpty else { return nil }
        if source.contains("到达") || source.contains("目的地") { return .arrive }
        if source.contains("掉头") || source.contains("调头") { return .uTurn }
        if source.contains("环岛") { return .roundabout }
        if source.contains("左后") { return .sharpLeft }
        if source.contains("右后") { return .sharpRight }
        if source.contains("向左前方") || source.contains("左前方") || source.contains("靠左") || source.contains("靠最左") || source.contains("微左") {
            return .slightLeft
        }
        if source.contains("向右前方") || source.contains("右前方") || source.contains("靠右") || source.contains("靠最右") || source.contains("微右") {
            return .slightRight
        }
        if source.contains("左转") { return .left }
        if source.contains("右转") { return .right }
        if source.contains("直行") { return .straight }
        return nil
    }
}

/// Geographic coordinate pair (GCJ-02 inside Amap routes & POIs; raw GPS is tagged WGS-84 before conversion).
public struct NavigationGeoPoint: Equatable, Hashable, Codable, Sendable {
    public let latitude: Double
    public let longitude: Double

    public init(latitude: Double, longitude: Double) {
        self.latitude = latitude
        self.longitude = longitude
    }

    /// Formats as Amap `lng,lat` query parameter with 6 decimal places (~0.1 m precision).
    public var amapLngLatString: String {
        String(format: "%.6f,%.6f", longitude, latitude)
    }

    public static func parseAmapLngLat(_ raw: String) -> NavigationGeoPoint? {
        let parts = raw.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ",")
        guard parts.count == 2,
              let lng = Double(parts[0].trimmingCharacters(in: .whitespaces)),
              let lat = Double(parts[1].trimmingCharacters(in: .whitespaces)),
              lat.isFinite, lng.isFinite,
              abs(lat) <= 90.0, abs(lng) <= 180.0 else {
            return nil
        }
        return NavigationGeoPoint(latitude: lat, longitude: lng)
    }
}

/// Ordered intermediate stop along a multi-waypoint route (GCJ-02 inside Amap routing & engine).
public struct NavigationWaypoint: Equatable, Hashable, Codable, Sendable {
    public let name: String
    public let coordinate: NavigationGeoPoint

    public init(name: String, coordinate: NavigationGeoPoint) {
        self.name = name
        self.coordinate = coordinate
    }

    public func displayName(index: Int) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "途经点 \(index + 1)" : trimmed
    }
}

/// Structured route imported from an external source (Amap share URL, GPX, or KML file).
public struct ImportedRoutePlan: Equatable, Sendable {
    public let sourceLabel: String
    public let origin: NavigationWaypoint?
    public let waypoints: [NavigationWaypoint]
    public let destination: NavigationWaypoint
    public let suggestedTravelMode: NavigationTravelMode?

    public init(
        sourceLabel: String,
        origin: NavigationWaypoint? = nil,
        waypoints: [NavigationWaypoint] = [],
        destination: NavigationWaypoint,
        suggestedTravelMode: NavigationTravelMode? = nil
    ) {
        self.sourceLabel = sourceLabel
        self.origin = origin
        self.waypoints = waypoints
        self.destination = destination
        self.suggestedTravelMode = suggestedTravelMode
    }
}

/// Searchable destination candidate returned by Amap `inputtips` or `place/text`.
public struct NavigationPOI: Equatable, Codable, Sendable, Identifiable {
    public let id: String
    public let name: String
    public let address: String
    public let district: String
    public let coordinate: NavigationGeoPoint
    public let distanceMeters: Double?

    public init(
        id: String,
        name: String,
        address: String,
        district: String,
        coordinate: NavigationGeoPoint,
        distanceMeters: Double? = nil
    ) {
        self.id = id
        self.name = name
        self.address = address
        self.district = district
        self.coordinate = coordinate
        self.distanceMeters = distanceMeters
    }

    public var subtitle: String {
        let parts = [district, address].filter { !$0.isEmpty }
        if parts.isEmpty { return "目的地" }
        return parts.joined(separator: " · ")
    }
}

/// Single step in a planned Amap cycling/e-bike route.
public struct NavigationRouteStep: Equatable, Codable, Sendable {
    public let instruction: String
    public let roadName: String
    public let orientation: String
    public let distanceMeters: Double
    public let durationSeconds: Double
    public let maneuver: NavigationManeuver
    public let rawAction: String
    public let polyline: [NavigationGeoPoint]

    public init(
        instruction: String,
        roadName: String,
        orientation: String,
        distanceMeters: Double,
        durationSeconds: Double,
        maneuver: NavigationManeuver,
        rawAction: String,
        polyline: [NavigationGeoPoint]
    ) {
        self.instruction = instruction
        self.roadName = roadName
        self.orientation = orientation
        self.distanceMeters = distanceMeters
        self.durationSeconds = durationSeconds
        self.maneuver = maneuver
        self.rawAction = rawAction
        self.polyline = polyline
    }
}

/// Complete planned navigation route returned by Amap Web Service v5.
public struct NavigationRoute: Equatable, Codable, Sendable {
    public let travelMode: NavigationTravelMode
    public let origin: NavigationGeoPoint
    public let destination: NavigationGeoPoint
    public let destinationName: String
    public let totalDistanceMeters: Double
    public let totalDurationSeconds: Double
    public let steps: [NavigationRouteStep]
    /// True when an e-bike/bicycle route exceeded Amap's two-wheeler range limit and transparently fell back to no-highway driving routing.
    public let usedLongDistanceFallback: Bool
    /// Optional human-readable strategy label returned by Amap (e.g. "躲避拥堵", "不走高速"); empty when absent or numeric.
    public let strategyLabel: String
    /// Optional traffic-light count along the route (returned by Amap `cost.traffic_lights` when available).
    public let trafficLightsCount: Int?
    /// Optional highway/bridge toll estimate in CNY (returned by Amap `cost.tolls` when available).
    public let tollsYuan: Double?
    /// Top major named roads traversed along this route in traversal order (for multi-route comparison cards).
    public let viaRoads: [String]
    /// Ordered intermediate waypoints included in this planned route (empty for direct origin -> destination routes).
    public let waypoints: [NavigationWaypoint]

    public init(
        travelMode: NavigationTravelMode,
        origin: NavigationGeoPoint,
        destination: NavigationGeoPoint,
        destinationName: String,
        totalDistanceMeters: Double,
        totalDurationSeconds: Double,
        steps: [NavigationRouteStep],
        usedLongDistanceFallback: Bool = false,
        strategyLabel: String = "",
        trafficLightsCount: Int? = nil,
        tollsYuan: Double? = nil,
        viaRoads: [String] = [],
        waypoints: [NavigationWaypoint] = []
    ) {
        self.travelMode = travelMode
        self.origin = origin
        self.destination = destination
        self.destinationName = destinationName
        self.totalDistanceMeters = totalDistanceMeters
        self.totalDurationSeconds = totalDurationSeconds
        self.steps = steps
        self.usedLongDistanceFallback = usedLongDistanceFallback
        self.strategyLabel = strategyLabel
        self.trafficLightsCount = trafficLightsCount
        self.tollsYuan = tollsYuan
        self.viaRoads = viaRoads.isEmpty ? Self.extractMajorViaRoads(from: steps) : viaRoads
        self.waypoints = waypoints
    }

    public func withWaypoints(_ newWaypoints: [NavigationWaypoint]) -> NavigationRoute {
        NavigationRoute(
            travelMode: travelMode,
            origin: origin,
            destination: destination,
            destinationName: destinationName,
            totalDistanceMeters: totalDistanceMeters,
            totalDurationSeconds: totalDurationSeconds,
            steps: steps,
            usedLongDistanceFallback: usedLongDistanceFallback,
            strategyLabel: strategyLabel,
            trafficLightsCount: trafficLightsCount,
            tollsYuan: tollsYuan,
            viaRoads: viaRoads,
            waypoints: newWaypoints
        )
    }

    public var viaRoadsSummary: String {
        viaRoads.joined(separator: " → ")
    }

    /// Downsamples all step polylines into a compact overview polyline (preserving endpoints) for route-picker map previews.
    public func sampledOverviewPoints(maxPoints: Int = 140) -> [NavigationGeoPoint] {
        let cap = max(8, maxPoints)
        var all: [NavigationGeoPoint] = []
        for step in steps {
            for pt in step.polyline {
                if let last = all.last,
                   abs(last.latitude - pt.latitude) < 1e-6 && abs(last.longitude - pt.longitude) < 1e-6 {
                    continue
                }
                all.append(pt)
            }
        }
        guard all.count > cap else { return all }
        var out: [NavigationGeoPoint] = []
        out.reserveCapacity(cap)
        let denom = Double(cap - 1)
        let maxIdx = Double(all.count - 1)
        for i in 0..<cap {
            let idx = min(all.count - 1, Int((Double(i) / denom * maxIdx).rounded()))
            out.append(all[idx])
        }
        return out
    }

    /// Extracts the top `limit` longest distinct named roads along the route, ordered by first appearance.
    public static func extractMajorViaRoads(from steps: [NavigationRouteStep], limit: Int = 3) -> [String] {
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

    /// Assigns concise, distinct Chinese comparison tags for 1..3 candidate routes.
    public static func assignCandidateLabels(for routes: [NavigationRoute]) -> [String] {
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

    private enum CodingKeys: String, CodingKey {
        case travelMode
        case origin
        case destination
        case destinationName
        case totalDistanceMeters
        case totalDurationSeconds
        case steps
        case usedLongDistanceFallback
        case strategyLabel
        case trafficLightsCount
        case tollsYuan
        case viaRoads
        case waypoints
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.travelMode = try c.decode(NavigationTravelMode.self, forKey: .travelMode)
        self.origin = try c.decode(NavigationGeoPoint.self, forKey: .origin)
        self.destination = try c.decode(NavigationGeoPoint.self, forKey: .destination)
        self.destinationName = try c.decode(String.self, forKey: .destinationName)
        self.totalDistanceMeters = try c.decode(Double.self, forKey: .totalDistanceMeters)
        self.totalDurationSeconds = try c.decode(Double.self, forKey: .totalDurationSeconds)
        let decodedSteps = try c.decode([NavigationRouteStep].self, forKey: .steps)
        self.steps = decodedSteps
        self.usedLongDistanceFallback = try c.decodeIfPresent(Bool.self, forKey: .usedLongDistanceFallback) ?? false
        self.strategyLabel = try c.decodeIfPresent(String.self, forKey: .strategyLabel) ?? ""
        self.trafficLightsCount = try c.decodeIfPresent(Int.self, forKey: .trafficLightsCount)
        self.tollsYuan = try c.decodeIfPresent(Double.self, forKey: .tollsYuan)
        let decodedVia = try c.decodeIfPresent([String].self, forKey: .viaRoads) ?? []
        self.viaRoads = decodedVia.isEmpty ? Self.extractMajorViaRoads(from: decodedSteps) : decodedVia
        self.waypoints = try c.decodeIfPresent([NavigationWaypoint].self, forKey: .waypoints) ?? []
    }
}

/// Screen-space point relative to the rider marker anchor inside the left symmetric map viewport (in pixels).
public struct NavigationMapPoint: Equatable, Sendable {
    public let x: Double
    public let y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

/// Render-ready immutable navigation HUD state carried inside `TelemetrySnapshot`.
/// Consumed directly by cross-platform `NavHudTheme.swift` (and its transpiled Kotlin twin).
public struct NavigationHUDState: Equatable, Sendable {
    public let status: NavigationStatus
    public let travelMode: NavigationTravelMode
    public let destinationName: String
    public let maneuver: NavigationManeuver
    public let nextTurnDistanceMeters: Double
    public let nextRoadName: String
    public let instructionText: String
    public let remainingDistanceMeters: Double
    public let remainingDurationSeconds: Double
    public let routeProgress: Double
    public let offRouteMeters: Double
    public let hasMapBackdrop: Bool
    public let mapBackdropOffsetX: Double
    public let mapBackdropOffsetY: Double
    public let mapBackdropScale: Double
    public let mapBackdropTilePx: Double
    public let mapBackdropToken: Int
    public let mapHeadingDeg: Double
    public let riderHeadingDeg: Double
    public let isNorthUp: Bool
    public let mapScaleMetersPerPx: Double
    public let upcomingPoints: [NavigationMapPoint]
    public let passedPoints: [NavigationMapPoint]
    public let hasNextTurnPoint: Bool
    public let nextTurnX: Double
    public let nextTurnY: Double
    public let hasDestPoint: Bool
    public let destX: Double
    public let destY: Double
    public let isDemoRoute: Bool
    public let simpleMode: Bool

    public init(
        status: NavigationStatus = .idle,
        travelMode: NavigationTravelMode = .electrobike,
        destinationName: String = "",
        maneuver: NavigationManeuver = .straight,
        nextTurnDistanceMeters: Double = 0,
        nextRoadName: String = "",
        instructionText: String = "",
        remainingDistanceMeters: Double = 0,
        remainingDurationSeconds: Double = 0,
        routeProgress: Double = 0,
        offRouteMeters: Double = 0,
        hasMapBackdrop: Bool = false,
        mapBackdropOffsetX: Double = 0,
        mapBackdropOffsetY: Double = 0,
        mapBackdropScale: Double = 1.0,
        mapBackdropTilePx: Double = 512.0,
        mapBackdropToken: Int = 0,
        mapHeadingDeg: Double = 0,
        riderHeadingDeg: Double? = nil,
        isNorthUp: Bool = false,
        mapScaleMetersPerPx: Double = 1.8,
        upcomingPoints: [NavigationMapPoint] = [],
        passedPoints: [NavigationMapPoint] = [],
        hasNextTurnPoint: Bool = false,
        nextTurnX: Double = 0,
        nextTurnY: Double = 0,
        hasDestPoint: Bool = false,
        destX: Double = 0,
        destY: Double = 0,
        isDemoRoute: Bool = false,
        simpleMode: Bool = false
    ) {
        self.status = status
        self.travelMode = travelMode
        self.destinationName = destinationName
        self.maneuver = maneuver
        self.nextTurnDistanceMeters = nextTurnDistanceMeters
        self.nextRoadName = nextRoadName
        self.instructionText = instructionText
        self.remainingDistanceMeters = remainingDistanceMeters
        self.remainingDurationSeconds = remainingDurationSeconds
        self.routeProgress = routeProgress
        self.offRouteMeters = offRouteMeters
        self.hasMapBackdrop = hasMapBackdrop
        self.mapBackdropOffsetX = mapBackdropOffsetX
        self.mapBackdropOffsetY = mapBackdropOffsetY
        self.mapBackdropScale = mapBackdropScale
        self.mapBackdropTilePx = mapBackdropTilePx
        self.mapBackdropToken = mapBackdropToken
        self.mapHeadingDeg = mapHeadingDeg
        self.riderHeadingDeg = riderHeadingDeg ?? mapHeadingDeg
        self.isNorthUp = isNorthUp
        self.mapScaleMetersPerPx = mapScaleMetersPerPx
        self.upcomingPoints = upcomingPoints
        self.passedPoints = passedPoints
        self.hasNextTurnPoint = hasNextTurnPoint
        self.nextTurnX = nextTurnX
        self.nextTurnY = nextTurnY
        self.hasDestPoint = hasDestPoint
        self.destX = destX
        self.destY = destY
        self.isDemoRoute = isDemoRoute
        self.simpleMode = simpleMode
    }
}

/// Masking helper so user Amap keys are never printed verbatim to logs.
public enum AmapKeyRedactor {
    public static func mask(_ key: String) -> String {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "(未配置)" }
        if trimmed.count <= 8 { return "****" }
        let prefix = trimmed.prefix(4)
        let suffix = trimmed.suffix(4)
        return "\(prefix)****\(suffix)"
    }
}

// MARK: - Background & Navigation GPS Stall Watchdog Policy

public enum BackgroundGPSStallReason: String, Equatable, Sendable {
    case noSystemCallback = "no_system_callback"
    case invalidAccuracyOver65m = "invalid_accuracy_over_65m"
    case degradedAccuracyForNav = "degraded_accuracy_for_nav"
    case staleFixAgeForNav = "stale_fix_age_for_nav"
    case frozenCoordinate = "frozen_coordinate"

    public var chineseDescription: String {
        switch self {
        case .noSystemCallback:
            return "无系统定位回调"
        case .invalidAccuracyOver65m:
            return "持续低精度(acc>65m)"
        case .degradedAccuracyForNav:
            return "精度不足导航门槛(35m<acc≤65m)"
        case .staleFixAgeForNav:
            return "持续过期定位(fixAge>5s)"
        case .frozenCoordinate:
            return "移动中坐标冻结(假活)"
        }
    }
}

public struct BackgroundGPSWatchdogDecision: Equatable, Sendable {
    public let shouldRestartLocation: Bool
    public let diagnosticLog: String?
    public let stallReason: BackgroundGPSStallReason?
    /// Active backoff tier after this evaluation (`0` = normal/recovered, `1` = 45s cooldown, `2+` = 90s cooldown).
    public let backoffTier: Int
    /// Effective cooldown (seconds) before the next automatic restart may fire.
    public let nextRestartCooldownSec: TimeInterval
    /// Continuous stall duration (seconds) observed for the active tier.
    public let stallDurationSec: TimeInterval
    /// True when this decision reports a valid-fix recovery after a prior stall/restart.
    public let didRecover: Bool

    public init(
        shouldRestartLocation: Bool = false,
        diagnosticLog: String? = nil,
        stallReason: BackgroundGPSStallReason? = nil,
        backoffTier: Int = 0,
        nextRestartCooldownSec: TimeInterval = 0,
        stallDurationSec: TimeInterval = 0,
        didRecover: Bool = false
    ) {
        self.shouldRestartLocation = shouldRestartLocation
        self.diagnosticLog = diagnosticLog
        self.stallReason = stallReason
        self.backoffTier = backoffTier
        self.nextRestartCooldownSec = nextRestartCooldownSec
        self.stallDurationSec = stallDurationSec
        self.didRecover = didRecover
    }
}

/// Pure, time-injected watchdog state tracking three independent GPS freshness tiers:
/// 1. System callback (`didUpdateLocations`)
/// 2. Valid speed/general fix (`0 <= acc <= 65m`)
/// 3. Navigation-usable fix (`0 <= acc <= 35m` and `-1s <= fixAge <= 5s`)
///
/// Unverified hypothesis note:
/// Background GPS dropout root cause (iOS background scheduling/suspension vs. temporary sky-view
/// occlusion / baseband re-acquisition) is treated as an **unverified hypothesis**. This watchdog
/// mitigates prolonged stalls via tiered backoff (`15s` initial threshold -> `45s` -> `90s` restart
/// cooldowns) so brief tunnel/occlusion re-acquisition windows are not disrupted by rapid restarts,
/// and resets cleanly upon valid-fix recovery.
public struct BackgroundGPSWatchdogState: Equatable, Sendable {
    public static let validFixMaxAccuracyMeters: Double = 65.0
    public static let validFixMaxFixAgeSec: TimeInterval = 5.0
    public static let navUsableMaxAccuracyMeters: Double = 35.0
    public static let navUsableMaxFixAgeSec: TimeInterval = 5.0
    public static let freezeDetectMinWheelSpeedKmh: Double = 8.0
    public static let freezeDetectWindowSec: TimeInterval = 9.0
    public static let freezeDetectMinExpectedMeters: Double = 25.0
    public static let freezeDetectMaxNetDisplacementRatio: Double = 0.15
    public static let freezeDetectMaxNetDisplacementMeters: Double = 5.0
    public static let freezeRecoveryMinNetMeters: Double = 6.0
    public static let freezeRecoveryMaxStepMeters: Double = 80.0
    public static let freezeRecoveryMaxStepSpeedMps: Double = 45.0
    public static let freezeRecoveryStepMaxGapSec: TimeInterval = 3.0
    public static let minHardRestartIntervalSec: TimeInterval = 15.0
    /// Tiered backoff schedule (seconds): initial stall threshold `15s` (or `9s` for wheel-verified coordinate freeze),
    /// cooldown after 1st restart `45s`, cooldown after 2nd+ restart `90s`.
    public static let defaultBackoffCooldownsSec: [TimeInterval] = [45.0, 90.0]

    public var stallThresholdSec: TimeInterval
    public var freezeThresholdSec: TimeInterval
    public var movingSustainSec: TimeInterval
    public var restartCooldownSec: TimeInterval
    public var restartBackoffCooldownsSec: [TimeInterval]
    public var diagnosticLogCooldownSec: TimeInterval

    public private(set) var lastSystemCallbackUptime: TimeInterval = 0
    public private(set) var lastValidFixUptime: TimeInterval = 0
    public private(set) var lastNavUsableFixUptime: TimeInterval = 0
    public private(set) var lastObservedAccuracyMeters: Double? = nil
    public private(set) var lastObservedFixAgeSec: TimeInterval? = nil
    public private(set) var lastRestartUptime: TimeInterval = -.infinity
    public private(set) var lastHardRestartUptime: TimeInterval = -.infinity
    public private(set) var lastDiagnosticLogUptime: TimeInterval = -.infinity
    public private(set) var movingWithoutNavFixSinceUptime: TimeInterval? = nil

    /// Number of consecutive automatic location restarts since the last valid-fix recovery.
    public private(set) var consecutiveRestartCount: Int = 0
    /// Current backoff tier (`0` = normal, `1` = 45s cooldown, `2+` = 90s cooldown).
    public private(set) var backoffTier: Int = 0
    private var activeStallStartUptime: TimeInterval? = nil
    private var activeStallWasNavigationMode: Bool = false
    private var activeStallWasFrozenCoordinate: Bool = false
    private var pendingRecoveryDiagnosticLog: String? = nil

    // Monotonic sample guard & wheel-verified coordinate-freeze detector state.
    private var lastAcceptedSampleTimestampSec: TimeInterval? = nil
    private var lastEvaluateUptime: TimeInterval? = nil
    private var freezeWindowStartUptime: TimeInterval? = nil
    private var freezeIntegratedMeters: Double = 0
    private var clusterAnchorLat: Double? = nil
    private var clusterAnchorLon: Double? = nil
    private var lastFreshCoordLat: Double? = nil
    private var lastFreshCoordLon: Double? = nil
    private var lastFreshCoordUptime: TimeInterval? = nil
    private var lastFreshCoordSampleTs: TimeInterval? = nil
    private var clusterSampleCount: Int = 0
    private var clusterPlausibleProgressMeters: Double = 0
    private var clusterPlausibleStepCount: Int = 0

    public init(
        stallThresholdSec: TimeInterval = 15.0,
        freezeThresholdSec: TimeInterval = BackgroundGPSWatchdogState.freezeDetectWindowSec,
        movingSustainSec: TimeInterval = 10.0,
        restartCooldownSec: TimeInterval = 45.0,
        restartBackoffCooldownsSec: [TimeInterval] = BackgroundGPSWatchdogState.defaultBackoffCooldownsSec,
        diagnosticLogCooldownSec: TimeInterval = 15.0
    ) {
        self.stallThresholdSec = stallThresholdSec
        self.freezeThresholdSec = max(3.0, freezeThresholdSec)
        self.movingSustainSec = movingSustainSec
        self.restartCooldownSec = restartCooldownSec
        self.restartBackoffCooldownsSec = restartBackoffCooldownsSec.isEmpty
            ? [max(15.0, restartCooldownSec)]
            : restartBackoffCooldownsSec
        self.diagnosticLogCooldownSec = diagnosticLogCooldownSec
    }

    /// Effective cooldown before the next restart based on `consecutiveRestartCount`:
    /// - 0 restarts yet: 0s (governed by `stallThresholdSec` = 15s or `freezeThresholdSec` = 9s)
    /// - 1st restart fired (tier 1): 45s
    /// - 2nd+ restart fired (tier 2+): 90s
    public var currentRestartCooldownSec: TimeInterval {
        guard consecutiveRestartCount > 0 else { return 0.0 }
        let idx = min(consecutiveRestartCount - 1, restartBackoffCooldownsSec.count - 1)
        return max(restartCooldownSec, restartBackoffCooldownsSec[idx])
    }

    public mutating func reset(at now: TimeInterval) {
        lastSystemCallbackUptime = now
        lastValidFixUptime = now
        lastNavUsableFixUptime = now
        lastObservedAccuracyMeters = nil
        lastObservedFixAgeSec = nil
        lastRestartUptime = -.infinity
        lastHardRestartUptime = -.infinity
        movingWithoutNavFixSinceUptime = nil
        consecutiveRestartCount = 0
        backoffTier = 0
        activeStallStartUptime = nil
        activeStallWasNavigationMode = false
        activeStallWasFrozenCoordinate = false
        pendingRecoveryDiagnosticLog = nil
        lastAcceptedSampleTimestampSec = nil
        lastEvaluateUptime = nil
        resetFreezeWindow(keepAnchor: false)
    }

    private mutating func resetFreezeWindow(keepAnchor: Bool) {
        freezeWindowStartUptime = nil
        freezeIntegratedMeters = 0
        clusterPlausibleProgressMeters = 0
        clusterPlausibleStepCount = 0
        if !keepAnchor {
            clusterAnchorLat = nil
            clusterAnchorLon = nil
            lastFreshCoordLat = nil
            lastFreshCoordLon = nil
            lastFreshCoordUptime = nil
            lastFreshCoordSampleTs = nil
            clusterSampleCount = 0
        } else if let lat = lastFreshCoordLat, let lon = lastFreshCoordLon {
            clusterAnchorLat = lat
            clusterAnchorLon = lon
            clusterSampleCount = 1
        }
    }

    /// Records a system location callback across all 3 freshness tiers and performs valid-recovery reset
    /// when fresh, monotonic, post-restart valid/nav-usable fixes resume after a stall/restart cycle.
    /// Rejects stale (`fixAge > 5s`), future-skewed (`fixAge < -1s`), out-of-order (`sampleTimestampSec <= prev`),
    /// or pre-restart cached fixes from clearing backoff.
    @discardableResult
    public mutating func recordLocationCallback(
        receivedAt uptime: TimeInterval,
        accuracyMeters: Double,
        fixAgeSeconds: TimeInterval,
        sampleTimestampSec: TimeInterval? = nil,
        latitude: Double? = nil,
        longitude: Double? = nil,
        isCoordinateValid: Bool = true,
        hasValidSystemSpeed: Bool = false,
        consumeRecoveryLog: Bool = false
    ) -> String? {
        guard uptime.isFinite else { return nil }
        lastObservedAccuracyMeters = accuracyMeters.isFinite ? accuracyMeters : nil
        lastObservedFixAgeSec = fixAgeSeconds.isFinite ? fixAgeSeconds : nil

        let isFreshAge = fixAgeSeconds.isFinite
            && fixAgeSeconds >= -1.0
            && fixAgeSeconds <= Self.validFixMaxFixAgeSec
        let isFutureSkewed = fixAgeSeconds.isFinite && fixAgeSeconds < -1.0
        let isMonotonicTimestamp: Bool = {
            guard let ts = sampleTimestampSec, ts.isFinite else { return true }
            if let prev = lastAcceptedSampleTimestampSec, ts <= prev {
                return false
            }
            return true
        }()

        // Reject out-of-order cached fixes and future-skewed timestamps so they never lock the high-water mark.
        guard isMonotonicTimestamp && !isFutureSkewed else {
            return nil
        }

        let estimatedSampleUptime = uptime - max(0.0, fixAgeSeconds)
        let isPreRestartCache = lastHardRestartUptime.isFinite
            && estimatedSampleUptime < (lastHardRestartUptime - 0.05)

        // Only advance system callback clock when not a pre-restart cache replay.
        if !isPreRestartCache {
            lastSystemCallbackUptime = max(lastSystemCallbackUptime, uptime)
        }
        if isFreshAge, let ts = sampleTimestampSec, ts.isFinite {
            lastAcceptedSampleTimestampSec = max(lastAcceptedSampleTimestampSec ?? ts, ts)
        }

        // Stale fixes (fixAge > 5s) or pre-restart caches must NEVER refresh valid clocks or clear backoff.
        guard isFreshAge && !isPreRestartCache else {
            return nil
        }

        let hasValidCoord: Bool = {
            guard isCoordinateValid else { return false }
            guard let lat = latitude, let lon = longitude else {
                // Legacy callers that omit lat/lon rely on `isCoordinateValid`.
                return latitude == nil && longitude == nil
            }
            guard lat.isFinite, lon.isFinite,
                  lat >= -90.0, lat <= 90.0, lon >= -180.0, lon <= 180.0,
                  !(abs(lat) < 1e-6 && abs(lon) < 1e-6) else { return false }
            return true
        }()

        let isValidFix = hasValidCoord
            && accuracyMeters.isFinite
            && accuracyMeters >= 0.0
            && accuracyMeters <= Self.validFixMaxAccuracyMeters
        if isValidFix {
            lastValidFixUptime = max(lastValidFixUptime, uptime)
        }

        let isNavUsableFix = hasValidCoord
            && accuracyMeters.isFinite
            && accuracyMeters >= 0.0
            && accuracyMeters <= Self.navUsableMaxAccuracyMeters
            && fixAgeSeconds <= Self.navUsableMaxFixAgeSec
        if isNavUsableFix {
            lastNavUsableFixUptime = max(lastNavUsableFixUptime, uptime)
            movingWithoutNavFixSinceUptime = nil
        }

        // Track genuine spatial progress within the current position cluster.
        // Never allow Doppler speed alone (e.g. 0 km/h or inconsistent reading) to veto a frozen coordinate.
        var confirmedMovementProgress = false
        let hasExplicitCoord = hasValidCoord && latitude != nil && longitude != nil

        if isValidFix && hasExplicitCoord, let lat = latitude, let lon = longitude {
            if let prevLat = lastFreshCoordLat, let prevLon = lastFreshCoordLon,
               let prevUptime = lastFreshCoordUptime {
                let sampleDt: TimeInterval = {
                    if let ts = sampleTimestampSec, let prevTs = lastFreshCoordSampleTs,
                       ts.isFinite, prevTs.isFinite, ts > prevTs {
                        return ts - prevTs
                    }
                    return uptime - prevUptime
                }()
                let step = GeoCoordMath.haversineMeters(
                    NavigationGeoPoint(latitude: prevLat, longitude: prevLon),
                    NavigationGeoPoint(latitude: lat, longitude: lon)
                )
                let stepSpeedMps = (sampleDt.isFinite && sampleDt > 0 && step.isFinite) ? (step / sampleDt) : .infinity
                let isTeleportJump = !step.isFinite
                    || step > Self.freezeRecoveryMaxStepMeters
                    || stepSpeedMps > Self.freezeRecoveryMaxStepSpeedMps

                if isTeleportJump {
                    // Isolate any teleport jump (>80m OR >45m/s, e.g. 70m in 1s): rebase cluster anchor
                    // so continued freezing at the jumped location is detected immediately without clearing
                    // freeze duration or backoff.
                    clusterAnchorLat = lat
                    clusterAnchorLon = lon
                    clusterSampleCount = 1
                    clusterPlausibleProgressMeters = 0
                    clusterPlausibleStepCount = 0
                } else if sampleDt > Self.freezeRecoveryStepMaxGapSec {
                    if step >= Self.freezeRecoveryMinNetMeters {
                        // Long callback gap (>3s) with genuine plausible travel (e.g. 4s-cadence moving fixes):
                        // rebase cluster anchor and restart the freeze window cleanly.
                        clusterAnchorLat = lat
                        clusterAnchorLon = lon
                        clusterSampleCount = 1
                        clusterPlausibleProgressMeters = 0
                        clusterPlausibleStepCount = 0
                        confirmedMovementProgress = true
                        freezeWindowStartUptime = nil
                        freezeIntegratedMeters = 0
                    } else if sampleDt <= 10.0 {
                        // Slow-cadence (e.g. 4s) stagnant sample at the same spot: keep cluster anchor & count!
                        clusterSampleCount += 1
                    } else {
                        // Genuine prolonged silence (>10s) followed by first returning fix: start a fresh cluster.
                        clusterAnchorLat = lat
                        clusterAnchorLon = lon
                        clusterSampleCount = 1
                        clusterPlausibleProgressMeters = 0
                        clusterPlausibleStepCount = 0
                    }
                } else {
                    clusterSampleCount += 1
                    if step > 0.3 {
                        clusterPlausibleProgressMeters += step
                        clusterPlausibleStepCount += 1
                    }
                }
            } else {
                clusterAnchorLat = lat
                clusterAnchorLon = lon
                clusterSampleCount = 1
                clusterPlausibleProgressMeters = 0
                clusterPlausibleStepCount = 0
            }

            lastFreshCoordLat = lat
            lastFreshCoordLon = lon
            lastFreshCoordUptime = uptime
            lastFreshCoordSampleTs = sampleTimestampSec

            if !confirmedMovementProgress, let aLat = clusterAnchorLat, let aLon = clusterAnchorLon {
                let netDist = GeoCoordMath.haversineMeters(
                    NavigationGeoPoint(latitude: aLat, longitude: aLon),
                    NavigationGeoPoint(latitude: lat, longitude: lon)
                )
                // Recovery checks real forward spatial progress from the current cluster anchor (capped so long
                // freeze history never forces hundreds of meters of travel before clearing backoff).
                let requiredNet = activeStallWasFrozenCoordinate
                    ? Self.freezeRecoveryMinNetMeters
                    : max(
                        Self.freezeRecoveryMinNetMeters,
                        min(20.0, freezeIntegratedMeters * Self.freezeDetectMaxNetDisplacementRatio)
                    )
                // Require genuine spatial progress (works for both 1 Hz and 5 Hz short steps, and alternating double steps):
                // either net displacement >= threshold with >= 2 plausible steps, OR valid Doppler speed + plausible progress >= 6m.
                let spatialProgressOk = netDist.isFinite
                    && netDist >= requiredNet
                    && clusterPlausibleProgressMeters >= Self.freezeRecoveryMinNetMeters
                    && (clusterPlausibleStepCount >= 2 || (hasValidSystemSpeed && accuracyMeters <= Self.navUsableMaxAccuracyMeters))
                if spatialProgressOk {
                    confirmedMovementProgress = true
                    clusterAnchorLat = lat
                    clusterAnchorLon = lon
                    clusterSampleCount = 1
                    clusterPlausibleProgressMeters = 0
                    clusterPlausibleStepCount = 0
                    freezeWindowStartUptime = nil
                    freezeIntegratedMeters = 0
                }
            }
        }

        // Valid-recovery reset: clear backoff tier and consecutive restart count once genuine fresh fix returns.
        let recovered: Bool = {
            guard consecutiveRestartCount > 0 || activeStallStartUptime != nil else { return false }
            if activeStallWasNavigationMode && !isNavUsableFix {
                return false
            }
            if activeStallWasFrozenCoordinate {
                // Recovery from a coordinate freeze requires an explicit valid coordinate with confirmed spatial movement progress.
                return isValidFix && hasExplicitCoord && confirmedMovementProgress
            }
            return isValidFix
        }()

        if recovered {
            let priorTier = backoffTier
            let priorRestarts = consecutiveRestartCount
            let stallDur = activeStallStartUptime.map { max(0.0, uptime - $0) } ?? 0.0
            consecutiveRestartCount = 0
            backoffTier = 0
            lastRestartUptime = -.infinity
            activeStallStartUptime = nil
            activeStallWasNavigationMode = false
            activeStallWasFrozenCoordinate = false
            let recoveryMsg = String(
                format: "定位Watchdog已恢复有效回调（恢复状态=已恢复 | 断流时长=%.1fs | 原退避档位=T%d | 累计重启=%d次 | 注：根因属待验证假设）",
                stallDur,
                priorTier,
                priorRestarts
            )
            pendingRecoveryDiagnosticLog = consumeRecoveryLog ? nil : recoveryMsg
            return recoveryMsg
        }

        return nil
    }

    public mutating func evaluate(
        at now: TimeInterval,
        backgroundLocationEnabled: Bool,
        isLocationUpdating: Bool,
        isNavigationActive: Bool,
        isVehicleMoving: Bool,
        independentWheelSpeedKmh: Double? = nil
    ) -> BackgroundGPSWatchdogDecision {
        guard now.isFinite, isLocationUpdating else {
            movingWithoutNavFixSinceUptime = nil
            lastEvaluateUptime = nil
            resetFreezeWindow(keepAnchor: false)
            return BackgroundGPSWatchdogDecision(backoffTier: backoffTier)
        }

        if lastSystemCallbackUptime <= 0 { lastSystemCallbackUptime = now }
        if lastValidFixUptime <= 0 { lastValidFixUptime = now }
        if lastNavUsableFixUptime <= 0 { lastNavUsableFixUptime = now }

        let evalDt: TimeInterval = {
            defer { lastEvaluateUptime = now }
            guard let prev = lastEvaluateUptime else { return 0 }
            let delta = now - prev
            guard delta.isFinite, delta > 0 else { return 0 }
            return min(delta, 5.0)
        }()

        if let pendingRecovery = pendingRecoveryDiagnosticLog {
            pendingRecoveryDiagnosticLog = nil
            lastDiagnosticLogUptime = now
            return BackgroundGPSWatchdogDecision(
                shouldRestartLocation: false,
                diagnosticLog: pendingRecovery,
                stallReason: nil,
                backoffTier: 0,
                nextRestartCooldownSec: 0,
                stallDurationSec: 0,
                didRecover: true
            )
        }

        // Never restart repeatedly during normal stationary stops.
        guard isVehicleMoving else {
            movingWithoutNavFixSinceUptime = nil
            resetFreezeWindow(keepAnchor: activeStallWasFrozenCoordinate)
            return BackgroundGPSWatchdogDecision(backoffTier: backoffTier)
        }

        // Update independent wheel-speed integration for fast coordinate-freeze detection.
        // Requires fresh coordinate callbacks inside the window so complete callback silence still follows
        // the normal callback-stall contract instead of bypassing navigation 15s + 10s thresholds.
        var isCoordinateFrozen = false
        var freezeDurationSec: TimeInterval = 0
        if let wheelKmh = independentWheelSpeedKmh,
           wheelKmh.isFinite,
           wheelKmh >= Self.freezeDetectMinWheelSpeedKmh {
            if freezeWindowStartUptime == nil {
                freezeWindowStartUptime = now
                freezeIntegratedMeters = 0
            } else if evalDt > 0 {
                freezeIntegratedMeters += (wheelKmh / 3.6) * evalDt
            }
            if let start = freezeWindowStartUptime {
                freezeDurationSec = max(0.0, now - start)
            }
            let hasFreshCoordInWindow = lastFreshCoordUptime.map {
                $0 >= (freezeWindowStartUptime ?? .infinity) && (now - $0) <= Self.validFixMaxFixAgeSec
            } ?? false

            if hasFreshCoordInWindow
                && clusterSampleCount >= 2
                && freezeDurationSec >= freezeThresholdSec
                && freezeIntegratedMeters >= Self.freezeDetectMinExpectedMeters,
               let aLat = clusterAnchorLat, let aLon = clusterAnchorLon,
               let cLat = lastFreshCoordLat, let cLon = lastFreshCoordLon {
                let netDist = GeoCoordMath.haversineMeters(
                    NavigationGeoPoint(latitude: aLat, longitude: aLon),
                    NavigationGeoPoint(latitude: cLat, longitude: cLon)
                )
                let maxAllowedNet = max(
                    Self.freezeDetectMaxNetDisplacementMeters,
                    freezeIntegratedMeters * Self.freezeDetectMaxNetDisplacementRatio
                )
                if netDist.isFinite && netDist < maxAllowedNet {
                    isCoordinateFrozen = true
                }
            }
        } else {
            resetFreezeWindow(keepAnchor: true)
        }

        let callbackAge = max(0.0, now - lastSystemCallbackUptime)
        let validFixAge = max(0.0, now - lastValidFixUptime)
        let navFixAge = max(0.0, now - lastNavUsableFixUptime)

        let hardCooldownRemaining: TimeInterval = lastHardRestartUptime.isFinite
            ? max(0.0, Self.minHardRestartIntervalSec - (now - lastHardRestartUptime))
            : 0.0
        let hardCooldownSatisfied = hardCooldownRemaining <= 0.0

        // Mode 1: Active navigation while moving — monitor all freshness tiers plus wheel-verified coordinate freeze.
        if isNavigationActive {
            let navTimedOut = navFixAge > stallThresholdSec
            guard navTimedOut || isCoordinateFrozen else {
                movingWithoutNavFixSinceUptime = nil
                return BackgroundGPSWatchdogDecision(backoffTier: backoffTier)
            }

            if !isCoordinateFrozen {
                if movingWithoutNavFixSinceUptime == nil {
                    movingWithoutNavFixSinceUptime = now
                }
                let movingStalledDur = now - (movingWithoutNavFixSinceUptime ?? now)
                guard movingStalledDur >= movingSustainSec else {
                    return BackgroundGPSWatchdogDecision(backoffTier: backoffTier, stallDurationSec: navFixAge)
                }
            }

            let effectiveStallDur = isCoordinateFrozen ? freezeDurationSec : navFixAge
            if activeStallStartUptime == nil {
                activeStallStartUptime = max(0.0, now - effectiveStallDur)
                activeStallWasNavigationMode = true
            }
            if isCoordinateFrozen {
                activeStallWasFrozenCoordinate = true
            }
            let reason: BackgroundGPSStallReason = isCoordinateFrozen
                ? .frozenCoordinate
                : classifyNavStallReason(callbackAge: callbackAge, validFixAge: validFixAge)
            let requiredCooldown = max(currentRestartCooldownSec, hardCooldownSatisfied ? 0.0 : Self.minHardRestartIntervalSec)
            let canRestart = hardCooldownSatisfied && (
                consecutiveRestartCount == 0
                    || !lastRestartUptime.isFinite
                    || (now - lastRestartUptime) >= currentRestartCooldownSec
            )
            let canLog = !lastDiagnosticLogUptime.isFinite || (now - lastDiagnosticLogUptime) >= diagnosticLogCooldownSec

            if canRestart {
                consecutiveRestartCount += 1
                backoffTier = min(consecutiveRestartCount, restartBackoffCooldownsSec.count)
                let nextCooldown = currentRestartCooldownSec
                lastRestartUptime = now
                lastHardRestartUptime = now
                lastDiagnosticLogUptime = now
                movingWithoutNavFixSinceUptime = now
                let msg = formatDiagnosticMessage(
                    prefix: "导航移动中定位异常，自动重启位置更新",
                    reason: reason,
                    callbackAge: callbackAge,
                    validFixAge: validFixAge,
                    navFixAge: navFixAge,
                    backoffTier: backoffTier,
                    nextCooldownSec: nextCooldown
                )
                return BackgroundGPSWatchdogDecision(
                    shouldRestartLocation: true,
                    diagnosticLog: msg,
                    stallReason: reason,
                    backoffTier: backoffTier,
                    nextRestartCooldownSec: nextCooldown,
                    stallDurationSec: effectiveStallDur
                )
            }

            if canLog {
                lastDiagnosticLogUptime = now
                let msg = formatDiagnosticMessage(
                    prefix: "导航移动中持续无可用定位（冷却中暂不重启）",
                    reason: reason,
                    callbackAge: callbackAge,
                    validFixAge: validFixAge,
                    navFixAge: navFixAge,
                    backoffTier: backoffTier,
                    nextCooldownSec: requiredCooldown
                )
                return BackgroundGPSWatchdogDecision(
                    shouldRestartLocation: false,
                    diagnosticLog: msg,
                    stallReason: reason,
                    backoffTier: backoffTier,
                    nextRestartCooldownSec: requiredCooldown,
                    stallDurationSec: effectiveStallDur
                )
            }

            return BackgroundGPSWatchdogDecision(
                shouldRestartLocation: false,
                diagnosticLog: nil,
                stallReason: reason,
                backoffTier: backoffTier,
                nextRestartCooldownSec: requiredCooldown,
                stallDurationSec: effectiveStallDur
            )
        }

        // Mode 2: Non-navigation background projection/ride while moving —
        // monitor callback stall, sustained >65m invalid fixes, and wheel-verified coordinate freeze.
        movingWithoutNavFixSinceUptime = nil
        let bgCallbackStalled = callbackAge > stallThresholdSec
        let bgValidFixStalled = validFixAge > stallThresholdSec
        guard backgroundLocationEnabled && (bgCallbackStalled || bgValidFixStalled || isCoordinateFrozen) else {
            return BackgroundGPSWatchdogDecision(backoffTier: backoffTier)
        }

        let stallReason: BackgroundGPSStallReason
        let effectiveStallDur: TimeInterval
        if bgCallbackStalled {
            stallReason = .noSystemCallback
            effectiveStallDur = callbackAge
        } else if bgValidFixStalled {
            stallReason = .invalidAccuracyOver65m
            effectiveStallDur = validFixAge
        } else {
            stallReason = .frozenCoordinate
            effectiveStallDur = freezeDurationSec
        }

        if activeStallStartUptime == nil {
            activeStallStartUptime = max(0.0, now - effectiveStallDur)
            activeStallWasNavigationMode = false
        }
        if stallReason == .frozenCoordinate {
            activeStallWasFrozenCoordinate = true
        }
        let requiredCooldown = max(currentRestartCooldownSec, hardCooldownSatisfied ? 0.0 : Self.minHardRestartIntervalSec)
        let canRestart = hardCooldownSatisfied && (
            consecutiveRestartCount == 0
                || !lastRestartUptime.isFinite
                || (now - lastRestartUptime) >= currentRestartCooldownSec
        )
        let canLog = !lastDiagnosticLogUptime.isFinite || (now - lastDiagnosticLogUptime) >= diagnosticLogCooldownSec

        guard canRestart else {
            var cooldownMsg: String? = nil
            if canLog {
                lastDiagnosticLogUptime = now
                cooldownMsg = String(
                    format: "后台定位持续异常（原因=%@ | 持续=%.1fs | 退避档位=T%d 冷却%.0fs中暂不重启 | 状态=断流中 | 注：根因属待验证假设）",
                    stallReason.chineseDescription,
                    effectiveStallDur,
                    backoffTier,
                    requiredCooldown
                )
            }
            return BackgroundGPSWatchdogDecision(
                shouldRestartLocation: false,
                diagnosticLog: cooldownMsg,
                stallReason: stallReason,
                backoffTier: backoffTier,
                nextRestartCooldownSec: requiredCooldown,
                stallDurationSec: effectiveStallDur
            )
        }

        consecutiveRestartCount += 1
        backoffTier = min(consecutiveRestartCount, restartBackoffCooldownsSec.count)
        let nextCooldown = currentRestartCooldownSec
        lastRestartUptime = now
        lastHardRestartUptime = now
        lastDiagnosticLogUptime = now
        let msg = String(
            format: "后台定位疑似异常（原因=%@ | 持续=%.1fs | 退避档位=T%d 下次冷却=%.0fs | 状态=触发重启 | 注：根因属待验证假设），自动重启位置更新",
            stallReason.chineseDescription,
            effectiveStallDur,
            backoffTier,
            nextCooldown
        )
        return BackgroundGPSWatchdogDecision(
            shouldRestartLocation: true,
            diagnosticLog: msg,
            stallReason: stallReason,
            backoffTier: backoffTier,
            nextRestartCooldownSec: nextCooldown,
            stallDurationSec: effectiveStallDur
        )
    }

    private func classifyNavStallReason(
        callbackAge: TimeInterval,
        validFixAge: TimeInterval
    ) -> BackgroundGPSStallReason {
        if callbackAge > stallThresholdSec {
            return .noSystemCallback
        }
        if let acc = lastObservedAccuracyMeters, (!acc.isFinite || acc < 0 || acc > Self.validFixMaxAccuracyMeters) {
            return .invalidAccuracyOver65m
        }
        if let age = lastObservedFixAgeSec, age > Self.navUsableMaxFixAgeSec {
            return .staleFixAgeForNav
        }
        if validFixAge > stallThresholdSec {
            return .invalidAccuracyOver65m
        }
        if let acc = lastObservedAccuracyMeters, acc > Self.navUsableMaxAccuracyMeters {
            return .degradedAccuracyForNav
        }
        return .staleFixAgeForNav
    }

    private func formatDiagnosticMessage(
        prefix: String,
        reason: BackgroundGPSStallReason,
        callbackAge: TimeInterval,
        validFixAge: TimeInterval,
        navFixAge: TimeInterval,
        backoffTier: Int,
        nextCooldownSec: TimeInterval
    ) -> String {
        let accStr = lastObservedAccuracyMeters.map { String(format: "%.1fm", $0) } ?? "--"
        let fixAgeStr = lastObservedFixAgeSec.map { String(format: "%.1fs", $0) } ?? "--"
        return String(
            format: "%@：原因=%@ | 回调=%.1fs前 有效=%.1fs前 导航可用=%.1fs前 | 退避=T%d(%.0fs) | 最近acc=%@ fixAge=%@ | 注：根因属待验证假设",
            prefix,
            reason.chineseDescription,
            callbackAge,
            validFixAge,
            navFixAge,
            backoffTier,
            nextCooldownSec,
            accStr,
            fixAgeStr
        )
    }
}

// MARK: - Decoupled Navigation Driver (Cross-Platform Parity with Android DecoupledNavigationDriver)

/// Decouples active navigation computation (GPS fix consumption, off-route detection & reroute
/// trigger, arrival detection, voice guidance, and HUD state progression) from video frame
/// rendering.
///
/// Production contract:
/// - When video rendering is active (`.renderAttached`), the render loop drives this coordinator
///   with map tile resolution enabled.
/// - When video rendering is paused (`.backgroundLowFreq`, e.g. screen locked before vehicle
///   unlock/auto-cast, or mid-ride stream disconnect), the 1 Hz telemetry loop drives this
///   coordinator with zero map tile requests and zero canvas rendering.
/// - Both paths share a single synchronized monotonic GPS fix watermark (`lastConsumedFixUptime`)
///   so resuming rendering after background compute NEVER double-consumes the same GPS fix,
///   nor re-emits duplicate reroute/voice/arrival events.
public final class DecoupledNavigationDriver: @unchecked Sendable {
    public enum ComputeMode: String, Equatable, Sendable {
        case renderAttached = "render_attached"
        case backgroundLowFreq = "background_low_freq"

        public var label: String {
            switch self {
            case .renderAttached: return "渲染通道"
            case .backgroundLowFreq: return "1Hz 后台独立驱动"
            }
        }
    }

    public struct StepInput: Sendable {
        public let mode: ComputeMode
        public let wgs84Point: NavigationGeoPoint?
        public let gpsAccuracyMeters: Double
        public let headingDegrees: Double
        public let speedKmh: Double
        public let uptimeSec: TimeInterval
        public let tileZoom: Int
        public let fixUptimeSec: TimeInterval?
        public let simpleMode: Bool
        public let hasValidCourse: Bool
        public let northUp: Bool

        public init(
            mode: ComputeMode,
            wgs84Point: NavigationGeoPoint?,
            gpsAccuracyMeters: Double,
            headingDegrees: Double,
            speedKmh: Double,
            uptimeSec: TimeInterval,
            tileZoom: Int = 17,
            fixUptimeSec: TimeInterval?,
            simpleMode: Bool = false,
            hasValidCourse: Bool = false,
            northUp: Bool = false
        ) {
            self.mode = mode
            self.wgs84Point = wgs84Point
            self.gpsAccuracyMeters = gpsAccuracyMeters
            self.headingDegrees = headingDegrees
            self.speedKmh = speedKmh
            self.uptimeSec = uptimeSec
            self.tileZoom = tileZoom
            self.fixUptimeSec = fixUptimeSec
            self.simpleMode = simpleMode
            self.hasValidCourse = hasValidCourse
            self.northUp = northUp
        }
    }

    public struct StepResult: Sendable {
        public let updateOutput: CyclingNavigationEngine.UpdateOutput
        public let consumedFreshFix: Bool
        public let duplicateFixSkipped: Bool
        public let arrived: Bool
        public let rerouteOriginGcj: NavigationGeoPoint?
        public let shouldPublishHud: Bool
        public let remainingWaypoints: [NavigationWaypoint]
    }

    public struct DiagnosticsSnapshot: Equatable, Sendable {
        public let activeMode: ComputeMode?
        public let lastConsumedFixUptimeSec: TimeInterval
        public let consumedFreshFixCount: UInt64
        public let duplicateFixSkipCount: UInt64
        public let backgroundComputeTicks: UInt64
        public let renderComputeTicks: UInt64
    }

    public static let fixDedupEpsilonSec: TimeInterval = 1e-4
    public static let hudPublishIntervalSec: TimeInterval = 0.6
    public static let diagLogMinIntervalSec: TimeInterval = 15.0

    private let navEngine: CyclingNavigationEngine
    private let onDiagnosticLog: (@Sendable (String) -> Void)?
    private let lock = NSLock()

    private var activeMode: ComputeMode?
    private var lastConsumedFixUptime: TimeInterval = -.infinity
    private var lastReportedNavStatus: NavigationStatus?
    private var lastReportedNavUptime: TimeInterval = 0.0
    private var lastDiagReason: String?
    private var lastDiagLogUptime: TimeInterval = -.infinity
    private var suppressedDiagCount: UInt64 = 0

    private var consumedFreshFixCount: UInt64 = 0
    private var duplicateFixSkipCount: UInt64 = 0
    private var backgroundComputeTicks: UInt64 = 0
    private var renderComputeTicks: UInt64 = 0

    public init(
        navEngine: CyclingNavigationEngine,
        onDiagnosticLog: (@Sendable (String) -> Void)? = nil
    ) {
        self.navEngine = navEngine
        self.onDiagnosticLog = onDiagnosticLog
    }

    public func diagnostics() -> DiagnosticsSnapshot {
        lock.withLock {
            DiagnosticsSnapshot(
                activeMode: activeMode,
                lastConsumedFixUptimeSec: lastConsumedFixUptime,
                consumedFreshFixCount: consumedFreshFixCount,
                duplicateFixSkipCount: duplicateFixSkipCount,
                backgroundComputeTicks: backgroundComputeTicks,
                renderComputeTicks: renderComputeTicks
            )
        }
    }

    public func resetSessionState() {
        lock.withLock {
            lastConsumedFixUptime = -.infinity
            lastReportedNavStatus = nil
            lastReportedNavUptime = 0.0
            lastDiagReason = nil
            lastDiagLogUptime = -.infinity
            suppressedDiagCount = 0
        }
    }

    public func markArrivedReported(uptimeSec: TimeInterval) {
        lock.withLock {
            lastReportedNavStatus = .idle
            lastReportedNavUptime = uptimeSec
        }
    }

    /// Executes one synchronized navigation computation tick.
    /// In `.backgroundLowFreq`, `resolveTileAlignment` is never invoked so no map tiles or
    /// canvas bitmaps are touched while video rendering is paused.
    public func step(
        input: StepInput,
        resolveTileAlignment: (NavigationTileQuery) -> NavigationTileAlignment? = { _ in nil }
    ) -> StepResult {
        var modeTransitionLog: String?
        var periodicDiagLog: String?

        let result: StepResult = lock.withLock {
            let prevMode = activeMode
            if prevMode != input.mode {
                activeMode = input.mode
                switch (prevMode, input.mode) {
                case (nil, .backgroundLowFreq):
                    modeTransitionLog = "渲染已暂停，导航计算启动 1Hz 后台独立驱动（不空跑视频帧渲染）"
                case (.renderAttached?, .backgroundLowFreq):
                    modeTransitionLog = "渲染暂停/断屏，导航计算已无缝切换至 1Hz 后台独立驱动（持续推进偏航与语音引导）"
                case (.backgroundLowFreq?, .renderAttached):
                    modeTransitionLog = "视频渲染已恢复，导航计算无缝切回渲染通道（单调时间戳去重，累计后台推进=\(backgroundComputeTicks)次）"
                default:
                    break
                }
            }

            if input.mode == .backgroundLowFreq {
                backgroundComputeTicks &+= 1
            } else {
                renderComputeTicks &+= 1
            }

            let fixUptime = input.fixUptimeSec
            let isDuplicateFix: Bool
            let consumedFreshFix: Bool
            if input.wgs84Point != nil, let fu = fixUptime, fu.isFinite {
                if fu > lastConsumedFixUptime + Self.fixDedupEpsilonSec {
                    lastConsumedFixUptime = fu
                    consumedFreshFixCount &+= 1
                    consumedFreshFix = true
                    isDuplicateFix = false
                } else {
                    duplicateFixSkipCount &+= 1
                    consumedFreshFix = false
                    isDuplicateFix = true
                }
            } else {
                consumedFreshFix = (input.wgs84Point != nil && fixUptime == nil)
                isDuplicateFix = false
            }

            let effectiveTileResolver: (NavigationTileQuery) -> NavigationTileAlignment? = { query in
                if input.mode == .backgroundLowFreq {
                    return nil
                }
                return resolveTileAlignment(query)
            }

            let navOut = navEngine.update(
                wgs84Point: input.wgs84Point,
                gpsAccuracyMeters: input.gpsAccuracyMeters,
                headingDegrees: input.headingDegrees,
                speedKmh: input.speedKmh,
                uptime: input.uptimeSec,
                tileZoom: input.tileZoom,
                fixUptime: fixUptime,
                simpleMode: input.simpleMode,
                hasValidCourse: input.hasValidCourse,
                northUp: input.northUp,
                resolveTileAlignment: effectiveTileResolver
            )

            if input.mode == .backgroundLowFreq {
                let diagReason: String? = {
                    if input.wgs84Point == nil { return "bg_nav_no_gps_fix" }
                    if isDuplicateFix { return "bg_nav_duplicate_fix" }
                    return nil
                }()
                if let diagReason {
                    let detail = (diagReason == "bg_nav_no_gps_fix")
                        ? "后台导航 1Hz 驱动运行中，暂未收到有效 GPS 定位点"
                        : "后台导航 1Hz 驱动跳过重复时间戳定位（已拦截重复消费=\(duplicateFixSkipCount)次）"
                    periodicDiagLog = buildRateLimitedDiagLocked(
                        reason: diagReason,
                        now: input.uptimeSec,
                        detail: detail
                    )
                } else if let recovered = lastDiagReason {
                    let suppressed = suppressedDiagCount
                    lastDiagReason = nil
                    suppressedDiagCount = 0
                    lastDiagLogUptime = input.uptimeSec
                    periodicDiagLog = "后台导航定位恢复正常消费（此前状态=\(recovered)，期间限频折叠=\(suppressed)次）"
                }
            }

            let arrived = (navOut.hudState.status == .arrived)
            let rerouteGcj = (!arrived && navOut.shouldRequestReroute) ? navOut.currentGcj02 : nil
            let shouldPublishHud = !arrived && (
                lastReportedNavStatus != navOut.hudState.status
                    || (input.uptimeSec - lastReportedNavUptime) >= Self.hudPublishIntervalSec
            )
            if shouldPublishHud {
                lastReportedNavStatus = navOut.hudState.status
                lastReportedNavUptime = input.uptimeSec
            }
            let remainingWaypoints = shouldPublishHud ? navEngine.remainingWaypoints : []

            return StepResult(
                updateOutput: navOut,
                consumedFreshFix: consumedFreshFix,
                duplicateFixSkipped: isDuplicateFix,
                arrived: arrived,
                rerouteOriginGcj: rerouteGcj,
                shouldPublishHud: shouldPublishHud,
                remainingWaypoints: remainingWaypoints
            )
        }

        if let modeTransitionLog {
            onDiagnosticLog?(modeTransitionLog)
        }
        if let periodicDiagLog {
            onDiagnosticLog?(periodicDiagLog)
        }
        return result
    }

    private func buildRateLimitedDiagLocked(reason: String, now: TimeInterval, detail: String) -> String? {
        let reasonChanged = (lastDiagReason != reason)
        if reasonChanged || !lastDiagLogUptime.isFinite || (now - lastDiagLogUptime) >= Self.diagLogMinIntervalSec {
            let suppressed = suppressedDiagCount
            lastDiagReason = reason
            lastDiagLogUptime = now
            suppressedDiagCount = 0
            if !reasonChanged && suppressed > 0 {
                return "\(detail)（近15s折叠=\(suppressed)次）"
            }
            return detail
        }
        suppressedDiagCount &+= 1
        return nil
    }
}
