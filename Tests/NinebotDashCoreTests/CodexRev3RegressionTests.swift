// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

import Foundation
import XCTest
@testable import NinebotDashCore

/// Codex Rev 3 Regression Tests (Phase 1: iOS + Swift Core)
/// Covers ALL mandatory scenarios for R3-01 (P0), R3-02 (P0), R3-03 (P1), and R3-04 (P1).
/// Uses the exact production `TripSyncOutboxStore.makeCloudDeletionTransactionHooks(bindingState:onCommitted:)`
/// and `TripArchiveTransfer.importData(..., bindingState:, outboxStore:)` entry points.
final class CodexRev3RegressionTests: XCTestCase {

    // MARK: - Fault-Injecting & Synchronizing FileSystem

    private final class FaultingFileSystem: TripFileSystem, @unchecked Sendable {
        private let base = DefaultTripFileSystem()
        private let lock = NSLock()
        var failContentsOfDirectory: ((URL) -> Error?)?
        var failWriteAtomic: ((URL) -> Error?)?
        var failRemoveItem: ((URL) -> Error?)?
        var failReadData: ((URL) -> Error?)?
        var onBeforeRemoveItem: ((URL) -> Void)?
        var onAfterWriteAtomic: ((URL) -> Void)?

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
        func modify(_ body: (inout T) -> Void) {
            lock.withLock { body(&_value) }
        }
    }

    private func makeTempDir(_ label: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("NinebotDashRev3_\(label)_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeTrip(
        id: String,
        startedAt: TimeInterval = 1_760_000_000,
        note: String? = nil,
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

    private func makeGPXData(latOffset: Double = 0.0) -> (data: Data, expectedSessionId: String) {
        let lat1 = 31.23040 + latOffset
        let lon1 = 121.47370
        let lat2 = 31.23540 + latOffset
        let lon2 = 121.48000
        let t1: TimeInterval = 1_760_000_000
        let t2: TimeInterval = 1_760_000_600
        let gpx = """
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx version="1.1" creator="NinebotDashTests">
          <trk><name>Test GPX</name><trkseg>
            <trkpt lat="\(String(format: "%.5f", lat1))" lon="\(String(format: "%.5f", lon1))"><ele>10.0</ele><time>2025-10-09T08:53:20Z</time></trkpt>
            <trkpt lat="\(String(format: "%.5f", lat2))" lon="\(String(format: "%.5f", lon2))"><ele>12.0</ele><time>2025-10-09T09:03:20Z</time></trkpt>
          </trkseg></trk>
        </gpx>
        """
        let expectedId = GPXDeterministicFingerprint.sessionIdForTesting(points: [
            (lat: lat1, lon: lon1, ele: 10.0, time: t1),
            (lat: lat2, lon: lon2, ele: 12.0, time: t2)
        ])
        return (Data(gpx.utf8), expectedId)
    }

    // =========================================================================
    // MARK: - R3-01 (P0): Deletion Transaction Scope/Epoch/TxId Binding
    // =========================================================================

    /// 1. prepare(A) -> switch to B -> commit => commits ONLY to A, B has 0 records, drain not triggered for B.
    func testR3_01_PrepareA_SwitchB_CommitCommitsOnlyToAAndNeverPollutesB() throws {
        let localDir = try makeTempDir("R3_01_SwitchB_Commit")
        let folderA = try makeTempDir("R3_01_FolderA_1")
        let folderB = try makeTempDir("R3_01_FolderB_1")
        defer {
            try? FileManager.default.removeItem(at: localDir)
            try? FileManager.default.removeItem(at: folderA)
            try? FileManager.default.removeItem(at: folderB)
        }

        let scopeA = TripSyncOutboxStore.scopeId(for: folderA)
        let scopeB = TripSyncOutboxStore.scopeId(for: folderB)
        let fs = FaultingFileSystem()
        let store = TripRecorderStore(storageDirectory: localDir, fileSystem: fs)
        let outbox = TripSyncOutboxStore(storageDirectory: localDir, fileSystem: fs)
        let bindingState = TripCloudBindingState(initialScopeId: scopeA)
        let coordinator = TripDraftCoordinator(sessionHub: CustomRideSessionHub(), recorderStore: store)

        let sid = "trip-r3-01-switch-b-commit"
        _ = try store.save(makeTrip(id: sid), bypassMinimumDistance: true)

        let committedEvents = AtomicBox<[(scopeId: String?, stillSame: Bool)]>([])
        coordinator.setCloudDeletionTransactionHooks(
            outbox.makeCloudDeletionTransactionHooks(bindingState: bindingState) { ctx, stillSame in
                committedEvents.modify { $0.append((ctx.scopeId, stillSame)) }
            }
        )

        // Switch from A -> B right after prepare(A) and before local formal delete finishes.
        fs.onBeforeRemoveItem = { url in
            if url.lastPathComponent.hasPrefix("trip_") {
                bindingState.update(scopeId: scopeB)
            }
        }

        let result = coordinator.deleteFormalTripSync(sessionId: sid)
        guard case .success = result else {
            XCTFail("Delete should succeed cleanly")
            return
        }

        guard case .loaded(let recordsA) = outbox.pendingDeletionRecordsOutcome(scopeId: scopeA),
              case .loaded(let recordsB) = outbox.pendingDeletionRecordsOutcome(scopeId: scopeB) else {
            XCTFail("Expected readable outbox records")
            return
        }

        XCTAssertTrue(recordsB.isEmpty, "Folder B must NOT receive A's deletion")
        XCTAssertEqual(recordsA.count, 1)
        XCTAssertEqual(recordsA.first?.sessionId, sid)
        XCTAssertEqual(recordsA.first?.phase, .committed, "Folder A must retain its committed deletion")
        XCTAssertEqual(committedEvents.value.count, 1)
        XCTAssertEqual(committedEvents.value.first?.scopeId, scopeA)
        XCTAssertEqual(committedEvents.value.first?.stillSame, false, "Must NOT trigger B's drain")
    }

    /// 2. prepare(A) -> switch to B -> local delete fails -> rollback rolls back ONLY A, never touches B.
    func testR3_01_PrepareA_SwitchB_RollbackRollsBackOnlyAAndNeverTouchesB() throws {
        let localDir = try makeTempDir("R3_01_SwitchB_Rollback")
        let folderA = try makeTempDir("R3_01_FolderA_2")
        let folderB = try makeTempDir("R3_01_FolderB_2")
        defer {
            try? FileManager.default.removeItem(at: localDir)
            try? FileManager.default.removeItem(at: folderA)
            try? FileManager.default.removeItem(at: folderB)
        }

        let scopeA = TripSyncOutboxStore.scopeId(for: folderA)
        let scopeB = TripSyncOutboxStore.scopeId(for: folderB)
        let fs = FaultingFileSystem()
        let store = TripRecorderStore(storageDirectory: localDir, fileSystem: fs)
        let outbox = TripSyncOutboxStore(storageDirectory: localDir, fileSystem: fs)
        let bindingState = TripCloudBindingState(initialScopeId: scopeA)
        let coordinator = TripDraftCoordinator(sessionHub: CustomRideSessionHub(), recorderStore: store)

        let sid = "trip-r3-01-switch-b-rollback"
        _ = try store.save(makeTrip(id: sid), bypassMinimumDistance: true)
        // Folder B already has a pre-existing committed deletion for the same sessionId.
        try outbox.recordPendingDeletion(sessionId: sid, scopeId: scopeB)

        coordinator.setCloudDeletionTransactionHooks(
            outbox.makeCloudDeletionTransactionHooks(bindingState: bindingState)
        )

        // Inject Step 2 local deletion tombstone write failure after switching A -> B (pre-commit boundary under R4-02):
        // rollback MUST target only A's prepared transaction and never touch B's pre-existing deletion.
        fs.failWriteAtomic = { url in
            if url.path.contains("/Deleted/") {
                bindingState.update(scopeId: scopeB)
                return NSError(domain: NSPOSIXErrorDomain, code: Int(EIO))
            }
            return nil
        }

        let result = coordinator.deleteFormalTripSync(sessionId: sid)
        guard case .failure = result else {
            XCTFail("Delete should fail due to EIO")
            return
        }

        guard case .loaded(let recordsA) = outbox.pendingDeletionRecordsOutcome(scopeId: scopeA),
              case .loaded(let recordsB) = outbox.pendingDeletionRecordsOutcome(scopeId: scopeB) else {
            XCTFail("Expected readable outbox records")
            return
        }

        XCTAssertTrue(recordsA.isEmpty, "Folder A's prepared deletion must be rolled back")
        XCTAssertEqual(recordsB.count, 1, "Folder B's pre-existing pending deletion must NOT be touched by A's rollback")
        XCTAssertEqual(recordsB.first?.phase, .committed)
    }

    /// 3. prepare(A) -> unbind -> commit => commits to A, does not trigger drain.
    func testR3_01_PrepareA_Unbind_CommitCommitsToAWithoutTriggeringDrain() throws {
        let localDir = try makeTempDir("R3_01_Unbind")
        let folderA = try makeTempDir("R3_01_FolderA_3")
        defer {
            try? FileManager.default.removeItem(at: localDir)
            try? FileManager.default.removeItem(at: folderA)
        }

        let scopeA = TripSyncOutboxStore.scopeId(for: folderA)
        let fs = FaultingFileSystem()
        let store = TripRecorderStore(storageDirectory: localDir, fileSystem: fs)
        let outbox = TripSyncOutboxStore(storageDirectory: localDir, fileSystem: fs)
        let bindingState = TripCloudBindingState(initialScopeId: scopeA)
        let coordinator = TripDraftCoordinator(sessionHub: CustomRideSessionHub(), recorderStore: store)

        let sid = "trip-r3-01-unbind-commit"
        _ = try store.save(makeTrip(id: sid), bypassMinimumDistance: true)

        let stillSameFlag = AtomicBox<Bool?>(nil)
        coordinator.setCloudDeletionTransactionHooks(
            outbox.makeCloudDeletionTransactionHooks(bindingState: bindingState) { _, stillSame in
                stillSameFlag.value = stillSame
            }
        )

        fs.onBeforeRemoveItem = { url in
            if url.lastPathComponent.hasPrefix("trip_") {
                bindingState.update(scopeId: nil)
            }
        }

        let result = coordinator.deleteFormalTripSync(sessionId: sid)
        guard case .success = result else {
            XCTFail("Delete should succeed")
            return
        }

        guard case .loaded(let recordsA) = outbox.pendingDeletionRecordsOutcome(scopeId: scopeA) else {
            XCTFail("Expected readable outbox A")
            return
        }
        XCTAssertEqual(recordsA.count, 1)
        XCTAssertEqual(recordsA.first?.phase, .committed)
        XCTAssertEqual(stillSameFlag.value, false, "Unbind changed epoch; must not trigger drain")
    }

    /// 4. Unbound at begin -> bind B mid-delete -> commit => B has 0 records and onTripDeleted is NOT called.
    func testR3_01_UnboundPrepare_BindB_CommitDoesNotPolluteB() throws {
        let localDir = try makeTempDir("R3_01_Unbound_BindB")
        let folderB = try makeTempDir("R3_01_FolderB_4")
        defer {
            try? FileManager.default.removeItem(at: localDir)
            try? FileManager.default.removeItem(at: folderB)
        }

        let scopeB = TripSyncOutboxStore.scopeId(for: folderB)
        let fs = FaultingFileSystem()
        let store = TripRecorderStore(storageDirectory: localDir, fileSystem: fs)
        let outbox = TripSyncOutboxStore(storageDirectory: localDir, fileSystem: fs)
        let bindingState = TripCloudBindingState(initialScopeId: nil)
        let coordinator = TripDraftCoordinator(sessionHub: CustomRideSessionHub(), recorderStore: store)

        let sid = "trip-r3-01-unbound-bind-b"
        _ = try store.save(makeTrip(id: sid), bypassMinimumDistance: true)

        let fallbackDeletedCalled = AtomicBox<Bool>(false)
        store.onTripDeleted = { _ in fallbackDeletedCalled.value = true }

        // Production pattern: hooks permanently registered even when unbound!
        coordinator.setCloudDeletionTransactionHooks(
            outbox.makeCloudDeletionTransactionHooks(bindingState: bindingState)
        )

        fs.onBeforeRemoveItem = { url in
            if url.lastPathComponent.hasPrefix("trip_") {
                bindingState.update(scopeId: scopeB)
            }
        }

        let result = coordinator.deleteFormalTripSync(sessionId: sid)
        guard case .success = result else {
            XCTFail("Delete should succeed")
            return
        }

        guard case .loaded(let recordsB) = outbox.pendingDeletionRecordsOutcome(scopeId: scopeB) else {
            XCTFail("Expected readable outbox B")
            return
        }
        XCTAssertFalse(fallbackDeletedCalled.value, "onTripDeleted fallback must NOT fire when hooks are permanently registered")
        XCTAssertTrue(recordsB.isEmpty, "Unbound deletion must NOT pollute newly bound Folder B")
    }

    /// 5. prepare(A, epoch=1) -> switch B (epoch=2) -> switch back A (epoch=3) -> commit verifies epoch.
    func testR3_01_PrepareA_SwitchB_SwitchBackA_CommitChecksEpoch() throws {
        let localDir = try makeTempDir("R3_01_ABA")
        let folderA = try makeTempDir("R3_01_FolderA_5")
        let folderB = try makeTempDir("R3_01_FolderB_5")
        defer {
            try? FileManager.default.removeItem(at: localDir)
            try? FileManager.default.removeItem(at: folderA)
            try? FileManager.default.removeItem(at: folderB)
        }

        let scopeA = TripSyncOutboxStore.scopeId(for: folderA)
        let scopeB = TripSyncOutboxStore.scopeId(for: folderB)
        let fs = FaultingFileSystem()
        let store = TripRecorderStore(storageDirectory: localDir, fileSystem: fs)
        let outbox = TripSyncOutboxStore(storageDirectory: localDir, fileSystem: fs)
        let bindingState = TripCloudBindingState(initialScopeId: scopeA)
        let coordinator = TripDraftCoordinator(sessionHub: CustomRideSessionHub(), recorderStore: store)

        let sid = "trip-r3-01-aba-epoch"
        _ = try store.save(makeTrip(id: sid), bypassMinimumDistance: true)

        let capturedEpochAndSame = AtomicBox<(txEpoch: UInt64, currentEpoch: UInt64, stillSame: Bool)?>(nil)
        coordinator.setCloudDeletionTransactionHooks(
            outbox.makeCloudDeletionTransactionHooks(bindingState: bindingState) { ctx, stillSame in
                capturedEpochAndSame.value = (ctx.bindingEpoch, bindingState.currentEpoch(), stillSame)
            }
        )

        fs.onBeforeRemoveItem = { url in
            if url.lastPathComponent.hasPrefix("trip_") {
                bindingState.update(scopeId: scopeB)
                bindingState.update(scopeId: scopeA)
            }
        }

        let result = coordinator.deleteFormalTripSync(sessionId: sid)
        guard case .success = result else {
            XCTFail("Delete should succeed")
            return
        }

        guard case .loaded(let recordsA) = outbox.pendingDeletionRecordsOutcome(scopeId: scopeA),
              case .loaded(let recordsB) = outbox.pendingDeletionRecordsOutcome(scopeId: scopeB) else {
            XCTFail("Expected readable outbox records")
            return
        }
        XCTAssertTrue(recordsB.isEmpty)
        XCTAssertEqual(recordsA.count, 1)
        XCTAssertEqual(recordsA.first?.phase, .committed)
        let info = try XCTUnwrap(capturedEpochAndSame.value)
        XCTAssertNotEqual(info.txEpoch, info.currentEpoch, "Epoch must advance across A->B->A")
        XCTAssertFalse(info.stillSame, "ABA epoch mismatch must be detected via bindingEpoch")
    }

    /// 6. Old tx rollback MUST NOT delete a newer tx's `.preparing` record or any `.committed` record for same ID.
    func testR3_01_InterleavedOldTxRollbackCannotDeleteNewTxOrCommittedRecord() throws {
        let localDir = try makeTempDir("R3_01_TxIdIsolation")
        let folderA = try makeTempDir("R3_01_FolderA_6")
        defer {
            try? FileManager.default.removeItem(at: localDir)
            try? FileManager.default.removeItem(at: folderA)
        }

        let scopeA = TripSyncOutboxStore.scopeId(for: folderA)
        let outbox = TripSyncOutboxStore(storageDirectory: localDir)
        let sid = "trip-r3-01-txid"

        // Old tx1 prepares, then new tx2 prepares with a different transactionId.
        try outbox.preparePendingDeletion(sessionId: sid, scopeId: scopeA, transactionId: "tx-old-1")
        try outbox.preparePendingDeletion(sessionId: sid, scopeId: scopeA, transactionId: "tx-new-2")

        // Stale rollback for tx-old-1 MUST NOT delete tx-new-2's preparing record!
        try outbox.rollbackPreparedDeletion(sessionId: sid, scopeId: scopeA, transactionId: "tx-old-1")
        guard case .loaded(let afterOldRollback) = outbox.pendingDeletionRecordsOutcome(scopeId: scopeA) else {
            XCTFail("Expected readable outbox")
            return
        }
        XCTAssertEqual(afterOldRollback.count, 1)
        XCTAssertEqual(afterOldRollback.first?.transactionId, "tx-new-2")
        XCTAssertEqual(afterOldRollback.first?.phase, .preparing)

        // Commit tx-new-2 -> subsequent rollback with even matching tx-new-2 MUST NOT delete a `.committed` record!
        try outbox.commitPendingDeletion(sessionId: sid, scopeId: scopeA, transactionId: "tx-new-2")
        try outbox.rollbackPreparedDeletion(sessionId: sid, scopeId: scopeA, transactionId: "tx-new-2")
        guard case .loaded(let afterCommitRollback) = outbox.pendingDeletionRecordsOutcome(scopeId: scopeA) else {
            XCTFail("Expected readable outbox")
            return
        }
        XCTAssertEqual(afterCommitRollback.count, 1)
        XCTAssertEqual(afterCommitRollback.first?.phase, .committed)
    }

    /// 7. Concurrent `reconcilePreparedDeletions` during active `prepare` (real multithreaded barrier, no sleep).
    func testR3_01_ConcurrentReconcileDuringActivePrepareMustNotRollbackLiveTx() throws {
        let localDir = try makeTempDir("R3_01_ConcurrentReconcile")
        let folderA = try makeTempDir("R3_01_FolderA_7")
        defer {
            try? FileManager.default.removeItem(at: localDir)
            try? FileManager.default.removeItem(at: folderA)
        }

        let scopeA = TripSyncOutboxStore.scopeId(for: folderA)
        let fs = FaultingFileSystem()
        let store = TripRecorderStore(storageDirectory: localDir, fileSystem: fs)
        let outbox = TripSyncOutboxStore(storageDirectory: localDir, fileSystem: fs)
        let bindingState = TripCloudBindingState(initialScopeId: scopeA)
        let coordinator = TripDraftCoordinator(sessionHub: CustomRideSessionHub(), recorderStore: store)

        let sid = "trip-r3-01-concurrent-reconcile"
        _ = try store.save(makeTrip(id: sid), bypassMinimumDistance: true)

        coordinator.setCloudDeletionTransactionHooks(
            outbox.makeCloudDeletionTransactionHooks(bindingState: bindingState)
        )

        let enteredBeforeLocalDelete = DispatchSemaphore(value: 0)
        let allowLocalDeleteToProceed = DispatchSemaphore(value: 0)
        let deleteFinished = DispatchGroup()

        fs.onBeforeRemoveItem = { url in
            if url.lastPathComponent.hasPrefix("trip_") {
                enteredBeforeLocalDelete.signal()
                _ = allowLocalDeleteToProceed.wait(timeout: .now() + 5.0)
            }
        }

        let deleteResultBox = AtomicBox<Result<TripDeletionOutcome, TripPersistenceError>?>(nil)
        deleteFinished.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            deleteResultBox.value = coordinator.deleteFormalTripSync(sessionId: sid)
            deleteFinished.leave()
        }

        // Wait until preparePendingDeletion has succeeded and coordinator is paused right before local delete.
        XCTAssertEqual(enteredBeforeLocalDelete.wait(timeout: .now() + 5.0), .success)

        // Concurrently run reconcilePreparedDeletions from another thread (as syncNow does!).
        let reconcileGroup = DispatchGroup()
        let rolledBackCountBox = AtomicBox<Int>(-1)
        reconcileGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            do {
                let res = try outbox.reconcilePreparedDeletions(scopeId: scopeA, localStore: store)
                rolledBackCountBox.value = res.rolledBack.count
            } catch {
                XCTFail("Unexpected reconcile I/O failure: \(error)")
            }
            reconcileGroup.leave()
        }
        XCTAssertEqual(reconcileGroup.wait(timeout: .now() + 5.0), .success)

        // While tx is live, reconcile MUST NOT roll back the `.preparing` marker (rolledBack == 0, still 1 preparing).
        XCTAssertEqual(rolledBackCountBox.value, 0, "Live in-process `.preparing` tx must NOT be rolled back by concurrent reconcile")
        if case .loaded(let liveRecords) = outbox.pendingDeletionRecordsOutcome(scopeId: scopeA) {
            XCTAssertEqual(liveRecords.count, 1)
            XCTAssertEqual(liveRecords.first?.phase, .preparing)
        } else {
            XCTFail("Expected readable live preparing record")
        }

        // Release local delete and wait for commit.
        allowLocalDeleteToProceed.signal()
        XCTAssertEqual(deleteFinished.wait(timeout: .now() + 5.0), .success)

        guard case .success = deleteResultBox.value else {
            XCTFail("Delete should complete cleanly")
            return
        }
        guard case .loaded(let finalRecords) = outbox.pendingDeletionRecordsOutcome(scopeId: scopeA) else {
            XCTFail("Expected readable final outbox")
            return
        }
        XCTAssertEqual(finalRecords.count, 1)
        XCTAssertEqual(finalRecords.first?.phase, .committed)
    }

    // =========================================================================
    // MARK: - R3-02 (P0): Startup Recovery & Whole-Trip Discard Isolation
    // =========================================================================

    /// 1. Register cloud hooks BEFORE startup recovery -> local `Deleted/` cleanup MUST NOT notify Folder B.
    func testR3_02_RegisterHooksBeforeStartupRecovery_LocalDeletedNeverNotifiesB() throws {
        let localDir = try makeTempDir("R3_02_HooksFirst")
        let folderB = try makeTempDir("R3_02_FolderB_1")
        defer {
            try? FileManager.default.removeItem(at: localDir)
            try? FileManager.default.removeItem(at: folderB)
        }

        let scopeB = TripSyncOutboxStore.scopeId(for: folderB)
        let store = TripRecorderStore(storageDirectory: localDir)
        let outbox = TripSyncOutboxStore(storageDirectory: localDir)
        let bindingState = TripCloudBindingState(initialScopeId: scopeB)
        let coordinator = TripDraftCoordinator(sessionHub: CustomRideSessionHub(), recorderStore: store)

        let sid = "trip-r3-02-hooks-first"
        _ = try store.save(makeTrip(id: sid), bypassMinimumDistance: true)
        try FileManager.default.createDirectory(at: coordinator.deletedMarkersRootURL, withIntermediateDirectories: true)
        try Data("{\"sessionId\":\"\(sid)\",\"deletedAt\":1760000100}".utf8)
            .write(to: coordinator.deletedMarkerURL(for: sid))

        let onTripDeletedCount = AtomicBox<Int>(0)
        store.onTripDeleted = { sessionId in
            onTripDeletedCount.modify { $0 += 1 }
            if let s = bindingState.currentScopeId() {
                try? outbox.recordPendingDeletion(sessionId: sessionId, scopeId: s)
            }
        }
        coordinator.setCloudDeletionTransactionHooks(
            outbox.makeCloudDeletionTransactionHooks(bindingState: bindingState)
        )

        let report = coordinator.performStartupRecoverySync()
        XCTAssertTrue(report.cleanedRedundantSessionIds.contains(sid))
        XCTAssertEqual(onTripDeletedCount.value, 0, "Startup recovery MUST pass notifySyncHooks: false")

        guard case .loaded(let pendingB) = outbox.pendingDeletionsOutcome(scopeId: scopeB) else {
            XCTFail("Expected readable outbox B")
            return
        }
        XCTAssertTrue(pendingB.isEmpty, "Folder B must NOT receive pending deletion from startup recovery")
    }

    /// 2. Startup recovery BEFORE registering cloud hooks -> local cleanup completes cleanly, B unaffected.
    func testR3_02_StartupRecoveryBeforeHooks_LocalDeletedNeverNotifiesB() throws {
        let localDir = try makeTempDir("R3_02_RecoveryFirst")
        let folderB = try makeTempDir("R3_02_FolderB_2")
        defer {
            try? FileManager.default.removeItem(at: localDir)
            try? FileManager.default.removeItem(at: folderB)
        }

        let scopeB = TripSyncOutboxStore.scopeId(for: folderB)
        let store = TripRecorderStore(storageDirectory: localDir)
        let outbox = TripSyncOutboxStore(storageDirectory: localDir)
        let coordinator = TripDraftCoordinator(sessionHub: CustomRideSessionHub(), recorderStore: store)

        let sid = "trip-r3-02-recovery-first"
        _ = try store.save(makeTrip(id: sid), bypassMinimumDistance: true)
        try FileManager.default.createDirectory(at: coordinator.deletedMarkersRootURL, withIntermediateDirectories: true)
        try Data("{\"sessionId\":\"\(sid)\",\"deletedAt\":1760000100}".utf8)
            .write(to: coordinator.deletedMarkerURL(for: sid))

        let report = coordinator.performStartupRecoverySync()
        XCTAssertTrue(report.cleanedRedundantSessionIds.contains(sid))
        XCTAssertFalse(FileManager.default.fileExists(atPath: coordinator.deletedMarkerURL(for: sid).path))

        // Now register hooks for B
        let bindingState = TripCloudBindingState(initialScopeId: scopeB)
        coordinator.setCloudDeletionTransactionHooks(
            outbox.makeCloudDeletionTransactionHooks(bindingState: bindingState)
        )
        guard case .loaded(let pendingB) = outbox.pendingDeletionsOutcome(scopeId: scopeB) else {
            XCTFail("Expected readable outbox B")
            return
        }
        XCTAssertTrue(pendingB.isEmpty)
    }

    /// 3. Concurrent startup recovery + cloud sync on Folder B => Folder B remote trip preserved, 0 deletions in B.
    func testR3_02_ConcurrentStartupRecoveryAndCloudSync_NeverDeletesFolderBRemote() throws {
        let localDir = try makeTempDir("R3_02_Concurrent")
        let folderB = try makeTempDir("R3_02_FolderB_3")
        defer {
            try? FileManager.default.removeItem(at: localDir)
            try? FileManager.default.removeItem(at: folderB)
        }

        let scopeB = TripSyncOutboxStore.scopeId(for: folderB)
        let store = TripRecorderStore(storageDirectory: localDir)
        let outbox = TripSyncOutboxStore(storageDirectory: localDir)
        let bindingState = TripCloudBindingState(initialScopeId: scopeB)
        let coordinator = TripDraftCoordinator(sessionHub: CustomRideSessionHub(), recorderStore: store)

        let sid = "trip-r3-02-concurrent-b"
        let remoteTrip = makeTrip(id: sid, note: "Folder B remote truth")
        // Put trip on Folder B remote AND stale local + Deleted marker from previous Folder A
        let remoteStoreB = TripRecorderStore(storageDirectory: folderB)
        _ = try remoteStoreB.save(remoteTrip, bypassMinimumDistance: true)
        _ = try store.save(remoteTrip, bypassMinimumDistance: true)
        try FileManager.default.createDirectory(at: coordinator.deletedMarkersRootURL, withIntermediateDirectories: true)
        try Data("{\"sessionId\":\"\(sid)\",\"deletedAt\":1760000100}".utf8)
            .write(to: coordinator.deletedMarkerURL(for: sid))

        store.onTripDeleted = { sessionId in
            if let s = bindingState.currentScopeId() {
                try? outbox.recordPendingDeletion(sessionId: sessionId, scopeId: s)
            }
        }
        coordinator.setCloudDeletionTransactionHooks(
            outbox.makeCloudDeletionTransactionHooks(bindingState: bindingState)
        )

        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            _ = coordinator.performStartupRecoverySync()
            group.leave()
        }
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            _ = TripFolderSyncEngine.syncNow(
                localStore: store,
                folderURL: folderB,
                outboxStore: outbox,
                syncScopeId: scopeB
            )
            group.leave()
        }
        XCTAssertEqual(group.wait(timeout: .now() + 5.0), .success)

        // Folder B remote trip MUST still exist untouched, and B outbox MUST have 0 pending deletions!
        guard case .valid(let stillInB) = remoteStoreB.findValidFormalTrip(sessionId: sid) else {
            XCTFail("Folder B's remote trip was mistakenly deleted!")
            return
        }
        XCTAssertEqual(stillInB.summary.note, "Folder B remote truth")
        guard case .loaded(let pendingB) = outbox.pendingDeletionsOutcome(scopeId: scopeB) else {
            XCTFail("Expected readable outbox B")
            return
        }
        XCTAssertTrue(pendingB.isEmpty)
    }

    /// 4. Folder A's local `Deleted/` marker + bound Folder B -> startup recovery cleans local, then sync B pulls B's trip cleanly.
    func testR3_02_FolderALocalDeletedMarkerWithBoundB_SyncBPullsCleanly() throws {
        let localDir = try makeTempDir("R3_02_ADeleted_SyncB")
        let folderB = try makeTempDir("R3_02_FolderB_4")
        defer {
            try? FileManager.default.removeItem(at: localDir)
            try? FileManager.default.removeItem(at: folderB)
        }

        let scopeB = TripSyncOutboxStore.scopeId(for: folderB)
        let store = TripRecorderStore(storageDirectory: localDir)
        let outbox = TripSyncOutboxStore(storageDirectory: localDir)
        let bindingState = TripCloudBindingState(initialScopeId: scopeB)
        let coordinator = TripDraftCoordinator(sessionHub: CustomRideSessionHub(), recorderStore: store)

        let sid = "trip-r3-02-a-deleted-b-pulls"
        let tripB = makeTrip(id: sid, note: "Belongs to Folder B")
        _ = try TripRecorderStore(storageDirectory: folderB).save(tripB, bypassMinimumDistance: true)
        _ = try store.save(tripB, bypassMinimumDistance: true)
        try FileManager.default.createDirectory(at: coordinator.deletedMarkersRootURL, withIntermediateDirectories: true)
        try Data("{\"sessionId\":\"\(sid)\",\"deletedAt\":1760000100}".utf8)
            .write(to: coordinator.deletedMarkerURL(for: sid))

        store.onTripDeleted = { sessionId in
            if let s = bindingState.currentScopeId() {
                try? outbox.recordPendingDeletion(sessionId: sessionId, scopeId: s)
            }
        }

        _ = coordinator.performStartupRecoverySync()

        let syncReport = TripFolderSyncEngine.syncNow(
            localStore: store,
            folderURL: folderB,
            outboxStore: outbox,
            syncScopeId: scopeB
        )
        XCTAssertEqual(syncReport.deletedRemoteCount, 0, "Folder B remote must NOT be deleted")
        XCTAssertEqual(syncReport.pulledCount, 1, "Folder B remote trip should pull cleanly to local")
    }

    /// 5. Local `Deleted/` marker exists when formal file is ALREADY absent -> startup recovery never notifies B.
    func testR3_02_LocalDeletedMarkerWithFormalFileAlreadyAbsent_NeverNotifiesB() throws {
        let localDir = try makeTempDir("R3_02_FormalAbsent")
        let folderB = try makeTempDir("R3_02_FolderB_5")
        defer {
            try? FileManager.default.removeItem(at: localDir)
            try? FileManager.default.removeItem(at: folderB)
        }

        let scopeB = TripSyncOutboxStore.scopeId(for: folderB)
        let store = TripRecorderStore(storageDirectory: localDir)
        let outbox = TripSyncOutboxStore(storageDirectory: localDir)
        let coordinator = TripDraftCoordinator(sessionHub: CustomRideSessionHub(), recorderStore: store)

        let sid = "trip-r3-02-formal-absent"
        try FileManager.default.createDirectory(at: coordinator.deletedMarkersRootURL, withIntermediateDirectories: true)
        try Data("{\"sessionId\":\"\(sid)\",\"deletedAt\":1760000100}".utf8)
            .write(to: coordinator.deletedMarkerURL(for: sid))

        let onTripDeletedCount = AtomicBox<Int>(0)
        store.onTripDeleted = { _ in onTripDeletedCount.modify { $0 += 1 } }

        let report = coordinator.performStartupRecoverySync()
        XCTAssertTrue(report.cleanedRedundantSessionIds.contains(sid))
        XCTAssertEqual(onTripDeletedCount.value, 0)
        guard case .loaded(let pendingB) = outbox.pendingDeletionsOutcome(scopeId: scopeB) else {
            XCTFail("Expected readable outbox B")
            return
        }
        XCTAssertTrue(pendingB.isEmpty)
    }

    /// 6. Folder A has `.preparing`/`.committed` tx + local `Deleted/`, restart bound to Folder B -> A keeps its record, B has 0.
    func testR3_02_FolderAPendingTx_RestartBoundToB_OnlyARetainsRecord() throws {
        let localDir = try makeTempDir("R3_02_RestartBoundB")
        let folderA = try makeTempDir("R3_02_FolderA_6")
        let folderB = try makeTempDir("R3_02_FolderB_6")
        defer {
            try? FileManager.default.removeItem(at: localDir)
            try? FileManager.default.removeItem(at: folderA)
            try? FileManager.default.removeItem(at: folderB)
        }

        let scopeA = TripSyncOutboxStore.scopeId(for: folderA)
        let scopeB = TripSyncOutboxStore.scopeId(for: folderB)
        let store = TripRecorderStore(storageDirectory: localDir)
        let outbox = TripSyncOutboxStore(storageDirectory: localDir)
        let coordinator = TripDraftCoordinator(sessionHub: CustomRideSessionHub(), recorderStore: store)

        let sid = "trip-r3-02-restart-a-to-b"
        try outbox.preparePendingDeletion(sessionId: sid, scopeId: scopeA, transactionId: "tx-a-crash")
        try FileManager.default.createDirectory(at: coordinator.deletedMarkersRootURL, withIntermediateDirectories: true)
        try Data("{\"sessionId\":\"\(sid)\",\"deletedAt\":1760000100}".utf8)
            .write(to: coordinator.deletedMarkerURL(for: sid))

        // App restarts bound to Folder B
        let bindingState = TripCloudBindingState(initialScopeId: scopeB)
        store.onTripDeleted = { sessionId in
            if let s = bindingState.currentScopeId() {
                try? outbox.recordPendingDeletion(sessionId: sessionId, scopeId: s)
            }
        }
        coordinator.setCloudDeletionTransactionHooks(
            outbox.makeCloudDeletionTransactionHooks(bindingState: bindingState)
        )

        _ = coordinator.performStartupRecoverySync()

        guard case .loaded(let recordsA) = outbox.pendingDeletionRecordsOutcome(scopeId: scopeA),
              case .loaded(let recordsB) = outbox.pendingDeletionRecordsOutcome(scopeId: scopeB) else {
            XCTFail("Expected readable outbox records")
            return
        }
        XCTAssertEqual(recordsA.count, 1, "Folder A's pending deletion tx must remain intact")
        XCTAssertTrue(recordsB.isEmpty, "Folder B must NOT be polluted on restart")
    }

    /// 7. `discardDraftSync(forceDiscardWholeTrip: true)` uses 2-phase cloud deletion hooks (aborts on ENOSPC & isolates folder switch).
    func testR3_02_DiscardWholeTripUsesTwoPhaseHooksAndIsolatesFolderSwitch() throws {
        let localDir = try makeTempDir("R3_02_DiscardWholeTrip")
        let folderA = try makeTempDir("R3_02_FolderA_7")
        let folderB = try makeTempDir("R3_02_FolderB_7")
        defer {
            try? FileManager.default.removeItem(at: localDir)
            try? FileManager.default.removeItem(at: folderA)
            try? FileManager.default.removeItem(at: folderB)
        }

        let scopeA = TripSyncOutboxStore.scopeId(for: folderA)
        let scopeB = TripSyncOutboxStore.scopeId(for: folderB)
        let fs = FaultingFileSystem()
        let store = TripRecorderStore(storageDirectory: localDir, fileSystem: fs)
        let outbox = TripSyncOutboxStore(storageDirectory: localDir, fileSystem: fs)
        let bindingState = TripCloudBindingState(initialScopeId: scopeA)
        let coordinator = TripDraftCoordinator(sessionHub: CustomRideSessionHub(), recorderStore: store)

        let sid1 = "trip-r3-02-discard-enospc"
        _ = try store.save(makeTrip(id: sid1), bypassMinimumDistance: true)
        coordinator.setCloudDeletionTransactionHooks(
            outbox.makeCloudDeletionTransactionHooks(bindingState: bindingState)
        )

        // (a) Fail prepare with ENOSPC -> local formal trip MUST survive!
        fs.failWriteAtomic = { url in
            url.path.contains("SyncPendingDeletions") ? NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC)) : nil
        }
        let failResult = coordinator.discardDraftSync(sessionId: sid1, forceDiscardWholeTrip: true)
        guard case .failure = failResult else {
            XCTFail("Whole-trip discard must fail when prepare hits ENOSPC")
            return
        }
        guard case .valid = store.findValidFormalTrip(sessionId: sid1) else {
            XCTFail("Local formal trip must remain intact when prepare fails")
            return
        }

        // (b) Prepare succeeds in A, then switch to B before local delete -> commits ONLY to A, B has 0!
        fs.failWriteAtomic = nil
        let sid2 = "trip-r3-02-discard-switch-b"
        _ = try store.save(makeTrip(id: sid2), bypassMinimumDistance: true)
        fs.onBeforeRemoveItem = { url in
            if url.lastPathComponent.hasPrefix("trip_") {
                bindingState.update(scopeId: scopeB)
            }
        }
        let okResult = coordinator.discardDraftSync(sessionId: sid2, forceDiscardWholeTrip: true)
        guard case .success = okResult else {
            XCTFail("Whole-trip discard should succeed")
            return
        }
        guard case .loaded(let recordsA) = outbox.pendingDeletionRecordsOutcome(scopeId: scopeA),
              case .loaded(let recordsB) = outbox.pendingDeletionRecordsOutcome(scopeId: scopeB) else {
            XCTFail("Expected readable outbox records")
            return
        }
        XCTAssertTrue(recordsB.isEmpty, "Folder B must NOT receive A's whole-trip discard deletion")
        XCTAssertEqual(recordsA.filter { $0.sessionId == sid2 && $0.phase == .committed }.count, 1)
    }

    // =========================================================================
    // MARK: - R3-03 (P1): Production Import Path Scope & Mid-Import Switch
    // =========================================================================

    /// 1. Active bound directory confirmed deletion blocks single trip JSON, `.ndtrips.json` bundle, and GPX.
    func testR3_03_ActiveScopeConfirmedDeletionBlocksSingleBundleAndGPX() throws {
        let localDir = try makeTempDir("R3_03_ActiveConfirmed")
        let folderA = try makeTempDir("R3_03_FolderA_1")
        defer {
            try? FileManager.default.removeItem(at: localDir)
            try? FileManager.default.removeItem(at: folderA)
        }

        let scopeA = TripSyncOutboxStore.scopeId(for: folderA)
        let store = TripRecorderStore(storageDirectory: localDir)
        let outbox = TripSyncOutboxStore(storageDirectory: localDir)
        let bindingState = TripCloudBindingState(initialScopeId: scopeA)

        // Single trip + bundle
        let sid = "trip-r3-03-confirmed"
        let trip = makeTrip(id: sid)
        try outbox.recordConfirmedDeletion(sessionId: sid, scopeId: scopeA)

        let singleData = try TripArchiveTransfer.exportSingleTripJSON(trip)
        let singleReport = TripArchiveTransfer.importData(
            singleData,
            fileName: "single.json",
            into: store,
            allowOverwrite: false,
            bindingState: bindingState,
            outboxStore: outbox
        )
        XCTAssertEqual(singleReport.importedCount, 0)
        XCTAssertEqual(singleReport.skippedDeletedCount, 1)

        let bundle = TripBackupBundle(trips: [trip])
        let bundleData = try JSONEncoder().encode(bundle)
        let bundleReport = TripArchiveTransfer.importData(
            bundleData,
            fileName: "backup.ndtrips.json",
            into: store,
            allowOverwrite: false,
            bindingState: bindingState,
            outboxStore: outbox
        )
        XCTAssertEqual(bundleReport.importedCount, 0)
        XCTAssertEqual(bundleReport.skippedDeletedCount, 1)

        // GPX
        let (gpxData, gpxId) = makeGPXData()
        try outbox.recordConfirmedDeletion(sessionId: gpxId, scopeId: scopeA)
        let gpxReport = TripArchiveTransfer.importData(
            gpxData,
            fileName: "ride.gpx",
            into: store,
            allowOverwrite: false,
            bindingState: bindingState,
            outboxStore: outbox
        )
        XCTAssertEqual(gpxReport.importedCount, 0)
        XCTAssertEqual(gpxReport.skippedDeletedCount, 1)
    }

    /// 2. Active bound directory pending deletion (`.preparing` or `.committed`) blocks normal AND `allowOverwrite: true` import.
    func testR3_03_ActiveScopePendingDeletionBlocksEvenWithAllowOverwrite() throws {
        let localDir = try makeTempDir("R3_03_ActivePending")
        let folderA = try makeTempDir("R3_03_FolderA_2")
        defer {
            try? FileManager.default.removeItem(at: localDir)
            try? FileManager.default.removeItem(at: folderA)
        }

        let scopeA = TripSyncOutboxStore.scopeId(for: folderA)
        let store = TripRecorderStore(storageDirectory: localDir)
        let outbox = TripSyncOutboxStore(storageDirectory: localDir)
        let bindingState = TripCloudBindingState(initialScopeId: scopeA)

        let sidPreparing = "trip-r3-03-pending-prep"
        let sidCommitted = "trip-r3-03-pending-comm"
        try outbox.preparePendingDeletion(sessionId: sidPreparing, scopeId: scopeA, transactionId: "tx-p1")
        try outbox.recordPendingDeletion(sessionId: sidCommitted, scopeId: scopeA)

        let bundle = TripBackupBundle(trips: [makeTrip(id: sidPreparing), makeTrip(id: sidCommitted)])
        let data = try JSONEncoder().encode(bundle)

        let normalReport = TripArchiveTransfer.importData(
            data,
            fileName: "b.ndtrips.json",
            into: store,
            allowOverwrite: false,
            bindingState: bindingState,
            outboxStore: outbox
        )
        XCTAssertEqual(normalReport.importedCount, 0)
        XCTAssertEqual(normalReport.skippedDeletedCount, 2)

        let overwriteReport = TripArchiveTransfer.importData(
            data,
            fileName: "b.ndtrips.json",
            into: store,
            allowOverwrite: true,
            bindingState: bindingState,
            outboxStore: outbox
        )
        XCTAssertEqual(overwriteReport.importedCount, 0, "Active unpushed pending deletion must stay blocked even with allowOverwrite=true")
        XCTAssertEqual(overwriteReport.skippedDeletedCount, 2)
    }

    /// 3. Other directory's same-ID confirmed & pending deletions MUST NOT block active directory's import.
    func testR3_03_OtherScopeDeletionsDoNotBlockActiveScopeImport() throws {
        let localDir = try makeTempDir("R3_03_OtherScope")
        let folderA = try makeTempDir("R3_03_FolderA_3")
        let folderB = try makeTempDir("R3_03_FolderB_3")
        defer {
            try? FileManager.default.removeItem(at: localDir)
            try? FileManager.default.removeItem(at: folderA)
            try? FileManager.default.removeItem(at: folderB)
        }

        let scopeA = TripSyncOutboxStore.scopeId(for: folderA)
        let scopeB = TripSyncOutboxStore.scopeId(for: folderB)
        let store = TripRecorderStore(storageDirectory: localDir)
        let outbox = TripSyncOutboxStore(storageDirectory: localDir)
        let bindingState = TripCloudBindingState(initialScopeId: scopeB)

        let sid = "trip-r3-03-other-scope"
        try outbox.recordConfirmedDeletion(sessionId: sid, scopeId: scopeA)
        try outbox.recordPendingDeletion(sessionId: sid, scopeId: scopeA)

        let data = try TripArchiveTransfer.exportSingleTripJSON(makeTrip(id: sid))
        let report = TripArchiveTransfer.importData(
            data,
            fileName: "single.json",
            into: store,
            allowOverwrite: false,
            bindingState: bindingState,
            outboxStore: outbox
        )
        XCTAssertEqual(report.importedCount, 1)
        XCTAssertEqual(report.skippedDeletedCount, 0)
    }

    /// 4. Unbound state normal import succeeds even if an unbound historical scope has deletions.
    func testR3_03_UnboundNormalImportSucceeds() throws {
        let localDir = try makeTempDir("R3_03_Unbound")
        let folderA = try makeTempDir("R3_03_FolderA_4")
        defer {
            try? FileManager.default.removeItem(at: localDir)
            try? FileManager.default.removeItem(at: folderA)
        }

        let scopeA = TripSyncOutboxStore.scopeId(for: folderA)
        let store = TripRecorderStore(storageDirectory: localDir)
        let outbox = TripSyncOutboxStore(storageDirectory: localDir)
        let bindingState = TripCloudBindingState(initialScopeId: nil)

        let sid = "trip-r3-03-unbound"
        try outbox.recordConfirmedDeletion(sessionId: sid, scopeId: scopeA)

        let data = try TripArchiveTransfer.exportSingleTripJSON(makeTrip(id: sid))
        let report = TripArchiveTransfer.importData(
            data,
            fileName: "single.json",
            into: store,
            allowOverwrite: false,
            bindingState: bindingState,
            outboxStore: outbox
        )
        XCTAssertEqual(report.importedCount, 1)
        XCTAssertEqual(report.skippedDeletedCount, 0)
    }

    /// 5. Switching sync folder mid-import aborts remaining writes immediately via bindingEpoch check.
    func testR3_03_FolderSwitchMidImportAbortsRemainingWrites() throws {
        let localDir = try makeTempDir("R3_03_MidSwitch")
        let folderA = try makeTempDir("R3_03_FolderA_5")
        let folderB = try makeTempDir("R3_03_FolderB_5")
        defer {
            try? FileManager.default.removeItem(at: localDir)
            try? FileManager.default.removeItem(at: folderA)
            try? FileManager.default.removeItem(at: folderB)
        }

        let scopeA = TripSyncOutboxStore.scopeId(for: folderA)
        let scopeB = TripSyncOutboxStore.scopeId(for: folderB)
        let fs = FaultingFileSystem()
        let store = TripRecorderStore(storageDirectory: localDir, fileSystem: fs)
        let outbox = TripSyncOutboxStore(storageDirectory: localDir, fileSystem: fs)
        let bindingState = TripCloudBindingState(initialScopeId: scopeA)

        let t1 = makeTrip(id: "trip-r3-03-batch-1", startedAt: 1_760_000_000)
        let t2 = makeTrip(id: "trip-r3-03-batch-2", startedAt: 1_760_001_000)
        // t2 is confirmed deleted in Folder B; switching A -> B mid-import must abort before writing t2!
        try outbox.recordConfirmedDeletion(sessionId: t2.id, scopeId: scopeB)

        fs.onAfterWriteAtomic = { url in
            if url.lastPathComponent.hasPrefix("trip_") {
                bindingState.update(scopeId: scopeB)
            }
        }

        let bundleData = try JSONEncoder().encode(TripBackupBundle(trips: [t1, t2]))
        let report = TripArchiveTransfer.importData(
            bundleData,
            fileName: "batch.ndtrips.json",
            into: store,
            allowOverwrite: false,
            bindingState: bindingState,
            outboxStore: outbox
        )

        XCTAssertEqual(report.importedCount, 1, "Only t1 before folder switch may be imported")
        XCTAssertEqual(report.failedCount, 1, "t2 must be aborted when bindingEpoch changes mid-import")
        XCTAssertFalse(report.errors.isEmpty)
        guard case .notFound = store.findValidFormalTrip(sessionId: t2.id) else {
            XCTFail("t2 must NOT be written after folder switch")
            return
        }
    }

    /// 6. Explicit `allowOverwrite: true` restores settled `Deleted/` or `SyncConfirmedDeletions` trips.
    func testR3_03_AllowOverwriteRestoresSettledDeletions() throws {
        let localDir = try makeTempDir("R3_03_AllowOverwrite")
        let folderA = try makeTempDir("R3_03_FolderA_6")
        defer {
            try? FileManager.default.removeItem(at: localDir)
            try? FileManager.default.removeItem(at: folderA)
        }

        let scopeA = TripSyncOutboxStore.scopeId(for: folderA)
        let store = TripRecorderStore(storageDirectory: localDir)
        let outbox = TripSyncOutboxStore(storageDirectory: localDir)
        let bindingState = TripCloudBindingState(initialScopeId: scopeA)

        let sid = "trip-r3-03-explicit-restore"
        try outbox.recordConfirmedDeletion(sessionId: sid, scopeId: scopeA)

        let data = try TripArchiveTransfer.exportSingleTripJSON(makeTrip(id: sid))
        let report = TripArchiveTransfer.importData(
            data,
            fileName: "restore.json",
            into: store,
            allowOverwrite: true,
            bindingState: bindingState,
            outboxStore: outbox
        )
        XCTAssertEqual(report.importedCount, 1)
        XCTAssertEqual(report.skippedDeletedCount, 0)
    }

    // =========================================================================
    // MARK: - R3-04 (P1): Fail-Closed Deletion-State Reads
    // =========================================================================

    /// 1. `Deleted/` does not exist (`ENOENT`) -> normal import succeeds.
    func testR3_04_MissingDeletedDirENOENT_AllowsImport() throws {
        let localDir = try makeTempDir("R3_04_ENOENT")
        defer { try? FileManager.default.removeItem(at: localDir) }

        let store = TripRecorderStore(storageDirectory: localDir)
        let bindingState = TripCloudBindingState(initialScopeId: nil)
        let data = try TripArchiveTransfer.exportSingleTripJSON(makeTrip(id: "trip-r3-04-enoent"))

        let report = TripArchiveTransfer.importData(
            data,
            fileName: "ok.json",
            into: store,
            allowOverwrite: false,
            bindingState: bindingState
        )
        XCTAssertEqual(report.importedCount, 1)
        XCTAssertEqual(report.failedCount, 0)
    }

    /// 2. `Deleted/` directory `EIO` -> fail-closed: 0 imports, existing files untouched, 0 new pending saves.
    func testR3_04_DeletedDirEIO_AbortsImportFailClosed() throws {
        let localDir = try makeTempDir("R3_04_EIO")
        let folderA = try makeTempDir("R3_04_FolderA_2")
        defer {
            try? FileManager.default.removeItem(at: localDir)
            try? FileManager.default.removeItem(at: folderA)
        }

        let scopeA = TripSyncOutboxStore.scopeId(for: folderA)
        let fs = FaultingFileSystem()
        let store = TripRecorderStore(storageDirectory: localDir, fileSystem: fs)
        let outbox = TripSyncOutboxStore(storageDirectory: localDir, fileSystem: fs)
        let bindingState = TripCloudBindingState(initialScopeId: scopeA)

        // Pre-existing trip + hook that would record pending saves if any save occurred
        let existingTrip = makeTrip(id: "trip-r3-04-existing", note: "Untouched")
        _ = try store.save(existingTrip, bypassMinimumDistance: true)
        store.onTripSaved = { trip in
            try? _ = outbox.recordPendingSave(sessionId: trip.id, scopeId: scopeA)
        }

        let deletedDir = localDir.appendingPathComponent("Deleted", isDirectory: true)
        try FileManager.default.createDirectory(at: deletedDir, withIntermediateDirectories: true)

        fs.failContentsOfDirectory = { url in
            url.lastPathComponent == "Deleted" ? NSError(domain: NSPOSIXErrorDomain, code: Int(EIO)) : nil
        }

        let data = try TripArchiveTransfer.exportSingleTripJSON(makeTrip(id: "trip-r3-04-new"))
        let report = TripArchiveTransfer.importData(
            data,
            fileName: "new.json",
            into: store,
            allowOverwrite: false,
            bindingState: bindingState,
            outboxStore: outbox
        )

        XCTAssertEqual(report.importedCount, 0)
        XCTAssertGreaterThan(report.failedCount, 0)
        XCTAssertFalse(report.errors.isEmpty)
        XCTAssertEqual(store.loadAll().map(\.id), [existingTrip.id], "Existing files must remain unchanged")
        guard case .loaded(let pendingSaves) = outbox.pendingSavesOutcome(scopeId: scopeA) else {
            XCTFail("Expected readable pending saves")
            return
        }
        XCTAssertTrue(pendingSaves.isEmpty, "Must not enqueue any new pending saves on fail-closed abort")
    }

    /// 3. `Deleted/` directory `EACCES` -> fail-closed.
    func testR3_04_DeletedDirEACCES_AbortsImportFailClosed() throws {
        let localDir = try makeTempDir("R3_04_EACCES")
        defer { try? FileManager.default.removeItem(at: localDir) }

        let fs = FaultingFileSystem()
        let store = TripRecorderStore(storageDirectory: localDir, fileSystem: fs)
        let bindingState = TripCloudBindingState(initialScopeId: nil)

        try FileManager.default.createDirectory(
            at: localDir.appendingPathComponent("Deleted", isDirectory: true),
            withIntermediateDirectories: true
        )
        fs.failContentsOfDirectory = { url in
            url.lastPathComponent == "Deleted" ? NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES)) : nil
        }

        let data = try TripArchiveTransfer.exportSingleTripJSON(makeTrip(id: "trip-r3-04-eacces"))
        let report = TripArchiveTransfer.importData(
            data,
            fileName: "eacces.json",
            into: store,
            allowOverwrite: false,
            bindingState: bindingState
        )
        XCTAssertEqual(report.importedCount, 0)
        XCTAssertGreaterThan(report.failedCount, 0)
        XCTAssertTrue(store.loadAll().isEmpty)
    }

    /// 4. Corrupted deletion marker file inside `Deleted/` -> fail-closed.
    func testR3_04_CorruptedDeletedMarker_AbortsImportFailClosed() throws {
        let localDir = try makeTempDir("R3_04_CorruptedMarker")
        defer { try? FileManager.default.removeItem(at: localDir) }

        let store = TripRecorderStore(storageDirectory: localDir)
        let bindingState = TripCloudBindingState(initialScopeId: nil)

        let deletedDir = localDir.appendingPathComponent("Deleted", isDirectory: true)
        try FileManager.default.createDirectory(at: deletedDir, withIntermediateDirectories: true)
        try Data("{not-valid-json".utf8).write(to: deletedDir.appendingPathComponent("trip-corrupt.deleted"))

        let data = try TripArchiveTransfer.exportSingleTripJSON(makeTrip(id: "trip-r3-04-any"))
        let report = TripArchiveTransfer.importData(
            data,
            fileName: "any.json",
            into: store,
            allowOverwrite: false,
            bindingState: bindingState
        )
        XCTAssertEqual(report.importedCount, 0)
        XCTAssertGreaterThan(report.failedCount, 0)
        XCTAssertTrue(store.loadAll().isEmpty)
    }

    /// 5. Outbox `SyncPendingDeletions/<scopeId>/` read failure (EIO & corrupted marker) -> fail-closed.
    func testR3_04_OutboxPendingDeletionsReadFail_AbortsImportFailClosed() throws {
        let localDir = try makeTempDir("R3_04_OutboxReadFail")
        let folderA = try makeTempDir("R3_04_FolderA_5")
        defer {
            try? FileManager.default.removeItem(at: localDir)
            try? FileManager.default.removeItem(at: folderA)
        }

        let scopeA = TripSyncOutboxStore.scopeId(for: folderA)
        let fs = FaultingFileSystem()
        let store = TripRecorderStore(storageDirectory: localDir, fileSystem: fs)
        let outbox = TripSyncOutboxStore(storageDirectory: localDir, fileSystem: fs)
        let bindingState = TripCloudBindingState(initialScopeId: scopeA)

        // Create scope dir so contentsOfDirectory is invoked
        try outbox.recordPendingDeletion(sessionId: "trip-placeholder", scopeId: scopeA)

        // (a) EIO reading SyncPendingDeletions/<scopeA>
        fs.failContentsOfDirectory = { url in
            url.path.contains("SyncPendingDeletions") ? NSError(domain: NSPOSIXErrorDomain, code: Int(EIO)) : nil
        }
        let data = try TripArchiveTransfer.exportSingleTripJSON(makeTrip(id: "trip-r3-04-outbox-eio"))
        let reportEIO = TripArchiveTransfer.importData(
            data,
            fileName: "eio.json",
            into: store,
            allowOverwrite: false,
            bindingState: bindingState,
            outboxStore: outbox
        )
        XCTAssertEqual(reportEIO.importedCount, 0)
        XCTAssertGreaterThan(reportEIO.failedCount, 0)
        XCTAssertTrue(store.loadAll().isEmpty)

        // (b) Corrupted .pending file
        fs.failContentsOfDirectory = nil
        let pendingDir = outbox.deletionsDir(scopeId: scopeA)
        try Data("<<<corrupted>>>".utf8).write(to: pendingDir.appendingPathComponent("bad.pending"))
        let reportCorrupt = TripArchiveTransfer.importData(
            data,
            fileName: "corrupt.json",
            into: store,
            allowOverwrite: false,
            bindingState: bindingState,
            outboxStore: outbox
        )
        XCTAssertEqual(reportCorrupt.importedCount, 0)
        XCTAssertGreaterThan(reportCorrupt.failedCount, 0)
        XCTAssertTrue(store.loadAll().isEmpty)
    }

    /// 6. `SyncConfirmedDeletions/<scopeId>/` read failure (EACCES & corrupted marker) -> fail-closed.
    func testR3_04_ConfirmedDeletionsReadFail_AbortsImportFailClosed() throws {
        let localDir = try makeTempDir("R3_04_ConfirmedReadFail")
        let folderA = try makeTempDir("R3_04_FolderA_6")
        defer {
            try? FileManager.default.removeItem(at: localDir)
            try? FileManager.default.removeItem(at: folderA)
        }

        let scopeA = TripSyncOutboxStore.scopeId(for: folderA)
        let fs = FaultingFileSystem()
        let store = TripRecorderStore(storageDirectory: localDir, fileSystem: fs)
        let outbox = TripSyncOutboxStore(storageDirectory: localDir, fileSystem: fs)
        let bindingState = TripCloudBindingState(initialScopeId: scopeA)

        try outbox.recordConfirmedDeletion(sessionId: "trip-placeholder", scopeId: scopeA)

        // (a) EACCES reading SyncConfirmedDeletions/<scopeA>
        fs.failContentsOfDirectory = { url in
            url.path.contains("SyncConfirmedDeletions") ? NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES)) : nil
        }
        let data = try TripArchiveTransfer.exportSingleTripJSON(makeTrip(id: "trip-r3-04-conf-eacces"))
        let reportEACCES = TripArchiveTransfer.importData(
            data,
            fileName: "eacces.json",
            into: store,
            allowOverwrite: false,
            bindingState: bindingState,
            outboxStore: outbox
        )
        XCTAssertEqual(reportEACCES.importedCount, 0)
        XCTAssertGreaterThan(reportEACCES.failedCount, 0)
        XCTAssertTrue(store.loadAll().isEmpty)

        // (b) Corrupted .deleted file
        fs.failContentsOfDirectory = nil
        let confirmedDir = outbox.confirmedDeletionsDir(scopeId: scopeA)
        try Data("not-json".utf8).write(to: confirmedDir.appendingPathComponent("bad.deleted"))
        let reportCorrupt = TripArchiveTransfer.importData(
            data,
            fileName: "corrupt.json",
            into: store,
            allowOverwrite: false,
            bindingState: bindingState,
            outboxStore: outbox
        )
        XCTAssertEqual(reportCorrupt.importedCount, 0)
        XCTAssertGreaterThan(reportCorrupt.failedCount, 0)
        XCTAssertTrue(store.loadAll().isEmpty)
    }

    /// 7. `exportBackupBundleJSON(includeTombstones: true)` throws on `Deleted/` `EIO` instead of exporting empty tombstones.
    func testR3_04_ExportBackupBundleWithTombstoneEIO_ThrowsFailClosed() throws {
        let localDir = try makeTempDir("R3_04_ExportEIO")
        defer { try? FileManager.default.removeItem(at: localDir) }

        let fs = FaultingFileSystem()
        let store = TripRecorderStore(storageDirectory: localDir, fileSystem: fs)
        _ = try store.save(makeTrip(id: "trip-r3-04-exp"), bypassMinimumDistance: true)
        try FileManager.default.createDirectory(
            at: localDir.appendingPathComponent("Deleted", isDirectory: true),
            withIntermediateDirectories: true
        )

        fs.failContentsOfDirectory = { url in
            url.lastPathComponent == "Deleted" ? NSError(domain: NSPOSIXErrorDomain, code: Int(EIO)) : nil
        }

        XCTAssertThrowsError(
            try TripArchiveTransfer.exportBackupBundleJSON(from: store, includeTombstones: true),
            "exportBackupBundleJSON(includeTombstones: true) must throw on Deleted/ EIO"
        )
    }
}
