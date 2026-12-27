// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

import Foundation

// MARK: - Transactional Trip Edit Coordinator (Merge / Split / Undo / Crash Recovery)

public enum TripEditTransactionState: String, Codable, Equatable, Sendable {
    case preparing
    case committed
    case reverting
    case revertCompleted = "revert_completed"
}

public struct TripEditTransactionRecord: Codable, Equatable, Sendable, Identifiable {
    public var id: String { editId }
    public let editId: String
    public let kind: TripEditKind
    public var state: TripEditTransactionState
    public let createdAt: TimeInterval
    public let sourceTripIds: [String]
    public var resultTripIds: [String]
    public let sourceSidecars: [String: RideTripSidecarMetadata]
    public var resultSidecars: [String: RideTripSidecarMetadata]
    /// Persisted BEFORE any review mutation (`state = .preparing`) so crash recovery can always restore bindings.
    public let reviewTripIdBackups: [String: String]
    /// Optional pre-mutation manual marker bindings `[markerId: originalTripId]` (backward-compatible with older manifests).
    public let manualMarkerTripIdBackups: [String: String]?
    /// Pre-allocated deterministic map `[originalSourceTripId: freshRestoredTripId]` persisted when entering `.reverting`.
    /// Restoring with fresh UUIDs makes undo 100% immune to remote cloud tombstones (`Deleted/<oldId>.deleted`)
    /// and ensures crash recovery during `.reverting` is idempotent without duplicating restored trips.
    public var restoredTripIdMap: [String: String]?

    public init(
        editId: String,
        kind: TripEditKind,
        state: TripEditTransactionState,
        createdAt: TimeInterval,
        sourceTripIds: [String],
        resultTripIds: [String],
        sourceSidecars: [String: RideTripSidecarMetadata],
        resultSidecars: [String: RideTripSidecarMetadata],
        reviewTripIdBackups: [String: String] = [:],
        manualMarkerTripIdBackups: [String: String]? = nil,
        restoredTripIdMap: [String: String]? = nil
    ) {
        self.editId = editId
        self.kind = kind
        self.state = state
        self.createdAt = createdAt
        self.sourceTripIds = sourceTripIds
        self.resultTripIds = resultTripIds
        self.sourceSidecars = sourceSidecars
        self.resultSidecars = resultSidecars
        self.reviewTripIdBackups = reviewTripIdBackups
        self.manualMarkerTripIdBackups = manualMarkerTripIdBackups
        self.restoredTripIdMap = restoredTripIdMap
    }
}

public enum TripEditTransactionError: Error, LocalizedError, Equatable, Sendable {
    case blockedByConflicts([TripEditConflict])
    case sourceTripMissing(String)
    case persistenceFailure(String)
    case postCommitCleanupIncomplete(String)
    case backupNotFound(String)
    case supersededByNewerEdit(editId: String, newerEditId: String)

    public var errorDescription: String? {
        switch self {
        case .blockedByConflicts(let list):
            return list.first(where: { $0.isBlocking })?.message ?? "存在冲突，无法执行编辑。"
        case .sourceTripMissing(let id):
            return "原始行程不存在或已损坏（\(id.prefix(8))），已中止操作。"
        case .persistenceFailure(let detail):
            return "事务写入失败，原始数据已完整保留：\(detail)"
        case .postCommitCleanupIncomplete(let detail):
            return "新记录已安全保存，但旧记录清理未完全成功（备份已保留，重启或重试时将自动补清）：\(detail)"
        case .backupNotFound(let id):
            return "未找到可撤销的编辑备份（\(id.prefix(8))）。"
        case .supersededByNewerEdit(_, let newer):
            return "该记录已被更新的编辑（\(newer.prefix(8))）再次修改，请先撤销较新的编辑。"
        }
    }
}

public struct TripEditRecoverySummary: Equatable, Sendable {
    public var rolledBackPreparingCount: Int = 0
    public var finalizedCommittedCount: Int = 0
    public var completedRevertingCount: Int = 0
    public var errors: [String] = []
}

/// Metadata describing a restored original trip during transaction undo, used to re-bind
/// records (e.g. manual markers) created after the edit without producing orphans.
public struct TripEditRestoredTripInfo: Equatable, Sendable {
    public let oldId: String
    public let newId: String
    public let startedAt: TimeInterval
    public let endedAt: TimeInterval
    public let segmentRanges: [(startedAt: TimeInterval, endedAt: TimeInterval)]

    public init(
        oldId: String,
        newId: String,
        startedAt: TimeInterval,
        endedAt: TimeInterval,
        segmentRanges: [(startedAt: TimeInterval, endedAt: TimeInterval)] = []
    ) {
        self.oldId = oldId
        self.newId = newId
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.segmentRanges = segmentRanges
    }

    public static func == (lhs: TripEditRestoredTripInfo, rhs: TripEditRestoredTripInfo) -> Bool {
        lhs.oldId == rhs.oldId
            && lhs.newId == rhs.newId
            && abs(lhs.startedAt - rhs.startedAt) < 1e-6
            && abs(lhs.endedAt - rhs.endedAt) < 1e-6
            && lhs.segmentRanges.count == rhs.segmentRanges.count
            && zip(lhs.segmentRanges, rhs.segmentRanges).allSatisfy {
                abs($0.startedAt - $1.startedAt) < 1e-6 && abs($0.endedAt - $1.endedAt) < 1e-6
            }
    }
}

/// Optional hooks to coordinate Arrival Prediction Review / Manual Marker re-binding across merge/split/undo & crash recovery.
/// All hooks throw on I/O or corruption so transactions fail closed and never silently lose bindings.
public struct TripEditReviewBindingHooks: Sendable {
    public let snapshotBindings: @Sendable (_ sourceTripIds: [String]) throws -> [String: String]
    public let rebindForMerge: @Sendable (_ sourceTripIds: [String], _ mergedTripId: String) throws -> [String: String]
    public let rebindForSplit: @Sendable (_ sourceTripId: String, _ firstTripId: String, _ secondTripId: String, _ splitTimestamp: TimeInterval) throws -> [String: String]
    public let restoreBindings: @Sendable (_ originalTripIdByReviewId: [String: String]) throws -> Void
    public let remapBindings: @Sendable (_ originalTripIdByReviewId: [String: String], _ toRestoredTripIdMap: [String: String]) throws -> Void
    /// Optional revert hook that also receives post-edit `resultTripIds` and restored trip time ranges.
    /// Returns any item IDs that could not be uniquely attributed and were safely detached (no dead IDs).
    public let remapForRevert: @Sendable (
        _ originalTripIdByItemId: [String: String],
        _ resultTripIds: [String],
        _ restoredTrips: [TripEditRestoredTripInfo],
        _ toRestoredTripIdMap: [String: String]
    ) throws -> [String]

    public init(
        snapshotBindings: @escaping @Sendable ([String]) throws -> [String: String] = { _ in [:] },
        rebindForMerge: @escaping @Sendable ([String], String) throws -> [String: String],
        rebindForSplit: @escaping @Sendable (String, String, String, TimeInterval) throws -> [String: String],
        restoreBindings: @escaping @Sendable ([String: String]) throws -> Void,
        remapBindings: @escaping @Sendable ([String: String], [String: String]) throws -> Void = { _, _ in },
        remapForRevert: (@Sendable ([String: String], [String], [TripEditRestoredTripInfo], [String: String]) throws -> [String])? = nil
    ) {
        self.snapshotBindings = snapshotBindings
        self.rebindForMerge = rebindForMerge
        self.rebindForSplit = rebindForSplit
        self.restoreBindings = restoreBindings
        self.remapBindings = remapBindings
        self.remapForRevert = remapForRevert ?? { backup, _, _, idMap in
            try remapBindings(backup, idMap)
            return []
        }
    }
}

/// Manages L2-safe transactional trip merge, split, undo, and crash recovery.
///
/// Safety invariants:
/// 1. Original trips AND pre-mutation review bindings are atomically snapshotted in `CustomTrips/EditBackups/<editId>/`
///    (`state = .preparing`) BEFORE any formal file or review store is mutated.
/// 2. New edited trip(s) are atomically written and read-back verified BEFORE `state` transitions to `.committed`.
/// 3. Source trips are removed via `TripDraftCoordinator.deleteFormalTripSync` ONLY after `.committed`, checking every
///    deletion result; any failure preserves backup state and surfaces an explicit error (never silently reporting success).
/// 4. Undo restores original trips under fresh UUIDs (`restoredTripIdMap`, with `restoredFromTripId` provenance) so
///    re-syncing with cloud folders that already hold `Deleted/<oldId>.deleted` tombstones NEVER deletes restored trips.
/// 5. Undo ONLY deletes `EditBackups/<editId>/` and returns `.success` after ALL edited result trips are confirmed deleted.
public final class TripEditTransactionCoordinator: @unchecked Sendable {
    public let recorderStore: TripRecorderStore
    public let draftCoordinator: TripDraftCoordinator
    public let sidecarStore: RideTripSidecarStore
    public let outboxStore: TripSyncOutboxStore?
    public let activeScopeIdProvider: () -> String?
    public let activeSessionIdProvider: () -> String?
    public var reviewHooks: TripEditReviewBindingHooks?
    public var manualMarkerHooks: TripEditReviewBindingHooks?

    private let lock = NSLock()
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    private var _lastUndoUnassignedMarkerIds: [String] = []

    /// Unassigned manual marker IDs produced by the most recent `undoEdit` / `undoEditWithOutcome`.
    public var lastUndoUnassignedMarkerIds: [String] {
        lock.withLock { _lastUndoUnassignedMarkerIds }
    }

    public init(
        recorderStore: TripRecorderStore,
        draftCoordinator: TripDraftCoordinator,
        sidecarStore: RideTripSidecarStore,
        outboxStore: TripSyncOutboxStore? = nil,
        activeScopeIdProvider: @escaping () -> String? = { nil },
        activeSessionIdProvider: @escaping () -> String? = { CustomRideSessionHub.shared.currentSessionId },
        reviewHooks: TripEditReviewBindingHooks? = nil,
        manualMarkerHooks: TripEditReviewBindingHooks? = nil
    ) {
        self.recorderStore = recorderStore
        self.draftCoordinator = draftCoordinator
        self.sidecarStore = sidecarStore
        self.outboxStore = outboxStore
        self.activeScopeIdProvider = activeScopeIdProvider
        self.activeSessionIdProvider = activeSessionIdProvider
        self.reviewHooks = reviewHooks
        self.manualMarkerHooks = manualMarkerHooks
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        self.encoder = enc
        self.decoder = JSONDecoder()
    }

    public var backupsRootURL: URL {
        recorderStore.directoryURL.appendingPathComponent("EditBackups", isDirectory: true)
    }

    private var fileSystem: TripFileSystem {
        recorderStore.underlyingFileSystem
    }

    private func backupDirURL(for editId: String) -> URL {
        backupsRootURL.appendingPathComponent(editId, isDirectory: true)
    }

    private func manifestURL(for editId: String) -> URL {
        backupDirURL(for: editId).appendingPathComponent("manifest.json")
    }

    private func sourceBackupURL(editId: String, tripId: String) -> URL {
        let safe = TripFolderSyncEngine.sanitizeSessionId(tripId)
        return backupDirURL(for: editId).appendingPathComponent("source_\(safe).json")
    }

    /// Collects all currently active, draft, or pending-retry session IDs that MUST NOT be edited.
    public func collectActiveOrUnarchivedSessionIds() -> Set<String> {
        var blocked = Set<String>()
        if let active = activeSessionIdProvider()?.trimmingCharacters(in: .whitespacesAndNewlines), !active.isEmpty {
            blocked.insert(active)
        }
        if let draftDirs = try? fileSystem.contentsOfDirectory(at: draftCoordinator.draftsRootURL) {
            for url in draftDirs {
                let name = url.lastPathComponent
                if !name.isEmpty { blocked.insert(name) }
            }
        }
        if let retryFiles = try? fileSystem.contentsOfDirectory(at: draftCoordinator.pendingRetriesRootURL) {
            for url in retryFiles where url.pathExtension == "json" {
                let stem = url.deletingPathExtension().lastPathComponent
                if !stem.isEmpty { blocked.insert(stem) }
            }
        }
        return blocked
    }

    /// Lists all committed, undoable edit transactions (newest first).
    public func listUndoableEdits() -> [TripEditTransactionRecord] {
        lock.withLock {
            loadAllManifestsLocked()
                .filter { $0.state == .committed }
                .sorted { $0.createdAt > $1.createdAt }
        }
    }

    /// Executes a transactional merge of `trips` and returns the newly persisted merged `RecordedTrip` and `editId`.
    public func executeMerge(
        trips: [RecordedTrip],
        now: TimeInterval = Date().timeIntervalSince1970
    ) -> Result<(mergedTrip: RecordedTrip, editId: String), TripEditTransactionError> {
        lock.withLock {
            let blockedIds = collectActiveOrUnarchivedSessionIds()
            let allSidecars = sidecarStore.allMetadata()
            let preview = TripEditEngine.previewMerge(
                trips: trips,
                sidecarsByTripId: allSidecars,
                activeOrUnarchivedIds: blockedIds
            )
            guard preview.canMerge else {
                return .failure(.blockedByConflicts(preview.conflicts))
            }

            var verifiedSources: [RecordedTrip] = []
            for t in preview.orderedTrips {
                switch recorderStore.findValidFormalTrip(sessionId: t.id) {
                case .valid(let diskTrip):
                    verifiedSources.append(diskTrip)
                default:
                    return .failure(.sourceTripMissing(t.id))
                }
            }

            let editId = UUID().uuidString
            let newTripId = UUID().uuidString
            guard let mergedTrip = TripEditEngine.buildMergedTrip(
                from: preview,
                editId: editId,
                newTripId: newTripId,
                editedAt: now
            ) else {
                return .failure(.blockedByConflicts(preview.conflicts))
            }

            var sourceSidecars: [String: RideTripSidecarMetadata] = [:]
            for s in verifiedSources {
                sourceSidecars[s.id] = sidecarStore.metadata(for: s.id)
            }
            let resultSidecars: [String: RideTripSidecarMetadata] = [newTripId: preview.mergedSidecar]

            let txResult = commitEditTransactionLocked(
                editId: editId,
                kind: .merged,
                createdAt: now,
                sourceTrips: verifiedSources,
                resultTrips: [mergedTrip],
                sourceSidecars: sourceSidecars,
                resultSidecars: resultSidecars,
                rebindReviews: {
                    try reviewHooks?.rebindForMerge(verifiedSources.map(\.id), newTripId) ?? [:]
                },
                rebindManualMarkers: {
                    try manualMarkerHooks?.rebindForMerge(verifiedSources.map(\.id), newTripId) ?? [:]
                }
            )
            switch txResult {
            case .success:
                return .success((mergedTrip, editId))
            case .failure(let err):
                return .failure(err)
            }
        }
    }

    /// Executes a transactional split of `trip` at `splitTimestamp` and returns the two newly persisted parts.
    public func executeSplit(
        trip: RecordedTrip,
        atTimestamp splitTimestamp: TimeInterval,
        now: TimeInterval = Date().timeIntervalSince1970
    ) -> Result<(first: RecordedTrip, second: RecordedTrip, editId: String), TripEditTransactionError> {
        lock.withLock {
            let blockedIds = collectActiveOrUnarchivedSessionIds()
            let preview = TripEditEngine.previewSplit(
                trip: trip,
                atTimestamp: splitTimestamp,
                activeOrUnarchivedIds: blockedIds
            )
            guard preview.canSplit else {
                return .failure(.blockedByConflicts(preview.conflicts))
            }

            let verifiedSource: RecordedTrip
            switch recorderStore.findValidFormalTrip(sessionId: trip.id) {
            case .valid(let diskTrip):
                verifiedSource = diskTrip
            default:
                return .failure(.sourceTripMissing(trip.id))
            }

            let editId = UUID().uuidString
            let firstId = UUID().uuidString
            let secondId = UUID().uuidString
            let sourceSidecar = sidecarStore.metadata(for: verifiedSource.id)
            guard let built = TripEditEngine.buildSplitTrips(
                from: preview,
                sourceSidecar: sourceSidecar,
                editId: editId,
                firstTripId: firstId,
                secondTripId: secondId,
                editedAt: now
            ) else {
                return .failure(.blockedByConflicts(preview.conflicts))
            }

            let txResult = commitEditTransactionLocked(
                editId: editId,
                kind: .splitPart,
                createdAt: now,
                sourceTrips: [verifiedSource],
                resultTrips: [built.first, built.second],
                sourceSidecars: [verifiedSource.id: sourceSidecar],
                resultSidecars: [firstId: built.firstSidecar, secondId: built.secondSidecar],
                rebindReviews: {
                    try reviewHooks?.rebindForSplit(verifiedSource.id, firstId, secondId, splitTimestamp) ?? [:]
                },
                rebindManualMarkers: {
                    try manualMarkerHooks?.rebindForSplit(verifiedSource.id, firstId, secondId, splitTimestamp) ?? [:]
                }
            )
            switch txResult {
            case .success:
                return .success((built.first, built.second, editId))
            case .failure(let err):
                return .failure(err)
            }
        }
    }

    /// Undoes a previously committed merge or split, returning both restored original trips
    /// and any unassigned manual marker IDs that could not be uniquely attributed.
    public func undoEditWithOutcome(
        editId: String,
        now: TimeInterval = Date().timeIntervalSince1970
    ) -> Result<(restoredTrips: [RecordedTrip], unassignedMarkerIds: [String]), TripEditTransactionError> {
        lock.withLock {
            let allManifests = loadAllManifestsLocked()
            guard var record = allManifests.first(where: { $0.editId == editId }) else {
                return .failure(.backupNotFound(editId))
            }

            // Prevent out-of-order undo if a newer committed edit already consumed one of this edit's outputs.
            let resultSet = Set(record.resultTripIds)
            if let newer = allManifests.first(where: {
                $0.editId != editId
                    && $0.state == .committed
                    && $0.createdAt >= record.createdAt
                    && !Set($0.sourceTripIds).isDisjoint(with: resultSet)
            }) {
                return .failure(.supersededByNewerEdit(editId: editId, newerEditId: newer.editId))
            }

            return executeRevertLocked(record: &record, now: now)
        }
    }

    /// Undoes a previously committed merge or split, restoring original records under fresh UUIDs
    /// (immune to cloud deletion tombstones) and confirming edited outputs are deleted before removing backup.
    public func undoEdit(
        editId: String,
        now: TimeInterval = Date().timeIntervalSince1970
    ) -> Result<[RecordedTrip], TripEditTransactionError> {
        undoEditWithOutcome(editId: editId, now: now).map(\.restoredTrips)
    }

    /// Runs crash recovery for any interrupted merge/split/undo transactions on startup.
    @discardableResult
    public func recoverInterruptedTransactions(
        now: TimeInterval = Date().timeIntervalSince1970
    ) -> TripEditRecoverySummary {
        lock.withLock {
            var summary = TripEditRecoverySummary()
            let manifests = loadAllManifestsLocked().sorted { $0.createdAt < $1.createdAt }
            for var record in manifests {
                switch record.state {
                case .preparing:
                    // Crashed before commit: ALWAYS restore pre-mutation review bindings first (fail-closed),
                    // remove any partial results, keep originals intact, and clean backup dir only if restore succeeds.
                    do {
                        if !record.reviewTripIdBackups.isEmpty {
                            try reviewHooks?.restoreBindings(record.reviewTripIdBackups)
                        }
                        if let markerBackups = record.manualMarkerTripIdBackups, !markerBackups.isEmpty {
                            try manualMarkerHooks?.restoreBindings(markerBackups)
                        }
                        let partialCleanupFailures = cleanupPartialResultsLocked(resultTripIds: record.resultTripIds)
                        if partialCleanupFailures.isEmpty {
                            try? fileSystem.removeItem(at: backupDirURL(for: record.editId))
                            summary.rolledBackPreparingCount += 1
                        } else {
                            summary.errors.append("回滚半成品删除未完成（保留 .preparing 备份）：\(partialCleanupFailures.joined(separator: "; "))")
                        }
                    } catch {
                        summary.errors.append("恢复复盘绑定失败（保留 .preparing 备份）：\(error.localizedDescription)")
                    }

                case .committed:
                    // Check if any source trip was left behind after commit (crash or prior deletion failure in Step 4).
                    let allResultsValid = record.resultTripIds.allSatisfy { rid in
                        if case .valid = recorderStore.findValidFormalTrip(sessionId: rid) {
                            return true
                        }
                        return false
                    }
                    if allResultsValid {
                        var cleanedAny = false
                        for sid in record.sourceTripIds {
                            if case .valid = recorderStore.findValidFormalTrip(sessionId: sid) {
                                switch draftCoordinator.deleteFormalTripSync(sessionId: sid) {
                                case .success:
                                    cleanedAny = true
                                case .failure(let err):
                                    summary.errors.append(err.localizedDescription)
                                }
                            }
                        }
                        if cleanedAny {
                            summary.finalizedCommittedCount += 1
                        }
                    }

                case .reverting:
                    // Crashed or failed deletion mid-undo: idempotently finish restoring originals & deleting results.
                    switch executeRevertLocked(record: &record, now: now) {
                    case .success:
                        summary.completedRevertingCount += 1
                    case .failure(let err):
                        summary.errors.append(err.localizedDescription)
                    }

                case .revertCompleted:
                    // P2-02: Revert already completed and all result trips were confirmed deleted.
                    // ONLY retry removing the leftover backup directory; NEVER re-run executeRevertLocked.
                    do {
                        try fileSystem.removeItem(at: backupDirURL(for: record.editId))
                        summary.completedRevertingCount += 1
                    } catch {
                        summary.errors.append("清理已完成撤销的备份目录失败（\(record.editId.prefix(8))）：\(error.localizedDescription)")
                    }
                }
            }
            return summary
        }
    }

    // MARK: - Internal Transactional Steps

    private func commitEditTransactionLocked(
        editId: String,
        kind: TripEditKind,
        createdAt: TimeInterval,
        sourceTrips: [RecordedTrip],
        resultTrips: [RecordedTrip],
        sourceSidecars: [String: RideTripSidecarMetadata],
        resultSidecars: [String: RideTripSidecarMetadata],
        rebindReviews: () throws -> [String: String],
        rebindManualMarkers: () throws -> [String: String]
    ) -> Result<Void, TripEditTransactionError> {
        let dir = backupDirURL(for: editId)
        var writtenResultIds: [String] = []
        // Capture pre-mutation review & manual marker bindings BEFORE writing .preparing manifest (fail-closed WAL invariant).
        let preMutationReviewBackups: [String: String]
        let preMutationMarkerBackups: [String: String]
        do {
            preMutationReviewBackups = try reviewHooks?.snapshotBindings(sourceTrips.map(\.id)) ?? [:]
            preMutationMarkerBackups = try manualMarkerHooks?.snapshotBindings(sourceTrips.map(\.id)) ?? [:]
        } catch {
            return .failure(.persistenceFailure("读取关联复盘或手动标记记录失败，已中止编辑：\(error.localizedDescription)"))
        }
        var didMutateReviews = false
        var didMutateManualMarkers = false

        do {
            // Step 1: Persist immutable original copies + .preparing manifest INCLUDING pre-mutation bindings.
            try fileSystem.createDirectory(at: backupsRootURL, fileProtection: true)
            try fileSystem.createDirectory(at: dir, fileProtection: true)
            for src in sourceTrips {
                let data = try encoder.encode(src)
                try fileSystem.writeAtomic(data, to: sourceBackupURL(editId: editId, tripId: src.id), fileProtection: true)
            }

            var manifest = TripEditTransactionRecord(
                editId: editId,
                kind: kind,
                state: .preparing,
                createdAt: createdAt,
                sourceTripIds: sourceTrips.map(\.id),
                resultTripIds: resultTrips.map(\.id),
                sourceSidecars: sourceSidecars,
                resultSidecars: resultSidecars,
                reviewTripIdBackups: preMutationReviewBackups,
                manualMarkerTripIdBackups: preMutationMarkerBackups.isEmpty ? nil : preMutationMarkerBackups,
                restoredTripIdMap: nil
            )
            try fileSystem.writeAtomic(try encoder.encode(manifest), to: manifestURL(for: editId), fileProtection: true)

            // Step 2: Atomically write new edited result trips and verify read-back.
            for res in resultTrips {
                _ = try recorderStore.save(res)
                writtenResultIds.append(res.id)
                guard case .valid = recorderStore.findValidFormalTrip(sessionId: res.id) else {
                    throw TripEditTransactionError.persistenceFailure("新建编辑行程回读校验失败（\(res.id.prefix(8))）")
                }
            }

            // Step 3: Bind sidecars, arrival reviews & manual markers (throws on I/O failure), then atomically flip manifest to `.committed`.
            for (rid, sc) in resultSidecars {
                sidecarStore.replaceMetadata(sc, for: rid)
            }
            let reboundBackups = try rebindReviews()
            didMutateReviews = true
            let finalReviewBackups = preMutationReviewBackups.merging(reboundBackups) { old, _ in old }

            let reboundMarkerBackups = try rebindManualMarkers()
            didMutateManualMarkers = true
            let finalMarkerBackups = preMutationMarkerBackups.merging(reboundMarkerBackups) { old, _ in old }

            manifest = TripEditTransactionRecord(
                editId: editId,
                kind: kind,
                state: .committed,
                createdAt: createdAt,
                sourceTripIds: sourceTrips.map(\.id),
                resultTripIds: resultTrips.map(\.id),
                sourceSidecars: sourceSidecars,
                resultSidecars: resultSidecars,
                reviewTripIdBackups: finalReviewBackups,
                manualMarkerTripIdBackups: finalMarkerBackups.isEmpty ? nil : finalMarkerBackups,
                restoredTripIdMap: nil
            )
            try fileSystem.writeAtomic(try encoder.encode(manifest), to: manifestURL(for: editId), fileProtection: true)
        } catch {
            // Rollback cleanly before commit: originals, reviews, and manual markers are restored (keep .preparing if restore fails).
            var bindingRestoreFailed = false
            if didMutateReviews && !preMutationReviewBackups.isEmpty {
                do {
                    try reviewHooks?.restoreBindings(preMutationReviewBackups)
                } catch {
                    bindingRestoreFailed = true
                }
            }
            if didMutateManualMarkers && !preMutationMarkerBackups.isEmpty {
                do {
                    try manualMarkerHooks?.restoreBindings(preMutationMarkerBackups)
                } catch {
                    bindingRestoreFailed = true
                }
            }
            let partialCleanupFailures = cleanupPartialResultsLocked(resultTripIds: writtenResultIds)
            if !bindingRestoreFailed && partialCleanupFailures.isEmpty {
                try? fileSystem.removeItem(at: dir)
                return .failure(.persistenceFailure(error.localizedDescription))
            }
            var details: [String] = [error.localizedDescription]
            if bindingRestoreFailed {
                details.append("关联绑定回滚未完成")
            }
            if !partialCleanupFailures.isEmpty {
                details.append("半成品删除未完成：\(partialCleanupFailures.joined(separator: "; "))")
            }
            details.append("备份清单已保留，重启恢复时将自动重试")
            return .failure(.persistenceFailure(details.joined(separator: "；")))
        }

        // Step 4 (post-commit): Delete original formal trips via Tombstone-first coordinator
        // and STRICTLY check every deletion result (never silently swallow failures).
        var cleanupFailures: [String] = []
        for src in sourceTrips {
            switch draftCoordinator.deleteFormalTripSync(sessionId: src.id) {
            case .success:
                break
            case .failure(let err):
                cleanupFailures.append("\(src.id.prefix(8)): \(err.localizedDescription)")
            }
        }
        if !cleanupFailures.isEmpty {
            return .failure(.postCommitCleanupIncomplete(cleanupFailures.joined(separator: "; ")))
        }

        return .success(())
    }

    private func executeRevertLocked(
        record: inout TripEditTransactionRecord,
        now: TimeInterval
    ) -> Result<(restoredTrips: [RecordedTrip], unassignedMarkerIds: [String]), TripEditTransactionError> {
        let dir = backupDirURL(for: record.editId)
        var restoredTrips: [RecordedTrip] = []
        var restoredTripInfos: [TripEditRestoredTripInfo] = []

        // Pre-allocate or reuse deterministic fresh UUIDs for restored original trips so cloud folders
        // holding `Deleted/<oldSourceId>.deleted` tombstones NEVER delete restored trips on re-sync.
        var idMap = record.restoredTripIdMap ?? [:]
        for sid in record.sourceTripIds where idMap[sid] == nil {
            idMap[sid] = UUID().uuidString
        }

        do {
            // 1. Read all original snapshots from immutable backup first (fail before mutating anything).
            var decodedOriginals: [(oldId: String, newId: String, trip: RecordedTrip)] = []
            for sid in record.sourceTripIds {
                let data = try fileSystem.readData(from: sourceBackupURL(editId: record.editId, tripId: sid))
                let decoded = try decoder.decode(RecordedTrip.self, from: data)
                let freshId = idMap[sid]!
                let restoredSummary = makeRestoredSummary(from: decoded.summary, newId: freshId, now: now)
                let restoredLineage = TripEditLineage(
                    editId: record.editId,
                    kind: .restoredOriginal,
                    editedAt: now,
                    sourceTripIds: record.resultTripIds,
                    siblingResultIds: record.sourceTripIds.compactMap { idMap[$0] },
                    splitTimestamp: nil,
                    partIndex: nil,
                    restoredFromTripId: sid
                )
                let restoredTrip = RecordedTrip(
                    schemaVersion: decoded.schemaVersion,
                    summary: restoredSummary,
                    trackPoints: decoded.trackPoints,
                    segments: decoded.segments,
                    editLineage: restoredLineage
                )
                decodedOriginals.append((oldId: sid, newId: freshId, trip: restoredTrip))
            }
            restoredTripInfos = decodedOriginals.map { entry in
                let segRanges = (entry.trip.segments ?? []).map { (startedAt: $0.startedAt, endedAt: $0.endedAt) }
                return TripEditRestoredTripInfo(
                    oldId: entry.oldId,
                    newId: entry.newId,
                    startedAt: entry.trip.summary.startedAt,
                    endedAt: entry.trip.summary.endedAt,
                    segmentRanges: segRanges
                )
            }

            // 2. Atomically persist `.reverting` state with `restoredTripIdMap` BEFORE writing formal files.
            record.state = .reverting
            record.restoredTripIdMap = idMap
            try fileSystem.writeAtomic(try encoder.encode(record), to: manifestURL(for: record.editId), fileProtection: true)

            // 3. Save each restored original under its fresh UUID (idempotent if already valid from prior retry).
            for entry in decodedOriginals {
                if case .valid(let existing) = recorderStore.findValidFormalTrip(sessionId: entry.newId) {
                    restoredTrips.append(existing)
                } else {
                    _ = try recorderStore.save(entry.trip)
                    guard case .valid = recorderStore.findValidFormalTrip(sessionId: entry.newId) else {
                        throw TripEditTransactionError.persistenceFailure("恢复原始行程回读校验失败（\(entry.newId.prefix(8))）")
                    }
                    restoredTrips.append(entry.trip)
                }
                if let sc = record.sourceSidecars[entry.oldId] {
                    sidecarStore.replaceMetadata(sc, for: entry.newId)
                }
            }
        } catch {
            return .failure(.persistenceFailure(error.localizedDescription))
        }

        // 4. Remap arrival reviews & manual markers onto newly restored fresh trip IDs (fail-closed) BEFORE deleting edited results.
        let unassignedMarkerIds: [String]
        do {
            if !record.reviewTripIdBackups.isEmpty {
                try reviewHooks?.remapBindings(record.reviewTripIdBackups, idMap)
            }
            unassignedMarkerIds = try manualMarkerHooks?.remapForRevert(
                record.manualMarkerTripIdBackups ?? [:],
                record.resultTripIds,
                restoredTripInfos,
                idMap
            ) ?? []
            // 4b. P1-01 fix: Redirect `resultTripIds` in any earlier committed edit transactions whose output IDs
            // were just restored under fresh UUIDs (e.g. Merge(A,B)->C then Merge(C,D)->E; undoing E restores C', D'
            // so Edit1's resultTripIds is atomically updated from [C] to [C']). Idempotent on crash retry.
            try redirectEarlierCommittedResultIdsLocked(excludingEditId: record.editId, restoredIdMap: idMap)
        } catch {
            return .failure(.persistenceFailure("撤销阶段更新复盘或上游事务索引失败（备份已保留）：\(error.localizedDescription)"))
        }
        _lastUndoUnassignedMarkerIds = unassignedMarkerIds

        // 5. Delete edited result trips and STRICTLY verify every deletion succeeds before removing backup!
        var deleteFailures: [String] = []
        for rid in record.resultTripIds {
            if case .notFound = recorderStore.findValidFormalTrip(sessionId: rid) {
                sidecarStore.replaceMetadata(nil, for: rid)
                continue
            }
            switch draftCoordinator.deleteFormalTripSync(sessionId: rid) {
            case .success:
                sidecarStore.replaceMetadata(nil, for: rid)
            case .failure(let err):
                deleteFailures.append("\(rid.prefix(8)): \(err.localizedDescription)")
            }
        }

        if !deleteFailures.isEmpty {
            // Keep `EditBackups/<editId>/` in `.reverting` state so recovery/retry can finish cleanup safely.
            return .failure(.persistenceFailure("撤销恢复完成，但删除旧编辑结果失败（备份已保留，请重试）：\(deleteFailures.joined(separator: "; "))"))
        }

        // 6. P2-02: Persist `.revertCompleted` BEFORE attempting to delete the backup directory.
        // Even if `removeItem(at: dir)` fails, restart recovery ONLY retries deleting `dir` and
        // NEVER re-runs revert (preventing resurrection of trips deleted by the user afterwards).
        record.state = .revertCompleted
        do {
            try fileSystem.writeAtomic(try encoder.encode(record), to: manifestURL(for: record.editId), fileProtection: true)
        } catch {
            return .failure(.persistenceFailure("撤销已完成但持久化 revert_completed 状态失败：\(error.localizedDescription)"))
        }

        try? fileSystem.removeItem(at: dir)
        return .success((restoredTrips: restoredTrips, unassignedMarkerIds: unassignedMarkerIds))
    }

    private func makeRestoredSummary(
        from orig: CustomTripArchiveSummary,
        newId: String,
        now: TimeInterval
    ) -> CustomTripArchiveSummary {
        CustomTripArchiveSummary(
            id: newId,
            startedAt: orig.startedAt,
            endedAt: orig.endedAt,
            distanceKm: orig.distanceKm,
            durationSec: orig.durationSec,
            maxSpeedKmh: orig.maxSpeedKmh,
            avgSpeedKmh: orig.avgSpeedKmh,
            peakPowerWatts: orig.peakPowerWatts,
            peakRegenWatts: orig.peakRegenWatts,
            consumedWh: orig.consumedWh,
            regenWh: orig.regenWh,
            avgWhPerKm: orig.avgWhPerKm,
            maxCellDeltaMv: orig.maxCellDeltaMv,
            maxCellTempC: orig.maxCellTempC,
            maxMosTempC: orig.maxMosTempC,
            archiveReason: orig.archiveReason,
            movingDurationSec: orig.movingDurationSec,
            movingAvgSpeedKmh: orig.movingAvgSpeedKmh,
            elevationGainMeters: orig.elevationGainMeters,
            elevationLossMeters: orig.elevationLossMeters,
            startSocPercent: orig.startSocPercent,
            endSocPercent: orig.endSocPercent,
            startVoltageV: orig.startVoltageV,
            endVoltageV: orig.endVoltageV,
            peakDischargeCurrentA: orig.peakDischargeCurrentA,
            peakChargeCurrentA: orig.peakChargeCurrentA,
            minFrontTireBar: orig.minFrontTireBar,
            minRearTireBar: orig.minRearTireBar,
            weatherText: orig.weatherText,
            ambientTempC: orig.ambientTempC,
            bmsConsumedAhDelta: orig.bmsConsumedAhDelta,
            note: orig.note,
            updatedAt: max(now, (orig.updatedAt ?? orig.endedAt) + 1.0)
        )
    }

    /// Atomically redirects `resultTripIds` (and `resultSidecars` keys) in earlier committed manifests
    /// whenever an undo restores an intermediate trip under a fresh UUID.
    private func redirectEarlierCommittedResultIdsLocked(
        excludingEditId: String,
        restoredIdMap: [String: String]
    ) throws {
        guard !restoredIdMap.isEmpty else { return }
        let allManifests = loadAllManifestsLocked()
        for var earlier in allManifests where earlier.editId != excludingEditId && earlier.state == .committed {
            var changed = false
            let updatedResults = earlier.resultTripIds.map { rid -> String in
                if let redirected = restoredIdMap[rid], redirected != rid {
                    changed = true
                    return redirected
                }
                return rid
            }
            guard changed else { continue }
            earlier.resultTripIds = updatedResults
            var updatedSidecars = earlier.resultSidecars
            for (oldId, newId) in restoredIdMap {
                if let sc = updatedSidecars.removeValue(forKey: oldId) {
                    updatedSidecars[newId] = sc
                }
            }
            earlier.resultSidecars = updatedSidecars
            try fileSystem.writeAtomic(
                try encoder.encode(earlier),
                to: manifestURL(for: earlier.editId),
                fileProtection: true
            )
        }
    }

    /// Strictly deletes partial `.preparing` result trips and verifies they are gone from disk.
    /// Returns failure descriptions for any result trip that failed to delete or still exists.
    private func cleanupPartialResultsLocked(resultTripIds: [String]) -> [String] {
        var failures: [String] = []
        for rid in resultTripIds {
            if case .notFound = recorderStore.findValidFormalTrip(sessionId: rid) {
                sidecarStore.replaceMetadata(nil, for: rid)
                continue
            }
            do {
                _ = try recorderStore.delete(tripId: rid, notifySyncHooks: false)
            } catch {
                failures.append("\(rid.prefix(8)): \(error.localizedDescription)")
                continue
            }
            switch recorderStore.findValidFormalTrip(sessionId: rid) {
            case .notFound:
                sidecarStore.replaceMetadata(nil, for: rid)
            case .valid:
                failures.append("\(rid.prefix(8)): 删除后磁盘仍存在")
            case .corrupted(let reason):
                failures.append("\(rid.prefix(8)): 删除后仍存在损坏文件（\(reason)）")
            case .ioFailure(let err):
                failures.append("\(rid.prefix(8)): 删除后核验失败（\(err.localizedDescription)）")
            }
        }
        return failures
    }

    private func loadAllManifestsLocked() -> [TripEditTransactionRecord] {
        guard let dirs = try? fileSystem.contentsOfDirectory(at: backupsRootURL) else {
            return []
        }
        var records: [TripEditTransactionRecord] = []
        for dir in dirs {
            let mURL = dir.appendingPathComponent("manifest.json")
            guard let data = try? fileSystem.readData(from: mURL),
                  let decoded = try? decoder.decode(TripEditTransactionRecord.self, from: data) else {
                continue
            }
            records.append(decoded)
        }
        return records
    }
}
