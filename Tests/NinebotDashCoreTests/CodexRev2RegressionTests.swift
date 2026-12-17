import Foundation
import XCTest
@testable import NinebotDashCore

/// Regression test suite for Codex Rev 2 Phase 1 (iOS + Core) findings:
/// - R2-01 (P0): Cross-folder deletion isolation & scope lifecycle
/// - R2-02 (P0): Atomic CAS sync writeback & outbox opSeq concurrency protection
/// - R2-03 (P1): Two-phase cloud deletion transaction & fail-closed outbox reads
/// - R2-06 (P2): Streaming SHA-256 NDTRIP-CANON-V2 canonical content hash & golden vectors
final class CodexRev2RegressionTests: XCTestCase {

    // MARK: - Helpers

    private func makeTempDir(_ name: String) throws -> URL {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("CodexRev2Tests-\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.resolvingSymlinksInPath()
    }

    private func isInside(_ url: URL, directory: URL) -> Bool {
        let u = url.standardizedFileURL.resolvingSymlinksInPath().path
        let d = directory.standardizedFileURL.resolvingSymlinksInPath().path
        return u.hasPrefix(d)
    }

    private func makeTrip(
        id: String,
        startedAt: TimeInterval = 1_765_000_000,
        endedAt: TimeInterval = 1_765_001_200,
        distanceKm: Double = 6.42,
        peakPowerWatts: Double = 2450.5,
        note: String? = "default-note",
        updatedAt: TimeInterval? = 1_765_001_205,
        trackPoints: [TripTrackPoint]? = nil
    ) -> RecordedTrip {
        let pts = trackPoints ?? [
            TripTrackPoint(
                timestamp: startedAt,
                latitude: 31.230416,
                longitude: 121.473701,
                altitudeMeters: 12.5,
                speedKmh: 0.0,
                powerWatts: 0.0,
                cellDeltaMv: 12,
                voltageV: 72.4,
                currentA: 0.0,
                socPercent: 88,
                gearRaw: 2
            ),
            TripTrackPoint(
                timestamp: startedAt + 600,
                latitude: 31.235000,
                longitude: 121.480000,
                altitudeMeters: 28.0,
                speedKmh: 38.5,
                powerWatts: 1850.25,
                cellDeltaMv: 24,
                voltageV: 70.8,
                currentA: 26.13,
                socPercent: 85,
                gearRaw: 3
            ),
            TripTrackPoint(
                timestamp: endedAt,
                latitude: 31.240100,
                longitude: 121.486200,
                altitudeMeters: 54.75,
                speedKmh: 0.0,
                powerWatts: 0.0,
                cellDeltaMv: 15,
                voltageV: 71.2,
                currentA: 0.0,
                socPercent: 82,
                gearRaw: 2
            )
        ]
        let summary = CustomTripArchiveSummary(
            id: id,
            startedAt: startedAt,
            endedAt: endedAt,
            distanceKm: distanceKm,
            durationSec: endedAt - startedAt,
            maxSpeedKmh: 45.2,
            avgSpeedKmh: 19.26,
            peakPowerWatts: peakPowerWatts,
            peakRegenWatts: 320.0,
            consumedWh: 185.4,
            regenWh: 12.0,
            avgWhPerKm: 28.88,
            maxCellDeltaMv: 28,
            maxCellTempC: 34.5,
            maxMosTempC: 41.2,
            archiveReason: "userStop",
            movingDurationSec: 1080.0,
            movingAvgSpeedKmh: 21.4,
            elevationGainMeters: 42.25,
            elevationLossMeters: 15.0,
            startSocPercent: 88,
            endSocPercent: 82,
            startVoltageV: 72.4,
            endVoltageV: 71.2,
            peakDischargeCurrentA: 34.5,
            peakChargeCurrentA: 5.2,
            minFrontTireBar: 2.35,
            minRearTireBar: 2.55,
            weatherText: "晴 22°C",
            ambientTempC: 22.0,
            bmsConsumedAhDelta: 2.61,
            note: note,
            updatedAt: updatedAt
        )
        return RecordedTrip(schemaVersion: 2, summary: summary, trackPoints: pts)
    }

    private func vectorsDirectory() throws -> URL {
        let roots = [
            URL(fileURLWithPath: #filePath).deletingLastPathComponent(),
            URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        ]
        for start in roots {
            var dir = start
            for _ in 0..<8 {
                let candidate = dir.appendingPathComponent("Custom/test_vectors", isDirectory: true)
                if FileManager.default.fileExists(atPath: candidate.path) {
                    return candidate
                }
                let parent = dir.deletingLastPathComponent()
                if parent.path == dir.path { break }
                dir = parent
            }
        }
        throw NSError(
            domain: "CodexRev2RegressionTests",
            code: 1,
            userInfo: [NSLocalizedDescriptionKey: "Could not locate Custom/test_vectors from \(#filePath)"]
        )
    }

    private func unwrapOutcome<T>(_ outcome: TripOutboxReadOutcome<T>) throws -> T {
        switch outcome {
        case .loaded(let val): return val
        case .ioFailure(let err): throw err
        }
    }

    private final class AtomicEpochBox: @unchecked Sendable {
        private let lock = NSLock()
        private var value: UInt64

        init(_ initial: UInt64) { self.value = initial }

        func get() -> UInt64 { lock.withLock { value } }
        func set(_ next: UInt64) { lock.withLock { value = next } }
    }

    /// Deterministic hookable filesystem wrapper for concurrency barriers and fault injection.
    private final class HookedTripFileSystem: TripFileSystem, @unchecked Sendable {
        private let base: TripFileSystem
        private let lock = NSLock()
        var onReadData: ((URL) throws -> Void)?
        var onWriteAtomic: ((URL) throws -> Void)?
        var onContentsOfDirectory: ((URL) throws -> Void)?
        var onRemoveItem: ((URL) throws -> Void)?
        var onCreateDirectory: ((URL) throws -> Void)?

        init(base: TripFileSystem = DefaultTripFileSystem()) {
            self.base = base
        }

        func createDirectory(at url: URL, fileProtection: Bool) throws {
            let hook = lock.withLock { onCreateDirectory }
            try hook?(url)
            try base.createDirectory(at: url, fileProtection: fileProtection)
        }

        func writeAtomic(_ data: Data, to url: URL, fileProtection: Bool) throws {
            let hook = lock.withLock { onWriteAtomic }
            try hook?(url)
            try base.writeAtomic(data, to: url, fileProtection: fileProtection)
        }

        func appendAndSync(_ data: Data, to url: URL, fileProtection: Bool) throws {
            try base.appendAndSync(data, to: url, fileProtection: fileProtection)
        }

        func truncateFile(at url: URL, toLength length: UInt64) throws {
            try base.truncateFile(at: url, toLength: length)
        }

        func readData(from url: URL) throws -> Data {
            let hook = lock.withLock { onReadData }
            try hook?(url)
            return try base.readData(from: url)
        }

        func contentsOfDirectory(at url: URL) throws -> [URL] {
            let hook = lock.withLock { onContentsOfDirectory }
            try hook?(url)
            return try base.contentsOfDirectory(at: url)
        }

        func fileExists(at url: URL) -> Bool {
            base.fileExists(at: url)
        }

        func removeItem(at url: URL) throws {
            let hook = lock.withLock { onRemoveItem }
            try hook?(url)
            try base.removeItem(at: url)
        }

        func moveItem(from src: URL, to dst: URL) throws {
            try base.moveItem(from: src, to: dst)
        }
    }

    // MARK: - R2-01 (P0): Cross-Folder Deletion Isolation & Scope Lifecycle

    func testR2_01_Codex8StepCrossFolderDeletionIsolation() throws {
        let root = try makeTempDir("R2_01_Codex8Step")
        defer { try? FileManager.default.removeItem(at: root) }

        let localDir = root.appendingPathComponent("Local", isDirectory: true)
        let folderA = root.appendingPathComponent("RemoteA", isDirectory: true)
        let folderB = root.appendingPathComponent("RemoteB", isDirectory: true)
        try FileManager.default.createDirectory(at: localDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folderA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folderB, withIntermediateDirectories: true)

        let localStore = TripRecorderStore(storageDirectory: localDir)
        let outbox = TripSyncOutboxStore(storageDirectory: localDir)
        let scopeA = TripSyncOutboxStore.scopeId(for: folderA)
        let scopeB = TripSyncOutboxStore.scopeId(for: folderB)
        XCTAssertNotEqual(scopeA, scopeB)

        let sharedId = "shared-trip-id"
        let tripB = makeTrip(id: sharedId, note: "folder-B-precious-trip", updatedAt: 1_765_002_000)

        // Step 1-2: Folder A has a deletion tombstone; Folder B has a valid trip with the same ID.
        try TripFolderSyncEngine.pushDeletion(sessionId: sharedId, to: folderA)
        try TripFolderSyncEngine.pushTrip(tripB, to: folderB)

        // Step 3-4: Sync with Folder A.
        _ = TripFolderSyncEngine.syncNow(
            localStore: localStore,
            folderURL: folderA,
            outboxStore: outbox,
            syncScopeId: scopeA
        )

        // Global Deleted/ MUST remain untouched; scopeA confirmed deletions MUST record it; scopeB MUST NOT.
        let globalDeleted = TripFolderSyncEngine.readTombstones(in: localDir)
        XCTAssertFalse(globalDeleted.contains(sharedId), "Remote A tombstone must never pollute global Deleted/")
        XCTAssertTrue(try outbox.loadConfirmedDeletions(scopeId: scopeA).contains(sharedId))
        XCTAssertFalse(try outbox.loadConfirmedDeletions(scopeId: scopeB).contains(sharedId))

        // Step 5-8: Switch to Folder B and sync.
        let reportB = TripFolderSyncEngine.syncNow(
            localStore: localStore,
            folderURL: folderB,
            outboxStore: outbox,
            syncScopeId: scopeB
        )
        XCTAssertEqual(reportB.pulledCount, 1)
        XCTAssertEqual(reportB.deletedRemoteCount, 0)

        // Assert Folder B's file and fields are completely intact and NO tombstone exists in Folder B.
        let bTombstones = TripFolderSyncEngine.readTombstones(in: folderB)
        XCTAssertFalse(bTombstones.contains(sharedId), "Folder B must not receive a deletion tombstone")

        let bStore = TripRecorderStore(storageDirectory: folderB)
        let bLoaded = bStore.loadAll()
        XCTAssertEqual(bLoaded.count, 1)
        XCTAssertEqual(bLoaded[0], tripB, "Folder B trip summary, trackPoints, and note must remain identical")

        let localLoaded = localStore.loadAll()
        XCTAssertEqual(localLoaded.count, 1)
        XCTAssertEqual(localLoaded[0], tripB, "Local store should pull Folder B's valid trip cleanly")
    }

    func testR2_01_MultiSwitchABAAndRebind() throws {
        let root = try makeTempDir("R2_01_ABA")
        defer { try? FileManager.default.removeItem(at: root) }

        let localDir = root.appendingPathComponent("Local", isDirectory: true)
        let folderA = root.appendingPathComponent("FolderA", isDirectory: true)
        let folderB = root.appendingPathComponent("FolderB", isDirectory: true)
        try FileManager.default.createDirectory(at: localDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folderA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folderB, withIntermediateDirectories: true)

        let localStore = TripRecorderStore(storageDirectory: localDir)
        let outbox = TripSyncOutboxStore(storageDirectory: localDir)
        let scopeA = TripSyncOutboxStore.scopeId(for: folderA)
        let scopeB = TripSyncOutboxStore.scopeId(for: folderB)

        let sharedId = "aba-shared-id"
        let tripB = makeTrip(id: sharedId, note: "from-B", updatedAt: 1_765_005_000)
        try TripFolderSyncEngine.pushDeletion(sessionId: sharedId, to: folderA)
        try TripFolderSyncEngine.pushTrip(tripB, to: folderB)

        // Cycle 1: A -> B -> A -> B
        _ = TripFolderSyncEngine.syncNow(localStore: localStore, folderURL: folderA, outboxStore: outbox, syncScopeId: scopeA)
        _ = TripFolderSyncEngine.syncNow(localStore: localStore, folderURL: folderB, outboxStore: outbox, syncScopeId: scopeB)
        XCTAssertEqual(TripRecorderStore(storageDirectory: folderB).loadAll(), [tripB])

        // Switch back to A (rebind same folder A): A enforces A's tombstone locally, without touching B.
        _ = TripFolderSyncEngine.syncNow(localStore: localStore, folderURL: folderA, outboxStore: outbox, syncScopeId: scopeA)
        XCTAssertTrue(TripRecorderStore(storageDirectory: folderA).loadAll().isEmpty)
        XCTAssertTrue(TripFolderSyncEngine.readTombstones(in: folderA).contains(sharedId))
        XCTAssertEqual(TripRecorderStore(storageDirectory: folderB).loadAll(), [tripB])
        XCTAssertFalse(TripFolderSyncEngine.readTombstones(in: folderB).contains(sharedId))

        // Switch to B again: B still intact and pulls back cleanly.
        _ = TripFolderSyncEngine.syncNow(localStore: localStore, folderURL: folderB, outboxStore: outbox, syncScopeId: scopeB)
        XCTAssertEqual(TripRecorderStore(storageDirectory: folderB).loadAll(), [tripB])
        XCTAssertEqual(localStore.loadAll(), [tripB])
    }

    func testR2_01_ADeleteBValidAfterRestartSyncB() throws {
        let root = try makeTempDir("R2_01_Restart")
        defer { try? FileManager.default.removeItem(at: root) }

        let localDir = root.appendingPathComponent("Local", isDirectory: true)
        let folderA = root.appendingPathComponent("FolderA", isDirectory: true)
        let folderB = root.appendingPathComponent("FolderB", isDirectory: true)
        try FileManager.default.createDirectory(at: localDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folderA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folderB, withIntermediateDirectories: true)

        let sharedId = "restart-shared-id"
        let tripB = makeTrip(id: sharedId, note: "survives-restart", updatedAt: 1_765_006_000)
        try TripFolderSyncEngine.pushDeletion(sessionId: sharedId, to: folderA)
        try TripFolderSyncEngine.pushTrip(tripB, to: folderB)

        // Process 1: sync A
        do {
            let store1 = TripRecorderStore(storageDirectory: localDir)
            let outbox1 = TripSyncOutboxStore(storageDirectory: localDir)
            _ = TripFolderSyncEngine.syncNow(localStore: store1, folderURL: folderA, outboxStore: outbox1)
        }

        // Process 2 (simulated cold restart): fresh store & outbox instances, sync B
        do {
            let store2 = TripRecorderStore(storageDirectory: localDir)
            let outbox2 = TripSyncOutboxStore(storageDirectory: localDir)
            let report = TripFolderSyncEngine.syncNow(localStore: store2, folderURL: folderB, outboxStore: outbox2)
            XCTAssertEqual(report.pulledCount, 1)
            XCTAssertEqual(report.deletedRemoteCount, 0)
            XCTAssertEqual(store2.loadAll(), [tripB])
            XCTAssertEqual(TripRecorderStore(storageDirectory: folderB).loadAll(), [tripB])
            XCTAssertFalse(TripFolderSyncEngine.readTombstones(in: folderB).contains(sharedId))
        }
    }

    func testR2_01_AFailedDeletePendingPreservedAcrossSwitchToBAndBackToA() throws {
        let root = try makeTempDir("R2_01_PendingPreserved")
        defer { try? FileManager.default.removeItem(at: root) }

        let localDir = root.appendingPathComponent("Local", isDirectory: true)
        let folderA = root.appendingPathComponent("FolderA", isDirectory: true)
        let folderB = root.appendingPathComponent("FolderB", isDirectory: true)
        try FileManager.default.createDirectory(at: localDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folderA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folderB, withIntermediateDirectories: true)

        let sharedId = "pending-switch-id"
        let tripA = makeTrip(id: sharedId, note: "in-A", updatedAt: 1_765_001_000)
        let tripB = makeTrip(id: sharedId, note: "in-B", updatedAt: 1_765_002_000)
        try TripFolderSyncEngine.pushTrip(tripA, to: folderA)
        try TripFolderSyncEngine.pushTrip(tripB, to: folderB)

        let localStore = TripRecorderStore(storageDirectory: localDir)
        let outbox = TripSyncOutboxStore(storageDirectory: localDir)
        let scopeA = TripSyncOutboxStore.scopeId(for: folderA)
        let scopeB = TripSyncOutboxStore.scopeId(for: folderB)

        // Commit a pending deletion for scopeA, then simulate push failure on folderA.
        try outbox.recordPendingDeletion(sessionId: sharedId, scopeId: scopeA)
        let failingFS = HookedTripFileSystem()
        failingFS.onWriteAtomic = { url in
            if url.path.hasPrefix(folderA.path) && url.path.contains("/Deleted/") {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(EIO))
            }
        }
        let drainFailed = TripFolderSyncEngine.drainOutbox(
            localStore: localStore,
            folderURL: folderA,
            remoteFileSystem: failingFS,
            outboxStore: outbox,
            syncScopeId: scopeA
        )
        XCTAssertGreaterThan(drainFailed.errors.count, 0)
        XCTAssertTrue(try outbox.loadPendingDeletions(scopeId: scopeA).contains(sharedId))

        // Switch to Folder B: B's same-ID trip MUST NOT be deleted, and scopeA's pending deletion MUST remain intact.
        let reportB = TripFolderSyncEngine.syncNow(
            localStore: localStore,
            folderURL: folderB,
            outboxStore: outbox,
            syncScopeId: scopeB
        )
        XCTAssertEqual(reportB.deletedRemoteCount, 0)
        XCTAssertEqual(TripRecorderStore(storageDirectory: folderB).loadAll(), [tripB])
        XCTAssertTrue(try outbox.loadPendingDeletions(scopeId: scopeA).contains(sharedId), "Switching to B must not discard A's pending deletion")

        // Switch back to Folder A (network/disk recovered): A's pending deletion completes and deletes A's remote trip.
        let drainA = TripFolderSyncEngine.drainOutbox(
            localStore: localStore,
            folderURL: folderA,
            outboxStore: outbox,
            syncScopeId: scopeA
        )
        XCTAssertEqual(drainA.errors.count, 0)
        XCTAssertEqual(drainA.deletedRemoteCount, 1)
        XCTAssertTrue(TripFolderSyncEngine.readTombstones(in: folderA).contains(sharedId))
        XCTAssertFalse(try outbox.loadPendingDeletions(scopeId: scopeA).contains(sharedId))
        XCTAssertTrue(try outbox.loadConfirmedDeletions(scopeId: scopeA).contains(sharedId))
        // Folder B still untouched
        XCTAssertEqual(TripRecorderStore(storageDirectory: folderB).loadAll(), [tripB])
    }

    func testR2_01_MidSyncSwitchBarrierAndAbortToken() throws {
        let root = try makeTempDir("R2_01_MidSyncBarrier")
        defer { try? FileManager.default.removeItem(at: root) }

        let localDir = root.appendingPathComponent("Local", isDirectory: true)
        let folderA = root.appendingPathComponent("FolderA", isDirectory: true)
        let folderB = root.appendingPathComponent("FolderB", isDirectory: true)
        try FileManager.default.createDirectory(at: localDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folderA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folderB, withIntermediateDirectories: true)

        let sharedId = "mid-sync-id"
        let tripA = makeTrip(id: sharedId, note: "stale-A", updatedAt: 1_765_001_000)
        let tripB = makeTrip(id: sharedId, note: "fresh-B", updatedAt: 1_765_002_000)
        try TripFolderSyncEngine.pushTrip(tripA, to: folderA)
        try TripFolderSyncEngine.pushTrip(tripB, to: folderB)

        let localStore = TripRecorderStore(storageDirectory: localDir)
        let outbox = TripSyncOutboxStore(storageDirectory: localDir)
        let scopeA = TripSyncOutboxStore.scopeId(for: folderA)
        let scopeB = TripSyncOutboxStore.scopeId(for: folderB)

        let enteredRemoteReadA = DispatchSemaphore(value: 0)
        let releaseRemoteReadA = DispatchSemaphore(value: 0)
        let syncADone = DispatchSemaphore(value: 0)
        let epochBox = AtomicEpochBox(1)

        let hookedFS = HookedTripFileSystem()
        hookedFS.onReadData = { [self] url in
            if isInside(url, directory: folderA) && url.pathExtension == "json" {
                enteredRemoteReadA.signal()
                _ = releaseRemoteReadA.wait(timeout: .now() + 5)
            }
        }

        var reportA: TripFolderSyncReport?
        DispatchQueue.global(qos: .userInitiated).async {
            reportA = TripFolderSyncEngine.syncNow(
                localStore: localStore,
                folderURL: folderA,
                remoteFileSystem: hookedFS,
                outboxStore: outbox,
                syncScopeId: scopeA,
                shouldAbort: { epochBox.get() != 1 }
            )
            syncADone.signal()
        }

        // Wait deterministically until A is paused mid-sync reading RemoteA.
        XCTAssertEqual(enteredRemoteReadA.wait(timeout: .now() + 5), .success)

        // Switch active binding to B (epoch -> 2), then sync B.
        epochBox.set(2)
        let reportB = TripFolderSyncEngine.syncNow(
            localStore: localStore,
            folderURL: folderB,
            outboxStore: outbox,
            syncScopeId: scopeB,
            shouldAbort: { epochBox.get() != 2 }
        )
        XCTAssertEqual(reportB.pulledCount, 1)
        XCTAssertEqual(localStore.loadAll().first?.summary.note, "fresh-B")

        // Now release stale sync A: A MUST observe shouldAbort == true and NOT overwrite local with stale-A.
        releaseRemoteReadA.signal()
        XCTAssertEqual(syncADone.wait(timeout: .now() + 5), .success)
        XCTAssertEqual(reportA?.pulledCount, 0)
        XCTAssertEqual(localStore.loadAll().first?.summary.note, "fresh-B", "Stale aborted sync A must not pollute B")
        XCTAssertEqual(TripRecorderStore(storageDirectory: folderB).loadAll(), [tripB])
    }

    func testR2_01_LocalDraftCoordinatorTombstoneIsolatedFromCloudSync() throws {
        let root = try makeTempDir("R2_01_LocalTombstone")
        defer { try? FileManager.default.removeItem(at: root) }

        let localDir = root.appendingPathComponent("Local", isDirectory: true)
        let folderB = root.appendingPathComponent("FolderB", isDirectory: true)
        try FileManager.default.createDirectory(at: localDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folderB, withIntermediateDirectories: true)

        let sharedId = "local-tombstone-id"
        let tripB = makeTrip(id: sharedId, note: "cloud-B-copy", updatedAt: 1_765_002_000)

        let localStore = TripRecorderStore(storageDirectory: localDir)
        let coordinator = TripDraftCoordinator(sessionHub: CustomRideSessionHub(), recorderStore: localStore)

        // Simulate a persisted local crash-recovery tombstone in CustomTrips/Deleted/<sharedId>.deleted
        // alongside a leftover PendingRetries entry (e.g. crash during auxiliary cleanup).
        try TripFolderSyncEngine.writeTombstone(sessionId: sharedId, in: localDir)
        try FileManager.default.createDirectory(at: coordinator.pendingRetriesRootURL, withIntermediateDirectories: true)
        let pendingRecord = PendingRetryTripRecord(trip: tripB, lastErrorMessage: "leftover-retry")
        try JSONEncoder().encode(pendingRecord).write(to: coordinator.pendingRetryURL(for: sharedId))
        XCTAssertTrue(TripFolderSyncEngine.readTombstones(in: localDir).contains(sharedId))

        // Folder B has a valid trip with the same ID. Syncing Folder B must NOT propagate local Deleted/ to Folder B
        // and must NOT delete/corrupt local Deleted/ crash-recovery tombstone.
        try TripFolderSyncEngine.pushTrip(tripB, to: folderB)
        let outbox = TripSyncOutboxStore(storageDirectory: localDir)
        let reportB = TripFolderSyncEngine.syncNow(localStore: localStore, folderURL: folderB, outboxStore: outbox)

        XCTAssertEqual(reportB.deletedRemoteCount, 0, "Local Deleted/ tombstone must never propagate to cloud Folder B")
        XCTAssertEqual(TripRecorderStore(storageDirectory: folderB).loadAll(), [tripB])
        XCTAssertFalse(TripFolderSyncEngine.readTombstones(in: folderB).contains(sharedId))
        XCTAssertTrue(TripFolderSyncEngine.readTombstones(in: localDir).contains(sharedId), "Cloud sync must never disturb local crash-recovery tombstone")

        // Local TripDraftCoordinator startup recovery still respects local Deleted/ tombstone and cleans leftover retry.
        let recovery = coordinator.performStartupRecoverySync()
        XCTAssertTrue(recovery.autoRecoveredTripIds.isEmpty)
        XCTAssertTrue(recovery.cleanedRedundantSessionIds.contains(sharedId))
    }

    func testR2_01_ScopeIdNormalizationSymlinkAndTrailingSlash() throws {
        let root = try makeTempDir("R2_01_ScopeNorm")
        defer { try? FileManager.default.removeItem(at: root) }

        let realDir = root.appendingPathComponent("RealSyncFolder", isDirectory: true)
        try FileManager.default.createDirectory(at: realDir, withIntermediateDirectories: true)

        let symlinkURL = root.appendingPathComponent("AliasSyncFolder")
        try FileManager.default.createSymbolicLink(at: symlinkURL, withDestinationURL: realDir)

        let withTrailingSlash = URL(fileURLWithPath: realDir.path + "/")
        let withDotDot = realDir.appendingPathComponent("sub/..", isDirectory: true)

        let idReal = TripSyncOutboxStore.scopeId(for: realDir)
        let idSlash = TripSyncOutboxStore.scopeId(for: withTrailingSlash)
        let idDotDot = TripSyncOutboxStore.scopeId(for: withDotDot)
        let idSymlink = TripSyncOutboxStore.scopeId(for: symlinkURL)

        XCTAssertEqual(idReal.count, 16)
        XCTAssertEqual(idReal, idSlash)
        XCTAssertEqual(idReal, idDotDot)
        XCTAssertEqual(idReal, idSymlink)
    }

    // MARK: - R2-02 (P0): Atomic CAS Sync Writeback & Outbox opSeq

    func testR2_02_CodexRaceTestConcurrentUpdateNoteDuringSync() throws {
        let root = try makeTempDir("R2_02_CodexRace")
        defer { try? FileManager.default.removeItem(at: root) }

        let localDir = root.appendingPathComponent("Local", isDirectory: true)
        let remoteDir = root.appendingPathComponent("Remote", isDirectory: true)
        try FileManager.default.createDirectory(at: localDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: remoteDir, withIntermediateDirectories: true)

        let sessionId = "race-test"
        let localOld = makeTrip(id: sessionId, note: "old", updatedAt: 1_765_001_000)
        let remoteCloud = makeTrip(id: sessionId, note: "cloud", updatedAt: 1_765_002_000)

        let localStore = TripRecorderStore(storageDirectory: localDir)
        let outbox = TripSyncOutboxStore(storageDirectory: localDir)
        let scopeId = TripSyncOutboxStore.scopeId(for: remoteDir)

        _ = try localStore.save(localOld, bypassMinimumDistance: true, notifySyncHooks: false)
        try TripFolderSyncEngine.pushTrip(remoteCloud, to: remoteDir)

        var injected = false
        let hookedFS = HookedTripFileSystem()
        hookedFS.onReadData = { [self] url in
            if !injected && isInside(url, directory: remoteDir) && url.pathExtension == "json" {
                injected = true
                // User concurrently edits note while syncNow is reading the older cloud snapshot.
                let updated = try localStore.updateNote(
                    tripId: sessionId,
                    note: "user-newest",
                    updatedAt: 1_765_003_000,
                    notifySyncHooks: false
                )
                XCTAssertEqual(updated?.summary.note, "user-newest")
                try outbox.recordPendingSave(sessionId: sessionId, scopeId: scopeId)
            }
        }

        _ = TripFolderSyncEngine.syncNow(
            localStore: localStore,
            folderURL: remoteDir,
            remoteFileSystem: hookedFS,
            outboxStore: outbox,
            syncScopeId: scopeId
        )
        XCTAssertTrue(injected, "Deterministic race injection hook must have fired")

        // Immediately after syncNow: local MUST NOT have been overwritten by "cloud".
        let localAfterSync = try XCTUnwrap(localStore.loadAll().first(where: { $0.id == sessionId }))
        XCTAssertEqual(localAfterSync.summary.note, "user-newest")
        XCTAssertEqual(localAfterSync.summary.updatedAt, 1_765_003_000)

        // Drain outbox: remote MUST converge to "user-newest" / 1_765_003_000.
        let drain = TripFolderSyncEngine.drainOutbox(
            localStore: localStore,
            folderURL: remoteDir,
            outboxStore: outbox,
            syncScopeId: scopeId
        )
        XCTAssertEqual(drain.errors.count, 0)

        let finalLocal = try XCTUnwrap(localStore.loadAll().first(where: { $0.id == sessionId }))
        let finalRemote = try XCTUnwrap(TripRecorderStore(storageDirectory: remoteDir).loadAll().first(where: { $0.id == sessionId }))
        XCTAssertEqual(finalLocal.summary.note, "user-newest")
        XCTAssertEqual(finalLocal.summary.updatedAt, 1_765_003_000)
        XCTAssertEqual(finalRemote.summary.note, "user-newest")
        XCTAssertEqual(finalRemote.summary.updatedAt, 1_765_003_000)
    }

    func testR2_02_ConcurrentDeleteAfterLocalScanDoesNotResurrect() throws {
        let root = try makeTempDir("R2_02_ConcurrentDelete")
        defer { try? FileManager.default.removeItem(at: root) }

        let localDir = root.appendingPathComponent("Local", isDirectory: true)
        let remoteDir = root.appendingPathComponent("Remote", isDirectory: true)
        try FileManager.default.createDirectory(at: localDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: remoteDir, withIntermediateDirectories: true)

        let sessionId = "race-delete-id"
        let localTrip = makeTrip(id: sessionId, note: "local-v1", updatedAt: 1_765_001_000)
        let remoteTrip = makeTrip(id: sessionId, note: "remote-v2", updatedAt: 1_765_002_000)

        let localStore = TripRecorderStore(storageDirectory: localDir)
        let outbox = TripSyncOutboxStore(storageDirectory: localDir)
        let scopeId = TripSyncOutboxStore.scopeId(for: remoteDir)

        _ = try localStore.save(localTrip, bypassMinimumDistance: true, notifySyncHooks: false)
        try TripFolderSyncEngine.pushTrip(remoteTrip, to: remoteDir)

        var deletedConcurrently = false
        let hookedFS = HookedTripFileSystem()
        hookedFS.onReadData = { [self] url in
            if !deletedConcurrently && isInside(url, directory: remoteDir) && url.pathExtension == "json" {
                deletedConcurrently = true
                try outbox.preparePendingDeletion(sessionId: sessionId, scopeId: scopeId)
                try localStore.delete(tripId: sessionId, notifySyncHooks: false)
                try outbox.commitPendingDeletion(sessionId: sessionId, scopeId: scopeId)
            }
        }

        _ = TripFolderSyncEngine.syncNow(
            localStore: localStore,
            folderURL: remoteDir,
            remoteFileSystem: hookedFS,
            outboxStore: outbox,
            syncScopeId: scopeId
        )
        XCTAssertTrue(deletedConcurrently)
        XCTAssertTrue(localStore.loadAll().isEmpty, "Concurrently deleted trip must not be resurrected by stale sync plan")

        // Next drain pushes deletion to remote.
        let drain = TripFolderSyncEngine.drainOutbox(
            localStore: localStore,
            folderURL: remoteDir,
            outboxStore: outbox,
            syncScopeId: scopeId
        )
        XCTAssertEqual(drain.errors.count, 0)
        XCTAssertTrue(TripRecorderStore(storageDirectory: remoteDir).loadAll().isEmpty)
        XCTAssertTrue(TripFolderSyncEngine.readTombstones(in: remoteDir).contains(sessionId))
    }

    func testR2_02_ConcurrentBetterSaveAfterLocalScanProtected() throws {
        let root = try makeTempDir("R2_02_ConcurrentBetterSave")
        defer { try? FileManager.default.removeItem(at: root) }

        let localDir = root.appendingPathComponent("Local", isDirectory: true)
        let remoteDir = root.appendingPathComponent("Remote", isDirectory: true)
        try FileManager.default.createDirectory(at: localDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: remoteDir, withIntermediateDirectories: true)

        let sessionId = "race-better-save"
        let remoteTrip = makeTrip(id: sessionId, note: "remote-older", updatedAt: 1_765_002_000)
        let localNewer = makeTrip(id: sessionId, note: "local-brand-new", updatedAt: 1_765_009_000)

        let localStore = TripRecorderStore(storageDirectory: localDir)
        let outbox = TripSyncOutboxStore(storageDirectory: localDir)
        let scopeId = TripSyncOutboxStore.scopeId(for: remoteDir)
        try TripFolderSyncEngine.pushTrip(remoteTrip, to: remoteDir)

        var savedConcurrently = false
        let hookedFS = HookedTripFileSystem()
        hookedFS.onReadData = { [self] url in
            if !savedConcurrently && isInside(url, directory: remoteDir) && url.pathExtension == "json" {
                savedConcurrently = true
                _ = try localStore.save(localNewer, bypassMinimumDistance: true, notifySyncHooks: false)
                try outbox.recordPendingSave(sessionId: sessionId, scopeId: scopeId)
            }
        }

        _ = TripFolderSyncEngine.syncNow(
            localStore: localStore,
            folderURL: remoteDir,
            remoteFileSystem: hookedFS,
            outboxStore: outbox,
            syncScopeId: scopeId
        )
        XCTAssertTrue(savedConcurrently)
        XCTAssertEqual(localStore.loadAll().first?.summary.note, "local-brand-new")
        XCTAssertEqual(localStore.loadAll().first?.summary.updatedAt, 1_765_009_000)
    }

    func testR2_02_OutboxOpSeqPreventsClearingNewerEdit() throws {
        let root = try makeTempDir("R2_02_OutboxOpSeq")
        defer { try? FileManager.default.removeItem(at: root) }

        let localDir = root.appendingPathComponent("Local", isDirectory: true)
        let remoteDir = root.appendingPathComponent("Remote", isDirectory: true)
        try FileManager.default.createDirectory(at: localDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: remoteDir, withIntermediateDirectories: true)

        let sessionId = "opseq-race-id"
        let localStore = TripRecorderStore(storageDirectory: localDir)
        let outbox = TripSyncOutboxStore(storageDirectory: localDir)
        let scopeId = TripSyncOutboxStore.scopeId(for: remoteDir)

        let s1 = makeTrip(id: sessionId, note: "S1", updatedAt: 1_765_001_000)
        _ = try localStore.save(s1, bypassMinimumDistance: true, notifySyncHooks: false)
        let seq1 = try outbox.recordPendingSave(sessionId: sessionId, scopeId: scopeId)

        var seq2: UInt64 = 0
        var injectedS2 = false
        let hookedFS = HookedTripFileSystem()
        hookedFS.onWriteAtomic = { url in
            // While drainOutbox is uploading S1 to remoteDir, user edits locally to S2 and records seq2.
            if !injectedS2 && url.path.hasPrefix(remoteDir.path) && url.pathExtension == "json" {
                injectedS2 = true
                _ = try localStore.updateNote(tripId: sessionId, note: "S2", updatedAt: 1_765_002_000, notifySyncHooks: false)
                seq2 = try outbox.recordPendingSave(sessionId: sessionId, scopeId: scopeId)
            }
        }

        let drain1 = TripFolderSyncEngine.drainOutbox(
            localStore: localStore,
            folderURL: remoteDir,
            remoteFileSystem: hookedFS,
            outboxStore: outbox,
            syncScopeId: scopeId
        )
        XCTAssertEqual(drain1.errors.count, 0)
        XCTAssertTrue(injectedS2)
        XCTAssertGreaterThan(seq2, seq1)

        // Because seq2 > seq1, drain1 MUST NOT have cleared S2's pending save!
        let remainingRecords = try unwrapOutcome(outbox.pendingSaveRecordsOutcome(scopeId: scopeId))
        let remainingForId = remainingRecords.first(where: { $0.sessionId == sessionId })
        XCTAssertEqual(remainingForId?.opSeq, seq2, "Older drain must not clear newer opSeq pending save")

        // Second drain uploads S2 and clears it; both sides converge to S2.
        let drain2 = TripFolderSyncEngine.drainOutbox(
            localStore: localStore,
            folderURL: remoteDir,
            outboxStore: outbox,
            syncScopeId: scopeId
        )
        XCTAssertEqual(drain2.errors.count, 0)
        XCTAssertTrue(try outbox.loadPendingSaves(scopeId: scopeId).isEmpty)

        let remoteFinal = try XCTUnwrap(TripRecorderStore(storageDirectory: remoteDir).loadAll().first)
        XCTAssertEqual(remoteFinal.summary.note, "S2")
        XCTAssertEqual(remoteFinal.summary.updatedAt, 1_765_002_000)
    }

    func testR2_02_ConsecutiveNoteEditsConvergeToLatest() throws {
        let root = try makeTempDir("R2_02_ConsecutiveNotes")
        defer { try? FileManager.default.removeItem(at: root) }

        let localDir = root.appendingPathComponent("Local", isDirectory: true)
        let remoteDir = root.appendingPathComponent("Remote", isDirectory: true)
        try FileManager.default.createDirectory(at: localDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: remoteDir, withIntermediateDirectories: true)

        let sessionId = "multi-edit-id"
        let localStore = TripRecorderStore(storageDirectory: localDir)
        let outbox = TripSyncOutboxStore(storageDirectory: localDir)
        let scopeId = TripSyncOutboxStore.scopeId(for: remoteDir)

        _ = try localStore.save(makeTrip(id: sessionId, note: "v0", updatedAt: 1_765_000_100), bypassMinimumDistance: true, notifySyncHooks: false)
        for i in 1...5 {
            _ = try localStore.updateNote(
                tripId: sessionId,
                note: "v\(i)",
                updatedAt: 1_765_000_100 + Double(i * 10),
                notifySyncHooks: false
            )
            try outbox.recordPendingSave(sessionId: sessionId, scopeId: scopeId)
        }

        _ = TripFolderSyncEngine.syncNow(localStore: localStore, folderURL: remoteDir, outboxStore: outbox, syncScopeId: scopeId)
        let localFinal = try XCTUnwrap(localStore.loadAll().first)
        let remoteFinal = try XCTUnwrap(TripRecorderStore(storageDirectory: remoteDir).loadAll().first)
        XCTAssertEqual(localFinal.summary.note, "v5")
        XCTAssertEqual(remoteFinal.summary.note, "v5")
        XCTAssertEqual(localFinal.summary.updatedAt, 1_765_000_150)
        XCTAssertEqual(remoteFinal.summary.updatedAt, 1_765_000_150)
    }

    func testR2_02_CorruptedLocalFileProtectedFromBlindOverwrite() throws {
        let root = try makeTempDir("R2_02_CorruptProtected")
        defer { try? FileManager.default.removeItem(at: root) }

        let localDir = root.appendingPathComponent("Local", isDirectory: true)
        let remoteDir = root.appendingPathComponent("Remote", isDirectory: true)
        try FileManager.default.createDirectory(at: localDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: remoteDir, withIntermediateDirectories: true)

        let sessionId = "corrupt123456"
        let remoteTrip = makeTrip(id: sessionId, startedAt: 1_765_000_000, note: "from-remote", updatedAt: 1_765_002_000)
        try TripFolderSyncEngine.pushTrip(remoteTrip, to: remoteDir)

        // Write a corrupted local file matching the standard filename prefix for sessionId.
        let corruptURL = localDir.appendingPathComponent("trip_1765000000_\(String(sessionId.prefix(8))).json")
        let corruptPayload = Data("{ truncated corrupted json".utf8)
        try corruptPayload.write(to: corruptURL)

        let localStore = TripRecorderStore(storageDirectory: localDir)
        let outbox = TripSyncOutboxStore(storageDirectory: localDir)
        let report = TripFolderSyncEngine.syncNow(localStore: localStore, folderURL: remoteDir, outboxStore: outbox)

        XCTAssertEqual(report.pulledCount, 0, "Corrupted local file must not be blindly overwritten")
        XCTAssertEqual(try Data(contentsOf: corruptURL), corruptPayload, "Corrupted evidence bytes must stay preserved")
    }

    // MARK: - R2-03 (P1): Two-Phase Cloud Deletion Transaction & Fail-Closed Outbox

    func testR2_03_ENOSPCOnlyOnSyncPendingDeletionsAbortsLocalDelete() throws {
        let root = try makeTempDir("R2_03_ENOSPC")
        defer { try? FileManager.default.removeItem(at: root) }

        let localDir = root.appendingPathComponent("Local", isDirectory: true)
        let remoteDir = root.appendingPathComponent("Remote", isDirectory: true)
        try FileManager.default.createDirectory(at: localDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: remoteDir, withIntermediateDirectories: true)

        let sessionId = "enospc-trip-id"
        let trip = makeTrip(id: sessionId, note: "must-survive-enospc")
        let localStore = TripRecorderStore(storageDirectory: localDir)
        _ = try localStore.save(trip, bypassMinimumDistance: true, notifySyncHooks: false)

        let failingFS = HookedTripFileSystem()
        failingFS.onWriteAtomic = { url in
            if url.path.contains("/SyncPendingDeletions/") {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC), userInfo: [NSLocalizedDescriptionKey: "No space left on device"])
            }
        }
        let outbox = TripSyncOutboxStore(storageDirectory: localDir, fileSystem: failingFS)
        let scopeId = TripSyncOutboxStore.scopeId(for: remoteDir)

        let coordinator = TripDraftCoordinator(sessionHub: CustomRideSessionHub(), recorderStore: localStore)
        coordinator.setCloudDeletionTransactionHooks(.init(
            prepare: { sid in try outbox.preparePendingDeletion(sessionId: sid, scopeId: scopeId) },
            commit: { sid in try outbox.commitPendingDeletion(sessionId: sid, scopeId: scopeId) },
            rollback: { sid in try? outbox.rollbackPreparedDeletion(sessionId: sid, scopeId: scopeId) }
        ))

        let deleteResult = coordinator.deleteFormalTripSync(sessionId: sessionId)
        switch deleteResult {
        case .success:
            XCTFail("Delete MUST fail when SyncPendingDeletions hits ENOSPC")
        case .failure(let err):
            XCTAssertEqual(err, .outOfSpace(underlyingMessage: "No space left on device"))
        }
        XCTAssertEqual(localStore.loadAll(), [trip], "Original local formal trip MUST remain intact")
        XCTAssertFalse(TripFolderSyncEngine.readTombstones(in: localDir).contains(sessionId), "Local Deleted/ tombstone must not be written when prepare fails")
    }

    func testR2_03_EACCESAndEIOOnSyncPendingDeletionsAbortsLocalDelete() throws {
        for posixCode in [EACCES, EIO] {
            let root = try makeTempDir("R2_03_POSIX_\(posixCode)")
            defer { try? FileManager.default.removeItem(at: root) }

            let localDir = root.appendingPathComponent("Local", isDirectory: true)
            let remoteDir = root.appendingPathComponent("Remote", isDirectory: true)
            try FileManager.default.createDirectory(at: localDir, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: remoteDir, withIntermediateDirectories: true)

            let sessionId = "err-\(posixCode)-trip"
            let trip = makeTrip(id: sessionId, note: "survives-\(posixCode)")
            let localStore = TripRecorderStore(storageDirectory: localDir)
            _ = try localStore.save(trip, bypassMinimumDistance: true, notifySyncHooks: false)

            let failingFS = HookedTripFileSystem()
            failingFS.onWriteAtomic = { url in
                if url.path.contains("/SyncPendingDeletions/") {
                    throw NSError(domain: NSPOSIXErrorDomain, code: Int(posixCode))
                }
            }
            let outbox = TripSyncOutboxStore(storageDirectory: localDir, fileSystem: failingFS)
            let scopeId = TripSyncOutboxStore.scopeId(for: remoteDir)

            let coordinator = TripDraftCoordinator(sessionHub: CustomRideSessionHub(), recorderStore: localStore)
            coordinator.setCloudDeletionTransactionHooks(.init(
                prepare: { sid in try outbox.preparePendingDeletion(sessionId: sid, scopeId: scopeId) },
                commit: { sid in try outbox.commitPendingDeletion(sessionId: sid, scopeId: scopeId) },
                rollback: { sid in try? outbox.rollbackPreparedDeletion(sessionId: sid, scopeId: scopeId) }
            ))

            let deleteResult = coordinator.deleteFormalTripSync(sessionId: sessionId)
            if case .success = deleteResult {
                XCTFail("Delete MUST fail on POSIX \(posixCode)")
            }
            XCTAssertEqual(localStore.loadAll(), [trip])
        }
    }

    func testR2_03_OutboxDirectoryReadFailureFailClosed() throws {
        let root = try makeTempDir("R2_03_OutboxFailClosed")
        defer { try? FileManager.default.removeItem(at: root) }

        let localDir = root.appendingPathComponent("Local", isDirectory: true)
        try FileManager.default.createDirectory(at: localDir, withIntermediateDirectories: true)
        let scopeId = "scope-fail-closed"

        for posixCode in [EIO, EACCES] {
            let failingFS = HookedTripFileSystem()
            failingFS.onContentsOfDirectory = { url in
                if url.path.contains("/SyncPendingDeletions/")
                    || url.path.contains("/SyncPendingSaves/")
                    || url.path.contains("/SyncConfirmedDeletions/") {
                    throw NSError(domain: NSPOSIXErrorDomain, code: Int(posixCode))
                }
            }
            let outbox = TripSyncOutboxStore(storageDirectory: localDir, fileSystem: failingFS)

            if case .ioFailure = outbox.pendingDeletionsOutcome(scopeId: scopeId) {
                // expected fail-closed
            } else {
                XCTFail("pendingDeletionsOutcome must fail closed on POSIX \(posixCode)")
            }
            if case .ioFailure = outbox.pendingSavesOutcome(scopeId: scopeId) {
                // expected fail-closed
            } else {
                XCTFail("pendingSavesOutcome must fail closed on POSIX \(posixCode)")
            }
            if case .ioFailure = outbox.confirmedDeletionsOutcome(scopeId: scopeId) {
                // expected fail-closed
            } else {
                XCTFail("confirmedDeletionsOutcome must fail closed on POSIX \(posixCode)")
            }

            XCTAssertThrowsError(try outbox.loadPendingDeletions(scopeId: scopeId))
            XCTAssertThrowsError(try outbox.loadPendingSaves(scopeId: scopeId))
            XCTAssertThrowsError(try outbox.loadConfirmedDeletions(scopeId: scopeId))
        }
    }

    func testR2_03_PreparedDeletionRolledBackWhenLocalDeleteFails() throws {
        let root = try makeTempDir("R2_03_RollbackOnLocalDeleteFail")
        defer { try? FileManager.default.removeItem(at: root) }

        let localDir = root.appendingPathComponent("Local", isDirectory: true)
        let remoteDir = root.appendingPathComponent("Remote", isDirectory: true)
        try FileManager.default.createDirectory(at: localDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: remoteDir, withIntermediateDirectories: true)

        let sessionId = "rollback-trip-id"
        let trip = makeTrip(id: sessionId, note: "must-not-delete-cloud")

        let hookedFS = HookedTripFileSystem()
        let localStore = TripRecorderStore(storageDirectory: localDir, fileSystem: hookedFS)
        _ = try localStore.save(trip, bypassMinimumDistance: true, notifySyncHooks: false)
        try TripFolderSyncEngine.pushTrip(trip, to: remoteDir)

        // Inject Step 2 local deletion tombstone write failure (pre-commit boundary under R4-02):
        // local deletion intent never committed, so `.preparing` MUST roll back and preserve both local and cloud.
        hookedFS.onWriteAtomic = { [self] url in
            if isInside(url, directory: localDir) && url.path.contains("/Deleted/") {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(EIO))
            }
        }

        let outbox = TripSyncOutboxStore(storageDirectory: localDir)
        let scopeId = TripSyncOutboxStore.scopeId(for: remoteDir)
        let coordinator = TripDraftCoordinator(sessionHub: CustomRideSessionHub(), recorderStore: localStore)
        coordinator.setCloudDeletionTransactionHooks(.init(
            prepare: { sid in try outbox.preparePendingDeletion(sessionId: sid, scopeId: scopeId) },
            commit: { sid in try outbox.commitPendingDeletion(sessionId: sid, scopeId: scopeId) },
            rollback: { sid in try? outbox.rollbackPreparedDeletion(sessionId: sid, scopeId: scopeId) }
        ))

        let deleteResult = coordinator.deleteFormalTripSync(sessionId: sessionId)
        if case .success = deleteResult {
            XCTFail("Delete MUST fail when local formal file removal fails")
        }

        // Prepared record MUST be rolled back; cloud sync MUST NOT delete remote trip.
        XCTAssertTrue(try unwrapOutcome(outbox.pendingDeletionRecordsOutcome(scopeId: scopeId)).isEmpty)
        XCTAssertTrue(try outbox.loadPendingDeletions(scopeId: scopeId).isEmpty)

        let report = TripFolderSyncEngine.syncNow(
            localStore: TripRecorderStore(storageDirectory: localDir),
            folderURL: remoteDir,
            outboxStore: outbox,
            syncScopeId: scopeId
        )
        XCTAssertEqual(report.deletedRemoteCount, 0)
        XCTAssertEqual(TripRecorderStore(storageDirectory: remoteDir).loadAll(), [trip])
    }

    func testR2_03_CrashRecoveryAcrossAllTwoPhaseDeletionStages() throws {
        let root = try makeTempDir("R2_03_CrashRecovery")
        defer { try? FileManager.default.removeItem(at: root) }

        let localDir = root.appendingPathComponent("Local", isDirectory: true)
        let remoteDir = root.appendingPathComponent("Remote", isDirectory: true)
        try FileManager.default.createDirectory(at: localDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: remoteDir, withIntermediateDirectories: true)

        let scopeId = TripSyncOutboxStore.scopeId(for: remoteDir)

        // Case A: Crash after prepare, before local delete (local formal file still exists -> rollback, keep cloud).
        let idA = "crash-after-prepare"
        let tripA = makeTrip(id: idA, note: "A-survives")
        // Case B: Crash after local delete, before commit (local formal file gone -> upgrade to committed & delete cloud).
        let idB = "crash-before-commit"
        let tripB = makeTrip(id: idB, note: "B-deleted")
        // Case C: Crash after commit, before cloud delete (already committed -> delete cloud).
        let idC = "crash-before-cloud-push"
        let tripC = makeTrip(id: idC, note: "C-deleted")

        do {
            let store1 = TripRecorderStore(storageDirectory: localDir)
            let outbox1 = TripSyncOutboxStore(storageDirectory: localDir)
            _ = try store1.save(tripA, bypassMinimumDistance: true, notifySyncHooks: false)
            _ = try store1.save(tripB, bypassMinimumDistance: true, notifySyncHooks: false)
            _ = try store1.save(tripC, bypassMinimumDistance: true, notifySyncHooks: false)
            try TripFolderSyncEngine.pushTrip(tripA, to: remoteDir)
            try TripFolderSyncEngine.pushTrip(tripB, to: remoteDir)
            try TripFolderSyncEngine.pushTrip(tripC, to: remoteDir)

            // Stage A: only prepare
            try outbox1.preparePendingDeletion(sessionId: idA, scopeId: scopeId)
            // Stage B: prepare + Step 2 durable local deletion intent + Step 3 local delete, crash before commit
            let txB = "tx-stage-b"
            try outbox1.preparePendingDeletion(sessionId: idB, scopeId: scopeId, transactionId: txB)
            let deletedDir = localDir.appendingPathComponent("Deleted", isDirectory: true)
            try FileManager.default.createDirectory(at: deletedDir, withIntermediateDirectories: true)
            let markerB = LocalDeletionMarkerRecord(
                sessionId: idB,
                deletedAt: 1_765_001_500,
                scopeId: scopeId,
                transactionId: txB,
                stage: LocalDeletionMarkerRecord.validLocalDeleteIntentStage
            )
            try JSONEncoder().encode(markerB).write(to: deletedDir.appendingPathComponent("\(idB).deleted"))
            try store1.delete(tripId: idB, notifySyncHooks: false)
            // Stage C: prepare + local delete + commit, crash before cloud push
            try outbox1.preparePendingDeletion(sessionId: idC, scopeId: scopeId)
            try store1.delete(tripId: idC, notifySyncHooks: false)
            try outbox1.commitPendingDeletion(sessionId: idC, scopeId: scopeId)
        }

        // Simulated cold restart: new store & outbox, reconcile & sync.
        let store2 = TripRecorderStore(storageDirectory: localDir)
        let outbox2 = TripSyncOutboxStore(storageDirectory: localDir)
        let report = TripFolderSyncEngine.syncNow(
            localStore: store2,
            folderURL: remoteDir,
            outboxStore: outbox2,
            syncScopeId: scopeId
        )

        XCTAssertEqual(report.deletedRemoteCount, 2)
        XCTAssertEqual(store2.loadAll().map(\.id), [idA])
        XCTAssertEqual(TripRecorderStore(storageDirectory: remoteDir).loadAll().map(\.id), [idA])
        let remoteTombs = TripFolderSyncEngine.readTombstones(in: remoteDir)
        XCTAssertFalse(remoteTombs.contains(idA))
        XCTAssertTrue(remoteTombs.contains(idB))
        XCTAssertTrue(remoteTombs.contains(idC))
        XCTAssertTrue(try unwrapOutcome(outbox2.pendingDeletionRecordsOutcome(scopeId: scopeId)).isEmpty)
    }

    // MARK: - R2-06 (P2): Canonical Content Hash, Golden Vectors & Archive Transfer

    private struct CanonicalHashVectorsFile: Decodable {
        struct VectorCase: Decodable {
            let name: String
            let description: String
            let trip: RecordedTrip
            let expectedSha256Hex: String
            let expectedCanonicalByteCount: Int
        }
        struct PairCase: Decodable {
            let name: String
            let lhs: String
            let rhs: String
            let expectedHashesEqual: Bool
            let expectedCompareSign: Int
            let expectedWinner: String
        }
        let schemaVersion: Int
        let algorithm: String
        let prefixAscii: String
        let cases: [VectorCase]
        let pairCases: [PairCase]
    }

    func testR2_06_CanonicalTripHashGoldenVectors() throws {
        let url = try vectorsDirectory().appendingPathComponent("canonical_trip_hash_vectors.json")
        let data = try Data(contentsOf: url)
        let vectors = try JSONDecoder().decode(CanonicalHashVectorsFile.self, from: data)

        XCTAssertEqual(vectors.algorithm, "NDTRIP-CANON-V2-SHA256")
        XCTAssertGreaterThanOrEqual(vectors.cases.count, 10)
        XCTAssertGreaterThanOrEqual(vectors.pairCases.count, 8)

        var byName: [String: RecordedTrip] = [:]
        for c in vectors.cases {
            byName[c.name] = c.trip
            let actualHex = TripFolderSyncEngine.canonicalContentHashHex(c.trip)
            let actualBytes = TripFolderSyncEngine.canonicalContentBytes(c.trip)
            XCTAssertEqual(actualHex, c.expectedSha256Hex, "SHA-256 mismatch for case \(c.name)")
            XCTAssertEqual(actualBytes.count, c.expectedCanonicalByteCount, "Canonical byte count mismatch for case \(c.name)")
        }

        for pair in vectors.pairCases {
            let lhs = try XCTUnwrap(byName[pair.lhs], "Missing lhs \(pair.lhs)")
            let rhs = try XCTUnwrap(byName[pair.rhs], "Missing rhs \(pair.rhs)")
            let lhsHash = TripFolderSyncEngine.canonicalContentHashHex(lhs)
            let rhsHash = TripFolderSyncEngine.canonicalContentHashHex(rhs)
            XCTAssertEqual(lhsHash == rhsHash, pair.expectedHashesEqual, "Hash equality mismatch for \(pair.name)")

            let cmp = TripFolderSyncEngine.compareCanonicalContentHash(lhs, rhs)
            XCTAssertEqual(cmp, pair.expectedCompareSign, "Compare sign mismatch for \(pair.name)")
            let reverseCmp = TripFolderSyncEngine.compareCanonicalContentHash(rhs, lhs)
            XCTAssertEqual(reverseCmp, -cmp, "Antisymmetry violated for \(pair.name)")
        }
    }

    func testR2_06_ReorderedTrackConflictDeterministicConvergence() throws {
        let root = try makeTempDir("R2_06_Convergence")
        defer { try? FileManager.default.removeItem(at: root) }

        let localDir = root.appendingPathComponent("Local", isDirectory: true)
        let remoteDir = root.appendingPathComponent("Remote", isDirectory: true)
        try FileManager.default.createDirectory(at: localDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: remoteDir, withIntermediateDirectories: true)

        let sessionId = "reordered-conflict-id"
        let tripA = makeTrip(id: sessionId, note: "same-note", updatedAt: 1_765_005_000)
        let tripB = makeTrip(
            id: sessionId,
            note: "same-note",
            updatedAt: 1_765_005_000,
            trackPoints: [tripA.trackPoints[0], tripA.trackPoints[2], tripA.trackPoints[1]]
        )

        let cmp = TripFolderSyncEngine.compareCanonicalContentHash(tripA, tripB)
        XCTAssertNotEqual(cmp, 0, "Reordered trackPoints must produce distinct canonical hashes")
        let expectedWinner = cmp > 0 ? tripA : tripB

        let localStore = TripRecorderStore(storageDirectory: localDir)
        let outbox = TripSyncOutboxStore(storageDirectory: localDir)
        _ = try localStore.save(tripA, bypassMinimumDistance: true, notifySyncHooks: false)
        try TripFolderSyncEngine.pushTrip(tripB, to: remoteDir)

        // Sync #1 resolves conflict to expectedWinner.
        let r1 = TripFolderSyncEngine.syncNow(localStore: localStore, folderURL: remoteDir, outboxStore: outbox)
        XCTAssertEqual(r1.pushedCount + r1.pulledCount + r1.updatedLocalCount + r1.updatedRemoteCount, 1)

        // Sync #2 and #3 must be completely idempotent (0 mutations).
        let r2 = TripFolderSyncEngine.syncNow(localStore: localStore, folderURL: remoteDir, outboxStore: outbox)
        let r3 = TripFolderSyncEngine.syncNow(localStore: localStore, folderURL: remoteDir, outboxStore: outbox)
        XCTAssertEqual(r2.totalChangedCount, 0)
        XCTAssertEqual(r3.totalChangedCount, 0)

        XCTAssertEqual(localStore.loadAll(), [expectedWinner])
        XCTAssertEqual(TripRecorderStore(storageDirectory: remoteDir).loadAll(), [expectedWinner])
    }

    func testR2_06_ArchiveTransferRespectsActiveScopeDeletionsAndProtectsCorruptedLocal() throws {
        let root = try makeTempDir("R2_06_ArchiveTransfer")
        defer { try? FileManager.default.removeItem(at: root) }

        let localDir = root.appendingPathComponent("Local", isDirectory: true)
        let remoteDir = root.appendingPathComponent("Remote", isDirectory: true)
        try FileManager.default.createDirectory(at: localDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: remoteDir, withIntermediateDirectories: true)

        let localStore = TripRecorderStore(storageDirectory: localDir)
        let outbox = TripSyncOutboxStore(storageDirectory: localDir)
        let scopeId = TripSyncOutboxStore.scopeId(for: remoteDir)

        let deletedPendingTrip = makeTrip(id: "scope-pending-del", note: "should-skip-1")
        let deletedConfirmedTrip = makeTrip(id: "scope-confirmed-del", note: "should-skip-2")
        let corruptId = "corrupt999999"
        let corruptTrip = makeTrip(id: corruptId, startedAt: 1_765_000_500, note: "should-not-overwrite-corrupt")
        let validTrip = makeTrip(id: "valid-import-id", startedAt: 1_765_000_800, note: "should-import")

        try outbox.recordPendingDeletion(sessionId: deletedPendingTrip.id, scopeId: scopeId)
        try outbox.recordConfirmedDeletion(sessionId: deletedConfirmedTrip.id, scopeId: scopeId)
        let corruptURL = localDir.appendingPathComponent("trip_1765000500_\(String(corruptId.prefix(8))).json")
        try Data("{ bad json".utf8).write(to: corruptURL)

        let bundle = TripBackupBundle(
            trips: [
                deletedPendingTrip,
                deletedConfirmedTrip,
                corruptTrip,
                validTrip
            ]
        )
        let bundleData = try JSONEncoder().encode(bundle)

        let report = TripArchiveTransfer.importData(
            bundleData,
            into: localStore,
            allowOverwrite: false,
            outboxStore: outbox,
            activeSyncScopeId: scopeId
        )

        XCTAssertEqual(report.importedCount, 1)
        XCTAssertEqual(report.skippedDeletedCount, 2)
        XCTAssertEqual(report.failedCount, 1)
        XCTAssertEqual(localStore.loadAll().map(\.id), [validTrip.id])
    }
}
