import CoreGraphics
import Foundation
@testable import NavHUDCore
import XCTest

final class V10FeaturesTests: XCTestCase {
    func testAmapWeatherParsingWetDetectionAndBannerAlpha() {
        let regeoJSON = #"{"status":"1","regeocode":{"addressComponent":{"adcode":"310115"}}}"#.data(using: .utf8)!
        XCTAssertEqual(AmapWeatherService.parseRegeoAdcode(regeoJSON), "310115")

        let liveJSON = #"{"status":"1","lives":[{"weather":"小雨","temperature":"19"}]}"#.data(using: .utf8)!
        let live = AmapWeatherService.parseLiveWeather(liveJSON)
        XCTAssertEqual(live?.weather, "小雨")
        XCTAssertEqual(live?.temperatureC, 19.0)
        XCTAssertTrue(AmapWeatherService.isWetWeather("小雨"))
        XCTAssertFalse(AmapWeatherService.isWetWeather("晴"))

        let forecastJSON = #"{"status":"1","forecasts":[{"casts":[{"date":"2026-12-02","dayweather":"中雨","nightweather":"多云","daytemp":"20","nighttemp":"12"}]}]}"#.data(using: .utf8)!
        let forecast = AmapWeatherService.parseTodayForecast(forecastJSON)
        XCTAssertEqual(forecast?.dayWeather, "中雨")
        XCTAssertEqual(forecast?.nightWeather, "多云")

        let state = AmapWeatherService.buildHUDState(live: live, forecast: forecast, previous: WeatherHUDState(), nowUptime: 100.0)
        XCTAssertTrue(state.rainAlertActive)
        XCTAssertTrue(state.alertText.contains("小雨"))
        XCTAssertEqual(state.alertSinceUptime, 100.0)

        // 0.35s fade-in, 12s show, 600s repeat
        XCTAssertEqual(state.bannerAlpha(at: 100.0), 0.0, accuracy: 0.01)
        XCTAssertEqual(state.bannerAlpha(at: 102.0), 1.0, accuracy: 0.01)
        XCTAssertGreaterThan(state.bannerAlpha(at: 111.7), 0.1)
        XCTAssertEqual(state.bannerAlpha(at: 115.0), 0.0, accuracy: 0.001)
        XCTAssertEqual(state.bannerAlpha(at: 702.0), 1.0, accuracy: 0.01)
    }

    func testNavigationEngineAutoArriveAfterThreeSecondsWithin25Meters() {
        let destWGS84 = GeoCoordinate(latitude: 31.2304, longitude: 121.4737)
        let destGCJ = CoordinateTransform.wgs84ToGCJ02(destWGS84)
        let startGCJ = GeoCoordinate(latitude: destGCJ.latitude - 0.002, longitude: destGCJ.longitude)
        let route = NavRoute(
            destinationName: "测试终点",
            destination: destGCJ,
            mode: .electrobike,
            totalDistanceMeters: 220,
            totalDurationSeconds: 60,
            steps: [
                NavStep(
                    instruction: "直行抵达",
                    roadName: "测试路",
                    action: "到达",
                    maneuver: .straight,
                    distanceMeters: 220,
                    durationSeconds: 60,
                    polyline: [startGCJ, destGCJ]
                )
            ]
        )

        let engine = NavigationEngine()
        engine.startNavigation(route: route)
        XCTAssertTrue(engine.hudState.isNavigating)
        XCTAssertFalse(engine.didAutoArrive)

        // 1s inside 25m -> still navigating
        _ = engine.updateLocation(wgs84: destWGS84, speedKmh: 5, uptime: 10.0)
        XCTAssertTrue(engine.hudState.isNavigating)
        XCTAssertFalse(engine.didAutoArrive)

        // 3.2s inside 25m -> auto arrive & stop
        _ = engine.updateLocation(wgs84: destWGS84, speedKmh: 0, uptime: 13.2)
        XCTAssertFalse(engine.hudState.isNavigating)
        XCTAssertTrue(engine.didAutoArrive)
    }

    func testDiagnosticMaskingRedactsKeysMACAndVehicleSN() {
        let raw = "key=0123456789abcdef0123456789abcdef MAC=D5:A1:8F:03:E1:9E SN=N2GTC2510A0012"
        let masked = DiagnosticDoctor.maskSensitiveText(raw)
        XCTAssertFalse(masked.contains("0123456789abcdef0123456789abcdef"))
        XCTAssertFalse(masked.contains("D5:A1:8F:03:E1:9E"))
        XCTAssertFalse(masked.contains("N2GTC2510A0012"))
        XCTAssertTrue(masked.contains("D5:A1:**:**:E1:9E"))
    }

    func testNinebotTripDistanceRegisterDecoding() {
        // 0x04D2 = 1234 -> 12.34 km (little endian: D2 04)
        XCTAssertEqual(NinebotRegisterResponse.decodeTripDistanceKm(from: Data([0xD2, 0x04])) ?? -1, 12.34, accuracy: 0.001)
        // 0xFFFF invalid sentinel
        XCTAssertNil(NinebotRegisterResponse.decodeTripDistanceKm(from: Data([0xFF, 0xFF])))
        XCTAssertNil(NinebotRegisterResponse.decodeTripDistanceKm(from: Data([0x01])))
    }

    func testAll21ThemesWithNavWindowRainAndWaveformRespectNinebotSafeArea() throws {
        XCTAssertEqual(HUDThemeStyle.allCases.count, 21)
        let renderer = FighterHUDRenderer()
        let rain = WeatherHUDState.sampleRainPreview(since: 100.0)

        for theme in HUDThemeStyle.allCases {
            var state = HUDRenderState(
                themeStyle: theme,
                speedKmh: 62,
                powerWatts: 3400,
                peakPowerWatts: 3600,
                socPercent: 84,
                voltageVolts: 55.2,
                navWindowMode: .alwaysOn,
                safeAreaMode: .ninebotAvoidance,
                weatherState: rain,
                nowUptime: 103.0,
                animationTime: 2.35,
                powerHistoryWatts: [-200, 0, 800, 1600, 2800, 3400, 2900, 1200],
                showPowerWaveformCard: true,
                sweepProgress: theme == .classicTwinDial ? 0.45 : 1.0
            )
            state.navState.isNavigating = true
            state.navState.distanceToTurnMeters = 120
            state.navState.roadName = "世纪大道"

            guard let cg = renderer.renderImage(state: state, size: .fiveInch),
                  let data = cg.dataProvider?.data,
                  let ptr = CFDataGetBytePtr(data) else {
                XCTFail("Failed to render theme \(theme.rawValue)")
                return
            }

            let bpr = cg.bytesPerRow
            // Check top safe bar (y = 10, 30) and top-right keepout (x = 700, y = 120)
            let samplePoints = [(120, 10), (424, 24), (720, 12), (650, 80), (760, 160), (830, 250)]
            for (x, y) in samplePoints {
                let offset = y * bpr + x * 4
                let r = ptr[offset]
                let g = ptr[offset + 1]
                let b = ptr[offset + 2]
                XCTAssertEqual(Int(r) + Int(g) + Int(b), 0, "Theme \(theme.rawValue) leaked pixel at (\(x),\(y))")
            }
        }
    }

    func testV120HighFPSPresetsBitrateScalingAndSweepKeepAwake() {
        XCTAssertEqual(DashboardScreenSize.fiveInch.maxFPS, 60)
        XCTAssertEqual(DashboardScreenSize.sevenInch.maxFPS, 45)
        XCTAssertEqual(DashboardScreenSize.fiveInch.fpsPresets, [20, 25, 30, 45, 60])
        XCTAssertEqual(DashboardScreenSize.sevenInch.fpsPresets, [20, 25, 30, 45])
        XCTAssertEqual(DashboardScreenSize.fiveInch.bitrate(forFPS: 20), 1_500_000)
        XCTAssertEqual(DashboardScreenSize.fiveInch.bitrate(forFPS: 30), 2_000_000)
        XCTAssertEqual(DashboardScreenSize.fiveInch.bitrate(forFPS: 45), 2_600_000)
        XCTAssertEqual(DashboardScreenSize.fiveInch.bitrate(forFPS: 60), 3_200_000)

        var sweepCadence = StreamCadenceController(activeFPS: 30, idleFPS: 2, idleDrainEnabled: true)
        let sweepState = HUDRenderState(themeStyle: .classicTwinDial, speedKmh: 0, sweepProgress: 0.35)
        _ = sweepCadence.evaluateFrame(now: 0.0, state: sweepState)
        let decision = sweepCadence.evaluateFrame(now: 2.5, state: sweepState)
        XCTAssertFalse(sweepCadence.isIdleDraining)
        XCTAssertTrue(decision.shouldEmit)
    }
}
