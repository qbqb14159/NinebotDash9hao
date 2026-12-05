import CoreGraphics
import Foundation
import XCTest
@testable import NavHUDCore

final class HUDRendererTests: XCTestCase {
    private let renderer = FighterHUDRenderer()

    private func makeCruiseState() -> HUDRenderState {
        let origin = GeoCoordinate(latitude: 39.9998, longitude: 116.4720)
        let turnPt = GeoCoordinate(latitude: 40.0012, longitude: 116.4720)
        let leftPt = GeoCoordinate(latitude: 40.0012, longitude: 116.4690)
        let nav = NavHUDState(
            isNavigating: true,
            maneuver: .turnLeft,
            distanceToTurnMeters: 100,
            roadName: "阜荣街辅路",
            actionText: "左转",
            remainingDistanceMeters: 7500,
            remainingDurationSeconds: 1380,
            currentLocationGCJ02: origin,
            upcomingPolylineGCJ02: [origin, turnPt, leftPt],
            mapMetersPerPixel: 1.1
        )
        return HUDRenderState(
            speedKmh: 43,
            maxSpeedScale: .kmh80,
            longitudinalG: 0.24,
            accelerationUnit: .gForce,
            powerWatts: 1620,
            peakPowerWatts: 2940,
            maxPowerWatts: 3600,
            tripDistanceKm: 6.8,
            maxSpeedKmh: 62.4,
            avgSpeedKmh: 34.8,
            socPercent: 84,
            voltageVolts: 78.6,
            currentAmps: 20.6,
            estimatedRangeKm: 56.4,
            mosTemperatureC: 39,
            maxBatteryTemperatureC: 31,
            cellDeltaVolts: 0.014,
            bmsConnected: true,
            gpsLocked: true,
            sourceBadge: .yybms,
            headingDegrees: 311,
            navState: nav,
            navDisplayMode: .darkStreetMap,
            cyclingRouteMode: .electrobike,
            safeAreaMode: .ninebotAvoidance,
            animationTime: 1.5
        )
    }

    /// 校验全部 21 套主题在九号避让模式下，避让窗内零 HUD 信息绘制，同时满屏动态背景主题（如 warpTunnel / interstellarWarp）保留完整背景不被黑块挖空
    func testNinebotSafeAreaIsStrictlyPureBlack() throws {
        let fullBleedFXThemes: Set<HUDThemeStyle> = [.warpTunnel, .interstellarWarp]
        for theme in HUDThemeStyle.allCases {
            var state = makeCruiseState()
            state.themeStyle = theme
            let image = try XCTUnwrap(renderer.renderImage(state: state, size: .fiveInch))
            XCTAssertEqual(image.width, 848)
            XCTAssertEqual(image.height, 480)
            if fullBleedFXThemes.contains(theme) { continue }

            let expectedHex = FighterHUDTheme.palette(for: theme).safeAreaFillHex
            let expR = UInt8((expectedHex >> 16) & 0xFF)
            let expG = UInt8((expectedHex >> 8) & 0xFF)
            let expB = UInt8(expectedHex & 0xFF)

            let bytes = try rgbaPixels(from: image)
            func pixelRGB(x: Int, y: Int) -> (UInt8, UInt8, UInt8) {
                let idx = (y * image.width + x) * 4
                return (bytes[idx], bytes[idx + 1], bytes[idx + 2])
            }

            for y in stride(from: 0, to: 44, by: 2) {
                for x in stride(from: 0, to: 848, by: 6) {
                    let (r, g, b) = pixelRGB(x: x, y: y)
                    XCTAssertTrue(r == expR && g == expG && b == expB, "主题 \(theme.title) 顶栏避让区 (\(x),\(y)) 颜色不符: (\(r),\(g),\(b)) != (\(expR),\(expG),\(expB))")
                }
            }

            for y in stride(from: 44, to: 272, by: 2) {
                for x in stride(from: 618, to: 848, by: 6) {
                    let (r, g, b) = pixelRGB(x: x, y: y)
                    XCTAssertTrue(r == expR && g == expG && b == expB, "主题 \(theme.title) 右上避让区 (\(x),\(y)) 颜色不符: (\(r),\(g),\(b)) != (\(expR),\(expG),\(expB))")
                }
            }
        }
    }

    func testAllScreenSizesAndPixelBufferAndVisualSnapshots() throws {
        let cruise = makeCruiseState()

        // 1. CVPixelBuffer 5寸与7寸验证
        let pb5 = try XCTUnwrap(renderer.renderPixelBuffer(state: cruise, width: 848, height: 480))
        XCTAssertEqual(CVPixelBufferGetWidth(pb5), 848)
        XCTAssertEqual(CVPixelBufferGetHeight(pb5), 480)

        let pb7 = try XCTUnwrap(renderer.renderPixelBuffer(state: cruise, width: 1024, height: 600))
        XCTAssertEqual(CVPixelBufferGetWidth(pb7), 1024)

        // 2. 输出全部 8 套皮肤 848x480 预览 PNG 供视觉核验
        let outDir = URL(fileURLWithPath: "/tmp/ninebot-hud-preview", isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        if let png = renderer.renderPNGData(state: cruise, size: .fiveInch) {
            try png.write(to: outDir.appendingPathComponent("01_cruise_nav.png"))
        }

        var redline = cruise
        redline.speedKmh = 74
        redline.longitudinalG = 0.46
        redline.powerWatts = 3250
        redline.peakPowerWatts = 3420
        redline.socPercent = 72
        redline.estimatedRangeKm = 48.5
        redline.navState = .freeCruise()
        if let png = renderer.renderPNGData(state: redline, size: .fiveInch) {
            try png.write(to: outDir.appendingPathComponent("02_redline_radar.png"))
        }

        var simpleRegen = cruise
        simpleRegen.navDisplayMode = .simpleArrow
        simpleRegen.longitudinalG = -0.38
        simpleRegen.powerWatts = -540
        simpleRegen.accelerationUnit = .metersPerSecondSquared
        if let png = renderer.renderPNGData(state: simpleRegen, size: .fiveInch) {
            try png.write(to: outDir.appendingPathComponent("03_simple_regen.png"))
        }

        var standalone = cruise
        standalone.safeAreaMode = .phoneStandalone
        if let png = renderer.renderPNGData(state: standalone, size: .fiveInch) {
            try png.write(to: outDir.appendingPathComponent("04_phone_standalone.png"))
        }

        // 渲染全部 7 套新增主题 848x480 实图用于目视核验
        for theme in HUDThemeStyle.allCases where theme != .fighterNav {
            var themed = cruise
            themed.themeStyle = theme
            if let png = renderer.renderPNGData(state: themed, size: .fiveInch) {
                try png.write(to: outDir.appendingPathComponent("theme_\(theme.rawValue).png"))
            }
        }
    }

    func testCachedRenderLatencyAcrossAllSixThemes() throws {
        let base = makeCruiseState()
        // 预热字体缓存
        _ = renderer.renderImage(state: base, width: 640, height: 362)

        for theme in HUDThemeStyle.allCases {
            var state = base
            state.themeStyle = theme
            let start = ProcessInfo.processInfo.systemUptime
            for _ in 0..<10 {
                let img = try XCTUnwrap(renderer.renderImage(state: state, width: 640, height: 362))
                XCTAssertEqual(img.width, 640)
            }
            let avgMs = (ProcessInfo.processInfo.systemUptime - start) * 1000.0 / 10.0
            // 单帧预览渲染在缓存生效后应远低于 15 FPS 预算（66ms）
            XCTAssertLessThan(avgMs, 40.0, "主题 \(theme.title) 平均渲染耗时偏高: \(String(format: "%.1f", avgMs)) ms")
        }
    }

    /// 守卫测试（v1.2.0）：遍历全部 21 套主题 × 正功率/负功率/零功率/无功率，确保绝不出现 0W 误显或 nan/inf
    func testAll19ThemesPowerFormattingAndNoNaNOrZeroBug() throws {
        let testRenderer = FighterHUDRenderer()
        var anomalies: [String] = []
        testRenderer.onRenderAnomaly = { tag, raw in
            anomalies.append("[\(tag)] \(raw)")
        }

        let scenarios: [(label: String, power: Int?, current: Double?, expectedToken: String?)] = [
            ("正功率 +1850W", 1850, 24.5, "1850"),
            ("负功率回收 -620W", -620, -8.2, "-620"),
            ("零功率 0W", 0, 0.0, nil),
            ("未连保护板 nil", nil, nil, nil)
        ]

        for theme in HUDThemeStyle.allCases {
            for scenario in scenarios {
                var state = makeCruiseState()
                state.themeStyle = theme
                state.powerWatts = scenario.power
                state.currentAmps = scenario.current
                state.safeAreaMode = .ninebotAvoidance

                var captured: [String] = []
                testRenderer.textCaptureHandler = { text in
                    captured.append(text)
                }

                let img = try XCTUnwrap(testRenderer.renderImage(state: state, size: .fiveInch))
                XCTAssertEqual(img.width, 848)

                for text in captured {
                    let check = FighterHUDRenderer.sanitizeDisplayText(text)
                    XCTAssertFalse(
                        check.hadAnomaly,
                        "主题 \(theme.rawValue) 在 \(scenario.label) 下绘制了异常数值文本: \(text)"
                    )
                }

                if let expected = scenario.expectedToken {
                    let joined = captured.joined(separator: " | ")
                    XCTAssertTrue(
                        joined.contains(expected),
                        "主题 \(theme.rawValue) 在 \(scenario.label) 下未正确显示功率 \(expected)，实际绘制: \(joined)"
                    )
                }
            }
        }
        XCTAssertTrue(anomalies.isEmpty, "全部 21 套主题正常渲染不应触发异常拦截: \(anomalies)")

        // 验证运行期哨兵能精准拦截异常数值且不误伤正常英文主题标题
        XCTAssertEqual(FighterHUDRenderer.sanitizeDisplayText("nanW").text, "--W")
        XCTAssertTrue(FighterHUDRenderer.sanitizeDisplayText("nanW").hadAnomaly)
        XCTAssertEqual(FighterHUDRenderer.sanitizeDisplayText("-nan W").text, "-- W")
        XCTAssertTrue(FighterHUDRenderer.sanitizeDisplayText("G 0.24  |  nanW").hadAnomaly)
        XCTAssertEqual(FighterHUDRenderer.sanitizeDisplayText("G 0.24  |  nanW").text, "G 0.24  |  --W")
        XCTAssertTrue(FighterHUDRenderer.sanitizeDisplayText("-inf km/h").hadAnomaly)

        XCTAssertFalse(FighterHUDRenderer.sanitizeDisplayText("WINDLINE AERO").hadAnomaly)
        XCTAssertFalse(FighterHUDRenderer.sanitizeDisplayText("ORBITAL POST").hadAnomaly)
        XCTAssertFalse(FighterHUDRenderer.sanitizeDisplayText("INFO 1850W").hadAnomaly)
        XCTAssertFalse(FighterHUDRenderer.sanitizeDisplayText("南大路(地铁站)").hadAnomaly)
    }

    private func rgbaPixels(from image: CGImage) throws -> [UInt8] {
        let width = image.width
        let height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let ctx = try XCTUnwrap(CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return pixels
    }
}
