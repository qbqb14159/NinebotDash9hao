// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

import XCTest
@testable import NinebotDashCore

final class FirstConnectRecoveryTests: XCTestCase {

    // MARK: - FirstConnectRecoveryPolicy Constants & Ladder

    func testPolicyConstantsAndCooldownLadder() {
        XCTAssertEqual(FirstConnectRecoveryPolicy.ninebotGattSetupTimeoutSec, 8.0)
        XCTAssertEqual(FirstConnectRecoveryPolicy.wifiFirstHeartbeatInitialWaitSec, 8.0)
        XCTAssertEqual(FirstConnectRecoveryPolicy.wifiFirstConnectCooldownLadderSec, [2.0, 6.0, 15.0, 30.0])

        XCTAssertEqual(FirstConnectRecoveryPolicy.cooldownSec(afterAttemptCount: 0), 0.0)
        XCTAssertEqual(FirstConnectRecoveryPolicy.cooldownSec(afterAttemptCount: -1), 0.0)
        XCTAssertEqual(FirstConnectRecoveryPolicy.cooldownSec(afterAttemptCount: 1), 2.0)
        XCTAssertEqual(FirstConnectRecoveryPolicy.cooldownSec(afterAttemptCount: 2), 6.0)
        XCTAssertEqual(FirstConnectRecoveryPolicy.cooldownSec(afterAttemptCount: 3), 15.0)
        XCTAssertEqual(FirstConnectRecoveryPolicy.cooldownSec(afterAttemptCount: 4), 30.0)
        XCTAssertEqual(FirstConnectRecoveryPolicy.cooldownSec(afterAttemptCount: 10), 30.0)
    }

    // MARK: - FirstConnectWiFiRecoveryState Pure State Machine

    func testWiFiFirstConnectInitialWaitBoundary() {
        let state = FirstConnectWiFiRecoveryState()
        XCTAssertFalse(
            state.shouldTriggerRecovery(
                startedAt: 100.0,
                now: 107.99,
                hasReceivedHeartbeat: false,
                hasPortConflict: false
            )
        )
        XCTAssertTrue(
            state.shouldTriggerRecovery(
                startedAt: 100.0,
                now: 108.0,
                hasReceivedHeartbeat: false,
                hasPortConflict: false
            )
        )
    }

    func testWiFiFirstConnectSteppedCooldownAndResetOnHeartbeat() {
        var state = FirstConnectWiFiRecoveryState()
        let start = 100.0

        // Attempt #1 at t = 108.0 (+8s)
        XCTAssertTrue(state.shouldTriggerRecovery(startedAt: start, now: 108.0, hasReceivedHeartbeat: false, hasPortConflict: false))
        state.recordRecoveryTriggered(at: 108.0)
        XCTAssertEqual(state.attemptCount, 1)
        XCTAssertEqual(state.lastRecoveryAt, 108.0)

        // Cooldown #1 = 2s -> blocked at 109.9, allowed at 110.0
        XCTAssertFalse(state.shouldTriggerRecovery(startedAt: start, now: 109.9, hasReceivedHeartbeat: false, hasPortConflict: false))
        XCTAssertTrue(state.shouldTriggerRecovery(startedAt: start, now: 110.0, hasReceivedHeartbeat: false, hasPortConflict: false))
        state.recordRecoveryTriggered(at: 110.0)
        XCTAssertEqual(state.attemptCount, 2)

        // Cooldown #2 = 6s -> blocked at 115.9, allowed at 116.0
        XCTAssertFalse(state.shouldTriggerRecovery(startedAt: start, now: 115.9, hasReceivedHeartbeat: false, hasPortConflict: false))
        XCTAssertTrue(state.shouldTriggerRecovery(startedAt: start, now: 116.0, hasReceivedHeartbeat: false, hasPortConflict: false))
        state.recordRecoveryTriggered(at: 116.0)
        XCTAssertEqual(state.attemptCount, 3)

        // Cooldown #3 = 15s -> blocked at 130.9, allowed at 131.0
        XCTAssertFalse(state.shouldTriggerRecovery(startedAt: start, now: 130.9, hasReceivedHeartbeat: false, hasPortConflict: false))
        XCTAssertTrue(state.shouldTriggerRecovery(startedAt: start, now: 131.0, hasReceivedHeartbeat: false, hasPortConflict: false))
        state.recordRecoveryTriggered(at: 131.0)
        XCTAssertEqual(state.attemptCount, 4)

        // Cooldown #4+ = 30s sustained low-frequency probing
        XCTAssertFalse(state.shouldTriggerRecovery(startedAt: start, now: 160.9, hasReceivedHeartbeat: false, hasPortConflict: false))
        XCTAssertTrue(state.shouldTriggerRecovery(startedAt: start, now: 161.0, hasReceivedHeartbeat: false, hasPortConflict: false))
        state.recordRecoveryTriggered(at: 161.0)
        XCTAssertEqual(state.attemptCount, 5)
        XCTAssertFalse(state.shouldTriggerRecovery(startedAt: start, now: 190.9, hasReceivedHeartbeat: false, hasPortConflict: false))
        XCTAssertTrue(state.shouldTriggerRecovery(startedAt: start, now: 191.0, hasReceivedHeartbeat: false, hasPortConflict: false))

        // Receiving first valid heartbeat reply resets state completely
        state.reset()
        XCTAssertEqual(state.attemptCount, 0)
        XCTAssertNil(state.lastRecoveryAt)
    }

    func testWiFiFirstConnectDoesNotInterfereWithOtherStates() {
        let state = FirstConnectWiFiRecoveryState()
        XCTAssertFalse(
            state.shouldTriggerRecovery(
                startedAt: 0.0,
                now: 20.0,
                hasReceivedHeartbeat: true,
                hasPortConflict: false
            )
        )
        XCTAssertFalse(
            state.shouldTriggerRecovery(
                startedAt: 0.0,
                now: 20.0,
                hasReceivedHeartbeat: false,
                hasPortConflict: true
            )
        )
        XCTAssertFalse(
            state.shouldTriggerRecovery(
                startedAt: 0.0,
                now: 20.0,
                hasReceivedHeartbeat: false,
                hasPortConflict: false,
                unsupportedDashboardDetected: true
            )
        )
        XCTAssertFalse(
            state.shouldTriggerRecovery(
                startedAt: 0.0,
                now: 20.0,
                hasReceivedHeartbeat: false,
                hasPortConflict: false,
                awaitingWiFiLink: true
            )
        )
    }

    // MARK: - NinebotStreamer.evaluateProactiveNoReplyAction Integration Tests

    func testStreamerProactiveActionFirstConnectTimelineAndReset() {
        let startedAt = 100.0
        var firstConnect = FirstConnectWiFiRecoveryState()
        var lastRecoveryTime = startedAt - 5.5
        var consecutiveNoReply = 0

        // t = 107.9 -> not yet 8s
        XCTAssertEqual(
            NinebotStreamer.evaluateProactiveNoReplyAction(
                startedAt: startedAt,
                lastHeartbeatReply: nil,
                lastSocketRecoveryTime: lastRecoveryTime,
                now: 107.9,
                hasPortConflict: false,
                consecutiveNoReplyRecoveries: consecutiveNoReply,
                firstConnectState: firstConnect
            ),
            .none
        )

        // Expected recovery timestamps: 108 (+8), 110 (+2), 116 (+6), 131 (+15), 161 (+30), 191 (+30)
        let expectedTimes: [(Double, Int)] = [
            (108.0, 1),
            (110.0, 2),
            (116.0, 3),
            (131.0, 4),
            (161.0, 5),
            (191.0, 6),
        ]

        for (ts, expectedAttempt) in expectedTimes {
            // Just before threshold (for attempts >= 2) must remain .none
            if expectedAttempt > 1 {
                XCTAssertEqual(
                    NinebotStreamer.evaluateProactiveNoReplyAction(
                        startedAt: startedAt,
                        lastHeartbeatReply: nil,
                        lastSocketRecoveryTime: lastRecoveryTime,
                        now: ts - 0.1,
                        hasPortConflict: false,
                        consecutiveNoReplyRecoveries: consecutiveNoReply,
                        firstConnectState: firstConnect
                    ),
                    .none,
                    "Expected no recovery at t=\(ts - 0.1)"
                )
            }

            let action = NinebotStreamer.evaluateProactiveNoReplyAction(
                startedAt: startedAt,
                lastHeartbeatReply: nil,
                lastSocketRecoveryTime: lastRecoveryTime,
                now: ts,
                hasPortConflict: false,
                consecutiveNoReplyRecoveries: consecutiveNoReply,
                firstConnectState: firstConnect
            )
            XCTAssertEqual(action, .firstConnectNoHeartbeat(attemptNumber: expectedAttempt))

            // Verify alignment with NinebotStreamer.recoveryCooldownSec gate inside attemptSocketRecoveryOnQueue
            let inStartupHandshake = (ts - startedAt) < 15.0
            let streamerGateCooldown = NinebotStreamer.recoveryCooldownSec(
                inStartupHandshake: inStartupHandshake,
                consecutiveNoReplyRecoveries: consecutiveNoReply
            )
            XCTAssertGreaterThanOrEqual(
                ts - lastRecoveryTime,
                streamerGateCooldown,
                "Streamer cooldown gate must allow first-connect attempt #\(expectedAttempt) at t=\(ts)"
            )

            lastRecoveryTime = ts
            consecutiveNoReply += 1
            firstConnect.recordRecoveryTriggered(at: ts)
        }

        // First heartbeat arrives at t = 195 -> resets firstConnect & switches to post-heartbeat path
        firstConnect.reset()
        consecutiveNoReply = 0
        let firstReplyAt = 195.0

        // 7s after reply -> no action
        XCTAssertEqual(
            NinebotStreamer.evaluateProactiveNoReplyAction(
                startedAt: startedAt,
                lastHeartbeatReply: firstReplyAt,
                lastSocketRecoveryTime: lastRecoveryTime,
                now: 202.0,
                hasPortConflict: false,
                consecutiveNoReplyRecoveries: consecutiveNoReply,
                firstConnectState: firstConnect
            ),
            .none
        )

        // 8s after reply -> standard heartbeatLost branch (unchanged behavior)
        XCTAssertEqual(
            NinebotStreamer.evaluateProactiveNoReplyAction(
                startedAt: startedAt,
                lastHeartbeatReply: firstReplyAt,
                lastSocketRecoveryTime: lastRecoveryTime,
                now: 203.0,
                hasPortConflict: false,
                consecutiveNoReplyRecoveries: consecutiveNoReply,
                firstConnectState: firstConnect
            ),
            .heartbeatLost(elapsedSec: 8)
        )
    }

    func testStreamerProactiveActionPreservesPortConflictBranch() {
        let startedAt = 50.0
        let firstConnect = FirstConnectWiFiRecoveryState()

        XCTAssertEqual(
            NinebotStreamer.evaluateProactiveNoReplyAction(
                startedAt: startedAt,
                lastHeartbeatReply: nil,
                lastSocketRecoveryTime: startedAt - 5.5,
                now: 58.0,
                hasPortConflict: true,
                consecutiveNoReplyRecoveries: 0,
                firstConnectState: firstConnect
            ),
            .portConflictNoReply
        )

        // Cooldown gate still respected for portConflictNoReply
        XCTAssertEqual(
            NinebotStreamer.evaluateProactiveNoReplyAction(
                startedAt: startedAt,
                lastHeartbeatReply: nil,
                lastSocketRecoveryTime: 58.0,
                now: 59.5,
                hasPortConflict: true,
                consecutiveNoReplyRecoveries: 1,
                firstConnectState: firstConnect
            ),
            .none
        )
    }
}
