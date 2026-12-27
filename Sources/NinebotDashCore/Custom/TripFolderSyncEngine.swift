// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

import Foundation

/// Outcome summary of a bidirectional folder sync run (`TripFolderSyncEngine.syncNow`).
public struct TripFolderSyncReport: Equatable, Sendable {
    public let pushedCount: Int
    public let pulledCount: Int
    public let updatedLocalCount: Int
    public let updatedRemoteCount: Int
    public let deletedLocalCount: Int
    public let deletedRemoteCount: Int
    public let skippedCount: Int
    public let failedCount: Int
    public let errors: [String]
    public let syncedAt: TimeInterval

    public init(
        pushedCount: Int = 0,
        pulledCount: Int = 0,
        updatedLocalCount: Int = 0,
        updatedRemoteCount: Int = 0,
        deletedLocalCount: Int = 0,
        deletedRemoteCount: Int = 0,
        skippedCount: Int = 0,
        failedCount: Int = 0,
        errors: [String] = [],
        syncedAt: TimeInterval = Date().timeIntervalSince1970
    ) {
        self.pushedCount = pushedCount
        self.pulledCount = pulledCount
        self.updatedLocalCount = updatedLocalCount
        self.updatedRemoteCount = updatedRemoteCount
        self.deletedLocalCount = deletedLocalCount
        self.deletedRemoteCount = deletedRemoteCount
        self.skippedCount = skippedCount
        self.failedCount = failedCount
        self.errors = errors
        self.syncedAt = syncedAt
    }

    public var totalChangedCount: Int {
        pushedCount + pulledCount + updatedLocalCount + updatedRemoteCount + deletedLocalCount + deletedRemoteCount
    }

    public var summaryText: String {
        var parts: [String] = []
        if pushedCount > 0 { parts.append("上传 \(pushedCount)") }
        if pulledCount > 0 { parts.append("拉取 \(pulledCount)") }
        if updatedLocalCount > 0 { parts.append("更新本地 \(updatedLocalCount)") }
        if updatedRemoteCount > 0 { parts.append("更新云端 \(updatedRemoteCount)") }
        let totalDeleted = deletedLocalCount + deletedRemoteCount
        if totalDeleted > 0 { parts.append("同步删除 \(totalDeleted)") }
        if failedCount > 0 { parts.append("异常 \(failedCount)") }
        if parts.isEmpty {
            return skippedCount > 0 ? "已是最新（核对 \(skippedCount) 条）" : "已是最新"
        }
        return parts.joined(separator: " · ")
    }
}

/// Strict tombstone directory read outcome so I/O failures (`EIO` / `EACCES`) are never confused with an empty `Deleted/` directory.
public enum TripTombstoneReadOutcome: Sendable {
    case loaded(Set<String>)
    case ioFailure(TripPersistenceError)
}

/// Strict fail-closed read outcome for `TripSyncOutboxStore` directory & record queries.
/// Distinguishes missing directories (`ENOENT` -> `.loaded(empty)`) from real I/O errors (`EIO` / `EACCES` -> `.ioFailure`).
public enum TripOutboxReadOutcome<T: Sendable>: Sendable {
    case loaded(T)
    case ioFailure(TripPersistenceError)
}

/// Two-phase state of a pending remote deletion marker in `SyncPendingDeletions/<scopeId>/`.
/// - `preparing`: written BEFORE local formal file deletion; never propagated to cloud unless reconciled after crash.
/// - `committed`: atomically committed AFTER local formal file deletion succeeds; safe to propagate to cloud.
public enum PendingDeletionPhase: String, Codable, Equatable, Sendable {
    case preparing
    case committed
}

/// Explicit 3-state cloud folder binding model (R4-01).
/// Distinguishes truly unbound state from a persisted bookmark whose `scopeId` has not yet been resolved,
/// so legacy upgraded installations can NEVER silently degrade to unbound deletes/imports/saves.
public enum TripCloudBindingStatus: Equatable, Sendable {
    case unbound
    case boundPendingResolution
    case bound(scopeId: String)

    public var scopeId: String? {
        if case .bound(let scopeId) = self {
            return scopeId
        }
        return nil
    }

    public var isBound: Bool {
        if case .unbound = self {
            return false
        }
        return true
    }

    public var isPendingResolution: Bool {
        if case .boundPendingResolution = self {
            return true
        }
        return false
    }
}

/// Result of applying a bookmark-resolved `scopeId` back into `TripCloudBindingState` (R4-01).
public enum BookmarkResolutionApplyOutcome: Equatable, Sendable {
    /// Transitioned `.boundPendingResolution` -> `.bound(scopeId:)` in-place without bumping epoch.
    case backfilled(epoch: UInt64, scopeId: String)
    /// Already `.bound(scopeId:)` with the exact same `scopeId`.
    case unchanged(epoch: UInt64, scopeId: String)
    /// Previously `.bound(scopeId: previous)` differed from resolved `scopeId`; bumped epoch and switched.
    case updatedMismatch(previousScopeId: String, newEpoch: UInt64, scopeId: String)
    /// Rejected because binding was unbound/switched (epoch mismatch) or `resolvedScopeId` was empty.
    case rejectedStale(currentEpoch: UInt64, currentStatus: TripCloudBindingStatus)
}

/// Immutable snapshot of the active cloud folder binding (`epoch` monotonically increases on every bind/unbind/switch).
public struct TripCloudBindingSnapshot: Equatable, Sendable {
    public let epoch: UInt64
    public let status: TripCloudBindingStatus

    public var scopeId: String? { status.scopeId }
    public var isBound: Bool { status.isBound }
    public var isPendingResolution: Bool { status.isPendingResolution }

    public init(epoch: UInt64, status: TripCloudBindingStatus) {
        self.epoch = epoch
        self.status = status
    }

    public init(epoch: UInt64, scopeId: String?) {
        self.epoch = epoch
        if let scopeId {
            let trimmed = scopeId.trimmingCharacters(in: .whitespacesAndNewlines)
            self.status = trimmed.isEmpty ? .unbound : .bound(scopeId: trimmed)
        } else {
            self.status = .unbound
        }
    }
}

/// Thread-safe shared cloud folder binding state used by `TripCloudFolderManager`,
/// 2-phase deletion transactions, sync engines, and `TripArchiveTransfer` import paths.
public final class TripCloudBindingState: @unchecked Sendable {
    private let lock = NSLock()
    private var _epoch: UInt64
    private var _status: TripCloudBindingStatus

    public init(initialStatus: TripCloudBindingStatus, initialEpoch: UInt64 = 0) {
        self._epoch = initialEpoch
        self._status = initialStatus
    }

    public init(initialScopeId: String? = nil, initialEpoch: UInt64 = 0) {
        self._epoch = initialEpoch
        if let initialScopeId {
            let trimmed = initialScopeId.trimmingCharacters(in: .whitespacesAndNewlines)
            self._status = trimmed.isEmpty ? .unbound : .bound(scopeId: trimmed)
        } else {
            self._status = .unbound
        }
    }

    public func snapshot() -> TripCloudBindingSnapshot {
        lock.withLock { TripCloudBindingSnapshot(epoch: _epoch, status: _status) }
    }

    public func currentEpoch() -> UInt64 {
        lock.withLock { _epoch }
    }

    public func currentStatus() -> TripCloudBindingStatus {
        lock.withLock { _status }
    }

    public func currentScopeId() -> String? {
        lock.withLock { _status.scopeId }
    }

    @discardableResult
    public func update(status: TripCloudBindingStatus) -> UInt64 {
        lock.withLock {
            _epoch &+= 1
            _status = status
            return _epoch
        }
    }

    @discardableResult
    public func update(scopeId: String?) -> UInt64 {
        let nextStatus: TripCloudBindingStatus
        if let scopeId {
            let trimmed = scopeId.trimmingCharacters(in: .whitespacesAndNewlines)
            nextStatus = trimmed.isEmpty ? .unbound : .bound(scopeId: trimmed)
        } else {
            nextStatus = .unbound
        }
        return update(status: nextStatus)
    }

    /// Restores binding state from persisted bookmark + optional persisted `scopeId` (R4-01).
    /// - `hasBookmark == false` -> `.unbound`
    /// - `hasBookmark == true` and `persistedScopeId` non-empty -> `.bound(scopeId:)`
    /// - `hasBookmark == true` and `persistedScopeId` missing/empty -> `.boundPendingResolution`
    @discardableResult
    public func restorePersistedBinding(
        hasBookmark: Bool,
        persistedScopeId: String?
    ) -> TripCloudBindingSnapshot {
        let nextStatus: TripCloudBindingStatus
        if !hasBookmark {
            nextStatus = .unbound
        } else if let persistedScopeId {
            let trimmed = persistedScopeId.trimmingCharacters(in: .whitespacesAndNewlines)
            nextStatus = trimmed.isEmpty ? .boundPendingResolution : .bound(scopeId: trimmed)
        } else {
            nextStatus = .boundPendingResolution
        }
        return lock.withLock {
            _epoch &+= 1
            _status = nextStatus
            return TripCloudBindingSnapshot(epoch: _epoch, status: _status)
        }
    }

    /// Atomically applies a bookmark-resolved `scopeId` guarded by `expectedEpoch` (R4-01).
    /// - Rejects stale resolutions if `unbindFolder()` or `bindFolder()` advanced `_epoch` concurrently.
    /// - Backfills `.boundPendingResolution` -> `.bound(scopeId:)` without bumping `_epoch` so the
    ///   triggering sync continues seamlessly.
    /// - When `.bound(previous)` mismatches `resolvedScopeId`, advances `_epoch` and updates to the new scope
    ///   (without migrating or clearing `previous`'s pending deletions).
    @discardableResult
    public func applyResolvedBookmarkScope(
        _ resolvedScopeId: String,
        expectedEpoch: UInt64,
        persistScopeId: ((String) -> Void)? = nil
    ) -> BookmarkResolutionApplyOutcome {
        let trimmed = resolvedScopeId.trimmingCharacters(in: .whitespacesAndNewlines)
        return lock.withLock {
            guard !trimmed.isEmpty, _epoch == expectedEpoch else {
                return .rejectedStale(currentEpoch: _epoch, currentStatus: _status)
            }
            switch _status {
            case .unbound:
                return .rejectedStale(currentEpoch: _epoch, currentStatus: _status)
            case .boundPendingResolution:
                _status = .bound(scopeId: trimmed)
                persistScopeId?(trimmed)
                return .backfilled(epoch: _epoch, scopeId: trimmed)
            case .bound(let previous):
                if previous == trimmed {
                    persistScopeId?(trimmed)
                    return .unchanged(epoch: _epoch, scopeId: trimmed)
                }
                _epoch &+= 1
                _status = .bound(scopeId: trimmed)
                persistScopeId?(trimmed)
                return .updatedMismatch(previousScopeId: previous, newEpoch: _epoch, scopeId: trimmed)
            }
        }
    }
}

/// Immutable context captured once at the start of a two-phase cloud deletion transaction (R3-01 / R4-01).
/// `prepare`, `commit`, and `rollback` MUST operate exclusively on this fixed context and NEVER
/// re-resolve the currently bound cloud folder.
public struct TripDeleteTransactionContext: Equatable, Sendable {
    /// Reference-type per-owner lease lifecycle handle (Phase 1.3 P1-01): keyed by `ownerToken`
    /// (`hooksInstanceId::leaseToken`) so independent hooks instances sharing a copied context remain
    /// isolated while any terminated owner state permanently blocks re-activation even after
    /// bounded `retiredLeaseTokens` FIFO eviction.
    internal final class LeaseLifecycleHandle: @unchecked Sendable {
        internal enum State: Equatable {
            case unprepared
            case active
            case terminated
        }

        private let lock = NSLock()
        private var statesByOwner: [String: State] = [:]

        internal init() {}

        internal func state(for ownerToken: String) -> State {
            lock.withLock { statesByOwner[ownerToken] ?? .unprepared }
        }

        internal func isTerminated(for ownerToken: String) -> Bool {
            lock.withLock { statesByOwner[ownerToken] == .terminated }
        }

        @discardableResult
        internal func markActive(for ownerToken: String) -> Bool {
            lock.withLock {
                if statesByOwner[ownerToken] == .terminated {
                    return false
                }
                statesByOwner[ownerToken] = .active
                return true
            }
        }

        internal func markTerminated(for ownerToken: String) {
            lock.withLock {
                statesByOwner[ownerToken] = .terminated
            }
        }
    }

    public let sessionId: String
    public let scopeId: String?
    public let bindingStatus: TripCloudBindingStatus
    public let bindingEpoch: UInt64
    public let transactionId: String
    /// Per-context non-forgeable lease identity (Phase 1.2 P1-03): auto-generated internally and
    /// never exposed in `public init`, ensuring independent callers sharing a `transactionId` cannot
    /// forge or collide lease tokens.
    internal let leaseToken: String
    /// Reference-type lease lifecycle box surviving value copies of this context.
    internal let leaseLifecycle: LeaseLifecycleHandle

    public init(
        sessionId: String,
        scopeId: String?,
        bindingStatus: TripCloudBindingStatus,
        bindingEpoch: UInt64,
        transactionId: String = UUID().uuidString
    ) {
        self.sessionId = sessionId
        self.scopeId = scopeId
        self.bindingStatus = bindingStatus
        self.bindingEpoch = bindingEpoch
        self.transactionId = transactionId
        self.leaseToken = UUID().uuidString
        self.leaseLifecycle = LeaseLifecycleHandle()
    }

    public init(
        sessionId: String,
        scopeId: String?,
        bindingEpoch: UInt64,
        transactionId: String = UUID().uuidString
    ) {
        self.sessionId = sessionId
        self.scopeId = scopeId
        if let scopeId {
            let trimmed = scopeId.trimmingCharacters(in: .whitespacesAndNewlines)
            self.bindingStatus = trimmed.isEmpty ? .unbound : .bound(scopeId: trimmed)
        } else {
            self.bindingStatus = .unbound
        }
        self.bindingEpoch = bindingEpoch
        self.transactionId = transactionId
        self.leaseToken = UUID().uuidString
        self.leaseLifecycle = LeaseLifecycleHandle()
    }

    /// Explicit logical `Equatable` comparing the 5 public transaction fields so internal `leaseToken`
    /// and `leaseLifecycle` never alter external value-equality semantics.
    public static func == (lhs: TripDeleteTransactionContext, rhs: TripDeleteTransactionContext) -> Bool {
        lhs.sessionId == rhs.sessionId
            && lhs.scopeId == rhs.scopeId
            && lhs.bindingStatus == rhs.bindingStatus
            && lhs.bindingEpoch == rhs.bindingEpoch
            && lhs.transactionId == rhs.transactionId
    }
}

/// Persisted payload inside local `CustomTrips/Deleted/<sessionId>.deleted` (R4-02).
/// Backward-compatible with legacy `{"sessionId":"...","deletedAt":...}` files; new writes include
/// `scopeId`, `transactionId`, and `stage` so crash-recovery reconciliation can unambiguously attribute
/// a committed local deletion intent to its exact `.preparing` cloud deletion transaction.
public struct LocalDeletionMarkerRecord: Codable, Equatable, Sendable {
    public static let validLocalDeleteIntentStage = "local_delete_intent"

    public let sessionId: String
    public let deletedAt: TimeInterval?
    public let scopeId: String?
    public let transactionId: String?
    public let stage: String?

    public init(
        sessionId: String,
        deletedAt: TimeInterval? = nil,
        scopeId: String? = nil,
        transactionId: String? = nil,
        stage: String? = nil
    ) {
        self.sessionId = sessionId
        self.deletedAt = deletedAt
        self.scopeId = scopeId
        self.transactionId = transactionId
        self.stage = stage
    }

    /// True iff this marker carries a complete attributed transaction (`scopeId`, `transactionId`, and `stage == "local_delete_intent"`).
    public var hasAttributedTransaction: Bool {
        guard let scopeId, !scopeId.isEmpty,
              let transactionId, !transactionId.isEmpty,
              stage == Self.validLocalDeleteIntentStage else {
            return false
        }
        return true
    }

    /// Strict attribution check (R5-01): returns `true` ONLY when `scopeId`, `transactionId`,
    /// and `stage == "local_delete_intent"` are all present and exactly match the `.preparing` transaction.
    /// Legacy or unbound markers (missing `scopeId`, `transactionId`, or `stage`) always return `false`.
    public func matchesTransaction(scopeId: String, transactionId: String?) -> Bool {
        guard stage == Self.validLocalDeleteIntentStage else {
            return false
        }
        guard let markerScope = self.scopeId, !markerScope.isEmpty, markerScope == scopeId else {
            return false
        }
        guard let markerTx = self.transactionId, !markerTx.isEmpty,
              let expectedTx = transactionId, !expectedTx.isEmpty else {
            return false
        }
        return markerTx == expectedTx
    }
}

/// Strict fail-closed read outcome for a single local `CustomTrips/Deleted/<sessionId>.deleted` file (R4-02 / R5-02).
public enum LocalDeletionMarkerReadOutcome: Equatable, Sendable {
    case notFound
    case loaded(LocalDeletionMarkerRecord)
    case ioFailure(TripPersistenceError)
}

/// Per-file failure entry produced when scanning `Deleted/*.deleted` (R5-02).
public struct LocalDeletionMarkerFailure: Equatable, Sendable {
    public let fileName: String
    public let fileStem: String
    public let error: TripPersistenceError

    public init(fileName: String, fileStem: String, error: TripPersistenceError) {
        self.fileName = fileName
        self.fileStem = fileStem
        self.error = error
    }
}

/// Unified directory scan outcome for `Deleted/*.deleted` shared by startup recovery, sync, import, and export (R5-02).
public enum LocalDeletionMarkerScanOutcome: Equatable, Sendable {
    case scanned(validMarkers: [LocalDeletionMarkerRecord], failures: [LocalDeletionMarkerFailure])
    case directoryFailure(TripPersistenceError)
}

/// Persisted record inside `SyncPendingDeletions/<scopeId>/<safeId>.pending`.
public struct PendingDeletionRecord: Codable, Equatable, Sendable {
    public let sessionId: String
    public let phase: PendingDeletionPhase
    public let recordedAt: TimeInterval
    public let transactionId: String?

    public init(
        sessionId: String,
        phase: PendingDeletionPhase,
        recordedAt: TimeInterval,
        transactionId: String? = nil
    ) {
        self.sessionId = sessionId
        self.phase = phase
        self.recordedAt = recordedAt
        self.transactionId = transactionId
    }
}

/// Persisted record inside `SyncPendingSaves/<scopeId>/<safeId>.pending` with monotonic `opSeq`
/// so a stale drain upload never clears a newer concurrent edit's pending save.
public struct PendingSaveRecord: Codable, Equatable, Sendable {
    public let sessionId: String
    public let opSeq: UInt64
    public let recordedAt: TimeInterval

    public init(
        sessionId: String,
        opSeq: UInt64,
        recordedAt: TimeInterval
    ) {
        self.sessionId = sessionId
        self.opSeq = opSeq
        self.recordedAt = recordedAt
    }
}

/// Persistent per-scope sync outbox & confirmed remote tombstone store under:
/// - `CustomTrips/SyncPendingSaves/<scopeId>/<safeId>.pending` (monotonic `opSeq`)
/// - `CustomTrips/SyncPendingDeletions/<scopeId>/<safeId>.pending` (2-phase: `preparing` / `committed`)
/// - `CustomTrips/SyncConfirmedDeletions/<scopeId>/<safeId>.deleted` (per-scope confirmed remote tombstones)
///
/// Strictly separated from `CustomTrips/Deleted/` (which is owned exclusively by `TripDraftCoordinator` for
/// local crash recovery / draft cleanup and is NEVER propagated across sync folders).
public final class TripSyncOutboxStore: @unchecked Sendable {
    public static let pendingDeletionsDirectoryName = "SyncPendingDeletions"
    public static let confirmedDeletionsDirectoryName = "SyncConfirmedDeletions"
    public static let pendingSavesDirectoryName = "SyncPendingSaves"
    public static let pendingDeletionExtension = "pending"
    public static let legacyPendingDeletionExtension = "deleted"
    public static let confirmedDeletionExtension = "deleted"
    public static let pendingSaveExtension = "pending"

    private struct LegacyMarkerPayload: Codable {
        let sessionId: String
        let recordedAt: TimeInterval?
        let deletedAt: TimeInterval?
    }

    /// Type-safe lease bucket key separating attributed `transactionId` values from legacy unattributed `nil` calls (P2-01).
    private enum ActiveTransactionLeaseKey: Hashable {
        case attributed(String)
        case unattributedLegacy
    }

    /// Per-transaction active lease bucket separating named per-holder `tokens` (with optional
    /// lifecycle handles used by `makeCloudDeletionTransactionHooks`) from legacy direct-API `anonymousCount` (Phase 1.2/1.3).
    private struct ActiveLeaseBucket {
        var tokens: [String: TripDeleteTransactionContext.LeaseLifecycleHandle?] = [:]
        var anonymousCount: Int = 0

        var isEmpty: Bool { tokens.isEmpty && anonymousCount == 0 }
        var totalCount: Int { tokens.count + anonymousCount }
    }

    /// Exact receipt binding a committed named lease token to its `(activeTxKey, leaseKey)` so delayed
    /// same-transaction co-holder commits remain idempotent after `drainOutbox` clears disk (Phase 1.3 P1-01).
    private struct CommittedLeaseReceipt: Equatable {
        let activeTxKey: String
        let leaseKey: ActiveTransactionLeaseKey
    }

    /// Amortized O(1) FIFO-bounded token set (Phase 1.3 P1-01).
    private struct BoundedTokenSet {
        let capacity: Int
        private var set: Set<String> = []
        private var order: [String] = []
        private var head: Int = 0

        init(capacity: Int) {
            self.capacity = max(0, capacity)
        }

        func contains(_ token: String) -> Bool {
            set.contains(token)
        }

        mutating func insert(_ token: String) {
            guard capacity > 0 else { return }
            guard set.insert(token).inserted else { return }
            order.append(token)
            evictIfNeeded()
        }

        private mutating func evictIfNeeded() {
            while set.count > capacity && head < order.count {
                let oldest = order[head]
                head += 1
                set.remove(oldest)
            }
            if head >= 64 && head * 2 >= order.count {
                order.removeFirst(head)
                head = 0
            }
        }
    }

    /// Amortized O(1) FIFO-bounded token map (Phase 1.3 P1-01).
    private struct BoundedTokenMap<Value> {
        let capacity: Int
        private var map: [String: Value] = [:]
        private var order: [String] = []
        private var head: Int = 0

        init(capacity: Int) {
            self.capacity = max(0, capacity)
        }

        subscript(_ token: String) -> Value? {
            map[token]
        }

        mutating func set(_ value: Value, for token: String) {
            guard capacity > 0 else { return }
            let isNew = (map[token] == nil)
            map[token] = value
            if isNew {
                order.append(token)
                evictIfNeeded()
            }
        }

        mutating func removeAll(where shouldRemove: (String, Value) -> Bool) {
            var removedAny = false
            for (k, v) in map where shouldRemove(k, v) {
                map.removeValue(forKey: k)
                removedAny = true
            }
            if removedAny {
                order = order[head...].filter { map[$0] != nil }
                head = 0
            }
        }

        private mutating func evictIfNeeded() {
            while map.count > capacity && head < order.count {
                let oldest = order[head]
                head += 1
                map.removeValue(forKey: oldest)
            }
            if head >= 64 && head * 2 >= order.count {
                order.removeFirst(head)
                head = 0
            }
        }
    }

    internal static let defaultMaxRetiredLeaseTokens = 4096
    internal static let defaultMaxCommittedLeaseReceipts = 1024

    /// Distinguishes a first `.preparing -> .committed` transition from an idempotent duplicate commit
    /// or a CAS/ownership rejection (Phase 1.2 P1-03).
    internal enum CommitPendingDeletionOutcome: Equatable, Sendable {
        case committedNow
        case alreadyCommitted
        case rejected
    }

    private let lock = NSLock()
    private let storageDirectory: URL
    private let fileSystem: TripFileSystem

    private var _nextOpSeq: UInt64 = 0
    /// Single-lock authoritative registry of active `.preparing` deletion transactions,
    /// keyed by `"<safeScopeId>::<safeSessionId>"` -> `[ActiveTransactionLeaseKey: ActiveLeaseBucket]` (Phase 1.2 P1-02 / P1-03).
    private var activePreparedTransactions: [String: [ActiveTransactionLeaseKey: ActiveLeaseBucket]] = [:]
    /// Bounded FIFO set of retired lease tokens (`unprepared -> active -> terminated`), complemented by
    /// per-context `LeaseLifecycleHandle` so post-eviction ABA remains impossible (Phase 1.3 P1-01).
    private var retiredLeaseTokens: BoundedTokenSet
    /// Bounded FIFO map of committed named lease receipts for post-drain co-holder idempotency (Phase 1.3 P1-01).
    private var committedLeaseReceipts: BoundedTokenMap<CommittedLeaseReceipt>
    /// Monotonic per-`(scopeId, sessionId)` generation counter incremented on every lock-protected
    /// lease or on-disk transaction state mutation to defeat same-`transactionId` ABA races (P1-01).
    private var activeLeaseGeneration: [String: UInt64] = [:]

    public init(
        storageDirectory: URL,
        fileSystem: TripFileSystem = DefaultTripFileSystem()
    ) {
        self.storageDirectory = storageDirectory
        self.fileSystem = fileSystem
        self.retiredLeaseTokens = BoundedTokenSet(capacity: Self.defaultMaxRetiredLeaseTokens)
        self.committedLeaseReceipts = BoundedTokenMap(capacity: Self.defaultMaxCommittedLeaseReceipts)
    }

    internal init(
        storageDirectory: URL,
        fileSystem: TripFileSystem = DefaultTripFileSystem(),
        maxRetiredLeaseTokens: Int,
        maxCommittedLeaseReceipts: Int
    ) {
        self.storageDirectory = storageDirectory
        self.fileSystem = fileSystem
        self.retiredLeaseTokens = BoundedTokenSet(capacity: maxRetiredLeaseTokens)
        self.committedLeaseReceipts = BoundedTokenMap(capacity: maxCommittedLeaseReceipts)
    }

    // MARK: - Strict Pending & Confirmed Deletion Decoders (Phase 1.2 P0-01)

    private static let modernIndicatorKeys: Set<String> = ["phase", "transactionId", "schemaVersion", "stage", "scopeId"]
    private static let allowedModernPendingKeys: Set<String> = ["sessionId", "phase", "recordedAt", "transactionId"]
    private static let allowedLegacyMarkerKeys: Set<String> = ["sessionId", "recordedAt", "deletedAt"]

    private static func parseNonNegativeFiniteTimestamp(
        _ raw: Any,
        key: String,
        fileName: String
    ) -> Result<TimeInterval, TripPersistenceError> {
        guard let num = raw as? NSNumber,
              CFGetTypeID(num) != CFBooleanGetTypeID() else {
            return .failure(
                .corruptedFile(
                    fileName: fileName,
                    reason: "待删除记录字段 \(key) 必须为合法数值"
                )
            )
        }
        let value = num.doubleValue
        guard value.isFinite && value >= 0 else {
            return .failure(
                .corruptedFile(
                    fileName: fileName,
                    reason: "待删除记录字段 \(key) 数值非法"
                )
            )
        }
        return .success(value)
    }

    /// Strict fail-closed parser for `SyncPendingDeletions/<scopeId>/*.pending` and legacy `*.deleted` files (Phase 1.2 P0-01).
    /// - Modern records (containing any of `phase`, `transactionId`, `schemaVersion`, `stage`, `scopeId`) NEVER fall back
    ///   to legacy `.committed` decoding; missing `recordedAt`, invalid `phase`, wrong field types, or unknown keys fail closed.
    /// - Legacy records MUST contain only `{"sessionId", "recordedAt", "deletedAt"}` AND at least one valid non-boolean
    ///   finite `>= 0` timestamp (`recordedAt` or `deletedAt`); bare `{"sessionId":"..."}` is rejected fail-closed.
    /// - Validates `sessionId` against `expectedSessionId` (exact match for single-file paths; `sanitizeSessionId` match for directory scans).
    internal static func parsePendingDeletionRecordData(
        _ data: Data,
        expectedSessionId: String?,
        requireExactSessionIdMatch: Bool,
        fileName: String
    ) -> Result<PendingDeletionRecord, TripPersistenceError> {
        guard !data.isEmpty else {
            return .failure(.corruptedFile(fileName: fileName, reason: "待删除标记文件为空（0 字节）"))
        }
        guard let text = String(data: data, encoding: .utf8),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .failure(.corruptedFile(fileName: fileName, reason: "待删除标记文件编码非法或为空白"))
        }
        let rawObj: Any
        do {
            rawObj = try JSONSerialization.jsonObject(with: data, options: [])
        } catch {
            return .failure(.corruptedFile(fileName: fileName, reason: "待删除标记文件不是合法 JSON 对象"))
        }
        guard let dict = rawObj as? [String: Any] else {
            return .failure(.corruptedFile(fileName: fileName, reason: "待删除标记文件顶层必须为 JSON 对象"))
        }
        guard let rawSid = dict["sessionId"] as? String else {
            return .failure(.corruptedFile(fileName: fileName, reason: "待删除标记文件缺少合法字符串字段 sessionId"))
        }
        let sessionId = rawSid.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sessionId.isEmpty else {
            return .failure(.corruptedFile(fileName: fileName, reason: "待删除标记文件 sessionId 为空"))
        }
        if let expected = expectedSessionId {
            if requireExactSessionIdMatch {
                if sessionId != expected {
                    return .failure(
                        .corruptedFile(
                            fileName: fileName,
                            reason: "待删除标记文件 sessionId（\(sessionId)）与目标行程（\(expected)）不匹配"
                        )
                    )
                }
            } else {
                let sanitizedSid = TripFolderSyncEngine.sanitizeSessionId(sessionId)
                if sessionId != expected && sanitizedSid != expected {
                    return .failure(
                        .corruptedFile(
                            fileName: fileName,
                            reason: "待删除标记文件 sessionId（\(sessionId)）与文件名（\(expected)）不匹配"
                        )
                    )
                }
            }
        }

        let keys = Set(dict.keys)
        if !keys.isDisjoint(with: modernIndicatorKeys) {
            guard keys.isSubset(of: allowedModernPendingKeys) else {
                return .failure(.corruptedFile(fileName: fileName, reason: "现代待删除事务文件包含未定义字段"))
            }
            guard let rawPhase = dict["phase"] as? String,
                  let phase = PendingDeletionPhase(rawValue: rawPhase) else {
                return .failure(.corruptedFile(fileName: fileName, reason: "现代待删除事务文件 phase 缺失或非法"))
            }
            guard let rawRecordedAt = dict["recordedAt"], !(rawRecordedAt is NSNull) else {
                return .failure(.corruptedFile(fileName: fileName, reason: "现代待删除事务文件缺少必需字段 recordedAt"))
            }
            let recordedAt: TimeInterval
            switch parseNonNegativeFiniteTimestamp(rawRecordedAt, key: "recordedAt", fileName: fileName) {
            case .success(let ts): recordedAt = ts
            case .failure(let err): return .failure(err)
            }
            var txId: String? = nil
            if let rawTx = dict["transactionId"], !(rawTx is NSNull) {
                guard let txStr = rawTx as? String else {
                    return .failure(.corruptedFile(fileName: fileName, reason: "现代待删除事务文件 transactionId 类型非法"))
                }
                let trimmed = txStr.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else {
                    return .failure(.corruptedFile(fileName: fileName, reason: "现代待删除事务文件 transactionId 为空字符串"))
                }
                txId = trimmed
            }
            return .success(
                PendingDeletionRecord(
                    sessionId: sessionId,
                    phase: phase,
                    recordedAt: recordedAt,
                    transactionId: txId
                )
            )
        }

        // Strict Legacy path: only keys in {sessionId, recordedAt, deletedAt} AND at least one valid timestamp.
        guard keys.isSubset(of: allowedLegacyMarkerKeys) else {
            return .failure(.corruptedFile(fileName: fileName, reason: "遗留待删除标记包含非法未知字段"))
        }
        var parsedRecordedAt: TimeInterval? = nil
        if let rawRecordedAt = dict["recordedAt"], !(rawRecordedAt is NSNull) {
            switch parseNonNegativeFiniteTimestamp(rawRecordedAt, key: "recordedAt", fileName: fileName) {
            case .success(let ts): parsedRecordedAt = ts
            case .failure(let err): return .failure(err)
            }
        }
        var parsedDeletedAt: TimeInterval? = nil
        if let rawDeletedAt = dict["deletedAt"], !(rawDeletedAt is NSNull) {
            switch parseNonNegativeFiniteTimestamp(rawDeletedAt, key: "deletedAt", fileName: fileName) {
            case .success(let ts): parsedDeletedAt = ts
            case .failure(let err): return .failure(err)
            }
        }
        guard let timestamp = parsedRecordedAt ?? parsedDeletedAt else {
            return .failure(.corruptedFile(fileName: fileName, reason: "遗留待删除标记缺少有效时间戳（recordedAt / deletedAt）"))
        }
        return .success(
            PendingDeletionRecord(
                sessionId: sessionId,
                phase: .committed,
                recordedAt: timestamp,
                transactionId: nil
            )
        )
    }

    /// Strict fail-closed parser for `SyncConfirmedDeletions/<scopeId>/*.deleted` validating filename stem vs `sessionId`.
    internal static func parseConfirmedDeletionRecordData(
        _ data: Data,
        expectedFileStem: String?,
        fileName: String
    ) -> Result<String, TripPersistenceError> {
        guard !data.isEmpty else {
            return .failure(.corruptedFile(fileName: fileName, reason: "已确认删除标记文件为空（0 字节）"))
        }
        guard let text = String(data: data, encoding: .utf8),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .failure(.corruptedFile(fileName: fileName, reason: "已确认删除标记文件编码非法或为空白"))
        }
        let rawObj: Any
        do {
            rawObj = try JSONSerialization.jsonObject(with: data, options: [])
        } catch {
            return .failure(.corruptedFile(fileName: fileName, reason: "已确认删除标记文件不是合法 JSON 对象"))
        }
        guard let dict = rawObj as? [String: Any] else {
            return .failure(.corruptedFile(fileName: fileName, reason: "已确认删除标记文件顶层必须为 JSON 对象"))
        }
        let keys = Set(dict.keys)
        guard keys.isSubset(of: allowedLegacyMarkerKeys) else {
            return .failure(.corruptedFile(fileName: fileName, reason: "已确认删除标记文件包含非法字段"))
        }
        guard let rawSid = dict["sessionId"] as? String else {
            return .failure(.corruptedFile(fileName: fileName, reason: "已确认删除标记文件缺少合法字符串字段 sessionId"))
        }
        let sessionId = rawSid.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sessionId.isEmpty else {
            return .failure(.corruptedFile(fileName: fileName, reason: "已确认删除标记文件 sessionId 为空"))
        }
        if let expected = expectedFileStem {
            let sanitizedSid = TripFolderSyncEngine.sanitizeSessionId(sessionId)
            if sessionId != expected && sanitizedSid != expected {
                return .failure(
                    .corruptedFile(
                        fileName: fileName,
                        reason: "已确认删除标记文件 sessionId（\(sessionId)）与文件名（\(expected)）不匹配"
                    )
                )
            }
        }
        var hasTimestamp = false
        if let rawDeletedAt = dict["deletedAt"], !(rawDeletedAt is NSNull) {
            switch parseNonNegativeFiniteTimestamp(rawDeletedAt, key: "deletedAt", fileName: fileName) {
            case .success: hasTimestamp = true
            case .failure(let err): return .failure(err)
            }
        }
        if let rawRecordedAt = dict["recordedAt"], !(rawRecordedAt is NSNull) {
            switch parseNonNegativeFiniteTimestamp(rawRecordedAt, key: "recordedAt", fileName: fileName) {
            case .success: hasTimestamp = true
            case .failure(let err): return .failure(err)
            }
        }
        guard hasTimestamp else {
            return .failure(.corruptedFile(fileName: fileName, reason: "已确认删除标记文件缺少有效时间戳（deletedAt / recordedAt）"))
        }
        return .success(sessionId)
    }

    /// Computes a stable cross-run FNV-1a 64-bit hex scope ID for a sync folder URL.
    /// Resolves symlinks and strips trailing slashes (except `"/"`) so equivalent paths
    /// (e.g. `/tmp/foo/` and `/private/tmp/foo`) always map to the same scope.
    public static func scopeId(for folderURL: URL) -> String {
        var path = folderURL.standardizedFileURL.resolvingSymlinksInPath().path
        while path.count > 1 && path.hasSuffix("/") {
            path.removeLast()
        }
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in path.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return String(format: "%016llx", hash)
    }

    public func deletionsDir(scopeId: String) -> URL {
        storageDirectory
            .appendingPathComponent(Self.pendingDeletionsDirectoryName, isDirectory: true)
            .appendingPathComponent(TripFolderSyncEngine.sanitizeSessionId(scopeId), isDirectory: true)
    }

    public func confirmedDeletionsDir(scopeId: String) -> URL {
        storageDirectory
            .appendingPathComponent(Self.confirmedDeletionsDirectoryName, isDirectory: true)
            .appendingPathComponent(TripFolderSyncEngine.sanitizeSessionId(scopeId), isDirectory: true)
    }

    public func savesDir(scopeId: String) -> URL {
        storageDirectory
            .appendingPathComponent(Self.pendingSavesDirectoryName, isDirectory: true)
            .appendingPathComponent(TripFolderSyncEngine.sanitizeSessionId(scopeId), isDirectory: true)
    }

    private func deletionFileURL(sessionId: String, scopeId: String) -> URL {
        deletionsDir(scopeId: scopeId)
            .appendingPathComponent("\(TripFolderSyncEngine.sanitizeSessionId(sessionId)).\(Self.pendingDeletionExtension)")
    }

    private func legacyDeletionFileURL(sessionId: String, scopeId: String) -> URL {
        deletionsDir(scopeId: scopeId)
            .appendingPathComponent("\(TripFolderSyncEngine.sanitizeSessionId(sessionId)).\(Self.legacyPendingDeletionExtension)")
    }

    private func confirmedDeletionFileURL(sessionId: String, scopeId: String) -> URL {
        confirmedDeletionsDir(scopeId: scopeId)
            .appendingPathComponent("\(TripFolderSyncEngine.sanitizeSessionId(sessionId)).\(Self.confirmedDeletionExtension)")
    }

    private func saveFileURL(sessionId: String, scopeId: String) -> URL {
        savesDir(scopeId: scopeId)
            .appendingPathComponent("\(TripFolderSyncEngine.sanitizeSessionId(sessionId)).\(Self.pendingSaveExtension)")
    }

    private func activeTxKey(sessionId: String, scopeId: String) -> String {
        "\(TripFolderSyncEngine.sanitizeSessionId(scopeId))::\(TripFolderSyncEngine.sanitizeSessionId(sessionId))"
    }

    private static func leaseKey(for transactionId: String?) -> ActiveTransactionLeaseKey {
        if let transactionId, !transactionId.isEmpty {
            return .attributed(transactionId)
        }
        return .unattributedLegacy
    }

    private func currentLeaseGenerationLocked(sessionId: String, scopeId: String) -> UInt64 {
        activeLeaseGeneration[activeTxKey(sessionId: sessionId, scopeId: scopeId)] ?? 0
    }

    private func bumpLeaseGenerationLocked(sessionId: String, scopeId: String) {
        let key = activeTxKey(sessionId: sessionId, scopeId: scopeId)
        activeLeaseGeneration[key, default: 0] &+= 1
    }

    private func isLeaseTokenOwnedLocked(
        sessionId: String,
        scopeId: String,
        transactionId: String?,
        leaseToken: String
    ) -> Bool {
        let key = activeTxKey(sessionId: sessionId, scopeId: scopeId)
        let targetKey = Self.leaseKey(for: transactionId)
        return activePreparedTransactions[key]?[targetKey]?.tokens[leaseToken] != nil
    }

    private func hasNamedLeaseHoldersLocked(
        sessionId: String,
        scopeId: String,
        transactionId: String?
    ) -> Bool {
        let key = activeTxKey(sessionId: sessionId, scopeId: scopeId)
        let targetKey = Self.leaseKey(for: transactionId)
        return activePreparedTransactions[key]?[targetKey]?.tokens.isEmpty == false
    }

    private func hasAnonymousLeaseHoldersLocked(
        sessionId: String,
        scopeId: String,
        transactionId: String?
    ) -> Bool {
        let key = activeTxKey(sessionId: sessionId, scopeId: scopeId)
        let targetKey = Self.leaseKey(for: transactionId)
        return (activePreparedTransactions[key]?[targetKey]?.anonymousCount ?? 0) > 0
    }

    /// Returns `true` iff any active holder OTHER than the caller's own lease (`leaseToken`, or 1 anonymous
    /// holder when `leaseToken == nil`) is currently active on `(scopeId, sessionId, transactionId)`.
    private func hasOtherActiveHoldersLocked(
        sessionId: String,
        scopeId: String,
        transactionId: String?,
        excludingLeaseToken: String?
    ) -> Bool {
        let key = activeTxKey(sessionId: sessionId, scopeId: scopeId)
        guard let buckets = activePreparedTransactions[key], !buckets.isEmpty else {
            return false
        }
        let targetKey = Self.leaseKey(for: transactionId)
        for (bucketKey, bucket) in buckets where !bucket.isEmpty {
            if bucketKey != targetKey {
                return true
            }
            if let token = excludingLeaseToken {
                let otherTokensCount = bucket.tokens[token] != nil ? (bucket.tokens.count - 1) : bucket.tokens.count
                if otherTokensCount > 0 || bucket.anonymousCount > 0 {
                    return true
                }
            } else {
                // Anonymous caller: named tokens are ALWAYS other holders; anonymousCount > 1 means another anonymous holder.
                if !bucket.tokens.isEmpty || bucket.anonymousCount > 1 {
                    return true
                }
            }
        }
        return false
    }

    @discardableResult
    private func registerActivePreparedLocked(
        sessionId: String,
        scopeId: String,
        leaseKey: ActiveTransactionLeaseKey,
        leaseToken: String?,
        leaseHandle: TripDeleteTransactionContext.LeaseLifecycleHandle? = nil
    ) -> Bool {
        let key = activeTxKey(sessionId: sessionId, scopeId: scopeId)
        var buckets = activePreparedTransactions[key] ?? [:]
        var bucket = buckets[leaseKey] ?? ActiveLeaseBucket()
        if let token = leaseToken {
            guard bucket.tokens[token] == nil else {
                return false
            }
            if let leaseHandle, !leaseHandle.markActive(for: token) {
                return false
            }
            bucket.tokens[token] = leaseHandle
        } else {
            bucket.anonymousCount += 1
        }
        buckets[leaseKey] = bucket
        activePreparedTransactions[key] = buckets
        bumpLeaseGenerationLocked(sessionId: sessionId, scopeId: scopeId)
        return true
    }

    /// Atomically retires all superseded buckets on `(scopeId, sessionId)` (different from `replacingWith`),
    /// marking their handles terminated without issuing commit receipts, then registers the new holder.
    private func supersedeActivePreparedLocked(
        sessionId: String,
        scopeId: String,
        replacingWith leaseKey: ActiveTransactionLeaseKey,
        newLeaseToken: String?,
        newLeaseHandle: TripDeleteTransactionContext.LeaseLifecycleHandle? = nil
    ) {
        let key = activeTxKey(sessionId: sessionId, scopeId: scopeId)
        var buckets = activePreparedTransactions[key] ?? [:]
        for (bucketKey, bucket) in buckets where bucketKey != leaseKey {
            for (oldToken, oldHandle) in bucket.tokens {
                oldHandle?.markTerminated(for: oldToken)
                retiredLeaseTokens.insert(oldToken)
            }
            buckets.removeValue(forKey: bucketKey)
        }
        var targetBucket = buckets[leaseKey] ?? ActiveLeaseBucket()
        if let token = newLeaseToken {
            if targetBucket.tokens[token] == nil {
                if let newLeaseHandle {
                    _ = newLeaseHandle.markActive(for: token)
                }
                targetBucket.tokens[token] = newLeaseHandle
            }
        } else {
            targetBucket.anonymousCount += 1
        }
        buckets[leaseKey] = targetBucket
        activePreparedTransactions[key] = buckets
        bumpLeaseGenerationLocked(sessionId: sessionId, scopeId: scopeId)
    }

    /// Atomically finalizes all active leases on `(scopeId, sessionId)` AFTER `.committed` is durably written:
    /// - All named holders of `committedTx` are terminated, retired, AND issued exact `CommittedLeaseReceipt`s
    ///   so delayed co-holder commits remain idempotent even after `drainOutbox` clears the disk file.
    /// - Any other stale buckets are terminated & retired WITHOUT commit receipts.
    /// - Clears `activePreparedTransactions[key]` completely and bumps `activeLeaseGeneration[key]`.
    private func finalizeCommittedTransactionLocked(
        sessionId: String,
        scopeId: String,
        committedTx: String?,
        callerLeaseToken: String?,
        callerLeaseHandle: TripDeleteTransactionContext.LeaseLifecycleHandle? = nil
    ) {
        let key = activeTxKey(sessionId: sessionId, scopeId: scopeId)
        let committedKey = Self.leaseKey(for: committedTx)
        let receipt = CommittedLeaseReceipt(activeTxKey: key, leaseKey: committedKey)
        if let buckets = activePreparedTransactions.removeValue(forKey: key) {
            for (bucketKey, bucket) in buckets {
                if bucketKey == committedKey {
                    for (token, handle) in bucket.tokens {
                        handle?.markTerminated(for: token)
                        retiredLeaseTokens.insert(token)
                        committedLeaseReceipts.set(receipt, for: token)
                    }
                } else {
                    for (token, handle) in bucket.tokens {
                        handle?.markTerminated(for: token)
                        retiredLeaseTokens.insert(token)
                    }
                }
            }
        }
        if let token = callerLeaseToken {
            callerLeaseHandle?.markTerminated(for: token)
            retiredLeaseTokens.insert(token)
            committedLeaseReceipts.set(receipt, for: token)
        }
        bumpLeaseGenerationLocked(sessionId: sessionId, scopeId: scopeId)
    }

    /// Invalidates all remaining active leases on `(scopeId, sessionId)` without issuing commit receipts
    /// (preserves existing `committedLeaseReceipts`).
    private func invalidateAllActivePreparedLocked(sessionId: String, scopeId: String) {
        let key = activeTxKey(sessionId: sessionId, scopeId: scopeId)
        if let buckets = activePreparedTransactions.removeValue(forKey: key) {
            for (_, bucket) in buckets {
                for (token, handle) in bucket.tokens {
                    handle?.markTerminated(for: token)
                    retiredLeaseTokens.insert(token)
                }
            }
        }
        bumpLeaseGenerationLocked(sessionId: sessionId, scopeId: scopeId)
    }

    /// Clears all in-memory transaction state for `scopeId` (terminating any live handles and removing receipts).
    private func invalidateScopeStateLocked(scopeId: String) {
        let prefix = "\(TripFolderSyncEngine.sanitizeSessionId(scopeId))::"
        let matchingKeys = activePreparedTransactions.keys.filter { $0.hasPrefix(prefix) }
        for key in matchingKeys {
            if let buckets = activePreparedTransactions.removeValue(forKey: key) {
                for (_, bucket) in buckets {
                    for (token, handle) in bucket.tokens {
                        handle?.markTerminated(for: token)
                        retiredLeaseTokens.insert(token)
                    }
                }
            }
        }
        for key in activeLeaseGeneration.keys where key.hasPrefix(prefix) {
            activeLeaseGeneration.removeValue(forKey: key)
        }
        committedLeaseReceipts.removeAll { _, receipt in
            receipt.activeTxKey.hasPrefix(prefix)
        }
    }

    private func isPreparedTransactionActiveLocked(sessionId: String, scopeId: String, transactionId: String?) -> Bool {
        let key = activeTxKey(sessionId: sessionId, scopeId: scopeId)
        guard let buckets = activePreparedTransactions[key], !buckets.isEmpty else {
            return false
        }
        if let transactionId, !transactionId.isEmpty {
            return buckets[.attributed(transactionId)]?.isEmpty == false
        }
        return buckets.values.contains { !$0.isEmpty }
    }

    private func hasActiveAttributedTransactionLocked(
        sessionId: String,
        scopeId: String,
        excluding: String? = nil
    ) -> Bool {
        let key = activeTxKey(sessionId: sessionId, scopeId: scopeId)
        guard let buckets = activePreparedTransactions[key], !buckets.isEmpty else {
            return false
        }
        for (txKey, bucket) in buckets where !bucket.isEmpty {
            switch txKey {
            case .unattributedLegacy:
                continue
            case .attributed(let tx):
                if let excluding, tx == excluding {
                    continue
                }
                return true
            }
        }
        return false
    }

    /// Consumes ONLY the caller's own lease (`leaseToken`, moving it to `retiredLeaseTokens` and terminating
    /// its handle, or decrementing `anonymousCount` when `leaseToken == nil`). Anonymous calls NEVER consume named `tokens`.
    @discardableResult
    private func consumeActivePreparedLocked(
        sessionId: String,
        scopeId: String,
        transactionId: String?,
        leaseToken: String?,
        leaseHandle: TripDeleteTransactionContext.LeaseLifecycleHandle? = nil
    ) -> Bool {
        let key = activeTxKey(sessionId: sessionId, scopeId: scopeId)
        guard var buckets = activePreparedTransactions[key] else {
            return false
        }
        let targetKey = Self.leaseKey(for: transactionId)
        guard var bucket = buckets[targetKey] else {
            return false
        }
        let consumed: Bool
        if let token = leaseToken {
            if let removedHandle = bucket.tokens.removeValue(forKey: token) {
                removedHandle?.markTerminated(for: token)
                leaseHandle?.markTerminated(for: token)
                retiredLeaseTokens.insert(token)
                consumed = true
            } else {
                consumed = false
            }
        } else {
            if bucket.anonymousCount > 0 {
                bucket.anonymousCount -= 1
                consumed = true
            } else {
                consumed = false
            }
        }
        guard consumed else { return false }
        if bucket.isEmpty {
            buckets.removeValue(forKey: targetKey)
        } else {
            buckets[targetKey] = bucket
        }
        if buckets.isEmpty {
            activePreparedTransactions.removeValue(forKey: key)
        } else {
            activePreparedTransactions[key] = buckets
        }
        bumpLeaseGenerationLocked(sessionId: sessionId, scopeId: scopeId)
        return true
    }

    // MARK: - Two-Phase Pending Deletions (R2-03 + R3-01)

    /// Phase 1: Atomically writes a `.preparing` deletion marker BEFORE local formal deletion
    /// and registers the transaction as actively in-flight in this process so concurrent
    /// `reconcilePreparedDeletions` never rolls back a live transaction.
    /// R6-02a: Idempotent against existing unfinished (`.preparing` / `.committed` / legacy)
    /// deletion records in the same scope — NEVER overwrites an existing valid pending deletion
    /// and NEVER registers a new active transaction token when reusing an existing record so a
    /// failed retry rollback cannot clobber the original transaction.
    /// Throws `TripPersistenceError` immediately on `ENOSPC` / `EIO` / `EACCES` so the caller aborts local deletion.
    public func preparePendingDeletion(
        sessionId: String,
        scopeId: String,
        transactionId: String? = nil,
        now: TimeInterval = Date().timeIntervalSince1970
    ) throws {
        _ = try preparePendingDeletionAcquiringLease(
            sessionId: sessionId,
            scopeId: scopeId,
            transactionId: transactionId,
            now: now
        )
    }

    /// Internal implementation of `preparePendingDeletion` enforcing one-way `leaseToken` lifecycle
    /// (`unprepared -> active -> terminated`), active re-prepare idempotency, supersede lease invalidation,
    /// and strict JSON validation.
    internal func preparePendingDeletionAcquiringLease(
        sessionId: String,
        scopeId: String,
        transactionId: String? = nil,
        leaseToken: String? = nil,
        leaseHandle: TripDeleteTransactionContext.LeaseLifecycleHandle? = nil,
        now: TimeInterval = Date().timeIntervalSince1970
    ) throws -> Bool {
        let trimmedTx = transactionId?.trimmingCharacters(in: .whitespacesAndNewlines)
        let explicitTx: String? = (trimmedTx?.isEmpty == false) ? trimmedTx : nil
        let leaseKey = Self.leaseKey(for: explicitTx)
        return try lock.withLock {
            do {
                if let token = leaseToken {
                    if leaseHandle?.isTerminated(for: token) == true || retiredLeaseTokens.contains(token) {
                        throw TripPersistenceError.ioFailed(
                            underlyingMessage: "待删除事务上下文已退役，禁止重复 prepare 以防止租约 ABA 冲突"
                        )
                    }
                    if isLeaseTokenOwnedLocked(sessionId: sessionId, scopeId: scopeId, transactionId: explicitTx, leaseToken: token) {
                        // Active token re-prepare is idempotent without double-counting.
                        return true
                    }
                }
                if explicitTx == nil && hasActiveAttributedTransactionLocked(sessionId: sessionId, scopeId: scopeId) {
                    return false
                }
                let legacyURL = legacyDeletionFileURL(sessionId: sessionId, scopeId: scopeId)
                do {
                    let legacyData = try fileSystem.readData(from: legacyURL)
                    switch Self.parsePendingDeletionRecordData(
                        legacyData,
                        expectedSessionId: sessionId,
                        requireExactSessionIdMatch: true,
                        fileName: legacyURL.lastPathComponent
                    ) {
                    case .success:
                        return false
                    case .failure(let err):
                        throw err
                    }
                } catch let error as TripPersistenceError {
                    throw error
                } catch {
                    if !TripPersistenceError.isFileNotFoundError(error) {
                        throw TripPersistenceError.classify(error)
                    }
                }

                let targetURL = deletionFileURL(sessionId: sessionId, scopeId: scopeId)
                do {
                    let existingData = try fileSystem.readData(from: targetURL)
                    let existing: PendingDeletionRecord
                    switch Self.parsePendingDeletionRecordData(
                        existingData,
                        expectedSessionId: sessionId,
                        requireExactSessionIdMatch: true,
                        fileName: targetURL.lastPathComponent
                    ) {
                    case .success(let rec):
                        existing = rec
                    case .failure(let err):
                        throw err
                    }
                    if existing.phase == .committed {
                        // Never downgrade an already committed deletion record.
                        return false
                    }
                    // R6-02a + R3-01 compatibility: Preserve existing `.preparing` intact when it has
                    // already crossed the Step 2 durable commit boundary (matching `Deleted/<sid>.deleted`),
                    // or when the same transactionId is re-prepared. If the prior `.preparing` never
                    // reached Step 2 (no matching local deletion marker), allow the newer transaction
                    // to supersede it cleanly.
                    if let existingTx = existing.transactionId, !existingTx.isEmpty {
                        if existingTx == explicitTx {
                            _ = registerActivePreparedLocked(
                                sessionId: sessionId,
                                scopeId: scopeId,
                                leaseKey: .attributed(existingTx),
                                leaseToken: leaseToken,
                                leaseHandle: leaseHandle
                            )
                            return true
                        }
                        switch TripFolderSyncEngine.readLocalDeletionMarkerOutcome(
                            sessionId: sessionId,
                            in: storageDirectory,
                            fileSystem: fileSystem
                        ) {
                        case .ioFailure(let markerErr):
                            throw markerErr
                        case .loaded(let marker):
                            if marker.matchesTransaction(scopeId: scopeId, transactionId: existingTx) {
                                return false
                            }
                        case .notFound:
                            break
                        }
                    }
                } catch let error as TripPersistenceError {
                    throw error
                } catch {
                    if !TripPersistenceError.isFileNotFoundError(error) {
                        throw TripPersistenceError.classify(error)
                    }
                }

                let dir = deletionsDir(scopeId: scopeId)
                try fileSystem.createDirectory(at: dir, fileProtection: true)
                let record = PendingDeletionRecord(
                    sessionId: sessionId,
                    phase: .preparing,
                    recordedAt: now,
                    transactionId: explicitTx
                )
                let data = try JSONEncoder().encode(record)
                try fileSystem.writeAtomic(data, to: targetURL, fileProtection: true)
                supersedeActivePreparedLocked(
                    sessionId: sessionId,
                    scopeId: scopeId,
                    replacingWith: leaseKey,
                    newLeaseToken: leaseToken,
                    newLeaseHandle: leaseHandle
                )
                return true
            } catch {
                throw TripPersistenceError.classify(error)
            }
        }
    }

    /// Phase 2: Atomically commits a deletion marker to `.committed` AFTER local formal deletion succeeds (R8-01 CAS).
    /// - Validates on-disk `PendingDeletionRecord` strictly under `lock` before overwriting (fail-closed on I/O or JSON corruption).
    /// - Rejects stale commits (`returns false`) when superseded by another `transactionId`, when an already `.committed`
    ///   record belongs to a different `transactionId`, when `transactionId != nil` has no on-disk record (anti-resurrection),
    ///   when `transactionId == nil` conflicts with an active attributed transaction, or when an unleased anonymous call
    ///   attempts to hijack a named holder's `.preparing` transaction.
    /// - Duplicate commit against an already `.committed(expectedTx)` returns `true` idempotently WITHOUT deleting
    ///   post-commit `SyncPendingSaves` or eroding other holders' leases.
    @discardableResult
    public func commitPendingDeletion(
        sessionId: String,
        scopeId: String,
        transactionId: String? = nil,
        now: TimeInterval = Date().timeIntervalSince1970
    ) throws -> Bool {
        let outcome = try commitPendingDeletionInternal(
            sessionId: sessionId,
            scopeId: scopeId,
            transactionId: transactionId,
            leaseToken: nil,
            leaseHandle: nil,
            requireOwnedLease: false,
            now: now
        )
        return outcome != .rejected
    }

    internal func commitPendingDeletionInternal(
        sessionId: String,
        scopeId: String,
        transactionId: String?,
        leaseToken: String?,
        leaseHandle: TripDeleteTransactionContext.LeaseLifecycleHandle? = nil,
        requireOwnedLease: Bool,
        now: TimeInterval = Date().timeIntervalSince1970
    ) throws -> CommitPendingDeletionOutcome {
        let trimmedTx = transactionId?.trimmingCharacters(in: .whitespacesAndNewlines)
        let expectedTx: String? = (trimmedTx?.isEmpty == false) ? trimmedTx : nil
        return try lock.withLock {
            // P1-02: Only consume/finalize leases on a non-throwing return. When throwing an I/O or
            // corruption error, DO NOT finalize so retrying `commitPendingDeletion` never erodes another holder.
            do {
                let targetURL = deletionFileURL(sessionId: sessionId, scopeId: scopeId)
                var existingRecord: PendingDeletionRecord? = nil
                do {
                    let existingData = try fileSystem.readData(from: targetURL)
                    switch Self.parsePendingDeletionRecordData(
                        existingData,
                        expectedSessionId: sessionId,
                        requireExactSessionIdMatch: true,
                        fileName: targetURL.lastPathComponent
                    ) {
                    case .success(let rec):
                        existingRecord = rec
                    case .failure(let err):
                        throw err
                    }
                } catch let error as TripPersistenceError {
                    throw error
                } catch {
                    if !TripPersistenceError.isFileNotFoundError(error) {
                        throw TripPersistenceError.classify(error)
                    }
                }

                if let expectedTx {
                    let expectedLeaseKey: ActiveTransactionLeaseKey = .attributed(expectedTx)
                    if let existing = existingRecord {
                        if existing.phase == .committed {
                            if existing.transactionId == expectedTx {
                                // Phase 1.2/1.3: Idempotent already-committed success.
                                // Consume ONLY own lease (no-op if already retired); NEVER delete post-commit SyncPendingSaves.
                                _ = consumeActivePreparedLocked(
                                    sessionId: sessionId,
                                    scopeId: scopeId,
                                    transactionId: expectedTx,
                                    leaseToken: leaseToken,
                                    leaseHandle: leaseHandle
                                )
                                return .alreadyCommitted
                            }
                            _ = consumeActivePreparedLocked(
                                sessionId: sessionId,
                                scopeId: scopeId,
                                transactionId: expectedTx,
                                leaseToken: leaseToken,
                                leaseHandle: leaseHandle
                            )
                            return .rejected
                        }
                        if existing.transactionId != expectedTx {
                            _ = consumeActivePreparedLocked(
                                sessionId: sessionId,
                                scopeId: scopeId,
                                transactionId: expectedTx,
                                leaseToken: leaseToken,
                                leaseHandle: leaseHandle
                            )
                            return .rejected
                        }
                        if requireOwnedLease {
                            guard let token = leaseToken,
                                  leaseHandle?.isTerminated(for: token) != true,
                                  isLeaseTokenOwnedLocked(sessionId: sessionId, scopeId: scopeId, transactionId: expectedTx, leaseToken: token) else {
                                return .rejected
                            }
                        } else if leaseToken == nil {
                            // Anonymous direct API MUST NOT hijack a `.preparing` transaction protected by named holders
                            // when the anonymous caller holds no active anonymous lease (`anonymousCount == 0`).
                            if hasNamedLeaseHoldersLocked(sessionId: sessionId, scopeId: scopeId, transactionId: expectedTx)
                                && !hasAnonymousLeaseHoldersLocked(sessionId: sessionId, scopeId: scopeId, transactionId: expectedTx) {
                                return .rejected
                            }
                        }
                    } else {
                        // Phase 1.3 P1-01: `existingRecord == nil` with explicit non-nil `transactionId`:
                        // NEVER recreate `.committed` (neither named nor anonymous).
                        // Only an exact committed receipt match for a named co-holder returns `.alreadyCommitted`.
                        if requireOwnedLease,
                           let token = leaseToken,
                           let receipt = committedLeaseReceipts[token],
                           receipt.activeTxKey == activeTxKey(sessionId: sessionId, scopeId: scopeId),
                           receipt.leaseKey == expectedLeaseKey {
                            _ = consumeActivePreparedLocked(
                                sessionId: sessionId,
                                scopeId: scopeId,
                                transactionId: expectedTx,
                                leaseToken: token,
                                leaseHandle: leaseHandle
                            )
                            return .alreadyCommitted
                        }
                        _ = consumeActivePreparedLocked(
                            sessionId: sessionId,
                            scopeId: scopeId,
                            transactionId: expectedTx,
                            leaseToken: leaseToken,
                            leaseHandle: leaseHandle
                        )
                        return .rejected
                    }
                } else {
                    if hasActiveAttributedTransactionLocked(sessionId: sessionId, scopeId: scopeId) {
                        _ = consumeActivePreparedLocked(
                            sessionId: sessionId,
                            scopeId: scopeId,
                            transactionId: nil,
                            leaseToken: leaseToken,
                            leaseHandle: leaseHandle
                        )
                        return .rejected
                    }
                    if let existing = existingRecord, existing.phase == .committed {
                        _ = consumeActivePreparedLocked(
                            sessionId: sessionId,
                            scopeId: scopeId,
                            transactionId: nil,
                            leaseToken: leaseToken,
                            leaseHandle: leaseHandle
                        )
                        return .alreadyCommitted
                    }
                    if requireOwnedLease {
                        guard let token = leaseToken,
                              leaseHandle?.isTerminated(for: token) != true,
                              isLeaseTokenOwnedLocked(sessionId: sessionId, scopeId: scopeId, transactionId: nil, leaseToken: token) else {
                            return .rejected
                        }
                    } else if leaseToken == nil
                        && hasNamedLeaseHoldersLocked(sessionId: sessionId, scopeId: scopeId, transactionId: nil)
                        && !hasAnonymousLeaseHoldersLocked(sessionId: sessionId, scopeId: scopeId, transactionId: nil) {
                        return .rejected
                    }
                }

                let dir = deletionsDir(scopeId: scopeId)
                try fileSystem.createDirectory(at: dir, fileProtection: true)
                let record = PendingDeletionRecord(
                    sessionId: sessionId,
                    phase: .committed,
                    recordedAt: now,
                    transactionId: expectedTx
                )
                let data = try JSONEncoder().encode(record)
                try fileSystem.writeAtomic(data, to: targetURL, fileProtection: true)
                // Clean up legacy `.deleted` extension file if present
                let legacyURL = legacyDeletionFileURL(sessionId: sessionId, scopeId: scopeId)
                if fileSystem.fileExists(at: legacyURL) {
                    try? fileSystem.removeItem(at: legacyURL)
                }
                // Supersede any queued save for the same sessionId in this scope (first transition ONLY).
                let pendingSave = saveFileURL(sessionId: sessionId, scopeId: scopeId)
                if fileSystem.fileExists(at: pendingSave) {
                    try? fileSystem.removeItem(at: pendingSave)
                }
                finalizeCommittedTransactionLocked(
                    sessionId: sessionId,
                    scopeId: scopeId,
                    committedTx: expectedTx,
                    callerLeaseToken: leaseToken,
                    callerLeaseHandle: leaseHandle
                )
                return .committedNow
            } catch {
                throw TripPersistenceError.classify(error)
            }
        }
    }

    /// Rolls back a `.preparing` deletion marker when local formal deletion failed or was aborted.
    /// - Never removes an already `.committed` deletion marker.
    /// - When `transactionId` is provided, ONLY removes the on-disk `.preparing` marker if its stored
    ///   `transactionId` matches (preventing a stale transaction's rollback from wiping a newer
    ///   transaction for the same `sessionId`, R3-01 #6).
    /// - Never removes the shared `.preparing` file while any other active holder (named or anonymous) remains.
    /// - Fail-closed on I/O errors or corrupted JSON (never deletes unreadable/corrupted records).
    /// - When `requireInactiveLease == true` (used by `reconcilePreparedDeletions`), aborts if any
    ///   active lease exists without releasing any lease (eliminating lock-free TOCTOU windows, R8-01).
    @discardableResult
    public func rollbackPreparedDeletion(
        sessionId: String,
        scopeId: String,
        transactionId: String? = nil,
        requireInactiveLease: Bool = false,
        expectedLeaseGeneration: UInt64? = nil,
        localMarkerDirectory: URL? = nil,
        localMarkerFileSystem: TripFileSystem? = nil
    ) throws -> Bool {
        try rollbackPreparedDeletionInternal(
            sessionId: sessionId,
            scopeId: scopeId,
            transactionId: transactionId,
            leaseToken: nil,
            requireOwnedLease: false,
            requireInactiveLease: requireInactiveLease,
            expectedLeaseGeneration: expectedLeaseGeneration,
            localMarkerDirectory: localMarkerDirectory,
            localMarkerFileSystem: localMarkerFileSystem
        )
    }

    private func rollbackPreparedDeletionInternal(
        sessionId: String,
        scopeId: String,
        transactionId: String?,
        leaseToken: String?,
        leaseHandle: TripDeleteTransactionContext.LeaseLifecycleHandle? = nil,
        requireOwnedLease: Bool,
        requireInactiveLease: Bool,
        expectedLeaseGeneration: UInt64?,
        localMarkerDirectory: URL?,
        localMarkerFileSystem: TripFileSystem?
    ) throws -> Bool {
        let trimmedTx = transactionId?.trimmingCharacters(in: .whitespacesAndNewlines)
        let expectedTx: String? = (trimmedTx?.isEmpty == false) ? trimmedTx : nil
        return try lock.withLock {
            if requireOwnedLease {
                guard let token = leaseToken,
                      leaseHandle?.isTerminated(for: token) != true,
                      isLeaseTokenOwnedLocked(sessionId: sessionId, scopeId: scopeId, transactionId: expectedTx, leaseToken: token) else {
                    return false
                }
            }
            defer {
                if !requireInactiveLease {
                    _ = consumeActivePreparedLocked(
                        sessionId: sessionId,
                        scopeId: scopeId,
                        transactionId: expectedTx,
                        leaseToken: leaseToken,
                        leaseHandle: leaseHandle
                    )
                }
            }
            if requireInactiveLease && isPreparedTransactionActiveLocked(sessionId: sessionId, scopeId: scopeId, transactionId: nil) {
                return false
            }
            if !requireInactiveLease
                && hasOtherActiveHoldersLocked(
                    sessionId: sessionId,
                    scopeId: scopeId,
                    transactionId: expectedTx,
                    excludingLeaseToken: leaseToken
                ) {
                // Another active holder still protects this transaction; consume only our own lease in `defer` and keep disk file intact.
                return false
            }
            if let expectedLeaseGeneration,
               currentLeaseGenerationLocked(sessionId: sessionId, scopeId: scopeId) != expectedLeaseGeneration {
                return false
            }
            let url = deletionFileURL(sessionId: sessionId, scopeId: scopeId)
            let data: Data
            do {
                data = try fileSystem.readData(from: url)
            } catch {
                if TripPersistenceError.isFileNotFoundError(error) {
                    return false
                }
                throw TripPersistenceError.classify(error)
            }
            let record: PendingDeletionRecord
            switch Self.parsePendingDeletionRecordData(
                data,
                expectedSessionId: sessionId,
                requireExactSessionIdMatch: true,
                fileName: url.lastPathComponent
            ) {
            case .success(let rec):
                record = rec
            case .failure(let err):
                throw err
            }
            if record.phase == .committed {
                return false
            }
            if let expectedTx, record.transactionId != expectedTx {
                return false
            }
            // P1-01: Under `lock`, re-verify real on-disk local deletion marker so a same-txId
            // ABA commit of Step 2 (`Deleted/<sid>.deleted`) during reconcile's lock-free window
            // can NEVER be rolled back. Zero deadlock: pure file read + JSON decode, no external locks.
            if let markerDir = localMarkerDirectory {
                switch TripFolderSyncEngine.readLocalDeletionMarkerOutcome(
                    sessionId: sessionId,
                    in: markerDir,
                    fileSystem: localMarkerFileSystem ?? fileSystem
                ) {
                case .ioFailure(let err):
                    throw err
                case .loaded(let marker) where marker.matchesTransaction(scopeId: scopeId, transactionId: record.transactionId):
                    return false
                case .notFound, .loaded:
                    break
                }
            }
            do {
                try fileSystem.removeItem(at: url)
                bumpLeaseGenerationLocked(sessionId: sessionId, scopeId: scopeId)
                return true
            } catch {
                if TripPersistenceError.isFileNotFoundError(error) {
                    return false
                }
                throw TripPersistenceError.classify(error)
            }
        }
    }

    /// Directly records a `.committed` pending deletion for `sessionId` in `scopeId`.
    @discardableResult
    public func recordPendingDeletion(
        sessionId: String,
        scopeId: String,
        now: TimeInterval = Date().timeIntervalSince1970
    ) throws -> Bool {
        try commitPendingDeletion(sessionId: sessionId, scopeId: scopeId, transactionId: nil, now: now)
    }

    /// Releases the in-process active transaction token for a `.preparing` deletion WITHOUT removing
    /// the on-disk `.preparing` marker (R4-02). Direct API calls only decrement `anonymousCount` and
    /// NEVER consume named holder tokens.
    public func releaseActivePreparedTransaction(
        sessionId: String,
        scopeId: String,
        transactionId: String? = nil
    ) {
        releaseActivePreparedTransactionInternal(
            sessionId: sessionId,
            scopeId: scopeId,
            transactionId: transactionId,
            leaseToken: nil
        )
    }

    internal func releaseActivePreparedTransactionInternal(
        sessionId: String,
        scopeId: String,
        transactionId: String?,
        leaseToken: String?,
        leaseHandle: TripDeleteTransactionContext.LeaseLifecycleHandle? = nil
    ) {
        lock.withLock {
            _ = consumeActivePreparedLocked(
                sessionId: sessionId,
                scopeId: scopeId,
                transactionId: transactionId,
                leaseToken: leaseToken,
                leaseHandle: leaseHandle
            )
        }
    }

    /// Advances an existing `.preparing` deletion record in `scopeId` to `.committed` ONLY when its
    /// stored `transactionId` matches `transactionId` (R5-01).
    /// Used by startup recovery BEFORE removing a valid attributed `Deleted/<sid>.deleted` marker so
    /// Order B (`startupRecovery -> syncNow`) never loses transaction evidence, while never creating a
    /// new outbox entry when no matching `.preparing` record exists (preserving R3-02 isolation).
    @discardableResult
    public func promotePreparedDeletionIfMatching(
        sessionId: String,
        scopeId: String,
        transactionId: String,
        now: TimeInterval = Date().timeIntervalSince1970,
        requireInactiveLease: Bool = false,
        expectedLeaseGeneration: UInt64? = nil,
        localMarkerDirectory: URL? = nil,
        localMarkerFileSystem: TripFileSystem? = nil
    ) throws -> Bool {
        guard !scopeId.isEmpty, !transactionId.isEmpty else { return false }
        return try lock.withLock {
            if requireInactiveLease && isPreparedTransactionActiveLocked(sessionId: sessionId, scopeId: scopeId, transactionId: nil) {
                return false
            }
            if let expectedLeaseGeneration,
               currentLeaseGenerationLocked(sessionId: sessionId, scopeId: scopeId) != expectedLeaseGeneration {
                return false
            }
            let url = deletionFileURL(sessionId: sessionId, scopeId: scopeId)
            let data: Data
            do {
                data = try fileSystem.readData(from: url)
            } catch {
                if TripPersistenceError.isFileNotFoundError(error) {
                    return false
                }
                throw TripPersistenceError.classify(error)
            }
            let existing: PendingDeletionRecord
            switch Self.parsePendingDeletionRecordData(
                data,
                expectedSessionId: sessionId,
                requireExactSessionIdMatch: true,
                fileName: url.lastPathComponent
            ) {
            case .success(let rec):
                existing = rec
            case .failure(let err):
                throw err
            }
            guard existing.phase == .preparing,
                  existing.sessionId == sessionId,
                  existing.transactionId == transactionId else {
                return false
            }
            // P1-01: Under `lock`, re-verify real on-disk local deletion marker so a stale pre-lock
            // marker snapshot can NEVER promote `.preparing` after `Deleted/<sid>.deleted` was removed
            // or replaced. Zero deadlock: pure file read + JSON decode, no external locks.
            if let markerDir = localMarkerDirectory {
                switch TripFolderSyncEngine.readLocalDeletionMarkerOutcome(
                    sessionId: sessionId,
                    in: markerDir,
                    fileSystem: localMarkerFileSystem ?? fileSystem
                ) {
                case .ioFailure(let err):
                    throw err
                case .loaded(let marker) where marker.matchesTransaction(scopeId: scopeId, transactionId: transactionId):
                    break
                case .notFound, .loaded:
                    return false
                }
            }
            do {
                let dir = deletionsDir(scopeId: scopeId)
                try fileSystem.createDirectory(at: dir, fileProtection: true)
                let committed = PendingDeletionRecord(
                    sessionId: sessionId,
                    phase: .committed,
                    recordedAt: now,
                    transactionId: transactionId
                )
                let encoded = try JSONEncoder().encode(committed)
                try fileSystem.writeAtomic(encoded, to: url, fileProtection: true)
                let legacyURL = legacyDeletionFileURL(sessionId: sessionId, scopeId: scopeId)
                if fileSystem.fileExists(at: legacyURL) {
                    try? fileSystem.removeItem(at: legacyURL)
                }
                let pendingSave = saveFileURL(sessionId: sessionId, scopeId: scopeId)
                if fileSystem.fileExists(at: pendingSave) {
                    try? fileSystem.removeItem(at: pendingSave)
                }
                finalizeCommittedTransactionLocked(
                    sessionId: sessionId,
                    scopeId: scopeId,
                    committedTx: transactionId,
                    callerLeaseToken: nil,
                    callerLeaseHandle: nil
                )
                return true
            } catch {
                throw TripPersistenceError.classify(error)
            }
        }
    }

    /// Reconciles any crash-interrupted `.preparing` markers in `scopeId` (R5-01 / R5-02 / R8-01):
    /// - Skips any `.preparing` marker whose transaction is currently actively in-flight in this process (R3-01 #7).
    /// - Checks local `Deleted/<sid>.deleted` via strict unified validation:
    ///   - `.ioFailure` (`EIO`/`EACCES`/corrupted/non-UTF-8/missing fields/wrong `sessionId`/unknown `stage`) ->
    ///     throws fail-closed (preserves `.preparing`, corrupted marker, and cloud record).
    ///   - `.loaded(marker)` where `marker.matchesTransaction(scopeId, record.transactionId)` (requires exact
    ///     `scopeId`, `transactionId`, AND `stage == "local_delete_intent"`) -> atomically promotes via
    ///     `promotePreparedDeletionIfMatching(..., requireInactiveLease: true)` so any concurrent supersede or
    ///     lease re-acquisition during the lock-free marker read is safely skipped without overwriting.
    ///   - `.notFound` OR non-matching `.loaded(marker)` (legacy unattributed, other `scopeId`, or other `txId`) ->
    ///     NEVER upgrades `.preparing` to `.committed`, even when the local formal file is `.notFound`!
    ///     Inspects local formal trip: `.valid` or `.notFound` rolls back `.preparing` via
    ///     `rollbackPreparedDeletion(..., requireInactiveLease: true)`; `.corrupted`/`.ioFailure` throws fail-closed.
    @discardableResult
    public func reconcilePreparedDeletions(
        scopeId: String,
        localStore: TripRecorderStore,
        now: TimeInterval = Date().timeIntervalSince1970
    ) throws -> (rolledBack: [String], upgradedToCommitted: [String]) {
        let records: [PendingDeletionRecord]
        switch pendingDeletionRecordsOutcome(scopeId: scopeId) {
        case .loaded(let list):
            records = list
        case .ioFailure(let err):
            throw err
        }

        var rolledBack: [String] = []
        var upgraded: [String] = []
        for record in records where record.phase == .preparing {
            let (isLive, observedGeneration) = lock.withLock {
                (
                    isPreparedTransactionActiveLocked(
                        sessionId: record.sessionId,
                        scopeId: scopeId,
                        transactionId: record.transactionId
                    ),
                    currentLeaseGenerationLocked(sessionId: record.sessionId, scopeId: scopeId)
                )
            }
            if isLive {
                continue
            }

            // R5-01 / R5-02 / R8-01 / P1-01: Strict content-validated local deletion intent check.
            // Cloud deletion is authorized ONLY by matching `(scopeId, sessionId, transactionId, stage == "local_delete_intent")`,
            // and promotion atomically re-verifies under `lock` that no active lease exists, generation matches,
            // and real on-disk marker + `.pending` still match `txId`.
            switch TripFolderSyncEngine.readLocalDeletionMarkerOutcome(
                sessionId: record.sessionId,
                in: localStore.directoryURL,
                fileSystem: localStore.underlyingFileSystem
            ) {
            case .ioFailure(let err):
                throw err
            case .loaded(let marker) where marker.matchesTransaction(scopeId: scopeId, transactionId: record.transactionId):
                if let txId = record.transactionId, !txId.isEmpty {
                    if try promotePreparedDeletionIfMatching(
                        sessionId: record.sessionId,
                        scopeId: scopeId,
                        transactionId: txId,
                        now: now,
                        requireInactiveLease: true,
                        expectedLeaseGeneration: observedGeneration,
                        localMarkerDirectory: localStore.directoryURL,
                        localMarkerFileSystem: localStore.underlyingFileSystem
                    ) {
                        upgraded.append(record.sessionId)
                    }
                }
                continue
            case .notFound, .loaded:
                break
            }

            // R5-01 P0 / R8-01 / P1-01: NEVER upgrade `.preparing` to `.committed` solely because the local formal file is absent.
            // Rollback atomically re-verifies generation + real on-disk local deletion marker under `lock`.
            switch localStore.findValidFormalTrip(sessionId: record.sessionId) {
            case .valid, .notFound:
                if try rollbackPreparedDeletion(
                    sessionId: record.sessionId,
                    scopeId: scopeId,
                    transactionId: record.transactionId,
                    requireInactiveLease: true,
                    expectedLeaseGeneration: observedGeneration,
                    localMarkerDirectory: localStore.directoryURL,
                    localMarkerFileSystem: localStore.underlyingFileSystem
                ) {
                    rolledBack.append(record.sessionId)
                }
            case .corrupted(let reason):
                throw TripPersistenceError.corruptedFile(
                    fileName: "trip_\(record.sessionId).json",
                    reason: "校准待删除事务时发现本地正式行程文件损坏，已中止以避免误判：\(reason)"
                )
            case .ioFailure(let err):
                throw err
            }
        }
        return (rolledBack, upgraded)
    }

    /// Shared production factory for `TripDraftCoordinator.CloudDeletionTransactionHooks` (R3-01 / R4-01 / R4-02 / R8-01 / Phase 1.2 P1-02 / P1-03).
    /// Single-lock authoritative lease ownership: each `(hooksInstanceId, context.leaseToken)` pair forms a
    /// unique, non-forgeable, one-way (`unprepared -> active -> retired`) owner token inside `TripSyncOutboxStore.lock`.
    public func makeCloudDeletionTransactionHooks(
        bindingState: TripCloudBindingState,
        onCommitted: (@Sendable (_ context: TripDeleteTransactionContext, _ stillOnSameBinding: Bool) -> Void)? = nil
    ) -> TripDraftCoordinator.CloudDeletionTransactionHooks {
        let hooksInstanceId = UUID().uuidString
        @Sendable func ownerToken(for context: TripDeleteTransactionContext) -> String {
            "\(hooksInstanceId)::\(context.leaseToken)"
        }
        return TripDraftCoordinator.CloudDeletionTransactionHooks(
            begin: { sessionId in
                let snap = bindingState.snapshot()
                return TripDeleteTransactionContext(
                    sessionId: sessionId,
                    scopeId: snap.scopeId,
                    bindingStatus: snap.status,
                    bindingEpoch: snap.epoch,
                    transactionId: UUID().uuidString
                )
            },
            prepare: { context in
                if context.bindingStatus.isPendingResolution {
                    throw TripPersistenceError.ioFailed(
                        underlyingMessage: "同步文件夹尚未完成首次解析，请先完成同步初始化后再删除行程（原始数据已保留）"
                    )
                }
                guard let scopeId = context.scopeId, !scopeId.isEmpty else { return }
                _ = try self.preparePendingDeletionAcquiringLease(
                    sessionId: context.sessionId,
                    scopeId: scopeId,
                    transactionId: context.transactionId,
                    leaseToken: ownerToken(for: context),
                    leaseHandle: context.leaseLifecycle
                )
            },
            commit: { context in
                guard let scopeId = context.scopeId, !scopeId.isEmpty else { return }
                let outcome = try self.commitPendingDeletionInternal(
                    sessionId: context.sessionId,
                    scopeId: scopeId,
                    transactionId: context.transactionId,
                    leaseToken: ownerToken(for: context),
                    leaseHandle: context.leaseLifecycle,
                    requireOwnedLease: true
                )
                switch outcome {
                case .committedNow:
                    let current = bindingState.snapshot()
                    let stillSame = (current.epoch == context.bindingEpoch && current.scopeId == scopeId)
                    onCommitted?(context, stillSame)
                case .alreadyCommitted:
                    // Idempotent duplicate commit: NEVER re-invoke onCommitted or delete post-commit SyncPendingSaves.
                    return
                case .rejected:
                    throw TripPersistenceError.ioFailed(
                        underlyingMessage: "待删除事务已被新事务取代或当前上下文未持有有效租约，已拒绝过期提交"
                    )
                }
            },
            rollback: { context in
                guard let scopeId = context.scopeId, !scopeId.isEmpty else { return }
                do {
                    _ = try self.rollbackPreparedDeletionInternal(
                        sessionId: context.sessionId,
                        scopeId: scopeId,
                        transactionId: context.transactionId,
                        leaseToken: ownerToken(for: context),
                        leaseHandle: context.leaseLifecycle,
                        requireOwnedLease: true,
                        requireInactiveLease: false,
                        expectedLeaseGeneration: nil,
                        localMarkerDirectory: nil,
                        localMarkerFileSystem: nil
                    )
                } catch {
                    // Best-effort rollback cleanup; `rollbackPreparedDeletionInternal` already consumed
                    // the owned lease token in its `defer` if it was held.
                }
            },
            releaseActive: { context in
                guard let scopeId = context.scopeId, !scopeId.isEmpty else { return }
                self.releaseActivePreparedTransactionInternal(
                    sessionId: context.sessionId,
                    scopeId: scopeId,
                    transactionId: context.transactionId,
                    leaseToken: ownerToken(for: context),
                    leaseHandle: context.leaseLifecycle
                )
            }
        )
    }

    public func clearPendingDeletion(sessionId: String, scopeId: String) throws {
        try lock.withLock {
            for url in [
                deletionFileURL(sessionId: sessionId, scopeId: scopeId),
                legacyDeletionFileURL(sessionId: sessionId, scopeId: scopeId)
            ] {
                guard fileSystem.fileExists(at: url) else { continue }
                do {
                    try fileSystem.removeItem(at: url)
                } catch {
                    if !TripPersistenceError.isFileNotFoundError(error) {
                        throw TripPersistenceError.classify(error)
                    }
                }
            }
            invalidateAllActivePreparedLocked(sessionId: sessionId, scopeId: scopeId)
        }
    }

    /// Conditionally clears the pending deletion file for `(scopeId, sessionId)` ONLY if the current
    /// on-disk record still matches `expectedRecord` (`phase`, `transactionId`, `recordedAt`).
    /// If a newer concurrent transaction (e.g. `.preparing(tx2)` or `.committed(tx2)`) has replaced the
    /// file while remote deletion was in flight, preserves the newer file, its active leases, and its
    /// lease generation untouched and returns `false` (Phase 1.3 P1-01).
    @discardableResult
    public func clearPendingDeletionIfMatching(
        sessionId: String,
        scopeId: String,
        expectedRecord: PendingDeletionRecord
    ) throws -> Bool {
        try lock.withLock {
            func matches(_ current: PendingDeletionRecord) -> Bool {
                current.phase == expectedRecord.phase
                    && current.transactionId == expectedRecord.transactionId
                    && current.recordedAt == expectedRecord.recordedAt
            }

            var removedAny = false
            let targetURL = deletionFileURL(sessionId: sessionId, scopeId: scopeId)
            if fileSystem.fileExists(at: targetURL) {
                let data: Data
                do {
                    data = try fileSystem.readData(from: targetURL)
                } catch {
                    if TripPersistenceError.isFileNotFoundError(error) {
                        return false
                    }
                    throw TripPersistenceError.classify(error)
                }
                let current: PendingDeletionRecord
                switch Self.parsePendingDeletionRecordData(
                    data,
                    expectedSessionId: sessionId,
                    requireExactSessionIdMatch: true,
                    fileName: targetURL.lastPathComponent
                ) {
                case .success(let rec):
                    current = rec
                case .failure(let err):
                    throw err
                }
                guard matches(current) else {
                    return false
                }
                do {
                    try fileSystem.removeItem(at: targetURL)
                    removedAny = true
                } catch {
                    if !TripPersistenceError.isFileNotFoundError(error) {
                        throw TripPersistenceError.classify(error)
                    }
                }
            }

            let legacyURL = legacyDeletionFileURL(sessionId: sessionId, scopeId: scopeId)
            if fileSystem.fileExists(at: legacyURL) {
                let data: Data
                do {
                    data = try fileSystem.readData(from: legacyURL)
                } catch {
                    if TripPersistenceError.isFileNotFoundError(error) {
                        if removedAny {
                            invalidateAllActivePreparedLocked(sessionId: sessionId, scopeId: scopeId)
                        }
                        return removedAny
                    }
                    throw TripPersistenceError.classify(error)
                }
                let currentLegacy: PendingDeletionRecord
                switch Self.parsePendingDeletionRecordData(
                    data,
                    expectedSessionId: sessionId,
                    requireExactSessionIdMatch: true,
                    fileName: legacyURL.lastPathComponent
                ) {
                case .success(let rec):
                    currentLegacy = rec
                case .failure(let err):
                    throw err
                }
                if matches(currentLegacy) {
                    do {
                        try fileSystem.removeItem(at: legacyURL)
                        removedAny = true
                    } catch {
                        if !TripPersistenceError.isFileNotFoundError(error) {
                            throw TripPersistenceError.classify(error)
                        }
                    }
                }
            }

            guard removedAny else { return false }
            invalidateAllActivePreparedLocked(sessionId: sessionId, scopeId: scopeId)
            return true
        }
    }

    /// Fail-closed read of all pending deletion records (both `.preparing` and `.committed`) in `scopeId`.
    /// Strictly validates modern/legacy payload structure and filename stem vs payload `sessionId` (Phase 1.2 P0-01).
    public func pendingDeletionRecordsOutcome(scopeId: String) -> TripOutboxReadOutcome<[PendingDeletionRecord]> {
        lock.withLock {
            let dir = deletionsDir(scopeId: scopeId)
            let urls: [URL]
            do {
                urls = try fileSystem.contentsOfDirectory(at: dir)
            } catch {
                if TripPersistenceError.isFileNotFoundError(error) {
                    return .loaded([])
                }
                return .ioFailure(TripPersistenceError.classify(error))
            }

            var bySessionId: [String: PendingDeletionRecord] = [:]
            for url in urls {
                let ext = url.pathExtension.lowercased()
                guard ext == Self.pendingDeletionExtension || ext == Self.legacyPendingDeletionExtension else {
                    continue
                }
                let fileStem = url.deletingPathExtension().lastPathComponent
                let data: Data
                do {
                    data = try fileSystem.readData(from: url)
                } catch {
                    if TripPersistenceError.isFileNotFoundError(error) {
                        continue
                    }
                    return .ioFailure(TripPersistenceError.classify(error))
                }

                let record: PendingDeletionRecord
                switch Self.parsePendingDeletionRecordData(
                    data,
                    expectedSessionId: fileStem,
                    requireExactSessionIdMatch: false,
                    fileName: url.lastPathComponent
                ) {
                case .success(let rec):
                    record = rec
                case .failure(let err):
                    return .ioFailure(err)
                }

                if let existing = bySessionId[record.sessionId] {
                    // Prefer `.committed` over `.preparing` if both legacy and new marker files coexist.
                    if existing.phase == .preparing && record.phase == .committed {
                        bySessionId[record.sessionId] = record
                    }
                } else {
                    bySessionId[record.sessionId] = record
                }
            }
            return .loaded(Array(bySessionId.values))
        }
    }

    /// Fail-closed read of `.committed` pending deletion session IDs in `scopeId`.
    /// `.preparing` records are intentionally excluded so uncommitted deletions NEVER propagate to cloud.
    public func pendingDeletionsOutcome(scopeId: String) -> TripOutboxReadOutcome<Set<String>> {
        switch pendingDeletionRecordsOutcome(scopeId: scopeId) {
        case .loaded(let records):
            return .loaded(Set(records.filter { $0.phase == .committed }.map(\.sessionId)))
        case .ioFailure(let err):
            return .ioFailure(err)
        }
    }

    /// Throwing fail-closed read of `.committed` pending deletions in `scopeId`.
    public func loadPendingDeletions(scopeId: String) throws -> Set<String> {
        switch pendingDeletionsOutcome(scopeId: scopeId) {
        case .loaded(let set): return set
        case .ioFailure(let err): throw err
        }
    }

    /// Convenience non-throwing wrapper for diagnostic inspection.
    /// Sync engines MUST use `pendingDeletionsOutcome(scopeId:)` or `loadPendingDeletions(scopeId:)` instead.
    public func pendingDeletions(scopeId: String) -> Set<String> {
        switch pendingDeletionsOutcome(scopeId: scopeId) {
        case .loaded(let set): return set
        case .ioFailure: return []
        }
    }

    // MARK: - Per-Scope Confirmed Remote Tombstones (R2-01)

    /// Atomically records a confirmed remote tombstone in `SyncConfirmedDeletions/<scopeId>/<safeId>.deleted`.
    public func recordConfirmedDeletion(
        sessionId: String,
        scopeId: String,
        now: TimeInterval = Date().timeIntervalSince1970
    ) throws {
        try lock.withLock {
            do {
                let dir = confirmedDeletionsDir(scopeId: scopeId)
                try fileSystem.createDirectory(at: dir, fileProtection: true)
                let payload = "{\"sessionId\":\"\(TripFolderSyncEngine.sanitizeSessionId(sessionId))\",\"deletedAt\":\(now)}\n"
                try fileSystem.writeAtomic(
                    Data(payload.utf8),
                    to: confirmedDeletionFileURL(sessionId: sessionId, scopeId: scopeId),
                    fileProtection: true
                )
            } catch {
                throw TripPersistenceError.classify(error)
            }
        }
    }

    /// Fail-closed read of confirmed remote tombstone session IDs for `scopeId`.
    /// Strictly validates JSON structure, timestamp presence, and filename stem vs payload `sessionId` (Phase 1.2 P0-01).
    public func confirmedDeletionsOutcome(scopeId: String) -> TripOutboxReadOutcome<Set<String>> {
        lock.withLock {
            let dir = confirmedDeletionsDir(scopeId: scopeId)
            let urls: [URL]
            do {
                urls = try fileSystem.contentsOfDirectory(at: dir)
            } catch {
                if TripPersistenceError.isFileNotFoundError(error) {
                    return .loaded([])
                }
                return .ioFailure(TripPersistenceError.classify(error))
            }

            var result: Set<String> = []
            for url in urls where url.pathExtension.lowercased() == Self.confirmedDeletionExtension {
                let fileStem = url.deletingPathExtension().lastPathComponent
                let data: Data
                do {
                    data = try fileSystem.readData(from: url)
                } catch {
                    if TripPersistenceError.isFileNotFoundError(error) {
                        continue
                    }
                    return .ioFailure(TripPersistenceError.classify(error))
                }
                switch Self.parseConfirmedDeletionRecordData(
                    data,
                    expectedFileStem: fileStem,
                    fileName: url.lastPathComponent
                ) {
                case .success(let sid):
                    result.insert(sid)
                case .failure(let err):
                    return .ioFailure(err)
                }
            }
            return .loaded(result)
        }
    }

    /// Throwing fail-closed read of confirmed remote tombstones for `scopeId`.
    public func loadConfirmedDeletions(scopeId: String) throws -> Set<String> {
        switch confirmedDeletionsOutcome(scopeId: scopeId) {
        case .loaded(let set): return set
        case .ioFailure(let err): throw err
        }
    }

    // MARK: - Pending Saves with Monotonic `opSeq` (R2-02)

    @discardableResult
    public func recordPendingSave(
        sessionId: String,
        scopeId: String,
        now: TimeInterval = Date().timeIntervalSince1970
    ) throws -> UInt64 {
        try lock.withLock {
            do {
                let dir = savesDir(scopeId: scopeId)
                try fileSystem.createDirectory(at: dir, fileProtection: true)
                let url = saveFileURL(sessionId: sessionId, scopeId: scopeId)
                var existingSeq: UInt64 = 0
                if let existingData = try? fileSystem.readData(from: url),
                   let existing = try? JSONDecoder().decode(PendingSaveRecord.self, from: existingData) {
                    existingSeq = existing.opSeq
                }
                _nextOpSeq = max(_nextOpSeq &+ 1, existingSeq &+ 1)
                let seq = _nextOpSeq
                let payload = PendingSaveRecord(sessionId: sessionId, opSeq: seq, recordedAt: now)
                let data = try JSONEncoder().encode(payload)
                try fileSystem.writeAtomic(data, to: url, fileProtection: true)
                return seq
            } catch {
                throw TripPersistenceError.classify(error)
            }
        }
    }

    /// Atomically clears the pending save for `sessionId` in `scopeId` ONLY if the on-disk `opSeq`
    /// still matches `expectedOpSeq`. Returns `false` if a newer concurrent edit bumped `opSeq`.
    @discardableResult
    public func clearPendingSaveIfMatching(
        sessionId: String,
        scopeId: String,
        expectedOpSeq: UInt64
    ) throws -> Bool {
        try lock.withLock {
            let url = saveFileURL(sessionId: sessionId, scopeId: scopeId)
            let data: Data
            do {
                data = try fileSystem.readData(from: url)
            } catch {
                if TripPersistenceError.isFileNotFoundError(error) {
                    return false
                }
                throw TripPersistenceError.classify(error)
            }
            if let current = try? JSONDecoder().decode(PendingSaveRecord.self, from: data) {
                guard current.opSeq == expectedOpSeq else {
                    return false
                }
            }
            do {
                try fileSystem.removeItem(at: url)
                return true
            } catch {
                if TripPersistenceError.isFileNotFoundError(error) {
                    return false
                }
                throw TripPersistenceError.classify(error)
            }
        }
    }

    public func clearPendingSave(sessionId: String, scopeId: String) throws {
        try lock.withLock {
            let url = saveFileURL(sessionId: sessionId, scopeId: scopeId)
            guard fileSystem.fileExists(at: url) else { return }
            do {
                try fileSystem.removeItem(at: url)
            } catch {
                if !TripPersistenceError.isFileNotFoundError(error) {
                    throw TripPersistenceError.classify(error)
                }
            }
        }
    }

    /// Fail-closed read of all pending save records (with `opSeq`) in `scopeId`.
    public func pendingSaveRecordsOutcome(scopeId: String) -> TripOutboxReadOutcome<[PendingSaveRecord]> {
        lock.withLock {
            let dir = savesDir(scopeId: scopeId)
            let urls: [URL]
            do {
                urls = try fileSystem.contentsOfDirectory(at: dir)
            } catch {
                if TripPersistenceError.isFileNotFoundError(error) {
                    return .loaded([])
                }
                return .ioFailure(TripPersistenceError.classify(error))
            }

            let decoder = JSONDecoder()
            var records: [PendingSaveRecord] = []
            for url in urls where url.pathExtension.lowercased() == Self.pendingSaveExtension {
                let data: Data
                do {
                    data = try fileSystem.readData(from: url)
                } catch {
                    if TripPersistenceError.isFileNotFoundError(error) {
                        continue
                    }
                    return .ioFailure(TripPersistenceError.classify(error))
                }
                if let decoded = try? decoder.decode(PendingSaveRecord.self, from: data),
                   !decoded.sessionId.isEmpty {
                    records.append(decoded)
                } else if let legacy = try? decoder.decode(LegacyMarkerPayload.self, from: data),
                          !legacy.sessionId.isEmpty {
                    records.append(PendingSaveRecord(sessionId: legacy.sessionId, opSeq: 0, recordedAt: legacy.recordedAt ?? 0))
                } else {
                    let fallback = url.deletingPathExtension().lastPathComponent
                    if !fallback.isEmpty {
                        records.append(PendingSaveRecord(sessionId: fallback, opSeq: 0, recordedAt: 0))
                    }
                }
            }
            return .loaded(records)
        }
    }

    /// Fail-closed read of pending save session IDs in `scopeId`.
    public func pendingSavesOutcome(scopeId: String) -> TripOutboxReadOutcome<Set<String>> {
        switch pendingSaveRecordsOutcome(scopeId: scopeId) {
        case .loaded(let records):
            return .loaded(Set(records.map(\.sessionId)))
        case .ioFailure(let err):
            return .ioFailure(err)
        }
    }

    /// Throwing fail-closed read of pending saves in `scopeId`.
    public func loadPendingSaves(scopeId: String) throws -> Set<String> {
        switch pendingSavesOutcome(scopeId: scopeId) {
        case .loaded(let set): return set
        case .ioFailure(let err): throw err
        }
    }

    /// Convenience non-throwing wrapper for diagnostic inspection.
    public func pendingSaves(scopeId: String) -> Set<String> {
        switch pendingSavesOutcome(scopeId: scopeId) {
        case .loaded(let set): return set
        case .ioFailure: return []
        }
    }

    public func clearScope(scopeId: String) throws {
        try lock.withLock {
            for dir in [
                deletionsDir(scopeId: scopeId),
                confirmedDeletionsDir(scopeId: scopeId),
                savesDir(scopeId: scopeId)
            ] {
                guard fileSystem.fileExists(at: dir) else { continue }
                do {
                    try fileSystem.removeItem(at: dir)
                } catch {
                    if !TripPersistenceError.isFileNotFoundError(error) {
                        throw TripPersistenceError.classify(error)
                    }
                }
            }
            invalidateScopeStateLocked(scopeId: scopeId)
        }
    }
}

// MARK: - Pure-Swift Streaming SHA-256 (FIPS 180-4, O(1) memory)

/// Zero-dependency streaming SHA-256 hasher used for `NDTRIP-CANON-V2` canonical trip hashing.
internal struct StreamingSHA256 {
    private static let k: [UInt32] = [
        0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
        0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
        0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
        0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
        0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
        0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
        0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
        0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2
    ]

    private var h0: UInt32 = 0x6a09e667
    private var h1: UInt32 = 0xbb67ae85
    private var h2: UInt32 = 0x3c6ef372
    private var h3: UInt32 = 0xa54ff53a
    private var h4: UInt32 = 0x510e527f
    private var h5: UInt32 = 0x9b05688c
    private var h6: UInt32 = 0x1f83d9ab
    private var h7: UInt32 = 0x5be0cd19

    private var buffer = [UInt8]()
    private var totalBytes: UInt64 = 0

    init() {
        buffer.reserveCapacity(64)
    }

    mutating func update(_ bytes: UnsafeBufferPointer<UInt8>) {
        guard let base = bytes.baseAddress, bytes.count > 0 else { return }
        totalBytes &+= UInt64(bytes.count)
        var offset = 0
        if !buffer.isEmpty {
            let need = min(64 - buffer.count, bytes.count)
            for i in 0..<need {
                buffer.append(base[i])
            }
            offset += need
            if buffer.count == 64 {
                buffer.withUnsafeBufferPointer { compressBlock($0.baseAddress!) }
                buffer.removeAll(keepingCapacity: true)
            }
        }
        while bytes.count - offset >= 64 {
            compressBlock(base.advanced(by: offset))
            offset += 64
        }
        while offset < bytes.count {
            buffer.append(base[offset])
            offset += 1
        }
    }

    mutating func update(byte: UInt8) {
        var b = byte
        withUnsafePointer(to: &b) { ptr in
            update(UnsafeBufferPointer(start: ptr, count: 1))
        }
    }

    mutating func update(_ array: [UInt8]) {
        array.withUnsafeBufferPointer { update($0) }
    }

    mutating func update(_ utf8: String.UTF8View) {
        let arr = Array(utf8)
        update(arr)
    }

    mutating func finalizeHex() -> String {
        let bitLen = totalBytes &* 8
        update(byte: 0x80)
        let padZeros = (56 - (buffer.count % 64) + 64) % 64
        if padZeros > 0 {
            update([UInt8](repeating: 0, count: padZeros))
        }
        var lenBytes = [UInt8](repeating: 0, count: 8)
        for i in 0..<8 {
            lenBytes[i] = UInt8((bitLen >> UInt64((7 - i) * 8)) & 0xFF)
        }
        update(lenBytes)

        let words = [h0, h1, h2, h3, h4, h5, h6, h7]
        let hexChars = Array("0123456789abcdef".utf8)
        var out = [UInt8]()
        out.reserveCapacity(64)
        for w in words {
            for shift in stride(from: 28, through: 0, by: -4) {
                let nibble = Int((w >> UInt32(shift)) & 0xF)
                out.append(hexChars[nibble])
            }
        }
        return String(decoding: out, as: UTF8.self)
    }

    @inline(__always)
    private static func rotr(_ x: UInt32, _ n: UInt32) -> UInt32 {
        (x >> n) | (x << (32 - n))
    }

    private mutating func compressBlock(_ ptr: UnsafePointer<UInt8>) {
        var w = [UInt32](repeating: 0, count: 64)
        for i in 0..<16 {
            let j = i * 4
            w[i] = (UInt32(ptr[j]) << 24)
                | (UInt32(ptr[j + 1]) << 16)
                | (UInt32(ptr[j + 2]) << 8)
                | UInt32(ptr[j + 3])
        }
        for i in 16..<64 {
            let s0 = Self.rotr(w[i - 15], 7) ^ Self.rotr(w[i - 15], 18) ^ (w[i - 15] >> 3)
            let s1 = Self.rotr(w[i - 2], 17) ^ Self.rotr(w[i - 2], 19) ^ (w[i - 2] >> 10)
            w[i] = w[i - 16] &+ s0 &+ w[i - 7] &+ s1
        }

        var a = h0, b = h1, c = h2, d = h3, e = h4, f = h5, g = h6, h = h7
        for i in 0..<64 {
            let s1 = Self.rotr(e, 6) ^ Self.rotr(e, 11) ^ Self.rotr(e, 25)
            let ch = (e & f) ^ ((~e) & g)
            let temp1 = h &+ s1 &+ ch &+ Self.k[i] &+ w[i]
            let s0 = Self.rotr(a, 2) ^ Self.rotr(a, 13) ^ Self.rotr(a, 22)
            let maj = (a & b) ^ (a & c) ^ (b & c)
            let temp2 = s0 &+ maj

            h = g
            g = f
            f = e
            e = d &+ temp1
            d = c
            c = b
            b = a
            a = temp1 &+ temp2
        }

        h0 &+= a; h1 &+= b; h2 &+= c; h3 &+= d
        h4 &+= e; h5 &+= f; h6 &+= g; h7 &+= h
    }
}

/// Plan B: Zero-entitlement, folder-based bidirectional trip sync engine.
/// Works with any user-selected iCloud Drive / local / SAF directory without CloudKit or paid Apple Developer entitlements.
///
/// Folder layout (100% cross-platform iOS / Android):
/// - `<folderURL>/trip_<sessionId>.json`
/// - `<folderURL>/Deleted/<sessionId>.deleted` (Tombstone-first anti-resurrection)
public enum TripFolderSyncEngine {
    public static let deletedDirectoryName = "Deleted"
    public static let tombstoneExtension = "deleted"
    public static let canonicalHashFormatVersionPrefix = "NDTRIP-CANON-V2\0"

    private static let posixLocale = Locale(identifier: "en_US_POSIX")

    public static func deletedDirectoryURL(in baseURL: URL) -> URL {
        baseURL.appendingPathComponent(deletedDirectoryName, isDirectory: true)
    }

    public static func sanitizeSessionId(_ sessionId: String) -> String {
        let trimmed = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "unknown" }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let mapped = trimmed.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }
        return String(mapped)
    }

    public static func remoteTripFileURL(for sessionId: String, in folderURL: URL) -> URL {
        let safeId = sanitizeSessionId(sessionId)
        return folderURL.appendingPathComponent("trip_\(safeId).json")
    }

    public static func tombstoneFileURL(for sessionId: String, in baseURL: URL) -> URL {
        let safeId = sanitizeSessionId(sessionId)
        return deletedDirectoryURL(in: baseURL).appendingPathComponent("\(safeId).\(tombstoneExtension)")
    }

    /// Unified strict validator for `Deleted/<sessionId>.deleted` marker bytes (R5-02).
    /// Historical format verification (git commit `f456215` onward): production code has ALWAYS written
    /// JSON `{"sessionId":"...","deletedAt":<number>}` (with optional v2 attribution `scopeId`,
    /// `transactionId`, `stage: "local_delete_intent"`). Empty files and arbitrary plain text were NEVER
    /// valid formats and MUST be rejected fail-closed.
    public static func parseDeletionMarkerData(
        _ data: Data,
        expectedSessionId: String?,
        fileName: String
    ) -> Result<LocalDeletionMarkerRecord, TripPersistenceError> {
        guard !data.isEmpty else {
            return .failure(
                .corruptedFile(
                    fileName: fileName,
                    reason: "删除标记文件为空（0 字节）"
                )
            )
        }

        guard let text = String(data: data, encoding: .utf8) else {
            return .failure(
                .corruptedFile(
                    fileName: fileName,
                    reason: "删除标记文件包含非法非 UTF-8 字节"
                )
            )
        }

        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .failure(
                .corruptedFile(
                    fileName: fileName,
                    reason: "删除标记文件仅包含空白字符"
                )
            )
        }

        let rawObject: Any
        do {
            rawObject = try JSONSerialization.jsonObject(with: data, options: [])
        } catch {
            return .failure(
                .corruptedFile(
                    fileName: fileName,
                    reason: "删除标记文件不是合法 JSON 对象"
                )
            )
        }

        guard let dict = rawObject as? [String: Any] else {
            return .failure(
                .corruptedFile(
                    fileName: fileName,
                    reason: "删除标记文件顶层必须为 JSON 对象"
                )
            )
        }

        guard let rawSid = dict["sessionId"] as? String else {
            return .failure(
                .corruptedFile(
                    fileName: fileName,
                    reason: "删除标记文件缺少合法字符串字段 sessionId"
                )
            )
        }
        let sessionId = rawSid.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sessionId.isEmpty else {
            return .failure(
                .corruptedFile(
                    fileName: fileName,
                    reason: "删除标记文件 sessionId 为空"
                )
            )
        }
        if let expected = expectedSessionId,
           sessionId != expected && sanitizeSessionId(sessionId) != sanitizeSessionId(expected) {
            return .failure(
                .corruptedFile(
                    fileName: fileName,
                    reason: "删除标记文件 sessionId（\(sessionId)）与文件名（\(expected)）不匹配"
                )
            )
        }

        guard let rawDeletedAt = dict["deletedAt"] as? NSNumber,
              CFGetTypeID(rawDeletedAt) != CFBooleanGetTypeID() else {
            return .failure(
                .corruptedFile(
                    fileName: fileName,
                    reason: "删除标记文件缺少合法数值字段 deletedAt"
                )
            )
        }
        let deletedAt = rawDeletedAt.doubleValue
        guard deletedAt.isFinite && deletedAt >= 0 else {
            return .failure(
                .corruptedFile(
                    fileName: fileName,
                    reason: "删除标记文件 deletedAt 数值非法"
                )
            )
        }

        func parseOptionalNonEmptyString(_ key: String) -> Result<String?, TripPersistenceError> {
            guard let raw = dict[key], !(raw is NSNull) else {
                return .success(nil)
            }
            guard let str = raw as? String else {
                return .failure(
                    .corruptedFile(
                        fileName: fileName,
                        reason: "删除标记文件字段 \(key) 类型非法"
                    )
                )
            }
            let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                return .failure(
                    .corruptedFile(
                        fileName: fileName,
                        reason: "删除标记文件字段 \(key) 为空字符串"
                    )
                )
            }
            return .success(trimmed)
        }

        let scopeId: String?
        switch parseOptionalNonEmptyString("scopeId") {
        case .success(let val): scopeId = val
        case .failure(let err): return .failure(err)
        }

        let transactionId: String?
        switch parseOptionalNonEmptyString("transactionId") {
        case .success(let val): transactionId = val
        case .failure(let err): return .failure(err)
        }

        let stage: String?
        switch parseOptionalNonEmptyString("stage") {
        case .success(let val): stage = val
        case .failure(let err): return .failure(err)
        }

        if let stage, stage != LocalDeletionMarkerRecord.validLocalDeleteIntentStage {
            return .failure(
                .corruptedFile(
                    fileName: fileName,
                    reason: "删除标记文件包含未知 stage：\(stage)"
                )
            )
        }

        // Strict transaction identity consistency:
        // - If `scopeId` is present, both `transactionId` and `stage == "local_delete_intent"` MUST be present.
        // - If `transactionId` is present, `stage == "local_delete_intent"` MUST be present.
        if scopeId != nil {
            guard transactionId != nil, stage == LocalDeletionMarkerRecord.validLocalDeleteIntentStage else {
                return .failure(
                    .corruptedFile(
                        fileName: fileName,
                        reason: "删除标记文件事务身份不完整（存在 scopeId 但缺少 transactionId 或 stage）"
                    )
                )
            }
        } else if transactionId != nil {
            guard stage == LocalDeletionMarkerRecord.validLocalDeleteIntentStage else {
                return .failure(
                    .corruptedFile(
                        fileName: fileName,
                        reason: "删除标记文件事务身份不完整（存在 transactionId 但缺少合法 stage）"
                    )
                )
            }
        }

        return .success(
            LocalDeletionMarkerRecord(
                sessionId: sessionId,
                deletedAt: deletedAt,
                scopeId: scopeId,
                transactionId: transactionId,
                stage: stage
            )
        )
    }

    /// Reads and strictly validates a single local crash-recovery deletion marker `<baseURL>/Deleted/<sessionId>.deleted` (R5-02).
    /// - Distinguishes `ENOENT` (`.notFound`) from real I/O errors and corrupted/invalid content (`.ioFailure`).
    public static func readLocalDeletionMarkerOutcome(
        sessionId: String,
        in baseURL: URL,
        fileSystem: TripFileSystem = DefaultTripFileSystem()
    ) -> LocalDeletionMarkerReadOutcome {
        let directURL = deletedDirectoryURL(in: baseURL).appendingPathComponent("\(sessionId).\(tombstoneExtension)")
        let safeURL = tombstoneFileURL(for: sessionId, in: baseURL)
        let candidateURLs = (directURL == safeURL) ? [directURL] : [directURL, safeURL]

        var targetURL: URL?
        var rawData: Data?
        for url in candidateURLs {
            do {
                rawData = try fileSystem.readData(from: url)
                targetURL = url
                break
            } catch {
                if TripPersistenceError.isFileNotFoundError(error) {
                    continue
                }
                return .ioFailure(TripPersistenceError.classify(error))
            }
        }

        guard let url = targetURL, let data = rawData else {
            return .notFound
        }

        switch parseDeletionMarkerData(data, expectedSessionId: sessionId, fileName: url.lastPathComponent) {
        case .success(let record):
            return .loaded(record)
        case .failure(let err):
            return .ioFailure(err)
        }
    }

    /// Scans `<baseURL>/Deleted/*.deleted` WITHOUT using `fileExists` as a directory pre-check (R5-02),
    /// separating `ENOENT` (clean empty result) from directory I/O errors (`EACCES`/`EIO`) and per-file
    /// read/validation failures. Shared by startup recovery, sync, import protection, and backup export.
    public static func scanLocalDeletionMarkersOutcome(
        in baseURL: URL,
        fileSystem: TripFileSystem = DefaultTripFileSystem()
    ) -> LocalDeletionMarkerScanOutcome {
        let dir = deletedDirectoryURL(in: baseURL)
        let urls: [URL]
        do {
            urls = try fileSystem.contentsOfDirectory(at: dir)
        } catch {
            if TripPersistenceError.isFileNotFoundError(error) {
                return .scanned(validMarkers: [], failures: [])
            }
            return .directoryFailure(TripPersistenceError.classify(error))
        }

        var validMarkers: [LocalDeletionMarkerRecord] = []
        var failures: [LocalDeletionMarkerFailure] = []
        for url in urls where url.pathExtension.lowercased() == tombstoneExtension {
            let fileStem = url.deletingPathExtension().lastPathComponent
            let data: Data
            do {
                data = try fileSystem.readData(from: url)
            } catch {
                if TripPersistenceError.isFileNotFoundError(error) {
                    continue
                }
                failures.append(
                    LocalDeletionMarkerFailure(
                        fileName: url.lastPathComponent,
                        fileStem: fileStem,
                        error: TripPersistenceError.classify(error)
                    )
                )
                continue
            }
            switch parseDeletionMarkerData(data, expectedSessionId: fileStem, fileName: url.lastPathComponent) {
            case .success(let record):
                validMarkers.append(record)
            case .failure(let err):
                failures.append(
                    LocalDeletionMarkerFailure(
                        fileName: url.lastPathComponent,
                        fileStem: fileStem,
                        error: err
                    )
                )
            }
        }
        return .scanned(validMarkers: validMarkers, failures: failures)
    }

    /// Reads all tombstoned session IDs under `<baseURL>/Deleted/*.deleted`,
    /// delegating directly to `scanLocalDeletionMarkersOutcome` for strict unified validation (R3-04 / R5-02).
    public static func readTombstonesOutcome(
        in baseURL: URL,
        fileSystem: TripFileSystem = DefaultTripFileSystem()
    ) -> TripTombstoneReadOutcome {
        switch scanLocalDeletionMarkersOutcome(in: baseURL, fileSystem: fileSystem) {
        case .directoryFailure(let err):
            return .ioFailure(err)
        case .scanned(let validMarkers, let failures):
            if let firstFailure = failures.first {
                return .ioFailure(firstFailure.error)
            }
            return .loaded(Set(validMarkers.map(\.sessionId)))
        }
    }

    /// Convenience wrapper returning tombstoned session IDs (empty if directory does not exist or cannot be read).
    public static func readTombstones(
        in baseURL: URL,
        fileSystem: TripFileSystem = DefaultTripFileSystem()
    ) -> Set<String> {
        switch readTombstonesOutcome(in: baseURL, fileSystem: fileSystem) {
        case .loaded(let set): return set
        case .ioFailure: return []
        }
    }

    /// Atomically writes `<baseURL>/Deleted/<sessionId>.deleted`.
    public static func writeTombstone(
        sessionId: String,
        in baseURL: URL,
        fileProtection: Bool = false,
        fileSystem: TripFileSystem = DefaultTripFileSystem(),
        now: TimeInterval = Date().timeIntervalSince1970
    ) throws {
        let dir = deletedDirectoryURL(in: baseURL)
        try fileSystem.createDirectory(at: dir, fileProtection: fileProtection)
        let url = tombstoneFileURL(for: sessionId, in: baseURL)
        let payload = "{\"sessionId\":\"\(sanitizeSessionId(sessionId))\",\"deletedAt\":\(now)}\n"
        try fileSystem.writeAtomic(Data(payload.utf8), to: url, fileProtection: fileProtection)
    }

    /// Atomically pushes a single `RecordedTrip` to `<folderURL>/trip_<sessionId>.json`.
    /// - Respects remote tombstone (throws on `Deleted/` I/O error; skips if tombstoned).
    /// - Checks existing remote trip freshness before overwriting so stale snapshots never overwrite newer versions.
    @discardableResult
    public static func pushTrip(
        _ trip: RecordedTrip,
        to folderURL: URL,
        fileSystem: TripFileSystem = DefaultTripFileSystem()
    ) throws -> Bool {
        switch readTombstonesOutcome(in: folderURL, fileSystem: fileSystem) {
        case .ioFailure(let err):
            throw err
        case .loaded(let tombstones):
            if tombstones.contains(trip.id) {
                return false
            }
        }

        let targetURL = remoteTripFileURL(for: trip.id, in: folderURL)
        do {
            let existingData = try fileSystem.readData(from: targetURL)
            if let existing = TripRecorderStore.decodeValidTrip(from: existingData, expectedSessionId: trip.id) {
                let cmp = compareFreshness(trip, existing)
                if cmp < 0 {
                    return false
                }
                if cmp == 0 {
                    if trip == existing {
                        return false
                    }
                    if compareCanonicalContentHash(trip, existing) <= 0 {
                        return false
                    }
                }
            }
        } catch {
            if !TripPersistenceError.isFileNotFoundError(error) {
                throw TripPersistenceError.classify(error)
            }
        }

        try fileSystem.createDirectory(at: folderURL, fileProtection: false)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(trip)
        try fileSystem.writeAtomic(data, to: targetURL, fileProtection: false)
        return true
    }

    /// Tombstone-first deletion in the sync folder:
    /// 1. Atomically writes `Deleted/<sessionId>.deleted`.
    /// 2. Removes `trip_<sessionId>.json` (and any legacy `.json` file in `folderURL` matching `sessionId`).
    public static func pushDeletion(
        sessionId: String,
        to folderURL: URL,
        fileSystem: TripFileSystem = DefaultTripFileSystem(),
        now: TimeInterval = Date().timeIntervalSince1970
    ) throws {
        try fileSystem.createDirectory(at: folderURL, fileProtection: false)
        try writeTombstone(
            sessionId: sessionId,
            in: folderURL,
            fileProtection: false,
            fileSystem: fileSystem,
            now: now
        )
        let directURL = remoteTripFileURL(for: sessionId, in: folderURL)
        if fileSystem.fileExists(at: directURL) {
            try fileSystem.removeItem(at: directURL)
        }
        if let urls = try? fileSystem.contentsOfDirectory(at: folderURL) {
            for url in urls where url.pathExtension.lowercased() == "json" {
                guard let data = try? fileSystem.readData(from: url),
                      let decoded = TripRecorderStore.decodeValidTrip(from: data),
                      decoded.id == sessionId else {
                    continue
                }
                try? fileSystem.removeItem(at: url)
            }
        }
    }

    /// Compares two versions of the same trip.
    /// Returns `> 0` if `lhs` is strictly fresher than `rhs`, `< 0` if `rhs` is fresher, `0` if tied.
    public static func compareFreshness(_ lhs: RecordedTrip, _ rhs: RecordedTrip) -> Int {
        let lhsTime = lhs.summary.updatedAt ?? lhs.summary.endedAt
        let rhsTime = rhs.summary.updatedAt ?? rhs.summary.endedAt
        if abs(lhsTime - rhsTime) > 1e-3 {
            return lhsTime > rhsTime ? 1 : -1
        }
        if lhs.schemaVersion != rhs.schemaVersion {
            return lhs.schemaVersion > rhs.schemaVersion ? 1 : -1
        }
        if lhs.trackPoints.count != rhs.trackPoints.count {
            return lhs.trackPoints.count > rhs.trackPoints.count ? 1 : -1
        }
        let lhsHasNote = (lhs.summary.note?.isEmpty == false)
        let rhsHasNote = (rhs.summary.note?.isEmpty == false)
        if lhsHasNote != rhsHasNote {
            return lhsHasNote ? 1 : -1
        }
        return 0
    }

    // MARK: - NDTRIP-CANON-V2 Streaming SHA-256 Canonical Content Hash (R2-06)

    /// Deterministic `NDTRIP-CANON-V2` SHA-256 tie-breaker when `compareFreshness == 0` but `lhs != rhs`.
    /// Covers ALL persisted fields (`schemaVersion`, all basic + v2 extended summary fields, and all
    /// `trackPoints` in exact order with all telemetry dimensions).
    /// In the theoretical event of a SHA-256 collision where `lhs != rhs`, falls back to lexicographical
    /// unsigned byte comparison of the full canonical encoding.
    public static func compareCanonicalContentHash(_ lhs: RecordedTrip, _ rhs: RecordedTrip) -> Int {
        let h1 = canonicalContentHashHex(lhs)
        let h2 = canonicalContentHashHex(rhs)
        if h1 != h2 {
            return h1 > h2 ? 1 : -1
        }
        if lhs == rhs {
            return 0
        }
        let b1 = canonicalContentBytes(lhs)
        let b2 = canonicalContentBytes(rhs)
        let minLen = min(b1.count, b2.count)
        for i in 0..<minLen {
            if b1[i] != b2[i] {
                return b1[i] > b2[i] ? 1 : -1
            }
        }
        if b1.count != b2.count {
            return b1.count > b2.count ? 1 : -1
        }
        return 0
    }

    /// Computes the 64-char lowercase hex SHA-256 hash of `trip` using streaming `NDTRIP-CANON-V2` encoding
    /// (O(1) memory, zero giant intermediate string concatenation).
    public static func canonicalContentHashHex(_ trip: RecordedTrip) -> String {
        var hasher = StreamingSHA256()
        streamCanonicalEncoding(of: trip) { bytes in
            hasher.update(bytes)
        }
        return hasher.finalizeHex()
    }

    /// Produces the exact raw `NDTRIP-CANON-V2` byte stream for collision tie-breaking and cross-platform verification.
    public static func canonicalContentBytes(_ trip: RecordedTrip) -> Data {
        var data = Data()
        streamCanonicalEncoding(of: trip) { bytes in
            data.append(contentsOf: bytes)
        }
        return data
    }

    private static func formatCanonicalDouble(_ v: Double) -> String {
        if v.isNaN { return "NaN" }
        if v.isInfinite { return v > 0 ? "Inf" : "-Inf" }
        if v == 0.0 || abs(v) < 0.5e-6 { return "0.000000" }
        let formatted = String(format: "%.6f", locale: posixLocale, v)
        return formatted == "-0.000000" ? "0.000000" : formatted
    }

    private static func streamCanonicalEncoding(
        of trip: RecordedTrip,
        emit: ([UInt8]) -> Void
    ) {
        @inline(__always)
        func emitUInt32BE(_ value: UInt32) {
            emit([
                UInt8((value >> 24) & 0xFF),
                UInt8((value >> 16) & 0xFF),
                UInt8((value >> 8) & 0xFF),
                UInt8(value & 0xFF)
            ])
        }

        @inline(__always)
        func emitInt64BE(_ value: Int64) {
            let u = UInt64(bitPattern: value)
            emit([
                UInt8((u >> 56) & 0xFF),
                UInt8((u >> 48) & 0xFF),
                UInt8((u >> 40) & 0xFF),
                UInt8((u >> 32) & 0xFF),
                UInt8((u >> 24) & 0xFF),
                UInt8((u >> 16) & 0xFF),
                UInt8((u >> 8) & 0xFF),
                UInt8(u & 0xFF)
            ])
        }

        @inline(__always)
        func emitRequiredString(_ value: String) {
            let utf8 = Array(value.utf8)
            emit([0x01])
            emitUInt32BE(UInt32(utf8.count))
            if !utf8.isEmpty { emit(utf8) }
        }

        @inline(__always)
        func emitOptionalString(_ value: String?) {
            guard let value else {
                emit([0x00])
                return
            }
            emitRequiredString(value)
        }

        @inline(__always)
        func emitRequiredInt(_ value: Int) {
            emit([0x01])
            emitInt64BE(Int64(value))
        }

        @inline(__always)
        func emitOptionalInt(_ value: Int?) {
            guard let value else {
                emit([0x00])
                return
            }
            emitRequiredInt(value)
        }

        @inline(__always)
        func emitRequiredDouble(_ value: Double) {
            let utf8 = Array(formatCanonicalDouble(value).utf8)
            emit([0x01])
            emitUInt32BE(UInt32(utf8.count))
            emit(utf8)
        }

        @inline(__always)
        func emitOptionalDouble(_ value: Double?) {
            guard let value else {
                emit([0x00])
                return
            }
            emitRequiredDouble(value)
        }

        // 0. Fixed version prefix: ASCII "NDTRIP-CANON-V2\0" (16 bytes)
        emit(Array(canonicalHashFormatVersionPrefix.utf8))

        // 1. Top-level schemaVersion & summary.id
        let s = trip.summary
        emitRequiredInt(trip.schemaVersion)
        emitRequiredString(s.id)

        // 2. Summary basic fields (15 fields)
        emitRequiredDouble(s.startedAt)
        emitRequiredDouble(s.endedAt)
        emitRequiredDouble(s.distanceKm)
        emitRequiredDouble(s.durationSec)
        emitRequiredDouble(s.maxSpeedKmh)
        emitRequiredDouble(s.avgSpeedKmh)
        emitRequiredDouble(s.peakPowerWatts)
        emitRequiredDouble(s.peakRegenWatts)
        emitRequiredDouble(s.consumedWh)
        emitRequiredDouble(s.regenWh)
        emitOptionalDouble(s.avgWhPerKm)
        emitOptionalInt(s.maxCellDeltaMv)
        emitOptionalDouble(s.maxCellTempC)
        emitOptionalDouble(s.maxMosTempC)
        emitRequiredString(s.archiveReason)

        // 3. Summary v2 extended fields (17 fields)
        emitOptionalDouble(s.movingDurationSec)
        emitOptionalDouble(s.movingAvgSpeedKmh)
        emitOptionalDouble(s.elevationGainMeters)
        emitOptionalDouble(s.elevationLossMeters)
        emitOptionalInt(s.startSocPercent)
        emitOptionalInt(s.endSocPercent)
        emitOptionalDouble(s.startVoltageV)
        emitOptionalDouble(s.endVoltageV)
        emitOptionalDouble(s.peakDischargeCurrentA)
        emitOptionalDouble(s.peakChargeCurrentA)
        emitOptionalDouble(s.minFrontTireBar)
        emitOptionalDouble(s.minRearTireBar)
        emitOptionalString(s.weatherText)
        emitOptionalDouble(s.ambientTempC)
        emitOptionalDouble(s.bmsConsumedAhDelta)
        emitOptionalString(s.note)
        emitOptionalDouble(s.updatedAt)

        // 4. TrackPoints array (4B BE count + each point's 11 fields in order)
        emitUInt32BE(UInt32(trip.trackPoints.count))
        for pt in trip.trackPoints {
            emitRequiredDouble(pt.timestamp)
            emitRequiredDouble(pt.latitude)
            emitRequiredDouble(pt.longitude)
            emitRequiredDouble(pt.altitudeMeters)
            emitRequiredDouble(pt.speedKmh)
            emitOptionalDouble(pt.powerWatts)
            emitOptionalInt(pt.cellDeltaMv)
            emitOptionalDouble(pt.voltageV)
            emitOptionalDouble(pt.currentA)
            emitOptionalInt(pt.socPercent)
            emitOptionalInt(pt.gearRaw)
        }
    }

    // MARK: - Bidirectional Sync (R2-01 + R2-02 + R2-03 + R2-06)

    /// Performs a full idempotent bidirectional sync between `localStore` and `folderURL`.
    /// - Strictly isolates tombstones per `syncScopeId` via `SyncPendingDeletions/<scopeId>/` and
    ///   `SyncConfirmedDeletions/<scopeId>/` (NEVER reads/writes local crash-recovery `CustomTrips/Deleted/`).
    /// - Fail-closed on any remote `Deleted/` or local outbox directory I/O failure.
    /// - Uses atomic CAS (`saveFromSyncIfUnchanged` / `deleteFromSyncIfUnchanged`) so concurrent user edits
    ///   or deletions happening during sync are NEVER overwritten by stale cloud snapshots.
    /// - Protects corrupted local files and I/O-uncertain files from blind overwrite.
    /// - Supports `shouldAbort` (e.g. `bindingEpoch` check on folder switch) to abort mid-flight cleanly.
    public static func syncNow(
        localStore: TripRecorderStore,
        folderURL: URL,
        remoteFileSystem: TripFileSystem = DefaultTripFileSystem(),
        outboxStore: TripSyncOutboxStore? = nil,
        syncScopeId: String? = nil,
        now: TimeInterval = Date().timeIntervalSince1970,
        shouldAbort: (@Sendable () -> Bool)? = nil,
        syncGate: BackupRestoreSyncGate = .shared
    ) -> TripFolderSyncReport {
        let syncToken: UUID
        switch syncGate.beginCloudSync() {
        case .success(let token):
            syncToken = token
        case .failure(let blockErr):
            return TripFolderSyncReport(
                failedCount: 1,
                errors: [blockErr.userFacingMessage],
                syncedAt: now
            )
        }
        defer {
            syncGate.endCloudSync(syncToken)
        }

        let localFS = localStore.underlyingFileSystem
        let effectiveScopeId = syncScopeId ?? TripSyncOutboxStore.scopeId(for: folderURL)
        let effectiveOutbox = outboxStore ?? TripSyncOutboxStore(
            storageDirectory: localStore.directoryURL,
            fileSystem: localFS
        )

        var pushedCount = 0
        var pulledCount = 0
        var updatedLocalCount = 0
        var updatedRemoteCount = 0
        var deletedLocalCount = 0
        var deletedRemoteCount = 0
        var skippedCount = 0
        var failedCount = 0
        var errors: [String] = []

        if shouldAbort?() == true {
            return TripFolderSyncReport(syncedAt: now)
        }

        do {
            try remoteFileSystem.createDirectory(at: folderURL, fileProtection: false)
        } catch {
            return TripFolderSyncReport(
                failedCount: 1,
                errors: ["无法访问同步文件夹：\(error.localizedDescription)"],
                syncedAt: now
            )
        }

        // 0. Crash-recovery reconciliation for 2-phase `.preparing` deletions in this scope (fail-closed)
        do {
            _ = try effectiveOutbox.reconcilePreparedDeletions(
                scopeId: effectiveScopeId,
                localStore: localStore,
                now: now
            )
        } catch {
            let err = TripPersistenceError.classify(error)
            return TripFolderSyncReport(
                failedCount: 1,
                errors: ["校准待删除事务状态失败，已中止同步：\(err.userFacingMessage)"],
                syncedAt: now
            )
        }

        // 1. Per-scope tombstone union (fail-closed on remote Deleted/ or local outbox I/O error).
        //    NOTE (R2-01): NEVER reads or writes global `CustomTrips/Deleted/`!
        let remoteTombstones: Set<String>
        switch readTombstonesOutcome(in: folderURL, fileSystem: remoteFileSystem) {
        case .loaded(let set):
            remoteTombstones = set
        case .ioFailure(let err):
            return TripFolderSyncReport(
                failedCount: 1,
                errors: ["读取云端删除标记目录失败，已中止同步：\(err.userFacingMessage)"],
                syncedAt: now
            )
        }

        let scopeConfirmedDeletions: Set<String>
        switch effectiveOutbox.confirmedDeletionsOutcome(scopeId: effectiveScopeId) {
        case .loaded(let set):
            scopeConfirmedDeletions = set
        case .ioFailure(let err):
            return TripFolderSyncReport(
                failedCount: 1,
                errors: ["读取当前同步目录已确认删除记录失败，已中止同步：\(err.userFacingMessage)"],
                syncedAt: now
            )
        }

        let pendingOutboxDeletionRecordsBySessionId: [String: PendingDeletionRecord]
        switch effectiveOutbox.pendingDeletionRecordsOutcome(scopeId: effectiveScopeId) {
        case .loaded(let records):
            var committedMap: [String: PendingDeletionRecord] = [:]
            for rec in records where rec.phase == .committed {
                committedMap[rec.sessionId] = rec
            }
            pendingOutboxDeletionRecordsBySessionId = committedMap
        case .ioFailure(let err):
            return TripFolderSyncReport(
                failedCount: 1,
                errors: ["读取当前同步目录待删除队列失败，已中止同步：\(err.userFacingMessage)"],
                syncedAt: now
            )
        }
        let pendingOutboxDeletions = Set(pendingOutboxDeletionRecordsBySessionId.keys)

        let allTombstones = remoteTombstones
            .union(scopeConfirmedDeletions)
            .union(pendingOutboxDeletions)
        var remoteTombstoneConfirmed = remoteTombstones

        for sessionId in allTombstones {
            if shouldAbort?() == true {
                return TripFolderSyncReport(
                    pushedCount: pushedCount,
                    pulledCount: pulledCount,
                    updatedLocalCount: updatedLocalCount,
                    updatedRemoteCount: updatedRemoteCount,
                    deletedLocalCount: deletedLocalCount,
                    deletedRemoteCount: deletedRemoteCount,
                    skippedCount: skippedCount,
                    failedCount: failedCount,
                    errors: errors,
                    syncedAt: now
                )
            }
            if !remoteTombstones.contains(sessionId) {
                do {
                    try writeTombstone(
                        sessionId: sessionId,
                        in: folderURL,
                        fileProtection: false,
                        fileSystem: remoteFileSystem,
                        now: now
                    )
                    remoteTombstoneConfirmed.insert(sessionId)
                } catch {
                    failedCount += 1
                    errors.append("写入云端删除标记失败(\(sessionId)): \(error.localizedDescription)")
                }
            }
            if !scopeConfirmedDeletions.contains(sessionId) && remoteTombstoneConfirmed.contains(sessionId) {
                do {
                    try effectiveOutbox.recordConfirmedDeletion(
                        sessionId: sessionId,
                        scopeId: effectiveScopeId,
                        now: now
                    )
                } catch {
                    failedCount += 1
                    errors.append("写入当前目录已确认删除标记失败(\(sessionId)): \(error.localizedDescription)")
                }
            }
        }

        // 2. Atomically scan local valid trips + capture per-session mutation revisions (R2-02)
        let localSnapshot = localStore.scanFormalTripFilesWithRevision()
        let localScan = localSnapshot.scan
        let scannedSessionRevs = localSnapshot.sessionRevisions
        var localTrips: [String: RecordedTrip] = [:]
        for (id, entry) in localScan.validBySessionId {
            localTrips[id] = entry.trip
        }
        var uncertainLocalPrefixes: Set<String> = []
        var hasUnclassifiedLocalIOFailure = false
        for failure in localScan.ioFailures {
            failedCount += 1
            errors.append("读取本地行程失败(\(failure.url.lastPathComponent)): \(failure.error.userFacingMessage)")
            if let prefix = failure.sessionIdPrefixHint ?? TripRecorderStore.extractStandardSessionIdPrefix(from: failure.url) {
                uncertainLocalPrefixes.insert(prefix)
            } else {
                hasUnclassifiedLocalIOFailure = true
            }
        }
        // Protect corrupted local files from being treated as missing and overwritten by remote
        for corrupted in localScan.corruptedFiles {
            if let prefix = corrupted.sessionIdPrefixHint ?? TripRecorderStore.extractStandardSessionIdPrefix(from: corrupted.url) {
                uncertainLocalPrefixes.insert(prefix)
            } else {
                hasUnclassifiedLocalIOFailure = true
            }
        }

        // 3. Scan remote .json files (corrupted files isolated; I/O failures protect against overwrite)
        var remoteTrips: [String: (trip: RecordedTrip, urls: [URL])] = [:]
        var uncertainRemoteIds: Set<String> = []
        var hasUnclassifiedRemoteIOFailure = false
        let remoteURLs: [URL]
        do {
            remoteURLs = try remoteFileSystem.contentsOfDirectory(at: folderURL)
        } catch {
            return TripFolderSyncReport(
                failedCount: failedCount + 1,
                errors: errors + ["读取同步文件夹列表失败：\(error.localizedDescription)"],
                syncedAt: now
            )
        }

        for url in remoteURLs where url.pathExtension.lowercased() == "json" {
            if shouldAbort?() == true {
                return TripFolderSyncReport(
                    pushedCount: pushedCount,
                    pulledCount: pulledCount,
                    updatedLocalCount: updatedLocalCount,
                    updatedRemoteCount: updatedRemoteCount,
                    deletedLocalCount: deletedLocalCount,
                    deletedRemoteCount: deletedRemoteCount,
                    skippedCount: skippedCount,
                    failedCount: failedCount,
                    errors: errors,
                    syncedAt: now
                )
            }
            let data: Data
            do {
                data = try remoteFileSystem.readData(from: url)
            } catch {
                if TripPersistenceError.isFileNotFoundError(error) { continue }
                failedCount += 1
                errors.append("读取云端文件失败(\(url.lastPathComponent)): \(error.localizedDescription)")
                let base = url.deletingPathExtension().lastPathComponent
                if base.hasPrefix("trip_"), base.count > 5 {
                    uncertainRemoteIds.insert(String(base.dropFirst(5)))
                } else {
                    hasUnclassifiedRemoteIOFailure = true
                }
                continue
            }
            guard let decoded = TripRecorderStore.decodeValidTrip(from: data) else {
                failedCount += 1
                errors.append("云端文件损坏已跳过(\(url.lastPathComponent))")
                continue
            }
            if var existing = remoteTrips[decoded.id] {
                existing.urls.append(url)
                if compareFreshness(decoded, existing.trip) > 0 {
                    existing.trip = decoded
                }
                remoteTrips[decoded.id] = existing
            } else {
                remoteTrips[decoded.id] = (decoded, [url])
            }
        }

        if shouldAbort?() == true {
            return TripFolderSyncReport(
                pushedCount: pushedCount,
                pulledCount: pulledCount,
                updatedLocalCount: updatedLocalCount,
                updatedRemoteCount: updatedRemoteCount,
                deletedLocalCount: deletedLocalCount,
                deletedRemoteCount: deletedRemoteCount,
                skippedCount: skippedCount,
                failedCount: failedCount,
                errors: errors,
                syncedAt: now
            )
        }

        // 4. Enforce scope tombstones by purging any remaining trip files on both sides
        for sessionId in allTombstones {
            if shouldAbort?() == true { break }
            if localTrips[sessionId] != nil {
                do {
                    let expectedRev = scannedSessionRevs[sessionId] ?? 0
                    if try localStore.deleteFromSyncIfUnchanged(
                        tripId: sessionId,
                        expectedSessionRevision: expectedRev
                    ) {
                        localTrips.removeValue(forKey: sessionId)
                        deletedLocalCount += 1
                    } else {
                        skippedCount += 1
                    }
                } catch {
                    failedCount += 1
                    errors.append("同步删除本地行程失败(\(sessionId)): \(error.localizedDescription)")
                }
            }
            var remoteRemovalFailed = false
            if remoteTombstoneConfirmed.contains(sessionId) {
                if let remoteEntry = remoteTrips[sessionId] {
                    var removedAny = false
                    for url in remoteEntry.urls {
                        do {
                            try remoteFileSystem.removeItem(at: url)
                            removedAny = true
                        } catch {
                            if !TripPersistenceError.isFileNotFoundError(error) {
                                remoteRemovalFailed = true
                                failedCount += 1
                                errors.append("同步删除云端行程失败(\(url.lastPathComponent)): \(error.localizedDescription)")
                            }
                        }
                    }
                    if removedAny {
                        deletedRemoteCount += 1
                    }
                    remoteTrips.removeValue(forKey: sessionId)
                } else {
                    let directURL = remoteTripFileURL(for: sessionId, in: folderURL)
                    if remoteFileSystem.fileExists(at: directURL) {
                        do {
                            try remoteFileSystem.removeItem(at: directURL)
                            deletedRemoteCount += 1
                        } catch {
                            if !TripPersistenceError.isFileNotFoundError(error) {
                                remoteRemovalFailed = true
                                failedCount += 1
                                errors.append("同步删除云端行程失败(\(directURL.lastPathComponent)): \(error.localizedDescription)")
                            }
                        }
                    }
                }
            } else {
                remoteRemovalFailed = true
            }

            if let expectedRecord = pendingOutboxDeletionRecordsBySessionId[sessionId],
               remoteTombstoneConfirmed.contains(sessionId),
               !remoteRemovalFailed {
                _ = try? effectiveOutbox.clearPendingDeletionIfMatching(
                    sessionId: sessionId,
                    scopeId: effectiveScopeId,
                    expectedRecord: expectedRecord
                )
            }
        }

        // 5. Merge non-deleted trips using atomic CAS for local writes (R2-02)
        let isRemoteStrictlyNewer: (RecordedTrip, RecordedTrip) -> Bool = { rem, loc in
            if rem == loc { return false }
            let c = compareFreshness(rem, loc)
            if c != 0 { return c > 0 }
            return compareCanonicalContentHash(rem, loc) > 0
        }

        let shouldRejectForLocalDeletion: (String) -> Bool = { sid in
            switch effectiveOutbox.pendingDeletionRecordsOutcome(scopeId: effectiveScopeId) {
            case .loaded(let records):
                if records.contains(where: { $0.sessionId == sid }) {
                    return true
                }
            case .ioFailure:
                // Fail-closed: refuse overwriting local when outbox is unreadable
                return true
            }
            switch effectiveOutbox.confirmedDeletionsOutcome(scopeId: effectiveScopeId) {
            case .loaded(let set):
                return set.contains(sid)
            case .ioFailure:
                return true
            }
        }

        let allIds = Set(localTrips.keys).union(remoteTrips.keys).sorted()
        for sessionId in allIds {
            if shouldAbort?() == true { break }
            if allTombstones.contains(sessionId) { continue }
            let prefix8 = String(sessionId.prefix(8))
            if hasUnclassifiedLocalIOFailure
                || hasUnclassifiedRemoteIOFailure
                || uncertainLocalPrefixes.contains(prefix8)
                || uncertainRemoteIds.contains(sessionId) {
                skippedCount += 1
                continue
            }

            let localTrip = localTrips[sessionId]
            let remoteTrip = remoteTrips[sessionId]?.trip
            let expectedSessionRev = scannedSessionRevs[sessionId] ?? 0

            switch (localTrip, remoteTrip) {
            case (let local?, nil):
                do {
                    if try pushTrip(local, to: folderURL, fileSystem: remoteFileSystem) {
                        pushedCount += 1
                    } else {
                        skippedCount += 1
                    }
                } catch {
                    failedCount += 1
                    errors.append("上传行程失败(\(sessionId)): \(error.localizedDescription)")
                }

            case (nil, let remote?):
                do {
                    let outcome = try localStore.saveFromSyncIfUnchanged(
                        remote,
                        expectedSessionRevision: expectedSessionRev,
                        shouldRejectForLocalDeletion: shouldRejectForLocalDeletion,
                        isRemoteStrictlyNewer: isRemoteStrictlyNewer
                    )
                    switch outcome {
                    case .written:
                        pulledCount += 1
                    case .skippedConcurrentModification, .skippedLocalFresherOrEqual, .skippedLocalDeleted:
                        skippedCount += 1
                    case .skippedLocalCorrupted(let reason):
                        failedCount += 1
                        errors.append("本地行程文件损坏已保护(\(sessionId)): \(reason)")
                    }
                } catch {
                    failedCount += 1
                    errors.append("拉取行程到本地失败(\(sessionId)): \(error.localizedDescription)")
                }

            case (let local?, let remote?):
                if local == remote {
                    skippedCount += 1
                    continue
                }
                let cmp = compareFreshness(local, remote)
                let resolvedCmp = (cmp != 0) ? cmp : compareCanonicalContentHash(local, remote)
                if resolvedCmp > 0 {
                    do {
                        if try pushTrip(local, to: folderURL, fileSystem: remoteFileSystem) {
                            updatedRemoteCount += 1
                        } else {
                            skippedCount += 1
                        }
                    } catch {
                        failedCount += 1
                        errors.append("更新云端行程失败(\(sessionId)): \(error.localizedDescription)")
                    }
                } else if resolvedCmp < 0 {
                    do {
                        let outcome = try localStore.saveFromSyncIfUnchanged(
                            remote,
                            expectedSessionRevision: expectedSessionRev,
                            shouldRejectForLocalDeletion: shouldRejectForLocalDeletion,
                            isRemoteStrictlyNewer: isRemoteStrictlyNewer
                        )
                        switch outcome {
                        case .written:
                            updatedLocalCount += 1
                        case .skippedConcurrentModification, .skippedLocalFresherOrEqual, .skippedLocalDeleted:
                            skippedCount += 1
                        case .skippedLocalCorrupted(let reason):
                            failedCount += 1
                            errors.append("本地行程文件损坏已保护(\(sessionId)): \(reason)")
                        }
                    } catch {
                        failedCount += 1
                        errors.append("更新本地行程失败(\(sessionId)): \(error.localizedDescription)")
                    }
                } else {
                    skippedCount += 1
                }

            case (nil, nil):
                break
            }
        }

        return TripFolderSyncReport(
            pushedCount: pushedCount,
            pulledCount: pulledCount,
            updatedLocalCount: updatedLocalCount,
            updatedRemoteCount: updatedRemoteCount,
            deletedLocalCount: deletedLocalCount,
            deletedRemoteCount: deletedRemoteCount,
            skippedCount: skippedCount,
            failedCount: failedCount,
            errors: errors,
            syncedAt: now
        )
    }

    /// Drains queued local mutations (`pendingDeletions` and `pendingSaves`) for `syncScopeId`.
    /// - Reconciles `.preparing` deletions first (fail-closed).
    /// - Pending deletions always execute before pending saves and record confirmed deletions per scope.
    /// - Pending saves carry monotonic `opSeq`: clearing only succeeds if on-disk `opSeq` still matches
    ///   what was read before upload, so concurrent newer edits are NEVER silently dropped.
    /// - Fail-closed on all outbox / remote tombstone I/O errors; NEVER touches global `CustomTrips/Deleted/`.
    public static func drainOutbox(
        localStore: TripRecorderStore,
        folderURL: URL,
        remoteFileSystem: TripFileSystem = DefaultTripFileSystem(),
        outboxStore: TripSyncOutboxStore,
        syncScopeId: String,
        now: TimeInterval = Date().timeIntervalSince1970,
        shouldAbort: (@Sendable () -> Bool)? = nil,
        syncGate: BackupRestoreSyncGate = .shared
    ) -> TripFolderSyncReport {
        let syncToken: UUID
        switch syncGate.beginCloudSync() {
        case .success(let token):
            syncToken = token
        case .failure(let blockErr):
            return TripFolderSyncReport(
                failedCount: 1,
                errors: [blockErr.userFacingMessage],
                syncedAt: now
            )
        }
        defer {
            syncGate.endCloudSync(syncToken)
        }

        var pushedCount = 0
        var deletedRemoteCount = 0
        var skippedCount = 0
        var failedCount = 0
        var errors: [String] = []

        if shouldAbort?() == true {
            return TripFolderSyncReport(syncedAt: now)
        }

        do {
            _ = try outboxStore.reconcilePreparedDeletions(
                scopeId: syncScopeId,
                localStore: localStore,
                now: now
            )
        } catch {
            let err = TripPersistenceError.classify(error)
            return TripFolderSyncReport(
                failedCount: 1,
                errors: ["校准待删除事务状态失败，已中止 Outbox 刷新：\(err.userFacingMessage)"],
                syncedAt: now
            )
        }

        let remoteTombstones: Set<String>
        switch readTombstonesOutcome(in: folderURL, fileSystem: remoteFileSystem) {
        case .loaded(let set):
            remoteTombstones = set
        case .ioFailure(let err):
            return TripFolderSyncReport(
                failedCount: 1,
                errors: ["读取云端删除标记目录失败，已中止 Outbox 刷新：\(err.userFacingMessage)"],
                syncedAt: now
            )
        }

        let scopeConfirmedDeletions: Set<String>
        switch outboxStore.confirmedDeletionsOutcome(scopeId: syncScopeId) {
        case .loaded(let set):
            scopeConfirmedDeletions = set
        case .ioFailure(let err):
            return TripFolderSyncReport(
                failedCount: 1,
                errors: ["读取已确认删除记录失败，已中止 Outbox 刷新：\(err.userFacingMessage)"],
                syncedAt: now
            )
        }

        let initialCommittedDeletionRecords: [PendingDeletionRecord]
        switch outboxStore.pendingDeletionRecordsOutcome(scopeId: syncScopeId) {
        case .loaded(let records):
            initialCommittedDeletionRecords = records
                .filter { $0.phase == .committed }
                .sorted { $0.sessionId < $1.sessionId }
        case .ioFailure(let err):
            return TripFolderSyncReport(
                failedCount: 1,
                errors: ["读取待删除队列失败，已中止 Outbox 刷新：\(err.userFacingMessage)"],
                syncedAt: now
            )
        }

        // 1. Drain committed pending deletions first
        for record in initialCommittedDeletionRecords {
            if shouldAbort?() == true { break }
            let sessionId = record.sessionId
            do {
                try pushDeletion(sessionId: sessionId, to: folderURL, fileSystem: remoteFileSystem, now: now)
                try outboxStore.recordConfirmedDeletion(sessionId: sessionId, scopeId: syncScopeId, now: now)
                _ = try outboxStore.clearPendingDeletionIfMatching(
                    sessionId: sessionId,
                    scopeId: syncScopeId,
                    expectedRecord: record
                )
                deletedRemoteCount += 1
            } catch {
                failedCount += 1
                errors.append("同步删除失败(\(sessionId)): \(error.localizedDescription)")
            }
        }

        let remainingPendingDeletions: Set<String>
        switch outboxStore.pendingDeletionsOutcome(scopeId: syncScopeId) {
        case .loaded(let set):
            remainingPendingDeletions = set
        case .ioFailure(let err):
            return TripFolderSyncReport(
                pushedCount: pushedCount,
                deletedRemoteCount: deletedRemoteCount,
                skippedCount: skippedCount,
                failedCount: failedCount + 1,
                errors: errors + ["重读待删除队列失败：\(err.userFacingMessage)"],
                syncedAt: now
            )
        }

        let updatedConfirmedDeletions: Set<String>
        switch outboxStore.confirmedDeletionsOutcome(scopeId: syncScopeId) {
        case .loaded(let set):
            updatedConfirmedDeletions = set
        case .ioFailure:
            updatedConfirmedDeletions = scopeConfirmedDeletions
        }

        let allTombstones = remoteTombstones
            .union(updatedConfirmedDeletions)
            .union(remainingPendingDeletions)

        let pendingSaveRecords: [PendingSaveRecord]
        switch outboxStore.pendingSaveRecordsOutcome(scopeId: syncScopeId) {
        case .loaded(let records):
            pendingSaveRecords = records.sorted { $0.sessionId < $1.sessionId }
        case .ioFailure(let err):
            return TripFolderSyncReport(
                pushedCount: pushedCount,
                deletedRemoteCount: deletedRemoteCount,
                skippedCount: skippedCount,
                failedCount: failedCount + 1,
                errors: errors + ["读取待上传队列失败：\(err.userFacingMessage)"],
                syncedAt: now
            )
        }

        // 2. Drain pending saves using latest disk state + opSeq-guarded clear (R2-02)
        for record in pendingSaveRecords {
            if shouldAbort?() == true { break }
            let sessionId = record.sessionId
            if allTombstones.contains(sessionId) {
                _ = try? outboxStore.clearPendingSaveIfMatching(
                    sessionId: sessionId,
                    scopeId: syncScopeId,
                    expectedOpSeq: record.opSeq
                )
                skippedCount += 1
                continue
            }

            switch localStore.findValidFormalTrip(sessionId: sessionId) {
            case .valid(let latestTrip):
                do {
                    if try pushTrip(latestTrip, to: folderURL, fileSystem: remoteFileSystem) {
                        pushedCount += 1
                    } else {
                        skippedCount += 1
                    }
                    // Only clear if no newer concurrent edit bumped opSeq while pushTrip was executing
                    _ = try? outboxStore.clearPendingSaveIfMatching(
                        sessionId: sessionId,
                        scopeId: syncScopeId,
                        expectedOpSeq: record.opSeq
                    )
                } catch {
                    failedCount += 1
                    errors.append("上传待同步行程失败(\(sessionId)): \(error.localizedDescription)")
                }
            case .notFound:
                _ = try? outboxStore.clearPendingSaveIfMatching(
                    sessionId: sessionId,
                    scopeId: syncScopeId,
                    expectedOpSeq: record.opSeq
                )
                skippedCount += 1
            case .corrupted(let reason):
                failedCount += 1
                errors.append("待同步行程文件损坏(\(sessionId)): \(reason)")
            case .ioFailure(let err):
                failedCount += 1
                errors.append("读取待同步行程失败(\(sessionId)): \(err.userFacingMessage)")
            }
        }

        return TripFolderSyncReport(
            pushedCount: pushedCount,
            deletedRemoteCount: deletedRemoteCount,
            skippedCount: skippedCount,
            failedCount: failedCount,
            errors: errors,
            syncedAt: now
        )
    }
}
