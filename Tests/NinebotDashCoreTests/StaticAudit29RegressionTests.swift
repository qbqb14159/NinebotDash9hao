// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

import Foundation
import XCTest
@testable import NinebotDashCore

final class StaticAudit29RegressionTests: XCTestCase {

    // MARK: - 03 & 04: RideTrackCorrection segment start preservation & sub-3m cumulative freeze detection

    func test03_displayPointsPreservesSegmentStartCoordinate() {
        let pts = [
            TripTrackPoint(timestamp: 0, latitude: 30.0000, longitude: 120.0000, speedKmh: 36, horizontalAccuracyMeters: 5),
            TripTrackPoint(timestamp: 1, latitude: 30.0001, longitude: 120.0000, speedKmh: 36, horizontalAccuracyMeters: 5),
            TripTrackPoint(timestamp: 20, latitude: 30.0100, longitude: 120.0100, speedKmh: 36, horizontalAccuracyMeters: 5),
            TripTrackPoint(timestamp: 21, latitude: 30.0101, longitude: 120.0100, speedKmh: 36, horizontalAccuracyMeters: 5),
        ]
        let segs = [
            TripSegmentDescriptor(id: "s1", startedAt: 0, endedAt: 1, pointStartIndex: 0, pointCount: 2, distanceKm: 0.01, movingDurationSec: 1),
            TripSegmentDescriptor(id: "s2", startedAt: 20, endedAt: 21, pointStartIndex: 2, pointCount: 2, distanceKm: 0.01, movingDurationSec: 1),
        ]
        let display = RideTrackCorrection.displayPoints(pts, segments: segs)
        XCTAssertTrue(display[2].hasValidCoordinate)
        XCTAssertEqual(display[2].latitude, 30.0100, accuracy: 1e-7)
        XCTAssertEqual(display[2].longitude, 120.0100, accuracy: 1e-7)
    }

    func test04_highRateFreezeDetectedAndLowSpeedNotFalselyKilled() {
        // 5 Hz at 36 km/h (2.0 m/step < 3 m): frozen for 10 steps (20 m) must be caught
        var highRateFrozen: [TripTrackPoint] = []
        for i in 0..<10 {
            highRateFrozen.append(
                TripTrackPoint(timestamp: Double(i) * 0.2, latitude: 30.0, longitude: 120.0, speedKmh: 36.0, horizontalAccuracyMeters: 5)
            )
        }
        let correctedFrozen = RideTrackCorrection.displayPoints(highRateFrozen)
        XCTAssertTrue(correctedFrozen[2...].contains { !$0.hasValidCoordinate }, "5Hz sub-3m freeze must be detected")

        // Low speed 5 km/h (1.39 m/s) with 2s static-nav quantization then 4.2 m move must NOT be killed
        let lowSpeed = [
            TripTrackPoint(timestamp: 0, latitude: 30.0, longitude: 120.0, speedKmh: 5.0, horizontalAccuracyMeters: 8),
            TripTrackPoint(timestamp: 1, latitude: 30.0, longitude: 120.0, speedKmh: 5.0, horizontalAccuracyMeters: 8),
            TripTrackPoint(timestamp: 2, latitude: 30.0, longitude: 120.0, speedKmh: 5.0, horizontalAccuracyMeters: 8),
            TripTrackPoint(timestamp: 3, latitude: 30.0 + 4.2 / 111_195.0, longitude: 120.0, speedKmh: 5.0, horizontalAccuracyMeters: 8),
        ]
        let correctedLow = RideTrackCorrection.displayPoints(lowSpeed)
        XCTAssertTrue(correctedLow.allSatisfy(\.hasValidCoordinate), "Normal low-speed track must not be falsely killed")
    }

    // MARK: - 05, 06, 16: CSV timestamp_iso/timestamp_unix, missing speed sentinel, deterministic CSV ID

    func test05_06_16_csvRecognizesExportedHeadersHardcodedGoldenIdsAndLegacyCompat() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("Audit0506_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = TripRecorderStore(storageDirectory: dir, minimumDistanceKm: 0.01)

        // Single-segment CSV with HALF_EVEN rounding boundaries (10.25->10.2, 10.35->10.4, .0625->.062) & missing speed
        let csv1 = """
        timestamp_iso,timestamp_unix,latitude,longitude,altitude_m,speed_kmh
        2026-06-01T08:00:00Z,1780300800.0625,31.23000,121.47000,10.25,
        2026-06-01T08:00:01Z,1780300801.0000,31.23010,121.47000,10.35,
        2026-06-01T08:00:02Z,1780300802.0000,31.23020,121.47000,11.00,
        """
        let report1 = BackupRestorePreviewEngine.inspectBackup(
            data: Data(csv1.utf8),
            fileName: "self_export.csv",
            against: store
        )
        XCTAssertEqual(report1.detectedFormat, "csv")
        XCTAssertEqual(report1.newItems.count, 1)
        let trip1 = try XCTUnwrap(report1.newItems.first?.trip)
        XCTAssertEqual(trip1.trackPoints.count, 3)
        XCTAssertTrue(trip1.trackPoints.allSatisfy { !$0.hasValidSpeed })
        // Hardcoded cross-platform golden ID (verified independently in Python & Android)
        XCTAssertEqual(trip1.id, "csv-2895420b402efe56")

        // Passing into RideTrackCorrection must NOT freeze all points to point[0]
        let corrected = RideTrackCorrection.displayPoints(trip1.trackPoints)
        XCTAssertNotEqual(corrected[0].latitude, corrected[2].latitude)

        // Multi-segment CSV with rounding boundaries -> hardcoded cross-platform golden ID
        let csv2 = """
        segment_index,timestamp_unix,latitude,longitude,altitude_m,speed_kmh
        0,1780300800,31.23000,121.47000,10.25,20.0
        0,1780300801,31.23010,121.47000,10.35,21.0
        1,1780300900,31.24000,121.48000,12.50,22.0
        1,1780300901,31.24010,121.48000,12.75,23.0
        """
        let report2 = BackupRestorePreviewEngine.inspectBackup(
            data: Data(csv2.utf8),
            fileName: "multi_seg.csv",
            against: store
        )
        let trip2 = try XCTUnwrap(report2.newItems.first?.trip)
        XCTAssertEqual(trip2.segments?.count, 2)
        XCTAssertEqual(trip2.id, "csv-afe9e64a1dbe93ff")

        // Legacy iOS CSV ID compatibility: same trajectory under old v1-GPX-based CSV ID is deduped,
        // while a different route with the same first coord/start/end/count is NOT swallowed!
        let legacyGpxId = try XCTUnwrap(GPXDeterministicFingerprint.legacyV1SessionId(from: trip1.trackPoints))
        let legacyCsvId = "csv-\(GPXDeterministicFingerprint.fnv1a64Hex("\(legacyGpxId)|1"))"
        _ = try store.save(GPXDeterministicFingerprint.replacingTripId(trip1, with: legacyCsvId), bypassMinimumDistance: true)

        let reimportSame = BackupRestorePreviewEngine.inspectBackup(data: Data(csv1.utf8), fileName: "same.csv", against: store)
        XCTAssertEqual(reimportSame.exactDuplicateItems.count, 1)
        XCTAssertEqual(reimportSame.newItems.count, 0)

        let diffRouteSameLegacyKey = """
        timestamp_iso,timestamp_unix,latitude,longitude,altitude_m,speed_kmh
        2026-06-01T08:00:00Z,1780300800.0625,31.23000,121.47000,10.25,
        2026-06-01T08:00:01Z,1780300801.0000,31.25000,121.49000,10.35,
        2026-06-01T08:00:02Z,1780300802.0000,31.26000,121.50000,11.00,
        """
        let importDiff = BackupRestorePreviewEngine.inspectBackup(data: Data(diffRouteSameLegacyKey.utf8), fileName: "diff.csv", against: store)
        XCTAssertEqual(importDiff.newItems.count, 1)
        XCTAssertEqual(importDiff.exactDuplicateItems.count, 0)
    }

    // MARK: - 07, 08, 18, 19: BMS freshness groups, JK02 split header, TianPower unknown cmd

    func test07_19_tianPowerFieldFreshnessAndUnknownCmdRejected() {
        let driver = TianPowerBMSDriver()
        var tel = BMSTelemetry()
        // 0x83 status frame at t=10
        var f83 = [UInt8](repeating: 0, count: 20)
        f83[0] = 0x55; f83[2] = 0x83; f83[19] = 0xAA
        f83[3] = 0x00; f83[4] = 80 // SOC 80%
        f83[5] = 0x1C; f83[6] = 0x20 // 72.00V
        f83[13] = 0xFC; f83[14] = 0x18 // -10.00A
        let r83 = driver.ingestNotification(Data(f83), into: &tel, now: Date(timeIntervalSince1970: 100), uptime: 10.0)
        XCTAssertEqual(r83.validFrames, 1)
        XCTAssertEqual(tel.effectivePowerUpdatedUptime, 10.0)
        XCTAssertEqual(tel.effectiveSocUpdatedUptime, 10.0)
        XCTAssertNil(tel.effectiveRemainingCapacityUpdatedUptime)

        // 0x84 capacity frame at t=25 must NOT refresh 0x83 power/SOC uptimes
        var f84 = [UInt8](repeating: 0, count: 20)
        f84[0] = 0x55; f84[2] = 0x84; f84[19] = 0xAA
        f84[3] = 20; f84[5] = 0x0B; f84[6] = 0xB8; f84[7] = 0x09; f84[8] = 0xC4 // 30Ah design, 25Ah rem
        let r84 = driver.ingestNotification(Data(f84), into: &tel, now: Date(timeIntervalSince1970: 115), uptime: 25.0)
        XCTAssertEqual(r84.validFrames, 1)
        XCTAssertEqual(tel.effectivePowerUpdatedUptime, 10.0)
        XCTAssertEqual(tel.effectiveSocUpdatedUptime, 10.0)
        XCTAssertEqual(tel.effectiveRemainingCapacityUpdatedUptime, 25.0)

        // Reverse: another 0x83 at t=40 must NOT refresh 0x84 remainingCapacityUpdatedUptime
        _ = driver.ingestNotification(Data(f83), into: &tel, now: Date(timeIntervalSince1970: 130), uptime: 40.0)
        XCTAssertEqual(tel.effectivePowerUpdatedUptime, 40.0)
        XCTAssertEqual(tel.effectiveSocUpdatedUptime, 40.0)
        XCTAssertEqual(tel.effectiveRemainingCapacityUpdatedUptime, 25.0)

        // 19: Unknown cmd (0x99) must NOT increment validFrames
        var unknown = [UInt8](repeating: 0, count: 20)
        unknown[0] = 0x55; unknown[2] = 0x99; unknown[19] = 0xAA
        let rUnk = driver.ingestNotification(Data(unknown), into: &tel, now: Date(timeIntervalSince1970: 140), uptime: 50.0)
        XCTAssertEqual(rUnk.validFrames, 0)
        XCTAssertEqual(rUnk.droppedBytes, 20)
    }

    func test08_jbd04DoesNotRefreshStale03Group() {
        let driver = JBDBMSDriver()
        var tel = BMSTelemetry()

        func makeJBDFrame(cmd: UInt8, payload: [UInt8]) -> Data {
            let body: [UInt8] = [0x00, UInt8(payload.count)] + payload
            let crc = BMSChecksum.jbdChecksum(body[...])
            var frame: [UInt8] = [0xDD, cmd] + body
            frame.append(UInt8((crc >> 8) & 0xFF))
            frame.append(UInt8(crc & 0xFF))
            frame.append(0x77)
            return Data(frame)
        }

        var basicPayload = [UInt8](repeating: 0, count: 23)
        basicPayload[0] = 0x1C; basicPayload[1] = 0x20 // 72.00V
        basicPayload[2] = 0xFC; basicPayload[3] = 0x18 // -10.00A
        basicPayload[4] = 0x09; basicPayload[5] = 0xC4 // 25.00Ah
        basicPayload[6] = 0x0B; basicPayload[7] = 0xB8 // 30.00Ah
        basicPayload[19] = 85 // SOC 85%
        basicPayload[21] = 20 // 20 cells

        let r03 = driver.ingestNotification(makeJBDFrame(cmd: 0x03, payload: basicPayload), into: &tel, now: Date(timeIntervalSince1970: 100), uptime: 10.0)
        XCTAssertEqual(r03.validFrames, 1)
        XCTAssertEqual(tel.effectivePowerUpdatedUptime, 10.0)
        XCTAssertEqual(tel.effectiveSocUpdatedUptime, 10.0)
        XCTAssertEqual(tel.effectiveRemainingCapacityUpdatedUptime, 10.0)

        let cellPayload: [UInt8] = [0x0E, 0x10, 0x0E, 0x24] // 3.600V, 3.620V
        let r04 = driver.ingestNotification(makeJBDFrame(cmd: 0x04, payload: cellPayload), into: &tel, now: Date(timeIntervalSince1970: 120), uptime: 30.0)
        XCTAssertEqual(r04.validFrames, 1)
        XCTAssertEqual(tel.cellDeltaSampleTimestamp, 120.0)
        XCTAssertEqual(tel.effectivePowerUpdatedUptime, 10.0)
        XCTAssertEqual(tel.effectiveSocUpdatedUptime, 10.0)
        XCTAssertEqual(tel.effectiveRemainingCapacityUpdatedUptime, 10.0)
    }

    func test18_jk02HeaderSplitAcrossNotifications1To3Bytes() {
        // Build a valid 300-byte JK02 Frame 0x03 (Device Info)
        var frame = [UInt8](repeating: 0, count: 300)
        frame[0] = 0x55; frame[1] = 0xAA; frame[2] = 0xEB; frame[3] = 0x90
        frame[4] = 0x03
        let model = Array("JK-B2A24S".utf8)
        for (i, b) in model.enumerated() { frame[6 + i] = b }
        let sw = Array("11.28".utf8)
        for (i, b) in sw.enumerated() { frame[30 + i] = b }
        frame[299] = BMSChecksum.sum8(frame[0..<299])

        for splitAt in 1...3 {
            let driver = JikongBMSDriver()
            var tel = BMSTelemetry()
            let r1 = driver.ingestNotification(Data(frame[0..<splitAt]), into: &tel, now: Date(), uptime: 1.0)
            XCTAssertEqual(r1.validFrames, 0)
            let r2 = driver.ingestNotification(Data(frame[splitAt..<300]), into: &tel, now: Date(), uptime: 1.1)
            XCTAssertEqual(r2.validFrames, 1, "Failed to decode JK02 frame split at \(splitAt) byte(s)")
            XCTAssertEqual(tel.detectedKind, .jikong)
        }
    }

    // MARK: - 09, 10, 11, 12: Maintenance range, FluxHostBindings Int safety, FluxCompiler dup field, HotThemeStore rollback

    func test09_maintenanceReminderSanitizesOutOfRangeIncludingPersistedJSON() throws {
        let huge = RideMaintenanceReminder(title: "Test", intervalKm: 1e25)
        XCTAssertLessThanOrEqual(huge.intervalKm, RideMaintenanceReminder.maxIntervalKm)

        let rawJSON = #"{"id":"m1","title":"Old","intervalKm":1e30,"lastServiceOdometerKm":1e30,"notes":""}"#
        let decoded = try JSONDecoder().decode(RideMaintenanceReminder.self, from: Data(rawJSON.utf8))
        XCTAssertLessThanOrEqual(decoded.intervalKm, RideMaintenanceReminder.maxIntervalKm)
        XCTAssertGreaterThanOrEqual(decoded.intervalKm, RideMaintenanceReminder.minIntervalKm)
    }

    func test10_fluxHostBindingsSafeIntThrowsInsteadOfCrashing() {
        XCTAssertThrowsError(try FluxValue.double(.nan).asInt(line: 1))
        XCTAssertThrowsError(try FluxValue.double(.infinity).asInt(line: 1))
        XCTAssertThrowsError(try FluxValue.double(1e30).asInt(line: 1))
        XCTAssertEqual(try FluxValue.double(42.9).asInt(line: 1), 42)
        for fn in [FluxHostFunc.roundInt, .ceilInt, .floorInt, .toInt] {
            for value in [Double.nan, .infinity, -.infinity, 1e30] {
                XCTAssertThrowsError(try FluxHostBindings.evalHostFunc(fn, args: [.double(value)], line: 1))
            }
        }
    }

    func test11_fluxCompilerRejectsDuplicateStructFieldWithoutCrashing() {
        let src = """
        struct BadStruct {
            let x: Double
            let x: Double
            var y: Double { x }
        }
        func drawBad(canvas: DashCanvas, powerFX: PowerFXState, reactiveFX: ReactiveThemeState, s: TelemetrySnapshot) {}
        """
        XCTAssertThrowsError(try FluxCompiler.compile(source: src, entryName: "drawBad"))
    }

    func test12_hotThemeStoreTransactionalSafetyAndStartupRecovery() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("HotStore12_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
            try? FileManager.default.removeItem(at: dir)
        }
        let store = HotThemeStore(baseDirectory: dir)
        let sameSwift = "func drawDemo(canvas: DashCanvas, powerFX: PowerFXState, reactiveFX: ReactiveThemeState, s: TelemetrySnapshot) {}\n"
        let manifest1 = #"{"schemaVersion":1,"id":"rollback_demo","version":"1.0.0","name":"V1","entryFile":"Demo.swift","entry":"drawDemo","assets":["assets/badge.png"]}"#
        let manifest2 = #"{"schemaVersion":1,"id":"rollback_demo","version":"2.0.0","name":"V2","entryFile":"Demo.swift","entry":"drawDemo","assets":["assets/badge.png"]}"#
        func makePNG(_ w: UInt8) -> Data {
            Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
                  0, 0, 0, w, 0, 0, 0, 16, 8, 6, 0, 0, 0, 0, 0, 0, 0])
        }
        let assetV1 = makePNG(16)
        let assetV2 = makePNG(32)

        let rec1 = try store.installFromFileMap(
            ["theme.json": Data(manifest1.utf8), "Demo.swift": Data(sameSwift.utf8), "assets/badge.png": assetV1],
            sourceKind: .directory,
            ownerSlug: "tester"
        )
        XCTAssertEqual(rec1.manifest.version, "1.0.0")
        XCTAssertNotNil(rec1.installTxId)

        let targetURL = dir.appendingPathComponent(rec1.installId)
        let backupURL = store.backupDir(for: rec1.installId)

        // Legitimate sibling directory ending in `.bak` in baseDirectory must never be mistaken for a backup.
        let legitDotBak = dir.appendingPathComponent("legit_theme.bak", isDirectory: true)
        try FileManager.default.createDirectory(at: legitDotBak, withIntermediateDirectories: true)

        // 1. Staging write failure must NOT touch original targetDir
        store.faultBeforeStagingWrite = { throw CocoaError(.fileWriteOutOfSpace) }
        XCTAssertThrowsError(
            try store.installFromFileMap(
                ["theme.json": Data(manifest2.utf8), "Demo.swift": Data(sameSwift.utf8), "assets/badge.png": assetV2],
                sourceKind: .directory,
                ownerSlug: "tester"
            )
        )
        store.faultBeforeStagingWrite = nil
        XCTAssertTrue(String(decoding: try Data(contentsOf: targetURL.appendingPathComponent("theme.json")), as: UTF8.self).contains("1.0.0"))

        // 2. Backup move failure must abort without touching targetDir
        store.faultBeforeBackupMove = { throw CocoaError(.fileWriteNoPermission) }
        XCTAssertThrowsError(
            try store.installFromFileMap(
                ["theme.json": Data(manifest2.utf8), "Demo.swift": Data(sameSwift.utf8), "assets/badge.png": assetV2],
                sourceKind: .directory,
                ownerSlug: "tester"
            )
        )
        store.faultBeforeBackupMove = nil
        XCTAssertTrue(String(decoding: try Data(contentsOf: targetURL.appendingPathComponent("theme.json")), as: UTF8.self).contains("1.0.0"))

        // 3. Target move failure must atomically restore backupDir -> targetDir
        store.faultBeforeTargetMove = { throw CocoaError(.fileWriteUnknown) }
        XCTAssertThrowsError(
            try store.installFromFileMap(
                ["theme.json": Data(manifest2.utf8), "Demo.swift": Data(sameSwift.utf8), "assets/badge.png": assetV2],
                sourceKind: .directory,
                ownerSlug: "tester"
            )
        )
        store.faultBeforeTargetMove = nil
        XCTAssertEqual(store.installedTheme(for: rec1.installId)?.manifest.version, "1.0.0")
        XCTAssertEqual(try Data(contentsOf: targetURL.appendingPathComponent("assets/badge.png")), assetV1)

        // 4. Index write failure rolls back to V1
        store.faultBeforeIndexCommit = { throw CocoaError(.fileWriteOutOfSpace) }
        XCTAssertThrowsError(
            try store.installFromFileMap(
                ["theme.json": Data(manifest2.utf8), "Demo.swift": Data(sameSwift.utf8), "assets/badge.png": assetV2],
                sourceKind: .directory,
                ownerSlug: "tester"
            )
        )
        store.faultBeforeIndexCommit = nil
        XCTAssertEqual(store.installedTheme(for: rec1.installId)?.manifest.version, "1.0.0")
        XCTAssertEqual(try Data(contentsOf: targetURL.appendingPathComponent("assets/badge.png")), assetV1)

        // 5. Same-source (identical theme.swift) V1->V2 asset/manifest upgrade interrupted BEFORE index commit:
        //    startup recovery MUST roll back to V1 (must NOT be fooled by matching theme.swift SHA-256!).
        try FileManager.default.moveItem(at: targetURL, to: backupURL)
        try FileManager.default.createDirectory(at: targetURL.appendingPathComponent("assets"), withIntermediateDirectories: true)
        try Data("uncommitted-tx-2".utf8).write(to: targetURL.appendingPathComponent(".install_tx_id"))
        try Data(manifest2.utf8).write(to: targetURL.appendingPathComponent("theme.json"))
        try Data(sameSwift.utf8).write(to: targetURL.appendingPathComponent("theme.swift"))
        try assetV2.write(to: targetURL.appendingPathComponent("assets/badge.png"))

        let restartedUncommitted = HotThemeStore(baseDirectory: dir)
        XCTAssertEqual(restartedUncommitted.installedTheme(for: rec1.installId)?.manifest.version, "1.0.0")
        XCTAssertTrue(String(decoding: try Data(contentsOf: targetURL.appendingPathComponent("theme.json")), as: UTF8.self).contains("1.0.0"))
        XCTAssertEqual(try Data(contentsOf: targetURL.appendingPathComponent("assets/badge.png")), assetV1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: backupURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: legitDotBak.path))

        // 6. Same-source V1->V2 asset/manifest upgrade interrupted AFTER index commit (leftover backup in `.tx/backups/`):
        //    startup recovery MUST keep V2 and clean up old backup.
        let rec2 = try restartedUncommitted.installFromFileMap(
            ["theme.json": Data(manifest2.utf8), "Demo.swift": Data(sameSwift.utf8), "assets/badge.png": assetV2],
            sourceKind: .directory,
            ownerSlug: "tester"
        )
        XCTAssertEqual(rec2.manifest.version, "2.0.0")
        XCTAssertNotEqual(rec2.installTxId, rec1.installTxId)
        // Simulate leftover V1 backup directory remaining after index commit
        try FileManager.default.createDirectory(at: backupURL, withIntermediateDirectories: true)
        try Data(manifest1.utf8).write(to: backupURL.appendingPathComponent("theme.json"))

        let restartedCommitted = HotThemeStore(baseDirectory: dir)
        XCTAssertEqual(restartedCommitted.installedTheme(for: rec2.installId)?.manifest.version, "2.0.0")
        XCTAssertEqual(try Data(contentsOf: targetURL.appendingPathComponent("assets/badge.png")), assetV2)
        XCTAssertFalse(FileManager.default.fileExists(atPath: backupURL.path))
    }

    // MARK: - 13, 14, 15, 17: Multi-segment GPX round-trip, missing first time, missing ele/time ID, GPX route dedup + legacy compat

    func test13_14_15_17_gpxMultiSegmentTimeOrderAndLegacyCompat() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("AuditGPX_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = TripRecorderStore(storageDirectory: dir, minimumDistanceKm: 0.01)

        // 13: Multi-segment GPX import -> save -> re-export preserves 2 <trkseg>
        let multiSegGpx = """
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx version="1.1" creator="Test"><trk><name>Multi</name>
          <trkseg>
            <trkpt lat="31.23000" lon="121.47000"><ele>10.0</ele><time>2025-01-01T08:00:00Z</time></trkpt>
            <trkpt lat="31.23100" lon="121.47000"><ele>11.0</ele><time>2025-01-01T08:00:10Z</time></trkpt>
          </trkseg>
          <trkseg>
            <trkpt lat="31.24000" lon="121.48000"><ele>12.0</ele><time>2025-01-01T08:05:00Z</time></trkpt>
            <trkpt lat="31.24100" lon="121.48000"><ele>13.0</ele><time>2025-01-01T08:05:10Z</time></trkpt>
          </trkseg>
        </trk></gpx>
        """
        let rep13 = TripArchiveTransfer.importData(Data(multiSegGpx.utf8), fileName: "multi.gpx", into: store)
        XCTAssertEqual(rep13.importedCount, 1)
        let loaded13 = try XCTUnwrap(store.loadAll().first { $0.id == rep13.importedIds.first })
        XCTAssertEqual(loaded13.segments?.count, 2)
        let exported = TripExportFormatter.makeGPX(for: loaded13)
        XCTAssertEqual(exported.components(separatedBy: "<trkseg>").count - 1, 2)

        // 14: GPX with missing first <time> and historical subsequent <time> must stay monotonic (not reversed)
        let missingFirstTimeGpx = """
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx version="1.1" creator="Test"><trk><trkseg>
          <trkpt lat="31.23000" lon="121.47000"></trkpt>
          <trkpt lat="31.23100" lon="121.47000"><time>2025-01-01T08:00:10Z</time></trkpt>
          <trkpt lat="31.23200" lon="121.47000"><time>2025-01-01T08:00:20Z</time></trkpt>
        </trkseg></trk></gpx>
        """
        let rep14 = TripArchiveTransfer.importData(Data(missingFirstTimeGpx.utf8), fileName: "t0.gpx", into: store)
        XCTAssertEqual(rep14.importedCount, 1)
        let loaded14 = try XCTUnwrap(store.loadAll().first { $0.id == rep14.importedIds.first })
        XCTAssertLessThan(loaded14.trackPoints[0].timestamp, loaded14.trackPoints[1].timestamp)
        XCTAssertLessThan(loaded14.trackPoints[1].timestamp, loaded14.trackPoints[2].timestamp)

        // 15: Missing time & ele GPX matches exact canonical v2 string with empty ele field
        let id15 = GPXDeterministicFingerprint.sessionId(points: [
            (lat: 31.23, lon: 121.47, ele: nil, time: nil),
            (lat: 31.24, lon: 121.48, ele: nil, time: nil),
        ])
        let expected15 = "gpx-\(GPXDeterministicFingerprint.fnv1a64Hex("v2|n=2|31.23000,121.47000,,;31.24000,121.48000,,"))"
        XCTAssertEqual(id15, expected15)

        // 17: Two different all-timed routes with same first coord, start/end time, count are NOT falsely deduplicated,
        // while a legacy v1 record with the exact same trajectory IS recognized as duplicate!
        let routeA = """
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx version="1.1" creator="Test"><trk><trkseg>
          <trkpt lat="31.23000" lon="121.47000"><ele>10.0</ele><time>2025-02-01T08:00:00Z</time></trkpt>
          <trkpt lat="31.23500" lon="121.47500"><ele>10.0</ele><time>2025-02-01T08:01:00Z</time></trkpt>
          <trkpt lat="31.24000" lon="121.48000"><ele>10.0</ele><time>2025-02-01T08:02:00Z</time></trkpt>
        </trkseg></trk></gpx>
        """
        let routeB = """
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx version="1.1" creator="Test"><trk><trkseg>
          <trkpt lat="31.23000" lon="121.47000"><ele>10.0</ele><time>2025-02-01T08:00:00Z</time></trkpt>
          <trkpt lat="31.25000" lon="121.49000"><ele>10.0</ele><time>2025-02-01T08:01:00Z</time></trkpt>
          <trkpt lat="31.26000" lon="121.50000"><ele>10.0</ele><time>2025-02-01T08:02:00Z</time></trkpt>
        </trkseg></trk></gpx>
        """
        let rA = TripArchiveTransfer.importData(Data(routeA.utf8), fileName: "a.gpx", into: store)
        let rB = TripArchiveTransfer.importData(Data(routeB.utf8), fileName: "b.gpx", into: store)
        XCTAssertEqual(rA.importedCount, 1)
        XCTAssertEqual(rB.importedCount, 1)
        XCTAssertNotEqual(rA.importedIds.first, rB.importedIds.first)

        // Legacy v1 compatibility: save routeA under legacy v1 ID in a fresh store and re-import routeA -> skipped as duplicate!
        let legacyDir = FileManager.default.temporaryDirectory.appendingPathComponent("AuditGPXLegacy_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: legacyDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: legacyDir) }
        let legacyStore = TripRecorderStore(storageDirectory: legacyDir, minimumDistanceKm: 0.01)
        let importedA = try XCTUnwrap(store.loadAll().first { $0.id == rA.importedIds.first })
        let legacyV1Id = try XCTUnwrap(GPXDeterministicFingerprint.legacyV1SessionId(from: importedA.trackPoints))
        let legacyRecord = GPXDeterministicFingerprint.replacingTripId(importedA, with: legacyV1Id)
        _ = try legacyStore.save(legacyRecord, bypassMinimumDistance: true)

        let reimportA = TripArchiveTransfer.importData(Data(routeA.utf8), fileName: "a.gpx", into: legacyStore)
        XCTAssertEqual(reimportA.skippedDuplicateCount, 1)
        XCTAssertEqual(reimportA.importedCount, 0)
        // Meanwhile routeB (different trajectory, same legacy v1 ID!) MUST still import!
        let importBIntoLegacy = TripArchiveTransfer.importData(Data(routeB.utf8), fileName: "b.gpx", into: legacyStore)
        XCTAssertEqual(importBIntoLegacy.importedCount, 1)
    }

    // MARK: - 25: AppUpdateChecker custom.3 -> custom.4 and ambiguous channel guard

    func test25_appUpdateCheckerCustomRevisionOrderingAndChannelGuard() throws {
        let c3 = try XCTUnwrap(AppSemanticVersion.parse("v1.7.3-custom.3"))
        let c4 = try XCTUnwrap(AppSemanticVersion.parse("v1.7.3-custom.4"))
        let c10 = try XCTUnwrap(AppSemanticVersion.parse("v1.7.3-custom.10"))
        let base = try XCTUnwrap(AppSemanticVersion.parse("v1.7.3"))
        let next = try XCTUnwrap(AppSemanticVersion.parse("v1.7.4"))
        let beta = try XCTUnwrap(AppSemanticVersion.parse("v1.7.3-beta.5"))

        XCTAssertFalse(c3.isPrerelease)
        XCTAssertTrue(c3.isCustomRelease)
        XCTAssertEqual(c3.normalizedTag, "v1.7.3-custom.3")

        XCTAssertTrue(AppUpdateChecker.isNewer(remote: c4, thanCurrent: "1.7.3-custom.3"))
        XCTAssertTrue(AppUpdateChecker.isNewer(remote: c10, thanCurrent: "1.7.3-custom.4"))
        XCTAssertFalse(AppUpdateChecker.isNewer(remote: c3, thanCurrent: "1.7.3-custom.4"))
        XCTAssertFalse(AppUpdateChecker.isNewer(remote: base, thanCurrent: "1.7.3-custom.3"))
        XCTAssertFalse(AppUpdateChecker.isNewer(remote: beta, thanCurrent: "1.7.3-custom.3"))
        XCTAssertTrue(AppUpdateChecker.isNewer(remote: next, thanCurrent: "1.7.3-custom.3"))
        // Ambiguous channel: non-custom current must NOT guess against custom remote
        XCTAssertFalse(AppUpdateChecker.isNewer(remote: c4, thanCurrent: "1.7.3"))

        // Entry-point selection: injected CustomReleaseTag takes precedence when valid, falls back when blank/invalid
        let selectedCustom = AppUpdateChecker.resolveEffectiveCurrentVersion(
            customReleaseTag: " v1.7.3-custom.3 ",
            fallbackVersion: "1.7.3"
        )
        XCTAssertEqual(selectedCustom, "v1.7.3-custom.3")
        XCTAssertTrue(AppUpdateChecker.isNewer(remote: c4, thanCurrent: selectedCustom))
        XCTAssertFalse(AppUpdateChecker.isNewer(remote: base, thanCurrent: selectedCustom))

        let fallbackBlank = AppUpdateChecker.resolveEffectiveCurrentVersion(
            customReleaseTag: "   ",
            fallbackVersion: "1.7.3"
        )
        XCTAssertEqual(fallbackBlank, "1.7.3")
        XCTAssertFalse(AppUpdateChecker.isNewer(remote: c4, thanCurrent: fallbackBlank))
        XCTAssertTrue(AppUpdateChecker.isNewer(remote: next, thanCurrent: fallbackBlank))

        let fallbackInvalid = AppUpdateChecker.resolveEffectiveCurrentVersion(
            customReleaseTag: "not-a-tag",
            fallbackVersion: "1.7.3"
        )
        XCTAssertEqual(fallbackInvalid, "1.7.3")
    }
}
