// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

import Foundation

// MARK: - Target Arrival SOC Reverse-Budget Models

public enum NavigationTargetSocStatus: String, Codable, Equatable, Sendable {
    case normal
    case nearBudget
    case overBudget
    case unreachable
    case insufficientData

    public var displayName: String {
        switch self {
        case .normal: return "正常余量"
        case .nearBudget: return "接近预算"
        case .overBudget: return "超出预算"
        case .unreachable: return "不可达"
        case .insufficientData: return "数据不足"
        }
    }
}

public struct NavigationTargetSocConfig: Codable, Equatable, Sendable {
    public let minTargetSocPercent: Double
    public let maxTargetSocPercent: Double
    public let minReasonableWhPerKm: Double
    public let nearBudgetUsageRatio: Double
    public let nearBudgetSocMarginPercent: Double
    public let arrivalDistanceThresholdMeters: Double
    public let minRefreshIntervalSec: TimeInterval
    public let minRefreshDistanceDeltaMeters: Double
    public let statusHysteresisSocPercent: Double
    public let requiredConsecutiveStateChecks: Int

    public static let `default` = NavigationTargetSocConfig()

    public init(
        minTargetSocPercent: Double = 5.0,
        maxTargetSocPercent: Double = 90.0,
        minReasonableWhPerKm: Double = NavigationEnergyPredictorConstants.minReasonableWhPerKm,
        nearBudgetUsageRatio: Double = 0.90,
        nearBudgetSocMarginPercent: Double = 3.0,
        arrivalDistanceThresholdMeters: Double = NavigationEnergyPredictorConstants.arrivalDistanceThresholdMeters,
        minRefreshIntervalSec: TimeInterval = NavigationEnergyPredictorConstants.minRefreshIntervalSec,
        minRefreshDistanceDeltaMeters: Double = NavigationEnergyPredictorConstants.minRefreshDistanceDeltaMeters,
        statusHysteresisSocPercent: Double = 1.5,
        requiredConsecutiveStateChecks: Int = 2
    ) {
        self.minTargetSocPercent = max(0.0, min(95.0, minTargetSocPercent))
        self.maxTargetSocPercent = max(self.minTargetSocPercent, min(99.0, maxTargetSocPercent))
        self.minReasonableWhPerKm = max(1.0, minReasonableWhPerKm)
        self.nearBudgetUsageRatio = min(0.99, max(0.50, nearBudgetUsageRatio))
        self.nearBudgetSocMarginPercent = max(0.5, nearBudgetSocMarginPercent)
        self.arrivalDistanceThresholdMeters = max(1.0, arrivalDistanceThresholdMeters)
        self.minRefreshIntervalSec = max(0.0, minRefreshIntervalSec)
        self.minRefreshDistanceDeltaMeters = max(0.0, minRefreshDistanceDeltaMeters)
        self.statusHysteresisSocPercent = max(0.0, statusHysteresisSocPercent)
        self.requiredConsecutiveStateChecks = max(1, requiredConsecutiveStateChecks)
    }
}

public struct NavigationTargetSocEvaluation: Codable, Equatable, Sendable {
    public let status: NavigationTargetSocStatus
    public let targetArrivalSocPercent: Double
    public let remainingDistanceKm: Double
    public let isNearArrival: Bool

    public let currentSocPercent: Double?
    public let remainingEnergyWh: Double?
    public let packCapacityWh: Double?
    public let targetReserveWh: Double?
    public let availableRideEnergyWh: Double?

    /// Maximum allowed Wh/km to still arrive with `targetArrivalSocPercent` remaining.
    /// `nil` when unavailable, near-zero distance, or `availableRideEnergyWh <= 0`.
    public let allowedWhPerKm: Double?
    public let recentActualWhPerKm: Double?
    /// `recentActualWhPerKm - allowedWhPerKm`: `> 0` means over budget, `< 0` means surplus.
    public let budgetDeltaWhPerKm: Double?
    /// Passed through directly from `NavigationEnergyPrediction.arrivalSocPercent`.
    public let predictedArrivalSocPercent: Double?

    public let batterySource: NavigationEnergyBatterySource?
    public let unavailableReason: NavigationEnergyUnavailableReason?

    /// Safe eco cruise speed suggestion bounds (strictly clamped to `roadSpeedLimitKmh` when provided).
    public let recommendedSpeedMinKmh: Double?
    public let recommendedSpeedMaxKmh: Double?
    public let speedLimitKmh: Double?
    public let speedSuggestionClampedToLimit: Bool
    public let speedSuggestionNote: String?

    public let compactDashboardHint: String?
    public let notices: [String]

    public var recommendedSpeedRangeKmh: ClosedRange<Double>? {
        guard let lo = recommendedSpeedMinKmh, let hi = recommendedSpeedMaxKmh, lo <= hi else {
            return nil
        }
        return lo...hi
    }
}

// MARK: - Target Arrival SOC Reverse-Budget Solver

public enum NavigationTargetSocSolver {

    /// Solves the reverse energy budget required to arrive at the destination with `targetArrivalSocPercent` left.
    /// Strictly reuses `NavigationEnergyPredictor.resolveEffectiveBatteryEnergy` and the existing `NavigationEnergyPrediction`
    /// so battery remaining Wh, pack Wh, and arrival SOC are 100% consistent with the forward predictor.
    public static func solve(
        battery: LiveBatteryEnergyInput,
        liveEnergy: LiveEnergyConsumptionInput,
        baseline: HistoricalEnergyBaseline,
        prediction: NavigationEnergyPrediction,
        targetArrivalSocPercent: Double,
        remainingDistanceMeters: Double,
        roadSpeedLimitKmh: Double? = nil,
        ecoSpeedReport: EcoSpeedAnalyticsReport? = nil,
        config: NavigationTargetSocConfig = .default
    ) -> NavigationTargetSocEvaluation {
        let clampedTargetSoc = min(
            config.maxTargetSocPercent,
            max(config.minTargetSocPercent, targetArrivalSocPercent.isFinite ? targetArrivalSocPercent : 20.0)
        )
        let validLimit: Double? = {
            guard let lim = roadSpeedLimitKmh, lim.isFinite, lim > 0 else { return nil }
            return lim
        }()

        // 1. Pass through forward predictor unavailability verbatim (demo mode, no BMS/BLE, missing capacity, etc.)
        guard prediction.isAvailable else {
            return makeInsufficient(
                targetSoc: clampedTargetSoc,
                remainingKm: remainingDistanceMeters.isFinite ? max(0.0, remainingDistanceMeters / 1000.0) : 0.0,
                reason: prediction.unavailableReason ?? .insufficientEnergyData,
                speedLimitKmh: validLimit,
                notices: prediction.notices
            )
        }

        guard remainingDistanceMeters.isFinite, remainingDistanceMeters >= 0.0 else {
            return makeInsufficient(
                targetSoc: clampedTargetSoc,
                remainingKm: 0.0,
                reason: .invalidRouteDistance,
                speedLimitKmh: validLimit,
                notices: [NavigationEnergyUnavailableReason.invalidRouteDistance.userMessage]
            )
        }

        // 2. Strictly reuse the exact same battery energy arbitration as NavigationEnergyPredictor
        let resolved = NavigationEnergyPredictor.resolveEffectiveBatteryEnergy(battery)
        guard let currentSoc = resolved?.currentSoc ?? prediction.currentSocPercent,
              let remWh = resolved?.remainingWh ?? prediction.currentRemainingWh,
              let packWh = resolved?.packWh ?? prediction.packTotalWh,
              currentSoc.isFinite, remWh.isFinite, packWh.isFinite, packWh > 0 else {
            return makeInsufficient(
                targetSoc: clampedTargetSoc,
                remainingKm: remainingDistanceMeters / 1000.0,
                reason: .noBatteryTelemetry,
                speedLimitKmh: validLimit,
                notices: [NavigationEnergyUnavailableReason.noBatteryTelemetry.userMessage]
            )
        }

        let source = resolved?.source ?? prediction.batterySource
        let targetReserveWh = packWh * (clampedTargetSoc / 100.0)
        let availableRideWh = remWh - targetReserveWh
        let remKm = remainingDistanceMeters / 1000.0

        // 3. Near-zero remaining distance / arrived: compare current SOC directly vs target SOC (never divide by zero)
        if prediction.isArrived || remainingDistanceMeters <= config.arrivalDistanceThresholdMeters {
            let status: NavigationTargetSocStatus = currentSoc >= clampedTargetSoc ? .normal : .unreachable
            let hint: String = status == .normal
                ? String(format: "目标%.0f%% · 已达标", clampedTargetSoc)
                : String(format: "目标%.0f%% · 低于目标", clampedTargetSoc)
            let note = status == .normal
                ? String(format: "接近/已到达目的地，当前电量 %.0f%% 满足目标 %.0f%%。", currentSoc, clampedTargetSoc)
                : String(format: "接近/已到达目的地，当前电量 %.0f%% 低于目标 %.0f%%。", currentSoc, clampedTargetSoc)
            return NavigationTargetSocEvaluation(
                status: status,
                targetArrivalSocPercent: clampedTargetSoc,
                remainingDistanceKm: remKm,
                isNearArrival: true,
                currentSocPercent: currentSoc,
                remainingEnergyWh: remWh,
                packCapacityWh: packWh,
                targetReserveWh: targetReserveWh,
                availableRideEnergyWh: availableRideWh,
                allowedWhPerKm: nil,
                recentActualWhPerKm: prediction.effectiveWhPerKm,
                budgetDeltaWhPerKm: nil,
                predictedArrivalSocPercent: prediction.arrivalSocPercent ?? currentSoc,
                batterySource: source,
                unavailableReason: nil,
                recommendedSpeedMinKmh: nil,
                recommendedSpeedMaxKmh: nil,
                speedLimitKmh: validLimit,
                speedSuggestionClampedToLimit: false,
                speedSuggestionNote: nil,
                compactDashboardHint: hint,
                notices: [note]
            )
        }

        // 4. Compute allowed Wh/km & actual Wh/km
        let allowedWhPerKm: Double? = (availableRideWh > 0.0 && remKm > 0.0)
            ? (availableRideWh / remKm)
            : nil

        let recentActualWhPerKm: Double? = {
            if let live = liveEnergy.rollingWhPerKm, live.isFinite,
               live >= NavigationEnergyPredictorConstants.minReasonableWhPerKm,
               live <= NavigationEnergyPredictorConstants.maxReasonableWhPerKm,
               liveEnergy.rollingWindowKm >= NavigationEnergyPredictorConstants.minLiveWindowKmForBlend {
                return live
            }
            if let eff = prediction.effectiveWhPerKm, eff.isFinite, eff > 0 {
                return eff
            }
            if let hist = baseline.weightedWhPerKm, hist.isFinite, hist > 0 {
                return hist
            }
            return nil
        }()

        let budgetDelta: Double? = {
            guard let actual = recentActualWhPerKm, let allowed = allowedWhPerKm else { return nil }
            return actual - allowed
        }()

        let predictedArrSoc = prediction.arrivalSocPercent

        // 5. Classify 5-state status
        let status: NavigationTargetSocStatus
        var notices: [String] = []

        if currentSoc <= clampedTargetSoc || availableRideWh <= 0.0 {
            status = .unreachable
            notices.append(String(format: "当前电量 %.0f%% 已不高于目标保留电量 %.0f%%，无法达成目标。", currentSoc, clampedTargetSoc))
        } else if let allowed = allowedWhPerKm, allowed < config.minReasonableWhPerKm {
            status = .unreachable
            notices.append(String(format: "剩余允许能耗仅 %.1f Wh/km（低于物理可行下限 %.0f Wh/km），即使降速也难以保留 %.0f%% 电量。", allowed, config.minReasonableWhPerKm, clampedTargetSoc))
        } else {
            let isPredBelowTarget = (predictedArrSoc != nil && predictedArrSoc! < clampedTargetSoc)
            let isActualOverBudget = (budgetDelta != nil && budgetDelta! > 0.0)
            if isPredBelowTarget || isActualOverBudget {
                status = .overBudget
                if let allowed = allowedWhPerKm {
                    notices.append(String(format: "当前能耗高于目标预算（需控制在 %.1f Wh/km 以内），建议适当降低巡航速度。", allowed))
                }
            } else {
                let isNearByRatio: Bool = {
                    guard let actual = recentActualWhPerKm, let allowed = allowedWhPerKm, allowed > 0 else { return false }
                    return actual >= allowed * config.nearBudgetUsageRatio
                }()
                let isNearBySocMargin: Bool = {
                    guard let predSoc = predictedArrSoc else { return false }
                    return (predSoc - clampedTargetSoc) <= config.nearBudgetSocMarginPercent
                }()
                if isNearByRatio || isNearBySocMargin {
                    status = .nearBudget
                    if let allowed = allowedWhPerKm {
                        notices.append(String(format: "当前能耗接近目标预算上限（允许 %.1f Wh/km），请保持平稳驾驶。", allowed))
                    }
                } else {
                    status = .normal
                }
            }
        }

        // 6. Optional Eco-Speed cruise suggestion (strictly safety-clamped to road speed limit)
        var recMin: Double? = nil
        var recMax: Double? = nil
        var wasClamped = false
        var speedNote: String? = nil

        if status != .unreachable, let allowed = allowedWhPerKm, allowed >= config.minReasonableWhPerKm {
            if let report = ecoSpeedReport {
                if let rec = report.recommendEcoSpeedRange(
                    targetMaxWhPerKm: allowed,
                    speedLimitKmh: validLimit
                ) {
                    // Double-enforce safety redline: never exceed road speed limit
                    let safeMax = validLimit.map { min(rec.maxSpeedKmh, $0) } ?? rec.maxSpeedKmh
                    if safeMax >= rec.minSpeedKmh {
                        recMin = rec.minSpeedKmh
                        recMax = safeMax
                        wasClamped = rec.wasClampedToSpeedLimit || (validLimit != nil && rec.maxSpeedKmh > validLimit!)
                        speedNote = rec.note
                    } else {
                        speedNote = "符合能耗预算的经济时速区间高于当前道路限速，请严格遵守限速安全驾驶。"
                    }
                } else if report.overallConfidence == .insufficient || report.credibleBins.isEmpty {
                    speedNote = "历史经济时速样本不足，暂不提供巡航车速建议。"
                } else if validLimit != nil {
                    speedNote = "当前道路限速范围内暂无满足能耗预算的可信经济时速档位，请结合路况谨慎控速。"
                } else {
                    speedNote = "历史数据中暂无低于当前能耗预算的可信巡航档位，建议适当减速或就近补电。"
                }
            }
        }

        let compactHint: String
        switch status {
        case .normal, .nearBudget, .overBudget:
            if let allowed = allowedWhPerKm {
                compactHint = String(format: "目标%.0f%% · 预算%.0fWh/km", clampedTargetSoc, allowed.rounded())
            } else {
                compactHint = String(format: "目标%.0f%%", clampedTargetSoc)
            }
        case .unreachable:
            compactHint = String(format: "目标%.0f%% · 不可达", clampedTargetSoc)
        case .insufficientData:
            compactHint = String(format: "目标%.0f%% · --", clampedTargetSoc)
        }

        return NavigationTargetSocEvaluation(
            status: status,
            targetArrivalSocPercent: clampedTargetSoc,
            remainingDistanceKm: remKm,
            isNearArrival: false,
            currentSocPercent: currentSoc,
            remainingEnergyWh: remWh,
            packCapacityWh: packWh,
            targetReserveWh: targetReserveWh,
            availableRideEnergyWh: availableRideWh,
            allowedWhPerKm: allowedWhPerKm,
            recentActualWhPerKm: recentActualWhPerKm,
            budgetDeltaWhPerKm: budgetDelta,
            predictedArrivalSocPercent: predictedArrSoc,
            batterySource: source,
            unavailableReason: nil,
            recommendedSpeedMinKmh: recMin,
            recommendedSpeedMaxKmh: recMax,
            speedLimitKmh: validLimit,
            speedSuggestionClampedToLimit: wasClamped,
            speedSuggestionNote: speedNote,
            compactDashboardHint: compactHint,
            notices: notices
        )
    }

    private static func makeInsufficient(
        targetSoc: Double,
        remainingKm: Double,
        reason: NavigationEnergyUnavailableReason,
        speedLimitKmh: Double?,
        notices: [String]
    ) -> NavigationTargetSocEvaluation {
        NavigationTargetSocEvaluation(
            status: .insufficientData,
            targetArrivalSocPercent: targetSoc,
            remainingDistanceKm: remainingKm,
            isNearArrival: false,
            currentSocPercent: nil,
            remainingEnergyWh: nil,
            packCapacityWh: nil,
            targetReserveWh: nil,
            availableRideEnergyWh: nil,
            allowedWhPerKm: nil,
            recentActualWhPerKm: nil,
            budgetDeltaWhPerKm: nil,
            predictedArrivalSocPercent: nil,
            batterySource: nil,
            unavailableReason: reason,
            recommendedSpeedMinKmh: nil,
            recommendedSpeedMaxKmh: nil,
            speedLimitKmh: speedLimitKmh,
            speedSuggestionClampedToLimit: false,
            speedSuggestionNote: nil,
            compactDashboardHint: String(format: "目标%.0f%% · --", targetSoc),
            notices: notices.isEmpty ? [reason.userMessage] : notices
        )
    }
}

// MARK: - Hysteresis & Throttled Smoother

/// Smooths `NavigationTargetSocEvaluation` with time/distance throttling, state hysteresis,
/// and immediate reset on `contextRevision`, reroute, destination change, or target SOC change.
public struct NavigationTargetSocSmoother: Sendable, Equatable {
    private var lastContextRevision: UInt64?
    private var lastRouteKey: String?
    private var lastTargetSocPercent: Double?
    private var lastUpdateUptimeSec: TimeInterval?
    private var lastRemainingMeters: Double?
    private var committedEvaluation: NavigationTargetSocEvaluation?
    private var pendingStatus: NavigationTargetSocStatus?
    private var pendingStatusStreak: Int = 0

    public init() {}

    public mutating func reset() {
        lastContextRevision = nil
        lastRouteKey = nil
        lastTargetSocPercent = nil
        lastUpdateUptimeSec = nil
        lastRemainingMeters = nil
        committedEvaluation = nil
        pendingStatus = nil
        pendingStatusStreak = 0
    }

    public mutating func update(
        contextRevision: UInt64,
        routeKey: String,
        uptimeSec: TimeInterval,
        isRerouting: Bool = false,
        battery: LiveBatteryEnergyInput,
        liveEnergy: LiveEnergyConsumptionInput,
        baseline: HistoricalEnergyBaseline,
        prediction: NavigationEnergyPrediction,
        targetArrivalSocPercent: Double,
        remainingDistanceMeters: Double,
        roadSpeedLimitKmh: Double? = nil,
        ecoSpeedReport: EcoSpeedAnalyticsReport? = nil,
        config: NavigationTargetSocConfig = .default
    ) -> NavigationTargetSocEvaluation {
        let targetChanged = lastTargetSocPercent.map { abs($0 - targetArrivalSocPercent) > 1e-6 } ?? false
        if isRerouting
            || contextRevision != lastContextRevision
            || routeKey != lastRouteKey
            || targetChanged
            || prediction.isArrived {
            reset()
        }

        // Throttle routine updates if neither time nor distance threshold has elapsed
        if let cached = committedEvaluation,
           let prevUptime = lastUpdateUptimeSec,
           let prevRem = lastRemainingMeters,
           !prediction.isArrived {
            let dt = uptimeSec - prevUptime
            let distDelta = abs(prevRem - remainingDistanceMeters)
            if dt >= 0 && dt < config.minRefreshIntervalSec
                && distDelta < config.minRefreshDistanceDeltaMeters {
                return cached
            }
        }

        let fresh = NavigationTargetSocSolver.solve(
            battery: battery,
            liveEnergy: liveEnergy,
            baseline: baseline,
            prediction: prediction,
            targetArrivalSocPercent: targetArrivalSocPercent,
            remainingDistanceMeters: remainingDistanceMeters,
            roadSpeedLimitKmh: roadSpeedLimitKmh,
            ecoSpeedReport: ecoSpeedReport,
            config: config
        )

        let finalEval: NavigationTargetSocEvaluation
        if let prev = committedEvaluation,
           prev.status != fresh.status,
           prev.status != .insufficientData,
           fresh.status != .insufficientData,
           fresh.status != .unreachable,
           !fresh.isNearArrival {
            // Check SOC hysteresis band & consecutive stability before switching between normal / nearBudget / overBudget
            let socDelta = abs((fresh.predictedArrivalSocPercent ?? 0.0) - (prev.predictedArrivalSocPercent ?? 0.0))
            let withinHysteresis = socDelta < config.statusHysteresisSocPercent
            if pendingStatus == fresh.status {
                pendingStatusStreak += 1
            } else {
                pendingStatus = fresh.status
                pendingStatusStreak = 1
            }

            if withinHysteresis && pendingStatusStreak < config.requiredConsecutiveStateChecks {
                // Keep previous status while refreshing numeric telemetry
                finalEval = NavigationTargetSocEvaluation(
                    status: prev.status,
                    targetArrivalSocPercent: fresh.targetArrivalSocPercent,
                    remainingDistanceKm: fresh.remainingDistanceKm,
                    isNearArrival: fresh.isNearArrival,
                    currentSocPercent: fresh.currentSocPercent,
                    remainingEnergyWh: fresh.remainingEnergyWh,
                    packCapacityWh: fresh.packCapacityWh,
                    targetReserveWh: fresh.targetReserveWh,
                    availableRideEnergyWh: fresh.availableRideEnergyWh,
                    allowedWhPerKm: fresh.allowedWhPerKm,
                    recentActualWhPerKm: fresh.recentActualWhPerKm,
                    budgetDeltaWhPerKm: fresh.budgetDeltaWhPerKm,
                    predictedArrivalSocPercent: fresh.predictedArrivalSocPercent,
                    batterySource: fresh.batterySource,
                    unavailableReason: fresh.unavailableReason,
                    recommendedSpeedMinKmh: fresh.recommendedSpeedMinKmh,
                    recommendedSpeedMaxKmh: fresh.recommendedSpeedMaxKmh,
                    speedLimitKmh: fresh.speedLimitKmh,
                    speedSuggestionClampedToLimit: fresh.speedSuggestionClampedToLimit,
                    speedSuggestionNote: fresh.speedSuggestionNote,
                    compactDashboardHint: fresh.compactDashboardHint,
                    notices: fresh.notices
                )
            } else {
                pendingStatus = nil
                pendingStatusStreak = 0
                finalEval = fresh
            }
        } else {
            pendingStatus = nil
            pendingStatusStreak = 0
            finalEval = fresh
        }

        lastContextRevision = contextRevision
        lastRouteKey = routeKey
        lastTargetSocPercent = targetArrivalSocPercent
        lastUpdateUptimeSec = uptimeSec
        lastRemainingMeters = remainingDistanceMeters
        committedEvaluation = finalEval
        return finalEval
    }
}
