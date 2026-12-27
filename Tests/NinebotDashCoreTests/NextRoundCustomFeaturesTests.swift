// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

import Foundation
import XCTest
@testable import NinebotDashCore

/// Fault-injecting filesystem wrapper for deterministic ENOSPC / I/O failure & crash-recovery regression tests.
private final class FaultInjectingTripFS: TripFileSystem, @unchecked Sendable {
    private let base = DefaultTripFileSystem()
    var failWriteContaining: String?
    var failReadContaining: String?

    func createDirectory(at url: URL, fileProtection: Bool) throws {
        try base.createDirectory(at: url, fileProtection: fileProtection)
    }
    func writeAtomic(_ data: Data, to url: URL, fileProtection: Bool) throws {
        if let needle = failWriteContaining, url.path.contains(needle) {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC), userInfo: [NSLocalizedDescriptionKey: "No space left on device"])
        }
        try base.writeAtomic(data, to: url, fileProtection: fileProtection)
    }
    func appendAndSync(_ data: Data, to url: URL, fileProtection: Bool) throws {
        try base.appendAndSync(data, to: url, fileProtection: fileProtection)
    }
    func truncateFile(at url: URL, toLength length: UInt64) throws {
        try base.truncateFile(at: url, toLength: length)
    }
    func readData(from url: URL) throws -> Data {
        if let needle = failReadContaining, url.path.contains(needle) {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(EIO), userInfo: [NSLocalizedDescriptionKey: "Input/output error"])
        }
        return try base.readData(from: url)
    }
    func contentsOfDirectory(at url: URL) throws -> [URL] {
        try base.contentsOfDirectory(at: url)
    }
    func fileExists(at url: URL) -> Bool {
        base.fileExists(at: url)
    }
    func removeItem(at url: URL) throws {
        try base.removeItem(at: url)
    }
    func moveItem(from src: URL, to dst: URL) throws {
        try base.moveItem(from: src, to: dst)
    }
}

/// Comprehensive automated tests covering the three next-round custom features and all P0/P1/P2 regressions:
/// 1. Real Dashboard Theme Replay (built-in + FluxVM, scrubbing/reversal/gaps/theme switch/isolation)
/// 2. Trip Merge & Split (data conservation, split->re-merge conservation, incompatibility blocking, chained undo,
///    cloud sync tombstones + undo + re-sync, ENOSPC/delete/review I/O fault rollback & crash recovery)
/// 3. Arrival SOC Prediction Review (immutability of departure snapshot, invalidation reasons, accuracy stats,
///    multi-nav, disk-write throttling)
/// 4. Cross-feature data linkage across all three modules.
final class NextRoundCustomFeaturesTests: XCTestCase {

    // MARK: - Helpers

    private func makeTempDir(_ name: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("NinebotDashNextRoundTests_\(name)_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeTrip(
        id: String,
        startTs: TimeInterval,
        pointCount: Int,
        stepSec: TimeInterval = 1.0,
        speedKmh: Double = 36.0,
        powerWatts: Double = 1200.0,
        startLat: Double = 31.2300,
        startLon: Double = 121.4700,
        withGPS: Bool = true,
        gapAfterIndex: Int? = nil,
        gapDurationSec: TimeInterval = 20.0,
        note: String? = nil
    ) -> RecordedTrip {
        var pts: [TripTrackPoint] = []
        var t = startTs
        for i in 0..<pointCount {
            if let gIdx = gapAfterIndex, i == gIdx + 1 {
                t += gapDurationSec
            } else if i > 0 {
                t += stepSec
            }
            let lat = withGPS ? (startLat + Double(i) * 0.0001) : 0.0
            let lon = withGPS ? (startLon + Double(i) * 0.0001) : 0.0
            pts.append(TripTrackPoint(
                timestamp: t,
                latitude: lat,
                longitude: lon,
                altitudeMeters: 10.0 + Double(i % 5),
                speedKmh: speedKmh,
                powerWatts: powerWatts + Double(i * 10),
                cellDeltaMv: 18,
                voltageV: 72.0 - Double(i) * 0.02,
                currentA: (powerWatts + Double(i * 10)) / 72.0,
                socPercent: max(10, 90 - i / 5),
                gearRaw: 2
            ))
        }
        let rec = TripMetricsRecomputer.recompute(
            tripId: id,
            trackPoints: pts,
            segmentRanges: [(range: 0..<pts.count, sourceTripId: id, fallbackSummary: nil)],
            archiveReason: "manual",
            note: note,
            updatedAt: t
        )
        return RecordedTrip(summary: rec.summary, trackPoints: pts)
    }

    private func makePrediction(
        depSoc: Double = 85.0,
        arrSoc: Double = 65.0,
        lowSoc: Double = 60.0,
        highSoc: Double = 70.0,
        remKm: Double = 10.0,
        estWh: Double = 300.0
    ) -> NavigationEnergyPrediction {
        let json = """
        {
          "isAvailable": true, "isArrived": false, "confidence": "\(NavigationEnergyConfidence.high.rawValue)",
          "batterySource": "\(NavigationEnergyBatterySource.yanyangBMSAh.rawValue)", "baselineScope": "\(NavigationEnergyBaselineScope.exactUUID.rawValue)",
          "currentSocPercent": \(depSoc), "currentRemainingWh": 1200, "packTotalWh": 1500,
          "effectiveWhPerKm": 30, "liveBlendWeight": 0.2, "routeAdjustmentFactor": 1.0,
          "remainingDistanceKm": \(remKm), "estimatedConsumptionWh": \(estWh),
          "arrivalSocPercent": \(arrSoc), "arrivalSocLowPercent": \(lowSoc), "arrivalSocHighPercent": \(highSoc),
          "arrivalRemainingWh": 900, "canReachDestination": true,
          "roundTripDistanceKm": \(remKm * 2), "roundTripEstimatedConsumptionWh": \(estWh * 2),
          "roundTripArrivalSocPercent": \(max(0, depSoc - (depSoc - arrSoc) * 2)),
          "roundTripArrivalRemainingWh": 600, "canCompleteRoundTrip": true,
          "roundTripEstimatedByDoubleRemaining": false, "roundTripMode": "\(NavigationRoundTripMode.exactInitialRoute.rawValue)",
          "notices": []
        }
        """
        return try! JSONDecoder().decode(NavigationEnergyPrediction.self, from: Data(json.utf8))
    }

    // MARK: - 1. Real Dashboard Theme Replay Tests

    func testReplayRendersBuiltinAndPreinstalledFluxThemesWithIsolation() throws {
        let dir = try makeTempDir("replay_flux")
        defer { try? FileManager.default.removeItem(at: dir) }

        let hotStore = HotThemeStore(baseDirectory: dir)
        _ = CustomPreinstalledThemeInstaller.installBundledIfNeeded(into: hotStore)

        let trip = makeTrip(id: "trip-replay-1", startTs: 1_700_000_000, pointCount: 30, speedKmh: 42.0, powerWatts: 1500.0)
        let session = RideDashboardReplaySession(trip: trip, hotThemeStore: hotStore)
        XCTAssertTrue(session.isRendererIsolated)

        let origGlobalLight = GlobalDashboardLightMode.isEnabled
        let origGlobalWave = GlobalPowerWaveformOverlay.isEnabled
        defer {
            GlobalDashboardLightMode.isEnabled = origGlobalLight
            GlobalPowerWaveformOverlay.isEnabled = origGlobalWave
        }
        GlobalDashboardLightMode.isEnabled = false
        GlobalPowerWaveformOverlay.isEnabled = false

        let builtinOut = session.renderFrame(
            atElapsed: 10.0,
            selection: .builtin(DashboardTheme.allCases[0]),
            showPowerWaveform: true,
            lightAppearanceOverride: true
        )
        XCTAssertNotNil(builtinOut)
        XCTAssertEqual(builtinOut?.image.width, DashboardRenderer.width)
        XCTAssertEqual(builtinOut?.image.height, DashboardRenderer.height)
        XCTAssertTrue(builtinOut?.snapshot.isSimulated == true)
        XCTAssertFalse(builtinOut?.snapshot.bleConnected ?? true)
        XCTAssertEqual(builtinOut?.snapshot.telemetrySource, .demo)
        XCTAssertFalse(GlobalDashboardLightMode.isEnabled)
        XCTAssertFalse(GlobalPowerWaveformOverlay.isEnabled)

        for hotId in ["hot.ninebotdash9hao.classic_twin_dial", "hot.ninebotdash9hao.scuderia_yellow"] {
            if hotStore.isInstalled(hotId) {
                let out = session.renderFrame(atElapsed: 12.0, selection: .hot(hotId), showPowerWaveform: true)
                XCTAssertNotNil(out, "FluxVM theme \(hotId) should render valid CGImage")
                XCTAssertEqual(out?.image.width, DashboardRenderer.width)
                XCTAssertTrue(out?.didResetStatefulEffects == true, "Theme switch must reset stateful effects")
            }
        }

        session.releaseResources()
        let afterRelease = session.renderFrame(atElapsed: 15.0, selection: .builtin(DashboardTheme.allCases[0]))
        XCTAssertNotNil(afterRelease)
        XCTAssertTrue(afterRelease?.didResetStatefulEffects == true)
    }

    func testReplayScrubbingReversalGapsAndWaveformRebuild() throws {
        let dir = try makeTempDir("replay_scrub")
        defer { try? FileManager.default.removeItem(at: dir) }

        let trip = makeTrip(
            id: "trip-gap-1",
            startTs: 1_700_000_000,
            pointCount: 25,
            speedKmh: 30.0,
            powerWatts: 1000.0,
            gapAfterIndex: 10,
            gapDurationSec: 25.0
        )
        let session = RideDashboardReplaySession(trip: trip, hotThemeStore: HotThemeStore(baseDirectory: dir))
        let sel = ThemeSelection.builtin(DashboardTheme.allCases[0])

        let f1 = try XCTUnwrap(session.renderFrame(atElapsed: 8.0, selection: sel))
        XCTAssertFalse(f1.frame.isTelemetryGap)
        XCTAssertFalse(f1.waveformSamples.isEmpty)

        let f2 = try XCTUnwrap(session.renderFrame(atElapsed: 8.5, selection: sel))
        XCTAssertFalse(f2.didResetStatefulEffects)

        let fGap = try XCTUnwrap(session.renderFrame(atElapsed: 20.0, selection: sel))
        XCTAssertTrue(fGap.frame.isTelemetryGap)
        XCTAssertTrue(fGap.didResetStatefulEffects)
        XCTAssertTrue(fGap.waveformSamples.isEmpty)
        XCTAssertNil(fGap.snapshot.vehiclePowerWatts)
        XCTAssertNil(fGap.snapshot.vehicleBatteryPercent)
        XCTAssertEqual(fGap.snapshot.speedKmh, 0.0)

        let fPostGap = try XCTUnwrap(session.renderFrame(atElapsed: 37.0, selection: sel))
        XCTAssertFalse(fPostGap.frame.isTelemetryGap)
        XCTAssertTrue(fPostGap.didResetStatefulEffects)
        XCTAssertLessThanOrEqual(fPostGap.waveformSamples.count, 12)

        let fRev = try XCTUnwrap(session.renderFrame(atElapsed: 5.0, selection: sel))
        XCTAssertTrue(fRev.didResetStatefulEffects)
        XCTAssertFalse(fRev.waveformSamples.isEmpty)
        XCTAssertLessThan(fRev.waveformSamples.last ?? 9999, 1100.0)
    }

    // MARK: - 2. Trip Merge & Split Tests (Conservation, Incompatibility, Cloud Sync, Chained Undo, Fault Recovery)

    func testMergeChronologicalOrderingDataConservationAndNoCrossGapDistance() {
        let tripA = makeTrip(id: "A", startTs: 1_700_000_000, pointCount: 20, speedKmh: 36.0, startLat: 31.2300, startLon: 121.4700, note: "上午通勤")
        let tripB = makeTrip(id: "B", startTs: 1_700_000_320, pointCount: 20, speedKmh: 36.0, startLat: 31.2800, startLon: 121.5200, note: "下午返程")
        let sc = RideTripSidecarMetadata(
            tags: ["通勤"],
            vehicleSnapshotName: "九号E300P",
            batteryDeviceUUID: "BAT-01",
            batterySnapshotLabel: "72V 60Ah",
            batteryCapacityAh: 60.0,
            batteryNominalVoltageV: 72.0
        )

        let preview = TripEditEngine.previewMerge(
            trips: [tripB, tripA],
            sidecarsByTripId: ["A": sc, "B": sc],
            activeOrUnarchivedIds: []
        )
        XCTAssertTrue(preview.canMerge)
        XCTAssertEqual(preview.orderedTrips.map(\.id), ["A", "B"])

        let expectedDist = tripA.summary.distanceKm + tripB.summary.distanceKm
        XCTAssertEqual(preview.totalDistanceKm, expectedDist, accuracy: 0.005)
        XCTAssertGreaterThan(preview.betweenSegmentStopDurationSec, 290.0)
        XCTAssertGreaterThan(preview.totalElapsedDurationSec, preview.movingDurationSec + 290.0)

        let merged = TripEditEngine.buildMergedTrip(from: preview)
        XCTAssertNotNil(merged)
        XCTAssertEqual(merged?.trackPoints.count, 40)
        XCTAssertEqual(merged?.segments?.count, 2)

        let pb = RidePlaybackEngine(trip: merged!)
        XCTAssertEqual(pb.routeCoordinateSegments.count, 2)
        let midGapFrame = pb.frame(atElapsed: 150.0)
        XCTAssertTrue(midGapFrame.isTelemetryGap)
        XCTAssertTrue(midGapFrame.isSegmentBreak)
    }

    func testMergeBlocksIncompatibleVehicleBatteryOverlapAndActiveTrip() {
        let t1 = makeTrip(id: "T1", startTs: 1_700_000_000, pointCount: 20)
        let t2 = makeTrip(id: "T2", startTs: 1_700_000_100, pointCount: 20)
        let tOverlap = makeTrip(id: "TO", startTs: 1_700_000_010, pointCount: 20)

        let pOverlap = TripEditEngine.previewMerge(trips: [t1, tOverlap], sidecarsByTripId: [:], activeOrUnarchivedIds: [])
        XCTAssertFalse(pOverlap.canMerge)
        XCTAssertTrue(pOverlap.conflicts.contains(where: { $0.kind == .timeOverlap && $0.isBlocking }))

        let pVeh = TripEditEngine.previewMerge(
            trips: [t1, t2],
            sidecarsByTripId: [
                "T1": RideTripSidecarMetadata(vehicleSnapshotName: "E300P"),
                "T2": RideTripSidecarMetadata(vehicleSnapshotName: "M95C")
            ],
            activeOrUnarchivedIds: []
        )
        XCTAssertFalse(pVeh.canMerge)
        XCTAssertTrue(pVeh.conflicts.contains(where: { $0.kind == .differentVehicle && $0.isBlocking }))

        let pBat = TripEditEngine.previewMerge(
            trips: [t1, t2],
            sidecarsByTripId: [
                "T1": RideTripSidecarMetadata(batteryDeviceUUID: "BMS-A", batteryCapacityAh: 50, batteryNominalVoltageV: 72),
                "T2": RideTripSidecarMetadata(batteryDeviceUUID: "BMS-B", batteryCapacityAh: 80, batteryNominalVoltageV: 72)
            ],
            activeOrUnarchivedIds: []
        )
        XCTAssertFalse(pBat.canMerge)
        XCTAssertTrue(pBat.conflicts.contains(where: { $0.kind == .differentBatteryProfile && $0.isBlocking }))

        let pActive = TripEditEngine.previewMerge(trips: [t1, t2], sidecarsByTripId: [:], activeOrUnarchivedIds: ["T2"])
        XCTAssertFalse(pActive.canMerge)
        XCTAssertTrue(pActive.conflicts.contains(where: { $0.kind == .activeOrUnarchivedTrip && $0.isBlocking }))
    }

    func testSplitAndReMergeStrictConservationOfDistanceConsumedWhAndRegenWh() {
        var pts: [TripTrackPoint] = []
        let startTs: TimeInterval = 1_700_000_000
        for i in 0..<30 {
            let pwr: Double = (i % 4 == 0) ? -400.0 : 1200.0
            pts.append(TripTrackPoint(
                timestamp: startTs + Double(i),
                latitude: 31.23 + Double(i) * 0.0001,
                longitude: 121.47 + Double(i) * 0.0001,
                altitudeMeters: 10.0,
                speedKmh: 36.0,
                powerWatts: pwr,
                cellDeltaMv: 15,
                voltageV: 72.0,
                currentA: pwr / 72.0,
                socPercent: 85,
                gearRaw: 2
            ))
        }
        let rec = TripMetricsRecomputer.recompute(
            tripId: "CONSERVE-1",
            trackPoints: pts,
            segmentRanges: [(range: 0..<pts.count, sourceTripId: "CONSERVE-1", fallbackSummary: nil)],
            archiveReason: "manual",
            note: nil,
            updatedAt: startTs + 29
        )
        let orig = RecordedTrip(summary: rec.summary, trackPoints: pts)
        let splitPreview = TripEditEngine.previewSplit(trip: orig, atTimestamp: pts[14].timestamp, activeOrUnarchivedIds: [])
        XCTAssertTrue(splitPreview.canSplit)
        let built = TripEditEngine.buildSplitTrips(from: splitPreview, sourceSidecar: RideTripSidecarMetadata())!

        // Single split conservation
        XCTAssertEqual(built.first.trackPoints.count + built.second.trackPoints.count, 30)
        XCTAssertEqual(built.first.summary.distanceKm + built.second.summary.distanceKm, orig.summary.distanceKm, accuracy: 1e-9)
        XCTAssertEqual(built.first.summary.consumedWh + built.second.summary.consumedWh, orig.summary.consumedWh, accuracy: 1e-9)
        XCTAssertEqual(built.first.summary.regenWh + built.second.summary.regenWh, orig.summary.regenWh, accuracy: 1e-9)

        // P1-02: Re-merging the two split halves MUST strictly conserve distance, consumedWh & regenWh
        let reMergePreview = TripEditEngine.previewMerge(
            trips: [built.first, built.second],
            sidecarsByTripId: [:],
            activeOrUnarchivedIds: []
        )
        XCTAssertTrue(reMergePreview.canMerge)
        let reMerged = TripEditEngine.buildMergedTrip(from: reMergePreview)!
        XCTAssertEqual(reMerged.trackPoints.count, 30)
        XCTAssertEqual(reMerged.summary.distanceKm, orig.summary.distanceKm, accuracy: 1e-9)
        XCTAssertEqual(reMerged.summary.consumedWh, orig.summary.consumedWh, accuracy: 1e-9)
        XCTAssertEqual(reMerged.summary.regenWh, orig.summary.regenWh, accuracy: 1e-9)
    }

    func testMergeCloudSyncUndoReSyncRestartP0Regression() throws {
        let localDir = try makeTempDir("p0_local")
        let cloudDir = try makeTempDir("p0_cloud")
        defer {
            try? FileManager.default.removeItem(at: localDir)
            try? FileManager.default.removeItem(at: cloudDir)
        }

        let defaults = UserDefaults(suiteName: "p0_sync_\(UUID().uuidString)")!
        let recorder = TripRecorderStore(storageDirectory: localDir)
        let draftCoord = TripDraftCoordinator(sessionHub: CustomRideSessionHub(), recorderStore: recorder)
        let sidecarStore = RideTripSidecarStore(userDefaults: defaults)
        let outbox = TripSyncOutboxStore(storageDirectory: localDir, fileSystem: recorder.underlyingFileSystem)
        let bindingState = TripCloudBindingState()
        let scopeId = TripSyncOutboxStore.scopeId(for: cloudDir)
        _ = bindingState.update(scopeId: scopeId)

        recorder.onTripSaved = { trip in
            _ = try? outbox.recordPendingSave(sessionId: trip.id, scopeId: scopeId)
        }
        recorder.onTripDeleted = { sid in
            _ = try? outbox.recordPendingDeletion(sessionId: sid, scopeId: scopeId)
        }
        draftCoord.setCloudDeletionTransactionHooks(outbox.makeCloudDeletionTransactionHooks(bindingState: bindingState))

        let editCoord = TripEditTransactionCoordinator(
            recorderStore: recorder,
            draftCoordinator: draftCoord,
            sidecarStore: sidecarStore,
            outboxStore: outbox,
            activeScopeIdProvider: { scopeId },
            activeSessionIdProvider: { nil }
        )

        let tripA = makeTrip(id: "CLOUD-A", startTs: 1_700_000_000, pointCount: 20)
        let tripB = makeTrip(id: "CLOUD-B", startTs: 1_700_000_300, pointCount: 20)
        _ = try recorder.save(tripA)
        _ = try recorder.save(tripB)

        let sync0 = TripFolderSyncEngine.syncNow(localStore: recorder, folderURL: cloudDir, outboxStore: outbox, syncScopeId: scopeId)
        XCTAssertEqual(sync0.pushedCount, 2)

        guard case .success(let merged) = editCoord.executeMerge(trips: [tripA, tripB]) else {
            return XCTFail("Merge failed")
        }

        let sync1 = TripFolderSyncEngine.syncNow(localStore: recorder, folderURL: cloudDir, outboxStore: outbox, syncScopeId: scopeId)
        XCTAssertTrue(sync1.errors.isEmpty)
        let remoteDeletedDir = cloudDir.appendingPathComponent("Deleted", isDirectory: true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: remoteDeletedDir.appendingPathComponent("CLOUD-A.deleted").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: remoteDeletedDir.appendingPathComponent("CLOUD-B.deleted").path))

        guard case .success(let restored) = editCoord.undoEdit(editId: merged.editId) else {
            return XCTFail("Undo failed")
        }
        let restoredIds = Set(restored.map(\.id))
        XCTAssertTrue(restoredIds.isDisjoint(with: Set(["CLOUD-A", "CLOUD-B"])))

        let sync2 = TripFolderSyncEngine.syncNow(localStore: recorder, folderURL: cloudDir, outboxStore: outbox, syncScopeId: scopeId)
        XCTAssertTrue(sync2.errors.isEmpty)
        XCTAssertEqual(Set(recorder.loadAll().map(\.id)), restoredIds)

        _ = editCoord.recoverInterruptedTransactions()
        let sync3 = TripFolderSyncEngine.syncNow(localStore: recorder, folderURL: cloudDir, outboxStore: outbox, syncScopeId: scopeId)
        XCTAssertTrue(sync3.errors.isEmpty)
        XCTAssertEqual(Set(recorder.loadAll().map(\.id)), restoredIds)
    }

    func testChainedMergesSequentialUndoProducesZeroDuplicateTripsP101() throws {
        let dir = try makeTempDir("p101_chain_undo")
        defer { try? FileManager.default.removeItem(at: dir) }

        let defaults = UserDefaults(suiteName: "p101_\(UUID().uuidString)")!
        let recorder = TripRecorderStore(storageDirectory: dir)
        let draftCoord = TripDraftCoordinator(sessionHub: CustomRideSessionHub(), recorderStore: recorder)
        let sidecarStore = RideTripSidecarStore(userDefaults: defaults)
        let editCoord = TripEditTransactionCoordinator(
            recorderStore: recorder,
            draftCoordinator: draftCoord,
            sidecarStore: sidecarStore,
            activeSessionIdProvider: { nil }
        )

        let tripA = makeTrip(id: "CH-A", startTs: 1_700_000_000, pointCount: 15)
        let tripB = makeTrip(id: "CH-B", startTs: 1_700_000_200, pointCount: 15)
        let tripD = makeTrip(id: "CH-D", startTs: 1_700_000_400, pointCount: 15)
        _ = try recorder.save(tripA)
        _ = try recorder.save(tripB)
        _ = try recorder.save(tripD)
        let origTotalDist = tripA.summary.distanceKm + tripB.summary.distanceKm + tripD.summary.distanceKm

        // 1. Merge A + B -> C
        guard case .success(let merge1) = editCoord.executeMerge(trips: [tripA, tripB], now: 1_700_001_000) else {
            return XCTFail("Merge1 failed")
        }
        // 2. Merge C + D -> E
        guard case .success(let merge2) = editCoord.executeMerge(trips: [merge1.mergedTrip, tripD], now: 1_700_002_000) else {
            return XCTFail("Merge2 failed")
        }
        XCTAssertEqual(recorder.loadAll().count, 1)

        // 3. Undo Merge2 -> restores C', D' and redirects Merge1.resultTripIds from [C] to [C']
        guard case .success = editCoord.undoEdit(editId: merge2.editId, now: 1_700_003_000) else {
            return XCTFail("Undo Merge2 failed")
        }
        XCTAssertEqual(recorder.loadAll().count, 2)

        // 4. Undo Merge1 -> restores A', B' and deletes C' (NOT skipping it!)
        guard case .success = editCoord.undoEdit(editId: merge1.editId, now: 1_700_004_000) else {
            return XCTFail("Undo Merge1 failed")
        }
        let finalTrips = recorder.loadAll()
        XCTAssertEqual(finalTrips.count, 3, "Must end with exactly A', B', D' and ZERO duplicate C'")
        let finalDist = finalTrips.reduce(0.0) { $0 + $1.summary.distanceKm }
        XCTAssertEqual(finalDist, origTotalDist, accuracy: 0.005)
    }

    func testCrashAfterReviewRebindBeforeCommitRestoresBindingsP1() throws {
        let dir = try makeTempDir("p1_review_crash")
        defer { try? FileManager.default.removeItem(at: dir) }

        let defaults = UserDefaults(suiteName: "p1_rev_\(UUID().uuidString)")!
        let recorder = TripRecorderStore(storageDirectory: dir)
        let draftCoord = TripDraftCoordinator(sessionHub: CustomRideSessionHub(), recorderStore: recorder)
        let sidecarStore = RideTripSidecarStore(userDefaults: defaults)
        let reviewStore = NavigationArrivalReviewStore(baseDirectory: dir)
        let editCoord = TripEditTransactionCoordinator(
            recorderStore: recorder,
            draftCoordinator: draftCoord,
            sidecarStore: sidecarStore,
            activeSessionIdProvider: { nil },
            reviewHooks: reviewStore.makeTripEditBindingHooks()
        )

        let tripA = makeTrip(id: "RA", startTs: 1_700_000_000, pointCount: 15)
        let tripB = makeTrip(id: "RB", startTs: 1_700_000_200, pointCount: 15)
        _ = try recorder.save(tripA)
        _ = try recorder.save(tripB)

        let rev = NavigationArrivalReviewRecord(
            tripId: "RA",
            initialSnapshot: NavigationArrivalInitialPredictionSnapshot(navSessionId: "nv-crash", rideSessionId: "RA", predictedAt: 1_700_000_005, departureSocPercent: 90, predictedArrivalSocPercent: 80, predictedArrivalSocLowPercent: 77, predictedArrivalSocHighPercent: 83, confidence: .high, plannedRouteDistanceKm: 5, estimatedConsumptionWh: 150, packTotalWh: 1500, batterySource: .yanyangBMSAh, baselineScope: .exactUUID, effectiveWhPerKm: 30, liveBlendWeight: 0.2, routeAdjustmentFactor: 1.0),
            outcome: NavigationArrivalOutcome(settledAt: 1_700_000_014, outcomeKind: .arrived, actualArrivalSocPercent: 80, actualDistanceKm: 5, actualConsumedWh: 150, actualRegenWh: 0, actualNetWh: 150, errorPercentagePoints: 0, absErrorPercentagePoints: 0, withinPredictedRange: true, isComparable: true, invalidationReasons: []),
            createdAt: 1_700_000_014, updatedAt: 1_700_000_014
        )
        reviewStore.upsert(rev)

        let crashEditId = "edit-crash-preparing"
        let ghostMergedId = "ghost-merged-id"
        let backupDir = editCoord.backupsRootURL.appendingPathComponent(crashEditId, isDirectory: true)
        try FileManager.default.createDirectory(at: backupDir, withIntermediateDirectories: true)
        let preparingManifest = TripEditTransactionRecord(
            editId: crashEditId,
            kind: .merged,
            state: .preparing,
            createdAt: 1_700_000_500,
            sourceTripIds: ["RA", "RB"],
            resultTripIds: [ghostMergedId],
            sourceSidecars: [:],
            resultSidecars: [:],
            reviewTripIdBackups: [rev.id: "RA"]
        )
        try JSONEncoder().encode(preparingManifest).write(to: backupDir.appendingPathComponent("manifest.json"))
        _ = reviewStore.rebindReviewsForMerge(sourceTripIds: ["RA", "RB"], mergedTripId: ghostMergedId)

        let recSummary = editCoord.recoverInterruptedTransactions()
        XCTAssertEqual(recSummary.rolledBackPreparingCount, 1)
        XCTAssertEqual(reviewStore.reviews(forTripId: "RA").count, 1)
        XCTAssertTrue(reviewStore.reviews(forTripId: ghostMergedId).isEmpty)
    }

    func testDeleteFailureAndReviewStoreIOFailureFailClosedP103() throws {
        let dir = try makeTempDir("p103_io_fault")
        defer { try? FileManager.default.removeItem(at: dir) }

        let fs = FaultInjectingTripFS()
        let defaults = UserDefaults(suiteName: "p103_\(UUID().uuidString)")!
        let recorder = TripRecorderStore(storageDirectory: dir, fileSystem: fs)
        let draftCoord = TripDraftCoordinator(sessionHub: CustomRideSessionHub(), recorderStore: recorder)
        let sidecarStore = RideTripSidecarStore(userDefaults: defaults)
        let reviewStore = NavigationArrivalReviewStore(baseDirectory: dir, fileSystem: fs)
        let editCoord = TripEditTransactionCoordinator(
            recorderStore: recorder,
            draftCoordinator: draftCoord,
            sidecarStore: sidecarStore,
            activeSessionIdProvider: { nil },
            reviewHooks: reviewStore.makeTripEditBindingHooks()
        )

        let s1 = makeTrip(id: "F1", startTs: 1_700_000_000, pointCount: 15)
        let s2 = makeTrip(id: "F2", startTs: 1_700_000_200, pointCount: 15)
        _ = try recorder.save(s1)
        _ = try recorder.save(s2)

        let rev = NavigationArrivalReviewRecord(
            tripId: "F1",
            initialSnapshot: NavigationArrivalInitialPredictionSnapshot(navSessionId: "nv-io", rideSessionId: "F1", predictedAt: 1_700_000_005, departureSocPercent: 90, predictedArrivalSocPercent: 80, predictedArrivalSocLowPercent: 77, predictedArrivalSocHighPercent: 83, confidence: .high, plannedRouteDistanceKm: 5, estimatedConsumptionWh: 150, packTotalWh: 1500, batterySource: .yanyangBMSAh, baselineScope: .exactUUID, effectiveWhPerKm: 30, liveBlendWeight: 0.2, routeAdjustmentFactor: 1.0),
            outcome: NavigationArrivalOutcome(settledAt: 1_700_000_014, outcomeKind: .arrived, actualArrivalSocPercent: 80, actualDistanceKm: 5, actualConsumedWh: 150, actualRegenWh: 0, actualNetWh: 150, errorPercentagePoints: 0, absErrorPercentagePoints: 0, withinPredictedRange: true, isComparable: true, invalidationReasons: []),
            createdAt: 1_700_000_014, updatedAt: 1_700_000_014
        )
        reviewStore.upsert(rev)

        // 1. Review read failure -> merge MUST fail closed with originals untouched
        fs.failReadContaining = "reviews.json"
        if case .success = editCoord.executeMerge(trips: [s1, s2]) {
            XCTFail("Merge must fail when reviews.json read fails")
        }
        XCTAssertEqual(Set(recorder.loadAll().map(\.id)), Set(["F1", "F2"]))
        fs.failReadContaining = nil

        // 2. Review write failure -> merge MUST roll back & leave originals untouched
        fs.failWriteContaining = "reviews.json"
        if case .success = editCoord.executeMerge(trips: [s1, s2]) {
            XCTFail("Merge must fail when reviews.json write fails")
        }
        XCTAssertEqual(Set(recorder.loadAll().map(\.id)), Set(["F1", "F2"]))
        XCTAssertEqual(reviewStore.reviews(forTripId: "F1").count, 1)
        fs.failWriteContaining = nil

        // 3. Normal merge succeeds, then undo fails on delete -> backup preserved, recovery heals
        guard case .success(let merged) = editCoord.executeMerge(trips: [s1, s2]) else {
            return XCTFail("Merge should succeed once fault cleared")
        }
        fs.failWriteContaining = "\(merged.mergedTrip.id).deleted"
        if case .success = editCoord.undoEdit(editId: merged.editId) {
            XCTFail("Undo must fail when deleting merged trip fails")
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: editCoord.backupsRootURL.appendingPathComponent(merged.editId).path))

        fs.failWriteContaining = nil
        let healed = editCoord.recoverInterruptedTransactions()
        XCTAssertEqual(healed.completedRevertingCount, 1)
        XCTAssertTrue(healed.errors.isEmpty)
        XCTAssertEqual(recorder.loadAll().count, 2)
        XCTAssertFalse(FileManager.default.fileExists(atPath: editCoord.backupsRootURL.appendingPathComponent(merged.editId).path))
    }

    // MARK: - 3. Arrival SOC Prediction Review & Throttling Tests

    func testArrivalReviewInitialSnapshotImmutableAndExclusionReasons() throws {
        let dir = try makeTempDir("arrival_review")
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = NavigationArrivalReviewStore(baseDirectory: dir)
        let coord = NavigationArrivalReviewCoordinator(store: store)
        let bmsInput = LiveBatteryEnergyInput(
            isDemoOrPreview: false, bmsConnected: true, bmsIsFresh: true,
            bmsSocPercent: 85, bmsRemainingAh: 51.0, bmsDesignAh: 60.0, bmsNominalVoltageV: 72.0, activeDeviceUUID: "BMS-99"
        )

        coord.beginNavigation(
            navSessionId: "nav-1", rideSessionId: "ride-1", destinationName: "陆家嘴",
            plannedRouteDistanceKm: 10.0, currentRideDistanceKm: 0.0, currentConsumedWh: 0.0, currentRegenWh: 0.0,
            vehicleSnapshotName: "E300P", batteryDeviceUUID: "BMS-99", batterySnapshotLabel: "72V60Ah",
            batteryCapacityAh: 60.0, batteryNominalVoltageV: 72.0, isDemoMode: false, now: 1000.0
        )

        coord.observePredictionAndTelemetry(
            navSessionId: "nav-1",
            prediction: makePrediction(depSoc: 85.0, arrSoc: 65.0, lowSoc: 60.0, highSoc: 70.0, remKm: 10.0, estWh: 300.0),
            batteryInput: bmsInput, currentRideDistanceKm: 0.05, currentSpeedKmh: 20.0, bmsConnected: true, isDemoMode: false, now: 1005.0
        )

        coord.observePredictionAndTelemetry(
            navSessionId: "nav-1",
            prediction: makePrediction(depSoc: 70.0, arrSoc: 68.0, lowSoc: 66.0, highSoc: 70.0, remKm: 0.8, estWh: 25.0),
            batteryInput: bmsInput, currentRideDistanceKm: 9.2, currentSpeedKmh: 30.0, bmsConnected: true, isDemoMode: false, now: 1600.0
        )

        let arrivalInput = LiveBatteryEnergyInput(
            isDemoOrPreview: false, bmsConnected: true, bmsIsFresh: true,
            bmsSocPercent: 67, bmsRemainingAh: 40.2, bmsDesignAh: 60.0, bmsNominalVoltageV: 72.0, activeDeviceUUID: "BMS-99"
        )
        let rec1 = try XCTUnwrap(coord.completeArrival(
            navSessionId: "nav-1", batteryInput: arrivalInput,
            currentRideDistanceKm: 10.2, currentConsumedWh: 310.0, currentRegenWh: 20.0, now: 1700.0
        ))

        XCTAssertEqual(rec1.initialSnapshot.predictedArrivalSocPercent, 65.0, accuracy: 0.01)
        XCTAssertEqual(rec1.outcome.dynamicLastPredictedArrivalSocPercent ?? -1, 68.0, accuracy: 0.01)
        XCTAssertTrue(rec1.outcome.isComparable)
        XCTAssertEqual(rec1.outcome.errorPercentagePoints ?? -99, 2.0, accuracy: 0.05)
        XCTAssertEqual(rec1.outcome.withinPredictedRange, true)

        // Rerouted second navigation in same ride
        coord.beginNavigation(
            navSessionId: "nav-2", rideSessionId: "ride-1", destinationName: "静安寺",
            plannedRouteDistanceKm: 8.0, currentRideDistanceKm: 10.2, currentConsumedWh: 310.0, currentRegenWh: 20.0,
            vehicleSnapshotName: "E300P", batteryDeviceUUID: "BMS-99", batterySnapshotLabel: "72V60Ah",
            batteryCapacityAh: 60.0, batteryNominalVoltageV: 72.0, isDemoMode: false, now: 1800.0
        )
        coord.observePredictionAndTelemetry(
            navSessionId: "nav-2",
            prediction: makePrediction(depSoc: 67.0, arrSoc: 50.0, lowSoc: 46.0, highSoc: 54.0, remKm: 8.0, estWh: 240.0),
            batteryInput: arrivalInput, currentRideDistanceKm: 10.25, currentSpeedKmh: 25.0, bmsConnected: true, isDemoMode: false, now: 1805.0
        )
        coord.markRerouted(navSessionId: "nav-2", now: 1900.0)
        let rec2 = try XCTUnwrap(coord.completeArrival(
            navSessionId: "nav-2", batteryInput: arrivalInput,
            currentRideDistanceKm: 19.0, currentConsumedWh: 580.0, currentRegenWh: 40.0, now: 2400.0
        ))
        XCTAssertFalse(rec2.outcome.isComparable)
        XCTAssertTrue(rec2.outcome.invalidationReasons.contains(.rerouted))

        store.bindRideSession("ride-1", toTripId: "ride-1")
        XCTAssertEqual(store.reviews(forTripId: "ride-1").count, 2)

        let stats = NavigationArrivalReviewAnalyzer.summarize(
            records: store.loadAll(), activeTripIds: ["ride-1"],
            vehicleFilter: "E300P", batteryKeyFilter: "uuid:BMS-99"
        )
        XCTAssertEqual(stats.all.validSampleCount, 1)
        XCTAssertEqual(stats.totalExcludedCount, 1)
    }

    func testLongNavigationDiskWriteThrottlingP2() throws {
        let dir = try makeTempDir("nav_throttle")
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = NavigationArrivalReviewStore(baseDirectory: dir)
        let coord = NavigationArrivalReviewCoordinator(store: store)
        let bms = LiveBatteryEnergyInput(
            isDemoOrPreview: false, bmsConnected: true, bmsIsFresh: true,
            bmsSocPercent: 85, bmsRemainingAh: 51.0, bmsDesignAh: 60.0, bmsNominalVoltageV: 72.0, activeDeviceUUID: "BMS-T"
        )
        coord.beginNavigation(
            navSessionId: "nav-long", rideSessionId: "ride-long", destinationName: "长途",
            plannedRouteDistanceKm: 20.0, currentRideDistanceKm: 0, currentConsumedWh: 0, currentRegenWh: 0,
            vehicleSnapshotName: "E300P", batteryDeviceUUID: "BMS-T", batterySnapshotLabel: "72V60Ah",
            batteryCapacityAh: 60, batteryNominalVoltageV: 72, isDemoMode: false, now: 1000.0
        )
        for sec in 1...600 {
            coord.observePredictionAndTelemetry(
                navSessionId: "nav-long",
                prediction: makePrediction(depSoc: 85, arrSoc: 55, lowSoc: 50, highSoc: 60, remKm: max(0.5, 20.0 - Double(sec) * 0.03), estWh: 600),
                batteryInput: bms,
                currentRideDistanceKm: Double(sec) * 0.03,
                currentSpeedKmh: 30.0,
                bmsConnected: true,
                isDemoMode: false,
                now: 1000.0 + Double(sec)
            )
        }
        let writesBeforeReroute = store.activeSessionWriteCount
        XCTAssertLessThanOrEqual(writesBeforeReroute, 25)
        coord.markRerouted(navSessionId: "nav-long", now: 1601.0)
        XCTAssertEqual(store.activeSessionWriteCount, writesBeforeReroute + 1)
    }
}
