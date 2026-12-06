import CoreGraphics
import Foundation
@testable import NavHUDCore
import XCTest

final class V130RegressionTests: XCTestCase {
    func testRequiredTileRangeCoversFullCanvasWithoutBlankEdges() {
        let canvasSize = 512
        let tileSize = 256.0
        let halfCanvas = Double(canvasSize) * 0.5
        for fracX in stride(from: 0.01, through: 0.99, by: 0.07) {
            for fracY in stride(from: 0.01, through: 0.99, by: 0.07) {
                let cx = 109750.0 + fracX
                let cy = 53420.0 + fracY
                let ranges = AmapWebService.requiredTileRange(
                    centerTileX: cx,
                    centerTileY: cy,
                    canvasSize: canvasSize,
                    tileSize: tileSize
                )
                XCTAssertLessThanOrEqual(Double(ranges.xRange.lowerBound) * tileSize, cx * tileSize - halfCanvas + 1e-6)
                XCTAssertGreaterThanOrEqual(Double(ranges.xRange.upperBound + 1) * tileSize, cx * tileSize + halfCanvas - 1e-6)
                XCTAssertLessThanOrEqual(Double(ranges.yRange.lowerBound) * tileSize, cy * tileSize - halfCanvas + 1e-6)
                XCTAssertGreaterThanOrEqual(Double(ranges.yRange.upperBound + 1) * tileSize, cy * tileSize + halfCanvas - 1e-6)
            }
        }
    }

    func testParallelRoadSingleBounceDoesNotSkipLeftTurn() {
        let p0 = GeoCoordinate(latitude: 31.23000, longitude: 121.47000)
        let p1 = GeoCoordinate(latitude: 31.23108, longitude: 121.47000)
        let p2 = GeoCoordinate(latitude: 31.23108, longitude: 121.46984)
        let p3 = GeoCoordinate(latitude: 31.23000, longitude: 121.46984)
        let route = NavRoute(
            destinationName: "目标路口",
            destination: p3,
            mode: .electrobike,
            totalDistanceMeters: 255,
            totalDurationSeconds: 50,
            steps: [
                NavStep(instruction: "向北直行左转", roadName: "主路", action: "左转", maneuver: .turnLeft, distanceMeters: 120, durationSeconds: 24, polyline: [p0, p1]),
                NavStep(instruction: "向西短穿", roadName: "横街", action: "左转", maneuver: .turnLeft, distanceMeters: 15, durationSeconds: 4, polyline: [p1, p2]),
                NavStep(instruction: "沿平行辅路向南", roadName: "辅路", action: "直行", maneuver: .straight, distanceMeters: 120, durationSeconds: 22, polyline: [p2, p3])
            ]
        )
        let engine = NavigationEngine()
        engine.startNavigation(route: route)
        engine.updateLocation(wgs84: GeoCoordinate(latitude: 31.23045, longitude: 121.47000), speedKmh: 28, uptime: 10.0, alreadyGCJ02: true, courseDegrees: 0, horizontalAccuracy: 8)
        XCTAssertEqual(engine.currentStepIndex, 0)
        engine.updateLocation(wgs84: GeoCoordinate(latitude: 31.23050, longitude: 121.46985), speedKmh: 28, uptime: 11.0, alreadyGCJ02: true, courseDegrees: 0, horizontalAccuracy: 12)
        XCTAssertEqual(engine.currentStepIndex, 0)
        XCTAssertEqual(engine.hudState.maneuver, .turnLeft)
    }

    func testExitRoundaboutParsesDistinctFromEnterRoundabout() {
        XCTAssertEqual(ManeuverType.fromAmapAction("驶出环岛"), .exitRoundabout)
        XCTAssertEqual(ManeuverType.fromAmapAction("进入环岛"), .roundabout)
        XCTAssertEqual(ManeuverType.exitRoundabout.chineseVerb, "驶出环岛")
    }

    func testTripDistanceRecoversAfterLargeGPSJump() {
        let fusion = TelemetryFusionEngine()
        let base = GeoCoordinate(latitude: 31.2300, longitude: 121.4700)
        _ = fusion.ingestGPS(GPSSample(coordinateWGS84: base, speedMetersPerSecond: 8.0, speedAccuracy: 1.0, courseDegrees: 0, courseAccuracyDegrees: 10, horizontalAccuracy: 8, fixAgeSeconds: 0.1, timestamp: 10.0))
        _ = fusion.ingestGPS(GPSSample(coordinateWGS84: GeoCoordinate(latitude: 31.2354, longitude: 121.4700), speedMetersPerSecond: 10.0, speedAccuracy: 1.0, courseDegrees: 0, courseAccuracyDegrees: 10, horizontalAccuracy: 8, fixAgeSeconds: 0.1, timestamp: 11.0))
        _ = fusion.ingestGPS(GPSSample(coordinateWGS84: GeoCoordinate(latitude: 31.2355, longitude: 121.4700), speedMetersPerSecond: 10.0, speedAccuracy: 1.0, courseDegrees: 0, courseAccuracyDegrees: 10, horizontalAccuracy: 8, fixAgeSeconds: 0.1, timestamp: 12.0))
        _ = fusion.ingestGPS(GPSSample(coordinateWGS84: GeoCoordinate(latitude: 31.2356, longitude: 121.4700), speedMetersPerSecond: 10.0, speedAccuracy: 1.0, courseDegrees: 0, courseAccuracyDegrees: 10, horizontalAccuracy: 8, fixAgeSeconds: 0.1, timestamp: 13.0))
        let snap = fusion.ingestGPS(GPSSample(coordinateWGS84: GeoCoordinate(latitude: 31.2357, longitude: 121.4700), speedMetersPerSecond: 10.0, speedAccuracy: 1.0, courseDegrees: 0, courseAccuracyDegrees: 10, horizontalAccuracy: 8, fixAgeSeconds: 0.1, timestamp: 14.0))
        XCTAssertGreaterThan(snap.tripDistanceKm, 0.005)
        XCTAssertLessThan(snap.tripDistanceKm, 0.2)
    }

    func testAll21ThemesClockReadableWithoutOverlayCollision() {
        let canvasBounds = CGRect(x: 0, y: 0, width: FighterHUDTheme.baseWidth, height: FighterHUDTheme.baseHeight)
        let wetWeather = WeatherHUDState(liveWeather: "小雨", temperatureC: 19, rainAlertActive: true, alertText: "当前小雨 · 注意防滑", alertSinceUptime: 100.0)
        let sampleTPMS = TirePressureReading(frontPressureBar: 2.3, frontTemperatureC: 26, rearPressureBar: 2.5, rearTemperatureC: 28)

        for theme in HUDThemeStyle.allCases {
            for safeMode in [HUDSafeAreaMode.ninebotAvoidance, HUDSafeAreaMode.phoneStandalone] {
                for showNav in [false, true] {
                    for showWaveform in [false, true] {
                        let state = HUDRenderState(
                            themeStyle: theme,
                            speedKmh: 36,
                            longitudinalG: 0.12,
                            tirePressure: sampleTPMS,
                            headingDegrees: 45,
                            navWindowMode: showNav ? .alwaysOn : .off,
                            safeAreaMode: safeMode,
                            weatherState: wetWeather,
                            nowUptime: 102.0,
                            showPowerWaveformCard: showWaveform
                        )
                        let clockRect = FighterHUDRenderer.clockRect(for: state)
                        XCTAssertFalse(clockRect.isEmpty)
                        XCTAssertTrue(canvasBounds.contains(clockRect))
                        for overlay in FighterHUDRenderer.activeOverlayRects(for: state) {
                            XCTAssertFalse(clockRect.intersects(overlay.rect), "\(theme.rawValue) clock collided with \(overlay.name)")
                        }
                    }
                }
            }
        }
    }
}
