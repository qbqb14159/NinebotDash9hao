import Foundation
import XCTest
@testable import NinebotDashCore

final class ReconnectBackoffPolicyTests: XCTestCase {

    func testThreeStageLadderForegroundAndBackground() {
        var tracker = ReconnectBackoffTracker()

        // Stage 1: Short disconnect (0 ..< 60s) -> 2, 4, 8, 15, 15
        let d1 = tracker.nextDelay(now: 100.0, isBackground: false)
        XCTAssertEqual(d1.stage, .short)
        XCTAssertEqual(d1.delaySec, 2.0, accuracy: 0.001)
        XCTAssertEqual(d1.totalAttempt, 1)

        let d2 = tracker.nextDelay(now: 102.0, isBackground: false)
        XCTAssertEqual(d2.stage, .short)
        XCTAssertEqual(d2.delaySec, 4.0, accuracy: 0.001)

        let d3 = tracker.nextDelay(now: 106.0, isBackground: false)
        XCTAssertEqual(d3.stage, .short)
        XCTAssertEqual(d3.delaySec, 8.0, accuracy: 0.001)

        let d4 = tracker.nextDelay(now: 114.0, isBackground: false)
        XCTAssertEqual(d4.stage, .short)
        XCTAssertEqual(d4.delaySec, 15.0, accuracy: 0.001)

        let d5 = tracker.nextDelay(now: 129.0, isBackground: false)
        XCTAssertEqual(d5.stage, .short)
        XCTAssertEqual(d5.delaySec, 15.0, accuracy: 0.001)

        // Stage 2: Medium disconnect (60 ..< 600s) -> 30, 60, 60
        let m1 = tracker.nextDelay(now: 160.0, isBackground: false)
        XCTAssertEqual(m1.stage, .medium)
        XCTAssertEqual(m1.delaySec, 30.0, accuracy: 0.001)
        XCTAssertEqual(m1.attemptInStage, 1)

        let m2 = tracker.nextDelay(now: 190.0, isBackground: false)
        XCTAssertEqual(m2.stage, .medium)
        XCTAssertEqual(m2.delaySec, 60.0, accuracy: 0.001)

        let m3 = tracker.nextDelay(now: 250.0, isBackground: true)
        XCTAssertEqual(m3.stage, .medium)
        XCTAssertEqual(m3.delaySec, 60.0, accuracy: 0.001)

        // Stage 3: Long disconnect (>= 600s) -> foreground 180s, background 300s
        let lFg = tracker.nextDelay(now: 700.0, isBackground: false)
        XCTAssertEqual(lFg.stage, .long)
        XCTAssertEqual(lFg.delaySec, 180.0, accuracy: 0.001)

        let lBg = tracker.nextDelay(now: 880.0, isBackground: true)
        XCTAssertEqual(lBg.stage, .long)
        XCTAssertEqual(lBg.delaySec, 300.0, accuracy: 0.001)
        XCTAssertEqual(tracker.snapshot.currentStage, .long)
        XCTAssertEqual(tracker.snapshot.totalAttempts, 10)
    }

    func testResetRestoresShortStageImmediately() {
        var tracker = ReconnectBackoffTracker()
        _ = tracker.nextDelay(now: 100.0, isBackground: false)
        let longDecision = tracker.nextDelay(now: 800.0, isBackground: true)
        XCTAssertEqual(longDecision.stage, .long)
        XCTAssertEqual(longDecision.delaySec, 300.0, accuracy: 0.001)

        tracker.reset()
        XCTAssertNil(tracker.snapshot.disconnectStartedAt)
        XCTAssertEqual(tracker.snapshot.totalAttempts, 0)
        XCTAssertEqual(tracker.snapshot.currentStage, .short)

        let recovered = tracker.nextDelay(now: 805.0, isBackground: false)
        XCTAssertEqual(recovered.stage, .short)
        XCTAssertEqual(recovered.delaySec, 2.0, accuracy: 0.001)
        XCTAssertEqual(recovered.totalAttempt, 1)
    }

    func testConnectedReprobeSlowdownPolicyAndTracker() {
        XCTAssertEqual(ReconnectBackoffPolicy.connectedReprobeInterval(elapsedWithoutMatchSec: 0.0), 3.0, accuracy: 0.001)
        XCTAssertEqual(ReconnectBackoffPolicy.connectedReprobeInterval(elapsedWithoutMatchSec: 59.9), 3.0, accuracy: 0.001)
        XCTAssertEqual(ReconnectBackoffPolicy.connectedReprobeInterval(elapsedWithoutMatchSec: 60.0), 15.0, accuracy: 0.001)
        XCTAssertEqual(ReconnectBackoffPolicy.connectedReprobeInterval(elapsedWithoutMatchSec: 180.0), 15.0, accuracy: 0.001)

        var tracker = ConnectedReprobeTracker()
        tracker.start(now: 500.0)
        XCTAssertFalse(tracker.isSlowedDown)
        XCTAssertEqual(tracker.nextInterval(now: 559.0), 3.0, accuracy: 0.001)
        XCTAssertFalse(tracker.isSlowedDown)

        XCTAssertEqual(tracker.nextInterval(now: 560.0), 15.0, accuracy: 0.001)
        XCTAssertTrue(tracker.isSlowedDown)

        tracker.reset()
        XCTAssertFalse(tracker.isSlowedDown)
        tracker.start(now: 565.0)
        XCTAssertEqual(tracker.nextInterval(now: 568.0), 3.0, accuracy: 0.001)
        XCTAssertFalse(tracker.isSlowedDown)
    }

    func testExternalControllerClientForegroundReturnResetsLongBackoffAndReconnectsImmediately() {
        final class RecordingControllerTransport: ControllerBLETransport {
            var adapterState: BLEAdapterState = .poweredOn
            var onDiscoveredDevice: ((BLEDiscoveredDevice) -> Void)?
            var onConnected: ((UInt64, String, String) -> Void)?
            var onDisconnected: ((UInt64, String?) -> Void)?
            var onNotification: ((UInt64, Data) -> Void)?
            var onLog: ((String) -> Void)?

            private let lock = NSLock()
            private var _connectCount = 0
            private var _lastAttemptToken: UInt64 = 0

            var connectCount: Int { lock.withLock { _connectCount } }
            var lastAttemptToken: UInt64 { lock.withLock { _lastAttemptToken } }

            func startScan() {}
            func stopScan() {}
            func connect(deviceID: String?, nameHint: String, profile: ControllerBLEProfile, attemptToken: UInt64) {
                lock.withLock {
                    _connectCount += 1
                    _lastAttemptToken = attemptToken
                }
            }
            func disconnect() {}
            func writeWithoutResponse(_ data: Data) {}
            func write(_ data: Data, preferWithResponse: Bool) {}

            func simulateDisconnect(reason: String) {
                let token = lastAttemptToken
                onDisconnected?(token, reason)
            }
        }

        let transport = RecordingControllerTransport()
        var currentUptime: TimeInterval = 1000.0
        var logs: [String] = []

        let client = ExternalControllerBLEClient(
            transport: transport,
            timing: .standard,
            uptimeProvider: { currentUptime }
        )
        client.onLog = { logs.append($0) }

        let config = ExternalControllerConfig(
            enabled: true,
            kind: .fardriver,
            deviceNameHint: "FD-TEST"
        )
        client.connect(config: config)
        client.syncBarrier()
        XCTAssertEqual(transport.connectCount, 1)

        // First disconnect at t=1000 -> short stage (2.0s)
        transport.simulateDisconnect(reason: "链路断开")
        client.syncBarrier()
        XCTAssertTrue(logs.contains { $0.contains("2.0s") && $0.contains("[backoff=short]") })

        // Simulate long disconnect (> 600s elapsed) -> long stage (180.0s)
        currentUptime = 1700.0
        transport.simulateDisconnect(reason: "长期失联")
        client.syncBarrier()
        XCTAssertTrue(logs.contains { $0.contains("180.0s") && $0.contains("[backoff=long]") })
        let countBeforeForeground = transport.connectCount

        // Enter background then return to foreground -> must cancel 180s timer, reset backoff, and reconnect immediately
        client.setBackgroundStandbyMode(true)
        client.syncBarrier()
        client.setBackgroundStandbyMode(false)
        client.syncBarrier()
        XCTAssertEqual(transport.connectCount, countBeforeForeground + 1)

        // Next disconnect after foreground reset starts back at short stage (2.0s)
        logs.removeAll()
        currentUptime = 1705.0
        transport.simulateDisconnect(reason: "重连失败")
        client.syncBarrier()
        XCTAssertTrue(logs.contains { $0.contains("2.0s") && $0.contains("[backoff=short]") })

        client.disconnect()
        client.syncBarrier()
    }

    // MARK: - Round 6 Mandatory Regression Scenarios 13–14 (WIFI-01)

    /// Round 6 Scenario 13 (WIFI-01):
    /// Home ambiguous `192.168.1.x` subnet in background, vehicle BLE offline, not streaming, no HTTP clients:
    /// BOTH `powerSavingEnabled == true` AND `powerSavingEnabled == false` MUST suppress:
    /// - background active BLE connect scan (`allowBackgroundConnectScan == false`)
    /// - unified 2s Wi-Fi periodic polling (`shouldRunPeriodicWiFiPoll == false`)
    /// - idle UDP 5013 probing (`idle5013ProbeIntervalSec == nil`).
    func testRound6_Scenario13_HomeAmbiguousSubnetBackgroundQuietIsIndependentOfPowerSavingToggle() {
        for powerSaving in [true, false] {
            for suppressedFlag in [false, true] {
                let decision = BackgroundPowerPolicy.evaluateDashboardWiFiBackground(
                    BackgroundPowerPolicy.DashboardWiFiBackgroundInput(
                        appForeground: false,
                        powerSavingEnabled: powerSaving,
                        isStreaming: false,
                        hasHTTPStreamClients: false,
                        isVehicleBLEConnected: false,
                        hasEverConnectedBLE: true,
                        autoConnectAndCastEnabled: true,
                        hasDetectedDashboardWiFi: true,
                        isUnambiguousDashboardSubnet: false, // 192.168.1.x
                        isAmbiguousSubnetSuppressed: suppressedFlag,
                        hasActivePendingAutoCastWindow: false,
                        hasAutoCastDelayTarget: false,
                        stoppedByDashboardExit: true,
                        idle5013ConsecutiveMisses: 0
                    )
                )
                XCTAssertTrue(decision.isAmbiguousHomeQuiet, "powerSaving=\(powerSaving), suppressed=\(suppressedFlag)")
                XCTAssertFalse(decision.allowBackgroundConnectScan, "Background BLE scan MUST be false even when powerSaving=\(powerSaving)")
                XCTAssertFalse(decision.shouldRunPeriodicWiFiPoll, "Unified 2s Wi-Fi poll MUST be false even when powerSaving=\(powerSaving)")
                XCTAssertNil(decision.idle5013ProbeIntervalSec, "No 5013 probe on ambiguous 192.168.1.x when vehicle BLE is offline")
            }
        }

        // Foreground on 192.168.1.x after 12s suppression also stops 2s polling (no continuous router polling)
        let fgSuppressed = BackgroundPowerPolicy.evaluateDashboardWiFiBackground(
            BackgroundPowerPolicy.DashboardWiFiBackgroundInput(
                appForeground: true,
                powerSavingEnabled: false,
                isStreaming: false,
                hasHTTPStreamClients: false,
                isVehicleBLEConnected: false,
                hasEverConnectedBLE: true,
                autoConnectAndCastEnabled: true,
                hasDetectedDashboardWiFi: true,
                isUnambiguousDashboardSubnet: false,
                isAmbiguousSubnetSuppressed: true,
                hasActivePendingAutoCastWindow: false,
                hasAutoCastDelayTarget: false,
                stoppedByDashboardExit: false,
                idle5013ConsecutiveMisses: 0
            )
        )
        XCTAssertTrue(fgSuppressed.isAmbiguousHomeQuiet)
        XCTAssertFalse(fgSuppressed.shouldRunPeriodicWiFiPoll)
    }

    /// Round 6 Scenario 14 (WIFI-01):
    /// Dedicated dashboard subnets (`192.168.49.x` / `192.168.169.x`) and `192.168.1.x` with confirmed vehicle BLE online
    /// preserve normal auto-cast, reconnect, 3s -> 30s (after 3 misses) 5013 backoff, and streaming/HTTP background capabilities.
    func testRound6_Scenario14_DedicatedSubnetsAndConfirmedVehicleBLEPreserveAutoCastAnd5013Backoff() {
        // 1. Dedicated 192.168.49.x / 192.168.169.x in background with pending auto-cast window -> scan & 5013 allowed
        let dedicatedBg = BackgroundPowerPolicy.evaluateDashboardWiFiBackground(
            BackgroundPowerPolicy.DashboardWiFiBackgroundInput(
                appForeground: false,
                powerSavingEnabled: true,
                isStreaming: false,
                hasHTTPStreamClients: false,
                isVehicleBLEConnected: false,
                hasEverConnectedBLE: true,
                autoConnectAndCastEnabled: true,
                hasDetectedDashboardWiFi: true,
                isUnambiguousDashboardSubnet: true, // 192.168.49.x / 192.168.169.x
                isAmbiguousSubnetSuppressed: false,
                hasActivePendingAutoCastWindow: true,
                hasAutoCastDelayTarget: false,
                stoppedByDashboardExit: true,
                idle5013ConsecutiveMisses: 5
            )
        )
        XCTAssertFalse(dedicatedBg.isAmbiguousHomeQuiet)
        XCTAssertTrue(dedicatedBg.allowBackgroundConnectScan)
        XCTAssertEqual(dedicatedBg.idle5013ProbeIntervalSec, 3.0)

        // 2. 192.168.1.x WITH confirmed vehicle BLE online -> NOT quiet; 5013 runs at 3s then backs off to 30s after 3 misses
        let ambiguousBleOnlineBeforeBackoff = BackgroundPowerPolicy.evaluateDashboardWiFiBackground(
            BackgroundPowerPolicy.DashboardWiFiBackgroundInput(
                appForeground: false,
                powerSavingEnabled: false,
                isStreaming: false,
                hasHTTPStreamClients: false,
                isVehicleBLEConnected: true,
                hasEverConnectedBLE: true,
                autoConnectAndCastEnabled: true,
                hasDetectedDashboardWiFi: true,
                isUnambiguousDashboardSubnet: false,
                isAmbiguousSubnetSuppressed: false,
                hasActivePendingAutoCastWindow: false,
                hasAutoCastDelayTarget: false,
                stoppedByDashboardExit: true,
                idle5013ConsecutiveMisses: 2
            )
        )
        XCTAssertFalse(ambiguousBleOnlineBeforeBackoff.isAmbiguousHomeQuiet)
        XCTAssertTrue(ambiguousBleOnlineBeforeBackoff.allowBackgroundConnectScan)
        XCTAssertTrue(ambiguousBleOnlineBeforeBackoff.shouldRunPeriodicWiFiPoll)
        XCTAssertEqual(ambiguousBleOnlineBeforeBackoff.idle5013ProbeIntervalSec, 3.0)

        let ambiguousBleOnlineAfterBackoff = BackgroundPowerPolicy.evaluateDashboardWiFiBackground(
            BackgroundPowerPolicy.DashboardWiFiBackgroundInput(
                appForeground: false,
                powerSavingEnabled: false,
                isStreaming: false,
                hasHTTPStreamClients: false,
                isVehicleBLEConnected: true,
                hasEverConnectedBLE: true,
                autoConnectAndCastEnabled: true,
                hasDetectedDashboardWiFi: true,
                isUnambiguousDashboardSubnet: false,
                isAmbiguousSubnetSuppressed: false,
                hasActivePendingAutoCastWindow: false,
                hasAutoCastDelayTarget: false,
                stoppedByDashboardExit: true,
                idle5013ConsecutiveMisses: 3
            )
        )
        XCTAssertEqual(ambiguousBleOnlineAfterBackoff.idle5013ProbeIntervalSec, 30.0)

        // 3. Active streaming or active HTTP client in background preserves background capability even on 192.168.1.x
        let httpClientActive = BackgroundPowerPolicy.evaluateDashboardWiFiBackground(
            BackgroundPowerPolicy.DashboardWiFiBackgroundInput(
                appForeground: false,
                powerSavingEnabled: true,
                isStreaming: false,
                hasHTTPStreamClients: true,
                isVehicleBLEConnected: false,
                hasEverConnectedBLE: true,
                autoConnectAndCastEnabled: true,
                hasDetectedDashboardWiFi: true,
                isUnambiguousDashboardSubnet: false,
                isAmbiguousSubnetSuppressed: true,
                hasActivePendingAutoCastWindow: false,
                hasAutoCastDelayTarget: false,
                stoppedByDashboardExit: false,
                idle5013ConsecutiveMisses: 0
            )
        )
        XCTAssertFalse(httpClientActive.isAmbiguousHomeQuiet)
        XCTAssertTrue(httpClientActive.allowBackgroundConnectScan)
    }

    // MARK: - Round 7 Mandatory Regressions (WIFI-02)

    /// Round 7 Scenario 11 (WIFI-02):
    /// Home 192.168.1.x in background: vehicle BLE transitions online -> offline -> online
    /// under BOTH `powerSavingEnabled = false` and `powerSavingEnabled = true`.
    /// Verifies `DashboardWiFiBackgroundApplier` immediately pushes updated Transport scan permission,
    /// Wi-Fi poll timer state, and 5013 probe interval on every real transition without redundant churn.
    func testRound7_Scenario11_HomeSubnetBackgroundBleOnlineOfflineOnlinePushesScanTimerAnd5013Transitions() {
        for powerSaving in [false, true] {
            var applier = BackgroundPowerPolicy.DashboardWiFiBackgroundApplier()
            var transportScanPermissionHistory: [Bool] = []
            var timerEnabledHistory: [Bool] = []

            func step(bleConnected: Bool, stoppedByExit: Bool = true, misses: Int = 0) -> BackgroundPowerPolicy.DashboardWiFiBackgroundApplier.ApplyResult {
                let res = applier.apply(
                    input: BackgroundPowerPolicy.DashboardWiFiBackgroundInput(
                        appForeground: false,
                        powerSavingEnabled: powerSaving,
                        isStreaming: false,
                        hasHTTPStreamClients: false,
                        isVehicleBLEConnected: bleConnected,
                        hasEverConnectedBLE: true,
                        autoConnectAndCastEnabled: true,
                        hasDetectedDashboardWiFi: true,
                        isUnambiguousDashboardSubnet: false,
                        isAmbiguousSubnetSuppressed: false,
                        hasActivePendingAutoCastWindow: false,
                        hasAutoCastDelayTarget: false,
                        stoppedByDashboardExit: stoppedByExit,
                        idle5013ConsecutiveMisses: misses
                    ),
                    pauseXiaoha: true
                )
                if res.shouldUpdateTransportBackground {
                    transportScanPermissionHistory.append(res.decision.allowBackgroundConnectScan)
                }
                if res.shouldUpdateWiFiTimer {
                    timerEnabledHistory.append(res.decision.shouldRunPeriodicWiFiPoll)
                }
                return res
            }

            // 1. BLE online on home 192.168.1.x in background
            let r1 = step(bleConnected: true)
            XCTAssertTrue(r1.shouldUpdateTransportBackground)
            XCTAssertEqual(r1.decision.allowBackgroundConnectScan, !powerSaving)
            XCTAssertEqual(r1.decision.idle5013ProbeIntervalSec, 3.0)

            // Repeated identical telemetry tick -> NO redundant transport/timer push
            let r1Dup = step(bleConnected: true)
            XCTAssertFalse(r1Dup.shouldUpdateTransportBackground)
            XCTAssertFalse(r1Dup.shouldUpdateWiFiTimer)

            // 2. BLE disconnects -> MUST immediately push allowBackgroundConnectScan = false, timer = false, 5013 = nil
            let r2 = step(bleConnected: false)
            XCTAssertTrue(r2.decision.isAmbiguousHomeQuiet)
            XCTAssertFalse(r2.decision.allowBackgroundConnectScan, "BLE offline on home subnet must revoke bg scan (powerSaving=\(powerSaving))")
            XCTAssertFalse(r2.decision.shouldRunPeriodicWiFiPoll)
            XCTAssertNil(r2.decision.idle5013ProbeIntervalSec)
            if !powerSaving {
                XCTAssertTrue(r2.shouldUpdateTransportBackground, "Must push false to Transport when transitioning from true -> false")
                XCTAssertTrue(r2.shouldUpdateWiFiTimer)
            }

            // 3. BLE reconnects -> restores legal background capability & 5013 probe
            let r3 = step(bleConnected: true)
            XCTAssertFalse(r3.decision.isAmbiguousHomeQuiet)
            XCTAssertEqual(r3.decision.allowBackgroundConnectScan, !powerSaving)
            XCTAssertEqual(r3.decision.idle5013ProbeIntervalSec, 3.0)
            if !powerSaving {
                XCTAssertEqual(transportScanPermissionHistory, [true, false, true])
                XCTAssertEqual(timerEnabledHistory, [true, false, true])
            }
        }
    }

    /// Round 7 Scenario 12 (WIFI-02):
    /// Dedicated subnet (192.168.49.x) -> Home ambiguous subnet (192.168.1.x) -> Dedicated subnet (192.168.169.x),
    /// overlaid with streaming start/stop and HTTP client connect/disconnect.
    /// Verifies timely policy pushes and zero regression for dedicated-subnet auto-cast.
    func testRound7_Scenario12_DedicatedToHomeToDedicatedSubnetWithStreamingAndHttpClientTransitions() {
        var applier = BackgroundPowerPolicy.DashboardWiFiBackgroundApplier()

        // 1. Dedicated 192.168.49.x in background with pending auto-cast window -> scan allowed, 5013 = 3s
        let rDedicated1 = applier.apply(
            input: BackgroundPowerPolicy.DashboardWiFiBackgroundInput(
                appForeground: false,
                powerSavingEnabled: false,
                isStreaming: false,
                hasHTTPStreamClients: false,
                isVehicleBLEConnected: false,
                hasEverConnectedBLE: true,
                autoConnectAndCastEnabled: true,
                hasDetectedDashboardWiFi: true,
                isUnambiguousDashboardSubnet: true,
                isAmbiguousSubnetSuppressed: false,
                hasActivePendingAutoCastWindow: true,
                hasAutoCastDelayTarget: false,
                stoppedByDashboardExit: true,
                idle5013ConsecutiveMisses: 0
            ),
            pauseXiaoha: true
        )
        XCTAssertTrue(rDedicated1.shouldUpdateTransportBackground)
        XCTAssertTrue(rDedicated1.decision.allowBackgroundConnectScan)
        XCTAssertTrue(rDedicated1.decision.shouldRunPeriodicWiFiPoll)
        XCTAssertEqual(rDedicated1.decision.idle5013ProbeIntervalSec, 3.0)

        // 2. Switch to home 192.168.1.x (BLE offline, no streaming, no HTTP) -> MUST push false immediately
        let rHomeQuiet = applier.apply(
            input: BackgroundPowerPolicy.DashboardWiFiBackgroundInput(
                appForeground: false,
                powerSavingEnabled: false,
                isStreaming: false,
                hasHTTPStreamClients: false,
                isVehicleBLEConnected: false,
                hasEverConnectedBLE: true,
                autoConnectAndCastEnabled: true,
                hasDetectedDashboardWiFi: true,
                isUnambiguousDashboardSubnet: false,
                isAmbiguousSubnetSuppressed: true,
                hasActivePendingAutoCastWindow: false,
                hasAutoCastDelayTarget: false,
                stoppedByDashboardExit: true,
                idle5013ConsecutiveMisses: 0
            ),
            pauseXiaoha: true
        )
        XCTAssertTrue(rHomeQuiet.shouldUpdateTransportBackground)
        XCTAssertTrue(rHomeQuiet.shouldUpdateWiFiTimer)
        XCTAssertFalse(rHomeQuiet.decision.allowBackgroundConnectScan)
        XCTAssertFalse(rHomeQuiet.decision.shouldRunPeriodicWiFiPoll)
        XCTAssertNil(rHomeQuiet.decision.idle5013ProbeIntervalSec)

        // 3. LAN HTTP viewer connects while on home subnet -> background capability legally re-enabled
        let rHomeHttpOn = applier.apply(
            input: BackgroundPowerPolicy.DashboardWiFiBackgroundInput(
                appForeground: false,
                powerSavingEnabled: true,
                isStreaming: false,
                hasHTTPStreamClients: true,
                isVehicleBLEConnected: false,
                hasEverConnectedBLE: true,
                autoConnectAndCastEnabled: true,
                hasDetectedDashboardWiFi: true,
                isUnambiguousDashboardSubnet: false,
                isAmbiguousSubnetSuppressed: true,
                hasActivePendingAutoCastWindow: false,
                hasAutoCastDelayTarget: false,
                stoppedByDashboardExit: false,
                idle5013ConsecutiveMisses: 0
            ),
            pauseXiaoha: false
        )
        XCTAssertTrue(rHomeHttpOn.shouldUpdateTransportBackground)
        XCTAssertTrue(rHomeHttpOn.decision.allowBackgroundConnectScan)

        // 4. HTTP viewer disconnects -> immediately reverts to quiet home state
        let rHomeHttpOff = applier.apply(
            input: BackgroundPowerPolicy.DashboardWiFiBackgroundInput(
                appForeground: false,
                powerSavingEnabled: true,
                isStreaming: false,
                hasHTTPStreamClients: false,
                isVehicleBLEConnected: false,
                hasEverConnectedBLE: true,
                autoConnectAndCastEnabled: true,
                hasDetectedDashboardWiFi: true,
                isUnambiguousDashboardSubnet: false,
                isAmbiguousSubnetSuppressed: true,
                hasActivePendingAutoCastWindow: false,
                hasAutoCastDelayTarget: false,
                stoppedByDashboardExit: false,
                idle5013ConsecutiveMisses: 0
            ),
            pauseXiaoha: true
        )
        XCTAssertTrue(rHomeHttpOff.shouldUpdateTransportBackground)
        XCTAssertFalse(rHomeHttpOff.decision.allowBackgroundConnectScan)

        // 5. Switch back to dedicated 192.168.169.x with active streaming -> streaming & scan preserved
        let rDedicatedStreaming = applier.apply(
            input: BackgroundPowerPolicy.DashboardWiFiBackgroundInput(
                appForeground: false,
                powerSavingEnabled: true,
                isStreaming: true,
                hasHTTPStreamClients: false,
                isVehicleBLEConnected: true,
                hasEverConnectedBLE: true,
                autoConnectAndCastEnabled: true,
                hasDetectedDashboardWiFi: true,
                isUnambiguousDashboardSubnet: true,
                isAmbiguousSubnetSuppressed: false,
                hasActivePendingAutoCastWindow: false,
                hasAutoCastDelayTarget: false,
                stoppedByDashboardExit: false,
                idle5013ConsecutiveMisses: 0
            ),
            pauseXiaoha: false
        )
        XCTAssertTrue(rDedicatedStreaming.shouldUpdateTransportBackground)
        XCTAssertTrue(rDedicatedStreaming.decision.allowBackgroundConnectScan)
        XCTAssertFalse(rDedicatedStreaming.bleStandby)
    }
}
