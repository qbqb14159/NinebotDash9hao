// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

import Foundation
import XCTest
@testable import NinebotDashCore

/// Codex Rev 4 Regression Tests (Phase 1: iOS + Swift Core)
/// Covers ALL 8 mandatory R4-01 (P0) scenarios and ALL 12 mandatory R4-02 (P0) scenarios.
/// All restart scenarios use fresh `TripRecorderStore` / `TripSyncOutboxStore` / `TripDraftCoordinator` instances,
/// deterministic Barriers / fault injection, and ZERO `sleep` calls.
final class CodexRev4RegressionTests: XCTestCase {

    // MARK: - Fault-Injecting & Barrier FileSystem

    private final class FaultingFileSystem: TripFileSystem, @unchecked Sendable {
        private let base = DefaultTripFileSystem()
        private let lock = NSLock()
        var failWriteAtomic: ((URL) -> Error?)?
        var failRemoveItem: ((URL) -> Error?)?
        var failReadData: ((URL) -> Error?)?
        var failContentsOfDirectory: ((URL) -> Error?)?
        var onAfterWriteAtomic: ((URL) -> Void)?
        var onBeforeRemoveItem: ((URL) -> Void)?
        var onBeforeReadData: ((URL) -> Void)?

        func fileExists(at url: URL) -> Bool {
            base.fileExists(at: url)
        }

        func createDirectory(at url: URL, fileProtection: Bool) throws {
            try base.createDirectory(at: url, fileProtection: fileProtection)
        }

        func contentsOfDirectory(at url: URL) throws -> [URL] {
            if let fn = lock.withLock({ failContentsOfDirectory }), let err = fn(url) {
                throw err
            }
            return try base.contentsOfDirectory(at: url)
        }

        func readData(from url: URL) throws -> Data {
            if let hook = lock.withLock({ onBeforeReadData }) {
                hook(url)
            }
            if let fn = lock.withLock({ failReadData }), let err = fn(url) {
                throw err
            }
            return try base.readData(from: url)
        }

        func writeAtomic(_ data: Data, to url: URL, fileProtection: Bool) throws {
            if let fn = lock.withLock({ failWriteAtomic }), let err = fn(url) {
                throw err
            }
            try base.writeAtomic(data, to: url, fileProtection: fileProtection)
            if let hook = lock.withLock({ onAfterWriteAtomic }) {
                hook(url)
            }
        }

        func appendAndSync(_ data: Data, to url: URL, fileProtection: Bool) throws {
            try base.appendAndSync(data, to: url, fileProtection: fileProtection)
        }

        func truncateFile(at url: URL, toLength: UInt64) throws {
            try base.truncateFile(at: url, toLength: toLength)
        }

        func removeItem(at url: URL) throws {
            if let hook = lock.withLock({ onBeforeRemoveItem }) {
                hook(url)
            }
            if let fn = lock.withLock({ failRemoveItem }), let err = fn(url) {
                throw err
            }
            try base.removeItem(at: url)
        }

        func moveItem(from src: URL, to dst: URL) throws {
            try base.moveItem(from: src, to: dst)
        }
    }

    private final class AtomicBox<T>: @unchecked Sendable {
        private let lock = NSLock()
        private var _value: T
        init(_ value: T) { _value = value }
        var value: T {
            get { lock.withLock { _value } }
            set { lock.withLock { _value = newValue } }
        }
    }

    private func makeTempDir(_ label: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("NinebotDashRev4_\(label)_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeTrip(
        id: String,
        startedAt: TimeInterval = 1_760_000_000,
        note: String? = "r4-trip",
        updatedAt: TimeInterval? = nil
    ) -> RecordedTrip {
        let summary = CustomTripArchiveSummary(
            id: id,
            startedAt: startedAt,
            endedAt: startedAt + 600,
            distanceKm: 5.2,
            durationSec: 600,
            maxSpeedKmh: 38.0,
            avgSpeedKmh: 31.2,
            peakPowerWatts: 2200,
            peakRegenWatts: 400,
            consumedWh: 180,
            regenWh: 20,
            avgWhPerKm: 30.7,
            maxCellDeltaMv: nil,
            maxCellTempC: nil,
            maxMosTempC: nil,
            archiveReason: "manual",
            note: note,
            updatedAt: updatedAt ?? (startedAt + 600)
        )
        let points = [
            TripTrackPoint(timestamp: startedAt, latitude: 31.2304, longitude: 121.4737, altitudeMeters: 10, speedKmh: 20),
            TripTrackPoint(timestamp: startedAt + 300, latitude: 31.2350, longitude: 121.4800, altitudeMeters: 12, speedKmh: 35),
            TripTrackPoint(timestamp: startedAt + 600, latitude: 31.2400, longitude: 121.4850, altitudeMeters: 11, speedKmh: 15)
        ]
        return RecordedTrip(summary: summary, trackPoints: points)
    }

    /// Helper: simulates a real crash right after Step 2 (`Deleted/<sid>.deleted` written)
    /// and BEFORE Step 3 (`removeItem` of local formal file) completes.
    private func simulateCrashAfterStep2BeforeStep3(
        localDir: URL,
        remoteDir: URL,
        sessionId: String,
        trip: RecordedTrip,
        useWholeTripDiscard: Bool = false
    ) throws -> (scopeId: String, transactionId: String) {
        let scopeId = TripSyncOutboxStore.scopeId(for: remoteDir)
        let fs = FaultingFileSystem()
        let store = TripRecorderStore(storageDirectory: localDir, fileSystem: fs)
        let outbox = TripSyncOutboxStore(storageDirectory: localDir, fileSystem: fs)
        let bindingState = TripCloudBindingState(initialScopeId: scopeId)
        let coordinator = TripDraftCoordinator(sessionHub: CustomRideSessionHub(), recorderStore: store)

        _ = try store.save(trip, bypassMinimumDistance: true, notifySyncHooks: false)
        try TripFolderSyncEngine.pushTrip(trip, to: remoteDir)

        let capturedTxId = AtomicBox<String?>(nil)
        let baseHooks = outbox.makeCloudDeletionTransactionHooks(bindingState: bindingState)
        coordinator.setCloudDeletionTransactionHooks(
            TripDraftCoordinator.CloudDeletionTransactionHooks(
                begin: { sid in
                    let ctx = baseHooks.begin(sid)
                    capturedTxId.value = ctx.transactionId
                    return ctx
                },
                prepare: baseHooks.prepare,
                commit: baseHooks.commit,
                rollback: baseHooks.rollback,
                releaseActive: baseHooks.releaseActive
            )
        )

        // Inject crash/I/O abort at Step 3 before local formal file removal.
        fs.failRemoveItem = { url in
            url.lastPathComponent.hasPrefix("trip_")
                ? NSError(domain: NSPOSIXErrorDomain, code: Int(EIO), userInfo: [NSLocalizedDescriptionKey: "Simulated crash before formal removeItem"])
                : nil
        }

        if useWholeTripDiscard {
            let res = coordinator.discardDraftSync(sessionId: sessionId, forceDiscardWholeTrip: true)
            if case .success = res {
                XCTFail("Expected simulated Step 3 failure")
            }
        } else {
            let res = coordinator.deleteFormalTripSync(sessionId: sessionId)
            if case .success = res {
                XCTFail("Expected simulated Step 3 failure")
            }
        }

        // Verify exact post-crash disk state:
        // 1. Formal trip file still exists
        // 2. Deleted/<sid>.deleted exists with matching (scopeId, transactionId)
        // 3. SyncPendingDeletions/<scopeId>/<sid>.pending exists in `.preparing`
        guard case .valid = TripRecorderStore(storageDirectory: localDir).findValidFormalTrip(sessionId: sessionId) else {
            XCTFail("Formal trip must still exist after crash before Step 3")
            return (scopeId, "")
        }
        let txId = try XCTUnwrap(capturedTxId.value)
        guard case .loaded(let marker) = TripFolderSyncEngine.readLocalDeletionMarkerOutcome(sessionId: sessionId, in: localDir) else {
            XCTFail("Local Deleted/ marker must exist after Step 2")
            return (scopeId, txId)
        }
        XCTAssertTrue(marker.matchesTransaction(scopeId: scopeId, transactionId: txId))
        guard case .loaded(let pendingRecords) = TripSyncOutboxStore(storageDirectory: localDir).pendingDeletionRecordsOutcome(scopeId: scopeId) else {
            XCTFail("Outbox must be readable")
            return (scopeId, txId)
        }
        XCTAssertEqual(pendingRecords.count, 1)
        XCTAssertEqual(pendingRecords.first?.phase, .preparing)
        XCTAssertEqual(pendingRecords.first?.transactionId, txId)

        return (scopeId, txId)
    }

    // =========================================================================
    // MARK: - R4-01 (P0): 3-State Binding & Legacy Bookmark Resolution (8 Cases)
    // =========================================================================

    /// R4-01 #1: Legacy upgrade (bookmark present, folderScopeId missing) -> attempting delete BEFORE
    /// bookmark resolution MUST fail closed and preserve both local and cloud records (never silently unbound delete).
    func testR4_01_01_PendingResolution_DeleteBeforeResolutionIsBlockedFailClosed() throws {
        let localDir = try makeTempDir("R4_01_01_Local")
        let remoteDir = try makeTempDir("R4_01_01_Remote")
        defer {
            try? FileManager.default.removeItem(at: localDir)
            try? FileManager.default.removeItem(at: remoteDir)
        }

        let sid = "r4-01-delete-before-resolve"
        let trip = makeTrip(id: sid, note: "must-not-silently-delete")
        let store = TripRecorderStore(storageDirectory: localDir)
        let outbox = TripSyncOutboxStore(storageDirectory: localDir)
        let bindingState = TripCloudBindingState()
        let coordinator = TripDraftCoordinator(sessionHub: CustomRideSessionHub(), recorderStore: store)

        _ = try store.save(trip, bypassMinimumDistance: true, notifySyncHooks: false)
        try TripFolderSyncEngine.pushTrip(trip, to: remoteDir)

        // Simulate legacy upgrade startup: bookmark exists, folderScopeId is nil -> `.boundPendingResolution`.
        let restored = bindingState.restorePersistedBinding(hasBookmark: true, persistedScopeId: nil)
        XCTAssertEqual(restored.status, .boundPendingResolution)
        XCTAssertTrue(restored.isBound)
        XCTAssertTrue(restored.isPendingResolution)
        XCTAssertNil(restored.scopeId)

        coordinator.setCloudDeletionTransactionHooks(
            outbox.makeCloudDeletionTransactionHooks(bindingState: bindingState)
        )

        let deleteResult = coordinator.deleteFormalTripSync(sessionId: sid)
        switch deleteResult {
        case .success:
            XCTFail("Delete MUST be blocked while bindingState is .boundPendingResolution")
        case .failure(let err):
            XCTAssertTrue(err.userFacingMessage.contains("首次解析") || err.userFacingMessage.contains("同步初始化"))
        }

        // Local formal trip & remote trip must both remain untouched; no local Deleted/ marker written.
        XCTAssertEqual(store.loadAll().map(\.id), [sid])
        XCTAssertEqual(TripRecorderStore(storageDirectory: remoteDir).loadAll().map(\.id), [sid])
        XCTAssertEqual(TripFolderSyncEngine.readLocalDeletionMarkerOutcome(sessionId: sid, in: localDir), .notFound)
    }

    /// R4-01 #2: Legacy upgrade -> attempting import BEFORE bookmark resolution MUST fail closed (0 writes).
    func testR4_01_02_PendingResolution_ImportBeforeResolutionIsBlockedFailClosed() throws {
        let localDir = try makeTempDir("R4_01_02_Local")
        let remoteDir = try makeTempDir("R4_01_02_Remote")
        defer {
            try? FileManager.default.removeItem(at: localDir)
            try? FileManager.default.removeItem(at: remoteDir)
        }

        let scopeA = TripSyncOutboxStore.scopeId(for: remoteDir)
        let sid = "r4-01-import-before-resolve"
        let trip = makeTrip(id: sid)
        let store = TripRecorderStore(storageDirectory: localDir)
        let outbox = TripSyncOutboxStore(storageDirectory: localDir)
        try outbox.recordConfirmedDeletion(sessionId: sid, scopeId: scopeA)

        let bindingState = TripCloudBindingState()
        _ = bindingState.restorePersistedBinding(hasBookmark: true, persistedScopeId: nil)
        XCTAssertEqual(bindingState.currentStatus(), .boundPendingResolution)

        let data = try TripArchiveTransfer.exportSingleTripJSON(trip)
        let report = TripArchiveTransfer.importData(
            data,
            fileName: "deleted_trip.json",
            into: store,
            allowOverwrite: false,
            bindingState: bindingState,
            outboxStore: outbox
        )
        XCTAssertEqual(report.importedCount, 0)
        XCTAssertEqual(report.updatedCount, 0)
        XCTAssertEqual(report.failedCount, 1)
        XCTAssertFalse(report.errors.isEmpty)
        XCTAssertTrue(store.loadAll().isEmpty, "Import must write 0 trips while .boundPendingResolution")
    }

    /// R4-01 #3: Legacy upgrade -> saving/editing locally BEFORE resolution triggers resolution/sync,
    /// and once bookmark resolves, local edit is synced to cloud without loss.
    func testR4_01_03_PendingResolution_LocalSaveTriggersResolutionAndSyncsToCloud() throws {
        let localDir = try makeTempDir("R4_01_03_Local")
        let remoteDir = try makeTempDir("R4_01_03_Remote")
        defer {
            try? FileManager.default.removeItem(at: localDir)
            try? FileManager.default.removeItem(at: remoteDir)
        }

        let sid = "r4-01-save-before-resolve"
        let localTrip = makeTrip(id: sid, note: "edited-before-resolve", updatedAt: 1_760_005_000)
        let store = TripRecorderStore(storageDirectory: localDir)
        let outbox = TripSyncOutboxStore(storageDirectory: localDir)
        let bindingState = TripCloudBindingState()
        let restored = bindingState.restorePersistedBinding(hasBookmark: true, persistedScopeId: nil)

        // Mirrors TripCloudFolderManager.onTripSaved behavior when `.boundPendingResolution`: trigger syncNow()
        let triggeredSync = AtomicBox<Bool>(false)
        let persistedScopeBox = AtomicBox<String?>(nil)
        store.onTripSaved = { _ in
            let snap = bindingState.snapshot()
            if snap.isPendingResolution {
                triggeredSync.value = true
                let resolvedScope = TripSyncOutboxStore.scopeId(for: remoteDir)
                let outcome = bindingState.applyResolvedBookmarkScope(
                    resolvedScope,
                    expectedEpoch: snap.epoch,
                    persistScopeId: { persistedScopeBox.value = $0 }
                )
                if case .backfilled(_, let scopeId) = outcome {
                    _ = TripFolderSyncEngine.syncNow(
                        localStore: store,
                        folderURL: remoteDir,
                        outboxStore: outbox,
                        syncScopeId: scopeId
                    )
                }
            }
        }

        _ = try store.save(localTrip, bypassMinimumDistance: true, notifySyncHooks: true)
        XCTAssertTrue(triggeredSync.value)
        XCTAssertEqual(persistedScopeBox.value, TripSyncOutboxStore.scopeId(for: remoteDir))
        XCTAssertEqual(bindingState.currentStatus(), .bound(scopeId: TripSyncOutboxStore.scopeId(for: remoteDir)))
        XCTAssertEqual(TripRecorderStore(storageDirectory: remoteDir).loadAll(), [localTrip])
        _ = restored
    }

    /// R4-01 #4: Legacy upgrade -> first `syncNow` resolves bookmark, backfills `bindingState` + persists `folderScopeId`;
    /// subsequent delete writes `SyncPendingDeletions/<scopeId>/`, deletes remote, and second `syncNow` does NOT resurrect.
    func testR4_01_04_LegacyUpgrade_FirstSyncBackfillsScope_ThenDeleteAndSyncNeverResurrects() throws {
        let localDir = try makeTempDir("R4_01_04_Local")
        let remoteDir = try makeTempDir("R4_01_04_Remote")
        defer {
            try? FileManager.default.removeItem(at: localDir)
            try? FileManager.default.removeItem(at: remoteDir)
        }

        let sid = "r4-01-backfill-and-delete"
        let trip = makeTrip(id: sid, note: "legacy-upgraded-trip")
        let store = TripRecorderStore(storageDirectory: localDir)
        let outbox = TripSyncOutboxStore(storageDirectory: localDir)
        let bindingState = TripCloudBindingState()
        let coordinator = TripDraftCoordinator(sessionHub: CustomRideSessionHub(), recorderStore: store)

        _ = try store.save(trip, bypassMinimumDistance: true, notifySyncHooks: false)
        try TripFolderSyncEngine.pushTrip(trip, to: remoteDir)

        // Legacy startup: bookmark present, folderScopeId missing
        let restored = bindingState.restorePersistedBinding(hasBookmark: true, persistedScopeId: nil)
        XCTAssertEqual(restored.status, .boundPendingResolution)

        coordinator.setCloudDeletionTransactionHooks(
            outbox.makeCloudDeletionTransactionHooks(bindingState: bindingState)
        )

        // First syncNow resolves bookmark -> backfills bindingState & persists scopeId
        let expectedScope = TripSyncOutboxStore.scopeId(for: remoteDir)
        var persistedScope: String? = nil
        let applyOutcome = bindingState.applyResolvedBookmarkScope(
            expectedScope,
            expectedEpoch: restored.epoch,
            persistScopeId: { persistedScope = $0 }
        )
        XCTAssertEqual(applyOutcome, .backfilled(epoch: restored.epoch, scopeId: expectedScope))
        XCTAssertEqual(persistedScope, expectedScope)
        XCTAssertEqual(bindingState.currentStatus(), .bound(scopeId: expectedScope))

        let sync1 = TripFolderSyncEngine.syncNow(
            localStore: store,
            folderURL: remoteDir,
            outboxStore: outbox,
            syncScopeId: expectedScope
        )
        XCTAssertEqual(sync1.failedCount, 0)

        // Now delete succeeds cleanly and writes SyncPendingDeletions/<scopeId>/
        let deleteRes = coordinator.deleteFormalTripSync(sessionId: sid)
        guard case .success = deleteRes else {
            XCTFail("Delete must succeed once scopeId is resolved")
            return
        }
        XCTAssertTrue(try outbox.loadPendingDeletions(scopeId: expectedScope).contains(sid))

        // Second syncNow propagates deletion to remote and NEVER resurrects
        let sync2 = TripFolderSyncEngine.syncNow(
            localStore: store,
            folderURL: remoteDir,
            outboxStore: outbox,
            syncScopeId: expectedScope
        )
        XCTAssertEqual(sync2.pulledCount, 0)
        XCTAssertEqual(sync2.deletedRemoteCount, 1)
        XCTAssertTrue(store.loadAll().isEmpty)
        XCTAssertTrue(TripRecorderStore(storageDirectory: remoteDir).loadAll().isEmpty)
        XCTAssertTrue(TripFolderSyncEngine.readTombstones(in: remoteDir).contains(sid))
    }

    /// R4-01 #5: Deterministic multithreaded Barrier race between stale bookmark resolution and concurrent
    /// `unbindFolder()` / `bindFolder(B)` -> stale resolution MUST be rejected via `bindingEpoch` and never overwrite.
    func testR4_01_05_ConcurrentUnbindOrSwitchFolder_RejectsStaleBookmarkResolution() throws {
        // Case A: Concurrent unbindFolder()
        do {
            let bindingState = TripCloudBindingState()
            let restored = bindingState.restorePersistedBinding(hasBookmark: true, persistedScopeId: nil)

            let enteredResolve = DispatchSemaphore(value: 0)
            let allowApply = DispatchSemaphore(value: 0)
            let done = DispatchGroup()
            let outcomeBox = AtomicBox<BookmarkResolutionApplyOutcome?>(nil)
            let persistCalled = AtomicBox<Bool>(false)

            done.enter()
            DispatchQueue.global(qos: .utility).async {
                enteredResolve.signal()
                _ = allowApply.wait(timeout: .now() + 5.0)
                outcomeBox.value = bindingState.applyResolvedBookmarkScope(
                    "stale-scope-a",
                    expectedEpoch: restored.epoch,
                    persistScopeId: { _ in persistCalled.value = true }
                )
                done.leave()
            }

            XCTAssertEqual(enteredResolve.wait(timeout: .now() + 5.0), .success)
            let unbindEpoch = bindingState.update(status: .unbound)
            allowApply.signal()
            XCTAssertEqual(done.wait(timeout: .now() + 5.0), .success)

            XCTAssertEqual(outcomeBox.value, .rejectedStale(currentEpoch: unbindEpoch, currentStatus: .unbound))
            XCTAssertFalse(persistCalled.value, "Stale resolution must never overwrite persisted scopeId after unbind")
            XCTAssertEqual(bindingState.currentStatus(), .unbound)
        }

        // Case B: Concurrent bindFolder(B)
        do {
            let bindingState = TripCloudBindingState()
            let restored = bindingState.restorePersistedBinding(hasBookmark: true, persistedScopeId: nil)

            let enteredResolve = DispatchSemaphore(value: 0)
            let allowApply = DispatchSemaphore(value: 0)
            let done = DispatchGroup()
            let outcomeBox = AtomicBox<BookmarkResolutionApplyOutcome?>(nil)
            let persistCalled = AtomicBox<Bool>(false)

            done.enter()
            DispatchQueue.global(qos: .utility).async {
                enteredResolve.signal()
                _ = allowApply.wait(timeout: .now() + 5.0)
                outcomeBox.value = bindingState.applyResolvedBookmarkScope(
                    "stale-scope-a",
                    expectedEpoch: restored.epoch,
                    persistScopeId: { _ in persistCalled.value = true }
                )
                done.leave()
            }

            XCTAssertEqual(enteredResolve.wait(timeout: .now() + 5.0), .success)
            let switchEpoch = bindingState.update(scopeId: "fresh-scope-b")
            allowApply.signal()
            XCTAssertEqual(done.wait(timeout: .now() + 5.0), .success)

            XCTAssertEqual(
                outcomeBox.value,
                .rejectedStale(currentEpoch: switchEpoch, currentStatus: .bound(scopeId: "fresh-scope-b"))
            )
            XCTAssertFalse(persistCalled.value, "Stale resolution must never overwrite newly bound Folder B")
            XCTAssertEqual(bindingState.currentStatus(), .bound(scopeId: "fresh-scope-b"))
        }
    }

    /// R4-01 #6: Bookmark resolution failure (permission lost / folder unreachable) keeps `.boundPendingResolution`,
    /// does NOT pretend to be `.unbound`, and preserves existing pending outbox queues.
    func testR4_01_06_BookmarkResolutionFailure_PreservesBoundPendingStateAndOutbox() throws {
        let localDir = try makeTempDir("R4_01_06_Local")
        let remoteDir = try makeTempDir("R4_01_06_Remote")
        defer {
            try? FileManager.default.removeItem(at: localDir)
            try? FileManager.default.removeItem(at: remoteDir)
        }

        let scopeA = TripSyncOutboxStore.scopeId(for: remoteDir)
        let store = TripRecorderStore(storageDirectory: localDir)
        let outbox = TripSyncOutboxStore(storageDirectory: localDir)
        let coordinator = TripDraftCoordinator(sessionHub: CustomRideSessionHub(), recorderStore: store)

        let sid = "r4-01-pending-queue-preserved"
        _ = try store.save(makeTrip(id: sid), bypassMinimumDistance: true, notifySyncHooks: false)
        try outbox.recordPendingDeletion(sessionId: "queued-del-id", scopeId: scopeA)

        // Restore as `.boundPendingResolution`; bookmark resolution fails (applyResolvedBookmarkScope not called / empty)
        let bindingState = TripCloudBindingState()
        let restored = bindingState.restorePersistedBinding(hasBookmark: true, persistedScopeId: nil)
        let emptyReject = bindingState.applyResolvedBookmarkScope("", expectedEpoch: restored.epoch)
        XCTAssertEqual(emptyReject, .rejectedStale(currentEpoch: restored.epoch, currentStatus: .boundPendingResolution))
        XCTAssertEqual(bindingState.currentStatus(), .boundPendingResolution)
        XCTAssertTrue(bindingState.snapshot().isBound, "Must NOT silently downgrade to unbound on resolution failure")

        // Delete remains blocked fail-closed, and existing outbox queue stays untouched
        coordinator.setCloudDeletionTransactionHooks(
            outbox.makeCloudDeletionTransactionHooks(bindingState: bindingState)
        )
        if case .success = coordinator.deleteFormalTripSync(sessionId: sid) {
            XCTFail("Delete must remain blocked while bookmark resolution failed")
        }
        XCTAssertEqual(try outbox.loadPendingDeletions(scopeId: scopeA), ["queued-del-id"])
    }

    /// R4-01 #7: Persisted `folderScopeId` mismatches bookmark-resolved `scopeId` (e.g. folder renamed/moved) ->
    /// converges to real `scopeId`, bumps `bindingEpoch`, and NEVER migrates/clears old scope's pending deletions.
    func testR4_01_07_PersistedScopeMismatch_ConvergesToRealScopeWithoutMigratingOldPendingDeletions() throws {
        let localDir = try makeTempDir("R4_01_07_Local")
        let oldFolder = try makeTempDir("R4_01_07_OldFolder")
        let renamedFolder = try makeTempDir("R4_01_07_RenamedFolder")
        defer {
            try? FileManager.default.removeItem(at: localDir)
            try? FileManager.default.removeItem(at: oldFolder)
            try? FileManager.default.removeItem(at: renamedFolder)
        }

        let oldScope = TripSyncOutboxStore.scopeId(for: oldFolder)
        let newScope = TripSyncOutboxStore.scopeId(for: renamedFolder)
        XCTAssertNotEqual(oldScope, newScope)

        let outbox = TripSyncOutboxStore(storageDirectory: localDir)
        try outbox.recordPendingDeletion(sessionId: "old-scope-del", scopeId: oldScope)

        let bindingState = TripCloudBindingState()
        let restored = bindingState.restorePersistedBinding(hasBookmark: true, persistedScopeId: oldScope)
        XCTAssertEqual(restored.status, .bound(scopeId: oldScope))

        var persistedScope: String? = oldScope
        let outcome = bindingState.applyResolvedBookmarkScope(
            newScope,
            expectedEpoch: restored.epoch,
            persistScopeId: { persistedScope = $0 }
        )

        guard case .updatedMismatch(let prev, let newEpoch, let resolved) = outcome else {
            XCTFail("Expected .updatedMismatch, got \(outcome)")
            return
        }
        XCTAssertEqual(prev, oldScope)
        XCTAssertEqual(resolved, newScope)
        XCTAssertGreaterThan(newEpoch, restored.epoch)
        XCTAssertEqual(persistedScope, newScope)
        XCTAssertEqual(bindingState.currentStatus(), .bound(scopeId: newScope))
        XCTAssertEqual(bindingState.currentEpoch(), newEpoch)

        // Old scope's pending deletions remain isolated in oldScope and are NEVER migrated to newScope!
        XCTAssertEqual(try outbox.loadPendingDeletions(scopeId: oldScope), ["old-scope-del"])
        XCTAssertTrue(try outbox.loadPendingDeletions(scopeId: newScope).isEmpty)
    }

    /// R4-01 #8: Truly unbound state (no bookmark) -> local delete, import, and save continue working normally.
    func testR4_01_08_TrulyUnbound_LocalDeleteImportSaveWorkNormally() throws {
        let localDir = try makeTempDir("R4_01_08_Local")
        defer { try? FileManager.default.removeItem(at: localDir) }

        let store = TripRecorderStore(storageDirectory: localDir)
        let outbox = TripSyncOutboxStore(storageDirectory: localDir)
        let bindingState = TripCloudBindingState()
        let restored = bindingState.restorePersistedBinding(hasBookmark: false, persistedScopeId: nil)
        XCTAssertEqual(restored.status, .unbound)
        XCTAssertFalse(restored.isBound)
        XCTAssertFalse(restored.isPendingResolution)

        let coordinator = TripDraftCoordinator(sessionHub: CustomRideSessionHub(), recorderStore: store)
        coordinator.setCloudDeletionTransactionHooks(
            outbox.makeCloudDeletionTransactionHooks(bindingState: bindingState)
        )

        let t1 = makeTrip(id: "r4-01-unbound-save-del")
        _ = try store.save(t1, bypassMinimumDistance: true)
        XCTAssertEqual(store.loadAll().map(\.id), [t1.id])

        guard case .success = coordinator.deleteFormalTripSync(sessionId: t1.id) else {
            XCTFail("Unbound local delete must succeed")
            return
        }
        XCTAssertTrue(store.loadAll().isEmpty)

        let t2 = makeTrip(id: "r4-01-unbound-import")
        let data = try TripArchiveTransfer.exportSingleTripJSON(t2)
        let report = TripArchiveTransfer.importData(
            data,
            fileName: "t2.json",
            into: store,
            allowOverwrite: false,
            bindingState: bindingState,
            outboxStore: outbox
        )
        XCTAssertEqual(report.importedCount, 1)
        XCTAssertEqual(store.loadAll().map(\.id), [t2.id])
    }

    // =========================================================================
    // MARK: - R4-02 (P0): Two-Phase Deletion Crash Recovery Matrix (12 Cases)
    // =========================================================================

    /// R4-02 #1: Codex main repro (Order A: syncNow BEFORE performStartupRecoverySync, then syncNow again)
    /// -> both local and remote converge to deleted, 0 resurrection.
    func testR4_02_01_OrderA_SyncNowBeforeStartupRecovery_NoResurrection() throws {
        let localDir = try makeTempDir("R4_02_01_Local")
        let remoteDir = try makeTempDir("R4_02_01_Remote")
        defer {
            try? FileManager.default.removeItem(at: localDir)
            try? FileManager.default.removeItem(at: remoteDir)
        }

        let sid = "r4-02-order-a"
        let trip = makeTrip(id: sid)
        let (scopeId, _) = try simulateCrashAfterStep2BeforeStep3(
            localDir: localDir,
            remoteDir: remoteDir,
            sessionId: sid,
            trip: trip
        )

        // Fresh instances after simulated cold restart
        let store2 = TripRecorderStore(storageDirectory: localDir)
        let outbox2 = TripSyncOutboxStore(storageDirectory: localDir)
        let coord2 = TripDraftCoordinator(sessionHub: CustomRideSessionHub(), recorderStore: store2)

        // Order A: syncNow runs FIRST
        let sync1 = TripFolderSyncEngine.syncNow(
            localStore: store2,
            folderURL: remoteDir,
            outboxStore: outbox2,
            syncScopeId: scopeId
        )
        XCTAssertEqual(sync1.failedCount, 0)
        XCTAssertEqual(sync1.deletedRemoteCount, 1)
        XCTAssertTrue(TripRecorderStore(storageDirectory: remoteDir).loadAll().isEmpty)
        XCTAssertTrue(TripFolderSyncEngine.readTombstones(in: remoteDir).contains(sid))

        // Then performStartupRecoverySync runs
        _ = coord2.performStartupRecoverySync()
        XCTAssertTrue(store2.loadAll().isEmpty)
        XCTAssertEqual(TripFolderSyncEngine.readLocalDeletionMarkerOutcome(sessionId: sid, in: localDir), .notFound)

        // Then syncNow runs again -> 0 resurrection
        let sync2 = TripFolderSyncEngine.syncNow(
            localStore: store2,
            folderURL: remoteDir,
            outboxStore: outbox2,
            syncScopeId: scopeId
        )
        XCTAssertEqual(sync2.pulledCount, 0)
        XCTAssertTrue(store2.loadAll().isEmpty)
        XCTAssertTrue(TripRecorderStore(storageDirectory: remoteDir).loadAll().isEmpty)
    }

    /// R4-02 #2: Order B (`performStartupRecoverySync` BEFORE `syncNow`)
    /// -> both local and remote converge to deleted, 0 resurrection.
    func testR4_02_02_OrderB_StartupRecoveryBeforeSyncNow_NoResurrection() throws {
        let localDir = try makeTempDir("R4_02_02_Local")
        let remoteDir = try makeTempDir("R4_02_02_Remote")
        defer {
            try? FileManager.default.removeItem(at: localDir)
            try? FileManager.default.removeItem(at: remoteDir)
        }

        let sid = "r4-02-order-b"
        let trip = makeTrip(id: sid)
        let (scopeId, _) = try simulateCrashAfterStep2BeforeStep3(
            localDir: localDir,
            remoteDir: remoteDir,
            sessionId: sid,
            trip: trip
        )

        // Fresh instances after simulated cold restart
        let store2 = TripRecorderStore(storageDirectory: localDir)
        let outbox2 = TripSyncOutboxStore(storageDirectory: localDir)
        let coord2 = TripDraftCoordinator(sessionHub: CustomRideSessionHub(), recorderStore: store2)

        // Order B: performStartupRecoverySync runs FIRST
        let rec = coord2.performStartupRecoverySync()
        XCTAssertTrue(rec.cleanedRedundantSessionIds.contains(sid))
        XCTAssertTrue(store2.loadAll().isEmpty)

        // Then syncNow runs
        let sync1 = TripFolderSyncEngine.syncNow(
            localStore: store2,
            folderURL: remoteDir,
            outboxStore: outbox2,
            syncScopeId: scopeId
        )
        XCTAssertEqual(sync1.pulledCount, 0)
        XCTAssertEqual(sync1.deletedRemoteCount, 1)
        XCTAssertTrue(store2.loadAll().isEmpty)
        XCTAssertTrue(TripRecorderStore(storageDirectory: remoteDir).loadAll().isEmpty)
        XCTAssertTrue(TripFolderSyncEngine.readTombstones(in: remoteDir).contains(sid))
    }

    /// R4-02 #3: Concurrent interleaving (multithreaded Barrier between `syncNow` and `performStartupRecoverySync`)
    /// -> regardless of critical section ordering, both sides converge to deleted with 0 resurrection.
    func testR4_02_03_ConcurrentInterleaving_SyncNowAndStartupRecovery_NoResurrection() throws {
        let localDir = try makeTempDir("R4_02_03_Local")
        let remoteDir = try makeTempDir("R4_02_03_Remote")
        defer {
            try? FileManager.default.removeItem(at: localDir)
            try? FileManager.default.removeItem(at: remoteDir)
        }

        let sid = "r4-02-concurrent-interleave"
        let trip = makeTrip(id: sid)
        let (scopeId, _) = try simulateCrashAfterStep2BeforeStep3(
            localDir: localDir,
            remoteDir: remoteDir,
            sessionId: sid,
            trip: trip
        )

        // Fresh instances after restart with deterministic barrier:
        // Pause startup recovery right before deleting the formal file while syncNow runs concurrently.
        let fsRecovery = FaultingFileSystem()
        let storeRecovery = TripRecorderStore(storageDirectory: localDir, fileSystem: fsRecovery)
        let coordRecovery = TripDraftCoordinator(sessionHub: CustomRideSessionHub(), recorderStore: storeRecovery)

        let storeSync = TripRecorderStore(storageDirectory: localDir)
        let outboxSync = TripSyncOutboxStore(storageDirectory: localDir)

        let enteredRecoveryDelete = DispatchSemaphore(value: 0)
        let releaseRecoveryDelete = DispatchSemaphore(value: 0)
        let triggeredOnce = AtomicBox<Bool>(false)

        fsRecovery.onBeforeRemoveItem = { url in
            if url.lastPathComponent.hasPrefix("trip_") && !triggeredOnce.value {
                triggeredOnce.value = true
                enteredRecoveryDelete.signal()
                _ = releaseRecoveryDelete.wait(timeout: .now() + 5.0)
            }
        }

        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            _ = coordRecovery.performStartupRecoverySync()
            group.leave()
        }

        XCTAssertEqual(enteredRecoveryDelete.wait(timeout: .now() + 5.0), .success)

        // While startup recovery is paused mid-delete, run syncNow concurrently on another thread.
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            _ = TripFolderSyncEngine.syncNow(
                localStore: storeSync,
                folderURL: remoteDir,
                outboxStore: outboxSync,
                syncScopeId: scopeId
            )
            releaseRecoveryDelete.signal()
            group.leave()
        }

        XCTAssertEqual(group.wait(timeout: .now() + 5.0), .success)

        // Follow-up syncNow confirms clean steady state with 0 resurrection.
        let finalSync = TripFolderSyncEngine.syncNow(
            localStore: TripRecorderStore(storageDirectory: localDir),
            folderURL: remoteDir,
            outboxStore: TripSyncOutboxStore(storageDirectory: localDir),
            syncScopeId: scopeId
        )
        XCTAssertEqual(finalSync.pulledCount, 0)
        XCTAssertTrue(TripRecorderStore(storageDirectory: localDir).loadAll().isEmpty)
        XCTAssertTrue(TripRecorderStore(storageDirectory: remoteDir).loadAll().isEmpty)
        XCTAssertTrue(TripFolderSyncEngine.readTombstones(in: remoteDir).contains(sid))
    }

    /// R4-02 #4: `drainOutbox` runs BEFORE `performStartupRecoverySync` after Step 2->3 crash
    /// -> `drainOutbox` upgrades `.preparing -> .committed` and pushes remote deletion cleanly.
    func testR4_02_04_DrainOutboxBeforeStartupRecovery_UpgradesAndDeletesRemote() throws {
        let localDir = try makeTempDir("R4_02_04_Local")
        let remoteDir = try makeTempDir("R4_02_04_Remote")
        defer {
            try? FileManager.default.removeItem(at: localDir)
            try? FileManager.default.removeItem(at: remoteDir)
        }

        let sid = "r4-02-drain-first"
        let trip = makeTrip(id: sid)
        let (scopeId, _) = try simulateCrashAfterStep2BeforeStep3(
            localDir: localDir,
            remoteDir: remoteDir,
            sessionId: sid,
            trip: trip
        )

        let store2 = TripRecorderStore(storageDirectory: localDir)
        let outbox2 = TripSyncOutboxStore(storageDirectory: localDir)
        let coord2 = TripDraftCoordinator(sessionHub: CustomRideSessionHub(), recorderStore: store2)

        let drainReport = TripFolderSyncEngine.drainOutbox(
            localStore: store2,
            folderURL: remoteDir,
            outboxStore: outbox2,
            syncScopeId: scopeId
        )
        XCTAssertEqual(drainReport.failedCount, 0)
        XCTAssertEqual(drainReport.deletedRemoteCount, 1)
        XCTAssertTrue(TripRecorderStore(storageDirectory: remoteDir).loadAll().isEmpty)
        XCTAssertTrue(TripFolderSyncEngine.readTombstones(in: remoteDir).contains(sid))

        _ = coord2.performStartupRecoverySync()
        XCTAssertTrue(store2.loadAll().isEmpty)
    }

    /// R4-02 #5: Genuine pre-commit crash (crashed AFTER `prepare`, BEFORE `Deleted/` was written)
    /// -> `reconcile` MUST roll back `.preparing` and preserve both local and remote trips intact.
    func testR4_02_05_PreCommitCrash_AfterPrepareBeforeDeletedMarker_RollsBackAndPreservesCloud() throws {
        let localDir = try makeTempDir("R4_02_05_Local")
        let remoteDir = try makeTempDir("R4_02_05_Remote")
        defer {
            try? FileManager.default.removeItem(at: localDir)
            try? FileManager.default.removeItem(at: remoteDir)
        }

        let scopeId = TripSyncOutboxStore.scopeId(for: remoteDir)
        let sid = "r4-02-pre-commit-crash"
        let trip = makeTrip(id: sid, note: "must-survive")

        do {
            let store1 = TripRecorderStore(storageDirectory: localDir)
            let outbox1 = TripSyncOutboxStore(storageDirectory: localDir)
            _ = try store1.save(trip, bypassMinimumDistance: true, notifySyncHooks: false)
            try TripFolderSyncEngine.pushTrip(trip, to: remoteDir)
            // Crash right after Step 1.5 (`preparePendingDeletion`), BEFORE Step 2 (`Deleted/` write).
            try outbox1.preparePendingDeletion(sessionId: sid, scopeId: scopeId, transactionId: "tx-pre-commit")
        }

        let store2 = TripRecorderStore(storageDirectory: localDir)
        let outbox2 = TripSyncOutboxStore(storageDirectory: localDir)
        let syncReport = TripFolderSyncEngine.syncNow(
            localStore: store2,
            folderURL: remoteDir,
            outboxStore: outbox2,
            syncScopeId: scopeId
        )
        XCTAssertEqual(syncReport.deletedRemoteCount, 0)
        XCTAssertEqual(store2.loadAll(), [trip])
        XCTAssertEqual(TripRecorderStore(storageDirectory: remoteDir).loadAll(), [trip])
        XCTAssertFalse(TripFolderSyncEngine.readTombstones(in: remoteDir).contains(sid))
        if case .loaded(let records) = outbox2.pendingDeletionRecordsOutcome(scopeId: scopeId) {
            XCTAssertTrue(records.isEmpty, "Pre-commit .preparing must be rolled back")
        } else {
            XCTFail("Outbox must be readable")
        }
    }

    /// R4-02 #6: Live Step 3 `removeItem` failure (`EIO` / `EACCES`) after Step 2 `Deleted/` succeeded
    /// -> MUST NOT roll back `.preparing` (releases only active token); subsequent restart/sync converges to deleted.
    func testR4_02_06_Step3RemoveItemFailure_KeepsPreparingAndConvergesToDeletedWithoutResurrection() throws {
        for posixCode in [EIO, EACCES] {
            let localDir = try makeTempDir("R4_02_06_Local_\(posixCode)")
            let remoteDir = try makeTempDir("R4_02_06_Remote_\(posixCode)")
            defer {
                try? FileManager.default.removeItem(at: localDir)
                try? FileManager.default.removeItem(at: remoteDir)
            }

            let scopeId = TripSyncOutboxStore.scopeId(for: remoteDir)
            let sid = "r4-02-step3-\(posixCode)"
            let trip = makeTrip(id: sid)

            let fs = FaultingFileSystem()
            let store = TripRecorderStore(storageDirectory: localDir, fileSystem: fs)
            let outbox = TripSyncOutboxStore(storageDirectory: localDir, fileSystem: fs)
            let bindingState = TripCloudBindingState(initialScopeId: scopeId)
            let coordinator = TripDraftCoordinator(sessionHub: CustomRideSessionHub(), recorderStore: store)

            _ = try store.save(trip, bypassMinimumDistance: true, notifySyncHooks: false)
            try TripFolderSyncEngine.pushTrip(trip, to: remoteDir)
            coordinator.setCloudDeletionTransactionHooks(
                outbox.makeCloudDeletionTransactionHooks(bindingState: bindingState)
            )

            fs.failRemoveItem = { url in
                url.lastPathComponent.hasPrefix("trip_") ? NSError(domain: NSPOSIXErrorDomain, code: Int(posixCode)) : nil
            }
            if case .success = coordinator.deleteFormalTripSync(sessionId: sid) {
                XCTFail("Delete should fail on Step 3 POSIX \(posixCode)")
            }

            // `.preparing` MUST still be on disk (NOT rolled back) and active token MUST be released
            // so even in-process syncNow (without restart) can immediately reconcile & delete remote!
            guard case .loaded(let records) = outbox.pendingDeletionRecordsOutcome(scopeId: scopeId) else {
                XCTFail("Expected readable outbox")
                return
            }
            XCTAssertEqual(records.count, 1)
            XCTAssertEqual(records.first?.phase, .preparing)

            // Disk recovers (fresh instances simulate restart): Order A syncNow -> startupRecovery
            let store2 = TripRecorderStore(storageDirectory: localDir)
            let outbox2 = TripSyncOutboxStore(storageDirectory: localDir)
            let coord2 = TripDraftCoordinator(sessionHub: CustomRideSessionHub(), recorderStore: store2)

            let sync1 = TripFolderSyncEngine.syncNow(
                localStore: store2,
                folderURL: remoteDir,
                outboxStore: outbox2,
                syncScopeId: scopeId
            )
            XCTAssertEqual(sync1.deletedRemoteCount, 1)
            _ = coord2.performStartupRecoverySync()
            XCTAssertTrue(store2.loadAll().isEmpty)
            XCTAssertTrue(TripRecorderStore(storageDirectory: remoteDir).loadAll().isEmpty)
        }
    }

    /// R4-02 #7: Live Step 2 `Deleted/` write failure (`ENOSPC` / `EIO`) -> local delete intent never committed,
    /// so `.preparing` MUST roll back and preserve both local and cloud records intact.
    func testR4_02_07_Step2DeletedMarkerWriteFailure_RollsBackPreparingAndPreservesBothSides() throws {
        for posixCode in [ENOSPC, EIO] {
            let localDir = try makeTempDir("R4_02_07_Local_\(posixCode)")
            let remoteDir = try makeTempDir("R4_02_07_Remote_\(posixCode)")
            defer {
                try? FileManager.default.removeItem(at: localDir)
                try? FileManager.default.removeItem(at: remoteDir)
            }

            let scopeId = TripSyncOutboxStore.scopeId(for: remoteDir)
            let sid = "r4-02-step2-\(posixCode)"
            let trip = makeTrip(id: sid)

            let fs = FaultingFileSystem()
            let store = TripRecorderStore(storageDirectory: localDir, fileSystem: fs)
            let outbox = TripSyncOutboxStore(storageDirectory: localDir, fileSystem: fs)
            let bindingState = TripCloudBindingState(initialScopeId: scopeId)
            let coordinator = TripDraftCoordinator(sessionHub: CustomRideSessionHub(), recorderStore: store)

            _ = try store.save(trip, bypassMinimumDistance: true, notifySyncHooks: false)
            try TripFolderSyncEngine.pushTrip(trip, to: remoteDir)
            coordinator.setCloudDeletionTransactionHooks(
                outbox.makeCloudDeletionTransactionHooks(bindingState: bindingState)
            )

            fs.failWriteAtomic = { url in
                url.path.contains("/Deleted/") ? NSError(domain: NSPOSIXErrorDomain, code: Int(posixCode)) : nil
            }
            if case .success = coordinator.deleteFormalTripSync(sessionId: sid) {
                XCTFail("Delete should fail on Step 2 POSIX \(posixCode)")
            }

            guard case .loaded(let records) = outbox.pendingDeletionRecordsOutcome(scopeId: scopeId) else {
                XCTFail("Expected readable outbox")
                return
            }
            XCTAssertTrue(records.isEmpty, "Step 2 failure must roll back .preparing")
            XCTAssertEqual(TripRecorderStore(storageDirectory: localDir).loadAll(), [trip])
            XCTAssertEqual(TripRecorderStore(storageDirectory: remoteDir).loadAll(), [trip])
        }
    }

    /// R4-02 #8: Cross-folder isolation boundary: Folder A crashes leaving `.preparing(scopeA, txA)` +
    /// `Deleted/<id>.deleted(scopeA, txA)`, then after restart user switches to Folder B and syncs
    /// -> Folder B's same-ID trip MUST NOT be deleted, and Folder A's pending deletion stays intact.
    func testR4_02_08_CrossFolderIsolation_FolderACrashMarkerNeverDeletesFolderB() throws {
        let localDir = try makeTempDir("R4_02_08_Local")
        let folderA = try makeTempDir("R4_02_08_FolderA")
        let folderB = try makeTempDir("R4_02_08_FolderB")
        defer {
            try? FileManager.default.removeItem(at: localDir)
            try? FileManager.default.removeItem(at: folderA)
            try? FileManager.default.removeItem(at: folderB)
        }

        let sid = "r4-02-cross-folder-id"
        let tripA = makeTrip(id: sid, note: "from-A")
        let tripB = makeTrip(id: sid, note: "precious-B", updatedAt: 1_760_009_000)
        try TripFolderSyncEngine.pushTrip(tripB, to: folderB)

        let (scopeA, txA) = try simulateCrashAfterStep2BeforeStep3(
            localDir: localDir,
            remoteDir: folderA,
            sessionId: sid,
            trip: tripA
        )
        let scopeB = TripSyncOutboxStore.scopeId(for: folderB)

        // Restart bound to Folder B and sync Folder B
        let store2 = TripRecorderStore(storageDirectory: localDir)
        let outbox2 = TripSyncOutboxStore(storageDirectory: localDir)
        let reportB = TripFolderSyncEngine.syncNow(
            localStore: store2,
            folderURL: folderB,
            outboxStore: outbox2,
            syncScopeId: scopeB
        )
        XCTAssertEqual(reportB.deletedRemoteCount, 0)
        XCTAssertEqual(TripRecorderStore(storageDirectory: folderB).loadAll(), [tripB])
        XCTAssertFalse(TripFolderSyncEngine.readTombstones(in: folderB).contains(sid))

        // Folder A's preparing record MUST still be intact
        guard case .loaded(let recordsA) = outbox2.pendingDeletionRecordsOutcome(scopeId: scopeA) else {
            XCTFail("Expected readable outbox A")
            return
        }
        XCTAssertEqual(recordsA.count, 1)
        XCTAssertEqual(recordsA.first?.transactionId, txA)
        XCTAssertEqual(recordsA.first?.phase, .preparing)
    }

    /// R4-02 #9: Same-scope mismatched `transactionId` and legacy unattributed `Deleted/` marker
    /// MUST NOT match a new `.preparing` transaction (prevents false attribution / accidental cloud deletion).
    func testR4_02_09_TransactionIdAndLegacyMarkerIsolation_NeverFalseMatchesNewPreparing() throws {
        let localDir = try makeTempDir("R4_02_09_Local")
        let remoteDir = try makeTempDir("R4_02_09_Remote")
        defer {
            try? FileManager.default.removeItem(at: localDir)
            try? FileManager.default.removeItem(at: remoteDir)
        }

        let scopeId = TripSyncOutboxStore.scopeId(for: remoteDir)

        // Subcase A: Deleted/ has old txId != preparing's new txId
        do {
            let sid = "r4-02-mismatched-txid"
            let trip = makeTrip(id: sid)
            let store = TripRecorderStore(storageDirectory: localDir)
            let outbox = TripSyncOutboxStore(storageDirectory: localDir)
            _ = try store.save(trip, bypassMinimumDistance: true, notifySyncHooks: false)
            try TripFolderSyncEngine.pushTrip(trip, to: remoteDir)

            try outbox.preparePendingDeletion(sessionId: sid, scopeId: scopeId, transactionId: "tx-new-2")
            let deletedDir = localDir.appendingPathComponent("Deleted", isDirectory: true)
            try FileManager.default.createDirectory(at: deletedDir, withIntermediateDirectories: true)
            let oldMarker = LocalDeletionMarkerRecord(
                sessionId: sid,
                deletedAt: 1_760_000_100,
                scopeId: scopeId,
                transactionId: "tx-old-1",
                stage: "local_delete_intent"
            )
            try JSONEncoder().encode(oldMarker).write(to: deletedDir.appendingPathComponent("\(sid).deleted"))

            // Fresh outbox reconciles: mismatched txId MUST NOT upgrade tx-new-2; formal file exists -> rollback tx-new-2
            let freshOutbox = TripSyncOutboxStore(storageDirectory: localDir)
            let res = try freshOutbox.reconcilePreparedDeletions(scopeId: scopeId, localStore: store)
            XCTAssertEqual(res.upgradedToCommitted, [])
            XCTAssertEqual(res.rolledBack, [sid])
            XCTAssertEqual(TripRecorderStore(storageDirectory: remoteDir).loadAll().filter { $0.id == sid }.count, 1)
        }

        // Subcase B: Legacy unattributed Deleted/ marker (no scopeId / no transactionId)
        do {
            let sid = "r4-02-legacy-marker"
            let trip = makeTrip(id: sid)
            let store = TripRecorderStore(storageDirectory: localDir)
            let outbox = TripSyncOutboxStore(storageDirectory: localDir)
            _ = try store.save(trip, bypassMinimumDistance: true, notifySyncHooks: false)
            try TripFolderSyncEngine.pushTrip(trip, to: remoteDir)

            try outbox.preparePendingDeletion(sessionId: sid, scopeId: scopeId, transactionId: "tx-new-legacy")
            let deletedDir = localDir.appendingPathComponent("Deleted", isDirectory: true)
            try FileManager.default.createDirectory(at: deletedDir, withIntermediateDirectories: true)
            try Data("{\"sessionId\":\"\(sid)\",\"deletedAt\":1760000100}".utf8)
                .write(to: deletedDir.appendingPathComponent("\(sid).deleted"))

            let freshOutbox = TripSyncOutboxStore(storageDirectory: localDir)
            let res = try freshOutbox.reconcilePreparedDeletions(scopeId: scopeId, localStore: store)
            XCTAssertEqual(res.upgradedToCommitted, [])
            XCTAssertEqual(res.rolledBack, [sid])
        }
    }

    /// R4-02 #10: `discardDraftSync(forceDiscardWholeTrip: true)` crashing between Step 2 and Step 3
    /// -> both Order A and Order B converge cleanly to deleted with 0 resurrection.
    func testR4_02_10_DiscardWholeTripCrashAfterStep2_OrderAAndOrderBNoResurrection() throws {
        for orderA in [true, false] {
            let localDir = try makeTempDir("R4_02_10_Local_\(orderA ? "A" : "B")")
            let remoteDir = try makeTempDir("R4_02_10_Remote_\(orderA ? "A" : "B")")
            defer {
                try? FileManager.default.removeItem(at: localDir)
                try? FileManager.default.removeItem(at: remoteDir)
            }

            let sid = "r4-02-discard-\(orderA ? "a" : "b")"
            let trip = makeTrip(id: sid)
            let (scopeId, _) = try simulateCrashAfterStep2BeforeStep3(
                localDir: localDir,
                remoteDir: remoteDir,
                sessionId: sid,
                trip: trip,
                useWholeTripDiscard: true
            )

            let store2 = TripRecorderStore(storageDirectory: localDir)
            let outbox2 = TripSyncOutboxStore(storageDirectory: localDir)
            let coord2 = TripDraftCoordinator(sessionHub: CustomRideSessionHub(), recorderStore: store2)

            if orderA {
                _ = TripFolderSyncEngine.syncNow(localStore: store2, folderURL: remoteDir, outboxStore: outbox2, syncScopeId: scopeId)
                _ = coord2.performStartupRecoverySync()
                let s2 = TripFolderSyncEngine.syncNow(localStore: store2, folderURL: remoteDir, outboxStore: outbox2, syncScopeId: scopeId)
                XCTAssertEqual(s2.pulledCount, 0)
            } else {
                _ = coord2.performStartupRecoverySync()
                let s1 = TripFolderSyncEngine.syncNow(localStore: store2, folderURL: remoteDir, outboxStore: outbox2, syncScopeId: scopeId)
                XCTAssertEqual(s1.pulledCount, 0)
            }

            XCTAssertTrue(store2.loadAll().isEmpty)
            XCTAssertTrue(TripRecorderStore(storageDirectory: remoteDir).loadAll().isEmpty)
            XCTAssertTrue(TripFolderSyncEngine.readTombstones(in: remoteDir).contains(sid))
        }
    }

    /// R4-02 #11: Fail-closed I/O boundary: `reconcile` reading `Deleted/<id>.deleted` hitting `EIO`, `EACCES`,
    /// or corrupted JSON MUST abort and throw without rolling back or upgrading `.preparing`.
    func testR4_02_11_ReconcileLocalDeletedMarkerIOFailureOrCorrupted_FailsClosed() throws {
        let cases: [(label: String, setup: (URL, String, FaultingFileSystem) throws -> Void)] = [
            ("EIO", { localDir, sid, fs in
                let deletedDir = localDir.appendingPathComponent("Deleted", isDirectory: true)
                try FileManager.default.createDirectory(at: deletedDir, withIntermediateDirectories: true)
                try Data("{\"sessionId\":\"\(sid)\"}".utf8).write(to: deletedDir.appendingPathComponent("\(sid).deleted"))
                fs.failReadData = { url in
                    url.path.contains("/Deleted/") ? NSError(domain: NSPOSIXErrorDomain, code: Int(EIO)) : nil
                }
            }),
            ("EACCES", { localDir, sid, fs in
                let deletedDir = localDir.appendingPathComponent("Deleted", isDirectory: true)
                try FileManager.default.createDirectory(at: deletedDir, withIntermediateDirectories: true)
                try Data("{\"sessionId\":\"\(sid)\"}".utf8).write(to: deletedDir.appendingPathComponent("\(sid).deleted"))
                fs.failReadData = { url in
                    url.path.contains("/Deleted/") ? NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES)) : nil
                }
            }),
            ("CorruptedJSON", { localDir, sid, _ in
                let deletedDir = localDir.appendingPathComponent("Deleted", isDirectory: true)
                try FileManager.default.createDirectory(at: deletedDir, withIntermediateDirectories: true)
                try Data("{corrupted-json".utf8).write(to: deletedDir.appendingPathComponent("\(sid).deleted"))
            })
        ]

        for testCase in cases {
            let localDir = try makeTempDir("R4_02_11_\(testCase.label)")
            let remoteDir = try makeTempDir("R4_02_11_Remote_\(testCase.label)")
            defer {
                try? FileManager.default.removeItem(at: localDir)
                try? FileManager.default.removeItem(at: remoteDir)
            }

            let scopeId = TripSyncOutboxStore.scopeId(for: remoteDir)
            let sid = "r4-02-failclosed-\(testCase.label)"
            let trip = makeTrip(id: sid)

            let seedStore = TripRecorderStore(storageDirectory: localDir)
            let seedOutbox = TripSyncOutboxStore(storageDirectory: localDir)
            _ = try seedStore.save(trip, bypassMinimumDistance: true, notifySyncHooks: false)
            try TripFolderSyncEngine.pushTrip(trip, to: remoteDir)
            try seedOutbox.preparePendingDeletion(sessionId: sid, scopeId: scopeId, transactionId: "tx-fc")

            let fs = FaultingFileSystem()
            try testCase.setup(localDir, sid, fs)

            let store = TripRecorderStore(storageDirectory: localDir, fileSystem: fs)
            let outbox = TripSyncOutboxStore(storageDirectory: localDir, fileSystem: fs)
            let report = TripFolderSyncEngine.syncNow(
                localStore: store,
                folderURL: remoteDir,
                outboxStore: outbox,
                syncScopeId: scopeId
            )
            XCTAssertGreaterThan(report.failedCount, 0, "\(testCase.label) must fail closed")
            XCTAssertFalse(report.errors.isEmpty)

            // `.preparing` MUST remain untouched (neither rolled back nor upgraded), remote trip preserved
            guard case .loaded(let records) = TripSyncOutboxStore(storageDirectory: localDir).pendingDeletionRecordsOutcome(scopeId: scopeId) else {
                XCTFail("Outbox must remain readable")
                return
            }
            XCTAssertEqual(records.count, 1)
            XCTAssertEqual(records.first?.phase, .preparing)
            XCTAssertEqual(TripRecorderStore(storageDirectory: remoteDir).loadAll(), [trip])
        }
    }

    /// R4-02 #12 (updated for R5-01 P0): Crash AFTER local formal file was already removed, BEFORE `.committed` persisted:
    /// - With matching Step 2 `Deleted/` transaction marker (`keepDeletedMarker == true`, guaranteed by R5-01 before `.committed`):
    ///   `reconcile` upgrades `.preparing` to `.committed` and completes remote deletion.
    /// - Without any matching `Deleted/` transaction marker (`keepDeletedMarker == false`, indistinguishable from another
    ///   folder deleting the local file while this scope was only `.preparing`): R5-01 forbids blind upgrade on file absence,
    ///   rolls back `.preparing`, preserves the remote trip, and writes no remote tombstone.
    func testR4_02_12_CrashAfterFormalRemovedBeforeCommit_UpgradesAndDeletesRemote() throws {
        for keepDeletedMarker in [false, true] {
            let localDir = try makeTempDir("R4_02_12_Local_\(keepDeletedMarker)")
            let remoteDir = try makeTempDir("R4_02_12_Remote_\(keepDeletedMarker)")
            defer {
                try? FileManager.default.removeItem(at: localDir)
                try? FileManager.default.removeItem(at: remoteDir)
            }

            let scopeId = TripSyncOutboxStore.scopeId(for: remoteDir)
            let sid = "r4-02-after-remove-\(keepDeletedMarker)"
            let trip = makeTrip(id: sid)

            do {
                let store1 = TripRecorderStore(storageDirectory: localDir)
                let outbox1 = TripSyncOutboxStore(storageDirectory: localDir)
                _ = try store1.save(trip, bypassMinimumDistance: true, notifySyncHooks: false)
                try TripFolderSyncEngine.pushTrip(trip, to: remoteDir)

                try outbox1.preparePendingDeletion(sessionId: sid, scopeId: scopeId, transactionId: "tx-after-remove")
                if keepDeletedMarker {
                    let deletedDir = localDir.appendingPathComponent("Deleted", isDirectory: true)
                    try FileManager.default.createDirectory(at: deletedDir, withIntermediateDirectories: true)
                    let marker = LocalDeletionMarkerRecord(
                        sessionId: sid,
                        deletedAt: 1_760_000_200,
                        scopeId: scopeId,
                        transactionId: "tx-after-remove",
                        stage: "local_delete_intent"
                    )
                    try JSONEncoder().encode(marker).write(to: deletedDir.appendingPathComponent("\(sid).deleted"))
                }
                // Local formal file removed, crash before commitPendingDeletion
                try store1.delete(tripId: sid, notifySyncHooks: false)
            }

            let store2 = TripRecorderStore(storageDirectory: localDir)
            let outbox2 = TripSyncOutboxStore(storageDirectory: localDir)
            let syncReport = TripFolderSyncEngine.syncNow(
                localStore: store2,
                folderURL: remoteDir,
                outboxStore: outbox2,
                syncScopeId: scopeId
            )
            XCTAssertEqual(syncReport.failedCount, 0)
            if keepDeletedMarker {
                XCTAssertEqual(syncReport.pulledCount, 0)
                XCTAssertEqual(syncReport.deletedRemoteCount, 1)
                XCTAssertTrue(store2.loadAll().isEmpty)
                XCTAssertTrue(TripRecorderStore(storageDirectory: remoteDir).loadAll().isEmpty)
                XCTAssertTrue(TripFolderSyncEngine.readTombstones(in: remoteDir).contains(sid))
            } else {
                XCTAssertEqual(syncReport.deletedRemoteCount, 0)
                XCTAssertEqual(TripRecorderStore(storageDirectory: remoteDir).loadAll(), [trip])
                XCTAssertFalse(TripFolderSyncEngine.readTombstones(in: remoteDir).contains(sid))
                if case .loaded(let records) = outbox2.pendingDeletionRecordsOutcome(scopeId: scopeId) {
                    XCTAssertTrue(records.isEmpty, "Unattributed missing-file .preparing must roll back under R5-01")
                } else {
                    XCTFail("Outbox must remain readable")
                }
            }
        }
    }
}
