// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

import Foundation
import XCTest
@testable import NinebotDashCore

/// Codex Rev 7 Independent Audit P0 Regression Tests (Swift + Core)
/// - R7-01 (P0): When an attributed deletion transaction for `scopeA` is unfinished (`Deleted/<sid>.deleted`
///   carries `scopeA` + `txA`), switching to `scopeB` and retrying MUST continue the original `scopeA`
///   attribution and MUST NEVER prepare, commit, rollback, or pollute `scopeB`'s Outbox or delete an
///   independent valid trip with the same `sessionId` in Folder B.
/// - Same-scope retry transaction identity: `prepare`, `commit`, `rollback`, `releaseActive`, and
///   `onCommitted` MUST use the exact same `transactionId` end-to-end across retries.
/// - Covers both `deleteFormalTripSync` and `discardDraftSync(forceDiscardWholeTrip: true)` across
///   both `syncNow` and `drainOutbox`, plus retry failure, process crash, unbind control, and repeat syncs.
///
/// Zero `sleep` calls. All cold-start recovery checks construct fresh Store / Outbox / Coordinator instances.
final class CodexRev7RegressionTests: XCTestCase {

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

    private struct HookEvent: Equatable, Sendable {
        let phase: String
        let scopeId: String?
        let transactionId: String
    }

    private final class HookEventRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var _events: [HookEvent] = []

        func record(_ phase: String, context: TripDeleteTransactionContext) {
            lock.withLock {
                _events.append(HookEvent(phase: phase, scopeId: context.scopeId, transactionId: context.transactionId))
            }
        }

        var events: [HookEvent] {
            lock.withLock { _events }
        }
    }

    // MARK: - Helpers

    private func makeTempDir(_ label: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("NinebotDashRev7_\(label)_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeTrip(
        id: String,
        startedAt: TimeInterval = 1_767_000_000,
        note: String,
        updatedAt: TimeInterval
    ) -> RecordedTrip {
        let summary = CustomTripArchiveSummary(
            id: id,
            startedAt: startedAt,
            endedAt: startedAt + 600,
            distanceKm: 8.4,
            durationSec: 600,
            maxSpeedKmh: 46.0,
            avgSpeedKmh: 37.5,
            peakPowerWatts: 2700,
            peakRegenWatts: 500,
            consumedWh: 225,
            regenWh: 30,
            avgWhPerKm: 26.8,
            maxCellDeltaMv: 11,
            maxCellTempC: 31.0,
            maxMosTempC: 42.0,
            archiveReason: "manual",
            note: note,
            updatedAt: updatedAt
        )
        let points = [
            TripTrackPoint(timestamp: startedAt, latitude: 31.2304, longitude: 121.4737, altitudeMeters: 10, speedKmh: 24),
            TripTrackPoint(timestamp: startedAt + 300, latitude: 31.2360, longitude: 121.4820, altitudeMeters: 16, speedKmh: 42),
            TripTrackPoint(timestamp: startedAt + 600, latitude: 31.2420, longitude: 121.4890, altitudeMeters: 12, speedKmh: 21)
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

    private func seedPreExistingOutboxForB(
        outbox: TripSyncOutboxStore,
        scopeB: String,
        otherSaveId: String,
        otherDelId: String,
        otherConfirmedId: String
    ) throws -> (saveBytes: Data, delBytes: Data) {
        try outbox.recordPendingSave(sessionId: otherSaveId, scopeId: scopeB)
        try outbox.preparePendingDeletion(sessionId: otherDelId, scopeId: scopeB, transactionId: "tx-b-preexisting-unrelated")
        outbox.releaseActivePreparedTransaction(sessionId: otherDelId, scopeId: scopeB, transactionId: "tx-b-preexisting-unrelated")
        try outbox.recordConfirmedDeletion(sessionId: otherConfirmedId, scopeId: scopeB)
        let saveBytes = try Data(contentsOf: pendingSaveURL(outbox: outbox, sessionId: otherSaveId, scopeId: scopeB))
        let delBytes = try Data(contentsOf: pendingDeletionURL(outbox: outbox, sessionId: otherDelId, scopeId: scopeB))
        return (saveBytes, delBytes)
    }

    private func assertFolderBIntactAndUnpolluted(
        localDir: URL,
        folderB: URL,
        scopeB: String,
        sid: String,
        expectedTripB: RecordedTrip,
        expectedHashB: String,
        otherSaveId: String,
        otherDelId: String,
        otherConfirmedId: String,
        expectedSaveBytesBeforeSync: Data? = nil,
        expectedDelBytesBeforeSync: Data? = nil,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        let outboxCheck = TripSyncOutboxStore(storageDirectory: localDir)
        let pendingDelURL = pendingDeletionURL(outbox: outboxCheck, sessionId: sid, scopeId: scopeB)
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: pendingDelURL.path),
            "R7-01: Folder B MUST NOT have pending deletion file for \(sid)",
            file: file,
            line: line
        )
        let confirmedB = try outboxCheck.loadConfirmedDeletions(scopeId: scopeB)
        XCTAssertFalse(
            confirmedB.contains(sid),
            "R7-01: Folder B MUST NOT have confirmed deletion for \(sid)",
            file: file,
            line: line
        )
        XCTAssertTrue(
            confirmedB.contains(otherConfirmedId),
            "R7-01: Folder B pre-existing confirmed deletion must remain intact",
            file: file,
            line: line
        )
        if let expectedSaveBytesBeforeSync {
            let actualSaveBytes = try Data(contentsOf: pendingSaveURL(outbox: outboxCheck, sessionId: otherSaveId, scopeId: scopeB))
            XCTAssertEqual(actualSaveBytes, expectedSaveBytesBeforeSync, "R7-01: Folder B pre-existing pending save must be byte-for-byte untouched", file: file, line: line)
        }
        if let expectedDelBytesBeforeSync {
            let actualDelBytes = try Data(contentsOf: pendingDeletionURL(outbox: outboxCheck, sessionId: otherDelId, scopeId: scopeB))
            XCTAssertEqual(actualDelBytes, expectedDelBytesBeforeSync, "R7-01: Folder B pre-existing pending deletion must be byte-for-byte untouched", file: file, line: line)
        }

        let remoteBTrips = TripRecorderStore(storageDirectory: folderB).loadAll()
        let remoteBMatch = remoteBTrips.first(where: { $0.id == sid })
        XCTAssertNotNil(remoteBMatch, "R7-01: Folder B independent valid trip \(sid) MUST still exist", file: file, line: line)
        if let remoteBMatch {
            XCTAssertEqual(
                TripFolderSyncEngine.canonicalContentHashHex(remoteBMatch),
                expectedHashB,
                "R7-01: Folder B trip canonicalContentHash MUST be unchanged",
                file: file,
                line: line
            )
            XCTAssertEqual(remoteBMatch.summary.note, expectedTripB.summary.note, file: file, line: line)
            XCTAssertEqual(remoteBMatch.summary.updatedAt, expectedTripB.summary.updatedAt, file: file, line: line)
        }
        XCTAssertFalse(
            TripFolderSyncEngine.readTombstones(in: folderB).contains(sid),
            "R7-01: Folder B MUST NOT have remote tombstone for \(sid)",
            file: file,
            line: line
        )
    }

    private func runSync(
        useDrain: Bool,
        localStore: TripRecorderStore,
        folderURL: URL,
        outboxStore: TripSyncOutboxStore,
        syncScopeId: String
    ) -> TripFolderSyncReport {
        useDrain
            ? TripFolderSyncEngine.drainOutbox(localStore: localStore, folderURL: folderURL, outboxStore: outboxStore, syncScopeId: syncScopeId)
            : TripFolderSyncEngine.syncNow(localStore: localStore, folderURL: folderURL, outboxStore: outboxStore, syncScopeId: syncScopeId)
    }

    private func performDeleteEntry(
        coordinator: TripDraftCoordinator,
        sessionId: String,
        useWholeTripDiscard: Bool
    ) -> Bool {
        if useWholeTripDiscard {
            if case .success = coordinator.discardDraftSync(sessionId: sessionId, forceDiscardWholeTrip: true) {
                return true
            }
            return false
        } else {
            if case .success = coordinator.deleteFormalTripSync(sessionId: sessionId) {
                return true
            }
            return false
        }
    }

    // =========================================================================
    // MARK: - R7-01 (P0): Switch Folder Retry Success (Formal & WholeTripDiscard × syncNow & drainOutbox)
    // =========================================================================

    func testR7_01_01_SwitchFolderRetrySuccess_FormalDelete_PreservesFolderBAndDeletesFolderA() throws {
        try runSwitchFolderRetrySuccessScenario(useWholeTripDiscard: false)
    }

    func testR7_01_02_SwitchFolderRetrySuccess_WholeTripDiscard_PreservesFolderBAndDeletesFolderA() throws {
        try runSwitchFolderRetrySuccessScenario(useWholeTripDiscard: true)
    }

    private func runSwitchFolderRetrySuccessScenario(useWholeTripDiscard: Bool) throws {
        for useDrain in [false, true] {
            let tag = "\(useWholeTripDiscard ? "Discard" : "Formal")_\(useDrain ? "Drain" : "SyncNow")"
            let localDir = try makeTempDir("R7_01_Success_\(tag)_Local")
            let folderA = try makeTempDir("R7_01_Success_\(tag)_FolderA")
            let folderB = try makeTempDir("R7_01_Success_\(tag)_FolderB")
            defer {
                try? FileManager.default.removeItem(at: localDir)
                try? FileManager.default.removeItem(at: folderA)
                try? FileManager.default.removeItem(at: folderB)
            }

            let sid = "r7-01-shared-sid-\(tag)"
            let t0: TimeInterval = 1_767_100_000
            let tripA = makeTrip(id: sid, startedAt: t0, note: "Folder A original trip", updatedAt: t0 + 600)
            let tripB = makeTrip(id: sid, startedAt: t0, note: "Folder B independent valid trip", updatedAt: t0 + 1600)
            let expectedHashB = TripFolderSyncEngine.canonicalContentHashHex(tripB)

            let otherSaveId = "b-unrelated-save-\(tag)"
            let otherDelId = "b-unrelated-del-\(tag)"
            let otherConfirmedId = "b-unrelated-confirmed-\(tag)"

            let scopeA = TripSyncOutboxStore.scopeId(for: folderA)
            let scopeB = TripSyncOutboxStore.scopeId(for: folderB)

            var preSaveBytes = Data()
            var preDelBytes = Data()

            do {
                let fs = FaultingFileSystem()
                let s1 = TripRecorderStore(storageDirectory: localDir, fileSystem: fs)
                let o1 = TripSyncOutboxStore(storageDirectory: localDir, fileSystem: fs)
                let binding = TripCloudBindingState(initialScopeId: scopeA)
                let c1 = TripDraftCoordinator(sessionHub: CustomRideSessionHub(), recorderStore: s1)
                c1.setCloudDeletionTransactionHooks(o1.makeCloudDeletionTransactionHooks(bindingState: binding))

                _ = try s1.save(tripA, bypassMinimumDistance: true, notifySyncHooks: false)
                try TripFolderSyncEngine.pushTrip(tripA, to: folderA)
                try TripFolderSyncEngine.pushTrip(tripB, to: folderB)

                let preB = try seedPreExistingOutboxForB(
                    outbox: o1,
                    scopeB: scopeB,
                    otherSaveId: otherSaveId,
                    otherDelId: otherDelId,
                    otherConfirmedId: otherConfirmedId
                )
                preSaveBytes = preB.saveBytes
                preDelBytes = preB.delBytes

                // 1. Delete under scopeA -> Step 3 EIO
                fs.failRemoveItem = { url in
                    url.lastPathComponent.hasPrefix("trip_") ? NSError(domain: NSPOSIXErrorDomain, code: Int(EIO)) : nil
                }
                XCTAssertFalse(
                    performDeleteEntry(coordinator: c1, sessionId: sid, useWholeTripDiscard: useWholeTripDiscard),
                    "Attempt 1 under scopeA should fail at Step 3"
                )

                // 2. Switch binding to scopeB and retry delete -> succeeds locally
                binding.update(scopeId: scopeB)
                fs.failRemoveItem = nil
                XCTAssertTrue(
                    performDeleteEntry(coordinator: c1, sessionId: sid, useWholeTripDiscard: useWholeTripDiscard),
                    "Attempt 2 under scopeB should succeed locally"
                )

                // 3. Immediately after retry: B MUST have zero pending/confirmed deletion for sid and pre-existing outbox untouched
                try assertFolderBIntactAndUnpolluted(
                    localDir: localDir,
                    folderB: folderB,
                    scopeB: scopeB,
                    sid: sid,
                    expectedTripB: tripB,
                    expectedHashB: expectedHashB,
                    otherSaveId: otherSaveId,
                    otherDelId: otherDelId,
                    otherConfirmedId: otherConfirmedId,
                    expectedSaveBytesBeforeSync: preSaveBytes,
                    expectedDelBytesBeforeSync: preDelBytes
                )

                // 4. Run B's syncNow / drainOutbox
                let reportB = runSync(useDrain: useDrain, localStore: s1, folderURL: folderB, outboxStore: o1, syncScopeId: scopeB)
                XCTAssertEqual(reportB.failedCount, 0)
                XCTAssertEqual(reportB.deletedRemoteCount, 0, "R7-01: Syncing B MUST NOT delete Folder B's independent trip")

                try assertFolderBIntactAndUnpolluted(
                    localDir: localDir,
                    folderB: folderB,
                    scopeB: scopeB,
                    sid: sid,
                    expectedTripB: tripB,
                    expectedHashB: expectedHashB,
                    otherSaveId: otherSaveId,
                    otherDelId: otherDelId,
                    otherConfirmedId: otherConfirmedId
                )
            }

            // 5. Cold start + rebind A -> A remote MUST be deleted & tombstone present, B remains intact
            let s2 = TripRecorderStore(storageDirectory: localDir)
            let o2 = TripSyncOutboxStore(storageDirectory: localDir)
            let c2 = TripDraftCoordinator(sessionHub: CustomRideSessionHub(), recorderStore: s2)
            _ = c2.performStartupRecoverySync()

            let reportA = runSync(useDrain: useDrain, localStore: s2, folderURL: folderA, outboxStore: o2, syncScopeId: scopeA)
            XCTAssertEqual(reportA.failedCount, 0)
            XCTAssertEqual(reportA.deletedRemoteCount, 1, "R7-01: Rebinding A MUST delete Folder A's trip")
            XCTAssertTrue(TripRecorderStore(storageDirectory: folderA).loadAll().isEmpty, "Folder A remote trip must be deleted")
            XCTAssertTrue(TripFolderSyncEngine.readTombstones(in: folderA).contains(sid), "Folder A remote tombstone must exist")

            // 6. Repeat sync on both A and B -> invariants MUST keep holding
            let repeatA = TripFolderSyncEngine.syncNow(localStore: s2, folderURL: folderA, outboxStore: o2, syncScopeId: scopeA)
            XCTAssertEqual(repeatA.failedCount, 0)
            XCTAssertEqual(repeatA.pulledCount, 0)
            XCTAssertTrue(TripRecorderStore(storageDirectory: folderA).loadAll().isEmpty)
            XCTAssertTrue(TripFolderSyncEngine.readTombstones(in: folderA).contains(sid))

            let repeatB = runSync(useDrain: useDrain, localStore: s2, folderURL: folderB, outboxStore: o2, syncScopeId: scopeB)
            XCTAssertEqual(repeatB.failedCount, 0)
            XCTAssertEqual(repeatB.deletedRemoteCount, 0)
            try assertFolderBIntactAndUnpolluted(
                localDir: localDir,
                folderB: folderB,
                scopeB: scopeB,
                sid: sid,
                expectedTripB: tripB,
                expectedHashB: expectedHashB,
                otherSaveId: otherSaveId,
                otherDelId: otherDelId,
                otherConfirmedId: otherConfirmedId
            )
        }
    }

    // =========================================================================
    // MARK: - R7-01 (P0): Switch Folder Retry Failure (Step 3 EIO again)
    // =========================================================================

    func testR7_01_03_SwitchFolderRetryFailure_FormalAndDiscard_ZeroContaminationInB_RebindADeletesA() throws {
        for useWholeTripDiscard in [false, true] {
            for useDrain in [false, true] {
                let tag = "\(useWholeTripDiscard ? "Discard" : "Formal")_\(useDrain ? "Drain" : "SyncNow")"
                let localDir = try makeTempDir("R7_01_RetryFail_\(tag)_Local")
                let folderA = try makeTempDir("R7_01_RetryFail_\(tag)_FolderA")
                let folderB = try makeTempDir("R7_01_RetryFail_\(tag)_FolderB")
                defer {
                    try? FileManager.default.removeItem(at: localDir)
                    try? FileManager.default.removeItem(at: folderA)
                    try? FileManager.default.removeItem(at: folderB)
                }

                let sid = "r7-01-retryfail-\(tag)"
                let t0: TimeInterval = 1_767_200_000
                let tripA = makeTrip(id: sid, startedAt: t0, note: "Folder A trip", updatedAt: t0 + 600)
                let tripB = makeTrip(id: sid, startedAt: t0, note: "Folder B valid trip", updatedAt: t0 + 1800)
                let expectedHashB = TripFolderSyncEngine.canonicalContentHashHex(tripB)

                let otherSaveId = "b-fail-save-\(tag)"
                let otherDelId = "b-fail-del-\(tag)"
                let otherConfirmedId = "b-fail-confirmed-\(tag)"

                let scopeA = TripSyncOutboxStore.scopeId(for: folderA)
                let scopeB = TripSyncOutboxStore.scopeId(for: folderB)

                do {
                    let fs = FaultingFileSystem()
                    let s1 = TripRecorderStore(storageDirectory: localDir, fileSystem: fs)
                    let o1 = TripSyncOutboxStore(storageDirectory: localDir, fileSystem: fs)
                    let binding = TripCloudBindingState(initialScopeId: scopeA)
                    let c1 = TripDraftCoordinator(sessionHub: CustomRideSessionHub(), recorderStore: s1)
                    c1.setCloudDeletionTransactionHooks(o1.makeCloudDeletionTransactionHooks(bindingState: binding))

                    _ = try s1.save(tripA, bypassMinimumDistance: true, notifySyncHooks: false)
                    try TripFolderSyncEngine.pushTrip(tripA, to: folderA)
                    try TripFolderSyncEngine.pushTrip(tripB, to: folderB)

                    let preB = try seedPreExistingOutboxForB(
                        outbox: o1,
                        scopeB: scopeB,
                        otherSaveId: otherSaveId,
                        otherDelId: otherDelId,
                        otherConfirmedId: otherConfirmedId
                    )

                    // Attempt 1 under A: Step 3 EIO
                    fs.failRemoveItem = { url in
                        url.lastPathComponent.hasPrefix("trip_") ? NSError(domain: NSPOSIXErrorDomain, code: Int(EIO)) : nil
                    }
                    XCTAssertFalse(performDeleteEntry(coordinator: c1, sessionId: sid, useWholeTripDiscard: useWholeTripDiscard))

                    // Switch to B and retry -> STILL Step 3 EIO
                    binding.update(scopeId: scopeB)
                    XCTAssertFalse(performDeleteEntry(coordinator: c1, sessionId: sid, useWholeTripDiscard: useWholeTripDiscard))

                    // B MUST remain completely unpolluted
                    try assertFolderBIntactAndUnpolluted(
                        localDir: localDir,
                        folderB: folderB,
                        scopeB: scopeB,
                        sid: sid,
                        expectedTripB: tripB,
                        expectedHashB: expectedHashB,
                        otherSaveId: otherSaveId,
                        otherDelId: otherDelId,
                        otherConfirmedId: otherConfirmedId,
                        expectedSaveBytesBeforeSync: preB.saveBytes,
                        expectedDelBytesBeforeSync: preB.delBytes
                    )

                    // Sync B while local trip still has A's deletion marker -> B must NOT delete tripB
                    fs.failRemoveItem = nil
                    let reportB = runSync(useDrain: useDrain, localStore: s1, folderURL: folderB, outboxStore: o1, syncScopeId: scopeB)
                    XCTAssertEqual(reportB.failedCount, 0)
                    XCTAssertEqual(reportB.deletedRemoteCount, 0)
                    try assertFolderBIntactAndUnpolluted(
                        localDir: localDir,
                        folderB: folderB,
                        scopeB: scopeB,
                        sid: sid,
                        expectedTripB: tripB,
                        expectedHashB: expectedHashB,
                        otherSaveId: otherSaveId,
                        otherDelId: otherDelId,
                        otherConfirmedId: otherConfirmedId
                    )
                }

                // Cold start + rebind A -> startup recovery finishes local delete + promotes A -> A remote deleted
                let s2 = TripRecorderStore(storageDirectory: localDir)
                let o2 = TripSyncOutboxStore(storageDirectory: localDir)
                let c2 = TripDraftCoordinator(sessionHub: CustomRideSessionHub(), recorderStore: s2)
                _ = c2.performStartupRecoverySync()

                let reportA = runSync(useDrain: useDrain, localStore: s2, folderURL: folderA, outboxStore: o2, syncScopeId: scopeA)
                XCTAssertEqual(reportA.failedCount, 0)
                XCTAssertEqual(reportA.deletedRemoteCount, 1)
                XCTAssertTrue(TripRecorderStore(storageDirectory: folderA).loadAll().isEmpty)
                XCTAssertTrue(TripFolderSyncEngine.readTombstones(in: folderA).contains(sid))

                // Repeat sync on B -> still intact
                let repeatB = runSync(useDrain: useDrain, localStore: s2, folderURL: folderB, outboxStore: o2, syncScopeId: scopeB)
                XCTAssertEqual(repeatB.failedCount, 0)
                XCTAssertEqual(repeatB.deletedRemoteCount, 0)
                try assertFolderBIntactAndUnpolluted(
                    localDir: localDir,
                    folderB: folderB,
                    scopeB: scopeB,
                    sid: sid,
                    expectedTripB: tripB,
                    expectedHashB: expectedHashB,
                    otherSaveId: otherSaveId,
                    otherDelId: otherDelId,
                    otherConfirmedId: otherConfirmedId
                )
            }
        }
    }

    // =========================================================================
    // MARK: - R7-01 (P0): Process Interruption / Cold Start After Switch to B
    // =========================================================================

    func testR7_01_04_SwitchFolderProcessInterrupted_ZeroContaminationInB_RebindADeletesA() throws {
        for useWholeTripDiscard in [false, true] {
            for useDrain in [false, true] {
                let tag = "\(useWholeTripDiscard ? "Discard" : "Formal")_\(useDrain ? "Drain" : "SyncNow")"
                let localDir = try makeTempDir("R7_01_Crash_\(tag)_Local")
                let folderA = try makeTempDir("R7_01_Crash_\(tag)_FolderA")
                let folderB = try makeTempDir("R7_01_Crash_\(tag)_FolderB")
                defer {
                    try? FileManager.default.removeItem(at: localDir)
                    try? FileManager.default.removeItem(at: folderA)
                    try? FileManager.default.removeItem(at: folderB)
                }

                let sid = "r7-01-crash-\(tag)"
                let t0: TimeInterval = 1_767_300_000
                let tripA = makeTrip(id: sid, startedAt: t0, note: "Folder A crash trip", updatedAt: t0 + 600)
                let tripB = makeTrip(id: sid, startedAt: t0, note: "Folder B intact trip", updatedAt: t0 + 2000)
                let expectedHashB = TripFolderSyncEngine.canonicalContentHashHex(tripB)

                let otherSaveId = "b-crash-save-\(tag)"
                let otherDelId = "b-crash-del-\(tag)"
                let otherConfirmedId = "b-crash-confirmed-\(tag)"

                let scopeA = TripSyncOutboxStore.scopeId(for: folderA)
                let scopeB = TripSyncOutboxStore.scopeId(for: folderB)

                // Process 1: A delete Step 3 EIO, then process dies before retry
                do {
                    let fs = FaultingFileSystem()
                    let s1 = TripRecorderStore(storageDirectory: localDir, fileSystem: fs)
                    let o1 = TripSyncOutboxStore(storageDirectory: localDir, fileSystem: fs)
                    let binding = TripCloudBindingState(initialScopeId: scopeA)
                    let c1 = TripDraftCoordinator(sessionHub: CustomRideSessionHub(), recorderStore: s1)
                    c1.setCloudDeletionTransactionHooks(o1.makeCloudDeletionTransactionHooks(bindingState: binding))

                    _ = try s1.save(tripA, bypassMinimumDistance: true, notifySyncHooks: false)
                    try TripFolderSyncEngine.pushTrip(tripA, to: folderA)
                    try TripFolderSyncEngine.pushTrip(tripB, to: folderB)
                    _ = try seedPreExistingOutboxForB(
                        outbox: o1,
                        scopeB: scopeB,
                        otherSaveId: otherSaveId,
                        otherDelId: otherDelId,
                        otherConfirmedId: otherConfirmedId
                    )

                    fs.failRemoveItem = { url in
                        url.lastPathComponent.hasPrefix("trip_") ? NSError(domain: NSPOSIXErrorDomain, code: Int(EIO)) : nil
                    }
                    XCTAssertFalse(performDeleteEntry(coordinator: c1, sessionId: sid, useWholeTripDiscard: useWholeTripDiscard))
                }

                // Process 2 (cold start while bound to B): startup recovery runs, then syncs B
                do {
                    let s2 = TripRecorderStore(storageDirectory: localDir)
                    let o2 = TripSyncOutboxStore(storageDirectory: localDir)
                    let c2 = TripDraftCoordinator(sessionHub: CustomRideSessionHub(), recorderStore: s2)
                    let rec = c2.performStartupRecoverySync()
                    XCTAssertTrue(rec.errors.isEmpty)

                    let reportB = runSync(useDrain: useDrain, localStore: s2, folderURL: folderB, outboxStore: o2, syncScopeId: scopeB)
                    XCTAssertEqual(reportB.failedCount, 0)
                    XCTAssertEqual(reportB.deletedRemoteCount, 0)
                    try assertFolderBIntactAndUnpolluted(
                        localDir: localDir,
                        folderB: folderB,
                        scopeB: scopeB,
                        sid: sid,
                        expectedTripB: tripB,
                        expectedHashB: expectedHashB,
                        otherSaveId: otherSaveId,
                        otherDelId: otherDelId,
                        otherConfirmedId: otherConfirmedId
                    )
                }

                // Process 3 (cold start rebound to A): A remote MUST be deleted; B stays intact
                do {
                    let s3 = TripRecorderStore(storageDirectory: localDir)
                    let o3 = TripSyncOutboxStore(storageDirectory: localDir)
                    let c3 = TripDraftCoordinator(sessionHub: CustomRideSessionHub(), recorderStore: s3)
                    _ = c3.performStartupRecoverySync()

                    let reportA = runSync(useDrain: useDrain, localStore: s3, folderURL: folderA, outboxStore: o3, syncScopeId: scopeA)
                    XCTAssertEqual(reportA.failedCount, 0)
                    XCTAssertEqual(reportA.deletedRemoteCount, 1)
                    XCTAssertTrue(TripRecorderStore(storageDirectory: folderA).loadAll().isEmpty)
                    XCTAssertTrue(TripFolderSyncEngine.readTombstones(in: folderA).contains(sid))

                    try assertFolderBIntactAndUnpolluted(
                        localDir: localDir,
                        folderB: folderB,
                        scopeB: scopeB,
                        sid: sid,
                        expectedTripB: tripB,
                        expectedHashB: expectedHashB,
                        otherSaveId: otherSaveId,
                        otherDelId: otherDelId,
                        otherConfirmedId: otherConfirmedId
                    )
                }
            }
        }
    }

    // =========================================================================
    // MARK: - R7-01 Control: Unbind Then Retry, Sync B, Rebind A
    // =========================================================================

    func testR7_01_05_UnbindControl_FormalAndDiscard_ThenBindBAndRebindA_PreservesBAndDeletesA() throws {
        for useWholeTripDiscard in [false, true] {
            for useDrain in [false, true] {
                let tag = "\(useWholeTripDiscard ? "Discard" : "Formal")_\(useDrain ? "Drain" : "SyncNow")"
                let localDir = try makeTempDir("R7_01_Unbind_\(tag)_Local")
                let folderA = try makeTempDir("R7_01_Unbind_\(tag)_FolderA")
                let folderB = try makeTempDir("R7_01_Unbind_\(tag)_FolderB")
                defer {
                    try? FileManager.default.removeItem(at: localDir)
                    try? FileManager.default.removeItem(at: folderA)
                    try? FileManager.default.removeItem(at: folderB)
                }

                let sid = "r7-01-unbind-\(tag)"
                let t0: TimeInterval = 1_767_400_000
                let tripA = makeTrip(id: sid, startedAt: t0, note: "Folder A unbind trip", updatedAt: t0 + 600)
                let tripB = makeTrip(id: sid, startedAt: t0, note: "Folder B unbind-control trip", updatedAt: t0 + 2200)
                let expectedHashB = TripFolderSyncEngine.canonicalContentHashHex(tripB)

                let otherSaveId = "b-unbind-save-\(tag)"
                let otherDelId = "b-unbind-del-\(tag)"
                let otherConfirmedId = "b-unbind-confirmed-\(tag)"

                let scopeA = TripSyncOutboxStore.scopeId(for: folderA)
                let scopeB = TripSyncOutboxStore.scopeId(for: folderB)

                do {
                    let fs = FaultingFileSystem()
                    let s1 = TripRecorderStore(storageDirectory: localDir, fileSystem: fs)
                    let o1 = TripSyncOutboxStore(storageDirectory: localDir, fileSystem: fs)
                    let binding = TripCloudBindingState(initialScopeId: scopeA)
                    let c1 = TripDraftCoordinator(sessionHub: CustomRideSessionHub(), recorderStore: s1)
                    c1.setCloudDeletionTransactionHooks(o1.makeCloudDeletionTransactionHooks(bindingState: binding))

                    _ = try s1.save(tripA, bypassMinimumDistance: true, notifySyncHooks: false)
                    try TripFolderSyncEngine.pushTrip(tripA, to: folderA)
                    try TripFolderSyncEngine.pushTrip(tripB, to: folderB)
                    let preB = try seedPreExistingOutboxForB(
                        outbox: o1,
                        scopeB: scopeB,
                        otherSaveId: otherSaveId,
                        otherDelId: otherDelId,
                        otherConfirmedId: otherConfirmedId
                    )

                    // Attempt 1 under A: Step 3 EIO
                    fs.failRemoveItem = { url in
                        url.lastPathComponent.hasPrefix("trip_") ? NSError(domain: NSPOSIXErrorDomain, code: Int(EIO)) : nil
                    }
                    XCTAssertFalse(performDeleteEntry(coordinator: c1, sessionId: sid, useWholeTripDiscard: useWholeTripDiscard))

                    // Unbind -> retry succeeds locally
                    binding.update(scopeId: nil)
                    fs.failRemoveItem = nil
                    XCTAssertTrue(performDeleteEntry(coordinator: c1, sessionId: sid, useWholeTripDiscard: useWholeTripDiscard))

                    // Bind B and sync B -> B must remain intact
                    binding.update(scopeId: scopeB)
                    try assertFolderBIntactAndUnpolluted(
                        localDir: localDir,
                        folderB: folderB,
                        scopeB: scopeB,
                        sid: sid,
                        expectedTripB: tripB,
                        expectedHashB: expectedHashB,
                        otherSaveId: otherSaveId,
                        otherDelId: otherDelId,
                        otherConfirmedId: otherConfirmedId,
                        expectedSaveBytesBeforeSync: preB.saveBytes,
                        expectedDelBytesBeforeSync: preB.delBytes
                    )
                    let reportB = runSync(useDrain: useDrain, localStore: s1, folderURL: folderB, outboxStore: o1, syncScopeId: scopeB)
                    XCTAssertEqual(reportB.failedCount, 0)
                    XCTAssertEqual(reportB.deletedRemoteCount, 0)
                }

                // Cold start + rebind A -> A remote deleted, B intact
                let s2 = TripRecorderStore(storageDirectory: localDir)
                let o2 = TripSyncOutboxStore(storageDirectory: localDir)
                let c2 = TripDraftCoordinator(sessionHub: CustomRideSessionHub(), recorderStore: s2)
                _ = c2.performStartupRecoverySync()

                let reportA = runSync(useDrain: useDrain, localStore: s2, folderURL: folderA, outboxStore: o2, syncScopeId: scopeA)
                XCTAssertEqual(reportA.failedCount, 0)
                XCTAssertEqual(reportA.deletedRemoteCount, 1)
                XCTAssertTrue(TripRecorderStore(storageDirectory: folderA).loadAll().isEmpty)
                XCTAssertTrue(TripFolderSyncEngine.readTombstones(in: folderA).contains(sid))

                try assertFolderBIntactAndUnpolluted(
                    localDir: localDir,
                    folderB: folderB,
                    scopeB: scopeB,
                    sid: sid,
                    expectedTripB: tripB,
                    expectedHashB: expectedHashB,
                    otherSaveId: otherSaveId,
                    otherDelId: otherDelId,
                    otherConfirmedId: otherConfirmedId
                )
            }
        }
    }

    // =========================================================================
    // MARK: - R7-01: Same-Scope TransactionId Consistency & Cross-Scope Zero-Hook Audit
    // =========================================================================

    func testR7_01_06_SameScopeRetry_TransactionIdConsistency_AcrossPrepareCommitRollbackReleaseActive() throws {
        for useWholeTripDiscard in [false, true] {
            let tag = useWholeTripDiscard ? "Discard" : "Formal"
            let localDir = try makeTempDir("R7_01_TxId_\(tag)_Local")
            let folderA = try makeTempDir("R7_01_TxId_\(tag)_FolderA")
            let folderB = try makeTempDir("R7_01_TxId_\(tag)_FolderB")
            defer {
                try? FileManager.default.removeItem(at: localDir)
                try? FileManager.default.removeItem(at: folderA)
                try? FileManager.default.removeItem(at: folderB)
            }

            let scopeA = TripSyncOutboxStore.scopeId(for: folderA)
            let scopeB = TripSyncOutboxStore.scopeId(for: folderB)

            // Subcase 1: Same-scope retries (Step 3 EIO -> Step 2 ENOSPC -> Step 3 EIO -> Success)
            do {
                let sid = "r7-01-same-scope-txid-\(tag)"
                let trip = makeTrip(id: sid, note: "same-scope-txid", updatedAt: 1_767_500_600)
                let fs = FaultingFileSystem()
                let s1 = TripRecorderStore(storageDirectory: localDir, fileSystem: fs)
                let o1 = TripSyncOutboxStore(storageDirectory: localDir, fileSystem: fs)
                let binding = TripCloudBindingState(initialScopeId: scopeA)
                let recorder = HookEventRecorder()

                let baseHooks = o1.makeCloudDeletionTransactionHooks(bindingState: binding) { ctx, _ in
                    recorder.record("onCommitted", context: ctx)
                }
                let spyHooks = TripDraftCoordinator.CloudDeletionTransactionHooks(
                    begin: { sessionId in baseHooks.begin(sessionId) },
                    prepare: { ctx in
                        recorder.record("prepare", context: ctx)
                        try baseHooks.prepare(ctx)
                    },
                    commit: { ctx in
                        recorder.record("commit", context: ctx)
                        try baseHooks.commit(ctx)
                    },
                    rollback: { ctx in
                        recorder.record("rollback", context: ctx)
                        baseHooks.rollback(ctx)
                    },
                    releaseActive: { ctx in
                        recorder.record("releaseActive", context: ctx)
                        baseHooks.releaseActive?(ctx)
                    }
                )

                let c1 = TripDraftCoordinator(sessionHub: CustomRideSessionHub(), recorderStore: s1)
                c1.setCloudDeletionTransactionHooks(spyHooks)
                _ = try s1.save(trip, bypassMinimumDistance: true, notifySyncHooks: false)

                // Attempt 1: Step 3 EIO
                fs.failRemoveItem = { url in
                    url.lastPathComponent.hasPrefix("trip_") ? NSError(domain: NSPOSIXErrorDomain, code: Int(EIO)) : nil
                }
                XCTAssertFalse(performDeleteEntry(coordinator: c1, sessionId: sid, useWholeTripDiscard: useWholeTripDiscard))

                let firstPrepare = try XCTUnwrap(recorder.events.first(where: { $0.phase == "prepare" }))
                let origTx = firstPrepare.transactionId
                XCTAssertFalse(origTx.isEmpty)

                let pendingURL = pendingDeletionURL(outbox: o1, sessionId: sid, scopeId: scopeA)
                let markerURL = localDir.appendingPathComponent("Deleted").appendingPathComponent("\(sid).deleted")
                let origPendingBytes = try Data(contentsOf: pendingURL)
                let origMarkerBytes = try Data(contentsOf: markerURL)

                // Attempt 2: Step 2 ENOSPC (same scope) -> MUST NOT rollback, MUST releaseActive with origTx
                fs.failRemoveItem = nil
                fs.failWriteAtomic = { url in
                    url.path.contains("/Deleted/") ? NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC)) : nil
                }
                XCTAssertFalse(performDeleteEntry(coordinator: c1, sessionId: sid, useWholeTripDiscard: useWholeTripDiscard))
                XCTAssertEqual(try Data(contentsOf: pendingURL), origPendingBytes, "Same-scope Step 2 ENOSPC must preserve .preparing byte-for-byte")
                XCTAssertEqual(try Data(contentsOf: markerURL), origMarkerBytes, "Same-scope Step 2 ENOSPC must preserve Deleted marker byte-for-byte")

                // Attempt 3: Step 3 EIO again -> MUST prepare & releaseActive with origTx
                fs.failWriteAtomic = nil
                fs.failRemoveItem = { url in
                    url.lastPathComponent.hasPrefix("trip_") ? NSError(domain: NSPOSIXErrorDomain, code: Int(EIO)) : nil
                }
                XCTAssertFalse(performDeleteEntry(coordinator: c1, sessionId: sid, useWholeTripDiscard: useWholeTripDiscard))

                // Attempt 4: Success -> MUST prepare, commit, onCommitted ALL with origTx
                fs.failRemoveItem = nil
                XCTAssertTrue(performDeleteEntry(coordinator: c1, sessionId: sid, useWholeTripDiscard: useWholeTripDiscard))

                let events = recorder.events
                XCTAssertTrue(events.filter({ $0.phase == "rollback" }).isEmpty, "Same-scope retries after Step 2 must NEVER call rollback")
                XCTAssertEqual(events.filter({ $0.phase == "prepare" }).count, 4)
                XCTAssertEqual(events.filter({ $0.phase == "releaseActive" }).count, 3)
                XCTAssertEqual(events.filter({ $0.phase == "commit" }).count, 1)
                XCTAssertEqual(events.filter({ $0.phase == "onCommitted" }).count, 1)

                for event in events {
                    XCTAssertEqual(event.scopeId, scopeA, "All same-scope hook events must target scopeA")
                    XCTAssertEqual(
                        event.transactionId,
                        origTx,
                        "R7-01: Hook event \(event.phase) used drifted transactionId \(event.transactionId) instead of original \(origTx)"
                    )
                }

                // Verify on-disk .pending_delete carries committed phase with exact origTx
                let committedData = try Data(contentsOf: pendingURL)
                let committedObj = try XCTUnwrap(try JSONSerialization.jsonObject(with: committedData) as? [String: Any])
                XCTAssertEqual(committedObj["phase"] as? String, "committed")
                XCTAssertEqual(committedObj["transactionId"] as? String, origTx)
            }

            // Subcase 2 (Control): Fresh deletion Step 2 ENOSPC -> rollback MUST receive same transactionId as prepare
            do {
                let sid = "r7-01-fresh-rollback-\(tag)"
                let trip = makeTrip(id: sid, note: "fresh-rollback", updatedAt: 1_767_501_600)
                let fs = FaultingFileSystem()
                let s1 = TripRecorderStore(storageDirectory: localDir, fileSystem: fs)
                let o1 = TripSyncOutboxStore(storageDirectory: localDir, fileSystem: fs)
                let binding = TripCloudBindingState(initialScopeId: scopeA)
                let recorder = HookEventRecorder()

                let baseHooks = o1.makeCloudDeletionTransactionHooks(bindingState: binding)
                let spyHooks = TripDraftCoordinator.CloudDeletionTransactionHooks(
                    begin: { sessionId in baseHooks.begin(sessionId) },
                    prepare: { ctx in
                        recorder.record("prepare", context: ctx)
                        try baseHooks.prepare(ctx)
                    },
                    commit: { ctx in
                        recorder.record("commit", context: ctx)
                        try baseHooks.commit(ctx)
                    },
                    rollback: { ctx in
                        recorder.record("rollback", context: ctx)
                        baseHooks.rollback(ctx)
                    },
                    releaseActive: { ctx in
                        recorder.record("releaseActive", context: ctx)
                        baseHooks.releaseActive?(ctx)
                    }
                )

                let c1 = TripDraftCoordinator(sessionHub: CustomRideSessionHub(), recorderStore: s1)
                c1.setCloudDeletionTransactionHooks(spyHooks)
                _ = try s1.save(trip, bypassMinimumDistance: true, notifySyncHooks: false)

                fs.failWriteAtomic = { url in
                    url.path.contains("/Deleted/") ? NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC)) : nil
                }
                XCTAssertFalse(performDeleteEntry(coordinator: c1, sessionId: sid, useWholeTripDiscard: useWholeTripDiscard))

                let prep = try XCTUnwrap(recorder.events.first(where: { $0.phase == "prepare" }))
                let rb = try XCTUnwrap(recorder.events.first(where: { $0.phase == "rollback" }))
                XCTAssertEqual(prep.transactionId, rb.transactionId, "Fresh Step 2 failure rollback must use prepare's exact transactionId")
                XCTAssertFalse(FileManager.default.fileExists(atPath: pendingDeletionURL(outbox: o1, sessionId: sid, scopeId: scopeA).path))
            }

            // Subcase 3: Cross-scope retry spy verification -> ZERO prepare/commit/rollback/releaseActive on scopeB
            do {
                let sid = "r7-01-cross-scope-spy-\(tag)"
                let trip = makeTrip(id: sid, note: "cross-scope-spy", updatedAt: 1_767_502_600)
                let fs = FaultingFileSystem()
                let s1 = TripRecorderStore(storageDirectory: localDir, fileSystem: fs)
                let o1 = TripSyncOutboxStore(storageDirectory: localDir, fileSystem: fs)
                let binding = TripCloudBindingState(initialScopeId: scopeA)
                let recorder = HookEventRecorder()

                let baseHooks = o1.makeCloudDeletionTransactionHooks(bindingState: binding) { ctx, _ in
                    recorder.record("onCommitted", context: ctx)
                }
                let spyHooks = TripDraftCoordinator.CloudDeletionTransactionHooks(
                    begin: { sessionId in baseHooks.begin(sessionId) },
                    prepare: { ctx in
                        recorder.record("prepare", context: ctx)
                        try baseHooks.prepare(ctx)
                    },
                    commit: { ctx in
                        recorder.record("commit", context: ctx)
                        try baseHooks.commit(ctx)
                    },
                    rollback: { ctx in
                        recorder.record("rollback", context: ctx)
                        baseHooks.rollback(ctx)
                    },
                    releaseActive: { ctx in
                        recorder.record("releaseActive", context: ctx)
                        baseHooks.releaseActive?(ctx)
                    }
                )

                let c1 = TripDraftCoordinator(sessionHub: CustomRideSessionHub(), recorderStore: s1)
                c1.setCloudDeletionTransactionHooks(spyHooks)
                _ = try s1.save(trip, bypassMinimumDistance: true, notifySyncHooks: false)

                fs.failRemoveItem = { url in
                    url.lastPathComponent.hasPrefix("trip_") ? NSError(domain: NSPOSIXErrorDomain, code: Int(EIO)) : nil
                }
                XCTAssertFalse(performDeleteEntry(coordinator: c1, sessionId: sid, useWholeTripDiscard: useWholeTripDiscard))

                binding.update(scopeId: scopeB)
                fs.failRemoveItem = nil
                XCTAssertTrue(performDeleteEntry(coordinator: c1, sessionId: sid, useWholeTripDiscard: useWholeTripDiscard))

                let scopeBEvents = recorder.events.filter { $0.scopeId == scopeB }
                XCTAssertTrue(
                    scopeBEvents.isEmpty,
                    "R7-01: Cross-scope retry MUST emit ZERO hook calls targeting scopeB, got: \(scopeBEvents)"
                )
            }
        }
    }
}
