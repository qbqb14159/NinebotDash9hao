// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

import Foundation
import XCTest
@testable import NinebotDashCore

/// Comprehensive regression test suite for Batch 2A (3 Core Modules):
/// 1. Auto Parking Location Memory (`ParkingLocationStore`, `ParkingLocationCaptureEngine`, `GeoCoordMath.gcj02ToWgs84`, `TripDraftCoordinator` hook)
/// 2. Custom Persistent Privacy Zones (`PrivacyZoneStore`, `RideSharePrivacyHelper`, `RidePeriodicReportEngine`, `TripExportFormatter`)
/// 3. Read-Only Backup Restore Preview & Transactional Restore (`BackupRestorePreviewEngine`, `ExtendedTripBackupBundle`)
final class NextBatchPhase2Tests: XCTestCase {

    override func setUp() {
        super.setUp()
        BackupRestoreSyncGate.shared.setStartupRecoveryBlocked(false, reason: nil)
    }

    override func tearDown() {
        BackupRestoreSyncGate.shared.setStartupRecoveryBlocked(false, reason: nil)
        super.tearDown()
    }

    // MARK: - Fault-Injecting File System & Helpers

    private final class FaultInjectingTripFileSystem: TripFileSystem, @unchecked Sendable {
        private let base = DefaultTripFileSystem()
        private let lock = NSLock()
        var failReadURLPredicate: ((URL) -> Error?)?
        var failWriteURLPredicate: ((URL) -> Error?)?
        var failRemoveURLPredicate: ((URL) -> Error?)?
        private(set) var writeCount: Int = 0
        private(set) var removeCount: Int = 0

        func createDirectory(at url: URL, fileProtection: Bool) throws {
            if let err = lock.withLock({ failWriteURLPredicate?(url) }) {
                throw err
            }
            try base.createDirectory(at: url, fileProtection: fileProtection)
        }

        func writeAtomic(_ data: Data, to url: URL, fileProtection: Bool) throws {
            lock.withLock { writeCount += 1 }
            if let err = lock.withLock({ failWriteURLPredicate?(url) }) {
                throw err
            }
            try base.writeAtomic(data, to: url, fileProtection: fileProtection)
        }

        func appendAndSync(_ data: Data, to url: URL, fileProtection: Bool) throws {
            lock.withLock { writeCount += 1 }
            if let err = lock.withLock({ failWriteURLPredicate?(url) }) {
                throw err
            }
            try base.appendAndSync(data, to: url, fileProtection: fileProtection)
        }

        func truncateFile(at url: URL, toLength length: UInt64) throws {
            try base.truncateFile(at: url, toLength: length)
        }

        func readData(from url: URL) throws -> Data {
            if let err = lock.withLock({ failReadURLPredicate?(url) }) {
                throw err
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
            lock.withLock { removeCount += 1 }
            if let err = lock.withLock({ failRemoveURLPredicate?(url) }) {
                throw err
            }
            try base.removeItem(at: url)
        }

        func moveItem(from src: URL, to dst: URL) throws {
            try base.moveItem(from: src, to: dst)
        }
    }

    private func makeTempDir(_ name: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("NinebotDashPhase2Tests_\(name)_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Creates a realistic linear eastbound WGS-84 trip near Shanghai (31.2300, 121.4700).
    /// Each step of `lonStepDeg = 0.0005` is ~47.6 m at lat 31.23°.
    private func makeLinearTrip(
        id: String,
        startTs: TimeInterval = 1_710_000_000,
        pointCount: Int = 50,
        stepSec: TimeInterval = 2.0,
        startLat: Double = 31.2300,
        startLon: Double = 121.4700,
        lonStepDeg: Double = 0.0005,
        speedKmh: Double = 36.0,
        note: String? = nil,
        updatedAt: TimeInterval? = nil,
        editLineage: TripEditLineage? = nil,
        horizontalAccuracyMeters: Double? = nil
    ) -> RecordedTrip {
        var pts: [TripTrackPoint] = []
        pts.reserveCapacity(pointCount)
        for i in 0..<pointCount {
            pts.append(TripTrackPoint(
                timestamp: startTs + Double(i) * stepSec,
                latitude: startLat,
                longitude: startLon + Double(i) * lonStepDeg,
                altitudeMeters: 12.0,
                speedKmh: speedKmh,
                powerWatts: 950.0,
                cellDeltaMv: 16,
                voltageV: 72.0,
                currentA: -13.2,
                socPercent: max(15, 85 - i / 5),
                gearRaw: 2,
                horizontalAccuracyMeters: horizontalAccuracyMeters
            ))
        }
        let rec = TripMetricsRecomputer.recompute(
            tripId: id,
            trackPoints: pts,
            segmentRanges: [(range: 0..<pts.count, sourceTripId: id, fallbackSummary: nil)],
            archiveReason: "manual",
            note: note,
            updatedAt: updatedAt ?? (pts.last?.timestamp ?? startTs)
        )
        return RecordedTrip(
            summary: rec.summary,
            trackPoints: pts,
            segments: rec.segments,
            editLineage: editLineage
        )
    }

    // MARK: - Module A: Auto Parking Location Memory Tests (1–8)

    func testParking01_AutoCaptureOnRideArchiveAndPowerOffPersistsAcrossRestart() throws {
        let dir = try makeTempDir("parking_01")
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = ParkingLocationStore(directoryURL: dir)
        let parkedAt: TimeInterval = 1_710_001_000
        let archiveCandidate = ParkingCaptureCandidate(
            vehicleKey: "E300P-Main",
            trigger: .rideArchived,
            parkedAt: parkedAt,
            tripDistanceMeters: 1200,
            tripDurationSec: 180,
            samples: [
                ParkingCaptureFixSample(latitudeWGS84: 31.2301, longitudeWGS84: 121.4701, timestamp: parkedAt - 5, horizontalAccuracyMeters: 12.0, speedKmh: 12.0),
                ParkingCaptureFixSample(latitudeWGS84: 31.2304, longitudeWGS84: 121.4737, timestamp: parkedAt - 1, horizontalAccuracyMeters: 8.5, speedKmh: 0.0)
            ]
        )

        let rec1 = try store.recordAutoParking(candidate: archiveCandidate).get()
        XCTAssertEqual(rec1.source, .rideArchiveConfirmed)
        XCTAssertEqual(rec1.latitudeWGS84, 31.2304, accuracy: 1e-6)
        XCTAssertEqual(rec1.longitudeWGS84, 121.4737, accuracy: 1e-6)
        XCTAssertFalse(rec1.isUncertainAccuracy)

        // Power-off trigger updates the same vehicle cleanly
        let powerOffAt = parkedAt + 600
        let powerOffCandidate = ParkingCaptureCandidate(
            vehicleKey: "e300p-main",
            trigger: .ignitionPowerOff,
            parkedAt: powerOffAt,
            samples: [
                ParkingCaptureFixSample(latitudeWGS84: 31.2350, longitudeWGS84: 121.4800, timestamp: powerOffAt - 2, horizontalAccuracyMeters: 10.0, speedKmh: 0.0)
            ]
        )
        let rec2 = try store.recordAutoParking(candidate: powerOffCandidate).get()
        XCTAssertEqual(rec2.source, .powerOffConfirmed)
        XCTAssertEqual(rec2.latitudeWGS84, 31.2350, accuracy: 1e-6)

        // Simulate app restart
        let restarted = ParkingLocationStore(directoryURL: dir)
        XCTAssertEqual(restarted.storageState, .healthy)
        let loaded = try XCTUnwrap(restarted.parkingLocation(forVehicleKey: "E300P-Main"))
        XCTAssertEqual(loaded, rec2)
    }

    func testParking02_RejectsUnreliableTriggersShortTripStalePoorAccuracyAndIndoorDrift() throws {
        let dir = try makeTempDir("parking_02")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ParkingLocationStore(directoryURL: dir)

        let baseTs: TimeInterval = 1_710_002_000
        let baseline = try store.setManualParkingLocation(
            vehicleKey: "bike-1",
            latitudeWGS84: 31.2200,
            longitudeWGS84: 121.4600,
            parkedAt: baseTs - 3600
        ).get()

        let goodSample = ParkingCaptureFixSample(latitudeWGS84: 31.2300, longitudeWGS84: 121.4700, timestamp: baseTs, horizontalAccuracyMeters: 10.0, speedKmh: 0.0)

        // Unreliable triggers must be rejected
        for trigger in [ParkingCaptureTrigger.temporaryDisconnect, .briefStop, .appBackgrounded] {
            let res = store.recordAutoParking(candidate: ParkingCaptureCandidate(
                vehicleKey: "bike-1", trigger: trigger, parkedAt: baseTs, samples: [goodSample]
            ))
            if case .failure(.captureRejected(.unreliableTrigger(let t))) = res {
                XCTAssertEqual(t, trigger)
            } else {
                XCTFail("Expected unreliableTrigger(\(trigger)), got \(res)")
            }
        }

        // Short trip rejected
        if case .failure(.captureRejected(.tripTooShort)) = store.recordAutoParking(candidate: ParkingCaptureCandidate(
            vehicleKey: "bike-1", trigger: .rideArchived, parkedAt: baseTs,
            tripDistanceMeters: 20, tripDurationSec: 5, samples: [goodSample]
        )) {
        } else {
            XCTFail("Expected .tripTooShort")
        }

        // Stale fix (> 120s old) rejected
        let staleSample = ParkingCaptureFixSample(latitudeWGS84: 31.2300, longitudeWGS84: 121.4700, timestamp: baseTs - 300, horizontalAccuracyMeters: 10.0)
        if case .failure(.captureRejected(.staleFix)) = store.recordAutoParking(candidate: ParkingCaptureCandidate(
            vehicleKey: "bike-1", trigger: .ignitionPowerOff, parkedAt: baseTs, samples: [staleSample]
        )) {
        } else {
            XCTFail("Expected .staleFix")
        }

        // Poor accuracy (> 65m) rejected
        let poorSample = ParkingCaptureFixSample(latitudeWGS84: 31.2300, longitudeWGS84: 121.4700, timestamp: baseTs - 1, horizontalAccuracyMeters: 95.0)
        if case .failure(.captureRejected(.poorAccuracy)) = store.recordAutoParking(candidate: ParkingCaptureCandidate(
            vehicleKey: "bike-1", trigger: .ignitionPowerOff, parkedAt: baseTs, samples: [poorSample]
        )) {
        } else {
            XCTFail("Expected .poorAccuracy")
        }

        // Pure stationary indoor drift burst (0 km/h teleporting +150m in 3s) -> rejected
        let driftOnly = [
            ParkingCaptureFixSample(latitudeWGS84: 31.2300, longitudeWGS84: 121.4700, timestamp: baseTs - 5, horizontalAccuracyMeters: 12.0, speedKmh: 0.0),
            ParkingCaptureFixSample(latitudeWGS84: 31.2315, longitudeWGS84: 121.4700, timestamp: baseTs - 2, horizontalAccuracyMeters: 30.0, speedKmh: 0.0)
        ]
        if case .failure(.captureRejected(.indoorDriftDetected)) = store.recordAutoParking(candidate: ParkingCaptureCandidate(
            vehicleKey: "bike-1", trigger: .ignitionPowerOff, parkedAt: baseTs, samples: driftOnly
        )) {
        } else {
            XCTFail("Expected .indoorDriftDetected")
        }

        // Existing valid parking location MUST remain untouched after all rejections
        XCTAssertEqual(store.parkingLocation(forVehicleKey: "bike-1"), baseline)

        // Outdoor moving fix followed by indoor stationary drift -> falls back to last reliable outdoor fix
        let mixedDrift = [
            ParkingCaptureFixSample(latitudeWGS84: 31.2300, longitudeWGS84: 121.4700, timestamp: baseTs - 8, horizontalAccuracyMeters: 10.0, speedKmh: 14.0),
            ParkingCaptureFixSample(latitudeWGS84: 31.2301, longitudeWGS84: 121.4701, timestamp: baseTs - 4, horizontalAccuracyMeters: 11.0, speedKmh: 0.5),
            ParkingCaptureFixSample(latitudeWGS84: 31.2318, longitudeWGS84: 121.4701, timestamp: baseTs - 1, horizontalAccuracyMeters: 28.0, speedKmh: 0.0)
        ]
        let picked = try store.recordAutoParking(candidate: ParkingCaptureCandidate(
            vehicleKey: "bike-1", trigger: .ignitionPowerOff, parkedAt: baseTs, samples: mixedDrift
        )).get()
        XCTAssertEqual(picked.latitudeWGS84, 31.2301, accuracy: 1e-6)
        XCTAssertEqual(picked.longitudeWGS84, 121.4701, accuracy: 1e-6)
    }

    func testParking03_UncertainAccuracyFlagBetweenThresholds() throws {
        let baseTs: TimeInterval = 1_710_003_000
        let settings = ParkingLocationSettings(maxAcceptableAccuracyMeters: 65.0, uncertaintyThresholdMeters: 35.0)

        let uncertain = try ParkingLocationCaptureEngine.evaluate(
            candidate: ParkingCaptureCandidate(
                trigger: .ignitionPowerOff,
                parkedAt: baseTs,
                samples: [ParkingCaptureFixSample(latitudeWGS84: 31.23, longitudeWGS84: 121.47, timestamp: baseTs - 2, horizontalAccuracyMeters: 48.0)]
            ),
            settings: settings
        ).get()
        XCTAssertTrue(uncertain.isUncertainAccuracy)

        let crisp = try ParkingLocationCaptureEngine.evaluate(
            candidate: ParkingCaptureCandidate(
                trigger: .ignitionPowerOff,
                parkedAt: baseTs,
                samples: [ParkingCaptureFixSample(latitudeWGS84: 31.23, longitudeWGS84: 121.47, timestamp: baseTs - 2, horizontalAccuracyMeters: 18.0)]
            ),
            settings: settings
        ).get()
        XCTAssertFalse(crisp.isUncertainAccuracy)
    }

    func testParking04_MultiVehicleIsolation() throws {
        let dir = try makeTempDir("parking_04")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ParkingLocationStore(directoryURL: dir)

        let rA = try store.setManualParkingLocation(vehicleKey: "Vehicle-A", latitudeWGS84: 31.2300, longitudeWGS84: 121.4700, parkedAt: 1000).get()
        let rB = try store.setManualParkingLocation(vehicleKey: "Vehicle-B", latitudeWGS84: 39.9042, longitudeWGS84: 116.4074, parkedAt: 2000).get()

        XCTAssertEqual(store.parkingLocation(forVehicleKey: " vehicle-a "), rA)
        XCTAssertEqual(store.parkingLocation(forVehicleKey: "VEHICLE-B"), rB)
        XCTAssertEqual(store.allParkingLocations().count, 2)
        XCTAssertEqual(store.allParkingLocations().first?.vehicleKey, "vehicle-b")

        _ = try store.clearParkingLocation(vehicleKey: "vehicle-a").get()
        XCTAssertNil(store.parkingLocation(forVehicleKey: "vehicle-a"))
        XCTAssertEqual(store.parkingLocation(forVehicleKey: "vehicle-b"), rB)
    }

    func testParking05_WGS84AndGCJ02RoundTripMainlandAndOverseasPlusFinderMetrics() throws {
        // Mainland China: Shanghai & Beijing round-trip error must be < 0.5 meters
        let mainlandPoints = [
            NavigationGeoPoint(latitude: 31.230416, longitude: 121.473701),
            NavigationGeoPoint(latitude: 39.904200, longitude: 116.407396)
        ]
        for wgs in mainlandPoints {
            let gcj = GeoCoordMath.wgs84ToGcj02(wgs)
            XCTAssertGreaterThan(GeoCoordMath.haversineMeters(wgs, gcj), 50.0, "Mainland GCJ-02 offset should be non-trivial")
            let back = GeoCoordMath.gcj02ToWgs84(gcj)
            let errMeters = GeoCoordMath.haversineMeters(wgs, back)
            XCTAssertLessThan(errMeters, 0.5, "GCJ-02 -> WGS-84 inverse must be accurate within 0.5m")
        }

        // Overseas: San Francisco & Tokyo must remain untouched
        let overseasPoints = [
            NavigationGeoPoint(latitude: 37.774929, longitude: -122.419416),
            NavigationGeoPoint(latitude: 35.676192, longitude: 139.650311)
        ]
        for pt in overseasPoints {
            XCTAssertEqual(GeoCoordMath.wgs84ToGcj02(pt), pt)
            XCTAssertEqual(GeoCoordMath.gcj02ToWgs84(pt), pt)
        }

        // Manual GCJ-02 input persists canonical WGS-84 and computes finderMetrics accurately
        let dir = try makeTempDir("parking_05")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ParkingLocationStore(directoryURL: dir)
        let targetWGS = NavigationGeoPoint(latitude: 31.230416, longitude: 121.473701)
        let targetGCJ = GeoCoordMath.wgs84ToGcj02(targetWGS)

        let saved = try store.setManualParkingLocationFromGCJ02(
            latitudeGCJ02: targetGCJ.latitude,
            longitudeGCJ02: targetGCJ.longitude,
            parkedAt: 1_710_000_000
        ).get()
        XCTAssertLessThan(GeoCoordMath.haversineMeters(saved.coordinateWGS84, targetWGS), 0.5)

        let userPos = NavigationGeoPoint(latitude: 31.229416, longitude: 121.473701) // ~111m south
        let metrics = saved.finderMetrics(from: userPos, now: 1_710_000_600)
        XCTAssertEqual(metrics.distanceMeters, 111.2, accuracy: 2.0)
        XCTAssertEqual(metrics.parkedDurationSec, 600.0, accuracy: 1e-6)
        XCTAssertTrue(metrics.bearingDegrees < 5.0 || metrics.bearingDegrees > 355.0, "Target is due north")
    }

    func testParking06_AppleMapsAndAmapWalkingURLsUseGCJ02InMainland() throws {
        let wgs = NavigationGeoPoint(latitude: 31.230416, longitude: 121.473701)
        let gcj = GeoCoordMath.wgs84ToGcj02(wgs)
        let rec = ParkingLocationRecord(
            vehicleKey: "default",
            latitudeWGS84: wgs.latitude,
            longitudeWGS84: wgs.longitude,
            parkedAt: 1_710_000_000,
            fixTimestamp: 1_710_000_000,
            horizontalAccuracyMeters: 8.0,
            source: .rideArchiveConfirmed,
            isUncertainAccuracy: false
        )

        let appleURL = try XCTUnwrap(rec.appleMapsWalkingURL(label: "我的九号"))
        let appleItems = URLComponents(url: appleURL, resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertEqual(appleItems.first(where: { $0.name == "dirflg" })?.value, "w")
        let expectedDaddr = String(format: "%.6f,%.6f", locale: Locale(identifier: "en_US_POSIX"), gcj.latitude, gcj.longitude)
        XCTAssertEqual(appleItems.first(where: { $0.name == "daddr" })?.value, expectedDaddr)

        let amapURL = try XCTUnwrap(rec.amapWalkingURL(label: "我的九号"))
        XCTAssertEqual(amapURL.scheme, "iosamap")
        let amapItems = URLComponents(url: amapURL, resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertEqual(amapItems.first(where: { $0.name == "dev" })?.value, "0")
        XCTAssertEqual(amapItems.first(where: { $0.name == "t" })?.value, "2")
        XCTAssertEqual(
            amapItems.first(where: { $0.name == "dlat" })?.value,
            String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), gcj.latitude)
        )
    }

    func testParking07_ManualOverrideClearAndAutoRecordToggle() throws {
        let dir = try makeTempDir("parking_07")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ParkingLocationStore(directoryURL: dir)

        // Disable auto-record
        _ = try store.updateSettings(ParkingLocationSettings(autoRecordEnabled: false)).get()
        let baseTs: TimeInterval = 1_710_005_000
        let res = store.recordAutoParking(candidate: ParkingCaptureCandidate(
            trigger: .ignitionPowerOff,
            parkedAt: baseTs,
            samples: [ParkingCaptureFixSample(latitudeWGS84: 31.23, longitudeWGS84: 121.47, timestamp: baseTs, horizontalAccuracyMeters: 8.0)]
        ))
        if case .failure(.captureRejected(.autoRecordDisabled)) = res {
        } else {
            XCTFail("Expected .autoRecordDisabled, got \(res)")
        }

        // Manual override still succeeds even when auto-record is disabled
        let manual = try store.setManualParkingLocation(
            latitudeWGS84: 31.231,
            longitudeWGS84: 121.472,
            note: "B2层 C区 08号柱"
        ).get()
        XCTAssertEqual(manual.source, .manualOverride)
        XCTAssertEqual(manual.note, "B2层 C区 08号柱")

        _ = try store.clearParkingLocation().get()
        XCTAssertNil(store.parkingLocation())
    }

    func testParking08_StorageFailClosedCorruptedZeroByteENOSPCAndDraftCoordinatorHook() throws {
        // 1. 0-byte & corrupted files refuse overwrite without altering original bytes
        do {
            let dir = try makeTempDir("parking_08_zero")
            defer { try? FileManager.default.removeItem(at: dir) }
            let fileURL = dir.appendingPathComponent(ParkingLocationStore.defaultFilename)
            try Data().write(to: fileURL)

            let store = ParkingLocationStore(directoryURL: dir)
            if case .corrupted = store.storageState {} else { XCTFail("Expected .corrupted") }
            if case .failure(.storageCorrupted) = store.setManualParkingLocation(latitudeWGS84: 31.23, longitudeWGS84: 121.47) {} else {
                XCTFail("Expected .storageCorrupted")
            }
            XCTAssertTrue(try Data(contentsOf: fileURL).isEmpty)
        }

        // 2. ENOSPC write failure preserves prior memory and disk state
        do {
            let dir = try makeTempDir("parking_08_enospc")
            defer { try? FileManager.default.removeItem(at: dir) }
            let fs = FaultInjectingTripFileSystem()
            let store = ParkingLocationStore(directoryURL: dir, fileSystem: fs)
            let baseline = try store.setManualParkingLocation(latitudeWGS84: 31.230, longitudeWGS84: 121.470, parkedAt: 1000).get()

            let enospc = NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC), userInfo: [NSLocalizedDescriptionKey: "ENOSPC"])
            fs.failWriteURLPredicate = { _ in enospc }
            if case .failure(.persistenceFailed) = store.setManualParkingLocation(latitudeWGS84: 31.299, longitudeWGS84: 121.499, parkedAt: 2000) {} else {
                XCTFail("Expected .persistenceFailed on ENOSPC")
            }
            XCTAssertEqual(store.parkingLocation(), baseline)
            let reloaded = ParkingLocationStore(directoryURL: dir)
            XCTAssertEqual(reloaded.parkingLocation(), baseline)
        }

        // 3. TripDraftCoordinator optional hook auto-records parking on formal archive
        do {
            let dir = try makeTempDir("parking_08_hook")
            defer { try? FileManager.default.removeItem(at: dir) }
            let recorder = TripRecorderStore(storageDirectory: dir)
            let parkingStore = ParkingLocationStore(directoryURL: dir)
            let coord = TripDraftCoordinator(
                sessionHub: CustomRideSessionHub(),
                recorderStore: recorder,
                parkingLocationStore: parkingStore
            )
            let trip = makeLinearTrip(id: "PARK-HOOK-1", pointCount: 30, stepSec: 2.0, startLat: 31.2300, startLon: 121.4700, horizontalAccuracyMeters: 8.0)
            let packet = FrozenTripArchivePacket(
                sessionId: trip.id,
                summary: trip.summary,
                tailTrackPoints: trip.trackPoints.enumerated().map { SequencedTripTrackPoint(seq: $0.offset + 1, point: $0.element) },
                lastFlushedSequence: 0,
                totalTrackPointCount: trip.trackPoints.count,
                reason: "manual",
                frozenAt: trip.summary.endedAt + 1
            )
            guard case .success = coord.archiveFrozenPacketSync(packet) else {
                return XCTFail("Archive failed")
            }
            let captured = try XCTUnwrap(parkingStore.parkingLocation())
            XCTAssertEqual(captured.source, .rideArchiveConfirmed)
            XCTAssertEqual(captured.latitudeWGS84, trip.trackPoints.last!.latitude, accuracy: 1e-6)
            XCTAssertEqual(captured.longitudeWGS84, trip.trackPoints.last!.longitude, accuracy: 1e-6)
        }
    }

    // MARK: - Module B: Custom Persistent Privacy Zones Tests (9–16)

    func testPrivacy09_ZoneCRUDValidationGCJ02AndRestartPersistence() throws {
        let dir = try makeTempDir("privacy_09")
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = PrivacyZoneStore(directoryURL: dir)
        // Radius bounds: < 50m and > 5000m rejected
        if case .failure(.invalidInput) = store.addZone(name: "太小", centerLatitudeWGS84: 31.23, centerLongitudeWGS84: 121.47, radiusMeters: 30) {} else {
            XCTFail("Expected invalidInput for radius < 50m")
        }
        if case .failure(.invalidInput) = store.addZone(name: "太大", centerLatitudeWGS84: 31.23, centerLongitudeWGS84: 121.47, radiusMeters: 6000) {} else {
            XCTFail("Expected invalidInput for radius > 5000m")
        }

        let targetWGS = NavigationGeoPoint(latitude: 31.2304, longitude: 121.4737)
        let targetGCJ = GeoCoordMath.wgs84ToGcj02(targetWGS)
        let zHome = try store.addZoneFromGCJ02(
            name: "家",
            centerLatitudeGCJ02: targetGCJ.latitude,
            centerLongitudeGCJ02: targetGCJ.longitude,
            radiusMeters: 400
        ).get()
        XCTAssertLessThan(GeoCoordMath.haversineMeters(zHome.centerWGS84, targetWGS), 0.5)

        let updated = try store.updateZone(id: zHome.id, name: "我家小区", radiusMeters: 500, isEnabled: false).get()
        XCTAssertEqual(updated.name, "我家小区")
        XCTAssertEqual(updated.radiusMeters, 500)
        XCTAssertFalse(updated.isEnabled)
        XCTAssertTrue(store.enabledZones().isEmpty)

        // Restart persistence
        let reloaded = PrivacyZoneStore(directoryURL: dir)
        XCTAssertEqual(reloaded.allZones().count, 1)
        XCTAssertEqual(reloaded.zone(id: zHome.id)?.name, "我家小区")

        _ = try reloaded.deleteZone(id: zHome.id).get()
        XCTAssertTrue(reloaded.allZones().isEmpty)
    }

    func testPrivacy10_OverlappingZonesAndChordCrossingBreaksWithoutStraightLine() {
        // Track runs eastbound from lon 121.4700 to 121.5200 (~4.76 km) with sparse points
        // so a chord jumps straight across a custom privacy zone in the middle.
        let pts: [TripTrackPoint] = [
            TripTrackPoint(timestamp: 100, latitude: 31.2300, longitude: 121.4700, speedKmh: 30),
            TripTrackPoint(timestamp: 110, latitude: 31.2300, longitude: 121.4750, speedKmh: 30), // outside left
            TripTrackPoint(timestamp: 120, latitude: 31.2300, longitude: 121.4880, speedKmh: 30), // outside right -> chord crosses center 121.4815!
            TripTrackPoint(timestamp: 130, latitude: 31.2300, longitude: 121.4950, speedKmh: 30),
            TripTrackPoint(timestamp: 140, latitude: 31.2300, longitude: 121.5050, speedKmh: 30)
        ]

        let zone1 = PrivacyZone(id: "z1", name: "公司A", centerLatitudeWGS84: 31.2300, centerLongitudeWGS84: 121.4815, radiusMeters: 350)
        let zone2 = PrivacyZone(id: "z2", name: "公司B重叠", centerLatitudeWGS84: 31.2300, centerLongitudeWGS84: 121.4830, radiusMeters: 350)
        let policy = PrivacyMaskingPolicy(maskStartEndRegion: false, customZones: [zone1, zone2])

        let masked = RideSharePrivacyHelper.maskedTrackSegments(from: pts, policy: policy)
        XCTAssertEqual(masked.segments.count, 2, "Chord crossing privacy zone MUST split into 2 disconnected segments")
        XCTAssertEqual(masked.segments[0].count, 2)
        XCTAssertEqual(masked.segments[1].count, 3)
        XCTAssertFalse(masked.isEntireRouteHidden)
        XCTAssertGreaterThanOrEqual(masked.triggeredCustomZoneCount, 1)
    }

    func testPrivacy11_EntireRouteHiddenNeverFallsBackAndStacksWithStartEnd() {
        let shortTrip = makeLinearTrip(id: "short-in-zone", pointCount: 15, startLat: 31.2300, startLon: 121.4700, lonStepDeg: 0.0002)
        let bigZone = PrivacyZone(name: "秘密基地", centerLatitudeWGS84: 31.2300, centerLongitudeWGS84: 121.4715, radiusMeters: 2000)
        let policyHidden = PrivacyMaskingPolicy(maskStartEndRegion: false, customZones: [bigZone])

        let hiddenRes = RideSharePrivacyHelper.maskedTrackSegments(from: shortTrip.trackPoints, policy: policyHidden)
        XCTAssertTrue(hiddenRes.isEntireRouteHidden)
        XCTAssertTrue(hiddenRes.segments.isEmpty, "Entirely hidden route MUST return empty segments and NEVER fall back")
        XCTAssertEqual(hiddenRes.visiblePointCount, 0)
        XCTAssertEqual(hiddenRes.hiddenPointCount, 15)

        // Stacking: 300m start/end + mid-route custom zone on a ~2.4km trip
        let longTrip = makeLinearTrip(id: "stack-trip", pointCount: 50, startLat: 31.2300, startLon: 121.4700, lonStepDeg: 0.0005)
        let midZone = PrivacyZone(name: "途经敏感点", centerLatitudeWGS84: 31.2300, centerLongitudeWGS84: 121.4825, radiusMeters: 250)
        let stackedPolicy = PrivacyMaskingPolicy(maskStartEndRegion: true, startEndRadiusMeters: 300, customZones: [midZone])

        let stackedRes = RideSharePrivacyHelper.maskedTrackSegments(from: longTrip.trackPoints, policy: stackedPolicy)
        XCTAssertTrue(stackedRes.startEndMasked)
        XCTAssertEqual(stackedRes.triggeredCustomZoneCount, 1)
        XCTAssertEqual(stackedRes.segments.count, 2, "Start/end trimmed AND middle zone splits remaining track into 2 segments")
    }

    func testPrivacy12_SyncMasksManualMarkersEventsAndParkingLocation() {
        let trip = makeLinearTrip(id: "sync-mask", pointCount: 50, startLat: 31.2300, startLon: 121.4700, lonStepDeg: 0.0005)
        let zone = PrivacyZone(name: "住宅区", centerLatitudeWGS84: 31.2300, centerLongitudeWGS84: 121.4825, radiusMeters: 300)
        let policy = PrivacyMaskingPolicy(maskStartEndRegion: true, startEndRadiusMeters: 300, customZones: [zone])

        let mInsideZone = TripManualMarker(tripId: trip.id, kind: .general, createdAt: trip.trackPoints[25].timestamp, latitude: 31.2300, longitude: 121.4825)
        let mInsideStart = TripManualMarker(tripId: trip.id, kind: .testStart, createdAt: trip.trackPoints[1].timestamp, latitude: 31.2300, longitude: 121.4705)
        let mOutside = TripManualMarker(tripId: trip.id, kind: .scenic, createdAt: trip.trackPoints[14].timestamp, latitude: 31.2300, longitude: 121.4770)

        let visibleMarkers = RideSharePrivacyHelper.filterVisibleManualMarkers(
            [mInsideZone, mInsideStart, mOutside],
            referencePoints: trip.trackPoints,
            policy: policy
        )
        XCTAssertEqual(visibleMarkers.map(\.id), [mOutside.id])

        // Generic event filter
        let events = [
            (id: "e-in", lat: 31.2300, lon: 121.4825),
            (id: "e-out", lat: 31.2300, lon: 121.4770)
        ]
        let visibleEvents = RideSharePrivacyHelper.filterVisibleEvents(
            events,
            coordinate: { ($0.lat, $0.lon) },
            referencePoints: trip.trackPoints,
            policy: policy
        )
        XCTAssertEqual(visibleEvents.map(\.id), ["e-out"])

        // Parking location inside privacy zone
        let parkedInside = ParkingLocationRecord(
            vehicleKey: "default", latitudeWGS84: 31.2300, longitudeWGS84: 121.4825,
            parkedAt: 1000, fixTimestamp: 1000, horizontalAccuracyMeters: 10, source: .rideArchiveConfirmed, isUncertainAccuracy: false
        )
        let parkedOutside = ParkingLocationRecord(
            vehicleKey: "default", latitudeWGS84: 31.2300, longitudeWGS84: 121.4770,
            parkedAt: 1000, fixTimestamp: 1000, horizontalAccuracyMeters: 10, source: .rideArchiveConfirmed, isUncertainAccuracy: false
        )
        XCTAssertTrue(RideSharePrivacyHelper.isParkingLocationMasked(parkedInside, referencePoints: trip.trackPoints, policy: policy))
        XCTAssertFalse(RideSharePrivacyHelper.isParkingLocationMasked(parkedOutside, referencePoints: trip.trackPoints, policy: policy))
    }

    func testPrivacy13_MaskedGPXAndCSVContainMultiSegmentsZeroSensitiveCoordsAndZeroZoneNames() throws {
        let trip = makeLinearTrip(id: "export-mask", pointCount: 50, startLat: 31.2300, startLon: 121.4700, lonStepDeg: 0.0005)
        let secretName = "绝密家庭住址_DO_NOT_LEAK"
        let midZone = PrivacyZone(name: secretName, centerLatitudeWGS84: 31.2300, centerLongitudeWGS84: 121.4825, radiusMeters: 250)
        let policy = PrivacyMaskingPolicy(maskStartEndRegion: true, startEndRadiusMeters: 300, customZones: [midZone])

        let gpx = try TripExportFormatter.exportMaskedGPXResult(trip: trip, policy: policy).get()
        // Must have >= 2 <trkseg> blocks and ZERO zone name / sensitive coordinates
        let trksegCount = gpx.components(separatedBy: "<trkseg>").count - 1
        XCTAssertEqual(trksegCount, 2, "Masked GPX must split into disconnected <trkseg> segments")
        XCTAssertFalse(gpx.contains(secretName), "Zone name MUST NEVER leak into GPX")
        XCTAssertFalse(gpx.contains("121.470000"), "Start coordinate inside 300m circle must be absent")
        XCTAssertFalse(gpx.contains("121.482500"), "Mid-zone coordinate must be absent")

        let csv = try TripExportFormatter.exportMaskedCSVResult(trip: trip, policy: policy).get()
        XCTAssertTrue(csv.hasPrefix("segment_index,timestamp_iso,"))
        XCTAssertFalse(csv.contains(secretName), "Zone name MUST NEVER leak into CSV")
        XCTAssertFalse(csv.contains("121.470000"))
        XCTAssertFalse(csv.contains("121.482500"))
        let lines = csv.split(separator: "\n").dropFirst()
        let segIndices = Set(lines.compactMap { $0.split(separator: ",").first.map(String.init) })
        XCTAssertEqual(segIndices, Set(["0", "1"]))
    }

    func testPrivacy14_FailClosedOnCorruptedZeroByteAndReadFailedStore() throws {
        let trip = makeLinearTrip(id: "fail-closed-trip", pointCount: 50)

        // Corrupted JSON file
        let dir1 = try makeTempDir("privacy_14_corrupt")
        defer { try? FileManager.default.removeItem(at: dir1) }
        let file1 = dir1.appendingPathComponent(PrivacyZoneStore.defaultFilename)
        let badBytes = Data("{broken".utf8)
        try badBytes.write(to: file1)

        let corruptStore = PrivacyZoneStore(directoryURL: dir1)
        if case .corrupted = corruptStore.storageState {} else { XCTFail("Expected .corrupted") }
        if case .failure(.storageCorrupted) = corruptStore.addZone(name: "Test", centerLatitudeWGS84: 31.23, centerLongitudeWGS84: 121.47, radiusMeters: 200) {} else {
            XCTFail("Expected .storageCorrupted")
        }
        XCTAssertEqual(try Data(contentsOf: file1), badBytes, "Corrupted bytes must remain untouched")

        // Masked GPX & CSV MUST fail closed rather than exporting unmasked coordinates
        if case .failure(.storageUnavailable(.corrupted)) = TripExportFormatter.exportMaskedGPXResult(trip: trip, privacyZoneStore: corruptStore) {} else {
            XCTFail("Expected .storageUnavailable(.corrupted) on masked GPX")
        }
        if case .failure(.storageUnavailable(.corrupted)) = TripExportFormatter.exportMaskedCSVResult(trip: trip, privacyZoneStore: corruptStore) {} else {
            XCTFail("Expected .storageUnavailable(.corrupted) on masked CSV")
        }

        // Read I/O error
        let dir2 = try makeTempDir("privacy_14_readfail")
        defer { try? FileManager.default.removeItem(at: dir2) }
        let fs = FaultInjectingTripFileSystem()
        fs.failReadURLPredicate = { _ in NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES), userInfo: [NSLocalizedDescriptionKey: "Permission denied"]) }
        let readFailStore = PrivacyZoneStore(directoryURL: dir2, fileSystem: fs)
        if case .readFailed = readFailStore.storageState {} else { XCTFail("Expected .readFailed") }
        if case .failure(.storageUnavailable(.readFailed)) = TripExportFormatter.exportMaskedGPXResult(trip: trip, privacyZoneStore: readFailStore) {} else {
            XCTFail("Expected .storageUnavailable(.readFailed) on masked GPX")
        }
    }

    func testPrivacy15_EntireRouteHiddenExportFailsClosed() {
        let shortTrip = makeLinearTrip(id: "all-hidden", pointCount: 12, startLat: 31.2300, startLon: 121.4700, lonStepDeg: 0.0001)
        let zone = PrivacyZone(name: "全覆盖", centerLatitudeWGS84: 31.2300, centerLongitudeWGS84: 121.4706, radiusMeters: 1500)
        let policy = PrivacyMaskingPolicy(maskStartEndRegion: false, customZones: [zone])

        if case .failure(.entireRouteHidden) = TripExportFormatter.exportMaskedGPXResult(trip: shortTrip, policy: policy) {} else {
            XCTFail("Expected .entireRouteHidden for GPX")
        }
        if case .failure(.entireRouteHidden) = TripExportFormatter.exportMaskedCSVResult(trip: shortTrip, policy: policy) {} else {
            XCTFail("Expected .entireRouteHidden for CSV")
        }
    }

    func testPrivacy16_PeriodicReportFootprintRespectsCustomZonesWhileFullBackupStaysUnmasked() throws {
        let dir = try makeTempDir("privacy_16")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = TripRecorderStore(storageDirectory: dir)
        let trip = makeLinearTrip(id: "rep-trip", pointCount: 50, startLat: 31.2300, startLon: 121.4700, lonStepDeg: 0.0005)
        _ = try store.save(trip, bypassMinimumDistance: true)

        let midZone = PrivacyZone(name: "保密点", centerLatitudeWGS84: 31.2300, centerLongitudeWGS84: 121.4825, radiusMeters: 300)
        let policy = PrivacyMaskingPolicy(maskStartEndRegion: true, startEndRadiusMeters: 300, customZones: [midZone])

        let footprint = RidePeriodicReportEngine.buildFootprint(trips: [trip], privacyPolicy: policy)
        let track = try XCTUnwrap(footprint.tracks.first)
        XCTAssertEqual(track.segments.count, 2, "Periodic footprint must split around custom privacy zone")
        for seg in track.segments {
            for pt in seg {
                let d = TripGeoMath.haversineMeters(lat1: pt.latitude, lon1: pt.longitude, lat2: 31.2300, lon2: 121.4825)
                XCTAssertGreaterThan(d, 300.0)
            }
        }

        // Full local backup MUST remain completely unmasked (all 50 original points intact)
        let backupData = try BackupRestorePreviewEngine.exportExtendedBackupBundleJSON(from: store)
        let decoded = try JSONDecoder().decode(ExtendedTripBackupBundle.self, from: backupData)
        XCTAssertEqual(decoded.trips.first?.trackPoints.count, 50)
        XCTAssertEqual(decoded.trips.first?.trackPoints.first?.longitude ?? 0, 121.4700, accuracy: 1e-6)
    }

    // MARK: - Module C: Read-Only Backup Restore Preview & Transactional Restore Tests (17–24)

    func testBackup17_InspectBackupIsStrictlyReadOnlyWithZeroWrites() throws {
        let dir = try makeTempDir("backup_17")
        defer { try? FileManager.default.removeItem(at: dir) }

        let fs = FaultInjectingTripFileSystem()
        let store = TripRecorderStore(storageDirectory: dir, fileSystem: fs)
        let localTrip = makeLinearTrip(id: "LOCAL-1", startTs: 1_710_000_000, pointCount: 25)
        _ = try store.save(localTrip, bypassMinimumDistance: true)

        let incomingTrip = makeLinearTrip(id: "NEW-1", startTs: 1_710_010_000, pointCount: 25)
        let bundleData = try JSONEncoder().encode(ExtendedTripBackupBundle(trips: [localTrip, incomingTrip]))

        // Lock down ALL writes and deletes before calling inspectBackup
        let writesBefore = fs.writeCount
        let removesBefore = fs.removeCount
        fs.failWriteURLPredicate = { _ in NSError(domain: "ReadOnlyGuard", code: 1) }
        fs.failRemoveURLPredicate = { _ in NSError(domain: "ReadOnlyGuard", code: 2) }

        let preview = BackupRestorePreviewEngine.inspectBackup(data: bundleData, against: store)
        XCTAssertEqual(fs.writeCount, writesBefore, "inspectBackup MUST perform 0 writes")
        XCTAssertEqual(fs.removeCount, removesBefore, "inspectBackup MUST perform 0 deletes")
        XCTAssertEqual(preview.newItems.map(\.id), ["NEW-1"])
        XCTAssertEqual(preview.exactDuplicateItems.map(\.id), ["LOCAL-1"])
        XCTAssertEqual(store.loadAll().map(\.id), ["LOCAL-1"])
    }

    func testBackup18_InspectClassifiesAllSixCategoriesAndHigherVersionUnsupported() throws {
        let dir = try makeTempDir("backup_18")
        defer { try? FileManager.default.removeItem(at: dir) }
        let defaults = UserDefaults(suiteName: "nd_backup_18_\(UUID().uuidString)")!
        let store = TripRecorderStore(storageDirectory: dir)
        let sidecarStore = RideTripSidecarStore(userDefaults: defaults)

        let tExact = makeLinearTrip(id: "T-EXACT", startTs: 1_710_000_000, pointCount: 20)
        let tConflictLocal = makeLinearTrip(id: "T-CONFLICT", startTs: 1_710_010_000, pointCount: 20, note: "本地备注")
        let tConflictBackup = makeLinearTrip(id: "T-CONFLICT", startTs: 1_710_010_000, pointCount: 26, note: "备份备注")
        let tSuspectedLocal = makeLinearTrip(id: "T-LOCAL-ORIG", startTs: 1_710_020_000, pointCount: 25)
        let tSuspectedBackup = makeLinearTrip(id: "T-DIFF-ID", startTs: 1_710_020_040, pointCount: 25) // +40s, same distance
        let tNew = makeLinearTrip(id: "T-NEW", startTs: 1_710_030_000, pointCount: 20)
        let tDeleted = makeLinearTrip(id: "T-DELETED", startTs: 1_710_040_000, pointCount: 20)

        _ = try store.save(tExact, bypassMinimumDistance: true)
        _ = try store.save(tConflictLocal, bypassMinimumDistance: true)
        _ = try store.save(tSuspectedLocal, bypassMinimumDistance: true)
        _ = sidecarStore.updateMetadata(for: "T-CONFLICT") { $0.tags = ["通勤"] }

        // Write a local deletion tombstone for T-DELETED
        let deletedDir = dir.appendingPathComponent("Deleted", isDirectory: true)
        try FileManager.default.createDirectory(at: deletedDir, withIntermediateDirectories: true)
        try Data("{\"sessionId\":\"T-DELETED\",\"deletedAt\":1710045000}".utf8).write(to: deletedDir.appendingPathComponent("T-DELETED.deleted"))

        // Construct JSON bundle with 5 valid trips + 1 corrupted trip entry (per-item isolation!)
        let enc = JSONEncoder()
        func jsonObj(_ trip: RecordedTrip) throws -> Any {
            try JSONSerialization.jsonObject(with: try enc.encode(trip))
        }
        let corruptElem: [String: Any] = ["summary": ["id": "T-BROKEN"], "trackPoints": "not-an-array"]
        let root: [String: Any] = [
            "bundleVersion": 1,
            "exportedAt": 1_710_050_000.0,
            "sourcePlatform": "ios",
            "trips": [
                try jsonObj(tNew),
                try jsonObj(tExact),
                try jsonObj(tConflictBackup),
                try jsonObj(tSuspectedBackup),
                try jsonObj(tDeleted),
                corruptElem
            ],
            "deletedSessionIds": [],
            "sidecars": [
                "T-CONFLICT": ["tags": ["通勤", "周末跑山"]]
            ]
        ]
        let bundleData = try JSONSerialization.data(withJSONObject: root)
        let preview = BackupRestorePreviewEngine.inspectBackup(data: bundleData, against: store, sidecarStore: sidecarStore)

        XCTAssertTrue(preview.isVersionSupported)
        XCTAssertEqual(preview.newItems.map(\.id), ["T-NEW"])
        XCTAssertEqual(preview.exactDuplicateItems.map(\.id), ["T-EXACT"])
        XCTAssertEqual(preview.idConflictItems.map(\.id), ["T-CONFLICT"])
        XCTAssertEqual(preview.suspectedDuplicateItems.map(\.id), ["T-DIFF-ID"])
        XCTAssertEqual(preview.deletedLocallyItems.map(\.id), ["T-DELETED"])
        XCTAssertEqual(preview.corruptedOrUnsupportedItems.map(\.id), ["T-BROKEN"])

        let diff = try XCTUnwrap(preview.idConflictItems.first?.comparisonDiff)
        XCTAssertEqual(diff.localTrackPointCount, 20)
        XCTAssertEqual(diff.backupTrackPointCount, 26)
        XCTAssertEqual(diff.localNote, "本地备注")
        XCTAssertEqual(diff.backupNote, "备份备注")
        XCTAssertEqual(diff.localTags, ["通勤"])
        XCTAssertEqual(diff.backupTags, ["通勤", "周末跑山"])

        // Higher unsupported version (v99) -> explicitly flagged unsupported
        let futureBundle = try enc.encode(ExtendedTripBackupBundle(bundleVersion: 99, trips: [tNew]))
        let futurePreview = BackupRestorePreviewEngine.inspectBackup(data: futureBundle, against: store)
        XCTAssertFalse(futurePreview.isVersionSupported)
        XCTAssertTrue(futurePreview.newItems.isEmpty)
        XCTAssertEqual(futurePreview.corruptedOrUnsupportedItems.count, 1)
    }

    func testBackup19_DefaultSafePlanOnlyImportsNewNeverOverwritesOrMergesSuspectedDuplicates() throws {
        let dir = try makeTempDir("backup_19")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = TripRecorderStore(storageDirectory: dir)

        let localConflict = makeLinearTrip(id: "C1", startTs: 1_710_000_000, pointCount: 20, note: "本地原版")
        let backupConflict = makeLinearTrip(id: "C1", startTs: 1_710_000_000, pointCount: 30, note: "备份新版")
        let localOrig = makeLinearTrip(id: "S-LOCAL", startTs: 1_710_010_000, pointCount: 25)
        let backupSuspected = makeLinearTrip(id: "S-BACKUP", startTs: 1_710_010_030, pointCount: 25)
        let backupNew = makeLinearTrip(id: "N1", startTs: 1_710_020_000, pointCount: 20)

        _ = try store.save(localConflict, bypassMinimumDistance: true)
        _ = try store.save(localOrig, bypassMinimumDistance: true)

        let data = try JSONEncoder().encode(ExtendedTripBackupBundle(trips: [backupNew, backupConflict, backupSuspected]))
        let preview = BackupRestorePreviewEngine.inspectBackup(data: data, against: store)
        let report = BackupRestorePreviewEngine.executeRestore(preview: preview, plan: .defaultSafe, into: store)

        XCTAssertFalse(report.rolledBack)
        XCTAssertEqual(report.importedCount, 1)
        XCTAssertEqual(report.overwrittenCount, 0)
        XCTAssertEqual(report.importedAsCopyCount, 0)
        XCTAssertEqual(report.skippedConflictCount, 1)
        XCTAssertEqual(report.skippedDuplicateCount, 1)
        XCTAssertEqual(report.importedIds, ["N1"])

        // Local C1 MUST remain untouched; S-BACKUP MUST NOT be imported or merged
        let allIds = Set(store.loadAll().map(\.id))
        XCTAssertEqual(allIds, Set(["C1", "S-LOCAL", "N1"]))
        if case .valid(let c1) = store.findValidFormalTrip(sessionId: "C1") {
            XCTAssertEqual(c1.summary.note, "本地原版")
            XCTAssertEqual(c1.trackPoints.count, 20)
        } else {
            XCTFail("Expected C1 to remain intact")
        }
    }

    func testBackup20_PerItemConflictDecisionsOverwriteCopyAndRestoreDeleted() throws {
        let dir = try makeTempDir("backup_20")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = TripRecorderStore(storageDirectory: dir)

        let localC1 = makeLinearTrip(id: "C1", startTs: 1_710_000_000, pointCount: 20, note: "旧版")
        let backupC1 = makeLinearTrip(id: "C1", startTs: 1_710_000_000, pointCount: 30, note: "覆盖新版")
        let localC2 = makeLinearTrip(id: "C2", startTs: 1_710_010_000, pointCount: 20, note: "保留本地")
        let backupC2 = makeLinearTrip(id: "C2", startTs: 1_710_010_000, pointCount: 28, note: "另存副本")
        let backupDel = makeLinearTrip(id: "D1", startTs: 1_710_020_000, pointCount: 20)

        _ = try store.save(localC1, bypassMinimumDistance: true)
        _ = try store.save(localC2, bypassMinimumDistance: true)
        let deletedDir = dir.appendingPathComponent("Deleted", isDirectory: true)
        try FileManager.default.createDirectory(at: deletedDir, withIntermediateDirectories: true)
        try Data("{\"sessionId\":\"D1\",\"deletedAt\":1710025000}".utf8).write(to: deletedDir.appendingPathComponent("D1.deleted"))

        let data = try JSONEncoder().encode(ExtendedTripBackupBundle(trips: [backupC1, backupC2, backupDel]))
        let preview = BackupRestorePreviewEngine.inspectBackup(data: data, against: store)

        let plan = BackupRestorePlan(decisionsByTripId: [
            "C1": .overwriteLocal,
            "C2": .importAsNewCopy,
            "D1": .restoreIgnoringLocalDeletion
        ])
        let report = BackupRestorePreviewEngine.executeRestore(preview: preview, plan: plan, into: store)

        XCTAssertFalse(report.rolledBack)
        XCTAssertEqual(report.overwrittenCount, 1)
        XCTAssertEqual(report.importedAsCopyCount, 1)
        XCTAssertEqual(report.importedCount, 1)
        XCTAssertEqual(store.loadAll().count, 4, "C1(overwritten) + C2(local) + C2-copy + D1(restored)")

        if case .valid(let c1) = store.findValidFormalTrip(sessionId: "C1") {
            XCTAssertEqual(c1.summary.note, "覆盖新版")
            XCTAssertEqual(c1.trackPoints.count, 30)
        } else {
            XCTFail("Expected overwritten C1")
        }
        // P1-02: restoring a deleted trip allocates a fresh UUID and keeps the original D1.deleted tombstone intact
        XCTAssertTrue(FileManager.default.fileExists(atPath: deletedDir.appendingPathComponent("D1.deleted").path))
        let restoredOutcome = try XCTUnwrap(report.itemOutcomes.first(where: { $0.sourceTripId == "D1" }))
        XCTAssertEqual(restoredOutcome.status, .restoredDeleted)
        let restoredNewId = try XCTUnwrap(restoredOutcome.persistedTripId)
        XCTAssertNotEqual(restoredNewId, "D1")
        if case .valid(let d1Copy) = store.findValidFormalTrip(sessionId: restoredNewId) {
            XCTAssertEqual(d1Copy.editLineage?.restoredFromTripId, "D1")
        } else {
            XCTFail("Expected restored D1 copy under fresh UUID")
        }
    }

    func testBackup21_PreservesSidecarTagsNotesManualMarkersEditLineageAndTombstones() throws {
        let srcDir = try makeTempDir("backup_21_src")
        let dstDir = try makeTempDir("backup_21_dst")
        defer {
            try? FileManager.default.removeItem(at: srcDir)
            try? FileManager.default.removeItem(at: dstDir)
        }

        let srcDefaults = UserDefaults(suiteName: "nd_b21_src_\(UUID().uuidString)")!
        let dstDefaults = UserDefaults(suiteName: "nd_b21_dst_\(UUID().uuidString)")!
        let srcStore = TripRecorderStore(storageDirectory: srcDir)
        let srcSidecar = RideTripSidecarStore(userDefaults: srcDefaults)
        let srcMarkers = TripManualMarkerStore(directoryURL: srcDir, debounceIntervalSec: 0)

        let lineage = TripEditLineage(
            editId: "EDIT-1",
            kind: .merged,
            editedAt: 1_710_005_000,
            sourceTripIds: ["OLD-A", "OLD-B"],
            siblingResultIds: ["RICH-1"]
        )
        let trip = makeLinearTrip(id: "RICH-1", startTs: 1_710_000_000, pointCount: 25, note: "周末跑山实测", editLineage: lineage)
        _ = try srcStore.save(trip, bypassMinimumDistance: true)
        _ = srcSidecar.updateMetadata(for: "RICH-1") {
            $0.tags = ["跑山", "满电测试"]
            $0.vehicleSnapshotName = "E300P"
            $0.batterySnapshotLabel = "72V 50Ah"
        }
        let mk = try srcMarkers.addHistoricalMarkerResult(tripId: "RICH-1", kind: .scenic, createdAt: 1_710_000_010, note: "山顶观景台").get()

        let srcDeleted = srcDir.appendingPathComponent("Deleted", isDirectory: true)
        try FileManager.default.createDirectory(at: srcDeleted, withIntermediateDirectories: true)
        try Data("{\"sessionId\":\"TOMB-99\",\"deletedAt\":1710006000}".utf8).write(to: srcDeleted.appendingPathComponent("TOMB-99.deleted"))

        let bundleData = try BackupRestorePreviewEngine.exportExtendedBackupBundleJSON(
            from: srcStore,
            sidecarStore: srcSidecar,
            manualMarkerStore: srcMarkers,
            includeTombstones: true
        )

        let dstStore = TripRecorderStore(storageDirectory: dstDir)
        let dstSidecar = RideTripSidecarStore(userDefaults: dstDefaults)
        let dstMarkers = TripManualMarkerStore(directoryURL: dstDir, debounceIntervalSec: 0)

        let preview = BackupRestorePreviewEngine.inspectBackup(data: bundleData, against: dstStore, sidecarStore: dstSidecar, manualMarkerStore: dstMarkers)
        let report = BackupRestorePreviewEngine.executeRestore(preview: preview, plan: .defaultSafe, into: dstStore, sidecarStore: dstSidecar, manualMarkerStore: dstMarkers)

        XCTAssertEqual(report.importedCount, 1)
        guard case .valid(let restoredTrip) = dstStore.findValidFormalTrip(sessionId: "RICH-1") else {
            return XCTFail("Expected RICH-1 restored")
        }
        XCTAssertEqual(restoredTrip.summary.note, "周末跑山实测")
        XCTAssertEqual(restoredTrip.editLineage, lineage)
        XCTAssertEqual(dstSidecar.metadata(for: "RICH-1").tags, ["跑山", "满电测试"])
        XCTAssertEqual(dstSidecar.metadata(for: "RICH-1").vehicleSnapshotName, "E300P")
        XCTAssertEqual(dstMarkers.markers(forTripId: "RICH-1").map(\.id), [mk.id])
        XCTAssertEqual(dstMarkers.markers(forTripId: "RICH-1").first?.note, "山顶观景台")
        XCTAssertTrue(FileManager.default.fileExists(atPath: dstDir.appendingPathComponent("Deleted/TOMB-99.deleted").path))
        if case .loaded(let tombstones) = TripFolderSyncEngine.readTombstonesOutcome(in: dstDir) {
            XCTAssertTrue(tombstones.contains("TOMB-99"))
        } else {
            XCTFail("Restored tombstone must be readable by TripFolderSyncEngine.readTombstonesOutcome")
        }
    }

    func testBackup22_TransactionalENOSPCRollbackPreservesOriginalLocalData() throws {
        let dir = try makeTempDir("backup_22_rollback")
        defer { try? FileManager.default.removeItem(at: dir) }
        let defaults = UserDefaults(suiteName: "nd_b22_\(UUID().uuidString)")!

        let fs = FaultInjectingTripFileSystem()
        let store = TripRecorderStore(storageDirectory: dir, fileSystem: fs)
        let sidecarStore = RideTripSidecarStore(userDefaults: defaults)
        let markerStore = TripManualMarkerStore(directoryURL: dir, fileSystem: fs, debounceIntervalSec: 0)

        let localOrig = makeLinearTrip(id: "T-OVERWRITE", startTs: 1_710_000_000, pointCount: 20, note: "珍贵本地原版")
        _ = try store.save(localOrig, bypassMinimumDistance: true)
        _ = sidecarStore.updateMetadata(for: "T-OVERWRITE") { $0.tags = ["原始标签"] }

        let backupOverwrite = makeLinearTrip(id: "T-OVERWRITE", startTs: 1_710_000_000, pointCount: 25, note: "备份覆盖版")
        let backupNewFail = makeLinearTrip(id: "T-FAIL-SECOND", startTs: 1_710_010_000, pointCount: 20)
        let mkNew = TripManualMarker(tripId: "T-OVERWRITE", kind: .roadHazard, createdAt: 1_710_000_010, note: "新打点")

        let bundle = ExtendedTripBackupBundle(
            trips: [backupOverwrite, backupNewFail],
            sidecars: ["T-OVERWRITE": RideTripSidecarMetadata(tags: ["覆盖后标签"])],
            manualMarkers: [mkNew]
        )
        let data = try JSONEncoder().encode(bundle)
        let preview = BackupRestorePreviewEngine.inspectBackup(data: data, against: store, sidecarStore: sidecarStore, manualMarkerStore: markerStore)

        // Inject ENOSPC specifically when writing T-FAIL-SECOND (prefix8: T-FAIL-S) after T-OVERWRITE has already been overwritten!
        let enospc = NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC), userInfo: [NSLocalizedDescriptionKey: "No space left on device"])
        fs.failWriteURLPredicate = { url in
            if url.lastPathComponent.contains("T-FAIL-S") {
                return enospc
            }
            return nil
        }

        let plan = BackupRestorePlan(decisionsByTripId: ["T-OVERWRITE": .overwriteLocal])
        let report = BackupRestorePreviewEngine.executeRestore(
            preview: preview,
            plan: plan,
            into: store,
            sidecarStore: sidecarStore,
            manualMarkerStore: markerStore
        )

        XCTAssertTrue(report.rolledBack, "Mid-flight ENOSPC must trigger full rollback")
        XCTAssertEqual(report.importedCount, 0)
        XCTAssertEqual(report.overwrittenCount, 0)
        XCTAssertGreaterThanOrEqual(report.failedCount, 1)

        // Verify original local trip, sidecar, and markers are 100% intact
        XCTAssertEqual(store.loadAll().map(\.id), ["T-OVERWRITE"])
        if case .valid(let restored) = store.findValidFormalTrip(sessionId: "T-OVERWRITE") {
            XCTAssertEqual(restored.summary.note, "珍贵本地原版")
            XCTAssertEqual(restored.trackPoints.count, 20)
        } else {
            XCTFail("Original local trip must be restored after rollback")
        }
        XCTAssertEqual(sidecarStore.metadata(for: "T-OVERWRITE").tags, ["原始标签"])
        XCTAssertTrue(markerStore.markers(forTripId: "T-OVERWRITE").isEmpty)
    }

    func testBackup23_LargeBackup120TripsStreamingRestoreAndProgressCallback() throws {
        let dir = try makeTempDir("backup_23_large")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = TripRecorderStore(storageDirectory: dir)

        let trips: [RecordedTrip] = (0..<120).map { i in
            makeLinearTrip(
                id: String(format: "LARGE-%03d", i),
                startTs: 1_710_000_000 + Double(i) * 3600.0,
                pointCount: 15
            )
        }
        let data = try JSONEncoder().encode(ExtendedTripBackupBundle(trips: trips))

        let preview = BackupRestorePreviewEngine.inspectBackup(data: data, against: store)
        XCTAssertEqual(preview.totalTripCount, 120)
        XCTAssertEqual(preview.newItems.count, 120)

        final class ProgressBox: @unchecked Sendable {
            var items: [BackupRestoreProgress] = []
        }
        let progressBox = ProgressBox()
        let report = BackupRestorePreviewEngine.executeRestore(
            preview: preview,
            plan: .defaultSafe,
            into: store,
            onProgress: { p in progressBox.items.append(p) }
        )

        XCTAssertFalse(report.rolledBack)
        XCTAssertEqual(report.importedCount, 120)
        XCTAssertEqual(progressBox.items.count, 120)
        XCTAssertEqual(progressBox.items.first?.completedItems, 1)
        XCTAssertEqual(progressBox.items.last?.completedItems, 120)
        XCTAssertEqual(progressBox.items.last?.fractionCompleted ?? 0, 1.0, accuracy: 1e-9)
        XCTAssertEqual(store.loadAll().count, 120)
    }

    func testBackup24_LegacyV1BundleAndGPX11Compatibility() throws {
        let srcDir = try makeTempDir("backup_24_src")
        let dstDir = try makeTempDir("backup_24_dst")
        defer {
            try? FileManager.default.removeItem(at: srcDir)
            try? FileManager.default.removeItem(at: dstDir)
        }

        let srcStore = TripRecorderStore(storageDirectory: srcDir)
        let t1 = makeLinearTrip(id: "LEG-V1", startTs: 1_710_000_000, pointCount: 25)
        _ = try srcStore.save(t1, bypassMinimumDistance: true)

        // 1. Legacy v1 TripBackupBundle JSON exported by TripArchiveTransfer
        let legacyData = try TripArchiveTransfer.exportBackupBundleJSON(from: srcStore, includeTombstones: false, bundleVersion: 1)
        let dstStore = TripRecorderStore(storageDirectory: dstDir)
        let v1Preview = BackupRestorePreviewEngine.inspectBackup(data: legacyData, fileName: "backup.ndtrips.json", against: dstStore)
        XCTAssertEqual(v1Preview.detectedFormat, "backup_bundle")
        XCTAssertEqual(v1Preview.bundleVersion, 1)
        XCTAssertEqual(v1Preview.newItems.map(\.id), ["LEG-V1"])

        let v1Report = BackupRestorePreviewEngine.executeRestore(preview: v1Preview, plan: .defaultSafe, into: dstStore)
        XCTAssertEqual(v1Report.importedCount, 1)

        // 2. Standard GPX 1.1 file exported by TripExportFormatter
        let t2 = makeLinearTrip(id: "GPX-SRC", startTs: 1_710_020_000, pointCount: 25)
        let gpxStr = TripExportFormatter.makeGPX(for: t2)
        let gpxPreview = BackupRestorePreviewEngine.inspectBackup(data: Data(gpxStr.utf8), fileName: "ride.gpx", against: dstStore)
        XCTAssertEqual(gpxPreview.detectedFormat, "gpx")
        XCTAssertEqual(gpxPreview.newItems.count, 1)

        let gpxReport = BackupRestorePreviewEngine.executeRestore(preview: gpxPreview, plan: .defaultSafe, into: dstStore)
        XCTAssertEqual(gpxReport.importedCount, 1)
        XCTAssertEqual(dstStore.loadAll().count, 2)
    }

    // MARK: - Batch 2 Independent Re-Review Regressions (25–34)

    func testBackup25_NewItemsInterruptedRestoreRecoversOnRestart() throws {
        let dir = try makeTempDir("backup_25_crash_new")
        defer { try? FileManager.default.removeItem(at: dir) }

        let defaults = UserDefaults(suiteName: "nd_b25_\(UUID().uuidString)")!
        let store = TripRecorderStore(storageDirectory: dir)
        let sidecarStore = RideTripSidecarStore(userDefaults: defaults)
        let markerStore = TripManualMarkerStore(directoryURL: dir, debounceIntervalSec: 0)

        let t1 = makeLinearTrip(id: "NEW-TX-1", startTs: 1_710_100_000, pointCount: 20)
        let t2 = makeLinearTrip(id: "NEW-TX-2", startTs: 1_710_110_000, pointCount: 20)
        let sc1 = RideTripSidecarMetadata(tags: ["通勤"], vehicleSnapshotName: "M95C+")
        let mk1 = TripManualMarker(
            id: "MK-NEW-TX-1",
            tripId: t1.id,
            kind: .general,
            createdAt: 1_710_100_010,
            elapsedSec: 10,
            latitude: 31.23,
            longitude: 121.47,
            note: "打点1"
        )
        let data = try JSONEncoder().encode(
            ExtendedTripBackupBundle(trips: [t1, t2], sidecars: [t1.id: sc1], manualMarkers: [mk1])
        )
        let preview = BackupRestorePreviewEngine.inspectBackup(
            data: data,
            against: store,
            sidecarStore: sidecarStore,
            manualMarkerStore: markerStore
        )

        // Simulate hard process crash right after first item without executing inline rollback
        let report = BackupRestorePreviewEngine.executeRestore(
            preview: preview,
            plan: .defaultSafe,
            into: store,
            sidecarStore: sidecarStore,
            manualMarkerStore: markerStore,
            faultInjector: BackupRestoreFaultInjector(onSimulateCrashAfterItemIndex: 0)
        )
        XCTAssertNotNil(report.txId)
        XCTAssertFalse(report.rolledBack)
        let txDir = dir.appendingPathComponent("RestoreTransactions/\(report.txId!)", isDirectory: true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: txDir.appendingPathComponent("manifest.json").path))

        // Rebuild brand new stores and run startup recovery
        let restartedStore = TripRecorderStore(storageDirectory: dir)
        let restartedSidecar = RideTripSidecarStore(userDefaults: defaults)
        let restartedMarker = TripManualMarkerStore(directoryURL: dir, debounceIntervalSec: 0)

        let recovery = BackupRestorePreviewEngine.performStartupRecovery(
            in: restartedStore,
            sidecarStore: restartedSidecar,
            manualMarkerStore: restartedMarker
        )
        XCTAssertEqual(recovery.recoveredTxIds, [report.txId!])
        XCTAssertTrue(recovery.incompleteTxIds.isEmpty)
        XCTAssertTrue(restartedStore.loadAll().isEmpty)
        XCTAssertTrue(restartedSidecar.allMetadata().isEmpty)
        XCTAssertTrue(restartedMarker.markers(forTripId: t1.id).isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: txDir.path))

        // Second startup recovery is strictly idempotent
        let second = BackupRestorePreviewEngine.performStartupRecovery(
            in: restartedStore,
            sidecarStore: restartedSidecar,
            manualMarkerStore: restartedMarker
        )
        XCTAssertTrue(second.recoveredTxIds.isEmpty)
        XCTAssertTrue(second.incompleteTxIds.isEmpty)

        // Also cover a committed manifest left behind when directory cleanup failed
        let committedTxId = "tx-committed-leftover"
        let committedDir = dir.appendingPathComponent("RestoreTransactions/\(committedTxId)", isDirectory: true)
        try FileManager.default.createDirectory(at: committedDir, withIntermediateDirectories: true)
        let committedManifest = RestoreTransactionManifest(txId: committedTxId, phase: .committed)
        try JSONEncoder().encode(committedManifest).write(to: committedDir.appendingPathComponent("manifest.json"))
        let cleanupReport = BackupRestorePreviewEngine.performStartupRecovery(
            in: restartedStore,
            sidecarStore: restartedSidecar,
            manualMarkerStore: restartedMarker
        )
        XCTAssertEqual(cleanupReport.recoveredTxIds, [committedTxId])
        XCTAssertFalse(FileManager.default.fileExists(atPath: committedDir.path))
    }

    func testBackup26_OverwriteInterruptedRestorePreservesOriginalData() throws {
        let dir = try makeTempDir("backup_26_crash_overwrite")
        defer { try? FileManager.default.removeItem(at: dir) }

        let defaults = UserDefaults(suiteName: "nd_b26_\(UUID().uuidString)")!
        let store = TripRecorderStore(storageDirectory: dir)
        let sidecarStore = RideTripSidecarStore(userDefaults: defaults)
        let markerStore = TripManualMarkerStore(directoryURL: dir, debounceIntervalSec: 0)

        let orig = makeLinearTrip(id: "OW-TX-1", startTs: 1_710_200_000, pointCount: 20, note: "本地原版备注")
        _ = try store.save(orig, bypassMinimumDistance: true)
        try sidecarStore.replaceMetadataThrowing(
            RideTripSidecarMetadata(tags: ["原始标签"], vehicleSnapshotName: "老车"),
            for: orig.id
        )
        let origMarker = TripManualMarker(
            id: "MK-OW-ORIG",
            tripId: orig.id,
            kind: .general,
            createdAt: 1_710_200_005,
            elapsedSec: 5,
            latitude: 31.23,
            longitude: 121.47,
            note: "原始打点"
        )
        try markerStore.importBundleThrowing(TripManualMarkerExportBundle(markers: [origMarker]))

        let backupTrip = makeLinearTrip(id: "OW-TX-1", startTs: 1_710_200_000, pointCount: 35, note: "备份新版")
        let backupSidecar = RideTripSidecarMetadata(tags: ["新标签"], vehicleSnapshotName: "新车")
        let newMarker = TripManualMarker(
            id: "MK-OW-NEW",
            tripId: orig.id,
            kind: .general,
            createdAt: 1_710_200_020,
            elapsedSec: 20,
            latitude: 31.231,
            longitude: 121.471,
            note: "新增打点"
        )
        let data = try JSONEncoder().encode(
            ExtendedTripBackupBundle(
                trips: [backupTrip],
                sidecars: [orig.id: backupSidecar],
                manualMarkers: [newMarker]
            )
        )
        let preview = BackupRestorePreviewEngine.inspectBackup(
            data: data,
            against: store,
            sidecarStore: sidecarStore,
            manualMarkerStore: markerStore
        )
        let plan = BackupRestorePlan(decisionsByTripId: [orig.id: .overwriteLocal])
        let crashReport = BackupRestorePreviewEngine.executeRestore(
            preview: preview,
            plan: plan,
            into: store,
            sidecarStore: sidecarStore,
            manualMarkerStore: markerStore,
            faultInjector: BackupRestoreFaultInjector(onSimulateCrashAfterItemIndex: 0)
        )
        XCTAssertNotNil(crashReport.txId)

        // Simulate mid-rollback crash first: marker deletion fails -> transaction stays rollbackIncomplete
        let restartedStore = TripRecorderStore(storageDirectory: dir)
        let restartedSidecar = RideTripSidecarStore(userDefaults: defaults)
        let restartedMarker = TripManualMarkerStore(directoryURL: dir, debounceIntervalSec: 0)

        let partialRecovery = BackupRestorePreviewEngine.performStartupRecovery(
            in: restartedStore,
            sidecarStore: restartedSidecar,
            manualMarkerStore: restartedMarker,
            faultInjector: BackupRestoreFaultInjector(onRollbackDeleteMarker: { _ in
                throw TripPersistenceError.outOfSpace(underlyingMessage: "simulated")
            })
        )
        XCTAssertEqual(partialRecovery.incompleteTxIds, [crashReport.txId!])

        // Next startup resumes rollback cleanly and restores original trip/sidecar/marker
        let finalRecovery = BackupRestorePreviewEngine.performStartupRecovery(
            in: restartedStore,
            sidecarStore: restartedSidecar,
            manualMarkerStore: restartedMarker
        )
        XCTAssertEqual(finalRecovery.recoveredTxIds, [crashReport.txId!])
        XCTAssertTrue(finalRecovery.incompleteTxIds.isEmpty)

        if case .valid(let restored) = restartedStore.findValidFormalTrip(sessionId: orig.id) {
            XCTAssertEqual(restored.summary.note, "本地原版备注")
            XCTAssertEqual(restored.trackPoints.count, 20)
        } else {
            XCTFail("Original trip must be restored intact")
        }
        XCTAssertEqual(restartedSidecar.metadata(for: orig.id).tags, ["原始标签"])
        XCTAssertEqual(restartedMarker.markers(forTripId: orig.id).map(\.id), ["MK-OW-ORIG"])
    }

    func testBackup27_RestoreDeletedSaveFailurePreservesTombstone() throws {
        let dir = try makeTempDir("backup_27_tombstone")
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = TripRecorderStore(storageDirectory: dir)
        let deletedDir = dir.appendingPathComponent("Deleted", isDirectory: true)
        try FileManager.default.createDirectory(at: deletedDir, withIntermediateDirectories: true)
        let tombstoneURL = deletedDir.appendingPathComponent("DEL-1.deleted")
        let rawTombstone = Data("{\"sessionId\":\"DEL-1\",\"deletedAt\":1710300000}".utf8)
        try rawTombstone.write(to: tombstoneURL)

        let backupTrip = makeLinearTrip(id: "DEL-1", startTs: 1_710_300_000, pointCount: 15)
        let data = try JSONEncoder().encode(ExtendedTripBackupBundle(trips: [backupTrip]))
        let preview = BackupRestorePreviewEngine.inspectBackup(data: data, against: store)
        XCTAssertEqual(preview.deletedLocallyItems.map(\.id), ["DEL-1"])

        let plan = BackupRestorePlan(decisionsByTripId: ["DEL-1": .restoreIgnoringLocalDeletion])
        let report = BackupRestorePreviewEngine.executeRestore(
            preview: preview,
            plan: plan,
            into: store,
            faultInjector: BackupRestoreFaultInjector(onBeforeTripSave: { _, _ in
                // P1-02 allocates a fresh UUID for DEL-1; fail that save to verify rollback + tombstone preservation.
                throw TripPersistenceError.outOfSpace(underlyingMessage: "simulated")
            })
        )
        XCTAssertTrue(report.rolledBack)
        XCTAssertFalse(report.rollbackIncomplete)
        XCTAssertTrue(store.loadAll().isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: tombstoneURL.path))
        XCTAssertEqual(try Data(contentsOf: tombstoneURL), rawTombstone)
    }

    func testBackup28_MarkerRollbackFailureKeepsManifestAndRetries() throws {
        let dir = try makeTempDir("backup_28_marker_rb")
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = TripRecorderStore(storageDirectory: dir)
        let markerStore = TripManualMarkerStore(directoryURL: dir, debounceIntervalSec: 0)

        let t1 = makeLinearTrip(id: "MRK-T1", startTs: 1_710_400_000, pointCount: 15)
        let t2 = makeLinearTrip(id: "MRK-T2", startTs: 1_710_410_000, pointCount: 15)
        let mk1 = TripManualMarker(
            id: "MK-RB-1",
            tripId: t1.id,
            kind: .general,
            createdAt: 1_710_400_005,
            elapsedSec: 5,
            latitude: 31.23,
            longitude: 121.47,
            note: "待回滚打点"
        )
        let data = try JSONEncoder().encode(ExtendedTripBackupBundle(trips: [t1, t2], manualMarkers: [mk1]))
        let preview = BackupRestorePreviewEngine.inspectBackup(data: data, against: store, manualMarkerStore: markerStore)

        let report = BackupRestorePreviewEngine.executeRestore(
            preview: preview,
            plan: .defaultSafe,
            into: store,
            manualMarkerStore: markerStore,
            faultInjector: BackupRestoreFaultInjector(
                onBeforeTripSave: { tid, _ in
                    if tid == t2.id { throw TripPersistenceError.outOfSpace(underlyingMessage: "simulated") }
                },
                onRollbackDeleteMarker: { _ in
                    throw TripPersistenceError.permissionDenied(underlyingMessage: "simulated")
                }
            )
        )
        XCTAssertTrue(report.rolledBack)
        XCTAssertTrue(report.rollbackIncomplete)
        XCTAssertNotNil(report.txId)

        let txDir = dir.appendingPathComponent("RestoreTransactions/\(report.txId!)", isDirectory: true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: txDir.appendingPathComponent("manifest.json").path))

        // After fault clears, startup recovery succeeds and removes orphan marker & tx dir
        let recoveryMarkerStore = TripManualMarkerStore(directoryURL: dir, debounceIntervalSec: 0)
        let recovery = BackupRestorePreviewEngine.performStartupRecovery(
            in: TripRecorderStore(storageDirectory: dir),
            manualMarkerStore: recoveryMarkerStore
        )
        XCTAssertEqual(recovery.recoveredTxIds, [report.txId!])
        XCTAssertTrue(recovery.incompleteTxIds.isEmpty)
        XCTAssertTrue(recoveryMarkerStore.markers(forTripId: t1.id).isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: txDir.path))
    }

    func testBackup29_LocalTripAppearsAfterPreviewNeverSilentlyOverwrites() throws {
        let dir = try makeTempDir("backup_29_toctou")
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = TripRecorderStore(storageDirectory: dir)
        let incoming1 = makeLinearTrip(id: "RACE-1", startTs: 1_710_500_000, pointCount: 20, note: "备份版本")
        let incoming2 = makeLinearTrip(id: "RACE-2", startTs: 1_710_510_000, pointCount: 20, note: "备份版本2")
        let data = try JSONEncoder().encode(ExtendedTripBackupBundle(trips: [incoming1, incoming2]))

        let preview = BackupRestorePreviewEngine.inspectBackup(data: data, against: store)
        XCTAssertEqual(preview.newItems.count, 2)

        // Mutate local state AFTER preview: conflicting trip RACE-1 + deletion tombstone RACE-2
        let localConflict = makeLinearTrip(id: "RACE-1", startTs: 1_710_500_000, pointCount: 30, note: "本地新骑行")
        _ = try store.save(localConflict, bypassMinimumDistance: true)
        let deletedDir = dir.appendingPathComponent("Deleted", isDirectory: true)
        try FileManager.default.createDirectory(at: deletedDir, withIntermediateDirectories: true)
        try Data("{\"sessionId\":\"RACE-2\",\"deletedAt\":1710510005}".utf8)
            .write(to: deletedDir.appendingPathComponent("RACE-2.deleted"))

        let report = BackupRestorePreviewEngine.executeRestore(preview: preview, plan: .defaultSafe, into: store)
        XCTAssertEqual(report.importedCount, 0)
        XCTAssertEqual(report.overwrittenCount, 0)
        XCTAssertGreaterThanOrEqual(report.skippedConflictCount, 1)
        XCTAssertGreaterThanOrEqual(report.skippedDeletedCount, 1)

        if case .valid(let localNow) = store.findValidFormalTrip(sessionId: "RACE-1") {
            XCTAssertEqual(localNow.summary.note, "本地新骑行")
            XCTAssertEqual(localNow.trackPoints.count, 30)
        } else {
            XCTFail("Local conflicting trip must never be silently overwritten")
        }
        if case .valid = store.findValidFormalTrip(sessionId: "RACE-2") {
            XCTFail("Locally deleted trip must never be resurrected by default safe restore")
        }
    }

    func testBackup30_ProductionBackupRoundTripPreservesExtendedData() throws {
        let srcDir = try makeTempDir("backup_30_src")
        let dstDir = try makeTempDir("backup_30_dst")
        defer {
            try? FileManager.default.removeItem(at: srcDir)
            try? FileManager.default.removeItem(at: dstDir)
        }

        let srcDefaults = UserDefaults(suiteName: "nd_b30_src_\(UUID().uuidString)")!
        let dstDefaults = UserDefaults(suiteName: "nd_b30_dst_\(UUID().uuidString)")!
        let srcStore = TripRecorderStore(storageDirectory: srcDir)
        let srcSidecar = RideTripSidecarStore(userDefaults: srcDefaults)
        let srcMarker = TripManualMarkerStore(directoryURL: srcDir, debounceIntervalSec: 0)

        let lineage = TripEditLineage(
            editId: "EDIT-P30",
            kind: .merged,
            editedAt: 1_710_600_100,
            sourceTripIds: ["ORIG-PARENT-1", "ORIG-PARENT-2"],
            siblingResultIds: ["PROD-1"]
        )
        let t1 = makeLinearTrip(id: "PROD-1", startTs: 1_710_600_000, pointCount: 25, note: "生产备份测试", editLineage: lineage)
        _ = try srcStore.save(t1, bypassMinimumDistance: true)
        try srcSidecar.replaceMetadataThrowing(
            RideTripSidecarMetadata(tags: ["周末", "山路"], vehicleSnapshotName: "九号E300P"),
            for: t1.id
        )
        let mk = TripManualMarker(
            id: "MK-PROD-1",
            tripId: t1.id,
            kind: .general,
            createdAt: 1_710_600_010,
            elapsedSec: 10,
            latitude: 31.23,
            longitude: 121.47,
            note: "坡顶"
        )
        try srcMarker.importBundleThrowing(TripManualMarkerExportBundle(markers: [mk]))
        let deletedDir = srcDir.appendingPathComponent("Deleted", isDirectory: true)
        try FileManager.default.createDirectory(at: deletedDir, withIntermediateDirectories: true)
        try Data("{\"sessionId\":\"PROD-DEL\",\"deletedAt\":1710600200}".utf8)
            .write(to: deletedDir.appendingPathComponent("PROD-DEL.deleted"))

        // Export via production TripArchiveTransfer API
        let exported = try TripArchiveTransfer.exportBackupBundleJSON(
            from: srcStore,
            sidecarStore: srcSidecar,
            manualMarkerStore: srcMarker,
            vehicleProfiles: ["veh-e300p": "九号E300P"],
            includeTombstones: true
        )

        let dstStore = TripRecorderStore(storageDirectory: dstDir)
        let dstSidecar = RideTripSidecarStore(userDefaults: dstDefaults)
        let dstMarker = TripManualMarkerStore(directoryURL: dstDir, debounceIntervalSec: 0)

        let preview = BackupRestorePreviewEngine.inspectBackup(
            data: exported,
            fileName: "prod.ndtrips.json",
            against: dstStore,
            sidecarStore: dstSidecar,
            manualMarkerStore: dstMarker
        )
        XCTAssertEqual(preview.bundleVersion, ExtendedTripBackupBundle.maxSupportedBundleVersion)
        XCTAssertEqual(preview.vehicleProfilesInBackup["veh-e300p"], "九号E300P")
        XCTAssertEqual(preview.deletedSessionIdsInBackup, ["PROD-DEL"])

        let report = BackupRestorePreviewEngine.executeRestore(
            preview: preview,
            plan: .defaultSafe,
            into: dstStore,
            sidecarStore: dstSidecar,
            manualMarkerStore: dstMarker
        )
        XCTAssertFalse(report.rolledBack)
        XCTAssertEqual(report.importedCount, 1)

        // Reload fresh stores from disk to verify persistence
        let reloadedStore = TripRecorderStore(storageDirectory: dstDir)
        let reloadedSidecar = RideTripSidecarStore(userDefaults: dstDefaults)
        let reloadedMarker = TripManualMarkerStore(directoryURL: dstDir, debounceIntervalSec: 0)

        if case .valid(let trip) = reloadedStore.findValidFormalTrip(sessionId: "PROD-1") {
            XCTAssertEqual(trip.summary.note, "生产备份测试")
            XCTAssertEqual(trip.trackPoints.count, 25)
            XCTAssertEqual(trip.editLineage?.kind, .merged)
        } else {
            XCTFail("Restored production trip missing")
        }
        XCTAssertEqual(reloadedSidecar.metadata(for: "PROD-1").tags, ["周末", "山路"])
        XCTAssertEqual(reloadedSidecar.metadata(for: "PROD-1").vehicleSnapshotName, "九号E300P")
        XCTAssertEqual(reloadedMarker.markers(forTripId: "PROD-1").map(\.id), ["MK-PROD-1"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: dstDir.appendingPathComponent("Deleted/PROD-DEL.deleted").path))
    }

    func testParking31_ProductionArchiveSeparatesVehicleParkingRecords() throws {
        let dir = try makeTempDir("parking_31_vehicles")
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = TripRecorderStore(storageDirectory: dir)
        let parkingStore = ParkingLocationStore(directoryURL: dir)
        let hub = CustomRideSessionHub()
        let coordinator = TripDraftCoordinator(
            sessionHub: hub,
            recorderStore: store,
            parkingLocationStore: parkingStore
        )

        func makeTrip(id: String, vehicleId: String, lat: Double, lon: Double, startTs: TimeInterval) -> RecordedTrip {
            let pts = (0..<10).map { i in
                TripTrackPoint(
                    timestamp: startTs + Double(i) * 2.0,
                    latitude: lat,
                    longitude: lon + Double(i) * 0.0005,
                    altitudeMeters: 10,
                    speedKmh: 28,
                    horizontalAccuracyMeters: 8.0
                )
            }
            let summary = CustomTripArchiveSummary(
                id: id,
                startedAt: startTs,
                endedAt: startTs + 18.0,
                distanceKm: 0.45,
                durationSec: 18.0,
                maxSpeedKmh: 28,
                avgSpeedKmh: 24,
                peakPowerWatts: 800,
                peakRegenWatts: 0,
                consumedWh: 10,
                regenWh: 0,
                avgWhPerKm: 22.2,
                maxCellDeltaMv: 10,
                maxCellTempC: 30,
                maxMosTempC: 35,
                archiveReason: "vehicle_powered_off",
                vehicleDeviceId: vehicleId
            )
            return RecordedTrip(summary: summary, trackPoints: pts)
        }

        let tripA = makeTrip(id: "PK-A", vehicleId: "veh-alpha", lat: 31.2300, lon: 121.4700, startTs: 1_710_700_000)
        let pktA = FrozenTripArchivePacket(
            sessionId: "PK-A",
            summary: tripA.summary,
            tailTrackPoints: tripA.trackPoints.enumerated().map {
                SequencedTripTrackPoint(seq: $0.offset + 1, point: $0.element)
            },
            lastFlushedSequence: 0,
            totalTrackPointCount: 10,
            reason: "vehicle_powered_off",
            frozenAt: 1_710_700_020
        )
        let tripB = makeTrip(id: "PK-B", vehicleId: "veh-beta", lat: 31.2500, lon: 121.5000, startTs: 1_710_701_000)
        let pktB = FrozenTripArchivePacket(
            sessionId: "PK-B",
            summary: tripB.summary,
            tailTrackPoints: tripB.trackPoints.enumerated().map {
                SequencedTripTrackPoint(seq: $0.offset + 1, point: $0.element)
            },
            lastFlushedSequence: 0,
            totalTrackPointCount: 10,
            reason: "vehicle_powered_off",
            frozenAt: 1_710_701_020
        )

        XCTAssertNoThrow(try coordinator.archiveFrozenPacketSync(pktA).get())
        XCTAssertNoThrow(try coordinator.archiveFrozenPacketSync(pktB).get())

        let reloaded = ParkingLocationStore(directoryURL: dir)
        let recA = reloaded.parkingLocation(forVehicleKey: "veh-alpha")
        let recB = reloaded.parkingLocation(forVehicleKey: "veh-beta")
        XCTAssertNotNil(recA)
        XCTAssertNotNil(recB)
        XCTAssertEqual(recA?.source, .powerOffConfirmed)
        XCTAssertEqual(recB?.source, .powerOffConfirmed)
        XCTAssertEqual(recA?.latitudeWGS84 ?? 0, 31.2300, accuracy: 0.001)
        XCTAssertEqual(recB?.latitudeWGS84 ?? 0, 31.2500, accuracy: 0.001)
    }

    func testParking32_ProductionCaptureRejectsPoorUnknownAndOlderFixes() throws {
        let dir = try makeTempDir("parking_32_accuracy")
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = ParkingLocationStore(directoryURL: dir)

        func makeTripWithAcc(id: String, acc: Double?, ts: TimeInterval, lat: Double) -> RecordedTrip {
            let pts = (0..<6).map { i in
                TripTrackPoint(
                    timestamp: ts + Double(i) * 3.0,
                    latitude: lat,
                    longitude: 121.47 + Double(i) * 0.0005,
                    altitudeMeters: 10,
                    speedKmh: 20,
                    horizontalAccuracyMeters: acc
                )
            }
            let summary = CustomTripArchiveSummary(
                id: id,
                startedAt: ts,
                endedAt: ts + 15.0,
                distanceKm: 0.3,
                durationSec: 15.0,
                maxSpeedKmh: 20,
                avgSpeedKmh: 18,
                peakPowerWatts: 500,
                peakRegenWatts: 0,
                consumedWh: 5,
                regenWh: 0,
                avgWhPerKm: 16.7,
                maxCellDeltaMv: 10,
                maxCellTempC: 30,
                maxMosTempC: 35,
                archiveReason: "vehicle_powered_off",
                vehicleDeviceId: "veh-1"
            )
            return RecordedTrip(summary: summary, trackPoints: pts)
        }

        // Unknown accuracy (nil) must NEVER be assumed as 15m
        let unknownCand = ParkingCaptureCandidate.fromRecordedTrip(
            makeTripWithAcc(id: "U1", acc: nil, ts: 1_710_800_000, lat: 31.20),
            vehicleKey: "veh-1",
            trigger: .ignitionPowerOff
        )
        XCTAssertTrue(unknownCand.samples.isEmpty)
        if case .success = store.recordAutoParking(candidate: unknownCand) {
            XCTFail("Unknown accuracy must be rejected")
        }

        // Poor accuracy (120m) must be rejected
        let poorCand = ParkingCaptureCandidate.fromRecordedTrip(
            makeTripWithAcc(id: "P1", acc: 120.0, ts: 1_710_800_100, lat: 31.21),
            vehicleKey: "veh-1",
            trigger: .ignitionPowerOff
        )
        if case .success = store.recordAutoParking(candidate: poorCand) {
            XCTFail("Poor accuracy must be rejected")
        }

        // Uncertain accuracy (50m) accepted with isUncertainAccuracy == true
        let uncCand = ParkingCaptureCandidate.fromRecordedTrip(
            makeTripWithAcc(id: "UNC1", acc: 50.0, ts: 1_710_800_200, lat: 31.22),
            vehicleKey: "veh-1",
            trigger: .ignitionPowerOff
        )
        let uncRec = try store.recordAutoParking(candidate: uncCand).get()
        XCTAssertTrue(uncRec.isUncertainAccuracy)

        // Newer high-accuracy fix succeeds
        let goodCand = ParkingCaptureCandidate.fromRecordedTrip(
            makeTripWithAcc(id: "G1", acc: 6.0, ts: 1_710_800_500, lat: 31.23),
            vehicleKey: "veh-1",
            trigger: .ignitionPowerOff
        )
        let goodRec = try store.recordAutoParking(candidate: goodCand).get()
        XCTAssertFalse(goodRec.isUncertainAccuracy)

        // Older delayed archive must NOT overwrite newer auto fix
        let olderCand = ParkingCaptureCandidate.fromRecordedTrip(
            makeTripWithAcc(id: "OLD1", acc: 5.0, ts: 1_710_800_300, lat: 31.19),
            vehicleKey: "veh-1",
            trigger: .ignitionPowerOff
        )
        if case .success = store.recordAutoParking(candidate: olderCand) {
            XCTFail("Older auto fix must not overwrite newer parking record")
        }
        XCTAssertEqual(store.parkingLocation(forVehicleKey: "veh-1")?.latitudeWGS84 ?? 0, 31.23, accuracy: 1e-4)

        // User manual override must not be overwritten by older auto fix
        _ = try store.setManualParkingLocation(
            vehicleKey: "veh-1",
            latitudeWGS84: 31.26,
            longitudeWGS84: 121.52,
            parkedAt: 1_710_800_900
        ).get()
        if case .success = store.recordAutoParking(candidate: goodCand) {
            XCTFail("Older auto fix must not overwrite manual override")
        }
        XCTAssertEqual(store.parkingLocation(forVehicleKey: "veh-1")?.source, .manualOverride)
    }

    func testBackup33_CSVPreviewAndSegmentedRestoreRoundTrip() throws {
        let dir = try makeTempDir("backup_33_csv")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = TripRecorderStore(storageDirectory: dir)

        // UTF-8 BOM + CRLF + two distinct segments (privacy zone gap)
        let bom = "\u{FEFF}"
        let csvText = bom + [
            "segment_index,timestamp,latitude,longitude,altitude_m,speed_kmh,power_w,voltage_v,current_a,soc_percent",
            "0,1710900000,31.2300,121.4700,12,25,600,72.0,-8.3,85",
            "0,1710900005,31.2300,121.4705,12,26,620,71.9,-8.6,85",
            "1,1710900600,31.2350,121.4800,15,24,580,71.5,-8.1,80",
            "1,1710900605,31.2350,121.4805,15,25,590,71.4,-8.2,80"
        ].joined(separator: "\r\n")

        let preview = BackupRestorePreviewEngine.inspectBackup(
            data: Data(csvText.utf8),
            fileName: "segmented.csv",
            against: store
        )
        XCTAssertEqual(preview.detectedFormat, "csv")
        XCTAssertEqual(preview.newItems.count, 1)
        XCTAssertTrue(store.loadAll().isEmpty, "CSV preview must perform zero writes")

        let report = BackupRestorePreviewEngine.executeRestore(preview: preview, plan: .defaultSafe, into: store)
        XCTAssertEqual(report.importedCount, 1)
        let restored = store.loadAll()
        XCTAssertEqual(restored.count, 1)
        XCTAssertEqual(restored.first?.segments?.count, 2, "CSV segments must remain split across privacy gap")
        // Duration must NOT count the 595s gap across segments
        XCTAssertLessThan(restored.first?.summary.durationSec ?? 999, 60.0)

        // Empty CSV & invalid header CSV report explicit errors without crashing
        let emptyPreview = BackupRestorePreviewEngine.inspectBackup(data: Data(), fileName: "empty.csv", against: store)
        XCTAssertEqual(emptyPreview.corruptedOrUnsupportedItems.count, 1)
        let badHeader = Data("foo,bar\r\n1,2\r\n".utf8)
        let badPreview = BackupRestorePreviewEngine.inspectBackup(data: badHeader, fileName: "bad.csv", against: store)
        XCTAssertEqual(badPreview.corruptedOrUnsupportedItems.count, 1)
    }

    func testBackup34_MalformedMixedJSONEntriesNeverCrashOrLoseValidItems() throws {
        let dir = try makeTempDir("backup_34_malformed")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = TripRecorderStore(storageDirectory: dir)

        let validTrip = makeLinearTrip(id: "GOOD-JSON-1", startTs: 1_710_950_000, pointCount: 12)
        let validTripObj = try JSONSerialization.jsonObject(with: JSONEncoder().encode(validTrip))
        let bundleDict: [String: Any] = [
            "bundleVersion": 2,
            "exportedAt": 1_710_950_100.0,
            "sourcePlatform": "ios",
            "trips": [
                validTripObj,
                NSNull(),
                42,
                "not-a-trip",
                true,
                [],
                [:] as [String: Any],
                ["summary": ["id": "MISSING-FIELDS"]]
            ]
        ]
        let malformedData = try JSONSerialization.data(withJSONObject: bundleDict)

        let preview = BackupRestorePreviewEngine.inspectBackup(
            data: malformedData,
            fileName: "mixed.ndtrips.json",
            against: store
        )
        XCTAssertEqual(preview.newItems.map(\.id), ["GOOD-JSON-1"])
        XCTAssertEqual(preview.corruptedOrUnsupportedItems.count, 7)
        XCTAssertTrue(store.loadAll().isEmpty, "Preview must perform zero writes")
    }

    // MARK: - Batch 2 Second Re-Review Regressions (35–42)

    func testBackup35_CommittedManifestWriteENOSPCNeverReportsSuccess() throws {
        let dir = try makeTempDir("backup_35_commit_enospc")
        defer { try? FileManager.default.removeItem(at: dir) }

        let defaults = UserDefaults(suiteName: "nd_b35_\(UUID().uuidString)")!
        let store = TripRecorderStore(storageDirectory: dir)
        let sidecarStore = RideTripSidecarStore(userDefaults: defaults)
        let markerStore = TripManualMarkerStore(directoryURL: dir, debounceIntervalSec: 0)
        let syncGate = BackupRestoreSyncGate()

        let t1 = makeLinearTrip(id: "COMMIT-FAIL-1", startTs: 1_711_000_000, pointCount: 15, note: "不应落盘")
        let sc1 = RideTripSidecarMetadata(tags: ["测试"])
        let mk1 = TripManualMarker(
            id: "MK-COMMIT-FAIL-1",
            tripId: t1.id,
            kind: .general,
            createdAt: 1_711_000_005,
            elapsedSec: 5,
            latitude: 31.23,
            longitude: 121.47,
            note: "不应残留"
        )
        let data = try JSONEncoder().encode(
            ExtendedTripBackupBundle(trips: [t1], sidecars: [t1.id: sc1], manualMarkers: [mk1])
        )
        let preview = BackupRestorePreviewEngine.inspectBackup(
            data: data,
            against: store,
            sidecarStore: sidecarStore,
            manualMarkerStore: markerStore
        )

        let report = BackupRestorePreviewEngine.executeRestore(
            preview: preview,
            plan: .defaultSafe,
            into: store,
            sidecarStore: sidecarStore,
            manualMarkerStore: markerStore,
            syncGate: syncGate,
            faultInjector: BackupRestoreFaultInjector(onBeforeCommitManifestWrite: {
                throw TripPersistenceError.outOfSpace(underlyingMessage: "simulated ENOSPC on commit manifest")
            })
        )

        // Must NEVER report success when `.committed` manifest fails to persist
        XCTAssertTrue(report.rolledBack)
        XCTAssertFalse(report.rollbackIncomplete)
        XCTAssertFalse(report.committedDirCleanupPending)
        XCTAssertEqual(report.importedCount, 0)
        XCTAssertEqual(report.importedIds, [])
        XCTAssertGreaterThanOrEqual(report.failedCount, 1)
        XCTAssertFalse(report.errors.isEmpty)

        // Restart stores & run startup recovery -> zero half-baked data left behind
        let restartedStore = TripRecorderStore(storageDirectory: dir)
        let restartedSidecar = RideTripSidecarStore(userDefaults: defaults)
        let restartedMarker = TripManualMarkerStore(directoryURL: dir, debounceIntervalSec: 0)
        let recovery = BackupRestorePreviewEngine.performStartupRecovery(
            in: restartedStore,
            sidecarStore: restartedSidecar,
            manualMarkerStore: restartedMarker,
            syncGate: syncGate
        )
        XCTAssertTrue(recovery.blockingIncompleteTxIds.isEmpty)
        XCTAssertTrue(restartedStore.loadAll().isEmpty)
        XCTAssertTrue(restartedSidecar.allMetadata().isEmpty)
        XCTAssertTrue(restartedMarker.markers(forTripId: t1.id).isEmpty)
    }

    func testBackup36_CommittedManifestPersistedButCleanupFailsCleansOnRestart() throws {
        let dir = try makeTempDir("backup_36_cleanup_pending")
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = TripRecorderStore(storageDirectory: dir)
        let syncGate = BackupRestoreSyncGate()
        let t1 = makeLinearTrip(id: "COMMIT-CLEANUP-1", startTs: 1_711_050_000, pointCount: 18, note: "已提交保留")
        let data = try JSONEncoder().encode(ExtendedTripBackupBundle(trips: [t1]))
        let preview = BackupRestorePreviewEngine.inspectBackup(data: data, against: store)

        let report = BackupRestorePreviewEngine.executeRestore(
            preview: preview,
            plan: .defaultSafe,
            into: store,
            syncGate: syncGate,
            faultInjector: BackupRestoreFaultInjector(onCommittedDirCleanup: {
                throw TripPersistenceError.permissionDenied(underlyingMessage: "simulated cleanup fail")
            })
        )

        XCTAssertFalse(report.rolledBack)
        XCTAssertFalse(report.rollbackIncomplete)
        XCTAssertTrue(report.committedDirCleanupPending)
        XCTAssertEqual(report.importedCount, 1)
        XCTAssertEqual(report.importedIds, ["COMMIT-CLEANUP-1"])
        let txId = try XCTUnwrap(report.txId)
        let txDir = dir.appendingPathComponent("RestoreTransactions/\(txId)", isDirectory: true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: txDir.appendingPathComponent("manifest.json").path))

        // First restart: cleanup still fails -> marked committedCleanupPendingTxIds, NEVER blocks cloud sync
        let restartedStore = TripRecorderStore(storageDirectory: dir)
        let pendingRecovery = BackupRestorePreviewEngine.performStartupRecovery(
            in: restartedStore,
            syncGate: syncGate,
            faultInjector: BackupRestoreFaultInjector(onCommittedDirCleanup: {
                throw TripPersistenceError.permissionDenied(underlyingMessage: "still locked")
            })
        )
        XCTAssertTrue(pendingRecovery.blockingIncompleteTxIds.isEmpty)
        XCTAssertEqual(pendingRecovery.committedCleanupPendingTxIds, [txId])
        XCTAssertFalse(syncGate.isStartupRecoveryBlocked())
        if case .failure = syncGate.canRunCloudSync() {
            XCTFail("committedCleanupPending must NOT block cloud sync")
        }

        // Second restart: cleanup succeeds -> directory removed, data intact, no rollback or duplication
        let finalRecovery = BackupRestorePreviewEngine.performStartupRecovery(
            in: restartedStore,
            syncGate: syncGate
        )
        XCTAssertEqual(finalRecovery.recoveredTxIds, [txId])
        XCTAssertTrue(finalRecovery.blockingIncompleteTxIds.isEmpty)
        XCTAssertTrue(finalRecovery.committedCleanupPendingTxIds.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: txDir.path))
        XCTAssertEqual(restartedStore.loadAll().map(\.id), ["COMMIT-CLEANUP-1"])
    }

    func testBackup37_RestoreCloudDeletedTripSurvivesSubsequentRealSync() throws {
        let localDir = try makeTempDir("backup_37_local")
        let cloudDir = try makeTempDir("backup_37_cloud")
        defer {
            try? FileManager.default.removeItem(at: localDir)
            try? FileManager.default.removeItem(at: cloudDir)
        }

        let defaults = UserDefaults(suiteName: "nd_b37_\(UUID().uuidString)")!
        let markerDir = localDir.appendingPathComponent("ManualMarkers", isDirectory: true)
        let store = TripRecorderStore(storageDirectory: localDir)
        let sidecarStore = RideTripSidecarStore(userDefaults: defaults)
        let markerStore = TripManualMarkerStore(directoryURL: markerDir, debounceIntervalSec: 0)
        let outbox = TripSyncOutboxStore(storageDirectory: localDir)
        let syncGate = BackupRestoreSyncGate()
        let scopeId = "scope-37"

        // 1. Create trip A with sidecar + marker, export backup, and sync to cloud
        let tripA = makeLinearTrip(id: "CLOUD-DEL-A", startTs: 1_711_100_000, pointCount: 22, note: "云端删除后恢复")
        _ = try store.save(tripA, bypassMinimumDistance: true)
        try sidecarStore.replaceMetadataThrowing(
            RideTripSidecarMetadata(tags: ["长途"], vehicleSnapshotName: "E300P"),
            for: tripA.id
        )
        let mkA = TripManualMarker(
            id: "MK-CLOUD-DEL-A",
            tripId: tripA.id,
            kind: .scenic,
            createdAt: 1_711_100_010,
            elapsedSec: 10,
            latitude: 31.23,
            longitude: 121.47,
            note: "江边"
        )
        try markerStore.importBundleThrowing(TripManualMarkerExportBundle(markers: [mkA]))

        let backupData = try BackupRestorePreviewEngine.exportExtendedBackupBundleJSON(
            from: store,
            sidecarStore: sidecarStore,
            manualMarkerStore: markerStore,
            includeTombstones: true
        )

        let firstSync = TripFolderSyncEngine.syncNow(
            localStore: store,
            folderURL: cloudDir,
            outboxStore: outbox,
            syncScopeId: scopeId,
            syncGate: syncGate
        )
        XCTAssertEqual(firstSync.pushedCount, 1)

        // 2. Delete trip A locally and push deletion to cloud (cloud retains Deleted/CLOUD-DEL-A.deleted)
        try store.delete(tripId: tripA.id, notifySyncHooks: false)
        try TripFolderSyncEngine.pushDeletion(sessionId: tripA.id, to: cloudDir)
        let deletedDir = localDir.appendingPathComponent("Deleted", isDirectory: true)
        try FileManager.default.createDirectory(at: deletedDir, withIntermediateDirectories: true)
        try Data("{\"sessionId\":\"CLOUD-DEL-A\",\"deletedAt\":1711100500}".utf8)
            .write(to: deletedDir.appendingPathComponent("CLOUD-DEL-A.deleted"))
        _ = TripFolderSyncEngine.syncNow(
            localStore: store,
            folderURL: cloudDir,
            outboxStore: outbox,
            syncScopeId: scopeId,
            syncGate: syncGate
        )
        XCTAssertTrue(store.loadAll().isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: cloudDir.appendingPathComponent("Deleted/CLOUD-DEL-A.deleted").path))

        // 3. Explicitly restore A from backup -> must allocate fresh UUID & preserve original tombstones
        let preview = BackupRestorePreviewEngine.inspectBackup(
            data: backupData,
            against: store,
            sidecarStore: sidecarStore,
            manualMarkerStore: markerStore,
            outboxStore: outbox,
            activeSyncScopeId: scopeId
        )
        XCTAssertEqual(preview.deletedLocallyItems.map(\.id), ["CLOUD-DEL-A"])

        let plan = BackupRestorePlan(decisionsByTripId: ["CLOUD-DEL-A": .restoreIgnoringLocalDeletion])
        let restoreReport = BackupRestorePreviewEngine.executeRestore(
            preview: preview,
            plan: plan,
            into: store,
            sidecarStore: sidecarStore,
            manualMarkerStore: markerStore,
            outboxStore: outbox,
            activeSyncScopeId: scopeId,
            syncGate: syncGate
        )
        XCTAssertFalse(restoreReport.rolledBack)
        XCTAssertEqual(restoreReport.importedCount, 1)
        let restoredNewId = try XCTUnwrap(restoreReport.importedIds.first)
        XCTAssertNotEqual(restoredNewId, "CLOUD-DEL-A")
        XCTAssertTrue(FileManager.default.fileExists(atPath: deletedDir.appendingPathComponent("CLOUD-DEL-A.deleted").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: cloudDir.appendingPathComponent("Deleted/CLOUD-DEL-A.deleted").path))

        // 4. Run real cloud sync again -> restored trip MUST survive & upload under new UUID!
        let postRestoreSync = TripFolderSyncEngine.syncNow(
            localStore: store,
            folderURL: cloudDir,
            outboxStore: outbox,
            syncScopeId: scopeId,
            syncGate: syncGate
        )
        XCTAssertEqual(postRestoreSync.deletedLocalCount, 0)
        XCTAssertEqual(postRestoreSync.pushedCount, 1)

        // 5. Restart stores -> restored trip, sidecar, and remapped marker remain intact
        let restartedStore = TripRecorderStore(storageDirectory: localDir)
        let restartedSidecar = RideTripSidecarStore(userDefaults: defaults)
        let restartedMarker = TripManualMarkerStore(directoryURL: markerDir, debounceIntervalSec: 0)
        guard case .valid(let survivingTrip) = restartedStore.findValidFormalTrip(sessionId: restoredNewId) else {
            return XCTFail("Restored trip must survive real cloud sync and restart")
        }
        XCTAssertEqual(survivingTrip.summary.note, "云端删除后恢复")
        XCTAssertEqual(survivingTrip.editLineage?.restoredFromTripId, "CLOUD-DEL-A")
        XCTAssertEqual(restartedSidecar.metadata(for: restoredNewId).tags, ["长途"])
        XCTAssertEqual(restartedMarker.markers(forTripId: restoredNewId).count, 1)
        XCTAssertEqual(restartedMarker.markers(forTripId: restoredNewId).first?.note, "江边")
    }

    func testBackup38_FailClosedOnTripTombstoneAndOutboxReadFailures() throws {
        let trip = makeLinearTrip(id: "FC-TRIP-1", startTs: 1_711_200_000, pointCount: 15, note: "备份内容")
        let bundleData = try JSONEncoder().encode(ExtendedTripBackupBundle(trips: [trip]))

        // Case 1: Local formal trip file is corrupted -> inspectBackup & defaultSafe MUST refuse overwrite
        do {
            let dir = try makeTempDir("backup_38_corrupt_trip")
            defer { try? FileManager.default.removeItem(at: dir) }
            let store = TripRecorderStore(storageDirectory: dir)
            let savedURL = try XCTUnwrap(try store.save(trip, bypassMinimumDistance: true))
            let badBytes = Data("{corrupted_local_trip".utf8)
            try badBytes.write(to: savedURL)

            let preview = BackupRestorePreviewEngine.inspectBackup(data: bundleData, against: store)
            XCTAssertTrue(preview.newItems.isEmpty)
            XCTAssertEqual(preview.corruptedOrUnsupportedItems.map(\.id), ["FC-TRIP-1"])
            let report = BackupRestorePreviewEngine.executeRestore(preview: preview, plan: .defaultSafe, into: store)
            XCTAssertEqual(report.importedCount, 0)
            XCTAssertEqual(try Data(contentsOf: savedURL), badBytes)
        }

        // Case 2: Local formal trip read I/O failure -> Fail-Closed
        do {
            let dir = try makeTempDir("backup_38_iofail_trip")
            defer { try? FileManager.default.removeItem(at: dir) }
            let fs = FaultInjectingTripFileSystem()
            let store = TripRecorderStore(storageDirectory: dir, fileSystem: fs)
            let savedURL = try XCTUnwrap(try store.save(trip, bypassMinimumDistance: true))
            fs.failReadURLPredicate = { url in
                if url.lastPathComponent == savedURL.lastPathComponent {
                    return NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES), userInfo: [NSLocalizedDescriptionKey: "EACCES"])
                }
                return nil
            }
            let preview = BackupRestorePreviewEngine.inspectBackup(data: bundleData, against: store)
            XCTAssertTrue(preview.newItems.isEmpty)
            XCTAssertEqual(preview.corruptedOrUnsupportedItems.map(\.id), ["FC-TRIP-1"])
        }

        // Case 3: Tombstone read I/O failure -> Fail-Closed (never treat unreadable tombstones as empty)
        do {
            let dir = try makeTempDir("backup_38_tombstone_io")
            defer { try? FileManager.default.removeItem(at: dir) }
            let fs = FaultInjectingTripFileSystem()
            let store = TripRecorderStore(storageDirectory: dir, fileSystem: fs)
            let deletedDir = dir.appendingPathComponent("Deleted", isDirectory: true)
            try FileManager.default.createDirectory(at: deletedDir, withIntermediateDirectories: true)
            try Data("{\"sessionId\":\"FC-TRIP-1\",\"deletedAt\":1711200050}".utf8)
                .write(to: deletedDir.appendingPathComponent("FC-TRIP-1.deleted"))
            fs.failReadURLPredicate = { url in
                if url.path.contains("/Deleted/") {
                    return NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES), userInfo: [NSLocalizedDescriptionKey: "EACCES"])
                }
                return nil
            }
            let preview = BackupRestorePreviewEngine.inspectBackup(data: bundleData, against: store)
            XCTAssertTrue(preview.newItems.isEmpty)
            XCTAssertEqual(preview.corruptedOrUnsupportedItems.map(\.id), ["FC-TRIP-1"])
            XCTAssertFalse(preview.associatedDataWarnings.isEmpty)
        }

        // Case 4: Outbox read failure -> Fail-Closed
        do {
            let dir = try makeTempDir("backup_38_outbox_io")
            defer { try? FileManager.default.removeItem(at: dir) }
            let fs = FaultInjectingTripFileSystem()
            let store = TripRecorderStore(storageDirectory: dir, fileSystem: fs)
            let outbox = TripSyncOutboxStore(storageDirectory: dir, fileSystem: fs)
            let pendingScopeDir = dir
                .appendingPathComponent("SyncPendingDeletions", isDirectory: true)
                .appendingPathComponent("scope-38", isDirectory: true)
            try FileManager.default.createDirectory(at: pendingScopeDir, withIntermediateDirectories: true)
            try Data("{\"sessionId\":\"FC-TRIP-1\"}".utf8)
                .write(to: pendingScopeDir.appendingPathComponent("FC-TRIP-1.pending"))
            fs.failReadURLPredicate = { url in
                if url.path.contains("SyncPendingDeletions") || url.path.contains("SyncConfirmedDeletions") {
                    return NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES), userInfo: [NSLocalizedDescriptionKey: "EACCES"])
                }
                return nil
            }
            let preview = BackupRestorePreviewEngine.inspectBackup(
                data: bundleData,
                against: store,
                outboxStore: outbox,
                activeSyncScopeId: "scope-38"
            )
            XCTAssertTrue(preview.newItems.isEmpty)
            XCTAssertEqual(preview.corruptedOrUnsupportedItems.map(\.id), ["FC-TRIP-1"])
        }
    }

    func testBackup39_ConcurrentLocalInsertAfterPreviewBeforeAtomicSaveNeverOverwrites() throws {
        let dir = try makeTempDir("backup_39_atomic_cas")
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = TripRecorderStore(storageDirectory: dir)
        let backupTrip = makeLinearTrip(id: "CAS-RACE-1", startTs: 1_711_300_000, pointCount: 15, note: "备份旧内容")
        let concurrentLocal = makeLinearTrip(id: "CAS-RACE-1", startTs: 1_711_300_000, pointCount: 28, note: "并发新骑行内容")
        let data = try JSONEncoder().encode(ExtendedTripBackupBundle(trips: [backupTrip]))

        let preview = BackupRestorePreviewEngine.inspectBackup(data: data, against: store)
        XCTAssertEqual(preview.newItems.map(\.id), ["CAS-RACE-1"])

        // Inject concurrent local insert AFTER batch pre-validation, RIGHT BEFORE atomic saveIfNotExists
        let report = BackupRestorePreviewEngine.executeRestore(
            preview: preview,
            plan: .defaultSafe,
            into: store,
            faultInjector: BackupRestoreFaultInjector(onBeforeAtomicSave: { _ in
                _ = try? store.save(concurrentLocal, bypassMinimumDistance: true)
            })
        )

        XCTAssertTrue(report.rolledBack)
        XCTAssertEqual(report.importedCount, 0)
        XCTAssertGreaterThanOrEqual(report.failedCount, 1)
        guard case .valid(let localNow) = store.findValidFormalTrip(sessionId: "CAS-RACE-1") else {
            return XCTFail("Concurrently inserted local trip must survive intact")
        }
        XCTAssertEqual(localNow.summary.note, "并发新骑行内容")
        XCTAssertEqual(localNow.trackPoints.count, 28)
    }

    func testBackup40_StartupIncompleteRollbackBlocksCloudSyncUntilRecovered() throws {
        let localDir = try makeTempDir("backup_40_local")
        let cloudDir = try makeTempDir("backup_40_cloud")
        defer {
            try? FileManager.default.removeItem(at: localDir)
            try? FileManager.default.removeItem(at: cloudDir)
        }

        let markerDir = localDir.appendingPathComponent("ManualMarkers", isDirectory: true)
        let store = TripRecorderStore(storageDirectory: localDir)
        let markerStore = TripManualMarkerStore(directoryURL: markerDir, debounceIntervalSec: 0)
        let syncGate = BackupRestoreSyncGate()

        let t1 = makeLinearTrip(id: "GATE-TX-1", startTs: 1_711_400_000, pointCount: 15)
        let mk1 = TripManualMarker(
            id: "MK-GATE-1",
            tripId: t1.id,
            kind: .general,
            createdAt: 1_711_400_005,
            elapsedSec: 5,
            latitude: 31.23,
            longitude: 121.47,
            note: "待回滚"
        )
        let data = try JSONEncoder().encode(ExtendedTripBackupBundle(trips: [t1], manualMarkers: [mk1]))
        let preview = BackupRestorePreviewEngine.inspectBackup(data: data, against: store, manualMarkerStore: markerStore)

        // Simulate crash mid-restore
        let crashReport = BackupRestorePreviewEngine.executeRestore(
            preview: preview,
            plan: .defaultSafe,
            into: store,
            manualMarkerStore: markerStore,
            syncGate: syncGate,
            faultInjector: BackupRestoreFaultInjector(onSimulateCrashAfterItemIndex: 0)
        )
        XCTAssertNotNil(crashReport.txId)

        // Startup recovery fails to delete marker -> blockingIncompleteTxIds non-empty -> syncGate BLOCKS cloud sync
        let failedRecovery = BackupRestorePreviewEngine.performStartupRecovery(
            in: store,
            manualMarkerStore: markerStore,
            syncGate: syncGate,
            faultInjector: BackupRestoreFaultInjector(onRollbackDeleteMarker: { _ in
                throw TripPersistenceError.permissionDenied(underlyingMessage: "locked")
            })
        )
        XCTAssertEqual(failedRecovery.blockingIncompleteTxIds, [crashReport.txId!])
        XCTAssertTrue(syncGate.isStartupRecoveryBlocked())

        // Cloud sync MUST be refused by TripFolderSyncEngine
        let blockedSync = TripFolderSyncEngine.syncNow(localStore: store, folderURL: cloudDir, syncGate: syncGate)
        XCTAssertEqual(blockedSync.pushedCount, 0)
        XCTAssertFalse(blockedSync.errors.isEmpty)

        // Clear fault and retry startup recovery -> gate unlocks and cloud sync resumes normally
        let okRecovery = BackupRestorePreviewEngine.performStartupRecovery(
            in: store,
            manualMarkerStore: markerStore,
            syncGate: syncGate
        )
        XCTAssertTrue(okRecovery.blockingIncompleteTxIds.isEmpty)
        XCTAssertFalse(syncGate.isStartupRecoveryBlocked())
        if case .failure = syncGate.canRunCloudSync() {
            XCTFail("Sync gate must unlock after recovery succeeds")
        }

        let legitimateTrip = makeLinearTrip(id: "GATE-LEGIT-1", startTs: 1_711_410_000, pointCount: 15)
        _ = try store.save(legitimateTrip, bypassMinimumDistance: true)
        let resumedSync = TripFolderSyncEngine.syncNow(localStore: store, folderURL: cloudDir, syncGate: syncGate)
        XCTAssertEqual(resumedSync.pushedCount, 1)
        XCTAssertTrue(resumedSync.errors.isEmpty)
    }

    func testBackup41_ConcurrentSyncDuringActiveRestoreCannotLeakUncommittedData() throws {
        let localDir = try makeTempDir("backup_41_local")
        let cloudDir = try makeTempDir("backup_41_cloud")
        defer {
            try? FileManager.default.removeItem(at: localDir)
            try? FileManager.default.removeItem(at: cloudDir)
        }

        let store = TripRecorderStore(storageDirectory: localDir)
        let syncGate = BackupRestoreSyncGate()

        let t1 = makeLinearTrip(id: "UNCOMMITTED-1", startTs: 1_711_500_000, pointCount: 15)
        let t2 = makeLinearTrip(id: "UNCOMMITTED-2", startTs: 1_711_510_000, pointCount: 15)
        let data = try JSONEncoder().encode(ExtendedTripBackupBundle(trips: [t1, t2]))
        let preview = BackupRestorePreviewEngine.inspectBackup(data: data, against: store)

        final class SyncCapture: @unchecked Sendable {
            var report: TripFolderSyncReport?
        }
        let capture = SyncCapture()

        // After t1 is written (uncommitted!), trigger a concurrent cloud sync, then fail t2 so the restore rolls back
        let restoreReport = BackupRestorePreviewEngine.executeRestore(
            preview: preview,
            plan: .defaultSafe,
            into: store,
            syncGate: syncGate,
            faultInjector: BackupRestoreFaultInjector(
                onBeforeTripSave: { tripId, _ in
                    if tripId == "UNCOMMITTED-2" {
                        throw TripPersistenceError.outOfSpace(underlyingMessage: "force rollback")
                    }
                },
                onAfterTripSaveBeforeCommit: { _, idx in
                    if idx == 0 {
                        capture.report = TripFolderSyncEngine.syncNow(
                            localStore: store,
                            folderURL: cloudDir,
                            syncGate: syncGate
                        )
                    }
                }
            )
        )

        XCTAssertTrue(restoreReport.rolledBack)
        let midSync = try XCTUnwrap(capture.report)
        XCTAssertEqual(midSync.pushedCount, 0, "Sync during active restore MUST be blocked by BackupRestoreSyncGate")
        XCTAssertFalse(midSync.errors.isEmpty)

        // Verify cloud folder contains ZERO leaked uncommitted trip files
        let cloudFiles = (try? FileManager.default.contentsOfDirectory(atPath: cloudDir.path)) ?? []
        XCTAssertFalse(cloudFiles.contains(where: { $0.hasSuffix(".json") }), "Uncommitted trip must NEVER leak to cloud")
        XCTAssertTrue(store.loadAll().isEmpty)
    }

    func testBackup42_StandaloneVehicleProfileBackupRestoreAndRollbackAcrossRestart() throws {
        let srcDir = try makeTempDir("backup_42_src")
        let dstDir = try makeTempDir("backup_42_dst")
        defer {
            try? FileManager.default.removeItem(at: srcDir)
            try? FileManager.default.removeItem(at: dstDir)
        }

        // 1. Source device has standalone vehicle profiles WITHOUT any sidecar or trip
        let srcStore = TripRecorderStore(storageDirectory: srcDir)
        let srcProfiles = VehicleProfileRegistryStore(directoryURL: srcDir)
        try srcProfiles.upsertThrowing(VehicleProfileRecord(vehicleKey: "NB-E300P-001", displayName: "主力通勤E300P", updatedAt: 1_711_600_000))
        try srcProfiles.upsertThrowing(VehicleProfileRecord(vehicleKey: "NB-M95C-002", displayName: "周末买菜M95C", updatedAt: 1_711_600_010))

        let exported = try TripArchiveTransfer.exportBackupBundleJSON(
            from: srcStore,
            vehicleProfileStore: srcProfiles,
            includeTombstones: true
        )

        // 2. Fresh target device with NO sidecar, plus one pre-existing conflicting local custom name
        let dstStore = TripRecorderStore(storageDirectory: dstDir)
        let dstProfiles = VehicleProfileRegistryStore(directoryURL: dstDir)
        try dstProfiles.upsertThrowing(VehicleProfileRecord(vehicleKey: "NB-M95C-002", displayName: "本地自定义名称", updatedAt: 1_711_600_100))

        let preview = BackupRestorePreviewEngine.inspectBackup(data: exported, against: dstStore)
        XCTAssertEqual(preview.vehicleProfilesInBackup["NB-E300P-001"], "主力通勤E300P")
        XCTAssertEqual(preview.vehicleProfilesInBackup["NB-M95C-002"], "周末买菜M95C")

        // 3. Default safe plan restores missing profile and preserves conflicting local custom name
        let report = BackupRestorePreviewEngine.executeRestore(
            preview: preview,
            plan: .defaultSafe,
            into: dstStore,
            vehicleProfileStore: dstProfiles
        )
        XCTAssertFalse(report.rolledBack)
        XCTAssertEqual(report.restoredVehicleProfileCount, 1)

        // Restart fresh registry store from disk -> verify persistence without any sidecar
        let restartedProfiles = VehicleProfileRegistryStore(directoryURL: dstDir)
        XCTAssertEqual(restartedProfiles.displayName(for: "nb-e300p-001"), "主力通勤E300P")
        XCTAssertEqual(restartedProfiles.displayName(for: "NB-M95C-002"), "本地自定义名称")

        // 4. Transactional rollback: explicit overwrite fails mid-flight -> original local custom name restored cleanly
        let rbDir = try makeTempDir("backup_42_rb")
        defer { try? FileManager.default.removeItem(at: rbDir) }
        let rbStore = TripRecorderStore(storageDirectory: rbDir)
        let rbProfiles = VehicleProfileRegistryStore(directoryURL: rbDir)
        try rbProfiles.upsertThrowing(VehicleProfileRecord(vehicleKey: "NB-E300P-001", displayName: "原始本地车名", updatedAt: 1_711_600_200))

        let rbPreview = BackupRestorePreviewEngine.inspectBackup(data: exported, against: rbStore)
        let overwritePlan = BackupRestorePlan(overwriteExistingVehicleProfiles: true)
        let rbReport = BackupRestorePreviewEngine.executeRestore(
            preview: rbPreview,
            plan: overwritePlan,
            into: rbStore,
            vehicleProfileStore: rbProfiles,
            faultInjector: BackupRestoreFaultInjector(onBeforeVehicleProfileSave: { key in
                if key == "NB-M95C-002" {
                    throw TripPersistenceError.outOfSpace(underlyingMessage: "simulated ENOSPC on 2nd profile")
                }
            })
        )
        XCTAssertTrue(rbReport.rolledBack)
        XCTAssertFalse(rbReport.rollbackIncomplete)
        let reloadedRbProfiles = VehicleProfileRegistryStore(directoryURL: rbDir)
        XCTAssertEqual(reloadedRbProfiles.displayName(for: "NB-E300P-001"), "原始本地车名")
        XCTAssertNil(reloadedRbProfiles.displayName(for: "NB-M95C-002"))
    }

    // MARK: - Third Independent Review Regression Tests (Tests 43–49)

    func testBackup43_CrashAfterFirstOverwritePreservesUnprocessedPlannedTrips() throws {
        let dir = try makeTempDir("backup_43_crash_partial_overwrite")
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = TripRecorderStore(storageDirectory: dir)
        let origA = makeLinearTrip(id: "OW-TRIP-A", startTs: 1_711_700_000, pointCount: 14, note: "本地原A")
        let origB = makeLinearTrip(id: "OW-TRIP-B", startTs: 1_711_710_000, pointCount: 16, note: "本地原B")
        let origC = makeLinearTrip(id: "OW-TRIP-C", startTs: 1_711_720_000, pointCount: 18, note: "本地原C")
        _ = try store.save(origA, bypassMinimumDistance: true)
        _ = try store.save(origB, bypassMinimumDistance: true)
        _ = try store.save(origC, bypassMinimumDistance: true)

        let bakA = makeLinearTrip(id: "OW-TRIP-A", startTs: 1_711_700_000, pointCount: 24, note: "备份A")
        let bakB = makeLinearTrip(id: "OW-TRIP-B", startTs: 1_711_710_000, pointCount: 26, note: "备份B")
        let bakC = makeLinearTrip(id: "OW-TRIP-C", startTs: 1_711_720_000, pointCount: 28, note: "备份C")
        let data = try JSONEncoder().encode(ExtendedTripBackupBundle(trips: [bakA, bakB, bakC]))

        let preview = BackupRestorePreviewEngine.inspectBackup(data: data, against: store)
        XCTAssertEqual(preview.idConflictItems.count, 3)

        let plan = BackupRestorePlan(decisionsByTripId: [
            "OW-TRIP-A": .overwriteLocal,
            "OW-TRIP-B": .overwriteLocal,
            "OW-TRIP-C": .overwriteLocal
        ])

        // Simulate hard kill immediately after overwriting A (B and C are in plannedTripIds but have NO snapshot yet)
        let crashReport = BackupRestorePreviewEngine.executeRestore(
            preview: preview,
            plan: plan,
            into: store,
            faultInjector: BackupRestoreFaultInjector(onSimulateCrashAfterItemIndex: 0)
        )
        XCTAssertFalse(crashReport.rolledBack)
        XCTAssertNotNil(crashReport.txId)

        // Verify A was overwritten before crash, while B & C were still untouched
        if case .valid(let midA) = store.findValidFormalTrip(sessionId: "OW-TRIP-A") {
            XCTAssertEqual(midA.summary.note, "备份A")
        } else {
            XCTFail("Expected A to have been overwritten before simulated crash")
        }

        // Restart & run startup recovery -> A must revert to origA, B and C MUST survive completely intact!
        let restartedStore = TripRecorderStore(storageDirectory: dir)
        let recovery = BackupRestorePreviewEngine.performStartupRecovery(in: restartedStore)
        XCTAssertTrue(recovery.blockingIncompleteTxIds.isEmpty)
        XCTAssertEqual(recovery.recoveredTxIds, [crashReport.txId!])

        guard case .valid(let finalA) = restartedStore.findValidFormalTrip(sessionId: "OW-TRIP-A"),
              case .valid(let finalB) = restartedStore.findValidFormalTrip(sessionId: "OW-TRIP-B"),
              case .valid(let finalC) = restartedStore.findValidFormalTrip(sessionId: "OW-TRIP-C") else {
            return XCTFail("All three pre-existing trips A, B, C must exist after startup recovery")
        }
        XCTAssertEqual(finalA.summary.note, "本地原A")
        XCTAssertEqual(finalA.trackPoints.count, 14)
        XCTAssertEqual(finalB.summary.note, "本地原B")
        XCTAssertEqual(finalB.trackPoints.count, 16)
        XCTAssertEqual(finalC.summary.note, "本地原C")
        XCTAssertEqual(finalC.trackPoints.count, 18)

        let txRoot = dir.appendingPathComponent("RestoreTransactions", isDirectory: true)
        let remainingTx = (try? FileManager.default.contentsOfDirectory(atPath: txRoot.path)) ?? []
        XCTAssertTrue(remainingTx.isEmpty)
    }

    func testBackup44_CrashBeforeFirstItemPreservesAllPreExistingTrips() throws {
        let dir = try makeTempDir("backup_44_crash_before_first")
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = TripRecorderStore(storageDirectory: dir)
        let origA = makeLinearTrip(id: "PRE-TRIP-A", startTs: 1_711_730_000, pointCount: 15, note: "原行程A")
        let origB = makeLinearTrip(id: "PRE-TRIP-B", startTs: 1_711_740_000, pointCount: 17, note: "原行程B")
        let origC = makeLinearTrip(id: "PRE-TRIP-C", startTs: 1_711_750_000, pointCount: 19, note: "原行程C")
        _ = try store.save(origA, bypassMinimumDistance: true)
        _ = try store.save(origB, bypassMinimumDistance: true)
        _ = try store.save(origC, bypassMinimumDistance: true)

        let bakA = makeLinearTrip(id: "PRE-TRIP-A", startTs: 1_711_730_000, pointCount: 25, note: "新A")
        let bakB = makeLinearTrip(id: "PRE-TRIP-B", startTs: 1_711_740_000, pointCount: 27, note: "新B")
        let bakC = makeLinearTrip(id: "PRE-TRIP-C", startTs: 1_711_750_000, pointCount: 29, note: "新C")
        let data = try JSONEncoder().encode(ExtendedTripBackupBundle(trips: [bakA, bakB, bakC]))

        let preview = BackupRestorePreviewEngine.inspectBackup(data: data, against: store)
        let plan = BackupRestorePlan(decisionsByTripId: [
            "PRE-TRIP-A": .overwriteLocal,
            "PRE-TRIP-B": .overwriteLocal,
            "PRE-TRIP-C": .overwriteLocal
        ])

        // Simulate hard crash immediately after manifest.json creation, BEFORE touching any item
        let crashReport = BackupRestorePreviewEngine.executeRestore(
            preview: preview,
            plan: plan,
            into: store,
            faultInjector: BackupRestoreFaultInjector(onSimulateCrashBeforeFirstItem: true)
        )
        XCTAssertFalse(crashReport.rolledBack)
        XCTAssertNotNil(crashReport.txId)

        let restartedStore = TripRecorderStore(storageDirectory: dir)
        let recovery = BackupRestorePreviewEngine.performStartupRecovery(in: restartedStore)
        XCTAssertTrue(recovery.blockingIncompleteTxIds.isEmpty)
        XCTAssertEqual(recovery.recoveredTxIds, [crashReport.txId!])

        guard case .valid(let finalA) = restartedStore.findValidFormalTrip(sessionId: "PRE-TRIP-A"),
              case .valid(let finalB) = restartedStore.findValidFormalTrip(sessionId: "PRE-TRIP-B"),
              case .valid(let finalC) = restartedStore.findValidFormalTrip(sessionId: "PRE-TRIP-C") else {
            return XCTFail("Zero pre-existing trips may be deleted when crashing before first item")
        }
        XCTAssertEqual(finalA.summary.note, "原行程A")
        XCTAssertEqual(finalB.summary.note, "原行程B")
        XCTAssertEqual(finalC.summary.note, "原行程C")
    }

    func testBackup45_ConcurrentUpdateBeforeConditionalOverwriteNotOverwrittenByRollback() throws {
        let dir = try makeTempDir("backup_45_concurrent_v2")
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = TripRecorderStore(storageDirectory: dir)
        let v1 = makeLinearTrip(id: "CONC-OW-1", startTs: 1_711_760_000, pointCount: 15, note: "原始V1")
        let v2 = makeLinearTrip(id: "CONC-OW-1", startTs: 1_711_760_000, pointCount: 22, note: "并发新版本V2")
        let vBackup = makeLinearTrip(id: "CONC-OW-1", startTs: 1_711_760_000, pointCount: 30, note: "备份版本")
        _ = try store.save(v1, bypassMinimumDistance: true)

        let data = try JSONEncoder().encode(ExtendedTripBackupBundle(trips: [vBackup]))
        let preview = BackupRestorePreviewEngine.inspectBackup(data: data, against: store)
        XCTAssertEqual(preview.idConflictItems.map(\.id), ["CONC-OW-1"])

        let plan = BackupRestorePlan(decisionsByTripId: ["CONC-OW-1": .overwriteLocal])
        // After V1 snapshot is taken, right before conditional saveIfMatchingHash, external writer saves V2
        let report = BackupRestorePreviewEngine.executeRestore(
            preview: preview,
            plan: plan,
            into: store,
            faultInjector: BackupRestoreFaultInjector(onBeforeAtomicSave: { tripId in
                if tripId == "CONC-OW-1" {
                    _ = try? store.save(v2, bypassMinimumDistance: true)
                }
            })
        )

        XCTAssertTrue(report.rolledBack)
        XCTAssertEqual(report.overwrittenCount, 0)
        XCTAssertGreaterThanOrEqual(report.failedCount, 1)

        guard case .valid(let finalTrip) = store.findValidFormalTrip(sessionId: "CONC-OW-1") else {
            return XCTFail("Trip CONC-OW-1 must still exist")
        }
        XCTAssertEqual(finalTrip.summary.note, "并发新版本V2", "Rollback MUST NOT overwrite concurrent V2 with stale V1 snapshot")
        XCTAssertEqual(finalTrip.trackPoints.count, 22)
    }

    func testBackup46_ExternalModificationAfterTxWriteNotDiscardedByRollback() throws {
        let dir = try makeTempDir("backup_46_external_v3")
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = TripRecorderStore(storageDirectory: dir)
        let origA = makeLinearTrip(id: "EXT-MOD-A", startTs: 1_711_770_000, pointCount: 15, note: "原A-V1")
        let origB = makeLinearTrip(id: "EXT-MOD-B", startTs: 1_711_780_000, pointCount: 15, note: "原B-V1")
        _ = try store.save(origA, bypassMinimumDistance: true)
        _ = try store.save(origB, bypassMinimumDistance: true)

        let bakA = makeLinearTrip(id: "EXT-MOD-A", startTs: 1_711_770_000, pointCount: 25, note: "备份A")
        let bakB = makeLinearTrip(id: "EXT-MOD-B", startTs: 1_711_780_000, pointCount: 25, note: "备份B")
        let extV3 = makeLinearTrip(id: "EXT-MOD-A", startTs: 1_711_770_000, pointCount: 33, note: "外部后续修改V3")
        let data = try JSONEncoder().encode(ExtendedTripBackupBundle(trips: [bakA, bakB]))

        let preview = BackupRestorePreviewEngine.inspectBackup(data: data, against: store)
        let plan = BackupRestorePlan(decisionsByTripId: [
            "EXT-MOD-A": .overwriteLocal,
            "EXT-MOD-B": .overwriteLocal
        ])

        // Transaction successfully overwrites A with bakA; before B is written, an external writer updates A to V3,
        // then B fails with ENOSPC triggering rollback.
        let report = BackupRestorePreviewEngine.executeRestore(
            preview: preview,
            plan: plan,
            into: store,
            faultInjector: BackupRestoreFaultInjector(onBeforeTripSave: { tripId, _ in
                if tripId == "EXT-MOD-B" {
                    _ = try? store.save(extV3, bypassMinimumDistance: true)
                    throw TripPersistenceError.outOfSpace(underlyingMessage: "simulated ENOSPC on B")
                }
            })
        )

        XCTAssertTrue(report.rolledBack)
        guard case .valid(let finalA) = store.findValidFormalTrip(sessionId: "EXT-MOD-A"),
              case .valid(let finalB) = store.findValidFormalTrip(sessionId: "EXT-MOD-B") else {
            return XCTFail("Both A and B must exist after rollback")
        }
        XCTAssertEqual(finalA.summary.note, "外部后续修改V3", "Rollback MUST NOT silently discard external V3 modification")
        XCTAssertEqual(finalA.trackPoints.count, 33)
        XCTAssertEqual(finalB.summary.note, "原B-V1")
        XCTAssertTrue(report.errors.contains(where: { $0.contains("外部已修改") }), "Report must explicitly note preserved external edit")
    }

    func testBackup47_CloudSyncStartedFirstBlocksConcurrentRestoreWithDeterministicBarrier() throws {
        let localDir = try makeTempDir("backup_47_local")
        let cloudDir = try makeTempDir("backup_47_cloud")
        defer {
            try? FileManager.default.removeItem(at: localDir)
            try? FileManager.default.removeItem(at: cloudDir)
        }

        final class BarrierRemoteFS: TripFileSystem, @unchecked Sendable {
            private let base = DefaultTripFileSystem()
            private let triggerDirPath: String
            private let enteredSem: DispatchSemaphore
            private let releaseSem: DispatchSemaphore
            private let lock = NSLock()
            private var triggered = false

            init(triggerDirPath: String, enteredSem: DispatchSemaphore, releaseSem: DispatchSemaphore) {
                self.triggerDirPath = triggerDirPath
                self.enteredSem = enteredSem
                self.releaseSem = releaseSem
            }

            func fileExists(at url: URL) -> Bool { base.fileExists(at: url) }
            func createDirectory(at url: URL, fileProtection: Bool) throws { try base.createDirectory(at: url, fileProtection: fileProtection) }
            func contentsOfDirectory(at url: URL) throws -> [URL] {
                var shouldPause = false
                if url.path == triggerDirPath {
                    lock.withLock {
                        if !triggered {
                            triggered = true
                            shouldPause = true
                        }
                    }
                }
                if shouldPause {
                    enteredSem.signal()
                    _ = releaseSem.wait(timeout: .now() + 10)
                }
                return try base.contentsOfDirectory(at: url)
            }
            func readData(from url: URL) throws -> Data { try base.readData(from: url) }
            func writeAtomic(_ data: Data, to url: URL, fileProtection: Bool) throws { try base.writeAtomic(data, to: url, fileProtection: fileProtection) }
            func appendAndSync(_ data: Data, to url: URL, fileProtection: Bool) throws { try base.appendAndSync(data, to: url, fileProtection: fileProtection) }
            func truncateFile(at url: URL, toLength length: UInt64) throws { try base.truncateFile(at: url, toLength: length) }
            func removeItem(at url: URL) throws { try base.removeItem(at: url) }
            func moveItem(from src: URL, to dst: URL) throws { try base.moveItem(from: src, to: dst) }
        }

        let store = TripRecorderStore(storageDirectory: localDir)
        let syncGate = BackupRestoreSyncGate()
        let localExisting = makeLinearTrip(id: "SYNC-FIRST-LOCAL", startTs: 1_711_790_000, pointCount: 15)
        _ = try store.save(localExisting, bypassMinimumDistance: true)

        let backupTrip = makeLinearTrip(id: "RESTORE-SECOND-1", startTs: 1_711_795_000, pointCount: 15)
        let data = try JSONEncoder().encode(ExtendedTripBackupBundle(trips: [backupTrip]))
        let preview = BackupRestorePreviewEngine.inspectBackup(data: data, against: store)

        let enteredSem = DispatchSemaphore(value: 0)
        let releaseSem = DispatchSemaphore(value: 0)
        let syncDoneSem = DispatchSemaphore(value: 0)
        let barrierFS = BarrierRemoteFS(triggerDirPath: cloudDir.path, enteredSem: enteredSem, releaseSem: releaseSem)

        final class SyncResultBox: @unchecked Sendable {
            var report: TripFolderSyncReport?
        }
        let syncBox = SyncResultBox()

        DispatchQueue.global(qos: .userInitiated).async {
            syncBox.report = TripFolderSyncEngine.syncNow(
                localStore: store,
                folderURL: cloudDir,
                remoteFileSystem: barrierFS,
                syncGate: syncGate
            )
            syncDoneSem.signal()
        }

        // Wait deterministically until cloud sync is active inside syncNow holding its syncGate token
        XCTAssertEqual(enteredSem.wait(timeout: .now() + 5), .success, "Sync must reach barrier deterministically")
        XCTAssertTrue(syncGate.hasActiveCloudSync())

        // Attempt to start backup restore while cloud sync is mid-flight -> MUST be rejected immediately
        let blockedRestore = BackupRestorePreviewEngine.executeRestore(
            preview: preview,
            plan: .defaultSafe,
            into: store,
            syncGate: syncGate
        )
        XCTAssertEqual(blockedRestore.importedCount, 0)
        XCTAssertGreaterThanOrEqual(blockedRestore.failedCount, 1)
        XCTAssertTrue(blockedRestore.errors.contains(where: { $0.contains("云同步") }))
        if case .valid = store.findValidFormalTrip(sessionId: "RESTORE-SECOND-1") {
            XCTFail("Blocked restore must NOT write any trip while cloud sync is active")
        }

        // Release cloud sync barrier and wait for clean completion
        releaseSem.signal()
        XCTAssertEqual(syncDoneSem.wait(timeout: .now() + 5), .success)
        XCTAssertFalse(syncGate.hasActiveCloudSync())
        XCTAssertEqual(syncBox.report?.pushedCount, 1)
        XCTAssertTrue(syncBox.report?.errors.isEmpty ?? false)

        // Once cloud sync finishes, backup restore succeeds cleanly
        let okRestore = BackupRestorePreviewEngine.executeRestore(
            preview: preview,
            plan: .defaultSafe,
            into: store,
            syncGate: syncGate
        )
        XCTAssertEqual(okRestore.importedCount, 1)
        XCTAssertFalse(okRestore.rolledBack)
    }

    func testBackup48_RuntimeRollbackFailureImmediatelyBlocksAllSyncInSameProcess() throws {
        let localDir = try makeTempDir("backup_48_local")
        let cloudDir = try makeTempDir("backup_48_cloud")
        defer {
            try? FileManager.default.removeItem(at: localDir)
            try? FileManager.default.removeItem(at: cloudDir)
        }

        let markerDir = localDir.appendingPathComponent("ManualMarkers", isDirectory: true)
        let store = TripRecorderStore(storageDirectory: localDir)
        let markerStore = TripManualMarkerStore(directoryURL: markerDir, debounceIntervalSec: 0)
        let outbox = TripSyncOutboxStore(storageDirectory: localDir)
        let syncGate = BackupRestoreSyncGate()

        let t1 = makeLinearTrip(id: "RT-RB-1", startTs: 1_711_800_000, pointCount: 15)
        let t2 = makeLinearTrip(id: "RT-RB-2", startTs: 1_711_810_000, pointCount: 15)
        let mk1 = TripManualMarker(
            id: "MK-RT-RB-1",
            tripId: t1.id,
            kind: .general,
            createdAt: 1_711_800_005,
            elapsedSec: 5,
            latitude: 31.23,
            longitude: 121.47,
            note: "运行期回滚失败测试"
        )
        let data = try JSONEncoder().encode(ExtendedTripBackupBundle(trips: [t1, t2], manualMarkers: [mk1]))
        let preview = BackupRestorePreviewEngine.inspectBackup(data: data, against: store, manualMarkerStore: markerStore)

        // Trigger runtime failure on t2 AND marker delete failure during inline rollback
        let execReport = BackupRestorePreviewEngine.executeRestore(
            preview: preview,
            plan: .defaultSafe,
            into: store,
            manualMarkerStore: markerStore,
            syncGate: syncGate,
            faultInjector: BackupRestoreFaultInjector(
                onBeforeTripSave: { tripId, _ in
                    if tripId == "RT-RB-2" {
                        throw TripPersistenceError.outOfSpace(underlyingMessage: "ENOSPC on t2")
                    }
                },
                onRollbackDeleteMarker: { _ in
                    throw TripPersistenceError.permissionDenied(underlyingMessage: "marker file locked")
                }
            )
        )

        XCTAssertTrue(execReport.rolledBack)
        XCTAssertTrue(execReport.rollbackIncomplete)
        XCTAssertFalse(syncGate.hasActiveRestoreTransaction(), "Active token must be released")
        XCTAssertTrue(syncGate.isStartupRecoveryBlocked(), "Persistent block MUST be active immediately in the same process")

        // Without restarting, verify ALL sync entry points & new restores are blocked on the SAME syncGate
        if case .success = syncGate.canRunCloudSync() {
            XCTFail("canRunCloudSync must be blocked immediately after runtime rollbackIncomplete")
        }
        let blockedSync = TripFolderSyncEngine.syncNow(localStore: store, folderURL: cloudDir, syncGate: syncGate)
        XCTAssertEqual(blockedSync.pushedCount, 0)
        XCTAssertFalse(blockedSync.errors.isEmpty)

        let blockedOutbox = TripFolderSyncEngine.drainOutbox(
            localStore: store,
            folderURL: cloudDir,
            outboxStore: outbox,
            syncScopeId: TripSyncOutboxStore.scopeId(for: cloudDir),
            syncGate: syncGate
        )
        XCTAssertEqual(blockedOutbox.pushedCount, 0)
        XCTAssertFalse(blockedOutbox.errors.isEmpty)

        let blockedNewRestore = BackupRestorePreviewEngine.executeRestore(
            preview: preview,
            plan: .defaultSafe,
            into: store,
            manualMarkerStore: markerStore,
            syncGate: syncGate
        )
        XCTAssertEqual(blockedNewRestore.importedCount, 0)
        XCTAssertGreaterThanOrEqual(blockedNewRestore.failedCount, 1)
    }

    func testBackup49_RuntimePendingTxRecoveryUnblocksGateAndRestoresEndToEndSync() throws {
        let localDir = try makeTempDir("backup_49_local")
        let cloudDir = try makeTempDir("backup_49_cloud")
        defer {
            try? FileManager.default.removeItem(at: localDir)
            try? FileManager.default.removeItem(at: cloudDir)
        }

        let markerDir = localDir.appendingPathComponent("ManualMarkers", isDirectory: true)
        let store = TripRecorderStore(storageDirectory: localDir)
        let markerStore = TripManualMarkerStore(directoryURL: markerDir, debounceIntervalSec: 0)
        let syncGate = BackupRestoreSyncGate()

        let t1 = makeLinearTrip(id: "RT-REC-1", startTs: 1_711_820_000, pointCount: 15)
        let t2 = makeLinearTrip(id: "RT-REC-2", startTs: 1_711_830_000, pointCount: 15)
        let mk1 = TripManualMarker(
            id: "MK-RT-REC-1",
            tripId: t1.id,
            kind: .general,
            createdAt: 1_711_820_005,
            elapsedSec: 5,
            latitude: 31.23,
            longitude: 121.47,
            note: "待重试清理"
        )
        let data = try JSONEncoder().encode(ExtendedTripBackupBundle(trips: [t1, t2], manualMarkers: [mk1]))
        let preview = BackupRestorePreviewEngine.inspectBackup(data: data, against: store, manualMarkerStore: markerStore)

        // 1. Produce runtime rollbackIncomplete in this process
        let failedReport = BackupRestorePreviewEngine.executeRestore(
            preview: preview,
            plan: .defaultSafe,
            into: store,
            manualMarkerStore: markerStore,
            syncGate: syncGate,
            faultInjector: BackupRestoreFaultInjector(
                onBeforeTripSave: { tripId, _ in
                    if tripId == "RT-REC-2" {
                        throw TripPersistenceError.outOfSpace(underlyingMessage: "ENOSPC")
                    }
                },
                onRollbackDeleteMarker: { _ in
                    throw TripPersistenceError.permissionDenied(underlyingMessage: "locked")
                }
            )
        )
        XCTAssertTrue(failedReport.rollbackIncomplete)
        XCTAssertTrue(syncGate.isStartupRecoveryBlocked())
        let txId = try XCTUnwrap(failedReport.txId)

        // 2. Fault cleared -> retry recovery in the same process -> lifts gate and cleans tx directory
        let recovery = BackupRestorePreviewEngine.performStartupRecovery(
            in: store,
            manualMarkerStore: markerStore,
            syncGate: syncGate
        )
        XCTAssertTrue(recovery.blockingIncompleteTxIds.isEmpty)
        XCTAssertEqual(recovery.recoveredTxIds, [txId])
        XCTAssertFalse(syncGate.isStartupRecoveryBlocked())

        // Verify local store, marker store, and RestoreTransactions dir are completely clean
        XCTAssertTrue(store.loadAll().isEmpty)
        XCTAssertNil(markerStore.marker(id: "MK-RT-REC-1"))
        let txRoot = localDir.appendingPathComponent("RestoreTransactions", isDirectory: true)
        let remainingTx = (try? FileManager.default.contentsOfDirectory(atPath: txRoot.path)) ?? []
        XCTAssertTrue(remainingTx.isEmpty)

        // 3. Save a real trip and execute real cloud sync -> succeeds with zero leaked data
        let legit = makeLinearTrip(id: "RT-LEGIT-SYNC-1", startTs: 1_711_840_000, pointCount: 15, note: "恢复后正常同步")
        _ = try store.save(legit, bypassMinimumDistance: true)
        let syncReport = TripFolderSyncEngine.syncNow(localStore: store, folderURL: cloudDir, syncGate: syncGate)
        XCTAssertEqual(syncReport.pushedCount, 1)
        XCTAssertTrue(syncReport.errors.isEmpty)

        let cloudJSONFiles = ((try? FileManager.default.contentsOfDirectory(atPath: cloudDir.path)) ?? [])
            .filter { $0.hasSuffix(".json") }
        XCTAssertEqual(cloudJSONFiles.count, 1)
    }

    // MARK: - Fourth Independent Review Regression Tests (Tests 50–57)

    func testBackup50_DistinctTripIDsWithSamePrefixAndStartTimeNeverOverwriteEachOther() throws {
        let dir = try makeTempDir("backup_50_same_prefix_ids")
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = TripRecorderStore(storageDirectory: dir)
        let sameTs: TimeInterval = 1_711_900_000
        let tripA = makeLinearTrip(id: "SAMEPREF-ALPHA-001", startTs: sameTs, pointCount: 14, note: "行程Alpha")
        let tripB = makeLinearTrip(id: "SAMEPREF-BETA-002", startTs: sameTs, pointCount: 22, note: "行程Beta")

        let urlA = try XCTUnwrap(try store.save(tripA, bypassMinimumDistance: true))
        let urlB = try XCTUnwrap(try store.save(tripB, bypassMinimumDistance: true))
        XCTAssertNotEqual(urlA.lastPathComponent, urlB.lastPathComponent, "Distinct full IDs with identical prefix8 and startedAt must map to distinct files")

        guard case .valid(let readA) = store.findValidFormalTrip(sessionId: "SAMEPREF-ALPHA-001"),
              case .valid(let readB) = store.findValidFormalTrip(sessionId: "SAMEPREF-BETA-002") else {
            return XCTFail("Both trips must remain independently readable")
        }
        XCTAssertEqual(readA.summary.note, "行程Alpha")
        XCTAssertEqual(readB.summary.note, "行程Beta")

        // Deleting tripA must NEVER affect tripB
        try store.delete(tripId: "SAMEPREF-ALPHA-001", notifySyncHooks: false)
        if case .notFound = store.findValidFormalTrip(sessionId: "SAMEPREF-ALPHA-001") {
            // expected
        } else {
            XCTFail("tripA should be deleted")
        }
        guard case .valid(let stillB) = store.findValidFormalTrip(sessionId: "SAMEPREF-BETA-002") else {
            return XCTFail("tripB must survive deletion of tripA")
        }
        XCTAssertEqual(stillB.summary.note, "行程Beta")
    }

    func testBackup51_SameTripIDDifferentStartTimeLeavesSingleFileAndPreservesLegacyOnFailure() throws {
        let dir = try makeTempDir("backup_51_legacy_and_single_file")
        defer { try? FileManager.default.removeItem(at: dir) }

        let fs = FaultInjectingTripFileSystem()
        let store = TripRecorderStore(storageDirectory: dir, fileSystem: fs)

        // 1. Write a legacy-named formal file `trip_<oldStart>_<prefix8>.json`
        let legacyTrip = makeLinearTrip(id: "LEGACYID-9999", startTs: 1_711_910_000, pointCount: 15, note: "旧格式原件")
        let legacyURL = dir.appendingPathComponent("trip_1711910000_LEGACYID.json")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try JSONEncoder().encode(legacyTrip).write(to: legacyURL)

        // Confirm legacy file is readable
        guard case .valid(let loadedLegacy) = store.findValidFormalTrip(sessionId: "LEGACYID-9999") else {
            return XCTFail("Legacy filename must remain readable")
        }
        XCTAssertEqual(loadedLegacy.summary.note, "旧格式原件")

        // 2. Simulate ENOSPC during overwrite -> legacy original file MUST remain completely untouched
        fs.failWriteURLPredicate = { _ in
            NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC), userInfo: [NSLocalizedDescriptionKey: "No space left"])
        }
        let updatedSameId = makeLinearTrip(id: "LEGACYID-9999", startTs: 1_711_920_500, pointCount: 25, note: "新开始时间版本")
        XCTAssertThrowsError(try store.save(updatedSameId, bypassMinimumDistance: true))
        fs.failWriteURLPredicate = nil

        guard case .valid(let stillLegacy) = store.findValidFormalTrip(sessionId: "LEGACYID-9999") else {
            return XCTFail("Original legacy file must survive failed overwrite")
        }
        XCTAssertEqual(stillLegacy.summary.note, "旧格式原件")

        // 3. Succeed overwrite with different startedAt -> legacy duplicate is cleaned up, leaving exactly ONE formal file
        _ = try store.save(updatedSameId, bypassMinimumDistance: true)
        let jsonFiles = (try FileManager.default.contentsOfDirectory(atPath: dir.path)).filter { $0.hasSuffix(".json") }
        XCTAssertEqual(jsonFiles.count, 1, "Updating same trip ID with new startedAt must not leave duplicate formal files")
        guard case .valid(let finalTrip) = store.findValidFormalTrip(sessionId: "LEGACYID-9999") else {
            return XCTFail("Updated trip must be readable")
        }
        XCTAssertEqual(finalTrip.summary.note, "新开始时间版本")
    }

    func testBackup52_FullLocalPersistenceDigestDetectsSegmentsEditLineageAndAccuracyChanges() throws {
        let dir = try makeTempDir("backup_52_full_local_digest")
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = TripRecorderStore(storageDirectory: dir)
        let baseTrip = makeLinearTrip(id: "DIGEST-FULL-1", startTs: 1_711_930_000, pointCount: 15, note: "同基础内容")

        // Variant A: differs ONLY in horizontalAccuracyMeters on a track point
        var ptsWithAcc = baseTrip.trackPoints
        let p0 = ptsWithAcc[0]
        ptsWithAcc[0] = TripTrackPoint(
            timestamp: p0.timestamp,
            latitude: p0.latitude,
            longitude: p0.longitude,
            altitudeMeters: p0.altitudeMeters,
            speedKmh: p0.speedKmh,
            powerWatts: p0.powerWatts,
            cellDeltaMv: p0.cellDeltaMv,
            voltageV: p0.voltageV,
            currentA: p0.currentA,
            socPercent: p0.socPercent,
            gearRaw: p0.gearRaw,
            horizontalAccuracyMeters: 6.5
        )
        let tripWithAcc = RecordedTrip(
            schemaVersion: baseTrip.schemaVersion,
            summary: baseTrip.summary,
            trackPoints: ptsWithAcc,
            segments: baseTrip.segments,
            editLineage: baseTrip.editLineage
        )

        // Variant B: differs ONLY in editLineage & segments
        let lineage = TripEditLineage(
            editId: "ED-52",
            kind: .merged,
            editedAt: 1_711_930_500,
            sourceTripIds: ["SRC-A", "SRC-B"],
            siblingResultIds: ["DIGEST-FULL-1"]
        )
        let seg = TripSegmentDescriptor(
            id: "SEG-52",
            startedAt: baseTrip.summary.startedAt,
            endedAt: baseTrip.summary.endedAt,
            pointStartIndex: 0,
            pointCount: baseTrip.trackPoints.count,
            distanceKm: baseTrip.summary.distanceKm,
            movingDurationSec: baseTrip.summary.durationSec
        )
        let tripWithLineage = RecordedTrip(
            schemaVersion: baseTrip.schemaVersion,
            summary: baseTrip.summary,
            trackPoints: baseTrip.trackPoints,
            segments: [seg],
            editLineage: lineage
        )

        // Cloud sync NDTRIP-CANON-V2 remains untouched; local persistence digest MUST detect all differences
        XCTAssertEqual(
            TripFolderSyncEngine.canonicalContentHashHex(baseTrip),
            TripFolderSyncEngine.canonicalContentHashHex(tripWithAcc),
            "Existing cloud sync NDTRIP-CANON-V2 protocol must remain unchanged"
        )
        XCTAssertNotEqual(
            TripRecorderStore.localPersistenceDigestHex(baseTrip),
            TripRecorderStore.localPersistenceDigestHex(tripWithAcc),
            "Full local digest must detect horizontalAccuracyMeters changes"
        )
        XCTAssertNotEqual(
            TripRecorderStore.localPersistenceDigestHex(baseTrip),
            TripRecorderStore.localPersistenceDigestHex(tripWithLineage),
            "Full local digest must detect segments & editLineage changes"
        )

        // Preview MUST classify tripWithLineage against local baseTrip as idConflict (not exactDuplicate)
        _ = try store.save(baseTrip, bypassMinimumDistance: true)
        let backupData = try JSONEncoder().encode(ExtendedTripBackupBundle(trips: [tripWithLineage]))
        let preview = BackupRestorePreviewEngine.inspectBackup(data: backupData, against: store)
        XCTAssertEqual(preview.idConflictItems.map(\.id), ["DIGEST-FULL-1"])
        XCTAssertTrue(preview.exactDuplicateItems.isEmpty)

        // If external writer updates ONLY horizontalAccuracyMeters before conditional overwrite,
        // executeRestore MUST reject overwrite and preserve tripWithAcc
        let plan = BackupRestorePlan(decisionsByTripId: ["DIGEST-FULL-1": .overwriteLocal])
        let report = BackupRestorePreviewEngine.executeRestore(
            preview: preview,
            plan: plan,
            into: store,
            faultInjector: BackupRestoreFaultInjector(onBeforeAtomicSave: { _ in
                _ = try? store.save(tripWithAcc, bypassMinimumDistance: true)
            })
        )
        XCTAssertTrue(report.rolledBack)
        guard case .valid(let finalTrip) = store.findValidFormalTrip(sessionId: "DIGEST-FULL-1") else {
            return XCTFail("Trip must still exist")
        }
        XCTAssertEqual(finalTrip.trackPoints.first?.horizontalAccuracyMeters, 6.5)
    }

    func testBackup53_SidecarConditionalRollbackPreservesExternalModificationRuntimeAndStartup() throws {
        let dir = try makeTempDir("backup_53_sidecar_cas")
        defer { try? FileManager.default.removeItem(at: dir) }

        let suiteName = "test.backup53.\(UUID().uuidString)"
        let ud = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { ud.removePersistentDomain(forName: suiteName) }

        let store = TripRecorderStore(storageDirectory: dir)
        let sidecarStore = RideTripSidecarStore(userDefaults: ud)

        // Runtime rollback test: tx writes sidecar for t1, external writer modifies t1's sidecar before t2 fails
        let t1 = makeLinearTrip(id: "SC-CAS-1", startTs: 1_711_940_000, pointCount: 15)
        let t2 = makeLinearTrip(id: "SC-CAS-2", startTs: 1_711_950_000, pointCount: 15)
        var origMeta = RideTripSidecarMetadata()
        origMeta.tags = ["原始标签"]
        try sidecarStore.replaceMetadataThrowing(origMeta, for: t1.id)

        var bakMeta = RideTripSidecarMetadata()
        bakMeta.tags = ["备份标签"]
        let data = try JSONEncoder().encode(ExtendedTripBackupBundle(trips: [t1, t2], sidecars: [t1.id: bakMeta]))
        let preview = BackupRestorePreviewEngine.inspectBackup(data: data, against: store, sidecarStore: sidecarStore)

        let report = BackupRestorePreviewEngine.executeRestore(
            preview: preview,
            plan: .defaultSafe,
            into: store,
            sidecarStore: sidecarStore,
            faultInjector: BackupRestoreFaultInjector(onBeforeTripSave: { tripId, _ in
                if tripId == "SC-CAS-2" {
                    var externalMeta = RideTripSidecarMetadata()
                    externalMeta.tags = ["外部新标签V3"]
                    try? sidecarStore.replaceMetadataThrowing(externalMeta, for: "SC-CAS-1")
                    throw TripPersistenceError.outOfSpace(underlyingMessage: "ENOSPC on t2")
                }
            })
        )
        XCTAssertTrue(report.rolledBack)
        XCTAssertEqual(sidecarStore.metadata(for: "SC-CAS-1").tags, ["外部新标签V3"], "Runtime rollback must preserve external sidecar edit")
        XCTAssertTrue(report.errors.contains(where: { $0.contains("Sidecar") && $0.contains("外部已修改") }))

        // Startup recovery test: crash after t1, external modifies sidecar, startup recovery preserves external edit
        let dir2 = try makeTempDir("backup_53_sidecar_startup")
        defer { try? FileManager.default.removeItem(at: dir2) }
        let store2 = TripRecorderStore(storageDirectory: dir2)
        let ud2 = try XCTUnwrap(UserDefaults(suiteName: "\(suiteName).startup"))
        defer { ud2.removePersistentDomain(forName: "\(suiteName).startup") }
        let sidecarStore2 = RideTripSidecarStore(userDefaults: ud2)

        let preview2 = BackupRestorePreviewEngine.inspectBackup(data: data, against: store2, sidecarStore: sidecarStore2)
        _ = BackupRestorePreviewEngine.executeRestore(
            preview: preview2,
            plan: .defaultSafe,
            into: store2,
            sidecarStore: sidecarStore2,
            faultInjector: BackupRestoreFaultInjector(onSimulateCrashAfterItemIndex: 0)
        )
        var extAfterCrash = RideTripSidecarMetadata()
        extAfterCrash.tags = ["崩溃后外部编辑"]
        try sidecarStore2.replaceMetadataThrowing(extAfterCrash, for: "SC-CAS-1")

        let recovery = BackupRestorePreviewEngine.performStartupRecovery(in: store2, sidecarStore: sidecarStore2)
        XCTAssertTrue(recovery.blockingIncompleteTxIds.isEmpty)
        XCTAssertEqual(sidecarStore2.metadata(for: "SC-CAS-1").tags, ["崩溃后外部编辑"], "Startup recovery must preserve external sidecar edit")
    }

    func testBackup54_ManualMarkerSingleStepAtomicRollbackNeverDeletesOnWriteFailureAndPreservesExternalEdit() throws {
        let dir = try makeTempDir("backup_54_marker_cas")
        defer { try? FileManager.default.removeItem(at: dir) }

        let markerDir = dir.appendingPathComponent("ManualMarkers", isDirectory: true)
        let store = TripRecorderStore(storageDirectory: dir)
        let markerStore = TripManualMarkerStore(directoryURL: markerDir, debounceIntervalSec: 0)

        let t1 = makeLinearTrip(id: "MK-CAS-1", startTs: 1_711_960_000, pointCount: 15)
        let t2 = makeLinearTrip(id: "MK-CAS-2", startTs: 1_711_970_000, pointCount: 15)

        let origMarker = TripManualMarker(
            id: "MK-54-ID",
            tripId: t1.id,
            kind: .general,
            createdAt: 1_711_960_005,
            elapsedSec: 5,
            latitude: 31.23,
            longitude: 121.47,
            note: "原始打点V1",
            updatedAt: 1_711_960_010
        )
        _ = try markerStore.importBundleThrowing(TripManualMarkerExportBundle(markers: [origMarker]))

        let bakMarker = TripManualMarker(
            id: "MK-54-ID",
            tripId: t1.id,
            kind: .general,
            createdAt: 1_711_960_005,
            elapsedSec: 5,
            latitude: 31.23,
            longitude: 121.47,
            note: "备份打点V2",
            updatedAt: 1_711_960_020
        )
        let extMarker = TripManualMarker(
            id: "MK-54-ID",
            tripId: t1.id,
            kind: .general,
            createdAt: 1_711_960_005,
            elapsedSec: 5,
            latitude: 31.23,
            longitude: 121.47,
            note: "外部修改V3",
            updatedAt: 1_711_960_030
        )

        let data = try JSONEncoder().encode(ExtendedTripBackupBundle(trips: [t1, t2], manualMarkers: [bakMarker]))
        let preview = BackupRestorePreviewEngine.inspectBackup(data: data, against: store, manualMarkerStore: markerStore)

        // Part A: External edits marker to V3 after tx overwrote it to V2; t2 fails -> rollback preserves V3
        let report = BackupRestorePreviewEngine.executeRestore(
            preview: preview,
            plan: .defaultSafe,
            into: store,
            manualMarkerStore: markerStore,
            faultInjector: BackupRestoreFaultInjector(onBeforeTripSave: { tripId, _ in
                if tripId == "MK-CAS-2" {
                    _ = try? markerStore.importSingleMarkerReturningWrittenThrowing(extMarker)
                    throw TripPersistenceError.outOfSpace(underlyingMessage: "ENOSPC on t2")
                }
            })
        )
        XCTAssertTrue(report.rolledBack)
        XCTAssertEqual(markerStore.marker(id: "MK-54-ID")?.note, "外部修改V3", "Marker rollback must preserve external edit V3")
        XCTAssertTrue(report.errors.contains(where: { $0.contains("手动打点") && $0.contains("外部已修改") }))

        // Part B: Single-step atomic restore failure (ENOSPC) NEVER deletes existing marker first
        let dirB = try makeTempDir("backup_54_marker_atomic_enospc")
        defer { try? FileManager.default.removeItem(at: dirB) }
        let fsB = FaultInjectingTripFileSystem()
        let markerStoreB = TripManualMarkerStore(directoryURL: dirB, fileSystem: fsB, debounceIntervalSec: 0)
        _ = try markerStoreB.importSingleMarkerReturningWrittenThrowing(bakMarker)
        let writtenDigest = TripManualMarkerStore.persistenceDigestHex(bakMarker)

        fsB.failWriteURLPredicate = { _ in
            NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC), userInfo: [NSLocalizedDescriptionKey: "ENOSPC"])
        }
        XCTAssertThrowsError(try markerStoreB.restoreMarkerIfMatchingDigestThrowing(origMarker, expectedCurrentDigest: writtenDigest))
        fsB.failWriteURLPredicate = nil

        // Existing marker MUST still exist intact on disk after single-step atomic write failure
        let reloadedB = TripManualMarkerStore(directoryURL: dirB, debounceIntervalSec: 0)
        XCTAssertEqual(reloadedB.marker(id: "MK-54-ID")?.note, "备份打点V2", "Failed single-step marker restore must never leave marker deleted")
    }

    func testBackup55_VehicleProfileConditionalRollbackPreservesExternalModificationRuntimeAndStartup() throws {
        let dir = try makeTempDir("backup_55_veh_cas")
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = TripRecorderStore(storageDirectory: dir)
        let vpStore = VehicleProfileRegistryStore(directoryURL: dir)
        try vpStore.upsertThrowing(VehicleProfileRecord(vehicleKey: "NB-V55-1", displayName: "原车名V1", updatedAt: 1_711_980_000))

        let bundle = ExtendedTripBackupBundle(
            trips: [],
            vehicleProfiles: [
                "NB-V55-1": "备份车名V2",
                "NB-V55-2": "第二辆车"
            ]
        )
        let data = try JSONEncoder().encode(bundle)
        let preview = BackupRestorePreviewEngine.inspectBackup(data: data, against: store)
        let plan = BackupRestorePlan(overwriteExistingVehicleProfiles: true)

        // Runtime rollback: NB-V55-1 overwritten to V2, external updates NB-V55-1 to V3, NB-V55-2 fails -> V3 preserved!
        let report = BackupRestorePreviewEngine.executeRestore(
            preview: preview,
            plan: plan,
            into: store,
            vehicleProfileStore: vpStore,
            faultInjector: BackupRestoreFaultInjector(onBeforeVehicleProfileSave: { key in
                if key == "NB-V55-2" {
                    try? vpStore.upsertThrowing(VehicleProfileRecord(vehicleKey: "NB-V55-1", displayName: "外部修改车名V3", updatedAt: 1_711_980_050))
                    throw TripPersistenceError.outOfSpace(underlyingMessage: "ENOSPC on 2nd profile")
                }
            })
        )
        XCTAssertTrue(report.rolledBack)
        XCTAssertEqual(vpStore.displayName(for: "NB-V55-1"), "外部修改车名V3")
        XCTAssertTrue(report.errors.contains(where: { $0.contains("独立车辆档案") && $0.contains("外部已修改") }))
    }

    func testBackup56_SanitizeFileComponentCollisionResistantForDistinctSpecialIDs() throws {
        let dir = try makeTempDir("backup_56_sanitize_collision")
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = TripRecorderStore(storageDirectory: dir)
        // Old sanitizeFileComponent mapped both "TRIP/COLLIDE" and "TRIP_COLLIDE" to "TRIP_COLLIDE"
        let origSlash = makeLinearTrip(id: "TRIP/COLLIDE", startTs: 1_711_990_000, pointCount: 14, note: "原斜杠行程")
        let origUnder = makeLinearTrip(id: "TRIP_COLLIDE", startTs: 1_711_991_000, pointCount: 16, note: "原下划线行程")
        _ = try store.save(origSlash, bypassMinimumDistance: true)
        _ = try store.save(origUnder, bypassMinimumDistance: true)

        let bakSlash = makeLinearTrip(id: "TRIP/COLLIDE", startTs: 1_711_990_000, pointCount: 24, note: "备斜杠")
        let bakUnder = makeLinearTrip(id: "TRIP_COLLIDE", startTs: 1_711_991_000, pointCount: 26, note: "备下划线")
        let data = try JSONEncoder().encode(ExtendedTripBackupBundle(trips: [bakSlash, bakUnder]))

        let preview = BackupRestorePreviewEngine.inspectBackup(data: data, against: store)
        let plan = BackupRestorePlan(decisionsByTripId: [
            "TRIP/COLLIDE": .overwriteLocal,
            "TRIP_COLLIDE": .overwriteLocal
        ])

        // Crash after overwriting BOTH trips so both snapshots exist simultaneously in Originals/
        _ = BackupRestorePreviewEngine.executeRestore(
            preview: preview,
            plan: plan,
            into: store,
            faultInjector: BackupRestoreFaultInjector(onSimulateCrashAfterItemIndex: 1)
        )

        let recovery = BackupRestorePreviewEngine.performStartupRecovery(in: TripRecorderStore(storageDirectory: dir))
        XCTAssertTrue(recovery.blockingIncompleteTxIds.isEmpty)

        guard case .valid(let finalSlash) = store.findValidFormalTrip(sessionId: "TRIP/COLLIDE"),
              case .valid(let finalUnder) = store.findValidFormalTrip(sessionId: "TRIP_COLLIDE") else {
            return XCTFail("Both special-character trips must be restored cleanly without snapshot filename collision")
        }
        XCTAssertEqual(finalSlash.summary.note, "原斜杠行程")
        XCTAssertEqual(finalUnder.summary.note, "原下划线行程")
    }

    func testBackup57_DuplicateConcurrentStartupRecoveryRequestIsRejectedBySyncGate() throws {
        let dir = try makeTempDir("backup_57_dup_recovery")
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = TripRecorderStore(storageDirectory: dir)
        let syncGate = BackupRestoreSyncGate()

        // Acquire first startup recovery token
        let firstToken: UUID
        switch syncGate.tryBeginStartupRecovery() {
        case .success(let t):
            firstToken = t
        case .failure(let err):
            return XCTFail("First startup recovery token should succeed, got \(err)")
        }

        // Duplicate concurrent request MUST be rejected with `.startupRecoveryInProgress`
        switch syncGate.tryBeginStartupRecovery() {
        case .success:
            XCTFail("Duplicate concurrent startup recovery must be rejected")
        case .failure(let err):
            XCTAssertEqual(err, .startupRecoveryInProgress)
        }

        // Concurrent `performStartupRecovery` call using the same syncGate must report busy
        let dupReport = BackupRestorePreviewEngine.performStartupRecovery(in: store, syncGate: syncGate)
        XCTAssertFalse(dupReport.blockingIncompleteTxIds.isEmpty)
        XCTAssertTrue(dupReport.errors.contains(where: { $0.contains("中断恢复事务") }))

        // Release first token -> subsequent startup recovery succeeds cleanly
        syncGate.endStartupRecovery(firstToken, setBlocked: false, reason: nil)
        let okReport = BackupRestorePreviewEngine.performStartupRecovery(in: store, syncGate: syncGate)
        XCTAssertTrue(okReport.blockingIncompleteTxIds.isEmpty)
        XCTAssertTrue(okReport.errors.isEmpty)
    }

    // MARK: - Fifth Independent Review Regression Tests (Tests 58–63)

    func testBackup58_LegacyCleanupFailureDoesNotAllowMorePointsLegacyToHijackCanonicalV2() throws {
        let dir = try makeTempDir("backup_58_legacy_cleanup_fail")
        defer { try? FileManager.default.removeItem(at: dir) }

        let fs = FaultInjectingTripFileSystem()
        let store = TripRecorderStore(storageDirectory: dir, fileSystem: fs)

        // 1. Seed a legacy file with MORE track points (40 pts)
        let legacyMorePts = makeLinearTrip(id: "AUTH-TRIP-58", startTs: 1_712_000_000, pointCount: 40, note: "旧件40点")
        let legacyURL = dir.appendingPathComponent("trip_1712000000_AUTH-TRI.json")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try JSONEncoder().encode(legacyMorePts).write(to: legacyURL)

        // 2. Inject failure on removing the legacy file while saving a NEWER canonical v2 trip with FEWER points (15 pts)
        fs.failRemoveURLPredicate = { url in
            if url.lastPathComponent == legacyURL.lastPathComponent {
                return NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES), userInfo: [NSLocalizedDescriptionKey: "legacy locked"])
            }
            return nil
        }
        let newerFewerPts = makeLinearTrip(id: "AUTH-TRIP-58", startTs: 1_712_005_000, pointCount: 15, note: "新件15点权威版")
        _ = try store.save(newerFewerPts, bypassMinimumDistance: true)

        // 3. Single lookup, scan, and loadAll MUST ALL return the authoritative canonical v2 15-pt version
        guard case .valid(let singleRead) = store.findValidFormalTrip(sessionId: "AUTH-TRIP-58") else {
            return XCTFail("Single lookup must return canonical v2 trip")
        }
        XCTAssertEqual(singleRead.summary.note, "新件15点权威版")
        XCTAssertEqual(singleRead.trackPoints.count, 15)

        let scan = store.scanFormalTripFiles()
        XCTAssertEqual(scan.validBySessionId["AUTH-TRIP-58"]?.trip.summary.note, "新件15点权威版")
        XCTAssertEqual(store.loadAll().first(where: { $0.id == "AUTH-TRIP-58" })?.summary.note, "新件15点权威版")

        // 4. Cleanup failure is tracked and retryable once fault clears
        XCTAssertTrue(
            store.pendingDuplicateCleanupPaths().contains(where: { URL(fileURLWithPath: $0).lastPathComponent == legacyURL.lastPathComponent })
        )
        fs.failRemoveURLPredicate = nil
        let cleaned = store.retryPendingDuplicateCleanups()
        XCTAssertEqual(cleaned, 1)
        XCTAssertTrue(store.pendingDuplicateCleanupPaths().isEmpty)
        let remainingJSON = (try FileManager.default.contentsOfDirectory(atPath: dir.path)).filter { $0.hasSuffix(".json") }
        XCTAssertEqual(remainingJSON.count, 1)
    }

    func testBackup59_CrashBeforeLegacyCleanupRecoversAuthoritativeVersionAndDeleteNeverResurrects() throws {
        let dir = try makeTempDir("backup_59_crash_before_cleanup")
        defer { try? FileManager.default.removeItem(at: dir) }

        // Simulate crash right after canonical v2 save, before legacy file removal: both files sit on disk
        let legacyMorePts = makeLinearTrip(id: "CRASH-CLN-59", startTs: 1_712_010_000, pointCount: 38, note: "旧件未清理38点")
        let newerCanonical = makeLinearTrip(id: "CRASH-CLN-59", startTs: 1_712_015_000, pointCount: 12, note: "新件权威12点")

        let writerStore = TripRecorderStore(storageDirectory: dir)
        _ = try writerStore.save(newerCanonical, bypassMinimumDistance: true)
        let legacyURL = dir.appendingPathComponent("trip_1712010000_CRASH-CL.json")
        try JSONEncoder().encode(legacyMorePts).write(to: legacyURL)

        // Fresh restarted store sees authoritative v2 across all read APIs and discovers shadowed legacy duplicate
        let fs = FaultInjectingTripFileSystem()
        let restarted = TripRecorderStore(storageDirectory: dir, fileSystem: fs)
        guard case .valid(let readAfterRestart) = restarted.findValidFormalTrip(sessionId: "CRASH-CLN-59") else {
            return XCTFail("Restarted store must read authoritative v2 trip")
        }
        XCTAssertEqual(readAfterRestart.summary.note, "新件权威12点")
        XCTAssertEqual(restarted.loadAll().first?.summary.note, "新件权威12点")
        XCTAssertTrue(
            restarted.pendingDuplicateCleanupPaths().contains(where: { URL(fileURLWithPath: $0).lastPathComponent == legacyURL.lastPathComponent })
        )

        // If delete fails while removing legacy file, canonical v2 MUST NOT have been deleted first (no legacy resurrection!)
        fs.failRemoveURLPredicate = { url in
            if url.lastPathComponent == legacyURL.lastPathComponent {
                return NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES), userInfo: [NSLocalizedDescriptionKey: "cannot remove legacy"])
            }
            return nil
        }
        XCTAssertThrowsError(try restarted.delete(tripId: "CRASH-CLN-59", notifySyncHooks: false))
        guard case .valid(let stillCanonical) = restarted.findValidFormalTrip(sessionId: "CRASH-CLN-59") else {
            return XCTFail("Canonical v2 must remain authoritative when legacy delete fails")
        }
        XCTAssertEqual(stillCanonical.summary.note, "新件权威12点")

        // Clear fault and delete cleanly -> neither file remains and restarted store returns .notFound (zero resurrection)
        fs.failRemoveURLPredicate = nil
        try restarted.delete(tripId: "CRASH-CLN-59", notifySyncHooks: false)
        let afterDeleteStore = TripRecorderStore(storageDirectory: dir)
        if case .notFound = afterDeleteStore.findValidFormalTrip(sessionId: "CRASH-CLN-59") {
            // expected
        } else {
            XCTFail("Deleted trip must NOT resurrect from legacy duplicate")
        }
        XCTAssertTrue(afterDeleteStore.loadAll().isEmpty)
    }

    func testBackup60_ConcurrentVehicleProfileCreationBeforeForwardWritePreservesUserName() throws {
        let dir = try makeTempDir("backup_60_veh_forward_cas")
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = TripRecorderStore(storageDirectory: dir)
        let vpStore = VehicleProfileRegistryStore(directoryURL: dir)

        let data = try JSONEncoder().encode(
            ExtendedTripBackupBundle(
                trips: [],
                vehicleProfiles: ["NB-CONC-60": "备份默认车名"]
            )
        )
        let preview = BackupRestorePreviewEngine.inspectBackup(data: data, against: store)

        // After snapshot confirms NB-CONC-60 is absent, right before forward write, user creates custom vehicle name
        let report = BackupRestorePreviewEngine.executeRestore(
            preview: preview,
            plan: .defaultSafe,
            into: store,
            vehicleProfileStore: vpStore,
            faultInjector: BackupRestoreFaultInjector(onBeforeVehicleProfileSave: { key in
                if key == "NB-CONC-60" {
                    try? vpStore.upsertThrowing(
                        VehicleProfileRecord(vehicleKey: "NB-CONC-60", displayName: "用户刚建新车名", updatedAt: 1_712_020_000)
                    )
                }
            })
        )

        XCTAssertTrue(report.rolledBack)
        XCTAssertEqual(report.restoredVehicleProfileCount, 0)
        XCTAssertEqual(vpStore.displayName(for: "NB-CONC-60"), "用户刚建新车名", "Forward CAS must preserve user-created vehicle name")
    }

    func testBackup61_ConcurrentSidecarEditBeforeForwardWritePreservesUserTagsAndNote() throws {
        let dir = try makeTempDir("backup_61_sidecar_forward_cas")
        defer { try? FileManager.default.removeItem(at: dir) }

        let suiteName = "test.backup61.\(UUID().uuidString)"
        let ud = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { ud.removePersistentDomain(forName: suiteName) }

        let store = TripRecorderStore(storageDirectory: dir)
        let sidecarStore = RideTripSidecarStore(userDefaults: ud)

        let t1 = makeLinearTrip(id: "SC-FWD-61", startTs: 1_712_030_000, pointCount: 15)
        var origMeta = RideTripSidecarMetadata()
        origMeta.tags = ["旧标签"]
        try sidecarStore.replaceMetadataThrowing(origMeta, for: t1.id)

        var bakMeta = RideTripSidecarMetadata()
        bakMeta.tags = ["备份标签"]
        let data = try JSONEncoder().encode(ExtendedTripBackupBundle(trips: [t1], sidecars: [t1.id: bakMeta]))
        let preview = BackupRestorePreviewEngine.inspectBackup(data: data, against: store, sidecarStore: sidecarStore)

        // Between sidecar snapshot and forward write, user edits tags on SC-FWD-61
        let report = BackupRestorePreviewEngine.executeRestore(
            preview: preview,
            plan: .defaultSafe,
            into: store,
            sidecarStore: sidecarStore,
            faultInjector: BackupRestoreFaultInjector(onBeforeSidecarSave: { tid in
                if tid == "SC-FWD-61" {
                    var userEdited = RideTripSidecarMetadata()
                    userEdited.tags = ["用户写前新标签"]
                    try? sidecarStore.replaceMetadataThrowing(userEdited, for: tid)
                }
            })
        )

        XCTAssertTrue(report.rolledBack)
        XCTAssertEqual(sidecarStore.metadata(for: "SC-FWD-61").tags, ["用户写前新标签"], "Forward CAS must preserve concurrent user sidecar edit")
        XCTAssertTrue(store.loadAll().isEmpty, "Trip write from aborted restore must be rolled back cleanly")
    }

    func testBackup62_LegacyCloudDigestManifestCrossVersionPreservesSnapshotAndBlocksSync() throws {
        let dir = try makeTempDir("backup_62_legacy_digest_manifest")
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = TripRecorderStore(storageDirectory: dir)
        let syncGate = BackupRestoreSyncGate()

        let origTrip = makeLinearTrip(id: "LEG-MAN-62", startTs: 1_712_040_000, pointCount: 15, note: "原行程")
        let modifiedTrip = makeLinearTrip(id: "LEG-MAN-62", startTs: 1_712_040_000, pointCount: 20, note: "磁盘当前版本")
        _ = try store.save(modifiedTrip, bypassMinimumDistance: true)

        // Manually write a legacy manifest whose `writtenCanonicalHash` uses cloud NDTRIP-CANON-V2 and `writtenDigestAlgorithm` is nil
        let txId = "legacy-tx-62"
        let txDir = dir
            .appendingPathComponent("RestoreTransactions", isDirectory: true)
            .appendingPathComponent(txId, isDirectory: true)
        let originalsDir = txDir.appendingPathComponent("Originals", isDirectory: true)
        try FileManager.default.createDirectory(at: originalsDir, withIntermediateDirectories: true)
        try JSONEncoder().encode(origTrip).write(to: originalsDir.appendingPathComponent("trip_LEG-MAN-62.json"))

        let legacyManifest = RestoreTransactionManifest(
            txId: txId,
            phase: .applying,
            plannedTripIds: ["LEG-MAN-62"],
            tripSnapshots: [
                "LEG-MAN-62": RestoreTripSnapshotEntry(
                    tripId: "LEG-MAN-62",
                    existedBefore: true,
                    snapshotFileName: "trip_LEG-MAN-62.json",
                    writtenCanonicalHash: TripFolderSyncEngine.canonicalContentHashHex(modifiedTrip),
                    writtenDigestAlgorithm: nil,
                    writeSucceeded: true
                )
            ]
        )
        try JSONEncoder().encode(legacyManifest).write(to: txDir.appendingPathComponent("manifest.json"))

        let recovery = BackupRestorePreviewEngine.performStartupRecovery(in: store, syncGate: syncGate)
        XCTAssertEqual(recovery.blockingIncompleteTxIds, [txId], "Ambiguous legacy cloud-digest manifest must remain blocking")
        XCTAssertTrue(recovery.recoveredTxIds.isEmpty)
        XCTAssertTrue(syncGate.isStartupRecoveryBlocked(), "Sync gate must remain blocked for ambiguous legacy manifest")
        XCTAssertTrue(FileManager.default.fileExists(atPath: txDir.path), "Snapshot directory must be preserved intact")

        // Disk trip must NOT be silently overwritten or deleted
        guard case .valid(let diskTrip) = store.findValidFormalTrip(sessionId: "LEG-MAN-62") else {
            return XCTFail("Disk trip must not be lost")
        }
        XCTAssertEqual(diskTrip.summary.note, "磁盘当前版本")
    }

    func testBackup63_VehicleProfileCrashExternalRenameThenRealStartupRecoveryPreservesExternalName() throws {
        let dir = try makeTempDir("backup_63_veh_crash_startup")
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = TripRecorderStore(storageDirectory: dir)
        let vpStore = VehicleProfileRegistryStore(directoryURL: dir)
        try vpStore.upsertThrowing(VehicleProfileRecord(vehicleKey: "NB-CRASH-63", displayName: "原车名V1", updatedAt: 1_712_050_000))

        let data = try JSONEncoder().encode(
            ExtendedTripBackupBundle(
                trips: [],
                vehicleProfiles: ["NB-CRASH-63": "备份车名V2"]
            )
        )
        let preview = BackupRestorePreviewEngine.inspectBackup(data: data, against: store)
        let plan = BackupRestorePlan(overwriteExistingVehicleProfiles: true)

        // 1. Overwrite NB-CRASH-63 to V2 and simulate hard process crash before commit
        let crashReport = BackupRestorePreviewEngine.executeRestore(
            preview: preview,
            plan: plan,
            into: store,
            vehicleProfileStore: vpStore,
            faultInjector: BackupRestoreFaultInjector(onSimulateCrashAfterVehicleProfileSave: true)
        )
        XCTAssertFalse(crashReport.rolledBack)
        XCTAssertNotNil(crashReport.txId)
        XCTAssertEqual(vpStore.displayName(for: "NB-CRASH-63"), "备份车名V2")

        // 2. External user renames NB-CRASH-63 to V3 after crash
        try vpStore.upsertThrowing(VehicleProfileRecord(vehicleKey: "NB-CRASH-63", displayName: "崩溃后外部新车名V3", updatedAt: 1_712_050_100))

        // 3. Real startup recovery on fresh instances -> MUST preserve external V3 and clean up tx dir
        let restartedStore = TripRecorderStore(storageDirectory: dir)
        let restartedVpStore = VehicleProfileRegistryStore(directoryURL: dir)
        let syncGate = BackupRestoreSyncGate()
        let recovery = BackupRestorePreviewEngine.performStartupRecovery(
            in: restartedStore,
            vehicleProfileStore: restartedVpStore,
            syncGate: syncGate
        )
        XCTAssertTrue(recovery.blockingIncompleteTxIds.isEmpty)
        XCTAssertEqual(recovery.recoveredTxIds, [crashReport.txId!])
        XCTAssertFalse(syncGate.isStartupRecoveryBlocked())
        XCTAssertEqual(restartedVpStore.displayName(for: "NB-CRASH-63"), "崩溃后外部新车名V3")
        XCTAssertTrue(recovery.errors.contains(where: { $0.contains("独立车辆档案") && $0.contains("外部已修改") }))
    }

    // MARK: - Final R1 / R3 Closure Fault Tests (Tests 64–66)

    func testBackup64_DeleteAbortsBeforeRemovingCanonicalV2WhenLegacyCandidateReadFailsEIO() throws {
        let dir = try makeTempDir("backup_64_delete_eio_no_resurrect")
        defer { try? FileManager.default.removeItem(at: dir) }

        let fs = FaultInjectingTripFileSystem()
        let store = TripRecorderStore(storageDirectory: dir, fileSystem: fs)

        let legacyOld = makeLinearTrip(id: "EIO-DEL-64", startTs: 1_712_060_000, pointCount: 40, note: "旧件40点")
        let canonicalNew = makeLinearTrip(id: "EIO-DEL-64", startTs: 1_712_065_000, pointCount: 15, note: "权威新件15点")
        _ = try store.save(canonicalNew, bypassMinimumDistance: true)
        let legacyURL = dir.appendingPathComponent("trip_1712060000_EIO-DEL-.json")
        try JSONEncoder().encode(legacyOld).write(to: legacyURL)

        // Inject EIO when reading the legacy candidate during delete
        fs.failReadURLPredicate = { url in
            if url.lastPathComponent == legacyURL.lastPathComponent {
                return NSError(domain: NSPOSIXErrorDomain, code: Int(EIO), userInfo: [NSLocalizedDescriptionKey: "simulated EIO"])
            }
            return nil
        }
        XCTAssertThrowsError(try store.delete(tripId: "EIO-DEL-64", notifySyncHooks: false))

        // Clear EIO: canonical v2 MUST still exist and remain authoritative (legacy MUST NOT resurrect)
        fs.failReadURLPredicate = nil
        guard case .valid(let stillCanonical) = store.findValidFormalTrip(sessionId: "EIO-DEL-64") else {
            return XCTFail("Canonical v2 must survive aborted delete when legacy candidate hit EIO")
        }
        XCTAssertEqual(stillCanonical.summary.note, "权威新件15点")
        XCTAssertEqual(stillCanonical.trackPoints.count, 15)
    }

    func testBackup65_RetryCleanupReverifiesOnDiskNeverDeletesWhenCanonicalLostOrPathReused() throws {
        // Case A: Canonical v2 lost before retry -> cached legacy path MUST NOT be deleted
        do {
            let dir = try makeTempDir("backup_65_v2_lost")
            defer { try? FileManager.default.removeItem(at: dir) }
            let fs = FaultInjectingTripFileSystem()
            let store = TripRecorderStore(storageDirectory: dir, fileSystem: fs)

            let legacyOld = makeLinearTrip(id: "CACHE-A-65", startTs: 1_712_070_000, pointCount: 30, note: "唯一幸存旧件")
            let legacyURL = dir.appendingPathComponent("trip_1712070000_CACHE-A-.json")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try JSONEncoder().encode(legacyOld).write(to: legacyURL)

            fs.failRemoveURLPredicate = { url in
                url.lastPathComponent == legacyURL.lastPathComponent
                    ? NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES), userInfo: nil)
                    : nil
            }
            let canonicalURL = try XCTUnwrap(
                try store.save(makeLinearTrip(id: "CACHE-A-65", startTs: 1_712_075_000, pointCount: 15, note: "权威v2"), bypassMinimumDistance: true)
            )
            fs.failRemoveURLPredicate = nil

            // Simulate canonical v2 disappearing before retry
            try FileManager.default.removeItem(at: canonicalURL)
            XCTAssertEqual(store.retryPendingDuplicateCleanups(), 0, "Must NOT delete legacy file when canonical v2 is missing")
            XCTAssertTrue(FileManager.default.fileExists(atPath: legacyURL.path))
            guard case .valid(let surviving) = store.findValidFormalTrip(sessionId: "CACHE-A-65") else {
                return XCTFail("Surviving legacy trip must remain readable")
            }
            XCTAssertEqual(surviving.summary.note, "唯一幸存旧件")
        }

        // Case B: Cached path reused by a DIFFERENT trip ID -> retry MUST NOT delete the new trip
        do {
            let dir = try makeTempDir("backup_65_path_reused")
            defer { try? FileManager.default.removeItem(at: dir) }
            let fs = FaultInjectingTripFileSystem()
            let store = TripRecorderStore(storageDirectory: dir, fileSystem: fs)

            let legacyOld = makeLinearTrip(id: "CACHE-B-65", startTs: 1_712_080_000, pointCount: 30, note: "旧件B")
            let reusedURL = dir.appendingPathComponent("trip_1712080000_CACHE-B-.json")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try JSONEncoder().encode(legacyOld).write(to: reusedURL)

            fs.failRemoveURLPredicate = { url in
                url.lastPathComponent == reusedURL.lastPathComponent
                    ? NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES), userInfo: nil)
                    : nil
            }
            _ = try store.save(makeLinearTrip(id: "CACHE-B-65", startTs: 1_712_085_000, pointCount: 15, note: "权威v2-B"), bypassMinimumDistance: true)
            fs.failRemoveURLPredicate = nil

            // Overwrite the old path with a completely different full trip ID sharing the same legacy 8-char prefix (reused path)
            let otherTrip = makeLinearTrip(id: "CACHE-B-OTHER-65", startTs: 1_712_080_000, pointCount: 18, note: "复用路径新行程")
            try JSONEncoder().encode(otherTrip).write(to: reusedURL)

            XCTAssertEqual(store.retryPendingDuplicateCleanups(), 0, "Must NOT delete cached path once its content belongs to another trip ID")
            XCTAssertTrue(FileManager.default.fileExists(atPath: reusedURL.path))
            guard case .valid(let otherRead) = store.findValidFormalTrip(sessionId: "CACHE-B-OTHER-65") else {
                return XCTFail("Trip stored at reused path must survive retry cleanup")
            }
            XCTAssertEqual(otherRead.summary.note, "复用路径新行程")
        }
    }

    func testBackup66_LegacyAssociatedSnapshotsWithoutWrittenDigestFailClosedWhenModified() throws {
        // Part A: Legacy snapshots without writtenDigest (both existedBefore=true & false) with external state -> MUST NOT write/delete, preserve snapshot & block sync
        do {
            let dir = try makeTempDir("backup_66_legacy_assoc_block")
            defer { try? FileManager.default.removeItem(at: dir) }

            let suiteName = "test.backup66.a.\(UUID().uuidString)"
            let ud = try XCTUnwrap(UserDefaults(suiteName: suiteName))
            defer { ud.removePersistentDomain(forName: suiteName) }

            let store = TripRecorderStore(storageDirectory: dir)
            let scStore = RideTripSidecarStore(userDefaults: ud)
            let mkStore = TripManualMarkerStore(directoryURL: dir.appendingPathComponent("ManualMarkers", isDirectory: true), debounceIntervalSec: 0)
            let vpStore = VehicleProfileRegistryStore(directoryURL: dir)
            let syncGate = BackupRestoreSyncGate()

            // Current external states (different from original snapshots / present when previously absent)
            var extScExist = RideTripSidecarMetadata(); extScExist.tags = ["外部修改SC"]
            var extScNew = RideTripSidecarMetadata(); extScNew.tags = ["外部新建SC"]
            try scStore.replaceMetadataThrowing(extScExist, for: "T-SC-EXIST")
            try scStore.replaceMetadataThrowing(extScNew, for: "T-SC-NEW")

            let origMk = TripManualMarker(id: "MK-EXIST", tripId: "T1", kind: .general, createdAt: 1_712_090_000, elapsedSec: 1, latitude: 31.2, longitude: 121.4, note: "原打点", updatedAt: 1_712_090_000)
            let extMkExist = TripManualMarker(id: "MK-EXIST", tripId: "T1", kind: .general, createdAt: 1_712_090_000, elapsedSec: 1, latitude: 31.2, longitude: 121.4, note: "外部修改打点", updatedAt: 1_712_090_050)
            let extMkNew = TripManualMarker(id: "MK-NEW", tripId: "T1", kind: .general, createdAt: 1_712_090_010, elapsedSec: 2, latitude: 31.2, longitude: 121.4, note: "外部新建打点", updatedAt: 1_712_090_060)
            _ = try mkStore.importSingleMarkerReturningWrittenThrowing(extMkExist)
            _ = try mkStore.importSingleMarkerReturningWrittenThrowing(extMkNew)

            let origVp = VehicleProfileRecord(vehicleKey: "NB-VP-EXIST", displayName: "原车名", updatedAt: 1_712_090_000)
            try vpStore.upsertThrowing(VehicleProfileRecord(vehicleKey: "NB-VP-EXIST", displayName: "外部改车名", updatedAt: 1_712_090_050))
            try vpStore.upsertThrowing(VehicleProfileRecord(vehicleKey: "NB-VP-NEW", displayName: "外部新车名", updatedAt: 1_712_090_060))

            let txId = "legacy-assoc-tx-66"
            let txDir = dir.appendingPathComponent("RestoreTransactions", isDirectory: true).appendingPathComponent(txId, isDirectory: true)
            let scDir = txDir.appendingPathComponent("Sidecars", isDirectory: true)
            let mkDir = txDir.appendingPathComponent("Markers", isDirectory: true)
            let vpDir = txDir.appendingPathComponent("VehicleProfiles", isDirectory: true)
            try FileManager.default.createDirectory(at: scDir, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: mkDir, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: vpDir, withIntermediateDirectories: true)

            var origSc = RideTripSidecarMetadata(); origSc.tags = ["原SC"]
            try JSONEncoder().encode(origSc).write(to: scDir.appendingPathComponent("sc_exist.json"))
            try JSONEncoder().encode(origMk).write(to: mkDir.appendingPathComponent("mk_exist.json"))
            try JSONEncoder().encode(origVp).write(to: vpDir.appendingPathComponent("vp_exist.json"))

            let manifest = RestoreTransactionManifest(
                txId: txId,
                phase: .applying,
                sidecarSnapshots: [
                    "T-SC-EXIST": RestoreSidecarSnapshot(tripId: "T-SC-EXIST", existedBefore: true, snapshotFileName: "sc_exist.json", writtenDigest: nil),
                    "T-SC-NEW": RestoreSidecarSnapshot(tripId: "T-SC-NEW", existedBefore: false, snapshotFileName: nil, writtenDigest: nil)
                ],
                markerSnapshots: [
                    "MK-EXIST": RestoreMarkerSnapshot(markerId: "MK-EXIST", existedBefore: true, snapshotFileName: "mk_exist.json", writtenDigest: nil),
                    "MK-NEW": RestoreMarkerSnapshot(markerId: "MK-NEW", existedBefore: false, snapshotFileName: nil, writtenDigest: nil)
                ],
                vehicleProfileSnapshots: [
                    "NB-VP-EXIST": RestoreVehicleProfileSnapshot(vehicleKey: "NB-VP-EXIST", existedBefore: true, snapshotFileName: "vp_exist.json", writtenDigest: nil),
                    "NB-VP-NEW": RestoreVehicleProfileSnapshot(vehicleKey: "NB-VP-NEW", existedBefore: false, snapshotFileName: nil, writtenDigest: nil)
                ]
            )
            try JSONEncoder().encode(manifest).write(to: txDir.appendingPathComponent("manifest.json"))

            let recovery = BackupRestorePreviewEngine.performStartupRecovery(
                in: store,
                sidecarStore: scStore,
                manualMarkerStore: mkStore,
                vehicleProfileStore: vpStore,
                syncGate: syncGate
            )

            XCTAssertEqual(recovery.blockingIncompleteTxIds, [txId])
            XCTAssertTrue(syncGate.isStartupRecoveryBlocked())
            XCTAssertTrue(FileManager.default.fileExists(atPath: txDir.path))
            XCTAssertEqual(scStore.metadata(for: "T-SC-EXIST").tags, ["外部修改SC"])
            XCTAssertEqual(scStore.metadata(for: "T-SC-NEW").tags, ["外部新建SC"])
            XCTAssertEqual(mkStore.marker(id: "MK-EXIST")?.note, "外部修改打点")
            XCTAssertEqual(mkStore.marker(id: "MK-NEW")?.note, "外部新建打点")
            XCTAssertEqual(vpStore.displayName(for: "NB-VP-EXIST"), "外部改车名")
            XCTAssertEqual(vpStore.displayName(for: "NB-VP-NEW"), "外部新车名")
        }

        // Part B: Legacy snapshots without writtenDigest that are ALREADY at original state -> safe idempotent skip & unblock
        do {
            let dir = try makeTempDir("backup_66_legacy_assoc_clean")
            defer { try? FileManager.default.removeItem(at: dir) }

            let suiteName = "test.backup66.b.\(UUID().uuidString)"
            let ud = try XCTUnwrap(UserDefaults(suiteName: suiteName))
            defer { ud.removePersistentDomain(forName: suiteName) }

            let store = TripRecorderStore(storageDirectory: dir)
            let scStore = RideTripSidecarStore(userDefaults: ud)
            let mkStore = TripManualMarkerStore(directoryURL: dir.appendingPathComponent("ManualMarkers", isDirectory: true), debounceIntervalSec: 0)
            let vpStore = VehicleProfileRegistryStore(directoryURL: dir)
            let syncGate = BackupRestoreSyncGate()

            var origSc = RideTripSidecarMetadata(); origSc.tags = ["原SC"]
            try scStore.replaceMetadataThrowing(origSc, for: "T-SC-OK")
            let origMk = TripManualMarker(id: "MK-OK", tripId: "T1", kind: .general, createdAt: 1_712_090_000, elapsedSec: 1, latitude: 31.2, longitude: 121.4, note: "原打点", updatedAt: 1_712_090_000)
            _ = try mkStore.importSingleMarkerReturningWrittenThrowing(origMk)
            let origVp = VehicleProfileRecord(vehicleKey: "NB-VP-OK", displayName: "原车名", updatedAt: 1_712_090_000)
            try vpStore.upsertThrowing(origVp)

            let txId = "legacy-assoc-ok-66"
            let txDir = dir.appendingPathComponent("RestoreTransactions", isDirectory: true).appendingPathComponent(txId, isDirectory: true)
            let scDir = txDir.appendingPathComponent("Sidecars", isDirectory: true)
            let mkDir = txDir.appendingPathComponent("Markers", isDirectory: true)
            let vpDir = txDir.appendingPathComponent("VehicleProfiles", isDirectory: true)
            try FileManager.default.createDirectory(at: scDir, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: mkDir, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: vpDir, withIntermediateDirectories: true)

            try JSONEncoder().encode(origSc).write(to: scDir.appendingPathComponent("sc_ok.json"))
            try JSONEncoder().encode(origMk).write(to: mkDir.appendingPathComponent("mk_ok.json"))
            try JSONEncoder().encode(origVp).write(to: vpDir.appendingPathComponent("vp_ok.json"))

            let manifest = RestoreTransactionManifest(
                txId: txId,
                phase: .applying,
                sidecarSnapshots: [
                    "T-SC-OK": RestoreSidecarSnapshot(tripId: "T-SC-OK", existedBefore: true, snapshotFileName: "sc_ok.json", writtenDigest: nil),
                    "T-SC-ABSENT": RestoreSidecarSnapshot(tripId: "T-SC-ABSENT", existedBefore: false, snapshotFileName: nil, writtenDigest: nil)
                ],
                markerSnapshots: [
                    "MK-OK": RestoreMarkerSnapshot(markerId: "MK-OK", existedBefore: true, snapshotFileName: "mk_ok.json", writtenDigest: nil),
                    "MK-ABSENT": RestoreMarkerSnapshot(markerId: "MK-ABSENT", existedBefore: false, snapshotFileName: nil, writtenDigest: nil)
                ],
                vehicleProfileSnapshots: [
                    "NB-VP-OK": RestoreVehicleProfileSnapshot(vehicleKey: "NB-VP-OK", existedBefore: true, snapshotFileName: "vp_ok.json", writtenDigest: nil),
                    "NB-VP-ABSENT": RestoreVehicleProfileSnapshot(vehicleKey: "NB-VP-ABSENT", existedBefore: false, snapshotFileName: nil, writtenDigest: nil)
                ]
            )
            try JSONEncoder().encode(manifest).write(to: txDir.appendingPathComponent("manifest.json"))

            let recovery = BackupRestorePreviewEngine.performStartupRecovery(
                in: store,
                sidecarStore: scStore,
                manualMarkerStore: mkStore,
                vehicleProfileStore: vpStore,
                syncGate: syncGate
            )
            XCTAssertTrue(recovery.blockingIncompleteTxIds.isEmpty)
            XCTAssertEqual(recovery.recoveredTxIds, [txId])
            XCTAssertFalse(syncGate.isStartupRecoveryBlocked())
            XCTAssertFalse(FileManager.default.fileExists(atPath: txDir.path))
        }
    }
}
