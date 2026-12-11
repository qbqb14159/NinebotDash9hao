// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

import XCTest
@testable import NinebotDashCore

final class CustomStage1HubAndOverlayTests: XCTestCase {

    // MARK: - #4 Energy Integration, Rolling Wh/km & Dynamic Range

    func testEnergyIntegrationDeadbandAndNanFiltering() {
        let hub = CustomRideSessionHub()

        var s0 = TelemetrySnapshot()
        s0.timestamp = Date(timeIntervalSince1970: 1000.0)
        s0.speedKmh = 36.0
        s0.tripDistanceKm = 0.0
        s0.vehiclePowerWatts = 10.0 // inside ±15W deadband
        _ = hub.ingestRenderSnapshot(s0)

        var s1 = s0
        s1.timestamp = Date(timeIntervalSince1970: 1001.0)
        s1.vehiclePowerWatts = -12.0 // inside ±15W deadband
        _ = hub.ingestRenderSnapshot(s1)

        var s2 = s1
        s2.timestamp = Date(timeIntervalSince1970: 1002.0)
        s2.vehiclePowerWatts = Double.nan // invalid NaN
        _ = hub.ingestRenderSnapshot(s2)

        var s3 = s2
        s3.timestamp = Date(timeIntervalSince1970: 1003.0)
        s3.vehiclePowerWatts = Double.infinity // invalid Inf
        let mDead = hub.ingestRenderSnapshot(s3)
        XCTAssertEqual(mDead.consumedWh, 0.0, accuracy: 1e-6)
        XCTAssertEqual(mDead.regenWh, 0.0, accuracy: 1e-6)

        // +3600W for 1s => +1.0 Wh consumed
        var s4 = s3
        s4.timestamp = Date(timeIntervalSince1970: 1004.0)
        s4.vehiclePowerWatts = 3600.0
        _ = hub.ingestRenderSnapshot(s4)

        // -1800W for 1s => +0.5 Wh regen
        var s5 = s4
        s5.timestamp = Date(timeIntervalSince1970: 1005.0)
        s5.vehiclePowerWatts = -1800.0
        let mActive = hub.ingestRenderSnapshot(s5)
        XCTAssertEqual(mActive.consumedWh, 1.0, accuracy: 1e-4)
        XCTAssertEqual(mActive.regenWh, 0.5, accuracy: 1e-4)
    }

    func testRollingWhPerKmMinDistanceThresholdAndDynamicRange() {
        let hub = CustomRideSessionHub(
            config: CustomRideSessionConfig(fallbackNominalPackWh: 2160.0)
        )
        var bms = BMSTelemetry()
        bms.socPercent = 70
        bms.packVoltageVolts = 74.0
        bms.remainingCapacityAh = 20.0 // 20Ah * 72V = 1440 Wh
        bms.designCapacityAh = 30.0
        bms.dischargePowerWatts = 1080.0
        hub.updateBMSTelemetry(bms, connected: true, at: 1000.0)

        // Ride at 36 km/h (0.01 km/s) @ 1080W => 30 Wh/km
        // First 20s = 0.20 km (< 0.30 km threshold) -> whPerKm must be nil ("-- Wh/km")
        var lastMetrics = CustomEnergyMetrics()
        for sec in 0...20 {
            var snap = TelemetrySnapshot()
            snap.timestamp = Date(timeIntervalSince1970: 1000.0 + Double(sec))
            snap.speedKmh = 36.0
            snap.tripDistanceKm = Double(sec) * 0.01
            snap.vehiclePowerWatts = 1080.0
            snap.batteryNominalVoltage = 72
            snap.vehicleBatteryPercent = 70
            lastMetrics = hub.ingestRenderSnapshot(snap)
        }
        XCTAssertNil(lastMetrics.whPerKm)
        XCTAssertNil(lastMetrics.dynamicRangeKm)
        XCTAssertEqual(lastMetrics.compactOverlayLabel, "-- Wh/km")

        // Continue to 100s = 1.00 km -> whPerKm ~ 30 Wh/km, range ~ 1440 / 30 = 48 km
        for sec in 21...100 {
            var snap = TelemetrySnapshot()
            snap.timestamp = Date(timeIntervalSince1970: 1000.0 + Double(sec))
            snap.speedKmh = 36.0
            snap.tripDistanceKm = Double(sec) * 0.01
            snap.vehiclePowerWatts = 1080.0
            snap.batteryNominalVoltage = 72
            snap.vehicleBatteryPercent = 70
            lastMetrics = hub.ingestRenderSnapshot(snap)
        }
        XCTAssertNotNil(lastMetrics.whPerKm)
        XCTAssertEqual(lastMetrics.whPerKm ?? 0, 30.0, accuracy: 0.8)
        XCTAssertEqual(lastMetrics.dynamicRangeKm ?? 0, 48.0, accuracy: 1.5)
        XCTAssertEqual(lastMetrics.compactOverlayLabel, "30 Wh/km · 剩 48 km")
    }

    // MARK: - #2 SafetyGuardianOverlay (YYBMS & Factory TPMS)

    func testSafetyGuardianZeroFootprintWhenHealthyAndDebouncesCellDelta() {
        let guardian = SafetyGuardianState()
        let config = SafetyGuardianConfig(
            cellDeltaThresholdMv: 50,
            displayDurationSec: 5.0,
            debounceSec: 1.5,
            cooldownSec: 30.0
        )

        var snap = TelemetrySnapshot()
        var bms = BMSTelemetry()
        bms.deltaCellMillivolts = 32
        bms.temperaturesC = [31.0, 32.5]
        bms.mosfetTempC = 42.0
        bms.packVoltageVolts = 76.0
        bms.currentAmps = -10.0

        // Healthy -> nil (0 footprint)
        XCTAssertNil(guardian.evaluate(snapshot: snap, bms: bms, bmsConnected: true, config: config, at: 100.0))

        // Spike above 50 mV -> not triggered before 1.5s debounce
        bms.deltaCellMillivolts = 68
        XCTAssertNil(guardian.evaluate(snapshot: snap, bms: bms, bmsConnected: true, config: config, at: 101.0))
        XCTAssertNil(guardian.evaluate(snapshot: snap, bms: bms, bmsConnected: true, config: config, at: 102.0))

        // At 1.5s+ -> triggered
        let active = guardian.evaluate(snapshot: snap, bms: bms, bmsConnected: true, config: config, at: 102.6)
        XCTAssertEqual(active?.alert.kind, .bmsCellDeltaHigh)
        XCTAssertEqual(active?.alert.severity, .warning)
        XCTAssertTrue(active?.alert.bannerText.contains("68 mV") == true)

        // Remains visible during 5s display window
        let stillActive = guardian.evaluate(snapshot: snap, bms: bms, bmsConnected: true, config: config, at: 105.0)
        XCTAssertEqual(stillActive?.alert.kind, .bmsCellDeltaHigh)

        // After 5s display expires -> enters 30s cooldown (returns nil even if delta stays high)
        XCTAssertNil(guardian.evaluate(snapshot: snap, bms: bms, bmsConnected: true, config: config, at: 107.7))
        XCTAssertNil(guardian.evaluate(snapshot: snap, bms: bms, bmsConnected: true, config: config, at: 120.0))

        // Higher-priority protection flag preempts or fires immediately after debounce
        bms.faultCode = 0x04
        bms.faultSummary = "过流保护"
        _ = guardian.evaluate(snapshot: snap, bms: bms, bmsConnected: true, config: config, at: 121.0)
        let critical = guardian.evaluate(snapshot: snap, bms: bms, bmsConnected: true, config: config, at: 122.6)
        XCTAssertEqual(critical?.alert.kind, .bmsProtectionFlag)
        XCTAssertEqual(critical?.alert.severity, .critical)
        snap.timestamp = Date(timeIntervalSince1970: 122.6)
    }

    func testSafetyGuardianDetectsVoltageSagAndTPMSButIgnoresSamplePreview() {
        let guardian = SafetyGuardianState()
        let config = SafetyGuardianConfig(
            voltageSagDropVolts: 5.0,
            voltageSagMinDischargeAmps: 25.0,
            tireLowBar: 1.8,
            tireHighBar: 3.2,
            tireTempThresholdC: 65.0,
            displayDurationSec: 5.0,
            debounceSec: 1.0,
            cooldownSec: 10.0
        )

        var snap = TelemetrySnapshot()
        // Sample preview TPMS must NEVER trigger alerts
        snap.tirePressure = TirePressureReading(
            frontPressureBar: 1.2,
            frontTemperatureC: 80.0,
            rearPressureBar: 3.8,
            rearTemperatureC: 80.0,
            isSamplePreview: true
        )
        XCTAssertNil(guardian.evaluate(snapshot: snap, bms: nil, bmsConnected: false, config: config, at: 10.0))
        XCTAssertNil(guardian.evaluate(snapshot: snap, bms: nil, bmsConnected: false, config: config, at: 12.0))

        // Real low tire pressure triggers critical alert
        snap.tirePressure = TirePressureReading(
            frontPressureBar: 1.55,
            frontTemperatureC: 28.0,
            rearPressureBar: 2.5,
            rearTemperatureC: 30.0,
            isSamplePreview: false
        )
        _ = guardian.evaluate(snapshot: snap, bms: nil, bmsConnected: false, config: config, at: 20.0)
        let tpmsAlert = guardian.evaluate(snapshot: snap, bms: nil, bmsConnected: false, config: config, at: 21.1)
        XCTAssertEqual(tpmsAlert?.alert.kind, .tirePressureLow)
        XCTAssertEqual(tpmsAlert?.alert.severity, .critical)

        // Voltage sag detection on a fresh guardian
        let sagGuardian = SafetyGuardianState()
        var bms = BMSTelemetry()
        bms.packVoltageVolts = 78.0
        bms.currentAmps = -5.0 // light load establishes 78V baseline
        _ = sagGuardian.evaluate(snapshot: TelemetrySnapshot(), bms: bms, bmsConnected: true, config: config, at: 100.0)

        bms.packVoltageVolts = 71.5 // 6.5V sag under 40A load
        bms.currentAmps = -40.0
        _ = sagGuardian.evaluate(snapshot: TelemetrySnapshot(), bms: bms, bmsConnected: true, config: config, at: 101.0)
        let sagAlert = sagGuardian.evaluate(snapshot: TelemetrySnapshot(), bms: bms, bmsConnected: true, config: config, at: 102.1)
        XCTAssertEqual(sagAlert?.alert.kind, .bmsVoltageSag)
    }

    // MARK: - #10 Power-Off / BLE-Disconnect 5s Debounced Auto-Stop & Archive

    func testPowerOffAutoStopDebounces5SecondsAndCancelsOnReconnect() {
        let hub = CustomRideSessionHub(
            config: CustomRideSessionConfig(
                autoStopOnPowerOffEnabled: true,
                powerOffDebounceSec: 5.0,
                minimumArchiveDistanceKm: 0.10
            )
        )

        // Before ever seeing vehicle online, disconnect must NOT trigger
        XCTAssertNil(hub.evaluatePowerOffAutoStop(
            isStreaming: true,
            bleConnected: false,
            vehicleMainPowerOn: nil,
            isSimulated: false,
            at: 100.0
        ))

        // Vehicle comes online and rides 0.50 km
        XCTAssertNil(hub.evaluatePowerOffAutoStop(
            isStreaming: true,
            bleConnected: true,
            vehicleMainPowerOn: true,
            isSimulated: false,
            at: 110.0
        ))
        var s0 = TelemetrySnapshot()
        s0.timestamp = Date(timeIntervalSince1970: 110.0)
        s0.speedKmh = 36.0
        s0.tripDistanceKm = 0.0
        s0.vehiclePowerWatts = 1000.0
        _ = hub.ingestRenderSnapshot(s0, isStreaming: true)

        var s1 = s0
        s1.timestamp = Date(timeIntervalSince1970: 114.0)
        s1.tripDistanceKm = 0.50
        _ = hub.ingestRenderSnapshot(s1, isStreaming: true)

        // Vehicle powers off briefly for 3s then turns back on -> cancelled
        XCTAssertNil(hub.evaluatePowerOffAutoStop(
            isStreaming: true,
            bleConnected: true,
            vehicleMainPowerOn: false,
            isSimulated: false,
            at: 120.0
        ))
        XCTAssertTrue(hub.isPowerOffCountdownActive)
        XCTAssertNil(hub.evaluatePowerOffAutoStop(
            isStreaming: true,
            bleConnected: true,
            vehicleMainPowerOn: false,
            isSimulated: false,
            at: 123.0
        ))
        XCTAssertNil(hub.evaluatePowerOffAutoStop(
            isStreaming: true,
            bleConnected: true,
            vehicleMainPowerOn: true,
            isSimulated: false,
            at: 123.5
        ))
        XCTAssertFalse(hub.isPowerOffCountdownActive)

        // BLE disconnects and stays disconnected for 5.0s -> triggers once with stop + archive
        XCTAssertNil(hub.evaluatePowerOffAutoStop(
            isStreaming: true,
            bleConnected: false,
            vehicleMainPowerOn: nil,
            isSimulated: false,
            at: 130.0
        ))
        XCTAssertNil(hub.evaluatePowerOffAutoStop(
            isStreaming: true,
            bleConnected: false,
            vehicleMainPowerOn: nil,
            isSimulated: false,
            at: 134.9
        ))
        let action = hub.evaluatePowerOffAutoStop(
            isStreaming: true,
            bleConnected: false,
            vehicleMainPowerOn: nil,
            isSimulated: false,
            at: 135.0
        )
        XCTAssertNotNil(action)
        XCTAssertEqual(action?.shouldStopStreaming, true)
        XCTAssertEqual(action?.reason, .bleDisconnected)
        XCTAssertNotNil(action?.archivedTrip)
        XCTAssertEqual(action?.archivedTrip?.distanceKm ?? 0, 0.50, accuracy: 0.01)

        // Subsequent ticks while still disconnected must NOT trigger again
        XCTAssertNil(hub.evaluatePowerOffAutoStop(
            isStreaming: false,
            bleConnected: false,
            vehicleMainPowerOn: nil,
            isSimulated: false,
            at: 145.0
        ))
    }

    func testPowerOffAutoStopDiscardsShortMovesUnder100mAndIgnoresDemoMode() {
        let hub = CustomRideSessionHub(
            config: CustomRideSessionConfig(
                autoStopOnPowerOffEnabled: true,
                powerOffDebounceSec: 5.0,
                minimumArchiveDistanceKm: 0.10
            )
        )

        // Online + short move of 0.04 km (40m)
        _ = hub.evaluatePowerOffAutoStop(
            isStreaming: true,
            bleConnected: true,
            vehicleMainPowerOn: true,
            isSimulated: false,
            at: 200.0
        )
        var s0 = TelemetrySnapshot()
        s0.timestamp = Date(timeIntervalSince1970: 200.0)
        s0.tripDistanceKm = 0.0
        _ = hub.ingestRenderSnapshot(s0, isStreaming: true)
        var s1 = s0
        s1.timestamp = Date(timeIntervalSince1970: 202.0)
        s1.tripDistanceKm = 0.04
        _ = hub.ingestRenderSnapshot(s1, isStreaming: true)

        // Demo mode never triggers
        XCTAssertNil(hub.evaluatePowerOffAutoStop(
            isStreaming: true,
            bleConnected: false,
            vehicleMainPowerOn: false,
            isSimulated: true,
            at: 210.0
        ))

        // Real power-off confirms after 5s: stops stream, discards < 100m trip
        _ = hub.evaluatePowerOffAutoStop(
            isStreaming: true,
            bleConnected: true,
            vehicleMainPowerOn: false,
            isSimulated: false,
            at: 220.0
        )
        let action = hub.evaluatePowerOffAutoStop(
            isStreaming: true,
            bleConnected: true,
            vehicleMainPowerOn: false,
            isSimulated: false,
            at: 225.1
        )
        XCTAssertEqual(action?.shouldStopStreaming, true)
        XCTAssertEqual(action?.reason, .vehiclePoweredOff)
        XCTAssertNil(action?.archivedTrip)
    }

    // MARK: - CustomOverlayHub Unified Dispatch

    func testCustomOverlayHubDrawsWaveformEnergyAndSafetyCapsuleViaSingleGateway() {
        let prevWaveform = GlobalPowerWaveformOverlay.isEnabled
        let prevSafety = GlobalSafetyGuardian.config
        defer {
            GlobalPowerWaveformOverlay.isEnabled = prevWaveform
            GlobalSafetyGuardian.config = prevSafety
        }

        GlobalPowerWaveformOverlay.isEnabled = true
        GlobalSafetyGuardian.config = SafetyGuardianConfig(
            isEnabled: true,
            cellDeltaThresholdMv: 50,
            displayDurationSec: 5.0,
            debounceSec: 0.0,
            cooldownSec: 30.0
        )

        let sessionHub = CustomRideSessionHub()
        let overlayHub = CustomOverlayHub()
        let mockCanvas = RecordingMockDashCanvas(screen: .fiveInch)

        var bms = BMSTelemetry()
        bms.deltaCellMillivolts = 85
        bms.socPercent = 80
        bms.remainingCapacityAh = 24.0
        bms.dischargePowerWatts = 1200.0
        sessionHub.updateBMSTelemetry(bms, connected: true, at: 500.0)

        var snap = TelemetrySnapshot()
        snap.timestamp = Date(timeIntervalSince1970: 500.0)
        snap.speedKmh = 40.0
        snap.vehiclePowerWatts = 1200.0
        snap.peakPowerWatts = 1800.0
        snap.batteryNominalVoltage = 72
        snap.vehicleBatteryPercent = 80

        overlayHub.drawPostFrame(
            canvas: mockCanvas,
            snapshot: snap,
            isLightTheme: false,
            sessionHub: sessionHub
        )

        XCTAssertTrue(mockCanvas.drawnTexts.contains(where: { $0.contains("Wh/km") }))
        XCTAssertTrue(mockCanvas.drawnTexts.contains(where: { $0.contains("单体压差过大") && $0.contains("85 mV") }))
        XCTAssertGreaterThanOrEqual(mockCanvas.pillCount, 1)
    }
}

private final class RecordingMockDashCanvas: DashCanvas {
    let screen: DashScreenProfile
    var drawnTexts: [String] = []
    var pillCount: Int = 0

    init(screen: DashScreenProfile) {
        self.screen = screen
    }

    func save() {}
    func restore() {}
    func translate(dx: Double, dy: Double) {}
    func scale(sx: Double, sy: Double) {}
    func clipRect(rect: DashRect) {}
    func clipPath(path: DashPath, evenOdd: Bool) {}
    func clipStrokedPath(path: DashPath, lineWidth: Double, cap: DashLineCap, join: DashLineJoin) {}
    func clipOutKeepouts() {}
    func clipOutNinebotKeepouts() {}
    func setShadow(blur: Double, color: DashColor) {}
    func clearShadow() {}
    func setFontDesign(design: DashFontDesign) {}
    func fillRect(rect: DashRect, color: DashColor) {}
    func fillPath(path: DashPath, color: DashColor) {}
    func strokePath(path: DashPath, color: DashColor, lineWidth: Double, cap: DashLineCap, join: DashLineJoin, dash: [Double]?) {}
    func fillCircle(cx: Double, cy: Double, radius: Double, color: DashColor) {}
    func drawLine(x1: Double, y1: Double, x2: Double, y2: Double, color: DashColor, width: Double, cap: DashLineCap) {}
    func drawArc(cx: Double, cy: Double, radius: Double, startDeg: Double, endDeg: Double, color: DashColor, lineWidth: Double, cap: DashLineCap) {}
    func drawPill(rect: DashRect, fill: DashColor, stroke: DashColor, radius: Double) { pillCount += 1 }
    func drawSolidCard(rect: DashRect, fill: DashColor, stroke: DashColor, radius: Double) {}
    func drawGlassCard(rect: DashRect) {}
    func fillLinearGradient(rect: DashRect, x1: Double, y1: Double, x2: Double, y2: Double, colors: [DashColor], locations: [Double]?) {}
    func drawRadialGlow(cx: Double, cy: Double, radius: Double, innerColor: DashColor, outerColor: DashColor) {}
    func drawRadialGradient(cx: Double, cy: Double, radius: Double, colors: [DashColor], locations: [Double]) {}
    func drawText(
        text: String,
        x: Double,
        y: Double,
        size: Double,
        weight: DashFontWeight,
        color: DashColor,
        align: DashTextAlign,
        monoDigits: Bool,
        glowColor: DashColor?,
        skew: Double,
        kern: Double,
        strokeColor: DashColor?,
        strokeWidthPercent: Double
    ) {
        drawnTexts.append(text)
    }
    func drawGradientText(
        text: String,
        x: Double,
        y: Double,
        size: Double,
        colors: [DashColor],
        glowColor: DashColor,
        skew: Double,
        align: DashTextAlign,
        kern: Double,
        horizontal: Bool
    ) {
        drawnTexts.append(text)
    }
    func drawImage(
        name: String,
        cx: Double,
        cy: Double,
        width: Double,
        height: Double,
        anchorX: Double,
        anchorY: Double,
        rotationDeg: Double,
        scaleX: Double,
        scaleY: Double,
        alpha: Double,
        additive: Bool
    ) {}
    var hasCustomWallpaper: Bool { false }
    func drawCustomWallpaper(rect: DashRect) {}
}
