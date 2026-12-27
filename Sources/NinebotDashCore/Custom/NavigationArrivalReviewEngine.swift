// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

import Foundation

// MARK: - Arrival SOC Prediction Review Models

public enum NavigationArrivalOutcomeKind: String, Codable, Equatable, Sendable {
    case arrived
    case cancelled
    case destinationChanged
    case appRestarted
    case expired
}

public enum NavigationArrivalInvalidationReason: String, Codable, Equatable, Sendable, CaseIterable {
    case navigationAborted = "navigation_aborted"
    case destinationChanged = "destination_changed"
    case rerouted = "rerouted"
    case midTripCharging = "mid_trip_charging"
    case batterySwapped = "battery_swapped"
    case socStaleOrUnavailable = "soc_stale_or_unavailable"
    case bmsDisconnected = "bms_disconnected"
    case appRestarted = "app_restarted"
    case lateInitialPrediction = "late_initial_prediction"
    case demoOrSimulatedMode = "demo_or_simulated_mode"
    case insufficientRouteDistance = "insufficient_route_distance"
    case missingInitialPrediction = "missing_initial_prediction"

    public var displayName: String {
        switch self {
        case .navigationAborted: return "中途取消导航"
        case .destinationChanged: return "途中更换目的地"
        case .rerouted: return "途中偏航重算"
        case .midTripCharging: return "途中存在充电行为"
        case .batterySwapped: return "途中更换电池"
        case .socStaleOrUnavailable: return "SOC 过期或缺失"
        case .bmsDisconnected: return "BMS 断连"
        case .appRestarted: return "导航途中应用重启"
        case .lateInitialPrediction: return "首次预测过晚（非出发预测）"
        case .demoOrSimulatedMode: return "演示/模拟模式"
        case .insufficientRouteDistance: return "导航距离过短"
        case .missingInitialPrediction: return "出发时无有效预测"
        }
    }
}

/// Immutable departure-time first valid arrival SOC prediction snapshot.
/// Once captured at departure, dynamic en-route corrections MUST NEVER overwrite this snapshot.
public struct NavigationArrivalInitialPredictionSnapshot: Codable, Equatable, Sendable {
    public let reviewId: String
    public let navSessionId: String
    public let rideSessionId: String?
    public let destinationName: String?
    public let predictedAt: TimeInterval
    public let departureSocPercent: Double
    public let predictedArrivalSocPercent: Double
    public let predictedArrivalSocLowPercent: Double
    public let predictedArrivalSocHighPercent: Double
    public let confidence: NavigationEnergyConfidence
    public let plannedRouteDistanceKm: Double
    public let estimatedConsumptionWh: Double
    public let packTotalWh: Double
    public let batterySource: NavigationEnergyBatterySource
    public let baselineScope: NavigationEnergyBaselineScope
    public let effectiveWhPerKm: Double
    public let liveBlendWeight: Double
    public let routeAdjustmentFactor: Double
    public let vehicleSnapshotName: String?
    public let batteryDeviceUUID: String?
    public let batterySnapshotLabel: String?
    public let batteryCapacityAh: Double?
    public let batteryNominalVoltageV: Double?
    /// Distance already travelled in this navigation session when the first valid prediction was captured.
    public let capturedDistanceFromStartKm: Double

    public init(
        reviewId: String = UUID().uuidString,
        navSessionId: String,
        rideSessionId: String? = nil,
        destinationName: String? = nil,
        predictedAt: TimeInterval,
        departureSocPercent: Double,
        predictedArrivalSocPercent: Double,
        predictedArrivalSocLowPercent: Double,
        predictedArrivalSocHighPercent: Double,
        confidence: NavigationEnergyConfidence,
        plannedRouteDistanceKm: Double,
        estimatedConsumptionWh: Double,
        packTotalWh: Double,
        batterySource: NavigationEnergyBatterySource,
        baselineScope: NavigationEnergyBaselineScope,
        effectiveWhPerKm: Double,
        liveBlendWeight: Double,
        routeAdjustmentFactor: Double,
        vehicleSnapshotName: String? = nil,
        batteryDeviceUUID: String? = nil,
        batterySnapshotLabel: String? = nil,
        batteryCapacityAh: Double? = nil,
        batteryNominalVoltageV: Double? = nil,
        capturedDistanceFromStartKm: Double = 0
    ) {
        self.reviewId = reviewId
        self.navSessionId = navSessionId
        self.rideSessionId = rideSessionId
        self.destinationName = destinationName
        self.predictedAt = predictedAt
        self.departureSocPercent = departureSocPercent
        self.predictedArrivalSocPercent = predictedArrivalSocPercent
        self.predictedArrivalSocLowPercent = predictedArrivalSocLowPercent
        self.predictedArrivalSocHighPercent = predictedArrivalSocHighPercent
        self.confidence = confidence
        self.plannedRouteDistanceKm = plannedRouteDistanceKm
        self.estimatedConsumptionWh = estimatedConsumptionWh
        self.packTotalWh = packTotalWh
        self.batterySource = batterySource
        self.baselineScope = baselineScope
        self.effectiveWhPerKm = effectiveWhPerKm
        self.liveBlendWeight = liveBlendWeight
        self.routeAdjustmentFactor = routeAdjustmentFactor
        self.vehicleSnapshotName = vehicleSnapshotName
        self.batteryDeviceUUID = batteryDeviceUUID
        self.batterySnapshotLabel = batterySnapshotLabel
        self.batteryCapacityAh = batteryCapacityAh
        self.batteryNominalVoltageV = batteryNominalVoltageV
        self.capturedDistanceFromStartKm = capturedDistanceFromStartKm
    }
}

public struct NavigationArrivalOutcome: Codable, Equatable, Sendable {
    public let settledAt: TimeInterval
    public let outcomeKind: NavigationArrivalOutcomeKind
    public let actualArrivalSocPercent: Double?
    public let actualDistanceKm: Double?
    public let actualConsumedWh: Double?
    public let actualRegenWh: Double?
    public let actualNetWh: Double?
    /// Signed error in percentage points: `actualArrivalSocPercent - predictedArrivalSocPercent`.
    /// Positive = arrived with MORE battery than predicted; Negative = arrived with LESS battery than predicted.
    public let errorPercentagePoints: Double?
    public let absErrorPercentagePoints: Double?
    public let withinPredictedRange: Bool?
    public let isComparable: Bool
    public let invalidationReasons: [NavigationArrivalInvalidationReason]
    public let hadReroute: Bool
    public let rerouteCount: Int
    public let bmsDisconnectedDuringNav: Bool
    public let socStaleAtArrival: Bool
    public let midTripChargingDetected: Bool
    public let batterySwappedDetected: Bool
    /// Last en-route dynamic prediction (stored strictly for reference; NEVER replaces initialSnapshot).
    public let dynamicLastPredictedArrivalSocPercent: Double?

    public init(
        settledAt: TimeInterval,
        outcomeKind: NavigationArrivalOutcomeKind,
        actualArrivalSocPercent: Double?,
        actualDistanceKm: Double?,
        actualConsumedWh: Double?,
        actualRegenWh: Double?,
        actualNetWh: Double?,
        errorPercentagePoints: Double?,
        absErrorPercentagePoints: Double?,
        withinPredictedRange: Bool?,
        isComparable: Bool,
        invalidationReasons: [NavigationArrivalInvalidationReason],
        hadReroute: Bool = false,
        rerouteCount: Int = 0,
        bmsDisconnectedDuringNav: Bool = false,
        socStaleAtArrival: Bool = false,
        midTripChargingDetected: Bool = false,
        batterySwappedDetected: Bool = false,
        dynamicLastPredictedArrivalSocPercent: Double? = nil
    ) {
        self.settledAt = settledAt
        self.outcomeKind = outcomeKind
        self.actualArrivalSocPercent = actualArrivalSocPercent
        self.actualDistanceKm = actualDistanceKm
        self.actualConsumedWh = actualConsumedWh
        self.actualRegenWh = actualRegenWh
        self.actualNetWh = actualNetWh
        self.errorPercentagePoints = errorPercentagePoints
        self.absErrorPercentagePoints = absErrorPercentagePoints
        self.withinPredictedRange = withinPredictedRange
        self.isComparable = isComparable
        self.invalidationReasons = invalidationReasons
        self.hadReroute = hadReroute
        self.rerouteCount = rerouteCount
        self.bmsDisconnectedDuringNav = bmsDisconnectedDuringNav
        self.socStaleAtArrival = socStaleAtArrival
        self.midTripChargingDetected = midTripChargingDetected
        self.batterySwappedDetected = batterySwappedDetected
        self.dynamicLastPredictedArrivalSocPercent = dynamicLastPredictedArrivalSocPercent
    }
}

public struct NavigationArrivalReviewRecord: Codable, Equatable, Sendable, Identifiable {
    public var id: String { initialSnapshot.reviewId }
    public var tripId: String?
    public let initialSnapshot: NavigationArrivalInitialPredictionSnapshot
    public let outcome: NavigationArrivalOutcome
    public let createdAt: TimeInterval
    public var updatedAt: TimeInterval

    public init(
        tripId: String? = nil,
        initialSnapshot: NavigationArrivalInitialPredictionSnapshot,
        outcome: NavigationArrivalOutcome,
        createdAt: TimeInterval,
        updatedAt: TimeInterval
    ) {
        self.tripId = tripId
        self.initialSnapshot = initialSnapshot
        self.outcome = outcome
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    /// Stable battery profile key for filtering.
    public var batteryFilterKey: String? {
        if let uuid = initialSnapshot.batteryDeviceUUID?.trimmingCharacters(in: .whitespacesAndNewlines), !uuid.isEmpty {
            return "uuid:\(uuid)"
        }
        if let label = initialSnapshot.batterySnapshotLabel?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty {
            return "label:\(label)"
        }
        if let ah = initialSnapshot.batteryCapacityAh, let v = initialSnapshot.batteryNominalVoltageV {
            return String(format: "spec:%.0fV/%.0fAh", v, ah)
        }
        return nil
    }

    public var batteryDisplayName: String {
        if let label = initialSnapshot.batterySnapshotLabel?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty {
            return label
        }
        if let ah = initialSnapshot.batteryCapacityAh, let v = initialSnapshot.batteryNominalVoltageV {
            return String(format: "%.0fV %.0fAh", v, ah)
        }
        if let uuid = initialSnapshot.batteryDeviceUUID?.trimmingCharacters(in: .whitespacesAndNewlines), !uuid.isEmpty {
            return "BMS-\(uuid.prefix(6))"
        }
        return "默认电池"
    }
}

// MARK: - Active Session Draft (For Crash / Restart Detection)

public struct ActiveNavigationArrivalSession: Codable, Equatable, Sendable {
    public let reviewId: String
    public let navSessionId: String
    public let rideSessionId: String?
    public let destinationName: String?
    public let startedAt: TimeInterval
    public let plannedRouteDistanceKm: Double
    public let startRideDistanceKm: Double
    public let startRideConsumedWh: Double
    public let startRideRegenWh: Double
    public let vehicleSnapshotName: String?
    public let initialBatteryDeviceUUID: String?
    public let initialBatterySnapshotLabel: String?
    public let initialBatteryCapacityAh: Double?
    public let initialBatteryNominalVoltageV: Double?
    public var initialSnapshot: NavigationArrivalInitialPredictionSnapshot?
    public var dynamicLastPredictedArrivalSocPercent: Double?
    public var hadReroute: Bool
    public var rerouteCount: Int
    public var minObservedSocPercent: Double?
    public var lastObservedSocPercent: Double?
    public var midTripChargingDetected: Bool
    public var batterySwappedDetected: Bool
    public var bmsDisconnectedDuringNav: Bool
    public var bmsDisconnectStartAt: TimeInterval?
    public var isDemoMode: Bool
    public var capturedLateInitialPrediction: Bool
}

// MARK: - Persistent Store

public final class NavigationArrivalReviewStore: @unchecked Sendable {
    public static let shared = NavigationArrivalReviewStore()

    private let fileSystem: TripFileSystem
    private let rootDirectory: URL
    private let lock = NSLock()
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    private var _activeSessionWriteCount: Int = 0

    /// Total number of atomic disk writes performed for `active_session.json` (useful for throttling verification).
    public var activeSessionWriteCount: Int {
        lock.withLock { _activeSessionWriteCount }
    }

    public init(
        baseDirectory: URL? = nil,
        fileSystem: TripFileSystem = DefaultTripFileSystem()
    ) {
        self.fileSystem = fileSystem
        let base = baseDirectory ?? TripRecorderStore.shared.directoryURL
        self.rootDirectory = base.appendingPathComponent("ArrivalReviews", isDirectory: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        self.encoder = enc
        self.decoder = JSONDecoder()
    }

    private var reviewsFileURL: URL {
        rootDirectory.appendingPathComponent("reviews.json")
    }

    private var activeSessionFileURL: URL {
        rootDirectory.appendingPathComponent("active_session.json")
    }

    public func loadAll() -> [NavigationArrivalReviewRecord] {
        lock.withLock {
            loadAllLocked()
        }
    }

    public func reviews(forTripId tripId: String) -> [NavigationArrivalReviewRecord] {
        lock.withLock {
            loadAllLocked()
                .filter { $0.tripId == tripId }
                .sorted { $0.initialSnapshot.predictedAt < $1.initialSnapshot.predictedAt }
        }
    }

    public func upsert(_ record: NavigationArrivalReviewRecord) {
        lock.withLock {
            var all = loadAllLocked()
            if let idx = all.firstIndex(where: { $0.id == record.id }) {
                all[idx] = record
            } else {
                all.append(record)
            }
            saveAllLocked(all)
        }
    }

    public func bindRideSession(_ rideSessionId: String, toTripId tripId: String, now: TimeInterval = Date().timeIntervalSince1970) {
        guard !rideSessionId.isEmpty, !tripId.isEmpty else { return }
        lock.withLock {
            var all = loadAllLocked()
            var changed = false
            for i in 0..<all.count {
                if all[i].tripId == nil && all[i].initialSnapshot.rideSessionId == rideSessionId {
                    all[i].tripId = tripId
                    all[i].updatedAt = now
                    changed = true
                }
            }
            if changed {
                saveAllLocked(all)
            }
        }
    }

    /// Read-only snapshot of `[reviewId: tripId]` for all reviews currently bound to any trip in `tripIds`.
    /// Throws on real I/O or JSON corruption (fail-closed) so edit transactions never silently drop review links.
    public func snapshotBindingsThrowing(forTripIds tripIds: [String]) throws -> [String: String] {
        let targetSet = Set(tripIds)
        return try lock.withLock {
            var map: [String: String] = [:]
            for rec in try loadAllThrowingLocked() {
                if let tid = rec.tripId, targetSet.contains(tid) {
                    map[rec.id] = tid
                }
            }
            return map
        }
    }

    public func snapshotBindings(forTripIds tripIds: [String]) -> [String: String] {
        (try? snapshotBindingsThrowing(forTripIds: tripIds)) ?? [:]
    }

    /// Rebinds reviews from merged source trips onto the merged trip without duplicating samples (fail-closed throwing).
    /// Returns `[reviewId: previousTripId]` for transactional undo.
    public func rebindReviewsForMergeThrowing(sourceTripIds: [String], mergedTripId: String, now: TimeInterval = Date().timeIntervalSince1970) throws -> [String: String] {
        let sourceSet = Set(sourceTripIds)
        return try lock.withLock {
            var all = try loadAllThrowingLocked()
            var backups: [String: String] = [:]
            for i in 0..<all.count {
                if let oldTid = all[i].tripId, sourceSet.contains(oldTid) {
                    backups[all[i].id] = oldTid
                    all[i].tripId = mergedTripId
                    all[i].updatedAt = now
                }
            }
            if !backups.isEmpty {
                try saveAllThrowingLocked(all)
            }
            return backups
        }
    }

    public func rebindReviewsForMerge(sourceTripIds: [String], mergedTripId: String, now: TimeInterval = Date().timeIntervalSince1970) -> [String: String] {
        (try? rebindReviewsForMergeThrowing(sourceTripIds: sourceTripIds, mergedTripId: mergedTripId, now: now)) ?? [:]
    }

    /// Rebinds reviews from a split source trip onto either `firstTripId` or `secondTripId` (fail-closed throwing).
    public func rebindReviewsForSplitThrowing(
        sourceTripId: String,
        firstTripId: String,
        secondTripId: String,
        splitTimestamp: TimeInterval,
        now: TimeInterval = Date().timeIntervalSince1970
    ) throws -> [String: String] {
        try lock.withLock {
            var all = try loadAllThrowingLocked()
            var backups: [String: String] = [:]
            for i in 0..<all.count {
                if all[i].tripId == sourceTripId {
                    backups[all[i].id] = sourceTripId
                    all[i].tripId = (all[i].initialSnapshot.predictedAt <= splitTimestamp) ? firstTripId : secondTripId
                    all[i].updatedAt = now
                }
            }
            if !backups.isEmpty {
                try saveAllThrowingLocked(all)
            }
            return backups
        }
    }

    public func rebindReviewsForSplit(
        sourceTripId: String,
        firstTripId: String,
        secondTripId: String,
        splitTimestamp: TimeInterval,
        now: TimeInterval = Date().timeIntervalSince1970
    ) -> [String: String] {
        (try? rebindReviewsForSplitThrowing(
            sourceTripId: sourceTripId,
            firstTripId: firstTripId,
            secondTripId: secondTripId,
            splitTimestamp: splitTimestamp,
            now: now
        )) ?? [:]
    }

    /// Restores `tripId` bindings from a transaction backup during rollback/undo (fail-closed throwing).
    public func restoreReviewBindingsThrowing(_ originalTripIdByReviewId: [String: String], now: TimeInterval = Date().timeIntervalSince1970) throws {
        try remapReviewBindingsThrowing(originalTripIdByReviewId, toRestoredTripIdMap: [:], now: now)
    }

    public func restoreReviewBindings(_ originalTripIdByReviewId: [String: String], now: TimeInterval = Date().timeIntervalSince1970) {
        try? restoreReviewBindingsThrowing(originalTripIdByReviewId, now: now)
    }

    /// Remaps reviews using `originalTripIdByReviewId`, redirecting each original trip ID through
    /// `toRestoredTripIdMap` (fail-closed throwing).
    public func remapReviewBindingsThrowing(
        _ originalTripIdByReviewId: [String: String],
        toRestoredTripIdMap: [String: String],
        now: TimeInterval = Date().timeIntervalSince1970
    ) throws {
        guard !originalTripIdByReviewId.isEmpty else { return }
        try lock.withLock {
            var all = try loadAllThrowingLocked()
            var changed = false
            for i in 0..<all.count {
                if let orig = originalTripIdByReviewId[all[i].id] {
                    let targetId = toRestoredTripIdMap[orig] ?? orig
                    if all[i].tripId != targetId {
                        all[i].tripId = targetId
                        all[i].updatedAt = now
                        changed = true
                    }
                }
            }
            if changed {
                try saveAllThrowingLocked(all)
            }
        }
    }

    public func remapReviewBindings(
        _ originalTripIdByReviewId: [String: String],
        toRestoredTripIdMap: [String: String],
        now: TimeInterval = Date().timeIntervalSince1970
    ) {
        try? remapReviewBindingsThrowing(originalTripIdByReviewId, toRestoredTripIdMap: toRestoredTripIdMap, now: now)
    }

    /// Creates `TripEditReviewBindingHooks` to wire directly into `TripEditTransactionCoordinator`
    /// with strict fail-closed error propagation on read/write failures.
    public func makeTripEditBindingHooks() -> TripEditReviewBindingHooks {
        TripEditReviewBindingHooks(
            snapshotBindings: { [weak self] sourceIds in
                guard let self else { return [:] }
                return try self.snapshotBindingsThrowing(forTripIds: sourceIds)
            },
            rebindForMerge: { [weak self] sourceIds, mergedId in
                guard let self else { return [:] }
                return try self.rebindReviewsForMergeThrowing(sourceTripIds: sourceIds, mergedTripId: mergedId)
            },
            rebindForSplit: { [weak self] sourceId, firstId, secondId, splitTs in
                guard let self else { return [:] }
                return try self.rebindReviewsForSplitThrowing(
                    sourceTripId: sourceId,
                    firstTripId: firstId,
                    secondTripId: secondId,
                    splitTimestamp: splitTs
                )
            },
            restoreBindings: { [weak self] backups in
                guard let self else { return }
                try self.restoreReviewBindingsThrowing(backups)
            },
            remapBindings: { [weak self] backups, restoredIdMap in
                guard let self else { return }
                try self.remapReviewBindingsThrowing(backups, toRestoredTripIdMap: restoredIdMap)
            }
        )
    }

    // Active session persistence (for app-restart detection)
    public func saveActiveSession(_ session: ActiveNavigationArrivalSession?) {
        lock.withLock {
            do {
                if let session {
                    try fileSystem.createDirectory(at: rootDirectory, fileProtection: true)
                    let data = try encoder.encode(session)
                    try fileSystem.writeAtomic(data, to: activeSessionFileURL, fileProtection: true)
                    _activeSessionWriteCount += 1
                } else {
                    if fileSystem.fileExists(at: activeSessionFileURL) {
                        try fileSystem.removeItem(at: activeSessionFileURL)
                    }
                }
            } catch {
                // Best-effort for active crash marker
            }
        }
    }

    public func loadActiveSession() -> ActiveNavigationArrivalSession? {
        lock.withLock {
            guard let data = try? fileSystem.readData(from: activeSessionFileURL) else { return nil }
            return try? decoder.decode(ActiveNavigationArrivalSession.self, from: data)
        }
    }

    private func loadAllThrowingLocked() throws -> [NavigationArrivalReviewRecord] {
        do {
            let data = try fileSystem.readData(from: reviewsFileURL)
            return try decoder.decode([NavigationArrivalReviewRecord].self, from: data)
        } catch {
            if TripPersistenceError.isFileNotFoundError(error) {
                return []
            }
            throw error
        }
    }

    private func loadAllLocked() -> [NavigationArrivalReviewRecord] {
        (try? loadAllThrowingLocked()) ?? []
    }

    private func saveAllThrowingLocked(_ records: [NavigationArrivalReviewRecord]) throws {
        try fileSystem.createDirectory(at: rootDirectory, fileProtection: true)
        let data = try encoder.encode(records)
        try fileSystem.writeAtomic(data, to: reviewsFileURL, fileProtection: true)
    }

    private func saveAllLocked(_ records: [NavigationArrivalReviewRecord]) {
        try? saveAllThrowingLocked(records)
    }
}

// MARK: - Review Lifecycle Coordinator

public final class NavigationArrivalReviewCoordinator: @unchecked Sendable {
    public static let shared = NavigationArrivalReviewCoordinator(store: .shared)

    public static let minComparableRouteDistanceKm: Double = 0.3
    public static let lateCaptureMaxFraction: Double = 0.20
    public static let lateCaptureMinGraceKm: Double = 0.30
    public static let midTripChargeSocRiseThreshold: Double = 3.5
    public static let batterySwapSocJumpThreshold: Double = 12.0
    public static let bmsLongDisconnectThresholdSec: TimeInterval = 60.0
    /// Routine dynamic updates (non-critical state) are throttled to at most 1 disk write per 30s.
    public static let activeSessionPersistIntervalSec: TimeInterval = 30.0

    public let store: NavigationArrivalReviewStore
    private let lock = NSLock()
    private var activeSession: ActiveNavigationArrivalSession?
    private var lastActiveSessionPersistedAt: TimeInterval?

    public init(store: NavigationArrivalReviewStore = NavigationArrivalReviewStore()) {
        self.store = store
    }

    public var currentActiveSession: ActiveNavigationArrivalSession? {
        lock.withLock { activeSession }
    }

    /// Detects any unfinished navigation session left over from a previous process crash/restart
    /// and settles it as `.appRestarted` (non-comparable) so it never contaminates accuracy stats.
    @discardableResult
    public func recoverAfterAppRestart(now: TimeInterval = Date().timeIntervalSince1970) -> NavigationArrivalReviewRecord? {
        lock.withLock {
            guard activeSession == nil, let persisted = store.loadActiveSession() else {
                return nil
            }
            let record = settleLocked(
                session: persisted,
                outcomeKind: .appRestarted,
                extraReasons: [.appRestarted],
                actualSoc: nil,
                actualDistanceKm: nil,
                actualConsumedWh: nil,
                actualRegenWh: nil,
                socStaleAtArrival: true,
                now: now
            )
            store.saveActiveSession(nil)
            return record
        }
    }

    /// Starts tracking a new navigation session. If another navigation session was already active,
    /// settles the previous one as `.destinationChanged` (non-comparable).
    public func beginNavigation(
        navSessionId: String,
        rideSessionId: String?,
        destinationName: String?,
        plannedRouteDistanceKm: Double,
        currentRideDistanceKm: Double,
        currentConsumedWh: Double,
        currentRegenWh: Double,
        vehicleSnapshotName: String?,
        batteryDeviceUUID: String?,
        batterySnapshotLabel: String?,
        batteryCapacityAh: Double?,
        batteryNominalVoltageV: Double?,
        isDemoMode: Bool,
        now: TimeInterval = Date().timeIntervalSince1970
    ) {
        lock.withLock {
            if let existing = activeSession, existing.navSessionId != navSessionId {
                _ = settleLocked(
                    session: existing,
                    outcomeKind: .destinationChanged,
                    extraReasons: [.destinationChanged],
                    actualSoc: existing.lastObservedSocPercent,
                    actualDistanceKm: nil,
                    actualConsumedWh: nil,
                    actualRegenWh: nil,
                    socStaleAtArrival: false,
                    now: now
                )
            }

            let session = ActiveNavigationArrivalSession(
                reviewId: UUID().uuidString,
                navSessionId: navSessionId,
                rideSessionId: rideSessionId,
                destinationName: destinationName,
                startedAt: now,
                plannedRouteDistanceKm: max(0.0, plannedRouteDistanceKm.isFinite ? plannedRouteDistanceKm : 0.0),
                startRideDistanceKm: max(0.0, currentRideDistanceKm.isFinite ? currentRideDistanceKm : 0.0),
                startRideConsumedWh: max(0.0, currentConsumedWh.isFinite ? currentConsumedWh : 0.0),
                startRideRegenWh: max(0.0, currentRegenWh.isFinite ? currentRegenWh : 0.0),
                vehicleSnapshotName: vehicleSnapshotName,
                initialBatteryDeviceUUID: batteryDeviceUUID,
                initialBatterySnapshotLabel: batterySnapshotLabel,
                initialBatteryCapacityAh: batteryCapacityAh,
                initialBatteryNominalVoltageV: batteryNominalVoltageV,
                initialSnapshot: nil,
                dynamicLastPredictedArrivalSocPercent: nil,
                hadReroute: false,
                rerouteCount: 0,
                minObservedSocPercent: nil,
                lastObservedSocPercent: nil,
                midTripChargingDetected: false,
                batterySwappedDetected: false,
                bmsDisconnectedDuringNav: false,
                bmsDisconnectStartAt: nil,
                isDemoMode: isDemoMode,
                capturedLateInitialPrediction: false
            )
            activeSession = session
            lastActiveSessionPersistedAt = now
            store.saveActiveSession(session)
        }
    }

    /// Observes a prediction tick & live telemetry during active navigation.
    /// Captures the FIRST valid departure prediction ONCE and NEVER overwrites it with later dynamic predictions.
    /// Critical state changes persist immediately; routine dynamic updates are throttled to avoid high-frequency disk I/O.
    public func observePredictionAndTelemetry(
        navSessionId: String,
        prediction: NavigationEnergyPrediction?,
        batteryInput: LiveBatteryEnergyInput,
        currentRideDistanceKm: Double,
        currentSpeedKmh: Double,
        bmsConnected: Bool,
        isDemoMode: Bool,
        now: TimeInterval = Date().timeIntervalSince1970
    ) {
        lock.withLock {
            guard var session = activeSession, session.navSessionId == navSessionId else { return }
            let hadInitialBefore = (session.initialSnapshot != nil)
            let wasSwappedBefore = session.batterySwappedDetected
            let wasChargingBefore = session.midTripChargingDetected
            let wasBmsDiscBefore = session.bmsDisconnectedDuringNav
            let wasDemoBefore = session.isDemoMode
            let wasLateBefore = session.capturedLateInitialPrediction

            if isDemoMode { session.isDemoMode = true }

            let travelledKm = max(0.0, currentRideDistanceKm - session.startRideDistanceKm)

            // 1. Detect battery swap via device UUID change
            if let initUUID = normalized(session.initialBatteryDeviceUUID),
               let curUUID = normalized(batteryInput.activeDeviceUUID),
               initUUID != curUUID {
                session.batterySwappedDetected = true
            }

            // 2. Detect BMS disconnect duration if session started with BMS
            if session.initialSnapshot?.batterySource == .yanyangBMSAh
                || session.initialSnapshot?.batterySource == .yanyangBMSSoc
                || session.initialBatteryDeviceUUID != nil {
                if !bmsConnected || !batteryInput.bmsIsFresh {
                    if session.bmsDisconnectStartAt == nil {
                        session.bmsDisconnectStartAt = now
                    } else if now - session.bmsDisconnectStartAt! >= Self.bmsLongDisconnectThresholdSec {
                        session.bmsDisconnectedDuringNav = true
                    }
                } else {
                    session.bmsDisconnectStartAt = nil
                }
            }

            // 3. Observe live SOC for mid-trip charging / battery swap detection
            let liveSoc = resolveLiveSocPercent(batteryInput)
            if let soc = liveSoc {
                if let prevSoc = session.lastObservedSocPercent {
                    if soc - prevSoc >= Self.batterySwapSocJumpThreshold {
                        session.batterySwappedDetected = true
                    }
                }
                if let minSoc = session.minObservedSocPercent {
                    if soc - minSoc >= Self.midTripChargeSocRiseThreshold && currentSpeedKmh < 2.0 {
                        session.midTripChargingDetected = true
                    }
                    session.minObservedSocPercent = min(minSoc, soc)
                } else {
                    session.minObservedSocPercent = soc
                }
                session.lastObservedSocPercent = soc
            }

            // 4. Capture initial prediction snapshot ONCE (strictly immutable once set)
            if let pred = prediction, pred.isAvailable, !pred.isArrived,
               let depSoc = pred.currentSocPercent,
               let arrSoc = pred.arrivalSocPercent {
                if session.initialSnapshot == nil {
                    let allowedDepartureDistance = max(Self.lateCaptureMinGraceKm, session.plannedRouteDistanceKm * Self.lateCaptureMaxFraction)
                    let isLate = travelledKm > allowedDepartureDistance || pred.remainingDistanceKm < Self.minComparableRouteDistanceKm
                    if isLate {
                        session.capturedLateInitialPrediction = true
                    }

                    let snap = NavigationArrivalInitialPredictionSnapshot(
                        reviewId: session.reviewId,
                        navSessionId: session.navSessionId,
                        rideSessionId: session.rideSessionId,
                        destinationName: session.destinationName,
                        predictedAt: now,
                        departureSocPercent: depSoc,
                        predictedArrivalSocPercent: arrSoc,
                        predictedArrivalSocLowPercent: pred.arrivalSocLowPercent ?? arrSoc,
                        predictedArrivalSocHighPercent: pred.arrivalSocHighPercent ?? arrSoc,
                        confidence: pred.confidence ?? .low,
                        plannedRouteDistanceKm: session.plannedRouteDistanceKm > 0 ? session.plannedRouteDistanceKm : pred.remainingDistanceKm,
                        estimatedConsumptionWh: pred.estimatedConsumptionWh ?? 0.0,
                        packTotalWh: pred.packTotalWh ?? 0.0,
                        batterySource: pred.batterySource ?? .vehicleBleSoc,
                        baselineScope: pred.baselineScope,
                        effectiveWhPerKm: pred.effectiveWhPerKm ?? 0.0,
                        liveBlendWeight: pred.liveBlendWeight,
                        routeAdjustmentFactor: pred.routeAdjustmentFactor,
                        vehicleSnapshotName: session.vehicleSnapshotName,
                        batteryDeviceUUID: batteryInput.activeDeviceUUID ?? session.initialBatteryDeviceUUID,
                        batterySnapshotLabel: session.initialBatterySnapshotLabel,
                        batteryCapacityAh: batteryInput.bmsDesignAh ?? session.initialBatteryCapacityAh,
                        batteryNominalVoltageV: batteryInput.bmsNominalVoltageV ?? session.initialBatteryNominalVoltageV,
                        capturedDistanceFromStartKm: travelledKm
                    )
                    session.initialSnapshot = snap
                    session.dynamicLastPredictedArrivalSocPercent = arrSoc
                } else {
                    // NEVER overwrite initialSnapshot! Only record latest dynamic prediction for reference.
                    session.dynamicLastPredictedArrivalSocPercent = arrSoc
                }
            }

            let criticalStateChanged = (!hadInitialBefore && session.initialSnapshot != nil)
                || (!wasSwappedBefore && session.batterySwappedDetected)
                || (!wasChargingBefore && session.midTripChargingDetected)
                || (!wasBmsDiscBefore && session.bmsDisconnectedDuringNav)
                || (!wasDemoBefore && session.isDemoMode)
                || (!wasLateBefore && session.capturedLateInitialPrediction)

            activeSession = session
            let throttleElapsed = (lastActiveSessionPersistedAt == nil)
                || (now - (lastActiveSessionPersistedAt ?? 0) >= Self.activeSessionPersistIntervalSec)
            if criticalStateChanged || throttleElapsed {
                lastActiveSessionPersistedAt = now
                store.saveActiveSession(session)
            }
        }
    }

    public func markRerouted(navSessionId: String, now: TimeInterval = Date().timeIntervalSince1970) {
        lock.withLock {
            guard var session = activeSession, session.navSessionId == navSessionId else { return }
            session.hadReroute = true
            session.rerouteCount += 1
            activeSession = session
            lastActiveSessionPersistedAt = now
            store.saveActiveSession(session)
        }
    }

    @discardableResult
    public func cancelNavigation(
        navSessionId: String? = nil,
        now: TimeInterval = Date().timeIntervalSince1970
    ) -> NavigationArrivalReviewRecord? {
        lock.withLock {
            guard let session = activeSession else { return nil }
            if let navSessionId, session.navSessionId != navSessionId { return nil }
            let rec = settleLocked(
                session: session,
                outcomeKind: .cancelled,
                extraReasons: [.navigationAborted],
                actualSoc: session.lastObservedSocPercent,
                actualDistanceKm: nil,
                actualConsumedWh: nil,
                actualRegenWh: nil,
                socStaleAtArrival: false,
                now: now
            )
            activeSession = nil
            store.saveActiveSession(nil)
            return rec
        }
    }

    @discardableResult
    public func completeArrival(
        navSessionId: String? = nil,
        batteryInput: LiveBatteryEnergyInput,
        currentRideDistanceKm: Double,
        currentConsumedWh: Double,
        currentRegenWh: Double,
        now: TimeInterval = Date().timeIntervalSince1970
    ) -> NavigationArrivalReviewRecord? {
        lock.withLock { () -> NavigationArrivalReviewRecord? in
            guard var session = activeSession else { return nil }
            if let navSessionId, session.navSessionId != navSessionId { return nil }

            if let initUUID = normalized(session.initialBatteryDeviceUUID),
               let curUUID = normalized(batteryInput.activeDeviceUUID),
               initUUID != curUUID {
                session.batterySwappedDetected = true
            }

            let actualSoc = resolveLiveSocPercent(batteryInput)
            let socStale = (actualSoc == nil)
            let actualDist = max(0.0, currentRideDistanceKm - session.startRideDistanceKm)
            let actualConsumed = max(0.0, currentConsumedWh - session.startRideConsumedWh)
            let actualRegen = max(0.0, currentRegenWh - session.startRideRegenWh)

            let rec = settleLocked(
                session: session,
                outcomeKind: .arrived,
                extraReasons: [],
                actualSoc: actualSoc,
                actualDistanceKm: actualDist,
                actualConsumedWh: actualConsumed,
                actualRegenWh: actualRegen,
                socStaleAtArrival: socStale,
                now: now
            )
            activeSession = nil
            store.saveActiveSession(nil)
            return rec
        }
    }

    // MARK: - Internal Settlement

    private func settleLocked(
        session: ActiveNavigationArrivalSession,
        outcomeKind: NavigationArrivalOutcomeKind,
        extraReasons: [NavigationArrivalInvalidationReason],
        actualSoc: Double?,
        actualDistanceKm: Double?,
        actualConsumedWh: Double?,
        actualRegenWh: Double?,
        socStaleAtArrival: Bool,
        now: TimeInterval
    ) -> NavigationArrivalReviewRecord? {
        // If no initial prediction was ever captured and navigation was simply cancelled immediately, skip empty noise
        // unless it actually arrived or restarted after capturing a prediction.
        let snapshot: NavigationArrivalInitialPredictionSnapshot
        var reasons = extraReasons

        if let captured = session.initialSnapshot {
            snapshot = captured
        } else {
            guard outcomeKind == .arrived else { return nil }
            reasons.append(.missingInitialPrediction)
            snapshot = NavigationArrivalInitialPredictionSnapshot(
                reviewId: session.reviewId,
                navSessionId: session.navSessionId,
                rideSessionId: session.rideSessionId,
                destinationName: session.destinationName,
                predictedAt: session.startedAt,
                departureSocPercent: session.lastObservedSocPercent ?? 0,
                predictedArrivalSocPercent: 0,
                predictedArrivalSocLowPercent: 0,
                predictedArrivalSocHighPercent: 0,
                confidence: .low,
                plannedRouteDistanceKm: session.plannedRouteDistanceKm,
                estimatedConsumptionWh: 0,
                packTotalWh: 0,
                batterySource: .vehicleBleSoc,
                baselineScope: .none,
                effectiveWhPerKm: 0,
                liveBlendWeight: 0,
                routeAdjustmentFactor: 1.0,
                vehicleSnapshotName: session.vehicleSnapshotName,
                batteryDeviceUUID: session.initialBatteryDeviceUUID,
                batterySnapshotLabel: session.initialBatterySnapshotLabel,
                batteryCapacityAh: session.initialBatteryCapacityAh,
                batteryNominalVoltageV: session.initialBatteryNominalVoltageV,
                capturedDistanceFromStartKm: 0
            )
        }

        if session.isDemoMode { reasons.append(.demoOrSimulatedMode) }
        if session.capturedLateInitialPrediction { reasons.append(.lateInitialPrediction) }
        if session.hadReroute { reasons.append(.rerouted) }
        if session.midTripChargingDetected { reasons.append(.midTripCharging) }
        if session.batterySwappedDetected { reasons.append(.batterySwapped) }
        if session.bmsDisconnectedDuringNav { reasons.append(.bmsDisconnected) }
        if socStaleAtArrival || actualSoc == nil { reasons.append(.socStaleOrUnavailable) }
        if snapshot.plannedRouteDistanceKm < Self.minComparableRouteDistanceKm {
            reasons.append(.insufficientRouteDistance)
        }

        // Deduplicate preserving order
        var uniqueReasons: [NavigationArrivalInvalidationReason] = []
        for r in reasons where !uniqueReasons.contains(r) {
            uniqueReasons.append(r)
        }

        let isComparable = (outcomeKind == .arrived) && uniqueReasons.isEmpty && session.initialSnapshot != nil && actualSoc != nil
        let errorPP: Double? = (session.initialSnapshot != nil && actualSoc != nil)
            ? (actualSoc! - snapshot.predictedArrivalSocPercent)
            : nil
        let absErrPP = errorPP.map { abs($0) }
        let inRange: Bool? = (session.initialSnapshot != nil && actualSoc != nil)
            ? (actualSoc! >= snapshot.predictedArrivalSocLowPercent - 1e-6 && actualSoc! <= snapshot.predictedArrivalSocHighPercent + 1e-6)
            : nil
        let netWh: Double? = {
            if let c = actualConsumedWh, let r = actualRegenWh {
                return max(0.0, c - r)
            }
            return actualConsumedWh
        }()

        let outcome = NavigationArrivalOutcome(
            settledAt: now,
            outcomeKind: outcomeKind,
            actualArrivalSocPercent: actualSoc,
            actualDistanceKm: actualDistanceKm,
            actualConsumedWh: actualConsumedWh,
            actualRegenWh: actualRegenWh,
            actualNetWh: netWh,
            errorPercentagePoints: errorPP,
            absErrorPercentagePoints: absErrPP,
            withinPredictedRange: inRange,
            isComparable: isComparable,
            invalidationReasons: uniqueReasons,
            hadReroute: session.hadReroute,
            rerouteCount: session.rerouteCount,
            bmsDisconnectedDuringNav: session.bmsDisconnectedDuringNav,
            socStaleAtArrival: socStaleAtArrival,
            midTripChargingDetected: session.midTripChargingDetected,
            batterySwappedDetected: session.batterySwappedDetected,
            dynamicLastPredictedArrivalSocPercent: session.dynamicLastPredictedArrivalSocPercent
        )

        let record = NavigationArrivalReviewRecord(
            tripId: nil,
            initialSnapshot: snapshot,
            outcome: outcome,
            createdAt: now,
            updatedAt: now
        )
        store.upsert(record)
        return record
    }

    private func resolveLiveSocPercent(_ input: LiveBatteryEnergyInput) -> Double? {
        if input.bmsConnected && input.bmsIsFresh {
            if let rem = input.bmsRemainingAh, let cap = input.bmsDesignAh,
               rem.isFinite, cap.isFinite, cap > 0, rem >= 0 {
                let ahSoc = min(100.0, max(0.0, (rem / cap) * 100.0))
                if let bmsSoc = input.bmsSocPercent {
                    let contradictory = (bmsSoc == 0 && rem > 1e-6)
                        || (rem <= 1e-6 && bmsSoc > 5)
                        || (abs(ahSoc - Double(bmsSoc)) > 25.0)
                    if contradictory { return nil }
                }
                return ahSoc
            }
            if let bmsSoc = input.bmsSocPercent, bmsSoc >= 0, bmsSoc <= 100 {
                return Double(bmsSoc)
            }
        }
        if input.vehicleBleConnected, let bleSoc = input.vehicleSocPercent, bleSoc >= 0, bleSoc <= 100 {
            return Double(bleSoc)
        }
        return nil
    }

    private func normalized(_ s: String?) -> String? {
        guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        return t
    }
}

// MARK: - Historical Accuracy Statistics Analyzer

public struct NavigationArrivalAccuracyWindowStats: Equatable, Sendable {
    public let validSampleCount: Int
    public let maePercentagePoints: Double?
    public let meanSignedBiasPercentagePoints: Double?
    public let rangeHitRate: Double?
    public let avgPredictedWh: Double?
    public let avgActualNetWh: Double?

    public static let empty = NavigationArrivalAccuracyWindowStats(
        validSampleCount: 0,
        maePercentagePoints: nil,
        meanSignedBiasPercentagePoints: nil,
        rangeHitRate: nil,
        avgPredictedWh: nil,
        avgActualNetWh: nil
    )
}

public struct NavigationArrivalAccuracySummary: Equatable, Sendable {
    public let recent10: NavigationArrivalAccuracyWindowStats
    public let recent30: NavigationArrivalAccuracyWindowStats
    public let all: NavigationArrivalAccuracyWindowStats
    public let totalExcludedCount: Int
    public let availableVehicles: [String]
    public let availableBatteries: [(key: String, label: String)]

    public static func == (lhs: NavigationArrivalAccuracySummary, rhs: NavigationArrivalAccuracySummary) -> Bool {
        lhs.recent10 == rhs.recent10
            && lhs.recent30 == rhs.recent30
            && lhs.all == rhs.all
            && lhs.totalExcludedCount == rhs.totalExcludedCount
            && lhs.availableVehicles == rhs.availableVehicles
            && lhs.availableBatteries.map(\.key) == rhs.availableBatteries.map(\.key)
    }
}

public enum NavigationArrivalReviewAnalyzer {
    /// Computes prediction accuracy statistics strictly from comparable, deduplicated samples
    /// belonging to currently active (non-deleted) trips.
    public static func summarize(
        records: [NavigationArrivalReviewRecord],
        activeTripIds: Set<String>? = nil,
        vehicleFilter: String? = nil,
        batteryKeyFilter: String? = nil
    ) -> NavigationArrivalAccuracySummary {
        // 1. Deduplicate by reviewId and filter out reviews whose bound trip has been deleted.
        var seenIds = Set<String>()
        var activeRecords: [NavigationArrivalReviewRecord] = []
        for rec in records {
            guard !seenIds.contains(rec.id) else { continue }
            seenIds.insert(rec.id)
            if let activeTripIds, let tid = rec.tripId, !activeTripIds.contains(tid) {
                continue
            }
            activeRecords.append(rec)
        }

        // Collect filter facets before applying filters
        let vehicles = Array(Set(
            activeRecords.compactMap { $0.initialSnapshot.vehicleSnapshotName?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        )).sorted()

        var batteryMap: [String: String] = [:]
        for rec in activeRecords {
            if let key = rec.batteryFilterKey {
                batteryMap[key] = rec.batteryDisplayName
            }
        }
        let batteries = batteryMap.keys.sorted().map { ($0, batteryMap[$0] ?? $0) }

        // Apply optional vehicle & battery filters
        let filtered = activeRecords.filter { rec in
            if let vf = vehicleFilter?.trimmingCharacters(in: .whitespacesAndNewlines), !vf.isEmpty {
                guard rec.initialSnapshot.vehicleSnapshotName?.trimmingCharacters(in: .whitespacesAndNewlines) == vf else {
                    return false
                }
            }
            if let bf = batteryKeyFilter?.trimmingCharacters(in: .whitespacesAndNewlines), !bf.isEmpty {
                guard rec.batteryFilterKey == bf else { return false }
            }
            return true
        }

        let comparable = filtered
            .filter { $0.outcome.isComparable && $0.outcome.errorPercentagePoints != nil }
            .sorted { $0.outcome.settledAt > $1.outcome.settledAt } // newest first

        let excludedCount = filtered.count - comparable.count

        return NavigationArrivalAccuracySummary(
            recent10: computeWindow(Array(comparable.prefix(10))),
            recent30: computeWindow(Array(comparable.prefix(30))),
            all: computeWindow(comparable),
            totalExcludedCount: excludedCount,
            availableVehicles: vehicles,
            availableBatteries: batteries
        )
    }

    private static func computeWindow(_ samples: [NavigationArrivalReviewRecord]) -> NavigationArrivalAccuracyWindowStats {
        guard !samples.isEmpty else { return .empty }
        let errors = samples.compactMap(\.outcome.errorPercentagePoints)
        guard !errors.isEmpty else { return .empty }

        let count = Double(errors.count)
        let mae = errors.reduce(0.0) { $0 + abs($1) } / count
        let bias = errors.reduce(0.0, +) / count
        let rangeFlags = samples.compactMap(\.outcome.withinPredictedRange)
        let hitRate: Double? = rangeFlags.isEmpty ? nil : Double(rangeFlags.filter { $0 }.count) / Double(rangeFlags.count)

        let predWhList = samples.map(\.initialSnapshot.estimatedConsumptionWh).filter { $0.isFinite && $0 > 0 }
        let actualWhList = samples.compactMap(\.outcome.actualNetWh).filter { $0.isFinite && $0 >= 0 }
        let avgPredWh = predWhList.isEmpty ? nil : predWhList.reduce(0.0, +) / Double(predWhList.count)
        let avgActualWh = actualWhList.isEmpty ? nil : actualWhList.reduce(0.0, +) / Double(actualWhList.count)

        return NavigationArrivalAccuracyWindowStats(
            validSampleCount: errors.count,
            maePercentagePoints: mae,
            meanSignedBiasPercentagePoints: bias,
            rangeHitRate: hitRate,
            avgPredictedWh: avgPredWh,
            avgActualNetWh: avgActualWh
        )
    }
}
