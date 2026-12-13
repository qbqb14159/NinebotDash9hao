// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

import Foundation
import XCTest
@testable import NinebotDashCore

/// Fault-injectable TripFileSystem wrapper around DefaultTripFileSystem for deterministic robustness tests.
private final class FaultInjectingTripFileSystem: TripFileSystem, @unchecked Sendable {
    private let base = DefaultTripFileSystem()
    private let lock = NSLock()
    var writeAtomicHook: ((URL, Data) throws -> Void)?
    var afterWriteAtomicHook: ((URL, Data) -> Void)?
    var appendAndSyncHook: ((URL, Data) throws -> Void)?
    var readDataHook: ((URL) throws -> Void)?
    var contentsOfDirectoryHook: ((URL) throws -> Void)?
    var removeItemHook: ((URL) throws -> Void)?
    var afterRemoveItemHook: ((URL) -> Void)?

    func createDirectory(at url: URL, fileProtection: Bool) throws {
        try base.createDirectory(at: url, fileProtection: fileProtection)
    }

    func writeAtomic(_ data: Data, to url: URL, fileProtection: Bool) throws {
        let hook = lock.withLock { writeAtomicHook }
        if let hook {
            try hook(url, data)
        }
        try base.writeAtomic(data, to: url, fileProtection: fileProtection)
        let afterHook = lock.withLock { afterWriteAtomicHook }
        afterHook?(url, data)
    }

    func appendAndSync(_ data: Data, to url: URL, fileProtection: Bool) throws {
        let hook = lock.withLock { appendAndSyncHook }
        if let hook {
            try hook(url, data)
        }
        try base.appendAndSync(data, to: url, fileProtection: fileProtection)
    }

    func truncateFile(at url: URL, toLength length: UInt64) throws {
        try base.truncateFile(at: url, toLength: length)
    }

    func readData(from url: URL) throws -> Data {
        let hook = lock.withLock { readDataHook }
        if let hook {
            try hook(url)
        }
        return try base.readData(from: url)
    }

    func contentsOfDirectory(at url: URL) throws -> [URL] {
        let hook = lock.withLock { contentsOfDirectoryHook }
        if let hook {
            try hook(url)
        }
        return try base.contentsOfDirectory(at: url)
    }

    func fileExists(at url: URL) -> Bool {
        base.fileExists(at: url)
    }

    func removeItem(at url: URL) throws {
        let hook = lock.withLock { removeItemHook }
        if let hook {
            try hook(url)
        }
        try base.removeItem(at: url)
        let afterHook = lock.withLock { afterRemoveItemHook }
        afterHook?(url)
    }

    func moveItem(from src: URL, to dst: URL) throws {
        try base.moveItem(from: src, to: dst)
    }
}

final class TripPersistenceRobustnessTests: XCTestCase {

    private var tempDir: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        let base = FileManager.default.temporaryDirectory
        tempDir = base.appendingPathComponent("NinebotDashTripRobustness-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let dir = tempDir {
            try? FileManager.default.removeItem(at: dir)
        }
        try super.tearDownWithError()
    }

    /// Helper: feed `count` realistic 1-second ride telemetry samples at 36 km/h (10 m/s).
    private func feedRideSamples(
        into hub: CustomRideSessionHub,
        count: Int,
        startUptime: TimeInterval = 100.0,
        startWall: TimeInterval = 1_760_000_000.0,
        speedKmh: Double = 36.0,
        baseLat: Double = 31.2304,
        baseLon: Double = 121.4737
    ) {
        for i in 0..<count {
            var snap = TelemetrySnapshot()
            snap.telemetrySource = .vehicleBLE
            snap.bleConnected = true
            snap.speedKmh = speedKmh
            snap.hasGPSFix = true
            let t = TimeInterval(i)
            let coord = LiveTrackCoordinateSample(
                latitude: baseLat + Double(i) * 0.0001,
                longitude: baseLon + Double(i) * 0.0001,
                altitudeMeters: 12.0,
                fixUptimeSec: startUptime + t,
                sampleTimestampSec: startWall + t,
                isValidFix: true
            )
            _ = hub.ingestTelemetry(
                LiveRideTelemetryInput(
                    snapshot: snap,
                    monotonicUptimeSec: startUptime + t,
                    wallTimestampSec: startWall + t,
                    isStreaming: true,
                    gpsSpeedValid: true,
                    gpsAgeSeconds: 0.1,
                    coordinateSample: coord
                )
            )
        }
    }

    // MARK: - 1. Periodic Draft Flush + Cold-Start Crash Recovery

    func testPeriodicDraftFlushAndCrashRecoveryEndToEnd() throws {
        let store = TripRecorderStore(storageDirectory: tempDir)
        let hub1 = CustomRideSessionHub()
        let coord1 = TripDraftCoordinator(
            sessionHub: hub1,
            recorderStore: store,
            config: TripDraftCoordinatorConfig(flushIntervalSec: 15.0, flushPointThreshold: 30)
        )

        feedRideSamples(into: hub1, count: 40)
        let sessionId = try XCTUnwrap(hub1.currentSessionId)
        XCTAssertTrue(coord1.flushActiveDraftSync())
        XCTAssertTrue(FileManager.default.fileExists(atPath: coord1.draftMetaURL(for: sessionId).path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: coord1.draftTrackURL(for: sessionId).path))
        XCTAssertEqual(hub1.inMemoryTrackPointCount, 0, "已落盘轨迹点应立即从内存释放")
        XCTAssertEqual(hub1.totalRecordedTrackPointCount, 40)

        // Simulate abrupt app termination (kill -9) and cold-start with brand new hub & coordinator.
        let hub2 = CustomRideSessionHub()
        let coord2 = TripDraftCoordinator(sessionHub: hub2, recorderStore: store)
        let report = coord2.performStartupRecoverySync()
        XCTAssertEqual(report.recoverableDrafts.count, 1)
        XCTAssertEqual(report.recoverableDrafts.first?.sessionId, sessionId)
        XCTAssertEqual(report.recoverableDrafts.first?.trackPointCount, 40)

        let recoverResult = coord2.recoverDraftSync(sessionId: sessionId)
        switch recoverResult {
        case .success(let trip):
            XCTAssertEqual(trip.id, sessionId)
            XCTAssertEqual(trip.summary.archiveReason, "crash_recovery")
            XCTAssertEqual(trip.trackPoints.count, 40)
            XCTAssertGreaterThan(trip.summary.distanceKm, 0.35)
        case .failure(let err):
            XCTFail("Expected recovery success, got error: \(err)")
        }

        XCTAssertFalse(FileManager.default.fileExists(atPath: coord2.draftDirectoryURL(for: sessionId).path))
        let loaded = store.loadAll()
        XCTAssertEqual(loaded.count, 1)
        XCTAssertEqual(loaded.first?.id, sessionId)
        XCTAssertEqual(loaded.first?.trackPoints.count, 40)
    }

    // MARK: - 2. Archive Concurrency Isolation (New Ride Starts While Old Packet Saves)

    func testArchiveDetachIsolatesNewConcurrentRideSession() throws {
        let store = TripRecorderStore(storageDirectory: tempDir)
        let hub = CustomRideSessionHub()
        let coord = TripDraftCoordinator(sessionHub: hub, recorderStore: store)

        feedRideSamples(into: hub, count: 25, startUptime: 100.0, startWall: 1_760_000_000.0)
        let sessionA = try XCTUnwrap(hub.currentSessionId)
        XCTAssertTrue(coord.flushActiveDraftSync())

        // Append 5 tail points before freezing session A.
        feedRideSamples(into: hub, count: 5, startUptime: 125.0, startWall: 1_760_000_025.0, baseLat: 31.2350)
        let frozenA = try XCTUnwrap(hub.freezeAndDetachActiveSessionForArchive(at: 1_760_000_030.0, reason: "manual"))
        XCTAssertEqual(frozenA.sessionId, sessionA)
        XCTAssertNil(hub.currentSessionId, "冻结脱离后活动会话应立刻回到待机态")

        // Dispatch session A archive asynchronously while immediately starting session B.
        let expA = expectation(description: "archive session A")
        coord.archiveFrozenPacketAsync(frozenA) { result in
            if case .failure(let err) = result {
                XCTFail("Session A archive failed: \(err)")
            }
            expA.fulfill()
        }

        feedRideSamples(into: hub, count: 20, startUptime: 200.0, startWall: 1_760_001_000.0, baseLat: 31.3000)
        let sessionB = try XCTUnwrap(hub.currentSessionId)
        XCTAssertNotEqual(sessionA, sessionB, "新行程必须生成独立 sessionId")

        wait(for: [expA], timeout: 5.0)

        let frozenB = try XCTUnwrap(hub.freezeAndDetachActiveSessionForArchive(at: 1_760_001_020.0, reason: "manual"))
        let resB = coord.archiveFrozenPacketSync(frozenB)
        if case .failure(let err) = resB {
            XCTFail("Session B archive failed: \(err)")
        }

        let all = store.loadAll()
        XCTAssertEqual(all.count, 2)
        let tripA = try XCTUnwrap(all.first { $0.id == sessionA })
        let tripB = try XCTUnwrap(all.first { $0.id == sessionB })
        XCTAssertEqual(tripA.trackPoints.count, 30)
        XCTAssertEqual(tripB.trackPoints.count, 20)
        XCTAssertNotEqual(tripA.trackPoints.first?.latitude ?? 0, tripB.trackPoints.first?.latitude ?? 0)
    }

    // MARK: - 3. Strict Per-SessionId Archive Idempotency (Manual + Stop-Streaming + Power-Off)

    func testArchiveIdempotencyPreventsDuplicateFilesAcrossTriggers() throws {
        let store = TripRecorderStore(storageDirectory: tempDir)
        let hub = CustomRideSessionHub()
        let coord = TripDraftCoordinator(sessionHub: hub, recorderStore: store)

        feedRideSamples(into: hub, count: 25)
        let sessionId = try XCTUnwrap(hub.currentSessionId)

        // Trigger 1: stop_streaming
        let firstFreeze = hub.freezeAndDetachActiveSessionForArchive(at: 1_760_000_030.0, reason: "stop_streaming")
        // Trigger 2: manual
        let secondFreeze = hub.freezeAndDetachActiveSessionForArchive(at: 1_760_000_031.0, reason: "manual")
        // Trigger 3: power-off auto-stop after 5s debounce
        _ = hub.evaluatePowerOffAutoStop(isStreaming: true, bleConnected: false, vehicleMainPowerOn: false, isSimulated: false, at: 1_760_000_032.0)
        let powerOffAction = hub.evaluatePowerOffAutoStop(isStreaming: true, bleConnected: false, vehicleMainPowerOn: false, isSimulated: false, at: 1_760_000_038.0)

        XCTAssertNotNil(firstFreeze)
        XCTAssertNil(secondFreeze, "同一会话二次冻结必须幂等返回 nil")
        XCTAssertNil(powerOffAction?.frozenPacket, "熄火归档对已冻结会话不得生成重复包")

        let packet = try XCTUnwrap(firstFreeze)
        // Even if the same FrozenTripArchivePacket is submitted twice, only 1 formal file is created.
        _ = coord.archiveFrozenPacketSync(packet)
        _ = coord.archiveFrozenPacketSync(packet)

        let all = store.loadAll()
        XCTAssertEqual(all.count, 1)
        XCTAssertEqual(all.first?.id, sessionId)
    }

    // MARK: - 4. Long-Distance Ride (> 20,000 Track Points) Without Truncation & Bounded Memory

    func testLongDistanceRideOver20000PointsPreservesAllPointsAndBoundsMemory() throws {
        let store = TripRecorderStore(storageDirectory: tempDir)
        let hub = CustomRideSessionHub()
        let coord = TripDraftCoordinator(
            sessionHub: hub,
            recorderStore: store,
            config: TripDraftCoordinatorConfig(flushIntervalSec: 15.0, flushPointThreshold: 2_500)
        )

        let totalPoints = 25_000
        let batchSize = 2_500
        var maxInMemoryObserved = 0
        for batch in 0..<(totalPoints / batchSize) {
            let offset = batch * batchSize
            feedRideSamples(
                into: hub,
                count: batchSize,
                startUptime: 100.0 + TimeInterval(offset),
                startWall: 1_760_000_000.0 + TimeInterval(offset),
                speedKmh: 36.0
            )
            maxInMemoryObserved = max(maxInMemoryObserved, hub.inMemoryTrackPointCount)
            XCTAssertTrue(coord.flushActiveDraftSync())
            XCTAssertEqual(hub.inMemoryTrackPointCount, 0)
        }

        XCTAssertLessThan(maxInMemoryObserved, 5_000, "增量落盘释放后内存缓冲应远小于总点数")
        XCTAssertEqual(hub.totalRecordedTrackPointCount, totalPoints)

        let frozen = try XCTUnwrap(
            hub.freezeAndDetachActiveSessionForArchive(
                at: 1_760_000_000.0 + TimeInterval(totalPoints),
                reason: "manual"
            )
        )
        let result = coord.archiveFrozenPacketSync(frozen)
        switch result {
        case .success(let trip):
            XCTAssertEqual(trip.trackPoints.count, totalPoints, "超长骑行必须突破 20,000 点限制完整保留")
        case .failure(let err):
            XCTFail("Archive > 20,000 points failed: \(err)")
        }

        let loaded = store.loadAll()
        XCTAssertEqual(loaded.count, 1)
        XCTAssertEqual(loaded.first?.trackPoints.count, totalPoints)
    }

    // MARK: - 5. Write-Order Consistency (track.jsonl Ahead of meta.json)

    func testRecoveryHandlesTrackJSONLAheadOfMetaCheckpoint() throws {
        let store = TripRecorderStore(storageDirectory: tempDir)
        let hub = CustomRideSessionHub()
        let coord = TripDraftCoordinator(sessionHub: hub, recorderStore: store)

        feedRideSamples(into: hub, count: 15)
        let sessionId = try XCTUnwrap(hub.currentSessionId)
        XCTAssertTrue(coord.flushActiveDraftSync())

        // Simulate crash AFTER track.jsonl appended seq 16..20 & synced, BEFORE meta.json updated.
        let encoder = JSONEncoder()
        var extraBytes = Data()
        for seq in 16...20 {
            let pt = TripTrackPoint(
                timestamp: 1_760_000_000.0 + TimeInterval(seq),
                latitude: 31.24 + Double(seq) * 0.0001,
                longitude: 121.48 + Double(seq) * 0.0001,
                altitudeMeters: 10.0,
                speedKmh: 36.0,
                powerWatts: 600.0,
                cellDeltaMv: 20
            )
            let line = try encoder.encode(SequencedTripTrackPoint(seq: seq, point: pt))
            extraBytes.append(line)
            extraBytes.append(0x0A)
        }
        try store.underlyingFileSystem.appendAndSync(
            extraBytes,
            to: coord.draftTrackURL(for: sessionId),
            fileProtection: false
        )

        let freshCoord = TripDraftCoordinator(sessionHub: CustomRideSessionHub(), recorderStore: store)
        let report = freshCoord.performStartupRecoverySync()
        XCTAssertEqual(report.recoverableDrafts.count, 1)
        XCTAssertEqual(report.recoverableDrafts.first?.trackPointCount, 20)
        XCTAssertEqual(report.recoverableDrafts.first?.actualMaxSequence, 20)

        let res = freshCoord.recoverDraftSync(sessionId: sessionId)
        if case .success(let trip) = res {
            XCTAssertEqual(trip.trackPoints.count, 20)
        } else {
            XCTFail("Expected recovery of all 20 points when track.jsonl is ahead of meta.json")
        }
    }

    // MARK: - 6. Corrupted Tail Truncation in track.jsonl

    func testCorruptedTrackJSONLTailIsSafelyTruncatedAndResumable() throws {
        let store = TripRecorderStore(storageDirectory: tempDir)
        let hub = CustomRideSessionHub()
        let coord = TripDraftCoordinator(sessionHub: hub, recorderStore: store)

        feedRideSamples(into: hub, count: 18)
        let sessionId = try XCTUnwrap(hub.currentSessionId)
        XCTAssertTrue(coord.flushActiveDraftSync())

        let trackURL = coord.draftTrackURL(for: sessionId)
        let partialGarbage = Data("{\"seq\":19,\"point\":{\"timestamp\":17600000".utf8)
        try store.underlyingFileSystem.appendAndSync(partialGarbage, to: trackURL, fileProtection: false)

        let parsed = coord.parseTrackJSONL(at: trackURL, truncateCorruptedTail: true)
        XCTAssertTrue(parsed.hadCorruptedTail)
        XCTAssertEqual(parsed.points.count, 18)
        XCTAssertEqual(parsed.maxValidSequence, 18)

        // Append a new valid line after truncation and verify clean parse.
        let validNext = SequencedTripTrackPoint(
            seq: 19,
            point: TripTrackPoint(
                timestamp: 1_760_000_019.0,
                latitude: 31.25,
                longitude: 121.49,
                altitudeMeters: 10.0,
                speedKmh: 36.0,
                powerWatts: 500.0,
                cellDeltaMv: nil
            )
        )
        var lineData = try JSONEncoder().encode(validNext)
        lineData.append(0x0A)
        try store.underlyingFileSystem.appendAndSync(lineData, to: trackURL, fileProtection: false)

        let reparsed = coord.parseTrackJSONL(at: trackURL, truncateCorruptedTail: false)
        XCTAssertFalse(reparsed.hadCorruptedTail)
        XCTAssertEqual(reparsed.points.count, 19)
        XCTAssertEqual(reparsed.maxValidSequence, 19)
    }

    // MARK: - 7. Corrupted Formal Trip Quarantined (Never Silently Deleted) + Recovered from Draft

    func testCorruptedFormalTripIsQuarantinedAndRecoveredFromValidDraft() throws {
        let store = TripRecorderStore(storageDirectory: tempDir)
        let hub = CustomRideSessionHub()
        let coord = TripDraftCoordinator(sessionHub: hub, recorderStore: store)

        feedRideSamples(into: hub, count: 22)
        let sessionId = try XCTUnwrap(hub.currentSessionId)
        XCTAssertTrue(coord.flushActiveDraftSync())

        // Write a corrupted formal file with the same sessionId.
        let corruptedFormalURL = tempDir.appendingPathComponent("trip_1760000000_\(sessionId).json")
        try Data("{corrupted-json-truncated".utf8).write(to: corruptedFormalURL)

        let freshCoord = TripDraftCoordinator(sessionHub: CustomRideSessionHub(), recorderStore: store)
        let report = freshCoord.performStartupRecoverySync()

        // Corrupted formal file must be moved to Quarantine/, not silently deleted.
        XCTAssertFalse(FileManager.default.fileExists(atPath: corruptedFormalURL.path))
        XCTAssertEqual(report.quarantinedArtifacts.count, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: report.quarantinedArtifacts[0].quarantinedURL.path))
        XCTAssertTrue(report.quarantinedArtifacts[0].quarantinedURL.path.contains("Quarantine"))

        // Valid draft must still be surfaced for recovery.
        XCTAssertEqual(report.recoverableDrafts.count, 1)
        XCTAssertEqual(report.recoverableDrafts.first?.sessionId, sessionId)

        let recovered = freshCoord.recoverDraftSync(sessionId: sessionId)
        if case .success(let trip) = recovered {
            XCTAssertEqual(trip.id, sessionId)
            XCTAssertEqual(trip.trackPoints.count, 22)
        } else {
            XCTFail("Expected recovery from valid draft after quarantining corrupted formal file")
        }
    }

    // MARK: - 8. Unified Arbitration Deduplicates Valid Formal File + Stale PendingRetry + Stale Draft

    func testStartupArbitrationCleansRedundantDraftAndPendingRetryWhenFormalTripIsValid() throws {
        let store = TripRecorderStore(storageDirectory: tempDir)
        let hub = CustomRideSessionHub()
        let coord = TripDraftCoordinator(sessionHub: hub, recorderStore: store)

        feedRideSamples(into: hub, count: 25)
        let sessionId = try XCTUnwrap(hub.currentSessionId)
        XCTAssertTrue(coord.flushActiveDraftSync())

        let summary = CustomTripArchiveSummary(
            id: sessionId,
            startedAt: 1_760_000_000.0,
            endedAt: 1_760_000_025.0,
            distanceKm: 0.25,
            durationSec: 25.0,
            maxSpeedKmh: 36.0,
            avgSpeedKmh: 36.0,
            peakPowerWatts: 650.0,
            peakRegenWatts: 0.0,
            consumedWh: 5.0,
            regenWh: 0.0,
            avgWhPerKm: 20.0,
            maxCellDeltaMv: nil,
            maxCellTempC: nil,
            maxMosTempC: nil,
            archiveReason: "manual"
        )
        let formalTrip = RecordedTrip(summary: summary, trackPoints: [])
        _ = try store.save(formalTrip)

        // Also leave behind a redundant PendingRetries/<sessionId>.json and Drafts/<sessionId>/.
        let pendingDir = tempDir.appendingPathComponent("PendingRetries", isDirectory: true)
        try FileManager.default.createDirectory(at: pendingDir, withIntermediateDirectories: true)
        let pendingRecord = PendingRetryTripRecord(trip: formalTrip, retryCount: 1, lastErrorMessage: "old")
        try JSONEncoder().encode(pendingRecord).write(to: coord.pendingRetryURL(for: sessionId))

        let freshCoord = TripDraftCoordinator(sessionHub: CustomRideSessionHub(), recorderStore: store)
        let report = freshCoord.performStartupRecoverySync()
        XCTAssertTrue(report.cleanedRedundantSessionIds.contains(sessionId))
        XCTAssertTrue(report.recoverableDrafts.isEmpty)
        XCTAssertTrue(report.pendingFailedTrips.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: coord.draftDirectoryURL(for: sessionId).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: coord.pendingRetryURL(for: sessionId).path))
        XCTAssertEqual(store.loadAll().count, 1)
    }

    // MARK: - 9. ENOSPC Disk-Full Injection -> PendingRetries -> Auto-Retry Succeeds

    func testENOSPCFailureEnqueuesPendingRetryAndAutoRetriesSuccessfully() throws {
        let faultFS = FaultInjectingTripFileSystem()
        let counterLock = NSLock()
        var formalWriteAttempts = 0
        faultFS.writeAtomicHook = { url, _ in
            if url.lastPathComponent.hasPrefix("trip_") {
                let attempt = counterLock.withLock { () -> Int in
                    formalWriteAttempts += 1
                    return formalWriteAttempts
                }
                if attempt <= 2 {
                    throw NSError(
                        domain: NSCocoaErrorDomain,
                        code: NSFileWriteOutOfSpaceError,
                        userInfo: [NSLocalizedDescriptionKey: "No space left on device"]
                    )
                }
            }
        }

        let store = TripRecorderStore(storageDirectory: tempDir, fileSystem: faultFS)
        let hub = CustomRideSessionHub()
        let fastConfig = TripDraftCoordinatorConfig(
            flushIntervalSec: 15.0,
            flushPointThreshold: 30,
            retryBackoffIntervalsSec: [0.05, 0.05, 0.05],
            maxAutoRetries: 3
        )
        let coord = TripDraftCoordinator(sessionHub: hub, recorderStore: store, config: fastConfig)

        let savedExp = expectation(description: "auto retry succeeds on 3rd attempt")
        coord.setOnTripSaved { saved in
            XCTAssertEqual(saved.trackPoints.count, 20)
            savedExp.fulfill()
        }

        feedRideSamples(into: hub, count: 20)
        let packet = try XCTUnwrap(hub.freezeAndDetachActiveSessionForArchive(at: 1_760_000_025.0, reason: "manual"))
        let initialResult = coord.archiveFrozenPacketSync(packet)
        switch initialResult {
        case .success:
            XCTFail("Expected initial ENOSPC failure")
        case .failure(let err):
            if case .outOfSpace = err {
                XCTAssertTrue(err.userFacingMessage.contains("存储空间不足"))
            } else {
                XCTFail("Expected .outOfSpace, got \(err)")
            }
        }

        XCTAssertEqual(coord.currentState().pendingFailedTrips.count, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: coord.pendingRetryURL(for: packet.sessionId).path))

        wait(for: [savedExp], timeout: 5.0)
        coord.waitForPendingIO()

        XCTAssertTrue(coord.currentState().pendingFailedTrips.isEmpty)
        XCTAssertNil(coord.currentState().lastErrorMessage)
        XCTAssertEqual(store.loadAll().count, 1)
    }

    // MARK: - 10. Total Disk Unwritable -> In-Memory Fallback + Chinese Error Banner + Manual Retry

    func testUnwritableDiskKeepsInMemoryPendingTripAndManualRetrySucceeds() throws {
        let faultFS = FaultInjectingTripFileSystem()
        let lock = NSLock()
        var blockAllWrites = true
        faultFS.writeAtomicHook = { _, _ in
            let blocked = lock.withLock { blockAllWrites }
            if blocked {
                throw NSError(
                    domain: NSCocoaErrorDomain,
                    code: NSFileWriteNoPermissionError,
                    userInfo: [NSLocalizedDescriptionKey: "Permission denied"]
                )
            }
        }

        let store = TripRecorderStore(storageDirectory: tempDir, fileSystem: faultFS)
        let hub = CustomRideSessionHub()
        let coord = TripDraftCoordinator(
            sessionHub: hub,
            recorderStore: store,
            config: TripDraftCoordinatorConfig(
                flushIntervalSec: 15.0,
                flushPointThreshold: 30,
                retryBackoffIntervalsSec: [0.02],
                maxAutoRetries: 0
            )
        )

        feedRideSamples(into: hub, count: 20)
        let packet = try XCTUnwrap(hub.freezeAndDetachActiveSessionForArchive(at: 1_760_000_025.0, reason: "manual"))
        let first = coord.archiveFrozenPacketSync(packet)
        if case .success = first {
            XCTFail("Expected failure when disk is unwritable")
        }

        let state = coord.currentState()
        XCTAssertEqual(state.pendingFailedTrips.count, 1, "磁盘完全不可写时必须保留内存兜底记录")
        XCTAssertNotNil(state.lastErrorMessage)
        XCTAssertTrue(state.lastErrorMessage?.contains("权限") == true)

        // Restore write permission and invoke manual retry.
        lock.withLock { blockAllWrites = false }
        let retryResult = coord.retryFailedTripSync(sessionId: packet.sessionId)
        switch retryResult {
        case .success(let saved):
            XCTAssertEqual(saved.id, packet.sessionId)
            XCTAssertEqual(saved.trackPoints.count, 20)
        case .failure(let err):
            XCTFail("Manual retry should succeed after permission restored, got: \(err)")
        }

        XCTAssertTrue(coord.currentState().pendingFailedTrips.isEmpty)
        XCTAssertNil(coord.currentState().lastErrorMessage)
        XCTAssertEqual(store.loadAll().count, 1)
    }

    // MARK: - 11. Legacy Backward Compatibility (Stage 1 Summary-Only & Stage 2 schemaVersion = 1)

    func testLegacyStage1AndStage2FilesLoadExportDeleteWithoutRewriting() throws {
        let store = TripRecorderStore(storageDirectory: tempDir)

        // Stage 1 summary-only JSON (no schemaVersion, no trackPoints).
        let stage1Summary = CustomTripArchiveSummary(
            id: "LEGACY-STAGE1-001",
            startedAt: 1_750_000_000.0,
            endedAt: 1_750_000_600.0,
            distanceKm: 5.2,
            durationSec: 600.0,
            maxSpeedKmh: 45.0,
            avgSpeedKmh: 31.2,
            peakPowerWatts: 1800.0,
            peakRegenWatts: 300.0,
            consumedWh: 120.0,
            regenWh: 10.0,
            avgWhPerKm: 21.15,
            maxCellDeltaMv: 32,
            maxCellTempC: 39.0,
            maxMosTempC: 52.0,
            archiveReason: "stop_stream"
        )
        let stage1URL = tempDir.appendingPathComponent("trip_1750000000_LEGACY-STAGE1-001.json")
        let stage1Bytes = try JSONEncoder().encode(stage1Summary)
        try stage1Bytes.write(to: stage1URL)

        // Stage 2 schemaVersion = 1 RecordedTrip JSON.
        let stage2Summary = CustomTripArchiveSummary(
            id: "LEGACY-STAGE2-002",
            startedAt: 1_750_100_000.0,
            endedAt: 1_750_100_300.0,
            distanceKm: 2.8,
            durationSec: 300.0,
            maxSpeedKmh: 42.0,
            avgSpeedKmh: 33.6,
            peakPowerWatts: 1500.0,
            peakRegenWatts: 250.0,
            consumedWh: 65.0,
            regenWh: 5.0,
            avgWhPerKm: 21.4,
            maxCellDeltaMv: 25,
            maxCellTempC: 36.0,
            maxMosTempC: 48.0,
            archiveReason: "manual"
        )
        let stage2Trip = RecordedTrip(
            schemaVersion: 1,
            summary: stage2Summary,
            trackPoints: [
                TripTrackPoint(
                    timestamp: 1_750_100_010.0,
                    latitude: 31.23,
                    longitude: 121.47,
                    altitudeMeters: 10.0,
                    speedKmh: 32.0,
                    powerWatts: 700.0,
                    cellDeltaMv: 22
                )
            ]
        )
        let stage2URL = tempDir.appendingPathComponent("trip_1750100000_LEGACY-STAGE2-002.json")
        let stage2Bytes = try JSONEncoder().encode(stage2Trip)
        try stage2Bytes.write(to: stage2URL)

        // Startup recovery must not rewrite or quarantine legacy files.
        let coord = TripDraftCoordinator(sessionHub: CustomRideSessionHub(), recorderStore: store)
        let report = coord.performStartupRecoverySync()
        XCTAssertTrue(report.quarantinedArtifacts.isEmpty)
        let actualStage1 = try Data(contentsOf: stage1URL)
        let actualStage2 = try Data(contentsOf: stage2URL)
        XCTAssertEqual(actualStage1, stage1Bytes)
        XCTAssertEqual(actualStage2, stage2Bytes)

        let loaded = store.loadAll()
        XCTAssertEqual(loaded.count, 2)
        XCTAssertEqual(loaded.first?.id, "LEGACY-STAGE2-002")
        XCTAssertEqual(loaded.last?.id, "LEGACY-STAGE1-001")

        // GPX & CSV export + delete work cleanly.
        let gpxURL = try store.exportGPXFile(for: stage2Trip)
        let csvURL = try store.exportCSVFile(for: stage2Trip)
        XCTAssertTrue(FileManager.default.fileExists(atPath: gpxURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: csvURL.path))
        try store.delete(tripId: "LEGACY-STAGE1-001")
        XCTAssertEqual(store.loadAll().count, 1)
    }

    // MARK: - 12. Pure In-Memory Mode & Short-Move (< 100m) Filtering

    func testPureInMemoryHubWorksWithoutCoordinatorAndFiltersShortMoves() throws {
        // Pure in-memory mode (no TripDraftCoordinator attached).
        let hub = CustomRideSessionHub()
        feedRideSamples(into: hub, count: 25)
        let recorded = try XCTUnwrap(hub.finalizeAndArchiveRecordedTrip(at: 1_760_000_030.0, reason: "manual"))
        XCTAssertEqual(recorded.trackPoints.count, 25)
        XCTAssertGreaterThan(recorded.summary.distanceKm, 0.2)

        // Short move (< 100m, e.g. 5 seconds at 18 km/h = 25 meters) should be filtered out and draft cleaned.
        let store = TripRecorderStore(storageDirectory: tempDir)
        let hub2 = CustomRideSessionHub()
        let coord = TripDraftCoordinator(sessionHub: hub2, recorderStore: store)
        coord.startMonitoring()

        feedRideSamples(into: hub2, count: 5, speedKmh: 18.0)
        let shortSessionId = try XCTUnwrap(hub2.currentSessionId)
        XCTAssertTrue(coord.flushActiveDraftSync())
        XCTAssertTrue(FileManager.default.fileExists(atPath: coord.draftDirectoryURL(for: shortSessionId).path))

        let frozenShort = hub2.freezeAndDetachActiveSessionForArchive(at: 1_760_000_010.0, reason: "manual")
        XCTAssertNil(frozenShort, "短于 100 米的挪车不应生成正式归档包")
        coord.waitForPendingIO()

        XCTAssertTrue(store.loadAll().isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: coord.draftDirectoryURL(for: shortSessionId).path))
        coord.stopMonitoring()
    }

    // MARK: - 13. Previous Trip Save Failure Must Not Block New Ride Session

    func testPreviousTripSaveFailureDoesNotBlockNewRideSession() throws {
        let faultFS = FaultInjectingTripFileSystem()
        let lock = NSLock()
        var failFormalWrites = true
        faultFS.writeAtomicHook = { url, _ in
            let shouldFail = lock.withLock { failFormalWrites }
            if shouldFail, url.lastPathComponent.hasPrefix("trip_") {
                throw NSError(
                    domain: NSCocoaErrorDomain,
                    code: NSFileWriteOutOfSpaceError,
                    userInfo: [NSLocalizedDescriptionKey: "Disk full for session A"]
                )
            }
        }

        let store = TripRecorderStore(storageDirectory: tempDir, fileSystem: faultFS)
        let hub = CustomRideSessionHub()
        let coord = TripDraftCoordinator(
            sessionHub: hub,
            recorderStore: store,
            config: TripDraftCoordinatorConfig(
                flushIntervalSec: 15.0,
                flushPointThreshold: 30,
                retryBackoffIntervalsSec: [0.05],
                maxAutoRetries: 0
            )
        )

        // Ride A fails to save
        feedRideSamples(into: hub, count: 20, startUptime: 100.0, startWall: 1_760_000_000.0, baseLat: 31.20)
        let sessionA = try XCTUnwrap(hub.currentSessionId)
        let packetA = try XCTUnwrap(hub.freezeAndDetachActiveSessionForArchive(at: 1_760_000_025.0, reason: "manual"))
        if case .success = coord.archiveFrozenPacketSync(packetA) {
            XCTFail("Session A should fail to save")
        }
        XCTAssertEqual(coord.currentState().pendingFailedTrips.count, 1)

        // Disk recovers; Ride B starts immediately and saves cleanly without being blocked by Ride A's failure
        lock.withLock { failFormalWrites = false }
        feedRideSamples(into: hub, count: 25, startUptime: 200.0, startWall: 1_760_001_000.0, baseLat: 31.30)
        let sessionB = try XCTUnwrap(hub.currentSessionId)
        XCTAssertNotEqual(sessionA, sessionB)
        let packetB = try XCTUnwrap(hub.freezeAndDetachActiveSessionForArchive(at: 1_760_001_030.0, reason: "manual"))
        switch coord.archiveFrozenPacketSync(packetB) {
        case .success(let savedB):
            XCTAssertEqual(savedB.id, sessionB)
            XCTAssertEqual(savedB.trackPoints.count, 25)
        case .failure(let err):
            XCTFail("Session B must not be blocked by Session A failure: \(err)")
        }

        // Manually retry Session A -> both trips coexist independently
        if case .failure(let err) = coord.retryFailedTripSync(sessionId: sessionA) {
            XCTFail("Retry of Session A should succeed: \(err)")
        }
        let all = store.loadAll()
        XCTAssertEqual(all.count, 2)
        XCTAssertEqual(Set(all.map(\.id)), Set([sessionA, sessionB]))
    }

    // MARK: - 14. Consecutive Multi-Crash Recovery with Coexisting Corrupted Artifact

    func testConsecutiveMultiCrashRecoveryWithCoexistingCorruptedFile() throws {
        let store = TripRecorderStore(storageDirectory: tempDir)

        // Crash 1 leaves Draft 1
        let hub1 = CustomRideSessionHub()
        let coord1 = TripDraftCoordinator(sessionHub: hub1, recorderStore: store)
        feedRideSamples(into: hub1, count: 20, startUptime: 100.0, startWall: 1_760_000_000.0, baseLat: 31.21)
        let s1 = try XCTUnwrap(hub1.currentSessionId)
        XCTAssertTrue(coord1.flushActiveDraftSync())

        // Crash 2 leaves Draft 2
        let hub2 = CustomRideSessionHub()
        let coord2 = TripDraftCoordinator(sessionHub: hub2, recorderStore: store)
        feedRideSamples(into: hub2, count: 30, startUptime: 50.0, startWall: 1_760_003_600.0, baseLat: 31.25)
        let s2 = try XCTUnwrap(hub2.currentSessionId)
        XCTAssertNotEqual(s1, s2)
        XCTAssertTrue(coord2.flushActiveDraftSync())

        // Also leave a corrupted formal file for an unrelated session
        let brokenURL = tempDir.appendingPathComponent("trip_1760000100_BROKEN-999.json")
        try Data("{not-valid-json".utf8).write(to: brokenURL)

        // Cold start 3: unified arbitration must surface BOTH drafts independently and quarantine broken file
        let coord3 = TripDraftCoordinator(sessionHub: CustomRideSessionHub(), recorderStore: store)
        let report = coord3.performStartupRecoverySync()
        XCTAssertEqual(report.quarantinedArtifacts.count, 1)
        XCTAssertEqual(report.recoverableDrafts.count, 2)
        XCTAssertEqual(Set(report.recoverableDrafts.map(\.sessionId)), Set([s1, s2]))

        if case .failure(let err) = coord3.recoverDraftSync(sessionId: s1) {
            XCTFail("Recover s1 failed: \(err)")
        }
        if case .failure(let err) = coord3.recoverDraftSync(sessionId: s2) {
            XCTFail("Recover s2 failed: \(err)")
        }

        let all = store.loadAll()
        XCTAssertEqual(all.count, 2)
        let t1 = try XCTUnwrap(all.first { $0.id == s1 })
        let t2 = try XCTUnwrap(all.first { $0.id == s2 })
        XCTAssertEqual(t1.trackPoints.count, 20)
        XCTAssertEqual(t2.trackPoints.count, 30)
    }

    // MARK: - 15. Cross-Reboot Monotonic Clock Reset Preserves Active Duration Without Crash Gap

    func testCrossRebootMonotonicClockResetPreservesActiveDurationWithoutCrashGap() throws {
        let store = TripRecorderStore(storageDirectory: tempDir)
        let hub1 = CustomRideSessionHub()
        let coord1 = TripDraftCoordinator(sessionHub: hub1, recorderStore: store)

        // Ride for 30 seconds (29s of active intervals) at wall clock T=1_760_000_000, uptime=5000..5029
        feedRideSamples(into: hub1, count: 30, startUptime: 5000.0, startWall: 1_760_000_000.0)
        let sessionId = try XCTUnwrap(hub1.currentSessionId)
        let recordedDurationBeforeCrash = hub1.currentSessionDurationSec
        XCTAssertEqual(recordedDurationBeforeCrash, 29.0, accuracy: 0.5)
        XCTAssertTrue(coord1.flushActiveDraftSync())

        // Simulate device reboot 2 hours later (wall clock +7200s, monotonic uptime reset to 10s).
        let rebootTime: TimeInterval = 1_760_007_200.0
        let coord2 = TripDraftCoordinator(sessionHub: CustomRideSessionHub(), recorderStore: store)
        let report = coord2.performStartupRecoverySync(now: rebootTime)
        let draft = try XCTUnwrap(report.recoverableDrafts.first { $0.sessionId == sessionId })
        XCTAssertEqual(draft.durationSec, 29.0, accuracy: 0.5, "崩溃/重启间隔 2 小时绝不能计入有效骑行时长")

        let recovered = coord2.recoverDraftSync(sessionId: sessionId)
        switch recovered {
        case .success(let trip):
            XCTAssertEqual(trip.summary.durationSec, 29.0, accuracy: 0.5)
            XCTAssertLessThan(trip.summary.durationSec, 60.0)
        case .failure(let err):
            XCTFail("Recovery failed: \(err)")
        }
    }

    // MARK: - 16. Rev 2: Partial 17-Byte JSONL Write + ENOSPC -> Backoff -> Rescan/Truncate -> Full Archive

    func testPartial17ByteJSONLWriteThenENOSPCRescansTruncatesAndCompletesArchive() throws {
        let faultFS = FaultInjectingTripFileSystem()
        let baseFS = DefaultTripFileSystem()
        let lock = NSLock()
        var injectPartialENOSPC = false
        var appendCallCount = 0
        faultFS.appendAndSyncHook = { url, data in
            let shouldInject = lock.withLock { () -> Bool in
                appendCallCount += 1
                return injectPartialENOSPC
            }
            if shouldInject {
                // Actually write the first 17 bytes of partial JSONL to disk, then fail with ENOSPC!
                let partial = data.prefix(17)
                try baseFS.appendAndSync(partial, to: url, fileProtection: false)
                throw NSError(
                    domain: NSCocoaErrorDomain,
                    code: NSFileWriteOutOfSpaceError,
                    userInfo: [NSLocalizedDescriptionKey: "No space left after 17 bytes"]
                )
            }
        }

        let store = TripRecorderStore(storageDirectory: tempDir, fileSystem: faultFS)
        let hub = CustomRideSessionHub()
        let coord = TripDraftCoordinator(
            sessionHub: hub,
            recorderStore: store,
            config: TripDraftCoordinatorConfig(
                flushIntervalSec: 15.0,
                flushPointThreshold: 30,
                draftFlushFailureBackoffSec: [5.0, 15.0, 30.0]
            )
        )

        // Flush first 10 points cleanly.
        feedRideSamples(into: hub, count: 10, startUptime: 100.0, startWall: 1_760_000_000.0)
        let sid = try XCTUnwrap(hub.currentSessionId)
        XCTAssertTrue(coord.flushActiveDraftSync(now: 1_760_000_010.0))
        XCTAssertEqual(hub.inMemoryTrackPointCount, 0)

        // Feed 15 more points (seq 11..25) and trigger partial 17-byte write + ENOSPC.
        feedRideSamples(into: hub, count: 15, startUptime: 110.0, startWall: 1_760_000_010.0, baseLat: 31.2314)
        lock.withLock { injectPartialENOSPC = true }
        let failedFlush = coord.flushActiveDraftSync(now: 1_760_000_025.0)
        XCTAssertFalse(failedFlush, "部分写入 17 字节后 ENOSPC 必须返回失败")

        // Verify: meta.json checkpointSequence MUST stay at 10, memory points NOT released, error banner visible.
        let metaDataAfterFail = try Data(contentsOf: coord.draftMetaURL(for: sid))
        let metaAfterFail = try JSONDecoder().decode(TripDraftMeta.self, from: metaDataAfterFail)
        XCTAssertEqual(metaAfterFail.checkpointSequence, 10, "写入失败绝不能推进 checkpointSequence")
        XCTAssertEqual(hub.inMemoryTrackPointCount, 15, "未确认落盘的内存点绝不能被释放")
        XCTAssertTrue(coord.currentState().lastErrorMessage?.contains("存储空间不足") == true)

        // Verify backoff throttling: calling flush 1s later (within 5s cooldown) must skip disk I/O.
        let callsBeforeCooldown = lock.withLock { appendCallCount }
        XCTAssertFalse(coord.flushActiveDraftSync(now: 1_760_000_026.0))
        XCTAssertEqual(lock.withLock { appendCallCount }, callsBeforeCooldown, "冷却期内必须跳过重复刷盘")

        // Clear ENOSPC fault and retry after 5s cooldown -> must rescan, truncate 17-byte tail, append 11..25.
        lock.withLock { injectPartialENOSPC = false }
        XCTAssertTrue(coord.flushActiveDraftSync(now: 1_760_000_031.0))
        XCTAssertEqual(hub.inMemoryTrackPointCount, 0)
        XCTAssertNil(coord.currentState().lastErrorMessage)

        let metaAfterRecovery = try JSONDecoder().decode(TripDraftMeta.self, from: try Data(contentsOf: coord.draftMetaURL(for: sid)))
        XCTAssertEqual(metaAfterRecovery.checkpointSequence, 25)

        // Freeze & archive, then read actual formal JSON directly from disk to verify all 25 points intact.
        let packet = try XCTUnwrap(hub.freezeAndDetachActiveSessionForArchive(at: 1_760_000_035.0, reason: "manual"))
        if case .failure(let err) = coord.archiveFrozenPacketSync(packet) {
            XCTFail("Expected archive success after ENOSPC recovery, got: \(err)")
        }

        let formalFiles = try FileManager.default.contentsOfDirectory(at: tempDir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension.lowercased() == "json" }
        XCTAssertEqual(formalFiles.count, 1)
        let diskTrip = try JSONDecoder().decode(RecordedTrip.self, from: try Data(contentsOf: formalFiles[0]))
        XCTAssertEqual(diskTrip.id, sid)
        XCTAssertEqual(diskTrip.trackPoints.count, 25, "正式文件必须完整包含全部 25 个连续轨迹点")
        XCTAssertEqual(diskTrip.trackPoints.first?.latitude ?? 0, 31.2304, accuracy: 1e-6)
        XCTAssertEqual(diskTrip.trackPoints[10].latitude, 31.2314, accuracy: 1e-6)
        XCTAssertEqual(diskTrip.trackPoints.last?.latitude ?? 0, 31.2314 + 14.0 * 0.0001, accuracy: 1e-6)
    }

    // MARK: - 17. Rev 2: 40 Flushed + 10 Tail Points with EIO Read Failure -> Preserve Draft -> Retry Merges All 50

    func testArchiveWith40FlushedAnd10TailPointsHandlesEIOReadFailureAndRetriesToFull50Points() throws {
        let faultFS = FaultInjectingTripFileSystem()
        let lock = NSLock()
        var injectTrackEIO = false
        faultFS.readDataHook = { url in
            let shouldFail = lock.withLock { injectTrackEIO }
            if shouldFail && url.lastPathComponent == "track.jsonl" {
                throw POSIXError(.EIO)
            }
        }

        let store = TripRecorderStore(storageDirectory: tempDir, fileSystem: faultFS)
        let hub = CustomRideSessionHub()
        let coord = TripDraftCoordinator(
            sessionHub: hub,
            recorderStore: store,
            config: TripDraftCoordinatorConfig(retryBackoffIntervalsSec: [0.05], maxAutoRetries: 0)
        )

        // Flush 40 points to track.jsonl, then accumulate 10 more points in memory tail.
        feedRideSamples(into: hub, count: 40, startUptime: 100.0, startWall: 1_760_000_000.0)
        let sid = try XCTUnwrap(hub.currentSessionId)
        XCTAssertTrue(coord.flushActiveDraftSync())
        XCTAssertEqual(hub.inMemoryTrackPointCount, 0)

        feedRideSamples(into: hub, count: 10, startUptime: 140.0, startWall: 1_760_000_040.0, baseLat: 31.2344)
        XCTAssertEqual(hub.inMemoryTrackPointCount, 10)
        let packet = try XCTUnwrap(hub.freezeAndDetachActiveSessionForArchive(at: 1_760_000_055.0, reason: "manual"))
        XCTAssertEqual(packet.lastFlushedSequence, 40)
        XCTAssertEqual(packet.tailTrackPoints.count, 10)
        XCTAssertEqual(packet.totalTrackPointCount, 50)

        // Inject EIO when reading track.jsonl during archive.
        lock.withLock { injectTrackEIO = true }
        let failedResult = coord.archiveFrozenPacketSync(packet)
        if case .success = failedResult {
            XCTFail("track.jsonl 发生 EIO 读取失败时绝不能误报归档成功")
        }

        // Verify: NO partial formal file written, draft preserved untouched, Quarantine empty, error visible.
        let formalFilesDuringFault = try FileManager.default.contentsOfDirectory(at: tempDir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension.lowercased() == "json" }
        XCTAssertTrue(formalFilesDuringFault.isEmpty, "严禁写入仅含 10 点的残缺正式文件")
        XCTAssertTrue(FileManager.default.fileExists(atPath: coord.draftTrackURL(for: sid).path), "原草稿目录必须完整保留")
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.quarantineDirectoryURL.path), "EIO 读取失败绝不能移入 Quarantine")
        XCTAssertEqual(coord.currentState().pendingFailedTrips.count, 1)
        XCTAssertNotNil(coord.currentState().lastErrorMessage)

        // Clear EIO fault and retry -> must merge all 50 points and write complete formal file.
        lock.withLock { injectTrackEIO = false }
        switch coord.retryFailedTripSync(sessionId: sid) {
        case .success(let saved):
            XCTAssertEqual(saved.trackPoints.count, 50)
        case .failure(let err):
            XCTFail("解除 EIO 后重试应完整合并 50 点，实际失败：\(err)")
        }

        // Verify actual formal file on disk contains all 50 consecutive points, and draft is now cleaned up.
        let formalFilesAfterRetry = try FileManager.default.contentsOfDirectory(at: tempDir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension.lowercased() == "json" }
        XCTAssertEqual(formalFilesAfterRetry.count, 1)
        let diskTrip = try JSONDecoder().decode(RecordedTrip.self, from: try Data(contentsOf: formalFilesAfterRetry[0]))
        XCTAssertEqual(diskTrip.id, sid)
        XCTAssertEqual(diskTrip.trackPoints.count, 50)
        XCTAssertEqual(diskTrip.trackPoints.first?.latitude ?? 0, 31.2304, accuracy: 1e-6)
        XCTAssertEqual(diskTrip.trackPoints[40].latitude, 31.2344, accuracy: 1e-6)
        XCTAssertFalse(FileManager.default.fileExists(atPath: coord.draftDirectoryURL(for: sid).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: coord.pendingRetryURL(for: sid).path))
    }

    // MARK: - 18. Rev 2: Cross-Instance Idempotent Archive by Full sessionId Never Overwrites Formal File

    func testCrossInstanceIdempotentArchiveByFullSessionIdNeverOverwritesFormalTrip() throws {
        let store = TripRecorderStore(storageDirectory: tempDir)
        let hub1 = CustomRideSessionHub()
        let coord1 = TripDraftCoordinator(sessionHub: hub1, recorderStore: store)

        feedRideSamples(into: hub1, count: 50, startUptime: 100.0, startWall: 1_760_000_000.0)
        let sid = try XCTUnwrap(hub1.currentSessionId)
        let packet1 = try XCTUnwrap(hub1.freezeAndDetachActiveSessionForArchive(at: 1_760_000_060.0, reason: "manual"))
        if case .failure(let err) = coord1.archiveFrozenPacketSync(packet1) {
            XCTFail("Initial 50-point archive failed: \(err)")
        }

        // Recreate a brand-new TripDraftCoordinator (empty in-memory archivedSuccessSessionIds)
        // and submit a duplicate packet with the same full sessionId but only 5 tail points.
        let coord2 = TripDraftCoordinator(sessionHub: CustomRideSessionHub(), recorderStore: store)
        let shortDuplicatePacket = FrozenTripArchivePacket(
            sessionId: sid,
            summary: packet1.summary,
            tailTrackPoints: Array(packet1.tailTrackPoints.suffix(5)),
            lastFlushedSequence: 0,
            totalTrackPointCount: 5,
            reason: "manual",
            frozenAt: 1_760_000_065.0
        )
        switch coord2.archiveFrozenPacketSync(shortDuplicatePacket) {
        case .success(let returnedTrip):
            XCTAssertEqual(returnedTrip.id, sid)
            XCTAssertEqual(returnedTrip.trackPoints.count, 50, "跨实例幂等必须返回已有完整 50 点行程")
        case .failure(let err):
            XCTFail("Cross-instance idempotent archive should return existing trip, got: \(err)")
        }

        // Verify actual disk file is still 1 file with all 50 original points (never overwritten with 5 points).
        let formalFiles = try FileManager.default.contentsOfDirectory(at: tempDir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension.lowercased() == "json" }
        XCTAssertEqual(formalFiles.count, 1)
        let diskTrip = try JSONDecoder().decode(RecordedTrip.self, from: try Data(contentsOf: formalFiles[0]))
        XCTAssertEqual(diskTrip.trackPoints.count, 50)
    }

    // MARK: - 19. Rev 2: I/O Read Failure Never Quarantines or Deletes Valid Formal Files or Drafts

    func testIOReadFailureDuringStartupRecoveryNeverQuarantinesOrDeletesValidFiles() throws {
        let faultFS = FaultInjectingTripFileSystem()
        let lock = NSLock()
        var injectReadFailures = false
        faultFS.readDataHook = { url in
            let shouldFail = lock.withLock { injectReadFailures }
            guard shouldFail else { return }
            if url.lastPathComponent.hasPrefix("trip_") {
                throw POSIXError(.EIO)
            }
            if url.lastPathComponent == "track.jsonl" {
                throw NSError(
                    domain: NSCocoaErrorDomain,
                    code: NSFileReadNoPermissionError,
                    userInfo: [NSLocalizedDescriptionKey: "Permission denied reading track"]
                )
            }
        }

        let store = TripRecorderStore(storageDirectory: tempDir, fileSystem: faultFS)
        let hub1 = CustomRideSessionHub()
        let coord1 = TripDraftCoordinator(sessionHub: hub1, recorderStore: store)

        // Create 1 valid formal trip (session A, 25 points) and 1 valid draft (session B, 20 points).
        feedRideSamples(into: hub1, count: 25, startUptime: 100.0, startWall: 1_760_000_000.0)
        let sidA = try XCTUnwrap(hub1.currentSessionId)
        let packetA = try XCTUnwrap(hub1.freezeAndDetachActiveSessionForArchive(at: 1_760_000_030.0, reason: "manual"))
        _ = coord1.archiveFrozenPacketSync(packetA)

        feedRideSamples(into: hub1, count: 20, startUptime: 200.0, startWall: 1_760_000_200.0, baseLat: 31.25)
        let sidB = try XCTUnwrap(hub1.currentSessionId)
        XCTAssertTrue(coord1.flushActiveDraftSync())

        let formalFilesBefore = try FileManager.default.contentsOfDirectory(at: tempDir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension.lowercased() == "json" }
        XCTAssertEqual(formalFilesBefore.count, 1)
        let formalURL = formalFilesBefore[0]

        // Inject EIO on formal file & permissionDenied on draft track.jsonl, then run cold-start recovery.
        lock.withLock { injectReadFailures = true }
        let coord2 = TripDraftCoordinator(sessionHub: CustomRideSessionHub(), recorderStore: store)
        let report = coord2.performStartupRecoverySync()

        XCTAssertTrue(report.quarantinedArtifacts.isEmpty, "I/O 读取失败绝不能将有效文件移入 Quarantine")
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.quarantineDirectoryURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: formalURL.path), "有效正式文件必须保留在原路径")
        XCTAssertTrue(FileManager.default.fileExists(atPath: coord2.draftTrackURL(for: sidB).path), "有效草稿必须保留在原路径")
        XCTAssertNotNil(coord2.currentState().lastErrorMessage, "I/O 读取错误必须上报可见错误信息")

        // Clear read failures and verify both session A and session B recover completely.
        lock.withLock { injectReadFailures = false }
        let reportAfter = coord2.performStartupRecoverySync()
        XCTAssertTrue(reportAfter.quarantinedArtifacts.isEmpty)
        XCTAssertEqual(store.loadAll().first?.id, sidA)
        XCTAssertEqual(store.loadAll().first?.trackPoints.count, 25)
        if case .success(let recoveredB) = coord2.recoverDraftSync(sessionId: sidB) {
            XCTAssertEqual(recoveredB.trackPoints.count, 20)
        } else {
            XCTFail("解除 I/O 故障后草稿 B 应成功恢复")
        }
    }

    // MARK: - 20. Rev 2: discardDraft Failure Preserves Draft & Surfaces Error Until Resolved

    func testDiscardDraftRemoveFailurePreservesDraftAndSurfacesErrorUntilResolved() throws {
        let faultFS = FaultInjectingTripFileSystem()
        let lock = NSLock()
        var failRemove = false
        faultFS.removeItemHook = { url in
            let shouldFail = lock.withLock { failRemove }
            if shouldFail && url.path.contains("Drafts") {
                throw NSError(
                    domain: NSCocoaErrorDomain,
                    code: NSFileWriteNoPermissionError,
                    userInfo: [NSLocalizedDescriptionKey: "Cannot delete draft directory"]
                )
            }
        }

        let store = TripRecorderStore(storageDirectory: tempDir, fileSystem: faultFS)
        let hub1 = CustomRideSessionHub()
        let coord1 = TripDraftCoordinator(sessionHub: hub1, recorderStore: store)
        feedRideSamples(into: hub1, count: 20)
        let sid = try XCTUnwrap(hub1.currentSessionId)
        XCTAssertTrue(coord1.flushActiveDraftSync())

        let coord2 = TripDraftCoordinator(sessionHub: CustomRideSessionHub(), recorderStore: store)
        let report = coord2.performStartupRecoverySync()
        XCTAssertEqual(report.recoverableDrafts.count, 1)

        // Inject removal failure -> discardDraftSync must return .failure, keep draft in list & on disk, show error.
        lock.withLock { failRemove = true }
        let failedDiscard = coord2.discardDraftSync(sessionId: sid)
        if case .success = failedDiscard {
            XCTFail("删除草稿目录失败时绝不能静默返回成功")
        }
        XCTAssertEqual(coord2.currentState().recoverableDrafts.count, 1, "删除失败时 recoverableDrafts 必须保留该草稿")
        XCTAssertTrue(coord2.currentState().lastErrorMessage?.contains("放弃草稿失败") == true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: coord2.draftDirectoryURL(for: sid).path))

        // Resolve fault -> discardDraftSync returns .success and removes both disk dir and list item.
        lock.withLock { failRemove = false }
        let okDiscard = coord2.discardDraftSync(sessionId: sid)
        if case .failure(let err) = okDiscard {
            XCTFail("解除故障后放弃草稿应成功，实际失败：\(err)")
        }
        XCTAssertTrue(coord2.currentState().recoverableDrafts.isEmpty)
        XCTAssertNil(coord2.currentState().lastErrorMessage)
        XCTAssertFalse(FileManager.default.fileExists(atPath: coord2.draftDirectoryURL(for: sid).path))
    }

    // MARK: - 21. Rev 3 (P0-1 Scene A): Formal 50pt EIO on Startup + 40pt Draft -> Recover Keeps 50pt Formal Trip

    func testP0_1FormalTripEIOOnStartupThenRecoverDraftPreserves50PointFormalTrip() throws {
        let faultFS = FaultInjectingTripFileSystem()
        let lock = NSLock()
        var failFormalRead = false
        faultFS.readDataHook = { url in
            let shouldFail = lock.withLock { failFormalRead }
            if shouldFail && url.lastPathComponent.hasPrefix("trip_") {
                throw POSIXError(.EIO)
            }
        }

        let store = TripRecorderStore(storageDirectory: tempDir, fileSystem: faultFS)
        let hub = CustomRideSessionHub()
        let coord1 = TripDraftCoordinator(sessionHub: hub, recorderStore: store)

        // Flush 40 points into draft, then record 10 more and write 50pt formal trip directly while keeping 40pt draft.
        feedRideSamples(into: hub, count: 40, startUptime: 100.0, startWall: 1_760_000_000.0)
        let sid = try XCTUnwrap(hub.currentSessionId)
        XCTAssertTrue(coord1.flushActiveDraftSync())

        // Snapshot 40pt draft files before archiving so we can simulate residual 40pt draft after formal save.
        let draftDir = coord1.draftDirectoryURL(for: sid)
        let savedMeta = try Data(contentsOf: coord1.draftMetaURL(for: sid))
        let savedTrack = try Data(contentsOf: coord1.draftTrackURL(for: sid))

        feedRideSamples(into: hub, count: 10, startUptime: 140.0, startWall: 1_760_000_040.0, baseLat: 31.2344)
        let packet = try XCTUnwrap(hub.freezeAndDetachActiveSessionForArchive(at: 1_760_000_055.0, reason: "manual"))
        if case .failure(let err) = coord1.archiveFrozenPacketSync(packet) {
            XCTFail("Expected 50pt formal archive to succeed, got: \(err)")
        }

        // Restore residual 40pt draft on disk (simulating crash before draft cleanup).
        try FileManager.default.createDirectory(at: draftDir, withIntermediateDirectories: true)
        try savedMeta.write(to: coord1.draftMetaURL(for: sid))
        try savedTrack.write(to: coord1.draftTrackURL(for: sid))

        // Startup scan with formal file EIO.
        lock.withLock { failFormalRead = true }
        let coord2 = TripDraftCoordinator(sessionHub: CustomRideSessionHub(), recorderStore: store)
        let report = coord2.performStartupRecoverySync()
        XCTAssertTrue(report.quarantinedArtifacts.isEmpty, "EIO 不得隔离正式文件")
        XCTAssertNotNil(coord2.currentState().lastErrorMessage)

        // While formal file is still EIO, clicking recoverDraft MUST fail and MUST NOT overwrite formal trip.
        if case .success = coord2.recoverDraftSync(sessionId: sid) {
            XCTFail("正式文件仍处于 EIO 不确定状态时，禁止低优先级草稿写入覆盖")
        }

        // Restore permission -> click recoverDraft -> MUST preserve 50pt formal trip and clean residual 40pt draft.
        lock.withLock { failFormalRead = false }
        switch coord2.recoverDraftSync(sessionId: sid) {
        case .success(let recovered):
            XCTAssertEqual(recovered.id, sid)
            XCTAssertEqual(recovered.trackPoints.count, 50, "必须返回并保留 50 点正式行程，严禁被 40 点草稿覆盖")
        case .failure(let err):
            XCTFail("恢复权限后应返回已有 50 点正式行程，实际失败：\(err)")
        }

        let formalFiles = try FileManager.default.contentsOfDirectory(at: tempDir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension.lowercased() == "json" }
        XCTAssertEqual(formalFiles.count, 1)
        let diskTrip = try JSONDecoder().decode(RecordedTrip.self, from: try Data(contentsOf: formalFiles[0]))
        XCTAssertEqual(diskTrip.id, sid)
        XCTAssertEqual(diskTrip.trackPoints.count, 50, "磁盘正式文件必须保持完整 50 点")
        XCTAssertFalse(FileManager.default.fileExists(atPath: draftDir.path), "确认正式行程有效后应清理冗余 40 点草稿")
    }

    // MARK: - 22. Rev 3 (P0-1 Scene B): Full 50pt PendingRetry EIO on Startup + 40pt Draft -> Never Overwrite/Delete 50pt Copy

    func testP0_1FullPendingRetryEIOOnStartupThenRecoverNeverOverwritesWith40PointDraft() throws {
        let faultFS = FaultInjectingTripFileSystem()
        let lock = NSLock()
        var failPendingRead = false
        faultFS.readDataHook = { url in
            let shouldFail = lock.withLock { failPendingRead }
            if shouldFail && url.path.contains("PendingRetries") {
                throw POSIXError(.EIO)
            }
        }

        let store = TripRecorderStore(storageDirectory: tempDir, fileSystem: faultFS)
        let hub = CustomRideSessionHub()
        let coord1 = TripDraftCoordinator(sessionHub: hub, recorderStore: store)

        // Create 40pt draft on disk.
        feedRideSamples(into: hub, count: 40, startUptime: 100.0, startWall: 1_760_000_000.0)
        let sid = try XCTUnwrap(hub.currentSessionId)
        XCTAssertTrue(coord1.flushActiveDraftSync())

        // Also place a higher-priority 50pt full PendingRetry copy on disk.
        feedRideSamples(into: hub, count: 10, startUptime: 140.0, startWall: 1_760_000_040.0, baseLat: 31.2344)
        let packet = try XCTUnwrap(hub.freezeAndDetachActiveSessionForArchive(at: 1_760_000_055.0, reason: "manual"))
        let full50Points = coord1.parseTrackJSONL(at: coord1.draftTrackURL(for: sid)).points.map(\.point)
            + packet.tailTrackPoints.map(\.point)
        XCTAssertEqual(full50Points.count, 50)
        let fullRecord = PendingRetryTripRecord(
            trip: RecordedTrip(summary: packet.summary, trackPoints: full50Points),
            frozenPacket: nil,
            retryCount: 1,
            lastErrorMessage: "磁盘曾满"
        )
        try FileManager.default.createDirectory(at: coord1.pendingRetriesRootURL, withIntermediateDirectories: true)
        try JSONEncoder().encode(fullRecord).write(to: coord1.pendingRetryURL(for: sid))

        // Startup scan with PendingRetry EIO.
        lock.withLock { failPendingRead = true }
        let coord2 = TripDraftCoordinator(sessionHub: CustomRideSessionHub(), recorderStore: store)
        let report = coord2.performStartupRecoverySync()
        XCTAssertTrue(report.quarantinedArtifacts.isEmpty, "PendingRetry EIO 绝不得被隔离")
        XCTAssertTrue(FileManager.default.fileExists(atPath: coord2.pendingRetryURL(for: sid).path))

        // While PendingRetry is still EIO, clicking recoverDraft MUST fail & MUST preserve 50pt PendingRetry!
        if case .success = coord2.recoverDraftSync(sessionId: sid) {
            XCTFail("PendingRetry 处于 EIO 不确定状态时，绝不得用 40 点草稿覆盖")
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: coord2.pendingRetryURL(for: sid).path), "50 点待重试副本不得被删除")

        // Restore PendingRetry read permission -> recoverDraft MUST promote 50pt PendingRetry instead of 40pt draft.
        lock.withLock { failPendingRead = false }
        switch coord2.recoverDraftSync(sessionId: sid) {
        case .success(let recovered):
            XCTAssertEqual(recovered.id, sid)
            XCTAssertEqual(recovered.trackPoints.count, 50, "必须恢复 50 点 PendingRetry 而非 40 点草稿")
        case .failure(let err):
            XCTFail("恢复权限后应成功保存 50 点行程，实际失败：\(err)")
        }

        let formalFiles = try FileManager.default.contentsOfDirectory(at: tempDir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension.lowercased() == "json" }
        XCTAssertEqual(formalFiles.count, 1)
        let diskTrip = try JSONDecoder().decode(RecordedTrip.self, from: try Data(contentsOf: formalFiles[0]))
        XCTAssertEqual(diskTrip.trackPoints.count, 50, "磁盘正式文件必须包含完整 50 点")
        XCTAssertFalse(FileManager.default.fileExists(atPath: coord2.pendingRetryURL(for: sid).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: coord2.draftDirectoryURL(for: sid).path))
    }

    // MARK: - 23. Rev 3 (P0-1 Scene C): FrozenPacket PendingRetry EIO on Startup + 40pt Draft -> Merges Full 50 Points

    func testP0_1FrozenPacketPendingRetryEIOOnStartupThenRecoverMergesFull50Points() throws {
        let faultFS = FaultInjectingTripFileSystem()
        let lock = NSLock()
        var failPendingRead = false
        faultFS.readDataHook = { url in
            let shouldFail = lock.withLock { failPendingRead }
            if shouldFail && url.path.contains("PendingRetries") {
                throw POSIXError(.EIO)
            }
        }

        let store = TripRecorderStore(storageDirectory: tempDir, fileSystem: faultFS)
        let hub = CustomRideSessionHub()
        let coord1 = TripDraftCoordinator(sessionHub: hub, recorderStore: store)

        // Flush 40 points to draft, add 10 tail points, detach frozenPacket, and persist frozenPacket PendingRetry.
        feedRideSamples(into: hub, count: 40, startUptime: 100.0, startWall: 1_760_000_000.0)
        let sid = try XCTUnwrap(hub.currentSessionId)
        XCTAssertTrue(coord1.flushActiveDraftSync())
        feedRideSamples(into: hub, count: 10, startUptime: 140.0, startWall: 1_760_000_040.0, baseLat: 31.2344)
        let packet = try XCTUnwrap(hub.freezeAndDetachActiveSessionForArchive(at: 1_760_000_055.0, reason: "manual"))
        XCTAssertEqual(packet.lastFlushedSequence, 40)
        XCTAssertEqual(packet.tailTrackPoints.count, 10)

        let frozenRecord = PendingRetryTripRecord(
            trip: RecordedTrip(summary: packet.summary, trackPoints: []),
            frozenPacket: packet,
            retryCount: 1,
            lastErrorMessage: "先前读取草稿失败"
        )
        try FileManager.default.createDirectory(at: coord1.pendingRetriesRootURL, withIntermediateDirectories: true)
        try JSONEncoder().encode(frozenRecord).write(to: coord1.pendingRetryURL(for: sid))

        // Startup scan with PendingRetry EIO.
        lock.withLock { failPendingRead = true }
        let coord2 = TripDraftCoordinator(sessionHub: CustomRideSessionHub(), recorderStore: store)
        _ = coord2.performStartupRecoverySync()
        XCTAssertTrue(FileManager.default.fileExists(atPath: coord2.pendingRetryURL(for: sid).path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: coord2.draftTrackURL(for: sid).path))

        // While EIO persists, recoverDraft must fail and keep both PendingRetry and draft intact.
        if case .success = coord2.recoverDraftSync(sessionId: sid) {
            XCTFail("frozenPacket PendingRetry 不可读时，不得降级为 40 点草稿")
        }

        // Restore permission -> recoverDraft MUST merge 40pt draft + 10pt frozenPacket tail into full 50pt formal trip.
        lock.withLock { failPendingRead = false }
        switch coord2.recoverDraftSync(sessionId: sid) {
        case .success(let mergedTrip):
            XCTAssertEqual(mergedTrip.id, sid)
            XCTAssertEqual(mergedTrip.trackPoints.count, 50, "frozenPacket 待重试必须合并出完整 50 点")
        case .failure(let err):
            XCTFail("恢复权限后 frozenPacket 待重试应合并成功，实际失败：\(err)")
        }

        let formalFiles = try FileManager.default.contentsOfDirectory(at: tempDir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension.lowercased() == "json" }
        XCTAssertEqual(formalFiles.count, 1)
        let diskTrip = try JSONDecoder().decode(RecordedTrip.self, from: try Data(contentsOf: formalFiles[0]))
        XCTAssertEqual(diskTrip.trackPoints.count, 50)
        XCTAssertFalse(FileManager.default.fileExists(atPath: coord2.pendingRetryURL(for: sid).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: coord2.draftDirectoryURL(for: sid).path))
    }

    // MARK: - 24. Rev 3 (P0-2 Variant 1): Complete 41st JSON Object Written Without Trailing '\n' Then ENOSPC -> Full 50 Points

    func testP0_2PartialWriteMissingNewlineAfter41stObjectThenENOSPCToFull50Points() throws {
        let faultFS = FaultInjectingTripFileSystem()
        let lock = NSLock()
        var injectMissingNewlineENOSPC = false
        faultFS.appendAndSyncHook = { url, data in
            let shouldInject = lock.withLock { injectMissingNewlineENOSPC }
            guard shouldInject && url.lastPathComponent == "track.jsonl" else { return }
            // Find the first '\n' in the batch (end of 41st complete JSON object) and write ONLY the JSON object WITHOUT '\n'.
            if let nlIdx = data.firstIndex(of: 0x0A) {
                let firstObjectWithoutNewline = data[data.startIndex..<nlIdx]
                let handle = try FileHandle(forWritingTo: url)
                try handle.seekToEnd()
                try handle.write(contentsOf: firstObjectWithoutNewline)
                try handle.synchronize()
                try handle.close()
            }
            throw NSError(
                domain: NSCocoaErrorDomain,
                code: NSFileWriteOutOfSpaceError,
                userInfo: [NSLocalizedDescriptionKey: "No space left after writing 41st JSON without newline"]
            )
        }

        let store = TripRecorderStore(storageDirectory: tempDir, fileSystem: faultFS)
        let hub = CustomRideSessionHub()
        let coord = TripDraftCoordinator(
            sessionHub: hub,
            recorderStore: store,
            config: TripDraftCoordinatorConfig(flushIntervalSec: 15.0, flushPointThreshold: 1000, draftFlushFailureBackoffSec: [0.0])
        )

        // Flush first 40 points cleanly.
        feedRideSamples(into: hub, count: 40, startUptime: 100.0, startWall: 1_760_000_000.0)
        let sid = try XCTUnwrap(hub.currentSessionId)
        XCTAssertTrue(coord.flushActiveDraftSync(now: 1_760_000_040.0))

        // Add 10 more points (41..50); inject partial write of complete 41st JSON without '\n' + ENOSPC.
        feedRideSamples(into: hub, count: 10, startUptime: 140.0, startWall: 1_760_000_040.0, baseLat: 31.2344)
        lock.withLock { injectMissingNewlineENOSPC = true }
        XCTAssertFalse(coord.flushActiveDraftSync(now: 1_760_000_050.0, bypassBackoff: true))

        // Verify checkpointSequence did NOT advance past 40 and memory points 41..50 were NOT evicted.
        let metaAfterFail = try JSONDecoder().decode(TripDraftMeta.self, from: try Data(contentsOf: coord.draftMetaURL(for: sid)))
        XCTAssertEqual(metaAfterFail.checkpointSequence, 40, "缺失换行符的部分写入失败绝不得推进 checkpoint")
        let snapAfterFail = try XCTUnwrap(hub.captureActiveDraftSnapshot())
        XCTAssertEqual(snapAfterFail.unflushedTrackPoints.map(\.seq), Array(41...50), "内存 41..50 点绝不得提前释放")

        // Verify parser treats unterminated 41st JSON object as incomplete tail (maxValidSequence == 40).
        if case .valid(let parsedFail) = coord.readTrackJSONL(at: coord.draftTrackURL(for: sid), truncateCorruptedTail: false) {
            XCTAssertEqual(parsedFail.maxValidSequence, 40)
            XCTAssertTrue(parsedFail.hadCorruptedTail)
        } else {
            XCTFail("Expected valid parse with unterminated tail flag")
        }

        // Clear ENOSPC -> flush again -> must truncate unterminated 41st object, append 41..50 with '\n', and archive full 50 points.
        lock.withLock { injectMissingNewlineENOSPC = false }
        XCTAssertTrue(coord.flushActiveDraftSync(now: 1_760_000_055.0, bypassBackoff: true))

        let metaAfterFix = try JSONDecoder().decode(TripDraftMeta.self, from: try Data(contentsOf: coord.draftMetaURL(for: sid)))
        XCTAssertEqual(metaAfterFix.checkpointSequence, 50)

        let packet = try XCTUnwrap(hub.freezeAndDetachActiveSessionForArchive(at: 1_760_000_060.0, reason: "manual"))
        switch coord.archiveFrozenPacketSync(packet) {
        case .success(let trip):
            XCTAssertEqual(trip.trackPoints.count, 50)
        case .failure(let err):
            XCTFail("Expected 50pt archive to succeed, got: \(err)")
        }

        let formalFiles = try FileManager.default.contentsOfDirectory(at: tempDir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension.lowercased() == "json" }
        XCTAssertEqual(formalFiles.count, 1)
        let diskTrip = try JSONDecoder().decode(RecordedTrip.self, from: try Data(contentsOf: formalFiles[0]))
        XCTAssertEqual(diskTrip.trackPoints.count, 50)
        for i in 0..<50 {
            XCTAssertEqual(diskTrip.trackPoints[i].timestamp, 1_760_000_000.0 + Double(i), accuracy: 0.001)
        }
    }

    // MARK: - 25. Rev 3 (P0-2 Variants 2 & 3): Complete Line + Multi-Line With Corrupt Tail Then ENOSPC -> Full 50 Points

    func testP0_2PartialWriteCompleteLineAndMultiLinePlusCorruptTailThenENOSPCToFull50Points() throws {
        // Sub-case A: Write 1 complete line (including '\n') then throw ENOSPC.
        // Sub-case B: Write 3 complete lines (including '\n') + 19-byte corrupt tail then throw ENOSPC.
        for mode in ["complete_one_line", "multi_line_plus_corrupt_tail"] {
            let subDir = tempDir.appendingPathComponent(mode, isDirectory: true)
            try FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)

            let faultFS = FaultInjectingTripFileSystem()
            let lock = NSLock()
            var injectFault = false
            faultFS.appendAndSyncHook = { url, data in
                let shouldInject = lock.withLock { injectFault }
                guard shouldInject && url.lastPathComponent == "track.jsonl" else { return }
                var newlineIndices: [Data.Index] = []
                var idx = data.startIndex
                while idx < data.endIndex {
                    if data[idx] == 0x0A { newlineIndices.append(idx) }
                    idx = data.index(after: idx)
                }
                let handle = try FileHandle(forWritingTo: url)
                try handle.seekToEnd()
                if mode == "complete_one_line", let firstNL = newlineIndices.first {
                    let endSlice = data.index(after: firstNL)
                    try handle.write(contentsOf: data[data.startIndex..<endSlice])
                } else if mode == "multi_line_plus_corrupt_tail", newlineIndices.count >= 3 {
                    let afterThirdNL = data.index(after: newlineIndices[2])
                    let corruptEnd = data.index(afterThirdNL, offsetBy: min(19, data.distance(from: afterThirdNL, to: data.endIndex)))
                    try handle.write(contentsOf: data[data.startIndex..<corruptEnd])
                }
                try handle.synchronize()
                try handle.close()
                throw NSError(domain: NSCocoaErrorDomain, code: NSFileWriteOutOfSpaceError, userInfo: nil)
            }

            let store = TripRecorderStore(storageDirectory: subDir, fileSystem: faultFS)
            let hub = CustomRideSessionHub()
            let coord = TripDraftCoordinator(
                sessionHub: hub,
                recorderStore: store,
                config: TripDraftCoordinatorConfig(flushIntervalSec: 15.0, flushPointThreshold: 1000, draftFlushFailureBackoffSec: [0.0])
            )

            feedRideSamples(into: hub, count: 40, startUptime: 100.0, startWall: 1_760_000_000.0)
            let sid = try XCTUnwrap(hub.currentSessionId)
            XCTAssertTrue(coord.flushActiveDraftSync(now: 1_760_000_040.0))

            feedRideSamples(into: hub, count: 10, startUptime: 140.0, startWall: 1_760_000_040.0, baseLat: 31.2344)
            lock.withLock { injectFault = true }
            XCTAssertFalse(coord.flushActiveDraftSync(now: 1_760_000_050.0, bypassBackoff: true))

            // Checkpoint must remain 40 and memory points must not be evicted on error.
            let metaFail = try JSONDecoder().decode(TripDraftMeta.self, from: try Data(contentsOf: coord.draftMetaURL(for: sid)))
            XCTAssertEqual(metaFail.checkpointSequence, 40, "mode=\(mode) 失败时不得推进 checkpoint")
            XCTAssertEqual(hub.captureActiveDraftSnapshot()?.unflushedTrackPoints.count, 10)

            // Resolve ENOSPC -> retry flush & archive -> verify exact 50 consecutive points on disk.
            lock.withLock { injectFault = false }
            XCTAssertTrue(coord.flushActiveDraftSync(now: 1_760_000_055.0, bypassBackoff: true))

            let packet = try XCTUnwrap(hub.freezeAndDetachActiveSessionForArchive(at: 1_760_000_060.0, reason: "manual"))
            if case .failure(let err) = coord.archiveFrozenPacketSync(packet) {
                XCTFail("mode=\(mode) 解除 ENOSPC 后应归档成功，实际失败：\(err)")
            }

            let formalFiles = try FileManager.default.contentsOfDirectory(at: subDir, includingPropertiesForKeys: nil)
                .filter { $0.pathExtension.lowercased() == "json" }
            XCTAssertEqual(formalFiles.count, 1)
            let diskTrip = try JSONDecoder().decode(RecordedTrip.self, from: try Data(contentsOf: formalFiles[0]))
            XCTAssertEqual(diskTrip.trackPoints.count, 50, "mode=\(mode) 磁盘正式文件必须包含完整 50 点")
            for i in 0..<50 {
                XCTAssertEqual(diskTrip.trackPoints[i].timestamp, 1_760_000_000.0 + Double(i), accuracy: 0.001)
            }
        }
    }

    // MARK: - 26. Rev 3 (P1-1): Mid-File Corruption at Line 10 MUST NOT Truncate Lines 11..40

    func testP1_1MidFileCorruptionAtLine10NeverTruncatesLines11To40AndReportsError() throws {
        let store = TripRecorderStore(storageDirectory: tempDir)
        let hub = CustomRideSessionHub()
        let coord1 = TripDraftCoordinator(sessionHub: hub, recorderStore: store)

        feedRideSamples(into: hub, count: 40, startUptime: 100.0, startWall: 1_760_000_000.0)
        let sid = try XCTUnwrap(hub.currentSessionId)
        XCTAssertTrue(coord1.flushActiveDraftSync())

        let trackURL = coord1.draftTrackURL(for: sid)
        let originalString = try String(contentsOf: trackURL, encoding: .utf8)
        var lines = originalString.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        XCTAssertGreaterThanOrEqual(lines.count, 40)

        // Corrupt ONLY line #10 (index 9), keeping lines 11..40 completely intact.
        lines[9] = "{\"seq\":10,\"point\":{\"BROKEN_MID_FILE"
        let corruptedContent = lines.joined(separator: "\n")
        let corruptedData = Data(corruptedContent.utf8)
        try corruptedData.write(to: trackURL)

        // Run cold-start scan (which calls parseTrackJSONLOnIOQueue with truncateCorruptedTail: true).
        let coord2 = TripDraftCoordinator(sessionHub: CustomRideSessionHub(), recorderStore: store)
        _ = coord2.performStartupRecoverySync()

        // Verify disk file bytes are 100% preserved (lines 11..40 NOT destroyed/truncated!) and error is surfaced.
        let diskDataAfterScan = try Data(contentsOf: trackURL)
        XCTAssertEqual(diskDataAfterScan, corruptedData, "中间行损坏绝不得物理截断删除第 11～40 行")
        XCTAssertNotNil(coord2.currentState().lastErrorMessage, "中间行损坏必须显式报错")

        // Direct read with truncateCorruptedTail: true must also return .corrupted without mutating the file.
        switch coord2.readTrackJSONL(at: trackURL, truncateCorruptedTail: true) {
        case .corrupted(let reason):
            XCTAssertTrue(reason.contains("10"), "错误信息应包含损坏行号")
        default:
            XCTFail("中间行损坏必须返回 .corrupted")
        }
        XCTAssertEqual(try Data(contentsOf: trackURL), corruptedData)
    }

    // MARK: - 27. Rev 3 (P1-2): Idempotent Lookup Skips Unrelated History, Isolates Unrelated EIO, Supports Legacy

    func testP1_2IdempotentLookupSkipsUnrelatedHistoryAndIsolatesUnrelatedEIOAndSupportsLegacy() throws {
        let faultFS = FaultInjectingTripFileSystem()
        let lock = NSLock()
        var readFileNames: [String] = []
        var eioTargetFileName: String? = nil

        faultFS.readDataHook = { url in
            let name = url.lastPathComponent
            let failTarget = lock.withLock { () -> String? in
                readFileNames.append(name)
                return eioTargetFileName
            }
            if let failTarget, name == failTarget {
                throw POSIXError(.EIO)
            }
        }

        let store = TripRecorderStore(storageDirectory: tempDir, fileSystem: faultFS)

        // Seed 5 unrelated historical formal trips + 1 legacy non-standard named JSON file.
        var unrelatedURLs: [URL] = []
        for i in 0..<5 {
            let oldSummary = CustomTripArchiveSummary(
                id: "OLDHIST\(i)-1111-2222-3333-44444444444\(i)",
                startedAt: 1_750_000_000.0 + Double(i * 1000),
                endedAt: 1_750_000_500.0 + Double(i * 1000),
                distanceKm: 5.0,
                durationSec: 500,
                maxSpeedKmh: 40,
                avgSpeedKmh: 36,
                peakPowerWatts: 1000,
                peakRegenWatts: 100,
                consumedWh: 150,
                regenWh: 10,
                avgWhPerKm: 28,
                maxCellDeltaMv: nil,
                maxCellTempC: nil,
                maxMosTempC: nil,
                archiveReason: "manual"
            )
            let url = try XCTUnwrap(try store.save(RecordedTrip(summary: oldSummary, trackPoints: [])))
            unrelatedURLs.append(url)
        }

        let legacyId = "LEGACY-CUSTOM-NAME-SESSION-001"
        let legacySummary = CustomTripArchiveSummary(
            id: legacyId,
            startedAt: 1_740_000_000.0,
            endedAt: 1_740_000_300.0,
            distanceKm: 3.0,
            durationSec: 300,
            maxSpeedKmh: 38,
            avgSpeedKmh: 36,
            peakPowerWatts: 900,
            peakRegenWatts: 80,
            consumedWh: 90,
            regenWh: 8,
            avgWhPerKm: 27,
            maxCellDeltaMv: nil,
            maxCellTempC: nil,
            maxMosTempC: nil,
            archiveReason: "manual"
        )
        let legacyURL = tempDir.appendingPathComponent("legacy_export_custom.json")
        try JSONEncoder().encode(legacySummary).write(to: legacyURL)

        // Inject EIO on one unrelated standard historical trip file.
        let brokenUnrelatedName = unrelatedURLs[0].lastPathComponent
        lock.withLock {
            readFileNames.removeAll()
            eioTargetFileName = brokenUnrelatedName
        }

        // Archive a brand-new trip: MUST NOT read any unrelated standard historical files and MUST NOT be blocked by unrelated EIO!
        let hub = CustomRideSessionHub()
        let coord = TripDraftCoordinator(sessionHub: hub, recorderStore: store)
        feedRideSamples(into: hub, count: 20, startUptime: 100.0, startWall: 1_760_000_000.0)
        let newSid = try XCTUnwrap(hub.currentSessionId)
        let newPacket = try XCTUnwrap(hub.freezeAndDetachActiveSessionForArchive(at: 1_760_000_025.0, reason: "manual"))

        switch coord.archiveFrozenPacketSync(newPacket) {
        case .success(let savedNew):
            XCTAssertEqual(savedNew.id, newSid)
            XCTAssertEqual(savedNew.trackPoints.count, 20)
        case .failure(let err):
            XCTFail("无关历史文件 EIO 绝不得阻塞新行程归档，实际失败：\(err)")
        }

        let readsDuringNewArchive = lock.withLock { readFileNames }
        for url in unrelatedURLs {
            XCTAssertFalse(
                readsDuringNewArchive.contains(url.lastPathComponent),
                "幂等查询不应打开或解码无关标准命名历史文件：\(url.lastPathComponent)"
            )
        }

        // Verify legacy non-standard filename is still discoverable via findValidFormalTrip!
        switch store.findValidFormalTrip(sessionId: legacyId) {
        case .valid(let foundLegacy):
            XCTAssertEqual(foundLegacy.id, legacyId)
        default:
            XCTFail("旧版异名历史文件必须保持幂等查询兼容")
        }
    }

    // MARK: - 28. Rev 4 (P0): Discard Draft MUST Protect FrozenPacket-Dependent Track Across PendingRetry EIO & Recovery

    func testRev4_P0DiscardDraftProtectsFrozenPacketDependencyAcrossPendingRetryEIOAndRecovery() throws {
        enum Scenario: String, CaseIterable {
            case pendingStillEIOOnDiscard
            case pendingRestoredOnDiscard
            case explicitWholeTripDiscard
        }

        for scenario in Scenario.allCases {
            let subDir = tempDir.appendingPathComponent("rev4-p0-\(scenario.rawValue)", isDirectory: true)
            try FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)

            let faultFS = FaultInjectingTripFileSystem()
            let lock = NSLock()
            var failPendingRead = false

            faultFS.readDataHook = { url in
                if lock.withLock({ failPendingRead }) && url.path.contains("/PendingRetries/") {
                    throw POSIXError(.EIO)
                }
            }

            let store = TripRecorderStore(storageDirectory: subDir, fileSystem: faultFS)
            let hub = CustomRideSessionHub()
            let config = TripDraftCoordinatorConfig(maxAutoRetries: 0)
            let coord1 = TripDraftCoordinator(sessionHub: hub, recorderStore: store, config: config)

            // 1. Flush 40 points to draft, then add 10 more points in memory and freeze as frozenPacket.
            feedRideSamples(into: hub, count: 40, startUptime: 100.0, startWall: 1_760_000_000.0)
            let sid = try XCTUnwrap(hub.currentSessionId)
            XCTAssertTrue(coord1.flushActiveDraftSync())

            feedRideSamples(into: hub, count: 10, startUptime: 140.0, startWall: 1_760_000_040.0)
            let packet = try XCTUnwrap(hub.freezeAndDetachActiveSessionForArchive(at: 1_760_000_055.0, reason: "manual"))
            XCTAssertEqual(packet.lastFlushedSequence, 40)
            XCTAssertEqual(packet.tailTrackPoints.count, 10)
            XCTAssertEqual(packet.totalTrackPointCount, 50)

            // 2. Persist PendingRetry carrying frozenPacket (depends on 40-point draft track).
            let pendingRecord = PendingRetryTripRecord(
                trip: RecordedTrip(summary: packet.summary, trackPoints: []),
                frozenPacket: packet,
                retryCount: 1,
                lastErrorMessage: "磁盘空间不足"
            )
            let pendingDir = coord1.pendingRetriesRootURL
            try FileManager.default.createDirectory(at: pendingDir, withIntermediateDirectories: true)
            let pendingURL = coord1.pendingRetryURL(for: sid)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(pendingRecord).write(to: pendingURL)

            // 3. Cold-start scan while PendingRetry read throws EIO.
            lock.withLock { failPendingRead = true }
            let coord2 = TripDraftCoordinator(sessionHub: CustomRideSessionHub(), recorderStore: store, config: config)
            let report = coord2.performStartupRecoverySync()
            XCTAssertEqual(report.recoverableDrafts.count, 1, "[\(scenario)] PendingRetry EIO 时草稿可被发现但不得覆盖")
            XCTAssertTrue(FileManager.default.fileExists(atPath: coord2.draftTrackURL(for: sid).path))
            XCTAssertTrue(FileManager.default.fileExists(atPath: pendingURL.path))

            switch scenario {
            case .pendingStillEIOOnDiscard:
                // Click discard while PendingRetry is STILL EIO -> MUST fail and preserve both draft & PendingRetry!
                switch coord2.discardDraftSync(sessionId: sid) {
                case .success:
                    XCTFail("PendingRetry 仍 EIO 时绝不得允许删除草稿")
                case .failure:
                    break
                }
                XCTAssertTrue(FileManager.default.fileExists(atPath: coord2.draftTrackURL(for: sid).path), "草稿轨迹必须保留")
                XCTAssertTrue(FileManager.default.fileExists(atPath: pendingURL.path), "PendingRetry 必须保留")

                // Restore permission -> full 50-point recovery must succeed!
                lock.withLock { failPendingRead = false }
                switch coord2.recoverDraftSync(sessionId: sid) {
                case .success(let recovered):
                    XCTAssertEqual(recovered.trackPoints.count, 50)
                case .failure(let err):
                    XCTFail("权限恢复后应可完整恢复 50 点，实际失败：\(err)")
                }
                let loaded = store.loadAll()
                XCTAssertEqual(loaded.count, 1)
                XCTAssertEqual(loaded[0].trackPoints.count, 50)
                for i in 0..<50 {
                    XCTAssertEqual(loaded[0].trackPoints[i].timestamp, 1_760_000_000.0 + Double(i), accuracy: 0.001)
                }

            case .pendingRestoredOnDiscard:
                // Restore permission BEFORE clicking discard -> PendingRetry holds frozenPacket depending on draft -> MUST refuse!
                lock.withLock { failPendingRead = false }
                switch coord2.discardDraftSync(sessionId: sid) {
                case .success:
                    XCTFail("PendingRetry 持有依赖草稿的 frozenPacket 时，单独放弃草稿必须被拒绝")
                case .failure(let err):
                    XCTAssertTrue(err.userFacingMessage.contains("依赖") || err.userFacingMessage.contains("放弃"))
                }
                XCTAssertTrue(FileManager.default.fileExists(atPath: coord2.draftTrackURL(for: sid).path), "草稿轨迹必须完整保留")
                XCTAssertTrue(FileManager.default.fileExists(atPath: pendingURL.path), "PendingRetry 必须完整保留")

                // Retrying the pending trip must still merge and produce all 50 consecutive points!
                switch coord2.retryFailedTripSync(sessionId: sid) {
                case .success(let recovered):
                    XCTAssertEqual(recovered.trackPoints.count, 50)
                case .failure(let err):
                    XCTFail("拒绝单独放弃草稿后，重试必须完整恢复 50 点，实际失败：\(err)")
                }
                let loaded = store.loadAll()
                XCTAssertEqual(loaded.count, 1)
                XCTAssertEqual(loaded[0].trackPoints.count, 50)
                for i in 0..<50 {
                    XCTAssertEqual(loaded[0].trackPoints[i].timestamp, 1_760_000_000.0 + Double(i), accuracy: 0.001)
                }

            case .explicitWholeTripDiscard:
                // Restore permission and explicitly confirm discarding the ENTIRE trip -> both cleaned!
                lock.withLock { failPendingRead = false }
                switch coord2.discardDraftSync(sessionId: sid, forceDiscardWholeTrip: true) {
                case .success:
                    break
                case .failure(let err):
                    XCTFail("用户明确确认放弃整趟行程时应清理成功，实际失败：\(err)")
                }
                XCTAssertFalse(FileManager.default.fileExists(atPath: coord2.draftDirectoryURL(for: sid).path))
                XCTAssertFalse(FileManager.default.fileExists(atPath: pendingURL.path))

                let coord3 = TripDraftCoordinator(sessionHub: CustomRideSessionHub(), recorderStore: store, config: config)
                let postReport = coord3.performStartupRecoverySync()
                XCTAssertEqual(store.loadAll().count, 0)
                XCTAssertTrue(postReport.recoverableDrafts.isEmpty)
                XCTAssertTrue(postReport.pendingFailedTrips.isEmpty)
            }
        }
    }

    // MARK: - 29. Rev 4 (P1): User-Deleted Trip MUST NOT Resurrect When Auxiliary Cleanup Fails

    func testRev4_P1DeletedTripNeverResurrectsWhenAuxiliaryCleanupFailsOnArchiveAndDelete() throws {
        let faultFS = FaultInjectingTripFileSystem()
        let lock = NSLock()
        var failFormalWrite = true
        var failAuxRemove = false

        faultFS.writeAtomicHook = { url, _ in
            if lock.withLock({ failFormalWrite }) && url.lastPathComponent.hasPrefix("trip_") {
                throw POSIXError(.ENOSPC)
            }
        }
        faultFS.removeItemHook = { url in
            if lock.withLock({ failAuxRemove })
                && (url.path.contains("/PendingRetries/") || url.path.contains("/Drafts/")) {
                throw POSIXError(.EACCES)
            }
        }

        let store = TripRecorderStore(storageDirectory: tempDir, fileSystem: faultFS)
        let hub = CustomRideSessionHub()
        let config = TripDraftCoordinatorConfig(maxAutoRetries: 0)
        let coord1 = TripDraftCoordinator(sessionHub: hub, recorderStore: store, config: config)

        // 1. Flush draft + first archive fails -> creates PendingRetry on disk.
        feedRideSamples(into: hub, count: 35, startUptime: 100.0, startWall: 1_760_000_000.0)
        let sid = try XCTUnwrap(hub.currentSessionId)
        XCTAssertTrue(coord1.flushActiveDraftSync())
        let packet = try XCTUnwrap(hub.freezeAndDetachActiveSessionForArchive(at: 1_760_000_040.0, reason: "manual"))

        switch coord1.archiveFrozenPacketSync(packet) {
        case .success:
            XCTFail("首次归档应因 ENOSPC 失败")
        case .failure:
            break
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: coord1.pendingRetryURL(for: sid).path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: coord1.draftDirectoryURL(for: sid).path))

        // 2. Retry succeeds writing formal file, BUT auxiliary cleanup (PendingRetries & Drafts) fails with EACCES!
        lock.withLock {
            failFormalWrite = false
            failAuxRemove = true
        }
        switch coord1.retryFailedTripSync(sessionId: sid) {
        case .success(let saved):
            XCTAssertEqual(saved.trackPoints.count, 35)
        case .failure(let err):
            XCTFail("重试保存正式行程应成功，实际失败：\(err)")
        }
        XCTAssertEqual(store.loadAll().count, 1)
        // Residual auxiliary files remain on disk due to EACCES.
        XCTAssertTrue(FileManager.default.fileExists(atPath: coord1.pendingRetryURL(for: sid).path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: coord1.draftDirectoryURL(for: sid).path))

        // 3. User deletes the formal trip through coordinator while auxiliary cleanup STILL fails with EACCES.
        switch coord1.deleteFormalTripSync(sessionId: sid) {
        case .success(let outcome):
            XCTAssertEqual(outcome.sessionId, sid)
            XCTAssertNotNil(outcome.auxiliaryCleanupError, "辅助文件清理失败必须暴露明确状态")
            XCTAssertTrue(outcome.tombstonePersisted, "辅助文件清理失败时必须持久化删除标记防复活")
        case .failure(let err):
            XCTFail("正式文件可删除时删除入口应完成正式删除并暴露辅助清理状态，实际失败：\(err)")
        }
        XCTAssertEqual(store.loadAll().count, 0)
        XCTAssertNotNil(coord1.currentState().lastErrorMessage, "辅助文件清理失败必须对 UI 可见")

        // 4. Cold-start recovery while EACCES still blocks auxiliary deletion -> MUST stay 0 formal trips!
        let coord2 = TripDraftCoordinator(sessionHub: CustomRideSessionHub(), recorderStore: store, config: config)
        let reportWhileBlocked = coord2.performStartupRecoverySync()
        XCTAssertEqual(store.loadAll().count, 0, "已删除行程绝不得在重启恢复时复活（EACCES 持续）")
        XCTAssertTrue(reportWhileBlocked.autoRecoveredTripIds.isEmpty)
        XCTAssertTrue(reportWhileBlocked.recoverableDrafts.isEmpty)
        XCTAssertTrue(reportWhileBlocked.pendingFailedTrips.isEmpty)

        // 5. Cold-start recovery after EACCES clears -> MUST stay 0 formal trips and clean up residuals & tombstone!
        lock.withLock { failAuxRemove = false }
        let coord3 = TripDraftCoordinator(sessionHub: CustomRideSessionHub(), recorderStore: store, config: config)
        let reportAfterCleared = coord3.performStartupRecoverySync()
        XCTAssertEqual(store.loadAll().count, 0, "已删除行程绝不得在权限恢复重启后复活")
        XCTAssertTrue(reportAfterCleared.autoRecoveredTripIds.isEmpty)
        XCTAssertTrue(reportAfterCleared.recoverableDrafts.isEmpty)
        XCTAssertTrue(reportAfterCleared.pendingFailedTrips.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: coord3.pendingRetryURL(for: sid).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: coord3.draftDirectoryURL(for: sid).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: coord3.deletedMarkerURL(for: sid).path))
    }

    // MARK: - 30. Rev 4 (P1): Formal Trip Delete MUST Fail on EIO & Preserve Original File Until Restored

    func testRev4_P1FormalTripDeleteFailsOnEIOAndPreservesFileUntilPermissionRestored() throws {
        let faultFS = FaultInjectingTripFileSystem()
        let lock = NSLock()
        var failFormalRead = false
        var failFormalRemove = false

        faultFS.readDataHook = { url in
            if lock.withLock({ failFormalRead }) && url.lastPathComponent.hasPrefix("trip_") {
                throw POSIXError(.EIO)
            }
        }
        faultFS.removeItemHook = { url in
            if lock.withLock({ failFormalRemove }) && url.lastPathComponent.hasPrefix("trip_") {
                throw POSIXError(.EIO)
            }
        }

        let store = TripRecorderStore(storageDirectory: tempDir, fileSystem: faultFS)
        let hub = CustomRideSessionHub()
        let coord = TripDraftCoordinator(sessionHub: hub, recorderStore: store)

        // Create a 50-point formal trip.
        feedRideSamples(into: hub, count: 50, startUptime: 100.0, startWall: 1_760_000_000.0)
        let sid = try XCTUnwrap(hub.currentSessionId)
        let packet = try XCTUnwrap(hub.freezeAndDetachActiveSessionForArchive(at: 1_760_000_055.0, reason: "manual"))
        switch coord.archiveFrozenPacketSync(packet) {
        case .success(let saved):
            XCTAssertEqual(saved.trackPoints.count, 50)
        case .failure(let err):
            XCTFail("初始 50 点正式行程保存失败：\(err)")
        }

        let formalFilesBefore = try FileManager.default.contentsOfDirectory(at: tempDir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension.lowercased() == "json" }
        XCTAssertEqual(formalFilesBefore.count, 1)
        let formalURL = formalFilesBefore[0]

        // Case A: EIO during readData inside delete(tripId:) -> MUST throw & preserve file!
        lock.withLock { failFormalRead = true }
        XCTAssertThrowsError(try store.delete(tripId: sid), "目标正式文件读取 EIO 时 delete(tripId:) 必须抛出错误，禁止误报成功") { error in
            XCTAssertTrue(error is TripPersistenceError)
        }
        switch coord.deleteFormalTripSync(sessionId: sid) {
        case .success:
            XCTFail("目标正式文件读取 EIO 时 deleteFormalTripSync 必须失败")
        case .failure(let err):
            XCTAssertFalse(err.userFacingMessage.isEmpty)
        }
        XCTAssertNotNil(coord.currentState().lastErrorMessage)
        XCTAssertTrue(FileManager.default.fileExists(atPath: formalURL.path), "删除失败时必须保留原 50 点正式文件")

        // Case B: EIO during removeItem inside delete(tripId:) -> MUST throw & preserve file!
        lock.withLock {
            failFormalRead = false
            failFormalRemove = true
        }
        XCTAssertThrowsError(try store.delete(tripId: sid), "目标正式文件移除 EIO 时 delete(tripId:) 必须抛出错误")
        switch coord.deleteFormalTripSync(sessionId: sid) {
        case .success:
            XCTFail("目标正式文件移除 EIO 时 deleteFormalTripSync 必须失败")
        case .failure:
            break
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: formalURL.path), "移除失败时必须保留原 50 点正式文件")
        let stillIntact = try JSONDecoder().decode(RecordedTrip.self, from: try Data(contentsOf: formalURL))
        XCTAssertEqual(stillIntact.trackPoints.count, 50)

        // Case C: Restore permission -> delete succeeds and removes formal file completely!
        lock.withLock {
            failFormalRead = false
            failFormalRemove = false
        }
        switch coord.deleteFormalTripSync(sessionId: sid) {
        case .success(let outcome):
            XCTAssertNil(outcome.auxiliaryCleanupError)
            XCTAssertFalse(outcome.tombstonePersisted)
        case .failure(let err):
            XCTFail("权限恢复后重新删除应成功，实际失败：\(err)")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: formalURL.path))
        XCTAssertEqual(store.loadAll().count, 0)
    }

    // MARK: - 31. Rev 5 (Group A): Deletion Transaction Crash-Consistency Snapshots Across Every Disk Boundary

    func testRev5_P1DeletionTransactionCrashSnapshotsAcrossEveryDiskBoundary() throws {
        let fm = FileManager.default

        func cloneDirectory(from src: URL, named label: String) -> URL {
            let dst = tempDir.appendingPathComponent("snap-\(label)-\(UUID().uuidString)", isDirectory: true)
            try? fm.copyItem(at: src, to: dst)
            return dst
        }

        // Helper to seed a storage directory containing Formal Trip (35 pts) + PendingRetry + Draft for one session.
        func seedFullSessionArtifacts(in dir: URL) throws -> String {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let faultFS = FaultInjectingTripFileSystem()
            let lock = NSLock()
            var failFormalWrite = true
            var failAuxRemove = false
            faultFS.writeAtomicHook = { url, _ in
                if lock.withLock({ failFormalWrite }) && url.lastPathComponent.hasPrefix("trip_") {
                    throw POSIXError(.ENOSPC)
                }
            }
            faultFS.removeItemHook = { url in
                if lock.withLock({ failAuxRemove })
                    && (url.path.contains("/PendingRetries/") || url.path.contains("/Drafts/")) {
                    throw POSIXError(.EACCES)
                }
            }

            let store = TripRecorderStore(storageDirectory: dir, fileSystem: faultFS)
            let hub = CustomRideSessionHub()
            let coord = TripDraftCoordinator(sessionHub: hub, recorderStore: store, config: TripDraftCoordinatorConfig(maxAutoRetries: 0))

            feedRideSamples(into: hub, count: 35, startUptime: 100.0, startWall: 1_760_000_000.0)
            let sid = try XCTUnwrap(hub.currentSessionId)
            XCTAssertTrue(coord.flushActiveDraftSync())
            let packet = try XCTUnwrap(hub.freezeAndDetachActiveSessionForArchive(at: 1_760_000_040.0, reason: "manual"))
            _ = coord.archiveFrozenPacketSync(packet)

            lock.withLock {
                failFormalWrite = false
                failAuxRemove = true
            }
            if case .failure(let err) = coord.retryFailedTripSync(sessionId: sid) {
                XCTFail("Seeding formal trip failed: \(err)")
            }
            XCTAssertEqual(store.loadAll().count, 1)
            XCTAssertTrue(fm.fileExists(atPath: coord.pendingRetryURL(for: sid).path))
            XCTAssertTrue(fm.fileExists(atPath: coord.draftDirectoryURL(for: sid).path))
            return sid
        }

        // Part 1: Capture snapshots at every critical disk boundary during deleteFormalTripSync.
        let liveDir = tempDir.appendingPathComponent("rev5-groupA-delete-live", isDirectory: true)
        let sid = try seedFullSessionArtifacts(in: liveDir)

        let observeFS = FaultInjectingTripFileSystem()
        let snapLock = NSLock()
        var snapshots: [String: URL] = [:]
        var opOrder: [String] = []

        observeFS.writeAtomicHook = { url, _ in
            if url.path.contains("/Deleted/") {
                snapLock.withLock {
                    opOrder.append("write_tombstone")
                    snapshots["1_beforeTombstoneWrite"] = cloneDirectory(from: liveDir, named: "1_beforeTombstone")
                }
            }
        }
        observeFS.afterWriteAtomicHook = { url, _ in
            if url.path.contains("/Deleted/") {
                snapLock.withLock {
                    snapshots["2_afterTombstoneBeforeFormalDelete"] = cloneDirectory(from: liveDir, named: "2_afterTombstone")
                }
            }
        }
        observeFS.afterRemoveItemHook = { url in
            snapLock.withLock {
                if url.lastPathComponent.hasPrefix("trip_") {
                    opOrder.append("remove_formal")
                    snapshots["3_afterFormalDeleteBeforeAuxCleanup"] = cloneDirectory(from: liveDir, named: "3_afterFormalDelete")
                } else if url.path.contains("/PendingRetries/") {
                    opOrder.append("remove_pending")
                    snapshots["4_afterPendingRemovedBeforeDraftCleanup"] = cloneDirectory(from: liveDir, named: "4_afterPending")
                } else if url.path.contains("/Drafts/") {
                    opOrder.append("remove_draft")
                    snapshots["5_afterAuxCleanupBeforeTombstoneRemoval"] = cloneDirectory(from: liveDir, named: "5_afterAuxCleanup")
                } else if url.path.contains("/Deleted/") {
                    opOrder.append("remove_tombstone")
                }
            }
        }

        let liveStore = TripRecorderStore(storageDirectory: liveDir, fileSystem: observeFS)
        let liveCoord = TripDraftCoordinator(sessionHub: CustomRideSessionHub(), recorderStore: liveStore, config: TripDraftCoordinatorConfig(maxAutoRetries: 0))
        switch liveCoord.deleteFormalTripSync(sessionId: sid) {
        case .success(let outcome):
            XCTAssertNil(outcome.auxiliaryCleanupError)
            XCTAssertFalse(outcome.tombstonePersisted)
        case .failure(let err):
            XCTFail("正常删除事务应成功，实际失败：\(err)")
        }

        // Verify strict disk write/remove ordering: Tombstone FIRST -> formal -> aux -> remove Tombstone LAST.
        let recordedOrder = snapLock.withLock { opOrder }
        XCTAssertEqual(recordedOrder.first, "write_tombstone", "必须先原子持久化 Tombstone 再执行任何破坏性删除")
        XCTAssertEqual(recordedOrder.last, "remove_tombstone", "必须在所有文件确认清理后最后移除 Tombstone")
        if let tombIdx = recordedOrder.firstIndex(of: "write_tombstone"),
           let formalIdx = recordedOrder.firstIndex(of: "remove_formal") {
            XCTAssertLessThan(tombIdx, formalIdx, "Tombstone 落盘必须严格早于正式文件删除")
        } else {
            XCTFail("缺少预期的写 Tombstone 或删正式文件操作序列：\(recordedOrder)")
        }

        // Snapshot 1 (BEFORE Tombstone persisted): restart MUST preserve intact 35-point formal trip.
        let snap1 = try XCTUnwrap(snapLock.withLock { snapshots["1_beforeTombstoneWrite"] })
        let store1 = TripRecorderStore(storageDirectory: snap1)
        let coord1 = TripDraftCoordinator(sessionHub: CustomRideSessionHub(), recorderStore: store1, config: TripDraftCoordinatorConfig(maxAutoRetries: 0))
        _ = coord1.performStartupRecoverySync()
        let trips1 = store1.loadAll()
        XCTAssertEqual(trips1.count, 1, "Tombstone 尚未落盘前重启，原始行程必须完整保留")
        XCTAssertEqual(trips1.first?.id, sid)
        XCTAssertEqual(trips1.first?.trackPoints.count, 35)
        XCTAssertFalse(fm.fileExists(atPath: coord1.deletedMarkerURL(for: sid).path))

        // Clone Snapshot 2 BEFORE the clean-restart loop mutates it so we can also test EIO retention during startup recovery.
        let snap2Raw = try XCTUnwrap(snapLock.withLock { snapshots["2_afterTombstoneBeforeFormalDelete"] })
        let snap2RetryDir = cloneDirectory(from: snap2Raw, named: "2_retry_eio")

        // Snapshots 2..5 (AFTER Tombstone persisted): restart on EVERY boundary MUST complete deletion cleanly with 0 resurrection!
        let postCommitKeys = [
            "2_afterTombstoneBeforeFormalDelete",
            "3_afterFormalDeleteBeforeAuxCleanup",
            "4_afterPendingRemovedBeforeDraftCleanup",
            "5_afterAuxCleanupBeforeTombstoneRemoval",
        ]
        for key in postCommitKeys {
            let snapDir = try XCTUnwrap(snapLock.withLock { snapshots[key] }, "Missing snapshot for \(key)")
            let snapStore = TripRecorderStore(storageDirectory: snapDir)
            let freshCoord = TripDraftCoordinator(sessionHub: CustomRideSessionHub(), recorderStore: snapStore, config: TripDraftCoordinatorConfig(maxAutoRetries: 0))
            let report = freshCoord.performStartupRecoverySync()
            XCTAssertEqual(snapStore.loadAll().count, 0, "[\(key)] Tombstone 落盘后任意中断点重启绝不得导致历史行程重新出现")
            XCTAssertTrue(report.autoRecoveredTripIds.isEmpty, "[\(key)] 不得自动恢复已提交删除的行程")
            XCTAssertTrue(report.recoverableDrafts.isEmpty, "[\(key)] 不得将已删除行程草稿暴露为待恢复")
            XCTAssertTrue(report.pendingFailedTrips.isEmpty, "[\(key)] 不得保留已删除行程的待重试条目")
            XCTAssertFalse(fm.fileExists(atPath: freshCoord.pendingRetryURL(for: sid).path), "[\(key)] PendingRetry 必须清理干净")
            XCTAssertFalse(fm.fileExists(atPath: freshCoord.draftDirectoryURL(for: sid).path), "[\(key)] Draft 必须清理干净")
            XCTAssertFalse(fm.fileExists(atPath: freshCoord.deletedMarkerURL(for: sid).path), "[\(key)] 全部补清后必须移除 Tombstone")
        }

        // Extra check on Snapshot 2: if formal delete hits EIO during startup recovery, Tombstone MUST stay until next clean restart.
        let eioFS = FaultInjectingTripFileSystem()
        let eioLock = NSLock()
        var blockFormalRemove = true
        eioFS.removeItemHook = { url in
            if eioLock.withLock({ blockFormalRemove }) && url.lastPathComponent.hasPrefix("trip_") {
                throw POSIXError(.EIO)
            }
        }
        let eioStore = TripRecorderStore(storageDirectory: snap2RetryDir, fileSystem: eioFS)
        let eioCoord1 = TripDraftCoordinator(sessionHub: CustomRideSessionHub(), recorderStore: eioStore, config: TripDraftCoordinatorConfig(maxAutoRetries: 0))
        _ = eioCoord1.performStartupRecoverySync()
        XCTAssertTrue(fm.fileExists(atPath: eioCoord1.deletedMarkerURL(for: sid).path), "启动补清正式文件失败时必须保留 Tombstone")
        XCTAssertNotNil(eioCoord1.currentState().lastErrorMessage)

        eioLock.withLock { blockFormalRemove = false }
        let eioCoord2 = TripDraftCoordinator(sessionHub: CustomRideSessionHub(), recorderStore: eioStore, config: TripDraftCoordinatorConfig(maxAutoRetries: 0))
        _ = eioCoord2.performStartupRecoverySync()
        XCTAssertEqual(eioStore.loadAll().count, 0)
        XCTAssertFalse(fm.fileExists(atPath: eioCoord2.deletedMarkerURL(for: sid).path))

        // Part 2: Verify forceDiscardWholeTrip == true obeys the exact same Tombstone-first crash-consistency law.
        let discardDir = tempDir.appendingPathComponent("rev5-groupA-forceDiscard-live", isDirectory: true)
        let discardSid = try seedFullSessionArtifacts(in: discardDir)
        let discardFS = FaultInjectingTripFileSystem()
        var discardSnapAfterTombstone: URL?
        var discardOps: [String] = []
        discardFS.writeAtomicHook = { url, _ in
            if url.path.contains("/Deleted/") {
                snapLock.withLock { discardOps.append("write_tombstone") }
            }
        }
        discardFS.afterWriteAtomicHook = { url, _ in
            if url.path.contains("/Deleted/") {
                snapLock.withLock {
                    discardSnapAfterTombstone = cloneDirectory(from: discardDir, named: "forceDiscard_afterTombstone")
                }
            }
        }
        discardFS.afterRemoveItemHook = { url in
            snapLock.withLock {
                if url.lastPathComponent.hasPrefix("trip_") {
                    discardOps.append("remove_formal")
                } else if url.path.contains("/Deleted/") {
                    discardOps.append("remove_tombstone")
                }
            }
        }
        let discardStore = TripRecorderStore(storageDirectory: discardDir, fileSystem: discardFS)
        let discardCoord = TripDraftCoordinator(sessionHub: CustomRideSessionHub(), recorderStore: discardStore, config: TripDraftCoordinatorConfig(maxAutoRetries: 0))
        if case .failure(let err) = discardCoord.discardDraftSync(sessionId: discardSid, forceDiscardWholeTrip: true) {
            XCTFail("forceDiscardWholeTrip 应成功，实际失败：\(err)")
        }
        let recordedDiscardOps = snapLock.withLock { discardOps }
        XCTAssertEqual(recordedDiscardOps.first, "write_tombstone", "forceDiscardWholeTrip 必须先写 Tombstone")
        XCTAssertEqual(recordedDiscardOps.last, "remove_tombstone", "forceDiscardWholeTrip 必须在全部清理后移除 Tombstone")

        let discardSnap = try XCTUnwrap(snapLock.withLock { discardSnapAfterTombstone })
        let discardSnapStore = TripRecorderStore(storageDirectory: discardSnap)
        let discardFreshCoord = TripDraftCoordinator(sessionHub: CustomRideSessionHub(), recorderStore: discardSnapStore, config: TripDraftCoordinatorConfig(maxAutoRetries: 0))
        let discardReport = discardFreshCoord.performStartupRecoverySync()
        XCTAssertEqual(discardSnapStore.loadAll().count, 0)
        XCTAssertTrue(discardReport.recoverableDrafts.isEmpty)
        XCTAssertTrue(discardReport.pendingFailedTrips.isEmpty)
        XCTAssertFalse(fm.fileExists(atPath: discardFreshCoord.deletedMarkerURL(for: discardSid).path))
    }

    // MARK: - 32. Rev 5 (Group B): Compound Fault Tombstone ENOSPC + Aux Cleanup EACCES

    func testRev5_P1CompoundFaultTombstoneENOSPCAndAuxEACCESPreservesDataAndNoMisleadingBanner() throws {
        let fm = FileManager.default
        let faultFS = FaultInjectingTripFileSystem()
        let lock = NSLock()
        var failFormalWrite = true
        var failTombstoneENOSPC = false
        var failAuxEACCES = false

        faultFS.writeAtomicHook = { url, _ in
            let (formalFull, tombFull) = lock.withLock { (failFormalWrite, failTombstoneENOSPC) }
            if formalFull && url.lastPathComponent.hasPrefix("trip_") {
                throw POSIXError(.ENOSPC)
            }
            if tombFull && url.path.contains("/Deleted/") {
                throw POSIXError(.ENOSPC)
            }
        }
        faultFS.removeItemHook = { url in
            if lock.withLock({ failAuxEACCES })
                && (url.path.contains("/PendingRetries/") || url.path.contains("/Drafts/")) {
                throw POSIXError(.EACCES)
            }
        }

        let store = TripRecorderStore(storageDirectory: tempDir, fileSystem: faultFS)
        let hub = CustomRideSessionHub()
        let config = TripDraftCoordinatorConfig(maxAutoRetries: 0)
        let coord = TripDraftCoordinator(sessionHub: hub, recorderStore: store, config: config)

        // 1. Seed a complete 45-point formal trip together with residual PendingRetry & Draft on disk.
        feedRideSamples(into: hub, count: 45, startUptime: 100.0, startWall: 1_760_000_000.0)
        let sid = try XCTUnwrap(hub.currentSessionId)
        XCTAssertTrue(coord.flushActiveDraftSync())
        let packet = try XCTUnwrap(hub.freezeAndDetachActiveSessionForArchive(at: 1_760_000_050.0, reason: "manual"))
        _ = coord.archiveFrozenPacketSync(packet)

        lock.withLock {
            failFormalWrite = false
            failAuxEACCES = true
        }
        if case .failure(let err) = coord.retryFailedTripSync(sessionId: sid) {
            XCTFail("Seeding 45pt formal trip failed: \(err)")
        }
        XCTAssertEqual(store.loadAll().count, 1)
        XCTAssertEqual(store.loadAll().first?.trackPoints.count, 45)
        XCTAssertTrue(fm.fileExists(atPath: coord.pendingRetryURL(for: sid).path))
        XCTAssertTrue(fm.fileExists(atPath: coord.draftDirectoryURL(for: sid).path))

        // 2. Inject compound fault: Tombstone write ENOSPC + auxiliary cleanup EACCES.
        lock.withLock {
            failTombstoneENOSPC = true
            failAuxEACCES = true
        }

        switch coord.deleteFormalTripSync(sessionId: sid) {
        case .success(let outcome):
            XCTFail("Tombstone 写入 ENOSPC 失败时绝不得误报删除成功，实际返回：\(outcome)")
        case .failure(let err):
            if case .outOfSpace = err {
                // Expected ENOSPC classification
            } else {
                XCTFail("预期返回 .outOfSpace，实际返回：\(err)")
            }
            XCTAssertFalse(err.userFacingMessage.contains("已标记防恢复"), "错误文案严禁误导用户以为删除标记已落盘")
            XCTAssertFalse(err.userFacingMessage.contains("已记录防恢复"), "错误文案严禁误导用户以为删除标记已落盘")
        }

        let bannerAfterDeleteFail = try XCTUnwrap(coord.currentState().lastErrorMessage)
        XCTAssertFalse(bannerAfterDeleteFail.contains("已标记防恢复"), "tombstonePersisted == false 时绝不得出现『已标记防恢复』")
        XCTAssertFalse(bannerAfterDeleteFail.contains("已记录防恢复"), "tombstonePersisted == false 时绝不得出现『已记录防恢复』")
        XCTAssertFalse(bannerAfterDeleteFail.contains("待重试队列"), "删除标记写入 ENOSPC 绝不得复用保存专用『待重试队列』文案")
        XCTAssertFalse(bannerAfterDeleteFail.contains("暂存"), "删除标记写入 ENOSPC 绝不得复用保存专用『暂存』文案")
        XCTAssertTrue(bannerAfterDeleteFail.contains("存储空间不足"), "删除标记写入 ENOSPC 必须给出准确的磁盘空间不足提示")
        XCTAssertFalse(fm.fileExists(atPath: coord.deletedMarkerURL(for: sid).path), "ENOSPC 失败时磁盘不得存在 Tombstone")

        // Verify original 45-point formal trip and auxiliary files are ALL completely preserved on disk.
        let preservedTrips = store.loadAll()
        XCTAssertEqual(preservedTrips.count, 1, "删除未提交时原始正式行程必须完好保留")
        XCTAssertEqual(preservedTrips.first?.id, sid)
        XCTAssertEqual(preservedTrips.first?.trackPoints.count, 45, "原始行程全部 45 个轨迹点必须完好保留")
        XCTAssertTrue(fm.fileExists(atPath: coord.pendingRetryURL(for: sid).path), "删除未提交时辅助 PendingRetry 必须保留")
        XCTAssertTrue(fm.fileExists(atPath: coord.draftDirectoryURL(for: sid).path), "删除未提交时辅助 Draft 必须保留")

        // 3. Also verify forceDiscardWholeTrip under the exact same compound fault.
        switch coord.discardDraftSync(sessionId: sid, forceDiscardWholeTrip: true) {
        case .success:
            XCTFail("Tombstone 写入 ENOSPC 失败时 forceDiscardWholeTrip 绝不得误报成功")
        case .failure(let err):
            XCTAssertFalse(err.userFacingMessage.contains("已标记防恢复"))
            XCTAssertFalse(err.userFacingMessage.contains("已记录防恢复"))
        }
        let bannerAfterDiscardFail = try XCTUnwrap(coord.currentState().lastErrorMessage)
        XCTAssertFalse(bannerAfterDiscardFail.contains("已标记防恢复"))
        XCTAssertFalse(bannerAfterDiscardFail.contains("已记录防恢复"))
        XCTAssertFalse(bannerAfterDiscardFail.contains("待重试队列"), "放弃整趟行程删除标记 ENOSPC 绝不得复用『待重试队列』文案")
        XCTAssertFalse(bannerAfterDiscardFail.contains("暂存"), "放弃整趟行程删除标记 ENOSPC 绝不得复用『暂存』文案")
        XCTAssertTrue(bannerAfterDiscardFail.contains("存储空间不足"))
        XCTAssertFalse(fm.fileExists(atPath: coord.deletedMarkerURL(for: sid).path))
        XCTAssertEqual(store.loadAll().first?.trackPoints.count, 45)
        XCTAssertTrue(fm.fileExists(atPath: coord.pendingRetryURL(for: sid).path))
        XCTAssertTrue(fm.fileExists(atPath: coord.draftDirectoryURL(for: sid).path))

        // 4. Clear both faults and retry delete -> MUST succeed and clean everything completely!
        lock.withLock {
            failTombstoneENOSPC = false
            failAuxEACCES = false
        }
        switch coord.deleteFormalTripSync(sessionId: sid) {
        case .success(let outcome):
            XCTAssertEqual(outcome.sessionId, sid)
            XCTAssertNil(outcome.auxiliaryCleanupError)
            XCTAssertFalse(outcome.tombstonePersisted)
        case .failure(let err):
            XCTFail("解除故障后重试删除应彻底成功，实际失败：\(err)")
        }
        XCTAssertNil(coord.currentState().lastErrorMessage)
        XCTAssertEqual(store.loadAll().count, 0)
        XCTAssertFalse(fm.fileExists(atPath: coord.pendingRetryURL(for: sid).path))
        XCTAssertFalse(fm.fileExists(atPath: coord.draftDirectoryURL(for: sid).path))
        XCTAssertFalse(fm.fileExists(atPath: coord.deletedMarkerURL(for: sid).path))

        // Fresh restart confirms clean disk state and zero resurrection.
        let freshCoord = TripDraftCoordinator(sessionHub: CustomRideSessionHub(), recorderStore: store, config: config)
        let postReport = freshCoord.performStartupRecoverySync()
        XCTAssertEqual(store.loadAll().count, 0)
        XCTAssertTrue(postReport.recoverableDrafts.isEmpty)
        XCTAssertTrue(postReport.pendingFailedTrips.isEmpty)
    }

    // MARK: - 33. Rev 5 Follow-up: Deleted Directory EIO Blocks Auto-Recovery & Preserves PendingRetry Until Cleared

    func testRev5FollowUp_TombstoneDirectoryEIOBlocksAutoRecoveryAndPreservesPendingRetryUntilCleared() throws {
        let fm = FileManager.default
        let faultFS = FaultInjectingTripFileSystem()
        let lock = NSLock()
        var failFormalWrite = true
        var failAuxRemove = false
        var failDeletedDirListEIO = false

        faultFS.writeAtomicHook = { url, _ in
            if lock.withLock({ failFormalWrite }) && url.lastPathComponent.hasPrefix("trip_") {
                throw POSIXError(.ENOSPC)
            }
        }
        faultFS.removeItemHook = { url in
            if lock.withLock({ failAuxRemove })
                && (url.path.contains("/PendingRetries/") || url.path.contains("/Drafts/")) {
                throw POSIXError(.EACCES)
            }
        }
        faultFS.contentsOfDirectoryHook = { url in
            if lock.withLock({ failDeletedDirListEIO }) && url.lastPathComponent == "Deleted" {
                throw POSIXError(.EIO)
            }
        }

        let store = TripRecorderStore(storageDirectory: tempDir, fileSystem: faultFS)
        let hub = CustomRideSessionHub()
        let config = TripDraftCoordinatorConfig(maxAutoRetries: 0)
        let coord1 = TripDraftCoordinator(sessionHub: hub, recorderStore: store, config: config)

        // 1. Seed a complete 35-point trip -> initial archive fails with ENOSPC (persisting full 35-point PendingRetry).
        feedRideSamples(into: hub, count: 35, startUptime: 100.0, startWall: 1_760_000_000.0)
        let sid = try XCTUnwrap(hub.currentSessionId)
        XCTAssertTrue(coord1.flushActiveDraftSync())
        let packet = try XCTUnwrap(hub.freezeAndDetachActiveSessionForArchive(at: 1_760_000_040.0, reason: "manual"))
        if case .success = coord1.archiveFrozenPacketSync(packet) {
            XCTFail("首次归档应因 ENOSPC 失败并生成完整 PendingRetry")
        }

        // Verify PendingRetry holds full 35-point RecordedTrip.
        let pendingRecordOnDisk = try JSONDecoder().decode(
            PendingRetryTripRecord.self,
            from: try Data(contentsOf: coord1.pendingRetryURL(for: sid))
        )
        XCTAssertEqual(pendingRecordOnDisk.trip.trackPoints.count, 35, "PendingRetry 应包含完整 35 点轨迹")

        // Retry succeeds writing formal file while EACCES keeps PendingRetry + Draft on disk.
        lock.withLock {
            failFormalWrite = false
            failAuxRemove = true
        }
        if case .failure(let err) = coord1.retryFailedTripSync(sessionId: sid) {
            XCTFail("重试写入正式行程应成功，实际失败：\(err)")
        }
        XCTAssertEqual(store.loadAll().count, 1)

        // Delete formal trip while EACCES blocks auxiliary cleanup -> formal deleted, tombstone persisted, PendingRetry retained.
        switch coord1.deleteFormalTripSync(sessionId: sid) {
        case .success(let outcome):
            XCTAssertNotNil(outcome.auxiliaryCleanupError)
            XCTAssertTrue(outcome.tombstonePersisted)
        case .failure(let err):
            XCTFail("删除正式文件应成功并保留防恢复删除标记，实际失败：\(err)")
        }
        XCTAssertTrue(store.loadAll().isEmpty, "正式行程应已删除")
        XCTAssertTrue(fm.fileExists(atPath: coord1.deletedMarkerURL(for: sid).path), "删除标记文件必须存在")
        XCTAssertTrue(fm.fileExists(atPath: coord1.pendingRetryURL(for: sid).path), "辅助清理失败后完整 PendingRetry 残留")
        XCTAssertTrue(fm.fileExists(atPath: coord1.draftDirectoryURL(for: sid).path), "辅助清理失败后 Draft 残留")

        // 2. Clear aux EACCES, and inject EIO ONLY on contentsOfDirectory(Deleted) (single-file tombstone checks still work).
        lock.withLock {
            failAuxRemove = false
            failDeletedDirListEIO = true
        }

        // 3. Cold-start recovery with brand-new coordinator during Deleted directory EIO.
        let coord2 = TripDraftCoordinator(sessionHub: CustomRideSessionHub(), recorderStore: store, config: config)
        let reportDuringEIO = coord2.performStartupRecoverySync()

        XCTAssertTrue(store.loadAll().isEmpty, "Deleted 目录 EIO 时绝不得复活任何已删除行程")
        XCTAssertTrue(reportDuringEIO.autoRecoveredTripIds.isEmpty, "Deleted 目录 EIO 时禁止自动恢复任何会话")
        XCTAssertTrue(fm.fileExists(atPath: coord2.deletedMarkerURL(for: sid).path), "删除标记文件必须保留在磁盘")
        let errorMsgDuringEIO = try XCTUnwrap(coord2.currentState().lastErrorMessage, "Deleted 目录 EIO 必须暴露可见错误")
        XCTAssertFalse(errorMsgDuringEIO.isEmpty)
        XCTAssertTrue(fm.fileExists(atPath: coord2.pendingRetryURL(for: sid).path), "Deleted 目录不可读时必须保留残留 PendingRetry 副本")
        XCTAssertTrue(fm.fileExists(atPath: coord2.draftDirectoryURL(for: sid).path), "Deleted 目录不可读时必须保留残留 Draft 副本")

        // Extra strict guard verification: manual retry / recover / archive MUST also be blocked by tombstone guard!
        if case .success = coord2.retryFailedTripSync(sessionId: sid) {
            XCTFail("存在删除标记时手动重试必须被拦截，绝不得写回正式文件")
        }
        if case .success = coord2.recoverDraftSync(sessionId: sid) {
            XCTFail("存在删除标记时手动恢复草稿必须被拦截，绝不得写回正式文件")
        }
        if case .success = coord2.archiveFrozenPacketSync(packet) {
            XCTFail("存在删除标记时归档旧 packet 必须被拦截，绝不得写回正式文件")
        }
        XCTAssertTrue(store.loadAll().isEmpty, "所有重试与恢复尝试被拦截后，正式行程仍必须保持 0 条")
        XCTAssertTrue(fm.fileExists(atPath: coord2.deletedMarkerURL(for: sid).path))
        XCTAssertTrue(fm.fileExists(atPath: coord2.pendingRetryURL(for: sid).path))

        // 4. Clear Deleted directory EIO -> cold-start recovery with brand-new coordinator cleans everything cleanly.
        lock.withLock { failDeletedDirListEIO = false }
        let coord3 = TripDraftCoordinator(sessionHub: CustomRideSessionHub(), recorderStore: store, config: config)
        let reportAfterCleared = coord3.performStartupRecoverySync()

        XCTAssertFalse(fm.fileExists(atPath: coord3.pendingRetryURL(for: sid).path), "故障解除重启后残余 PendingRetry 应已清理")
        XCTAssertFalse(fm.fileExists(atPath: coord3.draftDirectoryURL(for: sid).path), "故障解除重启后残余 Draft 应已清理")
        XCTAssertFalse(fm.fileExists(atPath: coord3.deletedMarkerURL(for: sid).path), "全部清理后删除标记应已移除")
        XCTAssertTrue(store.loadAll().isEmpty, "正式行程仍必须为 0 条")
        XCTAssertTrue(reportAfterCleared.autoRecoveredTripIds.isEmpty, "自动恢复仍必须为 0 条")
        XCTAssertNil(coord3.currentState().lastErrorMessage, "故障解除清理完成后状态应无残留错误")
    }
}
