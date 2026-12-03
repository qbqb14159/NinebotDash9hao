import CoreGraphics
import Foundation

/// 实时骑行导航状态追踪引擎：
/// - 将实时 GPS (WGS-84) 转换到 GCJ-02 并吸附匹配到高德骑行路线
/// - 自动推进当前路口 step、计算下一转向距离、剩余总里程与 ETA
/// - 检测连续偏航（> 45m 持续 3 秒）并触发带冷却保护的自动重算
public final class NavigationEngine {
    public struct RerouteTrigger: Equatable, Sendable {
        public let originGCJ02: GeoCoordinate
        public let destinationGCJ02: GeoCoordinate
        public let destinationName: String
        public let mode: CyclingRouteMode
    }

    public private(set) var activeRoute: NavRoute?
    public private(set) var currentStepIndex: Int = 0
    public private(set) var hudState: NavHUDState = .freeCruise()

    private let offRouteThresholdMeters: Double
    private let offRouteConfirmSeconds: TimeInterval
    private let rerouteCooldownSeconds: TimeInterval

    private var offRouteSince: TimeInterval?
    private var lastRerouteTriggeredAt: TimeInterval = -.infinity
    private var arrivedSinceUptime: TimeInterval?
    /// 抵达终点持续 3 秒自动结束导航标志（供 AppCoordinator 同步收起状态）
    public private(set) var didAutoArrive: Bool = false

    public init(
        offRouteThresholdMeters: Double = 45.0,
        offRouteConfirmSeconds: TimeInterval = 3.0,
        rerouteCooldownSeconds: TimeInterval = 12.0
    ) {
        self.offRouteThresholdMeters = offRouteThresholdMeters
        self.offRouteConfirmSeconds = offRouteConfirmSeconds
        self.rerouteCooldownSeconds = rerouteCooldownSeconds
    }

    public func startNavigation(route: NavRoute) {
        activeRoute = route
        currentStepIndex = 0
        offRouteSince = nil
        arrivedSinceUptime = nil
        didAutoArrive = false
        let firstStep = route.steps.first
        let nextStep = route.steps.count > 1 ? route.steps[1] : nil
        // 高德 v5 API 规范：steps[i].action 是骑完第 i 段路末尾即将执行的转向动作，nextStep.roadName 是转弯后进入的路名
        let initialManeuver: ManeuverType
        if nextStep == nil && (firstStep?.distanceMeters ?? route.totalDistanceMeters) < 60.0 {
            initialManeuver = .destination
        } else {
            initialManeuver = firstStep?.maneuver ?? .straight
        }
        hudState = NavHUDState(
            isNavigating: true,
            maneuver: initialManeuver,
            distanceToTurnMeters: firstStep?.distanceMeters ?? route.totalDistanceMeters,
            roadName: nextStep?.roadName.isEmpty == false ? (nextStep?.roadName ?? "") : (firstStep?.roadName ?? route.destinationName),
            actionText: firstStep?.action.isEmpty == false ? (firstStep?.action ?? "直行") : initialManeuver.chineseVerb,
            remainingDistanceMeters: route.totalDistanceMeters,
            remainingDurationSeconds: route.totalDurationSeconds,
            isOffRoute: false,
            isWeakNetwork: false,
            currentLocationGCJ02: route.fullPolyline.first,
            upcomingPolylineGCJ02: Array(route.fullPolyline.prefix(60)),
            mapSnapshotImage: hudState.mapSnapshotImage,
            mapCenterGCJ02: hudState.mapCenterGCJ02,
            mapMetersPerPixel: hudState.mapMetersPerPixel
        )
    }

    public func stopNavigation() {
        activeRoute = nil
        currentStepIndex = 0
        offRouteSince = nil
        hudState = .freeCruise()
    }

    public func updateMapSnapshot(_ image: CGImage?, centerGCJ02: GeoCoordinate?, metersPerPixel: Double, isWeakNetwork: Bool) {
        hudState.mapSnapshotImage = image
        hudState.mapCenterGCJ02 = centerGCJ02
        hudState.mapMetersPerPixel = metersPerPixel
        hudState.isWeakNetwork = isWeakNetwork
    }

    /// 用新的定位点更新导航状态；若触发偏航重算则返回 `RerouteTrigger`
    @discardableResult
    public func updateLocation(
        wgs84: GeoCoordinate,
        speedKmh: Double,
        uptime: TimeInterval,
        alreadyGCJ02: Bool = false
    ) -> RerouteTrigger? {
        let gcj = alreadyGCJ02 ? wgs84 : CoordinateTransform.wgs84ToGCJ02(wgs84)
        hudState.currentLocationGCJ02 = gcj

        guard let route = activeRoute, !route.steps.isEmpty else {
            hudState.isNavigating = false
            hudState.maneuver = .freeCruise
            return nil
        }

        // 检查是否到达终点（25 米以内）
        let distToDest = CoordinateTransform.distanceMeters(from: gcj, to: route.destination)
        if distToDest <= 25.0 {
            if let since = arrivedSinceUptime {
                if (uptime - since) >= 3.0 {
                    didAutoArrive = true
                    stopNavigation()
                    return nil
                }
            } else {
                arrivedSinceUptime = uptime
            }
            hudState.isNavigating = true
            hudState.maneuver = .destination
            hudState.distanceToTurnMeters = distToDest
            hudState.roadName = route.destinationName
            hudState.actionText = "到达终点"
            hudState.remainingDistanceMeters = distToDest
            hudState.remainingDurationSeconds = 0
            hudState.isOffRoute = false
            return nil
        } else {
            arrivedSinceUptime = nil
        }

        // 在当前及后续 5 个 step 内寻找最近路段（兼容城市连续短路口与短暂定位漂移）
        let searchUpper = min(route.steps.count - 1, currentStepIndex + 5)
        var bestStep = currentStepIndex
        var bestSegIndex = 0
        var bestT = 0.0
        var bestDistance = Double.greatestFiniteMagnitude

        for sIdx in currentStepIndex...searchUpper {
            let poly = route.steps[sIdx].polyline
            guard poly.count >= 2 else { continue }
            for i in 0..<(poly.count - 1) {
                let (dist, t) = CoordinateTransform.distanceToSegment(point: gcj, start: poly[i], end: poly[i + 1])
                if dist < bestDistance {
                    bestDistance = dist
                    bestStep = sIdx
                    bestSegIndex = i
                    bestT = t
                }
            }
        }

        // 推进 step
        if bestStep > currentStepIndex {
            currentStepIndex = bestStep
        }

        // 计算当前 step 剩余距离（到下一转向点）
        let step = route.steps[currentStepIndex]
        var remainingInStep = 0.0
        if step.polyline.count >= 2 && bestSegIndex < step.polyline.count - 1 {
            let segLen = CoordinateTransform.distanceMeters(from: step.polyline[bestSegIndex], to: step.polyline[bestSegIndex + 1])
            remainingInStep += segLen * (1.0 - bestT)
            if bestSegIndex + 1 < step.polyline.count - 1 {
                for i in (bestSegIndex + 1)..<(step.polyline.count - 1) {
                    remainingInStep += CoordinateTransform.distanceMeters(from: step.polyline[i], to: step.polyline[i + 1])
                }
            }
        } else {
            remainingInStep = step.distanceMeters
        }

        // 计算后续 step 剩余里程与时间
        var futureDistance = 0.0
        var futureDuration = 0.0
        if currentStepIndex + 1 < route.steps.count {
            for idx in (currentStepIndex + 1)..<route.steps.count {
                futureDistance += route.steps[idx].distanceMeters
                futureDuration += route.steps[idx].durationSeconds
            }
        }
        let totalRemaining = max(0, remainingInStep + futureDistance)
        let speedMetersPerSec = max(speedKmh / 3.6, 5.0) // 保底 18 km/h 电动自行车巡航均速
        let currentStepRemainingSec = remainingInStep / speedMetersPerSec
        let etaSec = max(30.0, currentStepRemainingSec + futureDuration)

        // 构建前方局部轨迹供 HUD 渲染电光路线
        var upcoming: [GeoCoordinate] = [gcj]
        if bestSegIndex + 1 < step.polyline.count {
            upcoming.append(contentsOf: step.polyline[(bestSegIndex + 1)...])
        }
        if currentStepIndex + 1 < route.steps.count {
            for idx in (currentStepIndex + 1)..<min(route.steps.count, currentStepIndex + 4) {
                upcoming.append(contentsOf: route.steps[idx].polyline)
            }
        }

        // 高德 v5 API 规范：当前 step.maneuver / step.action 即为本段末尾即将到达路口的转向动作；
        // 仅在最后一段且距终点 < 60m 时切换为「到达终点」；转弯后驶入的路名优先取 nextStep.roadName。
        let nextStep = (currentStepIndex + 1 < route.steps.count) ? route.steps[currentStepIndex + 1] : nil
        let maneuver: ManeuverType
        let actionText: String
        if nextStep == nil && remainingInStep < 60.0 {
            maneuver = .destination
            actionText = "到达终点"
        } else {
            maneuver = step.maneuver
            actionText = step.action.isEmpty ? step.maneuver.chineseVerb : step.action
        }
        let roadName: String
        if let nextRoad = nextStep?.roadName, !nextRoad.isEmpty {
            roadName = nextRoad
        } else if !step.roadName.isEmpty {
            roadName = step.roadName
        } else {
            roadName = route.destinationName
        }

        // 偏航检测（若当前窗口所有 step 均缺少有效折线，不误判偏航死循环）
        var reroute: RerouteTrigger?
        if bestDistance < Double.greatestFiniteMagnitude && bestDistance > offRouteThresholdMeters {
            hudState.isOffRoute = true
            if offRouteSince == nil {
                offRouteSince = uptime
            } else if let since = offRouteSince,
                      (uptime - since) >= offRouteConfirmSeconds,
                      (uptime - lastRerouteTriggeredAt) >= rerouteCooldownSeconds {
                lastRerouteTriggeredAt = uptime
                offRouteSince = nil
                reroute = RerouteTrigger(
                    originGCJ02: gcj,
                    destinationGCJ02: route.destination,
                    destinationName: route.destinationName,
                    mode: route.mode
                )
            }
        } else {
            hudState.isOffRoute = false
            offRouteSince = nil
        }

        hudState.isNavigating = true
        hudState.maneuver = maneuver
        hudState.distanceToTurnMeters = remainingInStep
        hudState.roadName = roadName
        hudState.actionText = actionText
        hudState.remainingDistanceMeters = totalRemaining
        hudState.remainingDurationSeconds = etaSec
        hudState.upcomingPolylineGCJ02 = Array(upcoming.prefix(80))

        return reroute
    }
}
