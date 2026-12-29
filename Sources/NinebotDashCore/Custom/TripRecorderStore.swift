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
    /// Unix seconds of the source frame. Cached points share a timestamp; legacy points have none.
    public let cellDeltaSampleTimestamp: TimeInterval?
    public let voltageV: Double?
    public let currentA: Double?
    public let socPercent: Int?
    public let gearRaw: Int?
    /// Optional WGS-84 horizontal accuracy in meters captured from live GNSS fixes (Schema v2+, nil when unavailable).
    public let horizontalAccuracyMeters: Double?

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

    public var hasValidHorizontalAccuracy: Bool {
        guard let acc = horizontalAccuracyMeters else { return false }
        return acc.isFinite && acc >= 0.0
    }

    public init(
        timestamp: TimeInterval,
        latitude: Double,
        longitude: Double,
        altitudeMeters: Double = 0,
        speedKmh: Double,
        powerWatts: Double? = nil,
        cellDeltaMv: Int? = nil,
        cellDeltaSampleTimestamp: TimeInterval? = nil,
        voltageV: Double? = nil,
        currentA: Double? = nil,
        socPercent: Int? = nil,
        gearRaw: Int? = nil,
        horizontalAccuracyMeters: Double? = nil
    ) {
        self.timestamp = timestamp
        self.latitude = latitude
        self.longitude = longitude
        self.altitudeMeters = altitudeMeters
        self.speedKmh = speedKmh
        self.powerWatts = powerWatts
        self.cellDeltaMv = cellDeltaMv
        self.cellDeltaSampleTimestamp = cellDeltaSampleTimestamp
        self.voltageV = voltageV
        self.currentA = currentA
        self.socPercent = socPercent
        self.gearRaw = gearRaw
        if let acc = horizontalAccuracyMeters, acc.isFinite, acc >= 0.0 {
            self.horizontalAccuracyMeters = acc
        } else {
            self.horizontalAccuracyMeters = nil
        }
    }
}

/// Explicit trajectory segment descriptor preserved across trip merge & split operations.
/// Prevents cross-segment distance integration, interpolation, or false map polylines even when
/// two segments have a short time gap.
public struct TripSegmentDescriptor: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let sourceTripId: String?
    public let startedAt: TimeInterval
    public let endedAt: TimeInterval
    public let pointStartIndex: Int
    public let pointCount: Int
    public let distanceKm: Double
    public let movingDurationSec: TimeInterval
    public let stopGapBeforeSec: TimeInterval?

    public init(
        id: String = UUID().uuidString,
        sourceTripId: String? = nil,
        startedAt: TimeInterval,
        endedAt: TimeInterval,
        pointStartIndex: Int,
        pointCount: Int,
        distanceKm: Double,
        movingDurationSec: TimeInterval,
        stopGapBeforeSec: TimeInterval? = nil
    ) {
        self.id = id
        self.sourceTripId = sourceTripId
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.pointStartIndex = pointStartIndex
        self.pointCount = pointCount
        self.distanceKm = distanceKm
        self.movingDurationSec = movingDurationSec
        self.stopGapBeforeSec = stopGapBeforeSec
    }

    public static func buildFromSegmentIds(
        points: [TripTrackPoint],
        segmentIds: [Int]
    ) -> [TripSegmentDescriptor]? {
        guard !points.isEmpty, points.count == segmentIds.count else { return nil }
        var runs: [(start: Int, count: Int)] = []
        var runStart = 0
        for i in 1..<points.count {
            if segmentIds[i] != segmentIds[i - 1] {
                runs.append((runStart, i - runStart))
                runStart = i
            }
        }
        runs.append((runStart, points.count - runStart))
        guard runs.count > 1 else { return nil }

        var out: [TripSegmentDescriptor] = []
        out.reserveCapacity(runs.count)
        var prevEndTs: TimeInterval? = nil
        for (idx, run) in runs.enumerated() {
            let slice = points[run.start..<(run.start + run.count)]
            let segStartTs = slice.first?.timestamp ?? 0
            let segEndTs = max(segStartTs, slice.last?.timestamp ?? segStartTs)
            var distM = 0.0
            var movingSec = 0.0
            if run.count > 1 {
                for j in (run.start + 1)..<(run.start + run.count) {
                    let a = points[j - 1]
                    let b = points[j]
                    let d = TripGeoMath.haversineMeters(lat1: a.latitude, lon1: a.longitude, lat2: b.latitude, lon2: b.longitude)
                    if d.isFinite && d < 5000.0 { distM += d }
                    let dt = b.timestamp - a.timestamp
                    if dt.isFinite && dt > 0 && dt <= 60.0 && (b.validSpeedKmh ?? 0.0) >= 2.0 {
                        movingSec += dt
                    }
                }
            }
            let gap = prevEndTs.map { max(0.0, segStartTs - $0) }
            out.append(
                TripSegmentDescriptor(
                    id: "seg-\(idx + 1)",
                    sourceTripId: nil,
                    startedAt: segStartTs,
                    endedAt: segEndTs,
                    pointStartIndex: run.start,
                    pointCount: run.count,
                    distanceKm: distM / 1000.0,
                    movingDurationSec: movingSec,
                    stopGapBeforeSec: gap
                )
            )
            prevEndTs = segEndTs
        }
        return out
    }
}

public enum TripEditKind: String, Codable, Equatable, Sendable {
    case merged
    case splitPart
    case restoredOriginal
}

/// Optional provenance metadata attached to edited trips (omitted on unedited trips for full backward compatibility).
public struct TripEditLineage: Codable, Equatable, Sendable {
    public let editId: String
    public let kind: TripEditKind
    public let editedAt: TimeInterval
    public let sourceTripIds: [String]
    public let siblingResultIds: [String]
    public let splitTimestamp: TimeInterval?
    public let partIndex: Int?
    /// When an original trip is restored via undo using a fresh UUID (to stay immune to remote cloud tombstones),
    /// records the original trip ID it was restored from.
    public let restoredFromTripId: String?

    public init(
        editId: String,
        kind: TripEditKind,
        editedAt: TimeInterval,
        sourceTripIds: [String],
        siblingResultIds: [String],
        splitTimestamp: TimeInterval? = nil,
        partIndex: Int? = nil,
        restoredFromTripId: String? = nil
    ) {
        self.editId = editId
        self.kind = kind
        self.editedAt = editedAt
        self.sourceTripIds = sourceTripIds
        self.siblingResultIds = siblingResultIds
        self.splitTimestamp = splitTimestamp
        self.partIndex = partIndex
        self.restoredFromTripId = restoredFromTripId
    }
}

/// Complete persisted ride record (summary + downsampled trajectory).
public struct RecordedTrip: Codable, Equatable, Sendable, Identifiable {
    public static let currentSchemaVersion = 2

    public let schemaVersion: Int
    public let summary: CustomTripArchiveSummary
    public let trackPoints: [TripTrackPoint]
    /// Optional explicit segment boundaries (populated for merged/split trips; nil for standard single-session trips).
    public let segments: [TripSegmentDescriptor]?
    /// Optional edit lineage for undo & provenance display (nil for unedited trips).
    public let editLineage: TripEditLineage?

    public var id: String { summary.id }

    public init(
        schemaVersion: Int = RecordedTrip.currentSchemaVersion,
        summary: CustomTripArchiveSummary,
        trackPoints: [TripTrackPoint],
        segments: [TripSegmentDescriptor]? = nil,
        editLineage: TripEditLineage? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.summary = summary
        self.trackPoints = trackPoints
        self.segments = segments
        self.editLineage = editLineage
    }

    public func segmentedTrackPoints() -> [[TripTrackPoint]] {
        guard let segs = segments, !segs.isEmpty else { return [trackPoints] }
        var out: [[TripTrackPoint]] = []
        out.reserveCapacity(segs.count)
        let total = trackPoints.count
        for seg in segs {
            let start = seg.pointStartIndex
            let count = seg.pointCount
            if start >= 0 && count > 0 && start <= total && count <= total - start {
                out.append(Array(trackPoints[start..<(start + count)]))
            }
        }
        return out.isEmpty ? [trackPoints] : out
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
            trackPoints: trackPoints,
            segments: segments,
            editLineage: editLineage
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
        let segments = trip.segmentedTrackPoints().flatMap { seg in
            TripGeoMath.splitIntoValidCoordinateSegments(seg)
        }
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

    // MARK: - Fail-Closed Privacy-Masked Exports

    /// Fail-closed masked GPX 1.1 export.
    /// - Refuses to fall back to unmasked export if `storageState` is not `.healthy`.
    /// - Emits disconnected `<trkseg>` blocks for each visible segment (never bridging across hidden regions).
    /// - Uses visible-segment start timestamp in `<metadata>` and never includes privacy zone names/coordinates.
    public static func exportMaskedGPXResult(
        trip: RecordedTrip,
        policy: PrivacyMaskingPolicy,
        storageState: PrivacyZoneStorageState = .healthy,
        title: String? = nil
    ) -> Result<String, PrivacyMaskedExportError> {
        guard storageState.isHealthy else {
            return .failure(.storageUnavailable(storageState))
        }
        let validSegments = TripGeoMath.splitIntoValidCoordinateSegments(trip.trackPoints)
        guard validSegments.reduce(0, { $0 + $1.count }) >= 2 else {
            return .failure(.noValidTrackPoints)
        }
        let masked = RideSharePrivacyHelper.maskedTrackSegments(from: trip.trackPoints, policy: policy)
        guard !masked.isEntireRouteHidden, !masked.segments.isEmpty else {
            return .failure(.entireRouteHidden)
        }

        let name = xmlEscape(title ?? "九号骑行记录（已脱敏） \(fmt(trip.summary.distanceKm, digits: 2)) km")
        let avgWhText = trip.summary.avgWhPerKm.map { "\(fmt($0, digits: 1)) Wh/km" } ?? "--"
        let desc = xmlEscape(
            "里程 \(fmt(trip.summary.distanceKm, digits: 2)) km · 均速 \(fmt(trip.summary.avgSpeedKmh, digits: 1)) km/h · 极速 \(fmt(trip.summary.maxSpeedKmh, digits: 1)) km/h · 能耗 \(avgWhText)"
        )
        let metaTime = masked.visibleStartTimestamp ?? trip.summary.startedAt

        var lines: [String] = []
        lines.reserveCapacity(masked.visiblePointCount * 8 + 20)
        lines.append("<?xml version=\"1.0\" encoding=\"UTF-8\"?>")
        lines.append("<gpx version=\"1.1\" creator=\"NinebotDash9hao\" xmlns=\"http://www.topografix.com/GPX/1/1\" xmlns:nd=\"https://github.com/qbqb14159/NinebotDash9hao/gpx/1\">")
        lines.append("  <metadata>")
        lines.append("    <name>\(name)</name>")
        lines.append("    <desc>\(desc)</desc>")
        lines.append("    <time>\(iso8601UTC(metaTime))</time>")
        lines.append("    <extensions>")
        lines.append("      <nd:privacy_masked>true</nd:privacy_masked>")
        lines.append("      <nd:visible_segments>\(masked.segments.count)</nd:visible_segments>")
        lines.append("    </extensions>")
        lines.append("  </metadata>")
        lines.append("  <trk>")
        lines.append("    <name>\(name)</name>")
        for segment in masked.segments {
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
        lines.append("  </trk>")
        lines.append("</gpx>")
        return .success(lines.joined(separator: "\n") + "\n")
    }

    public static func exportMaskedGPXResult(
        trip: RecordedTrip,
        privacyZoneStore: PrivacyZoneStore,
        maskStartEndRegion: Bool = true,
        startEndRadiusMeters: Double = 300.0,
        title: String? = nil
    ) -> Result<String, PrivacyMaskedExportError> {
        let state = privacyZoneStore.storageState
        guard state.isHealthy else {
            return .failure(.storageUnavailable(state))
        }
        let policy = PrivacyMaskingPolicy(
            maskStartEndRegion: maskStartEndRegion,
            startEndRadiusMeters: startEndRadiusMeters,
            customZones: privacyZoneStore.enabledZones()
        )
        return exportMaskedGPXResult(trip: trip, policy: policy, storageState: state, title: title)
    }

    /// Fail-closed masked CSV export with explicit `segment_index` column and only visible points.
    public static func exportMaskedCSVResult(
        trip: RecordedTrip,
        policy: PrivacyMaskingPolicy,
        storageState: PrivacyZoneStorageState = .healthy,
        includeExtendedV2Columns: Bool = false
    ) -> Result<String, PrivacyMaskedExportError> {
        guard storageState.isHealthy else {
            return .failure(.storageUnavailable(storageState))
        }
        let validSegments = TripGeoMath.splitIntoValidCoordinateSegments(trip.trackPoints)
        guard validSegments.reduce(0, { $0 + $1.count }) >= 2 else {
            return .failure(.noValidTrackPoints)
        }
        let masked = RideSharePrivacyHelper.maskedTrackSegments(from: trip.trackPoints, policy: policy)
        guard !masked.isEntireRouteHidden, !masked.segments.isEmpty else {
            return .failure(.entireRouteHidden)
        }

        var lines: [String] = []
        lines.reserveCapacity(masked.visiblePointCount + 1)
        if includeExtendedV2Columns {
            lines.append("segment_index,timestamp_iso,timestamp_unix,latitude,longitude,altitude_m,speed_kmh,power_w,cell_delta_mv,voltage_v,current_a,soc_pct,gear_raw")
        } else {
            lines.append("segment_index,timestamp_iso,timestamp_unix,latitude,longitude,altitude_m,speed_kmh,power_w,cell_delta_mv")
        }

        for (segIdx, segment) in masked.segments.enumerated() {
            for pt in segment {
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
                    lines.append("\(segIdx),\(iso),\(unix),\(lat),\(lon),\(alt),\(spd),\(pwr),\(dmv),\(volt),\(curr),\(soc),\(gear)")
                } else {
                    lines.append("\(segIdx),\(iso),\(unix),\(lat),\(lon),\(alt),\(spd),\(pwr),\(dmv)")
                }
            }
        }
        return .success(lines.joined(separator: "\n") + "\n")
    }

    public static func exportMaskedCSVResult(
        trip: RecordedTrip,
        privacyZoneStore: PrivacyZoneStore,
        maskStartEndRegion: Bool = true,
        startEndRadiusMeters: Double = 300.0,
        includeExtendedV2Columns: Bool = false
    ) -> Result<String, PrivacyMaskedExportError> {
        let state = privacyZoneStore.storageState
        guard state.isHealthy else {
            return .failure(.storageUnavailable(state))
        }
        let policy = PrivacyMaskingPolicy(
            maskStartEndRegion: maskStartEndRegion,
            startEndRadiusMeters: startEndRadiusMeters,
            customZones: privacyZoneStore.enabledZones()
        )
        return exportMaskedCSVResult(
            trip: trip,
            policy: policy,
            storageState: state,
            includeExtendedV2Columns: includeExtendedV2Columns
        )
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

/// Structured error returned by atomic conditional save methods (`saveIfNotExists` / `saveIfMatchingHash`).
public enum TripConditionalSaveError: Error, LocalizedError, Equatable, Sendable {
    case alreadyExists(existingHash: String)
    case hashMismatch(expectedHash: String, actualHash: String)
    case notFound
    case corrupted(reason: String)
    case ioFailure(TripPersistenceError)
    case belowMinimumDistance

    public var userFacingMessage: String {
        switch self {
        case .alreadyExists:
            return "原子写入拦截：本地已存在同 ID 正式行程，已拒绝静默覆盖"
        case .hashMismatch:
            return "原子写入拦截：本地行程内容已发生变化，哈希校验不匹配"
        case .notFound:
            return "原子写入拦截：目标本地行程已不存在"
        case .corrupted(let reason):
            return "原子写入拦截：本地行程文件已损坏（\(reason)），禁止静默覆盖"
        case .ioFailure(let err):
            return err.userFacingMessage
        case .belowMinimumDistance:
            return "行程里程低于最小归档阈值"
        }
    }

    public var errorDescription: String? { userFacingMessage }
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
    private var _pendingDuplicateCleanupURLs: Set<URL> = []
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

    /// Computes lowercase 64-char SHA-256 hex digest using the module's zero-dependency `StreamingSHA256`.
    public static func sha256Hex(_ data: Data) -> String {
        var hasher = StreamingSHA256()
        hasher.update(Array(data))
        return hasher.finalizeHex()
    }

    /// Full local persistence digest covering ALL persisted fields of `RecordedTrip`
    /// (`schemaVersion`, `summary`, `trackPoints` including `horizontalAccuracyMeters`, `segments`, `editLineage`, etc.)
    /// via deterministic sorted-keys JSON + SHA-256.
    /// Throws on encoding failure (NEVER falls back to cloud `NDTRIP-CANON-V2`).
    public static func localPersistenceDigestHexThrowing(_ trip: RecordedTrip) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        do {
            let encoded = try encoder.encode(trip)
            return sha256Hex(encoded)
        } catch {
            throw TripPersistenceError.encodingFailed(underlyingMessage: "完整本地摘要编码失败: \(error.localizedDescription)")
        }
    }

    /// Convenience wrapper for callers that already validated `trip` is finite and encodable.
    public static func localPersistenceDigestHex(_ trip: RecordedTrip) -> String {
        (try? localPersistenceDigestHexThrowing(trip)) ?? ""
    }

    /// Unified authoritative formal-file arbitration shared by single lookup (`findValidFormalTrip`),
    /// directory scan (`scanFormalTripFiles`), and list (`loadAll`).
    /// Canonical v2 filename (`trip_id_<prefix>_<hash16>.json`) ALWAYS takes strict precedence over
    /// legacy (`trip_<ts>_<prefix8>.json`) or non-standard duplicate files for the same `trip.id`,
    /// regardless of `trackPoints.count`, preventing stale legacy duplicates from hijacking newer writes.
    private static func isCanonicalV2File(_ url: URL, forTripId tripId: String) -> Bool {
        extractV2SessionIdHash16(from: url) == sessionIdHash16(tripId)
    }

    private static func isPreferredFormalEntry(
        candidateTrip: RecordedTrip,
        candidateURL: URL,
        over existingTrip: RecordedTrip,
        existingURL: URL
    ) -> Bool {
        let candidateIsV2 = isCanonicalV2File(candidateURL, forTripId: candidateTrip.id)
        let existingIsV2 = isCanonicalV2File(existingURL, forTripId: existingTrip.id)
        if candidateIsV2 != existingIsV2 {
            return candidateIsV2
        }
        if candidateTrip.trackPoints.count != existingTrip.trackPoints.count {
            return candidateTrip.trackPoints.count > existingTrip.trackPoints.count
        }
        return candidateTrip.summary.endedAt > existingTrip.summary.endedAt
    }

    /// Returns file paths of currently verified legacy/duplicate formal files shadowed by a valid
    /// canonical v2 formal file for the exact same full `trip.id`.
    /// Cached paths are hints only and are NEVER reported or deleted unless re-verified on disk.
    public func pendingDuplicateCleanupPaths() -> [String] {
        lock.withLock {
            let verified = discoverShadowedLegacyDuplicatesLocked()
            let verifiedSet = Set(verified)
            _pendingDuplicateCleanupURLs = _pendingDuplicateCleanupURLs.intersection(verifiedSet)
            return verifiedSet.map(\.path).sorted()
        }
    }

    /// Retries removal of all tracked and disk-discovered legacy/duplicate formal files that are
    /// shadowed by a valid canonical v2 formal file for the exact same full `trip.id`.
    /// Returns the number of duplicate files removed.
    @discardableResult
    public func retryPendingDuplicateCleanups() -> Int {
        lock.withLock {
            retryPendingDuplicateCleanupsLocked()
        }
    }

    private func saveLocked(_ trip: RecordedTrip) throws -> URL {
        do {
            try fileSystem.createDirectory(at: storageDirectory, fileProtection: true)
            let fileURL = fileURLForTripLocked(trip.summary)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(trip)
            try fileSystem.writeAtomic(data, to: fileURL, fileProtection: true)
            // After the canonical v2 file is durably written, clean up any legacy / alternate-timestamp
            // duplicate formal files belonging strictly to the SAME full `trip.id` (tracking any failures for retry).
            cleanupDuplicateFormalFilesLocked(forTripId: trip.id, keeping: fileURL)
            if !_pendingDuplicateCleanupURLs.isEmpty {
                _ = retryPendingDuplicateCleanupsLocked()
            }
            _mutationRevision &+= 1
            _sessionMutationRevision[trip.id] = _mutationRevision
            return fileURL
        } catch {
            throw TripPersistenceError.classify(error)
        }
    }

    private func cleanupDuplicateFormalFilesLocked(forTripId tripId: String, keeping canonicalURL: URL) {
        guard let urls = try? fileSystem.contentsOfDirectory(at: storageDirectory) else { return }
        let targetPrefix = String(tripId.prefix(8))
        let targetHash16 = Self.sessionIdHash16(tripId)
        for url in urls where url.pathExtension.lowercased() == "json" {
            if url.lastPathComponent == canonicalURL.lastPathComponent { continue }
            if let v2Hash = Self.extractV2SessionIdHash16(from: url) {
                if v2Hash != targetHash16 { continue }
            } else if let legacyPrefix = Self.extractStandardSessionIdPrefix(from: url) {
                if legacyPrefix != targetPrefix && !url.lastPathComponent.contains(tripId) { continue }
            }
            guard let data = try? fileSystem.readData(from: url) else { continue }
            let matchesTarget: Bool
            if let header = Self.decodeSummaryHeader(from: data) {
                matchesTarget = (header.id == tripId)
            } else if let decoded = Self.decodeValidTrip(from: data) {
                matchesTarget = (decoded.id == tripId)
            } else {
                matchesTarget = false
            }
            if matchesTarget {
                do {
                    try fileSystem.removeItem(at: url)
                    _pendingDuplicateCleanupURLs.remove(url)
                } catch {
                    if TripPersistenceError.isFileNotFoundError(error) {
                        _pendingDuplicateCleanupURLs.remove(url)
                    } else {
                        _pendingDuplicateCleanupURLs.insert(url)
                    }
                }
            }
        }
    }

    private func discoverShadowedLegacyDuplicatesLocked() -> [URL] {
        guard let urls = try? fileSystem.contentsOfDirectory(at: storageDirectory) else { return [] }
        var validV2TripIds = Set<String>()
        var legacyCandidates: [URL] = []
        for url in urls where url.pathExtension.lowercased() == "json" {
            if Self.extractV2SessionIdHash16(from: url) != nil {
                if let data = try? fileSystem.readData(from: url),
                   let trip = Self.decodeValidTrip(from: data),
                   Self.isCanonicalV2File(url, forTripId: trip.id) {
                    validV2TripIds.insert(trip.id)
                }
            } else {
                legacyCandidates.append(url)
            }
        }
        guard !validV2TripIds.isEmpty else { return [] }
        var shadowed: [URL] = []
        for url in legacyCandidates {
            guard let data = try? fileSystem.readData(from: url) else { continue }
            let id: String?
            if let header = Self.decodeSummaryHeader(from: data) {
                id = header.id
            } else if let decoded = Self.decodeValidTrip(from: data) {
                id = decoded.id
            } else {
                id = nil
            }
            if let id, validV2TripIds.contains(id) {
                shadowed.append(url)
            }
        }
        return shadowed
    }

    private func retryPendingDuplicateCleanupsLocked() -> Int {
        // Re-verify on disk which non-v2 files are CURRENTLY shadowed by a valid canonical v2 file
        // with the exact same full `trip.id`. Cached `_pendingDuplicateCleanupURLs` are hints only
        // and are NEVER deleted blindly (preventing accidental deletion if v2 was lost or path reused).
        let verifiedShadowed = discoverShadowedLegacyDuplicatesLocked()
        let verifiedSet = Set(verifiedShadowed)
        _pendingDuplicateCleanupURLs = _pendingDuplicateCleanupURLs.intersection(verifiedSet)

        var removedCount = 0
        for url in verifiedShadowed {
            do {
                try fileSystem.removeItem(at: url)
                _pendingDuplicateCleanupURLs.remove(url)
                removedCount += 1
            } catch {
                if TripPersistenceError.isFileNotFoundError(error) {
                    _pendingDuplicateCleanupURLs.remove(url)
                } else {
                    _pendingDuplicateCleanupURLs.insert(url)
                }
            }
        }
        return removedCount
    }

    /// Atomic conditional save: writes `trip` ONLY if no valid/corrupted/unreadable formal record
    /// for `trip.id` exists on disk under `lock`. Eliminates TOCTOU overwrite windows for `.importAsNewOnly`.
    public func saveIfNotExists(
        _ trip: RecordedTrip,
        bypassMinimumDistance: Bool = true,
        notifySyncHooks: Bool = true
    ) -> Result<URL, TripConditionalSaveError> {
        guard bypassMinimumDistance || trip.summary.distanceKm >= minimumDistanceKm else {
            return .failure(.belowMinimumDistance)
        }
        let outcome: Result<URL, TripConditionalSaveError> = lock.withLock {
            switch findValidFormalTripLocked(sessionId: trip.id) {
            case .valid(let existing):
                return .failure(.alreadyExists(existingHash: TripFolderSyncEngine.canonicalContentHashHex(existing)))
            case .corrupted(let reason):
                return .failure(.corrupted(reason: reason))
            case .ioFailure(let err):
                return .failure(.ioFailure(err))
            case .notFound:
                do {
                    let url = try saveLocked(trip)
                    return .success(url)
                } catch {
                    return .failure(.ioFailure(TripPersistenceError.classify(error)))
                }
            }
        }
        if case .success = outcome, notifySyncHooks {
            onTripSaved?(trip)
        }
        return outcome
    }

    /// Atomic conditional overwrite: writes `trip` ONLY if a valid formal record for `trip.id`
    /// currently exists on disk and its canonical content hash equals `expectedCanonicalHash` under `lock`.
    public func saveIfMatchingHash(
        _ trip: RecordedTrip,
        expectedCanonicalHash: String,
        bypassMinimumDistance: Bool = true,
        notifySyncHooks: Bool = true
    ) -> Result<URL, TripConditionalSaveError> {
        guard bypassMinimumDistance || trip.summary.distanceKm >= minimumDistanceKm else {
            return .failure(.belowMinimumDistance)
        }
        let outcome: Result<URL, TripConditionalSaveError> = lock.withLock {
            switch findValidFormalTripLocked(sessionId: trip.id) {
            case .valid(let existing):
                let actualHash = TripFolderSyncEngine.canonicalContentHashHex(existing)
                guard actualHash == expectedCanonicalHash else {
                    return .failure(.hashMismatch(expectedHash: expectedCanonicalHash, actualHash: actualHash))
                }
                do {
                    let url = try saveLocked(trip)
                    return .success(url)
                } catch {
                    return .failure(.ioFailure(TripPersistenceError.classify(error)))
                }
            case .notFound:
                return .failure(.notFound)
            case .corrupted(let reason):
                return .failure(.corrupted(reason: reason))
            case .ioFailure(let err):
                return .failure(.ioFailure(err))
            }
        }
        if case .success = outcome, notifySyncHooks {
            onTripSaved?(trip)
        }
        return outcome
    }

    /// Atomic conditional delete: deletes `tripId` ONLY if a valid formal record currently exists
    /// on disk and its canonical content hash equals `expectedCanonicalHash` under `lock`.
    /// Returns `.success(true)` if deleted, `.success(false)` if already absent (idempotent),
    /// or `.failure(.hashMismatch)` if modified by another writer (preventing accidental deletion).
    public func deleteIfMatchingHash(
        tripId: String,
        expectedCanonicalHash: String,
        notifySyncHooks: Bool = false
    ) -> Result<Bool, TripConditionalSaveError> {
        let outcome: Result<Bool, TripConditionalSaveError> = lock.withLock {
            switch findValidFormalTripLocked(sessionId: tripId) {
            case .notFound:
                return .success(false)
            case .corrupted(let reason):
                return .failure(.corrupted(reason: reason))
            case .ioFailure(let err):
                return .failure(.ioFailure(err))
            case .valid(let existing):
                let actualHash = TripFolderSyncEngine.canonicalContentHashHex(existing)
                guard actualHash == expectedCanonicalHash else {
                    return .failure(.hashMismatch(expectedHash: expectedCanonicalHash, actualHash: actualHash))
                }
                do {
                    try deleteLocked(tripId: tripId)
                    return .success(true)
                } catch {
                    return .failure(.ioFailure(TripPersistenceError.classify(error)))
                }
            }
        }
        if case .success(true) = outcome, notifySyncHooks {
            onTripDeleted?(tripId)
        }
        return outcome
    }

    /// Atomic conditional overwrite using the full local persistence digest (covers `segments`,
    /// `editLineage`, `horizontalAccuracyMeters`, and all persisted fields).
    public func saveIfMatchingLocalDigest(
        _ trip: RecordedTrip,
        expectedLocalDigest: String,
        bypassMinimumDistance: Bool = true,
        notifySyncHooks: Bool = true
    ) -> Result<URL, TripConditionalSaveError> {
        guard bypassMinimumDistance || trip.summary.distanceKm >= minimumDistanceKm else {
            return .failure(.belowMinimumDistance)
        }
        let outcome: Result<URL, TripConditionalSaveError> = lock.withLock {
            switch findValidFormalTripLocked(sessionId: trip.id) {
            case .valid(let existing):
                let actualDigest: String
                do {
                    actualDigest = try Self.localPersistenceDigestHexThrowing(existing)
                } catch {
                    return .failure(.ioFailure(TripPersistenceError.classify(error)))
                }
                guard actualDigest == expectedLocalDigest else {
                    return .failure(.hashMismatch(expectedHash: expectedLocalDigest, actualHash: actualDigest))
                }
                do {
                    let url = try saveLocked(trip)
                    return .success(url)
                } catch {
                    return .failure(.ioFailure(TripPersistenceError.classify(error)))
                }
            case .notFound:
                return .failure(.notFound)
            case .corrupted(let reason):
                return .failure(.corrupted(reason: reason))
            case .ioFailure(let err):
                return .failure(.ioFailure(err))
            }
        }
        if case .success = outcome, notifySyncHooks {
            onTripSaved?(trip)
        }
        return outcome
    }

    /// Atomic conditional delete using the full local persistence digest.
    public func deleteIfMatchingLocalDigest(
        tripId: String,
        expectedLocalDigest: String,
        notifySyncHooks: Bool = false
    ) -> Result<Bool, TripConditionalSaveError> {
        let outcome: Result<Bool, TripConditionalSaveError> = lock.withLock {
            switch findValidFormalTripLocked(sessionId: tripId) {
            case .notFound:
                return .success(false)
            case .corrupted(let reason):
                return .failure(.corrupted(reason: reason))
            case .ioFailure(let err):
                return .failure(.ioFailure(err))
            case .valid(let existing):
                let actualDigest: String
                do {
                    actualDigest = try Self.localPersistenceDigestHexThrowing(existing)
                } catch {
                    return .failure(.ioFailure(TripPersistenceError.classify(error)))
                }
                guard actualDigest == expectedLocalDigest else {
                    return .failure(.hashMismatch(expectedHash: expectedLocalDigest, actualHash: actualDigest))
                }
                do {
                    try deleteLocked(tripId: tripId)
                    return .success(true)
                } catch {
                    return .failure(.ioFailure(TripPersistenceError.classify(error)))
                }
            }
        }
        if case .success(true) = outcome, notifySyncHooks {
            onTripDeleted?(tripId)
        }
        return outcome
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
                        if Self.isPreferredFormalEntry(
                            candidateTrip: trip,
                            candidateURL: url,
                            over: existing.trip,
                            existingURL: existing.url
                        ) {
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
            let targetHash16 = Self.sessionIdHash16(sessionId)
            var directCandidates: [URL] = []
            var legacyNonStandardCandidates: [URL] = []

            for url in urls where url.pathExtension.lowercased() == "json" {
                let fileName = url.lastPathComponent
                if let v2Hash = Self.extractV2SessionIdHash16(from: url) {
                    // Canonical v2 filename: exact 16-hex SHA-256 match on full sessionId.
                    if v2Hash == targetHash16 {
                        directCandidates.append(url)
                    }
                } else if let prefixHint = Self.extractStandardSessionIdPrefix(from: url) {
                    // Legacy standard named file: only inspect if prefix matches target sessionId (or filename embeds full id).
                    if prefixHint == targetPrefix || fileName.contains(sessionId) {
                        directCandidates.append(url)
                    }
                    // Otherwise skip completely: zero disk I/O, zero JSON decode, zero cross-session EIO blocking.
                } else {
                    // Legacy / non-standard filename: keep compatible via lightweight summary header check.
                    legacyNonStandardCandidates.append(url)
                }
            }

            var bestMatch: (trip: RecordedTrip, url: URL)? = nil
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
                            if Self.isPreferredFormalEntry(
                                candidateTrip: fullTrip,
                                candidateURL: url,
                                over: existing.trip,
                                existingURL: existing.url
                            ) {
                                bestMatch = (fullTrip, url)
                            }
                        } else {
                            bestMatch = (fullTrip, url)
                        }
                    } else if isDirectCandidate && directCorruptedReason == nil {
                        directCorruptedReason = "正式行程文件（\(url.lastPathComponent)）完整校验失败"
                    }
                } else if isDirectCandidate && directCorruptedReason == nil {
                    directCorruptedReason = "正式行程文件（\(url.lastPathComponent)）JSON 解码失败"
                }
            }

            if let bestMatch {
                return .valid(bestMatch.trip)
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
            let targetHash16 = Self.sessionIdHash16(tripId)
            var directCandidates: [URL] = []
            var legacyNonStandardCandidates: [URL] = []

            for url in urls where url.pathExtension.lowercased() == "json" {
                let fileName = url.lastPathComponent
                if let v2Hash = Self.extractV2SessionIdHash16(from: url) {
                    if v2Hash == targetHash16 {
                        directCandidates.append(url)
                    }
                } else if let prefixHint = Self.extractStandardSessionIdPrefix(from: url) {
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
            var matchingLegacyURLs: [URL] = []
            var matchingCanonicalV2URLs: [URL] = []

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
                    if Self.isCanonicalV2File(url, forTripId: tripId) {
                        matchingCanonicalV2URLs.append(url)
                    } else {
                        matchingLegacyURLs.append(url)
                    }
                }
            }

            // Fail-Closed BEFORE deleting anything: if any candidate file failed to read (e.g. EIO/EACCES),
            // abort immediately without deleting the canonical v2 file so an unreadable stale legacy copy
            // can NEVER resurrect once it becomes readable again.
            if let candidateIOFailure {
                throw candidateIOFailure
            }

            // Delete legacy/duplicate copies FIRST, then delete canonical v2 LAST.
            // If removing a stale legacy copy fails, the canonical v2 remains intact so a stale
            // legacy file can NEVER resurrect as the authoritative version.
            var deletedCount = 0
            for url in matchingLegacyURLs + matchingCanonicalV2URLs {
                do {
                    try fileSystem.removeItem(at: url)
                    _pendingDuplicateCleanupURLs.remove(url)
                    deletedCount += 1
                } catch {
                    if TripPersistenceError.isFileNotFoundError(error) {
                        _pendingDuplicateCleanupURLs.remove(url)
                    } else {
                        throw TripPersistenceError.classify(error)
                    }
                }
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
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-"))
        let safePrefix = String(
            summary.id.unicodeScalars.map { allowed.contains($0) ? String($0) : "_" }.joined().prefix(8)
        )
        let prefix = safePrefix.isEmpty ? "trip" : safePrefix
        let hash16 = Self.sessionIdHash16(summary.id)
        return storageDirectory.appendingPathComponent("trip_id_\(prefix)_\(hash16).json")
    }

    private static func sessionIdHash16(_ sessionId: String) -> String {
        String(sha256Hex(Data(sessionId.utf8)).prefix(16))
    }

    private static func extractSessionIdPrefixHint(from url: URL) -> String? {
        extractStandardSessionIdPrefix(from: url)
    }

    /// Extracts the 16-hex SHA-256 session-id hash from canonical v2 filenames `trip_id_<prefix>_<hash16>.json`.
    public static func extractV2SessionIdHash16(from url: URL) -> String? {
        let base = url.deletingPathExtension().lastPathComponent
        guard base.hasPrefix("trip_id_") else { return nil }
        let rest = base.dropFirst("trip_id_".count)
        guard let lastUnderscore = rest.lastIndex(of: "_") else { return nil }
        let hashPart = rest[rest.index(after: lastUnderscore)...]
        guard hashPart.count == 16,
              hashPart.allSatisfy({ $0.isHexDigit }) else {
            return nil
        }
        return String(hashPart).lowercased()
    }

    /// Returns the `<prefix>` component when the filename matches canonical v2 `trip_id_<prefix>_<hash16>.json`
    /// or legacy `trip_<digits>_<prefix>.json` naming. Returns `nil` for non-standard `.json` files.
    public static func extractStandardSessionIdPrefix(from url: URL) -> String? {
        let base = url.deletingPathExtension().lastPathComponent
        if base.hasPrefix("trip_id_") {
            let rest = base.dropFirst("trip_id_".count)
            guard let lastUnderscore = rest.lastIndex(of: "_") else { return nil }
            let prefixPart = rest[..<lastUnderscore]
            let hashPart = rest[rest.index(after: lastUnderscore)...]
            guard !prefixPart.isEmpty, hashPart.count == 16, hashPart.allSatisfy({ $0.isHexDigit }) else {
                return nil
            }
            return String(prefixPart)
        }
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
