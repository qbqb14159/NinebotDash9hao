// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

import Foundation

/// A single downsampled GPS + telemetry point stored in a recorded ride track.
/// Sampled at >= 1 Hz or >= 5 m displacement by `CustomRideSessionHub`.
public struct TripTrackPoint: Codable, Equatable, Sendable {
    /// Schema v2 backward-compatible negative sentinel indicating speed was unavailable
    /// (never disguised as `0.0 km/h`). Downstream analyzers treat `< 0` as missing.
    public static let missingSpeedSentinel: Double = -1.0

    public let timestamp: TimeInterval
    public let latitude: Double
    public let longitude: Double
    public let altitudeMeters: Double
    public let speedKmh: Double
    public let powerWatts: Double?
    public let cellDeltaMv: Int?
    public let voltageV: Double?
    public let currentA: Double?
    public let socPercent: Int?
    public let gearRaw: Int?

    public var hasValidCoordinate: Bool {
        TripGeoMath.isValidCoordinate(latitude: latitude, longitude: longitude)
    }

    public var hasValidSpeed: Bool {
        speedKmh.isFinite && speedKmh >= 0.0
    }

    public var validSpeedKmh: Double? {
        hasValidSpeed ? speedKmh : nil
    }

    public var hasValidAltitude: Bool {
        altitudeMeters.isFinite && abs(altitudeMeters) > 0.01
    }

    public init(
        timestamp: TimeInterval,
        latitude: Double,
        longitude: Double,
        altitudeMeters: Double = 0,
        speedKmh: Double,
        powerWatts: Double? = nil,
        cellDeltaMv: Int? = nil,
        voltageV: Double? = nil,
        currentA: Double? = nil,
        socPercent: Int? = nil,
        gearRaw: Int? = nil
    ) {
        self.timestamp = timestamp
        self.latitude = latitude
        self.longitude = longitude
        self.altitudeMeters = altitudeMeters
        self.speedKmh = speedKmh
        self.powerWatts = powerWatts
        self.cellDeltaMv = cellDeltaMv
        self.voltageV = voltageV
        self.currentA = currentA
        self.socPercent = socPercent
        self.gearRaw = gearRaw
    }
}

/// Complete persisted ride record (summary + downsampled trajectory).
public struct RecordedTrip: Codable, Equatable, Sendable, Identifiable {
    public static let currentSchemaVersion = 2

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

    public func updatingNote(
        _ note: String?,
        at updatedAt: TimeInterval = Date().timeIntervalSince1970
    ) -> RecordedTrip {
        let trimmed = note?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedNote = (trimmed?.isEmpty == false) ? trimmed : nil
        return RecordedTrip(
            schemaVersion: max(schemaVersion, RecordedTrip.currentSchemaVersion),
            summary: summary.withUpdatedNote(normalizedNote, updatedAt: updatedAt),
            trackPoints: trackPoints
        )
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

    /// Splits a track into contiguous valid-coordinate segments, breaking cleanly across
    /// `(0, 0)` coordinate-less telemetry points so maps, GPX `<trkseg>`, and privacy masking
    /// never draw straight lines across GPS dropout gaps.
    public static func splitIntoValidCoordinateSegments(_ points: [TripTrackPoint]) -> [[TripTrackPoint]] {
        var segments: [[TripTrackPoint]] = []
        var current: [TripTrackPoint] = []
        for pt in points {
            if pt.hasValidCoordinate {
                current.append(pt)
            } else if !current.isEmpty {
                segments.append(current)
                current = []
            }
        }
        if !current.isEmpty {
            segments.append(current)
        }
        return segments
    }

    /// Converts a persisted WGS-84 track coordinate into GCJ-02 for mainland China map rendering
    /// (Apple MapKit / Amap tiles). Coordinates outside mainland China are returned unchanged.
    /// Never mutates stored track points or GPX/CSV exports.
    public static func toDisplayCoordinate(latitude: Double, longitude: Double) -> (latitude: Double, longitude: Double) {
        let converted = GeoCoordMath.wgs84ToGcj02(
            NavigationGeoPoint(latitude: latitude, longitude: longitude)
        )
        return (converted.latitude, converted.longitude)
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
        var metaExt: [String] = []
        if let moving = trip.summary.movingDurationSec, moving.isFinite {
            metaExt.append("      <nd:moving_duration_sec>\(fmt(moving, digits: 1))</nd:moving_duration_sec>")
        }
        if let movingAvg = trip.summary.movingAvgSpeedKmh, movingAvg.isFinite {
            metaExt.append("      <nd:moving_avg_speed_kmh>\(fmt(movingAvg, digits: 2))</nd:moving_avg_speed_kmh>")
        }
        if let gain = trip.summary.elevationGainMeters, gain.isFinite {
            metaExt.append("      <nd:elevation_gain_m>\(fmt(gain, digits: 1))</nd:elevation_gain_m>")
        }
        if let loss = trip.summary.elevationLossMeters, loss.isFinite {
            metaExt.append("      <nd:elevation_loss_m>\(fmt(loss, digits: 1))</nd:elevation_loss_m>")
        }
        if let sSoc = trip.summary.startSocPercent {
            metaExt.append("      <nd:start_soc_pct>\(sSoc)</nd:start_soc_pct>")
        }
        if let eSoc = trip.summary.endSocPercent {
            metaExt.append("      <nd:end_soc_pct>\(eSoc)</nd:end_soc_pct>")
        }
        if let ah = trip.summary.bmsConsumedAhDelta, ah.isFinite {
            metaExt.append("      <nd:bms_consumed_ah_delta>\(fmt(ah, digits: 3))</nd:bms_consumed_ah_delta>")
        }
        if let note = trip.summary.note, !note.isEmpty {
            metaExt.append("      <nd:note>\(xmlEscape(note))</nd:note>")
        }
        if !metaExt.isEmpty {
            lines.append("    <extensions>")
            lines.append(contentsOf: metaExt)
            lines.append("    </extensions>")
        }
        lines.append("  </metadata>")
        lines.append("  <trk>")
        lines.append("    <name>\(name)</name>")
        let segments = TripGeoMath.splitIntoValidCoordinateSegments(trip.trackPoints)
        if segments.isEmpty {
            lines.append("    <trkseg>")
            lines.append("    </trkseg>")
        } else {
            for segment in segments {
                lines.append("    <trkseg>")
                for pt in segment {
                    lines.append("      <trkpt lat=\"\(fmt(pt.latitude, digits: 6))\" lon=\"\(fmt(pt.longitude, digits: 6))\">")
                    if pt.altitudeMeters.isFinite {
                        lines.append("        <ele>\(fmt(pt.altitudeMeters, digits: 1))</ele>")
                    }
                    lines.append("        <time>\(iso8601UTC(pt.timestamp))</time>")
                    lines.append("        <extensions>")
                    if pt.hasValidSpeed {
                        lines.append("          <nd:speed_kmh>\(fmt(pt.speedKmh, digits: 2))</nd:speed_kmh>")
                    }
                    if let power = pt.powerWatts, power.isFinite {
                        lines.append("          <nd:power_w>\(fmt(power, digits: 1))</nd:power_w>")
                    }
                    if let delta = pt.cellDeltaMv, delta >= 0 {
                        lines.append("          <nd:cell_delta_mv>\(delta)</nd:cell_delta_mv>")
                    }
                    if let v = pt.voltageV, v.isFinite {
                        lines.append("          <nd:voltage_v>\(fmt(v, digits: 2))</nd:voltage_v>")
                    }
                    if let a = pt.currentA, a.isFinite {
                        lines.append("          <nd:current_a>\(fmt(a, digits: 2))</nd:current_a>")
                    }
                    if let soc = pt.socPercent {
                        lines.append("          <nd:soc_pct>\(soc)</nd:soc_pct>")
                    }
                    if let gear = pt.gearRaw {
                        lines.append("          <nd:gear_raw>\(gear)</nd:gear_raw>")
                    }
                    lines.append("        </extensions>")
                    lines.append("      </trkpt>")
                }
                lines.append("    </trkseg>")
            }
        }

        lines.append("  </trk>")
        lines.append("</gpx>")
        return lines.joined(separator: "\n") + "\n"
    }

    public static func makeCSV(for trip: RecordedTrip, includeExtendedV2Columns: Bool = false) -> String {
        var lines: [String] = []
        lines.reserveCapacity(trip.trackPoints.count + 1)
        if includeExtendedV2Columns {
            lines.append("timestamp_iso,timestamp_unix,latitude,longitude,altitude_m,speed_kmh,power_w,cell_delta_mv,voltage_v,current_a,soc_pct,gear_raw")
        } else {
            lines.append("timestamp_iso,timestamp_unix,latitude,longitude,altitude_m,speed_kmh,power_w,cell_delta_mv")
        }

        for pt in trip.trackPoints where TripGeoMath.isValidCoordinate(latitude: pt.latitude, longitude: pt.longitude) {
            let iso = iso8601UTC(pt.timestamp)
            let unix = fmt(pt.timestamp, digits: 3)
            let lat = fmt(pt.latitude, digits: 6)
            let lon = fmt(pt.longitude, digits: 6)
            let alt = pt.altitudeMeters.isFinite ? fmt(pt.altitudeMeters, digits: 1) : ""
            let spd = pt.hasValidSpeed ? fmt(pt.speedKmh, digits: 2) : ""
            let pwr = pt.powerWatts.flatMap { $0.isFinite ? fmt($0, digits: 1) : nil } ?? ""
            let dmv = pt.cellDeltaMv.map { String(max(0, $0)) } ?? ""
            if includeExtendedV2Columns {
                let volt = pt.voltageV.flatMap { $0.isFinite ? fmt($0, digits: 2) : nil } ?? ""
                let curr = pt.currentA.flatMap { $0.isFinite ? fmt($0, digits: 2) : nil } ?? ""
                let soc = pt.socPercent.map { String($0) } ?? ""
                let gear = pt.gearRaw.map { String($0) } ?? ""
                lines.append("\(iso),\(unix),\(lat),\(lon),\(alt),\(spd),\(pwr),\(dmv),\(volt),\(curr),\(soc),\(gear)")
            } else {
                lines.append("\(iso),\(unix),\(lat),\(lon),\(alt),\(spd),\(pwr),\(dmv)")
            }
        }

        return lines.joined(separator: "\n") + "\n"
    }

    public static func makeSummaryCSV(for trip: RecordedTrip) -> String {
        let s = trip.summary
        let header = "session_id,started_iso,ended_iso,distance_km,duration_sec,moving_duration_sec,avg_speed_kmh,moving_avg_speed_kmh,max_speed_kmh,consumed_wh,regen_wh,avg_wh_per_km,elevation_gain_m,elevation_loss_m,start_soc_pct,end_soc_pct,start_voltage_v,end_voltage_v,peak_discharge_a,peak_charge_a,min_front_tire_bar,min_rear_tire_bar,bms_consumed_ah_delta,weather,ambient_temp_c,note"
        let cols: [String] = [
            s.id,
            iso8601UTC(s.startedAt),
            iso8601UTC(s.endedAt),
            fmt(s.distanceKm, digits: 3),
            fmt(s.durationSec, digits: 1),
            s.movingDurationSec.map { fmt($0, digits: 1) } ?? "",
            fmt(s.avgSpeedKmh, digits: 2),
            s.movingAvgSpeedKmh.map { fmt($0, digits: 2) } ?? "",
            fmt(s.maxSpeedKmh, digits: 2),
            fmt(s.consumedWh, digits: 2),
            fmt(s.regenWh, digits: 2),
            s.avgWhPerKm.map { fmt($0, digits: 2) } ?? "",
            s.elevationGainMeters.map { fmt($0, digits: 1) } ?? "",
            s.elevationLossMeters.map { fmt($0, digits: 1) } ?? "",
            s.startSocPercent.map(String.init) ?? "",
            s.endSocPercent.map(String.init) ?? "",
            s.startVoltageV.map { fmt($0, digits: 2) } ?? "",
            s.endVoltageV.map { fmt($0, digits: 2) } ?? "",
            s.peakDischargeCurrentA.map { fmt($0, digits: 1) } ?? "",
            s.peakChargeCurrentA.map { fmt($0, digits: 1) } ?? "",
            s.minFrontTireBar.map { fmt($0, digits: 2) } ?? "",
            s.minRearTireBar.map { fmt($0, digits: 2) } ?? "",
            s.bmsConsumedAhDelta.map { fmt($0, digits: 3) } ?? "",
            (s.weatherText ?? "").replacingOccurrences(of: ",", with: " "),
            s.ambientTempC.map { fmt($0, digits: 1) } ?? "",
            (s.note ?? "").replacingOccurrences(of: ",", with: " ").replacingOccurrences(of: "\n", with: " ")
        ]
        return header + "\n" + cols.joined(separator: ",") + "\n"
    }
}

/// A sequenced wrapper for a `TripTrackPoint` persisted in `track.jsonl`.
/// Preserves all `TripTrackPoint` JSON fields intact under `"point"` while adding a strictly consecutive `"seq"` starting at 1.
public struct SequencedTripTrackPoint: Codable, Equatable, Sendable {
    public let seq: Int
    public let point: TripTrackPoint

    public init(seq: Int, point: TripTrackPoint) {
        self.seq = seq
        self.point = point
    }
}

/// Structured persistence error with clear Chinese user-facing messages.
public enum TripPersistenceError: Error, LocalizedError, Equatable, Sendable {
    case outOfSpace(underlyingMessage: String? = nil)
    case permissionDenied(underlyingMessage: String? = nil)
    case encodingFailed(underlyingMessage: String? = nil)
    case corruptedFile(fileName: String, reason: String)
    case ioFailed(underlyingMessage: String)

    public var userFacingMessage: String {
        switch self {
        case .outOfSpace:
            return "设备存储空间不足，行程暂存于待重试队列，清理空间后可重试保存"
        case .permissionDenied:
            return "存储权限或系统文件保护受限，暂时无法写入行程文件，请解锁设备后重试"
        case .encodingFailed:
            return "行程数据编码失败，已保留原始记录供重试"
        case .corruptedFile(let fileName, _):
            return "检测到损坏的行程文件（\(fileName)），已移入隔离区保留"
        case .ioFailed(let detail):
            if detail.isEmpty {
                return "行程文件写入失败，已保留副本供重试"
            }
            return "行程文件读写失败：\(detail)"
        }
    }

    public var errorDescription: String? { userFacingMessage }

    public static func classify(_ error: Error) -> TripPersistenceError {
        if let already = error as? TripPersistenceError {
            return already
        }
        if error is EncodingError {
            return .encodingFailed(underlyingMessage: error.localizedDescription)
        }
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain {
            switch nsError.code {
            case NSFileWriteOutOfSpaceError:
                return .outOfSpace(underlyingMessage: nsError.localizedDescription)
            case NSFileWriteNoPermissionError, NSFileReadNoPermissionError:
                return .permissionDenied(underlyingMessage: nsError.localizedDescription)
            default:
                break
            }
        }
        if nsError.domain == NSPOSIXErrorDomain {
            switch nsError.code {
            case Int(ENOSPC), Int(EDQUOT):
                return .outOfSpace(underlyingMessage: nsError.localizedDescription)
            case Int(EACCES), Int(EPERM):
                return .permissionDenied(underlyingMessage: nsError.localizedDescription)
            default:
                break
            }
        }
        if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? Error {
            let classified = classify(underlying)
            switch classified {
            case .outOfSpace, .permissionDenied, .encodingFailed:
                return classified
            case .corruptedFile, .ioFailed:
                break
            }
        }
        return .ioFailed(underlyingMessage: nsError.localizedDescription)
    }

    /// Returns `true` strictly when the error represents a missing file/directory (`ENOENT` / Cocoa NoSuchFile).
    /// Real I/O errors such as `EIO`, `EACCES`, or `EPERM` MUST return `false`.
    public static func isFileNotFoundError(_ error: Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain {
            if nsError.code == NSFileReadNoSuchFileError || nsError.code == NSFileNoSuchFileError {
                return true
            }
        }
        if nsError.domain == NSPOSIXErrorDomain && nsError.code == Int(ENOENT) {
            return true
        }
        if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? Error {
            return isFileNotFoundError(underlying)
        }
        return false
    }
}

/// Strict classification of reading & validating a persisted trip/draft artifact.
/// Explicitly separates missing files, transient/hardware I/O failures, and truly corrupted content.
public enum TripFileReadOutcome<T: Sendable>: Sendable {
    case valid(T)
    case notFound
    case corrupted(reason: String)
    case ioFailure(TripPersistenceError)
}

/// Injectable filesystem abstraction for deterministic fault injection and atomic/fsync persistence.
public protocol TripFileSystem: Sendable {
    func createDirectory(at url: URL, fileProtection: Bool) throws
    func writeAtomic(_ data: Data, to url: URL, fileProtection: Bool) throws
    func appendAndSync(_ data: Data, to url: URL, fileProtection: Bool) throws
    func truncateFile(at url: URL, toLength length: UInt64) throws
    func readData(from url: URL) throws -> Data
    func contentsOfDirectory(at url: URL) throws -> [URL]
    func fileExists(at url: URL) -> Bool
    func removeItem(at url: URL) throws
    func moveItem(from src: URL, to dst: URL) throws
}

public struct DefaultTripFileSystem: TripFileSystem {
    public init() {}

    public func createDirectory(at url: URL, fileProtection: Bool) throws {
        var attributes: [FileAttributeKey: Any]? = nil
        #if os(iOS) || os(tvOS) || os(watchOS)
        if fileProtection {
            attributes = [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
        }
        #endif
        try FileManager.default.createDirectory(
            at: url,
            withIntermediateDirectories: true,
            attributes: attributes
        )
        #if os(iOS) || os(tvOS) || os(watchOS)
        if fileProtection {
            try? FileManager.default.setAttributes(
                [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                ofItemAtPath: url.path
            )
        }
        #endif
    }

    public func writeAtomic(_ data: Data, to url: URL, fileProtection: Bool) throws {
        var options: Data.WritingOptions = [.atomic]
        #if os(iOS) || os(tvOS) || os(watchOS)
        if fileProtection {
            options.insert(.completeFileProtectionUntilFirstUserAuthentication)
        }
        #endif
        try data.write(to: url, options: options)
    }

    public func appendAndSync(_ data: Data, to url: URL, fileProtection: Bool) throws {
        let fm = FileManager.default
        if !fm.fileExists(atPath: url.path) {
            var attributes: [FileAttributeKey: Any]? = nil
            #if os(iOS) || os(tvOS) || os(watchOS)
            if fileProtection {
                attributes = [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
            }
            #endif
            guard fm.createFile(atPath: url.path, contents: nil, attributes: attributes) else {
                throw NSError(
                    domain: NSCocoaErrorDomain,
                    code: NSFileWriteNoPermissionError,
                    userInfo: [NSLocalizedDescriptionKey: "Failed to create file at \(url.path)"]
                )
            }
        }
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: data)
        try handle.synchronize()
    }

    public func truncateFile(at url: URL, toLength length: UInt64) throws {
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.truncate(atOffset: length)
        try handle.synchronize()
    }

    public func readData(from url: URL) throws -> Data {
        try Data(contentsOf: url)
    }

    public func contentsOfDirectory(at url: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(
            at: url,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )
    }

    public func fileExists(at url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path)
    }

    public func removeItem(at url: URL) throws {
        try FileManager.default.removeItem(at: url)
    }

    public func moveItem(from src: URL, to dst: URL) throws {
        try FileManager.default.moveItem(at: src, to: dst)
    }
}

/// Diagnostic scan result for formal `trip_*.json` files under `CustomTrips/`.
public struct FormalTripScanResult: Sendable {
    public struct ValidEntry: Sendable {
        public let trip: RecordedTrip
        public let url: URL
    }

    public struct CorruptedEntry: Sendable {
        public let url: URL
        public let sessionIdPrefixHint: String?
        public let reason: String
    }

    public struct IOFailureEntry: Equatable, Sendable {
        public let url: URL
        public let sessionIdPrefixHint: String?
        public let error: TripPersistenceError

        public init(url: URL, sessionIdPrefixHint: String? = nil, error: TripPersistenceError) {
            self.url = url
            self.sessionIdPrefixHint = sessionIdPrefixHint
            self.error = error
        }
    }

    public let validBySessionId: [String: ValidEntry]
    public let corruptedFiles: [CorruptedEntry]
    public let ioFailures: [IOFailureEntry]

    public init(
        validBySessionId: [String: ValidEntry],
        corruptedFiles: [CorruptedEntry],
        ioFailures: [IOFailureEntry] = []
    ) {
        self.validBySessionId = validBySessionId
        self.corruptedFiles = corruptedFiles
        self.ioFailures = ioFailures
    }
}

/// Outcome of an atomic CAS conditional write from folder sync into `TripRecorderStore`.
public enum SyncConditionalWriteOutcome: Equatable, Sendable {
    case written(URL)
    case skippedConcurrentModification
    case skippedLocalFresherOrEqual
    case skippedLocalDeleted
    case skippedLocalCorrupted(reason: String)
}

/// Per-trip JSON file store for the Riding Blackbox (#6).
/// Stores each trip in an isolated file under `Documents/CustomTrips/` to prevent single-file corruption.
public final class TripRecorderStore: @unchecked Sendable {
    public static let shared = TripRecorderStore()
    public static let defaultMinimumDistanceKm: Double = 0.10

    private let lock = NSLock()
    private let storageDirectory: URL
    private let minimumDistanceKm: Double
    private let fileSystem: TripFileSystem
    private var _mutationRevision: UInt64 = 0
    private var _sessionMutationRevision: [String: UInt64] = [:]
    public var onTripSaved: ((RecordedTrip) -> Void)?
    public var onTripDeleted: ((String) -> Void)?

    public init(
        storageDirectory: URL? = nil,
        minimumDistanceKm: Double = TripRecorderStore.defaultMinimumDistanceKm,
        fileSystem: TripFileSystem = DefaultTripFileSystem()
    ) {
        if let dir = storageDirectory {
            self.storageDirectory = dir
        } else {
            let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            self.storageDirectory = docs.appendingPathComponent("CustomTrips", isDirectory: true)
        }
        self.minimumDistanceKm = max(0.0, minimumDistanceKm)
        self.fileSystem = fileSystem
    }

    public var directoryURL: URL { storageDirectory }
    public var quarantineDirectoryURL: URL {
        storageDirectory.appendingPathComponent("Quarantine", isDirectory: true)
    }
    public var underlyingFileSystem: TripFileSystem { fileSystem }

    /// Monotonic global mutation revision incremented atomically on every local save, updateNote, or delete.
    public var currentMutationRevision: UInt64 {
        lock.withLock { _mutationRevision }
    }

    /// Monotonic mutation revision for a specific `sessionId` (0 if never mutated in this store instance).
    public func sessionMutationRevision(for sessionId: String) -> UInt64 {
        lock.withLock { _sessionMutationRevision[sessionId] ?? 0 }
    }

    /// Strict validation of a trip summary's identity, timestamps, and numeric integrity.
    public static func isValidSummary(_ summary: CustomTripArchiveSummary) -> Bool {
        guard !summary.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        guard summary.startedAt.isFinite, summary.startedAt > 0 else { return false }
        guard summary.endedAt.isFinite, summary.endedAt >= summary.startedAt else { return false }
        guard summary.distanceKm.isFinite, summary.distanceKm >= 0 else { return false }
        guard summary.durationSec.isFinite, summary.durationSec >= 0 else { return false }
        guard summary.maxSpeedKmh.isFinite, summary.maxSpeedKmh >= 0 else { return false }
        guard summary.avgSpeedKmh.isFinite, summary.avgSpeedKmh >= 0 else { return false }
        guard summary.peakPowerWatts.isFinite, summary.peakPowerWatts >= 0 else { return false }
        guard summary.peakRegenWatts.isFinite, summary.peakRegenWatts >= 0 else { return false }
        guard summary.consumedWh.isFinite, summary.consumedWh >= 0 else { return false }
        guard summary.regenWh.isFinite, summary.regenWh >= 0 else { return false }
        if let avgWh = summary.avgWhPerKm {
            guard avgWh.isFinite, avgWh >= 0 else { return false }
        }
        if let t = summary.maxCellTempC, !t.isFinite { return false }
        if let t = summary.maxMosTempC, !t.isFinite { return false }
        return true
    }

    /// Strict validation of a decoded `RecordedTrip` (optionally enforcing `summary.id == expectedSessionId`).
    public static func isValidRecordedTrip(_ trip: RecordedTrip, expectedSessionId: String? = nil) -> Bool {
        guard trip.schemaVersion >= 1 else { return false }
        guard isValidSummary(trip.summary) else { return false }
        if let expectedSessionId, trip.summary.id != expectedSessionId {
            return false
        }
        for pt in trip.trackPoints {
            guard pt.timestamp.isFinite,
                  pt.latitude.isFinite,
                  pt.longitude.isFinite,
                  pt.altitudeMeters.isFinite,
                  pt.speedKmh.isFinite else {
                return false
            }
            if let p = pt.powerWatts, !p.isFinite { return false }
        }
        return true
    }

    /// Decodes either a Stage 2 `RecordedTrip` JSON or a legacy Stage 1 summary-only JSON without mutating files.
    public static func decodeValidTrip(from data: Data, expectedSessionId: String? = nil) -> RecordedTrip? {
        let decoder = JSONDecoder()
        if let full = try? decoder.decode(RecordedTrip.self, from: data),
           isValidRecordedTrip(full, expectedSessionId: expectedSessionId) {
            return full
        }
        if let legacySummary = try? decoder.decode(CustomTripArchiveSummary.self, from: data) {
            let upgraded = RecordedTrip(summary: legacySummary, trackPoints: [])
            if isValidRecordedTrip(upgraded, expectedSessionId: expectedSessionId) {
                return upgraded
            }
        }
        return nil
    }

    /// Persists a `RecordedTrip` atomically. Returns `nil` if shorter than `minimumDistanceKm` (short moves discarded).
    @discardableResult
    public func save(
        _ trip: RecordedTrip,
        bypassMinimumDistance: Bool = false,
        notifySyncHooks: Bool = true
    ) throws -> URL? {
        guard bypassMinimumDistance || trip.summary.distanceKm >= minimumDistanceKm else {
            return nil
        }
        let savedURL: URL = try lock.withLock {
            try saveLocked(trip)
        }
        if notifySyncHooks {
            onTripSaved?(trip)
        }
        return savedURL
    }

    private func saveLocked(_ trip: RecordedTrip) throws -> URL {
        do {
            try fileSystem.createDirectory(at: storageDirectory, fileProtection: true)
            let fileURL = fileURLForTripLocked(trip.summary)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(trip)
            try fileSystem.writeAtomic(data, to: fileURL, fileProtection: true)
            _mutationRevision &+= 1
            _sessionMutationRevision[trip.id] = _mutationRevision
            return fileURL
        } catch {
            throw TripPersistenceError.classify(error)
        }
    }

    /// Atomic CAS conditional write used by `TripFolderSyncEngine` when pulling/updating a remote trip locally.
    /// Executes completely inside `lock` (never holding `lock` across remote I/O), re-verifying:
    /// 1. `sessionMutationRevision(for: remoteTrip.id)` has not advanced since the scan snapshot;
    /// 2. No local pending/confirmed deletion was recorded concurrently;
    /// 3. Current on-disk formal record is neither corrupted, unreadable (`ioFailure`), nor fresher/equal.
    public func saveFromSyncIfUnchanged(
        _ remoteTrip: RecordedTrip,
        expectedSessionRevision: UInt64,
        shouldRejectForLocalDeletion: ((String) -> Bool)? = nil,
        isRemoteStrictlyNewer: (_ remote: RecordedTrip, _ local: RecordedTrip) -> Bool
    ) throws -> SyncConditionalWriteOutcome {
        try lock.withLock {
            let currentSessionRev = _sessionMutationRevision[remoteTrip.id] ?? 0
            if currentSessionRev != expectedSessionRevision {
                return .skippedConcurrentModification
            }
            if shouldRejectForLocalDeletion?(remoteTrip.id) == true {
                return .skippedLocalDeleted
            }
            switch findValidFormalTripLocked(sessionId: remoteTrip.id) {
            case .ioFailure(let err):
                throw err
            case .corrupted(let reason):
                return .skippedLocalCorrupted(reason: reason)
            case .valid(let currentLocal):
                if !isRemoteStrictlyNewer(remoteTrip, currentLocal) {
                    return .skippedLocalFresherOrEqual
                }
            case .notFound:
                break
            }
            let url = try saveLocked(remoteTrip)
            return .written(url)
        }
    }

    /// Atomic CAS conditional deletion used by `TripFolderSyncEngine` when enforcing a remote tombstone locally.
    /// Returns `true` if deleted, `false` if skipped due to concurrent local mutation since scan.
    public func deleteFromSyncIfUnchanged(
        tripId: String,
        expectedSessionRevision: UInt64
    ) throws -> Bool {
        try lock.withLock {
            let currentSessionRev = _sessionMutationRevision[tripId] ?? 0
            if currentSessionRev != expectedSessionRevision {
                return false
            }
            try deleteLocked(tripId: tripId)
            return true
        }
    }

    /// Scans all top-level `.json` trip files in `storageDirectory`, strictly separating:
    /// - valid decoded trips,
    /// - corrupted files (bytes read successfully, JSON decode or field validation failed),
    /// - I/O read failures (e.g. `EIO` / `EACCES`, which MUST NOT be quarantined or treated as corrupted).
    /// Does NOT mutate or delete any files.
    /// Atomically scans all formal `.json` trip files along with the store's global & per-session mutation revisions.
    public func scanFormalTripFilesWithRevision() -> (
        scan: FormalTripScanResult,
        revision: UInt64,
        sessionRevisions: [String: UInt64]
    ) {
        lock.withLock {
            (scanFormalTripFilesLocked(), _mutationRevision, _sessionMutationRevision)
        }
    }

    public func scanFormalTripFiles() -> FormalTripScanResult {
        lock.withLock {
            scanFormalTripFilesLocked()
        }
    }

    private func scanFormalTripFilesLocked() -> FormalTripScanResult {
            let urls: [URL]
            do {
                urls = try fileSystem.contentsOfDirectory(at: storageDirectory)
            } catch {
                if TripPersistenceError.isFileNotFoundError(error) {
                    return FormalTripScanResult(validBySessionId: [:], corruptedFiles: [], ioFailures: [])
                }
                let classified = TripPersistenceError.classify(error)
                CustomDiagnosticLogStore.shared.log(
                    level: .error,
                    module: .tripIO,
                    event: "formal_scan_dir_failed",
                    message: "Failed to list trip storage directory: \(classified.userFacingMessage)",
                    kv: ["error": error.localizedDescription]
                )
                return FormalTripScanResult(
                    validBySessionId: [:],
                    corruptedFiles: [],
                    ioFailures: [
                        FormalTripScanResult.IOFailureEntry(
                            url: storageDirectory,
                            error: classified
                        )
                    ]
                )
            }
            var validMap: [String: FormalTripScanResult.ValidEntry] = [:]
            var corrupted: [FormalTripScanResult.CorruptedEntry] = []
            var ioFailures: [FormalTripScanResult.IOFailureEntry] = []
            for url in urls where url.pathExtension.lowercased() == "json" {
                let data: Data
                do {
                    data = try fileSystem.readData(from: url)
                } catch {
                    if TripPersistenceError.isFileNotFoundError(error) {
                        continue
                    }
                    ioFailures.append(
                        FormalTripScanResult.IOFailureEntry(
                            url: url,
                            sessionIdPrefixHint: Self.extractSessionIdPrefixHint(from: url),
                            error: TripPersistenceError.classify(error)
                        )
                    )
                    continue
                }
                if let trip = Self.decodeValidTrip(from: data) {
                    if let existing = validMap[trip.id] {
                        if trip.trackPoints.count > existing.trip.trackPoints.count
                            || (trip.trackPoints.count == existing.trip.trackPoints.count
                                && trip.summary.endedAt > existing.trip.summary.endedAt) {
                            validMap[trip.id] = FormalTripScanResult.ValidEntry(trip: trip, url: url)
                        }
                    } else {
                        validMap[trip.id] = FormalTripScanResult.ValidEntry(trip: trip, url: url)
                    }
                } else {
                    corrupted.append(
                        FormalTripScanResult.CorruptedEntry(
                            url: url,
                            sessionIdPrefixHint: Self.extractSessionIdPrefixHint(from: url),
                            reason: "JSON 解码失败或核心字段校验不通过"
                        )
                    )
                }
            }
            return FormalTripScanResult(
                validBySessionId: validMap,
                corruptedFiles: corrupted,
                ioFailures: ioFailures
            )
    }

    /// Lightweight header-only envelope to check `summary.id` without decoding potentially huge `trackPoints`.
    private struct TripSummaryHeaderEnvelope: Decodable {
        let schemaVersion: Int?
        let summary: CustomTripArchiveSummary
    }

    private static func decodeSummaryHeader(from data: Data) -> CustomTripArchiveSummary? {
        let decoder = JSONDecoder()
        if let env = try? decoder.decode(TripSummaryHeaderEnvelope.self, from: data) {
            if let v = env.schemaVersion, v < 1 { return nil }
            return env.summary
        }
        if let legacy = try? decoder.decode(CustomTripArchiveSummary.self, from: data) {
            return legacy
        }
        return nil
    }

    /// Disk-backed full `sessionId` lookup for idempotent archiving & high-priority arbitration.
    /// - Filters standard `trip_<ts>_<prefix8>.json` files by filename first so unrelated historical trips
    ///   are NEVER opened or decoded (and their I/O errors never block new trips).
    /// - Still checks non-standard legacy `.json` filenames via lightweight summary-header decode for compatibility.
    /// - Only performs full `RecordedTrip` decoding when `summary.id == sessionId` matches.
    public func findValidFormalTrip(sessionId: String) -> TripFileReadOutcome<RecordedTrip> {
        lock.withLock {
            findValidFormalTripLocked(sessionId: sessionId)
        }
    }

    private func findValidFormalTripLocked(sessionId: String) -> TripFileReadOutcome<RecordedTrip> {
            let urls: [URL]
            do {
                urls = try fileSystem.contentsOfDirectory(at: storageDirectory)
            } catch {
                if TripPersistenceError.isFileNotFoundError(error) {
                    return .notFound
                }
                return .ioFailure(TripPersistenceError.classify(error))
            }

            let targetPrefix = String(sessionId.prefix(8))
            var directCandidates: [URL] = []
            var legacyNonStandardCandidates: [URL] = []

            for url in urls where url.pathExtension.lowercased() == "json" {
                let fileName = url.lastPathComponent
                if let prefixHint = Self.extractStandardSessionIdPrefix(from: url) {
                    // Standard named file: only inspect if prefix matches target sessionId (or filename embeds full id).
                    if prefixHint == targetPrefix || fileName.contains(sessionId) {
                        directCandidates.append(url)
                    }
                    // Otherwise skip completely: zero disk I/O, zero JSON decode, zero cross-session EIO blocking.
                } else {
                    // Legacy / non-standard filename: keep compatible via lightweight summary header check.
                    legacyNonStandardCandidates.append(url)
                }
            }

            var bestMatch: RecordedTrip? = nil
            var candidateIOFailure: TripPersistenceError? = nil
            var directCorruptedReason: String? = nil

            let orderedCandidates: [(URL, Bool)] = directCandidates.map { ($0, true) }
                + legacyNonStandardCandidates.map { ($0, false) }

            for (url, isDirectCandidate) in orderedCandidates {
                let data: Data
                do {
                    data = try fileSystem.readData(from: url)
                } catch {
                    if TripPersistenceError.isFileNotFoundError(error) {
                        continue
                    }
                    // Record I/O failure for target/ambiguous candidate; never treat as notFound or corrupted.
                    if candidateIOFailure == nil {
                        candidateIOFailure = TripPersistenceError.classify(error)
                    }
                    continue
                }

                // Step 1: Lightweight summary header check (avoids decoding huge trackPoints for non-matching files).
                if let headerSummary = Self.decodeSummaryHeader(from: data) {
                    if headerSummary.id != sessionId {
                        continue // Prefix collision or unrelated legacy file -> skip full decode.
                    }
                    // Full decode & integrity validation only for exact full `sessionId` match.
                    if let fullTrip = Self.decodeValidTrip(from: data, expectedSessionId: sessionId) {
                        if let existing = bestMatch {
                            if fullTrip.trackPoints.count > existing.trackPoints.count
                                || (fullTrip.trackPoints.count == existing.trackPoints.count
                                    && fullTrip.summary.endedAt > existing.summary.endedAt) {
                                bestMatch = fullTrip
                            }
                        } else {
                            bestMatch = fullTrip
                        }
                    } else if isDirectCandidate && directCorruptedReason == nil {
                        directCorruptedReason = "正式行程文件（\(url.lastPathComponent)）完整校验失败"
                    }
                } else if isDirectCandidate && directCorruptedReason == nil {
                    directCorruptedReason = "正式行程文件（\(url.lastPathComponent)）JSON 解码失败"
                }
            }

            if let bestMatch {
                return .valid(bestMatch)
            }
            if let candidateIOFailure {
                return .ioFailure(candidateIOFailure)
            }
            if let directCorruptedReason {
                return .corrupted(reason: directCorruptedReason)
            }
            return .notFound
    }

    /// Moves a corrupted file (or directory) into `CustomTrips/Quarantine/` with a timestamped suffix,
    /// preserving the original filename and never silently destroying evidence.
    @discardableResult
    public func quarantineItem(at url: URL, now: TimeInterval = Date().timeIntervalSince1970) -> URL? {
        lock.withLock {
            guard fileSystem.fileExists(at: url) else { return nil }
            do {
                try fileSystem.createDirectory(at: quarantineDirectoryURL, fileProtection: true)
                let stamp = Int64(now.rounded())
                let suffix = String(UUID().uuidString.prefix(6))
                let dstName = "\(url.lastPathComponent).quarantine_\(stamp)_\(suffix)"
                let dstURL = quarantineDirectoryURL.appendingPathComponent(dstName)
                try fileSystem.moveItem(from: url, to: dstURL)
                CustomDiagnosticLogStore.shared.log(
                    level: .warn,
                    module: .tripIO,
                    event: "corrupted_trip_quarantined",
                    message: "Quarantined corrupted trip file \(url.lastPathComponent)",
                    kv: ["file": url.lastPathComponent, "quarantine": dstName]
                )
                return dstURL
            } catch {
                CustomDiagnosticLogStore.shared.log(
                    level: .error,
                    module: .tripIO,
                    event: "quarantine_move_failed",
                    message: "Failed to quarantine corrupted trip file \(url.lastPathComponent): \(error.localizedDescription)",
                    kv: ["file": url.lastPathComponent, "error": error.localizedDescription]
                )
                return nil
            }
        }
    }

    /// Loads all valid recorded trips sorted newest-first.
    /// Gracefully upgrades legacy Stage-1 summary-only JSON files (`trackPoints = []`) and skips corrupted files
    /// without rewriting legacy files.
    public func loadAll() -> [RecordedTrip] {
        let scan = scanFormalTripFiles()
        return scan.validBySessionId.values
            .map(\.trip)
            .sorted { $0.summary.startedAt > $1.summary.startedAt }
    }

    /// Deletes the trip matching `tripId` from disk. Throws `TripPersistenceError` on failure.
    /// Reuses prefix-filtered lookup and strict I/O error classification so unreadable target files
    /// (`EIO` / `EACCES`) NEVER silently succeed.
    public func delete(tripId: String, notifySyncHooks: Bool = true) throws {
        try lock.withLock {
            try deleteLocked(tripId: tripId)
        }
        if notifySyncHooks {
            onTripDeleted?(tripId)
        }
    }

    private func deleteLocked(tripId: String) throws {
            let urls: [URL]
            do {
                urls = try fileSystem.contentsOfDirectory(at: storageDirectory)
            } catch {
                if TripPersistenceError.isFileNotFoundError(error) {
                    return
                }
                throw TripPersistenceError.classify(error)
            }

            let targetPrefix = String(tripId.prefix(8))
            var directCandidates: [URL] = []
            var legacyNonStandardCandidates: [URL] = []

            for url in urls where url.pathExtension.lowercased() == "json" {
                let fileName = url.lastPathComponent
                if let prefixHint = Self.extractStandardSessionIdPrefix(from: url) {
                    if prefixHint == targetPrefix || fileName.contains(tripId) {
                        directCandidates.append(url)
                    }
                } else {
                    legacyNonStandardCandidates.append(url)
                }
            }

            let orderedCandidates: [(URL, Bool)] = directCandidates.map { ($0, true) }
                + legacyNonStandardCandidates.map { ($0, false) }

            var candidateIOFailure: TripPersistenceError? = nil
            var deletedCount = 0

            for (url, _) in orderedCandidates {
                let data: Data
                do {
                    data = try fileSystem.readData(from: url)
                } catch {
                    if TripPersistenceError.isFileNotFoundError(error) {
                        continue
                    }
                    if candidateIOFailure == nil {
                        candidateIOFailure = TripPersistenceError.classify(error)
                    }
                    continue
                }

                let matchesTarget: Bool
                if let headerSummary = Self.decodeSummaryHeader(from: data) {
                    matchesTarget = (headerSummary.id == tripId)
                } else if let decoded = Self.decodeValidTrip(from: data) {
                    matchesTarget = (decoded.id == tripId)
                } else {
                    matchesTarget = false
                }

                if matchesTarget {
                    do {
                        try fileSystem.removeItem(at: url)
                        deletedCount += 1
                    } catch {
                        if !TripPersistenceError.isFileNotFoundError(error) {
                            throw TripPersistenceError.classify(error)
                        }
                    }
                }
            }

            if let candidateIOFailure {
                throw candidateIOFailure
            }
            _mutationRevision &+= 1
            _sessionMutationRevision[tripId] = _mutationRevision
            _ = deletedCount
    }

    /// Updates a stored trip's user note and `updatedAt` timestamp atomically (read-modify-write under a single lock).
    @discardableResult
    public func updateNote(
        tripId: String,
        note: String?,
        updatedAt: TimeInterval = Date().timeIntervalSince1970,
        notifySyncHooks: Bool = true
    ) throws -> RecordedTrip? {
        let updated: RecordedTrip? = try lock.withLock {
            switch findValidFormalTripLocked(sessionId: tripId) {
            case .valid(let existing):
                let next = existing.updatingNote(note, at: updatedAt)
                _ = try saveLocked(next)
                return next
            case .notFound:
                return nil
            case .corrupted(let reason):
                throw TripPersistenceError.corruptedFile(fileName: tripId, reason: reason)
            case .ioFailure(let err):
                throw err
            }
        }
        if let updated, notifySyncHooks {
            onTripSaved?(updated)
        }
        return updated
    }

    /// Deletes all stored trips. Throws `TripPersistenceError` on failure.
    public func deleteAll() throws {
        try lock.withLock {
            do {
                guard fileSystem.fileExists(at: storageDirectory) else { return }
                let urls = try fileSystem.contentsOfDirectory(at: storageDirectory)
                for url in urls where url.pathExtension.lowercased() == "json" {
                    try fileSystem.removeItem(at: url)
                }
                _mutationRevision &+= 1
                for key in _sessionMutationRevision.keys {
                    _sessionMutationRevision[key] = _mutationRevision
                }
            } catch {
                throw TripPersistenceError.classify(error)
            }
        }
    }

    /// Writes a GPX 1.1 file to a temporary export directory and returns its URL for Share Sheet.
    public func exportGPXFile(for trip: RecordedTrip, in directory: URL? = nil) throws -> URL {
        do {
            let dir = directory ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
                .appendingPathComponent("NinebotDashExports", isDirectory: true)
            try fileSystem.createDirectory(at: dir, fileProtection: false)
            let fileURL = dir.appendingPathComponent(TripExportFormatter.suggestedFileName(for: trip, ext: "gpx"))
            let content = TripExportFormatter.makeGPX(for: trip)
            try fileSystem.writeAtomic(Data(content.utf8), to: fileURL, fileProtection: false)
            return fileURL
        } catch {
            throw TripPersistenceError.classify(error)
        }
    }

    /// Writes a CSV file to a temporary export directory and returns its URL for Share Sheet.
    public func exportCSVFile(for trip: RecordedTrip, in directory: URL? = nil) throws -> URL {
        do {
            let dir = directory ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
                .appendingPathComponent("NinebotDashExports", isDirectory: true)
            try fileSystem.createDirectory(at: dir, fileProtection: false)
            let fileURL = dir.appendingPathComponent(TripExportFormatter.suggestedFileName(for: trip, ext: "csv"))
            let content = TripExportFormatter.makeCSV(for: trip)
            try fileSystem.writeAtomic(Data(content.utf8), to: fileURL, fileProtection: false)
            return fileURL
        } catch {
            throw TripPersistenceError.classify(error)
        }
    }

    public func fileURLForTrip(_ summary: CustomTripArchiveSummary) -> URL {
        lock.withLock { fileURLForTripLocked(summary) }
    }

    private func fileURLForTripLocked(_ summary: CustomTripArchiveSummary) -> URL {
        let prefix = String(summary.id.prefix(8))
        return storageDirectory.appendingPathComponent("trip_\(Int(summary.startedAt))_\(prefix).json")
    }

    private static func extractSessionIdPrefixHint(from url: URL) -> String? {
        extractStandardSessionIdPrefix(from: url)
    }

    /// Returns the `<prefix>` component only when the filename strictly matches standard
    /// `trip_<digits>_<prefix>.json` naming. Returns `nil` for legacy/non-standard `.json` files.
    public static func extractStandardSessionIdPrefix(from url: URL) -> String? {
        let base = url.deletingPathExtension().lastPathComponent
        let parts = base.split(separator: "_", omittingEmptySubsequences: false)
        guard parts.count == 3,
              parts[0] == "trip",
              !parts[1].isEmpty,
              parts[1].allSatisfy(\.isNumber),
              !parts[2].isEmpty else {
            return nil
        }
        return String(parts[2])
    }
}
