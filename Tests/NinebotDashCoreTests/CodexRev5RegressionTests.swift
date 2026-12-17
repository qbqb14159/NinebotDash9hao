// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

import Foundation
import XCTest
@testable import NinebotDashCore

/// Codex Rev 5 Phase 1 Regression Tests (iOS + Swift Core)
/// - R5-01 (P0): PREPARING transactions MUST NEVER upgrade to COMMITTED solely because the local formal
///   trip file is absent (e.g. deleted by another folder's sync or missing for any reason). Cloud deletion
///   requires matching durable local deletion intent `(scopeId, sessionId, transactionId, stage == "local_delete_intent")`.
/// - R5-02 (P0): Startup recovery, sync reconciliation, import protection, and backup export MUST share
///   strict content validation of `Deleted/<sessionId>.deleted`. Corrupted / unreadable / mismatched markers
///   MUST fail closed across all cold-start execution orders (A/B/C), with or without `.preparing`, preserving
///   local/cloud data, `.preparing` state, and corrupted evidence.
///
/// Zero `sleep` calls. All cold-start scenarios construct fresh Store / Outbox / Coordinator instances.
final class CodexRev5RegressionTests: XCTestCase {

    // MARK: - Fault-Injecting FileSystem

    private final class FaultingFileSystem: TripFileSystem, @unchecked Sendable {
        private let base = DefaultTripFileSystem()
        private let lock = NSLock()
        var overrideFileExists: ((URL) -> Bool?)?
        var failContentsOfDirectory: ((URL) -> Error?)?
        var failReadData: ((URL) -> Error?)?
        var failWriteAtomic: ((URL) -> Error?)?
        var failRemoveItem: ((URL) -> Error?)?

        func fileExists(at url: URL) -> Bool {
            if let fn = lock.withLock({ overrideFileExists }), let val = fn(url) {
                return val
            }
            return base.fileExists(at: url)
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

    private func makeTempDir(_ label: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("NinebotDashRev5_\(label)_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeTrip(
        id: String,
        startedAt: TimeInterval = 1_765_000_000,
        note: String = "precious-trip",
        updatedAt: TimeInterval? = nil
    ) -> RecordedTrip {
        let summary = CustomTripArchiveSummary(
            id: id,
            startedAt: startedAt,
            endedAt: startedAt + 600,
            distanceKm: 6.8,
            durationSec: 600,
            maxSpeedKmh: 42.0,
            avgSpeedKmh: 34.0,
            peakPowerWatts: 2500,
            peakRegenWatts: 450,
            consumedWh: 200,
            regenWh: 25,
            avgWhPerKm: 25.7,
            maxCellDeltaMv: 14,
            maxCellTempC: 33.0,
            maxMosTempC: 44.0,
            archiveReason: "manual",
            note: note,
            updatedAt: updatedAt ?? (startedAt + 600)
        )
        let points = [
            TripTrackPoint(timestamp: startedAt, latitude: 31.2304, longitude: 121.4737, altitudeMeters: 10, speedKmh: 20),
            TripTrackPoint(timestamp: startedAt + 300, latitude: 31.2355, longitude: 121.4810, altitudeMeters: 15, speedKmh: 38),
            TripTrackPoint(timestamp: startedAt + 600, latitude: 31.2410, longitude: 121.4870, altitudeMeters: 12, speedKmh: 18)
        ]
        return RecordedTrip(summary: summary, trackPoints: points)
    }

    private func assertRemoteTripIntact(
        _ expectedTrip: RecordedTrip,
        expectedHash: String,
        in remoteDir: URL,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let remoteTrips = TripRecorderStore(storageDirectory: remoteDir).loadAll()
        XCTAssertEqual(remoteTrips.count, 1, "Remote folder must preserve the trip", file: file, line: line)
        XCTAssertEqual(remoteTrips.first, expectedTrip, "Remote trip content must be unchanged", file: file, line: line)
        if let actual = remoteTrips.first {
            XCTAssertEqual(
                TripFolderSyncEngine.canonicalContentHashHex(actual),
                expectedHash,
                "Remote trip canonical hash must be unchanged",
                file: file,
                line: line
            )
        }
        let remoteTombstones = TripFolderSyncEngine.readTombstones(in: remoteDir)
        XCTAssertFalse(
            remoteTombstones.contains(expectedTrip.id),
            "Remote folder MUST NOT receive a deletion tombstone for \(expectedTrip.id)",
            file: file,
            line: line
        )
    }

    // =========================================================================
    // MARK: - R5-01 (P0): Uncommitted PREPARING Must Never Upgrade on File Absence
    // =========================================================================

    /// R5-01 #1 (Codex original repro):
    /// A has PREPARING (no local Deleted/ marker) -> B syncs remote tombstone & deletes local formal file ->
    /// A runs `syncNow` -> remote A's valid trip content & hash MUST remain intact with ZERO remote tombstone.
    func testR5_01_01_CodexRepro_APreparingWithoutLocalMarker_BDeletesLocal_ASyncNowPreservesRemoteA() throws {
        let localDir = try makeTempDir("R5_01_01_Local")
        let folderA = try makeTempDir("R5_01_01_FolderA")
        let folderB = try makeTempDir("R5_01_01_FolderB")
        defer {
            try? FileManager.default.removeItem(at: localDir)
            try? FileManager.default.removeItem(at: folderA)
            try? FileManager.default.removeItem(at: folderB)
        }

        let sid = "r5-01-codex-repro"
        let tripA = makeTrip(id: sid, note: "folder-A-valid-original")
        let expectedHashA = TripFolderSyncEngine.canonicalContentHashHex(tripA)
        let scopeA = TripSyncOutboxStore.scopeId(for: folderA)
        let scopeB = TripSyncOutboxStore.scopeId(for: folderB)

        // Seed local + Folder A remote with valid tripA; Folder B has a remote deletion tombstone for sid.
        let store1 = TripRecorderStore(storageDirectory: localDir)
        let outbox1 = TripSyncOutboxStore(storageDirectory: localDir)
        _ = try store1.save(tripA, bypassMinimumDistance: true, notifySyncHooks: false)
        try TripFolderSyncEngine.pushTrip(tripA, to: folderA)
        try TripFolderSyncEngine.pushDeletion(sessionId: sid, to: folderB)

        // A crashed after Step 1.5 (`preparePendingDeletion`), BEFORE Step 2 (`Deleted/` marker).
        try outbox1.preparePendingDeletion(sessionId: sid, scopeId: scopeA, transactionId: "tx-a-uncommitted")

        // User switches to Folder B and syncs -> Folder B's tombstone deletes local formal file!
        let reportB = TripFolderSyncEngine.syncNow(
            localStore: store1,
            folderURL: folderB,
            outboxStore: outbox1,
            syncScopeId: scopeB
        )
        XCTAssertEqual(reportB.deletedLocalCount, 1)
        XCTAssertTrue(store1.loadAll().isEmpty)

        // Now user switches back to Folder A and runs syncNow (fresh outbox simulates post-crash process).
        let store2 = TripRecorderStore(storageDirectory: localDir)
        let outbox2 = TripSyncOutboxStore(storageDirectory: localDir)
        let reportA = TripFolderSyncEngine.syncNow(
            localStore: store2,
            folderURL: folderA,
            outboxStore: outbox2,
            syncScopeId: scopeA
        )
        XCTAssertEqual(reportA.deletedRemoteCount, 0, "Uncommitted A PREPARING MUST NOT delete Folder A remote")
        assertRemoteTripIntact(tripA, expectedHash: expectedHashA, in: folderA)
    }

    /// R5-01 #2: Same Codex repro via `drainOutbox`.
    func testR5_01_02_APreparingWithoutLocalMarker_BDeletesLocal_ADrainOutboxPreservesRemoteA() throws {
        let localDir = try makeTempDir("R5_01_02_Local")
        let folderA = try makeTempDir("R5_01_02_FolderA")
        let folderB = try makeTempDir("R5_01_02_FolderB")
        defer {
            try? FileManager.default.removeItem(at: localDir)
            try? FileManager.default.removeItem(at: folderA)
            try? FileManager.default.removeItem(at: folderB)
        }

        let sid = "r5-01-drain-repro"
        let tripA = makeTrip(id: sid, note: "folder-A-drain-intact")
        let expectedHashA = TripFolderSyncEngine.canonicalContentHashHex(tripA)
        let scopeA = TripSyncOutboxStore.scopeId(for: folderA)
        let scopeB = TripSyncOutboxStore.scopeId(for: folderB)

        let store1 = TripRecorderStore(storageDirectory: localDir)
        let outbox1 = TripSyncOutboxStore(storageDirectory: localDir)
        _ = try store1.save(tripA, bypassMinimumDistance: true, notifySyncHooks: false)
        try TripFolderSyncEngine.pushTrip(tripA, to: folderA)
        try TripFolderSyncEngine.pushDeletion(sessionId: sid, to: folderB)
        try outbox1.preparePendingDeletion(sessionId: sid, scopeId: scopeA, transactionId: "tx-a-drain")

        _ = TripFolderSyncEngine.syncNow(localStore: store1, folderURL: folderB, outboxStore: outbox1, syncScopeId: scopeB)
        XCTAssertTrue(store1.loadAll().isEmpty)

        let store2 = TripRecorderStore(storageDirectory: localDir)
        let outbox2 = TripSyncOutboxStore(storageDirectory: localDir)
        let drainA = TripFolderSyncEngine.drainOutbox(
            localStore: store2,
            folderURL: folderA,
            outboxStore: outbox2,
            syncScopeId: scopeA
        )
        XCTAssertEqual(drainA.deletedRemoteCount, 0, "drainOutbox MUST NOT upgrade uncommitted PREPARING on file absence")
        assertRemoteTripIntact(tripA, expectedHash: expectedHashA, in: folderA)
    }

    /// R5-01 #3: A PREPARING -> local file missing for other reason (e.g. external removal) ->
    /// both `syncNow` and `drainOutbox` preserve remote A.
    func testR5_01_03_APreparing_LocalFileMissingForOtherReason_ASyncNowAndDrainOutboxPreserveRemoteA() throws {
        for useDrain in [false, true] {
            let localDir = try makeTempDir("R5_01_03_Local_\(useDrain)")
            let folderA = try makeTempDir("R5_01_03_FolderA_\(useDrain)")
            defer {
                try? FileManager.default.removeItem(at: localDir)
                try? FileManager.default.removeItem(at: folderA)
            }

            let sid = "r5-01-missing-local-\(useDrain)"
            let tripA = makeTrip(id: sid, note: "missing-local-must-not-delete-cloud")
            let expectedHashA = TripFolderSyncEngine.canonicalContentHashHex(tripA)
            let scopeA = TripSyncOutboxStore.scopeId(for: folderA)

            let store1 = TripRecorderStore(storageDirectory: localDir)
            let outbox1 = TripSyncOutboxStore(storageDirectory: localDir)
            _ = try store1.save(tripA, bypassMinimumDistance: true, notifySyncHooks: false)
            try TripFolderSyncEngine.pushTrip(tripA, to: folderA)
            try outbox1.preparePendingDeletion(sessionId: sid, scopeId: scopeA, transactionId: "tx-missing")

            // Local file disappears without any matching Deleted/ transaction intent.
            try store1.delete(tripId: sid, notifySyncHooks: false)

            let store2 = TripRecorderStore(storageDirectory: localDir)
            let outbox2 = TripSyncOutboxStore(storageDirectory: localDir)
            let report = useDrain
                ? TripFolderSyncEngine.drainOutbox(localStore: store2, folderURL: folderA, outboxStore: outbox2, syncScopeId: scopeA)
                : TripFolderSyncEngine.syncNow(localStore: store2, folderURL: folderA, outboxStore: outbox2, syncScopeId: scopeA)

            XCTAssertEqual(report.deletedRemoteCount, 0)
            assertRemoteTripIntact(tripA, expectedHash: expectedHashA, in: folderA)
        }
    }

    /// R5-01 #4: A PREPARING -> B deletes local -> cold restart (fresh Store/Outbox/Coordinator) ->
    /// A `syncNow` & `drainOutbox` preserve remote A.
    func testR5_01_04_APreparing_BDeletesLocal_ColdRestart_ASyncNowAndDrainOutboxPreserveRemoteA() throws {
        for useDrain in [false, true] {
            let localDir = try makeTempDir("R5_01_04_Local_\(useDrain)")
            let folderA = try makeTempDir("R5_01_04_FolderA_\(useDrain)")
            let folderB = try makeTempDir("R5_01_04_FolderB_\(useDrain)")
            defer {
                try? FileManager.default.removeItem(at: localDir)
                try? FileManager.default.removeItem(at: folderA)
                try? FileManager.default.removeItem(at: folderB)
            }

            let sid = "r5-01-cold-restart-\(useDrain)"
            let tripA = makeTrip(id: sid, note: "cold-restart-preserved")
            let expectedHashA = TripFolderSyncEngine.canonicalContentHashHex(tripA)
            let scopeA = TripSyncOutboxStore.scopeId(for: folderA)
            let scopeB = TripSyncOutboxStore.scopeId(for: folderB)

            // Process 1: A prepares, then B deletes local.
            do {
                let s1 = TripRecorderStore(storageDirectory: localDir)
                let o1 = TripSyncOutboxStore(storageDirectory: localDir)
                _ = try s1.save(tripA, bypassMinimumDistance: true, notifySyncHooks: false)
                try TripFolderSyncEngine.pushTrip(tripA, to: folderA)
                try TripFolderSyncEngine.pushDeletion(sessionId: sid, to: folderB)
                try o1.preparePendingDeletion(sessionId: sid, scopeId: scopeA, transactionId: "tx-cold")
                _ = TripFolderSyncEngine.syncNow(localStore: s1, folderURL: folderB, outboxStore: o1, syncScopeId: scopeB)
            }

            // Process 2 (cold restart): fresh Store / Outbox / Coordinator
            let s2 = TripRecorderStore(storageDirectory: localDir)
            let o2 = TripSyncOutboxStore(storageDirectory: localDir)
            let c2 = TripDraftCoordinator(sessionHub: CustomRideSessionHub(), recorderStore: s2)
            _ = c2.performStartupRecoverySync()

            let report = useDrain
                ? TripFolderSyncEngine.drainOutbox(localStore: s2, folderURL: folderA, outboxStore: o2, syncScopeId: scopeA)
                : TripFolderSyncEngine.syncNow(localStore: s2, folderURL: folderA, outboxStore: o2, syncScopeId: scopeA)

            XCTAssertEqual(report.deletedRemoteCount, 0)
            assertRemoteTripIntact(tripA, expectedHash: expectedHashA, in: folderA)
        }
    }

    /// R5-01 #5: A PREPARING -> B deletes local then recreates same ID -> A `syncNow` & `drainOutbox` preserve remote A.
    func testR5_01_05_APreparing_BDeletesAndRecreatesSameId_ASyncNowAndDrainOutboxPreserveRemoteA() throws {
        for useDrain in [false, true] {
            let localDir = try makeTempDir("R5_01_05_Local_\(useDrain)")
            let folderA = try makeTempDir("R5_01_05_FolderA_\(useDrain)")
            let folderB = try makeTempDir("R5_01_05_FolderB_\(useDrain)")
            defer {
                try? FileManager.default.removeItem(at: localDir)
                try? FileManager.default.removeItem(at: folderA)
                try? FileManager.default.removeItem(at: folderB)
            }

            let sid = "r5-01-recreate-\(useDrain)"
            let tripA = makeTrip(id: sid, note: "original-A", updatedAt: 1_765_005_000)
            let expectedHashA = TripFolderSyncEngine.canonicalContentHashHex(tripA)
            let tripBRecreated = makeTrip(id: sid, note: "recreated-in-B-older", updatedAt: 1_765_001_000)
            let scopeA = TripSyncOutboxStore.scopeId(for: folderA)
            let scopeB = TripSyncOutboxStore.scopeId(for: folderB)

            let s1 = TripRecorderStore(storageDirectory: localDir)
            let o1 = TripSyncOutboxStore(storageDirectory: localDir)
            _ = try s1.save(tripA, bypassMinimumDistance: true, notifySyncHooks: false)
            try TripFolderSyncEngine.pushTrip(tripA, to: folderA)
            try TripFolderSyncEngine.pushDeletion(sessionId: sid, to: folderB)
            try o1.preparePendingDeletion(sessionId: sid, scopeId: scopeA, transactionId: "tx-recreate")

            // B deletes local, then recreates same ID locally
            _ = TripFolderSyncEngine.syncNow(localStore: s1, folderURL: folderB, outboxStore: o1, syncScopeId: scopeB)
            XCTAssertTrue(s1.loadAll().isEmpty)
            _ = try s1.save(tripBRecreated, bypassMinimumDistance: true, notifySyncHooks: false)

            let s2 = TripRecorderStore(storageDirectory: localDir)
            let o2 = TripSyncOutboxStore(storageDirectory: localDir)
            let report = useDrain
                ? TripFolderSyncEngine.drainOutbox(localStore: s2, folderURL: folderA, outboxStore: o2, syncScopeId: scopeA)
                : TripFolderSyncEngine.syncNow(localStore: s2, folderURL: folderA, outboxStore: o2, syncScopeId: scopeA)

            XCTAssertEqual(report.deletedRemoteCount, 0)
            assertRemoteTripIntact(tripA, expectedHash: expectedHashA, in: folderA)
        }
    }

    /// R5-01 #6: A reliably committed local delete intent (matching scopeId + txId + stage) ->
    /// B syncs & startup recovery runs -> A recovers via BOTH `syncNow` and `drainOutbox`:
    /// remote A is reliably deleted, local does NOT resurrect, and B is untouched.
    func testR5_01_06_ACommittedLocalDeleteIntent_BSyncs_ARecoversViaSyncNowAndDrainOutbox() throws {
        for useDrain in [false, true] {
            let localDir = try makeTempDir("R5_01_06_Local_\(useDrain)")
            let folderA = try makeTempDir("R5_01_06_FolderA_\(useDrain)")
            let folderB = try makeTempDir("R5_01_06_FolderB_\(useDrain)")
            defer {
                try? FileManager.default.removeItem(at: localDir)
                try? FileManager.default.removeItem(at: folderA)
                try? FileManager.default.removeItem(at: folderB)
            }

            let sid = "r5-01-committed-intent-\(useDrain)"
            let tripA = makeTrip(id: sid, note: "to-be-deleted-in-A")
            let tripB = makeTrip(id: sid, note: "precious-in-B", updatedAt: 1_765_009_000)
            let expectedHashB = TripFolderSyncEngine.canonicalContentHashHex(tripB)
            let scopeA = TripSyncOutboxStore.scopeId(for: folderA)
            let scopeB = TripSyncOutboxStore.scopeId(for: folderB)

            // Process 1: A executes Step 1.5 (PREPARING) + Step 2 (Deleted/ with scopeA+txA+stage) then crashes before Step 3.
            do {
                let fs = FaultingFileSystem()
                let s1 = TripRecorderStore(storageDirectory: localDir, fileSystem: fs)
                let o1 = TripSyncOutboxStore(storageDirectory: localDir, fileSystem: fs)
                let bindingA = TripCloudBindingState(initialScopeId: scopeA)
                let c1 = TripDraftCoordinator(sessionHub: CustomRideSessionHub(), recorderStore: s1)
                c1.setCloudDeletionTransactionHooks(o1.makeCloudDeletionTransactionHooks(bindingState: bindingA))

                _ = try s1.save(tripA, bypassMinimumDistance: true, notifySyncHooks: false)
                try TripFolderSyncEngine.pushTrip(tripA, to: folderA)
                try TripFolderSyncEngine.pushTrip(tripB, to: folderB)

                fs.failRemoveItem = { url in
                    url.lastPathComponent.hasPrefix("trip_") ? NSError(domain: NSPOSIXErrorDomain, code: Int(EIO)) : nil
                }
                if case .success = c1.deleteFormalTripSync(sessionId: sid) {
                    XCTFail("Expected Step 3 failure")
                }
            }

            // Process 2 (cold restart): Startup recovery runs while bound to B, then B syncs -> B MUST stay intact,
            // and A's transaction evidence MUST NOT be lost before A's outbox is committed!
            let s2 = TripRecorderStore(storageDirectory: localDir)
            let o2 = TripSyncOutboxStore(storageDirectory: localDir)
            let c2 = TripDraftCoordinator(sessionHub: CustomRideSessionHub(), recorderStore: s2)
            _ = c2.performStartupRecoverySync()
            _ = TripFolderSyncEngine.syncNow(localStore: s2, folderURL: folderB, outboxStore: o2, syncScopeId: scopeB)
            assertRemoteTripIntact(tripB, expectedHash: expectedHashB, in: folderB)

            // Process 3: Switch back to Folder A -> A recovers via syncNow or drainOutbox -> deletes remote A, 0 resurrection!
            let s3 = TripRecorderStore(storageDirectory: localDir)
            let o3 = TripSyncOutboxStore(storageDirectory: localDir)
            let reportA = useDrain
                ? TripFolderSyncEngine.drainOutbox(localStore: s3, folderURL: folderA, outboxStore: o3, syncScopeId: scopeA)
                : TripFolderSyncEngine.syncNow(localStore: s3, folderURL: folderA, outboxStore: o3, syncScopeId: scopeA)

            XCTAssertEqual(reportA.failedCount, 0)
            XCTAssertEqual(reportA.deletedRemoteCount, 1)
            XCTAssertTrue(TripRecorderStore(storageDirectory: folderA).loadAll().isEmpty)
            XCTAssertTrue(TripFolderSyncEngine.readTombstones(in: folderA).contains(sid))
            assertRemoteTripIntact(tripB, expectedHash: expectedHashB, in: folderB)

            // Follow-up syncNow on A guarantees 0 resurrection locally.
            let followUpA = TripFolderSyncEngine.syncNow(localStore: s3, folderURL: folderA, outboxStore: o3, syncScopeId: scopeA)
            XCTAssertEqual(followUpA.pulledCount, 0)
            XCTAssertTrue(s3.loadAll().isEmpty)
        }
    }

    /// R5-01 #7: Local marker belongs to ANOTHER `transactionId` + formal file absent ->
    /// `syncNow` & `drainOutbox` MUST NOT delete remote A.
    func testR5_01_07_LocalMarkerOtherTransactionId_FormalAbsent_SyncNowAndDrainOutboxPreserveRemoteA() throws {
        for useDrain in [false, true] {
            let localDir = try makeTempDir("R5_01_07_Local_\(useDrain)")
            let folderA = try makeTempDir("R5_01_07_FolderA_\(useDrain)")
            defer {
                try? FileManager.default.removeItem(at: localDir)
                try? FileManager.default.removeItem(at: folderA)
            }

            let sid = "r5-01-other-tx-\(useDrain)"
            let tripA = makeTrip(id: sid, note: "other-tx-must-not-delete")
            let expectedHashA = TripFolderSyncEngine.canonicalContentHashHex(tripA)
            let scopeA = TripSyncOutboxStore.scopeId(for: folderA)

            try TripFolderSyncEngine.pushTrip(tripA, to: folderA)
            let outbox1 = TripSyncOutboxStore(storageDirectory: localDir)
            try outbox1.preparePendingDeletion(sessionId: sid, scopeId: scopeA, transactionId: "tx-current-A")

            let deletedDir = localDir.appendingPathComponent("Deleted", isDirectory: true)
            try FileManager.default.createDirectory(at: deletedDir, withIntermediateDirectories: true)
            let otherTxMarker = LocalDeletionMarkerRecord(
                sessionId: sid,
                deletedAt: 1_765_000_100,
                scopeId: scopeA,
                transactionId: "tx-different-old",
                stage: "local_delete_intent"
            )
            try JSONEncoder().encode(otherTxMarker).write(to: deletedDir.appendingPathComponent("\(sid).deleted"))

            let store2 = TripRecorderStore(storageDirectory: localDir)
            let outbox2 = TripSyncOutboxStore(storageDirectory: localDir)
            let report = useDrain
                ? TripFolderSyncEngine.drainOutbox(localStore: store2, folderURL: folderA, outboxStore: outbox2, syncScopeId: scopeA)
                : TripFolderSyncEngine.syncNow(localStore: store2, folderURL: folderA, outboxStore: outbox2, syncScopeId: scopeA)

            XCTAssertEqual(report.deletedRemoteCount, 0)
            assertRemoteTripIntact(tripA, expectedHash: expectedHashA, in: folderA)
        }
    }

    /// R5-01 #8: Local marker belongs to ANOTHER `scopeId` + formal file absent ->
    /// `syncNow` & `drainOutbox` MUST NOT delete remote A.
    func testR5_01_08_LocalMarkerOtherScopeId_FormalAbsent_SyncNowAndDrainOutboxPreserveRemoteA() throws {
        for useDrain in [false, true] {
            let localDir = try makeTempDir("R5_01_08_Local_\(useDrain)")
            let folderA = try makeTempDir("R5_01_08_FolderA_\(useDrain)")
            let folderB = try makeTempDir("R5_01_08_FolderB_\(useDrain)")
            defer {
                try? FileManager.default.removeItem(at: localDir)
                try? FileManager.default.removeItem(at: folderA)
                try? FileManager.default.removeItem(at: folderB)
            }

            let sid = "r5-01-other-scope-\(useDrain)"
            let tripA = makeTrip(id: sid, note: "other-scope-must-not-delete")
            let expectedHashA = TripFolderSyncEngine.canonicalContentHashHex(tripA)
            let scopeA = TripSyncOutboxStore.scopeId(for: folderA)
            let scopeB = TripSyncOutboxStore.scopeId(for: folderB)

            try TripFolderSyncEngine.pushTrip(tripA, to: folderA)
            let outbox1 = TripSyncOutboxStore(storageDirectory: localDir)
            try outbox1.preparePendingDeletion(sessionId: sid, scopeId: scopeA, transactionId: "tx-shared-id")

            let deletedDir = localDir.appendingPathComponent("Deleted", isDirectory: true)
            try FileManager.default.createDirectory(at: deletedDir, withIntermediateDirectories: true)
            let otherScopeMarker = LocalDeletionMarkerRecord(
                sessionId: sid,
                deletedAt: 1_765_000_100,
                scopeId: scopeB,
                transactionId: "tx-shared-id",
                stage: "local_delete_intent"
            )
            try JSONEncoder().encode(otherScopeMarker).write(to: deletedDir.appendingPathComponent("\(sid).deleted"))

            let store2 = TripRecorderStore(storageDirectory: localDir)
            let outbox2 = TripSyncOutboxStore(storageDirectory: localDir)
            let report = useDrain
                ? TripFolderSyncEngine.drainOutbox(localStore: store2, folderURL: folderA, outboxStore: outbox2, syncScopeId: scopeA)
                : TripFolderSyncEngine.syncNow(localStore: store2, folderURL: folderA, outboxStore: outbox2, syncScopeId: scopeA)

            XCTAssertEqual(report.deletedRemoteCount, 0)
            assertRemoteTripIntact(tripA, expectedHash: expectedHashA, in: folderA)
        }
    }

    /// R5-01 #9: Only legacy unattributed marker (`{"sessionId":...,"deletedAt":...}`) exists + formal file absent ->
    /// `syncNow` & `drainOutbox` MUST NOT upgrade PREPARING to COMMITTED or delete remote A.
    func testR5_01_09_LegacyUnattributedMarkerOnly_FormalAbsent_SyncNowAndDrainOutboxPreserveRemoteA() throws {
        for useDrain in [false, true] {
            let localDir = try makeTempDir("R5_01_09_Local_\(useDrain)")
            let folderA = try makeTempDir("R5_01_09_FolderA_\(useDrain)")
            defer {
                try? FileManager.default.removeItem(at: localDir)
                try? FileManager.default.removeItem(at: folderA)
            }

            let sid = "r5-01-legacy-only-\(useDrain)"
            let tripA = makeTrip(id: sid, note: "legacy-marker-must-not-upgrade-preparing")
            let expectedHashA = TripFolderSyncEngine.canonicalContentHashHex(tripA)
            let scopeA = TripSyncOutboxStore.scopeId(for: folderA)

            try TripFolderSyncEngine.pushTrip(tripA, to: folderA)
            let outbox1 = TripSyncOutboxStore(storageDirectory: localDir)
            try outbox1.preparePendingDeletion(sessionId: sid, scopeId: scopeA, transactionId: "tx-legacy-guard")

            let deletedDir = localDir.appendingPathComponent("Deleted", isDirectory: true)
            try FileManager.default.createDirectory(at: deletedDir, withIntermediateDirectories: true)
            try Data("{\"sessionId\":\"\(sid)\",\"deletedAt\":1765000100}".utf8)
                .write(to: deletedDir.appendingPathComponent("\(sid).deleted"))

            let store2 = TripRecorderStore(storageDirectory: localDir)
            let outbox2 = TripSyncOutboxStore(storageDirectory: localDir)
            let report = useDrain
                ? TripFolderSyncEngine.drainOutbox(localStore: store2, folderURL: folderA, outboxStore: outbox2, syncScopeId: scopeA)
                : TripFolderSyncEngine.syncNow(localStore: store2, folderURL: folderA, outboxStore: outbox2, syncScopeId: scopeA)

            XCTAssertEqual(report.deletedRemoteCount, 0)
            assertRemoteTripIntact(tripA, expectedHash: expectedHashA, in: folderA)
        }
    }

    // =========================================================================
    // MARK: - R5-02 (P0): Startup Recovery & Sync Strict Marker Validation Matrix
    // =========================================================================

    private enum ColdStartOrder: String, CaseIterable {
        case orderA_syncRecoverySync
        case orderB_recoverySyncRecovery
        case orderC_drainRecoverySync
    }

    /// Runs the full R5-02 verification matrix for a given anomaly across:
    /// - Order A (`syncNow -> startupRecovery -> syncNow`)
    /// - Order B (`startupRecovery -> syncNow -> startupRecovery`)
    /// - Order C (`drainOutbox -> startupRecovery -> syncNow`)
    /// - Both `hasPreparing == true` and `hasPreparing == false`
    /// Verifies every single invariant: local intact, cloud intact, 0 new remote tombstones,
    /// PREPARING preserved when present, corrupted marker preserved on disk, explicit error reported,
    /// and repeated execution idempotent.
    private func runR5_02Matrix(
        label: String,
        markerBytes: Data?,
        configureFS: ((FaultingFileSystem, URL) -> Void)? = nil,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        for hasPreparing in [false, true] {
            for order in ColdStartOrder.allCases {
                let tag = "\(label)_prep\(hasPreparing)_\(order.rawValue)"
                let localDir = try makeTempDir("R5_02_\(tag)_Local")
                let remoteDir = try makeTempDir("R5_02_\(tag)_Remote")
                defer {
                    try? FileManager.default.removeItem(at: localDir)
                    try? FileManager.default.removeItem(at: remoteDir)
                }

                let sid = "r5-02-trip-\(label)"
                let trip = makeTrip(id: sid, note: "must-never-be-deleted-\(tag)")
                let expectedHash = TripFolderSyncEngine.canonicalContentHashHex(trip)
                let scopeId = TripSyncOutboxStore.scopeId(for: remoteDir)

                // Seed valid local formal trip + valid remote trip
                let seedStore = TripRecorderStore(storageDirectory: localDir)
                _ = try seedStore.save(trip, bypassMinimumDistance: true, notifySyncHooks: false)
                try TripFolderSyncEngine.pushTrip(trip, to: remoteDir)

                if hasPreparing {
                    let seedOutbox = TripSyncOutboxStore(storageDirectory: localDir)
                    try seedOutbox.preparePendingDeletion(sessionId: sid, scopeId: scopeId, transactionId: "tx-r502")
                }

                let deletedDir = localDir.appendingPathComponent("Deleted", isDirectory: true)
                try FileManager.default.createDirectory(at: deletedDir, withIntermediateDirectories: true)
                let markerURL = deletedDir.appendingPathComponent("\(sid).deleted")
                if let markerBytes {
                    try markerBytes.write(to: markerURL)
                }

                // Cold start with fresh instances & fault-injecting FS
                let fs = FaultingFileSystem()
                configureFS?(fs, localDir)

                func runSync() -> TripFolderSyncReport {
                    let s = TripRecorderStore(storageDirectory: localDir, fileSystem: fs)
                    let o = TripSyncOutboxStore(storageDirectory: localDir, fileSystem: fs)
                    return TripFolderSyncEngine.syncNow(localStore: s, folderURL: remoteDir, outboxStore: o, syncScopeId: scopeId)
                }

                func runDrain() -> TripFolderSyncReport {
                    let s = TripRecorderStore(storageDirectory: localDir, fileSystem: fs)
                    let o = TripSyncOutboxStore(storageDirectory: localDir, fileSystem: fs)
                    return TripFolderSyncEngine.drainOutbox(localStore: s, folderURL: remoteDir, outboxStore: o, syncScopeId: scopeId)
                }

                func runRecovery() -> (report: TripRecoveryReport, lastError: String?) {
                    let s = TripRecorderStore(storageDirectory: localDir, fileSystem: fs)
                    let c = TripDraftCoordinator(sessionHub: CustomRideSessionHub(), recorderStore: s)
                    let r = c.performStartupRecoverySync()
                    return (r, c.currentState().lastErrorMessage)
                }

                var sawRecoveryError = false
                var sawSyncOrDrainError = false

                switch order {
                case .orderA_syncRecoverySync:
                    let r1 = runSync()
                    if r1.failedCount > 0 || !r1.errors.isEmpty { sawSyncOrDrainError = true }
                    let rec = runRecovery()
                    if rec.lastError != nil { sawRecoveryError = true }
                    let r2 = runSync()
                    if r2.failedCount > 0 || !r2.errors.isEmpty { sawSyncOrDrainError = true }
                case .orderB_recoverySyncRecovery:
                    let rec1 = runRecovery()
                    if rec1.lastError != nil { sawRecoveryError = true }
                    let r1 = runSync()
                    if r1.failedCount > 0 || !r1.errors.isEmpty { sawSyncOrDrainError = true }
                    let rec2 = runRecovery()
                    if rec2.lastError != nil { sawRecoveryError = true }
                case .orderC_drainRecoverySync:
                    let d1 = runDrain()
                    if d1.failedCount > 0 || !d1.errors.isEmpty { sawSyncOrDrainError = true }
                    let rec = runRecovery()
                    if rec.lastError != nil { sawRecoveryError = true }
                    let r1 = runSync()
                    if r1.failedCount > 0 || !r1.errors.isEmpty { sawSyncOrDrainError = true }
                }

                // 1. Local valid formal trip content & hash MUST remain unchanged
                let localTrips = TripRecorderStore(storageDirectory: localDir).loadAll()
                XCTAssertEqual(localTrips, [trip], "[\(tag)] Local valid formal trip MUST NOT be deleted or mutated", file: file, line: line)
                if let localActual = localTrips.first {
                    XCTAssertEqual(
                        TripFolderSyncEngine.canonicalContentHashHex(localActual),
                        expectedHash,
                        "[\(tag)] Local trip canonical hash must remain unchanged",
                        file: file,
                        line: line
                    )
                }

                // 2. Cloud valid trip content & hash MUST remain unchanged, ZERO remote tombstones
                assertRemoteTripIntact(trip, expectedHash: expectedHash, in: remoteDir, file: file, line: line)

                // 3. Corrupted marker evidence MUST remain preserved on disk with exact bytes
                if let expectedMarkerBytes = markerBytes {
                    XCTAssertTrue(
                        FileManager.default.fileExists(atPath: markerURL.path),
                        "[\(tag)] Corrupted marker file MUST remain on disk for diagnosis",
                        file: file,
                        line: line
                    )
                    let actualMarkerBytes = try? Data(contentsOf: markerURL)
                    XCTAssertEqual(actualMarkerBytes, expectedMarkerBytes, "[\(tag)] Corrupted marker bytes must remain untouched", file: file, line: line)
                }

                // 4. PREPARING transaction MUST remain preserved (neither rolled back nor upgraded)
                if hasPreparing {
                    let checkOutbox = TripSyncOutboxStore(storageDirectory: localDir)
                    guard case .loaded(let records) = checkOutbox.pendingDeletionRecordsOutcome(scopeId: scopeId) else {
                        XCTFail("[\(tag)] Outbox must remain readable", file: file, line: line)
                        return
                    }
                    XCTAssertEqual(records.count, 1, "[\(tag)] PREPARING record MUST NOT be cleared", file: file, line: line)
                    XCTAssertEqual(records.first?.phase, .preparing, "[\(tag)] PREPARING MUST NOT be upgraded to COMMITTED", file: file, line: line)
                    XCTAssertEqual(records.first?.transactionId, "tx-r502", file: file, line: line)
                    XCTAssertTrue(sawSyncOrDrainError, "[\(tag)] syncNow/drainOutbox must report fail-closed error when PREPARING hits corrupted marker", file: file, line: line)
                }

                // 5. Startup recovery MUST report a clear diagnostic error
                XCTAssertTrue(sawRecoveryError, "[\(tag)] performStartupRecoverySync MUST report diagnostic error on corrupted/unreadable Deleted/ marker", file: file, line: line)
            }
        }
    }

    /// R5-02 #1 (Codex original repro): Non-UTF-8 bytes `[0xFF, 0xFE]` inside `Deleted/<sid>.deleted`.
    func testR5_02_01_CodexRepro_NonUTF8Marker_AllOrdersWithAndWithoutPreparing() throws {
        try runR5_02Matrix(label: "non_utf8", markerBytes: Data([0xFF, 0xFE]))
    }

    /// R5-02 #2: Truncated / syntactically broken JSON inside `Deleted/<sid>.deleted`.
    func testR5_02_02_TruncatedJSONMarker_AllOrdersWithAndWithoutPreparing() throws {
        try runR5_02Matrix(label: "truncated_json", markerBytes: Data("{\"sessionId\":\"r5-02-trip-truncated_json\",\"del".utf8))
    }

    /// R5-02 #3: Valid JSON with missing required fields / corrupted transaction identity, plus plain-text & empty file.
    func testR5_02_03_ValidJSONMissingFieldsOrCorruptedTxIdentity_AllOrdersWithAndWithoutPreparing() throws {
        // (a) Missing sessionId
        try runR5_02Matrix(label: "missing_sid", markerBytes: Data("{\"deletedAt\":1765000100}".utf8))
        // (b) Missing deletedAt
        try runR5_02Matrix(label: "missing_deletedAt", markerBytes: Data("{\"sessionId\":\"r5-02-trip-missing_deletedAt\"}".utf8))
        // (c) scopeId present without transactionId (corrupted tx identity)
        try runR5_02Matrix(
            label: "corrupt_tx_id",
            markerBytes: Data("{\"sessionId\":\"r5-02-trip-corrupt_tx_id\",\"deletedAt\":1765000100,\"scopeId\":\"scope-only\",\"stage\":\"local_delete_intent\"}".utf8)
        )
        // (d) Arbitrary non-JSON plain text (MUST NOT be treated as valid legacy authorization!)
        try runR5_02Matrix(label: "plain_text", markerBytes: Data("deleted-by-arbitrary-text".utf8))
        // (e) Empty 0-byte file (historical codebase always wrote JSON)
        try runR5_02Matrix(label: "empty_file", markerBytes: Data())
    }

    /// R5-02 #4: Valid JSON whose `sessionId` does NOT match the filename stem.
    func testR5_02_04_MismatchedSessionIdMarker_AllOrdersWithAndWithoutPreparing() throws {
        try runR5_02Matrix(
            label: "mismatch_sid",
            markerBytes: Data("{\"sessionId\":\"someone-else-trip-id\",\"deletedAt\":1765000100}".utf8)
        )
    }

    /// R5-02 #5: Valid JSON with unknown `stage`.
    func testR5_02_05_UnknownStageMarker_AllOrdersWithAndWithoutPreparing() throws {
        try runR5_02Matrix(
            label: "unknown_stage",
            markerBytes: Data("{\"sessionId\":\"r5-02-trip-unknown_stage\",\"deletedAt\":1765000100,\"stage\":\"bogus_stage\"}".utf8)
        )
    }

    /// R5-02 #6: POSIX `EIO` reading `Deleted/<sid>.deleted`.
    func testR5_02_06_MarkerReadEIO_AllOrdersWithAndWithoutPreparing() throws {
        let validBytes = Data("{\"sessionId\":\"r5-02-trip-read_eio\",\"deletedAt\":1765000100}".utf8)
        try runR5_02Matrix(label: "read_eio", markerBytes: validBytes) { fs, _ in
            fs.failReadData = { url in
                url.path.contains("/Deleted/") ? NSError(domain: NSPOSIXErrorDomain, code: Int(EIO)) : nil
            }
        }
    }

    /// R5-02 #7: POSIX `EACCES` reading `Deleted/<sid>.deleted`.
    func testR5_02_07_MarkerReadEACCES_AllOrdersWithAndWithoutPreparing() throws {
        let validBytes = Data("{\"sessionId\":\"r5-02-trip-read_eacces\",\"deletedAt\":1765000100}".utf8)
        try runR5_02Matrix(label: "read_eacces", markerBytes: validBytes) { fs, _ in
            fs.failReadData = { url in
                url.path.contains("/Deleted/") ? NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES)) : nil
            }
        }
    }

    /// R5-02 #8: `Deleted/` directory itself unreadable (`EACCES` / `EIO`), including when `fileExists` returns `false`!
    func testR5_02_08_DeletedDirectoryUnreadable_AllOrdersWithAndWithoutPreparing() throws {
        let validBytes = Data("{\"sessionId\":\"r5-02-trip-dir_eacces\",\"deletedAt\":1765000100}".utf8)
        try runR5_02Matrix(label: "dir_eacces", markerBytes: validBytes) { fs, _ in
            // Simulate POSIX EACCES where fileExists(Deleted/) returns false AND contentsOfDirectory throws EACCES!
            fs.overrideFileExists = { url in
                url.lastPathComponent == "Deleted" ? false : nil
            }
            fs.failContentsOfDirectory = { url in
                url.lastPathComponent == "Deleted" ? NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES)) : nil
            }
            fs.failReadData = { url in
                url.path.contains("/Deleted/") ? NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES)) : nil
            }
        }
    }
}
