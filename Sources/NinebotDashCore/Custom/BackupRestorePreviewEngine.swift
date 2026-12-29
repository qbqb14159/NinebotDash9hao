// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

import Foundation

// MARK: - Extended Backup Envelope (Backward-Compatible with TripBackupBundle v1)

/// Extended backup bundle format that remains 100% wire-compatible with `TripBackupBundle` v1
/// while optionally carrying sidecar metadata, manual markers, and vehicle profile labels.
/// Custom privacy zones and parking locations are strictly excluded from portable backups.
public struct ExtendedTripBackupBundle: Codable, Equatable, Sendable {
    public static let maxSupportedBundleVersion = 2

    public let bundleVersion: Int
    public let exportedAt: TimeInterval
    public let sourcePlatform: String
    public let trips: [RecordedTrip]
    public let deletedSessionIds: [String]
    public let sidecars: [String: RideTripSidecarMetadata]?
    public let manualMarkers: [TripManualMarker]?
    public let vehicleProfiles: [String: String]?

    public init(
        bundleVersion: Int = ExtendedTripBackupBundle.maxSupportedBundleVersion,
        exportedAt: TimeInterval = Date().timeIntervalSince1970,
        sourcePlatform: String = "ios",
        trips: [RecordedTrip],
        deletedSessionIds: [String] = [],
        sidecars: [String: RideTripSidecarMetadata]? = nil,
        manualMarkers: [TripManualMarker]? = nil,
        vehicleProfiles: [String: String]? = nil
    ) {
        self.bundleVersion = bundleVersion
        self.exportedAt = exportedAt
        self.sourcePlatform = sourcePlatform
        self.trips = trips
        self.deletedSessionIds = deletedSessionIds
        self.sidecars = sidecars
        self.manualMarkers = manualMarkers
        self.vehicleProfiles = vehicleProfiles
    }
}

// MARK: - Restore Transaction Manifest & Recovery Models (P1-01 / P1-02)

public enum RestoreTransactionPhase: String, Codable, Equatable, Sendable {
    case preparing = "preparing"
    case applying = "applying"
    case committed = "committed"
    case rollingBack = "rolling_back"
    case rolledBack = "rolled_back"
    case rollbackIncomplete = "rollback_incomplete"
}

public struct RestoreTombstoneSnapshot: Codable, Equatable, Sendable {
    public let sessionId: String
    public let existedBefore: Bool
    public let snapshotFileName: String?

    public init(sessionId: String, existedBefore: Bool, snapshotFileName: String?) {
        self.sessionId = sessionId
        self.existedBefore = existedBefore
        self.snapshotFileName = snapshotFileName
    }
}

public struct RestoreSidecarSnapshot: Codable, Equatable, Sendable {
    public let tripId: String
    public let existedBefore: Bool
    public let snapshotFileName: String?
    public var writtenDigest: String?
    public var writeSucceeded: Bool?

    public init(
        tripId: String,
        existedBefore: Bool,
        snapshotFileName: String?,
        writtenDigest: String? = nil,
        writeSucceeded: Bool? = nil
    ) {
        self.tripId = tripId
        self.existedBefore = existedBefore
        self.snapshotFileName = snapshotFileName
        self.writtenDigest = writtenDigest
        self.writeSucceeded = writeSucceeded
    }
}

public struct RestoreMarkerSnapshot: Codable, Equatable, Sendable {
    public let markerId: String
    public let existedBefore: Bool
    public let snapshotFileName: String?
    public var writtenDigest: String?
    public var writeSucceeded: Bool?

    public init(
        markerId: String,
        existedBefore: Bool,
        snapshotFileName: String?,
        writtenDigest: String? = nil,
        writeSucceeded: Bool? = nil
    ) {
        self.markerId = markerId
        self.existedBefore = existedBefore
        self.snapshotFileName = snapshotFileName
        self.writtenDigest = writtenDigest
        self.writeSucceeded = writeSucceeded
    }
}

public enum RestoreTripDigestAlgorithm: String, Codable, Equatable, Sendable {
    /// Legacy cloud sync digest (`NDTRIP-CANON-V2`), which intentionally omits local-only fields.
    case cloudCanonicalV2 = "cloud_canonical_v2"
    /// Full local persistence digest covering every persisted field of `RecordedTrip`.
    case localFullPersistenceV1 = "local_full_persistence_v1"
}

public struct RestoreTripSnapshotEntry: Codable, Equatable, Sendable {
    public let tripId: String
    public let existedBefore: Bool
    public let snapshotFileName: String?
    /// Digest of the trip this transaction intends to write / has written.
    /// Used for version-protected rollback so concurrent external writes are NEVER overwritten or deleted.
    public var writtenCanonicalHash: String?
    /// Explicit algorithm identifier distinguishing legacy `cloud_canonical_v2` manifests from
    /// full `local_full_persistence_v1` manifests. `nil` on legacy manifests is treated as ambiguous/legacy.
    public var writtenDigestAlgorithm: RestoreTripDigestAlgorithm?
    /// True once the conditional write for this trip succeeded within this transaction.
    public var writeSucceeded: Bool?

    public init(
        tripId: String,
        existedBefore: Bool,
        snapshotFileName: String?,
        writtenCanonicalHash: String? = nil,
        writtenDigestAlgorithm: RestoreTripDigestAlgorithm? = nil,
        writeSucceeded: Bool? = nil
    ) {
        self.tripId = tripId
        self.existedBefore = existedBefore
        self.snapshotFileName = snapshotFileName
        self.writtenCanonicalHash = writtenCanonicalHash
        self.writtenDigestAlgorithm = writtenDigestAlgorithm
        self.writeSucceeded = writeSucceeded
    }
}

public struct RestoreVehicleProfileSnapshot: Codable, Equatable, Sendable {
    public let vehicleKey: String
    public let existedBefore: Bool
    public let snapshotFileName: String?
    public var writtenDigest: String?
    public var writeSucceeded: Bool?

    public init(
        vehicleKey: String,
        existedBefore: Bool,
        snapshotFileName: String?,
        writtenDigest: String? = nil,
        writeSucceeded: Bool? = nil
    ) {
        self.vehicleKey = vehicleKey
        self.existedBefore = existedBefore
        self.snapshotFileName = snapshotFileName
        self.writtenDigest = writtenDigest
        self.writeSucceeded = writeSucceeded
    }
}

public enum BackupRestoreSyncBlockError: Error, Equatable, Sendable {
    case startupRecoveryIncomplete(reason: String)
    case activeRestoreTransactionInProgress
    case cloudSyncInProgress
    case startupRecoveryInProgress

    public var userFacingMessage: String {
        switch self {
        case .startupRecoveryIncomplete(let reason):
            return "存在未完成回滚的恢复事务，已暂停云同步与新恢复以保护数据安全：\(reason)"
        case .activeRestoreTransactionInProgress:
            return "备份恢复事务正在执行中，已暂时跳过并发操作以避免未提交数据泄漏"
        case .cloudSyncInProgress:
            return "云同步任务正在执行中，请等待同步完成后再执行备份恢复"
        case .startupRecoveryInProgress:
            return "正在执行中断恢复事务的清理与回滚，请稍后重试"
        }
    }
}

/// Lightweight bidirectional concurrency & recovery gate coordinating backup restore transactions,
/// startup/retry recovery, and cloud sync execution so uncommitted or failed-rollback state can
/// never propagate to cloud and cloud sync cannot race with restore mutations.
public final class BackupRestoreSyncGate: @unchecked Sendable {
    public static let shared = BackupRestoreSyncGate()

    private let lock = NSLock()
    private var activeTokens: Set<UUID> = []
    private var activeSyncTokens: Set<UUID> = []
    private var activeStartupRecoveryTokens: Set<UUID> = []
    private var startupRecoveryBlocked: Bool = false
    private var startupBlockReason: String? = nil

    public init() {}

    /// Acquires a cloud sync execution token (held for the entire duration of `syncNow` / `drainOutbox`).
    public func beginCloudSync() -> Result<UUID, BackupRestoreSyncBlockError> {
        lock.withLock {
            if startupRecoveryBlocked {
                return .failure(.startupRecoveryIncomplete(reason: startupBlockReason ?? "存在未完成回滚的恢复事务"))
            }
            if !activeTokens.isEmpty {
                return .failure(.activeRestoreTransactionInProgress)
            }
            if !activeStartupRecoveryTokens.isEmpty {
                return .failure(.startupRecoveryInProgress)
            }
            let token = UUID()
            activeSyncTokens.insert(token)
            return .success(token)
        }
    }

    public func endCloudSync(_ token: UUID) {
        lock.withLock {
            _ = activeSyncTokens.remove(token)
        }
    }

    /// Acquires an exclusive restore transaction token. Rejects if cloud sync is running,
    /// another restore/recovery is running, or an incomplete rollback is still pending.
    public func tryBeginActiveRestoreTransaction() -> Result<UUID, BackupRestoreSyncBlockError> {
        lock.withLock {
            if startupRecoveryBlocked {
                return .failure(.startupRecoveryIncomplete(reason: startupBlockReason ?? "存在未完成回滚的恢复事务"))
            }
            if !activeSyncTokens.isEmpty {
                return .failure(.cloudSyncInProgress)
            }
            if !activeTokens.isEmpty {
                return .failure(.activeRestoreTransactionInProgress)
            }
            if !activeStartupRecoveryTokens.isEmpty {
                return .failure(.startupRecoveryInProgress)
            }
            let token = UUID()
            activeTokens.insert(token)
            return .success(token)
        }
    }

    public func beginActiveRestoreTransaction() -> UUID {
        let token = UUID()
        lock.withLock {
            _ = activeTokens.insert(token)
        }
        return token
    }

    /// Atomically transitions into persistent blocked state (if `markIncompleteBlockReason != nil`)
    /// BEFORE releasing the active restore token, leaving zero race window.
    public func endActiveRestoreTransaction(_ token: UUID, markIncompleteBlockReason: String? = nil) {
        lock.withLock {
            if let reason = markIncompleteBlockReason {
                startupRecoveryBlocked = true
                startupBlockReason = reason
            }
            _ = activeTokens.remove(token)
        }
    }

    /// Acquires a startup/retry recovery token (allowed even when `startupRecoveryBlocked == true`).
    /// Rejects duplicate concurrent startup/retry recovery attempts.
    public func tryBeginStartupRecovery() -> Result<UUID, BackupRestoreSyncBlockError> {
        lock.withLock {
            if !activeSyncTokens.isEmpty {
                return .failure(.cloudSyncInProgress)
            }
            if !activeTokens.isEmpty {
                return .failure(.activeRestoreTransactionInProgress)
            }
            if !activeStartupRecoveryTokens.isEmpty {
                return .failure(.startupRecoveryInProgress)
            }
            let token = UUID()
            activeStartupRecoveryTokens.insert(token)
            return .success(token)
        }
    }

    /// Atomically updates persistent block state and releases the startup/retry recovery token.
    public func endStartupRecovery(_ token: UUID, setBlocked: Bool, reason: String?) {
        lock.withLock {
            startupRecoveryBlocked = setBlocked
            startupBlockReason = setBlocked ? (reason ?? "存在未完成回滚的恢复事务") : nil
            _ = activeStartupRecoveryTokens.remove(token)
        }
    }

    public func setStartupRecoveryBlocked(_ blocked: Bool, reason: String? = nil) {
        lock.withLock {
            startupRecoveryBlocked = blocked
            startupBlockReason = blocked ? (reason ?? "存在未完成回滚的恢复事务") : nil
        }
    }

    public func isStartupRecoveryBlocked() -> Bool {
        lock.withLock { startupRecoveryBlocked }
    }

    public func startupRecoveryBlockReason() -> String? {
        lock.withLock { startupBlockReason }
    }

    public func hasActiveRestoreTransaction() -> Bool {
        lock.withLock { !activeTokens.isEmpty }
    }

    public func hasActiveCloudSync() -> Bool {
        lock.withLock { !activeSyncTokens.isEmpty }
    }

    public func canRunCloudSync() -> Result<Void, BackupRestoreSyncBlockError> {
        lock.withLock {
            if startupRecoveryBlocked {
                return .failure(.startupRecoveryIncomplete(reason: startupBlockReason ?? "存在未完成回滚的恢复事务"))
            }
            if !activeTokens.isEmpty {
                return .failure(.activeRestoreTransactionInProgress)
            }
            if !activeStartupRecoveryTokens.isEmpty {
                return .failure(.startupRecoveryInProgress)
            }
            return .success(())
        }
    }
}

public struct RestoreTransactionManifest: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 2

    public let schemaVersion: Int
    public let txId: String
    public var phase: RestoreTransactionPhase
    public let createdAt: TimeInterval
    public var updatedAt: TimeInterval
    public var lastError: String?
    /// Pre-allocated deterministic target IDs for `.importAsNewCopy` items so crash recovery knows what to delete.
    public var copyTripIdBySourceId: [String: String]
    /// Pre-allocated deterministic target IDs for `.restoreIgnoringLocalDeletion` items so original tombstones stay intact.
    public var restoredDeletedTripIdBySourceId: [String: String]
    /// Every trip ID scheduled to be created or overwritten by this transaction.
    public var plannedTripIds: [String]
    /// Pre-mutation snapshots of trips (distinguishing absent vs present).
    public var tripSnapshots: [String: RestoreTripSnapshotEntry]
    /// Pre-mutation snapshots of sidecars (distinguishing absent vs present).
    public var sidecarSnapshots: [String: RestoreSidecarSnapshot]
    /// Pre-mutation snapshots of manual markers (distinguishing absent vs present).
    public var markerSnapshots: [String: RestoreMarkerSnapshot]
    /// Pre-mutation snapshots of deletion tombstones (distinguishing absent vs present, with raw bytes).
    public var tombstoneSnapshots: [String: RestoreTombstoneSnapshot]
    /// Pre-mutation snapshots of standalone vehicle profiles (distinguishing absent vs present).
    public var vehicleProfileSnapshots: [String: RestoreVehicleProfileSnapshot]

    public init(
        schemaVersion: Int = RestoreTransactionManifest.currentSchemaVersion,
        txId: String,
        phase: RestoreTransactionPhase = .preparing,
        createdAt: TimeInterval = Date().timeIntervalSince1970,
        updatedAt: TimeInterval = Date().timeIntervalSince1970,
        lastError: String? = nil,
        copyTripIdBySourceId: [String: String] = [:],
        restoredDeletedTripIdBySourceId: [String: String] = [:],
        plannedTripIds: [String] = [],
        tripSnapshots: [String: RestoreTripSnapshotEntry] = [:],
        sidecarSnapshots: [String: RestoreSidecarSnapshot] = [:],
        markerSnapshots: [String: RestoreMarkerSnapshot] = [:],
        tombstoneSnapshots: [String: RestoreTombstoneSnapshot] = [:],
        vehicleProfileSnapshots: [String: RestoreVehicleProfileSnapshot] = [:]
    ) {
        self.schemaVersion = schemaVersion
        self.txId = txId
        self.phase = phase
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.lastError = lastError
        self.copyTripIdBySourceId = copyTripIdBySourceId
        self.restoredDeletedTripIdBySourceId = restoredDeletedTripIdBySourceId
        self.plannedTripIds = plannedTripIds
        self.tripSnapshots = tripSnapshots
        self.sidecarSnapshots = sidecarSnapshots
        self.markerSnapshots = markerSnapshots
        self.tombstoneSnapshots = tombstoneSnapshots
        self.vehicleProfileSnapshots = vehicleProfileSnapshots
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, txId, phase, createdAt, updatedAt, lastError
        case copyTripIdBySourceId, restoredDeletedTripIdBySourceId, plannedTripIds
        case tripSnapshots, sidecarSnapshots, markerSnapshots, tombstoneSnapshots, vehicleProfileSnapshots
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = try c.decode(Int.self, forKey: .schemaVersion)
        self.txId = try c.decode(String.self, forKey: .txId)
        self.phase = try c.decode(RestoreTransactionPhase.self, forKey: .phase)
        self.createdAt = try c.decode(TimeInterval.self, forKey: .createdAt)
        self.updatedAt = try c.decode(TimeInterval.self, forKey: .updatedAt)
        self.lastError = try c.decodeIfPresent(String.self, forKey: .lastError)
        self.copyTripIdBySourceId = try c.decodeIfPresent([String: String].self, forKey: .copyTripIdBySourceId) ?? [:]
        self.restoredDeletedTripIdBySourceId = try c.decodeIfPresent([String: String].self, forKey: .restoredDeletedTripIdBySourceId) ?? [:]
        self.plannedTripIds = try c.decodeIfPresent([String].self, forKey: .plannedTripIds) ?? []
        self.tripSnapshots = try c.decodeIfPresent([String: RestoreTripSnapshotEntry].self, forKey: .tripSnapshots) ?? [:]
        self.sidecarSnapshots = try c.decodeIfPresent([String: RestoreSidecarSnapshot].self, forKey: .sidecarSnapshots) ?? [:]
        self.markerSnapshots = try c.decodeIfPresent([String: RestoreMarkerSnapshot].self, forKey: .markerSnapshots) ?? [:]
        self.tombstoneSnapshots = try c.decodeIfPresent([String: RestoreTombstoneSnapshot].self, forKey: .tombstoneSnapshots) ?? [:]
        self.vehicleProfileSnapshots = try c.decodeIfPresent([String: RestoreVehicleProfileSnapshot].self, forKey: .vehicleProfileSnapshots) ?? [:]
    }
}

public struct RestoreStartupRecoveryReport: Equatable, Sendable {
    public let recoveredTxIds: [String]
    /// Uncommitted transactions whose rollback did not finish — MUST block cloud sync until recovered.
    public let blockingIncompleteTxIds: [String]
    /// Already-committed/rolled-back transactions whose directory cleanup failed — harmless, does NOT block cloud sync.
    public let committedCleanupPendingTxIds: [String]
    /// Backward-compatible alias equal to `blockingIncompleteTxIds`.
    public let incompleteTxIds: [String]
    public let errors: [String]

    public init(
        recoveredTxIds: [String] = [],
        blockingIncompleteTxIds: [String] = [],
        committedCleanupPendingTxIds: [String] = [],
        errors: [String] = []
    ) {
        self.recoveredTxIds = recoveredTxIds
        self.blockingIncompleteTxIds = blockingIncompleteTxIds
        self.committedCleanupPendingTxIds = committedCleanupPendingTxIds
        self.incompleteTxIds = blockingIncompleteTxIds
        self.errors = errors
    }

    public init(
        recoveredTxIds: [String] = [],
        incompleteTxIds: [String],
        committedCleanupPendingTxIds: [String] = [],
        errors: [String] = []
    ) {
        self.recoveredTxIds = recoveredTxIds
        self.blockingIncompleteTxIds = incompleteTxIds
        self.committedCleanupPendingTxIds = committedCleanupPendingTxIds
        self.incompleteTxIds = incompleteTxIds
        self.errors = errors
    }
}

/// Optional fault/crash injection hooks for deterministic transaction recovery testing.
public struct BackupRestoreFaultInjector: Sendable {
    public var onBeforeTripSave: (@Sendable (_ tripId: String, _ isOverwrite: Bool) throws -> Void)?
    public var onBeforeAtomicSave: (@Sendable (_ tripId: String) -> Void)?
    public var onAfterTripSaveBeforeCommit: (@Sendable (_ tripId: String, _ index: Int) throws -> Void)?
    public var onBeforeSidecarSave: (@Sendable (_ tripId: String) throws -> Void)?
    public var onBeforeVehicleProfileSave: (@Sendable (_ vehicleKey: String) throws -> Void)?
    public var onBeforeCommitManifestWrite: (@Sendable () throws -> Void)?
    public var onCommittedDirCleanup: (@Sendable () throws -> Void)?
    public var onRollbackDeleteMarker: (@Sendable (_ markerId: String) throws -> Void)?
    public var onSimulateCrashAfterItemIndex: Int?
    public var onSimulateCrashBeforeFirstItem: Bool
    public var onSimulateCrashAfterVehicleProfileSave: Bool

    public init(
        onBeforeTripSave: (@Sendable (_ tripId: String, _ isOverwrite: Bool) throws -> Void)? = nil,
        onBeforeAtomicSave: (@Sendable (_ tripId: String) -> Void)? = nil,
        onAfterTripSaveBeforeCommit: (@Sendable (_ tripId: String, _ index: Int) throws -> Void)? = nil,
        onBeforeSidecarSave: (@Sendable (_ tripId: String) throws -> Void)? = nil,
        onBeforeVehicleProfileSave: (@Sendable (_ vehicleKey: String) throws -> Void)? = nil,
        onBeforeCommitManifestWrite: (@Sendable () throws -> Void)? = nil,
        onCommittedDirCleanup: (@Sendable () throws -> Void)? = nil,
        onRollbackDeleteMarker: (@Sendable (_ markerId: String) throws -> Void)? = nil,
        onSimulateCrashAfterItemIndex: Int? = nil,
        onSimulateCrashBeforeFirstItem: Bool = false,
        onSimulateCrashAfterVehicleProfileSave: Bool = false
    ) {
        self.onBeforeTripSave = onBeforeTripSave
        self.onBeforeAtomicSave = onBeforeAtomicSave
        self.onAfterTripSaveBeforeCommit = onAfterTripSaveBeforeCommit
        self.onBeforeSidecarSave = onBeforeSidecarSave
        self.onBeforeVehicleProfileSave = onBeforeVehicleProfileSave
        self.onBeforeCommitManifestWrite = onBeforeCommitManifestWrite
        self.onCommittedDirCleanup = onCommittedDirCleanup
        self.onRollbackDeleteMarker = onRollbackDeleteMarker
        self.onSimulateCrashAfterItemIndex = onSimulateCrashAfterItemIndex
        self.onSimulateCrashBeforeFirstItem = onSimulateCrashBeforeFirstItem
        self.onSimulateCrashAfterVehicleProfileSave = onSimulateCrashAfterVehicleProfileSave
    }
}

/// Internal sentinel error thrown by `onSimulateCrashAfterItemIndex` so the process leaves
/// `RestoreTransactions/<txId>/` intact without running inline rollback (simulating a hard kill).
private struct SimulatedProcessCrashError: Error {}

// MARK: - Preview & Restore Models

public enum BackupPreviewCategory: String, Codable, Equatable, Sendable {
    case newItem = "new"
    case exactDuplicate = "exact_duplicate"
    case idConflict = "id_conflict"
    case suspectedDuplicate = "suspected_duplicate"
    case deletedLocally = "deleted_locally"
    case corruptedOrUnsupported = "corrupted_or_unsupported"
}

public struct BackupLocalItemSnapshot: Equatable, Sendable {
    public let tripId: String
    public let existed: Bool
    public let canonicalHash: String?
    public let updatedAt: TimeInterval?
    public let hasTombstone: Bool

    public init(
        tripId: String,
        existed: Bool,
        canonicalHash: String?,
        updatedAt: TimeInterval?,
        hasTombstone: Bool
    ) {
        self.tripId = tripId
        self.existed = existed
        self.canonicalHash = canonicalHash
        self.updatedAt = updatedAt
        self.hasTombstone = hasTombstone
    }
}

public struct BackupItemComparisonDiff: Equatable, Sendable {
    public let localTripId: String
    public let localStartedAt: TimeInterval
    public let backupStartedAt: TimeInterval
    public let localDistanceMeters: Double
    public let backupDistanceMeters: Double
    public let localDurationSec: TimeInterval
    public let backupDurationSec: TimeInterval
    public let localTrackPointCount: Int
    public let backupTrackPointCount: Int
    public let localUpdatedAt: TimeInterval?
    public let backupUpdatedAt: TimeInterval?
    public let localCanonicalHash: String
    public let backupCanonicalHash: String
    public let localNote: String?
    public let backupNote: String?
    public let localTags: [String]
    public let backupTags: [String]
    public let localVehicleProfileSummary: String?
    public let backupVehicleProfileSummary: String?
    public let localMarkerCount: Int
    public let backupMarkerCount: Int
    public let diffSummary: [String]
}

public struct BackupPreviewItem: Equatable, Sendable, Identifiable {
    public let id: String
    public let indexInBackup: Int
    public let category: BackupPreviewCategory
    public let trip: RecordedTrip?
    public let estimatedBytes: Int
    public let reason: String?
    public let comparisonDiff: BackupItemComparisonDiff?
    public let sidecar: RideTripSidecarMetadata?
    public let manualMarkers: [TripManualMarker]

    public init(
        id: String,
        indexInBackup: Int,
        category: BackupPreviewCategory,
        trip: RecordedTrip? = nil,
        estimatedBytes: Int = 0,
        reason: String? = nil,
        comparisonDiff: BackupItemComparisonDiff? = nil,
        sidecar: RideTripSidecarMetadata? = nil,
        manualMarkers: [TripManualMarker] = []
    ) {
        self.id = id
        self.indexInBackup = indexInBackup
        self.category = category
        self.trip = trip
        self.estimatedBytes = estimatedBytes
        self.reason = reason
        self.comparisonDiff = comparisonDiff
        self.sidecar = sidecar
        self.manualMarkers = manualMarkers
    }
}

public struct BackupRestorePreviewReport: Equatable, Sendable {
    public let detectedFormat: String
    public let bundleVersion: Int?
    public let exportedAt: TimeInterval?
    public let sourcePlatform: String?
    public let isVersionSupported: Bool
    public let totalTripCount: Int
    public let dateRangeStart: TimeInterval?
    public let dateRangeEnd: TimeInterval?
    public let totalDistanceMeters: Double
    public let newItems: [BackupPreviewItem]
    public let exactDuplicateItems: [BackupPreviewItem]
    public let idConflictItems: [BackupPreviewItem]
    public let suspectedDuplicateItems: [BackupPreviewItem]
    public let deletedLocallyItems: [BackupPreviewItem]
    public let corruptedOrUnsupportedItems: [BackupPreviewItem]
    public let estimatedAdditionalStorageBytes: Int
    public let deletedSessionIdsInBackup: [String]
    public let sidecarsInBackup: [String: RideTripSidecarMetadata]
    public let manualMarkersInBackup: [TripManualMarker]
    public let vehicleProfilesInBackup: [String: String]
    public let associatedDataWarnings: [String]
    public let localStoreRevision: String
    public let localSnapshotsByTripId: [String: BackupLocalItemSnapshot]

    public init(
        detectedFormat: String,
        bundleVersion: Int?,
        exportedAt: TimeInterval?,
        sourcePlatform: String?,
        isVersionSupported: Bool,
        totalTripCount: Int,
        dateRangeStart: TimeInterval?,
        dateRangeEnd: TimeInterval?,
        totalDistanceMeters: Double,
        newItems: [BackupPreviewItem],
        exactDuplicateItems: [BackupPreviewItem],
        idConflictItems: [BackupPreviewItem],
        suspectedDuplicateItems: [BackupPreviewItem],
        deletedLocallyItems: [BackupPreviewItem],
        corruptedOrUnsupportedItems: [BackupPreviewItem],
        estimatedAdditionalStorageBytes: Int,
        deletedSessionIdsInBackup: [String],
        sidecarsInBackup: [String: RideTripSidecarMetadata],
        manualMarkersInBackup: [TripManualMarker],
        vehicleProfilesInBackup: [String: String] = [:],
        associatedDataWarnings: [String] = [],
        localStoreRevision: String = "",
        localSnapshotsByTripId: [String: BackupLocalItemSnapshot] = [:]
    ) {
        self.detectedFormat = detectedFormat
        self.bundleVersion = bundleVersion
        self.exportedAt = exportedAt
        self.sourcePlatform = sourcePlatform
        self.isVersionSupported = isVersionSupported
        self.totalTripCount = totalTripCount
        self.dateRangeStart = dateRangeStart
        self.dateRangeEnd = dateRangeEnd
        self.totalDistanceMeters = totalDistanceMeters
        self.newItems = newItems
        self.exactDuplicateItems = exactDuplicateItems
        self.idConflictItems = idConflictItems
        self.suspectedDuplicateItems = suspectedDuplicateItems
        self.deletedLocallyItems = deletedLocallyItems
        self.corruptedOrUnsupportedItems = corruptedOrUnsupportedItems
        self.estimatedAdditionalStorageBytes = estimatedAdditionalStorageBytes
        self.deletedSessionIdsInBackup = deletedSessionIdsInBackup
        self.sidecarsInBackup = sidecarsInBackup
        self.manualMarkersInBackup = manualMarkersInBackup
        self.vehicleProfilesInBackup = vehicleProfilesInBackup
        self.associatedDataWarnings = associatedDataWarnings
        self.localStoreRevision = localStoreRevision
        self.localSnapshotsByTripId = localSnapshotsByTripId
    }

    public var allItems: [BackupPreviewItem] {
        newItems
            + exactDuplicateItems
            + idConflictItems
            + suspectedDuplicateItems
            + deletedLocallyItems
            + corruptedOrUnsupportedItems
    }
}

public enum BackupConflictDecision: String, Codable, Equatable, Sendable {
    case skip = "skip"
    /// Strict insert-only decision (default for `.newItem`). Never silently overwrites if local state changed after preview.
    case importAsNewOnly = "import_as_new_only"
    case overwriteLocal = "overwrite_local"
    case importAsNewCopy = "import_as_new_copy"
    case restoreIgnoringLocalDeletion = "restore_ignoring_local_deletion"
}

public struct BackupRestorePlan: Equatable, Sendable {
    public var decisionsByTripId: [String: BackupConflictDecision]
    public var importDeletedTombstones: Bool
    /// Safe default `false`: preserves existing local custom vehicle display names when the same vehicleKey differs.
    public var overwriteExistingVehicleProfiles: Bool

    public init(
        decisionsByTripId: [String: BackupConflictDecision] = [:],
        importDeletedTombstones: Bool = true,
        overwriteExistingVehicleProfiles: Bool = false
    ) {
        self.decisionsByTripId = decisionsByTripId
        self.importDeletedTombstones = importDeletedTombstones
        self.overwriteExistingVehicleProfiles = overwriteExistingVehicleProfiles
    }

    public static let defaultSafe = BackupRestorePlan()
}

public struct BackupRestoreProgress: Equatable, Sendable {
    public let completedItems: Int
    public let totalItems: Int
    public let currentTripId: String?

    public var fractionCompleted: Double {
        guard totalItems > 0 else { return 1.0 }
        return min(1.0, max(0.0, Double(completedItems) / Double(totalItems)))
    }
}

public enum BackupRestoreItemOutcomeStatus: String, Codable, Equatable, Sendable {
    case importedNew = "imported_new"
    case overwrittenLocal = "overwritten_local"
    case importedAsCopy = "imported_as_copy"
    case restoredDeleted = "restored_deleted"
    case skippedDuplicate = "skipped_duplicate"
    case skippedConflict = "skipped_conflict"
    case skippedDeleted = "skipped_deleted"
    case skippedCorrupted = "skipped_corrupted"
    case failed = "failed"
    case rolledBack = "rolled_back"
}

public struct BackupRestoreItemOutcome: Equatable, Sendable {
    public let sourceTripId: String
    public let persistedTripId: String?
    public let status: BackupRestoreItemOutcomeStatus
    public let message: String?

    public init(
        sourceTripId: String,
        persistedTripId: String?,
        status: BackupRestoreItemOutcomeStatus,
        message: String?
    ) {
        self.sourceTripId = sourceTripId
        self.persistedTripId = persistedTripId
        self.status = status
        self.message = message
    }
}

public struct BackupRestoreExecutionReport: Equatable, Sendable {
    public let importedCount: Int
    public let overwrittenCount: Int
    public let importedAsCopyCount: Int
    public let skippedDuplicateCount: Int
    public let skippedConflictCount: Int
    public let skippedDeletedCount: Int
    public let failedCount: Int
    public let importedIds: [String]
    public let itemOutcomes: [BackupRestoreItemOutcome]
    public let errors: [String]
    public let rolledBack: Bool
    public let rollbackIncomplete: Bool
    public let committedDirCleanupPending: Bool
    public let restoredVehicleProfileCount: Int
    public let txId: String?

    public init(
        importedCount: Int,
        overwrittenCount: Int,
        importedAsCopyCount: Int,
        skippedDuplicateCount: Int,
        skippedConflictCount: Int,
        skippedDeletedCount: Int,
        failedCount: Int,
        importedIds: [String],
        itemOutcomes: [BackupRestoreItemOutcome],
        errors: [String],
        rolledBack: Bool,
        rollbackIncomplete: Bool = false,
        committedDirCleanupPending: Bool = false,
        restoredVehicleProfileCount: Int = 0,
        txId: String? = nil
    ) {
        self.importedCount = importedCount
        self.overwrittenCount = overwrittenCount
        self.importedAsCopyCount = importedAsCopyCount
        self.skippedDuplicateCount = skippedDuplicateCount
        self.skippedConflictCount = skippedConflictCount
        self.skippedDeletedCount = skippedDeletedCount
        self.failedCount = failedCount
        self.importedIds = importedIds
        self.itemOutcomes = itemOutcomes
        self.errors = errors
        self.rolledBack = rolledBack
        self.rollbackIncomplete = rollbackIncomplete
        self.committedDirCleanupPending = committedDirCleanupPending
        self.restoredVehicleProfileCount = restoredVehicleProfileCount
        self.txId = txId
    }
}

// MARK: - Preview & Transactional Restore Engine

/// Read-only backup inspection + crash-recoverable transactional restore engine.
/// - `inspectBackup` performs ZERO writes and ZERO mutations across all stores.
/// - `executeRestore` serializes under `executionLock`, creates a persistent transaction manifest
///   before the FIRST mutation (even for pure-add restores), re-validates local snapshots inside
///   the critical section (no TOCTOU), and rolls back trips/sidecars/markers/tombstones cleanly.
/// - `performStartupRecovery` recovers any `preparing`, `applying`, `rollingBack`, or
///   `rollbackIncomplete` transactions left behind by an interrupted process.
public enum BackupRestorePreviewEngine {
    /// Serial mutex protecting restore execution and startup recovery against concurrent invocations.
    private static let executionLock = NSLock()

    private static let txRootFolderName = "RestoreTransactions"
    private static let originalsFolderName = "Originals"
    private static let sidecarsFolderName = "Sidecars"
    private static let markersFolderName = "Markers"
    private static let tombstonesFolderName = "Tombstones"
    private static let vehicleProfilesFolderName = "VehicleProfiles"
    private static let manifestFileName = "manifest.json"

    // MARK: - Unified Extended Backup Export (P1-04 / P2-01)

    /// Exports an extended backup bundle (still readable by legacy `TripBackupBundle` v1 decoders).
    /// Throws immediately if any provided associated store (`sidecarStore`, `manualMarkerStore`,
    /// `vehicleProfileStore`) or tombstone store is corrupted or unreadable (never silently omits associated data).
    /// Custom privacy zones and parking locations are strictly excluded.
    public static func exportExtendedBackupBundleJSON(
        from store: TripRecorderStore,
        sidecarStore: RideTripSidecarStore? = nil,
        manualMarkerStore: TripManualMarkerStore? = nil,
        vehicleProfileStore: VehicleProfileRegistryStore? = nil,
        vehicleProfiles: [String: String]? = nil,
        includeTombstones: Bool = true,
        sourcePlatform: String = "ios",
        exportedAt: TimeInterval = Date().timeIntervalSince1970,
        bundleVersion: Int = ExtendedTripBackupBundle.maxSupportedBundleVersion
    ) throws -> Data {
        let trips = store.loadAll()
        let tripIds = Set(trips.map(\.id))
        let tombstones: [String]
        if includeTombstones {
            switch TripFolderSyncEngine.readTombstonesOutcome(in: store.directoryURL, fileSystem: store.underlyingFileSystem) {
            case .loaded(let set):
                tombstones = Array(set).sorted()
            case .ioFailure(let err):
                throw err
            }
        } else {
            tombstones = []
        }

        let sidecars: [String: RideTripSidecarMetadata]?
        if let scStore = sidecarStore {
            let all = try scStore.allMetadataThrowing()
            var filtered: [String: RideTripSidecarMetadata] = [:]
            for (k, v) in all where tripIds.contains(k) {
                filtered[k] = v
            }
            sidecars = filtered.isEmpty ? nil : filtered
        } else {
            sidecars = nil
        }

        let markers: [TripManualMarker]?
        if let mkStore = manualMarkerStore {
            let exported = try mkStore.exportBundleThrowing(forTripIds: tripIds).markers
            markers = exported.isEmpty ? nil : exported
        } else {
            markers = nil
        }

        var mergedProfiles: [String: String] = [:]
        var normalizedToExportKey: [String: String] = [:]
        if let vpStore = vehicleProfileStore {
            let stored = try vpStore.loadAllThrowing()
            for (k, rec) in stored {
                let normKey = VehicleProfileRegistryStore.normalizeKey(k)
                let cleanName = rec.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
                if !normKey.isEmpty && !cleanName.isEmpty {
                    mergedProfiles[normKey] = cleanName
                    normalizedToExportKey[normKey] = normKey
                }
            }
        }
        if let vehicleProfiles {
            for (k, v) in vehicleProfiles {
                let trimmedKey = k.trimmingCharacters(in: .whitespacesAndNewlines)
                let normKey = VehicleProfileRegistryStore.normalizeKey(trimmedKey)
                let cleanName = v.trimmingCharacters(in: .whitespacesAndNewlines)
                if !normKey.isEmpty && !cleanName.isEmpty {
                    if let prevKey = normalizedToExportKey[normKey], prevKey != trimmedKey {
                        mergedProfiles.removeValue(forKey: prevKey)
                    }
                    mergedProfiles[trimmedKey] = cleanName
                    normalizedToExportKey[normKey] = trimmedKey
                }
            }
        }
        let cleanProfiles: [String: String]? = mergedProfiles.isEmpty ? nil : mergedProfiles

        let bundle = ExtendedTripBackupBundle(
            bundleVersion: max(1, min(bundleVersion, ExtendedTripBackupBundle.maxSupportedBundleVersion)),
            exportedAt: exportedAt,
            sourcePlatform: sourcePlatform,
            trips: trips,
            deletedSessionIds: tombstones,
            sidecars: sidecars,
            manualMarkers: markers,
            vehicleProfiles: cleanProfiles
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(bundle)
    }

    // MARK: - Read-Only Inspection

    private enum ImportReadError: LocalizedError {
        case tooLarge
        case changed

        var errorDescription: String? {
            switch self {
            case .tooLarge: return "导入文件超过 128 MiB 上限，请分批导入。"
            case .changed: return "读取期间文件大小发生变化，请重新选择文件。"
            }
        }
    }

    public static func readImportFile(
        from url: URL,
        fileSystem: TripFileSystem = DefaultTripFileSystem()
    ) throws -> Data {
        let limit = 128 * 1024 * 1024
        guard fileSystem is DefaultTripFileSystem else {
            let data = try fileSystem.readData(from: url)
            guard data.count <= limit else { throw ImportReadError.tooLarge }
            return data
        }

        // Size and read the same open file, never an unbounded read after a path check.
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let size = try handle.seekToEnd()
        guard size <= UInt64(limit) else { throw ImportReadError.tooLarge }
        try handle.seek(toOffset: 0)
        let expected = Int(size)
        var data = try handle.read(upToCount: expected + 1) ?? Data()
        while data.count < expected {
            guard let chunk = try handle.read(upToCount: expected - data.count + 1),
                  !chunk.isEmpty else { throw ImportReadError.changed }
            data.append(chunk)
        }
        guard data.count == expected, try handle.seekToEnd() == size else {
            throw ImportReadError.changed
        }
        return data
    }

    public static func inspectBackup(
        fileURL: URL,
        against store: TripRecorderStore,
        sidecarStore: RideTripSidecarStore? = nil,
        manualMarkerStore: TripManualMarkerStore? = nil,
        outboxStore: TripSyncOutboxStore? = nil,
        activeSyncScopeId: String? = nil,
        fileSystem: TripFileSystem = DefaultTripFileSystem()
    ) -> BackupRestorePreviewReport {
        do {
            let data = try readImportFile(from: fileURL, fileSystem: fileSystem)
            return inspectBackup(
                data: data,
                fileName: fileURL.lastPathComponent,
                against: store,
                sidecarStore: sidecarStore,
                manualMarkerStore: manualMarkerStore,
                outboxStore: outboxStore,
                activeSyncScopeId: activeSyncScopeId
            )
        } catch {
            return emptyCorruptedReport(
                format: "unknown",
                reason: "无法读取备份文件：\(error.localizedDescription)"
            )
        }
    }

    public static func inspectBackup(
        data: Data,
        fileName: String? = nil,
        against store: TripRecorderStore,
        sidecarStore: RideTripSidecarStore? = nil,
        manualMarkerStore: TripManualMarkerStore? = nil,
        outboxStore: TripSyncOutboxStore? = nil,
        activeSyncScopeId: String? = nil
    ) -> BackupRestorePreviewReport {
        guard !data.isEmpty else {
            return emptyCorruptedReport(format: "unknown", reason: "备份文件为空（0 字节）")
        }

        let parsed = parseBackupData(data: data, fileName: fileName)
        let localTrips = store.loadAll()
        var localById: [String: RecordedTrip] = Dictionary(minimumCapacity: localTrips.count)
        var localHashById: [String: String] = Dictionary(minimumCapacity: localTrips.count)
        for t in localTrips {
            localById[t.id] = t
            localHashById[t.id] = TripRecorderStore.localPersistenceDigestHex(t)
        }

        // Read local & active-scope tombstones strictly read-only (Fail-Closed on I/O or corruption errors).
        var deletedIds = Set<String>()
        var localReadFailures: [String] = []
        switch TripFolderSyncEngine.readTombstonesOutcome(
            in: store.directoryURL,
            fileSystem: store.underlyingFileSystem
        ) {
        case .loaded(let set):
            deletedIds.formUnion(set)
        case .ioFailure(let err):
            localReadFailures.append("本地删除标记读取失败：\(err.userFacingMessage)")
        }
        if let scopeId = activeSyncScopeId, !scopeId.isEmpty {
            let outbox = outboxStore ?? TripSyncOutboxStore(
                storageDirectory: store.directoryURL,
                fileSystem: store.underlyingFileSystem
            )
            switch outbox.pendingDeletionRecordsOutcome(scopeId: scopeId) {
            case .loaded(let recs):
                deletedIds.formUnion(recs.map(\.sessionId))
            case .ioFailure(let err):
                localReadFailures.append("同步待删除队列读取失败：\(err.userFacingMessage)")
            }
            switch outbox.confirmedDeletionsOutcome(scopeId: scopeId) {
            case .loaded(let confirmed):
                deletedIds.formUnion(confirmed)
            case .ioFailure(let err):
                localReadFailures.append("已确认删除记录读取失败：\(err.userFacingMessage)")
            }
        }

        let localRevision = computeLocalStoreRevision(localHashById: localHashById, deletedIds: deletedIds)
        var localSnapshots: [String: BackupLocalItemSnapshot] = [:]

        let localSidecars = sidecarStore?.allMetadata() ?? [:]
        var backupMarkersByTripId: [String: [TripManualMarker]] = [:]
        for marker in parsed.manualMarkers {
            if let tid = marker.tripId, !tid.isEmpty {
                backupMarkersByTripId[tid, default: []].append(marker)
            }
        }

        var newItems: [BackupPreviewItem] = []
        var exactDuplicates: [BackupPreviewItem] = []
        var idConflicts: [BackupPreviewItem] = []
        var suspectedDuplicates: [BackupPreviewItem] = []
        var deletedLocally: [BackupPreviewItem] = []
        var corruptedItems: [BackupPreviewItem] = []

        var minStart: TimeInterval?
        var maxEnd: TimeInterval?
        var totalDistanceMeters = 0.0
        var estimatedAdditionalBytes = 0

        for entry in parsed.entries {
            if !parsed.isVersionSupported {
                corruptedItems.append(
                    BackupPreviewItem(
                        id: entry.trip?.id ?? entry.rawId ?? "unsupported-\(entry.index)",
                        indexInBackup: entry.index,
                        category: .corruptedOrUnsupported,
                        trip: entry.trip,
                        estimatedBytes: entry.estimatedBytes,
                        reason: entry.errorReason ?? "不支持的备份版本 v\(parsed.bundleVersion ?? -1)（当前最高支持 v\(ExtendedTripBackupBundle.maxSupportedBundleVersion)）"
                    )
                )
                continue
            }

            if let errReason = entry.errorReason {
                corruptedItems.append(
                    BackupPreviewItem(
                        id: entry.rawId ?? "corrupted-\(entry.index)",
                        indexInBackup: entry.index,
                        category: .corruptedOrUnsupported,
                        trip: nil,
                        estimatedBytes: entry.estimatedBytes,
                        reason: errReason
                    )
                )
                continue
            }

            guard let trip = entry.trip, TripRecorderStore.isValidRecordedTrip(trip) else {
                corruptedItems.append(
                    BackupPreviewItem(
                        id: entry.rawId ?? "corrupted-\(entry.index)",
                        indexInBackup: entry.index,
                        category: .corruptedOrUnsupported,
                        trip: nil,
                        estimatedBytes: entry.estimatedBytes,
                        reason: "行程记录字段缺失或数据损坏"
                    )
                )
                continue
            }

            minStart = minStart.map { min($0, trip.summary.startedAt) } ?? trip.summary.startedAt
            maxEnd = maxEnd.map { max($0, trip.summary.endedAt) } ?? trip.summary.endedAt
            totalDistanceMeters += max(0.0, trip.summary.distanceKm * 1000.0)

            let backupSidecar = parsed.sidecars[trip.id]
            let backupMarkers = backupMarkersByTripId[trip.id] ?? []

            // Fail-Closed: if tombstones/outbox could not be verified, refuse to classify as safe/new.
            if !localReadFailures.isEmpty {
                corruptedItems.append(
                    BackupPreviewItem(
                        id: trip.id,
                        indexInBackup: entry.index,
                        category: .corruptedOrUnsupported,
                        trip: trip,
                        estimatedBytes: entry.estimatedBytes,
                        reason: "本地删除状态读取失败，已阻止恢复以防复活：\(localReadFailures.joined(separator: "；"))",
                        sidecar: backupSidecar,
                        manualMarkers: backupMarkers
                    )
                )
                continue
            }

            var localTrip = localById[trip.id]
            // Legacy v1 GPX & CSV compatibility: match existing legacy-ID record only when full trajectory matches.
            if localTrip == nil, parsed.detectedFormat == "gpx",
               let legacyId = GPXDeterministicFingerprint.legacyV1SessionId(from: trip.trackPoints),
               legacyId != trip.id,
               let legacyTrip = localById[legacyId],
               GPXDeterministicFingerprint.matchesSameTrajectory(trip, legacyTrip) {
                exactDuplicates.append(
                    BackupPreviewItem(
                        id: trip.id,
                        indexInBackup: entry.index,
                        category: .exactDuplicate,
                        trip: trip,
                        estimatedBytes: entry.estimatedBytes,
                        reason: "与本地旧版 GPX 记录轨迹完全一致",
                        sidecar: backupSidecar,
                        manualMarkers: backupMarkers
                    )
                )
                continue
            }
            if localTrip == nil, parsed.detectedFormat == "csv",
               let legacyGpxId = GPXDeterministicFingerprint.legacyV1SessionId(from: trip.trackPoints) {
                let segCount = max(1, trip.segments?.count ?? 1)
                let legacyCsvId = "csv-\(GPXDeterministicFingerprint.fnv1a64Hex("\(legacyGpxId)|\(segCount)"))"
                if legacyCsvId != trip.id,
                   let legacyTrip = localById[legacyCsvId],
                   max(1, legacyTrip.segments?.count ?? 1) == segCount,
                   GPXDeterministicFingerprint.matchesSameTrajectory(trip, legacyTrip) {
                    exactDuplicates.append(
                        BackupPreviewItem(
                            id: trip.id,
                            indexInBackup: entry.index,
                            category: .exactDuplicate,
                            trip: trip,
                            estimatedBytes: entry.estimatedBytes,
                            reason: "与本地旧版 CSV 记录轨迹完全一致",
                            sidecar: backupSidecar,
                            manualMarkers: backupMarkers
                        )
                    )
                    continue
                }
            }
            // Fail-Closed: `loadAll()` skips corrupted or unreadable formal trip files; explicitly probe disk.
            if localTrip == nil {
                switch store.findValidFormalTrip(sessionId: trip.id) {
                case .valid(let found):
                    localTrip = found
                    localById[trip.id] = found
                    localHashById[trip.id] = TripRecorderStore.localPersistenceDigestHex(found)
                case .notFound:
                    break
                case .corrupted(let reason):
                    corruptedItems.append(
                        BackupPreviewItem(
                            id: trip.id,
                            indexInBackup: entry.index,
                            category: .corruptedOrUnsupported,
                            trip: trip,
                            estimatedBytes: entry.estimatedBytes,
                            reason: "本地同 ID 行程文件已损坏，禁止默认覆盖：\(reason)",
                            sidecar: backupSidecar,
                            manualMarkers: backupMarkers
                        )
                    )
                    continue
                case .ioFailure(let ioErr):
                    corruptedItems.append(
                        BackupPreviewItem(
                            id: trip.id,
                            indexInBackup: entry.index,
                            category: .corruptedOrUnsupported,
                            trip: trip,
                            estimatedBytes: entry.estimatedBytes,
                            reason: "读取本地行程状态失败，禁止默认覆盖：\(ioErr.userFacingMessage)",
                            sidecar: backupSidecar,
                            manualMarkers: backupMarkers
                        )
                    )
                    continue
                }
            }

            let isDeleted = deletedIds.contains(trip.id)
            localSnapshots[trip.id] = BackupLocalItemSnapshot(
                tripId: trip.id,
                existed: localTrip != nil,
                canonicalHash: localTrip.map { localHashById[$0.id] ?? TripRecorderStore.localPersistenceDigestHex($0) },
                updatedAt: localTrip?.summary.updatedAt,
                hasTombstone: isDeleted
            )

            // 1. Deleted locally (anti-resurrection)
            if isDeleted {
                deletedLocally.append(
                    BackupPreviewItem(
                        id: trip.id,
                        indexInBackup: entry.index,
                        category: .deletedLocally,
                        trip: trip,
                        estimatedBytes: entry.estimatedBytes,
                        reason: "该行程已在本地或同步目录中被删除（默认防复活跳过）",
                        sidecar: backupSidecar,
                        manualMarkers: backupMarkers
                    )
                )
                continue
            }

            let backupHash = TripRecorderStore.localPersistenceDigestHex(trip)

            // 2. Same ID -> exactDuplicate vs idConflict
            if let local = localTrip {
                let localHash = localHashById[trip.id] ?? TripRecorderStore.localPersistenceDigestHex(local)
                if localHash == backupHash {
                    exactDuplicates.append(
                        BackupPreviewItem(
                            id: trip.id,
                            indexInBackup: entry.index,
                            category: .exactDuplicate,
                            trip: trip,
                            estimatedBytes: entry.estimatedBytes,
                            reason: "与本地记录完全一致",
                            sidecar: backupSidecar,
                            manualMarkers: backupMarkers
                        )
                    )
                } else {
                    let diff = buildComparisonDiff(
                        local: local,
                        backup: trip,
                        localHash: localHash,
                        backupHash: backupHash,
                        localSidecar: localSidecars[local.id],
                        backupSidecar: backupSidecar,
                        localMarkerCount: manualMarkerStore?.markers(forTripId: local.id).count ?? 0,
                        backupMarkerCount: backupMarkers.count
                    )
                    idConflicts.append(
                        BackupPreviewItem(
                            id: trip.id,
                            indexInBackup: entry.index,
                            category: .idConflict,
                            trip: trip,
                            estimatedBytes: entry.estimatedBytes,
                            reason: "与本地同 ID 行程内容存在差异",
                            comparisonDiff: diff,
                            sidecar: backupSidecar,
                            manualMarkers: backupMarkers
                        )
                    )
                }
                continue
            }

            // 3. Different ID -> suspectedDuplicate (start time delta <= 120s AND distance delta <= max(50m, 3%))
            if let suspectedLocal = findSuspectedDuplicate(for: trip, in: localTrips) {
                let localHash = localHashById[suspectedLocal.id] ?? TripRecorderStore.localPersistenceDigestHex(suspectedLocal)
                let diff = buildComparisonDiff(
                    local: suspectedLocal,
                    backup: trip,
                    localHash: localHash,
                    backupHash: backupHash,
                    localSidecar: localSidecars[suspectedLocal.id],
                    backupSidecar: backupSidecar,
                    localMarkerCount: manualMarkerStore?.markers(forTripId: suspectedLocal.id).count ?? 0,
                    backupMarkerCount: backupMarkers.count
                )
                suspectedDuplicates.append(
                    BackupPreviewItem(
                        id: trip.id,
                        indexInBackup: entry.index,
                        category: .suspectedDuplicate,
                        trip: trip,
                        estimatedBytes: entry.estimatedBytes,
                        reason: "疑似与本地行程重复（起止时间与里程高度接近，ID 不同）",
                        comparisonDiff: diff,
                        sidecar: backupSidecar,
                        manualMarkers: backupMarkers
                    )
                )
                continue
            }

            // 4. Brand-new item
            estimatedAdditionalBytes += entry.estimatedBytes
            newItems.append(
                BackupPreviewItem(
                    id: trip.id,
                    indexInBackup: entry.index,
                    category: .newItem,
                    trip: trip,
                    estimatedBytes: entry.estimatedBytes,
                    sidecar: backupSidecar,
                    manualMarkers: backupMarkers
                )
            )
        }

        // If associated data (sidecars/markers/tombstones) was corrupted and there were no entries, still report it.
        if !parsed.associatedDataWarnings.isEmpty && parsed.entries.isEmpty {
            corruptedItems.append(
                BackupPreviewItem(
                    id: "associated-data-corrupted",
                    indexInBackup: 0,
                    category: .corruptedOrUnsupported,
                    reason: parsed.associatedDataWarnings.joined(separator: "；")
                )
            )
        }

        return BackupRestorePreviewReport(
            detectedFormat: parsed.detectedFormat,
            bundleVersion: parsed.bundleVersion,
            exportedAt: parsed.exportedAt,
            sourcePlatform: parsed.sourcePlatform,
            isVersionSupported: parsed.isVersionSupported,
            totalTripCount: parsed.entries.count,
            dateRangeStart: minStart,
            dateRangeEnd: maxEnd,
            totalDistanceMeters: totalDistanceMeters,
            newItems: newItems,
            exactDuplicateItems: exactDuplicates,
            idConflictItems: idConflicts,
            suspectedDuplicateItems: suspectedDuplicates,
            deletedLocallyItems: deletedLocally,
            corruptedOrUnsupportedItems: corruptedItems,
            estimatedAdditionalStorageBytes: estimatedAdditionalBytes,
            deletedSessionIdsInBackup: parsed.deletedSessionIds,
            sidecarsInBackup: parsed.sidecars,
            manualMarkersInBackup: parsed.manualMarkers,
            vehicleProfilesInBackup: parsed.vehicleProfiles,
            associatedDataWarnings: parsed.associatedDataWarnings + localReadFailures,
            localStoreRevision: localRevision,
            localSnapshotsByTripId: localSnapshots
        )
    }

    // MARK: - Transactional Restore Execution (P1-01 / P1-02 / P1-03)

    /// Executes a safe, crash-recoverable transactional restore based on a `BackupRestorePreviewReport` and `BackupRestorePlan`.
    /// - Serialized via `executionLock`.
    /// - Creates `RestoreTransactions/<txId>/{manifest.json, Originals/, Sidecars/, Markers/, Tombstones/}`
    ///   BEFORE the first mutation, including for pure-add transactions.
    /// - Re-verifies local trip/tombstone state inside the critical section (eliminating TOCTOU races).
    /// - Rolls back trips, sidecars, manual markers, and deletion tombstones on failure, preserving the
    ///   transaction directory on disk if any rollback step fails (`rollbackIncomplete = true`).
    public static func executeRestore(
        preview: BackupRestorePreviewReport,
        plan: BackupRestorePlan = .defaultSafe,
        into store: TripRecorderStore,
        sidecarStore: RideTripSidecarStore? = nil,
        manualMarkerStore: TripManualMarkerStore? = nil,
        vehicleProfileStore: VehicleProfileRegistryStore? = nil,
        outboxStore: TripSyncOutboxStore? = nil,
        activeSyncScopeId: String? = nil,
        syncGate: BackupRestoreSyncGate = .shared,
        faultInjector: BackupRestoreFaultInjector? = nil,
        onProgress: (@Sendable (BackupRestoreProgress) -> Void)? = nil
    ) -> BackupRestoreExecutionReport {
        let syncGateToken: UUID
        switch syncGate.tryBeginActiveRestoreTransaction() {
        case .success(let token):
            syncGateToken = token
        case .failure(let blockErr):
            return buildFinalReport(
                importedCount: 0, overwrittenCount: 0, importedAsCopyCount: 0,
                skippedDuplicateCount: 0, skippedConflictCount: 0,
                skippedDeletedCount: 0, failedCount: 1,
                importedIds: [], outcomes: [], errors: [blockErr.userFacingMessage],
                rolledBack: false, rollbackIncomplete: false, txId: nil
            )
        }
        executionLock.lock()
        var pendingIncompleteBlockReason: String? = nil
        defer {
            executionLock.unlock()
            syncGate.endActiveRestoreTransaction(
                syncGateToken,
                markIncompleteBlockReason: pendingIncompleteBlockReason
            )
        }

        let items = preview.allItems
        let total = items.count
        let fs = store.underlyingFileSystem

        let txId = UUID().uuidString
        let txDir = store.directoryURL
            .appendingPathComponent(txRootFolderName, isDirectory: true)
            .appendingPathComponent(txId, isDirectory: true)
        let originalsDir = txDir.appendingPathComponent(originalsFolderName, isDirectory: true)
        let sidecarsDir = txDir.appendingPathComponent(sidecarsFolderName, isDirectory: true)
        let markersDir = txDir.appendingPathComponent(markersFolderName, isDirectory: true)
        let tombstonesDir = txDir.appendingPathComponent(tombstonesFolderName, isDirectory: true)
        let vehicleProfilesDir = txDir.appendingPathComponent(vehicleProfilesFolderName, isDirectory: true)
        let manifestURL = txDir.appendingPathComponent(manifestFileName)

        var manifest = RestoreTransactionManifest(txId: txId, phase: .preparing)

        var importedCount = 0
        var overwrittenCount = 0
        var importedAsCopyCount = 0
        var skippedDuplicateCount = 0
        var skippedConflictCount = 0
        var skippedDeletedCount = 0
        var failedCount = 0
        var restoredVehicleProfileCount = 0
        var importedIds: [String] = []
        var outcomes: [BackupRestoreItemOutcome] = []
        var errors: [String] = []
        var rolledBack = false
        var rollbackIncomplete = false

        enum PreMutationState<T> {
            case absent
            case present(T)
        }

        var createdNewTrips: [(tripId: String, writtenHash: String)] = []
        var appliedOverwrittenOriginals: [String: (original: RecordedTrip, writtenHash: String)] = [:]
        var appliedSidecarOriginals: [String: (prev: PreMutationState<RideTripSidecarMetadata>, writtenDigest: String)] = [:]
        var appliedMarkerOriginals: [String: (prev: PreMutationState<TripManualMarker>, writtenDigest: String)] = [:]
        var tombstoneOriginals: [String: PreMutationState<Data>] = [:]
        var appliedVehicleProfileOriginals: [String: (prev: PreMutationState<VehicleProfileRecord>, writtenDigest: String)] = [:]
        var txDirInitialized = false

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]

        func persistManifest() throws {
            manifest.updatedAt = Date().timeIntervalSince1970
            let data = try encoder.encode(manifest)
            try fs.writeAtomic(data, to: manifestURL, fileProtection: true)
        }

        func initTxDirectoryAndManifest() throws {
            if txDirInitialized { return }
            try fs.createDirectory(at: txDir, fileProtection: true)
            try fs.createDirectory(at: originalsDir, fileProtection: true)
            try fs.createDirectory(at: sidecarsDir, fileProtection: true)
            try fs.createDirectory(at: markersDir, fileProtection: true)
            try fs.createDirectory(at: tombstonesDir, fileProtection: true)
            try fs.createDirectory(at: vehicleProfilesDir, fileProtection: true)
            try persistManifest()
            txDirInitialized = true
        }

        func performRollback(triggerError: String) {
            rolledBack = true
            var hadRollbackError = false

            if txDirInitialized {
                manifest.phase = .rollingBack
                manifest.lastError = triggerError
                do {
                    try persistManifest()
                } catch {
                    hadRollbackError = true
                    errors.append("写入回滚状态 manifest 失败: \(error.localizedDescription)")
                }
            }

            // 1. Delete newly created trips from this transaction using full local-digest conditional delete
            // (strictly notifySyncHooks: false; never deletes a trip subsequently modified by another writer).
            for entry in createdNewTrips.reversed() {
                switch store.deleteIfMatchingLocalDigest(
                    tripId: entry.tripId,
                    expectedLocalDigest: entry.writtenHash,
                    notifySyncHooks: false
                ) {
                case .success:
                    break
                case .failure(.hashMismatch):
                    errors.append("回滚跳过删除新建行程(\(entry.tripId))：检测到外部已修改该记录，已保留外部修改")
                case .failure(let err):
                    hadRollbackError = true
                    errors.append("回滚删除新建行程失败(\(entry.tripId)): \(err.localizedDescription)")
                }
            }

            // 2. Restore ONLY trips actually overwritten by this transaction, using full local-digest conditional write
            // so concurrent external modifications (V2/V3 including segments/editLineage/accuracy) are NEVER overwritten.
            for (tripId, entry) in appliedOverwrittenOriginals {
                let originalHash: String
                do {
                    originalHash = try TripRecorderStore.localPersistenceDigestHexThrowing(entry.original)
                } catch {
                    hadRollbackError = true
                    errors.append("回滚计算原行程完整摘要失败(\(tripId)): \(error.localizedDescription)")
                    continue
                }
                switch store.saveIfMatchingLocalDigest(
                    entry.original,
                    expectedLocalDigest: entry.writtenHash,
                    bypassMinimumDistance: true,
                    notifySyncHooks: false
                ) {
                case .success:
                    break
                case .failure(.hashMismatch(_, let actualHash)):
                    if actualHash == originalHash {
                        // Already restored to original version (idempotent).
                        break
                    }
                    errors.append("回滚跳过恢复行程(\(tripId))：检测到外部已修改该记录，已保留外部最新版本未覆盖")
                case .failure(.notFound):
                    errors.append("回滚跳过恢复行程(\(tripId))：记录已被外部移除，未重新复活")
                case .failure(let err):
                    hadRollbackError = true
                    errors.append("回滚恢复原行程失败(\(tripId)): \(err.localizedDescription)")
                }
            }

            // 3. Conditionally roll back ONLY sidecars actually written by this transaction (preserving external edits)
            if let scStore = sidecarStore {
                for (tid, entry) in appliedSidecarOriginals {
                    do {
                        let replacement: RideTripSidecarMetadata?
                        switch entry.prev {
                        case .present(let prevMeta): replacement = prevMeta
                        case .absent: replacement = nil
                        }
                        let applied = try scStore.replaceMetadataIfMatchingDigestThrowing(
                            replacement,
                            for: tid,
                            expectedCurrentDigest: entry.writtenDigest
                        )
                        if !applied {
                            errors.append("回滚跳过恢复 Sidecar(\(tid))：检测到外部已修改该记录，已保留外部最新版本")
                        }
                    } catch {
                        hadRollbackError = true
                        errors.append("回滚恢复 Sidecar 失败(\(tid)): \(error.localizedDescription)")
                    }
                }
            }

            // 4. Conditionally roll back ONLY manual markers actually written by this transaction (single-step atomic CAS; NEVER delete-then-import)
            if let mkStore = manualMarkerStore {
                for (mkId, entry) in appliedMarkerOriginals {
                    do {
                        switch entry.prev {
                        case .present(let prev):
                            let applied = try mkStore.restoreMarkerIfMatchingDigestThrowing(
                                prev,
                                expectedCurrentDigest: entry.writtenDigest
                            )
                            if !applied {
                                errors.append("回滚跳过恢复手动打点(\(mkId))：检测到外部已修改该记录，已保留外部最新版本")
                            }
                        case .absent:
                            if let hook = faultInjector?.onRollbackDeleteMarker {
                                try hook(mkId)
                            }
                            let deleted = try mkStore.deleteMarkerIfMatchingDigestThrowing(
                                id: mkId,
                                expectedCurrentDigest: entry.writtenDigest
                            )
                            if !deleted {
                                errors.append("回滚跳过删除手动打点(\(mkId))：检测到外部已修改该记录，已保留外部修改")
                            }
                        }
                    } catch {
                        hadRollbackError = true
                        errors.append("回滚手动打点失败(\(mkId)): \(error.localizedDescription)")
                    }
                }
            }

            // 5. Restore deletion tombstones (exact raw bytes if existed before, delete if created during tx)
            for (sid, prevState) in tombstoneOriginals {
                let tombstoneURL = tombstoneFileURL(for: sid, in: store.directoryURL)
                do {
                    switch prevState {
                    case .present(let raw):
                        try fs.createDirectory(at: tombstoneURL.deletingLastPathComponent(), fileProtection: true)
                        try fs.writeAtomic(raw, to: tombstoneURL, fileProtection: true)
                    case .absent:
                        if fs.fileExists(at: tombstoneURL) {
                            try fs.removeItem(at: tombstoneURL)
                        }
                    }
                } catch {
                    hadRollbackError = true
                    errors.append("回滚删除标记失败(\(sid)): \(error.localizedDescription)")
                }
            }

            // 6. Conditionally roll back ONLY standalone vehicle profiles actually written by this transaction
            if let vpStore = vehicleProfileStore {
                for (vehKey, entry) in appliedVehicleProfileOriginals {
                    do {
                        let replacement: VehicleProfileRecord?
                        switch entry.prev {
                        case .present(let prevRecord): replacement = prevRecord
                        case .absent: replacement = nil
                        }
                        let applied = try vpStore.replaceProfileIfMatchingDigestThrowing(
                            replacement,
                            for: vehKey,
                            expectedCurrentDigest: entry.writtenDigest
                        )
                        if !applied {
                            errors.append("回滚跳过恢复独立车辆档案(\(vehKey))：检测到外部已修改该记录，已保留外部最新版本")
                        }
                    } catch {
                        hadRollbackError = true
                        errors.append("回滚独立车辆档案失败(\(vehKey)): \(error.localizedDescription)")
                    }
                }
            }

            if txDirInitialized {
                if !hadRollbackError {
                    manifest.phase = .rolledBack
                    do {
                        try persistManifest()
                    } catch {
                        hadRollbackError = true
                        errors.append("写入已回滚状态 manifest 失败: \(error.localizedDescription)")
                    }
                    if !hadRollbackError {
                        do {
                            try fs.removeItem(at: txDir)
                        } catch {
                            // Data + `.rolledBack` manifest are durable on disk; startup recovery will clean up `txDir`.
                        }
                    }
                }
                if hadRollbackError {
                    manifest.phase = .rollbackIncomplete
                    manifest.lastError = triggerError
                    do {
                        try persistManifest()
                    } catch {
                        errors.append("写入未完成回滚状态 manifest 失败: \(error.localizedDescription)")
                    }
                }
            }
            rollbackIncomplete = hadRollbackError
            if hadRollbackError {
                let blockReason = errors.last ?? "运行期备份恢复回滚未完成（事务 \(txId)）"
                pendingIncompleteBlockReason = blockReason
                // Immediately establish persistent block while still holding active token (zero race window).
                syncGate.setStartupRecoveryBlocked(true, reason: blockReason)
            }
        }

        // Pre-validate which items will be mutated so we allocate deterministic target IDs & create txDir BEFORE first mutation.
        struct PreparedAction {
            let index: Int
            let item: BackupPreviewItem
            let decision: BackupConflictDecision
            let targetTripId: String
            let isCopy: Bool
            let isRestoredDeleted: Bool
        }

        // Fail-Closed: verify tombstone directory + active sync outbox/confirmed deletions once inside the lock.
        var activeScopeDeletedIds = Set<String>()
        var deletionStoreReadError: String? = nil
        switch TripFolderSyncEngine.readTombstonesOutcome(in: store.directoryURL, fileSystem: fs) {
        case .loaded(let set):
            activeScopeDeletedIds.formUnion(set)
        case .ioFailure(let err):
            deletionStoreReadError = "执行前读取本地删除标记目录失败：\(err.userFacingMessage)"
        }
        if deletionStoreReadError == nil, let scopeId = activeSyncScopeId, !scopeId.isEmpty {
            let outbox = outboxStore ?? TripSyncOutboxStore(
                storageDirectory: store.directoryURL,
                fileSystem: fs
            )
            switch outbox.pendingDeletionRecordsOutcome(scopeId: scopeId) {
            case .loaded(let recs):
                activeScopeDeletedIds.formUnion(recs.map(\.sessionId))
            case .ioFailure(let err):
                deletionStoreReadError = "执行前读取同步待删除队列失败：\(err.userFacingMessage)"
            }
            if deletionStoreReadError == nil {
                switch outbox.confirmedDeletionsOutcome(scopeId: scopeId) {
                case .loaded(let confirmed):
                    activeScopeDeletedIds.formUnion(confirmed)
                case .ioFailure(let err):
                    deletionStoreReadError = "执行前读取已确认删除记录失败：\(err.userFacingMessage)"
                }
            }
        }

        var actions: [PreparedAction] = []
        var abortedByTOCTOU = false

        for (idx, item) in items.enumerated() {
            if item.category == .corruptedOrUnsupported || item.trip == nil {
                failedCount += 1
                let msg = item.reason ?? "损坏或不支持的记录"
                errors.append("跳过损坏条目(\(item.id)): \(msg)")
                outcomes.append(BackupRestoreItemOutcome(sourceTripId: item.id, persistedTripId: nil, status: .skippedCorrupted, message: msg))
                continue
            }

            let sourceTrip = item.trip!
            let decision = resolveDecision(for: item, plan: plan)

            if decision == .skip {
                switch item.category {
                case .exactDuplicate, .suspectedDuplicate:
                    skippedDuplicateCount += 1
                    outcomes.append(BackupRestoreItemOutcome(sourceTripId: item.id, persistedTripId: nil, status: .skippedDuplicate, message: item.reason))
                case .idConflict:
                    skippedConflictCount += 1
                    outcomes.append(BackupRestoreItemOutcome(sourceTripId: item.id, persistedTripId: nil, status: .skippedConflict, message: item.reason))
                case .deletedLocally:
                    skippedDeletedCount += 1
                    outcomes.append(BackupRestoreItemOutcome(sourceTripId: item.id, persistedTripId: nil, status: .skippedDeleted, message: item.reason))
                case .newItem, .corruptedOrUnsupported:
                    skippedConflictCount += 1
                    outcomes.append(BackupRestoreItemOutcome(sourceTripId: item.id, persistedTripId: nil, status: .skippedConflict, message: "用户策略跳过"))
                }
                continue
            }

            if let delErr = deletionStoreReadError {
                errors.append("\(delErr)(\(item.id))")
                failedCount += 1
                outcomes.append(BackupRestoreItemOutcome(sourceTripId: item.id, persistedTripId: nil, status: .failed, message: delErr))
                abortedByTOCTOU = true
                continue
            }

            // P1-03: Re-verify local state inside critical section against preview snapshot (anti-TOCTOU & Fail-Closed).
            let previewSnap = preview.localSnapshotsByTripId[item.id]
            let currentFormal = store.findValidFormalTrip(sessionId: item.id)
            let currentTombstone = readLocalTombstoneBytes(for: item.id, in: store.directoryURL, fileSystem: fs)
            if case .ioFailure(let ioErr) = currentFormal {
                let msg = "执行前复核本地状态失败(\(item.id)): \(ioErr.userFacingMessage)"
                errors.append(msg)
                failedCount += 1
                outcomes.append(BackupRestoreItemOutcome(sourceTripId: item.id, persistedTripId: nil, status: .failed, message: msg))
                abortedByTOCTOU = true
                continue
            }
            if case .corrupted(let reason) = currentFormal {
                let msg = "执行前复核发现本地行程损坏，已拒绝覆盖(\(item.id)): \(reason)"
                errors.append(msg)
                failedCount += 1
                outcomes.append(BackupRestoreItemOutcome(sourceTripId: item.id, persistedTripId: nil, status: .failed, message: msg))
                abortedByTOCTOU = true
                continue
            }
            if case .failure(let tombErr) = currentTombstone {
                let msg = "执行前复核本地删除标记失败(\(item.id)): \(tombErr.userFacingMessage)"
                errors.append(msg)
                failedCount += 1
                outcomes.append(BackupRestoreItemOutcome(sourceTripId: item.id, persistedTripId: nil, status: .failed, message: msg))
                abortedByTOCTOU = true
                continue
            }

            let existsNow: Bool
            let currentTripNow: RecordedTrip?
            switch currentFormal {
            case .valid(let existing):
                existsNow = true
                currentTripNow = existing
            case .notFound, .corrupted, .ioFailure:
                existsNow = false
                currentTripNow = nil
            }
            let hasLocalTombstoneFile: Bool
            if case .some = (try? currentTombstone.get()) ?? nil {
                hasLocalTombstoneFile = true
            } else {
                hasLocalTombstoneFile = false
            }
            let hasTombstoneNow = hasLocalTombstoneFile || activeScopeDeletedIds.contains(item.id)

            switch decision {
            case .importAsNewOnly:
                if hasTombstoneNow {
                    skippedDeletedCount += 1
                    let msg = "预览后本地已新增删除标记，已阻止复活(\(item.id))"
                    errors.append(msg)
                    outcomes.append(BackupRestoreItemOutcome(sourceTripId: item.id, persistedTripId: nil, status: .skippedDeleted, message: msg))
                    continue
                }
                if existsNow, let localNow = currentTripNow {
                    let localHash = TripRecorderStore.localPersistenceDigestHex(localNow)
                    let backupHash = TripRecorderStore.localPersistenceDigestHex(sourceTrip)
                    if localHash == backupHash {
                        skippedDuplicateCount += 1
                        outcomes.append(BackupRestoreItemOutcome(sourceTripId: item.id, persistedTripId: nil, status: .skippedDuplicate, message: "预览后本地已存在完全一致记录，跳过导入"))
                    } else {
                        skippedConflictCount += 1
                        let msg = "预览后本地已出现同 ID 不同内容记录，已拒绝静默覆盖，请重新预览(\(item.id))"
                        errors.append(msg)
                        outcomes.append(BackupRestoreItemOutcome(sourceTripId: item.id, persistedTripId: nil, status: .skippedConflict, message: msg))
                    }
                    continue
                }
                actions.append(PreparedAction(index: idx, item: item, decision: decision, targetTripId: sourceTrip.id, isCopy: false, isRestoredDeleted: false))

            case .overwriteLocal:
                if let snap = previewSnap, snap.existed {
                    if let localNow = currentTripNow {
                        let currentHash = TripRecorderStore.localPersistenceDigestHex(localNow)
                        if snap.canonicalHash != nil && currentHash != snap.canonicalHash {
                            skippedConflictCount += 1
                            let msg = "预览后本地记录已发生变化，已拒绝覆盖，请重新预览并确认(\(item.id))"
                            errors.append(msg)
                            outcomes.append(BackupRestoreItemOutcome(sourceTripId: item.id, persistedTripId: nil, status: .skippedConflict, message: msg))
                            continue
                        }
                    } else {
                        skippedConflictCount += 1
                        let msg = "预览后本地记录已被移除，请重新预览并确认(\(item.id))"
                        errors.append(msg)
                        outcomes.append(BackupRestoreItemOutcome(sourceTripId: item.id, persistedTripId: nil, status: .skippedConflict, message: msg))
                        continue
                    }
                }
                actions.append(PreparedAction(index: idx, item: item, decision: decision, targetTripId: sourceTrip.id, isCopy: false, isRestoredDeleted: false))

            case .restoreIgnoringLocalDeletion:
                if let snap = previewSnap, snap.hasTombstone != hasTombstoneNow {
                    skippedConflictCount += 1
                    let msg = "预览后本地删除状态已变化，请重新预览并确认(\(item.id))"
                    errors.append(msg)
                    outcomes.append(BackupRestoreItemOutcome(sourceTripId: item.id, persistedTripId: nil, status: .skippedConflict, message: msg))
                    continue
                }
                // P1-02: Allocate a fresh deterministic UUID and keep the original local & cloud deletion tombstones intact.
                let restoredId = UUID().uuidString
                manifest.restoredDeletedTripIdBySourceId[sourceTrip.id] = restoredId
                actions.append(PreparedAction(index: idx, item: item, decision: decision, targetTripId: restoredId, isCopy: false, isRestoredDeleted: true))

            case .importAsNewCopy:
                let copyId = UUID().uuidString
                manifest.copyTripIdBySourceId[sourceTrip.id] = copyId
                actions.append(PreparedAction(index: idx, item: item, decision: decision, targetTripId: copyId, isCopy: true, isRestoredDeleted: false))

            case .skip:
                break
            }
        }

        if abortedByTOCTOU && actions.isEmpty {
            return buildFinalReport(
                importedCount: 0, overwrittenCount: 0, importedAsCopyCount: 0,
                skippedDuplicateCount: skippedDuplicateCount, skippedConflictCount: skippedConflictCount,
                skippedDeletedCount: skippedDeletedCount, failedCount: failedCount,
                importedIds: [], outcomes: outcomes, errors: errors,
                rolledBack: false, rollbackIncomplete: false, txId: nil
            )
        }

        let hasTombstonesToImport = plan.importDeletedTombstones && !preview.deletedSessionIdsInBackup.isEmpty
        let hasVehicleProfilesToRestore = (vehicleProfileStore != nil && !preview.vehicleProfilesInBackup.isEmpty)
        if actions.isEmpty && !hasTombstonesToImport && !hasVehicleProfilesToRestore {
            return buildFinalReport(
                importedCount: importedCount, overwrittenCount: overwrittenCount, importedAsCopyCount: importedAsCopyCount,
                skippedDuplicateCount: skippedDuplicateCount, skippedConflictCount: skippedConflictCount,
                skippedDeletedCount: skippedDeletedCount, failedCount: failedCount,
                importedIds: importedIds, outcomes: outcomes, errors: errors,
                rolledBack: false, rollbackIncomplete: false, txId: nil
            )
        }

        // Pre-populate plannedTripIds & initialize persistent tx directory + manifest BEFORE FIRST MUTATION (including pure-add).
        manifest.plannedTripIds = actions.map(\.targetTripId)
        do {
            try initTxDirectoryAndManifest()
            manifest.phase = .applying
            try persistManifest()
        } catch {
            let msg = "创建恢复事务日志失败: \(error.localizedDescription)"
            errors.append(msg)
            failedCount += actions.count
            if txDirInitialized {
                try? fs.removeItem(at: txDir)
            }
            return buildFinalReport(
                importedCount: 0, overwrittenCount: 0, importedAsCopyCount: 0,
                skippedDuplicateCount: skippedDuplicateCount, skippedConflictCount: skippedConflictCount,
                skippedDeletedCount: skippedDeletedCount, failedCount: failedCount,
                importedIds: [], outcomes: outcomes, errors: errors,
                rolledBack: false, rollbackIncomplete: false, txId: txId
            )
        }

        // Simulate hard process crash right after manifest creation, before processing any trip item.
        if faultInjector?.onSimulateCrashBeforeFirstItem == true {
            return buildFinalReport(
                importedCount: 0, overwrittenCount: 0, importedAsCopyCount: 0,
                skippedDuplicateCount: skippedDuplicateCount, skippedConflictCount: skippedConflictCount,
                skippedDeletedCount: skippedDeletedCount, failedCount: failedCount + 1,
                importedIds: [], outcomes: outcomes,
                errors: errors + ["模拟进程在首个行程处理前中断（已保留 RestoreTransactions/\(txId) 供启动恢复）"],
                rolledBack: false, rollbackIncomplete: false, txId: txId
            )
        }

        // Execute planned mutations inside transaction
        for (actionIdx, action) in actions.enumerated() {
            defer {
                onProgress?(
                    BackupRestoreProgress(
                        completedItems: action.index + 1,
                        totalItems: total,
                        currentTripId: action.item.id
                    )
                )
            }

            let sourceTrip = action.item.trip!
            let isCopy = action.isCopy
            let isRestoredDeleted = action.isRestoredDeleted
            let targetTrip: RecordedTrip
            if isRestoredDeleted {
                let lineage = TripEditLineage(
                    editId: UUID().uuidString,
                    kind: .restoredOriginal,
                    editedAt: Date().timeIntervalSince1970,
                    sourceTripIds: [sourceTrip.id],
                    siblingResultIds: [action.targetTripId],
                    restoredFromTripId: sourceTrip.id
                )
                targetTrip = cloneTrip(sourceTrip, withId: action.targetTripId, editLineage: lineage)
            } else if isCopy {
                targetTrip = cloneTrip(sourceTrip, withId: action.targetTripId)
            } else {
                targetTrip = sourceTrip
            }
            let targetId = targetTrip.id
            let targetWrittenHash: String
            do {
                targetWrittenHash = try TripRecorderStore.localPersistenceDigestHexThrowing(targetTrip)
            } catch {
                let msg = "计算目标行程完整本地摘要失败(\(targetId)): \(error.localizedDescription)"
                errors.append(msg)
                failedCount += 1
                outcomes.append(BackupRestoreItemOutcome(sourceTripId: action.item.id, persistedTripId: nil, status: .failed, message: msg))
                performRollback(triggerError: msg)
                return buildFinalReport(
                    importedCount: 0, overwrittenCount: 0, importedAsCopyCount: 0,
                    skippedDuplicateCount: skippedDuplicateCount, skippedConflictCount: skippedConflictCount,
                    skippedDeletedCount: skippedDeletedCount, failedCount: failedCount,
                    importedIds: [], outcomes: outcomes, errors: errors,
                    rolledBack: rolledBack, rollbackIncomplete: rollbackIncomplete, txId: txId
                )
            }

            // Snapshot trip pre-mutation state (absent vs present) with intended full local digest & explicit algorithm version.
            // Strictly separate snapshotting from confirmed write (`appliedOverwrittenOriginals` / `createdNewTrips`).
            var isOverwrite = false
            var snapshottedOriginalForOverwrite: RecordedTrip? = nil
            if manifest.tripSnapshots[targetId] == nil {
                if !isCopy && !isRestoredDeleted, case .valid(let existingLocal) = store.findValidFormalTrip(sessionId: targetId) {
                    do {
                        let snapName = "trip_\(sanitizeFileComponent(targetId)).json"
                        let snapURL = originalsDir.appendingPathComponent(snapName)
                        let snapData = try encoder.encode(existingLocal)
                        try fs.writeAtomic(snapData, to: snapURL, fileProtection: true)
                        manifest.tripSnapshots[targetId] = RestoreTripSnapshotEntry(
                            tripId: targetId,
                            existedBefore: true,
                            snapshotFileName: snapName,
                            writtenCanonicalHash: targetWrittenHash,
                            writtenDigestAlgorithm: .localFullPersistenceV1,
                            writeSucceeded: false
                        )
                        snapshottedOriginalForOverwrite = existingLocal
                        isOverwrite = true
                        try persistManifest()
                    } catch {
                        let msg = "写入原行程回滚快照失败(\(targetId)): \(error.localizedDescription)"
                        errors.append(msg)
                        failedCount += 1
                        outcomes.append(BackupRestoreItemOutcome(sourceTripId: action.item.id, persistedTripId: nil, status: .failed, message: msg))
                        performRollback(triggerError: msg)
                        return buildFinalReport(
                            importedCount: 0, overwrittenCount: 0, importedAsCopyCount: 0,
                            skippedDuplicateCount: skippedDuplicateCount, skippedConflictCount: skippedConflictCount,
                            skippedDeletedCount: skippedDeletedCount, failedCount: failedCount,
                            importedIds: [], outcomes: outcomes, errors: errors,
                            rolledBack: rolledBack, rollbackIncomplete: rollbackIncomplete, txId: txId
                        )
                    }
                } else {
                    manifest.tripSnapshots[targetId] = RestoreTripSnapshotEntry(
                        tripId: targetId,
                        existedBefore: false,
                        snapshotFileName: nil,
                        writtenCanonicalHash: targetWrittenHash,
                        writtenDigestAlgorithm: .localFullPersistenceV1,
                        writeSucceeded: false
                    )
                    do {
                        try persistManifest()
                    } catch {
                        let msg = "更新事务 manifest 失败(\(targetId)): \(error.localizedDescription)"
                        errors.append(msg)
                        failedCount += 1
                        performRollback(triggerError: msg)
                        return buildFinalReport(
                            importedCount: 0, overwrittenCount: 0, importedAsCopyCount: 0,
                            skippedDuplicateCount: skippedDuplicateCount, skippedConflictCount: skippedConflictCount,
                            skippedDeletedCount: skippedDeletedCount, failedCount: failedCount,
                            importedIds: [], outcomes: outcomes, errors: errors,
                            rolledBack: rolledBack, rollbackIncomplete: rollbackIncomplete, txId: txId
                        )
                    }
                }
            }

            // P1-02: `.restoreIgnoringLocalDeletion` now writes a fresh UUID copy while leaving the
            // original local & remote deletion tombstones 100% intact (preventing resurrection conflicts on cloud sync).

            // Save trip atomically under TripRecorderStore's write lock using conditional save (eliminates TOCTOU).
            do {
                if let hook = faultInjector?.onBeforeTripSave {
                    try hook(targetId, isOverwrite)
                }
                faultInjector?.onBeforeAtomicSave?(targetId)
                switch action.decision {
                case .importAsNewOnly, .importAsNewCopy, .restoreIgnoringLocalDeletion:
                    switch store.saveIfNotExists(targetTrip, bypassMinimumDistance: true, notifySyncHooks: true) {
                    case .success:
                        break
                    case .failure(let saveErr):
                        throw saveErr
                    }
                case .overwriteLocal:
                    if let expectedHash = preview.localSnapshotsByTripId[action.item.id]?.canonicalHash {
                        switch store.saveIfMatchingLocalDigest(
                            targetTrip,
                            expectedLocalDigest: expectedHash,
                            bypassMinimumDistance: true,
                            notifySyncHooks: true
                        ) {
                        case .success:
                            break
                        case .failure(let saveErr):
                            throw saveErr
                        }
                    } else {
                        switch store.saveIfNotExists(targetTrip, bypassMinimumDistance: true, notifySyncHooks: true) {
                        case .success:
                            break
                        case .failure(let saveErr):
                            throw saveErr
                        }
                    }
                case .skip:
                    break
                }
                // Record confirmed write ONLY AFTER conditional save succeeded!
                if isOverwrite, let original = snapshottedOriginalForOverwrite {
                    appliedOverwrittenOriginals[targetId] = (original: original, writtenHash: targetWrittenHash)
                } else if !isOverwrite {
                    createdNewTrips.append((tripId: targetId, writtenHash: targetWrittenHash))
                }
                manifest.tripSnapshots[targetId]?.writeSucceeded = true
                try persistManifest()
                if let hook = faultInjector?.onAfterTripSaveBeforeCommit {
                    try hook(targetId, actionIdx)
                }
            } catch {
                let msg = "写入行程失败(\(targetId)): \(error.localizedDescription)"
                errors.append(msg)
                failedCount += 1
                outcomes.append(BackupRestoreItemOutcome(sourceTripId: action.item.id, persistedTripId: nil, status: .failed, message: msg))
                performRollback(triggerError: msg)
                return buildFinalReport(
                    importedCount: 0, overwrittenCount: 0, importedAsCopyCount: 0,
                    skippedDuplicateCount: skippedDuplicateCount, skippedConflictCount: skippedConflictCount,
                    skippedDeletedCount: skippedDeletedCount, failedCount: failedCount,
                    importedIds: [], outcomes: outcomes, errors: errors,
                    rolledBack: rolledBack, rollbackIncomplete: rollbackIncomplete, txId: txId
                )
            }

            // Restore associated Sidecar metadata if present (snapshot absent vs present, record writtenDigest,
            // and execute lock-protected forward CAS write so concurrent edits/creations after snapshot are NEVER overwritten)
            if let scStore = sidecarStore, let incomingSidecar = action.item.sidecar {
                do {
                    let allMeta = try scStore.allMetadataThrowing()
                    let prev = allMeta[targetId]
                    let expectedPrevDigest: String? = try prev.map { try RideTripSidecarStore.persistenceDigestHexThrowing($0) }
                    let current = prev ?? RideTripSidecarMetadata()
                    let merged = mergeSidecar(existing: current, incoming: incomingSidecar, overwrite: isOverwrite)
                    let mergedDigest = try RideTripSidecarStore.persistenceDigestHexThrowing(merged)

                    var prevStateForTracking: PreMutationState<RideTripSidecarMetadata>? = nil
                    if manifest.sidecarSnapshots[targetId] == nil {
                        if let prev {
                            prevStateForTracking = .present(prev)
                            let snapName = "sidecar_\(sanitizeFileComponent(targetId)).json"
                            try fs.writeAtomic(try encoder.encode(prev), to: sidecarsDir.appendingPathComponent(snapName), fileProtection: true)
                            manifest.sidecarSnapshots[targetId] = RestoreSidecarSnapshot(
                                tripId: targetId,
                                existedBefore: true,
                                snapshotFileName: snapName,
                                writtenDigest: mergedDigest,
                                writeSucceeded: false
                            )
                        } else {
                            prevStateForTracking = .absent
                            manifest.sidecarSnapshots[targetId] = RestoreSidecarSnapshot(
                                tripId: targetId,
                                existedBefore: false,
                                snapshotFileName: nil,
                                writtenDigest: mergedDigest,
                                writeSucceeded: false
                            )
                        }
                        try persistManifest()
                    } else {
                        manifest.sidecarSnapshots[targetId]?.writtenDigest = mergedDigest
                        try persistManifest()
                    }

                    if let hook = faultInjector?.onBeforeSidecarSave {
                        try hook(targetId)
                    }
                    try scStore.saveMetadataForwardIfMatchingPreviousDigestThrowing(
                        merged,
                        for: targetId,
                        expectedPreviousDigest: expectedPrevDigest
                    )
                    if let existingTracked = appliedSidecarOriginals[targetId] {
                        appliedSidecarOriginals[targetId] = (prev: existingTracked.prev, writtenDigest: mergedDigest)
                    } else if let prevState = prevStateForTracking {
                        appliedSidecarOriginals[targetId] = (prev: prevState, writtenDigest: mergedDigest)
                    }
                    manifest.sidecarSnapshots[targetId]?.writeSucceeded = true
                    try persistManifest()
                } catch {
                    let msg = "恢复 Sidecar 失败(\(targetId)): \(error.localizedDescription)"
                    errors.append(msg)
                    failedCount += 1
                    outcomes.append(BackupRestoreItemOutcome(sourceTripId: action.item.id, persistedTripId: targetId, status: .failed, message: msg))
                    performRollback(triggerError: msg)
                    return buildFinalReport(
                        importedCount: 0, overwrittenCount: 0, importedAsCopyCount: 0,
                        skippedDuplicateCount: skippedDuplicateCount, skippedConflictCount: skippedConflictCount,
                        skippedDeletedCount: skippedDeletedCount, failedCount: failedCount,
                        importedIds: [], outcomes: outcomes, errors: errors,
                        rolledBack: rolledBack, rollbackIncomplete: rollbackIncomplete, txId: txId
                    )
                }
            }

            // Restore associated Manual Markers if present (snapshot originals, lock-protected forward CAS write,
            // track ONLY actually written markers; skipped or conflicted markers are never falsely rolled back)
            if let mkStore = manualMarkerStore, !action.item.manualMarkers.isEmpty {
                let remappedMarkers: [TripManualMarker] = action.item.manualMarkers.map { m in
                    if isCopy || isRestoredDeleted {
                        return TripManualMarker(
                            id: UUID().uuidString,
                            tripId: targetId,
                            rideSessionId: nil,
                            kind: m.kind,
                            createdAt: m.createdAt,
                            elapsedSec: m.elapsedSec,
                            latitude: m.latitude,
                            longitude: m.longitude,
                            speedKmh: m.speedKmh,
                            powerWatts: m.powerWatts,
                            currentA: m.currentA,
                            voltageV: m.voltageV,
                            socPercent: m.socPercent,
                            note: m.note,
                            isHistoricalManual: m.isHistoricalManual,
                            isUnassignedFromRevert: nil,
                            updatedAt: m.updatedAt
                        )
                    } else {
                        var copy = m
                        copy.tripId = targetId
                        return copy
                    }
                }
                do {
                    for m in remappedMarkers {
                        let writtenDigest = try TripManualMarkerStore.persistenceDigestHexThrowing(m)
                        let existingBefore = mkStore.marker(id: m.id)
                        if let existingBefore, m.updatedAt <= existingBefore.updatedAt + 1e-6 {
                            continue
                        }
                        let expectedPrevDigest: String? = try existingBefore.map {
                            try TripManualMarkerStore.persistenceDigestHexThrowing($0)
                        }
                        var prevStateForTracking: PreMutationState<TripManualMarker>? = nil
                        let addedNewSnapshotEntry = (manifest.markerSnapshots[m.id] == nil)
                        if addedNewSnapshotEntry {
                            if let existingBefore {
                                prevStateForTracking = .present(existingBefore)
                                let snapName = "marker_\(sanitizeFileComponent(m.id)).json"
                                try fs.writeAtomic(try encoder.encode(existingBefore), to: markersDir.appendingPathComponent(snapName), fileProtection: true)
                                manifest.markerSnapshots[m.id] = RestoreMarkerSnapshot(
                                    markerId: m.id,
                                    existedBefore: true,
                                    snapshotFileName: snapName,
                                    writtenDigest: writtenDigest,
                                    writeSucceeded: false
                                )
                            } else {
                                prevStateForTracking = .absent
                                manifest.markerSnapshots[m.id] = RestoreMarkerSnapshot(
                                    markerId: m.id,
                                    existedBefore: false,
                                    snapshotFileName: nil,
                                    writtenDigest: writtenDigest,
                                    writeSucceeded: false
                                )
                            }
                            try persistManifest()
                        } else {
                            manifest.markerSnapshots[m.id]?.writtenDigest = writtenDigest
                            try persistManifest()
                        }

                        switch try mkStore.importSingleMarkerForwardIfMatchingPreviousDigestThrowing(
                            m,
                            expectedPreviousDigest: expectedPrevDigest
                        ) {
                        case .written:
                            if let existingTracked = appliedMarkerOriginals[m.id] {
                                appliedMarkerOriginals[m.id] = (prev: existingTracked.prev, writtenDigest: writtenDigest)
                            } else if let prevState = prevStateForTracking {
                                appliedMarkerOriginals[m.id] = (prev: prevState, writtenDigest: writtenDigest)
                            }
                            manifest.markerSnapshots[m.id]?.writeSucceeded = true
                            try persistManifest()
                        case .skippedNotNewer:
                            if addedNewSnapshotEntry {
                                manifest.markerSnapshots.removeValue(forKey: m.id)
                                try persistManifest()
                            }
                        case .concurrentConflict:
                            throw TripManualMarkerStoreError.persistenceFailed("手动打点(\(m.id))在快照后已被外部并发修改或新建，已拒绝覆盖")
                        }
                    }
                } catch {
                    let msg = "恢复手动打点失败(\(targetId)): \(error.localizedDescription)"
                    errors.append(msg)
                    failedCount += 1
                    outcomes.append(BackupRestoreItemOutcome(sourceTripId: action.item.id, persistedTripId: targetId, status: .failed, message: msg))
                    performRollback(triggerError: msg)
                    return buildFinalReport(
                        importedCount: 0, overwrittenCount: 0, importedAsCopyCount: 0,
                        skippedDuplicateCount: skippedDuplicateCount, skippedConflictCount: skippedConflictCount,
                        skippedDeletedCount: skippedDeletedCount, failedCount: failedCount,
                        importedIds: [], outcomes: outcomes, errors: errors,
                        rolledBack: rolledBack, rollbackIncomplete: rollbackIncomplete, txId: txId
                    )
                }
            }

            // Simulate hard process crash (leaves manifest.json in `applying` state on disk without running rollback!)
            if let crashIdx = faultInjector?.onSimulateCrashAfterItemIndex, actionIdx == crashIdx {
                return buildFinalReport(
                    importedCount: 0, overwrittenCount: 0, importedAsCopyCount: 0,
                    skippedDuplicateCount: skippedDuplicateCount, skippedConflictCount: skippedConflictCount,
                    skippedDeletedCount: skippedDeletedCount, failedCount: failedCount + 1,
                    importedIds: [], outcomes: outcomes,
                    errors: errors + ["模拟进程中断（已保留 RestoreTransactions/\(txId) 供启动恢复）"],
                    rolledBack: false, rollbackIncomplete: false, txId: txId
                )
            }

            importedIds.append(targetId)
            if isCopy {
                importedAsCopyCount += 1
                outcomes.append(BackupRestoreItemOutcome(sourceTripId: action.item.id, persistedTripId: targetId, status: .importedAsCopy, message: nil))
            } else if isOverwrite {
                overwrittenCount += 1
                outcomes.append(BackupRestoreItemOutcome(sourceTripId: action.item.id, persistedTripId: targetId, status: .overwrittenLocal, message: nil))
            } else if action.decision == .restoreIgnoringLocalDeletion {
                importedCount += 1
                outcomes.append(BackupRestoreItemOutcome(sourceTripId: action.item.id, persistedTripId: targetId, status: .restoredDeleted, message: nil))
            } else {
                importedCount += 1
                outcomes.append(BackupRestoreItemOutcome(sourceTripId: action.item.id, persistedTripId: targetId, status: .importedNew, message: nil))
            }
        }

        // Import deletedSessionIds tombstones from backup (strictly snapshotted & never swallowing errors).
        if hasTombstonesToImport {
            let restoredSet = Set(importedIds)
            let deletedDir = store.directoryURL.appendingPathComponent("Deleted", isDirectory: true)
            for sid in preview.deletedSessionIdsInBackup {
                let clean = sid.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !clean.isEmpty, !restoredSet.contains(clean) else { continue }
                if case .notFound = store.findValidFormalTrip(sessionId: clean) {
                    let markerURL = tombstoneFileURL(for: clean, in: store.directoryURL)
                    if !fs.fileExists(at: markerURL) {
                        do {
                            if tombstoneOriginals[clean] == nil {
                                tombstoneOriginals[clean] = .absent
                                manifest.tombstoneSnapshots[clean] = RestoreTombstoneSnapshot(
                                    sessionId: clean,
                                    existedBefore: false,
                                    snapshotFileName: nil
                                )
                                try persistManifest()
                            }
                            try fs.createDirectory(at: deletedDir, fileProtection: true)
                            let deletedAt = Date().timeIntervalSince1970
                            let tombstoneJSON = "{\"sessionId\":\"\(clean)\",\"deletedAt\":\(deletedAt)}"
                            try fs.writeAtomic(Data(tombstoneJSON.utf8), to: markerURL, fileProtection: true)
                        } catch {
                            let msg = "写入备份删除标记失败(\(clean)): \(error.localizedDescription)"
                            errors.append(msg)
                            failedCount += 1
                            performRollback(triggerError: msg)
                            return buildFinalReport(
                                importedCount: 0, overwrittenCount: 0, importedAsCopyCount: 0,
                                skippedDuplicateCount: skippedDuplicateCount, skippedConflictCount: skippedConflictCount,
                                skippedDeletedCount: skippedDeletedCount, failedCount: failedCount,
                                importedIds: [], outcomes: outcomes, errors: errors,
                                rolledBack: rolledBack, rollbackIncomplete: rollbackIncomplete, txId: txId
                            )
                        }
                    }
                }
            }
        }

        // P2-01: Transactionally restore standalone vehicle profiles (safe conflict policy: preserve local custom name by default).
        if let vpStore = vehicleProfileStore, !preview.vehicleProfilesInBackup.isEmpty {
            let sortedKeys = preview.vehicleProfilesInBackup.keys.sorted()
            for rawKey in sortedKeys {
                let key = VehicleProfileRegistryStore.normalizeKey(rawKey)
                let incomingName = (preview.vehicleProfilesInBackup[rawKey] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !key.isEmpty, !incomingName.isEmpty else { continue }
                do {
                    let currentMap = try vpStore.loadAllThrowing()
                    let existing = currentMap[key]
                    if let existing {
                        if existing.displayName == incomingName {
                            continue
                        }
                        if !plan.overwriteExistingVehicleProfiles {
                            // Safe conflict policy: preserve existing local custom display name.
                            continue
                        }
                    }
                    let expectedPrevDigest: String? = try existing.map {
                        try VehicleProfileRegistryStore.persistenceDigestHexThrowing($0)
                    }
                    let updated = VehicleProfileRecord(
                        vehicleKey: key,
                        displayName: incomingName,
                        batteryDeviceUUID: existing?.batteryDeviceUUID,
                        updatedAt: Date().timeIntervalSince1970
                    )
                    let updatedDigest = try VehicleProfileRegistryStore.persistenceDigestHexThrowing(updated)
                    var prevStateForTracking: PreMutationState<VehicleProfileRecord>? = nil
                    if manifest.vehicleProfileSnapshots[key] == nil {
                        if let existing {
                            prevStateForTracking = .present(existing)
                            let snapName = "veh_\(sanitizeFileComponent(key)).json"
                            try fs.writeAtomic(
                                try encoder.encode(existing),
                                to: vehicleProfilesDir.appendingPathComponent(snapName),
                                fileProtection: true
                            )
                            manifest.vehicleProfileSnapshots[key] = RestoreVehicleProfileSnapshot(
                                vehicleKey: key,
                                existedBefore: true,
                                snapshotFileName: snapName,
                                writtenDigest: updatedDigest,
                                writeSucceeded: false
                            )
                        } else {
                            prevStateForTracking = .absent
                            manifest.vehicleProfileSnapshots[key] = RestoreVehicleProfileSnapshot(
                                vehicleKey: key,
                                existedBefore: false,
                                snapshotFileName: nil,
                                writtenDigest: updatedDigest,
                                writeSucceeded: false
                            )
                        }
                        try persistManifest()
                    } else {
                        manifest.vehicleProfileSnapshots[key]?.writtenDigest = updatedDigest
                        try persistManifest()
                    }
                    if let hook = faultInjector?.onBeforeVehicleProfileSave {
                        try hook(key)
                    }
                    switch try vpStore.saveProfileForwardIfMatchingPreviousDigestThrowing(
                        updated,
                        for: key,
                        expectedPreviousDigest: expectedPrevDigest
                    ) {
                    case .written:
                        break
                    case .concurrentConflict:
                        throw TripPersistenceError.ioFailed(underlyingMessage: "车辆档案(\(key))在快照后已被外部并发创建或修改，已拒绝覆盖")
                    }
                    if let existingTracked = appliedVehicleProfileOriginals[key] {
                        appliedVehicleProfileOriginals[key] = (prev: existingTracked.prev, writtenDigest: updatedDigest)
                    } else if let prevState = prevStateForTracking {
                        appliedVehicleProfileOriginals[key] = (prev: prevState, writtenDigest: updatedDigest)
                    }
                    manifest.vehicleProfileSnapshots[key]?.writeSucceeded = true
                    try persistManifest()
                    restoredVehicleProfileCount += 1

                    if faultInjector?.onSimulateCrashAfterVehicleProfileSave == true {
                        return buildFinalReport(
                            importedCount: 0, overwrittenCount: 0, importedAsCopyCount: 0,
                            skippedDuplicateCount: skippedDuplicateCount, skippedConflictCount: skippedConflictCount,
                            skippedDeletedCount: skippedDeletedCount, failedCount: failedCount + 1,
                            importedIds: [], outcomes: outcomes,
                            errors: errors + ["模拟车辆档案写入后进程中断（已保留 RestoreTransactions/\(txId) 供启动恢复）"],
                            rolledBack: false, rollbackIncomplete: false,
                            committedDirCleanupPending: false, restoredVehicleProfileCount: 0, txId: txId
                        )
                    }
                } catch {
                    let msg = "恢复独立车辆档案失败(\(key)): \(error.localizedDescription)"
                    errors.append(msg)
                    failedCount += 1
                    performRollback(triggerError: msg)
                    return buildFinalReport(
                        importedCount: 0, overwrittenCount: 0, importedAsCopyCount: 0,
                        skippedDuplicateCount: skippedDuplicateCount, skippedConflictCount: skippedConflictCount,
                        skippedDeletedCount: skippedDeletedCount, failedCount: failedCount,
                        importedIds: [], outcomes: outcomes, errors: errors,
                        rolledBack: rolledBack, rollbackIncomplete: rollbackIncomplete,
                        committedDirCleanupPending: false, restoredVehicleProfileCount: 0, txId: txId
                    )
                }
            }
        }

        // P1-01 Stage 1: Durably persist `.committed` manifest FIRST.
        // If persisting `.committed` fails (e.g. ENOSPC), NEVER report success — roll back immediately.
        manifest.phase = .committed
        do {
            if let hook = faultInjector?.onBeforeCommitManifestWrite {
                try hook()
            }
            try persistManifest()
        } catch {
            let msg = "持久化已提交事务清单失败: \(error.localizedDescription)"
            errors.append(msg)
            failedCount += 1
            performRollback(triggerError: msg)
            return buildFinalReport(
                importedCount: 0,
                overwrittenCount: 0,
                importedAsCopyCount: 0,
                skippedDuplicateCount: skippedDuplicateCount,
                skippedConflictCount: skippedConflictCount,
                skippedDeletedCount: skippedDeletedCount,
                failedCount: failedCount,
                importedIds: [],
                outcomes: outcomes,
                errors: errors,
                rolledBack: rolledBack,
                rollbackIncomplete: rollbackIncomplete,
                committedDirCleanupPending: false,
                restoredVehicleProfileCount: 0,
                txId: txId
            )
        }

        // P1-01 Stage 2: `.committed` is durably on disk; clean up `txDir`.
        // If only directory removal fails, data is valid and startup recovery will silently clean up `txDir`.
        var committedDirCleanupPending = false
        do {
            if let hook = faultInjector?.onCommittedDirCleanup {
                try hook()
            }
            try fs.removeItem(at: txDir)
        } catch {
            committedDirCleanupPending = true
        }

        return buildFinalReport(
            importedCount: importedCount,
            overwrittenCount: overwrittenCount,
            importedAsCopyCount: importedAsCopyCount,
            skippedDuplicateCount: skippedDuplicateCount,
            skippedConflictCount: skippedConflictCount,
            skippedDeletedCount: skippedDeletedCount,
            failedCount: failedCount,
            importedIds: importedIds,
            outcomes: outcomes,
            errors: errors,
            rolledBack: rolledBack,
            rollbackIncomplete: rollbackIncomplete,
            committedDirCleanupPending: committedDirCleanupPending,
            restoredVehicleProfileCount: restoredVehicleProfileCount,
            txId: txId
        )
    }

    // MARK: - Startup Transaction Recovery (P1-01 / P1-02)

    /// Scans `RestoreTransactions/` for any interrupted transactions left by a crash or incomplete rollback.
    /// - `committed` / `rolledBack`: simply cleans up the leftover transaction directory.
    /// - `preparing` / `applying` / `rollingBack` / `rollbackIncomplete`: idempotently rolls back every
    ///   recorded mutation from disk snapshots, removing the directory ONLY when every step succeeds.
    @discardableResult
    public static func performStartupRecovery(
        in store: TripRecorderStore,
        sidecarStore: RideTripSidecarStore? = nil,
        manualMarkerStore: TripManualMarkerStore? = nil,
        vehicleProfileStore: VehicleProfileRegistryStore? = nil,
        syncGate: BackupRestoreSyncGate? = nil,
        faultInjector: BackupRestoreFaultInjector? = nil
    ) -> RestoreStartupRecoveryReport {
        var recoveryToken: UUID? = nil
        if let gate = syncGate {
            switch gate.tryBeginStartupRecovery() {
            case .success(let token):
                recoveryToken = token
            case .failure(let blockErr):
                return RestoreStartupRecoveryReport(
                    blockingIncompleteTxIds: ["__recovery_gate_busy__"],
                    errors: [blockErr.userFacingMessage]
                )
            }
        }
        executionLock.lock()
        var finalBlocked = false
        var finalBlockReason: String? = nil
        defer {
            executionLock.unlock()
            if let gate = syncGate, let token = recoveryToken {
                gate.endStartupRecovery(token, setBlocked: finalBlocked, reason: finalBlockReason)
            }
        }

        let fs = store.underlyingFileSystem
        let txRoot = store.directoryURL.appendingPathComponent(txRootFolderName, isDirectory: true)
        guard fs.fileExists(at: txRoot) else {
            finalBlocked = false
            finalBlockReason = nil
            return RestoreStartupRecoveryReport()
        }

        let entries: [URL]
        do {
            entries = try fs.contentsOfDirectory(at: txRoot)
        } catch {
            let msg = "读取 RestoreTransactions 目录失败: \(error.localizedDescription)"
            finalBlocked = true
            finalBlockReason = msg
            return RestoreStartupRecoveryReport(
                blockingIncompleteTxIds: ["__tx_root_unreadable__"],
                errors: [msg]
            )
        }

        let decoder = JSONDecoder()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]

        var recoveredTxIds: [String] = []
        var blockingIncompleteTxIds: [String] = []
        var committedCleanupPendingTxIds: [String] = []
        var errors: [String] = []

        for txDir in entries {
            let manifestURL = txDir.appendingPathComponent(manifestFileName)
            guard fs.fileExists(at: manifestURL) else {
                continue
            }

            let manifestData: Data
            var manifest: RestoreTransactionManifest
            do {
                manifestData = try fs.readData(from: manifestURL)
                manifest = try decoder.decode(RestoreTransactionManifest.self, from: manifestData)
            } catch {
                blockingIncompleteTxIds.append(txDir.lastPathComponent)
                errors.append("恢复事务 manifest 无法读取(\(txDir.lastPathComponent)): \(error.localizedDescription)")
                continue
            }

            if manifest.phase == .committed || manifest.phase == .rolledBack {
                do {
                    if let hook = faultInjector?.onCommittedDirCleanup {
                        try hook()
                    }
                    try fs.removeItem(at: txDir)
                    recoveredTxIds.append(manifest.txId)
                } catch {
                    committedCleanupPendingTxIds.append(manifest.txId)
                    errors.append("清理已完成事务目录失败(\(manifest.txId)): \(error.localizedDescription)")
                }
                continue
            }

            let originalsDir = txDir.appendingPathComponent(originalsFolderName, isDirectory: true)
            let sidecarsDir = txDir.appendingPathComponent(sidecarsFolderName, isDirectory: true)
            let markersDir = txDir.appendingPathComponent(markersFolderName, isDirectory: true)
            let tombstonesDir = txDir.appendingPathComponent(tombstonesFolderName, isDirectory: true)
            let vehicleProfilesDir = txDir.appendingPathComponent(vehicleProfilesFolderName, isDirectory: true)

            var hadError = false
            manifest.phase = .rollingBack
            manifest.updatedAt = Date().timeIntervalSince1970
            do {
                try fs.writeAtomic(try encoder.encode(manifest), to: manifestURL, fileProtection: true)
            } catch {
                hadError = true
                errors.append("启动恢复写入回滚中状态 manifest 失败(\(manifest.txId)): \(error.localizedDescription)")
            }

            // 1. Roll back ONLY trips that have an explicit persisted pre-mutation snapshot entry.
            // P0-01: NEVER delete trip IDs that only appear in `plannedTripIds` without a snapshot entry,
            // because unprocessed planned overwrite targets are pre-existing user trips!
            // P1-01: Use version/hash-verified conditional rollback so concurrent external writes are preserved.
            for (tid, snap) in manifest.tripSnapshots {
                if snap.existedBefore {
                    guard let fileName = snap.snapshotFileName else {
                        hadError = true
                        errors.append("启动恢复发现原行程快照元数据缺失(\(tid))，已保留现场")
                        continue
                    }
                    let snapURL = originalsDir.appendingPathComponent(fileName)
                    let original: RecordedTrip
                    do {
                        let raw = try fs.readData(from: snapURL)
                        original = try decoder.decode(RecordedTrip.self, from: raw)
                    } catch {
                        hadError = true
                        errors.append("启动恢复读取原行程快照失败(\(tid)): \(error.localizedDescription)")
                        continue
                    }
                    let originalHash: String
                    do {
                        originalHash = try TripRecorderStore.localPersistenceDigestHexThrowing(original)
                    } catch {
                        hadError = true
                        errors.append("启动恢复计算原行程完整摘要失败(\(tid)): \(error.localizedDescription)")
                        continue
                    }
                    if snap.writtenDigestAlgorithm == .localFullPersistenceV1, let writtenHash = snap.writtenCanonicalHash {
                        switch store.saveIfMatchingLocalDigest(
                            original,
                            expectedLocalDigest: writtenHash,
                            bypassMinimumDistance: true,
                            notifySyncHooks: false
                        ) {
                        case .success:
                            break
                        case .failure(.hashMismatch(_, let actualHash)):
                            if actualHash == originalHash {
                                // Already at original version (either crashed before write or already restored).
                                break
                            }
                            errors.append("启动恢复跳过覆盖行程(\(tid))：检测到外部已修改该记录，已保留外部最新版本")
                        case .failure(.notFound):
                            errors.append("启动恢复跳过覆盖行程(\(tid))：记录已被外部移除，未重新复活")
                        case .failure(let err):
                            hadError = true
                            errors.append("启动恢复还原原行程失败(\(tid)): \(err.localizedDescription)")
                        }
                    } else {
                        // Legacy manifest using incomplete cloud digest (`cloud_canonical_v2` / `nil`):
                        // ONLY safe to skip if disk is already bit-for-bit identical to the original snapshot;
                        // otherwise ownership is ambiguous -> preserve snapshot & keep blocking sync (NEVER falsely report success).
                        switch store.findValidFormalTrip(sessionId: tid) {
                        case .valid(let current):
                            let currentDigest = try? TripRecorderStore.localPersistenceDigestHexThrowing(current)
                            if currentDigest == originalHash {
                                break
                            }
                            hadError = true
                            errors.append("启动恢复检测到旧版云摘要事务清单(\(tid))，无法确认扩展字段归属，已保留现场并暂停同步")
                        case .notFound:
                            hadError = true
                            errors.append("启动恢复检测到旧版云摘要事务清单(\(tid))且当前行程缺失，已保留快照现场并暂停同步")
                        case .corrupted(let reason):
                            hadError = true
                            errors.append("启动恢复检测到行程损坏(\(tid)): \(reason)")
                        case .ioFailure(let err):
                            hadError = true
                            errors.append("启动恢复读取行程失败(\(tid)): \(err.userFacingMessage)")
                        }
                    }
                } else {
                    // Explicitly snapshotted as absent before this transaction -> eligible for rollback deletion
                    // ONLY when backed by an explicit full local digest (`local_full_persistence_v1`).
                    if snap.writtenDigestAlgorithm == .localFullPersistenceV1, let writtenHash = snap.writtenCanonicalHash {
                        switch store.deleteIfMatchingLocalDigest(
                            tripId: tid,
                            expectedLocalDigest: writtenHash,
                            notifySyncHooks: false
                        ) {
                        case .success:
                            break
                        case .failure(.hashMismatch):
                            errors.append("启动恢复跳过删除新建行程(\(tid))：检测到外部已修改该记录，已保留外部修改")
                        case .failure(let err):
                            hadError = true
                            errors.append("启动恢复删除新建行程失败(\(tid)): \(err.localizedDescription)")
                        }
                    } else {
                        switch store.findValidFormalTrip(sessionId: tid) {
                        case .notFound:
                            break
                        case .valid:
                            hadError = true
                            errors.append("启动恢复检测到旧版云摘要新建清单(\(tid))，归属不明拒绝误删，已保留现场并暂停同步")
                        case .corrupted(let reason):
                            hadError = true
                            errors.append("启动恢复检测到行程损坏(\(tid)): \(reason)")
                        case .ioFailure(let err):
                            hadError = true
                            errors.append("启动恢复读取行程失败(\(tid)): \(err.userFacingMessage)")
                        }
                    }
                }
            }

            // 2. Roll back sidecars (version-protected CAS: preserve external modifications)
            if let scStore = sidecarStore {
                for (tid, snap) in manifest.sidecarSnapshots {
                    do {
                        let replacement: RideTripSidecarMetadata?
                        if snap.existedBefore {
                            guard let fileName = snap.snapshotFileName else {
                                hadError = true
                                errors.append("启动恢复发现 Sidecar 快照元数据缺失(\(tid))，已保留现场")
                                continue
                            }
                            let raw = try fs.readData(from: sidecarsDir.appendingPathComponent(fileName))
                            replacement = try decoder.decode(RideTripSidecarMetadata.self, from: raw)
                        } else {
                            replacement = nil
                        }
                        if let writtenDigest = snap.writtenDigest {
                            let applied = try scStore.replaceMetadataIfMatchingDigestThrowing(
                                replacement,
                                for: tid,
                                expectedCurrentDigest: writtenDigest
                            )
                            if !applied {
                                errors.append("启动恢复跳过还原 Sidecar(\(tid))：检测到外部已修改该记录，已保留外部最新版本")
                            }
                        } else {
                            // Legacy snapshot without writtenDigest: skip ONLY if already at original state;
                            // otherwise ownership is unverified -> refuse to write, preserve snapshot & block sync.
                            let currentMeta = try scStore.allMetadataThrowing()[tid]
                            if let replacement {
                                if let currentMeta,
                                   try RideTripSidecarStore.persistenceDigestHexThrowing(currentMeta)
                                    == RideTripSidecarStore.persistenceDigestHexThrowing(replacement) {
                                    // Already identical to original snapshot (idempotent).
                                } else {
                                    hadError = true
                                    errors.append("启动恢复检测到缺少写入摘要的旧 Sidecar 快照(\(tid))，归属不明禁止覆写，已保留现场并暂停同步")
                                }
                            } else {
                                if currentMeta == nil {
                                    // Already absent (idempotent).
                                } else {
                                    hadError = true
                                    errors.append("启动恢复检测到缺少写入摘要的旧新建 Sidecar 快照(\(tid))，归属不明禁止删除，已保留现场并暂停同步")
                                }
                            }
                        }
                    } catch {
                        hadError = true
                        errors.append("启动恢复还原 Sidecar 失败(\(tid)): \(error.localizedDescription)")
                    }
                }
            } else if !manifest.sidecarSnapshots.isEmpty {
                hadError = true
                errors.append("启动恢复缺少 sidecarStore(\(manifest.txId))，已保留事务现场")
            }

            // 3. Roll back manual markers (single-step atomic CAS; NEVER delete-then-import)
            if let mkStore = manualMarkerStore {
                for (mkId, snap) in manifest.markerSnapshots {
                    do {
                        if snap.existedBefore {
                            guard let fileName = snap.snapshotFileName else {
                                hadError = true
                                errors.append("启动恢复发现手动打点快照元数据缺失(\(mkId))，已保留现场")
                                continue
                            }
                            let raw = try fs.readData(from: markersDir.appendingPathComponent(fileName))
                            let prev = try decoder.decode(TripManualMarker.self, from: raw)
                            if let writtenDigest = snap.writtenDigest {
                                let applied = try mkStore.restoreMarkerIfMatchingDigestThrowing(
                                    prev,
                                    expectedCurrentDigest: writtenDigest
                                )
                                if !applied {
                                    errors.append("启动恢复跳过还原手动打点(\(mkId))：检测到外部已修改该记录，已保留外部最新版本")
                                }
                            } else {
                                // Legacy snapshot without writtenDigest: skip ONLY if already identical to original;
                                // NEVER self-verify using current digest or overwrite blindly.
                                if let cur = mkStore.marker(id: mkId),
                                   try TripManualMarkerStore.persistenceDigestHexThrowing(cur)
                                    == TripManualMarkerStore.persistenceDigestHexThrowing(prev) {
                                    // Already at original state (idempotent).
                                } else {
                                    hadError = true
                                    errors.append("启动恢复检测到缺少写入摘要的旧手动打点快照(\(mkId))，归属不明禁止覆写，已保留现场并暂停同步")
                                }
                            }
                        } else {
                            if let hook = faultInjector?.onRollbackDeleteMarker {
                                try hook(mkId)
                            }
                            if let writtenDigest = snap.writtenDigest {
                                let deleted = try mkStore.deleteMarkerIfMatchingDigestThrowing(
                                    id: mkId,
                                    expectedCurrentDigest: writtenDigest
                                )
                                if !deleted {
                                    errors.append("启动恢复跳过删除手动打点(\(mkId))：检测到外部已修改该记录，已保留外部修改")
                                }
                            } else {
                                // Legacy snapshot without writtenDigest for previously absent marker:
                                // skip ONLY if already absent; otherwise refuse to delete blindly.
                                if mkStore.marker(id: mkId) == nil {
                                    // Already absent (idempotent).
                                } else {
                                    hadError = true
                                    errors.append("启动恢复检测到缺少写入摘要的旧新建手动打点快照(\(mkId))，归属不明禁止删除，已保留现场并暂停同步")
                                }
                            }
                        }
                    } catch {
                        hadError = true
                        errors.append("启动恢复手动打点失败(\(mkId)): \(error.localizedDescription)")
                    }
                }
            } else if !manifest.markerSnapshots.isEmpty {
                hadError = true
                errors.append("启动恢复缺少 manualMarkerStore(\(manifest.txId))，已保留事务现场")
            }

            // 4. Roll back tombstones
            for (sid, snap) in manifest.tombstoneSnapshots {
                let tombstoneURL = tombstoneFileURL(for: sid, in: store.directoryURL)
                do {
                    if snap.existedBefore, let fileName = snap.snapshotFileName {
                        let raw = try fs.readData(from: tombstonesDir.appendingPathComponent(fileName))
                        try fs.createDirectory(at: tombstoneURL.deletingLastPathComponent(), fileProtection: true)
                        try fs.writeAtomic(raw, to: tombstoneURL, fileProtection: true)
                    } else if fs.fileExists(at: tombstoneURL) {
                        try fs.removeItem(at: tombstoneURL)
                    }
                } catch {
                    hadError = true
                    errors.append("启动恢复删除标记失败(\(sid)): \(error.localizedDescription)")
                }
            }

            // 5. Roll back standalone vehicle profiles (version-protected CAS: preserve external modifications)
            if let vpStore = vehicleProfileStore {
                for (vehKey, snap) in manifest.vehicleProfileSnapshots {
                    do {
                        let replacement: VehicleProfileRecord?
                        if snap.existedBefore {
                            guard let fileName = snap.snapshotFileName else {
                                hadError = true
                                errors.append("启动恢复发现车辆档案快照元数据缺失(\(vehKey))，已保留现场")
                                continue
                            }
                            let raw = try fs.readData(from: vehicleProfilesDir.appendingPathComponent(fileName))
                            replacement = try decoder.decode(VehicleProfileRecord.self, from: raw)
                        } else {
                            replacement = nil
                        }
                        if let writtenDigest = snap.writtenDigest {
                            let applied = try vpStore.replaceProfileIfMatchingDigestThrowing(
                                replacement,
                                for: vehKey,
                                expectedCurrentDigest: writtenDigest
                            )
                            if !applied {
                                errors.append("启动恢复跳过还原独立车辆档案(\(vehKey))：检测到外部已修改该记录，已保留外部最新版本")
                            }
                        } else {
                            // Legacy snapshot without writtenDigest: skip ONLY if already at original state;
                            // otherwise ownership is unverified -> refuse to write/delete, preserve snapshot & block sync.
                            let normKey = VehicleProfileRegistryStore.normalizeKey(vehKey)
                            let currentRec = try vpStore.loadAllThrowing()[normKey]
                            if let replacement {
                                if let currentRec,
                                   try VehicleProfileRegistryStore.persistenceDigestHexThrowing(currentRec)
                                    == VehicleProfileRegistryStore.persistenceDigestHexThrowing(replacement) {
                                    // Already identical to original snapshot (idempotent).
                                } else {
                                    hadError = true
                                    errors.append("启动恢复检测到缺少写入摘要的旧车辆档案快照(\(vehKey))，归属不明禁止覆写，已保留现场并暂停同步")
                                }
                            } else {
                                if currentRec == nil {
                                    // Already absent (idempotent).
                                } else {
                                    hadError = true
                                    errors.append("启动恢复检测到缺少写入摘要的旧新建车辆档案快照(\(vehKey))，归属不明禁止删除，已保留现场并暂停同步")
                                }
                            }
                        }
                    } catch {
                        hadError = true
                        errors.append("启动恢复独立车辆档案失败(\(vehKey)): \(error.localizedDescription)")
                    }
                }
            } else if !manifest.vehicleProfileSnapshots.isEmpty {
                hadError = true
                errors.append("启动恢复缺少 vehicleProfileStore(\(manifest.txId))，已保留事务现场")
            }

            if !hadError {
                manifest.phase = .rolledBack
                manifest.updatedAt = Date().timeIntervalSince1970
                do {
                    try fs.writeAtomic(try encoder.encode(manifest), to: manifestURL, fileProtection: true)
                } catch {
                    hadError = true
                    errors.append("启动恢复写入已回滚状态 manifest 失败(\(manifest.txId)): \(error.localizedDescription)")
                }
                if !hadError {
                    do {
                        try fs.removeItem(at: txDir)
                        recoveredTxIds.append(manifest.txId)
                    } catch {
                        committedCleanupPendingTxIds.append(manifest.txId)
                        errors.append("启动恢复清理已回滚目录失败(\(manifest.txId)): \(error.localizedDescription)")
                    }
                }
            }
            if hadError {
                manifest.phase = .rollbackIncomplete
                manifest.updatedAt = Date().timeIntervalSince1970
                do {
                    try fs.writeAtomic(try encoder.encode(manifest), to: manifestURL, fileProtection: true)
                } catch {
                    errors.append("启动恢复写入未完成回滚状态 manifest 失败(\(manifest.txId)): \(error.localizedDescription)")
                }
                blockingIncompleteTxIds.append(manifest.txId)
            }
        }

        if blockingIncompleteTxIds.isEmpty {
            finalBlocked = false
            finalBlockReason = nil
        } else {
            finalBlocked = true
            finalBlockReason = errors.first ?? "存在未完成回滚的恢复事务"
        }

        return RestoreStartupRecoveryReport(
            recoveredTxIds: recoveredTxIds,
            blockingIncompleteTxIds: blockingIncompleteTxIds,
            committedCleanupPendingTxIds: committedCleanupPendingTxIds,
            errors: errors
        )
    }

    // MARK: - Internal Parsing & Classification Helpers (P2-01 / P2-02)

    private struct ParsedEntry {
        let index: Int
        let rawId: String?
        let trip: RecordedTrip?
        let estimatedBytes: Int
        let errorReason: String?
    }

    private struct ParsedBackup {
        let detectedFormat: String
        let bundleVersion: Int?
        let exportedAt: TimeInterval?
        let sourcePlatform: String?
        let isVersionSupported: Bool
        let entries: [ParsedEntry]
        let deletedSessionIds: [String]
        let sidecars: [String: RideTripSidecarMetadata]
        let manualMarkers: [TripManualMarker]
        let vehicleProfiles: [String: String]
        let associatedDataWarnings: [String]
    }

    private static func parseBackupData(data: Data, fileName: String?) -> ParsedBackup {
        let trimmedPrefix = String(decoding: data.prefix(64), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let ext = fileName.map { URL(fileURLWithPath: $0).pathExtension.lowercased() } ?? ""

        // 1. JSON path
        if trimmedPrefix.hasPrefix("{") || ext == "json" {
            if let rootObj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
               let rawTrips = rootObj["trips"] as? [Any],
               let bundleVersion = rootObj["bundleVersion"] as? Int {
                let isSupported = bundleVersion >= 1 && bundleVersion <= ExtendedTripBackupBundle.maxSupportedBundleVersion
                let exportedAt = rootObj["exportedAt"] as? TimeInterval
                let sourcePlatform = rootObj["sourcePlatform"] as? String
                var associatedWarnings: [String] = []

                // Strict validation of deletedSessionIds tombstones
                var deletedIds: [String] = []
                if let rawDeleted = rootObj["deletedSessionIds"] {
                    if let arr = rawDeleted as? [Any] {
                        for item in arr {
                            if let s = item as? String {
                                let clean = s.trimmingCharacters(in: .whitespacesAndNewlines)
                                if !clean.isEmpty {
                                    deletedIds.append(clean)
                                } else {
                                    associatedWarnings.append("deletedSessionIds 包含空字符串")
                                }
                            } else {
                                associatedWarnings.append("deletedSessionIds 包含非法非字符串条目")
                            }
                        }
                    } else {
                        associatedWarnings.append("deletedSessionIds 字段格式损坏（非数组）")
                    }
                }

                // Strict validation of sidecars
                var sidecars: [String: RideTripSidecarMetadata] = [:]
                if let rawSidecars = rootObj["sidecars"], !(rawSidecars is NSNull) {
                    if JSONSerialization.isValidJSONObject(rawSidecars),
                       let scData = try? JSONSerialization.data(withJSONObject: rawSidecars),
                       let decoded = try? JSONDecoder().decode([String: RideTripSidecarMetadata].self, from: scData) {
                        sidecars = decoded
                    } else {
                        associatedWarnings.append("sidecars 扩展元数据损坏或无法解析")
                    }
                }

                // Strict validation of manualMarkers (including duplicate marker ID detection)
                var markers: [TripManualMarker] = []
                if let rawMarkers = rootObj["manualMarkers"], !(rawMarkers is NSNull) {
                    if JSONSerialization.isValidJSONObject(rawMarkers),
                       let mkData = try? JSONSerialization.data(withJSONObject: rawMarkers),
                       let decoded = try? JSONDecoder().decode([TripManualMarker].self, from: mkData) {
                        var seenMarkerIds = Set<String>()
                        for m in decoded {
                            if seenMarkerIds.contains(m.id) {
                                associatedWarnings.append("manualMarkers 存在重复 ID：\(m.id)")
                            } else {
                                seenMarkerIds.insert(m.id)
                                markers.append(m)
                            }
                        }
                    } else {
                        associatedWarnings.append("manualMarkers 手动打点数据损坏或无法解析")
                    }
                }

                // Strict validation of vehicleProfiles
                var vehicleProfiles: [String: String] = [:]
                if let rawProfiles = rootObj["vehicleProfiles"], !(rawProfiles is NSNull) {
                    if let dict = rawProfiles as? [String: String] {
                        vehicleProfiles = dict
                    } else {
                        associatedWarnings.append("vehicleProfiles 车辆档案映射损坏")
                    }
                }

                var entries: [ParsedEntry] = []
                var seenTripIds = Set<String>()
                entries.reserveCapacity(rawTrips.count)
                for (i, elem) in rawTrips.enumerated() {
                    // P2-02: Never pass non-object/non-container elements (`null`, numbers, strings, bools, arrays) to JSONSerialization.data!
                    guard let object = elem as? [String: Any],
                          JSONSerialization.isValidJSONObject(object) else {
                        entries.append(
                            ParsedEntry(
                                index: i,
                                rawId: "corrupted-\(i)",
                                trip: nil,
                                estimatedBytes: 0,
                                errorReason: "备份包内第 \(i + 1) 条行程不是合法的 JSON 对象"
                            )
                        )
                        continue
                    }

                    let elemData = try? JSONSerialization.data(withJSONObject: object)
                    let rawId = (object["summary"] as? [String: Any])?["id"] as? String
                        ?? object["id"] as? String

                    if let elemData, let decoded = TripRecorderStore.decodeValidTrip(from: elemData) {
                        if seenTripIds.contains(decoded.id) {
                            entries.append(
                                ParsedEntry(
                                    index: i,
                                    rawId: decoded.id,
                                    trip: nil,
                                    estimatedBytes: elemData.count,
                                    errorReason: "备份包内存在重复行程 ID：\(decoded.id)"
                                )
                            )
                        } else {
                            seenTripIds.insert(decoded.id)
                            entries.append(
                                ParsedEntry(
                                    index: i,
                                    rawId: decoded.id,
                                    trip: decoded,
                                    estimatedBytes: elemData.count,
                                    errorReason: nil
                                )
                            )
                        }
                    } else {
                        entries.append(
                            ParsedEntry(
                                index: i,
                                rawId: rawId ?? "corrupted-\(i)",
                                trip: nil,
                                estimatedBytes: elemData?.count ?? 0,
                                errorReason: "备份包内第 \(i + 1) 条行程解析失败或字段无效"
                            )
                        )
                    }
                }

                return ParsedBackup(
                    detectedFormat: "backup_bundle",
                    bundleVersion: bundleVersion,
                    exportedAt: exportedAt,
                    sourcePlatform: sourcePlatform,
                    isVersionSupported: isSupported,
                    entries: entries,
                    deletedSessionIds: deletedIds,
                    sidecars: sidecars,
                    manualMarkers: markers,
                    vehicleProfiles: vehicleProfiles,
                    associatedDataWarnings: associatedWarnings
                )
            }

            if let singleTrip = TripRecorderStore.decodeValidTrip(from: data) {
                return ParsedBackup(
                    detectedFormat: "single_trip",
                    bundleVersion: nil,
                    exportedAt: singleTrip.summary.updatedAt ?? singleTrip.summary.endedAt,
                    sourcePlatform: nil,
                    isVersionSupported: true,
                    entries: [ParsedEntry(index: 0, rawId: singleTrip.id, trip: singleTrip, estimatedBytes: data.count, errorReason: nil)],
                    deletedSessionIds: [],
                    sidecars: [:],
                    manualMarkers: [],
                    vehicleProfiles: [:],
                    associatedDataWarnings: []
                )
            }

            if !trimmedPrefix.hasPrefix("<") {
                return ParsedBackup(
                    detectedFormat: "unknown",
                    bundleVersion: nil,
                    exportedAt: nil,
                    sourcePlatform: nil,
                    isVersionSupported: false,
                    entries: [ParsedEntry(index: 0, rawId: nil, trip: nil, estimatedBytes: data.count, errorReason: "JSON 解析失败或不符合 NinebotDash 备份格式")],
                    deletedSessionIds: [],
                    sidecars: [:],
                    manualMarkers: [],
                    vehicleProfiles: [:],
                    associatedDataWarnings: []
                )
            }
        }

        // 2. GPX 1.1 path
        if trimmedPrefix.hasPrefix("<") || ext == "gpx" {
            switch GPXTripParser.parse(data: data, fileName: fileName) {
            case .success(let gpxTrip):
                return ParsedBackup(
                    detectedFormat: "gpx",
                    bundleVersion: nil,
                    exportedAt: gpxTrip.summary.endedAt,
                    sourcePlatform: "gpx",
                    isVersionSupported: true,
                    entries: [ParsedEntry(index: 0, rawId: gpxTrip.id, trip: gpxTrip, estimatedBytes: data.count, errorReason: nil)],
                    deletedSessionIds: [],
                    sidecars: [:],
                    manualMarkers: [],
                    vehicleProfiles: [:],
                    associatedDataWarnings: []
                )
            case .failure(let err):
                return ParsedBackup(
                    detectedFormat: "gpx",
                    bundleVersion: nil,
                    exportedAt: nil,
                    sourcePlatform: "gpx",
                    isVersionSupported: true,
                    entries: [ParsedEntry(index: 0, rawId: nil, trip: nil, estimatedBytes: data.count, errorReason: err.localizedDescription)],
                    deletedSessionIds: [],
                    sidecars: [:],
                    manualMarkers: [],
                    vehicleProfiles: [:],
                    associatedDataWarnings: []
                )
            }
        }

        // 3. CSV path (P2-01: read-only preview & segmented restore)
        if ext == "csv" || looksLikeCSV(trimmedPrefix) {
            switch parseCSVTrip(data: data, fileName: fileName) {
            case .success(let csvTrip):
                return ParsedBackup(
                    detectedFormat: "csv",
                    bundleVersion: nil,
                    exportedAt: csvTrip.summary.endedAt,
                    sourcePlatform: "csv",
                    isVersionSupported: true,
                    entries: [ParsedEntry(index: 0, rawId: csvTrip.id, trip: csvTrip, estimatedBytes: data.count, errorReason: nil)],
                    deletedSessionIds: [],
                    sidecars: [:],
                    manualMarkers: [],
                    vehicleProfiles: [:],
                    associatedDataWarnings: []
                )
            case .failure(let err):
                return ParsedBackup(
                    detectedFormat: "csv",
                    bundleVersion: nil,
                    exportedAt: nil,
                    sourcePlatform: "csv",
                    isVersionSupported: true,
                    entries: [ParsedEntry(index: 0, rawId: nil, trip: nil, estimatedBytes: data.count, errorReason: err.message)],
                    deletedSessionIds: [],
                    sidecars: [:],
                    manualMarkers: [],
                    vehicleProfiles: [:],
                    associatedDataWarnings: []
                )
            }
        }

        return ParsedBackup(
            detectedFormat: "unknown",
            bundleVersion: nil,
            exportedAt: nil,
            sourcePlatform: nil,
            isVersionSupported: false,
            entries: [ParsedEntry(index: 0, rawId: nil, trip: nil, estimatedBytes: data.count, errorReason: "不支持的备份文件格式")],
            deletedSessionIds: [],
            sidecars: [:],
            manualMarkers: [],
            vehicleProfiles: [:],
            associatedDataWarnings: []
        )
    }

    // MARK: - CSV Parser (P2-01)

    private struct CSVParseFailure: Error {
        let message: String
    }

    private static func looksLikeCSV(_ prefix: String) -> Bool {
        let lower = prefix.lowercased()
        return (lower.contains("lat") || lower.contains("latitude"))
            && (lower.contains("lon") || lower.contains("lng") || lower.contains("longitude"))
            && lower.contains(",")
    }

    /// RFC4180-compatible CSV line splitter handling quoting, escaped double quotes (`""`), and LF/CRLF.
    private static func splitCSVRecords(_ rawText: String) -> [[String]] {
        // Normalize CRLF / CR to LF first because Swift treats "\r\n" as a single grapheme Character.
        let text = rawText.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        var records: [[String]] = []
        var row: [String] = []
        var field = ""
        var inQuotes = false
        var idx = text.startIndex

        while idx < text.endIndex {
            let ch = text[idx]
            if inQuotes {
                if ch == "\"" {
                    let nextIdx = text.index(after: idx)
                    if nextIdx < text.endIndex && text[nextIdx] == "\"" {
                        field.append("\"")
                        idx = text.index(after: nextIdx)
                        continue
                    } else {
                        inQuotes = false
                    }
                } else {
                    field.append(ch)
                }
            } else {
                if ch == "\"" {
                    inQuotes = true
                } else if ch == "," {
                    row.append(field)
                    field = ""
                } else if ch == "\r" {
                    row.append(field)
                    field = ""
                    if !row.allSatisfy({ $0.trimmingCharacters(in: .whitespaces).isEmpty }) {
                        records.append(row)
                    }
                    row = []
                    let nextIdx = text.index(after: idx)
                    if nextIdx < text.endIndex && text[nextIdx] == "\n" {
                        idx = text.index(after: nextIdx)
                        continue
                    }
                } else if ch == "\n" {
                    row.append(field)
                    field = ""
                    if !row.allSatisfy({ $0.trimmingCharacters(in: .whitespaces).isEmpty }) {
                        records.append(row)
                    }
                    row = []
                } else {
                    field.append(ch)
                }
            }
            idx = text.index(after: idx)
        }
        row.append(field)
        if !row.allSatisfy({ $0.trimmingCharacters(in: .whitespaces).isEmpty }) {
            records.append(row)
        }
        return records
    }

    private static func parseCSVTrip(data: Data, fileName: String?) -> Result<RecordedTrip, CSVParseFailure> {
        guard !data.isEmpty else {
            return .failure(CSVParseFailure(message: "CSV 文件为空"))
        }
        var rawText = String(decoding: data, as: UTF8.self)
        // Strip optional UTF-8 BOM
        if rawText.hasPrefix("\u{FEFF}") {
            rawText.removeFirst()
        }
        let rows = splitCSVRecords(rawText)
        guard rows.count >= 2 else {
            return .failure(CSVParseFailure(message: "CSV 缺少表头或有效数据行"))
        }

        let headers = rows[0].map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        func colIndex(_ aliases: [String]) -> Int? {
            for alias in aliases {
                if let idx = headers.firstIndex(of: alias) {
                    return idx
                }
            }
            return nil
        }

        guard let tsIdx = colIndex(["timestamp", "timestamp_unix", "timestamp_iso", "time", "timestamp_sec", "ts"]),
              let latIdx = colIndex(["lat", "latitude", "lat_wgs84"]),
              let lonIdx = colIndex(["lon", "lng", "longitude", "lon_wgs84"]) else {
            return .failure(CSVParseFailure(message: "CSV 缺少必需列（timestamp, latitude, longitude）"))
        }

        let segIdx = colIndex(["segment_index", "segment", "seg_index"])
        let altIdx = colIndex(["altitude_m", "altitude", "alt", "ele"])
        let speedIdx = colIndex(["speed_kmh", "speed"])
        let powerIdx = colIndex(["power_w", "power_watts", "power"])
        let voltIdx = colIndex(["voltage_v", "voltage"])
        let currIdx = colIndex(["current_a", "current"])
        let socIdx = colIndex(["soc_percent", "soc_pct", "soc"])
        let deltaIdx = colIndex(["cell_delta_mv", "delta_mv"])
        let gearIdx = colIndex(["gear_raw", "gear"])

        let isoFormatter = ISO8601DateFormatter()
        isoFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let isoPlain = ISO8601DateFormatter()
        isoPlain.formatOptions = [.withInternetDateTime]

        func parseTime(_ s: String) -> TimeInterval? {
            let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
            if let num = Double(trimmed), num.isFinite {
                return num
            }
            if let d = isoFormatter.date(from: trimmed) ?? isoPlain.date(from: trimmed) {
                return d.timeIntervalSince1970
            }
            return nil
        }

        var trackPoints: [TripTrackPoint] = []
        var segmentIndices: [Int] = []
        var invalidRowCount = 0

        for row in rows.dropFirst() {
            let maxReq = max(tsIdx, max(latIdx, lonIdx))
            guard row.count > maxReq else {
                invalidRowCount += 1
                continue
            }
            guard let ts = parseTime(row[tsIdx]),
                  let lat = Double(row[latIdx].trimmingCharacters(in: .whitespacesAndNewlines)),
                  let lon = Double(row[lonIdx].trimmingCharacters(in: .whitespacesAndNewlines)),
                  TripGeoMath.isValidCoordinate(latitude: lat, longitude: lon) else {
                invalidRowCount += 1
                continue
            }

            let segNum: Int
            if let segIdx, segIdx < row.count, let sInt = Int(row[segIdx].trimmingCharacters(in: .whitespacesAndNewlines)) {
                segNum = sInt
            } else {
                segNum = 0
            }

            func optDouble(_ i: Int?) -> Double? {
                guard let i, i < row.count else { return nil }
                let s = row[i].trimmingCharacters(in: .whitespacesAndNewlines)
                guard !s.isEmpty, let v = Double(s), v.isFinite else { return nil }
                return v
            }
            func optInt(_ i: Int?) -> Int? {
                guard let i, i < row.count else { return nil }
                let s = row[i].trimmingCharacters(in: .whitespacesAndNewlines)
                guard !s.isEmpty, let v = Int(s) else { return nil }
                return v
            }

            let pt = TripTrackPoint(
                timestamp: ts,
                latitude: lat,
                longitude: lon,
                altitudeMeters: optDouble(altIdx) ?? 0.0,
                speedKmh: optDouble(speedIdx).flatMap { $0 >= 0 ? $0 : nil } ?? -1.0,
                powerWatts: optDouble(powerIdx),
                cellDeltaMv: optInt(deltaIdx),
                voltageV: optDouble(voltIdx),
                currentA: optDouble(currIdx),
                socPercent: optInt(socIdx),
                gearRaw: optInt(gearIdx)
            )
            trackPoints.append(pt)
            segmentIndices.append(segNum)
        }

        if invalidRowCount > 0 && trackPoints.isEmpty {
            return .failure(CSVParseFailure(message: "CSV 所有数据行坐标或时间戳均无效（\(invalidRowCount) 行）"))
        }
        guard !trackPoints.isEmpty else {
            return .failure(CSVParseFailure(message: "CSV 未包含任何有效轨迹点"))
        }
        if invalidRowCount > 0 {
            return .failure(CSVParseFailure(message: "CSV 包含 \(invalidRowCount) 行无效坐标或损坏记录"))
        }

        // Group contiguous runs by segment_index (never bridge across segment breaks!)
        var segments: [TripSegmentDescriptor] = []
        var totalDistanceMeters = 0.0
        var maxSpeedKmh = 0.0
        var peakPowerW = 0.0
        var peakRegenW = 0.0

        var runStartIdx = 0
        var runDistanceMeters = 0.0
        var prevSegEndTs: TimeInterval? = nil
        var totalSegmentDurationSec = 0.0
        for i in 0..<trackPoints.count {
            let pt = trackPoints[i]
            if pt.speedKmh.isFinite && pt.speedKmh > maxSpeedKmh {
                maxSpeedKmh = pt.speedKmh
            }
            if let p = pt.powerWatts {
                if p > peakPowerW { peakPowerW = p }
                if p < 0 && (-p) > peakRegenW { peakRegenW = -p }
            }

            let isSameSegAsPrev = i > 0 && segmentIndices[i] == segmentIndices[i - 1]
            if isSameSegAsPrev {
                let prev = trackPoints[i - 1]
                let stepM = TripGeoMath.haversineMeters(lat1: prev.latitude, lon1: prev.longitude, lat2: pt.latitude, lon2: pt.longitude)
                if stepM.isFinite && stepM < 5000.0 {
                    totalDistanceMeters += stepM
                    runDistanceMeters += stepM
                }
            }

            let isRunEnd = (i == trackPoints.count - 1) || (segmentIndices[i + 1] != segmentIndices[i])
            if isRunEnd {
                let firstPt = trackPoints[runStartIdx]
                let lastPt = trackPoints[i]
                let segStart = firstPt.timestamp
                let segEnd = max(segStart, lastPt.timestamp)
                let segDur = max(0.0, segEnd - segStart)
                totalSegmentDurationSec += segDur
                let gapBefore: TimeInterval? = prevSegEndTs.map { max(0.0, segStart - $0) }
                segments.append(
                    TripSegmentDescriptor(
                        id: "seg-\(segmentIndices[i])-\(runStartIdx)",
                        sourceTripId: nil,
                        startedAt: segStart,
                        endedAt: segEnd,
                        pointStartIndex: runStartIdx,
                        pointCount: i - runStartIdx + 1,
                        distanceKm: runDistanceMeters / 1000.0,
                        movingDurationSec: segDur,
                        stopGapBeforeSec: gapBefore
                    )
                )
                prevSegEndTs = segEnd
                runDistanceMeters = 0.0
                runStartIdx = i + 1
            }
        }

        let startedAt = trackPoints.first!.timestamp
        let endedAt = max(startedAt, trackPoints.last!.timestamp)
        // Never count cross-segment gaps (e.g. privacy zone redacted intervals) as continuous riding duration.
        let durationSec = max(1.0, segments.count > 1 ? totalSegmentDurationSec : (endedAt - startedAt))
        let distanceKm = totalDistanceMeters / 1000.0
        let avgSpeedKmh = (distanceKm / durationSec) * 3600.0

        let fpPoints = trackPoints.map { (lat: $0.latitude, lon: $0.longitude, ele: Optional($0.altitudeMeters), time: Optional($0.timestamp)) }
        let tripId = "csv-\(GPXDeterministicFingerprint.fnv1a64Hex(GPXDeterministicFingerprint.sessionId(points: fpPoints) + "|\(segments.count)"))"

        let summary = CustomTripArchiveSummary(
            id: tripId,
            startedAt: startedAt,
            endedAt: endedAt,
            distanceKm: distanceKm,
            durationSec: durationSec,
            maxSpeedKmh: maxSpeedKmh,
            avgSpeedKmh: avgSpeedKmh,
            peakPowerWatts: peakPowerW,
            peakRegenWatts: peakRegenW,
            consumedWh: 0,
            regenWh: 0,
            avgWhPerKm: nil,
            maxCellDeltaMv: trackPoints.compactMap(\.cellDeltaMv).max(),
            maxCellTempC: nil,
            maxMosTempC: nil,
            archiveReason: "csv_import",
            startSocPercent: trackPoints.first(where: { $0.socPercent != nil })?.socPercent,
            endSocPercent: trackPoints.last(where: { $0.socPercent != nil })?.socPercent,
            startVoltageV: trackPoints.first(where: { $0.voltageV != nil })?.voltageV,
            endVoltageV: trackPoints.last(where: { $0.voltageV != nil })?.voltageV,
            note: fileName.map { "CSV 导入：\($0)" } ?? "CSV 导入",
            updatedAt: endedAt
        )

        return .success(
            RecordedTrip(
                schemaVersion: RecordedTrip.currentSchemaVersion,
                summary: summary,
                trackPoints: trackPoints,
                segments: segments.count > 1 ? segments : nil
            )
        )
    }

    // MARK: - Helper Utilities

    private static func computeLocalStoreRevision(
        localHashById: [String: String],
        deletedIds: Set<String>
    ) -> String {
        let sortedTrips = localHashById.keys.sorted().map { "\($0):\($0.count):\(localHashById[$0] ?? "")" }
        let sortedDel = deletedIds.sorted()
        let canonical = sortedTrips.joined(separator: "|") + "##" + sortedDel.joined(separator: ",")
        return GPXDeterministicFingerprint.fnv1a64Hex(canonical)
    }

    private static func tombstoneFileURL(for sessionId: String, in directory: URL) -> URL {
        directory
            .appendingPathComponent("Deleted", isDirectory: true)
            .appendingPathComponent("\(sessionId).deleted")
    }

    private static func readLocalTombstoneBytes(
        for sessionId: String,
        in directory: URL,
        fileSystem: TripFileSystem
    ) -> Result<Data?, TripPersistenceError> {
        let url = tombstoneFileURL(for: sessionId, in: directory)
        do {
            let bytes = try fileSystem.readData(from: url)
            return .success(bytes)
        } catch {
            if TripPersistenceError.isFileNotFoundError(error) {
                return .success(nil)
            }
            return .failure(TripPersistenceError.classify(error))
        }
    }

    private static func sanitizeFileComponent(_ raw: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let cleaned = raw.unicodeScalars.map { allowed.contains($0) ? String($0) : "_" }.joined()
        let prefix = String(cleaned.prefix(40))
        let digest = TripRecorderStore.sha256Hex(Data(raw.utf8))
        let suffix = String(digest.prefix(16))
        return prefix.isEmpty ? suffix : "\(prefix)_\(suffix)"
    }

    private static func findSuspectedDuplicate(
        for backupTrip: RecordedTrip,
        in localTrips: [RecordedTrip]
    ) -> RecordedTrip? {
        let backupStart = backupTrip.summary.startedAt
        let backupDistM = max(0.0, backupTrip.summary.distanceKm * 1000.0)

        var bestMatch: (trip: RecordedTrip, score: Double)?
        for local in localTrips where local.id != backupTrip.id {
            let startDiff = abs(backupStart - local.summary.startedAt)
            guard startDiff <= 120.0 else { continue }
            let localDistM = max(0.0, local.summary.distanceKm * 1000.0)
            let distTol = max(50.0, localDistM * 0.03)
            let distDiff = abs(backupDistM - localDistM)
            guard distDiff <= distTol else { continue }

            let score = startDiff + distDiff * 0.1
            if bestMatch == nil || score < bestMatch!.score {
                bestMatch = (local, score)
            }
        }
        return bestMatch?.trip
    }

    private static func buildComparisonDiff(
        local: RecordedTrip,
        backup: RecordedTrip,
        localHash: String,
        backupHash: String,
        localSidecar: RideTripSidecarMetadata?,
        backupSidecar: RideTripSidecarMetadata?,
        localMarkerCount: Int,
        backupMarkerCount: Int
    ) -> BackupItemComparisonDiff {
        var diffs: [String] = []
        let localDistM = local.summary.distanceKm * 1000.0
        let backupDistM = backup.summary.distanceKm * 1000.0
        if abs(localDistM - backupDistM) >= 1.0 {
            diffs.append(String(format: "里程差异：本地 %.2f km vs 备份 %.2f km", local.summary.distanceKm, backup.summary.distanceKm))
        }
        if abs(local.summary.durationSec - backup.summary.durationSec) >= 1.0 {
            diffs.append(String(format: "时长差异：本地 %.0fs vs 备份 %.0fs", local.summary.durationSec, backup.summary.durationSec))
        }
        if local.trackPoints.count != backup.trackPoints.count {
            diffs.append("轨迹点数：本地 \(local.trackPoints.count) vs 备份 \(backup.trackPoints.count)")
        }
        if local.summary.note != backup.summary.note {
            diffs.append("备注不同")
        }
        let localTags = localSidecar?.tags ?? []
        let backupTags = backupSidecar?.tags ?? []
        if localTags != backupTags {
            diffs.append("标签不同")
        }
        let localVeh = formatProfileSummary(localSidecar)
        let backupVeh = formatProfileSummary(backupSidecar)
        if localVeh != backupVeh {
            diffs.append("车辆/电池档案不同")
        }
        if localMarkerCount != backupMarkerCount {
            diffs.append("手动打点数：本地 \(localMarkerCount) vs 备份 \(backupMarkerCount)")
        }

        return BackupItemComparisonDiff(
            localTripId: local.id,
            localStartedAt: local.summary.startedAt,
            backupStartedAt: backup.summary.startedAt,
            localDistanceMeters: localDistM,
            backupDistanceMeters: backupDistM,
            localDurationSec: local.summary.durationSec,
            backupDurationSec: backup.summary.durationSec,
            localTrackPointCount: local.trackPoints.count,
            backupTrackPointCount: backup.trackPoints.count,
            localUpdatedAt: local.summary.updatedAt,
            backupUpdatedAt: backup.summary.updatedAt,
            localCanonicalHash: localHash,
            backupCanonicalHash: backupHash,
            localNote: local.summary.note,
            backupNote: backup.summary.note,
            localTags: localTags,
            backupTags: backupTags,
            localVehicleProfileSummary: localVeh,
            backupVehicleProfileSummary: backupVeh,
            localMarkerCount: localMarkerCount,
            backupMarkerCount: backupMarkerCount,
            diffSummary: diffs
        )
    }

    private static func formatProfileSummary(_ meta: RideTripSidecarMetadata?) -> String? {
        guard let meta else { return nil }
        let parts = [meta.vehicleSnapshotName, meta.batterySnapshotLabel].compactMap { $0 }.filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: " / ")
    }

    private static func resolveDecision(
        for item: BackupPreviewItem,
        plan: BackupRestorePlan
    ) -> BackupConflictDecision {
        if let explicit = plan.decisionsByTripId[item.id] {
            return explicit
        }
        switch item.category {
        case .newItem:
            return .importAsNewOnly
        case .exactDuplicate, .idConflict, .suspectedDuplicate, .deletedLocally, .corruptedOrUnsupported:
            return .skip
        }
    }

    private static func cloneTrip(_ trip: RecordedTrip, withId newId: String, editLineage: TripEditLineage? = nil) -> RecordedTrip {
        let s = trip.summary
        let newSummary = CustomTripArchiveSummary(
            id: newId,
            startedAt: s.startedAt,
            endedAt: s.endedAt,
            distanceKm: s.distanceKm,
            durationSec: s.durationSec,
            maxSpeedKmh: s.maxSpeedKmh,
            avgSpeedKmh: s.avgSpeedKmh,
            peakPowerWatts: s.peakPowerWatts,
            peakRegenWatts: s.peakRegenWatts,
            consumedWh: s.consumedWh,
            regenWh: s.regenWh,
            avgWhPerKm: s.avgWhPerKm,
            maxCellDeltaMv: s.maxCellDeltaMv,
            maxCellTempC: s.maxCellTempC,
            maxMosTempC: s.maxMosTempC,
            archiveReason: s.archiveReason,
            movingDurationSec: s.movingDurationSec,
            movingAvgSpeedKmh: s.movingAvgSpeedKmh,
            elevationGainMeters: s.elevationGainMeters,
            elevationLossMeters: s.elevationLossMeters,
            startSocPercent: s.startSocPercent,
            endSocPercent: s.endSocPercent,
            startVoltageV: s.startVoltageV,
            endVoltageV: s.endVoltageV,
            peakDischargeCurrentA: s.peakDischargeCurrentA,
            peakChargeCurrentA: s.peakChargeCurrentA,
            minFrontTireBar: s.minFrontTireBar,
            minRearTireBar: s.minRearTireBar,
            weatherText: s.weatherText,
            ambientTempC: s.ambientTempC,
            bmsConsumedAhDelta: s.bmsConsumedAhDelta,
            note: s.note,
            updatedAt: s.updatedAt,
            vehicleDeviceId: s.vehicleDeviceId
        )
        return RecordedTrip(
            schemaVersion: trip.schemaVersion,
            summary: newSummary,
            trackPoints: trip.trackPoints,
            segments: trip.segments,
            editLineage: editLineage ?? trip.editLineage
        )
    }

    private static func mergeSidecar(
        existing: RideTripSidecarMetadata,
        incoming: RideTripSidecarMetadata,
        overwrite: Bool
    ) -> RideTripSidecarMetadata {
        if overwrite {
            return incoming
        }
        var merged = existing
        let existingTags = Set(existing.tags)
        for tag in incoming.tags where !existingTags.contains(tag) {
            merged.tags.append(tag)
        }
        if merged.vehicleSnapshotName == nil { merged.vehicleSnapshotName = incoming.vehicleSnapshotName }
        if merged.batteryDeviceUUID == nil { merged.batteryDeviceUUID = incoming.batteryDeviceUUID }
        if merged.batterySnapshotLabel == nil { merged.batterySnapshotLabel = incoming.batterySnapshotLabel }
        if merged.batteryCapacityAh == nil { merged.batteryCapacityAh = incoming.batteryCapacityAh }
        if merged.batteryNominalVoltageV == nil { merged.batteryNominalVoltageV = incoming.batteryNominalVoltageV }
        if merged.batteryNominalWh == nil { merged.batteryNominalWh = incoming.batteryNominalWh }
        if merged.modTag == nil { merged.modTag = incoming.modTag }
        if merged.odometerSnapshot == nil { merged.odometerSnapshot = incoming.odometerSnapshot }
        return merged
    }

    private static func emptyCorruptedReport(format: String, reason: String) -> BackupRestorePreviewReport {
        BackupRestorePreviewReport(
            detectedFormat: format,
            bundleVersion: nil,
            exportedAt: nil,
            sourcePlatform: nil,
            isVersionSupported: false,
            totalTripCount: 0,
            dateRangeStart: nil,
            dateRangeEnd: nil,
            totalDistanceMeters: 0,
            newItems: [],
            exactDuplicateItems: [],
            idConflictItems: [],
            suspectedDuplicateItems: [],
            deletedLocallyItems: [],
            corruptedOrUnsupportedItems: [
                BackupPreviewItem(id: "invalid", indexInBackup: 0, category: .corruptedOrUnsupported, reason: reason)
            ],
            estimatedAdditionalStorageBytes: 0,
            deletedSessionIdsInBackup: [],
            sidecarsInBackup: [:],
            manualMarkersInBackup: []
        )
    }

    private static func buildFinalReport(
        importedCount: Int,
        overwrittenCount: Int,
        importedAsCopyCount: Int,
        skippedDuplicateCount: Int,
        skippedConflictCount: Int,
        skippedDeletedCount: Int,
        failedCount: Int,
        importedIds: [String],
        outcomes: [BackupRestoreItemOutcome],
        errors: [String],
        rolledBack: Bool,
        rollbackIncomplete: Bool,
        committedDirCleanupPending: Bool = false,
        restoredVehicleProfileCount: Int = 0,
        txId: String?
    ) -> BackupRestoreExecutionReport {
        BackupRestoreExecutionReport(
            importedCount: importedCount,
            overwrittenCount: overwrittenCount,
            importedAsCopyCount: importedAsCopyCount,
            skippedDuplicateCount: skippedDuplicateCount,
            skippedConflictCount: skippedConflictCount,
            skippedDeletedCount: skippedDeletedCount,
            failedCount: failedCount,
            importedIds: importedIds,
            itemOutcomes: outcomes,
            errors: errors,
            rolledBack: rolledBack,
            rollbackIncomplete: rollbackIncomplete,
            committedDirCleanupPending: committedDirCleanupPending,
            restoredVehicleProfileCount: restoredVehicleProfileCount,
            txId: txId
        )
    }
}
