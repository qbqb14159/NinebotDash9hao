// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

import Foundation

/// Atomic metadata snapshot persisted in `CustomTrips/Drafts/<sessionId>/meta.json`.
public struct TripDraftMeta: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public let schemaVersion: Int
    public let sessionId: String
    public let startedAt: TimeInterval
    public let lastActiveWallTimestamp: TimeInterval
    public let accumulatedActiveDurationSec: TimeInterval
    public let distanceKm: Double
    public let consumedWh: Double
    public let regenWh: Double
    public let maxSpeedKmh: Double
    public let peakPowerWatts: Double
    public let peakRegenWatts: Double
    public let peakDischargeCurrentA: Double
    public let peakChargeCurrentA: Double
    public let maxCellDeltaMv: Int?
    public let maxCellTempC: Double?
    public let maxMosTempC: Double?
    public let vehicleOdometerCheckDeltaKm: Double
    public let deviceId: String?
    public let checkpointSequence: Int

    public init(
        schemaVersion: Int = TripDraftMeta.currentSchemaVersion,
        sessionId: String,
        startedAt: TimeInterval,
        lastActiveWallTimestamp: TimeInterval,
        accumulatedActiveDurationSec: TimeInterval,
        distanceKm: Double,
        consumedWh: Double,
        regenWh: Double,
        maxSpeedKmh: Double,
        peakPowerWatts: Double,
        peakRegenWatts: Double,
        peakDischargeCurrentA: Double = 0,
        peakChargeCurrentA: Double = 0,
        maxCellDeltaMv: Int? = nil,
        maxCellTempC: Double? = nil,
        maxMosTempC: Double? = nil,
        vehicleOdometerCheckDeltaKm: Double = 0,
        deviceId: String? = nil,
        checkpointSequence: Int
    ) {
        self.schemaVersion = schemaVersion
        self.sessionId = sessionId
        self.startedAt = startedAt
        self.lastActiveWallTimestamp = lastActiveWallTimestamp
        self.accumulatedActiveDurationSec = accumulatedActiveDurationSec
        self.distanceKm = distanceKm
        self.consumedWh = consumedWh
        self.regenWh = regenWh
        self.maxSpeedKmh = maxSpeedKmh
        self.peakPowerWatts = peakPowerWatts
        self.peakRegenWatts = peakRegenWatts
        self.peakDischargeCurrentA = peakDischargeCurrentA
        self.peakChargeCurrentA = peakChargeCurrentA
        self.maxCellDeltaMv = maxCellDeltaMv
        self.maxCellTempC = maxCellTempC
        self.maxMosTempC = maxMosTempC
        self.vehicleOdometerCheckDeltaKm = vehicleOdometerCheckDeltaKm
        self.deviceId = deviceId
        self.checkpointSequence = checkpointSequence
    }

    public var isValid: Bool {
        guard schemaVersion >= 1 else { return false }
        guard !sessionId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        guard startedAt.isFinite, startedAt > 0 else { return false }
        guard lastActiveWallTimestamp.isFinite, lastActiveWallTimestamp >= startedAt else { return false }
        guard accumulatedActiveDurationSec.isFinite, accumulatedActiveDurationSec >= 0 else { return false }
        guard distanceKm.isFinite, distanceKm >= 0 else { return false }
        guard consumedWh.isFinite, consumedWh >= 0 else { return false }
        guard regenWh.isFinite, regenWh >= 0 else { return false }
        guard maxSpeedKmh.isFinite, maxSpeedKmh >= 0 else { return false }
        guard peakPowerWatts.isFinite, peakPowerWatts >= 0 else { return false }
        guard peakRegenWatts.isFinite, peakRegenWatts >= 0 else { return false }
        guard peakDischargeCurrentA.isFinite, peakDischargeCurrentA >= 0 else { return false }
        guard peakChargeCurrentA.isFinite, peakChargeCurrentA >= 0 else { return false }
        guard vehicleOdometerCheckDeltaKm.isFinite, vehicleOdometerCheckDeltaKm >= 0 else { return false }
        guard checkpointSequence >= 0 else { return false }
        return true
    }

    public func makeArchiveSummary(reason: String = "crash_recovery") -> CustomTripArchiveSummary {
        let duration = max(1.0, accumulatedActiveDurationSec)
        let avgSpeed = (distanceKm / duration) * 3600.0
        let netWh = max(0.0, consumedWh - regenWh)
        let avgWhPerKm: Double? = distanceKm >= 0.1
            ? (netWh > 0.01 ? netWh / distanceKm : (consumedWh > 0.01 ? consumedWh / distanceKm : nil))
            : nil
        return CustomTripArchiveSummary(
            id: sessionId,
            startedAt: startedAt,
            endedAt: max(startedAt, lastActiveWallTimestamp),
            distanceKm: distanceKm,
            durationSec: duration,
            maxSpeedKmh: maxSpeedKmh,
            avgSpeedKmh: avgSpeed,
            peakPowerWatts: peakPowerWatts,
            peakRegenWatts: peakRegenWatts,
            consumedWh: consumedWh,
            regenWh: regenWh,
            avgWhPerKm: avgWhPerKm,
            maxCellDeltaMv: maxCellDeltaMv,
            maxCellTempC: maxCellTempC,
            maxMosTempC: maxMosTempC,
            archiveReason: reason,
            vehicleDeviceId: deviceId
        )
    }
}

/// UI-facing model for an unarchived crash-recovery draft discovered on startup.
public struct RecoverableTripDraft: Equatable, Sendable, Identifiable {
    public var id: String { sessionId }
    public let sessionId: String
    public let meta: TripDraftMeta
    public let trackPointCount: Int
    public let actualMaxSequence: Int
    public let hadCorruptedTrackTail: Bool

    public var startedAt: TimeInterval { meta.startedAt }
    public var distanceKm: Double { meta.distanceKm }
    public var durationSec: TimeInterval { max(1.0, meta.accumulatedActiveDurationSec) }
}

/// Immutable pending-retry record persisted in `CustomTrips/PendingRetries/<sessionId>.json`
/// (or held in memory when disk is completely unwritable).
public struct PendingRetryTripRecord: Codable, Equatable, Sendable, Identifiable {
    public var id: String { frozenPacket?.sessionId ?? trip.id }
    public let trip: RecordedTrip
    /// When an archive failed before full track merge (e.g. `EIO` reading `track.jsonl`),
    /// the original frozen packet is preserved here so retries re-read `track.jsonl` and
    /// merge all track points instead of writing an incomplete tail-only trip.
    public let frozenPacket: FrozenTripArchivePacket?
    public var retryCount: Int
    public var lastErrorMessage: String
    public let createdAt: TimeInterval
    public var lastAttemptAt: TimeInterval

    public init(
        trip: RecordedTrip,
        frozenPacket: FrozenTripArchivePacket? = nil,
        retryCount: Int = 0,
        lastErrorMessage: String,
        createdAt: TimeInterval = Date().timeIntervalSince1970,
        lastAttemptAt: TimeInterval = Date().timeIntervalSince1970
    ) {
        self.trip = trip
        self.frozenPacket = frozenPacket
        self.retryCount = retryCount
        self.lastErrorMessage = lastErrorMessage
        self.createdAt = createdAt
        self.lastAttemptAt = lastAttemptAt
    }
}

/// Diagnostic record of a corrupted file moved to `CustomTrips/Quarantine/`.
public struct QuarantinedTripArtifact: Equatable, Sendable {
    public let originalFileName: String
    public let quarantinedURL: URL
    public let reason: String
}

/// Result of parsing `track.jsonl` with strict line-by-line JSON & sequence verification.
public struct TrackJSONLParseResult: Equatable, Sendable {
    public let points: [SequencedTripTrackPoint]
    public let maxValidSequence: Int
    public let validByteLength: UInt64
    public let hadCorruptedTail: Bool
}

/// Snapshot of coordinator state published to UI / store layers.
public struct TripPersistenceCoordinatorState: Equatable, Sendable {
    public let recoverableDrafts: [RecoverableTripDraft]
    public let pendingFailedTrips: [PendingRetryTripRecord]
    public let quarantinedArtifacts: [QuarantinedTripArtifact]
    public let lastErrorMessage: String?

    public init(
        recoverableDrafts: [RecoverableTripDraft] = [],
        pendingFailedTrips: [PendingRetryTripRecord] = [],
        quarantinedArtifacts: [QuarantinedTripArtifact] = [],
        lastErrorMessage: String? = nil
    ) {
        self.recoverableDrafts = recoverableDrafts
        self.pendingFailedTrips = pendingFailedTrips
        self.quarantinedArtifacts = quarantinedArtifacts
        self.lastErrorMessage = lastErrorMessage
    }
}

/// Outcome of unified formal trip deletion through `TripDraftCoordinator`.
/// Explicitly surfaces whether auxiliary files (`PendingRetries` / `Drafts`) failed to clean up
/// and whether a persistent deletion tombstone remains on disk to prevent resurrection on restart.
public struct TripDeletionOutcome: Equatable, Sendable {
    public let sessionId: String
    public let auxiliaryCleanupError: TripPersistenceError?
    public let tombstonePersisted: Bool

    public init(
        sessionId: String,
        auxiliaryCleanupError: TripPersistenceError? = nil,
        tombstonePersisted: Bool = false
    ) {
        self.sessionId = sessionId
        self.auxiliaryCleanupError = auxiliaryCleanupError
        self.tombstonePersisted = tombstonePersisted
    }
}

/// Result returned by unified startup recovery arbitration.
public struct TripRecoveryReport: Equatable, Sendable {
    public let autoRecoveredTripIds: [String]
    public let cleanedRedundantSessionIds: [String]
    public let recoverableDrafts: [RecoverableTripDraft]
    public let pendingFailedTrips: [PendingRetryTripRecord]
    public let quarantinedArtifacts: [QuarantinedTripArtifact]
    public let errors: [String]

    public init(
        autoRecoveredTripIds: [String],
        cleanedRedundantSessionIds: [String],
        recoverableDrafts: [RecoverableTripDraft],
        pendingFailedTrips: [PendingRetryTripRecord],
        quarantinedArtifacts: [QuarantinedTripArtifact],
        errors: [String] = []
    ) {
        self.autoRecoveredTripIds = autoRecoveredTripIds
        self.cleanedRedundantSessionIds = cleanedRedundantSessionIds
        self.recoverableDrafts = recoverableDrafts
        self.pendingFailedTrips = pendingFailedTrips
        self.quarantinedArtifacts = quarantinedArtifacts
        self.errors = errors
    }
}

/// Configuration for `TripDraftCoordinator`.
public struct TripDraftCoordinatorConfig: Equatable, Sendable {
    /// Periodic draft flush interval while an active session has changes (seconds).
    public var flushIntervalSec: TimeInterval = 15.0
    /// Flush immediately once unflushed track points reach this count.
    public var flushPointThreshold: Int = 30
    /// Backoff intervals (seconds) for automatic archive save retries.
    public var retryBackoffIntervalsSec: [TimeInterval] = [2.0, 5.0, 15.0]
    /// Backoff cooldown intervals (seconds) after a draft flush failure to avoid tight disk-full loops.
    public var draftFlushFailureBackoffSec: [TimeInterval] = [5.0, 15.0, 30.0]
    /// Maximum automatic retry attempts after initial save failure.
    public var maxAutoRetries: Int = 3
    /// Minimum distance (km) to keep when offering a draft for recovery (empty tiny drafts are pruned).
    public var minimumRecoverableDistanceKm: Double = TripRecorderStore.defaultMinimumDistanceKm

    public init(
        flushIntervalSec: TimeInterval = 15.0,
        flushPointThreshold: Int = 30,
        retryBackoffIntervalsSec: [TimeInterval] = [2.0, 5.0, 15.0],
        draftFlushFailureBackoffSec: [TimeInterval] = [5.0, 15.0, 30.0],
        maxAutoRetries: Int = 3,
        minimumRecoverableDistanceKm: Double = TripRecorderStore.defaultMinimumDistanceKm
    ) {
        self.flushIntervalSec = max(0.05, flushIntervalSec)
        self.flushPointThreshold = max(1, flushPointThreshold)
        self.retryBackoffIntervalsSec = retryBackoffIntervalsSec
        self.draftFlushFailureBackoffSec = draftFlushFailureBackoffSec
        self.maxAutoRetries = max(0, maxAutoRetries)
        self.minimumRecoverableDistanceKm = max(0.0, minimumRecoverableDistanceKm)
    }
}

/// Coordinates periodic crash-safe draft persistence, bounded memory release,
/// unified startup recovery arbitration, archive merging (>20,000 points), and save-failure retries.
///
/// Threading guarantee:
/// - **Zero disk I/O on the main thread or inside `CustomRideSessionHub`'s lock.**
/// - All disk operations execute serially on `ioQueue`.
public final class TripDraftCoordinator: @unchecked Sendable {
    public static let shared = TripDraftCoordinator(
        sessionHub: .shared,
        recorderStore: .shared
    )

    private let sessionHub: CustomRideSessionHub
    private let recorderStore: TripRecorderStore
    private let fileSystem: TripFileSystem
    private let config: TripDraftCoordinatorConfig

    private let ioQueue = DispatchQueue(
        label: "com.ninebotdash9hao.trip-draft-coordinator.io",
        qos: .utility
    )

    // State accessed exclusively on `ioQueue`
    private var periodicTimer: DispatchSourceTimer?
    private var lastFlushBySessionId: [String: TimeInterval] = [:]
    private var diskTrackWatermarkBySessionId: [String: Int] = [:]
    private var validatedTrackFileSessionIds: Set<String> = []
    private var draftNeedsDiskRescanSessionIds: Set<String> = []
    private var draftFlushFailureCountBySessionId: [String: Int] = [:]
    private var draftFlushNextAllowedAtBySessionId: [String: TimeInterval] = [:]
    private var pendingRetryRecordsBySessionId: [String: PendingRetryTripRecord] = [:]
    private var recoverableDraftsBySessionId: [String: RecoverableTripDraft] = [:]
    private var quarantinedArtifacts: [QuarantinedTripArtifact] = []
    private var archivedSuccessSessionIds: Set<String> = []
    private var uncertainHighPrioritySessionIds: Set<String> = []
    private var activeRetryTimers: [String: DispatchWorkItem] = [:]
    private var lastErrorMessage: String? = nil

    /// Two-phase cloud deletion transaction hooks invoked around irreversible local formal file deletion
    /// (R2-03 / R3-01).
    /// Captures a frozen `TripDeleteTransactionContext` (`transactionId`, `sessionId`, `scopeId`, `bindingEpoch`)
    /// at `begin` so `prepare`, `commit`, and `rollback` always operate on the exact same transaction & scope
    /// even if the user switches or unbinds sync folders concurrently.
    public struct CloudDeletionTransactionHooks: Sendable {
        public let begin: @Sendable (_ sessionId: String) -> TripDeleteTransactionContext
        public let prepare: @Sendable (_ context: TripDeleteTransactionContext) throws -> Void
        public let commit: @Sendable (_ context: TripDeleteTransactionContext) throws -> Void
        public let rollback: @Sendable (_ context: TripDeleteTransactionContext) -> Void
        public let releaseActive: (@Sendable (_ context: TripDeleteTransactionContext) -> Void)?

        public init(
            begin: @escaping @Sendable (_ sessionId: String) -> TripDeleteTransactionContext,
            prepare: @escaping @Sendable (_ context: TripDeleteTransactionContext) throws -> Void,
            commit: @escaping @Sendable (_ context: TripDeleteTransactionContext) throws -> Void,
            rollback: @escaping @Sendable (_ context: TripDeleteTransactionContext) -> Void,
            releaseActive: (@Sendable (_ context: TripDeleteTransactionContext) -> Void)? = nil
        ) {
            self.begin = begin
            self.prepare = prepare
            self.commit = commit
            self.rollback = rollback
            self.releaseActive = releaseActive
        }

        /// Backward-compatible initializer for simple session-only hooks.
        public init(
            prepare: @escaping @Sendable (_ sessionId: String) throws -> Void,
            commit: @escaping @Sendable (_ sessionId: String) throws -> Void,
            rollback: @escaping @Sendable (_ sessionId: String) -> Void
        ) {
            self.begin = { sessionId in
                TripDeleteTransactionContext(sessionId: sessionId, scopeId: nil, bindingEpoch: 0)
            }
            self.prepare = { context in try prepare(context.sessionId) }
            self.commit = { context in try commit(context.sessionId) }
            self.rollback = { context in rollback(context.sessionId) }
            self.releaseActive = nil
        }
    }

    // Thread-safe callbacks guarded by `callbackLock`
    private let callbackLock = NSLock()
    private var _onStateChanged: ((TripPersistenceCoordinatorState) -> Void)?
    private var _onTripSaved: ((RecordedTrip) -> Void)?
    private var _cloudDeletionHooks: CloudDeletionTransactionHooks?
    /// Optional manual marker store (defaults to `.shared`; injectable in tests) so formal binding
    /// executes strictly AFTER formal persistence confirms success, and discarded drafts detach
    /// their markers into manageable unassigned records.
    public var manualMarkerStore: TripManualMarkerStore? = TripManualMarkerStore.shared
    /// Optional parking location store (defaults to `nil` so legacy callers/tests are unaffected; App layer may inject `.shared`).
    public var parkingLocationStore: ParkingLocationStore? = nil

    public init(
        sessionHub: CustomRideSessionHub,
        recorderStore: TripRecorderStore,
        config: TripDraftCoordinatorConfig = TripDraftCoordinatorConfig(),
        manualMarkerStore: TripManualMarkerStore? = TripManualMarkerStore.shared,
        parkingLocationStore: ParkingLocationStore? = nil
    ) {
        self.sessionHub = sessionHub
        self.recorderStore = recorderStore
        self.fileSystem = recorderStore.underlyingFileSystem
        self.config = config
        self.manualMarkerStore = manualMarkerStore
        self.parkingLocationStore = parkingLocationStore
    }

    public var draftsRootURL: URL {
        recorderStore.directoryURL.appendingPathComponent("Drafts", isDirectory: true)
    }

    public var pendingRetriesRootURL: URL {
        recorderStore.directoryURL.appendingPathComponent("PendingRetries", isDirectory: true)
    }

    public var deletedMarkersRootURL: URL {
        recorderStore.directoryURL.appendingPathComponent("Deleted", isDirectory: true)
    }

    public func deletedMarkerURL(for sessionId: String) -> URL {
        deletedMarkersRootURL.appendingPathComponent("\(sessionId).deleted")
    }

    public func draftDirectoryURL(for sessionId: String) -> URL {
        draftsRootURL.appendingPathComponent(sessionId, isDirectory: true)
    }

    public func draftMetaURL(for sessionId: String) -> URL {
        draftDirectoryURL(for: sessionId).appendingPathComponent("meta.json")
    }

    public func draftTrackURL(for sessionId: String) -> URL {
        draftDirectoryURL(for: sessionId).appendingPathComponent("track.jsonl")
    }

    public func pendingRetryURL(for sessionId: String) -> URL {
        pendingRetriesRootURL.appendingPathComponent("\(sessionId).json")
    }

    public func setOnStateChanged(_ handler: ((TripPersistenceCoordinatorState) -> Void)?) {
        callbackLock.withLock { _onStateChanged = handler }
    }

    public func setOnTripSaved(_ handler: ((RecordedTrip) -> Void)?) {
        callbackLock.withLock { _onTripSaved = handler }
    }

    /// Registers (or clears with `nil`) two-phase cloud deletion transaction hooks.
    /// When set, `deleteFormalTrip*` executes `prepare` BEFORE local deletion, `rollback` if local deletion
    /// cannot proceed, and `commit` AFTER local deletion succeeds.
    public func setCloudDeletionTransactionHooks(_ hooks: CloudDeletionTransactionHooks?) {
        callbackLock.withLock { _cloudDeletionHooks = hooks }
    }

    /// Attaches periodic draft hooks to `sessionHub` and starts the background flush timer.
    public func startMonitoring() {
        sessionHub.setOnSessionDirty { [weak self] sessionId, unflushedCount in
            self?.handleSessionDirty(sessionId: sessionId, unflushedCount: unflushedCount)
        }
        sessionHub.setOnShortSessionDiscarded { [weak self] sessionId in
            self?.discardDraftAsync(sessionId: sessionId)
        }
        ioQueue.async { [weak self] in
            self?.startPeriodicTimerOnIOQueue()
        }
    }

    /// Stops periodic timer and detaches hub dirty callbacks.
    public func stopMonitoring() {
        sessionHub.setOnSessionDirty(nil)
        sessionHub.setOnShortSessionDiscarded(nil)
        ioQueue.async { [weak self] in
            self?.periodicTimer?.cancel()
            self?.periodicTimer = nil
            for (_, item) in self?.activeRetryTimers ?? [:] {
                item.cancel()
            }
            self?.activeRetryTimers.removeAll()
        }
    }

    /// Returns a snapshot of current coordinator state (recoverable drafts, pending retries, errors).
    public func currentState() -> TripPersistenceCoordinatorState {
        ioQueue.sync {
            makeStateSnapshotOnIOQueue()
        }
    }

    /// Clears the current user-facing error banner message without discarding pending retries or drafts.
    public func dismissErrorBanner() {
        ioQueue.async { [weak self] in
            guard let self else { return }
            self.lastErrorMessage = nil
            self.emitStateOnIOQueue()
        }
    }

    // MARK: - Periodic & Lifecycle Draft Flushing

    private func handleSessionDirty(sessionId: String, unflushedCount: Int) {
        let now = Date().timeIntervalSince1970
        ioQueue.async { [weak self] in
            guard let self else { return }
            let lastFlush = self.lastFlushBySessionId[sessionId] ?? 0
            let shouldFlush = unflushedCount >= self.config.flushPointThreshold
                || (now - lastFlush) >= self.config.flushIntervalSec
            if shouldFlush {
                _ = self.flushActiveDraftOnIOQueue(now: now)
            }
        }
    }

    private func startPeriodicTimerOnIOQueue() {
        periodicTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: ioQueue)
        let intervalMs = max(50, Int((config.flushIntervalSec * 1000.0).rounded()))
        timer.schedule(deadline: .now() + .milliseconds(intervalMs), repeating: .milliseconds(intervalMs))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            _ = self.flushActiveDraftOnIOQueue(now: Date().timeIntervalSince1970)
        }
        timer.resume()
        periodicTimer = timer
    }

    /// Non-blocking lifecycle flush entry point (safe to call from main thread in
    /// `didEnterBackground`, `willResignActive`, `willTerminate`).
    public func flushActiveDraftAsync(completion: (@Sendable (Bool) -> Void)? = nil) {
        ioQueue.async { [weak self] in
            guard let self else {
                completion?(false)
                return
            }
            let ok = self.flushActiveDraftOnIOQueue(now: Date().timeIntervalSince1970)
            completion?(ok)
        }
    }

    /// Synchronous flush helper intended for deterministic unit tests (never call on main thread in UI).
    @discardableResult
    public func flushActiveDraftSync(
        now: TimeInterval = Date().timeIntervalSince1970,
        bypassBackoff: Bool = false
    ) -> Bool {
        ioQueue.sync {
            flushActiveDraftOnIOQueue(now: now, bypassBackoff: bypassBackoff)
        }
    }

    /// Waits for all queued `ioQueue` tasks to drain (useful in deterministic tests).
    public func waitForPendingIO() {
        ioQueue.sync {}
    }

    /// Core write-order iron law:
    /// 1) Respect failure backoff cooldown unless bypassed; if cache invalidated after prior partial write,
    ///    rescan `track.jsonl`, truncate any corrupted tail to `validByteLength`, and recover true watermark.
    /// 2) Append strictly consecutive unflushed points (`seq == watermark + 1 ...`) and `fsync` (`appendAndSync`).
    /// 3) ONLY after fsync succeeds, atomically write `meta.json` with updated `checkpointSequence`.
    /// 4) Release flushed points from `sessionHub` memory (guarded by `sessionId`).
    @discardableResult
    private func flushActiveDraftOnIOQueue(now: TimeInterval, bypassBackoff: Bool = false) -> Bool {
        guard let snapshot = sessionHub.captureActiveDraftSnapshot() else {
            return false
        }
        let sid = snapshot.sessionId
        if !bypassBackoff, let nextAllowed = draftFlushNextAllowedAtBySessionId[sid], now < nextAllowed {
            return false
        }
        let draftDir = draftDirectoryURL(for: sid)
        let trackURL = draftTrackURL(for: sid)
        let metaURL = draftMetaURL(for: sid)

        do {
            try fileSystem.createDirectory(at: draftsRootURL, fileProtection: true)
            try fileSystem.createDirectory(at: draftDir, fileProtection: true)

            // Validate/rescan existing track.jsonl before appending whenever first seen or after a write failure.
            var diskWatermark = diskTrackWatermarkBySessionId[sid] ?? 0
            if !validatedTrackFileSessionIds.contains(sid) || draftNeedsDiskRescanSessionIds.contains(sid) {
                switch parseTrackJSONLOnIOQueue(at: trackURL, truncateCorruptedTail: true) {
                case .notFound:
                    diskWatermark = 0
                case .valid(let parsed):
                    diskWatermark = parsed.maxValidSequence
                case .ioFailure(let err):
                    throw err
                case .corrupted(let reason):
                    throw TripPersistenceError.corruptedFile(fileName: trackURL.lastPathComponent, reason: reason)
                }
                diskTrackWatermarkBySessionId[sid] = diskWatermark
                validatedTrackFileSessionIds.insert(sid)
                draftNeedsDiskRescanSessionIds.remove(sid)
            }

            // Step 1: Append strictly consecutive newer points (`seq == diskWatermark + 1 ...`) and fsync BEFORE meta.json.
            let pointsToAppend = snapshot.unflushedTrackPoints
                .filter { $0.seq > diskWatermark }
                .sorted { $0.seq < $1.seq }

            var newWatermark = diskWatermark
            if !pointsToAppend.isEmpty {
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.sortedKeys]
                var buffer = Data()
                var expectedNext = diskWatermark + 1
                var appendedSeq = diskWatermark
                for item in pointsToAppend {
                    if item.seq < expectedNext {
                        continue // deduplicate
                    }
                    guard item.seq == expectedNext else {
                        throw TripPersistenceError.ioFailed(
                            underlyingMessage: "草稿轨迹序号不连续（预期 \(expectedNext)，实际 \(item.seq)）"
                        )
                    }
                    let lineData = try encoder.encode(item)
                    buffer.append(lineData)
                    buffer.append(0x0A) // '\n'
                    appendedSeq = item.seq
                    expectedNext = item.seq + 1
                }
                if !buffer.isEmpty {
                    try fileSystem.appendAndSync(buffer, to: trackURL, fileProtection: true)
                    newWatermark = appendedSeq
                    diskTrackWatermarkBySessionId[sid] = newWatermark
                }
            }

            // Step 2: ONLY after track.jsonl append+fsync succeeded, atomically write meta.json.
            let meta = TripDraftMeta(
                sessionId: sid,
                startedAt: snapshot.startedAt,
                lastActiveWallTimestamp: snapshot.lastActiveWallTimestamp,
                accumulatedActiveDurationSec: snapshot.accumulatedActiveDurationSec,
                distanceKm: snapshot.distanceKm,
                consumedWh: snapshot.consumedWh,
                regenWh: snapshot.regenWh,
                maxSpeedKmh: snapshot.maxSpeedKmh,
                peakPowerWatts: snapshot.peakPowerWatts,
                peakRegenWatts: snapshot.peakRegenWatts,
                peakDischargeCurrentA: snapshot.peakDischargeCurrentA,
                peakChargeCurrentA: snapshot.peakChargeCurrentA,
                maxCellDeltaMv: snapshot.maxCellDeltaMv,
                maxCellTempC: snapshot.maxCellTempC,
                maxMosTempC: snapshot.maxMosTempC,
                vehicleOdometerCheckDeltaKm: snapshot.vehicleOdometerCheckDeltaKm,
                deviceId: snapshot.deviceId,
                checkpointSequence: newWatermark
            )
            let metaEncoder = JSONEncoder()
            metaEncoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let metaData = try metaEncoder.encode(meta)
            try fileSystem.writeAtomic(metaData, to: metaURL, fileProtection: true)

            lastFlushBySessionId[sid] = now
            let hadPriorFailure = (draftFlushFailureCountBySessionId.removeValue(forKey: sid) != nil)
            draftFlushNextAllowedAtBySessionId.removeValue(forKey: sid)
            if hadPriorFailure && pendingRetryRecordsBySessionId.isEmpty {
                lastErrorMessage = nil
                emitStateOnIOQueue()
            }

            // Step 3: Release persisted points from hub memory (safe if session already switched).
            if newWatermark > 0 {
                sessionHub.markTrackPointsFlushed(sessionId: sid, upToSequence: newWatermark)
            }
            return true
        } catch {
            // Immediately invalidate disk watermark cache so next retry rescans & truncates any partial tail.
            validatedTrackFileSessionIds.remove(sid)
            draftNeedsDiskRescanSessionIds.insert(sid)

            let persistenceError = TripPersistenceError.classify(error)
            let failureCount = (draftFlushFailureCountBySessionId[sid] ?? 0) + 1
            draftFlushFailureCountBySessionId[sid] = failureCount
            var delayApplied = 0.0
            let backoffs = config.draftFlushFailureBackoffSec
            if !backoffs.isEmpty {
                let idx = min(failureCount - 1, backoffs.count - 1)
                let delay = max(0.0, backoffs[idx])
                delayApplied = delay
                draftFlushNextAllowedAtBySessionId[sid] = now + delay
            }
            CustomDiagnosticLogStore.shared.log(
                level: .warn,
                module: .tripIO,
                event: "draft_flush_failed",
                message: "Trip draft flush failed (attempt #\(failureCount)): \(persistenceError.userFacingMessage)",
                sessionId: sid,
                kv: [
                    "failures": "\(failureCount)",
                    "backoff_s": String(format: "%.1f", delayApplied),
                    "error": error.localizedDescription
                ]
            )
            lastErrorMessage = persistenceError.userFacingMessage
            emitStateOnIOQueue()
            return false
        }
    }

    // MARK: - Archive Execution (Merge + Formal Save + Retry)

    /// Atomically freezes & detaches the active session from `sessionHub` and enqueues background archiving.
    /// Safe to call from main thread or any thread. Strictly idempotent per `sessionId`.
    public func archiveActiveSessionAsync(
        at now: TimeInterval = Date().timeIntervalSince1970,
        reason: String = "manual",
        bypassMinimumDistance: Bool = false,
        completion: (@Sendable (Result<RecordedTrip?, TripPersistenceError>) -> Void)? = nil
    ) {
        guard let packet = sessionHub.freezeAndDetachActiveSessionForArchive(
            at: now,
            reason: reason,
            bypassMinimumDistance: bypassMinimumDistance
        ) else {
            completion?(.success(nil))
            return
        }
        archiveFrozenPacketAsync(packet) { result in
            switch result {
            case .success(let trip):
                completion?(.success(trip))
            case .failure(let err):
                completion?(.failure(err))
            }
        }
    }

    /// Archives an already-frozen `FrozenTripArchivePacket` asynchronously on `ioQueue`.
    /// Merges any persisted `track.jsonl` points with `packet.tailTrackPoints` (>20,000 points supported),
    /// saves atomically via `TripRecorderStore`, and schedules automatic backoff retries on failure.
    public func archiveFrozenPacketAsync(
        _ packet: FrozenTripArchivePacket,
        completion: (@Sendable (Result<RecordedTrip, TripPersistenceError>) -> Void)? = nil
    ) {
        ioQueue.async { [weak self] in
            guard let self else { return }
            let result = self.archiveFrozenPacketOnIOQueue(packet)
            completion?(result)
        }
    }

    @discardableResult
    public func archiveFrozenPacketSync(_ packet: FrozenTripArchivePacket) -> Result<RecordedTrip, TripPersistenceError> {
        ioQueue.sync {
            archiveFrozenPacketOnIOQueue(packet)
        }
    }

    private func archiveFrozenPacketOnIOQueue(
        _ packet: FrozenTripArchivePacket,
        initialAttempt: Bool = true
    ) -> Result<RecordedTrip, TripPersistenceError> {
        let sid = packet.sessionId

        switch readLocalDeletionMarkerOnIOQueue(sessionId: sid) {
        case .loaded:
            return .failure(.ioFailed(underlyingMessage: "该行程已被用户删除，禁止重新恢复"))
        case .ioFailure(let err):
            lastErrorMessage = "无法校验删除标记（已保护原始数据）：\(deletionErrorDetail(err))"
            emitStateOnIOQueue()
            return .failure(err)
        case .notFound:
            break
        }

        // Strict disk-backed idempotency by full `summary.id == packet.sessionId` (works even across fresh instances).
        switch recorderStore.findValidFormalTrip(sessionId: sid) {
        case .valid(let existingTrip):
            archivedSuccessSessionIds.insert(sid)
            activeRetryTimers[sid]?.cancel()
            activeRetryTimers.removeValue(forKey: sid)
            pendingRetryRecordsBySessionId.removeValue(forKey: sid)
            recoverableDraftsBySessionId.removeValue(forKey: sid)
            cleanupSessionArtifactsOnIOQueue(sessionId: sid)
            if pendingRetryRecordsBySessionId.isEmpty {
                lastErrorMessage = nil
            }
            emitStateOnIOQueue()
            return .success(existingTrip)
        case .ioFailure(let ioError):
            // Never mistake an I/O read failure for "not found" or "corrupted" — preserve all files & enqueue retry.
            return recordArchiveFailureOnIOQueue(
                sessionId: sid,
                tripForDisplay: RecordedTrip(summary: packet.summary, trackPoints: []),
                frozenPacket: packet,
                error: ioError,
                initialAttempt: initialAttempt
            )
        case .notFound, .corrupted:
            break
        }

        // Merge persisted draft track.jsonl + frozen packet's unflushed tail points with strict integrity verification.
        switch mergePersistedAndTailTrackPointsOnIOQueue(packet: packet) {
        case .failure(let mergeError):
            // NEVER write a partial formal file, NEVER delete/quarantine draft, NEVER drop frozen packet!
            return recordArchiveFailureOnIOQueue(
                sessionId: sid,
                tripForDisplay: RecordedTrip(summary: packet.summary, trackPoints: []),
                frozenPacket: packet,
                error: mergeError,
                initialAttempt: initialAttempt
            )
        case .success(let mergedPoints):
            let fullTrip = RecordedTrip(summary: packet.summary, trackPoints: mergedPoints)
            return saveTripWithRetryOnIOQueue(fullTrip, frozenPacket: nil, initialAttempt: initialAttempt)
        }
    }

    private func mergePersistedAndTailTrackPointsOnIOQueue(
        packet: FrozenTripArchivePacket
    ) -> Result<[TripTrackPoint], TripPersistenceError> {
        let sid = packet.sessionId
        let trackURL = draftTrackURL(for: sid)
        let tailPoints = packet.tailTrackPoints
        let maxTailSeq = tailPoints.map(\.seq).max() ?? 0
        let expectedTotal = max(packet.totalTrackPointCount, max(packet.lastFlushedSequence, maxTailSeq))

        var bySeq: [Int: TripTrackPoint] = [:]
        switch parseTrackJSONLOnIOQueue(at: trackURL, truncateCorruptedTail: false) {
        case .ioFailure(let ioError):
            // Real I/O error (e.g. EIO/EACCES) MUST NEVER be treated as an empty track!
            return .failure(ioError)
        case .notFound:
            if packet.lastFlushedSequence > 0 {
                return .failure(
                    .ioFailed(
                        underlyingMessage: "草稿轨迹文件缺失（预期已刷盘 \(packet.lastFlushedSequence) 个轨迹点），已保留现场供重试"
                    )
                )
            }
            bySeq.reserveCapacity(tailPoints.count)
        case .corrupted(let reason):
            if packet.lastFlushedSequence > 0 {
                return .failure(.corruptedFile(fileName: trackURL.lastPathComponent, reason: reason))
            }
            bySeq.reserveCapacity(tailPoints.count)
        case .valid(let parsed):
            if packet.lastFlushedSequence > 0 && parsed.maxValidSequence < packet.lastFlushedSequence {
                return .failure(
                    .ioFailed(
                        underlyingMessage: "草稿轨迹不完整（磁盘仅 \(parsed.maxValidSequence) 点，预期至少 \(packet.lastFlushedSequence) 点）"
                    )
                )
            }
            bySeq.reserveCapacity(parsed.points.count + tailPoints.count)
            for item in parsed.points {
                bySeq[item.seq] = item.point
            }
        }

        for item in tailPoints {
            if bySeq[item.seq] == nil {
                bySeq[item.seq] = item.point
            }
        }

        if expectedTotal == 0 {
            return .success([])
        }

        var merged: [TripTrackPoint] = []
        merged.reserveCapacity(expectedTotal)
        for seq in 1...expectedTotal {
            guard let pt = bySeq[seq] else {
                return .failure(
                    .ioFailed(
                        underlyingMessage: "合并轨迹序号存在缺口（缺失序号 #\(seq)，共预期 \(expectedTotal) 点），已保留草稿供重试"
                    )
                )
            }
            merged.append(pt)
        }
        guard bySeq.count == expectedTotal else {
            return .failure(
                .ioFailed(
                    underlyingMessage: "合并轨迹点数不一致（实际 \(bySeq.count) 点，预期 \(expectedTotal) 点）"
                )
            )
        }
        return .success(merged)
    }

    private func saveTripWithRetryOnIOQueue(
        _ trip: RecordedTrip,
        frozenPacket: FrozenTripArchivePacket? = nil,
        initialAttempt: Bool
    ) -> Result<RecordedTrip, TripPersistenceError> {
        let sid = trip.id

        // Final anti-resurrection guard (R5-02): strictly validate Deleted/<sid>.deleted content.
        switch readLocalDeletionMarkerOnIOQueue(sessionId: sid) {
        case .loaded:
            activeRetryTimers[sid]?.cancel()
            activeRetryTimers.removeValue(forKey: sid)
            pendingRetryRecordsBySessionId.removeValue(forKey: sid)
            recoverableDraftsBySessionId.removeValue(forKey: sid)
            let err = TripPersistenceError.ioFailed(underlyingMessage: "该行程已被用户删除，禁止重新写入正式文件")
            lastErrorMessage = err.userFacingMessage
            emitStateOnIOQueue()
            return .failure(err)
        case .ioFailure(let err):
            lastErrorMessage = "无法校验删除标记（已暂停写入以保护数据）：\(deletionErrorDetail(err))"
            emitStateOnIOQueue()
            return .failure(err)
        case .notFound:
            break
        }

        // Always re-check higher-priority formal trip before final write so no recovery/retry path
        // can ever overwrite an existing valid formal trip or bypass an unreadable formal trip.
        switch recorderStore.findValidFormalTrip(sessionId: sid) {
        case .valid(let existingFormal):
            archivedSuccessSessionIds.insert(sid)
            uncertainHighPrioritySessionIds.remove(sid)
            activeRetryTimers[sid]?.cancel()
            activeRetryTimers.removeValue(forKey: sid)
            pendingRetryRecordsBySessionId.removeValue(forKey: sid)
            recoverableDraftsBySessionId.removeValue(forKey: sid)
            cleanupSessionArtifactsOnIOQueue(sessionId: sid)
            if pendingRetryRecordsBySessionId.isEmpty {
                lastErrorMessage = nil
            }
            emitStateOnIOQueue()
            return .success(existingFormal)
        case .ioFailure(let ioError):
            uncertainHighPrioritySessionIds.insert(sid)
            return recordArchiveFailureOnIOQueue(
                sessionId: sid,
                tripForDisplay: trip,
                frozenPacket: frozenPacket,
                error: ioError,
                initialAttempt: initialAttempt
            )
        case .notFound, .corrupted:
            break
        }

        do {
            _ = try recorderStore.save(trip, bypassMinimumDistance: true)
            archivedSuccessSessionIds.insert(sid)
            uncertainHighPrioritySessionIds.remove(sid)
            activeRetryTimers[sid]?.cancel()
            activeRetryTimers.removeValue(forKey: sid)
            pendingRetryRecordsBySessionId.removeValue(forKey: sid)
            recoverableDraftsBySessionId.removeValue(forKey: sid)
            cleanupSessionArtifactsOnIOQueue(sessionId: sid)
            if pendingRetryRecordsBySessionId.isEmpty {
                lastErrorMessage = nil
            }
            emitTripSavedOnIOQueue(trip)
            emitStateOnIOQueue()
            return .success(trip)
        } catch {
            let persistenceError = TripPersistenceError.classify(error)
            CustomDiagnosticLogStore.shared.log(
                level: .error,
                module: .tripIO,
                event: "archive_save_failed",
                message: "Formal trip archive save failed: \(persistenceError.userFacingMessage)",
                sessionId: sid,
                kv: [
                    "attempt": "\(initialAttempt)",
                    "error": error.localizedDescription
                ]
            )
            return recordArchiveFailureOnIOQueue(
                sessionId: sid,
                tripForDisplay: trip,
                frozenPacket: frozenPacket,
                error: persistenceError,
                initialAttempt: initialAttempt
            )
        }
    }

    private func recordArchiveFailureOnIOQueue(
        sessionId sid: String,
        tripForDisplay: RecordedTrip,
        frozenPacket: FrozenTripArchivePacket?,
        error persistenceError: TripPersistenceError,
        initialAttempt: Bool
    ) -> Result<RecordedTrip, TripPersistenceError> {
        let now = Date().timeIntervalSince1970
        let existing = pendingRetryRecordsBySessionId[sid]
        var record = PendingRetryTripRecord(
            trip: existing?.frozenPacket == nil && frozenPacket == nil ? tripForDisplay : (existing?.trip ?? tripForDisplay),
            frozenPacket: frozenPacket ?? existing?.frozenPacket,
            retryCount: existing?.retryCount ?? 0,
            lastErrorMessage: persistenceError.userFacingMessage,
            createdAt: existing?.createdAt ?? now,
            lastAttemptAt: now
        )
        if !initialAttempt {
            record.retryCount += 1
        }
        pendingRetryRecordsBySessionId[sid] = record
        lastErrorMessage = persistenceError.userFacingMessage

        // Best-effort persist immutable PendingRetry copy to disk; if disk is full/unwritable,
        // it remains safely in `pendingRetryRecordsBySessionId` in memory.
        persistPendingRetryRecordBestEffortOnIOQueue(record)

        // Schedule automatic backoff retry if attempts remain.
        if record.retryCount < config.maxAutoRetries {
            scheduleAutoRetryOnIOQueue(sessionId: sid, attemptIndex: record.retryCount)
        }
        emitStateOnIOQueue()
        return .failure(persistenceError)
    }

    private func scheduleAutoRetryOnIOQueue(sessionId: String, attemptIndex: Int) {
        activeRetryTimers[sessionId]?.cancel()
        let intervals = config.retryBackoffIntervalsSec
        let delay: TimeInterval
        if intervals.isEmpty {
            delay = 2.0
        } else {
            let clampedIndex = min(max(0, attemptIndex), intervals.count - 1)
            delay = max(0.005, intervals[clampedIndex])
        }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.activeRetryTimers.removeValue(forKey: sessionId)
            guard let record = self.pendingRetryRecordsBySessionId[sessionId] else { return }
            if let frozenPacket = record.frozenPacket {
                _ = self.archiveFrozenPacketOnIOQueue(frozenPacket, initialAttempt: false)
            } else {
                _ = self.saveTripWithRetryOnIOQueue(record.trip, frozenPacket: nil, initialAttempt: false)
            }
        }
        activeRetryTimers[sessionId] = work
        ioQueue.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func persistPendingRetryRecordBestEffortOnIOQueue(_ record: PendingRetryTripRecord) {
        do {
            try fileSystem.createDirectory(at: pendingRetriesRootURL, fileProtection: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(record)
            try fileSystem.writeAtomic(data, to: pendingRetryURL(for: record.id), fileProtection: true)
        } catch {
            // Disk may be full or permission-denied; in-memory `pendingRetryRecordsBySessionId` remains intact.
        }
    }

    /// Reads a pending-retry copy from memory or disk (`PendingRetries/<sessionId>.json`),
    /// strictly distinguishing `.valid`, `.notFound`, `.corrupted`, and `.ioFailure`.
    private func readPendingRetryRecordOnIOQueue(sessionId: String) -> TripFileReadOutcome<PendingRetryTripRecord> {
        if let inMem = pendingRetryRecordsBySessionId[sessionId] {
            return .valid(inMem)
        }
        let url = pendingRetryURL(for: sessionId)
        let data: Data
        do {
            data = try fileSystem.readData(from: url)
        } catch {
            if TripPersistenceError.isFileNotFoundError(error) {
                return .notFound
            }
            return .ioFailure(TripPersistenceError.classify(error))
        }
        let decoder = JSONDecoder()
        if let record = try? decoder.decode(PendingRetryTripRecord.self, from: data),
           record.id == sessionId,
           ((record.frozenPacket.map { $0.sessionId == sessionId && TripRecorderStore.isValidSummary($0.summary) } ?? false)
            || TripRecorderStore.isValidRecordedTrip(record.trip, expectedSessionId: sessionId)) {
            return .valid(record)
        }
        if let rawTrip = TripRecorderStore.decodeValidTrip(from: data, expectedSessionId: sessionId) {
            return .valid(
                PendingRetryTripRecord(
                    trip: rawTrip,
                    retryCount: 0,
                    lastErrorMessage: "待重试保存的行程"
                )
            )
        }
        return .corrupted(reason: "待重试副本 JSON 损坏或 sessionId 不匹配")
    }

    /// Removes ONLY draft artifacts and draft caches for `sessionId` (never touches `PendingRetries`).
    private func cleanupDraftOnlyOnIOQueue(sessionId: String) {
        lastFlushBySessionId.removeValue(forKey: sessionId)
        diskTrackWatermarkBySessionId.removeValue(forKey: sessionId)
        validatedTrackFileSessionIds.remove(sessionId)
        draftNeedsDiskRescanSessionIds.remove(sessionId)
        draftFlushFailureCountBySessionId.removeValue(forKey: sessionId)
        draftFlushNextAllowedAtBySessionId.removeValue(forKey: sessionId)

        let draftDir = draftDirectoryURL(for: sessionId)
        if fileSystem.fileExists(at: draftDir) {
            try? fileSystem.removeItem(at: draftDir)
        }
    }

    /// Removes ONLY pending-retry artifacts for `sessionId` (never touches `Drafts`).
    private func cleanupPendingRetryOnlyOnIOQueue(sessionId: String) {
        let retryURL = pendingRetryURL(for: sessionId)
        if fileSystem.fileExists(at: retryURL) {
            try? fileSystem.removeItem(at: retryURL)
        }
    }

    /// Removes both pending-retry and draft artifacts ONLY after a valid formal trip is confirmed on disk.
    private func cleanupSessionArtifactsOnIOQueue(sessionId: String) {
        uncertainHighPrioritySessionIds.remove(sessionId)
        cleanupPendingRetryOnlyOnIOQueue(sessionId: sessionId)
        cleanupDraftOnlyOnIOQueue(sessionId: sessionId)
    }

    // MARK: - Deletion Tombstone & Unified Formal Trip Deletion

    private func readLocalDeletionMarkerOnIOQueue(sessionId: String) -> LocalDeletionMarkerReadOutcome {
        TripFolderSyncEngine.readLocalDeletionMarkerOutcome(
            sessionId: sessionId,
            in: recorderStore.directoryURL,
            fileSystem: fileSystem
        )
    }

    private func hasValidDeletionTombstoneOnIOQueue(sessionId: String) -> Bool {
        if case .loaded = readLocalDeletionMarkerOnIOQueue(sessionId: sessionId) {
            return true
        }
        return false
    }

    /// R6-01: Marker read I/O errors (e.g. EIO) MUST be treated as uncertain/evidence-retained,
    /// never as "marker does not exist".
    private func deletionMarkerPreservedOnIOQueue(sessionId: String, step2Succeeded: Bool) -> Bool {
        switch readLocalDeletionMarkerOnIOQueue(sessionId: sessionId) {
        case .loaded, .ioFailure:
            return true
        case .notFound:
            return step2Succeeded
        }
    }

    private func writeDeletionTombstoneOnIOQueue(
        sessionId: String,
        scopeId: String? = nil,
        transactionId: String? = nil,
        stage: String? = "local_delete_intent"
    ) -> TripPersistenceError? {
        do {
            try fileSystem.createDirectory(at: deletedMarkersRootURL, fileProtection: true)
            let record = LocalDeletionMarkerRecord(
                sessionId: sessionId,
                deletedAt: Date().timeIntervalSince1970,
                scopeId: scopeId,
                transactionId: transactionId,
                stage: stage
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let payload = try encoder.encode(record)
            try fileSystem.writeAtomic(payload, to: deletedMarkerURL(for: sessionId), fileProtection: true)
            return nil
        } catch {
            return TripPersistenceError.classify(error)
        }
    }

    private func removeDeletionTombstoneOnIOQueue(sessionId: String) {
        let directURL = deletedMarkerURL(for: sessionId)
        let safeURL = TripFolderSyncEngine.tombstoneFileURL(for: sessionId, in: recorderStore.directoryURL)
        for url in (directURL == safeURL ? [directURL] : [directURL, safeURL]) {
            try? fileSystem.removeItem(at: url)
        }
    }

    private func deletionErrorDetail(_ error: TripPersistenceError) -> String {
        switch error {
        case .outOfSpace:
            return "设备存储空间不足，请清理空间后重试"
        case .permissionDenied:
            return "存储权限或系统文件保护受限，请解锁设备或检查权限后重试"
        case .encodingFailed:
            return "数据编码失败"
        case .corruptedFile(let fileName, let reason):
            return reason.isEmpty ? "文件损坏（\(fileName)）" : "文件损坏（\(fileName)：\(reason)）"
        case .ioFailed(let detail):
            return detail.isEmpty ? "磁盘读写失败" : detail
        }
    }

    private func clearDraftMemoryCachesOnIOQueue(sessionId: String) {
        lastFlushBySessionId.removeValue(forKey: sessionId)
        diskTrackWatermarkBySessionId.removeValue(forKey: sessionId)
        validatedTrackFileSessionIds.remove(sessionId)
        draftNeedsDiskRescanSessionIds.remove(sessionId)
        draftFlushFailureCountBySessionId.removeValue(forKey: sessionId)
        draftFlushNextAllowedAtBySessionId.removeValue(forKey: sessionId)
    }

    /// Strictly attempts to remove both `PendingRetries/<sid>.json` and `Drafts/<sid>/`.
    /// Never swallows non-ENOENT errors; returns the first encountered `TripPersistenceError` (if any).
    private func tryRemoveAuxiliaryArtifactsStrictOnIOQueue(sessionId: String) -> TripPersistenceError? {
        var firstError: TripPersistenceError? = nil

        let retryURL = pendingRetryURL(for: sessionId)
        if fileSystem.fileExists(at: retryURL) {
            do {
                try fileSystem.removeItem(at: retryURL)
            } catch {
                if !TripPersistenceError.isFileNotFoundError(error) {
                    firstError = firstError ?? TripPersistenceError.classify(error)
                }
            }
        }

        let draftDir = draftDirectoryURL(for: sessionId)
        if fileSystem.fileExists(at: draftDir) {
            do {
                try fileSystem.removeItem(at: draftDir)
            } catch {
                if !TripPersistenceError.isFileNotFoundError(error) {
                    firstError = firstError ?? TripPersistenceError.classify(error)
                }
            }
        }

        return firstError
    }

    /// Unified deletion entry point for a formal trip by `sessionId`.
    /// Coordinates formal file deletion, memory retry state/timer cancellation, auxiliary artifact cleanup
    /// (`PendingRetries` + `Drafts`), and persistent deletion tombstones so failed auxiliary cleanup
    /// can NEVER resurrect a user-deleted trip on restart.
    public func deleteFormalTripAsync(
        sessionId: String,
        completion: (@Sendable (Result<TripDeletionOutcome, TripPersistenceError>) -> Void)? = nil
    ) {
        ioQueue.async { [weak self] in
            guard let self else {
                completion?(.failure(.ioFailed(underlyingMessage: "草稿协调器已释放")))
                return
            }
            let result = self.deleteFormalTripOnIOQueue(sessionId: sessionId)
            completion?(result)
        }
    }

    @discardableResult
    public func deleteFormalTripSync(sessionId: String) -> Result<TripDeletionOutcome, TripPersistenceError> {
        ioQueue.sync {
            deleteFormalTripOnIOQueue(sessionId: sessionId)
        }
    }

    private func deleteFormalTripOnIOQueue(sessionId: String) -> Result<TripDeletionOutcome, TripPersistenceError> {
        // Step 1: Non-destructive pre-check on formal trip readability before persisting tombstone or deleting data.
        if case .ioFailure(let ioError) = recorderStore.findValidFormalTrip(sessionId: sessionId) {
            lastErrorMessage = "删除未提交（无法读取原始行程，原始数据已保留，请排查磁盘空间或权限后重试）：\(deletionErrorDetail(ioError))"
            emitStateOnIOQueue()
            return .failure(ioError)
        }

        // Step 1.2 (R6-02a / R6-02b): Inspect existing local deletion marker before starting a new
        // cloud transaction so an unfinished attributed deletion (same scope or prior unbound/switched scope)
        // is never overwritten or lost. Read I/O errors fail-closed.
        let existingAttributedMarker: LocalDeletionMarkerRecord?
        switch readLocalDeletionMarkerOnIOQueue(sessionId: sessionId) {
        case .ioFailure(let markerErr):
            lastErrorMessage = "删除未提交（无法读取现有删除标记，原始数据已保留，请排查磁盘空间或权限后重试）：\(deletionErrorDetail(markerErr))"
            emitStateOnIOQueue()
            return .failure(markerErr)
        case .loaded(let marker):
            existingAttributedMarker = marker.hasAttributedTransaction ? marker : nil
        case .notFound:
            existingAttributedMarker = nil
        }

        let cloudHooks = callbackLock.withLock { _cloudDeletionHooks }
        let rawTxContext = cloudHooks?.begin(sessionId)
        let preserveCrossScopeMarker = (existingAttributedMarker != nil && existingAttributedMarker?.scopeId != rawTxContext?.scopeId)
        let reuseSameScope = (!preserveCrossScopeMarker && existingAttributedMarker != nil && existingAttributedMarker?.scopeId == rawTxContext?.scopeId)

        // R7-01 (P0):
        // - Cross-scope retry (`preserveCrossScopeMarker == true`): NEVER prepare, commit, rollback, or
        //   release a transaction on the newly bound scope; continue original scope attribution exclusively.
        // - Same-scope retry (`reuseSameScope == true`): Reuse the original marker's `transactionId`
        //   across `prepare`, `commit`, `rollback`, and `releaseActive` so the full transaction lifecycle
        //   shares a single consistent `transactionId`.
        let txContext: TripDeleteTransactionContext?
        if preserveCrossScopeMarker {
            txContext = nil
        } else if reuseSameScope, let rawTx = rawTxContext, let origTx = existingAttributedMarker?.transactionId {
            txContext = TripDeleteTransactionContext(
                sessionId: rawTx.sessionId,
                scopeId: rawTx.scopeId,
                bindingStatus: rawTx.bindingStatus,
                bindingEpoch: rawTx.bindingEpoch,
                transactionId: origTx
            )
        } else {
            txContext = rawTxContext
        }

        // Step 1.5 (R2-03 / R3-01 Phase 1 / R7-01): Atomically persist a `.preparing` marker bound to
        // `txContext` (`scopeId`, `bindingEpoch`, `transactionId`) BEFORE ANY local destructive deletion.
        // Skipped completely when `preserveCrossScopeMarker == true` so switching folders never pollutes
        // or authorizes deletion on the new scope.
        if let cloudHooks, let txContext {
            do {
                try cloudHooks.prepare(txContext)
            } catch {
                let err = TripPersistenceError.classify(error)
                lastErrorMessage = "删除未提交（云端待删除标记写入失败，原始数据已保留，请排查磁盘空间或权限后重试）：\(deletionErrorDetail(err))"
                emitStateOnIOQueue()
                return .failure(err)
            }
        }

        // Step 2: Atomically persist local crash-recovery deletion tombstone FIRST before ANY destructive deletion.
        // Persists `(scopeId, transactionId, stage: "local_delete_intent")` (R4-02) as the durable commit boundary.
        // R6-02b / R7-01: If an unfinished attributed marker belongs to a DIFFERENT scope (e.g. folder unbound or switched),
        // preserve it untouched so the original scope's `.preparing` transaction is never orphaned.
        let localMarkerCommittedForCurrentTx: Bool
        if preserveCrossScopeMarker {
            localMarkerCommittedForCurrentTx = false
        } else {
            if let tombstoneError = writeDeletionTombstoneOnIOQueue(
                sessionId: sessionId,
                scopeId: txContext?.scopeId,
                transactionId: txContext?.transactionId,
                stage: "local_delete_intent"
            ) {
                if let txContext {
                    if reuseSameScope {
                        // R6-02a & R7-01: Original marker already committed Step 2 in the prior attempt;
                        // release only the active lease with the original transactionId and NEVER roll back `.preparing`.
                        cloudHooks?.releaseActive?(txContext)
                    } else {
                        cloudHooks?.rollback(txContext)
                    }
                }
                lastErrorMessage = "删除未提交（删除标记写入失败，原始数据已保留，请排查磁盘空间或权限后重试）：\(deletionErrorDetail(tombstoneError))"
                emitStateOnIOQueue()
                return .failure(tombstoneError)
            }
            localMarkerCommittedForCurrentTx = true
        }

        // Step 3: Delete formal trip file(s).
        // R4-02 & R6-01 commit-boundary law: Once Step 2 (`Deleted/<sid>.deleted`) succeeds for the current
        // transaction, a Step 3 `removeItem` failure MUST NOT roll back `.preparing` (even if re-reading the
        // marker hits EIO); release only the in-process active token so subsequent recovery/sync upgrades
        // `.preparing` -> `.committed` without resurrection.
        do {
            try recorderStore.delete(tripId: sessionId, notifySyncHooks: cloudHooks == nil && !preserveCrossScopeMarker)
        } catch {
            let err = TripPersistenceError.classify(error)
            if let txContext {
                if localMarkerCommittedForCurrentTx {
                    cloudHooks?.releaseActive?(txContext)
                } else {
                    cloudHooks?.rollback(txContext)
                }
            }
            let tombstonePersisted = localMarkerCommittedForCurrentTx
                || preserveCrossScopeMarker
                || deletionMarkerPreservedOnIOQueue(sessionId: sessionId, step2Succeeded: localMarkerCommittedForCurrentTx)
            if tombstonePersisted {
                lastErrorMessage = "删除行程文件失败（已记录防恢复删除标记，后续重启或重试将继续补清）：\(deletionErrorDetail(err))"
            } else {
                lastErrorMessage = "删除未提交（删除标记未落盘，原始数据已保留，请排查磁盘空间或权限后重试）：\(deletionErrorDetail(err))"
            }
            emitStateOnIOQueue()
            return .failure(err)
        }

        // Step 3.5 (R2-03 / R3-01 Phase 2): Local formal delete succeeded -> atomically commit cloud pending deletion
        // using the frozen `txContext` (so folder switches or unbinds never cross-contaminate another scope).
        var cloudCommitError: TripPersistenceError? = nil
        if let cloudHooks, let txContext {
            do {
                try cloudHooks.commit(txContext)
            } catch {
                cloudCommitError = TripPersistenceError.classify(error)
                // P1-02: `commitPendingDeletion` preserves the active lease on I/O failure so retries
                // never double-release; explicitly release this holder's lease once via hooks so
                // crash-recovery reconciliation can still promote the prepared deletion.
                cloudHooks.releaseActive?(txContext)
            }
        }

        // Step 3.6 (R6-02b): If a prior scope's attributed marker was preserved across unbind or folder switch,
        // promote that original scope's matching `.preparing` record to `.committed` before removing the marker.
        if preserveCrossScopeMarker,
           let origScope = existingAttributedMarker?.scopeId,
           let origTx = existingAttributedMarker?.transactionId {
            do {
                _ = try TripSyncOutboxStore(
                    storageDirectory: recorderStore.directoryURL,
                    fileSystem: fileSystem
                ).promotePreparedDeletionIfMatching(
                    sessionId: sessionId,
                    scopeId: origScope,
                    transactionId: origTx
                )
            } catch {
                cloudCommitError = cloudCommitError ?? TripPersistenceError.classify(error)
            }
        }

        // Step 4: Cancel in-memory retry timers & purge in-memory state for this sessionId.
        activeRetryTimers[sessionId]?.cancel()
        activeRetryTimers.removeValue(forKey: sessionId)
        pendingRetryRecordsBySessionId.removeValue(forKey: sessionId)
        recoverableDraftsBySessionId.removeValue(forKey: sessionId)
        archivedSuccessSessionIds.remove(sessionId)
        uncertainHighPrioritySessionIds.remove(sessionId)
        clearDraftMemoryCachesOnIOQueue(sessionId: sessionId)

        // Step 5: Strictly clean auxiliary files (PendingRetries + Drafts).
        let auxError = tryRemoveAuxiliaryArtifactsStrictOnIOQueue(sessionId: sessionId)
        let reportedError = auxError ?? cloudCommitError

        if let reportedError {
            // R5-01 & R6-01: Keep Deleted/<sid>.deleted intact whenever auxError OR cloudCommitError occurred
            // so durable local deletion intent evidence is NEVER prematurely removed before Outbox reaches COMMITTED.
            let tombstonePersisted = deletionMarkerPreservedOnIOQueue(
                sessionId: sessionId,
                step2Succeeded: localMarkerCommittedForCurrentTx || preserveCrossScopeMarker
            )
            if auxError != nil {
                if tombstonePersisted {
                    lastErrorMessage = "行程已删除，但辅助缓存清理失败（已记录防恢复删除标记，后续重启或重试将继续补清）：\(deletionErrorDetail(reportedError))"
                } else {
                    lastErrorMessage = "删除未完全提交（删除标记未落盘，辅助缓存清理失败，请排查磁盘空间或权限后重试）：\(deletionErrorDetail(reportedError))"
                }
            } else {
                lastErrorMessage = "本地行程已删除，云端删除确认待补偿（已保留本地删除事务证据）：\(deletionErrorDetail(reportedError))"
            }
            emitStateOnIOQueue()
            return .success(
                TripDeletionOutcome(
                    sessionId: sessionId,
                    auxiliaryCleanupError: reportedError,
                    tombstonePersisted: tombstonePersisted
                )
            )
        }

        // Step 6: Both formal file and all auxiliary artifacts confirmed absent -> safe to remove deletion tombstone.
        removeDeletionTombstoneOnIOQueue(sessionId: sessionId)
        if pendingRetryRecordsBySessionId.isEmpty {
            lastErrorMessage = nil
        }
        emitStateOnIOQueue()
        return .success(
            TripDeletionOutcome(
                sessionId: sessionId,
                auxiliaryCleanupError: nil,
                tombstonePersisted: false
            )
        )
    }

    // MARK: - Unified Startup Recovery Arbitration

    /// Runs unified startup recovery arbitration asynchronously on `ioQueue`.
    public func performStartupRecoveryAsync(
        now: TimeInterval = Date().timeIntervalSince1970,
        completion: (@Sendable (TripRecoveryReport) -> Void)? = nil
    ) {
        ioQueue.async { [weak self] in
            guard let self else { return }
            let report = self.performStartupRecoveryOnIOQueue(now: now)
            completion?(report)
        }
    }

    /// Runs unified startup recovery arbitration synchronously on `ioQueue` (convenient for cold start & tests).
    @discardableResult
    public func performStartupRecoverySync(now: TimeInterval = Date().timeIntervalSince1970) -> TripRecoveryReport {
        ioQueue.sync {
            performStartupRecoveryOnIOQueue(now: now)
        }
    }

    private func performStartupRecoveryOnIOQueue(now: TimeInterval) -> TripRecoveryReport {
        var autoRecoveredIds: [String] = []
        var cleanedRedundantIds: [String] = []
        var newQuarantined: [QuarantinedTripArtifact] = []
        var recoveryErrors: [String] = []
        var recoveryIOErrorMessage: String? = nil

        // Ensure storage directories exist with proper file protection.
        try? fileSystem.createDirectory(at: recorderStore.directoryURL, fileProtection: true)
        try? fileSystem.createDirectory(at: draftsRootURL, fileProtection: true)
        try? fileSystem.createDirectory(at: pendingRetriesRootURL, fileProtection: true)

        // 0. Strictly validate persistent deletion markers under `Deleted/*.deleted` (R5-02).
        // NEVER rely on `fileExists` alone, and NEVER execute destructive deletion from corrupted/unreadable markers.
        let validMarkers: [LocalDeletionMarkerRecord]
        let markerFailures: [LocalDeletionMarkerFailure]
        switch TripFolderSyncEngine.scanLocalDeletionMarkersOutcome(
            in: recorderStore.directoryURL,
            fileSystem: fileSystem
        ) {
        case .scanned(let markers, let failures):
            validMarkers = markers
            markerFailures = failures
        case .directoryFailure(let tombstoneScanError):
            let msg = "无法读取删除标记目录，已暂停启动自动恢复与清理以防止误恢复已删除行程：\(deletionErrorDetail(tombstoneScanError))"
            recoveryErrors.append(msg)
            recoveryIOErrorMessage = msg
            lastErrorMessage = msg
            emitStateOnIOQueue()
            return TripRecoveryReport(
                autoRecoveredTripIds: [],
                cleanedRedundantSessionIds: [],
                recoverableDrafts: recoverableDraftsBySessionId.values.sorted { $0.startedAt > $1.startedAt },
                pendingFailedTrips: pendingRetryRecordsBySessionId.values.sorted { $0.createdAt > $1.createdAt },
                quarantinedArtifacts: [],
                errors: recoveryErrors
            )
        }

        var failedMarkerSessionIds: Set<String> = []
        for failure in markerFailures {
            if !failure.fileStem.isEmpty {
                failedMarkerSessionIds.insert(failure.fileStem)
                uncertainHighPrioritySessionIds.insert(failure.fileStem)
            }
            let msg = "删除标记文件校验失败，已保留原始数据与现场（\(failure.fileName)）：\(deletionErrorDetail(failure.error))"
            recoveryErrors.append(msg)
            recoveryIOErrorMessage = recoveryIOErrorMessage ?? msg
        }

        var deletedSessionIds: Set<String> = []
        let outboxForPromotion = TripSyncOutboxStore(
            storageDirectory: recorderStore.directoryURL,
            fileSystem: fileSystem
        )
        for marker in validMarkers {
            let deletedSid = marker.sessionId
            if failedMarkerSessionIds.contains(deletedSid) {
                continue
            }
            deletedSessionIds.insert(deletedSid)

            activeRetryTimers[deletedSid]?.cancel()
            activeRetryTimers.removeValue(forKey: deletedSid)
            pendingRetryRecordsBySessionId.removeValue(forKey: deletedSid)
            recoverableDraftsBySessionId.removeValue(forKey: deletedSid)
            archivedSuccessSessionIds.remove(deletedSid)
            uncertainHighPrioritySessionIds.remove(deletedSid)
            clearDraftMemoryCachesOnIOQueue(sessionId: deletedSid)

            // R3-02: Startup recovery tombstone cleanup is strictly local maintenance.
            // NEVER trigger `onTripDeleted` here, or a historical `Deleted/` tombstone from Folder A
            // (or an unbound session) would pollute the currently bound Folder B's outbox.
            var formalDeleteError: TripPersistenceError? = nil
            do {
                try recorderStore.delete(tripId: deletedSid, notifySyncHooks: false)
            } catch {
                formalDeleteError = TripPersistenceError.classify(error)
            }

            let auxErr = tryRemoveAuxiliaryArtifactsStrictOnIOQueue(sessionId: deletedSid)
            let markerDetachErr = detachManualMarkersForDiscardedSessionOnIOQueue(deletedSid)

            // R5-01: If this valid marker carries an attributed `(scopeId, transactionId, stage == "local_delete_intent")`,
            // advance any matching `.preparing` outbox entry in `marker.scopeId` to `.committed` BEFORE removing
            // `Deleted/<sid>.deleted`, so Order B (`startupRecovery -> syncNow`) never loses transaction evidence.
            var outboxPromoteError: TripPersistenceError? = nil
            if formalDeleteError == nil && auxErr == nil,
               marker.hasAttributedTransaction,
               let markerScopeId = marker.scopeId,
               let markerTxId = marker.transactionId {
                do {
                    _ = try outboxForPromotion.promotePreparedDeletionIfMatching(
                        sessionId: deletedSid,
                        scopeId: markerScopeId,
                        transactionId: markerTxId,
                        now: now
                    )
                } catch {
                    outboxPromoteError = TripPersistenceError.classify(error)
                }
            }

            if formalDeleteError == nil && auxErr == nil && markerDetachErr == nil && outboxPromoteError == nil {
                removeDeletionTombstoneOnIOQueue(sessionId: deletedSid)
                cleanedRedundantIds.append(deletedSid)
            } else if let cleanupErr = formalDeleteError ?? auxErr ?? markerDetachErr ?? outboxPromoteError {
                let msg = "已提交删除的行程补清未完成（已保留防恢复删除标记，后续重启或重试将继续补清）：\(deletionErrorDetail(cleanupErr))"
                recoveryErrors.append(msg)
                recoveryIOErrorMessage = recoveryIOErrorMessage ?? msg
            }
        }

        // 1. Scan formal `trip_*.json` files with strict validation (separating I/O failures from corruption).
        let formalScan = recorderStore.scanFormalTripFiles()
        var validFormalIds = Set(formalScan.validBySessionId.keys)

        // Real I/O read failures (EIO/EACCES) MUST NEVER be quarantined or deleted — preserve files & surface error.
        var uncertainFormalPrefixes: Set<String> = []
        var hasUnclassifiedFormalIOFailure = false
        for failure in formalScan.ioFailures {
            recoveryIOErrorMessage = recoveryIOErrorMessage ?? failure.error.userFacingMessage
            if let prefix = failure.sessionIdPrefixHint {
                uncertainFormalPrefixes.insert(prefix)
            } else {
                hasUnclassifiedFormalIOFailure = true
            }
        }

        // Only genuinely corrupted formal files (bytes read OK, decode/validation failed) are quarantined.
        for corrupted in formalScan.corruptedFiles {
            if let qURL = recorderStore.quarantineItem(at: corrupted.url, now: now) {
                newQuarantined.append(
                    QuarantinedTripArtifact(
                        originalFileName: corrupted.url.lastPathComponent,
                        quarantinedURL: qURL,
                        reason: corrupted.reason
                    )
                )
            }
        }

        // 2. Scan `PendingRetries/*.json`
        var validPendingFromDisk: [String: PendingRetryTripRecord] = [:]
        var uncertainPendingSessionIds: Set<String> = []
        if fileSystem.fileExists(at: pendingRetriesRootURL) {
            let retryFiles: [URL]
            do {
                retryFiles = try fileSystem.contentsOfDirectory(at: pendingRetriesRootURL)
            } catch {
                if !TripPersistenceError.isFileNotFoundError(error) {
                    let classified = TripPersistenceError.classify(error)
                    recoveryIOErrorMessage = recoveryIOErrorMessage ?? classified.userFacingMessage
                }
                retryFiles = []
            }
            let decoder = JSONDecoder()
            for url in retryFiles where url.pathExtension.lowercased() == "json" {
                let expectedId = url.deletingPathExtension().lastPathComponent
                if deletedSessionIds.contains(expectedId) || failedMarkerSessionIds.contains(expectedId) {
                    continue // Deleted or uncertain marker -> preserve untouched.
                }
                let data: Data
                do {
                    data = try fileSystem.readData(from: url)
                } catch {
                    if TripPersistenceError.isFileNotFoundError(error) {
                        continue
                    }
                    // I/O read failure -> preserve file intact, mark uncertain high-priority state, never quarantine!
                    uncertainPendingSessionIds.insert(expectedId)
                    uncertainHighPrioritySessionIds.insert(expectedId)
                    let classified = TripPersistenceError.classify(error)
                    recoveryIOErrorMessage = recoveryIOErrorMessage ?? classified.userFacingMessage
                    continue
                }
                if let record = try? decoder.decode(PendingRetryTripRecord.self, from: data),
                   record.id == expectedId,
                   ((record.frozenPacket.map { $0.sessionId == expectedId && TripRecorderStore.isValidSummary($0.summary) } ?? false) || TripRecorderStore.isValidRecordedTrip(record.trip, expectedSessionId: expectedId)) {
                    validPendingFromDisk[expectedId] = record
                } else if let rawTrip = TripRecorderStore.decodeValidTrip(from: data, expectedSessionId: expectedId) {
                    validPendingFromDisk[expectedId] = PendingRetryTripRecord(
                        trip: rawTrip,
                        retryCount: 0,
                        lastErrorMessage: "待重试保存的行程"
                    )
                } else {
                    if let qURL = recorderStore.quarantineItem(at: url, now: now) {
                        newQuarantined.append(
                            QuarantinedTripArtifact(
                                originalFileName: url.lastPathComponent,
                                quarantinedURL: qURL,
                                reason: "待重试副本 JSON 损坏或 sessionId 不匹配"
                            )
                        )
                    }
                }
            }
        }

        // Arbitrate PendingRetries against valid formal trips (re-checking formal uncertainty before any write!)
        for (sid, record) in validPendingFromDisk {
            if validFormalIds.contains(sid) {
                // Valid formal trip exists -> source of truth; clean up redundant pending retry & draft.
                cleanupSessionArtifactsOnIOQueue(sessionId: sid)
                pendingRetryRecordsBySessionId.removeValue(forKey: sid)
                cleanedRedundantIds.append(sid)
            } else if hasUnclassifiedFormalIOFailure || uncertainFormalPrefixes.contains(String(sid.prefix(8))) {
                // Formal trip readability is uncertain for this session -> DO NOT overwrite; keep pending retry!
                uncertainHighPrioritySessionIds.insert(sid)
                pendingRetryRecordsBySessionId[sid] = record
            } else if let frozenPacket = record.frozenPacket {
                // Pending retry holds a frozen packet whose prior merge failed -> re-run full merge + save.
                switch archiveFrozenPacketOnIOQueue(frozenPacket, initialAttempt: false) {
                case .success:
                    validFormalIds.insert(sid)
                    autoRecoveredIds.append(sid)
                case .failure(let err):
                    recoveryIOErrorMessage = recoveryIOErrorMessage ?? err.userFacingMessage
                }
            } else {
                // No valid formal trip (e.g. previous write failed or formal file was corrupted & quarantined):
                // Attempt to restore from valid pending retry immediately (goes through formal pre-check).
                switch saveTripWithRetryOnIOQueue(record.trip, frozenPacket: nil, initialAttempt: false) {
                case .success:
                    validFormalIds.insert(sid)
                    autoRecoveredIds.append(sid)
                case .failure(let err):
                    recoveryIOErrorMessage = recoveryIOErrorMessage ?? err.userFacingMessage
                }
            }
        }

        // 3. Scan `Drafts/<sessionId>/`
        let activeSessionId = sessionHub.currentSessionId
        var discoveredDrafts: [String: RecoverableTripDraft] = [:]

        if fileSystem.fileExists(at: draftsRootURL) {
            let draftDirs: [URL]
            do {
                draftDirs = try fileSystem.contentsOfDirectory(at: draftsRootURL)
            } catch {
                if !TripPersistenceError.isFileNotFoundError(error) {
                    let classified = TripPersistenceError.classify(error)
                    recoveryIOErrorMessage = recoveryIOErrorMessage ?? classified.userFacingMessage
                }
                draftDirs = []
            }
            let decoder = JSONDecoder()
            for dirURL in draftDirs {
                let sid = dirURL.lastPathComponent
                if deletedSessionIds.contains(sid) || failedMarkerSessionIds.contains(sid) {
                    continue // Deleted or uncertain marker -> preserve untouched.
                }
                if sid == activeSessionId {
                    continue // Never touch currently active ride session
                }

                // If valid formal trip already exists for this sessionId, clean up redundant draft.
                if validFormalIds.contains(sid) {
                    cleanupSessionArtifactsOnIOQueue(sessionId: sid)
                    if !cleanedRedundantIds.contains(sid) {
                        cleanedRedundantIds.append(sid)
                    }
                    continue
                }

                // If a valid pending retry already owns this sessionId, keep pending retry as higher priority.
                if pendingRetryRecordsBySessionId[sid] != nil {
                    continue
                }

                // Track high-priority uncertainty for this session if formal or pending-retry read failed.
                if hasUnclassifiedFormalIOFailure
                    || uncertainFormalPrefixes.contains(String(sid.prefix(8)))
                    || uncertainPendingSessionIds.contains(sid) {
                    uncertainHighPrioritySessionIds.insert(sid)
                }

                let metaURL = dirURL.appendingPathComponent("meta.json")
                let trackURL = dirURL.appendingPathComponent("track.jsonl")

                // Read meta.json bytes first, separating I/O failure from missing/corrupted content.
                let metaData: Data
                do {
                    metaData = try fileSystem.readData(from: metaURL)
                } catch {
                    if TripPersistenceError.isFileNotFoundError(error) {
                        // Directory without meta.json -> quarantine whole folder if non-empty
                        if let qURL = recorderStore.quarantineItem(at: dirURL, now: now) {
                            newQuarantined.append(
                                QuarantinedTripArtifact(
                                    originalFileName: dirURL.lastPathComponent,
                                    quarantinedURL: qURL,
                                    reason: "草稿目录缺少 meta.json"
                                )
                            )
                        }
                    } else {
                        // Real I/O error reading meta.json -> preserve draft directory untouched, report error!
                        let classified = TripPersistenceError.classify(error)
                        recoveryIOErrorMessage = recoveryIOErrorMessage ?? classified.userFacingMessage
                    }
                    continue
                }

                guard let meta = try? decoder.decode(TripDraftMeta.self, from: metaData),
                      meta.isValid,
                      meta.sessionId == sid else {
                    if let qURL = recorderStore.quarantineItem(at: dirURL, now: now) {
                        newQuarantined.append(
                            QuarantinedTripArtifact(
                                originalFileName: dirURL.lastPathComponent,
                                quarantinedURL: qURL,
                                reason: "草稿 meta.json 校验失败或 sessionId 不一致"
                            )
                        )
                    }
                    continue
                }

                // Parse track.jsonl strictly separating .notFound, .ioFailure, .corrupted, and .valid.
                switch parseTrackJSONLOnIOQueue(at: trackURL, truncateCorruptedTail: true) {
                case .ioFailure(let ioError):
                    // NEVER treat I/O error as 0-point empty track, NEVER quarantine/delete draft!
                    recoveryIOErrorMessage = recoveryIOErrorMessage ?? ioError.userFacingMessage
                    discoveredDrafts[sid] = RecoverableTripDraft(
                        sessionId: sid,
                        meta: meta,
                        trackPointCount: max(0, meta.checkpointSequence),
                        actualMaxSequence: max(0, meta.checkpointSequence),
                        hadCorruptedTrackTail: false
                    )
                    continue
                case .corrupted(let reason):
                    recoveryIOErrorMessage = recoveryIOErrorMessage ?? TripPersistenceError.corruptedFile(
                        fileName: trackURL.lastPathComponent,
                        reason: reason
                    ).userFacingMessage
                    discoveredDrafts[sid] = RecoverableTripDraft(
                        sessionId: sid,
                        meta: meta,
                        trackPointCount: max(0, meta.checkpointSequence),
                        actualMaxSequence: max(0, meta.checkpointSequence),
                        hadCorruptedTrackTail: true
                    )
                    continue
                case .notFound:
                    if meta.checkpointSequence > 0 {
                        recoveryIOErrorMessage = recoveryIOErrorMessage ?? TripPersistenceError.ioFailed(
                            underlyingMessage: "草稿轨迹文件缺失（预期 \(meta.checkpointSequence) 点）"
                        ).userFacingMessage
                        discoveredDrafts[sid] = RecoverableTripDraft(
                            sessionId: sid,
                            meta: meta,
                            trackPointCount: meta.checkpointSequence,
                            actualMaxSequence: 0,
                            hadCorruptedTrackTail: false
                        )
                        continue
                    }
                    if meta.distanceKm < config.minimumRecoverableDistanceKm {
                        try? fileSystem.removeItem(at: dirURL)
                        continue
                    }
                    diskTrackWatermarkBySessionId[sid] = 0
                    discoveredDrafts[sid] = RecoverableTripDraft(
                        sessionId: sid,
                        meta: meta,
                        trackPointCount: 0,
                        actualMaxSequence: 0,
                        hadCorruptedTrackTail: false
                    )
                case .valid(let trackResult):
                    let trueMaxSeq = max(trackResult.maxValidSequence, 0)
                    diskTrackWatermarkBySessionId[sid] = trueMaxSeq

                    if meta.checkpointSequence > 0 && trueMaxSeq < meta.checkpointSequence {
                        recoveryIOErrorMessage = recoveryIOErrorMessage ?? TripPersistenceError.ioFailed(
                            underlyingMessage: "草稿轨迹不完整（磁盘 \(trueMaxSeq) 点，预期至少 \(meta.checkpointSequence) 点）"
                        ).userFacingMessage
                    }

                    if meta.distanceKm < config.minimumRecoverableDistanceKm && trackResult.points.isEmpty {
                        // Discard empty short-move draft (< 0.10 km with no GPS points)
                        try? fileSystem.removeItem(at: dirURL)
                        continue
                    }

                    discoveredDrafts[sid] = RecoverableTripDraft(
                        sessionId: sid,
                        meta: meta,
                        trackPointCount: trackResult.points.count,
                        actualMaxSequence: trueMaxSeq,
                        hadCorruptedTrackTail: trackResult.hadCorruptedTail
                    )
                }
            }
        }

        recoverableDraftsBySessionId = discoveredDrafts
        if !newQuarantined.isEmpty {
            quarantinedArtifacts.append(contentsOf: newQuarantined)
        }
        if let recoveryIOErrorMessage {
            lastErrorMessage = recoveryIOErrorMessage
        }
        emitStateOnIOQueue()

        let sortedDrafts = discoveredDrafts.values.sorted { $0.startedAt > $1.startedAt }
        let sortedPending = pendingRetryRecordsBySessionId.values.sorted { $0.createdAt > $1.createdAt }
        return TripRecoveryReport(
            autoRecoveredTripIds: autoRecoveredIds,
            cleanedRedundantSessionIds: cleanedRedundantIds,
            recoverableDrafts: sortedDrafts,
            pendingFailedTrips: sortedPending,
            quarantinedArtifacts: newQuarantined,
            errors: recoveryErrors
        )
    }

    // MARK: - User Actions: Recover Draft / Discard Draft / Manual Retry

    /// Recovers a discovered crash draft into a formal `RecordedTrip` and cleans up its draft directory on success.
    public func recoverDraftAsync(
        sessionId: String,
        completion: (@Sendable (Result<RecordedTrip, TripPersistenceError>) -> Void)? = nil
    ) {
        ioQueue.async { [weak self] in
            guard let self else { return }
            let result = self.recoverDraftOnIOQueue(sessionId: sessionId)
            completion?(result)
        }
    }

    @discardableResult
    public func recoverDraftSync(sessionId: String) -> Result<RecordedTrip, TripPersistenceError> {
        ioQueue.sync {
            recoverDraftOnIOQueue(sessionId: sessionId)
        }
    }

    private func recoverDraftOnIOQueue(sessionId: String) -> Result<RecordedTrip, TripPersistenceError> {
        switch readLocalDeletionMarkerOnIOQueue(sessionId: sessionId) {
        case .loaded:
            return .failure(.ioFailed(underlyingMessage: "该行程已被用户删除，无法恢复"))
        case .ioFailure(let err):
            lastErrorMessage = "无法校验删除标记（已保护草稿）：\(deletionErrorDetail(err))"
            emitStateOnIOQueue()
            return .failure(err)
        case .notFound:
            break
        }

        // Priority 1: Always re-check formal trip on disk before writing from a lower-priority draft.
        switch recorderStore.findValidFormalTrip(sessionId: sessionId) {
        case .valid(let existingFormal):
            archivedSuccessSessionIds.insert(sessionId)
            uncertainHighPrioritySessionIds.remove(sessionId)
            activeRetryTimers[sessionId]?.cancel()
            activeRetryTimers.removeValue(forKey: sessionId)
            pendingRetryRecordsBySessionId.removeValue(forKey: sessionId)
            recoverableDraftsBySessionId.removeValue(forKey: sessionId)
            cleanupSessionArtifactsOnIOQueue(sessionId: sessionId)
            if pendingRetryRecordsBySessionId.isEmpty {
                lastErrorMessage = nil
            }
            emitStateOnIOQueue()
            return .success(existingFormal)
        case .ioFailure(let ioError):
            // Formal file readability is still uncertain -> NEVER let lower-priority draft overwrite it!
            uncertainHighPrioritySessionIds.insert(sessionId)
            lastErrorMessage = ioError.userFacingMessage
            emitStateOnIOQueue()
            return .failure(ioError)
        case .notFound, .corrupted:
            break
        }

        // Priority 2: Always re-check PendingRetry (memory & disk) before falling back to lower-priority draft.
        switch readPendingRetryRecordOnIOQueue(sessionId: sessionId) {
        case .ioFailure(let ioError):
            // PendingRetry is temporarily unreadable -> NEVER overwrite or delete it with draft!
            uncertainHighPrioritySessionIds.insert(sessionId)
            lastErrorMessage = ioError.userFacingMessage
            emitStateOnIOQueue()
            return .failure(ioError)
        case .valid(let pendingRecord):
            // Higher-priority PendingRetry is available -> recover via PendingRetry instead of draft!
            pendingRetryRecordsBySessionId[sessionId] = pendingRecord
            if let frozenPacket = pendingRecord.frozenPacket {
                return archiveFrozenPacketOnIOQueue(frozenPacket, initialAttempt: false)
            }
            return saveTripWithRetryOnIOQueue(pendingRecord.trip, frozenPacket: nil, initialAttempt: false)
        case .corrupted(let reason):
            let retryURL = pendingRetryURL(for: sessionId)
            if let qURL = recorderStore.quarantineItem(at: retryURL) {
                quarantinedArtifacts.append(
                    QuarantinedTripArtifact(
                        originalFileName: retryURL.lastPathComponent,
                        quarantinedURL: qURL,
                        reason: reason
                    )
                )
            }
        case .notFound:
            break
        }

        let metaURL = draftMetaURL(for: sessionId)
        let trackURL = draftTrackURL(for: sessionId)

        let meta: TripDraftMeta
        if let cached = recoverableDraftsBySessionId[sessionId] {
            meta = cached.meta
        } else {
            let data: Data
            do {
                data = try fileSystem.readData(from: metaURL)
            } catch {
                let err = TripPersistenceError.classify(error)
                lastErrorMessage = err.userFacingMessage
                emitStateOnIOQueue()
                return .failure(err)
            }
            guard let decoded = try? JSONDecoder().decode(TripDraftMeta.self, from: data),
                  decoded.isValid,
                  decoded.sessionId == sessionId else {
                let err = TripPersistenceError.corruptedFile(
                    fileName: metaURL.lastPathComponent,
                    reason: "草稿元数据校验失败"
                )
                lastErrorMessage = err.userFacingMessage
                emitStateOnIOQueue()
                return .failure(err)
            }
            meta = decoded
        }

        let trackPoints: [TripTrackPoint]
        switch parseTrackJSONLOnIOQueue(at: trackURL, truncateCorruptedTail: true) {
        case .ioFailure(let ioError):
            // Never treat I/O error as 0 points; preserve draft and report error.
            lastErrorMessage = ioError.userFacingMessage
            emitStateOnIOQueue()
            return .failure(ioError)
        case .corrupted(let reason):
            let err = TripPersistenceError.corruptedFile(fileName: trackURL.lastPathComponent, reason: reason)
            lastErrorMessage = err.userFacingMessage
            emitStateOnIOQueue()
            return .failure(err)
        case .notFound:
            if meta.checkpointSequence > 0 {
                let err = TripPersistenceError.ioFailed(
                    underlyingMessage: "草稿轨迹文件缺失（预期 \(meta.checkpointSequence) 点）"
                )
                lastErrorMessage = err.userFacingMessage
                emitStateOnIOQueue()
                return .failure(err)
            }
            trackPoints = []
        case .valid(let parsed):
            if meta.checkpointSequence > 0 && parsed.maxValidSequence < meta.checkpointSequence {
                let err = TripPersistenceError.ioFailed(
                    underlyingMessage: "草稿轨迹不完整（磁盘 \(parsed.maxValidSequence) 点，预期至少 \(meta.checkpointSequence) 点）"
                )
                lastErrorMessage = err.userFacingMessage
                emitStateOnIOQueue()
                return .failure(err)
            }
            trackPoints = parsed.points.map(\.point)
        }

        // Preserve exact active riding duration (never counting reboot/crash downtime!).
        let summary = meta.makeArchiveSummary(reason: "crash_recovery")
        let trip = RecordedTrip(summary: summary, trackPoints: trackPoints)
        return saveTripWithRetryOnIOQueue(trip, frozenPacket: nil, initialAttempt: true)
    }

    /// Permanently discards a crash-recovery draft that the user chose not to keep.
    /// - Always re-arbitrates Formal Trip & PendingRetry before any destructive cleanup.
    /// - If a higher-priority copy is temporarily unreadable (`EIO`/`EACCES`), NEVER destroys the draft.
    /// - If a PendingRetry holds a `frozenPacket` depending on flushed draft track points (`lastFlushedSequence > 0`),
    ///   refuses to discard the draft alone unless `forceDiscardWholeTrip == true` (explicit user confirmation to discard the whole trip).
    /// - Removes from UI state ONLY after disk deletion succeeds; surfaces explicit error on failure.
    public func discardDraftAsync(
        sessionId: String,
        forceDiscardWholeTrip: Bool = false,
        completion: (@Sendable (Result<Void, TripPersistenceError>) -> Void)? = nil
    ) {
        ioQueue.async { [weak self] in
            guard let self else {
                completion?(.failure(.ioFailed(underlyingMessage: "草稿协调器已释放")))
                return
            }
            let result = self.discardDraftOnIOQueue(
                sessionId: sessionId,
                forceDiscardWholeTrip: forceDiscardWholeTrip
            )
            completion?(result)
        }
    }

    @discardableResult
    public func discardDraftSync(
        sessionId: String,
        forceDiscardWholeTrip: Bool = false
    ) -> Result<Void, TripPersistenceError> {
        ioQueue.sync {
            discardDraftOnIOQueue(
                sessionId: sessionId,
                forceDiscardWholeTrip: forceDiscardWholeTrip
            )
        }
    }

    private func discardDraftOnIOQueue(
        sessionId: String,
        forceDiscardWholeTrip: Bool
    ) -> Result<Void, TripPersistenceError> {
        // Whole-trip discard follows the same Tombstone-first transaction law as formal deletion:
        // 1) Non-destructive readability pre-checks; 2) Atomic Tombstone persistence BEFORE any deletion;
        // 3) Destructive cleanup of formal/memory/auxiliary artifacts; 4) Remove Tombstone only when all clean.
        if forceDiscardWholeTrip {
            if case .ioFailure(let ioError) = recorderStore.findValidFormalTrip(sessionId: sessionId) {
                uncertainHighPrioritySessionIds.insert(sessionId)
                lastErrorMessage = "放弃整趟行程受阻（删除未提交，原始数据已保留）：正式行程暂不可读（\(deletionErrorDetail(ioError))）"
                emitStateOnIOQueue()
                return .failure(ioError)
            }
            if case .ioFailure(let ioError) = readPendingRetryRecordOnIOQueue(sessionId: sessionId) {
                uncertainHighPrioritySessionIds.insert(sessionId)
                lastErrorMessage = "放弃整趟行程受阻（删除未提交，原始数据已保留）：待重试副本暂不可读（\(deletionErrorDetail(ioError))）"
                emitStateOnIOQueue()
                return .failure(ioError)
            }

            // R6-02a / R6-02b: Inspect existing local deletion marker before starting a new cloud transaction.
            let existingAttributedMarker: LocalDeletionMarkerRecord?
            switch readLocalDeletionMarkerOnIOQueue(sessionId: sessionId) {
            case .ioFailure(let markerErr):
                lastErrorMessage = "放弃整趟行程未提交（无法读取现有删除标记，原始数据已保留，请排查磁盘空间或权限后重试）：\(deletionErrorDetail(markerErr))"
                emitStateOnIOQueue()
                return .failure(markerErr)
            case .loaded(let marker):
                existingAttributedMarker = marker.hasAttributedTransaction ? marker : nil
            case .notFound:
                existingAttributedMarker = nil
            }

            let cloudHooks = callbackLock.withLock { _cloudDeletionHooks }
            let rawTxContext = cloudHooks?.begin(sessionId)
            let preserveCrossScopeMarker = (existingAttributedMarker != nil && existingAttributedMarker?.scopeId != rawTxContext?.scopeId)
            let reuseSameScope = (!preserveCrossScopeMarker && existingAttributedMarker != nil && existingAttributedMarker?.scopeId == rawTxContext?.scopeId)

            // R7-01 (P0): Continue original scope attribution on cross-scope retry (zero hooks on new scope),
            // and reuse original `transactionId` on same-scope retry across prepare / commit / rollback / releaseActive.
            let txContext: TripDeleteTransactionContext?
            if preserveCrossScopeMarker {
                txContext = nil
            } else if reuseSameScope, let rawTx = rawTxContext, let origTx = existingAttributedMarker?.transactionId {
                txContext = TripDeleteTransactionContext(
                    sessionId: rawTx.sessionId,
                    scopeId: rawTx.scopeId,
                    bindingStatus: rawTx.bindingStatus,
                    bindingEpoch: rawTx.bindingEpoch,
                    transactionId: origTx
                )
            } else {
                txContext = rawTxContext
            }

            if let cloudHooks, let txContext {
                do {
                    try cloudHooks.prepare(txContext)
                } catch {
                    let err = TripPersistenceError.classify(error)
                    lastErrorMessage = "放弃整趟行程未提交（云端待删除标记写入失败，原始数据已保留，请排查磁盘空间或权限后重试）：\(deletionErrorDetail(err))"
                    emitStateOnIOQueue()
                    return .failure(err)
                }
            }

            let localMarkerCommittedForCurrentTx: Bool
            if preserveCrossScopeMarker {
                localMarkerCommittedForCurrentTx = false
            } else {
                if let tombstoneError = writeDeletionTombstoneOnIOQueue(
                    sessionId: sessionId,
                    scopeId: txContext?.scopeId,
                    transactionId: txContext?.transactionId,
                    stage: "local_delete_intent"
                ) {
                    if let txContext {
                        if reuseSameScope {
                            cloudHooks?.releaseActive?(txContext)
                        } else {
                            cloudHooks?.rollback(txContext)
                        }
                    }
                    lastErrorMessage = "放弃整趟行程未提交（删除标记写入失败，原始数据已保留，请排查磁盘空间或权限后重试）：\(deletionErrorDetail(tombstoneError))"
                    emitStateOnIOQueue()
                    return .failure(tombstoneError)
                }
                localMarkerCommittedForCurrentTx = true
            }

            do {
                try recorderStore.delete(tripId: sessionId, notifySyncHooks: cloudHooks == nil && !preserveCrossScopeMarker)
            } catch {
                let err = TripPersistenceError.classify(error)
                if let txContext {
                    if localMarkerCommittedForCurrentTx {
                        cloudHooks?.releaseActive?(txContext)
                    } else {
                        cloudHooks?.rollback(txContext)
                    }
                }
                let tombstonePersisted = localMarkerCommittedForCurrentTx
                    || preserveCrossScopeMarker
                    || deletionMarkerPreservedOnIOQueue(sessionId: sessionId, step2Succeeded: localMarkerCommittedForCurrentTx)
                if tombstonePersisted {
                    lastErrorMessage = "放弃整趟行程时正式文件清理失败（已记录防恢复删除标记，后续重启或重试将继续补清）：\(deletionErrorDetail(err))"
                } else {
                    lastErrorMessage = "放弃整趟行程未提交（删除标记未落盘，原始数据已保留，请排查磁盘空间或权限后重试）：\(deletionErrorDetail(err))"
                }
                emitStateOnIOQueue()
                return .failure(err)
            }

            var cloudCommitError: TripPersistenceError? = nil
            if let cloudHooks, let txContext {
                do {
                    try cloudHooks.commit(txContext)
                } catch {
                    cloudCommitError = TripPersistenceError.classify(error)
                    // P1-02: Release this holder's active lease at most once on Step 3.5 commit failure.
                    cloudHooks.releaseActive?(txContext)
                }
            }

            if preserveCrossScopeMarker,
               let origScope = existingAttributedMarker?.scopeId,
               let origTx = existingAttributedMarker?.transactionId {
                do {
                    _ = try TripSyncOutboxStore(
                        storageDirectory: recorderStore.directoryURL,
                        fileSystem: fileSystem
                    ).promotePreparedDeletionIfMatching(
                        sessionId: sessionId,
                        scopeId: origScope,
                        transactionId: origTx
                    )
                } catch {
                    cloudCommitError = cloudCommitError ?? TripPersistenceError.classify(error)
                }
            }

            activeRetryTimers[sessionId]?.cancel()
            activeRetryTimers.removeValue(forKey: sessionId)
            pendingRetryRecordsBySessionId.removeValue(forKey: sessionId)
            recoverableDraftsBySessionId.removeValue(forKey: sessionId)
            archivedSuccessSessionIds.remove(sessionId)
            uncertainHighPrioritySessionIds.remove(sessionId)
            clearDraftMemoryCachesOnIOQueue(sessionId: sessionId)

            if let auxError = tryRemoveAuxiliaryArtifactsStrictOnIOQueue(sessionId: sessionId) {
                let tombstonePersisted = deletionMarkerPreservedOnIOQueue(
                    sessionId: sessionId,
                    step2Succeeded: localMarkerCommittedForCurrentTx || preserveCrossScopeMarker
                )
                if tombstonePersisted {
                    lastErrorMessage = "放弃整趟行程时辅助缓存清理失败（已记录防恢复删除标记，后续重启或重试将继续补清）：\(deletionErrorDetail(auxError))"
                } else {
                    lastErrorMessage = "放弃整趟行程未完全提交（删除标记未落盘，辅助缓存清理失败，请排查磁盘空间或权限后重试）：\(deletionErrorDetail(auxError))"
                }
                emitStateOnIOQueue()
                return .failure(auxError)
            }

            let markerDetachError = detachManualMarkersForDiscardedSessionOnIOQueue(sessionId)
            if let markerDetachError {
                let tombstonePersisted = deletionMarkerPreservedOnIOQueue(
                    sessionId: sessionId,
                    step2Succeeded: localMarkerCommittedForCurrentTx || preserveCrossScopeMarker
                )
                if tombstonePersisted {
                    lastErrorMessage = "本地行程已放弃，但手动打点转为未归属失败（已保留防恢复删除标记，后续重启或重试将继续补偿）：\(deletionErrorDetail(markerDetachError))"
                } else {
                    lastErrorMessage = "放弃整趟行程未完全提交（删除标记未落盘，手动打点转为未归属失败，请排查磁盘空间或权限后重试）：\(deletionErrorDetail(markerDetachError))"
                }
                emitStateOnIOQueue()
                return .failure(markerDetachError)
            }

            if let cloudCommitError {
                // R5-01: Preserve Deleted/<sid>.deleted when cloud commit failed so next sync/recovery can upgrade PREPARING.
                lastErrorMessage = "本地行程已放弃，云端删除确认待补偿（已保留本地删除事务证据）：\(deletionErrorDetail(cloudCommitError))"
                emitStateOnIOQueue()
                return .success(())
            }
            removeDeletionTombstoneOnIOQueue(sessionId: sessionId)
            if pendingRetryRecordsBySessionId.isEmpty {
                lastErrorMessage = nil
            }
            emitStateOnIOQueue()
            return .success(())
        }

        // Priority 1: Always re-arbitrate formal trip before any destructive cleanup.
        switch recorderStore.findValidFormalTrip(sessionId: sessionId) {
        case .ioFailure(let ioError):
            uncertainHighPrioritySessionIds.insert(sessionId)
            lastErrorMessage = "放弃草稿受阻：正式行程暂不可读（\(ioError.userFacingMessage)）"
            emitStateOnIOQueue()
            return .failure(ioError)
        case .valid:
            // Formal trip already exists safely on disk; only clean up the redundant draft directory.
            let draftDir = draftDirectoryURL(for: sessionId)
            if fileSystem.fileExists(at: draftDir) {
                do {
                    try fileSystem.removeItem(at: draftDir)
                } catch {
                    if !TripPersistenceError.isFileNotFoundError(error) {
                        let err = TripPersistenceError.classify(error)
                        lastErrorMessage = "放弃草稿失败：\(err.userFacingMessage)"
                        emitStateOnIOQueue()
                        return .failure(err)
                    }
                }
            }
            recoverableDraftsBySessionId.removeValue(forKey: sessionId)
            clearDraftMemoryCachesOnIOQueue(sessionId: sessionId)
            if pendingRetryRecordsBySessionId.isEmpty {
                lastErrorMessage = nil
            }
            emitStateOnIOQueue()
            return .success(())
        case .notFound, .corrupted:
            break
        }

        // Priority 2: Always re-arbitrate PendingRetry (memory & disk) before touching draft track files.
        switch readPendingRetryRecordOnIOQueue(sessionId: sessionId) {
        case .ioFailure(let ioError):
            // High-priority PendingRetry is temporarily unreadable -> NEVER destroy draft!
            uncertainHighPrioritySessionIds.insert(sessionId)
            lastErrorMessage = "放弃草稿受阻：待重试副本暂不可读，已保护草稿避免丢失完整轨迹（\(ioError.userFacingMessage)）"
            emitStateOnIOQueue()
            return .failure(ioError)
        case .valid(let pendingRecord):
            // Re-sync recovered PendingRetry into memory so UI/retry flow immediately sees it.
            pendingRetryRecordsBySessionId[sessionId] = pendingRecord
            let dependsOnDraftTrack = (pendingRecord.frozenPacket?.lastFlushedSequence ?? 0) > 0
            if dependsOnDraftTrack {
                let err = TripPersistenceError.ioFailed(
                    underlyingMessage: "该草稿正被待重试行程的完整轨迹依赖，无法单独放弃；如需放弃整趟行程请明确确认"
                )
                lastErrorMessage = err.userFacingMessage
                emitStateOnIOQueue()
                return .failure(err)
            }
            // PendingRetry is self-contained (does not depend on draft track), safe to remove draft only.
        case .notFound, .corrupted:
            break
        }

        let needsMarkerDetach = pendingRetryRecordsBySessionId[sessionId] == nil
            && hasAssociatedManualMarkersOnIOQueue(sessionId)
        var draftDiscardTombstoneCommitted = false
        if needsMarkerDetach {
            if let tombstoneErr = writeDeletionTombstoneOnIOQueue(
                sessionId: sessionId,
                scopeId: nil,
                transactionId: nil,
                stage: "local_delete_intent"
            ) {
                lastErrorMessage = "放弃草稿未提交（删除补偿标记写入失败，原始草稿已保留）：\(deletionErrorDetail(tombstoneErr))"
                emitStateOnIOQueue()
                return .failure(tombstoneErr)
            }
            draftDiscardTombstoneCommitted = true
        }

        let draftDir = draftDirectoryURL(for: sessionId)
        if fileSystem.fileExists(at: draftDir) {
            do {
                try fileSystem.removeItem(at: draftDir)
            } catch {
                if !TripPersistenceError.isFileNotFoundError(error) {
                    let err = TripPersistenceError.classify(error)
                    if draftDiscardTombstoneCommitted {
                        lastErrorMessage = "放弃草稿失败（已保留防恢复删除标记，后续重启或重试将继续补清）：\(err.userFacingMessage)"
                    } else {
                        lastErrorMessage = "放弃草稿失败：\(err.userFacingMessage)"
                    }
                    emitStateOnIOQueue()
                    return .failure(err)
                }
            }
        }
        recoverableDraftsBySessionId.removeValue(forKey: sessionId)
        clearDraftMemoryCachesOnIOQueue(sessionId: sessionId)
        if pendingRetryRecordsBySessionId[sessionId] == nil {
            if let markerDetachError = detachManualMarkersForDiscardedSessionOnIOQueue(sessionId) {
                if !draftDiscardTombstoneCommitted {
                    let tombstoneErr = writeDeletionTombstoneOnIOQueue(
                        sessionId: sessionId,
                        scopeId: nil,
                        transactionId: nil,
                        stage: "local_delete_intent"
                    )
                    draftDiscardTombstoneCommitted = (tombstoneErr == nil)
                }
                let tombstonePersisted = deletionMarkerPreservedOnIOQueue(
                    sessionId: sessionId,
                    step2Succeeded: draftDiscardTombstoneCommitted
                )
                if tombstonePersisted {
                    lastErrorMessage = "草稿已放弃，但手动打点转为未归属失败（已保留防恢复删除标记，后续重启或重试将继续补偿）：\(deletionErrorDetail(markerDetachError))"
                } else {
                    lastErrorMessage = "放弃草稿未完全提交（删除补偿标记未落盘，手动打点转为未归属失败）：\(deletionErrorDetail(markerDetachError))"
                }
                emitStateOnIOQueue()
                return .failure(markerDetachError)
            }
            if draftDiscardTombstoneCommitted {
                removeDeletionTombstoneOnIOQueue(sessionId: sessionId)
            }
        }
        if pendingRetryRecordsBySessionId.isEmpty {
            lastErrorMessage = nil
        }
        emitStateOnIOQueue()
        return .success(())
    }

    /// Manually retries saving a pending failed trip immediately.
    public func retryFailedTripAsync(
        sessionId: String,
        completion: (@Sendable (Result<RecordedTrip, TripPersistenceError>) -> Void)? = nil
    ) {
        ioQueue.async { [weak self] in
            guard let self else { return }
            let result = self.retryFailedTripOnIOQueue(sessionId: sessionId)
            completion?(result)
        }
    }

    @discardableResult
    public func retryFailedTripSync(sessionId: String) -> Result<RecordedTrip, TripPersistenceError> {
        ioQueue.sync {
            retryFailedTripOnIOQueue(sessionId: sessionId)
        }
    }

    private func retryFailedTripOnIOQueue(sessionId: String) -> Result<RecordedTrip, TripPersistenceError> {
        switch readLocalDeletionMarkerOnIOQueue(sessionId: sessionId) {
        case .loaded:
            return .failure(.ioFailed(underlyingMessage: "该行程已被用户删除，无需重试"))
        case .ioFailure(let err):
            lastErrorMessage = "无法校验删除标记（已保护待重试行程）：\(deletionErrorDetail(err))"
            emitStateOnIOQueue()
            return .failure(err)
        case .notFound:
            break
        }

        activeRetryTimers[sessionId]?.cancel()
        activeRetryTimers.removeValue(forKey: sessionId)

        // Priority 1: Re-check disk formal trip before retrying.
        switch recorderStore.findValidFormalTrip(sessionId: sessionId) {
        case .valid(let existingFormal):
            archivedSuccessSessionIds.insert(sessionId)
            uncertainHighPrioritySessionIds.remove(sessionId)
            pendingRetryRecordsBySessionId.removeValue(forKey: sessionId)
            recoverableDraftsBySessionId.removeValue(forKey: sessionId)
            cleanupSessionArtifactsOnIOQueue(sessionId: sessionId)
            if pendingRetryRecordsBySessionId.isEmpty {
                lastErrorMessage = nil
            }
            emitStateOnIOQueue()
            return .success(existingFormal)
        case .ioFailure(let ioError):
            uncertainHighPrioritySessionIds.insert(sessionId)
            lastErrorMessage = ioError.userFacingMessage
            emitStateOnIOQueue()
            return .failure(ioError)
        case .notFound, .corrupted:
            break
        }

        let record: PendingRetryTripRecord
        switch readPendingRetryRecordOnIOQueue(sessionId: sessionId) {
        case .valid(let found):
            record = found
        case .ioFailure(let ioError):
            uncertainHighPrioritySessionIds.insert(sessionId)
            lastErrorMessage = ioError.userFacingMessage
            emitStateOnIOQueue()
            return .failure(ioError)
        case .corrupted(let reason):
            let err = TripPersistenceError.corruptedFile(
                fileName: pendingRetryURL(for: sessionId).lastPathComponent,
                reason: reason
            )
            lastErrorMessage = err.userFacingMessage
            emitStateOnIOQueue()
            return .failure(err)
        case .notFound:
            let err = TripPersistenceError.ioFailed(underlyingMessage: "未找到待重试行程记录")
            lastErrorMessage = err.userFacingMessage
            emitStateOnIOQueue()
            return .failure(err)
        }
        if let frozenPacket = record.frozenPacket {
            return archiveFrozenPacketOnIOQueue(frozenPacket, initialAttempt: false)
        }
        return saveTripWithRetryOnIOQueue(record.trip, frozenPacket: nil, initialAttempt: false)
    }

    // MARK: - track.jsonl Parser & Corrupted Tail Truncation

    /// Strictly reads and parses a `track.jsonl` file, explicitly distinguishing `.notFound`,
    /// `.ioFailure`, `.corrupted`, and `.valid` results.
    public func readTrackJSONL(at url: URL, truncateCorruptedTail: Bool = false) -> TripFileReadOutcome<TrackJSONLParseResult> {
        ioQueue.sync {
            parseTrackJSONLOnIOQueue(at: url, truncateCorruptedTail: truncateCorruptedTail)
        }
    }

    /// Convenience wrapper for parsing an existing `track.jsonl` file (returns empty result only when not found).
    public func parseTrackJSONL(at url: URL, truncateCorruptedTail: Bool = false) -> TrackJSONLParseResult {
        switch readTrackJSONL(at: url, truncateCorruptedTail: truncateCorruptedTail) {
        case .valid(let parsed):
            return parsed
        case .notFound, .corrupted, .ioFailure:
            return TrackJSONLParseResult(points: [], maxValidSequence: 0, validByteLength: 0, hadCorruptedTail: false)
        }
    }

    private func parseTrackJSONLOnIOQueue(
        at url: URL,
        truncateCorruptedTail: Bool
    ) -> TripFileReadOutcome<TrackJSONLParseResult> {
        let rawData: Data
        do {
            rawData = try fileSystem.readData(from: url)
        } catch {
            if TripPersistenceError.isFileNotFoundError(error) {
                return .notFound
            }
            return .ioFailure(TripPersistenceError.classify(error))
        }

        if rawData.isEmpty {
            return .valid(
                TrackJSONLParseResult(points: [], maxValidSequence: 0, validByteLength: 0, hadCorruptedTail: false)
            )
        }

        let decoder = JSONDecoder()
        var points: [SequencedTripTrackPoint] = []
        var maxValidSeq = 0
        var validByteLength: UInt64 = 0
        var hadCorruptedTail = false

        var lineStart = rawData.startIndex
        let end = rawData.endIndex
        var lineNumber = 0

        func hasRemainingNonEmptyContent(from idx: Data.Index) -> Bool {
            var cursor = idx
            while cursor < end {
                let b = rawData[cursor]
                if b != 0x0A && b != 0x0D && b != 0x20 && b != 0x09 {
                    return true
                }
                cursor = rawData.index(after: cursor)
            }
            return false
        }

        while lineStart < end {
            lineNumber += 1
            var newlineIdx = lineStart
            while newlineIdx < end && rawData[newlineIdx] != 0x0A {
                newlineIdx = rawData.index(after: newlineIdx)
            }
            let hasNewline = newlineIdx < end
            let lineSlice = rawData[lineStart..<newlineIdx]
            let nextLineStart = hasNewline ? rawData.index(after: newlineIdx) : end

            // Strip optional trailing '\r'
            let trimmedSlice: Data.SubSequence
            if let lastByte = lineSlice.last, lastByte == 0x0D {
                trimmedSlice = lineSlice.dropLast()
            } else {
                trimmedSlice = lineSlice
            }

            // P0-2: Every committed JSONL record MUST be terminated by '\n'.
            // Any trailing bytes without '\n' (even if they happen to form a complete JSON object)
            // are an incomplete trailing write and MUST be treated as a truncatable tail,
            // never advancing maxValidSeq or validByteLength.
            if !hasNewline {
                if !trimmedSlice.isEmpty || !lineSlice.isEmpty {
                    hadCorruptedTail = true
                }
                break
            }

            if trimmedSlice.isEmpty {
                validByteLength = UInt64(rawData.distance(from: rawData.startIndex, to: nextLineStart))
                lineStart = nextLineStart
                continue
            }

            let isTrailingLine = !hasRemainingNonEmptyContent(from: nextLineStart)

            guard let decoded = try? decoder.decode(SequencedTripTrackPoint.self, from: Data(trimmedSlice)),
                  decoded.seq >= 1,
                  decoded.point.timestamp.isFinite,
                  decoded.point.latitude.isFinite,
                  decoded.point.longitude.isFinite,
                  decoded.point.altitudeMeters.isFinite,
                  decoded.point.speedKmh.isFinite,
                  (decoded.point.powerWatts == nil || decoded.point.powerWatts!.isFinite) else {
                // P1-1: Only a trailing incomplete line may be safely truncated.
                // Mid-file corruption MUST preserve the original file intact and report `.corrupted`.
                if isTrailingLine {
                    hadCorruptedTail = true
                    break
                } else {
                    return .corrupted(
                        reason: "草稿轨迹第 \(lineNumber) 行中间损坏（后续仍有轨迹数据），已保留原始文件禁止截断"
                    )
                }
            }

            if decoded.seq == maxValidSeq + 1 {
                points.append(decoded)
                maxValidSeq = decoded.seq
                validByteLength = UInt64(rawData.distance(from: rawData.startIndex, to: nextLineStart))
            } else if decoded.seq <= maxValidSeq {
                // Duplicate sequence line (e.g. crash during retry) -> skip without failing
                validByteLength = UInt64(rawData.distance(from: rawData.startIndex, to: nextLineStart))
            } else {
                // Sequence gap (discontinuity): only truncatable if at EOF tail; otherwise mid-file corruption!
                if isTrailingLine {
                    hadCorruptedTail = true
                    break
                } else {
                    return .corrupted(
                        reason: "草稿轨迹第 \(lineNumber) 行序号不连续（预期 \(maxValidSeq + 1)，实际 \(decoded.seq)），已保留原始文件禁止截断"
                    )
                }
            }

            lineStart = nextLineStart
        }

        if hadCorruptedTail && truncateCorruptedTail {
            do {
                try fileSystem.truncateFile(at: url, toLength: validByteLength)
            } catch {
                return .ioFailure(TripPersistenceError.classify(error))
            }
        }

        return .valid(
            TrackJSONLParseResult(
                points: points,
                maxValidSequence: maxValidSeq,
                validByteLength: validByteLength,
                hadCorruptedTail: hadCorruptedTail
            )
        )
    }

    // MARK: - State Publishing

    private func makeStateSnapshotOnIOQueue() -> TripPersistenceCoordinatorState {
        TripPersistenceCoordinatorState(
            recoverableDrafts: recoverableDraftsBySessionId.values.sorted { $0.startedAt > $1.startedAt },
            pendingFailedTrips: pendingRetryRecordsBySessionId.values.sorted { $0.createdAt > $1.createdAt },
            quarantinedArtifacts: quarantinedArtifacts,
            lastErrorMessage: lastErrorMessage
        )
    }

    private func emitStateOnIOQueue() {
        let state = makeStateSnapshotOnIOQueue()
        let callback = callbackLock.withLock { _onStateChanged }
        callback?(state)
    }

    private func hasAssociatedManualMarkersOnIOQueue(_ sessionId: String) -> Bool {
        guard let markerStore = manualMarkerStore else { return false }
        return !markerStore.markers(forRideSessionId: sessionId).isEmpty
            || !markerStore.markers(forTripId: sessionId).isEmpty
    }

    @discardableResult
    private func detachManualMarkersForDiscardedSessionOnIOQueue(_ sessionId: String) -> TripPersistenceError? {
        guard let markerStore = manualMarkerStore else { return nil }
        if case .failure(let err) = markerStore.detachMarkersForDiscardedSessionResult(sessionId) {
            CustomDiagnosticLogStore.shared.log(
                level: .warn,
                module: .rideHub,
                event: "manual_marker_detach_discarded_failed",
                message: "Detaching manual markers for discarded draft failed: \(err.localizedDescription)",
                sessionId: sessionId
            )
            return .ioFailed(underlyingMessage: "手动打点解绑失败：\(err.localizedDescription)")
        }
        return nil
    }

    private func emitTripSavedOnIOQueue(_ trip: RecordedTrip) {
        if let markerStore = manualMarkerStore {
            if case .failure(let err) = markerStore.bindRideSessionResult(trip.id, toTripId: trip.id) {
                CustomDiagnosticLogStore.shared.log(
                    level: .warn,
                    module: .rideHub,
                    event: "manual_marker_bind_after_save_failed",
                    message: "Manual marker bind after formal save failed: \(err.localizedDescription)",
                    sessionId: trip.id
                )
            }
        }
        if let parkingStore = parkingLocationStore {
            let mappedReason: ParkingCaptureTrigger?
            switch trip.summary.archiveReason {
            case "vehicle_powered_off":
                mappedReason = .ignitionPowerOff
            case "manual", "ride_archived":
                mappedReason = .rideArchived
            default:
                // Ignore drafts, imports, sync, brief stops, disconnects, and background transitions.
                mappedReason = nil
            }
            if let mappedReason {
                let stableVehicleKey = trip.summary.vehicleDeviceId ?? ParkingLocationStore.defaultVehicleKey
                let candidate = ParkingCaptureCandidate.fromRecordedTrip(
                    trip,
                    vehicleKey: stableVehicleKey,
                    trigger: mappedReason
                )
                if case .failure(let err) = parkingStore.recordAutoParking(candidate: candidate) {
                    CustomDiagnosticLogStore.shared.log(
                        level: .debug,
                        module: .rideHub,
                        event: "parking_location_record_skipped",
                        message: "Auto parking capture skipped after archive: \(err.localizedDescription)",
                        sessionId: trip.id
                    )
                }
            }
        }
        let callback = callbackLock.withLock { _onTripSaved }
        callback?(trip)
    }
}
