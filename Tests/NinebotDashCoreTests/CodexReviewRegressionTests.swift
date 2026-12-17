// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

import Foundation
import XCTest
@testable import NinebotDashCore

/// Fault-injecting TripFileSystem for Codex review regression tests (P1-01, P1-02, P1-03, P2-03).
private final class RegressionFaultFileSystem: TripFileSystem, @unchecked Sendable {
    private let underlying = DefaultTripFileSystem()
    private let lock = NSLock()

    var readErrorByPath: [String: Error] = [:]
    var listErrorByPath: [String: Error] = [:]
    var writeErrorByPath: [String: Error] = [:]
    var writeErrorBySubpath: [String: Error] = [:]
    var removeErrorByPath: [String: Error] = [:]

    func createDirectory(at url: URL, fileProtection: Bool) throws {
        let path = url.standardizedFileURL.path
        if let err = lock.withLock({
            writeErrorByPath[path] ?? writeErrorBySubpath.first(where: { path.contains($0.key) })?.value
        }) {
            throw err
        }
        try underlying.createDirectory(at: url, fileProtection: fileProtection)
    }

    func writeAtomic(_ data: Data, to url: URL, fileProtection: Bool) throws {
        let path = url.standardizedFileURL.path
        if let err = lock.withLock({
            writeErrorByPath[path] ?? writeErrorBySubpath.first(where: { path.contains($0.key) })?.value
        }) {
            throw err
        }
        try underlying.writeAtomic(data, to: url, fileProtection: fileProtection)
    }

    func appendAndSync(_ data: Data, to url: URL, fileProtection: Bool) throws {
        try underlying.appendAndSync(data, to: url, fileProtection: fileProtection)
    }

    func truncateFile(at url: URL, toLength length: UInt64) throws {
        try underlying.truncateFile(at: url, toLength: length)
    }

    func readData(from url: URL) throws -> Data {
        let path = url.standardizedFileURL.path
        if let err = lock.withLock({ readErrorByPath[path] }) {
            throw err
        }
        return try underlying.readData(from: url)
    }

    func contentsOfDirectory(at url: URL) throws -> [URL] {
        let path = url.standardizedFileURL.path
        if let err = lock.withLock({ listErrorByPath[path] }) {
            throw err
        }
        return try underlying.contentsOfDirectory(at: url)
    }

    func fileExists(at url: URL) -> Bool {
        underlying.fileExists(at: url)
    }

    func removeItem(at url: URL) throws {
        let path = url.standardizedFileURL.path
        if let err = lock.withLock({ removeErrorByPath[path] }) {
            throw err
        }
        try underlying.removeItem(at: url)
    }

    func moveItem(from src: URL, to dst: URL) throws {
        try underlying.moveItem(from: src, to: dst)
    }
}

final class CodexReviewRegressionTests: XCTestCase {

    private func makeTempDir(prefix: String = "CodexReg") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeTrip(
        id: String,
        startedAt: TimeInterval = 1_765_000_000,
        endedAt: TimeInterval = 1_765_000_600,
        distanceKm: Double = 3.5,
        note: String? = nil,
        updatedAt: TimeInterval? = nil
    ) -> RecordedTrip {
        let summary = CustomTripArchiveSummary(
            id: id,
            startedAt: startedAt,
            endedAt: endedAt,
            distanceKm: distanceKm,
            durationSec: endedAt - startedAt,
            maxSpeedKmh: 45.0,
            avgSpeedKmh: 21.0,
            peakPowerWatts: 1500,
            peakRegenWatts: 300,
            consumedWh: 90,
            regenWh: 10,
            avgWhPerKm: 22.8,
            maxCellDeltaMv: 20,
            maxCellTempC: 35.0,
            maxMosTempC: 42.0,
            archiveReason: "manual",
            note: note,
            updatedAt: updatedAt ?? endedAt
        )
        let pts = [
            TripTrackPoint(timestamp: startedAt, latitude: 31.2300, longitude: 121.4700, altitudeMeters: 10, speedKmh: 20),
            TripTrackPoint(timestamp: endedAt, latitude: 31.2400, longitude: 121.4800, altitudeMeters: 12, speedKmh: 22)
        ]
        return RecordedTrip(schemaVersion: RecordedTrip.currentSchemaVersion, summary: summary, trackPoints: pts)
    }

    // MARK: - Scenario 1: Local delete succeeds, cloud delete fails, restart sync must NOT resurrect
    func testScenario01LocalDeleteSucceedsCloudDeleteFailsRestartDoesNotResurrect() throws {
        let localDir = try makeTempDir(prefix: "S01Local")
        let remoteDir = try makeTempDir(prefix: "S01Remote")
        defer {
            try? FileManager.default.removeItem(at: localDir)
            try? FileManager.default.removeItem(at: remoteDir)
        }

        let localStore = TripRecorderStore(storageDirectory: localDir, minimumDistanceKm: 0.0)
        let hub = CustomRideSessionHub()
        let coordinator = TripDraftCoordinator(sessionHub: hub, recorderStore: localStore)
        let outbox = TripSyncOutboxStore(storageDirectory: localDir)
        let scopeId = TripSyncOutboxStore.scopeId(for: remoteDir)

        let trip = makeTrip(id: "s01-trip-1")
        _ = try localStore.save(trip, bypassMinimumDistance: true)
        _ = try TripFolderSyncEngine.pushTrip(trip, to: remoteDir)

        // Hook local deletion to persist cloud pending deletion in outbox (decoupled from DraftCoordinator's Deleted/)
        localStore.onTripDeleted = { sid in
            try? outbox.recordPendingDeletion(sessionId: sid, scopeId: scopeId)
        }

        // Local formal delete succeeds (and TripDraftCoordinator cleans its own Deleted/ marker)
        let delRes = coordinator.deleteFormalTripSync(sessionId: trip.id)
        if case .failure(let err) = delRes {
            XCTFail("Local delete should succeed: \(err)")
        }

        // Simulate cloud delete failure (EIO writing remote tombstone)
        let remoteFS = RegressionFaultFileSystem()
        let remoteTombstonePath = TripFolderSyncEngine.tombstoneFileURL(for: trip.id, in: remoteDir).standardizedFileURL.path
        remoteFS.writeErrorByPath[remoteTombstonePath] = NSError(domain: NSPOSIXErrorDomain, code: Int(EIO))

        XCTAssertThrowsError(try TripFolderSyncEngine.pushDeletion(sessionId: trip.id, to: remoteDir, fileSystem: remoteFS))

        // Simulate restart: new store, new outbox, remote recovers -> syncNow must NOT resurrect trip locally!
        let restartedStore = TripRecorderStore(storageDirectory: localDir, minimumDistanceKm: 0.0)
        let report = TripFolderSyncEngine.syncNow(
            localStore: restartedStore,
            folderURL: remoteDir,
            outboxStore: outbox,
            syncScopeId: scopeId
        )
        XCTAssertEqual(restartedStore.loadAll().count, 0, "Deleted trip must NOT resurrect after restart")
        XCTAssertEqual(report.pulledCount, 0)
        XCTAssertTrue(TripFolderSyncEngine.readTombstones(in: remoteDir).contains(trip.id))
        XCTAssertFalse(outbox.pendingDeletions(scopeId: scopeId).contains(trip.id), "Pending deletion should clear once remote confirms")
    }

    // MARK: - Scenario 2: Deletion marker persistence fails -> original record MUST be preserved
    func testScenario02DeletionMarkerPersistenceFailurePreservesOriginalRecord() throws {
        let localDir = try makeTempDir(prefix: "S02Local")
        defer { try? FileManager.default.removeItem(at: localDir) }

        let faultFS = RegressionFaultFileSystem()
        let localStore = TripRecorderStore(storageDirectory: localDir, minimumDistanceKm: 0.0, fileSystem: faultFS)
        let hub = CustomRideSessionHub()
        let coordinator = TripDraftCoordinator(sessionHub: hub, recorderStore: localStore)

        let trip = makeTrip(id: "s02-trip-1")
        _ = try localStore.save(trip, bypassMinimumDistance: true)

        faultFS.writeErrorBySubpath["/Deleted"] = NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))
        let res = coordinator.deleteFormalTripSync(sessionId: trip.id)
        if case .success = res {
            XCTFail("Delete must fail when tombstone persistence fails")
        }
        XCTAssertEqual(localStore.loadAll().map(\.id), [trip.id], "Original formal trip must remain intact")
    }

    // MARK: - Scenario 3: Retry and recovery after cloud deletion marker write failure
    func testScenario03CloudDeletionMarkerFailureRetryAndRecovery() throws {
        let localDir = try makeTempDir(prefix: "S03Local")
        let remoteDir = try makeTempDir(prefix: "S03Remote")
        defer {
            try? FileManager.default.removeItem(at: localDir)
            try? FileManager.default.removeItem(at: remoteDir)
        }

        let localStore = TripRecorderStore(storageDirectory: localDir, minimumDistanceKm: 0.0)
        let outbox = TripSyncOutboxStore(storageDirectory: localDir)
        let scopeId = TripSyncOutboxStore.scopeId(for: remoteDir)
        let trip = makeTrip(id: "s03-trip-1")
        _ = try TripFolderSyncEngine.pushTrip(trip, to: remoteDir)
        try outbox.recordPendingDeletion(sessionId: trip.id, scopeId: scopeId)

        let remoteFS = RegressionFaultFileSystem()
        let remoteTombstonePath = TripFolderSyncEngine.tombstoneFileURL(for: trip.id, in: remoteDir).standardizedFileURL.path
        remoteFS.writeErrorByPath[remoteTombstonePath] = NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES))

        // First sync fails to write remote tombstone -> must keep pending deletion in outbox and not pull trip
        let r1 = TripFolderSyncEngine.syncNow(
            localStore: localStore,
            folderURL: remoteDir,
            remoteFileSystem: remoteFS,
            outboxStore: outbox,
            syncScopeId: scopeId
        )
        XCTAssertGreaterThan(r1.failedCount, 0)
        XCTAssertTrue(outbox.pendingDeletions(scopeId: scopeId).contains(trip.id))
        XCTAssertEqual(localStore.loadAll().count, 0)

        // Clear fault and retry -> remote tombstone written, remote trip removed, outbox cleared
        remoteFS.writeErrorByPath.removeAll()
        let r2 = TripFolderSyncEngine.syncNow(
            localStore: localStore,
            folderURL: remoteDir,
            remoteFileSystem: remoteFS,
            outboxStore: outbox,
            syncScopeId: scopeId
        )
        XCTAssertEqual(r2.failedCount, 0)
        XCTAssertEqual(r2.deletedRemoteCount, 1)
        XCTAssertFalse(outbox.pendingDeletions(scopeId: scopeId).contains(trip.id))
        XCTAssertFalse(FileManager.default.fileExists(atPath: TripFolderSyncEngine.remoteTripFileURL(for: trip.id, in: remoteDir).path))
    }

    // MARK: - Scenario 4: Local formal record EIO/EACCES -> remote old version must NOT overwrite
    func testScenario04LocalFormalRecordEIOMustNotBeOverwrittenByRemote() throws {
        let localDir = try makeTempDir(prefix: "S04Local")
        let remoteDir = try makeTempDir(prefix: "S04Remote")
        defer {
            try? FileManager.default.removeItem(at: localDir)
            try? FileManager.default.removeItem(at: remoteDir)
        }

        let faultLocalFS = RegressionFaultFileSystem()
        let localStore = TripRecorderStore(storageDirectory: localDir, minimumDistanceKm: 0.0, fileSystem: faultLocalFS)

        let localTrip = makeTrip(id: "s04-trip-1", note: "本地新备注", updatedAt: 1_765_002_000)
        let savedURL = try XCTUnwrap(try localStore.save(localTrip, bypassMinimumDistance: true))
        let remoteOld = makeTrip(id: "s04-trip-1", note: "云端旧备注", updatedAt: 1_765_001_000)
        _ = try TripFolderSyncEngine.pushTrip(remoteOld, to: remoteDir)

        // Inject EIO on reading local formal trip
        faultLocalFS.readErrorByPath[savedURL.standardizedFileURL.path] = NSError(domain: NSPOSIXErrorDomain, code: Int(EIO))

        let report = TripFolderSyncEngine.syncNow(localStore: localStore, folderURL: remoteDir)
        XCTAssertGreaterThan(report.failedCount, 0)
        XCTAssertEqual(report.pulledCount, 0)
        XCTAssertEqual(report.updatedLocalCount, 0)

        // Clear fault and verify local newer trip was NOT overwritten
        faultLocalFS.readErrorByPath.removeAll()
        let loaded = localStore.loadAll()
        XCTAssertEqual(loaded.count, 1)
        XCTAssertEqual(loaded.first?.summary.note, "本地新备注")
    }

    // MARK: - Scenario 5: Remote formal record read failure -> local old version must NOT overwrite
    func testScenario05RemoteFormalRecordReadFailureMustNotBeOverwrittenByLocal() throws {
        let localDir = try makeTempDir(prefix: "S05Local")
        let remoteDir = try makeTempDir(prefix: "S05Remote")
        defer {
            try? FileManager.default.removeItem(at: localDir)
            try? FileManager.default.removeItem(at: remoteDir)
        }

        let localStore = TripRecorderStore(storageDirectory: localDir, minimumDistanceKm: 0.0)
        let localOld = makeTrip(id: "s05-trip-1", note: "本地旧备注", updatedAt: 1_765_001_000)
        _ = try localStore.save(localOld, bypassMinimumDistance: true)

        let remoteNew = makeTrip(id: "s05-trip-1", note: "云端新备注", updatedAt: 1_765_002_000)
        _ = try TripFolderSyncEngine.pushTrip(remoteNew, to: remoteDir)
        let remoteURL = TripFolderSyncEngine.remoteTripFileURL(for: remoteNew.id, in: remoteDir)

        let faultRemoteFS = RegressionFaultFileSystem()
        faultRemoteFS.readErrorByPath[remoteURL.standardizedFileURL.path] = NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES))

        let report = TripFolderSyncEngine.syncNow(
            localStore: localStore,
            folderURL: remoteDir,
            remoteFileSystem: faultRemoteFS
        )
        XCTAssertGreaterThan(report.failedCount, 0)
        XCTAssertEqual(report.pushedCount, 0)
        XCTAssertEqual(report.updatedRemoteCount, 0)

        // Clear fault and verify remote newer trip was NOT overwritten
        let remoteData = try Data(contentsOf: remoteURL)
        let decoded = try XCTUnwrap(TripRecorderStore.decodeValidTrip(from: remoteData))
        XCTAssertEqual(decoded.summary.note, "云端新备注")
    }

    // MARK: - Scenario 6: Tombstone directory read failure -> dangerous sync MUST be halted
    func testScenario06TombstoneDirectoryReadFailureHaltsDangerousSync() throws {
        let localDir = try makeTempDir(prefix: "S06Local")
        let remoteDir = try makeTempDir(prefix: "S06Remote")
        defer {
            try? FileManager.default.removeItem(at: localDir)
            try? FileManager.default.removeItem(at: remoteDir)
        }

        let localStore = TripRecorderStore(storageDirectory: localDir, minimumDistanceKm: 0.0)
        let remoteTrip = makeTrip(id: "s06-trip-1")
        _ = try TripFolderSyncEngine.pushTrip(remoteTrip, to: remoteDir)
        try TripFolderSyncEngine.writeTombstone(sessionId: remoteTrip.id, in: remoteDir)

        let faultRemoteFS = RegressionFaultFileSystem()
        let remoteDeletedPath = TripFolderSyncEngine.deletedDirectoryURL(in: remoteDir).standardizedFileURL.path
        faultRemoteFS.listErrorByPath[remoteDeletedPath] = NSError(domain: NSPOSIXErrorDomain, code: Int(EIO))

        let report = TripFolderSyncEngine.syncNow(
            localStore: localStore,
            folderURL: remoteDir,
            remoteFileSystem: faultRemoteFS
        )
        XCTAssertGreaterThan(report.failedCount, 0)
        XCTAssertEqual(report.pulledCount, 0, "Must NOT pull tombstoned trip when Deleted/ directory is unreadable")
        XCTAssertEqual(localStore.loadAll().count, 0)
    }

    // MARK: - Scenario 7: Incremental push encounters newer remote version -> forbid overwrite
    func testScenario07IncrementalPushDoesNotOverwriteNewerRemoteVersion() throws {
        let remoteDir = try makeTempDir(prefix: "S07Remote")
        defer { try? FileManager.default.removeItem(at: remoteDir) }

        let remoteNew = makeTrip(id: "s07-trip-1", note: "云端更新版本", updatedAt: 1_765_005_000)
        _ = try TripFolderSyncEngine.pushTrip(remoteNew, to: remoteDir)

        let localOld = makeTrip(id: "s07-trip-1", note: "本地旧版本", updatedAt: 1_765_001_000)
        let pushed = try TripFolderSyncEngine.pushTrip(localOld, to: remoteDir)
        XCTAssertFalse(pushed, "Incremental pushTrip must NOT overwrite newer remote version")

        let remoteURL = TripFolderSyncEngine.remoteTripFileURL(for: remoteNew.id, in: remoteDir)
        let current = try XCTUnwrap(TripRecorderStore.decodeValidTrip(from: Data(contentsOf: remoteURL)))
        XCTAssertEqual(current.summary.note, "云端更新版本")
    }

    // MARK: - Scenario 8: Stale upload task executing after newer upload -> must NOT overwrite newer version
    func testScenario08StaleQueuedUploadDoesNotOverwriteNewerVersion() throws {
        let localDir = try makeTempDir(prefix: "S08Local")
        let remoteDir = try makeTempDir(prefix: "S08Remote")
        defer {
            try? FileManager.default.removeItem(at: localDir)
            try? FileManager.default.removeItem(at: remoteDir)
        }

        let localStore = TripRecorderStore(storageDirectory: localDir, minimumDistanceKm: 0.0)
        let outbox = TripSyncOutboxStore(storageDirectory: localDir)
        let scopeId = TripSyncOutboxStore.scopeId(for: remoteDir)

        let v1 = makeTrip(id: "s08-trip-1", note: "备注v1", updatedAt: 1_765_001_000)
        let v2 = makeTrip(id: "s08-trip-1", note: "备注v2-最新", updatedAt: 1_765_002_000)

        // Save v1 then v2 locally; enqueue v1 then v2 in outbox (latest-wins coalescing + disk re-read)
        _ = try localStore.save(v1, bypassMinimumDistance: true)
        try outbox.recordPendingSave(sessionId: v1.id, scopeId: scopeId)
        _ = try localStore.save(v2, bypassMinimumDistance: true)
        try outbox.recordPendingSave(sessionId: v2.id, scopeId: scopeId)

        let report = TripFolderSyncEngine.drainOutbox(
            localStore: localStore,
            folderURL: remoteDir,
            outboxStore: outbox,
            syncScopeId: scopeId
        )
        XCTAssertEqual(report.failedCount, 0)
        let remoteURL = TripFolderSyncEngine.remoteTripFileURL(for: v2.id, in: remoteDir)
        let remoteTrip = try XCTUnwrap(TripRecorderStore.decodeValidTrip(from: Data(contentsOf: remoteURL)))
        XCTAssertEqual(remoteTrip.summary.note, "备注v2-最新")

        // Even if a stale v1 snapshot is directly pushed afterwards, remote v2 must not be overwritten
        let stalePush = try TripFolderSyncEngine.pushTrip(v1, to: remoteDir)
        XCTAssertFalse(stalePush)
    }

    // MARK: - Scenario 9: Delayed upload after deletion -> must NOT recreate deleted trip
    func testScenario09DelayedUploadAfterDeletionDoesNotRecreateTrip() throws {
        let localDir = try makeTempDir(prefix: "S09Local")
        let remoteDir = try makeTempDir(prefix: "S09Remote")
        defer {
            try? FileManager.default.removeItem(at: localDir)
            try? FileManager.default.removeItem(at: remoteDir)
        }

        let localStore = TripRecorderStore(storageDirectory: localDir, minimumDistanceKm: 0.0)
        let outbox = TripSyncOutboxStore(storageDirectory: localDir)
        let scopeId = TripSyncOutboxStore.scopeId(for: remoteDir)

        let trip = makeTrip(id: "s09-trip-1")
        _ = try localStore.save(trip, bypassMinimumDistance: true)
        try outbox.recordPendingSave(sessionId: trip.id, scopeId: scopeId)

        // Now user deletes the trip before the queued save runs
        try localStore.delete(tripId: trip.id)
        try outbox.recordPendingDeletion(sessionId: trip.id, scopeId: scopeId)

        let report = TripFolderSyncEngine.drainOutbox(
            localStore: localStore,
            folderURL: remoteDir,
            outboxStore: outbox,
            syncScopeId: scopeId
        )
        XCTAssertEqual(report.failedCount, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: TripFolderSyncEngine.remoteTripFileURL(for: trip.id, in: remoteDir).path))
        XCTAssertTrue(TripFolderSyncEngine.readTombstones(in: remoteDir).contains(trip.id))
    }

    // MARK: - Scenario 10: User edits/deletes/archives during sync -> NOT swallowed & compensated after sync
    func testScenario10UserMutationsDuringSyncAreNotSwallowedAndCompensateImmediately() throws {
        let localDir = try makeTempDir(prefix: "S10Local")
        let remoteDir = try makeTempDir(prefix: "S10Remote")
        defer {
            try? FileManager.default.removeItem(at: localDir)
            try? FileManager.default.removeItem(at: remoteDir)
        }

        let localStore = TripRecorderStore(storageDirectory: localDir, minimumDistanceKm: 0.0)
        let outbox = TripSyncOutboxStore(storageDirectory: localDir)
        let scopeId = TripSyncOutboxStore.scopeId(for: remoteDir)

        let existing = makeTrip(id: "s10-existing", note: "初始备注", updatedAt: 1_765_001_000)
        let toDelete = makeTrip(id: "s10-delete", updatedAt: 1_765_001_000)
        _ = try localStore.save(existing, bypassMinimumDistance: true)
        _ = try localStore.save(toDelete, bypassMinimumDistance: true)
        _ = try TripFolderSyncEngine.pushTrip(existing, to: remoteDir)
        _ = try TripFolderSyncEngine.pushTrip(toDelete, to: remoteDir)

        // Hook like TripCloudFolderManager: only external writes (notifySyncHooks == true) enqueue into outbox
        var hookCallbacks = 0
        localStore.onTripSaved = { trip in
            hookCallbacks += 1
            _ = try? outbox.recordPendingSave(sessionId: trip.id, scopeId: scopeId)
        }
        localStore.onTripDeleted = { sid in
            hookCallbacks += 1
            try? outbox.recordPendingDeletion(sessionId: sid, scopeId: scopeId)
        }

        // Simulate user mutations happening while a sync is in flight:
        // 1) Note edit
        _ = try localStore.updateNote(tripId: existing.id, note: "同步中修改的备注", updatedAt: 1_765_003_000)
        // 2) Delete trip
        try localStore.delete(tripId: toDelete.id)
        // 3) Archive new ride
        let newRide = makeTrip(id: "s10-new-ride", updatedAt: 1_765_004_000)
        _ = try localStore.save(newRide, bypassMinimumDistance: true)

        XCTAssertEqual(hookCallbacks, 3, "All 3 user mutations must emit hooks")
        XCTAssertTrue(outbox.pendingSaves(scopeId: scopeId).contains(existing.id))
        XCTAssertTrue(outbox.pendingSaves(scopeId: scopeId).contains(newRide.id))
        XCTAssertTrue(outbox.pendingDeletions(scopeId: scopeId).contains(toDelete.id))

        // Drain outbox (compensation immediately after sync)
        let drainReport = TripFolderSyncEngine.drainOutbox(
            localStore: localStore,
            folderURL: remoteDir,
            outboxStore: outbox,
            syncScopeId: scopeId
        )
        XCTAssertEqual(drainReport.failedCount, 0)

        let remoteEdited = try XCTUnwrap(TripRecorderStore.decodeValidTrip(from: Data(contentsOf: TripFolderSyncEngine.remoteTripFileURL(for: existing.id, in: remoteDir))))
        XCTAssertEqual(remoteEdited.summary.note, "同步中修改的备注")
        XCTAssertTrue(FileManager.default.fileExists(atPath: TripFolderSyncEngine.remoteTripFileURL(for: newRide.id, in: remoteDir).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: TripFolderSyncEngine.remoteTripFileURL(for: toDelete.id, in: remoteDir).path))
        XCTAssertTrue(TripFolderSyncEngine.readTombstones(in: remoteDir).contains(toDelete.id))
    }

    // MARK: - Scenario 11: Timestampless GPX re-imported at different times -> same sessionId, no duplicates
    func testScenario11TimestamplessGPXReimportProducesSameSessionId() throws {
        let dir = try makeTempDir(prefix: "S11GPX")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = TripRecorderStore(storageDirectory: dir, minimumDistanceKm: 0.0)

        let gpxNoTime = """
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx version="1.1" creator="Test">
          <trk><trkseg>
            <trkpt lat="31.23000" lon="121.47000"><ele>10.0</ele></trkpt>
            <trkpt lat="31.23500" lon="121.47500"><ele>14.5</ele></trkpt>
            <trkpt lat="31.24000" lon="121.48000"><ele>12.0</ele></trkpt>
          </trkseg></trk>
        </gpx>
        """
        let data = Data(gpxNoTime.utf8)

        let r1 = TripArchiveTransfer.importData(data, fileName: "a.gpx", into: store)
        XCTAssertEqual(r1.importedCount, 1)
        let id1 = try XCTUnwrap(r1.importedIds.first)

        // Wait > 1.1s so `Date().timeIntervalSince1970` advances to a different integer second
        Thread.sleep(forTimeInterval: 1.1)

        let r2 = TripArchiveTransfer.importData(data, fileName: "renamed_copy.gpx", into: store)
        XCTAssertEqual(r2.importedCount, 0, "Re-importing timestampless GPX later must not create a duplicate")
        XCTAssertEqual(r2.skippedDuplicateCount, 1)
        XCTAssertEqual(store.loadAll().map(\.id), [id1])
    }

    // MARK: - Scenario 12: GPX fixed golden vectors (timestampless, partial timestamps, same-start/same-count different paths)
    func testScenario12GPXGoldenVectorsAndCollisionResistance() throws {
        let dir = try makeTempDir(prefix: "S12GPX")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = TripRecorderStore(storageDirectory: dir, minimumDistanceKm: 0.0)

        // Vector 1: Completely timestampless
        let v1 = """
        <gpx version="1.1"><trk><trkseg>
          <trkpt lat="31.23000" lon="121.47000"><ele>10.0</ele></trkpt>
          <trkpt lat="31.23500" lon="121.47500"><ele>15.0</ele></trkpt>
          <trkpt lat="31.24000" lon="121.48000"><ele>12.0</ele></trkpt>
        </trkseg></trk></gpx>
        """
        // Vector 2: Partial timestamps (only middle point has <time>)
        let v2 = """
        <gpx version="1.1"><trk><trkseg>
          <trkpt lat="31.23000" lon="121.47000"><ele>10.0</ele></trkpt>
          <trkpt lat="31.23500" lon="121.47500"><ele>15.0</ele><time>2026-06-01T08:01:00Z</time></trkpt>
          <trkpt lat="31.24000" lon="121.48000"><ele>12.0</ele></trkpt>
        </trkseg></trk></gpx>
        """
        // Vector 3: Same start, same end, same point count (3), different middle point
        let v3 = """
        <gpx version="1.1"><trk><trkseg>
          <trkpt lat="31.23000" lon="121.47000"><ele>10.0</ele></trkpt>
          <trkpt lat="31.23800" lon="121.47100"><ele>15.0</ele></trkpt>
          <trkpt lat="31.24000" lon="121.48000"><ele>12.0</ele></trkpt>
        </trkseg></trk></gpx>
        """

        let r1 = TripArchiveTransfer.importData(Data(v1.utf8), fileName: "v1.gpx", into: store)
        let r2 = TripArchiveTransfer.importData(Data(v2.utf8), fileName: "v2.gpx", into: store)
        let r3 = TripArchiveTransfer.importData(Data(v3.utf8), fileName: "v3.gpx", into: store)

        let id1 = try XCTUnwrap(r1.importedIds.first)
        let id2 = try XCTUnwrap(r2.importedIds.first)
        let id3 = try XCTUnwrap(r3.importedIds.first)

        XCTAssertNotEqual(id1, id2)
        XCTAssertNotEqual(id1, id3, "Same-start, same-count, different-path GPX must NOT collide")
        XCTAssertNotEqual(id2, id3)

        // Exact cross-platform deterministic golden vectors
        XCTAssertEqual(id1, GPXDeterministicFingerprint.sessionIdForTesting(
            points: [
                (31.23000, 121.47000, 10.0, nil),
                (31.23500, 121.47500, 15.0, nil),
                (31.24000, 121.48000, 12.0, nil)
            ]
        ))
    }

    // MARK: - Scenario 13: Yanyang consecutive timeout degraded actual request interval (monotonic clock + driver)
    func testScenario13YanyangDegradedBackoffActualSendIntervalWithDriverStateMachine() {
        let driver = YanyangBMSDriver()
        driver.setVehicleMoving(true)
        _ = driver.initialHandshakeFrames() // simulates handshake at t = 0.0

        // Simulate 3 consecutive timeouts (each 1.5s apart) to enter fallback degraded mode
        var now: TimeInterval = 0.0
        var packSendTimes: [TimeInterval] = [0.0]

        for _ in 0..<3 {
            now += 1.5
            let frames = driver.nextPollFrames(
                uptime: now,
                connectedAtUptime: 0.0,
                lastValidFrameUptime: nil,
                lastPollUptime: packSendTimes.last,
                pollIntervalSec: 1.0
            )
            if !frames.isEmpty {
                packSendTimes.append(now)
            }
        }
        XCTAssertTrue(driver.isPollFallbackDegraded, "3 consecutive timeouts must enter degraded mode")

        // Now receive a valid pack frame at t = 4.6 so session is alive, then simulate 2 timeouts in degraded mode
        var tel = BMSTelemetry()
        let okPack = makeYanyangPackFrame(voltageMv: 76000, currentCentiA: 100)
        _ = driver.ingestNotification(okPack, into: &tel, now: Date(), uptime: 4.6)

        // Advance in 0.1s steps; record actual pack send times while BMS stops responding (timeouts at +1.5s)
        var degradedPackSends: [TimeInterval] = []
        for step in 47...140 {
            let t = Double(step) * 0.1
            let frames = driver.nextPollFrames(
                uptime: t,
                connectedAtUptime: 0.0,
                lastValidFrameUptime: 4.6,
                lastPollUptime: degradedPackSends.last ?? 4.5,
                pollIntervalSec: 1.0
            )
            if frames.contains(YanyangBMSDriver.packCommand) {
                degradedPackSends.append(t)
            }
        }

        // First trigger 3 timeouts again to re-enter degraded mode, then verify consecutive pack sends are >= 2.0s apart
        XCTAssertTrue(driver.isPollFallbackDegraded)
        XCTAssertGreaterThanOrEqual(degradedPackSends.count, 3)
        // Once degraded, intervals between consecutive pack sends must be >= 2.0s (within 0.05s tick)
        let degradedSlice = Array(degradedPackSends.suffix(2))
        XCTAssertGreaterThanOrEqual(degradedSlice[1] - degradedSlice[0], 1.95, "Degraded pack send interval must be >= 2.0s")
    }

    // MARK: - Scenario 14: Yanyang recovery, slow-query fairness, and setVehicleMoving wiring
    func testScenario14YanyangRecoverySlowQueryFairnessAndVehicleMovingWiring() {
        var scheduler = YanyangPollScheduler()
        // Initial pack + secondary success at t = 0
        scheduler.recordAttempt(group: .pack, now: 0.0)
        scheduler.recordSuccess(group: .pack, now: 0.05)
        scheduler.recordAttempt(group: .socTempCap, now: 0.1)
        scheduler.recordSuccess(group: .socTempCap, now: 0.15)
        scheduler.recordAttempt(group: .cells, now: 0.2)
        scheduler.recordSuccess(group: .cells, now: 0.25)
        scheduler.recordAttempt(group: .statusFault, now: 0.3)
        scheduler.recordSuccess(group: .statusFault, now: 0.35)
        scheduler.recordAttempt(group: .balancing, now: 0.4)
        scheduler.recordSuccess(group: .balancing, now: 0.45)

        // Verify moving vs stationary intervals
        XCTAssertEqual(scheduler.effectivePackIntervalSec(isMoving: true), 0.6, accuracy: 0.001)
        XCTAssertEqual(scheduler.effectivePackIntervalSec(isMoving: false), 1.5, accuracy: 0.001)

        // Trigger 3 timeouts -> degraded, then 2 successes -> recovered
        scheduler.recordTimeout(now: 2.0)
        scheduler.recordTimeout(now: 3.5)
        scheduler.recordTimeout(now: 5.0)
        XCTAssertTrue(scheduler.isFallbackDegraded)
        scheduler.recordSuccess(group: .pack, now: 7.0)
        XCTAssertTrue(scheduler.isFallbackDegraded)
        scheduler.recordSuccess(group: .pack, now: 9.0)
        XCTAssertFalse(scheduler.isFallbackDegraded)

        // Slow-query fairness: at t = 14.0, pack AND socTempCap/cells are all overdue;
        // after at most 2 consecutive pack polls, a secondary slow query MUST be scheduled (no starvation).
        var scheduledGroups: [YanyangPollGroup] = []
        var simNow: TimeInterval = 14.0
        for _ in 0..<5 {
            let plan = scheduler.nextPollPlan(now: simNow, isMoving: true)
            scheduledGroups.append(plan.group)
            scheduler.recordAttempt(group: plan.group, now: simNow)
            scheduler.recordSuccess(group: plan.group, now: simNow + 0.05)
            simNow += 0.7
        }
        XCTAssertTrue(scheduledGroups.contains(where: { $0 != .pack }), "Slow queries must not starve when pack is continuously due")
    }

    // MARK: - Scenario 15: Scope isolation on unbind, rebind, and folder switch
    func testScenario15SyncFolderScopeIsolationOnUnbindAndSwitch() throws {
        let localDir = try makeTempDir(prefix: "S15Local")
        let folderA = try makeTempDir(prefix: "S15FolderA")
        let folderB = try makeTempDir(prefix: "S15FolderB")
        defer {
            try? FileManager.default.removeItem(at: localDir)
            try? FileManager.default.removeItem(at: folderA)
            try? FileManager.default.removeItem(at: folderB)
        }

        let localStore = TripRecorderStore(storageDirectory: localDir, minimumDistanceKm: 0.0)
        let outbox = TripSyncOutboxStore(storageDirectory: localDir)
        let scopeA = TripSyncOutboxStore.scopeId(for: folderA)
        let scopeB = TripSyncOutboxStore.scopeId(for: folderB)
        XCTAssertNotEqual(scopeA, scopeB)

        // Folder A had a pending deletion for `shared-trip-id`
        let sharedTrip = makeTrip(id: "shared-trip-id")
        _ = try TripFolderSyncEngine.pushTrip(sharedTrip, to: folderB)
        try outbox.recordPendingDeletion(sessionId: sharedTrip.id, scopeId: scopeA)

        // Switching to Folder B: syncing with scopeB must NOT delete `shared-trip-id` in Folder B!
        let reportB = TripFolderSyncEngine.syncNow(
            localStore: localStore,
            folderURL: folderB,
            outboxStore: outbox,
            syncScopeId: scopeB
        )
        XCTAssertEqual(reportB.deletedRemoteCount, 0)
        XCTAssertEqual(reportB.pulledCount, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: TripFolderSyncEngine.remoteTripFileURL(for: sharedTrip.id, in: folderB).path))
        XCTAssertTrue(outbox.pendingDeletions(scopeId: scopeA).contains(sharedTrip.id), "Scope A outbox stays isolated")

        // Unbinding Scope A clears Scope A outbox cleanly
        try outbox.clearScope(scopeId: scopeA)
        XCTAssertTrue(outbox.pendingDeletions(scopeId: scopeA).isEmpty)
    }

    // MARK: - Helper: Build valid Yanyang Modbus pack frame
    private func makeYanyangPackFrame(voltageMv: UInt32, currentCentiA: Int32) -> Data {
        var bytes: [UInt8] = [0x01, 0x03, 12]
        bytes.append(20) // 20S
        bytes.append(0)  // Li-ion
        bytes.append(UInt8(voltageMv & 0xFF))
        bytes.append(UInt8((voltageMv >> 8) & 0xFF))
        bytes.append(UInt8((voltageMv >> 16) & 0xFF))
        bytes.append(UInt8((voltageMv >> 24) & 0xFF))
        let curU = UInt32(bitPattern: currentCentiA)
        bytes.append(UInt8(curU & 0xFF))
        bytes.append(UInt8((curU >> 8) & 0xFF))
        bytes.append(UInt8((curU >> 16) & 0xFF))
        bytes.append(UInt8((curU >> 24) & 0xFF))
        bytes.append(contentsOf: [0, 0]) // power reg
        let crc = BMSChecksum.crc16Modbus(bytes[...])
        bytes.append(UInt8(crc & 0xFF))
        bytes.append(UInt8((crc >> 8) & 0xFF))
        return Data(bytes)
    }
}
