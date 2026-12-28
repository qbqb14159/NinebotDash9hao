// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

import Foundation

// MARK: - Constants (Cross-Platform Parity Contract)

public enum NavigationEnergyPredictorConstants {
    public static let minReasonableWhPerKm: Double = 10.0
    public static let maxReasonableWhPerKm: Double = 150.0

    public static let minLiveWindowKmForBlend: Double = 0.3
    public static let liveBlendSaturationKm: Double = 3.0
    public static let maxLiveBlendWeightWithExactHistory: Double = 0.75
    public static let maxLiveBlendWeightWithFallbackHistory: Double = 0.85
    public static let minLiveWindowKmWithoutHistory: Double = 1.0

    public static let reliableHistoryMinTrips: Int = 2
    public static let reliableHistoryMinDistanceKm: Double = 5.0
    public static let weakHistoryMinDistanceKm: Double = 1.0
    public static let historyLookbackSec: TimeInterval = 90.0 * 86400.0
    public static let historyMaxTrips: Int = 30

    public static let routeFactorMin: Double = 0.92
    public static let routeFactorMax: Double = 1.18
    public static let highTrafficLightDensityPerKm: Double = 1.5
    public static let highSpeedDeltaThresholdKmh: Double = 8.0

    public static let arrivalDistanceThresholdMeters: Double = 30.0
    public static let minRefreshIntervalSec: TimeInterval = 2.0
    public static let minRefreshDistanceDeltaMeters: Double = 100.0
    public static let socDisplayHysteresisPercent: Double = 1.0
}

// MARK: - Input Models

public enum NavigationEnergyBatterySource: String, Codable, Sendable, Equatable {
    case yanyangBMSAh = "yanyang_bms_ah"
    case yanyangBMSSoc = "yanyang_bms_soc"
    case vehicleBleSoc = "vehicle_ble_soc"

    public var displayLabel: String {
        switch self {
        case .yanyangBMSAh: return "彦阳 BMS 剩余容量"
        case .yanyangBMSSoc: return "彦阳 BMS SOC"
        case .vehicleBleSoc: return "原车 BLE 电量"
        }
    }
}

public enum NavigationEnergyBaselineScope: String, Codable, Sendable, Equatable {
    case exactUUID = "exact_uuid"
    case sameLabel = "same_label"
    case allTripsFallback = "all_trips_fallback"
    case none = "none"

    public var displayLabel: String {
        switch self {
        case .exactUUID: return "同电池历史基线"
        case .sameLabel: return "同配置历史基线"
        case .allTripsFallback: return "跨电池历史能耗"
        case .none: return "无历史基线"
        }
    }
}

public enum NavigationEnergyConfidence: String, Codable, Sendable, Equatable {
    case high
    case medium
    case low

    public var displayLabel: String {
        switch self {
        case .high: return "高可信"
        case .medium: return "中可信"
        case .low: return "粗略估算"
        }
    }
}

public enum NavigationEnergyUnavailableReason: String, Codable, Sendable, Equatable {
    case demoMode = "demo_mode"
    case noBatteryTelemetry = "no_battery_telemetry"
    case missingBatteryCapacity = "missing_battery_capacity"
    case insufficientEnergyData = "insufficient_energy_data"
    case invalidRouteDistance = "invalid_route_distance"

    public var userMessage: String {
        switch self {
        case .demoMode:
            return "演示模式下不生成真实电量预测"
        case .noBatteryTelemetry:
            return "未检测到实时电池电量，请先连接彦阳 BMS 或原车蓝牙"
        case .missingBatteryCapacity:
            return "缺少当前电池总容量规格，请连接彦阳 BMS 或在电池设置中确认容量"
        case .insufficientEnergyData:
            return "历史能耗样本不足，骑行满 1.0 km 后将自动生成到达电量预测"
        case .invalidRouteDistance:
            return "当前路线距离无效，暂无法预测到达电量"
        }
    }
}

public enum NavigationRoundTripMode: String, Codable, Sendable, Equatable {
    case exactInitialRoute = "exact_initial_route"
    case reroutedOriginalBaselineEstimate = "rerouted_original_baseline_estimate"
    case unavailableAfterReroute = "unavailable_after_reroute"
    case unavailable = "unavailable"
}

public struct LiveBatteryEnergyInput: Codable, Sendable, Equatable {
    public let isDemoOrPreview: Bool
    public let bmsConnected: Bool
    public let bmsIsFresh: Bool
    public let bmsSocPercent: Int?
    public let bmsRemainingAh: Double?
    public let bmsDesignAh: Double?
    public let bmsNominalVoltageV: Double?
    public let vehicleBleConnected: Bool
    public let vehicleSocPercent: Int?
    public let activeDeviceUUID: String?
    /// Legacy/shared confirmed pack Wh; when channel-specific fields are provided, each channel uses ONLY its own bound capacity.
    public let confirmedProfilePackWh: Double?
    /// Confirmed pack Wh bound strictly to the online BMS device UUID.
    public let bmsConfirmedProfilePackWh: Double?
    /// Confirmed pack Wh bound strictly to the online Vehicle BLE device UUID.
    public let vehicleConfirmedProfilePackWh: Double?

    public init(
        isDemoOrPreview: Bool = false,
        bmsConnected: Bool = false,
        bmsIsFresh: Bool = false,
        bmsSocPercent: Int? = nil,
        bmsRemainingAh: Double? = nil,
        bmsDesignAh: Double? = nil,
        bmsNominalVoltageV: Double? = nil,
        vehicleBleConnected: Bool = false,
        vehicleSocPercent: Int? = nil,
        activeDeviceUUID: String? = nil,
        confirmedProfilePackWh: Double? = nil,
        bmsConfirmedProfilePackWh: Double? = nil,
        vehicleConfirmedProfilePackWh: Double? = nil
    ) {
        self.isDemoOrPreview = isDemoOrPreview
        self.bmsConnected = bmsConnected
        self.bmsIsFresh = bmsIsFresh
        self.bmsSocPercent = bmsSocPercent
        self.bmsRemainingAh = bmsRemainingAh
        self.bmsDesignAh = bmsDesignAh
        self.bmsNominalVoltageV = bmsNominalVoltageV
        self.vehicleBleConnected = vehicleBleConnected
        self.vehicleSocPercent = vehicleSocPercent
        self.activeDeviceUUID = activeDeviceUUID
        self.confirmedProfilePackWh = confirmedProfilePackWh
        self.bmsConfirmedProfilePackWh = bmsConfirmedProfilePackWh
        self.vehicleConfirmedProfilePackWh = vehicleConfirmedProfilePackWh
    }
}

public struct LiveEnergyConsumptionInput: Codable, Sendable, Equatable {
    public let rollingWhPerKm: Double?
    public let rollingWindowKm: Double
    public let sessionDistanceKm: Double
    public let sessionConsumedWh: Double
    public let sessionRegenWh: Double

    public init(
        rollingWhPerKm: Double? = nil,
        rollingWindowKm: Double = 0,
        sessionDistanceKm: Double = 0,
        sessionConsumedWh: Double = 0,
        sessionRegenWh: Double = 0
    ) {
        self.rollingWhPerKm = rollingWhPerKm
        self.rollingWindowKm = rollingWindowKm
        self.sessionDistanceKm = sessionDistanceKm
        self.sessionConsumedWh = sessionConsumedWh
        self.sessionRegenWh = sessionRegenWh
    }

    public init(metrics: CustomEnergyMetrics) {
        self.rollingWhPerKm = metrics.whPerKm
        self.rollingWindowKm = metrics.windowDistanceKm
        self.sessionDistanceKm = metrics.sessionDistanceKm
        self.sessionConsumedWh = metrics.consumedWh
        self.sessionRegenWh = metrics.regenWh
    }
}

public struct HistoricalEnergyBaseline: Codable, Sendable, Equatable {
    public let scope: NavigationEnergyBaselineScope
    public let weightedWhPerKm: Double?
    public let p25WhPerKm: Double?
    public let p75WhPerKm: Double?
    public let sampleTripCount: Int
    public let sampleDistanceKm: Double
    public let historicalAvgSpeedKmh: Double?

    public init(
        scope: NavigationEnergyBaselineScope = .none,
        weightedWhPerKm: Double? = nil,
        p25WhPerKm: Double? = nil,
        p75WhPerKm: Double? = nil,
        sampleTripCount: Int = 0,
        sampleDistanceKm: Double = 0,
        historicalAvgSpeedKmh: Double? = nil
    ) {
        self.scope = scope
        self.weightedWhPerKm = weightedWhPerKm
        self.p25WhPerKm = p25WhPerKm
        self.p75WhPerKm = p75WhPerKm
        self.sampleTripCount = sampleTripCount
        self.sampleDistanceKm = sampleDistanceKm
        self.historicalAvgSpeedKmh = historicalAvgSpeedKmh
    }

    public var isReliable: Bool {
        weightedWhPerKm != nil
            && sampleTripCount >= NavigationEnergyPredictorConstants.reliableHistoryMinTrips
            && sampleDistanceKm >= NavigationEnergyPredictorConstants.reliableHistoryMinDistanceKm
            && (scope == .exactUUID || scope == .sameLabel)
    }

    public var isWeak: Bool {
        guard weightedWhPerKm != nil else { return false }
        return !isReliable && sampleTripCount >= 1 && sampleDistanceKm >= NavigationEnergyPredictorConstants.weakHistoryMinDistanceKm
    }
}

public struct NavigationRouteEnergyTarget: Codable, Sendable, Equatable {
    public let isNavigating: Bool
    public let isArrived: Bool
    public let isRerouting: Bool
    public let isDemoRoute: Bool
    public let remainingDistanceMeters: Double
    public let remainingDurationSeconds: Double?
    public let routeTotalDistanceMeters: Double?
    /// Locked initial route total distance from the original departure origin to destination (preserved across reroutes).
    public let initialRouteTotalDistanceMeters: Double?
    /// True once a reroute has occurred during the current navigation session.
    public let hasRerouted: Bool
    public let trafficLightsCount: Int?
    public let travelMode: NavigationTravelMode
    public let usedLongDistanceFallback: Bool

    public init(
        isNavigating: Bool,
        isArrived: Bool = false,
        isRerouting: Bool = false,
        isDemoRoute: Bool = false,
        remainingDistanceMeters: Double,
        remainingDurationSeconds: Double? = nil,
        routeTotalDistanceMeters: Double? = nil,
        initialRouteTotalDistanceMeters: Double? = nil,
        hasRerouted: Bool = false,
        trafficLightsCount: Int? = nil,
        travelMode: NavigationTravelMode = .electrobike,
        usedLongDistanceFallback: Bool = false
    ) {
        self.isNavigating = isNavigating
        self.isArrived = isArrived
        self.isRerouting = isRerouting
        self.isDemoRoute = isDemoRoute
        self.remainingDistanceMeters = remainingDistanceMeters
        self.remainingDurationSeconds = remainingDurationSeconds
        self.routeTotalDistanceMeters = routeTotalDistanceMeters
        self.initialRouteTotalDistanceMeters = initialRouteTotalDistanceMeters
        self.hasRerouted = hasRerouted
        self.trafficLightsCount = trafficLightsCount
        self.travelMode = travelMode
        self.usedLongDistanceFallback = usedLongDistanceFallback
    }

    private enum CodingKeys: String, CodingKey {
        case isNavigating, isArrived, isRerouting, isDemoRoute,
             remainingDistanceMeters, remainingDurationSeconds,
             routeTotalDistanceMeters, initialRouteTotalDistanceMeters, hasRerouted,
             trafficLightsCount, travelMode, usedLongDistanceFallback
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            isNavigating: try c.decode(Bool.self, forKey: .isNavigating),
            isArrived: try c.decodeIfPresent(Bool.self, forKey: .isArrived) ?? false,
            isRerouting: try c.decodeIfPresent(Bool.self, forKey: .isRerouting) ?? false,
            isDemoRoute: try c.decodeIfPresent(Bool.self, forKey: .isDemoRoute) ?? false,
            remainingDistanceMeters: try c.decode(Double.self, forKey: .remainingDistanceMeters),
            remainingDurationSeconds: try c.decodeIfPresent(Double.self, forKey: .remainingDurationSeconds),
            routeTotalDistanceMeters: try c.decodeIfPresent(Double.self, forKey: .routeTotalDistanceMeters),
            initialRouteTotalDistanceMeters: try c.decodeIfPresent(Double.self, forKey: .initialRouteTotalDistanceMeters),
            hasRerouted: try c.decodeIfPresent(Bool.self, forKey: .hasRerouted) ?? false,
            trafficLightsCount: try c.decodeIfPresent(Int.self, forKey: .trafficLightsCount),
            travelMode: try c.decodeIfPresent(NavigationTravelMode.self, forKey: .travelMode) ?? .electrobike,
            usedLongDistanceFallback: try c.decodeIfPresent(Bool.self, forKey: .usedLongDistanceFallback) ?? false
        )
    }
}

// MARK: - Output Model

public struct NavigationEnergyPrediction: Codable, Sendable, Equatable {
    public let isAvailable: Bool
    public let isArrived: Bool
    public let unavailableReason: NavigationEnergyUnavailableReason?
    public let confidence: NavigationEnergyConfidence?
    public let batterySource: NavigationEnergyBatterySource?
    public let baselineScope: NavigationEnergyBaselineScope

    public let currentSocPercent: Double?
    public let currentRemainingWh: Double?
    public let packTotalWh: Double?

    public let effectiveWhPerKm: Double?
    public let liveBlendWeight: Double
    public let routeAdjustmentFactor: Double
    public let remainingDistanceKm: Double

    public let estimatedConsumptionWh: Double?
    public let arrivalSocPercent: Double?
    public let arrivalSocLowPercent: Double?
    public let arrivalSocHighPercent: Double?
    public let arrivalRemainingWh: Double?
    public let canReachDestination: Bool
    public let shortfallWh: Double?
    public let shortfallKm: Double?

    public let roundTripDistanceKm: Double
    public let roundTripEstimatedConsumptionWh: Double?
    public let roundTripArrivalSocPercent: Double?
    public let roundTripArrivalRemainingWh: Double?
    public let canCompleteRoundTrip: Bool
    public let roundTripEstimatedByDoubleRemaining: Bool
    public let roundTripMode: NavigationRoundTripMode
    public let roundTripNotice: String?

    public let notices: [String]
}

// MARK: - Predictor Engine

public enum NavigationEnergyPredictor {

    /// Builds a historical energy baseline from local recorded trips, strictly isolating by battery identity first.
    public static func buildHistoricalBaseline(
        trips: [RecordedTrip],
        metadataByTripId: [String: RideTripSidecarMetadata] = [:],
        activeDeviceUUID: String? = nil,
        activeBatteryLabel: String? = nil,
        referenceTimestamp: TimeInterval = Date().timeIntervalSince1970,
        allowCrossBatteryFallback: Bool = true
    ) -> HistoricalEnergyBaseline {
        let cutoffTs = referenceTimestamp - NavigationEnergyPredictorConstants.historyLookbackSec
        let normUUID: String? = CustomRideSessionHub.isValidStableDeviceUUID(activeDeviceUUID)
            ? activeDeviceUUID?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            : nil
        let normLabel: String? = RideBatterySnapshotResolver.normalizedLabel(activeBatteryLabel)

        struct EligibleTrip {
            let trip: RecordedTrip
            let distKm: Double
            let netWh: Double
            let whPerKm: Double
            let durationSec: Double
            let meta: RideTripSidecarMetadata?
        }

        let eligible: [EligibleTrip] = trips.compactMap { trip in
            let s = trip.summary
            guard s.startedAt >= cutoffTs,
                  s.startedAt <= referenceTimestamp + 3600.0,
                  s.distanceKm.isFinite,
                  s.distanceKm >= NavigationEnergyPredictorConstants.weakHistoryMinDistanceKm,
                  s.consumedWh.isFinite,
                  s.consumedWh > 0.01 else {
                return nil
            }
            let regen = (s.regenWh.isFinite && s.regenWh > 0) ? s.regenWh : 0.0
            let netWh = s.consumedWh - regen
            guard netWh > 0.01 else { return nil }
            let rate = netWh / s.distanceKm
            guard rate.isFinite,
                  rate >= NavigationEnergyPredictorConstants.minReasonableWhPerKm,
                  rate <= NavigationEnergyPredictorConstants.maxReasonableWhPerKm else {
                return nil
            }
            let dur = (s.durationSec.isFinite && s.durationSec > 0) ? s.durationSec : 0.0
            return EligibleTrip(
                trip: trip,
                distKm: s.distanceKm,
                netWh: netWh,
                whPerKm: rate,
                durationSec: dur,
                meta: metadataByTripId[trip.id]
            )
        }.sorted { $0.trip.summary.startedAt > $1.trip.summary.startedAt }

        func aggregate(_ subset: [EligibleTrip], scope: NavigationEnergyBaselineScope) -> HistoricalEnergyBaseline {
            let capped = Array(subset.prefix(NavigationEnergyPredictorConstants.historyMaxTrips))
            guard !capped.isEmpty else { return HistoricalEnergyBaseline() }
            let totalDist = capped.reduce(0.0) { $0 + $1.distKm }
            let totalNet = capped.reduce(0.0) { $0 + $1.netWh }
            let totalDur = capped.reduce(0.0) { $0 + $1.durationSec }
            guard totalDist > 0.0, totalNet > 0.0 else { return HistoricalEnergyBaseline() }
            let weighted = min(
                NavigationEnergyPredictorConstants.maxReasonableWhPerKm,
                max(NavigationEnergyPredictorConstants.minReasonableWhPerKm, totalNet / totalDist)
            )
            let rates = capped.map(\.whPerKm).sorted()
            let p25 = rates[rates.count / 4]
            let p75 = rates[min(rates.count - 1, (rates.count * 3) / 4)]
            let avgSpd: Double? = totalDur > 60.0 ? (totalDist / (totalDur / 3600.0)) : nil
            return HistoricalEnergyBaseline(
                scope: scope,
                weightedWhPerKm: weighted,
                p25WhPerKm: p25,
                p75WhPerKm: p75,
                sampleTripCount: capped.count,
                sampleDistanceKm: totalDist,
                historicalAvgSpeedKmh: avgSpd
            )
        }

        // 1. Exact stable BMS UUID match
        if let normUUID {
            let uuidMatched = eligible.filter {
                RideBatterySnapshotResolver.normalizedUUID($0.meta?.batteryDeviceUUID) == normUUID
            }
            if !uuidMatched.isEmpty {
                let candidate = aggregate(uuidMatched, scope: .exactUUID)
                if candidate.isReliable || !allowCrossBatteryFallback {
                    return candidate
                }
                // Check same label if UUID alone has < 2 trips / < 5 km
                if let normLabel {
                    let labelMatched = eligible.filter {
                        RideBatterySnapshotResolver.normalizedLabel($0.meta?.batterySnapshotLabel) == normLabel
                    }
                    let labelCandidate = aggregate(labelMatched, scope: .sameLabel)
                    if labelCandidate.isReliable {
                        return labelCandidate
                    }
                }
                return candidate
            }
        }

        // 2. Same battery label match
        if let normLabel {
            let labelMatched = eligible.filter {
                RideBatterySnapshotResolver.normalizedLabel($0.meta?.batterySnapshotLabel) == normLabel
            }
            if !labelMatched.isEmpty {
                return aggregate(labelMatched, scope: .sameLabel)
            }
        }

        // 3. Fallback across all trips when permitted
        if allowCrossBatteryFallback, !eligible.isEmpty {
            return aggregate(eligible, scope: .allTripsFallback)
        }

        return HistoricalEnergyBaseline()
    }

    /// Computes arrival SOC, consumption Wh, round-trip SOC, confidence band, and explicit unavailability reasons.
    public static func predict(
        battery: LiveBatteryEnergyInput,
        liveEnergy: LiveEnergyConsumptionInput,
        baseline: HistoricalEnergyBaseline,
        target: NavigationRouteEnergyTarget
    ) -> NavigationEnergyPrediction {
        if battery.isDemoOrPreview || target.isDemoRoute {
            return unavailable(.demoMode, baselineScope: baseline.scope, target: target)
        }

        guard target.remainingDistanceMeters.isFinite, target.remainingDistanceMeters >= 0.0 else {
            return unavailable(.invalidRouteDistance, baselineScope: baseline.scope, target: target)
        }

        let remKm = target.remainingDistanceMeters / 1000.0
        let totalKm: Double? = {
            if let totalM = target.routeTotalDistanceMeters, totalM.isFinite, totalM > 0 {
                return totalM / 1000.0
            }
            return nil
        }()

        // Step 1: Resolve live battery remaining Wh & pack Wh
        guard let resolvedBat = resolveBatteryEnergy(battery) else {
            let reason: NavigationEnergyUnavailableReason = isContradictoryBMSSocAndAh(battery)
                ? .noBatteryTelemetry
                : (hasAnyLiveSocOrAh(battery) ? .missingBatteryCapacity : .noBatteryTelemetry)
            return unavailable(reason, baselineScope: baseline.scope, target: target)
        }

        // Handle already arrived state directly using real-time SOC
        if target.isArrived || (target.isNavigating && target.remainingDistanceMeters < NavigationEnergyPredictorConstants.arrivalDistanceThresholdMeters) {
            return NavigationEnergyPrediction(
                isAvailable: true,
                isArrived: true,
                unavailableReason: nil,
                confidence: .high,
                batterySource: resolvedBat.source,
                baselineScope: baseline.scope,
                currentSocPercent: resolvedBat.currentSoc,
                currentRemainingWh: resolvedBat.remainingWh,
                packTotalWh: resolvedBat.packWh,
                effectiveWhPerKm: nil,
                liveBlendWeight: 0.0,
                routeAdjustmentFactor: 1.0,
                remainingDistanceKm: 0.0,
                estimatedConsumptionWh: 0.0,
                arrivalSocPercent: resolvedBat.currentSoc,
                arrivalSocLowPercent: resolvedBat.currentSoc,
                arrivalSocHighPercent: resolvedBat.currentSoc,
                arrivalRemainingWh: resolvedBat.remainingWh,
                canReachDestination: true,
                shortfallWh: nil,
                shortfallKm: nil,
                roundTripDistanceKm: totalKm ?? 0.0,
                roundTripEstimatedConsumptionWh: nil,
                roundTripArrivalSocPercent: nil,
                roundTripArrivalRemainingWh: nil,
                canCompleteRoundTrip: true,
                roundTripEstimatedByDoubleRemaining: false,
                roundTripMode: .unavailable,
                roundTripNotice: nil,
                notices: ["已到达目的地"]
            )
        }

        if remKm < 0.01 {
            return unavailable(.invalidRouteDistance, baselineScope: baseline.scope, target: target)
        }

        // Step 2: Fuse live recent energy with historical baseline
        var notices: [String] = []
        let validLiveWhPerKm: Double? = {
            if let r = liveEnergy.rollingWhPerKm, r.isFinite,
               r >= NavigationEnergyPredictorConstants.minReasonableWhPerKm,
               r <= NavigationEnergyPredictorConstants.maxReasonableWhPerKm,
               liveEnergy.rollingWindowKm >= NavigationEnergyPredictorConstants.minLiveWindowKmForBlend {
                return r
            }
            return nil
        }()

        let isDownhillRegenSegment = validLiveWhPerKm == nil
            && liveEnergy.rollingWindowKm >= NavigationEnergyPredictorConstants.minLiveWindowKmForBlend
            && liveEnergy.sessionRegenWh > 0.01

        let hasHist = baseline.weightedWhPerKm != nil
        let maxLiveWeight = (baseline.scope == .allTripsFallback)
            ? NavigationEnergyPredictorConstants.maxLiveBlendWeightWithFallbackHistory
            : NavigationEnergyPredictorConstants.maxLiveBlendWeightWithExactHistory

        let liveWeight: Double
        let baseWhPerKm: Double
        if let hist = baseline.weightedWhPerKm {
            if let live = validLiveWhPerKm {
                let progress = clamp(
                    (liveEnergy.rollingWindowKm - NavigationEnergyPredictorConstants.minLiveWindowKmForBlend)
                        / (NavigationEnergyPredictorConstants.liveBlendSaturationKm - NavigationEnergyPredictorConstants.minLiveWindowKmForBlend),
                    minVal: 0.0,
                    maxVal: 1.0
                )
                liveWeight = progress * maxLiveWeight
                baseWhPerKm = clamp(
                    liveWeight * live + (1.0 - liveWeight) * hist,
                    minVal: NavigationEnergyPredictorConstants.minReasonableWhPerKm,
                    maxVal: NavigationEnergyPredictorConstants.maxReasonableWhPerKm
                )
            } else {
                liveWeight = 0.0
                baseWhPerKm = clamp(
                    hist,
                    minVal: NavigationEnergyPredictorConstants.minReasonableWhPerKm,
                    maxVal: NavigationEnergyPredictorConstants.maxReasonableWhPerKm
                )
                if isDownhillRegenSegment {
                    notices.append("当前处于下坡回充段，暂按历史基线保守估算")
                }
            }
        } else if let live = validLiveWhPerKm,
                  liveEnergy.rollingWindowKm >= NavigationEnergyPredictorConstants.minLiveWindowKmWithoutHistory {
            liveWeight = 1.0
            baseWhPerKm = clamp(
                live,
                minVal: NavigationEnergyPredictorConstants.minReasonableWhPerKm,
                maxVal: NavigationEnergyPredictorConstants.maxReasonableWhPerKm
            )
            notices.append("暂无历史基线，当前仅基于本趟实测能耗估算")
        } else {
            return unavailable(.insufficientEnergyData, baselineScope: baseline.scope, target: target)
        }

        // Step 3: Lightweight route adjustment strictly from real Amap route fields
        let routeFactor = computeRouteAdjustmentFactor(
            target: target,
            remainingKm: remKm,
            totalKm: totalKm,
            historicalAvgSpeedKmh: baseline.historicalAvgSpeedKmh,
            liveWeight: liveWeight
        )
        let effectiveWh = clamp(
            baseWhPerKm * routeFactor,
            minVal: NavigationEnergyPredictorConstants.minReasonableWhPerKm,
            maxVal: NavigationEnergyPredictorConstants.maxReasonableWhPerKm
        )

        // Step 4: Confidence classification
        let confidence: NavigationEnergyConfidence
        if resolvedBat.source != .vehicleBleSoc
            && baseline.isReliable
            && liveWeight >= 0.30 {
            confidence = .high
        } else if resolvedBat.source != .vehicleBleSoc && baseline.isReliable {
            confidence = .medium
            notices.append("按同电池历史能耗估算，行驶后将自动修正")
        } else if !hasHist && liveWeight >= 1.0 && resolvedBat.source != .vehicleBleSoc {
            confidence = .medium
        } else if resolvedBat.source == .vehicleBleSoc && (baseline.isReliable || liveWeight >= 0.5) {
            confidence = .medium
            notices.append("当前使用原车 BLE 电量，连接彦阳 BMS 可提升精度")
        } else {
            confidence = .low
            if baseline.scope == .allTripsFallback {
                notices.append("当前电池还没有行程记录，暂用其他电池的历史能耗估算")
            } else if baseline.isWeak {
                notices.append("历史里程较短，预计到达电量的误差可能较大")
            } else {
                notices.append("可用行程较少，预计电量可能波动较大")
            }
        }
        notices.append("未计入未知坡度与逆风影响")

        // Step 5: One-way arrival & uncertainty band
        let oneWayConsumeWh = remKm * effectiveWh
        let arrivalWh = resolvedBat.remainingWh - oneWayConsumeWh
        let rawArrivalSoc = (arrivalWh / resolvedBat.packWh) * 100.0
        let arrivalSoc = min(resolvedBat.currentSoc, max(-99.0, rawArrivalSoc))
        let canReach = arrivalWh >= 0.0
        let shortfallWh: Double? = canReach ? nil : abs(arrivalWh)
        let shortfallKm: Double? = shortfallWh.map { $0 / effectiveWh }

        let histHalfSpread: Double = {
            if let p25 = baseline.p25WhPerKm, let p75 = baseline.p75WhPerKm,
               let w = baseline.weightedWhPerKm, w > 0.1, p75 >= p25 {
                return clamp((p75 - p25) / (2.0 * w), minVal: 0.06, maxVal: 0.25)
            }
            return 0.12
        }()
        let halfBandRatio: Double
        switch confidence {
        case .high:
            halfBandRatio = max(0.06, histHalfSpread * (1.0 - 0.4 * liveWeight))
        case .medium:
            halfBandRatio = max(0.12, histHalfSpread)
        case .low:
            halfBandRatio = 0.20
        }

        let highConsumeWh = remKm * effectiveWh * (1.0 + halfBandRatio)
        let lowConsumeWh = remKm * effectiveWh * max(0.5, 1.0 - halfBandRatio)
        let arrivalSocLow = min(resolvedBat.currentSoc, max(-99.0, ((resolvedBat.remainingWh - highConsumeWh) / resolvedBat.packWh) * 100.0))
        let arrivalSocHigh = min(resolvedBat.currentSoc, max(-99.0, ((resolvedBat.remainingWh - lowConsumeWh) / resolvedBat.packWh) * 100.0))

        // Step 6: Round-trip estimate (NAV-04 / NAV-10: only treat as rerouted once a reroute has ACTUALLY succeeded (`target.hasRerouted`);
        // in-flight `.isRerouting` before success never prematurely flips to rerouted estimation).
        let lockedInitialKm: Double? = {
            if let initM = target.initialRouteTotalDistanceMeters, initM.isFinite, initM > 0 {
                return initM / 1000.0
            }
            return nil
        }()
        let didReroute = target.hasRerouted
        let roundTripMode: NavigationRoundTripMode
        let roundTripKm: Double
        let rtConsumeWh: Double?
        let rtArrivalWh: Double?
        let rtArrivalSoc: Double?
        let canCompleteRT: Bool
        let estimatedByDoubleRemaining: Bool
        let roundTripNotice: String?

        if !target.isNavigating {
            // Route planning: return leg equals planned route distance
            roundTripMode = .exactInitialRoute
            roundTripKm = 2.0 * remKm
            let cWh = roundTripKm * effectiveWh
            let aWh = resolvedBat.remainingWh - cWh
            rtConsumeWh = cWh
            rtArrivalWh = aWh
            rtArrivalSoc = min(resolvedBat.currentSoc, max(-99.0, (aWh / resolvedBat.packWh) * 100.0))
            canCompleteRT = aWh >= 0.0
            estimatedByDoubleRemaining = false
            roundTripNotice = nil
        } else if didReroute {
            if let origKm = lockedInitialKm {
                // Rerouted, but we retained the locked initial departure -> destination baseline as return estimate
                roundTripMode = .reroutedOriginalBaselineEstimate
                roundTripKm = remKm + origKm
                let cWh = roundTripKm * effectiveWh
                let aWh = resolvedBat.remainingWh - cWh
                rtConsumeWh = cWh
                rtArrivalWh = aWh
                rtArrivalSoc = min(resolvedBat.currentSoc, max(-99.0, (aWh / resolvedBat.packWh) * 100.0))
                canCompleteRT = aWh >= 0.0
                estimatedByDoubleRemaining = false
                roundTripNotice = "已重新规划去程，返程电量仍按原出发路线估算"
                notices.append("已重新规划去程，返程电量仍按原出发路线估算")
            } else {
                // Rerouted without locked original departure baseline -> degrade cleanly rather than doubling remaining distance
                roundTripMode = .unavailableAfterReroute
                roundTripKm = 0.0
                rtConsumeWh = nil
                rtArrivalWh = nil
                rtArrivalSoc = nil
                canCompleteRT = false
                estimatedByDoubleRemaining = false
                roundTripNotice = "偏航重算后缺少原始出发路线基准，暂不提供往返电量预测"
                notices.append("偏航重算后缺少原始出发路线基准，暂不提供往返电量预测")
            }
        } else if let baseKm = lockedInitialKm ?? totalKm, baseKm >= remKm {
            roundTripMode = .exactInitialRoute
            roundTripKm = remKm + baseKm
            let cWh = roundTripKm * effectiveWh
            let aWh = resolvedBat.remainingWh - cWh
            rtConsumeWh = cWh
            rtArrivalWh = aWh
            rtArrivalSoc = min(resolvedBat.currentSoc, max(-99.0, (aWh / resolvedBat.packWh) * 100.0))
            canCompleteRT = aWh >= 0.0
            estimatedByDoubleRemaining = false
            roundTripNotice = nil
        } else {
            // Missing initial total route distance -> degrade cleanly without fabricating 2x remaining precision
            roundTripMode = .unavailable
            roundTripKm = 0.0
            rtConsumeWh = nil
            rtArrivalWh = nil
            rtArrivalSoc = nil
            canCompleteRT = false
            estimatedByDoubleRemaining = false
            roundTripNotice = "缺少完整路线总里程基准，暂不提供往返电量预测"
        }

        return NavigationEnergyPrediction(
            isAvailable: true,
            isArrived: false,
            unavailableReason: nil,
            confidence: confidence,
            batterySource: resolvedBat.source,
            baselineScope: baseline.scope,
            currentSocPercent: resolvedBat.currentSoc,
            currentRemainingWh: resolvedBat.remainingWh,
            packTotalWh: resolvedBat.packWh,
            effectiveWhPerKm: effectiveWh,
            liveBlendWeight: liveWeight,
            routeAdjustmentFactor: routeFactor,
            remainingDistanceKm: remKm,
            estimatedConsumptionWh: oneWayConsumeWh,
            arrivalSocPercent: arrivalSoc,
            arrivalSocLowPercent: arrivalSocLow,
            arrivalSocHighPercent: arrivalSocHigh,
            arrivalRemainingWh: arrivalWh,
            canReachDestination: canReach,
            shortfallWh: shortfallWh,
            shortfallKm: shortfallKm,
            roundTripDistanceKm: roundTripKm,
            roundTripEstimatedConsumptionWh: rtConsumeWh,
            roundTripArrivalSocPercent: rtArrivalSoc,
            roundTripArrivalRemainingWh: rtArrivalWh,
            canCompleteRoundTrip: canCompleteRT,
            roundTripEstimatedByDoubleRemaining: estimatedByDoubleRemaining,
            roundTripMode: roundTripMode,
            roundTripNotice: roundTripNotice,
            notices: notices
        )
    }

    // MARK: - Shared Effective Battery Source Resolution (NAV-09)

    public struct ResolvedBatteryEnergy: Equatable, Sendable {
        public let source: NavigationEnergyBatterySource
        public let currentSoc: Double
        public let remainingWh: Double
        public let packWh: Double
    }

    /// Single shared source-of-truth resolver used by BOTH `NavigationEnergyPredictor.predict` and
    /// `NavigationEnergyOverlayState` cache identity so overlay cache keys always reflect the actual active energy source.
    public static func resolveEffectiveBatteryEnergy(_ b: LiveBatteryEnergyInput) -> ResolvedBatteryEnergy? {
        resolveBatteryEnergy(b)
    }

    /// Canonical cache tag for the actual resolved energy source (distinguishes BMS Ah / BMS SOC / Vehicle BLE / unavailable + device UUID).
    public static func resolvedBatterySourceCacheKey(_ b: LiveBatteryEnergyInput) -> String {
        guard !b.isDemoOrPreview, let resolved = resolveBatteryEnergy(b) else {
            return "unavailable|\(b.activeDeviceUUID ?? "none")"
        }
        return "\(resolved.source.rawValue)|\(b.activeDeviceUUID ?? "none")|\(Int(resolved.packWh.rounded()))"
    }

    // MARK: - Private Helpers

    private static func hasAnyLiveSocOrAh(_ b: LiveBatteryEnergyInput) -> Bool {
        if b.bmsConnected && b.bmsIsFresh {
            if let rem = b.bmsRemainingAh, rem.isFinite, rem >= 0 { return true }
            if let soc = b.bmsSocPercent, soc >= 0, soc <= 100 { return true }
        }
        if b.vehicleBleConnected, let vSoc = b.vehicleSocPercent, vSoc >= 0, vSoc <= 100 {
            return true
        }
        return false
    }

    /// Detects mutually contradictory BMS SOC vs remainingAh snapshots (e.g. 0% SOC paired with positive Ah
    /// or >25% divergence between Ah/designAh and SOC), preventing contaminated energy predictions (NAV-11 / NAV-13).
    private static func isContradictoryBMSSocAndAh(_ b: LiveBatteryEnergyInput) -> Bool {
        guard b.bmsConnected && b.bmsIsFresh,
              let remAh = b.bmsRemainingAh, remAh.isFinite, remAh >= 0,
              let bmsSoc = b.bmsSocPercent, bmsSoc >= 0, bmsSoc <= 100 else {
            return false
        }
        // NAV-13: Fresh 0% BMS SOC paired with any positive remainingAh (even <=5% of designAh, e.g. 2Ah/50Ah)
        // is mutually contradictory and MUST NOT enter the Ah-priority branch to produce optimistic Wh.
        if bmsSoc == 0 && remAh > 1e-6 { return true }
        guard let designAh = b.bmsDesignAh, designAh.isFinite, designAh > 1.0 else {
            return false
        }
        if remAh == 0 && bmsSoc > 5 { return true }
        let ahSoc = (remAh / designAh) * 100.0
        return abs(ahSoc - Double(bmsSoc)) > 25.0
    }

    private static func resolveBatteryEnergy(_ b: LiveBatteryEnergyInput) -> ResolvedBatteryEnergy? {
        // NAV-11 / NAV-13: Reject contradictory BMS SOC vs Ah pairs rather than fabricating an arrival SOC.
        if isContradictoryBMSSocAndAh(b) {
            return nil
        }

        // NAV-13: Fresh valid BMS SOC == 0% MUST be handled conservatively BEFORE nominalV lookup
        // and BEFORE remainingAh priority, and MUST NEVER fall back to optimistic vehicle BLE SOC.
        if b.bmsConnected && b.bmsIsFresh,
           let bmsSoc = b.bmsSocPercent, bmsSoc == 0 {
            if let remAh = b.bmsRemainingAh, remAh.isFinite, remAh > 1e-6 {
                return nil
            }
            let bmsConfirmedWh = b.bmsConfirmedProfilePackWh ?? (b.vehicleConfirmedProfilePackWh == nil ? b.confirmedProfilePackWh : nil)
            if let nominalV = b.bmsNominalVoltageV, nominalV.isFinite, nominalV >= 24.0, nominalV <= 120.0,
               let designAh = b.bmsDesignAh, designAh.isFinite, designAh > 1.0 {
                let packWh = designAh * nominalV
                return ResolvedBatteryEnergy(
                    source: (b.bmsRemainingAh == 0.0) ? .yanyangBMSAh : .yanyangBMSSoc,
                    currentSoc: 0.0,
                    remainingWh: 0.0,
                    packWh: packWh
                )
            }
            if let conf = bmsConfirmedWh, conf.isFinite, conf >= 100.0 {
                return ResolvedBatteryEnergy(
                    source: .yanyangBMSSoc,
                    currentSoc: 0.0,
                    remainingWh: 0.0,
                    packWh: conf
                )
            }
            return nil
        }

        // Priority 1: Fresh Yanyang BMS remainingAh + designAh + nominalV
        if b.bmsConnected && b.bmsIsFresh,
           let nominalV = b.bmsNominalVoltageV, nominalV.isFinite, nominalV >= 24.0, nominalV <= 120.0 {
            if let remAh = b.bmsRemainingAh, remAh.isFinite, remAh >= 0,
               let designAh = b.bmsDesignAh, designAh.isFinite, designAh > 1.0 {
                let packWh = designAh * nominalV
                let remWh = min(packWh, remAh * nominalV)
                let soc: Double
                if let bmsSoc = b.bmsSocPercent, bmsSoc >= 0, bmsSoc <= 100 {
                    soc = Double(bmsSoc)
                } else {
                    soc = clamp((remAh / designAh) * 100.0, minVal: 0.0, maxVal: 100.0)
                }
                return ResolvedBatteryEnergy(
                    source: .yanyangBMSAh,
                    currentSoc: soc,
                    remainingWh: remWh,
                    packWh: packWh
                )
            }

            // Priority 2: Fresh Yanyang BMS SOC + (designAh * nominalV OR BMS-channel user-confirmed packWh)
            if let bmsSoc = b.bmsSocPercent, bmsSoc >= 0, bmsSoc <= 100 {
                let bmsConfirmedWh = b.bmsConfirmedProfilePackWh ?? (b.vehicleConfirmedProfilePackWh == nil ? b.confirmedProfilePackWh : nil)
                let packWh: Double? = {
                    if let designAh = b.bmsDesignAh, designAh.isFinite, designAh > 1.0 {
                        return designAh * nominalV
                    }
                    if let conf = bmsConfirmedWh, conf.isFinite, conf >= 100.0 {
                        return conf
                    }
                    return nil
                }()
                if let packWh {
                    let soc = Double(bmsSoc)
                    return ResolvedBatteryEnergy(
                        source: .yanyangBMSSoc,
                        currentSoc: soc,
                        remainingWh: (soc / 100.0) * packWh,
                        packWh: packWh
                    )
                }
                // NAV-11B: Valid 0% BMS SOC without known pack capacity MUST degrade conservatively
                // instead of falling back to an optimistic vehicle BLE SOC reading.
                if bmsSoc == 0 {
                    return nil
                }
            }
        }

        // Priority 3: Vehicle BLE SOC + vehicle-BLE-channel user-confirmed packWh (strictly no BMS or global fallback)
        let vehicleConfirmedWh = b.vehicleConfirmedProfilePackWh ?? (b.bmsConfirmedProfilePackWh == nil ? b.confirmedProfilePackWh : nil)
        if b.vehicleBleConnected,
           let vSoc = b.vehicleSocPercent, vSoc >= 0, vSoc <= 100,
           let packWh = vehicleConfirmedWh, packWh.isFinite, packWh >= 100.0 {
            let soc = Double(vSoc)
            return ResolvedBatteryEnergy(
                source: .vehicleBleSoc,
                currentSoc: soc,
                remainingWh: (soc / 100.0) * packWh,
                packWh: packWh
            )
        }

        return nil
    }

    private static func computeRouteAdjustmentFactor(
        target: NavigationRouteEnergyTarget,
        remainingKm: Double,
        totalKm: Double?,
        historicalAvgSpeedKmh: Double?,
        liveWeight: Double
    ) -> Double {
        let routeWeight = max(0.0, 1.0 - liveWeight)
        guard routeWeight > 0.01 else { return 1.0 }

        var kLight = 1.0
        if let lights = target.trafficLightsCount, lights > 0 {
            let refKm = max(0.5, totalKm ?? remainingKm)
            let density = Double(lights) / refKm
            if density > NavigationEnergyPredictorConstants.highTrafficLightDensityPerKm {
                let extra = min(0.08, (density - NavigationEnergyPredictorConstants.highTrafficLightDensityPerKm) * 0.03)
                kLight = 1.0 + extra * routeWeight
            }
        }

        var kSpeed = 1.0
        if let durSec = target.remainingDurationSeconds, durSec.isFinite, durSec >= 60.0,
           let histSpd = historicalAvgSpeedKmh, histSpd.isFinite, histSpd >= 5.0 {
            let routeSpd = clamp(remainingKm / (durSec / 3600.0), minVal: 5.0, maxVal: 80.0)
            let delta = routeSpd - histSpd
            if delta > NavigationEnergyPredictorConstants.highSpeedDeltaThresholdKmh {
                let extra = min(0.12, (delta - NavigationEnergyPredictorConstants.highSpeedDeltaThresholdKmh) * 0.008)
                kSpeed = 1.0 + extra * routeWeight
            }
        }

        return clamp(
            kLight * kSpeed,
            minVal: NavigationEnergyPredictorConstants.routeFactorMin,
            maxVal: NavigationEnergyPredictorConstants.routeFactorMax
        )
    }

    private static func unavailable(
        _ reason: NavigationEnergyUnavailableReason,
        baselineScope: NavigationEnergyBaselineScope,
        target: NavigationRouteEnergyTarget
    ) -> NavigationEnergyPrediction {
        let remKm = target.remainingDistanceMeters.isFinite ? max(0.0, target.remainingDistanceMeters / 1000.0) : 0.0
        return NavigationEnergyPrediction(
            isAvailable: false,
            isArrived: false,
            unavailableReason: reason,
            confidence: nil,
            batterySource: nil,
            baselineScope: baselineScope,
            currentSocPercent: nil,
            currentRemainingWh: nil,
            packTotalWh: nil,
            effectiveWhPerKm: nil,
            liveBlendWeight: 0.0,
            routeAdjustmentFactor: 1.0,
            remainingDistanceKm: remKm,
            estimatedConsumptionWh: nil,
            arrivalSocPercent: nil,
            arrivalSocLowPercent: nil,
            arrivalSocHighPercent: nil,
            arrivalRemainingWh: nil,
            canReachDestination: false,
            shortfallWh: nil,
            shortfallKm: nil,
            roundTripDistanceKm: 0.0,
            roundTripEstimatedConsumptionWh: nil,
            roundTripArrivalSocPercent: nil,
            roundTripArrivalRemainingWh: nil,
            canCompleteRoundTrip: false,
            roundTripEstimatedByDoubleRemaining: false,
            roundTripMode: .unavailable,
            roundTripNotice: nil,
            notices: [reason.userMessage]
        )
    }

    private static func clamp(_ value: Double, minVal: Double, maxVal: Double) -> Double {
        min(maxVal, max(minVal, value))
    }
}

// MARK: - Navigation Prediction Smoother (Throttle + Hysteresis + Reroute Reset)

public struct NavigationEnergyPredictionSmoother: Sendable, Equatable {
    private var lastRouteKey: String?
    private var lastUpdateUptimeSec: TimeInterval?
    private var lastRemainingMeters: Double?
    private var lastPrediction: NavigationEnergyPrediction?

    public init() {}

    public mutating func reset() {
        lastRouteKey = nil
        lastUpdateUptimeSec = nil
        lastRemainingMeters = nil
        lastPrediction = nil
    }

    /// Evaluates or returns the stabilized prediction, resetting immediately on reroute, arrival, or route change.
    public mutating func update(
        routeKey: String,
        uptimeSec: TimeInterval,
        battery: LiveBatteryEnergyInput,
        liveEnergy: LiveEnergyConsumptionInput,
        baseline: HistoricalEnergyBaseline,
        target: NavigationRouteEnergyTarget
    ) -> NavigationEnergyPrediction {
        if target.isRerouting || target.isArrived || routeKey != lastRouteKey {
            reset()
        }

        if let cached = lastPrediction,
           let prevUptime = lastUpdateUptimeSec,
           let prevRem = lastRemainingMeters,
           !target.isRerouting,
           !target.isArrived {
            let dt = uptimeSec - prevUptime
            let distDelta = abs(prevRem - target.remainingDistanceMeters)
            if dt >= 0 && dt < NavigationEnergyPredictorConstants.minRefreshIntervalSec
                && distDelta < NavigationEnergyPredictorConstants.minRefreshDistanceDeltaMeters {
                return cached
            }
        }

        let fresh = NavigationEnergyPredictor.predict(
            battery: battery,
            liveEnergy: liveEnergy,
            baseline: baseline,
            target: target
        )

        // Apply 1% SOC display hysteresis when both cached and fresh are available on the same route.
        let stabilized: NavigationEnergyPrediction
        if let cached = lastPrediction,
           cached.isAvailable,
           fresh.isAvailable,
           !fresh.isArrived,
           let prevSoc = cached.arrivalSocPercent,
           let nextSoc = fresh.arrivalSocPercent,
           cached.canReachDestination == fresh.canReachDestination,
           abs(nextSoc - prevSoc) < NavigationEnergyPredictorConstants.socDisplayHysteresisPercent {
            stabilized = NavigationEnergyPrediction(
                isAvailable: fresh.isAvailable,
                isArrived: fresh.isArrived,
                unavailableReason: fresh.unavailableReason,
                confidence: fresh.confidence,
                batterySource: fresh.batterySource,
                baselineScope: fresh.baselineScope,
                currentSocPercent: fresh.currentSocPercent,
                currentRemainingWh: fresh.currentRemainingWh,
                packTotalWh: fresh.packTotalWh,
                effectiveWhPerKm: fresh.effectiveWhPerKm,
                liveBlendWeight: fresh.liveBlendWeight,
                routeAdjustmentFactor: fresh.routeAdjustmentFactor,
                remainingDistanceKm: fresh.remainingDistanceKm,
                estimatedConsumptionWh: fresh.estimatedConsumptionWh,
                arrivalSocPercent: prevSoc,
                arrivalSocLowPercent: fresh.arrivalSocLowPercent,
                arrivalSocHighPercent: fresh.arrivalSocHighPercent,
                arrivalRemainingWh: fresh.arrivalRemainingWh,
                canReachDestination: fresh.canReachDestination,
                shortfallWh: fresh.shortfallWh,
                shortfallKm: fresh.shortfallKm,
                roundTripDistanceKm: fresh.roundTripDistanceKm,
                roundTripEstimatedConsumptionWh: fresh.roundTripEstimatedConsumptionWh,
                roundTripArrivalSocPercent: fresh.roundTripArrivalSocPercent,
                roundTripArrivalRemainingWh: fresh.roundTripArrivalRemainingWh,
                canCompleteRoundTrip: fresh.canCompleteRoundTrip,
                roundTripEstimatedByDoubleRemaining: fresh.roundTripEstimatedByDoubleRemaining,
                roundTripMode: fresh.roundTripMode,
                roundTripNotice: fresh.roundTripNotice,
                notices: fresh.notices
            )
        } else {
            stabilized = fresh
        }

        lastRouteKey = routeKey
        lastUpdateUptimeSec = uptimeSec
        lastRemainingMeters = target.remainingDistanceMeters
        lastPrediction = stabilized
        return stabilized
    }
}
