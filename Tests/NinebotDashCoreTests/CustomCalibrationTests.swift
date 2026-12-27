import CoreVideo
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

    func testRawGPSPairedSampleRejectsNilOrInvalidRawGPSSpeed() {
        // Missing raw GPS speed MUST be rejected (never silently falling back to fused speed).
        XCTAssertNil(
            HallGPSSpeedCalibrator.makeRawGPSPairedSample(
                uptime: 100.0,
                rawHallSpeedKmh: 50.0,
                hallAgeSeconds: 0.1,
                rawGPSSpeedKmh: nil,
                gpsLocked: true,
                gpsHorizontalAccuracy: 4.0,
                gpsSpeedAccuracy: 0.5,
                gpsAgeSeconds: 0.2,
                gpsSampleTimestamp: 1000.0
            )
        )
        XCTAssertNil(
            HallGPSSpeedCalibrator.makeRawGPSPairedSample(
                uptime: 100.0,
                rawHallSpeedKmh: 50.0,
                hallAgeSeconds: 0.1,
                rawGPSSpeedKmh: .nan,
                gpsLocked: true,
                gpsHorizontalAccuracy: 4.0,
                gpsSpeedAccuracy: 0.5,
                gpsAgeSeconds: 0.2,
                gpsSampleTimestamp: 1000.0
            )
        )
        XCTAssertNil(
            HallGPSSpeedCalibrator.makeRawGPSPairedSample(
                uptime: 100.0,
                rawHallSpeedKmh: 50.0,
                hallAgeSeconds: 0.1,
                rawGPSSpeedKmh: -1.0,
                gpsLocked: true,
                gpsHorizontalAccuracy: 4.0,
                gpsSpeedAccuracy: 0.5,
                gpsAgeSeconds: 0.2,
                gpsSampleTimestamp: 1000.0
            )
        )

        let valid = HallGPSSpeedCalibrator.makeRawGPSPairedSample(
            uptime: 100.0,
            rawHallSpeedKmh: 50.0,
            hallAgeSeconds: 0.1,
            rawGPSSpeedKmh: 45.0,
            gpsLocked: true,
            gpsHorizontalAccuracy: 4.0,
            gpsSpeedAccuracy: 0.5,
            gpsAgeSeconds: 0.2,
            gpsSampleTimestamp: 1000.0
        )
        XCTAssertNotNil(valid)
        XCTAssertEqual(valid?.gpsSpeedKmh ?? 0, 45.0, accuracy: 1e-9)
    }

    func testHallCalibratorTimeAlignsGPSFixAgainstRawHallHistory() {
        let calibrator = HallGPSSpeedCalibrator()
        // True ratio is 0.900 (GPS = 0.9 * Hall).
        // Hall ramps gently by +0.2 km/h per second (still within steady maxSpeedSpanKmh = 2.5 over 7s).
        // GPS arrives 0.80s late (`gpsAgeSeconds = 0.80`), so naive pairing against current Hall would bias ratio downward.
        // Time-aligned linear interpolation against `uptime - gpsAgeSeconds` recovers exact 0.900.
        var suggestion: HallGPSSpeedCalibrator.CalibrationSuggestion?
        for tick in 0..<100 {
            let t = 10.0 + Double(tick) * 0.1
            let trueHallAtT = 48.0 + 0.2 * (t - 10.0)
            calibrator.recordRawHallSpeed(uptime: t, rawHallSpeedKmh: trueHallAtT, hallAgeSeconds: 0.05)

            // Emit a 1 Hz GPS fix with 0.80s observation age once we have history.
            if tick >= 10 && tick % 10 == 0 {
                let gpsAge = 0.80
                let gpsObsT = t - gpsAge
                let trueHallAtGpsObs = 48.0 + 0.2 * (gpsObsT - 10.0)
                let gpsSpeed = trueHallAtGpsObs * 0.900
                let sample = HallGPSSpeedCalibrator.PairedSample(
                    uptime: t,
                    rawHallSpeedKmh: trueHallAtT,
                    hallAgeSeconds: 0.05,
                    gpsSpeedKmh: gpsSpeed,
                    gpsLocked: true,
                    gpsHorizontalAccuracy: 4.0,
                    gpsSpeedAccuracy: 0.4,
                    gpsAgeSeconds: gpsAge,
                    gpsSampleTimestamp: 1000.0 + gpsObsT,
                    longitudinalG: 0.01,
                    bumpIntensity: 0.0
                )
                if let s = calibrator.ingest(sample, currentMultiplier: 1.0) {
                    suggestion = s
                }
            }
        }
        XCTAssertNotNil(suggestion)
        XCTAssertEqual(suggestion?.suggestedMultiplier ?? 0, 0.900, accuracy: 0.002)
        XCTAssertGreaterThanOrEqual(calibrator.diagnostics.totalAlignedInterpolated, 7)
        XCTAssertEqual(calibrator.diagnostics.lastAlignmentMode, .interpolated)
    }

    func testHallCalibratorRejectsDropoutGapAndExcessiveSkew() {
        let calibrator = HallGPSSpeedCalibrator()
        // Populate two Hall points with a 1.5s BLE dropout gap (> maxHallInterpolationGapSeconds = 0.8s).
        calibrator.recordRawHallSpeed(uptime: 20.0, rawHallSpeedKmh: 50.0, hallAgeSeconds: 0.0)
        calibrator.recordRawHallSpeed(uptime: 21.5, rawHallSpeedKmh: 50.0, hallAgeSeconds: 0.0)

        // GPS observation at t=20.75 falls inside the 1.5s gap -> must be rejected.
        XCTAssertNil(calibrator.alignedRawHallSpeed(atTargetUptime: 20.75))

        let gapSample = HallGPSSpeedCalibrator.PairedSample(
            uptime: 21.5,
            rawHallSpeedKmh: 50.0,
            hallAgeSeconds: 0.0,
            gpsSpeedKmh: 45.0,
            gpsLocked: true,
            gpsHorizontalAccuracy: 4.0,
            gpsAgeSeconds: 0.75,
            gpsSampleTimestamp: 2000.0
        )
        XCTAssertNil(calibrator.ingest(gapSample, currentMultiplier: 1.0))
        XCTAssertEqual(calibrator.diagnostics.lastRejectionReason, .timeAlignmentUnavailable)
        XCTAssertEqual(calibrator.diagnostics.lastAlignmentMode, .unavailable)

        // Also verify direct fallback (empty history) rejects excessive raw time skew (> 0.65s).
        let directCal = HallGPSSpeedCalibrator()
        let skewed = HallGPSSpeedCalibrator.PairedSample(
            uptime: 30.0,
            rawHallSpeedKmh: 50.0,
            hallAgeSeconds: 0.1,
            gpsSpeedKmh: 45.0,
            gpsLocked: true,
            gpsHorizontalAccuracy: 4.0,
            gpsAgeSeconds: 1.2,
            gpsSampleTimestamp: 3000.0
        )
        XCTAssertNil(directCal.ingest(skewed, currentMultiplier: 1.0))
        XCTAssertEqual(directCal.diagnostics.lastRejectionReason, .timeAlignmentUnavailable)
    }

    func testCalibratedDisplaySpeedHardensNonFiniteAndNegativeBump() {
        XCTAssertEqual(
            HallGPSSpeedCalibrator.calibratedDisplaySpeed(
                rawHallSpeedKmh: .nan,
                multiplier: 1.0,
                longitudinalG: 0.2,
                leadCompensationEnabled: true,
                leadSeconds: 0.16
            ),
            0.0,
            accuracy: 1e-9
        )
        // Non-finite longitudinalG / bumpIntensity / leadSeconds must degrade safely to base speed.
        XCTAssertEqual(
            HallGPSSpeedCalibrator.calibratedDisplaySpeed(
                rawHallSpeedKmh: 40.0,
                multiplier: 0.9,
                longitudinalG: .nan,
                leadCompensationEnabled: true,
                leadSeconds: 0.16
            ),
            36.0,
            accuracy: 1e-9
        )
        // Negative bumpIntensity must be clamped to 0 (must NOT amplify lead delta > 1.0x).
        let zeroBump = HallGPSSpeedCalibrator.calibratedDisplaySpeed(
            rawHallSpeedKmh: 40.0,
            multiplier: 1.0,
            longitudinalG: 0.25,
            bumpIntensity: 0.0,
            leadCompensationEnabled: true,
            leadSeconds: 0.16
        )
        let negBump = HallGPSSpeedCalibrator.calibratedDisplaySpeed(
            rawHallSpeedKmh: 40.0,
            multiplier: 1.0,
            longitudinalG: 0.25,
            bumpIntensity: -0.40,
            leadCompensationEnabled: true,
            leadSeconds: 0.16
        )
        XCTAssertEqual(negBump, zeroBump, accuracy: 1e-9)
    }

    func testHallLeadModelHistoricalIntegralAndMutualExclusion() {
        // Uniform acceleration 2.0 m/s² over 0.30s -> expected historical delta = 2.0 * 0.30 * 3.6 = 2.16 km/h.
        let samples: [HallLeadCompensationModel.HistoricalAccelSample] = (0...15).map { idx in
            .init(uptime: 10.0 + Double(idx) * 0.02, forwardAccelMps2: 2.0)
        }
        let input = HallLeadCompensationModel.Input(
            rawHallSpeedKmh: 30.0,
            multiplier: 1.0,
            nowUptime: 10.30,
            trustedHallEffectiveUptime: 10.0,
            currentLongitudinalG: 2.0 / 9.80665,
            bumpIntensity: 0.0,
            enabled: true,
            imuAvailable: true,
            imuFresh: true,
            isStationaryLocked: false,
            historySamples: samples
        )

        let histOnly = HallLeadCompensationModel.evaluate(
            input: input,
            strategy: .historicalIntegralOnly,
            futurePolicy: .none
        )
        XCTAssertEqual(histOnly.coveredHistorySeconds, 0.30, accuracy: 1e-6)
        XCTAssertEqual(histOnly.historyDeltaKmh, 2.16, accuracy: 0.02)
        XCTAssertEqual(histOnly.futureDeltaKmh, 0.0, accuracy: 1e-9)
        XCTAssertTrue(histOnly.degradationReasons.isEmpty)

        // Total delay budget of 0.30s fully covered by history -> future remainder MUST be 0 (no double compensation).
        let hybridFullCovered = HallLeadCompensationModel.evaluate(
            input: input,
            strategy: .hybridHistoryAndFuture,
            futurePolicy: .totalDelayBudget(seconds: 0.30)
        )
        XCTAssertEqual(hybridFullCovered.effectiveFutureSeconds, 0.0, accuracy: 1e-9)
        XCTAssertEqual(hybridFullCovered.futureDeltaKmh, 0.0, accuracy: 1e-9)
        XCTAssertEqual(hybridFullCovered.totalDeltaKmh, histOnly.historyDeltaKmh, accuracy: 1e-6)

        // Total delay budget of 0.45s -> 0.30s history + 0.15s future (mutually exclusive).
        let hybridSplit = HallLeadCompensationModel.evaluate(
            input: input,
            strategy: .hybridHistoryAndFuture,
            futurePolicy: .totalDelayBudget(seconds: 0.45)
        )
        XCTAssertEqual(hybridSplit.effectiveFutureSeconds, 0.15, accuracy: 1e-6)
        XCTAssertGreaterThan(hybridSplit.futureDeltaKmh, 0.0)
    }

    func testHallLeadModelConservativeDegradationAndReplayComparison() {
        // 1. Untrusted hall timestamp (`nil`) degrades history cleanly without fabricating delay.
        let untrustedInput = HallLeadCompensationModel.Input(
            rawHallSpeedKmh: 35.0,
            multiplier: 1.0,
            nowUptime: 20.0,
            trustedHallEffectiveUptime: nil,
            currentLongitudinalG: 0.25,
            historySamples: [.init(uptime: 19.8, forwardAccelMps2: 2.0), .init(uptime: 20.0, forwardAccelMps2: 2.0)]
        )
        let untrustedOut = HallLeadCompensationModel.evaluate(
            input: untrustedInput,
            strategy: .historicalIntegralOnly
        )
        XCTAssertEqual(untrustedOut.historyDeltaKmh, 0.0, accuracy: 1e-9)
        XCTAssertTrue(untrustedOut.degradationReasons.contains(.untrustedHallTimestamp))

        // 2. Stationary lock (ZUPT) & stale IMU degrade to 0 delta.
        let staleOut = HallLeadCompensationModel.evaluate(
            input: .init(rawHallSpeedKmh: 25.0, nowUptime: 20.0, currentLongitudinalG: 0.3, imuFresh: false),
            strategy: .fixedExtrapolation
        )
        XCTAssertEqual(staleOut.totalDeltaKmh, 0.0, accuracy: 1e-9)
        XCTAssertEqual(staleOut.degradationReasons, [.imuUnavailableOrStale])

        let zuptOut = HallLeadCompensationModel.evaluate(
            input: .init(rawHallSpeedKmh: 5.0, nowUptime: 20.0, currentLongitudinalG: 0.3, isStationaryLocked: true),
            strategy: .fixedExtrapolation
        )
        XCTAssertEqual(zuptOut.totalDeltaKmh, 0.0, accuracy: 1e-9)
        XCTAssertEqual(zuptOut.degradationReasons, [.stationaryLocked])

        // 3. Replay comparison on throttle-release transient (accel was +3 m/s² then dropped to 0 at t_now):
        // Historical integral captures true speed gain over [t_hall, t_now], whereas fixed extrapolation sees a_now = 0.
        let transientSamples: [HallLeadCompensationModel.HistoricalAccelSample] = [
            .init(uptime: 30.00, forwardAccelMps2: 3.0),
            .init(uptime: 30.10, forwardAccelMps2: 3.0),
            .init(uptime: 30.20, forwardAccelMps2: 1.5),
            .init(uptime: 30.30, forwardAccelMps2: 0.0)
        ]
        // Exact trapezoidal integral = (3*0.1 + 2.25*0.1 + 0.75*0.1) = 0.60 m/s = 2.16 km/h.
        let frames = [
            HallLeadCompensationModel.ReplayFrame(
                input: .init(
                    rawHallSpeedKmh: 30.0,
                    nowUptime: 30.30,
                    trustedHallEffectiveUptime: 30.00,
                    currentLongitudinalG: 0.0,
                    historySamples: transientSamples
                ),
                groundTruthSpeedKmh: 32.16
            )
        ]
        let fixedMetrics = HallLeadCompensationModel.evaluateReplay(
            frames: frames,
            strategy: .fixedExtrapolation,
            futurePolicy: .explicitFutureWindow(seconds: 0.16)
        )
        let histMetrics = HallLeadCompensationModel.evaluateReplay(
            frames: frames,
            strategy: .historicalIntegralOnly,
            futurePolicy: .none
        )
        XCTAssertLessThan(histMetrics.meanAbsErrorKmh, fixedMetrics.meanAbsErrorKmh)
        XCTAssertEqual(histMetrics.meanAbsErrorKmh, 0.0, accuracy: 0.02)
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

    func testPowerWaveformPerThemePositionRoundTripAndClamping() {
        let prevPositions = GlobalPowerWaveformOverlay.allPositions()
        defer { GlobalPowerWaveformOverlay.replaceAllPositions(prevPositions) }
        GlobalPowerWaveformOverlay.replaceAllPositions([:])

        let phoneScreen = DashScreenProfile.phoneFullScreen(
            aspectRatio: 19.5 / 9.0,
            leftSafeFraction: 0.05,
            rightSafeFraction: 0.05,
            topSafeFraction: 0.02,
            bottomSafeFraction: 0.04
        )
        let defaultRect = PowerWaveformOverlayState.cardRect(for: phoneScreen, themeId: "minimal_bright")

        // Setting position for theme A does not affect theme B
        let topLeftPos = PowerWaveformNormalizedPosition(x: 0.0, y: 0.0)
        GlobalPowerWaveformOverlay.setPosition(topLeftPos, forThemeId: "minimal_bright")
        let movedRectA = PowerWaveformOverlayState.cardRect(for: phoneScreen, themeId: "minimal_bright")
        let unaffectedRectB = PowerWaveformOverlayState.cardRect(for: phoneScreen, themeId: "cyber_neon")
        XCTAssertNotEqual(movedRectA.minX, defaultRect.minX)
        XCTAssertNotEqual(movedRectA.minY, defaultRect.minY)
        XCTAssertEqual(unaffectedRectB, defaultRect)

        // Round-trip from origin -> normalized -> cardRect matches within 1pt rounding
        let targetOriginX = phoneScreen.width * 0.35
        let targetOriginY = phoneScreen.height * 0.25
        let normalized = PowerWaveformOverlayState.normalizedPosition(
            forCardOriginX: targetOriginX,
            originY: targetOriginY,
            on: phoneScreen
        )
        let roundTripped = PowerWaveformOverlayState.cardRect(
            for: phoneScreen,
            customPosition: normalized
        )
        XCTAssertEqual(roundTripped.minX, targetOriginX, accuracy: 1.0)
        XCTAssertEqual(roundTripped.minY, targetOriginY, accuracy: 1.0)

        // Out-of-bounds and NaN values clamp cleanly inside movable safe bounds
        let clampedOut = PowerWaveformNormalizedPosition(x: -5.0, y: 9.0)
        XCTAssertEqual(clampedOut.x, 0.0, accuracy: 1e-9)
        XCTAssertEqual(clampedOut.y, 1.0, accuracy: 1e-9)
        let clampedNaN = PowerWaveformNormalizedPosition(x: .nan, y: .infinity)
        XCTAssertEqual(clampedNaN.x, 0.5, accuracy: 1e-9)
        XCTAssertEqual(clampedNaN.y, 0.5, accuracy: 1e-9)

        // Casting to 5" scooter screen with floatingKeepout pushes card clear of keepout if placed on top of it
        let fiveInch = DashScreenProfile.fiveInch
        if let keepout = fiveInch.floatingKeepout {
            let overKeepout = PowerWaveformOverlayState.normalizedPosition(
                forCardOriginX: keepout.minX,
                originY: keepout.minY,
                on: fiveInch
            )
            let castRect = PowerWaveformOverlayState.cardRect(for: fiveInch, customPosition: overKeepout)
            XCTAssertGreaterThanOrEqual(castRect.minY, keepout.maxY + 7.5)
        }

        // Clearing theme position falls back to default rect
        GlobalPowerWaveformOverlay.setPosition(nil, forThemeId: "minimal_bright")
        XCTAssertNil(GlobalPowerWaveformOverlay.position(forThemeId: "minimal_bright"))
        XCTAssertEqual(
            PowerWaveformOverlayState.cardRect(for: phoneScreen, themeId: "minimal_bright"),
            defaultRect
        )
    }

    func testLocalBackdropTextContrastResolvesDarkLightAndBusyRegions() {
        let whiteInput = DashColor(r: 255, g: 255, b: 255, a: 0.9)
        let darkBg = LocalBackdropStats(meanLuma: 0.14, minLuma: 0.10, maxLuma: 0.18, sampleCount: 9)
        let overDark = LightAppearanceColorMapper.resolveTextAppearanceOverBackdrop(
            color: whiteInput,
            strokeColor: nil,
            strokeWidthPercent: 0,
            glowColor: nil,
            backdrop: darkBg
        )
        XCTAssertGreaterThan(overDark.color.r, 235)
        XCTAssertEqual(overDark.color.a, 0.9, accuracy: 1e-6)
        XCTAssertNil(overDark.strokeColor)

        let lightBg = LocalBackdropStats(meanLuma: 0.88, minLuma: 0.84, maxLuma: 0.92, sampleCount: 9)
        let overLight = LightAppearanceColorMapper.resolveTextAppearanceOverBackdrop(
            color: whiteInput,
            strokeColor: nil,
            strokeWidthPercent: 0,
            glowColor: nil,
            backdrop: lightBg
        )
        XCTAssertLessThan(overLight.color.r, 35)
        XCTAssertEqual(overLight.color.a, 0.9, accuracy: 1e-6)
        XCTAssertNil(overLight.strokeColor)

        // Busy textured region with high luminance variance must gain a contrasting stroke to prevent flicker/legibility loss.
        let busyBg = LocalBackdropStats(meanLuma: 0.50, minLuma: 0.10, maxLuma: 0.92, sampleCount: 9)
        let overBusy = LightAppearanceColorMapper.resolveTextAppearanceOverBackdrop(
            color: whiteInput,
            strokeColor: nil,
            strokeWidthPercent: 0,
            glowColor: nil,
            backdrop: busyBg
        )
        XCTAssertNotNil(overBusy.strokeColor)
        XCTAssertLessThan(overBusy.strokeWidthPercent, 0.0)

        // Gradient text over dark local backdrop keeps neutral stops bright instead of inverting them dark.
        let grad = LightAppearanceColorMapper.resolveGradientTextOverBackdrop(
            colors: [DashColor(r: 255, g: 255, b: 255, a: 1), DashColor(r: 180, g: 180, b: 180, a: 1)],
            glowColor: DashColor(r: 0, g: 220, b: 255, a: 0.8),
            backdrop: darkBg
        )
        XCTAssertGreaterThan(grad.colors[0].r, 230)
        XCTAssertGreaterThan(grad.colors[1].r, 175)
    }

    func testCastStartupDiagnosticsMilestonesAndNonWhiteRatio() {
        let diag = CastStartupDiagnostics()
        diag.beginSession(modelBadge: "5寸", uptime: 100.0)
        XCTAssertTrue(diag.needsFirstFrameProbe)

        diag.recordRender(uptime: 100.05, renderMs: 8.5, spriteCacheEntries: 4)
        diag.recordFirstFrameNonWhiteRatio(0.75)
        XCTAssertFalse(diag.needsFirstFrameProbe)

        let hbLine = diag.recordHeartbeatReply(uptime: 100.30)
        XCTAssertNotNil(hbLine)
        XCTAssertTrue(hbLine?.contains("[CAST-DIAG]") == true)
        XCTAssertTrue(hbLine?.contains("heartbeat_5013") == true)

        let idrLine = diag.recordFrameSent(isKeyframe: true, uptime: 100.42)
        XCTAssertNotNil(idrLine)
        XCTAssertTrue(idrLine?.contains("first_idr") == true)

        let wakeLine = diag.recordWakeAck(uptime: 100.55)
        XCTAssertNotNil(wakeLine)
        let postWakeLine = diag.recordFrameSent(isKeyframe: true, uptime: 100.62)
        XCTAssertNotNil(postWakeLine)
        XCTAssertTrue(postWakeLine?.contains("post_wake_idr") == true)

        let snap = diag.snapshot()
        XCTAssertEqual(snap.firstFrameSpriteCacheEntries, 4)
        XCTAssertEqual(snap.firstFrameNonWhitePixelRatio ?? -1, 0.75, accuracy: 1e-6)
        XCTAssertEqual(snap.postHeartbeatIDRSentUptime ?? 0, 100.42, accuracy: 1e-6)
        XCTAssertEqual(snap.postWakeIDRSentUptime ?? 0, 100.62, accuracy: 1e-6)

        // Verify computeNonWhitePixelRatio composites premultiplied BGRA over white:
        // transparent (0,0,0,0) and white (255,255,255,255) -> 0.0; opaque dark (10,10,10,255) -> 1.0.
        func makeBuffer(b: UInt8, g: UInt8, r: UInt8, a: UInt8) -> CVPixelBuffer? {
            var pb: CVPixelBuffer?
            let status = CVPixelBufferCreate(
                kCFAllocatorDefault, 32, 20, kCVPixelFormatType_32BGRA, nil, &pb
            )
            guard status == kCVReturnSuccess, let buffer = pb else { return nil }
            CVPixelBufferLockBaseAddress(buffer, [])
            defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
            if let base = CVPixelBufferGetBaseAddress(buffer) {
                let ptr = base.assumingMemoryBound(to: UInt8.self)
                let bpr = CVPixelBufferGetBytesPerRow(buffer)
                for y in 0..<20 {
                    for x in 0..<32 {
                        let off = y * bpr + x * 4
                        ptr[off] = b
                        ptr[off + 1] = g
                        ptr[off + 2] = r
                        ptr[off + 3] = a
                    }
                }
            }
            return buffer
        }
        if let transparentBuf = makeBuffer(b: 0, g: 0, r: 0, a: 0),
           let whiteBuf = makeBuffer(b: 255, g: 255, r: 255, a: 255),
           let darkBuf = makeBuffer(b: 10, g: 10, r: 10, a: 255) {
            XCTAssertEqual(CastStartupDiagnostics.computeNonWhitePixelRatio(pixelBuffer: transparentBuf) ?? -1, 0.0, accuracy: 1e-6)
            XCTAssertEqual(CastStartupDiagnostics.computeNonWhitePixelRatio(pixelBuffer: whiteBuf) ?? -1, 0.0, accuracy: 1e-6)
            XCTAssertEqual(CastStartupDiagnostics.computeNonWhitePixelRatio(pixelBuffer: darkBuf) ?? -1, 1.0, accuracy: 1e-6)
        } else {
            XCTFail("Failed to allocate 32BGRA CVPixelBuffer for non-white ratio test")
        }
    }

    func testStrictVehicleBLEHallSampleRejectsExternalControllerWithoutPowerAndResetsSession() {
        var base = TelemetrySnapshot()
        base.speedKmh = 30.0
        base.telemetrySource = .gpsIMU

        var nb = VehicleBLETelemetry()
        nb.speedKmh = 32.0
        nb.lastSpeedUpdatedUptime = 100.0

        var ctrl = ExternalControllerTelemetry()
        ctrl.speedKmh = 35.0
        ctrl.lastSpeedUpdatedUptime = 100.0
        ctrl.powerWatts = nil

        var history: [Double] = []
        var lastHistAt: TimeInterval = 0
        let arb = TelemetrySourceArbiter.merge(
            baseGpsSnapshot: base,
            nowUptime: 100.1,
            preferNinebotBLE: true,
            ninebotConnected: true,
            ninebotTelemetry: nb,
            ninebotSpeedHz: 10,
            ninebotRangeMode: .standard,
            controllerEnabled: true,
            useControllerSpeed: true,
            controllerConnected: true,
            controllerTelemetry: ctrl,
            controllerSpeedHz: 10,
            controllerImuDeltaKmh: 0,
            bmsPowerFallbackWatts: nil,
            bmsPeakPowerWatts: 0,
            bmsPeakRegenWatts: 0,
            bmsUpdatedUptime: nil,
            bmsMaxAgeSec: 3.0,
            ninebotSpeedMultiplier: 1.0,
            ninebotSpeedLeadDeltaKmh: 0.0,
            speedHistory: &history,
            lastHistoryUptime: &lastHistAt
        )

        XCTAssertFalse(arb.controllerOwnsSpeedAndPower)
        XCTAssertEqual(arb.snapshot.telemetrySource, .externalController)
        XCTAssertNil(
            HallGPSSpeedCalibrator.extractStrictVehicleBLEHallSample(
                arbiterResult: arb,
                ninebotConnected: true
            )
        )

        let arbVehicleBLE = TelemetrySourceArbiter.merge(
            baseGpsSnapshot: base,
            nowUptime: 100.2,
            preferNinebotBLE: true,
            ninebotConnected: true,
            ninebotTelemetry: nb,
            ninebotSpeedHz: 10,
            ninebotRangeMode: .standard,
            controllerEnabled: false,
            useControllerSpeed: false,
            controllerConnected: false,
            controllerTelemetry: ctrl,
            controllerSpeedHz: 0,
            controllerImuDeltaKmh: 0,
            bmsPowerFallbackWatts: nil,
            bmsPeakPowerWatts: 0,
            bmsPeakRegenWatts: 0,
            bmsUpdatedUptime: nil,
            bmsMaxAgeSec: 3.0,
            ninebotSpeedMultiplier: 1.0,
            ninebotSpeedLeadDeltaKmh: 0.0,
            speedHistory: &history,
            lastHistoryUptime: &lastHistAt
        )
        let extracted = HallGPSSpeedCalibrator.extractStrictVehicleBLEHallSample(
            arbiterResult: arbVehicleBLE,
            ninebotConnected: true
        )
        XCTAssertNotNil(extracted)
        XCTAssertEqual(extracted?.rawHallSpeedKmh ?? -1, 32.0, accuracy: 1e-6)
        XCTAssertNil(
            HallGPSSpeedCalibrator.extractStrictVehicleBLEHallSample(
                arbiterResult: arbVehicleBLE,
                ninebotConnected: false
            )
        )

        // Verify resetSamplingSession clears Hall history & steady window without wiping cooldown/ignored state.
        let cal = HallGPSSpeedCalibrator()
        cal.recordRawHallSpeed(uptime: 10.0, rawHallSpeedKmh: 30.0, hallAgeSeconds: 0.05)
        cal.recordRawHallSpeed(uptime: 10.5, rawHallSpeedKmh: 30.0, hallAgeSeconds: 0.05)
        _ = cal.ingest(
            .init(
                uptime: 10.5,
                rawHallSpeedKmh: 30.0,
                hallAgeSeconds: 0.05,
                gpsSpeedKmh: 27.0,
                gpsLocked: true,
                gpsHorizontalAccuracy: 5.0,
                gpsSpeedAccuracy: 0.4,
                gpsAgeSeconds: 0.1,
                gpsSampleTimestamp: 1000.0
            ),
            currentMultiplier: 1.0
        )
        XCTAssertGreaterThan(cal.diagnostics.hallHistoryCount, 0)
        XCTAssertGreaterThan(cal.diagnostics.acceptedWindowCount, 0)
        cal.resetSamplingSession()
        XCTAssertEqual(cal.diagnostics.hallHistoryCount, 0)
        XCTAssertEqual(cal.diagnostics.acceptedWindowCount, 0)
    }

    func testSplitAuthoritativeAndDisplaySpeedIsolatesLeadCompensationFromAuthoritativeSpeed() {
        var bleSnap = TelemetrySnapshot()
        bleSnap.telemetrySource = .vehicleBLE
        bleSnap.speedKmh = 2.1

        let splitDecel = HallGPSSpeedCalibrator.splitAuthoritativeAndDisplaySpeed(
            authoritativeSnapshot: bleSnap,
            ninebotLeadDeltaKmh: -0.35
        )
        XCTAssertEqual(splitDecel.authoritativeSpeedKmh, 2.1, accuracy: 1e-6)
        XCTAssertGreaterThanOrEqual(splitDecel.authoritativeSpeedKmh, 2.0)
        XCTAssertEqual(splitDecel.displaySpeedKmh, 1.75, accuracy: 1e-6)

        let splitAccel = HallGPSSpeedCalibrator.splitAuthoritativeAndDisplaySpeed(
            authoritativeSnapshot: bleSnap,
            ninebotLeadDeltaKmh: 1.4
        )
        XCTAssertEqual(splitAccel.authoritativeSpeedKmh, 2.1, accuracy: 1e-6)
        XCTAssertEqual(splitAccel.displaySpeedKmh, 3.5, accuracy: 1e-6)

        var gpsSnap = TelemetrySnapshot()
        gpsSnap.telemetrySource = .gpsIMU
        gpsSnap.speedKmh = 25.0
        let splitNonBLE = HallGPSSpeedCalibrator.splitAuthoritativeAndDisplaySpeed(
            authoritativeSnapshot: gpsSnap,
            ninebotLeadDeltaKmh: 2.5
        )
        XCTAssertEqual(splitNonBLE.authoritativeSpeedKmh, 25.0, accuracy: 1e-6)
        XCTAssertEqual(splitNonBLE.displaySpeedKmh, 25.0, accuracy: 1e-6)
    }

    func testGradientTextOverBrightBackdropKeepsDarkNeutralStopsLegible() {
        let brightBg = LocalBackdropStats(meanLuma: 0.86, minLuma: 0.80, maxLuma: 0.92, sampleCount: 9)
        let darkNeutralStops = [
            DashColor(r: 0, g: 0, b: 0, a: 0.95),
            DashColor(r: 50, g: 50, b: 50, a: 0.85)
        ]
        let resolvedLight = LightAppearanceColorMapper.resolveGradientTextOverBackdrop(
            colors: darkNeutralStops,
            glowColor: DashColor(r: 0, g: 220, b: 255, a: 0.8),
            backdrop: brightBg
        )
        XCTAssertEqual(resolvedLight.colors.count, 2)
        XCTAssertLessThan(resolvedLight.colors[0].r, 80)
        XCTAssertLessThan(resolvedLight.colors[1].r, 80)
        XCTAssertLessThan(resolvedLight.colors[0].r, resolvedLight.colors[1].r)
        XCTAssertEqual(resolvedLight.colors[0].a, 0.95, accuracy: 1e-6)
        XCTAssertEqual(resolvedLight.colors[1].a, 0.85, accuracy: 1e-6)

        let darkBg = LocalBackdropStats(meanLuma: 0.14, minLuma: 0.10, maxLuma: 0.18, sampleCount: 9)
        let resolvedDark = LightAppearanceColorMapper.resolveGradientTextOverBackdrop(
            colors: [
                DashColor(r: 20, g: 20, b: 20, a: 1.0),
                DashColor(r: 230, g: 230, b: 230, a: 1.0)
            ],
            glowColor: DashColor(r: 0, g: 0, b: 0, a: 0),
            backdrop: darkBg
        )
        XCTAssertGreaterThan(resolvedDark.colors[0].r, 190)
        XCTAssertGreaterThan(resolvedDark.colors[1].r, resolvedDark.colors[0].r)
    }

    func testDashboardTargetIPPolicyValidatesAndSanitizesIPv4() {
        XCTAssertTrue(DashboardTargetIPPolicy.isValidIPv4("192.168.1.1"))
        XCTAssertTrue(DashboardTargetIPPolicy.isValidIPv4("192.168.49.1"))
        XCTAssertFalse(DashboardTargetIPPolicy.isValidIPv4("192.168.1"))
        XCTAssertFalse(DashboardTargetIPPolicy.isValidIPv4("192.168.1.999"))
        XCTAssertFalse(DashboardTargetIPPolicy.isValidIPv4("192.168.01.1"))
        XCTAssertFalse(DashboardTargetIPPolicy.isValidIPv4("192.168.1.1:5012"))
        XCTAssertFalse(DashboardTargetIPPolicy.isValidIPv4("abc"))

        XCTAssertEqual(
            DashboardTargetIPPolicy.validateInput(" 192.168.1.1 ", brand: .ninebot, defaultIP: "192.168.1.1"),
            .valid(normalizedIP: "192.168.1.1")
        )
        XCTAssertEqual(
            DashboardTargetIPPolicy.validateInput("", brand: .ninebot, defaultIP: "192.168.1.1"),
            .emptyRequiresDefault(defaultIP: "192.168.1.1")
        )
        XCTAssertEqual(
            DashboardTargetIPPolicy.validateInput("", brand: .zeeho, defaultIP: ""),
            .valid(normalizedIP: "")
        )
        if case .invalid = DashboardTargetIPPolicy.validateInput("192.168.1.999", brand: .ninebot, defaultIP: "192.168.1.1") {
            // expected
        } else {
            XCTFail("Expected invalid result for out-of-range octet")
        }

        XCTAssertEqual(
            DashboardTargetIPPolicy.sanitizePersistedIP("192.168.1.", brand: .ninebot, defaultIP: "192.168.1.1"),
            "192.168.1.1"
        )
        XCTAssertEqual(
            DashboardTargetIPPolicy.sanitizePersistedIP("192.168.49.1", brand: .ninebot, defaultIP: "192.168.1.1"),
            "192.168.49.1"
        )
        XCTAssertEqual(
            DashboardTargetIPPolicy.sanitizePersistedIP("", brand: .zeeho, defaultIP: ""),
            ""
        )
    }
}
