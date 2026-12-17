import Foundation

/// Shared constants and pure state machines for long-disconnect reconnect backoff
/// and BLE scan/reprobe power control across iOS and Core (mirrored on Android).
public enum ReconnectBackoffPolicy {
    /// Short-disconnect window (0 ..< 60s): fast recovery ladder.
    public static let shortWindowSec: TimeInterval = 60.0
    /// Medium-disconnect window (60 ..< 600s): moderate backoff ladder.
    public static let mediumWindowSec: TimeInterval = 600.0

    /// Short-stage reconnect delays (seconds).
    public static let shortDelaysSec: [TimeInterval] = [2.0, 4.0, 8.0, 15.0]
    /// Medium-stage reconnect delays (seconds).
    public static let mediumDelaysSec: [TimeInterval] = [30.0, 60.0]
    /// Long-stage (>= 600s) reconnect delay in foreground (seconds).
    public static let longForegroundDelaySec: TimeInterval = 180.0
    /// Long-stage (>= 600s) reconnect delay in background (seconds).
    public static let longBackgroundDelaySec: TimeInterval = 300.0

    /// Bounded window for `fallbackScanWhileConnecting` before stopping scan (seconds).
    public static let fallbackScanWindowSec: TimeInterval = 12.0

    /// Fast polling interval for `connectedReprobeTimer` (seconds).
    public static let connectedReprobeFastIntervalSec: TimeInterval = 3.0
    /// Slow polling interval for `connectedReprobeTimer` after sustained miss (seconds).
    public static let connectedReprobeSlowIntervalSec: TimeInterval = 15.0
    /// Elapsed time without a matching peripheral before slowing `connectedReprobeTimer` (seconds).
    public static let connectedReprobeSlowdownAfterSec: TimeInterval = 60.0

    /// Cross-platform constant (used by Android Batch 2B): release WakeLock/WifiLock
    /// after continuous lack of 5013 heartbeat (seconds).
    public static let wakeLockReleaseNoHeartbeatSec: TimeInterval = 60.0

    /// Computes the `connectedReprobe` interval for a given elapsed time without a match.
    public static func connectedReprobeInterval(elapsedWithoutMatchSec: TimeInterval) -> TimeInterval {
        if elapsedWithoutMatchSec >= connectedReprobeSlowdownAfterSec {
            return connectedReprobeSlowIntervalSec
        }
        return connectedReprobeFastIntervalSec
    }
}

public enum ReconnectBackoffStage: String, Sendable, Equatable {
    case short
    case medium
    case long
}

public struct ReconnectBackoffDecision: Sendable, Equatable {
    public let stage: ReconnectBackoffStage
    public let delaySec: TimeInterval
    public let attemptInStage: Int
    public let totalAttempt: Int
    public let elapsedSinceDisconnectSec: TimeInterval

    public init(
        stage: ReconnectBackoffStage,
        delaySec: TimeInterval,
        attemptInStage: Int,
        totalAttempt: Int,
        elapsedSinceDisconnectSec: TimeInterval
    ) {
        self.stage = stage
        self.delaySec = delaySec
        self.attemptInStage = attemptInStage
        self.totalAttempt = totalAttempt
        self.elapsedSinceDisconnectSec = elapsedSinceDisconnectSec
    }
}

public struct ReconnectBackoffSnapshot: Sendable, Equatable {
    public let disconnectStartedAt: TimeInterval?
    public let currentStage: ReconnectBackoffStage
    public let totalAttempts: Int
    public let stageAttempts: Int

    public init(
        disconnectStartedAt: TimeInterval?,
        currentStage: ReconnectBackoffStage,
        totalAttempts: Int,
        stageAttempts: Int
    ) {
        self.disconnectStartedAt = disconnectStartedAt
        self.currentStage = currentStage
        self.totalAttempts = totalAttempts
        self.stageAttempts = stageAttempts
    }
}

/// Pure, time-injected 3-stage reconnect backoff tracker.
///
/// - 0 ..< 60s: 2s -> 4s -> 8s -> 15s (clamped at 15s within short stage)
/// - 60 ..< 600s: 30s -> 60s (clamped at 60s within medium stage)
/// - >= 600s: 180s (foreground) / 300s (background)
public struct ReconnectBackoffTracker: Sendable, Equatable {
    private var disconnectStartedAt: TimeInterval?
    private var totalAttempts: Int = 0
    private var shortAttempts: Int = 0
    private var mediumAttempts: Int = 0
    private var longAttempts: Int = 0
    private var currentStage: ReconnectBackoffStage = .short

    public init() {}

    public mutating func nextDelay(now: TimeInterval, isBackground: Bool) -> ReconnectBackoffDecision {
        if disconnectStartedAt == nil {
            disconnectStartedAt = now
        }
        let elapsed = max(0, now - (disconnectStartedAt ?? now))
        totalAttempts += 1

        if elapsed < ReconnectBackoffPolicy.shortWindowSec {
            let index = min(shortAttempts, ReconnectBackoffPolicy.shortDelaysSec.count - 1)
            let delay = ReconnectBackoffPolicy.shortDelaysSec[index]
            shortAttempts += 1
            currentStage = .short
            return ReconnectBackoffDecision(
                stage: .short,
                delaySec: delay,
                attemptInStage: shortAttempts,
                totalAttempt: totalAttempts,
                elapsedSinceDisconnectSec: elapsed
            )
        }

        if elapsed < ReconnectBackoffPolicy.mediumWindowSec {
            let index = min(mediumAttempts, ReconnectBackoffPolicy.mediumDelaysSec.count - 1)
            let delay = ReconnectBackoffPolicy.mediumDelaysSec[index]
            mediumAttempts += 1
            currentStage = .medium
            return ReconnectBackoffDecision(
                stage: .medium,
                delaySec: delay,
                attemptInStage: mediumAttempts,
                totalAttempt: totalAttempts,
                elapsedSinceDisconnectSec: elapsed
            )
        }

        let delay = isBackground
            ? ReconnectBackoffPolicy.longBackgroundDelaySec
            : ReconnectBackoffPolicy.longForegroundDelaySec
        longAttempts += 1
        currentStage = .long
        return ReconnectBackoffDecision(
            stage: .long,
            delaySec: delay,
            attemptInStage: longAttempts,
            totalAttempt: totalAttempts,
            elapsedSinceDisconnectSec: elapsed
        )
    }

    public mutating func reset() {
        disconnectStartedAt = nil
        totalAttempts = 0
        shortAttempts = 0
        mediumAttempts = 0
        longAttempts = 0
        currentStage = .short
    }

    public var snapshot: ReconnectBackoffSnapshot {
        let stageCount: Int
        switch currentStage {
        case .short:
            stageCount = shortAttempts
        case .medium:
            stageCount = mediumAttempts
        case .long:
            stageCount = longAttempts
        }
        return ReconnectBackoffSnapshot(
            disconnectStartedAt: disconnectStartedAt,
            currentStage: currentStage,
            totalAttempts: totalAttempts,
            stageAttempts: stageCount
        )
    }
}

/// Pure, time-injected tracker for `connectedReprobeTimer` slowdown (3s -> 15s after 60s without a match).
public struct ConnectedReprobeTracker: Sendable, Equatable {
    public private(set) var startedAt: TimeInterval?
    public private(set) var isSlowedDown: Bool = false

    public init() {}

    public mutating func start(now: TimeInterval) {
        startedAt = now
        isSlowedDown = false
    }

    public mutating func reset() {
        startedAt = nil
        isSlowedDown = false
    }

    public mutating func nextInterval(now: TimeInterval) -> TimeInterval {
        if startedAt == nil {
            startedAt = now
        }
        let elapsed = max(0, now - (startedAt ?? now))
        let interval = ReconnectBackoffPolicy.connectedReprobeInterval(elapsedWithoutMatchSec: elapsed)
        isSlowedDown = interval >= ReconnectBackoffPolicy.connectedReprobeSlowIntervalSec
        return interval
    }
}
