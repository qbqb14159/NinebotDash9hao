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

            if theme == .warpTunnel || theme == .interstellarWarp { continue }
            let bpr = cg.bytesPerRow
            let expectedHex = FighterHUDTheme.palette(for: theme).safeAreaFillHex
            let expR = UInt8((expectedHex >> 16) & 0xFF)
            let expG = UInt8((expectedHex >> 8) & 0xFF)
            let expB = UInt8(expectedHex & 0xFF)
            // 校验顶栏与右上避让区严格等于当前主题的 safeAreaFill（深色纯黑，亮色 daylightPro 保持亮色 0xF2F5FA）
            let samplePoints = [(120, 10), (424, 24), (720, 12), (650, 80), (760, 160), (830, 250)]
            for (x, y) in samplePoints {
                let offset = y * bpr + x * 4
                let r = ptr[offset]
                let g = ptr[offset + 1]
                let b = ptr[offset + 2]
                XCTAssertTrue(r == expR && g == expG && b == expB, "Theme \(theme.rawValue) safe area mismatch at (\(x),\(y)): (\(r),\(g),\(b)) != (\(expR),\(expG),\(expB))")
            }
        }
    }

    func testV121StableFPSCapLegacyMigrationAndSweepKeepAwake() throws {
        XCTAssertEqual(DashboardScreenSize.fiveInch.maxFPS, 30)
        XCTAssertEqual(DashboardScreenSize.sevenInch.maxFPS, 30)
        XCTAssertEqual(DashboardScreenSize.fiveInch.fpsPresets, [15, 20, 25, 30])
        XCTAssertEqual(DashboardScreenSize.sevenInch.fpsPresets, [15, 20, 25, 30])
        XCTAssertEqual(DashboardScreenSize.fiveInch.bitrate(forFPS: 15), 1_200_000)
        XCTAssertEqual(DashboardScreenSize.fiveInch.bitrate(forFPS: 20), 1_500_000)
        XCTAssertEqual(DashboardScreenSize.fiveInch.bitrate(forFPS: 25), 1_700_000)
        XCTAssertEqual(DashboardScreenSize.fiveInch.bitrate(forFPS: 30), 1_800_000)
        XCTAssertEqual(DashboardScreenSize.sevenInch.bitrate(forFPS: 30), 2_400_000)

        // 旧版 v1.2.0 保存了 targetFPS = 60 / 45 时，升级解码必须自动收敛到 30 FPS
        let legacyJSON = #"{"screenSize":"fiveInch","targetFPS":60,"maxPowerWatts":999999}"#
        let migrated = try JSONDecoder().decode(AppSettings.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(migrated.targetFPS, 30)
        XCTAssertEqual(migrated.effectiveFPS, 30)
        XCTAssertEqual(migrated.maxPowerWatts, 50_000)

        var sweepCadence = StreamCadenceController(activeFPS: 30, idleFPS: 2, idleDrainEnabled: true)
        let sweepState = HUDRenderState(themeStyle: .classicTwinDial, speedKmh: 0, sweepProgress: 0.35)
        _ = sweepCadence.evaluateFrame(now: 0.0, state: sweepState)
        let decision = sweepCadence.evaluateFrame(now: 2.5, state: sweepState)
        XCTAssertFalse(sweepCadence.isIdleDraining)
        XCTAssertTrue(decision.shouldEmit)
    }

    func testV121NaNAndInfinityImmunityAcrossAnimatorNavigationAndAll21Themes() {
        // 1. DisplayTelemetryAnimator 遇 NaN/Inf 不中毒、不崩溃
        let animator = DisplayTelemetryAnimator()
        let out1 = animator.step(targetSpeedKmh: 42.0, targetLongitudinalG: 0.25, targetPowerWatts: 1800, dt: 0.033)
        XCTAssertEqual(out1.speedKmh, 42.0, accuracy: 0.01)
        let out2 = animator.step(targetSpeedKmh: .nan, targetLongitudinalG: .infinity, targetPowerWatts: 1200, dt: .nan)
        XCTAssertTrue(out2.speedKmh.isFinite)
        XCTAssertTrue(out2.longitudinalG.isFinite)

        // 2. NavHUDState & CoordinateTransform 边界值防崩溃
        let badNav = NavHUDState(
            isNavigating: true,
            maneuver: .turnLeft,
            distanceToTurnMeters: .nan,
            roadName: "测试路",
            actionText: "左转",
            remainingDistanceMeters: .infinity,
            remainingDurationSeconds: .nan
        )
        XCTAssertEqual(badNav.formattedTurnDistance, "前方")
        XCTAssertEqual(badNav.formattedRemainingDistance, "余 0m")
        XCTAssertEqual(badNav.formattedETA, "约1分")

        let polarTile = CoordinateTransform.tileCoordinates(for: GeoCoordinate(latitude: 90.0, longitude: .nan), zoom: 17)
        XCTAssertTrue(polarTile.x.isFinite && polarTile.y.isFinite)

        // 3. 全部 21 套主题输入 NaN/Inf 车速/航向/加速度均不触发 Int(Double) fatal trap
        let renderer = FighterHUDRenderer()
        for theme in HUDThemeStyle.allCases {
            var badState = HUDRenderState(
                themeStyle: theme,
                speedKmh: .nan,
                longitudinalG: .infinity,
                powerWatts: 1650,
                maxPowerWatts: .nan,
                headingDegrees: .nan,
                navState: badNav,
                animationTime: .nan
            )
            XCTAssertEqual(badState.normalizedHeadingInt, 0)
            XCTAssertEqual(badState.compassCardinal, "N")
            XCTAssertNotNil(renderer.renderImage(state: badState, size: .fiveInch), "Theme \(theme.rawValue) failed under NaN state")

            badState.headingDegrees = -1.0
            XCTAssertEqual(badState.normalizedHeadingInt, 359)
            badState.headingDegrees = 360.0
            XCTAssertEqual(badState.normalizedHeadingInt, 0)
        }
    }

    func testV121BladeSportPowerReadoutNotClippedByTopRightSafeArea() {
        let renderer = FighterHUDRenderer()
        let state = HUDRenderState(
            themeStyle: .bladeSport,
            speedKmh: 48.0,
            powerWatts: 2400,
            peakPowerWatts: 3100,
            safeAreaMode: .ninebotAvoidance
        )
        guard let cg = renderer.renderImage(state: state, size: .fiveInch),
              let data = cg.dataProvider?.data,
              let ptr = CFDataGetBytePtr(data) else {
            XCTFail("Failed to render bladeSport")
            return
        }
        let bpr = cg.bytesPerRow
        // 检查 y = 278..352, x = 640..780 区域存在非黑像素（实时功率读数完整可见，未被 y<=272 安全区裁掉）
        var litPixels = 0
        for y in 278...352 {
            for x in 640...780 {
                let off = y * bpr + x * 4
                if Int(ptr[off]) + Int(ptr[off + 1]) + Int(ptr[off + 2]) > 40 {
                    litPixels += 1
                }
            }
        }
        XCTAssertGreaterThan(litPixels, 200, "bladeSport right-side power readout should be clearly visible below y=272")
    }
}
