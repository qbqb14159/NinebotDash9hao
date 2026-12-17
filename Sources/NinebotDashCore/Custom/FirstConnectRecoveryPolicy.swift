// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

/// Pure policy constants and state machine closing first-connect no-heartbeat recovery gaps:
/// 1. BLE main channel (Ninebot NUS) GATT setup watchdog timeout after physical connect.
/// 2. Wi-Fi UDP 5013 first-connect no-heartbeat proactive socket recovery with stepped cooldown.
public enum FirstConnectRecoveryPolicy {
    /// Maximum time (seconds) allowed after BLE physical connect (`didConnect` / `STATE_CONNECTED`)
    /// to finish NUS service discovery, characteristic discovery, and notify subscription.
    public static let ninebotGattSetupTimeoutSec: Double = 8.0

    /// Initial wait time (seconds) after streaming starts with zero UDP 5013 heartbeat replies
    /// before triggering the first proactive UDP socket recovery.
    public static let wifiFirstHeartbeatInitialWaitSec: Double = 8.0

    /// Stepped cooldown ladder (seconds) between consecutive first-connect no-heartbeat recoveries:
    /// 1st retry after +2s, 2nd after +6s, 3rd after +15s, 4th and beyond stay at 30s low-frequency probing.
    public static let wifiFirstConnectCooldownLadderSec: [Double] = [2.0, 6.0, 15.0, 30.0]

    /// Returns the cooldown (seconds) required before the next first-connect recovery attempt,
    /// given how many first-connect recovery attempts have already been executed (`attemptCount >= 1`).
    /// For `attemptCount <= 0`, returns `0.0` (gated instead by `wifiFirstHeartbeatInitialWaitSec`).
    public static func cooldownSec(afterAttemptCount attemptCount: Int) -> Double {
        guard attemptCount > 0 else { return 0.0 }
        let idx = min(attemptCount - 1, wifiFirstConnectCooldownLadderSec.count - 1)
        return wifiFirstConnectCooldownLadderSec[idx]
    }
}

/// Stateful tracker for Wi-Fi UDP 5013 first-connect no-heartbeat recovery.
/// Resets immediately upon receiving the first valid 5013 heartbeat reply or restarting/stopping the session.
public struct FirstConnectWiFiRecoveryState: Equatable, Sendable {
    public private(set) var attemptCount: Int = 0
    public private(set) var lastRecoveryAt: Double?

    public init(attemptCount: Int = 0, lastRecoveryAt: Double? = nil) {
        self.attemptCount = max(0, attemptCount)
        self.lastRecoveryAt = lastRecoveryAt
    }

    /// Evaluates whether a first-connect no-heartbeat socket recovery should trigger at `now`.
    /// Never interferes with post-heartbeat disconnect recovery (`hasReceivedHeartbeat == true`),
    /// port-conflict recovery (`hasPortConflict == true`), model mismatch, or Wi-Fi link-loss states.
    public func shouldTriggerRecovery(
        startedAt: Double,
        now: Double,
        hasReceivedHeartbeat: Bool,
        hasPortConflict: Bool,
        unsupportedDashboardDetected: Bool = false,
        awaitingWiFiLink: Bool = false
    ) -> Bool {
        guard !hasReceivedHeartbeat,
              !hasPortConflict,
              !unsupportedDashboardDetected,
              !awaitingWiFiLink else {
            return false
        }
        guard (now - startedAt) >= FirstConnectRecoveryPolicy.wifiFirstHeartbeatInitialWaitSec else {
            return false
        }
        guard attemptCount > 0, let lastAt = lastRecoveryAt else {
            return true
        }
        let requiredCooldown = FirstConnectRecoveryPolicy.cooldownSec(afterAttemptCount: attemptCount)
        return (now - lastAt) >= requiredCooldown
    }

    /// Records that a first-connect no-heartbeat socket recovery was executed at `now`.
    public mutating func recordRecoveryTriggered(at now: Double) {
        attemptCount += 1
        lastRecoveryAt = now
    }

    /// Clears first-connect recovery progress (call on first valid 5013 heartbeat reply, start, stop, or link reset).
    public mutating func reset() {
        attemptCount = 0
        lastRecoveryAt = nil
    }
}
