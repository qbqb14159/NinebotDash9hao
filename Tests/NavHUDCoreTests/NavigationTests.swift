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

    func testBuildDirectionURLAlternativeRouteParam() throws {
        let origin = GeoCoordinate(latitude: 39.9985, longitude: 116.4720)
        let dest = GeoCoordinate(latitude: 40.0100, longitude: 116.4500)

        let singleURL = try AmapWebService.buildDirectionURL(
            from: origin,
            to: dest,
            mode: .electrobike,
            apiKey: "test-key",
            alternativeRouteCount: 1
        )
        XCTAssertFalse(singleURL.absoluteString.contains("alternative_route="))

        let tripleURL = try AmapWebService.buildDirectionURL(
            from: origin,
            to: dest,
            mode: .electrobike,
            apiKey: "test-key",
            alternativeRouteCount: 3
        )
        XCTAssertTrue(tripleURL.absoluteString.contains("alternative_route=3"))

        let clampedURL = try AmapWebService.buildDirectionURL(
            from: origin,
            to: dest,
            mode: .bicycling,
            apiKey: "test-key",
            alternativeRouteCount: 9
        )
        XCTAssertTrue(clampedURL.absoluteString.contains("/v5/direction/bicycling"))
        XCTAssertTrue(clampedURL.absoluteString.contains("alternative_route=3"))
    }

    func testParseMultipleCandidateRoutesDeduplicationAndLabels() throws {
        let multiJSON = """
        {
          "status": "1",
          "info": "OK",
          "infocode": "10000",
          "route": {
            "paths": [
              {
                "distance": "2400",
                "duration": "540",
                "strategy": "",
                "cost": { "duration": "540", "traffic_lights": "6" },
                "steps": [
                  {
                    "instruction": "沿望京街骑行",
                    "road_name": "望京街",
                    "step_distance": "1500",
                    "polyline": "116.4720,39.9985;116.4680,40.0010"
                  },
                  {
                    "instruction": "沿无名道路骑行",
                    "road_name": "无名道路",
                    "step_distance": "200",
                    "polyline": "116.4680,40.0010;116.4660,40.0015"
                  },
                  {
                    "instruction": "沿阜荣街骑行",
                    "road_name": "阜荣街",
                    "step_distance": "700",
                    "polyline": "116.4660,40.0015;116.4620,40.0020"
                  }
                ]
              },
              {
                "distance": "2402",
                "duration": "542",
                "cost": { "duration": "542", "traffic_lights": "6" },
                "steps": [
                  { "instruction": "沿望京街骑行", "road_name": "望京街", "step_distance": "1500", "polyline": "116.4720,39.9985;116.4680,40.0010" },
                  { "instruction": "沿无名道路骑行", "road_name": "无名道路", "step_distance": "200", "polyline": "116.4680,40.0010;116.4660,40.0015" },
                  { "instruction": "沿阜荣街骑行", "road_name": "阜荣街", "step_distance": "702", "polyline": "116.4660,40.0015;116.4620,40.0020" }
                ]
              },
              {
                "distance": "2100",
                "duration": "600",
                "cost": { "duration": "600", "traffic_lights": "5" },
                "steps": [
                  { "instruction": "沿广顺南大街骑行", "road_name": "广顺南大街", "step_distance": "2100", "polyline": "116.4720,39.9985;116.4620,40.0020" }
                ]
              },
              {
                "distance": "2650",
                "duration": "580",
                "steps": [
                  { "instruction": "沿花家地北街骑行", "road_name": "花家地北街", "step_distance": "2650", "cost": { "traffic_lights": "2" }, "polyline": "116.4720,39.9985;116.4620,40.0020" }
                ]
              }
            ]
          }
        }
        """.data(using: .utf8)!

        let routes = try AmapWebService.parseRoutesV5JSON(
            multiJSON,
            destinationName: "望京SOHO",
            destination: GeoCoordinate(latitude: 40.0020, longitude: 116.4620),
            mode: .electrobike,
            maxRoutes: 3
        )
        // 第 2 条与第 1 条重复（距离差 < 5m、耗时差 < 5s、viaRoads & steps.count 相同），应被去重后保留 3 条
        XCTAssertEqual(routes.count, 3)
        XCTAssertEqual(routes[0].viaRoads, ["望京街", "阜荣街"])
        XCTAssertEqual(routes[0].trafficLightsCount, 6)
        XCTAssertEqual(routes[1].totalDistanceMeters, 2100, accuracy: 0.1)
        XCTAssertEqual(routes[2].trafficLightsCount, 2)

        let labels = NavRoute.assignCandidateLabels(for: routes)
        XCTAssertEqual(labels, ["推荐路线", "距离最短", "红绿灯最少"])

        let sampled = routes[0].sampledOverviewPoints(maxPoints: 10)
        XCTAssertEqual(sampled.first, routes[0].fullPolyline.first)
        XCTAssertEqual(sampled.last, routes[0].fullPolyline.last)
    }
}
