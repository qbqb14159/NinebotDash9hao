import XCTest
@testable import NavHUDCore

final class HallGPSSpeedCalibratorTests: XCTestCase {
    func testOverReportingHallSuggestsSubOneMultiplierWithThreeDecimals() {
        // 典型欢乐表：原始霍尔 50 km/h，GPS 实测 45 km/h -> 推荐倍率 = 45 / 50 = 0.900
        let calibrator = HallGPSSpeedCalibrator()
        var suggestion: HallGPSSpeedCalibrator.CalibrationSuggestion?
        for i in 0..<8 {
            let sample = HallGPSSpeedCalibrator.PairedSample(
                uptime: 100.0 + Double(i),
                rawHallSpeedKmh: 50.0,
                hallAgeSeconds: 0.06,
                gpsSpeedKmh: 45.0,
                gpsLocked: true,
                gpsHorizontalAccuracy: 4.5,
                gpsSpeedAccuracy: 0.4,
                gpsAgeSeconds: 0.1,
                longitudinalG: 0.01,
                bumpIntensity: 0.05
            )
            if let s = calibrator.ingest(sample, currentMultiplier: 1.000) {
                suggestion = s
            }
        }

        XCTAssertNotNil(suggestion)
        XCTAssertEqual(suggestion!.suggestedMultiplier, 0.900, accuracy: 0.0005)
        XCTAssertEqual(suggestion!.formattedSuggestedMultiplier, "0.900")
        let calibrated = HallGPSSpeedCalibrator.calibratedDisplaySpeed(
            rawHallSpeedKmh: 50.0,
            multiplier: suggestion!.suggestedMultiplier
        )
        XCTAssertEqual(calibrated, 45.0, accuracy: 0.05)
    }

    func testUnderReportingHallSuggestsAboveOneMultiplier() {
        // 换大胎表显偏低：原始霍尔 45 km/h，GPS 实测 50 km/h -> 推荐倍率 = 50 / 45 = 1.111
        let calibrator = HallGPSSpeedCalibrator()
        var suggestion: HallGPSSpeedCalibrator.CalibrationSuggestion?
        for i in 0..<8 {
            let sample = HallGPSSpeedCalibrator.PairedSample(
                uptime: 200.0 + Double(i),
                rawHallSpeedKmh: 45.0,
                gpsSpeedKmh: 50.0,
                gpsLocked: true,
                gpsHorizontalAccuracy: 5.0,
                gpsSpeedAccuracy: 0.5,
                longitudinalG: 0.0,
                bumpIntensity: 0.0
            )
            if let s = calibrator.ingest(sample, currentMultiplier: 1.000) {
                suggestion = s
            }
        }

        XCTAssertNotNil(suggestion)
        XCTAssertEqual(suggestion!.suggestedMultiplier, 1.111, accuracy: 0.0005)
        XCTAssertEqual(suggestion!.formattedSuggestedMultiplier, "1.111")
        let calibrated = HallGPSSpeedCalibrator.calibratedDisplaySpeed(
            rawHallSpeedKmh: 45.0,
            multiplier: suggestion!.suggestedMultiplier
        )
        XCTAssertEqual(calibrated, 50.0, accuracy: 0.1)
    }

    func testThreeDecimalPrecisionRatioAndNoDoubleCompounding() {
        // 原始霍尔 40.0 km/h，GPS 37.0 km/h -> 37 / 40 = 0.925
        let calibrator = HallGPSSpeedCalibrator()
        var suggestion: HallGPSSpeedCalibrator.CalibrationSuggestion?
        for i in 0..<8 {
            let sample = HallGPSSpeedCalibrator.PairedSample(
                uptime: 300.0 + Double(i),
                rawHallSpeedKmh: 40.0,
                gpsSpeedKmh: 37.0,
                gpsLocked: true,
                gpsHorizontalAccuracy: 6.0,
                gpsSpeedAccuracy: 0.3
            )
            if let s = calibrator.ingest(sample, currentMultiplier: 1.000) {
                suggestion = s
            }
        }
        XCTAssertEqual(suggestion?.suggestedMultiplier, 0.925)

        // 应用 0.925 后再次稳态巡航（分母依然传原始霍尔 40.0），不应再弹出建议
        calibrator.markApplied(at: 310.0)
        var secondSuggestion: HallGPSSpeedCalibrator.CalibrationSuggestion?
        for i in 0..<10 {
            let sample = HallGPSSpeedCalibrator.PairedSample(
                uptime: 600.0 + Double(i),
                rawHallSpeedKmh: 40.0,
                gpsSpeedKmh: 37.0,
                gpsLocked: true,
                gpsHorizontalAccuracy: 5.0,
                gpsSpeedAccuracy: 0.3
            )
            if let s = calibrator.ingest(sample, currentMultiplier: 0.925) {
                secondSuggestion = s
            }
        }
        XCTAssertNil(secondSuggestion)
    }

    func testRejectsAccelerationWeakGPSAndLowSpeed() {
        let calibrator = HallGPSSpeedCalibrator()
        // 1. 急加速过程不触发
        for i in 0..<10 {
            let s = calibrator.ingest(
                HallGPSSpeedCalibrator.PairedSample(
                    uptime: 10.0 + Double(i),
                    rawHallSpeedKmh: 20.0 + Double(i) * 4.0,
                    gpsSpeedKmh: 18.0 + Double(i) * 3.5,
                    gpsLocked: true,
                    gpsHorizontalAccuracy: 5.0,
                    longitudinalG: 0.22
                ),
                currentMultiplier: 1.0
            )
            XCTAssertNil(s)
        }

        // 2. GPS 精度差（>10m）不触发
        for i in 0..<10 {
            let s = calibrator.ingest(
                HallGPSSpeedCalibrator.PairedSample(
                    uptime: 50.0 + Double(i),
                    rawHallSpeedKmh: 45.0,
                    gpsSpeedKmh: 40.0,
                    gpsLocked: true,
                    gpsHorizontalAccuracy: 18.0
                ),
                currentMultiplier: 1.0
            )
            XCTAssertNil(s)
        }

        // 3. 低速（<15 km/h）不触发
        for i in 0..<10 {
            let s = calibrator.ingest(
                HallGPSSpeedCalibrator.PairedSample(
                    uptime: 90.0 + Double(i),
                    rawHallSpeedKmh: 10.0,
                    gpsSpeedKmh: 8.5,
                    gpsLocked: true,
                    gpsHorizontalAccuracy: 4.0
                ),
                currentMultiplier: 1.0
            )
            XCTAssertNil(s)
        }
    }

    func testLeadCompensationDeadbandAndBumpAttenuation() {
        // 匀速死区内零偏移
        let cruise = HallGPSSpeedCalibrator.calibratedDisplaySpeed(
            rawHallSpeedKmh: 40.0,
            multiplier: 0.950,
            longitudinalG: 0.02,
            bumpIntensity: 0.0,
            leadCompensationEnabled: true,
            leadSeconds: 0.16
        )
        XCTAssertEqual(cruise, 38.0, accuracy: 0.001)

        // 平路猛加速有合理正向超前且不超 6 km/h 上限
        let accel = HallGPSSpeedCalibrator.calibratedDisplaySpeed(
            rawHallSpeedKmh: 40.0,
            multiplier: 1.000,
            longitudinalG: 0.30,
            bumpIntensity: 0.0,
            leadCompensationEnabled: true,
            leadSeconds: 0.16
        )
        XCTAssertGreaterThan(accel, 41.0)
        XCTAssertLessThanOrEqual(accel, 46.0)

        // 强颠簸路面超前自动归零
        let bumpy = HallGPSSpeedCalibrator.calibratedDisplaySpeed(
            rawHallSpeedKmh: 40.0,
            multiplier: 1.000,
            longitudinalG: 0.30,
            bumpIntensity: 0.50,
            leadCompensationEnabled: true,
            leadSeconds: 0.16
        )
        XCTAssertEqual(bumpy, 40.0, accuracy: 0.001)
    }

    func testStreamCadenceImmediateWakeAndThemeKeyframe() {
        var cadence = StreamCadenceController(activeFPS: 20, idleFPS: 2, idleDrainEnabled: true)
        var state = HUDRenderState(themeStyle: .fighterNav, speedKmh: 0)
        _ = cadence.evaluateFrame(now: 0.0, state: state)
        _ = cadence.evaluateFrame(now: 2.5, state: state)
        XCTAssertTrue(cadence.isIdleDraining)

        // 静止省电态下切换皮肤：不等 500ms 立即出帧且强插 I 帧
        state.themeStyle = .warpTunnel
        let themeDecision = cadence.evaluateFrame(now: 2.55, state: state)
        XCTAssertTrue(themeDecision.shouldEmit)
        XCTAssertTrue(themeDecision.shouldForceKeyframe)

        // 重新进入省电态后起步：立刻唤醒抢发首帧
        _ = cadence.evaluateFrame(now: 3.0, state: state)
        _ = cadence.evaluateFrame(now: 5.5, state: state)
        XCTAssertTrue(cadence.isIdleDraining)

        state.speedKmh = 3.2
        let wakeDecision = cadence.evaluateFrame(now: 5.56, state: state)
        XCTAssertTrue(wakeDecision.shouldEmit)
        XCTAssertFalse(cadence.isIdleDraining)
    }

    func testDiagnosticIncludesVehicleBLEAndAuthTimeoutFinding() {
        var snap = DiagnosticHealthSnapshot()
        snap.vehicleBLEConfigured = true
        snap.vehicleBLEStatus = "车端连续无应答，密钥可能已失效，已暂停自动重连"
        snap.vehicleBLEAuthTimeoutHalted = true
        snap.vehicleBLEHallSpeedKmh = 36.5
        snap.vehicleBLEHallMultiplier = 0.925

        let findings = DiagnosticDoctor.evaluate(snapshot: snap)
        XCTAssertTrue(findings.contains(where: { $0.id == "nb_ble_auth_timeout" }))

        let store = DiagnosticStore(maxEntries: 50)
        let md = store.buildMarkdownSummary(snapshot: snap)
        XCTAssertTrue(md.contains("九号车辆蓝牙"))
        XCTAssertTrue(md.contains("0.925×"))
    }
}
