import XCTest
@testable import NinebotDashCore

final class CustomCalibrationTests: XCTestCase {
    func testHallSpeedMultiplierAppliedInArbiterAndKeepsRawSpeed() {
        var base = TelemetrySnapshot()
        base.speedKmh = 45.0
        base.hasGPSFix = true
        base.gpsAccuracyMeters = 4.0

        var ble = VehicleBLETelemetry()
        ble.speedKmh = 50.0
        ble.lastSpeedUpdatedUptime = 100.0

        var history: [Double] = []
        var lastAt: TimeInterval = 0

        let res = TelemetrySourceArbiter.merge(
            baseGpsSnapshot: base,
            nowUptime: 100.2,
            preferNinebotBLE: true,
            ninebotConnected: true,
            ninebotTelemetry: ble,
            ninebotSpeedHz: 5.0,
            controllerEnabled: false,
            useControllerSpeed: false,
            controllerConnected: false,
            controllerTelemetry: ExternalControllerTelemetry(),
            controllerSpeedHz: 0,
            ninebotSpeedMultiplier: 0.900,
            ninebotSpeedLeadDeltaKmh: 0.0,
            speedHistory: &history,
            lastHistoryUptime: &lastAt
        )

        XCTAssertEqual(res.snapshot.speedKmh, 45.0, accuracy: 0.01)
        XCTAssertEqual(res.rawDirectSpeedForDiag ?? 0, 50.0, accuracy: 0.01)
        XCTAssertEqual(res.compensatedDirectSpeedForDiag ?? 0, 45.0, accuracy: 0.01)
    }

    func testHallCalibratorDetectsSteadyDeviation() {
        let calibrator = HallGPSSpeedCalibrator()
        var suggestion: HallGPSSpeedCalibrator.CalibrationSuggestion?
        for i in 0..<10 {
            let sample = HallGPSSpeedCalibrator.PairedSample(
                uptime: 10.0 + Double(i),
                rawHallSpeedKmh: 50.0,
                hallAgeSeconds: 0.1,
                gpsSpeedKmh: 45.0,
                gpsLocked: true,
                gpsHorizontalAccuracy: 5.0,
                longitudinalG: 0.0,
                bumpIntensity: 0.0
            )
            if let s = calibrator.ingest(sample, currentMultiplier: 1.0) {
                suggestion = s
            }
        }
        XCTAssertNotNil(suggestion)
        XCTAssertEqual(suggestion?.suggestedMultiplier ?? 0, 0.900, accuracy: 0.002)
    }

    func testLightAppearanceColorMapperPreservesHuesAndInvertsNeutrals() {
        let blackBg = LightAppearanceColorMapper.mapColor(DashColor(r: 0, g: 0, b: 0, a: 1), role: .surface)
        XCTAssertGreaterThan(blackBg.r, 245)
        XCTAssertGreaterThan(blackBg.g, 245)
        XCTAssertGreaterThan(blackBg.b, 245)

        let whiteText = LightAppearanceColorMapper.mapColor(DashColor(r: 255, g: 255, b: 255, a: 1), role: .foreground)
        XCTAssertLessThan(whiteText.r, 40)
        XCTAssertLessThan(whiteText.g, 40)
        XCTAssertLessThan(whiteText.b, 40)

        let redAccent = LightAppearanceColorMapper.mapColor(DashColor(r: 240, g: 30, b: 40, a: 1), role: .foreground)
        XCTAssertGreaterThan(redAccent.r, redAccent.g * 3.0)
        XCTAssertGreaterThan(redAccent.r, redAccent.b * 3.0)
    }

    func testPowerWaveformOverlayIngestThrottlingAndCap() {
        let state = PowerWaveformOverlayState()
        for i in 0..<100 {
            // 0.1s step -> only every >= 0.25s should be accepted, capped at 60 samples
            _ = state.ingest(powerWatts: Double(i * 25), at: 1000.0 + Double(i) * 0.1)
        }
        XCTAssertGreaterThanOrEqual(state.sampleCount, 30)
        XCTAssertLessThanOrEqual(state.sampleCount, PowerWaveformOverlayState.maxSamples)

        // Stale nil readings >= 4s reset history cleanly
        _ = state.ingest(powerWatts: nil, at: 1020.0)
        XCTAssertEqual(state.sampleCount, 0)
    }

    func testPowerWaveformOverlayRendersWithoutCrash() {
        let prev = GlobalPowerWaveformOverlay.isEnabled
        defer { GlobalPowerWaveformOverlay.isEnabled = prev }
        GlobalPowerWaveformOverlay.isEnabled = true

        let theme = DashboardTheme.allCases[0]
        let renderer = DashboardRenderer()
        var snap = TelemetrySnapshot()
        snap.speedKmh = 36
        snap.vehiclePowerWatts = 1280
        snap.peakPowerWatts = 1800
        snap.timestamp = Date(timeIntervalSince1970: 2000)
        XCTAssertNotNil(renderer.renderPixelBuffer(snapshot: snap, theme: theme, screenProfile: .fiveInch))

        snap.vehiclePowerWatts = -320
        snap.peakRegenWatts = 450
        snap.timestamp = Date(timeIntervalSince1970: 2000.5)
        XCTAssertNotNil(renderer.renderPixelBuffer(snapshot: snap, theme: theme, screenProfile: .fiveInch))
    }
}
