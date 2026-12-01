import Foundation
import XCTest
@testable import NavHUDCore

final class NavigationTests: XCTestCase {
    func testWGS84ToGCJ02ShiftInBeijing() {
        let wgs = GeoCoordinate(latitude: 39.9087, longitude: 116.3975)
        let gcj = CoordinateTransform.wgs84ToGCJ02(wgs)
        let offset = CoordinateTransform.distanceMeters(from: wgs, to: gcj)
        // 北京地区火星坐标偏移通常在 450m~650m 之间
        XCTAssertGreaterThan(offset, 300)
        XCTAssertLessThan(offset, 800)

        let roundtrip = CoordinateTransform.gcj02ToWGS84(gcj)
        XCTAssertLessThan(CoordinateTransform.distanceMeters(from: wgs, to: roundtrip), 10)
    }

    func testAmapV5ElectrobikeRouteAndInputTipsParsing() throws {
        let tipsJSON = """
        {
          "status": "1",
          "info": "OK",
          "tips": [
            {"id": "B001", "name": "望京SOHO", "district": "北京市朝阳区", "address": "阜通东大街10号", "location": "116.480881,39.996794"}
          ]
        }
        """.data(using: .utf8)!

        let tips = try AmapWebService.parseInputTipsJSON(tipsJSON)
        XCTAssertEqual(tips.count, 1)
        XCTAssertEqual(tips[0].name, "望京SOHO")
        XCTAssertEqual(tips[0].location.longitude, 116.480881, accuracy: 0.0001)

        let routeJSON = """
        {
          "status": "1",
          "info": "OK",
          "route": {
            "paths": [{
              "distance": "1200",
              "cost": {"duration": "240"},
              "steps": [
                {
                  "instruction": "沿望京街向北骑行300米左转",
                  "road_name": "望京街",
                  "step_distance": "300",
                  "navi": {"action": "左转"},
                  "polyline": "116.472000,39.998500;116.472000,40.001200"
                },
                {
                  "instruction": "沿阜荣街辅路向西骑行900米到达终点",
                  "road_name": "阜荣街辅路",
                  "step_distance": "900",
                  "navi": {"action": "直行"},
                  "polyline": "116.472000,40.001200;116.462000,40.001200"
                }
              ]
            }]
          }
        }
        """.data(using: .utf8)!

        let route = try AmapWebService.parseRouteV5JSON(
            routeJSON,
            destinationName: "望京SOHO",
            destination: GeoCoordinate(latitude: 40.0012, longitude: 116.4620),
            mode: .electrobike
        )
        XCTAssertEqual(route.steps.count, 2)
        XCTAssertEqual(route.totalDistanceMeters, 1200, accuracy: 0.1)
        XCTAssertEqual(route.steps[0].maneuver, .turnLeft)
        XCTAssertEqual(route.steps[1].roadName, "阜荣街辅路")
    }

    func testNavigationEngineProgressAndOffRouteRerouteTrigger() {
        let p0 = GeoCoordinate(latitude: 39.9985, longitude: 116.4720)
        let p1 = GeoCoordinate(latitude: 40.0012, longitude: 116.4720)
        let p2 = GeoCoordinate(latitude: 40.0012, longitude: 116.4670)
        let route = NavRoute(
            destinationName: "测试终点",
            destination: p2,
            mode: .electrobike,
            totalDistanceMeters: 730,
            totalDurationSeconds: 160,
            steps: [
                // 高德 v5 真实语义：steps[0].action 为骑完本段末尾路口要做的动作（左转），steps[1].action 为下一段末尾动作（右转）
                NavStep(instruction: "沿望京街向北骑行300米左转", roadName: "望京街", action: "左转", maneuver: .turnLeft, distanceMeters: 300, durationSeconds: 60, polyline: [p0, p1]),
                NavStep(instruction: "沿阜荣街向西骑行430米右转", roadName: "阜荣街", action: "右转", maneuver: .turnRight, distanceMeters: 430, durationSeconds: 100, polyline: [p1, p2])
            ]
        )

        let engine = NavigationEngine(offRouteThresholdMeters: 45, offRouteConfirmSeconds: 3, rerouteCooldownSeconds: 10)
        engine.startNavigation(route: route)
        XCTAssertEqual(engine.hudState.maneuver, .turnLeft)
        XCTAssertEqual(engine.hudState.roadName, "阜荣街")

        // 正常在路线中点：不触发偏航，且必须显示当前段末尾的「左转」，绝不错位成下一段的「右转」
        let mid = GeoCoordinate(latitude: 40.0000, longitude: 116.4720)
        let noTrigger = engine.updateLocation(wgs84: mid, speedKmh: 30, uptime: 1.0, alreadyGCJ02: true)
        XCTAssertNil(noTrigger)
        XCTAssertFalse(engine.hudState.isOffRoute)
        XCTAssertEqual(engine.hudState.maneuver, .turnLeft)

        // 偏离路线约 120 米并持续超过 3 秒 -> 触发自动偏航重算
        let offRoad = GeoCoordinate(latitude: 40.0000, longitude: 116.4738)
        XCTAssertNil(engine.updateLocation(wgs84: offRoad, speedKmh: 25, uptime: 5.0, alreadyGCJ02: true))
        XCTAssertTrue(engine.hudState.isOffRoute)
        let reroute = engine.updateLocation(wgs84: offRoad, speedKmh: 25, uptime: 8.5, alreadyGCJ02: true)
        XCTAssertNotNil(reroute)
        XCTAssertEqual(reroute?.destinationName, "测试终点")
    }
}
