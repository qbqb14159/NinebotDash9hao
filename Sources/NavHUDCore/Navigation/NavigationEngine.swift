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
    private var pendingAdvanceStep: Int?
    private var pendingAdvanceHits: Int = 0
    private var lastGoodLocationGCJ02: GeoCoordinate?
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
        pendingAdvanceStep = nil
        pendingAdvanceHits = 0
        lastGoodLocationGCJ02 = nil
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
            mapMetersPerPixel: hudState.mapMetersPerPixel,
            mapSafePanRadiusMeters: hudState.mapSafePanRadiusMeters
        )
    }

    public func stopNavigation() {
        activeRoute = nil
        currentStepIndex = 0
        offRouteSince = nil
        arrivedSinceUptime = nil
        pendingAdvanceStep = nil
        pendingAdvanceHits = 0
        lastGoodLocationGCJ02 = nil
        hudState = .freeCruise()
    }

    public func updateMapSnapshot(
        _ image: CGImage?,
        centerGCJ02: GeoCoordinate?,
        metersPerPixel: Double,
        safePanRadiusMeters: Double = 0,
        isWeakNetwork: Bool
    ) {
        hudState.mapSnapshotImage = image
        hudState.mapCenterGCJ02 = centerGCJ02
        hudState.mapMetersPerPixel = metersPerPixel
        hudState.mapSafePanRadiusMeters = safePanRadiusMeters
        hudState.isWeakNetwork = isWeakNetwork
    }

    /// 用新的定位点更新导航状态；若触发偏航重算则返回 `RerouteTrigger`
    @discardableResult
    public func updateLocation(
        wgs84: GeoCoordinate,
        speedKmh: Double,
        uptime: TimeInterval,
        alreadyGCJ02: Bool = false,
        courseDegrees: Double? = nil,
        horizontalAccuracy: Double? = nil
    ) -> RerouteTrigger? {
        guard wgs84.isValid else { return nil }
        if let acc = horizontalAccuracy, acc < 0 || acc > 50.0 {
            return nil
        }

        let gcj = alreadyGCJ02 ? wgs84 : CoordinateTransform.wgs84ToGCJ02(wgs84)
        let inferredCourse: Double?
        if let c = courseDegrees, c >= 0, c.isFinite {
            inferredCourse = c
        } else if let prev = lastGoodLocationGCJ02,
                  CoordinateTransform.distanceMeters(from: prev, to: gcj) >= 3.0 {
            inferredCourse = CoordinateTransform.bearingDegrees(from: prev, to: gcj)
        } else {
            inferredCourse = nil
        }
        lastGoodLocationGCJ02 = gcj
        hudState.currentLocationGCJ02 = gcj

        guard let route = activeRoute, !route.steps.isEmpty else {
            hudState.isNavigating = false
            hudState.maneuver = .freeCruise
            return nil
        }

        let currentMatch = bestSegmentMatch(for: gcj, in: route.steps[currentStepIndex].polyline)
        let currentRemainingBeforeAdvance = remainingDistance(in: route.steps[currentStepIndex], match: currentMatch)

        let searchUpper = min(route.steps.count - 1, currentStepIndex + 5)
        var bestStep = currentStepIndex
        var bestMatch = currentMatch

        if currentStepIndex < searchUpper {
            for sIdx in (currentStepIndex + 1)...searchUpper {
                let candidate = bestSegmentMatch(for: gcj, in: route.steps[sIdx].polyline)
                if candidate.distance < bestMatch.distance {
                    bestStep = sIdx
                    bestMatch = candidate
                }
            }
        }

        var activeMatch = currentMatch
        if bestStep > currentStepIndex {
            let headingAligned: Bool
            if let course = inferredCourse, let segBearing = bestMatch.segmentBearing {
                headingAligned = Self.angularDeltaDegrees(course, segBearing) <= 65.0
            } else {
                headingAligned = true
            }
            let decisivelyCloser = (bestMatch.distance + 10.0) < currentMatch.distance
            let passedOrNearTurn = currentRemainingBeforeAdvance <= 35.0
            let immediateNextTurnPass = bestStep == currentStepIndex + 1
                && currentRemainingBeforeAdvance <= 20.0
                && bestMatch.distance <= 20.0
                && headingAligned

            if immediateNextTurnPass {
                currentStepIndex = bestStep
                activeMatch = bestMatch
                pendingAdvanceStep = nil
                pendingAdvanceHits = 0
            } else if headingAligned && (passedOrNearTurn || decisivelyCloser || currentMatch.distance > 35.0) {
                if pendingAdvanceStep == bestStep {
                    pendingAdvanceHits += 1
                } else {
                    pendingAdvanceStep = bestStep
                    pendingAdvanceHits = 1
                }
                if pendingAdvanceHits >= 2 {
                    currentStepIndex = bestStep
                    activeMatch = bestMatch
                    pendingAdvanceStep = nil
                    pendingAdvanceHits = 0
                }
            } else {
                pendingAdvanceStep = nil
                pendingAdvanceHits = 0
            }
        } else {
            pendingAdvanceStep = nil
            pendingAdvanceHits = 0
        }

        let step = route.steps[currentStepIndex]
        let remainingInStep = remainingDistance(in: step, match: activeMatch)

        var futureDistance = 0.0
        var futureDuration = 0.0
        if currentStepIndex + 1 < route.steps.count {
            for idx in (currentStepIndex + 1)..<route.steps.count {
                futureDistance += route.steps[idx].distanceMeters
                futureDuration += route.steps[idx].durationSeconds
            }
        }
        let totalRemaining = max(0, remainingInStep + futureDistance)

        let distToDest = CoordinateTransform.distanceMeters(from: gcj, to: route.destination)
        let isNearFinalLeg = currentStepIndex >= max(0, route.steps.count - 2) || totalRemaining <= 100.0
        if distToDest <= 25.0 && isNearFinalLeg {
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
            hudState.actionText = "已到达"
            hudState.remainingDistanceMeters = distToDest
            hudState.remainingDurationSeconds = 0
            hudState.isOffRoute = false
            return nil
        } else {
            arrivedSinceUptime = nil
        }

        let speedMetersPerSec = max(speedKmh / 3.6, 5.0)
        let currentStepRemainingSec = remainingInStep / speedMetersPerSec
        let etaSec = max(30.0, currentStepRemainingSec + futureDuration)

        let isSnapped = activeMatch.distance <= 25.0 && activeMatch.projectedPoint != nil
        hudState.isLocationSnapped = isSnapped
        hudState.matchedLocationGCJ02 = isSnapped ? activeMatch.projectedPoint : nil

        var upcoming: [GeoCoordinate] = []
        if let snappedStart = activeMatch.projectedPoint {
            upcoming.append(snappedStart)
        } else if let firstPt = step.polyline.first {
            upcoming.append(firstPt)
        }
        if activeMatch.segmentIndex + 1 < step.polyline.count {
            upcoming.append(contentsOf: step.polyline[(activeMatch.segmentIndex + 1)...])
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
        let effectiveMatchDistance = min(activeMatch.distance, bestMatch.distance)
        if effectiveMatchDistance < Double.greatestFiniteMagnitude && effectiveMatchDistance > offRouteThresholdMeters {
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

    private struct SegmentMatch {
        let segmentIndex: Int
        let t: Double
        let distance: Double
        let projectedPoint: GeoCoordinate?
        let segmentBearing: Double?
    }

    private func bestSegmentMatch(for point: GeoCoordinate, in poly: [GeoCoordinate]) -> SegmentMatch {
        guard poly.count >= 2 else {
            return SegmentMatch(segmentIndex: 0, t: 0, distance: Double.greatestFiniteMagnitude, projectedPoint: poly.first, segmentBearing: nil)
        }
        var bestIdx = 0
        var bestT = 0.0
        var bestDist = Double.greatestFiniteMagnitude
        for i in 0..<(poly.count - 1) {
            let (dist, t) = CoordinateTransform.distanceToSegment(point: point, start: poly[i], end: poly[i + 1])
            if dist < bestDist {
                bestDist = dist
                bestIdx = i
                bestT = t
            }
        }
        let a = poly[bestIdx]
        let b = poly[bestIdx + 1]
        let proj = GeoCoordinate(
            latitude: a.latitude + (b.latitude - a.latitude) * bestT,
            longitude: a.longitude + (b.longitude - a.longitude) * bestT
        )
        let bearing = CoordinateTransform.distanceMeters(from: a, to: b) >= 1.0
            ? CoordinateTransform.bearingDegrees(from: a, to: b)
            : nil
        return SegmentMatch(segmentIndex: bestIdx, t: bestT, distance: bestDist, projectedPoint: proj, segmentBearing: bearing)
    }

    private func remainingDistance(in step: NavStep, match: SegmentMatch) -> Double {
        guard step.polyline.count >= 2, match.segmentIndex < step.polyline.count - 1 else {
            return step.distanceMeters
        }
        var total = 0.0
        let segLen = CoordinateTransform.distanceMeters(from: step.polyline[match.segmentIndex], to: step.polyline[match.segmentIndex + 1])
        total += segLen * (1.0 - match.t)
        if match.segmentIndex + 1 < step.polyline.count - 1 {
            for i in (match.segmentIndex + 1)..<(step.polyline.count - 1) {
                total += CoordinateTransform.distanceMeters(from: step.polyline[i], to: step.polyline[i + 1])
            }
        }
        return total
    }

    private static func angularDeltaDegrees(_ a: Double, _ b: Double) -> Double {
        let diff = abs((a - b).truncatingRemainder(dividingBy: 360.0))
        return diff > 180.0 ? (360.0 - diff) : diff
    }
}
