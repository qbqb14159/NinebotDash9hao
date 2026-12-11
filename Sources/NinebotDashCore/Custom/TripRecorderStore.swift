// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

import Foundation

/// A single downsampled GPS + telemetry point stored in a recorded ride track.
/// Sampled at >= 1 Hz or >= 5 m displacement by `CustomRideSessionHub`.
public struct TripTrackPoint: Codable, Equatable, Sendable {
    public let timestamp: TimeInterval
    public let latitude: Double
    public let longitude: Double
    public let altitudeMeters: Double
    public let speedKmh: Double
    public let powerWatts: Double?
    public let cellDeltaMv: Int?

    public init(
        timestamp: TimeInterval,
        latitude: Double,
        longitude: Double,
        altitudeMeters: Double = 0,
        speedKmh: Double,
        powerWatts: Double? = nil,
        cellDeltaMv: Int? = nil
    ) {
        self.timestamp = timestamp
        self.latitude = latitude
        self.longitude = longitude
        self.altitudeMeters = altitudeMeters
        self.speedKmh = speedKmh
        self.powerWatts = powerWatts
        self.cellDeltaMv = cellDeltaMv
    }
}

/// Complete persisted ride record (summary + downsampled trajectory).
public struct RecordedTrip: Codable, Equatable, Sendable, Identifiable {
    public static let currentSchemaVersion = 1

    public let schemaVersion: Int
    public let summary: CustomTripArchiveSummary
    public let trackPoints: [TripTrackPoint]

    public var id: String { summary.id }

    public init(
        schemaVersion: Int = RecordedTrip.currentSchemaVersion,
        summary: CustomTripArchiveSummary,
        trackPoints: [TripTrackPoint]
    ) {
        self.schemaVersion = schemaVersion
        self.summary = summary
        self.trackPoints = trackPoints
    }
}

/// Pure geodesic helpers for trajectory filtering & distance downsampling.
public enum TripGeoMath {
    private static let earthRadiusMeters = 6_371_000.0

    public static func isValidCoordinate(latitude: Double, longitude: Double) -> Bool {
        guard latitude.isFinite, longitude.isFinite else { return false }
        guard latitude >= -90.0, latitude <= 90.0, longitude >= -180.0, longitude <= 180.0 else {
            return false
        }
        // Reject exact (0, 0) uninitialized coordinate
        if abs(latitude) < 1e-6 && abs(longitude) < 1e-6 {
            return false
        }
        return true
    }

    public static func haversineMeters(
        lat1: Double,
        lon1: Double,
        lat2: Double,
        lon2: Double
    ) -> Double {
        let dLat = (lat2 - lat1) * .pi / 180.0
        let dLon = (lon2 - lon1) * .pi / 180.0
        let rLat1 = lat1 * .pi / 180.0
        let rLat2 = lat2 * .pi / 180.0
        let a = sin(dLat / 2.0) * sin(dLat / 2.0)
            + cos(rLat1) * cos(rLat2) * sin(dLon / 2.0) * sin(dLon / 2.0)
        let c = 2.0 * atan2(sqrt(max(0.0, a)), sqrt(max(0.0, 1.0 - a)))
        return earthRadiusMeters * c
    }
}

/// Pure GPX 1.1 & CSV exporter for Insta360 / GoPro / Jianying / Telemetry Overlay workflows.
public enum TripExportFormatter {
    private static func iso8601UTC(_ timestamp: TimeInterval) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: Date(timeIntervalSince1970: timestamp))
    }

    private static func xmlEscape(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }

    private static func fmt(_ value: Double, digits: Int) -> String {
        String(format: "%.\(digits)f", locale: Locale(identifier: "en_US_POSIX"), value)
    }

    public static func suggestedFileName(for trip: RecordedTrip, ext: String) -> String {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = TimeZone.current
        df.dateFormat = "yyyyMMdd_HHmmss"
        let stamp = df.string(from: Date(timeIntervalSince1970: trip.summary.startedAt))
        return "NinebotDash_\(stamp).\(ext)"
    }

    public static func makeGPX(for trip: RecordedTrip, title: String? = nil) -> String {
        let name = xmlEscape(title ?? "九号骑行记录 \(fmt(trip.summary.distanceKm, digits: 2)) km")
        let avgWhText = trip.summary.avgWhPerKm.map { "\(fmt($0, digits: 1)) Wh/km" } ?? "--"
        let desc = xmlEscape(
            "里程 \(fmt(trip.summary.distanceKm, digits: 2)) km · 均速 \(fmt(trip.summary.avgSpeedKmh, digits: 1)) km/h · 极速 \(fmt(trip.summary.maxSpeedKmh, digits: 1)) km/h · 能耗 \(avgWhText)"
        )

        var lines: [String] = []
        lines.reserveCapacity(trip.trackPoints.count * 8 + 16)
        lines.append("<?xml version=\"1.0\" encoding=\"UTF-8\"?>")
        lines.append("<gpx version=\"1.1\" creator=\"NinebotDash9hao\" xmlns=\"http://www.topografix.com/GPX/1/1\" xmlns:nd=\"https://github.com/qbqb14159/NinebotDash9hao/gpx/1\">")
        lines.append("  <metadata>")
        lines.append("    <name>\(name)</name>")
        lines.append("    <desc>\(desc)</desc>")
        lines.append("    <time>\(iso8601UTC(trip.summary.startedAt))</time>")
        lines.append("  </metadata>")
        lines.append("  <trk>")
        lines.append("    <name>\(name)</name>")
        lines.append("    <trkseg>")

        for pt in trip.trackPoints where TripGeoMath.isValidCoordinate(latitude: pt.latitude, longitude: pt.longitude) {
            lines.append("      <trkpt lat=\"\(fmt(pt.latitude, digits: 6))\" lon=\"\(fmt(pt.longitude, digits: 6))\">")
            if pt.altitudeMeters.isFinite {
                lines.append("        <ele>\(fmt(pt.altitudeMeters, digits: 1))</ele>")
            }
            lines.append("        <time>\(iso8601UTC(pt.timestamp))</time>")
            lines.append("        <extensions>")
            lines.append("          <nd:speed_kmh>\(fmt(max(0.0, pt.speedKmh), digits: 2))</nd:speed_kmh>")
            if let power = pt.powerWatts, power.isFinite {
                lines.append("          <nd:power_w>\(fmt(power, digits: 1))</nd:power_w>")
            }
            if let delta = pt.cellDeltaMv, delta >= 0 {
                lines.append("          <nd:cell_delta_mv>\(delta)</nd:cell_delta_mv>")
            }
            lines.append("        </extensions>")
            lines.append("      </trkpt>")
        }

        lines.append("    </trkseg>")
        lines.append("  </trk>")
        lines.append("</gpx>")
        return lines.joined(separator: "\n") + "\n"
    }

    public static func makeCSV(for trip: RecordedTrip) -> String {
        var lines: [String] = []
        lines.reserveCapacity(trip.trackPoints.count + 1)
        lines.append("timestamp_iso,timestamp_unix,latitude,longitude,altitude_m,speed_kmh,power_w,cell_delta_mv")

        for pt in trip.trackPoints where TripGeoMath.isValidCoordinate(latitude: pt.latitude, longitude: pt.longitude) {
            let iso = iso8601UTC(pt.timestamp)
            let unix = fmt(pt.timestamp, digits: 3)
            let lat = fmt(pt.latitude, digits: 6)
            let lon = fmt(pt.longitude, digits: 6)
            let alt = pt.altitudeMeters.isFinite ? fmt(pt.altitudeMeters, digits: 1) : ""
            let spd = pt.speedKmh.isFinite ? fmt(max(0.0, pt.speedKmh), digits: 2) : "0.00"
            let pwr = pt.powerWatts.flatMap { $0.isFinite ? fmt($0, digits: 1) : nil } ?? ""
            let dmv = pt.cellDeltaMv.map { String(max(0, $0)) } ?? ""
            lines.append("\(iso),\(unix),\(lat),\(lon),\(alt),\(spd),\(pwr),\(dmv)")
        }

        return lines.joined(separator: "\n") + "\n"
    }
}

/// Per-trip JSON file store for the Riding Blackbox (#6).
/// Stores each trip in an isolated file under `Documents/CustomTrips/` to prevent single-file corruption.
public final class TripRecorderStore: @unchecked Sendable {
    public static let shared = TripRecorderStore()
    public static let defaultMinimumDistanceKm: Double = 0.10

    private let lock = NSLock()
    private let storageDirectory: URL
    private let minimumDistanceKm: Double

    public init(
        storageDirectory: URL? = nil,
        minimumDistanceKm: Double = TripRecorderStore.defaultMinimumDistanceKm
    ) {
        if let dir = storageDirectory {
            self.storageDirectory = dir
        } else {
            let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            self.storageDirectory = docs.appendingPathComponent("CustomTrips", isDirectory: true)
        }
        self.minimumDistanceKm = max(0.0, minimumDistanceKm)
    }

    public var directoryURL: URL { storageDirectory }

    /// Persists a `RecordedTrip` atomically. Returns `nil` if shorter than `minimumDistanceKm` (short moves discarded).
    @discardableResult
    public func save(_ trip: RecordedTrip, bypassMinimumDistance: Bool = false) throws -> URL? {
        guard bypassMinimumDistance || trip.summary.distanceKm >= minimumDistanceKm else {
            return nil
        }
        return try lock.withLock {
            try FileManager.default.createDirectory(at: storageDirectory, withIntermediateDirectories: true)
            let fileURL = fileURLForTripLocked(trip.summary)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(trip)
            try data.write(to: fileURL, options: .atomic)
            return fileURL
        }
    }

    /// Loads all valid recorded trips sorted newest-first.
    /// Gracefully upgrades legacy Stage-1 summary-only JSON files (`trackPoints = []`) and skips corrupted files.
    public func loadAll() -> [RecordedTrip] {
        lock.withLock {
            guard let urls = try? FileManager.default.contentsOfDirectory(
                at: storageDirectory,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            ) else {
                return []
            }
            let decoder = JSONDecoder()
            var trips: [RecordedTrip] = []
            for url in urls where url.pathExtension.lowercased() == "json" {
                guard let data = try? Data(contentsOf: url) else { continue }
                if let full = try? decoder.decode(RecordedTrip.self, from: data) {
                    trips.append(full)
                } else if let legacySummary = try? decoder.decode(CustomTripArchiveSummary.self, from: data) {
                    trips.append(RecordedTrip(summary: legacySummary, trackPoints: []))
                }
            }
            return trips.sorted { $0.summary.startedAt > $1.summary.startedAt }
        }
    }

    /// Deletes the trip matching `tripId` from disk.
    public func delete(tripId: String) throws {
        try lock.withLock {
            guard let urls = try? FileManager.default.contentsOfDirectory(
                at: storageDirectory,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            ) else {
                return
            }
            let decoder = JSONDecoder()
            for url in urls where url.pathExtension.lowercased() == "json" {
                guard let data = try? Data(contentsOf: url) else { continue }
                if let full = try? decoder.decode(RecordedTrip.self, from: data), full.id == tripId {
                    try FileManager.default.removeItem(at: url)
                    return
                }
                if let legacy = try? decoder.decode(CustomTripArchiveSummary.self, from: data), legacy.id == tripId {
                    try FileManager.default.removeItem(at: url)
                    return
                }
            }
        }
    }

    /// Deletes all stored trips.
    public func deleteAll() throws {
        try lock.withLock {
            guard let urls = try? FileManager.default.contentsOfDirectory(
                at: storageDirectory,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            ) else {
                return
            }
            for url in urls where url.pathExtension.lowercased() == "json" {
                try FileManager.default.removeItem(at: url)
            }
        }
    }

    /// Writes a GPX 1.1 file to a temporary export directory and returns its URL for Share Sheet.
    public func exportGPXFile(for trip: RecordedTrip, in directory: URL? = nil) throws -> URL {
        let dir = directory ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("NinebotDashExports", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let fileURL = dir.appendingPathComponent(TripExportFormatter.suggestedFileName(for: trip, ext: "gpx"))
        let content = TripExportFormatter.makeGPX(for: trip)
        try Data(content.utf8).write(to: fileURL, options: .atomic)
        return fileURL
    }

    /// Writes a CSV file to a temporary export directory and returns its URL for Share Sheet.
    public func exportCSVFile(for trip: RecordedTrip, in directory: URL? = nil) throws -> URL {
        let dir = directory ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("NinebotDashExports", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let fileURL = dir.appendingPathComponent(TripExportFormatter.suggestedFileName(for: trip, ext: "csv"))
        let content = TripExportFormatter.makeCSV(for: trip)
        try Data(content.utf8).write(to: fileURL, options: .atomic)
        return fileURL
    }

    private func fileURLForTripLocked(_ summary: CustomTripArchiveSummary) -> URL {
        let prefix = String(summary.id.prefix(8))
        return storageDirectory.appendingPathComponent("trip_\(Int(summary.startedAt))_\(prefix).json")
    }
}
