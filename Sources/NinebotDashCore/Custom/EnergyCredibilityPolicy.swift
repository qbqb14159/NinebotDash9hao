import Foundation

/// Cross-platform constants and pure algorithms for Yanyang BMS tiered polling,
/// trapezoidal energy integration, power sample freshness gating, and coulomb-counter cross-checking.
public enum EnergyCredibilityPolicy {
    /// High-frequency `pack` frame interval while moving (seconds, ~1.67 Hz, safe for 9600-bps single-in-flight UART).
    public static let yanyangFastPackIntervalSec: TimeInterval = 0.6
    /// Idle `pack` frame interval while stationary (seconds).
    public static let yanyangIdlePackIntervalSec: TimeInterval = 1.5
    /// Degraded fallback `pack` frame interval after consecutive timeouts (seconds).
    public static let yanyangFallbackPackIntervalSec: TimeInterval = 2.0
    /// Consecutive timeouts required to trigger degraded fallback interval.
    public static let yanyangConsecutiveTimeoutFallbackThreshold: Int = 3
    /// Consecutive successful frames required to recover from degraded fallback interval.
    public static let yanyangRecoverySuccessThreshold: Int = 2
    /// Medium-frequency `socTempCap` frame interval (seconds).
    public static let yanyangSocTempCapIntervalSec: TimeInterval = 4.0
    /// Low-frequency metadata (`cells`, `statusFault`, `balancing`) frame interval (seconds).
    public static let yanyangSlowMetaIntervalSec: TimeInterval = 10.0

    /// Maximum acceptable age of a power sample before it is treated as stale and excluded from integration (seconds).
    public static let maxPowerSampleAgeSec: TimeInterval = 2.5
    /// Maximum single-step integration `dt` clamp (seconds).
    public static let maxIntegrationDtSec: TimeInterval = 3.0

    /// Computes trapezoidal energy integration over `dtSec` (clamped to `maxIntegrationDtSec`),
    /// splitting zero-crossing segments into exact discharge and regen triangle areas.
    public static func trapezoidalEnergyWh(
        prevPowerW: Double,
        currentPowerW: Double,
        dtSec: TimeInterval
    ) -> (dischargeWh: Double, regenWh: Double) {
        guard prevPowerW.isFinite,
              currentPowerW.isFinite,
              dtSec.isFinite,
              dtSec > 0.0 else {
            return (0.0, 0.0)
        }

        let dt = min(dtSec, maxIntegrationDtSec)

        if prevPowerW >= 0.0 && currentPowerW >= 0.0 {
            let discharge = 0.5 * (prevPowerW + currentPowerW) * dt / 3600.0
            return (discharge, 0.0)
        }

        if prevPowerW <= 0.0 && currentPowerW <= 0.0 {
            let regen = 0.5 * (abs(prevPowerW) + abs(currentPowerW)) * dt / 3600.0
            return (0.0, regen)
        }

        // Linear zero-crossing interpolation: split into two exact triangles.
        let p0Abs = abs(prevPowerW)
        let p1Abs = abs(currentPowerW)
        let totalSpan = p0Abs + p1Abs
        guard totalSpan > 0.0 else { return (0.0, 0.0) }

        let frac = p0Abs / totalSpan
        let dt1 = dt * frac
        let dt2 = dt * (1.0 - frac)

        if prevPowerW > 0.0 {
            let discharge = 0.5 * prevPowerW * dt1 / 3600.0
            let regen = 0.5 * p1Abs * dt2 / 3600.0
            return (discharge, regen)
        } else {
            let regen = 0.5 * p0Abs * dt1 / 3600.0
            let discharge = 0.5 * currentPowerW * dt2 / 3600.0
            return (discharge, regen)
        }
    }

    /// Read-only coulomb-counter cross-check comparing BMS remaining Ah delta * average pack voltage
    /// against integrated net Wh. Never mutates primary integrated energy.
    public static func coulombCounterCrossCheck(
        startRemainingAh: Double?,
        endRemainingAh: Double?,
        avgVoltageV: Double?,
        integratedNetWh: Double
    ) -> CoulombCrossCheckResult? {
        guard let startAh = startRemainingAh,
              let endAh = endRemainingAh,
              let avgV = avgVoltageV,
              startAh.isFinite,
              endAh.isFinite,
              avgV.isFinite,
              integratedNetWh.isFinite,
              startAh >= 0.0,
              endAh >= 0.0,
              avgV > 10.0 else {
            return nil
        }

        let deltaAh = startAh - endAh
        let estimatedWh = deltaAh * avgV
        let deviationPercent: Double?
        if abs(estimatedWh) > 1e-6 {
            deviationPercent = ((integratedNetWh - estimatedWh) / abs(estimatedWh)) * 100.0
        } else {
            deviationPercent = nil
        }
        return CoulombCrossCheckResult(
            consumedAhDelta: deltaAh,
            estimatedWh: estimatedWh,
            deviationPercent: deviationPercent
        )
    }
}

public struct CoulombCrossCheckResult: Sendable, Equatable {
    public let consumedAhDelta: Double
    public let estimatedWh: Double
    public let deviationPercent: Double?

    public init(
        consumedAhDelta: Double,
        estimatedWh: Double,
        deviationPercent: Double?
    ) {
        self.consumedAhDelta = consumedAhDelta
        self.estimatedWh = estimatedWh
        self.deviationPercent = deviationPercent
    }
}

public enum YanyangPollGroup: String, Sendable, Equatable, CaseIterable {
    case pack
    case socTempCap
    case cells
    case statusFault
    case balancing
}

public struct YanyangPollPlan: Sendable, Equatable {
    public let group: YanyangPollGroup
    public let delaySec: TimeInterval
    public let isFallbackDegraded: Bool

    public init(
        group: YanyangPollGroup,
        delaySec: TimeInterval,
        isFallbackDegraded: Bool
    ) {
        self.group = group
        self.delaySec = delaySec
        self.isFallbackDegraded = isFallbackDegraded
    }
}

/// Pure, time-injected tiered poll scheduler for Yanyang BMS over 9600-bps single-in-flight UART.
public struct YanyangPollScheduler: Sendable, Equatable {
    private var lastSuccessAt: [YanyangPollGroup: TimeInterval] = [:]
    private var lastAttemptAt: [YanyangPollGroup: TimeInterval] = [:]
    private var consecutivePackPollsSinceSecondary: Int = 0
    private var cellBackoffLevel = 0
    private var cellRecoverySuccesses = 0
    private var currentAttemptHadError = false
    public private(set) var consecutiveTimeouts: Int = 0
    public private(set) var consecutiveSuccessesSinceFallback: Int = 0
    public private(set) var isFallbackDegraded: Bool = false

    public init() {}

    public func effectivePackIntervalSec(isMoving: Bool) -> TimeInterval {
        if isFallbackDegraded {
            return EnergyCredibilityPolicy.yanyangFallbackPackIntervalSec
        }
        return isMoving
            ? EnergyCredibilityPolicy.yanyangFastPackIntervalSec
            : EnergyCredibilityPolicy.yanyangIdlePackIntervalSec
    }

    public func intervalSec(for group: YanyangPollGroup, isMoving: Bool) -> TimeInterval {
        switch group {
        case .pack:
            return effectivePackIntervalSec(isMoving: isMoving)
        case .socTempCap:
            return EnergyCredibilityPolicy.yanyangSocTempCapIntervalSec
        case .cells, .statusFault, .balancing:
            return EnergyCredibilityPolicy.yanyangSlowMetaIntervalSec
        }
    }

    private func lastGateTime(for group: YanyangPollGroup) -> TimeInterval? {
        switch (lastSuccessAt[group], lastAttemptAt[group]) {
        case (let s?, let a?): return max(s, a)
        case (let s?, nil): return s
        case (nil, let a?): return a
        case (nil, nil): return nil
        }
    }

    public func nextPollPlan(now: TimeInterval, isMoving: Bool) -> YanyangPollPlan {
        let packInterval = effectivePackIntervalSec(isMoving: isMoving)
        let packDueIn: TimeInterval
        if let lastPack = lastGateTime(for: .pack) {
            packDueIn = max(0.0, packInterval - max(0.0, now - lastPack))
        } else {
            packDueIn = 0.0
        }

        let secondaryOrder: [YanyangPollGroup] = [.socTempCap, .cells, .statusFault, .balancing]

        // Fairness guard: after >= 2 consecutive pack polls (when not degraded), give due secondary frames a slot so they never starve.
        if !isFallbackDegraded && consecutivePackPollsSinceSecondary >= 2 {
            for group in secondaryOrder {
                let targetInterval = intervalSec(for: group, isMoving: isMoving)
                let dueIn: TimeInterval
                if let last = lastGateTime(for: group) {
                    dueIn = max(0.0, targetInterval - max(0.0, now - last))
                } else {
                    dueIn = 0.0
                }
                if dueIn <= 0.0 {
                    return YanyangPollPlan(
                        group: group,
                        delaySec: 0.0,
                        isFallbackDegraded: isFallbackDegraded
                    )
                }
            }
        }

        // `pack` takes priority whenever it is due (unless deferred by fairness guard above).
        if packDueIn <= 0.0 {
            return YanyangPollPlan(
                group: .pack,
                delaySec: 0.0,
                isFallbackDegraded: isFallbackDegraded
            )
        }

        // Interleave any overdue medium/slow frame while `pack` is not yet due.
        var earliestGroup: YanyangPollGroup = .pack
        var earliestDelay: TimeInterval = packDueIn

        for group in secondaryOrder {
            let targetInterval = intervalSec(for: group, isMoving: isMoving)
            let dueIn: TimeInterval
            if let last = lastGateTime(for: group) {
                dueIn = max(0.0, targetInterval - max(0.0, now - last))
            } else {
                dueIn = 0.0
            }
            if dueIn <= 0.0 {
                return YanyangPollPlan(
                    group: group,
                    delaySec: 0.0,
                    isFallbackDegraded: isFallbackDegraded
                )
            }
            if dueIn < earliestDelay {
                earliestDelay = dueIn
                earliestGroup = group
            }
        }

        // Only borrow an otherwise idle slot. The ordinary 10 s schedule and fairness
        // guard above still govern all due work, including cells in degraded mode.
        if isMoving, !isFallbackDegraded, consecutiveTimeouts == 0, cellBackoffLevel < 2,
           let pack = lastSuccessAt[.pack], pack == lastGateTime(for: .pack),
           now <= pack + packInterval - 0.15,
           let cells = lastGateTime(for: .cells),
           now >= cells + (cellBackoffLevel == 0 ? 2.0 : 5.0) {
            return YanyangPollPlan(group: .cells, delaySec: 0, isFallbackDegraded: false)
        }

        return YanyangPollPlan(
            group: earliestGroup,
            delaySec: earliestDelay,
            isFallbackDegraded: isFallbackDegraded
        )
    }

    public mutating func recordAttempt(group: YanyangPollGroup, now: TimeInterval) {
        currentAttemptHadError = false
        lastAttemptAt[group] = now
        if group == .pack {
            consecutivePackPollsSinceSecondary += 1
        } else {
            consecutivePackPollsSinceSecondary = 0
        }
    }

    public mutating func recordSuccess(group: YanyangPollGroup, now: TimeInterval) {
        lastSuccessAt[group] = now
        if group == .cells, cellBackoffLevel > 0 {
            cellRecoverySuccesses += 1
            if cellRecoverySuccesses >= EnergyCredibilityPolicy.yanyangRecoverySuccessThreshold {
                cellBackoffLevel -= 1
                cellRecoverySuccesses = 0
            }
        }
        consecutiveTimeouts = 0
        if isFallbackDegraded {
            consecutiveSuccessesSinceFallback += 1
            if consecutiveSuccessesSinceFallback >= EnergyCredibilityPolicy.yanyangRecoverySuccessThreshold {
                isFallbackDegraded = false
                consecutiveSuccessesSinceFallback = 0
            }
        }
    }

    // CRC resync can see several bad headers before the same request times out.
    // Charge only one backoff step, without treating protocol errors as pack timeouts.
    mutating func recordProtocolError() {
        guard !currentAttemptHadError else { return }
        currentAttemptHadError = true
        backOffCells()
    }

    private mutating func backOffCells() {
        cellBackoffLevel = min(2, cellBackoffLevel + 1)
        cellRecoverySuccesses = 0
    }

    public mutating func recordTimeout(now: TimeInterval) {
        if !currentAttemptHadError { backOffCells() }
        currentAttemptHadError = false
        consecutiveTimeouts += 1
        consecutiveSuccessesSinceFallback = 0
        if consecutiveTimeouts >= EnergyCredibilityPolicy.yanyangConsecutiveTimeoutFallbackThreshold {
            isFallbackDegraded = true
        }
    }

    public mutating func reset() {
        self = Self()
    }
}
