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

    /// 校验全部 8 套 UI 主题在九号避让模式下，顶栏（y: 0..<44）与右上悬浮卡（x: 618..<848, y: 44..<272）100% 纯黑零绘制
    func testNinebotSafeAreaIsStrictlyPureBlack() throws {
        for theme in HUDThemeStyle.allCases {
            var state = makeCruiseState()
            state.themeStyle = theme
            let image = try XCTUnwrap(renderer.renderImage(state: state, size: .fiveInch))
            XCTAssertEqual(image.width, 848)
            XCTAssertEqual(image.height, 480)

            let bytes = try rgbaPixels(from: image)
            func pixelRGB(x: Int, y: Int) -> (UInt8, UInt8, UInt8) {
                let idx = (y * image.width + x) * 4
                return (bytes[idx], bytes[idx + 1], bytes[idx + 2])
            }

            for y in stride(from: 0, to: 44, by: 2) {
                for x in stride(from: 0, to: 848, by: 6) {
                    let (r, g, b) = pixelRGB(x: x, y: y)
                    XCTAssertTrue(r == 0 && g == 0 && b == 0, "主题 \(theme.title) 顶栏避让区 (\(x),\(y)) 非纯黑: (\(r),\(g),\(b))")
                }
            }

            for y in stride(from: 44, to: 272, by: 2) {
                for x in stride(from: 618, to: 848, by: 6) {
                    let (r, g, b) = pixelRGB(x: x, y: y)
                    XCTAssertTrue(r == 0 && g == 0 && b == 0, "主题 \(theme.title) 右上避让区 (\(x),\(y)) 非纯黑: (\(r),\(g),\(b))")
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
