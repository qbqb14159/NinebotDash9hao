// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

import Foundation
import XCTest
@testable import NinebotDashCore

/// Codex Rev 8 Phase 1 Regression Tests (Swift + Core)
/// Covers atomic CAS in `commitPendingDeletion`, reference-counted active leases,
/// `nil transactionId` conflict protection, `reconcilePreparedDeletions` TOCTOU protection,
/// fail-closed disk read/decode handling, CAS rejection propagation to `TripDraftCoordinator`,
/// stale rollback safety, and cross-scope/cross-session isolation.
///
/// All concurrency/TOCTOU tests use deterministic `TripFileSystem` hooks — ZERO `sleep` calls.
final class CodexRev8RegressionTests: XCTestCase {

    // MARK: - Deterministic Faulting & Hooked FileSystem

    private final class HookedFileSystem: TripFileSystem, @unchecked Sendable {
        private let base = DefaultTripFileSystem()
        private let lock = NSLock()
        var failReadData: ((URL) -> Error?)?
        var failWriteAtomic: ((URL) -> Error?)?
        var failRemoveItem: ((URL) -> Error?)?
        var onAfterReadData: ((URL) -> Void)?

        func fileExists(at url: URL) -> Bool {
            base.fileExists(at: url)
        }

        func createDirectory(at url: URL, fileProtection: Bool) throws {
            try base.createDirectory(at: url, fileProtection: fileProtection)
        }

        func contentsOfDirectory(at url: URL) throws -> [URL] {
            try base.contentsOfDirectory(at: url)
        }

        func readData(from url: URL) throws -> Data {
            if let fn = lock.withLock({ failReadData }), let err = fn(url) {
                throw err
            }
            let data = try base.readData(from: url)
            if let hook = lock.withLock({ onAfterReadData }) {
                hook(url)
            }
            return data
        }

        func writeAtomic(_ data: Data, to url: URL, fileProtection: Bool) throws {
            if let fn = lock.withLock({ failWriteAtomic }), let err = fn(url) {
                throw err
            }
            try base.writeAtomic(data, to: url, fileProtection: fileProtection)
        }

        func appendAndSync(_ data: Data, to url: URL, fileProtection: Bool) throws {
            try base.appendAndSync(data, to: url, fileProtection: fileProtection)
        }

        func truncateFile(at url: URL, toLength: UInt64) throws {
            try base.truncateFile(at: url, toLength: toLength)
        }

        func removeItem(at url: URL) throws {
            if let fn = lock.withLock({ failRemoveItem }), let err = fn(url) {
                throw err
            }
            try base.removeItem(at: url)
        }

        func moveItem(from src: URL, to dst: URL) throws {
            try base.moveItem(from: src, to: dst)
        }
    }

    // MARK: - Helpers

    private func makeTempDir(_ label: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("NinebotDashRev8_\(label)_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeTrip(id: String, note: String = "rev8-trip", startedAt: TimeInterval = 1_768_000_000) -> RecordedTrip {
        let summary = CustomTripArchiveSummary(
            id: id,
            startedAt: startedAt,
            endedAt: startedAt + 600,
            distanceKm: 6.5,
            durationSec: 600,
            maxSpeedKmh: 42.0,
            avgSpeedKmh: 35.0,
            peakPowerWatts: 2400,
            peakRegenWatts: 400,
            consumedWh: 190,
            regenWh: 22,
            avgWhPerKm: 25.8,
            maxCellDeltaMv: 10,
            maxCellTempC: 30.0,
            maxMosTempC: 40.0,
            archiveReason: "manual",
            note: note,
            updatedAt: startedAt + 600
        )
        let points = [
            TripTrackPoint(timestamp: startedAt, latitude: 31.2304, longitude: 121.4737, altitudeMeters: 10, speedKmh: 20),
            TripTrackPoint(timestamp: startedAt + 600, latitude: 31.2404, longitude: 121.4837, altitudeMeters: 12, speedKmh: 25)
        ]
        return RecordedTrip(summary: summary, trackPoints: points)
    }

    private func pendingDeletionURL(outbox: TripSyncOutboxStore, sessionId: String, scopeId: String) -> URL {
        outbox.deletionsDir(scopeId: scopeId)
            .appendingPathComponent("\(TripFolderSyncEngine.sanitizeSessionId(sessionId)).\(TripSyncOutboxStore.pendingDeletionExtension)")
    }

    private func pendingSaveURL(outbox: TripSyncOutboxStore, sessionId: String, scopeId: String) -> URL {
        outbox.savesDir(scopeId: scopeId)
            .appendingPathComponent("\(TripFolderSyncEngine.sanitizeSessionId(sessionId)).\(TripSyncOutboxStore.pendingSaveExtension)")
    }

    private func markerURL(localDir: URL, sessionId: String) -> URL {
        localDir.appendingPathComponent("Deleted", isDirectory: true)
            .appendingPathComponent("\(sessionId).deleted")
    }

    private func writeAttributedMarker(
        localDir: URL,
        sessionId: String,
        scopeId: String,
        transactionId: String
    ) throws {
        let dir = localDir.appendingPathComponent("Deleted", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let record = LocalDeletionMarkerRecord(
            sessionId: sessionId,
            deletedAt: 1_768_000_100,
            scopeId: scopeId,
            transactionId: transactionId,
            stage: LocalDeletionMarkerRecord.validLocalDeleteIntentStage
        )
        let data = try JSONEncoder().encode(record)
        try data.write(to: markerURL(localDir: localDir, sessionId: sessionId), options: .atomic)
    }

    private func readPendingDeletionJSON(outbox: TripSyncOutboxStore, sessionId: String, scopeId: String) throws -> [String: Any] {
        let data = try Data(contentsOf: pendingDeletionURL(outbox: outbox, sessionId: sessionId, scopeId: scopeId))
        return try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    // =========================================================================
    // MARK: - 1. Stale commit after tx1 is superseded by tx2
    // =========================================================================

    func testR8_01_StaleCommitAfterSupersededByTx2_DoesNotOverwriteTx2() throws {
        let localDir = try makeTempDir("R8_01")
        defer { try? FileManager.default.removeItem(at: localDir) }

        let outbox = TripSyncOutboxStore(storageDirectory: localDir)
        let scopeA = "scope-a-r8-01"
        let sid = "trip-r8-01"

        try outbox.preparePendingDeletion(sessionId: sid, scopeId: scopeA, transactionId: "tx1")
        // No Deleted/<sid>.deleted marker -> tx2 legitimately supersedes tx1
        try outbox.preparePendingDeletion(sessionId: sid, scopeId: scopeA, transactionId: "tx2")

        // Stale commit from tx1 MUST NOT overwrite tx2
        _ = try outbox.commitPendingDeletion(sessionId: sid, scopeId: scopeA, transactionId: "tx1")

        let json = try readPendingDeletionJSON(outbox: outbox, sessionId: sid, scopeId: scopeA)
        XCTAssertEqual(json["phase"] as? String, "preparing", "Stale tx1 commit MUST NOT turn tx2 into committed")
        XCTAssertEqual(json["transactionId"] as? String, "tx2", "Stale tx1 commit MUST preserve tx2 on disk")
    }

    // =========================================================================
    // MARK: - 2. Stale commit preserves tx2 active lease
    // =========================================================================

    func testR8_02_StaleCommitPreservesTx2ActiveLease() throws {
        let localDir = try makeTempDir("R8_02")
        defer { try? FileManager.default.removeItem(at: localDir) }

        let store = TripRecorderStore(storageDirectory: localDir)
        let outbox = TripSyncOutboxStore(storageDirectory: localDir)
        let scopeA = "scope-a-r8-02"
        let sid = "trip-r8-02"
        _ = try store.save(makeTrip(id: sid), bypassMinimumDistance: true, notifySyncHooks: false)

        try outbox.preparePendingDeletion(sessionId: sid, scopeId: scopeA, transactionId: "tx1")
        try outbox.preparePendingDeletion(sessionId: sid, scopeId: scopeA, transactionId: "tx2")

        // Stale commit from tx1 MUST NOT clear tx2's active lease
        _ = try outbox.commitPendingDeletion(sessionId: sid, scopeId: scopeA, transactionId: "tx1")

        // If tx2's lease is still active, reconcilePreparedDeletions MUST skip tx2 (neither roll back nor upgrade)
        let rec = try outbox.reconcilePreparedDeletions(scopeId: scopeA, localStore: store)
        XCTAssertTrue(rec.rolledBack.isEmpty, "tx2 active lease must survive stale tx1 commit so reconcile skips tx2")
        XCTAssertTrue(rec.upgradedToCommitted.isEmpty)

        let json = try readPendingDeletionJSON(outbox: outbox, sessionId: sid, scopeId: scopeA)
        XCTAssertEqual(json["phase"] as? String, "preparing")
        XCTAssertEqual(json["transactionId"] as? String, "tx2")
    }

    // =========================================================================
    // MARK: - 3. Stale commit preserves SyncPendingSaves
    // =========================================================================

    func testR8_03_StaleCommitPreservesSyncPendingSaves() throws {
        let localDir = try makeTempDir("R8_03")
        defer { try? FileManager.default.removeItem(at: localDir) }

        let outbox = TripSyncOutboxStore(storageDirectory: localDir)
        let scopeA = "scope-a-r8-03"
        let sid = "trip-r8-03"

        try outbox.preparePendingDeletion(sessionId: sid, scopeId: scopeA, transactionId: "tx1")
        try outbox.preparePendingDeletion(sessionId: sid, scopeId: scopeA, transactionId: "tx2")
        try outbox.recordPendingSave(sessionId: sid, scopeId: scopeA)

        let saveURL = pendingSaveURL(outbox: outbox, sessionId: sid, scopeId: scopeA)
        let originalSaveBytes = try Data(contentsOf: saveURL)

        _ = try outbox.commitPendingDeletion(sessionId: sid, scopeId: scopeA, transactionId: "tx1")

        XCTAssertTrue(FileManager.default.fileExists(atPath: saveURL.path), "Stale tx1 commit MUST NOT delete SyncPendingSaves")
        XCTAssertEqual(try Data(contentsOf: saveURL), originalSaveBytes, "SyncPendingSaves bytes must remain untouched")
    }

    // =========================================================================
    // MARK: - 4. reconcilePreparedDeletions TOCTOU: tx replaced after marker read
    // =========================================================================

    func testR8_04_ReconcileTOCTOU_TransactionReplacedAfterMarkerRead_PreservesTx2AndSaves() throws {
        let localDir = try makeTempDir("R8_04")
        defer { try? FileManager.default.removeItem(at: localDir) }

        let fs = HookedFileSystem()
        let store = TripRecorderStore(storageDirectory: localDir, fileSystem: fs)
        let outbox = TripSyncOutboxStore(storageDirectory: localDir, fileSystem: fs)
        let scopeA = "scope-a-r8-04"
        let sid = "trip-r8-04"
        _ = try store.save(makeTrip(id: sid), bypassMinimumDistance: true, notifySyncHooks: false)

        // tx1 prepared + wrote matching marker, then released active lease (simulating prior crash/interruption)
        try outbox.preparePendingDeletion(sessionId: sid, scopeId: scopeA, transactionId: "tx1")
        try writeAttributedMarker(localDir: localDir, sessionId: sid, scopeId: scopeA, transactionId: "tx1")
        outbox.releaseActivePreparedTransaction(sessionId: sid, scopeId: scopeA, transactionId: "tx1")

        var injected = false
        let targetMarker = markerURL(localDir: localDir, sessionId: sid)
        fs.onAfterReadData = { url in
            guard !injected, url.standardizedFileURL == targetMarker.standardizedFileURL else { return }
            injected = true
            // Deterministic TOCTOU injection right after reconcile reads Deleted/<sid>.deleted:
            // marker is cleared, tx2 supersedes tx1, and a pending save is queued.
            try? FileManager.default.removeItem(at: targetMarker)
            try? outbox.preparePendingDeletion(sessionId: sid, scopeId: scopeA, transactionId: "tx2")
            _ = try? outbox.recordPendingSave(sessionId: sid, scopeId: scopeA)
        }

        let rec = try outbox.reconcilePreparedDeletions(scopeId: scopeA, localStore: store)
        XCTAssertTrue(injected, "Deterministic TOCTOU hook must have fired")
        XCTAssertTrue(rec.upgradedToCommitted.isEmpty, "Reconcile MUST NOT upgrade stale tx1 after tx2 superseded it")
        XCTAssertTrue(rec.rolledBack.isEmpty)

        let json = try readPendingDeletionJSON(outbox: outbox, sessionId: sid, scopeId: scopeA)
        XCTAssertEqual(json["phase"] as? String, "preparing", "tx2 preparing record must remain intact")
        XCTAssertEqual(json["transactionId"] as? String, "tx2")

        let saveURL = pendingSaveURL(outbox: outbox, sessionId: sid, scopeId: scopeA)
        XCTAssertTrue(FileManager.default.fileExists(atPath: saveURL.path), "Pending save queued during TOCTOU window must remain intact")

        // Verify tx2's active lease is STILL alive (subsequent reconcile skips tx2)
        fs.onAfterReadData = nil
        let rec2 = try outbox.reconcilePreparedDeletions(scopeId: scopeA, localStore: store)
        XCTAssertTrue(rec2.rolledBack.isEmpty, "tx2 active lease must still be alive after rejected stale reconcile")
    }

    // =========================================================================
    // MARK: - 5. reconcilePreparedDeletions TOCTOU: same tx re-acquires active lease
    // =========================================================================

    func testR8_05_ReconcileTOCTOU_SameTransactionReacquiresActiveLeaseAfterMarkerRead_SkipsPromotion() throws {
        let localDir = try makeTempDir("R8_05")
        defer { try? FileManager.default.removeItem(at: localDir) }

        let fs = HookedFileSystem()
        let store = TripRecorderStore(storageDirectory: localDir, fileSystem: fs)
        let outbox = TripSyncOutboxStore(storageDirectory: localDir, fileSystem: fs)
        let scopeA = "scope-a-r8-05"
        let sid = "trip-r8-05"
        _ = try store.save(makeTrip(id: sid), bypassMinimumDistance: true, notifySyncHooks: false)

        try outbox.preparePendingDeletion(sessionId: sid, scopeId: scopeA, transactionId: "tx1")
        try writeAttributedMarker(localDir: localDir, sessionId: sid, scopeId: scopeA, transactionId: "tx1")
        outbox.releaseActivePreparedTransaction(sessionId: sid, scopeId: scopeA, transactionId: "tx1")

        var injected = false
        let targetMarker = markerURL(localDir: localDir, sessionId: sid)
        fs.onAfterReadData = { url in
            guard !injected, url.standardizedFileURL == targetMarker.standardizedFileURL else { return }
            injected = true
            // Deterministic injection: same tx1 re-enters preparePendingDeletion and re-acquires active lease
            try? outbox.preparePendingDeletion(sessionId: sid, scopeId: scopeA, transactionId: "tx1")
        }

        let rec = try outbox.reconcilePreparedDeletions(scopeId: scopeA, localStore: store)
        XCTAssertTrue(injected)
        XCTAssertTrue(rec.upgradedToCommitted.isEmpty, "Reconcile MUST NOT promote tx1 after tx1 re-acquired an active lease")

        let json = try readPendingDeletionJSON(outbox: outbox, sessionId: sid, scopeId: scopeA)
        XCTAssertEqual(json["phase"] as? String, "preparing", "Live tx1 must remain in preparing state")
        XCTAssertEqual(json["transactionId"] as? String, "tx1")

        // Confirm tx1's active lease was NOT cleared by reconcile
        fs.onAfterReadData = nil
        try FileManager.default.removeItem(at: targetMarker)
        let rec2 = try outbox.reconcilePreparedDeletions(scopeId: scopeA, localStore: store)
        XCTAssertTrue(rec2.rolledBack.isEmpty, "tx1 active lease must remain intact after skipped reconcile")
    }

    // =========================================================================
    // MARK: - 6. nil transactionId conflicts with active prepared transaction
    // =========================================================================

    func testR8_06_NilTransactionId_ConflictsWithActivePreparedTransaction() throws {
        let localDir = try makeTempDir("R8_06")
        defer { try? FileManager.default.removeItem(at: localDir) }

        let store = TripRecorderStore(storageDirectory: localDir)
        let outbox = TripSyncOutboxStore(storageDirectory: localDir)
        let scopeA = "scope-a-r8-06"
        let sid = "trip-r8-06"
        _ = try store.save(makeTrip(id: sid), bypassMinimumDistance: true, notifySyncHooks: false)

        try outbox.preparePendingDeletion(sessionId: sid, scopeId: scopeA, transactionId: "tx-live")
        try outbox.recordPendingSave(sessionId: sid, scopeId: scopeA)
        let saveURL = pendingSaveURL(outbox: outbox, sessionId: sid, scopeId: scopeA)

        // Both recordPendingDeletion and commitPendingDeletion(transactionId: nil) MUST NOT override active tx-live
        _ = try outbox.recordPendingDeletion(sessionId: sid, scopeId: scopeA)
        _ = try outbox.commitPendingDeletion(sessionId: sid, scopeId: scopeA, transactionId: nil)

        let json = try readPendingDeletionJSON(outbox: outbox, sessionId: sid, scopeId: scopeA)
        XCTAssertEqual(json["phase"] as? String, "preparing", "nil transactionId MUST NOT overwrite active preparing transaction")
        XCTAssertEqual(json["transactionId"] as? String, "tx-live")
        XCTAssertTrue(FileManager.default.fileExists(atPath: saveURL.path), "nil transactionId conflict MUST preserve SyncPendingSaves")

        // Verify tx-live lease is STILL active
        let rec = try outbox.reconcilePreparedDeletions(scopeId: scopeA, localStore: store)
        XCTAssertTrue(rec.rolledBack.isEmpty, "nil transactionId conflict MUST NOT clear tx-live active lease")

        // After tx-live is rolled back and inactive, recordPendingDeletion succeeds normally
        try outbox.rollbackPreparedDeletion(sessionId: sid, scopeId: scopeA, transactionId: "tx-live")
        _ = try outbox.recordPendingDeletion(sessionId: sid, scopeId: scopeA)
        let jsonAfter = try readPendingDeletionJSON(outbox: outbox, sessionId: sid, scopeId: scopeA)
        XCTAssertEqual(jsonAfter["phase"] as? String, "committed")
    }

    // =========================================================================
    // MARK: - 7. Same transactionId duplicate register and release (ref-counted)
    // =========================================================================

    func testR8_07_SameTransactionId_DuplicateRegisterAndRelease_RefCounted() throws {
        let localDir = try makeTempDir("R8_07")
        defer { try? FileManager.default.removeItem(at: localDir) }

        let store = TripRecorderStore(storageDirectory: localDir)
        let outbox = TripSyncOutboxStore(storageDirectory: localDir)
        let scopeA = "scope-a-r8-07"
        let sid = "trip-r8-07"
        _ = try store.save(makeTrip(id: sid), bypassMinimumDistance: true, notifySyncHooks: false)

        // Register tx1 twice (refCount = 2)
        try outbox.preparePendingDeletion(sessionId: sid, scopeId: scopeA, transactionId: "tx1")
        try outbox.preparePendingDeletion(sessionId: sid, scopeId: scopeA, transactionId: "tx1")

        // First release -> refCount = 1 -> STILL active, reconcile MUST skip!
        outbox.releaseActivePreparedTransaction(sessionId: sid, scopeId: scopeA, transactionId: "tx1")
        let rec1 = try outbox.reconcilePreparedDeletions(scopeId: scopeA, localStore: store)
        XCTAssertTrue(rec1.rolledBack.isEmpty, "Single release after duplicate registration MUST NOT prematurely clear active lease")
        XCTAssertTrue(FileManager.default.fileExists(atPath: pendingDeletionURL(outbox: outbox, sessionId: sid, scopeId: scopeA).path))

        // Second release -> refCount = 0 -> inactive, reconcile rolls back cleanly
        outbox.releaseActivePreparedTransaction(sessionId: sid, scopeId: scopeA, transactionId: "tx1")
        let rec2 = try outbox.reconcilePreparedDeletions(scopeId: scopeA, localStore: store)
        XCTAssertEqual(rec2.rolledBack, [sid], "Second release must bring refCount to 0 so reconcile can proceed")
    }

    // =========================================================================
    // MARK: - 8. Disk read failure & corrupted data fail-closed + CAS error propagation
    // =========================================================================

    func testR8_08_DiskReadFailureAndCorruptedData_FailClosed_AndCoordinatorCASPropagation() throws {
        let localDir = try makeTempDir("R8_08")
        defer { try? FileManager.default.removeItem(at: localDir) }

        let fs = HookedFileSystem()
        let outbox = TripSyncOutboxStore(storageDirectory: localDir, fileSystem: fs)
        let scopeA = "scope-a-r8-08"

        // Subcase A: EIO reading existing .pending_delete during commit -> fail-closed
        let sidIO = "trip-r8-08-eio"
        try outbox.preparePendingDeletion(sessionId: sidIO, scopeId: scopeA, transactionId: "tx-io")
        try outbox.recordPendingSave(sessionId: sidIO, scopeId: scopeA)
        let ioPendingURL = pendingDeletionURL(outbox: outbox, sessionId: sidIO, scopeId: scopeA)
        let ioSaveURL = pendingSaveURL(outbox: outbox, sessionId: sidIO, scopeId: scopeA)
        let origIOBytes = try Data(contentsOf: ioPendingURL)

        fs.failReadData = { url in
            url.standardizedFileURL == ioPendingURL.standardizedFileURL
                ? NSError(domain: NSPOSIXErrorDomain, code: Int(EIO))
                : nil
        }
        XCTAssertThrowsError(try outbox.commitPendingDeletion(sessionId: sidIO, scopeId: scopeA, transactionId: "tx-io"))
        fs.failReadData = nil
        XCTAssertEqual(try Data(contentsOf: ioPendingURL), origIOBytes, "EIO during commit MUST preserve on-disk record")
        XCTAssertTrue(FileManager.default.fileExists(atPath: ioSaveURL.path), "EIO during commit MUST preserve SyncPendingSaves")

        // Subcase B: Corrupted JSON in .pending_delete during commit -> fail-closed
        let sidCorrupt = "trip-r8-08-corrupt"
        try outbox.preparePendingDeletion(sessionId: sidCorrupt, scopeId: scopeA, transactionId: "tx-corrupt")
        try outbox.recordPendingSave(sessionId: sidCorrupt, scopeId: scopeA)
        let corruptURL = pendingDeletionURL(outbox: outbox, sessionId: sidCorrupt, scopeId: scopeA)
        let corruptSaveURL = pendingSaveURL(outbox: outbox, sessionId: sidCorrupt, scopeId: scopeA)
        let garbage = Data("{not-valid-json".utf8)
        try garbage.write(to: corruptURL, options: .atomic)

        XCTAssertThrowsError(try outbox.commitPendingDeletion(sessionId: sidCorrupt, scopeId: scopeA, transactionId: "tx-corrupt")) { err in
            guard case TripPersistenceError.corruptedFile = err else {
                XCTFail("Expected corruptedFile error, got \(err)")
                return
            }
        }
        XCTAssertEqual(try Data(contentsOf: corruptURL), garbage, "Corrupted file must be preserved for diagnosis")
        XCTAssertTrue(FileManager.default.fileExists(atPath: corruptSaveURL.path), "Corrupted commit must preserve SyncPendingSaves")

        // Subcase C: CAS rejection propagates through makeCloudDeletionTransactionHooks -> TripDraftCoordinator
        // MUST NOT fire onCommitted and MUST preserve Deleted/<sid>.deleted!
        let sidProp = "trip-r8-08-prop"
        let propFS = HookedFileSystem()
        let propStore = TripRecorderStore(storageDirectory: localDir, fileSystem: propFS)
        let propOutbox = TripSyncOutboxStore(storageDirectory: localDir, fileSystem: propFS)
        let binding = TripCloudBindingState(initialScopeId: scopeA)
        final class FlagBox: @unchecked Sendable {
            private let lock = NSLock()
            private var value = false
            func setTrue() { lock.withLock { value = true } }
            func get() -> Bool { lock.withLock { value } }
        }
        let onCommittedBox = FlagBox()
        let hooks = propOutbox.makeCloudDeletionTransactionHooks(bindingState: binding) { _, _ in
            onCommittedBox.setTrue()
        }
        let coordinator = TripDraftCoordinator(sessionHub: CustomRideSessionHub(), recorderStore: propStore)
        coordinator.setCloudDeletionTransactionHooks(hooks)
        _ = try propStore.save(makeTrip(id: sidProp), bypassMinimumDistance: true, notifySyncHooks: false)

        // Right when formal trip is removed in Step 3, simulate tx2 replacing tx1 on disk before Step 3.5 commit
        var superseded = false
        propFS.failRemoveItem = { url in
            if !superseded && url.lastPathComponent.hasPrefix("trip_") {
                superseded = true
                // Overwrite .pending_delete on disk with tx2 (simulating superseded transaction before Step 3.5 commit)
                let pURL = self.pendingDeletionURL(outbox: propOutbox, sessionId: sidProp, scopeId: scopeA)
                let rec2: [String: Any] = [
                    "sessionId": sidProp,
                    "phase": "preparing",
                    "recordedAt": 1_768_000_500.0,
                    "transactionId": "tx2-superseder"
                ]
                if let d = try? JSONSerialization.data(withJSONObject: rec2) {
                    try? d.write(to: pURL, options: .atomic)
                }
            }
            return nil
        }

        let outcome = coordinator.deleteFormalTripSync(sessionId: sidProp)
        switch outcome {
        case .success(let del):
            XCTAssertNotNil(del.auxiliaryCleanupError, "CAS rejection must surface error to coordinator outcome")
            XCTAssertTrue(del.tombstonePersisted, "CAS rejection must keep local Deleted/<sid>.deleted marker")
        case .failure:
            break
        }
        XCTAssertFalse(onCommittedBox.get(), "CAS rejection MUST NOT trigger onCommitted callback")
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: markerURL(localDir: localDir, sessionId: sidProp).path),
            "CAS rejection MUST preserve Deleted/<sid>.deleted for recovery"
        )
    }

    // =========================================================================
    // MARK: - 9. Normal commit & duplicate commit idempotency
    // =========================================================================

    func testR8_09_NormalCommitAndDuplicateCommitIdempotency() throws {
        let localDir = try makeTempDir("R8_09")
        defer { try? FileManager.default.removeItem(at: localDir) }

        let outbox = TripSyncOutboxStore(storageDirectory: localDir)
        let scopeA = "scope-a-r8-09"
        let sid = "trip-r8-09"

        try outbox.preparePendingDeletion(sessionId: sid, scopeId: scopeA, transactionId: "tx1")
        _ = try outbox.commitPendingDeletion(sessionId: sid, scopeId: scopeA, transactionId: "tx1")
        // Duplicate commit of same tx1 -> idempotent success
        _ = try outbox.commitPendingDeletion(sessionId: sid, scopeId: scopeA, transactionId: "tx1")

        let json1 = try readPendingDeletionJSON(outbox: outbox, sessionId: sid, scopeId: scopeA)
        XCTAssertEqual(json1["phase"] as? String, "committed")
        XCTAssertEqual(json1["transactionId"] as? String, "tx1")

        // Stale tx2 committing against already-committed tx1 -> rejected, tx1 preserved
        _ = try outbox.commitPendingDeletion(sessionId: sid, scopeId: scopeA, transactionId: "tx2")
        let json2 = try readPendingDeletionJSON(outbox: outbox, sessionId: sid, scopeId: scopeA)
        XCTAssertEqual(json2["phase"] as? String, "committed")
        XCTAssertEqual(json2["transactionId"] as? String, "tx1")
    }

    // =========================================================================
    // MARK: - 10. Normal crash recovery promotion
    // =========================================================================

    func testR8_10_NormalCrashRecoveryPromotion_UpgradesPreparingToCommitted() throws {
        let localDir = try makeTempDir("R8_10")
        defer { try? FileManager.default.removeItem(at: localDir) }

        let store = TripRecorderStore(storageDirectory: localDir)
        let outbox = TripSyncOutboxStore(storageDirectory: localDir)
        let scopeA = "scope-a-r8-10"
        let sid = "trip-r8-10"

        try outbox.preparePendingDeletion(sessionId: sid, scopeId: scopeA, transactionId: "tx-crash")
        try writeAttributedMarker(localDir: localDir, sessionId: sid, scopeId: scopeA, transactionId: "tx-crash")
        outbox.releaseActivePreparedTransaction(sessionId: sid, scopeId: scopeA, transactionId: "tx-crash")

        let rec = try outbox.reconcilePreparedDeletions(scopeId: scopeA, localStore: store)
        XCTAssertEqual(rec.upgradedToCommitted, [sid])
        XCTAssertTrue(rec.rolledBack.isEmpty)

        let json = try readPendingDeletionJSON(outbox: outbox, sessionId: sid, scopeId: scopeA)
        XCTAssertEqual(json["phase"] as? String, "committed")
        XCTAssertEqual(json["transactionId"] as? String, "tx-crash")
    }

    // =========================================================================
    // MARK: - 11. Stale rollback safety
    // =========================================================================

    func testR8_11_StaleRollbackSafety_PreservesTx2AndLease() throws {
        let localDir = try makeTempDir("R8_11")
        defer { try? FileManager.default.removeItem(at: localDir) }

        let store = TripRecorderStore(storageDirectory: localDir)
        let outbox = TripSyncOutboxStore(storageDirectory: localDir)
        let scopeA = "scope-a-r8-11"
        let sid = "trip-r8-11"
        _ = try store.save(makeTrip(id: sid), bypassMinimumDistance: true, notifySyncHooks: false)

        try outbox.preparePendingDeletion(sessionId: sid, scopeId: scopeA, transactionId: "tx1")
        try outbox.preparePendingDeletion(sessionId: sid, scopeId: scopeA, transactionId: "tx2")

        // Stale rollback of tx1 MUST NOT delete tx2 on disk or clear tx2's active lease
        try outbox.rollbackPreparedDeletion(sessionId: sid, scopeId: scopeA, transactionId: "tx1")

        let json = try readPendingDeletionJSON(outbox: outbox, sessionId: sid, scopeId: scopeA)
        XCTAssertEqual(json["phase"] as? String, "preparing")
        XCTAssertEqual(json["transactionId"] as? String, "tx2")

        let rec = try outbox.reconcilePreparedDeletions(scopeId: scopeA, localStore: store)
        XCTAssertTrue(rec.rolledBack.isEmpty, "tx2 lease must remain active after stale tx1 rollback")
    }

    // =========================================================================
    // MARK: - 12. Different scopeId & sessionId isolation
    // =========================================================================

    func testR8_12_DifferentScopeAndSessionIsolation() throws {
        let localDir = try makeTempDir("R8_12")
        defer { try? FileManager.default.removeItem(at: localDir) }

        let store = TripRecorderStore(storageDirectory: localDir)
        let outbox = TripSyncOutboxStore(storageDirectory: localDir)
        let scopeA = "scope-a-r8-12"
        let scopeB = "scope-b-r8-12"
        let sid1 = "trip-r8-12-one"
        let sid2 = "trip-r8-12-two"
        _ = try store.save(makeTrip(id: sid1), bypassMinimumDistance: true, notifySyncHooks: false)
        _ = try store.save(makeTrip(id: sid2), bypassMinimumDistance: true, notifySyncHooks: false)

        // Active tx1 on (scopeA, sid1)
        try outbox.preparePendingDeletion(sessionId: sid1, scopeId: scopeA, transactionId: "tx-a1")

        // Operations on (scopeB, sid1) and (scopeA, sid2) MUST succeed independently
        try outbox.preparePendingDeletion(sessionId: sid1, scopeId: scopeB, transactionId: "tx-b1")
        _ = try outbox.commitPendingDeletion(sessionId: sid1, scopeId: scopeB, transactionId: "tx-b1")
        _ = try outbox.recordPendingDeletion(sessionId: sid2, scopeId: scopeA)

        let jsonB1 = try readPendingDeletionJSON(outbox: outbox, sessionId: sid1, scopeId: scopeB)
        XCTAssertEqual(jsonB1["phase"] as? String, "committed")
        XCTAssertEqual(jsonB1["transactionId"] as? String, "tx-b1")

        let jsonA2 = try readPendingDeletionJSON(outbox: outbox, sessionId: sid2, scopeId: scopeA)
        XCTAssertEqual(jsonA2["phase"] as? String, "committed")

        // (scopeA, sid1) MUST still be PREPARING(tx-a1) with active lease intact
        let jsonA1 = try readPendingDeletionJSON(outbox: outbox, sessionId: sid1, scopeId: scopeA)
        XCTAssertEqual(jsonA1["phase"] as? String, "preparing")
        XCTAssertEqual(jsonA1["transactionId"] as? String, "tx-a1")
        let recA = try outbox.reconcilePreparedDeletions(scopeId: scopeA, localStore: store)
        XCTAssertTrue(recA.rolledBack.isEmpty, "Active tx-a1 in scopeA must remain isolated and protected")
    }

    // =========================================================================
    // MARK: - 13. P1-01 (Forward ABA): Same-txId re-acquires lease, writes
    //         Deleted/<sid>.deleted, fails Step 3 & releases lease during
    //         reconcile's lock-free window -> reconcile MUST NOT roll back
    // =========================================================================

    func testR8_13_P1_01_ReconcileSameTxABA_StaleNotFoundMarker_MustNotRollbackCommittedStep2() throws {
        let localDir = try makeTempDir("R8_13_P1_01_ForwardABA")
        defer { try? FileManager.default.removeItem(at: localDir) }

        let fs = HookedFileSystem()
        let store = TripRecorderStore(storageDirectory: localDir, fileSystem: fs)
        let outbox = TripSyncOutboxStore(storageDirectory: localDir, fileSystem: fs)
        let scopeA = "scope-a-r8-13"
        let sid = "trip-r8-13-aba"
        _ = try store.save(makeTrip(id: sid), bypassMinimumDistance: true, notifySyncHooks: false)

        // Initial state: crash-leftover PREPARING(tx1) with inactive lease and NO Deleted/<sid>.deleted marker.
        try outbox.preparePendingDeletion(sessionId: sid, scopeId: scopeA, transactionId: "tx1")
        outbox.releaseActivePreparedTransaction(sessionId: sid, scopeId: scopeA, transactionId: "tx1")

        let injectedLock = NSLock()
        var injected = false
        let targetMarkerURL = markerURL(localDir: localDir, sessionId: sid)
        let deletedDirURL = localDir.appendingPathComponent("Deleted", isDirectory: true)

        // Deterministic hook: fires right after reconcile reads `trip_<sid>.json` inside
        // `localStore.findValidFormalTrip` (after `readLocalDeletionMarkerOutcome` saw `.notFound`,
        // immediately before `rollbackPreparedDeletion(..., requireInactiveLease: true)`).
        fs.onAfterReadData = { url in
            guard url.lastPathComponent.hasPrefix("trip_"), url.pathExtension == "json" else { return }
            let shouldInject = injectedLock.withLock { () -> Bool in
                if injected { return false }
                injected = true
                return true
            }
            guard shouldInject else { return }

            let sem = DispatchSemaphore(value: 0)
            DispatchQueue.global(qos: .userInitiated).async {
                defer { sem.signal() }
                // Same-tx1 retry re-acquires active lease, writes Step 2 durable marker,
                // then simulates Step 3 failure and releases active lease (classic ABA: txId == "tx1", lease == 0).
                try? outbox.preparePendingDeletion(sessionId: sid, scopeId: scopeA, transactionId: "tx1")
                try? FileManager.default.createDirectory(at: deletedDirURL, withIntermediateDirectories: true)
                let marker = LocalDeletionMarkerRecord(
                    sessionId: sid,
                    deletedAt: 1_768_000_200,
                    scopeId: scopeA,
                    transactionId: "tx1",
                    stage: LocalDeletionMarkerRecord.validLocalDeleteIntentStage
                )
                if let encoded = try? JSONEncoder().encode(marker) {
                    try? encoded.write(to: targetMarkerURL, options: .atomic)
                }
                outbox.releaseActivePreparedTransaction(sessionId: sid, scopeId: scopeA, transactionId: "tx1")
            }
            sem.wait()
        }

        let rec = try outbox.reconcilePreparedDeletions(scopeId: scopeA, localStore: store)
        XCTAssertTrue(
            rec.rolledBack.isEmpty,
            "P1-01 Forward ABA: reconcile MUST NOT roll back PREPARING(tx1) after same-tx1 wrote Deleted/<sid>.deleted and released lease"
        )
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: pendingDeletionURL(outbox: outbox, sessionId: sid, scopeId: scopeA).path),
            "P1-01 Forward ABA: committed Step 2 PREPARING(tx1) must remain on disk"
        )
    }

    // =========================================================================
    // MARK: - 14. P1-01 (Reverse): Stale present marker removed before promote
    //         acquires lock -> reconcile MUST NOT promote PREPARING(tx1)
    // =========================================================================

    func testR8_14_P1_01_ReconcileReverseABA_MarkerRemovedBeforePromote_MustNotPromote() throws {
        let localDir = try makeTempDir("R8_14_P1_01_ReversePromote")
        defer { try? FileManager.default.removeItem(at: localDir) }

        let fs = HookedFileSystem()
        let store = TripRecorderStore(storageDirectory: localDir, fileSystem: fs)
        let outbox = TripSyncOutboxStore(storageDirectory: localDir, fileSystem: fs)
        let scopeA = "scope-a-r8-14"
        let sid = "trip-r8-14-reverse"
        _ = try store.save(makeTrip(id: sid), bypassMinimumDistance: true, notifySyncHooks: false)

        // Initial state: PREPARING(tx1) with inactive lease + valid attributed Deleted/<sid>.deleted(scopeA, tx1).
        try outbox.preparePendingDeletion(sessionId: sid, scopeId: scopeA, transactionId: "tx1")
        outbox.releaseActivePreparedTransaction(sessionId: sid, scopeId: scopeA, transactionId: "tx1")
        try writeAttributedMarker(localDir: localDir, sessionId: sid, scopeId: scopeA, transactionId: "tx1")

        let injectedLock = NSLock()
        var injected = false
        let targetMarkerURL = markerURL(localDir: localDir, sessionId: sid)

        // Deterministic hook: fires right after reconcile reads Deleted/<sid>.deleted (outside lock)
        // and immediately before `promotePreparedDeletionIfMatching(..., requireInactiveLease: true)`.
        fs.onAfterReadData = { url in
            guard url.lastPathComponent == "\(sid).deleted" else { return }
            let shouldInject = injectedLock.withLock { () -> Bool in
                if injected { return false }
                injected = true
                return true
            }
            guard shouldInject else { return }

            let sem = DispatchSemaphore(value: 0)
            DispatchQueue.global(qos: .userInitiated).async {
                defer { sem.signal() }
                // Marker is removed before promote acquires lock.
                try? FileManager.default.removeItem(at: targetMarkerURL)
            }
            sem.wait()
        }

        let rec = try outbox.reconcilePreparedDeletions(scopeId: scopeA, localStore: store)
        XCTAssertTrue(
            rec.upgradedToCommitted.isEmpty,
            "P1-01 Reverse: reconcile MUST NOT promote PREPARING(tx1) after Deleted/<sid>.deleted was removed before lock re-acquisition"
        )
        let json = try readPendingDeletionJSON(outbox: outbox, sessionId: sid, scopeId: scopeA)
        XCTAssertEqual(
            json["phase"] as? String,
            "preparing",
            "P1-01 Reverse: on-disk record must remain preparing rather than being promoted on stale marker snapshot"
        )
    }

    // =========================================================================
    // MARK: - 15. P1-02: Two holders of same transactionId -> one holder's
    //         repeated commit failure/retry MUST NOT over-decrement refCount
    //         and strip the other holder's active lease
    // =========================================================================

    func testR8_15_P1_02_SameTxIdTwoHolders_RepeatedCommitFailureMustNotErodeOtherHolderLease() throws {
        let localDir = try makeTempDir("R8_15_P1_02_DoubleRelease")
        defer { try? FileManager.default.removeItem(at: localDir) }

        let fs = HookedFileSystem()
        let store = TripRecorderStore(storageDirectory: localDir, fileSystem: fs)
        let outbox = TripSyncOutboxStore(storageDirectory: localDir, fileSystem: fs)
        let scopeA = "scope-a-r8-15"
        let sid = "trip-r8-15-refcount"
        _ = try store.save(makeTrip(id: sid), bypassMinimumDistance: true, notifySyncHooks: false)

        // Two holders acquire active leases for the same transactionId "tx1" (refCount == 2).
        try outbox.preparePendingDeletion(sessionId: sid, scopeId: scopeA, transactionId: "tx1")
        try outbox.preparePendingDeletion(sessionId: sid, scopeId: scopeA, transactionId: "tx1")

        // Inject transient EIO on writeAtomic so Holder B's commit fails and is retried.
        fs.failWriteAtomic = { url in
            if url.pathExtension == TripSyncOutboxStore.pendingDeletionExtension {
                return NSError(domain: NSPOSIXErrorDomain, code: Int(EIO))
            }
            return nil
        }

        // Holder B attempts commit -> throws EIO (releases Holder B's lease once; Holder A still holds refCount == 1).
        XCTAssertThrowsError(try outbox.commitPendingDeletion(sessionId: sid, scopeId: scopeA, transactionId: "tx1"))
        // Holder B retries commit (without re-preparing) -> throws EIO again; MUST NOT release Holder A's lease!
        XCTAssertThrowsError(try outbox.commitPendingDeletion(sessionId: sid, scopeId: scopeA, transactionId: "tx1"))
        fs.failWriteAtomic = nil

        // Holder A never released its lease -> reconcilePreparedDeletions MUST skip PREPARING(tx1).
        let rec = try outbox.reconcilePreparedDeletions(scopeId: scopeA, localStore: store)
        XCTAssertTrue(
            rec.rolledBack.isEmpty,
            "P1-02: Holder B's repeated commit failure MUST NOT over-decrement refCount and strip Holder A's active lease"
        )
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: pendingDeletionURL(outbox: outbox, sessionId: sid, scopeId: scopeA).path),
            "P1-02: Holder A's active PREPARING(tx1) must remain intact on disk"
        )
    }

    // =========================================================================
    // MARK: - 16. P2-01: Literal "__legacy_nil_tx__" transactionId MUST NOT
    //         collide with unattributed nil transactionId lease bucket
    // =========================================================================

    func testR8_16_P2_01_LiteralLegacySentinelTxId_MustNotCollideWithNilTransactionId() throws {
        let localDir = try makeTempDir("R8_16_P2_01_SentinelCollision")
        defer { try? FileManager.default.removeItem(at: localDir) }

        let store = TripRecorderStore(storageDirectory: localDir)
        let outbox = TripSyncOutboxStore(storageDirectory: localDir)
        let scopeA = "scope-a-r8-16"
        let sid = "trip-r8-16-sentinel"
        _ = try store.save(makeTrip(id: sid), bypassMinimumDistance: true, notifySyncHooks: false)

        // Caller A prepares an attributed transaction whose transactionId happens to be "__legacy_nil_tx__".
        let sentinelTxId = "__legacy_nil_tx__"
        try outbox.preparePendingDeletion(sessionId: sid, scopeId: scopeA, transactionId: sentinelTxId)

        // Caller B invokes unattributed recordPendingDeletion (transactionId: nil).
        // It MUST detect the active attributed transaction and return false without overwriting or wiping its lease.
        let recorded = try outbox.recordPendingDeletion(sessionId: sid, scopeId: scopeA)
        XCTAssertFalse(
            recorded,
            "P2-01: recordPendingDeletion(nil) MUST NOT collide with attributed transactionId '__legacy_nil_tx__'"
        )

        let json = try readPendingDeletionJSON(outbox: outbox, sessionId: sid, scopeId: scopeA)
        XCTAssertEqual(json["phase"] as? String, "preparing", "P2-01: attributed PREPARING('__legacy_nil_tx__') must not be overwritten")
        XCTAssertEqual(json["transactionId"] as? String, sentinelTxId)

        let rec = try outbox.reconcilePreparedDeletions(scopeId: scopeA, localStore: store)
        XCTAssertTrue(
            rec.rolledBack.isEmpty,
            "P2-01: attributed '__legacy_nil_tx__' active lease must remain intact after recordPendingDeletion(nil)"
        )
    }

    // =========================================================================
    // MARK: - 17. P1-02 (Hooks): Single-holder Step 3.5 EIO releases lease
    //         cleanly so reconcile promotes; two-holder same tx1 hooks commit
    //         EIO + repeated releaseActive/rollback never erodes Holder A lease
    // =========================================================================

    func testR8_17_P1_02_CoordinatorHooks_CommitIOFailureAndRepeatedCleanup_ReleasesOnceAndPreservesOtherHolder() throws {
        let localDir = try makeTempDir("R8_17_P1_02_Hooks")
        defer { try? FileManager.default.removeItem(at: localDir) }

        // Subcase A: Single-holder delete through TripDraftCoordinator + makeCloudDeletionTransactionHooks
        // hits EIO at Step 3.5 commit -> coordinator catch releases lease once -> reconcile promotes to committed.
        let fsA = HookedFileSystem()
        let storeA = TripRecorderStore(storageDirectory: localDir, fileSystem: fsA)
        let outboxA = TripSyncOutboxStore(storageDirectory: localDir, fileSystem: fsA)
        let bindingA = TripCloudBindingState(initialScopeId: "scope-a-r8-17")
        let scopeA = "scope-a-r8-17"
        let sidSingle = "trip-r8-17-single"
        _ = try storeA.save(makeTrip(id: sidSingle), bypassMinimumDistance: true, notifySyncHooks: false)

        let writeCountLock = NSLock()
        var pendingWriteCount = 0
        fsA.failWriteAtomic = { url in
            guard url.pathExtension == TripSyncOutboxStore.pendingDeletionExtension else { return nil }
            let count = writeCountLock.withLock { () -> Int in
                pendingWriteCount += 1
                return pendingWriteCount
            }
            // Allow Step 1.5 prepare (write #1); fail Step 3.5 commit (write #2) with EIO.
            return count >= 2 ? NSError(domain: NSPOSIXErrorDomain, code: Int(EIO)) : nil
        }

        let coordinator = TripDraftCoordinator(sessionHub: CustomRideSessionHub(), recorderStore: storeA)
        coordinator.setCloudDeletionTransactionHooks(outboxA.makeCloudDeletionTransactionHooks(bindingState: bindingA))

        let deleteResult = coordinator.deleteFormalTripSync(sessionId: sidSingle)
        switch deleteResult {
        case .success(let outcome):
            XCTAssertNotNil(outcome.auxiliaryCleanupError, "Step 3.5 commit EIO must surface in deletion outcome")
            XCTAssertTrue(outcome.tombstonePersisted, "Step 3.5 commit EIO must preserve Deleted/<sid>.deleted evidence")
        case .failure(let err):
            XCTFail("Expected partial success with preserved tombstone after Step 3.5 EIO, got failure: \(err)")
        }

        fsA.failWriteAtomic = nil
        let jsonBeforeReconcile = try readPendingDeletionJSON(outbox: outboxA, sessionId: sidSingle, scopeId: scopeA)
        XCTAssertEqual(jsonBeforeReconcile["phase"] as? String, "preparing")

        // Because Step 3.5 catch released the single holder's lease once, reconcile MUST promote `.preparing` -> `.committed`.
        let recSingle = try outboxA.reconcilePreparedDeletions(scopeId: scopeA, localStore: storeA)
        XCTAssertEqual(
            recSingle.upgradedToCommitted,
            [sidSingle],
            "P1-02 (a): Single-holder Step 3.5 EIO must release its lease once so reconcile can promote to committed"
        )
        XCTAssertTrue(recSingle.rolledBack.isEmpty)
        let jsonAfterReconcile = try readPendingDeletionJSON(outbox: outboxA, sessionId: sidSingle, scopeId: scopeA)
        XCTAssertEqual(jsonAfterReconcile["phase"] as? String, "committed")

        // Subcase B: Two holders of same tx1 -> Holder B runs through makeCloudDeletionTransactionHooks,
        // hits commit EIO (x2) + repeated releaseActive (x2) + rollback -> releases at most once, preserving Holder A.
        let fsB = HookedFileSystem()
        let storeB = TripRecorderStore(storageDirectory: localDir, fileSystem: fsB)
        let outboxB = TripSyncOutboxStore(storageDirectory: localDir, fileSystem: fsB)
        let bindingB = TripCloudBindingState(initialScopeId: "scope-b-r8-17")
        let scopeB = "scope-b-r8-17"
        let sidDual = "trip-r8-17-dual"
        _ = try storeB.save(makeTrip(id: sidDual), bypassMinimumDistance: true, notifySyncHooks: false)

        // Holder A acquires lease for tx1 (refCount == 1).
        try outboxB.preparePendingDeletion(sessionId: sidDual, scopeId: scopeB, transactionId: "tx1")

        // Holder B acquires second lease for the same tx1 via production hooks (refCount == 2).
        let hooksB = outboxB.makeCloudDeletionTransactionHooks(bindingState: bindingB)
        let ctxB = TripDeleteTransactionContext(
            sessionId: sidDual,
            scopeId: scopeB,
            bindingStatus: .bound(scopeId: scopeB),
            bindingEpoch: bindingB.currentEpoch(),
            transactionId: "tx1"
        )
        try hooksB.prepare(ctxB)

        fsB.failWriteAtomic = { url in
            url.pathExtension == TripSyncOutboxStore.pendingDeletionExtension
                ? NSError(domain: NSPOSIXErrorDomain, code: Int(EIO))
                : nil
        }
        fsB.failRemoveItem = { url in
            url.pathExtension == TripSyncOutboxStore.pendingDeletionExtension
                ? NSError(domain: NSPOSIXErrorDomain, code: Int(EIO))
                : nil
        }

        // Holder B triggers commit EIO twice, then repeated releaseActive twice, then rollback.
        XCTAssertThrowsError(try hooksB.commit(ctxB))
        XCTAssertThrowsError(try hooksB.commit(ctxB))
        hooksB.releaseActive?(ctxB)
        hooksB.releaseActive?(ctxB)
        hooksB.rollback(ctxB)

        fsB.failWriteAtomic = nil
        fsB.failRemoveItem = nil

        // Holder A still holds its lease (refCount == 1) -> reconcile MUST skip PREPARING(tx1).
        let recDualHeld = try outboxB.reconcilePreparedDeletions(scopeId: scopeB, localStore: storeB)
        XCTAssertTrue(
            recDualHeld.rolledBack.isEmpty,
            "P1-02 (b): Holder B's commit EIO + repeated releaseActive/rollback MUST NOT erode Holder A's lease"
        )
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: pendingDeletionURL(outbox: outboxB, sessionId: sidDual, scopeId: scopeB).path),
            "P1-02 (b): Holder A's PREPARING(tx1) must remain intact on disk"
        )

        // Once Holder A releases its single lease (refCount 1 -> 0), reconcile rolls back cleanly (proving exact accounting).
        outboxB.releaseActivePreparedTransaction(sessionId: sidDual, scopeId: scopeB, transactionId: "tx1")
        let recDualReleased = try outboxB.reconcilePreparedDeletions(scopeId: scopeB, localStore: storeB)
        XCTAssertEqual(
            recDualReleased.rolledBack,
            [sidDual],
            "P1-02 (b): Releasing Holder A's lease must bring refCount cleanly to 0"
        )
    }

    // =========================================================================
    // MARK: - 18. Phase 1.2 P0-01: Strict Pending Deletion Decoding (Fail-Closed)
    //         + Filename/SessionId Verification + End-to-End drainOutbox
    // =========================================================================

    func testR8_18_P0_01_StrictPendingDeletionDecoding_FailClosedAndDrainOutbox() throws {
        let root = try makeTempDir("R8_18_P0_01_StrictDecode")
        defer { try? FileManager.default.removeItem(at: root) }

        func setupScope(
            label: String,
            sessionId: String,
            fileName: String,
            rawJSON: String,
            extraRemoteSessionId: String? = nil
        ) throws -> (localStore: TripRecorderStore, outbox: TripSyncOutboxStore, remoteDir: URL, scopeId: String, remoteTripURL: URL, extraRemoteURL: URL?) {
            let caseRoot = root.appendingPathComponent(label, isDirectory: true)
            let localDir = caseRoot.appendingPathComponent("Local", isDirectory: true)
            let remoteDir = caseRoot.appendingPathComponent("Remote", isDirectory: true)
            try FileManager.default.createDirectory(at: localDir, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: remoteDir, withIntermediateDirectories: true)

            let store = TripRecorderStore(storageDirectory: localDir)
            let outbox = TripSyncOutboxStore(storageDirectory: localDir)
            let scopeId = "scope-\(label)"

            let remoteURL = TripFolderSyncEngine.remoteTripFileURL(for: sessionId, in: remoteDir)
            try TripArchiveTransfer.exportSingleTripJSON(makeTrip(id: sessionId)).write(to: remoteURL, options: .atomic)

            var extraURL: URL? = nil
            if let extraSid = extraRemoteSessionId {
                let u = TripFolderSyncEngine.remoteTripFileURL(for: extraSid, in: remoteDir)
                try TripArchiveTransfer.exportSingleTripJSON(makeTrip(id: extraSid)).write(to: u, options: .atomic)
                extraURL = u
            }

            let pendingDir = outbox.deletionsDir(scopeId: scopeId)
            try FileManager.default.createDirectory(at: pendingDir, withIntermediateDirectories: true)
            let pendingFile = pendingDir.appendingPathComponent(fileName)
            try Data(rawJSON.utf8).write(to: pendingFile, options: .atomic)

            return (store, outbox, remoteDir, scopeId, remoteURL, extraURL)
        }

        // (a) Missing `recordedAt` on modern `.preparing` record (exact repro)
        do {
            let env = try setupScope(
                label: "missing_recordedAt",
                sessionId: "trip1",
                fileName: "trip1.pending",
                rawJSON: #"{"sessionId":"trip1","phase":"preparing","transactionId":"tx1"}"#
            )
            if case .ioFailure(.corruptedFile) = env.outbox.pendingDeletionRecordsOutcome(scopeId: env.scopeId) {
                // expected fail-closed
            } else {
                XCTFail("P0-01 (a): Missing recordedAt preparing record MUST fail-closed as corruptedFile")
            }
            XCTAssertThrowsError(try env.outbox.preparePendingDeletion(sessionId: "trip1", scopeId: env.scopeId, transactionId: "tx-new")) { err in
                guard case TripPersistenceError.corruptedFile = err else {
                    XCTFail("P0-01 (a): prepare must throw corruptedFile, got \(err)")
                    return
                }
            }
            XCTAssertThrowsError(try env.outbox.commitPendingDeletion(sessionId: "trip1", scopeId: env.scopeId, transactionId: "tx1")) { err in
                guard case TripPersistenceError.corruptedFile = err else {
                    XCTFail("P0-01 (a): commit must throw corruptedFile, got \(err)")
                    return
                }
            }
            let report = TripFolderSyncEngine.drainOutbox(
                localStore: env.localStore,
                folderURL: env.remoteDir,
                outboxStore: env.outbox,
                syncScopeId: env.scopeId
            )
            XCTAssertEqual(report.deletedRemoteCount, 0, "P0-01 (a): drainOutbox MUST NOT delete remote trip for corrupted preparing record")
            XCTAssertTrue(FileManager.default.fileExists(atPath: env.remoteTripURL.path), "P0-01 (a): Remote trip file must stay intact")
            XCTAssertFalse(report.errors.isEmpty, "P0-01 (a): drainOutbox must surface corruption error")
        }

        // (b) Invalid `phase`
        do {
            let env = try setupScope(
                label: "invalid_phase",
                sessionId: "trip-bad-phase",
                fileName: "trip-bad-phase.pending",
                rawJSON: #"{"sessionId":"trip-bad-phase","phase":"bogus_phase","recordedAt":1768000100,"transactionId":"tx1"}"#
            )
            if case .ioFailure(.corruptedFile) = env.outbox.pendingDeletionRecordsOutcome(scopeId: env.scopeId) {
                // expected
            } else {
                XCTFail("P0-01 (b): Invalid phase MUST fail-closed as corruptedFile")
            }
            let report = TripFolderSyncEngine.drainOutbox(
                localStore: env.localStore,
                folderURL: env.remoteDir,
                outboxStore: env.outbox,
                syncScopeId: env.scopeId
            )
            XCTAssertEqual(report.deletedRemoteCount, 0, "P0-01 (b): Invalid phase MUST NOT delete remote trip")
            XCTAssertTrue(FileManager.default.fileExists(atPath: env.remoteTripURL.path))
        }

        // (c) Wrong field types (string recordedAt, boolean recordedAt, negative recordedAt, integer transactionId)
        let badTypePayloads: [(String, String)] = [
            ("str_recordedAt", #"{"sessionId":"trip-t1","phase":"preparing","recordedAt":"1768000100","transactionId":"tx1"}"#),
            ("bool_recordedAt", #"{"sessionId":"trip-t2","phase":"preparing","recordedAt":true,"transactionId":"tx1"}"#),
            ("neg_recordedAt", #"{"sessionId":"trip-t3","phase":"committed","recordedAt":-5,"transactionId":"tx1"}"#),
            ("int_txId", #"{"sessionId":"trip-t4","phase":"committed","recordedAt":1768000100,"transactionId":12345}"#)
        ]
        for (idx, item) in badTypePayloads.enumerated() {
            let sid = "trip-t\(idx + 1)"
            let env = try setupScope(
                label: "bad_type_\(item.0)",
                sessionId: sid,
                fileName: "\(sid).pending",
                rawJSON: item.1
            )
            if case .ioFailure(.corruptedFile) = env.outbox.pendingDeletionRecordsOutcome(scopeId: env.scopeId) {
                // expected
            } else {
                XCTFail("P0-01 (c) [\(item.0)]: Wrong field type MUST fail-closed as corruptedFile")
            }
            let report = TripFolderSyncEngine.drainOutbox(
                localStore: env.localStore,
                folderURL: env.remoteDir,
                outboxStore: env.outbox,
                syncScopeId: env.scopeId
            )
            XCTAssertEqual(report.deletedRemoteCount, 0, "P0-01 (c) [\(item.0)]: MUST NOT delete remote trip")
            XCTAssertTrue(FileManager.default.fileExists(atPath: env.remoteTripURL.path))
        }

        // (d) Incomplete legacy payload (bare `{"sessionId":"..."}` without timestamp — no historical write evidence)
        do {
            let env = try setupScope(
                label: "bare_legacy",
                sessionId: "trip-bare-legacy",
                fileName: "trip-bare-legacy.deleted",
                rawJSON: #"{"sessionId":"trip-bare-legacy"}"#
            )
            if case .ioFailure(.corruptedFile) = env.outbox.pendingDeletionRecordsOutcome(scopeId: env.scopeId) {
                // expected
            } else {
                XCTFail("P0-01 (d): Bare sessionId-only JSON without timestamp MUST fail-closed as corruptedFile")
            }
            let report = TripFolderSyncEngine.drainOutbox(
                localStore: env.localStore,
                folderURL: env.remoteDir,
                outboxStore: env.outbox,
                syncScopeId: env.scopeId
            )
            XCTAssertEqual(report.deletedRemoteCount, 0, "P0-01 (d): Bare legacy payload MUST NOT delete remote trip")
            XCTAssertTrue(FileManager.default.fileExists(atPath: env.remoteTripURL.path))
        }

        // (e) Filename vs payload `sessionId` mismatch (`trip1.pending` containing `"sessionId":"trip2"`)
        do {
            let env = try setupScope(
                label: "filename_mismatch",
                sessionId: "trip1",
                fileName: "trip1.pending",
                rawJSON: #"{"sessionId":"trip2","phase":"committed","recordedAt":1768000100,"transactionId":"tx1"}"#,
                extraRemoteSessionId: "trip2"
            )
            if case .ioFailure(.corruptedFile) = env.outbox.pendingDeletionRecordsOutcome(scopeId: env.scopeId) {
                // expected
            } else {
                XCTFail("P0-01 (e): Filename/sessionId mismatch MUST fail-closed as corruptedFile")
            }
            let report = TripFolderSyncEngine.drainOutbox(
                localStore: env.localStore,
                folderURL: env.remoteDir,
                outboxStore: env.outbox,
                syncScopeId: env.scopeId
            )
            XCTAssertEqual(report.deletedRemoteCount, 0, "P0-01 (e): Filename mismatch MUST NOT delete any remote trip")
            XCTAssertTrue(FileManager.default.fileExists(atPath: env.remoteTripURL.path), "P0-01 (e): trip1 must stay intact")
            XCTAssertTrue(FileManager.default.fileExists(atPath: try XCTUnwrap(env.extraRemoteURL).path), "P0-01 (e): trip2 must stay intact")
        }

        // (f) Valid legacy positive cases (with verified historical timestamp fields `deletedAt` / `recordedAt`)
        do {
            let envDeleted = try setupScope(
                label: "valid_legacy_deletedAt",
                sessionId: "trip-legacy-del",
                fileName: "trip-legacy-del.deleted",
                rawJSON: #"{"sessionId":"trip-legacy-del","deletedAt":1768000100}"#
            )
            let reportDel = TripFolderSyncEngine.drainOutbox(
                localStore: envDeleted.localStore,
                folderURL: envDeleted.remoteDir,
                outboxStore: envDeleted.outbox,
                syncScopeId: envDeleted.scopeId
            )
            XCTAssertEqual(reportDel.deletedRemoteCount, 1, "P0-01 (f): Valid legacy deletedAt marker must drain cleanly")
            XCTAssertFalse(FileManager.default.fileExists(atPath: envDeleted.remoteTripURL.path))

            let envRecorded = try setupScope(
                label: "valid_legacy_recordedAt",
                sessionId: "trip-legacy-rec",
                fileName: "trip-legacy-rec.pending",
                rawJSON: #"{"sessionId":"trip-legacy-rec","recordedAt":1768000100}"#
            )
            let reportRec = TripFolderSyncEngine.drainOutbox(
                localStore: envRecorded.localStore,
                folderURL: envRecorded.remoteDir,
                outboxStore: envRecorded.outbox,
                syncScopeId: envRecorded.scopeId
            )
            XCTAssertEqual(reportRec.deletedRemoteCount, 1, "P0-01 (f): Valid legacy recordedAt marker must drain cleanly")
            XCTAssertFalse(FileManager.default.fileExists(atPath: envRecorded.remoteTripURL.path))
        }
    }

    // =========================================================================
    // MARK: - 19. Phase 1.2 P1-02: Rollback Requires Valid Ownership & Protects
    //         Shared Transaction File (No failRemoveItem Masking)
    // =========================================================================

    func testR8_19_P1_02_RollbackRequiresOwnershipAndProtectsSharedTransactionFile() throws {
        let localDir = try makeTempDir("R8_19_P1_02_RollbackOwnership")
        defer { try? FileManager.default.removeItem(at: localDir) }

        // Subcase A: Exact testR8_17 Subcase B WITHOUT failRemoveItem masking
        do {
            let fs = HookedFileSystem()
            let store = TripRecorderStore(storageDirectory: localDir, fileSystem: fs)
            let outbox = TripSyncOutboxStore(storageDirectory: localDir, fileSystem: fs)
            let binding = TripCloudBindingState(initialScopeId: "scope-r8-19-a")
            let scopeA = "scope-r8-19-a"
            let sid = "trip-r8-19-a"
            _ = try store.save(makeTrip(id: sid), bypassMinimumDistance: true, notifySyncHooks: false)

            // Holder A acquires lease for tx1
            try outbox.preparePendingDeletion(sessionId: sid, scopeId: scopeA, transactionId: "tx1")

            // Holder B acquires lease for tx1 via production hooks
            let hooksB = outbox.makeCloudDeletionTransactionHooks(bindingState: binding)
            let ctxB = TripDeleteTransactionContext(
                sessionId: sid,
                scopeId: scopeA,
                bindingStatus: .bound(scopeId: scopeA),
                bindingEpoch: binding.currentEpoch(),
                transactionId: "tx1"
            )
            try hooksB.prepare(ctxB)

            // Inject ONLY writeAtomic EIO (NO failRemoveItem!)
            fs.failWriteAtomic = { url in
                url.pathExtension == TripSyncOutboxStore.pendingDeletionExtension
                    ? NSError(domain: NSPOSIXErrorDomain, code: Int(EIO))
                    : nil
            }

            XCTAssertThrowsError(try hooksB.commit(ctxB))
            XCTAssertThrowsError(try hooksB.commit(ctxB))
            hooksB.releaseActive?(ctxB)
            hooksB.releaseActive?(ctxB)
            // Unowned rollback MUST NOT delete Holder A's PREPARING(tx1) file!
            hooksB.rollback(ctxB)
            fs.failWriteAtomic = nil

            XCTAssertTrue(
                FileManager.default.fileExists(atPath: pendingDeletionURL(outbox: outbox, sessionId: sid, scopeId: scopeA).path),
                "P1-02 (a): Rollback without valid ownership MUST NOT delete Holder A's PREPARING file on disk"
            )
            let recHeld = try outbox.reconcilePreparedDeletions(scopeId: scopeA, localStore: store)
            XCTAssertTrue(recHeld.rolledBack.isEmpty, "P1-02 (a): Holder A's lease must remain active")

            outbox.releaseActivePreparedTransaction(sessionId: sid, scopeId: scopeA, transactionId: "tx1")
            let recReleased = try outbox.reconcilePreparedDeletions(scopeId: scopeA, localStore: store)
            XCTAssertEqual(recReleased.rolledBack, [sid])
        }

        // Subcase B: Owned rollback while ANOTHER holder is still active MUST NOT delete shared file
        do {
            let store = TripRecorderStore(storageDirectory: localDir)
            let outbox = TripSyncOutboxStore(storageDirectory: localDir)
            let binding = TripCloudBindingState(initialScopeId: "scope-r8-19-b")
            let scopeB = "scope-r8-19-b"
            let sid = "trip-r8-19-b"
            _ = try store.save(makeTrip(id: sid), bypassMinimumDistance: true, notifySyncHooks: false)

            let hooks = outbox.makeCloudDeletionTransactionHooks(bindingState: binding)
            let ctxA = TripDeleteTransactionContext(
                sessionId: sid,
                scopeId: scopeB,
                bindingStatus: .bound(scopeId: scopeB),
                bindingEpoch: binding.currentEpoch(),
                transactionId: "tx1"
            )
            let ctxB = TripDeleteTransactionContext(
                sessionId: sid,
                scopeId: scopeB,
                bindingStatus: .bound(scopeId: scopeB),
                bindingEpoch: binding.currentEpoch(),
                transactionId: "tx1"
            )
            try hooks.prepare(ctxA)
            try hooks.prepare(ctxB)

            // Holder B directly rolls back while Holder A is still active
            hooks.rollback(ctxB)

            XCTAssertTrue(
                FileManager.default.fileExists(atPath: pendingDeletionURL(outbox: outbox, sessionId: sid, scopeId: scopeB).path),
                "P1-02 (b): Owned rollback MUST NOT delete shared PREPARING file while Holder A is still active"
            )
            let recMid = try outbox.reconcilePreparedDeletions(scopeId: scopeB, localStore: store)
            XCTAssertTrue(recMid.rolledBack.isEmpty, "P1-02 (b): Holder A must remain active")

            // Unprepared wild context rollback MUST NOT delete Holder A's file either
            let wildCtx = TripDeleteTransactionContext(
                sessionId: sid,
                scopeId: scopeB,
                bindingStatus: .bound(scopeId: scopeB),
                bindingEpoch: binding.currentEpoch(),
                transactionId: "tx1"
            )
            hooks.rollback(wildCtx)
            XCTAssertTrue(
                FileManager.default.fileExists(atPath: pendingDeletionURL(outbox: outbox, sessionId: sid, scopeId: scopeB).path),
                "P1-02 (b): Unprepared context rollback MUST NOT delete Holder A's file"
            )

            // Now Holder A (last active holder) rolls back -> file IS deleted cleanly
            hooks.rollback(ctxA)
            XCTAssertFalse(
                FileManager.default.fileExists(atPath: pendingDeletionURL(outbox: outbox, sessionId: sid, scopeId: scopeB).path),
                "P1-02 (b): Last active holder rollback must delete PREPARING file cleanly"
            )
        }
    }

    // =========================================================================
    // MARK: - 20. Phase 1.2 P1-03: Per-Prepare Unique Lease Identity,
    //         Active Prepare Idempotency, Retired-Token Anti-ABA & Equatable
    // =========================================================================

    func testR8_20_P1_03_PerPrepareUniqueLeaseIdentity_IdempotencyAndRetiredTokenAntiABA() throws {
        let localDir = try makeTempDir("R8_20_P1_03_LeaseIdentity")
        defer { try? FileManager.default.removeItem(at: localDir) }

        let store = TripRecorderStore(storageDirectory: localDir)
        let outbox = TripSyncOutboxStore(storageDirectory: localDir)
        let binding = TripCloudBindingState(initialScopeId: "scope-r8-20")
        let scopeA = "scope-r8-20"
        let sid = "trip-r8-20"
        _ = try store.save(makeTrip(id: sid), bypassMinimumDistance: true, notifySyncHooks: false)

        let hooks = outbox.makeCloudDeletionTransactionHooks(bindingState: binding)
        let ctxA = TripDeleteTransactionContext(
            sessionId: sid,
            scopeId: scopeA,
            bindingStatus: .bound(scopeId: scopeA),
            bindingEpoch: binding.currentEpoch(),
            transactionId: "tx1"
        )
        let ctxB = TripDeleteTransactionContext(
            sessionId: sid,
            scopeId: scopeA,
            bindingStatus: .bound(scopeId: scopeA),
            bindingEpoch: binding.currentEpoch(),
            transactionId: "tx1"
        )
        // Logical Equatable stability: identical public fields compare equal, yet internal lease identities are distinct
        XCTAssertEqual(ctxA, ctxB, "P1-03: Logical Equatable on public fields must remain stable")

        // Subcase A (exact P1-03 repro): Single prepare(A) + single prepare(B), then 2x releaseActive(B)
        try hooks.prepare(ctxA)
        try hooks.prepare(ctxB)
        hooks.releaseActive?(ctxB)
        hooks.releaseActive?(ctxB)

        let rec1 = try outbox.reconcilePreparedDeletions(scopeId: scopeA, localStore: store)
        XCTAssertTrue(rec1.rolledBack.isEmpty, "P1-03: Repeated releaseActive(B) on same Hooks MUST NOT strip Holder A's lease")
        XCTAssertTrue(FileManager.default.fileExists(atPath: pendingDeletionURL(outbox: outbox, sessionId: sid, scopeId: scopeA).path))

        // Anti-ABA: retired ctxB MUST NOT be allowed to re-prepare and revive!
        XCTAssertThrowsError(try hooks.prepare(ctxB), "P1-03 Anti-ABA: Retired context MUST be rejected on re-prepare")

        // Subcase B: Active idempotent re-prepare of ctxA MUST NOT double-count
        try hooks.prepare(ctxA)
        hooks.releaseActive?(ctxA)
        let rec2 = try outbox.reconcilePreparedDeletions(scopeId: scopeA, localStore: store)
        XCTAssertEqual(rec2.rolledBack, [sid], "P1-03: Single releaseActive(A) must bring active holders cleanly to 0")
    }

    // =========================================================================
    // MARK: - 21. Phase 1.2 P1-03: Anonymous vs Named Mixed Holders
    //         (No Privilege Escalation / Shared File Protection)
    // =========================================================================

    func testR8_21_P1_03_AnonymousAndNamedMixedHolders_NoPrivilegeEscalation() throws {
        let localDir = try makeTempDir("R8_21_P1_03_MixedHolders")
        defer { try? FileManager.default.removeItem(at: localDir) }

        let store = TripRecorderStore(storageDirectory: localDir)
        let outbox = TripSyncOutboxStore(storageDirectory: localDir)
        let binding = TripCloudBindingState(initialScopeId: "scope-r8-21")
        let scopeA = "scope-r8-21"
        let sid = "trip-r8-21"
        _ = try store.save(makeTrip(id: sid), bypassMinimumDistance: true, notifySyncHooks: false)

        let hooksA = outbox.makeCloudDeletionTransactionHooks(bindingState: binding)
        let ctxA = TripDeleteTransactionContext(
            sessionId: sid,
            scopeId: scopeA,
            bindingStatus: .bound(scopeId: scopeA),
            bindingEpoch: binding.currentEpoch(),
            transactionId: "tx1"
        )
        try hooksA.prepare(ctxA)
        try outbox.recordPendingSave(sessionId: sid, scopeId: scopeA)
        let saveURL = pendingSaveURL(outbox: outbox, sessionId: sid, scopeId: scopeA)

        // (a) Anonymous releaseActive MUST NOT consume named Holder A's token
        outbox.releaseActivePreparedTransaction(sessionId: sid, scopeId: scopeA, transactionId: "tx1")
        let recAfterAnonRelease = try outbox.reconcilePreparedDeletions(scopeId: scopeA, localStore: store)
        XCTAssertTrue(recAfterAnonRelease.rolledBack.isEmpty, "P1-03 Mixed (a): Anonymous releaseActive MUST NOT consume named token")

        // (b) Anonymous rollback MUST NOT delete named Holder A's PREPARING file or consume its token
        let rolledByAnon = try outbox.rollbackPreparedDeletion(sessionId: sid, scopeId: scopeA, transactionId: "tx1")
        XCTAssertFalse(rolledByAnon, "P1-03 Mixed (b): Anonymous rollback MUST return false when named holder is active")
        XCTAssertTrue(FileManager.default.fileExists(atPath: pendingDeletionURL(outbox: outbox, sessionId: sid, scopeId: scopeA).path))

        // (c) Anonymous commit with anonymousCount == 0 while named holder protects PREPARING(tx1) MUST be rejected
        let committedByAnon = try outbox.commitPendingDeletion(sessionId: sid, scopeId: scopeA, transactionId: "tx1")
        XCTAssertFalse(committedByAnon, "P1-03 Mixed (c): Unleased anonymous commit MUST NOT hijack named holder's PREPARING transaction")
        let jsonStillPreparing = try readPendingDeletionJSON(outbox: outbox, sessionId: sid, scopeId: scopeA)
        XCTAssertEqual(jsonStillPreparing["phase"] as? String, "preparing")
        XCTAssertTrue(FileManager.default.fileExists(atPath: saveURL.path), "P1-03 Mixed (c): Rejected anonymous commit MUST preserve SyncPendingSaves")

        // (d) Mixed holders: 1 anonymous prepare + 1 named holder -> anonymous rollback only releases anonymousCount, preserves file
        try outbox.preparePendingDeletion(sessionId: sid, scopeId: scopeA, transactionId: "tx1")
        let rolledMixed = try outbox.rollbackPreparedDeletion(sessionId: sid, scopeId: scopeA, transactionId: "tx1")
        XCTAssertFalse(rolledMixed, "P1-03 Mixed (d): Anonymous rollback in mixed mode MUST NOT delete shared file while named holder active")
        XCTAssertTrue(FileManager.default.fileExists(atPath: pendingDeletionURL(outbox: outbox, sessionId: sid, scopeId: scopeA).path))

        // Named Holder A still active; releasing A brings total active to 0
        let recStillHeld = try outbox.reconcilePreparedDeletions(scopeId: scopeA, localStore: store)
        XCTAssertTrue(recStillHeld.rolledBack.isEmpty)
        hooksA.releaseActive?(ctxA)
        let recDone = try outbox.reconcilePreparedDeletions(scopeId: scopeA, localStore: store)
        XCTAssertEqual(recDone.rolledBack, [sid])
    }

    // =========================================================================
    // MARK: - 22. Phase 1.2 P1-03: Duplicate Commit Side-Effect Isolation
    //         (onCommitted == 1, Post-Commit PendingSave Preserved) & Cross-Hooks
    // =========================================================================

    func testR8_22_P1_03_DuplicateCommitAndCrossHooksIsolation() throws {
        let localDir = try makeTempDir("R8_22_P1_03_DupCommitCrossHooks")
        defer { try? FileManager.default.removeItem(at: localDir) }

        final class CounterBox: @unchecked Sendable {
            private let lock = NSLock()
            private var value = 0
            func increment() { lock.withLock { value += 1 } }
            func get() -> Int { lock.withLock { value } }
        }

        // Subcase A: Duplicate commit MUST NOT re-fire onCommitted, MUST NOT delete post-commit pendingSave,
        // and MUST NOT erode another holder's lease.
        do {
            let outbox = TripSyncOutboxStore(storageDirectory: localDir)
            let binding = TripCloudBindingState(initialScopeId: "scope-r8-22-a")
            let scopeA = "scope-r8-22-a"
            let sid = "trip-r8-22-a"

            let onCommittedCount = CounterBox()
            let hooks = outbox.makeCloudDeletionTransactionHooks(bindingState: binding) { _, _ in
                onCommittedCount.increment()
            }
            let ctxA = TripDeleteTransactionContext(
                sessionId: sid,
                scopeId: scopeA,
                bindingStatus: .bound(scopeId: scopeA),
                bindingEpoch: binding.currentEpoch(),
                transactionId: "tx1"
            )
            let ctxB = TripDeleteTransactionContext(
                sessionId: sid,
                scopeId: scopeA,
                bindingStatus: .bound(scopeId: scopeA),
                bindingEpoch: binding.currentEpoch(),
                transactionId: "tx1"
            )
            try hooks.prepare(ctxA)
            try hooks.prepare(ctxB)

            // First commit transitions .preparing -> .committed
            try hooks.commit(ctxB)
            XCTAssertEqual(onCommittedCount.get(), 1, "P1-03 DupCommit: First commit must fire onCommitted once")

            // Create a NEW pending save AFTER first commit
            try outbox.recordPendingSave(sessionId: sid, scopeId: scopeA)
            let postCommitSaveURL = pendingSaveURL(outbox: outbox, sessionId: sid, scopeId: scopeA)
            let postCommitSaveBytes = try Data(contentsOf: postCommitSaveURL)

            // Duplicate commit of ctxB -> idempotent success, ZERO side effects
            try hooks.commit(ctxB)
            XCTAssertEqual(onCommittedCount.get(), 1, "P1-03 DupCommit: Duplicate commit MUST NOT fire onCommitted again")
            XCTAssertTrue(
                FileManager.default.fileExists(atPath: postCommitSaveURL.path),
                "P1-03 DupCommit: Duplicate commit MUST NOT delete SyncPendingSaves created after first commit"
            )
            XCTAssertEqual(try Data(contentsOf: postCommitSaveURL), postCommitSaveBytes)

            // Holder A's rollback against already-committed file must not delete .committed and cleanly retires A
            hooks.rollback(ctxA)
            let json = try readPendingDeletionJSON(outbox: outbox, sessionId: sid, scopeId: scopeA)
            XCTAssertEqual(json["phase"] as? String, "committed")
        }

        // Subcase B: Retired/unowned context calling commit while disk is still PREPARING(tx1) MUST be rejected
        do {
            let outbox = TripSyncOutboxStore(storageDirectory: localDir)
            let binding = TripCloudBindingState(initialScopeId: "scope-r8-22-b")
            let scopeB = "scope-r8-22-b"
            let sid = "trip-r8-22-b"
            let hooks = outbox.makeCloudDeletionTransactionHooks(bindingState: binding)

            let ctxA = TripDeleteTransactionContext(
                sessionId: sid,
                scopeId: scopeB,
                bindingStatus: .bound(scopeId: scopeB),
                bindingEpoch: binding.currentEpoch(),
                transactionId: "tx1"
            )
            let ctxB = TripDeleteTransactionContext(
                sessionId: sid,
                scopeId: scopeB,
                bindingStatus: .bound(scopeId: scopeB),
                bindingEpoch: binding.currentEpoch(),
                transactionId: "tx1"
            )
            try hooks.prepare(ctxA)
            try hooks.prepare(ctxB)
            hooks.releaseActive?(ctxB)

            // ctxB is now retired -> attempting commit MUST throw/reject and keep disk in PREPARING
            XCTAssertThrowsError(try hooks.commit(ctxB), "P1-03: Retired context MUST NOT commit PREPARING transaction")
            let json = try readPendingDeletionJSON(outbox: outbox, sessionId: sid, scopeId: scopeB)
            XCTAssertEqual(json["phase"] as? String, "preparing")
        }

        // Subcase C: Cross-Hooks instances sharing the same outbox (even if accidentally given the same ctx copy)
        do {
            let store = TripRecorderStore(storageDirectory: localDir)
            let outbox = TripSyncOutboxStore(storageDirectory: localDir)
            let binding = TripCloudBindingState(initialScopeId: "scope-r8-22-c")
            let scopeC = "scope-r8-22-c"
            let sid = "trip-r8-22-c"
            _ = try store.save(makeTrip(id: sid), bypassMinimumDistance: true, notifySyncHooks: false)

            let hooksA = outbox.makeCloudDeletionTransactionHooks(bindingState: binding)
            let hooksB = outbox.makeCloudDeletionTransactionHooks(bindingState: binding)
            let sharedCtxCopy = TripDeleteTransactionContext(
                sessionId: sid,
                scopeId: scopeC,
                bindingStatus: .bound(scopeId: scopeC),
                bindingEpoch: binding.currentEpoch(),
                transactionId: "tx1"
            )
            try hooksA.prepare(sharedCtxCopy)
            try hooksB.prepare(sharedCtxCopy)

            // hooksB exhausts its lease + rolls back -> MUST NOT affect hooksA or delete disk PREPARING(tx1)
            hooksB.releaseActive?(sharedCtxCopy)
            hooksB.releaseActive?(sharedCtxCopy)
            hooksB.rollback(sharedCtxCopy)

            XCTAssertTrue(
                FileManager.default.fileExists(atPath: pendingDeletionURL(outbox: outbox, sessionId: sid, scopeId: scopeC).path),
                "P1-03 CrossHooks: hooksB cleanup MUST NOT delete hooksA's PREPARING file"
            )
            let recHeld = try outbox.reconcilePreparedDeletions(scopeId: scopeC, localStore: store)
            XCTAssertTrue(recHeld.rolledBack.isEmpty, "P1-03 CrossHooks: hooksA's lease must remain active")

            // Once hooksA releases its own lease, reconcile rolls back cleanly
            hooksA.releaseActive?(sharedCtxCopy)
            let recDone = try outbox.reconcilePreparedDeletions(scopeId: scopeC, localStore: store)
            XCTAssertEqual(recDone.rolledBack, [sid], "P1-03 CrossHooks: releasing hooksA must bring active holders cleanly to 0")
        }
    }

    // =========================================================================
    // MARK: - 23. Phase 1.3 P1-01 (Scenario A): Delayed Co-Holder Commit After
    //         Real drainOutbox Must Be Idempotent With Zero Side Effects
    // =========================================================================

    func testR8_23_P1_01_DelayedCoHolderCommitAfterDrainOutbox_IsIdempotentWithZeroSideEffects() throws {
        let localDir = try makeTempDir("R8_23_Local")
        let remoteDir = try makeTempDir("R8_23_Remote")
        defer {
            try? FileManager.default.removeItem(at: localDir)
            try? FileManager.default.removeItem(at: remoteDir)
        }

        final class CounterBox: @unchecked Sendable {
            private let lock = NSLock()
            private var value = 0
            func increment() { lock.withLock { value += 1 } }
            func get() -> Int { lock.withLock { value } }
        }

        let localStore = TripRecorderStore(storageDirectory: localDir)
        let outbox = TripSyncOutboxStore(storageDirectory: localDir)
        let scope = "scope-r8-23"
        let sid = "trip-r8-23"
        let binding = TripCloudBindingState(initialScopeId: scope)

        let onCommittedCount = CounterBox()
        let hooks = outbox.makeCloudDeletionTransactionHooks(bindingState: binding) { _, _ in
            onCommittedCount.increment()
        }

        let ctxA = TripDeleteTransactionContext(
            sessionId: sid,
            scopeId: scope,
            bindingStatus: .bound(scopeId: scope),
            bindingEpoch: binding.currentEpoch(),
            transactionId: "tx1"
        )
        let ctxB = TripDeleteTransactionContext(
            sessionId: sid,
            scopeId: scope,
            bindingStatus: .bound(scopeId: scope),
            bindingEpoch: binding.currentEpoch(),
            transactionId: "tx1"
        )

        // Prepare both holders for same tx1, then commit B
        try hooks.prepare(ctxA)
        try hooks.prepare(ctxB)
        try hooks.commit(ctxB)
        XCTAssertEqual(onCommittedCount.get(), 1, "Scenario A: first commit(B) must fire onCommitted once")

        // Real drainOutbox clears committed pending deletion
        let drain1 = TripFolderSyncEngine.drainOutbox(
            localStore: localStore,
            folderURL: remoteDir,
            outboxStore: outbox,
            syncScopeId: scope
        )
        XCTAssertEqual(drain1.deletedRemoteCount, 1, "Scenario A: first drainOutbox must delete remote once")
        XCTAssertEqual(drain1.failedCount, 0)
        if case .loaded(let pendingAfterDrain1) = outbox.pendingDeletionsOutcome(scopeId: scope) {
            XCTAssertTrue(pendingAfterDrain1.isEmpty, "Scenario A: pendingDeletions must be empty after drainOutbox")
        } else {
            XCTFail("Scenario A: expected readable pendingDeletions after drainOutbox")
        }

        // Queue a new pendingSave after drainOutbox
        try outbox.recordPendingSave(sessionId: sid, scopeId: scope)
        let saveURL = pendingSaveURL(outbox: outbox, sessionId: sid, scopeId: scope)
        XCTAssertTrue(FileManager.default.fileExists(atPath: saveURL.path), "Scenario A: new pendingSave must exist")
        let expectedSaveBytes = try Data(contentsOf: saveURL)

        // Delayed commit by co-holder A MUST be idempotent with zero side effects
        try hooks.commit(ctxA)

        XCTAssertEqual(onCommittedCount.get(), 1, "Scenario A: delayed commit(A) MUST NOT fire onCommitted a second time")
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: saveURL.path),
            "Scenario A: delayed commit(A) MUST NOT delete new pendingSave"
        )
        XCTAssertEqual(
            try Data(contentsOf: saveURL),
            expectedSaveBytes,
            "Scenario A: new pendingSave raw bytes must remain intact"
        )
        if case .loaded(let pendingAfterCommitA) = outbox.pendingDeletionsOutcome(scopeId: scope) {
            XCTAssertTrue(pendingAfterCommitA.isEmpty, "Scenario A: pendingDeletions must remain empty after delayed commit(A)")
        } else {
            XCTFail("Scenario A: expected readable pendingDeletions after delayed commit(A)")
        }
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: pendingDeletionURL(outbox: outbox, sessionId: sid, scopeId: scope).path),
            "Scenario A: delayed commit(A) MUST NOT recreate pending deletion file"
        )

        // Second real drainOutbox MUST NOT delete remotely again
        let drain2 = TripFolderSyncEngine.drainOutbox(
            localStore: localStore,
            folderURL: remoteDir,
            outboxStore: outbox,
            syncScopeId: scope
        )
        XCTAssertEqual(drain2.deletedRemoteCount, 0, "Scenario A: second drainOutbox MUST have deletedRemoteCount == 0")
        XCTAssertEqual(drain2.failedCount, 0)
    }

    // =========================================================================
    // MARK: - 24. Phase 1.3 P1-01 (Scenario B): Superseded Old Tx Delayed Commit
    //         After Real drainOutbox Must Be Rejected Without Resurrection
    // =========================================================================

    func testR8_24_P1_01_SupersededTxDelayedCommitAfterDrainOutbox_RejectedWithoutResurrection() throws {
        let localDir = try makeTempDir("R8_24_Local")
        let remoteDir = try makeTempDir("R8_24_Remote")
        defer {
            try? FileManager.default.removeItem(at: localDir)
            try? FileManager.default.removeItem(at: remoteDir)
        }

        final class CounterBox: @unchecked Sendable {
            private let lock = NSLock()
            private var value = 0
            func increment() { lock.withLock { value += 1 } }
            func get() -> Int { lock.withLock { value } }
        }

        let localStore = TripRecorderStore(storageDirectory: localDir)
        let outbox = TripSyncOutboxStore(storageDirectory: localDir)
        let scope = "scope-r8-24"
        let sid = "trip-r8-24"
        let binding = TripCloudBindingState(initialScopeId: scope)

        let onCommittedCount = CounterBox()
        let hooks = outbox.makeCloudDeletionTransactionHooks(bindingState: binding) { _, _ in
            onCommittedCount.increment()
        }

        let ctxA = TripDeleteTransactionContext(
            sessionId: sid,
            scopeId: scope,
            bindingStatus: .bound(scopeId: scope),
            bindingEpoch: binding.currentEpoch(),
            transactionId: "tx1"
        )
        let ctxB = TripDeleteTransactionContext(
            sessionId: sid,
            scopeId: scope,
            bindingStatus: .bound(scopeId: scope),
            bindingEpoch: binding.currentEpoch(),
            transactionId: "tx2"
        )

        // A prepares tx1; B supersedes with tx2 (no local Deleted/<sid>.deleted marker), then commits tx2
        try hooks.prepare(ctxA)
        try hooks.prepare(ctxB)
        try hooks.commit(ctxB)
        XCTAssertEqual(onCommittedCount.get(), 1, "Scenario B: commit(B, tx2) must fire onCommitted once")

        // Real drainOutbox drains tx2 and clears pending deletion
        let drain1 = TripFolderSyncEngine.drainOutbox(
            localStore: localStore,
            folderURL: remoteDir,
            outboxStore: outbox,
            syncScopeId: scope
        )
        XCTAssertEqual(drain1.deletedRemoteCount, 1, "Scenario B: first drainOutbox must delete remote once")
        XCTAssertEqual(drain1.failedCount, 0)
        if case .loaded(let pendingAfterDrain1) = outbox.pendingDeletionsOutcome(scopeId: scope) {
            XCTAssertTrue(pendingAfterDrain1.isEmpty, "Scenario B: pendingDeletions must be empty after drainOutbox")
        } else {
            XCTFail("Scenario B: expected readable pendingDeletions after drainOutbox")
        }

        // Queue a new pendingSave after drainOutbox
        try outbox.recordPendingSave(sessionId: sid, scopeId: scope)
        let saveURL = pendingSaveURL(outbox: outbox, sessionId: sid, scopeId: scope)
        XCTAssertTrue(FileManager.default.fileExists(atPath: saveURL.path), "Scenario B: new pendingSave must exist")
        let expectedSaveBytes = try Data(contentsOf: saveURL)

        // Superseded tx1 delayed commit MUST be rejected and produce ZERO side effects
        XCTAssertThrowsError(
            try hooks.commit(ctxA),
            "Scenario B: superseded tx1 delayed commit after drainOutbox MUST be rejected"
        )

        XCTAssertEqual(onCommittedCount.get(), 1, "Scenario B: superseded commit(A) MUST NOT fire onCommitted again")
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: saveURL.path),
            "Scenario B: superseded commit(A) MUST NOT delete new pendingSave"
        )
        XCTAssertEqual(
            try Data(contentsOf: saveURL),
            expectedSaveBytes,
            "Scenario B: new pendingSave raw bytes must remain intact"
        )
        if case .loaded(let pendingAfterCommitA) = outbox.pendingDeletionsOutcome(scopeId: scope) {
            XCTAssertTrue(pendingAfterCommitA.isEmpty, "Scenario B: pendingDeletions must remain empty")
        } else {
            XCTFail("Scenario B: expected readable pendingDeletions after rejected commit(A)")
        }
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: pendingDeletionURL(outbox: outbox, sessionId: sid, scopeId: scope).path),
            "Scenario B: superseded commit(A) MUST NOT resurrect pending deletion file"
        )

        // Second real drainOutbox MUST NOT delete remotely again
        let drain2 = TripFolderSyncEngine.drainOutbox(
            localStore: localStore,
            folderURL: remoteDir,
            outboxStore: outbox,
            syncScopeId: scope
        )
        XCTAssertEqual(drain2.deletedRemoteCount, 0, "Scenario B: second drainOutbox MUST have deletedRemoteCount == 0")
        XCTAssertEqual(drain2.failedCount, 0)
    }

    // =========================================================================
    // MARK: - 25. Phase 1.3 P1-01: Concurrent clearPendingDeletion During
    //         Real drainOutbox Must Preserve Newer tx2 File And Active Lease
    // =========================================================================

    func testR8_25_P1_01_ConcurrentClearPendingDeletionDuringDrainOutbox_PreservesNewerTx2AndLease() throws {
        let localDir = try makeTempDir("R8_25_Local")
        let remoteDir = try makeTempDir("R8_25_Remote")
        defer {
            try? FileManager.default.removeItem(at: localDir)
            try? FileManager.default.removeItem(at: remoteDir)
        }

        final class CounterBox: @unchecked Sendable {
            private let lock = NSLock()
            private var value = 0
            func increment() { lock.withLock { value += 1 } }
            func get() -> Int { lock.withLock { value } }
        }

        // Subcase A: Concurrent prepare(tx2) arrives while drainOutbox is pushing tx1 deletion remotely
        do {
            let localStore = TripRecorderStore(storageDirectory: localDir)
            let outbox = TripSyncOutboxStore(storageDirectory: localDir)
            let scope = "scope-r8-25-a"
            let sid = "trip-r8-25-a"
            _ = try localStore.save(makeTrip(id: sid), bypassMinimumDistance: true, notifySyncHooks: false)
            let binding = TripCloudBindingState(initialScopeId: scope)

            let onCommittedCount = CounterBox()
            let hooks = outbox.makeCloudDeletionTransactionHooks(bindingState: binding) { _, _ in
                onCommittedCount.increment()
            }

            let ctx1 = TripDeleteTransactionContext(
                sessionId: sid,
                scopeId: scope,
                bindingStatus: .bound(scopeId: scope),
                bindingEpoch: binding.currentEpoch(),
                transactionId: "tx1"
            )
            let ctx2 = TripDeleteTransactionContext(
                sessionId: sid,
                scopeId: scope,
                bindingStatus: .bound(scopeId: scope),
                bindingEpoch: binding.currentEpoch(),
                transactionId: "tx2"
            )

            try hooks.prepare(ctx1)
            try hooks.commit(ctx1)
            XCTAssertEqual(onCommittedCount.get(), 1)

            // Inject deterministic concurrency during remote pushDeletion writeAtomic (before outbox.clearPendingDeletion)
            let remoteFS = HookedFileSystem()
            let injected = CounterBox()
            let pendingURL = pendingDeletionURL(outbox: outbox, sessionId: sid, scopeId: scope)
            remoteFS.failWriteAtomic = { url in
                if url.pathExtension == "deleted", injected.get() == 0 {
                    injected.increment()
                    // Simulate tx1 pending file replaced by a newer concurrent tx2 prepare before drain clears tx1
                    try? FileManager.default.removeItem(at: pendingURL)
                    try? hooks.prepare(ctx2)
                }
                return nil
            }

            let drain1 = TripFolderSyncEngine.drainOutbox(
                localStore: localStore,
                folderURL: remoteDir,
                remoteFileSystem: remoteFS,
                outboxStore: outbox,
                syncScopeId: scope
            )
            XCTAssertEqual(drain1.deletedRemoteCount, 1, "R8-25A: drainOutbox must complete tx1 remote deletion")
            XCTAssertEqual(injected.get(), 1, "R8-25A: concurrent tx2 prepare hook must have fired")

            // drainOutbox's clearPendingDeletion for tx1 MUST NOT delete newer tx2's .preparing file or break its lease
            XCTAssertTrue(
                FileManager.default.fileExists(atPath: pendingURL.path),
                "R8-25A: drainOutbox clear for tx1 MUST NOT delete newer tx2 pending deletion file"
            )
            let jsonAfterDrain = try readPendingDeletionJSON(outbox: outbox, sessionId: sid, scopeId: scope)
            XCTAssertEqual(jsonAfterDrain["phase"] as? String, "preparing")
            XCTAssertEqual(jsonAfterDrain["transactionId"] as? String, "tx2")

            // tx2 active lease MUST remain intact (reconcile must not roll back live tx2)
            let rec = try outbox.reconcilePreparedDeletions(scopeId: scope, localStore: localStore)
            XCTAssertTrue(rec.rolledBack.isEmpty, "R8-25A: tx2 active lease must remain intact after tx1 drain clear")

            // tx2 must still be able to commit cleanly
            try hooks.commit(ctx2)
            XCTAssertEqual(onCommittedCount.get(), 2, "R8-25A: subsequent commit(tx2) must succeed")
            let jsonCommitted = try readPendingDeletionJSON(outbox: outbox, sessionId: sid, scopeId: scope)
            XCTAssertEqual(jsonCommitted["phase"] as? String, "committed")
            XCTAssertEqual(jsonCommitted["transactionId"] as? String, "tx2")
        }

        // Subcase B: Concurrent prepare(tx2) + commit(tx2) completes while drainOutbox is pushing tx1 deletion remotely
        do {
            let localStore = TripRecorderStore(storageDirectory: localDir)
            let outbox = TripSyncOutboxStore(storageDirectory: localDir)
            let scope = "scope-r8-25-b"
            let sid = "trip-r8-25-b"
            let binding = TripCloudBindingState(initialScopeId: scope)

            let onCommittedCount = CounterBox()
            let hooks = outbox.makeCloudDeletionTransactionHooks(bindingState: binding) { _, _ in
                onCommittedCount.increment()
            }

            let ctx1 = TripDeleteTransactionContext(
                sessionId: sid,
                scopeId: scope,
                bindingStatus: .bound(scopeId: scope),
                bindingEpoch: binding.currentEpoch(),
                transactionId: "tx1"
            )
            let ctx2 = TripDeleteTransactionContext(
                sessionId: sid,
                scopeId: scope,
                bindingStatus: .bound(scopeId: scope),
                bindingEpoch: binding.currentEpoch(),
                transactionId: "tx2"
            )

            try hooks.prepare(ctx1)
            try hooks.commit(ctx1)

            let remoteFS = HookedFileSystem()
            let injected = CounterBox()
            let pendingURL = pendingDeletionURL(outbox: outbox, sessionId: sid, scopeId: scope)
            remoteFS.failWriteAtomic = { url in
                if url.pathExtension == "deleted", injected.get() == 0 {
                    injected.increment()
                    try? FileManager.default.removeItem(at: pendingURL)
                    try? hooks.prepare(ctx2)
                    try? hooks.commit(ctx2)
                }
                return nil
            }

            let drain1 = TripFolderSyncEngine.drainOutbox(
                localStore: localStore,
                folderURL: remoteDir,
                remoteFileSystem: remoteFS,
                outboxStore: outbox,
                syncScopeId: scope
            )
            XCTAssertEqual(drain1.deletedRemoteCount, 1)
            XCTAssertEqual(injected.get(), 1)
            XCTAssertEqual(onCommittedCount.get(), 2)

            // drainOutbox's clear for tx1 MUST NOT wipe out newer committed tx2
            XCTAssertTrue(
                FileManager.default.fileExists(atPath: pendingURL.path),
                "R8-25B: drainOutbox clear for tx1 MUST NOT delete newer committed tx2"
            )
            let jsonAfterDrain = try readPendingDeletionJSON(outbox: outbox, sessionId: sid, scopeId: scope)
            XCTAssertEqual(jsonAfterDrain["phase"] as? String, "committed")
            XCTAssertEqual(jsonAfterDrain["transactionId"] as? String, "tx2")
        }
    }

    // =========================================================================
    // MARK: - 26. Phase 1.3 P1-01: Anonymous Explicit transactionId Commit
    //         After Real drainOutbox Must Never Resurrect Deletion
    // =========================================================================

    func testR8_26_P1_01_AnonymousExplicitTransactionIdCommitAfterDrainOutbox_DoesNotResurrect() throws {
        let localDir = try makeTempDir("R8_26_Local")
        let remoteDir = try makeTempDir("R8_26_Remote")
        defer {
            try? FileManager.default.removeItem(at: localDir)
            try? FileManager.default.removeItem(at: remoteDir)
        }

        // Subcase A: prepare(tx1) -> prepare(tx2) [supersede] -> commit(tx2) -> drainOutbox -> recordPendingSave -> commit(tx1)
        do {
            let localStore = TripRecorderStore(storageDirectory: localDir)
            let outbox = TripSyncOutboxStore(storageDirectory: localDir)
            let scope = "scope-r8-26-a"
            let sid = "trip-r8-26-a"

            try outbox.preparePendingDeletion(sessionId: sid, scopeId: scope, transactionId: "tx1")
            try outbox.preparePendingDeletion(sessionId: sid, scopeId: scope, transactionId: "tx2")
            XCTAssertTrue(try outbox.commitPendingDeletion(sessionId: sid, scopeId: scope, transactionId: "tx2"))

            let drain1 = TripFolderSyncEngine.drainOutbox(
                localStore: localStore,
                folderURL: remoteDir,
                outboxStore: outbox,
                syncScopeId: scope
            )
            XCTAssertEqual(drain1.deletedRemoteCount, 1)
            XCTAssertEqual(drain1.failedCount, 0)

            try outbox.recordPendingSave(sessionId: sid, scopeId: scope)
            let saveURL = pendingSaveURL(outbox: outbox, sessionId: sid, scopeId: scope)
            let expectedSaveBytes = try Data(contentsOf: saveURL)

            let resurrected = try outbox.commitPendingDeletion(sessionId: sid, scopeId: scope, transactionId: "tx1")
            XCTAssertFalse(resurrected, "R8-26A: explicit tx1 commit after supersede + drainOutbox MUST be rejected")
            XCTAssertFalse(
                FileManager.default.fileExists(atPath: pendingDeletionURL(outbox: outbox, sessionId: sid, scopeId: scope).path),
                "R8-26A: MUST NOT recreate committed pending deletion file"
            )
            XCTAssertTrue(FileManager.default.fileExists(atPath: saveURL.path), "R8-26A: MUST preserve new pendingSave")
            XCTAssertEqual(try Data(contentsOf: saveURL), expectedSaveBytes)
            if case .loaded(let pending) = outbox.pendingDeletionsOutcome(scopeId: scope) {
                XCTAssertTrue(pending.isEmpty, "R8-26A: pendingDeletions must stay empty")
            } else {
                XCTFail("R8-26A: expected readable pendingDeletions")
            }

            let drain2 = TripFolderSyncEngine.drainOutbox(
                localStore: localStore,
                folderURL: remoteDir,
                outboxStore: outbox,
                syncScopeId: scope
            )
            XCTAssertEqual(drain2.deletedRemoteCount, 0, "R8-26A: second drainOutbox must have deletedRemoteCount == 0")
            XCTAssertEqual(drain2.failedCount, 0)
        }

        // Subcase B: prepare(tx1) -> commit(tx1) -> drainOutbox -> recordPendingSave -> commit(tx1)
        do {
            let localStore = TripRecorderStore(storageDirectory: localDir)
            let outbox = TripSyncOutboxStore(storageDirectory: localDir)
            let scope = "scope-r8-26-b"
            let sid = "trip-r8-26-b"

            try outbox.preparePendingDeletion(sessionId: sid, scopeId: scope, transactionId: "tx1")
            XCTAssertTrue(try outbox.commitPendingDeletion(sessionId: sid, scopeId: scope, transactionId: "tx1"))

            let drain1 = TripFolderSyncEngine.drainOutbox(
                localStore: localStore,
                folderURL: remoteDir,
                outboxStore: outbox,
                syncScopeId: scope
            )
            XCTAssertEqual(drain1.deletedRemoteCount, 1)
            XCTAssertEqual(drain1.failedCount, 0)

            try outbox.recordPendingSave(sessionId: sid, scopeId: scope)
            let saveURL = pendingSaveURL(outbox: outbox, sessionId: sid, scopeId: scope)
            let expectedSaveBytes = try Data(contentsOf: saveURL)

            let resurrected = try outbox.commitPendingDeletion(sessionId: sid, scopeId: scope, transactionId: "tx1")
            XCTAssertFalse(resurrected, "R8-26B: explicit tx1 commit after commit + drainOutbox MUST be rejected")
            XCTAssertFalse(
                FileManager.default.fileExists(atPath: pendingDeletionURL(outbox: outbox, sessionId: sid, scopeId: scope).path),
                "R8-26B: MUST NOT recreate committed pending deletion file"
            )
            XCTAssertTrue(FileManager.default.fileExists(atPath: saveURL.path), "R8-26B: MUST preserve new pendingSave")
            XCTAssertEqual(try Data(contentsOf: saveURL), expectedSaveBytes)
            if case .loaded(let pending) = outbox.pendingDeletionsOutcome(scopeId: scope) {
                XCTAssertTrue(pending.isEmpty, "R8-26B: pendingDeletions must stay empty")
            } else {
                XCTFail("R8-26B: expected readable pendingDeletions")
            }

            let drain2 = TripFolderSyncEngine.drainOutbox(
                localStore: localStore,
                folderURL: remoteDir,
                outboxStore: outbox,
                syncScopeId: scope
            )
            XCTAssertEqual(drain2.deletedRemoteCount, 0, "R8-26B: second drainOutbox must have deletedRemoteCount == 0")
            XCTAssertEqual(drain2.failedCount, 0)
        }
    }

    // =========================================================================
    // MARK: - 27. Phase 1.3 P1-01: Write EIO On Commit Must Not Prematurely
    //         Finalize Lease/Receipt; Retry Succeeds & Drains Cleanly
    // =========================================================================

    func testR8_27_P1_01_CommitWriteEIO_DoesNotPrematurelyFinalizeLeaseOrReceipt_RetrySucceeds() throws {
        let localDir = try makeTempDir("R8_27_Local")
        let remoteDir = try makeTempDir("R8_27_Remote")
        defer {
            try? FileManager.default.removeItem(at: localDir)
            try? FileManager.default.removeItem(at: remoteDir)
        }

        final class CounterBox: @unchecked Sendable {
            private let lock = NSLock()
            private var value = 0
            func increment() { lock.withLock { value += 1 } }
            func get() -> Int { lock.withLock { value } }
        }

        let localFS = HookedFileSystem()
        let localStore = TripRecorderStore(storageDirectory: localDir)
        let outbox = TripSyncOutboxStore(storageDirectory: localDir, fileSystem: localFS)
        let scope = "scope-r8-27"
        let sid = "trip-r8-27"
        _ = try localStore.save(makeTrip(id: sid), bypassMinimumDistance: true, notifySyncHooks: false)
        let binding = TripCloudBindingState(initialScopeId: scope)

        let onCommittedCount = CounterBox()
        let hooks = outbox.makeCloudDeletionTransactionHooks(bindingState: binding) { _, _ in
            onCommittedCount.increment()
        }

        let ctxA = TripDeleteTransactionContext(
            sessionId: sid,
            scopeId: scope,
            bindingStatus: .bound(scopeId: scope),
            bindingEpoch: binding.currentEpoch(),
            transactionId: "tx1"
        )
        let ctxB = TripDeleteTransactionContext(
            sessionId: sid,
            scopeId: scope,
            bindingStatus: .bound(scopeId: scope),
            bindingEpoch: binding.currentEpoch(),
            transactionId: "tx1"
        )

        try hooks.prepare(ctxA)
        try hooks.prepare(ctxB)

        // Inject EIO on writeAtomic for pending deletion file during first commit
        localFS.failWriteAtomic = { url in
            if url.pathExtension == TripSyncOutboxStore.pendingDeletionExtension {
                return NSError(domain: NSPOSIXErrorDomain, code: Int(EIO))
            }
            return nil
        }

        XCTAssertThrowsError(try hooks.commit(ctxB), "R8-27: commit must throw when writeAtomic fails with EIO")
        XCTAssertEqual(onCommittedCount.get(), 0, "R8-27: EIO commit failure MUST NOT fire onCommitted")

        // Disk record must remain PREPARING(tx1) and active leases must NOT be finalized
        let jsonAfterEIO = try readPendingDeletionJSON(outbox: outbox, sessionId: sid, scopeId: scope)
        XCTAssertEqual(jsonAfterEIO["phase"] as? String, "preparing")
        XCTAssertEqual(jsonAfterEIO["transactionId"] as? String, "tx1")
        let recAfterEIO = try outbox.reconcilePreparedDeletions(scopeId: scope, localStore: localStore)
        XCTAssertTrue(recAfterEIO.rolledBack.isEmpty, "R8-27: active leases must remain intact after commit write EIO")

        // Clear EIO fault -> retrying commit(ctxB) must succeed and fire onCommitted once
        localFS.failWriteAtomic = nil
        try hooks.commit(ctxB)
        XCTAssertEqual(onCommittedCount.get(), 1, "R8-27: retry commit(B) after clearing EIO must fire onCommitted once")

        let jsonCommitted = try readPendingDeletionJSON(outbox: outbox, sessionId: sid, scopeId: scope)
        XCTAssertEqual(jsonCommitted["phase"] as? String, "committed")
        XCTAssertEqual(jsonCommitted["transactionId"] as? String, "tx1")

        // Real drainOutbox deletes remote once
        let drain1 = TripFolderSyncEngine.drainOutbox(
            localStore: localStore,
            folderURL: remoteDir,
            outboxStore: outbox,
            syncScopeId: scope
        )
        XCTAssertEqual(drain1.deletedRemoteCount, 1, "R8-27: drainOutbox after recovered commit must delete remote once")
        XCTAssertEqual(drain1.failedCount, 0)

        // Delayed co-holder A commit after drain must be idempotent (no double-fire, no resurrection)
        try hooks.commit(ctxA)
        XCTAssertEqual(onCommittedCount.get(), 1, "R8-27: co-holder A delayed commit after drain must not re-fire onCommitted")
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: pendingDeletionURL(outbox: outbox, sessionId: sid, scopeId: scope).path),
            "R8-27: co-holder A delayed commit after drain must not recreate pending deletion"
        )
    }

    // =========================================================================
    // MARK: - 28. Phase 1.3 P1-01: Small-Capacity retiredLeaseTokens Eviction
    //         Must Still Block Stale Context ABA (prepare/commit/rollback/release)
    // =========================================================================

    func testR8_28_P1_01_RetiredLeaseTokensEviction_StillBlocksStaleContextABA() throws {
        let localDir = try makeTempDir("R8_28_Local")
        defer { try? FileManager.default.removeItem(at: localDir) }

        final class CounterBox: @unchecked Sendable {
            private let lock = NSLock()
            private var value = 0
            func increment() { lock.withLock { value += 1 } }
            func get() -> Int { lock.withLock { value } }
        }

        let localStore = TripRecorderStore(storageDirectory: localDir)
        let outbox = TripSyncOutboxStore(
            storageDirectory: localDir,
            maxRetiredLeaseTokens: 2,
            maxCommittedLeaseReceipts: 2
        )
        let scope = "scope-r8-28"
        let sid = "trip-r8-28"
        _ = try localStore.save(makeTrip(id: sid), bypassMinimumDistance: true, notifySyncHooks: false)
        let binding = TripCloudBindingState(initialScopeId: scope)

        let onCommittedCount = CounterBox()
        let hooks = outbox.makeCloudDeletionTransactionHooks(bindingState: binding) { _, _ in
            onCommittedCount.increment()
        }

        // 1. Prepare and terminate oldCtx (via rollback)
        let oldCtx = TripDeleteTransactionContext(
            sessionId: sid,
            scopeId: scope,
            bindingStatus: .bound(scopeId: scope),
            bindingEpoch: binding.currentEpoch(),
            transactionId: "tx-old"
        )
        try hooks.prepare(oldCtx)
        hooks.rollback(oldCtx)

        // 2. Evict oldCtx's token from retiredLeaseTokens (capacity == 2) using 4 subsequent retirements
        for i in 1...4 {
            let evictCtx = TripDeleteTransactionContext(
                sessionId: "trip-r8-28-evict-\(i)",
                scopeId: scope,
                bindingStatus: .bound(scopeId: scope),
                bindingEpoch: binding.currentEpoch(),
                transactionId: "tx-evict-\(i)"
            )
            try hooks.prepare(evictCtx)
            hooks.rollback(evictCtx)
        }

        // 3. Start a live new transaction newCtx on the same (scope, sid)
        let newCtx = TripDeleteTransactionContext(
            sessionId: sid,
            scopeId: scope,
            bindingStatus: .bound(scopeId: scope),
            bindingEpoch: binding.currentEpoch(),
            transactionId: "tx-new"
        )
        try hooks.prepare(newCtx)

        // 4. Even after retiredLeaseTokens eviction, oldCtx MUST NOT re-activate or disrupt newCtx
        XCTAssertThrowsError(
            try hooks.prepare(oldCtx),
            "R8-28: terminated oldCtx MUST be blocked from re-prepare even after retiredLeaseTokens eviction"
        )
        XCTAssertThrowsError(
            try hooks.commit(oldCtx),
            "R8-28: terminated oldCtx MUST be rejected on commit"
        )
        hooks.rollback(oldCtx)
        hooks.releaseActive?(oldCtx)

        // 5. Verify newCtx's disk state and active lease remain completely intact
        let jsonPreparing = try readPendingDeletionJSON(outbox: outbox, sessionId: sid, scopeId: scope)
        XCTAssertEqual(jsonPreparing["phase"] as? String, "preparing")
        XCTAssertEqual(jsonPreparing["transactionId"] as? String, "tx-new")
        let rec = try outbox.reconcilePreparedDeletions(scopeId: scope, localStore: localStore)
        XCTAssertTrue(rec.rolledBack.isEmpty, "R8-28: newCtx active lease must remain intact")

        // 6. newCtx commits cleanly
        try hooks.commit(newCtx)
        XCTAssertEqual(onCommittedCount.get(), 1)
        let jsonCommitted = try readPendingDeletionJSON(outbox: outbox, sessionId: sid, scopeId: scope)
        XCTAssertEqual(jsonCommitted["phase"] as? String, "committed")
        XCTAssertEqual(jsonCommitted["transactionId"] as? String, "tx-new")
    }

    // =========================================================================
    // MARK: - 29. Phase 1.3 P1-01: Small-Capacity committedLeaseReceipts Eviction
    //         Must Safely Degrade To Reject Without Resurrection
    // =========================================================================

    func testR8_29_P1_01_CommittedLeaseReceiptsEviction_DegradesSafelyWithoutResurrection() throws {
        let localDir = try makeTempDir("R8_29_Local")
        let remoteDir = try makeTempDir("R8_29_Remote")
        defer {
            try? FileManager.default.removeItem(at: localDir)
            try? FileManager.default.removeItem(at: remoteDir)
        }

        final class CounterBox: @unchecked Sendable {
            private let lock = NSLock()
            private var value = 0
            func increment() { lock.withLock { value += 1 } }
            func get() -> Int { lock.withLock { value } }
        }

        let localStore = TripRecorderStore(storageDirectory: localDir)
        let outbox = TripSyncOutboxStore(
            storageDirectory: localDir,
            maxRetiredLeaseTokens: 16,
            maxCommittedLeaseReceipts: 2
        )
        let scope = "scope-r8-29"
        let sid = "trip-r8-29-target"
        let binding = TripCloudBindingState(initialScopeId: scope)

        let onCommittedCount = CounterBox()
        let hooks = outbox.makeCloudDeletionTransactionHooks(bindingState: binding) { _, _ in
            onCommittedCount.increment()
        }

        // 1. Two co-holders prepare tx1; holder B commits; real drainOutbox clears disk
        let ctxA = TripDeleteTransactionContext(
            sessionId: sid,
            scopeId: scope,
            bindingStatus: .bound(scopeId: scope),
            bindingEpoch: binding.currentEpoch(),
            transactionId: "tx1"
        )
        let ctxB = TripDeleteTransactionContext(
            sessionId: sid,
            scopeId: scope,
            bindingStatus: .bound(scopeId: scope),
            bindingEpoch: binding.currentEpoch(),
            transactionId: "tx1"
        )
        try hooks.prepare(ctxA)
        try hooks.prepare(ctxB)
        try hooks.commit(ctxB)
        XCTAssertEqual(onCommittedCount.get(), 1)

        let drain1 = TripFolderSyncEngine.drainOutbox(
            localStore: localStore,
            folderURL: remoteDir,
            outboxStore: outbox,
            syncScopeId: scope
        )
        XCTAssertEqual(drain1.deletedRemoteCount, 1)
        XCTAssertEqual(drain1.failedCount, 0)

        // 2. Evict ctxA's receipt from committedLeaseReceipts (capacity == 2) via 3 subsequent commits + drain
        for i in 1...3 {
            let evictCtx = TripDeleteTransactionContext(
                sessionId: "trip-r8-29-evict-\(i)",
                scopeId: scope,
                bindingStatus: .bound(scopeId: scope),
                bindingEpoch: binding.currentEpoch(),
                transactionId: "tx-evict-\(i)"
            )
            try hooks.prepare(evictCtx)
            try hooks.commit(evictCtx)
        }
        XCTAssertEqual(onCommittedCount.get(), 4)
        let drainEvict = TripFolderSyncEngine.drainOutbox(
            localStore: localStore,
            folderURL: remoteDir,
            outboxStore: outbox,
            syncScopeId: scope
        )
        XCTAssertEqual(drainEvict.deletedRemoteCount, 3)
        XCTAssertEqual(drainEvict.failedCount, 0)

        // 3. Queue a new pendingSave for sid
        try outbox.recordPendingSave(sessionId: sid, scopeId: scope)
        let saveURL = pendingSaveURL(outbox: outbox, sessionId: sid, scopeId: scope)
        let expectedSaveBytes = try Data(contentsOf: saveURL)

        // 4. Delayed co-holder commit(ctxA) after receipt eviction MUST degrade safely to rejection (zero resurrection)
        XCTAssertThrowsError(
            try hooks.commit(ctxA),
            "R8-29: evicted receipt on existingRecord == nil MUST fail-closed with rejection"
        )
        XCTAssertEqual(onCommittedCount.get(), 4, "R8-29: MUST NOT fire onCommitted again")
        XCTAssertTrue(FileManager.default.fileExists(atPath: saveURL.path), "R8-29: MUST preserve new pendingSave")
        XCTAssertEqual(try Data(contentsOf: saveURL), expectedSaveBytes)
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: pendingDeletionURL(outbox: outbox, sessionId: sid, scopeId: scope).path),
            "R8-29: MUST NOT recreate committed pending deletion file"
        )
        if case .loaded(let pending) = outbox.pendingDeletionsOutcome(scopeId: scope) {
            XCTAssertTrue(pending.isEmpty, "R8-29: pendingDeletions must remain empty")
        } else {
            XCTFail("R8-29: expected readable pendingDeletions")
        }

        // 5. Real drainOutbox MUST have deletedRemoteCount == 0
        let drainFinal = TripFolderSyncEngine.drainOutbox(
            localStore: localStore,
            folderURL: remoteDir,
            outboxStore: outbox,
            syncScopeId: scope
        )
        XCTAssertEqual(drainFinal.deletedRemoteCount, 0, "R8-29: final drainOutbox must have deletedRemoteCount == 0")
        XCTAssertEqual(drainFinal.failedCount, 0)
    }

    // =========================================================================
    // MARK: - 30. Phase 1.4 P1-01: Explicit Old transactionId Commit Must Not
    //         Hijack Unattributed (.preparing, transactionId == nil) Record
    // =========================================================================

    func testR8_30_P1_01_ExplicitTxCommitMustNotHijackUnattributedPreparingRecord() throws {
        let localDir = try makeTempDir("R8_30_Local")
        let remoteDir = try makeTempDir("R8_30_Remote")
        defer {
            try? FileManager.default.removeItem(at: localDir)
            try? FileManager.default.removeItem(at: remoteDir)
        }

        let localStore = TripRecorderStore(storageDirectory: localDir)
        let outbox = TripSyncOutboxStore(storageDirectory: localDir)
        let scope = "scope-r8-30"
        let sid = "trip-r8-30"

        // 1. Create real local trip and simulated remote trip file
        let trip = makeTrip(id: sid)
        _ = try localStore.save(trip, bypassMinimumDistance: true, notifySyncHooks: false)
        _ = try TripFolderSyncEngine.pushTrip(trip, to: remoteDir)
        let remoteTripURL = TripFolderSyncEngine.remoteTripFileURL(for: sid, in: remoteDir)
        XCTAssertTrue(FileManager.default.fileExists(atPath: remoteTripURL.path), "R8-30: remote trip must exist initially")

        // 2. prepare(tx-old) -> rollback(tx-old)
        try outbox.preparePendingDeletion(sessionId: sid, scopeId: scope, transactionId: "tx-old")
        let rolledBack = try outbox.rollbackPreparedDeletion(sessionId: sid, scopeId: scope, transactionId: "tx-old")
        XCTAssertTrue(rolledBack, "R8-30: rollback(tx-old) must succeed")
        let pendingURL = pendingDeletionURL(outbox: outbox, sessionId: sid, scopeId: scope)
        XCTAssertFalse(FileManager.default.fileExists(atPath: pendingURL.path), "R8-30: tx-old pending file must be removed")

        // 3. Anonymous prepare(nil) creates on-disk `.preparing` record with `transactionId == nil`
        try outbox.preparePendingDeletion(sessionId: sid, scopeId: scope, transactionId: nil)
        XCTAssertTrue(FileManager.default.fileExists(atPath: pendingURL.path), "R8-30: new unattributed preparing file must exist")
        let expectedPendingBytes = try Data(contentsOf: pendingURL)

        // 4. Queue a pendingSave and snapshot its raw bytes
        try outbox.recordPendingSave(sessionId: sid, scopeId: scope)
        let saveURL = pendingSaveURL(outbox: outbox, sessionId: sid, scopeId: scope)
        XCTAssertTrue(FileManager.default.fileExists(atPath: saveURL.path), "R8-30: pendingSave must exist")
        let expectedSaveBytes = try Data(contentsOf: saveURL)

        // 5. Stale explicit commit(tx-old) MUST be rejected and leave preparing(nil) + pendingSave untouched
        let committed = try outbox.commitPendingDeletion(sessionId: sid, scopeId: scope, transactionId: "tx-old")
        XCTAssertFalse(committed, "R8-30 (1): stale explicit commit(tx-old) MUST return false against preparing(nil)")
        XCTAssertTrue(FileManager.default.fileExists(atPath: pendingURL.path), "R8-30 (2): unattributed preparing file must remain")
        XCTAssertEqual(
            try Data(contentsOf: pendingURL),
            expectedPendingBytes,
            "R8-30 (2): unattributed preparing file raw bytes MUST remain unchanged"
        )
        XCTAssertTrue(FileManager.default.fileExists(atPath: saveURL.path), "R8-30 (3): pendingSave MUST be preserved")
        XCTAssertEqual(
            try Data(contentsOf: saveURL),
            expectedSaveBytes,
            "R8-30 (3): pendingSave raw bytes MUST remain intact"
        )

        // 6. Real drainOutbox MUST NOT delete the remote trip
        let drain = TripFolderSyncEngine.drainOutbox(
            localStore: localStore,
            folderURL: remoteDir,
            outboxStore: outbox,
            syncScopeId: scope
        )
        XCTAssertEqual(drain.deletedRemoteCount, 0, "R8-30 (4): drainOutbox MUST have deletedRemoteCount == 0")
        XCTAssertEqual(drain.failedCount, 0)
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: remoteTripURL.path),
            "R8-30 (5): simulated remote trip file MUST still exist"
        )
    }

    // =========================================================================
    // MARK: - 31. Phase 1.4 P1-01: Explicit Old transactionId Rollback Must Not
    //         Delete Unattributed (.preparing, transactionId == nil) Record
    // =========================================================================

    func testR8_31_P1_01_ExplicitTxRollbackMustNotDeleteUnattributedPreparingRecord() throws {
        let localDir = try makeTempDir("R8_31_Local")
        defer { try? FileManager.default.removeItem(at: localDir) }

        let outbox = TripSyncOutboxStore(storageDirectory: localDir)
        let scope = "scope-r8-31"
        let sid = "trip-r8-31"

        // 1. Anonymous prepare(nil) writes `.preparing` with `transactionId == nil`
        try outbox.preparePendingDeletion(sessionId: sid, scopeId: scope, transactionId: nil)
        let pendingURL = pendingDeletionURL(outbox: outbox, sessionId: sid, scopeId: scope)
        XCTAssertTrue(FileManager.default.fileExists(atPath: pendingURL.path), "R8-31: unattributed preparing file must exist")
        let expectedPendingBytes = try Data(contentsOf: pendingURL)

        // 2. Release in-memory active lease (simulating interruption/restart where disk `.preparing(nil)` remains)
        outbox.releaseActivePreparedTransaction(sessionId: sid, scopeId: scope, transactionId: nil)

        // 3. Explicit rollback("tx-old") MUST NOT delete unrelated unattributed `.preparing(nil)` record
        let rolledBack = try outbox.rollbackPreparedDeletion(sessionId: sid, scopeId: scope, transactionId: "tx-old")
        XCTAssertFalse(rolledBack, "R8-31 (1): explicit rollback(tx-old) MUST return false against preparing(nil)")
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: pendingURL.path),
            "R8-31 (2): unattributed preparing file MUST remain on disk"
        )
        XCTAssertEqual(
            try Data(contentsOf: pendingURL),
            expectedPendingBytes,
            "R8-31 (2): unattributed preparing file raw bytes MUST remain unchanged"
        )
    }
}
