// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

import Foundation
import XCTest
@testable import NinebotDashCore

/// Codex Rev 6 Independent Audit P0 Regression Tests (iOS + Swift Core)
/// - R6-01 (P0): Once Step 2 (`Deleted/<sid>.deleted`) succeeds, Step 3 (`recorderStore.delete`)
///   failure MUST NEVER roll back `.preparing`, even when re-reading `Deleted/<sid>.deleted`
///   simultaneously fails with `EIO` (double-EIO fault). Covers both `deleteFormalTrip*` and
///   `discardDraft*(forceDiscardWholeTrip: true)`.
/// - R6-02a (P0): Idempotent repeat deletion / `ENOSPC` on retry MUST NEVER overwrite or roll back
///   an existing unfinished `.preparing`/`.committed` outbox record or its original attributed
///   `Deleted/<sid>.deleted` marker.
/// - R6-02b (P0): Unbinding or switching folders after a failed Step 3 deletion and retrying MUST
///   preserve the original folder's deletion attribution and promote its `.preparing` transaction
///   so rebinding the original folder completes remote deletion via both `syncNow` and `drainOutbox`
///   with zero resurrection.
///
/// Zero `sleep` calls. All cold-start recovery checks construct fresh Store / Outbox / Coordinator instances.
final class CodexRev6RegressionTests: XCTestCase {

    // MARK: - Fault-Injecting FileSystem

    private final class FaultingFileSystem: TripFileSystem, @unchecked Sendable {
        private let base = DefaultTripFileSystem()
        private let lock = NSLock()
        var failReadData: ((URL) -> Error?)?
        var failWriteAtomic: ((URL) -> Error?)?
        var failRemoveItem: ((URL) -> Error?)?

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
            .appendingPathComponent("NinebotDashRev6_\(label)_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeTrip(
        id: String,
        startedAt: TimeInterval = 1_766_000_000,
        note: String = "rev6-trip",
        updatedAt: TimeInterval? = nil
    ) -> RecordedTrip {
        let summary = CustomTripArchiveSummary(
            id: id,
            startedAt: startedAt,
            endedAt: startedAt + 600,
            distanceKm: 7.2,
            durationSec: 600,
            maxSpeedKmh: 45.0,
            avgSpeedKmh: 36.0,
            peakPowerWatts: 2600,
            peakRegenWatts: 480,
            consumedWh: 210,
            regenWh: 28,
            avgWhPerKm: 25.3,
            maxCellDeltaMv: 12,
            maxCellTempC: 32.0,
            maxMosTempC: 43.0,
            archiveReason: "manual",
            note: note,
            updatedAt: updatedAt ?? (startedAt + 600)
        )
        let points = [
            TripTrackPoint(timestamp: startedAt, latitude: 31.2304, longitude: 121.4737, altitudeMeters: 10, speedKmh: 22),
            TripTrackPoint(timestamp: startedAt + 300, latitude: 31.2355, longitude: 121.4810, altitudeMeters: 15, speedKmh: 40),
            TripTrackPoint(timestamp: startedAt + 600, latitude: 31.2410, longitude: 121.4870, altitudeMeters: 12, speedKmh: 20)
        ]
        return RecordedTrip(summary: summary, trackPoints: points)
    }

    private func pendingDeletionURL(outbox: TripSyncOutboxStore, sessionId: String, scopeId: String) -> URL {
        outbox.deletionsDir(scopeId: scopeId)
            .appendingPathComponent("\(TripFolderSyncEngine.sanitizeSessionId(sessionId)).\(TripSyncOutboxStore.pendingDeletionExtension)")
    }

    private func assertColdStartDeletesRemoteWithoutResurrection(
        localDir: URL,
        folderA: URL,
        scopeA: String,
        sid: String,
        useDrain: Bool,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let s2 = TripRecorderStore(storageDirectory: localDir)
        let o2 = TripSyncOutboxStore(storageDirectory: localDir)
        let c2 = TripDraftCoordinator(sessionHub: CustomRideSessionHub(), recorderStore: s2)
        _ = c2.performStartupRecoverySync()

        let reportA = useDrain
            ? TripFolderSyncEngine.drainOutbox(localStore: s2, folderURL: folderA, outboxStore: o2, syncScopeId: scopeA)
            : TripFolderSyncEngine.syncNow(localStore: s2, folderURL: folderA, outboxStore: o2, syncScopeId: scopeA)

        XCTAssertEqual(reportA.failedCount, 0, "Expected 0 sync failures (useDrain=\(useDrain))", file: file, line: line)
        XCTAssertEqual(reportA.deletedRemoteCount, 1, "Remote trip must be deleted (useDrain=\(useDrain))", file: file, line: line)
        XCTAssertTrue(TripRecorderStore(storageDirectory: folderA).loadAll().isEmpty, "Remote folder must have no trip", file: file, line: line)
        XCTAssertTrue(TripFolderSyncEngine.readTombstones(in: folderA).contains(sid), "Remote tombstone must exist", file: file, line: line)

        // Follow-up syncNow guarantees zero local resurrection
        let followUp = TripFolderSyncEngine.syncNow(localStore: s2, folderURL: folderA, outboxStore: o2, syncScopeId: scopeA)
        XCTAssertEqual(followUp.pulledCount, 0, "Follow-up sync must not resurrect deleted trip", file: file, line: line)
        XCTAssertTrue(s2.loadAll().isEmpty, "Local store must remain empty after follow-up sync", file: file, line: line)
    }

    // =========================================================================
    // MARK: - R6-01 (P0): Double-EIO (Step 3 EIO + Marker Read EIO) Never Rolls Back
    // =========================================================================

    func testR6_01_01_DoubleEIO_FormalDelete_NeverRollsBack_ColdStartDeletesRemoteWithoutResurrection() throws {
        for useDrain in [false, true] {
            let localDir = try makeTempDir("R6_01_01_Local_\(useDrain)")
            let folderA = try makeTempDir("R6_01_01_FolderA_\(useDrain)")
            defer {
                try? FileManager.default.removeItem(at: localDir)
                try? FileManager.default.removeItem(at: folderA)
            }

            let sid = "r6-01-formal-double-eio-\(useDrain)"
            let trip = makeTrip(id: sid)
            let scopeA = TripSyncOutboxStore.scopeId(for: folderA)

            // Process 1: Step 2 succeeds; Step 3 formal delete hits EIO AND reading Deleted/<sid>.deleted hits EIO.
            do {
                let fs = FaultingFileSystem()
                let s1 = TripRecorderStore(storageDirectory: localDir, fileSystem: fs)
                let o1 = TripSyncOutboxStore(storageDirectory: localDir, fileSystem: fs)
                let bindingA = TripCloudBindingState(initialScopeId: scopeA)
                let c1 = TripDraftCoordinator(sessionHub: CustomRideSessionHub(), recorderStore: s1)
                c1.setCloudDeletionTransactionHooks(o1.makeCloudDeletionTransactionHooks(bindingState: bindingA))

                _ = try s1.save(trip, bypassMinimumDistance: true, notifySyncHooks: false)
                try TripFolderSyncEngine.pushTrip(trip, to: folderA)

                var markerWritten = false
                fs.failWriteAtomic = { url in
                    if url.path.contains("/Deleted/") && url.lastPathComponent.hasSuffix(".deleted") {
                        markerWritten = true
                    }
                    return nil
                }
                fs.failRemoveItem = { url in
                    url.lastPathComponent.hasPrefix("trip_") ? NSError(domain: NSPOSIXErrorDomain, code: Int(EIO)) : nil
                }
                fs.failReadData = { url in
                    if markerWritten && url.path.contains("/Deleted/") && url.lastPathComponent.hasSuffix(".deleted") {
                        return NSError(domain: NSPOSIXErrorDomain, code: Int(EIO))
                    }
                    return nil
                }

                if case .success = c1.deleteFormalTripSync(sessionId: sid) {
                    XCTFail("Expected Step 3 EIO failure")
                }

                // Clear faults to inspect durable evidence on disk
                fs.failReadData = nil
                fs.failRemoveItem = nil
                fs.failWriteAtomic = nil

                let pendingURL = pendingDeletionURL(outbox: o1, sessionId: sid, scopeId: scopeA)
                XCTAssertTrue(FileManager.default.fileExists(atPath: pendingURL.path), "R6-01: .preparing MUST NOT be rolled back on double EIO")
                let markerURL = localDir.appendingPathComponent("Deleted").appendingPathComponent("\(sid).deleted")
                XCTAssertTrue(FileManager.default.fileExists(atPath: markerURL.path), "Deleted/<sid>.deleted must remain on disk")
            }

            // Process 2 (cold start): recovery + syncNow/drainOutbox deletes remote A without resurrection.
            assertColdStartDeletesRemoteWithoutResurrection(
                localDir: localDir,
                folderA: folderA,
                scopeA: scopeA,
                sid: sid,
                useDrain: useDrain
            )
        }
    }

    func testR6_01_02_DoubleEIO_WholeTripDiscard_NeverRollsBack_ColdStartDeletesRemoteWithoutResurrection() throws {
        for useDrain in [false, true] {
            let localDir = try makeTempDir("R6_01_02_Local_\(useDrain)")
            let folderA = try makeTempDir("R6_01_02_FolderA_\(useDrain)")
            defer {
                try? FileManager.default.removeItem(at: localDir)
                try? FileManager.default.removeItem(at: folderA)
            }

            let sid = "r6-01-discard-double-eio-\(useDrain)"
            let trip = makeTrip(id: sid)
            let scopeA = TripSyncOutboxStore.scopeId(for: folderA)

            do {
                let fs = FaultingFileSystem()
                let s1 = TripRecorderStore(storageDirectory: localDir, fileSystem: fs)
                let o1 = TripSyncOutboxStore(storageDirectory: localDir, fileSystem: fs)
                let bindingA = TripCloudBindingState(initialScopeId: scopeA)
                let c1 = TripDraftCoordinator(sessionHub: CustomRideSessionHub(), recorderStore: s1)
                c1.setCloudDeletionTransactionHooks(o1.makeCloudDeletionTransactionHooks(bindingState: bindingA))

                _ = try s1.save(trip, bypassMinimumDistance: true, notifySyncHooks: false)
                try TripFolderSyncEngine.pushTrip(trip, to: folderA)

                var markerWritten = false
                fs.failWriteAtomic = { url in
                    if url.path.contains("/Deleted/") && url.lastPathComponent.hasSuffix(".deleted") {
                        markerWritten = true
                    }
                    return nil
                }
                fs.failRemoveItem = { url in
                    url.lastPathComponent.hasPrefix("trip_") ? NSError(domain: NSPOSIXErrorDomain, code: Int(EIO)) : nil
                }
                fs.failReadData = { url in
                    if markerWritten && url.path.contains("/Deleted/") && url.lastPathComponent.hasSuffix(".deleted") {
                        return NSError(domain: NSPOSIXErrorDomain, code: Int(EIO))
                    }
                    return nil
                }

                if case .success = c1.discardDraftSync(sessionId: sid, forceDiscardWholeTrip: true) {
                    XCTFail("Expected Step 3 EIO failure on whole-trip discard")
                }

                fs.failReadData = nil
                fs.failRemoveItem = nil
                fs.failWriteAtomic = nil

                let pendingURL = pendingDeletionURL(outbox: o1, sessionId: sid, scopeId: scopeA)
                XCTAssertTrue(FileManager.default.fileExists(atPath: pendingURL.path), "R6-01: whole-trip discard MUST NOT roll back .preparing on double EIO")
            }

            assertColdStartDeletesRemoteWithoutResurrection(
                localDir: localDir,
                folderA: folderA,
                scopeA: scopeA,
                sid: sid,
                useDrain: useDrain
            )
        }
    }

    // =========================================================================
    // MARK: - R6-02a (P0): Retry ENOSPC Preserves Original Pending Deletion & Marker
    // =========================================================================

    func testR6_02a_01_RetryENOSPC_FormalDelete_PreservesOriginalPreparingAndMarker() throws {
        for useDrain in [false, true] {
            let localDir = try makeTempDir("R6_02a_01_Local_\(useDrain)")
            let folderA = try makeTempDir("R6_02a_01_FolderA_\(useDrain)")
            defer {
                try? FileManager.default.removeItem(at: localDir)
                try? FileManager.default.removeItem(at: folderA)
            }

            let sid = "r6-02a-formal-enospc-\(useDrain)"
            let trip = makeTrip(id: sid)
            let scopeA = TripSyncOutboxStore.scopeId(for: folderA)

            do {
                let fs = FaultingFileSystem()
                let s1 = TripRecorderStore(storageDirectory: localDir, fileSystem: fs)
                let o1 = TripSyncOutboxStore(storageDirectory: localDir, fileSystem: fs)
                let bindingA = TripCloudBindingState(initialScopeId: scopeA)
                let c1 = TripDraftCoordinator(sessionHub: CustomRideSessionHub(), recorderStore: s1)
                c1.setCloudDeletionTransactionHooks(o1.makeCloudDeletionTransactionHooks(bindingState: bindingA))

                _ = try s1.save(trip, bypassMinimumDistance: true, notifySyncHooks: false)
                try TripFolderSyncEngine.pushTrip(trip, to: folderA)

                // Attempt 1: Step 1.5 & Step 2 succeed, Step 3 fails with EIO.
                fs.failRemoveItem = { url in
                    url.lastPathComponent.hasPrefix("trip_") ? NSError(domain: NSPOSIXErrorDomain, code: Int(EIO)) : nil
                }
                if case .success = c1.deleteFormalTripSync(sessionId: sid) {
                    XCTFail("Expected Attempt 1 Step 3 failure")
                }

                let pendingURL = pendingDeletionURL(outbox: o1, sessionId: sid, scopeId: scopeA)
                let markerURL = localDir.appendingPathComponent("Deleted").appendingPathComponent("\(sid).deleted")
                let origPendingData = try Data(contentsOf: pendingURL)
                let origMarkerData = try Data(contentsOf: markerURL)

                // Attempt 2 (retry in same scope): Step 2 hits ENOSPC.
                fs.failRemoveItem = nil
                fs.failWriteAtomic = { url in
                    url.path.contains("/Deleted/") ? NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC)) : nil
                }
                if case .success = c1.deleteFormalTripSync(sessionId: sid) {
                    XCTFail("Expected Attempt 2 Step 2 ENOSPC failure")
                }

                // Original .preparing and Deleted/<sid>.deleted MUST remain byte-for-byte intact!
                XCTAssertEqual(try Data(contentsOf: pendingURL), origPendingData, "R6-02a: Retry ENOSPC must preserve original .preparing record intact")
                XCTAssertEqual(try Data(contentsOf: markerURL), origMarkerData, "R6-02a: Retry ENOSPC must preserve original Deleted/<sid>.deleted intact")
            }

            assertColdStartDeletesRemoteWithoutResurrection(
                localDir: localDir,
                folderA: folderA,
                scopeA: scopeA,
                sid: sid,
                useDrain: useDrain
            )
        }
    }

    func testR6_02a_02_RetryENOSPC_WholeTripDiscard_PreservesOriginalPreparingAndMarker() throws {
        for useDrain in [false, true] {
            let localDir = try makeTempDir("R6_02a_02_Local_\(useDrain)")
            let folderA = try makeTempDir("R6_02a_02_FolderA_\(useDrain)")
            defer {
                try? FileManager.default.removeItem(at: localDir)
                try? FileManager.default.removeItem(at: folderA)
            }

            let sid = "r6-02a-discard-enospc-\(useDrain)"
            let trip = makeTrip(id: sid)
            let scopeA = TripSyncOutboxStore.scopeId(for: folderA)

            do {
                let fs = FaultingFileSystem()
                let s1 = TripRecorderStore(storageDirectory: localDir, fileSystem: fs)
                let o1 = TripSyncOutboxStore(storageDirectory: localDir, fileSystem: fs)
                let bindingA = TripCloudBindingState(initialScopeId: scopeA)
                let c1 = TripDraftCoordinator(sessionHub: CustomRideSessionHub(), recorderStore: s1)
                c1.setCloudDeletionTransactionHooks(o1.makeCloudDeletionTransactionHooks(bindingState: bindingA))

                _ = try s1.save(trip, bypassMinimumDistance: true, notifySyncHooks: false)
                try TripFolderSyncEngine.pushTrip(trip, to: folderA)

                fs.failRemoveItem = { url in
                    url.lastPathComponent.hasPrefix("trip_") ? NSError(domain: NSPOSIXErrorDomain, code: Int(EIO)) : nil
                }
                if case .success = c1.discardDraftSync(sessionId: sid, forceDiscardWholeTrip: true) {
                    XCTFail("Expected Attempt 1 Step 3 failure")
                }

                let pendingURL = pendingDeletionURL(outbox: o1, sessionId: sid, scopeId: scopeA)
                let markerURL = localDir.appendingPathComponent("Deleted").appendingPathComponent("\(sid).deleted")
                let origPendingData = try Data(contentsOf: pendingURL)
                let origMarkerData = try Data(contentsOf: markerURL)

                fs.failRemoveItem = nil
                fs.failWriteAtomic = { url in
                    url.path.contains("/Deleted/") ? NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC)) : nil
                }
                if case .success = c1.discardDraftSync(sessionId: sid, forceDiscardWholeTrip: true) {
                    XCTFail("Expected Attempt 2 Step 2 ENOSPC failure")
                }

                XCTAssertEqual(try Data(contentsOf: pendingURL), origPendingData, "R6-02a whole-trip discard must preserve original .preparing")
                XCTAssertEqual(try Data(contentsOf: markerURL), origMarkerData, "R6-02a whole-trip discard must preserve original marker")
            }

            assertColdStartDeletesRemoteWithoutResurrection(
                localDir: localDir,
                folderA: folderA,
                scopeA: scopeA,
                sid: sid,
                useDrain: useDrain
            )
        }
    }

    // =========================================================================
    // MARK: - R6-02b (P0): Unbind / Switch Folder Then Retry Preserves Original Scope
    // =========================================================================

    func testR6_02b_01_UnbindThenRetry_FormalDelete_RebindDeletesRemoteWithoutResurrection() throws {
        for useDrain in [false, true] {
            let localDir = try makeTempDir("R6_02b_01_Local_\(useDrain)")
            let folderA = try makeTempDir("R6_02b_01_FolderA_\(useDrain)")
            defer {
                try? FileManager.default.removeItem(at: localDir)
                try? FileManager.default.removeItem(at: folderA)
            }

            let sid = "r6-02b-unbind-formal-\(useDrain)"
            let trip = makeTrip(id: sid)
            let scopeA = TripSyncOutboxStore.scopeId(for: folderA)

            do {
                let fs = FaultingFileSystem()
                let s1 = TripRecorderStore(storageDirectory: localDir, fileSystem: fs)
                let o1 = TripSyncOutboxStore(storageDirectory: localDir, fileSystem: fs)
                let binding = TripCloudBindingState(initialScopeId: scopeA)
                let c1 = TripDraftCoordinator(sessionHub: CustomRideSessionHub(), recorderStore: s1)
                c1.setCloudDeletionTransactionHooks(o1.makeCloudDeletionTransactionHooks(bindingState: binding))

                _ = try s1.save(trip, bypassMinimumDistance: true, notifySyncHooks: false)
                try TripFolderSyncEngine.pushTrip(trip, to: folderA)

                // Attempt 1 (bound to A): Step 3 fails with EIO.
                fs.failRemoveItem = { url in
                    url.lastPathComponent.hasPrefix("trip_") ? NSError(domain: NSPOSIXErrorDomain, code: Int(EIO)) : nil
                }
                if case .success = c1.deleteFormalTripSync(sessionId: sid) {
                    XCTFail("Expected Attempt 1 Step 3 failure")
                }

                // Unbind Folder A, then retry delete (succeeds locally).
                binding.update(scopeId: nil)
                fs.failRemoveItem = nil
                if case .failure(let err) = c1.deleteFormalTripSync(sessionId: sid) {
                    XCTFail("Expected unbound retry delete to succeed, got \(err)")
                }
                XCTAssertTrue(s1.loadAll().isEmpty)
            }

            // Rebind Folder A after cold start -> remote A MUST be deleted with 0 resurrection!
            assertColdStartDeletesRemoteWithoutResurrection(
                localDir: localDir,
                folderA: folderA,
                scopeA: scopeA,
                sid: sid,
                useDrain: useDrain
            )
        }
    }

    func testR6_02b_02_SwitchFolderThenRetry_FormalDelete_RebindDeletesRemoteWithoutResurrection() throws {
        for useDrain in [false, true] {
            let localDir = try makeTempDir("R6_02b_02_Local_\(useDrain)")
            let folderA = try makeTempDir("R6_02b_02_FolderA_\(useDrain)")
            let folderB = try makeTempDir("R6_02b_02_FolderB_\(useDrain)")
            defer {
                try? FileManager.default.removeItem(at: localDir)
                try? FileManager.default.removeItem(at: folderA)
                try? FileManager.default.removeItem(at: folderB)
            }

            let sid = "r6-02b-switch-formal-\(useDrain)"
            let trip = makeTrip(id: sid)
            let scopeA = TripSyncOutboxStore.scopeId(for: folderA)
            let scopeB = TripSyncOutboxStore.scopeId(for: folderB)

            do {
                let fs = FaultingFileSystem()
                let s1 = TripRecorderStore(storageDirectory: localDir, fileSystem: fs)
                let o1 = TripSyncOutboxStore(storageDirectory: localDir, fileSystem: fs)
                let binding = TripCloudBindingState(initialScopeId: scopeA)
                let c1 = TripDraftCoordinator(sessionHub: CustomRideSessionHub(), recorderStore: s1)
                c1.setCloudDeletionTransactionHooks(o1.makeCloudDeletionTransactionHooks(bindingState: binding))

                _ = try s1.save(trip, bypassMinimumDistance: true, notifySyncHooks: false)
                try TripFolderSyncEngine.pushTrip(trip, to: folderA)

                // Attempt 1 (bound to A): Step 3 fails with EIO.
                fs.failRemoveItem = { url in
                    url.lastPathComponent.hasPrefix("trip_") ? NSError(domain: NSPOSIXErrorDomain, code: Int(EIO)) : nil
                }
                if case .success = c1.deleteFormalTripSync(sessionId: sid) {
                    XCTFail("Expected Attempt 1 Step 3 failure")
                }

                // Switch to Folder B. Attempt 2 still fails at Step 3 -> Folder B rolled back, Folder A preserved!
                binding.update(scopeId: scopeB)
                if case .success = c1.deleteFormalTripSync(sessionId: sid) {
                    XCTFail("Expected Attempt 2 Step 3 failure")
                }
                XCTAssertFalse(
                    FileManager.default.fileExists(atPath: pendingDeletionURL(outbox: o1, sessionId: sid, scopeId: scopeB).path),
                    "Failed cross-scope retry should roll back Folder B's fresh .preparing"
                )
                XCTAssertTrue(
                    FileManager.default.fileExists(atPath: pendingDeletionURL(outbox: o1, sessionId: sid, scopeId: scopeA).path),
                    "Folder A's original .preparing must remain intact"
                )

                // Attempt 3 (still bound to B): Step 3 succeeds -> Folder A promoted to COMMITTED!
                fs.failRemoveItem = nil
                if case .failure(let err) = c1.deleteFormalTripSync(sessionId: sid) {
                    XCTFail("Expected Attempt 3 delete to succeed, got \(err)")
                }
                XCTAssertTrue(s1.loadAll().isEmpty)
            }

            // Rebind Folder A after cold start -> remote A MUST be deleted with 0 resurrection!
            assertColdStartDeletesRemoteWithoutResurrection(
                localDir: localDir,
                folderA: folderA,
                scopeA: scopeA,
                sid: sid,
                useDrain: useDrain
            )
        }
    }

    func testR6_02b_03_UnbindAndSwitchFolderThenRetry_WholeTripDiscard_RebindDeletesRemoteWithoutResurrection() throws {
        for switchToB in [false, true] {
            for useDrain in [false, true] {
                let localDir = try makeTempDir("R6_02b_03_Local_\(switchToB)_\(useDrain)")
                let folderA = try makeTempDir("R6_02b_03_FolderA_\(switchToB)_\(useDrain)")
                let folderB = try makeTempDir("R6_02b_03_FolderB_\(switchToB)_\(useDrain)")
                defer {
                    try? FileManager.default.removeItem(at: localDir)
                    try? FileManager.default.removeItem(at: folderA)
                    try? FileManager.default.removeItem(at: folderB)
                }

                let sid = "r6-02b-discard-\(switchToB)-\(useDrain)"
                let trip = makeTrip(id: sid)
                let scopeA = TripSyncOutboxStore.scopeId(for: folderA)
                let scopeB = TripSyncOutboxStore.scopeId(for: folderB)

                do {
                    let fs = FaultingFileSystem()
                    let s1 = TripRecorderStore(storageDirectory: localDir, fileSystem: fs)
                    let o1 = TripSyncOutboxStore(storageDirectory: localDir, fileSystem: fs)
                    let binding = TripCloudBindingState(initialScopeId: scopeA)
                    let c1 = TripDraftCoordinator(sessionHub: CustomRideSessionHub(), recorderStore: s1)
                    c1.setCloudDeletionTransactionHooks(o1.makeCloudDeletionTransactionHooks(bindingState: binding))

                    _ = try s1.save(trip, bypassMinimumDistance: true, notifySyncHooks: false)
                    try TripFolderSyncEngine.pushTrip(trip, to: folderA)

                    fs.failRemoveItem = { url in
                        url.lastPathComponent.hasPrefix("trip_") ? NSError(domain: NSPOSIXErrorDomain, code: Int(EIO)) : nil
                    }
                    if case .success = c1.discardDraftSync(sessionId: sid, forceDiscardWholeTrip: true) {
                        XCTFail("Expected Attempt 1 Step 3 failure")
                    }

                    binding.update(scopeId: switchToB ? scopeB : nil)
                    fs.failRemoveItem = nil
                    if case .failure(let err) = c1.discardDraftSync(sessionId: sid, forceDiscardWholeTrip: true) {
                        XCTFail("Expected retry whole-trip discard to succeed, got \(err)")
                    }
                    XCTAssertTrue(s1.loadAll().isEmpty)
                }

                assertColdStartDeletesRemoteWithoutResurrection(
                    localDir: localDir,
                    folderA: folderA,
                    scopeA: scopeA,
                    sid: sid,
                    useDrain: useDrain
                )
            }
        }
    }

    // =========================================================================
    // MARK: - Control Group: Fresh Step 2 Failure Rolls Back & Preserves Remote
    // =========================================================================

    func testR6_Control_FreshStep2ENOSPC_RollsBackPreparingAndPreservesLocalAndRemote() throws {
        for useDrain in [false, true] {
            let localDir = try makeTempDir("R6_Control_Local_\(useDrain)")
            let folderA = try makeTempDir("R6_Control_FolderA_\(useDrain)")
            defer {
                try? FileManager.default.removeItem(at: localDir)
                try? FileManager.default.removeItem(at: folderA)
            }

            let sid = "r6-control-fresh-enospc-\(useDrain)"
            let trip = makeTrip(id: sid, note: "control-preserved")
            let expectedHash = TripFolderSyncEngine.canonicalContentHashHex(trip)
            let scopeA = TripSyncOutboxStore.scopeId(for: folderA)

            do {
                let fs = FaultingFileSystem()
                let s1 = TripRecorderStore(storageDirectory: localDir, fileSystem: fs)
                let o1 = TripSyncOutboxStore(storageDirectory: localDir, fileSystem: fs)
                let binding = TripCloudBindingState(initialScopeId: scopeA)
                let c1 = TripDraftCoordinator(sessionHub: CustomRideSessionHub(), recorderStore: s1)
                c1.setCloudDeletionTransactionHooks(o1.makeCloudDeletionTransactionHooks(bindingState: binding))

                _ = try s1.save(trip, bypassMinimumDistance: true, notifySyncHooks: false)
                try TripFolderSyncEngine.pushTrip(trip, to: folderA)

                fs.failWriteAtomic = { url in
                    url.path.contains("/Deleted/") ? NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC)) : nil
                }
                if case .success = c1.deleteFormalTripSync(sessionId: sid) {
                    XCTFail("Expected fresh Step 2 ENOSPC failure")
                }

                let pendingURL = pendingDeletionURL(outbox: o1, sessionId: sid, scopeId: scopeA)
                XCTAssertFalse(FileManager.default.fileExists(atPath: pendingURL.path), "Fresh Step 2 failure MUST roll back .preparing")
                XCTAssertEqual(s1.loadAll().count, 1, "Local trip must remain intact")
            }

            let s2 = TripRecorderStore(storageDirectory: localDir)
            let o2 = TripSyncOutboxStore(storageDirectory: localDir)
            let c2 = TripDraftCoordinator(sessionHub: CustomRideSessionHub(), recorderStore: s2)
            _ = c2.performStartupRecoverySync()

            let report = useDrain
                ? TripFolderSyncEngine.drainOutbox(localStore: s2, folderURL: folderA, outboxStore: o2, syncScopeId: scopeA)
                : TripFolderSyncEngine.syncNow(localStore: s2, folderURL: folderA, outboxStore: o2, syncScopeId: scopeA)
            XCTAssertEqual(report.deletedRemoteCount, 0)

            let remoteTrips = TripRecorderStore(storageDirectory: folderA).loadAll()
            XCTAssertEqual(remoteTrips.count, 1)
            XCTAssertEqual(TripFolderSyncEngine.canonicalContentHashHex(remoteTrips[0]), expectedHash)
            XCTAssertFalse(TripFolderSyncEngine.readTombstones(in: folderA).contains(sid))
        }
    }
}
