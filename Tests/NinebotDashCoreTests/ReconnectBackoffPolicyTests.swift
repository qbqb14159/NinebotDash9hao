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
}
