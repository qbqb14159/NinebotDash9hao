// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

import Foundation
import XCTest
@testable import NinebotDashCore

final class TripV2SyncAndTransferTests: XCTestCase {

    private func makeTempDirectory(prefix: String = "TripV2Tests") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeSampleTrip(
        id: String = UUID().uuidString,
        startedAt: TimeInterval = 1_760_000_000,
        endedAt: TimeInterval = 1_760_000_600,
        distanceKm: Double = 4.25,
        note: String? = nil,
        updatedAt: TimeInterval? = nil,
        schemaVersion: Int = RecordedTrip.currentSchemaVersion
    ) -> RecordedTrip {
        let summary = CustomTripArchiveSummary(
            id: id,
            startedAt: startedAt,
            endedAt: endedAt,
            distanceKm: distanceKm,
            durationSec: endedAt - startedAt,
            maxSpeedKmh: 48.5,
            avgSpeedKmh: 25.5,
            peakPowerWatts: 1850,
            peakRegenWatts: 420,
            consumedWh: 112.0,
            regenWh: 14.0,
            avgWhPerKm: 23.06,
            maxCellDeltaMv: 28,
            maxCellTempC: 36.5,
            maxMosTempC: 44.0,
            archiveReason: "manual",
            movingDurationSec: 520.0,
            movingAvgSpeedKmh: 29.42,
            elevationGainMeters: 42.5,
            elevationLossMeters: 31.0,
            startSocPercent: 92,
            endSocPercent: 85,
            startVoltageV: 79.4,
            endVoltageV: 77.8,
            peakDischargeCurrentA: 24.5,
            peakChargeCurrentA: 6.2,
            minFrontTireBar: 2.35,
            minRearTireBar: 2.50,
            weatherText: "晴",
            ambientTempC: 22.0,
            bmsConsumedAhDelta: 1.45,
            note: note,
            updatedAt: updatedAt ?? endedAt
        )
        let points: [TripTrackPoint] = [
            TripTrackPoint(
                timestamp: startedAt,
                latitude: 31.2304,
                longitude: 121.4737,
                altitudeMeters: 12.0,
                speedKmh: 24.0,
                powerWatts: 780,
                cellDeltaMv: 18,
                voltageV: 79.4,
                currentA: 9.8,
                socPercent: 92,
                gearRaw: 2
            ),
            TripTrackPoint(
                timestamp: startedAt + 300,
                latitude: 31.2404,
                longitude: 121.4837,
                altitudeMeters: 38.0,
                speedKmh: 36.0,
                powerWatts: 1200,
                cellDeltaMv: 24,
                voltageV: 78.6,
                currentA: 15.2,
                socPercent: 88,
                gearRaw: 3
            ),
            TripTrackPoint(
                timestamp: endedAt,
                latitude: 31.2504,
                longitude: 121.4937,
                altitudeMeters: 20.0,
                speedKmh: 18.0,
                powerWatts: -280,
                cellDeltaMv: 28,
                voltageV: 77.8,
                currentA: -3.6,
                socPercent: 85,
                gearRaw: 2
            )
        ]
        return RecordedTrip(schemaVersion: schemaVersion, summary: summary, trackPoints: points)
    }

    // MARK: - 1. Schema v1 Backward Compatibility

    func testV1LegacyJSONDecodesCleanlyIntoV2RecordedTrip() throws {
        let v1JSON = """
        {
          "schemaVersion": 1,
          "summary": {
            "id": "legacy-v1-trip-001",
            "startedAt": 1750000000,
            "endedAt": 1750000900,
            "distanceKm": 5.4,
            "durationSec": 900,
            "maxSpeedKmh": 42.0,
            "avgSpeedKmh": 21.6,
            "peakPowerWatts": 1500,
            "peakRegenWatts": 300,
            "consumedWh": 135.0,
            "regenWh": 12.0,
            "avgWhPerKm": 22.8,
            "maxCellDeltaMv": 25,
            "maxCellTempC": 34.0,
            "maxMosTempC": 41.0,
            "archiveReason": "manual"
          },
          "trackPoints": [
            {
              "timestamp": 1750000010,
              "latitude": 31.2304,
              "longitude": 121.4737,
              "altitudeMeters": 10.0,
              "speedKmh": 25.0,
              "powerWatts": 650.0,
              "cellDeltaMv": 20
            }
          ]
        }
        """

        let data = Data(v1JSON.utf8)
        let decoded = try XCTUnwrap(TripRecorderStore.decodeValidTrip(from: data))
        XCTAssertEqual(decoded.schemaVersion, 1)
        XCTAssertEqual(decoded.id, "legacy-v1-trip-001")
        XCTAssertNil(decoded.summary.movingDurationSec)
        XCTAssertNil(decoded.summary.movingAvgSpeedKmh)
        XCTAssertNil(decoded.summary.elevationGainMeters)
        XCTAssertNil(decoded.summary.elevationLossMeters)
        XCTAssertNil(decoded.summary.startSocPercent)
        XCTAssertNil(decoded.summary.endSocPercent)
        XCTAssertNil(decoded.summary.startVoltageV)
        XCTAssertNil(decoded.summary.endVoltageV)
        XCTAssertNil(decoded.summary.peakDischargeCurrentA)
        XCTAssertNil(decoded.summary.peakChargeCurrentA)
        XCTAssertNil(decoded.summary.minFrontTireBar)
        XCTAssertNil(decoded.summary.minRearTireBar)
        XCTAssertNil(decoded.summary.weatherText)
        XCTAssertNil(decoded.summary.ambientTempC)
        XCTAssertNil(decoded.summary.bmsConsumedAhDelta)
        XCTAssertNil(decoded.summary.note)
        XCTAssertNil(decoded.summary.updatedAt)

        XCTAssertEqual(decoded.trackPoints.count, 1)
        XCTAssertNil(decoded.trackPoints[0].voltageV)
        XCTAssertNil(decoded.trackPoints[0].currentA)
        XCTAssertNil(decoded.trackPoints[0].socPercent)
        XCTAssertNil(decoded.trackPoints[0].gearRaw)
    }

    // MARK: - 2. Schema v2 Dimensions Collection, Round-Trip & Export Formatting

    func testV2SessionHubCollectsExtendedDimensionsAndRoundTripsJSON() throws {
        let hub = CustomRideSessionHub()
        let baseWall: TimeInterval = 1_761_000_000
        let baseUptime: TimeInterval = 1_000

        // Step 0: Initial BMS telemetry (SOC 90%, 78.0V, -20.0A discharging per BMSTelemetry sign convention, remaining 10.00Ah)
        var bms1 = BMSTelemetry()
        bms1.packVoltageVolts = 78.0
        bms1.currentAmps = -20.0
        bms1.socPercent = 90
        bms1.cellCount = 20
        bms1.cellVoltagesVolts = Array(repeating: 3.900, count: 20)
        bms1.remainingCapacityAh = 10.00
        bms1.refreshDerivedMetrics()
        hub.updateBMSTelemetry(bms1, connected: true, at: baseWall, monotonicUptime: baseUptime)

        // Feed initial sample (speed 36 km/h, alt 10m, tire 2.4 / 2.6, weather "多云" 21C)
        var snap = TelemetrySnapshot()
        snap.speedKmh = 36.0
        snap.altitudeMeters = 10.0
        snap.hasGPSFix = true
        snap.vehicleBatteryPercent = 90
        snap.vehicleBatteryVoltage = 78.0
        snap.tirePressure.isSamplePreview = false
        snap.tirePressure.frontPressureBar = 2.40
        snap.tirePressure.rearPressureBar = 2.60
        snap.weather.conditionText = "多云"
        snap.weather.temperatureC = 21.0

        _ = hub.ingestTelemetry(LiveRideTelemetryInput(
            snapshot: snap,
            monotonicUptimeSec: baseUptime,
            wallTimestampSec: baseWall,
            isStreaming: true,
            isLiveSession: true,
            gpsSpeedValid: true,
            gpsAgeSeconds: 0.2,
            coordinateSample: LiveTrackCoordinateSample(
                latitude: 31.2300,
                longitude: 121.4700,
                altitudeMeters: 10.0,
                fixUptimeSec: baseUptime
            )
        ))

        // Moving phase: 10 steps × 2.0s (dt <= maxIntegrationDtSec 5.0s) at 36 km/h -> 20s moving, 0.20 km (>= 0.10 km archive threshold)
        for step in 1...10 {
            let dtOffset = Double(step) * 2.0
            let uptime = baseUptime + dtOffset
            let wall = baseWall + dtOffset

            if step == 5 {
                // Small jitter (+0.8m < 1.5m hysteresis) must NOT add to elevationGain
                snap.altitudeMeters = 10.8
                snap.tirePressure.frontPressureBar = 2.30
            } else if step == 10 {
                // Climb to 25m (+15m gain from 10m anchor); BMS regen (+5.5A charging, SOC 88%, 77.2V, remaining 9.35Ah -> delta 0.65Ah)
                var bms2 = bms1
                bms2.packVoltageVolts = 77.2
                bms2.currentAmps = 5.5
                bms2.socPercent = 88
                bms2.remainingCapacityAh = 9.35
                bms2.refreshDerivedMetrics()
                hub.updateBMSTelemetry(bms2, connected: true, at: wall, monotonicUptime: uptime)

                snap.altitudeMeters = 25.0
                snap.vehicleBatteryPercent = 88
                snap.vehicleBatteryVoltage = 77.2
                snap.tirePressure.rearPressureBar = 2.45
            }

            _ = hub.ingestTelemetry(LiveRideTelemetryInput(
                snapshot: snap,
                monotonicUptimeSec: uptime,
                wallTimestampSec: wall,
                isStreaming: true,
                isLiveSession: true,
                gpsSpeedValid: true,
                gpsAgeSeconds: 0.2,
                coordinateSample: LiveTrackCoordinateSample(
                    latitude: 31.2300 + Double(step) * 0.0002,
                    longitude: 121.4700,
                    altitudeMeters: snap.altitudeMeters,
                    fixUptimeSec: uptime
                )
            ))
        }

        // Stationary phase: 5 steps × 2.0s at 0 km/h (descent to 20m -> -5m loss); movingDuration must stay 20s
        snap.speedKmh = 0.0
        for step in 11...15 {
            let dtOffset = Double(step) * 2.0
            let uptime = baseUptime + dtOffset
            let wall = baseWall + dtOffset
            if step == 15 {
                snap.altitudeMeters = 20.0
            }
            _ = hub.ingestTelemetry(LiveRideTelemetryInput(
                snapshot: snap,
                monotonicUptimeSec: uptime,
                wallTimestampSec: wall,
                isStreaming: true,
                isLiveSession: true,
                gpsSpeedValid: true,
                gpsAgeSeconds: 0.2,
                coordinateSample: LiveTrackCoordinateSample(
                    latitude: 31.2320,
                    longitude: 121.4700,
                    altitudeMeters: snap.altitudeMeters,
                    fixUptimeSec: uptime
                )
            ))
        }

        let archived = try XCTUnwrap(hub.finalizeAndArchiveRecordedTrip(at: baseWall + 30, reason: "manual"))
        let s = archived.summary
        XCTAssertEqual(archived.schemaVersion, RecordedTrip.currentSchemaVersion)
        XCTAssertEqual(s.movingDurationSec ?? -1, 20.0, accuracy: 0.5)
        XCTAssertNotNil(s.movingAvgSpeedKmh)
        XCTAssertEqual(s.elevationGainMeters ?? -1, 15.0, accuracy: 0.1)
        // Stationary phase (0 km/h) freezes elevation anchor so stationary baro/GPS drift never inflates climb/loss.
        XCTAssertEqual(s.elevationLossMeters ?? -1, 0.0, accuracy: 0.1)
        XCTAssertEqual(s.startSocPercent, 90)
        XCTAssertEqual(s.endSocPercent, 88)
        XCTAssertEqual(s.startVoltageV ?? 0, 78.0, accuracy: 0.05)
        XCTAssertEqual(s.endVoltageV ?? 0, 77.2, accuracy: 0.05)
        XCTAssertEqual(s.peakDischargeCurrentA ?? 0, 20.0, accuracy: 0.1)
        XCTAssertEqual(s.peakChargeCurrentA ?? 0, 5.5, accuracy: 0.1)
        XCTAssertEqual(s.minFrontTireBar ?? 0, 2.30, accuracy: 0.01)
        XCTAssertEqual(s.minRearTireBar ?? 0, 2.45, accuracy: 0.01)
        XCTAssertEqual(s.weatherText, "多云")
        XCTAssertEqual(s.ambientTempC ?? 0, 21.0, accuracy: 0.1)
        XCTAssertEqual(s.bmsConsumedAhDelta ?? 0, 0.65, accuracy: 0.01)

        // JSON round-trip & note update
        let withNote = archived.updatingNote("滨江夜骑测试", at: baseWall + 120)
        let encoded = try JSONEncoder().encode(withNote)
        let decoded = try XCTUnwrap(TripRecorderStore.decodeValidTrip(from: encoded))
        XCTAssertEqual(decoded, withNote)
        XCTAssertEqual(decoded.summary.note, "滨江夜骑测试")

        // Export backward compatibility (default 8-col CSV vs extended 12-col CSV & GPX extensions)
        let defaultCSV = TripExportFormatter.makeCSV(for: withNote)
        XCTAssertTrue(defaultCSV.hasPrefix("timestamp_iso,timestamp_unix,latitude,longitude,altitude_m,speed_kmh,power_w,cell_delta_mv\n"))
        let extendedCSV = TripExportFormatter.makeCSV(for: withNote, includeExtendedV2Columns: true)
        XCTAssertTrue(extendedCSV.hasPrefix("timestamp_iso,timestamp_unix,latitude,longitude,altitude_m,speed_kmh,power_w,cell_delta_mv,voltage_v,current_a,soc_pct,gear_raw\n"))
        let gpx = TripExportFormatter.makeGPX(for: withNote)
        XCTAssertTrue(gpx.contains("<nd:moving_duration_sec>"))
        XCTAssertTrue(gpx.contains("<nd:elevation_gain_m>"))
        XCTAssertTrue(gpx.contains("<nd:note>滨江夜骑测试</nd:note>"))
    }

    // MARK: - 3. TripFolderSyncEngine Bidirectional Sync & Conflict Resolution

    func testTripFolderSyncBidirectionalPushPullAndConflictResolution() throws {
        let localDir = try makeTempDirectory(prefix: "SyncLocal")
        let remoteDir = try makeTempDirectory(prefix: "SyncRemote")
        defer {
            try? FileManager.default.removeItem(at: localDir)
            try? FileManager.default.removeItem(at: remoteDir)
        }

        let localStore = TripRecorderStore(storageDirectory: localDir, minimumDistanceKm: 0.0)
        let tripLocalOnly = makeSampleTrip(id: "trip-local-only", startedAt: 1_760_001_000, endedAt: 1_760_001_600)
        let tripRemoteOnly = makeSampleTrip(id: "trip-remote-only", startedAt: 1_760_002_000, endedAt: 1_760_002_600)
        let tripConflictOld = makeSampleTrip(
            id: "trip-conflict",
            startedAt: 1_760_003_000,
            endedAt: 1_760_003_600,
            note: "旧备注",
            updatedAt: 1_760_004_000
        )
        let tripConflictNew = makeSampleTrip(
            id: "trip-conflict",
            startedAt: 1_760_003_000,
            endedAt: 1_760_003_600,
            note: "新备注-胜出",
            updatedAt: 1_760_005_000
        )

        _ = try localStore.save(tripLocalOnly, bypassMinimumDistance: true)
        _ = try localStore.save(tripConflictOld, bypassMinimumDistance: true)

        _ = try TripFolderSyncEngine.pushTrip(tripRemoteOnly, to: remoteDir)
        _ = try TripFolderSyncEngine.pushTrip(tripConflictNew, to: remoteDir)

        let report1 = TripFolderSyncEngine.syncNow(localStore: localStore, folderURL: remoteDir)
        XCTAssertEqual(report1.pushedCount, 1)
        XCTAssertEqual(report1.pulledCount, 1)
        XCTAssertEqual(report1.updatedLocalCount, 1)
        XCTAssertEqual(report1.failedCount, 0)

        let localAfter = Dictionary(uniqueKeysWithValues: localStore.loadAll().map { ($0.id, $0) })
        XCTAssertEqual(localAfter.count, 3)
        XCTAssertEqual(localAfter["trip-conflict"]?.summary.note, "新备注-胜出")
        XCTAssertTrue(FileManager.default.fileExists(atPath: TripFolderSyncEngine.remoteTripFileURL(for: "trip-local-only", in: remoteDir).path))

        // Second sync should be completely idempotent
        let report2 = TripFolderSyncEngine.syncNow(localStore: localStore, folderURL: remoteDir)
        XCTAssertEqual(report2.totalChangedCount, 0)
        XCTAssertEqual(report2.skippedCount, 3)
    }

    // MARK: - 4. Tombstone Anti-Resurrection & Corrupted File Isolation

    func testTripFolderSyncTombstonePreventsResurrectionAndIsolatesCorruption() throws {
        let localDir = try makeTempDirectory(prefix: "SyncTombLocal")
        let remoteDir = try makeTempDirectory(prefix: "SyncTombRemote")
        defer {
            try? FileManager.default.removeItem(at: localDir)
            try? FileManager.default.removeItem(at: remoteDir)
        }

        let localStore = TripRecorderStore(storageDirectory: localDir, minimumDistanceKm: 0.0)
        let tripToDelete = makeSampleTrip(id: "trip-tombstoned", startedAt: 1_760_010_000, endedAt: 1_760_010_600)
        let tripHealthy = makeSampleTrip(id: "trip-healthy", startedAt: 1_760_020_000, endedAt: 1_760_020_600)

        _ = try localStore.save(tripToDelete, bypassMinimumDistance: true)
        _ = try localStore.save(tripHealthy, bypassMinimumDistance: true)

        // Remote has a tombstone for `trip-tombstoned` (simulating deletion on another device)
        try TripFolderSyncEngine.pushDeletion(sessionId: "trip-tombstoned", to: remoteDir)
        // Remote also contains a corrupted JSON file
        let brokenURL = remoteDir.appendingPathComponent("trip_corrupted_999.json")
        try Data("{not valid json".utf8).write(to: brokenURL)

        let report = TripFolderSyncEngine.syncNow(localStore: localStore, folderURL: remoteDir)
        XCTAssertEqual(report.deletedLocalCount, 1)
        XCTAssertEqual(report.pushedCount, 1)
        XCTAssertEqual(report.failedCount, 1)
        XCTAssertEqual(report.errors.count, 1)

        // `trip-tombstoned` must be deleted locally and recorded strictly in per-scope SyncConfirmedDeletions
        // (NEVER polluting global local `Deleted/` so folder switches cannot contaminate other folders).
        XCTAssertEqual(localStore.loadAll().map(\.id), ["trip-healthy"])
        let scopeId = TripSyncOutboxStore.scopeId(for: remoteDir)
        let outbox = TripSyncOutboxStore(storageDirectory: localDir)
        XCTAssertTrue(try outbox.loadConfirmedDeletions(scopeId: scopeId).contains("trip-tombstoned"))
        XCTAssertFalse(TripFolderSyncEngine.readTombstones(in: localDir).contains("trip-tombstoned"))

        // Pushing a tombstoned trip must be rejected (no resurrection)
        let pushed = try TripFolderSyncEngine.pushTrip(tripToDelete, to: remoteDir)
        XCTAssertFalse(pushed)
    }

    // MARK: - 5. TripArchiveTransfer Single JSON, Bundle & Dedup

    func testTripArchiveTransferSingleTripAndBackupBundleRoundTripAndDedup() throws {
        let srcDir = try makeTempDirectory(prefix: "TransferSrc")
        let dstDir = try makeTempDirectory(prefix: "TransferDst")
        defer {
            try? FileManager.default.removeItem(at: srcDir)
            try? FileManager.default.removeItem(at: dstDir)
        }

        let srcStore = TripRecorderStore(storageDirectory: srcDir, minimumDistanceKm: 0.0)
        let dstStore = TripRecorderStore(storageDirectory: dstDir, minimumDistanceKm: 0.0)

        let t1 = makeSampleTrip(id: "bundle-trip-1", startedAt: 1_760_100_000, endedAt: 1_760_100_600, note: "通勤早班")
        let t2 = makeSampleTrip(id: "bundle-trip-2", startedAt: 1_760_200_000, endedAt: 1_760_200_600, note: "周末跑山")
        _ = try srcStore.save(t1, bypassMinimumDistance: true)
        _ = try srcStore.save(t2, bypassMinimumDistance: true)

        // Single trip JSON export + import
        let singleData = try TripArchiveTransfer.exportSingleTripJSON(t1)
        let singleReport = TripArchiveTransfer.importData(singleData, fileName: "t1.json", into: dstStore)
        XCTAssertEqual(singleReport.detectedFormat, "single_trip")
        XCTAssertEqual(singleReport.importedCount, 1)

        // Mark `bundle-trip-2` as tombstoned on destination
        try TripFolderSyncEngine.writeTombstone(sessionId: "bundle-trip-2", in: dstDir)

        // Full backup bundle export + import into destination:
        // t1 already exists (same freshness -> skippedDuplicate), t2 is tombstoned (-> skippedDeleted)
        let bundleData = try TripArchiveTransfer.exportBackupBundleJSON(from: srcStore)
        let bundleReport = TripArchiveTransfer.importData(bundleData, fileName: "backup.ndtrips.json", into: dstStore)
        XCTAssertEqual(bundleReport.detectedFormat, "backup_bundle")
        XCTAssertEqual(bundleReport.skippedDuplicateCount, 1)
        XCTAssertEqual(bundleReport.skippedDeletedCount, 1)
        XCTAssertEqual(bundleReport.importedCount, 0)

        // With allowOverwrite = true, tombstoned t2 is imported and t1 is updated
        let overwriteReport = TripArchiveTransfer.importData(
            bundleData,
            fileName: "backup.ndtrips.json",
            into: dstStore,
            allowOverwrite: true
        )
        XCTAssertEqual(overwriteReport.importedCount, 1)
        XCTAssertEqual(overwriteReport.updatedCount, 1)
        XCTAssertEqual(dstStore.loadAll().count, 2)
    }

    // MARK: - 6. External GPX 1.1 Import & Idempotency

    func testTripArchiveTransferExternalGPXImportAndIdempotency() throws {
        let dir = try makeTempDirectory(prefix: "GPXImport")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = TripRecorderStore(storageDirectory: dir, minimumDistanceKm: 0.0)

        let gpxXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx version="1.1" creator="ExternalTracker" xmlns="http://www.topografix.com/GPX/1/1">
          <metadata>
            <name>浦东滨江骑行</name>
          </metadata>
          <trk>
            <name>浦东滨江骑行</name>
            <trkseg>
              <trkpt lat="31.230000" lon="121.470000">
                <ele>10.0</ele>
                <time>2026-06-01T08:00:00Z</time>
              </trkpt>
              <trkpt lat="31.235000" lon="121.470000">
                <ele>22.0</ele>
                <time>2026-06-01T08:01:00Z</time>
              </trkpt>
              <trkpt lat="31.240000" lon="121.470000">
                <ele>16.0</ele>
                <time>2026-06-01T08:02:00Z</time>
              </trkpt>
            </trkseg>
          </trk>
        </gpx>
        """

        let data = Data(gpxXML.utf8)
        let first = TripArchiveTransfer.importData(data, fileName: "binjiang.gpx", into: store)
        XCTAssertEqual(first.detectedFormat, "gpx")
        XCTAssertEqual(first.importedCount, 1)
        XCTAssertEqual(first.failedCount, 0)

        let trips = store.loadAll()
        XCTAssertEqual(trips.count, 1)
        let imported = trips[0]
        XCTAssertEqual(imported.summary.archiveReason, "gpx_import")
        XCTAssertEqual(imported.trackPoints.count, 3)
        XCTAssertGreaterThan(imported.summary.distanceKm, 1.0)
        XCTAssertEqual(imported.summary.durationSec, 120.0, accuracy: 0.1)
        XCTAssertEqual(imported.summary.elevationGainMeters ?? 0, 12.0, accuracy: 0.1)
        XCTAssertEqual(imported.summary.elevationLossMeters ?? 0, 6.0, accuracy: 0.1)

        // Re-importing the exact same GPX must be idempotent
        let second = TripArchiveTransfer.importData(data, fileName: "binjiang.gpx", into: store)
        XCTAssertEqual(second.importedCount, 0)
        XCTAssertEqual(second.skippedDuplicateCount, 1)
    }
}
