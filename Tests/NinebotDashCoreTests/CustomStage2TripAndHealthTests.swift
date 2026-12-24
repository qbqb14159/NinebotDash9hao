// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

import Foundation
import XCTest
@testable import NinebotDashCore

final class CustomStage2TripAndHealthTests: XCTestCase {

    // MARK: - #5 YYBMS Session Extremes

    func testYYBMSSessionExtremesTrackDeltaTempPowerAndCurrents() {
        let hub = CustomRideSessionHub()

        // Activate a real ride session first (inactive sessions must not accumulate session extremes).
        var startSnap = TelemetrySnapshot()
        startSnap.telemetrySource = .vehicleBLE
        startSnap.bleConnected = true
        startSnap.speedKmh = 20.0
        _ = hub.ingestTelemetry(
            LiveRideTelemetryInput(snapshot: startSnap, monotonicUptimeSec: 99.0, wallTimestampSec: 99.0, isStreaming: true)
        )

        var bms1 = BMSTelemetry()
        bms1.packVoltageVolts = 76.0
        bms1.currentAmps = -32.5 // discharging 32.5A
        bms1.dischargePowerWatts = 2470.0
        bms1.deltaCellMillivolts = 28
        bms1.temperaturesC = [32.0, 35.5]
        bms1.mosfetTempC = 48.0
        hub.updateBMSTelemetry(bms1, connected: true, at: 100.0)

        var bms2 = bms1
        bms2.currentAmps = 14.2 // regen / charging 14.2A
        bms2.dischargePowerWatts = -1080.0
        bms2.deltaCellMillivolts = 64
        bms2.temperaturesC = [34.0, 41.2]
        bms2.mosfetTempC = 61.5
        hub.updateBMSTelemetry(bms2, connected: true, at: 102.0)

        let ext = hub.currentSessionBMSExtremes()
        XCTAssertEqual(ext.maxCellDeltaMv, 64)
        XCTAssertEqual(ext.maxCellTempC ?? 0, 41.2, accuracy: 0.01)
        XCTAssertEqual(ext.maxMosTempC ?? 0, 61.5, accuracy: 0.01)
        XCTAssertEqual(ext.peakPowerWatts, 2470.0, accuracy: 0.1)
        XCTAssertEqual(ext.peakRegenWatts, 1080.0, accuracy: 0.1)
        XCTAssertEqual(ext.peakDischargeCurrentA, 32.5, accuracy: 0.01)
        XCTAssertEqual(ext.peakChargeCurrentA, 14.2, accuracy: 0.01)

        hub.resetSession()
        let cleared = hub.currentSessionBMSExtremes()
        XCTAssertNil(cleared.maxCellDeltaMv)
        XCTAssertNil(cleared.maxCellTempC)
        XCTAssertNil(cleared.maxMosTempC)
        XCTAssertEqual(cleared.peakDischargeCurrentA, 0.0)
        XCTAssertEqual(cleared.peakChargeCurrentA, 0.0)
    }

    // MARK: - #6 Track Point Downsampling (1 Hz or >= 5m) & Filtering

    func testTrackPointDownsamplingByOneHzOrFiveMetersAndFiltersInvalidCoords() {
        let hub = CustomRideSessionHub(
            config: CustomRideSessionConfig(minimumArchiveDistanceKm: 0.10)
        )

        var bms = BMSTelemetry()
        bms.deltaCellMillivolts = 35
        bms.dischargePowerWatts = 900.0
        bms.lastUpdatedUptime = 1000.0
        hub.updateBMSTelemetry(bms, connected: true, at: 1000.0, monotonicUptime: 1000.0)

        // Null-island (0, 0) GPS is not treated as a valid coordinate, while fresh BLE/BMS telemetry
        // is preserved as a 1 Hz Schema v2 `(0, 0)` coordinate-less telemetry point.
        hub.updateLiveCoordinate(latitude: 0.0, longitude: 0.0, altitudeMeters: 10.0, fixUptimeSec: 1000.0)
        var s0 = TelemetrySnapshot()
        s0.timestamp = Date(timeIntervalSince1970: 1000.0)
        s0.telemetrySource = .vehicleBLE
        s0.bleConnected = true
        s0.hasGPSFix = true
        s0.speedKmh = 36.0
        s0.tripDistanceKm = 0.0
        s0.isSimulated = false
        _ = hub.ingestTelemetry(LiveRideTelemetryInput(snapshot: s0, monotonicUptimeSec: 1000.0, isStreaming: true))
        XCTAssertEqual(hub.captureActiveDraftSnapshot()?.unflushedTrackPoints.filter { $0.point.hasValidCoordinate }.count, 0)
        XCTAssertEqual(hub.currentSessionTrackPointCount, 1)

        // Valid start point (Beijing) -> recorded immediately (#1 valid GPS)
        hub.updateLiveCoordinate(latitude: 39.904200, longitude: 116.407400, altitudeMeters: 43.0, fixUptimeSec: 1000.2, sampleTimestampSec: 1000.2)
        var s1 = s0
        s1.timestamp = Date(timeIntervalSince1970: 1000.2)
        _ = hub.ingestTelemetry(LiveRideTelemetryInput(snapshot: s1, monotonicUptimeSec: 1000.2, isStreaming: true))
        XCTAssertEqual(hub.captureActiveDraftSnapshot()?.unflushedTrackPoints.filter { $0.point.hasValidCoordinate }.count, 1)

        // 0.3s later and only ~1m away -> skipped
        hub.updateLiveCoordinate(latitude: 39.904209, longitude: 116.407400, altitudeMeters: 43.0, fixUptimeSec: 1000.5, sampleTimestampSec: 1000.5)
        var s2 = s1
        s2.timestamp = Date(timeIntervalSince1970: 1000.5)
        _ = hub.ingestTelemetry(LiveRideTelemetryInput(snapshot: s2, monotonicUptimeSec: 1000.5, isStreaming: true))
        XCTAssertEqual(hub.captureActiveDraftSnapshot()?.unflushedTrackPoints.filter { $0.point.hasValidCoordinate }.count, 1)

        // 0.6s later but moved ~11m (>= 5m) -> recorded (#2 valid GPS)
        hub.updateLiveCoordinate(latitude: 39.904300, longitude: 116.407400, altitudeMeters: 44.0, fixUptimeSec: 1000.8, sampleTimestampSec: 1000.8)
        var s3 = s2
        s3.timestamp = Date(timeIntervalSince1970: 1000.8)
        _ = hub.ingestTelemetry(LiveRideTelemetryInput(snapshot: s3, monotonicUptimeSec: 1000.8, isStreaming: true))
        XCTAssertEqual(hub.captureActiveDraftSnapshot()?.unflushedTrackPoints.filter { $0.point.hasValidCoordinate }.count, 2)

        // 1.1s later with fresh GPS fix at same spot (>= 1 Hz) -> recorded (#3 valid GPS)
        hub.updateLiveCoordinate(latitude: 39.904300, longitude: 116.407400, altitudeMeters: 44.0, fixUptimeSec: 1001.9, sampleTimestampSec: 1001.9)
        var s4 = s3
        s4.timestamp = Date(timeIntervalSince1970: 1001.9)
        _ = hub.ingestTelemetry(LiveRideTelemetryInput(snapshot: s4, monotonicUptimeSec: 1001.9, isStreaming: true))
        XCTAssertEqual(hub.captureActiveDraftSnapshot()?.unflushedTrackPoints.filter { $0.point.hasValidCoordinate }.count, 3)

        // Continue riding at 36 km/h for 12s without GPS coordinates -> 1 Hz `(0, 0)` BLE/BMS telemetry points recorded,
        // while valid GPS coordinate count stays strictly 3.
        hub.updateLiveCoordinate(latitude: nil, longitude: nil)
        for sec in 2...14 {
            let t = 1000.0 + Double(sec)
            bms.lastUpdatedUptime = t
            hub.updateBMSTelemetry(bms, connected: true, at: t, monotonicUptime: t)
            var s = s4
            s.timestamp = Date(timeIntervalSince1970: t)
            _ = hub.ingestTelemetry(LiveRideTelemetryInput(snapshot: s, monotonicUptimeSec: t, isStreaming: true))
        }

        let countBeforeSim = hub.currentSessionTrackPointCount
        // Simulated frame must NOT append track points or pollute distance
        hub.updateLiveCoordinate(latitude: 39.905000, longitude: 116.407400, altitudeMeters: 44.0, fixUptimeSec: 1015.0, sampleTimestampSec: 1015.0)
        var sim = s4
        sim.timestamp = Date(timeIntervalSince1970: 1015.0)
        sim.isSimulated = true
        _ = hub.ingestTelemetry(LiveRideTelemetryInput(snapshot: sim, monotonicUptimeSec: 1015.0, isStreaming: true))
        XCTAssertEqual(hub.currentSessionTrackPointCount, countBeforeSim)

        // Archive full recorded trip
        let recorded = hub.finalizeAndArchiveRecordedTrip(at: 1015.0, reason: "manual")
        XCTAssertNotNil(recorded)
        XCTAssertEqual(recorded?.trackPoints.filter(\.hasValidCoordinate).count, 3)
        XCTAssertEqual(recorded?.trackPoints.filter { !$0.hasValidCoordinate }.count, countBeforeSim - 3)
        XCTAssertEqual(recorded?.trackPoints.first(where: { $0.hasValidCoordinate })?.cellDeltaMv, 35)
        XCTAssertGreaterThanOrEqual(recorded?.summary.distanceKm ?? 0, 0.12)
        XCTAssertEqual(hub.currentSessionTrackPointCount, 0)
    }

    // MARK: - #6 Persistence, Legacy Compatibility & <100m Discard

    func testTripRecorderStorePersistsLoadsLegacyAndDiscardsShortMoves() throws {
        let tempDir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("NinebotDashStage2Tests_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = TripRecorderStore(storageDirectory: tempDir, minimumDistanceKm: 0.10)

        // Short move (0.05 km < 0.10 km) must be discarded
        let shortTrip = RecordedTrip(
            summary: CustomTripArchiveSummary(
                id: "short-move",
                startedAt: 1700000000,
                endedAt: 1700000030,
                distanceKm: 0.05,
                durationSec: 30,
                maxSpeedKmh: 8,
                avgSpeedKmh: 6,
                peakPowerWatts: 300,
                peakRegenWatts: 0,
                consumedWh: 1.5,
                regenWh: 0,
                avgWhPerKm: nil,
                maxCellDeltaMv: 18,
                maxCellTempC: 28,
                maxMosTempC: 32,
                archiveReason: "manual"
            ),
            trackPoints: []
        )
        XCTAssertNil(try store.save(shortTrip))
        XCTAssertTrue(store.loadAll().isEmpty)

        // Valid trip saved atomically
        let validTrip = RecordedTrip(
            summary: CustomTripArchiveSummary(
                id: "trip-valid-001",
                startedAt: 1700001000,
                endedAt: 1700001600,
                distanceKm: 4.2,
                durationSec: 600,
                maxSpeedKmh: 48.5,
                avgSpeedKmh: 25.2,
                peakPowerWatts: 2400,
                peakRegenWatts: 850,
                consumedWh: 145.0,
                regenWh: 15.0,
                avgWhPerKm: 31.0,
                maxCellDeltaMv: 42,
                maxCellTempC: 38.5,
                maxMosTempC: 51.0,
                archiveReason: "vehicle_powered_off"
            ),
            trackPoints: [
                TripTrackPoint(timestamp: 1700001000, latitude: 31.2304, longitude: 121.4737, altitudeMeters: 12.0, speedKmh: 20.0, powerWatts: 800, cellDeltaMv: 22),
                TripTrackPoint(timestamp: 1700001005, latitude: 31.2310, longitude: 121.4742, altitudeMeters: 12.5, speedKmh: 36.0, powerWatts: 1500, cellDeltaMv: 38),
            ]
        )
        let savedURL = try store.save(validTrip)
        XCTAssertNotNil(savedURL)

        // Legacy Stage 1 summary-only JSON file + corrupted JSON file
        let legacySummary = CustomTripArchiveSummary(
            id: "legacy-001",
            startedAt: 1700000500,
            endedAt: 1700000800,
            distanceKm: 1.5,
            durationSec: 300,
            maxSpeedKmh: 32,
            avgSpeedKmh: 18,
            peakPowerWatts: 1100,
            peakRegenWatts: 300,
            consumedWh: 50,
            regenWh: 5,
            avgWhPerKm: 30,
            maxCellDeltaMv: 25,
            maxCellTempC: 33,
            maxMosTempC: 44,
            archiveReason: "ble_disconnected"
        )
        let legacyData = try JSONEncoder().encode(legacySummary)
        try legacyData.write(to: tempDir.appendingPathComponent("trip_legacy.json"))
        try Data("{corrupted json".utf8).write(to: tempDir.appendingPathComponent("broken.json"))

        let loaded = store.loadAll()
        XCTAssertEqual(loaded.count, 2)
        // Sorted newest-first
        XCTAssertEqual(loaded[0].id, "trip-valid-001")
        XCTAssertEqual(loaded[0].trackPoints.count, 2)
        XCTAssertEqual(loaded[1].id, "legacy-001")
        XCTAssertTrue(loaded[1].trackPoints.isEmpty)

        // Delete works
        try store.delete(tripId: "trip-valid-001")
        let afterDelete = store.loadAll()
        XCTAssertEqual(afterDelete.count, 1)
        XCTAssertEqual(afterDelete[0].id, "legacy-001")
    }

    // MARK: - #6 GPX 1.1 & CSV Export Validation

    func testGPXAndCSVExportFormatAndXMLValidity() throws {
        let trip = RecordedTrip(
            summary: CustomTripArchiveSummary(
                id: "export-001",
                startedAt: 1700001000,
                endedAt: 1700001120,
                distanceKm: 1.25,
                durationSec: 120,
                maxSpeedKmh: 45.0,
                avgSpeedKmh: 37.5,
                peakPowerWatts: 2100,
                peakRegenWatts: 600,
                consumedWh: 42.0,
                regenWh: 4.0,
                avgWhPerKm: 30.4,
                maxCellDeltaMv: 44,
                maxCellTempC: 37.0,
                maxMosTempC: 49.0,
                archiveReason: "manual"
            ),
            trackPoints: [
                TripTrackPoint(timestamp: 1700001000, latitude: 39.904200, longitude: 116.407400, altitudeMeters: 43.2, speedKmh: 28.5, powerWatts: 920.5, cellDeltaMv: 24),
                TripTrackPoint(timestamp: 1700001002, latitude: 39.904500, longitude: 116.407900, altitudeMeters: 43.8, speedKmh: 45.0, powerWatts: -320.0, cellDeltaMv: 44),
            ]
        )

        // 1. GPX 1.1 XML validity via Foundation.XMLParser
        let gpx = TripExportFormatter.makeGPX(for: trip, title: "九号 & 测速 <Test>")
        XCTAssertTrue(gpx.contains("<?xml version=\"1.0\" encoding=\"UTF-8\"?>"))
        XCTAssertTrue(gpx.contains("xmlns=\"http://www.topografix.com/GPX/1/1\""))
        XCTAssertTrue(gpx.contains("九号 &amp; 测速 &lt;Test&gt;"))
        XCTAssertTrue(gpx.contains("lat=\"39.904200\" lon=\"116.407400\""))
        XCTAssertTrue(gpx.contains("<nd:speed_kmh>28.50</nd:speed_kmh>"))
        XCTAssertTrue(gpx.contains("<nd:power_w>-320.0</nd:power_w>"))
        XCTAssertTrue(gpx.contains("<nd:cell_delta_mv>44</nd:cell_delta_mv>"))

        let parser = XMLParser(data: Data(gpx.utf8))
        let delegate = SimpleXMLValidationDelegate()
        parser.delegate = delegate
        XCTAssertTrue(parser.parse(), "GPX output must be valid XML: \(delegate.parseError?.localizedDescription ?? "")")
        XCTAssertNil(delegate.parseError)
        XCTAssertEqual(delegate.trkptCount, 2)

        // 2. CSV structure & values
        let csv = TripExportFormatter.makeCSV(for: trip)
        let lines = csv.split(separator: "\n", omittingEmptySubsequences: true)
        XCTAssertEqual(lines.count, 3)
        XCTAssertEqual(String(lines[0]), "timestamp_iso,timestamp_unix,latitude,longitude,altitude_m,speed_kmh,power_w,cell_delta_mv")
        let cols1 = lines[1].split(separator: ",", omittingEmptySubsequences: false)
        XCTAssertEqual(cols1.count, 8)
        XCTAssertEqual(String(cols1[2]), "39.904200")
        XCTAssertEqual(String(cols1[3]), "116.407400")
        XCTAssertEqual(String(cols1[5]), "28.50")
        XCTAssertEqual(String(cols1[6]), "920.5")
        XCTAssertEqual(String(cols1[7]), "24")

        // 3. File export round-trip
        let exportDir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("NinebotDashExportsTest_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: exportDir) }

        let store = TripRecorderStore(storageDirectory: exportDir)
        let gpxURL = try store.exportGPXFile(for: trip, in: exportDir)
        let csvURL = try store.exportCSVFile(for: trip, in: exportDir)
        XCTAssertEqual(gpxURL.pathExtension, "gpx")
        XCTAssertEqual(csvURL.pathExtension, "csv")
        XCTAssertTrue(FileManager.default.fileExists(atPath: gpxURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: csvURL.path))
    }
}

private final class SimpleXMLValidationDelegate: NSObject, XMLParserDelegate {
    var parseError: Error?
    var trkptCount: Int = 0

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        if elementName == "trkpt" {
            trkptCount += 1
        }
    }

    func parser(_ parser: XMLParser, parseErrorOccurred parseError: Error) {
        self.parseError = parseError
    }
}
